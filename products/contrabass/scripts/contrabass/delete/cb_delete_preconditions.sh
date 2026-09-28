#!/bin/bash
# Contrabass 사전조건 리소스 삭제 (ids.contrabass.env · INT-CON-057)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_CONFIG_DIR:-${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config}/ids/ids.contrabass.env"
CB_DELETE_TITLE_PRECONDITIONS="사전조건 리소스 삭제"

# cb_common·ui·cb_step_common·cb_step_report 로드
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$CB_COMMON_DIR/cb_common.sh"
fi
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$CB_COMMON_DIR/cb_step_common.sh"
# shellcheck source=/dev/null
source "$CB_COMMON_DIR/cb_step_report.inc.sh"
source "$CB_COMMON_DIR/cb_delete_verify.inc.sh"

CB_REPORT_DIR="${AU_RUNTIME_ROOT:-$(cd "$_ROOT/../.." && pwd)}/report/hooks/contrabass"
# shellcheck source=/dev/null
[[ -f "$CB_REPORT_DIR/cb_tc_report_hooks.sh" ]] && source "$CB_REPORT_DIR/cb_tc_report_hooks.sh"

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

_cb_prec_batch_verify_and_clear() {
  local del_url="$1" del_data="$2" get_url="$3"
  shift 3
  if _cb_delete_batch_and_verify_by_id "$del_url" "$del_data" "$get_url" \
      "${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}" ""; then
    (($# > 0)) && cb_ids_remove_from_latest_section "$IDS_FILE" \
      "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" "$@"
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 1. INT-CON-057 - Static Route 삭제
del_static_route_from_router() {
  if [[ -z "${ROUTER_ID:-}" || "$ROUTER_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "ROUTER_ID" "Static Route 삭제 생략"
    return 0
  fi
  if [[ -z "${STATIC_PORT_IP:-}" || "$STATIC_PORT_IP" == "null" ]]; then
    cb_step_skip_missing_id_here "STATIC_PORT_IP" "Static Route 삭제 생략" "선행 STATIC Port 생성·저장 필요"
    return 0
  fi

  local _rn="${ROUTER_NAME:-}" _rid="${ROUTER_ID}" _nh="${STATIC_PORT_IP}"
  local data='{
    "router": {
      "routes": [{
        "destination": "100.100.100.0/24",
        "nexthop": "'"${STATIC_PORT_IP}"'"
      }]
    }
  }'
  CB_DELETE_RESOURCE_LINE_FN() {
    cb_delete_result_pair "Destination" "100.100.100.0/24"
    cb_delete_result_pair "Nexthop" "${_nh}"
    [[ -n "${ROUTER_NAME:-}" && "${ROUTER_NAME}" != "null" ]] && cb_delete_result_pair "Name" "${ROUTER_NAME}"
    cb_delete_result_pair "ID" "${_rid}"
  }
  if cb_delete_wait_route_absent "$DOMAIN/network/routers/$ROUTER_ID" \
      "100.100.100.0/24" "$STATIC_PORT_IP" 1 1 0 "Static Route"; then
    cb_step_skip_resource_not_found_here "Destination: 100.100.100.0/24"
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  if _cb_delete_put_ok_no_pass "$DOMAIN/network/routers/${ROUTER_ID}/remove-extraroutes" "$data"; then
    [[ "${CB_TRY_STEP_IS_SKIP:-}" == "1" ]] && return 0
    _cb_delete_emit_delete_result_kv
    cb_delete_wait_route_absent "$DOMAIN/network/routers/$ROUTER_ID" \
      "100.100.100.0/24" "$STATIC_PORT_IP" \
      "${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}" "" 1 \
      "Static Route" || return 1
    _cb_delete_emit_verify_pass "Static Route 제거 확인됨"
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 2. INT-CON-057 - Volume Group 삭제
del_volume_group() {
  if [[ -z "${VOLUME_GROUP_ID:-}" || "$VOLUME_GROUP_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "VOLUME_GROUP_ID"
    return 0
  fi
  local _vn="${VOLUME_GROUP_NAME:-}" _vi="${VOLUME_GROUP_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Volume Group" "$_vn" "$_vi" "Name" "ID"; }
  _cb_prec_batch_verify_and_clear "$DOMAIN/block-storage/volume-groups" \
    "{\"volumeGroupIds\":[\"$VOLUME_GROUP_ID\"]}" "$DOMAIN/block-storage/volume-groups/$VOLUME_GROUP_ID" \
    VOLUME_GROUP_ID VOLUME_GROUP_NAME
}

# 3. INT-CON-057 - Volume Group Type 삭제
del_volume_group_type() {
  if [[ -z "${VOLUME_GROUP_TYPE_ID:-}" || "$VOLUME_GROUP_TYPE_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "VOLUME_GROUP_TYPE_ID"
    return 0
  fi
  local _vn="${VOLUME_GROUP_TYPE_NAME:-}" _vi="${VOLUME_GROUP_TYPE_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Volume Group Type" "$_vn" "$_vi" "Name" "ID"; }
  _cb_prec_batch_verify_and_clear "$DOMAIN/block-storage/volume-group-types" \
    "{\"volumeGroupTypeIds\":[\"$VOLUME_GROUP_TYPE_ID\"]}" \
    "$DOMAIN/block-storage/volume-group-types/$VOLUME_GROUP_TYPE_ID" \
    VOLUME_GROUP_TYPE_ID VOLUME_GROUP_TYPE_NAME
}

# 4. INT-CON-057 - Volume Type 삭제 (사전조건 생성, QA만·CUSTOMER 위저드 타입 제외)
del_qa_volume_type_or_skip() {
  local _id="${QA_VOLUME_TYPE_ID:-}"
  if [[ -z "$_id" || "$_id" == "null" ]]; then
    cb_step_skip_missing_id_here "QA_VOLUME_TYPE_ID" "삭제 생략" "CUSTOMER 위저드 선택 타입은 삭제 대상 아님"
    return 0
  fi
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_prec_deleted_resource_line "QA Volume Type" "${QA_VOLUME_TYPE_NAME:-}" "$_id" "Name" "ID"
  }
  _cb_prec_batch_verify_and_clear "$DOMAIN/block-storage/volumes/volume-type" \
    "{\"volumeTypeIds\":[\"$_id\"]}" "$DOMAIN/block-storage/volumes/volume-type/$_id" \
    QA_VOLUME_TYPE_ID QA_VOLUME_TYPE_NAME
}

# 5. INT-CON-057 - Keypair 삭제
del_keypair() {
  if [[ -z "${KEYPAIR_NAME:-}" || "$KEYPAIR_NAME" == "null" ]]; then
    cb_step_skip_missing_id_here "KEYPAIR_NAME"
    return 0
  fi
  local _kn="${KEYPAIR_NAME:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "" "$_kn" "" "Name" "ID"; }
  if _cb_prec_batch_verify_and_clear "$DOMAIN/compute/keypairs" \
      "{\"keypairNames\":[\"$KEYPAIR_NAME\"]}" "$DOMAIN/compute/keypairs/$KEYPAIR_NAME" KEYPAIR_NAME; then
    rm -f "./${KEYPAIR_NAME}.pem"
    return 0
  fi
  return 1
}

# 6. INT-CON-057 - Flavor 삭제
del_flavor() {
  if [[ -z "${FLAVOR_ID:-}" || "$FLAVOR_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "FLAVOR_ID"
    return 0
  fi
  local _fn="${FLAVOR_NAME:-}" _fi="${FLAVOR_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Flavor" "$_fn" "$_fi" "Name" "ID"; }
  _cb_prec_batch_verify_and_clear "$DOMAIN/compute/flavors" "{\"flavorIds\":[\"$FLAVOR_ID\"]}" \
    "$DOMAIN/compute/flavors/$FLAVOR_ID" FLAVOR_ID FLAVOR_NAME
}

# 7. INT-CON-057 - Migration Flavor 삭제
del_mig_flavor() {
  if [[ -z "${MIG_FLAVOR_ID:-}" || "$MIG_FLAVOR_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "MIG_FLAVOR_ID"
    return 0
  fi
  local _fn="${MIG_FLAVOR_NAME:-}" _fi="${MIG_FLAVOR_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Migration Flavor" "$_fn" "$_fi" "Name" "ID"; }
  _cb_prec_batch_verify_and_clear "$DOMAIN/compute/flavors" "{\"flavorIds\":[\"$MIG_FLAVOR_ID\"]}" \
    "$DOMAIN/compute/flavors/$MIG_FLAVOR_ID" MIG_FLAVOR_ID MIG_FLAVOR_NAME
}

# 8. INT-CON-057 - Non-Stop Flavor 삭제
del_nonstop_flavor() {
  if [[ -z "${NONSTOP_FLAVOR_ID:-}" || "$NONSTOP_FLAVOR_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "NONSTOP_FLAVOR_ID"
    return 0
  fi
  local _fn="${NONSTOP_FLAVOR_NAME:-}" _fi="${NONSTOP_FLAVOR_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Non-Stop Flavor" "$_fn" "$_fi" "Name" "ID"; }
  _cb_prec_batch_verify_and_clear "$DOMAIN/compute/flavors" "{\"flavorIds\":[\"$NONSTOP_FLAVOR_ID\"]}" \
    "$DOMAIN/compute/flavors/$NONSTOP_FLAVOR_ID" NONSTOP_FLAVOR_ID NONSTOP_FLAVOR_NAME
}

# 9. INT-CON-057 - STATIC Port 삭제
del_static_port() {
  if [[ -z "${PORT_ID:-}" || "$PORT_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "PORT_ID" "STATIC Port 삭제 생략"
    return 0
  fi
  local _pn="${PORT_NAME:-}" _pi="${PORT_ID:-}" _px="${STATIC_PORT_IP:-}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_prec_deleted_resource_line "" "$_pn" "$_pi" "Name" "ID"
    [[ -n "${_px:-}" && "${_px}" != "null" ]] && cb_delete_result_pair "IP" "$_px"
  }
  _cb_prec_batch_verify_and_clear "$DOMAIN/network/ports" "{\"portIds\":[\"$PORT_ID\"]}" \
    "$DOMAIN/network/ports/$PORT_ID" PORT_ID PORT_NAME STATIC_PORT_IP
}

# 10. INT-CON-057 - 추가 STATIC Port 삭제
del_additional_static_port() {
  if [[ -z "${ADDITIONAL_PORT_ID:-}" || "$ADDITIONAL_PORT_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "ADDITIONAL_PORT_ID" "추가 STATIC Port 삭제 생략"
    return 0
  fi
  local _pn="${ADDITIONAL_PORT_NAME:-}" _pi="${ADDITIONAL_PORT_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "추가 STATIC Port" "$_pn" "$_pi" "Name" "ID"; }
  _cb_prec_batch_verify_and_clear "$DOMAIN/network/ports" "{\"portIds\":[\"$ADDITIONAL_PORT_ID\"]}" \
    "$DOMAIN/network/ports/$ADDITIONAL_PORT_ID" ADDITIONAL_PORT_ID ADDITIONAL_PORT_NAME
}

# 11. INT-CON-057 - Router STATIC Interface 제거
del_router_static_interface() {
  if [[ -z "${ROUTER_ID:-}" || "$ROUTER_ID" == "null" ]]; then
    CB_PREC_STATIC_INTERFACE_CONFIRMED=1
    cb_step_skip_missing_id_here "ROUTER_ID" "Router STATIC Interface 제거 생략"
    return 0
  fi
  if [[ -z "${STATIC_SUBNET_ID:-}" || "$STATIC_SUBNET_ID" == "null" ]]; then
    CB_PREC_STATIC_INTERFACE_CONFIRMED=1
    cb_step_skip_missing_id_here "STATIC_SUBNET_ID" "Router STATIC Interface 제거 생략"
    return 0
  fi
  local _sn="${STATIC_SUBNET_NAME:-}" _si="${STATIC_SUBNET_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_prec_deleted_resource_line "Router interface (STATIC subnet)" "$_sn" "$_si" "Name" "ID"
  }
  local ports_url="$DOMAIN/network/ports?routerId=$ROUTER_ID&size=2000&page=0"
  if _cb_delete_put_ok_no_pass "$DOMAIN/network/routers/$ROUTER_ID/remove-router-interface" "{\"subnetId\":\"$STATIC_SUBNET_ID\"}"; then
    if [[ "${CB_TRY_STEP_IS_SKIP:-}" == "1" ]]; then
      unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
      CB_PREC_STATIC_INTERFACE_CONFIRMED=1
      return 0
    fi
    _cb_delete_emit_delete_result_kv
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    if ! cb_delete_wait_router_interface_absent \
        "$ports_url" "$ROUTER_ID" "$STATIC_SUBNET_ID" \
        "${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}" "" 1 \
        "Router STATIC Interface"; then
      return 1
    fi
    _cb_delete_emit_verify_pass "Router STATIC Interface 제거 확인됨"
    CB_PREC_STATIC_INTERFACE_CONFIRMED=1
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 12. INT-CON-057 - Router DHCP Interface 제거
del_router_dhcp_interface() {
  if [[ -z "${ROUTER_ID:-}" || "$ROUTER_ID" == "null" ]]; then
    CB_PREC_DHCP_INTERFACE_CONFIRMED=1
    cb_step_skip_missing_id_here "ROUTER_ID" "Router DHCP Interface 제거 생략"
    return 0
  fi
  if [[ -z "${DHCP_SUBNET_ID:-}" || "$DHCP_SUBNET_ID" == "null" ]]; then
    CB_PREC_DHCP_INTERFACE_CONFIRMED=1
    cb_step_skip_missing_id_here "DHCP_SUBNET_ID" "Router DHCP Interface 제거 생략"
    return 0
  fi
  local _sn="${DHCP_SUBNET_NAME:-}" _si="${DHCP_SUBNET_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_prec_deleted_resource_line "Router interface (DHCP subnet)" "$_sn" "$_si" "Name" "ID"
  }
  local ports_url="$DOMAIN/network/ports?routerId=$ROUTER_ID&size=2000&page=0"
  if _cb_delete_put_ok_no_pass "$DOMAIN/network/routers/$ROUTER_ID/remove-router-interface" "{\"subnetId\":\"$DHCP_SUBNET_ID\"}"; then
    if [[ "${CB_TRY_STEP_IS_SKIP:-}" == "1" ]]; then
      unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
      CB_PREC_DHCP_INTERFACE_CONFIRMED=1
      return 0
    fi
    _cb_delete_emit_delete_result_kv
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    if ! cb_delete_wait_router_interface_absent \
        "$ports_url" "$ROUTER_ID" "$DHCP_SUBNET_ID" \
        "${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}" "" 1 \
        "Router DHCP Interface"; then
      return 1
    fi
    _cb_delete_emit_verify_pass "Router DHCP Interface 제거 확인됨"
    CB_PREC_DHCP_INTERFACE_CONFIRMED=1
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 13. INT-CON-057 - Router 삭제
del_router() {
  if [[ -z "${ROUTER_ID:-}" || "$ROUTER_ID" == "null" ]]; then
    CB_PREC_ROUTER_CONFIRMED=1
    cb_step_skip_missing_id_here "ROUTER_ID" "Router 삭제 생략"
    return 0
  fi
  if [[ "${CB_PREC_STATIC_INTERFACE_CONFIRMED:-0}" != "1" || \
        "${CB_PREC_DHCP_INTERFACE_CONFIRMED:-0}" != "1" ]]; then
    cb_step_skip_here "Cause" "선행 삭제 미확인" "Action" "종속 리소스 삭제 생략" \
      "Note" "Router Interface 제거 미확인"
    return 0
  fi
  local _rn="${ROUTER_NAME:-}" _ri="${ROUTER_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Router" "$_rn" "$_ri" "Name" "ID"; }
  if _cb_prec_batch_verify_and_clear "$DOMAIN/network/routers" "{\"routerIds\":[\"$ROUTER_ID\"]}" \
      "$DOMAIN/network/routers/$ROUTER_ID" ROUTER_ID ROUTER_NAME; then
    CB_PREC_ROUTER_CONFIRMED=1
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 14. INT-CON-057 - DHCP Subnet 삭제
del_dhcp_subnet() {
  if [[ -z "${DHCP_SUBNET_ID:-}" || "$DHCP_SUBNET_ID" == "null" ]]; then
    CB_PREC_DHCP_SUBNET_CONFIRMED=1
    cb_step_skip_missing_id_here "DHCP_SUBNET_ID"
    return 0
  fi
  if [[ "${CB_PREC_ROUTER_CONFIRMED:-0}" != "1" ]]; then
    cb_step_skip_here "Cause" "선행 삭제 미확인" "Action" "종속 리소스 삭제 생략" "Note" "Router 삭제 미확인"
    return 0
  fi
  local _sn="${DHCP_SUBNET_NAME:-}" _si="${DHCP_SUBNET_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "DHCP Subnet" "$_sn" "$_si" "Name" "ID"; }
  if _cb_prec_batch_verify_and_clear "$DOMAIN/network/subnets" "{\"subnetIds\":[\"$DHCP_SUBNET_ID\"]}" \
      "$DOMAIN/network/subnets/$DHCP_SUBNET_ID" DHCP_SUBNET_ID DHCP_SUBNET_NAME; then
    CB_PREC_DHCP_SUBNET_CONFIRMED=1
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 15. INT-CON-057 - STATIC Subnet 삭제
del_static_subnet() {
  if [[ -z "${STATIC_SUBNET_ID:-}" || "$STATIC_SUBNET_ID" == "null" ]]; then
    CB_PREC_STATIC_SUBNET_CONFIRMED=1
    cb_step_skip_missing_id_here "STATIC_SUBNET_ID"
    return 0
  fi
  if [[ "${CB_PREC_ROUTER_CONFIRMED:-0}" != "1" ]]; then
    cb_step_skip_here "Cause" "선행 삭제 미확인" "Action" "종속 리소스 삭제 생략" "Note" "Router 삭제 미확인"
    return 0
  fi
  local _sn="${STATIC_SUBNET_NAME:-}" _si="${STATIC_SUBNET_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "STATIC Subnet" "$_sn" "$_si" "Name" "ID"; }
  if _cb_prec_batch_verify_and_clear "$DOMAIN/network/subnets" "{\"subnetIds\":[\"$STATIC_SUBNET_ID\"]}" \
      "$DOMAIN/network/subnets/$STATIC_SUBNET_ID" STATIC_SUBNET_ID STATIC_SUBNET_NAME; then
    CB_PREC_STATIC_SUBNET_CONFIRMED=1
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 16. INT-CON-057 - DHCP Network 삭제
del_dhcp_network() {
  if [[ -z "${DHCP_NETWORK_ID:-}" || "$DHCP_NETWORK_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "DHCP_NETWORK_ID"
    return 0
  fi
  if [[ "${CB_PREC_DHCP_SUBNET_CONFIRMED:-0}" != "1" ]]; then
    cb_step_skip_here "Cause" "선행 삭제 미확인" "Action" "종속 리소스 삭제 생략" "Note" "DHCP Subnet 삭제 미확인"
    return 0
  fi
  local _nn="${DHCP_NETWORK_NAME:-}" _ni="${DHCP_NETWORK_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "DHCP Network" "$_nn" "$_ni" "Name" "ID"; }
  _cb_prec_batch_verify_and_clear "$DOMAIN/network/networks" "{\"networkIds\":[\"$DHCP_NETWORK_ID\"]}" \
    "$DOMAIN/network/networks/$DHCP_NETWORK_ID" DHCP_NETWORK_ID DHCP_NETWORK_NAME
}

# 17. INT-CON-057 - STATIC Network 삭제
del_static_network() {
  if [[ -z "${STATIC_NETWORK_ID:-}" || "$STATIC_NETWORK_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "STATIC_NETWORK_ID"
    return 0
  fi
  if [[ "${CB_PREC_STATIC_SUBNET_CONFIRMED:-0}" != "1" ]]; then
    cb_step_skip_here "Cause" "선행 삭제 미확인" "Action" "종속 리소스 삭제 생략" "Note" "STATIC Subnet 삭제 미확인"
    return 0
  fi
  local _nn="${STATIC_NETWORK_NAME:-}" _ni="${STATIC_NETWORK_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "STATIC Network" "$_nn" "$_ni" "Name" "ID"; }
  _cb_prec_batch_verify_and_clear "$DOMAIN/network/networks" "{\"networkIds\":[\"$STATIC_NETWORK_ID\"]}" \
    "$DOMAIN/network/networks/$STATIC_NETWORK_ID" STATIC_NETWORK_ID STATIC_NETWORK_NAME
}

# 18. INT-CON-057 - Security Group 삭제
del_security_group() {
  if [[ -z "${SG_ID:-}" || "$SG_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "SG_ID" "Security Group 삭제 생략"
    return 0
  fi
  local _gn="${SG_NAME:-}" _gi="${SG_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Security Group" "$_gn" "$_gi" "Name" "ID"; }
  _cb_prec_batch_verify_and_clear "$DOMAIN/network/security-groups?ownerProjectId=$PROJECT_ID" \
    "{\"securityGroupIds\":[\"$SG_ID\"]}" "$DOMAIN/network/security-groups/$SG_ID" SG_ID SG_NAME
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

  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_try_step.inc.sh"

  if ! cb_delete_guard_ids_section "$CB_DELETE_TITLE_PRECONDITIONS" \
      "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" "사전조건 생성을 먼저 실행하세요." "$IDS_FILE"; then
    cb_step_log_finish_on_abort
    return 0
  fi

  echo "▶ ${CB_BATCH_DELETE_RESOURCES:+[배치] }사전조건 리소스 삭제 실행 중 — cb_delete_preconditions.sh"
  ui_divider thick
  echo ""
  cb_ids_print_delete_target_block "사전조건 블록" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" "$IDS_FILE"

  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin preconditions-delete || return $?
  fi

  local CB_PREC_STATIC_INTERFACE_CONFIRMED=0
  local CB_PREC_DHCP_INTERFACE_CONFIRMED=0
  local CB_PREC_ROUTER_CONFIRMED=0
  local CB_PREC_DHCP_SUBNET_CONFIRMED=0
  local CB_PREC_STATIC_SUBNET_CONFIRMED=0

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

  if [[ $fail -eq 0 ]]; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" \
      CUSTOMER_VOL_TYPE_ID CUSTOMER_VOL_TYPE_NAME
  fi
  cb_ids_cleanup_latest_section_if_empty "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}"

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_PRECONDITIONS" "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"

  if [[ $fail -eq 0 ]]; then
    return 0
  fi
  return 1
}

# 스크립트 직접 실행 시 메인 진입.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_preconditions_resources
fi
