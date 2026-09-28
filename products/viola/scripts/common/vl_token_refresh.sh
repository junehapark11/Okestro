#!/bin/bash
# vl_token_refresh.sh — VIOLA 토큰 CLI (lib/token_cli.sh 위임)
# 사용법: bash vl_token_refresh.sh {issue|refresh|ensure_valid_token|daemon}
# TOKEN_ENV_FILE 등은 main.sh bootstrap에서 설정됨

set +e
set -u

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# products/viola/scripts/common → ../../../lib
_LIB="$(cd "$_SCRIPT_DIR/../../../lib" 2>/dev/null && pwd)"

if [[ -z "${TOKEN_ENV_FILE:-}" ]]; then
  _ROOT="${PROJECT_ROOT:-$(cd "$_SCRIPT_DIR/../.." && pwd)}"
  _WS_LOGS="${LOG_ROOT:-$(cd "$(dirname "$(dirname "$_ROOT")")" 2>/dev/null && pwd)/logs}"
  export TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-${VL_CONFIG_DIR:-$_ROOT/config}/env.sh}"
  export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$_WS_LOGS/token_viola.log}"
  export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$_WS_LOGS/token_daemon_vl.pid}"
  export TOKEN_BEARER_MODE="true"
fi

[[ ! -f "${TOKEN_ENV_FILE:-}" ]] && { echo "❌ TOKEN_ENV_FILE 없음: $TOKEN_ENV_FILE" 1>&2; exit 1; }
[[ ! -f "$_LIB/token_cli.sh" ]] && { echo "❌ lib/token_cli.sh 없음" 1>&2; exit 1; }

exec bash "$_LIB/token_cli.sh" "$@"
