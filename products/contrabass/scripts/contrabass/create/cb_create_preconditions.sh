#!/bin/bash
# Contrabass 사전조건 리소스 생성(네트워크·컴퓨트·스토리지 공통 기반).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_CONFIG_DIR:-${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config}/ids/ids.contrabass.env"

# cb_step_emit_summary 시나리오 제목
CB_CREATE_TITLE_PRECONDITIONS="사전조건 리소스 생성 및 설정"

source "$CB_COMMON_DIR/cb_common.sh"
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$CB_COMMON_DIR/cb_step_common.sh"
# shellcheck source=/dev/null
source "$CB_COMMON_DIR/cb_storage_backend.inc.sh"

CB_REPORT_DIR="${AU_RUNTIME_ROOT:-$(cd "$_ROOT/../.." && pwd)}/report/hooks/contrabass"
# shellcheck source=/dev/null
[[ -f "$CB_REPORT_DIR/cb_tc_report_hooks.sh" ]] && source "$CB_REPORT_DIR/cb_tc_report_hooks.sh"

# try_step 21단계(리소스 생성)·로그·ids.contrabass.env 단계별 갱신
create_preconditions() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_preconditions_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"

  cb_step_log_init "$LOG_FILE"

  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  # PASS/FAIL·returnCode 판별: cb_step_report.inc.sh — CB_CREATE_VERBOSE_TOKEN=true → 토큰 상세(try_step)
  source "$CB_COMMON_DIR/cb_step_report.inc.sh"

  source "$CB_COMMON_DIR/cb_try_step.inc.sh"

  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin || return $?
  fi

  local prefix
  prefix="$(cb_res_prefix)"
  TS=$(date +%y%m%d%H%M)

  # 사전조건 전용 multiattach 볼륨 타입 (볼륨 그룹 등). CUSTOMER_VOL_TYPE_* 는 테스트 설정(env.sh)에서 설정.
  QA_VOLUME_TYPE_NAME="${prefix}vt-$TS"
  KEYPAIR_NAME="${prefix}kp-$TS"
  FLAVOR_NAME="${prefix}flv-$TS"
  MIG_FLAVOR_NAME="${prefix}flv-mig-$TS"
  NONSTOP_FLAVOR_NAME="${prefix}flv-ns-$TS"
  DHCP_NETWORK_NAME="${prefix}net-dhcp-$TS"
  DHCP_SUBNET_NAME="${prefix}snet-dhcp-$TS"
  STATIC_NETWORK_NAME="${prefix}net-st-$TS"
  STATIC_SUBNET_NAME="${prefix}snet-st-$TS"
  SG_NAME="${prefix}sg-$TS"
  ROUTER_NAME="${prefix}rt-$TS"
  PORT_NAME="${prefix}port-st-$TS"
  ADDITIONAL_PORT_NAME="${prefix}port-st2-$TS"
  VOLUME_GROUP_TYPE_NAME="${prefix}vgt-$TS"
  VOLUME_GROUP_NAME="${prefix}vg-$TS"

  local _cb_prec_ids_header_done=0
  # $*: 변수명 — 값이 비어 있으면 export 생략(실패 스텝 미반영)
  _cb_prec_append_ids_exports() {
    cb_append_ids_exports_incremental \
      "${CB_IDS_SECTION_MARKER_PRECONDITIONS:-사전조건 리소스 (단계 성공 시 기록)}" \
      _cb_prec_ids_header_done \
      "$@"
  }

  # 1. INT-CON-007 — 볼륨 타입 생성 (사전조건 전용 → QA_VOLUME_TYPE_*)
  create_volume_type() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-Volume Type 생성}"
    local resp rc msg request_body backend_rc
    if [[ -n "${STORAGE_BACKEND_NAME:-}" && "${STORAGE_BACKEND_NAME}" != "null" ]]; then
      cb_storage_backend_exists "$STORAGE_BACKEND_NAME"
      backend_rc=$?
      case "$backend_rc" in
        0) ;;
        1)
          cb_step_fail_validate_here \
            "Message" "선택한 스토리지 백엔드가 현재 스토리지 백엔드 목록에 없습니다: $STORAGE_BACKEND_NAME" \
            "Action" "환경 설정에서 현재 존재하는 스토리지 백엔드를 다시 선택하세요."
          return 1
          ;;
        *)
          cb_step_fail_validate_here \
            "Message" "스토리지 백엔드 목록 조회에 실패했습니다. (HTTP: ${CB_STORAGE_BACKEND_LOOKUP_HTTP:-?})" \
            "Action" "인증 상태와 Volume Type 조회 API를 확인하세요."
          return 1
          ;;
      esac
    fi

    request_body=$("${JQ_CMD:-jq}" -n \
      --arg name "$QA_VOLUME_TYPE_NAME" \
      --arg backend "${STORAGE_BACKEND_NAME:-}" '
      {
        volumeType: {
          name: $name,
          description: "test",
          osVolumeTypeAccessIsPublic: true,
          extraSpecs: ({multiattach: "<is> True"} +
            (if $backend == "" then {} else {volume_backend_name: $backend} end))
        }
      }
    ') || {
      cb_step_fail_validate_here "Message" "Volume Type 요청 JSON 생성 실패"
      return 1
    }

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type" -d "$request_body"; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    QA_VOLUME_TYPE_ID=$(safe_jq '.data.volumeType.id // .data.id // .id' "$resp")
    if [[ -z "$QA_VOLUME_TYPE_ID" || "$QA_VOLUME_TYPE_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 Volume Type ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    _cb_prec_append_ids_exports QA_VOLUME_TYPE_ID QA_VOLUME_TYPE_NAME
    if [[ -n "${STORAGE_BACKEND_NAME:-}" && "${STORAGE_BACKEND_NAME}" != "null" ]]; then
      cb_storage_backend_verify_volume_type "$QA_VOLUME_TYPE_ID" "$STORAGE_BACKEND_NAME"
      backend_rc=$?
      case "$backend_rc" in
        0) ;;
        1)
          cb_step_fail_validate_here \
            "Message" "Volume Type 백엔드 반영 불일치" \
            "Expected" "$STORAGE_BACKEND_NAME" \
            "Actual" "${CB_STORAGE_BACKEND_OBSERVED:-없음}"
          return 1
          ;;
        *)
          cb_step_fail_validate_here \
            "Message" "생성된 Volume Type의 백엔드 확인에 실패했습니다." \
            "HTTP" "${CB_STORAGE_BACKEND_LOOKUP_HTTP:-?}"
          return 1
          ;;
      esac
    fi
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$QA_VOLUME_TYPE_NAME" "ID" "$QA_VOLUME_TYPE_ID" \
      "Storage Backend" "${STORAGE_BACKEND_NAME:-미지정}"
    return 0
  }

  # 2. INT-CON-011 — 키페어 생성
  create_keypair() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-Keypair 생성}"
    local resp
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/keypairs" -d '{
      "keypair": {"type":"ssh","name":"'"$KEYPAIR_NAME"'"}
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    if [[ "$resp" == -----BEGIN\ *PRIVATE\ KEY-----* ]]; then
      echo "$resp" > "${KEYPAIR_NAME}.pem"
      chmod 600 "${KEYPAIR_NAME}.pem"
      cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${SAFE_CURL_HTTP_CODE:-200}" \
        "Name" "$KEYPAIR_NAME" "Private key file" "${KEYPAIR_NAME}.pem"
      _cb_prec_append_ids_exports KEYPAIR_NAME
      return 0
    fi
    cb_step_fail_validate "$tc" "$title" "PEM 형식의 개인키 응답이 아닙니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}"
    return 1
  }

  # 3. INT-CON-005 — 인스턴스 유형 생성
  create_flavor() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-Flavor 생성}"
    local resp rc msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/flavors" -d '{
      "flavor":{"name":"'"$FLAVOR_NAME"'","description":"","vcpus":4,"ram":4096,"disk":0,"ephemeral":0,"checked":false}
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    FLAVOR_ID=$(safe_jq '.data.flavor.id // .data.id // .id' "$resp")
    if [[ -z "$FLAVOR_ID" || "$FLAVOR_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 Flavor ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    FLAVOR_ID="$FLAVOR_ID"
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$FLAVOR_NAME" "ID" "$FLAVOR_ID"
    _cb_prec_append_ids_exports FLAVOR_ID FLAVOR_NAME
    return 0
  }

  # 4. INT-CON-005 — 네트워크 QoS 설정 (기본 인스턴스 유형 extraSpecs)
  set_flavor_network_qos() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-네트워크 qos 설정}"
    local resp rc msg
    if [[ -z "${FLAVOR_ID:-}" || "$FLAVOR_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "FLAVOR_ID 없음" "인스턴스 유형 생성 단계를 먼저 완료하세요."
      return 1
    fi
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/flavors/${FLAVOR_ID}/metadata" -d '{
      "extraSpecs": {
        "quota:vif_inbound_average": 2048,
        "quota:vif_inbound_burst": 4096,
        "quota:vif_inbound_peak": 8192,
        "quota:vif_outbound_burst": 2048,
        "quota:vif_outbound_average": 4096,
        "quota:vif_outbound_peak": 8192
      }
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Flavor Name" "${FLAVOR_NAME:--}" "Flavor ID" "$FLAVOR_ID" \
      "vif_inbound_average" "2048" "vif_inbound_burst" "4096" "vif_inbound_peak" "8192" \
      "vif_outbound_average" "4096" "vif_outbound_burst" "2048" "vif_outbound_peak" "8192" \
      "Result" "네트워크 QoS extraSpecs 적용 완료"
    return 0
  }

  # 5. INT-CON-005 — 마이그레이션용 인스턴스 유형 생성
  create_migration_flavor() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-Migration Flavor 생성}"
    local resp rc msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/flavors" -d '{
      "flavor":{"name":"'"$MIG_FLAVOR_NAME"'","description":"","vcpus":12,"ram":12288,"disk":0,"ephemeral":0,"checked":false}
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    MIG_FLAVOR_ID=$(safe_jq '.data.flavor.id' "$resp")
    if [[ -z "$MIG_FLAVOR_ID" || "$MIG_FLAVOR_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 Migration Flavor ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    MIG_FLAVOR_ID="$MIG_FLAVOR_ID"
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$MIG_FLAVOR_NAME" "ID" "$MIG_FLAVOR_ID"
    _cb_prec_append_ids_exports MIG_FLAVOR_ID MIG_FLAVOR_NAME
    return 0
  }

  # 6. INT-CON-005 — 무중단 인스턴스용 인스턴스 유형 생성
  create_nonstop_flavor() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-Non-Stop Flavor 생성}"
    local resp rc msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/flavors" -d '{
      "flavor":{"name":"'"$NONSTOP_FLAVOR_NAME"'","description":"","vcpus":8,"ram":8192,"disk":0,"ephemeral":0,"checked":false}
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    NONSTOP_FLAVOR_ID=$(safe_jq '.data.flavor.id' "$resp")
    if [[ -z "$NONSTOP_FLAVOR_ID" || "$NONSTOP_FLAVOR_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 Non-Stop Flavor ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    NONSTOP_FLAVOR_ID="$NONSTOP_FLAVOR_ID"
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$NONSTOP_FLAVOR_NAME" "ID" "$NONSTOP_FLAVOR_ID"
    _cb_prec_append_ids_exports NONSTOP_FLAVOR_ID NONSTOP_FLAVOR_NAME
    return 0
  }

  # 7. INT-CON-006 — DHCP 네트워크 생성
  create_dhcp_network() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-DHCP Network 생성}"
    local resp rc msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/networks" -d '{
      "network": {
        "name": "'"$DHCP_NETWORK_NAME"'",
        "description": "",
        "projectId": "'"$PROJECT_ID"'",
        "availabilityZoneHints": [],
        "shared": true,
        "routerExternal": false,
        "portSecurityEnabled": true
      }
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    DHCP_NETWORK_ID=$(safe_jq '.data.id // .data.network.id // .id' "$resp")
    if [[ -z "$DHCP_NETWORK_ID" || "$DHCP_NETWORK_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 DHCP Network ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    DHCP_NETWORK_ID="$DHCP_NETWORK_ID"
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$DHCP_NETWORK_NAME" "ID" "$DHCP_NETWORK_ID"
    _cb_prec_append_ids_exports DHCP_NETWORK_ID DHCP_NETWORK_NAME
    return 0
  }

  # 8. INT-CON-006 — STATIC 네트워크 생성
  create_static_network() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-STATIC Network 생성}"
    local resp rc msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/networks" -d '{
      "network": {
        "name": "'"$STATIC_NETWORK_NAME"'",
        "description": "",
        "projectId": "'"$PROJECT_ID"'",
        "availabilityZoneHints": [],
        "shared": true,
        "routerExternal": false,
        "portSecurityEnabled": true
      }
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    STATIC_NETWORK_ID=$(safe_jq '.data.id' "$resp")
    if [[ -z "$STATIC_NETWORK_ID" || "$STATIC_NETWORK_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 STATIC Network ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    STATIC_NETWORK_ID="$STATIC_NETWORK_ID"
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$STATIC_NETWORK_NAME" "ID" "$STATIC_NETWORK_ID"
    _cb_prec_append_ids_exports STATIC_NETWORK_ID STATIC_NETWORK_NAME
    return 0
  }

  # 9. INT-CON-006 — DHCP 서브넷 생성
  create_dhcp_subnet() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-DHCP Subnet 생성}"
    local resp rc msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/subnets" -d '{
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
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    DHCP_SUBNET_ID=$(safe_jq '.data.id' "$resp")
    if [[ -z "$DHCP_SUBNET_ID" || "$DHCP_SUBNET_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 DHCP Subnet ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    DHCP_SUBNET_ID="$DHCP_SUBNET_ID"
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$DHCP_SUBNET_NAME" "ID" "$DHCP_SUBNET_ID"
    _cb_prec_append_ids_exports DHCP_SUBNET_ID DHCP_SUBNET_NAME
    return 0
  }

  # 10. INT-CON-006 — STATIC 서브넷 생성
  create_static_subnet() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-STATIC Subnet 생성}"
    local resp rc msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/subnets" -d '{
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
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    STATIC_SUBNET_ID=$(safe_jq '.data.id' "$resp")
    if [[ -z "$STATIC_SUBNET_ID" || "$STATIC_SUBNET_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 STATIC Subnet ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    STATIC_SUBNET_ID="$STATIC_SUBNET_ID"
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$STATIC_SUBNET_NAME" "ID" "$STATIC_SUBNET_ID"
    _cb_prec_append_ids_exports STATIC_SUBNET_ID STATIC_SUBNET_NAME
    return 0
  }

  # 11. INT-CON-013 — 보안 그룹 생성
  create_security_group() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-Security Group 생성}"
    local resp rc msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/security-groups?ownerProjectId=$PROJECT_ID" -d '{
      "securityGroup": {
        "name": "'"$SG_NAME"'",
        "description": "",
        "projectId": "'"$PROJECT_ID"'"
      }
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    SG_ID=$(safe_jq '.data.securityGroup.id // .data.id // .id' "$resp")
    if [[ -z "$SG_ID" || "$SG_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 Security Group ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    SG_ID="$SG_ID"
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$SG_NAME" "ID" "$SG_ID"
    _cb_prec_append_ids_exports SG_ID SG_NAME
    return 0
  }

  # 12. INT-CON-013 — 보안 그룹 규칙 추가 (ingress ANY)
  create_security_group_rules() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-Security Group Rules 추가 (ingress ANY)}"
    local resp return_code msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/security-group-rules" -d '{
      "securityGroupRule": {
        "ethertype": "IPv4",
        "direction": "ingress",
        "description": "BQA 테스트용 보안그룹 ",
        "securityGroupId": "'"$SG_ID"'",
        "remoteIpPrefix": "0.0.0.0/0"
      }
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    return_code=$(safe_jq '.returnCode' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if cb_step_rc_ok "$return_code"; then
      cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Result" "ingress 0.0.0.0/0 허용 규칙 추가 완료"
      return 0
    fi
    cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "${return_code:-?}" "$msg"
    return 1
  }

  # 13. INT-CON-032 — 라우터 생성
  create_router() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-Router 생성}"
    local resp rc msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/routers" -d '{
      "router": {
        "name": "'"$ROUTER_NAME"'",
        "description": "",
        "projectId": "'"$PROJECT_ID"'",
        "routerExternal": false,
        "availabilityZoneHints": ["nova"]
      }
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    ROUTER_ID=$(safe_jq '.data.router.id // .data.id // .id' "$resp")
    if [[ -z "$ROUTER_ID" || "$ROUTER_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 Router ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    ROUTER_ID="$ROUTER_ID"
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$ROUTER_NAME" "ID" "$ROUTER_ID"
    _cb_prec_append_ids_exports ROUTER_ID ROUTER_NAME
    return 0
  }

  # 14. INT-CON-032 — DHCP 서브넷을 라우터에 연결
  connect_dhcp_subnet_to_router() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-DHCP 서브넷을 라우터에 연결}"
    local resp rc msg port_id
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X PUT "$DOMAIN/network/routers/${ROUTER_ID}/add-router-interface" -d '{
      "subnetId": "'"$DHCP_SUBNET_ID"'",
      "networkId": "'"$DHCP_NETWORK_ID"'"
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    port_id=$(safe_jq '.data.portId' "$resp")
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Port ID" "${port_id:--}" "Result" "DHCP 서브넷 라우터 연결 완료"
    return 0
  }

  # 15. INT-CON-032 — STATIC 서브넷을 라우터에 연결
  connect_static_subnet_to_router() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-STATIC 서브넷을 라우터에 연결}"
    local resp rc msg port_id
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X PUT "$DOMAIN/network/routers/${ROUTER_ID}/add-router-interface" -d '{
      "subnetId": "'"$STATIC_SUBNET_ID"'",
      "networkId": "'"$STATIC_NETWORK_ID"'"
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    port_id=$(safe_jq '.data.portId' "$resp")
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Port ID" "${port_id:--}" "Result" "STATIC 서브넷 라우터 연결 완료"
    return 0
  }

  # 16. INT-CON-015 — STATIC Port 생성
  create_static_port() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-STATIC Port 생성}"
    local resp rc msg port_ip
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/ports" -d '{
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
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    PORT_ID=$(safe_jq '.data.id' "$resp")
    port_ip=$(safe_jq '.data.fixedIps[0].ipAddress' "$resp")
    if [[ -z "$PORT_ID" || "$PORT_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 Port ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    PORT_ID="$PORT_ID"
    STATIC_PORT_IP="$port_ip"
    export STATIC_PORT_IP
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$PORT_NAME" "ID" "$PORT_ID" "IP" "$port_ip"
    _cb_prec_append_ids_exports PORT_ID PORT_NAME STATIC_PORT_IP
    return 0
  }

  # 17. INT-CON-022 — 추가 STATIC 포트 생성
  create_additional_static_port() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-추가 STATIC Port 생성}"
    local resp rc msg port_ip
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/ports" -d '{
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
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    ADDITIONAL_PORT_ID=$(safe_jq '.data.id' "$resp")
    port_ip=$(safe_jq '.data.fixedIps[0].ipAddress' "$resp")
    if [[ -z "$ADDITIONAL_PORT_ID" || "$ADDITIONAL_PORT_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 추가 Port ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    ADDITIONAL_PORT_ID="$ADDITIONAL_PORT_ID"
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$ADDITIONAL_PORT_NAME" "ID" "$ADDITIONAL_PORT_ID" "IP" "$port_ip"
    _cb_prec_append_ids_exports ADDITIONAL_PORT_ID ADDITIONAL_PORT_NAME
    return 0
  }

  # 18. INT-CON-033 — STATIC 포트 IP 기반 Static Route 추가
  add_static_route_to_router() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-Static Route 추가}"
    if [[ -z "$STATIC_PORT_IP" ]]; then
      cb_step_fail_validate "$tc" "$title" "STATIC_PORT_IP가 비어 있습니다"
      return 1
    fi
    if [[ -z "$ROUTER_ID" ]]; then
      cb_step_fail_validate "$tc" "$title" "ROUTER_ID가 비어 있습니다"
      return 1
    fi

    local resp rc msg code
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X PUT "$DOMAIN/network/routers/${ROUTER_ID}/add-extraroutes" -d '{
        "router": {
          "routes": [{
            "destination": "100.100.100.0/24",
            "nexthop": "'"$STATIC_PORT_IP"'"
          }]
        }
      }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    code=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if cb_step_rc_ok "$code"; then
      cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$code" \
        "Destination" "100.100.100.0/24" "Nexthop" "$STATIC_PORT_IP"
      return 0
    fi
    cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "${code:-?}" "$msg"
    return 1
  }

  # 19. INT-CON-037 — 볼륨 그룹 타입 생성
  create_volume_group_type() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-Volume Group Type 생성}"
    local resp rc msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volume-group-types" -d '{
      "groupType": {
        "name": "'"$VOLUME_GROUP_TYPE_NAME"'",
        "description": "",
        "isPublic": true
      }
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    VOLUME_GROUP_TYPE_ID=$(safe_jq '.data.groupType.id' "$resp")
    if [[ -z "$VOLUME_GROUP_TYPE_ID" || "$VOLUME_GROUP_TYPE_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 Volume Group Type ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    VOLUME_GROUP_TYPE_ID="$VOLUME_GROUP_TYPE_ID"
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$VOLUME_GROUP_TYPE_NAME" "ID" "$VOLUME_GROUP_TYPE_ID"
    _cb_prec_append_ids_exports VOLUME_GROUP_TYPE_ID VOLUME_GROUP_TYPE_NAME
    return 0
  }

  # 20. INT-CON-037 — 볼륨 그룹 생성
  create_volume_group() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-Volume Group 생성}"
    local resp rc msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volume-groups?projectId=${PROJECT_ID}" -d '{
      "group": {
        "name": "'"$VOLUME_GROUP_NAME"'",
        "description": "",
        "groupType": "'"$VOLUME_GROUP_TYPE_ID"'",
        "volumeTypes": ["'"$QA_VOLUME_TYPE_ID"'"]
      }
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    VOLUME_GROUP_ID=$(safe_jq '.data.group.id' "$resp")
    if [[ -z "$VOLUME_GROUP_ID" || "$VOLUME_GROUP_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 Volume Group ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    VOLUME_GROUP_ID="$VOLUME_GROUP_ID"
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$VOLUME_GROUP_NAME" "ID" "$VOLUME_GROUP_ID"
    _cb_prec_append_ids_exports VOLUME_GROUP_ID VOLUME_GROUP_NAME
    return 0
  }

  # 21. INT-CON-016 — 이미지 메타데이터 추가 (QEMU 활성화)
  add_image_metadata() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-이미지 메타데이터 추가 (qemu 활성화)}"
    local resp return_code msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/images/${IMAGE_ID}/metadata" -d '{
      "metadata": {
        "hw_require_fsfreeze": "yes",
        "hw_qemu_guest_agent": "yes",
        "os": "Ubuntu",
        "description": "",
        "os_version": "22.04",
        "project_id": "'"$PROJECT_ID"'"
      }
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    return_code=$(safe_jq '.returnCode' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if cb_step_rc_ok "$return_code"; then
      cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Image Name" "${IMAGE_NAME:--}" \
        "hw_require_fsfreeze" "yes" "hw_qemu_guest_agent" "yes" "os" "Ubuntu 22.04" \
        "Result" "이미지 QEMU 메타데이터 적용 완료"
      return 0
    fi
    cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "${return_code:-?}" "$msg"
    return 1
  }

  # try_step 순서 변경 금지 — 위 함수 정의·주석과 동일한 호출 순서 (1–21)
  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }사전조건 리소스 생성 실행 중 — cb_create_preconditions.sh"
  ui_divider thick
  echo ""
  try_step "INT-CON-007" "볼륨 타입 생성" create_volume_type
  try_step "INT-CON-011" "키페어 생성" create_keypair
  try_step "INT-CON-005" "인스턴스 유형 생성" create_flavor
  try_step "INT-CON-005" "네트워크 QoS 설정" set_flavor_network_qos
  try_step "INT-CON-005" "마이그레이션용 인스턴스 유형 생성" create_migration_flavor
  try_step "INT-CON-005" "무중단 인스턴스용 인스턴스 유형 생성" create_nonstop_flavor
  try_step "INT-CON-006" "DHCP 네트워크 생성" create_dhcp_network
  try_step "INT-CON-006" "STATIC 네트워크 생성" create_static_network
  try_step "INT-CON-006" "DHCP 서브넷 생성" create_dhcp_subnet
  try_step "INT-CON-006" "STATIC 서브넷 생성" create_static_subnet
  try_step "INT-CON-013" "보안 그룹 생성" create_security_group
  try_step "INT-CON-013" "보안 그룹 규칙 추가 (ingress ANY)" create_security_group_rules
  try_step "INT-CON-032" "라우터 생성" create_router
  try_step "INT-CON-032" "DHCP 서브넷을 라우터에 연결" connect_dhcp_subnet_to_router
  try_step "INT-CON-032" "STATIC 서브넷을 라우터에 연결" connect_static_subnet_to_router
  try_step "INT-CON-015" "STATIC Port 생성" create_static_port
  try_step "INT-CON-022" "추가 STATIC 포트 생성" create_additional_static_port
  try_step "INT-CON-033" "STATIC 포트 IP 기반 Static Route 추가" add_static_route_to_router
  try_step "INT-CON-037" "볼륨 그룹 타입 생성" create_volume_group_type
  try_step "INT-CON-037" "볼륨 그룹 생성" create_volume_group
  try_step "INT-CON-016" "이미지 메타데이터 추가 (QEMU 활성화)" add_image_metadata

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_PRECONDITIONS" "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"

  if [[ $fail -eq 0 ]]; then
    return 0
  fi
  return 1
}
