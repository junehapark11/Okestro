#!/bin/bash
# lib/http.sh - HTTP/JSON 공통 (제품 모듈에서 공용)
# 의존: source 전에 lib/env_check.sh 로드 필요 (JQ_PATH, CURL_PATH 설정)
# 사용: source 후 resolve_jq_cmd 호출, build_curl_opts [--with-project] 호출

# 중복 로딩 방지
if [[ "${LIB_HTTP_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export LIB_HTTP_LOADED="true"

# =============================================================================
# resolve_jq_cmd [PROJECT_ROOT]
# JQ_CMD 설정: JQ_PATH → 시스템 jq → 프로젝트 루트/jq → ./jq 순
# =============================================================================
resolve_jq_cmd() {
  local root="${1:-${PROJECT_ROOT:-}}"
  if [[ -n "$JQ_PATH" ]]; then
    JQ_CMD="$JQ_PATH"
  elif command -v jq >/dev/null 2>&1; then
    JQ_CMD="jq"
  elif [[ -n "$root" && -f "$root/jq" ]]; then
    JQ_CMD="$root/jq"
    chmod +x "$JQ_CMD" 2>/dev/null
  elif [[ -f "./jq" ]]; then
    JQ_CMD="./jq"
    chmod +x "$JQ_CMD" 2>/dev/null
  else
    echo "⚠️  jq를 찾을 수 없습니다. JSON 파싱이 실패할 수 있습니다." >&2
    JQ_CMD="jq"
  fi
}

# =============================================================================
# build_curl_opts [--with-project]
# CURL_OPTS 배열 구성. 인증 헤더(ACCESS_TOKEN 또는 COOKIE_HEADER) 추가.
# --with-project 이면 X-Project-Id, X-Provider-Id 추가 (Contrabass 등)
# =============================================================================
build_curl_opts() {
  CURL_OPTS=(
    -ks
    -H "Content-Type: application/json"
  )
  if [[ "${1:-}" == "--with-project" ]]; then
    [[ -n "${PROJECT_ID:-}" ]] && CURL_OPTS+=(-H "X-Project-Id: $PROJECT_ID")
    [[ -n "${PROVIDER_ID:-}" ]] && CURL_OPTS+=(-H "X-Provider-Id: $PROVIDER_ID")
  else
    [[ -n "${PROVIDER_ID:-}" ]] && CURL_OPTS+=(-H "X-Provider-Id: $PROVIDER_ID")
  fi
  if [[ -n "${ACCESS_TOKEN:-}" ]]; then
    CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
  elif [[ -n "${COOKIE_HEADER:-}" ]]; then
    CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
  fi
}

# =============================================================================
# safe_parse_json: jq로 JSON 필터 적용, 결과가 없거나 null이면 return 1 (HTTP 에러 본문 출력용)
# =============================================================================
safe_parse_json() {
  local filter="$1"
  local input="$2"
  local result
  local jq_cmd="${JQ_PATH:-jq}"
  result=$($jq_cmd -r "$filter" <<<"$input" 2>/dev/null)
  if [[ -z "$result" || "$result" == "null" ]]; then
    return 1
  fi
  echo "$result"
  return 0
}

# =============================================================================
# safe_curl(): 안정적인 curl 호출 래퍼 (공통)
# =============================================================================
safe_curl() {
  local desc="$1"
  shift
  local curl_cmd="${CURL_PATH:-curl}"
  local http_response http_code http_body
  local curl_opts="${CURL_OPTS:-}"
  http_response=$($curl_cmd $curl_opts -s -L -w "\n%{http_code}" "$@" 2>/dev/null)
  http_code=$(tail -n1 <<<"$http_response")
  http_body=$(sed '$d' <<<"$http_response")

  if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
    echo "❌ HTTP 실패 ($desc): 코드 $http_code" >&2
    echo "   → 응답 내용:" >&2
    if [[ -z "$http_body" ]]; then
      echo "     (본문 없음)" >&2
    elif safe_parse_json '.' "$http_body" >/dev/null 2>&1; then
      safe_parse_json '.' "$http_body" | sed 's/^/     /' | head -20 >&2
      [[ $(safe_parse_json '.' "$http_body" | wc -l) -gt 20 ]] \
        && echo "     ... (더 많은 내용이 있습니다)" >&2
    else
      echo "$http_body" | fold -s -w 80 | sed 's/^/     /' | head -20 >&2
      [[ $(echo "$http_body" | wc -l) -gt 20 ]] \
        && echo "     ... (더 많은 내용이 있습니다)" >&2
    fi
    export SAFE_CURL_HTTP_CODE="$http_code"
    return 1
  fi
  printf "%s" "$http_body"
  return 0
}

# =============================================================================
# safe_jq(): jq 필터 안전 실행 (하위 호환)
# =============================================================================
safe_jq() {
  local filter="$1"
  local input="$2"
  echo "$input" | $JQ_CMD -r "$filter" 2>/dev/null || echo ""
}
