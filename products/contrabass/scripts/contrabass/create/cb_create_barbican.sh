#!/bin/bash
# Contrabass Barbican — SSL 인증서 업로드 및 TERMINATED_HTTPS 로드밸런서 생성

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_CONFIG_DIR:-${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config}/ids/ids.contrabass.env"

CB_CREATE_TITLE_BARBICAN="Barbican SSL 인증서 업로드"

if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$CB_COMMON_DIR/cb_common.sh"
fi
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$CB_COMMON_DIR/cb_step_common.sh"
source "$CB_COMMON_DIR/cb_step_report.inc.sh"

CB_REPORT_DIR="${AU_RUNTIME_ROOT:-$(cd "$_ROOT/../.." && pwd)}/report/hooks/contrabass"
# shellcheck source=/dev/null
[[ -f "$CB_REPORT_DIR/cb_tc_report_hooks.sh" ]] && source "$CB_REPORT_DIR/cb_tc_report_hooks.sh"

# Barbican 시나리오: try_step · tee 로그 · ids.contrabass.env(단계 성공 시 append)
create_barbican_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_barbican_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"
  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  source "$CB_COMMON_DIR/cb_try_step.inc.sh"
  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin barbican || return $?
  fi

  # 같은 세션 재실행 시 이전 일괄 대기 결과 재사용 방지
  unset _BARBICAN_BATCH_ACTIVE_WAIT_DONE CB_WAIT_FINAL_STATUSES \
    CB_WAIT_SUCCESS_COUNT CB_WAIT_FAILURE_COUNT 2>/dev/null || true

  local CERT_FILE="${CB_CONFIG_DIR:-$_ROOT/config}/certs/server.pfx"

  TS=$(date +%y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  BARBICAN_INSTANCE1_NAME="${prefix}barbican1-$TS"
  BARBICAN_INSTANCE2_NAME="${prefix}barbican2-$TS"
  BARBICAN_LB_NAME="${prefix}barbican-lb-$TS"
  BARBICAN_LISTENER_NAME="${prefix}barbican-listener-$TS"
  BARBICAN_POOL_NAME="${prefix}barbican-pool-$TS"
  BARBICAN_HEALTH_MONITOR_NAME="${prefix}barbican-health-$TS"
  BARBICAN_SECRET_NAME="${prefix}ssl-cert-$TS"
  BARBICAN_POOL_MEMBER1_NAME="${prefix}barbican-m1-$TS"
  BARBICAN_POOL_MEMBER2_NAME="${prefix}barbican-m2-$TS"

  cb_reload_precondition_shared_ids
  cb_resolve_volume_type_from_precondition

  cb_step_require_env_vars "Barbican 사전조건" \
    FLAVOR_ID DHCP_NETWORK_ID DHCP_SUBNET_ID SG_ID SG_NAME VOLUME_TYPE_ID IMAGE_ID || {
    if declare -F cb_tc_report_finish >/dev/null 2>&1; then
      cb_tc_report_finish
    fi
    cb_step_log_restore_stdout
    return 1
  }

  local _cb_barbican_ids_header_done=0
  _cb_barbican_append_ids_exports() {
    cb_append_ids_exports_incremental \
      "Barbican 리소스 (단계 성공 시 기록)" \
      _cb_barbican_ids_header_done \
      "$@"
  }

  _cb_az_json_pair() {
    if [[ -n "${AVAILABILITY_ZONE:-}" && "${AVAILABILITY_ZONE}" != "null" ]]; then
      printf '"availabilityZone": "%s",' "$AVAILABILITY_ZONE"
    fi
  }

  # DHCP 인스턴스 POST → id/name 설정 · ids append
  _barbican_post_dhcp_server() {
    local id_var="$1" name_var="$2" id_fail_msg="$3"
    local -n out_id=$id_var out_name=$name_var
    local req_name="${!name_var}"
    local resp rc msg server_id server_name

    cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-server create}" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        '"$(_cb_az_json_pair)"'
        "name": "'"$req_name"'",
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
        "configDrive": true,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {}
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    server_name=$(safe_jq '.data.server.name // .data.name // empty' "$resp")
    [[ -z "$server_name" || "$server_name" == "null" ]] && server_name="$req_name"
    if [[ -z "$server_id" || "$server_id" == "null" ]]; then
      cb_step_fail_validate_here "$id_fail_msg" \
        "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "Name: ${req_name:-}"
      return 1
    fi
    out_id="$server_id"
    out_name="$server_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${out_name:-}" "ID" "$server_id"
    _cb_barbican_append_ids_exports "$id_var" "$name_var"
    return 0
  }

  # GET /compute/servers/{id} — 응답을 nameref에, returnCode 검증
  _barbican_get_server() {
    local -n _out_resp=$1
    local _instance_id="$2"
    local _resp _rc

    cb_step_safe_curl_into _resp "" "${CURL_OPTS[@]}" \
      -X GET "$DOMAIN/compute/servers/$_instance_id" \
      || { cb_step_fail_after_safe_curl "$_resp"; return 1; }

    _rc=$(safe_jq '.returnCode // empty' "$_resp")
    if [[ -n "$_rc" ]] && ! cb_step_rc_ok "$_rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$_rc" \
        "$(safe_jq '.message // .data.message // empty' "$_resp")"
      return 1
    fi
    _out_resp="$_resp"
    return 0
  }

  # 1. INT-CON-051 — 로컬 인증서 파일 확인
  check_local_certificate() {
    if [[ ! -f "$CERT_FILE" ]]; then
      cb_step_fail_validate_here "인증서 파일이 존재하지 않습니다" \
        "Path" "$CERT_FILE" "Hint" "config/certs/server.pfx 배치"
      return 1
    fi

    local file_size
    file_size=$(stat -f%z "$CERT_FILE" 2>/dev/null || stat -c%s "$CERT_FILE" 2>/dev/null || echo "0")
    if [[ $file_size -eq 0 ]]; then
      cb_step_fail_validate_here "인증서 파일이 비어있습니다" "Path" "$CERT_FILE"
      return 1
    fi

    cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "Path" "$CERT_FILE" "Size" "${file_size} bytes"
    return 0
  }

  # 2. INT-CON-051 — SSL 인증서 업로드 (Barbican)
  upload_ssl_certificate() {
    local expiration_date resp return_code secret_ref secret_id
    local curl_cmd="${CURL_PATH:-curl}"
    local -a multipart_opts
    local http_response http_code http_body curl_stderr="" stderr_file curl_rc=0

    if [[ "$(uname)" == "Darwin" ]]; then
      expiration_date=$(date -v+1y -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date -u -d "+1 year" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null)
    else
      expiration_date=$(date -u -d "+1 year" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date -v+1y -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null)
    fi

    multipart_opts=(
      -X POST -k
      -H "X-Project-Id: $PROJECT_ID"
      -H "X-Provider-Id: $PROVIDER_ID"
    )
    if [[ -n "$ACCESS_TOKEN" ]]; then
      multipart_opts+=(-H "Authorization: Bearer $ACCESS_TOKEN")
    elif [[ -n "$AUTH_COOKIE" ]]; then
      multipart_opts+=(-H "Cookie: $AUTH_COOKIE")
    fi
    multipart_opts+=(
      -F "file=@${CERT_FILE}"
      -F "name=${BARBICAN_SECRET_NAME}"
      -F "expiration=${expiration_date}"
    )

    stderr_file=$(mktemp 2>/dev/null) || stderr_file="/dev/null"
    http_response=$("$curl_cmd" -s -L -w "\n%{http_code}" "${multipart_opts[@]}" \
      "$DOMAIN/key-manager/secret/file" 2>"$stderr_file") || curl_rc=$?
    if [[ "$stderr_file" != /dev/null ]]; then
      [[ -s "$stderr_file" ]] && curl_stderr=$(<"$stderr_file")
      rm -f "$stderr_file" 2>/dev/null || true
    fi

    http_code=$(printf '%s' "$http_response" | tail -n1)
    http_body=$(printf '%s' "$http_response" | sed '$d')
    _cb_step_persist_http_code "${http_code:-}"
    resp="$http_body"

    if [[ $curl_rc -ne 0 ]] || ! [[ "$http_code" =~ ^[0-9]{3}$ ]] || (( http_code < 200 || http_code >= 300 )); then
      _cb_step_http_stderr_dump_failure "${CB_TRY_STEP_TITLE:-SSL 인증서 업로드}" "${http_code:-}" "$http_body" "$curl_stderr"
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi

    return_code=$(safe_jq '.returnCode // empty' "$resp")
    if [[ -n "$return_code" ]] && ! cb_step_rc_ok "$return_code"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" \
        "$(safe_jq '.message // .data.message // empty' "$resp")"
      return 1
    fi

    secret_ref=$(safe_jq '.data.secretRef // empty' "$resp")
    if [[ -z "$secret_ref" || "$secret_ref" == "null" ]]; then
      cb_step_fail_validate_here "응답에 secretRef 없음" \
        "returnCode: ${return_code:-?}" "Response: ${resp:0:200}"
      return 1
    fi

    secret_id=$(echo "$secret_ref" | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1)
    BARBICAN_SECRET_REF="$secret_ref"
    [[ -n "$secret_id" ]] && BARBICAN_SECRET_ID="$secret_id"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${return_code:-200}" \
      "Name" "$BARBICAN_SECRET_NAME" "ID" "${BARBICAN_SECRET_ID:-—}" \
      "Secret Ref" "$BARBICAN_SECRET_REF" "Expiration" "$expiration_date"

    _cb_barbican_append_ids_exports BARBICAN_SECRET_ID BARBICAN_SECRET_NAME
    return 0
  }

  # 3. INT-CON-051 — Barbican 인스턴스 1 생성 (DHCP)
  create_barbican_instance1() {
    _barbican_post_dhcp_server BARBICAN_INSTANCE1_ID BARBICAN_INSTANCE1_NAME \
      "Barbican 인스턴스 1 ID 없음 또는 null"
  }

  # 4. INT-CON-051 — Barbican 인스턴스 2 생성 (DHCP)
  create_barbican_instance2() {
    _barbican_post_dhcp_server BARBICAN_INSTANCE2_ID BARBICAN_INSTANCE2_NAME \
      "Barbican 인스턴스 2 ID 없음 또는 null"
  }

  # 인스턴스 1·2 일괄 POST (try_step은 여기서 호출)
  create_all_barbican_instances() {
    try_step "INT-CON-051" "Barbican 인스턴스 1 생성 (DHCP)" create_barbican_instance1 || return 1
    try_step "INT-CON-051" "Barbican 인스턴스 2 생성 (DHCP)" create_barbican_instance2 || return 1
  }

  # CB_WAIT_FINAL_STATUSES(id:status;) → status
  _cb_barbican_status_from_wait_final() {
    local want_id="$1" entry _saved_ifs="$IFS"
    [[ -z "${CB_WAIT_FINAL_STATUSES:-}" || -z "$want_id" ]] && return 1
    IFS=';'
    for entry in $CB_WAIT_FINAL_STATUSES; do
      [[ -z "$entry" ]] && continue
      if [[ "$entry" == "$want_id:"* ]]; then
        IFS="$_saved_ifs"
        printf '%s' "${entry#*:}"
        return 0
      fi
    done
    IFS="$_saved_ifs"
    return 1
  }

  # 인스턴스 2대 ACTIVE 일괄 poll — 세션당 1회
  _cb_barbican_run_batch_active_wait_once() {
    [[ "${_BARBICAN_BATCH_ACTIVE_WAIT_DONE:-}" == "1" ]] && return 0

    local _id
    for _id in "$BARBICAN_INSTANCE1_ID" "$BARBICAN_INSTANCE2_ID"; do
      if [[ -z "$_id" || "$_id" == "null" ]]; then
        cb_step_fail_validate_here "일괄 ACTIVE 확인: 인스턴스 ID 없음" \
          "앞 단계(일괄 생성) 성공 여부를 확인하세요"
        return 1
      fi
    done

    cb_wait_resources_settled \
      "Barbican 인스턴스 2대" \
      "$BARBICAN_INSTANCE1_ID,$BARBICAN_INSTANCE2_ID" \
      "$DOMAIN/compute/servers/%s" \
      ".data.server.status" \
      "ACTIVE" \
      "ERROR" \
      "${TIMEOUT_VM_BATCH_ACTIVE:-600}" \
      "$(_cb_poll_interval_sec)"

    _BARBICAN_BATCH_ACTIVE_WAIT_DONE=1
    return 0
  }

  _cb_barbican_emit_active_summary_table() {
    local -a _roles=("INST1" "INST2")
    local -a _ids=("$BARBICAN_INSTANCE1_ID" "$BARBICAN_INSTANCE2_ID")
    local -a _names=("$BARBICAN_INSTANCE1_NAME" "$BARBICAN_INSTANCE2_NAME")
    local i st

    echo "📄 ACTIVE 확인 결과"
    printf '   %-4s %-8s %-34s %s\n' "#" "Role" "Name" "Status"
    for ((i = 0; i < 2; i++)); do
      st=$(_cb_barbican_status_from_wait_final "${_ids[$i]}") || st="?"
      [[ -z "$st" ]] && st="?"
      printf '   %-4s %-8s %-34s %s\n' "$((i + 1))" "${_roles[$i]}" "${_names[$i]:-?}" "$st"
    done
    printf '   %-4s %-8s %s\n' "" "Summary" "${CB_WAIT_SUCCESS_COUNT:-0}/2 ACTIVE"
    echo ""
  }

  _cb_barbican_assert_instance_active() {
    local instance_id="$1" instance_name="$2" st

    if [[ "${_BARBICAN_BATCH_ACTIVE_WAIT_DONE:-}" != "1" ]]; then
      cb_step_fail_validate_here "일괄 ACTIVE 확인 — poll 미완료" \
        "앞 단계(일괄 ACTIVE 대기) 성공 여부를 확인하세요."
      return 1
    fi

    st=$(_cb_barbican_status_from_wait_final "$instance_id") || st=""
    if [[ "$st" == "ACTIVE" ]]; then
      cb_step_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}"
      return 0
    fi

    cb_step_fail_validate_here "인스턴스 ACTIVE 확인 실패 (Name: ${instance_name:-?})" \
      "Status: ${st:-?} | Details: ${CB_WAIT_FINAL_STATUSES:-}"
    return 1
  }

  # 5. INT-CON-051 — Barbican 인스턴스 1 ACTIVE 확인
  wait_barbican_instance1_active() {
    _cb_barbican_assert_instance_active "$BARBICAN_INSTANCE1_ID" "$BARBICAN_INSTANCE1_NAME"
  }

  # 6. INT-CON-051 — Barbican 인스턴스 2 ACTIVE 확인
  wait_barbican_instance2_active() {
    _cb_barbican_assert_instance_active "$BARBICAN_INSTANCE2_ID" "$BARBICAN_INSTANCE2_NAME"
  }

  # LB 생성 전 2대 IP resolve (try_step 없음)
  _barbican_resolve_instance_ips() {
    if [[ -z "$BARBICAN_INSTANCE1_ID" || "$BARBICAN_INSTANCE1_ID" == "null" ]] || \
       [[ -z "$BARBICAN_INSTANCE2_ID" || "$BARBICAN_INSTANCE2_ID" == "null" ]]; then
      cb_step_fail_validate_here "인스턴스 ID 없음 — 생성 단계를 확인하세요."
      return 1
    fi

    local resp
    _barbican_get_server resp "$BARBICAN_INSTANCE1_ID" || return 1
    BARBICAN_INSTANCE1_IP=$(safe_jq '.data.server.network.addresses[0].addr' "$resp")
    _barbican_get_server resp "$BARBICAN_INSTANCE2_ID" || return 1
    BARBICAN_INSTANCE2_IP=$(safe_jq '.data.server.network.addresses[0].addr' "$resp")

    if [[ -n "$BARBICAN_INSTANCE1_IP" && "$BARBICAN_INSTANCE1_IP" != "null" ]] && \
       [[ -n "$BARBICAN_INSTANCE2_IP" && "$BARBICAN_INSTANCE2_IP" != "null" ]]; then
      return 0
    fi
    cb_step_fail_validate_here "인스턴스 IP 추출 실패" \
      "Instance 1 IP: ${BARBICAN_INSTANCE1_IP:-?}" \
      "Instance 2 IP: ${BARBICAN_INSTANCE2_IP:-?}"
    return 1
  }

  # 7. INT-CON-051 — SSL 로드밸런서 생성 (TERMINATED_HTTPS)
  create_barbican_load_balancer() {
    if [[ -z "$BARBICAN_SECRET_REF" || "$BARBICAN_SECRET_REF" == "null" ]]; then
      cb_step_fail_validate_here "SSL 인증서 Secret Ref 없음 — 업로드 단계를 확인하세요."
      return 1
    fi
    if [[ -z "$BARBICAN_INSTANCE1_IP" || "$BARBICAN_INSTANCE1_IP" == "null" ]] || \
       [[ -z "$BARBICAN_INSTANCE2_IP" || "$BARBICAN_INSTANCE2_IP" == "null" ]]; then
      cb_step_fail_validate_here "백엔드 IP 없음 — 인스턴스 IP resolve를 확인하세요."
      return 1
    fi

    local resp rc msg lb_id
    cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-load balancer create}" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/load-balancer/loadbalancers" -d '{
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
          "name": "'"$BARBICAN_LISTENER_NAME"'",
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
          "name": "'"$BARBICAN_POOL_NAME"'",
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
            "name": "'"$BARBICAN_POOL_MEMBER1_NAME"'",
            "weight": 1,
            "adminStateUp": true,
            "address": "'"$BARBICAN_INSTANCE1_IP"'",
            "protocolPort": "80",
            "backup": false,
            "instanceId": "'"$BARBICAN_INSTANCE1_ID"'"
          },
          {
            "name": "'"$BARBICAN_POOL_MEMBER2_NAME"'",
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
          "name": "'"$BARBICAN_HEALTH_MONITOR_NAME"'",
          "type": "HTTP",
          "adminStateUp": true,
          "maxRetries": 3,
          "maxRetriesDown": 3,
          "delay": 5,
          "timeout": 5
        }
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    lb_id=$(safe_jq '.data.loadbalancer.id // .data.id // .loadbalancer.id // .id' "$resp")
    if [[ -z "$lb_id" || "$lb_id" == "null" ]]; then
      cb_step_fail_validate_here "로드밸런서 ID 없음 또는 null"
      return 1
    fi
    BARBICAN_LOAD_BALANCER_ID="$lb_id"

    cb_step_poll_lb_until_ready "$BARBICAN_LOAD_BALANCER_ID" "SSL 로드밸런서 ACTIVE 대기" 1 || return 1

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$BARBICAN_LB_NAME" "ID" "$BARBICAN_LOAD_BALANCER_ID"
    _cb_barbican_append_ids_exports BARBICAN_LOAD_BALANCER_ID BARBICAN_LB_NAME
    return 0
  }

  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Barbican 리소스 생성 실행 중 — cb_create_barbican.sh"
  ui_divider thick
  echo ""

  # INT-CON-051 — try_step 실행 (순서·의존성 고정)
  try_step "INT-CON-051" "로컬 인증서 파일 확인" check_local_certificate
  try_step "INT-CON-051" "SSL 인증서 업로드 (Barbican)" upload_ssl_certificate

  ui_divider thin --color light_blue
  echo -e "${LIGHT_BLUE:-}${BOLD:-}🚀 [일괄 생성] Barbican 인스턴스 2대 생성 요청 (POST)${NC:-}"
  echo ""
  ui_divider thin
  export CB_STEP_SKIP_LEADING_DIVIDER=1
  create_all_barbican_instances
  unset CB_STEP_SKIP_LEADING_DIVIDER 2>/dev/null || true
  ui_divider thin --color light_blue
  echo ""

  ui_divider thin --color light_blue
  echo -e "${LIGHT_BLUE:-}${BOLD:-}🚀 [일괄 대기] Barbican 인스턴스 2대 ACTIVE 상태 확인 (GET)${NC:-}"
  _cb_barbican_run_batch_active_wait_once
  if [[ "${_BARBICAN_BATCH_ACTIVE_WAIT_DONE:-}" == "1" ]]; then
    _cb_barbican_emit_active_summary_table
  fi
  export CB_STEP_SKIP_TRY_STEP_HEADER=1 _CB_PASS_BATCH_CONTINUOUS=1
  try_step "INT-CON-051" "Barbican 인스턴스 1 ACTIVE 확인" wait_barbican_instance1_active
  try_step "INT-CON-051" "Barbican 인스턴스 2 ACTIVE 확인" wait_barbican_instance2_active
  unset CB_STEP_SKIP_TRY_STEP_HEADER _CB_PASS_BATCH_CONTINUOUS 2>/dev/null || true
  ui_divider thin --color light_blue
  echo ""

  _barbican_resolve_instance_ips || return 1
  try_step "INT-CON-051" "SSL 로드밸런서 생성 (TERMINATED_HTTPS)" create_barbican_load_balancer

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_BARBICAN" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"

  (( fail > 0 )) && return 1
  return 0
}
