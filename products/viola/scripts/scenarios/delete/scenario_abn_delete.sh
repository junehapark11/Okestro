#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 90: 비정상 dataset TC 리소스 삭제
# =============================================================================
# AT/INT 매핑: report/tc_registry/viola/s_abn_auto_mat.tsv
# 삭제 단계 step_name 에는 해당 리소스 생성(create)과 동일 AT 를 넣어 TC 리포트와 맞춤.
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0
ABN_RESOURCE_NAMES_ONLY=1 source "$PROJECT_ROOT/scripts/scenarios/create/scenario_abn_create.sh"

S4_TEMPLATE_DIR="${S4_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s4}"

# =============================================================================
# ABN delete 공통 헬퍼 (scenario_common / vl_log_delete 활용)
# =============================================================================

# 일반 리소스 — 없으면 스킵(PASS), vl_log_delete_resource_step + missing_ok
_abn_delete_step() {
    local resource_type="$1" resource_name="$2" step_name="$3"
    local endpoint

    [[ -z "$resource_name" ]] && return 0
    endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
    if [[ -z "$endpoint" ]]; then
        ((step_count++))
        vl_log_step_begin "$step_name"
        record_failure "$step_name" "422" "지원하지 않는 리소스 타입: $resource_type"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "422" \
            "지원하지 않는 리소스 타입: $resource_type" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        vl_log_delete_step_fail "$step_name" "422" "지원하지 않는 리소스 타입: $resource_type"
        ((failure_count++))
        vl_log_phase_sep
        return 1
    fi
    viola_delete_step_tracked "$step_name" "$resource_type" "$resource_name" "$endpoint" "" "" "" "" "true"
}

# PVC/PV — delete_single_resource (대기·Bound/Terminating 재시도)
_abn_delete_pv_pvc_step() {
    local resource_type="$1" resource_name="$2" step_name="$3"

    [[ -z "$resource_name" ]] && return 0
    ((step_count++))
    vl_log_delete_delete_begin "$step_name"
    if delete_single_resource "$resource_type" "$resource_name" "$step_name"; then
        ((success_count++))
        vl_log_delete_delete_ok "$step_name" "$resource_type" "$resource_name"
    else
        ((failure_count++))
        vl_log_delete_delete_fail "$step_name" "$resource_type" "$resource_name"
    fi
    vl_log_phase_sep
}

# HPA — multi-cluster DELETE (scenario_4 패턴), 없으면 스킵(PASS)
_abn_delete_hpa_step() {
    local hpa_name="$1" step_name="$2"
    local check_resp check_code check_body body_json

    [[ -z "$hpa_name" ]] && return 0
    ((step_count++))
    vl_log_delete_delete_begin "$step_name"

    check_resp=$(api_get_with_status "/namespaces/$NAMESPACE/horizontalpodautoscalers/$hpa_name" "$step_name")
    parse_api_response "$check_resp"
    check_code="$API_PARSE_HTTP_CODE"
    check_body="$API_PARSE_RESPONSE_BODY"

    if ! _viola_api_response_ok "$check_code" "$check_body"; then
        echo -e "  ${YELLOW}⚠️  HPA '$hpa_name' 없음 (스킵)${NC}"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "404" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        vl_log_delete_step_pass "$step_name"
        ((success_count++))
        declare -f drop_ids_entry_for_resource >/dev/null 2>&1 && drop_ids_entry_for_resource "HorizontalPodAutoscaler" "$hpa_name"
        vl_log_phase_sep
        return 0
    fi

    if declare -f print_hpa_details_and_check >/dev/null 2>&1; then
        print_hpa_details_and_check "$check_body" >/dev/null || true
    fi

    export HPA_NAME="$hpa_name"
    export x_provider_id="$X_PROVIDER_ID"
    body_json=$(envsubst < "$S4_TEMPLATE_DIR/hpa_delete.json")

    if delete_multi_cluster_with_body \
        "/multi-cluster/horizontalpodautoscalers" "$body_json" "$step_name" "$hpa_name" "HPA"; then
        ((success_count++))
        vl_log_delete_delete_ok "$step_name" "HPA" "$hpa_name"
    else
        ((failure_count++))
        vl_log_delete_delete_fail "$step_name" "HPA" "$hpa_name"
    fi
    vl_log_phase_sep
}

_abn_delete_tc_header() {
    vl_log_phase_header "$1"
}

# =============================================================================
# 메인 시나리오
# =============================================================================

scenario_90_abnormal_dataset_delete() {
    local scenario_name="비정상 dataset TC - 리소스 삭제"
    start_scenario_common "$scenario_name" "scenario_abn_delete" "delete"

    if ! load_resource_ids abn; then
        finish_scenario_with_logging "$scenario_name" 0 0
        return 1
    fi
    if [[ -z "${ABN_RUN_SUFFIX:-}" ]]; then
        echo -e "${RED}❌ ids.env 에 ABN_RUN_SUFFIX 가 없습니다. ABN create 를 먼저 실행하세요.${NC}"
        echo ""
        finish_scenario_with_logging "$scenario_name" 0 0
        return 1
    fi
    abn_export_resource_names "$ABN_RUN_SUFFIX"

    viola_delete_tc_console_only_setup
    vl_log_delete_show_target "$scenario_name" "${RESOURCE_PREFIX_NAME:-abn-$ABN_RUN_SUFFIX}"

    echo -e "${CYAN}🗑️ 비정상 dataset TC 리소스 삭제 시작${NC}"
    echo ""
    echo "  삭제 대상 Namespace: $NAMESPACE"
    echo ""
    ui_divider thin
    echo ""

    # ── TC 1 (INT-VLA-ABN-001~003): readinessProbe httpGet 404
    _abn_delete_tc_header "[ TC 1 (INT-VLA-ABN-001~003) — readinessProbe httpGet 404 ]"
    _abn_delete_step "Pod"        "$ABN_POD_PROBE"         "[AT-VLA-ABN-009] Pod 삭제 (DELETE)"
    _abn_delete_step "Service"    "$ABN_SVC_PROBE"         "[AT-VLA-ABN-005] Service 삭제 (DELETE)"
    _abn_delete_step "Deployment" "$ABN_DEPLOY_PROBE_HTTP" "[AT-VLA-ABN-003] Deployment 삭제 (DELETE)"

    # ── TC 2 (INT-VLA-ABN-004~006): readinessProbe tcpSocket 연결 거부
    _abn_delete_tc_header "[ TC 2 (INT-VLA-ABN-004~006) — readinessProbe tcpSocket 연결 거부 ]"
    _abn_delete_step "Service"    "$ABN_SVC_PROBE_TCP"     "[AT-VLA-ABN-015] Service 삭제 (DELETE)"
    _abn_delete_step "Deployment" "$ABN_DEPLOY_PROBE_TCP"  "[AT-VLA-ABN-013] Deployment 삭제 (DELETE)"

    # ── TC 3 (INT-VLA-ABN-007~008): readinessProbe exec 파일 없음
    _abn_delete_tc_header "[ TC 3 (INT-VLA-ABN-007~008) — readinessProbe exec 파일 없음 ]"
    _abn_delete_step "Service"    "$ABN_SVC_PROBE_EXEC"    "[AT-VLA-ABN-021] Service 삭제 (DELETE)"
    _abn_delete_step "Deployment" "$ABN_DEPLOY_PROBE_EXEC" "[AT-VLA-ABN-024] Deployment 삭제 (DELETE)"

    # ── TC 4 (INT-VLA-ABN-009~010): readinessProbe exec 권한 오류
    _abn_delete_tc_header "[ TC 4 (INT-VLA-ABN-009~010) — readinessProbe exec 권한 오류 ]"
    _abn_delete_step "Service"    "$ABN_SVC_PROBE_EXEC2"   "[AT-VLA-ABN-029] Service 삭제 (DELETE)"
    _abn_delete_step "Deployment" "$ABN_DEPLOY_PROBE_EXEC2" "[AT-VLA-ABN-032] Deployment 삭제 (DELETE)"

    # ── TC 5 (INT-VLA-ABN-011~012): readinessProbe 외부 IP timeout
    _abn_delete_tc_header "[ TC 5 (INT-VLA-ABN-011~012) — readinessProbe 외부 IP timeout ]"
    _abn_delete_step "Service"    "$ABN_SVC_PROBE_HOST"    "[AT-VLA-ABN-037] Service 삭제 (DELETE)"
    _abn_delete_step "Deployment" "$ABN_DEPLOY_PROBE_HOST" "[AT-VLA-ABN-040] Deployment 삭제 (DELETE)"

    # ── TC 6 (INT-VLA-ABN-013~014): 존재하지 않는 StorageClass 참조
    _abn_delete_tc_header "[ TC 6 (INT-VLA-ABN-013~014) — 존재하지 않는 StorageClass ]"
    _abn_delete_step "Pod" "$ABN_POD_PVC_MOUNT" "[AT-VLA-ABN-051] Pod 삭제 (DELETE)"
    _abn_delete_pv_pvc_step "PVC" "$ABN_PVC_INVALID_SC" "[AT-VLA-ABN-047] PVC 삭제 (DELETE)"

    # ── TC 7 (INT-VLA-ABN-015~016): 파드/서비스 label mismatch
    _abn_delete_tc_header "[ TC 7 (INT-VLA-ABN-015~016) — label mismatch ]"
    _abn_delete_step "Pod"     "$ABN_POD_MISMATCH" "[AT-VLA-ABN-054] Pod 삭제 (DELETE)"
    _abn_delete_step "Service" "$ABN_SVC_MISMATCH" "[AT-VLA-ABN-057] Service 삭제 (DELETE)"

    # ── TC 8 (INT-VLA-ABN-017~018): 사이드카 컨테이너 이미지 오류
    _abn_delete_tc_header "[ TC 8 (INT-VLA-ABN-017~018) — 사이드카 이미지 오류 ]"
    _abn_delete_step "Pod"     "$ABN_POD_SIDECAR" "[AT-VLA-ABN-064] Pod 삭제 (DELETE)"
    _abn_delete_step "Service" "$ABN_SVC_SIDECAR" "[AT-VLA-ABN-060] Service 삭제 (DELETE)"

    # ── TC 9 (INT-VLA-ABN-019): 노드 물리 자원 초과
    _abn_delete_tc_header "[ TC 9 (INT-VLA-ABN-019) — 노드 자원 초과 ]"
    _abn_delete_step "Pod" "$ABN_POD_OVERLOAD" "[AT-VLA-ABN-069] Pod 삭제 (DELETE)"

    # ── TC 10 (INT-VLA-ABN-020): ReadOnly 볼륨 쓰기 시도
    _abn_delete_tc_header "[ TC 10 (INT-VLA-ABN-020) — ReadOnly 볼륨 쓰기 ]"
    _abn_delete_step "Pod" "$ABN_POD_READONLY" "[AT-VLA-ABN-073] Pod 삭제 (DELETE)"

    # ── TC 11 (INT-VLA-ABN-021~024): 존재하지 않는 ConfigMap/Secret 참조
    _abn_delete_tc_header "[ TC 11 (INT-VLA-ABN-021~024) — 존재하지 않는 ConfigMap/Secret ]"
    _abn_delete_step "Pod"       "$ABN_POD_MISSING_CM"     "[AT-VLA-ABN-078] Pod 삭제 (DELETE)"
    _abn_delete_step "Pod"       "$ABN_POD_MISSING_SECRET" "[AT-VLA-ABN-085] Pod 삭제 (DELETE)"
    _abn_delete_step "ConfigMap" "$ABN_CONFIGMAP_FIX"      "[AT-VLA-ABN-081] ConfigMap 삭제 (DELETE)"
    _abn_delete_step "Secret"    "$ABN_SECRET_FIX"         "[AT-VLA-ABN-088] Secret 삭제 (DELETE)"

    # ── TC 12 (INT-VLA-ABN-025~027): 이미 Bound된 PV 재사용 요청
    _abn_delete_tc_header "[ TC 12 (INT-VLA-ABN-025~027) — Bound PV 재사용 ]"
    _abn_delete_pv_pvc_step "PVC" "$ABN_PVC_SECOND" "[AT-VLA-ABN-099] PVC 삭제 (DELETE)"
    _abn_delete_pv_pvc_step "PVC" "$ABN_PVC_FIRST"  "[AT-VLA-ABN-095] PVC 삭제 (DELETE)"
    _abn_delete_pv_pvc_step "PV"  "$ABN_PV_BOUND"   "[AT-VLA-ABN-091] PV 삭제 (DELETE)"

    # ── TC 13 (INT-VLA-ABN-028~029): AccessMode 불일치 (RWO vs RWX)
    _abn_delete_tc_header "[ TC 13 (INT-VLA-ABN-028~029) — AccessMode 불일치 ]"
    _abn_delete_pv_pvc_step "PVC" "$ABN_PVC_RWX" "[AT-VLA-ABN-106] PVC 삭제 (DELETE)"
    _abn_delete_pv_pvc_step "PV"  "$ABN_PV_RWO"  "[AT-VLA-ABN-102] PV 삭제 (DELETE)"

    # ── TC 14 (INT-VLA-ABN-030~031): PV/PVC 용량 불일치
    _abn_delete_tc_header "[ TC 14 (INT-VLA-ABN-030~031) — PV/PVC 용량 불일치 ]"
    _abn_delete_pv_pvc_step "PVC" "$ABN_PVC_LARGE" "[AT-VLA-ABN-113] PVC 삭제 (DELETE)"
    _abn_delete_pv_pvc_step "PV"  "$ABN_PV_SMALL"  "[AT-VLA-ABN-109] PV 삭제 (DELETE)"

    # ── TC 15 (INT-VLA-ABN-032~033): resource limit 없는 Deployment HPA
    _abn_delete_tc_header "[ TC 15 (INT-VLA-ABN-032~033) — HPA 임계치 작동 ]"
    _abn_delete_hpa_step "$ABN_HPA_STARVING" "[AT-VLA-ABN-116] HPA 삭제 (DELETE)"
    _abn_delete_step "Deployment" "$ABN_DEPLOY_NO_LIMIT" "[AT-VLA-ABN-119] Deployment 삭제 (DELETE)"

    local duration _success
    duration=$(end_scenario_timer "$scenario_name")
    print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count"

    _success=0
    [[ $failure_count -eq 0 ]] && _success=1

    unset TC_REPORT_CONSOLE_ONLY
    finish_scenario_with_logging "$scenario_name" "$_success" 1
}
