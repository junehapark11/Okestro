#!/bin/bash
# Contrabass Nova 리소스 삭제
# ids.contrabass.env Nova 섹션 — try_step 삭제

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_CONFIG_DIR:-${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config}/ids/ids.contrabass.env"
CB_DELETE_TITLE_NOVA="Nova 리소스 삭제"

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
source "$CB_COMMON_DIR/cb_delete_verify.inc.sh"

CB_REPORT_DIR="${AU_RUNTIME_ROOT:-$(cd "$_ROOT/../.." && pwd)}/report/hooks/contrabass"
# shellcheck source=/dev/null
[[ -f "$CB_REPORT_DIR/cb_tc_report_hooks.sh" ]] && source "$CB_REPORT_DIR/cb_tc_report_hooks.sh"

# 삭제 PASS 결과 블록에 Name/ID 쌍 추가
_cb_nova_deleted_resource_line() {
  local _v1="${2:-}" _v2="${3:-}"
  local _l1="${4:-Name}"
  local _l2="${5:-ID}"
  [[ "$_v1" == "-" ]] && _v1=""
  if [[ -n "$_v1" && "$_v1" != "null" ]]; then
    cb_delete_result_pair "$_l1" "$_v1"
  fi
  if [[ -n "$_v2" && "$_v2" != "null" && "$_v2" != "${_v1:-}" ]]; then
    cb_delete_result_pair "$_l2" "$_v2"
  fi
}

# 배치 DELETE 접수 후 상세 GET 부재 확인, 성공 시 Nova ids 정리.
_cb_nova_delete_by_id() {
  local id="$1" name="${2:-}" skip_var="$3" del_url="$4" del_data="$5" get_url="$6"
  local max_sec="$7"
  shift 7
  local -a id_vars=("$@")
  if [[ -z "$id" || "$id" == "null" ]]; then
    cb_step_skip_missing_id_here "$skip_var"
    return 0
  fi
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "" "$name" "$id" "Name" "ID"; }
  if ! _cb_delete_batch_and_verify_by_id "$del_url" "$del_data" "$get_url" "$max_sec" "$name"; then
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 1
  fi
  cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_NOVA}" "${id_vars[@]}"
  return 0
}

# 마지막 DELETE 응답의 HTTP·returnCode 저장
_cb_nova_capture_delete_response_codes() {
  local resp="${1:-}" http="${2:-${SAFE_CURL_HTTP_CODE:-?}}"
  local code
  code=$(safe_jq '.returnCode // .status // empty' "$resp")
  [[ -z "$code" || "$code" == "null" ]] && code="$http"
  export _CB_NOVA_LAST_DELETE_HTTP="$http"
  export _CB_NOVA_LAST_DELETE_RC="$code"
}

# BATCH_ALL_INSTANCE_IDS(/NAMES) → _CB_NOVA_BATCH_IDS_COLLECTED · _CB_NOVA_BATCH_NAMES_COLLECTED
_cb_nova_batch_instance_ids_collect() {
  _CB_NOVA_BATCH_IDS_COLLECTED=()
  _CB_NOVA_BATCH_NAMES_COLLECTED=()
  local raw part
  raw="${BATCH_ALL_INSTANCE_IDS:-}"
  if [[ -n "$raw" && "$raw" != "null" ]]; then
    local IFS=,
    for part in $raw; do
      part="${part#"${part%%[![:space:]]*}"}"
      part="${part%"${part##*[![:space:]]}"}"
      [[ -z "$part" || "$part" == "null" ]] && continue
      _CB_NOVA_BATCH_IDS_COLLECTED+=("$part")
    done
  fi
  raw="${BATCH_ALL_INSTANCE_NAMES:-}"
  if [[ -n "$raw" && "$raw" != "null" ]]; then
    local IFS=,
    for part in $raw; do
      part="${part#"${part%%[![:space:]]*}"}"
      part="${part%"${part##*[![:space:]]}"}"
      [[ -z "$part" || "$part" == "null" ]] && continue
      _CB_NOVA_BATCH_NAMES_COLLECTED+=("$part")
    done
  fi
}

# ids 파일·셸에서 배치 인스턴스 ID·Name 제거
_cb_nova_ids_clear_batch_instance_exports() {
  local ids_file="${1:-$IDS_FILE}"
  cb_ids_remove_from_latest_section "$ids_file" "${CB_IDS_SECTION_MARKER_NOVA}" \
    BATCH_ALL_INSTANCE_IDS BATCH_ALL_INSTANCE_NAMES
  if declare -F cb_ids_flat_drop_exports >/dev/null 2>&1; then
    cb_ids_flat_drop_exports "$ids_file" BATCH_ALL_INSTANCE_IDS BATCH_ALL_INSTANCE_NAMES
  fi
  unset -v BATCH_ALL_INSTANCE_IDS BATCH_ALL_INSTANCE_NAMES 2>/dev/null || true
}

# 인스턴스 1대 삭제 (PASS 없음, 일괄 실패 시 폴백)
_cb_nova_delete_server_one_quiet() {
  local id="$1"
  local resp http code succ failc
  local data
  data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" -X DELETE "$DOMAIN/compute/servers" -d "$data"; then
    return 1
  fi
  http="${SAFE_CURL_HTTP_CODE:-?}"
  if [[ "$http" == "204" && -z "$resp" ]]; then
    _cb_nova_capture_delete_response_codes "" "$http"
    return 0
  fi
  if _cb_step_fail_from_batch_body_if_any "$http" "$resp"; then
    return 1
  fi
  code=$(safe_jq '.returnCode // .status // empty' "$resp")
  succ=$(safe_jq '.data.successCount // -1' "$resp")
  failc=$(safe_jq '.data.failedCount // -1' "$resp")
  succ=$((${succ:-0}))
  failc=$((${failc:-0}))
  if (( succ >= 1 && failc == 0 )); then
    _cb_nova_capture_delete_response_codes "$resp" "$http"
    return 0
  fi
  if [[ "$succ" -eq -1 && "$failc" -eq -1 ]] && cb_step_rc_ok "$code"; then
    _cb_nova_capture_delete_response_codes "$resp" "$http"
    return 0
  fi
  return 1
}

# 인스턴스 일괄 삭제 — successCount가 기대 건수와 일치할 때만 성공
_cb_nova_delete_servers_batch_checked() {
  local expected="$1"
  shift
  local -a ids=("$@")
  local instance_data resp http code succ failc
  if [[ -z "${PROJECT_ID:-}" || "$PROJECT_ID" == "null" ]]; then
    cb_step_fail_validate_here "PROJECT_ID 없음" "배치 인스턴스 삭제에 projectId 필요"
    return 1
  fi
  instance_data=$(printf '%s\n' "${ids[@]}" | $JQ_CMD -R . | $JQ_CMD -s --arg pid "$PROJECT_ID" \
    '{serverIds: ., migGpuServerIds: [], projectId: $pid}')
  if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" -X DELETE "$DOMAIN/compute/servers" \
    -d "$instance_data"; then
    _cb_step_http_curl_non2xx_fail "${SAFE_CURL_HTTP_CODE:-?}" "$resp"
    return 1
  fi
  http="${SAFE_CURL_HTTP_CODE:-?}"
  if [[ "$http" == "204" && -z "$resp" ]]; then
    _cb_nova_capture_delete_response_codes "" "$http"
    return 0
  fi
  if _cb_step_fail_from_batch_body_if_any "$http" "$resp"; then
    return 1
  fi
  code=$(safe_jq '.returnCode // .status // empty' "$resp")
  succ=$(safe_jq '.data.successCount // -1' "$resp")
  failc=$(safe_jq '.data.failedCount // -1' "$resp")
  succ=$((${succ:-0}))
  failc=$((${failc:-0}))
  if (( succ == expected && failc == 0 )); then
    _cb_nova_capture_delete_response_codes "$resp" "$http"
    return 0
  fi
  if [[ "$succ" -eq -1 && "$failc" -eq -1 ]] && cb_step_rc_ok "$code" && (( expected == 1 )); then
    _cb_nova_capture_delete_response_codes "$resp" "$http"
    return 0
  fi
  return 1
}

# 1. INT-CON-057 - 백업 스케줄 볼륨 스냅샷 삭제
del_nova_backup_volume_snapshot() {
  local id="${BACKUP_VOLUME_SNAPSHOT_ID:-}"
  local url="$DOMAIN/block-storage/volumes/snapshots"
  local data="{\"snapshotIds\":[\"$id\"]}"
  _cb_nova_delete_by_id "$id" "${BACKUP_VOLUME_SNAPSHOT_NAME:-}" "BACKUP_VOLUME_SNAPSHOT_ID" \
    "$url" "$data" "$DOMAIN/block-storage/volumes/snapshots/$id" \
    "${TIMEOUT_SNAP_ACTIVE:-600}" BACKUP_VOLUME_SNAPSHOT_ID BACKUP_VOLUME_SNAPSHOT_NAME
}

# 2. INT-CON-057 - 자동 생성 볼륨 스냅샷 삭제
del_nova_auto_volume_snapshot() {
  local id="${INSTANCE_VOLUME_SNAPSHOT_ID:-}"
  local url="$DOMAIN/block-storage/volumes/snapshots"
  local data="{\"snapshotIds\":[\"$id\"]}"
  _cb_nova_delete_by_id "$id" "${INSTANCE_VOLUME_SNAPSHOT_NAME:-}" "INSTANCE_VOLUME_SNAPSHOT_ID" \
    "$url" "$data" "$DOMAIN/block-storage/volumes/snapshots/$id" \
    "${TIMEOUT_SNAP_ACTIVE:-600}" \
    INSTANCE_VOLUME_SNAPSHOT_ID INSTANCE_VOLUME_SNAPSHOT_NAME \
    INSTANCE_VOLUME_SNAPSHOT_SOURCE_ID INSTANCE_VOLUME_SNAPSHOT_SOURCE_NAME
}

# 3. INT-CON-057 - 백업 스케줄 스냅샷 삭제
del_nova_backup_snapshot() {
  local id="${BACKUP_INSTANCE_SNAPSHOT_ID:-}"
  local url="$DOMAIN/compute/images"
  local data="{\"imageIds\":[\"$id\"]}"
  _cb_nova_delete_by_id "$id" "${BACKUP_INSTANCE_SNAPSHOT_NAME:-}" "BACKUP_INSTANCE_SNAPSHOT_ID" \
    "$url" "$data" "$DOMAIN/compute/images/$id" \
    "${CB_DELETE_VERIFY_MAX_SEC_ASYNC:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-300}}" \
    BACKUP_INSTANCE_SNAPSHOT_ID BACKUP_INSTANCE_SNAPSHOT_NAME
}

# 4. INT-CON-057 - 인스턴스 스냅샷(이미지) 삭제
del_nova_instance_snapshot_image() {
  local id="${SNAPSHOT_ID:-}"
  local url="$DOMAIN/compute/images"
  local data="{\"imageIds\":[\"$id\"]}"
  _cb_nova_delete_by_id "$id" "${INSTANCE_SNAPSHOT_NAME:-}" "SNAPSHOT_ID" \
    "$url" "$data" "$DOMAIN/compute/images/$id" \
    "${CB_DELETE_VERIFY_MAX_SEC_ASYNC:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-300}}" \
    SNAPSHOT_ID INSTANCE_SNAPSHOT_NAME
}

# 5. INT-CON-057 - 스냅샷 인스턴스 삭제
del_nova_snap_instance() {
  local id="${NOVA1_SNAP_INSTANCE_ID:-}"
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  _cb_nova_delete_by_id "$id" "${SNAP_INSTANCE_NAME:-}" "NOVA1_SNAP_INSTANCE_ID" \
    "$url" "$data" "$DOMAIN/compute/servers/$id" \
    "${CB_DELETE_VERIFY_MAX_SEC_ASYNC:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-300}}" \
    NOVA1_SNAP_INSTANCE_ID SNAP_INSTANCE_NAME
}

# 6. INT-CON-057 - Instance 1 삭제 (DHCP)
del_nova_instance1() {
  local id="${NOVA1_INSTANCE1_ID:-}"
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  _cb_nova_delete_by_id "$id" "${INSTANCE_NAME1:-}" "NOVA1_INSTANCE1_ID" \
    "$url" "$data" "$DOMAIN/compute/servers/$id" \
    "${CB_DELETE_VERIFY_MAX_SEC_ASYNC:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-300}}" \
    NOVA1_INSTANCE1_ID INSTANCE_NAME1 INSTANCE1_VOLUME_ID
}

# 7. INT-CON-057 - Instance 2 삭제 (STATIC)
del_nova_instance2() {
  local id="${NOVA1_INSTANCE2_ID:-}"
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  _cb_nova_delete_by_id "$id" "${INSTANCE_NAME2:-}" "NOVA1_INSTANCE2_ID" \
    "$url" "$data" "$DOMAIN/compute/servers/$id" \
    "${CB_DELETE_VERIFY_MAX_SEC_ASYNC:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-300}}" \
    NOVA1_INSTANCE2_ID INSTANCE_NAME2 INSTANCE2_VOLUME_ID
}

# 8. INT-CON-057 - Instance 3 삭제 (NONSTOP)
del_nova_instance3() {
  local id="${NOVA1_INSTANCE3_ID:-}"
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  _cb_nova_delete_by_id "$id" "${INSTANCE_NAME3:-}" "NOVA1_INSTANCE3_ID" \
    "$url" "$data" "$DOMAIN/compute/servers/$id" \
    "${CB_DELETE_VERIFY_MAX_SEC_ASYNC:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-300}}" \
    NOVA1_INSTANCE3_ID INSTANCE_NAME3
}

# 9. INT-CON-057 - 배치 그룹 인스턴스 삭제
del_nova_batch_instances() {
  export CB_NOVA_BATCH_INSTANCE_DELETE_DONE=0
  _cb_nova_batch_instance_ids_collect
  local -a batch_instance_ids_array=("${_CB_NOVA_BATCH_IDS_COLLECTED[@]}")

  if ((${#batch_instance_ids_array[@]} == 0)); then
    export CB_NOVA_BATCH_INSTANCE_DELETE_DONE=skip
    cb_step_skip_missing_id_here "BATCH_ALL_INSTANCE_IDS" \
      "삭제 생략" "Nova 배치 생성 미완료 또는 ids.contrabass.env에 BATCH_ALL_INSTANCE_IDS 없음"
    return 0
  fi

  local _cnt=${#batch_instance_ids_array[@]}
  local -a batch_instance_names_array=("${_CB_NOVA_BATCH_NAMES_COLLECTED[@]}")
  local _lw=20 id name _i
  echo "📄 조회 결과"
  printf '   %-*s : %s\n' "$_lw" "인스턴스 수" "$_cnt"
  echo "   Instances"
  for ((_i = 0; _i < _cnt; _i++)); do
    id="${batch_instance_ids_array[_i]}"
    name="${batch_instance_names_array[_i]:-}"
    if [[ -n "$name" && "$name" != "null" ]]; then
      printf '     - %s (%s)\n' "$name" "$id"
    else
      printf '     - %s\n' "$id"
    fi
  done
  echo ""

  local _batch_ok=0
  if _cb_nova_delete_servers_batch_checked "${#batch_instance_ids_array[@]}" "${batch_instance_ids_array[@]}"; then
    _batch_ok=1
  else
    echo "⚠️ 일괄 삭제 실패 또는 successCount 불일치 — 인스턴스별 삭제 시도" >&2
    local id _one_ok=0 _one_fail=0
    for id in "${batch_instance_ids_array[@]}"; do
      if _cb_nova_delete_server_one_quiet "$id"; then
        ((_one_ok++))
      else
        ((_one_fail++))
      fi
    done
    if ((_one_fail > 0)); then
      cb_step_fail_reason_here "배치 인스턴스 개별 삭제 실패" \
        "Success: ${_one_ok}/${#batch_instance_ids_array[@]}" "Failed: ${_one_fail}"
      return 1
    fi
    _batch_ok=1
  fi

  if ((_batch_ok == 0)); then
    return 1
  fi

  _CB_DELETE_LAST_HTTP="${_CB_NOVA_LAST_DELETE_HTTP:-?}"
  _CB_DELETE_LAST_RC="${_CB_NOVA_LAST_DELETE_RC:-?}"
  export _CB_DELETE_LAST_HTTP _CB_DELETE_LAST_RC
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  _CB_DELETE_RESULT_PAIRS=()
  _cb_delete_emit_delete_result_kv
  local ids_json
  ids_json=$(printf '%s\n' "${batch_instance_ids_array[@]}" | $JQ_CMD -R . | $JQ_CMD -s .)
  if ! cb_delete_wait_ids_deleted_by_detail \
      "$DOMAIN/compute/servers/%s" "$ids_json" \
      "${CB_DELETE_VERIFY_MAX_SEC_ASYNC:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-300}}" "" 1 \
      "배치 그룹 인스턴스"; then
    return 1
  fi
  unset _CB_LINE_ENDED_WITH_NEWLINE 2>/dev/null || true
  _cb_delete_emit_verify_pass "배치 그룹 인스턴스 제거 확인됨"
  _cb_nova_ids_clear_batch_instance_exports "$IDS_FILE"
  export CB_NOVA_BATCH_INSTANCE_DELETE_DONE=1
  return 0
}

# 10. INT-CON-057 - 배치 그룹 삭제
del_nova_server_group() {
  if [[ -z "${BATCH_GROUP_ID:-}" || "$BATCH_GROUP_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "BATCH_GROUP_ID"
    return 0
  fi
  # ids에 배치 인스턴스 ID가 있었는데 삭제 단계가 끝나지 않았으면 그룹만 지우지 않음 (VM 잔류 방지)
  if [[ "${_CB_NOVA_IDS_HAD_BATCH_INSTANCES:-0}" -eq 1 && "${CB_NOVA_BATCH_INSTANCE_DELETE_DONE:-0}" != "1" ]]; then
    cb_step_skip_here "Cause" "선행 삭제 미확인" "Action" "종속 리소스 삭제 생략" \
      "Note" "배치 그룹 인스턴스 삭제 미확인"
    return 0
  fi
  local url="$DOMAIN/compute/server-groups"
  local data="{\"serverGroupIds\":[\"$BATCH_GROUP_ID\"]}"
  _cb_nova_delete_by_id "$BATCH_GROUP_ID" "${BATCH_GROUP_NAME:-}" "BATCH_GROUP_ID" \
    "$url" "$data" "$DOMAIN/compute/server-groups/$BATCH_GROUP_ID" \
    "${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}" \
    BATCH_GROUP_ID BATCH_GROUP_NAME
}

# Nova 삭제 시나리오 진입점 — 가드·try_step·요약
delete_nova_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_nova_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_try_step.inc.sh"

  if ! cb_delete_guard_ids_section "$CB_DELETE_TITLE_NOVA" \
      "${CB_IDS_SECTION_MARKER_NOVA}" "Nova 생성을 먼저 실행하세요." "$IDS_FILE"; then
    cb_step_log_finish_on_abort
    return 0
  fi

  # 배치 인스턴스 ID 존재 여부 — 서버 그룹 삭제 선행 조건 판단용
  export _CB_NOVA_IDS_HAD_BATCH_INSTANCES=0
  if [[ -n "${BATCH_ALL_INSTANCE_IDS:-}" && "${BATCH_ALL_INSTANCE_IDS}" != "null" ]]; then
    _CB_NOVA_IDS_HAD_BATCH_INSTANCES=1
  fi
  export CB_NOVA_BATCH_INSTANCE_DELETE_DONE=0

  echo "▶ ${CB_BATCH_DELETE_RESOURCES:+[배치] }Nova 리소스 삭제 실행 중 — cb_delete_nova.sh"
  ui_divider thick
  echo ""
  cb_ids_print_delete_target_block "Nova 블록" "${CB_IDS_SECTION_MARKER_NOVA}" "$IDS_FILE"

  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin nova-delete || return $?
  fi

  try_step "INT-CON-057" "백업 스케줄 볼륨 스냅샷 삭제" del_nova_backup_volume_snapshot
  try_step "INT-CON-057" "인스턴스 스냅샷으로 자동 생성된 볼륨 스냅샷 삭제" del_nova_auto_volume_snapshot
  try_step "INT-CON-057" "백업 스케줄 스냅샷 삭제" del_nova_backup_snapshot
  try_step "INT-CON-057" "인스턴스 스냅샷(이미지) 삭제" del_nova_instance_snapshot_image
  try_step "INT-CON-057" "스냅샷 인스턴스 삭제" del_nova_snap_instance
  try_step "INT-CON-057" "인스턴스 1 삭제 (DHCP)" del_nova_instance1
  try_step "INT-CON-057" "인스턴스 2 삭제 (STATIC)" del_nova_instance2
  try_step "INT-CON-057" "인스턴스 3 삭제 (NONSTOP)" del_nova_instance3
  try_step "INT-CON-057" "배치 그룹 인스턴스들 삭제" del_nova_batch_instances
  try_step "INT-CON-057" "배치 그룹 삭제" del_nova_server_group

  cb_ids_cleanup_latest_section_if_empty "$IDS_FILE" "${CB_IDS_SECTION_MARKER_NOVA}"

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_NOVA" "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"

  if [[ $fail -eq 0 ]]; then
    return 0
  fi
  return 1
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_nova_resources
fi
