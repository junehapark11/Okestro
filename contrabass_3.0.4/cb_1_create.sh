#!/bin/bash
# Contrabass 3.0.4 리소스 생성 스크립트

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

# ids.env 파일 내용 삭제 함수
clear_ids_env() {
  if [[ -f "$IDS_FILE" ]]; then
    echo "# ids.env file cleared at $(date '+%Y-%m-%d %H:%M:%S')" > "$IDS_FILE"
    echo "# This file contains exported resource IDs for Contrabass testing" >> "$IDS_FILE"
    echo "" >> "$IDS_FILE"
    echo "✅ ids.env 파일 내용이 삭제되었습니다."
  else
    echo "⚠️ ids.env 파일이 존재하지 않습니다."
  fi
}

# 새로운 create_resources 함수 - 서브메뉴 제공
create_resources() {
  local script_start_time="${1:-$(date +%s)}"
  
  while true; do
    clear
    cat <<EOF
----------------------------------------------------------------------
▶ MAIN MENU > CONTRABASS 3.0.4 TEST > Select Env > $ENVIRONMENT MODE > Create Resources

 1) 사전조건 (Prerequisites)
 2) Nova
 3) Cinder
 4) Neutron
 5) Keystone
 6) Swift
 7) Octavia
 0) Back
----------------------------------------------------------------------
EOF

    read -rp "Select Resource Type > " resource_choice
    echo ""

    case "$resource_choice" in
      1) 
        create_prerequisites "$script_start_time"
        ;;
      2) 
        echo "🖥️ Nova 리소스 생성 기능은 아직 구현되지 않았습니다."
        read -rp "Press Enter to continue..."
        ;;
      3) 
        echo "💾 Cinder 리소스 생성 기능은 아직 구현되지 않았습니다."
        read -rp "Press Enter to continue..."
        ;;
      4) 
        echo "🌐 Neutron 리소스 생성 기능은 아직 구현되지 않았습니다."
        read -rp "Press Enter to continue..."
        ;;
      5) 
        echo "🔐 Keystone 리소스 생성 기능은 아직 구현되지 않았습니다."
        read -rp "Press Enter to continue..."
        ;;
      6) 
        echo "☁️ Swift 리소스 생성 기능은 아직 구현되지 않았습니다."
        read -rp "Press Enter to continue..."
        ;;
      7) 
        echo "⚖️ Octavia 리소스 생성 기능은 아직 구현되지 않았습니다."
        read -rp "Press Enter to continue..."
        ;;
      0) 
        return 0
        ;;
      *) 
        echo "❌ Invalid input."
        sleep 1
        ;;
    esac
  done
}

# 기존 create_resources 함수를 create_prerequisites로 이름 변경
create_prerequisites() {
  local script_start_time="${1:-$(date +%s)}"
  local IDS_FILE="$SCRIPT_DIR/ids.env"
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_1_create.log"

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

  TS=$(date +%Y%m%d%H%M%S)
  VOLUME_TYPE_NAME="304bqa-volume_type-$TS"
  KEYPAIR_NAME="304bqa-my-keypair-$TS"
  FLAVOR_NAME="304bqa-flavor-$TS"
  NETWORK_NAME="304bqa-net-$TS"
  SUBNET_NAME="304bqa-subnet-$TS"
  INSTANCE_NAME="304bqa-instance-$TS"
  ROUTER_NAME="304bqa-router-$TS"
  SG_NAME="304bqa-security-group-$TS"
  VOL_NAME="304bqa-volume-$TS"
  BACKUP_NAME="304bqa-backup-$TS"
  IDS_FILE="ids.env"
  
  # 대기 시간 설정 (초 단위)
  INSTANCE_WAIT_TIMEOUT=60  # 12회 × 5초 = 60초
  INSTANCE_WAIT_INTERVAL=5
  VOLUME_WAIT_TIMEOUT=90    # 18회 × 5초 = 90초
  VOLUME_WAIT_INTERVAL=5

  # 1. 볼륨 타입 생성
  create_volume_type() {
    local resp rc
    resp=$(safe_curl "Volume Type 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type" -d '{
      "volumeType": {"name":"'"$VOLUME_TYPE_NAME"'","description":"test","osVolumeTypeAccessIsPublic":true,"extraSpecs":{}}
    }') || return 1

    VOLUME_TYPE_ID=$(safe_jq '.data.volumeType.id' "$resp") || return 1
    rc=$(safe_jq '.returnCode // .returnMessage' "$resp")

    echo "→ 결과코드: $rc"
    echo "→ Volume Type ID: $VOLUME_TYPE_ID"
    VOLUME_TYPE_ID="$VOLUME_TYPE_ID"
  }

  # 2. 키페어 생성 및 개인키 저장
  create_keypair() {
    local resp
    resp=$(safe_curl "Keypair 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/keypairs" -d '{
      "keypair": {"type":"ssh","name":"'"$KEYPAIR_NAME"'"}
    }') || return 1

    if [[ "$resp" == -----BEGIN\ *PRIVATE\ KEY-----* ]]; then
      echo "$resp" > "${KEYPAIR_NAME}.pem"
      chmod 600 "${KEYPAIR_NAME}.pem"
      echo "→ 개인키 저장됨: ${KEYPAIR_NAME}.pem"
      return 0
    else
      echo "❌ PEM 키 저장 실패"
      return 1
    fi
  }

  # 3. 플레이버 생성
  create_flavor() {
    local resp
    resp=$(safe_curl "Flavor 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/flavors" -d '{
      "flavor":{"name":"'"$FLAVOR_NAME"'","description":"","vcpus":2,"ram":4096,"disk":0,"ephemeral":0,"checked":false}
    }') || return 1

    FLAVOR_ID=$(safe_jq '.data.flavor.id' "$resp") || return 1
    echo "→ Flavor ID: $FLAVOR_ID"
    FLAVOR_ID="$FLAVOR_ID"
    [[ -n "$FLAVOR_ID" && "$FLAVOR_ID" != "null" ]]
  }

  # 4. 네트워크 생성
  create_network() {
    local resp
    resp=$(safe_curl "Network 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/networks" -d '{
      "network": {
        "name": "'"$NETWORK_NAME"'",
        "description": "",
        "project_id": "'"$PROJECT_ID"'",
        "availability_zone_hints": [],
        "shared": false,
        "router:external": false,
        "port_security_enabled": true
      }
    }') || return 1

    NETWORK_ID=$(safe_jq '.data.id' "$resp") || return 1
    echo "→ Network ID: $NETWORK_ID"
    NETWORK_ID="$NETWORK_ID"
    [[ -n "$NETWORK_ID" && "$NETWORK_ID" != "null" ]]
  }

  # 5. 서브넷 생성
  create_subnet() {
    local resp
    resp=$(safe_curl "Subnet 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/subnets" -d '{
      "subnet": {
        "name": "'"$SUBNET_NAME"'",
        "networkId": "'"$NETWORK_ID"'",
        "ipVersion": 4,
        "cidr": "172.16.0.0/24"
      }
    }') || return 1

    SUBNET_ID=$(safe_jq '.data.id' "$resp") || return 1
    echo "→ Subnet ID: $SUBNET_ID"
    SUBNET_ID="$SUBNET_ID"
    [[ -n "$SUBNET_ID" && "$SUBNET_ID" != "null" ]]
  }

  # 6. 보안그룹 생성
  create_security_group() {
    local resp
    resp=$(safe_curl "Security Group 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/security-groups?ownerProjectId=$PROJECT_ID" -d '{
      "securityGroup": {
        "name": "'"$SG_NAME"'",
        "description": "",
        "projectId": "'"$PROJECT_ID"'"
      }
    }') || return 1

    SG_ID=$(safe_jq '.data.securityGroup.id' "$resp") || return 1
    echo "→ Security Group ID: $SG_ID"
    SG_ID="$SG_ID"
    [[ -n "$SG_ID" && "$SG_ID" != "null" ]]
  }

  # 7. 인스턴스 생성
  create_instance() {
    local resp
    resp=$(safe_curl "Instance 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$INSTANCE_NAME"'",
        "description": "",
        "imageRef": "'"$IMAGE_ID"'",
        "flavorRef": "'"$FLAVOR_ID"'",
        "networks": [{"uuid": "'"$NETWORK_ID"'"}],
        "security_groups": [{"name": "'"$SG_NAME"'"}],
        "key_name": "'"$KEYPAIR_NAME"'",
        "blockDeviceMappingV2": [{
          "volumeSize": 12,
          "volumeType": "'"$VOLUME_TYPE_ID"'",
          "deleteOnTermination": true,
          "destinationType": "volume",
          "sourceType": "image",
          "uuid": "'"$IMAGE_ID"'",
          "bootIndex": 0
        }],
        "userData": "",
        "osDcfDiskConfig": "AUTO",
        "configDrive": true,
        "tags": []
      }
    }') || return 1

    SERVER_ID=$(safe_jq '.data.server.id' "$resp") || return 1
    echo "→ Instance ID: $SERVER_ID"
    SERVER_ID="$SERVER_ID"
    [[ -n "$SERVER_ID" && "$SERVER_ID" != "null" ]]
  }

  # 8. 인스턴스 ACTIVE 상태 대기
  wait_instance_active() {
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / INSTANCE_WAIT_INTERVAL))
    echo -n "⏳ 인스턴스 ACTIVE 상태 대기 (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    for i in $(seq 1 $max_attempts); do
      sleep $INSTANCE_WAIT_INTERVAL
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$SERVER_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | jq -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "ACTIVE" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "ACTIVE" ]]; then
      echo "→ 인스턴스 준비 완료"
      return 0
    else
      echo "❌ 인스턴스 상태 비정상: $status (${INSTANCE_WAIT_TIMEOUT}초 타임아웃)"
      return 1
    fi
  }

  # 9. 라우터 생성
  create_router() {
    local resp
    resp=$(safe_curl "Router 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/routers" -d '{
      "router": {
        "name": "'"$ROUTER_NAME"'",
        "description": "",
        "projectId": "'"$PROJECT_ID"'",
        "routerExternal": false,
        "availabilityZoneHints": ["nova"]
      }
    }') || return 1

    ROUTER_ID=$(safe_jq '.data.router.id' "$resp") || return 1
    echo "→ Router ID: $ROUTER_ID"
    ROUTER_ID="$ROUTER_ID"
    [[ -n "$ROUTER_ID" && "$ROUTER_ID" != "null" ]]
  }

  # 10. 볼륨 생성
  create_volume() {
    local resp
    resp=$(safe_curl "Volume 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$VOL_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "size": 10,
        "imageId": "'"$IMAGE_ID"'"
      }
    }') || return 1

    VOL_ID=$(safe_jq '.data.volume.id' "$resp") || return 1
    echo "→ Volume ID: $VOL_ID"
    VOL_ID="$VOL_ID"
    [[ -n "$VOL_ID" && "$VOL_ID" != "null" ]]
  }

  # 11. 볼륨 준비 상태 대기
  wait_volume_ready() {
    local max_attempts=$((VOLUME_WAIT_TIMEOUT / VOLUME_WAIT_INTERVAL))
    echo -n "⏳ Volume 준비 상태 대기 (최대 ${VOLUME_WAIT_TIMEOUT}초)"
    for i in $(seq 1 $max_attempts); do
      sleep $VOLUME_WAIT_INTERVAL
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$VOL_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | jq -r '.data.volume.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "available" || "$status" == "in-use" ]] && break
    done
    echo " [$status]"
    
    if [[ "$status" == "available" || "$status" == "in-use" ]]; then
      echo "→ 볼륨 준비 완료"
      return 0
    else
      echo "❌ 볼륨 상태 비정상: $status (${VOLUME_WAIT_TIMEOUT}초 타임아웃)"
      return 1
    fi
  }

  # 12. 백업 생성
  create_backup() {
    local resp
    resp=$(safe_curl "Backup 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/backups" -d '{
      "backup": {
        "volumeId": "'"$VOL_ID"'",
        "name": "'"$BACKUP_NAME"'",
        "description": ""
      }
    }') || return 1

    BACKUP_ID=$(safe_jq '.data.backup.id' "$resp") || return 1
    echo "→ Backup ID: $BACKUP_ID"
    BACKUP_ID="$BACKUP_ID"
    [[ -n "$BACKUP_ID" && "$BACKUP_ID" != "null" ]]
  }

  # 각 리소스 생성 함수 순차 실행
  try_step "🔨 [1] Volume Type 생성" create_volume_type
  try_step "🔐 [2] Keypair 생성" create_keypair
  try_step "⚙️ [3] Flavor 생성" create_flavor
  try_step "🌐 [4] Network 생성" create_network
  try_step "📡 [5] Subnet 생성" create_subnet
  try_step "🔒 [6] Security Group 생성" create_security_group
  try_step "🖥️ [7] Instance 생성" create_instance

  # 인스턴스 생성이 성공한 경우에만 ACTIVE 상태 대기, 실패 시 스킵하되 실패로 처리
  if [[ -n "$SERVER_ID" && "$SERVER_ID" != "null" ]]; then
    try_step "⏳ [8] 인스턴스 ACTIVE 대기" wait_instance_active
  else
    echo "➡️ ⏳ [8] 인스턴스 ACTIVE 대기"
    echo "⚠️ 인스턴스 생성 실패로 인스턴스 ACTIVE 대기 스킵"
    echo ""
    ((total++))
    ((fail++))
    failed_steps+=("⏳ [8] 인스턴스 ACTIVE 대기")
  fi

  try_step "🌐 [9] Router 생성" create_router
  try_step "💾 [10] Volume 생성" create_volume

  # 볼륨 생성이 성공한 경우에만 준비 상태 대기, 실패 시 스킵하되 실패로 처리
  if [[ -n "$VOL_ID" && "$VOL_ID" != "null" ]]; then
    try_step "⏳ [11] Volume 준비 대기" wait_volume_ready

    # 볼륨이 준비된 경우에만 백업 생성
    if [[ $? -eq 0 ]]; then
      try_step "📦 [12] Backup 생성" create_backup
    else
      echo "➡️ 📦 [12] Backup 생성"
      echo "⚠️ 볼륨 준비 실패로 백업 생성 스킵"
      echo ""
      ((total++))
      ((fail++))
      failed_steps+=("📦 [12] Backup 생성")
    fi
  else
    echo "➡️ ⏳ [11] Volume 준비 대기"
    echo "⚠️ 볼륨 생성 실패로 볼륨 준비 대기 스킵"
    echo ""
    ((total++))
    ((fail++))
    failed_steps+=("⏳ [11] Volume 준비 대기")

    echo "➡️ 📦 [12] Backup 생성"
    echo "⚠️ 볼륨 생성 실패로 백업 생성 스킵"
    echo ""
    ((total++))
    ((fail++))
    failed_steps+=("📦 [12] Backup 생성")
  fi

  # echo "# Created at $(date '+%Y-%m-%d %H:%M:%S')" >> "$IDS_FILE"
  # cat >> "$IDS_FILE" <<EOF
  echo "" >> "$IDS_FILE"
  echo "----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Created at $(date '+%Y-%m-%d %H:%M:%S') " >> "$IDS_FILE"
  cat >> "$IDS_FILE" <<EOF
export VOLUME_TYPE_ID=$VOLUME_TYPE_ID
export KEYPAIR_NAME=$KEYPAIR_NAME
export FLAVOR_ID=$FLAVOR_ID
export NETWORK_ID=$NETWORK_ID
export SUBNET_ID=$SUBNET_ID
export SERVER_ID=$SERVER_ID
export ROUTER_ID=$ROUTER_ID
export SG_ID=$SG_ID
export VOL_ID=$VOL_ID
export BACKUP_ID=$BACKUP_ID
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

  echo "=🛠️ Contrabass Resource Creation Test Summary ========================"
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

# 메인 실행부 추가 (주석 처리 - cb_main.sh에서 호출)
# script_start_time=$(date +%s)
# create_resources "$script_start_time"