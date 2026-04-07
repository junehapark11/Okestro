# Contrabass — 인스턴스/볼륨 생성용 볼륨 타입 대화형 선택 (cb_select_vol_type.inc.sh)
# 동작은 기존과 동일. 안내 문구·표시 형식만 cb_select_project.sh 에 가깝게 정리.
# 선행: SCRIPT_DIR, JQ_CMD (cb_common 등)
# 설정: VOLUME_TYPE_ID, VOLUME_TYPE_NAME export
# 배치: CB_BATCH_CREATE_RESOURCES=1 이면 기존 VOLUME_TYPE_ID 필수

[[ "${CB_SELECT_VT_INC_LOADED:-}" == "true" ]] && return 0
CB_SELECT_VT_INC_LOADED=true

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

_cb_select_vol_type_divider_thin() {
  if declare -F ui_divider >/dev/null 2>&1; then
    ui_divider thin
  else
    echo "────────────────────────────────────────────────────────────"
  fi
}

select_volume_type_for_instances() {
  local vt_resp last_http_body list_url try_arr try_len arr_json sorted_json count
  local -a vt_ids=()
  local -a vt_names=()
  local vt_cookie

  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" == "1" ]]; then
    if [[ -n "${VOLUME_TYPE_ID:-}" && "$VOLUME_TYPE_ID" != "null" ]]; then
      export VOLUME_TYPE_NAME="${VOLUME_TYPE_NAME:-$VOLUME_TYPE_ID}"
      echo "[BATCH] 인스턴스/볼륨용 VOLUME_TYPE_ID=$VOLUME_TYPE_ID (환경 변수)"
      return 0
    fi
    echo "❌ CB_BATCH_CREATE_RESOURCES=1 일 때는 미리 export VOLUME_TYPE_ID 가 필요합니다."
    return 1
  fi

  _cb_select_vt_maybe_reload_env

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

  echo ""
  echo "🔎 볼륨 타입 목록 조회"

  last_http_body=""
  for list_url in \
    "${DOMAIN%/}/block-storage/volumes/volume-type?size=2000&page=0" \
    "${DOMAIN%/}/block-storage/volumes/volume-type?projectId=${PROJECT_ID}&size=2000&page=0" \
    "${DOMAIN%/}/block-storage/volumes/volume-type"
  do
    echo "   GET $list_url"
    if [[ -n "$ACCESS_TOKEN" ]]; then
      vt_resp=$(curl -ks -X GET "$list_url" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer $ACCESS_TOKEN" \
        -H "X-Project-Id: ${PROJECT_ID:-}" \
        -H "X-Provider-Id: ${PROVIDER_ID:-}" 2>&1)
    else
      vt_resp=$(curl -ks -X GET "$list_url" \
        -H "Content-Type: application/json" \
        -H "Cookie: $vt_cookie" \
        -H "X-Project-Id: ${PROJECT_ID:-}" \
        -H "X-Provider-Id: ${PROVIDER_ID:-}" 2>&1)
    fi
    if echo "$vt_resp" | grep -q "curl:"; then
      continue
    fi
    last_http_body="$vt_resp"
    try_arr=$(echo "$vt_resp" | $JQ_CMD -c '
      if (.data | type == "array") then .data
      elif (.data.volumeTypes | type == "array") then .data.volumeTypes
      elif (.data.list | type == "array") then .data.list
      elif (.data.volumeType != null) then [.data.volumeType]
      elif (.content | type == "array") then .content
      else [] end
    ' 2>/dev/null)
    try_len=$(echo "$try_arr" | $JQ_CMD 'length' 2>/dev/null || echo "0")
    if [[ -n "$try_len" && "$try_len" != "0" && "$try_arr" != "[]" && "$try_arr" != "null" ]]; then
      break
    fi
  done

  vt_resp="$last_http_body"
  if [[ -z "$vt_resp" ]]; then
    echo "❌ API 호출 실패 또는 응답 없음"
    return 1
  fi

  arr_json=$(echo "$vt_resp" | $JQ_CMD -c '
    if (.data | type == "array") then .data
    elif (.data.volumeTypes | type == "array") then .data.volumeTypes
    elif (.data.list | type == "array") then .data.list
    elif (.data.volumeType != null) then [.data.volumeType]
    elif (.content | type == "array") then .content
    else [] end
  ' 2>/dev/null)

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
  if [[ -z "$count" || "$count" == "0" ]]; then
    echo ""
    echo "⚠️ 조회된 볼륨 타입이 없습니다."
    echo "   수동으로 입력하거나 [b]를 눌러 이전 단계로 돌아가세요."
    echo ""
    echo "참고용 응답 일부:"
    echo "$vt_resp" | $JQ_CMD '.' 2>/dev/null | head -40 || echo "$vt_resp" | head -25
    echo ""
    read -rp "▶ Volume Type ID 직접 입력 (비우면 취소, b: 뒤로가기): " manual_id
    case "$manual_id" in
      b|B) echo "❌ 볼륨 타입 선택이 취소되었습니다 (뒤로가기)." && return 1 ;;
    esac
    if [[ -n "$manual_id" ]]; then
      export VOLUME_TYPE_ID="$manual_id"
      export VOLUME_TYPE_NAME="$manual_id"
      echo "[OK] 선택된 볼륨 타입 ID: $VOLUME_TYPE_ID"
      return 0
    fi
    return 1
  fi

  local i vid vname
  for ((i=0; i<count; i++)); do
    vid=$(echo "$sorted_json" | $JQ_CMD -r ".[$i] | .id // .volumeType.id // .volumeTypeId // empty" 2>/dev/null)
    vname=$(echo "$sorted_json" | $JQ_CMD -r ".[$i] | .name // .volumeType.name // .displayName // empty" 2>/dev/null)
    if [[ -n "$vid" && "$vid" != "null" ]]; then
      vt_ids+=("$vid")
      vt_names+=("${vname:-$vid}")
    fi
  done

  local vt_count=${#vt_ids[@]}
  if [[ $vt_count -eq 0 ]]; then
    echo ""
    echo "⚠️ 파싱된 볼륨 타입이 없습니다."
    echo "   수동으로 입력하거나 [b]를 눌러 이전 단계로 돌아가세요."
    echo ""
    echo "참고용 응답 일부:"
    echo "$vt_resp" | $JQ_CMD '.' 2>/dev/null | head -40 || echo "$vt_resp" | head -25
    echo ""
    read -rp "▶ Volume Type ID 직접 입력 (비우면 취소, b: 뒤로가기): " manual_id
    case "$manual_id" in
      b|B) echo "❌ 볼륨 타입 선택이 취소되었습니다 (뒤로가기)." && return 1 ;;
    esac
    if [[ -n "$manual_id" ]]; then
      export VOLUME_TYPE_ID="$manual_id"
      export VOLUME_TYPE_NAME="$manual_id"
      echo "[OK] 선택된 볼륨 타입 ID: $VOLUME_TYPE_ID"
      return 0
    fi
    return 1
  fi

  echo ""
  _cb_select_vol_type_divider_thin
  echo -e "☰ ${BLUE}사용 가능한 볼륨 타입${NC}"
  _cb_select_vol_type_divider_thin

  local max_nw=0
  local _j
  for ((_j=0; _j<vt_count; _j++)); do
    [[ ${#vt_names[$_j]} -gt $max_nw ]] && max_nw=${#vt_names[$_j]}
  done

  for ((i=0; i<vt_count; i++)); do
    printf " ${CYAN}[%d]${NC} %-*s  (%s)\n" "$((i+1))" "$max_nw" "${vt_names[$i]}" "${vt_ids[$i]}"
  done
  echo ""
  printf " ${CYAN}[0]${NC} 수동 입력\n"
  printf " ${CYAN}[b]${NC} 뒤로가기\n"
  echo ""

  local selected_id selected_name vt_choice idx manual_id
  while true; do
    read -rp "▶ 선택 (1-${vt_count} / 0 / b): " vt_choice
    case "$vt_choice" in
      b|B) echo "❌ 볼륨 타입 선택이 취소되었습니다 (뒤로가기)." && return 1 ;;
    esac
    if [[ "$vt_choice" == "0" ]]; then
      read -rp "▶ Volume Type ID 직접 입력: " manual_id
      case "$manual_id" in
        b|B) echo "❌ 볼륨 타입 선택이 취소되었습니다 (뒤로가기)." && return 1 ;;
      esac
      if [[ -n "$manual_id" ]]; then
        selected_id="$manual_id"
        selected_name="$manual_id"
        break
      else
        echo "❌ 입력이 비어있습니다."
        continue
      fi
    elif [[ "$vt_choice" =~ ^[0-9]+$ ]] && [[ "$vt_choice" -ge 1 && "$vt_choice" -le "$vt_count" ]]; then
      idx=$((vt_choice - 1))
      selected_id="${vt_ids[$idx]}"
      selected_name="${vt_names[$idx]}"
      break
    else
      echo "❌ 잘못된 선택입니다. 1-${vt_count}, 0, b 중 입력하세요."
    fi
  done

  export VOLUME_TYPE_ID="$selected_id"
  export VOLUME_TYPE_NAME="$selected_name"
  echo "[OK] 선택된 볼륨 타입: ${selected_name} ($VOLUME_TYPE_ID)"
  [[ -n "$VOLUME_TYPE_ID" && "$VOLUME_TYPE_ID" != "null" ]]
}
