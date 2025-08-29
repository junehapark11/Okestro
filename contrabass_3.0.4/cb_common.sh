#!/bin/bash
#Contrabass 3.0.3 공통 함수/설정

# # 현재 스크립트 위치 기준으로 env.sh 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SCRIPT_DIR/env.sh"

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

  case "$(echo "$ENVIRONMENT" | tr '[:upper:]' '[:lower:]')" in
    auth)
      if [[ -n "$DOMAIN" && -n "$PROJECT_ID" && -n "$COOKIE_HEADER" ]]; then
        echo "✅ 환경 변수 로딩 완료: env.sh"
        echo "   - ENVIRONMENT: $ENVIRONMENT"
        echo ""
      else
        echo "❌ [Auth] 환경에서 DOMAIN, PROJECT_ID, COOKIE_HEADER가 모두 필요합니다."
        echo ""
        exit 1
      fi
      ;;
    noauth)
      if [[ -n "$DOMAIN" && -n "$PROJECT_ID" ]]; then
        echo "✅ 환경 변수 로딩 완료: env.sh"
        echo "   - ENVIRONMENT: $ENVIRONMENT"
        echo ""
      else
        echo "❌ [NoAuth] 환경에서 DOMAIN, PROJECT_ID가 필요합니다."
        echo ""
        exit 1
      fi
      ;;
    *)
      echo "❌ ENVIRONMENT 값이 유효하지 않습니다: $ENVIRONMENT"
      echo ""
      exit 1
      ;;
  esac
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

# 쿠키가 설정되어 있으면 헤더에 추가
if [[ -n "$COOKIE_HEADER" ]]; then
  CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
fi

# =============================================================================
# safe_curl(): 안정적인 curl 호출 래퍼
# =============================================================================
safe_curl() {
  local desc="$1"
  shift

  local http_response http_code http_body
  http_response=$(curl -s -L -w "\n%{http_code}" "$@" 2>/dev/null)
  http_code=$(tail -n1 <<<"$http_response")
  http_body=$(sed '$d' <<<"$http_response")

  if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
    echo "❌ HTTP 실패 ($desc): 코드 $http_code" >&2
    echo "   → 응답 내용:" >&2

    if [[ -z "$http_body" ]]; then
      echo "     (본문 없음)" >&2
    elif echo "$http_body" | jq . >/dev/null 2>&1; then
      echo "$http_body" \
        | jq . \
        | sed 's/^/     /' \
        | head -20 >&2

      [[ $(echo "$http_body" | jq . | wc -l) -gt 20 ]] \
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
# safe_jq(): jq 필터 안전 실행
# =============================================================================
safe_jq() {
  local filter="$1"
  local input="$2"
  local result

  # jq 파싱 시도
  result=$(jq -r "$filter" <<<"$input" 2>/dev/null)

  # 결과 유효성 검사
  if [[ -z "$result" || "$result" == "null" ]]; then
    return 1
  else
    echo "$result"
    return 0
  fi
}