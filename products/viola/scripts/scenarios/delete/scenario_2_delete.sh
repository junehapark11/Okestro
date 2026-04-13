#!/bin/bash
# =============================================================================
# 시나리오 2: 배치 잡 및 스케줄 자동화 - 리소스 삭제
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# =============================================================================
# 배치 잡 및 스케줄 자동화 삭제 시나리오
# - get_delete_endpoint, delete_single_resource 는 scenario_common.sh 제공
# =============================================================================

scenario_2_batch_jobs_delete() {
    local scenario_name="2. 배치 잡 및 스케줄 자동화 - 삭제"
    start_scenario_common "$scenario_name" "scenario_2_delete" "delete"

    if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
        export TC_REPORT_CONSOLE_ONLY=1
        unset TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV
    else
        unset TC_REPORT_CONSOLE_ONLY
    fi

    # 리소스 ID 로드
    if ! load_resource_ids; then
        echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
        return 1
    fi

    # 시나리오 정보 표시
    echo -e "${CYAN}📋 삭제할 시나리오: $SCENARIO_NAME${NC}"
    echo -e "${CYAN}📋 리소스 접두사: $RESOURCE_PREFIX_NAME${NC}"
    echo ""
    echo "=================================================="
    echo ""
    
    # PVC 이름들을 ids.env에서 로드
    local pvc_names=""
    if [[ -n "$PVC1_NAME" ]]; then
        pvc_names="$PVC1_NAME"
    fi
    if [[ -n "$PVC2_NAME" ]]; then
        if [[ -n "$pvc_names" ]]; then
            pvc_names="$pvc_names,$PVC2_NAME"
        else
            pvc_names="$PVC2_NAME"
        fi
    fi
    
    # PVC 개수 확인
    local pvc_count=0
    if [[ -n "$PVC_COUNT" ]]; then
        pvc_count="$PVC_COUNT"
    else
        # PVC_COUNT가 없으면 개별 PVC 변수로 계산
        if [[ -n "$PVC1_NAME" ]]; then ((pvc_count++)); fi
        if [[ -n "$PVC2_NAME" ]]; then ((pvc_count++)); fi
    fi
    
    echo ""
    
    # 삭제할 리소스 목록 정의 (역순으로 삭제 - 의존성 고려)
    local resources_to_delete=()
    
    # 모든 리소스들 (1-9단계)
    resources_to_delete+=(
        "1:PVC:$PVC1_NAME"
        "2:PVC:$PVC2_NAME"
        "3:Job:$JOB2_NAME"
        "4:Job:$JOB1_NAME"
        "5:CronJob:$CRONJOB_NAME"
        "6:StatefulSet:$STATEFULSET_NAME"
        "7:DaemonSet:$DAEMONSET_NAME"
        "8:PV:$PV2_NAME"
        "9:PV:$PV1_NAME"
    )
    
    # 리소스 삭제 실행 — (N-1) GET → (N-2) DELETE, AT는 s2_auto_mat.tsv DELETE 행과 정합
    for resource_info in "${resources_to_delete[@]}"; do
        local step_number="${resource_info%%:*}"
        local resource_type_info="${resource_info#*:}"
        local resource_type="${resource_type_info%%:*}"
        local resource_name="${resource_type_info##*:}"

        local at_suffix=""
        local res_label=""
        case "${step_number}:${resource_type}" in
            "1:PVC") at_suffix="031"; res_label="PVC1" ;;
            "2:PVC") at_suffix="031"; res_label="PVC2" ;;
            "3:Job") at_suffix="027"; res_label="Job(오류 동작)" ;;
            "4:Job") at_suffix="026"; res_label="Job(정상 동작)" ;;
            "5:CronJob") at_suffix="025"; res_label="CronJob" ;;
            "6:StatefulSet") at_suffix="030"; res_label="StatefulSet" ;;
            "7:DaemonSet") at_suffix="028"; res_label="DaemonSet" ;;
            "8:PV") at_suffix="029"; res_label="PV2" ;;
            "9:PV") at_suffix="029"; res_label="PV1" ;;
            *) at_suffix=""; res_label="$resource_type" ;;
        esac

        local step_get=""
        local step_delete=""
        if [[ -n "$at_suffix" ]]; then
            local at_id="AT-VLA-S02-$at_suffix"
            local tc_id=""
            if viola_tc_lookup_at "$at_id"; then
                tc_id="$VIOLA_TC_LOOKUP_TC_ID"
            fi
            local tc_paren=""
            [[ -n "$tc_id" ]] && tc_paren="(${tc_id}) "
            step_get="${step_number}-1. ${tc_paren}[$at_id] ${res_label} 삭제 전 존재 확인 (GET)"
            step_delete="${step_number}-2. ${tc_paren}[$at_id] ${res_label} 삭제 (DELETE)"
        else
            step_get="${step_number}-1. ${res_label} 삭제 전 존재 확인 (GET)"
            step_delete="${step_number}-2. ${res_label} 삭제 (DELETE)"
        fi

        if [[ -z "$resource_name" ]]; then
            ((failure_count++))
            record_failure "$resource_type 삭제" "422" "리소스 이름이 정의되지 않음: $resource_type"
            echo -e "${RED}❌ $step_number단계 $resource_type: 이름이 정의되지 않음${NC}"
            echo ""
            echo "--------------------------------------------------"
            echo ""
            continue
        fi

        echo -e "${CYAN}📋 $step_number단계: ${res_label} 삭제${NC}"

        ((step_count++))

        local api_endpoint
        api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
        if [[ -z "$api_endpoint" ]]; then
            ((failure_count++))
            record_failure "$resource_type 삭제" "" "지원하지 않는 리소스 타입: $resource_type"
            echo -e "${RED}❌ $step_number단계 지원하지 않는 리소스 타입: $resource_type${NC}"
            echo ""
            echo "--------------------------------------------------"
            echo ""
            continue
        fi

        local timestamp_get
        timestamp_get=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        start_step_timer "$step_get"
        local check_response
        check_response=$(api_get_with_status "$api_endpoint" "$step_get")
        parse_api_response "$check_response"
        local check_http_code="$API_PARSE_HTTP_CODE"
        local check_response_body="$API_PARSE_RESPONSE_BODY"
        local check_success_field
        check_success_field=$(echo "$check_response_body" | jq -r '.success // empty' 2>/dev/null)

        if [[ "$check_success_field" == "true" ]]; then
            vl_http_echo_step_line "$step_get"
            echo -e "  📥 GET 성공 -> ${res_label} 삭제 전 존재 확인 완료 \n  "
            record_step_result "$step_get" "true" "$(end_step_timer "$step_get")" "$check_http_code" "" "$timestamp_get"
            echo ""
            if delete_single_resource "$resource_type" "$resource_name" "$step_delete"; then
                ((success_count++))
                echo -e "\n ${GREEN}✅ ${res_label} 삭제 완료: $resource_name${NC}\n "
            else
                ((failure_count++))
                echo -e "\n ${RED}❌ ${res_label} 삭제 실패: $resource_name${NC}\n "
            fi
        else
            ((failure_count++))
            vl_http_echo_step_line "$step_get"
            record_step_result "$step_get" "false" "$(end_step_timer "$step_get")" "$check_http_code" "$check_response_body" "$timestamp_get"
            local error_message
            error_message=$(echo "$check_response_body" | jq -r '.message // empty' 2>/dev/null)
            if [[ -z "$error_message" || "$error_message" == "null" ]]; then
                error_message="$resource_type가 존재하지 않음"
            fi
            record_failure "$step_get" "$check_http_code" "$error_message"
            echo -e "${RED}❌ $resource_type가 존재하지 않음: $resource_name${NC}\n "
        fi

        echo ""
        echo "--------------------------------------------------"
        echo ""
    done
    
    # =============================================================================
    # 시나리오 완료
    # =============================================================================
    
    local duration=$(end_scenario_timer "$scenario_name")

    print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count"

    local _success=0
    [[ $failure_count -eq 0 ]] && _success=1

    unset TC_REPORT_CONSOLE_ONLY
    finish_scenario_with_logging "$scenario_name" "$_success" 1
}
