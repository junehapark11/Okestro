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
  echo "📌 테스트 환경 정보"
  printf '  • %-10s : ' "VERSION"
  echo -e "${PURPLE}${_ver_disp}${NC}"
  printf '  • %-10s : ' "DOMAIN"
  echo -e "${PURPLE}${DOMAIN:-}${NC}"
  printf '  • %-10s : ' "PROJECT_ID"
  echo -e "${PURPLE}${PROJECT_ID:-}${NC}"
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

# 활성 서비스 역순 삭제 후 사전조건 삭제 (create_resources_batch 와 대칭, cb_service_profile.env 주석과 동일 규칙)
delete_resources_batch() {
  local script_start_time="${1:-$(date +%s)}"
  local k i

  if ! declare -p CB_PROFILE_SERVICE_KEYS &>/dev/null 2>&1; then
    echo "❌ 서비스 프로필 배열이 없습니다. contrabass_main에서 cb_service_profile.sh 로드 순서를 확인하세요."
    sleep 2
    return 1
  fi

  echo ""
  echo "▶ 배치 삭제: (1) 프로필에 켜진 서비스 역순 → (2) 사전조건"
  echo "   활성 서비스: ${CB_ENABLED_SERVICES:-없음}"
  echo ""

  if [[ -z "${CB_ENABLED_SERVICES:-}" ]]; then
    echo "⚠️ 프로필에 활성 서비스가 없습니다. 사전조건만 삭제합니다. ([4] 서비스 구성)"
    echo ""
    delete_preconditions_resources "$script_start_time"
    return 0
  fi

  for (( i=${#CB_PROFILE_SERVICE_KEYS[@]} - 1; i >= 0; i-- )); do
    k="${CB_PROFILE_SERVICE_KEYS[$i]}"
    [[ " ${CB_ENABLED_SERVICES} " == *" $k "* ]] || continue
    case "$k" in
      nova) delete_nova_resources "$script_start_time" ;;
      cinder) delete_cinder_resources "$script_start_time" ;;
      keystone) delete_keystone_resources "$script_start_time" ;;
      swift) delete_swift_resources "$script_start_time" ;;
      octavia) delete_octavia_resources "$script_start_time" ;;
      barbican)
        if declare -f delete_barbican_resources &>/dev/null; then
          delete_barbican_resources "$script_start_time"
        else
          echo "❌ Barbican 삭제 스크립트를 불러올 수 없습니다."
          sleep 2
        fi
        ;;
    esac
  done

  delete_preconditions_resources "$script_start_time"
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
    echo "✅ ids.contrabass.env 로드 완료"
  fi

  local _CB_PROFILE_ENV="${CB_ROOT}/config/cb_service_profile.env"
  if [[ -f "$_CB_PROFILE_ENV" ]]; then
    # shellcheck source=/dev/null
    source "$_CB_PROFILE_ENV"
    echo "✅ cb_service_profile.env 로드 완료"
  else
    export CB_ENABLED_SERVICES="${CB_ENABLED_SERVICES:-nova cinder keystone swift octavia barbican}"
  fi

  source "$SCRIPT_DIR/cb_service_profile.sh"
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
    if [[ "${_CB_FIRST_MENU:-true}" == "true" ]]; then
      _CB_FIRST_MENU=false
      _cb_menu_delay="${CB_CONTRABASS_MAIN_MENU_DELAY_SEC:-0}"
      if [[ "$_cb_menu_delay" =~ ^[0-9]+$ ]] && (( _cb_menu_delay > 0 )); then
        echo "⏳ 메인 화면 전 ${_cb_menu_delay}초 대기 (토큰 동기화 등 — 끄려면 CB_CONTRABASS_MAIN_MENU_DELAY_SEC=0)"
        sleep "$_cb_menu_delay"
      fi
    fi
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
    echo ""
    echo " 📊 결과 확인"
    echo -e "  ${CYAN}[5]${NC} 로그 확인"
    echo ""
    echo " 🔙 이동"
    echo -e "  ${CYAN}[9]${NC} 이전 메뉴로 돌아가기"
    echo -e "  ${CYAN}[0]${NC} 제품 선택으로 나가기"
    echo ""

    read -rp "Select > " choice
    choice="${choice//[[:space:]]/}"
    echo ""

    case "$choice" in
      1)
        start_contrabass_token_daemon
        script_start_time=$(date +%s)
        create_resources "$script_start_time" 
        ;;
      2)
        start_contrabass_token_daemon
        while true; do
          clear
          print_header
          echo -e "📍 제품: ${PRODUCT:-CONTRABASS} ｜ 환경: $(ui_auth_context_label) ｜ 리소스 삭제"
          _cb_print_current_env_contrabass
          ui_divider thin 100
          echo " ▶  실행할 작업을 선택하세요."
          ui_divider thin 100
          echo ""
          echo " 🧩 필수"
          echo -e " ${CYAN}[1]${NC} 사전조건 리소스 삭제"
          echo ""
          echo " ⚙️ 서비스별 실행"
          echo -e " ${CYAN}[2]${NC} Nova"
          echo -e " ${CYAN}[3]${NC} Cinder"
          echo -e " ${CYAN}[4]${NC} Keystone"
          echo -e " ${CYAN}[5]${NC} Swift"
          echo -e " ${CYAN}[6]${NC} Octavia"
          echo -e " ${CYAN}[7]${NC} Barbican"
          echo ""
          echo " 🚀 일괄 실행"
          echo -e " ${CYAN}[8]${NC} 활성 서비스 전체 삭제 (역순 → 사전조건)"
          echo ""
          echo " 📋 ids.contrabass.env (세트 순회)"
          echo -e " ${CYAN}[9]${NC} 잔여 리소스 삭제 — delete_all_resources"
          echo "     · 파일 내 블록(# Created at …)마다 export ID를 읽어 잔여 리소스 삭제"
          echo ""
          echo " ↩️ 이동"
          echo -e " ${CYAN}[10]${NC} 이전 메뉴로 돌아가기"
          echo -e " ${CYAN}[0]${NC} 솔루션 선택으로 나가기"
          echo ""

          read -rp "Select > " delete_choice
          delete_choice="${delete_choice//[[:space:]]/}"
          echo ""

          case "$delete_choice" in
            1)
              script_start_time=$(date +%s)
              delete_preconditions_resources "$script_start_time"
              ;;
            2)
              script_start_time=$(date +%s)
              delete_nova_resources "$script_start_time"
              ;;
            3)
              script_start_time=$(date +%s)
              delete_cinder_resources "$script_start_time"
              ;;
            4)
              script_start_time=$(date +%s)
              delete_keystone_resources "$script_start_time"
              ;;
            5)
              script_start_time=$(date +%s)
              delete_swift_resources "$script_start_time"
              ;;
            6)
              script_start_time=$(date +%s)
              delete_octavia_resources "$script_start_time"
              ;;
            7)
              script_start_time=$(date +%s)
              delete_barbican_resources "$script_start_time"
              ;;
            8)
              script_start_time=$(date +%s)
              delete_resources_batch "$script_start_time"
              ;;
            9)
              script_start_time=$(date +%s)
              delete_all_resources "$script_start_time"
              ;;
            10)
              break
              ;;
            0)
              _cb_exit_test
              ;;
            *)
              echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
              sleep 1
              ;;
          esac
        done
        ;;
      3) clear_ids_env ;;
      4) cb_service_profile_menu ;;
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
      9) return 1 ;;
      0) _cb_exit_test ;;
      *)
        if [[ -z "$choice" ]]; then
          echo "⚠️ 입력이 비어 있습니다. 0, 1, 2, 3, 4, 5, 9 중에서 선택하세요."
        else
          echo "⚠️ 잘못된 입력입니다. 0, 1, 2, 3, 4, 5, 9 중에서 선택하세요."
        fi
        sleep 2
        ;;
    esac
  done
}
