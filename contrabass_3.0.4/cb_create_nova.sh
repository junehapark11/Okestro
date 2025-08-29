#!/bin/bash
# Contrabass 3.0.4 Nova 리소스 생성 스크립트
# - Instance 생성 및 관리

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

  TS=$(date +%Y%m%d%H%M%S)
  INSTANCE_NAME="304bqa-instance-$TS"
  
  # 대기 시간 설정 (초 단위)
  INSTANCE_WAIT_TIMEOUT=60  # 12회 × 5초 = 60초
  INSTANCE_WAIT_INTERVAL=5

  # 사전조건 확인
  if [[ -z "$FLAVOR_ID" || -z "$NETWORK_ID" || -z "$SG_ID" || -z "$KEYPAIR_NAME" || -z "$VOLUME_TYPE_ID" ]]; then
    echo "❌ 사전조건이 충족되지 않았습니다."
    echo "   다음 리소스들이 필요합니다:"
    echo "   - FLAVOR_ID: $FLAVOR_ID"
    echo "   - NETWORK_ID: $NETWORK_ID"
    echo "   - SG_ID: $SG_ID"
    echo "   - KEYPAIR_NAME: $KEYPAIR_NAME"
    echo "   - VOLUME_TYPE_ID: $VOLUME_TYPE_ID"
    echo ""
    echo "   먼저 '사전조건'을 실행해주세요."
    read -rp "Press Enter to continue..."
    return 1
  fi

  # 1. 인스턴스 생성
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

  # 2. 인스턴스 ACTIVE 상태 대기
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

  # Nova 리소스 생성 함수 순차 실행
  try_step "🖥️ [1] Instance 생성" create_instance

  # 인스턴스 생성이 성공한 경우에만 ACTIVE 상태 대기
  if [[ -n "$SERVER_ID" && "$SERVER_ID" != "null" ]]; then
    try_step "⏳ [2] 인스턴스 ACTIVE 대기" wait_instance_active
  else
    echo "➡️ ⏳ [2] 인스턴스 ACTIVE 대기"
    echo "⚠️ 인스턴스 생성 실패로 인스턴스 ACTIVE 대기 스킵"
    echo ""
    ((total++))
    ((fail++))
    failed_steps+=("⏳ [2] 인스턴스 ACTIVE 대기")
  fi

  # 결과를 ids.env 파일에 저장
  echo "" >> "$IDS_FILE"
  echo "----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Nova resources created at $(date '+%Y-%m-%d %H:%M:%S') " >> "$IDS_FILE"
  cat >> "$IDS_FILE" <<EOF
export SERVER_ID=$SERVER_ID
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
