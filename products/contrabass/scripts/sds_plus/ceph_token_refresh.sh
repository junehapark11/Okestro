#!/bin/bash
# ceph_token_refresh.sh — CEPH (SDS+) 토큰 CLI (lib/token_cli.sh 위임, cb_token_refresh.sh 와 동일 패턴)
# 사용법: bash ceph_token_refresh.sh {issue|refresh|ensure_valid_token|daemon}
# 데몬 시작/중지는 lib/token.sh 의 start_token_daemon / stop_token_daemon (ceph_main 래퍼)
# TOKEN_ENV_FILE 등은 contrabass main / ceph_main bootstrap에서 설정됨

set +e
set -u

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# products/contrabass/scripts/sds_plus → ../../../../lib (repo root lib)
_LIB="$(cd "$_SCRIPT_DIR/../../../../lib" 2>/dev/null && pwd)"

if [[ -z "${TOKEN_ENV_FILE:-}" ]]; then
  _ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$_SCRIPT_DIR")")}"
  _WS_LOGS="${LOG_ROOT:-$(cd "$(dirname "$(dirname "$_ROOT")")" 2>/dev/null && pwd)/logs}"
  export TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-$_ROOT/config/env.sh}"
  export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$_WS_LOGS/token.log}"
  export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$_WS_LOGS/token_daemon_ceph.pid}"
fi

[[ ! -f "${TOKEN_ENV_FILE:-}" ]] && { echo "❌ TOKEN_ENV_FILE 없음: $TOKEN_ENV_FILE" 1>&2; exit 1; }
[[ ! -f "$_LIB/token_cli.sh" ]] && { echo "❌ lib/token_cli.sh 없음" 1>&2; exit 1; }

exec bash "$_LIB/token_cli.sh" "$@"
