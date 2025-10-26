#!/bin/bash
# Contrabass 3.0.4 Nova2 리소스 생성 스크립트
# - 인스턴스 1개만 생성 및 관리

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

create_nova2_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_create_nova2_${TIMESTAMP}.log"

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
  INSTANCE_NAME1="304-nova2-$TS"      # 20자 (30자 이하)
  
  # 대기 시간 설정 (초 단위)
  INSTANCE_WAIT_TIMEOUT=300  # 60회 × 5초 = 300초 (5분)
  INSTANCE_WAIT_INTERVAL=5

  # 사전조건 확인 (Nova2는 기본적인 것만)
  if [[ -z "$FLAVOR_ID" || -z "$DHCP_NETWORK_ID" || -z "$SG_ID" || -z "$VOLUME_TYPE_ID" || -z "$IMAGE_ID" ]]; then
    echo "❌ 사전조건이 충족되지 않았습니다."
    echo "   다음 리소스들이 필요합니다:"
    echo "   - FLAVOR_ID: $FLAVOR_ID"
    echo "   - DHCP_NETWORK_ID: $DHCP_NETWORK_ID"
    echo "   - SG_ID: $SG_ID"
    echo "   - VOLUME_TYPE_ID: $VOLUME_TYPE_ID"
    echo "   - IMAGE_ID2: $IMAGE_ID"
    echo ""
    echo "   먼저 '사전조건'을 실행해주세요."
    read -rp "Press Enter to continue..."
    return 1
  fi

  # [1] 인스턴스 생성 (DHCP) - 스냅샷 자동생성 활성화
  create_instance_dhcp() {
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
      echo "❌ 토큰 확인 실패, 인스턴스 생성을 건너뜀"
      return 1
    fi
    
    # 현재 시간에서 2분 후로 설정
    local current_hour=$(date +%-H)  # 앞의 0 제거
    local current_minute=$(date +%-M)  # 앞의 0 제거
    local backup_minute=$((current_minute + 2))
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
    
    echo "⏰ 백업 스케줄 시간: ${backup_hour}시 ${backup_minute}분 (현재 시간 + 2분)"
    
    local resp
    resp=$(safe_curl "Instance 생성 (DHCP) - 스냅샷 자동생성 활성화" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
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

    NOVA2_INSTANCE1_ID=$(safe_jq '.data.server.id' "$resp") || return 1
    echo "→ DHCP Instance ID: $NOVA2_INSTANCE1_ID"
    NOVA2_INSTANCE1_ID="$NOVA2_INSTANCE1_ID"
    [[ -n "$NOVA2_INSTANCE1_ID" && "$NOVA2_INSTANCE1_ID" != "null" ]]
  }

  # [2] 인스턴스 1 ACTIVE 상태 대기
  wait_instance1_active() {
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / INSTANCE_WAIT_INTERVAL))
    echo -n "⏳ Instance 1 ACTIVE 상태 대기 (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    for i in $(seq 1 $max_attempts); do
      sleep $INSTANCE_WAIT_INTERVAL
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA2_INSTANCE1_ID" 2>/dev/null)
      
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
    resp=$(safe_curl "Instance 1 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA2_INSTANCE1_ID") || return 1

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

  # [4] 인스턴스 복제
  replicate_instance() {
    local TS=$(date +%y%m%d%H%M)
    local REPLICATE_INSTANCE_NAME="304-nova2-${TS}_copy"
    
    local resp
    resp=$(safe_curl "인스턴스 복제" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$NOVA2_INSTANCE1_ID/replication?providerId=$PROVIDER_ID&autoDelete=true" -d '{
      "server": {
        "name": "'"$REPLICATE_INSTANCE_NAME"'",
        "description": "'"$INSTANCE_NAME1"'의 복제 인스턴스",
        "availabilityZone": "nova",
        "hypervisorHostname": "'"$INSTANCE1_HOST_NAME"'",
        "flavorRef": "'"$FLAVOR_ID"'",
        "imageRef": "'"$IMAGE_ID"'",
        "networks": [
          {
            "uuid": "'"$DHCP_NETWORK_ID"'"
          }
        ],
        "blockDeviceMappingV2": [
          {
            "uuid": "'"$INSTANCE1_VOLUME_ID"'",
            "deleteOnTermination": true,
            "sourceVolumeType": "'"$VOLUME_TYPE_ID"'",
            "targetVolumeType": "'"$VOLUME_TYPE_ID"'"
          }
        ],
        "securityGroups": [
          {
            "name": "'"$SG_NAME"'"
          }
        ],
        "osDcfDiskConfig": "AUTO",
        "configDrive": "True",
        "userData": "IyEvYmluL2Jhc2gKZWNobyAicm9vdDpjbG91ZDEyMzQiIHwgY2hwYXNzd2Q=",
        "tags": []
      },
      "osSchedulerHints": {}
    }') || return 1

    # API 응답 상세 출력
    echo "🔍 복제 API 응답:"
    echo "$resp" | jq '.' | head -30
    
    local return_code=$(safe_jq '.body.returnCode' "$resp")
    local return_message=$(safe_jq '.body.returnMessage' "$resp")
    local status_code=$(safe_jq '.statusCode' "$resp")
    
    echo "→ 복제 API 응답 정보:"
    echo "  - Return Code: $return_code"
    echo "  - Return Message: $return_message"
    echo "  - Status Code: $status_code"
    
    # 복제 인스턴스 ID 추출 시도 (응답 구조에 따라 다를 수 있음)
    NOVA2_INSTANCE2_ID=$(safe_jq '.data.request.server.name' "$resp") || echo "null"
    echo "→ 복제 인스턴스 이름: $NOVA2_INSTANCE2_ID"
    
    # API 호출 성공 여부만 확인 (복제는 시간이 오래 걸리므로 ID 추출은 선택사항)
    if [[ "$return_code" == "200" && "$status_code" == "OK" ]]; then
      echo "✅ 복제 API 호출 성공"
      return 0
    else
      echo "❌ 복제 API 호출 실패"
      return 1
    fi
  }


  # Nova2 리소스 생성 함수 순차 실행 (인스턴스 생성 + 복제)
  echo "🖥️ Nova2 인스턴스 생성 및 복제 테스트 시작"
  echo "인스턴스명: $INSTANCE_NAME1"
  echo ""
  
  try_step "🖥️ [1] Instance 생성 (DHCP)" create_instance_dhcp
  try_step "⏳ [2] Instance 1 ACTIVE 대기" wait_instance1_active
  try_step "📋 [3] Instance 1 상세조회" get_instance1_details
  try_step "🔄 [4] 인스턴스 복제" replicate_instance

  # 결과를 ids.env 파일에 저장
  echo "" >> "$IDS_FILE"
  echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Nova2 resources created at $(date '+%Y-%m-%d %H:%M:%S') " >> "$IDS_FILE"
  cat >> "$IDS_FILE" <<EOF
export NOVA2_INSTANCE1_ID=$NOVA2_INSTANCE1_ID
export NOVA2_INSTANCE2_ID=$NOVA2_INSTANCE2_ID
export INSTANCE_NAME1=$INSTANCE_NAME1
export INSTANCE1_HOST_NAME=$INSTANCE1_HOST_NAME
export INSTANCE1_VOLUME_ID=$INSTANCE1_VOLUME_ID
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

  echo "=🖥️ Contrabass Nova2 Resource Creation Test Summary =================="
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