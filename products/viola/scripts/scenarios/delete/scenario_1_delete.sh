#!/bin/bash
# =============================================================================
# 시나리오 1: 기본 리소스 생성 및 배포 자동화 - 리소스 삭제
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

S1_BACKUP_TEMPLATE_DIR="${S1_BACKUP_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s1}"

# =============================================================================
# 스케줄 백업·백업스케줄 삭제 (all_scenarios_delete.sh 에서도 재사용)
# =============================================================================
delete_backup_multi_cluster() {
    local backup_name="$1"
    local use_schedule_restore="${2:-false}"
    local step_name_record="${3:-Backup 삭제}"

    if [[ -z "$backup_name" ]]; then
        echo "❌ Backup 이름이 지정되지 않았습니다."
        export LAST_FAILURE_HTTP_CODE="422"
        export LAST_FAILURE_MESSAGE="Backup 이름이 지정되지 않음"
        return 1
    fi

    local body_json=""
    if [[ "$use_schedule_restore" == "true" || "$use_schedule_restore" == "1" ]]; then
        body_json=$(X_PROVIDER_ID="$X_PROVIDER_ID" SCHEDULE_BACKUP_RESTORE_NAME="$backup_name" USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" \
            envsubst < "$S1_BACKUP_TEMPLATE_DIR/schedule_backup_delete_backup.json")
    else
        body_json=$(X_PROVIDER_ID="$X_PROVIDER_ID" BACKUP_NAME="$backup_name" USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" \
            envsubst < "$S1_BACKUP_TEMPLATE_DIR/backup_delete.json")
    fi
    start_step_timer "$step_name_record"
    if call_api_delete_with_parsing "/management/backups" "$step_name_record" "$backup_name" "$body_json"; then
        record_step_result "$step_name_record" "true" "$(end_step_timer "$step_name_record")" "${LAST_HTTP_CODE:-200}" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        return 0
    fi
    record_failure "$step_name_record" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    record_step_result "$step_name_record" "false" "$(end_step_timer "$step_name_record")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    return 1
}

delete_backup_schedule_multi_cluster() {
    local schedule_name="$1"
    local step_name_record="${2:-BackupSchedule 삭제}"

    if [[ -z "$schedule_name" ]]; then
        echo "❌ BackupSchedule 이름이 지정되지 않았습니다."
        export LAST_FAILURE_HTTP_CODE="422"
        export LAST_FAILURE_MESSAGE="BackupSchedule 이름이 지정되지 않음"
        return 1
    fi

    local body_sch
    body_sch=$(X_PROVIDER_ID="$X_PROVIDER_ID" SCHEDULE_BACKUP_NAME="$schedule_name" USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" \
        envsubst < "$S1_BACKUP_TEMPLATE_DIR/schedule_backup_delete.json")
    start_step_timer "$step_name_record"
    if call_api_delete_with_parsing "/management/backup-schedules" "$step_name_record" "$schedule_name" "$body_sch"; then
        record_step_result "$step_name_record" "true" "$(end_step_timer "$step_name_record")" "${LAST_HTTP_CODE:-200}" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        return 0
    fi
    record_failure "$step_name_record" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    record_step_result "$step_name_record" "false" "$(end_step_timer "$step_name_record")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    return 1
}

# =============================================================================
# 시나리오 1 리소스 삭제 함수 (ids.env 파일 기반)
# - get_delete_endpoint, delete_single_resource 는 scenario_common.sh 제공
# =============================================================================

scenario_1_delete_resources() {
    local scenario_name="1. 기본 리소스 생성·배포 및 스케줄 백업/복원 - 삭제"
    start_scenario_common "$scenario_name" "scenario_1_delete" "delete"

    # 삭제 시나리오: CSV 리포트 없음 — 콘솔에만 📊 TC 줄 출력 (TC_REPORT_CONSOLE_ONLY)
    if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
        export TC_REPORT_CONSOLE_ONLY=1
        unset TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV
    else
        unset TC_REPORT_CONSOLE_ONLY
    fi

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

    # 백업/스케줄 리소스 먼저 삭제 (ids.env: S1_* 키 — K8s 이름과 분리)
    if [[ -n "${S1_SCHEDULE_BACKUP_FILE_NAME:-}" ]]; then
        ((step_count++))
        local step_bk_file="[AT-VLA-S01-050] Schedule Backup File 삭제"
        echo -e "${CYAN}🗑️ $step_bk_file: $S1_SCHEDULE_BACKUP_FILE_NAME${NC}"
        if delete_backup_multi_cluster "$S1_SCHEDULE_BACKUP_FILE_NAME" "true" "$step_bk_file"; then
            ((success_count++))
        else
            ((failure_count++))
        fi
        echo ""
        echo "--------------------------------------------------"
        echo ""
    fi
    if [[ -n "${S1_SCHEDULE_BACKUP_NAME:-}" ]]; then
        ((step_count++))
        local step_bk_sch="[AT-VLA-S01-049] BackupSchedule 삭제"
        echo -e "${CYAN}🗑️ $step_bk_sch: $S1_SCHEDULE_BACKUP_NAME${NC}"
        if delete_backup_schedule_multi_cluster "$S1_SCHEDULE_BACKUP_NAME" "$step_bk_sch"; then
            ((success_count++))
        else
            ((failure_count++))
        fi
        echo ""
        echo "--------------------------------------------------"
        echo ""
    fi
    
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
    
    # 리소스 삭제 실행 (각 리소스: GET 존재 확인 → DELETE)
    local delete_idx=0
    for resource_info in "${resources_to_delete[@]}"; do
        ((delete_idx++))
        local resource_type="${resource_info%%:*}"
        local resource_name="${resource_info##*:}"

        local at_num=""
        local res_label=""
        case "$resource_type" in
            ClusterRoleBinding) at_num="048"; res_label="Cluster Role Binding" ;;
            ClusterRole)        at_num="047"; res_label="Cluster Role" ;;
            Deployment)         at_num="046"; res_label="Deployment" ;;
            ResourceQuota)      at_num="044"; res_label="Resource Quota" ;;
            RoleBinding)        at_num="045"; res_label="Role Binding" ;;
            Role)               at_num="043"; res_label="Role" ;;
            ServiceAccount)     at_num="042"; res_label="Service Account" ;;
            PVC)                at_num="040"; res_label="PVC" ;;
            PV)                 at_num="041"; res_label="PV" ;;
            Secret)             at_num="039"; res_label="Secret" ;;
            ConfigMap)          at_num="038"; res_label="ConfigMap" ;;
            *)                  at_num="000"; res_label="$resource_type" ;;
        esac
        local at_id="AT-VLA-S01-$at_num"
        local tc_id=""
        if viola_tc_lookup_at "$at_id"; then
            tc_id="$VIOLA_TC_LOOKUP_TC_ID"
        fi
        local tc_paren=""
        [[ -n "$tc_id" ]] && tc_paren="(${tc_id}) "
        local step_get="${delete_idx}-1. ${tc_paren}[$at_id] ${res_label} 삭제 전 존재 확인 (GET)"
        local step_delete="${delete_idx}-2. ${tc_paren}[$at_id] ${res_label} 삭제 (DELETE)"
        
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
        local timestamp_get=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        start_step_timer "$step_get"
        local check_response=$(api_get_with_status "$api_endpoint" "$step_get")
        parse_api_response "$check_response"
        local check_http_code="$API_PARSE_HTTP_CODE"
        local check_response_body="$API_PARSE_RESPONSE_BODY"
        local check_success_field=$(echo "$check_response_body" | jq -r '.success // empty' 2>/dev/null)
        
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
            local error_message=$(echo "$check_response_body" | jq -r '.message // empty' 2>/dev/null)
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
    
    # 시나리오 결과 기록
    local duration=$(end_scenario_timer "$scenario_name")

    print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count"

    local _success=0
    [[ $failure_count -eq 0 ]] && _success=1

    unset TC_REPORT_CONSOLE_ONLY
    finish_scenario_with_logging "$scenario_name" "$_success" 1
} 