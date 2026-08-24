# GET …/compute/availability-zones?projectId=… 조회·선택
# → AVAILABILITY_ZONE (미지정/자동선택 시 빈 값 "")

# tty UI 여부
_cb_az_is_tty_ui() {
  [[ "${CB_STEP_LOG_TEE_ACTIVE:-}" == "1" && -w /dev/tty ]]
}

_cb_az_print() {
  if _cb_az_is_tty_ui; then
    # shellcheck disable=SC2059
    printf "$@" >/dev/tty
    return 0
  fi
  # shellcheck disable=SC2059
  printf "$@"
}

_cb_az_echo() {
  if _cb_az_is_tty_ui; then
    printf '%s\n' "$@" >/dev/tty
    return 0
  fi
  printf '%s\n' "$@"
}

_cb_az_read_prompt() {
  local prompt="$1" var="${2:-REPLY}"
  if declare -f cb_step_read_prompt &>/dev/null; then
    cb_step_read_prompt "$prompt" "$var"
  elif _cb_az_is_tty_ui; then
    printf '%s' "$prompt" >/dev/tty
    IFS= read -r "$var" </dev/tty
  else
    read -rp "$prompt" "$var"
  fi
}

# 중복 source 방지·cb_select_http 로드
_CB_AZ_INC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_CB_AZ_OK_SLEEP=1.5

_cb_az_ensure_select_http() {
  declare -f cb_select_get_cookie &>/dev/null && return 0
  if [[ -f "$_CB_AZ_INC_DIR/cb_select_http.inc.sh" ]]; then
    source "$_CB_AZ_INC_DIR/cb_select_http.inc.sh"
    return 0
  fi
  if [[ -n "${CB_MENU_DIR:-}" && -f "$CB_MENU_DIR/cb_select_http.inc.sh" ]]; then
    source "$CB_MENU_DIR/cb_select_http.inc.sh"
    return 0
  fi
  if [[ -n "${CB_SCRIPT_ROOT:-}" && -f "$CB_SCRIPT_ROOT/menu/cb_select_http.inc.sh" ]]; then
    source "$CB_SCRIPT_ROOT/menu/cb_select_http.inc.sh"
    return 0
  fi
}
_cb_az_ensure_select_http

_cb_select_az_maybe_reload_env() {
  [[ -n "${SCRIPT_DIR:-}" ]] || return 0
  local envf
  envf="$(dirname "$SCRIPT_DIR")/common/env.sh"
  [[ -f "$envf" ]] || return 0
  local _sp="${PROVIDER_ID:-}" _sj="${PROJECT_ID:-}"
  # shellcheck source=/dev/null
  source "$envf"
  [[ -n "$_sp" ]] && export PROVIDER_ID="$_sp"
  [[ -n "$_sj" ]] && export PROJECT_ID="$_sj"
}

_cb_az_use_auto_and_return() {
  export AVAILABILITY_ZONE=""
  echo "[OK] 가용성 존 미지정 — 인스턴스 생성 시 자동선택(OpenStack 스케줄러)을 사용합니다."
  sleep "$_CB_AZ_OK_SLEEP"
}

_cb_az_prompt_empty_list() {
  echo ""
  echo "⚠️ 조회된 가용성 존이 없습니다."
  echo ""
  echo "   계속 진행하면 인스턴스 생성 시 OpenStack 스케줄러가 자동으로 배치합니다."
  echo ""
  echo "   [1] 계속 진행 (자동선택)"
  echo "   [b] 볼륨 타입 선택으로 돌아가기"
  echo "   [0] 환경 설정 메뉴로 돌아가기"
  echo ""
  local az_choice
  while true; do
    _cb_az_read_prompt "Select (1 / b / 0) > " az_choice
    case "$az_choice" in
      1|"")
        _cb_az_use_auto_and_return
        return 0
        ;;
      b|B)
        return 4
        ;;
      0)
        return 5
        ;;
      *)
        echo "❌ 1, b, 0 중 하나를 입력하세요."
        sleep 0.9
        printf '\033[2A\033[J'
        ;;
    esac
  done
}

# 가용성 존 선택 (0 성공, 1 실패, 4→볼륨타입 선택, 5→환경 설정)
select_availability_zone_for_instances() {
  local az_resp arr_json count
  local -a az_names=()
  local az_cookie

  # 배치: env 가용성 존만 검증
  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" == "1" ]]; then
    if [[ -n "${AVAILABILITY_ZONE:-}" && "$AVAILABILITY_ZONE" != "null" ]]; then
      echo "[BATCH] AVAILABILITY_ZONE: 지정됨 ($AVAILABILITY_ZONE)"
      return 0
    fi
    echo "[BATCH] AVAILABILITY_ZONE: 미지정 (자동선택 사용)"
    return 0
  fi

  _cb_select_az_maybe_reload_env

  # DOMAIN·인증 필수값 검증
  if [[ -z "${DOMAIN:-}" ]]; then
    echo "❌ DOMAIN이 설정되지 않았습니다."
    return 1
  fi
  az_cookie="${AUTH_COOKIE:-${COOKIE_HEADER:-}}"
  if [[ -z "${ACCESS_TOKEN:-}" && -z "$az_cookie" ]]; then
    echo "❌ ACCESS_TOKEN 또는 AUTH_COOKIE/COOKIE_HEADER가 필요합니다."
    return 1
  fi

  : "${BLUE:=}" "${CYAN:=}" "${NC:=}"

  if declare -F _cb_print_selected_resources_summary &>/dev/null; then
    _cb_print_selected_resources_summary availability_zone 1
  fi

  echo "⏳ 가용성 존 목록 조회 중..."

  local list_url="${DOMAIN%/}/compute/availability-zones?projectId=${PROJECT_ID}"
  cb_common_auth_get_into az_resp "$list_url" \
    -H "X-Project-Id: ${PROJECT_ID:-}" \
    -H "X-Provider-Id: ${PROVIDER_ID:-}" || true
  _cb_select_check_api_response az_resp "$JQ_CMD"
  local api_rc=$?
  [[ $api_rc -ne 0 ]] && return "$api_rc"

  arr_json=$(echo "$az_resp" | $JQ_CMD -c '
    if (.data | type == "array") then .data
    elif (.data.availabilityZoneInfo | type == "array") then .data.availabilityZoneInfo
    elif (.availabilityZoneInfo | type == "array") then .availabilityZoneInfo
    elif (.data.list | type == "array") then .data.list
    elif (.content | type == "array") then .content
    else [] end
  ' 2>/dev/null)

  if [[ -z "$arr_json" || "$arr_json" == "[]" ]]; then
    _cb_az_prompt_empty_list
    return $?
  fi

  # zoneName 이 유효하고 available == true 인 존 추출 (zoneName 이 internal 인 것 등 포함/선택 가능)
  local lines
  lines=$(echo "$arr_json" | $JQ_CMD -r '
    .[] | select(.zoneName != null and .zoneName != "") | select(.zoneState.available == true or .zoneState == null or .zoneState == {}) | .zoneName
  ' 2>/dev/null)

  while IFS= read -r line; do
    [[ -z "$line" || "$line" == "null" ]] && continue
    az_names+=("$line")
  done <<< "$lines"

  count=${#az_names[@]}

  if [[ $count -eq 0 ]]; then
    _cb_az_prompt_empty_list
    return $?
  fi

  _cb_az_echo "🔎 선택 가능한 가용성 존 목록"
  _cb_az_echo ""
  _cb_az_print "  ${CYAN}[1]${NC} 자동선택 (OpenStack 스케줄러 자동 배치 - 기본값)\\n"

  local i
  for ((i=0; i<count; i++)); do
    local idx=$((i + 2))
    local zname="${az_names[$i]}"
    _cb_az_print "  ${CYAN}[%d]${NC} %s\\n" "$idx" "$zname"
  done

  _cb_az_echo ""
  _cb_az_print "  ${CYAN}[b]${NC} 볼륨 타입 선택으로 돌아가기\\n"
  _cb_az_print "  ${CYAN}[0]${NC} 환경 설정 메뉴로 돌아가기\\n"
  _cb_az_echo ""

  local choice num_idx
  while true; do
    _cb_az_read_prompt "Select (1~$((count + 1)) / b / 0) > " choice
    choice="${choice//[[:space:]]/}"
    case "$choice" in
      1|"")
        _cb_az_use_auto_and_return
        return 0
        ;;
      b|B)
        return 4
        ;;
      0)
        return 5
        ;;
      *)
        if [[ "$choice" =~ ^[0-9]+$ ]]; then
          num_idx=$((choice - 2))
          if [[ $num_idx -ge 0 && $num_idx -lt $count ]]; then
            export AVAILABILITY_ZONE="${az_names[$num_idx]}"
            echo "[OK] 선택된 가용성 존: ${AVAILABILITY_ZONE}"
            sleep "$_CB_AZ_OK_SLEEP"
            return 0
          fi
        fi
        echo "❌ 올바른 번호를 입력하세요 (1~$((count + 1)), b, 0)."
        sleep 0.9
        printf '\033[2A\033[J'
        ;;
    esac
  done
}
