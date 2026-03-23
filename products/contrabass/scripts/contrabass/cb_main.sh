#!/bin/bash
# cb_main.sh - Contrabass 메인 흐름 (모듈 로딩, 자원 생성/삭제 메뉴)

CB_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_DIR")")}"
LOG_ROOT="${LOG_ROOT:-$(cd "$CB_ROOT/../.." 2>/dev/null && pwd)/logs}"

export TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-$CB_ROOT/config/env.sh}"
export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$LOG_ROOT/token_daemon_contrabass.pid}"
export TOKEN_CLI="${TOKEN_CLI:-${LIB_ROOT:-$(cd "$CB_ROOT/../../lib" 2>/dev/null && pwd)}/token_cli.sh}"

# 메뉴 표시용: env.sh에 ENVIRONMENT가 없으면 인증 방식으로 추론 (Contrabass는 Viola와 달리 ENVIRONMENT 미기본)
_cb_contrabass_env_display() {
  if [[ -n "${ENVIRONMENT:-}" ]]; then
    printf '%s' "$ENVIRONMENT"
  elif [[ -n "${ACCESS_TOKEN:-}" ]]; then
    printf '%s' "ACCESS_TOKEN"
  elif [[ -n "${COOKIE_HEADER:-}" ]]; then
    printf '%s' "COOKIE_HEADER"
  else
    printf '%s' "?"
  fi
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
    echo ""
    echo -e " ${CYAN}[1]${NC} Create Resources"
    echo -e " ${CYAN}[2]${NC} Delete Resources"
    echo -e " ${CYAN}[3]${NC} Clear ids.contrabass.env"
    echo -e " ${CYAN}[4]${NC} Back"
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
          echo ""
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
      0) _cb_exit_test ;;
      *) echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요." ;;
    esac
  done
}
