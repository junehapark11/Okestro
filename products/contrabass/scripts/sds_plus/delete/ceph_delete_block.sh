#!/bin/bash
# CEPH (SDS+) Block 삭제 — Snapshot → Image → Subsystem → NVMe-oF
# DELETE 후 목록 absent 폴링으로 PASS/FAIL 판정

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

# TC 리포트 훅 (report/product-script/ceph) — 미존재 시 조용히 생략
CEPH_REPORT_DIR="${CEPH_REPORT_DIR:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/report/product-script/ceph}"
# shellcheck source=/dev/null
[[ -f "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh" ]] && source "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh"

# shellcheck source=/dev/null
source "$CEPH_SCRIPT_ROOT/core/ceph_block_lib.sh"

CEPH_DELETE_TITLE_BLOCK="${CEPH_DELETE_TITLE_BLOCK:-Block 리소스 삭제}"

# ids·메타데이터에서 NVMe-oF serviceName 복구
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

# 스크립트가 생성한 NVMe-oF만 삭제 대상
_ceph_delete_block_should_delete_nvmeof() {
  [[ "${BLOCK_NVME_REUSED:-}" == "1" ]] && return 1
  [[ "${BLOCK_NVME_OWNS_SERVICE:-}" == "1" ]] && return 0
  return 1
}

# try_step title에서 poll용 resource_title 추출
_ceph_delete_block_resource_title() {
  local t="${CB_TRY_STEP_TITLE:-리소스}"
  echo "${t%" 삭제"}"
}

# CB_DELETE_TREAT_NOT_FOUND_AS_SKIP 복원
_ceph_delete_block_nf_restore() {
  local prev="${1:-}"
  [[ -n "$prev" ]] && export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP="$prev" \
    || unset CB_DELETE_TREAT_NOT_FOUND_AS_SKIP
}

# DELETE API — 0=폴링 진행 1=FAIL 2=SKIP(ids 정리)
_ceph_delete_block_invoke_delete() {
  local url="$1" ids_clear_fn="$2" soft_fail="${3:-0}"
  local resp rc msg http _nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"

  export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP=1

  if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" -X DELETE "$url"; then
    if _cb_delete_skip_if_resource_not_found "${SAFE_CURL_HTTP_CODE:-?}" "$resp"; then
      _ceph_delete_block_nf_restore "$_nf_prev"
      "$ids_clear_fn"
      return 2
    fi
    _ceph_delete_block_nf_restore "$_nf_prev"
    cb_step_fail_after_safe_curl "$resp"
    return 1
  fi

  http="${SAFE_CURL_HTTP_CODE:-?}"
  if _cb_step_response_is_resource_not_found "$http" "$resp" \
    && _cb_delete_skip_if_resource_not_found "$http" "$resp"; then
    _ceph_delete_block_nf_restore "$_nf_prev"
    "$ids_clear_fn"
    return 2
  fi

  rc=$(safe_jq '.returnCode // .status // empty' "$resp")
  msg=$(safe_jq '.returnMessage // .message // empty' "$resp")

  if [[ "$soft_fail" == "1" ]]; then
    if [[ ! "$http" =~ ^(200|204)$ ]] && ! cb_step_rc_ok "$rc" && [[ "$msg" != "COMMON_OK" ]]; then
      _ceph_delete_block_nf_restore "$_nf_prev"
      echo "⚠️ Subsystem 삭제 실패 — ids에서 NQN 제거 (콘솔 수동 삭제 필요할 수 있음)"
      "$ids_clear_fn"
      cb_step_skip_here \
        "HTTP" "$http" "returnCode" "${rc:-?}" \
        "Note" "API 삭제 실패 — NQN ids 정리 완료"
      return 2
    fi
  elif [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc" && [[ "$msg" != "COMMON_OK" ]]; then
    _ceph_delete_block_nf_restore "$_nf_prev"
    cb_step_fail_return_code "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "$http" "$rc" "$msg"
    return 1
  fi
  [[ -z "$rc" ]] && rc=200

  _ceph_delete_block_nf_restore "$_nf_prev"
  _CB_DEL_HTTP="$http"
  _CB_DEL_RC="$rc"
  return 0
}

# 📄 삭제 결과 KV 블록 출력
_ceph_delete_block_emit_delete_result() {
  local -i _w="${CB_STEP_DELETE_LABEL_WIDTH:-${CB_STEP_RESULT_LABEL_WIDTH:-20}}"
  _cb_step_emit_kv_block "${CB_STEP_DELETE_RESULT_BLOCK_TITLE:-📄 삭제 결과}" \
    "$_w" "HTTP" "$_CB_DEL_HTTP" "returnCode" "$_CB_DEL_RC" "$@"
}

# CEPH_DELETE_VERIFY_* env 저장
_ceph_delete_block_verify_env_save() {
  _CB_DEL_SAVED_VERIFY_MAX="${CEPH_DELETE_VERIFY_MAX-}"
  _CB_DEL_HAD_VERIFY_MAX="${CEPH_DELETE_VERIFY_MAX+x}"
  _CB_DEL_SAVED_VERIFY_IV="${CEPH_DELETE_VERIFY_INTERVAL_SEC-}"
  _CB_DEL_HAD_VERIFY_IV="${CEPH_DELETE_VERIFY_INTERVAL_SEC+x}"
}

# CEPH_DELETE_VERIFY_* env 복원
_ceph_delete_block_verify_env_restore() {
  [[ "${_CB_DEL_HAD_VERIFY_MAX:-}" == x ]] && export CEPH_DELETE_VERIFY_MAX="$_CB_DEL_SAVED_VERIFY_MAX" \
    || unset CEPH_DELETE_VERIFY_MAX
  [[ "${_CB_DEL_HAD_VERIFY_IV:-}" == x ]] && export CEPH_DELETE_VERIFY_INTERVAL_SEC="$_CB_DEL_SAVED_VERIFY_IV" \
    || unset CEPH_DELETE_VERIFY_INTERVAL_SEC
}

# 목록 absent 폴링 (실패 시 1)
_ceph_delete_block_poll_absent() {
  local title="$1" name="$2" list_url="$3" check_fn="$4" max="$5" interval="$6"

  _ceph_delete_block_verify_env_save
  export CEPH_DELETE_VERIFY_MAX="$max"
  export CEPH_DELETE_VERIFY_INTERVAL_SEC="$interval"
  if ! ceph_step_poll_delete_list_verify "$title" "$name" "$list_url" "$check_fn"; then
    _ceph_delete_block_verify_env_restore
    return 1
  fi
  _ceph_delete_block_verify_env_restore
  return 0
}

# DELETE → 결과 → poll → 확인 결과 → ids clear
_ceph_delete_block_delete_and_verify() {
  local url="$1" ids_clear_fn="$2" verify_name="$3" list_url="$4" check_fn="$5"
  local verify_max="$6" verify_iv="$7" soft_fail="${8:-0}"
  local resource_title verify_msg

  local del_rc

  verify_msg="${_CEPH_BLOCK_DELETE_VERIFY_RESULT:-목록에서 제거 확인됨}"
  resource_title=$(_ceph_delete_block_resource_title)
  _ceph_delete_block_invoke_delete "$url" "$ids_clear_fn" "$soft_fail"
  del_rc=$?
  case "$del_rc" in
    1) return 1 ;;
    2) return 0 ;;
  esac
  shift 8
  _ceph_delete_block_emit_delete_result "$@"
  if ! _ceph_delete_block_poll_absent "$resource_title" "$verify_name" "$list_url" "$check_fn" \
      "$verify_max" "$verify_iv"; then
    return 1
  fi
  ceph_step_emit_list_verify_pass "$verify_msg"
  "$ids_clear_fn"
  return 0
}

# BLOCK_SNAPSHOT_NAME ids·env 정리
_ceph_delete_block_snapshot_ids_clear() {
  ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" BLOCK_SNAPSHOT_NAME
  BLOCK_SNAPSHOT_NAME=""
}

# RBD Image·Snapshot ids·env 정리
_ceph_delete_block_rbd_ids_clear() {
  ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" \
    BLOCK_IMAGE_NAME BLOCK_IMAGE_POOL BLOCK_SNAPSHOT_NAME
  BLOCK_IMAGE_NAME="" BLOCK_IMAGE_POOL="" BLOCK_SNAPSHOT_NAME=""
}

# BLOCK_NVME_NQN ids·env 정리 (reuse 시 NVMe 메타 포함)
_ceph_delete_block_subsystem_ids_clear() {
  ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" BLOCK_NVME_NQN
  BLOCK_NVME_NQN=""
  if [[ "${BLOCK_NVME_REUSED:-}" == "1" ]]; then
    ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" \
      BLOCK_NVME_POOL BLOCK_NVME_GROUP BLOCK_NVME_GW_GROUP BLOCK_NVME_REUSED
    BLOCK_NVME_POOL="" BLOCK_NVME_GROUP="" BLOCK_NVME_GW_GROUP="" BLOCK_NVME_REUSED=""
  fi
}

# NVMe-oF 관련 ids·env 일괄 정리
_ceph_delete_block_nvmeof_ids_clear() {
  local -a _vars=(
    BLOCK_NVME_SERVICE_NAME BLOCK_NVME_POOL BLOCK_NVME_GROUP
    BLOCK_NVME_GW_GROUP BLOCK_NVME_OWNS_SERVICE BLOCK_NVME_REUSED
  )
  local v
  ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" "${_vars[@]}"
  for v in "${_vars[@]}"; do printf -v "$v" ''; done
}

# INT-CEPH-025 RBD Snapshot DELETE + tab absent 확인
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

  _CEPH_BLOCK_DELETE_VERIFY_RESULT="목록에서 Snapshot 제거 확인됨"
  _ceph_delete_block_delete_and_verify \
    "$url" _ceph_delete_block_snapshot_ids_clear "$snap" \
    "$DOMAIN/rbd/image/tab/image/${pool}/${name}?provider=$PROVIDER_ID" \
    _ceph_block_snapshot_in_image_tab_response \
    "${CEPH_BLOCK_SNAPSHOT_DELETE_VERIFY_MAX:-${CEPH_DELETE_VERIFY_MAX:-6}}" \
    "${CEPH_BLOCK_SNAPSHOT_DELETE_VERIFY_INTERVAL_SEC:-${CEPH_DELETE_VERIFY_INTERVAL_SEC:-5}}" \
    0 "Name" "${pool}/${name}@${snap}"
  local rc=$?
  unset _CEPH_BLOCK_DELETE_VERIFY_RESULT
  return $rc
}

# INT-CEPH-025 RBD Image DELETE + 목록 absent 확인
_ceph_delete_block_rbd() {
  local name pool url search_enc list_url
  local _saved_image_pool _had_image_pool

  name="${BLOCK_IMAGE_NAME:-}"
  pool="${BLOCK_IMAGE_POOL:-images}"
  [[ -z "$name" || "$name" == "null" ]] && {
    cb_step_skip_missing_id_here "BLOCK_IMAGE_NAME"
    return 0
  }

  url="$DOMAIN/rbd/image/${pool}/${name}?provider=$PROVIDER_ID"
  search_enc=$(printf '%s' "$name" | "$JQ_CMD" -sRr @uri 2>/dev/null) || search_enc="$name"
  list_url="$DOMAIN/rbd/image/tab/image?offset=0&limit=5&search=${search_enc}&provider=$PROVIDER_ID"

  _saved_image_pool="${CEPH_BLOCK_VERIFY_IMAGE_POOL-}"
  _had_image_pool="${CEPH_BLOCK_VERIFY_IMAGE_POOL+x}"
  export CEPH_BLOCK_VERIFY_IMAGE_POOL="$pool"

  _CEPH_BLOCK_DELETE_VERIFY_RESULT="목록에서 Image 제거 확인됨"
  if ! _ceph_delete_block_delete_and_verify \
      "$url" _ceph_delete_block_rbd_ids_clear "$name" "$list_url" \
      _ceph_block_image_in_list_response \
      "${CEPH_BLOCK_IMAGE_DELETE_VERIFY_MAX:-${CEPH_DELETE_VERIFY_MAX:-6}}" \
      "${CEPH_BLOCK_IMAGE_DELETE_VERIFY_INTERVAL_SEC:-${CEPH_DELETE_VERIFY_INTERVAL_SEC:-5}}" \
      0 "Name" "${pool}/${name}"; then
    unset _CEPH_BLOCK_DELETE_VERIFY_RESULT
    [[ "${_had_image_pool}" == x ]] && export CEPH_BLOCK_VERIFY_IMAGE_POOL="$_saved_image_pool" \
      || unset CEPH_BLOCK_VERIFY_IMAGE_POOL
    return 1
  fi
  unset _CEPH_BLOCK_DELETE_VERIFY_RESULT

  [[ "${_had_image_pool}" == x ]] && export CEPH_BLOCK_VERIFY_IMAGE_POOL="$_saved_image_pool" \
    || unset CEPH_BLOCK_VERIFY_IMAGE_POOL
  return 0
}

# INT-CEPH-025 NVMe Subsystem DELETE + 목록 absent 확인 (API 실패 시 soft SKIP)
_ceph_delete_block_subsystem() {
  local nqn nqn_enc gw url list_url

  nqn="${BLOCK_NVME_NQN:-}"
  if [[ -z "$nqn" ]]; then
    cb_step_skip_here "Cause" "BLOCK_NVME_NQN 없음" "Action" "Subsystem 삭제 생략"
    return 0
  fi

  nqn_enc=$(printf '%s' "$nqn" | sed 's/:/%3A/g; s/;/%3B/g')
  gw="${BLOCK_NVME_GW_GROUP:-default}"
  url="$DOMAIN/rbd/nvme/subsystem/${nqn_enc}?gatewayGroup=${gw}"
  list_url=$(_ceph_block_subsystem_list_url "$gw")

  _CEPH_BLOCK_DELETE_VERIFY_RESULT="목록에서 Subsystem 제거 확인됨"
  _ceph_delete_block_delete_and_verify \
    "$url" _ceph_delete_block_subsystem_ids_clear "$nqn" "$list_url" \
    _ceph_block_nvme_subsystem_in_list_response \
    "${CEPH_BLOCK_SUBSYSTEM_DELETE_VERIFY_MAX:-${CEPH_DELETE_VERIFY_MAX:-12}}" \
    "${CEPH_BLOCK_SUBSYSTEM_DELETE_VERIFY_INTERVAL_SEC:-${CEPH_DELETE_VERIFY_INTERVAL_SEC:-5}}" \
    1 "Name" "$nqn" "gwGroup" "$gw"
  local rc=$?
  unset _CEPH_BLOCK_DELETE_VERIFY_RESULT
  return $rc
}

# INT-CEPH-025 NVMe-oF DELETE + cluster/service absent 확인
_ceph_delete_block_nvmeof() {
  local svc_name src url resource_title

  if ! _ceph_delete_block_should_delete_nvmeof; then
    cb_step_skip_here \
      "Cause" "삭제 대상 NVMe-oF 없음" \
      "Note" "서비스 재사용 또는 저장된 ID가 없어 삭제 대상이 없음"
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

  local del_rc

  url="$DOMAIN/cluster/service/${svc_name}?provider=$PROVIDER_ID"
  resource_title=$(_ceph_delete_block_resource_title)

  _ceph_delete_block_invoke_delete "$url" _ceph_delete_block_nvmeof_ids_clear 0
  del_rc=$?
  case "$del_rc" in
    1) return 1 ;;
    2) return 0 ;;
  esac

  if [[ "$src" != "ids" ]]; then
    _ceph_delete_block_emit_delete_result "Name" "$svc_name" "Note" "$src"
  else
    _ceph_delete_block_emit_delete_result "Name" "$svc_name"
  fi

  if ! _ceph_delete_block_poll_absent "$resource_title" "$svc_name" \
      "$DOMAIN/cluster/service?provider=$PROVIDER_ID" ceph_json_service_name_in_list_response \
      "${CEPH_BLOCK_NVMEOF_DELETE_VERIFY_MAX:-${CEPH_DELETE_VERIFY_MAX:-36}}" \
      "${CEPH_BLOCK_NVMEOF_DELETE_VERIFY_INTERVAL_SEC:-${CEPH_DELETE_VERIFY_INTERVAL_SEC:-5}}"; then
    return 1
  fi

  ceph_step_emit_list_verify_pass "목록에서 서비스 제거 확인됨"
  _ceph_delete_block_nvmeof_ids_clear
  return 0
}

# Block 삭제 시나리오 진입점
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

  # Block ids 섹션 없으면 중단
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

  # Snapshot → Image → (NVMe) Subsystem → NVMe-oF
  try_step "INT-CEPH-025" "RBD Snapshot 삭제" _ceph_delete_block_snapshot
  try_step "INT-CEPH-025" "RBD Image 삭제" _ceph_delete_block_rbd
  if [[ $nvme_enabled -eq 1 ]]; then
    try_step "INT-CEPH-025" "NVMe Subsystem 삭제" _ceph_delete_block_subsystem
    try_step "INT-CEPH-025" "NVMe-oF 서비스 삭제" _ceph_delete_block_nvmeof
  fi

  if declare -F ceph_tc_report_finish >/dev/null 2>&1; then
    ceph_tc_report_finish
  fi
  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_BLOCK" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call delete_block_resources"
fi
