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

_ceph_block_resolve_gw_group() {
  local service_resp="$1" svc_name="$2" fallback="${3:-}"
  local items item grp sid detail di resolved=""
  items=$(_ceph_block_service_items "$service_resp")
  item=$(echo "$items" | "$JQ_CMD" -c --arg sn "$svc_name" \
    '[.[]? | select((.serviceName // .name // .id // "") == $sn)][0] // empty' 2>/dev/null)
  grp=$(echo "$item" | "$JQ_CMD" -r '.serviceSpec.group // .group // empty' 2>/dev/null)
  sid=$(echo "$item" | "$JQ_CMD" -r '.serviceSpec.serviceId // .serviceId // empty' 2>/dev/null)
  if [[ -z "$grp" || "$grp" == "null" ]]; then
    detail=$(_ceph_block_curl_get "/cluster/service/${svc_name}")
    if [[ -n "$detail" ]]; then
      di=$(echo "$detail" | "$JQ_CMD" -c '.data // .' 2>/dev/null)
      grp=$(echo "$di" | "$JQ_CMD" -r '.serviceSpec.group // .group // empty' 2>/dev/null)
      [[ -z "$sid" || "$sid" == "null" ]] && \
        sid=$(echo "$di" | "$JQ_CMD" -r '.serviceSpec.serviceId // .serviceId // empty' 2>/dev/null)
    fi
  fi
  resolved=$(_ceph_block_nvme_gw_group "$grp" "$svc_name" "$sid" || true)
  [[ -z "$resolved" && -n "$fallback" ]] && resolved="$fallback"
  [[ -n "$resolved" ]] && echo "$resolved"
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
