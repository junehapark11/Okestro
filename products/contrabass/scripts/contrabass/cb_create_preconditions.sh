#!/bin/bash
# Contrabass 사전조건 리소스 생성(네트워크·컴퓨트·스토리지 공통 기반).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.contrabass.env"

# cb_create_emit_summary 시나리오 제목
CB_CREATE_TITLE_PRECONDITIONS="사전조건 리소스 생성 및 설정"

source "$SCRIPT_DIR/cb_common.sh"
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$SCRIPT_DIR/cb_create_common.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_select_vol_type.inc.sh"

# try_step 21단계(생성 20 + 볼륨 타입 선택 1)·로그·ids.contrabass.env 갱신
create_preconditions() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_preconditions_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"

  cb_create_log_init "$LOG_FILE"

  exec 3>&1
  exec > >(tee -a "$LOG_FILE") 2>&1

  local total=0 success=0 fail=0
  local -a failed_steps=()

  # PASS/FAIL·returnCode 판별: cb_create_report.inc.sh — CB_CREATE_VERBOSE_TOKEN=true → 토큰 상세(try_step)
  source "$SCRIPT_DIR/cb_create_report.inc.sh"

  source "$SCRIPT_DIR/cb_create_try_step.inc.sh"

  local prefix
  prefix="$(cb_res_prefix)"
  TS=$(date +%y%m%d%H%M)

  # 사전조건 전용 multiattach 볼륨 타입 (볼륨 그룹 등). VOLUME_TYPE_* 는 마지막 선택 단계에서만 설정 — lastest 스크립트와 동일.
  PRECONDITION_VOLUME_TYPE_NAME="${prefix}vol-type-$TS"
  KEYPAIR_NAME="${prefix}keypair-$TS"
  FLAVOR_NAME="${prefix}flavor-$TS"
  MIG_FLAVOR_NAME="${prefix}mig-flavor-$TS"
  NONSTOP_FLAVOR_NAME="${prefix}nonstop-flavor-$TS"
  DHCP_NETWORK_NAME="${prefix}dhcp-network-$TS"
  DHCP_SUBNET_NAME="${prefix}dhcp-subnet-$TS"
  STATIC_NETWORK_NAME="${prefix}static-network-$TS"
  STATIC_SUBNET_NAME="${prefix}static-subnet-$TS"
  SG_NAME="${prefix}sec-group-$TS"
  ROUTER_NAME="${prefix}router-$TS"
  PORT_NAME="${prefix}static-port-$TS"
  ADDITIONAL_PORT_NAME="${prefix}static-port-add-$TS"
  VOLUME_GROUP_TYPE_NAME="${prefix}vol-group-type-$TS"
  VOLUME_GROUP_NAME="${prefix}vol-group-$TS"

  # 1. INT-CON-007 — 볼륨 타입 생성 (사전조건 전용 → PRECONDITION_VOLUME_TYPE_*)
  create_volume_type() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-Volume Type 생성}"
    local resp rc msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "Volume Type 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type" -d '{
      "volumeType": {
        "name":"'"$PRECONDITION_VOLUME_TYPE_NAME"'",
        "description":"test",
        "osVolumeTypeAccessIsPublic":true,
        "extraSpecs": {
          "multiattach": "<is> True"
        }
      }
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi

    PRECONDITION_VOLUME_TYPE_ID=$(safe_jq '.data.volumeType.id // .data.id // .id' "$resp")
    if [[ -z "$PRECONDITION_VOLUME_TYPE_ID" || "$PRECONDITION_VOLUME_TYPE_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 Volume Type ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "Precondition Volume Type: $PRECONDITION_VOLUME_TYPE_NAME ($PRECONDITION_VOLUME_TYPE_ID)"
    return 0
  }

  # 2. INT-CON-011 — 키페어 생성
  create_keypair() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-Keypair 생성}"
    local resp stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "Keypair 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/keypairs" -d '{
      "keypair": {"type":"ssh","name":"'"$KEYPAIR_NAME"'"}
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"

    if [[ "$resp" == -----BEGIN\ *PRIVATE\ KEY-----* ]]; then
      echo "$resp" > "${KEYPAIR_NAME}.pem"
      chmod 600 "${KEYPAIR_NAME}.pem"
      cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "개인키: ${KEYPAIR_NAME}.pem"
      return 0
    fi
    cb_create_fail_validate "$tc" "$title" "PEM 형식의 개인키 응답이 아닙니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}"
    return 1
  }

  # 3. INT-CON-005 — 인스턴스 유형 생성
  create_flavor() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-Flavor 생성}"
    local resp rc msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "Flavor 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/flavors" -d '{
      "flavor":{"name":"'"$FLAVOR_NAME"'","description":"","vcpus":4,"ram":4096,"disk":0,"ephemeral":0,"checked":false}
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    FLAVOR_ID=$(safe_jq '.data.flavor.id // .data.id // .id' "$resp")
    if [[ -z "$FLAVOR_ID" || "$FLAVOR_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 Flavor ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    FLAVOR_ID="$FLAVOR_ID"
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "Flavor ID: $FLAVOR_ID"
    return 0
  }

  # 4. INT-CON-005 — 마이그레이션용 인스턴스 유형 생성
  create_migration_flavor() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-Migration Flavor 생성}"
    local resp rc msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "Migration Flavor 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/flavors" -d '{
      "flavor":{"name":"'"$MIG_FLAVOR_NAME"'","description":"","vcpus":12,"ram":12288,"disk":0,"ephemeral":0,"checked":false}
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    MIG_FLAVOR_ID=$(safe_jq '.data.flavor.id' "$resp")
    if [[ -z "$MIG_FLAVOR_ID" || "$MIG_FLAVOR_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 Migration Flavor ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    MIG_FLAVOR_ID="$MIG_FLAVOR_ID"
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "Migration Flavor ID: $MIG_FLAVOR_ID"
    return 0
  }

  # 5. INT-CON-005 — 무중단 인스턴스용 인스턴스 유형 생성
  create_nonstop_flavor() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-Non-Stop Flavor 생성}"
    local resp rc msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "Non-Stop Flavor 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/flavors" -d '{
      "flavor":{"name":"'"$NONSTOP_FLAVOR_NAME"'","description":"","vcpus":8,"ram":8192,"disk":0,"ephemeral":0,"checked":false}
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    NONSTOP_FLAVOR_ID=$(safe_jq '.data.flavor.id' "$resp")
    if [[ -z "$NONSTOP_FLAVOR_ID" || "$NONSTOP_FLAVOR_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 Non-Stop Flavor ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    NONSTOP_FLAVOR_ID="$NONSTOP_FLAVOR_ID"
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "Non-Stop Flavor ID: $NONSTOP_FLAVOR_ID"
    return 0
  }

  # 6. INT-CON-006 — DHCP 네트워크 생성
  create_dhcp_network() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-DHCP Network 생성}"
    local resp rc msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "DHCP Network 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/networks" -d '{
      "network": {
        "name": "'"$DHCP_NETWORK_NAME"'",
        "description": "",
        "projectId": "'"$PROJECT_ID"'",
        "availabilityZoneHints": [],
        "shared": true,
        "routerExternal": false,
        "portSecurityEnabled": true
      }
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    DHCP_NETWORK_ID=$(safe_jq '.data.id // .data.network.id // .id' "$resp")
    if [[ -z "$DHCP_NETWORK_ID" || "$DHCP_NETWORK_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 DHCP Network ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    DHCP_NETWORK_ID="$DHCP_NETWORK_ID"
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "DHCP Network ID: $DHCP_NETWORK_ID"
    return 0
  }

  # 7. INT-CON-006 — STATIC 네트워크 생성
  create_static_network() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-STATIC Network 생성}"
    local resp rc msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "STATIC Network 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/networks" -d '{
      "network": {
        "name": "'"$STATIC_NETWORK_NAME"'",
        "description": "",
        "projectId": "'"$PROJECT_ID"'",
        "availabilityZoneHints": [],
        "shared": true,
        "routerExternal": false,
        "portSecurityEnabled": true
      }
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    STATIC_NETWORK_ID=$(safe_jq '.data.id' "$resp")
    if [[ -z "$STATIC_NETWORK_ID" || "$STATIC_NETWORK_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 STATIC Network ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    STATIC_NETWORK_ID="$STATIC_NETWORK_ID"
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "STATIC Network ID: $STATIC_NETWORK_ID"
    return 0
  }

  # 8. INT-CON-012 — DHCP 서브넷 생성
  create_dhcp_subnet() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-DHCP Subnet 생성}"
    local resp rc msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "DHCP Subnet 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/subnets" -d '{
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
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    DHCP_SUBNET_ID=$(safe_jq '.data.id' "$resp")
    if [[ -z "$DHCP_SUBNET_ID" || "$DHCP_SUBNET_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 DHCP Subnet ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    DHCP_SUBNET_ID="$DHCP_SUBNET_ID"
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "DHCP Subnet ID: $DHCP_SUBNET_ID"
    return 0
  }

  # 9. INT-CON-013 — STATIC 서브넷 생성
  create_static_subnet() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-STATIC Subnet 생성}"
    local resp rc msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "STATIC Subnet 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/subnets" -d '{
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
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    STATIC_SUBNET_ID=$(safe_jq '.data.id' "$resp")
    if [[ -z "$STATIC_SUBNET_ID" || "$STATIC_SUBNET_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 STATIC Subnet ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    STATIC_SUBNET_ID="$STATIC_SUBNET_ID"
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "STATIC Subnet ID: $STATIC_SUBNET_ID"
    return 0
  }

  # 10. INT-CON-013 — 보안 그룹 생성
  create_security_group() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-Security Group 생성}"
    local resp rc msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "Security Group 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/security-groups?ownerProjectId=$PROJECT_ID" -d '{
      "securityGroup": {
        "name": "'"$SG_NAME"'",
        "description": "",
        "projectId": "'"$PROJECT_ID"'"
      }
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    SG_ID=$(safe_jq '.data.securityGroup.id // .data.id // .id' "$resp")
    if [[ -z "$SG_ID" || "$SG_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 Security Group ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    SG_ID="$SG_ID"
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "Security Group ID: $SG_ID"
    return 0
  }

  # 11. INT-CON-013 — 보안 그룹 규칙 추가
  create_security_group_rules() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-Security Group Rules 추가}"
    local resp return_code msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "Security Group Rule 추가 (TCP 80)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/security-group-rules" -d '{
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
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    return_code=$(safe_jq '.returnCode' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if cb_create_rc_ok "$return_code"; then
      cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: $return_code" "TCP 80 허용 규칙 추가 완료"
      return 0
    fi
    cb_create_fail_business "$tc" "$title" "${return_code:-?}" "$msg"
    return 1
  }

  # 12. INT-CON-032 — 라우터 생성
  create_router() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-Router 생성}"
    local resp rc msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "Router 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/routers" -d '{
      "router": {
        "name": "'"$ROUTER_NAME"'",
        "description": "",
        "projectId": "'"$PROJECT_ID"'",
        "routerExternal": false,
        "availabilityZoneHints": ["nova"]
      }
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    ROUTER_ID=$(safe_jq '.data.router.id // .data.id // .id' "$resp")
    if [[ -z "$ROUTER_ID" || "$ROUTER_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 Router ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    ROUTER_ID="$ROUTER_ID"
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "Router ID: $ROUTER_ID"
    return 0
  }

  # 13. INT-CON-032 — DHCP 서브넷을 라우터에 연결
  connect_dhcp_subnet_to_router() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-DHCP 서브넷을 라우터에 연결}"
    local resp rc msg port_id stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "라우터에 DHCP 서브넷 연결" "${CURL_OPTS[@]}" -X PUT "$DOMAIN/network/routers/${ROUTER_ID}/add-router-interface" -d '{
      "subnetId": "'"$DHCP_SUBNET_ID"'",
      "networkId": "'"$DHCP_NETWORK_ID"'"
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    port_id=$(safe_jq '.data.portId' "$resp")
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "Port ID: $port_id"
    return 0
  }

  # 14. INT-CON-032 — STATIC 서브넷을 라우터에 연결
  connect_static_subnet_to_router() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-STATIC 서브넷을 라우터에 연결}"
    local resp rc msg port_id stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "라우터에 STATIC 서브넷 연결" "${CURL_OPTS[@]}" -X PUT "$DOMAIN/network/routers/${ROUTER_ID}/add-router-interface" -d '{
      "subnetId": "'"$STATIC_SUBNET_ID"'",
      "networkId": "'"$STATIC_NETWORK_ID"'"
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    port_id=$(safe_jq '.data.portId' "$resp")
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "Port ID: $port_id"
    return 0
  }

  # 15. INT-CON-015 — STATIC Port 생성
  create_static_port() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-STATIC Port 생성}"
    local resp rc msg port_ip stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "STATIC Port 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/ports" -d '{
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
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    PORT_ID=$(safe_jq '.data.id' "$resp")
    port_ip=$(safe_jq '.data.fixedIps[0].ipAddress' "$resp")
    if [[ -z "$PORT_ID" || "$PORT_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 Port ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    PORT_ID="$PORT_ID"
    STATIC_PORT_IP="$port_ip"
    export STATIC_PORT_IP
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "STATIC Port ID: $PORT_ID" "STATIC Port IP: $port_ip"
    return 0
  }

  # 16. INT-CON-022 — 추가 STATIC 포트 생성
  create_additional_static_port() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-추가 STATIC Port 생성}"
    local resp rc msg port_ip stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "추가 STATIC Port 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/ports" -d '{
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
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    ADDITIONAL_PORT_ID=$(safe_jq '.data.id' "$resp")
    port_ip=$(safe_jq '.data.fixedIps[0].ipAddress' "$resp")
    if [[ -z "$ADDITIONAL_PORT_ID" || "$ADDITIONAL_PORT_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 추가 Port ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    ADDITIONAL_PORT_ID="$ADDITIONAL_PORT_ID"
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "추가 STATIC Port ID: $ADDITIONAL_PORT_ID" "추가 STATIC Port IP: $port_ip"
    return 0
  }

  # 17. INT-CON-033 — STATIC 포트 IP 기반 Static Route 추가
  add_static_route_to_router() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-Static Route 추가}"
    if [[ -z "$STATIC_PORT_IP" ]]; then
      cb_create_fail_validate "$tc" "$title" "STATIC_PORT_IP가 비어 있습니다"
      return 1
    fi
    if [[ -z "$ROUTER_ID" ]]; then
      cb_create_fail_validate "$tc" "$title" "ROUTER_ID가 비어 있습니다"
      return 1
    fi

    local resp rc msg code stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "라우터에 Static Route 추가" "${CURL_OPTS[@]}" \
      -X PUT "$DOMAIN/network/routers/${ROUTER_ID}/add-extraroutes" -d '{
        "router": {
          "routes": [{
            "destination": "100.100.100.100/24",
            "nexthop": "'"$STATIC_PORT_IP"'"
          }]
        }
      }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"

    code=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if cb_create_rc_ok "$code"; then
      cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: $code" "destination: 100.100.100.100/24" "nexthop: $STATIC_PORT_IP"
      return 0
    fi
    cb_create_fail_business "$tc" "$title" "${code:-?}" "$msg"
    return 1
  }

  # 18. INT-CON-037 — 볼륨 그룹 타입 생성
  create_volume_group_type() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-Volume Group Type 생성}"
    local resp rc msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "Volume Group Type 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volume-group-types" -d '{
      "groupType": {
        "name": "'"$VOLUME_GROUP_TYPE_NAME"'",
        "description": "",
        "isPublic": true
      }
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    VOLUME_GROUP_TYPE_ID=$(safe_jq '.data.groupType.id' "$resp")
    if [[ -z "$VOLUME_GROUP_TYPE_ID" || "$VOLUME_GROUP_TYPE_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 Volume Group Type ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    VOLUME_GROUP_TYPE_ID="$VOLUME_GROUP_TYPE_ID"
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "Volume Group Type ID: $VOLUME_GROUP_TYPE_ID"
    return 0
  }

  # 19. INT-CON-037 — 볼륨 그룹 생성
  create_volume_group() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-Volume Group 생성}"
    local resp rc msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "Volume Group 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volume-groups?projectId=${PROJECT_ID}" -d '{
      "group": {
        "name": "'"$VOLUME_GROUP_NAME"'",
        "description": "",
        "availabilityZone": "nova",
        "groupType": "'"$VOLUME_GROUP_TYPE_ID"'",
        "volumeTypes": ["'"$PRECONDITION_VOLUME_TYPE_ID"'"]
      }
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business "$tc" "$title" "$rc" "$msg"
      return 1
    fi
    VOLUME_GROUP_ID=$(safe_jq '.data.group.id' "$resp")
    if [[ -z "$VOLUME_GROUP_ID" || "$VOLUME_GROUP_ID" == "null" ]]; then
      cb_create_fail_validate "$tc" "$title" "응답에서 Volume Group ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}"
      return 1
    fi
    VOLUME_GROUP_ID="$VOLUME_GROUP_ID"
    cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: ${rc:-200}" "Volume Group ID: $VOLUME_GROUP_ID"
    return 0
  }

  # 20. INT-CON-016 — 이미지 메타데이터 추가 (QEMU 활성화)
  add_image_metadata() {
    local tc="${CB_CREATE_STEP_TC_ID:-}"
    local title="${CB_CREATE_STEP_TITLE:-이미지 메타데이터 추가 (qemu 활성화)}"
    local resp return_code msg stderr_f
    stderr_f=$(mktemp)
    if ! resp=$(safe_curl "이미지 메타데이터 추가 (qemu 활성화)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/images/${IMAGE_ID}/metadata" -d '{
      "metadata": {
        "hw_require_fsfreeze": "yes",
        "hw_qemu_guest_agent": "yes",
        "os": "Ubuntu",
        "description": "",
        "os_version": "22.04",
        "project_id": "'"$PROJECT_ID"'"
      }
    }' 2>"$stderr_f"); then
      cb_create_fail_http "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-}" "$stderr_f"
      rm -f "$stderr_f"
      return 1
    fi
    rm -f "$stderr_f"
    return_code=$(safe_jq '.returnCode' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if cb_create_rc_ok "$return_code"; then
      cb_create_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-200}" "returnCode: $return_code" "hw_require_fsfreeze: yes" "hw_qemu_guest_agent: yes" "os: Ubuntu 22.04"
      return 0
    fi
    cb_create_fail_business "$tc" "$title" "${return_code:-?}" "$msg"
    return 1
  }

  # try_step 순서 변경 금지 — 위 함수 정의·주석과 동일한 호출 순서 (1–20 생성 + 21 볼륨 타입 선택)
  # 볼륨 타입 선택: cb_select_vol_type.inc.sh
  try_step "INT-CON-007" "볼륨 타입 생성" create_volume_type
  try_step "INT-CON-011" "키페어 생성" create_keypair
  try_step "INT-CON-005" "인스턴스 유형 생성" create_flavor
  try_step "INT-CON-005" "마이그레이션용 인스턴스 유형 생성" create_migration_flavor
  try_step "INT-CON-005" "무중단 인스턴스용 인스턴스 유형 생성" create_nonstop_flavor
  try_step "INT-CON-006" "DHCP 네트워크 생성" create_dhcp_network
  try_step "INT-CON-006" "STATIC 네트워크 생성" create_static_network
  try_step "INT-CON-012" "DHCP 서브넷 생성" create_dhcp_subnet
  try_step "INT-CON-013" "STATIC 서브넷 생성" create_static_subnet
  try_step "INT-CON-013" "보안 그룹 생성" create_security_group
  try_step "INT-CON-013" "보안 그룹 규칙 추가" create_security_group_rules
  try_step "INT-CON-032" "라우터 생성" create_router
  try_step "INT-CON-032" "DHCP 서브넷을 라우터에 연결" connect_dhcp_subnet_to_router
  try_step "INT-CON-032" "STATIC 서브넷을 라우터에 연결" connect_static_subnet_to_router
  try_step "INT-CON-015" "STATIC Port 생성" create_static_port
  try_step "INT-CON-022" "추가 STATIC 포트 생성" create_additional_static_port
  try_step "INT-CON-033" "STATIC 포트 IP 기반 Static Route 추가" add_static_route_to_router
  try_step "INT-CON-037" "볼륨 그룹 타입 생성" create_volume_group_type
  try_step "INT-CON-037" "볼륨 그룹 생성" create_volume_group
  try_step "INT-CON-016" "이미지 메타데이터 추가 (QEMU 활성화)" add_image_metadata
  try_step "볼륨 타입 선택 (인스턴스/볼륨 생성용)" select_volume_type_for_instances

  mkdir -p "$(dirname "$IDS_FILE")"
  echo "" >> "$IDS_FILE"
  echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Enhanced Preconditions created at $(date '+%Y-%m-%d %H:%M:%S') " >> "$IDS_FILE"
  cat >> "$IDS_FILE" <<EOF
# 사전조건에서 생성한 볼륨 타입 (볼륨 그룹 등). 삭제 시 PRECONDITION_VOLUME_TYPE_ID 사용 권장.
export PRECONDITION_VOLUME_TYPE_ID=$PRECONDITION_VOLUME_TYPE_ID
export PRECONDITION_VOLUME_TYPE_NAME=$PRECONDITION_VOLUME_TYPE_NAME
# 아래 VOLUME_TYPE_* 는 직전 단계에서 선택(또는 배치 시 환경 변수). 사전조건 생성 타입과 별개.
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

  cb_create_emit_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_PRECONDITIONS" "$total" "$success" "$fail" "${failed_steps[@]}"

  exec 1>&3 3>&-
  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" != "1" ]]; then
    read -rp "계속하려면 Enter를 누르세요 > " _
  fi
}