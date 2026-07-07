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

# 업로드 이미지 active 폴링 (common 출력 + _cb_step_fetch_image_status)
_cinder_poll_image_until_active() {
  local image_id="$1"
  local interval max_sec max_attempts
  local status="" status_lc="" _i elapsed=0
  local -i lw="${CB_STEP_RESULT_LABEL_WIDTH:-20}"

  interval="$(_cinder_poll_positive_int "$CINDER_POLL_INTERVAL" 5)"
  max_sec="${TIMEOUT_SNAP_ACTIVE:-1800}"
  max_attempts=$(( (max_sec + interval - 1) / interval ))

  _cb_step_poll_print_header 0 "볼륨 업로드 이미지 ACTIVE 대기" "$max_sec" "$interval" ""
  printf '   %-*s : %s\n' "$lw" "Image ID" "$image_id"

  cb_step_poll_progress_init
  for (( _i = 1; _i <= max_attempts; _i++ )); do
    sleep "$interval"
    elapsed=$((_i * interval))
    status=$(_cb_step_fetch_image_status "$image_id")
    status_lc=$(echo "$status" | tr '[:upper:]' '[:lower:]')
    [[ -z "$status_lc" ]] && status_lc="?"
    cb_step_poll_progress_maybe_emit "$((max_sec - elapsed))" "$status_lc" "$elapsed"

    if [[ "$status_lc" == "active" ]]; then
      _cb_step_emit_poll_target_reached "active" "$elapsed"
      _CINDER_LAST_IMAGE_POLL_STATUS="$status_lc"
      return 0
    fi
    if [[ "$status_lc" == "error" || "$status_lc" == "killed" || "$status_lc" == "deleted" ]]; then
      _CINDER_LAST_IMAGE_POLL_STATUS="$status_lc"
      return 1
    fi
  done

  _CINDER_LAST_IMAGE_POLL_STATUS="${status_lc:-?}"
  return 1
}

# common poll 프리미티브로 ACTIVE poll 후 Status/Name/ID 확인 (단독 inst 1대용)
_cinder_confirm_instance_active() {
  local id="$1" name="$2" err_label="$3" stage_label="${4:-인스턴스 ACTIVE 상태 확인}"
  local attempts interval max_sec i elapsed=0 st st_lower

  [[ -z "$id" || "$id" == "null" ]] && {
    cb_step_fail_validate_here "${err_label} 없음"
    return 1
  }

  attempts="$(_cinder_poll_positive_int "${CINDER_INSTANCE_ACTIVE_POLL_ATTEMPTS}" 60)"
  interval="$(_cinder_poll_positive_int "$CINDER_POLL_INTERVAL" 5)"
  max_sec=$(( attempts * interval ))

  _cb_step_poll_print_header 0 "$stage_label" "$max_sec" "$interval" "$name"
  cb_step_poll_progress_init
  for ((i = 1; i <= attempts; i++)); do
    sleep "$interval"
    elapsed=$((i * interval))
    st=$(_cb_step_fetch_server_status "$id")
    cb_step_poll_progress_maybe_emit "$((max_sec - elapsed))" "${st:-}" "$elapsed"
    st_lower=$(printf '%s' "${st:-}" | tr '[:upper:]' '[:lower:]')
    if [[ "$st_lower" == "active" ]]; then
      _cb_step_emit_poll_target_reached "ACTIVE" "$elapsed"
      cb_step_emit_kv_block_then_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "📄 확인 결과" 10 \
        "Status" "ACTIVE" \
        "Name" "${name:-?}" \
        "ID" "${id:-?}"
      return 0
    fi
    if [[ "$st_lower" == "error" ]]; then
      cb_step_fail_validate_here "${stage_label} ERROR 상태" "Status: $st"
      return 1
    fi
  done

  cb_step_fail_validate_here "${stage_label} ACTIVE 확인 시간 초과" \
    "Last status: ${st:-TIMEOUT}" \
    "Hint" "${err_label} — 앞 단계(생성) 성공 여부를 확인하세요."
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

  echo "⏳ ${CB_TRY_STEP_TITLE:-볼륨 스냅샷 available 대기} (max ${max_sec}s)"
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
  CINDER_EMPTY_VOLUME_NAME="${prefix}vol-empty-$TS"
  CINDER_EMPTY_VOL_SNAPSHOT_NAME="${prefix}snap-empty-$TS"
  CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_NAME="${prefix}vol-esnap-$TS"
  CINDER_OS_IMAGE_VOLUME_NAME="${prefix}vol-osimg-$TS"
  CINDER_VOLUME_UPLOAD_IMAGE_NAME="${prefix}img-volup-$TS"
  CINDER_INSTANCE_FROM_VOL_IMAGE_NAME="${prefix}vm-volimg-$TS"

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

  # 볼륨 ID 검증 후 available 폴링 (cb_step_poll_volume_until_status)
  _cinder_require_volume_available() {
    local vid="$1" err_label="$2" attempts="${3:-}"
    local interval max_sec rc
    [[ -z "$vid" || "$vid" == "null" ]] && { cb_step_fail_validate_here "${err_label} 없음"; return 1; }

    attempts="$(_cinder_poll_positive_int "${attempts:-$CINDER_VOLUME_POLL_ATTEMPTS}" 24)"
    interval="$(_cinder_poll_positive_int "$CINDER_POLL_INTERVAL" 5)"
    max_sec=$((attempts * interval))

    rc=0
    cb_step_poll_volume_until_status "$vid" "available" "$max_sec" "$interval" || rc=$?

    case "$rc" in
      0) cb_step_pass_here; return 0 ;;
      3)
        cb_step_fail_validate_here "볼륨 없음 (NOT FOUND)" "Volume ID" "$vid"
        return 1
        ;;
      *)
        if [[ "${CB_STEP_LAST_VOLUME_POLL_STATUS:-}" == error || \
              "${CB_STEP_LAST_VOLUME_POLL_STATUS:-}" == error_deleting ]]; then
          cb_step_fail_validate_here "볼륨 오류 상태: ${CB_STEP_LAST_VOLUME_POLL_STATUS}"
        else
          cb_step_fail_validate_here \
            "available 상태 대기 실패 (상태: ${CB_STEP_LAST_VOLUME_POLL_STATUS:-?}, ${max_sec}초 타임아웃)"
        fi
        return 1
        ;;
    esac
  }

  # 이미지 ID 검증 후 active 폴링 (_cinder_poll_image_until_active + common 출력)
  _cinder_require_image_active() {
    local image_id="$1" err_label="$2"
    local timeout="${TIMEOUT_SNAP_ACTIVE:-1800}"
    [[ -z "$image_id" || "$image_id" == "null" ]] && { cb_step_fail_validate_here "${err_label} 없음"; return 1; }

    if _cinder_poll_image_until_active "$image_id"; then
      cb_step_pass_here
      return 0
    fi
    if [[ "${_CINDER_LAST_IMAGE_POLL_STATUS:-}" == error || \
          "${_CINDER_LAST_IMAGE_POLL_STATUS:-}" == killed || \
          "${_CINDER_LAST_IMAGE_POLL_STATUS:-}" == deleted ]]; then
      cb_step_fail_validate_here "이미지 오류 상태: ${_CINDER_LAST_IMAGE_POLL_STATUS}"
    else
      cb_step_fail_validate_here \
        "이미지 ACTIVE 대기 실패 (상태: ${_CINDER_LAST_IMAGE_POLL_STATUS:-?}, ${timeout}초 타임아웃)"
    fi
    return 1
  }

  # 볼륨 attach POST 및 in-use 폴링 (cb_step_poll_volume_until_status)
  _cinder_post_attach_and_wait_in_use() {
    local vol_id="$1" server_id="$2" curl_label="$3"
    local resp rc msg max_attempts interval max_sec rc_poll=0
    cb_step_safe_curl_into resp "$curl_label" "${CURL_OPTS[@]}" -X POST \
      "$DOMAIN/block-storage/volumes/$vol_id/server/$server_id/action/attach-server" -d '{}' \
      || { cb_step_fail_after_safe_curl "$resp"; return 1; }
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    max_attempts="$(_cinder_poll_positive_int "$CINDER_VOLUME_ATTACH_IN_USE_POLL_ATTEMPTS" 24)"
    interval="$(_cinder_poll_positive_int "$CINDER_POLL_INTERVAL" 5)"
    max_sec=$((max_attempts * interval))

    export CB_STEP_VOLUME_POLL_TITLE="연결 수락 · in-use 대기"
    cb_step_poll_volume_until_status "$vol_id" "in-use" "$max_sec" "$interval" || rc_poll=$?
    unset CB_STEP_VOLUME_POLL_TITLE 2>/dev/null || true

    case "$rc_poll" in
      0)
        cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
          "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
          "Volume ID" "$vol_id" "Status" "in-use"
        return 0
        ;;
      3)
        cb_step_fail_validate_here "볼륨 없음 (NOT FOUND)" "Volume ID" "$vol_id"
        return 1
        ;;
      *)
        if [[ "${CB_STEP_LAST_VOLUME_POLL_STATUS:-}" == error || \
              "${CB_STEP_LAST_VOLUME_POLL_STATUS:-}" == error_deleting ]]; then
          cb_step_fail_validate_here "볼륨 오류 상태: ${CB_STEP_LAST_VOLUME_POLL_STATUS}"
        else
          cb_step_fail_validate_here "in-use 도달 실패 (최종: ${CB_STEP_LAST_VOLUME_POLL_STATUS:-?})"
        fi
        return 1
        ;;
    esac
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
        "userData": "",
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
      "Name" "${out_name:-}" "ID" "$server_id"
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

  # 3. INT-CON-038 — DHCP 인스턴스 2 생성
  create_cinder_dhcp_instance2() {
    _cinder_post_dhcp_server CINDER_INSTANCE_ID2 CINDER_INSTANCE_NAME2 \
      "$CINDER_INSTANCE_NAME2" "Cinder용 DHCP 인스턴스 2 생성" false 0 "인스턴스 2 ID 추출 실패"
  }

  # 4. INT-CON-038 — 공유 볼륨 생성 (멀티어태치)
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
        "volumeTypeId": "'"$CINDER_VOLUME_TYPE_ID"'"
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
    pre_st=$(_cb_step_fetch_volume_status "$SHARED_VOLUME_FOR_INSTANCES_ID")
    if [[ "$pre_st" == "__NOT_FOUND__" ]]; then
      cb_step_fail_validate_here "볼륨 없음 (NOT FOUND)" "Volume ID" "$SHARED_VOLUME_FOR_INSTANCES_ID"
      return 1
    fi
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
    final_st=$(_cb_step_fetch_volume_status "$SHARED_VOLUME_FOR_INSTANCES_ID")
    if [[ "$final_st" == "__NOT_FOUND__" ]]; then
      cb_step_fail_validate_here "볼륨 없음 (NOT FOUND)" "Volume ID" "$SHARED_VOLUME_FOR_INSTANCES_ID"
      return 1
    fi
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

  # 11. INT-CON-039 — 인스턴스용 볼륨 1 생성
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
      "Name" "${CINDER_VOL_SNAP_INSTANCE_NAME:-}" "ID" "$server_id"
    _cb_cinder_append_ids_exports CINDER_VOL_SNAP_INSTANCE_ID CINDER_VOL_SNAP_INSTANCE_NAME
    return 0
  }

  # 22. INT-CON-040 — 스냅샷 부트 인스턴스 ACTIVE 확인
  wait_cinder_vol_snap_instance_active() {
    _cinder_confirm_instance_active "$CINDER_VOL_SNAP_INSTANCE_ID" "$CINDER_VOL_SNAP_INSTANCE_NAME" \
      "CINDER_VOL_SNAP_INSTANCE_ID" "볼륨 스냅샷 기반 인스턴스 ACTIVE 상태 확인"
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
    _cinder_require_volume_available "$QOS_VOLUME_ID" "QOS_VOLUME_ID" 120
  }

  # 29. INT-CON-041 — QoS용 DHCP 인스턴스 생성
  create_qos_dhcp_instance() {
    _cinder_post_dhcp_server QOS_INSTANCE_ID QOS_INSTANCE_NAME \
      "$QOS_INSTANCE_NAME" "QoS용 DHCP 인스턴스 생성" true 1 "인스턴스 ID 추출 실패"
  }

  # 01b. INT-CON-038 · INT-CON-040 · INT-CON-041 — 일괄 생성 (POST만, TC별 try_step)
  create_all_cinder_instances() {
    try_step "INT-CON-038" "Cinder용 DHCP 인스턴스 1 생성" create_cinder_dhcp_instance1 || return 1
    try_step "INT-CON-038" "Cinder용 DHCP 인스턴스 2 생성" create_cinder_dhcp_instance2 || return 1
    try_step "INT-CON-040" "볼륨 스냅샷 인스턴스 생성" create_cinder_dhcp_instance || return 1
    try_step "INT-CON-041" "QoS용 DHCP 인스턴스 생성" create_qos_dhcp_instance || return 1
  }

  # CB_WAIT_FINAL_STATUSES(id:status;) 에서 인스턴스 status 추출
  _cb_cinder_status_from_wait_final() {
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
  _cb_cinder_run_batch_active_wait_once() {
    [[ "${_CINDER_BATCH_ACTIVE_WAIT_DONE:-}" == "1" ]] && return 0

    local _id batch_ids_csv batch_timeout interval
    for _id in "$CINDER_INSTANCE_ID1" "$CINDER_INSTANCE_ID2" "$CINDER_INSTANCE_ID" "$QOS_INSTANCE_ID"; do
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

    batch_ids_csv="$CINDER_INSTANCE_ID1,$CINDER_INSTANCE_ID2,$CINDER_INSTANCE_ID,$QOS_INSTANCE_ID"
    batch_timeout="${TIMEOUT_VM_ACTIVE:-600}"
    interval="${CINDER_POLL_INTERVAL:-5}"

    cb_wait_resources_settled \
      "Cinder 인스턴스 4대" \
      "$batch_ids_csv" \
      "$DOMAIN/compute/servers/%s" \
      ".data.server.status" \
      "ACTIVE" \
      "ERROR" \
      "$batch_timeout" \
      "$interval"

    _CINDER_BATCH_ACTIVE_WAIT_DONE=1
    return 0
  }

  # inst별 ACTIVE 확인 ($3=1이면 4대 모두 ACTIVE 시 일괄 요약 블록 출력)
  _cb_cinder_assert_instance_active() {
    local instance_id="$1" instance_name="$2" emit_batch_summary="${3:-0}"
    local st active_count="${CB_WAIT_SUCCESS_COUNT:-0}" expected=4

    if [[ "${_CINDER_BATCH_ACTIVE_WAIT_DONE:-}" != "1" ]]; then
      cb_step_fail_validate_here "일괄 ACTIVE 확인: poll 미완료" \
        "앞 단계(settled 대기) 성공 여부를 확인하세요"
      return 1
    fi

    st=$(_cb_cinder_status_from_wait_final "$instance_id") || st=""
    if [[ "$st" == "ACTIVE" ]]; then
      if [[ "$emit_batch_summary" == "1" && "$active_count" -eq "$expected" ]]; then
        local _cinder_active_names="${CINDER_INSTANCE_NAME1:-?} · ${CINDER_INSTANCE_NAME2:-?} · ${CINDER_INSTANCE_NAME:-?} · ${QOS_INSTANCE_NAME:-?}"
        cb_step_emit_kv_block_then_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "📄 확인 결과" 10 \
          "ACTIVE" "${active_count}/${expected}" \
          "Names" "$_cinder_active_names"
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

  # 02. INT-CON-038 — 인스턴스 1 ACTIVE 확인 (일괄 poll 후 TC 독립 AT)
  wait_cinder_instance1_active() {
    _cb_cinder_assert_instance_active "$CINDER_INSTANCE_ID1" "$CINDER_INSTANCE_NAME1" 1
  }

  # 03. INT-CON-038 — 인스턴스 2 ACTIVE 확인
  wait_cinder_instance2_active() {
    _cb_cinder_assert_instance_active "$CINDER_INSTANCE_ID2" "$CINDER_INSTANCE_NAME2" 0
  }

  # 04. INT-CON-040 — 스냅샷용 인스턴스 ACTIVE 확인
  wait_cinder_instance_active() {
    _cb_cinder_assert_instance_active "$CINDER_INSTANCE_ID" "$CINDER_INSTANCE_NAME" 0
  }

  # 05. INT-CON-041 — QoS 인스턴스 ACTIVE 확인
  wait_qos_instance_active() {
    _cb_cinder_assert_instance_active "$QOS_INSTANCE_ID" "$QOS_INSTANCE_NAME" 0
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

  # 32. INT-CON-058 — 빈 볼륨 생성 (imageId 없음)
  create_cinder_empty_volume() {
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      cb_step_fail_validate_here "VOLUME_TYPE_ID 없음"
      return 1
    fi

    local resp rc msg volume_id volume_name
    cb_step_safe_curl_into resp "빈 볼륨 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$CINDER_EMPTY_VOLUME_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "size": 12,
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
      cb_step_fail_validate_here "빈 볼륨 ID 추출 실패"
      return 1
    fi
    CINDER_EMPTY_VOLUME_ID="$volume_id"
    CINDER_EMPTY_VOLUME_NAME="$volume_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${CINDER_EMPTY_VOLUME_NAME:-}" "ID" "$volume_id"
    _cb_cinder_append_ids_exports CINDER_EMPTY_VOLUME_ID CINDER_EMPTY_VOLUME_NAME
    return 0
  }

  # 33. INT-CON-058 — 빈 볼륨 AVAILABLE 대기
  wait_cinder_empty_volume_available() {
    _cinder_require_volume_available "$CINDER_EMPTY_VOLUME_ID" "CINDER_EMPTY_VOLUME_ID"
  }

  # 34. INT-CON-058 — 빈 볼륨 스냅샷 생성
  create_snapshot_from_cinder_empty_volume() {
    if [[ -z "$CINDER_EMPTY_VOLUME_ID" || "$CINDER_EMPTY_VOLUME_ID" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_EMPTY_VOLUME_ID 없음"
      return 1
    fi

    local resp rc msg snap_id
    cb_step_safe_curl_into resp "빈 볼륨 스냅샷 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/snapshots" -d '{
      "snapshot": {
        "name": "'"$CINDER_EMPTY_VOL_SNAPSHOT_NAME"'",
        "description": "",
        "volumeId": "'"$CINDER_EMPTY_VOLUME_ID"'",
        "force": true
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    snap_id=$(safe_jq '.data.snapshot.id // .data.id // .id' "$resp")
    if [[ -z "$snap_id" || "$snap_id" == "null" ]]; then
      cb_step_fail_validate_here "빈 볼륨 스냅샷 ID 추출 실패"
      return 1
    fi
    CINDER_EMPTY_VOL_SNAPSHOT_ID="$snap_id"
    CINDER_EMPTY_VOL_SNAPSHOT_NAME=$(safe_jq '.data.snapshot.name // empty' "$resp")
    [[ -z "$CINDER_EMPTY_VOL_SNAPSHOT_NAME" || "$CINDER_EMPTY_VOL_SNAPSHOT_NAME" == "null" ]] && \
      CINDER_EMPTY_VOL_SNAPSHOT_NAME="${prefix}snap-empty-$TS"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${CINDER_EMPTY_VOL_SNAPSHOT_NAME:-}" "ID" "$snap_id"
    _cb_cinder_append_ids_exports CINDER_EMPTY_VOL_SNAPSHOT_ID CINDER_EMPTY_VOL_SNAPSHOT_NAME
    return 0
  }

  # 35. INT-CON-058 — 빈 볼륨 스냅샷 AVAILABLE 대기
  wait_cinder_empty_vol_snapshot_available() {
    if [[ -z "$CINDER_EMPTY_VOL_SNAPSHOT_ID" || "$CINDER_EMPTY_VOL_SNAPSHOT_ID" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_EMPTY_VOL_SNAPSHOT_ID 없음"
      return 1
    fi
    _cinder_poll_snapshot_until_available "$CINDER_EMPTY_VOL_SNAPSHOT_ID"
  }

  # 36. INT-CON-058 — 스냅샷으로 볼륨 생성
  create_volume_from_cinder_empty_snapshot() {
    if [[ -z "$CINDER_EMPTY_VOL_SNAPSHOT_ID" || "$CINDER_EMPTY_VOL_SNAPSHOT_ID" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_EMPTY_VOL_SNAPSHOT_ID 없음"
      return 1
    fi
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      cb_step_fail_validate_here "VOLUME_TYPE_ID 없음"
      return 1
    fi

    local resp rc msg volume_id volume_name
    cb_step_safe_curl_into resp "스냅샷으로 볼륨 생성 (빈볼륨 시나리오)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "size": 12,
        "volumeTypeId": "'"$VOLUME_TYPE_ID"'",
        "snapshotId": "'"$CINDER_EMPTY_VOL_SNAPSHOT_ID"'"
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
      cb_step_fail_validate_here "스냅샷 기반 볼륨 ID 추출 실패"
      return 1
    fi
    CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID="$volume_id"
    CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_NAME="$volume_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_NAME:-}" "ID" "$volume_id"
    _cb_cinder_append_ids_exports CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_NAME
    return 0
  }

  # 37. INT-CON-058 — 스냅샷 기반 볼륨 AVAILABLE 대기
  wait_cinder_volume_from_empty_snapshot_available() {
    _cinder_require_volume_available "$CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID" "CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID"
  }

  # 38. INT-CON-059 — OS 이미지 기반 볼륨 생성
  create_cinder_os_image_based_volume() {
    if [[ -z "$IMAGE_ID" || "$IMAGE_ID" == "null" ]]; then
      cb_step_fail_validate_here "IMAGE_ID 없음"
      return 1
    fi
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      cb_step_fail_validate_here "VOLUME_TYPE_ID 없음"
      return 1
    fi

    local resp rc msg volume_id volume_name
    cb_step_safe_curl_into resp "OS 이미지 기반 볼륨 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$CINDER_OS_IMAGE_VOLUME_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "size": 12,
        "volumeTypeId": "'"$VOLUME_TYPE_ID"'",
        "imageId": "'"$IMAGE_ID"'"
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
      cb_step_fail_validate_here "OS 이미지 기반 볼륨 ID 추출 실패"
      return 1
    fi
    CINDER_OS_IMAGE_VOLUME_ID="$volume_id"
    CINDER_OS_IMAGE_VOLUME_NAME="$volume_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${CINDER_OS_IMAGE_VOLUME_NAME:-}" "ID" "$volume_id" "Source IMAGE_ID" "$IMAGE_ID"
    _cb_cinder_append_ids_exports CINDER_OS_IMAGE_VOLUME_ID CINDER_OS_IMAGE_VOLUME_NAME
    return 0
  }

  # 39. INT-CON-059 — OS 이미지 기반 볼륨 AVAILABLE 대기
  wait_cinder_os_image_volume_available() {
    _cinder_require_volume_available "$CINDER_OS_IMAGE_VOLUME_ID" "CINDER_OS_IMAGE_VOLUME_ID" 120
  }

  # 40. INT-CON-059 — 볼륨을 이미지로 업로드
  upload_cinder_os_image_volume_to_image() {
    if [[ -z "$CINDER_OS_IMAGE_VOLUME_ID" || "$CINDER_OS_IMAGE_VOLUME_ID" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_OS_IMAGE_VOLUME_ID 없음"
      return 1
    fi

    local resp rc msg new_image_id list_resp
    cb_step_safe_curl_into resp "볼륨을 이미지로 업로드" "${CURL_OPTS[@]}" -X POST \
      "$DOMAIN/block-storage/volumes/$CINDER_OS_IMAGE_VOLUME_ID/image" -d '{
      "os-volume_upload_image": {
        "image_name": "'"$CINDER_VOLUME_UPLOAD_IMAGE_NAME"'",
        "disk_format": "raw",
        "container_format": "bare",
        "force": "false"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    new_image_id=$(safe_jq '.data.imageId // .data.image.id // .data.osVolumeUploadImage.image_id // .data.id // empty' "$resp")
    if [[ -z "$new_image_id" || "$new_image_id" == "null" ]]; then
      new_image_id=$(echo "$resp" | $JQ_CMD -r '.. | objects | .image_id? // empty' 2>/dev/null | head -1)
    fi
    if [[ -n "$new_image_id" && "$new_image_id" != "null" ]]; then
      CINDER_VOLUME_UPLOAD_IMAGE_ID="$new_image_id"
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Name" "${CINDER_VOLUME_UPLOAD_IMAGE_NAME:-}" "ID" "$new_image_id"
      _cb_cinder_append_ids_exports CINDER_VOLUME_UPLOAD_IMAGE_ID CINDER_VOLUME_UPLOAD_IMAGE_NAME
      return 0
    fi

    cb_step_safe_curl_into list_resp "이미지 목록 조회 (볼륨 업로드 이미지 확인)" "${CURL_OPTS[@]}" \
      -X GET "$DOMAIN/compute/images?size=2000&page=0" || { cb_step_fail_after_safe_curl "$list_resp"; return 1; }
    new_image_id=$(echo "$list_resp" | $JQ_CMD -r --arg n "$CINDER_VOLUME_UPLOAD_IMAGE_NAME" '
      (.data // [] | if type == "array" then . else .images // [] end)
      | map(select(.name == $n)) | .[0].id // empty' 2>/dev/null)
    if [[ -z "$new_image_id" || "$new_image_id" == "null" ]]; then
      cb_step_fail_validate_here "볼륨 업로드 이미지 ID 추출 실패" \
        "Name" "${CINDER_VOLUME_UPLOAD_IMAGE_NAME:-?}"
      return 1
    fi
    CINDER_VOLUME_UPLOAD_IMAGE_ID="$new_image_id"
    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${CINDER_VOLUME_UPLOAD_IMAGE_NAME:-}" "ID" "$new_image_id" "Note" "이미지 목록에서 ID 확인"
    _cb_cinder_append_ids_exports CINDER_VOLUME_UPLOAD_IMAGE_ID CINDER_VOLUME_UPLOAD_IMAGE_NAME
    return 0
  }

  # 41. INT-CON-059 — 볼륨 업로드 이미지 ACTIVE 대기
  wait_cinder_volume_upload_image_active() {
    _cinder_require_image_active "$CINDER_VOLUME_UPLOAD_IMAGE_ID" "CINDER_VOLUME_UPLOAD_IMAGE_ID"
  }

  # 42. INT-CON-059 — 볼륨 업로드 이미지로 인스턴스 생성
  create_instance_from_volume_upload_image() {
    if [[ -z "$CINDER_VOLUME_UPLOAD_IMAGE_ID" || "$CINDER_VOLUME_UPLOAD_IMAGE_ID" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_VOLUME_UPLOAD_IMAGE_ID 없음"
      return 1
    fi

    local resp rc msg server_id server_name
    cb_step_safe_curl_into resp "볼륨 업로드 이미지로 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$CINDER_INSTANCE_FROM_VOL_IMAGE_NAME"'",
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
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    server_name=$(safe_jq '.data.server.name // .data.name // empty' "$resp")
    if [[ -z "$server_id" || "$server_id" == "null" ]]; then
      cb_step_fail_validate_here "인스턴스 ID 추출 실패"
      return 1
    fi
    [[ -z "$server_name" || "$server_name" == "null" ]] && server_name="$CINDER_INSTANCE_FROM_VOL_IMAGE_NAME"
    CINDER_INSTANCE_FROM_VOL_IMAGE_ID="$server_id"
    CINDER_INSTANCE_FROM_VOL_IMAGE_NAME="$server_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${CINDER_INSTANCE_FROM_VOL_IMAGE_NAME:-}" "ID" "$server_id" \
      "Image ID" "$CINDER_VOLUME_UPLOAD_IMAGE_ID"
    _cb_cinder_append_ids_exports CINDER_INSTANCE_FROM_VOL_IMAGE_ID CINDER_INSTANCE_FROM_VOL_IMAGE_NAME
    return 0
  }

  # 43. INT-CON-059 — 볼륨 업로드 이미지 인스턴스 ACTIVE 확인
  wait_cinder_instance_from_vol_image_active() {
    _cinder_confirm_instance_active "$CINDER_INSTANCE_FROM_VOL_IMAGE_ID" \
      "$CINDER_INSTANCE_FROM_VOL_IMAGE_NAME" "CINDER_INSTANCE_FROM_VOL_IMAGE_ID" \
      "볼륨 업로드 이미지 인스턴스 ACTIVE 상태 확인"
  }

  # try_step 순서·의존성 고정 (함수 주석 번호·TSV와 동일)
  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Cinder 리소스 생성 실행 중 — cb_create_cinder.sh"
  ui_divider thick
  echo ""
  try_step "INT-CON-038" "공유 가능 볼륨 타입 생성" create_cinder_shared_volume_type

  # --- 일괄 생성 (POST) ---
  echo -e "${LIGHT_BLUE:-}${BOLD:-}🚀 [일괄 생성] Cinder용 인스턴스 4대 생성 요청 (POST)${NC:-}"
  export CB_STEP_SKIP_LEADING_DIVIDER=1
  create_all_cinder_instances
  echo ""

  # --- 일괄 ACTIVE 확인 (GET) — settled poll 1회 후 inst별 TC try_step ---
  echo -e "${LIGHT_BLUE:-}${BOLD:-}🚀 [일괄 대기] Cinder용 인스턴스 4대 ACTIVE 상태 확인 (GET)${NC:-}"
  _cb_cinder_run_batch_active_wait_once
  export CB_STEP_SKIP_LEADING_DIVIDER=1
  try_step "INT-CON-038" "Cinder용 인스턴스 1 ACTIVE 확인" wait_cinder_instance1_active
  try_step "INT-CON-038" "Cinder용 인스턴스 2 ACTIVE 확인" wait_cinder_instance2_active
  try_step "INT-CON-040" "볼륨 스냅샷 인스턴스 ACTIVE 확인" wait_cinder_instance_active
  try_step "INT-CON-041" "QoS 인스턴스 ACTIVE 확인" wait_qos_instance_active
  echo ""

  try_step "INT-CON-038" "공유 가능 볼륨 생성 (인스턴스 연결용)" create_shared_volume_for_instances
  try_step "INT-CON-038" "공유 가능 볼륨 AVAILABLE 대기" wait_shared_volume_available
  try_step "INT-CON-038" "공유 가능 볼륨을 인스턴스 1에 연결" attach_shared_volume_to_instance1
  try_step "INT-CON-038" "공유 가능 볼륨을 인스턴스 2에 연결" attach_shared_volume_to_instance2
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
  try_step "INT-CON-040" "볼륨 스냅샷 기반 인스턴스 ACTIVE 확인" wait_cinder_vol_snap_instance_active
  try_step "INT-CON-041" "볼륨 QoS 생성" create_cinder_volume_qos
  try_step "INT-CON-041" "볼륨 QoS 메타데이터 추가" add_cinder_volume_qos_metadata
  try_step "INT-CON-041" "QoS 볼륨 타입 생성" create_cinder_qos_volume_type
  try_step "INT-CON-041" "볼륨 타입–QoS 연결" associate_cinder_volume_type_with_qos
  try_step "INT-CON-041" "QoS Specs 연동 볼륨 타입을 사용한 볼륨 생성" create_qos_volume
  try_step "INT-CON-041" "QoS 볼륨 AVAILABLE 대기" wait_qos_volume_available
  try_step "INT-CON-041" "QoS 볼륨을 인스턴스에 연결" attach_qos_volume_to_instance

  try_step "INT-CON-058" "빈 볼륨 생성" create_cinder_empty_volume
  try_step "INT-CON-058" "빈 볼륨 AVAILABLE 대기" wait_cinder_empty_volume_available
  try_step "INT-CON-058" "빈 볼륨 스냅샷 생성" create_snapshot_from_cinder_empty_volume
  try_step "INT-CON-058" "빈 볼륨 스냅샷 AVAILABLE 대기" wait_cinder_empty_vol_snapshot_available
  try_step "INT-CON-058" "스냅샷으로 볼륨 생성" create_volume_from_cinder_empty_snapshot
  try_step "INT-CON-058" "스냅샷 기반 볼륨 AVAILABLE 대기" wait_cinder_volume_from_empty_snapshot_available
  try_step "INT-CON-059" "OS 이미지 기반 볼륨 생성" create_cinder_os_image_based_volume
  try_step "INT-CON-059" "OS 이미지 기반 볼륨 AVAILABLE 대기" wait_cinder_os_image_volume_available
  try_step "INT-CON-059" "볼륨을 이미지로 업로드" upload_cinder_os_image_volume_to_image
  try_step "INT-CON-059" "볼륨 업로드 이미지 ACTIVE 대기" wait_cinder_volume_upload_image_active
  try_step "INT-CON-059" "볼륨 업로드 이미지로 인스턴스 생성" create_instance_from_volume_upload_image
  try_step "INT-CON-059" "볼륨 업로드 이미지 인스턴스 ACTIVE 확인" wait_cinder_instance_from_vol_image_active

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_CINDER" "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
}