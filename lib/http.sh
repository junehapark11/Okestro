#!/bin/bash
# =============================================================================
# lib/http.sh - 공통 HTTP/curl 레이어 (cb, vl 공용)
# =============================================================================
# - curl 실행 경로: CURL_PATH (env_check에서 설정)
# - 공통 옵션: HTTP_BASE_OPTS, HTTP_HEADERS 배열
# - body/status/stderr 분리: HTTP_BODY, HTTP_STATUS, HTTP_TIME, HTTP_STDERR
# - 공통 디버그: HTTP_DEBUG=true 시 마스킹된 curl 명령 출력
# - eval 미사용: 배열 기반 실행만
#
# 의존: lib/env_check.sh (CURL_PATH, JQ_PATH), lib/ui.sh (preview_secret, 색상)
# =============================================================================

# 중복 로딩 방지
if [[ "${LIB_HTTP_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export LIB_HTTP_LOADED="true"

# -----------------------------------------------------------------------------
# 기본값 (제품에서 http_set_base_opts, http_set_headers 등으로 덮어씀)
# -----------------------------------------------------------------------------
HTTP_BASE_OPTS=(-s -S -k -L --connect-timeout 30 --max-time 30)
HTTP_HEADERS=()
HTTP_DEBUG="${HTTP_DEBUG:-false}"  # true 시 curl 명령 출력 (민감정보 마스킹)

# 메타데이터 마커 (body와 분리용, JSON에 나올 가능성 극히 낮음)
_HTTP_META_PREFIX="___LIBHTTP_META_"
_HTTP_META_SUFFIX="___"

# -----------------------------------------------------------------------------
# 디버그 로그 (민감정보 마스킹)
# -----------------------------------------------------------------------------
_http_debug_log() {
  [[ "$HTTP_DEBUG" == "true" ]] || return 0
  local line="$*"
  # Authorization, Cookie, Bearer 토큰 마스킹
  line=$(echo "$line" | sed -E \
    's/(Authorization:|Bearer )[^[:space:]]+/Authorization: Bearer ***MASKED***/g; \
      s/(Cookie: )[^[:space:]]+/\1***MASKED***/g; \
      s/-H "Cookie: [^"]+"/-H "Cookie: ***MASKED***"/g')
  echo "[HTTP_DEBUG] $line" >&2
}

# -----------------------------------------------------------------------------
# 옵션/헤더 설정 (제품별 초기화용)
# -----------------------------------------------------------------------------
# http_set_base_opts -s -S -k -L --connect-timeout 10 --max-time 60
http_set_base_opts() {
  HTTP_BASE_OPTS=("$@")
}

# http_set_headers -H "Content-Type: application/json" -H "X-Provider-Id: $ID"
http_set_headers() {
  HTTP_HEADERS=("$@")
}

# -----------------------------------------------------------------------------
# 저수준 실행: http_request METHOD URL [BODY] [--extra-opts ...]
# 결과: HTTP_STATUS, HTTP_BODY, HTTP_TIME, HTTP_STDERR (전역)
# return: 2xx 성공 0, 그 외 1
# -----------------------------------------------------------------------------
http_request() {
  local method="$1"
  local url="$2"
  local body="${3:-}"
  shift 3
  local extra_opts=("$@")

  local curl_bin="${CURL_PATH:-curl}"
  local stderr_file
  stderr_file=$(mktemp 2>/dev/null) || return 1
  local body_file=""

  # 명령 배열 구성 (eval 없음)
  local -a cmd
  cmd=("$curl_bin")
  cmd+=("${HTTP_BASE_OPTS[@]}")
  cmd+=("${HTTP_HEADERS[@]}")
  cmd+=("${extra_opts[@]}")
  cmd+=(-X "$method")

  if [[ -n "$body" ]]; then
    body_file=$(mktemp 2>/dev/null) || { rm -f "$stderr_file" 2>/dev/null; return 1; }
    printf '%s' "$body" > "$body_file"
    cmd+=(-H "Content-Type: application/json" --data-binary "@$body_file")
  fi

  # -w: body 뒤에 마지막 줄로 메타데이터 추가
  cmd+=(-w "\n${_HTTP_META_PREFIX}%{http_code}_%{time_total}${_HTTP_META_SUFFIX}\n")
  cmd+=("$url")

  _http_debug_log "curl cmd: ${cmd[*]}"

  local raw
  raw=$("${cmd[@]}" 2>"$stderr_file")

  # stderr
  if [[ -s "$stderr_file" ]]; then
    HTTP_STDERR=$(<"$stderr_file")
  else
    HTTP_STDERR=""
  fi
  rm -f "$stderr_file" "$body_file" 2>/dev/null || true

  # body/status/time 분리 (마커: ___LIBHTTP_META_200_0.523___)
  local lastline
  lastline=$(echo "$raw" | tail -n1)
  HTTP_BODY=$(echo "$raw" | sed '$d')
  HTTP_STATUS=""
  HTTP_TIME=""

  local parsed
  parsed=$(echo "$lastline" | sed -n 's/.*___LIBHTTP_META_\([0-9]*\)_\([0-9.]*\)___/\1 \2/p')
  if [[ -n "$parsed" ]]; then
    HTTP_STATUS="${parsed%% *}"
    HTTP_TIME="${parsed#* }"
  fi

  # 2xx 성공 시 0
  if [[ "$HTTP_STATUS" =~ ^2[0-9][0-9]$ ]]; then
    return 0
  fi
  return 1
}

# -----------------------------------------------------------------------------
# safe_curl 스타일 래퍼 (cb 호환)
# http_safe METHOD URL [BODY] [--extra-opts ...]
# 성공 시 body 출력, 실패 시 stderr에 에러 출력 후 return 1
# -----------------------------------------------------------------------------
http_safe() {
  local desc="$1"
  local method="$2"
  local url="$3"
  local body="${4:-}"
  shift 4
  local extra_opts=("$@")

  local rc
  http_request "$method" "$url" "$body" "${extra_opts[@]}"
  rc=$?

  if (( rc != 0 )); then
    echo "❌ HTTP 실패 ($desc): 코드 ${HTTP_STATUS:-unknown}" >&2
    if [[ -n "$HTTP_BODY" ]]; then
      echo "   → 응답 내용:" >&2
      echo "$HTTP_BODY" | head -20 | sed 's/^/     /' >&2
      [[ $(echo "$HTTP_BODY" | wc -l) -gt 20 ]] && echo "     ... (더 많은 내용이 있습니다)" >&2
    else
      echo "   → (본문 없음)" >&2
    fi
    if [[ -n "$HTTP_STDERR" ]]; then
      echo "   → stderr:" >&2
      echo "$HTTP_STDERR" | head -5 | sed 's/^/     /' >&2
    fi
    export SAFE_CURL_HTTP_CODE="${HTTP_STATUS:-}"
    return 1
  fi
  printf '%s' "$HTTP_BODY"
  return 0
}

# -----------------------------------------------------------------------------
# jq 관련 (env_check의 JQ_PATH 사용)
# -----------------------------------------------------------------------------
resolve_jq_cmd() {
  local root="${1:-${PROJECT_ROOT:-}}"
  if [[ -n "$JQ_PATH" ]]; then
    JQ_CMD="$JQ_PATH"
  elif command -v jq &>/dev/null; then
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

safe_parse_json() {
  local filter="$1"
  local input="$2"
  local jq_cmd="${JQ_PATH:-jq}"
  local result
  result=$("$jq_cmd" -r "$filter" <<<"$input" 2>/dev/null)
  if [[ -z "$result" || "$result" == "null" ]]; then
    return 1
  fi
  echo "$result"
  return 0
}

safe_jq() {
  local filter="$1"
  local input="$2"
  local jq_cmd="${JQ_CMD:-${JQ_PATH:-jq}}"
  echo "$input" | "$jq_cmd" -r "$filter" 2>/dev/null || echo ""
}

# -----------------------------------------------------------------------------
# cb 하위 호환: build_curl_opts, safe_curl
# (기존 lib/http.sh 사용처가 점진적으로 전환할 때까지)
# -----------------------------------------------------------------------------
build_curl_opts() {
  CURL_OPTS=(-s -S -k -L -H "Content-Type: application/json")
  if [[ "${1:-}" == "--with-project" ]]; then
    [[ -n "${PROJECT_ID:-}" ]] && CURL_OPTS+=(-H "X-Project-Id: $PROJECT_ID")
    [[ -n "${PROVIDER_ID:-}" ]] && CURL_OPTS+=(-H "X-Provider-Id: $PROVIDER_ID")
  else
    [[ -n "${PROVIDER_ID:-}" ]] && CURL_OPTS+=(-H "X-Provider-Id: $PROVIDER_ID")
  fi
  if [[ -n "${ACCESS_TOKEN:-}" ]]; then
    CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
  elif [[ -n "${AUTH_COOKIE:-${COOKIE_HEADER:-}}" ]]; then
    CURL_OPTS+=(-H "Cookie: ${AUTH_COOKIE:-${COOKIE_HEADER:-}}")
  fi
}

# safe_curl "설명" -X GET "$URL"  (기존 인자 그대로 전달)
safe_curl() {
  local desc="$1"
  shift
  local curl_bin="${CURL_PATH:-curl}"
  local http_response http_code http_body
  local -a opts=("$@")
  http_response=$("$curl_bin" "${opts[@]}" -s -L -w "\n%{http_code}" 2>/dev/null)
  http_code=$(echo "$http_response" | tail -n1)
  http_body=$(echo "$http_response" | sed '$d')

  if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
    echo "❌ HTTP 실패 ($desc): 코드 $http_code" >&2
    echo "   → 응답 내용:" >&2
    if [[ -z "$http_body" ]]; then
      echo "     (본문 없음)" >&2
    elif safe_parse_json '.' "$http_body" &>/dev/null; then
      safe_parse_json '.' "$http_body" | sed 's/^/     /' | head -20 >&2
      [[ $(safe_parse_json '.' "$http_body" | wc -l) -gt 20 ]] && echo "     ... (더 많은 내용이 있습니다)" >&2
    else
      echo "$http_body" | fold -s -w 80 | sed 's/^/     /' | head -20 >&2
      [[ $(echo "$http_body" | wc -l) -gt 20 ]] && echo "     ... (더 많은 내용이 있습니다)" >&2
    fi
    export SAFE_CURL_HTTP_CODE="$http_code"
    return 1
  fi
  printf '%s' "$http_body"
  return 0
}
