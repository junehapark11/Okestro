#!/bin/bash
# Contrabass Keystone — 프로젝트 쿼터 제한 생성·검증 (INT-CON-046)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config/ids/ids.contrabass.env"

CB_CREATE_TITLE_KEYSTONE="Keystone 프로젝트 쿼터 제한 테스트"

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

create_keystone_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_create_keystone_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  # fd 3·4: 원래 stdout·stderr 보관 — TC 리포트 프롬프트·FAIL 오류 블록(stderr)도 로그에 기록
  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  source "$CB_COMMON_DIR/cb_try_step.inc.sh"
  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin keystone || return $?
  fi

  TS=$(date +%y%m%d%H%M%S)
  prefix="$(cb_res_prefix)"

  cb_resolve_volume_type_from_precondition

  # ids·사전조건 env
  if [[ ! -f "$IDS_FILE" ]]; then
    cb_step_fail_reason "-" "$CB_CREATE_TITLE_KEYSTONE" "ids 파일이 없습니다." \
      "File" "$(basename "$IDS_FILE")" "Hint" "사전조건을 먼저 실행하세요."
    if declare -F cb_tc_report_finish >/dev/null 2>&1; then
      cb_tc_report_finish
    fi
    cb_step_read_enter_to_continue
    return 1
  fi
  # shellcheck source=/dev/null
  source "$IDS_FILE"
  unset QUOTA_PROJECT_ID QUOTA_PROJECT_NAME

  # 쿼터 전용 리소스 이름 (사전조건 SG_NAME·INSTANCE_NAME* 와 분리)
  QUOTA_PROJECT_NAME="${prefix}proj-quota-$TS"
  QUOTA_INSTANCE1_NAME="${prefix}vm-quota-1-$TS"
  QUOTA_INSTANCE2_NAME="${prefix}vm-quota-2-$TS"
  QUOTA_SG_NAME="${prefix}sg-quota-$TS"

  cb_step_require_env_vars "Keystone 쿼터 테스트" \
    FLAVOR_ID DHCP_NETWORK_ID SG_ID VOLUME_TYPE_ID IMAGE_ID || {
    if declare -F cb_tc_report_finish >/dev/null 2>&1; then
      cb_tc_report_finish
    fi
    cb_step_read_enter_to_continue
    return 1
  }

  local _cb_keystone_ids_header_done=0
  # 단계 성공 시 ids.contrabass.env 에 export append (%q)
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

  # X-Project-Id 를 쿼터 테스트 프로젝트 ID 로 치환한 CURL_OPTS 복사본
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

  # 1단계 프로젝트 생성 성공 후에만 이후 단계 진행
  _cb_keystone_require_quota_project() {
    if [[ -z "${QUOTA_PROJECT_ID:-}" ]]; then
      cb_step_fail_validate_here "프로젝트 생성 단계 미성공 (QUOTA_PROJECT_ID 없음)"
      return 1
    fi
    return 0
  }

  # 쿼터 GET/PUT 응답 — Contrabass: data.compute.instances (요청 본문은 computeQuota)
  _cb_keystone_extract_compute_instances() {
    local _resp="$1"
    local -n _out_inst="$2"
    _out_inst=$(safe_jq '
      .data.compute.instances //
      .data.computeQuota.instances //
      .compute.instances //
      .computeQuota.instances //
      empty
    ' "$_resp")
  }

  # instances 추출 실패 시 data 최상위 키 힌트 (디버그용)
  _cb_keystone_quota_response_hint() {
    safe_jq '
      if (.data | type) == "object" then
        (.data | keys | if length > 0 then join(", ") else "—" end)
      elif (.data | type) == "array" then
        "array(len=\(.data | length))"
      elif (.data | type) == "string" then
        .data
      else
        (keys | if length > 0 then join(", ") else "—" end)
      end
    ' "${1:-}"
  }

  # compute/servers POST 본문 (1·2차 인스턴스 공통)
  _cb_keystone_server_post_json() {
    local server_name="$1" server_desc="$2"
    printf '%s' '{
      "server": {
        "name": "'"$server_name"'",
        "description": "'"$server_desc"'",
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
    }'
  }

  # 1. INT-CON-046 — 쿼터 테스트용 신규 프로젝트 생성 (메인 PROJECT_ID 와 별도)
  create_project() {
    local resp rc msg project_id

    if cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-프로젝트 생성}" "${CURL_OPTS[@]}" -X POST "$DOMAIN/identity/projects?providerId=$PROVIDER_ID" -d '{
      "project": {
        "domainId": "default",
        "name": "'"$QUOTA_PROJECT_NAME"'",
        "description": "쿼터 테스트용 프로젝트",
        "enabled": true,
        "tags": []
      }
    }'; then
      rc=$(safe_jq '.returnCode // empty' "$resp")
      msg=$(safe_jq '.message // .data.message // empty' "$resp")
      if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
        cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
        return 1
      fi
      project_id=$(safe_jq '.data.project.id // .project.id // .data.id // .id // empty' "$resp")
      if [[ -n "$project_id" && "$project_id" != "null" ]]; then
        if [[ -n "${PROJECT_ID:-}" && "$project_id" == "$PROJECT_ID" ]]; then
          cb_step_fail_validate_here "쿼터 전용 프로젝트가 아님 (메인 테스트 PROJECT_ID 와 동일)" \
            "ID: $project_id" "PROJECT_ID: $PROJECT_ID" "RequestedName: $QUOTA_PROJECT_NAME"
          return 1
        fi
        export QUOTA_PROJECT_ID="$project_id"
        _cb_keystone_append_ids_exports QUOTA_PROJECT_ID QUOTA_PROJECT_NAME
        cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
          "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
          "Name" "$QUOTA_PROJECT_NAME" "ID" "$project_id"
        return 0
      fi

      cb_step_fail_validate_here "응답에서 프로젝트 ID 추출 실패" \
        "Name: $QUOTA_PROJECT_NAME" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}"
      return 1
    fi

    cb_step_fail_after_safe_curl "${resp:-}"
    return 1
  }

  # 2. INT-CON-046 — 프로젝트 쿼터 조회 (신규 프로젝트 computeQuota 값 확인·표시)
  get_project_quota() {
    local resp custom_curl_opts rc msg q_inst

    if ! _cb_keystone_require_quota_project; then
      return 1
    fi

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-프로젝트 쿼터 조회}" "${custom_curl_opts[@]}" -X GET "$DOMAIN/identity/projects/$QUOTA_PROJECT_ID/quota?providerId=$PROVIDER_ID"; then
      cb_step_fail_after_safe_curl "${resp:-}"
      return 1
    fi

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    _cb_keystone_extract_compute_instances "$resp" q_inst
    if [[ -z "$q_inst" || "$q_inst" == "null" ]]; then
      cb_step_fail_validate_here "응답에 data.compute.instances 없음" \
        "Project ID: $QUOTA_PROJECT_ID" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" \
        "Response keys: $(_cb_keystone_quota_response_hint "$resp")"
      return 1
    fi

    cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Project ID" "$QUOTA_PROJECT_ID" \
      "compute.instances" "$q_inst"
    return 0
  }

  # 3. INT-CON-046 — 프로젝트 쿼터 수정 (인스턴스 수 1로 제한·반영 확인)
  update_project_quota() {
    local resp custom_curl_opts rc msg q_inst

    if ! _cb_keystone_require_quota_project; then
      return 1
    fi

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-프로젝트 쿼터 수정}" "${custom_curl_opts[@]}" -X PUT "$DOMAIN/identity/projects/$QUOTA_PROJECT_ID/quota" -d '{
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
      cb_step_fail_after_safe_curl "${resp:-}"
      return 1
    fi

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    _cb_keystone_extract_compute_instances "$resp" q_inst
    if [[ -z "$q_inst" || "$q_inst" == "null" ]]; then
      if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-} (수정 후 쿼터 조회)" "${custom_curl_opts[@]}" \
        -X GET "$DOMAIN/identity/projects/$QUOTA_PROJECT_ID/quota?providerId=$PROVIDER_ID"; then
        cb_step_fail_after_safe_curl "${resp:-}"
        return 1
      fi
      rc=$(safe_jq '.returnCode // empty' "$resp")
      msg=$(safe_jq '.message // .data.message // empty' "$resp")
      if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
        cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
        return 1
      fi
      _cb_keystone_extract_compute_instances "$resp" q_inst
    fi
    if [[ -z "$q_inst" || "$q_inst" == "null" ]]; then
      cb_step_fail_validate_here "수정 후 data.compute.instances 확인 불가" \
        "Project ID: $QUOTA_PROJECT_ID" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" \
        "Response keys: $(_cb_keystone_quota_response_hint "$resp")"
      return 1
    fi
    if [[ "$q_inst" != "1" ]]; then
      cb_step_fail_validate_here "instances 쿼터가 1로 반영되지 않음" \
        "compute.instances: $q_inst" "Expected: 1"
      return 1
    fi

    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "compute.instances" "$q_inst"
    return 0
  }

  # 4. INT-CON-046 — 쿼터 테스트 보안 그룹 생성
  create_quota_security_group() {
    local resp custom_curl_opts rc msg sg_id

    if ! _cb_keystone_require_quota_project; then
      return 1
    fi

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-쿼터 테스트 보안 그룹 생성}" "${custom_curl_opts[@]}" -X POST "$DOMAIN/network/security-groups?ownerProjectId=$QUOTA_PROJECT_ID" -d '{
      "securityGroup": {
        "name": "'"$QUOTA_SG_NAME"'",
        "description": "쿼터 테스트용 보안 그룹",
        "projectId": "'"$QUOTA_PROJECT_ID"'"
      }
    }'; then
      cb_step_fail_after_safe_curl "${resp:-}"
      return 1
    fi

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    sg_id=$(safe_jq '.data.securityGroup.id // .securityGroup.id // .data.id // .id // empty' "$resp")
    if [[ -z "$sg_id" || "$sg_id" == "null" ]]; then
      cb_step_fail_validate_here "보안 그룹 ID 추출 실패" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}"
      return 1
    fi

    export QUOTA_SG_ID="$sg_id"
    _cb_keystone_append_ids_exports QUOTA_SG_ID QUOTA_SG_NAME
    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$QUOTA_SG_NAME" "ID" "$sg_id"
    return 0
  }

  # 5. INT-CON-046 — 첫 번째 인스턴스 생성 (쿼터 내 성공)
  create_first_instance() {
    local resp custom_curl_opts instance_id rc msg

    if ! _cb_keystone_require_quota_project; then
      return 1
    fi

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-첫 번째 인스턴스 생성}" "${custom_curl_opts[@]}" \
      -X POST "$DOMAIN/compute/servers?projectId=$QUOTA_PROJECT_ID" \
      -d "$(_cb_keystone_server_post_json "$QUOTA_INSTANCE1_NAME" "쿼터 테스트 첫 번째 인스턴스")"; then
      cb_step_fail_after_safe_curl "${resp:-}"
      return 1
    fi

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    instance_id=$(safe_jq '.data.server.id // .server.id // .data.id // .id // empty' "$resp")
    if [[ -z "$instance_id" || "$instance_id" == "null" ]]; then
      cb_step_fail_validate_here "인스턴스 ID 추출 실패" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}"
      return 1
    fi

    export QUOTA_INSTANCE1_ID="$instance_id"
    _cb_keystone_append_ids_exports QUOTA_INSTANCE1_ID QUOTA_INSTANCE1_NAME
    cb_step_emit_create_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$QUOTA_INSTANCE1_NAME" "ID" "$instance_id"
    return 0
  }

  # 6. INT-CON-046 — 두 번째 인스턴스 생성 (쿼터 초과로 실패 예상)
  create_second_instance() {
    local resp custom_curl_opts instance_id rc curl_exit_second

    if ! _cb_keystone_require_quota_project; then
      return 1
    fi

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    resp=$(safe_curl "${CB_TRY_STEP_TITLE:-두 번째 인스턴스 생성}" "${custom_curl_opts[@]}" \
      -X POST "$DOMAIN/compute/servers?projectId=$QUOTA_PROJECT_ID" \
      -d "$(_cb_keystone_server_post_json "$QUOTA_INSTANCE2_NAME" "쿼터 테스트 두 번째 인스턴스 (실패 예상)")")

    curl_exit_second=$?
    cb_step_sync_safe_curl_http

    if [[ $curl_exit_second -ne 0 ]]; then
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "Result" "쿼터로 생성 거절됨 (예상)"
      return 0
    fi

    instance_id=$(safe_jq '.data.server.id // .server.id // .data.id // .id // empty' "$resp")
    rc=$(safe_jq '.returnCode // empty' "$resp")
    if [[ -n "$instance_id" && "$instance_id" != "null" ]]; then
      export QUOTA_INSTANCE2_ID="$instance_id"
      _cb_keystone_append_ids_exports QUOTA_INSTANCE2_ID QUOTA_INSTANCE2_NAME
      cb_step_fail_validate_here "쿼터 미적용 의심: 두 번째 인스턴스가 생성됨" \
        "ID: $instance_id" "returnCode: ${rc:-?}"
      return 1
    fi

    cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Result" "쿼터로 생성 거절됨 (예상)"
    return 0
  }

  # INT-CON-046 — try_step 실행 (순서·의존성 고정)
  echo "▶ ${CB_BATCH_CREATE_RESOURCES:+[배치] }Keystone 쿼터 테스트 실행 중 — cb_create_keystone.sh"
  ui_divider thick
  echo ""

  try_step "INT-CON-046" "프로젝트 생성" create_project
  try_step "INT-CON-046" "프로젝트 쿼터 조회" get_project_quota
  try_step "INT-CON-046" "프로젝트 쿼터 수정 (인스턴스 수: 1로 제한)" update_project_quota
  try_step "INT-CON-046" "쿼터 테스트 보안 그룹 생성" create_quota_security_group
  try_step "INT-CON-046" "첫 번째 인스턴스 생성" create_first_instance
  try_step "INT-CON-046" "두 번째 인스턴스 생성 (쿼터 초과 예상)" create_second_instance

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_KEYSTONE" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
}