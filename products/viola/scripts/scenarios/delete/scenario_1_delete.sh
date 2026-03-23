#!/bin/bash
# =============================================================================
# 시나리오 1: 기본 리소스 생성 및 배포 자동화 - 리소스 삭제
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# =============================================================================
# 시나리오 1 리소스 삭제 함수 (ids.env 파일 기반)
# - get_delete_endpoint, delete_single_resource 는 scenario_common.sh 제공
# =============================================================================

scenario_1_delete_resources() {
    local scenario_name="1. 기본 리소스 생성 및 배포 자동화 - 삭제"
    start_scenario_common "$scenario_name" "scenario_1_delete" "delete"

    # ids.env 파일에서 리소스 ID 로드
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
    
    # 삭제할 리소스 목록 정의 (역순으로 삭제 - 의존성 고려)
    local resources_to_delete=(
        "ClusterRoleBinding:$CLUSTERROLEBINDING_NAME"
        "ClusterRole:$CLUSTERROLE_NAME"
        "Deployment:$DEPLOYMENT_NAME"
        "ResourceQuota:$RESOURCEQUOTA_NAME"
        "RoleBinding:$ROLEBINDING_NAME"
        "Role:$ROLE_NAME"
        "ServiceAccount:$SERVICEACCOUNT_NAME"
        "PVC:$PVC_NAME"
        "PV:$PV_NAME"
        "Secret:$SECRET_NAME"
        "ConfigMap:$CONFIGMAP_NAME"
    )
    
    # 리소스 삭제 실행
    for resource_info in "${resources_to_delete[@]}"; do
        local resource_type="${resource_info%%:*}"
        local resource_name="${resource_info##*:}"
        
        # 리소스 이름이 비어있으면 실패로 처리
        if [[ -z "$resource_name" ]]; then
            ((failure_count++))
            local error_message="리소스 이름이 정의되지 않음"
            record_failure "$resource_type 삭제" "422" "$error_message"
            echo -e "${RED}❌ $resource_type: 이름이 정의되지 않음${NC}"
            continue
        fi
        
        # 리소스 존재 확인
        ((step_count++))

        local api_endpoint
        api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
        if [[ -z "$api_endpoint" ]]; then
            ((failure_count++))
            record_failure "$resource_type 삭제" "422" "지원하지 않는 리소스 타입"
            echo -e "${RED}❌ 지원하지 않는 리소스 타입: $resource_type${NC}"
            continue
        fi

        # 리소스 존재 확인 (실제 API 호출)
        local check_response=$(api_get_with_status "$api_endpoint" "$resource_type 존재 확인")
        parse_api_response "$check_response"
        local check_http_code="$API_PARSE_HTTP_CODE"
        local check_response_body="$API_PARSE_RESPONSE_BODY"
        local check_success_field=$(echo "$check_response_body" | jq -r '.success // empty' 2>/dev/null)
        
        if [[ "$check_success_field" == "true" ]]; then
            echo -e "${CYAN}🗑️ $resource_type 삭제 중: $resource_name${NC}"
            
            if delete_single_resource "$resource_type" "$resource_name"; then
                ((success_count++))
                echo -e "${GREEN}✅ $resource_type 삭제 완료: $resource_name${NC}"
            else
                ((failure_count++))
                echo -e "${RED}❌ $resource_type 삭제 실패: $resource_name${NC}"
            fi
        else
            ((failure_count++))
            local error_message=$(echo "$check_response_body" | jq -r '.message // empty' 2>/dev/null)
            if [[ -z "$error_message" || "$error_message" == "null" ]]; then
                error_message="$resource_type가 존재하지 않음"
            fi
            record_failure "$resource_type 삭제" "$check_http_code" "$error_message"
            echo -e "${RED}❌ $resource_type가 존재하지 않음: $resource_name${NC}"
        fi
        
        echo ""
        echo "--------------------------------------------------"
        echo ""
    done
    
    # 시나리오 결과 기록
    local duration=$(end_scenario_timer "$scenario_name")
    record_scenario_result "$scenario_name" "$success_count" "$step_count" "$duration"

    print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count"

    local _success=0
    [[ $failure_count -eq 0 ]] && _success=1
    finish_scenario_with_logging "$scenario_name" "$_success" 1
} 