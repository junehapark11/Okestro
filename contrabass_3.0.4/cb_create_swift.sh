#!/bin/bash
# Contrabass 3.0.4 Swift 리소스 생성 스크립트
# - 볼륨 백업 스케줄링을 통한 인스턴스 생성 및 관리

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

# cb_common.sh 로드 (공통 함수 및 설정)
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi

create_swift_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_create_swift_${TIMESTAMP}.log"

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
  SWIFT_INSTANCE_NAME="304-swift-backup-$TS"      # 30자 이하
  
  # 대기 시간 설정 (초 단위)
  INSTANCE_WAIT_TIMEOUT=300  # 60회 × 5초 = 300초 (5분)
  INSTANCE_WAIT_INTERVAL=5

  # 사전조건 확인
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

  # [1] Swift 백업용 인스턴스 생성
  create_swift_instance() {
    # try_step에서 이미 토큰 관리 및 CURL_OPTS 설정을 수행하므로
    # 내부 토큰 관리 로직 제거 (COOKIE_HEADER 모드 지원을 위해)
    
    local resp
    resp=$(safe_curl "Swift 백업용 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$SWIFT_INSTANCE_NAME"'",
        "description": "Swift 볼륨 백업 스케줄링 테스트용 인스턴스",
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
            "volumeSize": 20,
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
      }
    }')
    
    if [[ $? -eq 0 ]]; then
      echo "API 응답: $resp"
      local instance_id=$(echo "$resp" | $JQ_CMD -r '.data.server.id // .server.id // .data.id // .id')
      if [[ "$instance_id" != "null" && -n "$instance_id" ]]; then
        echo "✅ Swift 백업용 인스턴스 생성 성공: $instance_id"
        echo "export SWIFT_INSTANCE_ID=\"$instance_id\"" >> "$IDS_FILE"
        echo "export SWIFT_INSTANCE_NAME=\"$SWIFT_INSTANCE_NAME\"" >> "$IDS_FILE"
        return 0
      else
        echo "❌ Swift 백업용 인스턴스 ID 추출 실패"
        echo "응답 구조: $(echo "$resp" | $JQ_CMD '.')"
        return 1
      fi
    else
      echo "❌ Swift 백업용 인스턴스 생성 실패"
      return 1
    fi
  }

  # [2] Swift 백업용 인스턴스 ACTIVE 상태 대기
  wait_swift_instance_active() {
    # ids.env에서 SWIFT_INSTANCE_ID 로드
    if [[ -f "$IDS_FILE" ]]; then
      source "$IDS_FILE"
    fi
    
    if [[ -z "$SWIFT_INSTANCE_ID" ]]; then
      echo "❌ SWIFT_INSTANCE_ID가 설정되지 않았습니다."
      return 1
    fi
    
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / INSTANCE_WAIT_INTERVAL))
    echo -n "⏳ Swift 백업용 인스턴스 ACTIVE 상태 대기 (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    for i in $(seq 1 $max_attempts); do
      sleep $INSTANCE_WAIT_INTERVAL
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$SWIFT_INSTANCE_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "ACTIVE" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "ACTIVE" ]]; then
      echo "✅ Swift 백업용 인스턴스 준비 완료 (ACTIVE)"
      return 0
    else
      echo "❌ Swift 백업용 인스턴스 ACTIVE 상태 대기 실패 (상태: $status)"
      return 1
    fi
  }

  # [3] 인스턴스 볼륨 ID 조회
  get_instance_volume_id() {
    # ids.env에서 SWIFT_INSTANCE_ID 로드
    if [[ -f "$IDS_FILE" ]]; then
      source "$IDS_FILE"
    fi
    
    if [[ -z "$SWIFT_INSTANCE_ID" ]]; then
      echo "❌ SWIFT_INSTANCE_ID가 설정되지 않았습니다."
      return 1
    fi
    
    
    local resp
    resp=$(safe_curl "인스턴스 볼륨 ID 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$SWIFT_INSTANCE_ID")
    
    if [[ $? -eq 0 ]]; then
      # 인스턴스의 볼륨 정보에서 첫 번째 볼륨 ID 추출
      local volume_id=$(echo "$resp" | $JQ_CMD -r '.data.server.osExtendedVolumesVolumesAttached[0].id // empty' 2>/dev/null || echo "")
      if [[ -n "$volume_id" && "$volume_id" != "null" ]]; then
        echo "✅ 인스턴스 볼륨 ID 조회 성공: $volume_id"
        echo "export SWIFT_VOLUME_ID=\"$volume_id\"" >> "$IDS_FILE"
        return 0
      else
        echo "❌ 인스턴스 볼륨 ID 추출 실패"
        echo "응답 구조: $(echo "$resp" | $JQ_CMD '.')"
        return 1
      fi
    else
      echo "❌ 인스턴스 볼륨 ID 조회 실패"
      return 1
    fi
  }

          # [4] 볼륨 증분백업 스케줄링 생성
          create_volume_backup_schedule() {
    # ids.env에서 SWIFT_VOLUME_ID 로드
    if [[ -f "$IDS_FILE" ]]; then
      source "$IDS_FILE"
    fi
    
    if [[ -z "$SWIFT_VOLUME_ID" ]]; then
      echo "❌ SWIFT_VOLUME_ID가 설정되지 않았습니다."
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
    
    echo "⏰ 백업 스케줄링 시간: ${backup_hour}시 ${backup_minute}분 (현재 시간 + 2분)"
    local backup_name="auto-backup-$SWIFT_VOLUME_ID"
    
    
    local resp
            resp=$(safe_curl "볼륨 백업 스케줄링 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/backups-schedule" -d '{
              "backup": {
                "name": "'"$backup_name"'",
                "description": "Swift 볼륨 증분백업 스케줄링 (현재 시간 + 2분)",
                "volumeId": "'"$SWIFT_VOLUME_ID"'",
                "incremental": true,
                "backupCount": 5,
                "hour": '"$backup_hour"',
                "minute": '"$backup_minute"',
                "days": [
                  "MON",
                  "TUE", 
                  "WED",
                  "THU",
                  "FRI",
                  "SAT",
                  "SUN"
                ],
                "enabled": true,
                "projectId": "'"$PROJECT_ID"'",
                "providerId": "'"$PROVIDER_ID"'"
              }
            }')
    
    if [[ $? -eq 0 ]]; then
      echo "API 응답: $resp"
      local backup_schedule_id=$(echo "$resp" | $JQ_CMD -r '.data.backup.id // .backup.id // .data.id // .id' 2>/dev/null || echo "")
      if [[ -n "$backup_schedule_id" && "$backup_schedule_id" != "null" ]]; then
        echo "✅ 볼륨 백업 스케줄링 생성 성공: $backup_schedule_id"
        echo "export SWIFT_BACKUP_SCHEDULE_ID=\"$backup_schedule_id\"" >> "$IDS_FILE"
        echo "export SWIFT_BACKUP_SCHEDULE_NAME=\"$backup_name\"" >> "$IDS_FILE"
        return 0
      else
        echo "❌ 백업 스케줄링 ID 추출 실패"
        echo "응답 구조: $(echo "$resp" | $JQ_CMD '.')"
        return 1
      fi
    else
      echo "❌ 볼륨 백업 스케줄링 생성 실패"
      return 1
            fi
          }


          # [6] 볼륨 백업 생성
  create_volume_backup() {
    # ids.env에서 SWIFT_VOLUME_ID 로드
    if [[ -f "$IDS_FILE" ]]; then
      source "$IDS_FILE"
    fi
    
    if [[ -z "$SWIFT_VOLUME_ID" ]]; then
      echo "❌ SWIFT_VOLUME_ID가 설정되지 않았습니다."
      return 1
    fi
    
    local backup_name="manual-backup-$(date +%H%M%S)"
    
    local resp
    resp=$(safe_curl "볼륨 백업 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/backups" -d '{
      "backup": {
        "volumeId": "'"$SWIFT_VOLUME_ID"'",
        "name": "'"$backup_name"'",
        "description": "Swift 볼륨 수동 백업"
      }
    }')
    
    if [[ $? -eq 0 ]]; then
      echo "API 응답: $resp"
      local backup_id=$(echo "$resp" | $JQ_CMD -r '.data.backup.id // .backup.id // .data.id // .id' 2>/dev/null || echo "")
      if [[ -n "$backup_id" && "$backup_id" != "null" ]]; then
        echo "✅ 볼륨 백업 생성 성공: $backup_id"
        echo "export SWIFT_BACKUP_ID=\"$backup_id\"" >> "$IDS_FILE"
        echo "export SWIFT_BACKUP_NAME=\"$backup_name\"" >> "$IDS_FILE"
        return 0
      else
        echo "❌ 백업 ID 추출 실패"
        echo "응답 구조: $(echo "$resp" | $JQ_CMD '.')"
        return 1
      fi
    else
      echo "❌ 볼륨 백업 생성 실패"
      return 1
    fi
  }

  # [5.5] 볼륨 백업 AVAILABLE 상태 대기
  wait_backup_available() {
    # ids.env에서 SWIFT_BACKUP_ID 로드
    if [[ -f "$IDS_FILE" ]]; then
      source "$IDS_FILE"
    fi
    
    if [[ -z "$SWIFT_BACKUP_ID" ]]; then
      echo "❌ SWIFT_BACKUP_ID가 설정되지 않았습니다."
      return 1
    fi
    
    # 스마트 토큰 관리 (함수 시작 시)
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
    
    # 백업 대기 시간 설정
    local BACKUP_WAIT_TIMEOUT=600  # 10분 (볼륨 크기에 따라 조정)
    local BACKUP_WAIT_INTERVAL=5   # 5초마다 확인
    
    local max_attempts=$((BACKUP_WAIT_TIMEOUT / BACKUP_WAIT_INTERVAL))
    echo -n "⏳ 볼륨 백업 AVAILABLE 상태 대기 (최대 ${BACKUP_WAIT_TIMEOUT}초)"
    
    for i in $(seq 1 $max_attempts); do
      sleep $BACKUP_WAIT_INTERVAL
      local resp status
      
      # 백업 목록 조회 API 호출
      resp=$(safe_curl "백업 상태 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/backups")
      
      # 특정 백업 ID의 상태 추출
      status=$(echo "$resp" | $JQ_CMD -r ".data[] | select(.id == \"$SWIFT_BACKUP_ID\") | .status" 2>/dev/null || echo "")
      
      echo -n "."
      
      # 상태가 available이면 성공
      [[ "$status" == "available" ]] && break
      
      # 에러 상태 체크
      if [[ "$status" == "error" ]]; then
        echo " [$status]"
        echo "❌ 볼륨 백업이 에러 상태입니다: $status"
        return 1
      fi
    done
    
    echo " [$status]"
    
    if [[ "$status" == "available" ]]; then
      echo "✅ 볼륨 백업 준비 완료 (AVAILABLE)"
      return 0
    else
      echo "❌ 볼륨 백업 AVAILABLE 상태 대기 실패 (상태: $status)"
      return 1
    fi
  }

  # [6] 볼륨 백업 복원
  restore_volume_backup() {
    # ids.env에서 SWIFT_BACKUP_ID 로드
    if [[ -f "$IDS_FILE" ]]; then
      source "$IDS_FILE"
    fi
    
    if [[ -z "$SWIFT_BACKUP_ID" ]]; then
      echo "❌ SWIFT_BACKUP_ID가 설정되지 않았습니다."
      return 1
    fi
    
    local restore_name="restored-volume-$(date +%Y%m%d%H%M%S)"
    
    local resp
    resp=$(safe_curl "볼륨 백업 복원" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/backups/restore" -d '{
      "restore": {
        "name": "'"$restore_name"'",
        "volumeId": null
      },
      "backupId": "'"$SWIFT_BACKUP_ID"'"
    }')
    
    if [[ $? -eq 0 ]]; then
      echo "API 응답: $resp"
      local restored_volume_id=$(echo "$resp" | $JQ_CMD -r '.data.restore.volumeId // .restore.volumeId // .data.volumeId // .volumeId' 2>/dev/null || echo "")
      if [[ -n "$restored_volume_id" && "$restored_volume_id" != "null" ]]; then
        echo "✅ 볼륨 백업 복원 성공: $restored_volume_id"
        echo "export SWIFT_RESTORED_VOLUME_ID=\"$restored_volume_id\"" >> "$IDS_FILE"
        echo "export SWIFT_RESTORED_VOLUME_NAME=\"$restore_name\"" >> "$IDS_FILE"
        return 0
      else
        echo "❌ 복원된 볼륨 ID 추출 실패"
        echo "응답 구조: $(echo "$resp" | $JQ_CMD '.')"
        return 1
      fi
    else
      echo "❌ 볼륨 백업 복원 실패"
      return 1
    fi
  }

  # [6.5] 복원된 볼륨 AVAILABLE 상태 대기
  wait_restored_volume_available() {
    # ids.env에서 SWIFT_RESTORED_VOLUME_ID 로드
    if [[ -f "$IDS_FILE" ]]; then
      source "$IDS_FILE"
    fi
    
    if [[ -z "$SWIFT_RESTORED_VOLUME_ID" ]]; then
      echo "❌ SWIFT_RESTORED_VOLUME_ID가 설정되지 않았습니다."
      return 1
    fi
    
    # 스마트 토큰 관리 (함수 시작 시)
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
    
    # 볼륨 대기 시간 설정
    local VOLUME_WAIT_TIMEOUT=600  # 10분 (볼륨 크기에 따라 조정)
    local VOLUME_WAIT_INTERVAL=5   # 5초마다 확인
    
    local max_attempts=$((VOLUME_WAIT_TIMEOUT / VOLUME_WAIT_INTERVAL))
    echo -n "⏳ 복원된 볼륨 AVAILABLE 상태 대기 (최대 ${VOLUME_WAIT_TIMEOUT}초)"
    
    for i in $(seq 1 $max_attempts); do
      sleep $VOLUME_WAIT_INTERVAL
      local resp status
      
      # 볼륨 개별 조회 API 호출
      resp=$(safe_curl "볼륨 상태 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$SWIFT_RESTORED_VOLUME_ID")
      
      # 볼륨 상태 추출
      status=$(echo "$resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      
      # 상태가 available이면 성공
      [[ "$status" == "available" ]] && break
      
      # 에러 상태 체크
      if [[ "$status" == "error" || "$status" == "error_deleting" ]]; then
        echo " [$status]"
        echo "❌ 복원된 볼륨이 에러 상태입니다: $status"
        return 1
      fi
    done
    
    echo " [$status]"
    
    if [[ "$status" == "available" ]]; then
      echo "✅ 복원된 볼륨 준비 완료 (AVAILABLE)"
      return 0
    else
      echo "❌ 복원된 볼륨 AVAILABLE 상태 대기 실패 (상태: $status)"
      return 1
    fi
  }

  # [7] 복원된 볼륨으로 인스턴스 생성
  create_instance_from_restored_volume() {
    # ids.env에서 SWIFT_RESTORED_VOLUME_ID 로드
    if [[ -f "$IDS_FILE" ]]; then
      source "$IDS_FILE"
    fi
    
    if [[ -z "$SWIFT_RESTORED_VOLUME_ID" ]]; then
      echo "❌ SWIFT_RESTORED_VOLUME_ID가 설정되지 않았습니다."
      return 1
    fi
    
    local restored_instance_name="304-restored-instance-$(date +%H%M%S)"
    
    local resp
    resp=$(safe_curl "복원된 볼륨으로 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$restored_instance_name"'",
        "description": "복원된 볼륨으로부터 생성된 인스턴스",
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
            "deleteOnTermination": false,
            "destinationType": "volume",
            "sourceType": "volume",
            "uuid": "'"$SWIFT_RESTORED_VOLUME_ID"'",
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
    }')
    
    if [[ $? -eq 0 ]]; then
      echo "API 응답: $resp"
      local restored_instance_id=$(echo "$resp" | $JQ_CMD -r '.data.server.id // .server.id // .data.id // .id' 2>/dev/null || echo "")
      if [[ -n "$restored_instance_id" && "$restored_instance_id" != "null" ]]; then
        echo "✅ 복원된 볼륨으로 인스턴스 생성 성공: $restored_instance_id"
        echo "export SWIFT_RESTORED_INSTANCE_ID=\"$restored_instance_id\"" >> "$IDS_FILE"
        echo "export SWIFT_RESTORED_INSTANCE_NAME=\"$restored_instance_name\"" >> "$IDS_FILE"
        return 0
      else
        echo "❌ 복원된 인스턴스 ID 추출 실패"
        echo "응답 구조: $(echo "$resp" | $JQ_CMD '.')"
        return 1
      fi
    else
      echo "❌ 복원된 볼륨으로 인스턴스 생성 실패"
      return 1
    fi
  }

  # [8] 복원된 인스턴스 ACTIVE 상태 대기
  wait_restored_instance_active() {
    # ids.env에서 SWIFT_RESTORED_INSTANCE_ID 로드
    if [[ -f "$IDS_FILE" ]]; then
      source "$IDS_FILE"
    fi
    
    if [[ -z "$SWIFT_RESTORED_INSTANCE_ID" ]]; then
      echo "❌ SWIFT_RESTORED_INSTANCE_ID가 설정되지 않았습니다."
      return 1
    fi
    
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / INSTANCE_WAIT_INTERVAL))
    echo -n "⏳ 복원된 인스턴스 ACTIVE 상태 대기 (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    for i in $(seq 1 $max_attempts); do
      sleep $INSTANCE_WAIT_INTERVAL
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$SWIFT_RESTORED_INSTANCE_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "ACTIVE" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "ACTIVE" ]]; then
      echo "✅ 복원된 인스턴스 준비 완료 (ACTIVE)"
      return 0
    else
      echo "❌ 복원된 인스턴스 ACTIVE 상태 대기 실패 (상태: $status)"
      return 1
    fi
  }

  # 테스트 실행
  echo "☁️ Swift 볼륨 백업 스케줄링 테스트 시작"
  echo "인스턴스명: $SWIFT_INSTANCE_NAME"
  echo ""

          try_step "Swift 백업용 인스턴스 생성" create_swift_instance
          try_step "Swift 백업용 인스턴스 ACTIVE 대기" wait_swift_instance_active
          try_step "인스턴스 볼륨 ID 조회" get_instance_volume_id
          try_step "볼륨 증분백업 스케줄링 생성" create_volume_backup_schedule
          try_step "볼륨 백업 생성" create_volume_backup
          try_step "볼륨 백업 AVAILABLE 대기" wait_backup_available
  
  try_step "볼륨 백업 복원" restore_volume_backup
          try_step "복원된 볼륨 AVAILABLE 대기" wait_restored_volume_available
  
  try_step "복원된 볼륨으로 인스턴스 생성" create_instance_from_restored_volume
  try_step "복원된 인스턴스 ACTIVE 대기" wait_restored_instance_active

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
  echo "=☁️ Swift 볼륨 백업 스케줄링 테스트 요약 ==================="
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
