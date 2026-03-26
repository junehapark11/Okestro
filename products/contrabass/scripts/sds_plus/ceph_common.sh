#!/bin/bash
# Ceph SDS+ 공통 함수/설정

# 중복 로딩 방지
if [[ "${CEPH_COMMON_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export CEPH_COMMON_LOADED="true"

# CEPH_SCRIPT_DIR이 있으면 사용, 없으면 계산 (scripts/sds_plus 하위이므로 프로젝트 루트는 두 단계 상위)
SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}"
# automation-unified/logs (products/contrabass → ../../logs)
LOG_ROOT="${LOG_ROOT:-$(cd "$_ROOT/../.." 2>/dev/null && pwd)/logs}"
ENV_FILE="$_ROOT/config/env.sh"

# 공통 lib: LIB_ROOT(상위 automation-unified/lib) 우선, 없으면 _ROOT/../../lib, _ROOT/lib
# _ROOT = products/contrabass, repo root lib = _ROOT/../../lib
_LIB="${LIB_ROOT:-}"
[[ -z "$_LIB" || ! -f "$_LIB/env_check.sh" ]] && _LIB="$(cd "$_ROOT/../../lib" 2>/dev/null && pwd)"
[[ -z "$_LIB" || ! -f "$_LIB/env_check.sh" ]] && _LIB="$_ROOT/lib"

# 공통 함수 로드 (env_check → http) 후 lib/http.sh 로드
source "$_LIB/env_check.sh"
if [[ -f "$_LIB/http.sh" ]]; then
  source "$_LIB/http.sh"
fi
# 토큰: lib/token_cli.sh 가 진입점 — cb_common 과 같이 여기서는 token.sh 직접 로드하지 않음.
# get_jwt_claim 등이 필요하면 main.sh 선로드 또는 아래 분기 (token_cli와 동일하게 token.sh만)
if ! declare -f get_jwt_claim &>/dev/null; then
  if [[ -f "$_LIB/token_cli.sh" && -f "$_LIB/token.sh" ]]; then
    unset LIB_TOKEN_LOADED
    source "$_LIB/token.sh"
  elif [[ -f "$_LIB/token.sh" ]]; then
    unset LIB_TOKEN_LOADED
    source "$_LIB/token.sh"
  fi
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

# Ceph SDS+ 환경 변수 로딩
if [[ -f "$ENV_FILE" ]]; then
  source "$ENV_FILE"
  export AUTH_COOKIE="${AUTH_COOKIE:-${COOKIE_HEADER:-}}"

  # Ceph SDS+는 CEPH_DOMAIN과 인증정보(AUTH_COOKIE 또는 ACCESS_TOKEN)만 필수
  if [[ -n "$CEPH_DOMAIN" && (-n "$AUTH_COOKIE" || -n "$ACCESS_TOKEN") ]]; then
    echo "✅ 환경 변수 로딩 완료: config/env.sh"
    echo ""
  else
    echo "❌ CEPH_DOMAIN, (AUTH_COOKIE 또는 ACCESS_TOKEN)이 필요합니다."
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


# lib/http.sh 사용: JQ_CMD 설정 및 CURL_OPTS 구성 (Ceph는 X-Project-Id 없음)
if [[ -f "$_LIB/http.sh" ]]; then
  resolve_jq_cmd "$_ROOT"
  build_curl_opts
else
  if [[ -n "$JQ_PATH" ]]; then JQ_CMD="$JQ_PATH"
  elif command -v jq >/dev/null 2>&1; then JQ_CMD="jq"
  elif [[ -f "$_ROOT/jq" ]]; then JQ_CMD="$_ROOT/jq"; chmod +x "$JQ_CMD" 2>/dev/null
  elif [[ -f "./jq" ]]; then JQ_CMD="./jq"; chmod +x "$JQ_CMD" 2>/dev/null
  else JQ_CMD="jq"; fi
  CURL_OPTS=(-ks -H "Content-Type: application/json" -H "X-Provider-Id: $PROVIDER_ID")
  [[ -n "$ACCESS_TOKEN" ]] && CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN") || [[ -n "$AUTH_COOKIE" ]] && CURL_OPTS+=(-H "Cookie: $AUTH_COOKIE")
  safe_curl() { local desc="$1"; shift; local c="${CURL_PATH:-curl}"; local r=$($c "${CURL_OPTS[@]}" -s -L -w "\n%{http_code}" "$@" 2>/dev/null); local code=$(tail -n1 <<<"$r"); local body=$(sed '$d' <<<"$r"); if [[ "$code" -lt 200 || "$code" -ge 300 ]]; then echo "❌ HTTP 실패 ($desc): 코드 $code" >&2; echo "$body" | head -20 >&2; export SAFE_CURL_HTTP_CODE="$code"; return 1; fi; printf "%s" "$body"; return 0; }
  safe_jq() { echo "$2" | $JQ_CMD -r "$1" 2>/dev/null || echo ""; }
fi

# =============================================================================
# get_cluster_hosts(): 클러스터 호스트 목록 조회 (limit 파라미터 없이)
# =============================================================================
get_cluster_hosts() {
  local session_id
  if declare -f get_jwt_claim &>/dev/null; then
    session_id=$(get_jwt_claim "$ACCESS_TOKEN" sessionId)
  else
    local payload=$(echo "$ACCESS_TOKEN" | cut -d'.' -f2)
    local padded_payload
    case $((${#payload} % 4)) in 2) padded_payload="${payload}==";; 3) padded_payload="${payload}=";; *) padded_payload="$payload";; esac
    session_id=$(echo "$padded_payload" | { base64 -D 2>/dev/null || base64 -d 2>/dev/null; } | $JQ_CMD -r '.sessionId // empty' 2>/dev/null)
  fi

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