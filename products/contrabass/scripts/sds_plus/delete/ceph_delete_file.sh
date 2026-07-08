#!/bin/bash
# CEPH (SDS+) File 삭제 — Clone · Snapshot · Subvolume · Subvolume Group · CephFS (생성 역순)
# 목록 API·검증 함수는 ceph_create_file.sh와 공유 (source)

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
if ! declare -f ceph_file_fs_list_url &>/dev/null; then
  # shellcheck source=/dev/null
  source "$CEPH_SCRIPT_ROOT/create/ceph_create_file.sh"
fi

CEPH_DELETE_TITLE_FILE="${CEPH_DELETE_TITLE_FILE:-File 리소스 삭제}"

# ── DELETE URL·absent 검증 (create와 분리) ─────────────────────────────────────

# 서브볼륨 스냅샷 DELETE URL (304·305·306 공통)
# DELETE file/fs/subvolume/snapshot/{fs}/{subvol}?snapName=&groupName=&provider=
# (…/subvolume/snapshot?volName= 형태는 서버가 FS명 'snapshot'으로 오인함)
ceph_file_subvol_snapshot_delete_url() {
  local fs_name="${1:?fs_name}" subvol="${2:?subvol}" snap="${3:?snap}" group="${4:-}"
  local base="${DOMAIN%/}/file/fs/subvolume/snapshot/${fs_name}/${subvol}"
  if [[ -n "$group" ]]; then
    printf '%s?provider=%s&snapName=%s&groupName=%s' \
      "$base" "$PROVIDER_ID" \
      "$(_ceph_file_query_enc "$snap")" \
      "$(_ceph_file_query_enc "$group")"
  else
    printf '%s?provider=%s&snapName=%s' \
      "$base" "$PROVIDER_ID" "$(_ceph_file_query_enc "$snap")"
  fi
}

# 서브볼륨 DELETE URL (retainSnapshots 기본 true)
ceph_file_subvol_delete_url() {
  local vol="${1:?vol_name}" sub="${2:?subvol}" grp="${3:-}" retain="${4:-true}"
  printf '%s/file/fs/subvolume/%s?provider=%s&subvolName=%s&retainSnapshots=%s&groupName=%s' \
    "$DOMAIN" "$vol" "$PROVIDER_ID" \
    "$(_ceph_file_query_enc "$sub")" "$retain" "$(_ceph_file_query_enc "$grp")"
}

# 서브볼륨 그룹 DELETE URL
ceph_file_volgroup_delete_url() {
  local vol="${1:?vol_name}" grp="${2:?group}"
  printf '%s/file/fs/subvolume/group/%s?provider=%s&groupName=%s' \
    "$DOMAIN" "$(_ceph_file_query_enc "$vol")" "$PROVIDER_ID" "$(_ceph_file_query_enc "$grp")"
}

# CephFS DELETE URL
ceph_file_fs_delete_url() {
  local fs_name="${1:?fs_name}"
  printf '%s/file/fs/%s?provider=%s' "$DOMAIN" "$(_ceph_file_query_enc "$fs_name")" "$PROVIDER_ID"
}

# 삭제 absent 판별 — 목록 GET 404·not-found·400(상위 리소스 없음)이면 absent(1)
_ceph_file_json_absent_for_delete() {
  local base_fn="$1"
  shift
  local resp="$1" value="$2" http="${3:-}"

  if declare -f _cb_step_response_is_resource_not_found &>/dev/null \
     && _cb_step_response_is_resource_not_found "$http" "$resp"; then
    return 1
  fi
  if [[ "$http" == "400" ]]; then
    return 1
  fi
  "$base_fn" "$resp" "$value" "$http"
}

ceph_file_json_clone_absent_for_delete() {
  _ceph_file_json_absent_for_delete ceph_file_json_clone_in_list_response "$@"
}

ceph_file_json_subvol_absent_for_delete() {
  _ceph_file_json_absent_for_delete ceph_file_json_subvol_in_list_response "$@"
}

ceph_file_json_volgroup_absent_for_delete() {
  _ceph_file_json_absent_for_delete ceph_file_json_volgroup_in_list_response "$@"
}

ceph_file_json_snapshot_absent_for_delete() {
  _ceph_file_json_absent_for_delete ceph_file_json_snapshot_in_list_response "$@"
}

ceph_file_json_fs_absent_for_delete() {
  _ceph_file_json_absent_for_delete ceph_file_json_fs_in_list_response "$@"
}

# ── 삭제 공통 ─────────────────────────────────────────────────────────────────

# 진입 FS 프로브 결과 — 1이면 하위 4단계 SKIP (매 실행 1회 설정)
_CEPH_FILE_SKIP_CHILD_DELETES=0

# CephFS 목록에 FILE_FS_NAME 존재 여부 (0=있음, 1=없음, 2=조회 실패)
_ceph_file_fs_in_list_status() {
  local resp http
  [[ -z "${FILE_FS_NAME:-}" || "${FILE_FS_NAME}" == "null" ]] && return 2
  ceph_http_prepare
  resp=""
  if ! cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -X GET "$(ceph_file_fs_list_url)"; then
    return 2
  fi
  http="${SAFE_CURL_HTTP_CODE:-?}"
  ceph_file_json_fs_in_list_response "$resp" "$FILE_FS_NAME" "$http"
}

# try_step 전 1회 — FS absent면 하위 삭제 SKIP 모드 (반환 2=조회 실패)
_ceph_file_probe_fs_at_start() {
  _CEPH_FILE_SKIP_CHILD_DELETES=0
  [[ -z "${FILE_FS_NAME:-}" || "${FILE_FS_NAME}" == "null" ]] && return 0
  _ceph_file_fs_in_list_status
  case $? in
    0) return 0 ;;
    1) _CEPH_FILE_SKIP_CHILD_DELETES=1; return 0 ;;
    *) return 2 ;;
  esac
}

# 하위 단계 공통 선행 검사 — SKIP 처리 시 1, DELETE 진행 시 0
_ceph_file_child_delete_precheck() {
  local var_name="$1"
  [[ -z "${!var_name:-}" || "${!var_name}" == "null" ]] && {
    cb_step_skip_missing_id_here "$var_name"
    return 1
  }
  if [[ "${_CEPH_FILE_SKIP_CHILD_DELETES:-0}" == "1" ]] \
     || [[ -z "${FILE_FS_NAME:-}" || "${FILE_FS_NAME}" == "null" ]]; then
    cb_step_skip_here \
      "Cause" "상위 파일시스템 없음 (포털에서 찾을 수 없음)" \
      "Action" "하위 리소스 삭제 생략" \
      "Note" "상위 파일시스템이 제거되어 삭제를 수행할 수 없음"
    ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_FILE" "$var_name"
    printf -v "$var_name" ''
    return 1
  fi
  return 0
}

# CephFS 삭제 PASS 후 — 하위 ids 없을 때만 FILE_FS_NAME 제거 (Case 2: 하위 FAIL 시 FS id 유지)
_ceph_file_clear_fs_id_if_no_children() {
  local v
  for v in FILE_CLONE_NAME FILE_SNAPSHOT_NAME FILE_SUBVOL_NAME FILE_SUBVOL_GROUP_NAME; do
    [[ -n "${!v:-}" && "${!v}" != "null" ]] && return 0
  done
  ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_FILE" FILE_FS_NAME
  FILE_FS_NAME=""
}

# DELETE 1건 — ids 없으면 SKIP, 목록 absent 확인, 성공 시 ids.env 정리
_ceph_file_delete_one() {
  local var_name="${1:?var}" delete_url="$2" list_url="$3" check_fn="$4"
  shift 4
  local -a extra_vars=("$@")
  local resp rc msg name http resource_title verify_msg
  local _nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"
  local -i _w="${CB_STEP_DELETE_LABEL_WIDTH:-${CB_STEP_RESULT_LABEL_WIDTH:-20}}"
  local _k _v _i v

  verify_msg="${_ceph_file_delete_verify_result:-목록에서 제거 확인됨}"
  resource_title="${CB_TRY_STEP_TITLE:-리소스}"
  resource_title="${resource_title%" 삭제"}"

  _nf_restore() {
    [[ -n "$_nf_prev" ]] && export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP="$_nf_prev" \
      || unset CB_DELETE_TREAT_NOT_FOUND_AS_SKIP
  }

  _ids_clear() {
    ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_FILE" "$var_name" "${extra_vars[@]}"
    printf -v "$var_name" ''
    for v in "${extra_vars[@]}"; do printf -v "$v" ''; done
  }

  _skip_not_found() {
    _nf_restore
    _ids_clear
    return 0
  }

  name="${!var_name:-}"
  if [[ -z "$name" || "$name" == "null" ]]; then
    cb_step_skip_missing_id_here "$var_name"
    return 0
  fi

  declare -f ceph_http_prepare &>/dev/null && ceph_http_prepare
  export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP=1

  if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" \
    -X DELETE "$delete_url"; then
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
  _CB_DELETE_RESULT_PAIRS=("HTTP" "$http" "returnCode" "$rc")
  cb_delete_result_pair "Name" "$name"
  echo "${CB_STEP_DELETE_RESULT_BLOCK_TITLE:-📄 삭제 결과}"
  for ((_i = 0; _i < ${#_CB_DELETE_RESULT_PAIRS[@]}; _i += 2)); do
    _k="${_CB_DELETE_RESULT_PAIRS[_i]}"
    _v="${_CB_DELETE_RESULT_PAIRS[_i + 1]}"
    printf '   %-*s : %s\n' "$_w" "$_k" "$_v"
  done
  echo ""

  if ! ceph_step_poll_delete_list_verify "$resource_title" "$name" "$list_url" "$check_fn"; then
    return 1
  fi

  ceph_step_emit_list_verify_pass "$verify_msg"
  if [[ "$var_name" == "FILE_FS_NAME" ]]; then
    _ceph_file_clear_fs_id_if_no_children
  else
    _ids_clear
  fi
}

# ── 삭제 단계 (try_step) ──────────────────────────────────────────────────────

# INT-CEPH-025 — 스냅샷 복제(Clone) DELETE 및 그룹 목록 absent 확인 (최대 60s)
_ceph_file_delete_clone() {
  _ceph_file_child_delete_precheck FILE_CLONE_NAME || return 0
  [[ -z "${FILE_SUBVOL_GROUP_NAME:-}" || "${FILE_SUBVOL_GROUP_NAME}" == "null" ]] && {
    cb_step_skip_missing_id_here "FILE_SUBVOL_GROUP_NAME"
    return 0
  }

  _ceph_file_delete_verify_result="그룹 목록에서 스냅샷 복제 제거 확인됨"
  _ceph_file_delete_one FILE_CLONE_NAME \
    "$(ceph_file_subvol_delete_url \
      "$FILE_FS_NAME" "$FILE_CLONE_NAME" "${FILE_SUBVOL_GROUP_NAME:-}")" \
    "$(ceph_file_subvol_group_get_url "$FILE_FS_NAME" "${FILE_SUBVOL_GROUP_NAME:-}")" \
    ceph_file_json_clone_absent_for_delete
  local rc=$?
  unset _ceph_file_delete_verify_result
  return $rc
}

# INT-CEPH-025 — CephFS 스냅샷 DELETE 및 목록 absent 확인 (최대 60s)
_ceph_file_delete_snapshot() {
  _ceph_file_child_delete_precheck FILE_SNAPSHOT_NAME || return 0

  _ceph_file_delete_verify_result="목록에서 스냅샷 제거 확인됨"
  _ceph_file_delete_one FILE_SNAPSHOT_NAME \
    "$(ceph_file_subvol_snapshot_delete_url \
      "$FILE_FS_NAME" "$FILE_SUBVOL_NAME" "$FILE_SNAPSHOT_NAME" "${FILE_SUBVOL_GROUP_NAME:-}")" \
    "$(ceph_file_subvol_snapshot_list_url \
      "$FILE_FS_NAME" "$FILE_SUBVOL_NAME" "${FILE_SUBVOL_GROUP_NAME:-}")" \
    ceph_file_json_snapshot_absent_for_delete
  local rc=$?
  unset _ceph_file_delete_verify_result
  return $rc
}

# INT-CEPH-025 — 서브볼륨 DELETE 및 목록 absent 확인 (최대 60s)
_ceph_file_delete_subvol() {
  _ceph_file_child_delete_precheck FILE_SUBVOL_NAME || return 0

  _ceph_file_delete_verify_result="목록에서 서브볼륨 제거 확인됨"
  if [[ -n "${FILE_SUBVOL_GROUP_NAME:-}" && "${FILE_SUBVOL_GROUP_NAME}" != "null" ]]; then
    _ceph_file_delete_one FILE_SUBVOL_NAME \
      "$(ceph_file_subvol_delete_url "$FILE_FS_NAME" "$FILE_SUBVOL_NAME" "$FILE_SUBVOL_GROUP_NAME")" \
      "$(ceph_file_subvol_group_get_url "$FILE_FS_NAME" "$FILE_SUBVOL_GROUP_NAME")" \
      ceph_file_json_subvol_absent_for_delete
  else
    _ceph_file_delete_one FILE_SUBVOL_NAME \
      "$(ceph_file_subvol_delete_url "$FILE_FS_NAME" "$FILE_SUBVOL_NAME")" \
      "$(ceph_file_subvol_list_url "$FILE_FS_NAME")" \
      ceph_file_json_subvol_absent_for_delete
  fi
  local rc=$?
  unset _ceph_file_delete_verify_result
  return $rc
}

# INT-CEPH-025 — 서브볼륨 그룹 DELETE 및 목록 absent 확인 (최대 60s)
_ceph_file_delete_volgroup() {
  _ceph_file_child_delete_precheck FILE_SUBVOL_GROUP_NAME || return 0

  _ceph_file_delete_verify_result="목록에서 서브볼륨 그룹 제거 확인됨"
  _ceph_file_delete_one FILE_SUBVOL_GROUP_NAME \
    "$(ceph_file_volgroup_delete_url "$FILE_FS_NAME" "$FILE_SUBVOL_GROUP_NAME")" \
    "$(ceph_file_volgroup_list_url "$FILE_FS_NAME")" \
    ceph_file_json_volgroup_absent_for_delete
  local rc=$?
  unset _ceph_file_delete_verify_result
  return $rc
}

# INT-CEPH-025 — CephFS DELETE 및 목록 absent 확인 (최대 360s — 비동기 삭제 반영)
_ceph_file_delete_filesystem() {
  local _saved_max="${CEPH_DELETE_VERIFY_MAX-}" _had_max="${CEPH_DELETE_VERIFY_MAX+x}"
  local _saved_iv="${CEPH_DELETE_VERIFY_INTERVAL_SEC-}" _had_iv="${CEPH_DELETE_VERIFY_INTERVAL_SEC+x}"
  local rc

  if [[ "${_CEPH_FILE_SKIP_CHILD_DELETES:-0}" == "1" ]]; then
    cb_step_skip_here \
      "Cause" "파일 시스템을 포털에서 찾을 수 없음" \
      "Action" "삭제 생략" \
      "Note" "포털에서 이미 제거된 상태"
    ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_FILE" FILE_FS_NAME
    FILE_FS_NAME=""
    return 0
  fi

  if [[ -z "${FILE_FS_NAME:-}" || "${FILE_FS_NAME}" == "null" ]]; then
    cb_step_skip_missing_id_here "FILE_FS_NAME"
    ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_FILE" FILE_FS_NAME
    FILE_FS_NAME=""
    return 0
  fi

  export CEPH_DELETE_VERIFY_MAX="${CEPH_FILE_FS_DELETE_VERIFY_MAX:-36}"
  export CEPH_DELETE_VERIFY_INTERVAL_SEC="${CEPH_FILE_FS_DELETE_VERIFY_INTERVAL_SEC:-10}"

  _ceph_file_delete_verify_result="목록에서 CephFS 제거 확인됨"
  _ceph_file_delete_one FILE_FS_NAME \
    "$(ceph_file_fs_delete_url "$FILE_FS_NAME")" \
    "$(ceph_file_fs_list_url)" ceph_file_json_fs_absent_for_delete
  rc=$?
  unset _ceph_file_delete_verify_result

  if [[ "${_had_max}" == x ]]; then
    export CEPH_DELETE_VERIFY_MAX="$_saved_max"
  else
    unset CEPH_DELETE_VERIFY_MAX
  fi
  if [[ "${_had_iv}" == x ]]; then
    export CEPH_DELETE_VERIFY_INTERVAL_SEC="$_saved_iv"
  else
    unset CEPH_DELETE_VERIFY_INTERVAL_SEC
  fi
  return $rc
}

# ── 진입점 ───────────────────────────────────────────────────────────────────

delete_file_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()
  local ids_file="${CEPH_IDS_FILE:-${IDS_FILE:-}}"

  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/delete/ceph_delete_file_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  if ! cb_delete_guard_ids_section "File 리소스 삭제" \
      "$CEPH_IDS_SECTION_MARKER_FILE" "File 생성을 먼저 실행하세요." "$ids_file"; then
    cb_step_log_finish_on_abort
    return 0
  fi

  [[ "${CB_CREATE_VERBOSE_TOKEN:-${PRECONDITIONS_VERBOSE_TOKEN:-false}}" != "true" ]] && export TOKEN_QUIET=1
  if ! CB_COMMON_QUIET=1 ceph_ensure_token_and_curl_opts refresh_or_issue; then
    cb_step_fail_reason "-" "${CEPH_DELETE_TITLE_FILE}" "토큰 확인 실패" \
      "인증 정보를 확인한 후 다시 실행하세요."
    ceph_step_log_end
    return 1
  fi

  ceph_step_source_try_step
  export CEPH_DELETE_VERIFY_FAIL_HINT="삭제 반영이 지연될 수 있습니다. 포털에서 CephFS 상태를 확인하세요."
  export CEPH_DELETE_VERIFY_MAX="${CEPH_DELETE_VERIFY_MAX:-6}"
  export CEPH_DELETE_VERIFY_INTERVAL_SEC="${CEPH_DELETE_VERIFY_INTERVAL_SEC:-10}"
  export CEPH_DELETE_VERIFY_POLL_LINE_MIN_INTERVAL="${CEPH_DELETE_VERIFY_POLL_LINE_MIN_INTERVAL:-10}"

  echo "▶ ${CEPH_DELETE_TITLE_FILE} — ceph_delete_file.sh"
  ui_divider thick
  echo ""
  cb_ids_print_delete_target_block "File 블록" "$CEPH_IDS_SECTION_MARKER_FILE" "$ids_file"

  _CEPH_FILE_SKIP_CHILD_DELETES=0
  _ceph_file_probe_fs_at_start
  case $? in
    2)
      cb_step_fail_reason "-" "${CEPH_DELETE_TITLE_FILE}" "CephFS 목록 조회 실패" \
        "네트워크·인증 상태를 확인한 후 다시 실행하세요."
      ceph_step_log_end
      return 1
      ;;
  esac
  if [[ "${_CEPH_FILE_SKIP_CHILD_DELETES}" == "1" && -n "${FILE_FS_NAME:-}" ]]; then
    echo "ℹ️  CephFS(${FILE_FS_NAME})을(를) 포털에서 찾을 수 없습니다."
    echo "    파일 시스템에 의존하는 리소스의 삭제를 생략합니다."
    echo ""
  fi

  try_step "INT-CEPH-025" "CephFS 스냅샷 복제 삭제" _ceph_file_delete_clone
  try_step "INT-CEPH-025" "CephFS 스냅샷 삭제" _ceph_file_delete_snapshot
  try_step "INT-CEPH-025" "CephFS 서브볼륨 삭제" _ceph_file_delete_subvol
  try_step "INT-CEPH-025" "CephFS 서브볼륨 그룹 삭제" _ceph_file_delete_volgroup
  try_step "INT-CEPH-025" "CephFS 파일시스템 삭제" _ceph_file_delete_filesystem

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_DELETE_TITLE_FILE" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call delete_file_resources"
fi
