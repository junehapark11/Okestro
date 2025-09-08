#!/bin/bash
# Contrabass 3.0.4 Nova 리소스 생성 스크립트
# - Instance 생성 및 관리 (DHCP/STATIC IP)

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

create_nova_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_create_nova.log"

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

  TS=$(date +%y%m%d%H%M)    # 10자리로 단축 (년도 2자리, 초 제거)
  INSTANCE_NAME1="304bqa-dhcp-qemu-$TS"      # 27자 (30자 이하)
  INSTANCE_NAME2="304bqa-static-$TS"    # 23자 (30자 이하)
  INSTANCE_NAME3="304bqa-nonstop-$TS"   # 24자 (30자 이하)
  
  # 대기 시간 설정 (초 단위)
  INSTANCE_WAIT_TIMEOUT=90  # 18회 × 5초 = 90초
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
        "imageRef": "'"$IMAGE_ID2"'",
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
            "uuid": "'"$IMAGE_ID2"'",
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

    SERVER_ID1=$(safe_jq '.data.server.id' "$resp") || return 1
    echo "→ DHCP Instance ID: $SERVER_ID1"
    SERVER_ID1="$SERVER_ID1"
    [[ -n "$SERVER_ID1" && "$SERVER_ID1" != "null" ]]
  }

  # [2] 인스턴스 1 ACTIVE 상태 대기
  wait_instance1_active() {
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / INSTANCE_WAIT_INTERVAL))
    echo -n "⏳ Instance 1 ACTIVE 상태 대기 (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    for i in $(seq 1 $max_attempts); do
      sleep $INSTANCE_WAIT_INTERVAL
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$SERVER_ID1" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | jq -r '.data.server.status // empty' 2>/dev/null || echo "")
      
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
    resp=$(safe_curl "Instance 1 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$SERVER_ID1") || return 1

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
    resp=$(safe_curl "Instance 3 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$SERVER_ID3") || return 1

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

  # 5. 인스턴스 생성 (수동 IP)
  create_instance_static() {
    local resp
    resp=$(safe_curl "Instance 생성 (STATIC IP)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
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
      "osSchedulerHints": {}
    }') || return 1

    SERVER_ID2=$(safe_jq '.data.server.id' "$resp") || return 1
    echo "→ STATIC Instance ID: $SERVER_ID2"
    SERVER_ID2="$SERVER_ID2"
    [[ -n "$SERVER_ID2" && "$SERVER_ID2" != "null" ]]
  }

  # 6. 인스턴스 생성 (무중단 테스트용)
  create_instance_nonstop() {
    local resp
    resp=$(safe_curl "Instance 생성 (NONSTOP)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$INSTANCE_NAME3"'",
        "description": "무중단 테스트",
        "imageRef": "'"$IMAGE_ID2"'",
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
            "uuid": "'"$IMAGE_ID2"'",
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

    SERVER_ID3=$(safe_jq '.data.server.id' "$resp") || return 1
    echo "→ Instance 3 ID: $SERVER_ID3"
    SERVER_ID3="$SERVER_ID3"
    [[ -n "$SERVER_ID3" && "$SERVER_ID3" != "null" ]]
  }

  # 7. 인스턴스 3 ACTIVE 상태 대기
  wait_instance3_active() {
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / INSTANCE_WAIT_INTERVAL))
    echo -n "⏳ Instance 3 ACTIVE 상태 대기 (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    for i in $(seq 1 $max_attempts); do
      sleep $INSTANCE_WAIT_INTERVAL
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$SERVER_ID3" 2>/dev/null)
      status=$(echo "$resp" | jq -r '.data.server.status // empty' 2>/dev/null || echo "")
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
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$SERVER_ID2" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | jq -r '.data.server.status // empty' 2>/dev/null || echo "")
      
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
    resp=$(safe_curl "Instance 2 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$SERVER_ID2") || return 1

    local instance_name=$(safe_jq '.data.server.name' "$resp")
    local status=$(safe_jq '.data.server.status' "$resp")
    local flavor_id=$(safe_jq '.data.server.flavor.id' "$resp")
    
    echo "→ Instance 2 상세정보:"
    echo "  - Name: $instance_name"
    echo "  - Status: $status"
    echo "  - Flavor ID: $flavor_id"
    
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
    local top10_instances=$(echo "$resp" | jq -r '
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
    echo "   - SERVER_ID1: $SERVER_ID1"
    echo "   - SERVER_ID2: $SERVER_ID2"
    echo ""
    
    # 최근 10개 인스턴스 모두 출력
    while IFS='|' read -r index instance_id instance_name instance_status created_at; do
      ((count++))
      echo "  [$index] ID: $instance_id | Name: $instance_name | Status: $instance_status | Created: $created_at"
      
      if [[ "$instance_id" == "$SERVER_ID1" ]]; then
        instance1_found=true
        echo "    ✓ Instance 1 (DHCP) 발견!"
      elif [[ "$instance_id" == "$SERVER_ID2" ]]; then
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
    status_resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$SERVER_ID1" 2>/dev/null)
    local instance_status=$(echo "$status_resp" | jq -r '.data.server.status // empty' 2>/dev/null || echo "")
    echo "   - Instance 1 Status: $instance_status"
    
    if [[ "$instance_status" != "ACTIVE" ]]; then
      echo "❌ 인스턴스가 ACTIVE 상태가 아닙니다. 웹콘솔 생성 불가."
      return 1
    fi
    
    local resp
    local url="$DOMAIN/compute/servers/$SERVER_ID1/remote-consoles"
    echo "🔍 웹콘솔 생성 URL: $url"
    
    resp=$(safe_curl "웹콘솔 접근 생성" "${CURL_OPTS[@]}" -X POST "$url" -d '{
      "remote_console": {
        "protocol": "vnc",
        "type": "novnc"
      }
    }') || return 1

    # 디버깅: 응답 구조 확인
    echo "🔍 웹콘솔 API 응답:"
    echo "$resp" | jq '.' | head -10
    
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
    resp=$(safe_curl "Instance 1 사양 변경" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$SERVER_ID1/action/resize" -d '{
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
              resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$SERVER_ID1" 2>/dev/null)
      
      status=$(echo "$resp" | jq -r '.data.server.status // empty' 2>/dev/null || echo "")
      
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
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$SERVER_ID1" 2>/dev/null)
      
      status=$(echo "$resp" | jq -r '.data.server.status // empty' 2>/dev/null || echo "")
      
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
    resp=$(safe_curl "인스턴스 1에 네트워크 추가" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$SERVER_ID1/os-interface" -d '{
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
    local SNAPSHOT_NAME="snapshot-304bqa-dhcp-qemu-$TS"
    
    local resp
    resp=$(safe_curl "인스턴스 1 스냅샷 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/snapshots" -d '{
      "snapshot": {
        "name": "'"$SNAPSHOT_NAME"'"
      },
      "serverId": "'"$SERVER_ID1"'",
      "projectId": "'"$PROJECT_ID"'"
    }') || return 1

    # 디버깅: API 응답 구조 확인
    echo "🔍 스냅샷 생성 API 응답:"
    echo "$resp" | jq '.' | head -20

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local snapshot_id=$(safe_jq '.data.imageId' "$resp")  # Contrabass 3.0.4에서는 imageId로 반환
    local snapshot_name="$SNAPSHOT_NAME"  # 요청한 이름 사용
    local snapshot_status="creating"  # 스냅샷은 생성 중 상태로 가정
    
    echo "🔍 스냅샷 ID 추출: $snapshot_id"
    
    echo "→ 인스턴스 1 스냅샷 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Snapshot ID: $snapshot_id"
    echo "  - Snapshot Name: $snapshot_name"
    echo "  - Snapshot Status: $snapshot_status"
    echo "  - Server ID: $SERVER_ID1"
    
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

  # 17. 인스턴스 1 볼륨 스냅샷 생성
  create_instance1_volume_snapshot() {
    local TS=$(date +%y%m%d%H%M)
    local VOLUME_SNAPSHOT_NAME="304bqa-dhcp-qemu-$TS-autovolumensap"
    
    # 인스턴스 1의 볼륨 ID 확인
    if [[ -z "$INSTANCE1_VOLUME_ID" ]]; then
      echo "❌ 인스턴스 1의 볼륨 ID가 없습니다. 인스턴스 상세 조회를 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "인스턴스 1 볼륨 스냅샷 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/snapshots" -d '{
      "snapshot": {
        "name": "'"$VOLUME_SNAPSHOT_NAME"'",
        "description": "",
        "volumeId": "'"$INSTANCE1_VOLUME_ID"'",
        "force": true
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local volume_snapshot_id=$(safe_jq '.data.snapshot.id' "$resp")
    local volume_snapshot_name=$(safe_jq '.data.snapshot.name' "$resp")
    local volume_snapshot_status=$(safe_jq '.data.snapshot.status' "$resp")
    local volume_id=$(safe_jq '.data.snapshot.volumeId' "$resp")
    
    echo "→ 인스턴스 1 볼륨 스냅샷 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume Snapshot ID: $volume_snapshot_id"
    echo "  - Volume Snapshot Name: $volume_snapshot_name"
    echo "  - Volume Snapshot Status: $volume_snapshot_status"
    echo "  - Source Volume ID: $volume_id"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 인스턴스 1 볼륨 스냅샷 생성 성공"
      # 볼륨 스냅샷 ID를 전역 변수에 저장
      VOLUME_SNAPSHOT_ID="$volume_snapshot_id"
      return 0
    else
      echo "❌ 인스턴스 1 볼륨 스냅샷 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # 18. 볼륨 스냅샷으로부터 인스턴스 생성
  create_instance_from_volume_snapshot() {
    local TS=$(date +%y%m%d%H%M)
    local VOL_SNAP_INSTANCE_NAME="304bqa-dhcp-qemu-$TS-from-vol-snap"
    
    # 볼륨 스냅샷 ID 확인
    if [[ -z "$VOLUME_SNAPSHOT_ID" ]]; then
      echo "❌ 볼륨 스냅샷 ID가 없습니다. 볼륨 스냅샷 생성을 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "볼륨 스냅샷으로부터 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$VOL_SNAP_INSTANCE_NAME"'",
        "description": "",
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
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "snapshot",
            "uuid": "'"$VOLUME_SNAPSHOT_ID"'",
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
    
    echo "→ 볼륨 스냅샷으로부터 인스턴스 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Server ID: $server_id"
    echo "  - Server Name: $server_name"
    echo "  - Server Status: $server_status"
    echo "  - Source Volume Snapshot ID: $VOLUME_SNAPSHOT_ID"
    echo "  - Flavor ID: $FLAVOR_ID"
    echo "  - Network ID: $DHCP_NETWORK_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 볼륨 스냅샷으로부터 인스턴스 생성 성공"
      # 볼륨 스냅샷 인스턴스 ID를 전역 변수에 저장
      VOL_SNAP_SERVER_ID="$server_id"
      VOL_SNAP_INSTANCE_NAME="$server_name"
      return 0
    else
      echo "❌ 볼륨 스냅샷으로부터 인스턴스 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # 19. 스냅샷으로부터 인스턴스 생성
  create_instance_from_snapshot() {
    local TS=$(date +%y%m%d%H%M)
    local SNAP_INSTANCE_NAME="snap-304bqa-dhcp-qemu-$TS"
    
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
      SNAP_SERVER_ID="$server_id"
      SNAP_INSTANCE_NAME="$server_name"
      return 0
    else
      echo "❌ 스냅샷으로부터 인스턴스 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # 20. 무중단 인스턴스 설정 후 안정화 대기
  wait_nonstop_instance_stabilization() {
    echo "⏳ 무중단 인스턴스 설정 후 안정화를 위해 90초 대기..."
    sleep 90
    echo "→ 90초 대기 완료, 무중단 인스턴스 설정이 안정화됨"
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
    resp=$(safe_curl "무중단 인스턴스 설정 (ON)" "${CURL_OPTS[@]}" -X PUT "$DOMAIN/compute/servers/$SERVER_ID3" -d '{
      "server": {
        "id": "'"$SERVER_ID3"'",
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
    resp=$(safe_curl "무중단 인스턴스 변경 1차 (마이그레이션 플레이버)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$SERVER_ID3/action/resize" -d '{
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
    resp=$(safe_curl "무중단 인스턴스 변경 2차 (무중단 플레이버)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$SERVER_ID3/action/resize" -d '{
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

    # data가 배열인지 객체인지 확인
    local snapshots_data
    snapshots_data=$(jq -r '.data' <<<"$resp" 2>/dev/null)
    
    # data가 배열인 경우와 객체인 경우 모두 처리
    local latest_snapshot
    if echo "$snapshots_data" | jq -e 'type == "array"' >/dev/null 2>&1; then
      # data가 배열인 경우
      latest_snapshot=$(jq -r '.data | sort_by(.createdAt) | reverse | .[0]' <<<"$resp" 2>/dev/null)
    else
      # data가 객체이고 snapshots 배열을 포함하는 경우
      latest_snapshot=$(jq -r '.data.snapshots | sort_by(.createdAt) | reverse | .[0]' <<<"$resp" 2>/dev/null)
    fi
    
    if [[ -n "$latest_snapshot" && "$latest_snapshot" != "null" ]]; then
      SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID=$(jq -r '.id' <<<"$latest_snapshot" 2>/dev/null)
      local snapshot_name=$(jq -r '.name' <<<"$latest_snapshot" 2>/dev/null)
      local snapshot_status=$(jq -r '.status' <<<"$latest_snapshot" 2>/dev/null)
      local volume_id=$(jq -r '.volumeId' <<<"$latest_snapshot" 2>/dev/null)
      local snapshot_size=$(jq -r '.size' <<<"$latest_snapshot" 2>/dev/null)
      local created_at=$(jq -r '.createdAt' <<<"$latest_snapshot" 2>/dev/null)
      
      echo "→ 가장 최근 볼륨 스냅샷 발견:"
      echo "  - ID: $SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID"
      echo "  - 이름: $snapshot_name"
      echo "  - 상태: $snapshot_status"
      echo "  - 원본 볼륨 ID: $volume_id"
      echo "  - 크기(GB): $snapshot_size"
      echo "  - 생성일: $created_at"
      echo "✅ 가장 최근 볼륨 스냅샷 조회 성공"
    else
      SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID=""
      echo "→ 볼륨 스냅샷 없음"
      echo "✅ 가장 최근 볼륨 스냅샷 조회 완료"
    fi
    
    return 0
  }


  # Nova 리소스 생성 함수 순차 실행
  try_step "🖥️ [1] Instance 생성 (DHCP)" create_instance_dhcp
  try_step "⏳ [2] Instance 1 ACTIVE 대기" wait_instance1_active
  try_step "📋 [3] Instance 1 상세조회" get_instance1_details
  try_step "🖥️ [4] Instance 생성 (STATIC IP)" create_instance_static
  try_step "⏳ [5] Instance 2 ACTIVE 대기" wait_instance2_active
  try_step "📋 [6] Instance 2 상세조회" get_instance2_details
  try_step "📋 [7] Instance 목록 조회" get_instance_list
  try_step "🖥️ [8] 웹콘솔 접근 생성" create_remote_console
  try_step "⚙️ [9] Instance 1 사양 변경 (마이그레이션 플레이버)" resize_instance1
  try_step "⏳ [10] Instance 1 사양 변경 상태 확인" check_instance1_resize_status
  try_step "⏳ [11] Instance 1 RESIZE → ACTIVE 대기" wait_instance1_resize_to_active
  try_step "🔗 [12] 인스턴스 1에 네트워크 추가" attach_network_to_instance1
  try_step "💾 [13] 인스턴스 1 볼륨 스냅샷 생성" create_instance1_volume_snapshot
  try_step "📸 [14] 인스턴스 1 스냅샷 생성" create_instance1_snapshot
  try_step "🖥️ [15] 볼륨 스냅샷으로부터 인스턴스 생성" create_instance_from_volume_snapshot
  try_step "🖥️ [16] 스냅샷으로부터 인스턴스 생성" create_instance_from_snapshot
  try_step "🖥️ [17] Instance 생성 (NONSTOP)" create_instance_nonstop
  try_step "⏳ [18] Instance 3 ACTIVE 대기" wait_instance3_active
  try_step "📋 [19] Instance 3 상세조회" get_instance3_details
  try_step "🔄 [20] 무중단 인스턴스 설정 (ON)" enable_nonstop_instance
  try_step "⏳ [21] 무중단 인스턴스 설정 안정화 대기 (90초)" wait_nonstop_instance_stabilization
  try_step "🚀 [22] 무중단 인스턴스 변경 1차 (마이그레이션 플레이버로 증가)" nonstop_resize_instance3_to_migration
  try_step "⏳ [23] 무중단 인스턴스 변경 1차 후 안정화 대기 (60초)" wait_nonstop_resize1_stabilization
  try_step "🚀 [24] 무중단 인스턴스 변경 2차 (무중단 플레이버로 감소)" nonstop_resize_instance3_to_nonstop
  try_step "🔍 [25] 인스턴스 스냅샷 생성 후 자동 생성된 볼륨 스냅샷 조회" find_latest_volume_snapshot

  # 결과를 ids.env 파일에 저장
  echo "" >> "$IDS_FILE"
  echo "----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Nova resources created at $(date '+%Y-%m-%d %H:%M:%S') " >> "$IDS_FILE"
  cat >> "$IDS_FILE" <<EOF
export SERVER_ID1=$SERVER_ID1
export SERVER_ID2=$SERVER_ID2
export SERVER_ID3=$SERVER_ID3
export SNAP_SERVER_ID=$SNAP_SERVER_ID
export VOL_SNAP_SERVER_ID=$VOL_SNAP_SERVER_ID
export INSTANCE_NAME1=$INSTANCE_NAME1
export INSTANCE_NAME2=$INSTANCE_NAME2
export INSTANCE_NAME3=$INSTANCE_NAME3
export SNAP_INSTANCE_NAME=$SNAP_INSTANCE_NAME
export VOL_SNAP_INSTANCE_NAME=$VOL_SNAP_INSTANCE_NAME
export SNAPSHOT_ID=$SNAPSHOT_ID
export VOLUME_SNAPSHOT_ID=$VOLUME_SNAPSHOT_ID
export INSTANCE1_VOLUME_ID=$INSTANCE1_VOLUME_ID
export SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID=$SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID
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
