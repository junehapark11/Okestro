#!/bin/bash
# CEPH (SDS+) Cluster 삭제 — Erasure Pool → EC Profile → Replicated Pool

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

CEPH_DELETE_TITLE_CLUSTER="${CEPH_DELETE_TITLE_CLUSTER:-Cluster 리소스 삭제 (Pool, EC Profile)}"

delete_cluster_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/delete/ceph_delete_cluster_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  if ! ceph_delete_guard_ids_section "Cluster 리소스 삭제" \
      "$CEPH_IDS_SECTION_MARKER_CLUSTER" "Cluster 생성을 먼저 실행하세요."; then
    cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_CLUSTER" \
      "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
    ceph_step_log_end
    return 0
  fi

  ceph_step_source_try_step

  # $1=export 변수명, $2=pool|ec-profile
  _ceph_cluster_delete_one() {
    local var_name="${1:?var}" url_kind="${2:?kind}"
    local resp rc msg name http url
    local _nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"
    local label="Pool Name"

    _nf_restore() {
      [[ -n "$_nf_prev" ]] && export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP="$_nf_prev" || unset CB_DELETE_TREAT_NOT_FOUND_AS_SKIP
      unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    }

    _ids_clear_var() {
      ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_CLUSTER" "$var_name"
      printf -v "$var_name" ''
    }

    _skip_not_found() {
      _nf_restore
      _ids_clear_var
      return 0
    }

    name="${!var_name:-}"
    if [[ -z "$name" || "$name" == "null" ]]; then
      cb_step_skip_missing_id_here "$var_name"
      return 0
    fi

    if [[ "$url_kind" == "ec-profile" ]]; then
      url="$DOMAIN/cluster/pool/ec-profile/${name}?provider=$PROVIDER_ID"
      label="EC Profile"
    else
      url="$DOMAIN/cluster/pool/${name}?provider=$PROVIDER_ID"
    fi

    export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP=1
    CB_DELETE_RESOURCE_LINE_FN() {
      cb_delete_result_pair "$label" "$name"
    }

    if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" \
      -X DELETE "$url"; then
      if _cb_delete_skip_if_resource_not_found "${SAFE_CURL_HTTP_CODE:-?}" "$resp"; then
        _skip_not_found
        return 0
      fi
      cb_step_fail_after_safe_curl "$resp"
      _nf_restore
      return 1
    fi

    http="${SAFE_CURL_HTTP_CODE:-?}"
    if _cb_step_response_is_resource_not_found "$http" "$resp" \
      && _cb_delete_skip_if_resource_not_found "$http" "$resp"; then
      _skip_not_found
      return 0
    fi

    if [[ "$http" == "204" && -z "$resp" ]]; then
      rc=204
    else
      rc=$(safe_jq '.returnCode // .status // empty' "$resp")
      msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
      [[ "$msg" == "null" ]] && msg=""
      if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc" && [[ "$msg" != "COMMON_OK" ]]; then
        cb_step_fail_return_code "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "$http" "$rc" "$msg"
        _nf_restore
        return 1
      fi
      [[ -z "$rc" ]] && rc=200
    fi

    _nf_restore
    _cb_delete_invoke_resource_line_then_pass_and_wait \
      "HTTP: $http" "returnCode: $rc"
    _ids_clear_var
    return 0
  }

  echo "▶ ${CEPH_DELETE_TITLE_CLUSTER} — ceph_delete_cluster.sh"
  ui_divider thick
  echo ""

  try_step "INT-CEPH-002" "Erasure Pool 삭제" \
    _ceph_cluster_delete_one CLUSTER_ERASURE_POOL_NAME pool
  try_step "INT-CEPH-002" "EC Profile 삭제" \
    _ceph_cluster_delete_one CLUSTER_EC_PROFILE_NAME ec-profile
  try_step "INT-CEPH-002" "Replicated Pool 삭제" \
    _ceph_cluster_delete_one CLUSTER_POOL_NAME pool

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_CLUSTER" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call delete_cluster_resources"
fi
