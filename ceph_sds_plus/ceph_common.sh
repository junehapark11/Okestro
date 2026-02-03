#!/bin/bash
# Ceph SDS+ 공통 함수/설정

# 중복 로딩 방지
if [[ "${CEPH_COMMON_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export CEPH_COMMON_LOADED="true"

# CEPH_SCRIPT_DIR이 있으면 사용, 없으면 계산
SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
ENV_FILE="$SCRIPT_DIR/../common/env.sh"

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

# Ceph SDS+ 환경 변수 로딩
if [[ -f "$ENV_FILE" ]]; then
  source "$ENV_FILE"

  # Ceph SDS+는 CEPH_DOMAIN과 인증정보(COOKIE_HEADER 또는 ACCESS_TOKEN)만 필수
  if [[ -n "$CEPH_DOMAIN" && (-n "$COOKIE_HEADER" || -n "$ACCESS_TOKEN") ]]; then
    echo "✅ 환경 변수 로딩 완료: common/env.sh"
    echo ""
  else
    echo "❌ CEPH_DOMAIN, (COOKIE_HEADER 또는 ACCESS_TOKEN)이 필요합니다."
    echo ""
    exit 1
  fi
  
  # CEPH_DOMAIN을 DOMAIN으로 별칭 설정 (하위 호환성)
  export DOMAIN="$CEPH_DOMAIN"
  
  # CEPH_PROVIDER_ID를 PROVIDER_ID로 별칭 설정 (하위 호환성)
  # 선택한 Provider ID가 있으면 우선 사용
  if [[ -n "${SELECTED_PROVIDER_ID:-}" ]]; then
    export CEPH_PROVIDER_ID="$SELECTED_PROVIDER_ID"
    export PROVIDER_ID="$SELECTED_PROVIDER_ID"
  elif [[ -n "${CEPH_PROVIDER_ID:-}" ]]; then
    export PROVIDER_ID="$CEPH_PROVIDER_ID"
  fi
  
  # CEPH_CLUSTER_ID를 CLUSTER_ID로 별칭 설정 (하위 호환성)
  if [[ -n "${CEPH_CLUSTER_ID:-}" ]]; then
    export CLUSTER_ID="$CEPH_CLUSTER_ID"
  fi
  
  # CEPH_RGW_DAEMON_NAME 제거됨: Object Storage 생성 시 버킷 리스트에서 자동 조회하여 선택
  # CEPH_HOSTS 제거됨: CephFS 생성 시 호스트 목록 API에서 자동 조회
else
  echo "⚠️ env.sh 파일이 존재하지 않습니다."
  echo ""
  exit 1
fi


# =============================================================================
# 공통 CURL 옵션 설정 (Ceph SDS+는 PROJECT_ID 불필요)
# =============================================================================
CURL_OPTS=(
  -ks
  -H "Content-Type: application/json"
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
# get_cluster_hosts(): 클러스터 호스트 목록 조회 (limit 파라미터 없이)
# =============================================================================
get_cluster_hosts() {
  # JWT에서 sessionId 추출
  local session_id
  local payload=$(echo "$ACCESS_TOKEN" | cut -d'.' -f2)
  local padded_payload
  case $((${#payload} % 4)) in
      2) padded_payload="${payload}==" ;;
      3) padded_payload="${payload}=" ;;
      *) padded_payload="$payload" ;;
  esac
  session_id=$(echo "$padded_payload" | { base64 -D 2>/dev/null || base64 -d 2>/dev/null; } | $JQ_CMD -r '.sessionId // empty' 2>/dev/null)
  
  # 호스트 목록 API 호출 (limit 파라미터 없이 - 전체 조회)
  local host_list_resp
  host_list_resp=$(curl -ks -X GET "$DOMAIN/cluster/host?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "X-User-Id: $USER_ID" \
    -H "X-Session-Id: $session_id" \
    -H "Authorization: Bearer $ACCESS_TOKEN" 2>&1)
  
  # HTTP 에러 체크
  if echo "$host_list_resp" | grep -q "curl:"; then
    echo "❌ 호스트 목록 API 호출 실패" >&2
    echo "   에러: $host_list_resp" >&2
    return 1
  fi
  
  # 응답 반환
  echo "$host_list_resp"
  return 0
}