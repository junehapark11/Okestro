#!/bin/bash
# CEPH (SDS+) cluster service 생성 — NFS, MDS (/cluster/service)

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

CEPH_CREATE_TITLE_SERVICE="${CEPH_CREATE_TITLE_SERVICE:-Service 리소스 생성 (NFS, MDS)}"

create_service_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/create/ceph_create_service_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()
  TS=$(date +%Y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  # Service 생성 리소스 이름 (POST 요청용)
  NFS_SERVICE_ID="${prefix}nfs-${TS}"
  NFS_SERVICE_NAME="nfs.${NFS_SERVICE_ID}"
  MDS_SERVICE_ID="${prefix}mds-${TS}"
  MDS_SERVICE_NAME="mds.${MDS_SERVICE_ID}"

  ceph_step_source_try_step

  local _ceph_svc_ids_header_done=0
  _ceph_svc_append_ids_exports() {
    [[ -n "${IDS_FILE:-}" ]] || return 0
    local var _v
    mkdir -p "$(dirname "$IDS_FILE")"
    if [[ "${_ceph_svc_ids_header_done:-0}" -eq 0 ]]; then
      echo "" >> "$IDS_FILE"
      echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
      echo "# ${CEPH_IDS_SECTION_MARKER_MANAGEMENT} $(date '+%Y-%m-%d %H:%M:%S')" >> "$IDS_FILE"
      _ceph_svc_ids_header_done=1
    fi
    for var in "$@"; do
      _v="${!var-}"
      [[ -z "$_v" ]] && continue
      printf 'export %s=%q\n' "$var" "$_v" >> "$IDS_FILE"
    done
  }

  _ceph_svc_create_nfs() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/cluster/service?provider=$PROVIDER_ID" \
      -d '{
      "serviceSpec": {
        "serviceType": "nfs",
        "unmanaged": false,
        "placement": {
          "count": "1"
        },
        "serviceId": "'"$NFS_SERVICE_ID"'"
      },
      "serviceName": "'"$NFS_SERVICE_NAME"'"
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

    MGMT_NFS_SERVICE_NAME="$NFS_SERVICE_NAME"
    _ceph_svc_append_ids_exports MGMT_NFS_SERVICE_NAME
    cb_step_emit_create_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Service ID" "$NFS_SERVICE_ID" "Service Name" "$NFS_SERVICE_NAME"
    return 0
  }

  _ceph_svc_create_mds() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/cluster/service?provider=$PROVIDER_ID" \
      -d '{
      "serviceSpec": {
        "serviceType": "mds",
        "unmanaged": false,
        "placement": {
          "count": "1"
        },
        "serviceId": "'"$MDS_SERVICE_ID"'"
      },
      "serviceName": "'"$MDS_SERVICE_NAME"'"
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

    MGMT_MDS_SERVICE_NAME="$MDS_SERVICE_NAME"
    _ceph_svc_append_ids_exports MGMT_MDS_SERVICE_NAME
    cb_step_emit_create_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Service ID" "$MDS_SERVICE_ID" "Service Name" "$MDS_SERVICE_NAME"
    return 0
  }

  echo "▶ ${CEPH_CREATE_TITLE_SERVICE} — ceph_create_service.sh"
  ui_divider thick
  echo ""

  try_step "INT-CEPH-001" "NFS 서비스 생성" _ceph_svc_create_nfs
  cb_step_wait_async_done 3
  try_step "INT-CEPH-001" "MDS 서비스 생성" _ceph_svc_create_mds

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_CREATE_TITLE_SERVICE" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_service_resources"
fi
