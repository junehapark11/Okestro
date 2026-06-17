#!/bin/bash
# CEPH (SDS+) cluster service 삭제 — NVMe-oF(조건부), NFS, MDS (/cluster/service)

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

CEPH_DELETE_TITLE_SERVICE="${CEPH_DELETE_TITLE_SERVICE:-Service 리소스 삭제 (NVMe-oF, NFS, MDS)}"

delete_service_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/delete/ceph_delete_service_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  if ! ceph_delete_guard_ids_section "Service 리소스 삭제" \
      "$CEPH_IDS_SECTION_MARKER_MANAGEMENT" "Service 생성을 먼저 실행하세요."; then
    cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_SERVICE" \
      "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
    ceph_step_log_end
    return 0
  fi

  ceph_step_source_try_step

  # NVMe-oF 서비스명 등은 Block 섹션에 기록 (Management guard 이후 merge)
  if _ceph_ids_file_has_sections "${CEPH_IDS_FILE:-${IDS_FILE:-}}"; then
    cb_ids_source_latest_section "${CEPH_IDS_FILE:-${IDS_FILE:-}}" \
      "$CEPH_IDS_SECTION_MARKER_BLOCK" 2>/dev/null || true
  fi

  _ceph_svc_delete_nvmeof() {
    local resp rc msg svc_name http
    local _nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"
    local -a _nvme_clear_vars=(
      BLOCK_NVME_SERVICE_NAME
      BLOCK_NVME_POOL
      BLOCK_NVME_GROUP
      BLOCK_NVME_GW_GROUP
      BLOCK_NVME_OWNS_SERVICE
      BLOCK_NVME_REUSED
    )

    # Block Delete에서 미삭제 + 스크립트 신규 생성만 (재사용 BLOCK_NVME_REUSED=1 은 삭제 안 함)
    if [[ "${BLOCK_NVME_OWNS_SERVICE:-}" != "1" \
        || -z "${BLOCK_NVME_SERVICE_NAME:-}" \
        || "${BLOCK_NVME_REUSED:-}" == "1" ]]; then
      cb_step_skip_here \
        "Cause" "삭제 대상 NVMe-oF 서비스 없음" \
        "Action" "삭제 생략" \
        "Note" "Block Delete에서 처리됐거나, 재사용한 기존 서비스(BLOCK_NVME_REUSED=1)"
      return 0
    fi

    _nf_restore() {
      [[ -n "$_nf_prev" ]] && export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP="$_nf_prev" || unset CB_DELETE_TREAT_NOT_FOUND_AS_SKIP
      unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    }

    _ids_clear_nvme() {
      ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" "${_nvme_clear_vars[@]}"
      local v
      for v in "${_nvme_clear_vars[@]}"; do
        printf -v "$v" ''
      done
    }

    _skip_not_found() {
      _nf_restore
      _ids_clear_nvme
      return 0
    }

    svc_name="$BLOCK_NVME_SERVICE_NAME"

    export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP=1
    CB_DELETE_RESOURCE_LINE_FN() {
      cb_delete_result_pair "Service Name" "$svc_name"
    }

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
    _cb_delete_invoke_resource_line_then_pass_and_wait \
      "HTTP: $http" "returnCode: $rc" "Service Name: $svc_name"
    _ids_clear_nvme
    return 0
  }

  _ceph_svc_delete_one() {
    local var_name="${1:?var name}"
    local resp rc msg svc_name http
    local _nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"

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

    svc_name="${!var_name:-}"
    if [[ -z "$svc_name" || "$svc_name" == "null" ]]; then
      cb_step_skip_missing_id_here "$var_name"
      return 0
    fi

    export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP=1
    CB_DELETE_RESOURCE_LINE_FN() {
      cb_delete_result_pair "Service Name" "$svc_name"
    }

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
    _cb_delete_invoke_resource_line_then_pass_and_wait \
      "HTTP: $http" "returnCode: $rc" "Service Name: $svc_name"
    _ids_clear_var
    return 0
  }

  echo "▶ ${CEPH_DELETE_TITLE_SERVICE} — ceph_delete_service.sh"
  ui_divider thick
  echo ""

  # NVMe-oF → MDS → NFS (RGW 생성 제거됨 — 포트 충돌 방지)
  try_step "INT-CEPH-001" "NVMe-oF 서비스 삭제" _ceph_svc_delete_nvmeof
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
