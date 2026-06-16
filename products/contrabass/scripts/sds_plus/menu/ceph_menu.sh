#!/bin/bash
# CEPH (SDS+) create/delete 서브메뉴·공통 UI — ceph_main.sh 가 source
# 선행: CEPH_ROOT, CEPH_SCRIPT_DIR, ui.sh (ceph_main bootstrap)

if [[ "${CEPH_MENU_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi

CEPH_MENU_DIR="${CEPH_MENU_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
export CEPH_MENU_DIR

# create 서브메뉴 [A] RGW 포트 조회
# shellcheck source=/dev/null
[[ -f "$CEPH_SCRIPT_DIR/ceph_rgw_ports.sh" ]] && source "$CEPH_SCRIPT_DIR/ceph_rgw_ports.sh"

# cb_main 과 동일: 📍 제품 … ｜ 환경 … ｜ 화면명
_ceph_menu_title_line() {
  local screen="$1"
  echo -e "📍 제품: ${PRODUCT:-"CEPH (SDS+)"} ｜ 환경: $(ui_auth_context_label) ｜ $screen"
}

_ceph_exit_test() {
  export SUPPRESS_CLEANUP_MESSAGE=1
  exit 0
}

# Select 프롬프트 (tty 우선; cb_step_read_prompt 있으면 위임)
_ceph_read_prompt() {
  local prompt="$1" var="${2:-REPLY}"
  if declare -f cb_step_read_prompt &>/dev/null; then
    cb_step_read_prompt "$prompt" "$var"
  elif [[ -r /dev/tty ]]; then
    printf '%s' "$prompt" >/dev/tty
    IFS= read -r "$var" </dev/tty
  else
    read -rp "$prompt" "$var"
  fi
}

_ceph_redraw_prompt_lines() {
  local n="${1:-3}"
  printf '\033[%dA\r\033[0J' "$n"
}

_ceph_redraw_menu_prompt_after_invalid() {
  _ceph_redraw_prompt_lines 3
}

_ceph_press_enter() {
  read -rp "Press Enter to continue... " _
}

_ceph_fetch_solution_version() {
  if ! declare -f fetch_installed_solution_version &>/dev/null; then
    local _ver_lib
    _ver_lib="${LIB_ROOT:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/lib}"
    # shellcheck source=/dev/null
    [[ -f "$_ver_lib/solution_version.sh" ]] && source "$_ver_lib/solution_version.sh"
  fi
  declare -f fetch_installed_solution_version &>/dev/null || return 1
  local sv=""
  sv="$(fetch_installed_solution_version CEPH 2>/dev/null || true)"
  [[ -z "$sv" ]] && sv="$(fetch_installed_solution_version CONTRABASS 2>/dev/null || true)"
  [[ -n "$sv" ]] && printf '%s' "$sv"
}

_ceph_print_current_env() {
  local sv=""
  sv="$(_ceph_fetch_solution_version 2>/dev/null || true)"
  [[ -z "$sv" ]] && sv="(조회 실패)"
  local _ver_disp="$sv"
  if [[ "$sv" != "(조회 실패)" && "$sv" != v* ]]; then
    _ver_disp="v${sv}"
  fi
  if [[ "$sv" == "(조회 실패)" && -n "${SCRIPT_VERSION:-}" ]]; then
    _ver_disp="v${SCRIPT_VERSION#v}"
  fi
  local _pid="${CEPH_PROVIDER_ID:-}"
  local _pname="${CEPH_PROVIDER_NAME:-}"
  local _prov_disp=""
  if [[ -n "$_pid" ]]; then
    if [[ -n "$_pname" && "$_pname" != "$_pid" ]]; then
      _prov_disp="${_pname} (${_pid})"
    else
      _prov_disp="$_pid"
    fi
  fi
  echo ""
  echo "📌 테스트 환경 정보"
  printf '  • %-10s : ' "VERSION"
  echo -e "${PURPLE}${_ver_disp}${NC}"
  printf '  • %-10s : ' "DOMAIN"
  echo -e "${PURPLE}${CEPH_DOMAIN:-${DOMAIN:-}}${NC}"
  printf '  • %-10s : ' "PROVIDER"
  if [[ -n "$_prov_disp" ]]; then
    echo -e "${PURPLE}${_prov_disp}${NC}"
  else
    echo -e "${YELLOW:-}(not set)${NC}"
  fi
  echo ""
}

_ceph_ids_common_dir() {
  printf '%s' "${CEPH_ROOT}/scripts/common"
}

_ceph_ensure_ids_env() {
  declare -f cb_ids_env_show &>/dev/null && return 0
  local _d
  _d="$(_ceph_ids_common_dir)"
  # shellcheck source=/dev/null
  [[ -f "$_d/cb_ids_manager.sh" ]] && source "$_d/cb_ids_manager.sh"
}

# create/delete 서브메뉴 [21][22~24] (Ceph 전용 번호; Contrabass [22] 서비스 구성 없음)
_ceph_submenu_admin_dispatch() {
  _ceph_ensure_ids_env
  case "$1" in
    21) return 100 ;;
    22) cb_ids_env_show "$CEPH_ROOT" "ids.ceph.env" ;;
    23) cb_ids_env_clear "$CEPH_ROOT" "ids.ceph.env" ;;
    24)
      LOG_VIEW_PRODUCT=ceph
      export LOG_VIEW_PRODUCT
      if declare -f show_logs >/dev/null 2>&1; then
        show_logs
      else
        echo "⚠️ 로그 메뉴를 불러올 수 없습니다 (lib/logger.sh)."
        sleep 2
      fi
      unset LOG_VIEW_PRODUCT
      ;;
  esac
}

# 리소스 생성·삭제 서브메뉴 (Contrabass cb_create_menu / cb_delete_menu 톤)
_ceph_resource_submenu() {
  local mode="${1:-create}"
  local screen_label invalid_hint
  if [[ "$mode" == create ]]; then
    screen_label="리소스 생성"
    invalid_hint="0, 1~5, 9, A, 21, 22~24"
  else
    screen_label="리소스 삭제"
    invalid_hint="0, 1~5, 9, 21, 22~24"
  fi

  while true; do
    clear
    print_header
    _ceph_menu_title_line "$screen_label"
    _ceph_print_current_env
    ui_divider thin
    echo " ▶  실행할 작업을 선택하세요."
    ui_divider thin
    echo ""
    echo " 🛠️ 관리 메뉴"
    echo -e "  ${CYAN}[21]${NC} 환경 설정"
    echo -e "  ${CYAN}[22]${NC} 저장된 리소스 ID 보기"
    echo -e "  ${CYAN}[23]${NC} 리소스 ID 초기화"
    echo -e "  ${CYAN}[24]${NC} 로그 확인"
    echo ""
    echo " 📋 테스트 실행"
    echo -e "  ${CYAN}[1]${NC} Cluster — 클러스터·Pool"
    echo -e "  ${CYAN}[2]${NC} Block — RBD"
    echo -e "  ${CYAN}[3]${NC} File — CephFS"
    echo -e "  ${CYAN}[4]${NC} Object — RGW"
    echo -e "  ${CYAN}[5]${NC} Service — cluster service (NFS, MDS)"
    if [[ "$mode" == create ]]; then
      echo ""
      echo " 🔧 디버그"
      echo -e "  ${CYAN}[A]${NC} Check Ports — RGW 포트 조회 (테스트)"
    fi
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
      if [[ "$mode" == create ]]; then
        case "$choice" in
          0|1|2|3|4|5|9|21|22|23|24) break ;;
          A|a) break ;;
          *)
            if [[ -z "$choice" ]]; then
              echo "⚠️ 입력이 비어 있습니다. $invalid_hint 중에서 선택하세요."
            else
              echo "⚠️ 잘못된 입력입니다. $invalid_hint 중에서 선택하세요."
            fi
            sleep 1
            _ceph_redraw_menu_prompt_after_invalid
            ;;
        esac
      else
        case "$choice" in
          0|1|2|3|4|5|9|21|22|23|24) break ;;
          *)
            if [[ -z "$choice" ]]; then
              echo "⚠️ 입력이 비어 있습니다. $invalid_hint 중에서 선택하세요."
            else
              echo "⚠️ 잘못된 입력입니다. $invalid_hint 중에서 선택하세요."
            fi
            sleep 1
            _ceph_redraw_menu_prompt_after_invalid
            ;;
        esac
      fi
    done

    case "$choice" in
      1)
        clear
        if [[ "$mode" == create ]]; then create_cluster_resources; else delete_cluster_resources; fi
        _ceph_press_enter
        ;;
      2)
        clear
        if [[ "$mode" == create ]]; then create_block_resources; else delete_block_resources; fi
        _ceph_press_enter
        ;;
      3)
        clear
        if [[ "$mode" == create ]]; then create_file_resources; else delete_file_resources; fi
        _ceph_press_enter
        ;;
      4)
        clear
        if [[ "$mode" == create ]]; then create_object_resources; else delete_object_resources; fi
        _ceph_press_enter
        ;;
      5)
        clear
        if [[ "$mode" == create ]]; then create_service_resources; else delete_service_resources; fi
        _ceph_press_enter
        ;;
      A|a)
        [[ "$mode" != create ]] && continue
        clear
        check_rgw_ports
        _ceph_press_enter
        ;;
      21|22|23|24)
        _ceph_submenu_admin_dispatch "$choice"
        [[ $? -eq 100 ]] && return 100
        ;;
      9) return 0 ;;
      0) _ceph_exit_test ;;
    esac
  done
}

create_menu() { _ceph_resource_submenu create; }

delete_menu() { _ceph_resource_submenu delete; }

export CEPH_MENU_LOADED="true"
