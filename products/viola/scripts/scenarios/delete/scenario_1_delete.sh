#!/bin/bash
# =============================================================================
# 시나리오 1: 기본 리소스 생성 및 배포 자동화 - 리소스 삭제
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

S1_BACKUP_TEMPLATE_DIR="${S1_BACKUP_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s1}"

# =============================================================================
# 스케줄 백업·백업스케줄 삭제 (all_scenarios_delete.sh 에서도 재사용)
# =============================================================================
delete_backup_multi_cluster() {
    local backup_name="$1"
    local use_schedule_restore="${2:-false}"
    local step_name_record="${3:-Backup 삭제}"

    local body_json=""
    if [[ "$use_schedule_restore" == "true" || "$use_schedule_restore" == "1" ]]; then
        body_json=$(X_PROVIDER_ID="$X_PROVIDER_ID" SCHEDULE_BACKUP_RESTORE_NAME="$backup_name" USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" \
            envsubst < "$S1_BACKUP_TEMPLATE_DIR/schedule_backup_delete_backup.json")
    else
        body_json=$(X_PROVIDER_ID="$X_PROVIDER_ID" BACKUP_NAME="$backup_name" USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" \
            envsubst < "$S1_BACKUP_TEMPLATE_DIR/backup_delete.json")
    fi
    delete_multi_cluster_with_body "/management/backups" "$body_json" "$step_name_record" "$backup_name" "Backup"
}

delete_backup_schedule_multi_cluster() {
    local schedule_name="$1"
    local step_name_record="${2:-BackupSchedule 삭제}"

    local body_sch
    body_sch=$(X_PROVIDER_ID="$X_PROVIDER_ID" SCHEDULE_BACKUP_NAME="$schedule_name" USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" \
        envsubst < "$S1_BACKUP_TEMPLATE_DIR/schedule_backup_delete.json")
    delete_multi_cluster_with_body "/management/backup-schedules" "$body_sch" "$step_name_record" "$schedule_name" "BackupSchedule"
}

# =============================================================================
# 시나리오 1 리소스 삭제 함수 (ids.env 파일 기반)
# - get_delete_endpoint, delete_single_resource 는 scenario_common.sh 제공
# =============================================================================

scenario_1_delete_resources() {
    local scenario_name="1. 기본 리소스 생성·배포 및 스케줄 백업/복원 - 삭제"
    start_scenario_common "$scenario_name" "scenario_1_delete" "delete"

    unset TC_REPORT_CONSOLE_ONLY TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR \
        TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV

    if ! load_resource_ids 1; then
        echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
        return 1
    fi

    vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

    local phase_num=0

    # 생성에서 백업 파일을 못 찾아도 단계는 출력한다. 이름이 없으면 삭제 대상 없음.
    ((phase_num++)); ((step_count++))
    local step_bk_file="Schedule Backup File 삭제"
    vl_log_phase_header "${phase_num}. Schedule Backup File 삭제"
    echo ""
    if [[ -z "${S1_SCHEDULE_BACKUP_FILE_NAME:-}" ]]; then
        vl_log_delete_skip_missing_ids "$step_bk_file"
    else
        export VL_LOG_STEP_OPEN_DONE=1
        if delete_backup_multi_cluster "$S1_SCHEDULE_BACKUP_FILE_NAME" "true" "$step_bk_file"; then
            ((success_count++))
            vl_log_step_pass "${step_bk_file} 완료"
        else
            ((failure_count++))
            vl_log_delete_step_fail "$step_bk_file"
        fi
    fi
    ((phase_num++)); ((step_count++))
    local step_bk_sch="Backup Schedule 삭제"
    vl_log_phase_header "${phase_num}. Backup Schedule 삭제"
    echo ""
    if [[ -z "${S1_SCHEDULE_BACKUP_NAME:-}" ]]; then
        vl_log_delete_skip_missing_ids "$step_bk_sch"
    else
        export VL_LOG_STEP_OPEN_DONE=1
        if delete_backup_schedule_multi_cluster "$S1_SCHEDULE_BACKUP_NAME" "$step_bk_sch"; then
            ((success_count++))
            vl_log_step_pass "${step_bk_sch} 완료"
        else
            ((failure_count++))
            vl_log_delete_step_fail "$step_bk_sch"
        fi
    fi

    local resources_to_delete=(
        "ClusterRoleBinding:$CLUSTERROLEBINDING_NAME"
        "ClusterRole:$CLUSTERROLE_NAME"
        "Deployment:$DEPLOYMENT_NAME"
        # "ResourceQuota:$RESOURCEQUOTA_NAME"  # create+post 훅에서 이미 삭제
        "RoleBinding:$ROLEBINDING_NAME"
        "Role:$ROLE_NAME"
        "ServiceAccount:$SERVICEACCOUNT_NAME"
        "PVC:$PVC_NAME"
        "PV:$PV_NAME"
        "Secret:$SECRET_NAME"
        "ConfigMap:$CONFIGMAP_NAME"
    )

    local resource_info
    for resource_info in "${resources_to_delete[@]}"; do
        local resource_type="${resource_info%%:*}"
        local resource_name="${resource_info##*:}"
        local res_label=""
        case "$resource_type" in
            ClusterRoleBinding) res_label="Cluster Role Binding" ;;
            ClusterRole)        res_label="Cluster Role" ;;
            Deployment)         res_label="Deployment" ;;
            ResourceQuota)      res_label="Resource Quota" ;;
            RoleBinding)        res_label="Role Binding" ;;
            Role)               res_label="Role" ;;
            ServiceAccount)     res_label="Service Account" ;;
            PVC)                res_label="PVC" ;;
            PV)                 res_label="PV" ;;
            Secret)             res_label="Secret" ;;
            ConfigMap)          res_label="ConfigMap" ;;
            *)                  res_label="$resource_type" ;;
        esac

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