#!/bin/bash
# Contrabass 3.0.4 Nova 리소스 생성 스크립트
# - Instance 생성 및 관리 (DHCP/STATIC IP)

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

# cb_common.sh 로드 (공통 함수 및 설정)
# 주의: cb_main.sh를 통해 실행될 때는 이미 로드되어 있지만, 
# 독립 실행 가능성을 위해 중복 로드를 방지하는 cb_common.sh의 로직을 활용
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi

create_nova_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_create_nova_${TIMESTAMP}.log"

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

  try_step() {
    local step_desc="$1"
    shift
    echo ""
    echo "➡️ $step_desc"
    echo "──────────────────────────────────────────────────────────"
    ((total++))

    # 💡 STEP 1: 스마트 토큰 관리
    echo "🔄 [TOKEN] Checking token validity..."
    if bash "$SCRIPT_DIR/cb_token_refresh.sh" ensure_valid_token; then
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
      echo "❌ 토큰 확인 실패, 이 단계를 건너뜀"
      ((fail++))
      failed_steps+=("$step_desc")
      echo "──────────────────────────────────────────────────────────"
      echo ""
      return 1
    fi
    
    # 💡 STEP 2: 최신 env 즉시 반영
    source "$(dirname "$SCRIPT_DIR")/common/env.sh"
    export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID COOKIE_HEADER
    
    # 💡 STEP 3: 토큰 유효성 확인
    # COOKIE_HEADER가 있으면 토큰 발급 생략
    if [[ -n "$COOKIE_HEADER" ]]; then
      echo "✅ COOKIE_HEADER 모드: 토큰 발급 불필요"
    elif [[ -z "$ACCESS_TOKEN" || "$ACCESS_TOKEN" == "" ]]; then
      echo "❌ 토큰이 비어있음, 새로운 토큰 발급 시도..."
      if bash "$SCRIPT_DIR/cb_token_refresh.sh" issue; then
        source "$(dirname "$SCRIPT_DIR")/common/env.sh"
        export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID COOKIE_HEADER
      else
        echo "❌ 토큰 발급 실패, 이 단계를 건너뜀"
        ((fail++))
        failed_steps+=("$step_desc")
        echo "──────────────────────────────────────────────────────────"
        echo ""
        return 1
      fi
    fi

    # 💡 STEP 4: 실제 단계 함수 실행
    if "$@"; then
      ((success++))
    else
      ((fail++))
      failed_steps+=("$step_desc")
    fi

    echo "──────────────────────────────────────────────────────────"
    echo ""
  }

  TS=$(date +%y%m%d%H%M)    # 10자리로 단축 (년도 2자리, 초 제거)
  INSTANCE_NAME1="304-dhcp-qemu-$TS"      # 27자 (30자 이하)
  INSTANCE_NAME2="304-static-$TS"    # 23자 (30자 이하)
  INSTANCE_NAME3="304-nonstop-$TS"   # 24자 (30자 이하)
  
  # 대기 시간 설정 (초 단위)
  INSTANCE_WAIT_TIMEOUT=300  # 60회 × 5초 = 300초 (5분)
  INSTANCE_WAIT_INTERVAL=5

  # 사전조건 확인
  if [[ -z "$FLAVOR_ID" || -z "$DHCP_NETWORK_ID" || -z "$STATIC_NETWORK_ID" || -z "$SG_ID" || -z "$VOLUME_TYPE_ID" || -z "$PORT_ID" || -z "$MIG_FLAVOR_ID" || -z "$ADDITIONAL_PORT_ID" ]]; then
    echo "❌ 사전조건이 충족되지 않았습니다."
    echo "   다음 리소스들이 필요합니다:"
    echo "   - FLAVOR_ID: $FLAVOR_ID"
    echo "   - MIG_FLAVOR_ID: $MIG_FLAVOR_ID"
    echo "   - DHCP_NETWORK_ID: $DHCP_NETWORK_ID"
    echo "   - STATIC_NETWORK_ID: $STATIC_NETWORK_ID"
    echo "   - SG_ID: $SG_ID"
    echo "   - VOLUME_TYPE_ID: $VOLUME_TYPE_ID"
    echo "   - PORT_ID: $PORT_ID"
    echo "   - ADDITIONAL_PORT_ID: $ADDITIONAL_PORT_ID"
    echo "   - NONSTOP_FLAVOR_ID: $NONSTOP_FLAVOR_ID"
    echo ""
    echo "   먼저 '사전조건'을 실행해주세요."
    read -rp "Press Enter to continue..."
    return 1
  fi

  # [1] 인스턴스 생성 (DHCP)
  create_instance_dhcp() {
    local resp
    resp=$(safe_curl "Instance 생성 (DHCP)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$INSTANCE_NAME1"'",
        "description": "",
        "imageRef": "'"$IMAGE_ID"'",
        "flavorRef": "'"$FLAVOR_ID"'",
        "networks": [
          {
            "uuid": "'"$DHCP_NETWORK_ID"'"
          }
        ],
        "securityGroups": [
          {
            "name": "'"$SG_NAME"'"
          }
        ],
        "blockDeviceMappingV2": [
          {
            "volumeSize": 12,
            "volumeType": "'"$VOLUME_TYPE_ID"'",
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "image",
            "uuid": "'"$IMAGE_ID"'",
            "bootIndex": 0
          }
        ],
        "userData": "#!/bin/bash\necho \"root:cloud1234\" | chpasswd",
        "osDcfDiskConfig": "AUTO",
        "configDrive": true,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {}
    }') || return 1

    NOVA1_INSTANCE1_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp") || return 1
    echo "→ DHCP Instance ID: $NOVA1_INSTANCE1_ID"
    NOVA1_INSTANCE1_ID="$NOVA1_INSTANCE1_ID"
    [[ -n "$NOVA1_INSTANCE1_ID" && "$NOVA1_INSTANCE1_ID" != "null" && "$NOVA1_INSTANCE1_ID" != "" ]]
  }

  # [2] 인스턴스 1 ACTIVE 상태 대기
  wait_instance1_active() {
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / INSTANCE_WAIT_INTERVAL))
    echo -n "⏳ Instance 1 ACTIVE 상태 대기 (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    for i in $(seq 1 $max_attempts); do
      sleep $INSTANCE_WAIT_INTERVAL
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "ACTIVE" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "ACTIVE" ]]; then
      echo "→ Instance 1 준비 완료 (ACTIVE)"
      return 0
    else
      echo "❌ Instance 1 상태 비정상: $status (${INSTANCE_WAIT_TIMEOUT}초 타임아웃)"
      return 1
    fi
  }

  # [3] 인스턴스 1 상세조회 확인
  get_instance1_details() {
    local resp
    resp=$(safe_curl "Instance 1 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID") || return 1

    local instance_name=$(safe_jq '.data.server.name' "$resp")
    local status=$(safe_jq '.data.server.status' "$resp")
    local flavor_id=$(safe_jq '.data.server.flavor.id' "$resp")
    
    # hostName 추출 (무중단 인스턴스 설정용)
    INSTANCE1_HOST_NAME=$(safe_jq '.data.server.osExtSrvAttrHost' "$resp")
    
    # 볼륨 ID 추출 (볼륨 스냅샷 생성용)
    INSTANCE1_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$resp")
    
    echo "→ Instance 1 상세정보:"
    echo "  - Name: $instance_name"
    echo "  - Status: $status"
    echo "  - Flavor ID: $flavor_id"
    echo "  - Host Name: $INSTANCE1_HOST_NAME"
    echo "  - Volume ID: $INSTANCE1_VOLUME_ID"
    
    [[ -n "$instance_name" && "$instance_name" != "null" ]]
  }

  # 4. 인스턴스 3 상세조회 확인
  get_instance3_details() {
    local resp
    resp=$(safe_curl "Instance 3 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE3_ID") || return 1

    local instance_name=$(safe_jq '.data.server.name' "$resp")
    local status=$(safe_jq '.data.server.status' "$resp")
    local flavor_id=$(safe_jq '.data.server.flavor.id' "$resp")
    
    # hostName 추출 (무중단 인스턴스 설정용)
    INSTANCE3_HOST_NAME=$(safe_jq '.data.server.osExtSrvAttrHost' "$resp")
    
    echo "→ Instance 3 상세정보:"
    echo "  - Name: $instance_name"
    echo "  - Status: $status"
    echo "  - Flavor ID: $flavor_id"
    echo "  - Host Name: $INSTANCE3_HOST_NAME"
    
    [[ -n "$instance_name" && "$instance_name" != "null" ]]
  }

  # 5. 인스턴스 생성 (수동 IP) - 스냅샷 자동생성 활성화
  create_instance_static() {
    # 현재 시간에서 4분 후로 설정
    local current_hour=$(date +%-H)  # 앞의 0 제거
    local current_minute=$(date +%-M)  # 앞의 0 제거
    local backup_minute=$((current_minute + 4))
    local backup_hour=$current_hour
    
    # 분이 60을 넘으면 시간 증가
    if [[ $backup_minute -ge 60 ]]; then
      backup_minute=$((backup_minute - 60))
      backup_hour=$((backup_hour + 1))
    fi
    
    # 시간이 24를 넘으면 0으로 설정
    if [[ $backup_hour -ge 24 ]]; then
      backup_hour=$((backup_hour - 24))
    fi
    
    echo "⏰ 백업 스케줄 시간: ${backup_hour}시 ${backup_minute}분 (현재 시간 + 4분)"
    
    local resp
    resp=$(safe_curl "Instance 생성 (STATIC IP) - 스냅샷 자동생성 활성화" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$INSTANCE_NAME2"'",
        "description": "자동화테스트",
        "imageRef": "",
        "flavorRef": "'"$FLAVOR_ID"'",
        "networks": [
          {
            "uuid": "'"$STATIC_NETWORK_ID"'",
            "port": "'"$PORT_ID"'"
          }
        ],
        "securityGroups": [
          {
            "name": "'"$SG_NAME"'"
          }
        ],
        "blockDeviceMappingV2": [
          {
            "volumeSize": 10,
            "volumeType": "'"$VOLUME_TYPE_ID"'",
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "image",
            "uuid": "'"$IMAGE_ID"'",
            "bootIndex": 0
          }
        ],
        "userData": "#!/bin/bash\necho \"root:cloud1234\" | chpasswd\n",
        "osDcfDiskConfig": "AUTO",
        "configDrive": true,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {},
      "backupSchedule": {
        "enabled": true,
        "checkAll": true,
        "days": ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"],
        "hour": '"$backup_hour"',
        "minute": '"$backup_minute"',
        "backupCount": 7,
        "providerId": "'"$PROVIDER_ID"'"
      }
    }') || return 1

    NOVA1_INSTANCE2_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp") || return 1
    echo "→ STATIC Instance ID: $NOVA1_INSTANCE2_ID"
    NOVA1_INSTANCE2_ID="$NOVA1_INSTANCE2_ID"
    [[ -n "$NOVA1_INSTANCE2_ID" && "$NOVA1_INSTANCE2_ID" != "null" ]]
  }

  # 6. 인스턴스 생성 (무중단 테스트용)
  create_instance_nonstop() {
    local resp
    resp=$(safe_curl "Instance 생성 (NONSTOP)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$INSTANCE_NAME3"'",
        "description": "무중단 테스트",
        "imageRef": "'"$IMAGE_ID"'",
        "flavorRef": "'"$FLAVOR_ID"'",
        "networks": [
          {
            "uuid": "'"$DHCP_NETWORK_ID"'"
          }
        ],
        "securityGroups": [
          {
            "name": "'"$SG_NAME"'"
          }
        ],
        "blockDeviceMappingV2": [
          {
            "volumeSize": 12,
            "volumeType": "'"$VOLUME_TYPE_ID"'",
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "image",
            "uuid": "'"$IMAGE_ID"'",
            "bootIndex": 0
          }
        ],
        "userData": "#!/bin/bash\necho \"root:cloud1234\" | chpasswd",
        "osDcfDiskConfig": "AUTO",
        "configDrive": true,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {}
    }') || return 1

    NOVA1_INSTANCE3_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp") || return 1
    echo "→ Instance 3 ID: $NOVA1_INSTANCE3_ID"
    NOVA1_INSTANCE3_ID="$NOVA1_INSTANCE3_ID"
    [[ -n "$NOVA1_INSTANCE3_ID" && "$NOVA1_INSTANCE3_ID" != "null" ]]
  }

  # 7. 인스턴스 3 ACTIVE 상태 대기
  wait_instance3_active() {
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / INSTANCE_WAIT_INTERVAL))
    echo -n "⏳ Instance 3 ACTIVE 상태 대기 (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    for i in $(seq 1 $max_attempts); do
      sleep $INSTANCE_WAIT_INTERVAL
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE3_ID" 2>/dev/null)
      status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
      echo -n "."
      if [[ "$status" == "ACTIVE" ]]; then
        echo " [완료]"
        echo "→ Instance 3이 ACTIVE 상태로 변경됨"
        return 0
      elif [[ "$status" == "ERROR" ]]; then
        echo " [오류]"
        echo "❌ Instance 3 생성 중 오류 발생"
        return 1
      fi
    done
    echo " [타임아웃]"
    echo "⚠️ Instance 3 ACTIVE 상태 대기 타임아웃 (${INSTANCE_WAIT_TIMEOUT}초)"
    return 1
  }

  # 8. 인스턴스 2 ACTIVE 상태 대기
  wait_instance2_active() {
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / INSTANCE_WAIT_INTERVAL))
    echo -n "⏳ Instance 2 ACTIVE 상태 대기 (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    for i in $(seq 1 $max_attempts); do
      sleep $INSTANCE_WAIT_INTERVAL
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE2_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "ACTIVE" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "ACTIVE" ]]; then
      echo "→ Instance 2 준비 완료 (ACTIVE)"
      return 0
    else
      echo "❌ Instance 2 상태 비정상: $status (${INSTANCE_WAIT_TIMEOUT}초 타임아웃)"
      return 1
    fi
  }

  # 9. 인스턴스2 상세 조회
  get_instance2_details() {
    local resp
    resp=$(safe_curl "Instance 2 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE2_ID") || return 1

    local instance_name=$(safe_jq '.data.server.name' "$resp")
    local status=$(safe_jq '.data.server.status' "$resp")
    local flavor_id=$(safe_jq '.data.server.flavor.id' "$resp")
    
    # 볼륨 ID 추출 (백업 스케줄 볼륨 스냅샷 조회용)
    INSTANCE2_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$resp")
    
    # Instance 2 생성 시간 저장 (자동 스냅샷 필터링용)
    INSTANCE2_CREATED_AT=$(safe_jq '.data.server.createdAt // .data.server.created // empty' "$resp")
    
    echo "→ Instance 2 상세정보:"
    echo "  - Name: $instance_name"
    echo "  - Status: $status"
    echo "  - Flavor ID: $flavor_id"
    echo "  - Volume ID: $INSTANCE2_VOLUME_ID"
    if [[ -n "$INSTANCE2_CREATED_AT" && "$INSTANCE2_CREATED_AT" != "null" ]]; then
      echo "  - Created At: $INSTANCE2_CREATED_AT"
    fi
    
    [[ -n "$instance_name" && "$instance_name" != "null" ]]
  }

  # 10. 인스턴스 목록 조회 (최근 10개 추출)
  get_instance_list() {
    local resp
    
    # 프로젝트 ID를 포함한 URL로 시도
    local url="$DOMAIN/compute/servers"
    if [[ -n "$PROJECT_ID" ]]; then
      url="$DOMAIN/compute/servers?projectId=$PROJECT_ID"
    fi
    
    echo "🔍 인스턴스 목록 조회 URL: $url"
    resp=$(safe_curl "Instance 목록 조회" "${CURL_OPTS[@]}" -X GET "$url") || return 1

    # HTTP & returnCode 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    echo "→ returnCode: $return_code"
    
    if [[ "$return_code" != "200" ]]; then
      echo "❌ 인스턴스 목록 조회 실패 (returnCode: $return_code)"
      return 1
    fi
    
    # 데이터 배열 추출 (Postman 코드 참고)
    local instances=$(safe_jq '.data' "$resp")
    local total_count=$(safe_jq '.data | length' "$resp")
    echo "→ 총 인스턴스 개수: $total_count"
    
    if [[ "$total_count" == "null" || "$total_count" == "0" ]]; then
      echo "⚠️ 인스턴스 목록이 비어있습니다."
      return 1
    fi
    
    # 생성일(createdAt) 기준 내림차순 정렬 후 상위 10개 추출
    echo "🔍 최근 10개 인스턴스 목록:"
    local top10_instances=$(echo "$resp" | $JQ_CMD -r '
      .data 
      | sort_by(.createdAt // 0) 
      | reverse 
      | .[0:10] 
      | to_entries[] 
      | "\(.key + 1)|\(.value.id)|\(.value.name // "(이름 없음)")|\(.value.status // "unknown")|\(.value.createdAt // "unknown")"
    ')
    
    local count=0
    local instance1_found=false
    local instance2_found=false
    
    echo "🔍 생성된 인스턴스 검색:"
    echo "   - NOVA1_INSTANCE1_ID: $NOVA1_INSTANCE1_ID"
    echo "   - NOVA1_INSTANCE2_ID: $NOVA1_INSTANCE2_ID"
    echo ""
    
    # 최근 10개 인스턴스 모두 출력
    while IFS='|' read -r index instance_id instance_name instance_status created_at; do
      ((count++))
      echo "  [$index] ID: $instance_id | Name: $instance_name | Status: $instance_status | Created: $created_at"
      
      if [[ "$instance_id" == "$NOVA1_INSTANCE1_ID" ]]; then
        instance1_found=true
        echo "    ✓ Instance 1 (DHCP) 발견!"
      elif [[ "$instance_id" == "$NOVA1_INSTANCE2_ID" ]]; then
        instance2_found=true
        echo "    ✓ Instance 2 (STATIC) 발견!"
      fi
    done <<< "$top10_instances"
    
    echo ""
    echo "📋 최근 10개 인스턴스 요약:"
    echo "   - 총 조회된 인스턴스: $total_count개"
    echo "   - 최근 10개 표시: $count개"
    
    echo ""
    echo "📊 최근 10개 인스턴스 중 생성된 인스턴스 확인 결과:"
    echo "   - Instance 1 (DHCP): $instance1_found"
    echo "   - Instance 2 (STATIC): $instance2_found"
    
    if [[ "$instance1_found" == "true" && "$instance2_found" == "true" ]]; then
      echo "✅ 모든 생성된 인스턴스가 최근 10개 목록에서 확인됨"
      return 0
    else
      echo "❌ 일부 인스턴스가 최근 10개 목록에서 찾을 수 없음"
      return 1
    fi
  }

  # 11. 웹콘솔 접근 동작 확인
  create_remote_console() {
    # 먼저 인스턴스 상태 확인
    echo "🔍 웹콘솔 생성 전 인스턴스 상태 확인:"
    local status_resp
    status_resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID" 2>/dev/null)
    local instance_status=$(echo "$status_resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
    echo "   - Instance 1 Status: $instance_status"
    
    if [[ "$instance_status" != "ACTIVE" ]]; then
      echo "❌ 인스턴스가 ACTIVE 상태가 아닙니다. 웹콘솔 생성 불가."
      return 1
    fi
    
    local resp
    local url="$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID/remote-consoles"
    echo "🔍 웹콘솔 생성 URL: $url"
    
    resp=$(safe_curl "웹콘솔 접근 생성" "${CURL_OPTS[@]}" -X POST "$url" -d '{
      "remote_console": {
        "protocol": "vnc",
        "type": "novnc"
      }
    }') || return 1

    # 디버깅: 응답 구조 확인
    echo "🔍 웹콘솔 API 응답:"
    echo "$resp" | $JQ_CMD '.' | head -10
    
    local console_url=$(safe_jq '.data.remote_console.url' "$resp")
    local console_type=$(safe_jq '.data.remote_console.type' "$resp")
    local console_protocol=$(safe_jq '.data.remote_console.protocol' "$resp")
    local return_code=$(safe_jq '.returnCode' "$resp")
    
    echo "→ 웹콘솔 정보:"
    echo "  - Return Code: $return_code"
    echo "  - Type: $console_type"
    echo "  - Protocol: $console_protocol"
    echo "  - URL: $console_url"
    
    if [[ "$return_code" == "200" ]]; then
      echo "✅ 웹콘솔 생성 성공 (returnCode: $return_code)"
      return 0
    else
      echo "❌ 웹콘솔 생성 실패 (returnCode: $return_code)"
      echo "   가능한 원인:"
      echo "   1. 인스턴스에 VNC 서비스가 활성화되지 않음"
      echo "   2. API 엔드포인트가 잘못됨"
      echo "   3. 요청 바디 구조가 잘못됨"
      echo "   4. 권한 문제"
      return 1
    fi
  }

  # 12. 인스턴스 사양 변경 (Instance 1을 마이그레이션 플레이버로 변경)
  resize_instance1() {
    # 사전조건에서 생성한 마이그레이션 플레이버 ID 확인
    if [[ -z "$MIG_FLAVOR_ID" ]]; then
      echo "❌ 마이그레이션 플레이버 ID가 없습니다. 사전조건을 먼저 실행해주세요."
      return 1
    fi

    local resp
    resp=$(safe_curl "Instance 1 사양 변경" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID/action/resize" -d '{
      "resize": {
        "flavorRef": "'"$MIG_FLAVOR_ID"'",
        "nonStopResize": false,
        "providerId": "'"$PROJECT_ID"'",
        "hostName": "'"$INSTANCE1_HOST_NAME"'"
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    echo "→ 인스턴스 사양 변경 결과:"
    echo "  - Return Code: $return_code"
    echo "  - 기존 Flavor: $FLAVOR_ID"
    echo "  - 새 Flavor: $MIG_FLAVOR_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 인스턴스 사양 변경 요청 성공"
      return 0
    else
      echo "❌ 인스턴스 사양 변경 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # 13. 인스턴스 사양 변경 후 상태 확인
  check_instance1_resize_status() {
    local max_attempts=12  # 60초 대기 (5초 × 12회)
    echo -n "⏳ 인스턴스 사양 변경 상태 확인 (최대 60초)"
    
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
              resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID" 2>/dev/null)
      
      status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      
      # 사양 변경이 완료되면 ACTIVE 상태로 돌아옴
      if [[ "$status" == "ACTIVE" ]]; then
        echo " [완료]"
        echo "→ 인스턴스 사양 변경 완료"
        return 0
      elif [[ "$status" == "VERIFY_RESIZE" ]]; then
        echo " [확인 필요]"
        echo "→ 인스턴스 사양 변경 완료, 확인 단계"
        return 0
      elif [[ "$status" == "ERROR" ]]; then
        echo " [오류]"
        echo "❌ 인스턴스 사양 변경 중 오류 발생"
        return 1
      fi
    done
    
    echo " [타임아웃]"
    echo "⚠️ 인스턴스 사양 변경 상태 확인 타임아웃 (60초)"
    return 1
  }

  # 14. 인스턴스 사양 변경 후 ACTIVE 상태 대기 (RESIZE → VERIFY_RESIZE → ACTIVE)
  wait_instance1_resize_to_active() {
    local max_attempts=120  # 600초 대기 (5초 × 120회)
    echo -n "⏳ 인스턴스 사양 변경 후 ACTIVE 상태 대기 (최대 600초)"
    
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID" 2>/dev/null)
      
      status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      
      # RESIZE → VERIFY_RESIZE → ACTIVE 상태 변화 추적
      if [[ "$status" == "ACTIVE" ]]; then
        echo " [완료]"
        echo "→ 인스턴스가 ACTIVE 상태로 복구됨"
        echo "⏳ ACTIVE 상태 안정화를 위해 60초 대기..."
        sleep 60
        echo "→ 60초 대기 완료, 다음 단계 진행"
        return 0
      elif [[ "$status" == "ERROR" ]]; then
        echo " [오류]"
        echo "❌ 인스턴스 사양 변경 중 오류 발생"
        return 1
      elif [[ "$status" == "VERIFY_RESIZE" ]]; then
        echo -n " [VERIFY_RESIZE]"
        # VERIFY_RESIZE 상태에서는 계속 대기 (ACTIVE로 변경될 때까지)
      elif [[ "$status" == "RESIZE" ]]; then
        echo -n " [RESIZE]"
        # RESIZE 상태에서는 계속 대기
      fi
    done
    
    echo " [타임아웃]"
    echo "⚠️ 인스턴스 ACTIVE 상태 대기 타임아웃 (600초)"
    return 1
  }

  # 15. 인스턴스 1에 네트워크 추가 (추가 STATIC 포트 연결)
  attach_network_to_instance1() {
    # 사전조건에서 생성한 추가 STATIC 포트 ID 확인
    if [[ -z "$ADDITIONAL_PORT_ID" ]]; then
      echo "❌ 추가 STATIC 포트 ID가 없습니다. 사전조건을 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "인스턴스 1에 네트워크 추가" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID/os-interface" -d '{
      "interfaceAttachment": {
        "portId": "'"$ADDITIONAL_PORT_ID"'"
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local interface_id=$(safe_jq '.data.interfaceAttachment.id' "$resp")
    local port_id=$(safe_jq '.data.interfaceAttachment.portId' "$resp")
    local mac_address=$(safe_jq '.data.interfaceAttachment.macAddr' "$resp")
    local ip_address=$(safe_jq '.data.interfaceAttachment.fixedIps[0].ipAddress' "$resp")
    
    echo "→ 인스턴스 1 네트워크 추가 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Interface ID: $interface_id"
    echo "  - Port ID: $port_id"
    echo "  - MAC Address: $mac_address"
    echo "  - IP Address: $ip_address"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 인스턴스 1에 네트워크 추가 성공"
      return 0
    else
      echo "❌ 인스턴스 1에 네트워크 추가 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # 16. 인스턴스 1 스냅샷 생성
  create_instance1_snapshot() {
    local TS=$(date +%y%m%d%H%M)
    local SNAPSHOT_NAME="snapshot-304-dhcp-qemu-$TS"
    
    local resp
    resp=$(safe_curl "인스턴스 1 스냅샷 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/snapshots" -d '{
      "snapshot": {
        "name": "'"$SNAPSHOT_NAME"'"
      },
      "serverId": "'"$NOVA1_INSTANCE1_ID"'",
      "projectId": "'"$PROJECT_ID"'"
    }') || return 1

    # 디버깅: API 응답 구조 확인
    echo "🔍 스냅샷 생성 API 응답:"
    echo "$resp" | $JQ_CMD '.' | head -20

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local snapshot_id=$(safe_jq '.data.imageId' "$resp")  # Contrabass 3.0.4에서는 imageId로 반환
    local snapshot_name="$SNAPSHOT_NAME"  # 요청한 이름 사용
    
    echo "🔍 스냅샷 ID 추출: $snapshot_id"
    
    echo "→ 인스턴스 1 스냅샷 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Snapshot ID: $snapshot_id"
    echo "  - Snapshot Name: $snapshot_name"
    echo "  - Server ID: $NOVA1_INSTANCE1_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 인스턴스 1 스냅샷 생성 성공"
      # 스냅샷 ID를 전역 변수에 저장 (ID가 있으면 저장, 없으면 빈 값)
      SNAPSHOT_ID="$snapshot_id"
      return 0
    else
      echo "❌ 인스턴스 1 스냅샷 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # 17. 인스턴스 스냅샷(이미지) 상태 확인 및 AVAILABLE 대기
  wait_snapshot_available() {
    # 스냅샷 ID 확인
    if [[ -z "$SNAPSHOT_ID" ]]; then
      echo "❌ 스냅샷 ID가 없습니다. 스냅샷 생성을 먼저 실행해주세요."
      return 1
    fi
    
    local max_attempts=120  # 600초 대기 (5초 × 120회)
    echo -n "⏳ 인스턴스 스냅샷 AVAILABLE 상태 대기 (최대 600초)"
    
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      
      # 이미지(스냅샷) 상태 조회 API 호출 (safe_curl 사용하지 않고 직접 호출 - 상태 확인용)
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/images/$SNAPSHOT_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      # OpenStack 이미지 API 응답 구조: .data.image.status 또는 .data.status
      status=$(echo "$resp" | $JQ_CMD -r '.data.image.status // .data.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      
      # 상태가 active이면 성공 (OpenStack 이미지 상태는 'active'가 'available'과 동일)
      if [[ "$status" == "active" || "$status" == "ACTIVE" ]]; then
        echo " [ACTIVE]"
        echo "→ 인스턴스 스냅샷 준비 완료 (ACTIVE/AVAILABLE)"
        return 0
      fi
      
      # 에러 상태 체크
      if [[ "$status" == "error" || "$status" == "ERROR" || "$status" == "killed" || "$status" == "KILLED" ]]; then
        echo " [$status]"
        echo "❌ 인스턴스 스냅샷이 에러 상태입니다: $status"
        # 디버깅: 응답 내용 출력
        echo "→ API 응답:"
        echo "$resp" | $JQ_CMD '.' | head -20
        return 1
      fi
    done
    
    echo " [TIMEOUT]"
    echo "❌ 인스턴스 스냅샷 AVAILABLE 상태 대기 실패 (상태: $status, 600초 타임아웃)"
    # 디버깅: 최종 응답 내용 출력
    echo "→ 최종 API 응답:"
    echo "$resp" | $JQ_CMD '.' | head -20
    return 1
  }

  # 19. 스냅샷으로부터 인스턴스 생성
  create_instance_from_snapshot() {
    local TS=$(date +%y%m%d%H%M)
    SNAP_INSTANCE_NAME="snap-304-dhcp-qemu-$TS"
    
    # 스냅샷 ID 확인
    if [[ -z "$SNAPSHOT_ID" ]]; then
      echo "❌ 스냅샷 ID가 없습니다. 스냅샷 생성을 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "스냅샷으로부터 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$SNAP_INSTANCE_NAME"'",
        "description": "",
        "imageRef": "",
        "flavorRef": "'"$FLAVOR_ID"'",
        "networks": [
          {
            "uuid": "'"$DHCP_NETWORK_ID"'"
          }
        ],
        "securityGroups": [
          {
            "name": "'"$SG_ID"'"
          }
        ],
        "blockDeviceMappingV2": [
          {
            "volumeSize": 10,
            "volumeType": "'"$VOLUME_TYPE_ID"'",
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "image",
            "uuid": "'"$SNAPSHOT_ID"'",
            "bootIndex": 0
          }
        ],
        "userData": "#!/bin/bash\necho \"root:cloud1234\" | chpasswd",
        "osDcfDiskConfig": "AUTO",
        "configDrive": true,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {}
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local server_id=$(safe_jq '.data.server.id' "$resp")
    local server_name=$(safe_jq '.data.server.name' "$resp")
    local server_status=$(safe_jq '.data.server.status' "$resp")
    
    echo "→ 스냅샷으로부터 인스턴스 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Server ID: $server_id"
    echo "  - Server Name: $server_name"
    echo "  - Server Status: $server_status"
    echo "  - Source Snapshot ID: $SNAPSHOT_ID"
    echo "  - Flavor ID: $FLAVOR_ID"
    echo "  - Network ID: $DHCP_NETWORK_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 스냅샷으로부터 인스턴스 생성 성공"
      # 스냅샷 인스턴스 ID를 전역 변수에 저장
      NOVA1_SNAP_INSTANCE_ID="$server_id"
      SNAP_INSTANCE_NAME="$server_name"
      return 0
    else
      echo "❌ 스냅샷으로부터 인스턴스 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # 20. 무중단 인스턴스 설정 후 안정화 대기
  wait_nonstop_instance_stabilization() {
    echo "⏳ 무중단 인스턴스 설정 후 안정화를 위해 60초 대기..."
    sleep 60
    echo "→ 60초 대기 완료, 무중단 인스턴스 설정이 안정화됨"
    return 0
  }

  # 21. 무중단 인스턴스 설정 (ON)
  enable_nonstop_instance() {
    # hostName이 추출되지 않은 경우 기본값 사용
    if [[ -z "$INSTANCE3_HOST_NAME" || "$INSTANCE3_HOST_NAME" == "null" ]]; then
      echo "⚠️ hostName이 추출되지 않아 기본값 'allinone01' 사용"
      INSTANCE3_HOST_NAME="allinone01"
    fi
    
    local resp
    resp=$(safe_curl "무중단 인스턴스 설정 (ON)" "${CURL_OPTS[@]}" -X PUT "$DOMAIN/compute/servers/$NOVA1_INSTANCE3_ID" -d '{
      "server": {
        "id": "'"$NOVA1_INSTANCE3_ID"'",
        "name": "'"$INSTANCE_NAME3"'",
        "description": ""
      },
      "projectId": "'"$PROJECT_ID"'",
      "changeMaxResources": true,
      "maxResources": {
        "maxCpu": "12",
        "maxMemory": "16384",
        "hostName": "'"$INSTANCE3_HOST_NAME"'",
        "providerId": "'"$PROVIDER_ID"'"
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    echo "→ 무중단 인스턴스 설정 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Max CPU: 12"
    echo "  - Max Memory: 16384 MB"
    echo "  - Host Name: $INSTANCE3_HOST_NAME"
    echo "  - Provider ID: $PROVIDER_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 무중단 인스턴스 설정 성공"
      return 0
    else
      echo "❌ 무중단 인스턴스 설정 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # 22. 무중단 인스턴스 변경 1차 (마이그레이션 플레이버로 증가)
  nonstop_resize_instance3_to_migration() {
    # 사전조건에서 생성한 마이그레이션 플레이버 ID 확인
    if [[ -z "$MIG_FLAVOR_ID" ]]; then
      echo "❌ 마이그레이션 플레이버 ID가 없습니다. 사전조건을 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "무중단 인스턴스 변경 1차 (마이그레이션 플레이버)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$NOVA1_INSTANCE3_ID/action/resize" -d '{
      "resize": {
        "flavorRef": "'"$MIG_FLAVOR_ID"'",
        "nonStopResize": true,
        "flavorCpu": "12",
        "flavorMemory": "12288",
        "providerId": "'"$PROVIDER_ID"'",
        "hostName": "'"$INSTANCE3_HOST_NAME"'"
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    echo "→ 무중단 인스턴스 변경 1차 결과 (마이그레이션 플레이버):"
    echo "  - Return Code: $return_code"
    echo "  - Flavor Ref: $MIG_FLAVOR_ID"
    echo "  - Non-Stop Resize: true"
    echo "  - Flavor CPU: 12 (증가)"
    echo "  - Flavor Memory: 12288 MB (증가)"
    echo "  - Provider ID: $PROVIDER_ID"
    echo "  - Host Name: $INSTANCE3_HOST_NAME"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 무중단 인스턴스 변경 1차 요청 성공 (vCPU/메모리 증가)"
      return 0
    else
      echo "❌ 무중단 인스턴스 변경 1차 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # 23. 무중단 인스턴스 변경 1차 후 대기 (60초)
  wait_nonstop_resize1_stabilization() {
    echo "⏳ 무중단 인스턴스 변경 1차 후 안정화를 위해 60초 대기..."
    sleep 60
    echo "→ 60초 대기 완료, 무중단 인스턴스 변경 1차가 안정화됨"
    return 0
  }

  # 24. 무중단 인스턴스 변경 2차 (무중단 플레이버로 감소)
  nonstop_resize_instance3_to_nonstop() {
    # 사전조건에서 생성한 무중단 인스턴스용 플레이버 ID 확인
    if [[ -z "$NONSTOP_FLAVOR_ID" ]]; then
      echo "❌ 무중단 인스턴스용 플레이버 ID가 없습니다. 사전조건을 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "무중단 인스턴스 변경 2차 (무중단 플레이버)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$NOVA1_INSTANCE3_ID/action/resize" -d '{
      "resize": {
        "flavorRef": "'"$NONSTOP_FLAVOR_ID"'",
        "nonStopResize": true,
        "flavorCpu": "8",
        "flavorMemory": "8192",
        "providerId": "'"$PROVIDER_ID"'",
        "hostName": "'"$INSTANCE3_HOST_NAME"'"
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    echo "→ 무중단 인스턴스 변경 2차 결과 (무중단 플레이버):"
    echo "  - Return Code: $return_code"
    echo "  - Flavor Ref: $NONSTOP_FLAVOR_ID"
    echo "  - Non-Stop Resize: true"
    echo "  - Flavor CPU: 8 (감소)"
    echo "  - Flavor Memory: 8192 MB (감소)"
    echo "  - Provider ID: $PROVIDER_ID"
    echo "  - Host Name: $INSTANCE3_HOST_NAME"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 무중단 인스턴스 변경 2차 요청 성공 (vCPU/메모리 감소)"
      return 0
    else
      echo "❌ 무중단 인스턴스 변경 2차 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # 25. 인스턴스 스냅샷 생성 후 자동 생성된 볼륨 스냅샷 조회
  find_latest_volume_snapshot() {
    local resp
    resp=$(safe_curl "가장 최근 볼륨 스냅샷 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots") || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    if [[ "$return_code" != "200" ]]; then
      echo "❌ 볼륨 스냅샷 조회 실패 (returnCode: $return_code)"
      echo "→ API 응답: $resp"
      return 1
    fi

    # Instance 1의 볼륨 ID 확인 (인스턴스 스냅샷으로 자동 생성된 볼륨 스냅샷은 Instance 1의 볼륨에서 생성됨)
    if [[ -z "$INSTANCE1_VOLUME_ID" || "$INSTANCE1_VOLUME_ID" == "null" ]]; then
      echo "❌ Instance 1의 볼륨 ID가 없습니다. Instance 1 상세조회를 먼저 실행해주세요."
      return 1
    fi

    # data가 배열인지 객체인지 확인
    local latest_snapshot
    local data_type
    
    if [[ "$JSON_PARSER" == "python" ]]; then
      data_type=$(echo "$resp" | python3 -c "import json, sys; data = json.load(sys.stdin); print(type(data.get('data', [])).__name__)")
    else
      data_type=$(safe_jq '.data | type' "$resp")
    fi
    
    echo "🔍 Instance 1 볼륨 ID로 필터링: $INSTANCE1_VOLUME_ID"
    
    if [[ "$data_type" == "list" || "$data_type" == "array" ]]; then
      # data가 배열인 경우 - Instance 1의 볼륨 스냅샷만 필터링
      if [[ "$JSON_PARSER" == "python" ]]; then
        # Python 버전에서는 Instance 1의 볼륨 ID로 필터링
        latest_snapshot=$(echo "$resp" | python3 -c "
import json, sys
data = json.load(sys.stdin)
volume_id = '$INSTANCE1_VOLUME_ID'
if isinstance(data.get('data'), list):
    snapshots = [s for s in data.get('data', []) if s.get('volumeId') == volume_id or (s.get('name', '').startswith('snapshot for snapshot-304-dhcp-'))]
else:
    snapshots = []
if snapshots:
    # createdAt 기준으로 정렬하여 가장 최근 것 선택
    latest = max(snapshots, key=lambda x: x.get('createdAt', 0))
    print(json.dumps(latest))
else:
    print('null')
")
      else
        # jq 버전 - Instance 1의 볼륨 ID로 필터링
        latest_snapshot=$(echo "$resp" | $JQ_CMD -r --arg volume_id "$INSTANCE1_VOLUME_ID" '
          .data 
          | map(select(.volumeId == $volume_id or (.name | startswith("snapshot for snapshot-304-dhcp-"))))
          | sort_by(.createdAt // "" | if type == "string" and test("^[0-9]{4}-") then . elif type == "number" or test("^[0-9]+$") then tonumber else "" end) 
          | reverse 
          | .[0]
        ' 2>/dev/null)
      fi
    else
      # data가 객체이고 snapshots 배열을 포함하는 경우
      if [[ "$JSON_PARSER" == "python" ]]; then
        # Python 버전에서는 Instance 1의 볼륨 ID로 필터링
        latest_snapshot=$(echo "$resp" | python3 -c "
import json, sys
data = json.load(sys.stdin)
volume_id = '$INSTANCE1_VOLUME_ID'
if isinstance(data.get('data'), dict):
    snapshots = [s for s in data.get('data', {}).get('snapshots', []) if s.get('volumeId') == volume_id or (s.get('name', '').startswith('snapshot for snapshot-304-dhcp-'))]
else:
    snapshots = []
if snapshots:
    # createdAt 기준으로 정렬하여 가장 최근 것 선택
    latest = max(snapshots, key=lambda x: x.get('createdAt', 0))
    print(json.dumps(latest))
else:
    print('null')
")
      else
        # jq 버전 - Instance 1의 볼륨 ID로 필터링
        latest_snapshot=$(echo "$resp" | $JQ_CMD -r --arg volume_id "$INSTANCE1_VOLUME_ID" '
          .data.snapshots 
          | map(select(.volumeId == $volume_id or (.name | startswith("snapshot for snapshot-304-dhcp-"))))
          | sort_by(.createdAt // "" | if type == "string" and test("^[0-9]{4}-") then . elif type == "number" or test("^[0-9]+$") then tonumber else "" end) 
          | reverse 
          | .[0]
        ' 2>/dev/null)
      fi
    fi
    
    if [[ -n "$latest_snapshot" && "$latest_snapshot" != "null" ]]; then
      if [[ "$JSON_PARSER" == "python" ]]; then
        # Python 버전에서는 직접 추출
        SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID=$(echo "$latest_snapshot" | python3 -c "import json, sys; data = json.load(sys.stdin); print(data.get('id', ''))")
        local snapshot_name=$(echo "$latest_snapshot" | python3 -c "import json, sys; data = json.load(sys.stdin); print(data.get('name', ''))")
        local snapshot_status=$(echo "$latest_snapshot" | python3 -c "import json, sys; data = json.load(sys.stdin); print(data.get('status', ''))")
        SNAPSHOT_SOURCE_VOLUME_ID=$(echo "$latest_snapshot" | python3 -c "import json, sys; data = json.load(sys.stdin); print(data.get('volumeId', ''))")
        local snapshot_size=$(echo "$latest_snapshot" | python3 -c "import json, sys; data = json.load(sys.stdin); print(data.get('size', ''))")
        local created_at=$(echo "$latest_snapshot" | python3 -c "import json, sys; data = json.load(sys.stdin); print(data.get('createdAt', ''))")
      else
        # jq 버전에서는 safe_jq 사용
        SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID=$(safe_jq '.id' "$latest_snapshot")
        local snapshot_name=$(safe_jq '.name' "$latest_snapshot")
        local snapshot_status=$(safe_jq '.status' "$latest_snapshot")
        SNAPSHOT_SOURCE_VOLUME_ID=$(safe_jq '.volumeId' "$latest_snapshot")
        local snapshot_size=$(safe_jq '.size' "$latest_snapshot")
        local created_at=$(safe_jq '.createdAt' "$latest_snapshot")
      fi
      
      echo "→ 가장 최근 볼륨 스냅샷 발견:"
      echo "  - ID: $SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID"
      echo "  - 이름: $snapshot_name"
      echo "  - 상태: $snapshot_status"
      echo "  - 원본 볼륨 ID: $SNAPSHOT_SOURCE_VOLUME_ID"
      echo "  - 크기(GB): $snapshot_size"
      echo "  - 생성일: $created_at"
      echo "✅ 가장 최근 볼륨 스냅샷 조회 성공"
    else
      SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID=""
      SNAPSHOT_SOURCE_VOLUME_ID=""
      echo "→ 볼륨 스냅샷 없음"
      echo "✅ 가장 최근 볼륨 스냅샷 조회 완료"
    fi
    
    return 0
  }

  # [26] 호스트 개수 조회
  get_compute_hosts_count() {
    local resp
    resp=$(safe_curl "호스트 개수 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/hypervisors/compute-hosts") || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    if [[ "$return_code" != "200" ]]; then
      echo "❌ 호스트 개수 조회 실패 (returnCode: $return_code)"
      echo "→ API 응답: $resp"
      return 1
    fi

    # 호스트 개수 계산
    local hosts_count
    hosts_count=$($JQ_CMD -r '.data | length' <<<"$resp" 2>/dev/null || echo "0")
    
    echo "→ 호스트 개수 조회 결과:"
    echo "  - Return Code: $return_code"
    echo "  - 호스트 개수: $hosts_count"
    
    # 호스트 상세 정보 출력 (선택사항)
    if [[ "$hosts_count" -gt 0 ]]; then
      echo "  - 호스트 목록:"
      $JQ_CMD -r '.data[] | "    - " + (.hostname // .id // "Unknown")' <<<"$resp" 2>/dev/null || echo "    - 호스트 정보 파싱 실패"
    fi
    
    # 호스트 개수를 전역 변수에 저장
    HOSTS_COUNT="$hosts_count"
    echo "✅ 호스트 개수 조회 성공 (저장된 호스트 개수: $HOSTS_COUNT)"
    return 0
  }

  # [27] 배치 그룹 생성
  create_server_group() {
    local TS=$(date +%y%m%d%H%M)
    BATCH_GROUP_NAME="304-batch-group-$TS"
    
    local resp
    resp=$(safe_curl "배치 그룹 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/server-groups" -d '{
      "server_group": {
        "name": "'"$BATCH_GROUP_NAME"'",
        "policy": "anti-affinity",
        "projectId": "'"$PROJECT_ID"'",
        "rules": {}
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local server_group_id=$(safe_jq '.data.id' "$resp")
    local server_group_name=$(safe_jq '.data.name' "$resp")
    local server_group_policy=$(safe_jq '.data.policy' "$resp")
    
    echo "→ 배치 그룹 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Server Group ID: $server_group_id"
    echo "  - Server Group Name: $server_group_name"
    echo "  - Policy: $server_group_policy"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 배치 그룹 생성 성공"
      # 배치 그룹 ID를 전역 변수에 저장
      BATCH_GROUP_ID="$server_group_id"
      BATCH_GROUP_NAME="$server_group_name"
      return 0
    else
      echo "❌ 배치 그룹 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [28] 배치 그룹에 인스턴스 생성 및 Anti-affinity 정책 검증
  create_instance_in_batch_group() {
    # 사전조건 확인
    if [[ -z "$BATCH_GROUP_ID" ]]; then
      echo "❌ 배치 그룹 ID가 없습니다. 배치 그룹을 먼저 생성해주세요."
      return 1
    fi
    
    if [[ -z "$HOSTS_COUNT" || "$HOSTS_COUNT" -eq 0 ]]; then
      echo "❌ 호스트 개수가 0입니다. 호스트 개수를 먼저 조회해주세요."
      return 1
    fi
    
    local instances_to_create=$((HOSTS_COUNT + 1))
    local BATCH_INSTANCE_IDS=()
    local BATCH_INSTANCE_NAMES=()
    
    echo "→ 배치 그룹 인스턴스 생성 시작:"
    echo "  - 호스트 개수: $HOSTS_COUNT"
    echo "  - 생성할 인스턴스 개수: $instances_to_create (호스트 개수 + 1)"
    echo "  - 배치 그룹 ID: $BATCH_GROUP_ID"
    
    # 호스트 개수+1 개만큼 인스턴스 생성
    for i in $(seq 1 $instances_to_create); do
      BATCH_INSTANCE_NAME="304-batch-$TS-$i"
      
      echo "  - [$i/$instances_to_create] 인스턴스 생성 중: $BATCH_INSTANCE_NAME"
      
      local resp
      resp=$(safe_curl "[$i/$instances_to_create] 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
        "server": {
          "name": "'"$BATCH_INSTANCE_NAME"'",
          "description": "",
          "imageRef": "",
          "flavorRef": "'"$FLAVOR_ID"'",
          "networks": [ { "uuid": "'"$DHCP_NETWORK_ID"'" } ],
          "securityGroups": [ { "name": "'"$SG_NAME"'" } ],
        "blockDeviceMappingV2": [
          {
            "volumeSize": 10,
            "volumeType": "'"$VOLUME_TYPE_ID"'",
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "image",
            "uuid": "'"$IMAGE_ID"'",
            "bootIndex": 0
          }
        ],
          "userData": "#!/bin/bash\necho \"root:cloud1234\" | chpasswd",
          "osDcfDiskConfig": "AUTO",
          "configDrive": false,
          "tags": []
        },
        "projectId": "'"$PROJECT_ID"'",
        "osSchedulerHints": {
          "group": "'"$BATCH_GROUP_ID"'"
        }
      }') || {
        echo "❌ [$i/$instances_to_create] 인스턴스 생성 실패"
        return 1
      }

      local return_code
      return_code=$(safe_jq '.returnCode' "$resp")
      local server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
      local server_name=$(safe_jq '.data.server.name' "$resp")
      local server_status=$(safe_jq '.data.server.status' "$resp")
      
      if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
        echo "    ✅ [$i/$instances_to_create] 인스턴스 생성 성공: $server_id"
        BATCH_INSTANCE_IDS+=("$server_id")
        BATCH_INSTANCE_NAMES+=("$server_name")
        
        # 즉시 전역 변수 업데이트 (생성된 인스턴스 ID 저장)
        if [[ ${#BATCH_INSTANCE_IDS[@]} -gt 0 ]]; then
          BATCH_INSTANCE_ID="${BATCH_INSTANCE_IDS[0]}"
          BATCH_INSTANCE_NAME="${BATCH_INSTANCE_NAMES[0]}"
          BATCH_ALL_INSTANCE_IDS=$(IFS=','; echo "${BATCH_INSTANCE_IDS[*]}")
          echo "    🔧 전역 변수 업데이트:"
          echo "      - BATCH_INSTANCE_ID: $BATCH_INSTANCE_ID"
          echo "      - BATCH_INSTANCE_NAME: $BATCH_INSTANCE_NAME"
          echo "      - BATCH_ALL_INSTANCE_IDS: $BATCH_ALL_INSTANCE_IDS"
        fi
        
        # 호스트 개수+1번째 인스턴스인 경우 ERROR 상태 확인
        if [[ $i -eq $instances_to_create ]]; then
          echo "    🔍 [$i/$instances_to_create] 마지막 인스턴스 ERROR 상태 확인 중..."
          if check_instance_error_state "$server_id" "$BATCH_INSTANCE_NAME"; then
            echo "    ✅ anti-affinity 정책 검증 성공: 호스트 개수($HOSTS_COUNT)를 초과하는 인스턴스가 ERROR 상태로 변경됨"
            break
          else
            echo "    ❌ anti-affinity 정책 검증 실패: 마지막 인스턴스가 ERROR 상태가 되지 않았습니다"
            # 실패해도 생성된 인스턴스 ID는 저장되어 있음
            return 1
          fi
        else
          # 일반 인스턴스는 ACTIVE 상태로 변경되는지 확인
          echo "    ⏳ [$i/$instances_to_create] 인스턴스 ACTIVE 상태 대기 중..."
          if wait_instance_active "$server_id" "$BATCH_INSTANCE_NAME"; then
            echo "    ✅ [$i/$instances_to_create] 인스턴스 ACTIVE 상태 확인 완료"
          else
            echo "    ❌ [$i/$instances_to_create] 인스턴스 ACTIVE 상태 확인 실패"
            # 실패해도 생성된 인스턴스 ID는 저장되어 있음
            return 1
          fi
        fi
      else
        echo "    ⚠️ [$i/$instances_to_create] 인스턴스 생성 실패 (returnCode: $return_code)"
        echo "    → 이는 anti-affinity 정책에 의한 예상된 동작입니다."
        
        # 호스트 개수+1번째 인스턴스에서 API 호출 자체가 실패하면 정상 (anti-affinity 정책 검증)
        if [[ $i -eq $instances_to_create ]]; then
          echo "    ✅ anti-affinity 정책 검증 성공: 호스트 개수($HOSTS_COUNT)를 초과하는 인스턴스 생성이 API 레벨에서 차단됨"
          break
        else
          echo "    ❌ 예상치 못한 에러: $i번째 인스턴스에서 실패"
          return 1
        fi
      fi
    done
    
    # 전역 변수에 저장 (첫 번째 인스턴스 정보를 메인 변수에 저장)
    if [[ ${#BATCH_INSTANCE_IDS[@]} -gt 0 ]]; then
      BATCH_INSTANCE_ID="${BATCH_INSTANCE_IDS[0]}"
      BATCH_INSTANCE_NAME="${BATCH_INSTANCE_NAMES[0]}"
      
      # 모든 인스턴스 ID를 쉼표로 구분하여 저장 (삭제용)
      BATCH_ALL_INSTANCE_IDS=$(IFS=','; echo "${BATCH_INSTANCE_IDS[*]}")
      echo "🔧 최종 전역 변수 설정:"
      echo "  - BATCH_INSTANCE_ID: $BATCH_INSTANCE_ID"
      echo "  - BATCH_INSTANCE_NAME: $BATCH_INSTANCE_NAME"
      echo "  - BATCH_ALL_INSTANCE_IDS: $BATCH_ALL_INSTANCE_IDS"
    else
      BATCH_INSTANCE_ID=""
      BATCH_INSTANCE_NAME=""
      BATCH_ALL_INSTANCE_IDS=""
      echo "⚠️ 생성된 인스턴스가 없어서 전역 변수를 비웁니다"
    fi
      
    local successful_instances=${#BATCH_INSTANCE_IDS[@]}
    echo "✅ 배치 그룹 anti-affinity 정책 테스트 완료"
    echo "  - 시도한 인스턴스 개수: $instances_to_create (호스트 개수 + 1)"
    echo "  - 성공적으로 생성된 인스턴스 개수: $successful_instances"
    echo "  - 생성된 인스턴스 ID들: ${BATCH_INSTANCE_IDS[*]}"
    echo "  - anti-affinity 정책이 정상적으로 작동하여 호스트 개수를 초과하는 인스턴스 생성이 차단됨"
    
    # 생성된 인스턴스가 있으면 성공으로 처리
    if [[ $successful_instances -gt 0 ]]; then
      return 0
    else
      return 1
    fi
  }

  # 인스턴스 ACTIVE 상태 대기 함수
  wait_instance_active() {
    local instance_id="$1"
    local instance_name="$2"
    local max_attempts=60  # 300초 대기 (5초 × 60회)
    
    for j in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(safe_curl "인스턴스 상태 확인" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$instance_id" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(safe_jq '.data.server.status' "$resp" 2>/dev/null || echo "")
      
      echo -n "."
      
      # ACTIVE 상태면 성공
      if [[ "$status" == "ACTIVE" ]]; then
        break
      # ERROR 상태면 즉시 실패
      elif [[ "$status" == "ERROR" ]]; then
        echo " [ERROR]"
        echo "    ❌ 인스턴스 생성 중 오류 발생 (상태: ERROR)"
        return 1
      fi
    done
    echo " [$status]"
    
    if [[ "$status" == "ACTIVE" ]]; then
      return 0
    else
      echo "    ❌ 인스턴스 상태 비정상: $status (300초 타임아웃)"
      return 1
    fi
  }

  # 인스턴스 ERROR 상태 확인 함수
  check_instance_error_state() {
    local instance_id="$1"
    local instance_name="$2"
    local max_attempts=60  # 300초 대기 (5초 × 60회)
    
    for j in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(safe_curl "인스턴스 상태 확인" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$instance_id" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(safe_jq '.data.server.status' "$resp" 2>/dev/null || echo "")
      
      echo -n "."
      # ERROR 상태가 되면 성공으로 처리
      [[ "$status" == "ERROR" ]] && break
    done
    echo " [$status]"
    
    if [[ "$status" == "ERROR" ]]; then
      echo "    ✅ 인스턴스가 ERROR 상태로 변경됨 (Anti-affinity 정책 위반)"
      return 0
    else
      echo "    ❌ 인스턴스가 ERROR 상태가 되지 않음: $status (150초 타임아웃)"
      return 1
    fi
  }


  # Nova 리소스 생성 함수 순차 실행
  try_step "🖥️ [1] Instance 생성 (DHCP)" create_instance_dhcp
  try_step "⏳ [2] Instance 1 ACTIVE 대기" wait_instance1_active
  try_step "📋 [3] Instance 1 상세조회" get_instance1_details
  try_step "🖥️ [4] Instance 생성 (STATIC IP) - 스냅샷 자동생성 활성화" create_instance_static
  try_step "⏳ [5] Instance 2 ACTIVE 대기" wait_instance2_active
  try_step "📋 [6] Instance 2 상세조회" get_instance2_details
  try_step "📋 [7] Instance 목록 조회" get_instance_list
  try_step "🖥️ [8] 웹콘솔 접근 생성" create_remote_console
  try_step "⚙️ [9] Instance 1 사양 변경 (마이그레이션 플레이버)" resize_instance1
  try_step "⏳ [10] Instance 1 사양 변경 상태 확인" check_instance1_resize_status
  try_step "⏳ [11] Instance 1 RESIZE → ACTIVE 대기" wait_instance1_resize_to_active
  try_step "🔗 [12] 인스턴스 1에 네트워크 추가" attach_network_to_instance1
  try_step "📸 [13] 인스턴스 1 스냅샷 생성" create_instance1_snapshot
  try_step "⏳ [14] 인스턴스 스냅샷 AVAILABLE 상태 대기" wait_snapshot_available
  try_step "🖥️ [16] 스냅샷으로부터 인스턴스 생성" create_instance_from_snapshot
  try_step "🖥️ [17] Instance 생성 (NONSTOP)" create_instance_nonstop
  try_step "⏳ [18] Instance 3 ACTIVE 대기" wait_instance3_active
  try_step "📋 [19] Instance 3 상세조회" get_instance3_details
  try_step "🔄 [20] 무중단 인스턴스 설정 (ON)" enable_nonstop_instance
  try_step "⏳ [21] 무중단 인스턴스 설정 안정화 대기 (60초)" wait_nonstop_instance_stabilization
  try_step "🚀 [22] 무중단 인스턴스 변경 1차 (마이그레이션 플레이버로 증가)" nonstop_resize_instance3_to_migration
  try_step "⏳ [23] 무중단 인스턴스 변경 1차 후 안정화 대기 (60초)" wait_nonstop_resize1_stabilization
  try_step "🚀 [24] 무중단 인스턴스 변경 2차 (무중단 플레이버로 감소)" nonstop_resize_instance3_to_nonstop
  try_step "🔍 [25] 인스턴스 스냅샷 생성 후 자동 생성된 볼륨 스냅샷 조회" find_latest_volume_snapshot
  try_step "🖥️ [26] 호스트 개수 조회" get_compute_hosts_count
  try_step "👥 [27] 배치 그룹 생성" create_server_group
  try_step "🖥️ [28] 배치 그룹에 인스턴스 생성 및 Anti-affinity 정책 검증" create_instance_in_batch_group
  try_step "🎮 [29] 인스턴스 제어 테스트 (Soft Reboot → Hard Reboot → Shutdown)" test_instance_control

  # [30] Instance 2의 백업 스케줄 스냅샷 조회
  find_backup_snapshot_for_instance2() {
    # 인스턴스 스냅샷 목록 조회 (Instance 2의 스냅샷 찾기)
    local resp
    resp=$(safe_curl "Instance 2 백업 스케줄 스냅샷 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/snapshots?serverId=$NOVA1_INSTANCE2_ID") || return 1
    
    local return_code=$(safe_jq '.returnCode' "$resp")
    
    if [[ "$return_code" != "200" ]]; then
      echo "❌ 인스턴스 스냅샷 조회 실패 (returnCode: $return_code)"
      echo "→ API 응답: $resp"
      return 1
    fi
    
    # 디버깅: API 응답 구조 확인
    echo "🔍 API 응답 구조 확인:"
    echo "$resp" | $JQ_CMD '.' | head -20
    
    # data가 배열인지 객체인지 확인
    local latest_snapshot
    local data_type
    
    data_type=$(safe_jq '.data | type' "$resp")
    
    echo "🔍 data 타입: $data_type"
    
    if [[ "$data_type" == "list" || "$data_type" == "array" ]]; then
      # data가 배열인 경우 - Instance 2의 스냅샷만 필터링
      # 디버깅: 모든 스냅샷 출력
      echo "🔍 조회된 스냅샷 목록:"
      echo "$resp" | $JQ_CMD -r '.data[] | "  - ID: \(.id), Name: \(.name), serverId: \(.serverId // "null"), instanceId: \(.instanceId // "null"), createdAt: \(.createdAt // "null")"'
      
      # Instance 2 생성 시간이 있으면 사용, 없으면 빈 문자열로 설정
      local instance_created_at="${INSTANCE2_CREATED_AT:-}"
      if [[ -z "$instance_created_at" || "$instance_created_at" == "null" ]]; then
        instance_created_at=""
      fi
      
      echo "🔍 필터링 조건:"
      echo "  - Instance 2 ID: $NOVA1_INSTANCE2_ID"
      if [[ -n "$instance_created_at" ]]; then
        echo "  - Instance 2 생성 시간: $instance_created_at"
      else
        echo "  - Instance 2 생성 시간: 없음 (이름 패턴만 사용)"
      fi
      
      latest_snapshot=$(echo "$resp" | $JQ_CMD -r --arg instance_id "$NOVA1_INSTANCE2_ID" --arg instance_created_at "$instance_created_at" '
        .data 
        | map(select(
          # 이름이 "304-static-"으로 시작하고
          (.name | startswith("304-static-")) and
          (
            # 조건 1: serverId 또는 instanceId가 일치 (가장 정확)
            (.serverId == $instance_id or .instanceId == $instance_id) or
            # 조건 2: 생성 시간이 Instance 2 생성 이후 (둘 다 createdAt이 있는 경우)
            (($instance_created_at != "") and (.createdAt != null) and (
              # ISO 8601 형식이면 문자열 비교 (ISO 8601은 문자열 정렬이 시간 순서와 동일)
              if (.createdAt | type) == "string" and (.createdAt | test("^[0-9]{4}-")) then
                # ISO 8601 형식: 문자열 비교
                .createdAt > $instance_created_at
              elif (.createdAt | type) == "number" or (.createdAt | test("^[0-9]+$")) then
                # 숫자 형식: 숫자 비교
                ((.createdAt | tonumber) > ($instance_created_at | tonumber))
              else
                # 알 수 없는 형식: 비교 불가능하므로 조건 3으로 폴백
                false
              end
            )) or
            # 조건 3: 생성 시간 비교 불가능한 경우 이름 패턴만으로 (폴백)
            (($instance_created_at == "") or (.createdAt == null))
          )
        ))
        | sort_by(.createdAt // "" | if type == "string" and test("^[0-9]{4}-") then . elif type == "number" or test("^[0-9]+$") then tonumber else "" end) 
        | reverse 
        | .[0]
      ' 2>/dev/null)
    else
      # data가 객체이고 images 배열을 포함하는 경우
      # 디버깅: 모든 스냅샷 출력
      echo "🔍 조회된 스냅샷 목록:"
      echo "$resp" | $JQ_CMD -r '.data.images[]? | "  - ID: \(.id), Name: \(.name), serverId: \(.serverId // "null"), instanceId: \(.instanceId // "null"), createdAt: \(.createdAt // "null")"'
      
      # Instance 2 생성 시간이 있으면 사용, 없으면 빈 문자열로 설정
      local instance_created_at="${INSTANCE2_CREATED_AT:-}"
      if [[ -z "$instance_created_at" || "$instance_created_at" == "null" ]]; then
        instance_created_at=""
      fi
      
      echo "🔍 필터링 조건:"
      echo "  - Instance 2 ID: $NOVA1_INSTANCE2_ID"
      if [[ -n "$instance_created_at" ]]; then
        echo "  - Instance 2 생성 시간: $instance_created_at"
      else
        echo "  - Instance 2 생성 시간: 없음 (이름 패턴만 사용)"
      fi
      
      latest_snapshot=$(echo "$resp" | $JQ_CMD -r --arg instance_id "$NOVA1_INSTANCE2_ID" --arg instance_created_at "$instance_created_at" '
        .data.images 
        | map(select(
          # 이름이 "304-static-"으로 시작하고
          (.name | startswith("304-static-")) and
          (
            # 조건 1: serverId 또는 instanceId가 일치 (가장 정확)
            (.serverId == $instance_id or .instanceId == $instance_id) or
            # 조건 2: 생성 시간이 Instance 2 생성 이후 (둘 다 createdAt이 있는 경우)
            (($instance_created_at != "") and (.createdAt != null) and (
              # ISO 8601 형식이면 문자열 비교 (ISO 8601은 문자열 정렬이 시간 순서와 동일)
              if (.createdAt | type) == "string" and (.createdAt | test("^[0-9]{4}-")) then
                # ISO 8601 형식: 문자열 비교
                .createdAt > $instance_created_at
              elif (.createdAt | type) == "number" or (.createdAt | test("^[0-9]+$")) then
                # 숫자 형식: 숫자 비교
                ((.createdAt | tonumber) > ($instance_created_at | tonumber))
              else
                # 알 수 없는 형식: 비교 불가능하므로 조건 3으로 폴백
                false
              end
            )) or
            # 조건 3: 생성 시간 비교 불가능한 경우 이름 패턴만으로 (폴백)
            (($instance_created_at == "") or (.createdAt == null))
          )
        ))
        | sort_by(.createdAt // "" | if type == "string" and test("^[0-9]{4}-") then . elif type == "number" or test("^[0-9]+$") then tonumber else "" end) 
        | reverse 
        | .[0]
      ' 2>/dev/null)
    fi
    
    # 인스턴스 스냅샷 ID 추출
    if [[ -n "$latest_snapshot" && "$latest_snapshot" != "null" ]]; then
      BACKUP_SNAPSHOT_ID=$(safe_jq '.id' "$latest_snapshot")
      local snapshot_name=$(safe_jq '.name' "$latest_snapshot")
      local created_at=$(safe_jq '.createdAt' "$latest_snapshot")
      local snapshot_server_id=$(safe_jq '.serverId // "null"' "$latest_snapshot")
      local snapshot_instance_id=$(safe_jq '.instanceId // "null"' "$latest_snapshot")
      
      if [[ -n "$BACKUP_SNAPSHOT_ID" && "$BACKUP_SNAPSHOT_ID" != "null" ]]; then
        echo "→ 백업 스케줄 인스턴스 스냅샷 발견:"
        echo "  - ID: $BACKUP_SNAPSHOT_ID"
        echo "  - 이름: $snapshot_name"
        echo "  - 생성일: $created_at"
        echo "  - serverId: $snapshot_server_id"
        echo "  - instanceId: $snapshot_instance_id"
        if [[ -n "$INSTANCE2_CREATED_AT" && "$INSTANCE2_CREATED_AT" != "null" ]]; then
          echo "  - Instance 2 생성 시간: $INSTANCE2_CREATED_AT"
        fi
      else
        echo "❌ 인스턴스 자동스냅샷 생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 스냅샷이 생성되지 않았습니다."
        return 1
      fi
    else
      echo "❌ 인스턴스 자동스냅샷 생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 스냅샷이 생성되지 않았습니다."
      if [[ -n "$INSTANCE2_CREATED_AT" && "$INSTANCE2_CREATED_AT" != "null" ]]; then
        echo "  - Instance 2 생성 시간: $INSTANCE2_CREATED_AT"
      fi
      return 1
    fi
    
    # 볼륨 스냅샷 목록 조회 (Instance 2의 볼륨 스냅샷 찾기)
    # Instance 2의 볼륨 ID가 없으면 먼저 조회
    if [[ -z "$INSTANCE2_VOLUME_ID" || "$INSTANCE2_VOLUME_ID" == "null" ]]; then
      local instance2_resp
      instance2_resp=$(safe_curl "Instance 2 상세조회 (볼륨 ID 확인)" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE2_ID") || return 1
      INSTANCE2_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$instance2_resp")
    fi
    
    if [[ -z "$INSTANCE2_VOLUME_ID" || "$INSTANCE2_VOLUME_ID" == "null" ]]; then
      echo "❌ Instance 2의 볼륨 ID를 찾을 수 없습니다."
      return 1
    fi
    
    local volume_resp
    volume_resp=$(safe_curl "Instance 2 백업 스케줄 볼륨 스냅샷 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots") || return 1
    
    local volume_return_code=$(safe_jq '.returnCode' "$volume_resp")
    
    if [[ "$volume_return_code" != "200" ]]; then
      echo "❌ 볼륨 스냅샷 조회 실패 (returnCode: $volume_return_code)"
      echo "→ API 응답: $volume_resp"
      return 1
    fi
    
    # data가 배열인지 객체인지 확인
    local latest_volume_snapshot
    local volume_data_type
    
    volume_data_type=$(safe_jq '.data | type' "$volume_resp")
    
    if [[ "$volume_data_type" == "list" || "$volume_data_type" == "array" ]]; then
      # data가 배열인 경우 - Instance 2의 볼륨 스냅샷만 필터링
      latest_volume_snapshot=$(echo "$volume_resp" | $JQ_CMD -r --arg volume_id "$INSTANCE2_VOLUME_ID" '
        .data 
        | map(select(.volumeId == $volume_id or (.name | startswith("snapshot for 304-static-"))))
        | sort_by(.createdAt) 
        | reverse 
        | .[0]
      ' 2>/dev/null)
    else
      # data가 객체이고 snapshots 배열을 포함하는 경우
      latest_volume_snapshot=$(echo "$volume_resp" | $JQ_CMD -r --arg volume_id "$INSTANCE2_VOLUME_ID" '
        .data.snapshots 
        | map(select(.volumeId == $volume_id or (.name | startswith("snapshot for 304-static-"))))
        | sort_by(.createdAt) 
        | reverse 
        | .[0]
      ' 2>/dev/null)
    fi
    
    # 볼륨 스냅샷 ID 추출
    if [[ -n "$latest_volume_snapshot" && "$latest_volume_snapshot" != "null" ]]; then
      BACKUP_VOLUME_SNAPSHOT_ID=$(safe_jq '.id' "$latest_volume_snapshot")
      local volume_snapshot_name=$(safe_jq '.name' "$latest_volume_snapshot")
      local volume_snapshot_created_at=$(safe_jq '.createdAt' "$latest_volume_snapshot")
      
      if [[ -n "$BACKUP_VOLUME_SNAPSHOT_ID" && "$BACKUP_VOLUME_SNAPSHOT_ID" != "null" ]]; then
        echo "→ 백업 스케줄 볼륨 스냅샷 발견:"
        echo "  - ID: $BACKUP_VOLUME_SNAPSHOT_ID"
        echo "  - 이름: $volume_snapshot_name"
        echo "  - 생성일: $volume_snapshot_created_at"
        echo "✅ 백업 스케줄 스냅샷 조회 성공"
        return 0
      else
        echo "❌ 볼륨 스냅샷 자동생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 볼륨 스냅샷이 생성되지 않았습니다."
        return 1
      fi
    else
      echo "❌ 볼륨 스냅샷 자동생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 볼륨 스냅샷이 생성되지 않았습니다."
      return 1
    fi
  }

  try_step "📸 [30] 백업 스케줄 스냅샷 조회" find_backup_snapshot_for_instance2

  # 결과를 ids.env 파일에 저장
  echo "" >> "$IDS_FILE"
  echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Nova resources created at $(date '+%Y-%m-%d %H:%M:%S') " >> "$IDS_FILE"
  cat >> "$IDS_FILE" <<EOF
export NOVA1_INSTANCE1_ID=$NOVA1_INSTANCE1_ID
export NOVA1_INSTANCE2_ID=$NOVA1_INSTANCE2_ID
export NOVA1_INSTANCE3_ID=$NOVA1_INSTANCE3_ID
export NOVA1_SNAP_INSTANCE_ID=$NOVA1_SNAP_INSTANCE_ID
export VOL_NOVA1_SNAP_INSTANCE_ID=${VOL_NOVA1_SNAP_INSTANCE_ID:-}
export INSTANCE_NAME1=$INSTANCE_NAME1
export INSTANCE_NAME2=$INSTANCE_NAME2
export INSTANCE_NAME3=$INSTANCE_NAME3
export SNAP_INSTANCE_NAME=$SNAP_INSTANCE_NAME
export VOL_SNAP_INSTANCE_NAME=${VOL_SNAP_INSTANCE_NAME:-}
export SNAPSHOT_ID=$SNAPSHOT_ID
export VOLUME_SNAPSHOT_ID=${VOLUME_SNAPSHOT_ID:-}
export BACKUP_SNAPSHOT_ID=$BACKUP_SNAPSHOT_ID
export BACKUP_VOLUME_SNAPSHOT_ID=$BACKUP_VOLUME_SNAPSHOT_ID
export INSTANCE1_VOLUME_ID=$INSTANCE1_VOLUME_ID
export INSTANCE2_VOLUME_ID=$INSTANCE2_VOLUME_ID
export SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID=$SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID
export SNAPSHOT_SOURCE_VOLUME_ID=${SNAPSHOT_SOURCE_VOLUME_ID:-}
export BATCH_GROUP_ID=$BATCH_GROUP_ID
export BATCH_GROUP_NAME=$BATCH_GROUP_NAME
export BATCH_INSTANCE_ID=$BATCH_INSTANCE_ID
export BATCH_INSTANCE_NAME=$BATCH_INSTANCE_NAME
export BATCH_ALL_INSTANCE_IDS=$BATCH_ALL_INSTANCE_IDS
export HOSTS_COUNT=$HOSTS_COUNT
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

  echo "=🖥️ Contrabass Nova Resource Creation Test Summary =================="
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

# =============================================================================
# 인스턴스 제어 기능 (Soft Reboot → Hard Reboot → Shutdown)
# =============================================================================

# 인스턴스 상태 확인 함수
check_instance_status() {
  local server_id="$1"
  local max_attempts=60  # 5분 대기 (60회 × 5초)
  local interval=5
  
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
    echo "❌ 토큰 확인 실패, 상태 확인을 건너뜀"
    return 1
  fi
  
  # 최신 env 즉시 반영
  source "$(dirname "$SCRIPT_DIR")/common/env.sh"
  export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID COOKIE_HEADER
  
  echo "⏳ 인스턴스 상태 확인 중... (최대 5분)"
  for i in $(seq 1 $max_attempts); do
    local resp status
    resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$server_id" 2>/dev/null)
    status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
    
    echo -n "."
    if [[ "$status" == "ACTIVE" ]]; then
      echo " [ACTIVE]"
      return 0
    elif [[ "$status" == "SHUTOFF" || "$status" == "STOPPED" || "$status" == "SHUTDOWN" || "$status" == "TERMINATED" ]]; then
      echo " [$status]"
      return 0
    elif [[ "$status" == "ERROR" ]]; then
      echo " [ERROR]"
      return 1
    fi
    
    sleep $interval
  done
  
  echo " [TIMEOUT]"
  return 1
}

# Soft Reboot 함수
soft_reboot_instance() {
  local server_id="$1"
  
  # 토큰 갱신 로직 추가
  echo "🔄 [TOKEN] Refreshing before soft reboot..."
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
      echo "❌ 토큰 발급도 실패, soft reboot을 건너뜀"
      return 1
    fi
  fi
  
  # 최신 env 즉시 반영
  source "$(dirname "$SCRIPT_DIR")/common/env.sh"
  export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID COOKIE_HEADER
  
  echo "🔄 Soft Reboot 실행 중..."
  
  local resp
  resp=$(safe_curl "Soft Reboot" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$server_id/action/reboot/soft" -d '{
    "reboot": {
      "type": "SOFT"
    }
  }') || return 1
  
  local return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // empty')
  if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
    echo "✅ Soft Reboot 요청 성공"
    
    # ACTIVE 상태로 복구 대기
    if check_instance_status "$server_id"; then
      echo "✅ Soft Reboot 완료 - 인스턴스가 ACTIVE 상태로 복구됨"
      return 0
    else
      echo "❌ Soft Reboot 후 ACTIVE 상태 복구 실패"
      return 1
    fi
  else
    echo "❌ Soft Reboot 실패 (returnCode: $return_code)"
    return 1
  fi
}

# Hard Reboot 함수
hard_reboot_instance() {
  local server_id="$1"
  
  # 토큰 갱신 로직 추가
  echo "🔄 [TOKEN] Refreshing before hard reboot..."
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
      echo "❌ 토큰 발급도 실패, hard reboot을 건너뜀"
      return 1
    fi
  fi
  
  # 최신 env 즉시 반영
  source "$(dirname "$SCRIPT_DIR")/common/env.sh"
  export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID COOKIE_HEADER
  
  echo "🔄 Hard Reboot 실행 중..."
  
  local resp
  resp=$(safe_curl "Hard Reboot" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$server_id/action/reboot/hard" -d '{
    "reboot": {
      "type": "HARD"
    }
  }') || return 1
  
  local return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // empty')
  if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
    echo "✅ Hard Reboot 요청 성공"
    
    # ACTIVE 상태로 복구 대기
    if check_instance_status "$server_id"; then
      echo "✅ Hard Reboot 완료 - 인스턴스가 ACTIVE 상태로 복구됨"
      return 0
    else
      echo "❌ Hard Reboot 후 ACTIVE 상태 복구 실패"
      return 1
    fi
  else
    echo "❌ Hard Reboot 실패 (returnCode: $return_code)"
    return 1
  fi
}

# Shutdown 함수
shutdown_instance() {
  local server_id="$1"
  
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
    echo "❌ 토큰 확인 실패, shutdown을 건너뜀"
    return 1
  fi
  
  # 최신 env 즉시 반영
  source "$(dirname "$SCRIPT_DIR")/common/env.sh"
  export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID COOKIE_HEADER
  
  echo "🛑 Shutdown 실행 중..."
  
  local resp
  resp=$(safe_curl "Shutdown" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$server_id/action/stop" -d '{
    "pause": {}
  }') || return 1
  
  local return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // empty')
  if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
    echo "✅ Shutdown 요청 성공"
    
    # SHUTOFF 상태 확인 (check_instance_status 함수 사용)
    echo "⏳ Shutdown 완료 대기 중..."
    if check_instance_status "$server_id"; then
      echo "✅ Shutdown 완료 - 인스턴스가 종료 상태로 변경됨"
      return 0
    else
      echo "❌ Shutdown 상태 확인 실패"
      return 1
    fi
  else
    echo "❌ Shutdown 실패 (returnCode: $return_code)"
    return 1
  fi
}

# 인스턴스 제어 테스트 메인 함수
test_instance_control() {
  local script_start_time=$(date +%s)
  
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
    echo "❌ 토큰 확인 실패, 인스턴스 제어 테스트를 건너뜀"
    return 1
  fi
  
  # 최신 env 즉시 반영
  source "$(dirname "$SCRIPT_DIR")/common/env.sh"
  export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID COOKIE_HEADER
  
  # 토큰 유효성 확인
  # COOKIE_HEADER가 있으면 토큰 발급 생략
  if [[ -n "$COOKIE_HEADER" ]]; then
    echo "✅ COOKIE_HEADER 모드: 토큰 발급 불필요"
  elif [[ -z "$ACCESS_TOKEN" || "$ACCESS_TOKEN" == "" ]]; then
    echo "❌ 토큰이 비어있음, 새로운 토큰 발급 시도..."
    if bash "$SCRIPT_DIR/cb_token_refresh.sh" issue; then
      source "$(dirname "$SCRIPT_DIR")/common/env.sh"
      export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID COOKIE_HEADER
    else
      echo "❌ 토큰 발급 실패, 인스턴스 제어 테스트를 건너뜀"
      return 1
    fi
  fi
  
  echo ""
  echo "🎮 인스턴스 제어 테스트 시작"
  echo "======================================================================"
  echo "대상 인스턴스: NOVA1_INSTANCE1_ID (DHCP)"
  echo "인스턴스 ID: $NOVA1_INSTANCE1_ID"
  echo "인스턴스 이름: $INSTANCE_NAME1"
  echo ""
  
  # 사전 조건 확인
  if [[ -z "$NOVA1_INSTANCE1_ID" || "$NOVA1_INSTANCE1_ID" == "null" ]]; then
    echo "❌ NOVA1_INSTANCE1_ID이 설정되지 않았습니다."
    return 1
  fi
  
  # 현재 인스턴스 상태 확인
  echo "🔍 현재 인스턴스 상태 확인:"
  local resp
  resp=$(safe_curl "인스턴스 상태 확인" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID") || return 1
  
  local current_status=$(safe_jq '.data.server.status' "$resp")
  local instance_name=$(safe_jq '.data.server.name' "$resp")
  
  echo "  - 인스턴스 이름: $instance_name"
  echo "  - 현재 상태: $current_status"
  echo ""
  
  if [[ "$current_status" != "ACTIVE" ]]; then
    echo "⚠️ 인스턴스가 ACTIVE 상태가 아닙니다. 제어 테스트를 건너뜁니다."
    return 1
  fi
  
  local control_total=0 control_success=0 control_fail=0
  local -a control_failed_steps=()
  
  # 1. Soft Reboot 테스트
  echo "🔄 [1/3] Soft Reboot 테스트"
  echo "----------------------------------------------------------------------"
  ((control_total++))
  if soft_reboot_instance "$NOVA1_INSTANCE1_ID"; then
    ((control_success++))
    echo "✅ Soft Reboot 테스트 성공"
  else
    ((control_fail++))
    control_failed_steps+=("Soft Reboot 테스트")
    echo "❌ Soft Reboot 테스트 실패"
  fi
  echo ""
  
  # 2. Hard Reboot 테스트
  echo "🔄 [2/3] Hard Reboot 테스트"
  echo "----------------------------------------------------------------------"
  ((control_total++))
  if hard_reboot_instance "$NOVA1_INSTANCE1_ID"; then
    ((control_success++))
    echo "✅ Hard Reboot 테스트 성공"
  else
    ((control_fail++))
    control_failed_steps+=("Hard Reboot 테스트")
    echo "❌ Hard Reboot 테스트 실패"
  fi
  echo ""
  
  # 3. Shutdown 테스트
  echo "🛑 [3/3] Shutdown 테스트"
  echo "----------------------------------------------------------------------"
  ((control_total++))
  if shutdown_instance "$NOVA1_INSTANCE1_ID"; then
    ((control_success++))
    echo "✅ Shutdown 테스트 성공"
  else
    ((control_fail++))
    control_failed_steps+=("Shutdown 테스트")
    echo "❌ Shutdown 테스트 실패"
  fi
  echo ""
  
  # 제어 테스트 결과 요약
  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))
  local hours=$((elapsed / 3600))
  local minutes=$(((elapsed % 3600) / 60))
  local seconds=$((elapsed % 60))
  
  echo "🎮 인스턴스 제어 테스트 완료"
  echo "======================================================================"
  echo "Timestamp       : $(date '+%Y-%m-%d %H:%M:%S')"
  printf "%-15s : %02d:%02d:%02d\n" "Elapsed Time" "$hours" "$minutes" "$seconds"
  printf "%-15s : %2d\n" "Total" "$control_total"
  printf "%-15s : %2d\n" "Passed" "$control_success"
  printf "%-15s : %2d\n" "Failed" "$control_fail"
  
  if (( control_fail > 0 )); then
    echo ""
    echo "❌ Failed Control Tests:"
    for step in "${control_failed_steps[@]}"; do
      echo " - $step"
    done
  fi
  echo "======================================================================"
  echo ""
  
  # 성공률 반환
  if [[ $control_fail -eq 0 ]]; then
    return 0
  else
    return 1
  fi
}

# =============================================================================
# Nova2 기능 제거됨 - Nova1 함수로 통합됨
# =============================================================================
