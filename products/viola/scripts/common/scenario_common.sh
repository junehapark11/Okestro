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
    skip_count=0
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
    SCENARIO_STARTED_AT="$(date '+%Y-%m-%d %H:%M:%S')"
    start_scenario_timer "$scenario_name"
}

# =============================================================================
# Create 시나리오용 리소스 ID 초기화·접두사 생성·저장
# - 호출 후 resource_prefix 가 전역으로 설정됨.
# - scenario_name: 시나리오 표시 이름 (sN_id.env 에 저장)
# - resource_prefix_prefix: 리소스 접두사 앞부분 (예: bqa-s1 → bqa-s1-250305143012)
# - scenario_number: 선택. 없으면 VIOLA_IDS_SCENARIO 또는 prefix 의 sN 에서 추론
# =============================================================================
start_create_scenario_resources() {
    local scenario_name="$1"
    local resource_prefix_prefix="$2"
    local scenario_number="${3:-${VIOLA_IDS_SCENARIO:-}}"

    if [[ -z "$scenario_number" && "$resource_prefix_prefix" =~ [Ss]([0-9]+)$ ]]; then
        scenario_number="${BASH_REMATCH[1]}"
    fi
    [[ -n "$scenario_number" ]] && viola_ids_use_scenario "$scenario_number"

    init_resource_ids
    local timestamp
    timestamp=$(date +%y%m%d%H%M%S)
    resource_prefix="${resource_prefix_prefix}-${timestamp}"

    save_resource_id "SCENARIO_NAME" "$scenario_name"
    save_resource_id "RESOURCE_PREFIX" "$resource_prefix"
    echo "" >> "$(viola_ids_file)"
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
        HorizontalPodAutoscaler) echo "/namespaces/$NAMESPACE/horizontalpodautoscalers/$resource_name" ;;
        VerticalPodAutoscaler) echo "/namespaces/$NAMESPACE/verticalpodautoscalers/$resource_name" ;;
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
    local quiet="${VL_DELETE_QUIET:-}"

    if [[ -z "$resource_name" ]]; then
        [[ "$quiet" != "1" ]] && echo -e "${RED}❌ $resource_type 이름이 지정되지 않았습니다.${NC}"
        return 1
    fi

    local api_endpoint
    api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
    if [[ -z "$api_endpoint" ]]; then
        [[ "$quiet" != "1" ]] && echo -e "${RED}❌ 지원하지 않는 리소스 타입: $resource_type${NC}"
        return 1
    fi

    if [[ "$quiet" != "1" ]]; then
        [[ "${VL_LOG_ENABLED:-}" != "1" ]] && echo -e "${YELLOW}🗑️ $step_name: $resource_name${NC}"
    else
        # 📋 step 헤더 생략 (호출측 테이블 출력용)
        export VL_LOG_STEP_OPEN_DONE="1"
    fi
    start_step_timer_once "$step_name"

    if [[ "$resource_type" == "PVC" ]]; then
        if [[ "$quiet" != "1" ]]; then
            if declare -f vl_log_wait >/dev/null 2>&1; then
                vl_log_wait "PVC 삭제 대기 중... (30초)"
            else
                echo "  >> PVC 삭제 전 30초 대기..."
            fi
        fi
        sleep 30
        [[ "$quiet" != "1" ]] && echo ""
    elif [[ "$resource_type" == "PV" ]]; then
        if [[ "$quiet" != "1" ]]; then
            if declare -f vl_log_wait >/dev/null 2>&1; then
                vl_log_wait "PV 삭제 대기 중... (30초)"
            else
                echo "  >> PV 삭제 전 30초 대기..."
            fi
        fi
        sleep 30
        [[ "$quiet" != "1" ]] && echo ""
    fi

    local timestamp_step
    timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local _prev_api_quiet="${VL_API_PRINT_QUIET:-}"
    [[ "$quiet" == "1" ]] && export VL_API_PRINT_QUIET="1"
    export VL_CLEANUP_TREAT_NOT_FOUND_AS_OK=1
    if call_api_delete_with_parsing "$api_endpoint" "$step_name" "$resource_name"; then
        unset VL_CLEANUP_TREAT_NOT_FOUND_AS_OK
        [[ "$quiet" == "1" ]] && { [[ -n "$_prev_api_quiet" ]] && export VL_API_PRINT_QUIET="$_prev_api_quiet" || unset VL_API_PRINT_QUIET; }
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-200}" "" "$timestamp_step"
        declare -f drop_ids_entry_for_resource >/dev/null 2>&1 && drop_ids_entry_for_resource "$resource_type" "$resource_name"
        return 0
    fi
    unset VL_CLEANUP_TREAT_NOT_FOUND_AS_OK

    local delete_http_code="$LAST_FAILURE_HTTP_CODE"
    local delete_message="$LAST_FAILURE_MESSAGE"

    # PV/PVC: Bound 또는 Terminating 시 1회 재시도
    if [[ "$resource_type" == "PV" || "$resource_type" == "PVC" ]]; then
        if [[ "$resource_type" == "PV" && "$delete_message" == *"Bound"* ]] || \
           [[ "$resource_type" == "PVC" && ("$delete_message" == *"Terminating"* || "$delete_message" == *"in use"*) ]]; then
            [[ "$quiet" != "1" ]] && {
                if declare -f vl_log_wait >/dev/null 2>&1; then
                    vl_log_wait "15초 대기 후 재시도..."
                    echo ""
                else
                    echo "  >> 15초 대기 후 재시도..."
                fi
            }
            [[ "$quiet" == "1" ]] && echo "     ⏳ 15초 대기 후 재시도..."
            sleep 15
            if call_api_delete_with_parsing "$api_endpoint" "$step_name" "$resource_name"; then
                [[ "$quiet" == "1" ]] && { [[ -n "$_prev_api_quiet" ]] && export VL_API_PRINT_QUIET="$_prev_api_quiet" || unset VL_API_PRINT_QUIET; }
                record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-200}" "" "$timestamp_step"
                declare -f drop_ids_entry_for_resource >/dev/null 2>&1 && drop_ids_entry_for_resource "$resource_type" "$resource_name"
                return 0
            fi
            delete_http_code="$LAST_FAILURE_HTTP_CODE"
            delete_message="$LAST_FAILURE_MESSAGE"
        fi
    fi

    [[ "$quiet" == "1" ]] && { [[ -n "$_prev_api_quiet" ]] && export VL_API_PRINT_QUIET="$_prev_api_quiet" || unset VL_API_PRINT_QUIET; }

    # 클러스터에 없음(HTTP 400 + Resource not found 등) — cleanup/delete 에서는 성공으로 간주
    if [[ "$delete_message" == *"Resource not found"* ]]; then
        [[ "$quiet" != "1" && "${VL_LOG_ENABLED:-}" == "1" ]] && echo -e "  ${YELLOW}⏭️ 이미 삭제됨: ${resource_type} (${resource_name})${NC}"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${delete_http_code:-404}" "" "$timestamp_step"
        declare -f drop_ids_entry_for_resource >/dev/null 2>&1 && drop_ids_entry_for_resource "$resource_type" "$resource_name"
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
    [[ -n "$resource_name" ]] && export VL_API_RESOURCE_NAME="$resource_name"
    if [[ "$http_code" =~ ^(200|201|202|204)$ ]]; then
        print_api_success "🗑️ DELETE 결과:" "$http_code" "$response_body" "🗑️ DELETE 성공: HTTP $http_code, ${resource_name} 삭제 완료"
        unset VL_API_RESOURCE_NAME
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        declare -f drop_ids_entry_for_resource >/dev/null 2>&1 && drop_ids_entry_for_resource "$resource_label" "$resource_name"
        return 0
    fi

    handle_api_failure "$http_code" "$response_body" "DELETE" "$step_name"
    unset VL_API_RESOURCE_NAME
    record_failure "$step_name" "$http_code" "${LAST_FAILURE_MESSAGE:-$response_body}"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "${LAST_FAILURE_MESSAGE:-$response_body}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    return 1
}

# =============================================================================
# 결과 요약 출력 (Create/Delete 공통)
# - failed_steps, failed_http_codes, failed_messages 는 호출 전에 채워져 있어야 함.
# =============================================================================

# 시나리오 결과 요약 출력 (Contrabass cb_step_emit_summary 와 동일 레이아웃)
print_scenario_result() {
    local scenario_name="$1"
    local duration="$2"
    local step_count="$3"
    local success_count="$4"
    local failure_count="$5"
    local skip_disp="${6-}"
    [[ -z "$skip_disp" ]] && skip_disp="${skip_count:-0}"

    local duration_int=${duration%.*}
    [[ -z "$duration_int" || ! "$duration_int" =~ ^[0-9]+$ ]] && duration_int=0
    local hours=$((duration_int / 3600))
    local minutes=$(((duration_int % 3600) / 60))
    local seconds=$((duration_int % 60))
    local started_at="${SCENARIO_STARTED_AT:-$(date '+%Y-%m-%d %H:%M:%S')}"

    local -i _kw=0
    local _lab
    for _lab in "Scenario" "Started at" "Duration"; do
        [[ ${#_lab} -gt _kw ]] && _kw=${#_lab}
    done

    # 요약 블록 안에 TC 경로를 넣기 위해 먼저 저장(조용히). 이후 finish 호출은 no-op.
    if declare -F viola_tc_report_finish >/dev/null 2>&1; then
        VIOLA_TC_REPORT_QUIET=1 viola_tc_report_finish
    fi

    echo ""
    ui_divider thick
    echo "📊 VIOLA 자동화 테스트 결과"
    ui_divider thick
    echo ""
    echo "📋 테스트 정보"
    : "${BLUE:=}" "${NC:=}"
    printf '   %-*s : %b%s%b\n' "$_kw" "Scenario" "$BLUE" "$scenario_name" "$NC"
    printf '   %-*s : %s\n' "$_kw" "Started at" "$started_at"
    printf '   %-*s : %02d:%02d:%02d\n' "$_kw" "Duration" "$hours" "$minutes" "$seconds"
    echo ""
    echo "📈 실행 결과"
    : "${GREEN:=}" "${RED:=}" "${YELLOW:=}" "${NC:=}"
    echo -e "   Total ${step_count:-0}  |  PASS ${GREEN}${success_count:-0}${NC}  |  FAIL ${RED}${failure_count:-0}${NC}  |  SKIP ${YELLOW}${skip_disp:-0}${NC}"

    if [[ "${failure_count:-0}" -gt 0 ]]; then
        echo ""
        echo "❌ 실패 항목"
        if [[ "${VL_LOG_ENABLED:-}" == "1" ]] && declare -f vl_log_print_scenario_failed_details &>/dev/null; then
            vl_log_print_scenario_failed_details
        else
            local i step_name http_code message
            for i in "${!failed_steps[@]}"; do
                step_name="${failed_steps[$i]}"
                http_code="${failed_http_codes[$i]}"
                message="${failed_messages[$i]}"
                printf '   - %s\n' "$step_name"
                if [[ -n "$message" && "$message" != "null" ]]; then
                    printf '     HTTP %s | %s\n' "$http_code" "$message"
                else
                    printf '     HTTP %s\n' "$http_code"
                fi
            done
        fi
        echo ""
        echo -e "${YELLOW}💡 VIOLA UI 화면에서 실패 항목을 다시 확인해주세요.${NC}"
    fi

    if [[ -n "${VIOLA_TC_REPORT_SAVED_DIR:-}" ]] && declare -F viola_tc_report_print_saved >/dev/null 2>&1; then
        echo ""
        viola_tc_report_print_saved
    fi
    echo ""
    ui_divider thick
    echo ""
}

# 시나리오 종료: 실패/완료 메시지, (Delete 시) 시나리오 ID 파일 정리, end_logging, return 0/1
# success: 0=실패, 비0=성공
# ids_env_remove: 비0이면 Delete 후처리 — 리소스 키가 없으면 파일 삭제, 삭제 실패 키는 유지
finish_scenario_with_logging() {
    local scenario_name="$1"
    local success="$2"
    local ids_env_remove="${3:-0}"

    if [[ "$success" -eq 0 ]]; then
        if [[ "$ids_env_remove" -ne 0 ]]; then
            _viola_finish_prune_ids_file
        fi
        ui_divider double
        end_logging
        return 1
    fi

    echo -e "${GREEN}✅ $scenario_name 완료${NC}"
    echo ""

    if [[ "$ids_env_remove" -ne 0 ]]; then
        _viola_finish_prune_ids_file
    fi

    ui_divider thick
    end_logging
    return 0
}

# Delete 종료 시: 남은 리소스 키가 있으면 ids 유지, 없으면 파일 삭제
_viola_finish_prune_ids_file() {
    local ids_env_file ids_label
    ids_env_file="$(viola_ids_file)"
    ids_label="$(basename "$ids_env_file")"
    if [[ ! -f "$ids_env_file" ]]; then
        echo -e "${YELLOW}⚠️ ${ids_label} 없음${NC}"
        echo "   $ids_env_file"
        echo ""
        return 0
    fi
    if declare -f viola_ids_has_remaining_resources >/dev/null 2>&1 \
        && viola_ids_has_remaining_resources "$ids_env_file"; then
        echo -e "${YELLOW}⚠️ 삭제 실패한 리소스 ID를 ${ids_label} 에 유지합니다.${NC}"
        declare -f viola_ids_print_remaining_resources >/dev/null 2>&1 \
            && viola_ids_print_remaining_resources "$ids_env_file"
        echo "   $ids_env_file"
        echo ""
        return 0
    fi
    if rm -f "$ids_env_file"; then
        echo -e "${GREEN}✅ ${ids_label} 삭제 완료${NC}"
    else
        echo -e "${YELLOW}⚠️ ${ids_label} 삭제 실패${NC}"
    fi
    echo "   $ids_env_file"
    echo ""
}

# =============================================================================
# StorageClass / PVC 공통 (scen9·scen11·all delete)
# =============================================================================

_viola_api_http_ok() {
    [[ "$1" =~ ^(200|201|202)$ ]]
}

_viola_api_response_ok() {
    _viola_api_http_ok "$1" && [[ "$(echo "$2" | jq -r '.success // empty' 2>/dev/null)" == "true" ]]
}

# StorageClass 목록 조회 → 선택 (s9: simple+PV/PVC 옵션, s11: full 테이블)
# 인자: display_mode(simple|full) allow_static_pvc(0|1) static_pvc_label sc_detail_level(brief|full)
# 반환: 0=선택 완료(SC 설정 또는 s9 static PVC 경로), 1=실패/취소
viola_interactive_select_storageclass() {
    local display_mode="${1:-simple}"
    local allow_static_pvc="${2:-0}"
    local static_pvc_label="${3:-}"
    local sc_detail_level="${4:-brief}"

    if ! declare -f print_storageclass_details_from_body >/dev/null 2>&1; then
        # shellcheck source=/dev/null
        source "$PROJECT_ROOT/scripts/common/vl_get_resource_details.sh"
    fi

    local list_resp lcode lbody
    list_resp=$(api_get_with_status "/multi-cluster/storage-class" "StorageClass 목록 조회")
    parse_api_response "$list_resp"
    lcode="$API_PARSE_HTTP_CODE"
    lbody="$API_PARSE_RESPONSE_BODY"

    local -a sc_names=()
    local idx=0

    if _viola_api_response_ok "$lcode" "$lbody"; then
        local names_tsv
        if [[ "$display_mode" == "full" ]]; then
            names_tsv=$(echo "$lbody" | jq -r '
                (.data // [])
                | to_entries[]
                | [(.key|tostring), (.value.name // "-"), (.value.provisioner // "-"), (.value.clusterName // "-"), (.value.reclaimPolicy // "-"), (.value.volumeBindingMode // "-")]
                | @tsv' 2>/dev/null)
            if [[ -n "$names_tsv" ]]; then
                echo ""
                echo "  📋 StorageClass 목록 (API 응답 전체):"
                printf "     %-3s  %-32s  %-24s  %-16s  %-10s  %-12s\n" "#" "NAME" "PROVISIONER" "CLUSTER" "RECLAIM" "BINDING"
                printf "     %-3s  %-32s  %-24s  %-16s  %-10s  %-12s\n" "---" "--------------------------------" "------------------------" "----------------" "----------" "------------"
                while IFS=$'\t' read -r _i n p c r v; do
                    sc_names+=("$n")
                    printf "     %-3s  %-32s  %-24s  %-16s  %-10s  %-12s\n" "$((idx+1))" "$n" "$p" "$c" "$r" "$v"
                    idx=$((idx + 1))
                done <<< "$names_tsv"
            fi
        else
            names_tsv=$(echo "$lbody" | jq -r '
                (.data // [])
                | to_entries[]
                | [(.key|tostring), (.value.name // "-")]
                | @tsv' 2>/dev/null)
            if [[ -n "$names_tsv" ]]; then
                echo ""
                echo "  📋 StorageClass 목록:"
                while IFS=$'\t' read -r _i n; do
                    sc_names+=("$n")
                    printf "     %-3s  %s\n" "$((idx+1))" "$n"
                    idx=$((idx + 1))
                done <<< "$names_tsv"
            fi
        fi
    else
        echo "  ⚠️  StorageClass 목록 조회 실패 (HTTP $lcode)"
    fi

    if [[ "$allow_static_pvc" == 1 ]]; then
        echo ""
        if (( idx > 0 )); then
            echo "  ➜ 1: 기존 StorageClass 사용"
        fi
        echo "  ➜ 2: StorageClass 없이 PV/PVC 생성하여 사용 (${static_pvc_label})"
        echo ""
        local _choice=""
        if (( idx > 0 )); then
            read -r -p "  ➜ 선택 (1-2): " _choice
        else
            echo "  ℹ️  사용 가능한 StorageClass가 없습니다. PV/PVC 경로(2)만 선택할 수 있습니다."
            _choice=2
        fi
        echo ""
        if [[ "$_choice" == "2" ]]; then
            return 0
        fi
        if [[ "$_choice" != "1" ]]; then
            return 1
        fi
        if (( idx == 0 )); then
            return 1
        fi
        if (( idx == 1 )); then
            export STORAGE_CLASS_NAME="${sc_names[0]}"
        else
            read -r -p "  ➜ StorageClass 번호 선택 (1-$idx): " _sel
            if [[ "$_sel" =~ ^[0-9]+$ ]] && (( _sel >= 1 && _sel <= idx )); then
                export STORAGE_CLASS_NAME="${sc_names[$((_sel - 1))]}"
            else
                return 1
            fi
        fi
    else
        if (( idx == 0 )); then
            echo "  ⚠️  StorageClass 목록이 비어 있습니다 (.data 없음)."
            echo ""
            return 1
        fi
        echo ""
        read -r -p "  ➜ 참조할 StorageClass 번호 선택 (1-$idx): " _sel
        echo ""
        if [[ "$_sel" =~ ^[0-9]+$ ]] && (( _sel >= 1 && _sel <= idx )); then
            export STORAGE_CLASS_NAME="${sc_names[$((_sel - 1))]}"
        fi
    fi

    if [[ -n "${STORAGE_CLASS_NAME:-}" ]]; then
        echo "  🔍 선택된 StorageClass '${STORAGE_CLASS_NAME}' 상세 조회..."
        local detail dbody dcode
        detail=$(api_get_with_status "/storage-class/$STORAGE_CLASS_NAME" "StorageClass 상세 조회")
        parse_api_response "$detail"
        dbody="$API_PARSE_RESPONSE_BODY"
        dcode="$API_PARSE_HTTP_CODE"
        if _viola_api_response_ok "$dcode" "$dbody"; then
            print_storageclass_details_from_body "$dbody" "$sc_detail_level"
        else
            echo "    ⚠️  StorageClass 상세 GET 실패 (HTTP $dcode)"
        fi
        echo ""
        return 0
    fi

    echo ""
    return 1
}

storageclass_fetch_pvcs() {
    local storage_class_name="$1"
    local step_label="${2:-StorageClass PVC 목록 조회}"
    api_get_with_status "/storage-class/$storage_class_name/pvc" "$step_label"
}

storage_pvc_prefix_for_catalog_statefulset() {
    local sts_name="${1:-}"
    if [[ -z "$sts_name" ]]; then
        sts_name="${CATALOG_STATEFULSET_NAME:-${CATALOG_DEPLOYMENT_NAME:-}}"
    fi
    if [[ -z "$sts_name" && -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
        sts_name="${RESOURCE_PREFIX_NAME}-statefulset-mariadb"
    fi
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
            # 접두사(data-<catalog-sts>-)를 알면 해당 run PVC만 삭제 — 이전 실행분·타 SC PVC 제외
            local _pfx
            _pfx=$(storage_pvc_prefix_for_catalog_statefulset) || true
            if [[ -n "$_pfx" ]]; then
                storage_pvc_is_owned "$pvc_name" "$_pfx" "" && return 0
                return 1
            fi
            # 접두사 미확정 시에만 광역 폴백 (전체 잔여 정리 등)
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

# Helm Catalog Deploy DELETE/GET 경로 (scen9 create·delete와 동일)
viola_catalog_deploy_helm_endpoint() {
    local deploy_name="$1"
    echo "/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/${deploy_name}?deployType=helm"
}

# StorageClass PVC 목록 본문에서 s9/s11 소유 PVC(+s9는 Bound PV) 삭제 — process substitution (카운터 반영)
# 설정: VIOLA_SC_PVC_MATCH_COUNT, VIOLA_SC_PVC_DELETE_SUCCESSES
viola_delete_owned_pvcs_from_sc_body() {
    local storage_class_name="$1"
    local scenario="$2"
    local pvc_body="$3"

    VIOLA_SC_PVC_MATCH_COUNT=0
    VIOLA_SC_PVC_STEP_SUCCESSES=0

    while read -r item; do
        [[ -z "$item" ]] && continue
        local pvc_name pv_name pvc_display pv_display _b
        pvc_name=$(echo "$item" | jq -r '.name')
        pv_name=$(echo "$item" | jq -r '.persistentVolume')
        storage_pvc_is_owned_from_ids "$pvc_name" "$scenario" || continue
        VIOLA_SC_PVC_MATCH_COUNT=$((VIOLA_SC_PVC_MATCH_COUNT + 1))

        case "$scenario" in
            s9)
                pvc_display="  4-2. [AT-VLA-S09-021] PVC 삭제 ($pvc_name)"
                pv_display="  4-3. [AT-VLA-S09-022] PV 삭제 ($pv_name)"
                ;;
            s11)
                pvc_display="8. PVC 삭제 ($pvc_name) (delete)"
                ;;
            *)
                pvc_display="PVC 삭제 ($pvc_name)"
                ;;
        esac

        echo "   · pvc=$pvc_name, pv=$pv_name"
        _b=$success_count
        viola_delete_step_tracked "$pvc_display" "PVC" "$pvc_name" \
            "/namespaces/$NAMESPACE/persistentvolumeclaims/$pvc_name" "" "" "true" "true"
        (( success_count > _b )) && VIOLA_SC_PVC_STEP_SUCCESSES=$((VIOLA_SC_PVC_STEP_SUCCESSES + 1))
        echo ""
        storage_wait_pvc_released_from_storageclass "$storage_class_name" "$pvc_name" \
            "${S9_SC_PVC_WAIT_MAX:-5}" "${S9_SC_PVC_WAIT_SEC:-30}" || true

        if [[ "$scenario" == "s9" ]] && storage_pvc_should_delete_bound_pv "s9" \
            && [[ -n "$pv_name" && "$pv_name" != "null" ]]; then
            viola_delete_step_tracked "$pv_display" "PV" "$pv_name" \
                "/persistentvolumes/$pv_name" "" "" "true" "true"
        fi
    done < <(echo "$pvc_body" | jq -c '.data[]?' 2>/dev/null)
}

# StorageClass PVC 목록 GET + step 기록. 성공 시 본문을 nameref($3)에 저장
# ※ stdout 로그(📋/✅)가 섞이지 않도록 command substitution 사용 금지
# ※ nameref 대상과 내부 지역변수 이름을 다르게 유지 (충돌 시 호출측 미갱신)
viola_storageclass_pvc_list_get() {
    local storage_class_name="$1"
    local step_name="$2"
    local -n _pvc_body_out="$3"

    ((step_count++))
    vl_log_step_begin "$step_name"
    local pvc_list_resp
    pvc_list_resp=$(storageclass_fetch_pvcs "$storage_class_name" "$step_name")
    parse_api_response "$pvc_list_resp"
    local pvc_http="$API_PARSE_HTTP_CODE"
    local _sc_pvc_json="$API_PARSE_RESPONSE_BODY"
    if _viola_api_response_ok "$pvc_http" "$_sc_pvc_json"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pvc_http" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        vl_log_delete_step_pass "$step_name"
        ((success_count++))
        _pvc_body_out="$_sc_pvc_json"
        return 0
    fi
    record_failure "$step_name" "$pvc_http" "$_sc_pvc_json"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pvc_http" "$_sc_pvc_json" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_delete_step_fail "$step_name" "$pvc_http" "$_sc_pvc_json"
    ((failure_count++))
    _pvc_body_out=""
    return 1
}
