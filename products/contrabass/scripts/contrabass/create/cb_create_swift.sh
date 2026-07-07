#!/bin/bash
# Contrabass Swift 리소스 생성 (볼륨 백업 스케줄링·수동 백업·복원)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config/ids/ids.contrabass.env"

CB_CREATE_TITLE_SWIFT="Swift 볼륨 백업 스케줄링"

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

# 양의 정수면 그대로, 아니면 기본값 반환
_swift_poll_positive_int() {
  local val="${1:-}" default="${2:-1}"
  [[ "$val" =~ ^[1-9][0-9]*$ ]] && printf '%s' "$val" || printf '%s' "$default"
}

# 폴링 간격·최대 시도 횟수 (환경변수로 덮어쓸 수 있음)
SWIFT_POLL_INTERVAL="$(_swift_poll_positive_int "${SWIFT_POLL_INTERVAL:-}" 5)"
SWIFT_INSTANCE_ACTIVE_POLL_ATTEMPTS="$(_swift_poll_positive_int "${SWIFT_INSTANCE_ACTIVE_POLL_ATTEMPTS:-}" 60)"
SWIFT_BACKUP_POLL_ATTEMPTS="$(_swift_poll_positive_int "${SWIFT_BACKUP_POLL_ATTEMPTS:-}" 120)"
SWIFT_VOLUME_POLL_ATTEMPTS="$(_swift_poll_positive_int "${SWIFT_VOLUME_POLL_ATTEMPTS:-}" 120)"

# 백업 목록 GET에서 backup_id의 status 조회
_swift_get_backup_status() {
  local backup_id="$1" resp status
  local _cto="${SWIFT_STATUS_POLL_CONNECT_TIMEOUT:-15}"
  local _mto="${SWIFT_STATUS_POLL_MAX_TIME:-45}"
  resp=$(curl "${CURL_OPTS[@]}" --connect-timeout "$_cto" --max-time "$_mto" \
    -X GET "$DOMAIN/block-storage/volumes/backups" 2>/dev/null)
  status=$(echo "$resp" | $JQ_CMD -r ".data[] | select(.id == \"$backup_id\") | .status" 2>/dev/null || echo "")
  if [[ -z "$status" || "$status" == "null" ]]; then
    status=$(echo "$resp" | $JQ_CMD -r ".data.backups[]? | select(.id == \"$backup_id\") | .status" 2>/dev/null || echo "")
  fi
  echo "$status"
}

# 볼륨 단건 GET에서 status 조회
_swift_get_volume_status() {
  local volume_id="$1" resp
  local _cto="${SWIFT_STATUS_POLL_CONNECT_TIMEOUT:-15}"
  local _mto="${SWIFT_STATUS_POLL_MAX_TIME:-45}"
  resp=$(curl "${CURL_OPTS[@]}" --connect-timeout "$_cto" --max-time "$_mto" \
    -X GET "$DOMAIN/block-storage/volumes/$volume_id" 2>/dev/null)
  echo "$resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo ""
}

# Swift 시나리오: try_step·tee 로그·ids.contrabass.env(단계 성공 시 append)
create_swift_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_swift_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  # fd 3·4: 원래 stdout·stderr 보관 — TC 리포트 프롬프트·FAIL 오류 블록(stderr)도 로그에 기록
  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  source "$CB_COMMON_DIR/cb_try_step.inc.sh"
  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin swift || return $?
  fi

  TS=$(date +%y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  # Swift 생성 리소스 이름 (POST 요청용)
  SWIFT_INSTANCE_NAME="${prefix}swift-backup-$TS"
  SWIFT_RESTORED_INSTANCE_NAME="${prefix}restored-inst-$TS"

  cb_reload_precondition_shared_ids
  cb_resolve_volume_type_from_precondition

  # 사전조건 env 검증
  cb_step_require_env_vars "Swift 사전조건" \
    FLAVOR_ID DHCP_NETWORK_ID SG_ID SG_NAME VOLUME_TYPE_ID IMAGE_ID || {
    if declare -F cb_tc_report_finish >/dev/null 2>&1; then
      cb_tc_report_finish
    fi
    cb_step_log_restore_stdout
    return 1
  }

  local _cb_swift_ids_header_done=0
  # 단계 성공 시 ids.contrabass.env 에 export append (%q)
  _cb_swift_append_ids_exports() {
    [[ -n "${IDS_FILE:-}" ]] || return 0
    local var _v
    mkdir -p "$(dirname "$IDS_FILE")"
    if [[ "${_cb_swift_ids_header_done:-0}" -eq 0 ]]; then
      echo "" >> "$IDS_FILE"
      echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
      echo "# Swift 리소스 (단계 성공 시 기록) $(date '+%Y-%m-%d %H:%M:%S')" >> "$IDS_FILE"
      _cb_swift_ids_header_done=1
    fi
    for var in "$@"; do
      _v="${!var-}"
      [[ -z "$_v" ]] && continue
      printf 'export %s=%q\n' "$var" "$_v" >> "$IDS_FILE"
    done
  }

  # common poll 프리미티브로 ACTIVE poll 후 Status/Name/ID 확인 (1대용)
  _swift_confirm_instance_active() {
    local id="$1" name="$2" err_label="$3" stage_label="${4:-인스턴스 ACTIVE 상태 확인}"
    local attempts interval max_sec i elapsed=0 st st_lower

    [[ -z "$id" || "$id" == "null" ]] && {
      cb_step_fail_validate_here "${err_label} 없음"
      return 1
    }

    attempts="$(_swift_poll_positive_int "${SWIFT_INSTANCE_ACTIVE_POLL_ATTEMPTS}" 60)"
    interval="$(_swift_poll_positive_int "$SWIFT_POLL_INTERVAL" 5)"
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

  _swift_get_server() {
    local -n _out_resp=$1
    local _instance_id="$2" _curl_label="${3:-}"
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

  # 백업 스케줄 직전 볼륨 ID resolve (try_step 없음)
  _swift_resolve_instance_volume_id() {
    if [[ -z "$SWIFT_INSTANCE_ID" || "$SWIFT_INSTANCE_ID" == "null" ]]; then
      cb_step_fail_validate_here "SWIFT_INSTANCE_ID 없음"
      return 1
    fi

    local resp volume_id
    _swift_get_server resp "$SWIFT_INSTANCE_ID" "" || return 1
    volume_id=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$resp")

    if [[ -n "$volume_id" && "$volume_id" != "null" ]]; then
      SWIFT_VOLUME_ID="$volume_id"
      _cb_swift_append_ids_exports SWIFT_VOLUME_ID
      return 0
    fi
    cb_step_fail_validate_here "인스턴스 볼륨 ID 추출 실패" \
      "Instance ID: ${SWIFT_INSTANCE_ID:-?}"
    return 1
  }

  # 백업 status가 available 될 때까지 폴링
  _swift_poll_backup_until_available() {
    local backup_id="$1" backup_name="${2:-${SWIFT_BACKUP_NAME:-}}"
    local max_attempts interval max_sec
    max_attempts="$(_swift_poll_positive_int "${SWIFT_BACKUP_POLL_ATTEMPTS}" 120)"
    interval="$(_swift_poll_positive_int "$SWIFT_POLL_INTERVAL" 5)"
    max_sec=$((max_attempts * interval))
    local status="" _i elapsed=0
    local -i lw="${CB_STEP_RESULT_LABEL_WIDTH:-20}"

    echo "⏳ ${CB_TRY_STEP_TITLE:-볼륨 백업 available 대기} (max ${max_sec}s)"
    printf '   %-*s : %s\n' "$lw" "Backup Name" "${backup_name:-?}"

    cb_step_poll_progress_init
    for (( _i = 1; _i <= max_attempts; _i++ )); do
      sleep "$interval"
      elapsed=$((_i * interval))
      status=$(_swift_get_backup_status "$backup_id")
      cb_step_poll_progress_maybe_emit "$((max_sec - elapsed))" "${status:-}" "$elapsed"

      if [[ "$status" == "available" ]]; then
        _cb_step_emit_poll_target_reached "available" "$elapsed"
        cb_step_pass_here
        return 0
      fi
      if [[ "$status" == "error" || "$status" == "error_deleting" ]]; then
        cb_step_fail_validate_here "볼륨 백업 오류 상태: $status"
        return 1
      fi
    done

    cb_step_fail_validate_here "available 상태 대기 실패 (마지막 상태: ${status:-?}, ${max_sec}초 타임아웃)"
    return 1
  }

  # 복원 볼륨 status가 available 될 때까지 폴링
  _swift_poll_volume_until_available() {
    local volume_id="$1" volume_name="${2:-${SWIFT_RESTORED_VOLUME_NAME:-}}"
    local max_attempts interval max_sec
    max_attempts="$(_swift_poll_positive_int "${SWIFT_VOLUME_POLL_ATTEMPTS}" 120)"
    interval="$(_swift_poll_positive_int "$SWIFT_POLL_INTERVAL" 5)"
    max_sec=$((max_attempts * interval))
    local status="" _i elapsed=0
    local -i lw="${CB_STEP_RESULT_LABEL_WIDTH:-20}"

    echo "⏳ ${CB_TRY_STEP_TITLE:-복원된 볼륨 available 대기} (max ${max_sec}s)"
    printf '   %-*s : %s\n' "$lw" "Volume Name" "${volume_name:-?}"

    cb_step_poll_progress_init
    for (( _i = 1; _i <= max_attempts; _i++ )); do
      sleep "$interval"
      elapsed=$((_i * interval))
      status=$(_swift_get_volume_status "$volume_id")
      cb_step_poll_progress_maybe_emit "$((max_sec - elapsed))" "${status:-}" "$elapsed"

      if [[ "$status" == "available" ]]; then
        _cb_step_emit_poll_target_reached "available" "$elapsed"
        cb_step_pass_here
        return 0
      fi
      if [[ "$status" == "error" || "$status" == "error_deleting" ]]; then
        cb_step_fail_validate_here "복원된 볼륨 오류 상태: $status"
        return 1
      fi
    done

    cb_step_fail_validate_here "available 상태 대기 실패 (마지막 상태: ${status:-?}, ${max_sec}초 타임아웃)"
    return 1
  }

  # 01. INT-CON-043 — Swift 백업용 인스턴스 생성
  create_swift_instance() {
    local resp rc msg
    cb_step_safe_curl_into resp "Swift 백업용 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$SWIFT_INSTANCE_NAME"'",
        "description": "Swift 볼륨 백업 스케줄링 테스트용 인스턴스",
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

    SWIFT_INSTANCE_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    if [[ -n "$SWIFT_INSTANCE_ID" && "$SWIFT_INSTANCE_ID" != "null" ]]; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Name" "$SWIFT_INSTANCE_NAME" "ID" "$SWIFT_INSTANCE_ID"
      _cb_swift_append_ids_exports SWIFT_INSTANCE_ID SWIFT_INSTANCE_NAME
      return 0
    fi
    cb_step_fail_validate_here "Swift 백업용 인스턴스 ID 없음 또는 null" \
      "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "Name: ${SWIFT_INSTANCE_NAME:-}"
    return 1
  }

  # 02. INT-CON-043 — Swift 백업용 인스턴스 ACTIVE 확인
  wait_swift_instance_active() {
    _swift_confirm_instance_active "$SWIFT_INSTANCE_ID" "$SWIFT_INSTANCE_NAME" "SWIFT_INSTANCE_ID" \
      "Swift 백업용 인스턴스 ACTIVE 상태 확인"
  }

  # 03. INT-CON-044 — 볼륨 증분백업 스케줄링 생성
  create_volume_backup_schedule() {
    if [[ -z "$SWIFT_VOLUME_ID" || "$SWIFT_VOLUME_ID" == "null" ]]; then
      cb_step_fail_validate_here "SWIFT_VOLUME_ID 없음 — 볼륨 ID resolve를 확인하세요."
      return 1
    fi

    local current_hour current_minute backup_minute backup_hour
    current_hour=$(date +%-H)
    current_minute=$(date +%-M)
    backup_minute=$((current_minute + 2))
    backup_hour=$current_hour

    if [[ $backup_minute -ge 60 ]]; then
      backup_minute=$((backup_minute - 60))
      backup_hour=$((backup_hour + 1))
    fi
    if [[ $backup_hour -ge 24 ]]; then
      backup_hour=$((backup_hour - 24))
    fi

    SWIFT_BACKUP_SCHEDULE_NAME="auto-backup-$SWIFT_VOLUME_ID"

    local resp rc msg
    cb_step_safe_curl_into resp "볼륨 백업 스케줄링 생성" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/block-storage/volumes/backups-schedule" -d '{
      "backup": {
        "name": "'"$SWIFT_BACKUP_SCHEDULE_NAME"'",
        "description": "Swift 볼륨 증분백업 스케줄링 (현재 시간 + 2분)",
        "volumeId": "'"$SWIFT_VOLUME_ID"'",
        "incremental": true,
        "backupCount": 5,
        "hour": '"$backup_hour"',
        "minute": '"$backup_minute"',
        "days": [
          "MON",
          "TUE",
          "WED",
          "THU",
          "FRI",
          "SAT",
          "SUN"
        ],
        "enabled": true,
        "projectId": "'"$PROJECT_ID"'",
        "providerId": "'"$PROVIDER_ID"'"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    SWIFT_BACKUP_SCHEDULE_ID=$(safe_jq '.data.backup.id // .backup.id // .data.id // .id' "$resp")
    if [[ -n "$SWIFT_BACKUP_SCHEDULE_ID" && "$SWIFT_BACKUP_SCHEDULE_ID" != "null" ]]; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Name" "$SWIFT_BACKUP_SCHEDULE_NAME" "ID" "$SWIFT_BACKUP_SCHEDULE_ID" \
        "Volume ID" "$SWIFT_VOLUME_ID" \
        "Schedule" "${backup_hour}시 ${backup_minute}분 (요청 시각 +2분)"
      _cb_swift_append_ids_exports SWIFT_BACKUP_SCHEDULE_ID SWIFT_BACKUP_SCHEDULE_NAME
      return 0
    fi
    cb_step_fail_validate_here "백업 스케줄링 ID 추출 실패" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}"
    return 1
  }

  # 05. INT-CON-044 — 볼륨 백업 생성
  create_volume_backup() {
    if [[ -z "$SWIFT_VOLUME_ID" || "$SWIFT_VOLUME_ID" == "null" ]]; then
      cb_step_fail_validate_here "SWIFT_VOLUME_ID 없음 — 볼륨 ID resolve를 확인하세요."
      return 1
    fi

    SWIFT_BACKUP_NAME="${prefix}manual-backup-$(date +%H%M%S)"

    local resp rc msg
    cb_step_safe_curl_into resp "볼륨 백업 생성" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/block-storage/volumes/backups" -d '{
      "backup": {
        "volumeId": "'"$SWIFT_VOLUME_ID"'",
        "name": "'"$SWIFT_BACKUP_NAME"'",
        "description": "Swift 볼륨 수동 백업"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    SWIFT_BACKUP_ID=$(safe_jq '.data.backup.id // .backup.id // .data.id // .id' "$resp")
    if [[ -n "$SWIFT_BACKUP_ID" && "$SWIFT_BACKUP_ID" != "null" ]]; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Name" "$SWIFT_BACKUP_NAME" "ID" "$SWIFT_BACKUP_ID" "Volume ID" "$SWIFT_VOLUME_ID"
      _cb_swift_append_ids_exports SWIFT_BACKUP_ID SWIFT_BACKUP_NAME
      return 0
    fi
    cb_step_fail_validate_here "백업 ID 추출 실패" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}"
    return 1
  }

  # 06. INT-CON-044 — 볼륨 백업 AVAILABLE 대기
  wait_backup_available() {
    if [[ -z "$SWIFT_BACKUP_ID" || "$SWIFT_BACKUP_ID" == "null" ]]; then
      cb_step_fail_validate_here "SWIFT_BACKUP_ID 없음"
      return 1
    fi
    _swift_poll_backup_until_available "$SWIFT_BACKUP_ID" "$SWIFT_BACKUP_NAME"
  }

  # 07. INT-CON-043 — 볼륨 백업 복원
  restore_volume_backup() {
    if [[ -z "$SWIFT_BACKUP_ID" || "$SWIFT_BACKUP_ID" == "null" ]]; then
      cb_step_fail_validate_here "SWIFT_BACKUP_ID 없음"
      return 1
    fi

    SWIFT_RESTORED_VOLUME_NAME="${prefix}restored-vol-$(date +%Y%m%d%H%M%S)"

    local resp rc msg
    cb_step_safe_curl_into resp "볼륨 백업 복원" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/block-storage/volumes/backups/restore" -d '{
      "restore": {
        "name": "'"$SWIFT_RESTORED_VOLUME_NAME"'",
        "volumeId": null
      },
      "backupId": "'"$SWIFT_BACKUP_ID"'"
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    SWIFT_RESTORED_VOLUME_ID=$(safe_jq '.data.restore.volumeId // .restore.volumeId // .data.volumeId // .volumeId' "$resp")
    if [[ -n "$SWIFT_RESTORED_VOLUME_ID" && "$SWIFT_RESTORED_VOLUME_ID" != "null" ]]; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Name" "$SWIFT_RESTORED_VOLUME_NAME" "ID" "$SWIFT_RESTORED_VOLUME_ID" \
        "Backup Name" "${SWIFT_BACKUP_NAME:-}"
      _cb_swift_append_ids_exports SWIFT_RESTORED_VOLUME_ID SWIFT_RESTORED_VOLUME_NAME
      return 0
    fi
    cb_step_fail_validate_here "복원된 볼륨 ID 추출 실패" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}"
    return 1
  }

  # 08. INT-CON-043 — 복원된 볼륨 AVAILABLE 대기
  wait_restored_volume_available() {
    if [[ -z "$SWIFT_RESTORED_VOLUME_ID" || "$SWIFT_RESTORED_VOLUME_ID" == "null" ]]; then
      cb_step_fail_validate_here "SWIFT_RESTORED_VOLUME_ID 없음"
      return 1
    fi
    _swift_poll_volume_until_available "$SWIFT_RESTORED_VOLUME_ID" "$SWIFT_RESTORED_VOLUME_NAME"
  }

  # 09. INT-CON-043 — 복원된 볼륨으로 인스턴스 생성
  create_instance_from_restored_volume() {
    if [[ -z "$SWIFT_RESTORED_VOLUME_ID" || "$SWIFT_RESTORED_VOLUME_ID" == "null" ]]; then
      cb_step_fail_validate_here "SWIFT_RESTORED_VOLUME_ID 없음"
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "복원된 볼륨으로 인스턴스 생성" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$SWIFT_RESTORED_INSTANCE_NAME"'",
        "description": "복원된 볼륨으로부터 생성된 인스턴스",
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
            "deleteOnTermination": false,
            "destinationType": "volume",
            "sourceType": "volume",
            "uuid": "'"$SWIFT_RESTORED_VOLUME_ID"'",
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

    SWIFT_RESTORED_INSTANCE_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    if [[ -n "$SWIFT_RESTORED_INSTANCE_ID" && "$SWIFT_RESTORED_INSTANCE_ID" != "null" ]]; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Name" "$SWIFT_RESTORED_INSTANCE_NAME" "ID" "$SWIFT_RESTORED_INSTANCE_ID" \
        "Restored Volume ID" "$SWIFT_RESTORED_VOLUME_ID"
      _cb_swift_append_ids_exports SWIFT_RESTORED_INSTANCE_ID SWIFT_RESTORED_INSTANCE_NAME
      return 0
    fi
    cb_step_fail_validate_here "복원된 인스턴스 ID 추출 실패" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}"
    return 1
  }

  # 09. INT-CON-043 — 복원된 인스턴스 ACTIVE 확인
  wait_restored_instance_active() {
    _swift_confirm_instance_active "$SWIFT_RESTORED_INSTANCE_ID" "$SWIFT_RESTORED_INSTANCE_NAME" \
      "SWIFT_RESTORED_INSTANCE_ID" "복원된 인스턴스 ACTIVE 상태 확인"
  }

  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Swift 리소스 생성 실행 중 — cb_create_swift.sh"
  ui_divider thick
  echo ""

  # INT-CON-043/044 — try_step 실행 (순서·의존성 고정)
  try_step "INT-CON-043" "Swift 백업용 인스턴스 생성" create_swift_instance
  try_step "INT-CON-043" "Swift 백업용 인스턴스 ACTIVE 확인" wait_swift_instance_active
  _swift_resolve_instance_volume_id || return 1
  try_step "INT-CON-044" "볼륨 증분백업 스케줄링 생성" create_volume_backup_schedule
  try_step "INT-CON-044" "볼륨 백업 생성" create_volume_backup
  try_step "INT-CON-044" "볼륨 백업 AVAILABLE 대기" wait_backup_available
  try_step "INT-CON-043" "볼륨 백업 복원" restore_volume_backup
  try_step "INT-CON-043" "복원된 볼륨 AVAILABLE 대기" wait_restored_volume_available
  try_step "INT-CON-043" "복원된 볼륨으로 인스턴스 생성" create_instance_from_restored_volume
  try_step "INT-CON-043" "복원된 인스턴스 ACTIVE 확인" wait_restored_instance_active

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_SWIFT" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
}
