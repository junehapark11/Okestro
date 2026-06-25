#!/bin/bash
# CEPH (SDS+) Block 공통 — NVMe-oF cluster/service 조회·배치·대기

if [[ "${CEPH_BLOCK_LIB_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export CEPH_BLOCK_LIB_LOADED="true"

# GET — ceph_http_prepare·CURL_OPTS 사용 (Cookie·X-Session-Id 등 Contrabass와 동일)
_ceph_block_curl_get() {
  local path="$1" extra_query="${2:-}" resp="" url

  url="${DOMAIN}${path}?provider=${PROVIDER_ID}"
  [[ -n "$extra_query" ]] && url="${url}&${extra_query}"

  if declare -f ceph_http_prepare &>/dev/null; then
    ceph_http_prepare
  fi

  if declare -f cb_step_safe_curl_into &>/dev/null; then
    cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -X GET "$url" || return 1
    printf '%s' "$resp"
    return 0
  fi

  curl -ks -X GET "$url" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "Authorization: Bearer ${ACCESS_TOKEN:-}" \
    ${AUTH_COOKIE:+-H "Cookie: $AUTH_COOKIE"} 2>/dev/null
}

# cluster/service 응답 → 서비스 배열 (admin/list 형식 차이 흡수)
_ceph_block_service_items() {
  echo "$1" | "$JQ_CMD" -c '
    if (.data | type) == "array" then .data
    elif (.data.services? | type) == "array" then .data.services
    elif (.data.items? | type) == "array" then .data.items
    elif (.data.list? | type) == "array" then .data.list
    elif (.data.content? | type) == "array" then .data.content
    elif (.data.records? | type) == "array" then .data.records
    else [] end
  ' 2>/dev/null
}

_ceph_block_service_usable() {
  local resp="$1" dtype rc status
  [[ -n "$resp" ]] || return 1
  rc=$(echo "$resp" | "$JQ_CMD" -r '.returnCode // empty' 2>/dev/null)
  status=$(echo "$resp" | "$JQ_CMD" -r '.status // empty' 2>/dev/null)
  [[ "$rc" == "604" || "$status" == "TOKEN_NOT_VERIFY" ]] && return 1
  dtype=$(echo "$resp" | "$JQ_CMD" -r '.data | type' 2>/dev/null)
  [[ "$dtype" == "null" || -z "$dtype" ]] && return 1
  return 0
}

# GET /cluster/service* (admin → list → list)
_ceph_block_fetch_service_list() {
  local resp api_path count best=""
  for api_path in "/cluster/service/admin" "/cluster/service/list" "/cluster/service"; do
    resp=$(_ceph_block_curl_get "$api_path") || resp=""
    if _ceph_block_service_usable "$resp"; then
      count=$(echo "$(_ceph_block_service_items "$resp")" | "$JQ_CMD" 'length' 2>/dev/null)
      count="${count:-0}"
      if [[ "$count" -gt 0 ]]; then
        echo "$resp"
        return 0
      fi
      [[ -z "$best" ]] && best="$resp"
    fi
  done
  resp=$(_ceph_block_curl_get "/cluster/service" "serviceType=nvmeof") || resp=""
  if _ceph_block_service_usable "$resp"; then
    count=$(echo "$(_ceph_block_service_items "$resp")" | "$JQ_CMD" 'length' 2>/dev/null)
    count="${count:-0}"
    if [[ "$count" -gt 0 ]]; then
      echo "$resp"
      return 0
    fi
    [[ -z "$best" ]] && best="$resp"
  fi
  [[ -n "$best" ]] && echo "$best" && return 0
  return 1
}

# nvmeof 서비스 목록 TSV: name, serviceId, pool, group, status
_ceph_block_nvmeof_tsv() {
  echo "$(_ceph_block_service_items "$1")" | "$JQ_CMD" -r '
    [.[]? | select(
        ((.serviceName // .name // .service_name // .id // "" | ascii_downcase) | contains("nvmeof"))
        or ((.serviceSpec.serviceType // .serviceType // "" | ascii_downcase) == "nvmeof")
      )]
    | .[] | [
        (.serviceName // .name // .service_name // .id // ""),
        (.serviceSpec.serviceId // .serviceId // ""),
        (.serviceSpec.pool // .pool // ""),
        (.serviceSpec.group // .group // ""),
        (.status // .serviceStatus // .state // "-")
      ] | @tsv
  ' 2>/dev/null
}

_ceph_block_nvme_gw_group() {
  local grp="$1" svc_name="$2" svc_id="${3:-}"
  if [[ -n "$grp" && "$grp" != "null" && "$grp" != "-" ]]; then
    echo "$grp"
    return 0
  fi
  if [[ -n "$svc_id" && "$svc_id" == *.* ]]; then
    echo "${svc_id##*.}"
    return 0
  fi
  if [[ "$svc_name" == nvmeof.* ]]; then
    local tail="${svc_name#nvmeof.}"
    [[ "$tail" == *.* ]] && { echo "${tail##*.}"; return 0; }
  fi
  return 1
}

_ceph_block_daemon_status() {
  local resp="$1" st
  st=$(echo "$resp" | "$JQ_CMD" -r '
    (.data // empty)
    | if type == "array" then . elif type == "object" then (.daemons // .items // []) else [] end
    | .[] | (.statusDesc // .status // .daemon_status // .state // empty)
    | select(. != "" and . != null) | ascii_downcase
  ' 2>/dev/null)
  [[ -z "$st" ]] && { echo "unknown"; return; }
  if grep -qx "running" <<< "$st"; then
    echo "running"
  else
    echo "$st" | head -n1
  fi
}

_ceph_block_wait_nvme_running() {
  local service_name="$1" max="${2:-24}" interval=5 post_wait=60
  local i resp st
  local -i lw="${CB_STEP_RESULT_LABEL_WIDTH:-20}"
  local -i max_sec=$((max * interval))
  echo ""
  echo "⏳ NVMe-oF 서비스 running 대기 (max ${max_sec}s)"
  printf '   %-*s : %s\n' "$lw" "Name" "$service_name"
  for ((i = 1; i <= max; i++)); do
    resp=$(_ceph_block_curl_get "/cluster/service/${service_name}/daemons")
    st=$(_ceph_block_daemon_status "$resp")
    if [[ "$st" == "running" ]]; then
      printf "   [%d/%d] running\n" "$i" "$max"
      echo "⏳ running 확인 후 ${post_wait}초 추가 대기..."
      sleep "$post_wait"
      return 0
    fi
    printf "   [%d/%d] %s\n" "$i" "$max" "${st:-unknown}"
    [[ $i -lt $max ]] && sleep "$interval"
  done
  echo "❌ NVMe-oF running 타임아웃: $service_name"
  return 1
}

_ceph_block_nvme_placement_json() {
  "$JQ_CMD" -c -n --arg csv "${CEPH_SELECTED_HOSTS:-}" \
    'if $csv == "" then {}
     else ($csv | split(",") | map(select(length > 0))) as $h
     | if ($h | length) > 0 then {count: (($h | length | tostring)), hosts: $h} else {} end
     end'
}

# NVMe-oF TSV → 배열 (nameref: names ids pools groups status)
_ceph_block_nvmeof_load_arrays() {
  local service_resp="$1"
  local -n _out_names=$2 _out_ids=$3 _out_pools=$4 _out_groups=$5 _out_status=$6
  local name sid pool grp st

  _out_names=() _out_ids=() _out_pools=() _out_groups=() _out_status=()
  while IFS=$'\t' read -r name sid pool grp st; do
    [[ -z "$name" ]] && continue
    _out_names+=("$name")
    _out_ids+=("$sid")
    _out_pools+=("$pool")
    _out_groups+=("$grp")
    _out_status+=("$st")
  done < <(_ceph_block_nvmeof_tsv "$service_resp")
}

_ceph_block_apply_nvme_selection() {
  local idx="$1"
  local -n _sel_names=$2 _sel_ids=$3 _sel_pools=$4 _sel_groups=$5
  local name sid pool grp

  name="${_sel_names[$idx]}"
  sid="${_sel_ids[$idx]}"
  pool="${_sel_pools[$idx]}"
  grp="${_sel_groups[$idx]}"
  [[ -z "$grp" && "$name" == nvmeof.* ]] && grp="${name##*.}"
  SELECT_NVME_SVC_NAME="$name"
  SELECT_NVME_SVC_POOL="$pool"
  SELECT_NVME_SVC_GROUP="$grp"
  SELECT_NVME_SVC_GW_GROUP=$(_ceph_block_nvme_gw_group "$grp" "$name" "$sid" || true)
}

_ceph_block_nvmeof_service_count() {
  local service_resp="${1:-}" count=0
  [[ -z "$service_resp" ]] && { echo 0; return 0; }
  count=$(wc -l < <(_ceph_block_nvmeof_tsv "$service_resp") 2>/dev/null | tr -d '[:space:]')
  echo "${count:-0}"
}

_ceph_block_print_nvme_empty_auto_create_notice() {
  echo ""
  echo "📋 NVMe-oF 서비스 조회"
  if declare -F ui_divider &>/dev/null; then
    ui_divider thin
  fi
  echo ""
  echo "사용 가능한 NVMe-oF 서비스가 없습니다."
  echo ""
  echo "NVMe Subsystem 생성에는 NVMe-oF 서비스가 필요합니다."
  echo "테스트 수행을 위해 NVMe-oF 서비스를 생성합니다."
  echo ""
}

_ceph_block_print_nvme_select_header() {
  echo ""
  echo "📋 NVMe-oF 서비스 조회"
  if declare -F ui_divider &>/dev/null; then
    ui_divider thin
  fi
  echo ""
  echo "사용 가능한 NVMe-oF 서비스가 조회되었습니다."
  echo "NVMe Subsystem 생성에 사용할 서비스를 선택하세요."
  echo ""
}

_ceph_block_print_nvme_reuse_info() {
  local svc="$1" gw="$2"
  echo ""
  echo "ℹ️ 기존 NVMe-oF 서비스를 사용합니다."
  echo ""
  printf '   %-20s : %s\n' "Service Name" "$svc"
  printf '   %-20s : %s\n' "Gateway Group" "$gw"
  echo ""
}

_ceph_block_nvmeof_display_group() {
  local name="$1" grp="$2"
  [[ -n "$grp" && "$grp" != "-" && "$grp" != "null" ]] || grp="${name##*.}"
  [[ -n "$grp" && "$grp" != "nvmeof" ]] && echo "$grp" || echo "-"
}

# NVMe-oF 선택 메뉴 — 서비스명 최대 길이 기준 열 정렬
_ceph_block_nvme_menu_name_width() {
  local -n _w_names=$1
  local w=0 len idx
  for ((idx = 0; idx < ${#_w_names[@]}; idx++)); do
    len=${#_w_names[$idx]}
    (( len > w )) && w=$len
  done
  echo "$w"
}

# NVMe Subsystem용 서비스 선택 (0=성공, 2=취소)
# $2=1 — [n] 신규 생성 허용(기본), 0 — 목록에서만 선택
_ceph_block_select_nvme_for_subsystem() {
  local service_resp="${1:-}" allow_create="${2:-1}"
  local count=0 choice idx=0 grp_disp="" name_w=0 invalid_hint=""
  local -a _names=() _ids=() _pools=() _groups=() _status=()
  local _log_file="${CB_STEP_LOG_FILE:-}" _tee_paused=0

  : "${CYAN:=}" "${NC:=}"

  NVME_SVC_ACTION="create"
  SELECT_NVME_SVC_NAME="" SELECT_NVME_SVC_POOL=""
  SELECT_NVME_SVC_GROUP="" SELECT_NVME_SVC_GW_GROUP=""

  if [[ -n "$service_resp" ]]; then
    _ceph_block_nvmeof_load_arrays "$service_resp" _names _ids _pools _groups _status
  fi
  count=${#_names[@]}
  [[ "$count" -gt 0 ]] && name_w=$(_ceph_block_nvme_menu_name_width _names)
  if [[ "$allow_create" == "1" ]]; then
    invalid_hint="1~${count}, n, 0"
  else
    invalid_hint="1~${count}, 0"
  fi

  if [[ "${CB_STEP_LOG_TEE_ACTIVE:-}" == "1" && -n "$_log_file" ]]; then
    cb_step_log_restore_stdout
    _tee_paused=1
  fi

  _ceph_block_print_nvme_select_header
  for ((idx = 0; idx < count; idx++)); do
    grp_disp="$(_ceph_block_nvmeof_display_group "${_names[$idx]}" "${_groups[$idx]}")"
    printf "  ${CYAN}[%d]${NC} %-*s | Group: %s\n" "$((idx + 1))" "$name_w" "${_names[$idx]}" "$grp_disp"
  done
  echo ""
  [[ "$allow_create" == "1" ]] && echo -e "  ${CYAN}[n]${NC} 테스트용 NVMe-oF 서비스 생성"
  echo -e "  ${CYAN}[0]${NC} 취소"
  echo ""

  while true; do
    read -rp "Select > " choice
    choice="${choice//$'\r'/}"
    choice="${choice//[[:space:]]/}"
    [[ "$choice" == "０" ]] && choice="0"
    [[ "$choice" == "ｎ" || "$choice" == "Ｎ" ]] && choice="n"
    case "$choice" in
      0)
        NVME_SVC_ACTION="cancel"
        [[ "$_tee_paused" == "1" ]] && ceph_step_log_resume "$_log_file"
        return 2
        ;;
      n|N)
        if [[ "$allow_create" == "1" ]]; then
          NVME_SVC_ACTION="create"
          [[ "$_tee_paused" == "1" ]] && ceph_step_log_resume "$_log_file"
          return 0
        fi
        echo "⚠️ 잘못된 입력입니다. ${invalid_hint} 중에서 선택하세요."
        sleep 1
        [[ -t 1 ]] && printf '\033[2A\r\033[0J'
        ;;
      *)
        if [[ "$choice" =~ ^[0-9]+$ && "$choice" -ge 1 && "$choice" -le "$count" ]]; then
          _ceph_block_apply_nvme_selection $((choice - 1)) _names _ids _pools _groups
          SELECT_NVME_SVC_STATUS="${_status[$((choice - 1))]}"
          NVME_SVC_ACTION="reuse"
          [[ "$_tee_paused" == "1" ]] && ceph_step_log_resume "$_log_file"
          return 0
        fi
        echo "⚠️ 잘못된 입력입니다. ${invalid_hint} 중에서 선택하세요."
        sleep 1
        [[ -t 1 ]] && printf '\033[2A\r\033[0J'
        ;;
    esac
  done
}

_ceph_block_fetch_rbd_gw_groups() {
  local api_path resp
  for api_path in \
    "/rbd/nvme/gateway/group/list" \
    "/rbd/nvme/gateway/list" \
    "/rbd/nvme/gw-group/list"; do
    resp=$(_ceph_block_curl_get "$api_path") || continue
    if echo "$resp" | "$JQ_CMD" -e '.data' >/dev/null 2>&1; then
      echo "$resp" | "$JQ_CMD" -r '
        [.data[]?
          | if type == "string" then .
            else (.group // .gwGroup // .gatewayGroup // .name // .id // empty)
            end
          | select(. != "" and . != null)
        ] | unique | .[]
      ' 2>/dev/null
      return 0
    fi
  done
  return 1
}

_ceph_block_resolve_gw_group() {
  local service_resp="$1" svc_name="$2" fallback="${3:-}"
  local items item grp sid detail di explicit_gw
  local -a candidates=()
  local c g rbd_list resolved="" seen=""
  items=$(_ceph_block_service_items "$service_resp")
  item=$(echo "$items" | "$JQ_CMD" -c --arg sn "$svc_name" \
    '[.[]? | select((.serviceName // .name // .id // "") == $sn)][0] // empty' 2>/dev/null)
  grp=$(echo "$item" | "$JQ_CMD" -r '.serviceSpec.group // .group // empty' 2>/dev/null)
  sid=$(echo "$item" | "$JQ_CMD" -r '.serviceSpec.serviceId // .serviceId // empty' 2>/dev/null)
  explicit_gw=$(echo "$item" | "$JQ_CMD" -r \
    '.gwGroup // .gatewayGroup // .serviceSpec.gwGroup // empty' 2>/dev/null)
  if [[ -z "$grp" || "$grp" == "null" ]]; then
    detail=$(_ceph_block_curl_get "/cluster/service/${svc_name}")
    if [[ -n "$detail" ]]; then
      di=$(echo "$detail" | "$JQ_CMD" -c '.data // .' 2>/dev/null)
      grp=$(echo "$di" | "$JQ_CMD" -r '.serviceSpec.group // .group // empty' 2>/dev/null)
      [[ -z "$sid" || "$sid" == "null" ]] && \
        sid=$(echo "$di" | "$JQ_CMD" -r '.serviceSpec.serviceId // .serviceId // empty' 2>/dev/null)
      [[ -z "$explicit_gw" || "$explicit_gw" == "null" ]] && explicit_gw=$(echo "$di" | "$JQ_CMD" -r \
        '.gwGroup // .gatewayGroup // .serviceSpec.gwGroup // empty' 2>/dev/null)
    fi
  fi
  [[ -n "$explicit_gw" && "$explicit_gw" != "null" ]] && candidates+=("$explicit_gw")
  c=$(_ceph_block_nvme_gw_group "$grp" "$svc_name" "$sid" || true)
  [[ -n "$c" ]] && candidates+=("$c")
  [[ -n "$grp" && "$grp" != "null" ]] && candidates+=("$grp")
  [[ -n "$fallback" ]] && candidates+=("$fallback")
  rbd_list=$(_ceph_block_fetch_rbd_gw_groups 2>/dev/null) || rbd_list=""
  if [[ -n "$rbd_list" ]]; then
    for c in "${candidates[@]}"; do
      [[ -z "$c" ]] && continue
      while IFS= read -r g; do
        [[ "$g" == "$c" ]] && resolved="$c" && break
      done <<< "$rbd_list"
      [[ -n "$resolved" ]] && break
    done
    if [[ -z "$resolved" ]]; then
      while IFS= read -r g; do
        [[ -z "$g" ]] && continue
        if [[ -n "$grp" && "$g" == "$grp" ]]; then resolved="$g"; break; fi
        if [[ -n "$grp" && "$g" == *"$grp"* ]]; then resolved="$g"; break; fi
        if [[ -n "$sid" && "$g" == *"${sid##*.}"* ]]; then resolved="$g"; break; fi
      done <<< "$rbd_list"
    fi
  fi
  if [[ -z "$resolved" ]]; then
    for c in "${candidates[@]}"; do
      [[ -z "$c" ]] && continue
      [[ " $seen " == *" $c "* ]] && continue
      seen+="$c "
      resolved="$c"
      break
    done
  fi
  [[ -n "$resolved" ]] && echo "$resolved"
}

# running 대기 → 목록 재조회 → Subsystem용 NVMe-oF 재선택
ceph_block_wait_and_select_nvme_service() {
  local expected_name="$1" max="${2:-72}" refreshed_resp="" rc=0

  NVME_SERVICE_RESP_REFRESHED=""

  if ! _ceph_block_wait_nvme_running "$expected_name" "$max"; then
    return 1
  fi

  refreshed_resp=$(_ceph_block_fetch_service_list 2>/dev/null) || refreshed_resp=""
  [[ -z "$refreshed_resp" ]] && return 1

  NVME_SERVICE_RESP_REFRESHED="$refreshed_resp"
  _ceph_block_select_nvme_for_subsystem "$refreshed_resp" 0
  rc=$?
  case "$rc" in
    0) return 0 ;;
    2) echo "❌ NVMe-oF 서비스 선택이 취소되었습니다."; return 1 ;;
    *) return 1 ;;
  esac
}

_ceph_block_resolve_nvme_delete_name() {
  local pool="${1:-}" group="${2:-}" gw_group="${3:-}" sid="" resp match=""
  if [[ -n "$gw_group" && "$gw_group" == *.nvme ]]; then
    sid="${gw_group%.nvme}"
    [[ -n "$sid" && "$sid" != "nvme" ]] && { echo "nvmeof.${sid}"; return 0; }
  fi
  [[ -n "$pool" && -n "$gw_group" && "$gw_group" != *.* && "$gw_group" != "nvme" ]] && \
    { echo "nvmeof.${pool}.${gw_group}"; return 0; }
  [[ -n "$pool" && -n "$group" && "$group" != "nvme" ]] && \
    { echo "nvmeof.${pool}.${group}"; return 0; }
  pool="${pool:-${CLUSTER_REPLICATED_POOL_NAME:-}}"
  [[ -z "$pool" ]] && return 1
  resp=$(_ceph_block_fetch_service_list 2>/dev/null) || return 1
  while IFS= read -r n; do
    [[ -z "$n" ]] && continue
    [[ "$n" == "nvmeof.${pool}."* ]] && { echo "$n"; return 0; }
  done < <(_ceph_block_nvmeof_tsv "$resp" | cut -f1)
  while IFS= read -r n; do
    [[ -z "$n" ]] && continue
    [[ "$n" == *"${pool}"* ]] && { match="$n"; break; }
  done < <(_ceph_block_nvmeof_tsv "$resp" | cut -f1)
  [[ -n "$match" ]] && { echo "$match"; return 0; }
  return 1
}

_ceph_block_should_delete_nvme_service() {
  [[ "${BLOCK_NVME_REUSED:-}" == "1" ]] && return 1
  [[ "${BLOCK_NVME_OWNS_SERVICE:-}" == "1" ]] && return 0
  return 1
}

# Block 버전 라벨 (304=3.0.4, 305=3.0.5, 306=3.0.6)
_ceph_block_version_label() {
  case "$1" in
    304) echo "3.0.4" ;;
    305) echo "3.0.5" ;;
    306) echo "3.0.6" ;;
    *) echo "$1" ;;
  esac
}

# Block 시나리오 단계 요약 (304/305/306)
_ceph_block_scenario_steps_line() {
  case "$1" in
    304) echo "RBD Image + Snapshot" ;;
    305|306) echo "NVMe-oF + Subsystem + RBD + Snapshot" ;;
    *) echo "" ;;
  esac
}

_ceph_block_print_scenario_apply() {
  local code="$1"
  local label steps
  label="$(_ceph_block_version_label "$code")"
  steps="$(_ceph_block_scenario_steps_line "$code")"
  if [[ -n "$steps" ]]; then
    echo "ℹ️ ${label} 시나리오 적용 (${steps})"
  else
    echo "ℹ️ ${label} 시나리오 적용"
  fi
  echo ""
}

# NVMe-oF + Subsystem 포함 Block 버전 (3.0.5 / 3.0.6)
_ceph_block_version_has_nvme() {
  [[ "$1" == "305" || "$1" == "306" ]]
}

# API 버전 문자열 → Block 시나리오 코드 (304/305/306)
_ceph_block_version_code_from_solution() {
  local raw="${1#v}"
  raw="${raw//[[:space:]]/}"
  case "$raw" in
    3.0.4|304|3.0.4.*) echo "304"; return 0 ;;
    3.0.5|305|3.0.5.*) echo "305"; return 0 ;;
    3.0.6|306|3.0.6.*) echo "306"; return 0 ;;
  esac
  return 1
}

# API 버전 표시 (메뉴 VERSION과 동일 — v 접두)
_ceph_block_solution_version_display() {
  local sv="${1:-}"
  [[ -z "$sv" ]] && return 0
  [[ "$sv" == v* ]] && { echo "$sv"; return 0; }
  echo "v${sv}"
}

# Pool 확인 후 — VERSION 자동 감지 또는 수동 선택 (0=성공, 1=입력 오류 재시도용, 2=취소)
_ceph_block_resolve_create_version() {
  local pool="$1"
  local sv="" ver_disp="" ver_label="" code="" choice=""
  : "${CYAN:=}" "${PURPLE:=}" "${YELLOW:=}" "${NC:=}"

  CEPH_BLOCK_SOLUTION_VERSION=""

  _ceph_block_print_preflight() {
    echo ""
    echo "▶ Block 리소스 생성"
    declare -F ui_divider &>/dev/null && ui_divider thick
    echo ""
    echo "📋 사전조건 확인"
    printf '   • %-18s : %s\n' "Version" "$1"
    printf '   • %-18s : ' "Replicated Pool"
    echo -e "${PURPLE}${pool}${NC}"
    echo ""
  }

  sv="$(_ceph_fetch_solution_version 2>/dev/null || true)"
  if [[ -n "$sv" ]] && code="$(_ceph_block_version_code_from_solution "$sv" 2>/dev/null)"; then
    CEPH_BLOCK_VERSION="$code"
    CEPH_BLOCK_SOLUTION_VERSION="$sv"
    ver_disp="$(_ceph_block_solution_version_display "$sv")"
    _ceph_block_print_preflight "$ver_disp"
    _ceph_block_print_scenario_apply "$code"
    return 0
  fi

  _ceph_block_print_preflight "감지 실패"
  echo -e "${YELLOW}⚠️ 솔루션 버전을 확인할 수 없습니다.${NC}"
  echo "   수행할 Block 시나리오 버전을 선택하세요."
  echo ""

  while true; do
    declare -F ui_divider &>/dev/null && ui_divider thin
    echo -e "  ${CYAN}[1]${NC} 3.0.4  — RBD Image + Snapshot"
    echo -e "  ${CYAN}[2]${NC} 3.0.5  — NVMe-oF + Subsystem + RBD + Snapshot"
    echo -e "  ${CYAN}[3]${NC} 3.0.6  — NVMe-oF + Subsystem + RBD + Snapshot"
    echo -e "  ${CYAN}[0]${NC} 취소"
    declare -F ui_divider &>/dev/null && ui_divider thin
    read -rp "Select > " choice
    choice="${choice//$'\r'/}"
    choice="${choice//[[:space:]]/}"
    case "$choice" in
      1) CEPH_BLOCK_VERSION="304"; _ceph_block_print_scenario_apply 304; return 0 ;;
      2) CEPH_BLOCK_VERSION="305"; _ceph_block_print_scenario_apply 305; return 0 ;;
      3) CEPH_BLOCK_VERSION="306"; _ceph_block_print_scenario_apply 306; return 0 ;;
      0) return 2 ;;
      *)
        echo "⚠️ 잘못된 입력입니다. 0~3 중에서 선택하세요."
        sleep 1
        ;;
    esac
  done
}
