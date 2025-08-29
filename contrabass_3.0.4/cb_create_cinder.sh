#!/bin/bash
# Contrabass 3.0.4 Cinder 리소스 생성 스크립트
# - Volume, Backup 생성 및 관리

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

create_cinder_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_create_cinder.log"

  mkdir -p "$(dirname "$LOG_FILE")"

  if [[ ! -f "$LOG_FILE" ]]; then
    echo "========================== New Log Created ===========================" >> "$LOG_FILE"
  else
    echo "" >> "$LOG_FILE"
    echo "----------------------------- New Test Run ---------------------------" >> "$LOG_FILE"
  fi
  echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')" >> "$LOG_FILE"

  exec 3>&1
  exec > >(tee -a "$LOG_FILE") 2>&1

  local total=0 success=0 fail=0
  local -a failed_steps=()

  try_step() {
    local step_desc="$1"
    shift
    echo "➡️ $step_desc"
    ((total++))

    if "$@"; then
      ((success++))
    else
      ((fail++))
      failed_steps+=("$step_desc")
    fi

    echo ""
  }

  TS=$(date +%Y%m%d%H%M%S)
  VOL_NAME="304bqa-volume-$TS"
  BACKUP_NAME="304bqa-backup-$TS"
  
  # 대기 시간 설정 (초 단위)
  VOLUME_WAIT_TIMEOUT=90    # 18회 × 5초 = 90초
  VOLUME_WAIT_INTERVAL=5

  # 사전조건 확인
  if [[ -z "$PROJECT_ID" || -z "$IMAGE_ID" ]]; then
    echo "❌ 사전조건이 충족되지 않았습니다."
    echo "   다음 리소스들이 필요합니다:"
    echo "   - PROJECT_ID: $PROJECT_ID"
    echo "   - IMAGE_ID: $IMAGE_ID"
    echo ""
    echo "   먼저 '사전조건'을 실행해주세요."
    read -rp "Press Enter to continue..."
    return 1
  fi

  # 1. 볼륨 생성
  create_volume() {
    local resp
    resp=$(safe_curl "Volume 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$VOL_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "size": 10,
        "imageId": "'"$IMAGE_ID"'"
      }
    }') || return 1

    VOL_ID=$(safe_jq '.data.volume.id' "$resp") || return 1
    echo "→ Volume ID: $VOL_ID"
    VOL_ID="$VOL_ID"
    [[ -n "$VOL_ID" && "$VOL_ID" != "null" ]]
  }

  # 2. 볼륨 준비 상태 대기
  wait_volume_ready() {
    local max_attempts=$((VOLUME_WAIT_TIMEOUT / VOLUME_WAIT_INTERVAL))
    echo -n "⏳ Volume 준비 상태 대기 (최대 ${VOLUME_WAIT_TIMEOUT}초)"
    for i in $(seq 1 $max_attempts); do
      sleep $VOLUME_WAIT_INTERVAL
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$VOL_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | jq -r '.data.volume.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "available" || "$status" == "in-use" ]] && break
    done
    echo " [$status]"
    
    if [[ "$status" == "available" || "$status" == "in-use" ]]; then
      echo "→ 볼륨 준비 완료"
      return 0
    else
      echo "❌ 볼륨 상태 비정상: $status (${VOLUME_WAIT_TIMEOUT}초 타임아웃)"
      return 1
    fi
  }

  # 3. 백업 생성
  create_backup() {
    local resp
    resp=$(safe_curl "Backup 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/backups" -d '{
      "backup": {
        "volumeId": "'"$VOL_ID"'",
        "name": "'"$BACKUP_NAME"'",
        "description": ""
      }
    }') || return 1

    BACKUP_ID=$(safe_jq '.data.backup.id' "$resp") || return 1
    echo "→ Backup ID: $BACKUP_ID"
    BACKUP_ID="$BACKUP_ID"
    [[ -n "$BACKUP_ID" && "$BACKUP_ID" != "null" ]]
  }

  # Cinder 리소스 생성 함수 순차 실행
  try_step "💾 [1] Volume 생성" create_volume

  # 볼륨 생성이 성공한 경우에만 준비 상태 대기
  if [[ -n "$VOL_ID" && "$VOL_ID" != "null" ]]; then
    try_step "⏳ [2] Volume 준비 대기" wait_volume_ready

    # 볼륨이 준비된 경우에만 백업 생성
    if [[ $? -eq 0 ]]; then
      try_step "📦 [3] Backup 생성" create_backup
    else
      echo "➡️ 📦 [3] Backup 생성"
      echo "⚠️ 볼륨 준비 실패로 백업 생성 스킵"
      echo ""
      ((total++))
      ((fail++))
      failed_steps+=("📦 [3] Backup 생성")
    fi
  else
    echo "➡️ ⏳ [2] Volume 준비 대기"
    echo "⚠️ 볼륨 생성 실패로 볼륨 준비 대기 스킵"
    echo ""
    ((total++))
    ((fail++))
    failed_steps+=("⏳ [2] Volume 준비 대기")

    echo "➡️ 📦 [3] Backup 생성"
    echo "⚠️ 볼륨 생성 실패로 백업 생성 스킵"
    echo ""
    ((total++))
    ((fail++))
    failed_steps+=("📦 [3] Backup 생성")
  fi

  # 결과를 ids.env 파일에 저장
  echo "" >> "$IDS_FILE"
  echo "----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Cinder resources created at $(date '+%Y-%m-%d %H:%M:%S') " >> "$IDS_FILE"
  cat >> "$IDS_FILE" <<EOF
export VOL_ID=$VOL_ID
export BACKUP_ID=$BACKUP_ID
EOF

  echo
  current_time=$(date '+%Y-%m-%d %H:%M:%S')
  
  # 수행시간 계산
  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))

  if (( total > 0 )); then
    success_rate=$(( success * 100 / total ))
    total_line=$(printf "%-15s : %2d ( ** Success Rate: %d%%)" "Total" "$total" "$success_rate")
  else
    total_line=$(printf "%-15s : %2d" "Total" "$total")
  fi
  
  # 수행시간을 시:분:초 형식으로 변환
  local hours=$((elapsed / 3600))
  local minutes=$(((elapsed % 3600) / 60))
  local seconds=$((elapsed % 60))

  echo "=💾 Contrabass Cinder Resource Creation Test Summary =================="
  echo "Timestamp       : $current_time"
  printf "%-15s : %02d:%02d:%02d\n" "Elapsed Time" "$hours" "$minutes" "$seconds"
  echo "$total_line"
  printf "%-15s : %2d\n" "Passed"      "$success"
  printf "%-15s : %2d\n" "Failed"      "$fail"
  
  # 실패 목록 출력
  if (( fail > 0 )); then
    echo
    echo "❌ Failed Test Items:"
    for step in "${failed_steps[@]}"; do
      echo " - $step"
    done
  fi
  echo "======================================================================"

  # 원래 stdout으로 복원
  exec 1>&3 3>&-
  
  # 완료 후 잠시 대기
  read -rp "Press Enter to continue..."
}
