#!/bin/bash
# CEPH (SDS+) Block 삭제 — Snapshot → RBD Image → Subsystem → NVMe-oF(신규 생성분)
# 삭제 try_step·DELETE API는 이 파일. NVMe 목록 조회만 ceph_block_lib 공용 HTTP 사용.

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

# shellcheck source=/dev/null
source "$CEPH_SCRIPT_ROOT/ceph_block_lib.sh"

CEPH_DELETE_TITLE_BLOCK="${CEPH_DELETE_TITLE_BLOCK:-Block 리소스 삭제}"

# ids에 serviceName 없을 때 pool/group/gwGroup·서비스 목록으로 복구 (delete 전용)
_ceph_delete_block_resolve_nvme_service_name() {
  local pool="${1:-}" group="${2:-}" gw_group="${3:-}" sid="" resp match=""
  if [[ -n "$gw_group" && "$gw_group" == *.nvme ]]; then
    sid="${gw_group%.nvme}"
    [[ -n "$sid" && "$sid" != "nvme" ]] && { echo "nvmeof.${sid}"; return 0; }
  fi
  [[ -n "$pool" && -n "$gw_group" && "$gw_group" != *.* && "$gw_group" != "nvme" ]] && \
    { echo "nvmeof.${pool}.${gw_group}"; return 0; }
  [[ -n "$pool" && -n "$group" && "$group" != "nvme" ]] && \
    { echo "nvmeof.${pool}.${group}"; return 0; }
  pool="${pool:-${CLUSTER_REPLICATED_POOL_NAME:-}}"
  [[ -z "$pool" ]] && return 1
  resp=$(_ceph_block_fetch_service_list 2>/dev/null) || return 1
  while IFS= read -r n; do
    [[ -z "$n" ]] && continue
    [[ "$n" == "nvmeof.${pool}."* ]] && { echo "$n"; return 0; }
  done < <(_ceph_block_nvmeof_tsv "$resp" | cut -f1)
  while IFS= read -r n; do
    [[ -z "$n" ]] && continue
    [[ "$n" == *"${pool}"* ]] && { match="$n"; break; }
  done < <(_ceph_block_nvmeof_tsv "$resp" | cut -f1)
  [[ -n "$match" ]] && { echo "$match"; return 0; }
  return 1
}

# 스크립트가 신규 생성한 NVMe-oF만 삭제 대상
_ceph_delete_block_should_delete_nvmeof() {
  [[ "${BLOCK_NVME_REUSED:-}" == "1" ]] && return 1
  [[ "${BLOCK_NVME_OWNS_SERVICE:-}" == "1" ]] && return 0
  return 1
}

# DELETE 공통 ($2=1: returnCode 오류 시 FAIL 대신 SKIP+ids 정리 — Subsystem용)
# 호출 전 CB_DELETE_RESOURCE_LINE_FN 설정 · $3=ids 정리 함수명
_ceph_delete_block_via_delete() {
  local url="$1" soft_fail="${2:-0}" ids_clear_fn="${3:?}"
  shift 3
  local -a pass_extra=("$@")
  local resp rc msg http _nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"

  _nf_restore() {
    [[ -n "$_nf_prev" ]] && export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP="$_nf_prev" \
      || unset CB_DELETE_TREAT_NOT_FOUND_AS_SKIP
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  }

  export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP=1

  if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" -X DELETE "$url"; then
    if _cb_delete_skip_if_resource_not_found "${SAFE_CURL_HTTP_CODE:-?}" "$resp"; then
      _nf_restore; "$ids_clear_fn"; return 0
    fi
    _nf_restore; cb_step_fail_after_safe_curl "$resp"; return 1
  fi

  http="${SAFE_CURL_HTTP_CODE:-?}"
  if _cb_step_response_is_resource_not_found "$http" "$resp" \
    && _cb_delete_skip_if_resource_not_found "$http" "$resp"; then
    _nf_restore; "$ids_clear_fn"; return 0
  fi

  rc=$(safe_jq '.returnCode // .status // empty' "$resp")
  msg=$(safe_jq '.returnMessage // .message // empty' "$resp")

  if [[ "$soft_fail" == "1" ]]; then
    _nf_restore
    if [[ "$http" =~ ^(200|204)$ ]] || cb_step_rc_ok "$rc" || [[ "$msg" == "COMMON_OK" ]]; then
      _cb_delete_invoke_resource_line_then_pass_and_wait \
        "HTTP: $http" "returnCode: ${rc:-200}" "${pass_extra[@]}"
      "$ids_clear_fn"
      return 0
    fi
    echo "⚠️ Subsystem 삭제 실패 — ids에서 NQN 제거 (콘솔 수동 삭제 필요할 수 있음)"
    "$ids_clear_fn"
    cb_step_skip_here \
      "HTTP" "$http" "returnCode" "${rc:-?}" \
      "Note" "API 삭제 실패 — NQN ids 정리 완료"
    return 0
  fi

  if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc" && [[ "$msg" != "COMMON_OK" ]]; then
    _nf_restore
    cb_step_fail_return_code "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "$http" "$rc" "$msg"
    return 1
  fi
  [[ -z "$rc" ]] && rc=200
  _nf_restore
  _cb_delete_invoke_resource_line_then_pass_and_wait \
    "HTTP: $http" "returnCode: $rc" "${pass_extra[@]}"
  "$ids_clear_fn"
  return 0
}

_ceph_delete_block_snapshot_ids_clear() {
  ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" BLOCK_SNAPSHOT_NAME
  BLOCK_SNAPSHOT_NAME=""
}

_ceph_delete_block_snapshot() {
  local pool name snap snap_enc url

  snap="${BLOCK_SNAPSHOT_NAME:-}"
  pool="${BLOCK_IMAGE_POOL:-}"
  name="${BLOCK_IMAGE_NAME:-}"

  if [[ -z "$snap" || "$snap" == "null" ]]; then
    cb_step_skip_here "Cause" "BLOCK_SNAPSHOT_NAME 없음" "Action" "Snapshot 삭제 생략"
    return 0
  fi
  if [[ -z "$name" || "$name" == "null" || -z "$pool" || "$pool" == "null" ]]; then
    cb_step_skip_here "Cause" "RBD Image 정보 없음" "Action" "Snapshot 삭제 생략"
    return 0
  fi

  snap_enc=$(printf '%s' "$snap" | "$JQ_CMD" -sRr @uri 2>/dev/null) || snap_enc="$snap"
  url="$DOMAIN/rbd/image/${pool}/${name}/snapshot/${snap_enc}?provider=$PROVIDER_ID"
  CB_DELETE_RESOURCE_LINE_FN() {
    cb_delete_result_pair "Snapshot" "${pool}/${name}@${snap}"
  }
  _ceph_delete_block_via_delete "$url" 0 _ceph_delete_block_snapshot_ids_clear \
    "Snapshot: ${pool}/${name}@${snap}"
}

_ceph_delete_block_rbd_ids_clear() {
  ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" \
    BLOCK_IMAGE_NAME BLOCK_IMAGE_POOL BLOCK_SNAPSHOT_NAME
  BLOCK_IMAGE_NAME="" BLOCK_IMAGE_POOL="" BLOCK_SNAPSHOT_NAME=""
}

_ceph_delete_block_rbd() {
  local name pool url

  name="${BLOCK_IMAGE_NAME:-}"
  pool="${BLOCK_IMAGE_POOL:-images}"
  [[ -z "$name" || "$name" == "null" ]] && {
    cb_step_skip_missing_id_here "BLOCK_IMAGE_NAME"
    return 0
  }

  url="$DOMAIN/rbd/image/${pool}/${name}?provider=$PROVIDER_ID"
  CB_DELETE_RESOURCE_LINE_FN() { cb_delete_result_pair "Image" "${pool}/${name}"; }
  _ceph_delete_block_via_delete "$url" 0 _ceph_delete_block_rbd_ids_clear \
    "Image: ${pool}/${name}"
}

_ceph_delete_block_subsystem_ids_clear() {
  ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" BLOCK_NVME_NQN
  BLOCK_NVME_NQN=""
  if [[ "${BLOCK_NVME_REUSED:-}" == "1" ]]; then
    ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" \
      BLOCK_NVME_POOL BLOCK_NVME_GROUP BLOCK_NVME_GW_GROUP BLOCK_NVME_REUSED
    BLOCK_NVME_POOL="" BLOCK_NVME_GROUP="" BLOCK_NVME_GW_GROUP="" BLOCK_NVME_REUSED=""
  fi
}

_ceph_delete_block_subsystem() {
  local nqn_enc gw url

  if [[ -z "${BLOCK_NVME_NQN:-}" ]]; then
    cb_step_skip_here "Cause" "BLOCK_NVME_NQN 없음" "Action" "Subsystem 삭제 생략"
    return 0
  fi

  nqn_enc=$(printf '%s' "$BLOCK_NVME_NQN" | sed 's/:/%3A/g; s/;/%3B/g')
  gw="${BLOCK_NVME_GW_GROUP:-default}"
  url="$DOMAIN/rbd/nvme/subsystem/${nqn_enc}?gatewayGroup=${gw}"
  CB_DELETE_RESOURCE_LINE_FN() { cb_delete_result_pair "NQN" "$BLOCK_NVME_NQN"; }
  _ceph_delete_block_via_delete "$url" 1 _ceph_delete_block_subsystem_ids_clear \
    "NQN: $BLOCK_NVME_NQN"
}

_ceph_delete_block_nvmeof_ids_clear() {
  local -a _vars=(
    BLOCK_NVME_SERVICE_NAME BLOCK_NVME_POOL BLOCK_NVME_GROUP
    BLOCK_NVME_GW_GROUP BLOCK_NVME_OWNS_SERVICE BLOCK_NVME_REUSED
  )
  local v
  ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" "${_vars[@]}"
  for v in "${_vars[@]}"; do printf -v "$v" ''; done
}

_ceph_delete_block_nvmeof() {
  local svc_name src url

  if ! _ceph_delete_block_should_delete_nvmeof; then
    cb_step_skip_here \
      "Cause" "삭제 대상 NVMe-oF 없음" \
      "Note" "재사용 서비스이거나 스크립트가 생성하지 않음"
    return 0
  fi

  svc_name="${BLOCK_NVME_SERVICE_NAME:-}"
  src="ids"
  if [[ -z "$svc_name" ]]; then
    svc_name=$(_ceph_delete_block_resolve_nvme_service_name \
      "${BLOCK_NVME_POOL:-}" "${BLOCK_NVME_GROUP:-}" "${BLOCK_NVME_GW_GROUP:-}" || true)
    src="메타데이터 복구"
  fi
  [[ -z "$svc_name" ]] && {
    cb_step_skip_here "Cause" "serviceName 복구 실패" "Action" "NVMe-oF 삭제 생략"
    return 0
  }

  url="$DOMAIN/cluster/service/${svc_name}?provider=$PROVIDER_ID"
  CB_DELETE_RESOURCE_LINE_FN() {
    cb_delete_result_pair "Service Name" "$svc_name"
    [[ "$src" != "ids" ]] && cb_delete_result_pair "Note" "$src"
  }
  _ceph_delete_block_via_delete "$url" 0 _ceph_delete_block_nvmeof_ids_clear \
    "Service Name: $svc_name"
}

delete_block_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()
  local nvme_enabled=0

  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/delete/ceph_delete_block_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  if ! cb_delete_guard_ids_section "Block 리소스 삭제" \
      "$CEPH_IDS_SECTION_MARKER_BLOCK" "Block 생성을 먼저 실행하세요." \
      "${CEPH_IDS_FILE:-${IDS_FILE:-}}"; then
    cb_step_log_finish_on_abort
    return 0
  fi

  ceph_step_source_try_step
  if declare -F ceph_tc_report_begin >/dev/null 2>&1; then
    ceph_tc_report_begin block-delete || return $?
  fi

  echo "▶ ${CEPH_DELETE_TITLE_BLOCK} — ceph_delete_block.sh"
  ui_divider thick
  echo ""
  cb_ids_print_delete_target_block "Block 블록" "$CEPH_IDS_SECTION_MARKER_BLOCK" \
    "${CEPH_IDS_FILE:-${IDS_FILE:-}}"

  _ceph_block_delete_includes_nvme_steps && nvme_enabled=1

  try_step "INT-CEPH-025" "RBD Snapshot 삭제" _ceph_delete_block_snapshot
  try_step "INT-CEPH-025" "RBD Image 삭제" _ceph_delete_block_rbd
  if [[ $nvme_enabled -eq 1 ]]; then
    try_step "INT-CEPH-025" "NVMe Subsystem 삭제" _ceph_delete_block_subsystem
    try_step "INT-CEPH-025" "NVMe-oF 서비스 삭제" _ceph_delete_block_nvmeof
  fi

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_BLOCK" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  if declare -F ceph_tc_report_finish >/dev/null 2>&1; then
    ceph_tc_report_finish
  fi
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call delete_block_resources"
fi
