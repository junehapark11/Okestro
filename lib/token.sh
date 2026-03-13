#!/bin/bash
# lib/token.sh - 토큰 발급/갱신/정리 공통
#
# 사용 전: TOKEN_ENV_FILE, TOKEN_LOG_FILE, TOKEN_PID_FILE(선택), TOKEN_REFRESH_INTERVAL(기본 480)
# 의존: JQ_CMD/JQ_PATH, CURL_PATH

# 중복 로딩 방지
if [[ "${LIB_TOKEN_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export LIB_TOKEN_LOADED="true"
TOKEN_REFRESH_INTERVAL="${TOKEN_REFRESH_INTERVAL:-480}"
TOKEN_EXPIRY_BUFFER_SEC="${TOKEN_EXPIRY_BUFFER_SEC:-180}"
TOKEN_RETRY_DELAY_SEC="${TOKEN_RETRY_DELAY_SEC:-60}"

# --- JWT ---
# JWT claim 추출 (base64 디코딩 후 jq)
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

# JWT exp(만료 시간) 추출, 없으면 0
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

# --- 로그 ---
token_log() {
  local level="$1"
  local message="$2"
  local log_file="${TOKEN_LOG_FILE:-/dev/null}"
  [[ "$log_file" != "/dev/null" && -n "$log_file" ]] && mkdir -p "$(dirname "$log_file")" 2>/dev/null || true
  local timestamp
  timestamp=$(date '+%Y-%m-%d %H:%M:%S')
  echo "[$timestamp] [$level] $message" | tee -a "$log_file"
}

# --- UI 헬퍼 ---
token_print_starting() { token_log "INFO" "🔄 토큰 데몬을 시작합니다..."; }
token_print_stopping() { token_log "INFO" "🛑 토큰 데몬을 종료합니다..."; }
token_print_daemon_started() {
  local pid="${1:-${TOKEN_REFRESH_PID:-}}"
  token_log "INFO" "✅ 토큰 데몬 시작 완료 (PID: ${pid})"
  token_log "INFO" "   - 갱신 주기: ${TOKEN_REFRESH_INTERVAL:-480}초"
}
token_print_daemon_stopped() {
  local pid="${1:-${TOKEN_REFRESH_PID:-}}"
  token_log "INFO" "⏹️ 토큰 데몬 종료 완료 (PID: ${pid})"
}
token_print_issue_failed() { token_log "ERROR" "❌ 토큰 발급 실패로 데몬을 시작할 수 없습니다"; }
token_print_already_running() {
  local pid="${1:-${TOKEN_REFRESH_PID:-}}"
  token_log "INFO" "ℹ️ 토큰 데몬이 이미 실행 중입니다 (PID: ${pid})"
}
token_print_cleanup() { token_log "INFO" "🧹 토큰 로그 및 PID 파일을 정리합니다..."; }

# --- env 갱신 ---
update_env_var_impl() {
  _update_env_var_awk "$1" "$2" "$3"
}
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

# ACCESS_TOKEN, REFRESH_TOKEN 갱신 (cb, vl 공통)
update_token_env() {
  local access_token="$1"
  local refresh_token="${2:-}"
  local env_file="${TOKEN_ENV_FILE:-}"
  [[ -z "$env_file" || ! -f "$env_file" ]] && return 1
  _update_env_var_awk "ACCESS_TOKEN" "$access_token" "$env_file"
  _update_env_var_awk "REFRESH_TOKEN" "${refresh_token:-}" "$env_file"
  token_log "DEBUG" "env 파일 업데이트 완료"
  return 0
}

# --- BootFactory API ---
# 응답 파싱: http_code, accessToken, refreshToken 추출 → 성공 시 update_token_env
_bootfactory_parse_token_response() {
  local response="$1"
  local jq_cmd="${JQ_CMD:-${JQ_PATH:-jq}}"
  _BOOTFACTORY_HTTP_CODE=$(echo "$response" | grep "HTTP_CODE:" | cut -d: -f2)
  local response_body
  response_body=$(echo "$response" | sed '/HTTP_CODE:/d')
  token_log "INFO" "   - HTTP 상태 코드: ${_BOOTFACTORY_HTTP_CODE}"
  if [[ "${_BOOTFACTORY_HTTP_CODE}" =~ ^(200|201)$ ]]; then
    local access_token refresh_token
    access_token=$(echo "$response_body" | "$jq_cmd" -r '.data.accessToken // empty')
    refresh_token=$(echo "$response_body" | "$jq_cmd" -r '.data.refreshToken // empty')
    if [[ -n "$access_token" ]]; then
      update_token_env "$access_token" "$refresh_token"
      return 0
    fi
  fi
  return 1
}

# POST /bootfactory/api/token/issue — 최초 발급
bootfactory_issue_token() {
  local base_domain="$1"
  local user_id="$2"
  local password_b64="$3"
  local issue_url="${base_domain}/bootfactory/api/token/issue"
  local curl_bin="${CURL_PATH:-curl}"
  token_log "INFO" "🔑 토큰 발급을 요청합니다"
  token_log "INFO" "   - 엔드포인트: $issue_url"
  local response
  response=$("$curl_bin" -s -w '\nHTTP_CODE:%{http_code}\n' -X POST "$issue_url" \
    -H "Content-Type: application/json" \
    -d "{\"userId\": \"$user_id\", \"password\": \"$password_b64\"}" \
    -k -L 2>&1)
  if _bootfactory_parse_token_response "$response"; then
    token_log "INFO" "✅ 토큰 발급 성공"
    return 0
  fi
  if [[ "${_BOOTFACTORY_HTTP_CODE}" =~ ^(200|201)$ ]]; then
    token_log "ERROR" "❌ 응답에 accessToken이 없습니다"
  else
    token_log "ERROR" "❌ 토큰 발급 실패 (HTTP: ${_BOOTFACTORY_HTTP_CODE})"
  fi
  return 1
}

# POST /bootfactory/api/token/extend — 토큰 갱신
bootfactory_refresh_token() {
  local base_domain="$1"
  local refresh_token="$2"
  local refresh_url="${base_domain}/bootfactory/api/token/extend"
  local curl_bin="${CURL_PATH:-curl}"
  token_log "INFO" "🔄 토큰 갱신을 요청합니다"
  token_log "INFO" "   - 엔드포인트: $refresh_url"
  local response
  response=$("$curl_bin" -s -w '\nHTTP_CODE:%{http_code}\n' -X POST "$refresh_url" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer ${refresh_token}" \
    -k -L 2>&1)
  if _bootfactory_parse_token_response "$response"; then
    token_log "INFO" "✅ 토큰 갱신 성공"
    return 0
  fi
  if [[ "${_BOOTFACTORY_HTTP_CODE}" =~ ^(200|201)$ ]]; then
    token_log "ERROR" "❌ 응답에 accessToken이 없습니다"
  else
    token_log "ERROR" "❌ 토큰 갱신 실패 (HTTP: ${_BOOTFACTORY_HTTP_CODE})"
  fi
  if [[ "${_BOOTFACTORY_HTTP_CODE}" == "401" || "${_BOOTFACTORY_HTTP_CODE}" == "403" ]]; then
    token_log "WARN" "⚠️ Refresh Token 만료로 판단되어 토큰 재발급을 시도합니다"
  fi
  return 1
}

# --- ensure_valid_token ---
# 만료 $TOKEN_EXPIRY_BUFFER_SEC 이내면 refresh, 없으면 issue. COOKIE_HEADER 모드 시 건너뜀
run_ensure_valid_token() {
  local issue_cmd="${1:-}"
  local refresh_cmd="${2:-}"
  local reload_cmd="${3:-}"
  [[ -f "${TOKEN_ENV_FILE:-}" ]] && source "${TOKEN_ENV_FILE}"
  # ACCESS_TOKEN (기존 BEARER_TOKEN 호환)
  local _access="${ACCESS_TOKEN:-${BEARER_TOKEN:-}}"
  [[ -z "$_access" && -n "${BEARER_TOKEN_ACCESS_TOKEN:-}" ]] && _access="${BEARER_TOKEN_ACCESS_TOKEN#accessToken=}"
  if [[ -n "${COOKIE_HEADER:-}" && -z "$_access" ]]; then
    token_log "DEBUG" "✅ COOKIE_HEADER 인증 모드이므로 토큰 갱신을 건너뜁니다"
    return 0
  fi
  if [[ -z "$_access" ]]; then
    token_log "INFO" "🔑 ACCESS_TOKEN이 없어 토큰 발급을 시도합니다"
    eval "$issue_cmd" || return 1
    eval "$reload_cmd" 2>/dev/null || true
    return 0
  fi
  local exp_time
  exp_time=$(get_token_expiry "$_access" 2>/dev/null || echo "0")
  local current_time
  current_time=$(date +%s)
  local time_left=$((exp_time - current_time))
  [[ $exp_time -le 0 ]] && token_log "DEBUG" "토큰 만료 시간 파싱에 실패하여 갱신을 시도합니다"
  if [[ $time_left -lt $TOKEN_EXPIRY_BUFFER_SEC ]]; then
    if [[ $time_left -lt 0 ]]; then
      token_log "INFO" "🔄 토큰이 만료되어 갱신을 시도합니다 (${time_left#-}초 경과)"
    else
      token_log "INFO" "🔄 토큰 만료가 임박하여 갱신을 시도합니다 (${time_left}초 남음)"
    fi
    if eval "$refresh_cmd"; then
      eval "$reload_cmd" 2>/dev/null || true
      return 0
    fi
    token_log "WARN" "⚠️ 토큰 갱신 실패, 토큰 재발급을 시도합니다"
    if eval "$issue_cmd"; then
      eval "$reload_cmd" 2>/dev/null || true
      return 0
    fi
    return 1
  fi
  token_log "DEBUG" "✅ 토큰이 유효합니다 (${time_left}초 남음)"
  return 0
}

# --- 토큰 데몬 ---
run_token_daemon() {
  local issue_cmd="${1:-}"
  local refresh_cmd="${2:-}"
  local reload_cmd="${3:-}"
  local pid_file="${TOKEN_PID_FILE:-}"
  token_log "INFO" "🚀 토큰 데몬 시작 (PID: $$, 갱신 주기: ${TOKEN_REFRESH_INTERVAL}초)"
  while true; do
    [[ -f "${TOKEN_ENV_FILE:-}" ]] && source "${TOKEN_ENV_FILE}" 2>/dev/null || true
    if [[ -n "$pid_file" && ! -f "$pid_file" ]]; then
      token_log "INFO" "⏹️ PID 파일이 삭제되어 토큰 데몬을 종료합니다"
      break
    fi
    sleep "$TOKEN_REFRESH_INTERVAL"
    token_log "INFO" "🔄 토큰 갱신을 시도합니다"
    if eval "$refresh_cmd"; then
      eval "$reload_cmd" 2>/dev/null || true
    else
      token_log "WARN" "⚠️ 토큰 갱신 실패, 토큰 재발급을 시도합니다"
      if eval "$issue_cmd"; then
        eval "$reload_cmd" 2>/dev/null || true
        token_log "INFO" "✅ 토큰 재발급 성공"
      else
        token_log "ERROR" "❌ 토큰 재발급 실패, ${TOKEN_RETRY_DELAY_SEC}초 후 다시 시도합니다"
        sleep "$TOKEN_RETRY_DELAY_SEC"
      fi
    fi
  done
  token_log "INFO" "🛑 토큰 데몬 종료"
}

# --- Cleanup ---
# 프로세스 종료 (SIGTERM → 1초 대기 → SIGKILL)
_kill_gracefully() {
  local pid="$1"
  [[ -z "$pid" ]] && return
  kill -0 "$pid" 2>/dev/null || return
  kill "$pid" 2>/dev/null
  sleep 1
  kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
}

# token.log, token_daemon_*.pid 삭제
cleanup_token_logs() {
  local log_dir="${1:-${LOG_ROOT:-}}"
  [[ -z "$log_dir" ]] && log_dir="$(pwd)/logs"
  if [[ -f "$log_dir/token.log" ]]; then
    rm -f "$log_dir/token.log" 2>/dev/null || true
  fi
  local pid_file
  for pid_file in "$log_dir"/token_daemon_*.pid; do
    [[ -f "$pid_file" ]] || continue
    rm -f "$pid_file" 2>/dev/null || true
  done
}

# PID 파일 기반 종료 → pkill fallback → 로그/PID 삭제 (main.sh trap용)
cleanup_token_on_exit() {
  local log_dir="${1:-${LOG_ROOT:-}}"
  local pkill_pattern="${2:-token_cli.sh daemon}"
  [[ -z "$log_dir" ]] && log_dir="$(pwd)/logs"
  # [DEBUG] uncomment for verbose: echo ""; echo "🔻 스크립트 종료를 감지했습니다. 토큰 데몬을 종료합니다..."
  local pid_file pid
  for pid_file in "$log_dir"/token_daemon_*.pid; do
    [[ -f "$pid_file" ]] || continue
    pid=$(cat "$pid_file" 2>/dev/null | tr -d '[:space:]' | head -1)
    _kill_gracefully "$pid"
    # [DEBUG] uncomment for verbose: echo "✅ 토큰 데몬 종료 완료"
    rm -f "$pid_file" 2>/dev/null || true
  done
  if pkill -f "$pkill_pattern" 2>/dev/null; then
    sleep 1
    pkill -9 -f "$pkill_pattern" 2>/dev/null || true
    # [DEBUG] uncomment for verbose: echo "✅ 토큰 데몬 종료 완료"
  fi
  # [DEBUG] uncomment for verbose: echo "🧹 토큰 로그 및 PID 파일을 정리합니다..."
  cleanup_token_logs "$log_dir"
  # [DEBUG] uncomment for verbose: echo "✅ 토큰 로그 및 PID 파일 정리 완료"
  [[ "${SUPPRESS_CLEANUP_MESSAGE:-}" != "1" ]] && echo "✅ 토큰 데몬 종료 및 정리 완료"
}

# --- 공용 헬퍼 ---
reload_token_env() {
  [[ -n "${TOKEN_ENV_FILE:-}" && -f "${TOKEN_ENV_FILE}" ]] && source "${TOKEN_ENV_FILE}"
}

# token_cli refresh 래퍼 (vl_http ensure_valid_bearer_token 호환)
# token_cli refresh 래퍼
reissue_token() {
  local cli="${TOKEN_CLI:-${LIB_ROOT:-}/token_cli.sh}"
  [[ ! -f "$cli" ]] && cli="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/token_cli.sh"
  [[ -f "$cli" ]] && TOKEN_ENV_FILE="${TOKEN_ENV_FILE}" TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-/dev/null}" \
    TOKEN_BEARER_MODE="${TOKEN_BEARER_MODE:-true}" bash "$cli" refresh 2>/dev/null || true
}

# PASSWORD 없을 때 프롬프트 후 env 저장
ensure_password_for_issue() {
  local env_file="${1:-${TOKEN_ENV_FILE:-}}"
  [[ -z "$env_file" || ! -f "$env_file" ]] && return 1
  [[ -n "${PASSWORD:-}" ]] && return 0
  echo -e "${YELLOW:-}⚠️ PASSWORD가 설정되어 있지 않습니다.${NC:-}"
  echo -e "[참고] 개발자 도구 > 로그인 > Network > issue > Payload > password 값"
  read -rsp "Bearer 토큰 발급용 비밀번호(인코딩된 값): " password_input
  echo ""
  if [[ -n "$password_input" ]]; then
    export PASSWORD="$password_input"
    _update_env_var_awk "PASSWORD" "$password_input" "$env_file"
    return 0
  fi
  return 1
}

# 기존 토큰 데몬 프로세스 정리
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

# 토큰 데몬 시작
start_token_daemon() {
  local cli="${TOKEN_CLI:-${LIB_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}/token_cli.sh}"
  [[ ! -f "$cli" ]] && { token_print_issue_failed; return 1; }
  cleanup_existing_token_daemons
  mkdir -p "$(dirname "${TOKEN_LOG_FILE:-/dev/null}")" "$(dirname "${TOKEN_PID_FILE:-}")" 2>/dev/null || true
  if [[ "${TOKEN_PROMPT_PASSWORD_IF_EMPTY:-}" == "true" ]]; then
    ensure_password_for_issue "${TOKEN_ENV_FILE:-}" || { token_print_issue_failed; return 1; }
  fi
  if ! TOKEN_ENV_FILE="${TOKEN_ENV_FILE}" TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-/dev/null}" \
       TOKEN_BEARER_MODE="${TOKEN_BEARER_MODE:-true}" TOKEN_REFRESH_INTERVAL="${TOKEN_REFRESH_INTERVAL:-480}" \
       bash "$cli" issue; then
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

# 토큰 데몬 중지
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
  cleanup_token_logs "$log_dir"
  unset TOKEN_REFRESH_PID
  if [[ -n "${TOKEN_STOP_UPDATE_VARS:-}" && -n "${TOKEN_ENV_FILE:-}" && -f "${TOKEN_ENV_FILE}" ]]; then
    local pair
    for pair in $TOKEN_STOP_UPDATE_VARS; do
      [[ "$pair" =~ ^([^=]+)=(.*)$ ]] && _update_env_var_awk "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "$TOKEN_ENV_FILE"
    done
  fi
}

get_env_file_path() {
  echo "${TOKEN_ENV_FILE:-${PROJECT_ROOT:-.}/config/env.sh}"
}

update_env_var() {
  local env_file="${3:-${TOKEN_ENV_FILE:-}}"
  [[ -z "$env_file" || ! -f "$env_file" ]] && env_file="$(get_env_file_path)"
  [[ -f "$env_file" ]] && _update_env_var_awk "$1" "$2" "$env_file"
}

# reload_bearer_token 호환 (vl_http)
reload_bearer_token() { reload_token_env; }

# Bearer 모드 토큰 데몬 시작
start_token_refresh_daemon() {
  [[ "${BEARER_MODE_ENABLED:-}" != "true" ]] && return 0
  TOKEN_PROMPT_PASSWORD_IF_EMPTY="true" start_token_daemon || {
    token_log "ERROR" "❌ 토큰 발급 실패. Bearer 환경을 사용할 수 없습니다."
    export BEARER_MODE_ENABLED="false"
    return 1
  }
}

# Bearer 모드 토큰 데몬 중지
stop_token_refresh_daemon() {
  TOKEN_STOP_UPDATE_VARS="${TOKEN_STOP_UPDATE_VARS:-BEARER_MODE_ENABLED=false}" stop_token_daemon "${LOG_ROOT:-}" "token_cli.sh daemon"
  export BEARER_MODE_ENABLED="false"
}
