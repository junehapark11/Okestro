#!/bin/bash
# CEPH (SDS+) Cluster 삭제 (3단계, 생성 역순)
#   [1] Erasure Pool   — EC Profile 참조 해제 후 삭제 가능
#   [2] EC Profile     — Erasure Pool 제거 후 삭제 (즉시 반영, 폴링 없음)
#   [3] Replicated Pool — 독립 리소스 (마지막)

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

CEPH_DELETE_TITLE_CLUSTER="${CEPH_DELETE_TITLE_CLUSTER:-Cluster 기본 리소스 삭제}"

delete_cluster_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/delete/ceph_delete_cluster_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  if ! cb_delete_guard_ids_section "-" "Cluster 리소스 삭제" \
      "$CEPH_IDS_SECTION_MARKER_CLUSTER" "Cluster 생성을 먼저 실행하세요."; then
    cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_CLUSTER" \
      "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
    ceph_step_log_end
    return 0
  fi

  ceph_step_source_try_step

  # DELETE URL (pool|ec-profile, 단건)
  _ceph_cluster_delete_url() {
    local name="$1" url_kind="$2"
    if [[ "$url_kind" == "ec-profile" ]]; then
      printf '%s' "$DOMAIN/cluster/pool/ec-profile/${name}?provider=$PROVIDER_ID"
    else
      printf '%s' "$DOMAIN/cluster/pool/${name}?provider=$PROVIDER_ID"
    fi
  }

  # $1=export 변수명, $2=pool|ec-profile, $3=리소스 표시명(생략 시 try_step 제목에서 추출)
  _ceph_cluster_delete_one() {
    local var_name="${1:?var}" url_kind="${2:?kind}"
    local resource_title="${3:-${CB_TRY_STEP_TITLE:-리소스}}"
    local resp rc msg name http url
    local _nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"
    local label="Name"
    local -i _w="${CB_STEP_DELETE_LABEL_WIDTH:-${CB_STEP_RESULT_LABEL_WIDTH:-20}}"

    resource_title="${resource_title%" 삭제"}"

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

    _emit_delete_result() {
      local _http="$1" _rc="$2"
      _CB_DELETE_RESULT_PAIRS=("HTTP" "$_http" "returnCode" "$_rc")
      cb_delete_result_pair "$label" "$name"
      echo "${CB_STEP_DELETE_RESULT_BLOCK_TITLE:-📄 삭제 결과}"
      local _k _v _i
      for ((_i = 0; _i < ${#_CB_DELETE_RESULT_PAIRS[@]}; _i += 2)); do
        _k="${_CB_DELETE_RESULT_PAIRS[_i]}"
        _v="${_CB_DELETE_RESULT_PAIRS[_i + 1]}"
        printf '   %-*s : %s\n' "$_w" "$_k" "$_v"
      done
      echo ""
      unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    }

    name="${!var_name:-}"
    if [[ -z "$name" || "$name" == "null" ]]; then
      cb_step_skip_missing_id_here "$var_name"
      return 0
    fi

    url="$(_ceph_cluster_delete_url "$name" "$url_kind")"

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
    _emit_delete_result "$http" "$rc"

    if [[ "$url_kind" == "ec-profile" ]]; then
      cb_step_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}"
    elif ! ceph_step_poll_until_absent "$resource_title" "$name" \
        "$DOMAIN/cluster/pool?provider=$PROVIDER_ID" \
        ceph_json_name_in_list_response; then
      return 1
    fi

    _ids_clear_var
    return 0
  }

  echo "▶ ${CEPH_DELETE_TITLE_CLUSTER} — ceph_delete_cluster.sh"
  ui_divider thick
  echo ""
  cb_ids_print_delete_target_block "Cluster 블록" "$CEPH_IDS_SECTION_MARKER_CLUSTER"

  try_step "INT-CEPH-002" "Erasure Pool 삭제" \
    _ceph_cluster_delete_one CLUSTER_ERASURE_POOL_NAME pool
  try_step "INT-CEPH-002" "EC Profile 삭제" \
    _ceph_cluster_delete_one CLUSTER_EC_PROFILE_NAME ec-profile
  try_step "INT-CEPH-002" "Replicated Pool 삭제" \
    _ceph_cluster_delete_one CLUSTER_REPLICATED_POOL_NAME pool

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_CLUSTER" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call delete_cluster_resources"
fi
