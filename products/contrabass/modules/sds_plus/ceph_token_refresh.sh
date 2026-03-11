#!/bin/bash
# ceph_token_refresh.sh — Ceph SDS+ 통합 토큰 관리 스크립트
# 사용법: 
#   bash ceph_token_refresh.sh issue   - 최초 토큰 발급
#   bash ceph_token_refresh.sh refresh - 토큰 갱신
#   bash ceph_token_refresh.sh daemon  - 백그라운드 자동 갱신 데몬

set +e  # 오류나도 종료하지 않음
set -u

# CEPH_SCRIPT_DIR이 있으면 사용, 없으면 계산 (modules/sds_plus 하위이므로 프로젝트 루트는 두 단계 상위)
SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}"
ENV_FILE="$_ROOT/config/env/env.sh"
_LOG_BASE="${TOKEN_LOG_DIR:-${LOG_ROOT:-$(cd "$_ROOT/../.." 2>/dev/null && pwd)/logs}}"
LOG_FILE="$_LOG_BASE/token.log"
PID_FILE="$_LOG_BASE/token_daemon_ceph.pid"

# JQ_CMD 설정 (항상 먼저 설정)
if command -v jq >/dev/null 2>&1; then
  JQ_CMD="jq"
elif [[ -f "$_ROOT/jq" ]] && "$_ROOT/jq" --version >/dev/null 2>&1; then
  JQ_CMD="$_ROOT/jq"
else
  JQ_CMD="jq"  # 기본값
fi

# ceph_common.sh 로드 시도 (실패해도 계속 진행)
if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/ceph_common.sh" 2>/dev/null || true
fi

# 로그 디렉토리 생성
mkdir -p "$(dirname "$LOG_FILE")"

# 공통 lib/token.sh 로드 (automation-unified/lib, products/contrabass → ../../lib)
_TOKEN_LIB="$(cd "$_ROOT/../../lib" 2>/dev/null && pwd)"
if [[ -f "$_TOKEN_LIB/token.sh" ]]; then
  source "$_TOKEN_LIB/token.sh"
else
  echo "❌ lib/token.sh를 찾을 수 없습니다. common-rf 레포 루트에서 실행해 주세요." 1>&2
  exit 1
fi
TOKEN_ENV_FILE="$ENV_FILE"
TOKEN_LOG_FILE="$LOG_FILE"
TOKEN_PID_FILE="$PID_FILE"
TOKEN_REFRESH_INTERVAL="${TOKEN_REFRESH_INTERVAL:-480}"

# ensure_valid_token: lib token_core run_ensure_valid_token 래퍼 (Ceph용)
ensure_valid_token() {
  run_ensure_valid_token \
    "bash $SCRIPT_DIR/ceph_token_refresh.sh issue" \
    "bash $SCRIPT_DIR/ceph_token_refresh.sh refresh" \
    "source $ENV_FILE"
}

# 첫 번째 인자로 모드 결정
MODE="${1:-refresh}"

# =============================================================================
# 최초 토큰 발급 (lib token_bootfactory 사용, Ceph base_domain)
# base: CEPH_DOMAIN에서 /storage/ceph/api* 제거 (trailing slash 대응)
# =============================================================================
issue_token() {
    [[ -f "$ENV_FILE" ]] && source "$ENV_FILE"
    local _base="${CEPH_DOMAIN%%/storage/ceph/api*}"
    bootfactory_issue_token "${_base}" "$USER_ID" "$PASSWORD_BASE64"
}

# =============================================================================
# 토큰 갱신 (lib token_bootfactory 사용, 실패 시 issue 재시도)
# =============================================================================
refresh_token() {
    [[ -f "$ENV_FILE" ]] && source "$ENV_FILE"
    local _base="${CEPH_DOMAIN%%/storage/ceph/api*}"
    if bootfactory_refresh_token "${_base}" "$REFRESH_TOKEN"; then
        return 0
    fi
    token_log "WARN" "⚠️ Refresh Token 만료 등으로 갱신 실패. 최초 발급 재시도."
    issue_token
    return $?
}

# update_token_env: lib/token.sh에서 제공

# =============================================================================
# 데몬 모드 (lib token_core run_token_daemon 사용)
# =============================================================================
run_daemon() {
    run_token_daemon \
        "bash $SCRIPT_DIR/ceph_token_refresh.sh issue" \
        "bash $SCRIPT_DIR/ceph_token_refresh.sh refresh" \
        "source $ENV_FILE"
}

# =============================================================================
# 메인 실행 로직
# =============================================================================

# 환경 변수 로드
if [[ -f "$ENV_FILE" ]]; then
    source "$ENV_FILE"
else
    echo "❌ env.sh 파일을 찾을 수 없습니다."
    exit 1
fi

case "$MODE" in
    issue)
        # 최초 토큰 발급만 실행
        issue_token
        exit $?
        ;;

    refresh)
        # 토큰 갱신만 실행
        refresh_token
        exit $?
        ;;

    ensure_valid_token)
        # 스마트 토큰 관리 (만료 시간 기반)
        ensure_valid_token
        exit $?
        ;;

    daemon)
        # 백그라운드 갱신 데몬 모드
        run_daemon
        ;;

    *)
        echo "사용법: $0 {issue|refresh|ensure_valid_token|daemon}"
        echo "  issue              : 최초 토큰 발급만 수행"
        echo "  refresh            : 토큰 갱신만 수행"
        echo "  ensure_valid_token : 스마트 토큰 관리 (만료 시간 기반)"
        echo "  daemon             : 백그라운드에서 주기적으로 토큰 갱신"
        exit 1
        ;;
esac
