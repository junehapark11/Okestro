#!/bin/bash
# Contrabass Nova 리소스 생성 (DHCP/STATIC/NONSTOP·배치·제어).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.contrabass.env"

CB_CREATE_TITLE_NOVA="Nova 리소스 생성"

if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$SCRIPT_DIR/cb_create_common.sh"
source "$SCRIPT_DIR/cb_create_report.inc.sh"

# 인스턴스 status만 조회 (quiet curl; 폴링용)
_nova_get_instance_status() {
  local instance_id="$1" resp
  # safe_curl 대신 quiet curl — 폴링 시 로그·HTTP 전역 변수 오염 방지
  # CURL_OPTS 에 max-time 없음 → API가 멈추면 ACTIVE 대기가 무한 대기처럼 보일 수 있어 상한 둠
  local _cto="${NOVA_STATUS_POLL_CONNECT_TIMEOUT:-15}"
  local _mto="${NOVA_STATUS_POLL_MAX_TIME:-45}"
  resp=$(curl "${CURL_OPTS[@]}" --connect-timeout "$_cto" --max-time "$_mto" \
    -X GET "$DOMAIN/compute/servers/$instance_id" 2>/dev/null)
  echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo ""
}

# Nova 시나리오: try_step·tee 로그·ids.contrabass.env
create_nova_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_nova_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_create_log_init "$LOG_FILE"

  # fd 3: 원래 stdout 보관 — 마지막에 요약만 터미널로 복구
  exec 3>&1
  exec > >(tee -a "$LOG_FILE") 2>&1

  local total=0 success=0 fail=0
  local -a failed_steps=()

  source "$SCRIPT_DIR/cb_create_try_step.inc.sh"

  TS=$(date +%y%m%d%H%M) # 리소스 이름·jq 접두에 공통 타임스탬프
  CB_RES_P="$(cb_res_prefix)"
  INSTANCE_NAME1="${CB_RES_P}dhcp-$TS"
  INSTANCE_NAME2="${CB_RES_P}static-$TS"
  INSTANCE_NAME3="${CB_RES_P}nonstop-$TS"
  NOVA_JQ_VOL_SNAP_FOR_INST1_PREFIX="snapshot for snapshot-${CB_RES_P}dhcp-"
  NOVA_JQ_STATIC_NAME_PREFIX="${CB_RES_P}static-"
  NOVA_JQ_VOL_SNAP_STATIC_PREFIX="snapshot for ${CB_RES_P}static-"
  
  INSTANCE_WAIT_TIMEOUT=300
  INSTANCE_WAIT_INTERVAL=5

  cb_create_require_env_vars "Nova 사전조건" \
    FLAVOR_ID DHCP_NETWORK_ID STATIC_NETWORK_ID SG_ID SG_NAME VOLUME_TYPE_ID \
    PORT_ID MIG_FLAVOR_ID ADDITIONAL_PORT_ID NONSTOP_FLAVOR_ID || return 1

  # 01. INT-CON-014 — 인스턴스 생성 (DHCP)
  create_instance_dhcp() {
    local resp rc msg
    # POST 생성 → returnCode·본문 ID 검증 → NOVA1_INSTANCE1_ID 설정
    cb_create_safe_curl_into resp "Instance 생성 (DHCP)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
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
    }' || { cb_create_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business_here "$rc" "$msg"
      return 1
    fi

    NOVA1_INSTANCE1_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp") || return 1
    if [[ -n "$NOVA1_INSTANCE1_ID" && "$NOVA1_INSTANCE1_ID" != "null" && "$NOVA1_INSTANCE1_ID" != "" ]]; then
      echo "요청 결과"
      printf '  %-10s : %s\n' "returnCode" "${rc:-200}"
      printf '  %-10s : %s\n' "Name" "$INSTANCE_NAME1"
      printf '  %-10s : %s\n' "ID" "$NOVA1_INSTANCE1_ID"
      echo ""
      cb_create_pass_here
      return 0
    fi
    cb_create_fail_validate_here "DHCP Instance ID 없음 또는 null" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "이름: ${INSTANCE_NAME1:-}"
    return 1
  }

  # ACTIVE 폴링; $3=1이면 ERROR에서도 종료(인스턴스 3)
  _wait_nova_instance_active_simple() {
    local instance_id="$1"
    local instance_name="$2"
    local break_on_error="${3:-0}"
    if [[ -z "$instance_id" || "$instance_id" == "null" ]]; then
      cb_create_fail_validate_here "인스턴스 ID가 없습니다. 앞 단계(생성) 성공 여부를 확인하세요." "이름: ${instance_name:-?}"
      return 1
    fi
    local max_attempts=$((INSTANCE_WAIT_TIMEOUT / INSTANCE_WAIT_INTERVAL))
    local status=""
    echo "⏳ ACTIVE 상태 대기 (최대 ${INSTANCE_WAIT_TIMEOUT}초)"
    printf '  %-10s : %s\n' "Name" "${instance_name:-?}"
    # $3=1: 인스턴스3은 ERROR면 즉시 빠져서 PASS/FAIL 분기(조기 종료)
    for _i in $(seq 1 $max_attempts); do
      sleep $INSTANCE_WAIT_INTERVAL
      status=$(_nova_get_instance_status "$instance_id")
      [[ "$status" == "ACTIVE" ]] && break
      [[ "$break_on_error" == "1" && "$status" == "ERROR" ]] && break
    done
    printf '  %-10s : %s\n' "최종 상태" "${status:-}"
    echo ""
    if [[ "$status" == "ACTIVE" ]]; then
      cb_create_pass_here
      return 0
    fi
    cb_create_fail_reason_here "ACTIVE 상태 도달 실패 (최종 상태: ${status:-?})"
    return 1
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
    cb_create_safe_curl_into resp "$curl_label" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$instance_id" || { cb_create_fail_http_after_safe_curl; return 1; }
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business_here "$rc" "$msg"
      cb_create_dump_json "$resp"
      return 1
    fi

    local instance_name status flavor_id
    instance_name=$(safe_jq '.data.server.name' "$resp")
    status=$(safe_jq '.data.server.status' "$resp")
    flavor_id=$(safe_jq '.data.server.flavor.id' "$resp")

    local _d_name="$instance_name" _d_status="$status" _d_flavor="$flavor_id"
    [[ -z "$_d_name" || "$_d_name" == "null" ]] && _d_name="-"
    [[ -z "$_d_status" || "$_d_status" == "null" ]] && _d_status="-"
    [[ -z "$_d_flavor" || "$_d_flavor" == "null" ]] && _d_flavor="-"

    echo "📄 인스턴스 상세"
    printf '  %-10s : %s\n' "Name" "$_d_name"
    printf '  %-10s : %s\n' "Status" "$_d_status"
    printf '  %-10s : %s\n' "Flavor ID" "$_d_flavor"

    # inst1: resize·스냅 / inst2: 백업 필터 / inst3: 무중단 — 글로벌 변수 채움
    case "$extras" in
      inst1)
        INSTANCE1_HOST_NAME=$(safe_jq '.data.server.osExtSrvAttrHost' "$resp")
        INSTANCE1_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$resp")
        local _d_host="$INSTANCE1_HOST_NAME" _d_vol="$INSTANCE1_VOLUME_ID"
        [[ -z "$_d_host" || "$_d_host" == "null" ]] && _d_host="-"
        [[ -z "$_d_vol" || "$_d_vol" == "null" ]] && _d_vol="-"
        printf '  %-10s : %s\n' "Host Name" "$_d_host"
        printf '  %-10s : %s\n' "Volume ID" "$_d_vol"
        ;;
      inst2)
        INSTANCE2_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$resp")
        INSTANCE2_CREATED_AT=$(safe_jq '.data.server.createdAt // .data.server.created // empty' "$resp")
        local _d_v2="$INSTANCE2_VOLUME_ID" _d_ca="$INSTANCE2_CREATED_AT"
        [[ -z "$_d_v2" || "$_d_v2" == "null" ]] && _d_v2="-"
        [[ -z "$_d_ca" || "$_d_ca" == "null" ]] && _d_ca="-"
        printf '  %-10s : %s\n' "Volume ID" "$_d_v2"
        printf '  %-10s : %s\n' "Created At" "$_d_ca"
        ;;
      inst3)
        INSTANCE3_HOST_NAME=$(safe_jq '.data.server.osExtSrvAttrHost' "$resp")
        local _d_h3="$INSTANCE3_HOST_NAME"
        [[ -z "$_d_h3" || "$_d_h3" == "null" ]] && _d_h3="-"
        printf '  %-10s : %s\n' "Host Name" "$_d_h3"
        ;;
    esac
    echo ""

    if [[ -n "$instance_name" && "$instance_name" != "null" ]]; then
      cb_create_pass_here
      return 0
    fi
    cb_create_fail_validate_here "instance_name 누락 또는 null" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}"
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
    
    echo "백업 스케줄 시간: ${backup_hour}시 ${backup_minute}분 (현재 + 4분)"
    
    local resp
    cb_create_safe_curl_into resp "Instance 생성 (STATIC IP) - 스냅샷 자동생성 활성화" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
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
    }' || { cb_create_fail_http_after_safe_curl; return 1; }

    local rc msg
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business_here "$rc" "$msg"
      return 1
    fi

    NOVA1_INSTANCE2_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp") || return 1
    if [[ -n "$NOVA1_INSTANCE2_ID" && "$NOVA1_INSTANCE2_ID" != "null" ]]; then
      echo ""
      echo "요청 결과"
      printf '  %-10s : %s\n' "returnCode" "${rc:-200}"
      printf '  %-10s : %s\n' "Name" "$INSTANCE_NAME2"
      printf '  %-10s : %s\n' "ID" "$NOVA1_INSTANCE2_ID"
      echo ""
      cb_create_pass_here
      return 0
    fi
    cb_create_fail_validate_here "STATIC Instance ID 없음 또는 null" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "이름: ${INSTANCE_NAME2:-}"
    return 1
  }

  # 16. INT-CON-021 — 인스턴스 생성 (무중단 테스트용)
  create_instance_nonstop() {
    local resp rc msg
    cb_create_safe_curl_into resp "Instance 생성 (NONSTOP)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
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
    }' || { cb_create_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_create_rc_ok "$rc"; then
      cb_create_fail_business_here "$rc" "$msg"
      return 1
    fi

    NOVA1_INSTANCE3_ID=$(safe_jq '.data.server.id // .data.id // .id' "$resp") || return 1
    if [[ -n "$NOVA1_INSTANCE3_ID" && "$NOVA1_INSTANCE3_ID" != "null" ]]; then
      echo "요청 결과"
      printf '  %-10s : %s\n' "returnCode" "${rc:-200}"
      printf '  %-10s : %s\n' "Name" "$INSTANCE_NAME3"
      printf '  %-10s : %s\n' "ID" "$NOVA1_INSTANCE3_ID"
      echo ""
      cb_create_pass_here
      return 0
    fi
    cb_create_fail_validate_here "Instance 3 ID 없음 또는 null" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "이름: ${INSTANCE_NAME3:-}"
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
    
    cb_create_safe_curl_into resp "Instance 목록 조회" "${CURL_OPTS[@]}" -X GET "$url" || { cb_create_fail_http_after_safe_curl; return 1; }
    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if ! cb_create_rc_ok "$return_code"; then
      cb_create_fail_business_here "$return_code" "$msg"
      cb_create_dump_json "$resp"
      return 1
    fi

    local total_count=$(safe_jq '.data | length' "$resp")
    if [[ "$total_count" == "null" || "$total_count" == "0" ]]; then
      cb_create_fail_validate_here "인스턴스 목록이 비어 있음 (total_count: $total_count)"
      return 1
    fi

    echo "조회 결과"
    printf '  %-14s : %s\n' "returnCode" "$return_code"
    printf '  %-14s : %s\n' "총 인스턴스 수" "$total_count"
    echo ""
    echo "최근 생성 인스턴스"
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

    while IFS='|' read -r index instance_id instance_name instance_status; do
      ((count++))
      printf '  [%s] %s | %s\n' "$index" "$instance_name" "$instance_status"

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
    echo "대상 인스턴스 확인"
    printf '  %-8s : %s\n' "DHCP" "$dhcp_found_text"
    printf '  %-8s : %s\n' "STATIC" "$static_found_text"
    echo ""

    if [[ "$instance1_found" == "true" && "$instance2_found" == "true" ]]; then
      cb_create_pass_here
      return 0
    fi
    cb_create_fail_validate_here \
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

    echo "인스턴스 상태 확인"
    local _d_rc_n="${INSTANCE_NAME1:-?}" _d_rc_s="${instance_status:-}"
    [[ -z "$_d_rc_s" ]] && _d_rc_s="-"
    printf '  %-7s : %s\n' "Name" "$_d_rc_n"
    printf '  %-7s : %s\n' "Status" "$_d_rc_s"
    echo ""

    if [[ "$instance_status" != "ACTIVE" ]]; then
      cb_create_fail_reason_here "ACTIVE 상태가 아니므로 웹 콘솔 생성 불가 (현재: ${instance_status:-?})"
      return 1
    fi

    local resp
    local url="$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID/remote-consoles"
    cb_create_safe_curl_into resp "웹콘솔 접근 생성" "${CURL_OPTS[@]}" -X POST "$url" -d '{
      "remote_console": {
        "protocol": "vnc",
        "type": "novnc"
      }
    }' || { cb_create_fail_http_after_safe_curl; return 1; }

    local console_type console_protocol return_code msg
    console_type=$(safe_jq '.data.remote_console.type' "$resp")
    console_protocol=$(safe_jq '.data.remote_console.protocol' "$resp")
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    if cb_create_rc_ok "$return_code"; then
      echo "   웹콘솔 정보"
      echo "      프로토콜: ${console_protocol:-?}"
      echo "      타입: ${console_type:-?}"
      cb_create_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $return_code"
      return 0
    fi
    cb_create_fail_business_here "$return_code" "$msg"
    cb_create_dump_json "$resp"
    return 1
  }

  # 09. INT-CON-020 — 인스턴스 사양 변경 (Instance 1을 마이그레이션 플레이버로 변경)
  resize_instance1() {
    # 일반 resize(nonStop=false); hostName은 상세조회에서 채운 INSTANCE1_HOST_NAME
    if [[ -z "$MIG_FLAVOR_ID" ]]; then
      cb_create_fail_validate_here "마이그레이션 플레이버 ID가 없습니다. 사전조건을 먼저 실행해주세요."
      return 1
    fi

    local resp
    cb_create_safe_curl_into resp "Instance 1 사양 변경" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID/action/resize" -d '{
      "resize": {
        "flavorRef": "'"$MIG_FLAVOR_ID"'",
        "nonStopResize": false,
        "providerId": "'"$PROVIDER_ID"'",
        "hostName": "'"$INSTANCE1_HOST_NAME"'"
      }
    }' || { cb_create_fail_http_after_safe_curl; return 1; }

    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    echo "   사양 변경 (마이그레이션 flavor)"
    printf '      %-11s : %s\n' "인스턴스" "${INSTANCE_NAME1:-}"
    printf '      %-11s : %s\n' "이전 Flavor" "$FLAVOR_ID"
    printf '      %-11s : %s\n' "이후 Flavor" "$MIG_FLAVOR_ID"

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      cb_create_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $return_code" "요청 수락 (RESIZE 진행)"
      return 0
    fi
    cb_create_fail_business_here "$return_code" "$msg"
    return 1
  }

  # 10. INT-CON-020 — 인스턴스 사양 변경 후 상태 확인
  check_instance1_resize_status() {
    local max_attempts=12
    local -i max_dots=20
    local dots="" status=""
    local i
    echo "⏳ 사양 변경 후 상태 확인 (최대 60초, 5초 간격) · ${INSTANCE_NAME1:-?}"
    # ACTIVE·VERIFY_RESIZE·ERROR 중 하나면 폴링 중단 후 아래에서 PASS/FAIL
    for i in $(seq 1 $max_attempts); do
      sleep 5
      status=$(_nova_get_instance_status "$NOVA1_INSTANCE1_ID")
      (( ${#dots} < max_dots )) && dots+="."
      if [[ "$status" == "ACTIVE" ]] || [[ "$status" == "VERIFY_RESIZE" ]] || [[ "$status" == "ERROR" ]]; then
        break
      fi
    done
    echo "   [${dots}] 최종 상태: ${status:-}"

    if [[ "$status" == "ACTIVE" ]]; then
      cb_create_pass_here "$(printf '%-11s : %s' "이름" "$INSTANCE_NAME1")" "상태: ACTIVE (변경 완료)"
      return 0
    fi
    if [[ "$status" == "VERIFY_RESIZE" ]]; then
      cb_create_pass_here "$(printf '%-11s : %s' "이름" "$INSTANCE_NAME1")" "상태: VERIFY_RESIZE (확인 단계)"
      return 0
    fi
    if [[ "$status" == "ERROR" ]]; then
      cb_create_fail_validate_here "$(printf '%-11s : %s' "이름" "$INSTANCE_NAME1")" "상태: ERROR"
      return 1
    fi
    cb_create_fail_validate_here "$(printf '%-11s : %s' "이름" "$INSTANCE_NAME1")" "상태: ${status:-?} (60초 타임아웃)"
    return 1
  }

  # 11. INT-CON-020 — 인스턴스 사양 변경 후 ACTIVE 상태 대기 (RESIZE → VERIFY_RESIZE → ACTIVE)
  wait_instance1_resize_to_active() {
    local max_attempts=120
    local -i max_dots=20
    local dots="" status="" i
    echo "⏳ 사양 변경 후 ACTIVE 복구 대기 (최대 600초, 5초 간격) · ${INSTANCE_NAME1:-?}"
    # VERIFY_RESIZE 이후 최종 ACTIVE까지; ERROR면 실패
    for i in $(seq 1 $max_attempts); do
      sleep 5
      status=$(_nova_get_instance_status "$NOVA1_INSTANCE1_ID")
      (( ${#dots} < max_dots )) && dots+="."
      if [[ "$status" == "ACTIVE" ]] || [[ "$status" == "ERROR" ]]; then
        break
      fi
    done
    echo "   [${dots}] 최종 상태: ${status:-}"

    if [[ "$status" == "ACTIVE" ]]; then
      # 직후 단계(네트워크·스냅) 안정화용 고정 대기
      echo "⏳ ACTIVE 상태 안정화를 위해 60초 대기..."
      sleep 60
      cb_create_pass_here "$(printf '%-11s : %s' "이름" "$INSTANCE_NAME1")" "상태: ACTIVE (60초 안정화 완료)"
      return 0
    fi
    if [[ "$status" == "ERROR" ]]; then
      cb_create_fail_validate_here "$(printf '%-11s : %s' "이름" "$INSTANCE_NAME1")" "상태: ERROR (RESIZE→ACTIVE 대기 중)"
      return 1
    fi
    cb_create_fail_validate_here "$(printf '%-11s : %s' "이름" "$INSTANCE_NAME1")" "상태: ${status:-?} (600초 타임아웃)"
    return 1
  }

  # 12. INT-CON-022 — 인스턴스 1에 네트워크 추가 (추가 STATIC 포트 연결)
  attach_network_to_instance1() {
    # 사전조건에서 만든 고정 IP 포트를 os-interface로 부착
    if [[ -z "$ADDITIONAL_PORT_ID" ]]; then
      cb_create_fail_validate_here "추가 STATIC 포트 ID가 없습니다. 사전조건을 먼저 실행해주세요."
      return 1
    fi

    local resp
    cb_create_safe_curl_into resp "인스턴스 1에 네트워크 추가" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID/os-interface" -d '{
      "interfaceAttachment": {
        "portId": "'"$ADDITIONAL_PORT_ID"'"
      }
    }' || { cb_create_fail_http_after_safe_curl; return 1; }

    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    local interface_id=$(safe_jq '.data.interfaceAttachment.id' "$resp")
    local port_id=$(safe_jq '.data.interfaceAttachment.portId' "$resp")
    local mac_address=$(safe_jq '.data.interfaceAttachment.macAddr' "$resp")
    local ip_address=$(safe_jq '.data.interfaceAttachment.fixedIps[0].ipAddress' "$resp")

    echo "인스턴스 네트워크 추가 결과"
    printf '   %-11s : %s\n' "인스턴스" "${INSTANCE_NAME1:-}"
    printf '   %-11s : %s\n' "추가 포트" "$ADDITIONAL_PORT_ID"
    echo ""
    printf '   %-11s : %s\n' "Interface" "${interface_id:-?}"
    printf '   %-11s : %s\n' "Port ID" "${port_id:-?}"
    printf '   %-11s : %s\n' "MAC" "${mac_address:-?}"
    printf '   %-11s : %s\n' "IP" "${ip_address:-?}"

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      cb_create_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $return_code" "추가 포트 연결 완료"
      return 0
    fi
    cb_create_fail_business_here "$return_code" "$msg"
    return 1
  }

  # 13. INT-CON-023 — 인스턴스 1 스냅샷 생성
  create_instance1_snapshot() {
    local SNAPSHOT_NAME="snapshot-${CB_RES_P}dhcp-$TS"

    local resp
    cb_create_safe_curl_into resp "인스턴스 1 스냅샷 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/snapshots" -d '{
      "snapshot": {
        "name": "'"$SNAPSHOT_NAME"'"
      },
      "serverId": "'"$NOVA1_INSTANCE1_ID"'",
      "projectId": "'"$PROJECT_ID"'"
    }' || { cb_create_fail_http_after_safe_curl; return 1; }

    local return_code msg snapshot_id
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    # Contrabass 응답: 스냅샷 식별자는 imageId
    snapshot_id=$(safe_jq '.data.imageId' "$resp")

    echo "인스턴스 스냅샷 생성 결과"
    printf '   %-11s : %s\n' "인스턴스" "${INSTANCE_NAME1:-}"
    printf '   %-11s : %s\n' "스냅샷 이름" "$SNAPSHOT_NAME"
    echo ""
    printf '   %-11s : %s\n' "Snapshot ID" "${snapshot_id:-?}"
    printf '   %-11s : %s\n' "Server ID" "${NOVA1_INSTANCE1_ID:-?}"

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      SNAPSHOT_ID="$snapshot_id"
      cb_create_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $return_code" "스냅샷 생성 요청 수락"
      return 0
    fi
    cb_create_fail_business_here "$return_code" "$msg"
    return 1
  }

  # 14. INT-CON-023 — 인스턴스 스냅샷(이미지) 상태 확인 및 AVAILABLE 대기
  wait_snapshot_available() {
    if [[ -z "$SNAPSHOT_ID" ]]; then
      cb_create_fail_validate_here "스냅샷 ID가 없습니다. 스냅샷 생성을 먼저 실행해주세요."
      return 1
    fi
    
    local max_attempts=120
    echo -n "⏳ 인스턴스 스냅샷 AVAILABLE 상태 대기 (최대 600초)"

    for i in $(seq 1 $max_attempts); do
      sleep 5
      local resp status
      # 이미지 API는 폴링만 — safe_curl 생략
      resp=$(curl "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/images/$SNAPSHOT_ID" 2>/dev/null)
      status=$(echo "$resp" | $JQ_CMD -r '.data.image.status // .data.status // empty' 2>/dev/null || echo "")

      echo -n "."

      # Glance 계열: active ≈ 사용 가능(AVAILABLE)
      if [[ "$status" == "active" || "$status" == "ACTIVE" ]]; then
        echo " [ACTIVE]"
        cb_create_pass_here "인스턴스 스냅샷 준비 완료 (ACTIVE/AVAILABLE)"
        return 0
      fi

      if [[ "$status" == "error" || "$status" == "ERROR" || "$status" == "killed" || "$status" == "KILLED" ]]; then
        echo " [$status]"
        cb_create_fail_validate_here "인스턴스 스냅샷이 에러 상태입니다: $status"
        cb_create_dump_json "$resp"
        return 1
      fi
    done
    
    echo " [TIMEOUT]"
    cb_create_fail_validate_here "인스턴스 스냅샷 AVAILABLE 상태 대기 실패 (상태: $status, 600초 타임아웃)"
    cb_create_dump_json "$resp"
    return 1
  }

  # 15. INT-CON-023 — 스냅샷으로부터 인스턴스 생성
  create_instance_from_snapshot() {
    SNAP_INSTANCE_NAME="snap-${CB_RES_P}dhcp-$TS"
    # blockDevice sourceType=image, uuid=SNAPSHOT_ID 로 부트 볼륨 생성
    if [[ -z "$SNAPSHOT_ID" ]]; then
      cb_create_fail_validate_here "스냅샷 ID가 없습니다. 스냅샷 생성을 먼저 실행해주세요."
      return 1
    fi
    
    local resp
    cb_create_safe_curl_into resp "스냅샷으로부터 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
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
    }' || { cb_create_fail_http_after_safe_curl; return 1; }

    local return_code msg server_id server_name server_status
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    server_id=$(safe_jq '.data.server.id' "$resp")
    server_name=$(safe_jq '.data.server.name' "$resp")
    server_status=$(safe_jq '.data.server.status' "$resp")

    echo "   스냅샷 기반 인스턴스 생성 결과"
    printf '   %-11s : %s\n' "이름" "$SNAP_INSTANCE_NAME"
    printf '   %-11s : %s\n' "스냅샷 ID" "$SNAPSHOT_ID"
    printf '   %-11s : %s\n' "Flavor" "$FLAVOR_ID"
    printf '   %-11s : %s\n' "네트워크" "$DHCP_NETWORK_ID"
    echo ""
    printf '   %-11s : %s\n' "Server ID" "${server_id:-?}"
    printf '   %-11s : %s\n' "Name" "${server_name:-?}"
    printf '   %-11s : %s\n' "Status" "${server_status:-?}"

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      NOVA1_SNAP_INSTANCE_ID="$server_id"
      SNAP_INSTANCE_NAME="$server_name"
      cb_create_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $return_code" "스냅샷 부트 인스턴스 생성 요청 수락"
      return 0
    fi
    cb_create_fail_business_here "$return_code" "$msg"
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
    cb_create_safe_curl_into resp "무중단 인스턴스 설정 (ON)" "${CURL_OPTS[@]}" -X PUT "$DOMAIN/compute/servers/$NOVA1_INSTANCE3_ID" -d '{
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
    }' || { cb_create_fail_http_after_safe_curl; return 1; }

    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    echo "   무중단 인스턴스 설정 결과"
    printf '      %-11s : %s\n' "인스턴스" "${INSTANCE_NAME3:-}"
    printf '      %-11s : %s\n' "ID" "${NOVA1_INSTANCE3_ID:-?}"
    echo ""
    printf '      %-11s : %s\n' "maxCpu" "12"
    printf '      %-11s : %s\n' "maxMemory" "16384 MB"
    printf '      %-11s : %s\n' "hostName" "$INSTANCE3_HOST_NAME"
    printf '      %-11s : %s\n' "providerId" "${PROVIDER_ID:-?}"

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      cb_create_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $return_code" "무중단 설정 요청 수락"
      return 0
    fi
    cb_create_fail_business_here "$return_code" "$msg"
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
    cb_create_safe_curl_into resp "$curl_label" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$NOVA1_INSTANCE3_ID/action/resize" -d '{
      "resize": {
        "flavorRef": "'"$flavor_ref"'",
        "nonStopResize": true,
        "flavorCpu": "'"$cpu_json"'",
        "flavorMemory": "'"$mem_json"'",
        "providerId": "'"$PROVIDER_ID"'",
        "hostName": "'"$INSTANCE3_HOST_NAME"'"
      }
    }' || { cb_create_fail_http_after_safe_curl; return 1; }

    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    echo "   $result_title"
    printf '      %-11s : %s\n' "인스턴스" "${INSTANCE_NAME3:-}"
    printf '      %-11s : %s\n' "Flavor" "$flavor_ref"
    printf '      %-11s : %s\n' "nonStop" "true"
    printf '      %-11s : %s\n' "CPU" "$cpu_disp"
    printf '      %-11s : %s\n' "Memory" "$mem_disp"
    echo ""
    printf '      %-11s : %s\n' "hostName" "${INSTANCE3_HOST_NAME:-?}"
    printf '      %-11s : %s\n' "providerId" "${PROVIDER_ID:-?}"

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      cb_create_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $return_code" "$pass_msg"
      return 0
    fi
    cb_create_fail_business_here "$return_code" "$msg"
    return 1
  }

  # 21. INT-CON-021 — 무중단 인스턴스 변경 1차 (마이그레이션 플레이버로 증가)
  nonstop_resize_instance3_to_migration() {
    if [[ -z "$MIG_FLAVOR_ID" ]]; then
      cb_create_fail_validate_here "마이그레이션 플레이버 ID가 없습니다. 사전조건을 먼저 실행해주세요."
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
      cb_create_fail_validate_here "무중단 인스턴스용 플레이버 ID가 없습니다. 사전조건을 먼저 실행해주세요."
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
    cb_create_safe_curl_into resp "가장 최근 볼륨 스냅샷 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots" || { cb_create_fail_http_after_safe_curl; return 1; }
    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    if [[ "$return_code" != "200" ]]; then
      cb_create_fail_business_here "$return_code" "$msg"
      cb_create_dump_json "$resp"
      return 1
    fi

    if [[ -z "$INSTANCE1_VOLUME_ID" || "$INSTANCE1_VOLUME_ID" == "null" ]]; then
      cb_create_fail_validate_here "Instance 1의 볼륨 ID가 없습니다. Instance 1 상세조회를 먼저 실행해주세요."
      return 1
    fi

    local latest_snapshot
    local data_type
    data_type=$(safe_jq '.data | type' "$resp")

    # API가 .data 배열 vs .data.snapshots 객체 — 동일 필터로 최신 1건 선택
    echo "   볼륨 스냅샷 목록 조회"
    echo "   Instance1 기준: volumeId 일치 또는 이름 접두 일치 후보 중 createdAt 최신 1건"
    printf '      %-14s : %s\n' "인스턴스" "${INSTANCE_NAME1:-?}"
    printf '      %-14s : %s\n' "volumeId" "$INSTANCE1_VOLUME_ID"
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

      echo "   선택된 스냅샷"
      printf '      %-14s : %s\n' "스냅샷 ID" "${SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID:-?}"
      printf '      %-14s : %s\n' "이름" "${snapshot_name:-?}"
      printf '      %-14s : %s\n' "상태" "${snapshot_status:-?}"
      printf '      %-14s : %s\n' "원본 volumeId" "${SNAPSHOT_SOURCE_VOLUME_ID:-?}"
      printf '      %-14s : %s\n' "크기(GB)" "${snapshot_size:-?}"
      printf '      %-14s : %s\n' "생성일" "${created_at:-?}"
      cb_create_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $return_code" \
        "Instance1 volumeId·이름 접두 조건에 맞는 스냅샷 1건"
      return 0
    fi

    SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID=""
    SNAPSHOT_SOURCE_VOLUME_ID=""
    cb_create_fail_validate_here \
      "조건에 맞는 볼륨 스냅샷이 없습니다." \
      "기대: volumeId=${INSTANCE1_VOLUME_ID} 또는 name 접두 \"${NOVA_JQ_VOL_SNAP_FOR_INST1_PREFIX}\"" \
      "인스턴스 스냅샷 단계 성공 여부·동기화 지연을 확인하세요."
    return 1
  }

  # 25. INT-CON-027 — 호스트 개수 조회
  get_compute_hosts_count() {
    local resp
    cb_create_safe_curl_into resp "호스트 개수 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/hypervisors/compute-hosts" || { cb_create_fail_http_after_safe_curl; return 1; }
    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    if [[ "$return_code" != "200" ]]; then
      cb_create_fail_business_here "$return_code" "$msg"
      cb_create_dump_json "$resp"
      return 1
    fi

    local hosts_count
    hosts_count=$($JQ_CMD -r '.data | length' <<<"$resp" 2>/dev/null || echo "0")
    [[ "$hosts_count" =~ ^[0-9]+$ ]] || hosts_count=0

    echo "   호스트 개수 조회 결과"
    printf '      %-14s : %s\n' "호스트 수" "$hosts_count"
    echo ""

    if (( hosts_count > 0 )); then
      echo "   호스트 목록"
      $JQ_CMD -r '.data[]? | "      - " + (.hostname // .id // "?")' <<<"$resp" 2>/dev/null || echo "      (목록 파싱 실패)"
    fi

    HOSTS_COUNT="$hosts_count"
    cb_create_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $return_code" \
      "호스트 ${HOSTS_COUNT}대 (HOSTS_COUNT 반영)"
    return 0
  }

  # 26. INT-CON-027 — 서버 그룹 생성
  create_server_group() {
    BATCH_GROUP_NAME="${CB_RES_P}batch-group-$TS"
    
    local resp
    cb_create_safe_curl_into resp "배치 그룹 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/server-groups" -d '{
      "server_group": {
        "name": "'"$BATCH_GROUP_NAME"'",
        "policy": "anti-affinity",
        "projectId": "'"$PROJECT_ID"'",
        "rules": {}
      }
    }' || { cb_create_fail_http_after_safe_curl; return 1; }

    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    local server_group_id=$(safe_jq '.data.id' "$resp")
    local server_group_name=$(safe_jq '.data.name' "$resp")
    local server_group_policy=$(safe_jq '.data.policy' "$resp")

    echo "   배치 그룹 생성 결과"
    printf '      %-12s : %s\n' "이름" "${server_group_name:-?}"
    printf '      %-12s : %s\n' "그룹 ID" "${server_group_id:-?}"
    printf '      %-12s : %s\n' "정책" "${server_group_policy:-?}"
    echo ""

    if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
      BATCH_GROUP_ID="$server_group_id"
      BATCH_GROUP_NAME="$server_group_name"
      cb_create_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $return_code" \
        "배치 그룹 생성 완료 (${BATCH_GROUP_NAME})"
      return 0
    fi

    cb_create_fail_business_here "$return_code" "$msg"
    cb_create_dump_json "$resp"
    return 1
  }

  # 27. INT-CON-027 — 배치 그룹에 인스턴스 생성 및 Anti-affinity 정책 검증
  create_instance_in_batch_group() {
    if [[ -z "$BATCH_GROUP_ID" ]]; then
      cb_create_fail_validate_here "배치 그룹 ID가 없습니다. 배치 그룹을 먼저 생성해주세요."
      return 1
    fi

    if [[ -z "$HOSTS_COUNT" || "$HOSTS_COUNT" -eq 0 ]]; then
      cb_create_fail_validate_here "호스트 개수가 0입니다. 호스트를 확인해주세요."
      return 1
    fi

    # 호스트 수+1번 생성 시도: 마지막 1대는 배치 불가 → ERROR 또는 API 거부로 검증
    local instances_to_create=$((HOSTS_COUNT + 1))
    local -a BATCH_INSTANCE_IDS=()
    local -a BATCH_INSTANCE_NAMES=()

    echo "   배치 그룹 인스턴스 생성 (anti-affinity)"
    printf '      %-22s : %s\n' "호스트 수" "$HOSTS_COUNT"
    printf '      %-22s : %s\n' "생성할 인스턴스 개수" "$instances_to_create (호스트+1)"
    printf '      %-22s : %s\n' "BATCH_GROUP_ID" "$BATCH_GROUP_ID"
    echo ""

    local i
    for i in $(seq 1 "$instances_to_create"); do
      BATCH_INSTANCE_NAME="${CB_RES_P}batch-$TS-$i"
      local inst_label="$BATCH_INSTANCE_NAME"

      echo "   [$i/$instances_to_create] 생성 요청: $inst_label"

      local resp
      cb_create_safe_curl_into resp "[$i/$instances_to_create] 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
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
        cb_create_fail_reason_here "API 호출 실패" \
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
      # 응답 이름이 비면 요청명으로 대기·FAIL 메시지 정합
      local wait_name="${server_name:-$inst_label}"

      if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
        BATCH_INSTANCE_IDS+=("$server_id")
        BATCH_INSTANCE_NAMES+=("$server_name")
        if [[ ${#BATCH_INSTANCE_IDS[@]} -gt 0 ]]; then
          BATCH_INSTANCE_ID="${BATCH_INSTANCE_IDS[0]}"
          BATCH_INSTANCE_NAME="${BATCH_INSTANCE_NAMES[0]}"
          BATCH_ALL_INSTANCE_IDS=$(IFS=','; echo "${BATCH_INSTANCE_IDS[*]}")
        fi

        printf '      요청 완료  id=%s  name=%s  returnCode=%s  (누적 %d대)\n' \
          "${server_id:-?}" "${wait_name:-?}" "$return_code" "${#BATCH_INSTANCE_IDS[@]}"

        if [[ $i -eq $instances_to_create ]]; then
          # 초과 분: 스케줄러가 ERROR로 둔다는 전제 (대기 안내는 check_instance_error_state → _cb_nova_poll_instance_status)
          if check_instance_error_state "$server_id" "$wait_name"; then
            echo "      anti-affinity 검증 성공: 호스트 개수($HOSTS_COUNT)를 초과하는 인스턴스가 ERROR 상태로 변경됨"
            break
          fi
          return 1
        fi

        if wait_instance_active "$server_id" "$wait_name"; then
          echo "      ✓ ACTIVE 확인됨"
        else
          return 1
        fi
      else
        printf '      거부/실패  returnCode=%s\n' "${return_code:-?}"
        [[ -n "$msg" && "$msg" != "null" ]] && printf '      message: %s\n' "$msg"

        if [[ $i -eq $instances_to_create ]]; then
          # 플랫폼에 따라 마지막 요청이 HTTP 거절로 끝나는 경우
          echo "      anti-affinity 검증 성공: 호스트 개수($HOSTS_COUNT)를 초과하는 인스턴스 생성이 API 레벨에서 차단됨"
          break
        fi

        cb_create_fail_validate_here "예상 외: ${i}번째 생성 실패 (returnCode: ${return_code:-?})" "$msg"
        cb_create_dump_json "$resp"
        return 1
      fi
    done

    if [[ ${#BATCH_INSTANCE_IDS[@]} -gt 0 ]]; then
      BATCH_INSTANCE_ID="${BATCH_INSTANCE_IDS[0]}"
      BATCH_INSTANCE_NAME="${BATCH_INSTANCE_NAMES[0]}"
      BATCH_ALL_INSTANCE_IDS=$(IFS=','; echo "${BATCH_INSTANCE_IDS[*]}")
    else
      BATCH_INSTANCE_ID=""
      BATCH_INSTANCE_NAME=""
      BATCH_ALL_INSTANCE_IDS=""
    fi

    local successful_instances=${#BATCH_INSTANCE_IDS[@]}
    echo "   요약"
    printf '      %-22s : %s\n' "저장된 인스턴스 수" "$successful_instances"
    printf '      %-22s : %s\n' "BATCH_INSTANCE_ID" "${BATCH_INSTANCE_ID:-없음}"
    printf '      %-22s : %s\n' "BATCH_INSTANCE_NAME" "${BATCH_INSTANCE_NAME:-없음}"
    printf '      %-22s : %s\n' "BATCH_ALL_INSTANCE_IDS" "${BATCH_ALL_INSTANCE_IDS:-없음}"
    echo ""

    if (( successful_instances > 0 )); then
      cb_create_pass_here
      return 0
    fi

    cb_create_fail_validate_here "배치 인스턴스 ID가 비어 있습니다. (루프 종료 후 저장 0건)"
    return 1
  }

  # 배치용 상태 폴링; want=ACTIVE|ERROR
  _cb_nova_poll_instance_status() {
    local instance_id="$1"
    local instance_name="$2"
    local want="$3"
    local empty_msg="$4"
    local max_attempts=60

    if [[ -z "$instance_id" || "$instance_id" == "null" ]]; then
      cb_create_fail_validate_here "$empty_msg"
      return 1
    fi

    local j resp status=""
    local _poll_max_sec=$((max_attempts * 5))
    if [[ "$want" == "ACTIVE" ]]; then
      echo "      ⏳ ACTIVE 대기 중 (최대 ${_poll_max_sec}초) · ${instance_name:-?}"
    else
      echo "      ⏳ ERROR 전이 대기 (최대 ${_poll_max_sec}초) · ${instance_name:-?}"
    fi

    for j in $(seq 1 $max_attempts); do
      sleep 5
      cb_create_safe_curl_into resp "인스턴스 상태 확인" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$instance_id" 2>/dev/null
      status=$(safe_jq '.data.server.status // empty' "$resp" 2>/dev/null || echo "")
      # ACTIVE: 정상 기동 대기 / ERROR: anti-affinity 초과분 전이 대기
      if [[ "$want" == "ACTIVE" ]]; then
        [[ "$status" == "ACTIVE" ]] && break
        if [[ "$status" == "ERROR" ]]; then
          printf '      상태: ERROR · %s\n' "${instance_name:-?}"
          cb_create_fail_validate_here "인스턴스 생성 중 오류 발생 (상태: ERROR)"
          return 1
        fi
      else
        [[ "$status" == "ERROR" ]] && break
      fi
    done
    echo ""
    printf '      상태: %s · %s\n' "${status:-?}" "${instance_name:-?}"

    if [[ "$want" == "ACTIVE" ]]; then
      [[ "$status" == "ACTIVE" ]] && return 0
      cb_create_fail_validate_here "인스턴스 상태 비정상: ${status:-?} (300초 타임아웃)"
      return 1
    fi
    if [[ "$status" == "ERROR" ]]; then
      echo "      인스턴스 ERROR 상태로 전이됨 (anti-affinity)"
      return 0
    fi
    cb_create_fail_validate_here "인스턴스가 ERROR 상태가 되지 않음: ${status:-?} (300초 타임아웃)"
    return 1
  }

  # 27a. INT-CON-027 보조 — 배치 anti-affinity 루프 내 ACTIVE 대기
  wait_instance_active() {
    _cb_nova_poll_instance_status "$1" "$2" ACTIVE "ACTIVE 대기: 인스턴스 ID가 비어 있습니다."
  }

  # 27b. INT-CON-027 보조 — 배치 anti-affinity 마지막 인스턴스 ERROR 대기
  check_instance_error_state() {
    _cb_nova_poll_instance_status "$1" "$2" ERROR "ERROR 전이 확인: 인스턴스 ID가 비어 있습니다."
  }

  # 29. INT-CON-018 — Instance 2의 백업 스케줄 스냅샷 조회
  find_backup_snapshot_for_instance2() {
    # ① 인스턴스 스냅 목록에서 백업 스케줄 후보 → ② 볼륨 스냅에서 짝 맞춤
    if [[ -z "$NOVA1_INSTANCE2_ID" || "$NOVA1_INSTANCE2_ID" == "null" ]]; then
      cb_create_fail_validate_here "Instance 2 ID(NOVA1_INSTANCE2_ID)가 없습니다."
      return 1
    fi

    local resp
    cb_create_safe_curl_into resp "Instance 2 백업 스케줄 스냅샷 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/snapshots?serverId=$NOVA1_INSTANCE2_ID" || { cb_create_fail_http_after_safe_curl; return 1; }
    local return_code msg
    return_code=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    if [[ "$return_code" != "200" ]]; then
      cb_create_fail_business_here "$return_code" "$msg"
      cb_create_dump_json "$resp"
      return 1
    fi

    local latest_snapshot
    local instance_created_at="${INSTANCE2_CREATED_AT:-}"
    [[ -z "$instance_created_at" || "$instance_created_at" == "null" ]] && instance_created_at=""

    echo "   Instance 2 인스턴스 스냅샷 조회"
    printf '      %-22s : %s\n' "data 타입" "$(safe_jq '.data | type // "null"' "$resp")"
    echo "      목록:"
    echo "$resp" | $JQ_CMD -r '
      (.data // null | if . == null then [] elif type == "array" then . elif type == "object" then (.images // []) else [] end)
      | .[]?
      | "        - id=\(.id) name=\(.name) serverId=\(.serverId // "?") instanceId=\(.instanceId // "?") createdAt=\(.createdAt // "?")"
    '

    echo "      필터 조건"
    printf '        %-20s : %s\n' "Instance2 ID" "$NOVA1_INSTANCE2_ID"
    printf '        %-20s : %s\n' "이름 접두" "${NOVA_JQ_STATIC_NAME_PREFIX}"
    if [[ -n "$instance_created_at" ]]; then
      printf '        %-20s : %s\n' "Instance2 생성 시각" "$instance_created_at"
    else
      printf '        %-20s : %s\n' "Instance2 생성 시각" "없음"
    fi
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
      local snapshot_server_id=$(safe_jq '.serverId // "null"' "$latest_snapshot")
      local snapshot_instance_id=$(safe_jq '.instanceId // "null"' "$latest_snapshot")

      if [[ -n "$BACKUP_SNAPSHOT_ID" && "$BACKUP_SNAPSHOT_ID" != "null" ]]; then
        echo "   백업 스케줄 인스턴스 스냅샷 발견"
        printf '      %-14s : %s\n' "ID" "${BACKUP_SNAPSHOT_ID:-?}"
        printf '      %-14s : %s\n' "이름" "${snapshot_name:-?}"
        printf '      %-14s : %s\n' "생성일" "${created_at:-?}"
        printf '      %-14s : %s\n' "serverId" "${snapshot_server_id:-?}"
        printf '      %-14s : %s\n' "instanceId" "${snapshot_instance_id:-?}"
        if [[ -n "$INSTANCE2_CREATED_AT" && "$INSTANCE2_CREATED_AT" != "null" ]]; then
          printf '      %-14s : %s\n' "Inst2 생성 시각" "$INSTANCE2_CREATED_AT"
        fi
        echo ""
      else
        cb_create_fail_validate_here "인스턴스 자동스냅샷 생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 스냅샷이 생성되지 않았습니다."
        return 1
      fi
    else
      if [[ -n "$INSTANCE2_CREATED_AT" && "$INSTANCE2_CREATED_AT" != "null" ]]; then
        cb_create_fail_validate_here "인스턴스 자동스냅샷 생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 스냅샷이 생성되지 않았습니다." \
          "Instance 2 생성 시간: $INSTANCE2_CREATED_AT"
      else
        cb_create_fail_validate_here "인스턴스 자동스냅샷 생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 스냅샷이 생성되지 않았습니다."
      fi
      return 1
    fi

    # 볼륨 스냅: volumeId 또는 static 이름 접두로 최신 1건
    if [[ -z "$INSTANCE2_VOLUME_ID" || "$INSTANCE2_VOLUME_ID" == "null" ]]; then
      local instance2_resp
      cb_create_safe_curl_into instance2_resp "Instance 2 상세조회 (볼륨 ID 확인)" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE2_ID" || { cb_create_fail_http_after_safe_curl; return 1; }
      INSTANCE2_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$instance2_resp")
    fi

    if [[ -z "$INSTANCE2_VOLUME_ID" || "$INSTANCE2_VOLUME_ID" == "null" ]]; then
      cb_create_fail_validate_here "Instance 2의 볼륨 ID를 찾을 수 없습니다."
      return 1
    fi

    local volume_resp
    cb_create_safe_curl_into volume_resp "Instance 2 백업 스케줄 볼륨 스냅샷 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots" || { cb_create_fail_http_after_safe_curl; return 1; }
    local volume_return_code volume_msg
    volume_return_code=$(safe_jq '.returnCode // empty' "$volume_resp")
    volume_msg=$(safe_jq '.message // .data.message // empty' "$volume_resp")

    if [[ "$volume_return_code" != "200" ]]; then
      cb_create_fail_business_here "$volume_return_code" "$volume_msg"
      cb_create_dump_json "$volume_resp"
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
      local volume_snapshot_created_at=$(safe_jq '.createdAt' "$latest_volume_snapshot")

      if [[ -n "$BACKUP_VOLUME_SNAPSHOT_ID" && "$BACKUP_VOLUME_SNAPSHOT_ID" != "null" ]]; then
        echo "   백업 스케줄 볼륨 스냅샷 발견:"
        printf '      %-14s : %s\n' "ID" "${BACKUP_VOLUME_SNAPSHOT_ID:-?}"
        printf '      %-14s : %s\n' "이름" "${volume_snapshot_name:-?}"
        printf '      %-14s : %s\n' "생성일" "${volume_snapshot_created_at:-?}"
        printf '      %-14s : %s\n' "volumeId" "${INSTANCE2_VOLUME_ID:-?}"
        echo ""
        cb_create_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $volume_return_code" \
          "인스턴스·볼륨 백업 스케줄 스냅샷 조회 완료"
        return 0
      else
        cb_create_fail_validate_here "볼륨 스냅샷 자동생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 볼륨 스냅샷이 생성되지 않았습니다."
        return 1
      fi
    else
      cb_create_fail_validate_here "볼륨 스냅샷 자동생성 실패: Instance 2 ($NOVA1_INSTANCE2_ID)에 대한 백업 스케줄 볼륨 스냅샷이 생성되지 않았습니다."
      return 1
    fi
  }

  # try_step 순서·의존성 고정 (함수 주석 번호·요약과 동일)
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

  # 시나리오 변수를 ids.contrabass.env에 누적
  echo "" >> "$IDS_FILE"
  echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Nova resources created at $(date '+%Y-%m-%d %H:%M:%S') " >> "$IDS_FILE"
  cat >> "$IDS_FILE" <<EOF
export NOVA1_INSTANCE1_ID=$NOVA1_INSTANCE1_ID
export NOVA1_INSTANCE2_ID=$NOVA1_INSTANCE2_ID
export NOVA1_INSTANCE3_ID=$NOVA1_INSTANCE3_ID
export NOVA1_SNAP_INSTANCE_ID=$NOVA1_SNAP_INSTANCE_ID
export VOL_NOVA1_SNAP_INSTANCE_ID=${VOL_NOVA1_SNAP_INSTANCE_ID:-}
export INSTANCE_NAME1=$INSTANCE_NAME1
export INSTANCE_NAME2=$INSTANCE_NAME2
export INSTANCE_NAME3=$INSTANCE_NAME3
export SNAP_INSTANCE_NAME=$SNAP_INSTANCE_NAME
export VOL_SNAP_INSTANCE_NAME=${VOL_SNAP_INSTANCE_NAME:-}
export SNAPSHOT_ID=$SNAPSHOT_ID
export VOLUME_SNAPSHOT_ID=${VOLUME_SNAPSHOT_ID:-}
export BACKUP_SNAPSHOT_ID=$BACKUP_SNAPSHOT_ID
export BACKUP_VOLUME_SNAPSHOT_ID=$BACKUP_VOLUME_SNAPSHOT_ID
export INSTANCE1_VOLUME_ID=$INSTANCE1_VOLUME_ID
export INSTANCE2_VOLUME_ID=$INSTANCE2_VOLUME_ID
export SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID=$SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID
export SNAPSHOT_SOURCE_VOLUME_ID=${SNAPSHOT_SOURCE_VOLUME_ID:-}
export BATCH_GROUP_ID=$BATCH_GROUP_ID
export BATCH_GROUP_NAME=$BATCH_GROUP_NAME
export BATCH_INSTANCE_ID=$BATCH_INSTANCE_ID
export BATCH_INSTANCE_NAME=$BATCH_INSTANCE_NAME
export BATCH_ALL_INSTANCE_IDS=$BATCH_ALL_INSTANCE_IDS
export HOSTS_COUNT=$HOSTS_COUNT
EOF

  cb_create_emit_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_NOVA" "$total" "$success" "$fail" "${failed_steps[@]}"

  exec 1>&3 3>&-
  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" != "1" ]]; then
    read -rp "계속하려면 Enter를 누르세요 > " _
  fi
}

# --- INT-CON-029 인스턴스 제어 (Soft/Hard/Shutdown) ---

# 28a. INT-CON-029 보조 — 제어 테스트·리부트/셧다운 후 상태 대기
check_instance_status() {
  local server_id="$1"
  local max_attempts=60
  local interval=5

  # 리부트 성공: ACTIVE / 셧다운 성공: SHUTOFF 등 종료계열
  echo "   토큰 유효성 확인"
  cb_ensure_token_and_curl_opts ensure_valid_token || return 1
  echo "   인스턴스 상태 대기 (최대 5분, ${interval}초 간격)"
  for i in $(seq 1 $max_attempts); do
    local status
    status=$(_nova_get_instance_status "$server_id")

    echo -n "."
    if [[ "$status" == "ACTIVE" ]]; then
      echo ""
      printf '      상태: ACTIVE\n'
      return 0
    elif [[ "$status" == "SHUTOFF" || "$status" == "STOPPED" || "$status" == "SHUTDOWN" || "$status" == "TERMINATED" ]]; then
      echo ""
      printf '      상태: %s\n' "$status"
      return 0
    elif [[ "$status" == "ERROR" ]]; then
      echo ""
      printf '      상태: ERROR\n'
      return 1
    fi

    sleep $interval
  done

  echo ""
  printf '      상태: TIMEOUT (5분 초과)\n'
  return 1
}

# Soft/Hard reboot POST·ACTIVE 복구 대기
_nova_reboot_soft_or_hard() {
  local server_id="$1"
  local type_upper="$2"
  local path_lower="$3"

  echo "   토큰 갱신 ($path_lower Reboot 전)"
  cb_ensure_token_and_curl_opts refresh_or_issue || return 1
  echo "   $type_upper Reboot 요청"

  local body
  body=$(printf '{"reboot":{"type":"%s"}}' "$type_upper")
  local resp reboot_http
  cb_create_safe_curl_into resp "$type_upper Reboot" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$server_id/action/reboot/$path_lower" -d "$body" || { cb_create_fail_http_after_safe_curl; return 1; }
  # 이후 check_instance_status는 quiet curl이라 여기서 HTTP 고정
  reboot_http="${SAFE_CURL_HTTP_CODE:-?}"

  local return_code msg
  return_code=$(safe_jq '.returnCode // empty' "$resp")
  msg=$(safe_jq '.message // .data.message // empty' "$resp")
  if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
    printf '      API 수락  returnCode=%s\n' "$return_code"
    if check_instance_status "$server_id"; then
      cb_create_pass_here "HTTP: $reboot_http" "returnCode: $return_code" \
        "$type_upper Reboot 완료 (ACTIVE 복구)"
      return 0
    fi
    cb_create_fail_validate_here "$type_upper Reboot 후 ACTIVE 상태 복구 실패"
    return 1
  fi
  cb_create_fail_business_here "$return_code" "$msg"
  cb_create_dump_json "$resp"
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
  
  echo "   토큰 유효성 확인"
  cb_ensure_token_and_curl_opts ensure_valid_token || return 1
  echo "   Shutdown 요청"

  local resp stop_http
  cb_create_safe_curl_into resp "Shutdown" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers/$server_id/action/stop" -d '{
    "pause": {}
  }' || { cb_create_fail_http_after_safe_curl; return 1; }
  stop_http="${SAFE_CURL_HTTP_CODE:-?}" # 폴링 전 action HTTP 보존

  local return_code msg
  return_code=$(safe_jq '.returnCode // empty' "$resp")
  msg=$(safe_jq '.message // .data.message // empty' "$resp")
  if [[ "$return_code" == "200" || "$return_code" == "202" ]]; then
    printf '      API 수락  returnCode=%s\n' "$return_code"
    echo "   Shutdown 완료 대기"
    if check_instance_status "$server_id"; then
      cb_create_pass_here "HTTP: $stop_http" "returnCode: $return_code" \
        "Shutdown 완료 (종료 상태 확인)"
      return 0
    fi
    cb_create_fail_validate_here "Shutdown 상태 확인 실패"
    return 1
  fi
  cb_create_fail_business_here "$return_code" "$msg"
  cb_create_dump_json "$resp"
  return 1
}

# 28. INT-CON-029 — 인스턴스 제어 (Soft/Hard/Shutdown) 테스트 메인 함수
test_instance_control() {
  local script_start_time=$(date +%s)
  # ACTIVE 전제 → Soft/Hard → Shutdown; 실패는 하위 함수에서 FAIL, 여기서는 집계만
  echo "   토큰 유효성 확인"
  cb_ensure_token_and_curl_opts ensure_valid_token || return 1
  echo ""
  echo "   인스턴스 제어 테스트 시작 (INT-CON-029)"
  ui_divider thin
  printf '      %-18s : %s\n' "대상" "NOVA1_INSTANCE1_ID (DHCP)"
  printf '      %-18s : %s\n' "인스턴스 ID" "${NOVA1_INSTANCE1_ID:-?}"
  printf '      %-18s : %s\n' "인스턴스 이름" "${INSTANCE_NAME1:-?}"
  echo ""

  if [[ -z "$NOVA1_INSTANCE1_ID" || "$NOVA1_INSTANCE1_ID" == "null" ]]; then
    cb_create_fail_validate_here "NOVA1_INSTANCE1_ID가 설정되지 않았습니다."
    return 1
  fi

  echo "   사전 상태 확인"
  local resp
  cb_create_safe_curl_into resp "인스턴스 상태 확인" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$NOVA1_INSTANCE1_ID" || { cb_create_fail_http_after_safe_curl; return 1; }
  local current_status instance_name
  current_status=$(safe_jq '.data.server.status // empty' "$resp")
  instance_name=$(safe_jq '.data.server.name // empty' "$resp")

  printf '      %-18s : %s\n' "이름" "${instance_name:-?}"
  printf '      %-18s : %s\n' "현재 상태" "${current_status:-?}"
  echo ""

  if [[ "$current_status" != "ACTIVE" ]]; then
    echo "      경고: ACTIVE가 아니어서 제어 테스트를 진행하지 않습니다."
    cb_create_fail_validate_here "제어 테스트 전제 불충족: 인스턴스가 ACTIVE가 아님 (현재: ${current_status:-?})"
    return 1
  fi
  
  local control_total=0 control_success=0 control_fail=0
  local -a control_failed_steps=()

  echo "   [1/3] Soft Reboot 테스트"
  ui_divider thin
  ((control_total++))
  if soft_reboot_instance "$NOVA1_INSTANCE1_ID"; then
    ((control_success++))
  else
    ((control_fail++))
    control_failed_steps+=("Soft Reboot 테스트")
  fi
  echo ""

  echo "   [2/3] Hard Reboot 테스트"
  ui_divider thin
  ((control_total++))
  if hard_reboot_instance "$NOVA1_INSTANCE1_ID"; then
    ((control_success++))
  else
    ((control_fail++))
    control_failed_steps+=("Hard Reboot 테스트")
  fi
  echo ""

  echo "   [3/3] Shutdown 테스트"
  ui_divider thin
  ((control_total++))
  if shutdown_instance "$NOVA1_INSTANCE1_ID"; then
    ((control_success++))
  else
    ((control_fail++))
    control_failed_steps+=("Shutdown 테스트")
  fi
  echo ""

  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))
  local hours=$((elapsed / 3600))
  local minutes=$(((elapsed % 3600) / 60))
  local seconds=$((elapsed % 60))
  
  echo "   인스턴스 제어 테스트 완료"
  ui_divider thin
  echo "Timestamp       : $(date '+%Y-%m-%d %H:%M:%S')"
  printf "%-15s : %02d:%02d:%02d\n" "Elapsed Time" "$hours" "$minutes" "$seconds"
  printf "%-15s : %2d\n" "Total" "$control_total"
  printf "%-15s : %2d\n" "Passed" "$control_success"
  printf "%-15s : %2d\n" "Failed" "$control_fail"
  
  if (( control_fail > 0 )); then
    echo ""
    local _cfs
    _cfs=()
    for _s in "${control_failed_steps[@]}"; do
      _cfs+=("- $_s")
    done
    cb_create_fail_validate_here "일부 제어 테스트 실패" "${_cfs[@]}"
  fi
  ui_divider thin
  echo ""

  if [[ $control_fail -eq 0 ]]; then
    return 0
  else
    return 1
  fi
}

# (레거시 Nova2 경로 제거됨 — Nova1 단일 흐름)
