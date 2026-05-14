#!/bin/bash
# Contrabass Nova 리소스 삭제 — ids.contrabass.env · try_step · _cb_delete_batch_delete

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.contrabass.env"
CB_DELETE_TITLE_NOVA="Nova 리소스 삭제"

if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$SCRIPT_DIR/cb_create_common.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_step_report.inc.sh"

# ids.contrabass.env: 변수마다 *파일에서 마지막에 나온* export 한 줄만 제거(cb_delete_preconditions.sh 와 동일).
_cb_ids_tac_file() {
  if command -v tac >/dev/null 2>&1; then
    tac "$1"
  else
    awk '{a[NR]=$0} END{for(i=NR;i>=1;i--) print a[i]}' "$1"
  fi
}

_cb_ids_tac_stdin() {
  if command -v tac >/dev/null 2>&1; then
    tac
  else
    awk '{a[NR]=$0} END{for(i=NR;i>=1;i--) print a[i]}'
  fi
}

_cb_ids_remove_last_exports_for_vars() {
  local ids_file="${1:-}"
  shift
  [[ -n "$ids_file" && -f "$ids_file" ]] || return 0
  [[ $# -gt 0 ]] || return 0
  local _tmp
  local -a _vnames=("$@")
  _tmp="$(mktemp "${ids_file}.cb_nova_rmlast.XXXXXX" 2>/dev/null)" || _tmp="${ids_file}.cb_nova_rmlast.$$"
  _cb_ids_tac_file "$ids_file" | awk -v vargs="$*" '
    BEGIN {
      n = split(vargs, va, /[[:space:]]+/)
      for (i = 1; i <= n; i++) {
        if (length(va[i]) > 0) need[va[i]] = 1
      }
    }
    {
      matched = 0
      for (i = 1; i <= n; i++) {
        v = va[i]
        if (length(v) < 1) continue
        if (need[v] != 1) continue
        if (index($0, "export " v "=") == 1) {
          need[v] = 0
          matched = 1
          break
        }
      }
      if (!matched) print
    }
  ' | _cb_ids_tac_stdin > "$_tmp"
  mv -f "$_tmp" "$ids_file"
  for _v in "${_vnames[@]}"; do
    unset -v "$_v" 2>/dev/null || true
  done
}

# 삭제 API 성공 시 PASS 직전에 출력(🗑️). $4·$5 = 첫·둘째 필드 라벨(생략 시 이름 / ID).
_cb_nova_deleted_resource_line() {
  local _label="${1:?}"
  local _v1="${2:-}"
  local _v2="${3:-}"
  local _l1="${4:-이름}"
  local _l2="${5:-ID}"
  echo ""
  echo "🗑️ 제거 완료: $_label"
  if [[ -n "$_v1" && "$_v1" != "null" ]]; then
    echo "   ${_l1}: $_v1"
  fi
  if [[ -n "$_v2" && "$_v2" != "null" ]]; then
    echo "   ${_l2}: $_v2"
  fi
  echo ""
}

# 볼륨 상태 확인 및 AVAILABLE 대기 (선행: try_step 가 CURL_OPTS 설정)
wait_volume_available() {
  local volume_id="$1"
  local max_attempts=60
  local interval=5

  echo "⏳ 볼륨 상태 확인 중... (최대 5분)"
  local i resp status
  for ((i = 1; i <= max_attempts; i++)); do
    sleep "$interval"
    resp=$(curl -s "${CURL_OPTS[@]}" -X GET "$DOMAIN/block-storage/volumes/$volume_id" 2>/dev/null)
    status=$(safe_jq '.data.volume.status // empty' "$resp")
    echo -n "."
    if [[ "$status" == "available" ]]; then
      echo " [AVAILABLE]"
      return 0
    elif [[ "$status" == "error" ]]; then
      echo " [ERROR]"
      return 1
    fi
  done
  echo " [TIMEOUT]"
  return 1
}

# ids 주석「Nova resources created at …」줄에서 기록 시각 추출 (cb_create_nova.sh 와 동일 형식).
# 생성이 여러 번이면 동일 형식 주석이 여러 줄 쌓이므로, 파일 순서상 최신(마지막) 줄의 시각만 표시한다.
_cb_nova_delete_print_block_timestamps() {
  local f="${IDS_FILE:-}"
  if [[ -z "$f" || ! -f "$f" ]]; then
    echo "🎯 삭제 대상(Nova 블록): 없음"
    echo ""
    return 0
  fi
  local _out
  _out=$(awk '
    /^#/ && /Nova resources created at/ {
      if (match($0, /[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}/))
        last_ts = substr($0, RSTART, RLENGTH)
    }
    END {
      if (length(last_ts) > 0) print last_ts
    }
  ' "$f")
  if [[ -n "$_out" ]]; then
    echo "🎯 삭제 대상(Nova 블록)"
    echo "$_out" | sed 's/^/   /'
  else
    echo "🎯 삭제 대상(Nova 블록): 없음"
  fi
  echo ""
}

# _cb_delete_batch_delete 성공 후 볼륨 스냅샷 단계용 추가 대기(내부 3초 + 5초 ≈ 기존 8초)
_cb_delete_batch_delete_snapshot_extra_wait() {
  if _cb_delete_batch_delete "$1" "$2"; then
    sleep 5
    return 0
  fi
  return 1
}

# 1. INT-CON-057 - Instance 1 삭제 (DHCP)
del_nova_instance1() {
  local id="${NOVA1_INSTANCE1_ID:-}"
  if [[ -z "$id" || "$id" == "null" ]]; then
    cb_step_pass_here "NOVA1_INSTANCE1_ID 없음 — 삭제 생략"
    return 0
  fi
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "Instance 1 (DHCP)" "$id" "" "인스턴스 ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    _cb_ids_remove_last_exports_for_vars "$IDS_FILE" NOVA1_INSTANCE1_ID INSTANCE_NAME1 INSTANCE1_VOLUME_ID
    echo -n "⏳ 인스턴스 삭제 대기 중..."
    sleep 10
    echo " (10초 대기 완료)"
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
    cb_step_pass_here "NOVA1_INSTANCE2_ID 없음 — 삭제 생략"
    return 0
  fi
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "Instance 2 (STATIC)" "$id" "" "인스턴스 ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    _cb_ids_remove_last_exports_for_vars "$IDS_FILE" NOVA1_INSTANCE2_ID INSTANCE_NAME2
    echo -n "⏳ 인스턴스 삭제 대기 중..."
    sleep 10
    echo " (10초 대기 완료)"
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
    cb_step_pass_here "NOVA1_INSTANCE3_ID 없음 — 삭제 생략"
    return 0
  fi
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "Instance 3 (NONSTOP)" "$id" "" "인스턴스 ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    _cb_ids_remove_last_exports_for_vars "$IDS_FILE" NOVA1_INSTANCE3_ID INSTANCE_NAME3
    echo -n "⏳ 인스턴스 삭제 대기 중..."
    sleep 10
    echo " (10초 대기 완료)"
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
    cb_step_pass_here "NOVA1_SNAP_INSTANCE_ID 없음 — 삭제 생략"
    return 0
  fi
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "스냅샷 인스턴스" "$id" "" "인스턴스 ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    _cb_ids_remove_last_exports_for_vars "$IDS_FILE" NOVA1_SNAP_INSTANCE_ID VOL_NOVA1_SNAP_INSTANCE_ID SNAP_INSTANCE_NAME VOL_SNAP_INSTANCE_NAME
    echo -n "⏳ 인스턴스 삭제 대기 중..."
    sleep 10
    echo " (10초 대기 완료)"
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 5. INT-CON-057 - 배치 그룹 인스턴스 삭제
del_nova_batch_instances() {
  if [[ -z "${BATCH_ALL_INSTANCE_IDS:-}" || "$BATCH_ALL_INSTANCE_IDS" == "null" ]]; then
    cb_step_pass_here "BATCH_ALL_INSTANCE_IDS 없음 — 삭제 생략"
    return 0
  fi
  local -a batch_instance_ids_array=()
  # shellcheck disable=SC2206
  batch_instance_ids_array=($(echo "$BATCH_ALL_INSTANCE_IDS" | tr ',' ' '))
  if [[ ${#batch_instance_ids_array[@]} -eq 0 ]]; then
    cb_step_pass_here "배치 인스턴스 ID 목록이 비어 있음 — 삭제 생략"
    return 0
  fi
  local batch_instance_ids_json
  batch_instance_ids_json=$(printf '%s\n' "${batch_instance_ids_array[@]}" | $JQ_CMD -R . | $JQ_CMD -s . | $JQ_CMD -c .)
  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":$batch_instance_ids_json,\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_nova_deleted_resource_line "배치 그룹 인스턴스" "${BATCH_ALL_INSTANCE_IDS:-}" "" "인스턴스 ID 목록"
  }
  if _cb_delete_batch_delete "$url" "$data"; then
    _cb_ids_remove_last_exports_for_vars "$IDS_FILE" BATCH_ALL_INSTANCE_IDS BATCH_INSTANCE_ID BATCH_INSTANCE_NAME
    echo -n "⏳ 인스턴스 삭제 대기 중..."
    sleep 10
    echo " (10초 대기 완료)"
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 6. INT-CON-057 - 인스턴스 스냅샷(이미지) 삭제
del_nova_instance_snapshot_image() {
  local id="${SNAPSHOT_ID:-}"
  if [[ -z "$id" || "$id" == "null" ]]; then
    cb_step_pass_here "SNAPSHOT_ID 없음 — 삭제 생략"
    return 0
  fi
  local url="$DOMAIN/compute/images"
  local data="{\"imageIds\":[\"$id\"]}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "인스턴스 스냅샷(이미지)" "$id" "" "이미지 ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    _cb_ids_remove_last_exports_for_vars "$IDS_FILE" SNAPSHOT_ID VOLUME_SNAPSHOT_ID
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 7. INT-CON-057 - 백업 스케줄 스냅샷 삭제
del_nova_backup_snapshot() {
  if [[ -z "${BACKUP_SNAPSHOT_ID:-}" || "$BACKUP_SNAPSHOT_ID" == "null" ]]; then
    cb_step_pass_here "BACKUP_SNAPSHOT_ID 없음 — 삭제 생략"
    return 0
  fi
  local url="$DOMAIN/compute/images"
  local data="{\"imageIds\":[\"$BACKUP_SNAPSHOT_ID\"]}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "백업 스케줄 스냅샷" "$BACKUP_SNAPSHOT_ID" "" "이미지 ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    _cb_ids_remove_last_exports_for_vars "$IDS_FILE" BACKUP_SNAPSHOT_ID
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 8. INT-CON-057 - 백업 스케줄 볼륨 스냅샷 삭제
del_nova_backup_volume_snapshot() {
  if [[ -z "${BACKUP_VOLUME_SNAPSHOT_ID:-}" || "$BACKUP_VOLUME_SNAPSHOT_ID" == "null" ]]; then
    cb_step_pass_here "BACKUP_VOLUME_SNAPSHOT_ID 없음 — 삭제 생략"
    return 0
  fi
  local url="$DOMAIN/block-storage/volumes/snapshots"
  local data="{\"snapshotIds\":[\"$BACKUP_VOLUME_SNAPSHOT_ID\"]}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_nova_deleted_resource_line "백업 스케줄 볼륨 스냅샷" "${BACKUP_VOLUME_SNAPSHOT_ID:-}" "$BACKUP_VOLUME_SNAPSHOT_ID" "스냅샷 ID"
  }
  if _cb_delete_batch_delete_snapshot_extra_wait "$url" "$data"; then
    _cb_ids_remove_last_exports_for_vars "$IDS_FILE" BACKUP_VOLUME_SNAPSHOT_ID
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 9. INT-CON-057 - 자동 생성 볼륨 스냅샷 삭제
del_nova_auto_volume_snapshot() {
  if [[ -z "${SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID:-}" || "$SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID" == "null" ]]; then
    cb_step_pass_here "SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID 없음 — 삭제 생략"
    return 0
  fi
  local url="$DOMAIN/block-storage/volumes/snapshots"
  local data="{\"snapshotIds\":[\"$SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID\"]}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_nova_deleted_resource_line "인스턴스 스냅샷 자동 생성 볼륨 스냅샷" "${SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID:-}" "$SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID" "스냅샷 ID"
  }
  if _cb_delete_batch_delete_snapshot_extra_wait "$url" "$data"; then
    _cb_ids_remove_last_exports_for_vars "$IDS_FILE" SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 10. INT-CON-057 - 인스턴스 스냅샷 원본 볼륨 삭제
del_nova_snapshot_source_volume() {
  local vid="${SNAPSHOT_SOURCE_VOLUME_ID:-}"
  if [[ -z "$vid" || "$vid" == "null" ]]; then
    cb_step_pass_here "SNAPSHOT_SOURCE_VOLUME_ID 없음 — 삭제 생략"
    return 0
  fi
  echo "🔍 볼륨 상태 확인: $vid"
  if ! wait_volume_available "$vid"; then
    cb_step_fail_reason_here "볼륨이 AVAILABLE 상태가 되지 않아 삭제할 수 없습니다."
    return 1
  fi
  local url="$DOMAIN/block-storage/volumes"
  local data="{\"volumeIds\":[\"$vid\"]}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_nova_deleted_resource_line "인스턴스 스냅샷 원본 볼륨" "${SNAPSHOT_SOURCE_VOLUME_ID:-}" "$vid" "볼륨 ID"
  }
  if _cb_delete_batch_delete "$url" "$data"; then
    _cb_ids_remove_last_exports_for_vars "$IDS_FILE" SNAPSHOT_SOURCE_VOLUME_ID
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 11. INT-CON-057 - Instance 2 볼륨 삭제
del_nova_instance2_volume() {
  local vid="${INSTANCE2_VOLUME_ID:-}"
  if [[ -z "$vid" || "$vid" == "null" ]]; then
    cb_step_pass_here "INSTANCE2_VOLUME_ID 없음 — 삭제 생략"
    return 0
  fi
  echo "🔍 볼륨 상태 확인: $vid"
  if ! wait_volume_available "$vid"; then
    cb_step_fail_reason_here "볼륨이 AVAILABLE 상태가 되지 않아 삭제할 수 없습니다."
    return 1
  fi
  local url="$DOMAIN/block-storage/volumes"
  local data="{\"volumeIds\":[\"$vid\"]}"
  CB_DELETE_RESOURCE_LINE_FN() {
    _cb_nova_deleted_resource_line "Instance 2 볼륨" "${INSTANCE2_VOLUME_ID:-}" "$vid" "볼륨 ID"
  }
  if _cb_delete_batch_delete "$url" "$data"; then
    _cb_ids_remove_last_exports_for_vars "$IDS_FILE" INSTANCE2_VOLUME_ID
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 12. INT-CON-057 - 배치 그룹 삭제
del_nova_server_group() {
  if [[ -z "${BATCH_GROUP_ID:-}" || "$BATCH_GROUP_ID" == "null" ]]; then
    cb_step_pass_here "BATCH_GROUP_ID 없음 — 삭제 생략"
    return 0
  fi
  local url="$DOMAIN/compute/server-groups"
  local data="{\"serverGroupIds\":[\"$BATCH_GROUP_ID\"]}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_nova_deleted_resource_line "배치 그룹" "${BATCH_GROUP_NAME:-}" "$BATCH_GROUP_ID" "그룹 이름" "그룹 ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    _cb_ids_remove_last_exports_for_vars "$IDS_FILE" BATCH_GROUP_ID BATCH_GROUP_NAME
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

delete_nova_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_nova_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  exec 3>&1 4>&2
  cb_step_log_redirect_tee "$LOG_FILE"

  local total=0 success=0 fail=0
  local -a failed_steps=()

  # shellcheck source=/dev/null
  source "$SCRIPT_DIR/cb_try_step.inc.sh"

  if [[ ! -f "$IDS_FILE" ]]; then
    cb_step_fail_reason "INT-CON-057" "$CB_DELETE_TITLE_NOVA" "ids.contrabass.env 파일이 존재하지 않습니다."
    exec 1>&3 2>&4 3>&- 4>&-
    return 1
  fi

  # shellcheck source=/dev/null
  source "$IDS_FILE"

  echo "▶ ${CB_BATCH_DELETE_RESOURCES:+[배치] }Nova 리소스 삭제 실행 중 — cb_delete_nova.sh"
  ui_divider thick
  echo ""
  _cb_nova_delete_print_block_timestamps

  try_step "INT-CON-057" "Instance 1 삭제 (DHCP)" del_nova_instance1
  try_step "INT-CON-057" "Instance 2 삭제 (STATIC)" del_nova_instance2
  try_step "INT-CON-057" "Instance 3 삭제 (NONSTOP)" del_nova_instance3
  try_step "INT-CON-057" "스냅샷 인스턴스 삭제" del_nova_snap_instance
  try_step "INT-CON-057" "배치 그룹 인스턴스 삭제" del_nova_batch_instances
  try_step "INT-CON-057" "인스턴스 스냅샷(이미지) 삭제" del_nova_instance_snapshot_image
  try_step "INT-CON-057" "백업 스케줄 스냅샷 삭제" del_nova_backup_snapshot
  try_step "INT-CON-057" "백업 스케줄 볼륨 스냅샷 삭제" del_nova_backup_volume_snapshot
  try_step "INT-CON-057" "자동 생성 볼륨 스냅샷 삭제" del_nova_auto_volume_snapshot
  try_step "INT-CON-057" "인스턴스 스냅샷 원본 볼륨 삭제" del_nova_snapshot_source_volume
  try_step "INT-CON-057" "Instance 2 볼륨 삭제" del_nova_instance2_volume
  try_step "INT-CON-057" "배치 그룹 삭제" del_nova_server_group

  # 생성 시 기록된 조회용 메타(HOSTS_COUNT) — 개별 API 삭제 대상은 아니나, 전체 성공 시 ids 정리
  if [[ $fail -eq 0 ]]; then
    _cb_ids_remove_last_exports_for_vars "$IDS_FILE" HOSTS_COUNT
  fi

  exec 1>&3 2>&4 3>&- 4>&-

  cb_step_emit_summary_tee_log "$LOG_FILE" "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_NOVA" "$total" "$success" "$fail" "${failed_steps[@]}"
  echo ""

  if [[ "${CB_BATCH_DELETE_RESOURCES:-}" != "1" ]]; then
    read -rp "계속하려면 Enter를 누르세요 > " _
  fi

  if [[ $fail -eq 0 ]]; then
    return 0
  fi
  return 1
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_nova_resources
fi
