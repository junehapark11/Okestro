#!/bin/bash
# Contrabass Cinder 리소스 삭제 스크립트
# cb_2_delete.sh와 동일한 구조로 Cinder 리소스만 삭제

# 현재 스크립트 기준 경로 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# cb_step_emit_summary 제목 (cb_create_common.sh)
CB_DELETE_TITLE_CINDER="Cinder 리소스 삭제"

# 공통 함수 로드 (중복 로드 방지)
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$SCRIPT_DIR/cb_create_common.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_step_report.inc.sh"

wait_volume_available() {
  local volume_id="$1"
  local max_attempts=60  # 5분 대기 (60회 × 5초)
  local interval=5
  
  echo "⏳ 볼륨 상태 확인 중... (최대 5분)"
  for i in $(seq 1 $max_attempts); do
    sleep $interval
    local resp status
    resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$volume_id" 2>/dev/null)
    
    # JSON 파싱 시도, 실패 시 빈 문자열 반환
    status=$(echo "$resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
    
    echo -n "."
    if [[ "$status" == "available" ]]; then
      echo " [AVAILABLE]"
      return 0
    elif [[ "$status" == "error" ]]; then
      echo " [ERROR]"
      return 1
    fi
  done
  
  echo " [TIMEOUT]"
  return 1
}

delete_cinder_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_cinder_${TIMESTAMP}.log"
  local IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.contrabass.env"

  mkdir -p "$(dirname "$LOG_FILE")"

  if [[ -f "$IDS_FILE" ]]; then
    # shellcheck source=/dev/null
    source "$IDS_FILE"
  fi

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

  echo "=💾 Cinder 리소스 삭제 시작 ======================================"
  echo "Timestamp       : $(date '+%Y-%m-%d %H:%M:%S')"
  echo ""

  # Cinder 리소스 삭제 순서 (의존성 고려)
  local delete_items=(
    "🗑️ [1] Cinder 볼륨 스냅샷 인스턴스|$DOMAIN/compute/servers|{\"serverIds\":[\"$CINDER_VOL_SNAP_INSTANCE_ID\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
    "🗑️ [2] Cinder 볼륨 스냅샷|$DOMAIN/block-storage/volumes/snapshots|{\"snapshotIds\":[\"$CINDER_VOLUME_SNAPSHOT_ID\"],\"projectId\":\"$PROJECT_ID\"}"
    "🗑️ [3] QoS 인스턴스|$DOMAIN/compute/servers|{\"serverIds\":[\"$QOS_INSTANCE_ID\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
    "🗑️ [4] Cinder 인스턴스 2|$DOMAIN/compute/servers|{\"serverIds\":[\"$CINDER_INSTANCE_ID2\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
    "🗑️ [5] Cinder 인스턴스 1|$DOMAIN/compute/servers|{\"serverIds\":[\"$CINDER_INSTANCE_ID1\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
    "🗑️ [6] Cinder 인스턴스 (기존)|$DOMAIN/compute/servers|{\"serverIds\":[\"$CINDER_INSTANCE_ID\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
    "🗑️ [7] Cinder 인스턴스용 볼륨 1|$DOMAIN/block-storage/volumes|{\"volumeIds\":[\"$CINDER_VOLUME1_ID\"]}"
    "🗑️ [8] Cinder 인스턴스용 볼륨 2|$DOMAIN/block-storage/volumes|{\"volumeIds\":[\"$CINDER_VOLUME2_ID\"]}"
    "🗑️ [9] QoS 볼륨|$DOMAIN/block-storage/volumes|{\"volumeIds\":[\"$QOS_VOLUME_ID\"]}"
    "🗑️ [10] 공유 가능 볼륨 (인스턴스 연결용)|$DOMAIN/block-storage/volumes|{\"volumeIds\":[\"$SHARED_VOLUME_FOR_INSTANCES_ID\"]}"
    "🗑️ [11] Cinder QoS 볼륨 타입|$DOMAIN/block-storage/volumes/volume-type|{\"volumeTypeIds\":[\"$CINDER_QOS_VOLUME_TYPE_ID\"]}"
    "🗑️ [12] Cinder 공유 가능 볼륨 타입|$DOMAIN/block-storage/volumes/volume-type|{\"volumeTypeIds\":[\"$CINDER_VOLUME_TYPE_ID\"]}"
    "🗑️ [13] Cinder 볼륨 QoS|$DOMAIN/block-storage/volumes/volume-type-qos|{\"qosIds\":[\"$CINDER_QOS_ID\"]}"
  )

  # 삭제 실행
  for item in "${delete_items[@]}"; do
    IFS='|' read -r desc url data <<< "$item"
    
    # ID가 비어있거나 null인 경우 스킵
    if [[ "$desc" == *"QoS 인스턴스"* && (-z "$QOS_INSTANCE_ID" || "$QOS_INSTANCE_ID" == "null") ]]; then
      cb_delete_skip_missing_id "-" "$desc" "QOS_INSTANCE_ID"
      continue
    elif [[ "$desc" == *"Cinder 인스턴스 1"* && (-z "$CINDER_INSTANCE_ID1" || "$CINDER_INSTANCE_ID1" == "null") ]]; then
      cb_delete_skip_missing_id "-" "$desc" "CINDER_INSTANCE_ID1"
      continue
    elif [[ "$desc" == *"Cinder 인스턴스 2"* && (-z "$CINDER_INSTANCE_ID2" || "$CINDER_INSTANCE_ID2" == "null") ]]; then
      cb_delete_skip_missing_id "-" "$desc" "CINDER_INSTANCE_ID2"
      continue
    elif [[ "$desc" == *"Cinder 인스턴스 (기존)"* && (-z "$CINDER_INSTANCE_ID" || "$CINDER_INSTANCE_ID" == "null") ]]; then
      cb_delete_skip_missing_id "-" "$desc" "CINDER_INSTANCE_ID"
      continue
    elif [[ "$desc" == *"QoS 볼륨"* && (-z "$QOS_VOLUME_ID" || "$QOS_VOLUME_ID" == "null") ]]; then
      cb_delete_skip_missing_id "-" "$desc" "QOS_VOLUME_ID"
      continue
    elif [[ "$desc" == *"공유 가능 볼륨 (인스턴스 연결용)"* && (-z "$SHARED_VOLUME_FOR_INSTANCES_ID" || "$SHARED_VOLUME_FOR_INSTANCES_ID" == "null") ]]; then
      cb_delete_skip_missing_id "-" "$desc" "SHARED_VOLUME_FOR_INSTANCES_ID"
      continue
    elif [[ "$desc" == *"Cinder QoS 볼륨 타입"* && (-z "$CINDER_QOS_VOLUME_TYPE_ID" || "$CINDER_QOS_VOLUME_TYPE_ID" == "null") ]]; then
      cb_delete_skip_missing_id "-" "$desc" "CINDER_QOS_VOLUME_TYPE_ID"
      continue
    elif [[ "$desc" == *"Cinder 공유 가능 볼륨 타입"* && (-z "$CINDER_VOLUME_TYPE_ID" || "$CINDER_VOLUME_TYPE_ID" == "null") ]]; then
      cb_delete_skip_missing_id "-" "$desc" "CINDER_VOLUME_TYPE_ID"
      continue
    elif [[ "$desc" == *"Cinder 볼륨 QoS"* && (-z "$CINDER_QOS_ID" || "$CINDER_QOS_ID" == "null") ]]; then
      cb_delete_skip_missing_id "-" "$desc" "CINDER_QOS_ID"
      continue
    elif [[ "$desc" == *"Cinder 볼륨 스냅샷"* && (-z "$CINDER_VOLUME_SNAPSHOT_ID" || "$CINDER_VOLUME_SNAPSHOT_ID" == "null") ]]; then
      cb_delete_skip_missing_id "-" "$desc" "CINDER_VOLUME_SNAPSHOT_ID"
      continue
    elif [[ "$desc" == *"Cinder 볼륨 스냅샷 인스턴스"* && (-z "$CINDER_VOL_SNAP_INSTANCE_ID" || "$CINDER_VOL_SNAP_INSTANCE_ID" == "null") ]]; then
      cb_delete_skip_missing_id "-" "$desc" "CINDER_VOL_SNAP_INSTANCE_ID"
      continue
    elif [[ "$desc" == *"Cinder 인스턴스용 볼륨 1"* ]]; then
      # 볼륨 1 삭제는 특별 처리 (상태 확인 후 삭제)
      if [[ -n "$CINDER_VOLUME1_ID" && "$CINDER_VOLUME1_ID" != "null" ]]; then
        echo "🔍 볼륨 1 상태 확인: $CINDER_VOLUME1_ID"
        if wait_volume_available "$CINDER_VOLUME1_ID"; then
          echo "✅ 볼륨 1이 AVAILABLE 상태로 변경됨, 삭제 진행"
          local volume_data="{\"volumeIds\":[\"$CINDER_VOLUME1_ID\"]}"
          cb_delete_invoke_step_batch "$desc" "$url" "$volume_data"
        else
          echo "❌ 볼륨 1이 AVAILABLE 상태로 변경되지 않음, 삭제 스킵"
          ((total++))
          ((fail++))
          failed_steps+=("$desc")
        fi
      else
        cb_delete_skip_missing_id "-" "$desc" "CINDER_VOLUME1_ID"
      fi
      continue
    elif [[ "$desc" == *"Cinder 인스턴스용 볼륨 2"* ]]; then
      # 볼륨 2 삭제는 특별 처리 (상태 확인 후 삭제)
      if [[ -n "$CINDER_VOLUME2_ID" && "$CINDER_VOLUME2_ID" != "null" ]]; then
        echo "🔍 볼륨 2 상태 확인: $CINDER_VOLUME2_ID"
        if wait_volume_available "$CINDER_VOLUME2_ID"; then
          echo "✅ 볼륨 2가 AVAILABLE 상태로 변경됨, 삭제 진행"
          local volume_data="{\"volumeIds\":[\"$CINDER_VOLUME2_ID\"]}"
          cb_delete_invoke_step_batch "$desc" "$url" "$volume_data"
        else
          echo "❌ 볼륨 2가 AVAILABLE 상태로 변경되지 않음, 삭제 스킵"
          ((total++))
          ((fail++))
          failed_steps+=("$desc")
        fi
      else
        cb_delete_skip_missing_id "-" "$desc" "CINDER_VOLUME2_ID"
      fi
      continue
    fi
    
    cb_delete_invoke_step_batch "$desc" "$url" "$data"
    
    # 인스턴스 삭제 후 안정화를 위한 대기
    [[ "$desc" == *"인스턴스"* ]] && { echo -n "⏳ 인스턴스 삭제 대기 중..."; sleep 10; echo " (10초 대기 완료)"; }
  done

  # stdout 복원
  exec 1>&3 3>&-

  # 최종 결과 — cb_create_common.sh 의 cb_step_emit_summary (생성·사전조건 삭제와 동일 형식)
  cb_step_emit_summary_tee_log "$LOG_FILE" "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_CINDER" "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  echo ""

  # 배치 삭제 중에는 중간 Enter 대기를 생략한다.
  # (기존 CB_BATCH_CREATE_RESOURCES 조건은 생성 배치용이라 삭제 플로우와 맞지 않음)
  if [[ "${CB_BATCH_DELETE_RESOURCES:-}" != "1" ]]; then
    read -rp "계속하려면 Enter를 누르세요 > " _
  fi

  # 성공률이 100%이면 0, 아니면 1 반환
  if [[ $fail -eq 0 ]]; then
    return 0
  else
    return 1
  fi
}

# 스크립트가 직접 실행된 경우에만 함수 호출
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_cinder_resources
fi
