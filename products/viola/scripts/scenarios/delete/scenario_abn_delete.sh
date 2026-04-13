#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 90: 비정상 dataset TC 리소스 삭제
# =============================================================================

# 스크립트·제품 루트 (create/delete 동일 패턴)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/abn_resource_names.sh"

# =============================================================================
# HPA 삭제 (scenario_4와 동일: DELETE /multi-cluster/horizontalpodautoscalers)
# =============================================================================
_delete_hpa() {
    local name="$1"
    local step_name="HPA 삭제"

    echo -e "${YELLOW}🗑️ HPA 삭제: $name${NC}"
    ((step_count++))
    start_step_timer "$step_name"
    local ts; ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')

    # 존재 확인
    local check; check=$(api_get_with_status "/namespaces/$NAMESPACE/horizontalpodautoscalers/$name" "$step_name")
    parse_api_response "$check"
    local check_success; check_success=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.success // empty' 2>/dev/null)
    if [[ "$check_success" != "true" ]]; then
        echo -e "  ${YELLOW}⚠️  HPA '$name' 없음 (스킵)${NC}"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "404" "" "$ts"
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

    if [[ "$http_code" =~ ^(200|201|202|204)$ ]]; then
        local success; success=$(echo "$response_body" | jq -r '.success // "true"' 2>/dev/null)
        local result_code; result_code=$(echo "$response_body" | jq -r '.resultCode // "K0000"' 2>/dev/null)
        local message; message=$(echo "$response_body" | jq -r '.message // "HPA deleted successfully"' 2>/dev/null)
        echo "  🗑️ DELETE 성공:"
        echo "    -> HTTP $http_code, success=$success, resultCode=$result_code"
        echo "    -> message=$message"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
        ((success_count++))
    else
        local display_msg; display_msg=$(echo "$response_body" | jq -r '.message // "Unknown error"' 2>/dev/null)
        export LAST_FAILURE_HTTP_CODE="$http_code"
        export LAST_FAILURE_MESSAGE="$display_msg"
        echo "  ❌ DELETE 실패:"
        echo "    -> HTTP $http_code, success=unknown"
        echo "    -> message=$display_msg"
        record_failure "$step_name" "$http_code" "$display_msg"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$display_msg" "$ts"
        ((failure_count++))
    fi
    echo ""
}

# 리소스 존재 확인 후 삭제 (없으면 스킵)
_safe_delete() {
    local resource_type="$1"
    local resource_name="$2"

    if [[ -z "$resource_name" ]]; then
        return 0
    fi

    local api_endpoint
    api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
    if [[ -z "$api_endpoint" ]]; then
        echo -e "${RED}❌ 지원하지 않는 리소스 타입: $resource_type${NC}"
        echo ""
        return 1
    fi

    ((step_count++))
    local step_name="$resource_type 삭제"

    # 존재 확인
    local check_resp; check_resp=$(api_get_with_status "$api_endpoint" "$step_name")
    parse_api_response "$check_resp"
    local check_success; check_success=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.success // empty' 2>/dev/null)

    if [[ "$check_success" != "true" ]]; then
        echo -e "  ${YELLOW}⚠️  $resource_type '$resource_name' 없음 (스킵)${NC}"
        ((success_count++))
        echo ""
        return 0
    fi

    if delete_single_resource "$resource_type" "$resource_name"; then
        ((success_count++))
    else
        ((failure_count++))
    fi
    echo ""
}

# ids.env 한 파일만 사용 — source 로 ABN_RUN_SUFFIX 가 설정되면 abn_export_resource_names 로 이름 복원

scenario_90_abnormal_dataset_delete() {
    local scenario_name="90. 비정상 dataset TC - 리소스 삭제"
    start_scenario_common "$scenario_name" "scenario_abn_delete" "delete"

    local _ids_file="$PROJECT_ROOT/config/ids/ids.env"
    if [[ ! -f "$_ids_file" ]]; then
        echo -e "${RED}❌ $_ids_file 없음. 시나리오 90 생성(create)을 먼저 실행하세요.${NC}"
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

    echo -e "${CYAN}🗑️ 비정상 dataset TC 리소스 삭제 시작${NC}"
    echo ""
    echo "  삭제 대상 Namespace: $NAMESPACE"
    echo ""
    echo "=================================================="
    echo ""

    # ── TC 1 (ABN-001~003): readinessProbe httpGet 404
    echo -e "${CYAN}[ TC 1 (ABN-001~003) — readinessProbe httpGet 404 ]${NC}"
    _safe_delete "Pod"        "$ABN_POD_PROBE"
    _safe_delete "Service"    "$ABN_SVC_PROBE"
    _safe_delete "Deployment" "$ABN_DEPLOY_PROBE_HTTP"

    # ── TC 2 (ABN-004~006): readinessProbe tcpSocket 연결 거부
    echo -e "${CYAN}[ TC 2 (ABN-004~006) — readinessProbe tcpSocket 연결 거부 ]${NC}"
    _safe_delete "Service"    "$ABN_SVC_PROBE_TCP"
    _safe_delete "Deployment" "$ABN_DEPLOY_PROBE_TCP"

    # ── TC 3 (ABN-007~008): readinessProbe exec 파일 없음
    echo -e "${CYAN}[ TC 3 (ABN-007~008) — readinessProbe exec 파일 없음 ]${NC}"
    _safe_delete "Service"    "$ABN_SVC_PROBE_EXEC"
    _safe_delete "Deployment" "$ABN_DEPLOY_PROBE_EXEC"

    # ── TC 4 (ABN-009~010): readinessProbe exec 권한 오류
    echo -e "${CYAN}[ TC 4 (ABN-009~010) — readinessProbe exec 권한 오류 ]${NC}"
    _safe_delete "Service"    "$ABN_SVC_PROBE_EXEC2"
    _safe_delete "Deployment" "$ABN_DEPLOY_PROBE_EXEC2"

    # ── TC 5 (ABN-011~012): readinessProbe 외부 IP timeout
    echo -e "${CYAN}[ TC 5 (ABN-011~012) — readinessProbe 외부 IP timeout ]${NC}"
    _safe_delete "Service"    "$ABN_SVC_PROBE_HOST"
    _safe_delete "Deployment" "$ABN_DEPLOY_PROBE_HOST"

    # ── TC 6 (ABN-013~014): 존재하지 않는 StorageClass 참조
    echo -e "${CYAN}[ TC 6 (ABN-013~014) — 존재하지 않는 StorageClass ]${NC}"
    _safe_delete "Pod" "$ABN_POD_PVC_MOUNT"
    _safe_delete "PVC" "$ABN_PVC_INVALID_SC"

    # ── TC 7 (ABN-015~016): 파드/서비스 label mismatch
    echo -e "${CYAN}[ TC 7 (ABN-015~016) — label mismatch ]${NC}"
    _safe_delete "Pod"     "$ABN_POD_MISMATCH"
    _safe_delete "Service" "$ABN_SVC_MISMATCH"

    # ── TC 8 (ABN-017~018): 사이드카 컨테이너 이미지 오류
    echo -e "${CYAN}[ TC 8 (ABN-017~018) — 사이드카 이미지 오류 ]${NC}"
    _safe_delete "Pod"     "$ABN_POD_SIDECAR"
    _safe_delete "Service" "$ABN_SVC_SIDECAR"

    # ── TC 9 (ABN-019): 노드 물리 자원 초과
    echo -e "${CYAN}[ TC 9 (ABN-019) — 노드 자원 초과 ]${NC}"
    _safe_delete "Pod" "$ABN_POD_OVERLOAD"

    # ── TC 10 (ABN-020): ReadOnly 볼륨 쓰기 시도
    echo -e "${CYAN}[ TC 10 (ABN-020) — ReadOnly 볼륨 쓰기 ]${NC}"
    _safe_delete "Pod" "$ABN_POD_READONLY"

    # ── TC 11 (ABN-021~024): 존재하지 않는 ConfigMap/Secret 참조
    echo -e "${CYAN}[ TC 11 (ABN-021~024) — 존재하지 않는 ConfigMap/Secret ]${NC}"
    _safe_delete "Pod"       "$ABN_POD_MISSING_CM"
    _safe_delete "Pod"       "$ABN_POD_MISSING_SECRET"
    _safe_delete "ConfigMap" "$ABN_CONFIGMAP_FIX"
    _safe_delete "Secret"    "$ABN_SECRET_FIX"

    # ── TC 12 (ABN-025~027): 이미 Bound된 PV 재사용 요청
    echo -e "${CYAN}[ TC 12 (ABN-025~027) — Bound PV 재사용 ]${NC}"
    _safe_delete "PVC" "$ABN_PVC_SECOND"
    _safe_delete "PVC" "$ABN_PVC_FIRST"
    _safe_delete "PV"  "$ABN_PV_BOUND"

    # ── TC 13 (ABN-028~029): AccessMode 불일치 (RWO vs RWX)
    echo -e "${CYAN}[ TC 13 (ABN-028~029) — AccessMode 불일치 ]${NC}"
    _safe_delete "PVC" "$ABN_PVC_RWX"
    _safe_delete "PV"  "$ABN_PV_RWO"

    # ── TC 14 (ABN-030~031): PV/PVC 용량 불일치
    echo -e "${CYAN}[ TC 14 (ABN-030~031) — PV/PVC 용량 불일치 ]${NC}"
    _safe_delete "PVC" "$ABN_PVC_LARGE"
    _safe_delete "PV"  "$ABN_PV_SMALL"

    # ── TC 15 (ABN-032~033): resource limit 없는 Deployment HPA
    echo -e "${CYAN}[ TC 15 (ABN-032~033) — HPA 임계치 작동 ]${NC}"
    _delete_hpa "$ABN_HPA_STARVING"
    _safe_delete "Deployment" "$ABN_DEPLOY_NO_LIMIT"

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
