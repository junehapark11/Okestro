#!/bin/bash
# Contrabass Cinder 리소스 삭제 스크립트
# cb_2_delete.sh와 동일한 구조로 Cinder 리소스만 삭제

# 현재 스크립트 기준 경로 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 공통 함수 로드 (중복 로드 방지)
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi

delete_and_count() {
  local desc="$1"
  local url="$2"
  local data="$3"
  local resp code succ failc
  ((total++))  # 총 시도 횟수 증가

  echo "$desc"
  
  # 토큰 갱신 로직 추가
  echo "🔄 [TOKEN] Refreshing before delete..."
  # COOKIE_HEADER 모드가 아니고 ACCESS_TOKEN이 필요할 때만 토큰 관리
  if [[ -n "$COOKIE_HEADER" ]]; then
    echo "✅ COOKIE_HEADER 모드: 토큰 갱신 불필요"
    source "$(dirname "$SCRIPT_DIR")/common/env.sh"
    # CURL_OPTS 업데이트 (COOKIE_HEADER 모드)
    CURL_OPTS=(
      -ks
      -H "Content-Type: application/json"
      -H "X-Project-Id: $PROJECT_ID"
      -H "X-Provider-Id: $PROVIDER_ID"
      -H "Cookie: $COOKIE_HEADER"
    )
  elif bash "$SCRIPT_DIR/cb_token_refresh.sh" refresh; then
    echo "✅ 토큰 갱신 성공"
    # 환경변수 재로드 (업데이트된 토큰 반영)
    source "$(dirname "$SCRIPT_DIR")/common/env.sh"
    # CURL_OPTS 업데이트 (인증 모드에 따라 적절한 헤더 추가)
    CURL_OPTS=(
      -ks
      -H "Content-Type: application/json"
      -H "X-Project-Id: $PROJECT_ID"
      -H "X-Provider-Id: $PROVIDER_ID"
    )
    # COOKIE_HEADER 모드가 아니고 ACCESS_TOKEN이 있을 때만 Authorization 헤더 추가
    if [[ -z "$COOKIE_HEADER" && -n "$ACCESS_TOKEN" ]]; then
      CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
    elif [[ -n "$COOKIE_HEADER" ]]; then
      CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
    fi
  else
    echo "❌ 토큰 갱신 실패, 새로운 토큰 발급 시도..."
    if bash "$SCRIPT_DIR/cb_token_refresh.sh" issue; then
      echo "✅ 새로운 토큰 발급 성공"
      # 환경변수 재로드 (새로 발급된 토큰 반영)
      source "$(dirname "$SCRIPT_DIR")/common/env.sh"
      # CURL_OPTS 업데이트 (인증 모드에 따라 적절한 헤더 추가)
      CURL_OPTS=(
        -ks
        -H "Content-Type: application/json"
        -H "X-Project-Id: $PROJECT_ID"
        -H "X-Provider-Id: $PROVIDER_ID"
      )
      # COOKIE_HEADER 모드가 아니고 ACCESS_TOKEN이 있을 때만 Authorization 헤더 추가
      if [[ -z "$COOKIE_HEADER" && -n "$ACCESS_TOKEN" ]]; then
        CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
      elif [[ -n "$COOKIE_HEADER" ]]; then
        CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
      fi
    else
      echo "❌ 토큰 발급도 실패, 삭제를 건너뜀"
      ((fail++))
      failed_steps+=("$desc")
      echo "❌ 삭제 실패: 토큰 발급 실패" >&2
      echo ""
      return
    fi
  fi

  # DELETE 요청 실행
  resp=$(curl -s "${CURL_OPTS[@]}" -X DELETE "$url" -d "$data")

  # 디버깅(250801)
  echo "🔍 curl 요청 정보:"
  echo "URL: $url"
  echo "Payload: $data"
 
  # 응답이 없거나 curl 실패 시 실패로 처리
  if [[ -z "$resp" ]]; then
    ((fail++))
    failed_steps+=("$desc")  # 실패 항목 기록
    echo "❌ 삭제 실패: 응답 없음 (curl 실패 또는 빈 응답)" >&2
    echo ""
    return
  fi

  # 응답에서 상태 코드와 성공/실패 카운트 파싱
  code=$($JQ_CMD -r 'if .returnCode then (.returnCode|tostring) elif .returnMessage then .returnMessage else empty end' <<<"$resp")
  succ=$($JQ_CMD -r '.data.successCount // -1' <<<"$resp")
  failc=$($JQ_CMD -r '.data.failedCount  // -1' <<<"$resp")

  # 1. 성공 조건: 성공 카운트 ≥ 1, 실패 0
  if (( succ >= 1 && failc == 0 )); then
    ((success++))
    echo "→ 삭제 성공: successCount=$succ"
    # 볼륨 스냅샷 삭제는 더 긴 대기 시간 적용
    if [[ "$desc" == *"볼륨 스냅샷"* ]]; then
      echo "⏳ 비동기 처리 완료 대기 중... (8초)"
      sleep 8
    else
      echo "⏳ 비동기 처리 완료 대기 중... (3초)"
      sleep 3
    fi
  # 2. 실패 조건: 실패 카운트 > 0 또는 성공 카운트가 0
  elif (( failc > 0 || succ == 0 )); then
    ((fail++))
    failed_steps+=("$desc")
    echo "❌ 삭제 실패: failedCount=$failc, successCount=$succ" >&2
    echo "→ 응답: $resp" >&2
  # 3. 기타 (성공 카운트가 -1인 경우 등)
  else
    ((fail++))
    failed_steps+=("$desc")
    echo "❌ 삭제 실패: 예상치 못한 응답 형식" >&2
    echo "→ 응답: $resp" >&2
  fi
  echo ""
}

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
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_delete_cinder_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"

  if [[ ! -f "$LOG_FILE" ]]; then
    echo "========================== New Log Created [$(date '+%y%m%d_%H%M')] ===========================" >> "$LOG_FILE"
  else
    echo "" >> "$LOG_FILE"
    echo "----------------------------- New Test Run [$(date '+%y%m%d_%H%M')] ---------------------------" >> "$LOG_FILE"
  fi

  exec 3>&1
  exec > >(tee -a "$LOG_FILE") 2>&1

  local total=0 success=0 fail=0
  local -a failed_steps=()

  echo "=💾 Cinder 리소스 삭제 시작 ======================================"
  echo "Timestamp       : $(date '+%Y-%m-%d %H:%M:%S')"
  echo ""

  # Cinder 리소스 삭제 순서 (의존성 고려)
  local delete_items=(
    "🗑️ [0-1] 볼륨 업로드 이미지 인스턴스|$DOMAIN/compute/servers|{\"serverIds\":[\"$CINDER_INSTANCE_FROM_VOL_IMAGE_ID\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
    "🗑️ [0-2] 볼륨에서 생성한 커스텀 이미지|$DOMAIN/compute/images|{\"imageIds\":[\"$CINDER_VOLUME_UPLOAD_IMAGE_ID\"]}"
    "🗑️ [0-3] OS 이미지 기반 볼륨|$DOMAIN/block-storage/volumes|{\"volumeIds\":[\"$CINDER_OS_IMAGE_VOLUME_ID\"]}"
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
    "🗑️ [10-1] 스냅샷으로 생성한 볼륨 (빈볼륨 시나리오)|$DOMAIN/block-storage/volumes|{\"volumeIds\":[\"$CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID\"]}"
    "🗑️ [10-2] 빈 볼륨 스냅샷 (빈볼륨 시나리오)|$DOMAIN/block-storage/volumes/snapshots|{\"snapshotIds\":[\"$CINDER_EMPTY_VOL_SNAPSHOT_ID\"],\"projectId\":\"$PROJECT_ID\"}"
    "🗑️ [10-3] 빈 볼륨 (빈볼륨 시나리오)|$DOMAIN/block-storage/volumes|{\"volumeIds\":[\"$CINDER_EMPTY_VOLUME_ID\"]}"
    "🗑️ [11] Cinder QoS 볼륨 타입|$DOMAIN/block-storage/volumes/volume-type|{\"volumeTypeIds\":[\"$CINDER_QOS_VOLUME_TYPE_ID\"]}"
    "🗑️ [12] Cinder 공유 가능 볼륨 타입|$DOMAIN/block-storage/volumes/volume-type|{\"volumeTypeIds\":[\"$CINDER_VOLUME_TYPE_ID\"]}"
    "🗑️ [13] Cinder 볼륨 QoS|$DOMAIN/block-storage/volumes/volume-type-qos|{\"qosIds\":[\"$CINDER_QOS_ID\"]}"
  )

  # 삭제 실행
  for item in "${delete_items[@]}"; do
    IFS='|' read -r desc url data <<< "$item"
    
    # ID가 비어있거나 null인 경우 스킵
    if [[ "$desc" == *"볼륨 업로드 이미지 인스턴스"* && (-z "$CINDER_INSTANCE_FROM_VOL_IMAGE_ID" || "$CINDER_INSTANCE_FROM_VOL_IMAGE_ID" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ 볼륨 업로드 이미지 인스턴스 ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"볼륨에서 생성한 커스텀 이미지"* && (-z "$CINDER_VOLUME_UPLOAD_IMAGE_ID" || "$CINDER_VOLUME_UPLOAD_IMAGE_ID" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ 볼륨 업로드 이미지 ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"OS 이미지 기반 볼륨"* ]]; then
      if [[ -n "$CINDER_OS_IMAGE_VOLUME_ID" && "$CINDER_OS_IMAGE_VOLUME_ID" != "null" ]]; then
        echo "🔍 OS 이미지 기반 볼륨 상태 확인: $CINDER_OS_IMAGE_VOLUME_ID"
        if wait_volume_available "$CINDER_OS_IMAGE_VOLUME_ID"; then
          local vd_os="{\"volumeIds\":[\"$CINDER_OS_IMAGE_VOLUME_ID\"]}"
          delete_and_count "$desc" "$url" "$vd_os"
        else
          echo "❌ 볼륨이 AVAILABLE이 되지 않아 삭제 스킵"
          ((total++))
          ((fail++))
          failed_steps+=("$desc")
        fi
      else
        echo "➡️ $desc"
        echo "⚠️ OS 이미지 기반 볼륨 ID가 없어서 스킵"
        echo ""
        ((total++))
        ((success++))
      fi
      continue
    elif [[ "$desc" == *"QoS 인스턴스"* && (-z "$QOS_INSTANCE_ID" || "$QOS_INSTANCE_ID" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ QoS 인스턴스 ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"Cinder 인스턴스 1"* && (-z "$CINDER_INSTANCE_ID1" || "$CINDER_INSTANCE_ID1" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ Cinder 인스턴스 1 ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"Cinder 인스턴스 2"* && (-z "$CINDER_INSTANCE_ID2" || "$CINDER_INSTANCE_ID2" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ Cinder 인스턴스 2 ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"Cinder 인스턴스 (기존)"* && (-z "$CINDER_INSTANCE_ID" || "$CINDER_INSTANCE_ID" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ Cinder 인스턴스 (기존) ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"QoS 볼륨"* && (-z "$QOS_VOLUME_ID" || "$QOS_VOLUME_ID" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ QoS 볼륨 ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"공유 가능 볼륨 (인스턴스 연결용)"* && (-z "$SHARED_VOLUME_FOR_INSTANCES_ID" || "$SHARED_VOLUME_FOR_INSTANCES_ID" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ 공유 가능 볼륨 (인스턴스 연결용) ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"스냅샷으로 생성한 볼륨 (빈볼륨 시나리오)"* ]]; then
      if [[ -n "$CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID" && "$CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID" != "null" ]]; then
        echo "🔍 스냅샷으로 생성한 볼륨 상태 확인: $CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID"
        if wait_volume_available "$CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID"; then
          local vd="{\"volumeIds\":[\"$CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID\"]}"
          delete_and_count "$desc" "$url" "$vd"
        else
          echo "❌ 볼륨이 AVAILABLE이 되지 않아 삭제 스킵"
          ((total++))
          ((fail++))
          failed_steps+=("$desc")
        fi
      else
        echo "➡️ $desc"
        echo "⚠️ 스냅샷으로 생성한 볼륨 ID가 없어서 스킵"
        echo ""
        ((total++))
        ((success++))
      fi
      continue
    elif [[ "$desc" == *"빈 볼륨 스냅샷 (빈볼륨 시나리오)"* && (-z "$CINDER_EMPTY_VOL_SNAPSHOT_ID" || "$CINDER_EMPTY_VOL_SNAPSHOT_ID" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ 빈 볼륨 스냅샷 ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"빈 볼륨 (빈볼륨 시나리오)"* ]]; then
      if [[ -n "$CINDER_EMPTY_VOLUME_ID" && "$CINDER_EMPTY_VOLUME_ID" != "null" ]]; then
        echo "🔍 빈 볼륨 상태 확인: $CINDER_EMPTY_VOLUME_ID"
        if wait_volume_available "$CINDER_EMPTY_VOLUME_ID"; then
          local vd2="{\"volumeIds\":[\"$CINDER_EMPTY_VOLUME_ID\"]}"
          delete_and_count "$desc" "$url" "$vd2"
        else
          echo "❌ 빈 볼륨이 AVAILABLE이 되지 않아 삭제 스킵"
          ((total++))
          ((fail++))
          failed_steps+=("$desc")
        fi
      else
        echo "➡️ $desc"
        echo "⚠️ 빈 볼륨 ID가 없어서 스킵"
        echo ""
        ((total++))
        ((success++))
      fi
      continue
    elif [[ "$desc" == *"Cinder QoS 볼륨 타입"* && (-z "$CINDER_QOS_VOLUME_TYPE_ID" || "$CINDER_QOS_VOLUME_TYPE_ID" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ Cinder QoS 볼륨 타입 ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"Cinder 공유 가능 볼륨 타입"* && (-z "$CINDER_VOLUME_TYPE_ID" || "$CINDER_VOLUME_TYPE_ID" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ Cinder 공유 가능 볼륨 타입 ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"Cinder 볼륨 QoS"* && (-z "$CINDER_QOS_ID" || "$CINDER_QOS_ID" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ Cinder 볼륨 QoS ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"Cinder 볼륨 스냅샷"* && (-z "$CINDER_VOLUME_SNAPSHOT_ID" || "$CINDER_VOLUME_SNAPSHOT_ID" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ Cinder 볼륨 스냅샷 ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"Cinder 볼륨 스냅샷 인스턴스"* && (-z "$CINDER_VOL_SNAP_INSTANCE_ID" || "$CINDER_VOL_SNAP_INSTANCE_ID" == "null") ]]; then
      echo "➡️ $desc"
      echo "⚠️ Cinder 볼륨 스냅샷 인스턴스 ID가 없어서 스킵"
      echo ""
      ((total++))
      ((success++))
      continue
    elif [[ "$desc" == *"Cinder 인스턴스용 볼륨 1"* ]]; then
      # 볼륨 1 삭제는 특별 처리 (상태 확인 후 삭제)
      if [[ -n "$CINDER_VOLUME1_ID" && "$CINDER_VOLUME1_ID" != "null" ]]; then
        echo "🔍 볼륨 1 상태 확인: $CINDER_VOLUME1_ID"
        if wait_volume_available "$CINDER_VOLUME1_ID"; then
          echo "✅ 볼륨 1이 AVAILABLE 상태로 변경됨, 삭제 진행"
          local volume_data="{\"volumeIds\":[\"$CINDER_VOLUME1_ID\"]}"
          delete_and_count "$desc" "$url" "$volume_data"
        else
          echo "❌ 볼륨 1이 AVAILABLE 상태로 변경되지 않음, 삭제 스킵"
          ((total++))
          ((fail++))
          failed_steps+=("$desc")
        fi
      else
        echo "➡️ $desc"
        echo "⚠️ 볼륨 1 ID가 없어서 스킵"
        echo ""
        ((total++))
        ((success++))
      fi
      continue
    elif [[ "$desc" == *"Cinder 인스턴스용 볼륨 2"* ]]; then
      # 볼륨 2 삭제는 특별 처리 (상태 확인 후 삭제)
      if [[ -n "$CINDER_VOLUME2_ID" && "$CINDER_VOLUME2_ID" != "null" ]]; then
        echo "🔍 볼륨 2 상태 확인: $CINDER_VOLUME2_ID"
        if wait_volume_available "$CINDER_VOLUME2_ID"; then
          echo "✅ 볼륨 2가 AVAILABLE 상태로 변경됨, 삭제 진행"
          local volume_data="{\"volumeIds\":[\"$CINDER_VOLUME2_ID\"]}"
          delete_and_count "$desc" "$url" "$volume_data"
        else
          echo "❌ 볼륨 2가 AVAILABLE 상태로 변경되지 않음, 삭제 스킵"
          ((total++))
          ((fail++))
          failed_steps+=("$desc")
        fi
      else
        echo "➡️ $desc"
        echo "⚠️ 볼륨 2 ID가 없어서 스킵"
        echo ""
        ((total++))
        ((success++))
      fi
      continue
    fi
    
    delete_and_count "$desc" "$url" "$data"
    
    # 인스턴스 삭제 후 안정화를 위한 대기
    [[ "$desc" == *"인스턴스"* ]] && { echo -n "⏳ 인스턴스 삭제 대기 중..."; sleep 10; echo " (10초 대기 완료)"; }
  done

  # stdout 복원
  exec 1>&3 3>&-

  # 최종 결과 출력
  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))
  local hours=$((elapsed / 3600))
  local minutes=$(((elapsed % 3600) / 60))
  local seconds=$((elapsed % 60))
  local elapsed_time=$(printf "%02d:%02d:%02d" $hours $minutes $seconds)

  echo
  echo "=💾 Cinder 리소스 삭제 완료 ======================================"
  echo "Timestamp       : $(date '+%Y-%m-%d %H:%M:%S')"
  echo "Elapsed Time    : $elapsed_time"
  echo "Total           : $total ( ** Success Rate: $(( success * 100 / total ))%)"
  echo "Passed          : $success"
  echo "Failed          : $fail"

  if [[ ${#failed_steps[@]} -gt 0 ]]; then
    echo
    echo "❌ Failed Items:"
    for step in "${failed_steps[@]}"; do
      echo " - $step"
    done
  fi
  echo "======================================================================="
  echo

  # 로그 파일에도 결과 기록
  {
    echo ""
    echo "=💾 Cinder 리소스 삭제 완료 ======================================"
    echo "Timestamp       : $(date '+%Y-%m-%d %H:%M:%S')"
    echo "Elapsed Time    : $elapsed_time"
    echo "Total           : $total ( ** Success Rate: $(( success * 100 / total ))%)"
    echo "Passed          : $success"
    echo "Failed          : $fail"
    if [[ ${#failed_steps[@]} -gt 0 ]]; then
      echo
      echo "❌ Failed Items:"
      for step in "${failed_steps[@]}"; do
        echo " - $step"
      done
    fi
    echo "======================================================================="
  } >> "$LOG_FILE"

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
