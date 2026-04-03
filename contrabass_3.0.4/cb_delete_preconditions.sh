#!/bin/bash
# Contrabass 사전조건 리소스 삭제 스크립트
# cb_2_delete.sh와 동일한 구조로 사전조건 리소스만 삭제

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

## 라우터 정적경로 설정 해제 (put으로 설정되어, 따로 정의됨)
remove_static_route_from_router() {
  ((total++))  # 🔁 총 시도 횟수 증가

  echo "🚫 [0] Static Route 삭제"

  [[ -z "$ROUTER_ID" ]] && echo "❌ ROUTER_ID 비어 있음" && ((fail++)) && failed_steps+=("Static Route 삭제") && return 1
  [[ -z "$STATIC_PORT_IP" ]] && echo "❌ STATIC_PORT_IP 비어 있음" && ((fail++)) && failed_steps+=("Static Route 삭제") && return 1

  local resp
  resp=$(curl -s "${CURL_OPTS[@]}" -X PUT "$DOMAIN/network/routers/${ROUTER_ID}/remove-extraroutes" -d '{
    "router": {
      "routes": [{
        "destination": "100.100.100.100/24",
        "nexthop": "'"$STATIC_PORT_IP"'"
      }]
    }
  }')

  local code
  code=$(echo "$resp" | jq -r '.returnCode // .status // empty')

  if [[ "$code" == "200" || "$code" == 200 || "$code" == "COMMON_OK" ]]; then
    ((success++))
    echo "✅ Static Route 삭제 성공 (returnCode=$code)"
    echo "⏳ 비동기 처리 완료 대기 중... (3초)"
    sleep 3
    return 0
  else
    ((fail++))
    failed_steps+=("Static Route 삭제")
    echo "⚠️ 응답 내용: $resp"
    echo "❌ Static Route 삭제 실패 (code: $code)"
    return 1
  fi
}

delete_preconditions_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  # 파일명 및 로그 설정
  IDS_FILE="$SCRIPT_DIR/ids.env"
  LOG_FILE="$SCRIPT_DIR/../logs/cb_delete_preconditions_${TIMESTAMP}.log"

  # logs 디렉토리가 없으면 생성
  mkdir -p "$(dirname "$LOG_FILE")"

  # 로그 파일 초기화 또는 분리선 추가
  if [[ ! -f "$LOG_FILE" ]]; then
    echo "==================== New Preconditions Delete Log Created ====================" >> "$LOG_FILE"
  else
    echo "" >> "$LOG_FILE"
    echo "-------------------- New Preconditions Delete Run --------------------" >> "$LOG_FILE"
  fi
  echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')" >> "$LOG_FILE"
  echo "" >> "$LOG_FILE"

  # delete_preconditions_resources 함수의 출력을 로그 파일과 화면에 동시 출력
  exec 3>&1  # 원래 stdout을 fd 3에 백업
  exec > >(tee -a "$LOG_FILE") 2>&1

  # 필수 파일 존재 확인
  if [[ ! -f "$IDS_FILE" ]]; then
    echo "❌ ids.env 파일이 존재하지 않습니다."
    return 1
  fi

  echo "🧹 사전조건 리소스 삭제 시작"
  echo "----------------------------------------------------------------------"

  # 통계 변수 초기화
  total=0
  success=0
  fail=0
  failed_steps=()

  # ids.env 파일에서 변수들 로드
  source "$IDS_FILE"

  # Static Route 삭제 (다른 리소스보다 먼저 실행)
  echo "🚫 [0] Static Route 삭제 시작"
  remove_static_route_from_router

  # 사전조건 리소스 삭제 대상 목록
  # 볼륨 타입은 사전조건에서 생성한 PRECONDITION_VOLUME_TYPE_ID 만 삭제 (선택용 VOLUME_TYPE_ID 는 삭제하지 않음)
  local deletes=(
    "🗑️ [1] Volume Group 삭제: $VOLUME_GROUP_ID|$DOMAIN/block-storage/volume-groups|{\"volumeGroupIds\":[\"$VOLUME_GROUP_ID\"]}"
    "🗑️ [2] Volume Group Type 삭제: $VOLUME_GROUP_TYPE_ID|$DOMAIN/block-storage/volume-group-types|{\"volumeGroupTypeIds\":[\"$VOLUME_GROUP_TYPE_ID\"]}"
  )
  if [[ -n "${PRECONDITION_VOLUME_TYPE_ID:-}" && "$PRECONDITION_VOLUME_TYPE_ID" != "null" ]]; then
    deletes+=(
      "🗑️ [3] VolumeType 삭제 (사전조건 생성분): $PRECONDITION_VOLUME_TYPE_ID|$DOMAIN/block-storage/volumes/volume-type|{\"volumeTypeIds\":[\"$PRECONDITION_VOLUME_TYPE_ID\"]}"
    )
  else
    echo "ℹ️  [3] VolumeType 삭제 생략 — ids.env에 PRECONDITION_VOLUME_TYPE_ID 없음 (선택용 VOLUME_TYPE_ID는 삭제 대상 아님)"
    echo ""
  fi
  deletes+=(
    "🗑️ [4] Keypair 삭제: $KEYPAIR_NAME|$DOMAIN/compute/keypairs|{\"keypairNames\":[\"$KEYPAIR_NAME\"]}"
    "🗑️ [5] Flavor 삭제: $FLAVOR_ID|$DOMAIN/compute/flavors|{\"flavorIds\":[\"$FLAVOR_ID\"]}"
    "🗑️ [6] Migration Flavor 삭제: $MIG_FLAVOR_ID|$DOMAIN/compute/flavors|{\"flavorIds\":[\"$MIG_FLAVOR_ID\"]}"
    "🗑️ [7] Non-Stop Flavor 삭제: $NONSTOP_FLAVOR_ID|$DOMAIN/compute/flavors|{\"flavorIds\":[\"$NONSTOP_FLAVOR_ID\"]}"
    "🗑️ [8] STATIC Port 삭제: $PORT_ID|$DOMAIN/network/ports|{\"portIds\":[\"$PORT_ID\"]}"
    "🗑️ [9] 추가 STATIC Port 삭제: $ADDITIONAL_PORT_ID|$DOMAIN/network/ports|{\"portIds\":[\"$ADDITIONAL_PORT_ID\"]}"
    "🗑️ [10] Router STATIC Interface 제거: $ROUTER_ID|$DOMAIN/network/routers/$ROUTER_ID/remove-router-interface|{\"subnetId\":\"$STATIC_SUBNET_ID\"}"
    "🗑️ [11] Router DHCP Interface 제거: $ROUTER_ID|$DOMAIN/network/routers/$ROUTER_ID/remove-router-interface|{\"subnetId\":\"$DHCP_SUBNET_ID\"}"
    "🗑️ [12] Router 삭제: $ROUTER_ID|$DOMAIN/network/routers|{\"routerIds\":[\"$ROUTER_ID\"]}"
    "🗑️ [13] DHCP Subnet 삭제: $DHCP_SUBNET_ID|$DOMAIN/network/subnets|{\"subnetIds\":[\"$DHCP_SUBNET_ID\"]}"
    "🗑️ [14] STATIC Subnet 삭제: $STATIC_SUBNET_ID|$DOMAIN/network/subnets|{\"subnetIds\":[\"$STATIC_SUBNET_ID\"]}"
    "🗑️ [15] DHCP Network 삭제: $DHCP_NETWORK_ID|$DOMAIN/network/networks|{\"networkIds\":[\"$DHCP_NETWORK_ID\"]}"
    "🗑️ [16] STATIC Network 삭제: $STATIC_NETWORK_ID|$DOMAIN/network/networks|{\"networkIds\":[\"$STATIC_NETWORK_ID\"]}"
    "🗑️ [17] Security Group 삭제: $SG_ID|$DOMAIN/network/security-groups?ownerProjectId=$PROJECT_ID|{\"securityGroupIds\":[\"$SG_ID\"]}"
  )

  # 각 리소스에 대해 DELETE 요청 수행
  for entry in "${deletes[@]}"; do
    IFS='|' read -r desc url data <<<"$entry"
    
    # 라우터 인터페이스 제거는 PUT 요청으로 처리
    if [[ "$desc" == *"Interface 제거"* ]]; then
      ((total++))  # 총 시도 횟수 증가
      local resp
      resp=$(curl -s "${CURL_OPTS[@]}" -X PUT "$url" -d "$data")
      local return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // empty')
      if [[ "$return_code" == "200" ]]; then
        ((success++))
        echo "→ $desc 성공"
      else
        ((fail++))
        failed_steps+=("$desc")
        echo "❌ $desc 실패: $return_code" >&2
      fi
      echo ""
    else
      delete_and_count "$desc" "$url" "$data"
    fi
    
    # 키페어 삭제 시 PEM 파일도 삭제
    [[ "$desc" == *"Keypair"* ]] && rm -f "./${KEYPAIR_NAME}.pem"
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
  echo "=🔧 사전조건 리소스 삭제 완료 ==================================="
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
    echo "=🔧 사전조건 리소스 삭제 완료 ==================================="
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
  delete_preconditions_resources
fi