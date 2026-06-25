#!/bin/bash
# Ceph (SDS+) 생성·삭제 시나리오 공통 — Contrabass cb_step_* / try_step 연동
# 선행: ceph_common.sh (ceph_http_prepare, ENV_FILE, _ROOT)

if [[ "${CEPH_STEP_COMMON_LOADED:-}" == "true" ]] && declare -f ceph_step_log_begin &>/dev/null; then
  return 0 2>/dev/null || exit 0
fi

_CEPH_STEP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_CEPH_STEP_ROOT="${CEPH_ROOT:-${PROJECT_ROOT:-${CB_ROOT:-$(dirname "$(dirname "$_CEPH_STEP_DIR")")}}}"
CEPH_ROOT="${CEPH_ROOT:-$_CEPH_STEP_ROOT}"
CB_ROOT="${CB_ROOT:-$_CEPH_STEP_ROOT}"
SCRIPTS_COMMON="${SCRIPTS_COMMON:-$_CEPH_STEP_DIR}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$SCRIPTS_COMMON}"
ENV_FILE="${ENV_FILE:-$CEPH_ROOT/config/env.sh}"
export CEPH_ROOT CB_ROOT SCRIPTS_COMMON CB_COMMON_DIR ENV_FILE
export CB_STEP_PRODUCT_LABEL="${CB_STEP_PRODUCT_LABEL:-CEPH (SDS+)}"
export TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-$ENV_FILE}"

# cb_try_step.inc.sh 가 cb_token_refresh.sh 를 찾을 경로
_CB_TRY_COMMON_DIR="$CB_COMMON_DIR"

if ! declare -f ui_divider &>/dev/null; then
  _CEPH_STEP_LIB="${LIB_ROOT:-$(cd "$_CEPH_STEP_ROOT/../../lib" 2>/dev/null && pwd)}"
  # shellcheck source=/dev/null
  [[ -f "$_CEPH_STEP_LIB/ui.sh" ]] && source "$_CEPH_STEP_LIB/ui.sh"
  unset _CEPH_STEP_LIB
fi

if ! declare -f cb_step_log_init &>/dev/null; then
  # shellcheck source=/dev/null
  [[ -f "$SCRIPTS_COMMON/cb_step_common.sh" ]] && source "$SCRIPTS_COMMON/cb_step_common.sh"
fi
if ! declare -f cb_delete_abort_no_ids &>/dev/null; then
  # shellcheck source=/dev/null
  [[ -f "$SCRIPTS_COMMON/cb_step_report.inc.sh" ]] && source "$SCRIPTS_COMMON/cb_step_report.inc.sh"
fi

# Ceph API 호출용 PROVIDER_ID 런타임 별칭 (env.sh PROVIDER_ID는 Contrabass 전용)
ceph_apply_runtime_provider_alias() {
  if [[ -n "${CEPH_PROVIDER_ID:-}" ]]; then
    export PROVIDER_ID="$CEPH_PROVIDER_ID"
  fi
}

# env 재로드 + Ceph CURL_OPTS (X-Project-Id 없음, ceph_http_prepare 위임)
ceph_reload_env_and_curl_opts() {
  if [[ -f "$ENV_FILE" ]]; then
    # shellcheck source=/dev/null
    source "$ENV_FILE"
  fi
  export DOMAIN="${CEPH_DOMAIN:-$DOMAIN}"
  ceph_apply_runtime_provider_alias
  if declare -f ceph_http_prepare &>/dev/null; then
    ceph_http_prepare
  elif declare -f build_curl_opts &>/dev/null; then
    build_curl_opts
    declare -f http_append_cmp_session_headers &>/dev/null && http_append_cmp_session_headers
  fi
}

# Contrabass cb_ensure_token_and_curl_opts 위임 + Ceph CURL_OPTS (X-Project-Id 없음)
# mode: ensure_valid_token (기본) | refresh_or_issue | issue(→refresh_or_issue)
ceph_ensure_token_and_curl_opts() {
  local mode="${1:-ensure_valid_token}"
  local _cb_mode="$mode"
  [[ "$_cb_mode" == "issue" ]] && _cb_mode="refresh_or_issue"

  if ! declare -f cb_ensure_token_and_curl_opts &>/dev/null; then
    CB_COMMON_QUIET=1
    # shellcheck source=/dev/null
    source "$SCRIPTS_COMMON/cb_common.sh"
  fi

  if ! cb_ensure_token_and_curl_opts "$_cb_mode"; then
    return 1
  fi
  ceph_reload_env_and_curl_opts
  return 0
}

# API 호출 전 env·토큰·CURL 1회 준비 (create/delete 시작부)
ceph_prepare_api_env() {
  local mode="${1:-refresh_or_issue}"
  echo ""
  echo "🔄 [TOKEN] 토큰 확인/갱신 중..."
  ceph_ensure_token_and_curl_opts "$mode"
}

# 로그 tee 시작 (PR4-B)
ceph_step_log_begin() {
  local log_file="${1:?log file}"
  mkdir -p "$(dirname "$log_file")"
  cb_step_log_init "$log_file"
  cb_step_log_open "$log_file" stderr
}

# 로그 tee 종료
ceph_step_log_end() {
  cb_step_log_restore_stdout
}

# 대화형 입력 등으로 tee 일시 중지 후 동일 로그 파일에 재개 (cb_step_log_init 생략)
ceph_step_log_resume() {
  local log_file="${1:?log file}"
  cb_step_log_open "$log_file" stderr
}

# try_step 소스 (*resources 함수 내부, total/success/fail/failed_steps 스코프 필요)
ceph_step_source_try_step() {
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_try_step.inc.sh"
}

# ── ids.ceph.env (Contrabass cb_ids_* 직접 사용, ceph_ids.sh 없음) ─────────────

_ceph_ids_file_has_sections() {
  local f="${1:-${CEPH_IDS_FILE:-${IDS_FILE:-}}}"
  [[ -f "$f" ]] || return 1
  local _m
  for _m in "${CEPH_IDS_ALL_MARKERS[@]}"; do
    grep -Fq "$_m" "$f" 2>/dev/null && return 0
  done
  return 1
}

_ceph_ids_flat_drop_exports() {
  local f="${1:?ids file}"
  shift
  [[ -f "$f" && $# -gt 0 ]] || return 0
  local _tmp _v _line
  _tmp="$(mktemp "${f}.ceph_flat.XXXXXX" 2>/dev/null)" || _tmp="${f}.ceph_flat.$$"
  : > "$_tmp"
  while IFS= read -r _line || [[ -n "$_line" ]]; do
    local _skip=0 _v
    for _v in "$@"; do
      if [[ "$_line" == "export ${_v}="* ]]; then
        _skip=1
        break
      fi
    done
    [[ "$_skip" -eq 1 ]] && continue
    printf '%s\n' "$_line" >> "$_tmp"
  done < "$f"
  mv -f "$_tmp" "$f"
  for _v in "$@"; do
    unset -v "$_v" 2>/dev/null || true
  done
}

# Block 등 교차 의존: 카테고리별 최신 섹션 merge (레거시 flat이면 전체 source)
ceph_reload_ids_merged() {
  local f="${CEPH_IDS_FILE:-${IDS_FILE:-}}"
  [[ -f "$f" ]] || return 0
  if ! _ceph_ids_file_has_sections "$f"; then
    # shellcheck source=/dev/null
    source "$f"
    return 0
  fi
  local _m
  for _m in "${CEPH_IDS_ALL_MARKERS[@]}"; do
    cb_ids_source_latest_section "$f" "$_m" 2>/dev/null || true
  done
}

# 생성 run 종료 시 섹션 append (레거시 cluster/block 등; 값 있는 변수만)
ceph_append_ids_section() {
  local marker="${1:?section marker}"
  shift
  local ids_file="${CEPH_IDS_FILE:-${IDS_FILE:-}}"
  [[ -n "$ids_file" ]] || return 0
  mkdir -p "$(dirname "$ids_file")"
  local var _v
  echo "" >> "$ids_file"
  echo "# ----------------------------------------------------------------------" >> "$ids_file"
  echo "# ${marker} $(date '+%Y-%m-%d %H:%M:%S')" >> "$ids_file"
  for var in "$@"; do
    _v="${!var-}"
    [[ -z "$_v" ]] && continue
    printf 'export %s=%q\n' "$var" "$_v" >> "$ids_file"
  done
}

# 생성 run 중 섹션 헤더 1회 + 변수 export append ($2=헤더 완료 플래그 변수명)
ceph_append_ids_exports_incremental() {
  local marker="${1:?section marker}"
  local header_flag_name="${2:?header flag var name}"
  shift 2
  local ids_file="${CEPH_IDS_FILE:-${IDS_FILE:-}}"
  [[ -n "$ids_file" ]] || return 0
  local var _v
  mkdir -p "$(dirname "$ids_file")"
  if [[ "${!header_flag_name:-0}" -eq 0 ]]; then
    echo "" >> "$ids_file"
    echo "# ----------------------------------------------------------------------" >> "$ids_file"
    echo "# ${marker} $(date '+%Y-%m-%d %H:%M:%S')" >> "$ids_file"
    printf -v "$header_flag_name" '%s' 1
  fi
  for var in "$@"; do
    _v="${!var-}"
    [[ -z "$_v" ]] && continue
    printf 'export %s=%q\n' "$var" "$_v" >> "$ids_file"
  done
}

# 삭제 성공 export 제거 + 빈 섹션 정리
ceph_remove_ids_exports() {
  local marker="${1:?section marker}"
  shift
  local ids_file="${CEPH_IDS_FILE:-${IDS_FILE:-}}"
  [[ -n "$ids_file" && -f "$ids_file" && $# -gt 0 ]] || return 0
  if ! _ceph_ids_file_has_sections "$ids_file"; then
    _ceph_ids_flat_drop_exports "$ids_file" "$@"
    return 0
  fi
  cb_ids_remove_from_latest_section "$ids_file" "$marker" "$@"
  cb_ids_cleanup_latest_section_if_empty "$ids_file" "$marker"
}

# ── 삭제 반영 확인 (list GET 폴링 · Contrabass cb_step_poll_* 출력) ─────────────
# $1=리소스 표시명 $2=Name $3=list GET URL
# $4=판정 함수 — 인자 resp name http [field] → 0=목록에 있음, 1=없음(삭제됨), 2=조회 불가
# CEPH_DELETE_VERIFY_MAX / CEPH_DELETE_VERIFY_INTERVAL_SEC (cluster pool 기본 6×5s=30s)
# CEPH_DELETE_VERIFY_POLL_LINE_MIN_INTERVAL — 진행 로그 간격(기본 max 30s이면 10s, 그 외 30s)
ceph_step_poll_until_absent() {
  local resource_title="$1" name="$2" list_url="$3"
  local check_fn="${4:?check_fn}"
  local resp http st="-"
  local -i max="${CEPH_DELETE_VERIFY_MAX:-${CEPH_CLUSTER_DELETE_VERIFY_MAX:-6}}"
  local -i interval="${CEPH_DELETE_VERIFY_INTERVAL_SEC:-${CEPH_CLUSTER_DELETE_VERIFY_INTERVAL_SEC:-5}}"
  local -i max_sec=$((max * interval))
  local -i i elapsed=0 _rem exists_rc
  local _saved_poll_line_min_iv _had_poll_line_min_iv _poll_line_min

  _saved_poll_line_min_iv="${CB_STEP_POLL_LINE_MIN_INTERVAL-}"
  _had_poll_line_min_iv="${CB_STEP_POLL_LINE_MIN_INTERVAL+x}"
  _poll_line_min="${CEPH_DELETE_VERIFY_POLL_LINE_MIN_INTERVAL:-${CEPH_CLUSTER_DELETE_VERIFY_POLL_LINE_MIN_INTERVAL:-}}"
  if [[ -z "$_poll_line_min" || ! "$_poll_line_min" =~ ^[0-9]+$ || $_poll_line_min -le 0 ]]; then
    if (( max_sec <= 30 )); then
      _poll_line_min=10
    else
      _poll_line_min=30
    fi
  fi
  export CB_STEP_POLL_LINE_MIN_INTERVAL="$_poll_line_min"

  _ceph_poll_until_absent_restore_poll_line_iv() {
    if [[ "${_had_poll_line_min_iv}" == x ]]; then
      export CB_STEP_POLL_LINE_MIN_INTERVAL="$_saved_poll_line_min_iv"
    else
      unset CB_STEP_POLL_LINE_MIN_INTERVAL
    fi
  }
  trap '_ceph_poll_until_absent_restore_poll_line_iv' RETURN

  _cb_step_poll_print_header 0 "${resource_title} 삭제 확인" "$max_sec" "$interval" "$name"

  cb_step_poll_progress_init
  for ((i = 1; i <= max; i++)); do
    resp=""
    export CB_STEP_SERVER_POLL_QUIET=1
    cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -X GET "$list_url" || true
    unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
    http="${SAFE_CURL_HTTP_CODE:-?}"

    "$check_fn" "$resp" "$name" "$http"
    exists_rc=$?

    if [[ $exists_rc -eq 1 ]]; then
      CB_STEP_POLL_TARGET_REACHED= _cb_step_emit_poll_target_reached "deleted" "$elapsed"
      return 0
    fi

    if [[ $exists_rc -eq 0 ]]; then
      st="still exists"
    else
      st="list query pending (HTTP ${http})"
    fi

    _rem=$((max_sec - elapsed))
    (( _rem < 0 )) && _rem=0
    cb_step_poll_progress_maybe_emit "$_rem" "$st" "$elapsed"

    if (( i < max )); then
      sleep "$interval"
      elapsed=$((elapsed + interval))
    fi
  done

  cb_step_fail_validate_here \
    "Message" "DELETE는 성공했지만 ${max_sec}초 내 목록에서 제거되지 않았습니다." \
    "Hint" "Pool 사용 여부 및 클러스터 상태를 확인하세요."
  return 1
}

# 생성 반영 확인 — list GET 폴링 (목록에 나타날 때까지)
# $1=리소스 표시명 $2=Name $3=list GET URL $4=판정 함수 (0=있음, 1=없음, 2=조회 불가)
# CEPH_CREATE_VERIFY_MAX / CEPH_CREATE_VERIFY_INTERVAL_SEC (cluster pool 기본 6×5s=30s)
# CEPH_CREATE_VERIFY_POLL_LINE_MIN_INTERVAL — 진행 로그 간격(기본 max 30s이면 10s, 그 외 30s)
ceph_step_poll_until_present() {
  local resource_title="$1" name="$2" list_url="$3"
  local check_fn="${4:?check_fn}"
  local resp http st="-"
  local -i max="${CEPH_CREATE_VERIFY_MAX:-${CEPH_CLUSTER_CREATE_VERIFY_MAX:-6}}"
  local -i interval="${CEPH_CREATE_VERIFY_INTERVAL_SEC:-${CEPH_CLUSTER_CREATE_VERIFY_INTERVAL_SEC:-5}}"
  local -i max_sec=$((max * interval))
  local -i i elapsed=0 _rem exists_rc
  local _saved_poll_line_min_iv _had_poll_line_min_iv _poll_line_min

  _saved_poll_line_min_iv="${CB_STEP_POLL_LINE_MIN_INTERVAL-}"
  _had_poll_line_min_iv="${CB_STEP_POLL_LINE_MIN_INTERVAL+x}"
  _poll_line_min="${CEPH_CREATE_VERIFY_POLL_LINE_MIN_INTERVAL:-${CEPH_CLUSTER_CREATE_VERIFY_POLL_LINE_MIN_INTERVAL:-}}"
  if [[ -z "$_poll_line_min" || ! "$_poll_line_min" =~ ^[0-9]+$ || $_poll_line_min -le 0 ]]; then
    if (( max_sec <= 30 )); then
      _poll_line_min=10
    else
      _poll_line_min=30
    fi
  fi
  export CB_STEP_POLL_LINE_MIN_INTERVAL="$_poll_line_min"

  _ceph_poll_until_present_restore_poll_line_iv() {
    if [[ "${_had_poll_line_min_iv}" == x ]]; then
      export CB_STEP_POLL_LINE_MIN_INTERVAL="$_saved_poll_line_min_iv"
    else
      unset CB_STEP_POLL_LINE_MIN_INTERVAL
    fi
  }
  trap '_ceph_poll_until_present_restore_poll_line_iv' RETURN

  _cb_step_poll_print_header 0 "${resource_title} 생성 확인" "$max_sec" "$interval" "$name"

  cb_step_poll_progress_init
  for ((i = 1; i <= max; i++)); do
    resp=""
    export CB_STEP_SERVER_POLL_QUIET=1
    cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -X GET "$list_url" || true
    unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
    http="${SAFE_CURL_HTTP_CODE:-?}"

    "$check_fn" "$resp" "$name" "$http"
    exists_rc=$?

    if [[ $exists_rc -eq 0 ]]; then
      CB_STEP_POLL_TARGET_REACHED= _cb_step_emit_poll_target_reached "found in list" "$elapsed"
      return 0
    fi

    if [[ $exists_rc -eq 1 ]]; then
      st="not found"
    else
      st="list query pending (HTTP ${http})"
    fi

    _rem=$((max_sec - elapsed))
    (( _rem < 0 )) && _rem=0
    cb_step_poll_progress_maybe_emit "$_rem" "$st" "$elapsed"

    if (( i < max )); then
      sleep "$interval"
      elapsed=$((elapsed + interval))
    fi
  done

  cb_step_fail_validate_here \
    "Message" "POST는 성공했지만 ${max_sec}초 내 목록에서 확인되지 않았습니다." \
    "Hint" "PG 한도 및 클러스터 상태를 확인하세요."
  return 1
}

export CEPH_STEP_COMMON_LOADED="true"
