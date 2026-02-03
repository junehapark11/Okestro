#!/bin/bash
# Contrabass Barbican 리소스 삭제 스크립트
# cb_delete_octavia.sh와 동일한 구조로 Barbican 리소스만 삭제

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

  # 디버깅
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
    echo ""
    return
  fi

  # 2. 실패 조건: 실패 카운트 ≥ 1
  if (( failc >= 1 )); then
    ((fail++))
    failed_steps+=("$desc")
    echo "❌ 삭제 실패: failedCount=$failc" >&2
    echo "   응답: $resp" >&2
    echo ""
    return
  fi

  # 3. 기타 경우: HTTP 상태 코드로 판단
  case "$code" in
    "200"|"204")
      ((success++))
      echo "→ 삭제 성공: HTTP $code"
      ;;
    "404")
      ((success++))
      echo "→ 삭제 성공: 이미 삭제됨 (404)"
      ;;
    *)
      ((fail++))
      failed_steps+=("$desc")
      echo "❌ 삭제 실패: HTTP $code" >&2
      echo "   응답: $resp" >&2
      ;;
  esac

  echo ""
}

delete_barbican_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_delete_barbican_${TIMESTAMP}.log"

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

  echo "🗑️ [Barbican] 리소스 삭제 시작"
  echo "📅 삭제 시간: $(date '+%Y-%m-%d %H:%M:%S')"
  echo ""

  # 삭제 대상 리소스 목록 (의존성 순서 고려)
  local deletes=()
  
  # 인스턴스 삭제 목록 추가 (Octavia 스크립트와 동일한 방식)
  deletes+=("🗑️ [1] Barbican 인스턴스 1 삭제: $BARBICAN_INSTANCE1_ID|$DOMAIN/compute/servers|INSTANCE_DELETE")
  deletes+=("🗑️ [2] Barbican 인스턴스 2 삭제: $BARBICAN_INSTANCE2_ID|$DOMAIN/compute/servers|INSTANCE_DELETE")
  
  # 로드밸런서 ID가 있으면 삭제 목록에 추가
  if [[ -n "$BARBICAN_LOAD_BALANCER_ID" && "$BARBICAN_LOAD_BALANCER_ID" != "null" && "$BARBICAN_LOAD_BALANCER_ID" != "" ]]; then
    deletes+=("🗑️ [3] 로드밸런서 삭제: $BARBICAN_LOAD_BALANCER_ID|$DOMAIN/load-balancer/loadbalancers|DELETE")
  else
    echo "⚠️ 로드밸런서 ID가 없어 로드밸런서 삭제를 건너뜁니다."
  fi
  
  # SSL 인증서 Secret ID가 있으면 삭제 목록에 추가
  if [[ -n "$BARBICAN_SECRET_ID" && "$BARBICAN_SECRET_ID" != "null" && "$BARBICAN_SECRET_ID" != "" ]]; then
    deletes+=("🗑️ [4] SSL 인증서 Secret 삭제: $BARBICAN_SECRET_ID|$DOMAIN/key-manager/secret|SECRET_DELETE")
  else
    echo "⚠️ SSL 인증서 Secret ID가 없어 Secret 삭제를 건너뜁니다."
  fi

  # 각 리소스에 대해 DELETE 요청 수행
  for entry in "${deletes[@]}"; do
    IFS='|' read -r desc url data <<<"$entry"
    
    # Instance 삭제는 특별 처리 (Octavia 스크립트와 동일)
    if [[ "$data" == "INSTANCE_DELETE" ]]; then
      # 인스턴스 ID 추출 (desc에서 ID 추출)
      local instance_id=""
      if [[ "$desc" == *"Barbican 인스턴스 1"* ]]; then
        instance_id="$BARBICAN_INSTANCE1_ID"
      elif [[ "$desc" == *"Barbican 인스턴스 2"* ]]; then
        instance_id="$BARBICAN_INSTANCE2_ID"
      fi
      
      # ID가 비어있으면 건너뛰기
      if [[ -z "$instance_id" || "$instance_id" == "null" ]]; then
        echo "⚠️ $desc - ID가 없어 건너뜁니다."
        continue
      fi
      
      # 인스턴스 삭제 페이로드 생성
      local delete_payload="{\"serverIds\":[\"$instance_id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
      delete_and_count "$desc" "$url" "$delete_payload"
    elif [[ "$data" == "SECRET_DELETE" ]]; then
      # Secret 삭제는 특별 처리 (API 문서: DELETE /key-manager/secret, Body: {"secretIds": ["string"]})
      local secret_id=""
      if [[ "$desc" == *"SSL 인증서 Secret"* ]]; then
        secret_id="$BARBICAN_SECRET_ID"
      fi
      
      # ID가 비어있으면 건너뛰기
      if [[ -z "$secret_id" || "$secret_id" == "null" ]]; then
        echo "⚠️ $desc - ID가 없어 건너뜁니다."
        continue
      fi
      
      # Secret 삭제 페이로드 생성 (API 문서에 따름)
      local secret_delete_payload="{\"secretIds\":[\"$secret_id\"]}"
      delete_and_count "$desc" "$url" "$secret_delete_payload"
    # 로드밸런서 삭제는 특별한 페이로드 필요
    elif [[ "$desc" == *"로드밸런서 삭제"* ]]; then
      local lb_delete_payload="{\"loadbalancerIds\":[\"$BARBICAN_LOAD_BALANCER_ID\"]}"
      delete_and_count "$desc" "$url" "$lb_delete_payload"
    else
      # 기타 리소스는 일반 DELETE
      delete_and_count "$desc" "$url" "$data"
    fi
  done

  # ============================================================================
  # 최종 결과 출력
  # ============================================================================

  exec >&3 3>&-

  local script_end_time=$(date +%s)
  local duration=$((script_end_time - script_start_time))

  echo ""
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "  🎯 BARBICAN 리소스 삭제 완료"
  echo ""
  echo "  📊 실행 결과:"
  echo "    ✅ 성공: $success/$total"
  echo "    ❌ 실패: $fail/$total"
  echo "  ⏱️  총 소요 시간: ${duration}초"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

  if [[ $fail -gt 0 ]]; then
    echo ""
    echo "❌ 실패한 항목들:"
    for step in "${failed_steps[@]}"; do
      echo "   • $step"
    done
    echo ""
    echo "Press Enter to continue..."
    read -r
    return 1
  else
    echo ""
    echo "🎉 모든 Barbican 리소스가 성공적으로 삭제되었습니다!"
    echo ""
    echo "Press Enter to continue..."
    read -r
    return 0
  fi
}
