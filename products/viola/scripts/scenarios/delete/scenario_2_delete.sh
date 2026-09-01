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
    export VL_LOG_OMIT_API_STEP_FAIL=1

    unset TC_REPORT_CONSOLE_ONLY TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR \
        TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV

    _s2_delete_one_run() {
        vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

        local phase_num=0 item tc_title resource_type resource_name at_id int_id
        for item in \
            "PVC 삭제 (StatefulSet용) (DELETE):PVC:${PVC1_NAME:-}:AT-VLA-S02-031:INT-VLA-029" \
            "PVC 삭제 (StatefulSet용) (DELETE):PVC:${PVC2_NAME:-}:AT-VLA-S02-031:INT-VLA-029" \
            "Job 삭제 - 오류 동작 (DELETE):Job:${JOB2_NAME:-}:AT-VLA-S02-027:INT-VLA-026" \
            "Job 삭제 - 정상동작 (DELETE):Job:${JOB1_NAME:-}:AT-VLA-S02-026:INT-VLA-025" \
            "CronJob 스케줄 삭제 (DELETE):CronJob:${CRONJOB_NAME:-}:AT-VLA-S02-025:INT-VLA-022" \
            "StatefulSet 삭제 (DELETE):StatefulSet:${STATEFULSET_NAME:-}:AT-VLA-S02-030:INT-VLA-029" \
            "DaemonSet 삭제 (DELETE):DaemonSet:${DAEMONSET_NAME:-}:AT-VLA-S02-028:INT-VLA-027" \
            "PV 삭제 (StatefulSet용) (DELETE):PV:${PV2_NAME:-}:AT-VLA-S02-029:INT-VLA-028" \
            "PV 삭제 (StatefulSet용) (DELETE):PV:${PV1_NAME:-}:AT-VLA-S02-029:INT-VLA-028"
        do
            IFS=':' read -r tc_title resource_type resource_name at_id int_id <<< "$item"
            ((phase_num++))
            vl_log_delete_tc_one "$tc_title" "$resource_type" "$resource_name" "$at_id" "$int_id" "$phase_num"
        done
    }
    if ! viola_ids_each_delete_run 2 _s2_delete_one_run; then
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
