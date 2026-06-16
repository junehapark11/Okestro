#!/bin/bash
# Ceph (SDS+) 시나리오 실행 프레임워크 — Contrabass cb_step_* / try_step 연동
# 선행: ceph_common.sh (ceph_http_prepare, ENV_FILE, _ROOT)

if [[ "${CEPH_STEP_LOADED:-}" == "true" ]]; then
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
if ! declare -f cb_delete_skip_no_ids &>/dev/null; then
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

# 삭제: 파일/섹션 없으면 Contrabass cb_delete_skip_no_ids 와 동일 SKIP (1 반환)
ceph_delete_guard_ids_section() {
  local title="$1" marker="$2" hint="${3:-생성을 먼저 실행하세요.}"
  local f="${CEPH_IDS_FILE:-${IDS_FILE:-}}"

  if [[ ! -f "$f" ]]; then
    cb_delete_skip_no_ids "-" "$title" \
      "ids.ceph.env 파일이 존재하지 않습니다." "$hint"
    return 1
  fi

  if _ceph_ids_file_has_sections "$f"; then
    if ! cb_ids_source_latest_section "$f" "$marker"; then
      cb_delete_skip_no_ids "-" "$title" \
        "ids에 해당 블록이 없습니다." "$hint"
      return 1
    fi
    return 0
  fi

  # legacy flat ids.ceph.env
  # shellcheck source=/dev/null
  source "$f"
  return 0
}

export CEPH_STEP_LOADED="true"
