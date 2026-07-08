#!/bin/bash
# CEPH (SDS+) File 생성 — CephFS · Subvolume Group · Subvolume · Snapshot · Clone
# 목록 API·검증 함수는 ceph_delete_file.sh와 공유 (source)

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

# TC 리포트 훅 (ceph_tc_report_hooks.sh 없으면 생략)
CEPH_REPORT_DIR="${CEPH_REPORT_DIR:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/report/product-script/ceph}"
# shellcheck source=/dev/null
[[ -f "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh" ]] && source "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh"

CEPH_CREATE_TITLE_FILE="${CEPH_CREATE_TITLE_FILE:-File 리소스 생성}"

# 실행별 리소스명·ids.env 헤더 상태 (delete 스크립트와 공유)
_CEPH_FILE_RUN_FS=""
_CEPH_FILE_RUN_SUBVOL_GRP=""
_CEPH_FILE_RUN_SUBVOL=""
_CEPH_FILE_RUN_SNAP=""
_CEPH_FILE_RUN_CLONE=""
_CEPH_FILE_IDS_HDR_DONE=0
_CEPH_FILE_POST_DEFERRED=0
# 생성 성공 단계: 0=없음, 1=CephFS, 2=Group, 3=Subvolume, 4=Snapshot
_CEPH_FILE_CREATE_OK_LEVEL=0

# ── 목록 API (delete 스크립트와 공유) ─────────────────────────────────────────

# 솔루션 버전 코드 반환 (304/305/306, 미감지 시 305)
_ceph_file_version_code() {
  local ver="${CEPH_FILE_VERSION_CODE:-}" sv raw
  [[ -n "$ver" ]] && { printf '%s' "$ver"; return 0; }
  sv="$(_ceph_fetch_solution_version 2>/dev/null || true)"
  [[ -z "$sv" && -n "${SCRIPT_VERSION:-}" ]] && sv="${SCRIPT_VERSION}"
  raw="${sv#v}"
  raw="${raw//[[:space:]]/}"
  case "$raw" in
    3.0.4|304|3.0.4.*) printf '304'; return 0 ;;
    3.0.5|305|3.0.5.*) printf '305'; return 0 ;;
    3.0.6|306|3.0.6.*) printf '306'; return 0 ;;
  esac
  printf '305'
}

# 306(또는 CEPH_FILE_USE_INVENTORY_LIST)이면 inventory 목록 API 사용
_ceph_file_uses_inventory_list_api() {
  case "${CEPH_FILE_USE_INVENTORY_LIST:-}" in
    1|true|yes) return 0 ;;
    0|false|no) return 1 ;;
  esac
  [[ "$(_ceph_file_version_code)" == "306" ]]
}

# CephFS 목록 API (304·305: file/fs/list, 306: inventory/filesystem)
_ceph_file_fs_list_path() {
  if _ceph_file_uses_inventory_list_api; then
    printf 'inventory/filesystem'
  else
    printf 'file/fs/list'
  fi
}

# CephFS 목록 GET URL 조립
ceph_file_fs_list_url() {
  printf '%s/%s?provider=%s' "$DOMAIN" "$(_ceph_file_fs_list_path)" "$PROVIDER_ID"
}

# 목록 응답 JSON에서 항목 배열 추출 (jq 필터 문자열)
_ceph_file_jq_list_array_filter() {
  printf '%s' '
    if type == "array" then .
    elif (.data | type) == "array" then .data
    elif (.data.content | type) == "array" then .data.content
    elif (.data.filesystems | type) == "array" then .data.filesystems
    elif (.data.list | type) == "array" then .data.list
    elif (.data.items | type) == "array" then .data.items
    elif (.filesystems | type) == "array" then .filesystems
    elif (.content | type) == "array" then .content
    else [] end
  '
}

# 목록 응답 존재 여부 판별 (0=있음, 1=없음, 2=조회·파싱 실패) — stdin 1회 jq (argjson 대용량 hang 방지)
_ceph_file_json_in_list_response() {
  local resp="$1" value="$2" http="${3:-}" match_expr="$4" rc list_filter

  [[ -n "$resp" && "$http" =~ ^2 ]] || return 2

  list_filter=$(_ceph_file_jq_list_array_filter)
  rc=$("$JQ_CMD" -r --arg v "$value" "
    (${list_filter})
    | any(${match_expr})
  " <<< "$resp" 2>/dev/null) || rc=""

  case "$rc" in
    true) return 0 ;;
    false) return 1 ;;
    *) return 2 ;;
  esac
}

# CephFS 목록에서 fsName/name 일치 확인
ceph_file_json_fs_in_list_response() {
  _ceph_file_json_in_list_response "$1" "$2" "$3" \
    '((.fsName // .name // .fileSystemName // .filesystemName // "") == $v)'
}

# 서브볼륨 그룹 목록 GET URL 조립
ceph_file_volgroup_list_url() {
  local fs_name="${1:?fs_name}"
  printf '%s/file/fs/subvolume/group/%s?provider=%s' \
    "$DOMAIN" "$(_ceph_file_query_enc "$fs_name")" "$PROVIDER_ID"
}

# 서브볼륨 그룹 목록에서 name 일치 확인
ceph_file_json_volgroup_in_list_response() {
  _ceph_file_json_in_list_response "$1" "$2" "$3" \
    '(if type == "string" then . == $v
      else ((.name // .groupName // .subvolGroupName // .subvolumeGroup // "") == $v)
      end)'
}

# 서브볼륨 목록 GET URL (버전·그룹별 경로 분기)
ceph_file_subvol_list_url() {
  local fs_name="${1:?fs_name}" volgrp="${2:-}"
  case "$(_ceph_file_version_code)" in
    306)
      if [[ -n "$volgrp" ]]; then
        printf '%s/inventory/subvolume/%s?provider=%s&subvolumeGroup=%s' \
          "$DOMAIN" "$fs_name" "$PROVIDER_ID" "$volgrp"
      else
        printf '%s/inventory/subvolume/%s?provider=%s' \
          "$DOMAIN" "$fs_name" "$PROVIDER_ID"
      fi
      ;;
    *)
      # 304·305: GET file/fs/subvolume/{fs}/{group} (포털 목록)
      if [[ -n "$volgrp" ]]; then
        ceph_file_subvol_group_get_url "$fs_name" "$volgrp"
      else
        printf '%s/file/fs/subvolume/groups/%s?provider=%s' \
          "$DOMAIN" "$fs_name" "$PROVIDER_ID"
      fi
      ;;
  esac
}

# 서브볼륨 목록에서 name/subvolName 일치 확인
ceph_file_json_subvol_in_list_response() {
  _ceph_file_json_in_list_response "$1" "$2" "$3" \
    '((.name // .subvolName // "") == $v)'
}

# 쿼리 파라미터 URL 인코딩
_ceph_file_query_enc() {
  printf '%s' "$1" | "$JQ_CMD" -sRr @uri 2>/dev/null || printf '%s' "$1"
}

# 서브볼륨 스냅샷 목록 GET URL (생성 확인용)
# GET file/fs/subvolume/snapshot/{fs}/{subvol}?groupName={grp}&provider=
ceph_file_subvol_snapshot_list_url() {
  local fs_name="${1:?fs_name}" subvol="${2:?subvol}" group="${3:-}"
  local base="${DOMAIN%/}/file/fs/subvolume/snapshot/${fs_name}/${subvol}"
  if [[ -n "$group" ]]; then
    printf '%s?provider=%s&groupName=%s' \
      "$base" "$PROVIDER_ID" "$(_ceph_file_query_enc "$group")"
  else
    printf '%s?provider=%s' "$base" "$PROVIDER_ID"
  fi
}

# 스냅샷 목록에서 name 일치 확인
ceph_file_json_snapshot_in_list_response() {
  _ceph_file_json_in_list_response "$1" "$2" "$3" \
    '((.name // .snapName // "") == $v)'
}

# 스냅샷 복제(Clone) POST URL
ceph_file_subvol_snapshot_clone_url() {
  printf '%s/file/fs/subvolume/snapshot/clone?provider=%s' "$DOMAIN" "$PROVIDER_ID"
}

# 서브볼륨 그룹 상세 목록에서 clone 타입·complete 상태 확인
ceph_file_json_clone_in_list_response() {
  _ceph_file_json_in_list_response "$1" "$2" "$3" \
    '((.name // .subvolName // "") == $v)
      and ((.info.type // .type // "") == "clone")
      and ((.info.state // .state // "complete") == "complete")'
}

# 서브볼륨 그룹 상세 GET URL (그룹 내 subvol·clone 목록 조회)
ceph_file_subvol_group_get_url() {
  local vol="${1:?vol_name}" grp="${2:?group}"
  printf '%s/file/fs/subvolume/%s/%s?provider=%s' "$DOMAIN" "$vol" "$grp" "$PROVIDER_ID"
}

# ── POST·검증·ids 공통 ────────────────────────────────────────────────────────

# POST 응답 returnCode 검증 (COMMON_OK·COMMON_CREATED 허용)
_ceph_file_require_create_rc() {
  local resp="$1" rc msg
  rc=$(safe_jq '.returnCode // .status // empty' "$resp")
  msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
  [[ -z "$rc" || "$rc" == "null" ]] && return 0
  cb_step_rc_ok "$rc" && return 0
  [[ "$msg" == "COMMON_OK" || "$msg" == "COMMON_CREATED" ]] && return 0
  cb_step_fail_return_code "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
    "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
  return 1
}

# POST 응답 returnCode 표시값 정규화
_ceph_file_post_rc_display() {
  local r
  r=$(safe_jq '.returnCode // .status // empty' "$1")
  [[ -z "$r" || "$r" == "null" ]] && r=200
  cb_step_normalize_return_code "$r"
}

# POST 요청 실행 및 HTTP·returnCode 검증 ($1=응답 변수명 — subshell 없이 SAFE_CURL_HTTP_CODE 유지)
_ceph_file_post_into() {
  local _out_var="$1" url="$2" body="$3" resp=""
  declare -f ceph_http_prepare &>/dev/null && ceph_http_prepare
  if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" \
    -X POST "$url" -d "$body"; then
    cb_step_fail_after_safe_curl "$resp"
    return 1
  fi
  _ceph_file_require_create_rc "$resp" || return 1
  printf -v "$_out_var" '%s' "$resp"
}

# POST 실패 시 목록 폴링으로 이어갈 수 있는 응답인지 (비동기·게이트웨이 오류)
_ceph_file_post_defer_to_list_verify() {
  local resp="$1" http="${SAFE_CURL_HTTP_CODE:-}" rc
  case "$http" in
    502|503|504) return 0 ;;
  esac
  rc=$(safe_jq '.returnCode // .status // empty' "$resp")
  [[ "$rc" == CPH-500-* ]] && return 0
  return 1
}

# POST 실행 — 성공·defer·FAIL 분기 ($1=resp 변수명 $2=URL $3=body $4+=생성 결과 KV)
_ceph_file_post_or_defer() {
  local _out_var="$1" url="$2" body="$3"
  shift 3
  local resp rc msg
  local -a _defer_kv=()

  _CEPH_FILE_POST_DEFERRED=0
  declare -f ceph_http_prepare &>/dev/null && ceph_http_prepare
  if cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" \
    -X POST "$url" -d "$body"; then
    _ceph_file_require_create_rc "$resp" || return 1
    _ceph_file_emit_create_result "$resp" "$@"
  elif _ceph_file_post_defer_to_list_verify "$resp"; then
    _CEPH_FILE_POST_DEFERRED=1
    _defer_kv=("HTTP" "${SAFE_CURL_HTTP_CODE:-?}"
      "returnCode" "$(safe_jq '.returnCode // .status // empty' "$resp")")
    while (($# >= 2)); do
      _defer_kv+=("$1" "$2")
      shift 2
    done
    _defer_kv+=("Note" "POST 응답은 실패했으나 목록 확인으로 생성 여부를 검증합니다.")
    echo ""
    cb_step_emit_create_result_kv "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "${_defer_kv[@]}"
    echo ""
  else
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
    else
      cb_step_fail_after_safe_curl "$resp"
    fi
    return 1
  fi
  printf -v "$_out_var" '%s' "$resp"
  return 0
}

# 생성 결과 KV 블록 출력
_ceph_file_emit_create_result() {
  local resp="$1"
  shift
  cb_step_emit_create_result_kv "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
    "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$(_ceph_file_post_rc_display "$resp")" \
    "$@"
}

# ids.env File 섹션에 변수 추가
_ceph_file_ids_append() {
  ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_FILE" \
    _CEPH_FILE_IDS_HDR_DONE "$@"
}

# File 전용 디버그 (기본 OFF — CEPH_FILE_DEBUG=1 로 활성화)
_ceph_file_debug() {
  [[ "${CEPH_FILE_DEBUG:-0}" == "1" ]] || return 0
  printf '   [file] %s\n' "$*" >&2
}

# File 전용 생성 확인 폴링 (common poll 미사용 — 매 회차 출력·타임아웃)
# $1=리소스 제목 $2=이름 $3=check_fn $4=list GET URL
# 반환: 0=확인됨 1=미확인 FAIL 3=목록 조회 불가 FAIL(POST 성공 — 삭제용 ids 저장 대상)
_ceph_file_poll_present() {
  local resource_title="$1" name="$2" check_fn="$3" list_url="$4"
  local -i max="${CEPH_CREATE_VERIFY_MAX:-6}" interval="${CEPH_CREATE_VERIFY_INTERVAL_SEC:-10}"
  local -i max_sec=$((max * interval)) i elapsed=0 _rem exists_rc
  local -i saw_confirmed_absent=0
  local resp http st

  declare -f ceph_http_prepare &>/dev/null && ceph_http_prepare

  echo ""
  _cb_step_poll_print_header 0 "${resource_title} 생성 확인" "$max_sec" "$interval" "$name"
  _ceph_file_debug "version=$(_ceph_file_version_code) GET ${list_url}"

  for ((i = 1; i <= max; i++)); do
    resp="" http="?"
    export CB_STEP_SERVER_POLL_QUIET=1
    cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -X GET "$list_url" \
      --connect-timeout 10 --max-time 20 || true
    unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
    http="${SAFE_CURL_HTTP_CODE:-?}"
    _ceph_file_debug "#${i} HTTP=${http}"
    "$check_fn" "$resp" "$name" "$http"
    exists_rc=$?
    _ceph_file_debug "#${i} check=${exists_rc} (0=found 1=not-found 2=parse-fail)"

    if [[ $exists_rc -eq 0 ]]; then
      CB_STEP_POLL_TARGET_REACHED= _cb_step_emit_poll_target_reached "found in list" "$elapsed"
      echo ""
      return 0
    fi

    if [[ $exists_rc -eq 1 ]]; then
      saw_confirmed_absent=1
      st="not found"
    else
      st="checking list... (HTTP ${http})"
    fi
    _rem=$((max_sec - elapsed))
    (( _rem < 0 )) && _rem=0
    cb_step_emit_poll_wait_line "$_rem" "$st" "$elapsed"

    if (( i < max )); then
      sleep "$interval"
      elapsed=$((elapsed + interval))
    fi
  done

  echo ""
  # 목록이 한 번도 정상 응답하지 못한 경우 — POST 성공 기준으로 삭제용 ids 저장
  # (POST 자체가 defer된 경우는 생성 여부 불명이라 저장하지 않음)
  if (( saw_confirmed_absent == 0 )) && [[ "${_CEPH_FILE_POST_DEFERRED:-0}" != "1" ]]; then
    cb_step_fail_validate_here \
      "Message" "POST는 성공했지만 목록 확인에 실패했습니다." \
      "Note" "삭제를 위해 리소스명을 ids.ceph.env에 저장했습니다."
    return 3
  fi
  cb_step_fail_validate_here \
    "Message" "POST는 성공했지만 ${max_sec}초 내 목록에서 확인되지 않았습니다." \
    "Hint" "$(ceph_file_create_verify_fail_hint)"
  return 1
}

# 목록 폴링 확인·ids 저장·확인 PASS 출력
_ceph_file_finish_create_verify() {
  local resource_title="$1" name="$2" list_url="$3" check_fn="$4" pass_msg="$5"
  shift 5
  local -i _poll_rc=0

  _ceph_file_poll_present "$resource_title" "$name" "$check_fn" "$list_url" || _poll_rc=$?
  if (( _poll_rc == 3 )); then
    # 목록 조회 불가 — FAIL 유지, 삭제용으로 리소스명만 ids에 저장
    _ceph_file_ids_append "$@"
    _CEPH_FILE_POST_DEFERRED=0
    return 1
  fi
  (( _poll_rc != 0 )) && return 1
  _ceph_file_ids_append "$@"
  if [[ "${_CEPH_FILE_POST_DEFERRED:-0}" == "1" ]]; then
    cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "200" "Result" "$pass_msg" \
      "Note" "POST 응답 오류가 있었으나 리소스 생성은 확인됨"
    _CEPH_FILE_POST_DEFERRED=0
  else
    ceph_step_emit_list_verify_pass "$pass_msg"
  fi
  return 0
}

# 서브볼륨·그룹 POST body용 poolLayout 문자열
_ceph_file_pool_layout() {
  printf 'cephfs.%s.data' "$FILE_FS_NAME"
}

# 상위 단계 실패 시 하위 단계 SKIP ($1=필요 최소 level, $2=상위 리소스명, $3=생략 action)
_ceph_file_skip_if_upstream_failed() {
  local need_level="$1" upstream="$2" action="$3"
  if (( _CEPH_FILE_CREATE_OK_LEVEL < need_level )); then
    cb_step_skip_here \
      "Cause" "${upstream} 생성 실패" \
      "Action" "$action"
    return 0
  fi
  return 1
}

# ── try_step 단계 ─────────────────────────────────────────────────────────────

# CephFS 생성 POST 및 목록 확인 (INT-CEPH-015, 최대 360s — 비동기 반영)
_ceph_file_create_fs() {
  local resp body fs_name="$_CEPH_FILE_RUN_FS"
  local _saved_max="${CEPH_CREATE_VERIFY_MAX-}" _had_max="${CEPH_CREATE_VERIFY_MAX+x}"
  local _saved_iv="${CEPH_CREATE_VERIFY_INTERVAL_SEC-}" _had_iv="${CEPH_CREATE_VERIFY_INTERVAL_SEC+x}"
  local rc=0

  body=$("$JQ_CMD" -n \
    --arg name "$fs_name" \
    --argjson placement '{"count":"1"}' \
    '{
      name: $name,
      serviceSpec: { placement: $placement, unmanaged: false },
      unmanaged: false
    }')

  _ceph_file_post_or_defer resp "$DOMAIN/file/fs?provider=$PROVIDER_ID" "$body" \
    "Name" "$fs_name" || return 1

  export CEPH_CREATE_VERIFY_MAX="${CEPH_FILE_FS_CREATE_VERIFY_MAX:-36}"
  export CEPH_CREATE_VERIFY_INTERVAL_SEC="${CEPH_FILE_FS_CREATE_VERIFY_INTERVAL_SEC:-10}"
  FILE_FS_NAME="$fs_name"
  if _ceph_file_finish_create_verify "CephFS" "$fs_name" \
    "$(ceph_file_fs_list_url)" ceph_file_json_fs_in_list_response \
    "목록에서 CephFS 확인됨" FILE_FS_NAME; then
    _CEPH_FILE_CREATE_OK_LEVEL=1
    rc=0
  else
    unset FILE_FS_NAME 2>/dev/null || true
    FILE_FS_NAME=""
    rc=1
  fi

  if [[ "${_had_max}" == x ]]; then
    export CEPH_CREATE_VERIFY_MAX="$_saved_max"
  else
    unset CEPH_CREATE_VERIFY_MAX
  fi
  if [[ "${_had_iv}" == x ]]; then
    export CEPH_CREATE_VERIFY_INTERVAL_SEC="$_saved_iv"
  else
    unset CEPH_CREATE_VERIFY_INTERVAL_SEC
  fi
  return $rc
}

# 서브볼륨 그룹 생성 POST 및 목록 확인 (INT-CEPH-016)
_ceph_file_create_volgroup() {
  local pool resp body volgrp="$_CEPH_FILE_RUN_SUBVOL_GRP"

  _ceph_file_skip_if_upstream_failed 1 "파일시스템" "서브볼륨 그룹 생성 생략" && return 0

  pool=$(_ceph_file_pool_layout)
  body=$("$JQ_CMD" -n \
    --arg vol "$FILE_FS_NAME" --arg grp "$volgrp" --arg pl "$pool" \
    '{volName:$vol, groupName:$grp, gid:"", mode:"755", poolLayout:$pl, size:0, uid:""}')

  _ceph_file_post_or_defer resp "$DOMAIN/file/fs/subvolume/group?provider=$PROVIDER_ID" "$body" \
    "Name" "$volgrp" || return 1

  FILE_SUBVOL_GROUP_NAME="$volgrp"
  if _ceph_file_finish_create_verify "서브볼륨 그룹" "$volgrp" \
    "$(ceph_file_volgroup_list_url "$FILE_FS_NAME")" \
    ceph_file_json_volgroup_in_list_response \
    "목록에서 서브볼륨 그룹 확인됨" FILE_SUBVOL_GROUP_NAME; then
    _CEPH_FILE_CREATE_OK_LEVEL=2
    return 0
  fi
  unset FILE_SUBVOL_GROUP_NAME 2>/dev/null || true
  FILE_SUBVOL_GROUP_NAME=""
  return 1
}

# 서브볼륨 생성 POST 및 목록 확인 (INT-CEPH-016)
_ceph_file_create_subvol() {
  local pool group resp body subvol="$_CEPH_FILE_RUN_SUBVOL"

  _ceph_file_skip_if_upstream_failed 2 "서브볼륨 그룹" "서브볼륨 생성 생략" && return 0

  pool=$(_ceph_file_pool_layout)
  group="${FILE_SUBVOL_GROUP_NAME:-}"
  body=$("$JQ_CMD" -n \
    --arg vol "$FILE_FS_NAME" --arg grp "$group" --arg sub "$subvol" \
    --arg pl "$pool" \
    '{volName:$vol, groupName:$grp, subvolName:$sub, size:1073741824,
      uid:"", gid:"", mode:"755", poolLayout:$pl, namespaceIsolated:false}')

  _ceph_file_post_into resp "$DOMAIN/file/fs/subvolume?provider=$PROVIDER_ID" "$body" || return 1
  _ceph_file_emit_create_result "$resp" "Name" "$subvol"

  FILE_SUBVOL_NAME="$subvol"
  if _ceph_file_finish_create_verify "서브볼륨" "$subvol" \
    "$(ceph_file_subvol_list_url "$FILE_FS_NAME" "$group")" \
    ceph_file_json_subvol_in_list_response \
    "목록에서 서브볼륨 확인됨" FILE_SUBVOL_NAME; then
    _CEPH_FILE_CREATE_OK_LEVEL=3
    return 0
  fi
  unset FILE_SUBVOL_NAME 2>/dev/null || true
  FILE_SUBVOL_NAME=""
  return 1
}

# 서브볼륨 스냅샷 생성 POST 및 목록 확인 (INT-CEPH-016)
_ceph_file_create_snapshot() {
  local group resp body snap="$_CEPH_FILE_RUN_SNAP"

  _ceph_file_skip_if_upstream_failed 3 "서브볼륨" "스냅샷 생성 생략" && return 0

  group="${FILE_SUBVOL_GROUP_NAME:-}"
  body=$("$JQ_CMD" -n \
    --arg vol "$FILE_FS_NAME" \
    --arg grp "$group" \
    --arg sub "$FILE_SUBVOL_NAME" \
    --arg snap "$snap" \
    '{volName:$vol, groupName:$grp, subvolName:$sub, snapName:$snap}')

  _ceph_file_post_into resp "$DOMAIN/file/fs/subvolume/snapshot?provider=$PROVIDER_ID" "$body" || return 1
  _ceph_file_emit_create_result "$resp" "Snapshot" "$snap" "FileSystem" "$FILE_FS_NAME"

  FILE_SNAPSHOT_NAME="$snap"
  if _ceph_file_finish_create_verify "스냅샷" "$snap" \
    "$(ceph_file_subvol_snapshot_list_url "$FILE_FS_NAME" "$FILE_SUBVOL_NAME" "$group")" \
    ceph_file_json_snapshot_in_list_response \
    "목록에서 스냅샷 확인됨" FILE_SNAPSHOT_NAME; then
    _CEPH_FILE_CREATE_OK_LEVEL=4
    return 0
  fi
  unset FILE_SNAPSHOT_NAME 2>/dev/null || true
  FILE_SNAPSHOT_NAME=""
  return 1
}

# 서브볼륨 스냅샷 복제 POST 및 그룹 목록 확인 (INT-CEPH-016)
_ceph_file_create_snapshot_clone() {
  local group resp body clone="$_CEPH_FILE_RUN_CLONE"

  _ceph_file_skip_if_upstream_failed 4 "스냅샷" "스냅샷 복제 생략" && return 0

  group="${FILE_SUBVOL_GROUP_NAME:-}"
  body=$("$JQ_CMD" -n \
    --arg vol "$FILE_FS_NAME" \
    --arg grp "$group" \
    --arg sub "$FILE_SUBVOL_NAME" \
    --arg snap "$FILE_SNAPSHOT_NAME" \
    --arg clone "$clone" \
    '{
      volName: $vol,
      subvolName: $sub,
      snapName: $snap,
      cloneName: $clone,
      groupName: $grp,
      targetGroupName: $grp
    }')

  _ceph_file_post_into resp "$(ceph_file_subvol_snapshot_clone_url)" "$body" || return 1
  _ceph_file_emit_create_result "$resp" \
    "Clone" "$clone" "Snapshot" "$FILE_SNAPSHOT_NAME" "FileSystem" "$FILE_FS_NAME"

  FILE_CLONE_NAME="$clone"
  _ceph_file_finish_create_verify "스냅샷 복제" "$clone" \
    "$(ceph_file_subvol_group_get_url "$FILE_FS_NAME" "$group")" \
    ceph_file_json_clone_in_list_response \
    "그룹 목록에서 스냅샷 복제(Clone) 확인됨" FILE_CLONE_NAME
}

# ── 진입점 ───────────────────────────────────────────────────────────────────

create_file_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()
  local TS prefix

  # 리소스명 생성 (cb_res_prefix + YYYYMMDDHHMM)
  TS=$(date +%Y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  _CEPH_FILE_IDS_HDR_DONE=0
  _CEPH_FILE_CREATE_OK_LEVEL=0
  _CEPH_FILE_RUN_FS="${prefix}fs-${TS}"
  _CEPH_FILE_RUN_SUBVOL_GRP="${prefix}volgrp-${TS}"
  _CEPH_FILE_RUN_SUBVOL="${prefix}vol-${TS}"
  _CEPH_FILE_RUN_SNAP="${prefix}snap-${TS}"
  _CEPH_FILE_RUN_CLONE="${prefix}snap-clone-${TS}"

  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/create/ceph_create_file_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  # 인증 토큰 확인·갱신
  [[ "${CB_CREATE_VERBOSE_TOKEN:-${PRECONDITIONS_VERBOSE_TOKEN:-false}}" != "true" ]] && export TOKEN_QUIET=1
  if ! CB_COMMON_QUIET=1 ceph_ensure_token_and_curl_opts refresh_or_issue; then
    cb_step_fail_reason "-" "${CEPH_CREATE_TITLE_FILE}" "토큰 확인 실패" \
      "인증 정보를 확인한 후 [5] File을 다시 실행하세요."
    ceph_step_log_end
    return 1
  fi

  ceph_step_source_try_step
  if declare -F ceph_tc_report_begin >/dev/null 2>&1; then
    ceph_tc_report_begin file || return $?
  fi

  # 생성 목록 확인 폴링 (60s = 6×10s, CephFS만 360s = 36×10s)
  export CEPH_CREATE_VERIFY_MAX="${CEPH_CREATE_VERIFY_MAX:-6}"
  export CEPH_CREATE_VERIFY_INTERVAL_SEC="${CEPH_CREATE_VERIFY_INTERVAL_SEC:-10}"

  echo "▶ ${CEPH_CREATE_TITLE_FILE} — ceph_create_file.sh"
  ui_divider thick
  echo ""

  try_step "INT-CEPH-015" "CephFS 파일시스템 생성" _ceph_file_create_fs
  try_step "INT-CEPH-015" "CephFS 서브볼륨 그룹 생성" _ceph_file_create_volgroup
  try_step "INT-CEPH-015" "CephFS 서브볼륨 생성" _ceph_file_create_subvol
  try_step "INT-CEPH-016" "CephFS 스냅샷 생성" _ceph_file_create_snapshot
  try_step "INT-CEPH-016" "CephFS 스냅샷 복제" _ceph_file_create_snapshot_clone

  if declare -F ceph_tc_report_finish >/dev/null 2>&1; then
    ceph_tc_report_finish
  fi
  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_CREATE_TITLE_FILE" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_file_resources"
fi
