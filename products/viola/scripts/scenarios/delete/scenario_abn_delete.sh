#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 90: 비정상 dataset TC 리소스 삭제
# =============================================================================
# AT/INT 매핑: report/tc_registry/viola/s_abn_auto_mat.tsv
# 삭제 단계 step_name 에는 해당 리소스 생성(create)과 동일 AT 를 넣어 TC 리포트와 맞춤.
# =============================================================================

# 스크립트·제품 루트 (create/delete 동일 패턴)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0
source "$PROJECT_ROOT/scripts/scenarios/create/abn_resource_names.sh"

# =============================================================================
# HPA 삭제 (scenario_4와 동일: DELETE /multi-cluster/horizontalpodautoscalers)
# =============================================================================
_delete_hpa() {
    local name="$1"
    local step_name="${2:-HPA 삭제}"

    ((step_count++))
    vl_log_step_begin "$step_name"
    local ts; ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')

    # 존재 확인
    local check; check=$(api_get_with_status "/namespaces/$NAMESPACE/horizontalpodautoscalers/$name" "$step_name")
    parse_api_response "$check"
    local check_success; check_success=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.success // empty' 2>/dev/null)
    if [[ "$check_success" != "true" ]]; then
        echo -e "  ${YELLOW}⚠️  HPA '$name' 없음 (스킵)${NC}"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "404" "" "$ts"
        vl_log_delete_step_pass "$step_name"
        ((success_count++))
        echo ""
        return 0
    fi

    # scenario_4 방식: DELETE /multi-cluster/horizontalpodautoscalers + JSON body
    local body_json
    body_json=$(cat <<EOF
[{"resourceType":"HorizontalPodAutoscaler","name":"$name","namespace":"$NAMESPACE","providerId":"$X_PROVIDER_ID"}]
EOF
)
    local api_response; api_response=$(api_delete_with_status "/multi-cluster/horizontalpodautoscalers" "$step_name" "$body_json")
    parse_api_response "$api_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"

    export LAST_HTTP_CODE="$http_code"
    if [[ "$http_code" =~ ^(200|201|202|204)$ ]]; then
        print_api_success "🗑️ DELETE 결과:" "$http_code" "$response_body" "🗑️ DELETE 성공: HTTP $http_code"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
        vl_log_delete_step_pass "$step_name"
        ((success_count++))
    else
        handle_api_failure "$http_code" "$response_body" "DELETE" "$step_name"
        record_failure "$step_name" "$http_code" "${LAST_FAILURE_MESSAGE:-$response_body}"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "${LAST_FAILURE_MESSAGE:-$response_body}" "$ts"
        vl_log_delete_step_fail "$step_name" "$http_code" "${LAST_FAILURE_MESSAGE:-$response_body}"
        ((failure_count++))
    fi
    echo ""
}

# 리소스 존재 확인 후 삭제 (없으면 스킵)
# $3 선택: record_step_result / TC 리포트용 step_name (예: "[AT-VLA-ABN-009] Pod 삭제 (DELETE)")
_safe_delete() {
    local resource_type="$1"
    local resource_name="$2"
    local step_name="${3:-}"

    if [[ -z "$resource_name" ]]; then
        return 0
    fi

    local api_endpoint ts
    api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
    [[ -z "$step_name" ]] && step_name="$resource_type 삭제"
    ((step_count++))
    vl_log_step_begin "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')

    if [[ -z "$api_endpoint" ]]; then
        echo -e "${RED}❌ 지원하지 않는 리소스 타입: $resource_type${NC}"
        record_failure "$step_name" "422" "지원하지 않는 리소스 타입: $resource_type"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "422" "지원하지 않는 리소스 타입: $resource_type" "$ts"
        vl_log_delete_step_fail "$step_name" "422" "지원하지 않는 리소스 타입: $resource_type"
        echo ""
        return 1
    fi

    # 존재 확인
    local check_resp; check_resp=$(api_get_with_status "$api_endpoint" "$step_name")
    parse_api_response "$check_resp"
    local check_success; check_success=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.success // empty' 2>/dev/null)

    if [[ "$check_success" != "true" ]]; then
        echo -e "  ${YELLOW}⚠️  $resource_type '$resource_name' 없음 (스킵)${NC}"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "404" "" "$ts"
        vl_log_delete_step_pass "$step_name"
        ((success_count++))
        echo ""
        return 0
    fi

    local api_response http_code response_body
    api_response=$(api_delete_with_status "$api_endpoint" "$step_name")
    parse_api_response "$api_response"
    http_code="$API_PARSE_HTTP_CODE"
    response_body="$API_PARSE_RESPONSE_BODY"
    export LAST_HTTP_CODE="$http_code"

    if [[ "$http_code" =~ ^(200|201|202|204)$ ]]; then
        print_api_success "🗑️ DELETE 결과:" "$http_code" "$response_body" "🗑️ DELETE 성공: HTTP $http_code"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
        vl_log_delete_step_pass "$step_name"
        ((success_count++))
    else
        handle_api_failure "$http_code" "$response_body" "DELETE" "$step_name"
        record_failure "$step_name" "$http_code" "${LAST_FAILURE_MESSAGE:-$response_body}"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "${LAST_FAILURE_MESSAGE:-$response_body}" "$ts"
        vl_log_delete_step_fail "$step_name" "$http_code" "${LAST_FAILURE_MESSAGE:-$response_body}"
        ((failure_count++))
    fi
    echo ""
}

# ids.env 한 파일만 사용 — source 로 ABN_RUN_SUFFIX 가 설정되면 abn_export_resource_names 로 이름 복원

scenario_90_abnormal_dataset_delete() {
    local scenario_name="비정상 dataset TC - 리소스 삭제"
    start_scenario_common "$scenario_name" "scenario_abn_delete" "delete"

    local _ids_file="$PROJECT_ROOT/config/ids/ids.env"
    if [[ ! -f "$_ids_file" ]]; then
        echo -e "${RED}❌ $_ids_file 없음. 비정상 dataset TC 생성(create)을 먼저 실행하세요.${NC}"
        echo ""
        finish_scenario_with_logging "$scenario_name" 0 0
        return 1
    fi
    source "$_ids_file"
    if [[ -z "${ABN_RUN_SUFFIX:-}" ]]; then
        echo -e "${RED}❌ ids.env 에 ABN_RUN_SUFFIX 가 없습니다. ABN create 를 먼저 실행하세요.${NC}"
        echo ""
        finish_scenario_with_logging "$scenario_name" 0 0
        return 1
    fi
    abn_export_resource_names "$ABN_RUN_SUFFIX"

    vl_log_delete_show_target "$scenario_name" "${RESOURCE_PREFIX_NAME:-abn-$ABN_RUN_SUFFIX}"

    echo -e "${CYAN}🗑️ 비정상 dataset TC 리소스 삭제 시작${NC}"
    echo ""
    echo "  삭제 대상 Namespace: $NAMESPACE"
    echo ""
    echo "=================================================="
    echo ""

    # ── TC 1 (INT-VLA-ABN-001~003): readinessProbe httpGet 404
    echo -e "${CYAN}[ TC 1 (INT-VLA-ABN-001~003) — readinessProbe httpGet 404 ]${NC}"
    _safe_delete "Pod"        "$ABN_POD_PROBE"        "[AT-VLA-ABN-009] Pod 삭제 (DELETE)"
    _safe_delete "Service"    "$ABN_SVC_PROBE"       "[AT-VLA-ABN-005] Service 삭제 (DELETE)"
    _safe_delete "Deployment" "$ABN_DEPLOY_PROBE_HTTP" "[AT-VLA-ABN-003] Deployment 삭제 (DELETE)"

    # ── TC 2 (INT-VLA-ABN-004~006): readinessProbe tcpSocket 연결 거부
    echo -e "${CYAN}[ TC 2 (INT-VLA-ABN-004~006) — readinessProbe tcpSocket 연결 거부 ]${NC}"
    _safe_delete "Service"    "$ABN_SVC_PROBE_TCP"    "[AT-VLA-ABN-015] Service 삭제 (DELETE)"
    _safe_delete "Deployment" "$ABN_DEPLOY_PROBE_TCP" "[AT-VLA-ABN-013] Deployment 삭제 (DELETE)"

    # ── TC 3 (INT-VLA-ABN-007~008): readinessProbe exec 파일 없음
    echo -e "${CYAN}[ TC 3 (INT-VLA-ABN-007~008) — readinessProbe exec 파일 없음 ]${NC}"
    _safe_delete "Service"    "$ABN_SVC_PROBE_EXEC"   "[AT-VLA-ABN-021] Service 삭제 (DELETE)"
    _safe_delete "Deployment" "$ABN_DEPLOY_PROBE_EXEC" "[AT-VLA-ABN-024] Deployment 삭제 (DELETE)"

    # ── TC 4 (INT-VLA-ABN-009~010): readinessProbe exec 권한 오류
    echo -e "${CYAN}[ TC 4 (INT-VLA-ABN-009~010) — readinessProbe exec 권한 오류 ]${NC}"
    _safe_delete "Service"    "$ABN_SVC_PROBE_EXEC2"  "[AT-VLA-ABN-029] Service 삭제 (DELETE)"
    _safe_delete "Deployment" "$ABN_DEPLOY_PROBE_EXEC2" "[AT-VLA-ABN-032] Deployment 삭제 (DELETE)"

    # ── TC 5 (INT-VLA-ABN-011~012): readinessProbe 외부 IP timeout
    echo -e "${CYAN}[ TC 5 (INT-VLA-ABN-011~012) — readinessProbe 외부 IP timeout ]${NC}"
    _safe_delete "Service"    "$ABN_SVC_PROBE_HOST"  "[AT-VLA-ABN-037] Service 삭제 (DELETE)"
    _safe_delete "Deployment" "$ABN_DEPLOY_PROBE_HOST" "[AT-VLA-ABN-040] Deployment 삭제 (DELETE)"

    # ── TC 6 (INT-VLA-ABN-013~014): 존재하지 않는 StorageClass 참조
    echo -e "${CYAN}[ TC 6 (INT-VLA-ABN-013~014) — 존재하지 않는 StorageClass ]${NC}"
    _safe_delete "Pod" "$ABN_POD_PVC_MOUNT" "[AT-VLA-ABN-051] Pod 삭제 (DELETE)"
    _safe_delete "PVC" "$ABN_PVC_INVALID_SC" "[AT-VLA-ABN-047] PVC 삭제 (DELETE)"

    # ── TC 7 (INT-VLA-ABN-015~016): 파드/서비스 label mismatch
    echo -e "${CYAN}[ TC 7 (INT-VLA-ABN-015~016) — label mismatch ]${NC}"
    _safe_delete "Pod"     "$ABN_POD_MISMATCH" "[AT-VLA-ABN-054] Pod 삭제 (DELETE)"
    _safe_delete "Service" "$ABN_SVC_MISMATCH" "[AT-VLA-ABN-057] Service 삭제 (DELETE)"

    # ── TC 8 (INT-VLA-ABN-017~018): 사이드카 컨테이너 이미지 오류
    echo -e "${CYAN}[ TC 8 (INT-VLA-ABN-017~018) — 사이드카 이미지 오류 ]${NC}"
    _safe_delete "Pod"     "$ABN_POD_SIDECAR" "[AT-VLA-ABN-064] Pod 삭제 (DELETE)"
    _safe_delete "Service" "$ABN_SVC_SIDECAR" "[AT-VLA-ABN-060] Service 삭제 (DELETE)"

    # ── TC 9 (INT-VLA-ABN-019): 노드 물리 자원 초과
    echo -e "${CYAN}[ TC 9 (INT-VLA-ABN-019) — 노드 자원 초과 ]${NC}"
    _safe_delete "Pod" "$ABN_POD_OVERLOAD" "[AT-VLA-ABN-069] Pod 삭제 (DELETE)"

    # ── TC 10 (INT-VLA-ABN-020): ReadOnly 볼륨 쓰기 시도
    echo -e "${CYAN}[ TC 10 (INT-VLA-ABN-020) — ReadOnly 볼륨 쓰기 ]${NC}"
    _safe_delete "Pod" "$ABN_POD_READONLY" "[AT-VLA-ABN-073] Pod 삭제 (DELETE)"

    # ── TC 11 (INT-VLA-ABN-021~024): 존재하지 않는 ConfigMap/Secret 참조
    echo -e "${CYAN}[ TC 11 (INT-VLA-ABN-021~024) — 존재하지 않는 ConfigMap/Secret ]${NC}"
    _safe_delete "Pod"       "$ABN_POD_MISSING_CM" "[AT-VLA-ABN-078] Pod 삭제 (DELETE)"
    _safe_delete "Pod"       "$ABN_POD_MISSING_SECRET" "[AT-VLA-ABN-085] Pod 삭제 (DELETE)"
    _safe_delete "ConfigMap" "$ABN_CONFIGMAP_FIX" "[AT-VLA-ABN-081] ConfigMap 삭제 (DELETE)"
    _safe_delete "Secret"    "$ABN_SECRET_FIX" "[AT-VLA-ABN-088] Secret 삭제 (DELETE)"

    # ── TC 12 (INT-VLA-ABN-025~027): 이미 Bound된 PV 재사용 요청
    echo -e "${CYAN}[ TC 12 (INT-VLA-ABN-025~027) — Bound PV 재사용 ]${NC}"
    _safe_delete "PVC" "$ABN_PVC_SECOND" "[AT-VLA-ABN-099] PVC 삭제 (DELETE)"
    _safe_delete "PVC" "$ABN_PVC_FIRST" "[AT-VLA-ABN-095] PVC 삭제 (DELETE)"
    _safe_delete "PV"  "$ABN_PV_BOUND" "[AT-VLA-ABN-091] PV 삭제 (DELETE)"

    # ── TC 13 (INT-VLA-ABN-028~029): AccessMode 불일치 (RWO vs RWX)
    echo -e "${CYAN}[ TC 13 (INT-VLA-ABN-028~029) — AccessMode 불일치 ]${NC}"
    _safe_delete "PVC" "$ABN_PVC_RWX" "[AT-VLA-ABN-106] PVC 삭제 (DELETE)"
    _safe_delete "PV"  "$ABN_PV_RWO" "[AT-VLA-ABN-102] PV 삭제 (DELETE)"

    # ── TC 14 (INT-VLA-ABN-030~031): PV/PVC 용량 불일치
    echo -e "${CYAN}[ TC 14 (INT-VLA-ABN-030~031) — PV/PVC 용량 불일치 ]${NC}"
    _safe_delete "PVC" "$ABN_PVC_LARGE" "[AT-VLA-ABN-113] PVC 삭제 (DELETE)"
    _safe_delete "PV"  "$ABN_PV_SMALL" "[AT-VLA-ABN-109] PV 삭제 (DELETE)"

    # ── TC 15 (INT-VLA-ABN-032~033): resource limit 없는 Deployment HPA
    echo -e "${CYAN}[ TC 15 (INT-VLA-ABN-032~033) — HPA 임계치 작동 ]${NC}"
    _delete_hpa "$ABN_HPA_STARVING" "[AT-VLA-ABN-116] HPA 삭제 (DELETE)"
    _safe_delete "Deployment" "$ABN_DEPLOY_NO_LIMIT" "[AT-VLA-ABN-119] Deployment 삭제 (DELETE)"

    # ── 결과 출력
    local duration; duration=$(end_scenario_timer "$scenario_name")
    local total_steps=$step_count
    local fail_count=$failure_count

    print_scenario_result "$scenario_name" "$duration" "$total_steps" "$success_count" "$fail_count"

    local _success=0
    [[ $fail_count -eq 0 ]] && _success=1
    if [[ "$_success" -ne 0 ]]; then
        rm -f "$_ids_file"
        echo -e "${BLUE}🗑️ ids.env 제거 (다음 ABN create 시 init_resource_ids 로 새 파일)${NC}"
        echo ""
    fi
    finish_scenario_with_logging "$scenario_name" "$_success" 0
}
