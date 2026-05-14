#!/bin/bash
# Contrabass Swift 리소스 삭제 스크립트
# Swift 백업/복원/인스턴스 리소스 삭제

# 현재 스크립트 기준 경로 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 공통 함수 로드 (중복 로드 방지)
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_create_common.sh"

delete_and_count() {
  local desc="$1"
  local url="$2"
  local data="$3"
  local resp code succ failc
  ((total++))  # 총 시도 횟수 증가

  echo "$desc"
  
  # 스마트 토큰 관리
  echo "🔄 [TOKEN] Checking token validity..."
  # AUTH_COOKIE 모드가 아니고 ACCESS_TOKEN이 필요할 때만 토큰 관리
  if [[ -n "$AUTH_COOKIE" && -z "${ACCESS_TOKEN:-}" ]]; then
    echo "✅ AUTH_COOKIE 모드: 토큰 갱신 불필요"
    source "$_ROOT/config/env.sh"
    # CURL_OPTS 업데이트 (AUTH_COOKIE 모드)
    CURL_OPTS=(
      -ks
      -H "Content-Type: application/json"
      -H "X-Project-Id: $PROJECT_ID"
      -H "X-Provider-Id: $PROVIDER_ID"
      -H "Cookie: $AUTH_COOKIE"
    )
  elif bash "$SCRIPT_DIR/cb_token_refresh.sh" ensure_valid_token; then
    echo "✅ 토큰 상태 확인 완료"
    # 환경변수 재로드 (최신 토큰 반영)
    source "$_ROOT/config/env.sh"
    # CURL_OPTS 업데이트 (인증 모드에 따라 적절한 헤더 추가)
    CURL_OPTS=(
      -ks
      -H "Content-Type: application/json"
      -H "X-Project-Id: $PROJECT_ID"
      -H "X-Provider-Id: $PROVIDER_ID"
    )
    # ACCESS_TOKEN이 있으면 Bearer 우선 (env 잔여 AUTH_COOKIE보다 우선)
    if [[ -n "$ACCESS_TOKEN" ]]; then
      CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
    elif [[ -n "$AUTH_COOKIE" ]]; then
      CURL_OPTS+=(-H "Cookie: $AUTH_COOKIE")
    fi
  else
    echo "❌ 토큰 확인 실패, 삭제를 건너뜀"
    ((fail++))
    failed_steps+=("$desc")
    echo "❌ 삭제 실패: 토큰 확인 실패" >&2
    echo ""
    return
  fi

  # DELETE 요청 실행
  resp=$(curl -s "${CURL_OPTS[@]}" -X DELETE "$url" -d "$data")

  # 디버깅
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
    # 비동기 처리 완료 대기
    echo "⏳ 비동기 처리 완료 대기 중... (5초)"
    sleep 5
  # 2. 부분 성공: 성공 카운트 ≥ 1, 실패 > 0
  elif (( succ >= 1 && failc > 0 )); then
    ((success++))
    echo "→ 부분 삭제 성공: successCount=$succ, failedCount=$failc"
    echo "⏳ 비동기 처리 완료 대기 중... (5초)"
    sleep 5
  # 3. 실패: 성공 카운트 0 또는 -1
  else
    ((fail++))
    failed_steps+=("$desc")
    echo "❌ 삭제 실패: successCount=$succ, failedCount=$failc" >&2
  fi

  echo ""
}

# Swift 리소스 삭제 함수
delete_swift_resources() {
  local script_start_time="${1:-$(date +%s)}"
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

  local total=0 success=0 fail=0
  local -a failed_steps=()

  # ids.env 파일은 이미 cb_main.sh에서 로드됨

  echo "🗑️ Swift 리소스 삭제 시작"
  echo ""

  # [1] 볼륨 백업 스케줄 삭제
  if [[ -n "$SWIFT_BACKUP_SCHEDULE_ID" ]]; then
    delete_and_count "볼륨 백업 스케줄 삭제" \
      "$DOMAIN/block-storage/volumes/backups-schedule" \
      "{\"scheduleIds\":[\"$SWIFT_BACKUP_SCHEDULE_ID\"]}"
  else
    echo "⚠️ 삭제할 백업 스케줄이 없음"
    echo ""
  fi

  # [2] 복원된 인스턴스 삭제
  if [[ -n "$SWIFT_RESTORED_INSTANCE_ID" ]]; then
    delete_and_count "복원된 인스턴스 삭제" \
      "$DOMAIN/compute/servers" \
      "{\"serverIds\":[\"$SWIFT_RESTORED_INSTANCE_ID\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  else
    echo "⚠️ 삭제할 복원된 인스턴스가 없음"
    echo ""
  fi

  # [3] Swift 원본 인스턴스 삭제
  if [[ -n "$SWIFT_INSTANCE_ID" ]]; then
    delete_and_count "Swift 원본 인스턴스 삭제" \
      "$DOMAIN/compute/servers" \
      "{\"serverIds\":[\"$SWIFT_INSTANCE_ID\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  else
    echo "⚠️ 삭제할 Swift 원본 인스턴스가 없음"
    echo ""
  fi

  # [4] 복원된 볼륨 삭제
  if [[ -n "$SWIFT_RESTORED_VOLUME_ID" ]]; then
    echo "⏳ 인스턴스 삭제 후 안정화 대기 중..."; sleep 5; echo " (5초 대기 완료)"
    delete_and_count "복원된 볼륨 삭제" \
      "$DOMAIN/block-storage/volumes" \
      "{\"volumeIds\":[\"$SWIFT_RESTORED_VOLUME_ID\"]}"
  else
    echo "⚠️ 삭제할 복원된 볼륨이 없음"
    echo ""
  fi

  # [5] 볼륨 백업 삭제 (수동 백업) - 마지막으로 이동
  if [[ -n "$SWIFT_BACKUP_ID" ]]; then
    echo "⏳ 모든 리소스 삭제 후 안정화 대기 중..."; sleep 10; echo " (10초 대기 완료)"
    delete_and_count "볼륨 백업 삭제 (수동 백업)" \
      "$DOMAIN/block-storage/volumes/backups" \
      "{\"backupIds\":[\"$SWIFT_BACKUP_ID\"]}"
  else
    echo "⚠️ 삭제할 수동 백업이 없음"
    echo ""
  fi

  # 결과 요약
  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))
  local hours=$((elapsed / 3600))
  local minutes=$(((elapsed % 3600) / 60))
  local seconds=$((elapsed % 60))

  # stdout 복원
  exec 1>&3 3>&-

  # 최종 결과 출력
  echo ""
  echo "=🗑️ Swift 리소스 삭제 요약 ==================="
  echo "Timestamp       : $(date '+%Y-%m-%d %H:%M:%S')"
  echo "Elapsed Time    : $(printf "%02d:%02d:%02d" $hours $minutes $seconds)"
  echo "Total           : $total ( ** Success Rate: $(( success * 100 / total ))%"
  echo "Passed          :  $success"
  echo "Failed          :  $fail"
  echo ""

  if [[ $fail -gt 0 ]]; then
    echo "❌ Failed Test Items:"
    for step in "${failed_steps[@]}"; do
      echo " - $step"
    done
  fi
  echo "======================================================================"
  read -rp "Press Enter to continue..."
}
