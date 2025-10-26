#!/bin/bash
# Contrabass Nova2 리소스 삭제 스크립트
# - Nova2에서 생성한 인스턴스들만 삭제

# 현재 스크립트 기준 경로 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

# 공통 함수 로드
source "$SCRIPT_DIR/cb_common.sh"

# ids.env 파일은 이미 cb_main.sh에서 로드됨

# =============================================================================
# 전역 변수 및 카운터 초기화
# =============================================================================
total=0
success=0
fail=0
failed_steps=()

# =============================================================================
# delete_and_count(): 리소스 삭제 및 결과 집계
# =============================================================================
delete_and_count() {
  local desc="$1"
  local url="$2"
  local data="$3"
  local resp code succ failc
  ((total++))  # 총 시도 횟수 증가

  echo "➡️ $desc"
  
  # 스마트 토큰 관리
  echo "🔄 [TOKEN] Checking token validity..."
  if bash "$SCRIPT_DIR/cb_token_refresh.sh" ensure_valid_token; then
    echo "✅ 토큰 상태 확인 완료"
    # 환경변수 재로드 (최신 토큰 반영)
    source "$SCRIPT_DIR/env.sh"
    # CURL_OPTS 업데이트 (최신 토큰 반영)
    CURL_OPTS=(
      -ks
      -H "Content-Type: application/json"
      -H "X-Project-Id: $PROJECT_ID"
      -H "X-Provider-Id: $PROVIDER_ID"
      -H "Authorization: Bearer $ACCESS_TOKEN"
    )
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

  # 응답이 없거나 curl 실패 시 실패로 처리
  if [[ -z "$resp" ]]; then
    ((fail++))
    failed_steps+=("$desc")  # 실패 항목 기록
    echo "❌ 삭제 실패: 응답 없음 (curl 실패 또는 빈 응답)" >&2
    echo ""
    return
  fi

  # 응답에서 상태 코드와 성공/실패 카운트 파싱
  code=$(jq -r 'if .returnCode then (.returnCode|tostring) elif .returnMessage then .returnMessage else empty end' <<<"$resp")
  succ=$(jq -r '.data.successCount // -1' <<<"$resp")
  failc=$(jq -r '.data.failedCount  // -1' <<<"$resp")

  # 1. 성공 조건: 성공 카운트 ≥ 1, 실패 0
  if (( succ >= 1 && failc == 0 )); then
    ((success++))
    echo "→ 삭제 성공: successCount=$succ"
    echo "⏳ 비동기 처리 완료 대기 중... (5초)"
    sleep 5
  # 2. 부분 성공 조건: 성공 카운트 ≥ 1, 실패 카운트 ≥ 1
  elif (( succ >= 1 && failc >= 1 )); then
    ((fail++))
    failed_steps+=("$desc")
    echo "❌ 삭제 부분 성공: successCount=$succ, failedCount=$failc" >&2
    echo "⏳ 비동기 처리 완료 대기 중... (5초)"
    sleep 5
  # 3. 실패 조건: 성공 카운트 0, 실패 카운트 ≥ 1 또는 기타 오류
  elif (( failc >= 1 || succ == 0 )); then
    ((fail++))
    failed_steps+=("$desc")
    echo "❌ 삭제 실패: failedCount=$failc, returnCode=$code" >&2
    echo "   → 응답 내용: $resp" >&2
  else # 기타 알 수 없는 응답
    ((fail++))
    failed_steps+=("$desc")
    echo "❌ 삭제 실패: 알 수 없는 응답 (returnCode=$code)" >&2
    echo "   → 응답 내용: $resp" >&2
  fi
  echo ""
}

# Nova2 리소스 삭제 함수
delete_nova2_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_delete_nova2_${TIMESTAMP}.log"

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

  echo "🗑️ Nova2 리소스 삭제 시작"
  echo ""

  # [1] 복제 인스턴스 삭제 (NOVA2_INSTANCE2_ID)
  if [[ -n "$NOVA2_INSTANCE2_ID" && "$NOVA2_INSTANCE2_ID" != "null" ]]; then
    delete_and_count "복제 인스턴스 삭제" "$DOMAIN/compute/servers" "{\"serverIds\":[\"$NOVA2_INSTANCE2_ID\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  else
    echo "⚠️ 삭제할 복제 인스턴스가 없음 (NOVA2_INSTANCE2_ID: $NOVA2_INSTANCE2_ID)"
  fi

  # [2] 원본 인스턴스 삭제 (NOVA2_INSTANCE1_ID)
  if [[ -n "$NOVA2_INSTANCE1_ID" && "$NOVA2_INSTANCE1_ID" != "null" ]]; then
    delete_and_count "원본 인스턴스 삭제" "$DOMAIN/compute/servers" "{\"serverIds\":[\"$NOVA2_INSTANCE1_ID\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  else
    echo "⚠️ 삭제할 원본 인스턴스가 없음 (NOVA2_INSTANCE1_ID: $NOVA2_INSTANCE1_ID)"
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
  echo "=🗑️ Nova2 리소스 삭제 요약 ==================="
  echo "Timestamp       : $(date '+%Y-%m-%d %H:%M:%S')"
  echo "Elapsed Time    : $(printf "%02d:%02d:%02d" $hours $minutes $seconds)"
  echo "Total           : $total"
  echo "Passed          :  $success"
  echo "Failed          :  $fail"
  echo ""

  if [[ $fail -gt 0 ]]; then
    echo "❌ Failed Delete Items:"
    for step in "${failed_steps[@]}"; do
      echo " - $step"
    done
  fi
  echo "======================================================================"
  read -rp "Press Enter to continue..."
}
