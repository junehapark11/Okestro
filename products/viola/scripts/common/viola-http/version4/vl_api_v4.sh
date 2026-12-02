#!/bin/bash
# =============================================================================
# Viola 4.x API 정의 (경로 · 도메인 · 조회 API)
# -----------------------------------------------------------------------------
# - 솔루션 버전이 4.x.x 일 때만 사용한다. 3.x.x 는 이 파일을 읽지 않는다.
# - 여기에는 "어떤 API를 호출하는지"만 둔다. (base 경로, 엔드포인트, body)
# - 실제 HTTP 요청은 vl_http_v4.sh 의 http_v4_* 가 보낸다.
# - env/store.sh 는 버전 확인 후 api_v4_domain_base 로 DOMAIN·DOMAIN_AUTH 를 맞춘다.
# =============================================================================

_VL_API_V4_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 4.x API base. 호스트 뒤에 붙는 경로. 화면에는 호스트만 보이고 env 의 DOMAIN 은 이 경로를 포함한다.
VL_API_V4_BASE_PATH="/v1/viola/kubernetes/api/v1/k8s"

# $1=호스트(스킴+호스트, /v1/viola 이후 없음) → 4.x DOMAIN
api_v4_domain_base() {
    local host="${1%/}"
    printf '%s%s' "$host" "$VL_API_V4_BASE_PATH"
}

# HTTP 파일이 아직 없으면 읽는다. vl_http_v4.sh 는 이 파일을 다시 읽지 않는다.
_vl_api_v4_http() {
    declare -f http_v4_get_with_status >/dev/null 2>&1 && return 0
    [[ -r "${_VL_API_V4_DIR}/vl_http_v4.sh" ]] && source "${_VL_API_V4_DIR}/vl_http_v4.sh"
    declare -f http_v4_get_with_status >/dev/null 2>&1
}

# 클러스터 목록: GET /management/clusters
api_v4_get_clusters_with_status() {
    local description="${1:-클러스터 목록 조회}"
    _vl_api_v4_http || return 1
    http_v4_get_with_status "/management/clusters" "$description"
}

# 네임스페이스 목록: GET /namespaces  (응답 data.items[])
api_v4_get_namespaces_with_status() {
    local description="${1:-NAMESPACE 목록 조회}"
    _vl_api_v4_http || return 1
    http_v4_get_with_status "/namespaces" "$description"
}

# list 계열 POST 공통 body: {"targets":[{"providerId":"<선택한 클러스터 X_PROVIDER_ID>"}]}
# (targets 가 없으면 노드 목록은 400, 이미지 저장소 목록은 403)
_api_v4_targets_body() {
    printf '{"targets":[{"providerId":"%s"}]}' "${X_PROVIDER_ID:-}"
}

# 노드 목록: POST /multi-cluster/nodes/list
api_v4_get_nodes_with_status() {
    local description="${1:-노드 목록 조회}"
    _vl_api_v4_http || return 1
    http_v4_post_with_status "/multi-cluster/nodes/list" "$(_api_v4_targets_body)" "$description"
}

# 이미지 저장소 목록: POST /image-registry/list
#   응답 data[]: imageRegistryName, imageRegistryHost(스킴 없음), imageRegistryProtocol,
#               imageRegistryType, imageRegistryProjectCount, providerName ...
api_v4_get_image_registries_with_status() {
    local description="${1:-이미지 저장소 목록 조회}"
    _vl_api_v4_http || return 1
    http_v4_post_with_status "/image-registry/list" "$(_api_v4_targets_body)" "$description"
}

# 노드 상세: GET /nodes/{name}  ※ 4.x 경로 미검증
api_v4_get_node_detail_with_status() {
    local node_name="$1" description="${2:-노드 상세 조회}"
    _vl_api_v4_http || return 1
    http_v4_get_with_status "/nodes/${node_name}" "$description"
}
