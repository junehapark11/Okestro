#!/bin/bash
# lib/token.sh - 토큰 발급/갱신/정리 공통
#
# 사용 전: TOKEN_ENV_FILE, TOKEN_LOG_FILE, TOKEN_PID_FILE(선택), TOKEN_REFRESH_INTERVAL(기본 480)
# TOKEN_QUIET=1 또는 TOKEN_LOG_QUIET=1: 진행 문구는 TOKEN_LOG_FILE에만 기록(tee로 터미널 출력 안 함)
# 실패 시에는 token_maybe_echo_stderr 로 stderr에 한 줄 안내(먹통 원인 파악용)
# TOKEN_DELETE_TOKEN_LOG_ON_STOP=1: stop_token_daemon / cleanup_token_on_exit 정리 시 token.log 삭제(기본: 유지)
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

# --- 진행 출력 (구조화 로그/레벨 없음 — 단계 안내용) ---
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

# QUIET 모드일 때만 stderr에 출력 — 로그만 보이던 사용자에게 터미널에서 즉시 원인 확인
token_maybe_echo_stderr() {
  [[ "${TOKEN_QUIET:-}" == "1" || "${TOKEN_LOG_QUIET:-}" == "1" ]] || return 0
  echo "$1" 1>&2
}

# --- UI 헬퍼 (데몬 시작·종료 문구는 각각 한 종류로 통일) ---
token_print_starting() { token_log "🔄 토큰 데몬을 시작합니다..."; }
# 종료 완료는 stop_token_daemon / cleanup_token_on_exit 에서 token_print_daemon_stopped 한 번만 출력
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
  [[ -z "$_tl" || "$_tl" == "/dev/null" ]] && _tl="automation-unified/logs/token.log"
  token_log "❌ 토큰 발급에 실패하여 토큰 데몬을 시작할 수 없습니다."
  token_maybe_echo_stderr "❌ 토큰 데몬 시작 실패 — ${_tl} 에서 HTTP 코드·응답을 확인하세요."
}
token_print_already_running() {
  local pid="${1:-${TOKEN_REFRESH_PID:-}}"
  token_log "ℹ️ 토큰 데몬이 이미 실행 중입니다. (PID: ${pid})"
}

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
  token_log "환경변수 파일 업데이트 완료"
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
  token_log "HTTP 상태 코드: ${_BOOTFACTORY_HTTP_CODE}"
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
  token_log "🔑 토큰 발급을 요청합니다."
  token_log "   엔드포인트: $issue_url"
  local response
  response=$("$curl_bin" -s -w '\nHTTP_CODE:%{http_code}\n' -X POST "$issue_url" \
    -H "Content-Type: application/json" \
    -d "{\"userId\": \"$user_id\", \"password\": \"$password_b64\"}" \
    -k -L 2>&1)
  if _bootfactory_parse_token_response "$response"; then
    token_log "✅ 토큰 발급 완료"
    return 0
  fi
  if [[ "${_BOOTFACTORY_HTTP_CODE}" =~ ^(200|201)$ ]]; then
    token_log "❌ 응답에 ACCESS_TOKEN 값이 없습니다."
  else
    token_log "❌ 토큰 발급 실패 (HTTP ${_BOOTFACTORY_HTTP_CODE})"
  fi
  return 1
}

# POST /bootfactory/api/token/extend — 토큰 갱신
bootfactory_refresh_token() {
  local base_domain="$1"
  local refresh_token="$2"
  local refresh_url="${base_domain}/bootfactory/api/token/extend"
  local curl_bin="${CURL_PATH:-curl}"
  token_log "🔄 토큰 갱신을 요청합니다."
  token_log "   엔드포인트: $refresh_url"
  local response
  response=$("$curl_bin" -s -w '\nHTTP_CODE:%{http_code}\n' -X POST "$refresh_url" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer ${refresh_token}" \
    -k -L 2>&1)
  if _bootfactory_parse_token_response "$response"; then
    token_log "✅ 토큰 갱신 완료"
    return 0
  fi
  if [[ "${_BOOTFACTORY_HTTP_CODE}" =~ ^(200|201)$ ]]; then
    token_log "❌ 응답에 ACCESS_TOKEN 값이 없습니다."
  else
    token_log "❌ 토큰 갱신 실패 (HTTP ${_BOOTFACTORY_HTTP_CODE})"
  fi
  return 1
}

# --- ensure_valid_token ---
# 만료 $TOKEN_EXPIRY_BUFFER_SEC 이내면 refresh, 없으면 issue. AUTH_COOKIE 모드 시 건너뜀
run_ensure_valid_token() {
  local issue_cmd="${1:-}"
  local refresh_cmd="${2:-}"
  local reload_cmd="${3:-}"
  [[ -f "${TOKEN_ENV_FILE:-}" ]] && source "${TOKEN_ENV_FILE}"
  # ACCESS_TOKEN (기존 BEARER_TOKEN 호환)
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
  token_log "✅ 현재 토큰이 유효합니다. (${time_left}초 남음)"
  return 0
}

# --- 토큰 데몬 ---
run_token_daemon() {
  local issue_cmd="${1:-}"
  local refresh_cmd="${2:-}"
  local reload_cmd="${3:-}"
  local pid_file="${TOKEN_PID_FILE:-}"
  # 시작 요약은 부모(start_token_daemon → token_print_daemon_started)에서만 출력
  while true; do
    [[ -f "${TOKEN_ENV_FILE:-}" ]] && source "${TOKEN_ENV_FILE}" 2>/dev/null || true
    if [[ -n "$pid_file" && ! -f "$pid_file" ]]; then
      token_log "⏹️ PID 파일이 삭제되어 토큰 데몬을 종료합니다."
      break
    fi
    sleep "$TOKEN_REFRESH_INTERVAL"
    token_log "🔄 토큰 갱신을 시도합니다..."
    if eval "$refresh_cmd"; then
      eval "$reload_cmd" 2>/dev/null || true
    else
      token_log "⚠️ 토큰 갱신에 실패하여 토큰을 다시 발급합니다."
      if eval "$issue_cmd"; then
        eval "$reload_cmd" 2>/dev/null || true
        token_log "✅ 토큰 재발급 완료"
      else
        token_log "❌ 토큰 재발급 실패. ${TOKEN_RETRY_DELAY_SEC}초 후 다시 시도합니다."
        sleep "$TOKEN_RETRY_DELAY_SEC"
      fi
    fi
  done
  token_log "🛑 토큰 데몬을 종료합니다."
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

# token_daemon_*.pid 삭제. token.log 는 기본 유지 · TOKEN_DELETE_TOKEN_LOG_ON_STOP=1 이면 삭제.
cleanup_token_logs() {
  local log_dir="${1:-${LOG_ROOT:-}}"
  [[ -z "$log_dir" ]] && log_dir="$(pwd)/logs"
  if [[ "${TOKEN_DELETE_TOKEN_LOG_ON_STOP:-}" == "1" ]]; then
    local _tf="${TOKEN_LOG_FILE:-$log_dir/token.log}"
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

# Cookie(CMP) 인증 모드 — Contrabass·Viola 공통 (이 모드에서는 토큰 데몬 미사용)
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

# PID 파일 기반 종료 → pkill fallback → PID 파일 삭제 (main.sh trap용)
# $3: env.sh 경로(선택) — 미지정 시 TOKEN_ENV_FILE 사용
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
  # [DEBUG] uncomment for verbose: echo ""; echo "🔻 스크립트 종료를 감지했습니다. 토큰 데몬을 종료합니다..."
  local pid_file pid _did_cleanup=0
  for pid_file in "$log_dir"/token_daemon_*.pid; do
    [[ -f "$pid_file" ]] || continue
    pid=$(cat "$pid_file" 2>/dev/null | tr -d '[:space:]' | head -1)
    _kill_gracefully "$pid"
    _did_cleanup=1
    # [DEBUG] uncomment for verbose: echo "✅ 토큰 데몬 종료 완료"
    rm -f "$pid_file" 2>/dev/null || true
  done
  if pkill -f "$pkill_pattern" 2>/dev/null; then
    _did_cleanup=1
    sleep 1
    pkill -9 -f "$pkill_pattern" 2>/dev/null || true
    # [DEBUG] uncomment for verbose: echo "✅ 토큰 데몬 종료 완료"
  fi
  # [DEBUG] uncomment for verbose: echo "🧹 토큰 로그 및 PID 파일을 정리합니다..."
  if [[ "$_did_cleanup" -eq 1 ]]; then
    cleanup_token_logs "$log_dir"
  fi
  if [[ "$_did_cleanup" -eq 1 && "${SUPPRESS_CLEANUP_MESSAGE:-}" != "1" && "${TOKEN_STOP_MESSAGE_EMITTED:-}" != "1" ]]; then
    token_log "✅ 토큰 데몬 종료 및 정리 완료"
  fi
  unset TOKEN_STOP_MESSAGE_EMITTED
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
  read -rsp "토큰 발급용 비밀번호(인코딩된 값): " password_input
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
  unset TOKEN_STOP_MESSAGE_EMITTED
  cleanup_existing_token_daemons
  mkdir -p "$(dirname "${TOKEN_LOG_FILE:-/dev/null}")" "$(dirname "${TOKEN_PID_FILE:-}")" 2>/dev/null || true
  if [[ "${TOKEN_PROMPT_PASSWORD_IF_EMPTY:-}" == "true" ]]; then
    ensure_password_for_issue "${TOKEN_ENV_FILE:-}" || { token_print_issue_failed; return 1; }
  fi
  # issue 대신 ensure_valid_token: 이미 유효한 ACCESS_TOKEN이면 재발급 POST 없이 즉시 통과
  # (환경 메뉴 [2] 직후 등에서 불필요한 curl 대기로 "다음 화면이 안 넘어가는" 현상 방지)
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

# 토큰 데몬 중지
stop_token_daemon() {
  local log_dir="${1:-${LOG_ROOT:-}}"
  local pkill_pattern="${2:-token_cli.sh daemon}"
  [[ -z "$log_dir" ]] && log_dir="$(pwd)/logs"
  [[ "${SUPPRESS_CLEANUP_MESSAGE:-}" != "1" ]] && token_log "🛑 토큰 데몬을 종료합니다."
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

# reload_bearer_token 호환 (vl_http)
reload_bearer_token() { reload_token_env; }

# Bearer 모드 토큰 데몬 시작
start_token_refresh_daemon() {
  portal_cookie_auth_active && return 0
  [[ "${BEARER_MODE_ENABLED:-}" != "true" ]] && return 0
  TOKEN_PROMPT_PASSWORD_IF_EMPTY="true" start_token_daemon || {
    token_log "❌ 토큰 발급에 실패하여 Token 환경으로는 진행할 수 없습니다."
    export BEARER_MODE_ENABLED="false"
    return 1
  }
}

# Bearer 모드 토큰 데몬 중지
stop_token_refresh_daemon() {
  portal_cookie_auth_active && return 0
  TOKEN_STOP_UPDATE_VARS="${TOKEN_STOP_UPDATE_VARS:-BEARER_MODE_ENABLED=false}" stop_token_daemon "${LOG_ROOT:-}" "token_cli.sh daemon"
  export BEARER_MODE_ENABLED="false"
}