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
OCTAVIA_LB_ACTIVE_POLL_ATTEMPTS="$(_octavia_poll_positive_int "${OCTAVIA_LB_ACTIVE_POLL_ATTEMPTS:-}" 60)"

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

  # --- try_step 단계 (1–9): INT-CON-035 분산 LB · INT-CON-036 임계치/스케일 LB ---

  # 1. INT-CON-035 — Octavia 인스턴스 1 생성 (LB 백엔드 1)
  create_octavia_instance1() {
    _octavia_post_dhcp_server OCTAVIA_INSTANCE1_ID OCTAVIA_INSTANCE1_NAME \
      "$OCTAVIA_INSTANCE1_NAME" "Octavia 인스턴스 1 생성 (DHCP)" \
      "Octavia 인스턴스 1 ID 없음 또는 null"
  }

  # 3. INT-CON-035 — Octavia 인스턴스 2 생성 (LB 백엔드 2)
  create_octavia_instance2() {
    _octavia_post_dhcp_server OCTAVIA_INSTANCE2_ID OCTAVIA_INSTANCE2_NAME \
      "$OCTAVIA_INSTANCE2_NAME" "Octavia 인스턴스 2 생성 (DHCP)" \
      "Octavia 인스턴스 2 ID 없음 또는 null"
  }

  # 5. INT-CON-036 — Octavia 인스턴스 3 생성 (임계치/스케일 정책용)
  create_octavia_instance3() {
    _octavia_post_dhcp_server OCTAVIA_INSTANCE3_ID OCTAVIA_INSTANCE3_NAME \
      "$OCTAVIA_INSTANCE3_NAME" "Octavia 인스턴스 3 생성 (임계치용)" \
      "Octavia 인스턴스 3 ID 없음 또는 null"
  }

  # INT-CON-035/036 — 3대 일괄 POST (Cinder 패턴; try_step은 create_all_octavia_instances에서 호출)
  create_all_octavia_instances() {
    try_step "INT-CON-035" "Octavia 인스턴스 1 생성 (LB 백엔드 1)" create_octavia_instance1 || return 1
    try_step "INT-CON-035" "Octavia 인스턴스 2 생성 (LB 백엔드 2)" create_octavia_instance2 || return 1
    try_step "INT-CON-036" "Octavia 인스턴스 3 생성 (임계치/스케일 정책용)" create_octavia_instance3 || return 1
  }

  # CB_WAIT_FINAL_STATUSES(id:status;) 에서 인스턴스 status 추출
  _cb_octavia_status_from_wait_final() {
    local want_id="$1" entry
    [[ -z "${CB_WAIT_FINAL_STATUSES:-}" || -z "$want_id" ]] && return 1
    local _saved_ifs="$IFS"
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

  # 일괄 ACTIVE poll 1회 (cb_wait_resources_settled) — inst별 try_step 에서 공유
  _cb_octavia_run_batch_active_wait_once() {
    [[ "${_OCTAVIA_BATCH_ACTIVE_WAIT_DONE:-}" == "1" ]] && return 0

    local _id batch_ids_csv batch_timeout interval
    for _id in "$OCTAVIA_INSTANCE1_ID" "$OCTAVIA_INSTANCE2_ID" "$OCTAVIA_INSTANCE3_ID"; do
      if [[ -z "$_id" || "$_id" == "null" ]]; then
        cb_step_fail_validate_here "일괄 ACTIVE 확인: 인스턴스 ID 없음" \
          "앞 단계(일괄 생성) 성공 여부를 확인하세요"
        return 1
      fi
    done

    if ! declare -F cb_wait_resources_settled >/dev/null 2>&1; then
      cb_step_fail_validate_here "cb_wait_resources_settled 없음" \
        "cb_step_report.inc.sh 로드 및 cb_common 선행 확인"
      return 1
    fi

    batch_ids_csv="$OCTAVIA_INSTANCE1_ID,$OCTAVIA_INSTANCE2_ID,$OCTAVIA_INSTANCE3_ID"
    batch_timeout="${TIMEOUT_VM_ACTIVE:-600}"
    interval="$(_octavia_poll_positive_int "$OCTAVIA_POLL_INTERVAL" 5)"

    cb_wait_resources_settled \
      "Octavia 인스턴스 3대" \
      "$batch_ids_csv" \
      "$DOMAIN/compute/servers/%s" \
      ".data.server.status" \
      "ACTIVE" \
      "ERROR" \
      "$batch_timeout" \
      "$interval"

    _OCTAVIA_BATCH_ACTIVE_WAIT_DONE=1
    return 0
  }

  # inst별 ACTIVE 확인 ($3=1이면 3대 모두 ACTIVE 시 일괄 요약 블록 출력)
  _cb_octavia_assert_instance_active() {
    local instance_id="$1" instance_name="$2" emit_batch_summary="${3:-0}"
    local st active_count="${CB_WAIT_SUCCESS_COUNT:-0}" expected=3

    if [[ "${_OCTAVIA_BATCH_ACTIVE_WAIT_DONE:-}" != "1" ]]; then
      cb_step_fail_validate_here "일괄 ACTIVE 확인: poll 미완료" \
        "앞 단계(settled 대기) 성공 여부를 확인하세요"
      return 1
    fi

    st=$(_cb_octavia_status_from_wait_final "$instance_id") || st=""
    if [[ "$st" == "ACTIVE" ]]; then
      if [[ "$emit_batch_summary" == "1" && "$active_count" -eq "$expected" ]]; then
        local _octavia_active_names="${OCTAVIA_INSTANCE1_NAME:-?} · ${OCTAVIA_INSTANCE2_NAME:-?} · ${OCTAVIA_INSTANCE3_NAME:-?}"
        cb_step_emit_kv_block_then_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "📄 확인 결과" 10 \
          "ACTIVE" "${active_count}/${expected}" \
          "Names" "$_octavia_active_names"
        return 0
      fi
      cb_step_emit_kv_block_then_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "📄 확인 결과" 10 \
        "Status" "ACTIVE" \
        "Name" "${instance_name:-?}" \
        "ID" "${instance_id:-?}"
      return 0
    fi

    cb_step_fail_validate_here "인스턴스 ACTIVE 확인 실패 (Name: ${instance_name:-?})" \
      "Status" "${st:-?}" \
      "Details" "${CB_WAIT_FINAL_STATUSES:-}"
    return 1
  }

  # 2. INT-CON-035 — Octavia 인스턴스 1 ACTIVE 확인 (일괄 poll 후 TC 독립 AT)
  wait_octavia_instance1_active() {
    _cb_octavia_assert_instance_active "$OCTAVIA_INSTANCE1_ID" "$OCTAVIA_INSTANCE1_NAME" 0
  }

  # 4. INT-CON-035 — Octavia 인스턴스 2 ACTIVE 확인
  wait_octavia_instance2_active() {
    _cb_octavia_assert_instance_active "$OCTAVIA_INSTANCE2_ID" "$OCTAVIA_INSTANCE2_NAME" 0
  }

  # 6. INT-CON-036 — Octavia 인스턴스 3 ACTIVE 확인
  wait_octavia_instance3_active() {
    _cb_octavia_assert_instance_active "$OCTAVIA_INSTANCE3_ID" "$OCTAVIA_INSTANCE3_NAME" 0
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

  # LB 생성 전 3대 IP·AZ·HV resolve (try_step 없음)
  _octavia_resolve_instance_ips() {
    if [[ -z "$OCTAVIA_INSTANCE1_ID" || "$OCTAVIA_INSTANCE1_ID" == "null" ]] || \
       [[ -z "$OCTAVIA_INSTANCE2_ID" || "$OCTAVIA_INSTANCE2_ID" == "null" ]] || \
       [[ -z "$OCTAVIA_INSTANCE3_ID" || "$OCTAVIA_INSTANCE3_ID" == "null" ]]; then
      cb_step_fail_validate_here "인스턴스 ID 없음 — 생성 단계를 확인하세요."
      return 1
    fi

    local resp1 resp2 resp3

    _octavia_get_server resp1 "$OCTAVIA_INSTANCE1_ID" "" || return 1
    OCTAVIA_INSTANCE1_IP=$(safe_jq '.data.server.network.addresses[0].addr' "$resp1")

    _octavia_get_server resp2 "$OCTAVIA_INSTANCE2_ID" "" || return 1
    OCTAVIA_INSTANCE2_IP=$(safe_jq '.data.server.network.addresses[0].addr' "$resp2")

    _octavia_get_server resp3 "$OCTAVIA_INSTANCE3_ID" "" || return 1

    OCTAVIA_AVAILABILITY_ZONE=$(safe_jq '.data.server.osExtAzAvailabilityZone' "$resp3")
    OCTAVIA_HYPERVISOR_HOSTNAME=$(safe_jq '.data.server.osExtSrvAttrHost' "$resp3")
    OCTAVIA_INSTANCE3_IP=$(safe_jq '.data.server.network.addresses[0].addr' "$resp3")

    if [[ -z "$OCTAVIA_AVAILABILITY_ZONE" || "$OCTAVIA_AVAILABILITY_ZONE" == "null" ]]; then
      OCTAVIA_AVAILABILITY_ZONE="${AVAILABILITY_ZONE:-}"
    fi
    if [[ -z "$OCTAVIA_HYPERVISOR_HOSTNAME" || "$OCTAVIA_HYPERVISOR_HOSTNAME" == "null" ]]; then
      OCTAVIA_HYPERVISOR_HOSTNAME="${HYPERVISOR_HOSTNAME:-}"
    fi

    if [[ -n "$OCTAVIA_INSTANCE1_IP" && "$OCTAVIA_INSTANCE1_IP" != "null" ]] && \
       [[ -n "$OCTAVIA_INSTANCE2_IP" && "$OCTAVIA_INSTANCE2_IP" != "null" ]] && \
       [[ -n "$OCTAVIA_INSTANCE3_IP" && "$OCTAVIA_INSTANCE3_IP" != "null" ]]; then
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

  # GET loadbalancer 응답에서 provisioning/operating status 추출
  _octavia_parse_lb_status() {
    local resp="${1:-}" st rc msg
    [[ -n "$resp" ]] || return 0
    st=$(safe_jq '.data.loadbalancer.provisioningStatus // .data.loadbalancer.provisioning_status // .data.loadbalancer.status // .data.loadbalancer.operatingStatus // .data.loadbalancer.operating_status // .data.provisioningStatus // .data.status // .loadbalancer.provisioning_status // .loadbalancer.status // empty' "$resp")
    [[ -n "$st" && "$st" != "null" ]] && {
      printf '%s' "$st"
      return 0
    }
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .returnMessage // .data.message // empty' "$resp")
    [[ "$msg" == "null" ]] && msg=""
    if [[ -n "$rc" && "$rc" != "null" ]] && declare -f cb_step_rc_ok >/dev/null 2>&1 && ! cb_step_rc_ok "$rc"; then
      if [[ -n "$msg" ]]; then
        printf 'RC:%s %s' "$rc" "$msg"
      else
        printf 'RC:%s' "$rc"
      fi
    fi
  }

  # GET /load-balancer/loadbalancers/{id} — status 1회 (폴링용)
  _octavia_fetch_lb_status() {
    local lb_id="$1" resp="" st=""

    [[ -z "$lb_id" || "$lb_id" == "null" ]] && return 0
    _cb_step_poll_maybe_sync_curl_auth 0 || true
    export CB_STEP_SERVER_POLL_QUIET=1
    cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" \
      -X GET "$DOMAIN/load-balancer/loadbalancers/$lb_id" || true
    unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
    st=$(_octavia_parse_lb_status "$resp")
    if _cb_step_poll_status_needs_auth_retry "$st"; then
      if _cb_step_poll_maybe_sync_curl_auth 1; then
        resp=""
        cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" \
          -X GET "$DOMAIN/load-balancer/loadbalancers/$lb_id" || true
        st=$(_octavia_parse_lb_status "$resp")
      fi
    fi
    printf '%s' "$st"
  }

  _octavia_lb_status_is_ready() {
    local st
    st=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
    [[ "$st" == "active" || "$st" == "online" ]] && return 0
    return 1
  }

  # staged LB ACTIVE 대기 — common poll 프리미티브 조합 ($3=1이면 try_step당 visible 로그 1세트)
  _octavia_wait_lb_active() {
    local lb_id="$1" stage_label="${2:-로드밸런서 ACTIVE}" visible="${3:-0}"
    local attempts interval max_sec i elapsed=0 st st_lower

    [[ -z "$lb_id" || "$lb_id" == "null" ]] && {
      cb_step_fail_validate_here "${stage_label} — LB ID 없음"
      return 1
    }

    attempts="$(_octavia_poll_positive_int "${OCTAVIA_LB_ACTIVE_POLL_ATTEMPTS}" 60)"
    interval="$(_octavia_poll_positive_int "$OCTAVIA_POLL_INTERVAL" 5)"
    max_sec=$(( attempts * interval ))

    if [[ "$visible" != "1" ]]; then
      st=$(_octavia_fetch_lb_status "$lb_id")
      if _octavia_lb_status_is_ready "$st"; then
        return 0
      fi
      st_lower=$(printf '%s' "$st" | tr '[:upper:]' '[:lower:]')
      if [[ "$st_lower" == "error" ]]; then
        cb_step_fail_validate_here "${stage_label} ERROR 상태" "Status: $st"
        return 1
      fi

      for ((i = 1; i <= attempts; i++)); do
        sleep "$interval"
        st=$(_octavia_fetch_lb_status "$lb_id")
        if _octavia_lb_status_is_ready "$st"; then
          return 0
        fi
        st_lower=$(printf '%s' "$st" | tr '[:upper:]' '[:lower:]')
        if [[ "$st_lower" == "error" ]]; then
          cb_step_fail_validate_here "${stage_label} ERROR 상태" "Status: $st"
          return 1
        fi
      done

      cb_step_fail_validate_here "${stage_label} ACTIVE 대기 시간 초과" "Last status: ${st:-TIMEOUT}"
      return 1
    fi

    _cb_step_poll_print_header 0 "$stage_label" "$max_sec" "$interval" ""
    cb_step_poll_progress_init
    for ((i = 1; i <= attempts; i++)); do
      sleep "$interval"
      elapsed=$((i * interval))
      st=$(_octavia_fetch_lb_status "$lb_id")
      cb_step_poll_progress_maybe_emit "$((max_sec - elapsed))" "${st:-}" "$elapsed"
      if _octavia_lb_status_is_ready "$st"; then
        _cb_step_emit_poll_target_reached "ACTIVE" "$elapsed"
        return 0
      fi
      st_lower=$(printf '%s' "$st" | tr '[:upper:]' '[:lower:]')
      if [[ "$st_lower" == "error" ]]; then
        cb_step_fail_validate_here "${stage_label} ERROR 상태" "Status: $st"
        return 1
      fi
    done

    cb_step_fail_validate_here "${stage_label} ACTIVE 대기 시간 초과" "Last status: ${st:-TIMEOUT}"
    return 1
  }

  # POST 응답 returnCode 검증 (sub-resource용)
  _octavia_check_post_return_code() {
    local resp="$1" err_label="${2:-API}"
    local rc msg
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    return 0
  }

  # LB shell POST 응답에서 ID 추출
  _octavia_extract_lb_id_from_resp() {
    local resp="$1" out_var="$2"
    local lb_id
    _octavia_check_post_return_code "$resp" "로드밸런서 생성" || return 1
    lb_id=$(safe_jq '.data.loadbalancer.id // .data.id // .loadbalancer.id // .id' "$resp")
    if [[ -z "$lb_id" || "$lb_id" == "null" ]]; then
      cb_step_fail_validate_here "로드밸런서 ID 없음 또는 null"
      return 1
    fi
    printf -v "$out_var" '%s' "$lb_id"
    return 0
  }

  # 8. INT-CON-035 — 로드밸런서 생성 (분산처리 LB, staged)
  create_load_balancer() {
    if [[ -z "$OCTAVIA_INSTANCE1_IP" || "$OCTAVIA_INSTANCE1_IP" == "null" ]] || \
       [[ -z "$OCTAVIA_INSTANCE2_IP" || "$OCTAVIA_INSTANCE2_IP" == "null" ]]; then
      cb_step_fail_validate_here "백엔드 IP 없음 — IP 조회 단계를 확인하세요."
      return 1
    fi

    local resp listener_id rc

    cb_step_safe_curl_into resp "로드밸런서 생성 (분산처리 shell)" "${CURL_OPTS[@]}" \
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
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    _octavia_extract_lb_id_from_resp "$resp" LOAD_BALANCER_ID || return 1
    _octavia_wait_lb_active "$LOAD_BALANCER_ID" "분산 로드밸런서 ACTIVE 대기" 1 || return 1

    cb_step_safe_curl_into resp "리스너 생성 (분산처리)" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/load-balancer/listeners" -d '{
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
          "allowedCidrs": [],
          "loadbalancerId": "'"$LOAD_BALANCER_ID"'"
        }
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    _octavia_check_post_return_code "$resp" "리스너 생성" || return 1
    listener_id=$(safe_jq '.data.listener.id // .data.id // .listener.id // .id' "$resp")
    if [[ -z "$listener_id" || "$listener_id" == "null" ]]; then
      cb_step_fail_validate_here "리스너 ID 없음 또는 null"
      return 1
    fi

    _octavia_wait_lb_active "$LOAD_BALANCER_ID" "분산 LB ACTIVE (listener 생성 후)" 0 || return 1

    cb_step_safe_curl_into resp "풀 통합 생성 (분산처리)" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/load-balancer/pools" -d '{
      "poolCreateRequest": {
        "pool": {
          "name": "'"$OCTAVIA_POOL1_NAME"'",
          "lbAlgorithm": "ROUND_ROBIN",
          "protocol": "HTTP",
          "description": "",
          "adminStateUp": true,
          "tlsEnabled": false,
          "tlsCiphers": "",
          "loadbalancerId": "'"$LOAD_BALANCER_ID"'",
          "listenerId": "'"$listener_id"'"
        }
      },
      "poolMemberCreateRequest": {
        "members": [
          {
            "name": "lb1-member",
            "weight": 1,
            "adminStateUp": true,
            "address": "'"$OCTAVIA_INSTANCE1_IP"'",
            "protocolPort": 80,
            "backup": false,
            "instanceId": "'"$OCTAVIA_INSTANCE1_ID"'"
          },
          {
            "name": "lb2-member",
            "weight": 1,
            "adminStateUp": true,
            "address": "'"$OCTAVIA_INSTANCE2_IP"'",
            "protocolPort": 80,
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
      },
      "projectId": "'"$PROJECT_ID"'"
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    _octavia_check_post_return_code "$resp" "풀 통합 생성" || return 1
    _octavia_wait_lb_active "$LOAD_BALANCER_ID" "분산 LB ACTIVE (풀 생성 후)" 0 || return 1

    rc=$(safe_jq '.returnCode // empty' "$resp")
    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$LB_NAME" "ID" "$LOAD_BALANCER_ID"
    _cb_octavia_append_ids_exports LOAD_BALANCER_ID LB_NAME
    return 0
  }

  # 9. INT-CON-036 — 임계치용 로드밸런서 생성 (LB 2, staged)
  create_threshold_load_balancer() {
    if [[ -z "$OCTAVIA_INSTANCE3_IP" || "$OCTAVIA_INSTANCE3_IP" == "null" ]]; then
      cb_step_fail_validate_here "인스턴스 3 IP 없음 — IP 조회 단계를 확인하세요."
      return 1
    fi

    local resp listener_id rc
    local STORAGE_BACKEND="${STORAGE_BACKEND:-Main_Ceph_ceph_01_hdd_dev}"

    cb_step_safe_curl_into resp "임계치용 로드밸런서 생성 (shell)" "${CURL_OPTS[@]}" \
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
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    _octavia_extract_lb_id_from_resp "$resp" THRESHOLD_LOAD_BALANCER_ID || return 1
    _octavia_wait_lb_active "$THRESHOLD_LOAD_BALANCER_ID" "임계치 로드밸런서 ACTIVE 대기" 1 || return 1

    cb_step_safe_curl_into resp "임계치용 리스너 생성" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/load-balancer/listeners" -d '{
      "listenerCreateRequest": {
        "listener": {
          "name": "'"$OCTAVIA_LISTENER2_NAME"'",
          "protocol": "HTTP",
          "protocolPort": 80,
          "adminStateUp": true,
          "connectionLimit": -1,
          "loadbalancerId": "'"$THRESHOLD_LOAD_BALANCER_ID"'",
          "tags": ["threshold:true"]
        }
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    _octavia_check_post_return_code "$resp" "임계치용 리스너 생성" || return 1
    listener_id=$(safe_jq '.data.listener.id // .data.id // .listener.id // .id' "$resp")
    if [[ -z "$listener_id" || "$listener_id" == "null" ]]; then
      cb_step_fail_validate_here "임계치용 리스너 ID 없음 또는 null"
      return 1
    fi

    _octavia_wait_lb_active "$THRESHOLD_LOAD_BALANCER_ID" "임계치 LB ACTIVE (listener 생성 후)" 0 || return 1

    cb_step_safe_curl_into resp "임계치용 풀 통합 생성" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/load-balancer/pools" -d '{
      "poolCreateRequest": {
        "pool": {
          "name": "'"$OCTAVIA_POOL2_NAME"'",
          "lbAlgorithm": "ROUND_ROBIN",
          "protocol": "HTTP",
          "adminStateUp": true,
          "tags": ["threshold:true"],
          "loadbalancerId": "'"$THRESHOLD_LOAD_BALANCER_ID"'",
          "listenerId": "'"$listener_id"'"
        }
      },
      "poolMemberCreateRequest": {
        "members": [
          {
            "name": "scale-member",
            "weight": 1,
            "adminStateUp": true,
            "address": "'"$OCTAVIA_INSTANCE3_IP"'",
            "protocolPort": 80,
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
          "timeout": 4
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
          "instanceCount": 3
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
      },
      "projectId": "'"$PROJECT_ID"'"
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    _octavia_check_post_return_code "$resp" "임계치용 풀 통합 생성" || return 1
    _octavia_wait_lb_active "$THRESHOLD_LOAD_BALANCER_ID" "임계치 LB ACTIVE (풀 생성 후)" 0 || return 1

    rc=$(safe_jq '.returnCode // empty' "$resp")
    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$LB_NAME2" "ID" "$THRESHOLD_LOAD_BALANCER_ID"
    _cb_octavia_append_ids_exports THRESHOLD_LOAD_BALANCER_ID LB_NAME2
    return 0
  }

  # INT-CON-035/036 — try_step 실행 (순서·의존성 고정)
  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Octavia 리소스 생성 실행 중 — cb_create_octavia.sh"
  ui_divider thick
  echo ""

  echo -e "${LIGHT_BLUE:-}${BOLD:-}🚀 [일괄 생성] Octavia 인스턴스 3대 생성 요청 (POST)${NC:-}"
  export CB_STEP_SKIP_LEADING_DIVIDER=1
  create_all_octavia_instances
  echo ""

  echo -e "${LIGHT_BLUE:-}${BOLD:-}🚀 [일괄 대기] Octavia 인스턴스 3대 ACTIVE 상태 확인 (GET)${NC:-}"
  _cb_octavia_run_batch_active_wait_once
  export CB_STEP_SKIP_LEADING_DIVIDER=1
  try_step "INT-CON-035" "Octavia 인스턴스 1 ACTIVE 확인" wait_octavia_instance1_active
  try_step "INT-CON-035" "Octavia 인스턴스 2 ACTIVE 확인" wait_octavia_instance2_active
  try_step "INT-CON-036" "Octavia 인스턴스 3 ACTIVE 확인" wait_octavia_instance3_active
  echo ""

  _octavia_resolve_instance_ips || return 1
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
