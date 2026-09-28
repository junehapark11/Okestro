#!/bin/bash
# run.sh — 공용 진입: 메뉴에서 제품 선택 후 products/<제품>/main.sh 실행
# 제품별 경로·설정은 각 main.sh에서 처리. 종료 시 토큰 데몬 정리.

LAUNCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "$LAUNCH_DIR/lib/layout.sh" ]]; then
  # shellcheck source=/dev/null
  source "$LAUNCH_DIR/lib/layout.sh"
fi
if [[ -z "${AU_DATA_ROOT:-}" || -z "${AU_RUNTIME_ROOT:-}" ]]; then
  au_init_layout "$LAUNCH_DIR" || {
    echo "❌ 실행 경로를 초기화할 수 없습니다." >&2
    exit 1
  }
fi
SCRIPT_DIR="$AU_RUNTIME_ROOT"
LIB_ROOT="$AU_RUNTIME_ROOT/lib"
LOG_ROOT="$AU_LOG_ROOT"
cd "$AU_DATA_ROOT"

# lib · UI
unset LIB_UI_LOADED
if [[ -f "$LIB_ROOT/ui.sh" ]]; then
  . "$LIB_ROOT/ui.sh" || {
    echo "❌ 필수 파일 로드에 실패했습니다: lib/ui.sh" 1>&2
    exit 1
  }
else
  echo "❌ 필수 파일을 찾을 수 없습니다: lib/ui.sh" 1>&2
  echo "   경로: $LIB_ROOT/ui.sh" 1>&2
  exit 1
fi
if ! declare -f print_header &>/dev/null; then
  print_header() { echo ""; echo "API Automation Test Suite"; echo ""; }
fi

# 환경 (jq, curl 등)
if [[ -f "$LIB_ROOT/env_check.sh" ]]; then
  source "$LIB_ROOT/env_check.sh" || {
    echo "❌ 필수 파일 로드에 실패했습니다: lib/env_check.sh" 1>&2
    exit 1
  }
  if ! check_environment "$SCRIPT_DIR"; then
    echo ""
    echo "❌ 실행 환경 점검에 실패했습니다."
    echo "      >> 위 안내를 확인한 후 다시 실행해주세요."
    echo ""
    exit 1
  fi
  export JQ_PATH CURL_PATH
else
  echo "❌ 필수 파일을 찾을 수 없습니다: lib/env_check.sh" 1>&2
  echo "   경로: $LIB_ROOT/env_check.sh" 1>&2
  exit 1
fi

# 토큰 데몬 정리용
if [[ -f "$LIB_ROOT/token.sh" ]]; then
  source "$LIB_ROOT/token.sh"
fi

# 종료 시 토큰 데몬 정리 (PID + pkill). Cookie 인증 제품 실행 직후는 데몬 미사용.
cleanup_on_exit() {
  if [[ "${RUN_CLEANUP_DONE:-false}" == "true" ]]; then
    return 0
  fi
  export RUN_CLEANUP_DONE=true

  if declare -f cleanup_token_on_exit >/dev/null 2>&1; then
    cleanup_token_on_exit "$LOG_ROOT" "token_cli.sh daemon" "${_LAST_PRODUCT_ENV_FILE:-}"
    pkill -f "token_refresh.sh daemon" 2>/dev/null || true
  else
    pkill -f "token_cli.sh daemon" 2>/dev/null || true
    pkill -f "token_refresh.sh daemon" 2>/dev/null || true
  fi
}

# 제품 main 실행 전후 RUN_CLEANUP_DONE 리셋(연속 선택 시 정리 스킵 방지). 반환 후 부모에서 한 번 더 정리.
run_product_main() {
  local product_main="$1"
  case "$product_main" in
    *contrabass*) export _LAST_PRODUCT_ENV_FILE="$(au_product_config_dir contrabass)/env.sh" ;;
    *viola*)      export _LAST_PRODUCT_ENV_FILE="$(au_product_config_dir viola)/env.sh" ;;
    *)            unset _LAST_PRODUCT_ENV_FILE ;;
  esac
  RUN_CLEANUP_DONE=false
  LIB_UI_LOADED= LIB_TOKEN_LOADED= \
    AU_RUNTIME_ROOT="$AU_RUNTIME_ROOT" \
    AU_DATA_ROOT="$AU_DATA_ROOT" \
    AU_CONFIG_ROOT="$AU_CONFIG_ROOT" \
    AU_LOG_ROOT="$AU_LOG_ROOT" \
    AU_RESULTS_ROOT="$AU_RESULTS_ROOT" \
    TC_REPORT_REPO_ROOT="$AU_RUNTIME_ROOT" \
    TC_REPORT_RESULTS_ROOT="$AU_RESULTS_ROOT" \
    REPORT_MERGE_REPO_ROOT="$AU_RUNTIME_ROOT" \
    REPORT_MERGE_RESULTS_ROOT="$AU_RESULTS_ROOT" \
    bash "$product_main"
  local rc=$?
  RUN_CLEANUP_DONE=false
  SUPPRESS_CLEANUP_MESSAGE=1 cleanup_on_exit
  if [[ "$rc" -eq 130 || "$rc" -eq 143 ]]; then
    echo "✅ 토큰 데몬 종료 및 정리 완료"
  fi
  return $rc
}

trap 'cleanup_on_exit; exit 0' INT TERM
trap '[[ "${RUN_CLEANUP_DONE:-false}" != "true" ]] && cleanup_on_exit' EXIT

# 제품 메뉴
while true; do
  clear
  UI_TARGET_PRODUCT="PRODUCT_MENU" print_header
  echo "📍 메인 메뉴 ｜ 실행 항목 선택"
  echo ""
  echo -e "  ${BLUE}──${NC} 테스트 실행"
  echo -e "  ${CYAN}[1]${NC} CONTRABASS"
  echo -e "  ${CYAN}[2]${NC} VIOLA"
  echo ""
  echo -e "  ${BLUE}──${NC} 테스트 결과"
  echo -e "  ${CYAN}[3]${NC} 결과서 생성"
  echo ""
  echo -e "  ${CYAN}[0]${NC} 종료하기"
  echo ""
  while true; do
    read -rp "Select > " choice
    choice="${choice//[[:space:]]/}"

    case "$choice" in
      1)
        # contrabass: 자식 EXIT에서 정리됨 — 비정상 종료 시 run.sh EXIT와 메시지 중복 방지
        run_product_main "$SCRIPT_DIR/products/contrabass/main.sh" \
          || { export SUPPRESS_CLEANUP_MESSAGE=1; exit "$?"; }
        break
        ;;
      2)
        run_product_main "$SCRIPT_DIR/products/viola/main.sh" || exit "$?"
        break
        ;;
      3)
        if [[ -f "$SCRIPT_DIR/report/report_merge.sh" ]]; then
          # shellcheck source=/dev/null
          source "$SCRIPT_DIR/report/report_merge.sh"
          report_merge_wizard
        else
          echo "❌ report/report_merge.sh 를 찾을 수 없습니다." >&2
          sleep 2
        fi
        break
        ;;
      0)
        echo ""
        echo "[X] 스크립트를 종료합니다."
        exit 0
        ;;
      *)
        echo "⚠️ 잘못된 입력입니다. 다시 선택해 주세요."
        sleep 1
        printf '\033[2A\033[J'
        ;;
    esac
  done
done
