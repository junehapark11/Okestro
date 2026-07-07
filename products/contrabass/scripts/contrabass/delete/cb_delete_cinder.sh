#!/bin/bash
# Contrabass Cinder 리소스 삭제 — ids.contrabass.env · try_step · _cb_delete_batch_delete

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config/ids/ids.contrabass.env"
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

CB_REPORT_DIR="$(cd "$_ROOT/../.." && pwd)/report/product-script/contrabass"
# shellcheck source=/dev/null
[[ -f "$CB_REPORT_DIR/cb_tc_report_hooks.sh" ]] && source "$CB_REPORT_DIR/cb_tc_report_hooks.sh"

# 삭제 PASS 블록용; $2·$3 값·$4·$5 라벨(기본 Name·ID).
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

# DELETE 요청 후 GET 으로 볼륨 소멸(deleting 종료·404) 확인
wait_volume_gone() {
  local volume_id="$1"
  local max_sec interval max_attempts

  max_sec="${TIMEOUT_VOLUME_ACTIVE:-600}"
  interval="$(_cb_poll_interval_sec)"
  max_attempts="$(_cb_timeout_to_poll_attempts "$max_sec" "$interval")"

  echo "⏳ 볼륨 삭제 완료 확인 중... (최대 ${max_sec}초)"
  local i resp http status vid rc
  for ((i = 1; i <= max_attempts; i++)); do
    sleep "$interval"
    resp=$(curl -s -w $'\n%{http_code}' "${CURL_OPTS[@]}" \
      -X GET "$DOMAIN/block-storage/volumes/$volume_id" 2>/dev/null) || resp=$'\n000'
    http="${resp##*$'\n'}"
    resp="${resp%$'\n'*}"

    if _cb_step_response_is_resource_not_found "$http" "$resp"; then
      echo "   ✔ 볼륨 삭제 완료 확인"
      echo ""
      return 0
    fi

    rc=$(safe_jq '.returnCode // empty' "$resp")
    vid=$(safe_jq '.data.volume.id // .data.id // empty' "$resp")
    status=$(safe_jq '.data.volume.status // empty' "$resp")
    if [[ "$rc" == "404" || "$http" == "404" ]]; then
      echo "   ✔ 볼륨 삭제 완료 확인"
      echo ""
      return 0
    fi
    if [[ -z "$vid" || "$vid" == "null" ]]; then
      echo "   ✔ 볼륨 삭제 완료 확인"
      echo ""
      return 0
    fi
    if [[ "$status" == "deleting" || "$status" == "error_deleting" ]]; then
      continue
    fi
  done
  echo "   ✖ 볼륨 삭제 완료 대기 시간 초과 (마지막 상태: ${status:-?})"
  echo ""
  return 1
}

# DELETE 요청 후 스냅샷이 목록에서 사라질 때까지 폴링
wait_snapshot_gone() {
  local snap_id="$1" resp status confirm
  local max_sec interval max_attempts i _gone=0

  max_sec="${TIMEOUT_SNAP_ACTIVE:-600}"
  interval="$(_cb_poll_interval_sec)"
  max_attempts="$(_cb_timeout_to_poll_attempts "$max_sec" "$interval")"

  echo "⏳ 스냅샷 삭제 완료 확인 중... (최대 ${max_sec}초)"
  for ((i = 1; i <= max_attempts; i++)); do
    sleep "$interval"
    resp=$(curl -s "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots" 2>/dev/null) || true
    status=$(echo "$resp" | $JQ_CMD -r ".data[]? | select(.id == \"$snap_id\") | .status" 2>/dev/null || echo "")
    [[ -z "$status" || "$status" == "null" ]] && \
      status=$(echo "$resp" | $JQ_CMD -r ".data.snapshots[]? | select(.id == \"$snap_id\") | .status" 2>/dev/null || echo "")

    if [[ "$status" == "available" ]]; then
      echo "   ✖ 스냅샷이 삭제되지 않음 (available)"
      echo ""
      return 1
    fi
    if [[ "$status" == "deleting" || "$status" == "error_deleting" ]]; then
      _gone=0
      continue
    fi
    if [[ -z "$status" || "$status" == "null" ]]; then
      ((_gone++))
      if [[ "$_gone" -ge 2 ]]; then
        sleep "$interval"
        resp=$(curl -s "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots" 2>/dev/null) || true
        confirm=$(echo "$resp" | $JQ_CMD -r ".data[]? | select(.id == \"$snap_id\") | .status" 2>/dev/null || echo "")
        [[ -z "$confirm" || "$confirm" == "null" ]] && \
          confirm=$(echo "$resp" | $JQ_CMD -r ".data.snapshots[]? | select(.id == \"$snap_id\") | .status" 2>/dev/null || echo "")
        if [[ -z "$confirm" || "$confirm" == "null" ]]; then
          echo "   ✔ 스냅샷 삭제 완료 확인"
          echo ""
          return 0
        fi
        if [[ "$confirm" == "available" ]]; then
          echo "   ✖ 스냅샷 DELETE 후 available 로 복귀 (삭제 실패)"
          echo ""
          return 1
        fi
        _gone=0
      fi
    fi
  done
  echo "   ✖ 스냅샷 삭제 완료 대기 시간 초과 (마지막 상태: ${status:-?})"
  echo ""
  return 1
}

# compute 서버 배치 DELETE + 성공 시 ids 정리·10초 대기
_cinder_del_compute_server() {
  local id="$1" name="${2:-}" skip_var="$3"
  shift 3
  local -a id_vars=("$@")

  if [[ -z "$id" || "$id" == "null" ]]; then
    cb_step_skip_missing_id_here "$skip_var"
    return 0
  fi

  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_cinder_deleted_resource_line "" "$name" "$id" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    if ((${#id_vars[@]} > 0)); then
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_CINDER}" "${id_vars[@]}"
    fi
    if [[ "${CB_TRY_STEP_IS_SKIP:-}" != "1" ]]; then
      echo -n "⏳ 인스턴스 삭제 대기 중..."
      sleep "${TIMEOUT_DELETE_SETTLE_VM:-10}"
      echo " (${TIMEOUT_DELETE_SETTLE_VM:-10}초 대기 완료)"
    fi
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 볼륨 available 대기 → DELETE → 삭제 완료(deleting 종료) 대기
_cinder_del_volume_after_available() {
  local vid="$1" name="${2:-}" skip_var="$3"
  shift 3
  local -a id_vars=("$@")

  if [[ -z "$vid" || "$vid" == "null" ]]; then
    cb_step_skip_missing_id_here "$skip_var"
    return 0
  fi
  if ! cb_step_wait_volume_for_delete "$vid" "${CB_IDS_SECTION_MARKER_CINDER}" "${id_vars[@]}"; then
    return 1
  fi
  [[ "${CB_TRY_STEP_IS_SKIP:-}" == "1" ]] && return 0

  local url="$DOMAIN/block-storage/volumes"
  local data="{\"volumeIds\":[\"$vid\"]}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_cinder_deleted_resource_line "" "$name" "$vid" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    if [[ "${CB_TRY_STEP_IS_SKIP:-}" != "1" ]]; then
      if ! wait_volume_gone "$vid"; then
        cb_step_fail_reason_here "볼륨 DELETE 후에도 리소스가 남아 볼륨 타입 삭제에 영향을 줄 수 있습니다."
        unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
        return 1
      fi
    fi
    if ((${#id_vars[@]} > 0)); then
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_CINDER}" "${id_vars[@]}"
    fi
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 1. INT-CON-059 — 볼륨 업로드 이미지 인스턴스 삭제
del_cinder_vol_upload_image_instance() {
  _cinder_del_compute_server \
    "${CINDER_INSTANCE_FROM_VOL_IMAGE_ID:-}" "${CINDER_INSTANCE_FROM_VOL_IMAGE_NAME:-}" \
    "CINDER_INSTANCE_FROM_VOL_IMAGE_ID" \
    CINDER_INSTANCE_FROM_VOL_IMAGE_ID CINDER_INSTANCE_FROM_VOL_IMAGE_NAME
}

# 2. INT-CON-059 — 볼륨에서 생성한 커스텀 이미지 삭제
del_cinder_volume_upload_image() {
  local id="${CINDER_VOLUME_UPLOAD_IMAGE_ID:-}"
  if [[ -z "$id" || "$id" == "null" ]]; then
    cb_step_skip_missing_id_here "CINDER_VOLUME_UPLOAD_IMAGE_ID"
    return 0
  fi
  local url="$DOMAIN/compute/images"
  local data="{\"imageIds\":[\"$id\"]}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_cinder_deleted_resource_line "" "${CINDER_VOLUME_UPLOAD_IMAGE_NAME:-}" "$id" "Name" "ID"
  }
  if _cb_delete_batch_delete "$url" "$data"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_CINDER}" \
      CINDER_VOLUME_UPLOAD_IMAGE_ID CINDER_VOLUME_UPLOAD_IMAGE_NAME
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 3. INT-CON-059 — OS 이미지 기반 볼륨 삭제
del_cinder_os_image_volume() {
  _cinder_del_volume_after_available \
    "${CINDER_OS_IMAGE_VOLUME_ID:-}" "${CINDER_OS_IMAGE_VOLUME_NAME:-}" \
    "CINDER_OS_IMAGE_VOLUME_ID" \
    CINDER_OS_IMAGE_VOLUME_ID CINDER_OS_IMAGE_VOLUME_NAME
}

# 4. INT-CON-057 — Cinder 볼륨 스냅샷 인스턴스 삭제
del_cinder_vol_snap_instance() {
  _cinder_del_compute_server \
    "${CINDER_VOL_SNAP_INSTANCE_ID:-}" "${CINDER_VOL_SNAP_INSTANCE_NAME:-}" \
    "CINDER_VOL_SNAP_INSTANCE_ID" \
    CINDER_VOL_SNAP_INSTANCE_ID CINDER_VOL_SNAP_INSTANCE_NAME
}

# 2. INT-CON-057 — Cinder 볼륨 스냅샷 삭제
del_cinder_volume_snapshot() {
  local sid="${CINDER_VOLUME_SNAPSHOT_ID:-}"
  if [[ -z "$sid" || "$sid" == "null" ]]; then
    cb_step_skip_missing_id_here "CINDER_VOLUME_SNAPSHOT_ID"
    return 0
  fi
  local url="$DOMAIN/block-storage/volumes/snapshots"
  local data="{\"snapshotIds\":[\"$sid\"]}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_cinder_deleted_resource_line "" "${CINDER_VOLUME_SNAPSHOT_NAME:-}" "$sid" "Name" "ID"
  }
  if _cb_delete_batch_delete "$url" "$data"; then
    if [[ "${CB_TRY_STEP_IS_SKIP:-}" != "1" ]]; then
      if ! wait_snapshot_gone "$sid"; then
        cb_step_fail_reason_here "스냅샷 DELETE API는 성공했으나 포털/API에 스냅샷이 남아 있습니다."
        unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
        return 1
      fi
    fi
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_CINDER}" CINDER_VOLUME_SNAPSHOT_ID CINDER_VOLUME_SNAPSHOT_NAME
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 3. INT-CON-057 — QoS 인스턴스 삭제
del_cinder_qos_instance() {
  _cinder_del_compute_server \
    "${QOS_INSTANCE_ID:-}" "${QOS_INSTANCE_NAME:-}" \
    "QOS_INSTANCE_ID" \
    QOS_INSTANCE_ID QOS_INSTANCE_NAME
}

# 4. INT-CON-057 — Cinder 인스턴스 2 삭제
del_cinder_instance2() {
  _cinder_del_compute_server \
    "${CINDER_INSTANCE_ID2:-}" "${CINDER_INSTANCE_NAME2:-}" \
    "CINDER_INSTANCE_ID2" \
    CINDER_INSTANCE_ID2 CINDER_INSTANCE_NAME2
}

# 5. INT-CON-057 — Cinder 인스턴스 1 삭제
del_cinder_instance1() {
  _cinder_del_compute_server \
    "${CINDER_INSTANCE_ID1:-}" "${CINDER_INSTANCE_NAME1:-}" \
    "CINDER_INSTANCE_ID1" \
    CINDER_INSTANCE_ID1 CINDER_INSTANCE_NAME1
}

# 6. INT-CON-057 — Cinder 인스턴스 (스냅샷용) 삭제
del_cinder_snap_dhcp_instance() {
  _cinder_del_compute_server \
    "${CINDER_INSTANCE_ID:-}" "${CINDER_INSTANCE_NAME:-}" \
    "CINDER_INSTANCE_ID" \
    CINDER_INSTANCE_ID CINDER_INSTANCE_NAME CINDER_VOLUME_ID
}

# 7. INT-CON-057 — Cinder 인스턴스용 볼륨 1 삭제
del_cinder_volume1() {
  _cinder_del_volume_after_available \
    "${CINDER_VOLUME1_ID:-}" "${CINDER_VOLUME1_NAME:-}" \
    "CINDER_VOLUME1_ID" \
    CINDER_VOLUME1_ID CINDER_VOLUME1_NAME
}

# 8. INT-CON-057 — Cinder 인스턴스용 볼륨 2 삭제
del_cinder_volume2() {
  _cinder_del_volume_after_available \
    "${CINDER_VOLUME2_ID:-}" "${CINDER_VOLUME2_NAME:-}" \
    "CINDER_VOLUME2_ID" \
    CINDER_VOLUME2_ID CINDER_VOLUME2_NAME
}

# 9. INT-CON-057 — QoS 볼륨 삭제
del_cinder_qos_volume() {
  _cinder_del_volume_after_available \
    "${QOS_VOLUME_ID:-}" "${QOS_VOLUME_NAME:-}" \
    "QOS_VOLUME_ID" \
    QOS_VOLUME_ID QOS_VOLUME_NAME
}

# 10. INT-CON-057 — 공유 볼륨 (멀티어태치) 삭제
del_cinder_shared_volume() {
  _cinder_del_volume_after_available \
    "${SHARED_VOLUME_FOR_INSTANCES_ID:-}" "${SHARED_VOLUME_FOR_INSTANCES_NAME:-}" \
    "SHARED_VOLUME_FOR_INSTANCES_ID" \
    SHARED_VOLUME_FOR_INSTANCES_ID SHARED_VOLUME_FOR_INSTANCES_NAME
}

# 11. INT-CON-058 — 스냅샷으로 생성한 볼륨 (빈볼륨 시나리오) 삭제
del_cinder_volume_from_empty_snapshot() {
  _cinder_del_volume_after_available \
    "${CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID:-}" "${CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_NAME:-}" \
    "CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID" \
    CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_NAME
}

# 12. INT-CON-058 — 빈 볼륨 스냅샷 (빈볼륨 시나리오) 삭제
del_cinder_empty_vol_snapshot() {
  local sid="${CINDER_EMPTY_VOL_SNAPSHOT_ID:-}"
  if [[ -z "$sid" || "$sid" == "null" ]]; then
    cb_step_skip_missing_id_here "CINDER_EMPTY_VOL_SNAPSHOT_ID"
    return 0
  fi
  local url="$DOMAIN/block-storage/volumes/snapshots"
  local data="{\"snapshotIds\":[\"$sid\"],\"projectId\":\"$PROJECT_ID\"}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_cinder_deleted_resource_line "" "${CINDER_EMPTY_VOL_SNAPSHOT_NAME:-}" "$sid" "Name" "ID"
  }
  if _cb_delete_batch_delete "$url" "$data"; then
    if [[ "${CB_TRY_STEP_IS_SKIP:-}" != "1" ]]; then
      if ! wait_snapshot_gone "$sid"; then
        cb_step_fail_reason_here "스냅샷 DELETE API는 성공했으나 포털/API에 스냅샷이 남아 있습니다."
        unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
        return 1
      fi
    fi
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_CINDER}" \
      CINDER_EMPTY_VOL_SNAPSHOT_ID CINDER_EMPTY_VOL_SNAPSHOT_NAME
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 13. INT-CON-058 — 빈 볼륨 (빈볼륨 시나리오) 삭제
del_cinder_empty_volume() {
  _cinder_del_volume_after_available \
    "${CINDER_EMPTY_VOLUME_ID:-}" "${CINDER_EMPTY_VOLUME_NAME:-}" \
    "CINDER_EMPTY_VOLUME_ID" \
    CINDER_EMPTY_VOLUME_ID CINDER_EMPTY_VOLUME_NAME
}

# 14. INT-CON-057 — Cinder QoS 볼륨 타입 삭제
del_cinder_qos_volume_type() {
  local tid="${CINDER_QOS_VOLUME_TYPE_ID:-}"
  if [[ -z "$tid" || "$tid" == "null" ]]; then
    cb_step_skip_missing_id_here "CINDER_QOS_VOLUME_TYPE_ID"
    return 0
  fi
  local url="$DOMAIN/block-storage/volumes/volume-type"
  local data="{\"volumeTypeIds\":[\"$tid\"]}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_cinder_deleted_resource_line "" "${CINDER_QOS_VOLUME_TYPE_NAME:-}" "$tid" "Name" "ID"
  }
  if _cb_delete_batch_delete "$url" "$data"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_CINDER}" CINDER_QOS_VOLUME_TYPE_ID CINDER_QOS_VOLUME_TYPE_NAME
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 15. INT-CON-057 — Cinder 공유 가능 볼륨 타입 삭제
del_cinder_shared_volume_type() {
  local tid="${CINDER_VOLUME_TYPE_ID:-}"
  if [[ -z "$tid" || "$tid" == "null" ]]; then
    cb_step_skip_missing_id_here "CINDER_VOLUME_TYPE_ID"
    return 0
  fi
  local url="$DOMAIN/block-storage/volumes/volume-type"
  local data="{\"volumeTypeIds\":[\"$tid\"]}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_cinder_deleted_resource_line "" "${CINDER_VOLUME_TYPE_NAME:-}" "$tid" "Name" "ID"
  }
  if _cb_delete_batch_delete "$url" "$data"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_CINDER}" CINDER_VOLUME_TYPE_ID CINDER_VOLUME_TYPE_NAME
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 16. INT-CON-057 — Cinder 볼륨 QoS 삭제
del_cinder_volume_qos() {
  local qid="${CINDER_QOS_ID:-}"
  if [[ -z "$qid" || "$qid" == "null" ]]; then
    cb_step_skip_missing_id_here "CINDER_QOS_ID"
    return 0
  fi
  local url="$DOMAIN/block-storage/volumes/volume-type-qos"
  local data="{\"qosIds\":[\"$qid\"]}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_cinder_deleted_resource_line "" "${CINDER_QOS_NAME:-}" "$qid" "Name" "ID"
  }
  if _cb_delete_batch_delete "$url" "$data"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_CINDER}" CINDER_QOS_ID CINDER_QOS_NAME
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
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

  try_step "INT-CON-059" "볼륨 업로드 이미지 인스턴스 삭제" del_cinder_vol_upload_image_instance
  try_step "INT-CON-059" "OS 이미지 기반 볼륨 삭제" del_cinder_os_image_volume
  try_step "INT-CON-059" "볼륨에서 생성한 커스텀 이미지 삭제" del_cinder_volume_upload_image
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

  try_step "INT-CON-058" "스냅샷으로 생성한 볼륨 (빈볼륨 시나리오) 삭제" del_cinder_volume_from_empty_snapshot
  try_step "INT-CON-058" "빈 볼륨 스냅샷 (빈볼륨 시나리오) 삭제" del_cinder_empty_vol_snapshot
  try_step "INT-CON-058" "빈 볼륨 (빈볼륨 시나리오) 삭제" del_cinder_empty_volume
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
