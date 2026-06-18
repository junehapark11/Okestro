#!/bin/bash
# CEPH (SDS+) Block 공통 — NVMe-oF cluster/service 조회·배치·대기

if [[ "${CEPH_BLOCK_LIB_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export CEPH_BLOCK_LIB_LOADED="true"

_ceph_block_session_id() {
  if declare -f get_jwt_claim &>/dev/null && [[ -n "${ACCESS_TOKEN:-}" ]]; then
    get_jwt_claim "$ACCESS_TOKEN" sessionId
    return 0
  fi
  local payload padded
  payload=$(echo "${ACCESS_TOKEN:-}" | cut -d'.' -f2)
  [[ -z "$payload" ]] && return 0
  case $((${#payload} % 4)) in
    2) padded="${payload}==" ;;
    3) padded="${payload}=" ;;
    *) padded="$payload" ;;
  esac
  echo "$padded" | { base64 -D 2>/dev/null || base64 -d 2>/dev/null; } \
    | "$JQ_CMD" -r '.sessionId // empty' 2>/dev/null
}

_ceph_block_curl_get() {
  local path="$1" sid
  sid=$(_ceph_block_session_id)
  curl -ks -X GET "$DOMAIN${path}?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "X-User-Id: ${USER_ID:-}" \
    -H "X-Session-Id: ${sid:-}" \
    -H "Authorization: Bearer ${ACCESS_TOKEN:-}" 2>/dev/null
}

_ceph_block_service_items() {
  echo "$1" | "$JQ_CMD" -c '
    if (.data | type) == "array" then .data
    elif (.data.services? | type) == "array" then .data.services
    elif (.data.items? | type) == "array" then .data.items
    elif (.data.list? | type) == "array" then .data.list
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
  [[ -n "$best" ]] && echo "$best" && return 0
  return 1
}

# nvmeof 서비스 목록 TSV: name, serviceId, pool, group, status
_ceph_block_nvmeof_tsv() {
  echo "$(_ceph_block_service_items "$1")" | "$JQ_CMD" -r '
    [.[]? | select(
        ((.serviceName // .name // .id // "" | ascii_downcase) | contains("nvmeof"))
        or ((.serviceSpec.serviceType // .serviceType // "" | ascii_downcase) == "nvmeof")
      )]
    | .[] | [
        (.serviceName // .name // .id // ""),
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
  echo ""
  echo "⏳ NVMe-oF 서비스 running 대기: $service_name"
  echo "   GET /cluster/service/${service_name}/daemons (${interval}초 간격, 최대 $((max * interval))초)"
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

_ceph_block_print_nvme_placement() {
  local json="$1" hosts count _lw=0
  local _lh="• Placement Hosts" _lc="• Placement Count"
  if [[ "$json" == "{}" || -z "$json" ]]; then
    hosts="-"
    count="(자동)"
  else
    hosts=$("$JQ_CMD" -n -r --argjson p "$json" \
      'if ($p.hosts? | length) > 0 then $p.hosts | join(", ") else "-" end')
    count=$("$JQ_CMD" -n -r --argjson p "$json" '$p.count // "(자동)"')
  fi
  [[ ${#_lh} -gt _lw ]] && _lw=${#_lh}
  [[ ${#_lc} -gt _lw ]] && _lw=${#_lc}
  printf '%-*s : %s\n' "$_lw" "$_lh" "$hosts"
  printf '%-*s : %s\n' "$_lw" "$_lc" "$count"
}

_ceph_block_select_nvme_action() {
  local service_resp="$1" count=0 choice idx=0
  local -a _names=() _ids=() _pools=() _groups=() _status=()
  local name sid pool grp st

  NVME_SVC_ACTION="create"
  SELECT_NVME_SVC_NAME="" SELECT_NVME_SVC_POOL=""
  SELECT_NVME_SVC_GROUP="" SELECT_NVME_SVC_GW_GROUP=""

  while IFS=$'\t' read -r name sid pool grp st; do
    [[ -z "$name" ]] && continue
    _names+=("$name")
    _ids+=("$sid")
    _pools+=("$pool")
    _groups+=("$grp")
    _status+=("$st")
    ((count++)) || true
  done < <(_ceph_block_nvmeof_tsv "$service_resp")

  [[ "$count" -eq 0 ]] && return 0

  echo ""
  echo "💡 기존 NVMe-oF 서비스 ${count}개 — 동일 노드 추가 생성 시 포트 충돌 가능"
  echo "   [1] 재사용  [2] 신규 생성  [0] 취소"
  while true; do
    read -rp "NVMe-oF 선택 (0-2): " choice
    choice="${choice//[[:space:]]/}"
    [[ "$choice" == "0" ]] && { NVME_SVC_ACTION="cancel"; return 0; }
    [[ "$choice" == "2" ]] && { NVME_SVC_ACTION="create"; return 0; }
    [[ "$choice" == "1" ]] && break
    echo "⚠️ 0-2 중에서 선택하세요."
  done

  echo ""
  echo "재사용할 서비스:"
  for ((idx = 0; idx < count; idx++)); do
    echo "   [$((idx + 1))] ${_names[$idx]} (status: ${_status[$idx]:-})"
  done
  echo "   [0] 취소"

  while true; do
    read -rp "선택 (0-${count}): " choice
    choice="${choice//[[:space:]]/}"
    [[ "$choice" == "0" ]] && { NVME_SVC_ACTION="cancel"; return 0; }
    if [[ "$choice" =~ ^[0-9]+$ && "$choice" -ge 1 && "$choice" -le "$count" ]]; then
      idx=$((choice - 1))
      name="${_names[$idx]}"
      sid="${_ids[$idx]}"
      pool="${_pools[$idx]}"
      grp="${_groups[$idx]}"
      [[ -z "$grp" && "$name" == nvmeof.* ]] && grp="${name##*.}"
      SELECT_NVME_SVC_NAME="$name"
      SELECT_NVME_SVC_POOL="$pool"
      SELECT_NVME_SVC_GROUP="$grp"
      SELECT_NVME_SVC_GW_GROUP=$(_ceph_block_nvme_gw_group "$grp" "$name" "$sid" || true)
      NVME_SVC_ACTION="reuse"
      return 0
    fi
    echo "⚠️ 0-${count} 중에서 선택하세요."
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

_ceph_block_nvmeof_names() {
  _ceph_block_nvmeof_tsv "$1" | cut -f1
}

_ceph_block_nvmeof_count() {
  local names n=0
  names=$(_ceph_block_nvmeof_names "$1")
  [[ -z "$names" ]] && { echo 0; return; }
  n=$(grep -c . <<< "$names" 2>/dev/null) || n=0
  echo "$n"
}

_ceph_block_debug_service_names() {
  local service_resp="$1" total
  total=$(echo "$(_ceph_block_service_items "$service_resp")" | "$JQ_CMD" 'length' 2>/dev/null)
  total="${total:-0}"
  echo ""
  echo "   [디버그] API 전체 서비스 ${total}개 (필드: serviceName / name / id)"
  _ceph_block_service_items "$service_resp" | "$JQ_CMD" -r '
    .[]?
    | "   - " + (.serviceName // .name // .id // "(이름없음)")
      + "  type=" + (.serviceSpec.serviceType // .serviceType // "-")
  ' 2>/dev/null
}

_ceph_block_nvmeof_hosts_from_item() {
  local item_json="$1" svc_name="${2:-}"
  [[ -z "$item_json" || "$item_json" == "null" ]] && return 0
  echo "$item_json" | "$JQ_CMD" -r --arg sn "$svc_name" '
    def normalize_daemon($name; $svc):
      if ($svc != "" and ($name | startswith($svc + "."))) then
        $name[($svc|length + 1):]
      elif ($svc != "" and ($name | startswith($svc + "/"))) then
        $name[($svc|length + 1):]
      elif ($name | test("/")) then ($name | split("/")[-1])
      else $name end;
    [
      (.hosts[]? | if type == "string" then . else (.hostname // .host // .name // empty) end),
      (.running[]? | if type == "string" then . else (.hostname // .host // .name // empty) end),
      (.daemons[]?.hostname // empty), (.daemons[]?.host // empty),
      (.serviceSpec.placement.hosts[]? // empty), (.placement.hosts[]? // empty),
      (.daemons[]?.name // empty), (.daemons[]?.daemon_name // empty)
    ]
    | map(select(. != "" and . != null))
    | map(normalize_daemon(.; $sn))
    | map(select(. != "" and . != $sn and . != "nvmeof"))
    | unique | .[]
  ' 2>/dev/null
}

_ceph_block_nvmeof_hosts_for_service() {
  local service_resp="$1" svc_name="$2"
  local items list_item detail detail_item all_hosts="" hn
  items=$(_ceph_block_service_items "$service_resp")
  list_item=$(echo "$items" | "$JQ_CMD" -c --arg sn "$svc_name" \
    '[.[]? | select((.serviceName // .name // .id // "") == $sn)][0] // empty' 2>/dev/null)
  if [[ -n "$list_item" && "$list_item" != "null" ]]; then
    while IFS= read -r hn; do
      [[ -n "$hn" ]] && all_hosts+="${hn}"$'\n'
    done < <(_ceph_block_nvmeof_hosts_from_item "$list_item" "$svc_name")
  fi
  detail=$(_ceph_block_curl_get "/cluster/service/${svc_name}")
  if [[ -n "$detail" ]]; then
    detail_item=$(echo "$detail" | "$JQ_CMD" -c '.data // .' 2>/dev/null)
    while IFS= read -r hn; do
      [[ -n "$hn" ]] && all_hosts+="${hn}"$'\n'
    done < <(_ceph_block_nvmeof_hosts_from_item "$detail_item" "$svc_name")
  fi
  printf '%s' "$all_hosts" | grep -v '^$' | sort -u
}

ceph_block_print_nvmeof_services_info() {
  local service_resp="$1" count idx=0
  local svc_name svc_type svc_id pool grp status placement_disp host_info
  local detail list_item items gw_group detail_item

  echo ""
  echo "══════════════════════════════════════════════════════════"
  echo "📋 NVMe-oF 서비스 조회 (GET /cluster/service/admin)"
  echo "   필터: serviceName에 nvmeof 포함 또는 serviceType=nvmeof"
  echo "══════════════════════════════════════════════════════════"
  echo "→ Provider ID : ${PROVIDER_ID:-}"
  echo "→ Cluster ID  : ${CEPH_CLUSTER_ID:-${SELECTED_PROVIDER_ID:-}}"
  echo ""

  count=$(_ceph_block_nvmeof_count "$service_resp")
  if [[ "$count" -eq 0 ]]; then
    echo "   nvmeof 서비스가 없습니다."
    _ceph_block_debug_service_names "$service_resp"
    echo "══════════════════════════════════════════════════════════"
    echo ""
    return 0
  fi

  echo "   총 ${count}개 NVMe-oF 서비스"
  echo ""

  while IFS= read -r svc_name; do
    [[ -z "$svc_name" ]] && continue
    ((idx++)) || true
    items=$(_ceph_block_service_items "$service_resp")
    list_item=$(echo "$items" | "$JQ_CMD" -c --arg sn "$svc_name" \
      '[.[]? | select((.serviceName // .name // .id // "") == $sn)][0] // empty' 2>/dev/null)
    svc_type=$(echo "$list_item" | "$JQ_CMD" -r '.serviceSpec.serviceType // .serviceType // "-"' 2>/dev/null)
    svc_id=$(echo "$list_item" | "$JQ_CMD" -r '.serviceSpec.serviceId // .serviceId // "-"' 2>/dev/null)
    pool=$(echo "$list_item" | "$JQ_CMD" -r '.serviceSpec.pool // .pool // "-"' 2>/dev/null)
    grp=$(echo "$list_item" | "$JQ_CMD" -r '.serviceSpec.group // .group // "-"' 2>/dev/null)
    status=$(echo "$list_item" | "$JQ_CMD" -r '.status // .serviceStatus // .state // "-"' 2>/dev/null)
    placement_disp=""
    if declare -f ceph_format_placement_display &>/dev/null; then
      placement_disp=$(ceph_format_placement_display "$list_item")
    fi
    host_info=$(_ceph_block_nvmeof_hosts_for_service "$service_resp" "$svc_name" | paste -sd ', ' -)
    detail=$(_ceph_block_curl_get "/cluster/service/${svc_name}")
    if [[ -n "$detail" ]]; then
      detail_item=$(echo "$detail" | "$JQ_CMD" -c '.data // .' 2>/dev/null)
      if [[ -z "$status" || "$status" == "-" ]]; then
        status=$(echo "$detail_item" | "$JQ_CMD" -r \
          '.status // .serviceStatus // .state // "-"' 2>/dev/null)
      fi
      if [[ -z "$placement_disp" ]] && declare -f ceph_format_placement_display &>/dev/null; then
        placement_disp=$(ceph_format_placement_display "$detail_item")
      fi
    fi
    gw_group=$(_ceph_block_nvme_gw_group "$grp" "$svc_name" "$svc_id" || true)
    gw_group="${gw_group:--}"
    echo "   [$idx] serviceName : $svc_name"
    echo "       serviceType : ${svc_type:--}"
    echo "       pool        : ${pool:--}"
    echo "       group       : ${grp:--}"
    echo "       gwGroup     : ${gw_group}"
    echo "       status      : ${status:-}"
    echo "       hosts       : ${host_info:-(조회 없음)}"
    echo "       placement   : ${placement_disp:-(-)}"
    echo ""
  done < <(_ceph_block_nvmeof_names "$service_resp")

  echo "══════════════════════════════════════════════════════════"
  echo ""
}

_ceph_block_print_nvmeof_host_map() {
  local service_resp="$1"
  local svc_name list_item items placement_disp count=0

  echo ""
  echo "── NVMe-oF 서비스별 placement (cluster/service) ──"
  items=$(_ceph_block_service_items "$service_resp")
  while IFS= read -r svc_name; do
    [[ -z "$svc_name" ]] && continue
    ((count++)) || true
    list_item=$(echo "$items" | "$JQ_CMD" -c --arg sn "$svc_name" \
      '[.[]? | select((.serviceName // .name // .id // "") == $sn)][0] // empty' 2>/dev/null)
    placement_disp=""
    if declare -f ceph_format_placement_display &>/dev/null; then
      placement_disp=$(ceph_format_placement_display "$list_item")
    fi
    echo "   ${svc_name}  →  placement: ${placement_disp:-(-)}"
  done < <(_ceph_block_nvmeof_names "$service_resp")
  [[ "$count" -eq 0 ]] && echo "   (nvmeof 서비스 없음)"
  echo ""
}

_ceph_block_select_nvme_service_interactive() {
  local service_resp="$1" count=0 choice idx=0
  local name sid pool grp st

  count=$(_ceph_block_nvmeof_count "$service_resp")
  [[ "$count" -eq 0 ]] && return 1

  echo ""
  echo "사용할 NVMe-oF 서비스 선택:"
  while IFS=$'\t' read -r name _sid pool grp st; do
    [[ -z "$name" ]] && continue
    ((idx++)) || true
    echo "   [$idx] $name  (status: ${st:-})"
  done < <(_ceph_block_nvmeof_tsv "$service_resp")
  echo "   [0] 취소"
  echo ""

  while true; do
    read -rp "서비스 선택 (0-${count}): " choice
    choice="${choice//[[:space:]]/}"
    [[ "$choice" == "0" ]] && return 1
    if [[ "$choice" =~ ^[0-9]+$ && "$choice" -ge 1 && "$choice" -le "$count" ]]; then
      idx=0
      while IFS=$'\t' read -r name sid pool grp st; do
        [[ -z "$name" ]] && continue
        ((idx++)) || true
        if [[ "$idx" -eq "$choice" ]]; then
          [[ -z "$grp" && "$name" == nvmeof.* ]] && grp="${name##*.}"
          SELECT_NVME_SVC_NAME="$name"
          SELECT_NVME_SVC_POOL="$pool"
          SELECT_NVME_SVC_GROUP="$grp"
          SELECT_NVME_SVC_GW_GROUP=$(_ceph_block_nvme_gw_group "$grp" "$name" "$sid" || true)
          SELECT_NVME_SVC_STATUS="$st"
          return 0
        fi
      done < <(_ceph_block_nvmeof_tsv "$service_resp")
    fi
    echo "⚠️ 0-${count} 중에서 선택하세요."
  done
}

# running 대기 → 목록 재조회 → Subsystem용 NVMe-oF 재선택
ceph_block_wait_and_select_nvme_service() {
  local expected_name="$1" max="${2:-72}" refreshed_resp=""

  NVME_SERVICE_RESP_REFRESHED=""

  if ! _ceph_block_wait_nvme_running "$expected_name" "$max"; then
    return 1
  fi

  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "📋 NVMe-oF 서비스 재조회 (GET /cluster/service/admin)"
  echo "──────────────────────────────────────────────────────────"

  refreshed_resp=$(_ceph_block_fetch_service_list 2>/dev/null) || refreshed_resp=""
  [[ -z "$refreshed_resp" ]] && return 1

  NVME_SERVICE_RESP_REFRESHED="$refreshed_resp"
  ceph_block_print_nvmeof_services_info "$refreshed_resp"

  echo "💡 방금 생성한 서비스: $expected_name"
  echo "   Subsystem 생성에 사용할 NVMe-oF 서비스를 선택해주세요."
  if _ceph_block_select_nvme_service_interactive "$refreshed_resp"; then
    echo ""
    echo "✅ NVMe-oF 서비스 선택: $SELECT_NVME_SVC_NAME"
    return 0
  fi
  echo "❌ NVMe-oF 서비스 선택이 취소되었습니다."
  return 1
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
  pool="${pool:-${CLUSTER_POOL_NAME:-}}"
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
