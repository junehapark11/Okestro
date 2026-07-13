#!/bin/bash
# Cluster 리소스 삭제 (Erasure Pool → EC Profile → Replicated Pool)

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

CEPH_DELETE_TITLE_CLUSTER="${CEPH_DELETE_TITLE_CLUSTER:-Cluster 기본 리소스 삭제}"

# Pool·EC Profile DELETE URL (kind: pool | ec-profile)
_ceph_cluster_delete_url() {
  local name="$1" kind="$2"
  if [[ "$kind" == "ec-profile" ]]; then
    printf '%s' "$DOMAIN/cluster/pool/ec-profile/${name}?provider=$PROVIDER_ID"
  else
    printf '%s' "$DOMAIN/cluster/pool/${name}?provider=$PROVIDER_ID"
  fi
}

# ids 1건 DELETE → absent 확인 → ids 제거
_ceph_cluster_delete_one() {
  local var_name="${1:?var}" url_kind="${2:?kind}"
  local name="${!var_name:-}" list_url check_fn

  if [[ "$url_kind" == "ec-profile" ]]; then
    list_url="$DOMAIN/cluster/pool/ui-info/erasure-code-profile?provider=$PROVIDER_ID"
    check_fn=ceph_json_ui_info_name_in_list_response
    CEPH_DELETE_ONE_VERIFY_MSG="EC Profile이 목록에서 제거 확인됨"
  else
    list_url="$DOMAIN/cluster/pool?provider=$PROVIDER_ID"
    check_fn=ceph_json_pool_name_in_list_response
    CEPH_DELETE_ONE_VERIFY_MSG="Pool이 목록에서 제거 확인됨"
  fi

  _ceph_delete_one "$var_name" \
    "$(_ceph_cluster_delete_url "$name" "$url_kind")" \
    "$list_url" "$check_fn" \
    "$CEPH_IDS_SECTION_MARKER_CLUSTER"
}

# Cluster 삭제 시나리오 (try_step·요약·로그)
delete_cluster_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/delete/ceph_delete_cluster_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  if ! cb_delete_guard_ids_section "Cluster 리소스 삭제" \
      "$CEPH_IDS_SECTION_MARKER_CLUSTER" "Cluster 생성을 먼저 실행하세요." \
      "${CEPH_IDS_FILE:-${IDS_FILE:-}}"; then
    cb_step_log_finish_on_abort
    return 0
  fi

  ceph_step_source_try_step
  if declare -F ceph_tc_report_begin >/dev/null 2>&1; then
    ceph_tc_report_begin cluster-delete || return $?
  fi

  echo "▶ ${CEPH_DELETE_TITLE_CLUSTER} — ceph_delete_cluster.sh"
  ui_divider thick
  echo ""
  cb_ids_print_delete_target_block "Cluster 블록" "$CEPH_IDS_SECTION_MARKER_CLUSTER" \
    "${CEPH_IDS_FILE:-${IDS_FILE:-}}"

  try_step "INT-CEPH-025" "Erasure Pool 삭제" _ceph_cluster_delete_one CLUSTER_ERASURE_POOL_NAME pool
  try_step "INT-CEPH-025" "EC Profile 삭제" _ceph_cluster_delete_one CLUSTER_EC_PROFILE_NAME ec-profile
  try_step "INT-CEPH-025" "Replicated Pool 삭제" _ceph_cluster_delete_one CLUSTER_REPLICATED_POOL_NAME pool

  if declare -F ceph_tc_report_finish >/dev/null 2>&1; then
    ceph_tc_report_finish
  fi
  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_CLUSTER" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call delete_cluster_resources"
fi
