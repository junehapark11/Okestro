#!/bin/bash
#Contrabass 3.0.4 공통 함수/설정

# 중복 로딩 방지
if [[ "${CB_COMMON_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export CB_COMMON_LOADED="true"

# # 현재 스크립트 위치 기준으로 env.sh 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SCRIPT_DIR/env.sh"

# 공통 함수들 로드 (safe_parse_json 함수 포함)
source "$(dirname "$SCRIPT_DIR")/common/common_check.sh"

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

  if [[ -n "$DOMAIN" && -n "$PROJECT_ID" && (-n "$COOKIE_HEADER" || -n "$ACCESS_TOKEN") ]]; then
    echo "✅ 환경 변수 로딩 완료: env.sh"
    echo ""
  else
    echo "❌ DOMAIN, PROJECT_ID, (COOKIE_HEADER 또는 ACCESS_TOKEN)이 필요합니다."
    echo ""
    exit 1
  fi
else
  echo "⚠️ env.sh 파일이 존재하지 않습니다."
  echo ""
  exit 1
fi


# =============================================================================
# 공통 CURL 옵션 설정
# =============================================================================
CURL_OPTS=(
  -ks
  -H "Content-Type: application/json"
  -H "X-Project-Id: $PROJECT_ID"
  -H "X-Provider-Id: $PROVIDER_ID"
)

# =============================================================================
# JSON 파서 설정 (로컬 jq가 있으면 사용, 없으면 프로젝트 jq 사용)
# =============================================================================
if [[ -n "$JQ_PATH" ]]; then
  JQ_CMD="$JQ_PATH"
elif command -v jq >/dev/null 2>&1; then
  JQ_CMD="jq"
elif [[ -f "$SCRIPT_DIR/../jq" ]]; then
  # 프로젝트 루트의 jq 사용
  JQ_CMD="$SCRIPT_DIR/../jq"
  chmod +x "$JQ_CMD" 2>/dev/null
elif [[ -f "./jq" ]]; then
  JQ_CMD="./jq"
  chmod +x "$JQ_CMD" 2>/dev/null
else
  echo "⚠️  jq를 찾을 수 없습니다. JSON 파싱이 실패할 수 있습니다." >&2
  JQ_CMD="jq"  # 기본값으로 설정 (실패하더라도 에러 메시지 확인 가능)
fi

# 인증 헤더 추가
if [[ -n "$ACCESS_TOKEN" ]]; then
  CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
elif [[ -n "$COOKIE_HEADER" ]]; then
  CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
fi

# =============================================================================
# safe_curl(): 안정적인 curl 호출 래퍼
# =============================================================================
safe_curl() {
  local desc="$1"
  shift

  # 📌 CURL_PATH 환경변수 사용 (설정되지 않은 경우 기본값 'curl')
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
      echo "$http_body" \
        | fold -s -w 80 \
        | sed 's/^/     /' \
        | head -20 >&2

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
# safe_jq(): jq 필터 안전 실행 (하위 호환성을 위해 유지)
# =============================================================================
safe_jq() {
  local filter="$1"
  local input="$2"
  echo "$input" | $JQ_CMD -r "$filter" 2>/dev/null || echo ""
}

# =============================================================================
# cleanup_tokens(): 스크립트 종료 시 토큰 정리 함수
# =============================================================================
cleanup_tokens() {
  # COOKIE_HEADER만 사용하는 경우 토큰 정리 건너뛰기
  if [[ -n "$COOKIE_HEADER" && -z "$ACCESS_TOKEN" ]]; then
    return 0
  fi
  
  # env.sh 파일이 존재하고 토큰이 있는 경우만 정리
  if [[ -f "$ENV_FILE" ]]; then
    # ACCESS_TOKEN 정리
    if grep -q '^export ACCESS_TOKEN=' "$ENV_FILE"; then
      if sed -i.bak '/^export ACCESS_TOKEN=/s/=.*/=""/' "$ENV_FILE" 2>/dev/null; then
        rm -f "$ENV_FILE.bak"
      fi
    fi
    
    # REFRESH_TOKEN 정리
    if grep -q '^export REFRESH_TOKEN=' "$ENV_FILE"; then
      if sed -i.bak '/^export REFRESH_TOKEN=/s/=.*/=""/' "$ENV_FILE" 2>/dev/null; then
        rm -f "$ENV_FILE.bak"
      fi
    fi
  fi
}

# 스크립트 종료 시 자동으로 토큰 정리 (EXIT 트랩 설정)
trap 'cleanup_tokens' EXIT