#!/bin/bash
# Contrabass Nova 리소스 삭제
# ids.contrabass.env Nova 섹션 — try_step 삭제

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config/ids/ids.contrabass.env"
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

CB_REPORT_DIR="$(cd "$_ROOT/../.." && pwd)/report/product-script/contrabass"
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

# 볼륨 ID로 Cinder 볼륨 이름 조회
_cb_nova_fetch_volume_name() {
  local vid="$1" resp="" name=""
  [[ -z "$vid" || "$vid" == "null" ]] && return 0
  cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$vid" || true
  name=$(safe_jq '.data.volume.name // empty' "$resp")
  [[ "$name" == "null" ]] && name=""
  printf '%s' "$name"
}

# 볼륨 스냅샷이 목록에서 사라질 때까지 폴링
wait_snapshot_gone() {
  local snap_id="$1" resp status confirm
  local max_sec interval max_attempts i _gone=0

  max_sec="${TIMEOUT_SNAP_ACTIVE:-600}"
  interval="$(_cb_poll_interval_sec)"
  max_attempts="$(_cb_timeout_to_poll_attempts "$max_sec" "$interval")"

  echo "⏳ 스냅샷 삭제 완료 확인 중... (최대 ${max_sec}초)"
  [[ -t 0 ]] && echo "   [Enter: 대기 중단 → 해당 단계 FAIL]"
  for ((i = 1; i <= max_attempts; i++)); do
    cb_step_poll_sleep_or_skip "$interval" || return 1
    resp=$(curl -s "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots" 2>/dev/null) || true
    status=$(echo "$resp" | $JQ_CMD -r ".data[]? | select(.id == \"$snap_id\") | .status" 2>/dev/null || echo "")
    [[ -z "$status" || "$status" == "null" ]] && \
      status=$(echo "$resp" | $JQ_CMD -r ".data.snapshots[]? | select(.id == \"$snap_id\") | .status" 2>/dev/null || echo "")

    if [[ "$status" == "available" ]]; then
      echo "   ✖ 스냅샷이 삭제되지 않음 (available)"
      echo ""
      return 1
    fi
    if [[ "$status" == "deleting" || "$status" == "error_deleting" ]]; then
      _gone=0
      continue
    fi
    if [[ -z "$status" || "$status" == "null" ]]; then
      ((_gone++))
      if [[ "$_gone" -ge 2 ]]; then
        sleep "$interval"
        resp=$(curl -s "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/snapshots" 2>/dev/null) || true
        confirm=$(echo "$resp" | $JQ_CMD -r ".data[]? | select(.id == \"$snap_id\") | .status" 2>/dev/null || echo "")
        [[ -z "$confirm" || "$confirm" == "null" ]] && \
          confirm=$(echo "$resp" | $JQ_CMD -r ".data.snapshots[]? | select(.id == \"$snap_id\") | .status" 2>/dev/null || echo "")
        if [[ -z "$confirm" || "$confirm" == "null" ]]; then
          echo "   ✔ 스냅샷 삭제 완료 확인"
          echo ""
          return 0
        fi
        if [[ "$confirm" == "available" ]]; then
          echo "   ✖ 스냅샷 DELETE 후 available 로 복귀 (삭제 실패)"
          echo ""
          return 1
        fi
        _gone=0
      fi
    fi
  done
  echo "   ✖ 스냅샷 삭제 완료 대기 시간 초과 (마지막 상태: ${status:-?})"
  echo ""
  return 1
}

# 배치 삭제 성공 후 스냅샷 정착 대기(TIMEOUT_DELETE_SETTLE) 추가
_cb_delete_batch_delete_snapshot_extra_wait() {
  if _cb_delete_batch_delete "$1" "$2"; then
    sleep "${TIMEOUT_DELETE_SETTLE:-5}"
    return 0
  fi
  return 1
}

# 1. INT-CON-057 - Instance 1 삭제 (DHCP)
del_nova_instance1() {
  local id="${NOVA1_INSTANCE1_ID:-}"
  if [[ -z "$id" || "$id" == "null" ]]; then
    cb_step_skip_missing_id_here "NOVA1_INSTANCE1_ID"
    return 0
  fi
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "" "${INSTANCE_NAME1:-}" "$id" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_NOVA}" NOVA1_INSTANCE1_ID INSTANCE_NAME1 INSTANCE1_VOLUME_ID
    echo -n "⏳ 인스턴스 삭제 대기 중..."
    sleep "${TIMEOUT_DELETE_SETTLE_VM:-10}"
    echo " (${TIMEOUT_DELETE_SETTLE_VM:-10}초 대기 완료)"
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 2. INT-CON-057 - Instance 2 삭제 (STATIC)
del_nova_instance2() {
  local id="${NOVA1_INSTANCE2_ID:-}"
  if [[ -z "$id" || "$id" == "null" ]]; then
    cb_step_skip_missing_id_here "NOVA1_INSTANCE2_ID"
    return 0
  fi
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "" "${INSTANCE_NAME2:-}" "$id" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_NOVA}" NOVA1_INSTANCE2_ID INSTANCE_NAME2 INSTANCE2_VOLUME_ID
    echo -n "⏳ 인스턴스 삭제 대기 중..."
    sleep "${TIMEOUT_DELETE_SETTLE_VM:-10}"
    echo " (${TIMEOUT_DELETE_SETTLE_VM:-10}초 대기 완료)"
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 3. INT-CON-057 - Instance 3 삭제 (NONSTOP)
del_nova_instance3() {
  local id="${NOVA1_INSTANCE3_ID:-}"
  if [[ -z "$id" || "$id" == "null" ]]; then
    cb_step_skip_missing_id_here "NOVA1_INSTANCE3_ID"
    return 0
  fi
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "" "${INSTANCE_NAME3:-}" "$id" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_NOVA}" NOVA1_INSTANCE3_ID INSTANCE_NAME3
    echo -n "⏳ 인스턴스 삭제 대기 중..."
    sleep "${TIMEOUT_DELETE_SETTLE_VM:-10}"
    echo " (${TIMEOUT_DELETE_SETTLE_VM:-10}초 대기 완료)"
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 4. INT-CON-057 - 스냅샷 인스턴스 삭제
del_nova_snap_instance() {
  local id="${NOVA1_SNAP_INSTANCE_ID:-}"
  if [[ -z "$id" || "$id" == "null" ]]; then
    cb_step_skip_missing_id_here "NOVA1_SNAP_INSTANCE_ID"
    return 0
  fi
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "" "${SNAP_INSTANCE_NAME:-}" "$id" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_NOVA}" NOVA1_SNAP_INSTANCE_ID SNAP_INSTANCE_NAME
    echo -n "⏳ 인스턴스 삭제 대기 중..."
    sleep "${TIMEOUT_DELETE_SETTLE_VM:-10}"
    echo " (${TIMEOUT_DELETE_SETTLE_VM:-10}초 대기 완료)"
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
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

# BATCH_ALL_INSTANCE_IDS → 배열 _CB_NOVA_BATCH_IDS_COLLECTED
_cb_nova_batch_instance_ids_collect() {
  _CB_NOVA_BATCH_IDS_COLLECTED=()
  local raw="${BATCH_ALL_INSTANCE_IDS:-}" part
  if [[ -n "$raw" && "$raw" != "null" ]]; then
    local IFS=,
    for part in $raw; do
      part="${part#"${part%%[![:space:]]*}"}"
      part="${part%"${part##*[![:space:]]}"}"
      [[ -z "$part" || "$part" == "null" ]] && continue
      _CB_NOVA_BATCH_IDS_COLLECTED+=("$part")
    done
  fi
}

# ids 파일·셸에서 BATCH_ALL_INSTANCE_IDS 제거
_cb_nova_ids_clear_batch_instance_exports() {
  local ids_file="${1:-$IDS_FILE}"
  cb_ids_remove_from_latest_section "$ids_file" "${CB_IDS_SECTION_MARKER_NOVA}" \
    BATCH_ALL_INSTANCE_IDS
  if declare -F cb_ids_flat_drop_exports >/dev/null 2>&1; then
    cb_ids_flat_drop_exports "$ids_file" BATCH_ALL_INSTANCE_IDS
  fi
  unset -v BATCH_ALL_INSTANCE_IDS 2>/dev/null || true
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

# 5. INT-CON-057 - 배치 그룹 인스턴스 삭제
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
  local _lw=20 id
  echo "📄 조회 결과"
  printf '   %-*s : %s\n' "$_lw" "인스턴스 수" "$_cnt"
  echo "   Instance IDs"
  for id in "${batch_instance_ids_array[@]}"; do
    printf '     - %s\n' "$id"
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
        "성공: ${_one_ok}/${#batch_instance_ids_array[@]}" "실패: ${_one_fail}"
      return 1
    fi
    _batch_ok=1
  fi

  if ((_batch_ok == 0)); then
    return 1
  fi

  _cb_delete_invoke_resource_line_then_pass_and_wait \
    "HTTP: ${_CB_NOVA_LAST_DELETE_HTTP:-?}" \
    "returnCode: ${_CB_NOVA_LAST_DELETE_RC:-?}"
  _cb_nova_ids_clear_batch_instance_exports "$IDS_FILE"
  export CB_NOVA_BATCH_INSTANCE_DELETE_DONE=1
  echo -n "⏳ 인스턴스 삭제 대기 중..."
  sleep "${TIMEOUT_DELETE_SETTLE_VM:-10}"
  echo " (${TIMEOUT_DELETE_SETTLE_VM:-10}초 대기 완료)"
  return 0
}

# 6. INT-CON-057 - 인스턴스 스냅샷(이미지) 삭제
del_nova_instance_snapshot_image() {
  local id="${SNAPSHOT_ID:-}"
  if [[ -z "$id" || "$id" == "null" ]]; then
    cb_step_skip_missing_id_here "SNAPSHOT_ID"
    return 0
  fi
  local url="$DOMAIN/compute/images"
  local data="{\"imageIds\":[\"$id\"]}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "" "${INSTANCE_SNAPSHOT_NAME:-}" "$id" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_NOVA}" SNAPSHOT_ID INSTANCE_SNAPSHOT_NAME
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 7. INT-CON-057 - 백업 스케줄 스냅샷 삭제
del_nova_backup_snapshot() {
  if [[ -z "${BACKUP_INSTANCE_SNAPSHOT_ID:-}" || "$BACKUP_INSTANCE_SNAPSHOT_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "BACKUP_INSTANCE_SNAPSHOT_ID"
    return 0
  fi
  local url="$DOMAIN/compute/images"
  local data="{\"imageIds\":[\"$BACKUP_INSTANCE_SNAPSHOT_ID\"]}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "" "${BACKUP_INSTANCE_SNAPSHOT_NAME:-}" "$BACKUP_INSTANCE_SNAPSHOT_ID" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_NOVA}" BACKUP_INSTANCE_SNAPSHOT_ID BACKUP_INSTANCE_SNAPSHOT_NAME
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 8. INT-CON-057 - 백업 스케줄 볼륨 스냅샷 삭제
del_nova_backup_volume_snapshot() {
  if [[ -z "${BACKUP_VOLUME_SNAPSHOT_ID:-}" || "$BACKUP_VOLUME_SNAPSHOT_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "BACKUP_VOLUME_SNAPSHOT_ID"
    return 0
  fi
  local url="$DOMAIN/block-storage/volumes/snapshots"
  local data="{\"snapshotIds\":[\"$BACKUP_VOLUME_SNAPSHOT_ID\"]}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_nova_deleted_resource_line "" "${BACKUP_VOLUME_SNAPSHOT_NAME:-}" "$BACKUP_VOLUME_SNAPSHOT_ID" "Name" "ID"
  }
  if _cb_delete_batch_delete_snapshot_extra_wait "$url" "$data"; then
    wait_snapshot_gone "$BACKUP_VOLUME_SNAPSHOT_ID" || return 1
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_NOVA}" BACKUP_VOLUME_SNAPSHOT_ID BACKUP_VOLUME_SNAPSHOT_NAME
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 9. INT-CON-057 - 자동 생성 볼륨 스냅샷 삭제
del_nova_auto_volume_snapshot() {
  if [[ -z "${INSTANCE_VOLUME_SNAPSHOT_ID:-}" || "$INSTANCE_VOLUME_SNAPSHOT_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "INSTANCE_VOLUME_SNAPSHOT_ID"
    return 0
  fi
  local url="$DOMAIN/block-storage/volumes/snapshots"
  local data="{\"snapshotIds\":[\"$INSTANCE_VOLUME_SNAPSHOT_ID\"]}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_nova_deleted_resource_line "" "${INSTANCE_VOLUME_SNAPSHOT_NAME:-}" "$INSTANCE_VOLUME_SNAPSHOT_ID" "Name" "ID"
  }
  if _cb_delete_batch_delete_snapshot_extra_wait "$url" "$data"; then
    wait_snapshot_gone "$INSTANCE_VOLUME_SNAPSHOT_ID" || return 1
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_NOVA}" INSTANCE_VOLUME_SNAPSHOT_ID INSTANCE_VOLUME_SNAPSHOT_NAME
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 10. INT-CON-057 - 인스턴스 스냅샷 원본 볼륨 삭제
del_nova_snapshot_source_volume() {
  local vid="${INSTANCE_VOLUME_SNAPSHOT_SOURCE_ID:-}"
  local vname="${INSTANCE_VOLUME_SNAPSHOT_SOURCE_NAME:-${INSTANCE_NAME1:-}}"
  local fetched=""
  if [[ -z "$vid" || "$vid" == "null" ]]; then
    cb_step_skip_missing_id_here "INSTANCE_VOLUME_SNAPSHOT_SOURCE_ID"
    return 0
  fi
  # 포털에서 찾기 쉽도록 Cinder 볼륨 실제 Name 우선
  fetched=$(_cb_nova_fetch_volume_name "$vid")
  [[ -n "$fetched" ]] && vname="$fetched"
  if ! cb_step_wait_volume_for_delete "$vid" "${CB_IDS_SECTION_MARKER_NOVA}" "$vname" \
      INSTANCE_VOLUME_SNAPSHOT_SOURCE_ID INSTANCE_VOLUME_SNAPSHOT_SOURCE_NAME; then
    return 1
  fi
  [[ "${CB_TRY_STEP_IS_SKIP:-}" == "1" ]] && return 0
  local url="$DOMAIN/block-storage/volumes"
  local data="{\"volumeIds\":[\"$vid\"]}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_nova_deleted_resource_line "" "${vname:-}" "$vid" "Name" "ID"
  }
  if _cb_delete_batch_delete "$url" "$data"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_NOVA}" INSTANCE_VOLUME_SNAPSHOT_SOURCE_ID INSTANCE_VOLUME_SNAPSHOT_SOURCE_NAME
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 12. INT-CON-057 - 배치 그룹 삭제
del_nova_server_group() {
  if [[ -z "${BATCH_GROUP_ID:-}" || "$BATCH_GROUP_ID" == "null" ]]; then
    cb_step_skip_missing_id_here "BATCH_GROUP_ID"
    return 0
  fi
  # ids에 배치 인스턴스 ID가 있었는데 삭제 단계가 끝나지 않았으면 그룹만 지우지 않음 (VM 잔류 방지)
  if [[ "${_CB_NOVA_IDS_HAD_BATCH_INSTANCES:-0}" -eq 1 && "${CB_NOVA_BATCH_INSTANCE_DELETE_DONE:-0}" != "1" ]]; then
    cb_step_fail_validate_here \
      "배치 인스턴스 삭제 미완료로 server-group 삭제 중단" \
      "BATCH_GROUP_ID" "${BATCH_GROUP_ID}" \
      "Instance delete" "${CB_NOVA_BATCH_INSTANCE_DELETE_DONE:-?}" \
      "→ ids.contrabass.env의 BATCH_ALL_INSTANCE_IDS 확인 후 배치 인스턴스 삭제 재실행"
    return 1
  fi
  local url="$DOMAIN/compute/server-groups"
  local data="{\"serverGroupIds\":[\"$BATCH_GROUP_ID\"]}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "" "${BATCH_GROUP_NAME:-}" "$BATCH_GROUP_ID" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_NOVA}" BATCH_GROUP_ID BATCH_GROUP_NAME
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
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

  try_step "INT-CON-057" "인스턴스 1 삭제 (DHCP)" del_nova_instance1
  try_step "INT-CON-057" "인스턴스 2 삭제 (STATIC)" del_nova_instance2
  try_step "INT-CON-057" "인스턴스 3 삭제 (NONSTOP)" del_nova_instance3
  try_step "INT-CON-057" "스냅샷 인스턴스 삭제" del_nova_snap_instance
  try_step "INT-CON-057" "배치 그룹 인스턴스들 삭제" del_nova_batch_instances
  try_step "INT-CON-057" "인스턴스 스냅샷(이미지) 삭제" del_nova_instance_snapshot_image
  try_step "INT-CON-057" "백업 스케줄 스냅샷 삭제" del_nova_backup_snapshot
  try_step "INT-CON-057" "백업 스케줄 볼륨 스냅샷 삭제" del_nova_backup_volume_snapshot
  try_step "INT-CON-057" "인스턴스 스냅샷으로 자동 생성된 볼륨 스냅샷 삭제" del_nova_auto_volume_snapshot
  try_step "INT-CON-057" "인스턴스 스냅샷 원본 볼륨 삭제" del_nova_snapshot_source_volume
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
