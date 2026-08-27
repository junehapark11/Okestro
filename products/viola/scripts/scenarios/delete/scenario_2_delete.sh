#!/bin/bash
# =============================================================================
# 시나리오 2: 배치 잡 및 스케줄 자동화 - 리소스 삭제
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

# =============================================================================
# 배치 잡 및 스케줄 자동화 삭제 시나리오
# - get_delete_endpoint, delete_single_resource 는 scenario_common.sh 제공
# =============================================================================

scenario_2_batch_jobs_delete() {
    local scenario_name="2. 배치 잡 및 스케줄 자동화 - 삭제"
    start_scenario_common "$scenario_name" "scenario_2_delete" "delete"

    unset TC_REPORT_CONSOLE_ONLY TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR \
        TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV

    if ! load_resource_ids 2; then
        echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
        return 1
    fi

    vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

    local phase_num=0

    # 삭제할 리소스 목록 (역순 — 의존성 고려)  label:type:name
    local resources_to_delete=(
        "PVC1:PVC:$PVC1_NAME"
        "PVC2:PVC:$PVC2_NAME"
        "Job(오류 동작):Job:$JOB2_NAME"
        "Job(정상 동작):Job:$JOB1_NAME"
        "CronJob:CronJob:$CRONJOB_NAME"
        "StatefulSet:StatefulSet:$STATEFULSET_NAME"
        "DaemonSet:DaemonSet:$DAEMONSET_NAME"
        "PV2:PV:$PV2_NAME"
        "PV1:PV:$PV1_NAME"
    )

    local resource_info
    for resource_info in "${resources_to_delete[@]}"; do
        local res_label="${resource_info%%:*}"
        local resource_type_info="${resource_info#*:}"
        local resource_type="${resource_type_info%%:*}"
        local resource_name="${resource_type_info##*:}"

        ((phase_num++))
        local step_delete="${res_label} 삭제"

        vl_log_phase_header "${phase_num}. ${res_label} 삭제"
        echo ""

        ((step_count++))
        if [[ -z "$resource_name" ]]; then
            vl_log_delete_skip_missing_ids "$step_delete"
            continue
        fi

        local api_endpoint
        api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
        if [[ -z "$api_endpoint" ]]; then
            ((failure_count++))
            record_failure "$step_delete" "422" "지원하지 않는 리소스 타입"
            vl_log_step_fail "$step_delete" "422" "지원하지 않는 리소스 타입"
            continue
        fi

        export VL_LOG_STEP_OPEN_DONE=1
        start_step_timer "$step_delete"
        local timestamp_get
        timestamp_get=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        local check_response check_http_code check_response_body check_success_field
        check_response=$(api_get_with_status "$api_endpoint" "$step_delete")
        parse_api_response "$check_response"
        check_http_code="$API_PARSE_HTTP_CODE"
        check_response_body="$API_PARSE_RESPONSE_BODY"
        check_success_field=$(echo "$check_response_body" | jq -r '.success // empty' 2>/dev/null)

        if [[ "$check_success_field" == "true" ]]; then
            record_step_result "$step_delete" "true" "$(end_step_timer "$step_delete")" "$check_http_code" "" "$timestamp_get"
            export VL_LOG_STEP_OPEN_DONE=1
            if delete_single_resource "$resource_type" "$resource_name" "$step_delete"; then
                ((success_count++))
                vl_log_step_pass "${step_delete} 완료"
            else
                ((failure_count++))
                vl_log_delete_delete_fail "$step_delete" "$res_label" "$resource_name"
            fi
        else
            ((failure_count++))
            record_step_result "$step_delete" "false" "$(end_step_timer "$step_delete")" "$check_http_code" "$check_response_body" "$timestamp_get"
            local error_message
            error_message=$(echo "$check_response_body" | jq -r '.message // empty' 2>/dev/null)
            if [[ -z "$error_message" || "$error_message" == "null" ]]; then
                error_message="$resource_type가 존재하지 않음"
            fi
            record_failure "$step_delete" "$check_http_code" "$error_message"
            vl_log_step_fail "$step_delete" "$check_http_code" "$check_response_body"
        fi
    done

    local duration
    duration=$(end_scenario_timer "$scenario_name")

    print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count" "$skip_count"

    local _success=0
    [[ $failure_count -eq 0 ]] && _success=1

    finish_scenario_with_logging "$scenario_name" "$_success" 1
}
