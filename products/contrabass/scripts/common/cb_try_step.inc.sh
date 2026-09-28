# try_step: API 단계 실행(생성·삭제 등 공통). *resources() 내부에서만 source —
# local total/success/fail/skip/failed_steps 와 같은 스코프 필요.
# 인자: (tc_id step_title cmd…) 또는 (step_title cmd…) — 후자는 tc_id 가 "-" 로 처리
# 선행: CB_COMMON_DIR, _ROOT, ui_divider, cb_token_refresh.sh
# 토큰 실패 시 cb_step_fail_reason 사용(선택): cb_step_report.inc.sh 한 번 source

_CB_TRY_COMMON_DIR="${CB_COMMON_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"

_cb_try_step_source_report_once() {
  [[ "$(type -t cb_step_fail_reason 2>/dev/null)" == function ]] && return 0
  [[ "${_CB_TRY_STEP_REPORT_LOADED:-}" == "1" ]] && return 0
  [[ -n "${_CB_TRY_COMMON_DIR:-}" && -f "$_CB_TRY_COMMON_DIR/cb_step_report.inc.sh" ]] || return 0
  # shellcheck source=/dev/null
  source "$_CB_TRY_COMMON_DIR/cb_step_report.inc.sh" || return 0
  _CB_TRY_STEP_REPORT_LOADED=1
}

_cb_try_step_invoke_tc_report_hook() {
  [[ "${CB_TRY_STEP_SKIP_TC_REPORT:-}" == "1" ]] && return 0
  declare -F cb_try_step_tc_report_hook >/dev/null 2>&1 || return 0
  cb_try_step_tc_report_hook "$@"
}

_cb_try_step_header_label() {
  local tc="${1:--}"
  local title="${2:-}"
  # TC 없이 AT만 지정 (예: [26] AT-DEL-ALL) — 헤더에 AT만 표시
  if [[ "$tc" == "-" && -n "${CB_TRY_STEP_AT_ID:-}" ]]; then
    printf '%s' "$CB_TRY_STEP_AT_ID"
    return 0
  fi
  if declare -F cb_tc_lookup_step >/dev/null 2>&1 && cb_tc_lookup_step "$tc" "$title" 2>/dev/null; then
    local at="${CB_TC_LOOKUP_AT:-}"
    if [[ -n "$at" ]]; then
      if [[ "$tc" == "-" ]]; then
        printf '%s' "$at"
        return 0
      fi
      printf '%s · %s' "$at" "$tc"
      return 0
    fi
  fi
  printf '%s' "$tc"
}

_cb_try_step_reload_curl_opts() {
  if declare -F ceph_reload_env_and_curl_opts >/dev/null 2>&1; then
    ceph_reload_env_and_curl_opts
    return 0
  fi
  if declare -F cb_reload_env_and_curl_opts >/dev/null 2>&1; then
    cb_reload_env_and_curl_opts
    return 0
  fi
  # cb_common 미로드 시 최소 폴백
  # shellcheck source=/dev/null
  [[ -f "${ENV_FILE:-${CB_CONFIG_DIR:-${_ROOT}/config}/env.sh}" ]] && source "${ENV_FILE:-${CB_CONFIG_DIR:-${_ROOT}/config}/env.sh}"
  export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID PROVIDER_ID AUTH_COOKIE
  CURL_OPTS=(-ks -H "Content-Type: application/json" -H "X-Project-Id: ${PROJECT_ID:-}" -H "X-Provider-Id: ${PROVIDER_ID:-}")
  if [[ -n "${ACCESS_TOKEN:-}" ]]; then
    CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
  elif [[ -n "${AUTH_COOKIE:-}" ]]; then
    CURL_OPTS+=(-H "Cookie: $AUTH_COOKIE")
  fi
}

try_step() {
  local tc_id="-"
  local step_title=""
  if [[ $# -ge 3 ]]; then
    tc_id="$1"
    step_title="$2"
    shift 2
  else
    step_title="$1"
    shift
  fi
  local _cb_try_step_lbl
  _cb_try_step_lbl="$(_cb_try_step_header_label "$tc_id" "$step_title")"
  if [[ "${CB_STEP_SKIP_TRY_STEP_HEADER:-}" == "1" ]]; then
    :
  elif [[ "${CB_STEP_SKIP_LEADING_DIVIDER:-}" == "1" ]]; then
    unset CB_STEP_SKIP_LEADING_DIVIDER
    echo "📦 [$_cb_try_step_lbl] $step_title"
    ui_divider thin
    export _CB_LINE_ENDED_WITH_NEWLINE=1
  else
    ui_divider thin
    echo "📦 [$_cb_try_step_lbl] $step_title"
    ui_divider thin
    export _CB_LINE_ENDED_WITH_NEWLINE=1
  fi
  ((total++))

  unset CB_STEP_LAST_FAIL_NOTE 2>/dev/null || true

  _cb_try_step_source_report_once

  # CB_CREATE_VERBOSE_TOKEN=true 권장. 구형: PRECONDITIONS_VERBOSE_TOKEN
  local verbose_token="${CB_CREATE_VERBOSE_TOKEN:-${PRECONDITIONS_VERBOSE_TOKEN:-false}}"
  if [[ "$verbose_token" == "true" ]]; then
    unset TOKEN_QUIET TOKEN_LOG_QUIET 2>/dev/null || true
  else
    export TOKEN_QUIET=1
  fi
  if ! bash "$_CB_TRY_COMMON_DIR/cb_token_refresh.sh" ensure_valid_token; then
    if [[ "$(type -t cb_step_fail_reason 2>/dev/null)" == function ]]; then
      cb_step_fail_reason "$tc_id" "$step_title" "토큰 확인 실패" \
        "cb_token_refresh.sh ensure_valid_token 실패 (로그 참조)"
    else
      echo "❌ FAIL | $(_cb_step_status_line_suffix "$tc_id" "$step_title")"
      echo "   원인: 토큰 확인 실패"
      echo ""
    fi
    ((fail++))
    if [[ "$tc_id" == "-" && -n "${CB_TRY_STEP_AT_ID:-}" ]]; then
      failed_steps+=("[${CB_TRY_STEP_AT_ID}] $step_title")
    elif [[ "$tc_id" == "-" ]]; then
      failed_steps+=("$step_title")
    else
      failed_steps+=("[$tc_id] $step_title")
    fi
    export CB_TRY_STEP_TC_ID="$tc_id"
    export CB_TRY_STEP_TITLE="$step_title"
    _cb_try_step_invoke_tc_report_hook "$tc_id" "$step_title" 1 "토큰 확인 실패"
    echo ""
    return 1
  fi
  _cb_try_step_reload_curl_opts

  if [[ -z "$ACCESS_TOKEN" || "$ACCESS_TOKEN" == "" ]] && [[ -z "$AUTH_COOKIE" ]]; then
    echo "❌ 토큰이 비어있음, 새로운 토큰 발급 시도..."
    if bash "$_CB_TRY_COMMON_DIR/cb_token_refresh.sh" issue; then
      _cb_try_step_reload_curl_opts
    else
      if [[ "$(type -t cb_step_fail_reason 2>/dev/null)" == function ]]; then
        cb_step_fail_reason "$tc_id" "$step_title" "토큰 발급 실패" \
          "cb_token_refresh.sh issue 실패 (로그 참조)"
      else
        echo "❌ FAIL | $(_cb_step_status_line_suffix "$tc_id" "$step_title")"
        echo "   원인: 토큰 발급 실패"
        echo ""
      fi
      ((fail++))
      if [[ "$tc_id" == "-" && -n "${CB_TRY_STEP_AT_ID:-}" ]]; then
        failed_steps+=("[${CB_TRY_STEP_AT_ID}] $step_title")
      elif [[ "$tc_id" == "-" ]]; then
        failed_steps+=("$step_title")
      else
        failed_steps+=("[$tc_id] $step_title")
      fi
      export CB_TRY_STEP_TC_ID="$tc_id"
      export CB_TRY_STEP_TITLE="$step_title"
      _cb_try_step_invoke_tc_report_hook "$tc_id" "$step_title" 1 "토큰 발급 실패"
      echo ""
      return 1
    fi
  fi

  export CB_TRY_STEP_TC_ID="$tc_id"
  export CB_TRY_STEP_TITLE="$step_title"
  unset CB_TRY_STEP_IS_SKIP 2>/dev/null || true

  local _cb_try_step_st=1
  if "$@"; then
    if [[ "${CB_TRY_STEP_IS_SKIP:-}" == "1" ]]; then
      ((skip++))
      unset CB_TRY_STEP_IS_SKIP 2>/dev/null || true
    else
      ((success++))
    fi
    _cb_try_step_st=0
  else
    ((fail++))
    if [[ "$tc_id" == "-" && -n "${CB_TRY_STEP_AT_ID:-}" ]]; then
      failed_steps+=("[${CB_TRY_STEP_AT_ID}] $step_title")
    elif [[ "$tc_id" == "-" ]]; then
      failed_steps+=("$step_title")
    else
      failed_steps+=("[$tc_id] $step_title")
    fi
  fi
  local _tc_report_note=""
  if [[ "$_cb_try_step_st" -ne 0 ]]; then
    _tc_report_note="${CB_STEP_LAST_FAIL_NOTE:-}"
    [[ -z "$_tc_report_note" ]] && _tc_report_note="단계 실패 (상세 없음)"
  fi
  _cb_try_step_invoke_tc_report_hook "$tc_id" "$step_title" "$_cb_try_step_st" "$_tc_report_note"

  if [[ "${CB_STEP_SKIP_TRY_STEP_HEADER:-}" != "1" ]]; then
    echo ""
  fi
}
