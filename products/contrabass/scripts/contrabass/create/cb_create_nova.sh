#!/bin/bash
# Contrabass Nova 리소스 생성 (DHCP/STATIC/NONSTOP·배치·제어).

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

# 인스턴스 status (cb_step_report 공통 fetch 위임; RESIZE 등 다중 상태 폴링용)
_nova_get_instance_status() {
  _cb_step_fetch_server_status "$1"
}

# Nova 시나리오: try_step·tee 로그·ids.contrabass.env(단계 성공 시 append)
create_nova_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_nova_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  # fd 3·4: 원래 stdout·stderr 보관 — TC 리포트 프롬프트·FAIL 오류 블록(stderr)도 로그에 기록
  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  source "$CB_COMMON_DIR/cb_try_step.inc.sh"
  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin nova || return $?
  fi

  TS=$(date +%y%m%d%H%M) # 리소스 이름·jq 접두에 공통 타임스탬프
  prefix="$(cb_res_prefix)"
  # Nova 생성 리소스 이름 (POST 요청용; API 응답 name 으로 일부 덮어쓸 수 있음)
  INSTANCE_NAME1="${prefix}dhcp-$TS"
  INSTANCE_NAME2="${prefix}static-$TS"
  INSTANCE_NAME3="${prefix}nonstop-$TS"
  SNAPSHOT_IMAGE_NAME="snapshot-${prefix}dhcp-$TS"
  SNAP_INSTANCE_NAME="snap-${prefix}dhcp-$TS"
  BATCH_GROUP_NAME="${prefix}batch-group-$TS"
  BATCH_INSTANCE_NAME_PREFIX="${prefix}batch-$TS"
  # jq/list 조회용 이름 접두 (플랫폼 자동 생성 스냅샷 필터)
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
  # $*: 변수명 — 값이 비어 있으면 export 생략(실패 스텝 미반영)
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
      [[ -z "$_v" ]] && continue
      printf 'export %s=%q\n' "$var" "$_v" >> "$IDS_FILE"
    done
  }

  # ids 파일에서만 export 줄 제거(셸 변수는 유지) — 배치 VM 목록 갱신용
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
    # POST 생성 → returnCode·본문 ID 검증 → NOVA1_INSTANCE1_ID 설정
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
      _cb_nova_append_ids_exports NOVA1_INSTANCE1_ID INSTANCE_NAME1
      return 0
    fi
    cb_step_fail_validate_here "DHCP Instance ID 없음 또는 null" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "Name: ${INSTANCE_NAME1:-}"
    return 1
  }

  # ACTIVE 폴링; $3=1이면 ERROR에서도 종료(인스턴스 3) — 표준 poll 출력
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

  # 상세 GET 공통; $3=inst1|inst2|inst3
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

    # inst1: resize·스냅 / inst2: 백업 필터 / inst3: 무중단 — 글로벌 변수 채움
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
          _cb_nova_append_ids_exports INSTANCE2_VOLUME_ID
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

  # 04. INT-CON-015 · INT-CON-018 — 인스턴스 생성 (수동 IP) - 스냅샷 자동생성 활성화
  create_instance_static() {
    # backupSchedule: "지금+4분" 근처로 잡아 스케줄 트리거·스냅 생성 타이밍 확보
    local current_hour=$(date +%-H)
    local current_minute=$(date +%-M)
    local backup_minute=$((current_minute + 4))
    local backup_hour=$current_hour

    if [[ $backup_minute -ge 60 ]]; then
      backup_minute=$((backup_minute - 60))
      backup_hour=$((backup_hour + 1))
    fi

    if [[ $backup_hour -ge 24 ]]; then
      backup_hour=$((backup_hour - 24))
    fi

    local resp
    cb_step_safe_curl_into resp "Instance 생성 (STATIC IP) - 스냅샷 자동생성 활성화" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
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
        "Backup schedule" "${backup_hour}시 ${backup_minute}분 (요청 시각 +4분)"
      _cb_nova_append_ids_exports NOVA1_INSTANCE2_ID INSTANCE_NAME2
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

  # 17. INT-CON-021 — 인스턴스 3 ACTIVE 상태 대기 (ERROR 시 조기 종료 — 1·2와 출력 형식만 통일)
  wait_instance3_active() {
    _wait_nova_instance_active_simple "$NOVA1_INSTANCE3_ID" "$INSTANCE_NAME3" 1
  }

  # 05. INT-CON-015 — 인스턴스 2 ACTIVE 상태 대기
  wait_instance2_active() {
    _wait_nova_instance_active_simple "$NOVA1_INSTANCE2_ID" "$INSTANCE_NAME2"
  }

  # 06. INT-CON-015 — 인스턴스2 상세 조회
  get_instance2_details() {
    _cb_nova_get_instance_details "Instance 2 상세조회" "$NOVA1_INSTANCE2_ID" inst2
  }

  # 07. INT-CON-015 — 인스턴스 목록 조회 (최근 10개 추출)
  get_instance_list() {
    local resp
    local url="$DOMAIN/compute/servers"
    # 프로젝트 스코프 목록(가능 시)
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
    # createdAt 정렬 후 상위 10개 — DHCP·STATIC 생성분이 목록에 있는지 검증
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
    # 표시용 이름 열 폭(초과 시 말줄임 — UTF-8 로케일에서 문자 기준)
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
    # 콘솔 API는 보통 ACTIVE에서만 허용 → 선행 상태 확인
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
    # Contrabass: data.remoteConsole.{protocol,type} — OSS 스타일 data.remote_console / 최상위 remote_console 은 보조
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
    # 일반 resize(nonStop=false); hostName은 상세조회에서 채운 INSTANCE1_HOST_NAME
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
    # 사전조건에서 만든 고정 IP 포트를 os-interface로 부착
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
    # Contrabass 응답: 스냅샷 식별자는 imageId
    snapshot_id=$(safe_jq '.data.imageId' "$resp")

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      SNAPSHOT_ID="$snapshot_id"
      _cb_nova_append_ids_exports SNAPSHOT_ID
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
      # 이미지 API는 폴링만 — safe_curl 생략
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/images/$SNAPSHOT_ID" 2>/dev/null)
      status=$(echo "$resp" | $JQ_CMD -r '.data.image.status // .data.status // empty' 2>/dev/null || echo "")

      cb_step_poll_progress_maybe_emit "$((600 - i * 5))" "${status:-}" "$((i * 5))"

      # Glance 계열: active ≈ 사용 가능(AVAILABLE)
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
    # blockDevice sourceType=image, uuid=SNAPSHOT_ID 로 부트 볼륨 생성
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

  # 고정 N초 대기·메시지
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
    _cb_create_sleep_progress 60 "무중단 설정 반영 대기 (60초)" "대기 완료 (60초)"
  }

  # 19. INT-CON-021 — 무중단 인스턴스 설정 (ON)
  enable_nonstop_instance() {
    # 상세조회에서 host 비면 API 호환용 기본값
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

  # 무중단 resize POST 공통 (인스턴스 3)
  _nonstop_resize_instance3() {
    # nonStopResize + flavorCpu/Memory JSON 문자열 — 플랫폼 무중단 경로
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
    _cb_create_sleep_progress 60 "무중단 변경 1차 반영 대기 (60초)" "대기 완료 (60초)"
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
    local data_type
    data_type=$(safe_jq '.data | type' "$resp")

    # API가 .data 배열 vs .data.snapshots 객체 — 동일 필터로 최신 1건 선택
    echo "📄 볼륨 스냅샷 목록 조회"
    echo "- Instance 1: latest snapshot matching volumeId or name prefix"
    local _l1="Name" _l2="volumeId" _rkw=${#_l1}
    [[ ${#_l2} -gt $_rkw ]] && _rkw=${#_l2}
    printf '   %-*s : %s\n' "$_rkw" "$_l1" "${INSTANCE_NAME1:-?}"
    printf '   %-*s : %s\n' "$_rkw" "$_l2" "$INSTANCE1_VOLUME_ID"
    echo ""

    if [[ "$data_type" == "array" ]]; then
      latest_snapshot=$(echo "$resp" | $JQ_CMD -r --arg volume_id "$INSTANCE1_VOLUME_ID" --arg snap_pref "$NOVA_JQ_VOL_SNAP_FOR_INST1_PREFIX" '
        .data
        | map(select(.volumeId == $volume_id or (.name | startswith($snap_pref))))
        | sort_by(.createdAt // "" | if type == "string" and test("^[0-9]{4}-") then . elif type == "number" or test("^[0-9]+$") then tonumber else "" end)
        | reverse
        | .[0]
      ' 2>/dev/null)
    else
      latest_snapshot=$(echo "$resp" | $JQ_CMD -r --arg volume_id "$INSTANCE1_VOLUME_ID" --arg snap_pref "$NOVA_JQ_VOL_SNAP_FOR_INST1_PREFIX" '
        .data.snapshots
        | map(select(.volumeId == $volume_id or (.name | startswith($snap_pref))))
        | sort_by(.createdAt // "" | if type == "string" and test("^[0-9]{4}-") then . elif type == "number" or test("^[0-9]+$") then tonumber else "" end)
        | reverse
        | .[0]
      ' 2>/dev/null)
    fi

    if [[ -n "$latest_snapshot" && "$latest_snapshot" != "null" ]]; then
      SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID=$(safe_jq '.id' "$latest_snapshot")
      local snapshot_name=$(safe_jq '.name' "$latest_snapshot")
      local snapshot_status=$(safe_jq '.status' "$latest_snapshot")
      SNAPSHOT_SOURCE_VOLUME_ID=$(safe_jq '.volumeId' "$latest_snapshot")
      local snapshot_size=$(safe_jq '.size' "$latest_snapshot")
      local created_at=$(safe_jq '.createdAt' "$latest_snapshot")

      _cb_nova_append_ids_exports SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID SNAPSHOT_SOURCE_VOLUME_ID
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$return_code" \
        "Name" "${snapshot_name:-?}" "ID" "${SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID:-?}" \
        "Status" "${snapshot_status:-?}" "Source volumeId" "${SNAPSHOT_SOURCE_VOLUME_ID:-?}" \
        "Size (GB)" "${snapshot_size:-?}" "Created At" "${created_at:-?}" \
        "Result" "Latest volume snapshot for Instance 1 (volumeId or name prefix)"
      return 0
    fi

    SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID=""
    SNAPSHOT_SOURCE_VOLUME_ID=""
    cb_step_fail_validate_here \
      "조건에 맞는 볼륨 스냅샷이 없습니다." \
      "기대: volumeId=${INSTANCE1_VOLUME_ID} 또는 name 접두 \"${NOVA_JQ_VOL_SNAP_FOR_INST1_PREFIX}\"" \
      "인스턴스 스냅샷 단계 성공 여부·동기화 지연을 확인하세요."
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

    # 호스트 수+1번 생성 시도: 마지막 1대는 배치 불가 → ERROR 또는 API 거부로 검증
    local instances_to_create=$((HOSTS_COUNT + 1))
    local -a BATCH_INSTANCE_IDS=()
    local -a BATCH_INSTANCE_NAMES=()

    # POST 성공·ACTIVE/ERROR 대기 FAIL 포함 — 배치 VM ID 목록만 ids에 즉시 기록 (삭제: BATCH_ALL_INSTANCE_IDS)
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

      # try_step 은 단계 시작 1회만 토큰 확인 — 루프·ACTIVE 대기(수 분) 후 POST 전 재확인 필수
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

        # ACTIVE 대기 전 ids 반영 — 대기·검증 FAIL 후에도 cb_delete_nova 가 삭제할 수 있음
        _cb_nova_persist_batch_instances_partial

        if [[ $i -eq $instances_to_create ]]; then
          # 초과 분: 스케줄러가 ERROR로 둔다는 전제 (대기 안내는 check_instance_error_state → _cb_nova_poll_instance_status)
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
          # 플랫폼에 따라 마지막 요청이 HTTP 거절로 끝나는 경우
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

  # 29. INT-CON-018 — Instance 2의 백업 스케줄 스냅샷 조회
  find_backup_snapshot_for_instance2() {
    # ① 인스턴스 스냅 목록에서 백업 스케줄 후보 → ② 볼륨 스냅에서 짝 맞춤
    if [[ -z "$NOVA1_INSTANCE2_ID" || "$NOVA1_INSTANCE2_ID" == "null" ]]; then
      cb_step_fail_validate_here "Instance 2 ID(NOVA1_INSTANCE2_ID)가 없습니다."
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

    local _target_label="대상 인스턴스" _prefix_label="이름 접두"
    local _condw=${#_target_label}
    [[ ${#_prefix_label} -gt $_condw ]] && _condw=${#_prefix_label}
    echo "🔍 조회 조건"
    printf '   %-*s : %s\n' "$_condw" "$_target_label" "${INSTANCE_NAME2:-$NOVA1_INSTANCE2_ID}"
    printf '   %-*s : %s\n' "$_condw" "$_prefix_label" "${NOVA_JQ_STATIC_NAME_PREFIX}"
    echo ""

    # 이름 접두·server/instance·createdAt 조건으로 최신 1건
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

    if [[ -n "$latest_snapshot" && "$latest_snapshot" != "null" ]]; then
      BACKUP_SNAPSHOT_ID=$(safe_jq '.id' "$latest_snapshot")
      local snapshot_name=$(safe_jq '.name' "$latest_snapshot")
      local created_at=$(safe_jq '.createdAt' "$latest_snapshot")

      if [[ -n "$BACKUP_SNAPSHOT_ID" && "$BACKUP_SNAPSHOT_ID" != "null" ]]; then
        local _ib1="ID" _ib2="Name" _ib3="Created At"
        local _ibw=${#_ib1}
        [[ ${#_ib2} -gt $_ibw ]] && _ibw=${#_ib2}
        [[ ${#_ib3} -gt $_ibw ]] && _ibw=${#_ib3}
        echo "🔍 Backup schedule instance snapshot"
        printf '   %-*s : %s\n' "$_ibw" "$_ib1" "${BACKUP_SNAPSHOT_ID:-?}"
        printf '   %-*s : %s\n' "$_ibw" "$_ib2" "${snapshot_name:-?}"
        printf '   %-*s : %s\n' "$_ibw" "$_ib3" "${created_at:-?}"
        echo ""
      else
        cb_step_fail_validate_here "인스턴스 자동스냅샷 생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 스냅샷이 생성되지 않았습니다."
        return 1
      fi
    else
      if [[ -n "$INSTANCE2_CREATED_AT" && "$INSTANCE2_CREATED_AT" != "null" ]]; then
        cb_step_fail_validate_here "인스턴스 자동스냅샷 생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 스냅샷이 생성되지 않았습니다." \
          "Instance 2 생성 시간: $INSTANCE2_CREATED_AT"
      else
        cb_step_fail_validate_here "인스턴스 자동스냅샷 생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 스냅샷이 생성되지 않았습니다."
      fi
      return 1
    fi

    # 볼륨 스냅: volumeId 또는 static 이름 접두로 최신 1건
    if [[ -z "$INSTANCE2_VOLUME_ID" || "$INSTANCE2_VOLUME_ID" == "null" ]]; then
      local instance2_resp
      cb_step_safe_curl_into instance2_resp "Instance 2 상세조회 (볼륨 ID 확인)" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE2_ID" || { cb_step_fail_after_safe_curl "$instance2_resp"; return 1; }
      INSTANCE2_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$instance2_resp")
    fi

    if [[ -z "$INSTANCE2_VOLUME_ID" || "$INSTANCE2_VOLUME_ID" == "null" ]]; then
      cb_step_fail_validate_here "Instance 2의 볼륨 ID를 찾을 수 없습니다."
      return 1
    fi

    local volume_resp
    cb_step_safe_curl_into volume_resp "Instance 2 백업 스케줄 볼륨 스냅샷 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots" || { cb_step_fail_after_safe_curl "$volume_resp"; return 1; }
    local volume_return_code volume_msg
    volume_return_code=$(safe_jq '.returnCode // empty' "$volume_resp")
    volume_msg=$(safe_jq '.message // .data.message // empty' "$volume_resp")

    if [[ "$volume_return_code" != "200" ]]; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$volume_return_code" "$volume_msg"
      return 1
    fi

    local latest_volume_snapshot
    latest_volume_snapshot=$(echo "$volume_resp" | $JQ_CMD -r --arg volume_id "$INSTANCE2_VOLUME_ID" --arg vol_static_p "$NOVA_JQ_VOL_SNAP_STATIC_PREFIX" '
      (.data // null | if . == null then [] elif type == "array" then . elif type == "object" then (.snapshots // []) else [] end)
      | map(select(.volumeId == $volume_id or (.name | startswith($vol_static_p))))
      | sort_by(.createdAt // "" | if type == "string" and test("^[0-9]{4}-") then . elif type == "number" or test("^[0-9]+$") then tonumber else "" end)
      | reverse
      | .[0]
    ' 2>/dev/null)

    if [[ -n "$latest_volume_snapshot" && "$latest_volume_snapshot" != "null" ]]; then
      BACKUP_VOLUME_SNAPSHOT_ID=$(safe_jq '.id' "$latest_volume_snapshot")
      local volume_snapshot_name=$(safe_jq '.name' "$latest_volume_snapshot")

      if [[ -n "$BACKUP_VOLUME_SNAPSHOT_ID" && "$BACKUP_VOLUME_SNAPSHOT_ID" != "null" ]]; then
        local _vb1="ID" _vb2="Name" _vb4="volumeId"
        local _vbw=${#_vb1}
        [[ ${#_vb2} -gt $_vbw ]] && _vbw=${#_vb2}
        [[ ${#_vb4} -gt $_vbw ]] && _vbw=${#_vb4}
        echo "🔍 Backup schedule volume snapshot"
        printf '   %-*s : %s\n' "$_vbw" "$_vb1" "${BACKUP_VOLUME_SNAPSHOT_ID:-?}"
        printf '   %-*s : %s\n' "$_vbw" "$_vb2" "${volume_snapshot_name:-?}"
        printf '   %-*s : %s\n' "$_vbw" "$_vb4" "${INSTANCE2_VOLUME_ID:-?}"
        echo ""
        _cb_nova_append_ids_exports BACKUP_SNAPSHOT_ID BACKUP_VOLUME_SNAPSHOT_ID
        cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$volume_return_code" \
          "Image ID" "${BACKUP_SNAPSHOT_ID:-?}" "Instance snapshot name" "${snapshot_name:-?}" \
          "Volume snapshot ID" "${BACKUP_VOLUME_SNAPSHOT_ID:-?}" "Volume snapshot name" "${volume_snapshot_name:-?}" \
          "Volume ID" "${INSTANCE2_VOLUME_ID:-?}" \
          "Result" "Backup schedule instance and volume snapshots verified"
        return 0
      else
        cb_step_fail_validate_here "볼륨 스냅샷 자동생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 볼륨 스냅샷이 생성되지 않았습니다."
        return 1
      fi
    else
      cb_step_fail_validate_here "볼륨 스냅샷 자동생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 볼륨 스냅샷이 생성되지 않았습니다."
      return 1
    fi
  }

  # try_step 순서·의존성 고정 (함수 주석 번호·요약과 동일)
  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Nova 리소스 생성 실행 중 — cb_create_nova.sh"
  ui_divider thick
  echo ""
  try_step "INT-CON-014" "인스턴스 생성 (DHCP)" create_instance_dhcp
  try_step "INT-CON-014" "인스턴스 1 ACTIVE 대기" wait_instance1_active
  try_step "INT-CON-014" "인스턴스 1 상세 조회" get_instance1_details
  try_step "INT-CON-015 · INT-CON-018" "인스턴스 생성 (STATIC·백업 스케줄)" create_instance_static
  try_step "INT-CON-015" "인스턴스 2 ACTIVE 대기" wait_instance2_active
  try_step "INT-CON-015" "인스턴스 2 상세 조회" get_instance2_details
  try_step "INT-CON-015" "인스턴스 목록 조회" get_instance_list
  try_step "INT-CON-019" "웹 콘솔 생성" create_remote_console
  try_step "INT-CON-020" "인스턴스 1 사양 변경 (마이그레이션 flavor)" resize_instance1
  try_step "INT-CON-020" "인스턴스 1 사양 변경 상태 확인" check_instance1_resize_status
  try_step "INT-CON-020" "인스턴스 1 RESIZE 후 ACTIVE 대기" wait_instance1_resize_to_active
  try_step "INT-CON-022" "인스턴스 1 네트워크 추가" attach_network_to_instance1
  try_step "INT-CON-023" "인스턴스 1 스냅샷 생성" create_instance1_snapshot
  try_step "INT-CON-023" "스냅샷 ACTIVE 대기" wait_snapshot_available
  try_step "INT-CON-023" "스냅샷에서 인스턴스 생성" create_instance_from_snapshot
  try_step "INT-CON-021" "인스턴스 생성 (NONSTOP)" create_instance_nonstop
  try_step "INT-CON-021" "인스턴스 3 ACTIVE 대기" wait_instance3_active
  try_step "INT-CON-021" "인스턴스 3 상세 조회" get_instance3_details
  try_step "INT-CON-021" "무중단 인스턴스 설정 (ON)" enable_nonstop_instance
  try_step "INT-CON-021" "무중단 설정 안정화 대기 (60초)" wait_nonstop_instance_stabilization
  try_step "INT-CON-021" "무중단 변경 1차 (마이그레이션 flavor)" nonstop_resize_instance3_to_migration
  try_step "INT-CON-021" "무중단 변경 1차 안정화 (60초)" wait_nonstop_resize1_stabilization
  try_step "INT-CON-021" "무중단 변경 2차 (NONSTOP flavor)" nonstop_resize_instance3_to_nonstop
  try_step "INT-CON-023" "볼륨 스냅샷 조회 (스냅샷 연동)" find_latest_volume_snapshot
  try_step "INT-CON-027" "호스트 개수 조회" get_compute_hosts_count
  try_step "INT-CON-027" "배치 그룹 생성" create_server_group
  try_step "INT-CON-027" "배치 그룹 anti-affinity 검증" create_instance_in_batch_group
  try_step "INT-CON-029" "인스턴스 제어 (Soft/Hard/Shutdown)" test_instance_control
  try_step "INT-CON-018" "백업 스케줄 스냅샷 조회" find_backup_snapshot_for_instance2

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

_cb_nova_029_emit_request_lines() {
  local -i _w="${CB_STEP_RESULT_LABEL_WIDTH:-20}"
  printf '   %-*s : %s\n' "$_w" "Request" "accepted"
  printf '   %-*s : %s\n' "$_w" "returnCode" "${1:-?}"
  printf '   %-*s : %s\n' "$_w" "HTTP" "${2:-?}"
}

# Soft/Hard reboot POST·ACTIVE 복구 대기
_nova_reboot_soft_or_hard() {
  local server_id="$1"
  local type_upper="$2"
  local path_lower="$3"
  local action_label="$4"

  cb_ensure_token_and_curl_opts refresh_or_issue || return 1

  local body
  body=$(printf '{"reboot":{"type":"%s"}}' "$type_upper")
  local resp reboot_http
  cb_step_safe_curl_into resp "$type_upper Reboot" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$server_id/action/reboot/$path_lower" -d "$body" || return 1
  # 이후 check_instance_status는 quiet curl이라 여기서 HTTP 고정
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
  _nova_reboot_soft_or_hard "$1" "SOFT" "soft" "Soft Reboot"
}

# 28c. INT-CON-029 보조 — Hard Reboot
hard_reboot_instance() {
  _nova_reboot_soft_or_hard "$1" "HARD" "hard" "Hard Reboot"
}

# 28d. INT-CON-029 보조 — Shutdown
shutdown_instance() {
  local server_id="$1"

  cb_ensure_token_and_curl_opts ensure_valid_token || return 1

  local resp stop_http
  cb_step_safe_curl_into resp "Shutdown" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$server_id/action/stop" -d '{
    "pause": {}
  }' || return 1
  stop_http="${SAFE_CURL_HTTP_CODE:-?}" # 폴링 전 action HTTP 보존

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
  # ACTIVE 전제 → Soft/Hard → Shutdown; 서브는 return 만, FAIL/PASS는 여기서만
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

# (레거시 Nova2 경로 제거됨 — Nova1 단일 흐름)
