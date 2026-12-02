#!/bin/bash
# cb_main.sh - Contrabass 메인 흐름 (모듈 로딩, 자원 생성/삭제 메뉴)

CB_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="$CB_SCRIPT_DIR"
CB_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_DIR")")}"
SCRIPTS_COMMON_DIR="$CB_ROOT/scripts/common"
CB_COMMON_DIR="$SCRIPTS_COMMON_DIR"
CB_PROFILE_DIR="$CB_SCRIPT_ROOT/profile"
CB_MENU_DIR="${CB_MENU_DIR:-$CB_SCRIPT_ROOT/menu}"
CB_CREATE_DIR="${CB_CREATE_DIR:-$CB_SCRIPT_ROOT/create}"
CB_DELETE_DIR="${CB_DELETE_DIR:-$CB_SCRIPT_ROOT/delete}"
export CB_SCRIPT_ROOT CB_ROOT SCRIPTS_COMMON_DIR CB_COMMON_DIR CB_PROFILE_DIR CB_MENU_DIR CB_CREATE_DIR CB_DELETE_DIR
LOG_ROOT="${AU_LOG_ROOT:-${LOG_ROOT:-$(cd "$CB_ROOT/../.." 2>/dev/null && pwd)/logs}}"

export TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-${CB_CONFIG_DIR:-$CB_ROOT/config}/env.sh}"
export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token_contrabass.log}"
export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$LOG_ROOT/token_daemon_contrabass.pid}"
export TOKEN_CLI="${TOKEN_CLI:-${LIB_ROOT:-$(cd "$CB_ROOT/../../lib" 2>/dev/null && pwd)}/token_cli.sh}"

_CBLIB="${LIB_ROOT:-$(cd "$CB_ROOT/../../lib" 2>/dev/null && pwd)}"
if [[ -f "$_CBLIB/logger.sh" ]]; then
  # shellcheck source=/dev/null
  source "$_CBLIB/logger.sh"
fi
unset _CBLIB

_cb_fetch_contrabass_solution_version() {
  local sv="${SOLUTION_VERSION_CONTRABASS:-${SOLUTION_VERSION:-}}"
  if [[ -n "$sv" ]]; then
    printf '%s' "$sv"
    return 0
  fi
  if ! declare -f sv_capture_installed_version &>/dev/null; then
    _CB_LIB="${LIB_ROOT:-$(cd "$CB_ROOT/../../lib" 2>/dev/null && pwd)}"
    [[ -f "$_CB_LIB/solution_version.sh" ]] && source "$_CB_LIB/solution_version.sh"
  fi
  if ! declare -f sv_capture_installed_version &>/dev/null; then
    return 1
  fi
  sv="$(sv_capture_installed_version CONTRABASS "${TOKEN_ENV_FILE:-}" 2>/dev/null || true)"
  if [[ -z "$sv" ]] && { [[ "${CONTRABASS_AUTH_MODE:-}" == "token" ]] || [[ -n "${ACCESS_TOKEN:-}" ]]; }; then
    if declare -f cb_ensure_token_and_curl_opts &>/dev/null; then
      TOKEN_QUIET=1 CB_COMMON_QUIET=1 cb_ensure_token_and_curl_opts ensure_valid_token 2>/dev/null || true
      sv="$(sv_capture_installed_version CONTRABASS "${TOKEN_ENV_FILE:-}" 2>/dev/null || true)"
    fi
  fi
  [[ -z "$sv" ]] && sv="${SOLUTION_VERSION_CONTRABASS:-${SOLUTION_VERSION:-}}"
  [[ -n "$sv" ]] && printf '%s' "$sv"
}

_cb_print_current_env_contrabass() {
  local sv=""
  sv="$(_cb_fetch_contrabass_solution_version 2>/dev/null || true)"
  [[ -z "$sv" ]] && sv="(조회 실패)"
  local _ver_disp="$sv"
  if [[ "$sv" != "(조회 실패)" && "$sv" != v* ]]; then
    _ver_disp="v${sv}"
  fi
  echo ""
  local _gen_ver="${SOLUTION_VERSION:-}"
  if [[ -z "$_gen_ver" ]]; then
    _gen_ver="(조회 실패)"
  elif [[ "$_gen_ver" != v* ]]; then
    _gen_ver="v${_gen_ver}"
  fi
  echo "📌 테스트 환경 정보"
  printf '  • %-29s : ' "SOLUTION_VERSION_CONTRABASS"
  echo -e "${PURPLE}${_ver_disp}${NC}"
  printf '  • %-29s : ' "SOLUTION_VERSION"
  echo -e "${PURPLE}${_gen_ver}${NC}"
  printf '  • %-29s : ' "DOMAIN"
  echo -e "${PURPLE}${DOMAIN:-}${NC}"
  local _proj_disp=""
  if [[ -n "${PROJECT_ID:-}" ]]; then
    if [[ -n "${PROJECT_NAME:-}" && "${PROJECT_NAME}" != "${PROJECT_ID}" ]]; then
      _proj_disp="${PROJECT_NAME} (${PROJECT_ID})"
    else
      _proj_disp="${PROJECT_ID}"
    fi
  fi
  printf '  • %-29s : ' "PROJECT"
  echo -e "${PURPLE}${_proj_disp}${NC}"
  if declare -f _cb_profile_format_enabled_for_menu &>/dev/null; then
    local _cb_svc_disp
    _cb_svc_disp="$(_cb_profile_format_enabled_for_menu)"
    printf '  • %-29s : ' "SERVICES"
    if [[ -n "$_cb_svc_disp" ]]; then
      echo -e "${PURPLE}${_cb_svc_disp}${NC}"
    else
      echo -e "${YELLOW:-}(활성 서비스 없음)${NC}"
    fi
  fi
  printf '  • %-29s : ' "PREFIX"
  echo -e "${PURPLE}$(cb_res_prefix)${NC}"
  echo ""
}

# 생성·삭제 서브메뉴 전용 안내 (create | delete)
_cb_print_contrabass_test_guide() {
  local mode="${1:-}"
  case "$mode" in
    create|delete) ;;
    *) return 0 ;;
  esac
  echo "ℹ️ 테스트 가이드"
  case "$mode" in
    create)
      echo -e "   ${YELLOW:-}• 리소스 생성 테스트를 처음 수행하는 경우, 사전조건 리소스 생성이 선행되어야 합니다.${NC:-}"
      echo "   • 전체 실행은 [22] 서비스 구성 설정에서 활성화된 서비스만 대상으로 수행됩니다."
      ;;
    delete)
      echo "   • 일괄 삭제 시 활성화된 서비스의 테스트 리소스를 먼저 삭제한 후, 사전조건 리소스를 삭제합니다."
      echo "   • 전체 실행은 [22] 서비스 구성 설정에서 활성화된 서비스만 대상으로 수행됩니다."
      ;;
  esac
  echo ""
}

# read → echo "" → 아래 메시지 줄까지 합쳐 n줄 지운 뒤 Select 재표시
_cb_redraw_prompt_lines() {
  local n="${1:-3}"
  printf '\033[%dA\r\033[0J' "$n"
}

_cb_redraw_menu_prompt_after_invalid() {
  _cb_redraw_prompt_lines 3
}

start_contrabass_token_daemon() {
    if ! declare -f contrabass_cookie_auth_active &>/dev/null; then
      local _f="${CB_COMMON_DIR:-${SCRIPTS_COMMON_DIR:-$CB_ROOT/scripts/common}}/cb_common.sh"
      # shellcheck source=/dev/null
      [[ -f "$_f" ]] && source "$_f"
    fi
    if declare -f contrabass_cookie_auth_active &>/dev/null && contrabass_cookie_auth_active; then
        token_log "ℹ️ AUTH_COOKIE 인증 모드이므로 토큰 데몬을 건너뜁니다."
        return 0
    fi
    if [[ -n "$TOKEN_REFRESH_PID" ]] && kill -0 "$TOKEN_REFRESH_PID" 2>/dev/null; then
        token_print_already_running "$TOKEN_REFRESH_PID"
        return 0
    fi
    start_token_daemon
}

stop_contrabass_token_daemon() {
    if ! declare -f contrabass_cookie_auth_active &>/dev/null; then
      local _f="${CB_COMMON_DIR:-${SCRIPTS_COMMON_DIR:-$CB_ROOT/scripts/common}}/cb_common.sh"
      # shellcheck source=/dev/null
      [[ -f "$_f" ]] && source "$_f"
    fi
    if declare -f contrabass_cookie_auth_active &>/dev/null && contrabass_cookie_auth_active; then
        return 0
    fi
    if [[ -z "$TOKEN_REFRESH_PID" ]] && [[ -f "$LOG_ROOT/token_daemon_contrabass.pid" ]]; then
        TOKEN_REFRESH_PID=$(cat "$LOG_ROOT/token_daemon_contrabass.pid" 2>/dev/null)
    fi
    stop_token_daemon "$LOG_ROOT" "token_cli.sh daemon"
}

_cb_exit_test() {
  export SUPPRESS_CLEANUP_MESSAGE=1
  exit 0
}

contrabass_main() {
  source "$CB_COMMON_DIR/cb_common.sh"
  SCRIPT_DIR="$CB_SCRIPT_DIR"

  if ! declare -f fetch_installed_solution_version &>/dev/null; then
    _CB_LIB="${LIB_ROOT:-$(cd "$CB_ROOT/../../lib" 2>/dev/null && pwd)}"
    [[ -f "$_CB_LIB/solution_version.sh" ]] && source "$_CB_LIB/solution_version.sh"
  fi

  # shellcheck source=/dev/null
  [[ -f "$CB_COMMON_DIR/cb_ids_manager.sh" ]] && source "$CB_COMMON_DIR/cb_ids_manager.sh"
  cb_ids_env_bootstrap_at_entry "$CB_ROOT" "ids.contrabass.env"
  # ids에 남은 빈 CUSTOMER_VOL_TYPE_* export가 위저드(env.sh) 값을 덮어쓰는 것을 막음 (배치 시 볼륨 타입 선택 스킵 등)
  if [[ -f "${TOKEN_ENV_FILE:-}" ]]; then
    # shellcheck source=/dev/null
    source "$TOKEN_ENV_FILE"
  fi

  source "$CB_PROFILE_DIR/cb_service_profile.sh"
  cb_service_profile_load
  echo "✅ cb_service_profile.env 로드 완료"
  source "$CB_MENU_DIR/cb_create_menu.sh"
  # 리소스 선택 스크립트는 cb_create_preconditions 보다 먼저 로드 (볼륨 타입 선택은 테스트 설정 위저드)
  source "$CB_MENU_DIR/cb_select_provider.sh"
  source "$CB_MENU_DIR/cb_select_project.sh"
  source "$CB_MENU_DIR/cb_select_image.sh"
  source "$CB_MENU_DIR/cb_upload_image.sh"
  # 사전조건: 메뉴는 cb_create_preconditions.sh 만 로드 (cb_create_preconditions-edit.sh 미사용)
  source "$CB_CREATE_DIR/cb_create_preconditions.sh"
  source "$CB_CREATE_DIR/cb_create_nova.sh"
  source "$CB_CREATE_DIR/cb_create_cinder.sh"
  source "$CB_CREATE_DIR/cb_create_keystone.sh"
  source "$CB_CREATE_DIR/cb_create_swift.sh"
  source "$CB_CREATE_DIR/cb_create_octavia.sh"
  source "$CB_CREATE_DIR/cb_create_barbican.sh"
  source "$CB_DELETE_DIR/cb_delete_all.sh"
  source "$CB_DELETE_DIR/cb_delete_preconditions.sh"
  source "$CB_DELETE_DIR/cb_delete_nova.sh"
  source "$CB_DELETE_DIR/cb_delete_cinder.sh"
  source "$CB_DELETE_DIR/cb_delete_octavia.sh"
  source "$CB_DELETE_DIR/cb_delete_barbican.sh"
  source "$CB_DELETE_DIR/cb_delete_keystone.sh"
  source "$CB_DELETE_DIR/cb_delete_swift.sh"
  source "$CB_MENU_DIR/cb_delete_menu.sh"

  while true; do
    if [[ "${_CB_FIRST_MENU:-true}" == "true" ]]; then
      _CB_FIRST_MENU=false
      _cb_menu_delay="${CB_CONTRABASS_MAIN_MENU_DELAY_SEC:-0}"
      if [[ "$_cb_menu_delay" =~ ^[0-9]+$ ]] && (( _cb_menu_delay > 0 )); then
        echo "⏳ 메인 화면 전 ${_cb_menu_delay}초 대기 (토큰 동기화 등 — 끄려면 CB_CONTRABASS_MAIN_MENU_DELAY_SEC=0)"
        sleep "$_cb_menu_delay"
      fi
    fi
    if [[ "${_CB_MAIN_SKIP_FULL_PAINT:-}" != "true" ]]; then
      clear
      print_header
      echo -e "📍 제품: ${PRODUCT:-CONTRABASS} ｜ 환경: $(ui_auth_context_label) ｜ 메인 메뉴"
      _cb_print_current_env_contrabass
      ui_divider thin
      echo "▶  실행할 작업을 선택하세요."
      ui_divider thin
      echo ""
      echo "📋 테스트 실행"
      echo -e "  ${CYAN}[1]${NC} 테스트 리소스 생성"
      echo -e "  ${CYAN}[2]${NC} 테스트 리소스 삭제"
      echo ""
      echo "🛠️ 관리 메뉴"
      echo -e "  ${CYAN}[21]${NC} 환경 설정"
      echo -e "  ${CYAN}[22]${NC} 서비스 구성 설정"
      echo -e "  ${CYAN}[23]${NC} 저장된 리소스 ID 보기"
      echo -e "  ${CYAN}[24]${NC} 리소스 ID 초기화"
      echo -e "  ${CYAN}[25]${NC} 로그 확인"
      echo -e "  ${CYAN}[26]${NC} 잔여 리소스 삭제"
      echo -e "  ${CYAN}[27]${NC} 이미지 업로드"
      echo ""
      echo "🔙 이동"
      echo -e "  ${CYAN}[9]${NC} 이전 메뉴로 돌아가기"
      echo -e "  ${CYAN}[0]${NC} 제품 선택으로 나가기"
      echo ""
    else
      _CB_MAIN_SKIP_FULL_PAINT=false
    fi

    local choice=""
    while true; do
      cb_step_read_prompt "Select > " choice
      choice="${choice//[[:space:]]/}"
      echo ""
      case "$choice" in
        1|2|9|0|21|22|23|24|25|26|27) break ;;
        *)
          if [[ -z "$choice" ]]; then
            echo "⚠️ 입력이 비어 있습니다. 0, 1, 2, 9, 21~27 중에서 선택하세요."
          else
            echo "⚠️ 잘못된 입력입니다. 0, 1, 2, 9, 21~27 중에서 선택하세요."
          fi
          sleep 1.5
          _cb_redraw_menu_prompt_after_invalid
          ;;
      esac
    done

    case "$choice" in
      1)
        start_contrabass_token_daemon
        script_start_time=$(date +%s)
        create_resources "$script_start_time"
        [[ $? -eq 100 ]] && return 100
        ;;
      2)
        start_contrabass_token_daemon
        contrabass_delete_resources_menu
        [[ $? -eq 100 ]] && return 100
        ;;
      21|22|23|24|25)
        _cb_submenu_admin_dispatch "$choice"
        [[ $? -eq 100 ]] && return 100
        ;;
      26)
        script_start_time=$(date +%s)
        delete_all_resources "$script_start_time"
        ;;
      27)
        start_contrabass_token_daemon
        script_start_time=$(date +%s)
        upload_contrabass_image "$script_start_time"
        ;;
      9) return 1 ;;
      0) _cb_exit_test ;;
    esac
  done
}
