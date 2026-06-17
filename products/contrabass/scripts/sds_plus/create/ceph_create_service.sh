#!/bin/bash
# CEPH (SDS+) Management 생성 — NFS, MDS (POST /cluster/service)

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
  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()
  local TS prefix placement_json
  local NFS_SERVICE_ID NFS_SERVICE_NAME MDS_SERVICE_ID MDS_SERVICE_NAME

  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/create/ceph_create_service_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  TS=$(date +%Y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  NFS_SERVICE_ID="${prefix}nfs-${TS}"
  NFS_SERVICE_NAME="nfs.${NFS_SERVICE_ID}"
  MDS_SERVICE_ID="${prefix}mds-${TS}"
  MDS_SERVICE_NAME="mds.${MDS_SERVICE_ID}"

  ceph_step_source_try_step

  placement_json=$("$JQ_CMD" -c -n --arg csv "${CEPH_SELECTED_HOSTS:-}" \
    'if $csv == "" then {count:"1"}
     else ($csv | split(",") | map(select(length > 0))) as $h
     | if ($h | length) > 0 then {count:"1", hosts: $h} else {count:"1"} end
     end')

  local _ceph_svc_ids_header_done=0

  # 단계 성공 시 ids.ceph.env Management 섹션에 append
  _ceph_svc_append_ids() {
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

  # $1=serviceType $2=serviceId $3=serviceName $4=ids export 변수명
  _ceph_svc_create_one() {
    local svc_type="$1" svc_id="$2" svc_name="$3" ids_var="$4"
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
    _ceph_svc_append_ids "$ids_var"
    cb_step_emit_create_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Service ID" "$svc_id" "Service Name" "$svc_name"
    return 0
  }

  _ceph_svc_create_nfs() {
    _ceph_svc_create_one nfs "$NFS_SERVICE_ID" "$NFS_SERVICE_NAME" MGMT_NFS_SERVICE_NAME
  }

  _ceph_svc_create_mds() {
    _ceph_svc_create_one mds "$MDS_SERVICE_ID" "$MDS_SERVICE_NAME" MGMT_MDS_SERVICE_NAME
  }

  echo "▶ ${CEPH_CREATE_TITLE_SERVICE} — ceph_create_service.sh"
  ui_divider thick
  echo ""
  local _plc_hosts _plc_count _plc_lw=0
  local _lbl_hosts="• Placement Hosts" _lbl_count="• Placement Count"
  _plc_hosts=$("$JQ_CMD" -n -r --argjson p "$placement_json" \
    'if ($p.hosts? | length) > 0 then $p.hosts | join(", ") else "-" end')
  _plc_count=$("$JQ_CMD" -n -r --argjson p "$placement_json" '$p.count // "1"')
  [[ ${#_lbl_hosts} -gt _plc_lw ]] && _plc_lw=${#_lbl_hosts}
  [[ ${#_lbl_count} -gt _plc_lw ]] && _plc_lw=${#_lbl_count}
  printf '%-*s : %s\n' "$_plc_lw" "$_lbl_hosts" "$_plc_hosts"
  printf '%-*s : %s\n' "$_plc_lw" "$_lbl_count" "$_plc_count"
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
