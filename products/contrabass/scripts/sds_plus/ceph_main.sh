#!/bin/bash
# CEPH (SDS+) bootstrap·진입 — 메뉴는 menu/ceph_menu.sh, 시나리오는 ceph_*.sh (추후 create/delete/)

export CEPH_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CEPH_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$CEPH_SCRIPT_DIR")")}"
LOG_ROOT="${LOG_ROOT:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/logs}"
CEPH_MENU_DIR="${CEPH_MENU_DIR:-$CEPH_SCRIPT_DIR/menu}"
# PR5-B: create/delete 시나리오 분리 시 사용 예정
CEPH_CREATE_DIR="${CEPH_CREATE_DIR:-$CEPH_SCRIPT_DIR/create}"
CEPH_DELETE_DIR="${CEPH_DELETE_DIR:-$CEPH_SCRIPT_DIR/delete}"
export CEPH_ROOT CEPH_MENU_DIR CEPH_CREATE_DIR CEPH_DELETE_DIR

_ceph_lib() { printf '%s' "${LIB_ROOT:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/lib}"; }

_CEPH_LIB="$(_ceph_lib)"
if [[ -f "$_CEPH_LIB/logger.sh" ]]; then
  # shellcheck source=/dev/null
  source "$_CEPH_LIB/logger.sh"
fi
unset _CEPH_LIB

export TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-$CEPH_ROOT/config/env.sh}"
export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$LOG_ROOT/token_daemon_ceph.pid}"
export TOKEN_CLI="${TOKEN_CLI:-$(_ceph_lib)/token_cli.sh}"

# 토큰 데몬 종료 — 시작은 main.sh _cb_contrabass_start_token_daemon_if_needed (TOKEN_PID_FILE=ceph)
stop_ceph_token_daemon() {
  if [[ -z "${TOKEN_REFRESH_PID:-}" ]] && [[ -f "$LOG_ROOT/token_daemon_ceph.pid" ]]; then
    TOKEN_REFRESH_PID=$(cat "$LOG_ROOT/token_daemon_ceph.pid" 2>/dev/null)
  fi
  stop_token_daemon "$LOG_ROOT" "token_cli.sh daemon"
}

if [[ -f "$(_ceph_lib)/ui.sh" ]]; then
  # shellcheck source=/dev/null
  source "$(_ceph_lib)/ui.sh"
fi
: "${CYAN:=}${NC:=}${PURPLE:=}${BOLD:=}${LIGHT_CYAN:=}${BLUE:=}${YELLOW:=}"

# 진입: env·ceph_* 로드 후 메인 루프. CEPH_PROVIDER_ID 없으면 안내 후 return 1
ceph_main() {
  # shellcheck source=/dev/null
  [[ -f "$CEPH_MENU_DIR/ceph_menu.sh" ]] && source "$CEPH_MENU_DIR/ceph_menu.sh"

  # shellcheck source=/dev/null
  source "$CEPH_ROOT/config/env.sh"

  if [[ -z "${CEPH_PROVIDER_ID:-}" ]]; then
    clear
    print_header
    echo ""
    echo "❌ CEPH_PROVIDER_ID가 설정되어 있지 않습니다."
    echo ""
    echo "   환경 설정에서 연결/인증·테스트 환경(Provider)을 완료해 주세요."
    echo "   → 상위 메뉴: CEPH (SDS+) ｜ [1] 연결/인증 ｜ [2] 테스트 환경 ｜ [3] 현재 설정으로 계속"
    echo ""
    _ceph_press_enter
    return 1
  fi

  # env·DOMAIN·Ceph API용 PROVIDER_ID 별칭은 ceph_common.sh 에서 처리
  # shellcheck source=/dev/null
  source "$CEPH_SCRIPT_DIR/ceph_common.sh" 2>/dev/null || true
  source "$CEPH_SCRIPT_DIR/ceph_cluster.sh" 2>/dev/null || true
  source "$CEPH_CREATE_DIR/ceph_create_service.sh" 2>/dev/null || true
  source "$CEPH_DELETE_DIR/ceph_delete_service.sh" 2>/dev/null || true
  source "$CEPH_SCRIPT_DIR/ceph_block.sh" 2>/dev/null || true
  source "$CEPH_SCRIPT_DIR/ceph_object.sh" 2>/dev/null || true
  source "$CEPH_SCRIPT_DIR/ceph_file.sh" 2>/dev/null || true

  _ceph_ensure_ids_env
  cb_ids_env_bootstrap_at_entry "$CEPH_ROOT" "ids.ceph.env"
  # ids 빈 export가 env.sh(CEPH_PROVIDER_ID 등)를 덮지 않도록 재적용 (Contrabass cb_main 동일)
  if [[ -f "${TOKEN_ENV_FILE:-$CEPH_ROOT/config/env.sh}" ]]; then
    # shellcheck source=/dev/null
    source "${TOKEN_ENV_FILE:-$CEPH_ROOT/config/env.sh}"
    export DOMAIN="${CEPH_DOMAIN:-$DOMAIN}"
    if declare -f ceph_apply_runtime_provider_alias &>/dev/null; then
      ceph_apply_runtime_provider_alias
    fi
  fi

  # 메인 메뉴 루프 (Contrabass cb_main.contrabass_main 과 동일 층)
  while true; do
    clear
    # shellcheck source=/dev/null
    source "$CEPH_ROOT/config/env.sh"
    export DOMAIN="${CEPH_DOMAIN:-$DOMAIN}"
    print_header
    _ceph_menu_title_line "메인 메뉴"
    _ceph_print_current_env
    ui_divider thin
    echo " ▶  실행할 작업을 선택하세요."
    ui_divider thin
    echo ""
    echo " 📋 테스트 실행"
    echo -e "  ${CYAN}[1]${NC} 테스트 리소스 생성"
    echo -e "  ${CYAN}[2]${NC} 테스트 리소스 삭제"
    echo ""
    echo " 🛠️ 관리 메뉴"
    echo -e "  ${CYAN}[21]${NC} 환경 설정"
    echo -e "  ${CYAN}[22]${NC} 저장된 리소스 ID 보기"
    echo -e "  ${CYAN}[23]${NC} 리소스 ID 초기화"
    echo -e "  ${CYAN}[24]${NC} 로그 확인"
    echo ""
    echo " 🔙 이동"
    echo -e "  ${CYAN}[9]${NC} 이전 메뉴로 돌아가기"
    echo -e "  ${CYAN}[0]${NC} 제품 선택으로 나가기"
    echo ""

    local choice=""
    while true; do
      _ceph_read_prompt "Select > " choice
      choice="${choice//[[:space:]]/}"
      echo ""
      case "$choice" in
        1|2|9|0|21|22|23|24) break ;;
        *)
          if [[ -z "$choice" ]]; then
            echo "⚠️ 입력이 비어 있습니다. 0, 1, 2, 9, 21~24 중에서 선택하세요."
          else
            echo "⚠️ 잘못된 입력입니다. 0, 1, 2, 9, 21~24 중에서 선택하세요."
          fi
          sleep 1
          _ceph_redraw_menu_prompt_after_invalid
          ;;
      esac
    done

    case "$choice" in
      1)
        create_menu
        [[ $? -eq 100 ]] && return 100
        ;;
      2)
        delete_menu
        [[ $? -eq 100 ]] && return 100
        ;;
      21|22|23|24)
        _ceph_submenu_admin_dispatch "$choice"
        [[ $? -eq 100 ]] && return 100
        ;;
      9) return 1 ;;
      0) _ceph_exit_test ;;
    esac
  done
}
