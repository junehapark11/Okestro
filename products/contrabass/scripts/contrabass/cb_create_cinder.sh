#!/bin/bash
# Contrabass Cinder 리소스 생성 (볼륨·QoS·멀티어태치·스냅샷).

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.contrabass.env"

# cb_step_emit_summary «시나리오»
CB_CREATE_TITLE_CINDER="Cinder 리소스 생성"

# cb_common.sh 로드 (공통 함수 및 설정)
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
source "$SCRIPT_DIR/cb_step_report.inc.sh"

# Nova _nova_get_instance_status 와 동일: 폴링 시 quiet curl + 타임아웃
_cinder_get_instance_status() {
  local instance_id="$1" resp
  local _cto="${CINDER_STATUS_POLL_CONNECT_TIMEOUT:-15}"
  local _mto="${CINDER_STATUS_POLL_MAX_TIME:-45}"
  resp=$(curl "${CURL_OPTS[@]}" --connect-timeout "$_cto" --max-time "$_mto" \
    -X GET "$DOMAIN/compute/servers/$instance_id" 2>/dev/null)
  echo "$resp" | $JQ_CMD -r '.data.server.status // empty' 2>/dev/null || echo ""
}

_cinder_get_volume_status() {
  local volume_id="$1" resp
  local _cto="${CINDER_STATUS_POLL_CONNECT_TIMEOUT:-15}"
  local _mto="${CINDER_STATUS_POLL_MAX_TIME:-45}"
  resp=$(curl "${CURL_OPTS[@]}" --connect-timeout "$_cto" --max-time "$_mto" \
    -X GET "$DOMAIN/block-storage/volumes/$volume_id" 2>/dev/null)
  echo "$resp" | $JQ_CMD -r '.data.volume.status // empty' 2>/dev/null || echo ""
}

# $1=instance_id $2=Name 표시 $3=대기 제목(⏳ 제외) $4=pass 메시지 $5=실패 문구 앞부분 $6=max_attempts(기본 60)
_cinder_poll_instance_until_active() {
  local instance_id="$1"
  local name_disp="$2"
  local wait_title="$3"
  local pass_msg="$4"
  local fail_base="$5"
  local max_attempts="${6:-60}"
  local status=""
  echo "⏳ ${wait_title} (최대 $((max_attempts * 5))초)"
  printf '   %-14s : %s\n' "Name" "$name_disp"
  local _i
  for _i in $(seq 1 $max_attempts); do
    sleep 5
    status=$(_cinder_get_instance_status "$instance_id")
    [[ "$status" == "ACTIVE" ]] && break
  done
  printf '   %-14s : %s\n' "최종 상태" "${status:-}"
  if [[ "$status" == "ACTIVE" ]]; then
    cb_step_pass_here "$pass_msg"
    return 0
  fi
  cb_step_fail_validate_here "${fail_base} (최종: ${status:-?})"
  return 1
}

# $1=volume_id $2=기대 status $3=대기 제목 $4=pass $5=실패 앞부분 $6=max_attempts(기본 24) $7=비어있지 않으면 volumeId 한 줄 출력
_cinder_poll_volume_until_status() {
  local vid="$1"
  local want="$2"
  local wait_title="$3"
  local pass_msg="$4"
  local fail_base="$5"
  local max_attempts="${6:-24}"
  local show_vid="${7:-}"
  local status=""
  echo "⏳ ${wait_title} (최대 $((max_attempts * 5))초)"
  [[ -n "$show_vid" ]] && printf '   %-14s : %s\n' "volumeId" "$vid"
  local _i
  for _i in $(seq 1 $max_attempts); do
    sleep 5
    status=$(_cinder_get_volume_status "$vid")
    [[ "$status" == "$want" ]] && break
  done
  printf '   %-14s : %s\n' "최종 상태" "${status:-}"
  if [[ "$status" == "$want" ]]; then
    cb_step_pass_here "$pass_msg"
    return 0
  fi
  cb_step_fail_validate_here "${fail_base} (최종: ${status:-?})"
  return 1
}

create_cinder_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_cinder_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  exec 3>&1
  cb_step_log_redirect_tee "$LOG_FILE"

  local total=0 success=0 fail=0
  local -a failed_steps=()

  source "$SCRIPT_DIR/cb_try_step.inc.sh"

  cb_resolve_volume_type_from_precondition

  cb_step_require_env_vars "Cinder 사전조건" \
    FLAVOR_ID DHCP_NETWORK_ID SG_NAME VOLUME_TYPE_ID IMAGE_ID || return 1

  TS=$(date +%y%m%d%H%M)
  prefix="$(cb_res_prefix)"

  # 1. INT-CON-038 — 공유 가능 볼륨 타입 생성
  create_cinder_shared_volume_type() {
    local CINDER_VOLUME_TYPE_NAME="${prefix}vt-shared-$TS"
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
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local volume_type_id volume_type_name multiattach
    volume_type_id=$(safe_jq '.data.volumeType.id // .data.id // .id' "$resp")
    volume_type_name=$(safe_jq '.data.volumeType.name' "$resp")
    multiattach=$(safe_jq '.data.volumeType.extraSpecs.multiattach' "$resp")
    if [[ -z "$volume_type_id" || "$volume_type_id" == "null" ]]; then
      cb_step_fail_validate_here "볼륨 타입 ID 추출 실패"
      cb_step_dump_json "$resp"
      return 1
    fi
    CINDER_VOLUME_TYPE_ID="$volume_type_id"
    CINDER_VOLUME_TYPE_NAME="$volume_type_name"

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "volumeTypeId" "$volume_type_id"
    printf '   %-14s : %s\n' "multiattach" "${multiattach:-?}"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
    return 0
  }


  # 2. INT-CON-038 — DHCP 인스턴스 1 생성
  create_cinder_dhcp_instance1() {
    local CINDER_INSTANCE_NAME1="${prefix}vm-shared-1-$TS"
    local resp rc msg
    cb_step_safe_curl_into resp "Cinder용 DHCP 인스턴스 1 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$CINDER_INSTANCE_NAME1"'",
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
        "configDrive": false,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'"
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local server_id server_name server_status
    server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    server_name=$(safe_jq '.data.server.name' "$resp")
    server_status=$(safe_jq '.data.server.status' "$resp")
    if [[ -z "$server_id" || "$server_id" == "null" ]]; then
      cb_step_fail_validate_here "인스턴스 1 ID 추출 실패"
      cb_step_dump_json "$resp"
      return 1
    fi
    CINDER_INSTANCE_ID1="$server_id"
    CINDER_INSTANCE_NAME1="$server_name"

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "Name" "${CINDER_INSTANCE_NAME1:-}"
    printf '   %-14s : %s\n' "Server ID" "$server_id"
    printf '   %-14s : %s\n' "Status" "${server_status:-?}"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
    return 0
  }

  # 3. INT-CON-038 — 인스턴스 1 ACTIVE 대기
  wait_cinder_instance1_active() {
    if [[ -z "$CINDER_INSTANCE_ID1" || "$CINDER_INSTANCE_ID1" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_INSTANCE_ID1 없음"
      return 1
    fi
    _cinder_poll_instance_until_active "$CINDER_INSTANCE_ID1" "${CINDER_INSTANCE_NAME1:-?}" \
      "인스턴스 1 ACTIVE 대기" "인스턴스 1 ACTIVE" "인스턴스 1 ACTIVE 실패" 60
  }

  # 4. INT-CON-038 — DHCP 인스턴스 2 생성
  create_cinder_dhcp_instance2() {
    local CINDER_INSTANCE_NAME2="${prefix}vm-shared-2-$TS"
    local resp rc msg
    cb_step_safe_curl_into resp "Cinder용 DHCP 인스턴스 2 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$CINDER_INSTANCE_NAME2"'",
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
        "configDrive": false,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'"
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local server_id server_name server_status
    server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    server_name=$(safe_jq '.data.server.name' "$resp")
    server_status=$(safe_jq '.data.server.status' "$resp")
    if [[ -z "$server_id" || "$server_id" == "null" ]]; then
      cb_step_fail_validate_here "인스턴스 2 ID 추출 실패"
      cb_step_dump_json "$resp"
      return 1
    fi
    CINDER_INSTANCE_ID2="$server_id"
    CINDER_INSTANCE_NAME2="$server_name"

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "Name" "${CINDER_INSTANCE_NAME2:-}"
    printf '   %-14s : %s\n' "Server ID" "$server_id"
    printf '   %-14s : %s\n' "Status" "${server_status:-?}"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
    return 0
  }

  # 5. INT-CON-038 — 인스턴스 2 ACTIVE 대기
  wait_cinder_instance2_active() {
    if [[ -z "$CINDER_INSTANCE_ID2" || "$CINDER_INSTANCE_ID2" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_INSTANCE_ID2 없음"
      return 1
    fi
    _cinder_poll_instance_until_active "$CINDER_INSTANCE_ID2" "${CINDER_INSTANCE_NAME2:-?}" \
      "인스턴스 2 ACTIVE 대기" "인스턴스 2 ACTIVE" "인스턴스 2 ACTIVE 실패" 60
  }

  # 6. INT-CON-038 — 공유 볼륨 생성 (멀티어태치)
  create_shared_volume_for_instances() {
    local SHARED_VOLUME_NAME="${prefix}vol-shared-$TS"
    if [[ -z "$CINDER_VOLUME_TYPE_ID" ]]; then
      cb_step_fail_validate_here "CINDER_VOLUME_TYPE_ID 없음"
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "공유 볼륨 생성 (멀티어태치)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$SHARED_VOLUME_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "size": 10,
        "volumeTypeId": "'"$CINDER_VOLUME_TYPE_ID"'",
        "imageId": "'"$IMAGE_ID"'"
      }
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local volume_id volume_name
    volume_id=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    volume_name=$(safe_jq '.data.volume.name' "$resp")
    if [[ -z "$volume_id" || "$volume_id" == "null" ]]; then
      cb_step_fail_validate_here "공유 볼륨 ID 추출 실패"
      cb_step_dump_json "$resp"
      return 1
    fi
    SHARED_VOLUME_FOR_INSTANCES_ID="$volume_id"
    SHARED_VOLUME_FOR_INSTANCES_NAME="$volume_name"

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "volumeId" "$volume_id"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
    return 0
  }

  # 7. INT-CON-038 — 공유 볼륨 available 대기
  wait_shared_volume_available() {
    if [[ -z "$SHARED_VOLUME_FOR_INSTANCES_ID" ]]; then
      cb_step_fail_validate_here "SHARED_VOLUME_FOR_INSTANCES_ID 없음"
      return 1
    fi
    _cinder_poll_volume_until_status "$SHARED_VOLUME_FOR_INSTANCES_ID" "available" "공유 볼륨 available 대기" \
      "공유 볼륨 available" "available 도달 실패" 24 1
  }

  # 8. INT-CON-038 — 공유 볼륨 → 인스턴스 1 연결
  attach_shared_volume_to_instance1() {
    local resp rc msg
    cb_step_safe_curl_into resp "공유 볼륨 → 인스턴스 1 연결" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/$SHARED_VOLUME_FOR_INSTANCES_ID/server/$CINDER_INSTANCE_ID1/action/attach-server" -d '{}' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    echo "연결 수락 · in-use 대기 (최대 120초)"
    local max_attempts=24 volume_status=""
    local _j
    for _j in $(seq 1 $max_attempts); do
      sleep 5
      volume_status=$(_cinder_get_volume_status "$SHARED_VOLUME_FOR_INSTANCES_ID")
      [[ "$volume_status" == "in-use" ]] && break
    done
    printf '   %-14s : %s\n' "볼륨 상태" "${volume_status:-?}"
    echo ""
    if [[ "$volume_status" == "in-use" ]]; then
      cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}" "인스턴스 1 in-use"
      return 0
    fi
    cb_step_fail_validate_here "in-use 도달 실패 (최종: ${volume_status:-?})"
    return 1
  }

  # 9. INT-CON-038 — 공유 볼륨 → 인스턴스 2 연결
  attach_shared_volume_to_instance2() {
    local pre_st
    pre_st=$(_cinder_get_volume_status "$SHARED_VOLUME_FOR_INSTANCES_ID")
    printf '   %-14s : %s\n' "연결 전 상태" "${pre_st:-?}"
    if [[ "$pre_st" != "in-use" ]]; then
      cb_step_fail_validate_here "볼륨이 in-use가 아님 (현재: ${pre_st:-?})" "인스턴스 1 연결 단계를 확인하세요."
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "공유 볼륨 → 인스턴스 2 연결" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/$SHARED_VOLUME_FOR_INSTANCES_ID/server/$CINDER_INSTANCE_ID2/action/attach-server" -d '{}' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    sleep 5
    local final_st
    final_st=$(_cinder_get_volume_status "$SHARED_VOLUME_FOR_INSTANCES_ID")
    printf '   %-14s : %s\n' "연결 후 상태" "${final_st:-?}"
    echo ""
    if [[ "$final_st" == "in-use" ]]; then
      cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "멀티 연결 후 in-use 유지"
      return 0
    fi
    cb_step_fail_validate_here "예상과 다른 볼륨 상태: ${final_st:-?}"
    return 1
  }

  # 10. INT-CON-040 — 스냅샷용 DHCP 인스턴스 생성
  create_cinder_dhcp_instance() {
    local CINDER_INSTANCE_NAME="${prefix}vm-snap-$TS"
    local resp rc msg
    cb_step_safe_curl_into resp "Cinder용 DHCP 인스턴스 생성 (스냅샷용)" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$CINDER_INSTANCE_NAME"'",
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
        "configDrive": true,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {}
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local server_id server_name server_status
    server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    server_name=$(safe_jq '.data.server.name' "$resp")
    server_status=$(safe_jq '.data.server.status' "$resp")
    if [[ -z "$server_id" || "$server_id" == "null" ]]; then
      cb_step_fail_validate_here "인스턴스 ID 추출 실패"
      cb_step_dump_json "$resp"
      return 1
    fi
    CINDER_INSTANCE_ID="$server_id"
    CINDER_INSTANCE_NAME="$server_name"

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "Name" "${CINDER_INSTANCE_NAME:-}"
    printf '   %-14s : %s\n' "Server ID" "$server_id"
    printf '   %-14s : %s\n' "Status" "${server_status:-?}"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
    return 0
  }

  # 11. INT-CON-040 — 스냅샷용 인스턴스 ACTIVE 대기
  wait_cinder_instance_active() {
    if [[ -z "$CINDER_INSTANCE_ID" || "$CINDER_INSTANCE_ID" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_INSTANCE_ID 없음"
      return 1
    fi
    _cinder_poll_instance_until_active "$CINDER_INSTANCE_ID" "${CINDER_INSTANCE_NAME:-?}" \
      "스냅샷용 인스턴스 ACTIVE 대기" "인스턴스 ACTIVE" "ACTIVE 도달 실패" 60
  }

  # 12. INT-CON-039 — 인스턴스용 볼륨 1 생성
  create_volume1_for_cinder_instance() {
    local VOLUME1_NAME="${prefix}vol-1-$TS"
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      cb_step_fail_validate_here "VOLUME_TYPE_ID 없음"
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "Cinder 인스턴스용 볼륨 1 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$VOLUME1_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "availabilityZone": "nova",
        "size": 10,
        "volumeTypeId": "'"$VOLUME_TYPE_ID"'"
      }
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local volume_id volume_name
    volume_id=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    volume_name=$(safe_jq '.data.volume.name' "$resp")
    if [[ -z "$volume_id" || "$volume_id" == "null" ]]; then
      cb_step_fail_validate_here "볼륨 1 ID 추출 실패"
      cb_step_dump_json "$resp"
      return 1
    fi
    CINDER_VOLUME1_ID="$volume_id"
    CINDER_VOLUME1_NAME="$volume_name"

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "volumeId" "$volume_id"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
    return 0
  }

  # 13. INT-CON-039 — 볼륨 1 available 대기
  wait_volume1_available() {
    if [[ -z "$CINDER_VOLUME1_ID" || "$CINDER_VOLUME1_ID" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_VOLUME1_ID 없음"
      return 1
    fi
    _cinder_poll_volume_until_status "$CINDER_VOLUME1_ID" "available" "볼륨 1 available 대기" \
      "볼륨 1 available" "볼륨 1 available 실패" 24
  }

  # 14. INT-CON-039 — 인스턴스용 볼륨 2 생성
  create_volume2_for_cinder_instance() {
    local VOLUME2_NAME="${prefix}vol-2-$TS"
    if [[ -z "$VOLUME_TYPE_ID" || "$VOLUME_TYPE_ID" == "null" ]]; then
      cb_step_fail_validate_here "VOLUME_TYPE_ID 없음"
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "Cinder 인스턴스용 볼륨 2 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes" -d '{
      "volume": {
        "name": "'"$VOLUME2_NAME"'",
        "description": "",
        "ownerProjectId": "'"$PROJECT_ID"'",
        "availabilityZone": "nova",
        "size": 10,
        "volumeTypeId": "'"$VOLUME_TYPE_ID"'"
      }
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local volume_id volume_name
    volume_id=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    volume_name=$(safe_jq '.data.volume.name' "$resp")
    if [[ -z "$volume_id" || "$volume_id" == "null" ]]; then
      cb_step_fail_validate_here "볼륨 2 ID 추출 실패"
      cb_step_dump_json "$resp"
      return 1
    fi
    CINDER_VOLUME2_ID="$volume_id"
    CINDER_VOLUME2_NAME="$volume_name"

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "volumeId" "$volume_id"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
    return 0
  }

  # 15. INT-CON-039 — 볼륨 2 available 대기
  wait_volume2_available() {
    if [[ -z "$CINDER_VOLUME2_ID" || "$CINDER_VOLUME2_ID" == "null" ]]; then
      cb_step_fail_validate_here "CINDER_VOLUME2_ID 없음"
      return 1
    fi
    _cinder_poll_volume_until_status "$CINDER_VOLUME2_ID" "available" "볼륨 2 available 대기" \
      "볼륨 2 available" "볼륨 2 available 실패" 24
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

    local resp rc msg
    cb_step_safe_curl_into resp "볼륨 1 인스턴스 연결" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/$CINDER_VOLUME1_ID/server/$CINDER_INSTANCE_ID/action/attach-server" -d '{}' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    echo "연결 수락 · in-use 대기 (최대 120초)"
    local max_attempts=24 volume_status=""
    local _j
    for _j in $(seq 1 $max_attempts); do
      sleep 5
      volume_status=$(_cinder_get_volume_status "$CINDER_VOLUME1_ID")
      [[ "$volume_status" == "in-use" ]] && break
    done
    printf '   %-14s : %s\n' "볼륨 상태" "${volume_status:-?}"
    echo ""
    if [[ "$volume_status" == "in-use" ]]; then
      cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}" "볼륨 1 in-use"
      return 0
    fi
    cb_step_fail_validate_here "볼륨 1 in-use 실패 (최종: ${volume_status:-?})"
    return 1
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

    local resp rc msg
    cb_step_safe_curl_into resp "볼륨 2 인스턴스 연결" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/$CINDER_VOLUME2_ID/server/$CINDER_INSTANCE_ID/action/attach-server" -d '{}' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    echo "연결 수락 · in-use 대기 (최대 120초)"
    local max_attempts=24 volume_status=""
    local _j
    for _j in $(seq 1 $max_attempts); do
      sleep 5
      volume_status=$(_cinder_get_volume_status "$CINDER_VOLUME2_ID")
      [[ "$volume_status" == "in-use" ]] && break
    done
    printf '   %-14s : %s\n' "볼륨 상태" "${volume_status:-?}"
    echo ""
    if [[ "$volume_status" == "in-use" ]]; then
      cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}" "볼륨 2 in-use"
      return 0
    fi
    cb_step_fail_validate_here "볼륨 2 in-use 실패 (최종: ${volume_status:-?})"
    return 1
  }

  # 18. INT-CON-040 — 스냅샷용 인스턴스 상세조회 (부트 볼륨 ID)
  get_cinder_instance_details() {
    if [[ -z "$CINDER_INSTANCE_ID" ]]; then
      cb_step_fail_validate_here "CINDER_INSTANCE_ID 없음"
      return 1
    fi
    local resp rc msg
    cb_step_safe_curl_into resp "Cinder 인스턴스 상세조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/compute/servers/$CINDER_INSTANCE_ID" || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local instance_name status flavor_id
    instance_name=$(safe_jq '.data.server.name' "$resp")
    status=$(safe_jq '.data.server.status' "$resp")
    flavor_id=$(safe_jq '.data.server.flavor.id' "$resp")
    CINDER_VOLUME_ID=$(safe_jq '.data.server.osExtendedVolumesVolumesAttached[0].id' "$resp")

    echo "인스턴스 상세"
    printf '   %-14s : %s\n' "Name" "${instance_name:-?}"
    printf '   %-14s : %s\n' "Status" "${status:-?}"
    printf '   %-14s : %s\n' "Flavor ID" "${flavor_id:-?}"
    printf '   %-14s : %s\n' "부트 Volume ID" "${CINDER_VOLUME_ID:-?}"
    echo ""
    if [[ -n "$instance_name" && "$instance_name" != "null" ]]; then
      cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
      return 0
    fi
    cb_step_fail_validate_here "instance_name 누락 또는 null"
    return 1
  }

  # 19. INT-CON-040 — 볼륨 스냅샷 생성
  create_cinder_volume_snapshot() {
    local VOLUME_SNAPSHOT_NAME="${prefix}snap-vol-$TS"
    if [[ -z "$CINDER_VOLUME_ID" ]]; then
      cb_step_fail_validate_here "CINDER_VOLUME_ID 없음" "상세조회 단계를 먼저 완료하세요."
      return 1
    fi

    local resp rc msg
    cb_step_safe_curl_into resp "Cinder 볼륨 스냅샷 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/snapshots" -d '{
      "snapshot": {
        "name": "'"$VOLUME_SNAPSHOT_NAME"'",
        "description": "",
        "volumeId": "'"$CINDER_VOLUME_ID"'",
        "force": true
      }
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local volume_snapshot_id
    volume_snapshot_id=$(safe_jq '.data.snapshot.id // .data.id // .id' "$resp")
    if [[ -z "$volume_snapshot_id" || "$volume_snapshot_id" == "null" ]]; then
      cb_step_fail_validate_here "스냅샷 ID 추출 실패"
      cb_step_dump_json "$resp"
      return 1
    fi
    CINDER_VOLUME_SNAPSHOT_ID="$volume_snapshot_id"

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "snapshotId" "$volume_snapshot_id"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
    return 0
  }

  # 20. INT-CON-040 — 볼륨 스냅샷 available 대기
  wait_cinder_volume_snapshot_available() {
    if [[ -z "$CINDER_VOLUME_SNAPSHOT_ID" ]]; then
      cb_step_fail_validate_here "CINDER_VOLUME_SNAPSHOT_ID 없음"
      return 1
    fi

    local max_attempts=120
    local status="" resp=""
    local _cto="${CINDER_STATUS_POLL_CONNECT_TIMEOUT:-15}"
    local _mto="${CINDER_STATUS_POLL_MAX_TIME:-45}"
    echo "⏳ 볼륨 스냅샷 available 대기 (최대 $((max_attempts * 5))초, 폴링은 quiet curl)"
    local _i
    for _i in $(seq 1 $max_attempts); do
      sleep 5
      resp=$(curl "${CURL_OPTS[@]}" --connect-timeout "$_cto" --max-time "$_mto" \
        -X GET "$DOMAIN/block-storage/volumes/snapshots" 2>/dev/null)
      status=$(echo "$resp" | $JQ_CMD -r ".data[] | select(.id == \"$CINDER_VOLUME_SNAPSHOT_ID\") | .status" 2>/dev/null || echo "")
      if [[ -z "$status" || "$status" == "null" ]]; then
        status=$(echo "$resp" | $JQ_CMD -r ".data.snapshots[]? | select(.id == \"$CINDER_VOLUME_SNAPSHOT_ID\") | .status" 2>/dev/null || echo "")
      fi
      echo -n "."

      if [[ "$status" == "available" ]]; then
        echo
        cb_step_pass_here "볼륨 스냅샷 available"
        return 0
      fi
      if [[ "$status" == "error" || "$status" == "error_deleting" ]]; then
        echo
        cb_step_fail_validate_here "스냅샷 오류 상태: $status"
        cb_step_dump_json "$resp" 30
        return 1
      fi
    done

    echo
    cb_step_fail_validate_here "available 타임아웃 (마지막 상태: ${status:-?})"
    cb_step_dump_json "$resp" 30
    return 1
  }

  # 21. INT-CON-040 — 볼륨 스냅샷 기반 인스턴스 생성
  create_instance_from_cinder_volume_snapshot() {
    local CINDER_VOL_SNAP_INSTANCE_NAME="${prefix}vm-snap-boot-$TS"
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
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local server_id server_name server_status
    server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    server_name=$(safe_jq '.data.server.name' "$resp")
    server_status=$(safe_jq '.data.server.status' "$resp")
    if [[ -z "$server_id" || "$server_id" == "null" ]]; then
      cb_step_fail_validate_here "인스턴스 ID 추출 실패"
      cb_step_dump_json "$resp"
      return 1
    fi
    CINDER_VOL_SNAP_INSTANCE_ID="$server_id"
    CINDER_VOL_SNAP_INSTANCE_NAME="$server_name"

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "Server ID" "$server_id"
    printf '   %-14s : %s\n' "Status" "${server_status:-?}"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
    return 0
  }

  # 22. INT-CON-040 — 스냅샷 부트 인스턴스 ACTIVE 대기
  wait_cinder_vol_snap_instance_active() {
    if [[ -z "$CINDER_VOL_SNAP_INSTANCE_ID" ]]; then
      cb_step_fail_validate_here "CINDER_VOL_SNAP_INSTANCE_ID 없음"
      return 1
    fi
    _cinder_poll_instance_until_active "$CINDER_VOL_SNAP_INSTANCE_ID" "${CINDER_VOL_SNAP_INSTANCE_NAME:-?}" \
      "스냅샷 부트 인스턴스 ACTIVE 대기" "스냅샷 인스턴스 ACTIVE" "ACTIVE 도달 실패" 60
  }

  # 23. INT-CON-041 — 볼륨 QoS 생성
  create_cinder_volume_qos() {
    local CINDER_QOS_NAME="${prefix}qos-$TS"
    local resp rc msg
    cb_step_safe_curl_into resp "Cinder용 볼륨 QoS 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type-qos" -d '{
      "qos_specs": {
        "name": "'"$CINDER_QOS_NAME"'",
        "consumer": "front-end"
      }
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local qos_id qos_name qos_consumer
    qos_id=$(safe_jq '.data.qosSpecs.id // .data.id // .id' "$resp")
    qos_name=$(safe_jq '.data.qosSpecs.name' "$resp")
    qos_consumer=$(safe_jq '.data.qosSpecs.consumer' "$resp")

    if [[ -z "$qos_id" || "$qos_id" == "null" ]]; then
      cb_step_fail_validate_here "QoS ID 추출 실패" "qos_id: ${qos_id:-}"
      cb_step_dump_json "$resp"
      return 1
    fi
    CINDER_QOS_ID="$qos_id"
    CINDER_QOS_NAME="$qos_name"

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "Name" "$CINDER_QOS_NAME"
    printf '   %-14s : %s\n' "QoS ID" "$qos_id"
    printf '   %-14s : %s\n' "Consumer" "${qos_consumer:-}"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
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
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "QoS ID" "$CINDER_QOS_ID"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
    return 0
  }

  # 25. INT-CON-041 — QoS 볼륨 타입 생성
  create_cinder_qos_volume_type() {
    local CINDER_QOS_VOLUME_TYPE_NAME="${prefix}vt-qos-$TS"
    local resp rc msg
    cb_step_safe_curl_into resp "Cinder용 QoS 볼륨 타입 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/volume-type" -d '{
      "volumeType": {
        "name": "'"$CINDER_QOS_VOLUME_TYPE_NAME"'",
        "description": "",
        "osVolumeTypeAccessIsPublic": true,
        "extraSpecs": {}
      }
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local volume_type_id volume_type_name
    volume_type_id=$(safe_jq '.data.volumeType.id // .data.id // .id' "$resp")
    volume_type_name=$(safe_jq '.data.volumeType.name' "$resp")
    if [[ -z "$volume_type_id" || "$volume_type_id" == "null" ]]; then
      cb_step_fail_validate_here "QoS 볼륨 타입 ID 추출 실패"
      cb_step_dump_json "$resp"
      return 1
    fi
    CINDER_QOS_VOLUME_TYPE_ID="$volume_type_id"
    CINDER_QOS_VOLUME_TYPE_NAME="$volume_type_name"

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "volumeTypeId" "$volume_type_id"
    printf '   %-14s : %s\n' "name" "${volume_type_name:-}"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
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
    cb_step_safe_curl_into resp "Cinder용 볼륨 타입과 QoS 연결" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/volume-type-qos/$CINDER_QOS_ID/associate?volumeTypeId=$CINDER_QOS_VOLUME_TYPE_ID" || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "qosId" "$CINDER_QOS_ID"
    printf '   %-14s : %s\n' "volumeTypeId" "$CINDER_QOS_VOLUME_TYPE_ID"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
    return 0
  }

  # 27. INT-CON-041 — QoS 연동 볼륨 생성
  create_qos_volume() {
    local QOS_VOLUME_NAME="${prefix}vol-qos-$TS"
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
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local volume_id volume_name volume_size volume_status
    volume_id=$(safe_jq '.data.volume.id // .data.id // .id' "$resp")
    volume_name=$(safe_jq '.data.volume.name' "$resp")
    volume_size=$(safe_jq '.data.volume.size' "$resp")
    volume_status=$(safe_jq '.data.volume.status' "$resp")
    if [[ -z "$volume_id" || "$volume_id" == "null" ]]; then
      cb_step_fail_validate_here "볼륨 ID 추출 실패"
      cb_step_dump_json "$resp"
      return 1
    fi
    QOS_VOLUME_ID="$volume_id"
    QOS_VOLUME_NAME="$volume_name"

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "Name" "$QOS_VOLUME_NAME"
    printf '   %-14s : %s\n' "volumeId" "$volume_id"
    printf '   %-14s : %s\n' "size(GB)" "${volume_size:-?}"
    printf '   %-14s : %s\n' "status" "${volume_status:-?}"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
    return 0
  }

  # 28. INT-CON-041 — QoS 볼륨 available 대기
  wait_qos_volume_available() {
    if [[ -z "$QOS_VOLUME_ID" || "$QOS_VOLUME_ID" == "null" ]]; then
      cb_step_fail_validate_here "QOS_VOLUME_ID 없음"
      return 1
    fi
    _cinder_poll_volume_until_status "$QOS_VOLUME_ID" "available" "QoS 볼륨 available 대기" \
      "QoS 볼륨 available" "available 도달 실패" 24 1
  }

  # 29. INT-CON-041 — QoS용 DHCP 인스턴스 생성
  create_qos_dhcp_instance() {
    local QOS_INSTANCE_NAME="${prefix}vm-qos-$TS"
    local resp rc msg
    cb_step_safe_curl_into resp "QoS용 DHCP 인스턴스 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/servers" -d '{
      "server": {
        "name": "'"$QOS_INSTANCE_NAME"'",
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
        "configDrive": true,
        "tags": []
      },
      "projectId": "'"$PROJECT_ID"'",
      "osSchedulerHints": {}
    }' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    local server_id server_name server_status
    local _qos_req_name="$QOS_INSTANCE_NAME"
    server_id=$(safe_jq '.data.server.id // .data.id // .id' "$resp")
    # 202 등 비동기 응답은 .data.server 없이 최소 필드만 오는 경우가 있음
    server_name=$(safe_jq '.data.server.name // .data.name // empty' "$resp")
    server_status=$(safe_jq '.data.server.status // .data.status // empty' "$resp")
    [[ -z "$server_name" || "$server_name" == "null" ]] && server_name="$_qos_req_name"
    [[ -z "$server_status" || "$server_status" == "null" ]] && server_status="(아직 없음 · 202 수락 후 비동기 생성)"
    if [[ -z "$server_id" || "$server_id" == "null" ]]; then
      cb_step_fail_validate_here "인스턴스 ID 추출 실패"
      cb_step_dump_json "$resp"
      return 1
    fi
    QOS_INSTANCE_ID="$server_id"
    QOS_INSTANCE_NAME="$server_name"

    echo "요청 결과"
    printf '   %-14s : %s\n' "returnCode" "${rc:-}"
    printf '   %-14s : %s\n' "Name" "${QOS_INSTANCE_NAME:-}"
    printf '   %-14s : %s\n' "Server ID" "$server_id"
    printf '   %-14s : %s\n' "Status" "${server_status:-?}"
    cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}"
    return 0
  }

  # 30. INT-CON-041 — QoS 인스턴스 ACTIVE 대기
  wait_qos_instance_active() {
    if [[ -z "$QOS_INSTANCE_ID" || "$QOS_INSTANCE_ID" == "null" ]]; then
      cb_step_fail_validate_here "QOS_INSTANCE_ID 없음"
      return 1
    fi
    _cinder_poll_instance_until_active "$QOS_INSTANCE_ID" "${QOS_INSTANCE_NAME:-?}" \
      "ACTIVE 상태 대기" "QoS 인스턴스 ACTIVE" "ACTIVE 도달 실패" 60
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

    local resp rc msg
    cb_step_safe_curl_into resp "QoS 볼륨 인스턴스 연결" "${CURL_OPTS[@]}" -X POST "$DOMAIN/block-storage/volumes/$QOS_VOLUME_ID/server/$QOS_INSTANCE_ID/action/attach-server" -d '{}' || { cb_step_fail_http_after_safe_curl; return 1; }

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp"
      return 1
    fi

    echo "연결 요청 수락 · in-use 대기 (최대 120초)"
    local max_attempts=24 volume_status=""
    local _j
    for _j in $(seq 1 $max_attempts); do
      sleep 5
      volume_status=$(_cinder_get_volume_status "$QOS_VOLUME_ID")
      [[ "$volume_status" == "in-use" ]] && break
    done
    printf '   %-14s : %s\n' "볼륨 상태" "${volume_status:-?}"
    echo ""
    if [[ "$volume_status" == "in-use" ]]; then
      cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-}" "in-use 확인"
      return 0
    fi
    cb_step_fail_validate_here "in-use 도달 실패 (최종: ${volume_status:-?})"
    return 1
  }

  # Cinder 리소스 생성 함수 순차 실행 (Nova cb_create_nova.sh 의 try_step 형식과 동일)
  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Cinder 리소스 생성 실행 중 — cb_create_cinder.sh"
  try_step "INT-CON-038" "공유 가능 볼륨 타입 생성" create_cinder_shared_volume_type
  try_step "INT-CON-038" "DHCP 인스턴스 1 생성" create_cinder_dhcp_instance1
  try_step "INT-CON-038" "인스턴스 1 ACTIVE 대기" wait_cinder_instance1_active
  try_step "INT-CON-038" "DHCP 인스턴스 2 생성" create_cinder_dhcp_instance2
  try_step "INT-CON-038" "인스턴스 2 ACTIVE 대기" wait_cinder_instance2_active
  try_step "INT-CON-038" "공유 볼륨 생성 (멀티어태치)" create_shared_volume_for_instances
  try_step "INT-CON-038" "공유 볼륨 available 대기" wait_shared_volume_available
  try_step "INT-CON-038" "공유 볼륨 → 인스턴스 1 연결" attach_shared_volume_to_instance1
  try_step "INT-CON-038" "공유 볼륨 → 인스턴스 2 연결" attach_shared_volume_to_instance2
  try_step "INT-CON-040" "스냅샷용 DHCP 인스턴스 생성" create_cinder_dhcp_instance
  try_step "INT-CON-040" "스냅샷용 인스턴스 ACTIVE 대기" wait_cinder_instance_active
  try_step "INT-CON-039" "인스턴스용 볼륨 1 생성" create_volume1_for_cinder_instance
  try_step "INT-CON-039" "볼륨 1 available 대기" wait_volume1_available
  try_step "INT-CON-039" "인스턴스용 볼륨 2 생성" create_volume2_for_cinder_instance
  try_step "INT-CON-039" "볼륨 2 available 대기" wait_volume2_available
  try_step "INT-CON-039" "볼륨 1 인스턴스 연결" attach_volume1_to_cinder_instance
  try_step "INT-CON-039" "볼륨 2 인스턴스 연결" attach_volume2_to_cinder_instance
  try_step "INT-CON-040" "스냅샷용 인스턴스 상세조회" get_cinder_instance_details
  try_step "INT-CON-040" "볼륨 스냅샷 생성" create_cinder_volume_snapshot
  try_step "INT-CON-040" "볼륨 스냅샷 available 대기" wait_cinder_volume_snapshot_available
  try_step "INT-CON-040" "볼륨 스냅샷 기반 인스턴스 생성" create_instance_from_cinder_volume_snapshot
  try_step "INT-CON-040" "스냅샷 부트 인스턴스 ACTIVE 대기" wait_cinder_vol_snap_instance_active
  try_step "INT-CON-041" "볼륨 QoS 생성" create_cinder_volume_qos
  try_step "INT-CON-041" "볼륨 QoS 메타데이터 추가" add_cinder_volume_qos_metadata
  try_step "INT-CON-041" "QoS 볼륨 타입 생성" create_cinder_qos_volume_type
  try_step "INT-CON-041" "볼륨 타입–QoS 연결" associate_cinder_volume_type_with_qos
  try_step "INT-CON-041" "QoS 연동 볼륨 생성" create_qos_volume
  try_step "INT-CON-041" "QoS 볼륨 available 대기" wait_qos_volume_available
  try_step "INT-CON-041" "QoS용 DHCP 인스턴스 생성" create_qos_dhcp_instance
  try_step "INT-CON-041" "QoS 인스턴스 ACTIVE 대기" wait_qos_instance_active
  try_step "INT-CON-041" "QoS 볼륨 인스턴스 연결" attach_qos_volume_to_instance

  # 결과를 ids.env 파일에 저장
  echo "" >> "$IDS_FILE"
  echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Cinder resources created at $(date '+%Y-%m-%d %H:%M:%S') " >> "$IDS_FILE"
  cat >> "$IDS_FILE" <<EOF
export CINDER_QOS_ID=$CINDER_QOS_ID
export CINDER_QOS_NAME=$CINDER_QOS_NAME
export CINDER_QOS_VOLUME_TYPE_ID=$CINDER_QOS_VOLUME_TYPE_ID
export CINDER_QOS_VOLUME_TYPE_NAME=$CINDER_QOS_VOLUME_TYPE_NAME
export QOS_VOLUME_ID=$QOS_VOLUME_ID
export QOS_VOLUME_NAME=$QOS_VOLUME_NAME
export QOS_INSTANCE_ID=$QOS_INSTANCE_ID
export QOS_INSTANCE_NAME=$QOS_INSTANCE_NAME
export CINDER_VOLUME_TYPE_ID=$CINDER_VOLUME_TYPE_ID
export CINDER_VOLUME_TYPE_NAME=$CINDER_VOLUME_TYPE_NAME
export SHARED_VOLUME_FOR_INSTANCES_ID=$SHARED_VOLUME_FOR_INSTANCES_ID
export SHARED_VOLUME_FOR_INSTANCES_NAME=$SHARED_VOLUME_FOR_INSTANCES_NAME
export CINDER_INSTANCE_ID1=$CINDER_INSTANCE_ID1
export CINDER_INSTANCE_NAME1=$CINDER_INSTANCE_NAME1
export CINDER_INSTANCE_ID2=$CINDER_INSTANCE_ID2
export CINDER_INSTANCE_NAME2=$CINDER_INSTANCE_NAME2
export CINDER_INSTANCE_ID=$CINDER_INSTANCE_ID
export CINDER_INSTANCE_NAME=$CINDER_INSTANCE_NAME
export CINDER_VOLUME_ID=$CINDER_VOLUME_ID
export CINDER_VOLUME_SNAPSHOT_ID=$CINDER_VOLUME_SNAPSHOT_ID
export CINDER_VOL_SNAP_INSTANCE_ID=$CINDER_VOL_SNAP_INSTANCE_ID
export CINDER_VOL_SNAP_INSTANCE_NAME=$CINDER_VOL_SNAP_INSTANCE_NAME
export CINDER_VOLUME1_ID=$CINDER_VOLUME1_ID
export CINDER_VOLUME1_NAME=$CINDER_VOLUME1_NAME
export CINDER_VOLUME2_ID=$CINDER_VOLUME2_ID
export CINDER_VOLUME2_NAME=$CINDER_VOLUME2_NAME
EOF

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_CINDER" "$total" "$success" "$fail" "${failed_steps[@]}"

  exec 1>&3 3>&-
  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" != "1" ]] || [[ "${CB_BATCH_FINAL_STEP:-}" == "1" ]]; then
    read -rp "계속하려면 Enter를 누르세요 > " _
  fi
}

