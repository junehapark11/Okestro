#!/bin/bash
# cb_common.sh - Contrabass 공통 설정
# 전제: repo lib/http.sh 필수 (safe_curl·safe_jq·build_curl_opts·resolve_jq_cmd)

# 이미 로드됐으면 재로드 스킵 (return 시 source 호출자인 contrabass_main에서 반환되므로 return 사용 안 함)
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then

# 스크립트/프로젝트/로그 경로
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}"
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
[[ -f "$ENV_FILE" ]] && source "$ENV_FILE"

echo "✅ env.sh 로드 완료"

resolve_jq_cmd "$_ROOT"
build_curl_opts --with-project

# -----------------------------------------------------------------------------
# cb_ensure_token_and_curl_opts [mode]
# 토큰 확인/갱신 후 env 재로드 및 CURL_OPTS 업데이트 (중복 제거용)
# mode: ensure_valid_token (기본) | refresh_or_issue
# - ensure_valid_token: ensure_valid_token만 실행
# - refresh_or_issue: refresh 시도, 실패 시 issue 시도
# -----------------------------------------------------------------------------
cb_ensure_token_and_curl_opts() {
  local mode="${1:-ensure_valid_token}"
  if [[ -n "$AUTH_COOKIE" ]]; then
    echo "✅ AUTH_COOKIE 모드: 토큰 갱신 불필요"
    source "$ENV_FILE"
    build_curl_opts --with-project
    export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID AUTH_COOKIE
    return 0
  fi
  if [[ "$mode" == "refresh_or_issue" ]]; then
    if bash "$SCRIPT_DIR/cb_token_refresh.sh" refresh 2>/dev/null; then
      echo "✅ 토큰 갱신 성공"
    elif bash "$SCRIPT_DIR/cb_token_refresh.sh" issue 2>/dev/null; then
      echo "✅ 새로운 토큰 발급 성공"
    else
      echo "❌ 토큰 갱신/발급 실패"
      return 1
    fi
  else
    if ! bash "$SCRIPT_DIR/cb_token_refresh.sh" ensure_valid_token 2>/dev/null; then
      echo "❌ 토큰 확인 실패"
      return 1
    fi
    echo "✅ 토큰 상태 확인 완료"
  fi
  source "$ENV_FILE"
  build_curl_opts --with-project
  export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID AUTH_COOKIE
  return 0
}

# 리소스 위저드: 이미 고른 공급자·프로젝트·이미지 누적 표시 (인자: project | image | volume)
_cb_print_selected_resources_summary() {
  local phase="${1:-volume}"
  : "${PURPLE:=}" "${NC:=}"
  echo ""
  echo "📌 선택된 리소스"
  if [[ -n "${PROVIDER_ID:-}" ]]; then
    if [[ -n "${PROVIDER_NAME:-}" && "${PROVIDER_NAME}" != "${PROVIDER_ID}" ]]; then
      echo -e "   • 공급자  : ${PURPLE}${PROVIDER_NAME} (${PROVIDER_ID})${NC}"
    else
      echo -e "   • 공급자  : ${PURPLE}${PROVIDER_ID}${NC}"
    fi
  fi
  if [[ "$phase" == "image" || "$phase" == "volume" ]] && [[ -n "${PROJECT_ID:-}" ]]; then
    if [[ -n "${PROJECT_NAME:-}" && "${PROJECT_NAME}" != "${PROJECT_ID}" ]]; then
      echo -e "   • 프로젝트: ${PURPLE}${PROJECT_NAME} (${PROJECT_ID})${NC}"
    else
      echo -e "   • 프로젝트: ${PURPLE}${PROJECT_ID}${NC}"
    fi
  fi
  if [[ "$phase" == "volume" ]] && [[ -n "${IMAGE_ID:-}" ]]; then
    echo -e "   • 이미지  : ${PURPLE}${IMAGE_ID}${NC}"
  fi
  echo ""
  echo ""
}

export CB_COMMON_LOADED="true"
fi
