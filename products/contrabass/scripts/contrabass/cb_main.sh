#!/bin/bash
# cb_main.sh - Contrabass 메인 흐름 (모듈 로딩, 자원 생성/삭제 메뉴)

CB_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="$CB_SCRIPT_DIR"
CB_COMMON_DIR="$CB_SCRIPT_ROOT/common"
CB_MENU_DIR="${CB_MENU_DIR:-$CB_SCRIPT_ROOT/menu}"
CB_CREATE_DIR="${CB_CREATE_DIR:-$CB_SCRIPT_ROOT/create}"
CB_DELETE_DIR="${CB_DELETE_DIR:-$CB_SCRIPT_ROOT/delete}"
CB_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_DIR")")}"
export CB_SCRIPT_ROOT CB_COMMON_DIR CB_MENU_DIR CB_CREATE_DIR CB_DELETE_DIR CB_ROOT
LOG_ROOT="${LOG_ROOT:-$(cd "$CB_ROOT/../.." 2>/dev/null && pwd)/logs}"

export TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-$CB_ROOT/config/env.sh}"
export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$LOG_ROOT/token_daemon_contrabass.pid}"
export TOKEN_CLI="${TOKEN_CLI:-${LIB_ROOT:-$(cd "$CB_ROOT/../../lib" 2>/dev/null && pwd)}/token_cli.sh}"

_CBLIB="${LIB_ROOT:-$(cd "$CB_ROOT/../../lib" 2>/dev/null && pwd)}"
if [[ -f "$_CBLIB/logger.sh" ]]; then
  # shellcheck source=/dev/null
  source "$_CBLIB/logger.sh"
fi
unset _CBLIB

# 메뉴 표시용: main.sh에서 선택한 CONTRABASS_AUTH_MODE를 우선 (남은 ACCESS_TOKEN만으로 Cookie 오인 방지)
_cb_contrabass_env_display() {
  if [[ -n "${ENVIRONMENT:-}" ]]; then
    printf '%s' "$ENVIRONMENT"
  elif [[ "${CONTRABASS_AUTH_MODE:-}" == "cookie" ]]; then
    printf '%s' "Cookie"
  elif [[ "${CONTRABASS_AUTH_MODE:-}" == "token" ]]; then
    printf '%s' "Token"
  elif [[ -n "${ACCESS_TOKEN:-}" ]]; then
    printf '%s' "ACCESS_TOKEN"
  elif [[ -n "${AUTH_COOKIE:-${COOKIE_HEADER:-}}" ]]; then
    printf '%s' "AUTH_COOKIE"
  else
    printf '%s' "?"
  fi
}

_cb_fetch_contrabass_solution_version() {
  if ! declare -f fetch_installed_solution_version &>/dev/null; then
    _CB_LIB="${LIB_ROOT:-$(cd "$CB_ROOT/../../lib" 2>/dev/null && pwd)}"
    [[ -f "$_CB_LIB/solution_version.sh" ]] && source "$_CB_LIB/solution_version.sh"
  fi
  if ! declare -f fetch_installed_solution_version &>/dev/null; then
    return 1
  fi
  local sv=""
  sv="$(fetch_installed_solution_version CONTRABASS 2>/dev/null || true)"
  if [[ -z "$sv" ]] && { [[ "${CONTRABASS_AUTH_MODE:-}" == "token" ]] || [[ -n "${ACCESS_TOKEN:-}" ]]; }; then
    if declare -f cb_ensure_token_and_curl_opts &>/dev/null; then
      TOKEN_QUIET=1 CB_COMMON_QUIET=1 cb_ensure_token_and_curl_opts ensure_valid_token 2>/dev/null || true
      sv="$(fetch_installed_solution_version CONTRABASS 2>/dev/null || true)"
    fi
  fi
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
  echo "📌 테스트 환경 정보"
  printf '  • %-10s : ' "VERSION"
  echo -e "${PURPLE}${_ver_disp}${NC}"
  printf '  • %-10s : ' "DOMAIN"
  echo -e "${PURPLE}${DOMAIN:-}${NC}"
  local _proj_disp=""
  if [[ -n "${PROJECT_ID:-}" ]]; then
    if [[ -n "${PROJECT_NAME:-}" && "${PROJECT_NAME}" != "${PROJECT_ID}" ]]; then
      _proj_disp="${PROJECT_NAME} (${PROJECT_ID})"
    else
      _proj_disp="${PROJECT_ID}"
    fi
  fi
  printf '  • %-10s : ' "PROJECT"
  echo -e "${PURPLE}${_proj_disp}${NC}"
  if declare -f _cb_profile_format_enabled_for_menu &>/dev/null; then
    local _cb_svc_disp
    _cb_svc_disp="$(_cb_profile_format_enabled_for_menu)"
    printf '  • %-10s : ' "SERVICES"
    if [[ -n "$_cb_svc_disp" ]]; then
      echo -e "${PURPLE}${_cb_svc_disp}${NC}"
    else
      echo -e "${YELLOW:-}(활성 서비스 없음)${NC}"
    fi
  fi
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
    if [[ -n "$TOKEN_REFRESH_PID" ]] && kill -0 "$TOKEN_REFRESH_PID" 2>/dev/null; then
        token_print_already_running "$TOKEN_REFRESH_PID"
        return 0
    fi
    start_token_daemon
}

stop_contrabass_token_daemon() {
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

  local _IDS_FILE="${CB_ROOT}/config/ids/ids.contrabass.env"
  if [[ ! -f "$_IDS_FILE" ]]; then
    mkdir -p "$(dirname "$_IDS_FILE")"
    {
      echo "# ids.contrabass.env — Contrabass 리소스 ID (사전조건 생성 시 추가됨)"
      echo "# 자동 생성: $(date '+%Y-%m-%d %H:%M:%S')"
      echo ""
    } > "$_IDS_FILE"
    echo ""
    echo "ℹ️ ids.contrabass.env 가 없어 최소 템플릿을 만들었습니다: $_IDS_FILE"
  fi
  if [[ -f "$_IDS_FILE" ]]; then
    # shellcheck source=/dev/null
    source "$_IDS_FILE"
    echo "✅ ids.contrabass.env 로드 완료"
  fi
  # ids에 남은 빈 CUSTOMER_VOLUME_TYPE_* export가 위저드(env.sh) 값을 덮어쓰는 것을 막음 (배치 시 볼륨 타입 선택 스킵 등)
  if [[ -f "${TOKEN_ENV_FILE:-}" ]]; then
    # shellcheck source=/dev/null
    source "$TOKEN_ENV_FILE"
  fi

  source "$CB_COMMON_DIR/cb_service_profile.sh"
  cb_service_profile_load
  echo "✅ cb_service_profile.env 로드 완료"
  source "$CB_MENU_DIR/cb_create_menu.sh"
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
  source "$CB_MENU_DIR/cb_select_provider.sh"
  source "$CB_MENU_DIR/cb_select_project.sh"
  source "$CB_MENU_DIR/cb_select_image.sh"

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
      ui_divider thin 100
      echo " ▶  실행할 작업을 선택하세요."
      ui_divider thin 100
      echo ""
      echo " 🧩 시나리오 실행"
      echo -e "  ${CYAN}[1]${NC} 테스트 리소스 생성"
      echo -e "  ${CYAN}[2]${NC} 테스트 리소스 삭제"
      echo ""
      echo " ⚙️ 설정 / 관리"
      echo -e "  ${CYAN}[3]${NC} 리소스 ID 초기화 (ids.contrabass.env)"
      echo -e "  ${CYAN}[4]${NC} 서비스 구성"
      echo -e "  ${CYAN}[5]${NC} 잔여 리소스 삭제"
      echo ""
      echo " 📊 결과 확인"
      echo -e "  ${CYAN}[6]${NC} 로그 확인"
      echo ""
      echo " 🔙 이동"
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
        1|2|3|4|5|6|9|0) break ;;
        *)
          if [[ -z "$choice" ]]; then
            echo "⚠️ 입력이 비어 있습니다. 0, 1, 2, 3, 4, 5, 6, 9 중에서 선택하세요."
          else
            echo "⚠️ 잘못된 입력입니다. 0, 1, 2, 3, 4, 5, 6, 9 중에서 선택하세요."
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
        ;;
      2)
        start_contrabass_token_daemon
        contrabass_delete_resources_menu
        ;;
      3)
        if clear_ids_env; then
          _cb_redraw_prompt_lines 3
        else
          _cb_redraw_prompt_lines 4
        fi
        _CB_MAIN_SKIP_FULL_PAINT=true
        continue
        ;;
      4) cb_service_profile_menu ;;
      5)
        start_contrabass_token_daemon
        script_start_time=$(date +%s)
        delete_all_resources "$script_start_time"
        ;;
      6)
        LOG_VIEW_PRODUCT=contrabass
        export LOG_VIEW_PRODUCT
        if declare -f show_logs >/dev/null 2>&1; then
          show_logs
        else
          echo "⚠️ 로그 메뉴를 불러올 수 없습니다 (lib/logger.sh)."
          sleep 2
        fi
        unset LOG_VIEW_PRODUCT
        ;;
      9) return 1 ;;
      0) _cb_exit_test ;;
    esac
  done
}
