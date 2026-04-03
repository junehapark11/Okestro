#!/bin/bash
# Contrabass 3.0.4 사전조건 리소스 생성 스크립트
# - Volume Type, Keypair, Flavor, Network, Subnet, Security Group 생성

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

# cb_common.sh 로드 (공통 함수 및 설정)
source "$SCRIPT_DIR/cb_common.sh"

create_preconditions() {
  local script_start_time="${1:-$(date +%s)}"
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_create_preconditions_${TIMESTAMP}.log"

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
  # 사전조건에서 새로 만든 볼륨 타입 (볼륨 그룹 등에만 사용). 인스턴스용은 [11]에서 선택한 VOLUME_TYPE_ID 사용.
  PRECONDITION_VOLUME_TYPE_NAME="304-volume_type-$TS"
  KEYPAIR_NAME="304-my-keypair-$TS"
  FLAVOR_NAME="304-flavor-$TS"
  MIG_FLAVOR_NAME="304-mig-flavor-$TS"
  NONSTOP_FLAVOR_NAME="304-nonstop-flavor-$TS"
  DHCP_NETWORK_NAME="304-dhcp-net-$TS"
  DHCP_SUBNET_NAME="304-dhcp-subnet-$TS"
  STATIC_NETWORK_NAME="304-static-net-$TS"
  STATIC_SUBNET_NAME="304-static-subnet-$TS"
  SG_NAME="304-security-group-$TS"
  ROUTER_NAME="304-router-$TS"
  PORT_NAME="304-static-port-$TS"
  ADDITIONAL_PORT_NAME="304-add-port-$TS"
  VOLUME_GROUP_TYPE_NAME="304-vg-type-$TS"
  VOLUME_GROUP_NAME="304-volgroup-$TS"

  # 1. 볼륨 타입 생성 (멀티어태치 지원) — ID는 PRECONDITION_VOLUME_TYPE_ID에만 저장
  create_volume_type() {
    local resp rc
    resp=$(safe_curl "Volume Type 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type" -d '{
      "volumeType": {
        "name":"'"$PRECONDITION_VOLUME_TYPE_NAME"'",
        "description":"test",
        "osVolumeTypeAccessIsPublic":true,
        "extraSpecs": {
          "multiattach": "<is> True"
        }
      }
    }') || return 1

    PRECONDITION_VOLUME_TYPE_ID=$(safe_jq '.data.volumeType.id // .data.id // .id' "$resp") || return 1
    rc=$(safe_jq '.returnCode // .returnMessage' "$resp")

    echo "→ 결과코드: $rc"
    echo "→ (사전조건) Volume Type ID: $PRECONDITION_VOLUME_TYPE_ID"
    [[ -n "$PRECONDITION_VOLUME_TYPE_ID" && "$PRECONDITION_VOLUME_TYPE_ID" != "null" && "$PRECONDITION_VOLUME_TYPE_ID" != "" ]]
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
      "flavor":{"name":"'"$FLAVOR_NAME"'","description":"","vcpus":4,"ram":4096,"disk":0,"ephemeral":0,"checked":false}
    }') || return 1

    FLAVOR_ID=$(safe_jq '.data.flavor.id // .data.id // .id' "$resp") || return 1
    echo "→ Flavor ID: $FLAVOR_ID"
    FLAVOR_ID="$FLAVOR_ID"
    [[ -n "$FLAVOR_ID" && "$FLAVOR_ID" != "null" && "$FLAVOR_ID" != "" ]]
  }

  # 3-1. 마이그레이션용 플레이버 생성
  create_migration_flavor() {
    local resp
    resp=$(safe_curl "Migration Flavor 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/flavors" -d '{
      "flavor":{"name":"'"$MIG_FLAVOR_NAME"'","description":"","vcpus":12,"ram":12288,"disk":0,"ephemeral":0,"checked":false}
    }') || return 1

    MIG_FLAVOR_ID=$(safe_jq '.data.flavor.id' "$resp") || return 1
    echo "→ Migration Flavor ID: $MIG_FLAVOR_ID"
    MIG_FLAVOR_ID="$MIG_FLAVOR_ID"
    [[ -n "$MIG_FLAVOR_ID" && "$MIG_FLAVOR_ID" != "null" ]]
  }

  # 3-2. 무중단 인스턴스용 플레이버 생성
  create_nonstop_flavor() {
    local resp
    resp=$(safe_curl "Non-Stop Flavor 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/flavors" -d '{
      "flavor":{"name":"'"$NONSTOP_FLAVOR_NAME"'","description":"","vcpus":8,"ram":8192,"disk":0,"ephemeral":0,"checked":false}
    }') || return 1

    NONSTOP_FLAVOR_ID=$(safe_jq '.data.flavor.id' "$resp") || return 1
    echo "→ Non-Stop Flavor ID: $NONSTOP_FLAVOR_ID"
    NONSTOP_FLAVOR_ID="$NONSTOP_FLAVOR_ID"
    [[ -n "$NONSTOP_FLAVOR_ID" && "$NONSTOP_FLAVOR_ID" != "null" ]]
  }

  # 4. DHCP 네트워크 생성
  create_dhcp_network() {
    local resp
    resp=$(safe_curl "DHCP Network 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/networks" -d '{
      "network": {
        "name": "'"$DHCP_NETWORK_NAME"'",
        "description": "",
        "projectId": "'"$PROJECT_ID"'",
        "availabilityZoneHints": [],
        "shared": true,
        "routerExternal": false,
        "portSecurityEnabled": true
      }
    }') || return 1

    DHCP_NETWORK_ID=$(safe_jq '.data.id // .data.network.id // .id' "$resp") || return 1
    echo "→ DHCP Network ID: $DHCP_NETWORK_ID"
    DHCP_NETWORK_ID="$DHCP_NETWORK_ID"
    [[ -n "$DHCP_NETWORK_ID" && "$DHCP_NETWORK_ID" != "null" && "$DHCP_NETWORK_ID" != "" ]]
  }

  # 4-1. STATIC 네트워크 생성
  create_static_network() {
    local resp
    resp=$(safe_curl "STATIC Network 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/networks" -d '{
      "network": {
        "name": "'"$STATIC_NETWORK_NAME"'",
        "description": "",
        "projectId": "'"$PROJECT_ID"'",
        "availabilityZoneHints": [],
        "shared": true,
        "routerExternal": false,
        "portSecurityEnabled": true
      }
    }') || return 1

    STATIC_NETWORK_ID=$(safe_jq '.data.id' "$resp") || return 1
    echo "→ STATIC Network ID: $STATIC_NETWORK_ID"
    STATIC_NETWORK_ID="$STATIC_NETWORK_ID"
    [[ -n "$STATIC_NETWORK_ID" && "$STATIC_NETWORK_ID" != "null" ]]
  }

  # 5. DHCP 서브넷 생성
  create_dhcp_subnet() {
    local resp
    resp=$(safe_curl "DHCP Subnet 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/subnets" -d '{
      "subnet": {
        "name": "'"$DHCP_SUBNET_NAME"'",
        "description": "",
        "networkId": "'"$DHCP_NETWORK_ID"'",
        "projectId": "'"$PROJECT_ID"'",
        "ipVersion": 4,
        "cidr": "172.16.0.0/24",
        "gatewayIp": "172.16.0.1",
        "enableDhcp": true,
        "allocationPools": [{"start": "172.16.0.2", "end": "172.16.0.200"}],
        "dnsNameservers": ["8.8.8.8"],
        "hostRoutes": []
      }
    }') || return 1

    DHCP_SUBNET_ID=$(safe_jq '.data.id' "$resp") || return 1
    echo "→ DHCP Subnet ID: $DHCP_SUBNET_ID"
    DHCP_SUBNET_ID="$DHCP_SUBNET_ID"
    [[ -n "$DHCP_SUBNET_ID" && "$DHCP_SUBNET_ID" != "null" ]]
  }

  # 5-1. STATIC 서브넷 생성
  create_static_subnet() {
    local resp
    resp=$(safe_curl "STATIC Subnet 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/subnets" -d '{
      "subnet": {
        "name": "'"$STATIC_SUBNET_NAME"'",
        "description": "",
        "networkId": "'"$STATIC_NETWORK_ID"'",
        "projectId": "'"$PROJECT_ID"'",
        "ipVersion": 4,
        "cidr": "192.168.0.0/24",
        "gatewayIp": "192.168.0.1",
        "enableDhcp": false,
        "allocationPools": [],
        "dnsNameservers": [],
        "hostRoutes": []
      }
    }') || return 1

    STATIC_SUBNET_ID=$(safe_jq '.data.id' "$resp") || return 1
    echo "→ STATIC Subnet ID: $STATIC_SUBNET_ID"
    STATIC_SUBNET_ID="$STATIC_SUBNET_ID"
    [[ -n "$STATIC_SUBNET_ID" && "$STATIC_SUBNET_ID" != "null" ]]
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

    SG_ID=$(safe_jq '.data.securityGroup.id // .data.id // .id' "$resp") || return 1
    echo "→ Security Group ID: $SG_ID"
    SG_ID="$SG_ID"
    [[ -n "$SG_ID" && "$SG_ID" != "null" && "$SG_ID" != "" ]]
  }

  # 6-1. 보안 그룹 규칙 추가 (TCP 80 허용)
  create_security_group_rules() {
    local resp
    resp=$(safe_curl "Security Group Rule 추가 (TCP 80)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/security-group-rules" -d '{
      "securityGroupRule": {
        "ethertype": "IPv4",
        "direction": "ingress",
        "protocol": "tcp",
        "description": "",
        "securityGroupId": "'"$SG_ID"'",
        "portRangeMin": "80",
        "portRangeMax": "80",
        "remoteIpPrefix": "0.0.0.0/0"
      }
    }') || return 1

    local return_code=$(safe_jq '.returnCode' "$resp")
    if [[ "$return_code" == "200" ]]; then
      echo "→ Security Group Rule 추가 완료 (TCP 80)"
      return 0
    else
      echo "❌ Security Group Rule 추가 실패"
      return 1
    fi
  }

  # 7. 라우터 생성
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

    ROUTER_ID=$(safe_jq '.data.router.id // .data.id // .id' "$resp") || return 1
    echo "→ Router ID: $ROUTER_ID"
    ROUTER_ID="$ROUTER_ID"
    [[ -n "$ROUTER_ID" && "$ROUTER_ID" != "null" && "$ROUTER_ID" != "" ]]
  }

  # 7-1. 라우터에 DHCP 서브넷 연결
  connect_dhcp_subnet_to_router() {
    local resp
    resp=$(safe_curl "라우터에 DHCP 서브넷 연결" "${CURL_OPTS[@]}" -X PUT "$DOMAIN/network/routers/${ROUTER_ID}/add-router-interface" -d '{
      "subnetId": "'"$DHCP_SUBNET_ID"'",
      "networkId": "'"$DHCP_NETWORK_ID"'"
    }') || return 1

    local port_id=$(safe_jq '.data.portId' "$resp")
    echo "→ DHCP 서브넷 연결 완료 (Port ID: $port_id)"
    return 0
  }

  # 7-2. 라우터에 STATIC 서브넷 연결
  connect_static_subnet_to_router() {
    local resp
    resp=$(safe_curl "라우터에 STATIC 서브넷 연결" "${CURL_OPTS[@]}" -X PUT "$DOMAIN/network/routers/${ROUTER_ID}/add-router-interface" -d '{
      "subnetId": "'"$STATIC_SUBNET_ID"'",
      "networkId": "'"$STATIC_NETWORK_ID"'"
    }') || return 1

    local port_id=$(safe_jq '.data.portId' "$resp")
    echo "→ STATIC 서브넷 연결 완료 (Port ID: $port_id)"
    return 0
  }

  # 8. STATIC 포트 생성
  create_static_port() {
    local resp
    resp=$(safe_curl "STATIC Port 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/ports" -d '{
      "port": {
        "name": "'"$PORT_NAME"'",
        "description": "",
        "networkId": "'"$STATIC_NETWORK_ID"'",
        "projectId": "'"$PROJECT_ID"'",
        "bindingVnicType": "normal",
        "fixedIps": [{"subnetId": "'"$STATIC_SUBNET_ID"'"}],
        "portSecurityEnabled": true,
        "securityGroups": ["'"$SG_ID"'"]
      }
    }') || return 1

    PORT_ID=$(safe_jq '.data.id' "$resp") || return 1
    local port_ip=$(safe_jq '.data.fixedIps[0].ipAddress' "$resp")
    echo "→ STATIC Port ID: $PORT_ID"
    echo "→ STATIC Port IP: $port_ip"
    PORT_ID="$PORT_ID"
    
    # ★★★ 반드시 함수 내부에 있어야 함 ★★★
    STATIC_PORT_IP="$port_ip"
    export STATIC_PORT_IP
    
    [[ -n "$PORT_ID" && "$PORT_ID" != "null" ]]
  }

  # 8-1. 추가 STATIC 포트 생성 (인스턴스 1 네트워크 추가용)
  create_additional_static_port() {
    local resp
    resp=$(safe_curl "추가 STATIC Port 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/ports" -d '{
      "port": {
        "name": "'"$ADDITIONAL_PORT_NAME"'",
        "description": "Additional port for Instance 1 network attachment",
        "networkId": "'"$STATIC_NETWORK_ID"'",
        "projectId": "'"$PROJECT_ID"'",
        "bindingVnicType": "normal",
        "fixedIps": [{"subnetId": "'"$STATIC_SUBNET_ID"'"}],
        "portSecurityEnabled": true,
        "securityGroups": ["'"$SG_ID"'"]
      }
    }') || return 1

    ADDITIONAL_PORT_ID=$(safe_jq '.data.id' "$resp") || return 1
    local port_ip=$(safe_jq '.data.fixedIps[0].ipAddress' "$resp")
    echo "→ 추가 STATIC Port ID: $ADDITIONAL_PORT_ID"
    echo "→ 추가 STATIC Port IP: $port_ip"
    ADDITIONAL_PORT_ID="$ADDITIONAL_PORT_ID"
    [[ -n "$ADDITIONAL_PORT_ID" && "$ADDITIONAL_PORT_ID" != "null" ]]
  }

  # 8-2. STATIC 포트 IP를 기반으로 NextHop 생성
  add_static_route_to_router() {
    [[ -z "$STATIC_PORT_IP" ]] && echo "❌ STATIC_PORT_IP 비어 있음" && return 1
    [[ -z "$ROUTER_ID" ]] && echo "❌ ROUTER_ID 비어 있음" && return 1

    local resp
    resp=$(safe_curl "라우터에 Static Route 추가" "${CURL_OPTS[@]}" \
      -X PUT "$DOMAIN/network/routers/${ROUTER_ID}/add-extraroutes" -d '{
        "router": {
          "routes": [{
            "destination": "100.100.100.100/24",
            "nexthop": "'"$STATIC_PORT_IP"'"
          }]
        }
      }') || return 1

    # ⚠️ 여기 jq 직접 사용
    local code
    code=$(echo "$resp" | jq -r '.returnCode // .status // empty')

    if [[ "$code" == "200" || "$code" == 200 || "$code" == "COMMON_OK" ]]; then
      echo "✅ Static Route 추가 성공"
      return 0
    else
      echo "⚠️ 응답 내용: $resp"
      echo "❌ Static Route 추가 실패 (code: $code)"
      return 1
    fi
  }

  # 9. 볼륨 그룹 타입 생성
  create_volume_group_type() {
    local resp
    resp=$(safe_curl "Volume Group Type 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volume-group-types" -d '{
      "groupType": {
        "name": "'"$VOLUME_GROUP_TYPE_NAME"'",
        "description": "",
        "isPublic": true
      }
    }') || return 1

    VOLUME_GROUP_TYPE_ID=$(safe_jq '.data.groupType.id' "$resp") || return 1
    echo "→ Volume Group Type ID: $VOLUME_GROUP_TYPE_ID"
    VOLUME_GROUP_TYPE_ID="$VOLUME_GROUP_TYPE_ID"
    [[ -n "$VOLUME_GROUP_TYPE_ID" && "$VOLUME_GROUP_TYPE_ID" != "null" ]]
  }

  # 9-1. 볼륨 그룹 생성
  create_volume_group() {
    local resp
    resp=$(safe_curl "Volume Group 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volume-groups?projectId=${PROJECT_ID}" -d '{
      "group": {
        "name": "'"$VOLUME_GROUP_NAME"'",
        "description": "",
        "availabilityZone": "nova",
        "groupType": "'"$VOLUME_GROUP_TYPE_ID"'",
        "volumeTypes": ["'"$PRECONDITION_VOLUME_TYPE_ID"'"]
      }
    }') || return 1

    VOLUME_GROUP_ID=$(safe_jq '.data.group.id' "$resp") || return 1
    echo "→ Volume Group ID: $VOLUME_GROUP_ID"
    VOLUME_GROUP_ID="$VOLUME_GROUP_ID"
    [[ -n "$VOLUME_GROUP_ID" && "$VOLUME_GROUP_ID" != "null" ]]
  }

  # 10. 이미지 메타데이터 추가 (qemu 활성화)
  add_image_metadata() {
    local resp
    resp=$(safe_curl "이미지 메타데이터 추가 (qemu 활성화)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/images/${IMAGE_ID}/metadata" -d '{
      "metadata": {
        "hw_require_fsfreeze": "yes",
        "hw_qemu_guest_agent": "yes",
        "os": "Ubuntu",
        "description": "",
        "os_version": "22.04",
        "project_id": "'"$PROJECT_ID"'"
      }
    }') || return 1

    local return_code=$(safe_jq '.returnCode' "$resp")
    if [[ "$return_code" == "200" ]]; then
      echo "→ 이미지 메타데이터 추가 완료 (qemu 활성화)"
      echo "  - hw_require_fsfreeze: yes"
      echo "  - hw_qemu_guest_agent: yes"
      echo "  - os: Ubuntu 22.04"
      return 0
    else
      echo "❌ 이미지 메타데이터 추가 실패"
      return 1
    fi
  }

  # 11. 인스턴스/볼륨 생성용 볼륨 타입 선택 (cb_select_image.sh 와 동일 UI · 별도 파일 없음)
  select_volume_type_for_instances() {
    local ENV_FILE vt_resp last_http_body list_url try_arr try_len arr_json sorted_json count
    local -a vt_ids=()
    local -a vt_names=()
    ENV_FILE="$(dirname "$SCRIPT_DIR")/common/env.sh"

    if [[ ! -f "$ENV_FILE" ]]; then
      echo "❌ env.sh 파일이 없습니다: $ENV_FILE"
      return 1
    fi
    local _saved_provider="${PROVIDER_ID:-}"
    local _saved_project="${PROJECT_ID:-}"
    source "$ENV_FILE"
    [[ -n "$_saved_provider" ]] && export PROVIDER_ID="$_saved_provider"
    [[ -n "$_saved_project" ]] && export PROJECT_ID="$_saved_project"

    if [[ -z "$DOMAIN" ]]; then
      echo "❌ DOMAIN이 설정되지 않았습니다."
      return 1
    fi
    if [[ -z "$ACCESS_TOKEN" && -z "$COOKIE_HEADER" ]]; then
      echo "❌ ACCESS_TOKEN 또는 COOKIE_HEADER가 필요합니다."
      return 1
    fi

    last_http_body=""
    for list_url in \
      "${DOMAIN%/}/block-storage/volumes/volume-type?size=2000&page=0" \
      "${DOMAIN%/}/block-storage/volumes/volume-type?projectId=${PROJECT_ID}&size=2000&page=0" \
      "${DOMAIN%/}/block-storage/volumes/volume-type"
    do
      echo ""
      echo "[INFO] Contrabass 볼륨 타입 목록 조회 중..."
      echo "   API: GET $list_url"
      if [[ -n "$ACCESS_TOKEN" ]]; then
        vt_resp=$(curl -ks -X GET "$list_url" \
          -H "Content-Type: application/json" \
          -H "Authorization: Bearer $ACCESS_TOKEN" \
          -H "X-Project-Id: ${PROJECT_ID:-}" \
          -H "X-Provider-Id: ${PROVIDER_ID:-}" 2>&1)
      else
        vt_resp=$(curl -ks -X GET "$list_url" \
          -H "Content-Type: application/json" \
          -H "Cookie: $COOKIE_HEADER" \
          -H "X-Project-Id: ${PROJECT_ID:-}" \
          -H "X-Provider-Id: ${PROVIDER_ID:-}" 2>&1)
      fi
      if echo "$vt_resp" | grep -q "curl:"; then
        continue
      fi
      last_http_body="$vt_resp"
      try_arr=$(echo "$vt_resp" | $JQ_CMD -c '
        if (.data | type == "array") then .data
        elif (.data.volumeTypes | type == "array") then .data.volumeTypes
        elif (.data.list | type == "array") then .data.list
        elif (.data.volumeType != null) then [.data.volumeType]
        elif (.content | type == "array") then .content
        else [] end
      ' 2>/dev/null)
      try_len=$(echo "$try_arr" | $JQ_CMD 'length' 2>/dev/null || echo "0")
      if [[ -n "$try_len" && "$try_len" != "0" && "$try_arr" != "[]" && "$try_arr" != "null" ]]; then
        break
      fi
    done

    vt_resp="$last_http_body"
    if [[ -z "$vt_resp" ]]; then
      echo "❌ API 호출 실패 또는 응답 없음"
      return 1
    fi

    arr_json=$(echo "$vt_resp" | $JQ_CMD -c '
      if (.data | type == "array") then .data
      elif (.data.volumeTypes | type == "array") then .data.volumeTypes
      elif (.data.list | type == "array") then .data.list
      elif (.data.volumeType != null) then [.data.volumeType]
      elif (.content | type == "array") then .content
      else [] end
    ' 2>/dev/null)

    sorted_json=$(echo "$arr_json" | $JQ_CMD -c '
      if type == "array" then
        (map(. + { _sort_key: ( .name // .volumeType.name // "" ) })
         | sort_by(._sort_key))
      else
        []
      end
    ' 2>/dev/null)
    if [[ -z "$sorted_json" || "$sorted_json" == "[]" || "$sorted_json" == "null" ]]; then
      sorted_json=$(echo "$arr_json" | $JQ_CMD -c 'if type == "array" then . else [] end' 2>/dev/null)
    fi

    count=$(echo "$sorted_json" | $JQ_CMD 'length' 2>/dev/null || echo "0")
    if [[ -z "$count" || "$count" == "0" ]]; then
      echo "[WARN] 조회된 볼륨 타입이 없습니다."
      echo ""
      echo "   응답 미리보기:"
      echo "$vt_resp" | $JQ_CMD '.' 2>/dev/null | head -40 || echo "$vt_resp" | head -25
      echo ""
      read -rp "Volume Type ID를 직접 입력하세요 (b: 뒤로가기): " manual_id
      case "$manual_id" in
        b|B) echo "❌ 볼륨 타입 선택이 취소되었습니다 (뒤로가기)." && return 1 ;;
      esac
      if [[ -n "$manual_id" ]]; then
        export VOLUME_TYPE_ID="$manual_id"
        export VOLUME_TYPE_NAME="$manual_id"
        echo "[OK] 선택된 볼륨 타입 ID: $VOLUME_TYPE_ID"
        return 0
      fi
      return 1
    fi

    local i vid vname
    for ((i=0; i<count; i++)); do
      vid=$(echo "$sorted_json" | $JQ_CMD -r ".[$i] | .id // .volumeType.id // .volumeTypeId // empty" 2>/dev/null)
      vname=$(echo "$sorted_json" | $JQ_CMD -r ".[$i] | .name // .volumeType.name // .displayName // empty" 2>/dev/null)
      if [[ -n "$vid" && "$vid" != "null" ]]; then
        vt_ids+=("$vid")
        vt_names+=("${vname:-$vid}")
      fi
    done

    local vt_count=${#vt_ids[@]}
    if [[ $vt_count -eq 0 ]]; then
      echo "[WARN] 파싱된 볼륨 타입이 없습니다."
      read -rp "Volume Type ID를 직접 입력하세요 (b: 뒤로가기): " manual_id
      case "$manual_id" in
        b|B) echo "❌ 볼륨 타입 선택이 취소되었습니다 (뒤로가기)." && return 1 ;;
      esac
      if [[ -n "$manual_id" ]]; then
        export VOLUME_TYPE_ID="$manual_id"
        export VOLUME_TYPE_NAME="$manual_id"
        echo "[OK] 선택된 볼륨 타입 ID: $VOLUME_TYPE_ID"
        return 0
      fi
      return 1
    fi

    echo ""
    echo "┌────────────────────────────────────────────────────────────┐"
    echo "│ 볼륨 타입 (인스턴스/볼륨 생성에 사용)                        │"
    echo "└────────────────────────────────────────────────────────────┘"
    echo ""
    for ((i=0; i<vt_count; i++)); do
      printf " %2d) %s  (%s)\n" "$((i+1))" "${vt_names[$i]}" "${vt_ids[$i]}"
    done
    echo ""
    printf "  0) 수동 입력\n"
    printf "  b) 뒤로가기\n"
    echo ""

    local selected_id selected_name vt_choice idx manual_id
    while true; do
      read -rp "볼륨 타입 선택 (1-$vt_count / 0 / b): " vt_choice
      case "$vt_choice" in
        b|B) echo "❌ 볼륨 타입 선택이 취소되었습니다 (뒤로가기)." && return 1 ;;
      esac
      if [[ "$vt_choice" == "0" ]]; then
        read -rp "Volume Type ID를 직접 입력하세요 (비우면 뒤로): " manual_id
        case "$manual_id" in
          b|B) echo "❌ 볼륨 타입 선택이 취소되었습니다 (뒤로가기)." && return 1 ;;
        esac
        if [[ -n "$manual_id" ]]; then
          selected_id="$manual_id"
          selected_name="$manual_id"
          break
        else
          echo "❌ 입력이 비어있습니다."
          continue
        fi
      elif [[ "$vt_choice" =~ ^[0-9]+$ ]] && [[ "$vt_choice" -ge 1 && "$vt_choice" -le "$vt_count" ]]; then
        idx=$((vt_choice - 1))
        selected_id="${vt_ids[$idx]}"
        selected_name="${vt_names[$idx]}"
        break
      else
        echo "❌ 잘못된 선택입니다. 1-$vt_count, 0, b 중 입력하세요."
      fi
    done

    export VOLUME_TYPE_ID="$selected_id"
    export VOLUME_TYPE_NAME="$selected_name"
    echo "[OK] 선택된 볼륨 타입: ${selected_name} ($VOLUME_TYPE_ID)"
    [[ -n "$VOLUME_TYPE_ID" && "$VOLUME_TYPE_ID" != "null" ]]
  }

  # 각 사전조건 리소스 생성 함수 순차 실행
  try_step "🔨 [1] Volume Type 생성" create_volume_type
  try_step "🔐 [2] Keypair 생성" create_keypair
  try_step "⚙️ [3] Flavor 생성" create_flavor
  try_step "⚙️ [3-1] Migration Flavor 생성" create_migration_flavor
  try_step "⚙️ [3-2] Non-Stop Flavor 생성" create_nonstop_flavor
  try_step "🌐 [4] DHCP Network 생성" create_dhcp_network
  try_step "🌐 [4-1] STATIC Network 생성" create_static_network
  try_step "📡 [5] DHCP Subnet 생성" create_dhcp_subnet
  try_step "📡 [5-1] STATIC Subnet 생성" create_static_subnet
  try_step "🔒 [6] Security Group 생성" create_security_group
  try_step "🔒 [6-1] Security Group Rules 추가" create_security_group_rules
  try_step "🌐 [7] Router 생성" create_router
  try_step "🔗 [7-1] DHCP 서브넷을 라우터에 연결" connect_dhcp_subnet_to_router
  try_step "🔗 [7-2] STATIC 서브넷을 라우터에 연결" connect_static_subnet_to_router
  try_step "🔌 [8] STATIC Port 생성" create_static_port
  try_step "🔌 [8-1] 추가 STATIC Port 생성" create_additional_static_port
  try_step "➡️ [8-2] STATIC 포트 IP 기반 Static Route 추가" add_static_route_to_router
  try_step "📦 [9] Volume Group Type 생성" create_volume_group_type
  try_step "📦 [9-1] Volume Group 생성" create_volume_group
  try_step "🖼️ [10] 이미지 메타데이터 추가 (qemu 활성화)" add_image_metadata
  try_step "📋 [11] 볼륨 타입 선택 (인스턴스/볼륨 생성용)" select_volume_type_for_instances

  # 결과를 ids.env 파일에 저장
  echo "" >> "$IDS_FILE"
  echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Enhanced Preconditions created at $(date '+%Y-%m-%d %H:%M:%S') " >> "$IDS_FILE"
  cat >> "$IDS_FILE" <<EOF
# 사전조건에서 생성한 볼륨 타입 (볼륨 그룹 등). 삭제 시 PRECONDITION_VOLUME_TYPE_ID 사용.
export PRECONDITION_VOLUME_TYPE_ID=$PRECONDITION_VOLUME_TYPE_ID
export PRECONDITION_VOLUME_TYPE_NAME=$PRECONDITION_VOLUME_TYPE_NAME
# [11]에서 선택 — Nova/볼륨 생성 공통
export VOLUME_TYPE_ID=$VOLUME_TYPE_ID
export VOLUME_TYPE_NAME=$VOLUME_TYPE_NAME
export KEYPAIR_NAME=$KEYPAIR_NAME
export FLAVOR_ID=$FLAVOR_ID
export FLAVOR_NAME=$FLAVOR_NAME
export MIG_FLAVOR_ID=$MIG_FLAVOR_ID
export MIG_FLAVOR_NAME=$MIG_FLAVOR_NAME
export NONSTOP_FLAVOR_ID=$NONSTOP_FLAVOR_ID
export NONSTOP_FLAVOR_NAME=$NONSTOP_FLAVOR_NAME
export DHCP_NETWORK_ID=$DHCP_NETWORK_ID
export DHCP_NETWORK_NAME=$DHCP_NETWORK_NAME
export STATIC_NETWORK_ID=$STATIC_NETWORK_ID
export STATIC_NETWORK_NAME=$STATIC_NETWORK_NAME
export DHCP_SUBNET_ID=$DHCP_SUBNET_ID
export DHCP_SUBNET_NAME=$DHCP_SUBNET_NAME
export STATIC_SUBNET_ID=$STATIC_SUBNET_ID
export STATIC_SUBNET_NAME=$STATIC_SUBNET_NAME
export SG_ID=$SG_ID
export SG_NAME=$SG_NAME
export ROUTER_ID=$ROUTER_ID
export ROUTER_NAME=$ROUTER_NAME
export PORT_ID=$PORT_ID
export PORT_NAME=$PORT_NAME
export STATIC_PORT_IP=$STATIC_PORT_IP
export ADDITIONAL_PORT_ID=$ADDITIONAL_PORT_ID
export ADDITIONAL_PORT_NAME=$ADDITIONAL_PORT_NAME
export VOLUME_GROUP_TYPE_ID=$VOLUME_GROUP_TYPE_ID
export VOLUME_GROUP_TYPE_NAME=$VOLUME_GROUP_TYPE_NAME
export VOLUME_GROUP_ID=$VOLUME_GROUP_ID
export VOLUME_GROUP_NAME=$VOLUME_GROUP_NAME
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

  echo "=🛠️ Contrabass Preconditions Creation Test Summary ==================="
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
