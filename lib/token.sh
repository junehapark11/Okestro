#!/bin/bash
# Contrabass·Viola 공용 토큰 라이브러리 (TOKEN_QUIET·TOKEN_VERBOSE·세션 구분 지원)

# 재로드 방지
if [[ "${LIB_TOKEN_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export LIB_TOKEN_LOADED="true"
TOKEN_REFRESH_INTERVAL="${TOKEN_REFRESH_INTERVAL:-480}"
TOKEN_EXPIRY_BUFFER_SEC="${TOKEN_EXPIRY_BUFFER_SEC:-180}"
TOKEN_RETRY_DELAY_SEC="${TOKEN_RETRY_DELAY_SEC:-60}"
TOKEN_CONNECT_TIMEOUT="${TOKEN_CONNECT_TIMEOUT:-10}"
# 연결 후 응답이 없는 장비(보안 장비·프록시 등)에서 무한 대기하지 않도록 요청 전체 시간 제한
TOKEN_MAX_TIME="${TOKEN_MAX_TIME:-30}"

# 첫 토큰 발급 실패 진단 (token_diag_report)
_TOKEN_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -f "$_TOKEN_LIB_DIR/token_diag.sh" ]] && source "$_TOKEN_LIB_DIR/token_diag.sh"

# JWT payload에서 claim 추출
get_jwt_claim() {
  local token="$1"
  local claim="${2:-}"
  if [[ -z "$token" || -z "$claim" ]]; then
    echo ""
    return 1
  fi
  local payload
  payload=$(echo "$token" | cut -d'.' -f2)
  [[ -z "$payload" ]] && { echo ""; return 1; }
  local padded_payload
  case $((${#payload} % 4)) in
    2) padded_payload="${payload}==" ;;
    3) padded_payload="${payload}=" ;;
    *) padded_payload="$payload" ;;
  esac
  local jq_cmd="${JQ_CMD:-${JQ_PATH:-jq}}"
  echo "$padded_payload" | { base64 -D 2>/dev/null || base64 -d 2>/dev/null; } | \
    "$jq_cmd" -r ".${claim} // empty" 2>/dev/null || echo ""
}

# JWT exp 추출 (없으면 0)
get_token_expiry() {
  local token="$1"
  if [[ -z "$token" ]]; then
    echo "0"
    return 1
  fi
  local exp
  exp=$(get_jwt_claim "$token" "exp")
  if [[ -z "$exp" || "$exp" == "null" ]]; then
    echo "0"
    return 1
  fi
  echo "$exp"
  return 0
}

# 타임스탬프 로그 (QUIET·tee 지원)
token_log() {
  local message="$1"
  local log_file="${TOKEN_LOG_FILE:-/dev/null}"
  [[ "$log_file" != "/dev/null" && -n "$log_file" ]] && mkdir -p "$(dirname "$log_file")" 2>/dev/null || true
  local timestamp
  timestamp=$(date '+%Y-%m-%d %H:%M:%S')
  local line="[$timestamp] $message"
  if [[ "${TOKEN_QUIET:-}" == "1" || "${TOKEN_LOG_QUIET:-}" == "1" ]]; then
    if [[ "$log_file" != "/dev/null" && -n "$log_file" ]]; then
      echo "$line" >> "$log_file"
    fi
  elif [[ "$log_file" == "/dev/null" || -z "$log_file" ]]; then
    echo "$line"
  else
    echo "$line" | tee -a "$log_file"
  fi
}

# QUIET 시 실패 안내를 stderr에 출력
token_maybe_echo_stderr() {
  [[ "${TOKEN_QUIET:-}" == "1" || "${TOKEN_LOG_QUIET:-}" == "1" ]] || return 0
  echo "$1" 1>&2
}

# TOKEN_VERBOSE=1 일 때만 로그
token_log_verbose() {
  [[ "${TOKEN_VERBOSE:-}" == "1" ]] && token_log "$1"
}

# 세션 구분 줄 (파일에만 기록 — 화면/QUIET와 무관)
token_log_session_start() {
  local pid="${1:-$$}"
  local log_file="${TOKEN_LOG_FILE:-/dev/null}"
  [[ -z "$log_file" || "$log_file" == "/dev/null" ]] && return 0
  mkdir -p "$(dirname "$log_file")" 2>/dev/null || true
  local timestamp
  timestamp=$(date '+%Y-%m-%d %H:%M:%S')
  {
    echo ""
    echo "==== token session start ${timestamp} pid=${pid} ===="
  } >> "$log_file"
}

token_print_starting() { token_log "🔄 토큰 데몬을 시작합니다..."; }
token_print_stopping() { :; }
token_print_cleanup() { :; }
token_print_daemon_started() {
  local pid="${1:-${TOKEN_REFRESH_PID:-}}"
  token_log "✅ 토큰 데몬 시작 완료 (PID: ${pid}, 갱신 주기: ${TOKEN_REFRESH_INTERVAL:-480}초)"
}
token_print_daemon_stopped() {
  [[ "${SUPPRESS_CLEANUP_MESSAGE:-}" == "1" ]] && return 0
  token_log "✅ 토큰 데몬 종료 및 정리 완료"
  export TOKEN_STOP_MESSAGE_EMITTED=1
}
token_print_issue_failed() {
  local _tl="${TOKEN_LOG_FILE:-}"
  [[ -z "$_tl" || "$_tl" == "/dev/null" ]] && _tl="logs/token_viola.log 또는 logs/token_contrabass.log"
  token_log "❌ 토큰 발급에 실패하여 토큰 데몬을 시작할 수 없습니다."
  if declare -f token_diag_report >/dev/null 2>&1; then
    token_diag_report
    return 0
  fi
  token_maybe_echo_stderr "❌ 토큰 데몬 시작 실패 — ${_tl} 에서 HTTP 코드·응답을 확인하세요."
}
token_print_already_running() {
  local pid="${1:-${TOKEN_REFRESH_PID:-}}"
  token_log "ℹ️ 토큰 데몬이 이미 실행 중입니다. (PID: ${pid})"
}

update_env_var_impl() {
  _update_env_var_awk "$1" "$2" "$3"
}

# env.sh export 변수 갱신/추가
_update_env_var_awk() {
  local var_name="$1"
  local var_value="$2"
  local env_file="$3"
  [[ -z "$env_file" || ! -f "$env_file" ]] && return 1
  awk -v k="$var_name" -v v="$var_value" '
    BEGIN { updated=0 }
    $0 ~ "^export "k"=" {
      printf("export %s=\"%s\"\n", k, v);
      updated=1; next
    }
    { print }
    END { if (updated==0) printf("export %s=\"%s\"\n", k, v) }
  ' "$env_file" > "$env_file.tmp" && mv "$env_file.tmp" "$env_file"
}

# ACCESS_TOKEN·REFRESH_TOKEN을 env.sh에 저장
update_token_env() {
  local access_token="$1"
  local refresh_token="${2:-}"
  local env_file="${TOKEN_ENV_FILE:-}"
  [[ -z "$env_file" || ! -f "$env_file" ]] && return 1
  _update_env_var_awk "ACCESS_TOKEN" "$access_token" "$env_file"
  _update_env_var_awk "REFRESH_TOKEN" "${refresh_token:-}" "$env_file"
  return 0
}

# issue/extend 응답 파싱 및 env 반영
_bootfactory_parse_token_response() {
  local response="$1"
  local jq_cmd="${JQ_CMD:-${JQ_PATH:-jq}}"
  _BOOTFACTORY_HTTP_CODE=$(echo "$response" | grep "HTTP_CODE:" | cut -d: -f2)
  local response_body
  response_body=$(echo "$response" | sed '/HTTP_CODE:/d')
  if [[ "${_BOOTFACTORY_HTTP_CODE}" =~ ^(200|201)$ ]]; then
    local access_token refresh_token
    access_token=$(echo "$response_body" | "$jq_cmd" -r '.data.accessToken // .accessToken // empty' 2>/dev/null)
    refresh_token=$(echo "$response_body" | "$jq_cmd" -r '.data.refreshToken // .refreshToken // empty' 2>/dev/null)
    if [[ -n "$access_token" ]]; then
      update_token_env "$access_token" "$refresh_token"
      return 0
    fi
  fi
  return 1
}

# 마지막 토큰 요청 실패 정보 파일 (TOKEN_LOG_FILE 옆, 데몬 기동 실패 시 진단 화면용)
_token_last_error_file() {
  local log_file="${TOKEN_LOG_FILE:-}"
  [[ -z "$log_file" || "$log_file" == "/dev/null" ]] && return 1
  echo "$(dirname "$log_file")/.$(basename "$log_file" .log).last_error"
}

_token_clear_last_error() {
  local f
  f=$(_token_last_error_file) || return 0
  rm -f "$f" 2>/dev/null || true
}

# POST 요청 → _BOOTFACTORY_RESPONSE(본문+HTTP_CODE 줄)·_BOOTFACTORY_CURL_RC·_BOOTFACTORY_CURL_ERR
_bootfactory_post() {
  local url="$1"
  shift
  local curl_bin="${CURL_PATH:-curl}"
  local err_file
  err_file=$(mktemp "${TMPDIR:-/tmp}/bf_curl_err.XXXXXX" 2>/dev/null) || err_file="/dev/null"
  _BOOTFACTORY_RESPONSE=$("$curl_bin" -sS -w '\nHTTP_CODE:%{http_code}\n' -X POST "$url" \
    --connect-timeout "$TOKEN_CONNECT_TIMEOUT" --max-time "$TOKEN_MAX_TIME" -k -L "$@" 2>"$err_file")
  _BOOTFACTORY_CURL_RC=$?
  _BOOTFACTORY_CURL_ERR=""
  if [[ "$err_file" != "/dev/null" ]]; then
    _BOOTFACTORY_CURL_ERR=$(head -1 "$err_file" | sed -E 's/^curl: \([0-9]+\) //')
    rm -f "$err_file"
  fi
}

# 요청 실패를 로그에 기록하고 실패 정보 파일 저장 ($1=발급|갱신, $2=URL)
_bootfactory_record_failure() {
  local op="$1"
  local url="$2"
  local jq_cmd="${JQ_CMD:-${JQ_PATH:-jq}}"
  local body msg user_status detail
  body=$(echo "$_BOOTFACTORY_RESPONSE" | sed '/HTTP_CODE:/d')
  msg=$(echo "$body" | "$jq_cmd" -r '.message // empty' 2>/dev/null | head -1)
  user_status=$(echo "$body" | "$jq_cmd" -r '.data.userStatus // empty' 2>/dev/null | head -1)
  detail="HTTP ${_BOOTFACTORY_HTTP_CODE}"
  if [[ "$_BOOTFACTORY_CURL_RC" -ne 0 ]]; then
    detail="${detail}, curl ${_BOOTFACTORY_CURL_RC}: ${_BOOTFACTORY_CURL_ERR}"
  fi
  if [[ "${_BOOTFACTORY_HTTP_CODE}" =~ ^(200|201)$ ]]; then
    token_log "❌ 응답에 ACCESS_TOKEN 값이 없습니다. (${detail}) POST ${url}"
  else
    token_log "❌ 토큰 ${op} 실패 (${detail}) POST ${url}"
  fi
  [[ -n "$msg" ]] && token_log "   서버 메시지: ${msg}"
  # 본문 앞부분을 남기는 경우: 메시지 없는 오류 응답(HTML 오류 페이지 등), 토큰 없는 200 응답(MFA 추가 인증 등)
  if [[ -n "$body" ]] && [[ -z "$msg" || "${_BOOTFACTORY_HTTP_CODE}" =~ ^(200|201)$ ]]; then
    token_log "   서버 응답: $(echo "$body" | tr -d '\r\n' | cut -c1-200)"
  fi
  local f
  f=$(_token_last_error_file) || return 0
  {
    echo "URL=${url}"
    echo "CURL_RC=${_BOOTFACTORY_CURL_RC}"
    echo "CURL_ERR=${_BOOTFACTORY_CURL_ERR}"
    echo "HTTP_CODE=${_BOOTFACTORY_HTTP_CODE}"
    echo "MESSAGE=${msg}"
    echo "USER_STATUS=${user_status}"
  } > "$f" 2>/dev/null || true
}

# 발급 API 1회 호출 (성공 시 env 반영, _BOOTFACTORY_HTTP_CODE·_BOOTFACTORY_RESPONSE 설정)
_bootfactory_issue_once() {
  local issue_url="$1"
  local user_id="$2"
  local password_b64="$3"
  token_log_verbose "   엔드포인트: $issue_url"
  _bootfactory_post "$issue_url" \
    -H "Content-Type: application/json" \
    -d "{\"userId\": \"$user_id\", \"password\": \"$password_b64\"}"
  _bootfactory_parse_token_response "$_BOOTFACTORY_RESPONSE"
}

# POST /bootfactory/api/token/issue (404/405면 /bootfactory/api/mfa/session 으로 1회 재시도)
#   - 로그인 API가 issue → session 으로 바뀐 환경 대응
#   - 인증 실패(400/401 등)는 재시도하지 않음
#   - 실패 원인 안내는 마지막 요청 기준으로 진단 화면(token_diag_report)에 출력
bootfactory_issue_token() {
  local base_domain="$1"
  local user_id="$2"
  local password_b64="$3"
  local path="/bootfactory/api/token/issue"
  local fallback_path="/bootfactory/api/mfa/session"
  token_log_verbose "🔑 토큰 발급을 요청합니다."

  local ok=0
  if _bootfactory_issue_once "${base_domain}${path}" "$user_id" "$password_b64"; then
    ok=1
  elif [[ "${_BOOTFACTORY_HTTP_CODE}" =~ ^(404|405)$ ]]; then
    token_log "⚠️ token/issue 미지원 (HTTP ${_BOOTFACTORY_HTTP_CODE}) → mfa/session 으로 재시도합니다."
    path="$fallback_path"
    _bootfactory_issue_once "${base_domain}${path}" "$user_id" "$password_b64" && ok=1
  fi

  if [[ "$ok" -eq 1 ]]; then
    _token_clear_last_error
    token_log "✅ 토큰 발급 완료 (HTTP ${_BOOTFACTORY_HTTP_CODE}, ${path##*/api/})"
    return 0
  fi
  _bootfactory_record_failure "발급" "${base_domain}${path}"
  return 1
}

# POST /bootfactory/api/token/extend
bootfactory_refresh_token() {
  local base_domain="$1"
  local refresh_token="$2"
  local refresh_url="${base_domain}/bootfactory/api/token/extend"
  token_log_verbose "🔄 토큰 갱신을 요청합니다."
  token_log_verbose "   엔드포인트: $refresh_url"
  _bootfactory_post "$refresh_url" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer ${refresh_token}"
  if _bootfactory_parse_token_response "$_BOOTFACTORY_RESPONSE"; then
    _token_clear_last_error
    token_log "✅ 토큰 갱신 완료 (HTTP ${_BOOTFACTORY_HTTP_CODE})"
    return 0
  fi
  _bootfactory_record_failure "갱신" "$refresh_url"
  return 1
}

# 만료 임박 시 refresh, 없으면 issue
run_ensure_valid_token() {
  local issue_cmd="${1:-}"
  local refresh_cmd="${2:-}"
  local reload_cmd="${3:-}"
  [[ -f "${TOKEN_ENV_FILE:-}" ]] && source "${TOKEN_ENV_FILE}"
  local _access="${ACCESS_TOKEN:-${BEARER_TOKEN:-}}"
  [[ -z "$_access" && -n "${BEARER_TOKEN_ACCESS_TOKEN:-}" ]] && _access="${BEARER_TOKEN_ACCESS_TOKEN#accessToken=}"
  if [[ -n "${AUTH_COOKIE:-}" && -z "$_access" ]]; then
    token_log "ℹ️ AUTH_COOKIE 인증 모드이므로 토큰 갱신을 건너뜁니다."
    return 0
  fi
  if [[ -z "$_access" ]]; then
    token_log "🔑 ACCESS_TOKEN이 없어 토큰 발급을 진행합니다."
    eval "$issue_cmd" || return 1
    eval "$reload_cmd" 2>/dev/null || true
    return 0
  fi
  local exp_time
  exp_time=$(get_token_expiry "$_access" 2>/dev/null || echo "0")
  local current_time
  current_time=$(date +%s)
  local time_left=$((exp_time - current_time))
  [[ $exp_time -le 0 ]] && token_log "⚠️ 토큰 만료 시간을 확인할 수 없어 갱신을 시도합니다."
  if [[ $time_left -lt $TOKEN_EXPIRY_BUFFER_SEC ]]; then
    if [[ $time_left -lt 0 ]]; then
      token_log "🔄 토큰이 만료되어 갱신을 진행합니다. (${time_left#-}초 경과)"
    else
      token_log "🔄 토큰 만료가 임박하여 갱신을 진행합니다. (${time_left}초 남음)"
    fi
    if eval "$refresh_cmd"; then
      eval "$reload_cmd" 2>/dev/null || true
      return 0
    fi
    token_log "⚠️ 토큰 갱신에 실패하여 토큰 재발급을 진행합니다."
    if eval "$issue_cmd"; then
      eval "$reload_cmd" 2>/dev/null || true
      return 0
    fi
    return 1
  fi
  token_log_verbose "✅ 현재 토큰이 유효합니다. (${time_left}초 남음)"
  return 0
}

# 주기적 refresh (실패 시 issue)
run_token_daemon() {
  local issue_cmd="${1:-}"
  local refresh_cmd="${2:-}"
  local reload_cmd="${3:-}"
  local pid_file="${TOKEN_PID_FILE:-}"
  while true; do
    [[ -f "${TOKEN_ENV_FILE:-}" ]] && source "${TOKEN_ENV_FILE}" 2>/dev/null || true
    if [[ -n "$pid_file" && ! -f "$pid_file" ]]; then
      token_log "⏹️ PID 파일이 삭제되어 토큰 데몬을 종료합니다."
      break
    fi
    sleep "$TOKEN_REFRESH_INTERVAL"
    if eval "$refresh_cmd"; then
      eval "$reload_cmd" 2>/dev/null || true
    else
      token_log "⚠️ 토큰 갱신에 실패하여 토큰을 다시 발급합니다."
      if eval "$issue_cmd"; then
        eval "$reload_cmd" 2>/dev/null || true
      else
        token_log "❌ 토큰 재발급 실패. ${TOKEN_RETRY_DELAY_SEC}초 후 다시 시도합니다."
        sleep "$TOKEN_RETRY_DELAY_SEC"
      fi
    fi
  done
  token_log "🛑 토큰 데몬을 종료합니다."
}

# SIGTERM 후 SIGKILL
_kill_gracefully() {
  local pid="$1"
  [[ -z "$pid" ]] && return
  kill -0 "$pid" 2>/dev/null || return
  kill "$pid" 2>/dev/null
  sleep 1
  kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
}

# PID 파일·token 로그 정리
cleanup_token_logs() {
  local log_dir="${1:-${LOG_ROOT:-}}"
  [[ -z "$log_dir" ]] && log_dir="$(pwd)/logs"
  if [[ "${TOKEN_DELETE_TOKEN_LOG_ON_STOP:-}" == "1" ]]; then
    local _tf="${TOKEN_LOG_FILE:-}"
    if [[ -n "$_tf" && "$_tf" != "/dev/null" && -f "$_tf" ]]; then
      rm -f "$_tf" 2>/dev/null || true
    fi
  fi
  local pid_file
  for pid_file in "$log_dir"/token_daemon_*.pid; do
    [[ -f "$pid_file" ]] || continue
    rm -f "$pid_file" 2>/dev/null || true
  done
}

# Cookie 인증 모드 여부
portal_cookie_auth_active() {
  case "${CONTRABASS_AUTH_MODE:-}" in
    cookie) return 0 ;;
    token)  return 1 ;;
  esac
  case "${ENVIRONMENT:-}" in
    Auth)   return 0 ;;
    Bearer) return 1 ;;
  esac
  [[ "${BEARER_MODE_ENABLED:-}" == "true" ]] && return 1
  [[ -n "${AUTH_COOKIE:-}" && -z "${ACCESS_TOKEN:-}" ]]
}

# trap용 데몬 종료 및 정리
cleanup_token_on_exit() {
  local log_dir="${1:-${LOG_ROOT:-}}"
  local pkill_pattern="${2:-token_cli.sh daemon}"
  local _env="${3:-${TOKEN_ENV_FILE:-}}"
  [[ -z "$log_dir" ]] && log_dir="$(pwd)/logs"
  if [[ -f "$_env" ]] && (
      # shellcheck source=/dev/null
      source "$_env" 2>/dev/null || exit 1
      portal_cookie_auth_active
    ); then
    return 0
  fi
  local pid_file pid _did_cleanup=0
  for pid_file in "$log_dir"/token_daemon_*.pid; do
    [[ -f "$pid_file" ]] || continue
    pid=$(cat "$pid_file" 2>/dev/null | tr -d '[:space:]' | head -1)
    _kill_gracefully "$pid"
    _did_cleanup=1
    rm -f "$pid_file" 2>/dev/null || true
  done
  if pkill -f "$pkill_pattern" 2>/dev/null; then
    _did_cleanup=1
    sleep 1
    pkill -9 -f "$pkill_pattern" 2>/dev/null || true
  fi
  if [[ "$_did_cleanup" -eq 1 ]]; then
    cleanup_token_logs "$log_dir"
  fi
  if [[ "$_did_cleanup" -eq 1 && "${SUPPRESS_CLEANUP_MESSAGE:-}" != "1" && "${TOKEN_STOP_MESSAGE_EMITTED:-}" != "1" ]]; then
    token_log "✅ 토큰 데몬 종료 및 정리 완료"
  fi
  unset TOKEN_STOP_MESSAGE_EMITTED
}

# TOKEN_ENV_FILE 재로드
reload_token_env() {
  [[ -n "${TOKEN_ENV_FILE:-}" && -f "${TOKEN_ENV_FILE}" ]] && source "${TOKEN_ENV_FILE}"
}

# token_cli refresh 호출 (Viola 호환)
reissue_token() {
  local cli="${TOKEN_CLI:-${LIB_ROOT:-}/token_cli.sh}"
  [[ ! -f "$cli" ]] && cli="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/token_cli.sh"
  [[ -f "$cli" ]] && TOKEN_ENV_FILE="${TOKEN_ENV_FILE}" TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-/dev/null}" \
    TOKEN_BEARER_MODE="${TOKEN_BEARER_MODE:-true}" bash "$cli" refresh 2>/dev/null || true
}

# PASSWORD 없으면 입력받아 env 저장
ensure_password_for_issue() {
  local env_file="${1:-${TOKEN_ENV_FILE:-}}"
  [[ -z "$env_file" || ! -f "$env_file" ]] && return 1
  [[ -n "${PASSWORD:-}" ]] && return 0
  echo -e "${YELLOW:-}⚠️ PASSWORD가 설정되어 있지 않습니다.${NC:-}"
  echo -e "[참고] 개발자 도구 > 로그인 > Network > issue > Payload > password 값"
  read -rsp "토큰 발급용 비밀번호(인코딩된 값): " password_input
  echo ""
  if [[ -n "$password_input" ]]; then
    export PASSWORD="$password_input"
    _update_env_var_awk "PASSWORD" "$password_input" "$env_file"
    return 0
  fi
  return 1
}

# 기존 데몬 프로세스 종료
cleanup_existing_token_daemons() {
  local pids pid
  pids=$(pgrep -f "token_cli.sh daemon" 2>/dev/null)
  pids="$pids $(pgrep -f "token_refresh.sh daemon" 2>/dev/null)"
  pids=$(echo "$pids" | tr -s ' ' '\n' | sort -u)
  for pid in $pids; do
    [[ -z "$pid" ]] && continue
    _kill_gracefully "$pid"
  done
}

# ensure_valid_token 후 백그라운드 daemon 기동
start_token_daemon() {
  local cli="${TOKEN_CLI:-${LIB_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}/token_cli.sh}"
  # 이전 세션(백그라운드 데몬)이 남긴 실패 기록이 이번 실패 진단에 섞이지 않도록 맨 먼저 지움
  _token_clear_last_error
  [[ ! -f "$cli" ]] && { token_print_issue_failed; return 1; }
  unset TOKEN_STOP_MESSAGE_EMITTED
  cleanup_existing_token_daemons
  mkdir -p "$(dirname "${TOKEN_LOG_FILE:-/dev/null}")" "$(dirname "${TOKEN_PID_FILE:-}")" 2>/dev/null || true
  if [[ "${TOKEN_PROMPT_PASSWORD_IF_EMPTY:-}" == "true" ]]; then
    ensure_password_for_issue "${TOKEN_ENV_FILE:-}" || { token_print_issue_failed; return 1; }
  fi
  token_log_session_start "$$"
  if ! TOKEN_ENV_FILE="${TOKEN_ENV_FILE}" TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-/dev/null}" \
       TOKEN_BEARER_MODE="${TOKEN_BEARER_MODE:-true}" TOKEN_REFRESH_INTERVAL="${TOKEN_REFRESH_INTERVAL:-480}" \
       bash "$cli" ensure_valid_token; then
    token_print_issue_failed
    return 1
  fi
  [[ -f "${TOKEN_ENV_FILE:-}" ]] && source "${TOKEN_ENV_FILE}"
  nohup env TOKEN_ENV_FILE="${TOKEN_ENV_FILE}" TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-/dev/null}" \
       TOKEN_PID_FILE="${TOKEN_PID_FILE}" TOKEN_BEARER_MODE="${TOKEN_BEARER_MODE:-true}" \
       TOKEN_REFRESH_INTERVAL="${TOKEN_REFRESH_INTERVAL:-480}" \
       bash "$cli" daemon >/dev/null 2>&1 &
  export TOKEN_REFRESH_PID=$!
  [[ -n "${TOKEN_PID_FILE:-}" ]] && echo "$TOKEN_REFRESH_PID" > "$TOKEN_PID_FILE"
  token_print_daemon_started "$TOKEN_REFRESH_PID"
}

# 데몬 중지·PID·로그 정리
stop_token_daemon() {
  local log_dir="${1:-${LOG_ROOT:-}}"
  local pkill_pattern="${2:-token_cli.sh daemon}"
  [[ -z "$log_dir" ]] && log_dir="$(pwd)/logs"
  _kill_gracefully "${TOKEN_REFRESH_PID:-}"
  cleanup_existing_token_daemons
  for pid_file in "$log_dir"/token_daemon_*.pid; do
    [[ -f "$pid_file" ]] && rm -f "$pid_file" 2>/dev/null || true
  done
  pkill -f "$pkill_pattern" 2>/dev/null && sleep 1 && pkill -9 -f "$pkill_pattern" 2>/dev/null || true
  token_print_daemon_stopped
  cleanup_token_logs "$log_dir"
  unset TOKEN_REFRESH_PID
  if [[ -n "${TOKEN_STOP_UPDATE_VARS:-}" && -n "${TOKEN_ENV_FILE:-}" && -f "${TOKEN_ENV_FILE}" ]]; then
    local pair
    for pair in $TOKEN_STOP_UPDATE_VARS; do
      [[ "$pair" =~ ^([^=]+)=(.*)$ ]] && _update_env_var_awk "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "$TOKEN_ENV_FILE"
    done
  fi
}

reload_bearer_token() { reload_token_env; }

# Bearer 모드 데몬 시작
start_token_refresh_daemon() {
  portal_cookie_auth_active && return 0
  [[ "${BEARER_MODE_ENABLED:-}" != "true" ]] && return 0
  TOKEN_PROMPT_PASSWORD_IF_EMPTY="true" start_token_daemon || {
    token_log "❌ 토큰 발급에 실패하여 Token 환경으로는 진행할 수 없습니다."
    export BEARER_MODE_ENABLED="false"
    return 1
  }
}

# Bearer 모드 데몬 중지
stop_token_refresh_daemon() {
  portal_cookie_auth_active && return 0
  TOKEN_STOP_UPDATE_VARS="${TOKEN_STOP_UPDATE_VARS:-BEARER_MODE_ENABLED=false}" stop_token_daemon "${LOG_ROOT:-}" "token_cli.sh daemon"
  export BEARER_MODE_ENABLED="false"
}
