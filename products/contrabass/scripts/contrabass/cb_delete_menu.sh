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

# 활성 서비스 역순 삭제 후 사전조건 삭제 (create_resources_batch 와 대칭, cb_service_profile.env 주석과 동일 규칙)
# 프로필 배열에 동일 키가 중복되면 역순 인덱스 루프에서 delete_* 가 중복 호출되므로, 활성 키만 한 번씩 담은 뒤 역순 처리한다.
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

  local -a _cb_del_keys=()
  declare -A _cb_del_seen=()
  for k in "${CB_PROFILE_SERVICE_KEYS[@]}"; do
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
    delete_preconditions_resources "$script_start_time"
    return 0
  fi

  for (( i=${#_cb_del_keys[@]} - 1; i >= 0; i-- )); do
    k="${_cb_del_keys[$i]}"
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

# cb_main 메뉴 [2] — 삭제 서브메뉴 (_cb_print_current_env_contrabass 등은 cb_main에서 정의)
contrabass_delete_resources_menu() {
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

    local delete_choice=""
    while true; do
      read -rp "Select > " delete_choice
      delete_choice="${delete_choice//[[:space:]]/}"
      echo ""
      case "$delete_choice" in
        1|2|3|4|5|6|7|8|9|10|0) break ;;
        *)
          echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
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
    esac
  done
}
