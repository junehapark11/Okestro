#!/bin/bash
# Contrabass 사전조건 리소스 삭제 (ids.contrabass.env · INT-CON-057)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config/ids/ids.contrabass.env"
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

CB_REPORT_DIR="$(cd "$_ROOT/../.." && pwd)/report/product-script/contrabass"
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
    cb_step_skip_missing_id_here "VOLUME_GROUP_ID"
    return 0
  fi
  local _vn="${VOLUME_GROUP_NAME:-}" _vi="${VOLUME_GROUP_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Volume Group" "$_vn" "$_vi" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/block-storage/volume-groups" "{\"volumeGroupIds\":[\"$VOLUME_GROUP_ID\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" VOLUME_GROUP_ID VOLUME_GROUP_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 3. INT-CON-057 - Volume Group Type 삭제
del_volume_group_type() {
  if [[ -z "${VOLUME_GROUP_TYPE_ID:-}" || "$VOLUME_GROUP_TYPE_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "VOLUME_GROUP_TYPE_ID"
    return 0
  fi
  local _vn="${VOLUME_GROUP_TYPE_NAME:-}" _vi="${VOLUME_GROUP_TYPE_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Volume Group Type" "$_vn" "$_vi" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/block-storage/volume-group-types" "{\"volumeGroupTypeIds\":[\"$VOLUME_GROUP_TYPE_ID\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" VOLUME_GROUP_TYPE_ID VOLUME_GROUP_TYPE_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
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
  if _cb_delete_batch_delete "$DOMAIN/block-storage/volumes/volume-type" "{\"volumeTypeIds\":[\"$_id\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" QA_VOLUME_TYPE_ID QA_VOLUME_TYPE_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 5. INT-CON-057 - Keypair 삭제
del_keypair() {
  if [[ -z "${KEYPAIR_NAME:-}" || "$KEYPAIR_NAME" == "null" ]]; then
    cb_step_skip_missing_id_here "KEYPAIR_NAME"
    return 0
  fi
  local _kn="${KEYPAIR_NAME:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "" "$_kn" "" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/compute/keypairs" "{\"keypairNames\":[\"$KEYPAIR_NAME\"]}"; then
    rm -f "./${KEYPAIR_NAME}.pem"
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" KEYPAIR_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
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
  if _cb_delete_batch_delete "$DOMAIN/compute/flavors" "{\"flavorIds\":[\"$FLAVOR_ID\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" FLAVOR_ID FLAVOR_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 7. INT-CON-057 - Migration Flavor 삭제
del_mig_flavor() {
  if [[ -z "${MIG_FLAVOR_ID:-}" || "$MIG_FLAVOR_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "MIG_FLAVOR_ID"
    return 0
  fi
  local _fn="${MIG_FLAVOR_NAME:-}" _fi="${MIG_FLAVOR_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Migration Flavor" "$_fn" "$_fi" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/compute/flavors" "{\"flavorIds\":[\"$MIG_FLAVOR_ID\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" MIG_FLAVOR_ID MIG_FLAVOR_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 8. INT-CON-057 - Non-Stop Flavor 삭제
del_nonstop_flavor() {
  if [[ -z "${NONSTOP_FLAVOR_ID:-}" || "$NONSTOP_FLAVOR_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "NONSTOP_FLAVOR_ID"
    return 0
  fi
  local _fn="${NONSTOP_FLAVOR_NAME:-}" _fi="${NONSTOP_FLAVOR_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Non-Stop Flavor" "$_fn" "$_fi" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/compute/flavors" "{\"flavorIds\":[\"$NONSTOP_FLAVOR_ID\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" NONSTOP_FLAVOR_ID NONSTOP_FLAVOR_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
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
  if _cb_delete_batch_delete "$DOMAIN/network/ports" "{\"portIds\":[\"$PORT_ID\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" PORT_ID PORT_NAME STATIC_PORT_IP
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 10. INT-CON-057 - 추가 STATIC Port 삭제
del_additional_static_port() {
  if [[ -z "${ADDITIONAL_PORT_ID:-}" || "$ADDITIONAL_PORT_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "ADDITIONAL_PORT_ID" "추가 STATIC Port 삭제 생략"
    return 0
  fi
  local _pn="${ADDITIONAL_PORT_NAME:-}" _pi="${ADDITIONAL_PORT_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "추가 STATIC Port" "$_pn" "$_pi" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/ports" "{\"portIds\":[\"$ADDITIONAL_PORT_ID\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" ADDITIONAL_PORT_ID ADDITIONAL_PORT_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 11. INT-CON-057 - Router STATIC Interface 제거
del_router_static_interface() {
  if [[ -z "${ROUTER_ID:-}" || "$ROUTER_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "ROUTER_ID" "Router STATIC Interface 제거 생략"
    return 0
  fi
  if [[ -z "${STATIC_SUBNET_ID:-}" || "$STATIC_SUBNET_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "STATIC_SUBNET_ID" "Router STATIC Interface 제거 생략"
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
    cb_step_skip_missing_id_here "ROUTER_ID" "Router DHCP Interface 제거 생략"
    return 0
  fi
  if [[ -z "${DHCP_SUBNET_ID:-}" || "$DHCP_SUBNET_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "DHCP_SUBNET_ID" "Router DHCP Interface 제거 생략"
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
    cb_step_skip_missing_id_here "ROUTER_ID" "Router 삭제 생략"
    return 0
  fi
  local _rn="${ROUTER_NAME:-}" _ri="${ROUTER_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Router" "$_rn" "$_ri" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/routers" "{\"routerIds\":[\"$ROUTER_ID\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" ROUTER_ID ROUTER_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 14. INT-CON-057 - DHCP Subnet 삭제
del_dhcp_subnet() {
  if [[ -z "${DHCP_SUBNET_ID:-}" || "$DHCP_SUBNET_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "DHCP_SUBNET_ID"
    return 0
  fi
  local _sn="${DHCP_SUBNET_NAME:-}" _si="${DHCP_SUBNET_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "DHCP Subnet" "$_sn" "$_si" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/subnets" "{\"subnetIds\":[\"$DHCP_SUBNET_ID\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" DHCP_SUBNET_ID DHCP_SUBNET_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 15. INT-CON-057 - STATIC Subnet 삭제
del_static_subnet() {
  if [[ -z "${STATIC_SUBNET_ID:-}" || "$STATIC_SUBNET_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "STATIC_SUBNET_ID"
    return 0
  fi
  local _sn="${STATIC_SUBNET_NAME:-}" _si="${STATIC_SUBNET_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "STATIC Subnet" "$_sn" "$_si" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/subnets" "{\"subnetIds\":[\"$STATIC_SUBNET_ID\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" STATIC_SUBNET_ID STATIC_SUBNET_NAME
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
  local _nn="${DHCP_NETWORK_NAME:-}" _ni="${DHCP_NETWORK_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "DHCP Network" "$_nn" "$_ni" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/networks" "{\"networkIds\":[\"$DHCP_NETWORK_ID\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" DHCP_NETWORK_ID DHCP_NETWORK_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 17. INT-CON-057 - STATIC Network 삭제
del_static_network() {
  if [[ -z "${STATIC_NETWORK_ID:-}" || "$STATIC_NETWORK_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "STATIC_NETWORK_ID"
    return 0
  fi
  local _nn="${STATIC_NETWORK_NAME:-}" _ni="${STATIC_NETWORK_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "STATIC Network" "$_nn" "$_ni" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/networks" "{\"networkIds\":[\"$STATIC_NETWORK_ID\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" STATIC_NETWORK_ID STATIC_NETWORK_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 18. INT-CON-057 - Security Group 삭제
del_security_group() {
  if [[ -z "${SG_ID:-}" || "$SG_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "SG_ID" "Security Group 삭제 생략"
    return 0
  fi
  local _gn="${SG_NAME:-}" _gi="${SG_ID:-}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_prec_deleted_resource_line "Security Group" "$_gn" "$_gi" "Name" "ID"; }
  if _cb_delete_batch_delete "$DOMAIN/network/security-groups?ownerProjectId=$PROJECT_ID" "{\"securityGroupIds\":[\"$SG_ID\"]}"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}" SG_ID SG_NAME
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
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

  if [[ ! -f "$IDS_FILE" ]]; then
    cb_delete_skip_no_ids "INT-CON-057" "$CB_DELETE_TITLE_PRECONDITIONS" \
      "ids.contrabass.env 파일이 존재하지 않습니다." "사전조건 생성을 먼저 실행하세요."
    cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_PRECONDITIONS" "$total" "$success" "$fail" "$skip"
    return 0
  fi

  if ! cb_ids_source_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}"; then
    cb_delete_skip_no_ids "INT-CON-057" "$CB_DELETE_TITLE_PRECONDITIONS" \
      "ids에 사전조건 블록이 없습니다." "사전조건 생성을 먼저 실행하세요."
    cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_PRECONDITIONS" "$total" "$success" "$fail" "$skip"
    return 0
  fi

  echo "▶ ${CB_BATCH_DELETE_RESOURCES:+[배치] }사전조건 리소스 삭제 실행 중 — cb_delete_preconditions.sh"
  ui_divider thick
  echo ""
  _cb_prec_delete_print_block_timestamps

  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin preconditions-delete || return $?
  fi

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