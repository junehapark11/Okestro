#!/bin/bash
# CEPH (SDS+) Cluster 생성 — Replicated Pool → EC Profile → Erasure Pool
# POST 실패→ids 미저장 · POST 성공+목록 확인 실패→FAIL+ids 저장 · 확인 PASS→PASS+ids 저장

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CEPH_SCRIPT_ROOT="${CEPH_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CEPH_ROOT="${CEPH_ROOT:-$(dirname "$(dirname "$CEPH_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CEPH_ROOT/scripts/common}"

if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  # shellcheck source=/dev/null
  source "$CEPH_SCRIPT_ROOT/core/ceph_common.sh"
fi
if ! declare -f cb_step_safe_curl_into &>/dev/null; then
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_step_report.inc.sh"
fi

# TC 리포트 훅 — ceph_tc_report_hooks.sh 없으면 생략
CEPH_REPORT_DIR="${CEPH_REPORT_DIR:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/report/product-script/ceph}"
# shellcheck source=/dev/null
[[ -f "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh" ]] && source "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh"

CEPH_CREATE_TITLE_CLUSTER="${CEPH_CREATE_TITLE_CLUSTER:-Cluster 기본 리소스 생성}"
CEPH_CLUSTER_REPLICATED_CRUSH_RULE="${CEPH_CLUSTER_REPLICATED_CRUSH_RULE:-replicated_rule}"
CEPH_CLUSTER_CREATE_VERIFY_FAIL_IDS_NOTE="${CEPH_CLUSTER_CREATE_VERIFY_FAIL_IDS_NOTE:-리소스는 생성되어 삭제 대상에 저장됨}"

# 목록 확인 실패 시 ids.env에만 기록 — 후속 생성 단계용 셸 변수는 비움
_ceph_cluster_save_ids_for_delete() {
  local ids_var="$1" name="$2"
  printf -v "$ids_var" '%s' "$name"
  ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_CLUSTER" \
    _ceph_cluster_ids_header_done "$ids_var"
  printf -v "$ids_var" ''
}

# POST 성공 후 목록 확인 — PASS 시 ids·셸 변수 저장, 실패 시 ids만 저장
_ceph_cluster_finish_create_verify() {
  local resource_title="$1" name="$2" ids_var="$3" resp_rc="${4:-200}"
  local list_url="$5" check_fn="$6" pass_msg="$7" verify_hint="${8:-}"
  local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
  local _poll_rc _poll_hint _ids_hdr="${9:-_ceph_cluster_ids_header_done}"

  cb_step_emit_create_result_kv "$tc" "$title" \
    "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$resp_rc" "Name" "$name"

  _poll_hint="${verify_hint:-$(ceph_cluster_pool_create_verify_fail_hint)}"
  export CEPH_CREATE_VERIFY_FAIL_NOTE="$CEPH_CLUSTER_CREATE_VERIFY_FAIL_IDS_NOTE"
  ceph_step_poll_create_list_verify "$_poll_hint" "$resource_title" "$name" "$list_url" "$check_fn"
  _poll_rc=$?
  unset CEPH_CREATE_VERIFY_FAIL_NOTE

  if [[ $_poll_rc -ne 0 ]]; then
    _ceph_cluster_save_ids_for_delete "$ids_var" "$name" "$_ids_hdr"
    return 1
  fi

  printf -v "$ids_var" '%s' "$name"
  ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_CLUSTER" \
    "$_ids_hdr" "$ids_var"
  ceph_step_emit_list_verify_pass "$pass_msg"
}

# Cluster 생성 시나리오 진입점
create_cluster_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/create/ceph_create_cluster_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()
  local TS prefix REPLICATED_POOL_NAME EC_PROFILE_NAME ERASURE_POOL_NAME
  local _ceph_cluster_ids_header_done=0

  TS=$(date +%Y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  REPLICATED_POOL_NAME="${prefix}rp-${TS}"
  EC_PROFILE_NAME="${prefix}ec-${TS}"
  ERASURE_POOL_NAME="${prefix}ep-${TS}"

  ceph_step_source_try_step
  if declare -F ceph_tc_report_begin >/dev/null 2>&1; then
    ceph_tc_report_begin cluster || return $?
  fi

  # 목록 확인 폴링 — 최대 90초(18×5s), 경과 로그 10초 간격
  export CEPH_CLUSTER_CREATE_VERIFY_MAX="${CEPH_CLUSTER_CREATE_VERIFY_MAX:-18}"
  export CEPH_CLUSTER_CREATE_VERIFY_POLL_LINE_MIN_INTERVAL="${CEPH_CLUSTER_CREATE_VERIFY_POLL_LINE_MIN_INTERVAL:-10}"

  # POST 성공 후 목록 폴링 → ids 저장 → 확인 PASS (Pool·EC Profile 공통)
  _ceph_cluster_finish_create_verify() {
    local resource_title="$1" name="$2" ids_var="$3" resp_rc="${4:-200}"
    local list_url="$5" check_fn="$6" pass_msg="$7" verify_hint="${8:-}"
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local _poll_rc _poll_hint

    cb_step_emit_create_result_kv "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$resp_rc" "Name" "$name"

    _poll_hint="${verify_hint:-$(ceph_cluster_pool_create_verify_fail_hint)}"
    ceph_step_poll_create_list_verify "$_poll_hint" "$resource_title" "$name" "$list_url" "$check_fn"
    _poll_rc=$?
    [[ $_poll_rc -ne 0 ]] && return 1

    printf -v "$ids_var" '%s' "$name"
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_CLUSTER" \
      _ceph_cluster_ids_header_done "$ids_var"
    ceph_step_emit_list_verify_pass "$pass_msg"
  }

  # Pool POST returnCode 검증 — CPH-400-2(PG 한도)는 별도 FAIL 메시지
  _ceph_cluster_check_pool_create_rc() {
    local tc="$1" title="$2" rc="$3" msg="$4" pool_kind="$5"
    local -a _extra=("HTTP" "${SAFE_CURL_HTTP_CODE:-?}")

    [[ -n "$rc" ]] && cb_step_rc_ok "$rc" && return 0
    [[ "$msg" == "null" ]] && msg=""
    [[ -n "$rc" ]] && _extra+=("returnCode" "$rc")

    if [[ "$rc" == "CPH-400-2" || "$msg" == *"creatable PGs"* ]]; then
      [[ -n "$msg" && "${CB_STEP_HTTP_JSON_STDERR_DUMPED:-}" != "1" ]] && _extra+=("Message" "$msg")
      cb_step_fail_reason "$tc" "$title" \
        "PG 생성 가능 수 초과 - 현재 클러스터 정책/PG 한도상 ${pool_kind} 생성 불가" \
        "${_extra[@]}"
      return 1
    fi

    cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
    return 1
  }

  # Pool POST HTTP 실패 — 응답 returnCode 우선, 없으면 curl FAIL
  _ceph_cluster_fail_pool_create_curl() {
    local tc="$1" title="$2" resp="$3" pool_kind="$4"
    local rc msg

    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      _ceph_cluster_check_pool_create_rc "$tc" "$title" "$rc" "$msg" "$pool_kind"
      return 1
    fi
    cb_step_fail_after_safe_curl "$resp"
    return 1
  }

  # Replicated·Erasure Pool POST 후 목록에서 확인
  _ceph_cluster_create_pool() {
    local pool_name="$1" pool_kind="$2" cluster_var="$3" payload="$4"
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/cluster/pool?provider=$PROVIDER_ID" -d "$payload"; then
      _ceph_cluster_fail_pool_create_curl "$tc" "$title" "$resp" "$pool_kind"
      return 1
    fi

    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      _ceph_cluster_check_pool_create_rc "$tc" "$title" "$rc" "$msg" "$pool_kind"
      return 1
    fi

    _ceph_cluster_finish_create_verify "$pool_kind" "$pool_name" "$cluster_var" "${rc:-200}" \
      "$DOMAIN/cluster/pool?provider=$PROVIDER_ID" \
      ceph_json_pool_name_in_list_response \
      "Pool이 목록에서 확인되었습니다."
  }

  # CRUSH Rule 사전 조건 확인 결과 KV 출력
  _ceph_cluster_crush_precond() {
    local rule="$1" result="$2"
    shift 2
    _cb_step_emit_kv_block "🔎 사전 조건 확인" 20 \
      "CRUSH Rule" "$rule" "Result" "$result" "$@"
  }

  # Replicated Pool용 CRUSH Rule 조회 — 없으면 FAIL, 조회 불가 시 POST 후 목록으로 검증
  _ceph_cluster_verify_replicated_crush_rule() {
    local tc="$1" title="$2"
    local rule_name="$CEPH_CLUSTER_REPLICATED_CRUSH_RULE"
    local resp rc check_rc

    ceph_http_prepare
    export CB_STEP_SERVER_POLL_QUIET=1
    if cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" \
      -X GET "$DOMAIN/cluster/pool/ui-info/crush-rule?provider=$PROVIDER_ID"; then
      rc=$(safe_jq '.returnCode // .status // empty' "$resp")
      if [[ -z "$rc" || "$rc" == "null" ]] || cb_step_rc_ok "$rc"; then
        ceph_json_ui_info_name_in_list_response "$resp" "$rule_name" "${SAFE_CURL_HTTP_CODE:-}"
        check_rc=$?
        case "$check_rc" in
          0)
            _ceph_cluster_crush_precond "$rule_name" "found"
            unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
            return 0
            ;;
          1)
            _ceph_cluster_crush_precond "$rule_name" "not found"
            cb_step_fail_reason "$tc" "$title" "선행 조건 미충족" \
              "Message" "Pool 생성에 사용할 CRUSH Rule이 조회되지 않았습니다." \
              "Hint" "Cluster에 ${rule_name}을 구성한 후 다시 실행하세요."
            unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
            return 1
            ;;
        esac
      fi
    fi
    unset CB_STEP_SERVER_POLL_QUIET CB_STEP_HTTP_JSON_STDERR_DUMPED \
      CB_STEP_HTTP_RESPONSE_STDERR_DUMPED 2>/dev/null || true

    _ceph_cluster_crush_precond "$rule_name" "확인 불가" \
      "Note" "CRUSH Rule 목록을 조회할 수 없어 생성 요청 후 목록 조회로 검증합니다."
    return 0
  }

  # INT-CEPH-004 — Replicated Pool 생성 (CRUSH Rule 확인 후 POST, Block·NVMe-oF용)
  _ceph_cluster_create_replicated_pool() {
    local payload

    _ceph_cluster_verify_replicated_crush_rule \
      "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" || return 1

    ceph_http_prepare
    payload=$("$JQ_CMD" -nc \
      --arg pool "$REPLICATED_POOL_NAME" \
      --arg rule "$CEPH_CLUSTER_REPLICATED_CRUSH_RULE" \
      '{
        pool: $pool,
        poolType: "replicated",
        pgAutoscaleMode: "on",
        pgNum: 32,
        size: 3,
        flags: [],
        applicationMetadata: ["rbd"],
        ruleName: $rule,
        compressionMode: "none",
        quotaMaxBytes: 0
      }')

    _ceph_cluster_create_pool "$REPLICATED_POOL_NAME" "Replicated Pool" \
      CLUSTER_REPLICATED_POOL_NAME "$payload"
  }

  # INT-CEPH-005 — EC Profile POST 후 erasure-code-profile 목록에서 확인
  _ceph_cluster_create_ec_profile() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/cluster/pool/ec-profile?provider=$PROVIDER_ID" \
      -d '{
      "name": "'"$EC_PROFILE_NAME"'",
      "plugin": "jerasure",
      "k": 4,
      "m": 2,
      "crushFailureDomain": "osd",
      "crushRoot": "default",
      "directory": "/usr/lib64/ceph/erasure-code",
      "packetsize": 2048,
      "technique": "reed_sol_van"
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi

    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    _ceph_cluster_finish_create_verify "EC Profile" "$EC_PROFILE_NAME" CLUSTER_EC_PROFILE_NAME "${rc:-200}" \
      "$DOMAIN/cluster/pool/ui-info/erasure-code-profile?provider=$PROVIDER_ID" \
      ceph_json_ui_info_name_in_list_response \
      "EC Profile이 목록에서 확인되었습니다." \
      "${CEPH_EC_PROFILE_CREATE_VERIFY_FAIL_HINT:-$(ceph_cluster_ec_profile_create_verify_fail_hint)}"
  }

  # INT-CEPH-006 — Erasure Pool 생성 (EC Profile 없으면 SKIP)
  _ceph_cluster_create_erasure_pool() {
    local p="${CLUSTER_EC_PROFILE_NAME:-}"
    p="${p//[[:space:]]/}"

    if [[ -z "$p" || "$p" == "null" ]]; then
      cb_step_skip_here \
        "Cause" "선행 단계 실패" \
        "Message" "EC Profile 생성에 실패하여 Erasure Pool 생성을 진행하지 않았습니다." \
        "Hint" "EC Profile 생성 결과를 먼저 확인하세요."
      return 0
    fi

    _ceph_cluster_create_pool "$ERASURE_POOL_NAME" "Erasure Pool" CLUSTER_ERASURE_POOL_NAME \
      '{
      "pool": "'"$ERASURE_POOL_NAME"'",
      "poolType": "erasure",
      "pgNum": 1,
      "pgAutoscaleMode": "on",
      "applicationMetadata": ["cephfs"],
      "configuration": {},
      "size": 3,
      "compressionMode": "none",
      "flags": [],
      "erasureCodeProfile": "'"$p"'"
    }'
  }

  echo "▶ ${CEPH_CREATE_TITLE_CLUSTER} — ceph_create_cluster.sh"
  ui_divider thick
  echo ""

  try_step "INT-CEPH-004" "풀 생성 (Replicated)" _ceph_cluster_create_replicated_pool
  try_step "INT-CEPH-005" "EC Profile 생성" _ceph_cluster_create_ec_profile
  try_step "INT-CEPH-006" "풀 생성 (Erasure)" _ceph_cluster_create_erasure_pool

  if declare -F ceph_tc_report_finish >/dev/null 2>&1; then
    ceph_tc_report_finish
  fi
  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_CREATE_TITLE_CLUSTER" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_cluster_resources"
fi
