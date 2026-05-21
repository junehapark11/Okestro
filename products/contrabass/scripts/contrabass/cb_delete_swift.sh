#!/bin/bash
# Contrabass Swift 리소스 삭제 스크립트
# Swift 백업/복원/인스턴스 리소스 삭제

CB_DELETE_TITLE_SWIFT="Swift 리소스 삭제"

# 현재 스크립트 기준 경로 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 공통 함수 로드 (중복 로드 방지)
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_create_common.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_step_report.inc.sh"

# Swift 리소스 삭제 함수
delete_swift_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_swift_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"

  if [[ ! -f "$LOG_FILE" ]]; then
    echo "========================== New Log Created [$(date '+%y%m%d_%H%M')] ===========================" >> "$LOG_FILE"
  else
    echo "" >> "$LOG_FILE"
    echo "----------------------------- New Test Run [$(date '+%y%m%d_%H%M')] ---------------------------" >> "$LOG_FILE"
  fi

  exec 3>&1
  cb_step_log_redirect_tee "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  # ids.env 파일은 이미 cb_main.sh에서 로드됨

  echo "🗑️ Swift 리소스 삭제 시작"
  echo ""

  # [1] 볼륨 백업 스케줄 삭제
  if [[ -n "$SWIFT_BACKUP_SCHEDULE_ID" ]]; then
    cb_delete_invoke_step_batch "볼륨 백업 스케줄 삭제" \
      "$DOMAIN/block-storage/volumes/backups-schedule" \
      "{\"scheduleIds\":[\"$SWIFT_BACKUP_SCHEDULE_ID\"]}"
  else
    cb_delete_skip_missing_id "-" "볼륨 백업 스케줄 삭제" "SWIFT_BACKUP_SCHEDULE_ID"
  fi

  # [2] 복원된 인스턴스 삭제
  if [[ -n "$SWIFT_RESTORED_INSTANCE_ID" ]]; then
    cb_delete_invoke_step_batch "복원된 인스턴스 삭제" \
      "$DOMAIN/compute/servers" \
      "{\"serverIds\":[\"$SWIFT_RESTORED_INSTANCE_ID\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  else
    cb_delete_skip_missing_id "-" "복원된 인스턴스 삭제" "SWIFT_RESTORED_INSTANCE_ID"
  fi

  # [3] Swift 원본 인스턴스 삭제
  if [[ -n "$SWIFT_INSTANCE_ID" ]]; then
    cb_delete_invoke_step_batch "Swift 원본 인스턴스 삭제" \
      "$DOMAIN/compute/servers" \
      "{\"serverIds\":[\"$SWIFT_INSTANCE_ID\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  else
    cb_delete_skip_missing_id "-" "Swift 원본 인스턴스 삭제" "SWIFT_INSTANCE_ID"
  fi

  # [4] 복원된 볼륨 삭제
  if [[ -n "$SWIFT_RESTORED_VOLUME_ID" ]]; then
    echo "⏳ 인스턴스 삭제 후 안정화 대기 중..."; sleep 5; echo " (5초 대기 완료)"
    cb_delete_invoke_step_batch "복원된 볼륨 삭제" \
      "$DOMAIN/block-storage/volumes" \
      "{\"volumeIds\":[\"$SWIFT_RESTORED_VOLUME_ID\"]}"
  else
    cb_delete_skip_missing_id "-" "복원된 볼륨 삭제" "SWIFT_RESTORED_VOLUME_ID"
  fi

  # [5] 볼륨 백업 삭제 (수동 백업) - 마지막으로 이동
  if [[ -n "$SWIFT_BACKUP_ID" ]]; then
    echo "⏳ 모든 리소스 삭제 후 안정화 대기 중..."; sleep 10; echo " (10초 대기 완료)"
    cb_delete_invoke_step_batch "볼륨 백업 삭제 (수동 백업)" \
      "$DOMAIN/block-storage/volumes/backups" \
      "{\"backupIds\":[\"$SWIFT_BACKUP_ID\"]}"
  else
    cb_delete_skip_missing_id "-" "볼륨 백업 삭제 (수동 백업)" "SWIFT_BACKUP_ID"
  fi

  exec 1>&3 3>&-

  cb_step_emit_summary_tee_log "$LOG_FILE" "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_SWIFT" "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  echo ""

  if [[ "${CB_BATCH_DELETE_RESOURCES:-}" != "1" ]]; then
    read -rp "계속하려면 Enter를 누르세요 > " _
  fi

  if [[ $fail -eq 0 ]]; then
    return 0
  fi
  return 1
}
