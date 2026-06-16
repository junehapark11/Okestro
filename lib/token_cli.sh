#!/bin/bash
# lib/token_cli.sh - 토큰 발급/갱신 CLI
#
# 사용: TOKEN_ENV_FILE=<env.sh> bash token_cli.sh {issue|refresh|ensure_valid_token|daemon}
# 필수: TOKEN_ENV_FILE   선택: TOKEN_LOG_FILE, TOKEN_PID_FILE(daemon), TOKEN_REFRESH_INTERVAL(기본 480)

set +e
set -u

_TOKEN_CLI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_TOKEN_CLI_SCRIPT="$_TOKEN_CLI_DIR/token_cli.sh"
_LIB_ROOT="$(cd "$_TOKEN_CLI_DIR/.." && pwd)"

# jq 경로 (시스템 → tools/jq → jq 순)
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

# 필수: TOKEN_ENV_FILE, env.sh 존재, token.sh 존재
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

# Cookie 인증 모드: ensure_valid_token은 불필요 — 시작 로그 없이 종료
if [[ "${1:-}" == "ensure_valid_token" ]]; then
  # shellcheck source=/dev/null
  source "$TOKEN_ENV_FILE" 2>/dev/null || true
  if portal_cookie_auth_active; then
    exit 0
  fi
fi

# 환경변수 기본값, 로그/PID 디렉터리 생성
TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-/dev/null}"
TOKEN_PID_FILE="${TOKEN_PID_FILE:-}"
TOKEN_DAEMON_LOG_FILE="${TOKEN_DAEMON_LOG_FILE:-$TOKEN_LOG_FILE}"
TOKEN_REFRESH_INTERVAL="${TOKEN_REFRESH_INTERVAL:-480}"
export TOKEN_LOG_FILE TOKEN_PID_FILE TOKEN_DAEMON_LOG_FILE TOKEN_REFRESH_INTERVAL
if [[ "$TOKEN_LOG_FILE" != "/dev/null" && -n "$TOKEN_LOG_FILE" ]]; then
  mkdir -p "$(dirname "$TOKEN_LOG_FILE")" 2>/dev/null || true
  token_log "🚀 토큰 CLI를 시작합니다. (MODE=${1:-?})"
fi
[[ -n "$TOKEN_PID_FILE" ]] && mkdir -p "$(dirname "$TOKEN_PID_FILE")" 2>/dev/null || true

# --- 함수 ---

# base URL: TOKEN_BASE_URL → BF_DOMAIN → CEPH_DOMAIN → DOMAIN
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
  # 제품별 경로 제거 (contrabass, viola, maestro 등)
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

# base URL 검사 (없으면 에러 로그 후 return 1)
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

# 토큰 갱신 (실패 시 issue로 fallback)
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

# 만료 시간 기반 스마트 갱신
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

# --- 진입점 ---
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
    # run_token_daemon은 무한 루프이므로 exit 없음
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
