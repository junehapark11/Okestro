#!/bin/bash
# Contrabass Cinder 리소스 생성 (볼륨·QoS·멀티어태치·스냅샷).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
# 단계 성공 시 ID·이름 기록 파일
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config/ids/ids.contrabass.env"
CB_CREATE_TITLE_CINDER="Cinder 리소스 생성"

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

# 폴링 간격·시도 횟수 (env 로 덮어쓰기 가능; 0 이하는 기본값)
_cinder_poll_positive_int() {
  local val="${1:-}" default="${2:-1}"
  [[ "$val" =~ ^[1-9][0-9]*$ ]] && printf '%s' "$val" || printf '%s' "$default"
}

CINDER_POLL_INTERVAL="$(_cinder_poll_positive_int "${CINDER_POLL_INTERVAL:-}" 5)"
CINDER_INSTANCE_ACTIVE_POLL_ATTEMPTS="$(_cinder_poll_positive_int "${CINDER_INSTANCE_ACTIVE_POLL_ATTEMPTS:-}" 60)"
CINDER_VOLUME_POLL_ATTEMPTS="$(_cinder_poll_positive_int "${CINDER_VOLUME_POLL_ATTEMPTS:-}" 24)"
CINDER_VOLUME_ATTACH_IN_USE_POLL_ATTEMPTS="$(_cinder_poll_positive_int "${CINDER_VOLUME_ATTACH_IN_USE_POLL_ATTEMPTS:-}" 24)"
CINDER_SNAPSHOT_POLL_ATTEMPTS="$(_cinder_poll_positive_int "${CINDER_SNAPSHOT_POLL_ATTEMPTS:-}" 120)"

# 볼륨 단건 GET 으로 status 추출
_cinder_get_volume_status() {
  local volume_id="$1" resp
  local _cto="${CINDER_STATUS_POLL_CONNECT_TIMEOUT:-15}"
  local _mto="${CINDER_STATUS_POLL_MAX_TIME:-45}"
  resp=$(curl "${CURL_OPTS[@]}" --connect-timeout "$_cto" --max-time "$_mto" \
    -X GET "$DOMAIN/block-storage/volumes/$volume_id" 2>/dev/null)
  echo "$resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo ""
}

# 스냅샷 목록 GET 에서 id 로 status 추출
_cinder_get_snapshot_status() {
  local snap_id="$1" resp status
  local _cto="${CINDER_STATUS_POLL_CONNECT_TIMEOUT:-15}"
  local _mto="${CINDER_STATUS_POLL_MAX_TIME:-45}"
  resp=$(curl "${CURL_OPTS[@]}" --connect-timeout "$_cto" --max-time "$_mto" \
    -X GET "$DOMAIN/block-storage/volumes/snapshots" 2>/dev/null)
  status=$(echo "$resp" | $JQ_CMD -r ".data[] | select(.id == \"$snap_id\") | .status" 2>/dev/null || echo "")
  if [[ -z "$status" || "$status" == "null" ]]; then
    status=$(echo "$resp" | $JQ_CMD -r ".data.snapshots[]? | select(.id == \"$snap_id\") | .status" 2>/dev/null || echo "")
  fi
  echo "$status"
}

# 인스턴스 ACTIVE 폴링
_cinder_poll_instance_until_active() {
  local attempts interval
  attempts="$(_cinder_poll_positive_int "${3:-$CINDER_INSTANCE_ACTIVE_POLL_ATTEMPTS}" 60)"
  interval="$(_cinder_poll_positive_int "$CINDER_POLL_INTERVAL" 5)"
  unset CB_STEP_SERVER_POLL_UI CB_STEP_SERVER_POLL_TITLE CB_STEP_SERVER_POLL_PASS_NOTE \
    CB_STEP_SERVER_POLL_FAIL_MSG 2>/dev/null || true
  export CB_STEP_POLL_OUTCOME=pass
  export CB_STEP_POLL_INDENT=0
  export CB_STEP_SERVER_POLL_FAIL_ON_ERROR=1
  unset CB_STEP_SERVER_POLL_BREAK_ON_ERROR 2>/dev/null || true
  cb_step_poll_server_until_status "$1" ACTIVE "$2" $(( attempts * interval )) "$interval" \
    "인스턴스 ID 없음"
}

# 볼륨 status 폴링
_cinder_poll_volume_until_status() {
  local vid="$1" want="$2"
  local max_attempts interval max_sec
  max_attempts="$(_cinder_poll_positive_int "${3:-$CINDER_VOLUME_POLL_ATTEMPTS}" 24)"
  interval="$(_cinder_poll_positive_int "$CINDER_POLL_INTERVAL" 5)"
  max_sec=$((max_attempts * interval))
  local status="" _i elapsed=0
  local -i lw="${CB_STEP_RESULT_LABEL_WIDTH:-20}"

  echo "⏳ ${CB_TRY_STEP_TITLE:-볼륨 상태 대기} (max ${max_sec}s, every ${interval}s)"
  printf '   %-*s : %s\n' "$lw" "Volume ID" "$vid"

  cb_step_poll_progress_init
  for (( _i = 1; _i <= max_attempts; _i++ )); do
    sleep "$interval"
    elapsed=$((_i * interval))
    status=$(_cinder_get_volume_status "$vid")
    cb_step_poll_progress_maybe_emit "$((max_sec - elapsed))" "${status:-}" "$elapsed"

    if [[ "$status" == "$want" ]]; then
      _cb_step_emit_poll_target_reached "$want" "$elapsed"
      cb_step_pass_here
      return 0
    fi
    if [[ "$status" == "error" || "$status" == "error_deleting" ]]; then
      cb_step_fail_validate_here "볼륨 오류 상태: $status"
      return 1
    fi
  done

  cb_step_fail_validate_here "${want} 상태 대기 실패 (상태: ${status:-?}, ${max_sec}초 타임아웃)"
  return 1
}

# attach 후 in-use 폴링
_cinder_poll_volume_in_use_after_attach() {
  local vid="$1" rc="${2:-}"
  local max_attempts interval max_sec
  max_attempts="$(_cinder_poll_positive_int "$CINDER_VOLUME_ATTACH_IN_USE_POLL_ATTEMPTS" 24)"
  interval="$(_cinder_poll_positive_int "$CINDER_POLL_INTERVAL" 5)"
  max_sec=$((max_attempts * interval))
  local status="" _i elapsed=0

  echo "⏳ 연결 수락 · in-use 대기 (max ${max_sec}s, every ${interval}s)"
  cb_step_poll_progress_init
  for (( _i = 1; _i <= max_attempts; _i++ )); do
    sleep "$interval"
    elapsed=$((_i * interval))
    status=$(_cinder_get_volume_status "$vid")
    cb_step_poll_progress_maybe_emit "$((max_sec - elapsed))" "${status:-}" "$elapsed"
    [[ "$status" == "in-use" ]] && break
  done

  if [[ "$status" == "in-use" ]]; then
    _cb_step_emit_poll_target_reached "in-use" "$elapsed"
    echo ""
    cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Volume ID" "$vid" "Status" "$status"
    return 0
  fi
  cb_step_fail_validate_here "in-use 도달 실패 (최종: ${status:-?})"
  return 1
}

# 스냅샷 available 폴링
_cinder_poll_snapshot_until_available() {
  local snap_id="$1"
  local max_attempts interval max_sec
  max_attempts="$(_cinder_poll_positive_int "$CINDER_SNAPSHOT_POLL_ATTEMPTS" 120)"
  interval="$(_cinder_poll_positive_int "$CINDER_POLL_INTERVAL" 5)"
  max_sec=$((max_attempts * interval))
  local status="" _i elapsed=0

  echo "⏳ ${CB_TRY_STEP_TITLE:-볼륨 스냅샷 available 대기} (max ${max_sec}s, every ${interval}s)"
  cb_step_poll_progress_init
  for (( _i = 1; _i <= max_attempts; _i++ )); do
    sleep "$interval"
    elapsed=$((_i * interval))
    status=$(_cinder_get_snapshot_status "$snap_id")
    cb_step_poll_progress_maybe_emit "$((max_sec - elapsed))" "${status:-}" "$elapsed"

    if [[ "$status" == "available" ]]; then
      _cb_step_emit_poll_target_reached "available" "$elapsed"
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "-" "returnCode" "-" \
        "Snapshot ID" "$snap_id" "Status" "$status"
      return 0
    fi
    if [[ "$status" == "error" || "$status" == "error_deleting" ]]; then
      cb_step_fail_validate_here "스냅샷 오류 상태: $status"
      return 1
    fi
  done

  cb_step_fail_validate_here "available 타임아웃 (마지막 상태: ${status:-?}, ${max_sec}초)"
  return 1
}

# Cinder 시나리오: try_step·tee 로그·ids.contrabass.env(단계 성공 시 append)
create_cinder_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_cinder_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  # fd 3·4: 원래 stdout·stderr 보관 — TC 리포트 프롬프트·FAIL 오류 블록(stderr)도 로그에 기록
  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  source "$CB_COMMON_DIR/cb_try_step.inc.sh"
  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin cinder || return $?
  fi

  # 사전조건 ids·필수 OpenStack env
  cb_reload_precondition_shared_ids
  cb_resolve_volume_type_from_precondition

  cb_step_require_env_vars "Cinder 사전조건" \
    FLAVOR_ID DHCP_NETWORK_ID SG_NAME VOLUME_TYPE_ID IMAGE_ID || {
    if declare -F cb_tc_report_finish >/dev/null 2>&1; then
      cb_tc_report_finish
    fi
    cb_step_log_restore_stdout
    return 1
  }

  TS=$(date +%y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  # POST 요청용 리소스 이름
  CINDER_VOLUME_TYPE_NAME="${prefix}vt-shared-$TS"
  CINDER_INSTANCE_NAME1="${prefix}vm-shared-1-$TS"
  CINDER_INSTANCE_NAME2="${prefix}vm-shared-2-$TS"
  SHARED_VOLUME_FOR_INSTANCES_NAME="${prefix}vol-shared-$TS"
  CINDER_INSTANCE_NAME="${prefix}vm-snap-$TS"
  CINDER_VOLUME1_NAME="${prefix}vol-1-$TS"
  CINDER_VOLUME2_NAME="${prefix}vol-2-$TS"
  CINDER_VOLUME_SNAPSHOT_NAME="${prefix}snap-vol-$TS"
  CINDER_VOL_SNAP_INSTANCE_NAME="${prefix}vm-snap-boot-$TS"
  CINDER_QOS_NAME="${prefix}qos-$TS"
  CINDER_QOS_VOLUME_TYPE_NAME="${prefix}vt-qos-$TS"
  QOS_VOLUME_NAME="${prefix}vol-qos-$TS"
  QOS_INSTANCE_NAME="${prefix}vm-qos-$TS"

  local _cb_cinder_ids_header_done=0
  # ids.env 에 성공 스텝 변수만 append
  _cb_cinder_append_ids_exports() {
    [[ -n "${IDS_FILE:-}" ]] || return 0
    local var _v
    mkdir -p "$(dirname "$IDS_FILE")"
    if [[ "${_cb_cinder_ids_header_done:-0}" -eq 0 ]]; then
      echo "" >> "$IDS_FILE"
      echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
      echo "# Cinder 리소스 (단계 성공 시 기록) $(date '+%Y-%m-%d %H:%M:%S')" >> "$IDS_FILE"
      _cb_cinder_ids_header_done=1
    fi
    for var in "$@"; do
      _v="${!var-}"
      [[ -z "$_v" ]] && continue
      printf 'export %s=%q\n' "$var" "$_v" >> "$IDS_FILE"
    done
  }

  # try_step 단계에서 호출하는 내부 헬퍼

  # 인스턴스 ID 검증 후 ACTIVE 폴링
  _cinder_require_instance_active() {
    local id="$1" name="$2" err_label="$3"
    [[ -z "$id" || "$id" == "null" ]] && { cb_step_fail_validate_here "${err_label} 없음"; return 1; }
    _cinder_poll_instance_until_active "$id" "${name:-?}"
  }

  # 볼륨 ID 검증 후 available 폴링
  _cinder_require_volume_available() {
    local vid="$1" err_label="$2"
    [[ -z "$vid" || "$vid" == "null" ]] && { cb_step_fail_validate_here "${err_label} 없음"; return 1; }
    _cinder_poll_volume_until_status "$vid" "available"
  }

  # 볼륨 attach POST 및 in-use 폴링
  _cinder_post_attach_and_wait_in_use() {
    local vol_id="$1" server_id="$2" curl_label="$3"
    local resp rc msg
    cb_step_safe_curl_into resp "$curl_label" "${CURL_OPTS[@]}" -X POST \
      "$DOMAIN/block-storage/volumes/$vol_id/server/$server_id/action/attach-server" -d '{}' \
      || { cb_step_fail_after_safe_curl "$resp"; return 1; }
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    _cinder_poll_volume_in_use_after_attach "$vol_id" "${rc:-}"
  }

  # DHCP·이미지 부트 인스턴스 POST (5=configDrive 6=osSchedulerHints)
  _cinder_post_dhcp_server() {
    local id_var="$1" name_var="$2" req_name="$3" curl_label="$4"
    local config_drive="$5" with_hints="$6" id_fail_msg="$7"
    local -n out_id=$id_var out_name=$name_var
    local resp rc msg server_id server_name server_status hints_json=""

    [[ "$with_hints" == "1" ]] && hints_json=$',
      "osSchedulerHints": {}'

    cb_step_safe_curl_into resp "$curl_label" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$req_name"'",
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
        "userData": "#!/bin/bash\necho \"root:cloud1234\" | chpasswd",
        "osDcfDiskConfig": "AUTO",
        "configDrive": '"$config_drive"',
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'"'"$hints_json"'
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    server_name=$(safe_jq '.data.server.name // .data.name // empty' "$resp")
    server_status=$(safe_jq '.data.server.status // .data.status // empty' "$resp")
    [[ -z "$server_name" || "$server_name" == "null" ]] && server_name="$req_name"
    if [[ -z "$server_id" || "$server_id" == "null" ]]; then
      cb_step_fail_validate_here "$id_fail_msg"
      return 1
    fi
    out_id="$server_id"
    out_name="$server_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${out_name:-}" "ID" "$server_id" "Status" "${server_status:-?}"
    _cb_cinder_append_ids_exports "$id_var" "$name_var"
    return 0
  }

  # 데이터 볼륨 POST (VOLUME_TYPE_ID)
  _cinder_post_data_volume() {
    local id_var="$1" name_var="$2" vol_name="$3" curl_label="$4" id_fail_msg="$5"
    local -n out_id=$id_var out_name=$name_var
    local resp rc msg volume_id volume_name

    cb_step_safe_curl_into resp "$curl_label" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$vol_name"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "availabilityZone": "nova",
        "size": 10,
        "volumeTypeId": "'"$VOLUME_TYPE_ID"'"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    volume_id=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    volume_name=$(safe_jq '.data.volume.name' "$resp")
    if [[ -z "$volume_id" || "$volume_id" == "null" ]]; then
      cb_step_fail_validate_here "$id_fail_msg"
      return 1
    fi
    out_id="$volume_id"
    out_name="$volume_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${out_name:-}" "ID" "$volume_id"
    _cb_cinder_append_ids_exports "$id_var" "$name_var"
    return 0
  }

  # 1. INT-CON-038 — 공유 가능 볼륨 타입 생성
  create_cinder_shared_volume_type() {
    local resp rc msg
    cb_step_safe_curl_into resp "Cinder용 공유 가능 볼륨 타입 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type" -d '{
      "volumeType": {
        "name": "'"$CINDER_VOLUME_TYPE_NAME"'",
        "description": "test",
        "osVolumeTypeAccessIsPublic": true,
        "extraSpecs": {
          "multiattach": "<is> True"
        }
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    local volume_type_id volume_type_name multiattach
    volume_type_id=$(safe_jq '.data.volumeType.id // .data.id // .id' "$resp")
    volume_type_name=$(safe_jq '.data.volumeType.name' "$resp")
    multiattach=$(safe_jq '.data.volumeType.extraSpecs.multiattach' "$resp")
    if [[ -z "$volume_type_id" || "$volume_type_id" == "null" ]]; then
      cb_step_fail_validate_here "볼륨 타입 ID 추출 실패"
      return 1
    fi
    CINDER_VOLUME_TYPE_ID="$volume_type_id"
    CINDER_VOLUME_TYPE_NAME="$volume_type_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$CINDER_VOLUME_TYPE_NAME" "ID" "$volume_type_id" "multiattach" "${multiattach:-?}"
    _cb_cinder_append_ids_exports CINDER_VOLUME_TYPE_ID CINDER_VOLUME_TYPE_NAME
    return 0
  }

  # 2. INT-CON-038 — DHCP 인스턴스 1 생성
  create_cinder_dhcp_instance1() {
    _cinder_post_dhcp_server CINDER_INSTANCE_ID1 CINDER_INSTANCE_NAME1 \
      "$CINDER_INSTANCE_NAME1" "Cinder용 DHCP 인스턴스 1 생성" false 0 "인스턴스 1 ID 추출 실패"
  }

  # 3. INT-CON-038 — 인스턴스 1 ACTIVE 대기
  wait_cinder_instance1_active() {
    _cinder_require_instance_active "$CINDER_INSTANCE_ID1" "$CINDER_INSTANCE_NAME1" "CINDER_INSTANCE_ID1"
  }

  # 4. INT-CON-038 — DHCP 인스턴스 2 생성
  create_cinder_dhcp_instance2() {
    _cinder_post_dhcp_server CINDER_INSTANCE_ID2 CINDER_INSTANCE_NAME2 \
      "$CINDER_INSTANCE_NAME2" "Cinder용 DHCP 인스턴스 2 생성" false 0 "인스턴스 2 ID 추출 실패"
  }

  # 5. INT-CON-038 — 인스턴스 2 ACTIVE 대기
  wait_cinder_instance2_active() {
    _cinder_require_instance_active "$CINDER_INSTANCE_ID2" "$CINDER_INSTANCE_NAME2" "CINDER_INSTANCE_ID2"
  }

  # 6. INT-CON-038 — 공유 볼륨 생성 (멀티어태치)
  create_shared_volume_for_instances() {
    if [[ -z "$CINDER_VOLUME_TYPE_ID" ]]; then
      cb_step_fail_validate_here "CINDER_VOLUME_TYPE_ID 없음"
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "공유 볼륨 생성 (멀티어태치)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$SHARED_VOLUME_FOR_INSTANCES_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "size": 10,
        "volumeTypeId": "'"$CINDER_VOLUME_TYPE_ID"'",
        "imageId": "'"$IMAGE_ID"'"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    local volume_id volume_name
    volume_id=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    volume_name=$(safe_jq '.data.volume.name' "$resp")
    if [[ -z "$volume_id" || "$volume_id" == "null" ]]; then
      cb_step_fail_validate_here "공유 볼륨 ID 추출 실패"
      return 1
    fi
    SHARED_VOLUME_FOR_INSTANCES_ID="$volume_id"
    SHARED_VOLUME_FOR_INSTANCES_NAME="$volume_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${SHARED_VOLUME_FOR_INSTANCES_NAME:-}" "ID" "$volume_id"
    _cb_cinder_append_ids_exports SHARED_VOLUME_FOR_INSTANCES_ID SHARED_VOLUME_FOR_INSTANCES_NAME
    return 0
  }

  # 7. INT-CON-038 — 공유 볼륨 available 대기
  wait_shared_volume_available() {
    _cinder_require_volume_available "$SHARED_VOLUME_FOR_INSTANCES_ID" "SHARED_VOLUME_FOR_INSTANCES_ID"
  }

  # 8. INT-CON-038 — 공유 볼륨 → 인스턴스 1 연결
  attach_shared_volume_to_instance1() {
    _cinder_post_attach_and_wait_in_use "$SHARED_VOLUME_FOR_INSTANCES_ID" "$CINDER_INSTANCE_ID1" \
      "공유 볼륨 → 인스턴스 1 연결"
  }

  # 9. INT-CON-038 — 공유 볼륨 → 인스턴스 2 연결
  attach_shared_volume_to_instance2() {
    local pre_st
    pre_st=$(_cinder_get_volume_status "$SHARED_VOLUME_FOR_INSTANCES_ID")
    if [[ "$pre_st" != "in-use" ]]; then
      cb_step_fail_validate_here "볼륨이 in-use가 아님 (현재: ${pre_st:-?})" "인스턴스 1 연결 단계를 확인하세요."
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "공유 볼륨 → 인스턴스 2 연결" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/$SHARED_VOLUME_FOR_INSTANCES_ID/server/$CINDER_INSTANCE_ID2/action/attach-server" -d '{}' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    # 멀티어태치 2차 연결: in-use 폴링 대신 1회 간격 후 상태만 확인
    sleep "${CINDER_POLL_INTERVAL}"
    local final_st
    final_st=$(_cinder_get_volume_status "$SHARED_VOLUME_FOR_INSTANCES_ID")
    if [[ "$final_st" == "in-use" ]]; then
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Volume ID" "$SHARED_VOLUME_FOR_INSTANCES_ID" "Status" "$final_st" "Note" "멀티 연결 후 in-use 유지"
      return 0
    fi
    cb_step_fail_validate_here "예상과 다른 볼륨 상태: ${final_st:-?}"
    return 1
  }

  # 10. INT-CON-040 — 스냅샷용 DHCP 인스턴스 생성
  create_cinder_dhcp_instance() {
    _cinder_post_dhcp_server CINDER_INSTANCE_ID CINDER_INSTANCE_NAME \
      "$CINDER_INSTANCE_NAME" "Cinder용 DHCP 인스턴스 생성 (스냅샷용)" true 1 "인스턴스 ID 추출 실패"
  }

  # 11. INT-CON-040 — 스냅샷용 인스턴스 ACTIVE 대기
  wait_cinder_instance_active() {
    _cinder_require_instance_active "$CINDER_INSTANCE_ID" "$CINDER_INSTANCE_NAME" "CINDER_INSTANCE_ID"
  }

  # 12. INT-CON-039 — 인스턴스용 볼륨 1 생성
  create_volume1_for_cinder_instance() {
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      cb_step_fail_validate_here "VOLUME_TYPE_ID 없음"
      return 1
    fi
    _cinder_post_data_volume CINDER_VOLUME1_ID CINDER_VOLUME1_NAME "$CINDER_VOLUME1_NAME" \
      "Cinder 인스턴스용 볼륨 1 생성" "볼륨 1 ID 추출 실패"
  }

  # 13. INT-CON-039 — 볼륨 1 available 대기
  wait_volume1_available() {
    _cinder_require_volume_available "$CINDER_VOLUME1_ID" "CINDER_VOLUME1_ID"
  }

  # 14. INT-CON-039 — 인스턴스용 볼륨 2 생성
  create_volume2_for_cinder_instance() {
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      cb_step_fail_validate_here "VOLUME_TYPE_ID 없음"
      return 1
    fi
    _cinder_post_data_volume CINDER_VOLUME2_ID CINDER_VOLUME2_NAME "$CINDER_VOLUME2_NAME" \
      "Cinder 인스턴스용 볼륨 2 생성" "볼륨 2 ID 추출 실패"
  }

  # 15. INT-CON-039 — 볼륨 2 available 대기
  wait_volume2_available() {
    _cinder_require_volume_available "$CINDER_VOLUME2_ID" "CINDER_VOLUME2_ID"
  }

  # 16. INT-CON-039 — 볼륨 1 인스턴스 연결
  attach_volume1_to_cinder_instance() {
    if [[ -z "$CINDER_INSTANCE_ID" || "$CINDER_INSTANCE_ID" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_INSTANCE_ID 없음"
      return 1
    fi
    if [[ -z "$CINDER_VOLUME1_ID" || "$CINDER_VOLUME1_ID" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_VOLUME1_ID 없음"
      return 1
    fi
    _cinder_post_attach_and_wait_in_use "$CINDER_VOLUME1_ID" "$CINDER_INSTANCE_ID" "볼륨 1 인스턴스 연결"
  }

  # 17. INT-CON-039 — 볼륨 2 인스턴스 연결
  attach_volume2_to_cinder_instance() {
    if [[ -z "$CINDER_INSTANCE_ID" || "$CINDER_INSTANCE_ID" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_INSTANCE_ID 없음"
      return 1
    fi
    if [[ -z "$CINDER_VOLUME2_ID" || "$CINDER_VOLUME2_ID" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_VOLUME2_ID 없음"
      return 1
    fi
    _cinder_post_attach_and_wait_in_use "$CINDER_VOLUME2_ID" "$CINDER_INSTANCE_ID" "볼륨 2 인스턴스 연결"
  }

  # 18. INT-CON-040 — 스냅샷용 인스턴스 상세조회 (부트 볼륨 ID)
  get_cinder_instance_details() {
    if [[ -z "$CINDER_INSTANCE_ID" ]]; then
      cb_step_fail_validate_here "CINDER_INSTANCE_ID 없음"
      return 1
    fi
    local resp rc msg
    cb_step_safe_curl_into resp "Cinder 인스턴스 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$CINDER_INSTANCE_ID" || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    local instance_name status flavor_id
    instance_name=$(safe_jq '.data.server.name' "$resp")
    status=$(safe_jq '.data.server.status' "$resp")
    flavor_id=$(safe_jq '.data.server.flavor.id' "$resp")
    CINDER_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$resp")

    local _d_name="$instance_name" _d_status="$status" _d_flavor="$flavor_id" _d_vol="$CINDER_VOLUME_ID"
    [[ -z "$_d_name" || "$_d_name" == "null" ]] && _d_name="-"
    [[ -z "$_d_status" || "$_d_status" == "null" ]] && _d_status="-"
    [[ -z "$_d_flavor" || "$_d_flavor" == "null" ]] && _d_flavor="-"
    [[ -z "$_d_vol" || "$_d_vol" == "null" ]] && _d_vol="-"

    if [[ -n "$instance_name" && "$instance_name" != "null" ]]; then
      _cb_cinder_append_ids_exports CINDER_VOLUME_ID
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Name" "$_d_name" "ID" "$CINDER_INSTANCE_ID" "Status" "$_d_status" \
        "Flavor ID" "$_d_flavor" "Boot Volume ID" "$_d_vol"
      return 0
    fi
    cb_step_fail_validate_here "instance_name 누락 또는 null" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}"
    return 1
  }

  # 19. INT-CON-040 — 볼륨 스냅샷 생성
  create_cinder_volume_snapshot() {
    if [[ -z "$CINDER_VOLUME_ID" ]]; then
      cb_step_fail_validate_here "CINDER_VOLUME_ID 없음" "상세조회 단계를 먼저 완료하세요."
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "Cinder 볼륨 스냅샷 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/snapshots" -d '{
      "snapshot": {
        "name": "'"$CINDER_VOLUME_SNAPSHOT_NAME"'",
        "description": "",
        "volumeId": "'"$CINDER_VOLUME_ID"'",
        "force": true
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    local volume_snapshot_id _snap_list
    volume_snapshot_id=$(safe_jq '.data.snapshot.id // .data.volumeSnapshot.id // .data.id // .id' "$resp")
    if [[ -z "$volume_snapshot_id" || "$volume_snapshot_id" == "null" ]]; then
      _snap_list=$(curl "${CURL_OPTS[@]}" -s -X GET "$DOMAIN/block-storage/volumes/snapshots" 2>/dev/null) || true
      volume_snapshot_id=$(echo "$_snap_list" | $JQ_CMD -r --arg n "$CINDER_VOLUME_SNAPSHOT_NAME" '
        (.data // [] | if type == "array" then . else .snapshots // [] end)
        | map(select(.name == $n)) | .[0].id // empty' 2>/dev/null)
    fi
    if [[ -z "$volume_snapshot_id" || "$volume_snapshot_id" == "null" ]]; then
      cb_step_fail_validate_here "스냅샷 ID 추출 실패"
      return 1
    fi
    CINDER_VOLUME_SNAPSHOT_ID="$volume_snapshot_id"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${CINDER_VOLUME_SNAPSHOT_NAME:-}" "ID" "$volume_snapshot_id"
    _cb_cinder_append_ids_exports CINDER_VOLUME_SNAPSHOT_ID CINDER_VOLUME_SNAPSHOT_NAME
    return 0
  }

  # 20. INT-CON-040 — 볼륨 스냅샷 available 대기
  wait_cinder_volume_snapshot_available() {
    if [[ -z "$CINDER_VOLUME_SNAPSHOT_ID" ]]; then
      cb_step_fail_validate_here "CINDER_VOLUME_SNAPSHOT_ID 없음"
      return 1
    fi
    _cinder_poll_snapshot_until_available "$CINDER_VOLUME_SNAPSHOT_ID"
  }

  # 21. INT-CON-040 — 볼륨 스냅샷 기반 인스턴스 생성
  create_instance_from_cinder_volume_snapshot() {
    if [[ -z "$CINDER_VOLUME_SNAPSHOT_ID" ]]; then
      cb_step_fail_validate_here "CINDER_VOLUME_SNAPSHOT_ID 없음"
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "볼륨 스냅샷 기반 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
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
            "name": "'"$SG_NAME"'"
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
        "userData": "#!/bin/bash\necho \"root:cloud1234\" | chpasswd",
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

    local server_id server_name server_status
    server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    server_name=$(safe_jq '.data.server.name // .data.name // empty' "$resp")
    server_status=$(safe_jq '.data.server.status // .data.status // empty' "$resp")
    if [[ -z "$server_id" || "$server_id" == "null" ]]; then
      cb_step_fail_validate_here "인스턴스 ID 추출 실패"
      return 1
    fi
    [[ -z "$server_name" || "$server_name" == "null" ]] && server_name="$CINDER_VOL_SNAP_INSTANCE_NAME"
    CINDER_VOL_SNAP_INSTANCE_ID="$server_id"
    CINDER_VOL_SNAP_INSTANCE_NAME="$server_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${CINDER_VOL_SNAP_INSTANCE_NAME:-}" "ID" "$server_id" "Status" "${server_status:-?}"
    _cb_cinder_append_ids_exports CINDER_VOL_SNAP_INSTANCE_ID CINDER_VOL_SNAP_INSTANCE_NAME
    return 0
  }

  # 22. INT-CON-040 — 스냅샷 부트 인스턴스 ACTIVE 대기
  wait_cinder_vol_snap_instance_active() {
    _cinder_require_instance_active "$CINDER_VOL_SNAP_INSTANCE_ID" "$CINDER_VOL_SNAP_INSTANCE_NAME" \
      "CINDER_VOL_SNAP_INSTANCE_ID"
  }

  # 23. INT-CON-041 — 볼륨 QoS 생성
  create_cinder_volume_qos() {
    local resp rc msg
    cb_step_safe_curl_into resp "Cinder용 볼륨 QoS 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type-qos" -d '{
      "qos_specs": {
        "name": "'"$CINDER_QOS_NAME"'",
        "consumer": "front-end"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    local qos_id qos_name qos_consumer
    qos_id=$(safe_jq '.data.qosSpecs.id // .data.id // .id' "$resp")
    qos_name=$(safe_jq '.data.qosSpecs.name' "$resp")
    qos_consumer=$(safe_jq '.data.qosSpecs.consumer' "$resp")

    if [[ -z "$qos_id" || "$qos_id" == "null" ]]; then
      cb_step_fail_validate_here "QoS ID 추출 실패" "qos_id: ${qos_id:-}"
      return 1
    fi
    CINDER_QOS_ID="$qos_id"
    CINDER_QOS_NAME="$qos_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$CINDER_QOS_NAME" "ID" "$qos_id" "Consumer" "${qos_consumer:-}"
    _cb_cinder_append_ids_exports CINDER_QOS_ID CINDER_QOS_NAME
    return 0
  }

  # 24. INT-CON-041 — 볼륨 QoS 메타데이터 추가
  add_cinder_volume_qos_metadata() {
    if [[ -z "$CINDER_QOS_ID" ]]; then
      cb_step_fail_validate_here "CINDER_QOS_ID 없음" "Cinder QoS 생성 단계를 먼저 완료하세요."
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "Cinder용 볼륨 QoS 메타데이터 추가" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type-qos-meta" -d '{
      "qosId": "'"$CINDER_QOS_ID"'",
      "qosSpecs": {
        "read_iops_sec": "100",
        "write_iops_sec": "100"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "QoS ID" "$CINDER_QOS_ID"
    return 0
  }

  # 25. INT-CON-041 — QoS 볼륨 타입 생성
  create_cinder_qos_volume_type() {
    local resp rc msg
    cb_step_safe_curl_into resp "Cinder용 QoS 볼륨 타입 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type" -d '{
      "volumeType": {
        "name": "'"$CINDER_QOS_VOLUME_TYPE_NAME"'",
        "description": "",
        "osVolumeTypeAccessIsPublic": true,
        "extraSpecs": {}
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    local volume_type_id volume_type_name
    volume_type_id=$(safe_jq '.data.volumeType.id // .data.id // .id' "$resp")
    volume_type_name=$(safe_jq '.data.volumeType.name' "$resp")
    if [[ -z "$volume_type_id" || "$volume_type_id" == "null" ]]; then
      cb_step_fail_validate_here "QoS 볼륨 타입 ID 추출 실패"
      return 1
    fi
    CINDER_QOS_VOLUME_TYPE_ID="$volume_type_id"
    CINDER_QOS_VOLUME_TYPE_NAME="$volume_type_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${CINDER_QOS_VOLUME_TYPE_NAME:-}" "ID" "$volume_type_id"
    _cb_cinder_append_ids_exports CINDER_QOS_VOLUME_TYPE_ID CINDER_QOS_VOLUME_TYPE_NAME
    return 0
  }

  # 26. INT-CON-041 — 볼륨 타입–QoS 연결
  associate_cinder_volume_type_with_qos() {
    if [[ -z "$CINDER_QOS_ID" ]]; then
      cb_step_fail_validate_here "CINDER_QOS_ID 없음"
      return 1
    fi
    if [[ -z "$CINDER_QOS_VOLUME_TYPE_ID" ]]; then
      cb_step_fail_validate_here "CINDER_QOS_VOLUME_TYPE_ID 없음"
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "Cinder용 볼륨 타입과 QoS 연결" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/volume-type-qos/$CINDER_QOS_ID/associate?volumeTypeId=$CINDER_QOS_VOLUME_TYPE_ID" || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "QoS ID" "$CINDER_QOS_ID" "Volume Type ID" "$CINDER_QOS_VOLUME_TYPE_ID"
    return 0
  }

  # 27. INT-CON-041 — QoS 연동 볼륨 생성
  create_qos_volume() {
    if [[ -z "$CINDER_QOS_VOLUME_TYPE_ID" ]]; then
      cb_step_fail_validate_here "CINDER_QOS_VOLUME_TYPE_ID 없음"
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "QoS specs 연동 볼륨 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$QOS_VOLUME_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "size": 10,
        "volumeTypeId": "'"$CINDER_QOS_VOLUME_TYPE_ID"'",
        "imageId": "'"$IMAGE_ID"'"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    local volume_id volume_name volume_size volume_status
    volume_id=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    volume_name=$(safe_jq '.data.volume.name' "$resp")
    volume_size=$(safe_jq '.data.volume.size' "$resp")
    volume_status=$(safe_jq '.data.volume.status' "$resp")
    if [[ -z "$volume_id" || "$volume_id" == "null" ]]; then
      cb_step_fail_validate_here "볼륨 ID 추출 실패"
      return 1
    fi
    QOS_VOLUME_ID="$volume_id"
    QOS_VOLUME_NAME="$volume_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$QOS_VOLUME_NAME" "ID" "$volume_id" "size(GB)" "${volume_size:-?}" "Status" "${volume_status:-?}"
    _cb_cinder_append_ids_exports QOS_VOLUME_ID QOS_VOLUME_NAME
    return 0
  }

  # 28. INT-CON-041 — QoS 볼륨 available 대기
  wait_qos_volume_available() {
    _cinder_require_volume_available "$QOS_VOLUME_ID" "QOS_VOLUME_ID"
  }

  # 29. INT-CON-041 — QoS용 DHCP 인스턴스 생성
  create_qos_dhcp_instance() {
    _cinder_post_dhcp_server QOS_INSTANCE_ID QOS_INSTANCE_NAME \
      "$QOS_INSTANCE_NAME" "QoS용 DHCP 인스턴스 생성" true 1 "인스턴스 ID 추출 실패"
  }

  # 30. INT-CON-041 — QoS 인스턴스 ACTIVE 대기
  wait_qos_instance_active() {
    _cinder_require_instance_active "$QOS_INSTANCE_ID" "$QOS_INSTANCE_NAME" "QOS_INSTANCE_ID"
  }

  # 31. INT-CON-041 — QoS 볼륨 인스턴스 연결
  attach_qos_volume_to_instance() {
    if [[ -z "$QOS_VOLUME_ID" ]]; then
      cb_step_fail_validate_here "QOS_VOLUME_ID 없음"
      return 1
    fi
    if [[ -z "$QOS_INSTANCE_ID" ]]; then
      cb_step_fail_validate_here "QOS_INSTANCE_ID 없음"
      return 1
    fi
    _cinder_post_attach_and_wait_in_use "$QOS_VOLUME_ID" "$QOS_INSTANCE_ID" "QoS 볼륨 인스턴스 연결"
  }

  # 실제 실행 순서는 아래 try_step 목록 기준 (039·040 단계 교차)
  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Cinder 리소스 생성 실행 중 — cb_create_cinder.sh"
  try_step "INT-CON-038" "공유 가능 볼륨 타입 생성" create_cinder_shared_volume_type
  try_step "INT-CON-038" "Cinder용 DHCP 인스턴스 1 생성" create_cinder_dhcp_instance1
  try_step "INT-CON-038" "Cinder용 인스턴스 1 ACTIVE 대기" wait_cinder_instance1_active
  try_step "INT-CON-038" "Cinder용 DHCP 인스턴스 2 생성" create_cinder_dhcp_instance2
  try_step "INT-CON-038" "Cinder용 인스턴스 2 ACTIVE 대기" wait_cinder_instance2_active
  try_step "INT-CON-038" "공유 가능 볼륨 생성 (인스턴스 연결용)" create_shared_volume_for_instances
  try_step "INT-CON-038" "공유 가능 볼륨 AVAILABLE 대기" wait_shared_volume_available
  try_step "INT-CON-038" "공유 가능 볼륨을 인스턴스 1에 연결" attach_shared_volume_to_instance1
  try_step "INT-CON-038" "공유 가능 볼륨을 인스턴스 2에 연결" attach_shared_volume_to_instance2
  try_step "INT-CON-040" "볼륨 스냅샷 인스턴스 생성" create_cinder_dhcp_instance
  try_step "INT-CON-040" "볼륨 스냅샷 인스턴스 ACTIVE 대기" wait_cinder_instance_active
  try_step "INT-CON-039" "Cinder 인스턴스용 볼륨 1 생성" create_volume1_for_cinder_instance
  try_step "INT-CON-039" "볼륨 1 AVAILABLE 대기" wait_volume1_available
  try_step "INT-CON-039" "Cinder 인스턴스용 볼륨 2 생성" create_volume2_for_cinder_instance
  try_step "INT-CON-039" "볼륨 2 AVAILABLE 대기" wait_volume2_available
  try_step "INT-CON-039" "볼륨 1을 Cinder 인스턴스에 연결" attach_volume1_to_cinder_instance
  try_step "INT-CON-039" "볼륨 2를 Cinder 인스턴스에 연결" attach_volume2_to_cinder_instance
  try_step "INT-CON-040" "볼륨 스냅샷 인스턴스 상세조회" get_cinder_instance_details
  try_step "INT-CON-040" "볼륨 스냅샷용 인스턴스의 볼륨 스냅샷 생성" create_cinder_volume_snapshot
  try_step "INT-CON-040" "볼륨 스냅샷 AVAILABLE 대기" wait_cinder_volume_snapshot_available
  try_step "INT-CON-040" "볼륨 스냅샷 기반 인스턴스 생성" create_instance_from_cinder_volume_snapshot
  try_step "INT-CON-040" "볼륨 스냅샷 기반 인스턴스 ACTIVE 대기" wait_cinder_vol_snap_instance_active
  try_step "INT-CON-041" "볼륨 QoS 생성" create_cinder_volume_qos
  try_step "INT-CON-041" "볼륨 QoS 메타데이터 추가" add_cinder_volume_qos_metadata
  try_step "INT-CON-041" "QoS 볼륨 타입 생성" create_cinder_qos_volume_type
  try_step "INT-CON-041" "볼륨 타입–QoS 연결" associate_cinder_volume_type_with_qos
  try_step "INT-CON-041" "QoS Specs 연동 볼륨 타입을 사용한 볼륨 생성" create_qos_volume
  try_step "INT-CON-041" "QoS 볼륨 AVAILABLE 대기" wait_qos_volume_available
  try_step "INT-CON-041" "QoS용 DHCP 인스턴스 생성" create_qos_dhcp_instance
  try_step "INT-CON-041" "QoS 인스턴스 ACTIVE 대기" wait_qos_instance_active
  try_step "INT-CON-041" "QoS 볼륨을 인스턴스에 연결" attach_qos_volume_to_instance

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_CINDER" "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
}