#!/bin/bash
# CEPH (SDS+) Management 생성 — NFS, MDS (POST /cluster/service, running 대기)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CEPH_SCRIPT_ROOT="${CEPH_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CEPH_ROOT="${CEPH_ROOT:-$(dirname "$(dirname "$CEPH_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CEPH_ROOT/scripts/common}"

if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  # shellcheck source=/dev/null
  source "$CEPH_SCRIPT_ROOT/ceph_common.sh"
fi
if ! declare -f cb_step_safe_curl_into &>/dev/null; then
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_step_report.inc.sh"
fi

CEPH_CREATE_TITLE_SERVICE="${CEPH_CREATE_TITLE_SERVICE:-Management 리소스 생성 (NFS, MDS)}"

create_service_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()
  local mgmt_running_wait_failed=0
  local TS prefix placement_json
  local NFS_SERVICE_ID NFS_SERVICE_NAME MDS_SERVICE_ID MDS_SERVICE_NAME
  local _ceph_mgmt_ids_header_done=0

  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/create/ceph_create_management_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  TS=$(date +%Y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  NFS_SERVICE_ID="${prefix}nfs-${TS}"
  NFS_SERVICE_NAME="nfs.${NFS_SERVICE_ID}"
  MDS_SERVICE_ID="${prefix}mds-${TS}"
  MDS_SERVICE_NAME="mds.${MDS_SERVICE_ID}"

  ceph_step_source_try_step
  placement_json=$(build_service_placement_json)

  # $1=serviceType $2=serviceId $3=serviceName $4=ids export 변수명 $5=running 대기 라벨(NFS/MDS)
  _ceph_svc_create_one() {
    local svc_type="$1" svc_id="$2" svc_name="$3" ids_var="$4" wait_label="$5"
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/cluster/service?provider=$PROVIDER_ID" \
      -d '{
      "serviceSpec": {
        "serviceType": "'"$svc_type"'",
        "unmanaged": false,
        "placement": '"$placement_json"',
        "serviceId": "'"$svc_id"'"
      },
      "serviceName": "'"$svc_name"'"
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi

    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    printf -v "$ids_var" '%s' "$svc_name"
    cb_step_emit_create_result_kv "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Service ID" "$svc_id" "Service Name" "$svc_name"

    if ! wait_cluster_service_daemons_running "$svc_name" \
        "${CEPH_MGMT_RUNNING_WAIT_MAX:-72}" \
        "${CEPH_MGMT_POST_READY_WAIT_SEC:-0}" \
        "$wait_label"; then
      mgmt_running_wait_failed=1
      cb_step_fail_validate_here \
        "${wait_label} 서비스 running 미확인 (최종: ${CEPH_MGMT_LAST_DAEMON_POLL_STATUS:-?}, ${CEPH_MGMT_RUNNING_POLL_MAX_SEC:-?}초 타임아웃)" \
        "Service Name" "$svc_name"
      return 1
    fi

    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_MANAGEMENT" \
      _ceph_mgmt_ids_header_done "$ids_var"
    cb_step_pass_here
  }

  echo "▶ ${CEPH_CREATE_TITLE_SERVICE} — ceph_create_management.sh"
  ui_divider thick
  echo ""
  ceph_print_placement_json "$placement_json"
  echo ""

  try_step "INT-CEPH-001" "NFS 서비스 생성" _ceph_svc_create_one \
    nfs "$NFS_SERVICE_ID" "$NFS_SERVICE_NAME" MGMT_NFS_SERVICE_NAME NFS
  try_step "INT-CEPH-001" "MDS 서비스 생성" _ceph_svc_create_one \
    mds "$MDS_SERVICE_ID" "$MDS_SERVICE_NAME" MGMT_MDS_SERVICE_NAME MDS

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_CREATE_TITLE_SERVICE" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  if [[ "$mgmt_running_wait_failed" -eq 1 ]]; then
    _print_mgmt_daemon_port_conflict_hint
  fi
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_service_resources"
fi
