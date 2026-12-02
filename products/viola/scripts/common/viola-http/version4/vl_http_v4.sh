#!/bin/bash
# =============================================================================
# Viola 4.x HTTP 통신
# -----------------------------------------------------------------------------
# - 솔루션 버전이 4.x.x 일 때만 사용한다. 3.x.x 는 vl_http.sh 의 기존 함수를 그대로 쓴다.
# - 여기에는 요청을 보내는 함수만 둔다. 엔드포인트·도메인은 vl_api_v4.sh 가 정한다.
# - 전송 자체(헤더, curl, 상태 코드)는 vl_http.sh 의 api_get_with_status / api_post_with_status 를 사용한다.
#   4.x 에서 헤더나 타임아웃이 달라지면 이 파일만 고친다.
# =============================================================================

# GET ($1=endpoint, $2=description)
http_v4_get_with_status() {
    local endpoint="$1" description="$2"
    api_get_with_status "$endpoint" "$description"
}

# POST ($1=endpoint, $2=body, $3=description)
http_v4_post_with_status() {
    local endpoint="$1" body="$2" description="$3"
    api_post_with_status "$endpoint" "$body" "$description"
}
