#!/bin/bash
# cb_common.sh - Contrabass 공통 설정

# 이미 로드됐으면 즉시 종료
if [[ "${CB_COMMON_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export CB_COMMON_LOADED="true"

# 스크립트/프로젝트/로그 경로
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}"
LOG_ROOT="${LOG_ROOT:-$(cd "$_ROOT/../.." 2>/dev/null && pwd)/logs}"
ENV_FILE="$_ROOT/config/env.sh"

# lib 경로 (LIB_ROOT → _ROOT/../lib → _ROOT/lib 순)
_LIB="${LIB_ROOT:-}"
[[ -z "$_LIB" || ! -f "$_LIB/env_check.sh" ]] && _LIB="$(cd "$_ROOT/../lib" 2>/dev/null && pwd)"
[[ -z "$_LIB" || ! -f "$_LIB/env_check.sh" ]] && _LIB="$_ROOT/lib"

# env_check, http 로드
source "$_LIB/env_check.sh"
[[ -f "$_LIB/http.sh" ]] && source "$_LIB/http.sh"

# env.sh 없으면 에러
if [[ ! -f "$ENV_FILE" ]]; then
  echo "⚠️ env.sh 파일이 존재하지 않습니다."
  echo ""
  exit 1
fi

source "$ENV_FILE"

# DOMAIN, PROJECT_ID, PROVIDER_ID 필수
if [[ -z "$DOMAIN" || -z "$PROJECT_ID" || -z "$PROVIDER_ID" ]]; then
  echo "❌ DOMAIN, PROJECT_ID, PROVIDER_ID가 필요합니다."
  echo ""
  exit 1
fi

# COOKIE_HEADER 또는 ACCESS_TOKEN 중 하나 필수
if [[ -z "$COOKIE_HEADER" && -z "$ACCESS_TOKEN" ]]; then
  echo "❌ COOKIE_HEADER 또는 ACCESS_TOKEN이 필요합니다."
  echo ""
  exit 1
fi

echo "✅ 환경 변수 로딩 완료: env.sh"
echo ""

# lib/http.sh 있으면 그쪽 JQ·CURL 사용, 없으면 아래 fallback
if [[ -f "$_LIB/http.sh" ]] && declare -f resolve_jq_cmd &>/dev/null; then
  resolve_jq_cmd "$_ROOT"
  build_curl_opts --with-project
else
  # JQ 경로 결정 (JQ_PATH → jq → _ROOT/jq → ./jq)
  if [[ -n "${JQ_PATH:-}" ]]; then
    JQ_CMD="$JQ_PATH"
  elif command -v jq >/dev/null 2>&1; then
    JQ_CMD="jq"
  elif [[ -f "$_ROOT/jq" ]]; then
    JQ_CMD="$_ROOT/jq"
    chmod +x "$JQ_CMD" 2>/dev/null
  elif [[ -f "./jq" ]]; then
    JQ_CMD="./jq"
    chmod +x "$JQ_CMD" 2>/dev/null
  else
    JQ_CMD="jq"
  fi

  # CURL 기본 옵션 + 인증 헤더 (Bearer 또는 Cookie)
  CURL_OPTS=(-ks -H "Content-Type: application/json" -H "X-Project-Id: $PROJECT_ID" -H "X-Provider-Id: $PROVIDER_ID")
  [[ -n "$ACCESS_TOKEN" ]] && CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
  [[ -z "$ACCESS_TOKEN" && -n "$COOKIE_HEADER" ]] && CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")

  # 2xx 아니면 에러 출력 후 return 1
  safe_curl() {
    local desc="$1"; shift
    local c="${CURL_PATH:-curl}"
    local r=$($c "${CURL_OPTS[@]}" -s -L -w "\n%{http_code}" "$@" 2>/dev/null)
    local code=$(tail -n1 <<<"$r")
    local body=$(sed '$d' <<<"$r")
    if [[ "$code" -lt 200 || "$code" -ge 300 ]]; then
      echo "❌ HTTP 실패 ($desc): 코드 $code" >&2
      echo "$body" | head -20 >&2
      export SAFE_CURL_HTTP_CODE="$code"
      return 1
    fi
    printf "%s" "$body"
    return 0
  }

  # jq -r로 JSON 필드 추출
  safe_jq() {
    echo "$2" | $JQ_CMD -r "$1" 2>/dev/null || echo ""
  }
fi

# -----------------------------------------------------------------------------
# cb_ensure_token_and_curl_opts [mode]
# 토큰 확인/갱신 후 env 재로드 및 CURL_OPTS 업데이트 (중복 제거용)
# mode: ensure_valid_token (기본) | refresh_or_issue
# - ensure_valid_token: ensure_valid_token만 실행
# - refresh_or_issue: refresh 시도, 실패 시 issue 시도
# -----------------------------------------------------------------------------
cb_ensure_token_and_curl_opts() {
  local mode="${1:-ensure_valid_token}"
  if [[ -n "$COOKIE_HEADER" ]]; then
    echo "✅ COOKIE_HEADER 모드: 토큰 갱신 불필요"
    source "$ENV_FILE"
    declare -f build_curl_opts &>/dev/null && build_curl_opts --with-project || {
      CURL_OPTS=(-ks -H "Content-Type: application/json" -H "X-Project-Id: $PROJECT_ID" -H "X-Provider-Id: $PROVIDER_ID")
      CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
    }
    export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID COOKIE_HEADER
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
  declare -f build_curl_opts &>/dev/null && build_curl_opts --with-project || {
    CURL_OPTS=(-ks -H "Content-Type: application/json" -H "X-Project-Id: $PROJECT_ID" -H "X-Provider-Id: $PROVIDER_ID")
    [[ -n "$ACCESS_TOKEN" ]] && CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
    [[ -z "$ACCESS_TOKEN" && -n "$COOKIE_HEADER" ]] && CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
  }
  export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID COOKIE_HEADER
  return 0
}
