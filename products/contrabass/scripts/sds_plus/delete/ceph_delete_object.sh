#!/bin/bash
# Object 리소스 삭제 (Bucket · Role · User)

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
if ! declare -f ceph_object_rgw_user_list_url &>/dev/null; then
  # shellcheck source=/dev/null
  source "$CEPH_SCRIPT_ROOT/create/ceph_create_object.sh"
fi

CEPH_DELETE_TITLE_OBJECT="${CEPH_DELETE_TITLE_OBJECT:-Object 리소스 삭제 (RGW User, Role, Bucket)}"

# Role DELETE URL
ceph_object_rgw_role_delete_url() {
  local role_name="$1"
  printf '%s/rgw/user/role/%s' "$DOMAIN" "$role_name"
}

# DELETE 1건 — _ceph_delete_one 위임
_ceph_object_delete_one() {
  local var_name="${1:?var}" delete_url="$2" list_url="$3" check_fn="$4"
  shift 4
  CEPH_DELETE_ONE_VERIFY_MSG="${_ceph_object_delete_verify_result:-목록에서 제거 확인됨}"
  _ceph_delete_one "$var_name" "$delete_url" "$list_url" "$check_fn" \
    "$CEPH_IDS_SECTION_MARKER_OBJECT" "$@"
}

# RGW Bucket DELETE 및 목록 확인
_ceph_object_delete_bucket() {
  local daemon
  daemon=$(ceph_object_resolve_daemon) || {
    cb_step_fail_validate_here "Message" \
      "OBJECT_DAEMON_NAME이 없고 RGW Gateway를 조회할 수 없어 Bucket을 삭제할 수 없습니다."
    return 1
  }
  CEPH_DELETE_VERIFY_MAX=12 CEPH_DELETE_VERIFY_INTERVAL_SEC=5 \
    _ceph_object_delete_one OBJECT_BUCKET_NAME \
    "$DOMAIN/rgw/bucket/${OBJECT_BUCKET_NAME}?daemonName=${daemon}&purgeObjects=true&provider=${PROVIDER_ID}" \
    "$(ceph_object_rgw_bucket_list_url "$daemon")" \
    ceph_object_json_bucket_in_list_response OBJECT_BUCKET_ID
  local rc=$?
  unset CEPH_DELETE_VERIFY_MAX CEPH_DELETE_VERIFY_INTERVAL_SEC
  return $rc
}

# RGW Role DELETE 및 목록 확인
_ceph_object_delete_role() {
  _ceph_object_delete_verify_result="목록(/rgw/user/roles)에서 Role 제거 확인됨"
  _ceph_object_delete_one OBJECT_ROLE_NAME \
    "$(ceph_object_rgw_role_delete_url "${OBJECT_ROLE_NAME}")" \
    "$(ceph_object_rgw_role_list_url)" ceph_object_json_role_in_list_response
  local rc=$?
  unset _ceph_object_delete_verify_result
  return $rc
}

# RGW User DELETE 및 목록 확인
_ceph_object_delete_user() {
  local daemon
  daemon=$(ceph_object_resolve_daemon) || {
    cb_step_fail_validate_here "Message" \
      "OBJECT_DAEMON_NAME이 없고 RGW Gateway를 조회할 수 없어 User를 삭제할 수 없습니다."
    return 1
  }
  CEPH_DELETE_VERIFY_MAX=12 CEPH_DELETE_VERIFY_INTERVAL_SEC=5 \
    CEPH_DELETE_VERIFY_FAIL_HINT="사용자가 소유한 버킷이 남아 있으면 삭제가 완료되지 않을 수 있습니다." \
    _ceph_object_delete_one OBJECT_USER_UID \
    "$DOMAIN/rgw/user/${OBJECT_USER_UID}?daemonName=${daemon}&provider=${PROVIDER_ID}" \
    "$(ceph_object_rgw_user_list_url "$daemon")" \
    ceph_object_json_user_in_list_response OBJECT_DAEMON_NAME
  local rc=$?
  unset CEPH_DELETE_VERIFY_MAX CEPH_DELETE_VERIFY_INTERVAL_SEC
  return $rc
}

# Object 삭제 시나리오 진입점
delete_object_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/delete/ceph_delete_object_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  if ! cb_delete_guard_ids_section "Object 리소스 삭제" \
      "$CEPH_IDS_SECTION_MARKER_OBJECT" "Object 생성을 먼저 실행하세요." \
      "${CEPH_IDS_FILE:-${IDS_FILE:-}}"; then
    cb_step_log_finish_on_abort
    return 0
  fi

  ceph_step_source_try_step
  export CEPH_DELETE_VERIFY_FAIL_HINT="삭제 반영이 지연될 수 있습니다. 포털에서 리소스 상태를 확인하세요."

  echo "▶ ${CEPH_DELETE_TITLE_OBJECT} — ceph_delete_object.sh"
  ui_divider thick
  echo ""
  cb_ids_print_delete_target_block "Object 블록" "$CEPH_IDS_SECTION_MARKER_OBJECT" \
    "${CEPH_IDS_FILE:-${IDS_FILE:-}}"

  try_step "INT-CEPH-025" "RGW 버킷 삭제" _ceph_object_delete_bucket
  try_step "INT-CEPH-025" "RGW 역할 삭제" _ceph_object_delete_role
  try_step "INT-CEPH-025" "RGW 사용자 삭제" _ceph_object_delete_user

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_OBJECT" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call delete_object_resources"
fi
