#!/bin/bash
# CEPH (SDS+) Cluster 생성 — Replicated Pool → EC Profile → Erasure Pool (3단계)
# Pool은 POST 200만으로 ids 저장하지 않음 · GET /cluster/pool 목록 확인(max 30s) 후 PASS

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CEPH_SCRIPT_ROOT="${CEPH_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CEPH_ROOT="${CEPH_ROOT:-$(dirname "$(dirname "$CEPH_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CEPH_ROOT/scripts/common}"

if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  # shellcheck source=/dev/null
  source "$CEPH_SCRIPT_ROOT/ceph_common.sh"
fi
if ! declare -f cb_step_safe_curl_into &>/dev/null; then
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_step_report.inc.sh"
fi

# TC 리포트 훅 (report/product-script/ceph) — 미존재 시 조용히 생략
CEPH_REPORT_DIR="${CEPH_REPORT_DIR:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/report/product-script/ceph}"
# shellcheck source=/dev/null
[[ -f "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh" ]] && source "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh"

CEPH_CREATE_TITLE_CLUSTER="${CEPH_CREATE_TITLE_CLUSTER:-Cluster 기본 리소스 생성}"

# Cluster 3단계 생성 시나리오 (try_step·요약·로그)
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

  # 접두사·타임스탬프 기반 리소스 이름
  TS=$(date +%Y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  REPLICATED_POOL_NAME="${prefix}rp-${TS}"
  EC_PROFILE_NAME="${prefix}ec-${TS}"
  ERASURE_POOL_NAME="${prefix}ep-${TS}"

  ceph_step_source_try_step
  if declare -F ceph_tc_report_begin >/dev/null 2>&1; then
    ceph_tc_report_begin cluster || return $?
  fi

  # Pool POST returnCode 검증 — PG 한도(CPH-400-2) 전용 FAIL
  _ceph_cluster_check_pool_create_rc() {
    local tc="$1" title="$2" rc="$3" msg="$4" pool_kind="$5"
    local -a _extra=("HTTP" "${SAFE_CURL_HTTP_CODE:-?}")

    [[ -n "$rc" ]] && cb_step_rc_ok "$rc" && return 0
    [[ "$msg" == "null" ]] && msg=""
    [[ -n "$rc" ]] && _extra+=("returnCode" "$rc")

    if [[ "$rc" == "CPH-400-2" || "$msg" == *"creatable PGs"* ]]; then
      if [[ -n "$msg" && "${CB_STEP_HTTP_JSON_STDERR_DUMPED:-}" != "1" ]]; then
        _extra+=("Message" "$msg")
      fi
      cb_step_fail_reason "$tc" "$title" \
        "PG 생성 가능 수 초과 - 현재 클러스터 정책/PG 한도상 ${pool_kind} 생성 불가" \
        "${_extra[@]}"
      return 1
    fi

    cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
    return 1
  }

  # Pool POST curl FAIL — PG 한도면 전용 Cause, 아니면 HTTP FAIL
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

  # GET /cluster/pool 목록에 이름 나타날 때까지 폴링 (max 30s)
  _ceph_cluster_verify_pool_created() {
    local pool_name="$1" pool_kind="$2"
    ceph_step_poll_until_present "$pool_kind" "$pool_name" \
      "$DOMAIN/cluster/pool?provider=$PROVIDER_ID" \
      ceph_json_pool_name_in_list_response
  }

  # Pool POST 성공 후: 생성 결과 → 목록 확인 → ids.env·PASS
  _ceph_cluster_finish_pool_create() {
    local pool_name="$1" pool_kind="$2" cluster_var="$3"
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local resp_rc="${4:-200}"

    cb_step_emit_create_result_kv "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$resp_rc" \
      "Name" "$pool_name"

    if ! _ceph_cluster_verify_pool_created "$pool_name" "$pool_kind"; then
      return 1
    fi

    printf -v "$cluster_var" '%s' "$pool_name"
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_CLUSTER" \
      _ceph_cluster_ids_header_done "$cluster_var"
    cb_step_pass_here
    return 0
  }

  # INT-CEPH-002 — Replicated Pool (RBD·Block/NVMe-oF용)
  _ceph_cluster_create_replicated_pool() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg payload=""

    ceph_http_prepare
    payload=$("$JQ_CMD" -nc \
      --arg pool "$REPLICATED_POOL_NAME" \
      '{
        pool: $pool,
        poolType: "replicated",
        pgNum: 32,
        pgAutoscaleMode: "on",
        applicationMetadata: ["rbd"],
        configuration: {},
        size: 3,
        compressionMode: "none",
        flags: [],
        ruleName: "replicated_rule"
      }')

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/cluster/pool?provider=$PROVIDER_ID" \
      -d "$payload"; then
      _ceph_cluster_fail_pool_create_curl "$tc" "$title" "$resp" "Replicated Pool"
      return 1
    fi

    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      _ceph_cluster_check_pool_create_rc "$tc" "$title" "$rc" "$msg" "Replicated Pool"
      return 1
    fi

    _ceph_cluster_finish_pool_create "$REPLICATED_POOL_NAME" "Replicated Pool" \
      CLUSTER_REPLICATED_POOL_NAME "${rc:-200}"
  }

  # INT-CEPH-005 — EC Profile (Erasure Pool 선행·목록 확인 없음)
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

    CLUSTER_EC_PROFILE_NAME="$EC_PROFILE_NAME"
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_CLUSTER" \
      _ceph_cluster_ids_header_done CLUSTER_EC_PROFILE_NAME
    cb_step_emit_create_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$EC_PROFILE_NAME"
    return 0
  }

  # INT-CEPH-004 — Erasure Pool (EC Profile 참조)
  _ceph_cluster_create_erasure_pool() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/cluster/pool?provider=$PROVIDER_ID" \
      -d '{
      "pool": "'"$ERASURE_POOL_NAME"'",
      "poolType": "erasure",
      "pgNum": 1,
      "pgAutoscaleMode": "on",
      "applicationMetadata": ["cephfs"],
      "configuration": {},
      "size": 3,
      "compressionMode": "none",
      "flags": [],
      "erasureCodeProfile": "'"$EC_PROFILE_NAME"'"
    }'; then
      _ceph_cluster_fail_pool_create_curl "$tc" "$title" "$resp" "Erasure Pool"
      return 1
    fi

    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      _ceph_cluster_check_pool_create_rc "$tc" "$title" "$rc" "$msg" "Erasure Pool"
      return 1
    fi

    _ceph_cluster_finish_pool_create "$ERASURE_POOL_NAME" "Erasure Pool" \
      CLUSTER_ERASURE_POOL_NAME "${rc:-200}"
  }

  echo "▶ ${CEPH_CREATE_TITLE_CLUSTER} — ceph_create_cluster.sh"
  ui_divider thick
  echo ""

  # 3단계 순차 실행 · 실패해도 후속 단계 계속 · 요약은 마지막 1회
  try_step "INT-CEPH-002" "[클러스터] 풀 생성 - Replicated Pool 생성" _ceph_cluster_create_replicated_pool
  try_step "INT-CEPH-005" "[클러스터] 풀 생성(크러시 규칙) - EC Profile 생성" _ceph_cluster_create_ec_profile
  try_step "INT-CEPH-004" "[클러스터] 크러시 규칙 생성 - Erasure Pool 생성" _ceph_cluster_create_erasure_pool

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_CREATE_TITLE_CLUSTER" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  if declare -F ceph_tc_report_finish >/dev/null 2>&1; then
    ceph_tc_report_finish
  fi
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_cluster_resources"
fi
