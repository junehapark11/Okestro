#!/bin/bash
# =============================================================================
# run.sh - 공용 진입 스크립트
# =============================================================================
# 제품 선택 후 해당 products/xxx/main.sh 실행
# 각 제품 main.sh가 lib, config, 경로를 자체 처리
# 종료 시 토큰 데몬 프로세스 정리
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_ROOT="$SCRIPT_DIR/lib"
LOG_ROOT="$SCRIPT_DIR/logs"
cd "$SCRIPT_DIR"

if [[ -f "$LIB_ROOT/ui.sh" ]]; then
  source "$LIB_ROOT/ui.sh"
  export UI_TARGET_PRODUCT="${UI_TARGET_PRODUCT:-제품 선택}"
else
  echo "❌ lib/ui.sh를 찾을 수 없습니다: $LIB_ROOT/ui.sh" 1>&2
  exit 1
fi

if [[ -f "$LIB_ROOT/env_check.sh" ]]; then
  source "$LIB_ROOT/env_check.sh"
  if ! check_environment "$SCRIPT_DIR"; then
    echo ""
    echo -e "${RED}❌ Environment check failed.${NC}"
    echo "   >> 위 안내에 따라 환경을 준비한 후 다시 실행해주세요."
    echo ""
    exit 1
  fi
  export JQ_PATH CURL_PATH
fi

if [[ -f "$LIB_ROOT/token.sh" ]]; then
  source "$LIB_ROOT/token.sh"
fi

# 종료 시 토큰 데몬 정리 (PID 파일 + pkill fallback)
cleanup_on_exit() {
  if [[ "${RUN_CLEANUP_DONE:-false}" == "true" ]]; then
    return 0
  fi
  export RUN_CLEANUP_DONE=true
  if declare -f cleanup_token_on_exit >/dev/null 2>&1; then
    cleanup_token_on_exit "$LOG_ROOT" "token_cli.sh daemon"
    pkill -f "ceph_token_refresh.sh daemon" 2>/dev/null || true
    pkill -f "token_refresh.sh daemon" 2>/dev/null || true
  else
    pkill -f "token_cli.sh daemon" 2>/dev/null || true
    pkill -f "ceph_token_refresh.sh daemon" 2>/dev/null || true
    pkill -f "token_refresh.sh daemon" 2>/dev/null || true
  fi
}

trap 'cleanup_on_exit; exit 0' INT TERM
trap '[[ "${RUN_CLEANUP_DONE:-false}" != "true" ]] && cleanup_on_exit' EXIT

while true; do
  clear
  print_header
  echo "Product Selection"
  echo ""
  echo "  [1] CONTRABASS"
  echo "  [2] VIOLA"
  echo ""
  echo "  [0] Exit"
  echo ""
  read -rp "Select> " choice

  case "$choice" in
    1)
      LIB_UI_LOADED= LIB_TOKEN_LOADED= bash "$SCRIPT_DIR/products/contrabass/main.sh"
      ;;
    2)
      LIB_UI_LOADED= LIB_TOKEN_LOADED= bash "$SCRIPT_DIR/products/viola/main.sh"
      ;;
    0)
      echo "Exiting..."
      exit 0
      ;;
    *)
      echo "Invalid input. Please try again."
      sleep 1
      ;;
  esac
done
