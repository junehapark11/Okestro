#!/bin/bash
# =============================================================================
# K8s API 자동화 - 공통 Curl 함수
# =============================================================================

# PROJECT_ROOT: 이미 설정돼 있으면 유지, 없을 때만 계산
_CC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${_CC_DIR}/../.." && pwd)}"
unset _CC_DIR

# 환경 변수 로드 (경로가 현재 셸에서 접근 불가 시 스크립트 기준 경로로 재시도, WSL/Windows 불일치 대응)
if [[ -f "$PROJECT_ROOT/config/env.sh" ]]; then
    source "$PROJECT_ROOT/config/env.sh"
else
    _cc_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
    if [[ -f "$_cc_root/config/env.sh" ]]; then
        PROJECT_ROOT="$_cc_root"
        source "$PROJECT_ROOT/config/env.sh"
    else
        echo "❌ config/env.sh 파일을 찾을 수 없습니다: $PROJECT_ROOT/config/env.sh"
        exit 1
    fi
    unset _cc_root
fi

# 색상: lib/ui.sh (미정의 시에만 로드)
if [[ -z "${GREEN:-}" ]]; then
    _CC_LIB="$(cd "${PROJECT_ROOT}/../lib" 2>/dev/null && pwd)"
    [[ -f "${_CC_LIB}/ui.sh" ]] && source "${_CC_LIB}/ui.sh"
    unset _CC_LIB
fi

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

# =============================================================================
# API 성공/실패 출력 공통 (call_api_*_with_parsing에서 사용)
# =============================================================================
# 성공 시: HTTP/success/resultCode/message 포맷 출력
print_api_success() {
    local header_label="$1"
    local http_code="$2"
    local response_body="$3"
    local fallback_line="$4"
    if command -v jq >/dev/null 2>&1 && echo "$response_body" | jq -e . >/dev/null 2>&1; then
        local success=$(echo "$response_body" | jq -r '.success // "unknown"')
        local result_code=$(echo "$response_body" | jq -r '.resultCode // "unknown"')
        local message=$(echo "$response_body" | jq -r '.message // "unknown"')
        echo "  $header_label"
        echo "    -> HTTP $http_code, success=$success, resultCode=$result_code"
        echo "    -> message=$message"
    else
        echo "  $fallback_line"
    fi
}

# 실패 시: 503/502/504 매핑, .message 추출, format_error_message_display, LAST_FAILURE_* 설정
handle_api_failure() {
    local http_code="$1"
    local response_body="$2"
    local method_label="$3"
    local error_message=""
    if command -v jq >/dev/null 2>&1 && [[ "$http_code" != "503" ]] && [[ "$http_code" != "502" ]] && [[ "$http_code" != "504" ]] && echo "$response_body" | jq -e . >/dev/null 2>&1; then
        local success=$(echo "$response_body" | jq -r '.success // "unknown"')
        local result_code=$(echo "$response_body" | jq -r '.resultCode // "unknown"')
        error_message=$(echo "$response_body" | jq -r '.message // empty' 2>/dev/null)
        local display_msg=$(format_error_message_display "$error_message")
        echo "  ❌ ${method_label} 실패:"
        echo "    -> HTTP $http_code, success=$success, resultCode=$result_code"
        echo "    -> message=$display_msg"
    else
        if [[ "$http_code" == "503" ]]; then
            error_message="Service Unavailable - 서버가 일시적으로 사용할 수 없습니다"
        elif [[ "$http_code" == "502" ]]; then
            error_message="Bad Gateway - 게이트웨이 오류"
        elif [[ "$http_code" == "504" ]]; then
            error_message="Gateway Timeout - 게이트웨이 타임아웃"
        else
            error_message="$response_body"
        fi
        local display_msg=$(format_error_message_display "$error_message")
        echo "  ❌ ${method_label} 실패: HTTP $http_code, $display_msg"
    fi
    export LAST_FAILURE_HTTP_CODE="$http_code"
    export LAST_FAILURE_MESSAGE="$error_message"
}

## 토큰 유틸 (lib/token.sh)
[[ "${LIB_TOKEN_LOADED:-}" != "true" ]] && [[ -f "${LIB_ROOT:-$PROJECT_ROOT/../lib}/token.sh" ]] && source "${LIB_ROOT:-$(cd "$PROJECT_ROOT/../lib" 2>/dev/null && pwd)}/token.sh"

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
    local jwt="${ACCESS_TOKEN:-${BEARER_TOKEN:-}}"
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
# Bearer JWT 추출 (ACCESS_TOKEN 통일, BEARER_TOKEN 호환)
# =============================================================================
get_bearer_jwt() {
    echo -n "${ACCESS_TOKEN:-${BEARER_TOKEN:-}}"
}

# =============================================================================
# API 호출 래퍼 함수
# =============================================================================

api_call() {
    local method="$1"
    local endpoint="$2"
    local data="$3"
    local description="$4"
    local retry_count=0
    
    # Bearer 모드일 때 만료 임계값 검사 후 필요 시 즉시 갱신
    ensure_valid_bearer_token
    
    # curl 명령어 구성
    local curl_cmd="curl $CURL_BASE_OPTS"
    curl_cmd="$curl_cmd -H 'Content-Type: $CONTENT_TYPE'"
    
    # 인증 헤더 구성: ENVIRONMENT 기준으로 명확 분기
    if [[ "$ENVIRONMENT" == "Bearer" && -n "${ACCESS_TOKEN:-$BEARER_TOKEN}" ]]; then
        # Bearer 환경: Authorization 헤더만 전송 (Cookie 제외)
        local __jwt_token
        __jwt_token="$(get_bearer_jwt)"
        curl_cmd="$curl_cmd -H 'Authorization: Bearer $__jwt_token'"
    elif [[ "$ENVIRONMENT" == "Auth" && -n "$TOKEN" ]]; then
        # Auth 환경: _oauth2_proxy 쿠키만 사용
        curl_cmd="$curl_cmd -H 'Cookie: $TOKEN'"
    else
        # 안전장치(환경이 비정상일 때): 보유 토큰에 따라 합리적 기본값
        if [[ -n "$TOKEN" ]]; then
            curl_cmd="$curl_cmd -H 'Cookie: $TOKEN'"
        elif [[ -n "${ACCESS_TOKEN:-$BEARER_TOKEN}" ]]; then
            local __jwt_token2
            __jwt_token2="$(get_bearer_jwt)"
            curl_cmd="$curl_cmd -H 'Authorization: Bearer $__jwt_token2'"
        fi
    fi
    
    # Provider 헤더: BEARER 모드에서는 Name까지, OAUTH(쿠키) 모드에서는 Id만
    if [[ -n "$X_PROVIDER_ID" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Id: $X_PROVIDER_ID'"
    fi
    if [[ "$ENVIRONMENT" == "Bearer" && -n "$X_PROVIDER_NAME" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Name: $X_PROVIDER_NAME'"
    fi
    
    curl_cmd="$curl_cmd -X $method"
    
    if [[ -n "$data" ]]; then
        # JSON 데이터를 파일로 저장하여 이스케이프 문제 해결
        local temp_data_file=$(mktemp)
        echo "$data" > "$temp_data_file"
        curl_cmd="$curl_cmd -d @$temp_data_file"
    fi
    
    curl_cmd="$curl_cmd '$DOMAIN$endpoint'"
    
    # 재시도 로직
    while [[ $retry_count -lt $MAX_RETRIES ]]; do
        local start_time=$(date +%s.%N)
        local response=$(eval $curl_cmd 2>/dev/null)
        local end_time=$(date +%s.%N)
        local duration=$(echo "$end_time - $start_time" | bc -l 2>/dev/null || echo "0")
        
        parse_api_response "$response"
        # 성공 판단
        if [[ "${API_PARSE_HTTP_CODE}" =~ ^(200|201|202)$ ]]; then
            # 임시 파일 정리
            if [[ -n "$temp_data_file" && -f "$temp_data_file" ]]; then
                rm -f "$temp_data_file"
            fi
            # 성공 시 JSON 응답 반환
            echo "$API_PARSE_RESPONSE_BODY"
            return 0
        else
            ((retry_count++))
            if [[ $retry_count -lt $MAX_RETRIES ]]; then
                sleep $RETRY_DELAY
            else
                # 임시 파일 정리
                if [[ -n "$temp_data_file" && -f "$temp_data_file" ]]; then
                    rm -f "$temp_data_file"
                fi
                return 1
            fi
        fi
    done
}



# GET 요청
api_get() {
    local endpoint="$1"
    local description="$2"
    api_call "GET" "$endpoint" "" "$description"
}

# GET 요청 (상태 코드와 응답 모두 반환)
api_get_with_status() {
    local endpoint="$1"
    local description="$2"
    
    # Bearer 모드일 때 만료 임계값 검사 후 필요 시 즉시 갱신
    ensure_valid_bearer_token
    
    # curl 명령어 구성
    local curl_cmd="curl $CURL_BASE_OPTS"
    curl_cmd="$curl_cmd -H 'Content-Type: $CONTENT_TYPE'"
    
    if [[ "$ENVIRONMENT" == "Bearer" && -n "$(get_bearer_jwt)" ]]; then
        local __jwt_token
        __jwt_token="$(get_bearer_jwt)"
        curl_cmd="$curl_cmd -H 'Authorization: Bearer $__jwt_token'"
    elif [[ "$ENVIRONMENT" == "Auth" && -n "$TOKEN" ]]; then
        curl_cmd="$curl_cmd -H 'Cookie: $TOKEN'"
    fi

    if [[ -n "$X_PROVIDER_ID" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Id: $X_PROVIDER_ID'"
    fi
    if [[ "$ENVIRONMENT" == "Bearer" && -n "$X_PROVIDER_NAME" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Name: $X_PROVIDER_NAME'"
    fi

    curl_cmd="$curl_cmd -X GET"
    curl_cmd="$curl_cmd '$DOMAIN$endpoint'"
    
    # API 호출
    local response=$(eval $curl_cmd 2>/dev/null)
    parse_api_response "$response"
    echo "HTTP_CODE:$API_PARSE_HTTP_CODE"
    echo "TIME:$API_PARSE_RESPONSE_TIME"
    echo "$API_PARSE_RESPONSE_BODY"
    if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]]; then
        return 0
    else
        return 1
    fi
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

# PUT 요청 (상태 코드와 응답 모두 반환)
api_put_with_status() {
    local endpoint="$1"
    local data="$2"
    local description="$3"
    
    # Bearer 모드일 때 만료 임계값 검사 후 필요 시 즉시 갱신
    ensure_valid_bearer_token
    
    # curl 명령어 구성
    local curl_cmd="curl $CURL_BASE_OPTS"
    curl_cmd="$curl_cmd -H 'Content-Type: $CONTENT_TYPE'"
    
    if [[ "$ENVIRONMENT" == "Bearer" && -n "$(get_bearer_jwt)" ]]; then
        local __jwt_token
        __jwt_token="$(get_bearer_jwt)"
        curl_cmd="$curl_cmd -H 'Authorization: Bearer $__jwt_token'"
    elif [[ "$ENVIRONMENT" == "Auth" && -n "$TOKEN" ]]; then
        curl_cmd="$curl_cmd -H 'Cookie: $TOKEN'"
    fi

    if [[ -n "$X_PROVIDER_ID" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Id: $X_PROVIDER_ID'"
    fi
    if [[ "$ENVIRONMENT" == "Bearer" && -n "$X_PROVIDER_NAME" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Name: $X_PROVIDER_NAME'"
    fi

    curl_cmd="$curl_cmd -X PUT"
    
    if [[ -n "$data" ]]; then
        local temp_data_file=$(mktemp)
        echo "$data" > "$temp_data_file"
        curl_cmd="$curl_cmd -d @$temp_data_file"
    fi
    
    curl_cmd="$curl_cmd '$DOMAIN$endpoint'"
    
    # API 호출
    local response=$(eval $curl_cmd 2>/dev/null)
    if [[ -n "$temp_data_file" && -f "$temp_data_file" ]]; then
        rm -f "$temp_data_file"
    fi
    parse_api_response "$response"
    echo "HTTP_CODE:$API_PARSE_HTTP_CODE"
    echo "TIME:$API_PARSE_RESPONSE_TIME"
    echo "$API_PARSE_RESPONSE_BODY"
    if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]]; then
        return 0
    else
        return 1
    fi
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
        print_api_success "📤 PUT 결과:" "$http_code" "$response_body" "📤 PUT 성공: HTTP $http_code, $response_body"
        return 0
    else
        handle_api_failure "$http_code" "$response_body" "PUT"
        return 1
    fi
}

# POST 요청 (상태 코드와 응답 모두 반환)
api_post_with_status() {
    local endpoint="$1"
    local data="$2"
    local description="$3"
    
    # Bearer 모드일 때 만료 임계값 검사 후 필요 시 즉시 갱신
    ensure_valid_bearer_token
    
    # curl 명령어 구성
    local curl_cmd="curl $CURL_BASE_OPTS"
    curl_cmd="$curl_cmd -H 'Content-Type: $CONTENT_TYPE'"
    
    if [[ "$ENVIRONMENT" == "Bearer" && -n "$(get_bearer_jwt)" ]]; then
        local __jwt_token
        __jwt_token="$(get_bearer_jwt)"
        curl_cmd="$curl_cmd -H 'Authorization: Bearer $__jwt_token'"
    elif [[ "$ENVIRONMENT" == "Auth" && -n "$TOKEN" ]]; then
        curl_cmd="$curl_cmd -H 'Cookie: $TOKEN'"
    fi

    if [[ -n "$X_PROVIDER_ID" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Id: $X_PROVIDER_ID'"
    fi
    if [[ "$ENVIRONMENT" == "Bearer" && -n "$X_PROVIDER_NAME" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Name: $X_PROVIDER_NAME'"
    fi

    curl_cmd="$curl_cmd -X POST"

    if [[ -n "$data" ]]; then
        local temp_data_file=$(mktemp)
        echo "$data" > "$temp_data_file"
        curl_cmd="$curl_cmd -d @$temp_data_file"
    fi
    
    curl_cmd="$curl_cmd '$DOMAIN$endpoint'"
    
    # API 호출
    local response=$(eval $curl_cmd 2>/dev/null)
    if [[ -n "$temp_data_file" && -f "$temp_data_file" ]]; then
        rm -f "$temp_data_file"
    fi
    parse_api_response "$response"
    echo "HTTP_CODE:$API_PARSE_HTTP_CODE"
    echo "TIME:$API_PARSE_RESPONSE_TIME"
    echo "$API_PARSE_RESPONSE_BODY"
    if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]]; then
        return 0
    else
        return 1
    fi
}



# POST 요청 (multipart/form-data, 상태 코드와 응답 모두 반환)
api_post_multipart_with_status() {
    local endpoint="$1"
    local data="$2"
    local description="$3"
    local field_name="${MULTIPART_FIELD_NAME:-request}"

    # Bearer 모드일 때 만료 임계값 검사 후 필요 시 즉시 갱신
    ensure_valid_bearer_token

    # curl 명령어 구성 (multipart는 Content-Type을 curl이 자동 설정)
    local curl_cmd="curl $CURL_BASE_OPTS"

    if [[ "$ENVIRONMENT" == "Bearer" && -n "$(get_bearer_jwt)" ]]; then
        local __jwt_token
        __jwt_token="$(get_bearer_jwt)"
        curl_cmd="$curl_cmd -H 'Authorization: Bearer $__jwt_token'"
    elif [[ "$ENVIRONMENT" == "Auth" && -n "$TOKEN" ]]; then
        curl_cmd="$curl_cmd -H 'Cookie: $TOKEN'"
    fi

    if [[ -n "$X_PROVIDER_ID" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Id: $X_PROVIDER_ID'"
    fi
    if [[ "$ENVIRONMENT" == "Bearer" && -n "$X_PROVIDER_NAME" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Name: $X_PROVIDER_NAME'"
    fi

    curl_cmd="$curl_cmd -X POST"

    # multipart form field에 JSON 파일로 첨부
    local temp_data_file=""
    if [[ -n "$data" ]]; then
        temp_data_file=$(mktemp)
        echo "$data" > "$temp_data_file"
        curl_cmd="$curl_cmd -F '$field_name=@$temp_data_file;type=application/json'"
    fi

    curl_cmd="$curl_cmd '$DOMAIN$endpoint'"

    # API 호출
    local response=$(eval $curl_cmd 2>/dev/null)
    if [[ -n "$temp_data_file" && -f "$temp_data_file" ]]; then
        rm -f "$temp_data_file"
    fi
    parse_api_response "$response"
    echo "HTTP_CODE:$API_PARSE_HTTP_CODE"
    echo "TIME:$API_PARSE_RESPONSE_TIME"
    echo "$API_PARSE_RESPONSE_BODY"
    if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]]; then
        return 0
    else
        return 1
    fi
}

# DELETE 요청 (상태 코드와 응답 모두 반환)
api_delete_with_status() {
    local endpoint="$1"
    local description="$2"
    local data_optional="$3"   # 선택: DELETE with body 지원
    
    # Bearer 모드일 때 만료 임계값 검사 후 필요 시 즉시 갱신
    ensure_valid_bearer_token
    
    # curl 명령어 구성
    local curl_cmd="curl $CURL_BASE_OPTS"
    curl_cmd="$curl_cmd -H 'Content-Type: $CONTENT_TYPE'"
    
    if [[ "$ENVIRONMENT" == "Bearer" && -n "$(get_bearer_jwt)" ]]; then
        local __jwt_token
        __jwt_token="$(get_bearer_jwt)"
        curl_cmd="$curl_cmd -H 'Authorization: Bearer $__jwt_token'"
    elif [[ "$ENVIRONMENT" == "Auth" && -n "$TOKEN" ]]; then
        curl_cmd="$curl_cmd -H 'Cookie: $TOKEN'"
    fi

    if [[ -n "$X_PROVIDER_ID" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Id: $X_PROVIDER_ID'"
    fi
    if [[ "$ENVIRONMENT" == "Bearer" && -n "$X_PROVIDER_NAME" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Name: $X_PROVIDER_NAME'"
    fi

    curl_cmd="$curl_cmd -X DELETE"

    # 선택적 본문 처리
    local temp_data_file=""
    if [[ -n "$data_optional" ]]; then
        temp_data_file=$(mktemp)
        echo "$data_optional" > "$temp_data_file"
        curl_cmd="$curl_cmd -d @$temp_data_file"
    fi

    curl_cmd="$curl_cmd '$DOMAIN$endpoint'"
    
    # API 호출
    local response=$(eval $curl_cmd 2>/dev/null)
    if [[ -n "$temp_data_file" && -f "$temp_data_file" ]]; then
        rm -f "$temp_data_file"
    fi
    parse_api_response "$response"
    echo "HTTP_CODE:$API_PARSE_HTTP_CODE"
    echo "TIME:$API_PARSE_RESPONSE_TIME"
    echo "$API_PARSE_RESPONSE_BODY"
    if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202|204)$ ]]; then
        return 0
    else
        return 1
    fi
}

# DELETE 요청 (multipart/form-data, 상태 코드와 응답 모두 반환)
api_delete_multipart_with_status() {
    local endpoint="$1"
    local description="$2"
    local data_optional="$3"   # multipart에 담을 JSON 본문
    local field_name="${MULTIPART_FIELD_NAME:-request}"

    # Bearer 모드일 때 만료 임계값 검사 후 필요 시 즉시 갱신
    ensure_valid_bearer_token

    # curl 명령어 구성 (multipart는 Content-Type을 curl이 자동 설정)
    local curl_cmd="curl $CURL_BASE_OPTS"

    if [[ "$ENVIRONMENT" == "Bearer" && -n "$(get_bearer_jwt)" ]]; then
        local __jwt_token
        __jwt_token="$(get_bearer_jwt)"
        curl_cmd="$curl_cmd -H 'Authorization: Bearer $__jwt_token'"
    elif [[ "$ENVIRONMENT" == "Auth" && -n "$TOKEN" ]]; then
        curl_cmd="$curl_cmd -H 'Cookie: $TOKEN'"
    fi

    if [[ -n "$X_PROVIDER_ID" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Id: $X_PROVIDER_ID'"
    fi
    if [[ "$ENVIRONMENT" == "Bearer" && -n "$X_PROVIDER_NAME" ]]; then
        curl_cmd="$curl_cmd -H 'X-Provider-Name: $X_PROVIDER_NAME'"
    fi

    curl_cmd="$curl_cmd -X DELETE"

    # multipart form field에 JSON 파일로 첨부
    local temp_data_file=""
    if [[ -n "$data_optional" ]]; then
        temp_data_file=$(mktemp)
        echo "$data_optional" > "$temp_data_file"
        curl_cmd="$curl_cmd -F '$field_name=@$temp_data_file;type=application/json'"
    fi

    curl_cmd="$curl_cmd '$DOMAIN$endpoint'"

    # API 호출
    local response=$(eval $curl_cmd 2>/dev/null)
    if [[ -n "$temp_data_file" && -f "$temp_data_file" ]]; then
        rm -f "$temp_data_file"
    fi
    parse_api_response "$response"
    echo "HTTP_CODE:$API_PARSE_HTTP_CODE"
    echo "TIME:$API_PARSE_RESPONSE_TIME"
    echo "$API_PARSE_RESPONSE_BODY"
    if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202|204)$ ]]; then
        return 0
    else
        return 1
    fi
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
        print_api_success "📤 POST 결과:" "$http_code" "$response_body" "📤 POST 성공: HTTP $http_code, $response_body"
        return 0
    else
        export LAST_RESPONSE_BODY="$response_body"
        handle_api_failure "$http_code" "$response_body" "POST"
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
        print_api_success "📤 POST(multipart) 결과:" "$http_code" "$response_body" "📤 POST(multipart) 성공: HTTP $http_code, $response_body"
        return 0
    else
        export LAST_RESPONSE_BODY="$response_body"
        handle_api_failure "$http_code" "$response_body" "POST(multipart)"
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
        print_api_success "📥 GET 성공:" "$http_code" "$response_body" "📥 GET 성공: HTTP $http_code, $step_name 확인 완료"
        return 0
    else
        handle_api_failure "$http_code" "$response_body" "GET"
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
    if [[ "$http_code" =~ ^(200|204)$ ]]; then
        print_api_success "🗑️ DELETE 성공:" "$http_code" "$response_body" "🗑️ DELETE 성공: HTTP $http_code, $resource_name 삭제 완료"
        return 0
    else
        handle_api_failure "$http_code" "$response_body" "DELETE"
        return 1
    fi
}

# DELETE 멀티파트 호출 및 결과 파싱 함수
call_api_delete_multipart_with_parsing() {
    local endpoint="$1"
    local step_name="$2"
    local resource_name="$3"
    local data_optional="$4"  # multipart JSON

    local api_response=$(api_delete_multipart_with_status "$endpoint" "$step_name" "$data_optional")
    local api_exit_code=$?
    parse_api_response "$api_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    export LAST_HTTP_CODE="$http_code"
    if [[ "$http_code" =~ ^(200|204)$ ]]; then
        print_api_success "🗑️ DELETE(multipart) 성공:" "$http_code" "$response_body" "🗑️ DELETE(multipart) 성공: HTTP $http_code, $resource_name 삭제 완료"
        return 0
    else
        handle_api_failure "$http_code" "$response_body" "DELETE(multipart)"
        return 1
    fi
}