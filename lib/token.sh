#!/bin/bash
# =============================================================================
# lib/token.sh - 토큰 발급/갱신/정리 공통
# =============================================================================
# 사용 전: TOKEN_ENV_FILE, TOKEN_LOG_FILE(token.log), TOKEN_PID_FILE(선택), TOKEN_REFRESH_INTERVAL(기본 480)
# 의존: JQ_CMD/JQ_PATH, CURL_PATH (env_check)
# =============================================================================

# 중복 로딩 방지
if [[ "${LIB_TOKEN_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export LIB_TOKEN_LOADED="true"
TOKEN_REFRESH_INTERVAL="${TOKEN_REFRESH_INTERVAL:-480}"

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
# 토큰 관련 로그를 TOKEN_LOG_FILE에 기록 (tee -a)
token_log() {
  local level="$1"
  local message="$2"
  local log_file="${TOKEN_LOG_FILE:-/dev/null}"
  [[ "$log_file" != "/dev/null" && -n "$log_file" ]] && mkdir -p "$(dirname "$log_file")" 2>/dev/null || true
  local timestamp
  timestamp=$(date '+%Y-%m-%d %H:%M:%S')
  echo "[$timestamp] [$level] $message" | tee -a "$log_file"
}

# --- UI 헬퍼 (main.sh, cb_main.sh 등에서 토큰 데몬 시작/종료 시 사용) ---
token_print_starting() { token_log "INFO" "🔄 토큰 데몬 시작 중..."; }
token_print_stopping() { token_log "INFO" "🛑 토큰 데몬 종료 중..."; }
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
token_print_cleanup() { token_log "INFO" "🧹 토큰 로그 정리 중..."; }

# --- env 갱신 (공용) ---
# env 파일 내 export 변수 한 개 업데이트 (awk, 특수문자 안전)
# 사용: update_env_var_impl key value env_file_path (vl_env_flow, env_setting 호환)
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

# ACCESS_TOKEN, REFRESH_TOKEN 갱신. TOKEN_BEARER_MODE 시 BEARER_* 추가
update_token_env() {
  local access_token="$1"
  local refresh_token="${2:-}"
  local env_file="${TOKEN_ENV_FILE:-}"
  [[ -z "$env_file" || ! -f "$env_file" ]] && return 1
  _update_env_var_awk "ACCESS_TOKEN" "$access_token" "$env_file"
  _update_env_var_awk "REFRESH_TOKEN" "${refresh_token:-}" "$env_file"
  if [[ "${TOKEN_BEARER_MODE:-}" == "true" ]]; then
    _update_env_var_awk "BEARER_TOKEN" "$access_token" "$env_file"
    _update_env_var_awk "BEARER_TOKEN_ACCESS_TOKEN" "accessToken=$access_token" "$env_file"
    _update_env_var_awk "BEARER_REFRESH_TOKEN" "${refresh_token:-}" "$env_file"
  fi
  token_log "DEBUG" "env 파일 업데이트 완료"
  return 0
}

# --- BootFactory API ---
# POST /bootfactory/api/token/issue — 최초 발급
bootfactory_issue_token() {
  local base_domain="$1"
  local user_id="$2"
  local password_b64="$3"
  local issue_url="${base_domain}/bootfactory/api/token/issue"
  local curl_bin="${CURL_PATH:-curl}"
  local jq_cmd="${JQ_CMD:-${JQ_PATH:-jq}}"
  token_log "INFO" "🔑 토큰 발급 요청"
  token_log "INFO" "   - 엔드포인트: $issue_url"
  local response
  response=$("$curl_bin" -s -w '\nHTTP_CODE:%{http_code}\n' -X POST "$issue_url" \
    -H "Content-Type: application/json" \
    -d "{\"userId\": \"$user_id\", \"password\": \"$password_b64\"}" \
    -k -L 2>&1)
  local http_code
  http_code=$(echo "$response" | grep "HTTP_CODE:" | cut -d: -f2)
  local response_body
  response_body=$(echo "$response" | sed '/HTTP_CODE:/d')
  token_log "DEBUG" "   - HTTP 상태 코드: $http_code"
  if [[ "$http_code" =~ ^(200|201)$ ]]; then
    local access_token refresh_token
    access_token=$(echo "$response_body" | "$jq_cmd" -r '.data.accessToken // empty')
    refresh_token=$(echo "$response_body" | "$jq_cmd" -r '.data.refreshToken // empty')
    if [[ -n "$access_token" ]]; then
      update_token_env "$access_token" "$refresh_token"
      token_log "INFO" "✅ 토큰 발급 성공"
      return 0
    fi
    token_log "ERROR" "❌ 응답에 accessToken이 없습니다"
    return 1
  fi
  token_log "ERROR" "❌ 토큰 발급 실패 (HTTP: $http_code)"
  return 1
}

# POST /bootfactory/api/token/extend — 토큰 갱신
bootfactory_refresh_token() {
  local base_domain="$1"
  local refresh_token="$2"
  local refresh_url="${base_domain}/bootfactory/api/token/extend"
  local curl_bin="${CURL_PATH:-curl}"
  local jq_cmd="${JQ_CMD:-${JQ_PATH:-jq}}"
  token_log "INFO" "🔄 토큰 갱신 요청"
  token_log "INFO" "   - 엔드포인트: $refresh_url"
  local response
  response=$("$curl_bin" -s -w '\nHTTP_CODE:%{http_code}\n' -X POST "$refresh_url" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer ${refresh_token}" \
    -k -L 2>&1)
  local http_code
  http_code=$(echo "$response" | grep "HTTP_CODE:" | cut -d: -f2)
  local response_body
  response_body=$(echo "$response" | sed '/HTTP_CODE:/d')
  token_log "DEBUG" "   - HTTP 상태 코드: $http_code"
  if [[ "$http_code" =~ ^(200|201)$ ]]; then
    local access_token new_refresh
    access_token=$(echo "$response_body" | "$jq_cmd" -r '.data.accessToken // empty')
    new_refresh=$(echo "$response_body" | "$jq_cmd" -r '.data.refreshToken // empty')
    if [[ -n "$access_token" ]]; then
      update_token_env "$access_token" "$new_refresh"
      token_log "INFO" "✅ 토큰 갱신 성공"
      return 0
    fi
    token_log "ERROR" "❌ 응답에 accessToken이 없습니다"
    return 1
  fi
  token_log "ERROR" "❌ 토큰 갱신 실패 (HTTP: $http_code)"
  if [[ "$http_code" == "401" || "$http_code" == "403" ]]; then
    token_log "WARN" "⚠️ Refresh Token 만료로 판단되어 토큰 재발급을 시도합니다"
  fi
  return 1
}

# --- ensure_valid_token ---
# 만료 3분 이내면 refresh, 없으면 issue. COOKIE_HEADER/BEARER_* 호환
run_ensure_valid_token() {
  local issue_cmd="${1:-}"
  local refresh_cmd="${2:-}"
  local reload_cmd="${3:-}"
  [[ -f "${TOKEN_ENV_FILE:-}" ]] && source "${TOKEN_ENV_FILE}"
  # vl 호환: ACCESS_TOKEN 없으면 BEARER_TOKEN 사용 (BEARER_TOKEN_ACCESS_TOKEN에서 accessToken= 제거)
  local _access="${ACCESS_TOKEN:-}"
  if [[ -z "$_access" && -n "${BEARER_TOKEN:-}" ]]; then
    _access="$BEARER_TOKEN"
  fi
  if [[ -z "$_access" && -n "${BEARER_TOKEN_ACCESS_TOKEN:-}" ]]; then
    _access="${BEARER_TOKEN_ACCESS_TOKEN#accessToken=}"
  fi
  if [[ -n "${COOKIE_HEADER:-}" && -z "$_access" ]]; then
    token_log "DEBUG" "✅ COOKIE_HEADER 인증 모드로 토큰 갱신을 건너뜁니다"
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
  [[ $exp_time -le 0 ]] && token_log "DEBUG" "토큰 만료 시간 파싱 실패로 갱신을 시도합니다"
  if [[ $time_left -lt 180 ]]; then
    if [[ $time_left -lt 0 ]]; then
      token_log "INFO" "🔄 토큰 만료됨 (${time_left#-}초 경과), 갱신을 시도합니다"
    else
      token_log "INFO" "🔄 토큰 만료 임박 (${time_left}초 남음), 갱신을 시도합니다"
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
  token_log "DEBUG" "✅ 토큰 유효 (${time_left}초 남음)"
  return 0
}

# --- 토큰 데몬 ---
# 주기적 refresh, 실패 시 issue. PID 파일 삭제 시 종료
run_token_daemon() {
  local issue_cmd="${1:-}"
  local refresh_cmd="${2:-}"
  local reload_cmd="${3:-}"
  local pid_file="${TOKEN_PID_FILE:-}"
  token_log "INFO" "🚀 토큰 데몬 시작 (PID: $$, 갱신: ${TOKEN_REFRESH_INTERVAL}초)"
  while true; do
    [[ -f "${TOKEN_ENV_FILE:-}" ]] && source "${TOKEN_ENV_FILE}" 2>/dev/null || true
    if [[ -n "$pid_file" && ! -f "$pid_file" ]]; then
      token_log "INFO" "⏹️ PID 파일이 삭제되어 데몬을 종료합니다"
      break
    fi
    sleep "$TOKEN_REFRESH_INTERVAL"
    token_log "INFO" "🔄 토큰 갱신 시도"
    if eval "$refresh_cmd"; then
      eval "$reload_cmd" 2>/dev/null || true
    else
      token_log "WARN" "⚠️ 토큰 갱신 실패, 토큰 재발급을 시도합니다"
      if eval "$issue_cmd"; then
        eval "$reload_cmd" 2>/dev/null || true
        token_log "INFO" "✅ 토큰 재발급 성공"
      else
        token_log "ERROR" "❌ 토큰 재발급 실패, 60초 후 재시도합니다"
        sleep 60
      fi
    fi
  done
  token_log "INFO" "🛑 토큰 데몬 종료"
}

# --- Cleanup ---
# token.log, token_daemon_*.pid 삭제
# 인자: log_dir (automation-unified/logs)
cleanup_token_logs() {
  local log_dir="${1:-${LOG_ROOT:-}}"
  [[ -z "$log_dir" ]] && log_dir="$(pwd)/logs"
  local log_file pid_file
  for log_file in "$log_dir/token.log"; do
    [[ -f "$log_file" ]] && rm -f "$log_file" 2>/dev/null && \
      echo "✅ 로그 파일 삭제: $log_file" || true
  done
  for pid_file in "$log_dir"/token_daemon_*.pid; do
    [[ -f "$pid_file" ]] && rm -f "$pid_file" 2>/dev/null && \
      echo "✅ PID 파일 삭제: $pid_file" || true
  done
}

# PID 파일 기반 종료 → pkill fallback → 로그/PID 삭제 (main.sh trap용)
# 인자: log_dir (automation-unified/logs), pkill_pattern
cleanup_token_on_exit() {
  local log_dir="${1:-${LOG_ROOT:-}}"
  local pkill_pattern="${2:-token_cli.sh daemon}"
  [[ -z "$log_dir" ]] && log_dir="$(pwd)/logs"
  echo ""
  echo "🔻 스크립트 종료 감지. 토큰 데몬을 종료합니다..."
  local pid_file pid
  for pid_file in "$log_dir"/token_daemon_*.pid; do
    [[ -f "$pid_file" ]] || continue
    pid=$(cat "$pid_file" 2>/dev/null | tr -d '[:space:]' | head -1)
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null
      sleep 1
      kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
      echo "✅ 토큰 데몬 종료 완료"
    fi
    rm -f "$pid_file" 2>/dev/null || true
  done
  if pkill -f "$pkill_pattern" 2>/dev/null; then
    sleep 1
    pkill -9 -f "$pkill_pattern" 2>/dev/null || true
    echo "✅ 토큰 데몬 종료 완료"
  fi
  echo "🧹 토큰 로그 정리 중..."
  cleanup_token_logs "$log_dir"
  echo "✅ 정리 완료"
}

# --- 공용 헬퍼 (cb, vl 공통) ---
# TOKEN_ENV_FILE 재로드
reload_token_env() {
  [[ -n "${TOKEN_ENV_FILE:-}" && -f "${TOKEN_ENV_FILE}" ]] && source "${TOKEN_ENV_FILE}"
}

# token_cli refresh 래퍼 (curl_common ensure_valid_bearer_token 호환)
reissue_token() {
  local cli="${TOKEN_CLI:-${LIB_ROOT:-}/token_cli.sh}"
  [[ ! -f "$cli" ]] && cli="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/token_cli.sh"
  [[ -f "$cli" ]] && TOKEN_ENV_FILE="${TOKEN_ENV_FILE}" TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-/dev/null}" \
    TOKEN_BEARER_MODE="${TOKEN_BEARER_MODE:-true}" bash "$cli" refresh 2>/dev/null || true
}

# PASSWORD 없을 때 프롬프트 후 env 저장 (선택 사용)
ensure_password_for_issue() {
  local env_file="${1:-${TOKEN_ENV_FILE:-}}"
  [[ -z "$env_file" || ! -f "$env_file" ]] && return 1
  [[ -n "${PASSWORD:-}" ]] && return 0
  echo -e "${YELLOW:-}⚠️ PASSWORD가 설정되지 않았습니다.${NC:-}"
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
  local pids
  pids=$(pgrep -f "token_cli.sh daemon" 2>/dev/null)
  pids="$pids $(pgrep -f "token_refresh.sh daemon" 2>/dev/null)"
  pids=$(echo "$pids" | tr -s ' ' '\n' | sort -u)
  if [[ -n "$pids" ]]; then
    echo "$pids" | while read -r pid; do
      [[ -z "$pid" ]] && continue
      kill -0 "$pid" 2>/dev/null && { kill "$pid" 2>/dev/null; sleep 1; kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true; }
    done
  fi
}

# 토큰 데몬 시작 (cb, vl 공통)
# TOKEN_ENV_FILE, TOKEN_LOG_FILE, TOKEN_PID_FILE, TOKEN_CLI(LIB_ROOT/token_cli.sh) 필요
# TOKEN_PROMPT_PASSWORD_IF_EMPTY=true 시 PASSWORD 없으면 프롬프트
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

# 토큰 데몬 중지 (cb, vl 공통)
# log_dir: 로그/PID 경로, pkill_pattern: pkill fallback용
# TOKEN_STOP_UPDATE_VARS="KEY=val" 설정 시 env 파일에 반영 후 stop
stop_token_daemon() {
  local log_dir="${1:-${LOG_ROOT:-}}"
  local pkill_pattern="${2:-token_cli.sh daemon}"
  [[ -z "$log_dir" ]] && log_dir="$(pwd)/logs"
  if [[ -n "$TOKEN_REFRESH_PID" ]] && kill -0 "$TOKEN_REFRESH_PID" 2>/dev/null; then
    kill "$TOKEN_REFRESH_PID" 2>/dev/null
    sleep 1
    kill -0 "$TOKEN_REFRESH_PID" 2>/dev/null && kill -9 "$TOKEN_REFRESH_PID" 2>/dev/null || true
  fi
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

# 토큰 env 경로 (get_env_file_path 호환)
get_env_file_path() {
  echo "${TOKEN_ENV_FILE:-${PROJECT_ROOT:-.}/config/env.sh}"
}

# update_env_var_impl 래퍼 (TOKEN_ENV_FILE 사용)
update_env_var() {
  local env_file="${3:-${TOKEN_ENV_FILE:-}}"
  [[ -z "$env_file" || ! -f "$env_file" ]] && env_file="$(get_env_file_path)"
  [[ -f "$env_file" ]] && _update_env_var_awk "$1" "$2" "$env_file"
}

# reload_bearer_token 호환 (curl_common)
reload_bearer_token() { reload_token_env; }

# Bearer 모드 토큰 데몬 시작 (BEARER_MODE_ENABLED 체크, PASSWORD 프롬프트)
start_token_refresh_daemon() {
  [[ "${BEARER_MODE_ENABLED:-}" != "true" ]] && return 0
  TOKEN_PROMPT_PASSWORD_IF_EMPTY="true" start_token_daemon || {
    token_log "ERROR" "❌ 토큰 발급 실패. Bearer 환경을 사용할 수 없습니다."
    export BEARER_MODE_ENABLED="false"
    return 1
  }
}

# Bearer 모드 토큰 데몬 중지 (BEARER_MODE_ENABLED env 해제)
stop_token_refresh_daemon() {
  TOKEN_STOP_UPDATE_VARS="${TOKEN_STOP_UPDATE_VARS:-BEARER_MODE_ENABLED=false}" stop_token_daemon "${LOG_ROOT:-}" "token_cli.sh daemon"
  export BEARER_MODE_ENABLED="false"
}
