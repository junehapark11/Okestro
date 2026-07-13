#!/bin/bash
# Management 리소스 삭제 (NFS · MDS)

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

CEPH_REPORT_DIR="${CEPH_REPORT_DIR:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/report/product-script/ceph}"
# shellcheck source=/dev/null
[[ -f "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh" ]] && source "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh"

CEPH_DELETE_TITLE_SERVICE="${CEPH_DELETE_TITLE_SERVICE:-Management 리소스 삭제 (NFS, MDS)}"
CEPH_MGMT_DELETE_VERIFY_MAX="${CEPH_MGMT_DELETE_VERIFY_MAX:-36}"
CEPH_MGMT_DELETE_VERIFY_INTERVAL_SEC="${CEPH_MGMT_DELETE_VERIFY_INTERVAL_SEC:-5}"
CEPH_MGMT_DELETE_VERIFY_FAIL_HINT="${CEPH_MGMT_DELETE_VERIFY_FAIL_HINT:-서비스 삭제 작업 진행 여부 및 클러스터 상태를 확인하세요.}"

# 버전별 cluster/service 목록 URL (304: /cluster/service, 305·306: /cluster/service/admin)
_ceph_mgmt_service_list_url() {
  local ver path
  ver="$(_ceph_resolve_solution_version_code "${CEPH_MGMT_SOLUTION_VERSION_CODE:-}")"
  case "$ver" in
    304) path='cluster/service' ;;
    *) path='cluster/service/admin' ;;
  esac
  printf '%s/%s?provider=%s' "$DOMAIN" "$path" "$PROVIDER_ID"
}

# NFS·MDS 서비스 1건 DELETE
_ceph_svc_delete_one() {
  local var_name="${1:?var name}" name="${!1:-}"

  export CEPH_DELETE_VERIFY_MAX="$CEPH_MGMT_DELETE_VERIFY_MAX"
  export CEPH_DELETE_VERIFY_INTERVAL_SEC="$CEPH_MGMT_DELETE_VERIFY_INTERVAL_SEC"
  export CEPH_DELETE_VERIFY_FAIL_HINT="$CEPH_MGMT_DELETE_VERIFY_FAIL_HINT"
  CEPH_DELETE_ONE_VERIFY_MSG="목록에서 서비스 제거 확인됨"
  _ceph_delete_one "$var_name" \
    "$DOMAIN/cluster/service/${name}?provider=$PROVIDER_ID" \
    "$(_ceph_mgmt_service_list_url)" \
    ceph_json_service_name_in_list_response \
    "$CEPH_IDS_SECTION_MARKER_MANAGEMENT"
}

# NFS·MDS 삭제 시나리오 (MDS → NFS)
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

  echo "▶ ${CEPH_DELETE_TITLE_SERVICE} — ceph_delete_management.sh"
  ui_divider thick
  echo ""
  cb_ids_print_delete_target_block "Management 블록" "$CEPH_IDS_SECTION_MARKER_MANAGEMENT" \
    "${CEPH_IDS_FILE:-${IDS_FILE:-}}"

  try_step "INT-CEPH-025" "MDS 서비스 삭제" _ceph_svc_delete_one MGMT_MDS_SERVICE_NAME
  try_step "INT-CEPH-025" "NFS 서비스 삭제" _ceph_svc_delete_one MGMT_NFS_SERVICE_NAME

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
