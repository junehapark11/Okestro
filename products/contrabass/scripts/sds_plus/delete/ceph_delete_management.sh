#!/bin/bash
# CEPH (SDS+) Management 삭제 — NFS, MDS (/cluster/service, 목록 폴링)
# NVMe-oF는 Block Delete(ceph_delete_block.sh)에서 처리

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

CEPH_DELETE_TITLE_SERVICE="${CEPH_DELETE_TITLE_SERVICE:-Management 리소스 삭제 (NFS, MDS)}"

delete_service_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/delete/ceph_delete_management_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  if ! cb_delete_guard_ids_section "-" "Management 리소스 삭제" \
      "$CEPH_IDS_SECTION_MARKER_MANAGEMENT" "Management 생성을 먼저 실행하세요."; then
    cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_SERVICE" \
      "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
    ceph_step_log_end
    return 0
  fi

  ceph_step_source_try_step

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
      cb_delete_result_pair "Service Name" "$svc_name"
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

    if ! ceph_step_poll_until_absent "$resource_title" "$svc_name" \
        "$DOMAIN/cluster/service?provider=$PROVIDER_ID" \
        ceph_json_service_name_in_list_response; then
      return 1
    fi

    _ids_clear_var
    return 0
  }

  echo "▶ ${CEPH_DELETE_TITLE_SERVICE} — ceph_delete_management.sh"
  ui_divider thick
  echo ""
  cb_ids_print_delete_target_block "Management 블록" "$CEPH_IDS_SECTION_MARKER_MANAGEMENT"

  # Create 역순: MDS → NFS
  try_step "INT-CEPH-001" "MDS 서비스 삭제" _ceph_svc_delete_one MGMT_MDS_SERVICE_NAME
  try_step "INT-CEPH-001" "NFS 서비스 삭제" _ceph_svc_delete_one MGMT_NFS_SERVICE_NAME

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_SERVICE" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call delete_service_resources"
fi
