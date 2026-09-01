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
        body_json=$(X_PROVIDER_ID="$X_PROVIDER_ID" \
            S1_SCHEDULE_BACKUP_FILE_NAME="$backup_name" \
            SCHEDULE_BACKUP_RESTORE_NAME="$backup_name" \
            USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" \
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

_s1d_del_backup_file() {
    delete_backup_multi_cluster "$1" "true" "$2"
}

_s1d_del_backup_schedule() {
    delete_backup_schedule_multi_cluster "$1" "$2"
}

scenario_1_delete_resources() {
    local scenario_name="1. 기본 리소스 생성·배포 및 스케줄 백업/복원 - 삭제"
    start_scenario_common "$scenario_name" "scenario_1_delete" "delete"
    export VL_LOG_OMIT_API_STEP_FAIL=1

    unset TC_REPORT_CONSOLE_ONLY TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR \
        TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV

    _s1_delete_one_run() {
        vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

        local phase_num=0 item tc_title resource_type resource_name at_id int_id custom_fn
        # tc_title:type:name:AT:INT[:custom_fn] — ResourceQuota 는 create+post 훅에서 이미 삭제
        for item in \
            "백업파일 확인 및 복원 확인 삭제 (DELETE):Backup:${S1_SCHEDULE_BACKUP_FILE_NAME:-}:AT-VLA-S01-050:INT-VLA-081:_s1d_del_backup_file" \
            "스케줄 백업 삭제 (DELETE):BackupSchedule:${S1_SCHEDULE_BACKUP_NAME:-}:AT-VLA-S01-049:INT-VLA-080:_s1d_del_backup_schedule" \
            "Cluster Role Binding 삭제 (DELETE):ClusterRoleBinding:${CLUSTERROLEBINDING_NAME:-}:AT-VLA-S01-048:INT-VLA-020" \
            "Cluster Role 삭제 (DELETE):ClusterRole:${CLUSTERROLE_NAME:-}:AT-VLA-S01-047:INT-VLA-019" \
            "Nginx Deployment 삭제 (DELETE):Deployment:${DEPLOYMENT_NAME:-}:AT-VLA-S01-046:INT-VLA-010" \
            "Role Binding 삭제 (DELETE):RoleBinding:${ROLEBINDING_NAME:-}:AT-VLA-S01-045:INT-VLA-008" \
            "Role 삭제 (DELETE):Role:${ROLE_NAME:-}:AT-VLA-S01-043:INT-VLA-007" \
            "Service Account 삭제 (DELETE):ServiceAccount:${SERVICEACCOUNT_NAME:-}:AT-VLA-S01-042:INT-VLA-006" \
            "PVC 삭제 (DELETE):PVC:${PVC_NAME:-}:AT-VLA-S01-040:INT-VLA-003" \
            "PV 삭제 (DELETE):PV:${PV_NAME:-}:AT-VLA-S01-041:INT-VLA-004" \
            "Secret 삭제 (DELETE):Secret:${SECRET_NAME:-}:AT-VLA-S01-039:INT-VLA-002" \
            "ConfigMap 삭제 (DELETE):ConfigMap:${CONFIGMAP_NAME:-}:AT-VLA-S01-038:INT-VLA-001"
        do
            IFS=':' read -r tc_title resource_type resource_name at_id int_id custom_fn <<< "$item"
            ((phase_num++))
            vl_log_delete_tc_one "$tc_title" "$resource_type" "$resource_name" "$at_id" "$int_id" "$phase_num" "$custom_fn"
        done
    }
    if ! viola_ids_each_delete_run 1 _s1_delete_one_run; then
        echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
        return 1
    fi

    local duration _success=0
    duration=$(end_scenario_timer "$scenario_name")
    print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count" "$skip_count"
    [[ $failure_count -eq 0 ]] && _success=1
    unset VL_LOG_OMIT_API_STEP_FAIL
    finish_scenario_with_logging "$scenario_name" "$_success" 1
} 