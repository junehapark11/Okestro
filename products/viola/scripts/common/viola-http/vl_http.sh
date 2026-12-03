#!/bin/bash
# =============================================================================
# K8s API 자동화 - Viola HTTP 공통 (API 호출 래퍼)
# =============================================================================

# PROJECT_ROOT: 이미 설정돼 있으면 유지, 없을 때만 계산
_VH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${_VH_DIR}/../../.." && pwd)}"
unset _VH_DIR

# 환경 변수 로드 (경로가 현재 셸에서 접근 불가 시 스크립트 기준 경로로 재시도, WSL/Windows 불일치 대응)
if [[ -f "${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/env.sh" ]]; then
    source "${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/env.sh"
else
    _vh_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
    if [[ -f "$_vh_root/config/env.sh" ]]; then
        PROJECT_ROOT="$_vh_root"
        source "${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/env.sh"
    else
        echo "❌ config/env.sh 파일을 찾을 수 없습니다: ${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/env.sh"
        exit 1
    fi
    unset _vh_root
fi

# lib 경로: vl_http.sh 자신 위치 기준으로 고정 (호출 경로/환경 변수 무관)
# vl_http.sh = products/viola/scripts/common/viola-http → ../../../../../lib = automation-unified/lib
_VH_SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
_VH_LIB_ROOT=""
    if [[ -n "$_VH_SELF_DIR" && -f "${_VH_SELF_DIR}/../../../../../lib/http.sh" ]]; then
    _VH_LIB_ROOT="$(cd "${_VH_SELF_DIR}/../../../../../lib" 2>/dev/null && pwd)"
fi
if [[ -z "$_VH_LIB_ROOT" ]]; then
    _VH_LIB_ROOT="${LIB_ROOT:-}"
fi
if [[ -z "$_VH_LIB_ROOT" && -n "${PROJECT_ROOT:-}" && -f "${PROJECT_ROOT}/../../lib/http.sh" ]]; then
    _VH_LIB_ROOT="$(cd "${PROJECT_ROOT}/../../lib" 2>/dev/null && pwd)"
fi
if [[ -z "$_VH_LIB_ROOT" ]]; then
    _VH_LIB_ROOT="$(cd "${PWD}/../../lib" 2>/dev/null && pwd)"
fi
# 보정: 실제 http.sh 있는 경로만 사용 (대소문자 lib 구분)
if [[ -n "$_VH_LIB_ROOT" && ! -f "${_VH_LIB_ROOT}/http.sh" ]]; then
    _VH_PARENT="${_VH_LIB_ROOT%/*}"
    [[ -f "${_VH_PARENT}/lib/http.sh" ]] && _VH_LIB_ROOT="${_VH_PARENT}/lib"
    unset _VH_PARENT
fi
# 정규 경로로 통일 (WSL/Windows 경로 일관성)
if [[ -n "$_VH_LIB_ROOT" ]]; then
    _VH_LIB_ROOT="$(cd "${_VH_LIB_ROOT}" 2>/dev/null && pwd)" || true
fi
[[ -n "$_VH_LIB_ROOT" ]] && export LIB_ROOT="$_VH_LIB_ROOT"
unset _VH_SELF_DIR

# lib 스크립트 source (CRLF 제거 후 로드 — WSL/Windows에서 로드 실패 방지)
# Process substitution(. <(tr...))이 실패하는 환경 대비, 임시 파일로 \r 제거 후 source
_vl_source_lib() {
    local f="$1"
    [[ -z "$f" || ! -r "$f" ]] && return 1
    local _tmp
    _tmp=$(mktemp 2>/dev/null) || return 1
    tr -d '\r' < "$f" > "$_tmp" 2>/dev/null || { rm -f "$_tmp" 2>/dev/null; return 1; }
    . "$_tmp" 2>/dev/null
    local _ret=$?
    rm -f "$_tmp" 2>/dev/null || true
    return "$_ret"
}

# 이미 로드됐으면 스킵 (중복 source 시 에러 한 번만)
if declare -f http_request &>/dev/null; then
    :
else
    _vl_try_load() {
        local root="$1"
        [[ -z "$root" || ! -d "$root" ]] && return 1
        [[ -f "$root/env_check.sh" ]] && . "$root/env_check.sh" 2>/dev/null || true
        [[ -r "$root/http.sh" ]] && _vl_source_lib "$root/http.sh" || return 1
        if ! declare -f reload_bearer_token &>/dev/null && [[ -r "$root/token.sh" ]]; then
            [[ "${LIB_TOKEN_LOADED:-}" == "true" ]] && unset LIB_TOKEN_LOADED
            _vl_source_lib "$root/token.sh" 2>/dev/null || true
        fi
        declare -f http_request &>/dev/null
    }
    if [[ -n "$_VH_LIB_ROOT" ]]; then
        _vl_try_load "$_VH_LIB_ROOT" || true
    fi
    if ! declare -f http_request &>/dev/null && [[ -n "${LIB_ROOT:-}" ]]; then
        _vl_try_load "${LIB_ROOT}" || true
    fi
    if ! declare -f http_request &>/dev/null && [[ -n "${LIB_ROOT:-}" && -d "${LIB_ROOT}" ]]; then
        # 한 번만 CRLF 정규화 시도 후 재로드 (WSL/Windows 편집 시 흔한 문제)
        for _f in "${LIB_ROOT}"/*.sh; do
            [[ -f "$_f" ]] && sed -i 's/\r$//' "$_f" 2>/dev/null || true
        done
        unset LIB_HTTP_LOADED LIB_TOKEN_LOADED 2>/dev/null || true
        _vl_try_load "${LIB_ROOT}" || true
    fi
    if ! declare -f http_request &>/dev/null; then
        echo "❌ vl_http: lib/http.sh 로드 실패 (LIB_ROOT=${LIB_ROOT:-없음}). lib 인코딩(CRLF→LF) 후 재시도: sed -i 's/\\r$//' \"\$LIB_ROOT\"/*.sh" >&2
    fi
    unset -f _vl_try_load 2>/dev/null || true
fi
# main.sh 등에서 export된 LIB_TOKEN_LOADED만 있는 서브셸(bash script)에서는 함수가 없음 → token.sh 재로드
if ! declare -f reload_bearer_token &>/dev/null && [[ -n "${LIB_ROOT:-}" && -r "${LIB_ROOT}/token.sh" ]]; then
    unset LIB_TOKEN_LOADED 2>/dev/null || true
    if declare -f _vl_source_lib &>/dev/null; then
        _vl_source_lib "${LIB_ROOT}/token.sh" 2>/dev/null || true
    else
        # shellcheck source=/dev/null
        . "${LIB_ROOT}/token.sh" 2>/dev/null || true
    fi
fi
unset -f _vl_source_lib 2>/dev/null || true

# 색상: lib/ui.sh (미정의 시에만 로드)
if [[ -z "${GREEN:-}" ]] && [[ -n "${LIB_ROOT:-}" && -f "${LIB_ROOT}/ui.sh" ]]; then
    . "${LIB_ROOT}/ui.sh" || true
fi
unset _VH_LIB_ROOT _VH_HTTP_SH _VH_TOKEN_SH 2>/dev/null || true

# Viola 전용 헤더 설정 (Content-Type 제외. POST/PUT body 시 lib/http.sh가 application/json 추가)
# Cookie: AUTH_COOKIE (구 TOKEN 마이그레이션 시 env 승격)
# Bearer: get_bearer_jwt (ACCESS_TOKEN·BEARER_TOKEN_* 호환)
_vl_http_set_headers() {
    local -a arr=()
    local _ck="${AUTH_COOKIE:-${TOKEN:-}}"
    if [[ "$ENVIRONMENT" == "Bearer" && -n "$(get_bearer_jwt)" ]]; then
        local _jwt_token
        _jwt_token=$(get_bearer_jwt)
        arr+=(-H "Authorization: Bearer $_jwt_token")
    elif [[ "$ENVIRONMENT" == "Auth" && -n "$_ck" ]]; then
        arr+=(-H "Cookie: $_ck")
    else
        [[ -n "$_ck" ]] && arr+=(-H "Cookie: $_ck")
        [[ -z "$_ck" && -n "$(get_bearer_jwt)" ]] && arr+=(-H "Authorization: Bearer $(get_bearer_jwt)")
    fi
    # VL_HTTP_OMIT_PROVIDER_HEADERS=1: /management/clusters 등 전체 목록 조회 시
    # (ensure_valid_bearer_token → reload_token_env가 env.sh를 재로드해 X_PROVIDER_*가 복원되므로 export 비우기만으로는 부족)
    if [[ "${VL_HTTP_OMIT_PROVIDER_HEADERS:-}" != "1" ]]; then
        local _provider_id="${VL_HTTP_PROVIDER_ID:-${X_PROVIDER_ID:-}}"
        local _provider_name="${VL_HTTP_PROVIDER_NAME:-${X_PROVIDER_NAME:-}}"
        [[ -n "$_provider_id" ]] && arr+=(-H "X-Provider-Id: $_provider_id")
        [[ "$ENVIRONMENT" == "Bearer" && -n "$_provider_name" ]] && arr+=(-H "X-Provider-Name: $_provider_name")
    fi
    http_set_headers "${arr[@]}"
}

_vl_http_set_base_opts() {
    local to="${TIMEOUT_SECONDS:-30}"
    http_set_base_opts -s -S -k -L --connect-timeout "$to" --max-time "$to"
}

# =============================================================================
# 에러 메시지 요약 포매터
# =============================================================================

format_error_message_display() {
    local text="$1"
    if [[ -z "$text" || "$text" == "null" ]]; then
        echo "(message 없음)"
        return
    fi
    # UTF-8 로케일 설정으로 한글 처리 가능하도록 함 (에러는 조용히 처리)
    # 1) K8s 422: nodePort 이미 할당 케이스 정규화
    local port_alloc=$(echo "$text" | LC_ALL=en_US.UTF-8 sed -n 's/.*Invalid value: \([0-9]\+\): provided port is already allocated.*/\1/p' 2>/dev/null)
    if [[ -n "$port_alloc" ]]; then
        echo "nodePort $port_alloc 이미 사용 중"
        return
    fi
    # 2) "Message:" 접두가 있으면 그 뒤만 추출
    local after_Message=$(echo "$text" | LC_ALL=en_US.UTF-8 sed -n 's/.*Message:[[:space:]]*\(.*\)$/\1/p' 2>/dev/null)
    if [[ -n "$after_Message" ]]; then
        echo "$after_Message" | head -c 300
        return
    fi
    # 3) message= 키가 있으면 그 값만 추출
    local after_message_eq=$(echo "$text" | LC_ALL=en_US.UTF-8 sed -n 's/.*message=\([^,]*\).*/\1/p' 2>/dev/null)
    if [[ -n "$after_message_eq" ]]; then
        echo "$after_message_eq" | head -c 300
        return
    fi
    # 4) 기본: 앞 200자만 표시
    echo "$text" | head -c 200
}

# JSON .message 추출 후 format_error_message_display — record_failure·vl_log 공통
viola_normalize_failure_message() {
    local raw="${1:-}"
    if [[ -z "$raw" || "$raw" == "null" ]]; then
        echo "(message 없음)"
        return 0
    fi
    if command -v jq >/dev/null 2>&1 && echo "$raw" | jq -e . >/dev/null 2>&1; then
        local json_msg
        json_msg=$(echo "$raw" | jq -r '.message // empty' 2>/dev/null)
        if [[ -n "$json_msg" && "$json_msg" != "null" ]]; then
            raw="$json_msg"
        fi
    fi
    format_error_message_display "$raw"
}

# http_code + 응답 본문 → VIOLA_FAIL_SUCCESS, VIOLA_FAIL_RESULT_CODE, VIOLA_FAIL_RAW_MESSAGE
viola_parse_api_failure() {
    local http_code="${1:-}"
    local response_body="${2:-}"
    VIOLA_FAIL_SUCCESS="unknown"
    VIOLA_FAIL_RESULT_CODE="unknown"
    VIOLA_FAIL_RAW_MESSAGE=""

    if command -v jq >/dev/null 2>&1 \
        && [[ "$http_code" != "503" && "$http_code" != "502" && "$http_code" != "504" ]] \
        && echo "$response_body" | jq -e . >/dev/null 2>&1; then
        VIOLA_FAIL_SUCCESS=$(echo "$response_body" | jq -r '.success // "unknown"')
        VIOLA_FAIL_RESULT_CODE=$(echo "$response_body" | jq -r '.resultCode // "unknown"')
        VIOLA_FAIL_RAW_MESSAGE=$(echo "$response_body" | jq -r '.message // empty' 2>/dev/null)
    else
        case "$http_code" in
            503) VIOLA_FAIL_RAW_MESSAGE="Service Unavailable - 서버가 일시적으로 사용할 수 없습니다" ;;
            502) VIOLA_FAIL_RAW_MESSAGE="Bad Gateway - 게이트웨이 오류" ;;
            504) VIOLA_FAIL_RAW_MESSAGE="Gateway Timeout - 게이트웨이 타임아웃" ;;
            *)   VIOLA_FAIL_RAW_MESSAGE="$response_body" ;;
        esac
    fi
}

# GET/수동 실패 detail(본문·문자열) → VIOLA_FAIL_* (http_code 없을 때)
viola_parse_failure_detail() {
    local detail="${1:-}"
    VIOLA_FAIL_SUCCESS=""
    VIOLA_FAIL_RESULT_CODE=""
    VIOLA_FAIL_RAW_MESSAGE=""

    [[ -z "$detail" ]] && return 0

    if command -v jq >/dev/null 2>&1 && echo "$detail" | jq -e . >/dev/null 2>&1; then
        VIOLA_FAIL_SUCCESS=$(echo "$detail" | jq -r '.success // empty' 2>/dev/null)
        VIOLA_FAIL_RESULT_CODE=$(echo "$detail" | jq -r '.resultCode // empty' 2>/dev/null)
        VIOLA_FAIL_RAW_MESSAGE=$(echo "$detail" | jq -r '.message // empty' 2>/dev/null)
        if [[ -z "$VIOLA_FAIL_RAW_MESSAGE" || "$VIOLA_FAIL_RAW_MESSAGE" == "null" ]]; then
            VIOLA_FAIL_RAW_MESSAGE="$detail"
        fi
    else
        VIOLA_FAIL_RAW_MESSAGE="$detail"
    fi
}

# =============================================================================
# API 성공/실패 출력 공통 (call_api_*_with_parsing에서 사용)
# =============================================================================
# step_name 예: "13-2. [AT-VLA-S01-028] Cluster Role Binding 확인 (GET)" → "Cluster Role Binding 확인"
_vl_http_step_action_label() {
    local s="${1:-}"
    if [[ "$s" =~ ^[0-9]+-[0-9]+\.[[:space:]]*\[[^\]]+\][[:space:]]*(.+)$ ]]; then
        s="${BASH_REMATCH[1]}"
    fi
    s="${s% (GET)}"
    s="${s% (POST)}"
    s="${s% (PUT)}"
    printf '%s' "$s"
}

# 시나리오에서 api_get_with_status 수동 처리 시: "N-M. [AT-…] …" 한 줄만 출력 (이미지 포맷)
vl_http_echo_step_line() {
    local s="${1:-}"
    [[ -n "$s" ]] && echo "  $s"
}

# API 성공 KV 한 줄 (POST/DELETE/GET 공통)
viola_api_kv_line() {
    local label="$1" value="$2"
    local w="${VIOLA_API_KV_LABEL_WIDTH:-20}"
    printf '     %-*s : %s\n' "$w" "$label" "$value"
}

# "DELETE 성공" → "📄 DELETE 결과" (콜론 없음)
viola_api_success_block_title() {
    local header_label="${1:-}"
    local title="${header_label%:}"
    title="${title//성공/결과}"
    case "$title" in
        *DELETE*) printf '%s' "📄 DELETE 결과" ;;
        *GET*)    printf '%s' "📄 GET 결과" ;;
        *PUT*)    printf '%s' "📄 PUT 결과" ;;
        *)        printf '%s' "📄 POST 결과" ;;
    esac
}

# 성공 응답 화살표 한 줄 형식 (S02 등 레거시 화면)
viola_print_api_success_arrow() {
    local block_title="$1"
    local http_code="$2"
    local response_body="$3"
    local fallback_line="$4"
    local resource_name="${VL_API_RESOURCE_NAME:-}"

    if command -v jq >/dev/null 2>&1 && echo "$response_body" | jq -e . >/dev/null 2>&1; then
        local success result_code message
        success=$(echo "$response_body" | jq -r '.success // "unknown"')
        result_code=$(echo "$response_body" | jq -r '.resultCode // "unknown"')
        message=$(echo "$response_body" | jq -r '.message // "unknown"')
        echo "  $block_title"
        if [[ -n "$resource_name" ]]; then
            echo "  → HTTP $http_code, resultCode=$result_code, name=$resource_name, success=$success"
        else
            echo "  → HTTP $http_code, resultCode=$result_code, success=$success"
        fi
        echo "  → message=$message"
    else
        echo "  $fallback_line"
    fi
}

# 성공 응답 KV 블록 (vl_log·print_api_success 공통)
# 순서: HTTP → resultCode → name(요청명, 선택) → success → message  (Contrabass HTTP/returnCode/Name 정렬)
viola_print_api_success_kv() {
    local block_title="$1"
    local http_code="$2"
    local response_body="$3"
    local fallback_line="$4"
    local resource_name="${VL_API_RESOURCE_NAME:-}"

    if command -v jq >/dev/null 2>&1 && echo "$response_body" | jq -e . >/dev/null 2>&1; then
        local success result_code message
        success=$(echo "$response_body" | jq -r '.success // "unknown"')
        result_code=$(echo "$response_body" | jq -r '.resultCode // "unknown"')
        message=$(echo "$response_body" | jq -r '.message // "unknown"')
        echo "  $block_title"
        viola_api_kv_line "HTTP" "$http_code"
        viola_api_kv_line "resultCode" "$result_code"
        if [[ -z "$resource_name" || "$resource_name" == "null" ]]; then
            resource_name=$(echo "$response_body" | jq -r '.data.restoreName // .data.name // empty' 2>/dev/null)
        fi
        [[ -n "$resource_name" && "$resource_name" != "null" ]] && viola_api_kv_line "name" "$resource_name"
        local extra_target
        extra_target=$(echo "$response_body" | jq -r '
            .data.target
            | if . == null then empty
              elif type == "array" then join(", ")
              else tostring end' 2>/dev/null)
        [[ -n "$extra_target" && "$extra_target" != "null" ]] && viola_api_kv_line "target" "$extra_target"
        viola_api_kv_line "success" "$success"
        viola_api_kv_line "message" "$message"
    else
        echo "  $fallback_line"
    fi
}

# 성공 시: (선택) step_line 한 줄 → KV 블록 (POST/DELETE/GET)
# step_line(5번째 인자): vl_log 사용 시 vl_log_step_open 에서 출력 — 중복 생략
print_api_success() {
    local header_label="$1"
    local http_code="$2"
    local response_body="$3"
    local fallback_line="$4"
    local step_line="${5:-}"
    # VL_API_PRINT_QUIET=1: 콘솔 KV 생략 (LAST_HTTP_CODE 등은 호출측에서 이미 설정)
    if [[ "${VL_API_PRINT_QUIET:-}" == "1" ]]; then
        return 0
    fi
    if [[ -n "$step_line" && "${VL_LOG_ENABLED:-}" != "1" ]]; then
        echo "  $step_line"
    fi
    local block_title
    block_title="$(viola_api_success_block_title "$header_label")"
    if [[ "${VIOLA_API_SUCCESS_STYLE:-kv}" == "arrow" ]]; then
        local arrow_title="📖 POST 결과:"
        [[ "$header_label" == *DELETE* ]] && arrow_title="📖 DELETE 결과:"
        [[ "$header_label" == *GET* ]] && arrow_title="📖 GET 결과:"
        viola_print_api_success_arrow "$arrow_title" "$http_code" "$response_body" "$fallback_line"
    else
        viola_print_api_success_kv "$block_title" "$http_code" "$response_body" "$fallback_line"
    fi
    echo ""
}

# 실패 시: 503/502/504 매핑, .message 추출, format_error_message_display, LAST_FAILURE_* 설정
# step_name(4번째 인자, 선택): 실패 블록 앞에 한 줄 출력
handle_api_failure() {
    local http_code="$1"
    local response_body="$2"
    local method_label="$3"
    local step_name="${4:-}"
    viola_parse_api_failure "$http_code" "$response_body"
    export LAST_FAILURE_HTTP_CODE="$http_code"
    export LAST_FAILURE_MESSAGE="$VIOLA_FAIL_RAW_MESSAGE"
    # VL_API_PRINT_QUIET=1: 콘솔 실패 블록 생략 (LAST_FAILURE_* 는 위에서 설정)
    if [[ "${VL_API_PRINT_QUIET:-}" == "1" ]]; then
        return 0
    fi
    if [[ -n "$step_name" ]]; then
        echo "  $step_name"
    fi
    local display_msg
    display_msg=$(viola_normalize_failure_message "$VIOLA_FAIL_RAW_MESSAGE")
    local resource_name="${VL_API_RESOURCE_NAME:-}"
    if [[ "$VIOLA_FAIL_SUCCESS" != "unknown" || "$VIOLA_FAIL_RESULT_CODE" != "unknown" ]]; then
        echo "  ❌ ${method_label} 실패:"
        echo "    → HTTP $http_code, resultCode=$VIOLA_FAIL_RESULT_CODE${resource_name:+, name=$resource_name}, success=$VIOLA_FAIL_SUCCESS"
        echo "    → message=$display_msg"
    else
        echo "  ❌ ${method_label} 실패: HTTP $http_code${resource_name:+, name=$resource_name}, $display_msg"
    fi
}

# =============================================================================
# Bearer 토큰 만료 임계값 검사 및 필요 시 즉시 갱신
# - 매 호출 직전(exp가 임계치 이하이면) reissue_token을 수행
# - 데몬이 없거나 대기 시간이 길 때(예: 15분 대기) 401을 방지
# =============================================================================
b64_url_decode() {
    local input="$1"
    # URL-safe → 표준 base64 변환 및 패딩 보정
    input="$(echo -n "$input" | tr '_-' '/+')"
    local mod=$(( ${#input} % 4 ))
    if [[ $mod -gt 0 ]]; then
        input="${input}$(printf '=%.0s' $(seq 1 $((4 - mod))))"
    fi
    # GNU base64(-d) 또는 OpenSSL로 디코드 시도
    echo -n "$input" | base64 -d 2>/dev/null || echo -n "$input" | openssl base64 -d -A 2>/dev/null
}

ensure_valid_bearer_token() {
    # Bearer 환경이 아니면 무시
    if [[ "$ENVIRONMENT" != "Bearer" ]]; then
        return 0
    fi
    # 최신 토큰 재로드
    reload_bearer_token
    # JWT: get_bearer_jwt와 동일한 우선순위 (ACCESS_TOKEN 통일, BEARER_TOKEN_VIOLA/BEARER_TOKEN 호환)
    local jwt="${ACCESS_TOKEN:-${BEARER_TOKEN_VIOLA:-${BEARER_TOKEN:-}}}"
    local refresh="${REFRESH_TOKEN:-${BEARER_REFRESH_TOKEN:-}}"
    # 토큰이 없거나 Refresh 토큰이 없으면 할 수 있는 게 없음
    if [[ -z "$jwt" || -z "$refresh" ]]; then
        return 0
    fi
    # exp 파싱
    local payload_b64 payload_json exp now seconds_left
    payload_b64="$(echo -n "$jwt" | cut -d. -f2)"
    if [[ -z "$payload_b64" ]]; then
        return 0
    fi
    payload_json="$(b64_url_decode "$payload_b64" 2>/dev/null)"
    if [[ -z "$payload_json" ]]; then
        return 0
    fi
    exp="$(echo "$payload_json" | sed -n 's/.*"exp":[[:space:]]*\([0-9]\+\).*/\1/p')"
    if [[ -z "$exp" ]]; then
        return 0
    fi
    now="$(date +%s)"
    seconds_left=$(( exp - now ))
    # 만료 120초 이하(또는 이미 만료)면 즉시 reissue 시도
    if (( seconds_left <= 120 )); then
        reissue_token >/dev/null 2>&1 || true
        reload_bearer_token
    fi
    return 0
}

# =============================================================================
# Bearer JWT 추출 (ACCESS_TOKEN 통일, BEARER_TOKEN_VIOLA/BEARER_TOKEN 호환)
# =============================================================================
get_bearer_jwt() {
    echo -n "${ACCESS_TOKEN:-${BEARER_TOKEN_VIOLA:-${BEARER_TOKEN:-}}}"
}

# =============================================================================
# API 호출 래퍼 함수
# =============================================================================

# GET 요청 (상태 코드와 응답 모두 반환) — lib/http.sh 연동, 출력은 create/delete 로그 포맷(HTTP_CODE/TIME/body)
# VL_HTTP_BASE_URL: v2 등 일시 base. ensure_valid_bearer_token → env.sh 재로드가 DOMAIN을 v1로 되돌리므로 DOMAIN을 바꾸지 않음.
api_get_with_status() {
    local endpoint="$1" description="$2"
    ensure_valid_bearer_token
    _vl_http_set_base_opts
    _vl_http_set_headers
    local base="${VL_HTTP_BASE_URL:-$DOMAIN}"
    http_request "GET" "${base}${endpoint}" ""
    echo "HTTP_CODE:${HTTP_STATUS:-}"
    echo "TIME:${HTTP_TIME:-}"
    echo "${HTTP_BODY:-}"
    [[ "${HTTP_STATUS:-}" =~ ^(200|201|202)$ ]] && return 0 || return 1
}

# DOMAIN(.../v1/k8s) → v2 management API base (.../v2/k8s). /v1/viola 구간은 유지.
viola_domain_v2() {
    local base="${DOMAIN:-}"
    if [[ "$base" == */v1/k8s ]]; then
        echo "${base%/v1/k8s}/v2/k8s"
    else
        echo "${base/\/v1\/k8s/\/v2\/k8s}"
    fi
}

# 지정한 base URL로 일시 전환해 명령 실행 ($1=base, 나머지=실행할 명령)
_vl_http_with_base() {
    local base="$1"; shift
    local saved_base="${VL_HTTP_BASE_URL:-}"
    local rc=0
    export VL_HTTP_BASE_URL="$base"
    "$@" || rc=$?
    if [[ -n "$saved_base" ]]; then
        export VL_HTTP_BASE_URL="$saved_base"
    else
        unset VL_HTTP_BASE_URL
    fi
    return "$rc"
}

_vl_http_with_v2_base() {
    _vl_http_with_base "$(viola_domain_v2)" "$@"
}

# v2 base로 GET (상태 코드·본문 반환) — /management/clusters 등. DOMAIN(v1)은 그대로 둠.
api_get_v2_with_status() {
    local endpoint="$1" description="$2"
    _vl_http_with_v2_base api_get_with_status "$endpoint" "$description"
}

# 설치 솔루션 버전이 4.x.x 인지 (v 접두사 무시)
# 4.x.x 는 DOMAIN 이 vl_api_v4.sh 의 VL_API_V4_BASE_PATH 로 설정된다.
viola_is_v4_solution() {
    local v="${SOLUTION_VERSION_VIOLA:-${SOLUTION_VERSION:-}}"
    v="${v#[vV]}"
    [[ "$v" == 4.* ]]
}

# 4.x 파일 로드. HTTP(version4/vl_http_v4.sh)와 API(version4/vl_api_v4.sh)를 각각 확인한다.
# API 만 먼저 읽힌 경우(도메인 설정)에도 HTTP 를 빠뜨리지 않는다.
_VL_HTTP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_vl_http_v4_load() {
    if ! declare -f http_v4_get_with_status >/dev/null 2>&1; then
        [[ -r "${_VL_HTTP_DIR}/version4/vl_http_v4.sh" ]] && source "${_VL_HTTP_DIR}/version4/vl_http_v4.sh"
    fi
    if ! declare -f api_v4_get_clusters_with_status >/dev/null 2>&1; then
        [[ -r "${_VL_HTTP_DIR}/version4/vl_api_v4.sh" ]] && source "${_VL_HTTP_DIR}/version4/vl_api_v4.sh"
    fi
    declare -f http_v4_get_with_status >/dev/null 2>&1 \
        && declare -f api_v4_get_clusters_with_status >/dev/null 2>&1
}

# ---- 환경 설정 조회 API 디스패처 ----
# 4.x.x : vl_api_v4.sh 의 api_v4_* (요청은 vl_http_v4.sh)
# 3.x.x : 아래 기존 구현 그대로 사용 (버전 미확인 시도 3.x 와 동일)

# 클러스터 목록
#   3.x : GET {DOMAIN(v2)}/management/clusters
api_get_clusters_with_status() {
    local description="${1:-클러스터 목록 조회}"
    if viola_is_v4_solution && _vl_http_v4_load; then
        api_v4_get_clusters_with_status "$description"
    else
        api_get_v2_with_status "/management/clusters" "$description"
    fi
}

# 네임스페이스 목록
#   3.x : GET {DOMAIN}/multi-cluster/namespaces
api_get_namespaces_with_status() {
    local description="${1:-NAMESPACE 목록 조회}"
    if viola_is_v4_solution && _vl_http_v4_load; then
        api_v4_get_namespaces_with_status "$description"
    else
        api_get_with_status "/multi-cluster/namespaces" "$description"
    fi
}

# 노드 목록
#   3.x : GET {DOMAIN}/multi-cluster/nodes
api_get_nodes_with_status() {
    local description="${1:-노드 목록 조회}"
    if viola_is_v4_solution && _vl_http_v4_load; then
        api_v4_get_nodes_with_status "$description"
    else
        api_get_with_status "/multi-cluster/nodes" "$description"
    fi
}

# 노드 상세 ($1=노드명)
#   3.x : GET {DOMAIN}/nodes/{name}
api_get_node_detail_with_status() {
    local node_name="$1" description="${2:-노드 상세 조회}"
    if viola_is_v4_solution && _vl_http_v4_load; then
        api_v4_get_node_detail_with_status "$node_name" "$description"
    else
        api_get_with_status "/nodes/${node_name}" "$description"
    fi
}

# 이미지 저장소 목록 (환경 설정의 목록 선택용)
#   4.x : POST {DOMAIN}/image-registry/list
#   3.x : 목록 조회 미지원(return 1) — 호출부가 직접 입력으로 처리
api_get_image_registries_with_status() {
    local description="${1:-이미지 저장소 목록 조회}"
    if viola_is_v4_solution && _vl_http_v4_load; then
        api_v4_get_image_registries_with_status "$description"
    else
        return 1
    fi
}

# Pod 목록 (시나리오 Pod 확인용)
#   4.x : POST {DOMAIN}/multi-cluster/pods/list (body: targets + scope ALL)
#   3.x : GET {DOMAIN}/multi-cluster/pods
api_list_pods_with_status() {
    local description="${1:-Pod 목록 조회}"
    if viola_is_v4_solution && _vl_http_v4_load; then
        api_v4_list_pods_with_status "$description"
    else
        api_get_with_status "/multi-cluster/pods" "$description"
    fi
}

# 스케줄 백업 목록
#   4.x : POST {DOMAIN}/multi-cluster/backup-schedules/list
#   3.x : GET  {DOMAIN}/management/backup-schedules
api_list_backup_schedules_with_status() {
    local description="${1:-스케줄 백업 목록 조회}"
    if viola_is_v4_solution && _vl_http_v4_load; then
        api_v4_list_backup_schedules_with_status "$description"
    else
        api_get_with_status "/management/backup-schedules" "$description"
    fi
}

# 백업 목록
#   4.x : POST {DOMAIN}/multi-cluster/backups/list
#   3.x : GET  {DOMAIN}/management/backups
api_list_backups_with_status() {
    local description="${1:-백업 목록 조회}"
    if viola_is_v4_solution && _vl_http_v4_load; then
        api_v4_list_backups_with_status "$description"
    else
        api_get_with_status "/management/backups" "$description"
    fi
}

# 복원 이력 목록
#   4.x : POST {DOMAIN}/multi-cluster/restore-history/list
#   3.x : GET  {DOMAIN}/management/restores
api_list_restores_with_status() {
    local description="${1:-복원 이력 목록 조회}"
    if viola_is_v4_solution && _vl_http_v4_load; then
        api_v4_list_restores_with_status "$description"
    else
        api_get_with_status "/management/restores" "$description"
    fi
}

# v2 base로 GET + 결과 파싱·화면 출력
call_api_get_v2_with_parsing() {
    local endpoint="$1" step_name="$2"
    _vl_http_with_v2_base call_api_get_with_parsing "$endpoint" "$step_name"
}

# api_get_with_status 등 출력 형식(HTTP_CODE:/TIME:/본문)을 파싱해 전역 변수에 담음.
# 사용: parse_api_response "$get_response"
#      local http_code="$API_PARSE_HTTP_CODE"
#      local response_time="$API_PARSE_RESPONSE_TIME"
#      local response_body="$API_PARSE_RESPONSE_BODY"
parse_api_response() {
    local response="$1"
    API_PARSE_HTTP_CODE=$(echo "$response" | grep "HTTP_CODE:" | cut -d: -f2)
    API_PARSE_RESPONSE_TIME=$(echo "$response" | grep "TIME:" | cut -d: -f2)
    API_PARSE_RESPONSE_BODY=$(echo "$response" | sed '/HTTP_CODE:/d' | sed '/TIME:/d')
}

# PUT 요청 (상태 코드와 응답 모두 반환) — lib/http.sh 연동, Content-Type은 body 있을 때만 lib에서 추가
api_put_with_status() {
    local endpoint="$1" data="$2" description="$3"
    ensure_valid_bearer_token
    _vl_http_set_base_opts
    _vl_http_set_headers
    http_request "PUT" "$DOMAIN$endpoint" "$data"
    echo "HTTP_CODE:${HTTP_STATUS:-}"
    echo "TIME:${HTTP_TIME:-}"
    echo "${HTTP_BODY:-}"
    [[ "${HTTP_STATUS:-}" =~ ^(200|201|202)$ ]] && return 0 || return 1
}



# PUT API 호출 및 결과 파싱 함수
call_api_put_with_parsing() {
    local endpoint="$1"
    local data="$2"
    local step_name="$3"
    local resource_type="$4"
    local resource_name="$5"
    
    local api_response=$(api_put_with_status "$endpoint" "$data" "$step_name")
    local api_exit_code=$?
    parse_api_response "$api_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    export LAST_HTTP_CODE="$http_code"
    export LAST_RESPONSE_BODY="$response_body"
    
    if [[ "$http_code" =~ ^(200|201|202)$ ]]; then
        if [[ -n "$resource_type" && -n "$resource_name" ]]; then
            if command -v save_resource_id >/dev/null 2>&1; then
                save_resource_id "$resource_type" "$resource_name"
            fi
        fi
        print_api_success "📮 PUT 결과:" "$http_code" "$response_body" "📮 PUT 성공: HTTP $http_code, $response_body" "$step_name"
        return 0
    else
        handle_api_failure "$http_code" "$response_body" "PUT" "$step_name"
        return 1
    fi
}

# POST 요청 (상태 코드와 응답 모두 반환) — lib/http.sh 연동, Content-Type은 body 있을 때만 lib에서 추가
api_post_with_status() {
    local endpoint="$1" data="$2" description="$3"
    ensure_valid_bearer_token
    _vl_http_set_base_opts
    _vl_http_set_headers
    http_request "POST" "$DOMAIN$endpoint" "$data"
    echo "HTTP_CODE:${HTTP_STATUS:-}"
    echo "TIME:${HTTP_TIME:-}"
    echo "${HTTP_BODY:-}"
    [[ "${HTTP_STATUS:-}" =~ ^(200|201|202)$ ]] && return 0 || return 1
}



# POST 요청 (multipart/form-data) — lib/http.sh http_request + extra_opts(-F) 사용, CURL_BASE_OPTS 미사용
api_post_multipart_with_status() {
    local endpoint="$1" data="$2" description="$3"
    local field_name="${MULTIPART_FIELD_NAME:-request}"
    local temp_data_file=""
    ensure_valid_bearer_token
    _vl_http_set_base_opts
    _vl_http_set_headers
    if [[ -n "$data" ]]; then
        temp_data_file=$(mktemp 2>/dev/null)
        [[ -n "$temp_data_file" ]] && printf '%s' "$data" > "$temp_data_file"
    fi
    if [[ -n "$temp_data_file" && -f "$temp_data_file" ]]; then
        http_request "POST" "$DOMAIN$endpoint" "" -F "${field_name}=@${temp_data_file};type=application/json"
        rm -f "$temp_data_file" 2>/dev/null || true
    else
        http_request "POST" "$DOMAIN$endpoint" ""
    fi
    echo "HTTP_CODE:${HTTP_STATUS:-}"
    echo "TIME:${HTTP_TIME:-}"
    echo "${HTTP_BODY:-}"
    [[ "${HTTP_STATUS:-}" =~ ^(200|201|202)$ ]] && return 0 || return 1
}

# DELETE 요청 (상태 코드와 응답 모두 반환) — lib/http.sh 연동, 성공은 200/204
api_delete_with_status() {
    local endpoint="$1" description="$2" data_optional="${3:-}"
    ensure_valid_bearer_token
    _vl_http_set_base_opts
    _vl_http_set_headers
    http_request "DELETE" "$DOMAIN$endpoint" "$data_optional"
    echo "HTTP_CODE:${HTTP_STATUS:-}"
    echo "TIME:${HTTP_TIME:-}"
    echo "${HTTP_BODY:-}"
    [[ "${HTTP_STATUS:-}" =~ ^(200|201|202|204)$ ]] && return 0 || return 1
}

# =============================================================================
# 고급 API 호출 함수들
# =============================================================================

# POST API 호출 및 결과 파싱 함수
call_api_post_with_parsing() {
    local endpoint="$1"
    local data="$2"
    local step_name="$3"
    local resource_type="$4"
    local resource_name="$5"
    
    local api_response=$(api_post_with_status "$endpoint" "$data" "$step_name")
    local api_exit_code=$?
    parse_api_response "$api_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    export LAST_HTTP_CODE="$http_code"
    # HTTP 코드에 따라 성공/실패 판단 (200, 201, 202만 성공)
    if [[ "$http_code" =~ ^(200|201|202)$ ]]; then
        # 호출자가 상세 파싱할 수 있도록 본문 보관
        export LAST_RESPONSE_BODY="$response_body"
        # 리소스 ID 저장 (resource_ids.sh가 로드된 경우)
        if [[ -n "$resource_type" && -n "$resource_name" ]]; then
            if command -v save_resource_id >/dev/null 2>&1; then
                save_resource_id "$resource_type" "$resource_name"
            fi
        fi
        [[ -n "$resource_name" ]] && export VL_API_RESOURCE_NAME="$resource_name"
        print_api_success "📮 POST 결과:" "$http_code" "$response_body" "📮 POST 성공: HTTP $http_code, $response_body" "$step_name"
        unset VL_API_RESOURCE_NAME
        return 0
    else
        export LAST_RESPONSE_BODY="$response_body"
        [[ -n "$resource_name" ]] && export VL_API_RESOURCE_NAME="$resource_name"
        handle_api_failure "$http_code" "$response_body" "POST" "$step_name"
        unset VL_API_RESOURCE_NAME
        return 1
    fi
}

# POST 멀티파트 호출 및 결과 파싱 함수
call_api_post_multipart_with_parsing() {
    local endpoint="$1"
    local data="$2"
    local step_name="$3"
    local resource_type="$4"
    local resource_name="$5"

    local api_response=$(api_post_multipart_with_status "$endpoint" "$data" "$step_name")
    local api_exit_code=$?
    parse_api_response "$api_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    export LAST_HTTP_CODE="$http_code"
    export LAST_RESPONSE_BODY="$response_body"
    if [[ "$http_code" =~ ^(200|201|202)$ ]]; then
        if [[ -n "$resource_type" && -n "$resource_name" ]]; then
            if command -v save_resource_id >/dev/null 2>&1; then
                save_resource_id "$resource_type" "$resource_name"
            fi
        fi
        [[ -n "$resource_name" ]] && export VL_API_RESOURCE_NAME="$resource_name"
        print_api_success "📮 POST(multipart) 결과:" "$http_code" "$response_body" "📮 POST(multipart) 성공: HTTP $http_code, $response_body" "$step_name"
        unset VL_API_RESOURCE_NAME
        return 0
    else
        export LAST_RESPONSE_BODY="$response_body"
        [[ -n "$resource_name" ]] && export VL_API_RESOURCE_NAME="$resource_name"
        handle_api_failure "$http_code" "$response_body" "POST(multipart)" "$step_name"
        unset VL_API_RESOURCE_NAME
        return 1
    fi
}

# GET API 호출 및 결과 파싱 함수
call_api_get_with_parsing() {
    local endpoint="$1"
    local step_name="$2"
    local api_response=$(api_get_with_status "$endpoint" "$step_name")
    local api_exit_code=$?
    parse_api_response "$api_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    # HTTP 코드에 따라 성공/실패 판단 (200, 201, 202만 성공)
    if [[ "$http_code" =~ ^(200|201|202)$ ]]; then
        local action_label
        action_label=$(_vl_http_step_action_label "$step_name")
        print_api_success "📥 GET 결과:" "$http_code" "$response_body" "📥 GET 성공: HTTP $http_code, ${action_label}" "$step_name"
        return 0
    else
        handle_api_failure "$http_code" "$response_body" "GET" "$step_name"
        return 1
    fi
}

# DELETE API 호출 및 결과 파싱 함수
call_api_delete_with_parsing() {
    local endpoint="$1"
    local step_name="$2"
    local resource_name="$3"
    local data_optional="$4"  # 선택: DELETE with body 지원
    
    local api_response=$(api_delete_with_status "$endpoint" "$step_name" "$data_optional")
    local api_exit_code=$?
    parse_api_response "$api_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    export LAST_HTTP_CODE="$http_code"
    # HTTP 코드에 따라 성공/실패 판단 (200, 204만 성공 - DELETE API의 일반적인 응답)
    [[ -n "$resource_name" ]] && export VL_API_RESOURCE_NAME="$resource_name"
    if [[ "$http_code" =~ ^(200|204)$ ]]; then
        print_api_success "🗑️ DELETE 결과:" "$http_code" "$response_body" "🗑️ DELETE 성공: HTTP $http_code, $resource_name 삭제 완료" "$step_name"
        unset VL_API_RESOURCE_NAME
        return 0
    else
        handle_api_failure "$http_code" "$response_body" "DELETE" "$step_name"
        unset VL_API_RESOURCE_NAME
        return 1
    fi
}

# 시나리오가 이 파일을 다시 source 하면 print_api_success가 원본으로 덮임 → 훅 재적용
if declare -f vl_log_hook_api_printers &>/dev/null; then
	vl_log_hook_api_printers
fi