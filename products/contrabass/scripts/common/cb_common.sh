#!/bin/bash
# cb_common.sh - Contrabass 공통 설정
# 전제: repo lib/http.sh 필수 (safe_curl·safe_jq·build_curl_opts·resolve_jq_cmd)

# 이미 로드됐으면 재로드 스킵 (return 시 source 호출자인 contrabass_main에서 반환되므로 return 사용 안 함)
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then

# 스크립트/프로젝트/로그 경로
CB_COMMON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_DIR="$CB_COMMON_DIR"
_ROOT="${CB_ROOT:-${PROJECT_ROOT:-$(dirname "$(dirname "$CB_COMMON_DIR")")}}"
CB_ROOT="$_ROOT"
export CB_COMMON_DIR CB_ROOT
LOG_ROOT="${LOG_ROOT:-$(cd "$_ROOT/../.." 2>/dev/null && pwd)/logs}"
ENV_FILE="$_ROOT/config/env.sh"

# lib 경로 (LIB_ROOT → _ROOT/../../lib → _ROOT/lib 순)
# _ROOT = products/contrabass, repo root lib = _ROOT/../../lib
_LIB="${LIB_ROOT:-}"
[[ -z "$_LIB" || ! -f "$_LIB/env_check.sh" ]] && _LIB="$(cd "$_ROOT/../../lib" 2>/dev/null && pwd)"
[[ -z "$_LIB" || ! -f "$_LIB/env_check.sh" ]] && _LIB="$_ROOT/lib"

source "$_LIB/env_check.sh"

HTTP_SH="$_LIB/http.sh"
if [[ ! -f "$HTTP_SH" ]]; then
  echo "❌ Contrabass 공통: lib/http.sh 없음" >&2
  echo "   기대 경로:" >&2
  echo "   $HTTP_SH" >&2
  echo "" >&2
  echo "   안내: repo 루트 기준 products/contrabass → ../../lib 이 존재하는지 확인하세요." >&2
  return 1 2>/dev/null || exit 1
fi
source "$HTTP_SH" || {
  echo "❌ Contrabass 공통: http.sh 로드 실패" >&2
  return 1 2>/dev/null || exit 1
}

# env.sh 로드 (필수 환경변수 검사는 main.sh에서만 수행)
if [[ -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  source "$ENV_FILE"
  if [[ "${CB_COMMON_QUIET:-}" != "1" ]]; then
    echo "✅ env.sh 로드 완료"
  fi
else
  if [[ "${CB_COMMON_QUIET:-}" != "1" ]]; then
    echo "⚠️ env.sh 없음 (건너뜀): $ENV_FILE" >&2
  fi
fi

resolve_jq_cmd "$_ROOT"

# Cookie 인증 모드 여부 (lib/token.sh portal_cookie_auth_active 위임, 미로드 시 폴백)
contrabass_cookie_auth_active() {
  if declare -f portal_cookie_auth_active &>/dev/null; then
    portal_cookie_auth_active
    return $?
  fi
  case "${CONTRABASS_AUTH_MODE:-}" in
    cookie) return 0 ;;
    token)  return 1 ;;
  esac
  [[ -n "${AUTH_COOKIE:-}" && -z "${ACCESS_TOKEN:-}" ]]
}

# API 호출 시 Bearer 사용 여부 (Cookie 모드면 env.sh의 ACCESS_TOKEN 잔존값 무시)
contrabass_use_bearer_auth() {
  if contrabass_cookie_auth_active; then
    return 1
  fi
  [[ -n "${ACCESS_TOKEN:-}" ]]
}

# env 재로드 + CURL_OPTS (try_step·삭제·cb_ensure_token 공통)
cb_reload_env_and_curl_opts() {
  if [[ -f "$ENV_FILE" ]]; then
    # shellcheck source=/dev/null
    source "$ENV_FILE"
  fi
  export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID PROVIDER_ID AUTH_COOKIE USER_ID
  if declare -f build_curl_opts >/dev/null 2>&1 && ! contrabass_cookie_auth_active; then
    build_curl_opts --with-project
    if declare -f http_append_cmp_session_headers >/dev/null 2>&1; then
      http_append_cmp_session_headers
    fi
  else
    CURL_OPTS=(
      -ks
      -H "Content-Type: application/json"
      -H "X-Project-Id: ${PROJECT_ID:-}"
      -H "X-Provider-Id: ${PROVIDER_ID:-}"
    )
    if contrabass_use_bearer_auth; then
      CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
    elif [[ -n "${AUTH_COOKIE:-}" ]]; then
      CURL_OPTS+=(-H "Cookie: $AUTH_COOKIE")
    fi
  fi
}

cb_reload_env_and_curl_opts

# 토큰 확인/갱신 후 env·CURL_OPTS 갱신 (try_step 외 API 호출 전)
# mode: ensure_valid_token (기본) | refresh_or_issue
cb_ensure_token_and_curl_opts() {
  local mode="${1:-ensure_valid_token}"
  local _quiet=0
  [[ "${TOKEN_QUIET:-}" == "1" || "${CB_COMMON_QUIET:-}" == "1" ]] && _quiet=1

  if contrabass_cookie_auth_active; then
    [[ "$_quiet" -eq 0 ]] && echo "✅ AUTH_COOKIE 모드: 토큰 갱신 불필요"
    cb_reload_env_and_curl_opts
    return 0
  fi

  if [[ "$mode" == "refresh_or_issue" ]]; then
    if ! bash "$CB_COMMON_DIR/cb_token_refresh.sh" refresh 2>/dev/null && \
       ! bash "$CB_COMMON_DIR/cb_token_refresh.sh" issue 2>/dev/null; then
      [[ "$_quiet" -eq 0 ]] && echo "❌ 토큰 갱신/발급 실패" >&2
      return 1
    fi
  else
    if ! bash "$CB_COMMON_DIR/cb_token_refresh.sh" ensure_valid_token 2>/dev/null; then
      [[ "$_quiet" -eq 0 ]] && echo "❌ 토큰 확인 실패" >&2
      return 1
    fi
  fi

  cb_reload_env_and_curl_opts
  return 0
}

# TOKEN_ENV_FILE mtime 변경 시 조건부 CURL_OPTS 재로드
cb_sync_auth_state_if_changed() {
  local env_file="${TOKEN_ENV_FILE:-${ENV_FILE:-}}"
  [[ ! -f "$env_file" ]] && return 0
  local mtime
  mtime=$(stat -c %Y "$env_file" 2>/dev/null || stat -f %m "$env_file" 2>/dev/null || echo "0")
  if [[ "$mtime" -gt "${_LAST_TOKEN_ENV_MTIME:-0}" ]]; then
    cb_reload_env_and_curl_opts
    _LAST_TOKEN_ENV_MTIME="$mtime"
  fi
}

export CB_COMMON_LOADED="true"
fi
