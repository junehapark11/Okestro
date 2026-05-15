#!/bin/bash
# Contrabass Keystone — 프로젝트 쿼터 제한 생성·검증

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.contrabass.env"

CB_CREATE_TITLE_KEYSTONE="Keystone 프로젝트 쿼터 제한 테스트"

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

create_keystone_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_keystone_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  exec 3>&1
  cb_step_log_redirect_tee "$LOG_FILE"

  local total=0 success=0 fail=0
  local -a failed_steps=()

  source "$SCRIPT_DIR/cb_try_step.inc.sh"

  TS=$(date +%y%m%d%H%M)
  local prefix
  prefix="$(cb_res_prefix)"
  PROJECT_NAME="${prefix}proj-quota-$TS"
  INSTANCE_NAME1="${prefix}vm-quota-1-$TS"
  INSTANCE_NAME2="${prefix}vm-quota-2-$TS"
  SG_NAME="${prefix}sg-quota-$TS"

  cb_resolve_volume_type_from_precondition

  cb_step_require_env_vars "Keystone 쿼터 테스트" \
    FLAVOR_ID DHCP_NETWORK_ID SG_ID VOLUME_TYPE_ID IMAGE_ID || return 1

  # ids 로드 — source 후 QUOTA_PROJECT_* 는 동일 키가 여러 줄이면 마지막 export 줄만 재적용 (%q 호환)
  if [[ ! -f "$IDS_FILE" ]]; then
    cb_step_fail_reason "-" "Keystone 쿼터 테스트" "ids 파일이 없습니다." "$(basename "$IDS_FILE")" "→ 사전조건을 먼저 실행하세요."
    if [[ "${CB_BATCH_CREATE_RESOURCES:-}" != "1" ]] || [[ "${CB_BATCH_FINAL_STEP:-}" == "1" ]]; then
      read -rp "계속하려면 Enter를 누르세요 > " _
    fi
    return 1
  fi
  source "$IDS_FILE"

  # 동일 키가 여러 줄일 때 마지막 export 만 반영 (printf %q 저장 형식과 호환)
  _cb_keystone_reload_last_export_line() {
    local key="$1" _l
    _l=$(grep "^export ${key}=" "$IDS_FILE" 2>/dev/null | tail -1) || return 0
    [[ -z "$_l" ]] && return 0
    eval "${_l#export }"
  }
  _cb_keystone_reload_last_export_line QUOTA_PROJECT_ID
  _cb_keystone_reload_last_export_line QUOTA_PROJECT_NAME

  # ids 기록 — cb_create_nova.sh 의 _cb_nova_append_ids_exports 와 동일 패턴 (%q·헤더·mkdir)
  _cb_keystone_ids_header_done=0
  _cb_keystone_append_ids_exports() {
    [[ -n "${IDS_FILE:-}" ]] || return 0
    local var _v
    mkdir -p "$(dirname "$IDS_FILE")"
    if [[ "${_cb_keystone_ids_header_done:-0}" -eq 0 ]]; then
      echo "" >> "$IDS_FILE"
      echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
      echo "# Keystone 쿼터 테스트 리소스 (단계 성공 시 기록) $(date '+%Y-%m-%d %H:%M:%S')" >> "$IDS_FILE"
      _cb_keystone_ids_header_done=1
    fi
    for var in "$@"; do
      _v="${!var-}"
      [[ -z "$_v" ]] && continue
      printf 'export %s=%q\n' "$var" "$_v" >> "$IDS_FILE"
    done
  }

  # 내부 헬퍼 — 쿼터용 CURL 복사·프로젝트 목록/이름 검색·ids에 QUOTA_* 반영
  _cb_keystone_curl_opts_quota_project() {
    local -n _target="$1"
    _target=("${CURL_OPTS[@]}")
    local i
    for i in "${!_target[@]}"; do
      if [[ "${_target[$i]}" == "X-Project-Id:"* ]]; then
        _target[$i]="X-Project-Id: $QUOTA_PROJECT_ID"
        return 0
      fi
    done
    cb_step_fail_reason_here "헤더 구성 오류" "CURL_OPTS에 X-Project-Id 가 없습니다"
    return 1
  }

  _cb_keystone_find_project_id_in_list() {
    local list_resp="$1"
    echo "$list_resp" | $JQ_CMD -r --arg name "$PROJECT_NAME" '.data[]? | select(.name == $name) | .id // empty'
  }

  _cb_keystone_persist_quota_project() {
    local pid="$1"
    export QUOTA_PROJECT_ID="$pid"
    export QUOTA_PROJECT_NAME="$PROJECT_NAME"
    _cb_keystone_append_ids_exports QUOTA_PROJECT_ID QUOTA_PROJECT_NAME
  }

  # 1. INT-CON-046 — 프로젝트 생성
  create_project() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-프로젝트 생성}"
    local resp list_resp found_project_id
    local curl_exit_code http_code project_id rc msg

    resp=$(safe_curl "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/identity/projects?providerId=$PROVIDER_ID" -d '{
      "project": {
        "domainId": "default",
        "name": "'"$PROJECT_NAME"'",
        "description": "쿼터 테스트용 프로젝트",
        "enabled": true,
        "tags": []
      }
    }')

    curl_exit_code=$?
    # $(safe_curl …) 서브셸이라 SAFE_CURL_HTTP_CODE 가 부모에 없음 → 캐시 파일에서 복구
    cb_step_sync_safe_curl_http
    http_code="${SAFE_CURL_HTTP_CODE:-}"

    if [[ $curl_exit_code -eq 0 ]]; then
      rc=$(safe_jq '.returnCode // empty' "$resp")
      msg=$(safe_jq '.message // .data.message // empty' "$resp")
      if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
        cb_step_fail_business "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
        return 1
      fi
      project_id=$(safe_jq '.data.project.id // .project.id // .data.id // .id // empty' "$resp")
      if [[ -n "$project_id" && "$project_id" != "null" ]]; then
        _cb_keystone_persist_quota_project "$project_id"
        cb_step_pass "$tc" "$title" "HTTP: ${http_code:-?}" "returnCode: ${rc:-200}" "project_id: $project_id" "project_name: $PROJECT_NAME"
        return 0
      fi

      if ! cb_step_safe_curl_into list_resp "$title (프로젝트 목록)" "${CURL_OPTS[@]}" -X GET "$DOMAIN/identity/projects?page=0&size=2000"; then
        cb_step_fail_http_after_safe_curl
        return 1
      fi
      found_project_id=$(_cb_keystone_find_project_id_in_list "$list_resp")
      if [[ -n "$found_project_id" && "$found_project_id" != "null" ]]; then
        _cb_keystone_persist_quota_project "$found_project_id"
        cb_step_pass "$tc" "$title" "HTTP: ${http_code:-?}" "returnCode: ${rc:-200}" "목록에서 ID 확보" "project_id: $found_project_id" "project_name: $PROJECT_NAME"
        return 0
      fi
      cb_step_fail_validate "$tc" "$title" "응답·목록에서 프로젝트 ID를 찾을 수 없음" "project_name: $PROJECT_NAME"
      return 1
    fi

    if [[ "$http_code" == "409" ]]; then
      if ! cb_step_safe_curl_into list_resp "$title (409 대응·목록 조회)" "${CURL_OPTS[@]}" -X GET "$DOMAIN/identity/projects?page=0&size=2000"; then
        cb_step_fail_http_after_safe_curl
        return 1
      fi
      found_project_id=$(_cb_keystone_find_project_id_in_list "$list_resp")
      if [[ -n "$found_project_id" && "$found_project_id" != "null" ]]; then
        _cb_keystone_persist_quota_project "$found_project_id"
        cb_step_pass "$tc" "$title" "HTTP: 409 Conflict" "기존 프로젝트 사용" "project_id: $found_project_id" "project_name: $PROJECT_NAME"
        return 0
      fi
      cb_step_fail_validate "$tc" "$title" "409 후 목록에서 이름 일치 프로젝트 없음" "project_name: $PROJECT_NAME"
      return 1
    fi

    cb_step_fail_http_after_safe_curl
    return 1
  }

  # 2. INT-CON-046 — 프로젝트 쿼터 조회
  get_project_quota() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-프로젝트 쿼터 조회}"
    local resp custom_curl_opts rc msg

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    if ! cb_step_safe_curl_into resp "$title" "${custom_curl_opts[@]}" -X GET "$DOMAIN/identity/projects/$QUOTA_PROJECT_ID/quota?providerId=$PROVIDER_ID"; then
      cb_step_fail_http_after_safe_curl
      return 1
    fi

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    cb_step_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "projectId: $QUOTA_PROJECT_ID"
    return 0
  }

  # 3. INT-CON-046 — 프로젝트 쿼터 수정 (인스턴스 수 1로 제한)
  update_project_quota() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-프로젝트 쿼터 수정}"
    local resp custom_curl_opts rc msg

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    if ! cb_step_safe_curl_into resp "$title" "${custom_curl_opts[@]}" -X PUT "$DOMAIN/identity/projects/$QUOTA_PROJECT_ID/quota" -d '{
      "computeQuota": {
        "cores": -1,
        "instances": 1,
        "ram": -1,
        "keyPairs": 100,
        "metadataItems": 128
      },
      "volumeQuota": {
        "volumes": -1,
        "snapshots": -1,
        "backups": 10,
        "gigabytes": -1,
        "groups": 10,
        "backupGigabytes": 1000
      },
      "networkQuota": {
        "floatingip": 50,
        "network": 100,
        "port": 500,
        "router": 10,
        "subnet": 100,
        "securityGroup": 10,
        "securityGroupRule": 100
      }
    }'; then
      cb_step_fail_http_after_safe_curl
      return 1
    fi

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    cb_step_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "instances 제한: 1"
    return 0
  }

  # 4. INT-CON-046 — 쿼터 테스트 보안 그룹 생성
  create_quota_security_group() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-쿼터 테스트 보안 그룹 생성}"
    local resp custom_curl_opts rc msg sg_id

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    if ! cb_step_safe_curl_into resp "$title" "${custom_curl_opts[@]}" -X POST "$DOMAIN/network/security-groups?ownerProjectId=$QUOTA_PROJECT_ID" -d '{
      "securityGroup": {
        "name": "'"$SG_NAME"'",
        "description": "쿼터 테스트용 보안 그룹",
        "projectId": "'"$QUOTA_PROJECT_ID"'"
      }
    }'; then
      cb_step_fail_http_after_safe_curl
      return 1
    fi

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    sg_id=$(safe_jq '.data.securityGroup.id // .securityGroup.id // .data.id // .id // empty' "$resp")
    if [[ -z "$sg_id" || "$sg_id" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "보안 그룹 ID 추출 실패" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}"
      cb_step_dump_json "$resp" 40
      return 1
    fi

    export QUOTA_SG_ID="$sg_id"
    export QUOTA_SG_NAME="$SG_NAME"
    _cb_keystone_append_ids_exports QUOTA_SG_ID QUOTA_SG_NAME
    cb_step_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "securityGroup_id: $sg_id" "securityGroup_name: $SG_NAME"
    return 0
  }

  # 5. INT-CON-046 — 첫 번째 인스턴스 생성 (쿼터 내 성공)
  create_first_instance() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-첫 번째 인스턴스 생성}"
    local resp custom_curl_opts instance_id rc msg

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    if ! cb_step_safe_curl_into resp "$title" "${custom_curl_opts[@]}" -X POST "$DOMAIN/compute/servers?projectId=$QUOTA_PROJECT_ID" -d '{
      "server": {
        "name": "'"$INSTANCE_NAME1"'",
        "description": "쿼터 테스트 첫 번째 인스턴스",
        "imageRef": "'"$IMAGE_ID"'",
        "flavorRef": "'"$FLAVOR_ID"'",
        "networks": [
          {
            "uuid": "'"$DHCP_NETWORK_ID"'"
          }
        ],
        "securityGroups": [
          {
            "name": "'"$QUOTA_SG_NAME"'"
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
        ]
      }
    }'; then
      cb_step_fail_http_after_safe_curl
      return 1
    fi

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    instance_id=$(safe_jq '.data.server.id // .server.id // .data.id // .id // empty' "$resp")
    if [[ -z "$instance_id" || "$instance_id" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "인스턴스 ID 추출 실패" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}"
      cb_step_dump_json "$resp" 40
      return 1
    fi

    export QUOTA_INSTANCE1_ID="$instance_id"
    export QUOTA_INSTANCE1_NAME="$INSTANCE_NAME1"
    _cb_keystone_append_ids_exports QUOTA_INSTANCE1_ID QUOTA_INSTANCE1_NAME
    cb_step_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "server_id: $instance_id" "server_name: $INSTANCE_NAME1"
    return 0
  }

  # 6. INT-CON-046 — 두 번째 인스턴스 생성 (쿼터 초과로 실패 예상)
  create_second_instance() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-두 번째 인스턴스 생성}"
    local resp custom_curl_opts instance_id rc

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    resp=$(safe_curl "$title" "${custom_curl_opts[@]}" -X POST "$DOMAIN/compute/servers?projectId=$QUOTA_PROJECT_ID" -d '{
      "server": {
        "name": "'"$INSTANCE_NAME2"'",
        "description": "쿼터 테스트 두 번째 인스턴스 (실패 예상)",
        "imageRef": "'"$IMAGE_ID"'",
        "flavorRef": "'"$FLAVOR_ID"'",
        "networks": [
          {
            "uuid": "'"$DHCP_NETWORK_ID"'"
          }
        ],
        "securityGroups": [
          {
            "name": "'"$QUOTA_SG_NAME"'"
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
        ]
      }
    }')

    local curl_exit_second=$?
    cb_step_sync_safe_curl_http

    if [[ $curl_exit_second -ne 0 ]]; then
      cb_step_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "쿼터로 생성 거절됨 (예상)"
      return 0
    fi

    instance_id=$(safe_jq '.data.server.id // .server.id // .data.id // .id // empty' "$resp")
    rc=$(safe_jq '.returnCode // empty' "$resp")
    if [[ -n "$instance_id" && "$instance_id" != "null" ]]; then
      export QUOTA_INSTANCE2_ID="$instance_id"
      export QUOTA_INSTANCE2_NAME="$INSTANCE_NAME2"
      _cb_keystone_append_ids_exports QUOTA_INSTANCE2_ID QUOTA_INSTANCE2_NAME
      cb_step_fail_validate "$tc" "$title" "쿼터 미적용 의심: 두 번째 인스턴스가 생성됨" "instance_id: $instance_id" "returnCode: ${rc:-?}"
      return 1
    fi

    cb_step_pass "$tc" "$title" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "쿼터로 생성 거절됨 (예상)"
    return 0
  }

  # 7. INT-CON-046 — 인스턴스 목록·쿼터 적용 확인
  check_instances() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-인스턴스 목록·쿼터 적용 확인}"
    local resp custom_curl_opts instance_count rc msg

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    if ! cb_step_safe_curl_into resp "$title" "${custom_curl_opts[@]}" -X GET "$DOMAIN/compute/servers?projectId=$QUOTA_PROJECT_ID&size=2000&page=0"; then
      cb_step_fail_http_after_safe_curl
      return 1
    fi

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      cb_step_dump_json "$resp" 40
      return 1
    fi

    instance_count=$(safe_jq 'if (.data | type) == "array" then (.data | length) elif (.servers | type) == "array" then (.servers | length) else 0 end' "$resp")

    echo "요청 결과"
    printf '   %-20s : %s\n' "returnCode" "${rc:-—}"
    printf '   %-20s : %s\n' "projectId" "$QUOTA_PROJECT_ID"
    printf '   %-20s : %s\n' "instance_count" "$instance_count"
    if [[ ${instance_count:-0} -gt 0 ]]; then
      echo "$resp" | $JQ_CMD -r '(if (.data | type) == "array" then .data elif (.servers | type) == "array" then .servers else [] end)[]? | "   \(.name // "(이름 없음)") / \(.id) / \(.status // "unknown")"' 2>/dev/null || true
    fi

    if [[ ${instance_count:-0} -eq 1 ]]; then
      cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "인스턴스 수 1건 — 쿼터 적용 확인"
      return 0
    fi
    cb_step_fail_validate_here "인스턴스 수 기대(1)와 불일치" "instance_count: ${instance_count:-?}"
    return 1
  }

  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Keystone 쿼터 테스트 실행 — cb_create_keystone.sh"
  ui_divider thick
  echo ""

  # 단계별 수동 확인: 아래 try_step 을 하나만 켜고 실행하세요. (나머지는 주석 유지)
  try_step "INT-CON-046" "프로젝트 생성" create_project
  # try_step "INT-CON-046" "프로젝트 쿼터 조회" get_project_quota
  # try_step "INT-CON-046" "프로젝트 쿼터 수정 (인스턴스 수: 1로 제한)" update_project_quota
  # try_step "INT-CON-046" "쿼터 테스트 보안 그룹 생성" create_quota_security_group
  # try_step "INT-CON-046" "첫 번째 인스턴스 생성" create_first_instance
  # try_step "INT-CON-046" "두 번째 인스턴스 생성 (쿼터 초과 예상)" create_second_instance
  # try_step "INT-CON-046" "인스턴스 목록·쿼터 적용 확인" check_instances

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_KEYSTONE" "$total" "$success" "$fail" "${failed_steps[@]}"

  exec 1>&3 3>&-
  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" != "1" ]] || [[ "${CB_BATCH_FINAL_STEP:-}" == "1" ]]; then
    read -rp "계속하려면 Enter를 누르세요 > " _
  fi
}
