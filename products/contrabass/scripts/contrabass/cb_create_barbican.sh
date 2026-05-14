#!/bin/bash
# Contrabass 3.0.4 Barbican SSL 인증서 업로드 스크립트
# - GitHub에서 server.pfx 파일 다운로드
# - SSL 인증서를 Barbican에 업로드

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.contrabass.env"

# cb_step_emit_summary «시나리오»
CB_CREATE_TITLE_BARBICAN="Barbican SSL 인증서 업로드"

# cb_common.sh 로드 (공통 함수 및 설정)
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$SCRIPT_DIR/cb_create_common.sh"

create_barbican_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_barbican_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  exec 3>&1
  cb_step_log_redirect_tee "$LOG_FILE"

  local total=0 success=0 fail=0
  local -a failed_steps=()

  # 로컬 인증서 파일 경로 (config/certs/에서 공통 관리)
  local CERT_FILE="$_ROOT/config/certs/server.pfx"

  # 인스턴스 이름 및 설정
  TS=$(date +%y%m%d%H%M)    # 10자리로 단축 (년도 2자리, 초 제거)
  BARBICAN_INSTANCE1_NAME="304-barbican1-$TS"      # 20자
  BARBICAN_INSTANCE2_NAME="304-barbican2-$TS"      # 20자
  BARBICAN_LB_NAME="304-barbican-lb-$TS"           # 로드밸런서 이름
  
  # 대기 시간 설정 (초 단위)
  INSTANCE_WAIT_TIMEOUT=300  # 60회 × 5초 = 300초 (5분)
  max_attempts=60

  source "$SCRIPT_DIR/cb_try_step.inc.sh"

  cb_resolve_volume_type_from_precondition

  # ─────────────────────────────────────────────────────────────
  # 1. 로컬 인증서 파일 확인
  # ─────────────────────────────────────────────────────────────
  check_local_certificate() {
    echo "📋 로컬 인증서 파일 확인 중..."
    echo "   파일 경로: $CERT_FILE"
    
    # 파일 존재 확인
    if [[ ! -f "$CERT_FILE" ]]; then
      echo "❌ 인증서 파일이 존재하지 않습니다: $CERT_FILE"
      echo "   config/certs/ 디렉토리에 server.pfx 파일을 배치해주세요."
      return 1
    fi
    
    # 파일 크기 확인
    local file_size
    file_size=$(stat -f%z "$CERT_FILE" 2>/dev/null || stat -c%s "$CERT_FILE" 2>/dev/null || echo "0")
    
    if [[ $file_size -eq 0 ]]; then
      echo "❌ 인증서 파일이 비어있습니다: $CERT_FILE"
      return 1
    fi
    
    echo "✅ 인증서 파일 확인 완료 (크기: ${file_size} bytes)"
    return 0
  }

  # ─────────────────────────────────────────────────────────────
  # 2. SSL 인증서 업로드 (Barbican)
  # ─────────────────────────────────────────────────────────────
  upload_ssl_certificate() {
    local TS=$(date +%Y%m%d%H%M%S)
    local SECRET_NAME="ssl-cert-${TS}"
    
    # 현재 시간 + 1년 계산 (ISO 8601 형식)
    local expiration_date
    if [[ "$(uname)" == "Darwin" ]]; then
      # macOS
      expiration_date=$(date -v+1y -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date -u -d "+1 year" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null)
    else
      # Linux
      expiration_date=$(date -u -d "+1 year" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date -v+1y -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null)
    fi
    
    echo "📤 SSL 인증서 업로드 중..."
    echo "   Secret Name: $SECRET_NAME"
    echo "   File: $CERT_FILE"
    echo "   Expiration: $expiration_date"
    
    # 파일 존재 확인
    if [[ ! -f "$CERT_FILE" ]]; then
      echo "❌ 인증서 파일이 존재하지 않습니다: $CERT_FILE"
      return 1
    fi
    
    # multipart/form-data로 API 호출
    local resp
    local curl_cmd="${CURL_PATH:-curl}"
    
    # multipart/form-data용 curl 옵션 구성 (Content-Type 제외)
    # CURL_OPTS에서 Content-Type 헤더를 제외한 나머지만 사용
    local multipart_opts=(
      -X POST
      -ks
      -H "X-Project-Id: $PROJECT_ID"
      -H "X-Provider-Id: $PROVIDER_ID"
    )
    
    # 인증 헤더 추가 (Bearer 우선)
    if [[ -n "$ACCESS_TOKEN" ]]; then
      multipart_opts+=(-H "Authorization: Bearer $ACCESS_TOKEN")
    elif [[ -n "$AUTH_COOKIE" ]]; then
      multipart_opts+=(-H "Cookie: $AUTH_COOKIE")
    fi
    
    # multipart/form-data 필드 추가 (curl이 자동으로 Content-Type 설정)
    multipart_opts+=(
      -F "file=@$CERT_FILE"
      -F "name=$SECRET_NAME"
      -F "expiration=$expiration_date"
    )
    
    resp=$($curl_cmd "${multipart_opts[@]}" "$DOMAIN/key-manager/secret/file" 2>&1)
    
    if [[ $? -ne 0 ]]; then
      echo "❌ API 호출 실패"
      echo "   응답: $resp"
      return 1
    fi
    
    # 응답 확인
    local return_code
    return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)
    
    if [[ "$return_code" == "200" || "$return_code" == "COMMON_OK" ]]; then
      # secretRef에서 UUID 추출
      local secret_ref
      secret_ref=$(echo "$resp" | $JQ_CMD -r '.data.secretRef // empty' 2>/dev/null)
      
      if [[ -n "$secret_ref" && "$secret_ref" != "null" ]]; then
        # secretRef에서 UUID 추출 (예: https://10.255.40.10:19311/v1/secrets/8376c690-1610-4c23-9497-dc5b66ea5eec)
        local secret_id
        secret_id=$(echo "$secret_ref" | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1)
        
        if [[ -n "$secret_id" ]]; then
          BARBICAN_SECRET_ID="$secret_id"
          BARBICAN_SECRET_REF="$secret_ref"
          BARBICAN_SECRET_NAME="$SECRET_NAME"
          
          echo "✅ SSL 인증서 업로드 성공"
          echo "   Secret ID: $BARBICAN_SECRET_ID"
          echo "   Secret Ref: $BARBICAN_SECRET_REF"
          echo "   Secret Name: $BARBICAN_SECRET_NAME"
          return 0
        else
          echo "⚠️ Secret ID 추출 실패, secretRef 저장: $secret_ref"
          BARBICAN_SECRET_REF="$secret_ref"
          BARBICAN_SECRET_NAME="$SECRET_NAME"
          return 0
        fi
      else
        echo "⚠️ secretRef가 응답에 없습니다"
        echo "   응답: $resp" | $JQ_CMD '.' 2>/dev/null || echo "$resp"
        return 1
      fi
    else
      echo "❌ SSL 인증서 업로드 실패"
      echo "   Return Code: $return_code"
      echo "   응답: $resp" | $JQ_CMD '.' 2>/dev/null || echo "$resp"
      return 1
    fi
  }

  # ─────────────────────────────────────────────────────────────
  # 3. Barbican 인스턴스 1 생성 (DHCP)
  # ─────────────────────────────────────────────────────────────
  create_barbican_instance1() {
    local resp
    resp=$(safe_curl "Barbican 인스턴스 1 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$BARBICAN_INSTANCE1_NAME"'",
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
        "userData": "",
        "osDcfDiskConfig": "AUTO",
        "configDrive": false,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {}
    }') || return 1

    BARBICAN_INSTANCE1_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp") || return 1
    echo "→ Barbican Instance 1 ID: $BARBICAN_INSTANCE1_ID"
    BARBICAN_INSTANCE1_ID="$BARBICAN_INSTANCE1_ID"
    [[ -n "$BARBICAN_INSTANCE1_ID" && "$BARBICAN_INSTANCE1_ID" != "null" ]]
  }

  # ─────────────────────────────────────────────────────────────
  # 4. Barbican 인스턴스 1 ACTIVE 상태 대기
  # ─────────────────────────────────────────────────────────────
  wait_barbican_instance1_active() {
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / 5))  # 5초 간격
    echo -n "⏳ Barbican 인스턴스 1이 ACTIVE 상태가 될 때까지 대기 중... (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(safe_curl "인스턴스 1 상태 확인" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$BARBICAN_INSTANCE1_ID" 2>/dev/null)
      status=$(safe_jq '.data.server.status' "$resp" 2>/dev/null || echo "")
      
      echo -n "."
      
      if [[ "$status" == "ACTIVE" ]]; then
        echo " [ACTIVE]"
        echo "✅ Barbican 인스턴스 1이 ACTIVE 상태가 되었습니다!"
        return 0
      elif [[ "$status" == "ERROR" ]]; then
        echo " [ERROR]"
        echo "❌ Barbican 인스턴스 1이 ERROR 상태입니다!"
        return 1
      fi
    done
    
    echo " [TIMEOUT]"
    echo "❌ Barbican 인스턴스 1이 ${INSTANCE_WAIT_TIMEOUT}초 내에 ACTIVE 상태가 되지 않았습니다!"
    return 1
  }

  # ─────────────────────────────────────────────────────────────
  # 5. Barbican 인스턴스 2 생성 (DHCP)
  # ─────────────────────────────────────────────────────────────
  create_barbican_instance2() {
    local resp
    resp=$(safe_curl "Barbican 인스턴스 2 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$BARBICAN_INSTANCE2_NAME"'",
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
        "userData": "",
        "osDcfDiskConfig": "AUTO",
        "configDrive": false,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {}
    }') || return 1

    BARBICAN_INSTANCE2_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp") || return 1
    echo "→ Barbican Instance 2 ID: $BARBICAN_INSTANCE2_ID"
    BARBICAN_INSTANCE2_ID="$BARBICAN_INSTANCE2_ID"
    [[ -n "$BARBICAN_INSTANCE2_ID" && "$BARBICAN_INSTANCE2_ID" != "null" ]]
  }

  # ─────────────────────────────────────────────────────────────
  # 6. Barbican 인스턴스 2 ACTIVE 상태 대기
  # ─────────────────────────────────────────────────────────────
  wait_barbican_instance2_active() {
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / 5))  # 5초 간격
    echo -n "⏳ Barbican 인스턴스 2가 ACTIVE 상태가 될 때까지 대기 중... (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(safe_curl "인스턴스 2 상태 확인" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$BARBICAN_INSTANCE2_ID" 2>/dev/null)
      status=$(safe_jq '.data.server.status' "$resp" 2>/dev/null || echo "")
      
      echo -n "."
      
      if [[ "$status" == "ACTIVE" ]]; then
        echo " [ACTIVE]"
        echo "✅ Barbican 인스턴스 2가 ACTIVE 상태가 되었습니다!"
        return 0
      elif [[ "$status" == "ERROR" ]]; then
        echo " [ERROR]"
        echo "❌ Barbican 인스턴스 2가 ERROR 상태입니다!"
        return 1
      fi
    done
    
    echo " [TIMEOUT]"
    echo "❌ Barbican 인스턴스 2가 ${INSTANCE_WAIT_TIMEOUT}초 내에 ACTIVE 상태가 되지 않았습니다!"
    return 1
  }

  # ─────────────────────────────────────────────────────────────
  # 7. 인스턴스 메타데이터 조회
  # ─────────────────────────────────────────────────────────────
  get_barbican_instance_ips() {
    echo "🔍 Barbican 인스턴스 IP 주소 및 메타데이터 조회 중..."
    
    # 인스턴스 1 상세 조회
    local resp1=$(safe_curl "인스턴스 1 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$BARBICAN_INSTANCE1_ID")
    
    # IP 주소
    BARBICAN_INSTANCE1_IP=$(safe_jq '.data.server.network.addresses[0].addr' "$resp1")
    
    # 인스턴스 2 IP 조회
    local resp2=$(safe_curl "인스턴스 2 IP 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$BARBICAN_INSTANCE2_ID")
    BARBICAN_INSTANCE2_IP=$(safe_jq '.data.server.network.addresses[0].addr' "$resp2")
    
    echo "→ 인스턴스 1 IP: $BARBICAN_INSTANCE1_IP"
    echo "→ 인스턴스 2 IP: $BARBICAN_INSTANCE2_IP"
    
    [[ -n "$BARBICAN_INSTANCE1_IP" && "$BARBICAN_INSTANCE1_IP" != "null" ]] && \
    [[ -n "$BARBICAN_INSTANCE2_IP" && "$BARBICAN_INSTANCE2_IP" != "null" ]]
  }

  # ─────────────────────────────────────────────────────────────
  # 8. SSL 인증서를 사용한 로드밸런서 생성 (TERMINATED_HTTPS)
  # ─────────────────────────────────────────────────────────────
  create_barbican_load_balancer() {
    local resp
    local TS=$(date +%y%m%d%H%M)
    local LISTENER_NAME="304-barbican-listener-$TS"
    local POOL_NAME="304-barbican-pool-$TS"
    local HEALTH_MONITOR_NAME="304-barbican-health-$TS"
    
    # SSL 인증서 Secret Ref 확인
    if [[ -z "$BARBICAN_SECRET_REF" || "$BARBICAN_SECRET_REF" == "null" ]]; then
      echo "❌ SSL 인증서 Secret Ref가 없습니다. 먼저 SSL 인증서를 업로드해야 합니다."
      return 1
    fi
    
    echo "⚖️ SSL 인증서를 사용한 로드밸런서 생성 중..."
    echo "   Load Balancer Name: $BARBICAN_LB_NAME"
    echo "   SSL Secret Ref: $BARBICAN_SECRET_REF"
    echo "   Instance 1 IP: $BARBICAN_INSTANCE1_IP"
    echo "   Instance 2 IP: $BARBICAN_INSTANCE2_IP"
    
    resp=$(safe_curl "SSL 로드밸런서 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/load-balancer/loadbalancers" -d '{
      "loadBalancerCreateRequest": {
        "loadbalancer": {
          "name": "'"$BARBICAN_LB_NAME"'",
          "description": "",
          "adminStateUp": true,
          "vipSubnetId": "'"$DHCP_SUBNET_ID"'",
          "vipNetworkId": "'"$DHCP_NETWORK_ID"'",
          "projectId": "'"$PROJECT_ID"'"
        }
      },
      "listenerCreateRequest": {
        "listener": {
          "name": "'"$LISTENER_NAME"'",
          "description": "",
          "protocol": "TERMINATED_HTTPS",
          "adminStateUp": true,
          "protocolPort": 443,
          "connectionLimit": -1,
          "timeoutClientData": 50000,
          "timeoutTcpInspect": 0,
          "timeoutMemberConnect": 5000,
          "timeoutMemberData": 50000,
          "allowedCidrs": [],
          "insertHeaders": {
            "X-Forwarded-For": "false",
            "X-Forwarded-Port": "false",
            "X-Forwarded-Proto": "false"
          },
          "defaultTlsContainerRef": "'"$BARBICAN_SECRET_REF"'",
          "tlsCiphers": ""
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
            "name": "barbican-member1",
            "weight": 1,
            "adminStateUp": true,
            "address": "'"$BARBICAN_INSTANCE1_IP"'",
            "protocolPort": "80",
            "backup": false,
            "instanceId": "'"$BARBICAN_INSTANCE1_ID"'"
          },
          {
            "name": "barbican-member2",
            "weight": 1,
            "adminStateUp": true,
            "address": "'"$BARBICAN_INSTANCE2_IP"'",
            "protocolPort": "80",
            "backup": false,
            "instanceId": "'"$BARBICAN_INSTANCE2_ID"'"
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
      }
    }') || return 1

    # 디버깅: API 응답 출력
    echo "🔍 로드밸런서 생성 API 응답:"
    echo "$resp" | $JQ_CMD '.' 2>/dev/null || echo "$resp"
    echo ""

    BARBICAN_LOAD_BALANCER_ID=$(safe_jq '.data.loadbalancer.id // .data.id // .loadbalancer.id // .id' "$resp") || return 1
    echo "→ Barbican Load Balancer ID: $BARBICAN_LOAD_BALANCER_ID"
    BARBICAN_LOAD_BALANCER_ID="$BARBICAN_LOAD_BALANCER_ID"
    [[ -n "$BARBICAN_LOAD_BALANCER_ID" && "$BARBICAN_LOAD_BALANCER_ID" != "null" ]]
  }

  # ============================================================================
  # 실행 단계
  # ============================================================================

  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Barbican 리소스 생성 실행 중 — cb_create_barbican.sh"
  echo "🚀 [Barbican] SSL 인증서 업로드 및 인스턴스 생성 시작"
  echo "📅 생성 시간: $(date '+%Y-%m-%d %H:%M:%S')"
  echo ""

  try_step "📋 [1] 로컬 인증서 파일 확인" check_local_certificate
  try_step "📤 [2] SSL 인증서 업로드 (Barbican)" upload_ssl_certificate
  try_step "📦 [3] Barbican 인스턴스 1 생성 (DHCP)" create_barbican_instance1
  try_step "⏳ [4] Barbican 인스턴스 1 ACTIVE 대기" wait_barbican_instance1_active
  try_step "📦 [5] Barbican 인스턴스 2 생성 (DHCP)" create_barbican_instance2
  try_step "⏳ [6] Barbican 인스턴스 2 ACTIVE 대기" wait_barbican_instance2_active
  try_step "🔍 [7] 인스턴스 IP 주소 조회" get_barbican_instance_ips
  try_step "⚖️ [8] SSL 로드밸런서 생성 (TERMINATED_HTTPS)" create_barbican_load_balancer

  # ============================================================================
  # 결과 저장
  # ============================================================================

  echo "📝 ids.env 파일에 리소스 ID 저장 중..."
  
  if [[ -n "$BARBICAN_SECRET_ID" ]]; then
    echo "export BARBICAN_SECRET_ID=\"$BARBICAN_SECRET_ID\"" >> "$IDS_FILE"
    echo "✅ BARBICAN_SECRET_ID 저장 완료: $BARBICAN_SECRET_ID"
  fi
  
  if [[ -n "$BARBICAN_SECRET_REF" ]]; then
    echo "export BARBICAN_SECRET_REF=\"$BARBICAN_SECRET_REF\"" >> "$IDS_FILE"
    echo "✅ BARBICAN_SECRET_REF 저장 완료: $BARBICAN_SECRET_REF"
  fi
  
  if [[ -n "$BARBICAN_SECRET_NAME" ]]; then
    echo "export BARBICAN_SECRET_NAME=\"$BARBICAN_SECRET_NAME\"" >> "$IDS_FILE"
    echo "✅ BARBICAN_SECRET_NAME 저장 완료: $BARBICAN_SECRET_NAME"
  fi
  
  if [[ -n "$BARBICAN_INSTANCE1_ID" ]]; then
    echo "export BARBICAN_INSTANCE1_ID=\"$BARBICAN_INSTANCE1_ID\"" >> "$IDS_FILE"
    echo "export BARBICAN_INSTANCE1_NAME=\"$BARBICAN_INSTANCE1_NAME\"" >> "$IDS_FILE"
    echo "✅ BARBICAN_INSTANCE1_ID 저장 완료: $BARBICAN_INSTANCE1_ID"
  fi
  
  if [[ -n "$BARBICAN_INSTANCE2_ID" ]]; then
    echo "export BARBICAN_INSTANCE2_ID=\"$BARBICAN_INSTANCE2_ID\"" >> "$IDS_FILE"
    echo "export BARBICAN_INSTANCE2_NAME=\"$BARBICAN_INSTANCE2_NAME\"" >> "$IDS_FILE"
    echo "✅ BARBICAN_INSTANCE2_ID 저장 완료: $BARBICAN_INSTANCE2_ID"
  fi
  
  if [[ -n "$BARBICAN_INSTANCE1_IP" ]]; then
    echo "export BARBICAN_INSTANCE1_IP=\"$BARBICAN_INSTANCE1_IP\"" >> "$IDS_FILE"
    echo "✅ BARBICAN_INSTANCE1_IP 저장 완료: $BARBICAN_INSTANCE1_IP"
  fi
  
  if [[ -n "$BARBICAN_INSTANCE2_IP" ]]; then
    echo "export BARBICAN_INSTANCE2_IP=\"$BARBICAN_INSTANCE2_IP\"" >> "$IDS_FILE"
    echo "✅ BARBICAN_INSTANCE2_IP 저장 완료: $BARBICAN_INSTANCE2_IP"
  fi
  
  if [[ -n "$BARBICAN_LOAD_BALANCER_ID" ]]; then
    echo "export BARBICAN_LOAD_BALANCER_ID=\"$BARBICAN_LOAD_BALANCER_ID\"" >> "$IDS_FILE"
    echo "export BARBICAN_LB_NAME=\"$BARBICAN_LB_NAME\"" >> "$IDS_FILE"
    echo "✅ BARBICAN_LOAD_BALANCER_ID 저장 완료: $BARBICAN_LOAD_BALANCER_ID"
  fi

  # ============================================================================
  # 결과 요약
  # ============================================================================

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_BARBICAN" "$total" "$success" "$fail" "${failed_steps[@]}"

  exec 1>&3 3>&-
  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" != "1" ]] || [[ "${CB_BATCH_FINAL_STEP:-}" == "1" ]]; then
    read -rp "계속하려면 Enter를 누르세요... " _
  fi

  if [[ $fail -eq 0 ]]; then
    return 0
  else
    return 1
  fi
}
