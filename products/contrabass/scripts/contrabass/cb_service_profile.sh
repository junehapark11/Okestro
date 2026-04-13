#!/bin/bash
# Contrabass: cb_service_profile.env — 배치 포함 서비스 ON/OFF

CB_PROFILE_SERVICE_KEYS=(nova cinder keystone swift octavia barbican)
CB_PROFILE_LABELS=("Nova" "Cinder" "Keystone" "Swift" "Octavia" "Barbican")

declare -A _cb_prof_on

_cb_service_profile_path() {
  printf '%s' "${CB_ROOT}/config/cb_service_profile.env"
}

_cb_profile_format_enabled_for_menu() {
  local _s="${CB_ENABLED_SERVICES:-}"
  local -A _on=()
  local out=() i=0 k tok label
  [[ -z "$_s" ]] && return 0
  for tok in $_s; do
    [[ -n "$tok" ]] && _on["$tok"]=1
  done
  for k in "${CB_PROFILE_SERVICE_KEYS[@]}"; do
    label="${CB_PROFILE_LABELS[$i]}"
    ((i++))
    [[ "${_on[$k]:-0}" == "1" ]] && out+=("$label")
  done
  [[ ${#out[@]} -eq 0 ]] && return 0
  local IFS=', '
  printf '%s' "${out[*]}"
}

_cb_profile_load_state() {
  local f="$1"
  local _s k
  for k in "${CB_PROFILE_SERVICE_KEYS[@]}"; do
    _cb_prof_on["$k"]=0
  done
  if [[ ! -f "$f" ]]; then
    for k in "${CB_PROFILE_SERVICE_KEYS[@]}"; do
      _cb_prof_on["$k"]=1
    done
    CB_ENABLED_SERVICES="$(_cb_profile_enabled_to_string)"
    export CB_ENABLED_SERVICES
    return 0
  fi
  CB_ENABLED_SERVICES=""
  # shellcheck source=/dev/null
  source "$f"
  _s="${CB_ENABLED_SERVICES:-}"
  [[ -z "$_s" ]] && return 0
  local tok
  for tok in $_s; do
    [[ -n "${_cb_prof_on[$tok]+x}" ]] && _cb_prof_on["$tok"]=1
  done
}

_cb_profile_enabled_to_string() {
  local out="" k
  for k in "${CB_PROFILE_SERVICE_KEYS[@]}"; do
    [[ "${_cb_prof_on[$k]:-0}" == "1" ]] && out+="$k "
  done
  printf '%s' "${out%% }"
}

_cb_profile_save() {
  local f="$1"
  local line
  line="$(_cb_profile_enabled_to_string)"
  mkdir -p "$(dirname "$f")"
  {
    echo "# Contrabass 배치 생성/삭제에 포함할 서비스 (공백 구분, 아래 순서가 배치 순서)"
    echo "# 사전조건(preconditions)은 배치 규칙상 생성 시 맨 앞·삭제 시 맨 뒤로 자동 처리되며 이 목록에는 넣지 않습니다."
    echo "# 편집: cb_main → [4] 서비스 구성 또는 이 파일을 직접 수정"
    echo ""
    echo "export CB_ENABLED_SERVICES=\"$line\""
  } > "$f"
}

_cb_profile_set_all() {
  local v="$1" k
  for k in "${CB_PROFILE_SERVICE_KEYS[@]}"; do
    _cb_prof_on["$k"]="$v"
  done
}

_cb_profile_print_row() {
  local idx="$1" label="$2" on="$3" max_w="$4"
  local pad=$((max_w - ${#label} + 2))
  ((pad < 0)) && pad=0
  printf '  %s[%s]%s %s' "$CYAN" "$idx" "$NC" "$label"
  printf '%*s' "$pad" ""
  if [[ "$on" == "1" ]]; then
    printf '%b\n' "${GREEN}[ON]${NC}"
  else
    printf '%b\n' "${LIGHT_GRAY}[OFF]${NC}"
  fi
}

cb_service_profile_menu() {
  : "${GREEN:=}" "${LIGHT_GRAY:=}" "${BOLD:=}"
  local profile_file
  profile_file="$(_cb_service_profile_path)"
  _cb_profile_load_state "$profile_file"

  local choice
  while true; do
    clear
    print_header
    echo -e "📍 제품: ${PRODUCT:-CONTRABASS} ｜ 환경: $(ui_auth_context_label) ｜ 서비스 구성"
    if declare -f _cb_print_current_env_contrabass &>/dev/null; then
      _cb_print_current_env_contrabass
    fi
    ui_divider thin 100
    echo " ▶  서비스를 선택하세요."
    ui_divider thin 100
    echo ""
    local max_name=0 _l
    for _l in "${CB_PROFILE_LABELS[@]}"; do
      ((${#_l} > max_name)) && max_name=${#_l}
    done
    local i=0 k label
    for k in "${CB_PROFILE_SERVICE_KEYS[@]}"; do
      label="${CB_PROFILE_LABELS[$i]}"
      ((i++))
      _cb_profile_print_row "$i" "$label" "${_cb_prof_on[$k]:-0}" "$max_name"
    done
    echo ""
    ui_divider thin 100
    echo ""
    echo -e "  ${BOLD}🔧 일괄 설정${NC}"
    echo -e "    ${CYAN}[a]${NC}  전체 ON        ${CYAN}[x]${NC}  전체 OFF"
    echo ""
    echo -e "  ${BOLD}💾 저장 / 종료${NC}"
    echo -e "    ${CYAN}[s]${NC}  저장 후 메인으로"
    echo -e "    ${CYAN}[q]${NC}  취소 (저장 안 함)"
    echo ""
    ui_divider thin 100
    read -rp "선택 (1-6 / a / x / s / q) > " choice
    echo ""

    case "${choice,,}" in
      1|2|3|4|5|6)
        k="${CB_PROFILE_SERVICE_KEYS[$((choice - 1))]}"
        if [[ "${_cb_prof_on[$k]:-0}" == "1" ]]; then
          _cb_prof_on["$k"]=0
        else
          _cb_prof_on["$k"]=1
        fi
        ;;
      a|A) _cb_profile_set_all 1 ;;
      x|X) _cb_profile_set_all 0 ;;
      s|S)
        _cb_profile_save "$profile_file"
        export CB_ENABLED_SERVICES="$(_cb_profile_enabled_to_string)"
        echo "✅ 저장했습니다."
        echo "   $profile_file"
        sleep 1
        return 0
        ;;
      q|Q) return 0 ;;
      *) echo "⚠️ 잘못된 입력입니다."; sleep 1 ;;
    esac
  done
}
