#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 공통 (헤더, 더미, 실패 수집)
# - 호출 전에 SCRIPT_DIR, PROJECT_ROOT 가 설정되어 있어야 함.
# =============================================================================

# lib 경로 고정 (vl_http.sh에서 http_request, token.sh 사용 전 필수) — 소문자 lib로 통일
[[ -z "${LIB_ROOT:-}" && -n "${PROJECT_ROOT:-}" ]] && _SC_REPO="$(cd "${PROJECT_ROOT}/../.." 2>/dev/null && pwd)" && [[ -n "$_SC_REPO" ]] && export LIB_ROOT="${_SC_REPO}/lib" && unset _SC_REPO

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/vl_http.sh"
source "$PROJECT_ROOT/scripts/common/timing.sh"
source "$PROJECT_ROOT/scripts/common/resource_ids.sh"
[[ -n "${LIB_ROOT:-}" && -f "${LIB_ROOT}/logger.sh" ]] && source "${LIB_ROOT}/logger.sh"

# TC 리포트: 레포 루트 report/ + Viola AT 맵/훅 (모든 시나리오에서 record_step_result → 리포트 연동)
if [[ -n "${LIB_ROOT:-}" && -f "$(dirname "$LIB_ROOT")/report/tc_report.sh" ]]; then
    # shellcheck source=/dev/null
    source "$(dirname "$LIB_ROOT")/report/tc_report.sh"
fi
# shellcheck source=/dev/null
source "$(cd "${PROJECT_ROOT}/../.." 2>/dev/null && pwd)/report/product-script/viola/viola_tc_id_map.sh"
# shellcheck source=/dev/null
source "$(cd "${PROJECT_ROOT}/../.." 2>/dev/null && pwd)/report/product-script/viola/viola_tc_report_hooks.sh"

record_step_result() {
    viola_tc_record_step_result_tc_report "$@"
}

# 실패 정보 수집 (create/delete 공통, 중복 실패 방지) — 메시지 정제는 vl_http.sh 공통 함수 사용
record_failure() {
    local step_name="$1"
    local http_code="$2"
    local raw_message="$3"
    local display_msg
    display_msg=$(viola_normalize_failure_message "$raw_message")

    for existing_step in "${failed_steps[@]:-}"; do
        if [[ "$existing_step" == "$step_name" ]]; then
            return 0
        fi
    done

    failed_steps+=("$step_name")
    failed_http_codes+=("$http_code")
    failed_messages+=("$display_msg")
}

# =============================================================================
# 시나리오 시작 공통 (카운터·배열·로깅·타이머) — Create/Delete 공통
# - 호출 후 step_count, success_count, failure_count, failed_steps, failed_http_codes, failed_messages 가 전역으로 설정됨.
# - scenario_name: 시나리오 표시 이름
# - log_suffix: 로그 파일명 접미 (예: scenario_1_create, scenario_1_delete)
# - scenario_type: "create" | "delete" (로그 디렉터리·시작 메시지 구분)
# =============================================================================
start_scenario_common() {
    local scenario_name="$1"
    local log_suffix="$2"
    local scenario_type="$3"

    step_count=0
    success_count=0
    failure_count=0
    failed_steps=()
    failed_http_codes=()
    failed_messages=()

    local log_dir_var="LOG_CREATE_DIR"
    [[ "$scenario_type" == "delete" ]] && log_dir_var="LOG_DELETE_DIR"
    local log_dir="${!log_dir_var}"
    [[ -z "$log_dir" ]] && log_dir="${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/$([[ "$scenario_type" == "delete" ]] && echo "delete" || echo "create")"
    local log_file
    if [[ "$log_dir" = /* ]]; then
        log_file="${log_dir}/${log_suffix}_${TIMESTAMP}.log"
    else
        log_file="${PROJECT_ROOT}/${log_dir}/${log_suffix}_${TIMESTAMP}.log"
    fi
    init_logging "$log_file" "$scenario_name"

    if [[ "$scenario_type" == "create" ]]; then
        echo -e "${BLUE}🚀 $scenario_name 시작${NC}"
    else
        echo -e "${BLUE}🗑️ $scenario_name 시작${NC}"
    fi
    start_scenario_timer "$scenario_name"
}

# =============================================================================
# Create 시나리오용 리소스 ID 초기화·접두사 생성·저장
# - 호출 후 resource_prefix 가 전역으로 설정됨.
# - scenario_name: 시나리오 표시 이름 (ids.env 에 저장)
# - resource_prefix_prefix: 리소스 접두사 앞부분 (예: bqa-s1 → bqa-s1-250305143012)
# =============================================================================
start_create_scenario_resources() {
    local scenario_name="$1"
    local resource_prefix_prefix="$2"

    init_resource_ids
    local timestamp
    timestamp=$(date +%y%m%d%H%M%S)
    resource_prefix="${resource_prefix_prefix}-${timestamp}"

    save_resource_id "SCENARIO_NAME" "$scenario_name"
    save_resource_id "RESOURCE_PREFIX" "$resource_prefix"
    echo "" >> "$PROJECT_ROOT/config/ids/ids.env"
    ui_divider double
    echo ""
}

# =============================================================================
# Delete: 리소스 타입 → API 엔드포인트 (공통)
# - NAMESPACE 는 호출 전에 설정되어 있어야 함.
# - 지원하지 않는 타입은 빈 문자열 출력 후 return 1.
# =============================================================================
get_delete_endpoint() {
    local resource_type="$1"
    local resource_name="$2"
    case "$resource_type" in
        ConfigMap) echo "/namespaces/$NAMESPACE/configmaps/$resource_name" ;;
        Secret) echo "/namespaces/$NAMESPACE/secrets/$resource_name" ;;
        PVC) echo "/namespaces/$NAMESPACE/persistentvolumeclaims/$resource_name" ;;
        PV) echo "/persistentvolumes/$resource_name" ;;
        ServiceAccount) echo "/namespaces/$NAMESPACE/serviceaccounts/$resource_name" ;;
        Role) echo "/namespaces/$NAMESPACE/roles/$resource_name" ;;
        RoleBinding) echo "/namespaces/$NAMESPACE/rolebindings/$resource_name" ;;
        ResourceQuota) echo "/namespaces/$NAMESPACE/resourcequotas/$resource_name" ;;
        Deployment) echo "/namespaces/$NAMESPACE/deployments/$resource_name" ;;
        ClusterRole) echo "/clusterroles/$resource_name" ;;
        ClusterRoleBinding) echo "/clusterrolebindings/$resource_name" ;;
        CronJob) echo "/namespaces/$NAMESPACE/cronjobs/$resource_name" ;;
        Job) echo "/namespaces/$NAMESPACE/jobs/$resource_name" ;;
        DaemonSet) echo "/namespaces/$NAMESPACE/daemonsets/$resource_name" ;;
        StatefulSet) echo "/namespaces/$NAMESPACE/statefulsets/$resource_name" ;;
        Ingress) echo "/namespaces/$NAMESPACE/ingresses/$resource_name" ;;
        Service) echo "/namespaces/$NAMESPACE/services/$resource_name" ;;
        CriticalPoint) echo "/namespaces/$NAMESPACE/criticalpoints/$resource_name" ;;
        NetworkPolicy*) echo "/namespaces/$NAMESPACE/networkpolicies/$resource_name" ;;
        Gateway) echo "/namespaces/$NAMESPACE/gateways/$resource_name" ;;
        VirtualService) echo "/namespaces/$NAMESPACE/virtualservices/$resource_name" ;;
        DestinationRule) echo "/namespaces/$NAMESPACE/destinationrules/$resource_name" ;;
        Pod) echo "/namespaces/$NAMESPACE/pods/$resource_name" ;;
        Namespace) echo "/namespaces/$resource_name" ;;
        *) return 1 ;;
    esac
    return 0
}

# =============================================================================
# Delete: 단일 리소스 삭제 (엔드포인트 조회 → sleep 옵션 → DELETE → record)
# - PVC/PV 삭제 전 대기 및 실패 시 1회 재시도 포함.
# =============================================================================
delete_single_resource() {
    local resource_type="$1"
    local resource_name="$2"
    local step_name="${3:-$resource_type 삭제}"

    if [[ -z "$resource_name" ]]; then
        echo -e "${RED}❌ $resource_type 이름이 지정되지 않았습니다.${NC}"
        return 1
    fi

    local api_endpoint
    api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
    if [[ -z "$api_endpoint" ]]; then
        echo -e "${RED}❌ 지원하지 않는 리소스 타입: $resource_type${NC}"
        return 1
    fi

    [[ "${VL_LOG_ENABLED:-}" != "1" ]] && echo -e "${YELLOW}🗑️ $step_name: $resource_name${NC}"
    start_step_timer_once "$step_name"

    if [[ "$resource_type" == "PVC" ]]; then
        echo "  >> PVC 삭제 전 30초 대기..."
        sleep 30
    elif [[ "$resource_type" == "PV" ]]; then
        echo "  >> PV 삭제 전 30초 대기..."
        sleep 30
    fi

    local timestamp_step
    timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    export VL_CLEANUP_TREAT_NOT_FOUND_AS_OK=1
    if call_api_delete_with_parsing "$api_endpoint" "$step_name" "$resource_name"; then
        unset VL_CLEANUP_TREAT_NOT_FOUND_AS_OK
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-200}" "" "$timestamp_step"
        return 0
    fi
    unset VL_CLEANUP_TREAT_NOT_FOUND_AS_OK

    local delete_http_code="$LAST_FAILURE_HTTP_CODE"
    local delete_message="$LAST_FAILURE_MESSAGE"

    # PV/PVC: Bound 또는 Terminating 시 1회 재시도
    if [[ "$resource_type" == "PV" || "$resource_type" == "PVC" ]]; then
        if [[ "$resource_type" == "PV" && "$delete_message" == *"Bound"* ]] || \
           [[ "$resource_type" == "PVC" && ("$delete_message" == *"Terminating"* || "$delete_message" == *"in use"*) ]]; then
            echo "  >> 15초 대기 후 재시도..."
            sleep 15
            if call_api_delete_with_parsing "$api_endpoint" "$step_name" "$resource_name"; then
                record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-200}" "" "$timestamp_step"
                return 0
            fi
            delete_http_code="$LAST_FAILURE_HTTP_CODE"
            delete_message="$LAST_FAILURE_MESSAGE"
        fi
    fi

    # 클러스터에 없음(HTTP 400 + Resource not found 등) — cleanup/delete 에서는 성공으로 간주
    if [[ "$delete_message" == *"Resource not found"* ]]; then
        [[ "${VL_LOG_ENABLED:-}" == "1" ]] && echo -e "  ${YELLOW}⏭️ 이미 삭제됨: ${resource_type} (${resource_name})${NC}"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${delete_http_code:-404}" "" "$timestamp_step"
        return 0
    fi

    record_failure "$step_name" "$delete_http_code" "$delete_message"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$delete_http_code" "$delete_message" "$timestamp_step"
    return 1
}

# =============================================================================
# Delete: multi-cluster / management API (JSON body DELETE)
# - HPA, VPA, Backup 등 /multi-cluster/*, /management/* 엔드포인트 공통 처리
# - 성공 HTTP: 200, 201, 202, 204
# =============================================================================
delete_multi_cluster_with_body() {
    local endpoint="$1"
    local body_json="$2"
    local step_name="$3"
    local resource_name="$4"
    local resource_label="${5:-리소스}"

    if [[ -z "$resource_name" ]]; then
        echo "❌ ${resource_label} 이름이 지정되지 않았습니다."
        export LAST_FAILURE_HTTP_CODE="422"
        export LAST_FAILURE_MESSAGE="${resource_label} 이름이 지정되지 않음"
        return 1
    fi

    start_step_timer_once "$step_name"
    local api_response
    api_response=$(api_delete_with_status "$endpoint" "$step_name" "$body_json")
    parse_api_response "$api_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"

    export LAST_HTTP_CODE="$http_code"
    if [[ "$http_code" =~ ^(200|201|202|204)$ ]]; then
        print_api_success "🗑️ DELETE 결과:" "$http_code" "$response_body" "🗑️ DELETE 성공: HTTP $http_code, ${resource_name} 삭제 완료"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        return 0
    fi

    handle_api_failure "$http_code" "$response_body" "DELETE" "$step_name"
    record_failure "$step_name" "$http_code" "${LAST_FAILURE_MESSAGE:-$response_body}"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "${LAST_FAILURE_MESSAGE:-$response_body}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    return 1
}

# =============================================================================
# 결과 요약 출력 (Create/Delete 공통)
# - failed_steps, failed_http_codes, failed_messages 는 호출 전에 채워져 있어야 함.
# =============================================================================

# 시나리오 결과 요약 출력: 소요시간 계산 + "총 단계/성공/실패/소요시간" + 실패 시 상세 목록 (단순 포맷)
print_scenario_result() {
    local scenario_name="$1"
    local duration="$2"
    local step_count="$3"
    local success_count="$4"
    local failure_count="$5"

    local duration_int=${duration%.*}
    [[ -z "$duration_int" ]] && duration_int=0
    local minutes=$((duration_int / 60))
    local seconds=$((duration_int % 60))
    local time_display=""
    if [[ $minutes -gt 0 ]]; then
        time_display="${minutes}분 ${seconds}초"
    else
        time_display="${seconds}초"
    fi

    echo ""
    ui_divider double
    echo -e "${BLUE}📊 $scenario_name 결과:${NC}"
    echo "   - 총 단계: $step_count"
    echo "   - 성공: $success_count"
    echo "   - 실패: $failure_count"
    echo "   - 소요시간: $time_display"

    if [[ "${failure_count:-0}" -gt 0 ]]; then
        echo ""
        echo -e "${RED}❌ 실패한 단계 상세 정보:${NC}"
        if [[ "${VL_LOG_ENABLED:-}" == "1" ]] && declare -f vl_log_print_scenario_failed_details &>/dev/null; then
            vl_log_print_scenario_failed_details
        else
            for i in "${!failed_steps[@]}"; do
                local step_name="${failed_steps[$i]}"
                local http_code="${failed_http_codes[$i]}"
                local message="${failed_messages[$i]}"
                if [[ -n "$message" && "$message" != "null" ]]; then
                    echo "   - $step_name: HTTP $http_code - $message"
                else
                    echo "   - $step_name: HTTP $http_code"
                fi
            done
        fi
    fi
    echo ""
}

# 시나리오 종료: 실패/완료 메시지, (Delete 시) ids.env 삭제, end_logging, return 0/1
# success: 0=실패, 비0=성공
# ids_env_remove: 비0이면 성공 시 ids.env 파일 삭제 (Delete 전용)
finish_scenario_with_logging() {
    local scenario_name="$1"
    local success="$2"
    local ids_env_remove="${3:-0}"

    if [[ "$success" -eq 0 ]]; then
        echo -e "${RED}❌ $scenario_name 실패${NC}"
        echo ""
        echo -e "${YELLOW}💡 viola UI 화면에서 다시 확인해주세요${NC}"
        echo ""
        ui_divider double
        end_logging
        return 1
    fi

    echo -e "${GREEN}✅ $scenario_name 완료${NC}"
    echo ""

    if [[ "$ids_env_remove" -ne 0 ]]; then
        local ids_env_file="$PROJECT_ROOT/config/ids/ids.env"
        if [[ -f "$ids_env_file" ]]; then
            echo -e "${BLUE}🗑️ 리소스 ID 파일 삭제: $ids_env_file${NC}"
            rm -f "$ids_env_file"
            if [[ $? -eq 0 ]]; then
                echo -e "${GREEN}✅ 리소스 ID 파일 삭제 완료${NC}"
            else
                echo -e "${YELLOW}⚠️ 리소스 ID 파일 삭제 실패${NC}"
            fi
        else
            echo -e "${YELLOW}⚠️ 리소스 ID 파일이 존재하지 않음: $ids_env_file${NC}"
        fi
        echo ""
    fi

    ui_divider double
    end_logging
    return 0
}

# =============================================================================
# StorageClass / PVC 공통 (scen9·scen11·all delete)
# =============================================================================

storageclass_fetch_pvcs() {
    local storage_class_name="$1"
    local step_label="${2:-StorageClass PVC 목록 조회}"
    api_get_with_status "/storage-class/$storage_class_name/pvc" "$step_label"
}

storage_pvc_prefix_for_catalog_statefulset() {
    local sts_name="${1:-${CATALOG_STATEFULSET_NAME:-}}"
    [[ -z "$sts_name" ]] && return 1
    echo "data-${sts_name}-"
}

storage_pvc_prefix_for_mariadb_sts() {
    local sts_name="${1:-}"
    [[ -z "$sts_name" && -n "${RESOURCE_PREFIX_NAME:-}" ]] && sts_name="${RESOURCE_PREFIX_NAME}-mariadb"
    [[ -z "$sts_name" ]] && return 1
    echo "mariadb-data-${sts_name}-"
}

storage_pvc_is_owned() {
    local pvc_name="$1"
    local prefix="${2:-}"
    local exact="${3:-}"
    local contains="${4:-}"

    [[ -z "$pvc_name" || "$pvc_name" == "null" ]] && return 1
    [[ -n "$exact" && "$pvc_name" == "$exact" ]] && return 0
    [[ -n "$prefix" && "$pvc_name" == "$prefix"* ]] && return 0
    [[ -n "$contains" && "$pvc_name" == *"$contains"* ]] && return 0
    return 1
}

storage_pvc_is_owned_from_ids() {
    local pvc_name="$1"
    local scenario="${2:-s9}"

    if storage_pvc_is_owned "$pvc_name" "" "${PVC_NAME:-}" ""; then
        return 0
    fi
    if [[ -n "${RESOURCE_PREFIX_NAME:-}" ]] && storage_pvc_is_owned "$pvc_name" "" "" "$RESOURCE_PREFIX_NAME"; then
        return 0
    fi

    case "$scenario" in
        s9)
            local _pfx
            _pfx=$(storage_pvc_prefix_for_catalog_statefulset "${CATALOG_STATEFULSET_NAME:-}") || true
            if [[ -n "$_pfx" ]] && storage_pvc_is_owned "$pvc_name" "$_pfx" ""; then
                return 0
            fi
            if storage_pvc_is_owned "$pvc_name" "" "" "-s9-"; then
                return 0
            fi
            if storage_pvc_is_owned "$pvc_name" "" "" "bqa-s9"; then
                return 0
            fi
            ;;
        s11)
            local _pfx11
            _pfx11=$(storage_pvc_prefix_for_mariadb_sts "${STATEFULSET_NAME:-}") || true
            [[ -n "$_pfx11" ]] && storage_pvc_is_owned "$pvc_name" "$_pfx11" "" && return 0
            ;;
    esac
    return 1
}

storageclass_is_owned_by_resource_prefix() {
    local sc_name="$1"
    [[ -z "$sc_name" || "$sc_name" == "null" ]] && return 1
    [[ -n "${RESOURCE_PREFIX_NAME:-}" && "$sc_name" == *"${RESOURCE_PREFIX_NAME}"* ]] && return 0
    [[ "$sc_name" == *"-s9-"* || "$sc_name" == bqa-s9* ]] && return 0
    return 1
}

storage_pvc_should_delete_bound_pv() {
    local scenario="${1:-s9}"
    [[ "$scenario" == "s9" ]]
}

storage_wait_pvc_released_from_storageclass() {
    local storage_class_name="$1"
    local pvc_name="$2"
    local max_retry="${3:-5}"
    local wait_sec="${4:-30}"
    local attempt=0
    local last_status=""

    while (( attempt < max_retry )); do
        echo "  ⏰ PVC 상태 확인 대기: ${wait_sec}초 (재시도 $((attempt+1))/${max_retry})"
        sleep "$wait_sec"
        local chk_resp chk_body
        chk_resp=$(storageclass_fetch_pvcs "$storage_class_name" "PVC 상태 확인")
        parse_api_response "$chk_resp"
        chk_body="$API_PARSE_RESPONSE_BODY"
        last_status=$(echo "$chk_body" | jq -r --arg n "$pvc_name" '.data[]? | select(.name==$n) | .status // empty' 2>/dev/null)
        if [[ -z "$last_status" || "$last_status" == "null" || "$last_status" != "Bound" ]]; then
            return 0
        fi
        ((attempt++))
    done
    echo "  ⚠️ PVC가 Bound 상태를 유지합니다(status=$last_status). PV 상태 확인 후, 수동 삭제 시도해주세요."
    return 1
}
