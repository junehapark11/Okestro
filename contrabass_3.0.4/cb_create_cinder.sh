#!/bin/bash
# Contrabass 3.0.4 Cinder 리소스 생성 스크립트
# - Volume, Backup 생성 및 관리

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

create_cinder_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_create_cinder.log"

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


  # 사전조건 확인
  if [[ -z "$FLAVOR_ID" || -z "$DHCP_NETWORK_ID" || -z "$SG_NAME" || -z "$VOLUME_TYPE_ID" ]]; then
    echo "❌ 사전조건이 충족되지 않았습니다."
    echo "   다음 리소스들이 필요합니다:"
    echo "   - FLAVOR_ID: $FLAVOR_ID"
    echo "   - DHCP_NETWORK_ID: $DHCP_NETWORK_ID"
    echo "   - SG_NAME: $SG_NAME"
    echo "   - VOLUME_TYPE_ID: $VOLUME_TYPE_ID"
    echo "   - IMAGE_ID2: $IMAGE_ID2"
    echo ""
    echo "   먼저 '사전조건'을 실행해주세요."
    read -rp "Press Enter to continue..."
    return 1
  fi


  # [1] Cinder용 DHCP 인스턴스 생성
  create_cinder_dhcp_instance() {
    local TS=$(date +%y%m%d%H%M)
    local CINDER_INSTANCE_NAME="304bqa-cinder-dhcp-$TS"
    
    local resp
    resp=$(safe_curl "Cinder용 DHCP 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$CINDER_INSTANCE_NAME"'",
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
            "volumeSize": 20,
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

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local server_id=$(safe_jq '.data.server.id' "$resp")
    local server_name=$(safe_jq '.data.server.name' "$resp")
    local server_status=$(safe_jq '.data.server.status' "$resp")
    
    echo "→ Cinder용 DHCP 인스턴스 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Server ID: $server_id"
    echo "  - Server Name: $server_name"
    echo "  - Server Status: $server_status"
    echo "  - Image ID: $IMAGE_ID2"
    echo "  - Flavor ID: $FLAVOR_ID"
    echo "  - Network ID: $DHCP_NETWORK_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ Cinder용 DHCP 인스턴스 생성 성공"
      # Cinder 인스턴스 ID를 전역 변수에 저장
      CINDER_SERVER_ID="$server_id"
      CINDER_INSTANCE_NAME="$server_name"
      return 0
    else
      echo "❌ Cinder용 DHCP 인스턴스 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [1.5] Cinder 인스턴스 ACTIVE 상태 대기
  wait_cinder_instance_active() {
    local max_attempts=18  # 90초 대기 (5초 × 18회)
    echo -n "⏳ Cinder 인스턴스 ACTIVE 상태 대기 (최대 90초)"
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$CINDER_SERVER_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | jq -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "ACTIVE" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "ACTIVE" ]]; then
      echo "→ Cinder 인스턴스 준비 완료 (ACTIVE)"
      return 0
    else
      echo "❌ Cinder 인스턴스 상태 비정상: $status (90초 타임아웃)"
      return 1
    fi
  }

  # [2] Cinder 인스턴스 상세조회 (볼륨 ID 조회)
  get_cinder_instance_details() {
    local resp
    resp=$(safe_curl "Cinder 인스턴스 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$CINDER_SERVER_ID") || return 1

    local instance_name=$(safe_jq '.data.server.name' "$resp")
    local status=$(safe_jq '.data.server.status' "$resp")
    local flavor_id=$(safe_jq '.data.server.flavor.id' "$resp")
    
    # 볼륨 ID 추출 (볼륨 스냅샷 생성용)
    CINDER_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$resp")
    
    echo "→ Cinder 인스턴스 상세정보:"
    echo "  - Name: $instance_name"
    echo "  - Status: $status"
    echo "  - Flavor ID: $flavor_id"
    echo "  - Volume ID: $CINDER_VOLUME_ID"
    
    [[ -n "$instance_name" && "$instance_name" != "null" ]]
  }

  # [2] Cinder용 DHCP 인스턴스의 볼륨 스냅샷 생성
  create_cinder_volume_snapshot() {
    local TS=$(date +%y%m%d%H%M)
    local VOLUME_SNAPSHOT_NAME="304bqa-cinder-dhcp-$TS-vol-snap"
    
    # Cinder 인스턴스의 볼륨 ID 확인
    if [[ -z "$CINDER_VOLUME_ID" ]]; then
      echo "❌ Cinder 인스턴스의 볼륨 ID가 없습니다. Cinder 인스턴스 상세 조회를 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "Cinder용 DHCP 인스턴스의 볼륨 스냅샷 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/snapshots" -d '{
      "snapshot": {
        "name": "'"$VOLUME_SNAPSHOT_NAME"'",
        "description": "",
        "volumeId": "'"$CINDER_VOLUME_ID"'",
        "force": true
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local volume_snapshot_id=$(safe_jq '.data.snapshot.id' "$resp")
    local volume_snapshot_name=$(safe_jq '.data.snapshot.name' "$resp")
    local volume_snapshot_status=$(safe_jq '.data.snapshot.status' "$resp")
    local volume_id=$(safe_jq '.data.snapshot.volumeId' "$resp")
    
    echo "→ Cinder용 DHCP 인스턴스의 볼륨 스냅샷 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume Snapshot ID: $volume_snapshot_id"
    echo "  - Volume Snapshot Name: $volume_snapshot_name"
    echo "  - Volume Snapshot Status: $volume_snapshot_status"
    echo "  - Source Volume ID: $volume_id"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ Cinder용 DHCP 인스턴스의 볼륨 스냅샷 생성 성공"
      # 볼륨 스냅샷 ID를 전역 변수에 저장
      CINDER_VOLUME_SNAPSHOT_ID="$volume_snapshot_id"
      return 0
    else
      echo "❌ Cinder용 DHCP 인스턴스의 볼륨 스냅샷 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [3] Cinder 볼륨 스냅샷으로부터 인스턴스 생성
  create_instance_from_cinder_volume_snapshot() {
    local TS=$(date +%y%m%d%H%M)
    local CINDER_VOL_SNAP_INSTANCE_NAME="304bqa-cinder-vol-snap-$TS"
    
    # Cinder 볼륨 스냅샷 ID 확인
    if [[ -z "$CINDER_VOLUME_SNAPSHOT_ID" ]]; then
      echo "❌ Cinder 볼륨 스냅샷 ID가 없습니다. Cinder 볼륨 스냅샷 생성을 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "Cinder 볼륨 스냅샷으로부터 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$CINDER_VOL_SNAP_INSTANCE_NAME"'",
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
            "uuid": "'"$CINDER_VOLUME_SNAPSHOT_ID"'",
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
    
    echo "→ Cinder 볼륨 스냅샷으로부터 인스턴스 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Server ID: $server_id"
    echo "  - Server Name: $server_name"
    echo "  - Server Status: $server_status"
    echo "  - Source Volume Snapshot ID: $CINDER_VOLUME_SNAPSHOT_ID"
    echo "  - Flavor ID: $FLAVOR_ID"
    echo "  - Network ID: $DHCP_NETWORK_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ Cinder 볼륨 스냅샷으로부터 인스턴스 생성 성공"
      # Cinder 볼륨 스냅샷 인스턴스 ID를 전역 변수에 저장
      CINDER_VOL_SNAP_SERVER_ID="$server_id"
      CINDER_VOL_SNAP_INSTANCE_NAME="$server_name"
      return 0
    else
      echo "❌ Cinder 볼륨 스냅샷으로부터 인스턴스 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [2.5] Cinder 볼륨 스냅샷 인스턴스 ACTIVE 상태 대기
  wait_cinder_vol_snap_instance_active() {
    local max_attempts=18  # 90초 대기 (5초 × 18회)
    echo -n "⏳ Cinder 볼륨 스냅샷 인스턴스 ACTIVE 상태 대기 (최대 90초)"
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$CINDER_VOL_SNAP_SERVER_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | jq -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "ACTIVE" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "ACTIVE" ]]; then
      echo "→ Cinder 볼륨 스냅샷 인스턴스 준비 완료 (ACTIVE)"
      return 0
    else
      echo "❌ Cinder 볼륨 스냅샷 인스턴스 상태 비정상: $status (90초 타임아웃)"
      return 1
    fi
  }

  # Cinder 리소스 생성 함수 순차 실행
  try_step "🖥️ [1] Cinder용 DHCP 인스턴스 생성" create_cinder_dhcp_instance
  try_step "⏳ [2] Cinder 인스턴스 ACTIVE 대기" wait_cinder_instance_active
  try_step "📋 [3] Cinder 인스턴스 상세조회" get_cinder_instance_details
  try_step "💾 [4] Cinder용 DHCP 인스턴스의 볼륨 스냅샷 생성" create_cinder_volume_snapshot
  try_step "🖥️ [5] 볼륨 스냅샷으로부터 인스턴스 생성" create_instance_from_cinder_volume_snapshot
  try_step "⏳ [6] Cinder 볼륨 스냅샷 인스턴스 ACTIVE 대기" wait_cinder_vol_snap_instance_active

  # 결과를 ids.env 파일에 저장
  echo "" >> "$IDS_FILE"
  echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Cinder resources created at $(date '+%Y-%m-%d %H:%M:%S') " >> "$IDS_FILE"
  cat >> "$IDS_FILE" <<EOF
export CINDER_SERVER_ID=$CINDER_SERVER_ID
export CINDER_INSTANCE_NAME=$CINDER_INSTANCE_NAME
export CINDER_VOLUME_ID=$CINDER_VOLUME_ID
export CINDER_VOLUME_SNAPSHOT_ID=$CINDER_VOLUME_SNAPSHOT_ID
export CINDER_VOL_SNAP_SERVER_ID=$CINDER_VOL_SNAP_SERVER_ID
export CINDER_VOL_SNAP_INSTANCE_NAME=$CINDER_VOL_SNAP_INSTANCE_NAME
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

  echo "=💾 Contrabass Cinder Resource Creation Test Summary =================="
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

