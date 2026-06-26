#!/bin/bash
# BootFactory 토큰 발급/갱신 CLI (필수: TOKEN_ENV_FILE)

set +e
set -u

_TOKEN_CLI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_TOKEN_CLI_SCRIPT="$_TOKEN_CLI_DIR/token_cli.sh"
_LIB_ROOT="$(cd "$_TOKEN_CLI_DIR/.." && pwd)"

# JQ_CMD 경로 탐색
if [[ -z "${JQ_CMD:-}" && -z "${JQ_PATH:-}" ]]; then
  if command -v jq &>/dev/null; then
    JQ_CMD="jq"
  elif [[ -f "$_LIB_ROOT/tools/jq" ]]; then
    JQ_CMD="$_LIB_ROOT/tools/jq"
  elif [[ -f "$_LIB_ROOT/jq" ]]; then
    JQ_CMD="$_LIB_ROOT/jq"
  else
    JQ_CMD="jq"
  fi
fi
export JQ_CMD

# 선행 조건 검사
if [[ -z "${TOKEN_ENV_FILE:-}" ]]; then
  echo "❌ TOKEN_ENV_FILE이 설정되어 있지 않습니다. 실행 전에 export 하세요." 1>&2
  exit 1
fi
if [[ ! -f "$TOKEN_ENV_FILE" ]]; then
  echo "❌ 환경변수 파일을 찾을 수 없습니다: $TOKEN_ENV_FILE" 1>&2
  exit 1
fi

if [[ ! -f "$_TOKEN_CLI_DIR/token.sh" ]]; then
  echo "❌ lib/token.sh 파일을 찾을 수 없습니다." 1>&2
  exit 1
fi
unset LIB_TOKEN_LOADED
source "$_TOKEN_CLI_DIR/token.sh"

# Cookie 모드는 ensure_valid_token 생략
if [[ "${1:-}" == "ensure_valid_token" ]]; then
  # shellcheck source=/dev/null
  source "$TOKEN_ENV_FILE" 2>/dev/null || true
  if portal_cookie_auth_active; then
    exit 0
  fi
fi

# 로그/PID 기본값
TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-/dev/null}"
TOKEN_PID_FILE="${TOKEN_PID_FILE:-}"
TOKEN_DAEMON_LOG_FILE="${TOKEN_DAEMON_LOG_FILE:-$TOKEN_LOG_FILE}"
TOKEN_REFRESH_INTERVAL="${TOKEN_REFRESH_INTERVAL:-480}"
export TOKEN_LOG_FILE TOKEN_PID_FILE TOKEN_DAEMON_LOG_FILE TOKEN_REFRESH_INTERVAL
[[ "$TOKEN_LOG_FILE" != "/dev/null" && -n "$TOKEN_LOG_FILE" ]] && \
  mkdir -p "$(dirname "$TOKEN_LOG_FILE")" 2>/dev/null || true
[[ -n "$TOKEN_PID_FILE" ]] && mkdir -p "$(dirname "$TOKEN_PID_FILE")" 2>/dev/null || true

# env에서 BootFactory base URL 도출
_get_token_base() {
  [[ -f "${TOKEN_ENV_FILE:-}" ]] && source "${TOKEN_ENV_FILE}" 2>/dev/null || true
  if [[ -n "${TOKEN_BASE_URL:-}" ]]; then
    echo "$TOKEN_BASE_URL"
    return
  fi
  if [[ -n "${BF_DOMAIN:-}" ]]; then
    echo "${BF_DOMAIN%/bootfactory}"
    return
  fi
  if [[ -n "${CEPH_DOMAIN:-}" ]]; then
    echo "${CEPH_DOMAIN%%/storage/ceph/api*}"
    return
  fi
  if [[ -n "${DOMAIN:-}" && "$DOMAIN" == *"/v1/"* ]]; then
    echo "${DOMAIN%%/v1/*}/v1"
    return
  fi
  if [[ -n "${DOMAIN:-}" ]]; then
    local _d="${DOMAIN%%/contrabass/admin*}"
    _d="${_d%%/v1/viola*}"
    _d="${_d%%/v1/maestro*}"
    _d="${_d%%/admin*}"
    echo "$_d"
    return
  fi
  echo ""
}

# base URL 없으면 실패
_require_token_base() {
  local base
  base=$(_get_token_base)
  if [[ -z "$base" ]]; then
    token_log "❌ base URL을 확인할 수 없습니다. env.sh에 BF_DOMAIN, CEPH_DOMAIN, DOMAIN 중 하나를 설정하세요."
    return 1
  fi
  echo "$base"
}

# 최초 토큰 발급
_do_issue() {
  source "$TOKEN_ENV_FILE" 2>/dev/null || true
  [[ -z "${PASSWORD_BASE64:-}" && -n "${PASSWORD:-}" ]] && export PASSWORD_BASE64="$PASSWORD"
  [[ -z "${USER_ID:-}" && -n "${USER_EMAIL:-}" ]] && export USER_ID="$USER_EMAIL"
  local _base
  _base=$(_require_token_base) || return 1
  bootfactory_issue_token "$_base" "$USER_ID" "$PASSWORD_BASE64"
}

# 토큰 갱신 (실패 시 issue)
_do_refresh() {
  source "$TOKEN_ENV_FILE" 2>/dev/null || true
  local _refresh="${REFRESH_TOKEN:-}"
  [[ -z "$_refresh" && -n "${BEARER_REFRESH_TOKEN:-}" ]] && _refresh="${BEARER_REFRESH_TOKEN}"
  local _base
  _base=$(_require_token_base) || return 1
  if bootfactory_refresh_token "$_base" "$_refresh"; then
    return 0
  fi
  token_log "⚠️ REFRESH_TOKEN이 만료된 것으로 보여 토큰을 다시 발급합니다."
  _do_issue
  return $?
}

# 만료 기반 갱신 (issue/refresh 위임)
_do_ensure_valid_token() {
  run_ensure_valid_token \
    "bash '$_TOKEN_CLI_SCRIPT' issue" \
    "bash '$_TOKEN_CLI_SCRIPT' refresh" \
    "source '$TOKEN_ENV_FILE'"
}

# 백그라운드 주기 갱신
_do_daemon() {
  run_token_daemon \
    "bash '$_TOKEN_CLI_SCRIPT' issue" \
    "bash '$_TOKEN_CLI_SCRIPT' refresh" \
    "source '$TOKEN_ENV_FILE'"
}

MODE="${1:-refresh}"

case "$MODE" in
  issue)
    _do_issue
    exit $?
    ;;
  refresh)
    _do_refresh
    exit $?
    ;;
  ensure_valid_token)
    _do_ensure_valid_token
    exit $?
    ;;
  daemon)
    _do_daemon
    ;;
  *)
    echo "❌ 사용법: $0 {issue|refresh|ensure_valid_token|daemon}" 1>&2
    echo "  issue              : 최초 토큰 발급" 1>&2
    echo "  refresh            : 토큰 갱신" 1>&2
    echo "  ensure_valid_token : 만료 시간 기반 스마트 갱신" 1>&2
    echo "  daemon             : 백그라운드 주기 갱신" 1>&2
    echo "  (실행 전 TOKEN_ENV_FILE, TOKEN_LOG_FILE, TOKEN_PID_FILE(daemon 시) export 필요)" 1>&2
    exit 1
    ;;
esac
