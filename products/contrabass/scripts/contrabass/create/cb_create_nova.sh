#!/bin/bash
# Contrabass Nova 리소스 생성 자동화
# try_step으로 TC 실행, 성공 리소스 ID는 ids.contrabass.env에 기록

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_CONFIG_DIR:-${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config}/ids/ids.contrabass.env"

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

CB_REPORT_DIR="${AU_RUNTIME_ROOT:-$(cd "$_ROOT/../.." && pwd)}/report/hooks/contrabass"
# shellcheck source=/dev/null
[[ -f "$CB_REPORT_DIR/cb_tc_report_hooks.sh" ]] && source "$CB_REPORT_DIR/cb_tc_report_hooks.sh"

# 필수 선행 변수 누락 시 검증 FAIL 출력
_cb_nova_fail_missing_prereq() {
  local what="$1" action="$2"
  shift 2
  cb_step_fail_validate_here "Message" "$what" "Action" "$action" "$@"
}

# 생성 응답에 Instance ID가 없을 때 FAIL 출력
_cb_nova_fail_create_no_id() {
  local role="$1" name="$2" http="${3:-?}" rc="${4:-200}"
  cb_step_fail_validate_here \
    "Message" "${role} Instance ID가 응답에 없습니다." \
    "Note" "Name: ${name:-?} | HTTP: ${http} | returnCode: ${rc}" \
    "Action" "생성 요청·할당량·네트워크 설정을 확인하세요."
}

# 폴링 중 ERROR 상태 도달 시 FAIL 출력
_cb_nova_fail_poll_error() {
  local stage="$1" status="$2"
  shift 2
  cb_step_fail_validate_here \
    "Message" "${stage} — ERROR 상태 (${status})" \
    "Action" "인스턴스/이미지 상태 및 이전 단계 로그를 확인하세요." \
    "$@"
}

# 폴링 시간 초과 시 FAIL 출력
_cb_nova_fail_poll_timeout() {
  local stage="$1" last_status="$2"
  shift 2
  cb_step_fail_validate_here \
    "Message" "${stage} — 시간 초과" \
    "Note" "Last status: ${last_status:-TIMEOUT}" \
    "$@"
}

# 지정 Cause·Message로 FAIL 출력
_cb_nova_fail_reason() {
  local cause="$1" message="$2"
  shift 2
  cb_step_fail_reason_here "$cause" "Message" "$message" "$@"
}

# GET 응답 returnCode가 200이 아니면 FAIL 처리
_cb_nova_fail_unless_get_rc_200() {
  local rc="$1" msg="$2"
  [[ "$rc" == "200" ]] && return 0
  cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
  return 1
}

# 스냅샷 조회 조건 KV 블록 출력
_cb_nova_emit_query_conditions() {
  local -i _w=20
  echo "🔍 조회 조건"
  printf '   %-*s : %s\n' "$_w" "$1" "$2"
  printf '   %-*s : %s\n' "$_w" "$3" "$4"
  echo ""
}

# 지정 초 대기 후 완료 줄 출력
_cb_nova_sleep_done() {
  sleep "$1"
  echo "   ✔  대기 완료"
}

# 인스턴스 GET (실패해도 단계 FAIL 없음)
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

# 볼륨 스냅샷 목록에서 조건에 맞는 최신 1건 선택
# $3=이름 접두사. $4가 있으면 접두사는 쓰지 않고 volumeId 우선, 없으면 이름 정확 일치.
_cb_nova_pick_latest_volume_snapshot() {
  local resp="$1" volume_id="$2" name_prefix="${3:-}" exact_name="${4:-}"

  echo "$resp" | $JQ_CMD -r \
    --arg volume_id "$volume_id" --arg snap_pref "$name_prefix" --arg exact_name "$exact_name" '
    def _newest:
      sort_by(.createdAt // "" | if type == "string" and test("^[0-9]{4}-") then . elif type == "number" or test("^[0-9]+$") then tonumber else "" end)
      | reverse | .[0];
    (.data // null | if . == null then [] elif type == "array" then . elif type == "object" then (.snapshots // []) else [] end) as $items
    | if $exact_name != "" then
        ($items | map(select($volume_id != "" and .volumeId == $volume_id))) as $by_vol
        | if ($by_vol | length) > 0 then $by_vol
          else ($items | map(select((.name // "") == $exact_name)))
          end
      else
        $items | map(select(
          ($volume_id != "" and .volumeId == $volume_id) or
          ($snap_pref != "" and ((.name // "") | startswith($snap_pref)))
        ))
      end
    | _newest
  ' 2>/dev/null
}

# 스냅샷 probe 결과 KV 블록 출력
_cb_nova_emit_snapshot_probe_block() {
  local _title="$1" _id="$2" _name="$3" _at="$4"
  echo "$_title"
  if [[ -n "$_id" && "$_id" != "null" ]]; then
    printf '   %-20s : %s\n' "Name" "${_name:-?}"
    printf '   %-20s : %s\n' "ID" "$_id"
    printf '   %-20s : %s\n' "Created At" "${_at:-?}"
  else
    printf '   %-20s : %s\n' "Result" "조건에 맞는 스냅샷이 조회되지 않음"
  fi
  echo ""
}

# 인스턴스 스냅샷 목록에서 조건에 맞는 최신 1건 선택
_cb_nova_pick_latest_instance_snapshot() {
  local resp="$1" instance_created_at="$3" name_prefix="$4"

  echo "$resp" | $JQ_CMD -r --arg instance_created_at "$instance_created_at" --arg static_p "$name_prefix" '
    def _iso: type == "string" and test("^[0-9]{4}-");
    def _after_instance:
      if $instance_created_at == "" or .createdAt == null then true
      elif (.createdAt | _iso) and ($instance_created_at | _iso) then (.createdAt > $instance_created_at)
      elif (.createdAt | type) == "number" or ((.createdAt | type) == "string" and (.createdAt | test("^[0-9]+$"))) then
        ((.createdAt | tonumber) > ($instance_created_at | tonumber))
      else false end;
    (.data // null | if . == null then [] elif type == "array" then . elif type == "object" then (.images // []) else [] end)
    | map(select(
        ((.name // "") | startswith($static_p)) and
        _after_instance and
        ((.autoCreateYn == true) or (.creationInfo.creationType == "SCHEDULED"))
      ))
    | sort_by(.createdAt // "" | if type == "string" and test("^[0-9]{4}-") then . elif type == "number" or test("^[0-9]+$") then tonumber else "" end)
    | reverse
    | .[0]
  ' 2>/dev/null
}

# SHUTOFF·STOPPED 등 종료 계열 status 여부
_cb_nova_is_shutdown_status() {
  case "$1" in
    SHUTOFF|STOPPED|SHUTDOWN|TERMINATED) return 0 ;;
    *) return 1 ;;
  esac
}

# 제어 API 후 목표 상태까지 폴링
check_instance_status() {
  local server_id="$1" target_mode="${2:-active}" wait_label="${3:-ACTIVE 복구 대기}"
  local max_attempts interval _max_sec status="" i _rem elapsed=0 reached=0

  # INT-CON-029 폴링용 환경 변수 정리
  _cb_nova_029_poll_cleanup() {
    unset CB_STEP_POLL_INDENT CB_STEP_POLL_PROGRESS_INDENT \
      CB_STEP_POLL_COMPACT_OK CB_STEP_POLL_ELAPSED_COMPACT 2>/dev/null || true
  }

  interval="$(_cb_poll_interval_sec)"
  _max_sec="${TIMEOUT_VM_ACTIVE:-300}"
  max_attempts="$(_cb_timeout_to_poll_attempts "$_max_sec" "$interval")"

  # 요청 성공/실패 줄("   ✔/✘ …")과 동일하게 3칸 들여쓰기
  export CB_STEP_POLL_INDENT=3
  export CB_STEP_POLL_PROGRESS_INDENT=9
  export CB_STEP_POLL_COMPACT_OK=1
  export CB_STEP_POLL_ELAPSED_COMPACT=1
  _cb_step_poll_print_header 3 "$wait_label" "$_max_sec" "$interval" ""
  cb_step_poll_progress_init "$_max_sec"

  for i in $(seq 1 "$max_attempts"); do
    cb_step_poll_sleep_or_skip "$interval" || { _cb_nova_029_poll_cleanup; return 1; }
    elapsed=$((i * interval))
    _cb_step_fetch_server_status "$server_id"
    status="${_CB_STEP_POLL_STATUS:-}"
    _rem=$((_max_sec - elapsed))
    [[ "$_rem" -lt 0 ]] && _rem=0
    cb_step_poll_progress_maybe_emit "$_rem" "${status:-}" "$elapsed"

    if [[ "$status" == "ERROR" ]]; then
      _cb_nova_029_poll_cleanup
      return 1
    fi
    if [[ "$target_mode" == "active" ]]; then
      [[ "$status" == "ACTIVE" ]] && { reached=1; break; }
    elif _cb_nova_is_shutdown_status "$status"; then
      reached=1
      break
    fi
  done

  if [[ "$reached" -eq 1 ]]; then
    if [[ "$target_mode" == "active" ]]; then
      _cb_step_emit_poll_target_reached "ACTIVE" "$elapsed"
    else
      _cb_step_emit_poll_target_reached "${status:-SHUTOFF}" "$elapsed"
    fi
    _cb_step_poll_maybe_sync_curl_auth 1 || true
    _cb_nova_029_poll_cleanup
    return 0
  fi
  _cb_nova_029_poll_cleanup
  return 1
}

# 제어 POST 성공 후 상태 폴링까지 수행
_cb_nova_control_post_then_poll() {
  local server_id="$1" curl_label="$2" target_mode="$3" wait_label="$4"
  shift 4
  local resp http return_code

  cb_step_safe_curl_into resp "$curl_label" "$@" || {
    echo "   ✘ 요청 실패 (HTTP ${SAFE_CURL_HTTP_CODE:-?})"
    echo ""
    return 1
  }
  http="${SAFE_CURL_HTTP_CODE:-?}"
  return_code=$(safe_jq '.returnCode // empty' "$resp")
  if cb_step_rc_ok "$return_code"; then
    echo "   ✔  요청 성공 (HTTP ${http})"
    echo ""
    export _CB_LINE_ENDED_WITH_NEWLINE=1
    check_instance_status "$server_id" "$target_mode" "$wait_label"
    return $?
  fi
  echo "   ✘ 요청 실패 (HTTP ${http})"
  echo ""
  return 1
}

# Soft/Hard Reboot 요청 및 ACTIVE 복구 대기
_nova_reboot_soft_or_hard() {
  local server_id="$1" type_upper="$2" path_lower="$3"
  local body

  cb_ensure_token_and_curl_opts refresh_or_issue || return 1
  body=$(printf '{"reboot":{"type":"%s"}}' "$type_upper")
  _cb_nova_control_post_then_poll "$server_id" "$type_upper Reboot" "active" "ACTIVE 복구 대기" \
    "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$server_id/action/reboot/$path_lower" -d "$body"
}

# Shutdown 요청 및 종료 상태 대기
_shutdown_instance() {
  local server_id="$1"

  cb_ensure_token_and_curl_opts ensure_valid_token || return 1
  _cb_nova_control_post_then_poll "$server_id" "Shutdown" "shutdown" "종료 상태 대기" \
    "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$server_id/action/stop" -d '{"pause": {}}'
}

# Nova 리소스 생성 시나리오 진입점
create_nova_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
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
  INSTANCE_SNAPSHOT_NAME="snapshot-${INSTANCE_NAME1}"
  SNAP_INSTANCE_NAME="snap-${INSTANCE_NAME1}"
  BATCH_GROUP_NAME="${prefix}batch-group-$TS"
  BATCH_INSTANCE_NAME_PREFIX="${prefix}batch-$TS"
  unset NOVA1_INSTANCE2_BACKUP_SCHEDULE_READY 2>/dev/null || true
  # 같은 세션 재실행 시 이전 일괄 대기 결과(스테일) 재사용 방지
  unset _NOVA_BATCH_ACTIVE_WAIT_DONE CB_WAIT_FINAL_STATUSES \
    CB_WAIT_SUCCESS_COUNT CB_WAIT_FAILURE_COUNT 2>/dev/null || true
  NOVA_JQ_VOL_SNAP_FOR_INST1_PREFIX="snapshot for ${INSTANCE_SNAPSHOT_NAME}"
  NOVA_JQ_STATIC_NAME_PREFIX="${prefix}static-"

  cb_reload_precondition_shared_ids
  cb_resolve_volume_type_from_precondition

  cb_step_require_env_vars "Nova 사전조건" \
    FLAVOR_ID DHCP_NETWORK_ID STATIC_NETWORK_ID SG_ID SG_NAME VOLUME_TYPE_ID \
    PORT_ID MIG_FLAVOR_ID ADDITIONAL_PORT_ID NONSTOP_FLAVOR_ID || {
    cb_step_log_restore_stdout
    return 1
  }

  local _cb_nova_ids_header_done=0
  # ids.contrabass.env에 export 줄 추가
  _cb_nova_append_ids_exports() {
    cb_append_ids_exports_incremental \
      "Nova 리소스 (단계 성공 시 기록)" \
      _cb_nova_ids_header_done \
      "$@"
  }

  # 생성 응답 또는 GET으로 부팅 볼륨 ID 조회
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

  # 생성 직후 인스턴스·볼륨 ID를 ids.env에 기록
  _cb_nova_persist_instance_create_ids() {
    local _id_var="$1" _name_var="$2" _vol_var="${3:-}" _resp="$4"
    local _vol_id=""
    local -a _export_vars=("$_id_var" "$_name_var")
    if [[ -n "$_vol_var" ]]; then
      _vol_id=$(_cb_nova_resolve_boot_volume_id "${!_id_var}" "$_resp")
      if [[ -n "$_vol_id" ]]; then
        printf -v "$_vol_var" '%s' "$_vol_id"
        _export_vars+=("$_vol_var")
      fi
    fi
    _cb_nova_append_ids_exports "${_export_vars[@]}"
  }

  # 생성 응답 검증 후 PASS·ID 기록
  _cb_nova_finalize_instance_create() {
    local role="$1" id_var="$2" name_var="$3" vol_var="$4" resp="$5"
    shift 5
    local rc msg
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    printf -v "$id_var" '%s' "$(safe_jq '.data.server.id // .data.id // .id' "$resp")"
    if [[ -n "${!id_var}" && "${!id_var}" != "null" ]]; then
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Name" "${!name_var}" "ID" "${!id_var}" "$@"
      if [[ -n "$vol_var" ]]; then
        _cb_nova_persist_instance_create_ids "$id_var" "$name_var" "$vol_var" "$resp"
      else
        _cb_nova_append_ids_exports "$id_var" "$name_var"
      fi
      return 0
    fi
    _cb_nova_fail_create_no_id "$role" "${!name_var:-}" "${SAFE_CURL_HTTP_CODE:-?}" "${rc:-200}"
    return 1
  }

  _cb_nova_az_json_pair() {
    if [[ -n "${AVAILABILITY_ZONE:-}" && "${AVAILABILITY_ZONE}" != "null" ]]; then
      printf '"availabilityZone": "%s",' "$AVAILABILITY_ZONE"
    fi
  }

  # DHCP/NONSTOP 공통 부팅 인스턴스 생성
  _cb_nova_create_simple_boot_instance() {
    local curl_label="$1" name="$2" description="$3" role="$4"
    local id_var="$5" name_var="$6" vol_var="${7:-}"
    local resp

    cb_step_safe_curl_into resp "$curl_label" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        '"$(_cb_nova_az_json_pair)"'
        "name": "'"$name"'",
        "description": "'"$description"'",
        "imageRef": "'"$IMAGE_ID"'",
        "flavorRef": "'"$FLAVOR_ID"'",
        "networks": [ { "uuid": "'"$DHCP_NETWORK_ID"'" } ],
        "securityGroups": [ { "name": "'"$SG_NAME"'" } ],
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

    _cb_nova_finalize_instance_create "$role" "$id_var" "$name_var" "$vol_var" "$resp"
  }

  # 1. INT-CON-014 — 인스턴스 생성 (DHCP)
  create_instance_dhcp() {
    _cb_nova_create_simple_boot_instance \
      "Instance 생성 (DHCP)" "$INSTANCE_NAME1" "" \
      "DHCP" NOVA1_INSTANCE1_ID INSTANCE_NAME1 INSTANCE1_VOLUME_ID
  }

  # 인스턴스 상세 GET 및 inst1|inst2|inst3 후속 변수 저장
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

    local instance_name status host_name
    instance_name=$(safe_jq '.data.server.name' "$resp")
    status=$(safe_jq '.data.server.status' "$resp")
    host_name=$(safe_jq '.data.server.osExtSrvAttrHost // empty' "$resp")

    local _d_name="${instance_name:-}" _d_status="${status:-}" _d_host="${host_name:-}"
    [[ -z "$_d_name" || "$_d_name" == "null" ]] && _d_name="-"
    [[ -z "$_d_status" || "$_d_status" == "null" ]] && _d_status="-"
    [[ -z "$_d_host" || "$_d_host" == "null" ]] && _d_host="-"

    case "$extras" in
      inst1)
        INSTANCE1_HOST_NAME="$host_name"
        INSTANCE1_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$resp")
        [[ -z "$INSTANCE1_HOST_NAME" || "$INSTANCE1_HOST_NAME" == "null" ]] && INSTANCE1_HOST_NAME=""
        [[ -z "$INSTANCE1_VOLUME_ID" || "$INSTANCE1_VOLUME_ID" == "null" ]] && INSTANCE1_VOLUME_ID=""
        ;;
      inst2)
        INSTANCE2_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$resp")
        INSTANCE2_CREATED_AT=$(safe_jq '.data.server.createdAt // .data.server.created // empty' "$resp")
        [[ -z "$INSTANCE2_VOLUME_ID" || "$INSTANCE2_VOLUME_ID" == "null" ]] && INSTANCE2_VOLUME_ID=""
        [[ -z "$INSTANCE2_CREATED_AT" || "$INSTANCE2_CREATED_AT" == "null" ]] && INSTANCE2_CREATED_AT=""
        ;;
      inst3)
        INSTANCE3_HOST_NAME="$host_name"
        [[ -z "$INSTANCE3_HOST_NAME" || "$INSTANCE3_HOST_NAME" == "null" ]] && INSTANCE3_HOST_NAME=""
        ;;
    esac

    if [[ -z "$instance_name" || "$instance_name" == "null" ]]; then
      cb_step_fail_validate_here \
        "Message" "instance_name이 응답에 없습니다." \
        "Note" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" \
        "Action" "인스턴스 ID 및 API 응답 형식을 확인하세요."
      return 1
    fi

    case "$extras" in
      inst1) _cb_nova_append_ids_exports INSTANCE1_VOLUME_ID ;;
      inst2)
        [[ -n "$INSTANCE2_VOLUME_ID" && "$INSTANCE2_VOLUME_ID" != "null" ]] && \
          _cb_nova_append_ids_exports INSTANCE2_VOLUME_ID
        ;;
    esac
    cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$_d_name" "ID" "$instance_id" \
      "Status" "$_d_status" "Host Name" "$_d_host"
    return 0
  }

  # 7. INT-CON-014 — 인스턴스 1 상세조회 확인
  get_instance1_details() {
    _cb_nova_get_instance_details "Instance 1 상세조회" "$NOVA1_INSTANCE1_ID" inst1
  }

  # 8. INT-CON-015 · INT-CON-018 — 인스턴스 2 상세 조회
  get_instance2_details() {
    _cb_nova_get_instance_details "Instance 2 상세조회" "$NOVA1_INSTANCE2_ID" inst2
  }

  # 9. INT-CON-021 — 인스턴스 3 상세조회 확인
  get_instance3_details() {
    _cb_nova_get_instance_details "Instance 3 상세조회" "$NOVA1_INSTANCE3_ID" inst3
  }

  # 현재 시각 기준 N분 후 백업 스케줄 시·분 계산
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

  # 2. INT-CON-015 · INT-CON-018 — 인스턴스 생성 (STATIC) + 백업 스케줄 1차 설정
  create_instance_static() {
    local backup_hour backup_minute
    _cb_nova_compute_backup_time_plus_minutes 30 backup_hour backup_minute

    local resp
    cb_step_safe_curl_into resp "Instance 생성 (STATIC IP)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        '"$(_cb_nova_az_json_pair)"'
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
        "userData": "",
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

    _cb_nova_finalize_instance_create "STATIC" NOVA1_INSTANCE2_ID INSTANCE_NAME2 INSTANCE2_VOLUME_ID "$resp" \
      "Backup schedule" "${backup_hour}시 ${backup_minute}분 (최초생성 시 +30분 예약)"
  }

  # 3. INT-CON-021 — 인스턴스 생성 (무중단 테스트용)
  create_instance_nonstop() {
    _cb_nova_create_simple_boot_instance \
      "Instance 생성 (NONSTOP)" "$INSTANCE_NAME3" "무중단 테스트" \
      "Instance 3" NOVA1_INSTANCE3_ID INSTANCE_NAME3 ""
  }

  # DHCP·STATIC·NONSTOP 인스턴스 생성 (TC별 try_step)
  create_all_instances() {
    try_step "INT-CON-014" "인스턴스 생성 (DHCP)" create_instance_dhcp || return 1
    try_step "INT-CON-015 · INT-CON-018" "인스턴스 생성 (STATIC·백업 스케줄)" create_instance_static || return 1
    try_step "INT-CON-021" "인스턴스 생성 (NONSTOP)" create_instance_nonstop || return 1
  }

  # CB_WAIT_FINAL_STATUSES에서 인스턴스별 status 추출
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

  # 인스턴스 3대 ACTIVE 일괄 대기 1회 공유 실행
  _cb_nova_run_batch_active_wait_once() {
    [[ "${_NOVA_BATCH_ACTIVE_WAIT_DONE:-}" == "1" ]] && return 0

    local _id batch_ids_csv batch_timeout interval
    for _id in "$NOVA1_INSTANCE1_ID" "$NOVA1_INSTANCE2_ID" "$NOVA1_INSTANCE3_ID"; do
      if [[ -z "$_id" || "$_id" == "null" ]]; then
        cb_step_fail_validate_here \
          "Message" "일괄 ACTIVE 확인 — 인스턴스 ID 없음" \
          "Action" "앞 단계(일괄 생성) 성공 여부를 확인하세요."
        return 1
      fi
    done

    batch_ids_csv="$NOVA1_INSTANCE1_ID,$NOVA1_INSTANCE2_ID,$NOVA1_INSTANCE3_ID"
    batch_timeout="${TIMEOUT_VM_BATCH_ACTIVE:-600}"
    interval="$(_cb_poll_interval_sec)"

    cb_wait_resources_settled \
      "인스턴스 1·2·3" \
      "$batch_ids_csv" \
      "$DOMAIN/compute/servers/%s" \
      ".data.server.status" \
      "ACTIVE" \
      "ERROR" \
      "$batch_timeout" \
      "$interval"

    _NOVA_BATCH_ACTIVE_WAIT_DONE=1
    return 0
  }

  # 일괄 ACTIVE poll 결과 요약 표 출력
  _cb_nova_emit_active_summary_table() {
    local -a _roles=("DHCP" "STATIC" "NONSTOP")
    local -a _ids=("$NOVA1_INSTANCE1_ID" "$NOVA1_INSTANCE2_ID" "$NOVA1_INSTANCE3_ID")
    local -a _names=("$INSTANCE_NAME1" "$INSTANCE_NAME2" "$INSTANCE_NAME3")
    local i st active_count="${CB_WAIT_SUCCESS_COUNT:-0}"

    echo "📄 ACTIVE 확인 결과"
    printf '   %-4s %-8s %-34s %s\n' "#" "Role" "Name" "Status"
    for ((i = 0; i < 3; i++)); do
      st=$(_cb_nova_status_from_wait_final "${_ids[$i]}") || st="?"
      [[ -z "$st" ]] && st="?"
      printf '   %-4s %-8s %-34s %s\n' "$((i + 1))" "${_roles[$i]}" "${_names[$i]:-?}" "$st"
    done
    printf '   %-4s %-8s %s\n' "" "Summary" "${active_count}/3 ACTIVE"
    echo ""
  }

  # 일괄 poll 결과 기준 인스턴스 ACTIVE 판정
  _cb_nova_assert_instance_active() {
    local instance_id="$1" instance_name="$2"
    local st

    if [[ "${_NOVA_BATCH_ACTIVE_WAIT_DONE:-}" != "1" ]]; then
      cb_step_fail_validate_here \
        "Message" "일괄 ACTIVE 확인 — poll 미완료" \
        "Action" "앞 단계(일괄 ACTIVE 대기) 성공 여부를 확인하세요."
      return 1
    fi

    st=$(_cb_nova_status_from_wait_final "$instance_id") || st=""
    if [[ "$st" == "ACTIVE" ]]; then
      cb_step_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}"
      return 0
    fi

    cb_step_fail_validate_here \
      "Message" "인스턴스 ACTIVE 확인 실패 (Name: ${instance_name:-?})" \
      "Note" "Status: ${st:-?} | Details: ${CB_WAIT_FINAL_STATUSES:-}" \
      "Action" "인스턴스 상태 및 생성/resize 로그를 확인하세요."
    return 1
  }

  # 4. INT-CON-014 — 인스턴스 1 ACTIVE 확인 (일괄 poll 후 TC 독립 AT)
  wait_instance1_active() {
    _cb_nova_assert_instance_active "$NOVA1_INSTANCE1_ID" "$INSTANCE_NAME1"
  }

  # 5. INT-CON-015 · INT-CON-018 — 인스턴스 2 ACTIVE 확인 (일괄 poll 후 TC 독립 AT)
  wait_instance2_active() {
    _cb_nova_assert_instance_active "$NOVA1_INSTANCE2_ID" "$INSTANCE_NAME2"
  }

  # 6. INT-CON-021 — 인스턴스 3 ACTIVE 확인 (일괄 poll 후 TC 독립 AT)
  wait_instance3_active() {
    _cb_nova_assert_instance_active "$NOVA1_INSTANCE3_ID" "$INSTANCE_NAME3"
  }

  # 10. INT-CON-015 · INT-CON-018 — ACTIVE 후 백업 스케줄 재설정 (PUT, 생성 시 1차 설정 보완)
  enable_instance2_backup_schedule() {
    if [[ -z "${NOVA1_INSTANCE2_ID:-}" || "$NOVA1_INSTANCE2_ID" == "null" ]]; then
      _cb_nova_fail_missing_prereq \
        "Instance 2 ID 없음 — 백업 스케줄 API 호출 불가" \
        "앞 단계(인스턴스 생성·ACTIVE 확인)를 확인하세요."
      return 1
    fi
    if [[ -z "${PROVIDER_ID:-}" || "$PROVIDER_ID" == "null" ]]; then
      _cb_nova_fail_missing_prereq \
        "PROVIDER_ID 없음 — providerId 쿼리 필요" \
        "사전조건 및 환경 변수(PROVIDER_ID)를 확인하세요."
      return 1
    fi

    local backup_hour backup_minute resp url rc msg
    _cb_nova_compute_backup_time_plus_minutes 5 backup_hour backup_minute

    local get_url="$DOMAIN/compute/servers/schedules/instance/${NOVA1_INSTANCE2_ID}?providerId=${PROVIDER_ID}"
    local get_resp
    cb_step_safe_curl_into get_resp "Instance 2 백업 스케줄 ID 조회" "${CURL_OPTS[@]}" -X GET "$get_url" || { cb_step_fail_after_safe_curl "$get_resp"; return 1; }

    local schedule_id
    schedule_id=$(safe_jq '.data.id // empty' "$get_resp")
    if [[ -z "$schedule_id" || "$schedule_id" == "null" ]]; then
      cb_step_fail_validate_here \
        "Message" "인스턴스에 할당된 백업 스케줄 ID를 찾을 수 없습니다." \
        "Action" "인스턴스 2 생성 시 backupSchedule 설정 및 스케줄 API 상태를 확인하세요."
      return 1
    fi

    url="$DOMAIN/compute/servers/schedules/${schedule_id}?providerId=${PROVIDER_ID}"
    cb_step_safe_curl_into resp "Instance 2 백업 스케줄 재설정" "${CURL_OPTS[@]}" -X PUT "$url" -d '{
      "id": '$schedule_id',
      "backupCount": 7,
      "enabled": true,
      "providerId": "'"$PROVIDER_ID"'",
      "instanceId": "'"$NOVA1_INSTANCE2_ID"'",
      "instanceName": "'"$INSTANCE_NAME2"'",
      "projectId": "'"$PROJECT_ID"'",
      "days": ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"],
      "hour": '"$backup_hour"',
      "minute": '"$backup_minute"'
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    cb_step_emit_kv_block_then_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "📄 확인 결과" 20 \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${INSTANCE_NAME2:-?}" "ID" "${NOVA1_INSTANCE2_ID:-?}" \
      "Backup schedule" "${backup_hour}시 ${backup_minute}분 (ACTIVE 확인 후 +5분, 재설정)" \
      "Result" "백업 스케줄을 재설정했습니다."
    export NOVA1_INSTANCE2_BACKUP_SCHEDULE_READY=1
    return 0
  }

  # 11. INT-CON-015 · INT-CON-018 — 인스턴스 목록 조회 (최근 10개 추출)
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
      cb_step_fail_validate_here \
        "Message" "인스턴스 목록이 비어 있습니다." \
        "Note" "total_count: $total_count" \
        "Action" "프로젝트 ID 및 생성 단계 성공 여부를 확인하세요."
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
      printf '   [%02d] %-*s | %s\n' "$index" "$_nm_max" "$_disp" "$instance_status"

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
      "Message" "최근 10개 목록에서 생성한 인스턴스 확인 실패" \
      "Note" "DHCP: $dhcp_found_text | STATIC: $static_found_text | 표시 수: $count" \
      "Action" "생성 단계 및 프로젝트/목록 API 응답을 확인하세요."
    return 1
  }

  # 12. INT-CON-019 — 웹콘솔 접근 동작 확인
  create_remote_console() {
    local instance_status
    _cb_step_fetch_server_status "$NOVA1_INSTANCE1_ID"
    instance_status="${_CB_STEP_POLL_STATUS:-}"

    echo "⏳ 인스턴스 상태 확인"
    local _d_rc_n="${INSTANCE_NAME1:-?}" _d_rc_s="${instance_status:-}"
    [[ -z "$_d_rc_s" ]] && _d_rc_s="-"
    printf '   %-7s : %s\n' "Name" "$_d_rc_n"
    printf '   %-7s : %s\n' "Status" "$_d_rc_s"
    echo ""

    if [[ "$instance_status" != "ACTIVE" ]]; then
      _cb_nova_fail_reason "웹 콘솔 생성 불가" "인스턴스가 ACTIVE 상태가 아닙니다." \
        "Note" "현재 Status: ${instance_status:-?}" \
        "Action" "인스턴스 ACTIVE 확인 단계를 먼저 완료하세요."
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

  # 13. INT-CON-020 — 인스턴스 사양 변경 (Instance 1을 마이그레이션 플레이버로 변경)
  resize_instance1() {
    if [[ -z "$MIG_FLAVOR_ID" ]]; then
      _cb_nova_fail_missing_prereq \
        "마이그레이션 플레이버 ID(MIG_FLAVOR_ID) 없음" \
        "cb_create_preconditions.sh를 먼저 실행하세요."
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

    if cb_step_rc_ok "$return_code"; then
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

  # 14. INT-CON-020 — 사양 변경 후 상태 확인 (ACTIVE·VERIFY_RESIZE·ERROR)
  check_instance1_resize_status() {
    unset CB_STEP_SERVER_POLL_UI CB_STEP_SERVER_POLL_TITLE CB_STEP_SERVER_POLL_PASS_NOTE \
      CB_STEP_SERVER_POLL_FAIL_MSG CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
    export CB_STEP_POLL_OUTCOME=pass
    export CB_STEP_POLL_INDENT=0
    export CB_STEP_POLL_PROGRESS_INDENT=7
    export CB_STEP_POLL_BREAK_STATUSES="ACTIVE VERIFY_RESIZE ERROR"
    export CB_STEP_POLL_PASS_STATUSES="ACTIVE VERIFY_RESIZE"
    export CB_STEP_SERVER_POLL_FAIL_ON_ERROR=0
    unset CB_STEP_SERVER_POLL_BREAK_ON_ERROR 2>/dev/null || true
    cb_step_poll_server_until_status "$NOVA1_INSTANCE1_ID" ACTIVE "${INSTANCE_NAME1:-}" "${TIMEOUT_VM_RESIZE:-2000}" "$(_cb_poll_interval_sec)" \
      "인스턴스 ID 없음"
  }

  # 15. INT-CON-020 — RESIZE 후 ACTIVE 확인
  wait_instance1_resize_to_active() {
    cb_confirm_server_active \
      "$NOVA1_INSTANCE1_ID" \
      "${INSTANCE_NAME1:-}" \
      "NOVA1_INSTANCE1_ID" \
      "인스턴스 1 RESIZE 후 ACTIVE 상태 확인" \
      "${TIMEOUT_VM_RESIZE:-2000}"
  }

  # 추가 STATIC 포트가 대상 인스턴스에 연결될 때까지 상세 GET으로 확인.
  _cb_nova_wait_port_attached() {
    local port_id="$1" server_id="$2" max_sec="${3:-${TIMEOUT_DEFAULT:-300}}"
    local interval attempts i elapsed=0 rem resp http auth_status auth_code
    local actual_port_id device_id device_owner ip_address force

    interval="$(_cb_poll_interval_sec)"
    attempts="$(_cb_timeout_to_poll_attempts "$max_sec" "$interval")"
    export CB_STEP_POLL_PROGRESS_INDENT=7
    _cb_step_poll_print_header 0 "인스턴스 네트워크 연결 확인" "$max_sec" "$interval" "${INSTANCE_NAME1:-}"
    cb_step_poll_progress_init "$max_sec"

    CB_NOVA_ATTACH_DEVICE_ID=""
    CB_NOVA_ATTACH_DEVICE_OWNER=""
    CB_NOVA_ATTACH_IP=""

    for ((i = 1; i <= attempts; i++)); do
      force=0
      while true; do
        _cb_step_poll_maybe_sync_curl_auth "$force" || true
        resp=""
        export CB_STEP_SERVER_POLL_QUIET=1
        cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -X GET "$DOMAIN/network/ports/$port_id" || true
        unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
        http="${SAFE_CURL_HTTP_CODE:-?}"
        auth_status=$(safe_jq '.data.status // .status // .returnMessage // .data.message // empty' "$resp")
        auth_code=$(safe_jq '.returnCode // empty' "$resp")
        if ((force == 0)) && { \
             [[ "$http" == "401" || "$http" == "403" ]] || \
             { [[ -n "$auth_status" && "$auth_status" != "null" ]] && \
               _cb_step_poll_status_needs_auth_retry "$auth_status"; } || \
             { [[ -n "$auth_code" && "$auth_code" != "null" ]] && \
               _cb_step_poll_status_needs_auth_retry "RC:$auth_code"; }; \
           }; then
          force=1
          continue
        fi
        break
      done

      actual_port_id=$(safe_jq '.data.port.id // .data.id // empty' "$resp")
      device_id=$(safe_jq '.data.port.deviceId // .data.deviceId // empty' "$resp")
      device_owner=$(safe_jq '.data.port.deviceOwner // .data.deviceOwner // empty' "$resp")
      ip_address=$(safe_jq '.data.port.fixedIps[0].ipAddress // .data.fixedIps[0].ipAddress // empty' "$resp")

      CB_NOVA_ATTACH_DEVICE_ID="$device_id"
      CB_NOVA_ATTACH_DEVICE_OWNER="$device_owner"
      CB_NOVA_ATTACH_IP="$ip_address"

      if [[ "$http" == 2* && "$actual_port_id" == "$port_id" && \
            "$device_id" == "$server_id" && "$device_owner" == compute:* ]]; then
        _cb_step_emit_poll_target_reached "ATTACHED" "$elapsed"
        unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
        return 0
      fi

      rem=$((max_sec - elapsed)); ((rem < 0)) && rem=0
      cb_step_poll_progress_maybe_emit "$rem" "waiting" "$elapsed"
      if ((i < attempts)); then
        cb_step_poll_sleep_or_skip "$interval" || {
          unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
          return 130
        }
        elapsed=$((elapsed + interval))
      fi
    done

    unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
    return 1
  }

  # 16. INT-CON-022 — 인스턴스 1에 네트워크 추가 (추가 STATIC 포트 연결)
  attach_network_to_instance1() {
    if [[ -z "$ADDITIONAL_PORT_ID" ]]; then
      _cb_nova_fail_missing_prereq \
        "추가 STATIC 포트 ID(ADDITIONAL_PORT_ID) 없음" \
        "cb_create_preconditions.sh를 먼저 실행하세요."
      return 1
    fi

    local resp request_http request_code request_msg request_ok=0 verify_rc
    if cb_step_safe_curl_into resp "인스턴스 1에 네트워크 추가" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID/os-interface" -d '{
      "interfaceAttachment": {
        "portId": "'"$ADDITIONAL_PORT_ID"'"
      }
    }'; then
      request_ok=1
    fi
    request_http="${SAFE_CURL_HTTP_CODE:-?}"
    request_code=$(safe_jq '.returnCode // empty' "$resp")
    request_msg=$(safe_jq '.message // .data.message // .returnMessage // empty' "$resp")
    if [[ "$request_ok" == "1" ]] && ! cb_step_rc_ok "$request_code"; then
      request_ok=0
    fi

    _cb_nova_wait_port_attached "$ADDITIONAL_PORT_ID" "$NOVA1_INSTANCE1_ID" "${TIMEOUT_DEFAULT:-300}"
    verify_rc=$?
    if [[ "$verify_rc" == "0" ]]; then
      local http_display="$request_http"
      if [[ "$request_ok" != "1" ]]; then
        http_display="${request_http} (사후 연결 확인)"
      fi
      local -a result_pairs=(
        "HTTP" "$http_display"
        "returnCode" "${request_code:-200}"
        "Name" "${INSTANCE_NAME1:-}"
        "ID" "${NOVA1_INSTANCE1_ID:-}"
        "Port ID" "${ADDITIONAL_PORT_ID:-}"
        "IP" "${CB_NOVA_ATTACH_IP:-}"
      )
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "${result_pairs[@]}"
      return 0
    fi

    if [[ "$verify_rc" == "130" ]]; then
      return 1
    fi
    if [[ "$request_ok" == "1" ]]; then
      cb_step_fail_validate_here \
        "Message" "네트워크 추가 응답은 성공했지만 포트 연결이 확인되지 않았습니다." \
        "Port ID" "$ADDITIONAL_PORT_ID" \
        "Expected deviceId" "$NOVA1_INSTANCE1_ID" \
        "Actual deviceId" "${CB_NOVA_ATTACH_DEVICE_ID:-—}" \
        "Device owner" "${CB_NOVA_ATTACH_DEVICE_OWNER:-—}"
      return 1
    fi
    cb_step_fail_reason_here "네트워크 연결 요청 실패 및 사후 확인 실패" \
      "HTTP" "$request_http" \
      "returnCode" "${request_code:-?}" \
      "Message" "${request_msg:-COMMON_BAD_REQUEST}" \
      "PortID" "$ADDITIONAL_PORT_ID" \
      "ExpectedDeviceId" "$NOVA1_INSTANCE1_ID" \
      "ActualDeviceId" "${CB_NOVA_ATTACH_DEVICE_ID:-—}"
    return 1
  }

  # 17. INT-CON-023 — 인스턴스 1 스냅샷 생성
  create_instance1_snapshot() {
    local resp
    cb_step_safe_curl_into resp "인스턴스 1 스냅샷 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/snapshots" -d '{
      "snapshot": {
        "name": "'"$INSTANCE_SNAPSHOT_NAME"'"
      },
      "serverId": "'"$NOVA1_INSTANCE1_ID"'",
      "projectId": "'"$PROJECT_ID"'"
    }' || { cb_step_fail_after_safe_curl "$resp"; return 1; }

    local return_code msg snapshot_id
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    snapshot_id=$(safe_jq '.data.imageId' "$resp")

    if cb_step_rc_ok "$return_code"; then
      SNAPSHOT_ID="$snapshot_id"
      _cb_nova_append_ids_exports SNAPSHOT_ID INSTANCE_SNAPSHOT_NAME
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Name" "$INSTANCE_SNAPSHOT_NAME" "Image ID" "${snapshot_id:-?}" "Server ID" "${NOVA1_INSTANCE1_ID:-?}"
      return 0
    fi
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  }

  # 18. INT-CON-023 — 인스턴스 스냅샷(이미지) ACTIVE 대기 (try_step 제목·TC는 AVAILABLE)
  wait_snapshot_available() {
    if [[ -z "$SNAPSHOT_ID" ]]; then
      _cb_nova_fail_missing_prereq \
        "스냅샷 ID(SNAPSHOT_ID) 없음" \
        "스냅샷 생성 단계를 먼저 실행하세요."
      return 1
    fi

    local stage_label="인스턴스 스냅샷 ACTIVE 대기"

    cb_step_poll_resource \
      --fetch _cb_step_fetch_image_status --id "$SNAPSHOT_ID" --name "${INSTANCE_SNAPSHOT_NAME:-}" \
      --want active --reached-label ACTIVE --error-list "error killed" \
      --title "$stage_label" --max "${TIMEOUT_IMAGE_ACTIVE:-1800}"
    case $? in
      0)
        cb_step_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}"
        return 0 ;;
      130) return 1 ;;
      1)
        _cb_nova_fail_poll_error "$stage_label" "${CB_STEP_POLL_LAST_STATUS:-?}"
        return 1 ;;
      *)
        _cb_nova_fail_poll_timeout "$stage_label" "${CB_STEP_POLL_LAST_STATUS:-?}" \
          "Action" "Glance 이미지 변환 상태 및 스냅샷 생성 단계를 확인하세요."
        return 1 ;;
    esac
  }

  # 19. INT-CON-023 — 스냅샷으로부터 인스턴스 생성
  create_instance_from_snapshot() {
    if [[ -z "$SNAPSHOT_ID" ]]; then
      _cb_nova_fail_missing_prereq \
        "스냅샷 ID(SNAPSHOT_ID) 없음" \
        "스냅샷 생성 단계를 먼저 실행하세요."
      return 1
    fi

    local resp
    cb_step_safe_curl_into resp "스냅샷으로부터 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        '"$(_cb_nova_az_json_pair)"'
        "name": "'"$SNAP_INSTANCE_NAME"'",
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
            "uuid": "'"$SNAPSHOT_ID"'",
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

    local server_name
    server_name=$(safe_jq '.data.server.name // empty' "$resp")
    [[ -n "$server_name" && "$server_name" != "null" ]] && SNAP_INSTANCE_NAME="$server_name"
    _cb_nova_finalize_instance_create "Snapshot Instance" NOVA1_SNAP_INSTANCE_ID SNAP_INSTANCE_NAME "" "$resp" \
      "Snapshot Name" "${INSTANCE_SNAPSHOT_NAME:-?}"
  }

  # 20. INT-CON-021 — 무중단 인스턴스 설정 (ON)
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

    if cb_step_rc_ok "$return_code"; then
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Name" "${INSTANCE_NAME3:-}" "ID" "${NOVA1_INSTANCE3_ID:-}" \
        "Max CPU" "12" "Max Memory" "16384 MB" "Host" "${INSTANCE3_HOST_NAME:-?}"
      return 0
    fi
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  }

  # 무중단 resize POST 공통 처리
  _nonstop_resize_instance3() {
    local curl_label="$1"
    local flavor_ref="$2"
    local flavor_disp="${3:-$2}"
    local cpu_json="$4"
    local mem_json="$5"
    local cpu_disp="$6"
    local mem_disp="$7"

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

    if cb_step_rc_ok "$return_code"; then
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Name" "${INSTANCE_NAME3:-}" "ID" "${NOVA1_INSTANCE3_ID:-}" \
        "Flavor" "$flavor_disp" "Non-stop Resize" "true" \
        "vCPU" "$cpu_disp" "Memory" "$mem_disp" \
        "Host" "${INSTANCE3_HOST_NAME:-?}"
      return 0
    fi
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  }

  # 21. INT-CON-021 — 무중단 인스턴스 변경 1차 (마이그레이션 플레이버로 증가)
  nonstop_resize_instance3_to_migration() {
    if [[ -z "$MIG_FLAVOR_ID" ]]; then
      _cb_nova_fail_missing_prereq \
        "마이그레이션 플레이버 ID(MIG_FLAVOR_ID) 없음" \
        "cb_create_preconditions.sh를 먼저 실행하세요."
      return 1
    fi
    local _flavor_disp="${MIG_FLAVOR_NAME:-}"
    [[ -z "$_flavor_disp" || "$_flavor_disp" == "null" ]] && _flavor_disp="$MIG_FLAVOR_ID"
    _nonstop_resize_instance3 \
      "무중단 인스턴스 변경 1차 (마이그레이션 플레이버)" \
      "$MIG_FLAVOR_ID" "$_flavor_disp" \
      "12" "12288" "12 (증가)" "12288 MB (증가)"
  }

  # 22. INT-CON-021 — 무중단 인스턴스 변경 2차 (무중단 플레이버로 감소)
  nonstop_resize_instance3_to_nonstop() {
    if [[ -z "$NONSTOP_FLAVOR_ID" ]]; then
      _cb_nova_fail_missing_prereq \
        "무중단 플레이버 ID(NONSTOP_FLAVOR_ID) 없음" \
        "cb_create_preconditions.sh를 먼저 실행하세요."
      return 1
    fi
    local _flavor_disp="${NONSTOP_FLAVOR_NAME:-}"
    [[ -z "$_flavor_disp" || "$_flavor_disp" == "null" ]] && _flavor_disp="$NONSTOP_FLAVOR_ID"
    _nonstop_resize_instance3 \
      "무중단 인스턴스 변경 2차 (무중단 플레이버)" \
      "$NONSTOP_FLAVOR_ID" "$_flavor_disp" \
      "8" "8192" "8 (감소)" "8192 MB (감소)"
  }

  # 23. INT-CON-023 — 인스턴스 스냅샷 생성 후 자동 생성된 볼륨 스냅샷 조회
  find_latest_volume_snapshot() {
    local resp
    cb_step_safe_curl_into resp "가장 최근 볼륨 스냅샷 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots" || { cb_step_fail_after_safe_curl "$resp"; return 1; }
    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    if ! _cb_nova_fail_unless_get_rc_200 "$return_code" "$msg"; then
      return 1
    fi

    if [[ -z "$INSTANCE1_VOLUME_ID" || "$INSTANCE1_VOLUME_ID" == "null" ]]; then
      _cb_nova_fail_missing_prereq \
        "Instance 1 볼륨 ID 없음" \
        "Instance 1 상세조회 단계를 먼저 실행하세요."
      return 1
    fi

    local latest_snapshot
    _cb_nova_emit_query_conditions "Instance" "${INSTANCE_NAME1:-?}" "Source Volume ID" "$INSTANCE1_VOLUME_ID"

    latest_snapshot=$(_cb_nova_pick_latest_volume_snapshot "$resp" "$INSTANCE1_VOLUME_ID" "$NOVA_JQ_VOL_SNAP_FOR_INST1_PREFIX")

    if [[ -n "$latest_snapshot" && "$latest_snapshot" != "null" ]]; then
      INSTANCE_VOLUME_SNAPSHOT_ID=$(safe_jq '.id' "$latest_snapshot")
      local snapshot_name=$(safe_jq '.name' "$latest_snapshot")
      local snapshot_status=$(safe_jq '.status' "$latest_snapshot")
      INSTANCE_VOLUME_SNAPSHOT_SOURCE_ID=$(safe_jq '.volumeId' "$latest_snapshot")
      INSTANCE_VOLUME_SNAPSHOT_NAME="$snapshot_name"
      INSTANCE_VOLUME_SNAPSHOT_SOURCE_NAME="${INSTANCE_NAME1:-}"
      local snapshot_size=$(safe_jq '.size' "$latest_snapshot")
      local created_at=$(safe_jq '.createdAt' "$latest_snapshot")

      _cb_nova_emit_snapshot_probe_block "🔍 Volume Snapshot" \
        "$INSTANCE_VOLUME_SNAPSHOT_ID" "$snapshot_name" "$created_at"

      _cb_nova_append_ids_exports INSTANCE_VOLUME_SNAPSHOT_ID INSTANCE_VOLUME_SNAPSHOT_SOURCE_ID \
        INSTANCE_VOLUME_SNAPSHOT_NAME INSTANCE_VOLUME_SNAPSHOT_SOURCE_NAME
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Status" "${snapshot_status:-?}" \
        "Size" "${snapshot_size:-?} GB"
      return 0
    fi

    INSTANCE_VOLUME_SNAPSHOT_ID=""
    INSTANCE_VOLUME_SNAPSHOT_SOURCE_ID=""
    _cb_nova_emit_snapshot_probe_block "🔍 Volume Snapshot" "" "" ""
    _cb_nova_fail_reason "볼륨 스냅샷 확인 실패" \
      "Instance 1 볼륨에 대한 스냅샷을 찾을 수 없습니다." \
      "Note" "Volume Snapshot: not found" \
      "Action" "인스턴스 스냅샷 생성 여부 및 볼륨 스냅샷 동기화 상태를 확인하세요."
    return 1
  }

  # 24. INT-CON-027 — 호스트 개수 조회
  get_compute_hosts_count() {
    local resp return_code msg hosts_count=0
    local is_az_mode=0 az_disp=""

    if [[ -n "${AVAILABILITY_ZONE:-}" && "${AVAILABILITY_ZONE}" != "null" ]]; then
      is_az_mode=1
      az_disp="$AVAILABILITY_ZONE"
      local list_url="${DOMAIN%/}/compute/availability-zones?projectId=${PROJECT_ID}"
      cb_step_safe_curl_into resp "AZ($az_disp) 호스트 개수 조회" \
        "${CURL_OPTS[@]}" -X GET "$list_url" || {
        cb_step_fail_after_safe_curl "$resp"
        return 1
      }
      return_code=$(safe_jq '.returnCode // empty' "$resp")
    else
      cb_step_safe_curl_into resp "전체 호스트 개수 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/hypervisors/compute-hosts" || { cb_step_fail_after_safe_curl "$resp"; return 1; }
      return_code=$(safe_jq '.returnCode // empty' "$resp")
    fi

    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if ! _cb_nova_fail_unless_get_rc_200 "$return_code" "$msg"; then
      return 1
    fi

    local parsed_hosts=""
    if [[ $is_az_mode -eq 1 ]]; then
      parsed_hosts=$(echo "$resp" | $JQ_CMD -r '
        (.data // .availabilityZoneInfo // .) | .[]?
        | select(.zoneName == "'"$az_disp"'")
        | .hosts | to_entries[]?
        | select(.value.novaCompute != null and (.value.novaCompute.available == true or .value.novaCompute.active == true))
        | .key
      ' 2>/dev/null | grep -v '^$' || true)

      if [[ -n "$parsed_hosts" ]]; then
        hosts_count=$(echo "$parsed_hosts" | wc -l | tr -d ' ')
      else
        hosts_count=0
      fi
    else
      hosts_count=$($JQ_CMD -r '.data | length' <<<"$resp" 2>/dev/null || echo "0")
    fi

    [[ "$hosts_count" =~ ^[0-9]+$ ]] || hosts_count=0

    HOSTS_COUNT="$hosts_count"
    local kv_az_label="Total"
    [[ $is_az_mode -eq 1 ]] && kv_az_label="AZ ($az_disp)"

    _cb_step_emit_kv_block "📄 확인 결과" 20 \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
      "Scope" "$kv_az_label" \
      "Count" "$hosts_count"

    if (( hosts_count > 0 )); then
      echo ""
      echo "   Hosts ($kv_az_label)"
      if [[ $is_az_mode -eq 1 ]]; then
        echo "$parsed_hosts" | sed 's/^/   - /'
      else
        if ! $JQ_CMD -r '
          .data[]? |
          "   - " + ((.hostname // .host_name // .host // "?") | tostring) +
          " (" + ((.id // .host_id // "?") | tostring) + ")"
        ' <<<"$resp" 2>/dev/null; then
          echo "   (list parse failed)"
        fi
      fi
    fi
    cb_step_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}"
    return 0
  }

  # 25. INT-CON-027 — 배치 그룹 생성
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

    if cb_step_rc_ok "$return_code"; then
      BATCH_GROUP_ID="$server_group_id"
      BATCH_GROUP_NAME="$server_group_name"
      export BATCH_GROUP_ID BATCH_GROUP_NAME
      _cb_nova_append_ids_exports BATCH_GROUP_ID BATCH_GROUP_NAME
      cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Name" "${server_group_name:-?}" "ID" "${server_group_id:-?}" "Policy" "${server_group_policy:-?}"
      return 0
    fi

    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$return_code" "$msg"
    return 1
  }

  # 26. INT-CON-027 — 배치 그룹에 인스턴스 생성 및 Anti-affinity 정책 검증
  create_instance_in_batch_group() {
    if [[ -z "$BATCH_GROUP_ID" ]]; then
      _cb_nova_fail_missing_prereq \
        "배치 그룹 ID(BATCH_GROUP_ID) 없음" \
        "배치 그룹 생성 단계를 먼저 실행하세요."
      return 1
    fi

    if [[ -z "$HOSTS_COUNT" || "$HOSTS_COUNT" -eq 0 ]]; then
      cb_step_fail_validate_here \
        "Message" "호스트 개수가 0입니다." \
        "Action" "Compute Host 상태 및 Hypervisor 조회 결과를 확인하세요."
      return 1
    fi

    local instances_to_create=$((HOSTS_COUNT + 1))
    local -a BATCH_INSTANCE_IDS=()
    local -a BATCH_INSTANCE_NAMES=()
    local api_rejected=0
    local total_created=0 active_count=0 error_count=0 unsettled_count=0

    # 성공한 인스턴스 ID·Name을 같은 순서로 ids에 기록 (부분 생성 포함)
    _cb_nova_persist_batch_instances_partial() {
      [[ ${#BATCH_INSTANCE_IDS[@]} -eq 0 ]] && return 0
      local _all_ids _all_names
      _all_ids=$(IFS=','; echo "${BATCH_INSTANCE_IDS[*]}")
      _all_names=$(IFS=','; echo "${BATCH_INSTANCE_NAMES[*]}")
      [[ -z "$_all_ids" || "$_all_ids" == "null" ]] && return 0
      export BATCH_ALL_INSTANCE_IDS="$_all_ids"
      export BATCH_ALL_INSTANCE_NAMES="$_all_names"
      if [[ -n "${IDS_FILE:-}" && -f "$IDS_FILE" ]]; then
        cb_ids_flat_drop_exports "$IDS_FILE" BATCH_ALL_INSTANCE_IDS BATCH_ALL_INSTANCE_NAMES
        printf 'export BATCH_ALL_INSTANCE_IDS=%q\n' "$_all_ids" >> "$IDS_FILE"
        printf 'export BATCH_ALL_INSTANCE_NAMES=%q\n' "$_all_names" >> "$IDS_FILE"
      fi
    }

    _cb_nova_emit_batch_verify_result() {
      local heading="${1:-📄 확인 결과}"
      echo "$heading"
      printf '   %-5s : Accepted %s | Rejected %s\n' "API" "$total_created" "$api_rejected"
      printf '   %-5s : ACTIVE %s | ERROR %s | Unsettled %s\n' "State" "$active_count" "$error_count" "$unsettled_count"
    }

    _cb_nova_emit_batch_create_table_header() {
      printf '   %-4s %-30s %-38s %s\n' "#" "Name" "ID" "Request"
    }

    _cb_nova_emit_batch_create_table_row() {
      printf '   %-4s %-30s %-38s %s\n' \
        "$(printf '%02d' "$1")" "${2:--}" "${3:--}" "${4:-?}"
    }

    _cb_nova_batch_wait_settled() {
      local label="$1" ids_csv="$2"
      [[ -z "$ids_csv" ]] && return 1
      cb_wait_resources_settled \
        "$label" \
        "$ids_csv" \
        "$DOMAIN/compute/servers/%s" \
        ".data.server.status" \
        "ACTIVE" \
        "ERROR" \
        "${TIMEOUT_VM_BATCH_ACTIVE:-600}" \
        "$(_cb_poll_interval_sec)"
    }

    _cb_nova_batch_refresh_unsettled() {
      unsettled_count=$((total_created - active_count - error_count))
      [[ $unsettled_count -lt 0 ]] && unsettled_count=0
    }

    _cb_nova_create_one_batch_instance() {
      local idx="$1" total_disp="$2"
      local resp return_code server_id

      BATCH_INSTANCE_NAME="${BATCH_INSTANCE_NAME_PREFIX}-$idx"

      if ! TOKEN_QUIET=1 CB_COMMON_QUIET=1 cb_ensure_token_and_curl_opts ensure_valid_token; then
        _cb_nova_persist_batch_instances_partial
        _cb_nova_emit_batch_create_table_row "$idx" "$BATCH_INSTANCE_NAME" "-" "TOKEN"
        _cb_nova_fail_reason "토큰 확인 실패" \
          "[$idx/$total_disp] $BATCH_INSTANCE_NAME — ensure_valid_token 실패" \
          "Action" "인증 설정과 토큰 상태를 확인하세요."
        return 1
      fi

      cb_step_safe_curl_into resp "[$idx/$total_disp] 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
        "server": {
          '"$(_cb_nova_az_json_pair)"'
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
          "userData": "",
          "osDcfDiskConfig": "AUTO",
          "configDrive": false,
          "tags": []
        },
        "projectId": "'"$PROJECT_ID"'",
        "osSchedulerHints": {
          "group": "'"$BATCH_GROUP_ID"'"
        }
      }' || {
        api_rejected=$((api_rejected + 1))
        _cb_nova_emit_batch_create_table_row "$idx" "$BATCH_INSTANCE_NAME" "-" "HTTP ${SAFE_CURL_HTTP_CODE:-?}"
        _cb_nova_persist_batch_instances_partial
        return 0
      }

      return_code=$(safe_jq '.returnCode // empty' "$resp")
      server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")

      if cb_step_rc_ok "$return_code" && [[ -n "$server_id" && "$server_id" != "null" ]]; then
        BATCH_INSTANCE_IDS+=("$server_id")
        BATCH_INSTANCE_NAMES+=("$BATCH_INSTANCE_NAME")
        _cb_nova_emit_batch_create_table_row "$idx" "$BATCH_INSTANCE_NAME" "$server_id" "OK"
        _cb_nova_persist_batch_instances_partial
      else
        api_rejected=$((api_rejected + 1))
        _cb_nova_emit_batch_create_table_row "$idx" "$BATCH_INSTANCE_NAME" "-" "RC:${return_code:-?}"
      fi
      return 0
    }

    _cb_step_emit_kv_block "📄 생성 정보" 20 \
      "Host Count" "$HOSTS_COUNT" \
      "Instance Count" "$instances_to_create (Host Count + 1)" \
      "Batch Group" "${BATCH_GROUP_NAME:-?}"
    echo ""

    # Phase 1: 호스트 N대 채우기
    echo "▸ Anti-affinity 인스턴스 생성 (호스트 ${HOSTS_COUNT}대 기준)"
    local i _stagger="${TIMEOUT_VM_BATCH_STAGGER:-10}"
    printf '   %-*s : %s\n' 20 "생성 간격" "${_stagger}초"
    echo ""
    _cb_nova_emit_batch_create_table_header
    for i in $(seq 1 "$HOSTS_COUNT"); do
      if ! _cb_nova_create_one_batch_instance "$i" "$HOSTS_COUNT"; then
        return 1
      fi
      if [[ "$i" -lt "$HOSTS_COUNT" && "$_stagger" -gt 0 ]]; then
        sleep "$_stagger"
      fi
    done
    echo ""

    total_created=${#BATCH_INSTANCE_IDS[@]}
    if [[ $total_created -gt 0 ]]; then
      _cb_nova_batch_wait_settled "인스턴스" "$(IFS=','; echo "${BATCH_INSTANCE_IDS[*]}")"
      active_count="${CB_WAIT_SUCCESS_COUNT:-0}"
      error_count="${CB_WAIT_FAILURE_COUNT:-0}"
    fi
    _cb_nova_batch_refresh_unsettled
    _cb_nova_emit_batch_verify_result "📄 1차 확인 결과"
    echo ""

    local phase1_created=$total_created
    local phase1_active=$active_count
    local phase1_error=$error_count

    # Phase 2: 초과 1대 생성 후 차단 검증
    echo "▸ Anti-affinity 초과 인스턴스 생성 (${instances_to_create}번째)"
    echo ""
    _cb_nova_emit_batch_create_table_header
    if ! _cb_nova_create_one_batch_instance "$instances_to_create" "$instances_to_create"; then
      return 1
    fi
    echo ""

    total_created=${#BATCH_INSTANCE_IDS[@]}
    if [[ $total_created -gt $phase1_created ]]; then
      _cb_nova_batch_wait_settled "초과 인스턴스" "${BATCH_INSTANCE_IDS[$((total_created - 1))]}"
      active_count=$((phase1_active + ${CB_WAIT_SUCCESS_COUNT:-0}))
      error_count=$((phase1_error + ${CB_WAIT_FAILURE_COUNT:-0}))
    else
      active_count=$phase1_active
      error_count=$phase1_error
    fi
    _cb_nova_batch_refresh_unsettled

    if [[ $total_created -eq $instances_to_create && $api_rejected -eq 0 && \
          $active_count -eq $HOSTS_COUNT && $error_count -eq 1 && \
          $unsettled_count -eq 0 ]]; then
      _cb_nova_emit_batch_verify_result "📄 최종 확인 결과"
      cb_step_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}"
      return 0
    fi

    _cb_nova_emit_batch_verify_result "📄 최종 확인 결과"
    cb_step_fail_validate_here \
      "Message" "Anti-affinity 초과 인스턴스 검증 실패 (기대 Accepted: ${instances_to_create} / Rejected: 0 / ACTIVE: ${HOSTS_COUNT} / ERROR: 1 / Unsettled: 0, 실제 Accepted: ${total_created} / Rejected: ${api_rejected} / ACTIVE: ${active_count} / ERROR: ${error_count} / Unsettled: ${unsettled_count})" \
      "Action" "Anti-affinity 정책과 Compute Host 구성을 확인하세요."
    return 1
  }

  # 27. INT-CON-029 — 인스턴스 제어 (Soft/Hard/Shutdown) 테스트 메인 함수
  test_instance_control() {
    cb_ensure_token_and_curl_opts ensure_valid_token || return 1

    if [[ -z "$NOVA1_INSTANCE1_ID" || "$NOVA1_INSTANCE1_ID" == "null" ]]; then
      _cb_nova_fail_missing_prereq \
        "NOVA1_INSTANCE1_ID 미설정" \
        "인스턴스 생성 단계를 먼저 실행하세요."
      return 1
    fi

    local resp control_total=0 control_success=0 control_fail=0
    local -a control_failed_steps=()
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
    printf '   %-*s : %s\n' "$_w" "Status" "${current_status:-?}"
    echo ""

    if [[ "$current_status" != "ACTIVE" ]]; then
      cb_step_fail_validate_here \
        "Message" "제어 테스트 전제 불충족 — 인스턴스가 ACTIVE가 아님" \
        "Action" "인스턴스 ACTIVE 확인 후 다시 실행하세요."
      return 1
    fi

    # Soft/Hard/Shutdown 서브스텝 성공·실패 집계
    _cb_nova_record_control_step() {
      local step_name="$1"
      shift
      if "$@"; then
        ((control_success++))
      else
        ((control_fail++))
        control_failed_steps+=("$step_name")
      fi
    }

    echo "• [1/3] Soft Reboot"
    ((control_total++))
    _cb_nova_record_control_step "Soft Reboot" \
      _nova_reboot_soft_or_hard "$NOVA1_INSTANCE1_ID" "SOFT" "soft"

    echo ""
    echo "• [2/3] Hard Reboot"
    ((control_total++))
    _cb_nova_record_control_step "Hard Reboot" \
      _nova_reboot_soft_or_hard "$NOVA1_INSTANCE1_ID" "HARD" "hard"

    echo ""
    echo "• [3/3] Shutdown"
    ((control_total++))
    _cb_nova_record_control_step "Shutdown" _shutdown_instance "$NOVA1_INSTANCE1_ID"

    if (( control_fail > 0 )); then
      local _failed_list
      _failed_list=$(IFS=', '; echo "${control_failed_steps[*]}")
      cb_step_fail_validate_here \
        "Message" "일부 제어 동작 검증에 실패했습니다." \
        "Note" "Total: ${control_total} | Success: ${control_success} | Failed: ${_failed_list:-?}" \
        "Action" "실패한 제어 동작의 수행 로그와 인스턴스 상태를 확인하세요."
      return 1
    fi

    cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "Soft Reboot" "OK" \
      "Hard Reboot" "OK" \
      "Shutdown" "OK" \
      "Result" "모든 제어 작업이 정상 완료되었습니다."
    return 0
  }

  # 28. INT-CON-018 — Instance 2의 백업 스케줄 스냅샷 조회
  find_backup_snapshot_for_instance2() {
    if [[ -z "$NOVA1_INSTANCE2_ID" || "$NOVA1_INSTANCE2_ID" == "null" ]]; then
      _cb_nova_fail_missing_prereq \
        "Instance 2 ID(NOVA1_INSTANCE2_ID) 없음" \
        "4번(인스턴스 생성) 단계 실패 여부를 확인하세요."
      return 1
    fi
    if [[ "${NOVA1_INSTANCE2_BACKUP_SCHEDULE_READY:-}" != "1" ]]; then
      _cb_nova_fail_reason "백업 스케줄 스냅샷 확인 불가" \
        "백업 스케줄 재설정 단계가 완료되지 않았습니다." \
        "Note" "Instance Snapshot: not found | Volume Snapshot: not found" \
        "Action" "enable_instance2_backup_schedule 단계 및 Instance 2 상태(ERROR 등)를 확인하세요."
      return 1
    fi

    local resp return_code msg instance_http
    cb_step_safe_curl_into resp "Instance 2 백업 스케줄 스냅샷 조회" \
      "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/snapshots?serverId=$NOVA1_INSTANCE2_ID" \
      || { cb_step_fail_after_safe_curl "$resp"; return 1; }
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if ! _cb_nova_fail_unless_get_rc_200 "$return_code" "$msg"; then
      return 1
    fi
    instance_http="${SAFE_CURL_HTTP_CODE:-?}"

    local instance_created_at="${INSTANCE2_CREATED_AT:-}"
    [[ -z "$instance_created_at" || "$instance_created_at" == "null" ]] && instance_created_at=""

    if [[ -z "$INSTANCE2_VOLUME_ID" || "$INSTANCE2_VOLUME_ID" == "null" ]]; then
      local instance2_resp
      cb_step_safe_curl_into instance2_resp "Instance 2 상세조회 (볼륨 ID 확인)" \
        "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE2_ID" \
        || { cb_step_fail_after_safe_curl "$instance2_resp"; return 1; }
      INSTANCE2_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$instance2_resp")
    fi

    if [[ -z "$INSTANCE2_VOLUME_ID" || "$INSTANCE2_VOLUME_ID" == "null" ]]; then
      _cb_nova_fail_missing_prereq \
        "Instance 2 볼륨 ID 없음" \
        "Instance 2 상세조회 단계를 확인하세요."
      return 1
    fi

    _cb_nova_emit_query_conditions \
      "Instance Name" "${INSTANCE_NAME2:-$NOVA1_INSTANCE2_ID}" \
      "Source Volume ID" "${INSTANCE2_VOLUME_ID:-?}"

    local volume_resp volume_return_code volume_msg
    cb_step_safe_curl_into volume_resp "Instance 2 백업 스케줄 볼륨 스냅샷 조회" \
      "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots" \
      || { cb_step_fail_after_safe_curl "$volume_resp"; return 1; }
    volume_return_code=$(safe_jq '.returnCode // empty' "$volume_resp")
    volume_msg=$(safe_jq '.message // .data.message // empty' "$volume_resp")
    if ! _cb_nova_fail_unless_get_rc_200 "$volume_return_code" "$volume_msg"; then
      return 1
    fi

    local latest_snapshot latest_volume_snapshot
    local snapshot_name="" created_at="" volume_snapshot_name="" volume_created_at=""
    local backup_snapshot_id="" backup_volume_snapshot_id="" linked_volume_name=""

    latest_snapshot=$(_cb_nova_pick_latest_instance_snapshot \
      "$resp" "$NOVA1_INSTANCE2_ID" "$instance_created_at" "$NOVA_JQ_STATIC_NAME_PREFIX")
    if [[ -n "$latest_snapshot" && "$latest_snapshot" != "null" ]]; then
      backup_snapshot_id=$(safe_jq '.id' "$latest_snapshot")
      snapshot_name=$(safe_jq '.name' "$latest_snapshot")
      created_at=$(safe_jq '.createdAt' "$latest_snapshot")
      [[ -n "$snapshot_name" && "$snapshot_name" != "null" ]] && \
        linked_volume_name="snapshot for ${snapshot_name}"
    fi
    latest_volume_snapshot=$(_cb_nova_pick_latest_volume_snapshot \
      "$volume_resp" "$INSTANCE2_VOLUME_ID" "" "$linked_volume_name")

    if [[ -n "$latest_volume_snapshot" && "$latest_volume_snapshot" != "null" ]]; then
      backup_volume_snapshot_id=$(safe_jq '.id' "$latest_volume_snapshot")
      volume_snapshot_name=$(safe_jq '.name' "$latest_volume_snapshot")
      volume_created_at=$(safe_jq '.createdAt' "$latest_volume_snapshot")
    fi

    _cb_nova_emit_snapshot_probe_block "🔍 Instance Snapshot" \
      "$backup_snapshot_id" "$snapshot_name" "$created_at"
    _cb_nova_emit_snapshot_probe_block "🔍 Volume Snapshot" \
      "$backup_volume_snapshot_id" "$volume_snapshot_name" "$volume_created_at"

    if [[ -n "$backup_snapshot_id" && "$backup_snapshot_id" != "null" &&
          -n "$backup_volume_snapshot_id" && "$backup_volume_snapshot_id" != "null" ]]; then
      BACKUP_INSTANCE_SNAPSHOT_ID="$backup_snapshot_id"
      BACKUP_INSTANCE_SNAPSHOT_NAME="$snapshot_name"
      BACKUP_VOLUME_SNAPSHOT_ID="$backup_volume_snapshot_id"
      BACKUP_VOLUME_SNAPSHOT_NAME="$volume_snapshot_name"
      _cb_nova_append_ids_exports BACKUP_INSTANCE_SNAPSHOT_ID BACKUP_VOLUME_SNAPSHOT_ID \
        BACKUP_INSTANCE_SNAPSHOT_NAME BACKUP_VOLUME_SNAPSHOT_NAME
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${instance_http:-?}" "returnCode" "$return_code" \
        "Instance Snapshot" "Found" \
        "Volume Snapshot" "Found"
      return 0
    fi

    local _inst_status="not found" _vol_status="not found"
    [[ -n "$backup_snapshot_id" && "$backup_snapshot_id" != "null" ]] && _inst_status="found"
    [[ -n "$backup_volume_snapshot_id" && "$backup_volume_snapshot_id" != "null" ]] && _vol_status="found"
    _cb_nova_fail_reason "백업 스케줄 스냅샷 확인 실패" \
      "예약된 Instance·Volume 스냅샷을 모두 찾지 못했습니다." \
      "Note" "Instance Snapshot: $_inst_status | Volume Snapshot: $_vol_status" \
      "Action" "백업 스케줄 시간 경과 여부 및 스냅샷 API 응답을 확인하세요."
    return 1
  }

  # 시나리오 메인: try_step 순서로 TC 실행
  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Nova 리소스 생성 실행 중 — cb_create_nova.sh"
  ui_divider thick
  echo ""
  # DHCP·STATIC·NONSTOP 생성 요청 일괄 실행
  ui_divider thin --color light_blue
  echo -e "${LIGHT_BLUE:-}${BOLD:-}🚀 [일괄 생성] 가상서버 3종 동시 생성 요청 (POST)${NC:-}"
  echo ""
  ui_divider thin
  export CB_STEP_SKIP_LEADING_DIVIDER=1
  create_all_instances
  ui_divider thin --color light_blue
  echo ""

  # 3대 ACTIVE 일괄 대기 후 인스턴스별 TC 확인
  ui_divider thin --color light_blue
  echo -e "${LIGHT_BLUE:-}${BOLD:-}🚀 [일괄 대기] 가상서버 3종 ACTIVE 상태 확인 (GET)${NC:-}"
  _cb_nova_run_batch_active_wait_once
  if [[ "${_NOVA_BATCH_ACTIVE_WAIT_DONE:-}" == "1" ]]; then
    _cb_nova_emit_active_summary_table
  fi
  export CB_STEP_SKIP_TRY_STEP_HEADER=1 _CB_PASS_BATCH_CONTINUOUS=1
  try_step "INT-CON-014" "인스턴스 1 ACTIVE 확인" wait_instance1_active
  try_step "INT-CON-015 · INT-CON-018" "인스턴스 2 ACTIVE 확인" wait_instance2_active
  try_step "INT-CON-021" "인스턴스 3 ACTIVE 확인" wait_instance3_active
  unset CB_STEP_SKIP_TRY_STEP_HEADER _CB_PASS_BATCH_CONTINUOUS 2>/dev/null || true
  ui_divider thin --color light_blue
  echo ""

  # ACTIVE 인스턴스 3대 상세 조회
  ui_divider thin --color light_blue
  echo -e "${LIGHT_BLUE:-}${BOLD:-}🚀 [상세 조회] ACTIVE 인스턴스 3종 상세 정보 (GET)${NC:-}"
  echo ""
  ui_divider thin
  export CB_STEP_SKIP_LEADING_DIVIDER=1
  export CB_STEP_VERIFY_RESULT_TITLE="📄 확인 결과"
  try_step "INT-CON-014" "인스턴스 1 상세 조회" get_instance1_details
  try_step "INT-CON-015 · INT-CON-018" "인스턴스 2 상세 조회" get_instance2_details
  try_step "INT-CON-021" "인스턴스 3 상세 조회" get_instance3_details
  unset CB_STEP_VERIFY_RESULT_TITLE 2>/dev/null || true
  ui_divider thin --color light_blue
  echo ""

  try_step "INT-CON-015 · INT-CON-018" "인스턴스 2 백업 스케줄 재설정" enable_instance2_backup_schedule
  try_step "INT-CON-015 · INT-CON-018" "인스턴스 목록 조회" get_instance_list
  try_step "INT-CON-019" "웹 콘솔 접근 생성" create_remote_console
  try_step "INT-CON-020" "인스턴스 1 사양 변경 (마이그레이션 flavor)" resize_instance1
  try_step "INT-CON-020" "인스턴스 1 사양 변경 상태 확인" check_instance1_resize_status
  try_step "INT-CON-020" "인스턴스 1 RESIZE 후 ACTIVE 확인" wait_instance1_resize_to_active
  try_step "INT-CON-022" "인스턴스 1에 네트워크 추가" attach_network_to_instance1
  try_step "INT-CON-023" "인스턴스 1 스냅샷 생성" create_instance1_snapshot
  try_step "INT-CON-023" "인스턴스 스냅샷 AVAILABLE 대기" wait_snapshot_available
  try_step "INT-CON-023" "스냅샷으로부터 인스턴스 생성" create_instance_from_snapshot
  try_step "INT-CON-021" "무중단 인스턴스 설정 (ON)" enable_nonstop_instance
  echo -e "${LIGHT_BLUE:-}${BOLD:-}⏳ [안정화 대기] 무중단 인스턴스 설정 반영 (60초)${NC:-}"
  _cb_nova_sleep_done 60
  echo ""
  try_step "INT-CON-021" "무중단 인스턴스 변경 1차 (마이그레이션 flavor로 증가)" nonstop_resize_instance3_to_migration
  echo -e "${LIGHT_BLUE:-}${BOLD:-}⏳ [안정화 대기] 무중단 인스턴스 변경 1차 반영 (60초)${NC:-}"
  _cb_nova_sleep_done 60
  echo ""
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
