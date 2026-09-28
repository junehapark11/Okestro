#!/bin/bash
# Contrabass Cinder 리소스 삭제 — ids.contrabass.env · try_step · DELETE 후 단건 GET 확인

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_CONFIG_DIR:-${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config}/ids/ids.contrabass.env"
CB_DELETE_TITLE_CINDER="Cinder 리소스 삭제"

if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$CB_COMMON_DIR/cb_common.sh"
fi
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$CB_COMMON_DIR/cb_step_common.sh"
# shellcheck source=/dev/null
source "$CB_COMMON_DIR/cb_step_report.inc.sh"
source "$CB_COMMON_DIR/cb_delete_verify.inc.sh"

CB_REPORT_DIR="${AU_RUNTIME_ROOT:-$(cd "$_ROOT/../.." && pwd)}/report/hooks/contrabass"
# shellcheck source=/dev/null
[[ -f "$CB_REPORT_DIR/cb_tc_report_hooks.sh" ]] && source "$CB_REPORT_DIR/cb_tc_report_hooks.sh"

# 삭제 결과 Name·ID 쌍; $2·$3 값·$4·$5 라벨(기본 Name·ID).
_cb_cinder_deleted_resource_line() {
  local _v1="${2:-}" _v2="${3:-}"
  local _l1="${4:-Name}"
  local _l2="${5:-ID}"
  if [[ -n "$_v1" && "$_v1" != "null" ]]; then
    cb_delete_result_pair "$_l1" "$_v1"
  fi
  if [[ -n "$_v2" && "$_v2" != "null" && "$_v2" != "${_v1:-}" ]]; then
    cb_delete_result_pair "$_l2" "$_v2"
  fi
}

# ids 정리 헬퍼
_cinder_del_clear_ids() {
  (($# > 0)) || return 0
  cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_CINDER}" "$@"
}

# 배치 DELETE → 단건 GET absent → PASS → ids 제거
# $1=id $2=name $3=skip_var $4=delete_url $5=delete_json $6=get_url $7=max_sec $8..=id_vars
_cinder_del_batch_verify() {
  local id="$1" name="${2:-}" skip_var="$3"
  local del_url="$4" del_data="$5" get_url="$6"
  local max_sec="${7:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-30}}"
  shift 7
  local -a id_vars=("$@")

  if [[ -z "$id" || "$id" == "null" ]]; then
    cb_step_skip_missing_id_here "$skip_var"
    return 0
  fi

  CB_DELETE_RESOURCE_LINE_FN() { _cb_cinder_deleted_resource_line "" "$name" "$id" "Name" "ID"; }
  if ! _cb_delete_batch_and_verify_by_id "$del_url" "$del_data" "$get_url" "$max_sec" "$name"; then
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 1
  fi
  _cinder_del_clear_ids "${id_vars[@]}"
  return 0
}

# compute 서버 배치 DELETE + 단건 GET 확인
_cinder_del_compute_server() {
  local id="$1" name="${2:-}" skip_var="$3"
  shift 3
  local -a id_vars=("$@")
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  local get_url="$DOMAIN/compute/servers/$id"
  local max_sec="${CB_DELETE_VERIFY_MAX_SEC_ASYNC:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-300}}"

  _cinder_del_batch_verify "$id" "$name" "$skip_var" "$url" "$data" "$get_url" "$max_sec" "${id_vars[@]}"
}

# CB_DELETE_ABSENT_IF_NO_ID / FAIL_HINT 임시 설정 후 복원
_cinder_del_with_absent_env() {
  local _prev_absent="${CB_DELETE_ABSENT_IF_NO_ID:-}"
  local _prev_hint="${CB_DELETE_VERIFY_FAIL_HINT:-}"
  local _hint="$1"
  shift
  export CB_DELETE_ABSENT_IF_NO_ID=1
  export CB_DELETE_VERIFY_FAIL_HINT="$_hint"
  "$@"
  local rc=$?
  [[ -n "$_prev_absent" ]] && export CB_DELETE_ABSENT_IF_NO_ID="$_prev_absent" || unset CB_DELETE_ABSENT_IF_NO_ID
  [[ -n "$_prev_hint" ]] && export CB_DELETE_VERIFY_FAIL_HINT="$_prev_hint" || unset CB_DELETE_VERIFY_FAIL_HINT
  return "$rc"
}

# 볼륨 available 대기 → DELETE → 단건 GET 확인 (max 600s)
_cinder_del_volume_after_available() {
  local vid="$1" name="${2:-}" skip_var="$3"
  shift 3
  local -a id_vars=("$@")
  local url data get_url max_sec

  if [[ -z "$vid" || "$vid" == "null" ]]; then
    cb_step_skip_missing_id_here "$skip_var"
    return 0
  fi
  if ! cb_step_wait_volume_for_delete "$vid" "${CB_IDS_SECTION_MARKER_CINDER}" "$name" "${id_vars[@]}"; then
    return 1
  fi
  [[ "${CB_TRY_STEP_IS_SKIP:-}" == "1" ]] && return 0

  url="$DOMAIN/block-storage/volumes"
  data="{\"volumeIds\":[\"$vid\"]}"
  get_url="$DOMAIN/block-storage/volumes/$vid"
  max_sec="${TIMEOUT_VOLUME_ACTIVE:-600}"

  _cinder_del_with_absent_env \
    "볼륨 DELETE 후에도 리소스가 남아 볼륨 타입 삭제에 영향을 줄 수 있습니다." \
    _cinder_del_batch_verify "$vid" "$name" "$skip_var" \
    "$url" "$data" "$get_url" "$max_sec" "${id_vars[@]}"
}

# 스냅샷 배치 DELETE + 단건 GET 확인 (max 600s). $4=delete JSON(선택)
_cinder_del_snapshot() {
  local sid="$1" name="${2:-}" skip_var="$3"
  local data="${4:-}"
  shift 3
  [[ -n "$data" && "$data" == "{"* ]] && shift || data="{\"snapshotIds\":[\"$sid\"]}"
  local -a id_vars=("$@")
  local url="$DOMAIN/block-storage/volumes/snapshots"
  local get_url="$DOMAIN/block-storage/volumes/snapshots/$sid"
  local max_sec="${TIMEOUT_SNAP_ACTIVE:-600}"

  _cinder_del_with_absent_env \
    "스냅샷 DELETE API는 성공했으나 포털/API에 스냅샷이 남아 있습니다." \
    _cinder_del_batch_verify "$sid" "$name" "$skip_var" \
    "$url" "$data" "$get_url" "$max_sec" "${id_vars[@]}"
}

# 1. INT-CON-057 — 볼륨 업로드 이미지 인스턴스 삭제
del_cinder_vol_upload_image_instance() {
  _cinder_del_compute_server \
    "${CINDER_INSTANCE_FROM_VOL_IMAGE_ID:-}" "${CINDER_INSTANCE_FROM_VOL_IMAGE_NAME:-}" \
    "CINDER_INSTANCE_FROM_VOL_IMAGE_ID" \
    CINDER_INSTANCE_FROM_VOL_IMAGE_ID CINDER_INSTANCE_FROM_VOL_IMAGE_NAME
}

# 2. INT-CON-057 — OS 이미지 기반 볼륨 삭제
del_cinder_os_image_volume() {
  _cinder_del_volume_after_available \
    "${CINDER_OS_IMAGE_VOLUME_ID:-}" "${CINDER_OS_IMAGE_VOLUME_NAME:-}" \
    "CINDER_OS_IMAGE_VOLUME_ID" \
    CINDER_OS_IMAGE_VOLUME_ID CINDER_OS_IMAGE_VOLUME_NAME
}

# 3. INT-CON-057 — 볼륨에서 생성한 커스텀 이미지 삭제
del_cinder_volume_upload_image() {
  local id="${CINDER_VOLUME_UPLOAD_IMAGE_ID:-}"
  local name="${CINDER_VOLUME_UPLOAD_IMAGE_NAME:-}"
  local url="$DOMAIN/compute/images"
  local data="{\"imageIds\":[\"$id\"]}"
  local get_url="$DOMAIN/compute/images/$id"
  local max_sec="${CB_DELETE_VERIFY_MAX_SEC_ASYNC:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-300}}"

  _cinder_del_batch_verify "$id" "$name" "CINDER_VOLUME_UPLOAD_IMAGE_ID" \
    "$url" "$data" "$get_url" "$max_sec" \
    CINDER_VOLUME_UPLOAD_IMAGE_ID CINDER_VOLUME_UPLOAD_IMAGE_NAME
}

# 4. INT-CON-057 — Cinder 볼륨 스냅샷 인스턴스 삭제
del_cinder_vol_snap_instance() {
  _cinder_del_compute_server \
    "${CINDER_VOL_SNAP_INSTANCE_ID:-}" "${CINDER_VOL_SNAP_INSTANCE_NAME:-}" \
    "CINDER_VOL_SNAP_INSTANCE_ID" \
    CINDER_VOL_SNAP_INSTANCE_ID CINDER_VOL_SNAP_INSTANCE_NAME
}

# 5. INT-CON-057 — Cinder 볼륨 스냅샷 삭제
del_cinder_volume_snapshot() {
  _cinder_del_snapshot \
    "${CINDER_VOLUME_SNAPSHOT_ID:-}" "${CINDER_VOLUME_SNAPSHOT_NAME:-}" \
    "CINDER_VOLUME_SNAPSHOT_ID" \
    CINDER_VOLUME_SNAPSHOT_ID CINDER_VOLUME_SNAPSHOT_NAME
}

# 6. INT-CON-057 — QoS 인스턴스 삭제
del_cinder_qos_instance() {
  _cinder_del_compute_server \
    "${QOS_INSTANCE_ID:-}" "${QOS_INSTANCE_NAME:-}" \
    "QOS_INSTANCE_ID" \
    QOS_INSTANCE_ID QOS_INSTANCE_NAME
}

# 7. INT-CON-057 — Cinder 인스턴스 2 삭제
del_cinder_instance2() {
  _cinder_del_compute_server \
    "${CINDER_INSTANCE_ID2:-}" "${CINDER_INSTANCE_NAME2:-}" \
    "CINDER_INSTANCE_ID2" \
    CINDER_INSTANCE_ID2 CINDER_INSTANCE_NAME2
}

# 8. INT-CON-057 — Cinder 인스턴스 1 삭제
del_cinder_instance1() {
  _cinder_del_compute_server \
    "${CINDER_INSTANCE_ID1:-}" "${CINDER_INSTANCE_NAME1:-}" \
    "CINDER_INSTANCE_ID1" \
    CINDER_INSTANCE_ID1 CINDER_INSTANCE_NAME1
}

# 9. INT-CON-057 — Cinder 인스턴스 (스냅샷용) 삭제
del_cinder_snap_dhcp_instance() {
  _cinder_del_compute_server \
    "${CINDER_INSTANCE_ID:-}" "${CINDER_INSTANCE_NAME:-}" \
    "CINDER_INSTANCE_ID" \
    CINDER_INSTANCE_ID CINDER_INSTANCE_NAME CINDER_VOLUME_ID
}

# 10. INT-CON-057 — Cinder 인스턴스용 볼륨 1 삭제
del_cinder_volume1() {
  _cinder_del_volume_after_available \
    "${CINDER_VOLUME1_ID:-}" "${CINDER_VOLUME1_NAME:-}" \
    "CINDER_VOLUME1_ID" \
    CINDER_VOLUME1_ID CINDER_VOLUME1_NAME
}

# 11. INT-CON-057 — Cinder 인스턴스용 볼륨 2 삭제
del_cinder_volume2() {
  _cinder_del_volume_after_available \
    "${CINDER_VOLUME2_ID:-}" "${CINDER_VOLUME2_NAME:-}" \
    "CINDER_VOLUME2_ID" \
    CINDER_VOLUME2_ID CINDER_VOLUME2_NAME
}

# 12. INT-CON-057 — QoS 볼륨 삭제
del_cinder_qos_volume() {
  _cinder_del_volume_after_available \
    "${QOS_VOLUME_ID:-}" "${QOS_VOLUME_NAME:-}" \
    "QOS_VOLUME_ID" \
    QOS_VOLUME_ID QOS_VOLUME_NAME
}

# 13. INT-CON-057 — 공유 볼륨 (멀티어태치) 삭제
del_cinder_shared_volume() {
  _cinder_del_volume_after_available \
    "${SHARED_VOLUME_FOR_INSTANCES_ID:-}" "${SHARED_VOLUME_FOR_INSTANCES_NAME:-}" \
    "SHARED_VOLUME_FOR_INSTANCES_ID" \
    SHARED_VOLUME_FOR_INSTANCES_ID SHARED_VOLUME_FOR_INSTANCES_NAME
}

# 14. INT-CON-057 — 스냅샷으로 생성한 볼륨 (빈볼륨 시나리오) 삭제
del_cinder_volume_from_empty_snapshot() {
  _cinder_del_volume_after_available \
    "${CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID:-}" "${CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_NAME:-}" \
    "CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID" \
    CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_NAME
}

# 15. INT-CON-057 — 빈 볼륨 스냅샷 (빈볼륨 시나리오) 삭제
del_cinder_empty_vol_snapshot() {
  local sid="${CINDER_EMPTY_VOL_SNAPSHOT_ID:-}"
  _cinder_del_snapshot \
    "$sid" "${CINDER_EMPTY_VOL_SNAPSHOT_NAME:-}" \
    "CINDER_EMPTY_VOL_SNAPSHOT_ID" \
    "{\"snapshotIds\":[\"$sid\"],\"projectId\":\"$PROJECT_ID\"}" \
    CINDER_EMPTY_VOL_SNAPSHOT_ID CINDER_EMPTY_VOL_SNAPSHOT_NAME
}

# 16. INT-CON-057 — 빈 볼륨 (빈볼륨 시나리오) 삭제
del_cinder_empty_volume() {
  _cinder_del_volume_after_available \
    "${CINDER_EMPTY_VOLUME_ID:-}" "${CINDER_EMPTY_VOLUME_NAME:-}" \
    "CINDER_EMPTY_VOLUME_ID" \
    CINDER_EMPTY_VOLUME_ID CINDER_EMPTY_VOLUME_NAME
}

# 17. INT-CON-057 — Cinder QoS 볼륨 타입 삭제
del_cinder_qos_volume_type() {
  local tid="${CINDER_QOS_VOLUME_TYPE_ID:-}"
  local name="${CINDER_QOS_VOLUME_TYPE_NAME:-}"
  local url="$DOMAIN/block-storage/volumes/volume-type"
  local data="{\"volumeTypeIds\":[\"$tid\"]}"
  local get_url="$DOMAIN/block-storage/volumes/volume-type/$tid"
  local max_sec="${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}"

  _cinder_del_batch_verify "$tid" "$name" "CINDER_QOS_VOLUME_TYPE_ID" \
    "$url" "$data" "$get_url" "$max_sec" \
    CINDER_QOS_VOLUME_TYPE_ID CINDER_QOS_VOLUME_TYPE_NAME
}

# 18. INT-CON-057 — Cinder 공유 가능 볼륨 타입 삭제
del_cinder_shared_volume_type() {
  local tid="${CINDER_VOLUME_TYPE_ID:-}"
  local name="${CINDER_VOLUME_TYPE_NAME:-}"
  local url="$DOMAIN/block-storage/volumes/volume-type"
  local data="{\"volumeTypeIds\":[\"$tid\"]}"
  local get_url="$DOMAIN/block-storage/volumes/volume-type/$tid"
  local max_sec="${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}"

  _cinder_del_batch_verify "$tid" "$name" "CINDER_VOLUME_TYPE_ID" \
    "$url" "$data" "$get_url" "$max_sec" \
    CINDER_VOLUME_TYPE_ID CINDER_VOLUME_TYPE_NAME
}

# 19. INT-CON-057 — Cinder 볼륨 QoS 삭제
del_cinder_volume_qos() {
  local qid="${CINDER_QOS_ID:-}"
  local name="${CINDER_QOS_NAME:-}"
  local url="$DOMAIN/block-storage/volumes/volume-type-qos"
  local data="{\"qosIds\":[\"$qid\"]}"
  local get_url="$DOMAIN/block-storage/volumes/volume-type-qos/$qid"
  local max_sec="${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}"

  _cinder_del_batch_verify "$qid" "$name" "CINDER_QOS_ID" \
    "$url" "$data" "$get_url" "$max_sec" \
    CINDER_QOS_ID CINDER_QOS_NAME
}

delete_cinder_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_cinder_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_try_step.inc.sh"

  if ! cb_delete_guard_ids_section "$CB_DELETE_TITLE_CINDER" \
      "${CB_IDS_SECTION_MARKER_CINDER}" "Cinder 생성을 먼저 실행하세요." "$IDS_FILE"; then
    cb_step_log_finish_on_abort
    return 0
  fi

  echo "▶ ${CB_BATCH_DELETE_RESOURCES:+[배치] }Cinder 리소스 삭제 실행 중 — cb_delete_cinder.sh"
  ui_divider thick
  echo ""
  cb_ids_print_delete_target_block "Cinder 블록" "${CB_IDS_SECTION_MARKER_CINDER}" "$IDS_FILE"

  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin cinder-delete || return $?
  fi

  export CB_DELETE_VERIFY_FAIL_HINT="${CB_DELETE_VERIFY_FAIL_HINT:-삭제 반영이 지연될 수 있습니다. 포털에서 리소스 상태를 확인하세요.}"

  try_step "INT-CON-057" "볼륨 업로드 이미지 인스턴스 삭제" del_cinder_vol_upload_image_instance
  try_step "INT-CON-057" "OS 이미지 기반 볼륨 삭제" del_cinder_os_image_volume
  try_step "INT-CON-057" "볼륨에서 생성한 커스텀 이미지 삭제" del_cinder_volume_upload_image
  try_step "INT-CON-057" "Cinder 볼륨 스냅샷 인스턴스 삭제" del_cinder_vol_snap_instance
  try_step "INT-CON-057" "Cinder 볼륨 스냅샷 삭제" del_cinder_volume_snapshot
  try_step "INT-CON-057" "QoS 인스턴스 삭제" del_cinder_qos_instance
  try_step "INT-CON-057" "Cinder 인스턴스 2 삭제" del_cinder_instance2
  try_step "INT-CON-057" "Cinder 인스턴스 1 삭제" del_cinder_instance1
  try_step "INT-CON-057" "Cinder 인스턴스 (기존) 삭제" del_cinder_snap_dhcp_instance
  try_step "INT-CON-057" "Cinder 인스턴스용 볼륨 1 삭제" del_cinder_volume1
  try_step "INT-CON-057" "Cinder 인스턴스용 볼륨 2 삭제" del_cinder_volume2
  try_step "INT-CON-057" "QoS 볼륨 삭제" del_cinder_qos_volume
  try_step "INT-CON-057" "공유 가능 볼륨 (인스턴스 연결용) 삭제" del_cinder_shared_volume

  try_step "INT-CON-057" "스냅샷으로 생성한 볼륨 (빈볼륨 시나리오) 삭제" del_cinder_volume_from_empty_snapshot
  try_step "INT-CON-057" "빈 볼륨 스냅샷 (빈볼륨 시나리오) 삭제" del_cinder_empty_vol_snapshot
  try_step "INT-CON-057" "빈 볼륨 (빈볼륨 시나리오) 삭제" del_cinder_empty_volume
  try_step "INT-CON-057" "Cinder QoS 볼륨 타입 삭제" del_cinder_qos_volume_type
  try_step "INT-CON-057" "Cinder 공유 가능 볼륨 타입 삭제" del_cinder_shared_volume_type
  try_step "INT-CON-057" "Cinder 볼륨 QoS 삭제" del_cinder_volume_qos

  cb_ids_cleanup_latest_section_if_empty "$IDS_FILE" "${CB_IDS_SECTION_MARKER_CINDER}"

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_CINDER" "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"

  if [[ $fail -eq 0 ]]; then
    return 0
  fi
  return 1
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_cinder_resources
fi
