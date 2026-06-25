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

CEPH_CREATE_TITLE_BLOCK="${CEPH_CREATE_TITLE_BLOCK:-Block 리소스 생성}"

_ceph_block_resolve_replicated_pool() {
  local p="${CLUSTER_REPLICATED_POOL_NAME:-}"
  p="${p//[[:space:]]/}"
  [[ "$p" == "null" ]] && p=""
  printf '%s' "$p"
}

_ceph_block_abort_no_replicated_pool() {
  : "${RED:=}" "${NC:=}"
  echo ""
  ui_divider double
  echo -e "${RED}⛔ Block 생성 테스트를 중단합니다.${NC}"
  ui_divider double
  echo ""
  echo "   원인"
  echo "     • Block 생성 테스트에 사용할 Replicated Pool이 없습니다."
  echo ""
  echo "   조치"
  echo "     • [1] Cluster를 먼저 실행하여 Replicated Pool을 생성하세요."
  echo "     • 생성 완료 후 [3] Block을 다시 실행하세요."
  echo ""
  return 1
}

create_block_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()
  local TS prefix pool_name image_name snapshot_name placement_json
  local nvme_enabled=0 nvme_gw_ready=0 nvme_service_resp=""
  local block_version=""

  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/create/ceph_create_block_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  if _ceph_ids_file_has_sections "${IDS_FILE:-}"; then
    cb_ids_source_latest_section "$IDS_FILE" "$CEPH_IDS_SECTION_MARKER_CLUSTER" 2>/dev/null || true
  fi
  pool_name="$(_ceph_block_resolve_replicated_pool)"
  if [[ -z "$pool_name" ]]; then
    _ceph_block_abort_no_replicated_pool
    ceph_step_log_end
    return 1
  fi

  _ceph_block_resolve_create_version "$pool_name"
  case $? in
    2) ceph_step_log_end; return 2 ;;
    1) ceph_step_log_end; return 1 ;;
  esac
  block_version="${CEPH_BLOCK_VERSION:-304}"
  _ceph_block_version_has_nvme "$block_version" && nvme_enabled=1

  ceph_step_source_try_step

  if _ceph_ids_file_has_sections "${IDS_FILE:-}"; then
    cb_ids_source_latest_section "$IDS_FILE" "$CEPH_IDS_SECTION_MARKER_BLOCK" 2>/dev/null || true
  fi

  TS=$(date +%Y%m%d%H%M)
  prefix="$(cb_res_prefix)"

  local _ceph_block_ids_header_done=0

  _ceph_block_apply_gw_group() {
    local rg="$1" current="$2"
    [[ -z "$rg" || "$rg" == "$current" ]] && return 0
    echo ""
    echo "→ gwGroup 보정: ${current} → ${rg} (RBD Gateway Group 기준)"
    BLOCK_NVME_GW_GROUP="$rg"
  }

  # SELECT_NVME_* → BLOCK_NVME_* + gwGroup 보정 + ids.env
  # $3=own(스크립트 생성·소유) | reuse(기존 재사용) | switch(생성 후 다른 서비스 선택)
  _ceph_block_commit_nvme_selection() {
    local resp="$1" default_pool="$2" own_mode="$3"
    local rg="" nvme_gw_group

    BLOCK_NVME_POOL="${SELECT_NVME_SVC_POOL:-$default_pool}"
    BLOCK_NVME_GROUP="$SELECT_NVME_SVC_GROUP"
    nvme_gw_group="${SELECT_NVME_SVC_GW_GROUP:-$SELECT_NVME_SVC_GROUP}"
    BLOCK_NVME_GW_GROUP="$nvme_gw_group"

    case "$own_mode" in
      own)
        BLOCK_NVME_SERVICE_NAME="$SELECT_NVME_SVC_NAME"
        BLOCK_NVME_OWNS_SERVICE="1"
        BLOCK_NVME_REUSED=""
        ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done \
          BLOCK_NVME_SERVICE_NAME BLOCK_NVME_POOL BLOCK_NVME_GROUP BLOCK_NVME_GW_GROUP BLOCK_NVME_OWNS_SERVICE
        ;;
      reuse|switch)
        BLOCK_NVME_SERVICE_NAME=""
        BLOCK_NVME_OWNS_SERVICE=""
        BLOCK_NVME_REUSED="1"
        ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done \
          BLOCK_NVME_POOL BLOCK_NVME_GROUP BLOCK_NVME_GW_GROUP BLOCK_NVME_REUSED
        [[ "$own_mode" == "switch" ]] && ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" \
          BLOCK_NVME_SERVICE_NAME BLOCK_NVME_OWNS_SERVICE 2>/dev/null || true
        ;;
    esac

    rg=$(_ceph_block_resolve_gw_group "$resp" "$SELECT_NVME_SVC_NAME" "$nvme_gw_group" || true)
    _ceph_block_apply_gw_group "$rg" "$nvme_gw_group"
    [[ -n "$rg" ]] && ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done BLOCK_NVME_GW_GROUP
  }

  _ceph_block_prepare_nvme_reuse() {
    _ceph_block_commit_nvme_selection "$nvme_service_resp" "$pool_name" reuse
    _ceph_block_print_nvme_reuse_info "$SELECT_NVME_SVC_NAME" "${BLOCK_NVME_GW_GROUP:-}"
    if _ceph_block_wait_nvme_running "$SELECT_NVME_SVC_NAME" 24; then
      nvme_gw_ready=1
      return 0
    fi
    echo "❌ NVMe-oF 서비스가 running 상태가 아닙니다: $SELECT_NVME_SVC_NAME"
    return 1
  }

  _ceph_block_create_nvmeof() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local service_type="nvmeof" block_pool="$pool_name"
    local nvme_group nvme_service_id nvme_gw_group nvme_service_name created_nvme_name
    local resp rc msg payload

    nvme_group="${prefix}${TS}"
    nvme_service_id="${block_pool}.${nvme_group}"
    nvme_gw_group="$nvme_group"
    nvme_service_name="${service_type}.${nvme_service_id}"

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

    [[ -n "${NVME_SERVICE_RESP_REFRESHED:-}" ]] && nvme_service_resp="$NVME_SERVICE_RESP_REFRESHED"
    if [[ "$SELECT_NVME_SVC_NAME" == "$created_nvme_name" ]]; then
      _ceph_block_commit_nvme_selection "$nvme_service_resp" "$pool_name" own
    else
      _ceph_block_commit_nvme_selection "$nvme_service_resp" "$pool_name" switch
      _ceph_block_print_nvme_reuse_info "$SELECT_NVME_SVC_NAME" "${BLOCK_NVME_GW_GROUP:-}"
    fi

    nvme_gw_ready=1
    cb_step_emit_create_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Service Name" "$SELECT_NVME_SVC_NAME" "gwGroup" "$BLOCK_NVME_GW_GROUP" \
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

  if [[ $nvme_enabled -eq 1 ]]; then
    [[ "${CB_CREATE_VERBOSE_TOKEN:-${PRECONDITIONS_VERBOSE_TOKEN:-false}}" != "true" ]] && export TOKEN_QUIET=1
    if ! CB_COMMON_QUIET=1 ceph_ensure_token_and_curl_opts ensure_valid_token; then
      cb_step_fail_reason "-" "${CEPH_CREATE_TITLE_BLOCK}" "토큰 확인 실패" \
        "NVMe-oF 서비스 조회 전 인증을 확인할 수 없습니다."
      ceph_step_log_end
      return 1
    fi

    nvme_gw_ready=0
    placement_json=$(_ceph_block_nvme_placement_json)

    nvme_service_resp=$(_ceph_block_fetch_service_list 2>/dev/null) || nvme_service_resp=""
    if [[ "$(_ceph_block_nvmeof_service_count "$nvme_service_resp")" -eq 0 ]]; then
      _ceph_block_print_nvme_empty_auto_create_notice
      # TEMP: NVMe-oF 0건 시 Enter 확인 후 신규 생성
      cb_step_read_enter_to_continue "Enter를 누르면 NVMe-oF 서비스 생성을 진행합니다... "
      NVME_SVC_ACTION="create"
    else
      _ceph_block_select_nvme_for_subsystem "$nvme_service_resp"
    fi

    if [[ "${NVME_SVC_ACTION:-}" == "cancel" ]]; then
      echo ""
      echo "ℹ️ Block 테스트를 취소하고 이전 메뉴로 돌아갑니다."
      sleep 1.5
      ceph_step_log_end
      return 2
    elif [[ "${NVME_SVC_ACTION:-}" == "reuse" ]]; then
      ((total++))
      if _ceph_block_prepare_nvme_reuse; then
        ((success++))
      else
        ((fail++))
        failed_steps+=("[INT-CEPH-013] NVMe-oF 서비스")
      fi
    else
      try_step "INT-CEPH-013" "NVMe-oF 서비스 생성" _ceph_block_create_nvmeof
    fi
    try_step "INT-CEPH-013" "NVMe Subsystem 생성" _ceph_block_create_subsystem
  fi

  try_step "INT-CEPH-011" "RBD Image 생성" _ceph_block_create_rbd
  try_step "INT-CEPH-012" "RBD Snapshot 생성" _ceph_block_create_snapshot

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_CREATE_TITLE_BLOCK" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_block_resources"
fi
