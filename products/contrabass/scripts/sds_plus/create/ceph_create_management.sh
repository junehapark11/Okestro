#!/bin/bash
# CEPH (SDS+) Management 생성 — NFS·MDS (running·events fast-fail)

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

# TC 리포트 훅 (report/product-script/ceph) — 미존재 시 조용히 생략
CEPH_REPORT_DIR="${CEPH_REPORT_DIR:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/report/product-script/ceph}"
# shellcheck source=/dev/null
[[ -f "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh" ]] && source "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh"

CEPH_CREATE_TITLE_SERVICE="${CEPH_CREATE_TITLE_SERVICE:-Management 리소스 생성 (NFS, MDS)}"

# CEPH_SELECTED_HOSTS CSV → bash 배열 ($1=배열명)
ceph_load_hosts_from_csv() {
  local arr_name="$1"
  local csv="${2:-${CEPH_SELECTED_HOSTS:-}}"
  local part
  eval "${arr_name}=()"
  [[ -z "$csv" ]] && return 1
  IFS=',' read -ra _ceph_host_parts <<< "$csv"
  for part in "${_ceph_host_parts[@]}"; do
    part="${part#"${part%%[![:space:]]*}"}"
    part="${part%"${part##*[![:space:]]}"}"
    [[ -n "$part" ]] && eval "${arr_name}+=(\"\$part\")"
  done
  eval "[[ \${#${arr_name}[@]} -gt 0 ]]"
}

# 호스트명 배열 → JSON 배열 문자열
ceph_hosts_to_json_array() {
  local -a hosts=("$@")
  if [[ ${#hosts[@]} -eq 0 ]]; then
    echo "[]"
    return 0
  fi
  printf '%s\n' "${hosts[@]}" | "$JQ_CMD" -R . | "$JQ_CMD" -s .
}

# 호스트 배열 → POST placement JSON {count, hosts}
ceph_placement_json_from_hosts() {
  local -a hosts=("$@")
  local hosts_json n="${#hosts[@]}"
  if [[ "$n" -eq 0 ]]; then
    echo '{"count":"1"}'
    return 0
  fi
  hosts_json=$(ceph_hosts_to_json_array "${hosts[@]}")
  "$JQ_CMD" -n --arg count "$n" --argjson hosts "$hosts_json" '{count: $count, hosts: $hosts}'
}

# CEPH_SELECTED_HOSTS 기반 placement JSON (없으면 {"count":"1"})
build_service_placement_json() {
  local -a hosts=()
  if ceph_load_hosts_from_csv hosts "${CEPH_SELECTED_HOSTS:-}"; then
    ceph_placement_json_from_hosts "${hosts[@]}"
  else
    echo '{"count":"1"}'
  fi
}

# NFS·MDS 생성 시나리오 (try_step 2단계)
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
  if declare -F ceph_tc_report_begin >/dev/null 2>&1; then
    ceph_tc_report_begin management || return $?
  fi
  placement_json=$(build_service_placement_json)

  # POST 1건 + running 대기 ($1=type $2=id $3=name $4=ids변수 $5=NFS|MDS)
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
      "ID" "$svc_id" "Name" "$svc_name"

    if ! ceph_wait_service_daemons_running "$svc_name" \
        "${CEPH_SERVICE_RUNNING_WAIT_MAX:-${CEPH_MGMT_RUNNING_WAIT_MAX:-72}}" \
        "${CEPH_MGMT_POST_READY_WAIT_SEC:-0}" \
        "$wait_label"; then
      mgmt_running_wait_failed=1
      ceph_fail_service_running_wait "$svc_name" "$wait_label"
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

  try_step "INT-CEPH-001" "[관리] 서비스 조회 및 관리 - NFS 서비스 생성" _ceph_svc_create_one \
    nfs "$NFS_SERVICE_ID" "$NFS_SERVICE_NAME" MGMT_NFS_SERVICE_NAME NFS
  try_step "INT-CEPH-001" "[관리] 서비스 조회 및 관리 - MDS 서비스 생성" _ceph_svc_create_one \
    mds "$MDS_SERVICE_ID" "$MDS_SERVICE_NAME" MGMT_MDS_SERVICE_NAME MDS

  if declare -F ceph_tc_report_finish >/dev/null 2>&1; then
    ceph_tc_report_finish
  fi
  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_CREATE_TITLE_SERVICE" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  if [[ "$mgmt_running_wait_failed" -eq 1 ]]; then
    ceph_print_service_daemon_fail_hint
  fi
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_service_resources"
fi
