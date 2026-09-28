#!/bin/bash
# Contrabass Swift 리소스 삭제 — ids.contrabass.env · try_step · _cb_delete_batch_delete

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_CONFIG_DIR:-${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config}/ids/ids.contrabass.env"

CB_DELETE_TITLE_SWIFT="Swift 리소스 삭제"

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

# 삭제 PASS 블록 Name·ID 출력 (CB_DELETE_RESOURCE_LINE_FN용)
_cb_swift_deleted_resource_line() {
  local _v1="${2:-}" _v2="${3:-}"
  local _l1="${4:-Name}"
  local _l2="${5:-ID}"
  if [[ -n "$_v1" && "$_v1" != "null" ]]; then
    cb_delete_result_pair "$_l1" "$_v1"
  fi
  if [[ -n "$_v2" && "$_v2" != "null" && "$_v2" != "${_v1:-}" ]]; then
    cb_delete_result_pair "$_l2" "$_v2"
  fi
}

# compute 서버 배치 DELETE · 상세 GET 제거 확인 후 ids 정리
_cb_swift_del_compute_server() {
  local id="$1" name="${2:-}" skip_var="$3"
  shift 3
  local -a id_vars=("$@")

  if [[ -z "$id" || "$id" == "null" ]]; then
    cb_step_skip_missing_id_here "$skip_var"
    return 0
  fi

  local url="$DOMAIN/compute/servers"
  local data="{\"serverIds\":[\"$id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_swift_deleted_resource_line "" "$name" "$id" "Name" "ID"; }
  if _cb_delete_batch_and_verify_by_id "$url" "$data" "$DOMAIN/compute/servers/$id" \
      "${CB_DELETE_VERIFY_MAX_SEC_ASYNC:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-300}}" "$name"; then
    if ((${#id_vars[@]} > 0)); then
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_SWIFT}" "${id_vars[@]}"
    fi
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 볼륨 배치 DELETE (선행 안정화 대기 optional)
_cb_swift_del_volume_batch() {
  local vid="$1" name="${2:-}" skip_var="$3" pre_wait="${4:-0}"
  shift 4
  local -a id_vars=("$@")

  if [[ -z "$vid" || "$vid" == "null" ]]; then
    cb_step_skip_missing_id_here "$skip_var"
    return 0
  fi

  if [[ "$pre_wait" =~ ^[0-9]+$ && "$pre_wait" -gt 0 ]]; then
    cb_step_countdown_sleep_seconds "$pre_wait" "인스턴스 삭제 후 안정화 대기"
  fi

  local url="$DOMAIN/block-storage/volumes"
  local data="{\"volumeIds\":[\"$vid\"]}"
  CB_DELETE_RESOURCE_LINE_FN() { _cb_swift_deleted_resource_line "" "$name" "$vid" "Name" "ID"; }
  if _cb_delete_batch_and_verify_by_id "$url" "$data" "$DOMAIN/block-storage/volumes/$vid" \
      "${TIMEOUT_VOLUME_ACTIVE:-600}" "$name"; then
    if ((${#id_vars[@]} > 0)); then
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_SWIFT}" "${id_vars[@]}"
    fi
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# 백업·스케줄 배치 DELETE 후 목록에서 ID 부재 확인
_cb_swift_del_backup_batch() {
  local url="$1" data="$2" name="${3:-}" bid="${4:-}" skip_var="$5" pre_wait="${6:-0}"
  shift 6
  local -a id_vars=("$@")

  if [[ -z "$bid" || "$bid" == "null" ]]; then
    cb_step_skip_missing_id_here "$skip_var"
    return 0
  fi

  if [[ "$pre_wait" =~ ^[0-9]+$ && "$pre_wait" -gt 0 ]]; then
    cb_step_countdown_sleep_seconds "$pre_wait" "리소스 삭제 후 안정화 대기"
  fi

  CB_DELETE_RESOURCE_LINE_FN() { _cb_swift_deleted_resource_line "" "$name" "$bid" "Name" "ID"; }
  if _cb_delete_batch_delete_no_pass "$url" "$data"; then
    if [[ "${CB_TRY_STEP_IS_SKIP:-}" != "1" ]]; then
      _cb_delete_emit_delete_result_kv
      local ids_json list_url
      ids_json=$(printf '%s' "$bid" | ${JQ_CMD:-jq} -R '[.]')
      case "$url" in
        */backups-schedule) list_url="$DOMAIN/block-storage/volumes/backups-schedule?projectId=$PROJECT_ID&size=2000&page=0" ;;
        *) list_url="$DOMAIN/block-storage/volumes/backups?projectId=$PROJECT_ID&size=2000&page=0" ;;
      esac
      if ! cb_delete_wait_ids_gone_from_list "$list_url" "$ids_json" \
          "${CB_DELETE_VERIFY_MAX_SEC_ASYNC:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-300}}" "" 1 \
          "${CB_TRY_STEP_TITLE:-백업}"; then
        return 1
      fi
      _cb_delete_emit_verify_pass "리소스 제거 확인됨"
    fi
    if ((${#id_vars[@]} > 0)); then
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_SWIFT}" "${id_vars[@]}"
    fi
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return 1
}

# parentId == seed 또는 auto-backup- / 동일 volumeId 인 증분 백업 ID를 JSON 배열로 반환 (없으면 [])
_cb_swift_child_backup_ids_json() {
  local seed_id="$1"
  local list_url resp

  list_url="$DOMAIN/block-storage/volumes/backups"
  [[ -n "${PROJECT_ID:-}" ]] && list_url="${list_url}?projectId=${PROJECT_ID}"

  resp=""
  cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -X GET "$list_url" || true
  [[ -n "$resp" ]] || { printf '%s' '[]'; return 0; }

  printf "%s" "$resp" | ${JQ_CMD:-jq} -c --arg seed "$seed_id" '
    def values:
      [
        .data?, .data.content?, .data.items?, .data.list?, .data.backups?, .items?, .content?, .
      ] | .[]? | if type == "array" then .[] elif type == "object" then . else empty end;

    def backup_rows:
      [ values
        | . as $item
        | ($item.id // $item.uuid // $item.backup.id // empty) as $id
        | select($id != null and ($id|tostring) != "" and ($id|tostring) != "null")
        | {
            id: ($id|tostring),
            name: ($item.name // $item.displayName // $item.backupName // $item.backup.name // "" | tostring),
            parentId: (
              $item.parentId // $item.parent_id // $item.backup.parentId // $item.backup.parent_id // $item.backupParentId // $item.backup_parent_id // ""
              | if . == null then "" else (.|tostring) end
              | if . == "null" then "" else . end
            ),
            volumeId: (
              $item.volumeId // $item.volume_id // $item.backup.volumeId // $item.backup.volume_id // ""
              | if . == null then "" else (.|tostring) end
              | if . == "null" then "" else . end
            )
          }
      ];

    def expand($all; $seed_id):
      def step($s):
        ($s + [
          $all[]
          | . as $b
          | select($b.parentId != "" and (($s | index($b.parentId)) != null))
          | $b.id
        ] | unique);
      def loop($s; $n):
        if $n <= 0 then $s
        else
          (step($s)) as $ns
          | if ($ns|length) == ($s|length) then $s else loop($ns; $n - 1) end
        end;
      loop([$seed_id]; ($all|length) + 1);

    def depth_of($all; $set; $id):
      def go($cur; $seen):
        (($all | map(select(.id == $cur)) | .[0] // null) as $b
        | if $b == null then 0
          elif ($b.parentId == "" or ($set | index($b.parentId)) == null) then 0
          elif ($seen | index($b.parentId)) != null then 0
          else 1 + go($b.parentId; ($seen + [$cur]))
          end);
      go($id; []);

    backup_rows as $all
    | (($all | map(select(.id == $seed) | .volumeId) | .[0] // "") | tostring) as $seed_vid
    | (expand($all; $seed)) as $tree_ids
    | (
        $tree_ids + [
          $all[]
          | . as $b
          | select(
              ($seed_vid != "" and $b.volumeId == $seed_vid and (($b.name | startswith("auto-backup-")) or ($b.parentId != "")))
              and (($tree_ids | index($b.id)) == null)
            )
          | $b.id
        ] | unique
      ) as $all_rel_ids
    | ($all_rel_ids | map(select(. != $seed))) as $children
    | if ($children | length) == 0 then []
      else
        [ $children[]
          | . as $cid
          | { id: $cid, d: depth_of($all; $all_rel_ids; $cid) }
        ]
        | sort_by(-.d)
        | map(.id)
      end
  ' 2>/dev/null || printf '%s' '[]'
}

# 01. INT-CON-057 — 볼륨 백업 스케줄 삭제
delete_swift_backup_schedule() {
  _cb_swift_del_backup_batch \
    "$DOMAIN/block-storage/volumes/backups-schedule" \
    "{\"scheduleIds\":[\"${SWIFT_BACKUP_SCHEDULE_ID:-}\"]}" \
    "${SWIFT_BACKUP_SCHEDULE_NAME:-}" "${SWIFT_BACKUP_SCHEDULE_ID:-}" \
    "SWIFT_BACKUP_SCHEDULE_ID" 0 \
    SWIFT_BACKUP_SCHEDULE_ID SWIFT_BACKUP_SCHEDULE_NAME
}

# 02. INT-CON-057 — 복원된 인스턴스 삭제
delete_swift_restored_instance() {
  _cb_swift_del_compute_server \
    "${SWIFT_RESTORED_INSTANCE_ID:-}" "${SWIFT_RESTORED_INSTANCE_NAME:-}" \
    "SWIFT_RESTORED_INSTANCE_ID" \
    SWIFT_RESTORED_INSTANCE_ID SWIFT_RESTORED_INSTANCE_NAME
}

# 03. INT-CON-057 — Swift 원본 인스턴스 삭제
delete_swift_instance() {
  _cb_swift_del_compute_server \
    "${SWIFT_INSTANCE_ID:-}" "${SWIFT_INSTANCE_NAME:-}" \
    "SWIFT_INSTANCE_ID" \
    SWIFT_INSTANCE_ID SWIFT_INSTANCE_NAME SWIFT_VOLUME_ID
}

# 04. INT-CON-057 — 복원된 볼륨 삭제
delete_swift_restored_volume() {
  _cb_swift_del_volume_batch \
    "${SWIFT_RESTORED_VOLUME_ID:-}" "${SWIFT_RESTORED_VOLUME_NAME:-}" \
    "SWIFT_RESTORED_VOLUME_ID" "${TIMEOUT_DELETE_SETTLE:-5}" \
    SWIFT_RESTORED_VOLUME_ID SWIFT_RESTORED_VOLUME_NAME
}

# 05. INT-CON-057 — 볼륨 백업 삭제 (증분 자식 → 수동 백업)
delete_swift_manual_backup() {
  local bid="${SWIFT_BACKUP_ID:-}"
  local url="$DOMAIN/block-storage/volumes/backups"
  local child_ids

  if [[ -z "$bid" || "$bid" == "null" ]]; then
    cb_step_skip_missing_id_here "SWIFT_BACKUP_ID"
    return 0
  fi

  # 혹시 미삭제된 백업 스케줄이 있다면 먼저 제거
  if [[ -n "${SWIFT_BACKUP_SCHEDULE_ID:-}" && "${SWIFT_BACKUP_SCHEDULE_ID:-}" != "null" ]]; then
    _cb_delete_batch_delete_no_pass "$DOMAIN/block-storage/volumes/backups-schedule" "{\"scheduleIds\":[\"${SWIFT_BACKUP_SCHEDULE_ID}\"]}" 2>/dev/null || true
    unset SWIFT_BACKUP_SCHEDULE_ID 2>/dev/null || true
  fi

  child_ids="$(_cb_swift_child_backup_ids_json "$bid")"
  if [[ -n "$child_ids" && "$child_ids" != "[]" ]]; then
    echo "ℹ️  종속 증분 백업 선삭제: $child_ids"
    if ! _cb_delete_batch_delete_no_pass "$url" "{\"backupIds\":${child_ids}}"; then
      unset CB_TRY_STEP_IS_SKIP 2>/dev/null || true
      return 1
    fi
    unset CB_TRY_STEP_IS_SKIP 2>/dev/null || true
    _cb_delete_emit_delete_result_kv
    if ! cb_delete_wait_ids_gone_from_list \
        "$DOMAIN/block-storage/volumes/backups?projectId=$PROJECT_ID" "$child_ids" \
        "${CB_DELETE_VERIFY_MAX_SEC_ASYNC:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-300}}" "" 1 \
        "증분 자식 백업"; then
      return 1
    fi
    _cb_delete_emit_verify_result_box "증분 자식 백업 제거 확인됨"
  fi

  _cb_swift_del_backup_batch \
    "$url" \
    "{\"backupIds\":[\"${bid}\"]}" \
    "${SWIFT_BACKUP_NAME:-}" "${bid}" \
    "SWIFT_BACKUP_ID" 0 \
    SWIFT_BACKUP_ID SWIFT_BACKUP_NAME
}

# Swift 삭제 시나리오: try_step · tee 로그 · ids 정리
delete_swift_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_swift_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  # fd 3·4: 원래 stdout·stderr 보관 — FAIL 오류 블록(stderr)도 로그에 기록
  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_try_step.inc.sh"

  if ! cb_delete_guard_ids_section "$CB_DELETE_TITLE_SWIFT" \
      "${CB_IDS_SECTION_MARKER_SWIFT}" "Swift 생성을 먼저 실행하세요." "$IDS_FILE"; then
    cb_step_log_finish_on_abort
    return 0
  fi

  echo "▶ ${CB_BATCH_DELETE_RESOURCES:+[배치] }Swift 리소스 삭제 실행 중 — cb_delete_swift.sh"
  ui_divider thick
  echo ""
  cb_ids_print_delete_target_block "Swift 블록" "${CB_IDS_SECTION_MARKER_SWIFT}" "$IDS_FILE"

  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin swift-delete || return $?
  fi

  # INT-CON-057 — try_step 실행 (순서·의존성 고정)
  try_step "INT-CON-057" "볼륨 백업 스케줄 삭제" delete_swift_backup_schedule
  try_step "INT-CON-057" "복원된 인스턴스 삭제" delete_swift_restored_instance
  try_step "INT-CON-057" "Swift 원본 인스턴스 삭제" delete_swift_instance
  try_step "INT-CON-057" "복원된 볼륨 삭제" delete_swift_restored_volume
  try_step "INT-CON-057" "볼륨 백업 삭제 (수동 백업)" delete_swift_manual_backup

  cb_ids_cleanup_latest_section_if_empty "$IDS_FILE" "${CB_IDS_SECTION_MARKER_SWIFT}"

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_SWIFT" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"

  if (( fail > 0 )); then
    return 1
  fi
  return 0
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_swift_resources "$@"
fi
