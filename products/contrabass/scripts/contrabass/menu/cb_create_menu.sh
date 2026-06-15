#!/bin/bash
# Contrabass 리소스 생성 서브메뉴 (cb_main이 source 후 create_resources 호출)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_CREATE_DIR="${CB_CREATE_DIR:-$(dirname "$SCRIPT_DIR")}"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$(dirname "$SCRIPT_DIR")")")}/config/ids/ids.contrabass.env"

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

# 생성/삭제 서브메뉴 [21]~[24] 공통 (cb_delete_menu.sh 에서도 호출)
_cb_submenu_admin_dispatch() {
  case "$1" in
    21) return 100 ;;
    22)
      cb_service_profile_menu
      cb_service_profile_load
      ;;
    23) clear_ids_env ;;
    24)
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

# 리소스 ID 초기화 — ids.contrabass.env
clear_ids_env() {
  if [[ -f "$IDS_FILE" ]]; then
    echo "# ids.env file cleared at $(date '+%Y-%m-%d %H:%M:%S')" > "$IDS_FILE"
    echo "# This file contains exported resource IDs for Contrabass testing" >> "$IDS_FILE"
    echo "" >> "$IDS_FILE"
    echo "✅ ids.contrabass.env 파일 내용이 삭제되었습니다."
    sleep 1
    return 0
  fi
  echo "⚠️ ids.contrabass.env 파일이 존재하지 않습니다."
  echo "   경로: $IDS_FILE"
  sleep 2
  return 1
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

  # 배치 중간 단계는 요약 후 Enter 생략, 마지막 단계만 대기(CB_BATCH_FINAL_STEP=1)
  local -a _cb_batch_service_keys=()
  for k in "${CB_PROFILE_SERVICE_KEYS[@]}"; do
    [[ " ${CB_ENABLED_SERVICES} " == *" $k "* ]] || continue
    case "$k" in
      nova|cinder|keystone|swift|octavia|barbican) _cb_batch_service_keys+=("$k") ;;
    esac
  done

  export CB_BATCH_CREATE_RESOURCES=1
  unset CB_TC_REPORT_BATCH_ENV_DONE
  if [[ ${#_cb_batch_service_keys[@]} -eq 0 ]]; then
    export CB_BATCH_FINAL_STEP=1
  fi
  _cb_ensure_create_preconditions_loaded
  create_preconditions "$script_start_time" || {
    local _rc=$?
    unset CB_BATCH_FINAL_STEP CB_BATCH_CREATE_RESOURCES CB_TC_REPORT_BATCH_ENV_DONE
    [[ $_rc -eq 2 ]] && return 0
    return $_rc
  }
  unset CB_BATCH_FINAL_STEP

  if [[ ${#_cb_batch_service_keys[@]} -eq 0 ]]; then
    echo ""
    echo "⚠️ 프로필에 활성 서비스가 없습니다. 사전조건만 수행했습니다. ([22] 서비스 구성)"
    if [[ "${CB_BATCH_CREATE_RESOURCES:-}" != "1" ]]; then
      cb_step_read_enter_to_continue
    fi
    unset CB_BATCH_CREATE_RESOURCES
    unset CB_TC_REPORT_BATCH_ENV_DONE
    return 0
  fi

  local _cb_bi=0
  local _cb_bn=${#_cb_batch_service_keys[@]}
  for k in "${_cb_batch_service_keys[@]}"; do
    _cb_bi=$((_cb_bi + 1))
    unset CB_BATCH_FINAL_STEP
    [[ $_cb_bi -eq $_cb_bn ]] && export CB_BATCH_FINAL_STEP=1
    case "$k" in
      nova)
        create_nova_resources "$script_start_time" || {
          local _rc=$?
          unset CB_BATCH_CREATE_RESOURCES CB_BATCH_FINAL_STEP CB_TC_REPORT_BATCH_ENV_DONE
          [[ $_rc -eq 2 ]] && return 0
          return $_rc
        }
        ;;
      cinder)
        create_cinder_resources "$script_start_time" || {
          local _rc=$?
          unset CB_BATCH_CREATE_RESOURCES CB_BATCH_FINAL_STEP CB_TC_REPORT_BATCH_ENV_DONE
          [[ $_rc -eq 2 ]] && return 0
          return $_rc
        }
        ;;
      keystone)
        create_keystone_resources "$script_start_time" || {
          local _rc=$?
          unset CB_BATCH_CREATE_RESOURCES CB_BATCH_FINAL_STEP CB_TC_REPORT_BATCH_ENV_DONE
          [[ $_rc -eq 2 ]] && return 0
          return $_rc
        }
        ;;
      swift)
        create_swift_resources "$script_start_time" || {
          local _rc=$?
          unset CB_BATCH_CREATE_RESOURCES CB_BATCH_FINAL_STEP CB_TC_REPORT_BATCH_ENV_DONE
          [[ $_rc -eq 2 ]] && return 0
          return $_rc
        }
        ;;
      octavia)
        create_octavia_resources "$script_start_time" || {
          local _rc=$?
          unset CB_BATCH_CREATE_RESOURCES CB_BATCH_FINAL_STEP CB_TC_REPORT_BATCH_ENV_DONE
          [[ $_rc -eq 2 ]] && return 0
          return $_rc
        }
        ;;
      barbican)
        if ! declare -f create_barbican_resources &>/dev/null; then
          [[ -f "$CB_CREATE_DIR/cb_create_barbican.sh" ]] && source "$CB_CREATE_DIR/cb_create_barbican.sh"
        fi
        if declare -f create_barbican_resources &>/dev/null; then
          create_barbican_resources "$script_start_time" || {
            local _rc=$?
            unset CB_BATCH_CREATE_RESOURCES CB_BATCH_FINAL_STEP CB_TC_REPORT_BATCH_ENV_DONE
            [[ $_rc -eq 2 ]] && return 0
            return $_rc
          }
        else
          echo "❌ Barbican 생성 스크립트를 불러올 수 없습니다."
          sleep 2
        fi
        ;;
    esac
  done
  unset CB_BATCH_CREATE_RESOURCES
  unset CB_BATCH_FINAL_STEP
  unset CB_TC_REPORT_BATCH_ENV_DONE
}

create_resources() {
  local script_start_time="${1:-$(date +%s)}"

  while true; do
    clear
    print_header
    echo -e "📍 제품: ${PRODUCT:-CONTRABASS} ｜ 환경: $(ui_auth_context_label) ｜ 리소스 생성"
    _cb_print_current_env_contrabass
    _cb_print_contrabass_test_guide create
    ui_divider thin 100
    echo " ▶  실행할 작업을 선택하세요."
    ui_divider thin 100
    echo ""
    echo " 🛠️ 관리 메뉴"
    echo -e "  ${CYAN}[21]${NC} 환경 설정"
    echo -e "  ${CYAN}[22]${NC} 서비스 구성 설정"
    echo -e "  ${CYAN}[23]${NC} 리소스 ID 초기화"
    echo -e "  ${CYAN}[24]${NC} 로그 확인"
    echo ""
    echo " 📋 테스트 실행"
    echo -e "  ${CYAN}[1]${NC} 사전조건 리소스 생성"
    echo -e "  ${CYAN}[2]${NC} Nova"
    echo -e "  ${CYAN}[3]${NC} Cinder"
    echo -e "  ${CYAN}[4]${NC} Keystone"
    echo -e "  ${CYAN}[5]${NC} Swift"
    echo -e "  ${CYAN}[6]${NC} Octavia"
    echo -e "  ${CYAN}[7]${NC} Barbican"
    echo ""
    echo " 🚀 일괄 실행"
    echo -e "  ${CYAN}[8]${NC} 생성 테스트 전체 실행"
    echo ""
    echo " 🔙 이동"
    echo -e "  ${CYAN}[9]${NC} 이전 메뉴로 돌아가기"
    echo -e "  ${CYAN}[0]${NC} 제품 선택으로 나가기"
    echo ""

    local resource_choice=""
    while true; do
      cb_step_read_prompt "Select > " resource_choice
      resource_choice="${resource_choice//[[:space:]]/}"
      echo ""
      case "$resource_choice" in
        0|1|2|3|4|5|6|7|8|9|21|22|23|24) break ;;
        *)
          if [[ -z "$resource_choice" ]]; then
            echo "⚠️ 입력이 비어 있습니다. 0~9, 21~24 중에서 선택하세요."
          else
            echo "⚠️ 잘못된 입력입니다. 0~9, 21~24 중에서 선택하세요."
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
        create_preconditions "$script_start_time"
        ;;
      2) create_nova_resources "$script_start_time" ;;
      3) create_cinder_resources "$script_start_time" ;;
      4) create_keystone_resources "$script_start_time" ;;
      5) create_swift_resources "$script_start_time" ;;
      6) create_octavia_resources "$script_start_time" ;;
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
        create_barbican_resources "$script_start_time"
        ;;
      8) create_resources_batch "$script_start_time" ;;
      21|22|23|24)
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
