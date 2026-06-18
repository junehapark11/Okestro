#!/bin/bash
# CEPH (SDS+) Block 삭제 — Subsystem → RBD Image → NVMe-oF(신규 생성분)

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
# shellcheck source=/dev/null
source "$CEPH_SCRIPT_ROOT/ceph_block_lib.sh"

CEPH_DELETE_TITLE_BLOCK="${CEPH_DELETE_TITLE_BLOCK:-Block 리소스 삭제 (RBD, NVMe-oF)}"

delete_block_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/delete/ceph_delete_block_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  if ! cb_delete_guard_ids_section "-" "Block 리소스 삭제" \
      "$CEPH_IDS_SECTION_MARKER_BLOCK" "Block 생성을 먼저 실행하세요."; then
    cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_BLOCK" \
      "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
    ceph_step_log_end
    return 0
  fi

  ceph_step_source_try_step

  _ceph_block_delete_subsystem() {
    local resp rc msg http nqn_enc gw _nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"

    _nf_restore() {
      [[ -n "$_nf_prev" ]] && export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP="$_nf_prev" \
        || unset CB_DELETE_TREAT_NOT_FOUND_AS_SKIP
      unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    }
    _ids_clear() {
      ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" BLOCK_NVME_NQN
      BLOCK_NVME_NQN=""
      if [[ "${BLOCK_NVME_REUSED:-}" == "1" ]]; then
        ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" \
          BLOCK_NVME_POOL BLOCK_NVME_GROUP BLOCK_NVME_GW_GROUP BLOCK_NVME_REUSED
        BLOCK_NVME_POOL="" BLOCK_NVME_GROUP="" BLOCK_NVME_GW_GROUP="" BLOCK_NVME_REUSED=""
      fi
    }

    if [[ -z "${BLOCK_NVME_NQN:-}" ]]; then
      cb_step_skip_here "Cause" "BLOCK_NVME_NQN 없음" "Action" "Subsystem 삭제 생략"
      return 0
    fi

    nqn_enc=$(printf '%s' "$BLOCK_NVME_NQN" | sed 's/:/%3A/g; s/;/%3B/g')
    gw="${BLOCK_NVME_GW_GROUP:-default}"

    export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP=1
    CB_DELETE_RESOURCE_LINE_FN() { cb_delete_result_pair "NQN" "$BLOCK_NVME_NQN"; }

    if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" \
      -X DELETE "$DOMAIN/rbd/nvme/subsystem/${nqn_enc}?gatewayGroup=${gw}"; then
      if _cb_delete_skip_if_resource_not_found "${SAFE_CURL_HTTP_CODE:-?}" "$resp"; then
        _nf_restore; _ids_clear
        return 0
      fi
      _nf_restore
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi

    http="${SAFE_CURL_HTTP_CODE:-?}"
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    _nf_restore

    if [[ "$http" =~ ^(200|204)$ ]] || cb_step_rc_ok "$rc" || [[ "$msg" == "COMMON_OK" ]]; then
      _cb_delete_invoke_resource_line_then_pass_and_wait \
        "HTTP: $http" "returnCode: ${rc:-200}" "NQN: $BLOCK_NVME_NQN"
      _ids_clear
      return 0
    fi

    echo "⚠️ Subsystem 삭제 실패 — ids에서 NQN 제거 (콘솔 수동 삭제 필요할 수 있음)"
    _ids_clear
    cb_step_skip_here \
      "HTTP" "$http" "returnCode" "${rc:-?}" \
      "Note" "API 삭제 실패 — NQN ids 정리 완료"
    return 0
  }

  _ceph_block_delete_rbd() {
    local var_pool="BLOCK_IMAGE_POOL" var_name="BLOCK_IMAGE_NAME"
    local resp rc msg http name pool _nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"
    local _snap_var="BLOCK_SNAPSHOT_NAME"

    _nf_restore() {
      [[ -n "$_nf_prev" ]] && export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP="$_nf_prev" \
        || unset CB_DELETE_TREAT_NOT_FOUND_AS_SKIP
      unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    }
    _ids_clear() {
      ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" \
        "$var_name" "$var_pool" "$_snap_var"
      printf -v "$var_name" ''
      printf -v "$var_pool" ''
      printf -v "$_snap_var" ''
    }

    name="${!var_name:-}"
    pool="${!var_pool:-images}"
    [[ -z "$name" || "$name" == "null" ]] && {
      cb_step_skip_missing_id_here "$var_name"
      return 0
    }

    export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP=1
    CB_DELETE_RESOURCE_LINE_FN() {
      cb_delete_result_pair "Image" "${pool}/${name}"
    }

    if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" \
      -X DELETE "$DOMAIN/rbd/image/${pool}/${name}?provider=$PROVIDER_ID"; then
      if _cb_delete_skip_if_resource_not_found "${SAFE_CURL_HTTP_CODE:-?}" "$resp"; then
        _nf_restore; _ids_clear; return 0
      fi
      _nf_restore; cb_step_fail_after_safe_curl "$resp"; return 1
    fi

    http="${SAFE_CURL_HTTP_CODE:-?}"
    if _cb_step_response_is_resource_not_found "$http" "$resp" \
      && _cb_delete_skip_if_resource_not_found "$http" "$resp"; then
      _nf_restore; _ids_clear; return 0
    fi

    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc" && [[ "$msg" != "COMMON_OK" ]]; then
      _nf_restore
      cb_step_fail_return_code "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "$http" "$rc" "$msg"
      return 1
    fi
    [[ -z "$rc" ]] && rc=200
    _nf_restore
    _cb_delete_invoke_resource_line_then_pass_and_wait \
      "HTTP: $http" "returnCode: $rc" "Image: ${pool}/${name}"
    _ids_clear
    return 0
  }

  _ceph_block_delete_nvmeof() {
    local resp rc msg http svc_name src _nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"
    local -a _clear_vars=(
      BLOCK_NVME_SERVICE_NAME BLOCK_NVME_POOL BLOCK_NVME_GROUP
      BLOCK_NVME_GW_GROUP BLOCK_NVME_OWNS_SERVICE BLOCK_NVME_REUSED
    )

    _nf_restore() {
      [[ -n "$_nf_prev" ]] && export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP="$_nf_prev" \
        || unset CB_DELETE_TREAT_NOT_FOUND_AS_SKIP
      unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    }
    _ids_clear() {
      ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" "${_clear_vars[@]}"
      local v
      for v in "${_clear_vars[@]}"; do printf -v "$v" ''; done
    }

    if ! _ceph_block_should_delete_nvme_service; then
      cb_step_skip_here \
        "Cause" "삭제 대상 NVMe-oF 없음" \
        "Note" "재사용 서비스이거나 스크립트가 생성하지 않음"
      return 0
    fi

    svc_name="${BLOCK_NVME_SERVICE_NAME:-}"
    src="ids"
    if [[ -z "$svc_name" ]]; then
      svc_name=$(_ceph_block_resolve_nvme_delete_name \
        "${BLOCK_NVME_POOL:-}" "${BLOCK_NVME_GROUP:-}" "${BLOCK_NVME_GW_GROUP:-}" || true)
      src="메타데이터 복구"
    fi
    [[ -z "$svc_name" ]] && {
      cb_step_skip_here "Cause" "serviceName 복구 실패" "Action" "NVMe-oF 삭제 생략"
      return 0
    }

    export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP=1
    CB_DELETE_RESOURCE_LINE_FN() {
      cb_delete_result_pair "Service Name" "$svc_name"
      [[ "$src" != "ids" ]] && cb_delete_result_pair "Note" "$src"
    }

    if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" \
      -X DELETE "$DOMAIN/cluster/service/${svc_name}?provider=$PROVIDER_ID"; then
      if _cb_delete_skip_if_resource_not_found "${SAFE_CURL_HTTP_CODE:-?}" "$resp"; then
        _nf_restore; _ids_clear; return 0
      fi
      _nf_restore; cb_step_fail_after_safe_curl "$resp"; return 1
    fi

    http="${SAFE_CURL_HTTP_CODE:-?}"
    if _cb_step_response_is_resource_not_found "$http" "$resp" \
      && _cb_delete_skip_if_resource_not_found "$http" "$resp"; then
      _nf_restore; _ids_clear; return 0
    fi

    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc" && [[ "$msg" != "COMMON_OK" ]]; then
      _nf_restore
      cb_step_fail_return_code "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "$http" "$rc" "$msg"
      return 1
    fi
    [[ -z "$rc" ]] && rc=200
    _nf_restore
    _cb_delete_invoke_resource_line_then_pass_and_wait \
      "HTTP: $http" "returnCode: $rc" "Service Name: $svc_name"
    _ids_clear
    return 0
  }

  echo "▶ ${CEPH_DELETE_TITLE_BLOCK} — ceph_delete_block.sh"
  ui_divider thick
  echo ""
  cb_ids_print_delete_target_block "Block 블록" "$CEPH_IDS_SECTION_MARKER_BLOCK"

  try_step "INT-CEPH-003" "NVMe Subsystem 삭제" _ceph_block_delete_subsystem
  try_step "INT-CEPH-003" "RBD Image 삭제" _ceph_block_delete_rbd
  try_step "INT-CEPH-003" "NVMe-oF 서비스 삭제" _ceph_block_delete_nvmeof

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_BLOCK" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call delete_block_resources"
fi
