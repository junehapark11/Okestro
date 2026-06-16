#!/bin/bash
# Contrabass Swift 리소스 삭제 — ids.contrabass.env · try_step · _cb_delete_batch_delete

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config/ids/ids.contrabass.env"

CB_DELETE_TITLE_SWIFT="Swift 리소스 삭제"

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

# 삭제 PASS 블록 Name·ID 출력 (CB_DELETE_RESOURCE_LINE_FN용)
_cb_swift_deleted_resource_line() {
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

# ids Swift 섹션 주석 블록의 최신 기록 시각 출력
_cb_swift_delete_print_block_timestamps() {
  local f="${IDS_FILE:-}"
  if [[ -z "$f" || ! -f "$f" ]]; then
    echo "🎯 삭제 대상(Swift 블록): 없음"
    echo ""
    return 0
  fi
  local _out
  _out=$(awk '
    /^#/ && index($0, "Swift 리소스 (단계 성공 시 기록)") > 0 {
      if (match($0, /[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}/))
        last_ts = substr($0, RSTART, RLENGTH)
    }
    END {
      if (length(last_ts) > 0) print last_ts
    }
  ' "$f")
  if [[ -n "$_out" ]]; then
    echo "🎯 삭제 대상(Swift 블록)"
    echo "$_out" | sed 's/^/   /'
  else
    echo "🎯 삭제 대상(Swift 블록): 없음"
  fi
  echo ""
}

# compute 서버 배치 DELETE · 성공 시 ids 정리 · 10초 대기
_cb_swift_del_compute_server() {
  local id="$1" name="${2:-}" skip_var="$3"
  shift 3
  local -a id_vars=("$@")

  if [[ -z "$id" || "$id" == "null" ]]; then
    cb_step_skip_missing_id_here "$skip_var"
    return 0
  fi

  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_swift_deleted_resource_line "" "$name" "$id" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    if ((${#id_vars[@]} > 0)); then
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_SWIFT}" "${id_vars[@]}"
    fi
    echo -n "⏳ 인스턴스 삭제 반영 대기 중..."
    sleep 10
    echo " (10초 대기 완료)"
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 볼륨 배치 DELETE (선행 안정화 대기 optional)
_cb_swift_del_volume_batch() {
  local vid="$1" name="${2:-}" skip_var="$3" pre_wait="${4:-0}"
  shift 4
  local -a id_vars=("$@")

  if [[ -z "$vid" || "$vid" == "null" ]]; then
    cb_step_skip_missing_id_here "$skip_var"
    return 0
  fi

  if [[ "$pre_wait" =~ ^[0-9]+$ && "$pre_wait" -gt 0 ]]; then
    cb_step_countdown_sleep_seconds "$pre_wait" "인스턴스 삭제 후 안정화 대기"
  fi

  local url="$DOMAIN/block-storage/volumes"
  local data="{\"volumeIds\":[\"$vid\"]}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_swift_deleted_resource_line "" "$name" "$vid" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    if ((${#id_vars[@]} > 0)); then
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_SWIFT}" "${id_vars[@]}"
    fi
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 백업·스케줄 배치 DELETE (선행 안정화 대기 optional)
_cb_swift_del_backup_batch() {
  local url="$1" data="$2" name="${3:-}" bid="${4:-}" skip_var="$5" pre_wait="${6:-0}"
  shift 6
  local -a id_vars=("$@")

  if [[ -z "$bid" || "$bid" == "null" ]]; then
    cb_step_skip_missing_id_here "$skip_var"
    return 0
  fi

  if [[ "$pre_wait" =~ ^[0-9]+$ && "$pre_wait" -gt 0 ]]; then
    cb_step_countdown_sleep_seconds "$pre_wait" "리소스 삭제 후 안정화 대기"
  fi

  CB_DELETE_RESOURCE_LINE_FN() { _cb_swift_deleted_resource_line "" "$name" "$bid" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    if ((${#id_vars[@]} > 0)); then
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_SWIFT}" "${id_vars[@]}"
    fi
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 01. INT-CON-057 — 볼륨 백업 스케줄 삭제
delete_swift_backup_schedule() {
  _cb_swift_del_backup_batch \
    "$DOMAIN/block-storage/volumes/backups-schedule" \
    "{\"scheduleIds\":[\"${SWIFT_BACKUP_SCHEDULE_ID:-}\"]}" \
    "${SWIFT_BACKUP_SCHEDULE_NAME:-}" "${SWIFT_BACKUP_SCHEDULE_ID:-}" \
    "SWIFT_BACKUP_SCHEDULE_ID" 0 \
    SWIFT_BACKUP_SCHEDULE_ID SWIFT_BACKUP_SCHEDULE_NAME
}

# 02. INT-CON-057 — 복원된 인스턴스 삭제
delete_swift_restored_instance() {
  _cb_swift_del_compute_server \
    "${SWIFT_RESTORED_INSTANCE_ID:-}" "${SWIFT_RESTORED_INSTANCE_NAME:-}" \
    "SWIFT_RESTORED_INSTANCE_ID" \
    SWIFT_RESTORED_INSTANCE_ID SWIFT_RESTORED_INSTANCE_NAME
}

# 03. INT-CON-057 — Swift 원본 인스턴스 삭제
delete_swift_instance() {
  _cb_swift_del_compute_server \
    "${SWIFT_INSTANCE_ID:-}" "${SWIFT_INSTANCE_NAME:-}" \
    "SWIFT_INSTANCE_ID" \
    SWIFT_INSTANCE_ID SWIFT_INSTANCE_NAME SWIFT_VOLUME_ID
}

# 04. INT-CON-057 — 복원된 볼륨 삭제
delete_swift_restored_volume() {
  _cb_swift_del_volume_batch \
    "${SWIFT_RESTORED_VOLUME_ID:-}" "${SWIFT_RESTORED_VOLUME_NAME:-}" \
    "SWIFT_RESTORED_VOLUME_ID" 5 \
    SWIFT_RESTORED_VOLUME_ID SWIFT_RESTORED_VOLUME_NAME
}

# 05. INT-CON-057 — 볼륨 백업 삭제 (수동 백업)
delete_swift_manual_backup() {
  _cb_swift_del_backup_batch \
    "$DOMAIN/block-storage/volumes/backups" \
    "{\"backupIds\":[\"${SWIFT_BACKUP_ID:-}\"]}" \
    "${SWIFT_BACKUP_NAME:-}" "${SWIFT_BACKUP_ID:-}" \
    "SWIFT_BACKUP_ID" 10 \
    SWIFT_BACKUP_ID SWIFT_BACKUP_NAME
}

# Swift 삭제 시나리오: try_step · tee 로그 · ids 정리
delete_swift_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_swift_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  cb_step_log_open "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_try_step.inc.sh"

  if [[ ! -f "$IDS_FILE" ]]; then
    cb_delete_skip_no_ids "INT-CON-057" "$CB_DELETE_TITLE_SWIFT" \
      "ids.contrabass.env 파일이 존재하지 않습니다." "Swift 생성을 먼저 실행하세요."
    cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_SWIFT" "$total" "$success" "$fail" "$skip"
    return 0
  fi

  if ! cb_ids_source_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_SWIFT}"; then
    cb_delete_skip_no_ids "INT-CON-057" "$CB_DELETE_TITLE_SWIFT" \
      "ids에 Swift 블록이 없습니다." "Swift 생성을 먼저 실행하세요."
    cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_SWIFT" "$total" "$success" "$fail" "$skip"
    return 0
  fi

  echo "▶ ${CB_BATCH_DELETE_RESOURCES:+[배치] }Swift 리소스 삭제 실행 중 — cb_delete_swift.sh"
  ui_divider thick
  echo ""
  _cb_swift_delete_print_block_timestamps

  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin swift-delete || return $?
  fi

  # INT-CON-057 — try_step 실행 (순서·의존성 고정)
  try_step "INT-CON-057" "볼륨 백업 스케줄 삭제" delete_swift_backup_schedule
  try_step "INT-CON-057" "복원된 인스턴스 삭제" delete_swift_restored_instance
  try_step "INT-CON-057" "Swift 원본 인스턴스 삭제" delete_swift_instance
  try_step "INT-CON-057" "복원된 볼륨 삭제" delete_swift_restored_volume
  try_step "INT-CON-057" "볼륨 백업 삭제 (수동 백업)" delete_swift_manual_backup

  cb_ids_cleanup_latest_section_if_empty "$IDS_FILE" "${CB_IDS_SECTION_MARKER_SWIFT}"

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_SWIFT" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"

  if (( fail > 0 )); then
    return 1
  fi
  return 0
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_swift_resources "$@"
fi