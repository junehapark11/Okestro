#!/bin/bash
# Contrabass Keystone — 쿼터 테스트용 리소스 삭제 (INT-CON-046)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
CB_DELETE_DIR="${CB_DELETE_DIR:-$SCRIPT_DIR}"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config/ids/ids.contrabass.env"

CB_DELETE_TITLE_KEYSTONE="Keystone 테스트 리소스 삭제"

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
# shellcheck source=/dev/null
source "$CB_COMMON_DIR/cb_step_report.inc.sh"

CB_REPORT_DIR="$(cd "$_ROOT/../.." && pwd)/report/product-script/contrabass"
# shellcheck source=/dev/null
[[ -f "$CB_REPORT_DIR/cb_tc_report_hooks.sh" ]] && source "$CB_REPORT_DIR/cb_tc_report_hooks.sh"
# shellcheck source=/dev/null
source "$CB_DELETE_DIR/cb_delete_preconditions.sh"

# ids「Keystone 쿼터 …」주석 블록의 최신 기록 시각
_cb_key_delete_print_quota_block_ts() {
  local f="${IDS_FILE:-}"
  if [[ -z "$f" || ! -f "$f" ]]; then
    echo "🎯 삭제 대상(Keystone 쿼터 블록): 없음"
    echo ""
    return 0
  fi
  local _out
  _out=$(awk '
    /^#/ && /Keystone/ && /쿼터 테스트 리소스/ {
      if (match($0, /[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}/))
        last_ts = substr($0, RSTART, RLENGTH)
    }
    END {
      if (length(last_ts) > 0) print last_ts
    }
  ' "$f")
  if [[ -n "$_out" ]]; then
    echo "🎯 삭제 대상(Keystone 쿼터 블록)"
    echo "$_out" | sed 's/^/   /'
  else
    echo "🎯 삭제 대상(Keystone 쿼터 블록): 없음"
  fi
  echo ""
}

delete_keystone_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_keystone_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  cb_step_log_open "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_try_step.inc.sh"

  if [[ ! -f "$IDS_FILE" ]]; then
    cb_delete_skip_no_ids "INT-CON-046" "$CB_DELETE_TITLE_KEYSTONE" \
      "ids.contrabass.env 파일이 존재하지 않습니다." "Keystone 생성을 먼저 실행하세요."
    cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_KEYSTONE" "$total" "$success" "$fail" "$skip"
    return 0
  fi

  if ! cb_ids_source_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_KEYSTONE}"; then
    cb_delete_skip_no_ids "INT-CON-057" "$CB_DELETE_TITLE_KEYSTONE" \
      "ids에 Keystone 쿼터 블록이 없습니다." "Keystone 생성을 먼저 실행하세요."
    cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_KEYSTONE" "$total" "$success" "$fail" "$skip"
    return 0
  fi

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

  # INT-CON-046 — 쿼터 테스트 인스턴스 삭제 (배치 API)
  delete_quota_instances() {
    local -a ids=()
    local instance_data custom_curl_opts
    local _idlist

    [[ -n "${QUOTA_INSTANCE1_ID:-}" ]] && ids+=("$QUOTA_INSTANCE1_ID")
    [[ -n "${QUOTA_INSTANCE2_ID:-}" ]] && ids+=("$QUOTA_INSTANCE2_ID")

    if ((${#ids[@]} == 0)); then
      cb_step_skip_here "Cause" "QUOTA_INSTANCE1_ID·QUOTA_INSTANCE2_ID 미설정" "Action" "삭제 생략" \
        "Note" "생성 단계 실패 또는 ids.contrabass.env 미저장 가능"
      return 0
    fi
    if [[ -z "${QUOTA_PROJECT_ID:-}" ]]; then
      cb_step_fail_validate_here "QUOTA_PROJECT_ID 없음" "instance_ids: ${ids[*]}"
      return 1
    fi

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    instance_data=$(printf '%s\n' "${ids[@]}" | $JQ_CMD -R . | $JQ_CMD -s --arg pid "$QUOTA_PROJECT_ID" \
      '{serverIds: ., migGpuServerIds: [], projectId: $pid}')
    _idlist="${ids[*]}"

    CB_DELETE_RESOURCE_LINE_FN() {
      _cb_prec_deleted_resource_line "쿼터 테스트 인스턴스(배치)" "$_idlist" "$QUOTA_PROJECT_ID" "serverIds" "projectId"
    }
    if _cb_delete_batch_delete "$DOMAIN/compute/servers" "$instance_data" "${custom_curl_opts[@]}"; then
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_KEYSTONE}" \
        QUOTA_INSTANCE1_ID QUOTA_INSTANCE1_NAME QUOTA_INSTANCE2_ID QUOTA_INSTANCE2_NAME
      return 0
    fi
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 1
  }

  # INT-CON-046 — 쿼터 테스트 보안 그룹 삭제
  delete_quota_security_group() {
    local sg_data custom_curl_opts
    local _gn="${QUOTA_SG_NAME:-}" _gi="${QUOTA_SG_ID:-}"

    if [[ -z "${QUOTA_SG_ID:-}" ]]; then
      cb_step_skip_missing_id_here "QUOTA_SG_ID"
      return 0
    fi
    if [[ -z "${QUOTA_PROJECT_ID:-}" ]]; then
      cb_step_fail_validate_here "QUOTA_PROJECT_ID 없음" "securityGroup_id: $QUOTA_SG_ID"
      return 1
    fi

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    sg_data=$($JQ_CMD -n --arg id "$QUOTA_SG_ID" '{securityGroupIds: [$id]}')
    CB_DELETE_RESOURCE_LINE_FN() {
      _cb_prec_deleted_resource_line "쿼터 테스트 보안 그룹" "$_gn" "$_gi" "Name" "ID"
    }
    if _cb_delete_batch_delete "$DOMAIN/network/security-groups?ownerProjectId=$QUOTA_PROJECT_ID" "$sg_data" "${custom_curl_opts[@]}"; then
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_KEYSTONE}" QUOTA_SG_ID QUOTA_SG_NAME
      return 0
    fi
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 1
  }

  # INT-CON-046 — 프로젝트 삭제 전 잔여 인스턴스 없음 확인
  verify_quota_instances_gone() {
    local resp custom_curl_opts rc msg instance_count
    local -i _lw="${CB_STEP_RESULT_LABEL_WIDTH:-20}"

    if [[ -z "${QUOTA_PROJECT_ID:-}" ]]; then
      cb_step_skip_missing_id_here "QUOTA_PROJECT_ID" "확인 생략"
      return 0
    fi

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi
    if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-인스턴스 삭제 확인}" "${custom_curl_opts[@]}" -X GET \
      "$DOMAIN/compute/servers?projectId=$QUOTA_PROJECT_ID&size=2000&page=0"; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    instance_count=$(safe_jq 'if (.data | type) == "array" then (.data | length) elif (.servers | type) == "array" then (.servers | length) else 0 end' "$resp")

    echo "📄 조회 결과"
    printf '   %-*s : %s\n' "$_lw" "returnCode" "${rc:-—}"
    printf '   %-*s : %s\n' "$_lw" "projectId" "$QUOTA_PROJECT_ID"
    printf '   %-*s : %s\n' "$_lw" "instance_count" "$instance_count"
    echo ""

    if [[ ${instance_count:-0} -eq 0 ]]; then
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "Result" "잔여 인스턴스 없음"
      return 0
    fi
    cb_step_fail_validate_here "인스턴스가 아직 남아 있음" "instance_count: ${instance_count:-?}"
    return 1
  }

  # INT-CON-046 — 쿼터 테스트 프로젝트 삭제 (기본 PROJECT_ID 스코프 CURL_OPTS)
  delete_quota_project() {
    local resp data code succ failc msg
    local _pn="${QUOTA_PROJECT_NAME:-}" _pi="${QUOTA_PROJECT_ID:-}"

    if [[ -z "${QUOTA_PROJECT_ID:-}" ]]; then
      cb_step_skip_missing_id_here "QUOTA_PROJECT_ID"
      return 0
    fi

    CB_DELETE_RESOURCE_LINE_FN() {
      _cb_prec_deleted_resource_line "쿼터 테스트 프로젝트" "$_pn" "$_pi" "Name" "ID"
    }

    data=$($JQ_CMD -n --arg id "$QUOTA_PROJECT_ID" '{projectIds: [$id]}')

    if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-쿼터 테스트 프로젝트 삭제}" "${CURL_OPTS[@]}" -X DELETE \
      "$DOMAIN/identity/projects?providerId=$PROVIDER_ID" -d "$data"; then
      unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi

    code=$(safe_jq 'if .returnCode then (.returnCode|tostring) elif .returnMessage then .returnMessage else empty end' "$resp")
    succ=$(safe_jq '.data.successCount // -1' "$resp")
    failc=$(safe_jq '.data.failedCount // -1' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    if [[ -n "$code" ]] && ! cb_step_rc_ok "$code"; then
      unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
      cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "$code" "$msg"
      return 1
    fi
    if ((succ >= 1 && failc == 0)); then
      _cb_delete_invoke_resource_line_then_pass_and_wait "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${code:-200}"
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_KEYSTONE}" QUOTA_PROJECT_ID QUOTA_PROJECT_NAME
      return 0
    fi
    if cb_step_rc_ok "$code"; then
      _cb_delete_invoke_resource_line_then_pass_and_wait "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $code"
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_KEYSTONE}" QUOTA_PROJECT_ID QUOTA_PROJECT_NAME
      return 0
    fi
    if [[ -z "$code" && "$succ" -eq -1 && "$failc" -eq -1 ]]; then
      _cb_delete_invoke_resource_line_then_pass_and_wait "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: —" \
        "비고: 배치 카운트 없음 — HTTP 성공으로 간주"
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_KEYSTONE}" QUOTA_PROJECT_ID QUOTA_PROJECT_NAME
      return 0
    fi
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    cb_step_fail_return_code_here "${SAFE_CURL_HTTP_CODE:-?}" "${code:-?}" "$msg"
    return 1
  }

  # INT-CON-046 — try_step 실행 (순서·의존성 고정)
  echo "▶ ${CB_BATCH_DELETE_RESOURCES:+[배치] }Keystone 쿼터 테스트 리소스 삭제 — cb_delete_keystone.sh"
  ui_divider thick
  echo ""
  _cb_key_delete_print_quota_block_ts

  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin keystone-delete || return $?
  fi

  # VM 배치 삭제 후 비동기 반영 대기 — _cb_delete_batch_delete 내부 1회만 (기본 3초 아님)
  export CB_DELETE_ASYNC_WAIT_SEC=15
  try_step "INT-CON-057" "쿼터 테스트 인스턴스 삭제" delete_quota_instances
  unset CB_DELETE_ASYNC_WAIT_SEC
  try_step "INT-CON-057" "쿼터 테스트 보안 그룹 삭제" delete_quota_security_group
  try_step "INT-CON-057" "인스턴스 삭제 확인" verify_quota_instances_gone
  try_step "INT-CON-057" "쿼터 테스트용 프로젝트 삭제" delete_quota_project

  cb_ids_cleanup_latest_section_if_empty "$IDS_FILE" "${CB_IDS_SECTION_MARKER_KEYSTONE}"

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_KEYSTONE" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"

  if ((fail > 0)); then
    return 1
  fi
  return 0
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_keystone_resources "$@"
fi
