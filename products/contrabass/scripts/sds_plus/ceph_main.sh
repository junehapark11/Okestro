#!/bin/bash
# CEPH (SDS+) bootstrap — menu/ceph_menu.sh, 시나리오 ceph_*.sh

export CEPH_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CEPH_ROOT="$(cd "$(dirname "$CEPH_SCRIPT_DIR")/.." && pwd)"
CEPH_MENU_DIR="${CEPH_MENU_DIR:-$CEPH_SCRIPT_DIR/menu}"
CEPH_SDS_CORE_DIR="${CEPH_SDS_CORE_DIR:-$CEPH_SCRIPT_DIR/core}"
CEPH_CREATE_DIR="${CEPH_CREATE_DIR:-$CEPH_SCRIPT_DIR/create}"
CEPH_DELETE_DIR="${CEPH_DELETE_DIR:-$CEPH_SCRIPT_DIR/delete}"
LOG_ROOT="${AU_LOG_ROOT:-${LOG_ROOT:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/logs}}"
CEPH_LIB="${LIB_ROOT:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/lib}"

export CEPH_ROOT PROJECT_ROOT="$CEPH_ROOT" CEPH_MENU_DIR CEPH_SDS_CORE_DIR CEPH_CREATE_DIR CEPH_DELETE_DIR
CEPH_COMMON_DIR="${CEPH_COMMON_DIR:-$CEPH_ROOT/scripts/common}"
export CEPH_COMMON_DIR
export TOKEN_ENV_FILE="${CB_CONFIG_DIR:-$CEPH_ROOT/config}/env.sh" ENV_FILE="${CB_CONFIG_DIR:-$CEPH_ROOT/config}/env.sh"
export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token_contrabass.log}"
export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$LOG_ROOT/token_daemon_ceph.pid}"
export TOKEN_CLI="${TOKEN_CLI:-$CEPH_LIB/token_cli.sh}"

# shellcheck source=/dev/null
[[ -f "$CEPH_LIB/logger.sh" ]] && source "$CEPH_LIB/logger.sh"
# shellcheck source=/dev/null
[[ -f "$CEPH_LIB/ui.sh" ]] && source "$CEPH_LIB/ui.sh"
: "${CYAN:=}${NC:=}${PURPLE:=}${BOLD:=}${LIGHT_CYAN:=}${BLUE:=}${YELLOW:=}"

# main.sh 종료 시 Ceph 토큰 데몬 정리
stop_ceph_token_daemon() {
  if [[ -z "${TOKEN_REFRESH_PID:-}" ]] && [[ -f "$LOG_ROOT/token_daemon_ceph.pid" ]]; then
    TOKEN_REFRESH_PID=$(cat "$LOG_ROOT/token_daemon_ceph.pid" 2>/dev/null)
  fi
  stop_token_daemon "$LOG_ROOT" "token_cli.sh daemon"
}

# env.sh 재로드 (메뉴 루프: [21] 환경 설정 반영)
_ceph_reload_env() {
  # shellcheck source=/dev/null
  source "$TOKEN_ENV_FILE"
  export DOMAIN="${CEPH_DOMAIN:-$DOMAIN}"
}

# CEPH_PROVIDER_ID 미설정 시 안내
_ceph_require_provider() {
  [[ -n "${CEPH_PROVIDER_ID:-}" ]] && return 0
  clear
  print_header
  echo ""
  echo "❌ CEPH_PROVIDER_ID가 설정되어 있지 않습니다."
  echo ""
  echo "   환경 설정에서 연결/인증·테스트 환경(Provider)을 완료해 주세요."
  echo "   → 상위 메뉴: CEPH (SDS+) ｜ [1] 연결/인증 ｜ [2] 테스트 환경 ｜ [4] 현재 설정으로 계속"
  echo ""
  _ceph_press_enter
  return 1
}

# 시나리오·공통 모듈 일괄 source
_ceph_load_scenarios() {
  local f
  for f in \
    "$CEPH_SDS_CORE_DIR/ceph_common.sh" \
    "$CEPH_CREATE_DIR/ceph_create_management.sh" \
    "$CEPH_CREATE_DIR/ceph_create_cluster.sh" \
    "$CEPH_DELETE_DIR/ceph_delete_management.sh" \
    "$CEPH_DELETE_DIR/ceph_delete_cluster.sh" \
    "$CEPH_CREATE_DIR/ceph_create_block.sh" \
    "$CEPH_DELETE_DIR/ceph_delete_block.sh" \
    "$CEPH_CREATE_DIR/ceph_create_object.sh" \
    "$CEPH_DELETE_DIR/ceph_delete_object.sh" \
    "$CEPH_CREATE_DIR/ceph_create_file.sh" \
    "$CEPH_DELETE_DIR/ceph_delete_file.sh"
  do
    # shellcheck source=/dev/null
    [[ -f "$f" ]] && source "$f" || true
  done
}

ceph_main() {
  # shellcheck source=/dev/null
  [[ -f "$CEPH_MENU_DIR/ceph_menu.sh" ]] && source "$CEPH_MENU_DIR/ceph_menu.sh"

  _ceph_reload_env
  _ceph_require_provider || return 1

  _ceph_load_scenarios
  # shellcheck source=/dev/null
  [[ -f "$CEPH_COMMON_DIR/cb_ids_manager.sh" ]] && source "$CEPH_COMMON_DIR/cb_ids_manager.sh"
  cb_ids_env_bootstrap_at_entry "$CEPH_ROOT" "ids.ceph.env"

  while true; do
    clear
    _ceph_reload_env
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
          _ceph_reject_menu_choice "0, 1, 2, 9, 21~24"
          ;;
      esac
    done

    case "$choice" in
      1) create_menu; [[ $? -eq 100 ]] && return 100 ;;
      2) delete_menu; [[ $? -eq 100 ]] && return 100 ;;
      21|22|23|24) _ceph_submenu_admin_dispatch "$choice"; [[ $? -eq 100 ]] && return 100 ;;
      9) return 1 ;;
      0) _ceph_exit_test ;;
    esac
  done
}
