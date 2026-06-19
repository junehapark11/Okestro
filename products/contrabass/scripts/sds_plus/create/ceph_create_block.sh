#!/bin/bash
# CEPH (SDS+) Block 생성 — NVMe-oF(선택) → Subsystem → RBD Image → Snapshot

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CEPH_SCRIPT_ROOT="${CEPH_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CEPH_ROOT="${CEPH_ROOT:-$(dirname "$(dirname "$CEPH_SCRIPT_ROOT")")}"
IDS_FILE="${CEPH_IDS_FILE:-$CEPH_ROOT/config/ids/ids.ceph.env}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CEPH_ROOT/scripts/common}"

if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  # shellcheck source=/dev/null
  source "$CEPH_SCRIPT_ROOT/ceph_common.sh"
fi
if ! declare -f cb_step_safe_curl_into &>/dev/null; then
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_step_report.inc.sh"
fi
# shellcheck source=/dev/null
source "$CEPH_SCRIPT_ROOT/ceph_block_lib.sh"

CEPH_CREATE_TITLE_BLOCK="${CEPH_CREATE_TITLE_BLOCK:-Block 리소스 생성 (RBD, NVMe-oF)}"

create_block_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()
  local TS prefix pool_name image_name snapshot_name placement_json
  local nvme_enabled=0 nvme_gw_ready=0 nvme_service_resp=""

  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/create/ceph_create_block_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"
  ceph_step_source_try_step

  if _ceph_ids_file_has_sections "${IDS_FILE:-}"; then
    cb_ids_source_latest_section "$IDS_FILE" "$CEPH_IDS_SECTION_MARKER_CLUSTER" 2>/dev/null || true
    cb_ids_source_latest_section "$IDS_FILE" "$CEPH_IDS_SECTION_MARKER_BLOCK" 2>/dev/null || true
  fi

  TS=$(date +%Y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  pool_name="${CLUSTER_REPLICATED_POOL_NAME:-}"
  [[ -n "$pool_name" ]] && nvme_enabled=1

  local _ceph_block_ids_header_done=0

  _ceph_block_apply_gw_group() {
    local rg="$1" current="$2"
    [[ -z "$rg" || "$rg" == "$current" ]] && return 0
    echo ""
    echo "→ gwGroup 보정: ${current} → ${rg} (RBD Gateway Group 기준)"
    nvme_gw_group="$rg"
    BLOCK_NVME_GW_GROUP="$rg"
  }

  _ceph_block_create_nvmeof() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local service_type="nvmeof" block_pool="$pool_name" rg=""
    local nvme_group nvme_service_id nvme_gw_group nvme_service_name created_nvme_name
    local resp rc msg payload

    nvme_group="${prefix}${TS}"
    nvme_service_id="${block_pool}.${nvme_group}"
    nvme_gw_group="$nvme_group"
    nvme_service_name="${service_type}.${nvme_service_id}"
    nvme_gw_ready=0

    nvme_service_resp=$(_ceph_block_fetch_service_list 2>/dev/null) || nvme_service_resp=""
    if [[ -n "$nvme_service_resp" ]]; then
      ceph_block_print_nvmeof_services_info "$nvme_service_resp"
      _ceph_block_print_nvmeof_host_map "$nvme_service_resp"
      _ceph_block_select_nvme_action "$nvme_service_resp"
    else
      NVME_SVC_ACTION="create"
    fi

    if [[ "${NVME_SVC_ACTION:-}" == "cancel" ]]; then
      cb_step_fail_reason "$tc" "$title" "NVMe-oF 단계 취소" "사용자가 취소했습니다."
      return 1
    fi

    if [[ "${NVME_SVC_ACTION:-}" == "reuse" ]]; then
      nvme_service_name="$SELECT_NVME_SVC_NAME"
      nvme_group="$SELECT_NVME_SVC_GROUP"
      nvme_gw_group="${SELECT_NVME_SVC_GW_GROUP:-$SELECT_NVME_SVC_GROUP}"
      block_pool="${SELECT_NVME_SVC_POOL:-$block_pool}"
      BLOCK_NVME_POOL="$block_pool"
      BLOCK_NVME_GROUP="$nvme_group"
      BLOCK_NVME_GW_GROUP="$nvme_gw_group"
      BLOCK_NVME_SERVICE_NAME=""
      BLOCK_NVME_OWNS_SERVICE=""
      BLOCK_NVME_REUSED="1"
      ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done BLOCK_NVME_POOL BLOCK_NVME_GROUP BLOCK_NVME_GW_GROUP BLOCK_NVME_REUSED
      rg=$(_ceph_block_resolve_gw_group "$nvme_service_resp" "$nvme_service_name" "$nvme_gw_group" || true)
      _ceph_block_apply_gw_group "$rg" "$nvme_gw_group"
      [[ -n "$rg" ]] && ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done BLOCK_NVME_GW_GROUP
      if _ceph_block_wait_nvme_running "$nvme_service_name" 24; then
        nvme_gw_ready=1
      else
        cb_step_fail_reason "$tc" "$title" "NVMe-oF running 대기 실패" "Service: $nvme_service_name"
        return 1
      fi
      cb_step_emit_create_result_pass "$tc" "$title" \
        "Action" "재사용" "Service Name" "$nvme_service_name" "gwGroup" "$nvme_gw_group"
      return 0
    fi

    placement_json=$(_ceph_block_nvme_placement_json)
    payload=$("$JQ_CMD" -n \
      --arg sn "$nvme_service_name" --arg st "$service_type" \
      --arg sid "$nvme_service_id" --arg pool "$block_pool" \
      --arg grp "$nvme_group" --argjson placement "$placement_json" \
      '{serviceName:$sn, serviceSpec:{serviceType:$st, unmanaged:false, placement:$placement,
        serviceId:$sid, pool:$pool, group:$grp}}')

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/cluster/service?provider=$PROVIDER_ID" -d "$payload"; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    BLOCK_NVME_SERVICE_NAME="$nvme_service_name"
    BLOCK_NVME_POOL="$block_pool"
    BLOCK_NVME_GROUP="$nvme_group"
    BLOCK_NVME_GW_GROUP="$nvme_gw_group"
    BLOCK_NVME_OWNS_SERVICE="1"
    BLOCK_NVME_REUSED=""
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done BLOCK_NVME_SERVICE_NAME BLOCK_NVME_POOL BLOCK_NVME_GROUP \
      BLOCK_NVME_GW_GROUP BLOCK_NVME_OWNS_SERVICE

    created_nvme_name="$nvme_service_name"
    if ! ceph_block_wait_and_select_nvme_service "$created_nvme_name" 72; then
      cb_step_fail_reason "$tc" "$title" "NVMe-oF running 대기/재선택 실패" "Service: $created_nvme_name"
      return 1
    fi

    nvme_service_name="$SELECT_NVME_SVC_NAME"
    nvme_group="$SELECT_NVME_SVC_GROUP"
    nvme_gw_group="${SELECT_NVME_SVC_GW_GROUP:-$SELECT_NVME_SVC_GROUP}"
    block_pool="${SELECT_NVME_SVC_POOL:-$block_pool}"
    BLOCK_NVME_POOL="$block_pool"
    BLOCK_NVME_GROUP="$nvme_group"
    BLOCK_NVME_GW_GROUP="$nvme_gw_group"

    if [[ "$SELECT_NVME_SVC_NAME" == "$created_nvme_name" ]]; then
      BLOCK_NVME_SERVICE_NAME="$nvme_service_name"
      BLOCK_NVME_OWNS_SERVICE="1"
      BLOCK_NVME_REUSED=""
      ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done BLOCK_NVME_SERVICE_NAME BLOCK_NVME_POOL BLOCK_NVME_GROUP \
        BLOCK_NVME_GW_GROUP BLOCK_NVME_OWNS_SERVICE
    else
      echo ""
      echo "→ 기존 NVMe-oF 서비스를 선택했습니다."
      echo "   Block Delete: Subsystem만 삭제, NVMe-oF 서비스는 유지됩니다."
      BLOCK_NVME_SERVICE_NAME=""
      BLOCK_NVME_OWNS_SERVICE=""
      BLOCK_NVME_REUSED="1"
      ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done BLOCK_NVME_POOL BLOCK_NVME_GROUP BLOCK_NVME_GW_GROUP BLOCK_NVME_REUSED
      ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" \
        BLOCK_NVME_SERVICE_NAME BLOCK_NVME_OWNS_SERVICE 2>/dev/null || true
    fi

    [[ -n "${NVME_SERVICE_RESP_REFRESHED:-}" ]] && nvme_service_resp="$NVME_SERVICE_RESP_REFRESHED"
    rg=$(_ceph_block_resolve_gw_group "$nvme_service_resp" "$nvme_service_name" "$nvme_gw_group" || true)
    _ceph_block_apply_gw_group "$rg" "$nvme_gw_group"
    [[ -n "$rg" ]] && ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done BLOCK_NVME_GW_GROUP

    nvme_gw_ready=1
    cb_step_emit_create_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Service Name" "$nvme_service_name" "gwGroup" "$BLOCK_NVME_GW_GROUP" \
      "Owns Service" "${BLOCK_NVME_OWNS_SERVICE:-}"
    return 0
  }

  _ceph_block_create_subsystem() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg nqn gw nqn_ym nqn_ts

    if [[ $nvme_enabled -eq 0 || $nvme_gw_ready -eq 0 ]]; then
      cb_step_skip_here "Cause" "NVMe-oF 미사용" "Action" "Subsystem 생성 생략"
      return 0
    fi

    gw="${BLOCK_NVME_GW_GROUP:-}"
    [[ -z "$gw" ]] && { cb_step_skip_here "Cause" "gwGroup 없음" "Action" "생략"; return 0; }

    nqn_ym=$(date +%Y-%m)
    nqn_ts=$(date +%s)000
    nqn="nqn.${nqn_ym}.com.ceph:${nqn_ts}"

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/rbd/nvme/subsystem?provider=$PROVIDER_ID" \
      -d '{"nqn":"'"$nqn"'","maxNamespaces":1024,"gwGroup":"'"$gw"'","enableHa":true}'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc" && [[ "$msg" != "COMMON_OK" && "$msg" != "COMMON_CREATED" ]]; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    BLOCK_NVME_NQN="$nqn"
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done BLOCK_NVME_NQN
    cb_step_emit_create_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "NQN" "$nqn" "gwGroup" "$gw"
    return 0
  }

  _ceph_block_create_rbd() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg

    image_name="${prefix}image-${TS}"
    pool_name="${CLUSTER_REPLICATED_POOL_NAME:-images}"
    pool_name="${pool_name:-images}"

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/rbd/image?provider=$PROVIDER_ID" \
      -d '{
      "poolName": "'"$pool_name"'",
      "namespace": null,
      "name": "'"$image_name"'",
      "size": 1073741824,
      "configuration": {},
      "features": ["deep-flatten", "exclusive-lock", "fast-diff", "layering", "object-map"],
      "imageMirrorMode": "",
      "objSize": 4194304,
      "scheduleInterval": "",
      "stripeCount": 1,
      "stripeUnit": 4194304
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc" && [[ "$msg" != "COMMON_OK" && "$msg" != "COMMON_CREATED" ]]; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    BLOCK_IMAGE_NAME="$image_name"
    BLOCK_IMAGE_POOL="$pool_name"
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done BLOCK_IMAGE_NAME BLOCK_IMAGE_POOL
    cb_step_emit_create_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Image Name" "$image_name" "Pool" "$pool_name"
    return 0
  }

  _ceph_block_create_snapshot() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg

    if [[ -z "${BLOCK_IMAGE_NAME:-}" || -z "${BLOCK_IMAGE_POOL:-}" ]]; then
      cb_step_skip_here "Cause" "RBD Image 없음" "Action" "Snapshot 생성 생략"
      return 0
    fi

    snapshot_name="${BLOCK_IMAGE_NAME}_$(date '+%Y-%m-%dT%H:%M:%S')+09:00"
    cb_step_wait_async_done 3

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/rbd/image/${BLOCK_IMAGE_POOL}/${BLOCK_IMAGE_NAME}/snapshot?provider=$PROVIDER_ID" \
      -d '{"snapshotName":"'"$snapshot_name"'","mirrorImageSnapshot":false}'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc" && [[ "$msg" != "COMMON_OK" && "$msg" != "COMMON_CREATED" ]]; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    BLOCK_SNAPSHOT_NAME="$snapshot_name"
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done BLOCK_SNAPSHOT_NAME
    cb_step_emit_create_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Snapshot" "$snapshot_name"
    return 0
  }

  echo "▶ ${CEPH_CREATE_TITLE_BLOCK} — ceph_create_block.sh"
  ui_divider thick
  echo ""

  if [[ $nvme_enabled -eq 0 ]]; then
    echo "ℹ️ CLUSTER_REPLICATED_POOL_NAME 없음 — NVMe-oF/Subsystem 단계 생략 (RBD만 생성)"
    echo "   → Create 순서: Cluster → Block"
    echo ""
  else
    placement_json=$(_ceph_block_nvme_placement_json)
    ceph_print_placement_json "$placement_json" "(자동)"
    echo ""
    try_step "INT-CEPH-003" "NVMe-oF 서비스 생성" _ceph_block_create_nvmeof
    try_step "INT-CEPH-003" "NVMe Subsystem 생성" _ceph_block_create_subsystem
  fi

  try_step "INT-CEPH-003" "RBD Image 생성" _ceph_block_create_rbd
  try_step "INT-CEPH-003" "RBD Snapshot 생성" _ceph_block_create_snapshot

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_CREATE_TITLE_BLOCK" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_block_resources"
fi
