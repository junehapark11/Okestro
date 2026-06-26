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

# GET /cluster/service/{name}/daemons
_ceph_mgmt_fetch_service_daemons() {
  local service_name="$1"
  local resp=""

  ceph_http_prepare
  if ! cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" \
    -X GET "$DOMAIN/cluster/service/${service_name}/daemons?provider=$PROVIDER_ID"; then
    return 1
  fi
  printf '%s' "$resp"
}

# daemons 응답 → running | 첫 daemon 상태 | unknown
_ceph_mgmt_daemon_status_from_resp() {
  local resp="$1"
  local statuses="" s all_running=1 any_running=0

  statuses=$("$JQ_CMD" -r '
    (.data // empty)
    | if type == "array" then .
      elif type == "object" then (.daemons // .items // [])
      else [] end
    | .[]
    | (.statusDesc // .status // .daemon_status // .state // empty)
    | select(. != "" and . != null)
    | ascii_downcase
  ' <<< "$resp" 2>/dev/null)

  if [[ -z "$statuses" ]]; then
    echo "unknown"
    return 0
  fi

  while IFS= read -r s; do
    [[ -z "$s" ]] && continue
    if [[ "$s" == "running" ]]; then
      any_running=1
    else
      all_running=0
    fi
  done <<< "$statuses"

  if [[ $all_running -eq 1 ]] || [[ $any_running -eq 1 ]]; then
    echo "running"
  else
    echo "$statuses" | head -n1
  fi
}

# 폴링 UI용 daemons 상태 (대문자, 실패 시 daemons 조회 실패)
_ceph_mgmt_daemon_poll_display_status() {
  local resp="$1" http="${2:-?}"
  local status

  if [[ -z "$resp" ]]; then
    if [[ "$http" == "?" || -z "$http" || "$http" == "0" ]]; then
      printf '%s' 'daemons 조회 실패'
    else
      printf 'daemons 조회 실패 (HTTP %s)' "$http"
    fi
    return 0
  fi

  status=$(_ceph_mgmt_daemon_status_from_resp "$resp")
  if [[ -z "$status" || "$status" == "unknown" ]]; then
    printf '%s' 'unknown'
    return 0
  fi
  printf '%s' "$(echo "$status" | tr '[:lower:]' '[:upper:]')"
}

# GET /cluster/service/{name}/events
_ceph_mgmt_fetch_service_events() {
  local service_name="$1"
  local resp=""

  ceph_http_prepare
  if ! cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" \
    -X GET "$DOMAIN/cluster/service/${service_name}/events?provider=$PROVIDER_ID"; then
    return 1
  fi
  printf '%s' "$resp"
}

# 긴 이벤트 message → FAIL Detail용 한 줄 요약
_ceph_mgmt_summarize_event_message() {
  local msg="${1:-}"
  local line summary="" _last=""

  [[ -z "$msg" ]] && return 0

  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    if [[ "$line" == *"ERROR:"* || "$line" == *"Failed while placing"* \
        || "$line" == *"already in use"* || "$line" == *"Address already in use"* ]]; then
      _last="$line"
    fi
  done <<< "$msg"

  summary="${_last:-$(printf '%s' "$msg" | tail -n1)}"
  summary="${summary//$'\r'/}"
  summary="${summary//$'\n'/ }"
  summary="${summary//$'\t'/ }"
  if ((${#summary} > 280)); then
    summary="${summary:0:277}..."
  fi
  printf '%s' "$summary"
}

# events 응답에서 해당 서비스 최신 ERROR message 추출
_ceph_mgmt_events_latest_fatal_message() {
  local resp="$1" service_name="${2:-}"
  local msg

  msg=$("$JQ_CMD" -r --arg svc "$service_name" '
    [.data[]?
      | if ($svc != "" and (.name? // "") != "" and .name != $svc) then empty else . end
      | .events[]?
      | select((.level? | ascii_upcase) == "ERROR")
      | {created: (.created // ""), message: (.message // "")}
    ]
    | sort_by(.created) | reverse
    | .[0].message // empty
  ' <<< "$resp" 2>/dev/null)

  [[ -z "$msg" || "$msg" == "null" ]] && return 1
  _ceph_mgmt_summarize_event_message "$msg"
}

# ERROR 이벤트 있으면 요약 stdout (0=치명 오류)
_ceph_mgmt_service_events_check_fatal() {
  local service_name="$1"
  local resp="" fatal_msg=""

  resp=$(_ceph_mgmt_fetch_service_events "$service_name") || return 1
  fatal_msg=$(_ceph_mgmt_events_latest_fatal_message "$resp" "$service_name") || return 1
  printf '%s' "$fatal_msg"
}

# FAIL Detail용 — ERROR: 접두어 제거
_ceph_mgmt_event_fail_detail() {
  local msg="${1:-}"
  msg="${msg#ERROR: }"
  msg="${msg#ERROR:}"
  printf '%s' "$msg"
}

# daemons running 폴링 + 2회차부터 events ERROR fast-fail
_ceph_mgmt_wait_service_daemons_running() {
  local service_name="$1"
  local max_attempts="${2:-72}"
  local post_ready_wait="${3:-0}"
  local label="${4:-서비스}"
  local interval="${CEPH_MGMT_RUNNING_WAIT_INTERVAL_SEC:-5}"
  local -i max_sec=$((max_attempts * interval))
  local -i i elapsed=0 _rem
  local -i _events_min="${CEPH_MGMT_EVENTS_CHECK_MIN_ATTEMPT:-2}"
  local resp status_lower display_st http poll_title event_fatal_msg=""

  unset CEPH_MGMT_EVENT_FATAL_MSG 2>/dev/null || true

  poll_title="${label} 서비스 running 대기"
  _cb_step_poll_print_header 0 "$poll_title" "$max_sec" "$interval" "$service_name"
  cb_step_poll_progress_init

  for ((i = 1; i <= max_attempts; i++)); do
    resp=""
    http="?"
    export CB_STEP_SERVER_POLL_QUIET=1
    resp=$(_ceph_mgmt_fetch_service_daemons "$service_name") || resp=""
    http="${SAFE_CURL_HTTP_CODE:-?}"
    unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true

    display_st=$(_ceph_mgmt_daemon_poll_display_status "$resp" "$http")
    status_lower=$(echo "$display_st" | tr '[:upper:]' '[:lower:]')

    if [[ "$status_lower" == "running" ]]; then
      _cb_step_emit_poll_target_reached "running" "$elapsed"
      if [[ "$post_ready_wait" =~ ^[0-9]+$ && "$post_ready_wait" -gt 0 ]]; then
        cb_step_countdown_sleep_seconds "$post_ready_wait" "${label} 서비스 안정화"
      fi
      unset CEPH_MGMT_LAST_DAEMON_POLL_STATUS CEPH_MGMT_EVENT_FATAL_MSG 2>/dev/null || true
      return 0
    fi

    if (( i >= _events_min )) && event_fatal_msg=$(_ceph_mgmt_service_events_check_fatal "$service_name"); then
      export CEPH_MGMT_EVENT_FATAL_MSG="$event_fatal_msg"
      export CEPH_MGMT_LAST_DAEMON_POLL_STATUS="ERROR (events)"
      export CEPH_MGMT_RUNNING_POLL_MAX_SEC="$elapsed"
      _rem=$((max_sec - elapsed))
      (( _rem < 0 )) && _rem=0
      cb_step_poll_progress_maybe_emit "$_rem" "ERROR (events)" "$elapsed"
      return 1
    fi

    _rem=$((max_sec - elapsed))
    (( _rem < 0 )) && _rem=0
    cb_step_poll_progress_maybe_emit "$_rem" "$display_st" "$elapsed"

    if (( i < max_attempts )); then
      sleep "$interval"
      elapsed=$((elapsed + interval))
    fi
  done

  export CEPH_MGMT_LAST_DAEMON_POLL_STATUS="${display_st:-?}"
  export CEPH_MGMT_RUNNING_POLL_MAX_SEC="$max_sec"
  return 1
}

# ceph_create_management_new.sh 호환 alias
wait_cluster_service_daemons_running() {
  _ceph_mgmt_wait_service_daemons_running "$@"
}

# running 대기 실패 시 summary 하단 안내
_print_mgmt_daemon_port_conflict_hint() {
  echo ""
  echo "   ⚠️ 서비스 생성은 완료되었으나 데몬 기동에 실패했습니다."
  echo "   위의 오류 정보(Detail)를 확인하고, 배치 호스트 상태 및 서비스 구성을 점검해 주세요."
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
    local resp rc msg _event_detail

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

    if ! _ceph_mgmt_wait_service_daemons_running "$svc_name" \
        "${CEPH_MGMT_RUNNING_WAIT_MAX:-72}" \
        "${CEPH_MGMT_POST_READY_WAIT_SEC:-0}" \
        "$wait_label"; then
      mgmt_running_wait_failed=1
      if [[ -n "${CEPH_MGMT_EVENT_FATAL_MSG:-}" ]]; then
        _event_detail=$(_ceph_mgmt_event_fail_detail "$CEPH_MGMT_EVENT_FATAL_MSG")
        cb_step_fail_reason_here \
          "${wait_label} service failed to reach running state" \
          "Name" "$svc_name" \
          "Detail" "$_event_detail"
      else
        cb_step_fail_validate_here \
          "${wait_label} 서비스 running 미확인 (최종: ${CEPH_MGMT_LAST_DAEMON_POLL_STATUS:-?}, ${CEPH_MGMT_RUNNING_POLL_MAX_SEC:-?}초 타임아웃)"
      fi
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

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_CREATE_TITLE_SERVICE" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  if [[ "$mgmt_running_wait_failed" -eq 1 ]]; then
    _print_mgmt_daemon_port_conflict_hint
  fi
  if declare -F ceph_tc_report_finish >/dev/null 2>&1; then
    ceph_tc_report_finish
  fi
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_service_resources"
fi
