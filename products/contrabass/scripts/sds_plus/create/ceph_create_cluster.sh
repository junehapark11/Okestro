#!/bin/bash
# CEPH (SDS+) Cluster 생성 (3단계, 의존성 순)
#   [1] Replicated Pool — 독립 리소스 (RBD/RGW/CephFS용)
#   [2] EC Profile     — Erasure Pool 선행 조건
#   [3] Erasure Pool   — erasureCodeProfile → [2] 참조

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CEPH_SCRIPT_ROOT="${CEPH_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CEPH_ROOT="${CEPH_ROOT:-$(dirname "$(dirname "$CEPH_SCRIPT_ROOT")")}"
IDS_FILE="${CEPH_IDS_FILE:-$CEPH_ROOT/config/ids/ids.ceph.env}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CEPH_ROOT/scripts/common}"

if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  # shellcheck source=/dev/null
  source "$CEPH_SCRIPT_ROOT/ceph_common.sh"
fi
if ! declare -f cb_step_safe_curl_into &>/dev/null; then
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_step_report.inc.sh"
fi

CEPH_CREATE_TITLE_CLUSTER="${CEPH_CREATE_TITLE_CLUSTER:-Cluster 기본 리소스 생성}"

create_cluster_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/create/ceph_create_cluster_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()
  local TS prefix POOL_NAME EC_PROFILE_NAME ERASURE_POOL_NAME

  TS=$(date +%Y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  POOL_NAME="${prefix}pool-${TS}"
  EC_PROFILE_NAME="${prefix}ec-${TS}"
  ERASURE_POOL_NAME="${prefix}erasure-pool-${TS}"

  ceph_step_source_try_step

  local _ceph_cluster_ids_header_done=0
  _ceph_cluster_append_ids() {
    [[ -n "${IDS_FILE:-}" ]] || return 0
    local var _v
    mkdir -p "$(dirname "$IDS_FILE")"
    if [[ "${_ceph_cluster_ids_header_done:-0}" -eq 0 ]]; then
      echo "" >> "$IDS_FILE"
      echo "# ----------------------------------------------------------------------" >> "$IDS_FILE"
      echo "# ${CEPH_IDS_SECTION_MARKER_CLUSTER} $(date '+%Y-%m-%d %H:%M:%S')" >> "$IDS_FILE"
      _ceph_cluster_ids_header_done=1
    fi
    for var in "$@"; do
      _v="${!var-}"
      [[ -z "$_v" ]] && continue
      printf 'export %s=%q\n' "$var" "$_v" >> "$IDS_FILE"
    done
  }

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

  # safe_curl 비2xx — PG 한도면 📄 오류 정보(Cause), 아니면 기본 HTTP FAIL
  _ceph_cluster_fail_pool_create_curl() {
    local tc="$1" title="$2" resp="$3" pool_kind="$4"
    local rc msg

    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ "$rc" == "CPH-400-2" || "$msg" == *"creatable PGs"* ]]; then
      _ceph_cluster_check_pool_create_rc "$tc" "$title" "$rc" "$msg" "$pool_kind"
      return 1
    fi
    cb_step_fail_after_safe_curl "$resp"
    return 1
  }

  _ceph_cluster_create_replicated_pool() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/cluster/pool?provider=$PROVIDER_ID" \
      -d '{
      "pool": "'"$POOL_NAME"'",
      "poolType": "replicated",
      "pgNum": 8,
      "pgAutoscaleMode": "on",
      "applicationMetadata": ["rbd"],
      "configuration": {},
      "size": 3,
      "compressionMode": "none",
      "flags": [],
      "ruleName": "replicated_rule"
    }'; then
      _ceph_cluster_fail_pool_create_curl "$tc" "$title" "$resp" "Replicated Pool"
      return 1
    fi

    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      _ceph_cluster_check_pool_create_rc "$tc" "$title" "$rc" "$msg" "Replicated Pool"
      return 1
    fi

    CLUSTER_POOL_NAME="$POOL_NAME"
    _ceph_cluster_append_ids CLUSTER_POOL_NAME
    cb_step_emit_create_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$POOL_NAME"
    return 0
  }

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
    _ceph_cluster_append_ids CLUSTER_EC_PROFILE_NAME
    cb_step_emit_create_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$EC_PROFILE_NAME"
    return 0
  }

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

    CLUSTER_ERASURE_POOL_NAME="$ERASURE_POOL_NAME"
    _ceph_cluster_append_ids CLUSTER_ERASURE_POOL_NAME
    cb_step_emit_create_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$ERASURE_POOL_NAME"
    return 0
  }

  echo "▶ ${CEPH_CREATE_TITLE_CLUSTER} — ceph_create_cluster.sh"
  ui_divider thick
  echo ""

  try_step "INT-CEPH-002" "Replicated Pool 생성" _ceph_cluster_create_replicated_pool
  cb_step_wait_async_done 3
  try_step "INT-CEPH-005" "EC Profile 생성" _ceph_cluster_create_ec_profile
  cb_step_wait_async_done 3
  try_step "INT-CEPH-004" "Erasure Pool 생성" _ceph_cluster_create_erasure_pool
  cb_step_wait_async_done 3

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_CREATE_TITLE_CLUSTER" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_cluster_resources"
fi
