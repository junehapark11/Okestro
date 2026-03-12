#!/bin/bash
# =============================================================================
# lib/token_cli.sh - 토큰 발급/갱신 CLI (cb, ceph, vl 공통)
# =============================================================================
# 사용법: TOKEN_ENV_FILE=<env.sh> TOKEN_LOG_FILE=<path> bash token_cli.sh <mode>
#   mode: issue | refresh | ensure_valid_token | daemon
#
# 필수 환경변수: TOKEN_ENV_FILE (env.sh 경로)
# 선택: TOKEN_LOG_FILE, TOKEN_PID_FILE(daemon 시), TOKEN_REFRESH_INTERVAL(기본 480)
# base URL: TOKEN_BASE_URL → BF_DOMAIN → CEPH_DOMAIN → DOMAIN 순 fallback
# 의존: lib/token.sh, jq, curl
# =============================================================================

set +e
set -u

_TOKEN_CLI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_TOKEN_CLI_SCRIPT="$_TOKEN_CLI_DIR/token_cli.sh"
_LIB_ROOT="$(cd "$_TOKEN_CLI_DIR/.." && pwd)"

# JQ_CMD 설정 (token.sh 의존)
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

# 필수 설정 검사
if [[ -z "${TOKEN_ENV_FILE:-}" ]]; then
  echo "❌ TOKEN_ENV_FILE이 설정되지 않았습니다. 호출 전에 export 해주세요." 1>&2
  exit 1
fi
if [[ ! -f "$TOKEN_ENV_FILE" ]]; then
  echo "❌ env.sh 파일을 찾을 수 없습니다: $TOKEN_ENV_FILE" 1>&2
  exit 1
fi

# lib/token.sh 로드 (독립 실행 시 unset LIB_TOKEN_LOADED 후 강제 로드)
if [[ ! -f "$_TOKEN_CLI_DIR/token.sh" ]]; then
  echo "❌ lib/token.sh를 찾을 수 없습니다." 1>&2
  exit 1
fi
unset LIB_TOKEN_LOADED
source "$_TOKEN_CLI_DIR/token.sh"

TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-/dev/null}"
TOKEN_PID_FILE="${TOKEN_PID_FILE:-}"
TOKEN_DAEMON_LOG_FILE="${TOKEN_DAEMON_LOG_FILE:-$TOKEN_LOG_FILE}"
TOKEN_REFRESH_INTERVAL="${TOKEN_REFRESH_INTERVAL:-480}"
export TOKEN_LOG_FILE TOKEN_PID_FILE TOKEN_DAEMON_LOG_FILE TOKEN_REFRESH_INTERVAL
if [[ "$TOKEN_LOG_FILE" != "/dev/null" && -n "$TOKEN_LOG_FILE" ]]; then
  mkdir -p "$(dirname "$TOKEN_LOG_FILE")" 2>/dev/null || true
  token_log "INFO" "🚀 token_cli 시작 (MODE=${1:-?})"
fi
[[ -n "$TOKEN_PID_FILE" ]] && mkdir -p "$(dirname "$TOKEN_PID_FILE")" 2>/dev/null || true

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

_do_issue() {
  source "$TOKEN_ENV_FILE" 2>/dev/null || true
  [[ -z "${PASSWORD_BASE64:-}" && -n "${PASSWORD:-}" ]] && export PASSWORD_BASE64="$PASSWORD"
  [[ -z "${USER_ID:-}" && -n "${USER_EMAIL:-}" ]] && export USER_ID="$USER_EMAIL"
  local _base
  _base=$(_get_token_base)
  if [[ -z "$_base" ]]; then
    token_log "ERROR" "❌ base URL을 도출할 수 없습니다. BF_DOMAIN, CEPH_DOMAIN, DOMAIN 중 하나를 env.sh에 설정하세요."
    return 1
  fi
  bootfactory_issue_token "$_base" "$USER_ID" "$PASSWORD_BASE64"
}

_do_refresh() {
  source "$TOKEN_ENV_FILE" 2>/dev/null || true
  local _refresh="${REFRESH_TOKEN:-}"
  [[ -z "$_refresh" && -n "${BEARER_REFRESH_TOKEN:-}" ]] && _refresh="${BEARER_REFRESH_TOKEN}"
  local _base
  _base=$(_get_token_base)
  if [[ -z "$_base" ]]; then
    token_log "ERROR" "❌ base URL을 도출할 수 없습니다."
    return 1
  fi
  if bootfactory_refresh_token "$_base" "$_refresh"; then
    return 0
  fi
  token_log "WARN" "⚠️ Refresh Token 만료로 갱신 실패. 토큰 재발급을 시도합니다."
  _do_issue
  return $?
}

_do_ensure_valid_token() {
  run_ensure_valid_token \
    "bash '$_TOKEN_CLI_SCRIPT' issue" \
    "bash '$_TOKEN_CLI_SCRIPT' refresh" \
    "source '$TOKEN_ENV_FILE'"
}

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
    echo "  (호출 전 TOKEN_ENV_FILE, TOKEN_LOG_FILE, TOKEN_PID_FILE(daemon 시) export 필요)" 1>&2
    exit 1
    ;;
esac
