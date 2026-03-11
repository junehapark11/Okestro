#!/bin/bash
#Contrabass 3.0.4 공통 함수/설정

# 중복 로딩 방지
if [[ "${CB_COMMON_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export CB_COMMON_LOADED="true"

# 현재 스크립트 위치 기준 (modules/contrabass 하위이므로 프로젝트 루트는 두 단계 상위)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}"
# automation-unified/logs (products/contrabass → ../../logs)
LOG_ROOT="${LOG_ROOT:-$(cd "$_ROOT/../.." 2>/dev/null && pwd)/logs}"
ENV_FILE="$_ROOT/config/env/env.sh"

# 공통 lib: LIB_ROOT(상위 automation-unified/lib) 우선, 없으면 _ROOT/lib
_LIB="${LIB_ROOT:-}"
[[ -z "$_LIB" || ! -f "$_LIB/env_check.sh" ]] && _LIB="$(cd "$_ROOT/../lib" 2>/dev/null && pwd)"
[[ -z "$_LIB" || ! -f "$_LIB/env_check.sh" ]] && _LIB="$_ROOT/lib"

# 공통 함수 로드 (env_check → http) 후 lib/http.sh 로드
source "$_LIB/env_check.sh"
if [[ -f "$_LIB/http.sh" ]]; then
  source "$_LIB/http.sh"
fi

# =============================================================================
# 환경 변수 로딩 (env.sh) 및 필수 값 유효성 검사
# =============================================================================
# if [[ -f "$ENV_FILE" ]]; then
#   source "$ENV_FILE"

#   case "${ENVIRONMENT,,}" in
#     auth)
#       if [[ -n "$DOMAIN" && -n "$PROJECT_ID" && -n "$COOKIE" ]]; then
#         echo "✅ 환경 변수 로딩 완료: env.sh"
#         echo "   - ENVIRONMENT: $ENVIRONMENT"
#         echo ""
#       else
#         echo "❌ [Auth] 환경에서 DOMAIN, PROJECT_ID, COOKIE가 모두 필요합니다."
#         echo ""
#         exit 1
#       fi
#       ;;
#     noauth)
#       if [[ -n "$DOMAIN" && -n "$PROJECT_ID" ]]; then
#         echo "✅ 환경 변수 로딩 완료: env.sh"
#         echo "   - ENVIRONMENT: $ENVIRONMENT"
#         echo ""
#       else
#         echo "❌ [NoAuth] 환경에서 DOMAIN, PROJECT_ID가 필요합니다."
#         echo ""
#         exit 1
#       fi
#       ;;
#     *)
#       echo "❌ ENVIRONMENT 값이 유효하지 않습니다: $ENVIRONMENT"
#       echo ""
#       exit 1
#       ;;
#   esac
# else
#   echo "⚠️ env.sh 파일이 존재하지 않습니다."
#   echo ""
#   exit 1
# fi

# Mac 호환 테스트
if [[ -f "$ENV_FILE" ]]; then
  source "$ENV_FILE"

  if [[ -n "$DOMAIN" && -n "$PROJECT_ID" && -n "$PROVIDER_ID" && (-n "$COOKIE_HEADER" || -n "$ACCESS_TOKEN") ]]; then
    echo "✅ 환경 변수 로딩 완료: env.sh"
    echo ""
  else
    echo "❌ DOMAIN, PROJECT_ID, PROVIDER_ID, (COOKIE_HEADER 또는 ACCESS_TOKEN)이 필요합니다."
    echo ""
    exit 1
  fi
else
  echo "⚠️ env.sh 파일이 존재하지 않습니다."
  echo ""
  exit 1
fi

# lib/http.sh 사용: JQ_CMD 설정 및 CURL_OPTS 구성 (Contrabass는 X-Project-Id 포함)
if [[ -f "$_LIB/http.sh" ]]; then
  resolve_jq_cmd "$_ROOT"
  build_curl_opts --with-project
else
  # lib 미사용 시 기존 인라인 설정 (fallback)
  if [[ -n "$JQ_PATH" ]]; then JQ_CMD="$JQ_PATH"
  elif command -v jq >/dev/null 2>&1; then JQ_CMD="jq"
  elif [[ -f "$_ROOT/jq" ]]; then JQ_CMD="$_ROOT/jq"; chmod +x "$JQ_CMD" 2>/dev/null
  elif [[ -f "./jq" ]]; then JQ_CMD="./jq"; chmod +x "$JQ_CMD" 2>/dev/null
  else JQ_CMD="jq"; fi
  CURL_OPTS=(-ks -H "Content-Type: application/json" -H "X-Project-Id: $PROJECT_ID" -H "X-Provider-Id: $PROVIDER_ID")
  [[ -n "$ACCESS_TOKEN" ]] && CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN") || [[ -n "$COOKIE_HEADER" ]] && CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
  safe_curl() { local desc="$1"; shift; local c="${CURL_PATH:-curl}"; local r=$($c "${CURL_OPTS[@]}" -s -L -w "\n%{http_code}" "$@" 2>/dev/null); local code=$(tail -n1 <<<"$r"); local body=$(sed '$d' <<<"$r"); if [[ "$code" -lt 200 || "$code" -ge 300 ]]; then echo "❌ HTTP 실패 ($desc): 코드 $code" >&2; echo "$body" | head -20 >&2; export SAFE_CURL_HTTP_CODE="$code"; return 1; fi; printf "%s" "$body"; return 0; }
  safe_jq() { echo "$2" | $JQ_CMD -r "$1" 2>/dev/null || echo ""; }
fi