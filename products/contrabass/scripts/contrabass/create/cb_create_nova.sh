#!/bin/bash
# Contrabass Nova 생성 자동화 — 인스턴스·resize·스냅샷·배치·제어 시나리오를 try_step으로 실행한다.
# 성공 시 ids.contrabass.env에 리소스 ID를 기록한다.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config/ids/ids.contrabass.env"

CB_CREATE_TITLE_NOVA="Nova 리소스 생성"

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

# 인스턴스 status 조회
_nova_get_instance_status() {
  _cb_step_fetch_server_status "$1"
}

# 서버 GET (quiet, 단계 FAIL 없음)
_nova_quiet_get_server() {
  local instance_id="$1"
  local -n _out_resp="$2"

  _out_resp=""
  [[ -z "$instance_id" || "$instance_id" == "null" ]] && return 1
  export CB_STEP_SERVER_POLL_QUIET=1
  cb_step_safe_curl_into _out_resp "" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$instance_id" || true
  unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
  [[ -n "$_out_resp" ]]
}

# 서버 GET — status·vmState 동시 반환
_nova_fetch_server_status_and_vm_state() {
  local instance_id="$1"
  local -n _out_st="$2"
  local -n _out_vm="$3"
  local resp=""

  _out_st=""
  _out_vm=""
  _nova_quiet_get_server "$instance_id" resp || return 1
  _out_st=$(_cb_step_parse_poll_server_status "$resp")
  _out_vm=$(safe_jq -r '.data.server.vmState // .data.server["OS-EXT-STS:vm_state"] // .data.vmState // empty' "$resp")
  [[ "$_out_vm" == "null" ]] && _out_vm=""
  return 0
}

# 볼륨 스냅샷 목록에서 최신 1건 선택
_cb_nova_pick_latest_volume_snapshot() {
  local resp="$1" volume_id="$2" name_prefix="${3:-}"

  echo "$resp" | $JQ_CMD -r --arg volume_id "$volume_id" --arg snap_pref "$name_prefix" '
    (.data // null | if . == null then [] elif type == "array" then . elif type == "object" then (.snapshots // []) else [] end)
    | map(select(.volumeId == $volume_id or ($snap_pref != "" and (.name | startswith($snap_pref)))))
    | sort_by(.createdAt // "" | if type == "string" and test("^[0-9]{4}-") then . elif type == "number" or test("^[0-9]+$") then tonumber else "" end)
    | reverse
    | .[0]
  ' 2>/dev/null
}

# RESIZE confirmResize 필요 여부
_nova_resize_needs_confirm() {
  local st="${1:-}" vmst="${2:-}"
  [[ "$st" == "VERIFY_RESIZE" ]] && return 0
  [[ "$vmst" == "resized" || "$vmst" == "verify_resize" ]] && return 0
  return 1
}

# RESIZE 확정 완료 여부
_nova_resize_confirm_done() {
  local st="${1:-}" vmst="${2:-}"
  [[ "$st" == "ACTIVE" || "$st" == "active" ]] || return 1
  [[ -z "$vmst" || "$vmst" == "active" ]] && return 0
  return 1
}

# 스냅샷 조회 결과 출력
_cb_nova_emit_snapshot_probe_block() {
  local _title="$1" _id="$2" _name="$3" _at="$4"
  echo "$_title"
  if [[ -n "$_id" && "$_id" != "null" ]]; then
    printf '   %-11s : %s\n' "ID" "$_id"
    printf '   %-11s : %s\n' "Name" "${_name:-?}"
    printf '   %-11s : %s\n' "Created At" "${_at:-?}"
  else
    printf '   %-11s : %s\n' "Result" "조건에 맞는 스냅샷이 조회되지 않음"
  fi
  echo ""
}

# Nova 생성 시나리오 메인
create_nova_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_nova_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  source "$CB_COMMON_DIR/cb_try_step.inc.sh"
  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin nova || return $?
  fi

  TS=$(date +%y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  INSTANCE_NAME1="${prefix}dhcp-$TS"
  INSTANCE_NAME2="${prefix}static-$TS"
  INSTANCE_NAME3="${prefix}nonstop-$TS"
  SNAPSHOT_IMAGE_NAME="snapshot-${prefix}dhcp-$TS"
  SNAP_INSTANCE_NAME="snap-${prefix}dhcp-$TS"
  BATCH_GROUP_NAME="${prefix}batch-group-$TS"
  BATCH_INSTANCE_NAME_PREFIX="${prefix}batch-$TS"
  unset NOVA1_INSTANCE2_BACKUP_SCHEDULE_READY 2>/dev/null || true
  NOVA_JQ_VOL_SNAP_FOR_INST1_PREFIX="snapshot for ${SNAPSHOT_IMAGE_NAME}"
  NOVA_JQ_STATIC_NAME_PREFIX="${prefix}static-"
  NOVA_JQ_VOL_SNAP_STATIC_PREFIX="snapshot for ${INSTANCE_NAME2}"

  INSTANCE_WAIT_TIMEOUT=300
  INSTANCE_WAIT_INTERVAL=5

  cb_reload_precondition_shared_ids
  cb_resolve_volume_type_from_precondition

  cb_step_require_env_vars "Nova 사전조건" \
    FLAVOR_ID DHCP_NETWORK_ID STATIC_NETWORK_ID SG_ID SG_NAME VOLUME_TYPE_ID \
    PORT_ID MIG_FLAVOR_ID ADDITIONAL_PORT_ID NONSTOP_FLAVOR_ID || {
    cb_step_log_restore_stdout
    return 1
  }

  local _cb_nova_ids_header_done=0
  # ids.env에 export 줄 append
  _cb_nova_append_ids_exports() {
    [[ -n "${IDS_FILE:-}" ]] || return 0
    local var _v
    mkdir -p "$(dirname "$IDS_FILE")"
    if [[ "${_cb_nova_ids_header_done:-0}" -eq 0 ]]; then
      echo "" >> "$IDS_FILE"
      echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
      echo "# Nova 리소스 (단계 성공 시 기록) $(date '+%Y-%m-%d %H:%M:%S')" >> "$IDS_FILE"
      _cb_nova_ids_header_done=1
    fi
    for var in "$@"; do
      _v="${!var-}"
      [[ -z "$_v" || "$_v" == "null" ]] && continue
      printf 'export %s=%q\n' "$var" "$_v" >> "$IDS_FILE"
    done
  }

  # 부팅 볼륨 ID 조회 (POST 본문 또는 GET)
  _cb_nova_resolve_boot_volume_id() {
    local instance_id="$1" create_resp="${2:-}"
    local vol_id="" detail_resp=""
    if [[ -n "$create_resp" ]]; then
      vol_id=$(echo "$create_resp" | $JQ_CMD -r '
        .data.server.osExtendedVolumesVolumesAttached[0].id //
        .data.osExtendedVolumesVolumesAttached[0].id //
        empty
      ' 2>/dev/null)
    fi
    if [[ ( -z "$vol_id" || "$vol_id" == "null" ) && -n "$instance_id" && "$instance_id" != "null" ]]; then
      _nova_quiet_get_server "$instance_id" detail_resp || true
      [[ -n "$detail_resp" ]] && vol_id=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id // empty' "$detail_resp")
    fi
    [[ "$vol_id" == "null" ]] && vol_id=""
    printf '%s' "$vol_id"
  }

  # 인스턴스 생성 직후 ids.env 기록
  _cb_nova_persist_instance_create_ids() {
    local _id_var="$1" _name_var="$2" _vol_var="${3:-}" _vol_name_var="${4:-}" _resp="$5"
    local _vol_id="" _vol_name=""
    local -a _export_vars=()
    _export_vars+=("$_id_var" "$_name_var")
    if [[ -n "$_vol_var" ]]; then
      _vol_id=$(_cb_nova_resolve_boot_volume_id "${!_id_var}" "$_resp")
      if [[ -n "$_vol_id" ]]; then
        printf -v "$_vol_var" '%s' "$_vol_id"
        _export_vars+=("$_vol_var")
        if [[ -n "$_vol_name_var" ]]; then
          _vol_name="${!_name_var}"
          printf -v "$_vol_name_var" '%s' "$_vol_name"
          _export_vars+=("$_vol_name_var")
        fi
      fi
    fi
    _cb_nova_append_ids_exports "${_export_vars[@]}"
  }

  # ids.env에서 지정 export 줄만 제거
  _cb_nova_ids_strip_exports_from_file() {
    local f="${1:-}" _line _v _skip
    shift
    [[ -n "$f" && -f "$f" && $# -gt 0 ]] || return 0
    local _tmp
    _tmp="$(mktemp "${f}.cb_ids_strip.XXXXXX" 2>/dev/null)" || _tmp="${f}.cb_ids_strip.$$"
    while IFS= read -r _line || [[ -n "$_line" ]]; do
      _skip=0
      for _v in "$@"; do
        if [[ "$_line" == "export ${_v}="* ]]; then
          _skip=1
          break
        fi
      done
      [[ "$_skip" -eq 1 ]] || printf '%s\n' "$_line" >> "$_tmp"
    done < "$f"
    mv -f "$_tmp" "$f"
  }

  # 01. INT-CON-014 — 인스턴스 생성 (DHCP)
  create_instance_dhcp() {
    local resp rc msg
    cb_step_safe_curl_into resp "Instance 생성 (DHCP)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$INSTANCE_NAME1"'",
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
            "volumeSize": 12,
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

    NOVA1_INSTANCE1_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp") || return 1
    if [[ -n "$NOVA1_INSTANCE1_ID" && "$NOVA1_INSTANCE1_ID" != "null" && "$NOVA1_INSTANCE1_ID" != "" ]]; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Name" "$INSTANCE_NAME1" "ID" "$NOVA1_INSTANCE1_ID"
      _cb_nova_persist_instance_create_ids NOVA1_INSTANCE1_ID INSTANCE_NAME1 INSTANCE1_VOLUME_ID "" "$resp"
      return 0
    fi
    cb_step_fail_validate_here "DHCP Instance ID 없음 또는 null" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "Name: ${INSTANCE_NAME1:-}"
    return 1
  }

  # ACTIVE 폴링 ($3=1이면 ERROR에서 종료)
  _wait_nova_instance_active_simple() {
    local break_on_error="${3:-0}"
    unset CB_STEP_SERVER_POLL_UI CB_STEP_SERVER_POLL_TITLE CB_STEP_SERVER_POLL_PASS_NOTE \
      CB_STEP_SERVER_POLL_FAIL_MSG 2>/dev/null || true
    export CB_STEP_POLL_OUTCOME=pass
    export CB_STEP_POLL_INDENT=0
    export CB_STEP_SERVER_POLL_FAIL_ON_ERROR=0
    export CB_STEP_SERVER_POLL_BREAK_ON_ERROR="$break_on_error"
    cb_step_poll_server_until_status "$1" ACTIVE "$2" "${INSTANCE_WAIT_TIMEOUT:-300}" \
      "${INSTANCE_WAIT_INTERVAL:-5}" \
      "인스턴스 ID가 없습니다. 앞 단계(생성) 성공 여부를 확인하세요. Name: ${2:-?}"
  }

  # 02. INT-CON-014 — 인스턴스 1 ACTIVE 상태 대기
  wait_instance1_active() {
    _wait_nova_instance_active_simple "$NOVA1_INSTANCE1_ID" "$INSTANCE_NAME1"
  }

  # 인스턴스 상세 GET ($3=inst1|inst2|inst3)
  _cb_nova_get_instance_details() {
    local curl_label="$1"
    local instance_id="$2"
    local extras="${3:-}"

    local resp rc msg
    cb_step_safe_curl_into resp "$curl_label" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$instance_id" || { cb_step_fail_after_safe_curl "$resp"; return 1; }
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

    local _d_name="$instance_name" _d_status="$status" _d_flavor="$flavor_id"
    local _d_host="-" _d_vol="-" _d_v2="-" _d_ca="-" _d_h3="-"
    [[ -z "$_d_name" || "$_d_name" == "null" ]] && _d_name="-"
    [[ -z "$_d_status" || "$_d_status" == "null" ]] && _d_status="-"
    [[ -z "$_d_flavor" || "$_d_flavor" == "null" ]] && _d_flavor="-"

    case "$extras" in
      inst1)
        INSTANCE1_HOST_NAME=$(safe_jq '.data.server.osExtSrvAttrHost' "$resp")
        INSTANCE1_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$resp")
        _d_host="$INSTANCE1_HOST_NAME" _d_vol="$INSTANCE1_VOLUME_ID"
        [[ -z "$_d_host" || "$_d_host" == "null" ]] && _d_host="-"
        [[ -z "$_d_vol" || "$_d_vol" == "null" ]] && _d_vol="-"
        ;;
      inst2)
        INSTANCE2_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$resp")
        INSTANCE2_CREATED_AT=$(safe_jq '.data.server.createdAt // .data.server.created // empty' "$resp")
        _d_v2="$INSTANCE2_VOLUME_ID" _d_ca="$INSTANCE2_CREATED_AT"
        [[ -z "$_d_v2" || "$_d_v2" == "null" ]] && _d_v2="-"
        [[ -z "$_d_ca" || "$_d_ca" == "null" ]] && _d_ca="-"
        ;;
      inst3)
        INSTANCE3_HOST_NAME=$(safe_jq '.data.server.osExtSrvAttrHost' "$resp")
        _d_h3="$INSTANCE3_HOST_NAME"
        [[ -z "$_d_h3" || "$_d_h3" == "null" ]] && _d_h3="-"
        ;;
    esac

    if [[ -n "$instance_name" && "$instance_name" != "null" ]]; then
      case "$extras" in
        inst1)
          _cb_nova_append_ids_exports INSTANCE1_VOLUME_ID
          cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
            "Name" "$_d_name" "ID" "$instance_id" "Status" "$_d_status" "Flavor ID" "$_d_flavor" \
            "Host Name" "$_d_host" "Volume ID" "$_d_vol"
          ;;
        inst2)
          if [[ -n "$INSTANCE2_VOLUME_ID" && "$INSTANCE2_VOLUME_ID" != "null" ]]; then
            _cb_nova_append_ids_exports INSTANCE2_VOLUME_ID
          fi
          cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
            "Name" "$_d_name" "ID" "$instance_id" "Status" "$_d_status" "Flavor ID" "$_d_flavor" \
            "Volume ID" "$_d_v2" "Created At" "$_d_ca"
          ;;
        inst3)
          cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
            "Name" "$_d_name" "ID" "$instance_id" "Status" "$_d_status" "Flavor ID" "$_d_flavor" \
            "Host Name" "$_d_h3"
          ;;
        *)
          cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
            "Name" "$_d_name" "ID" "$instance_id" "Status" "$_d_status" "Flavor ID" "$_d_flavor"
          ;;
      esac
      return 0
    fi
    cb_step_fail_validate_here "instance_name 누락 또는 null" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}"
    return 1
  }

  # 03. INT-CON-014 — 인스턴스 1 상세조회 확인
  get_instance1_details() {
    _cb_nova_get_instance_details "Instance 1 상세조회" "$NOVA1_INSTANCE1_ID" inst1
  }

  # 18. INT-CON-021 — 인스턴스 3 상세조회 확인
  get_instance3_details() {
    _cb_nova_get_instance_details "Instance 3 상세조회" "$NOVA1_INSTANCE3_ID" inst3
  }

  # 현재 시각 + N분 → hour·minute
  _cb_nova_compute_backup_time_plus_minutes() {
    local offset_min="${1:-4}"
    local -n _out_h="$2"
    local -n _out_m="$3"
    local current_hour current_minute
    current_hour=$(date +%-H)
    current_minute=$(date +%-M)
    _out_m=$((current_minute + offset_min))
    _out_h=$current_hour
    if ((_out_m >= 60)); then
      _out_m=$((_out_m - 60))
      _out_h=$((_out_h + 1))
    fi
    if ((_out_h >= 24)); then
      _out_h=$((_out_h - 24))
    fi
  }

  # 04. INT-CON-015 · INT-CON-018 — 인스턴스 생성 (STATIC) + 백업 스케줄 1차 설정
  create_instance_static() {
    local backup_hour backup_minute
    _cb_nova_compute_backup_time_plus_minutes 4 backup_hour backup_minute

    local resp
    cb_step_safe_curl_into resp "Instance 생성 (STATIC IP)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$INSTANCE_NAME2"'",
        "description": "자동화테스트",
        "imageRef": "",
        "flavorRef": "'"$FLAVOR_ID"'",
        "networks": [
          {
            "uuid": "'"$STATIC_NETWORK_ID"'",
            "port": "'"$PORT_ID"'"
          }
        ],
        "securityGroups": [
          {
            "name": "'"$SG_NAME"'"
          }
        ],
        "blockDeviceMappingV2": [
          {
            "volumeSize": 10,
            "volumeType": "'"$VOLUME_TYPE_ID"'",
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "image",
            "uuid": "'"$IMAGE_ID"'",
            "bootIndex": 0
          }
        ],
        "userData": "#!/bin/bash\necho \"root:cloud1234\" | chpasswd\n",
        "osDcfDiskConfig": "AUTO",
        "configDrive": true,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {},
      "backupSchedule": {
        "enabled": true,
        "checkAll": true,
        "days": ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"],
        "hour": '"$backup_hour"',
        "minute": '"$backup_minute"',
        "backupCount": 7,
        "providerId": "'"$PROVIDER_ID"'"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    local rc msg
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    NOVA1_INSTANCE2_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp") || return 1
    if [[ -n "$NOVA1_INSTANCE2_ID" && "$NOVA1_INSTANCE2_ID" != "null" ]]; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Name" "$INSTANCE_NAME2" "ID" "$NOVA1_INSTANCE2_ID" \
        "Backup schedule" "${backup_hour}시 ${backup_minute}분 (생성 시 +4분)"
      _cb_nova_persist_instance_create_ids NOVA1_INSTANCE2_ID INSTANCE_NAME2 INSTANCE2_VOLUME_ID "" "$resp"
      return 0
    fi
    cb_step_fail_validate_here "STATIC Instance ID 없음 또는 null" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "Name: ${INSTANCE_NAME2:-}"
    return 1
  }

  # 16. INT-CON-021 — 인스턴스 생성 (무중단 테스트용)
  create_instance_nonstop() {
    local resp rc msg
    cb_step_safe_curl_into resp "Instance 생성 (NONSTOP)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$INSTANCE_NAME3"'",
        "description": "무중단 테스트",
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

    NOVA1_INSTANCE3_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp") || return 1
    if [[ -n "$NOVA1_INSTANCE3_ID" && "$NOVA1_INSTANCE3_ID" != "null" ]]; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Name" "$INSTANCE_NAME3" "ID" "$NOVA1_INSTANCE3_ID"
      _cb_nova_append_ids_exports NOVA1_INSTANCE3_ID INSTANCE_NAME3
      return 0
    fi
    cb_step_fail_validate_here "Instance 3 ID 없음 또는 null" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "Name: ${INSTANCE_NAME3:-}"
    return 1
  }

  # 01b. INT-CON-014 · INT-CON-015·018 · INT-CON-021 — 일괄 생성 (POST만, TC별 try_step)
  create_all_instances() {
    try_step "INT-CON-014" "인스턴스 생성 (DHCP)" create_instance_dhcp || return 1
    try_step "INT-CON-015 · INT-CON-018" "인스턴스 생성 (STATIC·백업 스케줄)" create_instance_static || return 1
    try_step "INT-CON-021" "인스턴스 생성 (NONSTOP)" create_instance_nonstop || return 1
  }

  # CB_WAIT_FINAL_STATUSES(id:status;) 에서 인스턴스 status 추출
  _cb_nova_status_from_wait_final() {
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

  # 일괄 ACTIVE 대기 후 인스턴스별 ACTIVE 대기 TC 리포트 (NOVA-002/005/017)
  _cb_nova_report_batch_active_tc_hooks() {
    declare -F cb_try_step_tc_report_hook >/dev/null 2>&1 || return 0
    local -a _pairs=(
      "INT-CON-014|인스턴스 1 ACTIVE 대기|${NOVA1_INSTANCE1_ID:-}"
      "INT-CON-015|인스턴스 2 ACTIVE 대기|${NOVA1_INSTANCE2_ID:-}"
      "INT-CON-021|인스턴스 3 ACTIVE 대기|${NOVA1_INSTANCE3_ID:-}"
    )
    local pair tc st hook_st note
    for pair in "${_pairs[@]}"; do
      IFS='|' read -r tc _title _id <<< "$pair"
      st=$(_cb_nova_status_from_wait_final "$_id") || st=""
      if [[ "$st" == "ACTIVE" ]]; then
        hook_st=0
        note=""
      else
        hook_st=1
        note="status: ${st:-?}"
        [[ -n "${CB_WAIT_FINAL_STATUSES:-}" ]] && note="${note}; ${CB_WAIT_FINAL_STATUSES}"
      fi
      cb_try_step_tc_report_hook "$tc" "$_title" "$hook_st" "$note"
    done
  }

  # 02b. INT-CON-014/015/021 — 인스턴스 1·2·3 일괄 ACTIVE 대기 (cb_wait_resources_settled, TC hook: NOVA-002/005/017)
  wait_all_instances_active() {
    local _id batch_ids_csv batch_timeout interval
    local active_count error_count expected=3

    for _id in "$NOVA1_INSTANCE1_ID" "$NOVA1_INSTANCE2_ID" "$NOVA1_INSTANCE3_ID"; do
      if [[ -z "$_id" || "$_id" == "null" ]]; then
        cb_step_fail_validate_here "일괄 ACTIVE 대기: 인스턴스 ID 없음" \
          "앞 단계(일괄 생성) 성공 여부를 확인하세요"
        return 1
      fi
    done

    if ! declare -F cb_wait_resources_settled >/dev/null 2>&1; then
      cb_step_fail_validate_here "cb_wait_resources_settled 없음" \
        "cb_step_report.inc.sh 로드 및 cb_common 선행 확인"
      return 1
    fi

    batch_ids_csv="$NOVA1_INSTANCE1_ID,$NOVA1_INSTANCE2_ID,$NOVA1_INSTANCE3_ID"
    batch_timeout="${TIMEOUT_VM_ACTIVE:-600}"
    interval="${INSTANCE_WAIT_INTERVAL:-5}"

    cb_wait_resources_settled \
      "인스턴스 1·2·3" \
      "$batch_ids_csv" \
      "$DOMAIN/compute/servers/%s" \
      ".data.server.status" \
      "ACTIVE" \
      "ERROR" \
      "$batch_timeout" \
      "$interval"

    active_count="${CB_WAIT_SUCCESS_COUNT:-0}"
    error_count="${CB_WAIT_FAILURE_COUNT:-0}"

    _cb_nova_report_batch_active_tc_hooks

    if [[ "$active_count" -eq "$expected" ]]; then
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "-" "returnCode" "-" \
        "Instance 1" "${INSTANCE_NAME1:-?}" "Instance 2" "${INSTANCE_NAME2:-?}" \
        "Instance 3" "${INSTANCE_NAME3:-?}" \
        "ACTIVE" "${active_count}/${expected}" \
        "Result" "3/3 ACTIVE"
      return 0
    fi

    if (( error_count > 0 )); then
      cb_step_fail_validate_here "일괄 ACTIVE 대기 중 ERROR 상태 인스턴스 발생" \
        "ACTIVE" "${active_count}/${expected}" "ERROR" "${error_count}" \
        "Details" "${CB_WAIT_FINAL_STATUSES:-}"
      return 1
    fi

    cb_step_fail_validate_here "일괄 ACTIVE 대기 타임아웃" \
      "ACTIVE" "${active_count}/${expected}" "Timeout" "${batch_timeout}s" \
      "Details" "${CB_WAIT_FINAL_STATUSES:-}"
    return 1
  }

  # 17. INT-CON-021 — 인스턴스 3 ACTIVE 상태 대기 (ERROR 시 조기 종료 — 1·2와 출력 형식만 통일)
  wait_instance3_active() {
    _wait_nova_instance_active_simple "$NOVA1_INSTANCE3_ID" "$INSTANCE_NAME3" 1
  }

  # Instance 2 백업 스케줄 PUT (ACTIVE 전제)
  _cb_nova_enable_instance2_backup_schedule() {
    if [[ -z "${NOVA1_INSTANCE2_ID:-}" || "$NOVA1_INSTANCE2_ID" == "null" ]]; then
      cb_step_fail_validate_here "Instance 2 ID 없음" "백업 스케줄 API 호출 불가"
      return 1
    fi
    if [[ -z "${PROVIDER_ID:-}" || "$PROVIDER_ID" == "null" ]]; then
      cb_step_fail_validate_here "PROVIDER_ID 없음" "백업 스케줄 API에 providerId 쿼리 필요"
      return 1
    fi

    local backup_hour backup_minute resp url rc msg
    _cb_nova_compute_backup_time_plus_minutes 4 backup_hour backup_minute

    url="$DOMAIN/compute/servers/schedules/${NOVA1_INSTANCE2_ID}?providerId=${PROVIDER_ID}"
    cb_step_safe_curl_into resp "Instance 2 백업 스케줄 재설정" "${CURL_OPTS[@]}" -X PUT "$url" -d '{
      "enabled": true,
      "checkAll": true,
      "days": ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"],
      "hour": '"$backup_hour"',
      "minute": '"$backup_minute"',
      "backupCount": 7
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${INSTANCE_NAME2:-?}" "ID" "${NOVA1_INSTANCE2_ID:-?}" \
      "Status" "ACTIVE" \
      "Backup schedule" "${backup_hour}시 ${backup_minute}분 (ACTIVE 확인 후 +4분, 재설정)" \
      "providerId" "${PROVIDER_ID:-?}" \
      "Result" "Backup schedule re-applied via PUT"
    export NOVA1_INSTANCE2_BACKUP_SCHEDULE_READY=1
    return 0
  }

  # 05. INT-CON-015 · INT-CON-018 — ACTIVE 후 백업 스케줄 재설정 (PUT, 생성 시 1차 설정 보완)
  enable_instance2_backup_schedule() {
    _cb_nova_enable_instance2_backup_schedule
  }

  # 05b. (보조) 인스턴스 2 단독 ACTIVE 대기 후 백업 스케줄 재설정
  wait_instance2_active_and_enable_backup_schedule() {
    unset CB_STEP_SERVER_POLL_UI CB_STEP_SERVER_POLL_TITLE CB_STEP_SERVER_POLL_PASS_NOTE \
      CB_STEP_SERVER_POLL_FAIL_MSG 2>/dev/null || true
    export CB_STEP_POLL_OUTCOME=result_line
    export CB_STEP_POLL_INDENT=0
    export CB_STEP_SERVER_POLL_FAIL_ON_ERROR=1
    unset CB_STEP_SERVER_POLL_BREAK_ON_ERROR 2>/dev/null || true
    if ! cb_step_poll_server_until_status "$NOVA1_INSTANCE2_ID" ACTIVE "$INSTANCE_NAME2" \
        "${INSTANCE_WAIT_TIMEOUT:-300}" "${INSTANCE_WAIT_INTERVAL:-5}" \
        "인스턴스 ID가 없습니다. 앞 단계(생성) 성공 여부를 확인하세요. Name: ${INSTANCE_NAME2:-?}"; then
      return 1
    fi
    _cb_nova_enable_instance2_backup_schedule
  }

  # 06. INT-CON-015 — 인스턴스2 상세 조회
  get_instance2_details() {
    _cb_nova_get_instance_details "Instance 2 상세조회" "$NOVA1_INSTANCE2_ID" inst2
  }

  # 07. INT-CON-015 — 인스턴스 목록 조회 (최근 10개 추출)
  get_instance_list() {
    local resp
    local url="$DOMAIN/compute/servers"
    if [[ -n "$PROJECT_ID" ]]; then
      url="$DOMAIN/compute/servers?projectId=$PROJECT_ID"
    fi

    cb_step_safe_curl_into resp "Instance 목록 조회" "${CURL_OPTS[@]}" -X GET "$url" || { cb_step_fail_after_safe_curl "$resp"; return 1; }
    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if ! cb_step_rc_ok "$return_code"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
      return 1
    fi

    local total_count=$(safe_jq '.data | length' "$resp")
    if [[ "$total_count" == "null" || "$total_count" == "0" ]]; then
      cb_step_fail_validate_here "인스턴스 목록이 비어 있음 (total_count: $total_count)"
      return 1
    fi

    echo "📄 조회 결과"
    printf '   %-14s : %s\n' "returnCode" "$return_code"
    printf '   %-14s : %s\n' "총 인스턴스 수" "$total_count"
    echo ""
    echo "📄 최근 생성 인스턴스"
    local top10_instances=$(echo "$resp" | $JQ_CMD -r '
      .data
      | sort_by(.createdAt // 0)
      | reverse
      | .[0:10]
      | to_entries[]
      | "\(.key + 1)|\(.value.id)|\(.value.name // "(이름 없음)")|\(.value.status // "unknown")"
    ')

    local count=0
    local instance1_found=false
    local instance2_found=false
    local -i _nm_max=30

    while IFS='|' read -r index instance_id instance_name instance_status; do
      [[ -z "$index" ]] && continue
      ((count++))
      local _disp="$instance_name"
      if ((${#_disp} > _nm_max)); then
        _disp="${_disp:0:27}..."
      fi
      printf '   [%s] %-*s | %s\n' "$index" "$_nm_max" "$_disp" "$instance_status"

      if [[ "$instance_id" == "$NOVA1_INSTANCE1_ID" ]]; then
        instance1_found=true
      elif [[ "$instance_id" == "$NOVA1_INSTANCE2_ID" ]]; then
        instance2_found=true
      fi
    done <<< "$top10_instances"

    echo ""
    local dhcp_found_text="미확인"
    local static_found_text="미확인"
    [[ "$instance1_found" == "true" ]] && dhcp_found_text="확인됨"
    [[ "$instance2_found" == "true" ]] && static_found_text="확인됨"
    echo "📄 대상 인스턴스 확인 (ID 일치 여부)"
    printf '   %-8s : %s\n' "DHCP" "$dhcp_found_text"
    printf '   %-8s : %s\n' "STATIC" "$static_found_text"
    echo ""

    if [[ "$instance1_found" == "true" && "$instance2_found" == "true" ]]; then
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Total" "$total_count" "Result" "DHCP and STATIC instances found in latest 10"
      return 0
    fi
    cb_step_fail_validate_here \
      "최근 10개 목록에서 생성한 인스턴스 확인 실패" \
      "DHCP   : $dhcp_found_text" \
      "STATIC : $static_found_text" \
      "최근 생성 인스턴스 표시 수: $count"
    return 1
  }

  # 08. INT-CON-019 — 웹콘솔 접근 동작 확인
  create_remote_console() {
    local instance_status
    instance_status=$(_nova_get_instance_status "$NOVA1_INSTANCE1_ID")

    echo "⏳ 인스턴스 상태 확인"
    local _d_rc_n="${INSTANCE_NAME1:-?}" _d_rc_s="${instance_status:-}"
    [[ -z "$_d_rc_s" ]] && _d_rc_s="-"
    printf '   %-7s : %s\n' "Name" "$_d_rc_n"
    printf '   %-7s : %s\n' "Status" "$_d_rc_s"
    echo ""

    if [[ "$instance_status" != "ACTIVE" ]]; then
      cb_step_fail_reason_here "ACTIVE 상태가 아니므로 웹 콘솔 생성 불가 (현재: ${instance_status:-?})"
      return 1
    fi

    local resp
    local url="$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID/remote-consoles"
    cb_step_safe_curl_into resp "웹콘솔 접근 생성" "${CURL_OPTS[@]}" -X POST "$url" -d '{
      "remote_console": {
        "protocol": "vnc",
        "type": "novnc"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    local console_type console_protocol return_code msg
    console_type=$(safe_jq '.data.remoteConsole.type // .data.remote_console.type // .remote_console.type // .data.console.type // .data.type // empty' "$resp")
    console_protocol=$(safe_jq '.data.remoteConsole.protocol // .data.remote_console.protocol // .remote_console.protocol // .data.console.protocol // .data.protocol // empty' "$resp")
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // .returnMessage // empty' "$resp")

    if cb_step_rc_ok "$return_code"; then
      [[ -z "$console_protocol" || "$console_protocol" == "null" ]] && console_protocol="-"
      [[ -z "$console_type" || "$console_type" == "null" ]] && console_type="-"
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Protocol" "$console_protocol" "Type" "$console_type"
      return 0
    fi
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  }

  # 09. INT-CON-020 — 인스턴스 사양 변경 (Instance 1을 마이그레이션 플레이버로 변경)
  resize_instance1() {
    if [[ -z "$MIG_FLAVOR_ID" ]]; then
      cb_step_fail_validate_here "마이그레이션 플레이버 ID가 없습니다. 사전조건을 먼저 실행해주세요."
      return 1
    fi

    local resp
    cb_step_safe_curl_into resp "Instance 1 사양 변경" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID/action/resize" -d '{
      "resize": {
        "flavorRef": "'"$MIG_FLAVOR_ID"'",
        "nonStopResize": false,
        "providerId": "'"$PROVIDER_ID"'",
        "hostName": "'"$INSTANCE1_HOST_NAME"'"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      local _prev_flv _tgt_flv
      if [[ -n "${FLAVOR_NAME:-}" && "${FLAVOR_NAME}" != "null" ]]; then
        _prev_flv="${FLAVOR_NAME}"
      else
        _prev_flv="${FLAVOR_ID}"
      fi
      if [[ -n "${MIG_FLAVOR_NAME:-}" && "${MIG_FLAVOR_NAME}" != "null" ]]; then
        _tgt_flv="${MIG_FLAVOR_NAME}"
      else
        _tgt_flv="${MIG_FLAVOR_ID}"
      fi
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Name" "${INSTANCE_NAME1:-}" "ID" "${NOVA1_INSTANCE1_ID:-}" \
        "Previous flavor" "$_prev_flv" "Target flavor" "$_tgt_flv" \
        "Result" "요청 수락 (RESIZE 진행)"
      return 0
    fi
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  }

  # 10. INT-CON-020 — 사양 변경 후 상태 확인 (ACTIVE·VERIFY_RESIZE·ERROR)
  check_instance1_resize_status() {
    unset CB_STEP_SERVER_POLL_UI CB_STEP_SERVER_POLL_TITLE CB_STEP_SERVER_POLL_PASS_NOTE \
      CB_STEP_SERVER_POLL_FAIL_MSG 2>/dev/null || true
    export CB_STEP_POLL_OUTCOME=pass
    export CB_STEP_POLL_INDENT=0
    export CB_STEP_POLL_BREAK_STATUSES="ACTIVE VERIFY_RESIZE ERROR"
    export CB_STEP_POLL_PASS_STATUSES="ACTIVE VERIFY_RESIZE"
    export CB_STEP_SERVER_POLL_FAIL_ON_ERROR=0
    unset CB_STEP_SERVER_POLL_BREAK_ON_ERROR 2>/dev/null || true
    cb_step_poll_server_until_status "$NOVA1_INSTANCE1_ID" ACTIVE "${INSTANCE_NAME1:-}" 60 5 \
      "인스턴스 ID 없음"
  }

  # 10b. INT-CON-020 — VERIFY_RESIZE·vm_state resized 시 confirmResize (attach 전 필수)
  confirm_instance1_resize() {
    local st vmst resp return_code msg
    _nova_fetch_server_status_and_vm_state "$NOVA1_INSTANCE1_ID" st vmst || {
      cb_step_fail_validate_here "인스턴스 상태 조회 실패" "ID" "${NOVA1_INSTANCE1_ID:-?}"
      return 1
    }

    if _nova_resize_confirm_done "$st" "$vmst"; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "-" "returnCode" "-" \
        "Name" "${INSTANCE_NAME1:-}" "ID" "${NOVA1_INSTANCE1_ID:-}" \
        "Status" "${st:-}" "vmState" "${vmst:-—}" "Result" "RESIZE 확정 불필요"
      return 0
    fi

    if ! _nova_resize_needs_confirm "$st" "$vmst"; then
      cb_step_fail_validate_here "RESIZE 확정 불가 상태" "Status" "${st:-?(조회 실패)}" "vmState" "${vmst:-—}"
      return 1
    fi

    cb_step_safe_curl_into resp "Instance 1 RESIZE 확정" "${CURL_OPTS[@]}" -X POST \
      "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID/action/confirmResize" \
      -d '{"confirmResize": null}' \
      || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // .data.message // empty' "$resp")

    if cb_step_rc_ok "$return_code"; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Name" "${INSTANCE_NAME1:-}" "ID" "${NOVA1_INSTANCE1_ID:-}" \
        "Status" "${st:-}" "vmState" "${vmst:-—}" "Result" "RESIZE 확정 요청 수락"
      return 0
    fi
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  }

  # 11. INT-CON-020 — RESIZE 후 ACTIVE 대기 (표준 ACTIVE 폴링과 동일 출력)
  wait_instance1_resize_to_active() {
    unset CB_STEP_SERVER_POLL_UI CB_STEP_SERVER_POLL_TITLE CB_STEP_SERVER_POLL_PASS_NOTE \
      CB_STEP_SERVER_POLL_FAIL_MSG CB_STEP_POLL_BREAK_STATUSES CB_STEP_POLL_PASS_STATUSES 2>/dev/null || true
    export CB_STEP_POLL_OUTCOME=pass
    export CB_STEP_POLL_INDENT=0
    export CB_STEP_SERVER_POLL_FAIL_ON_ERROR=1
    unset CB_STEP_SERVER_POLL_BREAK_ON_ERROR 2>/dev/null || true
    cb_step_poll_server_until_status "$NOVA1_INSTANCE1_ID" ACTIVE "${INSTANCE_NAME1:-}" 600 5 \
      "인스턴스 ID 없음"
  }

  # 12. INT-CON-022 — 인스턴스 1에 네트워크 추가 (추가 STATIC 포트 연결)
  attach_network_to_instance1() {
    if [[ -z "$ADDITIONAL_PORT_ID" ]]; then
      cb_step_fail_validate_here "추가 STATIC 포트 ID가 없습니다. 사전조건을 먼저 실행해주세요."
      return 1
    fi

    local resp
    cb_step_safe_curl_into resp "인스턴스 1에 네트워크 추가" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID/os-interface" -d '{
      "interfaceAttachment": {
        "portId": "'"$ADDITIONAL_PORT_ID"'"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    local interface_id=$(safe_jq '.data.interfaceAttachment.id' "$resp")
    local port_id=$(safe_jq '.data.interfaceAttachment.portId' "$resp")
    local mac_address=$(safe_jq '.data.interfaceAttachment.macAddr' "$resp")
    local ip_address=$(safe_jq '.data.interfaceAttachment.fixedIps[0].ipAddress' "$resp")

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Name" "${INSTANCE_NAME1:-}" "ID" "${NOVA1_INSTANCE1_ID:-}" \
        "Port ID" "${ADDITIONAL_PORT_ID:-}" "Interface ID" "${interface_id:-?}" \
        "Attached port ID" "${port_id:-?}" "MAC" "${mac_address:-?}" "IP" "${ip_address:-?}" \
        "Result" "Additional port attached"
      return 0
    fi
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  }

  # 13. INT-CON-023 — 인스턴스 1 스냅샷 생성
  create_instance1_snapshot() {
    local resp
    cb_step_safe_curl_into resp "인스턴스 1 스냅샷 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/snapshots" -d '{
      "snapshot": {
        "name": "'"$SNAPSHOT_IMAGE_NAME"'"
      },
      "serverId": "'"$NOVA1_INSTANCE1_ID"'",
      "projectId": "'"$PROJECT_ID"'"
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    local return_code msg snapshot_id
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    snapshot_id=$(safe_jq '.data.imageId' "$resp")

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      SNAPSHOT_ID="$snapshot_id"
      _cb_nova_append_ids_exports SNAPSHOT_ID SNAPSHOT_IMAGE_NAME
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Name" "$SNAPSHOT_IMAGE_NAME" "Image ID" "${snapshot_id:-?}" "Server ID" "${NOVA1_INSTANCE1_ID:-?}" \
        "Result" "Snapshot create accepted"
      return 0
    fi
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  }

  # 14. INT-CON-023 — 인스턴스 스냅샷(이미지) 상태 확인 및 AVAILABLE 대기
  wait_snapshot_available() {
    if [[ -z "$SNAPSHOT_ID" ]]; then
      cb_step_fail_validate_here "스냅샷 ID가 없습니다. 스냅샷 생성을 먼저 실행해주세요."
      return 1
    fi

    local max_attempts=120
    echo "⏳ 인스턴스 스냅샷 AVAILABLE 상태 대기 (최대 600초)"

    cb_step_poll_progress_init
    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/images/$SNAPSHOT_ID" 2>/dev/null)
      status=$(echo "$resp" | $JQ_CMD -r '.data.image.status // .data.status // empty' 2>/dev/null || echo "")

      cb_step_poll_progress_maybe_emit "$((600 - i * 5))" "${status:-}" "$((i * 5))"

      if [[ "$status" == "active" || "$status" == "ACTIVE" ]]; then
        cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "-" "returnCode" "-" \
          "Image ID" "${SNAPSHOT_ID:-}" "Result" "Snapshot image ACTIVE"
        return 0
      fi

      if [[ "$status" == "error" || "$status" == "ERROR" || "$status" == "killed" || "$status" == "KILLED" ]]; then
        echo " [$status]"
        cb_step_fail_validate_here "인스턴스 스냅샷이 에러 상태입니다: $status"
        return 1
      fi
    done

    echo "   [TIMEOUT] 최종 상태: ${status:-?}"
    cb_step_fail_validate_here "인스턴스 스냅샷 AVAILABLE 상태 대기 실패 (상태: $status, 600초 타임아웃)"
    return 1
  }

  # 15. INT-CON-023 — 스냅샷으로부터 인스턴스 생성
  create_instance_from_snapshot() {
    if [[ -z "$SNAPSHOT_ID" ]]; then
      cb_step_fail_validate_here "스냅샷 ID가 없습니다. 스냅샷 생성을 먼저 실행해주세요."
      return 1
    fi

    local resp
    cb_step_safe_curl_into resp "스냅샷으로부터 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$SNAP_INSTANCE_NAME"'",
        "description": "",
        "imageRef": "",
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
            "volumeSize": 10,
            "volumeType": "'"$VOLUME_TYPE_ID"'",
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "image",
            "uuid": "'"$SNAPSHOT_ID"'",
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

    local return_code msg server_id server_name server_status
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    server_id=$(safe_jq '.data.server.id' "$resp")
    server_name=$(safe_jq '.data.server.name' "$resp")
    server_status=$(safe_jq '.data.server.status' "$resp")

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      NOVA1_SNAP_INSTANCE_ID="$server_id"
      SNAP_INSTANCE_NAME="$server_name"
      _cb_nova_append_ids_exports NOVA1_SNAP_INSTANCE_ID SNAP_INSTANCE_NAME
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Name" "${server_name:-$SNAP_INSTANCE_NAME}" "ID" "${server_id:-?}" "Snapshot ID" "$SNAPSHOT_ID" \
        "Flavor ID" "$FLAVOR_ID" "Network ID" "$DHCP_NETWORK_ID" "Status" "${server_status:-?}" \
        "Result" "Boot-from-snapshot instance create accepted"
      return 0
    fi
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  }

  # 고정 초 대기
  _cb_create_sleep_progress() {
    local sec="$1"
    local msg_start="$2"
    local msg_done="${3:-대기 완료 (${sec}초)}"
    echo "⏳ $msg_start"
    sleep "$sec"
    echo "   $msg_done"
    return 0
  }

  # 20. INT-CON-021 — 무중단 인스턴스 설정 후 안정화 대기
  wait_nonstop_instance_stabilization() {
    _cb_create_sleep_progress 60 "무중단 설정 반영 대기 (60초)"
  }

  # 19. INT-CON-021 — 무중단 인스턴스 설정 (ON)
  enable_nonstop_instance() {
    if [[ -z "$INSTANCE3_HOST_NAME" || "$INSTANCE3_HOST_NAME" == "null" ]]; then
      echo "⚠️ hostName 값을 확인할 수 없어 기본값 'allinone01'을 사용합니다"
      INSTANCE3_HOST_NAME="allinone01"
    fi

    local resp
    cb_step_safe_curl_into resp "무중단 인스턴스 설정 (ON)" "${CURL_OPTS[@]}" -X PUT "$DOMAIN/compute/servers/$NOVA1_INSTANCE3_ID" -d '{
      "server": {
        "id": "'"$NOVA1_INSTANCE3_ID"'",
        "name": "'"$INSTANCE_NAME3"'",
        "description": ""
      },
      "projectId": "'"$PROJECT_ID"'",
      "changeMaxResources": true,
      "maxResources": {
        "maxCpu": "12",
        "maxMemory": "16384",
        "hostName": "'"$INSTANCE3_HOST_NAME"'",
        "providerId": "'"$PROVIDER_ID"'"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Name" "${INSTANCE_NAME3:-}" "ID" "${NOVA1_INSTANCE3_ID:-}" \
        "maxCpu" "12" "maxMemory" "16384 MB" "hostName" "$INSTANCE3_HOST_NAME" "providerId" "${PROVIDER_ID:-?}" \
        "Result" "Non-stop instance settings accepted"
      return 0
    fi
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  }

  # 무중단 resize POST 공통
  _nonstop_resize_instance3() {
    local curl_label="$1"
    local flavor_ref="$2"
    local cpu_json="$3"
    local mem_json="$4"
    local result_title="$5"
    local pass_msg="$6"
    local cpu_disp="$7"
    local mem_disp="$8"

    local resp
    cb_step_safe_curl_into resp "$curl_label" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$NOVA1_INSTANCE3_ID/action/resize" -d '{
      "resize": {
        "flavorRef": "'"$flavor_ref"'",
        "nonStopResize": true,
        "flavorCpu": "'"$cpu_json"'",
        "flavorMemory": "'"$mem_json"'",
        "providerId": "'"$PROVIDER_ID"'",
        "hostName": "'"$INSTANCE3_HOST_NAME"'"
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Title" "$result_title" \
        "Name" "${INSTANCE_NAME3:-}" "ID" "${NOVA1_INSTANCE3_ID:-}" \
        "Flavor" "$flavor_ref" "nonStopResize" "true" "flavorCpu" "$cpu_disp" "flavorMemory" "$mem_disp" \
        "hostName" "${INSTANCE3_HOST_NAME:-?}" "providerId" "${PROVIDER_ID:-?}" \
        "Result" "$pass_msg"
      return 0
    fi
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  }

  # 21. INT-CON-021 — 무중단 인스턴스 변경 1차 (마이그레이션 플레이버로 증가)
  nonstop_resize_instance3_to_migration() {
    if [[ -z "$MIG_FLAVOR_ID" ]]; then
      cb_step_fail_validate_here "마이그레이션 플레이버 ID가 없습니다. 사전조건을 먼저 실행해주세요."
      return 1
    fi
    _nonstop_resize_instance3 "무중단 인스턴스 변경 1차 (마이그레이션 플레이버)" "$MIG_FLAVOR_ID" "12" "12288" \
      "무중단 인스턴스 변경 1차 결과 (마이그레이션 플레이버)" \
      "무중단 인스턴스 변경 1차 요청 성공 (vCPU/메모리 증가)" \
      "12 (증가)" "12288 MB (증가)"
  }

  # 22. INT-CON-021 — 무중단 인스턴스 변경 1차 후 대기 (60초)
  wait_nonstop_resize1_stabilization() {
    _cb_create_sleep_progress 60 "무중단 변경 1차 반영 대기 (60초)"
  }

  # 23. INT-CON-021 — 무중단 인스턴스 변경 2차 (무중단 플레이버로 감소)
  nonstop_resize_instance3_to_nonstop() {
    if [[ -z "$NONSTOP_FLAVOR_ID" ]]; then
      cb_step_fail_validate_here "무중단 인스턴스용 플레이버 ID가 없습니다. 사전조건을 먼저 실행해주세요."
      return 1
    fi
    _nonstop_resize_instance3 "무중단 인스턴스 변경 2차 (무중단 플레이버)" "$NONSTOP_FLAVOR_ID" "8" "8192" \
      "무중단 인스턴스 변경 2차 결과 (무중단 플레이버)" \
      "무중단 인스턴스 변경 2차 요청 성공 (vCPU/메모리 감소)" \
      "8 (감소)" "8192 MB (감소)"
  }

  # 24. INT-CON-023 — 인스턴스 스냅샷 생성 후 자동 생성된 볼륨 스냅샷 조회
  find_latest_volume_snapshot() {
    local resp
    cb_step_safe_curl_into resp "가장 최근 볼륨 스냅샷 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots" || { cb_step_fail_after_safe_curl "$resp"; return 1; }
    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    if [[ "$return_code" != "200" ]]; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
      return 1
    fi

    if [[ -z "$INSTANCE1_VOLUME_ID" || "$INSTANCE1_VOLUME_ID" == "null" ]]; then
      cb_step_fail_validate_here "Instance 1의 볼륨 ID가 없습니다. Instance 1 상세조회를 먼저 실행해주세요."
      return 1
    fi

    local latest_snapshot
    local _l1="Name" _l2="volumeId" _rkw=${#_l1}
    [[ ${#_l2} -gt $_rkw ]] && _rkw=${#_l2}
    echo "🔍 조회 조건"
    printf '   %-*s : %s\n' "$_rkw" "$_l1" "${INSTANCE_NAME1:-?}"
    printf '   %-*s : %s\n' "$_rkw" "$_l2" "$INSTANCE1_VOLUME_ID"
    echo ""

    latest_snapshot=$(_cb_nova_pick_latest_volume_snapshot "$resp" "$INSTANCE1_VOLUME_ID" "$NOVA_JQ_VOL_SNAP_FOR_INST1_PREFIX")

    if [[ -n "$latest_snapshot" && "$latest_snapshot" != "null" ]]; then
      SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID=$(safe_jq '.id' "$latest_snapshot")
      local snapshot_name=$(safe_jq '.name' "$latest_snapshot")
      local snapshot_status=$(safe_jq '.status' "$latest_snapshot")
      SNAPSHOT_SOURCE_VOLUME_ID=$(safe_jq '.volumeId' "$latest_snapshot")
      SNAPSHOT_FOR_SNAPSHOT_VOLUME_NAME="$snapshot_name"
      SNAPSHOT_SOURCE_VOLUME_NAME="${INSTANCE_NAME1:-}"
      local snapshot_size=$(safe_jq '.size' "$latest_snapshot")
      local created_at=$(safe_jq '.createdAt' "$latest_snapshot")

      _cb_nova_emit_snapshot_probe_block "🔍 Volume Snapshot" \
        "$SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID" "$snapshot_name" "$created_at"

      _cb_nova_append_ids_exports SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID SNAPSHOT_SOURCE_VOLUME_ID \
        SNAPSHOT_FOR_SNAPSHOT_VOLUME_NAME SNAPSHOT_SOURCE_VOLUME_NAME
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Status" "${snapshot_status:-?}" "Source volumeId" "${SNAPSHOT_SOURCE_VOLUME_ID:-?}" \
        "Size (GB)" "${snapshot_size:-?}" \
        "Result" "Instance 1 볼륨 스냅샷 확인"
      return 0
    fi

    SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID=""
    SNAPSHOT_SOURCE_VOLUME_ID=""
    _cb_nova_emit_snapshot_probe_block "🔍 Volume Snapshot" "" "" ""
    cb_step_fail_reason_here "Volume snapshot verification failed" \
      "Volume Snapshot: not found" \
      "Note: 인스턴스 스냅샷 생성 여부 및 볼륨 스냅샷 동기화 상태를 확인하세요."
    return 1
  }

  # 25. INT-CON-027 — 호스트 개수 조회
  get_compute_hosts_count() {
    local resp
    cb_step_safe_curl_into resp "호스트 개수 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/hypervisors/compute-hosts" || { cb_step_fail_after_safe_curl "$resp"; return 1; }
    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    if [[ "$return_code" != "200" ]]; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
      return 1
    fi

    local hosts_count
    hosts_count=$($JQ_CMD -r '.data | length' <<<"$resp" 2>/dev/null || echo "0")
    [[ "$hosts_count" =~ ^[0-9]+$ ]] || hosts_count=0

    echo "📄 Compute hosts"
    local _l1="Count" _rkw=${#_l1}
    printf '   %-*s : %s\n' "$_rkw" "$_l1" "$hosts_count"
    if (( hosts_count > 0 )); then
      if ! $JQ_CMD -r '.data[]? | "   - " + (.id // .hostname // "?")' <<<"$resp" 2>/dev/null; then
        echo "   (list parse failed)"
      fi
    fi
    echo ""

    HOSTS_COUNT="$hosts_count"
    cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
      "Result" "Compute host count 확인"
    return 0
  }

  # 26. INT-CON-027 — 서버 그룹 생성
  create_server_group() {
    local resp
    cb_step_safe_curl_into resp "배치 그룹 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/server-groups" -d '{
      "server_group": {
        "name": "'"$BATCH_GROUP_NAME"'",
        "policy": "anti-affinity",
        "projectId": "'"$PROJECT_ID"'",
        "rules": {}
      }
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    local server_group_id=$(safe_jq '.data.id' "$resp")
    local server_group_name=$(safe_jq '.data.name' "$resp")
    local server_group_policy=$(safe_jq '.data.policy' "$resp")

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      BATCH_GROUP_ID="$server_group_id"
      BATCH_GROUP_NAME="$server_group_name"
      export BATCH_GROUP_ID BATCH_GROUP_NAME
      _cb_nova_append_ids_exports BATCH_GROUP_ID BATCH_GROUP_NAME
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Name" "${server_group_name:-?}" "ID" "${server_group_id:-?}" "Policy" "${server_group_policy:-?}" \
        "Result" "Server group created"
      return 0
    fi

    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  }

  # 27. INT-CON-027 — 배치 그룹에 인스턴스 생성 및 Anti-affinity 정책 검증
  create_instance_in_batch_group() {
    if [[ -z "$BATCH_GROUP_ID" ]]; then
      cb_step_fail_validate_here "배치 그룹 ID가 없습니다. 배치 그룹을 먼저 생성해주세요."
      return 1
    fi

    if [[ -z "$HOSTS_COUNT" || "$HOSTS_COUNT" -eq 0 ]]; then
      cb_step_fail_validate_here "호스트 개수가 0입니다. 호스트를 확인해주세요."
      return 1
    fi

    local instances_to_create=$((HOSTS_COUNT + 1))
    local -a BATCH_INSTANCE_IDS=()
    local -a BATCH_INSTANCE_NAMES=()

    # 배치 VM ID를 ids.env에 즉시 반영
    _cb_nova_persist_batch_instances_partial() {
      [[ ${#BATCH_INSTANCE_IDS[@]} -eq 0 ]] && return 0
      local _all_ids
      _all_ids=$(IFS=','; echo "${BATCH_INSTANCE_IDS[*]}")
      [[ -z "$_all_ids" || "$_all_ids" == "null" ]] && return 0
      export BATCH_ALL_INSTANCE_IDS="$_all_ids"
      if [[ -n "${IDS_FILE:-}" && -f "$IDS_FILE" ]]; then
        _cb_nova_ids_strip_exports_from_file "$IDS_FILE" \
          BATCH_ALL_INSTANCE_IDS BATCH_INSTANCE_ID BATCH_INSTANCE_NAME
        printf 'export BATCH_ALL_INSTANCE_IDS=%q\n' "$_all_ids" >> "$IDS_FILE"
      fi
    }

    local _bg1="Host Count" _bg2="Instance Count" _bg3="BATCH_GROUP_ID"
    local _bgw=${#_bg1}
    [[ ${#_bg2} -gt $_bgw ]] && _bgw=${#_bg2}
    [[ ${#_bg3} -gt $_bgw ]] && _bgw=${#_bg3}
    echo "📄 배치 그룹 인스턴스 생성 (anti-affinity)"
    printf '   %-*s : %s\n' "$_bgw" "$_bg1" "$HOSTS_COUNT"
    printf '   %-*s : %s\n' "$_bgw" "$_bg2" "$instances_to_create (Host Count + 1)"
    printf '   %-*s : %s\n' "$_bgw" "$_bg3" "$BATCH_GROUP_ID"
    echo ""

    local _sk1="Name" _sk2="ID" _sk3="returnCode" _sk4="Progress"
    local _skw=${#_sk1}
    [[ ${#_sk2} -gt $_skw ]] && _skw=${#_sk2}
    [[ ${#_sk3} -gt $_skw ]] && _skw=${#_sk3}
    [[ ${#_sk4} -gt $_skw ]] && _skw=${#_sk4}
    local _fk1="결과" _fk2="returnCode" _fk3="message"
    local _fkw=${#_fk1}
    [[ ${#_fk2} -gt $_fkw ]] && _fkw=${#_fk2}
    [[ ${#_fk3} -gt $_fkw ]] && _fkw=${#_fk3}

    local i
    for i in $(seq 1 "$instances_to_create"); do
      BATCH_INSTANCE_NAME="${BATCH_INSTANCE_NAME_PREFIX}-$i"
      local inst_label="$BATCH_INSTANCE_NAME"

      echo "➤ [$i/$instances_to_create] 생성 요청"

      if ! TOKEN_QUIET=1 CB_COMMON_QUIET=1 cb_ensure_token_and_curl_opts ensure_valid_token; then
        _cb_nova_persist_batch_instances_partial
        cb_step_fail_reason_here "토큰 확인 실패" \
          "[$i/$instances_to_create] $inst_label" \
          "→ cb_token_refresh.sh ensure_valid_token 실패 (로그 참조)"
        return 1
      fi

      local resp
      cb_step_safe_curl_into resp "[$i/$instances_to_create] 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
        "server": {
          "name": "'"$BATCH_INSTANCE_NAME"'",
          "description": "",
          "imageRef": "",
          "flavorRef": "'"$FLAVOR_ID"'",
          "networks": [ { "uuid": "'"$DHCP_NETWORK_ID"'" } ],
          "securityGroups": [ { "name": "'"$SG_NAME"'" } ],
        "blockDeviceMappingV2": [
          {
            "volumeSize": 10,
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
          "configDrive": false,
          "tags": []
        },
        "projectId": "'"$PROJECT_ID"'",
        "osSchedulerHints": {
          "group": "'"$BATCH_GROUP_ID"'"
        }
      }' || {
        _cb_nova_persist_batch_instances_partial
        cb_step_fail_reason_here "API 호출 실패" \
          "[$i/$instances_to_create] $inst_label" \
          "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" \
          "curl 상세는 바로 위 stderr 참조"
        return 1
      }

      local return_code msg
      return_code=$(safe_jq '.returnCode // empty' "$resp")
      msg=$(safe_jq '.message // .data.message // empty' "$resp")
      local server_id server_name
      server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
      server_name=$(safe_jq '.data.server.name' "$resp")
      [[ -z "$server_id" || "$server_id" == "null" ]] && {
        cb_step_fail_validate_here "인스턴스 ID 없음" "returnCode" "${return_code:-?}" "Name" "${inst_label}"
        _cb_nova_persist_batch_instances_partial
        return 1
      }
      [[ -z "$server_name" || "$server_name" == "null" ]] && server_name=""
      [[ -z "$server_name" ]] && server_name="$inst_label"
      local wait_name="$server_name"

      if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
        BATCH_INSTANCE_IDS+=("$server_id")
        BATCH_INSTANCE_NAMES+=("$server_name")
        BATCH_ALL_INSTANCE_IDS=$(IFS=','; echo "${BATCH_INSTANCE_IDS[*]}")

        printf '   %-*s : %s\n' "$_skw" "$_sk1" "$wait_name"
        printf '   %-*s : %s\n' "$_skw" "$_sk2" "${server_id:-?}"
        printf '   %-*s : %s\n' "$_skw" "$_sk3" "$return_code"
        printf '   %-*s : %s/%s\n' "$_skw" "$_sk4" "${#BATCH_INSTANCE_IDS[@]}" "$instances_to_create"
        echo ""

        # ACTIVE 대기 전 ids 반영
        _cb_nova_persist_batch_instances_partial

        if [[ $i -eq $instances_to_create ]]; then
          if check_instance_error_state "$server_id" "$wait_name" "$_skw"; then
            printf '   ℹ Host Count 초과 인스턴스 ERROR 상태 확인 (anti-affinity)\n'
            echo ""
            break
          fi
          _cb_nova_persist_batch_instances_partial
          return 1
        fi

        if ! wait_instance_active "$server_id" "$wait_name" "$_skw"; then
          _cb_nova_persist_batch_instances_partial
          return 1
        fi
        _cb_nova_persist_batch_instances_partial
        echo ""
      else
        printf '   %-*s : %s\n' "$_fkw" "$_fk1" "거부/실패"
        printf '   %-*s : %s\n' "$_fkw" "$_fk2" "${return_code:-?}"
        [[ -n "$msg" && "$msg" != "null" ]] && printf '   %-*s : %s\n' "$_fkw" "$_fk3" "$msg"
        echo ""

        if [[ $i -eq $instances_to_create ]]; then
          printf '   %-*s : %s\n' "$_bgw" "검증" "호스트 수(${HOSTS_COUNT}) 초과 생성이 API에서 차단됨 (anti-affinity)"
          echo ""
          break
        fi

        _cb_nova_persist_batch_instances_partial
        cb_step_fail_validate_here "예상 외: ${i}번째 생성 실패 (returnCode: ${return_code:-?})" "$msg"
        return 1
      fi
    done

    if [[ ${#BATCH_INSTANCE_IDS[@]} -gt 0 ]]; then
      BATCH_ALL_INSTANCE_IDS=$(IFS=','; echo "${BATCH_INSTANCE_IDS[*]}")
    else
      BATCH_ALL_INSTANCE_IDS=""
    fi

    local successful_instances=${#BATCH_INSTANCE_IDS[@]}

    if (( successful_instances > 0 )); then
      _cb_nova_persist_batch_instances_partial
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "-" \
        "Host Count" "${HOSTS_COUNT}" "Requested Instances" "${instances_to_create}" \
        "Result" "Host Count 초과 인스턴스 ERROR 확인"
      return 0
    fi

    _cb_nova_persist_batch_instances_partial
    cb_step_fail_validate_here "배치 인스턴스 ID가 비어 있습니다. (루프 종료 후 저장 0건)"
    return 1
  }

  # 27a. INT-CON-027 — 중첩 ACTIVE 대기 (pass는 상위 try_step 에서 집계)
  wait_instance_active() {
    unset CB_STEP_SERVER_POLL_UI CB_STEP_SERVER_POLL_TITLE CB_STEP_POLL_SUPPRESS_INSTANCE_NAME \
      CB_STEP_POLL_PROGRESS_INDENT CB_STEP_POLL_ERROR_OK_KO 2>/dev/null || true
    export CB_STEP_SERVER_POLL_TITLE="ACTIVE 상태 대기"
    export CB_STEP_POLL_OUTCOME=result_line
    export CB_STEP_POLL_INDENT=3
    export CB_STEP_POLL_PROGRESS_INDENT=7
    export CB_STEP_POLL_SUPPRESS_INSTANCE_NAME=1
    export CB_STEP_SERVER_POLL_FAIL_ON_ERROR=1
    unset CB_STEP_SERVER_POLL_BREAK_ON_ERROR 2>/dev/null || true
    cb_step_poll_server_until_status "$1" ACTIVE "$2" 300 5 \
      "ACTIVE 대기: 인스턴스 ID가 비어 있습니다."
  }

  # 27b. INT-CON-027 — 중첩 ERROR 전이 대기
  check_instance_error_state() {
    unset CB_STEP_SERVER_POLL_UI CB_STEP_SERVER_POLL_TITLE CB_STEP_POLL_SUPPRESS_INSTANCE_NAME \
      CB_STEP_POLL_PROGRESS_INDENT CB_STEP_POLL_ERROR_OK_KO 2>/dev/null || true
    export CB_STEP_SERVER_POLL_TITLE="ERROR 상태 대기"
    export CB_STEP_POLL_OUTCOME=result_line
    export CB_STEP_POLL_INDENT=3
    export CB_STEP_POLL_PROGRESS_INDENT=7
    export CB_STEP_POLL_SUPPRESS_INSTANCE_NAME=1
    export CB_STEP_POLL_ERROR_OK_KO=1
    export CB_STEP_SERVER_POLL_FAIL_ON_ERROR=0
    unset CB_STEP_SERVER_POLL_BREAK_ON_ERROR 2>/dev/null || true
    cb_step_poll_server_until_status "$1" ERROR "$2" 300 5 \
      "ERROR 전이 확인: 인스턴스 ID가 비어 있습니다."
  }

  # try_step 순서·의존성 고정 (함수 주석 번호·요약과 동일)
  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Nova 리소스 생성 실행 중 — cb_create_nova.sh"
  ui_divider thick
  echo ""
  # INT-CON-014 · INT-CON-015·018 · INT-CON-021 — 일괄 생성 (POST, TC별 try_step)
  create_all_instances
  # INT-CON-014/015/021 — 일괄 ACTIVE 대기 (실행 1회, TC별 hook: NOVA-002/005/017)
  try_step "-" "인스턴스 1·2·3 일괄 ACTIVE 대기" wait_all_instances_active

  # INT-CON-014 — 인스턴스 1 (DHCP): 생성 · ACTIVE 대기 · 상세 조회
  try_step "INT-CON-014" "인스턴스 1 상세 조회" get_instance1_details

  # INT-CON-015 · INT-CON-018 — 인스턴스 2 (STATIC·백업): 생성 · ACTIVE 대기 · 백업 스케줄 · 상세 조회
  try_step "INT-CON-015 · INT-CON-018" "인스턴스 2 백업 스케줄 재설정" enable_instance2_backup_schedule
  try_step "INT-CON-015" "인스턴스 2 상세 조회" get_instance2_details

  # INT-CON-021 — 인스턴스 3 (NONSTOP): 생성 · ACTIVE 대기 · 상세 조회
  try_step "INT-CON-021" "인스턴스 3 상세 조회" get_instance3_details
  try_step "INT-CON-015" "인스턴스 목록 조회" get_instance_list
  try_step "INT-CON-019" "웹 콘솔 접근 생성" create_remote_console
  try_step "INT-CON-020" "인스턴스 1 사양 변경 (마이그레이션 flavor)" resize_instance1
  try_step "INT-CON-020" "인스턴스 1 사양 변경 상태 확인" check_instance1_resize_status
  try_step "INT-CON-020" "인스턴스 1 RESIZE 확정" confirm_instance1_resize
  try_step "INT-CON-020" "인스턴스 1 RESIZE 후 ACTIVE 대기" wait_instance1_resize_to_active
  try_step "INT-CON-022" "인스턴스 1에 네트워크 추가" attach_network_to_instance1
  try_step "INT-CON-023" "인스턴스 1 스냅샷 생성" create_instance1_snapshot
  try_step "INT-CON-023" "인스턴스 스냅샷 AVAILABLE 대기" wait_snapshot_available
  try_step "INT-CON-023" "스냅샷으로부터 인스턴스 생성" create_instance_from_snapshot
  try_step "INT-CON-021" "무중단 인스턴스 설정 (ON)" enable_nonstop_instance
  try_step "INT-CON-021" "무중단 인스턴스 설정 안정화 대기 (60초)" wait_nonstop_instance_stabilization
  try_step "INT-CON-021" "무중단 인스턴스 변경 1차 (마이그레이션 flavor로 증가)" nonstop_resize_instance3_to_migration
  try_step "INT-CON-021" "무중단 인스턴스 변경 1차 안정화 (60초)" wait_nonstop_resize1_stabilization
  try_step "INT-CON-021" "무중단 인스턴스 변경 2차 (무중단 flavor로 감소)" nonstop_resize_instance3_to_nonstop
  try_step "INT-CON-023" "인스턴스 스냅샷으로부터 자동 생성된 볼륨 스냅샷 조회" find_latest_volume_snapshot
  try_step "INT-CON-027" "호스트 개수 조회" get_compute_hosts_count
  try_step "INT-CON-027" "배치 그룹 생성" create_server_group
  try_step "INT-CON-027" "배치 그룹에 인스턴스 생성 및 Anti-affinity 정책 검증" create_instance_in_batch_group
  try_step "INT-CON-029" "인스턴스 제어 테스트 (Soft/Hard/Shutdown)" test_instance_control
  try_step "INT-CON-018" "인스턴스 2에 대한 백업 스케줄 스냅샷 조회" find_backup_snapshot_for_instance2

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_NOVA" "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
}

# --- INT-CON-029 인스턴스 제어 (Soft/Hard/Shutdown) ---

# 28a. INT-CON-029 보조 — 제어 후 상태 폴링 ($3=대기 라벨)
check_instance_status() {
  local server_id="$1"
  local target_mode="${2:-active}"
  local wait_label="${3:-ACTIVE 복구 대기}"
  local max_attempts=60
  local interval=5
  local _max_sec=$((max_attempts * interval))
  local status="" i _rem

  _cb_step_poll_print_header 0 "$wait_label" "$_max_sec" "$interval" ""
  cb_step_poll_progress_init
  for i in $(seq 1 $max_attempts); do
    sleep "$interval"
    status=$(_nova_get_instance_status "$server_id")
    _rem=$((_max_sec - i * interval))
    [[ "$_rem" -lt 0 ]] && _rem=0
    cb_step_poll_progress_maybe_emit "$_rem" "${status:-}" "$((i * interval))"

    if [[ "$target_mode" == "active" ]]; then
      [[ "$status" == "ACTIVE" ]] && break
    else
      if [[ "$status" == "SHUTOFF" || "$status" == "STOPPED" || "$status" == "SHUTDOWN" || "$status" == "TERMINATED" ]]; then
        break
      fi
    fi
    [[ "$status" == "ERROR" ]] && return 1
  done

  if [[ "$target_mode" == "active" ]]; then
    [[ "$status" == "ACTIVE" ]] && return 0
  else
    if [[ "$status" == "SHUTOFF" || "$status" == "STOPPED" || "$status" == "SHUTDOWN" || "$status" == "TERMINATED" ]]; then
      return 0
    fi
  fi
  return 1
}

# INT-CON-029 요청 결과 출력
_cb_nova_029_emit_request_lines() {
  local -i _w="${CB_STEP_RESULT_LABEL_WIDTH:-20}"
  printf '   %-*s : %s\n' "$_w" "Request" "accepted"
  printf '   %-*s : %s\n' "$_w" "returnCode" "${1:-?}"
  printf '   %-*s : %s\n' "$_w" "HTTP" "${2:-?}"
}

# Soft/Hard reboot POST 및 ACTIVE 복구 대기
_nova_reboot_soft_or_hard() {
  local server_id="$1"
  local type_upper="$2"
  local path_lower="$3"

  cb_ensure_token_and_curl_opts refresh_or_issue || return 1

  local body
  body=$(printf '{"reboot":{"type":"%s"}}' "$type_upper")
  local resp reboot_http
  cb_step_safe_curl_into resp "$type_upper Reboot" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$server_id/action/reboot/$path_lower" -d "$body" || return 1
  reboot_http="${SAFE_CURL_HTTP_CODE:-?}"

  local return_code msg
  return_code=$(safe_jq '.returnCode // empty' "$resp")
  msg=$(safe_jq '.message // .data.message // empty' "$resp")
  if cb_step_rc_ok "$return_code"; then
    _cb_nova_029_emit_request_lines "$return_code" "$reboot_http"
    if check_instance_status "$server_id" "active" "ACTIVE 복구 대기"; then
      INT_CON_029_LAST_HTTP="$reboot_http"
      INT_CON_029_LAST_RETURN_CODE="$return_code"
      return 0
    fi
    return 1
  fi
  INT_CON_029_LAST_HTTP="${SAFE_CURL_HTTP_CODE:-?}"
  INT_CON_029_LAST_RETURN_CODE="${return_code:-?}"
  INT_CON_029_SUB_ERR="${msg:-}"
  return 1
}

# 28b. INT-CON-029 보조 — Soft Reboot
soft_reboot_instance() {
  _nova_reboot_soft_or_hard "$1" "SOFT" "soft"
}

# 28c. INT-CON-029 보조 — Hard Reboot
hard_reboot_instance() {
  _nova_reboot_soft_or_hard "$1" "HARD" "hard"
}

# 28d. INT-CON-029 보조 — Shutdown
shutdown_instance() {
  local server_id="$1"

  cb_ensure_token_and_curl_opts ensure_valid_token || return 1

  local resp stop_http
  cb_step_safe_curl_into resp "Shutdown" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$server_id/action/stop" -d '{
    "pause": {}
  }' || return 1
  stop_http="${SAFE_CURL_HTTP_CODE:-?}"

  local return_code msg
  return_code=$(safe_jq '.returnCode // empty' "$resp")
  msg=$(safe_jq '.message // .data.message // empty' "$resp")
  if cb_step_rc_ok "$return_code"; then
    _cb_nova_029_emit_request_lines "$return_code" "$stop_http"
    if check_instance_status "$server_id" "shutdown" "종료 상태 대기"; then
      INT_CON_029_LAST_HTTP="$stop_http"
      INT_CON_029_LAST_RETURN_CODE="$return_code"
      return 0
    fi
    return 1
  fi
  INT_CON_029_LAST_HTTP="${SAFE_CURL_HTTP_CODE:-?}"
  INT_CON_029_LAST_RETURN_CODE="${return_code:-?}"
  INT_CON_029_SUB_ERR="${msg:-}"
  return 1
}

# 28. INT-CON-029 — 인스턴스 제어 (Soft/Hard/Shutdown) 테스트 메인 함수
test_instance_control() {
  cb_ensure_token_and_curl_opts ensure_valid_token || return 1

  if [[ -z "$NOVA1_INSTANCE1_ID" || "$NOVA1_INSTANCE1_ID" == "null" ]]; then
    cb_step_fail_validate_here "NOVA1_INSTANCE1_ID가 설정되지 않았습니다."
    return 1
  fi

  local resp
  local -i _w="${CB_STEP_RESULT_LABEL_WIDTH:-20}"
  cb_step_safe_curl_into resp "인스턴스 상태 확인" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID" || {
    cb_step_fail_after_safe_curl "$resp"
    return 1
  }
  local current_status instance_name
  current_status=$(safe_jq '.data.server.status // empty' "$resp")
  instance_name=$(safe_jq '.data.server.name // empty' "$resp")

  echo "📄 대상 인스턴스"
  printf '   %-*s : %s\n' "$_w" "Name" "${instance_name:-${INSTANCE_NAME1:-?}}"
  printf '   %-*s : %s\n' "$_w" "ID" "${NOVA1_INSTANCE1_ID:-?}"
  printf '   %-*s : %s\n' "$_w" "Status" "${current_status:-?}"
  echo ""

  if [[ "$current_status" != "ACTIVE" ]]; then
    cb_step_fail_validate_here "제어 테스트 전제 불충족: 인스턴스가 ACTIVE가 아님" \
      "Status" "${current_status:-?}"
    return 1
  fi

  local control_total=0 control_success=0 control_fail=0
  local -a control_failed_steps=() control_ok_steps=()
  INT_CON_029_LAST_HTTP=""
  INT_CON_029_LAST_RETURN_CODE=""
  INT_CON_029_SUB_ERR=""

  echo "   — [1/3] Soft Reboot"
  ((control_total++))
  INT_CON_029_SUB_ERR=""
  if soft_reboot_instance "$NOVA1_INSTANCE1_ID"; then
    ((control_success++))
    control_ok_steps+=("Soft Reboot")
  else
    ((control_fail++))
    control_failed_steps+=("Soft Reboot")
  fi
  echo ""

  echo "   — [2/3] Hard Reboot"
  ((control_total++))
  INT_CON_029_SUB_ERR=""
  if hard_reboot_instance "$NOVA1_INSTANCE1_ID"; then
    ((control_success++))
    control_ok_steps+=("Hard Reboot")
  else
    ((control_fail++))
    control_failed_steps+=("Hard Reboot")
  fi
  echo ""

  echo "   — [3/3] Shutdown"
  ((control_total++))
  INT_CON_029_SUB_ERR=""
  if shutdown_instance "$NOVA1_INSTANCE1_ID"; then
    ((control_success++))
    control_ok_steps+=("Shutdown")
  else
    ((control_fail++))
    control_failed_steps+=("Shutdown")
  fi
  echo ""

  if (( control_fail > 0 )); then
    local -a _fail_lines=()
    local _s _completed=""
    _fail_lines+=("Sum: ${control_total} total · ${control_success} success · ${control_fail} fail")
    for _s in "${control_failed_steps[@]}"; do
      _fail_lines+=("Failed step: ${_s}")
    done
    for _s in "${control_ok_steps[@]}"; do
      [[ -n "$_completed" ]] && _completed+=", "
      _completed+="$_s"
    done
    [[ -n "$_completed" ]] && _fail_lines+=("Completed: ${_completed}")
    [[ -n "${INT_CON_029_SUB_ERR:-}" ]] && _fail_lines+=("response: ${INT_CON_029_SUB_ERR}")
    cb_step_fail_validate_here "일부 제어 테스트 실패" "${_fail_lines[@]}"
    return 1
  fi

  cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
    "Soft reboot" "OK" \
    "Hard reboot" "OK" \
    "Shutdown" "OK" \
    "Last HTTP" "${INT_CON_029_LAST_HTTP:-?}" \
    "Last returnCode" "${INT_CON_029_LAST_RETURN_CODE:-?}" \
    "Result" "All control actions completed"
  return 0
}

# --- INT-CON-018 Instance 2 백업 스케줄 스냅샷 조회 ---

# 29. INT-CON-018 — Instance 2의 백업 스케줄 스냅샷 조회
find_backup_snapshot_for_instance2() {
  if [[ -z "$NOVA1_INSTANCE2_ID" || "$NOVA1_INSTANCE2_ID" == "null" ]]; then
    cb_step_fail_validate_here "Instance 2 ID(NOVA1_INSTANCE2_ID)가 없습니다." \
      "4번(인스턴스 생성) 단계 실패 여부를 확인하세요"
    return 1
  fi
  if [[ "${NOVA1_INSTANCE2_BACKUP_SCHEDULE_READY:-}" != "1" ]]; then
    cb_step_fail_reason_here "Snapshot verification failed" \
      "Instance Snapshot: not found" \
      "Volume Snapshot: not found" \
      "Note: 백업 스케줄 설정(enable_instance2_backup_schedule) 단계 미완료 — 인스턴스 2 상세조회로 상태(ERROR 등) 확인"
    return 1
  fi

  local resp
  cb_step_safe_curl_into resp "Instance 2 백업 스케줄 스냅샷 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/snapshots?serverId=$NOVA1_INSTANCE2_ID" || { cb_step_fail_after_safe_curl "$resp"; return 1; }
  local return_code msg
  return_code=$(safe_jq '.returnCode // empty' "$resp")
  msg=$(safe_jq '.message // .data.message // empty' "$resp")

  if [[ "$return_code" != "200" ]]; then
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  fi

  local latest_snapshot
  local instance_created_at="${INSTANCE2_CREATED_AT:-}"
  [[ -z "$instance_created_at" || "$instance_created_at" == "null" ]] && instance_created_at=""

  if [[ -z "$INSTANCE2_VOLUME_ID" || "$INSTANCE2_VOLUME_ID" == "null" ]]; then
    local instance2_resp
    cb_step_safe_curl_into instance2_resp "Instance 2 상세조회 (볼륨 ID 확인)" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE2_ID" || { cb_step_fail_after_safe_curl "$instance2_resp"; return 1; }
    INSTANCE2_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$instance2_resp")
  fi

  if [[ -z "$INSTANCE2_VOLUME_ID" || "$INSTANCE2_VOLUME_ID" == "null" ]]; then
    cb_step_fail_validate_here "Instance 2의 볼륨 ID를 찾을 수 없습니다."
    return 1
  fi

  local _cond1="Instance Name" _cond2="Volume ID"
  local _condw=${#_cond1}
  [[ ${#_cond2} -gt $_condw ]] && _condw=${#_cond2}
  echo "🔍 조회 조건"
  printf '   %-*s : %s\n' "$_condw" "$_cond1" "${INSTANCE_NAME2:-$NOVA1_INSTANCE2_ID}"
  printf '   %-*s : %s\n' "$_condw" "$_cond2" "${INSTANCE2_VOLUME_ID:-?}"
  echo ""

  local volume_resp
  cb_step_safe_curl_into volume_resp "Instance 2 백업 스케줄 볼륨 스냅샷 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots" || { cb_step_fail_after_safe_curl "$volume_resp"; return 1; }
  local volume_return_code volume_msg
  volume_return_code=$(safe_jq '.returnCode // empty' "$volume_resp")
  volume_msg=$(safe_jq '.message // .data.message // empty' "$volume_resp")

  if [[ "$volume_return_code" != "200" ]]; then
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$volume_return_code" "$volume_msg"
    return 1
  fi

  latest_snapshot=$(echo "$resp" | $JQ_CMD -r --arg instance_id "$NOVA1_INSTANCE2_ID" --arg instance_created_at "$instance_created_at" --arg static_p "$NOVA_JQ_STATIC_NAME_PREFIX" '
    (.data // null | if . == null then [] elif type == "array" then . elif type == "object" then (.images // []) else [] end)
    | map(select(
        (.name | startswith($static_p)) and
        (
          (.serverId == $instance_id or .instanceId == $instance_id) or
          (($instance_created_at != "") and (.createdAt != null) and (
            if (.createdAt | type) == "string" and (.createdAt | test("^[0-9]{4}-")) then
              .createdAt > $instance_created_at
            elif (.createdAt | type) == "number" or (.createdAt | test("^[0-9]+$")) then
              ((.createdAt | tonumber) > ($instance_created_at | tonumber))
            else
              false
            end
          )) or
          (($instance_created_at == "") or (.createdAt == null))
        )
      ))
    | sort_by(.createdAt // "" | if type == "string" and test("^[0-9]{4}-") then . elif type == "number" or test("^[0-9]+$") then tonumber else "" end)
    | reverse
    | .[0]
  ' 2>/dev/null)

  local latest_volume_snapshot
  latest_volume_snapshot=$(_cb_nova_pick_latest_volume_snapshot "$volume_resp" "$INSTANCE2_VOLUME_ID" "$NOVA_JQ_VOL_SNAP_STATIC_PREFIX")

  local snapshot_name="" created_at="" volume_snapshot_name="" volume_created_at=""
  local backup_snapshot_id="" backup_volume_snapshot_id=""

  if [[ -n "$latest_snapshot" && "$latest_snapshot" != "null" ]]; then
    backup_snapshot_id=$(safe_jq '.id' "$latest_snapshot")
    snapshot_name=$(safe_jq '.name' "$latest_snapshot")
    created_at=$(safe_jq '.createdAt' "$latest_snapshot")
  fi

  if [[ -n "$latest_volume_snapshot" && "$latest_volume_snapshot" != "null" ]]; then
    backup_volume_snapshot_id=$(safe_jq '.id' "$latest_volume_snapshot")
    volume_snapshot_name=$(safe_jq '.name' "$latest_volume_snapshot")
    volume_created_at=$(safe_jq '.createdAt' "$latest_volume_snapshot")
  fi

  _cb_nova_emit_snapshot_probe_block "🔍 Instance Snapshot" "$backup_snapshot_id" "$snapshot_name" "$created_at"
  _cb_nova_emit_snapshot_probe_block "🔍 Volume Snapshot" "$backup_volume_snapshot_id" "$volume_snapshot_name" "$volume_created_at"

  if [[ -n "$backup_snapshot_id" && "$backup_snapshot_id" != "null" &&
        -n "$backup_volume_snapshot_id" && "$backup_volume_snapshot_id" != "null" ]]; then
    BACKUP_SNAPSHOT_ID="$backup_snapshot_id"
    BACKUP_SNAPSHOT_NAME="$snapshot_name"
    BACKUP_VOLUME_SNAPSHOT_ID="$backup_volume_snapshot_id"
    BACKUP_VOLUME_SNAPSHOT_NAME="$volume_snapshot_name"
    _cb_nova_append_ids_exports BACKUP_SNAPSHOT_ID BACKUP_VOLUME_SNAPSHOT_ID \
      BACKUP_SNAPSHOT_NAME BACKUP_VOLUME_SNAPSHOT_NAME
    cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "-" "returnCode" "-" \
      "Result" "Scheduled instance and volume snapshots found"
    return 0
  fi

  local _inst_status="not found" _vol_status="not found"
  [[ -n "$backup_snapshot_id" && "$backup_snapshot_id" != "null" ]] && _inst_status="found"
  [[ -n "$backup_volume_snapshot_id" && "$backup_volume_snapshot_id" != "null" ]] && _vol_status="found"
  cb_step_fail_reason_here "Snapshot verification failed" \
    "Instance Snapshot: $_inst_status" \
    "Volume Snapshot: $_vol_status"
  return 1
}
