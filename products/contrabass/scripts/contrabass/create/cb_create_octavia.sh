#!/bin/bash
# Contrabass Octavia 리소스 생성 (LB 백엔드 인스턴스·분산처리 LB·임계치/스케일 LB)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
# 단계 성공 시 ID·이름 기록 파일
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config/ids/ids.contrabass.env"

CB_CREATE_TITLE_OCTAVIA="Octavia (로드밸런서) 리소스 생성"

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

CB_REPORT_DIR="$(cd "$_ROOT/../.." && pwd)/report/product-script/contrabass"
# shellcheck source=/dev/null
[[ -f "$CB_REPORT_DIR/cb_tc_report_hooks.sh" ]] && source "$CB_REPORT_DIR/cb_tc_report_hooks.sh"

# 폴링 간격·시도 횟수 (환경변수로 덮어쓰기 가능; 0 이하는 기본값)
_octavia_poll_positive_int() {
  local val="${1:-}" default="${2:-1}"
  [[ "$val" =~ ^[1-9][0-9]*$ ]] && printf '%s' "$val" || printf '%s' "$default"
}

OCTAVIA_POLL_INTERVAL="$(_octavia_poll_positive_int "${OCTAVIA_POLL_INTERVAL:-}" 5)"
OCTAVIA_INSTANCE_ACTIVE_POLL_ATTEMPTS="$(_octavia_poll_positive_int "${OCTAVIA_INSTANCE_ACTIVE_POLL_ATTEMPTS:-}" 60)"

# Octavia 시나리오: try_step·tee 로그·ids.contrabass.env(단계 성공 시 append)
create_octavia_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_octavia_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  # fd 3·4: 원래 stdout·stderr 보관 — TC 리포트 프롬프트·FAIL 오류 블록(stderr)도 로그에 기록
  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  source "$CB_COMMON_DIR/cb_try_step.inc.sh"
  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin octavia || return $?
  fi

  TS=$(date +%y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  # POST 요청용 리소스 이름 (인스턴스·LB·리스너·풀·헬스모니터)
  OCTAVIA_INSTANCE1_NAME="${prefix}lb1-$TS"
  OCTAVIA_INSTANCE2_NAME="${prefix}lb2-$TS"
  OCTAVIA_INSTANCE3_NAME="${prefix}scale-$TS"
  LB_NAME="${prefix}lb-dist-$TS"
  LB_NAME2="${prefix}lb-threshold-$TS"
  OCTAVIA_LISTENER_NAME="${prefix}lb-listener-$TS"
  OCTAVIA_POOL1_NAME="${prefix}lb-pool-dist-$TS"
  OCTAVIA_HEALTH_MONITOR_NAME="${prefix}lb-health-$TS"
  OCTAVIA_LISTENER2_NAME="${prefix}lb-listener-threshold-$TS"
  OCTAVIA_POOL2_NAME="${prefix}lb-pool-threshold-$TS"
  OCTAVIA_HEALTH_MONITOR2_NAME="${prefix}lb-health-threshold-$TS"

  cb_reload_precondition_shared_ids
  cb_resolve_volume_type_from_precondition

  # 사전조건·OpenStack env 검증
  cb_step_require_env_vars "Octavia 사전조건" \
    FLAVOR_ID DHCP_NETWORK_ID DHCP_SUBNET_ID SG_ID SG_NAME VOLUME_TYPE_ID IMAGE_ID || {
    if declare -F cb_tc_report_finish >/dev/null 2>&1; then
      cb_tc_report_finish
    fi
    cb_step_log_restore_stdout
    return 1
  }

  local _cb_octavia_ids_header_done=0
  # ids.contrabass.env 에 성공 스텝 변수만 append (%q)
  _cb_octavia_append_ids_exports() {
    [[ -n "${IDS_FILE:-}" ]] || return 0
    local var _v
    mkdir -p "$(dirname "$IDS_FILE")"
    if [[ "${_cb_octavia_ids_header_done:-0}" -eq 0 ]]; then
      echo "" >> "$IDS_FILE"
      echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
      echo "# Octavia 리소스 (단계 성공 시 기록) $(date '+%Y-%m-%d %H:%M:%S')" >> "$IDS_FILE"
      _cb_octavia_ids_header_done=1
    fi
    for var in "$@"; do
      _v="${!var-}"
      [[ -z "$_v" ]] && continue
      printf 'export %s=%q\n' "$var" "$_v" >> "$IDS_FILE"
    done
  }

  # try_step 단계에서 호출하는 내부 헬퍼

  # 인스턴스 ID 검증 후 ACTIVE 폴링
  _octavia_poll_instance_until_active() {
    local id="$1" name="$2" err_label="$3"
    [[ -z "$id" || "$id" == "null" ]] && { cb_step_fail_validate_here "${err_label} 없음"; return 1; }
    unset CB_STEP_SERVER_POLL_UI CB_STEP_SERVER_POLL_TITLE CB_STEP_SERVER_POLL_PASS_NOTE \
      CB_STEP_SERVER_POLL_FAIL_MSG 2>/dev/null || true
    export CB_STEP_POLL_OUTCOME=pass
    export CB_STEP_POLL_INDENT=0
    export CB_STEP_SERVER_POLL_FAIL_ON_ERROR=1
    unset CB_STEP_SERVER_POLL_BREAK_ON_ERROR 2>/dev/null || true
    local attempts interval
    attempts="$(_octavia_poll_positive_int "${OCTAVIA_INSTANCE_ACTIVE_POLL_ATTEMPTS}" 60)"
    interval="$(_octavia_poll_positive_int "$OCTAVIA_POLL_INTERVAL" 5)"
    cb_step_poll_server_until_status "$id" ACTIVE "${name:-?}" $(( attempts * interval )) "$interval" \
      "${err_label} — 앞 단계(생성) 성공 여부를 확인하세요."
  }

  # DHCP·이미지 부트 인스턴스 POST 공통 (userData 빈 문자열)
  _octavia_post_dhcp_server() {
    local id_var="$1" name_var="$2" req_name="$3" curl_label="$4" id_fail_msg="$5"
    local -n out_id=$id_var out_name=$name_var
    local resp rc msg server_id server_name

    cb_step_safe_curl_into resp "$curl_label" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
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
    _cb_octavia_append_ids_exports "$id_var" "$name_var"
    return 0
  }

  # LB 생성 응답 returnCode·loadbalancer ID 검증 후 결과 출력
  _octavia_post_lb_common_checks() {
    local resp="$1" rc msg lb_id lb_name
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    lb_id=$(safe_jq '.data.loadbalancer.id // .data.id // .loadbalancer.id // .id' "$resp")
    lb_name="$2"
    if [[ -n "$lb_id" && "$lb_id" != "null" ]]; then
      printf -v "$3" '%s' "$lb_id"
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Name" "$lb_name" "ID" "$lb_id"
      return 0
    fi
    cb_step_fail_validate_here "로드밸런서 ID 없음 또는 null" \
      "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "Name: ${lb_name:-}"
    return 1
  }

  # --- try_step 단계 (1–9): INT-CON-035 분산 LB · INT-CON-036 임계치/스케일 LB ---

  # 1. INT-CON-035 — Octavia 인스턴스 1 생성 (LB 백엔드 1)
  create_octavia_instance1() {
    _octavia_post_dhcp_server OCTAVIA_INSTANCE1_ID OCTAVIA_INSTANCE1_NAME \
      "$OCTAVIA_INSTANCE1_NAME" "Octavia 인스턴스 1 생성 (DHCP)" \
      "Octavia 인스턴스 1 ID 없음 또는 null"
  }

  # 2. INT-CON-035 — Octavia 인스턴스 1 ACTIVE 대기
  wait_octavia_instance1_active() {
    _octavia_poll_instance_until_active "$OCTAVIA_INSTANCE1_ID" "$OCTAVIA_INSTANCE1_NAME" "OCTAVIA_INSTANCE1_ID"
  }

  # 3. INT-CON-035 — Octavia 인스턴스 2 생성 (LB 백엔드 2)
  create_octavia_instance2() {
    _octavia_post_dhcp_server OCTAVIA_INSTANCE2_ID OCTAVIA_INSTANCE2_NAME \
      "$OCTAVIA_INSTANCE2_NAME" "Octavia 인스턴스 2 생성 (DHCP)" \
      "Octavia 인스턴스 2 ID 없음 또는 null"
  }

  # 4. INT-CON-035 — Octavia 인스턴스 2 ACTIVE 대기
  wait_octavia_instance2_active() {
    _octavia_poll_instance_until_active "$OCTAVIA_INSTANCE2_ID" "$OCTAVIA_INSTANCE2_NAME" "OCTAVIA_INSTANCE2_ID"
  }

  # 5. INT-CON-036 — Octavia 인스턴스 3 생성 (임계치/스케일 정책용)
  create_octavia_instance3() {
    _octavia_post_dhcp_server OCTAVIA_INSTANCE3_ID OCTAVIA_INSTANCE3_NAME \
      "$OCTAVIA_INSTANCE3_NAME" "Octavia 인스턴스 3 생성 (임계치용)" \
      "Octavia 인스턴스 3 ID 없음 또는 null"
  }

  # 6. INT-CON-036 — Octavia 인스턴스 3 ACTIVE 대기
  wait_octavia_instance3_active() {
    _octavia_poll_instance_until_active "$OCTAVIA_INSTANCE3_ID" "$OCTAVIA_INSTANCE3_NAME" "OCTAVIA_INSTANCE3_ID"
  }

  # GET /compute/servers/{id} — 응답 본문을 $1(nameref)에, returnCode 검증
  _octavia_get_server() {
    local -n _out_resp=$1
    local _instance_id="$2" _curl_label="$3"
    local _resp _rc _msg

    cb_step_safe_curl_into _resp "$_curl_label" "${CURL_OPTS[@]}" \
      -X GET "$DOMAIN/compute/servers/$_instance_id" \
      || { cb_step_fail_after_safe_curl "$_resp"; return 1; }

    _rc=$(safe_jq '.returnCode // empty' "$_resp")
    _msg=$(safe_jq '.message // .data.message // empty' "$_resp")
    if [[ -n "$_rc" ]] && ! cb_step_rc_ok "$_rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$_rc" "$_msg"
      return 1
    fi
    _out_resp="$_resp"
    return 0
  }

  # 7. INT-CON-035 — 인스턴스 IP 주소 조회
  get_octavia_instance_ips() {
    if [[ -z "$OCTAVIA_INSTANCE1_ID" || "$OCTAVIA_INSTANCE1_ID" == "null" ]] || \
       [[ -z "$OCTAVIA_INSTANCE2_ID" || "$OCTAVIA_INSTANCE2_ID" == "null" ]] || \
       [[ -z "$OCTAVIA_INSTANCE3_ID" || "$OCTAVIA_INSTANCE3_ID" == "null" ]]; then
      cb_step_fail_validate_here "인스턴스 ID 없음 — 생성 단계를 확인하세요."
      return 1
    fi

    local resp1 resp2 resp3 rc
    local _az_note="" _hv_note=""

    _octavia_get_server resp1 "$OCTAVIA_INSTANCE1_ID" "인스턴스 1 상세 조회" || return 1
    OCTAVIA_INSTANCE1_IP=$(safe_jq '.data.server.network.addresses[0].addr' "$resp1")

    _octavia_get_server resp2 "$OCTAVIA_INSTANCE2_ID" "인스턴스 2 IP 조회" || return 1
    OCTAVIA_INSTANCE2_IP=$(safe_jq '.data.server.network.addresses[0].addr' "$resp2")

    _octavia_get_server resp3 "$OCTAVIA_INSTANCE3_ID" "인스턴스 3 상세 조회 (임계치용)" || return 1
    rc=$(safe_jq '.returnCode // empty' "$resp3")

    OCTAVIA_AVAILABILITY_ZONE=$(safe_jq '.data.server.osExtAzAvailabilityZone' "$resp3")
    OCTAVIA_HYPERVISOR_HOSTNAME=$(safe_jq '.data.server.osExtSrvAttrHost' "$resp3")
    OCTAVIA_INSTANCE3_IP=$(safe_jq '.data.server.network.addresses[0].addr' "$resp3")

    if [[ -z "$OCTAVIA_AVAILABILITY_ZONE" || "$OCTAVIA_AVAILABILITY_ZONE" == "null" ]]; then
      OCTAVIA_AVAILABILITY_ZONE="${AVAILABILITY_ZONE:-nova01}"
      _az_note="(기본값)"
    fi
    if [[ -z "$OCTAVIA_HYPERVISOR_HOSTNAME" || "$OCTAVIA_HYPERVISOR_HOSTNAME" == "null" ]]; then
      OCTAVIA_HYPERVISOR_HOSTNAME="${HYPERVISOR_HOSTNAME:-rack4-6-con2}"
      _hv_note="(기본값)"
    fi

    if [[ -n "$OCTAVIA_INSTANCE1_IP" && "$OCTAVIA_INSTANCE1_IP" != "null" ]] && \
       [[ -n "$OCTAVIA_INSTANCE2_IP" && "$OCTAVIA_INSTANCE2_IP" != "null" ]] && \
       [[ -n "$OCTAVIA_INSTANCE3_IP" && "$OCTAVIA_INSTANCE3_IP" != "null" ]]; then
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Instance 1 IP" "$OCTAVIA_INSTANCE1_IP" "Instance 2 IP" "$OCTAVIA_INSTANCE2_IP" \
        "Instance 3 IP" "$OCTAVIA_INSTANCE3_IP" \
        "Availability Zone" "${OCTAVIA_AVAILABILITY_ZONE}${_az_note}" \
        "Hypervisor" "${OCTAVIA_HYPERVISOR_HOSTNAME}${_hv_note}"
      _cb_octavia_append_ids_exports \
        OCTAVIA_INSTANCE1_IP OCTAVIA_INSTANCE2_IP OCTAVIA_INSTANCE3_IP
      return 0
    fi
    cb_step_fail_validate_here "인스턴스 IP 추출 실패" \
      "Instance 1 IP: ${OCTAVIA_INSTANCE1_IP:-?}" \
      "Instance 2 IP: ${OCTAVIA_INSTANCE2_IP:-?}" \
      "Instance 3 IP: ${OCTAVIA_INSTANCE3_IP:-?}"
    return 1
  }

  # 8. INT-CON-035 — 로드밸런서 생성 (분산처리 LB)
  create_load_balancer() {
    if [[ -z "$OCTAVIA_INSTANCE1_IP" || "$OCTAVIA_INSTANCE1_IP" == "null" ]] || \
       [[ -z "$OCTAVIA_INSTANCE2_IP" || "$OCTAVIA_INSTANCE2_IP" == "null" ]]; then
      cb_step_fail_validate_here "백엔드 IP 없음 — IP 조회 단계를 확인하세요."
      return 1
    fi

    local resp
    cb_step_safe_curl_into resp "로드밸런서 생성 (분산처리 Pool)" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/load-balancer/loadbalancers" -d '{
      "loadBalancerCreateRequest": {
        "loadbalancer": {
          "name": "'"$LB_NAME"'",
          "description": "",
          "adminStateUp": true,
          "vipSubnetId": "'"$DHCP_SUBNET_ID"'",
          "vipNetworkId": "'"$DHCP_NETWORK_ID"'",
          "projectId": "'"$PROJECT_ID"'"
        }
      },
      "listenerCreateRequest": {
        "listener": {
          "name": "'"$OCTAVIA_LISTENER_NAME"'",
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
          "name": "'"$OCTAVIA_POOL1_NAME"'",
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
            "backup": false,
            "instanceId": "'"$OCTAVIA_INSTANCE1_ID"'"
          },
          {
            "name": "lb2-member",
            "weight": 1,
            "adminStateUp": true,
            "address": "'"$OCTAVIA_INSTANCE2_IP"'",
            "protocolPort": "80",
            "backup": false,
            "instanceId": "'"$OCTAVIA_INSTANCE2_ID"'"
          }
        ]
      },
      "healthMonitorCreateRequest": {
        "healthMonitor": {
          "name": "'"$OCTAVIA_HEALTH_MONITOR_NAME"'",
          "type": "HTTP",
          "adminStateUp": true,
          "maxRetries": 3,
          "maxRetriesDown": 3,
          "delay": 5,
          "timeout": 5
        }
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    if _octavia_post_lb_common_checks "$resp" "$LB_NAME" LOAD_BALANCER_ID; then
      _cb_octavia_append_ids_exports LOAD_BALANCER_ID LB_NAME
      return 0
    fi
    return 1
  }

  # 9. INT-CON-036 — 임계치용 로드밸런서 생성 (LB 2)
  create_threshold_load_balancer() {
    if [[ -z "$OCTAVIA_INSTANCE3_IP" || "$OCTAVIA_INSTANCE3_IP" == "null" ]]; then
      cb_step_fail_validate_here "인스턴스 3 IP 없음 — IP 조회 단계를 확인하세요."
      return 1
    fi

    local resp
    local STORAGE_BACKEND="${STORAGE_BACKEND:-Main_Ceph_ceph_01_hdd_dev}"

    cb_step_safe_curl_into resp "임계치용 로드밸런서 생성 (LB 2)" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/load-balancer/loadbalancers" -d '{
      "loadBalancerCreateRequest": {
        "loadbalancer": {
          "name": "'"$LB_NAME2"'",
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
          "name": "'"$OCTAVIA_LISTENER2_NAME"'",
          "description": "",
          "protocol": "HTTP",
          "adminStateUp": true,
          "protocolPort": 80,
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
          }
        }
      },
      "poolCreateRequest": {
        "pool": {
          "name": "'"$OCTAVIA_POOL2_NAME"'",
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
            "name": "scale-member",
            "weight": 1,
            "adminStateUp": true,
            "address": "'"$OCTAVIA_INSTANCE3_IP"'",
            "protocolPort": "80",
            "backup": false,
            "instanceId": "'"$OCTAVIA_INSTANCE3_ID"'"
          }
        ]
      },
      "healthMonitorCreateRequest": {
        "healthMonitor": {
          "name": "'"$OCTAVIA_HEALTH_MONITOR2_NAME"'",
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
          "name": "'"$OCTAVIA_INSTANCE3_NAME"'",
          "description": "",
          "availabilityZone": "'"$OCTAVIA_AVAILABILITY_ZONE"'",
          "hypervisorHostname": "'"$OCTAVIA_HYPERVISOR_HOSTNAME"'",
          "flavorRef": "'"$FLAVOR_ID"'",
          "networks": [{"uuid": "'"$DHCP_NETWORK_ID"'"}],
          "securityGroups": [{"name": "'"$SG_ID"'"}],
          "userData": "",
          "osDcfDiskConfig": "AUTO",
          "configDrive": "True",
          "tags": [],
          "imageRef": "'"$IMAGE_ID"'",
          "blockDeviceMappingV2": []
        },
        "sourceId": "'"$OCTAVIA_INSTANCE3_ID"'"
      },
      "createPoolMemberVolume": [],
      "scalePolicy": {
        "scaleIn": {
          "durationMinutes": 1,
          "avgCpuUsage": 30,
          "instanceCount": 1
        },
        "scaleOut": {
          "durationMinutes": 1,
          "avgCpuUsage": 50,
          "instanceCount": 5
        }
      },
      "instanceSourceInfo": {
        "sourceType": "image",
        "sourceId": "'"$IMAGE_ID"'",
        "sourceName": "'"${IMAGE_NAME:-}"'",
        "volumeInfo": {
          "volumeSize": null,
          "deleteOnTermination": false,
          "storageBackend": "'"$STORAGE_BACKEND"'",
          "volumeType": "'"$VOLUME_TYPE_ID"'"
        }
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    if _octavia_post_lb_common_checks "$resp" "$LB_NAME2" THRESHOLD_LOAD_BALANCER_ID; then
      _cb_octavia_append_ids_exports THRESHOLD_LOAD_BALANCER_ID LB_NAME2
      return 0
    fi
    return 1
  }

  # INT-CON-035/036 — try_step 실행 (순서·의존성 고정)
  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Octavia 리소스 생성 실행 중 — cb_create_octavia.sh"
  ui_divider thick
  echo ""

  try_step "INT-CON-035" "Octavia 인스턴스 1 생성 (LB 백엔드 1)" create_octavia_instance1
  try_step "INT-CON-035" "Octavia 인스턴스 1 ACTIVE 대기" wait_octavia_instance1_active
  try_step "INT-CON-035" "Octavia 인스턴스 2 생성 (LB 백엔드 2)" create_octavia_instance2
  try_step "INT-CON-035" "Octavia 인스턴스 2 ACTIVE 대기" wait_octavia_instance2_active
  try_step "INT-CON-036" "Octavia 인스턴스 3 생성 (임계치/스케일 정책용)" create_octavia_instance3
  try_step "INT-CON-036" "Octavia 인스턴스 3 ACTIVE 대기" wait_octavia_instance3_active
  try_step "INT-CON-035" "인스턴스 IP 주소 조회" get_octavia_instance_ips
  try_step "INT-CON-035" "로드밸런서 생성 (분산처리 LB)" create_load_balancer
  try_step "INT-CON-036" "임계치용 로드밸런서 생성 (LB 2)" create_threshold_load_balancer

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  # tee 복구·요약·Enter 대기
  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_OCTAVIA" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"

  if [[ $fail -gt 0 ]]; then
    return 1
  fi
  return 0
}
