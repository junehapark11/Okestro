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

    # 리소스 ID 로드
    if ! load_resource_ids; then
        echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
        return 1
    fi

    # 시나리오 정보 표시
    echo "📋 삭제할 시나리오: $SCENARIO_NAME"
    echo "📋 리소스 접두사: $RESOURCE_PREFIX_NAME"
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
    
    # 리소스 삭제 실행
    for resource_info in "${resources_to_delete[@]}"; do
        local step_number="${resource_info%%:*}"
        local resource_type_info="${resource_info#*:}"
        local resource_type="${resource_type_info%%:*}"
        local resource_name="${resource_type_info##*:}"
        
        # 리소스 존재 확인 (모든 단계를 카운트)
        ((step_count++))
        
        # 리소스 이름이 비어있으면 실패로 처리
        # API 호출을 하지 않으므로 하드코딩된 422 (Unprocessable Entity) 사용
        if [[ -z "$resource_name" ]]; then
            ((failure_count++))
            local error_message="리소스 이름이 정의되지 않음: $resource_type"
            record_failure "$resource_type 삭제" "422" "$error_message"
            echo "❌ $step_number단계 $resource_type: 이름이 정의되지 않음"
            continue
        fi
        
        echo "📋 $step_number단계: $resource_type 삭제"

        local api_endpoint
        api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
        if [[ -z "$api_endpoint" ]]; then
            ((failure_count++))
            record_failure "$resource_type 삭제" "" "지원하지 않는 리소스 타입: $resource_type"
            echo "❌ $step_number단계 지원하지 않는 리소스 타입: $resource_type"
            continue
        fi

        # 리소스 존재 확인 (실제 API 호출)
        # 실제 HTTP 응답 코드를 받아서 사용
        local check_response=$(api_get_with_status "$api_endpoint" "$resource_type 존재 확인")
        parse_api_response "$check_response"
        local check_http_code="$API_PARSE_HTTP_CODE"
        local check_response_body="$API_PARSE_RESPONSE_BODY"
        local check_success_field=$(echo "$check_response_body" | jq -r '.success // empty' 2>/dev/null)
        
        if [[ "$check_success_field" == "true" ]]; then
            echo "🗑️ $step_number단계 $resource_type 삭제 중: $resource_name"
            
            if delete_single_resource "$resource_type" "$resource_name"; then
                ((success_count++))
                echo "✅ $step_number단계 $resource_type 삭제 완료: $resource_name"
            else
                ((failure_count++))
                echo "❌ $step_number단계 $resource_type 삭제 실패: $resource_name"
            fi
        else
            # 리소스 존재 확인 실패 - 실제 API 응답의 HTTP 코드 사용
            ((failure_count++))
            local error_message=$(echo "$check_response_body" | jq -r '.message // empty' 2>/dev/null)
            if [[ -z "$error_message" || "$error_message" == "null" ]]; then
                error_message="$resource_type가 존재하지 않음"
            fi
            record_failure "$resource_type 삭제" "$check_http_code" "$error_message"
            echo "❌ $step_number단계 $resource_type가 존재하지 않음: $resource_name"
        fi
        
        # 모든 경우에 구분선 출력 (성공/실패 관계없이)
        echo ""
        echo "--------------------------------------------------"
        echo ""
    done
    
    # =============================================================================
    # 시나리오 완료
    # =============================================================================
    
    local duration=$(end_scenario_timer "$scenario_name")
    local timestamp_scenario=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    record_scenario_result "$scenario_name" "$success_count" "$step_count" "$duration" "$timestamp_scenario"

    print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count"

    local _success=0
    [[ $failure_count -eq 0 ]] && _success=1
    finish_scenario_with_logging "$scenario_name" "$_success" 1
}
