#!/bin/bash
# Contrabass Nova 리소스 삭제 스크립트
# cb_2_delete.sh와 동일한 구조로 Nova 리소스만 삭제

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

  # 스마트 토큰 관리
  echo "🔄 [TOKEN] Checking token validity..."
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
  elif bash "$SCRIPT_DIR/cb_token_refresh.sh" ensure_valid_token; then
    echo "✅ 토큰 상태 확인 완료"
    # 환경변수 재로드 (최신 토큰 반영)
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
    echo "❌ 토큰 확인 실패, 삭제를 건너뜀"
    ((fail++))
    failed_steps+=("$desc")
    echo "❌ 삭제 실패: 토큰 확인 실패" >&2
    echo ""
    return
  fi
  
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
  echo "🔍 응답 내용:"
  echo "$resp"
 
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

  # 2. 코드가 200 또는 COMMON_OK인 경우도 성공으로 간주
  elif [[ "$code" == "200" || "$code" == "COMMON_OK" ]]; then
    ((success++))
    echo "→ 삭제 성공: returnCode=$code"
    # 볼륨 스냅샷 삭제는 더 긴 대기 시간 적용
    if [[ "$desc" == *"볼륨 스냅샷"* ]]; then
      echo "⏳ 비동기 처리 완료 대기 중... (8초)"
      sleep 8
    else
      echo "⏳ 비동기 처리 완료 대기 중... (3초)"
      sleep 3
    fi

  # 3. 응답 구조가 없으면 실패로 처리
  elif [[ -z "$code" && $succ -eq -1 && $failc -eq -1 ]]; then
    ((fail++))
    failed_steps+=("$desc")  # 실패 항목 기록
    echo "❌ 삭제 실패: 응답 구조 없음 (실제 삭제 여부 확인 필요)" >&2
    echo "🔍 실제 응답: $response" >&2

  # 4. 위 조건에 해당하지 않으면 실패 처리
  else
    ((fail++))
    failed_steps+=("$desc")  # 실패 항목 기록
    if [[ -n "$code" ]]; then
      echo "❌ 삭제 실패: returnCode=$code, failedCount=$failc" >&2
    else
      echo "❌ 삭제 실패: successCount=$succ, failedCount=$failc" >&2
    fi
  fi

  echo ""  # 출력 마무리 공백
}

# 볼륨 상태 확인 및 AVAILABLE 상태 대기 함수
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

delete_nova_resources() {
  local script_start_time="${1:-$(date +%s)}"
  # 파일명 및 로그 설정
  IDS_FILE="$SCRIPT_DIR/ids.env"
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="$SCRIPT_DIR/../logs/cb_delete_nova_${TIMESTAMP}.log"

  # logs 디렉토리가 없으면 생성
  mkdir -p "$(dirname "$LOG_FILE")"

  # 로그 파일 초기화 또는 분리선 추가
  if [[ ! -f "$LOG_FILE" ]]; then
    echo "==================== New Nova Delete Log Created ====================" >> "$LOG_FILE"
  else
    echo "" >> "$LOG_FILE"
    echo "-------------------- New Nova Delete Run --------------------" >> "$LOG_FILE"
  fi
  echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')" >> "$LOG_FILE"
  echo "" >> "$LOG_FILE"

  # delete_nova_resources 함수의 출력을 로그 파일과 화면에 동시 출력
  exec 3>&1  # 원래 stdout을 fd 3에 백업
  exec > >(tee -a "$LOG_FILE") 2>&1

  # 필수 파일 존재 확인
  if [[ ! -f "$IDS_FILE" ]]; then
    echo "❌ ids.env 파일이 존재하지 않습니다."
    return 1
  fi

  echo "🧹 Nova 리소스 삭제 시작"
  echo "----------------------------------------------------------------------"

  # 통계 변수 초기화
  total=0
  success=0
  fail=0
  failed_steps=()

  # ids.env 파일에서 변수들 로드
  source "$IDS_FILE"

  # Nova 리소스 삭제 대상 목록
  # 배치 그룹 인스턴스들을 위한 JSON 배열 생성
  local batch_instance_ids_json="[]"
  if [[ -n "$BATCH_ALL_INSTANCE_IDS" && "$BATCH_ALL_INSTANCE_IDS" != "null" ]]; then
    local batch_instance_ids_array=($(echo "$BATCH_ALL_INSTANCE_IDS" | tr ',' ' '))
    if [[ ${#batch_instance_ids_array[@]} -gt 0 ]]; then
      batch_instance_ids_json=$(printf '%s\n' "${batch_instance_ids_array[@]}" | $JQ_CMD -R . | $JQ_CMD -s . | $JQ_CMD -c .)
    fi
  fi

  local deletes=(
    "🗑️ [1] Instance 1 삭제 (DHCP): $NOVA1_INSTANCE1_ID|$DOMAIN/compute/servers|INSTANCE_DELETE"
    "🗑️ [2] Instance 2 삭제 (STATIC): $NOVA1_INSTANCE2_ID|$DOMAIN/compute/servers|INSTANCE_DELETE"
    "🗑️ [3] Instance 3 삭제 (NONSTOP): $NOVA1_INSTANCE3_ID|$DOMAIN/compute/servers|INSTANCE_DELETE"
    "🗑️ [4] 스냅샷 인스턴스 삭제: $NOVA1_SNAP_INSTANCE_ID|$DOMAIN/compute/servers|INSTANCE_DELETE"
    "🗑️ [5] 배치 그룹 인스턴스들 삭제: $BATCH_ALL_INSTANCE_IDS|$DOMAIN/compute/servers|{\"serverIds\":$batch_instance_ids_json,\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
    "🗑️ [6] 인스턴스 스냅샷 삭제: $SNAPSHOT_ID|$DOMAIN/compute/images|{\"imageIds\":[\"$SNAPSHOT_ID\"]}"
    "🗑️ [7] 백업 스케줄 스냅샷 삭제: $BACKUP_SNAPSHOT_ID|$DOMAIN/compute/images|{\"imageIds\":[\"$BACKUP_SNAPSHOT_ID\"]}"
    "🗑️ [8] 백업 스케줄 볼륨 스냅샷 삭제: $BACKUP_VOLUME_SNAPSHOT_ID|$DOMAIN/block-storage/volumes/snapshots|{\"snapshotIds\":[\"$BACKUP_VOLUME_SNAPSHOT_ID\"]}"
    "🗑️ [9] 인스턴스 스냅샷으로 자동 생성된 볼륨 스냅샷 삭제: $SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID|$DOMAIN/block-storage/volumes/snapshots|{\"snapshotIds\":[\"$SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID\"]}"
    "🗑️ [9-1] 인스턴스 스냅샷 원본 볼륨 삭제: $SNAPSHOT_SOURCE_VOLUME_ID|$DOMAIN/block-storage/volumes|VOLUME_DELETE"
    "🗑️ [9-2] Instance 2 볼륨 삭제: $INSTANCE2_VOLUME_ID|$DOMAIN/block-storage/volumes|VOLUME_DELETE"
    "🗑️ [10] 배치 그룹 삭제: $BATCH_GROUP_ID|$DOMAIN/compute/server-groups|{\"serverGroupIds\":[\"$BATCH_GROUP_ID\"]}"
  )

  # 각 리소스에 대해 DELETE 요청 수행
  for entry in "${deletes[@]}"; do
    IFS='|' read -r desc url data <<<"$entry"
    
    # Instance 삭제는 특별 처리
    if [[ "$data" == "INSTANCE_DELETE" ]]; then
      # 인스턴스 ID 추출 (desc에서 ID 추출)
      local instance_id=""
      if [[ "$desc" == *"Instance 1"* ]]; then
        instance_id="$NOVA1_INSTANCE1_ID"
      elif [[ "$desc" == *"Instance 2"* ]]; then
        instance_id="$NOVA1_INSTANCE2_ID"
      elif [[ "$desc" == *"Instance 3"* ]]; then
        instance_id="$NOVA1_INSTANCE3_ID"
      elif [[ "$desc" == *"스냅샷 인스턴스"* ]]; then
        instance_id="$NOVA1_SNAP_INSTANCE_ID"
      else
        instance_id="$INSTANCE_ID"  # 기존 호환성
      fi
      
      # 3.0.4 API 스펙에 맞게 migGpuServerIds 필드 추가
      local instance_data="{\"serverIds\":[\"$instance_id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
      delete_and_count "$desc" "$url" "$instance_data"
    elif [[ "$desc" == *"백업 스케줄 스냅샷"* ]]; then
      # 백업 스케줄 스냅샷 삭제는 특별 처리
      if [[ -n "$BACKUP_SNAPSHOT_ID" && "$BACKUP_SNAPSHOT_ID" != "null" ]]; then
        delete_and_count "$desc" "$url" "$data"
      else
        echo "➡️ $desc"
        echo "⚠️ 백업 스케줄 스냅샷 ID가 없어서 스킵"
        echo ""
        ((total++))
        ((success++))
        continue
      fi
    elif [[ "$desc" == *"백업 스케줄 볼륨 스냅샷"* ]]; then
      # 백업 스케줄 볼륨 스냅샷 삭제는 특별 처리
      if [[ -n "$BACKUP_VOLUME_SNAPSHOT_ID" && "$BACKUP_VOLUME_SNAPSHOT_ID" != "null" ]]; then
        delete_and_count "$desc" "$url" "$data"
      else
        echo "➡️ $desc"
        echo "⚠️ 백업 스케줄 볼륨 스냅샷 ID가 없어서 스킵"
        echo ""
        ((total++))
        ((success++))
        continue
      fi
    elif [[ "$desc" == *"배치 그룹 인스턴스들"* ]]; then
      # 배치 그룹 인스턴스들 삭제는 특별 처리
      if [[ -n "$BATCH_ALL_INSTANCE_IDS" && "$BATCH_ALL_INSTANCE_IDS" != "null" ]]; then
        delete_and_count "$desc" "$url" "$data"
      else
        echo "➡️ $desc"
        echo "⚠️ 배치 그룹 인스턴스 ID가 없어서 스킵"
        echo ""
        ((total++))
        ((success++))
        continue
      fi
    elif [[ "$data" == "VOLUME_DELETE" ]]; then
      # 볼륨 삭제는 특별 처리 (상태 확인 후 삭제)
      local volume_id=""
      if [[ "$desc" == *"인스턴스 스냅샷 원본 볼륨"* ]]; then
        volume_id="$SNAPSHOT_SOURCE_VOLUME_ID"
      elif [[ "$desc" == *"Instance 2 볼륨"* ]]; then
        volume_id="$INSTANCE2_VOLUME_ID"
      fi
      
      if [[ -n "$volume_id" && "$volume_id" != "null" ]]; then
        echo "🔍 볼륨 상태 확인: $volume_id"
        if wait_volume_available "$volume_id"; then
          echo "✅ 볼륨이 AVAILABLE 상태로 변경됨, 삭제 진행"
          local volume_data="{\"volumeIds\":[\"$volume_id\"]}"
          delete_and_count "$desc" "$url" "$volume_data"
        else
          echo "❌ 볼륨이 AVAILABLE 상태로 변경되지 않음, 삭제 스킵"
          ((total++))
          ((fail++))
          failed_steps+=("$desc")
        fi
      else
        echo "➡️ $desc"
        echo "⚠️ 볼륨 ID가 없어서 스킵"
        echo ""
        ((total++))
        ((success++))
        continue
      fi
    elif [[ "$desc" == *"배치 그룹"* ]]; then
      # 배치 그룹 삭제는 특별 처리
      if [[ -n "$BATCH_GROUP_ID" && "$BATCH_GROUP_ID" != "null" ]]; then
        delete_and_count "$desc" "$url" "$data"
      else
        echo "➡️ $desc"
        echo "⚠️ 배치 그룹 ID가 없어서 스킵"
        echo ""
        ((total++))
        ((success++))
        continue
      fi
    else
      delete_and_count "$desc" "$url" "$data"
    fi
    
    # 인스턴스 삭제 후 안정화를 위한 대기
    [[ "$desc" == *"Instance"* ]] && { echo -n "⏳ 인스턴스 삭제 대기 중..."; sleep 10; echo " (10초 대기 완료)"; }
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
  echo "=🖥️ Nova 리소스 삭제 완료 ======================================"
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
    echo "=🖥️ Nova 리소스 삭제 완료 ======================================"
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
  delete_nova_resources
fi