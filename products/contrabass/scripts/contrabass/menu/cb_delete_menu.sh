#!/bin/bash
# Contrabass 리소스 삭제 서브메뉴 (cb_main이 source 후 contrabass_delete_resources_menu 호출)

if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
elif [[ -f "${LIB_ROOT:-}/ui.sh" ]]; then
  source "${LIB_ROOT}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi

# 배치 삭제 종료 — CLI 취합 + Enter, 플래그 복원
_cb_delete_batch_finish() {
  local _old_batch_delete="${1:-}"
  local _old_batch_final="${2:-}"
  local _rc="${3:-0}"

  if declare -F cb_batch_result_finish >/dev/null 2>&1; then
    cb_batch_result_finish
  fi

  if [[ -n "$_old_batch_delete" ]]; then
    export CB_BATCH_DELETE_RESOURCES="$_old_batch_delete"
  else
    unset CB_BATCH_DELETE_RESOURCES
  fi
  if [[ -n "$_old_batch_final" ]]; then
    export CB_BATCH_FINAL_STEP="$_old_batch_final"
  else
    unset CB_BATCH_FINAL_STEP
  fi
  unset CB_TC_REPORT_BATCH_ENV_DONE
  [[ $_rc -eq 2 ]] && return 0
  return "$_rc"
}

# 활성 서비스 삭제 후 사전조건 삭제 (create_resources_batch 와 대칭)
# 생성 순서는 CB_PROFILE_SERVICE_KEYS(= nova→cinder→keystone→swift→octavia→barbican)이므로,
# 삭제는 그 역순을 고정 배열로 두어 프로필 키 순서 변경·역순 인덱스 실수와 무관하게 동일하게 유지한다.
delete_resources_batch() {
  local script_start_time="${1:-$(date +%s)}"
  local k

  if ! declare -p CB_PROFILE_SERVICE_KEYS &>/dev/null 2>&1; then
    echo "❌ 서비스 프로필 배열이 없습니다. contrabass_main에서 cb_service_profile.sh 로드 순서를 확인하세요."
    sleep 2
    return 1
  fi

  # cb_create_menu 배치 생성 순서 = CB_PROFILE_SERVICE_KEYS 순회 — 삭제는 동일 배열의 역순(의존성 역순)
  local -a _cb_delete_service_order=()
  local _si
  for ((_si = ${#CB_PROFILE_SERVICE_KEYS[@]} - 1; _si >= 0; _si--)); do
    _cb_delete_service_order+=("${CB_PROFILE_SERVICE_KEYS[$_si]}")
  done

  echo ""
  echo "▶ 배치 삭제: (1) 활성 서비스(프로필 역순) → (2) 사전조건"
  echo "   활성 서비스: ${CB_ENABLED_SERVICES:-없음}"
  echo ""

  local _old_batch_delete="${CB_BATCH_DELETE_RESOURCES:-}"
  local _old_batch_final="${CB_BATCH_FINAL_STEP:-}"

  if [[ -z "${CB_ENABLED_SERVICES:-}" ]]; then
    echo "⚠️ 프로필에 활성 서비스가 없습니다. 사전조건만 삭제합니다. ([22] 서비스 구성)"
    echo ""
    if declare -F cb_batch_result_reset >/dev/null 2>&1; then
      cb_batch_result_reset DELETE "$script_start_time" preconditions
    fi
    export CB_BATCH_DELETE_RESOURCES=1
    unset CB_BATCH_FINAL_STEP
    unset CB_TC_REPORT_BATCH_ENV_DONE
    delete_preconditions_resources "$script_start_time"
    _cb_delete_batch_finish "$_old_batch_delete" "$_old_batch_final" 0
    return $?
  fi

  local -a _cb_del_keys=()
  declare -A _cb_del_seen=()
  for k in "${_cb_delete_service_order[@]}"; do
    [[ " ${CB_ENABLED_SERVICES} " == *" $k "* ]] || continue
    case "$k" in
      nova|cinder|keystone|swift|octavia|barbican)
        [[ -n "${_cb_del_seen[$k]+x}" ]] && continue
        _cb_del_seen[$k]=1
        _cb_del_keys+=("$k")
        ;;
    esac
  done

  if [[ ${#_cb_del_keys[@]} -eq 0 ]]; then
    echo "⚠️ 프로필 순서에 맞는 활성 서비스가 없습니다. 사전조건만 삭제합니다."
    echo ""
    if declare -F cb_batch_result_reset >/dev/null 2>&1; then
      cb_batch_result_reset DELETE "$script_start_time" preconditions
    fi
    export CB_BATCH_DELETE_RESOURCES=1
    unset CB_BATCH_FINAL_STEP
    unset CB_TC_REPORT_BATCH_ENV_DONE
    delete_preconditions_resources "$script_start_time"
    _cb_delete_batch_finish "$_old_batch_delete" "$_old_batch_final" 0
    return $?
  fi

  local _order="" _fs=""
  for k in "${_cb_del_keys[@]}"; do
    _order+="${_fs}${k}"
    _fs=" → "
  done
  echo "   서비스 삭제 실행 순서: ${_order} → 사전조건"
  echo ""

  local -a _cb_del_planned=("${_cb_del_keys[@]}" "preconditions")
  if declare -F cb_batch_result_reset >/dev/null 2>&1; then
    cb_batch_result_reset DELETE "$script_start_time" "${_cb_del_planned[@]}"
  fi

  # 배치 삭제 중에는 하위 서비스 스크립트의 "계속하려면 Enter"를 비활성화.
  export CB_BATCH_DELETE_RESOURCES=1
  unset CB_BATCH_FINAL_STEP
  unset CB_TC_REPORT_BATCH_ENV_DONE

  # 서비스 단계 실패해도 사전조건 삭제는 반드시 실행(역순 배치 계약). q 취소(return 2) 시 배치 중단.
  local _cb_svc_rc=0 _cb_del_cancel=0
  for k in "${_cb_del_keys[@]}"; do
    case "$k" in
      nova)
        delete_nova_resources "$script_start_time" || {
          local _rc=$?
          [[ $_rc -eq 2 ]] && { _cb_del_cancel=1; break; }
          _cb_svc_rc=1
        }
        ;;
      cinder)
        delete_cinder_resources "$script_start_time" || {
          local _rc=$?
          [[ $_rc -eq 2 ]] && { _cb_del_cancel=1; break; }
          _cb_svc_rc=1
        }
        ;;
      keystone)
        delete_keystone_resources "$script_start_time" || {
          local _rc=$?
          [[ $_rc -eq 2 ]] && { _cb_del_cancel=1; break; }
          _cb_svc_rc=1
        }
        ;;
      swift)
        delete_swift_resources "$script_start_time" || {
          local _rc=$?
          [[ $_rc -eq 2 ]] && { _cb_del_cancel=1; break; }
          _cb_svc_rc=1
        }
        ;;
      octavia)
        delete_octavia_resources "$script_start_time" || {
          local _rc=$?
          [[ $_rc -eq 2 ]] && { _cb_del_cancel=1; break; }
          _cb_svc_rc=1
        }
        ;;
      barbican)
        if declare -f delete_barbican_resources &>/dev/null; then
          delete_barbican_resources "$script_start_time" || {
            local _rc=$?
            [[ $_rc -eq 2 ]] && { _cb_del_cancel=1; break; }
            _cb_svc_rc=1
          }
        else
          echo "❌ Barbican 삭제 스크립트를 불러올 수 없습니다."
          _cb_svc_rc=1
          sleep 2
        fi
        ;;
    esac
  done

  if [[ $_cb_del_cancel -eq 1 ]]; then
    _cb_delete_batch_finish "$_old_batch_delete" "$_old_batch_final" 2
    return $?
  fi

  ((_cb_svc_rc != 0)) && echo "⚠️ 일부 서비스 삭제 단계에서 오류가 있었습니다. 사전조건 삭제는 계속합니다."
  echo ""
  echo "▶ (2/2) 사전조건 리소스 삭제 — 배치 삭제 필수 단계"
  ui_divider thin 100

  delete_preconditions_resources "$script_start_time"
  local _pre_rc=$?
  ((_cb_svc_rc != 0 && _pre_rc == 0)) && _pre_rc=1
  [[ $_pre_rc -eq 2 ]] && _pre_rc=2

  _cb_delete_batch_finish "$_old_batch_delete" "$_old_batch_final" "$_pre_rc"
}

# cb_main 메뉴 [2] — 삭제 서브메뉴 (_cb_print_current_env_contrabass 등은 cb_main에서 정의)
contrabass_delete_resources_menu() {
  while true; do
    clear
    print_header
    echo -e "📍 제품: ${PRODUCT:-CONTRABASS} ｜ 환경: $(ui_auth_context_label) ｜ 리소스 삭제"
    _cb_print_current_env_contrabass
    _cb_print_contrabass_test_guide delete
    ui_divider thin
    echo " ▶  실행할 작업을 선택하세요."
    ui_divider thin
    echo ""
    echo " 📋 삭제 테스트 실행"
    echo -e "  ${CYAN}[1]${NC} 사전조건 리소스 삭제"
    echo -e "  ${CYAN}[2]${NC} Nova"
    echo -e "  ${CYAN}[3]${NC} Cinder"
    echo -e "  ${CYAN}[4]${NC} Keystone"
    echo -e "  ${CYAN}[5]${NC} Swift"
    echo -e "  ${CYAN}[6]${NC} Octavia"
    echo -e "  ${CYAN}[7]${NC} Barbican"
    echo ""
    echo " 🚀 일괄 실행"
    echo -e "  ${CYAN}[8]${NC} 삭제 테스트 전체 실행"
    echo ""
    echo " 🛠️ 관리 메뉴"
    echo -e "  ${CYAN}[21]${NC} 환경 설정"
    echo -e "  ${CYAN}[22]${NC} 서비스 구성 설정"
    echo -e "  ${CYAN}[23]${NC} 저장된 리소스 ID 보기"
    echo -e "  ${CYAN}[24]${NC} 리소스 ID 초기화"
    echo -e "  ${CYAN}[25]${NC} 로그 확인"
    echo ""
    echo " 🔙 이동"
    echo -e "  ${CYAN}[9]${NC} 이전 메뉴로 돌아가기"
    echo -e "  ${CYAN}[0]${NC} 제품 선택으로 나가기"
    echo ""

    local delete_choice=""
    while true; do
      cb_step_read_prompt "Select > " delete_choice
      delete_choice="${delete_choice//[[:space:]]/}"
      echo ""
      case "$delete_choice" in
        0|1|2|3|4|5|6|7|8|9|21|22|23|24|25) break ;;
        *)
          if [[ -z "$delete_choice" ]]; then
            echo "⚠️ 입력이 비어 있습니다. 0~9, 21~25 중에서 선택하세요."
          else
            echo "⚠️ 잘못된 입력입니다. 0~9, 21~25 중에서 선택하세요."
          fi
          sleep 1
          _cb_redraw_menu_prompt_after_invalid
          ;;
      esac
    done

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
      21|22|23|24|25)
        _cb_submenu_admin_dispatch "$delete_choice"
        [[ $? -eq 100 ]] && return 100
        ;;
      9)
        break
        ;;
      0)
        _cb_exit_test
        ;;
    esac
  done
}
