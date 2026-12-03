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

# Pod 목록: POST /multi-cluster/pods/list
#   body: {"targets":[{"providerId":"<X_PROVIDER_ID>","scope":"ALL","namespaces":[]}]}
#   (3.x 는 GET /multi-cluster/pods 를 그대로 사용 — vl_http.sh 의 api_list_pods_with_status 참고)
_api_v4_pods_body() {
    printf '{"targets":[{"providerId":"%s","scope":"ALL","namespaces":[]}]}' "${X_PROVIDER_ID:-}"
}

api_v4_list_pods_with_status() {
    local description="${1:-Pod 목록 조회}"
    _vl_api_v4_http || return 1
    http_v4_post_with_status "/multi-cluster/pods/list" "$(_api_v4_pods_body)" "$description"
}

# multi-cluster list 계열 body (스케줄 백업·백업 목록)
#   $1=includeManagement(true|false), $2=providerId 목록(줄바꿈 구분)
#   → {"includeManagement":<$1>,"targets":[{"providerId":"..","scope":"ALL","namespaces":[]}, ...]}
_api_v4_multi_list_body() {
    local include_mgmt="${1:-false}" ids="${2:-}"
    printf '%s\n' "$ids" | jq -Rnc --argjson inc "$include_mgmt" '
        {includeManagement: $inc,
         targets: [inputs | select(length > 0) | {providerId: ., scope: "ALL", namespaces: []}]}'
}

# 조회 대상 providerId 목록 (줄바꿈 구분, X_PROVIDER_ID 선두·중복 제거)
#   VL_BACKUP_PROVIDER_IDS(공백 구분)가 있으면 그 값을 쓰고,
#   없으면 GET /management/clusters 의 providerId 를 모두 모은다. 조회 실패 시 X_PROVIDER_ID 만 반환.
_api_v4_all_provider_ids() {
    local ids="" resp body saved_omit="${VL_HTTP_OMIT_PROVIDER_HEADERS:-}"
    if [[ -n "${VL_BACKUP_PROVIDER_IDS:-}" ]]; then
        # shellcheck disable=SC2086
        ids=$(printf '%s\n' ${VL_BACKUP_PROVIDER_IDS})
    elif _vl_api_v4_http && command -v jq >/dev/null 2>&1; then
        export VL_HTTP_OMIT_PROVIDER_HEADERS=1
        resp=$(http_v4_get_with_status "/management/clusters" "클러스터 providerId 조회" 2>/dev/null) || true
        if [[ -n "$saved_omit" ]]; then
            export VL_HTTP_OMIT_PROVIDER_HEADERS="$saved_omit"
        else
            unset VL_HTTP_OMIT_PROVIDER_HEADERS
        fi
        # api_get_with_status 출력: 1행 HTTP_CODE, 2행 TIME, 이후 본문
        body=$(printf '%s\n' "$resp" | tail -n +3 | tr -d '\r')
        ids=$(printf '%s' "$body" | jq -r '
            (if (.data | type) == "array" then .data
             elif (.data.list | type) == "array" then .data.list
             elif (.data.content | type) == "array" then .data.content
             else [] end) | .[] | .providerId // empty' 2>/dev/null)
    fi
    printf '%s\n%s\n' "${X_PROVIDER_ID:-}" "$ids" | awk 'NF && !seen[$0]++'
}

# 스케줄 백업 목록: POST /multi-cluster/backup-schedules/list
#   body: {"includeManagement":false,"targets":[{"providerId":"<X_PROVIDER_ID>","scope":"ALL","namespaces":[]}]}
#   (3.x 는 GET /management/backup-schedules — vl_http.sh 의 api_list_backup_schedules_with_status 참고)
api_v4_list_backup_schedules_with_status() {
    local description="${1:-스케줄 백업 목록 조회}"
    _vl_api_v4_http || return 1
    http_v4_post_with_status "/multi-cluster/backup-schedules/list" \
        "$(_api_v4_multi_list_body false "${X_PROVIDER_ID:-}")" "$description"
}

# 백업 목록: POST /multi-cluster/backups/list
#   body: {"includeManagement":false,"targets":[{"providerId":"<X_PROVIDER_ID>","scope":"ALL","namespaces":[]}]}
#   (3.x 는 GET /management/backups — vl_http.sh 의 api_list_backups_with_status 참고)
api_v4_list_backups_with_status() {
    local description="${1:-백업 목록 조회}"
    _vl_api_v4_http || return 1
    http_v4_post_with_status "/multi-cluster/backups/list" \
        "$(_api_v4_multi_list_body false "${X_PROVIDER_ID:-}")" "$description"
}

# 복원 이력 목록: POST /multi-cluster/restore-history/list
#   body: {"includeManagement":true,"targets":[클러스터별 {"providerId":..,"scope":"ALL","namespaces":[]}]}
#   (3.x 는 GET /management/restores — vl_http.sh 의 api_list_restores_with_status 참고)
api_v4_list_restores_with_status() {
    local description="${1:-복원 이력 목록 조회}"
    _vl_api_v4_http || return 1
    http_v4_post_with_status "/multi-cluster/restore-history/list" \
        "$(_api_v4_multi_list_body true "$(_api_v4_all_provider_ids)")" "$description"
}

# 노드 상세: GET /nodes/{name}  ※ 4.x 경로 미검증
api_v4_get_node_detail_with_status() {
    local node_name="$1" description="${2:-노드 상세 조회}"
    _vl_api_v4_http || return 1
    http_v4_get_with_status "/nodes/${node_name}" "$description"
}
