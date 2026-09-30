#!/bin/bash
# Contrabass Cinder 리소스 생성 (볼륨·QoS·멀티어태치·스냅샷).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_CONFIG_DIR:-$CB_ROOT/config}/ids/ids.contrabass.env"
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
# shellcheck source=/dev/null
source "$CB_COMMON_DIR/cb_storage_backend.inc.sh"

CB_REPORT_DIR="${AU_RUNTIME_ROOT:-$(cd "$_ROOT/../.." && pwd)}/report/hooks/contrabass"
# shellcheck source=/dev/null
[[ -f "$CB_REPORT_DIR/cb_tc_report_hooks.sh" ]] && source "$CB_REPORT_DIR/cb_tc_report_hooks.sh"

# 스냅샷 목록 GET → _CB_STEP_POLL_STATUS ($() 금지)
_cinder_get_snapshot_status() {
  local snap_id="$1"
  _CB_STEP_POLL_STATUS=""
  [[ -z "$snap_id" || "$snap_id" == "null" ]] && return 0
  _cb_step_fetch_poll_status "$DOMAIN/block-storage/volumes/snapshots" \
    "([(.data | arrays)[]?, (.data | objects | .snapshots // [])[]?] | map(select(.id == \"$snap_id\")) | first // {} | .status // empty)"
}

# 이미지 ACTIVE 도달까지 폴링 (2번째 인자 image_name 선택)
_cinder_poll_image_until_active() {
  cb_step_poll_resource \
    --fetch _cb_step_fetch_image_status --id "$1" --name "${2:-}" \
    --want active --reached-label ACTIVE \
    --error-list "error killed deleted" \
    --title "${CB_TRY_STEP_TITLE:-볼륨 업로드 이미지 ACTIVE 대기}" \
    --max "${TIMEOUT_IMAGE_ACTIVE:-1800}"
  local rc=$?
  _CINDER_LAST_IMAGE_POLL_STATUS="${CB_STEP_POLL_LAST_STATUS:-?}"
  [[ $rc -eq 0 ]] && return 0
  return 1
}

# 스냅샷 available 도달까지 폴링 (2번째 인자 snap_name 선택)
_cinder_poll_snapshot_until_available() {
  cb_step_poll_resource \
    --fetch _cinder_get_snapshot_status --id "$1" --name "${2:-}" \
    --want available \
    --error-list "error error_deleting" \
    --title "${CB_TRY_STEP_TITLE:-볼륨 스냅샷 available 대기}" \
    --max "${TIMEOUT_SNAP_ACTIVE:-600}"
  local rc=$? status="${CB_STEP_POLL_LAST_STATUS:-?}"
  case "$rc" in
    0)
      cb_step_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}"
      return 0 ;;
    130) return 1 ;;
    1)
      cb_step_fail_validate_here \
        "Message" "스냅샷 오류 상태: $status" \
        "Action" "스냅샷 생성 단계 및 볼륨 상태를 확인하세요."
      return 1 ;;
    *)
      cb_step_fail_validate_here \
        "Message" "available 타임아웃 (마지막 상태: ${status}, ${TIMEOUT_SNAP_ACTIVE:-600}초)" \
        "Action" "스냅샷 생성·용량·스토리지 백엔드 상태를 확인하세요."
      return 1 ;;
  esac
}

# Cinder 생성 시나리오 진입점 — 로그 초기화·사전조건 확인 후 TC 순차 실행
create_cinder_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_cinder_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  # 원래 stdout·stderr(fd 3·4) 보관 — FAIL 오류 블록까지 로그에 기록
  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  source "$CB_COMMON_DIR/cb_try_step.inc.sh"
  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin cinder || return $?
  fi

  # 사전조건 ids 로드 및 볼륨 타입 해석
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

  # 같은 세션 재실행 시 이전 일괄 대기 결과(스테일) 재사용 방지
  unset _CINDER_BATCH_ACTIVE_WAIT_DONE CB_WAIT_FINAL_STATUSES \
    CB_WAIT_SUCCESS_COUNT CB_WAIT_FAILURE_COUNT 2>/dev/null || true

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

  # 단계 성공 시 ids.contrabass.env에 증분 기록 (첫 호출에만 헤더)
  local _cb_cinder_ids_header_done=0
  _cb_cinder_append_ids_exports() {
    cb_append_ids_exports_incremental \
      "Cinder 리소스 (단계 성공 시 기록)" \
      _cb_cinder_ids_header_done \
      "$@"
  }

  # 검증 FAIL 출력 — 항상 Message[+Action] 키로 감싸 평문 2인자 오해석 방지
  _cinder_fail_validate() {
    if [[ $# -ge 2 && -n "${2:-}" ]]; then
      cb_step_fail_validate_here "Message" "$1" "Action" "$2"
    else
      cb_step_fail_validate_here "Message" "$1"
    fi
  }

  # ── 내부 헬퍼 ──────────────────────────────────────────────────────────

  # 볼륨 available 대기 후 PASS/FAIL 처리 (3번째 인자 volume_name 선택)
  _cinder_require_volume_available() {
    local vid="$1" err_label="$2" volume_name="${3:-}"
    local interval max_sec rc
    [[ -z "$vid" || "$vid" == "null" ]] && { _cinder_fail_validate "${err_label} 없음"; return 1; }

    interval="$(_cb_poll_interval_sec)"
    max_sec="${TIMEOUT_VOLUME_ACTIVE:-600}"

    rc=0
    cb_step_poll_volume_until_status "$vid" "available" "$max_sec" "$interval" "$volume_name" || rc=$?

    case "$rc" in
      0)
        cb_step_pass_here
        return 0
        ;;
      3)
        cb_step_fail_validate_here \
          "Message" "볼륨 없음 (NOT FOUND)" \
          "ID" "$vid"
        return 1
        ;;
      *)
        if [[ "${CB_STEP_LAST_VOLUME_POLL_STATUS:-}" == error || \
              "${CB_STEP_LAST_VOLUME_POLL_STATUS:-}" == error_deleting ]]; then
          _cinder_fail_validate "볼륨 오류 상태: ${CB_STEP_LAST_VOLUME_POLL_STATUS}"
        else
          _cinder_fail_validate \
            "available 상태 대기 실패 (상태: ${CB_STEP_LAST_VOLUME_POLL_STATUS:-?}, ${max_sec}초 타임아웃)"
        fi
        return 1
        ;;
    esac
  }

  # 이미지 ACTIVE 대기 후 PASS/FAIL 처리 (3번째 인자 image_name 선택)
  _cinder_require_image_active() {
    local image_id="$1" err_label="$2" image_name="${3:-}"
    local timeout="${TIMEOUT_IMAGE_ACTIVE:-1800}"
    [[ -z "$image_id" || "$image_id" == "null" ]] && { _cinder_fail_validate "${err_label} 없음"; return 1; }

    if _cinder_poll_image_until_active "$image_id" "$image_name"; then
      cb_step_pass_here
      return 0
    fi
    if [[ "${_CINDER_LAST_IMAGE_POLL_STATUS:-}" == error || \
          "${_CINDER_LAST_IMAGE_POLL_STATUS:-}" == killed || \
          "${_CINDER_LAST_IMAGE_POLL_STATUS:-}" == deleted ]]; then
      _cinder_fail_validate "이미지 오류 상태: ${_CINDER_LAST_IMAGE_POLL_STATUS}"
    else
      _cinder_fail_validate \
        "이미지 ACTIVE 대기 실패 (상태: ${_CINDER_LAST_IMAGE_POLL_STATUS:-?}, ${timeout}초 타임아웃)"
    fi
    return 1
  }

  # 볼륨을 인스턴스에 연결(POST)하고 in-use 도달까지 대기
  _cinder_post_attach_and_wait_in_use() {
    local vol_id="$1" server_id="$2" curl_label="$3" volume_name="${4:-}"
    local resp rc msg interval max_sec rc_poll=0
    cb_step_safe_curl_into resp "$curl_label" "${CURL_OPTS[@]}" -X POST \
      "$DOMAIN/block-storage/volumes/$vol_id/server/$server_id/action/attach-server" -d '{}' \
      || { cb_step_fail_after_safe_curl "$resp"; return 1; }
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    max_sec="${TIMEOUT_VOLUME_ACTIVE:-600}"
    interval="$(_cb_poll_interval_sec)"

    export CB_STEP_VOLUME_POLL_TITLE="연결 수락 · in-use 대기"
    cb_step_poll_volume_until_status "$vol_id" "in-use" "$max_sec" "$interval" "$volume_name" || rc_poll=$?
    unset CB_STEP_VOLUME_POLL_TITLE 2>/dev/null || true

    case "$rc_poll" in
      0)
        cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
          "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
          "Name" "${volume_name:-}" "ID" "$vol_id"
        return 0
        ;;
      3)
        cb_step_fail_validate_here \
          "Message" "볼륨 없음 (NOT FOUND)" \
          "ID" "$vol_id"
        return 1
        ;;
      *)
        if [[ "${CB_STEP_LAST_VOLUME_POLL_STATUS:-}" == error || \
              "${CB_STEP_LAST_VOLUME_POLL_STATUS:-}" == error_deleting ]]; then
          _cinder_fail_validate "볼륨 오류 상태: ${CB_STEP_LAST_VOLUME_POLL_STATUS}"
        else
          _cinder_fail_validate "in-use 도달 실패 (최종: ${CB_STEP_LAST_VOLUME_POLL_STATUS:-?})"
        fi
        return 1
        ;;
    esac
  }

  _cb_az_json_pair() {
    if [[ -n "${AVAILABILITY_ZONE:-}" && "${AVAILABILITY_ZONE}" != "null" ]]; then
      printf '"availabilityZone": "%s",' "$AVAILABILITY_ZONE"
    fi
  }

  local _CB_CINDER_BACKEND_VALIDATED=0
  _cinder_require_selected_backend() {
    local backend_rc
    [[ -z "${STORAGE_BACKEND_NAME:-}" || "${STORAGE_BACKEND_NAME}" == "null" ]] && return 0
    [[ "$_CB_CINDER_BACKEND_VALIDATED" == "1" ]] && return 0
    cb_storage_backend_exists "$STORAGE_BACKEND_NAME"
    backend_rc=$?
    case "$backend_rc" in
      0)
        _CB_CINDER_BACKEND_VALIDATED=1
        return 0
        ;;
      1)
        cb_step_fail_validate_here \
          "Message" "선택한 스토리지 백엔드가 현재 스토리지 백엔드 목록에 없습니다: $STORAGE_BACKEND_NAME" \
          "Action" "환경 설정에서 현재 존재하는 스토리지 백엔드를 다시 선택하세요."
        ;;
      *)
        cb_step_fail_validate_here \
          "Message" "스토리지 백엔드 목록 조회에 실패했습니다. (HTTP: ${CB_STORAGE_BACKEND_LOOKUP_HTTP:-?})" \
          "Action" "인증 상태와 Volume Type 조회 API를 확인하세요."
        ;;
    esac
    return 1
  }

  _cinder_verify_created_volume_type_backend() {
    local volume_type_id="$1" backend_rc
    [[ -z "${STORAGE_BACKEND_NAME:-}" || "${STORAGE_BACKEND_NAME}" == "null" ]] && return 0
    cb_storage_backend_verify_volume_type "$volume_type_id" "$STORAGE_BACKEND_NAME"
    backend_rc=$?
    case "$backend_rc" in
      0) return 0 ;;
      1)
        cb_step_fail_validate_here \
          "Message" "Volume Type 백엔드 반영 불일치" \
          "Expected" "$STORAGE_BACKEND_NAME" \
          "Actual" "${CB_STORAGE_BACKEND_OBSERVED:-없음}"
        ;;
      *)
        cb_step_fail_validate_here \
          "Message" "생성된 Volume Type의 백엔드 확인에 실패했습니다." \
          "HTTP" "${CB_STORAGE_BACKEND_LOOKUP_HTTP:-?}"
        ;;
    esac
    return 1
  }

  # 이미지 부트 DHCP 인스턴스 생성(POST) (5=configDrive, 6=osSchedulerHints 여부)
  _cinder_post_dhcp_server() {
    local id_var="$1" name_var="$2" req_name="$3" curl_label="$4"
    local config_drive="$5" with_hints="$6" id_fail_msg="$7"
    local -n out_id=$id_var out_name=$name_var
    local resp rc msg server_id server_name hints_json=""

    [[ "$with_hints" == "1" ]] && hints_json=$',
      "osSchedulerHints": {}'

    cb_step_safe_curl_into resp "$curl_label" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        '"$(_cb_az_json_pair)"'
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
    [[ -z "$server_name" || "$server_name" == "null" ]] && server_name="$req_name"
    if [[ -z "$server_id" || "$server_id" == "null" ]]; then
      _cinder_fail_validate "$id_fail_msg"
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

  # 10GB 데이터 볼륨 생성(POST) — VOLUME_TYPE_ID 사용
  _cinder_post_data_volume() {
    local id_var="$1" name_var="$2" vol_name="$3" curl_label="$4" id_fail_msg="$5"
    local -n out_id=$id_var out_name=$name_var
    local resp rc msg volume_id volume_name

    cb_step_safe_curl_into resp "$curl_label" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$vol_name"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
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
      _cinder_fail_validate "$id_fail_msg"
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

  # INT-CON-038 — 공유 가능 볼륨 타입 생성
  create_cinder_shared_volume_type() {
    local resp rc msg request_body
    _cinder_require_selected_backend || return 1

    request_body=$("${JQ_CMD:-jq}" -n \
      --arg name "$CINDER_VOLUME_TYPE_NAME" \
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
      cb_step_fail_validate_here "Message" "공유 가능 Volume Type 요청 JSON 생성 실패"
      return 1
    }

    cb_step_safe_curl_into resp "Cinder용 공유 가능 볼륨 타입 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type" -d "$request_body" || { cb_step_fail_after_safe_curl "$resp"; return 1; }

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
      _cinder_fail_validate "볼륨 타입 ID 추출 실패"
      return 1
    fi
    CINDER_VOLUME_TYPE_ID="$volume_type_id"
    CINDER_VOLUME_TYPE_NAME="$volume_type_name"
    _cb_cinder_append_ids_exports CINDER_VOLUME_TYPE_ID CINDER_VOLUME_TYPE_NAME

    _cinder_verify_created_volume_type_backend "$CINDER_VOLUME_TYPE_ID" || return 1

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$CINDER_VOLUME_TYPE_NAME" "ID" "$volume_type_id" "multiattach" "${multiattach:-?}" \
      "Storage Backend" "${STORAGE_BACKEND_NAME:-미지정}"
    return 0
  }

  # INT-CON-038 — DHCP 인스턴스 1 생성
  create_cinder_dhcp_instance1() {
    _cinder_post_dhcp_server CINDER_INSTANCE_ID1 CINDER_INSTANCE_NAME1 \
      "$CINDER_INSTANCE_NAME1" "Cinder용 DHCP 인스턴스 1 생성" false 0 "인스턴스 1 ID 추출 실패"
  }

  # INT-CON-038 — DHCP 인스턴스 2 생성
  create_cinder_dhcp_instance2() {
    _cinder_post_dhcp_server CINDER_INSTANCE_ID2 CINDER_INSTANCE_NAME2 \
      "$CINDER_INSTANCE_NAME2" "Cinder용 DHCP 인스턴스 2 생성" false 0 "인스턴스 2 ID 추출 실패"
  }

  # INT-CON-040 — 스냅샷용 DHCP 인스턴스 생성
  create_cinder_dhcp_instance() {
    _cinder_post_dhcp_server CINDER_INSTANCE_ID CINDER_INSTANCE_NAME \
      "$CINDER_INSTANCE_NAME" "Cinder용 DHCP 인스턴스 생성 (스냅샷용)" true 1 "인스턴스 ID 추출 실패"
  }

  # INT-CON-041 — QoS용 DHCP 인스턴스 생성
  create_qos_dhcp_instance() {
    _cinder_post_dhcp_server QOS_INSTANCE_ID QOS_INSTANCE_NAME \
      "$QOS_INSTANCE_NAME" "QoS용 DHCP 인스턴스 생성" true 1 "인스턴스 ID 추출 실패"
  }

  # INT-CON-038/040/041 — 일괄 인스턴스 생성 (POST)
  create_all_cinder_instances() {
    try_step "INT-CON-038" "Cinder용 DHCP 인스턴스 1 생성" create_cinder_dhcp_instance1 || return 1
    try_step "INT-CON-038" "Cinder용 DHCP 인스턴스 2 생성" create_cinder_dhcp_instance2 || return 1
    try_step "INT-CON-040" "볼륨 스냅샷 인스턴스 생성" create_cinder_dhcp_instance || return 1
    try_step "INT-CON-041" "QoS용 DHCP 인스턴스 생성" create_qos_dhcp_instance || return 1
  }

  # 일괄 대기 결과(CB_WAIT_FINAL_STATUSES, id:status;)에서 특정 ID 상태 추출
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

  # 인스턴스 4대 ACTIVE 일괄 대기 — 세션당 1회만 실제 폴링 수행
  _cb_cinder_run_batch_active_wait_once() {
    [[ "${_CINDER_BATCH_ACTIVE_WAIT_DONE:-}" == "1" ]] && return 0

    local _id batch_ids_csv batch_timeout interval
    for _id in "$CINDER_INSTANCE_ID1" "$CINDER_INSTANCE_ID2" "$CINDER_INSTANCE_ID" "$QOS_INSTANCE_ID"; do
      if [[ -z "$_id" || "$_id" == "null" ]]; then
        _cinder_fail_validate "일괄 ACTIVE 확인 — 인스턴스 ID 없음" \
          "앞 단계(일괄 생성) 성공 여부를 확인하세요."
        return 1
      fi
    done

    batch_ids_csv="$CINDER_INSTANCE_ID1,$CINDER_INSTANCE_ID2,$CINDER_INSTANCE_ID,$QOS_INSTANCE_ID"
    batch_timeout="${TIMEOUT_VM_BATCH_ACTIVE:-600}"
    interval="$(_cb_poll_interval_sec)"

    cb_wait_resources_settled \
      "Cinder 인스턴스 1·2·스냅·QoS" \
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

  # 일괄 ACTIVE 대기 결과를 역할·상태 요약 표로 출력
  _cb_cinder_emit_active_summary_table() {
    local -a _roles=("SHARE1" "SHARE2" "SNAP" "QOS")
    local -a _ids=("$CINDER_INSTANCE_ID1" "$CINDER_INSTANCE_ID2" "$CINDER_INSTANCE_ID" "$QOS_INSTANCE_ID")
    local -a _names=("$CINDER_INSTANCE_NAME1" "$CINDER_INSTANCE_NAME2" "$CINDER_INSTANCE_NAME" "$QOS_INSTANCE_NAME")
    local i st active_count=0

    echo "📄 ACTIVE 확인 결과"
    printf '   %-4s %-8s %-34s %s\n' "#" "Role" "Name" "Status"
    for ((i = 0; i < 4; i++)); do
      st=$(_cb_cinder_status_from_wait_final "${_ids[$i]}") || st=""
      [[ -z "$st" ]] && st="미확인"
      [[ "$st" == "ACTIVE" ]] && active_count=$((active_count + 1))
      printf '   %-4s %-8s %-34s %s\n' "$((i + 1))" "${_roles[$i]}" "${_names[$i]:-?}" "$st"
    done
    printf '   %-4s %-8s %s\n' "" "Summary" "${active_count}/4 ACTIVE"
    if ((active_count < 4)); then
      echo ""
      echo "⚠️ 일괄 ACTIVE 대기 미완료 — ${active_count}/4 ACTIVE (최대 ${TIMEOUT_VM_BATCH_ACTIVE:-600}초)"
    fi
    echo ""
  }

  # 일괄 대기 결과로 개별 인스턴스 ACTIVE 여부 판정 후 PASS/FAIL
  _cb_cinder_assert_instance_active() {
    local instance_id="$1" instance_name="$2"
    local st

    if [[ "${_CINDER_BATCH_ACTIVE_WAIT_DONE:-}" != "1" ]]; then
      _cinder_fail_validate "일괄 ACTIVE 확인 — poll 미완료" \
        "앞 단계(일괄 ACTIVE 대기) 성공 여부를 확인하세요."
      return 1
    fi

    st=$(_cb_cinder_status_from_wait_final "$instance_id") || st=""
    if [[ "$st" == "ACTIVE" ]]; then
      cb_step_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}"
      return 0
    fi

    [[ -z "$st" ]] && st="미확인"
    cb_step_fail_validate_here \
      "Message" "인스턴스 ACTIVE 확인 실패" \
      "Name" "${instance_name:-?}" \
      "Status" "$st" \
      "Action" "인스턴스 상태 및 생성 로그를 확인하세요."
    return 1
  }

  # INT-CON-038 — 인스턴스 1 ACTIVE 확인
  wait_cinder_instance1_active() {
    _cb_cinder_assert_instance_active "$CINDER_INSTANCE_ID1" "$CINDER_INSTANCE_NAME1"
  }

  # INT-CON-038 — 인스턴스 2 ACTIVE 확인
  wait_cinder_instance2_active() {
    _cb_cinder_assert_instance_active "$CINDER_INSTANCE_ID2" "$CINDER_INSTANCE_NAME2"
  }

  # INT-CON-040 — 스냅샷용 인스턴스 ACTIVE 확인
  wait_cinder_instance_active() {
    _cb_cinder_assert_instance_active "$CINDER_INSTANCE_ID" "$CINDER_INSTANCE_NAME"
  }

  # INT-CON-041 — QoS 인스턴스 ACTIVE 확인
  wait_qos_instance_active() {
    _cb_cinder_assert_instance_active "$QOS_INSTANCE_ID" "$QOS_INSTANCE_NAME"
  }

  # INT-CON-038 — 공유 볼륨 생성 (멀티어태치)
  create_shared_volume_for_instances() {
    if [[ -z "$CINDER_VOLUME_TYPE_ID" ]]; then
      _cinder_fail_validate "CINDER_VOLUME_TYPE_ID 없음"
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
      _cinder_fail_validate "공유 볼륨 ID 추출 실패"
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

  # INT-CON-038 — 공유 볼륨 available 대기
  wait_shared_volume_available() {
    _cinder_require_volume_available "$SHARED_VOLUME_FOR_INSTANCES_ID" "SHARED_VOLUME_FOR_INSTANCES_ID" \
      "$SHARED_VOLUME_FOR_INSTANCES_NAME"
  }

  # INT-CON-038 — 공유 볼륨 → 인스턴스 1 연결
  attach_shared_volume_to_instance1() {
    _cinder_post_attach_and_wait_in_use "$SHARED_VOLUME_FOR_INSTANCES_ID" "$CINDER_INSTANCE_ID1" \
      "공유 볼륨 → 인스턴스 1 연결" "$SHARED_VOLUME_FOR_INSTANCES_NAME"
  }

  # INT-CON-038 — 공유 볼륨 → 인스턴스 2 연결
  attach_shared_volume_to_instance2() {
    local pre_st
    _cb_step_fetch_volume_status "$SHARED_VOLUME_FOR_INSTANCES_ID"
    pre_st="${_CB_STEP_POLL_STATUS:-}"
    if [[ "$pre_st" == "__NOT_FOUND__" ]]; then
      _cinder_fail_validate "볼륨 없음 (NOT FOUND)" "공유 볼륨 생성 단계를 확인하세요."
      return 1
    fi
    if [[ "$pre_st" != "in-use" ]]; then
      cb_step_fail_validate_here \
        "Message" "공유 볼륨이 in-use가 아님" \
        "Status" "${pre_st:-?}" \
        "Action" "인스턴스 1 연결 단계를 확인하세요."
      return 1
    fi

    _cinder_post_attach_and_wait_in_use "$SHARED_VOLUME_FOR_INSTANCES_ID" "$CINDER_INSTANCE_ID2" \
      "공유 볼륨 → 인스턴스 2 연결" "$SHARED_VOLUME_FOR_INSTANCES_NAME"
  }

  # INT-CON-039 — 인스턴스용 볼륨 1 생성
  create_volume1_for_cinder_instance() {
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      _cinder_fail_validate "VOLUME_TYPE_ID 없음"
      return 1
    fi
    _cinder_post_data_volume CINDER_VOLUME1_ID CINDER_VOLUME1_NAME "$CINDER_VOLUME1_NAME" \
      "Cinder 인스턴스용 볼륨 1 생성" "볼륨 1 ID 추출 실패"
  }

  # INT-CON-039 — 볼륨 1 available 대기
  wait_volume1_available() {
    _cinder_require_volume_available "$CINDER_VOLUME1_ID" "CINDER_VOLUME1_ID" "$CINDER_VOLUME1_NAME"
  }

  # INT-CON-039 — 인스턴스용 볼륨 2 생성
  create_volume2_for_cinder_instance() {
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      _cinder_fail_validate "VOLUME_TYPE_ID 없음"
      return 1
    fi
    _cinder_post_data_volume CINDER_VOLUME2_ID CINDER_VOLUME2_NAME "$CINDER_VOLUME2_NAME" \
      "Cinder 인스턴스용 볼륨 2 생성" "볼륨 2 ID 추출 실패"
  }

  # INT-CON-039 — 볼륨 2 available 대기
  wait_volume2_available() {
    _cinder_require_volume_available "$CINDER_VOLUME2_ID" "CINDER_VOLUME2_ID" "$CINDER_VOLUME2_NAME"
  }

  # INT-CON-039 — 볼륨 1 인스턴스 연결
  attach_volume1_to_cinder_instance() {
    if [[ -z "$CINDER_INSTANCE_ID" || "$CINDER_INSTANCE_ID" == "null" ]]; then
      _cinder_fail_validate "CINDER_INSTANCE_ID 없음"
      return 1
    fi
    if [[ -z "$CINDER_VOLUME1_ID" || "$CINDER_VOLUME1_ID" == "null" ]]; then
      _cinder_fail_validate "CINDER_VOLUME1_ID 없음"
      return 1
    fi
    _cinder_post_attach_and_wait_in_use "$CINDER_VOLUME1_ID" "$CINDER_INSTANCE_ID" \
      "볼륨 1 인스턴스 연결" "$CINDER_VOLUME1_NAME"
  }

  # INT-CON-039 — 볼륨 2 인스턴스 연결
  attach_volume2_to_cinder_instance() {
    if [[ -z "$CINDER_INSTANCE_ID" || "$CINDER_INSTANCE_ID" == "null" ]]; then
      _cinder_fail_validate "CINDER_INSTANCE_ID 없음"
      return 1
    fi
    if [[ -z "$CINDER_VOLUME2_ID" || "$CINDER_VOLUME2_ID" == "null" ]]; then
      _cinder_fail_validate "CINDER_VOLUME2_ID 없음"
      return 1
    fi
    _cinder_post_attach_and_wait_in_use "$CINDER_VOLUME2_ID" "$CINDER_INSTANCE_ID" \
      "볼륨 2 인스턴스 연결" "$CINDER_VOLUME2_NAME"
  }

  # INT-CON-040 — 스냅샷용 인스턴스 상세조회 (부트 볼륨 ID)
  get_cinder_instance_details() {
    if [[ -z "$CINDER_INSTANCE_ID" ]]; then
      _cinder_fail_validate "CINDER_INSTANCE_ID 없음"
      return 1
    fi
    local resp rc msg
    local instance_name status flavor_id detail_http
    local attached_ids vol_id vol_resp vol_rc bootable failed_volume_id=""
    local _d_name _d_status _d_flavor _d_vol

    cb_step_safe_curl_into resp "Cinder 인스턴스 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$CINDER_INSTANCE_ID" || { cb_step_fail_after_safe_curl "$resp"; return 1; }
    detail_http="${SAFE_CURL_HTTP_CODE:-?}"

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    instance_name=$(safe_jq '.data.server.name' "$resp")
    status=$(safe_jq '.data.server.status' "$resp")
    flavor_id=$(safe_jq '.data.server.flavor.id' "$resp")
    if [[ -z "$instance_name" || "$instance_name" == "null" ]]; then
      _cinder_fail_validate "instance_name 누락 또는 null" "인스턴스 상세조회 응답을 확인하세요."
      return 1
    fi

    # attached [0]은 데이터 볼륨일 수 있음 → bootable=true 만 선택
    CINDER_VOLUME_ID=""
    attached_ids=$(safe_jq '
      (.data.server.osExtendedVolumesVolumesAttached // [])
      | map(.id // empty) | .[]
    ' "$resp")
    if [[ -z "$attached_ids" ]]; then
      _cinder_fail_validate "인스턴스에 연결된 볼륨이 없음" \
        "인스턴스 생성 및 부트 볼륨 연결 상태를 확인하세요."
      return 1
    fi

    while IFS= read -r vol_id; do
      [[ -z "$vol_id" || "$vol_id" == "null" ]] && continue
      local attempt=0 fetch_ok=0
      while ((attempt < 3)); do
        attempt=$((attempt + 1))
        if cb_step_safe_curl_into vol_resp "연결된 볼륨 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$vol_id"; then
          vol_rc=$(safe_jq '.returnCode // empty' "$vol_resp")
          if [[ -n "$vol_resp" ]] && { [[ -z "$vol_rc" ]] || cb_step_rc_ok "$vol_rc"; }; then
            fetch_ok=1
            break
          fi
        fi
        ((attempt < 3)) && sleep 2
      done
      if [[ "$fetch_ok" != "1" ]]; then
        failed_volume_id="$vol_id"
        break
      fi
      bootable=$(safe_jq '.data.volume.bootable // .bootable // empty' "$vol_resp")
      bootable=$(printf '%s' "$bootable" | tr '[:upper:]' '[:lower:]')
      if [[ "$bootable" == "true" || "$bootable" == "1" ]]; then
        CINDER_VOLUME_ID="$vol_id"
        break
      fi
    done <<< "$attached_ids"

    if [[ -z "$CINDER_VOLUME_ID" || "$CINDER_VOLUME_ID" == "null" ]]; then
      if [[ -n "$failed_volume_id" ]]; then
        cb_step_fail_validate_here \
          "Message" "연결된 볼륨 상세조회 실패" \
          "ID" "$failed_volume_id" \
          "Action" "볼륨 존재 여부와 Block Storage 상태를 확인하세요."
      else
        _cinder_fail_validate "bootable=true인 연결 볼륨을 찾지 못함" \
          "연결된 볼륨에 bootable=true가 설정되어 있는지 확인하세요."
      fi
      return 1
    fi

    _d_name="$instance_name" _d_status="$status" _d_flavor="$flavor_id" _d_vol="$CINDER_VOLUME_ID"
    [[ -z "$_d_name" || "$_d_name" == "null" ]] && _d_name="-"
    [[ -z "$_d_status" || "$_d_status" == "null" ]] && _d_status="-"
    [[ -z "$_d_flavor" || "$_d_flavor" == "null" ]] && _d_flavor="-"
    [[ -z "$_d_vol" || "$_d_vol" == "null" ]] && _d_vol="-"

    _cb_cinder_append_ids_exports CINDER_VOLUME_ID
    cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "$detail_http" "returnCode" "${rc:-200}" \
      "Name" "$_d_name" "ID" "$CINDER_INSTANCE_ID" "Status" "$_d_status" \
      "Flavor ID" "$_d_flavor" "Boot Volume ID" "$_d_vol"
    return 0
  }

  # INT-CON-040 — 볼륨 스냅샷 생성
  create_cinder_volume_snapshot() {
    if [[ -z "$CINDER_VOLUME_ID" ]]; then
      _cinder_fail_validate "CINDER_VOLUME_ID 없음" "상세조회 단계를 먼저 완료하세요."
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

    local volume_snapshot_id _snap_list snapshot_http="${SAFE_CURL_HTTP_CODE:-?}"
    volume_snapshot_id=$(safe_jq '.data.snapshot.id // .data.volumeSnapshot.id // .data.id // .id' "$resp")
    if [[ -z "$volume_snapshot_id" || "$volume_snapshot_id" == "null" ]]; then
      cb_step_safe_curl_into _snap_list "Cinder 볼륨 스냅샷 목록 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots" || { cb_step_fail_after_safe_curl "$_snap_list"; return 1; }
      volume_snapshot_id=$(echo "$_snap_list" | $JQ_CMD -r --arg n "$CINDER_VOLUME_SNAPSHOT_NAME" '
        (.data // [] | if type == "array" then . else .snapshots // [] end)
        | map(select(.name == $n)) | .[0].id // empty' 2>/dev/null)
    fi
    if [[ -z "$volume_snapshot_id" || "$volume_snapshot_id" == "null" ]]; then
      _cinder_fail_validate "스냅샷 ID 추출 실패" "생성 응답 및 스냅샷 목록을 확인하세요."
      return 1
    fi
    CINDER_VOLUME_SNAPSHOT_ID="$volume_snapshot_id"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "$snapshot_http" "returnCode" "${rc:-200}" \
      "Name" "${CINDER_VOLUME_SNAPSHOT_NAME:-}" "ID" "$volume_snapshot_id"
    _cb_cinder_append_ids_exports CINDER_VOLUME_SNAPSHOT_ID CINDER_VOLUME_SNAPSHOT_NAME
    return 0
  }

  # INT-CON-040 — 볼륨 스냅샷 available 대기
  wait_cinder_volume_snapshot_available() {
    if [[ -z "$CINDER_VOLUME_SNAPSHOT_ID" ]]; then
      _cinder_fail_validate "CINDER_VOLUME_SNAPSHOT_ID 없음"
      return 1
    fi
    _cinder_poll_snapshot_until_available "$CINDER_VOLUME_SNAPSHOT_ID" \
      "$CINDER_VOLUME_SNAPSHOT_NAME"
  }

  # INT-CON-040 — 볼륨 스냅샷 기반 인스턴스 생성
  create_instance_from_cinder_volume_snapshot() {
    if [[ -z "$CINDER_VOLUME_SNAPSHOT_ID" ]]; then
      _cinder_fail_validate "CINDER_VOLUME_SNAPSHOT_ID 없음"
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "볼륨 스냅샷 기반 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        '"$(_cb_az_json_pair)"'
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

    local server_id server_name
    server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    server_name=$(safe_jq '.data.server.name // .data.name // empty' "$resp")
    if [[ -z "$server_id" || "$server_id" == "null" ]]; then
      _cinder_fail_validate "인스턴스 ID 추출 실패"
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

  # INT-CON-040 — 스냅샷 부트 인스턴스 ACTIVE 확인
  wait_cinder_vol_snap_instance_active() {
    cb_confirm_server_active \
      "$CINDER_VOL_SNAP_INSTANCE_ID" \
      "$CINDER_VOL_SNAP_INSTANCE_NAME" \
      "CINDER_VOL_SNAP_INSTANCE_ID" \
      "볼륨 스냅샷 기반 인스턴스 ACTIVE 상태 확인" \
      "${TIMEOUT_VM_ACTIVE:-300}"
  }

  # INT-CON-041 — 볼륨 QoS 생성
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
      _cinder_fail_validate "QoS ID 추출 실패"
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

  # INT-CON-041 — 볼륨 QoS 메타데이터 추가
  add_cinder_volume_qos_metadata() {
    if [[ -z "$CINDER_QOS_ID" ]]; then
      _cinder_fail_validate "CINDER_QOS_ID 없음" "Cinder QoS 생성 단계를 먼저 완료하세요."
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

  # INT-CON-041 — QoS 볼륨 타입 생성
  create_cinder_qos_volume_type() {
    local resp rc msg request_body
    _cinder_require_selected_backend || return 1

    request_body=$("${JQ_CMD:-jq}" -n \
      --arg name "$CINDER_QOS_VOLUME_TYPE_NAME" \
      --arg backend "${STORAGE_BACKEND_NAME:-}" '
      {
        volumeType: {
          name: $name,
          description: "",
          osVolumeTypeAccessIsPublic: true,
          extraSpecs: (if $backend == "" then {} else {volume_backend_name: $backend} end)
        }
      }
    ') || {
      cb_step_fail_validate_here "Message" "QoS Volume Type 요청 JSON 생성 실패"
      return 1
    }

    cb_step_safe_curl_into resp "Cinder용 QoS 볼륨 타입 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type" -d "$request_body" || { cb_step_fail_after_safe_curl "$resp"; return 1; }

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
      _cinder_fail_validate "QoS 볼륨 타입 ID 추출 실패"
      return 1
    fi
    CINDER_QOS_VOLUME_TYPE_ID="$volume_type_id"
    CINDER_QOS_VOLUME_TYPE_NAME="$volume_type_name"
    _cb_cinder_append_ids_exports CINDER_QOS_VOLUME_TYPE_ID CINDER_QOS_VOLUME_TYPE_NAME

    _cinder_verify_created_volume_type_backend "$CINDER_QOS_VOLUME_TYPE_ID" || return 1

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${CINDER_QOS_VOLUME_TYPE_NAME:-}" "ID" "$volume_type_id" \
      "Storage Backend" "${STORAGE_BACKEND_NAME:-미지정}"
    return 0
  }

  # INT-CON-041 — 볼륨 타입–QoS 연결
  associate_cinder_volume_type_with_qos() {
    if [[ -z "$CINDER_QOS_ID" ]]; then
      _cinder_fail_validate "CINDER_QOS_ID 없음"
      return 1
    fi
    if [[ -z "$CINDER_QOS_VOLUME_TYPE_ID" ]]; then
      _cinder_fail_validate "CINDER_QOS_VOLUME_TYPE_ID 없음"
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

  # INT-CON-041 — QoS 연동 볼륨 생성
  create_qos_volume() {
    if [[ -z "$CINDER_QOS_VOLUME_TYPE_ID" ]]; then
      _cinder_fail_validate "CINDER_QOS_VOLUME_TYPE_ID 없음"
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
      _cinder_fail_validate "볼륨 ID 추출 실패"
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

  # INT-CON-041 — QoS 볼륨 available 대기
  wait_qos_volume_available() {
    _cinder_require_volume_available "$QOS_VOLUME_ID" "QOS_VOLUME_ID" "$QOS_VOLUME_NAME"
  }

  # INT-CON-041 — QoS 볼륨 인스턴스 연결
  attach_qos_volume_to_instance() {
    if [[ -z "$QOS_VOLUME_ID" ]]; then
      _cinder_fail_validate "QOS_VOLUME_ID 없음"
      return 1
    fi
    if [[ -z "$QOS_INSTANCE_ID" ]]; then
      _cinder_fail_validate "QOS_INSTANCE_ID 없음"
      return 1
    fi
    _cinder_post_attach_and_wait_in_use "$QOS_VOLUME_ID" "$QOS_INSTANCE_ID" \
      "QoS 볼륨 인스턴스 연결" "$QOS_VOLUME_NAME"
  }

  # INT-CON-058 — 빈 볼륨 생성 (imageId 없음)
  create_cinder_empty_volume() {
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      _cinder_fail_validate "VOLUME_TYPE_ID 없음"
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
      _cinder_fail_validate "빈 볼륨 ID 추출 실패"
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

  # INT-CON-058 — 빈 볼륨 AVAILABLE 대기
  wait_cinder_empty_volume_available() {
    _cinder_require_volume_available "$CINDER_EMPTY_VOLUME_ID" "CINDER_EMPTY_VOLUME_ID" \
      "$CINDER_EMPTY_VOLUME_NAME"
  }

  # INT-CON-058 — 빈 볼륨 스냅샷 생성
  create_snapshot_from_cinder_empty_volume() {
    if [[ -z "$CINDER_EMPTY_VOLUME_ID" || "$CINDER_EMPTY_VOLUME_ID" == "null" ]]; then
      _cinder_fail_validate "CINDER_EMPTY_VOLUME_ID 없음"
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
      _cinder_fail_validate "빈 볼륨 스냅샷 ID 추출 실패"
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

  # INT-CON-058 — 빈 볼륨 스냅샷 AVAILABLE 대기
  wait_cinder_empty_vol_snapshot_available() {
    if [[ -z "$CINDER_EMPTY_VOL_SNAPSHOT_ID" || "$CINDER_EMPTY_VOL_SNAPSHOT_ID" == "null" ]]; then
      _cinder_fail_validate "CINDER_EMPTY_VOL_SNAPSHOT_ID 없음"
      return 1
    fi
    _cinder_poll_snapshot_until_available "$CINDER_EMPTY_VOL_SNAPSHOT_ID" \
      "$CINDER_EMPTY_VOL_SNAPSHOT_NAME"
  }

  # INT-CON-058 — 스냅샷으로 볼륨 생성
  create_volume_from_cinder_empty_snapshot() {
    if [[ -z "$CINDER_EMPTY_VOL_SNAPSHOT_ID" || "$CINDER_EMPTY_VOL_SNAPSHOT_ID" == "null" ]]; then
      _cinder_fail_validate "CINDER_EMPTY_VOL_SNAPSHOT_ID 없음"
      return 1
    fi
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      _cinder_fail_validate "VOLUME_TYPE_ID 없음"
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
      _cinder_fail_validate "스냅샷 기반 볼륨 ID 추출 실패"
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

  # INT-CON-058 — 스냅샷 기반 볼륨 AVAILABLE 대기
  wait_cinder_volume_from_empty_snapshot_available() {
    _cinder_require_volume_available "$CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID" \
      "CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_ID" "$CINDER_VOLUME_FROM_EMPTY_SNAPSHOT_NAME"
  }

  # INT-CON-059 — OS 이미지 기반 볼륨 생성
  create_cinder_os_image_based_volume() {
    if [[ -z "$IMAGE_ID" || "$IMAGE_ID" == "null" ]]; then
      _cinder_fail_validate "IMAGE_ID 없음"
      return 1
    fi
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      _cinder_fail_validate "VOLUME_TYPE_ID 없음"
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
      _cinder_fail_validate "OS 이미지 기반 볼륨 ID 추출 실패"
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

  # INT-CON-059 — OS 이미지 기반 볼륨 AVAILABLE 대기
  wait_cinder_os_image_volume_available() {
    _cinder_require_volume_available "$CINDER_OS_IMAGE_VOLUME_ID" "CINDER_OS_IMAGE_VOLUME_ID" \
      "$CINDER_OS_IMAGE_VOLUME_NAME"
  }

  # INT-CON-059 — 볼륨을 이미지로 업로드
  upload_cinder_os_image_volume_to_image() {
    if [[ -z "$CINDER_OS_IMAGE_VOLUME_ID" || "$CINDER_OS_IMAGE_VOLUME_ID" == "null" ]]; then
      _cinder_fail_validate "CINDER_OS_IMAGE_VOLUME_ID 없음"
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
      cb_step_fail_validate_here \
        "Message" "볼륨 업로드 이미지 ID 추출 실패" \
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

  # INT-CON-059 — 볼륨 업로드 이미지 ACTIVE 대기
  wait_cinder_volume_upload_image_active() {
    _cinder_require_image_active "$CINDER_VOLUME_UPLOAD_IMAGE_ID" "CINDER_VOLUME_UPLOAD_IMAGE_ID" \
      "$CINDER_VOLUME_UPLOAD_IMAGE_NAME"
  }

  # INT-CON-059 — 볼륨 업로드 이미지로 인스턴스 생성
  create_instance_from_volume_upload_image() {
    if [[ -z "$CINDER_VOLUME_UPLOAD_IMAGE_ID" || "$CINDER_VOLUME_UPLOAD_IMAGE_ID" == "null" ]]; then
      _cinder_fail_validate "CINDER_VOLUME_UPLOAD_IMAGE_ID 없음"
      return 1
    fi

    local resp rc msg server_id server_name
    cb_step_safe_curl_into resp "볼륨 업로드 이미지로 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        '"$(_cb_az_json_pair)"'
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
      _cinder_fail_validate "인스턴스 ID 추출 실패"
      return 1
    fi
    [[ -z "$server_name" || "$server_name" == "null" ]] && server_name="$CINDER_INSTANCE_FROM_VOL_IMAGE_NAME"
    CINDER_INSTANCE_FROM_VOL_IMAGE_ID="$server_id"
    CINDER_INSTANCE_FROM_VOL_IMAGE_NAME="$server_name"

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "${CINDER_INSTANCE_FROM_VOL_IMAGE_NAME:-}" "ID" "$server_id" \
      "Image Name" "${CINDER_VOLUME_UPLOAD_IMAGE_NAME:-}"
    _cb_cinder_append_ids_exports CINDER_INSTANCE_FROM_VOL_IMAGE_ID CINDER_INSTANCE_FROM_VOL_IMAGE_NAME
    return 0
  }

  # INT-CON-059 — 볼륨 업로드 이미지 인스턴스 ACTIVE 확인
  wait_cinder_instance_from_vol_image_active() {
    cb_confirm_server_active \
      "$CINDER_INSTANCE_FROM_VOL_IMAGE_ID" \
      "$CINDER_INSTANCE_FROM_VOL_IMAGE_NAME" \
      "CINDER_INSTANCE_FROM_VOL_IMAGE_ID" \
      "볼륨 업로드 이미지 인스턴스 ACTIVE 상태 확인" \
      "${TIMEOUT_VM_ACTIVE:-300}"
  }

  # try_step 실행 순서 (TSV와 동일)
  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Cinder 리소스 생성 실행 중 — cb_create_cinder.sh"
  ui_divider thick
  echo ""
  try_step "INT-CON-038" "공유 가능 볼륨 타입 생성" create_cinder_shared_volume_type

  # Cinder용 인스턴스 4대 생성 요청 일괄 실행
  ui_divider thin --color light_blue
  echo -e "${LIGHT_BLUE:-}${BOLD:-}🚀 [일괄 생성] Cinder용 인스턴스 4대 생성 요청 (POST)${NC:-}"
  echo ""
  ui_divider thin
  export CB_STEP_SKIP_LEADING_DIVIDER=1
  create_all_cinder_instances
  unset CB_STEP_SKIP_LEADING_DIVIDER 2>/dev/null || true
  ui_divider thin --color light_blue
  echo ""

  # 4대 ACTIVE 일괄 대기 후 인스턴스별 TC 확인
  ui_divider thin --color light_blue
  echo -e "${LIGHT_BLUE:-}${BOLD:-}🚀 [일괄 대기] Cinder용 인스턴스 4대 ACTIVE 상태 확인 (GET)${NC:-}"
  _cb_cinder_run_batch_active_wait_once
  if [[ "${_CINDER_BATCH_ACTIVE_WAIT_DONE:-}" == "1" ]]; then
    _cb_cinder_emit_active_summary_table
  fi
  export CB_STEP_SKIP_TRY_STEP_HEADER=1
  export _CB_PASS_BATCH_CONTINUOUS=1
  try_step "INT-CON-038" "Cinder용 인스턴스 1 ACTIVE 확인" wait_cinder_instance1_active
  try_step "INT-CON-038" "Cinder용 인스턴스 2 ACTIVE 확인" wait_cinder_instance2_active
  try_step "INT-CON-040" "볼륨 스냅샷 인스턴스 ACTIVE 확인" wait_cinder_instance_active
  try_step "INT-CON-041" "QoS 인스턴스 ACTIVE 확인" wait_qos_instance_active
  unset CB_STEP_SKIP_TRY_STEP_HEADER _CB_PASS_BATCH_CONTINUOUS 2>/dev/null || true
  ui_divider thin --color light_blue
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
