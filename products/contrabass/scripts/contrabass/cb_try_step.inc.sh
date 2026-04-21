# try_step: API 단계 실행(생성·삭제 등 공통). *resources() 내부에서만 source —
# local total/success/fail/failed_steps 와 같은 스코프 필요.
# 인자: (tc_id step_title cmd…) 또는 (step_title cmd…) — 후자는 tc_id 가 "-" 로 처리
# 선행: SCRIPT_DIR, _ROOT, ui_divider, cb_token_refresh.sh

_cb_try_step_reload_curl_opts() {
  source "$_ROOT/config/env.sh"
  export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID AUTH_COOKIE
  CURL_OPTS=(
    -ks
    -H "Content-Type: application/json"
    -H "X-Project-Id: $PROJECT_ID"
    -H "X-Provider-Id: $PROVIDER_ID"
  )
  if [[ -n "$ACCESS_TOKEN" ]]; then
    CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
  elif [[ -n "$AUTH_COOKIE" ]]; then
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
  ui_divider thin
  echo "📦 [$tc_id] $step_title"
  ui_divider thin
  ((total++))

  # CB_CREATE_VERBOSE_TOKEN=true 권장. 구형: PRECONDITIONS_VERBOSE_TOKEN
  local verbose_token="${CB_CREATE_VERBOSE_TOKEN:-${PRECONDITIONS_VERBOSE_TOKEN:-false}}"
  if [[ "$verbose_token" == "true" ]]; then
    unset TOKEN_QUIET TOKEN_LOG_QUIET 2>/dev/null || true
  else
    export TOKEN_QUIET=1
  fi
  if ! bash "$SCRIPT_DIR/cb_token_refresh.sh" ensure_valid_token; then
    echo "❌ FAIL | $tc_id | $step_title"
    echo "   원인: 토큰 확인 실패"
    ((fail++))
    if [[ "$tc_id" == "-" ]]; then
      failed_steps+=("$step_title")
    else
      failed_steps+=("[$tc_id] $step_title")
    fi
    echo ""
    return 1
  fi
  _cb_try_step_reload_curl_opts

  if [[ -z "$ACCESS_TOKEN" || "$ACCESS_TOKEN" == "" ]] && [[ -z "$AUTH_COOKIE" ]]; then
    echo "❌ 토큰이 비어있음, 새로운 토큰 발급 시도..."
    if bash "$SCRIPT_DIR/cb_token_refresh.sh" issue; then
      _cb_try_step_reload_curl_opts
    else
      echo "❌ FAIL | $tc_id | $step_title"
      echo "   원인: 토큰 발급 실패"
      ((fail++))
      if [[ "$tc_id" == "-" ]]; then
        failed_steps+=("$step_title")
      else
        failed_steps+=("[$tc_id] $step_title")
      fi
      echo ""
      return 1
    fi
  fi

  export CB_TRY_STEP_TC_ID="$tc_id"
  export CB_TRY_STEP_TITLE="$step_title"

  if "$@"; then
    ((success++))
  else
    ((fail++))
    if [[ "$tc_id" == "-" ]]; then
      failed_steps+=("$step_title")
    else
      failed_steps+=("[$tc_id] $step_title")
    fi
  fi

  echo ""
}
