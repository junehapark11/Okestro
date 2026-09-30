#!/bin/bash
# Contrabass: 배치에 포함할 서비스 ON/OFF 프로필(메뉴·cb_service_profile.env).

CB_PROFILE_SERVICE_KEYS=(nova cinder keystone swift octavia barbican)
CB_PROFILE_LABELS=("Nova" "Cinder" "Keystone" "Swift" "Octavia" "Barbican")
# 메인 SERVICES 줄 라벨 구분(미설정 시 가운뎃점; CB_PROFILE_MENU_SERVICE_SEP로 변경)
: "${CB_PROFILE_MENU_SERVICE_SEP:= · }"

declare -A _cb_prof_on

# 프로필 env 파일 경로
_cb_service_profile_path() {
  printf '%s' "${CB_CONFIG_DIR:-${CB_ROOT}/config}/cb_service_profile.env"
}

# template 경로
_cb_service_profile_template_path() {
  local config_dir="${CB_CONFIG_DIR:-${CB_ROOT}/config}"
  if [[ -f "$config_dir/cb_service_profile.env.template" ]]; then
    printf '%s' "$config_dir/cb_service_profile.env.template"
  else
    printf '%s' "${CB_ROOT}/config/cb_service_profile.env.template"
  fi
}

# Windows(CRLF) 편집 파일도 WSL source 오류 없이 로드
_cb_profile_source_env_file() {
  local f="$1"
  # shellcheck source=/dev/null
  source <(tr -d '\r' < "$f")
}

# 없으면 template 복사, 없으면 전체 OFF로 폴백 생성
_cb_service_profile_ensure_file() {
  local f="$(_cb_service_profile_path)"
  [[ -f "$f" ]] && return 0
  local tpl k
  tpl="$(_cb_service_profile_template_path)"
  mkdir -p "$(dirname "$f")"
  if [[ -f "$tpl" ]]; then
    tr -d '\r' < "$tpl" > "$f"
    echo "✅ cb_service_profile.env가 template을 기반으로 생성되었습니다."
    echo "   $f"
  else
    echo "⚠️ cb_service_profile.env.template 없음 — 전체 서비스 OFF로 생성합니다." >&2
    echo "   $tpl" >&2
    for k in "${CB_PROFILE_SERVICE_KEYS[@]}"; do
      _cb_prof_on["$k"]=0
    done
    _cb_profile_save "$f"
    echo "✅ cb_service_profile.env가 생성되었습니다. (template 없음, 전체 서비스 OFF)"
    echo "   $f"
  fi
  sleep 5
}

# ensure 후 파일에서 CB_ENABLED_SERVICES 로드
cb_service_profile_load() {
  _cb_service_profile_ensure_file
  _cb_profile_load_state "$(_cb_service_profile_path)"
}

# 메인 화면 SERVICES 줄에 쓸 활성 서비스 라벨 문자열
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
  local _joined="" _sep="${CB_PROFILE_MENU_SERVICE_SEP}" _lbl
  for _lbl in "${out[@]}"; do
    _joined+="${_lbl}${_sep}"
  done
  printf '%s' "${_joined%"$_sep"}"
}

# 파일이 없으면 전부 OFF, 있으면 로드해 _cb_prof_on 채움
_cb_profile_load_state() {
  local f="$1"
  local _s k
  for k in "${CB_PROFILE_SERVICE_KEYS[@]}"; do
    _cb_prof_on["$k"]=0
  done
  if [[ ! -f "$f" ]]; then
    CB_ENABLED_SERVICES=""
    export CB_ENABLED_SERVICES
    return 0
  fi
  CB_ENABLED_SERVICES=""
  _cb_profile_source_env_file "$f"
  _s="${CB_ENABLED_SERVICES:-}"
  [[ -z "$_s" ]] && return 0
  local tok
  for tok in $_s; do
    [[ -n "${_cb_prof_on[$tok]+x}" ]] && _cb_prof_on["$tok"]=1
  done
}

# 활성 서비스 키를 공백 구분 문자열로
_cb_profile_enabled_to_string() {
  local out="" k
  for k in "${CB_PROFILE_SERVICE_KEYS[@]}"; do
    [[ "${_cb_prof_on[$k]:-0}" == "1" ]] && out+="$k "
  done
  printf '%s' "${out%% }"
}

# 프로필 파일 기록
_cb_profile_save() {
  local f="$1"
  local line
  line="$(_cb_profile_enabled_to_string)"
  mkdir -p "$(dirname "$f")"
  {
    echo "# 공백 구분·순서=배치 순서 (cb_main [4] 또는 직접 편집; template 참고)"
    echo ""
    echo "export CB_ENABLED_SERVICES=\"$line\""
  } > "$f"
}

# 모든 서비스 플래그를 0/1로 통일
_cb_profile_set_all() {
  local v="$1" k
  for k in "${CB_PROFILE_SERVICE_KEYS[@]}"; do
    _cb_prof_on["$k"]="$v"
  done
}

# 서비스 구성 메뉴 한 행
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

# 대화형 서비스 구성 메뉴
cb_service_profile_menu() {
  : "${GREEN:=}" "${LIGHT_GRAY:=}" "${BOLD:=}"
  local profile_file
  profile_file="$(_cb_service_profile_path)"
  _cb_service_profile_ensure_file
  _cb_profile_load_state "$profile_file"

  local choice
  while true; do
    clear
    print_header
    echo -e "📍 제품: ${PRODUCT:-CONTRABASS} ｜ 환경: $(ui_auth_context_label) ｜ 메인 메뉴 ｜ 서비스 구성"
    if declare -f _cb_print_current_env_contrabass &>/dev/null; then
      _cb_print_current_env_contrabass
    fi
    ui_divider thin
    echo " ▶  서비스를 선택하세요."
    ui_divider thin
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
    echo "  ※ 복수 선택: 1,2,3 또는 1 2 3"
    ui_divider thin
    echo ""
    echo -e "  ${BOLD}🔧 일괄 설정${NC}"
    echo -e "    ${CYAN}[a]${NC}  전체 ON        ${CYAN}[x]${NC}  전체 OFF"
    echo ""
    echo -e "  ${BOLD}💾 저장 / 종료${NC}"
    echo -e "    ${CYAN}[s]${NC}  저장 후 메인으로"
    echo -e "    ${CYAN}[q]${NC}  취소 (저장 안 함)"
    echo ""
    ui_divider thin
    while true; do
      read -rp "선택 (1-6 / a / x / s / q) > " choice

      case "${choice,,}" in
        a|A) _cb_profile_set_all 1; break ;;
        x|X) _cb_profile_set_all 0; break ;;
        s|S)
          echo ""
          _cb_profile_save "$profile_file"
          export CB_ENABLED_SERVICES="$(_cb_profile_enabled_to_string)"
          echo "✅ 저장했습니다."
          echo "   $profile_file"
          sleep 1
          return 0
          ;;
        q|Q) return 0 ;;
        *)
          if [[ "$choice" =~ ^[[:space:]]*[1-6]([[:space:]]*,[[:space:]]*[1-6]|[[:space:]]+[1-6])*[[:space:]]*$ ]]; then
            local -a indices=()
            local idx seen=" "
            read -r -a indices <<< "${choice//,/ }"
            for idx in "${indices[@]}"; do
              [[ "$seen" == *" $idx "* ]] && continue
              seen+="$idx "
              k="${CB_PROFILE_SERVICE_KEYS[$((idx - 1))]}"
              if [[ "${_cb_prof_on[$k]:-0}" == "1" ]]; then
                _cb_prof_on["$k"]=0
              else
                _cb_prof_on["$k"]=1
              fi
            done
            break
          fi
          echo "⚠️ 잘못된 입력입니다. 1-6 번호를 쉼표 또는 공백으로 구분해 입력하세요."
          sleep 1
          printf '\033[1A\033[2K\033[1A\033[2K'
          ;;
      esac
    done
  done
}
