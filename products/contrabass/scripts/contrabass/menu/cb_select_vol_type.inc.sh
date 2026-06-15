# GET …/block-storage/volumes/volume-type 조회·선택
# → CUSTOMER_VOL_TYPE_* (미지정 시 QA_VOLUME_TYPE_*)

# 선택 리소스 요약 (재-source 가드보다 위)
_cb_print_selected_resources_summary() {
  if declare -f _cb_show_contrabass_resource_summary &>/dev/null; then
    _cb_show_contrabass_resource_summary "${1:-volume}" "${2:-0}" 1 "   "
  fi
}

# tee 로그 중 tty UI 여부
_cb_vt_is_tty_ui() {
  [[ "${CB_STEP_LOG_TEE_ACTIVE:-}" == "1" && -w /dev/tty ]]
}

# tty UI면 /dev/tty 로 printf
_cb_vt_print() {
  if _cb_vt_is_tty_ui; then
    # shellcheck disable=SC2059
    printf "$@" >/dev/tty
    return 0
  fi
  # shellcheck disable=SC2059
  printf "$@"
}

# tty UI면 /dev/tty 로 echo
_cb_vt_echo() {
  if _cb_vt_is_tty_ui; then
    printf '%s\n' "$@" >/dev/tty
    return 0
  fi
  printf '%s\n' "$@"
}

# Select 프롬프트 read
_cb_vt_read_prompt() {
  local prompt="$1" var="${2:-REPLY}"
  if declare -f cb_step_read_prompt &>/dev/null; then
    cb_step_read_prompt "$prompt" "$var"
  elif _cb_vt_is_tty_ui; then
    printf '%s' "$prompt" >/dev/tty
    IFS= read -r "$var" </dev/tty
  else
    read -rp "$prompt" "$var"
  fi
}

# 중복 source 방지·cb_select_http 로드
[[ "${CB_SELECT_VT_INC_LOADED:-}" == "true" ]] && return 0
CB_SELECT_VT_INC_LOADED=true
_CB_VT_INC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_CB_VT_OK_SLEEP=1.5
# shellcheck source=/dev/null
source "$_CB_VT_INC_DIR/cb_select_http.inc.sh"

# env.sh 재로드 (위저드 PROVIDER/PROJECT 유지)
_cb_select_vt_maybe_reload_env() {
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

# API 본문에서 볼륨 타입 배열 JSON 추출
_cb_vt_extract_arr_json() {
  echo "$1" | $JQ_CMD -c '
    if (.data | type == "array") then .data
    elif (.data.volumeTypes | type == "array") then .data.volumeTypes
    elif (.data.list | type == "array") then .data.list
    elif (.data.volumeType != null) then [.data.volumeType]
    elif (.content | type == "array") then .content
    else [] end
  ' 2>/dev/null
}

# CUSTOMER_VOL_TYPE_* 비우고 QA 사용 안내
_cb_vt_use_qa_and_return() {
  export CUSTOMER_VOL_TYPE_ID=""
  export CUSTOMER_VOL_TYPE_NAME=""
  echo "[OK] 볼륨 타입 미지정 — 인스턴스 생성 시 QA_VOLUME_TYPE_ID 를 사용합니다."
  sleep "$_CB_VT_OK_SLEEP"
}

# 조회 0건: n→QA(0), b→프로젝트(4), 0→환경 설정(5)
_cb_vt_prompt_empty_list() {
  echo ""
  echo "⚠️ 조회된 볼륨 타입이 없습니다."
  echo ""
  echo "   계속 진행하면 사전조건 단계에서 생성되는 QA 볼륨 타입을 사용합니다."
  echo ""
  echo "   [n] 계속 진행"
  echo "   [b] 프로젝트 선택으로 돌아가기"
  echo "   [0] 환경 설정 메뉴로 돌아가기"
  echo ""
  local vt_choice
  while true; do
    _cb_vt_read_prompt "Select (n / b / 0) > " vt_choice
    case "$vt_choice" in
      n|N|"")
        _cb_vt_use_qa_and_return
        return 0
        ;;
      b|B)
        return 4
        ;;
      0)
        return 5
        ;;
      *)
        echo "❌ n, b, 0 중 하나를 입력하세요."
        sleep 0.9
        printf '\033[2A\033[J'
        ;;
    esac
  done
}

# 볼륨 타입 선택 (0 성공, 1 실패, 2→이미지, 3→환경, 4→프로젝트, 5→환경)
select_volume_type_for_instances() {
  local vt_resp arr_json sorted_json count
  local -a vt_ids=()
  local -a vt_names=()
  local vt_cookie
  local last_http_body="" _vt_api_fail_resp="" _vt_curl_fail=""

  # 배치: env 볼륨 타입만 검증
  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" == "1" ]]; then
    if [[ -n "${CUSTOMER_VOL_TYPE_ID:-}" && "$CUSTOMER_VOL_TYPE_ID" != "null" ]]; then
      export CUSTOMER_VOL_TYPE_NAME="${CUSTOMER_VOL_TYPE_NAME:-$CUSTOMER_VOL_TYPE_ID}"
      echo "[BATCH] CUSTOMER_VOL_TYPE_ID: 지정됨 (고객 볼륨 타입 사용)"
      echo "        ${CUSTOMER_VOL_TYPE_NAME:-$CUSTOMER_VOL_TYPE_ID} ($CUSTOMER_VOL_TYPE_ID)"
      return 0
    fi
    if [[ -n "${QA_VOLUME_TYPE_ID:-}" && "$QA_VOLUME_TYPE_ID" != "null" ]]; then
      echo "[BATCH] CUSTOMER_VOL_TYPE_ID: 미지정 (사전조건(QA) 볼륨 타입 사용)"
      echo "        ${QA_VOLUME_TYPE_NAME:-$QA_VOLUME_TYPE_ID} ($QA_VOLUME_TYPE_ID)"
      return 0
    fi
    echo "❌ 배치 모드: CUSTOMER 볼륨 타입과 QA(사전조건) 볼륨 타입이 모두 없습니다."
    return 1
  fi

  _cb_select_vt_maybe_reload_env

  # DOMAIN·인증 필수값 검증
  if [[ -z "${DOMAIN:-}" ]]; then
    echo "❌ DOMAIN이 설정되지 않았습니다."
    return 1
  fi
  vt_cookie="${AUTH_COOKIE:-${COOKIE_HEADER:-}}"
  if [[ -z "${ACCESS_TOKEN:-}" && -z "$vt_cookie" ]]; then
    echo "❌ ACCESS_TOKEN 또는 AUTH_COOKIE/COOKIE_HEADER가 필요합니다."
    return 1
  fi

  : "${BLUE:=}" "${CYAN:=}" "${NC:=}"

  if [[ "${CB_VT_SHOW_RESOURCE_SUMMARY:-1}" == "1" ]]; then
    _cb_print_selected_resources_summary volume
  fi

  # volume-type API URL 순회
  arr_json=""
  for list_url in \
    "${DOMAIN%/}/block-storage/volumes/volume-type?size=2000&page=0" \
    "${DOMAIN%/}/block-storage/volumes/volume-type?projectId=${PROJECT_ID}&size=2000&page=0" \
    "${DOMAIN%/}/block-storage/volumes/volume-type"
  do
    if declare -f contrabass_use_bearer_auth &>/dev/null && contrabass_use_bearer_auth; then
      vt_resp=$(curl -ks -w "\n%{http_code}" -X GET "$list_url" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer $ACCESS_TOKEN" \
        -H "X-Project-Id: ${PROJECT_ID:-}" \
        -H "X-Provider-Id: ${PROVIDER_ID:-}" 2>&1)
    else
      vt_resp=$(curl -ks -w "\n%{http_code}" -X GET "$list_url" \
        -H "Content-Type: application/json" \
        -H "Cookie: $vt_cookie" \
        -H "X-Project-Id: ${PROJECT_ID:-}" \
        -H "X-Provider-Id: ${PROVIDER_ID:-}" 2>&1)
    fi
    if echo "$vt_resp" | grep -q "curl:"; then
      _vt_curl_fail="$vt_resp"
      continue
    fi
    local http_code="${vt_resp##*$'\n'}"
    # 401/403 → return 3
    if [[ "$http_code" == "401" || "$http_code" == "403" ]]; then
      _cb_select_check_api_response vt_resp "$JQ_CMD" || return $?
    fi
    if [[ "$http_code" != "200" && "$http_code" != "201" ]]; then
      _vt_api_fail_resp="$vt_resp"
      continue
    fi
    vt_resp=$(echo "$vt_resp" | sed '$d')
    last_http_body="$vt_resp"
    arr_json=$(_cb_vt_extract_arr_json "$vt_resp")
    count=$(echo "$arr_json" | $JQ_CMD 'length' 2>/dev/null || echo "0")
    if [[ -n "$count" && "$count" != "0" && "$arr_json" != "[]" && "$arr_json" != "null" ]]; then
      break
    fi
  done

  # API 전부 실패 시 오류 처리·return 3
  if [[ -z "$last_http_body" ]]; then
    if [[ -n "$_vt_api_fail_resp" ]]; then
      _cb_select_check_api_response _vt_api_fail_resp "$JQ_CMD" || return $?
    fi
    if [[ -n "$_vt_curl_fail" ]]; then
      _cb_select_check_api_response _vt_curl_fail "$JQ_CMD" || return $?
    fi
    echo ""
    echo "❌ API 호출에 실패했습니다."
    echo ""
    read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
    return 3
  fi

  # 이름 정렬·id/name 배열 구성
  [[ -z "$arr_json" || "$arr_json" == "null" ]] && arr_json='[]'
  sorted_json=$(echo "$arr_json" | $JQ_CMD -c '
    if type == "array" then
      (map(. + { _sort_key: ( .name // .volumeType.name // "" ) })
       | sort_by(._sort_key))
    else
      []
    end
  ' 2>/dev/null)
  if [[ -z "$sorted_json" || "$sorted_json" == "[]" || "$sorted_json" == "null" ]]; then
    sorted_json=$(echo "$arr_json" | $JQ_CMD -c 'if type == "array" then . else [] end' 2>/dev/null)
  fi

  count=$(echo "$sorted_json" | $JQ_CMD 'length' 2>/dev/null || echo "0")
  local i vid vname
  for ((i=0; i<count; i++)); do
    vid=$(echo "$sorted_json" | $JQ_CMD -r ".[$i] | .id // .volumeType.id // .volumeTypeId // empty" 2>/dev/null)
    vname=$(echo "$sorted_json" | $JQ_CMD -r ".[$i] | .name // .volumeType.name // .volumeType.volumeType.name // .displayName // .label // .volumeTypeLabel // .typeName // .volumeTypeName // empty" 2>/dev/null)
    if [[ -n "$vid" && "$vid" != "null" ]]; then
      vt_ids+=("$vid")
      vt_names+=("${vname:-$vid}")
    fi
  done

  local vt_count=${#vt_ids[@]}
  if [[ $vt_count -eq 0 ]]; then
    _cb_vt_prompt_empty_list
    return $?
  fi

  # 목록·선택 메뉴 (m/n/b/0)
  _cb_vt_echo "🔎 선택 가능한 볼륨 타입 목록"
  _cb_vt_echo ""

  local max_nw=0
  local _j
  for ((_j=0; _j<vt_count; _j++)); do
    [[ ${#vt_names[$_j]} -gt $max_nw ]] && max_nw=${#vt_names[$_j]}
  done

  for ((i=0; i<vt_count; i++)); do
    _cb_vt_print "  ${CYAN}[%d]${NC} %-*s  (%s)\n" "$((i+1))" "$max_nw" "${vt_names[$i]}" "${vt_ids[$i]}"
  done
  _cb_vt_echo ""
  _cb_vt_print "  ${CYAN}[m]${NC} ID 직접 입력\n"
  _cb_vt_print "  ${CYAN}[n]${NC} 지정 안 함 (사전조건 생성 볼륨 타입 사용)\n"
  _cb_vt_print "  ${CYAN}[b]${NC} 이미지 선택으로 돌아가기\n"
  _cb_vt_print "  ${CYAN}[0]${NC} 환경 설정 메뉴로 돌아가기\n"
  _cb_vt_echo ""

  local selected_id selected_name vt_choice idx manual_id
  while true; do
    _cb_vt_read_prompt "Select (1-${vt_count} / m / n / b / 0) > " vt_choice
    case "$vt_choice" in
      b|B) return 2 ;;
      0) return 5 ;;
      n|N)
        _cb_vt_use_qa_and_return
        return 0
        ;;
      m|M)
        while true; do
          read -rp "✏️  CUSTOMER_VOL_TYPE_ID (b: 취소) > " manual_id
          case "$manual_id" in
            b|B)
              printf '\033[2A\033[J'
              continue 2
              ;;
          esac
          if [[ -z "$manual_id" ]]; then
            _cb_vt_use_qa_and_return
            return 0
          fi
          if ! is_valid_contrabass_resource_id "$manual_id"; then
            echo "❌ CUSTOMER_VOL_TYPE_ID 형식이 올바르지 않습니다."
            echo "   UUID 형식으로 입력하세요. (예: c135efc5-9ec4-44ad-9a8f-aa659e9c371e)"
            sleep 1.5
            printf '\033[3A\033[J'
            continue
          fi
          selected_id="$manual_id"
          selected_name="$manual_id"
          break 2
        done
        ;;
    esac
    if [[ "$vt_choice" =~ ^[0-9]+$ ]] && [[ "$vt_choice" -ge 1 && "$vt_choice" -le "$vt_count" ]]; then
      idx=$((vt_choice - 1))
      selected_id="${vt_ids[$idx]}"
      selected_name="${vt_names[$idx]}"
      break
    else
      echo "❌ 잘못된 선택입니다. 1-${vt_count} 또는 m/n/b/0 중 하나를 입력하세요."
      sleep 0.9
      printf '\033[2A\033[J'
    fi
  done

  export CUSTOMER_VOL_TYPE_ID="$selected_id"
  export CUSTOMER_VOL_TYPE_NAME="$selected_name"
  echo "[OK] 선택된 볼륨 타입: ${selected_name} ($CUSTOMER_VOL_TYPE_ID)"
  sleep "$_CB_VT_OK_SLEEP"
  return 0
}
