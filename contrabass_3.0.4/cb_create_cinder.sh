#!/bin/bash
# Contrabass 3.0.4 Cinder 리소스 생성 스크립트
# - Volume, Backup 생성 및 관리

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

# cb_common.sh 로드 (공통 함수 및 설정)
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi

create_cinder_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_create_cinder_${TIMESTAMP}.log"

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


  # 사전조건 확인
  if [[ -z "$FLAVOR_ID" || -z "$DHCP_NETWORK_ID" || -z "$SG_NAME" || -z "$VOLUME_TYPE_ID" || -z "$IMAGE_ID" ]]; then
    echo "❌ 사전조건이 충족되지 않았습니다."
    echo "   다음 리소스들이 필요합니다:"
    echo "   - FLAVOR_ID: $FLAVOR_ID"
    echo "   - DHCP_NETWORK_ID: $DHCP_NETWORK_ID"
    echo "   - SG_NAME: $SG_NAME"
    echo "   - VOLUME_TYPE_ID: $VOLUME_TYPE_ID"
    echo "   - IMAGE_ID: $IMAGE_ID"
    echo ""
    echo "   먼저 '사전조건'을 실행해주세요."
    read -rp "Press Enter to continue..."
    return 1
  fi


  # [1] Cinder용 볼륨 QoS 생성
  create_cinder_volume_qos() {
    local TS=$(date +%y%m%d%H%M)
    local CINDER_QOS_NAME="304-cinder-qos-$TS"
    
    echo "🔍 QoS 생성 요청 정보:"
    echo "  - URL: $DOMAIN/block-storage/volumes/volume-type-qos"
    echo "  - Name: $CINDER_QOS_NAME"
    echo "  - Consumer: front-end"
    
    local resp
    resp=$(safe_curl "Cinder용 볼륨 QoS 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type-qos" -d '{
      "qos_specs": {
        "name": "'"$CINDER_QOS_NAME"'",
        "consumer": "front-end"
      }
    }') || {
      echo "❌ QoS 생성 API 호출 실패"
      return 1
    }

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    # 디버깅을 위한 응답 출력
    echo "🔍 QoS 생성 응답: $resp"
    
    # 실제 응답 구조에 맞게 수정: data.qosSpecs (대문자 S)
    local qos_id qos_name qos_consumer
    qos_id=$(safe_jq '.data.qosSpecs.id // .data.id // .id' "$resp")
    qos_name=$(safe_jq '.data.qosSpecs.name' "$resp")
    qos_consumer=$(safe_jq '.data.qosSpecs.consumer' "$resp")
    
    echo "→ Cinder용 볼륨 QoS 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - QoS ID: $qos_id"
    echo "  - QoS Name: $qos_name"
    echo "  - QoS Consumer: $qos_consumer"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      if [[ -n "$qos_id" && "$qos_id" != "null" ]]; then
        echo "✅ Cinder용 볼륨 QoS 생성 성공"
        # QoS ID를 전역 변수에 저장
        CINDER_QOS_ID="$qos_id"
        CINDER_QOS_NAME="$qos_name"
        echo "🔍 저장된 QoS ID: $CINDER_QOS_ID"
        echo "🔍 저장된 QoS Name: $CINDER_QOS_NAME"
        return 0
      else
        echo "❌ QoS 생성은 성공했지만 ID를 추출할 수 없습니다"
        echo "🔍 추출된 QoS ID: '$qos_id'"
        return 1
      fi
    else
      echo "❌ Cinder용 볼륨 QoS 생성 실패 (returnCode: $return_code)"
      echo "🔍 응답 내용: $resp"
      return 1
    fi
  }

  # [2] Cinder용 볼륨 QoS 메타데이터 추가
  add_cinder_volume_qos_metadata() {
    # QoS ID 확인
    if [[ -z "$CINDER_QOS_ID" ]]; then
      echo "❌ Cinder QoS ID가 없습니다. Cinder QoS 생성을 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "Cinder용 볼륨 QoS 메타데이터 추가" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type-qos-meta" -d '{
      "qosId": "'"$CINDER_QOS_ID"'",
      "qosSpecs": {
        "read_iops_sec": "100",
        "write_iops_sec": "100"
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    # 디버깅을 위한 응답 출력
    echo "🔍 QoS 메타데이터 추가 응답: $resp"
    
    echo "→ Cinder용 볼륨 QoS 메타데이터 추가 결과:"
    echo "  - Return Code: $return_code"
    echo "  - QoS ID: $CINDER_QOS_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ Cinder용 볼륨 QoS 메타데이터 추가 성공"
      return 0
    else
      echo "❌ Cinder용 볼륨 QoS 메타데이터 추가 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [3] Cinder용 QoS 볼륨 타입 생성
  create_cinder_qos_volume_type() {
    local TS=$(date +%y%m%d%H%M)
    local CINDER_QOS_VOLUME_TYPE_NAME="304-cinder-qos-voltype-$TS"
    
    local resp
    resp=$(safe_curl "Cinder용 QoS 볼륨 타입 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type" -d '{
      "volumeType": {
        "name": "'"$CINDER_QOS_VOLUME_TYPE_NAME"'",
        "description": "",
        "osVolumeTypeAccessIsPublic": true,
        "extraSpecs": {}
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local volume_type_id=$(safe_jq '.data.volumeType.id // .data.id // .id' "$resp")
    local volume_type_name=$(safe_jq '.data.volumeType.name' "$resp")
    
    echo "→ Cinder용 QoS 볼륨 타입 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume Type ID: $volume_type_id"
    echo "  - Volume Type Name: $volume_type_name"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ Cinder용 QoS 볼륨 타입 생성 성공"
      # 볼륨 타입 ID를 전역 변수에 저장
      CINDER_QOS_VOLUME_TYPE_ID="$volume_type_id"
      CINDER_QOS_VOLUME_TYPE_NAME="$volume_type_name"
      return 0
    else
      echo "❌ Cinder용 QoS 볼륨 타입 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [4] Cinder용 볼륨 타입과 QoS 연결
  associate_cinder_volume_type_with_qos() {
    # QoS ID와 볼륨 타입 ID 확인
    if [[ -z "$CINDER_QOS_ID" ]]; then
      echo "❌ Cinder QoS ID가 없습니다. Cinder QoS 생성을 먼저 실행해주세요."
      return 1
    fi
    
    if [[ -z "$CINDER_QOS_VOLUME_TYPE_ID" ]]; then
      echo "❌ Cinder QoS 볼륨 타입 ID가 없습니다. Cinder QoS 볼륨 타입 생성을 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "Cinder용 볼륨 타입과 QoS 연결" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/volume-type-qos/$CINDER_QOS_ID/associate?volumeTypeId=$CINDER_QOS_VOLUME_TYPE_ID") || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    echo "→ Cinder용 볼륨 타입과 QoS 연결 결과:"
    echo "  - Return Code: $return_code"
    echo "  - QoS ID: $CINDER_QOS_ID"
    echo "  - Volume Type ID: $CINDER_QOS_VOLUME_TYPE_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ Cinder용 볼륨 타입과 QoS 연결 성공"
      return 0
    else
      echo "❌ Cinder용 볼륨 타입과 QoS 연결 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [5] QoS specs 연동 볼륨 타입을 사용한 볼륨 생성
  create_qos_volume() {
    local TS=$(date +%y%m%d%H%M)
    local QOS_VOLUME_NAME="304-qos-volume-$TS"
    
    # QoS 볼륨 타입 ID 확인
    if [[ -z "$CINDER_QOS_VOLUME_TYPE_ID" ]]; then
      echo "❌ Cinder QoS 볼륨 타입 ID가 없습니다. Cinder QoS 볼륨 타입 생성을 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "QoS specs 연동 볼륨 타입을 사용한 볼륨 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$QOS_VOLUME_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "size": 10,
        "volumeTypeId": "'"$CINDER_QOS_VOLUME_TYPE_ID"'",
        "imageId": "'"$IMAGE_ID"'"
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local volume_id=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    local volume_name=$(safe_jq '.data.volume.name' "$resp")
    local volume_size=$(safe_jq '.data.volume.size' "$resp")
    local volume_status=$(safe_jq '.data.volume.status' "$resp")
    
    echo "→ QoS specs 연동 볼륨 타입을 사용한 볼륨 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume ID: $volume_id"
    echo "  - Volume Name: $volume_name"
    echo "  - Volume Size: $volume_size GB"
    echo "  - Volume Status: $volume_status"
    echo "  - Volume Type ID: $CINDER_QOS_VOLUME_TYPE_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ QoS specs 연동 볼륨 타입을 사용한 볼륨 생성 성공"
      # 볼륨 ID를 전역 변수에 저장
      QOS_VOLUME_ID="$volume_id"
      QOS_VOLUME_NAME="$volume_name"
      return 0
    else
      echo "❌ QoS specs 연동 볼륨 타입을 사용한 볼륨 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [6] QoS용 DHCP 인스턴스 생성
  create_qos_dhcp_instance() {
    # try_step에서 이미 토큰 관리 및 CURL_OPTS 설정을 수행하므로
    # 내부 토큰 관리 로직 제거 (COOKIE_HEADER 모드 지원을 위해)
    
    local TS=$(date +%y%m%d%H%M)
    local QOS_INSTANCE_NAME="304-qos-$TS"
    
    local resp
    resp=$(safe_curl "QoS용 DHCP 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$QOS_INSTANCE_NAME"'",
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
            "volumeSize": 20,
            "volumeType": "'"$VOLUME_TYPE_ID"'",
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "image",
            "uuid": "'"$IMAGE_ID"'",
            "bootIndex": 0
          }
        ],
        "userData": "",
        "osDcfDiskConfig": "AUTO",
        "configDrive": true,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {}
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    local server_name=$(safe_jq '.data.server.name' "$resp")
    local server_status=$(safe_jq '.data.server.status' "$resp")
    
    echo "→ QoS용 DHCP 인스턴스 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Server ID: $server_id"
    echo "  - Server Name: $server_name"
    echo "  - Server Status: $server_status"
    echo "  - Image ID: $IMAGE_ID"
    echo "  - Flavor ID: $FLAVOR_ID"
    echo "  - Network ID: $DHCP_NETWORK_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ QoS용 DHCP 인스턴스 생성 성공"
      # QoS 인스턴스 ID를 전역 변수에 저장
      QOS_INSTANCE_ID="$server_id"
      QOS_INSTANCE_NAME="$server_name"
      return 0
    else
      echo "❌ QoS용 DHCP 인스턴스 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [7] QoS 인스턴스 ACTIVE 상태 대기
  wait_qos_instance_active() {
    local max_attempts=60  # 300초 대기 (5초 × 60회)
    echo -n "⏳ QoS 인스턴스 ACTIVE 상태 대기 (최대 300초)"
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$QOS_INSTANCE_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "ACTIVE" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "ACTIVE" ]]; then
      echo "→ QoS 인스턴스 준비 완료 (ACTIVE)"
      return 0
    else
      echo "❌ QoS 인스턴스 상태 비정상: $status (300초 타임아웃)"
      return 1
    fi
  }

  # [8] QoS 볼륨 AVAILABLE 상태 대기
  wait_qos_volume_available() {
    local max_attempts=24  # 120초 대기 (5초 × 24회)
    echo -n "⏳ QoS 볼륨 AVAILABLE 상태 대기 (최대 120초)"
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$QOS_VOLUME_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "available" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "available" ]]; then
      echo "→ QoS 볼륨 준비 완료 (AVAILABLE)"
      return 0
    else
      echo "❌ QoS 볼륨 상태 비정상: $status (120초 타임아웃)"
      return 1
    fi
  }

  # [9] QoS 볼륨을 인스턴스에 연결
  attach_qos_volume_to_instance() {
    # QoS 볼륨 ID와 인스턴스 ID 확인
    if [[ -z "$QOS_VOLUME_ID" ]]; then
      echo "❌ QoS 볼륨 ID가 없습니다. QoS 볼륨 생성을 먼저 실행해주세요."
      return 1
    fi
    
    if [[ -z "$QOS_INSTANCE_ID" ]]; then
      echo "❌ QoS 인스턴스 ID가 없습니다. QoS 인스턴스 생성을 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "QoS 볼륨을 인스턴스에 연결" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/$QOS_VOLUME_ID/server/$QOS_INSTANCE_ID/action/attach-server" -d '{}') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    echo "→ QoS 볼륨을 인스턴스에 연결 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume ID: $QOS_VOLUME_ID"
    echo "  - Instance ID: $QOS_INSTANCE_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ QoS 볼륨을 인스턴스에 연결 성공"
      
      # 볼륨이 in-use 상태가 될 때까지 대기
      echo "⏳ 볼륨이 in-use 상태가 될 때까지 대기 중..."
      local max_attempts=24  # 120초 대기 (5초 × 24회)
      for i in $(seq 1 $max_attempts); do
        sleep 5
        local volume_resp volume_status
        volume_resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$QOS_VOLUME_ID" 2>/dev/null)
        volume_status=$(echo "$volume_resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
        
        echo -n "."
        [[ "$volume_status" == "in-use" ]] && break
      done
      echo " [$volume_status]"
      
      if [[ "$volume_status" == "in-use" ]]; then
        echo "✅ QoS 볼륨이 in-use 상태로 변경됨 (인스턴스 연결 완료)"
        return 0
      else
        echo "❌ QoS 볼륨 상태가 in-use로 변경되지 않음: $volume_status (120초 타임아웃)"
        return 1
      fi
    else
      echo "❌ QoS 볼륨을 인스턴스에 연결 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [10] Cinder용 공유 가능 볼륨 타입 생성
  create_cinder_shared_volume_type() {
    local TS=$(date +%y%m%d%H%M)
    local CINDER_VOLUME_TYPE_NAME="304-cinder-shared-voltype-$TS"
    
    local resp
    resp=$(safe_curl "Cinder용 공유 가능 볼륨 타입 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type" -d '{
      "volumeType": {
        "name": "'"$CINDER_VOLUME_TYPE_NAME"'",
        "description": "test",
        "osVolumeTypeAccessIsPublic": true,
        "extraSpecs": {
          "multiattach": "<is> True"
        }
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local volume_type_id=$(safe_jq '.data.volumeType.id // .data.id // .id' "$resp")
    local volume_type_name=$(safe_jq '.data.volumeType.name' "$resp")
    local multiattach=$(safe_jq '.data.volumeType.extraSpecs.multiattach' "$resp")
    
    echo "→ Cinder용 공유 가능 볼륨 타입 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume Type ID: $volume_type_id"
    echo "  - Volume Type Name: $volume_type_name"
    echo "  - Multiattach: $multiattach"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ Cinder용 공유 가능 볼륨 타입 생성 성공"
      # 볼륨 타입 ID를 전역 변수에 저장
      CINDER_VOLUME_TYPE_ID="$volume_type_id"
      CINDER_VOLUME_TYPE_NAME="$volume_type_name"
      return 0
    else
      echo "❌ Cinder용 공유 가능 볼륨 타입 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }


  # [3] Cinder용 DHCP 인스턴스 1 생성
  create_cinder_dhcp_instance1() {
    local TS=$(date +%y%m%d%H%M)
    local CINDER_INSTANCE_NAME1="304-shared1-$TS"
    
    local resp
    resp=$(safe_curl "Cinder용 DHCP 인스턴스 1 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$CINDER_INSTANCE_NAME1"'",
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
            "volumeSize": 20,
            "volumeType": "'"$VOLUME_TYPE_ID"'",
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "image",
            "uuid": "'"$IMAGE_ID"'",
            "bootIndex": 0
          }
        ],
        "userData": "",
        "osDcfDiskConfig": "AUTO",
        "configDrive": false,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'"
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    local server_name=$(safe_jq '.data.server.name' "$resp")
    local server_status=$(safe_jq '.data.server.status' "$resp")
    
    echo "→ Cinder용 DHCP 인스턴스 1 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Server ID: $server_id"
    echo "  - Server Name: $server_name"
    echo "  - Server Status: $server_status"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ Cinder용 DHCP 인스턴스 1 생성 성공"
      # 인스턴스 ID를 전역 변수에 저장
      CINDER_INSTANCE_ID1="$server_id"
      CINDER_INSTANCE_NAME1="$server_name"
      return 0
    else
      echo "❌ Cinder용 DHCP 인스턴스 1 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [4] Cinder용 DHCP 인스턴스 2 생성
  create_cinder_dhcp_instance2() {
    local TS=$(date +%y%m%d%H%M)
    local CINDER_INSTANCE_NAME2="304-shared2-$TS"
    
    local resp
    resp=$(safe_curl "Cinder용 DHCP 인스턴스 2 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$CINDER_INSTANCE_NAME2"'",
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
            "volumeSize": 20,
            "volumeType": "'"$VOLUME_TYPE_ID"'",
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "image",
            "uuid": "'"$IMAGE_ID"'",
            "bootIndex": 0
          }
        ],
        "userData": "",
        "osDcfDiskConfig": "AUTO",
        "configDrive": false,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'"
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    local server_name=$(safe_jq '.data.server.name' "$resp")
    local server_status=$(safe_jq '.data.server.status' "$resp")
    
    echo "→ Cinder용 DHCP 인스턴스 2 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Server ID: $server_id"
    echo "  - Server Name: $server_name"
    echo "  - Server Status: $server_status"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ Cinder용 DHCP 인스턴스 2 생성 성공"
      # 인스턴스 ID를 전역 변수에 저장
      CINDER_INSTANCE_ID2="$server_id"
      CINDER_INSTANCE_NAME2="$server_name"
      return 0
    else
      echo "❌ Cinder용 DHCP 인스턴스 2 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [5] Cinder용 DHCP 인스턴스 생성 (기존 함수명 변경)
  create_cinder_dhcp_instance() {
    local TS=$(date +%y%m%d%H%M)
    local CINDER_INSTANCE_NAME="304-snap-$TS"
    
    local resp
    resp=$(safe_curl "Cinder용 DHCP 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$CINDER_INSTANCE_NAME"'",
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
            "volumeSize": 20,
            "volumeType": "'"$VOLUME_TYPE_ID"'",
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "image",
            "uuid": "'"$IMAGE_ID"'",
            "bootIndex": 0
          }
        ],
        "userData": "",
        "osDcfDiskConfig": "AUTO",
        "configDrive": true,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {}
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    local server_name=$(safe_jq '.data.server.name' "$resp")
    local server_status=$(safe_jq '.data.server.status' "$resp")
    
    echo "→ Cinder용 DHCP 인스턴스 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Server ID: $server_id"
    echo "  - Server Name: $server_name"
    echo "  - Server Status: $server_status"
    echo "  - Image ID: $IMAGE_ID"
    echo "  - Flavor ID: $FLAVOR_ID"
    echo "  - Network ID: $DHCP_NETWORK_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ Cinder용 DHCP 인스턴스 생성 성공"
      # Cinder 인스턴스 ID를 전역 변수에 저장
      CINDER_INSTANCE_ID="$server_id"
      CINDER_INSTANCE_NAME="$server_name"
      return 0
    else
      echo "❌ Cinder용 DHCP 인스턴스 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [1.5] Cinder 인스턴스 ACTIVE 상태 대기
  wait_cinder_instance_active() {
    local max_attempts=60  # 300초 대기 (5초 × 60회)
    echo -n "⏳ Cinder 인스턴스 ACTIVE 상태 대기 (최대 300초)"
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$CINDER_INSTANCE_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "ACTIVE" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "ACTIVE" ]]; then
      echo "→ Cinder 인스턴스 준비 완료 (ACTIVE)"
      return 0
    else
      echo "❌ Cinder 인스턴스 상태 비정상: $status (300초 타임아웃)"
      return 1
    fi
  }

  # [2.1] Cinder 인스턴스 1 ACTIVE 상태 대기
  wait_cinder_instance1_active() {
    local max_attempts=60  # 300초 대기 (5초 × 60회)
    echo -n "⏳ Cinder 인스턴스 1 ACTIVE 상태 대기 (최대 300초)"
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$CINDER_INSTANCE_ID1" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "ACTIVE" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "ACTIVE" ]]; then
      echo "→ Cinder 인스턴스 1 준비 완료 (ACTIVE)"
      return 0
    else
      echo "❌ Cinder 인스턴스 1 상태 비정상: $status (300초 타임아웃)"
      return 1
    fi
  }

  # [2.2] Cinder 인스턴스 2 ACTIVE 상태 대기
  wait_cinder_instance2_active() {
    local max_attempts=60  # 300초 대기 (5초 × 60회)
    echo -n "⏳ Cinder 인스턴스 2 ACTIVE 상태 대기 (최대 300초)"
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$CINDER_INSTANCE_ID2" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "ACTIVE" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "ACTIVE" ]]; then
      echo "→ Cinder 인스턴스 2 준비 완료 (ACTIVE)"
      return 0
    else
      echo "❌ Cinder 인스턴스 2 상태 비정상: $status (300초 타임아웃)"
      return 1
    fi
  }

  # [2.3] 공유 가능 볼륨 생성 (인스턴스 연결용)
  create_shared_volume_for_instances() {
    local TS=$(date +%y%m%d%H%M)
    local SHARED_VOLUME_NAME="304-cinder-shared-vol-$TS"
    
    local resp
    resp=$(safe_curl "공유 가능 볼륨 생성 (인스턴스 연결용)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$SHARED_VOLUME_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "size": 10,
        "volumeTypeId": "'"$CINDER_VOLUME_TYPE_ID"'",
        "imageId": "'"$IMAGE_ID"'"
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local volume_id=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    local volume_name=$(safe_jq '.data.volume.name' "$resp")
    local volume_size=$(safe_jq '.data.volume.size' "$resp")
    local volume_status=$(safe_jq '.data.volume.status' "$resp")
    
    echo "→ 공유 가능 볼륨 생성 결과 (인스턴스 연결용):"
    echo "  - Return Code: $return_code"
    echo "  - Volume ID: $volume_id"
    echo "  - Volume Name: $volume_name"
    echo "  - Volume Size: $volume_size GB"
    echo "  - Volume Status: $volume_status"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 공유 가능 볼륨 생성 성공 (인스턴스 연결용)"
      # 볼륨 ID를 전역 변수에 저장
      SHARED_VOLUME_FOR_INSTANCES_ID="$volume_id"
      SHARED_VOLUME_FOR_INSTANCES_NAME="$volume_name"
      return 0
    else
      echo "❌ 공유 가능 볼륨 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [2.4] 공유 가능 볼륨 AVAILABLE 상태 대기
  wait_shared_volume_available() {
    local max_attempts=60  # 300초 대기 (5초 × 60회)
    echo -n "⏳ 공유 가능 볼륨 AVAILABLE 상태 대기 (최대 300초)"
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$SHARED_VOLUME_FOR_INSTANCES_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "available" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "available" ]]; then
      echo "→ 공유 가능 볼륨 준비 완료 (AVAILABLE)"
      return 0
    else
      echo "❌ 공유 가능 볼륨 상태 비정상: $status (120초 타임아웃)"
      return 1
    fi
  }

  # [2.5] 공유 가능 볼륨을 인스턴스 1에 연결
  attach_shared_volume_to_instance1() {
    local resp
    resp=$(safe_curl "공유 가능 볼륨을 인스턴스 1에 연결" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/$SHARED_VOLUME_FOR_INSTANCES_ID/server/$CINDER_INSTANCE_ID1/action/attach-server" -d '{}') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    echo "→ 공유 가능 볼륨을 인스턴스 1에 연결 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume ID: $SHARED_VOLUME_FOR_INSTANCES_ID"
    echo "  - Instance ID: $CINDER_INSTANCE_ID1"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 공유 가능 볼륨을 인스턴스 1에 연결 성공"
      
      # 볼륨이 in-use 상태가 될 때까지 대기
      echo "⏳ 볼륨이 in-use 상태가 될 때까지 대기 중..."
      local max_attempts=24  # 120초 대기 (5초 × 24회)
      for i in $(seq 1 $max_attempts); do
        sleep 5
        local volume_resp volume_status
        volume_resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$SHARED_VOLUME_FOR_INSTANCES_ID" 2>/dev/null)
        volume_status=$(echo "$volume_resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
        
        echo -n "."
        [[ "$volume_status" == "in-use" ]] && break
      done
      echo " [$volume_status]"
      
      if [[ "$volume_status" == "in-use" ]]; then
        echo "✅ 볼륨이 in-use 상태로 변경됨 (인스턴스 1 연결 완료)"
        return 0
      else
        echo "❌ 볼륨 상태가 in-use로 변경되지 않음: $volume_status (120초 타임아웃)"
        return 1
      fi
    else
      echo "❌ 공유 가능 볼륨을 인스턴스 1에 연결 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [2.6] 공유 가능 볼륨을 인스턴스 2에 연결
  attach_shared_volume_to_instance2() {
    # 먼저 볼륨 상태를 확인하여 in-use 상태인지 확인
    echo "🔍 볼륨 상태 확인 중..."
    local volume_resp volume_status
    volume_resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$SHARED_VOLUME_FOR_INSTANCES_ID" 2>/dev/null)
    volume_status=$(echo "$volume_resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
    
    echo "→ 현재 볼륨 상태: $volume_status"
    
    if [[ "$volume_status" != "in-use" ]]; then
      echo "❌ 볼륨이 in-use 상태가 아닙니다. 현재 상태: $volume_status"
      echo "   인스턴스 1 연결이 완료된 후 다시 시도해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "공유 가능 볼륨을 인스턴스 2에 연결" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/$SHARED_VOLUME_FOR_INSTANCES_ID/server/$CINDER_INSTANCE_ID2/action/attach-server" -d '{}') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    echo "→ 공유 가능 볼륨을 인스턴스 2에 연결 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume ID: $SHARED_VOLUME_FOR_INSTANCES_ID"
    echo "  - Instance ID: $CINDER_INSTANCE_ID2"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 공유 가능 볼륨을 인스턴스 2에 연결 성공"
      
      # attaching → in-use 전환까지 폴링
      echo "⏳ 볼륨이 in-use 상태가 될 때까지 대기 (인스턴스 2 연결 후, 최대 120초)"
      local max_attempts=24
      local final_volume_resp final_volume_status=""
      for i in $(seq 1 $max_attempts); do
        sleep 5
        final_volume_resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$SHARED_VOLUME_FOR_INSTANCES_ID" 2>/dev/null)
        final_volume_status=$(echo "$final_volume_resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
        echo -n "."
        [[ "$final_volume_status" == "in-use" ]] && break
        if [[ "$final_volume_status" == "error" ]]; then
          echo " [$final_volume_status]"
          echo "❌ 볼륨 오류 상태입니다."
          return 1
        fi
      done
      echo " [$final_volume_status]"
      
      if [[ "$final_volume_status" == "in-use" ]]; then
        echo "✅ 공유 가능 볼륨이 두 인스턴스에 성공적으로 연결됨"
        return 0
      else
        echo "⚠️ 볼륨 상태가 예상과 다름: $final_volume_status (120초 타임아웃)"
        return 1
      fi
    else
      echo "❌ 공유 가능 볼륨을 인스턴스 2에 연결 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [2.7] Cinder 인스턴스용 볼륨 1 생성
  create_volume1_for_cinder_instance() {
    local TS=$(date +%y%m%d%H%M)
    local VOLUME1_NAME="304-vol1-$TS"
    
    # VOLUME_TYPE_ID 확인
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      echo "❌ VOLUME_TYPE_ID가 없습니다. 사전조건 생성을 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "Cinder 인스턴스용 볼륨 1 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$VOLUME1_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "availabilityZone": "nova",
        "size": 10,
        "volumeTypeId": "'"$VOLUME_TYPE_ID"'"
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local volume_id=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    local volume_name=$(safe_jq '.data.volume.name' "$resp")
    local volume_size=$(safe_jq '.data.volume.size' "$resp")
    local volume_status=$(safe_jq '.data.volume.status' "$resp")
    
    echo "→ Cinder 인스턴스용 볼륨 1 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume ID: $volume_id"
    echo "  - Volume Name: $volume_name"
    echo "  - Volume Size: $volume_size GB"
    echo "  - Volume Status: $volume_status"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ Cinder 인스턴스용 볼륨 1 생성 성공"
      # 볼륨 ID를 전역 변수에 저장
      CINDER_VOLUME1_ID="$volume_id"
      CINDER_VOLUME1_NAME="$volume_name"
      return 0
    else
      echo "❌ Cinder 인스턴스용 볼륨 1 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [2.8] Cinder 인스턴스용 볼륨 2 생성
  create_volume2_for_cinder_instance() {
    local TS=$(date +%y%m%d%H%M)
    local VOLUME2_NAME="304-vol2-$TS"
    
    # VOLUME_TYPE_ID 확인
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      echo "❌ VOLUME_TYPE_ID가 없습니다. 사전조건 생성을 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "Cinder 인스턴스용 볼륨 2 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$VOLUME2_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "availabilityZone": "nova",
        "size": 10,
        "volumeTypeId": "'"$VOLUME_TYPE_ID"'"
      }
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local volume_id=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    local volume_name=$(safe_jq '.data.volume.name' "$resp")
    local volume_size=$(safe_jq '.data.volume.size' "$resp")
    local volume_status=$(safe_jq '.data.volume.status' "$resp")
    
    echo "→ Cinder 인스턴스용 볼륨 2 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume ID: $volume_id"
    echo "  - Volume Name: $volume_name"
    echo "  - Volume Size: $volume_size GB"
    echo "  - Volume Status: $volume_status"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ Cinder 인스턴스용 볼륨 2 생성 성공"
      # 볼륨 ID를 전역 변수에 저장
      CINDER_VOLUME2_ID="$volume_id"
      CINDER_VOLUME2_NAME="$volume_name"
      return 0
    else
      echo "❌ Cinder 인스턴스용 볼륨 2 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [2.9] 볼륨 1 AVAILABLE 상태 대기
  wait_volume1_available() {
    if [[ -z "$CINDER_VOLUME1_ID" || "$CINDER_VOLUME1_ID" == "null" ]]; then
      echo "❌ CINDER_VOLUME1_ID가 없습니다."
      return 1
    fi
    
    local max_attempts=24  # 120초 대기 (5초 × 24회)
    echo -n "⏳ 볼륨 1 AVAILABLE 상태 대기 (최대 120초)"
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$CINDER_VOLUME1_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "available" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "available" ]]; then
      echo "→ 볼륨 1 준비 완료 (AVAILABLE)"
      return 0
    else
      echo "❌ 볼륨 1 상태 비정상: $status (120초 타임아웃)"
      return 1
    fi
  }

  # [2.10] 볼륨 2 AVAILABLE 상태 대기
  wait_volume2_available() {
    if [[ -z "$CINDER_VOLUME2_ID" || "$CINDER_VOLUME2_ID" == "null" ]]; then
      echo "❌ CINDER_VOLUME2_ID가 없습니다."
      return 1
    fi
    
    local max_attempts=24  # 120초 대기 (5초 × 24회)
    echo -n "⏳ 볼륨 2 AVAILABLE 상태 대기 (최대 120초)"
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$CINDER_VOLUME2_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "available" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "available" ]]; then
      echo "→ 볼륨 2 준비 완료 (AVAILABLE)"
      return 0
    else
      echo "❌ 볼륨 2 상태 비정상: $status (120초 타임아웃)"
      return 1
    fi
  }

  # [2.11] 볼륨 1을 Cinder 인스턴스에 연결
  attach_volume1_to_cinder_instance() {
    if [[ -z "$CINDER_INSTANCE_ID" || "$CINDER_INSTANCE_ID" == "null" ]]; then
      echo "❌ CINDER_INSTANCE_ID가 없습니다. Cinder용 DHCP 인스턴스를 먼저 생성해주세요."
      return 1
    fi
    
    if [[ -z "$CINDER_VOLUME1_ID" || "$CINDER_VOLUME1_ID" == "null" ]]; then
      echo "❌ CINDER_VOLUME1_ID가 없습니다. 볼륨 1을 먼저 생성해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "볼륨 1을 Cinder 인스턴스에 연결" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/$CINDER_VOLUME1_ID/server/$CINDER_INSTANCE_ID/action/attach-server" -d '{}') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    echo "→ 볼륨 1을 Cinder 인스턴스에 연결 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume ID: $CINDER_VOLUME1_ID"
    echo "  - Instance ID: $CINDER_INSTANCE_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 볼륨 1을 Cinder 인스턴스에 연결 성공"
      
      # 볼륨이 in-use 상태가 될 때까지 대기
      echo "⏳ 볼륨 1이 in-use 상태가 될 때까지 대기 중..."
      local max_attempts=24  # 120초 대기 (5초 × 24회)
      for i in $(seq 1 $max_attempts); do
        sleep 5
        local volume_resp volume_status
        volume_resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$CINDER_VOLUME1_ID" 2>/dev/null)
        volume_status=$(echo "$volume_resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
        
        echo -n "."
        [[ "$volume_status" == "in-use" ]] && break
      done
      echo " [$volume_status]"
      
      if [[ "$volume_status" == "in-use" ]]; then
        echo "✅ 볼륨 1이 in-use 상태로 변경됨 (인스턴스 연결 완료)"
        return 0
      else
        echo "❌ 볼륨 1 상태가 in-use로 변경되지 않음: $volume_status (120초 타임아웃)"
        return 1
      fi
    else
      echo "❌ 볼륨 1을 Cinder 인스턴스에 연결 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [2.12] 볼륨 2를 Cinder 인스턴스에 연결
  attach_volume2_to_cinder_instance() {
    if [[ -z "$CINDER_INSTANCE_ID" || "$CINDER_INSTANCE_ID" == "null" ]]; then
      echo "❌ CINDER_INSTANCE_ID가 없습니다. Cinder용 DHCP 인스턴스를 먼저 생성해주세요."
      return 1
    fi
    
    if [[ -z "$CINDER_VOLUME2_ID" || "$CINDER_VOLUME2_ID" == "null" ]]; then
      echo "❌ CINDER_VOLUME2_ID가 없습니다. 볼륨 2를 먼저 생성해주세요."
      return 1
    fi
    
    local resp
    resp=$(safe_curl "볼륨 2를 Cinder 인스턴스에 연결" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/$CINDER_VOLUME2_ID/server/$CINDER_INSTANCE_ID/action/attach-server" -d '{}') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    
    echo "→ 볼륨 2를 Cinder 인스턴스에 연결 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume ID: $CINDER_VOLUME2_ID"
    echo "  - Instance ID: $CINDER_INSTANCE_ID"
    
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 볼륨 2를 Cinder 인스턴스에 연결 성공"
      
      # 볼륨이 in-use 상태가 될 때까지 대기
      echo "⏳ 볼륨 2가 in-use 상태가 될 때까지 대기 중..."
      local max_attempts=24  # 120초 대기 (5초 × 24회)
      for i in $(seq 1 $max_attempts); do
        sleep 5
        local volume_resp volume_status
        volume_resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$CINDER_VOLUME2_ID" 2>/dev/null)
        volume_status=$(echo "$volume_resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
        
        echo -n "."
        [[ "$volume_status" == "in-use" ]] && break
      done
      echo " [$volume_status]"
      
      if [[ "$volume_status" == "in-use" ]]; then
        echo "✅ 볼륨 2가 in-use 상태로 변경됨 (인스턴스 연결 완료)"
        return 0
      else
        echo "❌ 볼륨 2 상태가 in-use로 변경되지 않음: $volume_status (120초 타임아웃)"
        return 1
      fi
    else
      echo "❌ 볼륨 2를 Cinder 인스턴스에 연결 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [3] Cinder 인스턴스 상세조회 (볼륨 ID 조회)
  get_cinder_instance_details() {
    local resp
    resp=$(safe_curl "Cinder 인스턴스 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$CINDER_INSTANCE_ID") || return 1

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
    local VOLUME_SNAPSHOT_NAME="304-snap-$TS-vol-snap"
    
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
    local volume_snapshot_id=$(safe_jq '.data.snapshot.id // .data.id // .id' "$resp")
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

  # [2.5] Cinder 볼륨 스냅샷 AVAILABLE 상태 대기
  wait_cinder_volume_snapshot_available() {
    # 볼륨 스냅샷 ID 확인
    if [[ -z "$CINDER_VOLUME_SNAPSHOT_ID" ]]; then
      echo "❌ 볼륨 스냅샷 ID가 없습니다. 볼륨 스냅샷 생성을 먼저 실행해주세요."
      return 1
    fi
    
    local max_attempts=120  # 600초 대기 (5초 × 120회)
    echo -n "⏳ Cinder 볼륨 스냅샷 AVAILABLE 상태 대기 (최대 600초)"
    
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      
      # 볼륨 스냅샷 목록 조회 API 호출 (Swift 스크립트의 백업 상태 확인 방식과 동일)
      resp=$(safe_curl "볼륨 스냅샷 상태 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots")
      
      # 특정 스냅샷 ID의 상태 추출
      status=$(echo "$resp" | $JQ_CMD -r ".data[] | select(.id == \"$CINDER_VOLUME_SNAPSHOT_ID\") | .status" 2>/dev/null || echo "")
      
      # data가 배열이 아닌 경우 (객체인 경우) 처리
      if [[ -z "$status" || "$status" == "null" ]]; then
        status=$(echo "$resp" | $JQ_CMD -r ".data.snapshots[]? | select(.id == \"$CINDER_VOLUME_SNAPSHOT_ID\") | .status" 2>/dev/null || echo "")
      fi
      
      echo -n "."
      
      # 상태가 available이면 성공
      if [[ "$status" == "available" ]]; then
        echo " [AVAILABLE]"
        echo "→ Cinder 볼륨 스냅샷 준비 완료 (AVAILABLE)"
        return 0
      fi
      
      # 에러 상태 체크
      if [[ "$status" == "error" || "$status" == "error_deleting" ]]; then
        echo " [$status]"
        echo "❌ Cinder 볼륨 스냅샷이 에러 상태입니다: $status"
        # 디버깅: 응답 내용 출력
        echo "→ API 응답:"
        echo "$resp" | $JQ_CMD '.' | head -30
        return 1
      fi
    done
    
    echo " [TIMEOUT]"
    echo "❌ Cinder 볼륨 스냅샷 AVAILABLE 상태 대기 실패 (상태: $status, 600초 타임아웃)"
    # 디버깅: 최종 응답 내용 출력
    echo "→ 최종 API 응답:"
    echo "$resp" | $JQ_CMD '.' | head -30
    return 1
  }

  # [3] Cinder 볼륨 스냅샷으로부터 인스턴스 생성
  create_instance_from_cinder_volume_snapshot() {
    local TS=$(date +%y%m%d%H%M)
    local CINDER_VOL_SNAP_INSTANCE_NAME="304-vol-snap-$TS"
    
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
        "userData": "",
        "osDcfDiskConfig": "AUTO",
        "configDrive": true,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {}
    }') || return 1

    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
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
      CINDER_VOL_SNAP_INSTANCE_ID="$server_id"
      CINDER_VOL_SNAP_INSTANCE_NAME="$server_name"
      return 0
    else
      echo "❌ Cinder 볼륨 스냅샷으로부터 인스턴스 생성 실패 (returnCode: $return_code)"
      return 1
    fi
  }

  # [2.5] Cinder 볼륨 스냅샷 인스턴스 ACTIVE 상태 대기
  wait_cinder_vol_snap_instance_active() {
    local max_attempts=60  # 300초 대기 (5초 × 60회)
    echo -n "⏳ Cinder 볼륨 스냅샷 인스턴스 ACTIVE 상태 대기 (최대 300초)"
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$CINDER_VOL_SNAP_INSTANCE_ID" 2>/dev/null)
      
      # JSON 파싱 시도, 실패 시 빈 문자열 반환
      status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
      
      echo -n "."
      [[ "$status" == "ACTIVE" ]] && break
    done
    echo " [$status]"

    if [[ "$status" == "ACTIVE" ]]; then
      echo "→ Cinder 볼륨 스냅샷 인스턴스 준비 완료 (ACTIVE)"
      return 0
    else
      echo "❌ Cinder 볼륨 스냅샷 인스턴스 상태 비정상: $status (300초 타임아웃)"
      return 1
    fi
  }

  # ── 빈 볼륨 → 스냅샷 → 스냅샷에서 볼륨 생성 시나리오 (POST .../block-storage/volumes)
  # [S1] 빈 볼륨 생성 (imageId 없음)
  create_cinder_empty_volume() {
    local TS=$(date +%y%m%d%H%M)
    local EV_NAME="304-empty-$TS"
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      echo "❌ VOLUME_TYPE_ID가 없습니다. 사전조건을 먼저 실행해주세요."
      return 1
    fi
    local resp
    resp=$(safe_curl "빈 볼륨 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$EV_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "size": 12,
        "volumeTypeId": "'"$VOLUME_TYPE_ID"'"
      }
    }') || return 1
    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local vid=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    local vname=$(safe_jq '.data.volume.name' "$resp")
    echo "→ 빈 볼륨 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume ID: $vid"
    echo "  - Volume Name: $vname"
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 빈 볼륨 생성 성공"
      CINDER_EMPTY_VOLUME_ID="$vid"
      CINDER_EMPTY_VOLUME_NAME="$vname"
      return 0
    fi
    echo "❌ 빈 볼륨 생성 실패 (returnCode: $return_code)"
    return 1
  }

  wait_cinder_empty_volume_available() {
    if [[ -z "$CINDER_EMPTY_VOLUME_ID" ]]; then
      echo "❌ 빈 볼륨 ID가 없습니다."
      return 1
    fi
    local max_attempts=24
    echo -n "⏳ 빈 볼륨 AVAILABLE 상태 대기 (최대 120초)"
    local i status resp
    for i in $(seq 1 $max_attempts); do
      sleep 5
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$CINDER_EMPTY_VOLUME_ID" 2>/dev/null)
      status=$(echo "$resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
      echo -n "."
      [[ "$status" == "available" ]] && break
    done
    echo " [$status]"
    if [[ "$status" == "available" ]]; then
      echo "→ 빈 볼륨 준비 완료 (AVAILABLE)"
      return 0
    fi
    echo "❌ 빈 볼륨 상태 비정상: $status (120초 타임아웃)"
    return 1
  }

  create_snapshot_from_cinder_empty_volume() {
    local TS=$(date +%y%m%d%H%M)
    local SNAP_NAME="304-empty-snap-$TS"
    if [[ -z "$CINDER_EMPTY_VOLUME_ID" ]]; then
      echo "❌ 빈 볼륨 ID가 없습니다."
      return 1
    fi
    local resp
    resp=$(safe_curl "빈 볼륨 스냅샷 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/snapshots" -d '{
      "snapshot": {
        "name": "'"$SNAP_NAME"'",
        "description": "",
        "volumeId": "'"$CINDER_EMPTY_VOLUME_ID"'",
        "force": true
      }
    }') || return 1
    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local sid=$(safe_jq '.data.snapshot.id // .data.id // .id' "$resp")
    local sname=$(safe_jq '.data.snapshot.name' "$resp")
    echo "→ 빈 볼륨 스냅샷 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Snapshot ID: $sid"
    echo "  - Snapshot Name: $sname"
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 빈 볼륨 스냅샷 생성 성공"
      CINDER_EMPTY_VOL_SNAPSHOT_ID="$sid"
      CINDER_EMPTY_VOL_SNAPSHOT_NAME="$sname"
      return 0
    fi
    echo "❌ 빈 볼륨 스냅샷 생성 실패 (returnCode: $return_code)"
    return 1
  }

  wait_cinder_empty_vol_snapshot_available() {
    if [[ -z "$CINDER_EMPTY_VOL_SNAPSHOT_ID" ]]; then
      echo "❌ 빈 볼륨 스냅샷 ID가 없습니다."
      return 1
    fi
    local max_attempts=24
    echo -n "⏳ 빈 볼륨 스냅샷 AVAILABLE 상태 대기 (최대 120초)"
    local i resp status
    for i in $(seq 1 $max_attempts); do
      sleep 5
      resp=$(safe_curl "빈 볼륨 스냅샷 상태 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots")
      status=$(echo "$resp" | $JQ_CMD -r ".data[]? | select(.id == \"$CINDER_EMPTY_VOL_SNAPSHOT_ID\") | .status" 2>/dev/null || echo "")
      if [[ -z "$status" || "$status" == "null" ]]; then
        status=$(echo "$resp" | $JQ_CMD -r ".data.snapshots[]? | select(.id == \"$CINDER_EMPTY_VOL_SNAPSHOT_ID\") | .status" 2>/dev/null || echo "")
      fi
      echo -n "."
      if [[ "$status" == "available" ]]; then
        echo " [AVAILABLE]"
        echo "→ 빈 볼륨 스냅샷 준비 완료 (AVAILABLE)"
        return 0
      fi
      if [[ "$status" == "error" || "$status" == "error_deleting" ]]; then
        echo " [$status]"
        echo "❌ 빈 볼륨 스냅샷이 오류 상태입니다: $status"
        return 1
      fi
    done
    echo " [TIMEOUT]"
    echo "❌ 빈 볼륨 스냅샷 AVAILABLE 대기 실패 (120초 타임아웃)"
    return 1
  }

  create_volume_from_cinder_empty_snapshot() {
    local TS=$(date +%y%m%d%H%M)
    local CLONE_NAME="304-empty-snap-$TS"
    if [[ -z "$CINDER_EMPTY_VOL_SNAPSHOT_ID" ]]; then
      echo "❌ 빈 볼륨 스냅샷 ID가 없습니다."
      return 1
    fi
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      echo "❌ VOLUME_TYPE_ID가 없습니다."
      return 1
    fi
    local resp
    resp=$(safe_curl "스냅샷으로 볼륨 생성 (빈볼륨 시나리오)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$CLONE_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "size": 12,
        "volumeTypeId": "'"$VOLUME_TYPE_ID"'",
        "snapshotId": "'"$CINDER_EMPTY_VOL_SNAPSHOT_ID"'"
      }
    }') || return 1
    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local vid=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    local vname=$(safe_jq '.data.volume.name' "$resp")
    echo "→ 스냅샷으로 볼륨 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume ID: $vid"
    echo "  - Volume Name: $vname"
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 스냅샷으로 볼륨 생성 성공"
      CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID="$vid"
      CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_NAME="$vname"
      return 0
    fi
    echo "❌ 스냅샷으로 볼륨 생성 실패 (returnCode: $return_code)"
    return 1
  }

  wait_cinder_volume_from_empty_snapshot_available() {
    if [[ -z "$CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID" ]]; then
      echo "❌ 스냅샷으로 생성한 볼륨 ID가 없습니다."
      return 1
    fi
    local max_attempts=24
    echo -n "⏳ 스냅샷으로 생성한 볼륨 AVAILABLE 대기 (최대 120초)"
    local i status resp
    for i in $(seq 1 $max_attempts); do
      sleep 5
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID" 2>/dev/null)
      status=$(echo "$resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
      echo -n "."
      [[ "$status" == "available" ]] && break
    done
    echo " [$status]"
    if [[ "$status" == "available" ]]; then
      echo "→ 스냅샷으로 생성한 볼륨 준비 완료 (AVAILABLE)"
      return 0
    fi
    echo "❌ 스냅샷으로 생성한 볼륨 상태 비정상: $status (120초 타임아웃)"
    return 1
  }

  # ── OS 이미지 기반 볼륨 → 볼륨으로 커스텀 이미지 생성 → 해당 이미지로 인스턴스 생성
  create_cinder_os_image_based_volume() {
    local TS=$(date +%y%m%d%H%M)
    local VOL_NAME="304-osimgvol-$TS"
    if [[ -z "$IMAGE_ID" || "$IMAGE_ID" == "null" ]]; then
      echo "❌ IMAGE_ID가 없습니다. 사전조건을 먼저 실행해주세요."
      return 1
    fi
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      echo "❌ VOLUME_TYPE_ID가 없습니다."
      return 1
    fi
    local resp
    resp=$(safe_curl "OS 이미지 기반 볼륨 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$VOL_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "size": 12,
        "volumeTypeId": "'"$VOLUME_TYPE_ID"'",
        "imageId": "'"$IMAGE_ID"'"
      }
    }') || return 1
    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local vid=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    local vname=$(safe_jq '.data.volume.name' "$resp")
    echo "→ OS 이미지 기반 볼륨 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Volume ID: $vid"
    echo "  - Source IMAGE_ID: $IMAGE_ID"
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ OS 이미지 기반 볼륨 생성 성공"
      CINDER_OS_IMAGE_VOLUME_ID="$vid"
      CINDER_OS_IMAGE_VOLUME_NAME="$vname"
      return 0
    fi
    echo "❌ OS 이미지 기반 볼륨 생성 실패 (returnCode: $return_code)"
    return 1
  }

  wait_cinder_os_image_volume_available() {
    if [[ -z "$CINDER_OS_IMAGE_VOLUME_ID" ]]; then
      echo "❌ OS 이미지 기반 볼륨 ID가 없습니다."
      return 1
    fi
    local max_attempts=60
    echo -n "⏳ OS 이미지 기반 볼륨 AVAILABLE 대기 (최대 300초)"
    local i status resp
    for i in $(seq 1 $max_attempts); do
      sleep 5
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$CINDER_OS_IMAGE_VOLUME_ID" 2>/dev/null)
      status=$(echo "$resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo "")
      echo -n "."
      [[ "$status" == "available" ]] && break
    done
    echo " [$status]"
    if [[ "$status" == "available" ]]; then
      echo "→ OS 이미지 기반 볼륨 준비 완료 (AVAILABLE)"
      return 0
    fi
    echo "❌ OS 이미지 기반 볼륨 상태 비정상: $status (300초 타임아웃)"
    return 1
  }

  upload_cinder_os_image_volume_to_image() {
    local TS=$(date +%y%m%d%H%M)
    local IMG_NAME="304-osimg-$TS"
    if [[ -z "$CINDER_OS_IMAGE_VOLUME_ID" ]]; then
      echo "❌ OS 이미지 기반 볼륨 ID가 없습니다."
      return 1
    fi
    local resp
    resp=$(safe_curl "볼륨을 이미지로 업로드" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/$CINDER_OS_IMAGE_VOLUME_ID/image" -d '{
      "os-volume_upload_image": {
        "image_name": "'"$IMG_NAME"'",
        "disk_format": "raw",
        "container_format": "bare",
        "force": "false"
      }
    }') || return 1
    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local new_image_id
    new_image_id=$(echo "$resp" | $JQ_CMD -r '.data.imageId // .data.image.id // .data.osVolumeUploadImage.image_id // .data.id // empty' 2>/dev/null || echo "")
    if [[ -z "$new_image_id" || "$new_image_id" == "null" ]]; then
      new_image_id=$(echo "$resp" | $JQ_CMD -r '.. | objects | .image_id? // empty' 2>/dev/null | head -1)
    fi
    echo "→ 볼륨 → 이미지 업로드 결과:"
    echo "  - Return Code: $return_code"
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      if [[ -n "$new_image_id" && "$new_image_id" != "null" ]]; then
        echo "✅ 볼륨 이미지 업로드 요청 성공"
        CINDER_VOLUME_UPLOAD_IMAGE_ID="$new_image_id"
        CINDER_VOLUME_UPLOAD_IMAGE_NAME="$IMG_NAME"
        return 0
      fi
      local list_resp
      list_resp=$(safe_curl "이미지 목록 조회 (볼륨 업로드 이미지 확인)" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/images?size=2000&page=0") || return 1
      new_image_id=$(echo "$list_resp" | $JQ_CMD -r --arg n "$IMG_NAME" '.data[]? | select(.name == $n) | .id // empty' 2>/dev/null | head -1)
      if [[ -z "$new_image_id" ]]; then
        new_image_id=$(echo "$list_resp" | $JQ_CMD -r --arg n "$IMG_NAME" '.data.images[]? | select(.name == $n) | .id // empty' 2>/dev/null | head -1)
      fi
      if [[ -n "$new_image_id" && "$new_image_id" != "null" ]]; then
        CINDER_VOLUME_UPLOAD_IMAGE_ID="$new_image_id"
        CINDER_VOLUME_UPLOAD_IMAGE_NAME="$IMG_NAME"
        echo "✅ 볼륨 이미지 업로드 요청 성공 (이미지 목록에서 ID 확인)"
        return 0
      fi
      echo "❌ 볼륨 업로드 이미지 ID를 확인할 수 없습니다."
      echo "  응답: $resp"
      return 1
    fi
    echo "❌ 볼륨 이미지 업로드 실패 (returnCode: $return_code)"
    return 1
  }

  wait_cinder_volume_upload_image_active() {
    if [[ -z "$CINDER_VOLUME_UPLOAD_IMAGE_ID" ]]; then
      echo "❌ 볼륨 업로드 이미지 ID가 없습니다."
      return 1
    fi
    local max_attempts=120
    echo -n "⏳ 볼륨에서 생성한 이미지 ACTIVE 대기 (최대 600초)"
    local i resp st st_lc
    for i in $(seq 1 $max_attempts); do
      sleep 5
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/images/$CINDER_VOLUME_UPLOAD_IMAGE_ID" 2>/dev/null)
      st=$(echo "$resp" | $JQ_CMD -r '.data.image.status // .data.status // empty' 2>/dev/null || echo "")
      st_lc=$(printf '%s' "$st" | tr '[:upper:]' '[:lower:]')
      echo -n "."
      [[ "$st_lc" == "active" ]] && break
      if [[ "$st_lc" == "killed" || "$st_lc" == "deleted" ]]; then
        echo " [$st]"
        echo "❌ 이미지가 실패/삭제 상태입니다: $st"
        return 1
      fi
    done
    st_lc=$(printf '%s' "$st" | tr '[:upper:]' '[:lower:]')
    echo " [$st]"
    if [[ "$st_lc" == "active" ]]; then
      echo "→ 볼륨에서 생성한 이미지 준비 완료 (ACTIVE)"
      return 0
    fi
    echo "❌ 이미지 상태 비정상: $st (600초 타임아웃)"
    return 1
  }

  create_instance_from_volume_upload_image() {
    local TS=$(date +%y%m%d%H%M)
    local SRV_NAME="304-osimg-inst-$TS"
    if [[ -z "$CINDER_VOLUME_UPLOAD_IMAGE_ID" ]]; then
      echo "❌ 볼륨 업로드 이미지 ID가 없습니다."
      return 1
    fi
    local resp
    resp=$(safe_curl "볼륨 업로드 커스텀 이미지로 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$SRV_NAME"'",
        "description": "",
        "imageRef": "'"$CINDER_VOLUME_UPLOAD_IMAGE_ID"'",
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
            "uuid": "'"$CINDER_VOLUME_UPLOAD_IMAGE_ID"'",
            "bootIndex": 0
          }
        ],
        "userData": "",
        "osDcfDiskConfig": "AUTO",
        "configDrive": true,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {}
    }') || return 1
    local return_code
    return_code=$(safe_jq '.returnCode' "$resp")
    local server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    local server_name=$(safe_jq '.data.server.name' "$resp")
    echo "→ 볼륨 업로드 이미지 기반 인스턴스 생성 결과:"
    echo "  - Return Code: $return_code"
    echo "  - Server ID: $server_id"
    echo "  - Image ID: $CINDER_VOLUME_UPLOAD_IMAGE_ID"
    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      echo "✅ 인스턴스 생성 요청 성공"
      CINDER_INSTANCE_FROM_VOL_IMAGE_ID="$server_id"
      CINDER_INSTANCE_FROM_VOL_IMAGE_NAME="$server_name"
      return 0
    fi
    echo "❌ 인스턴스 생성 실패 (returnCode: $return_code)"
    return 1
  }

  wait_cinder_instance_from_vol_image_active() {
    if [[ -z "$CINDER_INSTANCE_FROM_VOL_IMAGE_ID" ]]; then
      echo "❌ 인스턴스 ID가 없습니다."
      return 1
    fi
    local max_attempts=60
    echo -n "⏳ 볼륨 업로드 이미지 인스턴스 ACTIVE 대기 (최대 300초)"
    local i resp status
    for i in $(seq 1 $max_attempts); do
      sleep 5
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$CINDER_INSTANCE_FROM_VOL_IMAGE_ID" 2>/dev/null)
      status=$(echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo "")
      echo -n "."
      [[ "$status" == "ACTIVE" ]] && break
    done
    echo " [$status]"
    if [[ "$status" == "ACTIVE" ]]; then
      echo "→ 볼륨 업로드 이미지 인스턴스 준비 완료 (ACTIVE)"
      return 0
    fi
    echo "❌ 인스턴스 상태 비정상: $status (300초 타임아웃)"
    return 1
  }

  # Cinder 리소스 생성 함수 순차 실행
  try_step "💾 [1] Cinder용 공유 가능 볼륨 타입 생성" create_cinder_shared_volume_type
  try_step "🖥️ [2] Cinder용 DHCP 인스턴스 1 생성" create_cinder_dhcp_instance1
  try_step "⏳ [3] Cinder 인스턴스 1 ACTIVE 대기" wait_cinder_instance1_active
  try_step "🖥️ [4] Cinder용 DHCP 인스턴스 2 생성" create_cinder_dhcp_instance2
  try_step "⏳ [5] Cinder 인스턴스 2 ACTIVE 대기" wait_cinder_instance2_active
  try_step "💾 [6] 공유 가능 볼륨 생성 (인스턴스 연결용)" create_shared_volume_for_instances
  try_step "⏳ [7] 공유 가능 볼륨 AVAILABLE 상태 대기" wait_shared_volume_available
  try_step "🔗 [8] 공유 가능 볼륨을 인스턴스 1에 연결" attach_shared_volume_to_instance1
  try_step "🔗 [9] 공유 가능 볼륨을 인스턴스 2에 연결" attach_shared_volume_to_instance2
  try_step "🖥️ [10] Cinder용 볼륨 스냅샷 인스턴스 생성" create_cinder_dhcp_instance
  try_step "⏳ [11] Cinder 볼륨 스냅샷 인스턴스 ACTIVE 대기" wait_cinder_instance_active
  try_step "💾 [11-1] Cinder 인스턴스용 볼륨 1 생성" create_volume1_for_cinder_instance
  try_step "⏳ [11-2] 볼륨 1 AVAILABLE 상태 대기" wait_volume1_available
  try_step "💾 [11-3] Cinder 인스턴스용 볼륨 2 생성" create_volume2_for_cinder_instance
  try_step "⏳ [11-4] 볼륨 2 AVAILABLE 상태 대기" wait_volume2_available
  try_step "🔗 [11-5] 볼륨 1을 Cinder 인스턴스에 연결" attach_volume1_to_cinder_instance
  try_step "🔗 [11-6] 볼륨 2를 Cinder 인스턴스에 연결" attach_volume2_to_cinder_instance
  try_step "📋 [12] Cinder 볼륨 스냅샷 인스턴스 상세조회" get_cinder_instance_details
  try_step "💾 [13] 볼륨 스냅샷용 인스턴스의 볼륨 스냅샷 생성" create_cinder_volume_snapshot
  try_step "⏳ [13-1] Cinder 볼륨 스냅샷 AVAILABLE 상태 대기" wait_cinder_volume_snapshot_available
  try_step "🖥️ [14] 볼륨 스냅샷으로부터 인스턴스 생성" create_instance_from_cinder_volume_snapshot
  try_step "⏳ [15] Cinder 볼륨 스냅샷 인스턴스 ACTIVE 대기" wait_cinder_vol_snap_instance_active
  try_step "💾 [16] Cinder용 볼륨 QoS 생성" create_cinder_volume_qos
  try_step "💾 [17] Cinder용 볼륨 QoS 메타데이터 추가" add_cinder_volume_qos_metadata
  try_step "💾 [18] Cinder용 QoS 볼륨 타입 생성" create_cinder_qos_volume_type
  try_step "🔗 [19] Cinder용 볼륨 타입과 QoS 연결" associate_cinder_volume_type_with_qos
  try_step "💾 [20] QoS specs 연동 볼륨 타입을 사용한 볼륨 생성" create_qos_volume
  try_step "⏳ [21] QoS 볼륨 AVAILABLE 상태 대기" wait_qos_volume_available
  try_step "🖥️ [22] QoS용 DHCP 인스턴스 생성" create_qos_dhcp_instance
  try_step "⏳ [23] QoS 인스턴스 ACTIVE 대기" wait_qos_instance_active
  try_step "🔗 [24] QoS 볼륨을 인스턴스에 연결" attach_qos_volume_to_instance
  try_step "💾 [25] 빈 볼륨 생성" create_cinder_empty_volume
  try_step "⏳ [26] 빈 볼륨 AVAILABLE 상태 대기" wait_cinder_empty_volume_available
  try_step "💾 [27] 빈 볼륨 스냅샷 생성" create_snapshot_from_cinder_empty_volume
  try_step "⏳ [28] 빈 볼륨 스냅샷 AVAILABLE 상태 대기" wait_cinder_empty_vol_snapshot_available
  try_step "💾 [29] 스냅샷으로 볼륨 생성" create_volume_from_cinder_empty_snapshot
  try_step "⏳ [30] 스냅샷으로 생성한 볼륨 AVAILABLE 대기" wait_cinder_volume_from_empty_snapshot_available
  try_step "💾 [31] OS 이미지 기반 볼륨 생성" create_cinder_os_image_based_volume
  try_step "⏳ [32] OS 이미지 기반 볼륨 AVAILABLE 대기" wait_cinder_os_image_volume_available
  try_step "🖼️ [33] 볼륨을 이미지로 업로드" upload_cinder_os_image_volume_to_image
  try_step "⏳ [34] 볼륨 업로드 이미지 ACTIVE 대기" wait_cinder_volume_upload_image_active
  try_step "🖥️ [35] 볼륨 업로드 이미지로 인스턴스 생성" create_instance_from_volume_upload_image
  try_step "⏳ [36] 볼륨 업로드 이미지 인스턴스 ACTIVE 대기" wait_cinder_instance_from_vol_image_active

  # 결과를 ids.env 파일에 저장
  echo "" >> "$IDS_FILE"
  echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Cinder resources created at $(date '+%Y-%m-%d %H:%M:%S') " >> "$IDS_FILE"
  cat >> "$IDS_FILE" <<EOF
export CINDER_QOS_ID=$CINDER_QOS_ID
export CINDER_QOS_NAME=$CINDER_QOS_NAME
export CINDER_QOS_VOLUME_TYPE_ID=$CINDER_QOS_VOLUME_TYPE_ID
export CINDER_QOS_VOLUME_TYPE_NAME=$CINDER_QOS_VOLUME_TYPE_NAME
export QOS_VOLUME_ID=$QOS_VOLUME_ID
export QOS_VOLUME_NAME=$QOS_VOLUME_NAME
export QOS_INSTANCE_ID=$QOS_INSTANCE_ID
export QOS_INSTANCE_NAME=$QOS_INSTANCE_NAME
export CINDER_VOLUME_TYPE_ID=$CINDER_VOLUME_TYPE_ID
export CINDER_VOLUME_TYPE_NAME=$CINDER_VOLUME_TYPE_NAME
export SHARED_VOLUME_FOR_INSTANCES_ID=$SHARED_VOLUME_FOR_INSTANCES_ID
export SHARED_VOLUME_FOR_INSTANCES_NAME=$SHARED_VOLUME_FOR_INSTANCES_NAME
export CINDER_INSTANCE_ID1=$CINDER_INSTANCE_ID1
export CINDER_INSTANCE_NAME1=$CINDER_INSTANCE_NAME1
export CINDER_INSTANCE_ID2=$CINDER_INSTANCE_ID2
export CINDER_INSTANCE_NAME2=$CINDER_INSTANCE_NAME2
export CINDER_INSTANCE_ID=$CINDER_INSTANCE_ID
export CINDER_INSTANCE_NAME=$CINDER_INSTANCE_NAME
export CINDER_VOLUME_ID=$CINDER_VOLUME_ID
export CINDER_VOLUME_SNAPSHOT_ID=$CINDER_VOLUME_SNAPSHOT_ID
export CINDER_VOL_SNAP_INSTANCE_ID=$CINDER_VOL_SNAP_INSTANCE_ID
export CINDER_VOL_SNAP_INSTANCE_NAME=$CINDER_VOL_SNAP_INSTANCE_NAME
export CINDER_VOLUME1_ID=$CINDER_VOLUME1_ID
export CINDER_VOLUME1_NAME=$CINDER_VOLUME1_NAME
export CINDER_VOLUME2_ID=$CINDER_VOLUME2_ID
export CINDER_VOLUME2_NAME=$CINDER_VOLUME2_NAME
export CINDER_EMPTY_VOLUME_ID=$CINDER_EMPTY_VOLUME_ID
export CINDER_EMPTY_VOLUME_NAME=$CINDER_EMPTY_VOLUME_NAME
export CINDER_EMPTY_VOL_SNAPSHOT_ID=$CINDER_EMPTY_VOL_SNAPSHOT_ID
export CINDER_EMPTY_VOL_SNAPSHOT_NAME=$CINDER_EMPTY_VOL_SNAPSHOT_NAME
export CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID=$CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID
export CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_NAME=$CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_NAME
export CINDER_OS_IMAGE_VOLUME_ID=$CINDER_OS_IMAGE_VOLUME_ID
export CINDER_OS_IMAGE_VOLUME_NAME=$CINDER_OS_IMAGE_VOLUME_NAME
export CINDER_VOLUME_UPLOAD_IMAGE_ID=$CINDER_VOLUME_UPLOAD_IMAGE_ID
export CINDER_VOLUME_UPLOAD_IMAGE_NAME=$CINDER_VOLUME_UPLOAD_IMAGE_NAME
export CINDER_INSTANCE_FROM_VOL_IMAGE_ID=$CINDER_INSTANCE_FROM_VOL_IMAGE_ID
export CINDER_INSTANCE_FROM_VOL_IMAGE_NAME=$CINDER_INSTANCE_FROM_VOL_IMAGE_NAME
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

