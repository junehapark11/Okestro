#!/bin/bash
# CEPH (SDS+) Management 삭제 — NFS·MDS (DELETE, daemons 폴링)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CEPH_SCRIPT_ROOT="${CEPH_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CEPH_ROOT="${CEPH_ROOT:-$(dirname "$(dirname "$CEPH_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CEPH_ROOT/scripts/common}"

if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  # shellcheck source=/dev/null
  source "$CEPH_SCRIPT_ROOT/core/ceph_common.sh"
fi
if ! declare -f cb_step_safe_curl_into &>/dev/null; then
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_step_report.inc.sh"
fi

# TC 리포트 훅 (report/product-script/ceph) — 미존재 시 조용히 생략
CEPH_REPORT_DIR="${CEPH_REPORT_DIR:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/report/product-script/ceph}"
# shellcheck source=/dev/null
[[ -f "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh" ]] && source "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh"

CEPH_DELETE_TITLE_SERVICE="${CEPH_DELETE_TITLE_SERVICE:-Management 리소스 삭제 (NFS, MDS)}"

# GET /cluster/service/{name}/daemons
_ceph_mgmt_delete_fetch_daemons() {
  local service_name="$1"
  local resp=""

  ceph_http_prepare
  if ! cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" \
    -X GET "$DOMAIN/cluster/service/${service_name}/daemons?provider=$PROVIDER_ID"; then
    return 1
  fi
  printf '%s' "$resp"
}

# daemons 배열에서 daemonName 개수 (jq 공통)
_ceph_mgmt_delete_daemon_name_count() {
  local resp="$1"
  "$JQ_CMD" -r '
    [(.data // empty)
      | if type == "array" then .
        elif type == "object" then (.daemons // .items // [])
        else [] end
      | .[]
      | (.daemonName // empty)
      | select(. != "" and . != null)
    ] | length
  ' <<< "$resp" 2>/dev/null
}

# daemons 응답 → 0=daemonName 없음(삭제 완료), 1=데몬 있음, 2=조회 불가
_ceph_mgmt_delete_daemons_gone_check() {
  local resp="$1" http="${2:-?}"
  local count

  if _cb_step_response_is_resource_not_found "$http" "$resp"; then
    return 0
  fi
  [[ -n "$resp" && "$http" =~ ^2 ]] || return 2

  count=$(_ceph_mgmt_delete_daemon_name_count "$resp")
  [[ "${count:-0}" -eq 0 ]] && return 0
  return 1
}

# 삭제 폴링 UI ($3=gone_check 결과 0|1|2, 생략 시 재판정)
_ceph_mgmt_delete_daemon_poll_display() {
  local resp="$1" http="${2:-?}" gone_rc="${3:-}"
  local count st

  if [[ -z "$gone_rc" ]]; then
    _ceph_mgmt_delete_daemons_gone_check "$resp" "$http"
    gone_rc=$?
  fi
  if [[ $gone_rc -eq 0 ]]; then
    printf '%s' 'GONE'
    return 0
  fi
  if [[ $gone_rc -eq 2 ]]; then
    if [[ -z "$resp" ]]; then
      if [[ "$http" == "?" || -z "$http" || "$http" == "0" ]]; then
        printf '%s' 'daemons 조회 실패'
      else
        printf 'daemons 조회 실패 (HTTP %s)' "$http"
      fi
    else
      printf '%s' 'unknown'
    fi
    return 0
  fi

  count=$(_ceph_mgmt_delete_daemon_name_count "$resp")
  st=$("$JQ_CMD" -r '
    (.data // empty)
    | if type == "array" then .
      elif type == "object" then (.daemons // .items // [])
      else [] end
    | .[]
    | (.statusDesc // .status // .daemon_status // .state // empty)
    | select(. != "" and . != null)
    | ascii_downcase
  ' <<< "$resp" 2>/dev/null | head -n1)
  st=$(echo "${st:-unknown}" | tr '[:lower:]' '[:upper:]')
  printf '%s (%s)' "$st" "${count:-?}"
}

# DELETE 후 daemons API 폴링 — daemonName 없을 때까지 (404·빈 data = 완료)
_ceph_mgmt_poll_until_daemons_gone() {
  local service_name="$1" resource_title="$2"
  local -i max="${CEPH_DELETE_VERIFY_MAX:-${CEPH_CLUSTER_DELETE_VERIFY_MAX:-60}}"
  local -i interval="${CEPH_DELETE_VERIFY_INTERVAL_SEC:-${CEPH_CLUSTER_DELETE_VERIFY_INTERVAL_SEC:-5}}"
  local -i max_sec=$((max * interval))
  local -i i elapsed=0 _rem gone_rc
  local resp http display_st poll_title

  poll_title="${resource_title} 삭제 반영 확인"
  cb_step_poll_progress_init

  for ((i = 1; i <= max; i++)); do
    resp=""
    http="?"
    export CB_STEP_SERVER_POLL_QUIET=1
    resp=$(_ceph_mgmt_delete_fetch_daemons "$service_name") || resp=""
    http="${SAFE_CURL_HTTP_CODE:-?}"
    unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true

    _ceph_mgmt_delete_daemons_gone_check "$resp" "$http"
    gone_rc=$?
    if [[ $gone_rc -eq 0 ]]; then
      if (( i == 1 )); then
        cb_step_pass_here
        return 0
      fi
      _cb_step_emit_poll_target_reached "deleted" "$elapsed"
      cb_step_pass_here
      return 0
    fi

    if (( i == 1 )); then
      _cb_step_poll_print_header 0 "$poll_title" "$max_sec" "$interval" "$service_name"
    fi

    display_st=$(_ceph_mgmt_delete_daemon_poll_display "$resp" "$http" "$gone_rc")
    _rem=$((max_sec - elapsed))
    (( _rem < 0 )) && _rem=0
    cb_step_poll_progress_maybe_emit "$_rem" "$display_st" "$elapsed"

    if (( i < max )); then
      sleep "$interval"
      elapsed=$((elapsed + interval))
    fi
  done

  cb_step_fail_validate_here \
    "${resource_title} 데몬 제거 미확인 (최종: ${display_st:-?}, ${max_sec}초 타임아웃)"
  return 1
}

# NFS·MDS 삭제 시나리오 (try_step 2단계, Create 역순 MDS→NFS)
delete_service_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/delete/ceph_delete_management_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  if ! cb_delete_guard_ids_section "Management 리소스 삭제" \
      "$CEPH_IDS_SECTION_MARKER_MANAGEMENT" "Management 생성을 먼저 실행하세요." \
      "${CEPH_IDS_FILE:-${IDS_FILE:-}}"; then
    cb_step_log_finish_on_abort
    return 0
  fi

  ceph_step_source_try_step
  if declare -F ceph_tc_report_begin >/dev/null 2>&1; then
    ceph_tc_report_begin management-delete || return $?
  fi

  # DELETE 1건 + daemons 폴링 ($1=ids 변수명 MGMT_*_SERVICE_NAME)
  _ceph_svc_delete_one() {
    local var_name="${1:?var name}"
    local resp rc msg svc_name http
    local resource_title="${CB_TRY_STEP_TITLE:-리소스}"
    local _nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"
    local -i _w="${CB_STEP_DELETE_LABEL_WIDTH:-${CB_STEP_RESULT_LABEL_WIDTH:-20}}"
    local _k _v _i

    resource_title="${resource_title%" 삭제"}"

    _nf_restore() {
      [[ -n "$_nf_prev" ]] && export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP="$_nf_prev" || unset CB_DELETE_TREAT_NOT_FOUND_AS_SKIP
      unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    }

    _ids_clear_var() {
      ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_MANAGEMENT" "$var_name"
      printf -v "$var_name" ''
    }

    _skip_not_found() {
      _nf_restore
      _ids_clear_var
      return 0
    }

    _emit_delete_result() {
      _CB_DELETE_RESULT_PAIRS=("HTTP" "$http" "returnCode" "$rc")
      cb_delete_result_pair "Name" "$svc_name"
      echo "${CB_STEP_DELETE_RESULT_BLOCK_TITLE:-📄 삭제 결과}"
      for ((_i = 0; _i < ${#_CB_DELETE_RESULT_PAIRS[@]}; _i += 2)); do
        _k="${_CB_DELETE_RESULT_PAIRS[_i]}"
        _v="${_CB_DELETE_RESULT_PAIRS[_i + 1]}"
        printf '   %-*s : %s\n' "$_w" "$_k" "$_v"
      done
      echo ""
    }

    svc_name="${!var_name:-}"
    if [[ -z "$svc_name" || "$svc_name" == "null" ]]; then
      cb_step_skip_missing_id_here "$var_name"
      return 0
    fi

    export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP=1

    if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" \
      -X DELETE "$DOMAIN/cluster/service/${svc_name}?provider=$PROVIDER_ID"; then
      if _cb_delete_skip_if_resource_not_found "${SAFE_CURL_HTTP_CODE:-?}" "$resp"; then
        _skip_not_found
        return 0
      fi
      cb_step_fail_after_safe_curl "$resp"
      _nf_restore
      return 1
    fi

    http="${SAFE_CURL_HTTP_CODE:-?}"
    if _cb_step_response_is_resource_not_found "$http" "$resp" \
      && _cb_delete_skip_if_resource_not_found "$http" "$resp"; then
      _skip_not_found
      return 0
    fi

    if [[ "$http" == "204" && -z "$resp" ]]; then
      rc=204
    else
      rc=$(safe_jq '.returnCode // .status // empty' "$resp")
      msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
      [[ "$msg" == "null" ]] && msg=""
      if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc" && [[ "$msg" != "COMMON_OK" ]]; then
        cb_step_fail_return_code "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "$http" "$rc" "$msg"
        _nf_restore
        return 1
      fi
      [[ -z "$rc" ]] && rc=200
    fi

    _nf_restore
    _emit_delete_result

    if ! _ceph_mgmt_poll_until_daemons_gone "$svc_name" "$resource_title"; then
      return 1
    fi

    _ids_clear_var
    return 0
  }

  echo "▶ ${CEPH_DELETE_TITLE_SERVICE} — ceph_delete_management.sh"
  ui_divider thick
  echo ""
  cb_ids_print_delete_target_block "Management 블록" "$CEPH_IDS_SECTION_MARKER_MANAGEMENT" \
    "${CEPH_IDS_FILE:-${IDS_FILE:-}}"

  try_step "INT-CEPH-025" "[관리] 서비스 조회 및 관리 - MDS 서비스 삭제" _ceph_svc_delete_one MGMT_MDS_SERVICE_NAME
  try_step "INT-CEPH-025" "[관리] 서비스 조회 및 관리 - NFS 서비스 삭제" _ceph_svc_delete_one MGMT_NFS_SERVICE_NAME

  if declare -F ceph_tc_report_finish >/dev/null 2>&1; then
    ceph_tc_report_finish
  fi
  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_SERVICE" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call delete_service_resources"
fi
