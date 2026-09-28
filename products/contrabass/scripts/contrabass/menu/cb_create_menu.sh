#!/bin/bash
# Contrabass 리소스 생성 서브메뉴 (cb_main이 source 후 create_resources 호출)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_CREATE_DIR="${CB_CREATE_DIR:-$(dirname "$SCRIPT_DIR")}"
IDS_FILE="${CB_CONFIG_DIR:-${CB_ROOT:-$(dirname "$(dirname "$(dirname "$SCRIPT_DIR")")")}/config}/ids/ids.contrabass.env"

_cb_ensure_ids_env() {
  declare -f cb_ids_env_show &>/dev/null && return 0
  local _d="${CB_ROOT}/scripts/common"
  # shellcheck source=/dev/null
  [[ -f "$_d/cb_ids_manager.sh" ]] && source "$_d/cb_ids_manager.sh"
}
_cb_ensure_ids_env

# cb_main이 cb_create_preconditions.sh 를 먼저 source 하지 않은 경우(단독 로드·순서 이슈) 대비
_cb_ensure_create_preconditions_loaded() {
  declare -f create_preconditions &>/dev/null && return 0
  # shellcheck source=/dev/null
  [[ -f "$CB_CREATE_DIR/cb_create_preconditions.sh" ]] && source "$CB_CREATE_DIR/cb_create_preconditions.sh"
}

if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
elif [[ -f "${LIB_ROOT:-}/ui.sh" ]]; then
  source "${LIB_ROOT}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi

# 생성/삭제 서브메뉴 [21]~[25] 공통 (cb_delete_menu.sh 에서도 호출)
_cb_submenu_admin_dispatch() {
  _cb_ensure_ids_env
  case "$1" in
    21) return 100 ;;
    22)
      cb_service_profile_menu
      cb_service_profile_load
      ;;
    23) cb_ids_env_show "$CB_ROOT" "ids.contrabass.env" ;;
    24) cb_ids_env_clear "$CB_ROOT" "ids.contrabass.env" ;;
    25)
      LOG_VIEW_PRODUCT=contrabass
      export LOG_VIEW_PRODUCT
      if declare -f show_logs &>/dev/null; then
        show_logs
      else
        echo "⚠️ 로그 메뉴를 불러올 수 없습니다 (lib/logger.sh)."
        sleep 2
      fi
      unset LOG_VIEW_PRODUCT
      ;;
  esac
}

# 선행 실패로 시작하지 못한 선택 서비스 TC 를 BLOCK(raw SKIP)으로 남긴다.
# $1=rc $2=실패한 서비스 키  나머지=이번 배치에 켜진 서비스 키
_cb_create_batch_after_fail() {
  local rc="$1" failed="$2"
  shift 2
  local -a enabled=("$@")
  local -a started=(preconditions) unrun=()
  local k past=0
  if [[ "$failed" != "preconditions" ]]; then
    for k in "${enabled[@]}"; do
      started+=("$k")
      [[ "$k" == "$failed" ]] && break
    done
    for k in "${enabled[@]}"; do
      [[ "$past" -eq 1 ]] && unrun+=("$k")
      [[ "$k" == "$failed" ]] && past=1
    done
  elif ((${#enabled[@]} > 0)); then
    unrun=("${enabled[@]}")
  fi
  if [[ "$rc" -ne 2 && "${CB_TC_REPORT_BATCH_ENV_DONE:-}" == "1" && ${#unrun[@]} -gt 0 ]]; then
    if declare -F cb_tc_report_block_unstarted >/dev/null 2>&1; then
      cb_tc_report_block_unstarted "$failed" "${started[@]}" -- "${unrun[@]}"
    fi
  fi
  _cb_create_batch_finish "$rc"
}

# 배치 생성 종료 — CLI 취합 화면 + Enter, 플래그 정리
_cb_create_batch_finish() {
  local _rc="${1:-0}"
  if declare -F cb_batch_result_finish >/dev/null 2>&1; then
    cb_batch_result_finish
  fi
  unset CB_BATCH_CREATE_RESOURCES CB_BATCH_FINAL_STEP CB_TC_REPORT_BATCH_ENV_DONE
  [[ $_rc -eq 2 ]] && return 0
  return "$_rc"
}

# CB_ENABLED_SERVICES·CB_PROFILE_SERVICE_KEYS(cb_service_profile.sh) 순서: 사전조건 후 nova→…→barbican
create_resources_batch() {
  local script_start_time="${1:-$(date +%s)}"
  local k

  if ! declare -p CB_PROFILE_SERVICE_KEYS &>/dev/null 2>&1; then
    echo "❌ 서비스 프로필 배열이 없습니다. contrabass_main에서 cb_service_profile.sh 로드 순서를 확인하세요."
    sleep 2
    return 1
  fi
  ui_divider thick
  printf '\n▶ 배치 생성: (1) 사전조건 → (2) 프로필에 켜진 서비스 순서\n  활성 서비스: %s\n' "${CB_ENABLED_SERVICES:-없음}"
  ui_divider thick

  # 서비스 요약 Enter는 생략, 배치 종료 시 cb_batch_result_finish 에서만 대기
  local -a _cb_batch_service_keys=()
  for k in "${CB_PROFILE_SERVICE_KEYS[@]}"; do
    [[ " ${CB_ENABLED_SERVICES} " == *" $k "* ]] || continue
    case "$k" in
      nova|cinder|keystone|swift|octavia|barbican) _cb_batch_service_keys+=("$k") ;;
    esac
  done

  local -a _cb_batch_planned=("preconditions" "${_cb_batch_service_keys[@]}")
  if declare -F cb_batch_result_reset >/dev/null 2>&1; then
    cb_batch_result_reset CREATE "$script_start_time" "${_cb_batch_planned[@]}"
  fi

  export CB_BATCH_CREATE_RESOURCES=1
  unset CB_BATCH_FINAL_STEP
  unset CB_TC_REPORT_BATCH_ENV_DONE
  _cb_ensure_create_preconditions_loaded
  create_preconditions || {
    _cb_create_batch_after_fail $? preconditions "${_cb_batch_service_keys[@]}"
    return $?
  }

  if [[ ${#_cb_batch_service_keys[@]} -eq 0 ]]; then
    echo ""
    echo "⚠️ 프로필에 활성 서비스가 없습니다. 사전조건만 수행했습니다. ([22] 서비스 구성)"
    _cb_create_batch_finish 0
    return $?
  fi

  for k in "${_cb_batch_service_keys[@]}"; do
    case "$k" in
      nova)
        create_nova_resources || {
          _cb_create_batch_after_fail $? nova "${_cb_batch_service_keys[@]}"
          return $?
        }
        ;;
      cinder)
        create_cinder_resources || {
          _cb_create_batch_after_fail $? cinder "${_cb_batch_service_keys[@]}"
          return $?
        }
        ;;
      keystone)
        create_keystone_resources || {
          _cb_create_batch_after_fail $? keystone "${_cb_batch_service_keys[@]}"
          return $?
        }
        ;;
      swift)
        create_swift_resources || {
          _cb_create_batch_after_fail $? swift "${_cb_batch_service_keys[@]}"
          return $?
        }
        ;;
      octavia)
        create_octavia_resources || {
          _cb_create_batch_after_fail $? octavia "${_cb_batch_service_keys[@]}"
          return $?
        }
        ;;
      barbican)
        if ! declare -f create_barbican_resources &>/dev/null; then
          [[ -f "$CB_CREATE_DIR/cb_create_barbican.sh" ]] && source "$CB_CREATE_DIR/cb_create_barbican.sh"
        fi
        if declare -f create_barbican_resources &>/dev/null; then
          create_barbican_resources || {
            _cb_create_batch_after_fail $? barbican "${_cb_batch_service_keys[@]}"
            return $?
          }
        else
          echo "❌ Barbican 생성 스크립트를 불러올 수 없습니다."
          sleep 2
          _cb_create_batch_finish 1
          return $?
        fi
        ;;
    esac
  done
  _cb_create_batch_finish 0
}

create_resources() {
  local script_start_time="${1:-$(date +%s)}"

  while true; do
    clear
    print_header
    echo -e "📍 제품: ${PRODUCT:-CONTRABASS} ｜ 환경: $(ui_auth_context_label) ｜ 메인 메뉴 ｜ 리소스 생성"
    _cb_print_current_env_contrabass
    _cb_print_contrabass_test_guide create
    ui_divider thin
    echo "▶  실행할 작업을 선택하세요."
    ui_divider thin
    echo ""
    echo "📋 생성 테스트 실행"
    echo -e "  ${CYAN}[1]${NC} 사전조건 리소스 생성"
    echo -e "  ${CYAN}[2]${NC} Nova"
    echo -e "  ${CYAN}[3]${NC} Cinder"
    echo -e "  ${CYAN}[4]${NC} Keystone"
    echo -e "  ${CYAN}[5]${NC} Swift"
    echo -e "  ${CYAN}[6]${NC} Octavia"
    echo -e "  ${CYAN}[7]${NC} Barbican"
    echo ""
    echo "🚀 일괄 실행"
    echo -e "  ${CYAN}[8]${NC} 생성 테스트 전체 실행"
    echo ""
    echo "🛠️ 관리 메뉴"
    echo -e "  ${CYAN}[21]${NC} 환경 설정"
    echo -e "  ${CYAN}[22]${NC} 서비스 구성 설정"
    echo -e "  ${CYAN}[23]${NC} 저장된 리소스 ID 보기"
    echo -e "  ${CYAN}[24]${NC} 리소스 ID 초기화"
    echo -e "  ${CYAN}[25]${NC} 로그 확인"
    echo ""
    echo "🔙 이동"
    echo -e "  ${CYAN}[9]${NC} 이전 메뉴로 돌아가기"
    echo -e "  ${CYAN}[0]${NC} 제품 선택으로 나가기"
    echo ""

    local resource_choice=""
    while true; do
      cb_step_read_prompt "Select > " resource_choice
      resource_choice="${resource_choice//[[:space:]]/}"
      echo ""
      case "$resource_choice" in
        0|1|2|3|4|5|6|7|8|9|21|22|23|24|25) break ;;
        *)
          if [[ -z "$resource_choice" ]]; then
            echo "⚠️ 입력이 비어 있습니다. 0~9, 21~25 중에서 선택하세요."
          else
            echo "⚠️ 잘못된 입력입니다. 0~9, 21~25 중에서 선택하세요."
          fi
          sleep 1
          if declare -f _cb_redraw_menu_prompt_after_invalid &>/dev/null; then
            _cb_redraw_menu_prompt_after_invalid
          fi
          ;;
      esac
    done

    case "$resource_choice" in
      1)
        _cb_ensure_create_preconditions_loaded
        if ! declare -f create_preconditions &>/dev/null; then
          echo "❌ create_preconditions 를 불러올 수 없습니다. cb_create_preconditions.sh 경로를 확인하세요: $CB_CREATE_DIR/cb_create_preconditions.sh"
          sleep 2
          continue
        fi
        create_preconditions
        ;;
      2) create_nova_resources ;;
      3) create_cinder_resources ;;
      4) create_keystone_resources ;;
      5) create_swift_resources ;;
      6) create_octavia_resources ;;
      7)
        if ! declare -f create_barbican_resources &>/dev/null; then
          if [[ -f "$CB_CREATE_DIR/cb_create_barbican.sh" ]]; then
            source "$CB_CREATE_DIR/cb_create_barbican.sh"
          else
            echo "❌ cb_create_barbican.sh 파일을 찾을 수 없습니다."
            sleep 2
            continue
          fi
        fi
        create_barbican_resources
        ;;
      8) create_resources_batch "$script_start_time" ;;
      21|22|23|24|25)
        _cb_submenu_admin_dispatch "$resource_choice"
        [[ $? -eq 100 ]] && return 100
        ;;
      9) return 0 ;;
      0)
        export SUPPRESS_CLEANUP_MESSAGE=1
        exit 0
        ;;
    esac
  done
}
