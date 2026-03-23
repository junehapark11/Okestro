#!/bin/bash
# Contrabass 3.0.4 Octavia (Load Balancer) 리소스 생성 스크립트
# - 이미지2를 사용하는 인스턴스 두 개 생성
# - 로드밸런서 생성 및 설정

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.contrabass.env"

# cb_common.sh 로드 (공통 함수 및 설정)
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi

create_octavia_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/cb_create_octavia_${TIMESTAMP}.log"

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
      source "$_ROOT/config/env.sh"
      # CURL_OPTS 업데이트 (인증 모드에 따라 적절한 헤더 추가)
      CURL_OPTS=(
        -ks
        -H "Content-Type: application/json"
        -H "X-Project-Id: $PROJECT_ID"
        -H "X-Provider-Id: $PROVIDER_ID"
      )
      # ACCESS_TOKEN이 있으면 Bearer 우선 (env 잔여 COOKIE_HEADER보다 우선)
      if [[ -n "$ACCESS_TOKEN" ]]; then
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
    source "$_ROOT/config/env.sh"
    export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID COOKIE_HEADER
    
    # 💡 STEP 3: 토큰 유효성 확인
    if [[ -n "$ACCESS_TOKEN" ]]; then
      echo "✅ Bearer(ACCESS_TOKEN)로 API 호출"
    elif [[ -n "$COOKIE_HEADER" ]]; then
      echo "✅ COOKIE_HEADER 모드: 토큰 발급 불필요"
    elif [[ -z "$ACCESS_TOKEN" || "$ACCESS_TOKEN" == "" ]]; then
      echo "❌ 토큰이 비어있음, 새로운 토큰 발급 시도..."
      if bash "$SCRIPT_DIR/cb_token_refresh.sh" issue; then
        source "$_ROOT/config/env.sh"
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
  OCTAVIA_INSTANCE1_NAME="304-lb1-$TS"      # 20자
  OCTAVIA_INSTANCE2_NAME="304-lb2-$TS"      # 20자
  LB_NAME="304-lb-$TS"                      # 17자
  
  # 대기 시간 설정 (초 단위)
  INSTANCE_WAIT_TIMEOUT=300  # 60회 × 5초 = 300초 (5분)
  max_attempts=60

  # [1] Octavia 인스턴스 1 생성 (DHCP)
  create_octavia_instance1() {
    local resp
    resp=$(safe_curl "Octavia 인스턴스 1 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$OCTAVIA_INSTANCE1_NAME"'",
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

    OCTAVIA_INSTANCE1_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp") || return 1
    echo "→ Octavia Instance 1 ID: $OCTAVIA_INSTANCE1_ID"
    OCTAVIA_INSTANCE1_ID="$OCTAVIA_INSTANCE1_ID"
    [[ -n "$OCTAVIA_INSTANCE1_ID" && "$OCTAVIA_INSTANCE1_ID" != "null" ]]
  }

  # [2] Octavia 인스턴스 1 ACTIVE 상태 대기
  wait_octavia_instance1_active() {
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / 5))  # 5초 간격
    echo -n "⏳ Octavia 인스턴스 1이 ACTIVE 상태가 될 때까지 대기 중... (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(safe_curl "인스턴스 1 상태 확인" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$OCTAVIA_INSTANCE1_ID" 2>/dev/null)
      status=$(safe_jq '.data.server.status' "$resp" 2>/dev/null || echo "")
      
      echo -n "."
      
      if [[ "$status" == "ACTIVE" ]]; then
        echo " [ACTIVE]"
        echo "✅ Octavia 인스턴스 1이 ACTIVE 상태가 되었습니다!"
        return 0
      elif [[ "$status" == "ERROR" ]]; then
        echo " [ERROR]"
        echo "❌ Octavia 인스턴스 1이 ERROR 상태입니다!"
        return 1
      fi
    done
    
    echo " [TIMEOUT]"
    echo "❌ Octavia 인스턴스 1이 ${INSTANCE_WAIT_TIMEOUT}초 내에 ACTIVE 상태가 되지 않았습니다!"
    return 1
  }

  # [3] Octavia 인스턴스 2 생성 (DHCP)
  create_octavia_instance2() {
    local resp
    resp=$(safe_curl "Octavia 인스턴스 2 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$OCTAVIA_INSTANCE2_NAME"'",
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

    OCTAVIA_INSTANCE2_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp") || return 1
    echo "→ Octavia Instance 2 ID: $OCTAVIA_INSTANCE2_ID"
    OCTAVIA_INSTANCE2_ID="$OCTAVIA_INSTANCE2_ID"
    [[ -n "$OCTAVIA_INSTANCE2_ID" && "$OCTAVIA_INSTANCE2_ID" != "null" ]]
  }

  # [4] Octavia 인스턴스 2 ACTIVE 상태 대기
  wait_octavia_instance2_active() {
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / 5))  # 5초 간격
    echo -n "⏳ Octavia 인스턴스 2가 ACTIVE 상태가 될 때까지 대기 중... (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(safe_curl "인스턴스 2 상태 확인" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$OCTAVIA_INSTANCE2_ID" 2>/dev/null)
      status=$(safe_jq '.data.server.status' "$resp" 2>/dev/null || echo "")
      
      echo -n "."
      
      if [[ "$status" == "ACTIVE" ]]; then
        echo " [ACTIVE]"
        echo "✅ Octavia 인스턴스 2가 ACTIVE 상태가 되었습니다!"
        return 0
      elif [[ "$status" == "ERROR" ]]; then
        echo " [ERROR]"
        echo "❌ Octavia 인스턴스 2가 ERROR 상태입니다!"
        return 1
      fi
    done
    
    echo " [TIMEOUT]"
    echo "❌ Octavia 인스턴스 2가 ${INSTANCE_WAIT_TIMEOUT}초 내에 ACTIVE 상태가 되지 않았습니다!"
    return 1
  }

  # [5] 인스턴스 메타데이터 조회
  get_octavia_instance_ips() {
    echo "🔍 Octavia 인스턴스 IP 주소 및 메타데이터 조회 중..."
    
    # 인스턴스 1 상세 조회
    local resp1=$(safe_curl "인스턴스 1 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$OCTAVIA_INSTANCE1_ID")
    
    # IP 주소
    OCTAVIA_INSTANCE1_IP=$(safe_jq '.data.server.network.addresses[0].addr' "$resp1")
    
    # Availability Zone 조회 (인스턴스 1에서 추출)
    OCTAVIA_AVAILABILITY_ZONE=$(safe_jq '.data.server.osExtAzAvailabilityZone' "$resp1")
    
    # Hypervisor Hostname 조회 (인스턴스 1에서 추출)
    OCTAVIA_HYPERVISOR_HOSTNAME=$(safe_jq '.data.server.osExtSrvAttrHost' "$resp1")
    
    # 인스턴스 2 IP 조회
    local resp2=$(safe_curl "인스턴스 2 IP 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$OCTAVIA_INSTANCE2_ID")
    OCTAVIA_INSTANCE2_IP=$(safe_jq '.data.server.network.addresses[0].addr' "$resp2")
    
    echo "→ 인스턴스 1 IP: $OCTAVIA_INSTANCE1_IP"
    echo "→ 인스턴스 2 IP: $OCTAVIA_INSTANCE2_IP"
    echo "→ Availability Zone: $OCTAVIA_AVAILABILITY_ZONE"
    echo "→ Hypervisor Hostname: $OCTAVIA_HYPERVISOR_HOSTNAME"
    
    # Fallback: 환경변수에서 기본값 사용 (API 조회 실패 시)
    if [[ -z "$OCTAVIA_AVAILABILITY_ZONE" || "$OCTAVIA_AVAILABILITY_ZONE" == "null" ]]; then
      OCTAVIA_AVAILABILITY_ZONE="${AVAILABILITY_ZONE:-nova01}"
      echo "⚠️ Availability Zone을 API에서 조회하지 못해 기본값 사용: $OCTAVIA_AVAILABILITY_ZONE"
    fi
    
    if [[ -z "$OCTAVIA_HYPERVISOR_HOSTNAME" || "$OCTAVIA_HYPERVISOR_HOSTNAME" == "null" ]]; then
      OCTAVIA_HYPERVISOR_HOSTNAME="${HYPERVISOR_HOSTNAME:-rack4-6-con2}"
      echo "⚠️ Hypervisor Hostname을 API에서 조회하지 못해 기본값 사용: $OCTAVIA_HYPERVISOR_HOSTNAME"
    fi
    
    [[ -n "$OCTAVIA_INSTANCE1_IP" && "$OCTAVIA_INSTANCE1_IP" != "null" ]] && \
    [[ -n "$OCTAVIA_INSTANCE2_IP" && "$OCTAVIA_INSTANCE2_IP" != "null" ]]
  }

  # [6] 로드밸런서 생성
  create_load_balancer() {
    local resp
    local TS=$(date +%y%m%d%H%M)
    local LISTENER_NAME="304-lb-listener-$TS"
    local POOL_NAME="304-lb-pool-$TS"
    local HEALTH_MONITOR_NAME="304-lb-health-$TS"
    
    resp=$(safe_curl "로드밸런서 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/load-balancer/loadbalancers" -d '{
      "loadBalancerCreateRequest": {
        "loadbalancer": {
          "name": "'"$LB_NAME"'",
          "description": "",
          "adminStateUp": true,
          "vipSubnetId": "'"$DHCP_SUBNET_ID"'",
          "vipNetworkId": "'"$DHCP_NETWORK_ID"'",
          "projectId": "'"$PROJECT_ID"'",
          "tags": ["threshold:true"]
        }
      },
      "listenerCreateRequest": {
        "listener": {
          "name": "'"$LISTENER_NAME"'",
          "description": "",
          "protocol": "HTTP",
          "adminStateUp": true,
          "protocolPort": 80,
          "connectionLimit": -1,
          "timeoutClientData": 50000,
          "timeoutTcpInspect": 0,
          "timeoutMemberConnect": 5000,
          "timeoutMemberData": 50000,
          "allowedCidrs": []
        }
      },
      "poolCreateRequest": {
        "pool": {
          "name": "'"$POOL_NAME"'",
          "lbAlgorithm": "ROUND_ROBIN",
          "protocol": "HTTP",
          "description": "",
          "adminStateUp": true,
          "tlsEnabled": false,
          "tlsCiphers": ""
        }
      },
      "poolMemberCreateRequest": {
        "members": [
          {
            "name": "lb1-member",
            "weight": 1,
            "adminStateUp": true,
            "address": "'"$OCTAVIA_INSTANCE1_IP"'",
            "protocolPort": "80",
            "backup": true,
            "instanceId": "'"$OCTAVIA_INSTANCE1_ID"'"
          },
          {
            "name": "lb2-member",
            "weight": 1,
            "adminStateUp": true,
            "address": "'"$OCTAVIA_INSTANCE2_IP"'",
            "protocolPort": "80",
            "backup": true,
            "instanceId": "'"$OCTAVIA_INSTANCE2_ID"'"
          }
        ]
      },
      "healthMonitorCreateRequest": {
        "healthMonitor": {
          "name": "'"$HEALTH_MONITOR_NAME"'",
          "type": "HTTP",
          "adminStateUp": true,
          "maxRetries": 3,
          "maxRetriesDown": 3,
          "delay": 5,
          "timeout": 5
        }
      },
      "createPoolMemberInstance": {
        "server": {
          "name": "'"$OCTAVIA_INSTANCE1_NAME"'",
          "description": "",
          "availabilityZone": "'"$OCTAVIA_AVAILABILITY_ZONE"'",
          "hypervisorHostname": "'"$OCTAVIA_HYPERVISOR_HOSTNAME"'",
          "flavorRef": "'"$FLAVOR_ID"'",
          "networks": [{"uuid": "'"$DHCP_NETWORK_ID"'"}],
          "securityGroups": [{"name": "'"$SECURITY_GROUP_NAME"'"}],
          "userData": "IyEvYmluL2Jhc2gKZWNobyAicm9vdDpjbG91ZDEyMzQiIHwgY2hwYXNzd2Q=",
          "osDcfDiskConfig": "AUTO",
          "configDrive": "True",
          "tags": [],
          "imageRef": "'"$IMAGE_ID"'",
          "blockDeviceMappingV2": []
        },
        "sourceId": "'"$OCTAVIA_INSTANCE1_ID"'"
      },
      "createPoolMemberVolume": [],
      "scalePolicy": {
        "scaleIn": {
          "durationMinutes": 2,
          "avgCpuUsage": 30,
          "instanceCount": 2
        },
        "scaleOut": {
          "durationMinutes": 2,
          "avgCpuUsage": 50,
          "instanceCount": 5
        }
      }
    }') || return 1

    # 디버깅: API 응답 출력
    echo "🔍 로드밸런서 생성 API 응답:"
    echo "$resp" | $JQ_CMD '.' 2>/dev/null || echo "$resp"
    echo ""

    LOAD_BALANCER_ID=$(safe_jq '.data.loadbalancer.id // .data.id // .loadbalancer.id // .id' "$resp") || return 1
    echo "→ Load Balancer ID: $LOAD_BALANCER_ID"
    LOAD_BALANCER_ID="$LOAD_BALANCER_ID"
    [[ -n "$LOAD_BALANCER_ID" && "$LOAD_BALANCER_ID" != "null" ]]
  }

  # ============================================================================
  # 실행 단계
  # ============================================================================

  echo "🚀 [Octavia] 리소스 생성 시작"
  echo "📅 생성 시간: $(date '+%Y-%m-%d %H:%M:%S')"
  echo ""

  try_step "📦 [1] Octavia 인스턴스 1 생성 (DHCP)" create_octavia_instance1
  try_step "⏳ [2] Octavia 인스턴스 1 ACTIVE 대기" wait_octavia_instance1_active
  try_step "📦 [3] Octavia 인스턴스 2 생성 (DHCP)" create_octavia_instance2
  try_step "⏳ [4] Octavia 인스턴스 2 ACTIVE 대기" wait_octavia_instance2_active
  try_step "🔍 [5] 인스턴스 IP 주소 조회" get_octavia_instance_ips
  try_step "⚖️ [6] 로드밸런서 생성" create_load_balancer

  # ============================================================================
  # 결과 저장
  # ============================================================================

  echo "📝 ids.env 파일에 리소스 ID 저장 중..."
  
  # 변수 값 확인 및 디버깅
  echo "🔍 저장 전 변수 값 확인:"
  echo "  LOAD_BALANCER_ID: '$LOAD_BALANCER_ID'"
  echo "  LB_NAME: '$LB_NAME'"
  echo "  OCTAVIA_INSTANCE1_ID: '$OCTAVIA_INSTANCE1_ID'"
  echo "  OCTAVIA_INSTANCE2_ID: '$OCTAVIA_INSTANCE2_ID'"
  
  echo "" >> "$IDS_FILE"
  echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Octavia resources created at $(date '+%Y-%m-%d %H:%M:%S')" >> "$IDS_FILE"
  echo "export OCTAVIA_INSTANCE1_ID=$OCTAVIA_INSTANCE1_ID" >> "$IDS_FILE"
  echo "export OCTAVIA_INSTANCE1_NAME=$OCTAVIA_INSTANCE1_NAME" >> "$IDS_FILE"
  echo "export OCTAVIA_INSTANCE2_ID=$OCTAVIA_INSTANCE2_ID" >> "$IDS_FILE"
  echo "export OCTAVIA_INSTANCE2_NAME=$OCTAVIA_INSTANCE2_NAME" >> "$IDS_FILE"
  echo "export LOAD_BALANCER_ID=$LOAD_BALANCER_ID" >> "$IDS_FILE"
  echo "export LB_NAME=$LB_NAME" >> "$IDS_FILE"
  echo "export OCTAVIA_INSTANCE1_IP=$OCTAVIA_INSTANCE1_IP" >> "$IDS_FILE"
  echo "export OCTAVIA_INSTANCE2_IP=$OCTAVIA_INSTANCE2_IP" >> "$IDS_FILE"

  # ============================================================================
  # 최종 결과 출력
  # ============================================================================

  exec >&3 3>&-

  local script_end_time=$(date +%s)
  local duration=$((script_end_time - script_start_time))

  echo ""
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "  🎯 OCTAVIA 리소스 생성 완료"
  echo ""
  echo "  📊 실행 결과:"
  echo "    ✅ 성공: $success/$total"
  echo "    ❌ 실패: $fail/$total"
  echo "  ⏱️  총 소요 시간: ${duration}초"
  echo ""
  echo "  📋 생성된 리소스:"
  echo "    🖥️  Octavia 인스턴스 1: $OCTAVIA_INSTANCE1_NAME ($OCTAVIA_INSTANCE1_ID)"
  echo "    🖥️  Octavia 인스턴스 2: $OCTAVIA_INSTANCE2_NAME ($OCTAVIA_INSTANCE2_ID)"
  echo "    ⚖️  로드밸런서: $LB_NAME ($LOAD_BALANCER_ID)"
  echo "    🌐 백엔드 IP: $OCTAVIA_INSTANCE1_IP, $OCTAVIA_INSTANCE2_IP"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

  if [[ $fail -gt 0 ]]; then
    echo ""
    echo "❌ 실패한 단계들:"
    for step in "${failed_steps[@]}"; do
      echo "   • $step"
    done
    echo ""
    echo "Press Enter to continue..."
    read -r
    return 1
  else
    echo ""
    echo "🎉 모든 Octavia 리소스가 성공적으로 생성되었습니다!"
    echo ""
    echo "Press Enter to continue..."
    read -r
    return 0
  fi
}