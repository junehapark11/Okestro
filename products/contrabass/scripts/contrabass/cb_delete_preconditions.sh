#!/bin/bash
# Contrabass 사전조건 리소스 삭제 (ids.contrabass.env · INT-CON-057)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.contrabass.env"
CB_DELETE_TITLE_PRECONDITIONS="사전조건 리소스 삭제"

# cb_common·ui·cb_create_common·cb_step_report 로드
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$SCRIPT_DIR/cb_create_common.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_step_report.inc.sh"
export CB_STEP_FAIL_HTTP_CAUSE='삭제 API 호출 실패'

# 삭제 PASS 블록용; $1 무시·$2·$3 값·$4·$5 라벨(기본 Name·ID).
_cb_prec_deleted_resource_line() {
  local _v1="${2:-}" _v2="${3:-}"
  local _l1="${4:-Name}"
  local _l2="${5:-ID}"
  if [[ -n "$_v1" && "$_v1" != "null" ]]; then
    cb_delete_result_pair "$_l1" "$_v1"
  fi
  if [[ -n "$_v2" && "$_v2" != "null" && "$_v2" != "${_v1:-}" ]]; then
    cb_delete_result_pair "$_l2" "$_v2"
  fi
}

# ids 파일에서 «사전조건 … 리소스» 블록의 최신 타임스탬프만 출력.
_cb_prec_delete_print_block_timestamps() {
  local f="${IDS_FILE:-}"
  if [[ -z "$f" || ! -f "$f" ]]; then
    echo "🎯 삭제 대상(사전조건 블록): 없음"
    echo ""
    return 0
  fi
  local _out
  _out=$(awk '
    /^#/ && /사전조건/ && /리소스/ {
      if (match($0, /[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}/))
        last_ts = substr($0, RSTART, RLENGTH)
    }
    END {
      if (length(last_ts) > 0) print last_ts
    }
  ' "$f")
  if [[ -n "$_out" ]]; then
    echo "🎯 삭제 대상(사전조건 블록)"
    printf '   %-12s : %s\n' "실행 시간" "$_out"
  else
    echo "🎯 삭제 대상(사전조건 블록): 없음"
  fi
  echo ""
}

# 1. INT-CON-057 - Static Route 삭제
del_static_route_from_router() {
  if [[ -z "${ROUTER_ID:-}" || "$ROUTER_ID" == "null" ]]; then
    cb_step_pass_here "ROUTER_ID 없음 — Static Route 삭제 생략"
    return 0
  fi
  if [[ -z "${STATIC_PORT_IP:-}" || "$STATIC_PORT_IP" == "null" ]]; then
    cb_step_pass_here "STATIC_PORT_IP 없음 — Static Route 삭제 생략"
    return 0
  fi

  local _rn="${ROUTER_NAME:-}" _rid="${ROUTER_ID}" _nh="${STATIC_PORT_IP}"
  local data='{
    "router": {
      "routes": [{
        "destination": "100.100.100.100/24",
        "nexthop": "'"${STATIC_PORT_IP}"'"
      }]
    }
  }'
  CB_DELETE_RESOURCE_LINE_FN() {
    cb_delete_result_pair "Destination" "100.100.100.100/24"
    cb_delete_result_pair "Nexthop" "${_nh}"
    [[ -n "${ROUTER_NAME:-}" && "${ROUTER_NAME}" != "null" ]] && cb_delete_result_pair "Name" "${ROUTER_NAME}"
    cb_delete_result_pair "ID" "${_rid}"
  }
  if _cb_delete_put_ok "$DOMAIN/network/routers/${ROUTER_ID}/remove-extraroutes" "$data"; then
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 2. INT-CON-057 - Volume Group 삭제
del_volume_group() {
  if [[ -z "${VOLUME_GROUP_ID:-}" || "$VOLUME_GROUP_ID" == "null" ]]; then
    cb_step_pass_here "VOLUME_GROUP_ID 없음 — 삭제 생략"
    return 0
  fi
  local _vn="${VOLUME_GROUP_NAME:-}" _vi="${VOLUME_GROUP_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Volume Group" "$_vn" "$_vi" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/block-storage/volume-groups" "{\"volumeGroupIds\":[\"$VOLUME_GROUP_ID\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" VOLUME_GROUP_ID VOLUME_GROUP_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 3. INT-CON-057 - Volume Group Type 삭제
del_volume_group_type() {
  if [[ -z "${VOLUME_GROUP_TYPE_ID:-}" || "$VOLUME_GROUP_TYPE_ID" == "null" ]]; then
    cb_step_pass_here "VOLUME_GROUP_TYPE_ID 없음 — 삭제 생략"
    return 0
  fi
  local _vn="${VOLUME_GROUP_TYPE_NAME:-}" _vi="${VOLUME_GROUP_TYPE_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Volume Group Type" "$_vn" "$_vi" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/block-storage/volume-group-types" "{\"volumeGroupTypeIds\":[\"$VOLUME_GROUP_TYPE_ID\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" VOLUME_GROUP_TYPE_ID VOLUME_GROUP_TYPE_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 4. INT-CON-057 - Volume Type 삭제 (사전조건 생성, QA만·CUSTOMER 위저드 타입 제외)
del_qa_volume_type_or_skip() {
  local _id="${QA_VOLUME_TYPE_ID:-}"
  if [[ -z "$_id" || "$_id" == "null" ]]; then
    cb_step_pass_here "QA_VOLUME_TYPE_ID 없음 — 삭제 생략 (CUSTOMER 위저드 선택 타입은 삭제하지 않음)"
    return 0
  fi
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_prec_deleted_resource_line "QA Volume Type" "${QA_VOLUME_TYPE_NAME:-}" "$_id" "Name" "ID"
  }
  if _cb_delete_batch_delete "$DOMAIN/block-storage/volumes/volume-type" "{\"volumeTypeIds\":[\"$_id\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" QA_VOLUME_TYPE_ID QA_VOLUME_TYPE_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 5. INT-CON-057 - Keypair 삭제
del_keypair() {
  if [[ -z "${KEYPAIR_NAME:-}" || "$KEYPAIR_NAME" == "null" ]]; then
    cb_step_pass_here "KEYPAIR_NAME 없음 — 삭제 생략"
    return 0
  fi
  local _kn="${KEYPAIR_NAME:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "" "$_kn" "" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/compute/keypairs" "{\"keypairNames\":[\"$KEYPAIR_NAME\"]}"; then
    rm -f "./${KEYPAIR_NAME}.pem"
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" KEYPAIR_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 6. INT-CON-057 - Flavor 삭제
del_flavor() {
  if [[ -z "${FLAVOR_ID:-}" || "$FLAVOR_ID" == "null" ]]; then
    cb_step_pass_here "FLAVOR_ID 없음 — 삭제 생략"
    return 0
  fi
  local _fn="${FLAVOR_NAME:-}" _fi="${FLAVOR_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Flavor" "$_fn" "$_fi" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/compute/flavors" "{\"flavorIds\":[\"$FLAVOR_ID\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" FLAVOR_ID FLAVOR_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 7. INT-CON-057 - Migration Flavor 삭제
del_mig_flavor() {
  if [[ -z "${MIG_FLAVOR_ID:-}" || "$MIG_FLAVOR_ID" == "null" ]]; then
    cb_step_pass_here "MIG_FLAVOR_ID 없음 — 삭제 생략"
    return 0
  fi
  local _fn="${MIG_FLAVOR_NAME:-}" _fi="${MIG_FLAVOR_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Migration Flavor" "$_fn" "$_fi" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/compute/flavors" "{\"flavorIds\":[\"$MIG_FLAVOR_ID\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" MIG_FLAVOR_ID MIG_FLAVOR_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 8. INT-CON-057 - Non-Stop Flavor 삭제
del_nonstop_flavor() {
  if [[ -z "${NONSTOP_FLAVOR_ID:-}" || "$NONSTOP_FLAVOR_ID" == "null" ]]; then
    cb_step_pass_here "NONSTOP_FLAVOR_ID 없음 — 삭제 생략"
    return 0
  fi
  local _fn="${NONSTOP_FLAVOR_NAME:-}" _fi="${NONSTOP_FLAVOR_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Non-Stop Flavor" "$_fn" "$_fi" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/compute/flavors" "{\"flavorIds\":[\"$NONSTOP_FLAVOR_ID\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" NONSTOP_FLAVOR_ID NONSTOP_FLAVOR_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 9. INT-CON-057 - STATIC Port 삭제
del_static_port() {
  if [[ -z "${PORT_ID:-}" || "$PORT_ID" == "null" ]]; then
    cb_step_pass_here "PORT_ID 없음 — STATIC Port 삭제 생략"
    return 0
  fi
  local _pn="${PORT_NAME:-}" _pi="${PORT_ID:-}" _px="${STATIC_PORT_IP:-}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_prec_deleted_resource_line "" "$_pn" "$_pi" "Name" "ID"
    [[ -n "${_px:-}" && "${_px}" != "null" ]] && cb_delete_result_pair "IP" "$_px"
  }
  if _cb_delete_batch_delete "$DOMAIN/network/ports" "{\"portIds\":[\"$PORT_ID\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" PORT_ID PORT_NAME STATIC_PORT_IP
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 10. INT-CON-057 - 추가 STATIC Port 삭제
del_additional_static_port() {
  if [[ -z "${ADDITIONAL_PORT_ID:-}" || "$ADDITIONAL_PORT_ID" == "null" ]]; then
    cb_step_pass_here "ADDITIONAL_PORT_ID 없음 — 추가 STATIC Port 삭제 생략"
    return 0
  fi
  local _pn="${ADDITIONAL_PORT_NAME:-}" _pi="${ADDITIONAL_PORT_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "추가 STATIC Port" "$_pn" "$_pi" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/ports" "{\"portIds\":[\"$ADDITIONAL_PORT_ID\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" ADDITIONAL_PORT_ID ADDITIONAL_PORT_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 11. INT-CON-057 - Router STATIC Interface 제거
del_router_static_interface() {
  if [[ -z "${ROUTER_ID:-}" || "$ROUTER_ID" == "null" ]]; then
    cb_step_pass_here "ROUTER_ID 없음 — Router STATIC Interface 제거 생략"
    return 0
  fi
  if [[ -z "${STATIC_SUBNET_ID:-}" || "$STATIC_SUBNET_ID" == "null" ]]; then
    cb_step_pass_here "STATIC_SUBNET_ID 없음 — Router STATIC Interface 제거 생략"
    return 0
  fi
  local _sn="${STATIC_SUBNET_NAME:-}" _si="${STATIC_SUBNET_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_prec_deleted_resource_line "Router interface (STATIC subnet)" "$_sn" "$_si" "Name" "ID"
  }
  if _cb_delete_put_ok "$DOMAIN/network/routers/$ROUTER_ID/remove-router-interface" "{\"subnetId\":\"$STATIC_SUBNET_ID\"}"; then
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 12. INT-CON-057 - Router DHCP Interface 제거
del_router_dhcp_interface() {
  if [[ -z "${ROUTER_ID:-}" || "$ROUTER_ID" == "null" ]]; then
    cb_step_pass_here "ROUTER_ID 없음 — Router DHCP Interface 제거 생략"
    return 0
  fi
  if [[ -z "${DHCP_SUBNET_ID:-}" || "$DHCP_SUBNET_ID" == "null" ]]; then
    cb_step_pass_here "DHCP_SUBNET_ID 없음 — Router DHCP Interface 제거 생략"
    return 0
  fi
  local _sn="${DHCP_SUBNET_NAME:-}" _si="${DHCP_SUBNET_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_prec_deleted_resource_line "Router interface (DHCP subnet)" "$_sn" "$_si" "Name" "ID"
  }
  if _cb_delete_put_ok "$DOMAIN/network/routers/$ROUTER_ID/remove-router-interface" "{\"subnetId\":\"$DHCP_SUBNET_ID\"}"; then
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 13. INT-CON-057 - Router 삭제
del_router() {
  if [[ -z "${ROUTER_ID:-}" || "$ROUTER_ID" == "null" ]]; then
    cb_step_pass_here "ROUTER_ID 없음 — Router 삭제 생략"
    return 0
  fi
  local _rn="${ROUTER_NAME:-}" _ri="${ROUTER_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Router" "$_rn" "$_ri" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/routers" "{\"routerIds\":[\"$ROUTER_ID\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" ROUTER_ID ROUTER_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 14. INT-CON-057 - DHCP Subnet 삭제
del_dhcp_subnet() {
  if [[ -z "${DHCP_SUBNET_ID:-}" || "$DHCP_SUBNET_ID" == "null" ]]; then
    cb_step_pass_here "DHCP_SUBNET_ID 없음 — 삭제 생략"
    return 0
  fi
  local _sn="${DHCP_SUBNET_NAME:-}" _si="${DHCP_SUBNET_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "DHCP Subnet" "$_sn" "$_si" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/subnets" "{\"subnetIds\":[\"$DHCP_SUBNET_ID\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" DHCP_SUBNET_ID DHCP_SUBNET_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 15. INT-CON-057 - STATIC Subnet 삭제
del_static_subnet() {
  if [[ -z "${STATIC_SUBNET_ID:-}" || "$STATIC_SUBNET_ID" == "null" ]]; then
    cb_step_pass_here "STATIC_SUBNET_ID 없음 — 삭제 생략"
    return 0
  fi
  local _sn="${STATIC_SUBNET_NAME:-}" _si="${STATIC_SUBNET_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "STATIC Subnet" "$_sn" "$_si" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/subnets" "{\"subnetIds\":[\"$STATIC_SUBNET_ID\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" STATIC_SUBNET_ID STATIC_SUBNET_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 16. INT-CON-057 - DHCP Network 삭제
del_dhcp_network() {
  if [[ -z "${DHCP_NETWORK_ID:-}" || "$DHCP_NETWORK_ID" == "null" ]]; then
    cb_step_pass_here "DHCP_NETWORK_ID 없음 — 삭제 생략"
    return 0
  fi
  local _nn="${DHCP_NETWORK_NAME:-}" _ni="${DHCP_NETWORK_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "DHCP Network" "$_nn" "$_ni" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/networks" "{\"networkIds\":[\"$DHCP_NETWORK_ID\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" DHCP_NETWORK_ID DHCP_NETWORK_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 17. INT-CON-057 - STATIC Network 삭제
del_static_network() {
  if [[ -z "${STATIC_NETWORK_ID:-}" || "$STATIC_NETWORK_ID" == "null" ]]; then
    cb_step_pass_here "STATIC_NETWORK_ID 없음 — 삭제 생략"
    return 0
  fi
  local _nn="${STATIC_NETWORK_NAME:-}" _ni="${STATIC_NETWORK_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "STATIC Network" "$_nn" "$_ni" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/networks" "{\"networkIds\":[\"$STATIC_NETWORK_ID\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" STATIC_NETWORK_ID STATIC_NETWORK_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 18. INT-CON-057 - Security Group 삭제
del_security_group() {
  if [[ -z "${SG_ID:-}" || "$SG_ID" == "null" ]]; then
    cb_step_pass_here "SG_ID 없음 — Security Group 삭제 생략"
    return 0
  fi
  local _gn="${SG_NAME:-}" _gi="${SG_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Security Group" "$_gn" "$_gi" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/security-groups?ownerProjectId=$PROJECT_ID" "{\"securityGroupIds\":[\"$SG_ID\"]}"; then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" SG_ID SG_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 파일 역순 출력(tac 없으면 awk).
_cb_prec_tac_file() {
  if command -v tac >/dev/null 2>&1; then
    tac "$1"
  else
    awk '{a[NR]=$0} END{for(i=NR;i>=1;i--) print a[i]}' "$1"
  fi
}

# stdin 역순 출력.
_cb_prec_tac_stdin() {
  if command -v tac >/dev/null 2>&1; then
    tac
  else
    awk '{a[NR]=$0} END{for(i=NR;i>=1;i--) print a[i]}'
  fi
}

# ids에서 지정 변수의 «맨 아래 export 한 줄»만 제거 후 셸 변수 unset.
_cb_prec_remove_last_exports_for_vars() {
  local ids_file="${1:-}"
  shift
  [[ -n "$ids_file" && -f "$ids_file" ]] || return 0
  [[ $# -gt 0 ]] || return 0
  local _tmp
  local -a _vnames=("$@")
  _tmp="$(mktemp "${ids_file}.cb_prec_rmlast.XXXXXX" 2>/dev/null)" || _tmp="${ids_file}.cb_prec_rmlast.$$"
  _cb_prec_tac_file "$ids_file" | awk -v vargs="$*" '
    BEGIN {
      n = split(vargs, va, /[[:space:]]+/)
      for (i = 1; i <= n; i++) {
        if (length(va[i]) > 0) need[va[i]] = 1
      }
    }
    {
      matched = 0
      for (i = 1; i <= n; i++) {
        v = va[i]
        if (length(v) < 1) continue
        if (need[v] != 1) continue
        if (index($0, "export " v "=") == 1) {
          need[v] = 0
          matched = 1
          break
        }
      }
      if (!matched) print
    }
  ' | _cb_prec_tac_stdin > "$_tmp"
  mv -f "$_tmp" "$ids_file"
  for _v in "${_vnames[@]}"; do
    unset -v "$_v" 2>/dev/null || true
  done
}

# 사전조건 리소스 블록에 export가 없으면 구분선·제목·앞 빈 줄 제거.
_cb_prec_delete_cleanup_precondition_block_headers() {
  local f="${1:-}"
  [[ -n "$f" && -f "$f" ]] || return 0
  local _tmp
  _tmp="$(mktemp "${f}.cb_prec_hdr.XXXXXX" 2>/dev/null)" || _tmp="${f}.cb_prec_hdr.$$"
  awk '
    function is_sep(l,    r) {
      r = l
      return (r ~ /^#[[:space:]]+-{20,}[[:space:]]*$/)
    }
    function is_prec_title(l,    r) {
      r = l
      return (index(r, "#") == 1 && index(r, "사전조건 리소스 (단계 성공 시 기록)") > 0)
    }
    { buf[++n] = $0 }
    END {
      if (n < 1) exit 0
      for (i = 1; i <= n; i++) del[i] = 0
      for (t = 1; t <= n; t++) {
        if (!is_prec_title(buf[t])) continue
        if (t < 2 || !is_sep(buf[t - 1])) continue
        nextsep = 0
        for (j = t + 1; j <= n; j++) {
          if (is_sep(buf[j])) {
            nextsep = j
            break
          }
        }
        end = (nextsep > 0 ? nextsep - 1 : n)
        has = 0
        for (j = t + 1; j <= end; j++) {
          if (index(buf[j], "export ") == 1) {
            has = 1
            break
          }
        }
        if (has) continue
        del[t] = 1
        del[t - 1] = 1
        if (t >= 3 && buf[t - 2] == "") del[t - 2] = 1
      }
      outc = 0
      for (i = 1; i <= n; i++) {
        if (!del[i]) out[++outc] = buf[i]
      }
      a = 1
      while (a <= outc && out[a] == "") a++
      b = outc
      while (b >= a && out[b] == "") b--
      if (a > b) exit 0
      for (i = a; i <= b; i++) print out[i]
    }
  ' "$f" > "$_tmp"
  mv -f "$_tmp" "$f"
}

# 로그·try_step 삭제·ids 정리·요약·Enter(배치 시 조건부).
delete_preconditions_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_preconditions_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  exec 3>&1 4>&2
  cb_step_log_redirect_tee "$LOG_FILE"

  local total=0 success=0 fail=0
  local -a failed_steps=()

  # shellcheck source=/dev/null
  source "$SCRIPT_DIR/cb_try_step.inc.sh"

  if [[ ! -f "$IDS_FILE" ]]; then
    cb_step_fail_reason "INT-CON-057" "사전조건 리소스 삭제" "ids.contrabass.env 파일이 존재하지 않습니다."
    exec 1>&3 2>&4 3>&- 4>&-
    return 1
  fi

  # shellcheck source=/dev/null
  source "$IDS_FILE"

  echo "▶ ${CB_BATCH_DELETE_RESOURCES:+[배치] }사전조건 리소스 삭제 실행 중 — cb_delete_preconditions.sh"
  ui_divider thick
  echo ""
  _cb_prec_delete_print_block_timestamps

  try_step "INT-CON-057" "Static Route 삭제" del_static_route_from_router
  try_step "INT-CON-057" "Volume Group 삭제" del_volume_group
  try_step "INT-CON-057" "Volume Group Type 삭제" del_volume_group_type
  try_step "INT-CON-057" "Volume Type 삭제 (사전조건 생성)" del_qa_volume_type_or_skip
  try_step "INT-CON-057" "Keypair 삭제" del_keypair
  try_step "INT-CON-057" "Flavor 삭제" del_flavor
  try_step "INT-CON-057" "Migration Flavor 삭제" del_mig_flavor
  try_step "INT-CON-057" "Non-Stop Flavor 삭제" del_nonstop_flavor
  try_step "INT-CON-057" "STATIC Port 삭제" del_static_port
  try_step "INT-CON-057" "추가 STATIC Port 삭제" del_additional_static_port
  try_step "INT-CON-057" "Router STATIC Interface 제거" del_router_static_interface
  try_step "INT-CON-057" "Router DHCP Interface 제거" del_router_dhcp_interface
  try_step "INT-CON-057" "Router 삭제" del_router
  try_step "INT-CON-057" "DHCP Subnet 삭제" del_dhcp_subnet
  try_step "INT-CON-057" "STATIC Subnet 삭제" del_static_subnet
  try_step "INT-CON-057" "DHCP Network 삭제" del_dhcp_network
  try_step "INT-CON-057" "STATIC Network 삭제" del_static_network
  try_step "INT-CON-057" "Security Group 삭제" del_security_group

  exec 1>&3 2>&4 3>&- 4>&-

  if [[ $fail -eq 0 ]]; then
    # 성공 시에만 CUSTOMER 볼륨 타입 export 제거·빈 사전조건 블록 헤더 정리
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" CUSTOMER_VOLUME_TYPE_ID CUSTOMER_VOLUME_TYPE_NAME
    _cb_prec_delete_cleanup_precondition_block_headers "$IDS_FILE"
  fi

  cb_step_emit_summary_tee_log "$LOG_FILE" "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_PRECONDITIONS" "$total" "$success" "$fail" "${failed_steps[@]}"

  # 비배치 또는 배치 마지막 단계만 Enter(로그 확인·메뉴 clear 전 대기).
  if [[ "${CB_BATCH_DELETE_RESOURCES:-}" != "1" ]] || [[ "${CB_BATCH_FINAL_STEP:-}" == "1" ]]; then
    read -rp "계속하려면 Enter를 누르세요 > " _
  fi

  if [[ $fail -eq 0 ]]; then
    return 0
  fi
  return 1
}

# 스크립트 직접 실행 시 메인 진입.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_preconditions_resources
fi