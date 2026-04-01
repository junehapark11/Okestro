#!/bin/bash
# cb_main.sh - Contrabass 메인 흐름 (모듈 로딩, 자원 생성/삭제 메뉴)

CB_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_DIR")")}"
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

# 📌 현재 환경 (솔루션 버전 + DOMAIN + PROJECT_ID)
# main.sh에서 공급자/프로젝트/이미지 선택은 contrabass_main 진입 전에 실행되므로,
# solution_version.sh는 여기서도 지연 로드한다 (그렇지 않으면 fetch 미정의 → 항상 "(조회 실패)").
_cb_print_current_env_contrabass() {
  if ! declare -f fetch_installed_solution_version &>/dev/null; then
    _CB_LIB="${LIB_ROOT:-$(cd "$CB_ROOT/../../lib" 2>/dev/null && pwd)}"
    [[ -f "$_CB_LIB/solution_version.sh" ]] && source "$_CB_LIB/solution_version.sh"
  fi
  local sv=""
  if declare -f fetch_installed_solution_version &>/dev/null; then
    sv="$(fetch_installed_solution_version CONTRABASS 2>/dev/null || true)"
  fi
  [[ -z "$sv" ]] && sv="(조회 실패)"
  local _ver_disp="$sv"
  if [[ "$sv" != "(조회 실패)" && "$sv" != v* ]]; then
    _ver_disp="v${sv}"
  fi
  echo ""
  echo "📌 현재 환경"
  # 라벨 ASCII + printf %-10s 로 ':' 열 맞춤 (PROJECT_ID=10자 기준)
  printf '  • %-10s : ' "VERSION"
  echo -e "${PURPLE}${_ver_disp}${NC}"
  printf '  • %-10s : ' "DOMAIN"
  echo -e "${PURPLE}${DOMAIN:-}${NC}"
  printf '  • %-10s : ' "PROJECT_ID"
  echo -e "${PURPLE}${PROJECT_ID:-}${NC}"
  echo ""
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
    token_print_cleanup
}

_cb_exit_test() {
  export SUPPRESS_CLEANUP_MESSAGE=1
  [[ -f "$LOG_ROOT/token.log" ]] && rm -f "$LOG_ROOT/token.log"
  exit 0
}

contrabass_main() {
  SCRIPT_DIR="$CB_SCRIPT_DIR"
  source "$SCRIPT_DIR/cb_common.sh"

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
    echo ""
    echo "✅ ids.contrabass.env 파일이 로드되었습니다."
  fi

  source "$SCRIPT_DIR/cb_create_menu.sh"
  # 사전조건: 메뉴는 cb_create_preconditions.sh 만 로드 (cb_create_preconditions-edit.sh 미사용)
  source "$SCRIPT_DIR/cb_create_preconditions.sh"
  source "$SCRIPT_DIR/cb_create_nova.sh"
  source "$SCRIPT_DIR/cb_create_cinder.sh"
  source "$SCRIPT_DIR/cb_create_keystone.sh"
  source "$SCRIPT_DIR/cb_create_swift.sh"
  source "$SCRIPT_DIR/cb_create_octavia.sh"
  source "$SCRIPT_DIR/cb_create_barbican.sh"
  source "$SCRIPT_DIR/cb_delete_all.sh"
  source "$SCRIPT_DIR/cb_delete_preconditions.sh"
  source "$SCRIPT_DIR/cb_delete_nova.sh"
  source "$SCRIPT_DIR/cb_delete_cinder.sh"
  source "$SCRIPT_DIR/cb_delete_octavia.sh"
  source "$SCRIPT_DIR/cb_delete_barbican.sh"
  source "$SCRIPT_DIR/cb_delete_keystone.sh"
  source "$SCRIPT_DIR/cb_delete_swift.sh"
  source "$SCRIPT_DIR/cb_select_provider.sh"
  source "$SCRIPT_DIR/cb_select_project.sh"
  source "$SCRIPT_DIR/cb_select_image.sh"

  while true; do
    [[ "${_CB_FIRST_MENU:-true}" == "true" ]] && { sleep 5; _CB_FIRST_MENU=false; }
    clear
    print_header
    echo -e "📍 제품: ${PRODUCT:-CONTRABASS} ｜ 환경: $(_cb_contrabass_env_display) ｜ 메인 메뉴"
    _cb_print_current_env_contrabass
    echo -e " ${CYAN}[1]${NC} Create Resources"
    echo -e " ${CYAN}[2]${NC} Delete Resources"
    echo -e " ${CYAN}[3]${NC} Clear ids.contrabass.env"
    echo ""
    echo -e " ${CYAN}[4]${NC} Back"
    echo -e " ${CYAN}[5]${NC} log 확인"
    echo -e " ${CYAN}[0]${NC} Exit Test"
    echo ""

    read -rp "Select > " choice
    echo ""

    case "$choice" in
      1)
        start_contrabass_token_daemon
        script_start_time=$(date +%s)
        create_resources "$script_start_time" 
        ;;
      2)
        start_contrabass_token_daemon
        clear
        print_header
        while true; do
          echo ""
          echo -e "📍 제품: ${PRODUCT:-CONTRABASS} ｜ 환경: $(_cb_contrabass_env_display) ｜ Delete Resources"
          _cb_print_current_env_contrabass
          echo -e " ${CYAN}[1]${NC} Delete All Resources"
          echo -e " ${CYAN}[2]${NC} Delete Preconditions Only"
          echo -e " ${CYAN}[3]${NC} Delete Nova Only"
          echo -e " ${CYAN}[4]${NC} Delete Cinder Only"
          echo -e " ${CYAN}[5]${NC} Delete Octavia Only"
          echo -e " ${CYAN}[6]${NC} Delete Barbican Only"
          echo -e " ${CYAN}[7]${NC} Delete Keystone Only"
          echo -e " ${CYAN}[8]${NC} Delete Swift Only"
          echo -e " ${CYAN}[9]${NC} Back"
          echo -e " ${CYAN}[0]${NC} Exit Test"
          echo ""
          read -rp "Select Delete Option > " delete_choice
          echo ""
          
          case "$delete_choice" in
            1) 
              script_start_time=$(date +%s)
              delete_all_resources "$script_start_time" 
              ;;
            2) 
              script_start_time=$(date +%s)
              delete_preconditions_resources "$script_start_time" 
              ;;
            3) 
              script_start_time=$(date +%s)
              delete_nova_resources "$script_start_time" 
              ;;
            4) 
              script_start_time=$(date +%s)
              delete_cinder_resources "$script_start_time" 
              ;;
            5) 
              script_start_time=$(date +%s)
              delete_octavia_resources "$script_start_time" 
              ;;
            6) 
              script_start_time=$(date +%s)
              delete_barbican_resources "$script_start_time" 
              ;;
            7) 
              script_start_time=$(date +%s)
              delete_keystone_resources "$script_start_time" 
              ;;
            8) 
              script_start_time=$(date +%s)
              delete_swift_resources "$script_start_time" 
              ;;
            9)
              break ;;
            0)
              _cb_exit_test ;;
            *) echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요." ;;
          esac
        done
        ;;
      3) clear_ids_env ;;
      4) return 1 ;;
      5)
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
      0) _cb_exit_test ;;
      *) echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요." ;;
    esac
  done
}
