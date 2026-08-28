#!/bin/bash
# =============================================================================
# 시나리오 5: VPA 기반 오토스케일링 검증 - 리소스 삭제
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

# all_scenarios_delete에서 scenario_4와 함께 source 해도 충돌 없도록 별도 경로
S5_TEMPLATE_DIR="${S5_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s5}"

delete_vpa_multi_cluster() {
	local vpa_name="$1" step_name="$2" body_json
	export VPA_NAME="$vpa_name"
	export x_provider_id="$X_PROVIDER_ID"
	body_json=$(envsubst < "$S5_TEMPLATE_DIR/vpa_delete.json")
	delete_multi_cluster_with_body "/multi-cluster/verticalpodautoscalers" "$body_json" "$step_name" "$vpa_name" "VPA"
}

scenario_5_vpa_autoscaling_delete() {
	local scenario_name="5. VPA 기반 오토스케일링 검증 - 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_5_delete" "delete"
	export VL_LOG_OMIT_API_STEP_FAIL=1

	unset TC_REPORT_CONSOLE_ONLY TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR \
		TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV

	if ! load_resource_ids 5; then
		echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
		return 1
	fi

	vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

	local phase_num=0 item tc_title resource_type resource_name at_id int_id custom_fn
	# tc_title:type:name:AT:INT[:custom_fn] — 의존성 역순 (VPA → Deployment)
	for item in \
		"VPA mode 설정 - Auto - VPA 리소스 삭제 (DELETE):VerticalPodAutoscaler:${VPA_AUTO_NAME:-}:AT-VLA-S05-026:INT-VLA-057:delete_vpa_multi_cluster" \
		"VPA mode 설정 - Initial 삭제 (DELETE):VerticalPodAutoscaler:${VPA_INITIAL_NAME:-}:AT-VLA-S05-027:INT-VLA-066:delete_vpa_multi_cluster" \
		"VPA mode 설정 - Off 삭제 (DELETE):VerticalPodAutoscaler:${VPA_OFF_NAME:-}:AT-VLA-S05-029:INT-VLA-071:delete_vpa_multi_cluster" \
		"VPA mode 설정 - Auto - Deployment 삭제 (DELETE):Deployment:${DEPLOYMENT_AUTO_NAME:-}:AT-VLA-S05-025:INT-VLA-056" \
		"VPA mode 설정 - Initial - VPA와 연결될 Deployment 삭제 (DELETE):Deployment:${DEPLOYMENT_INITIAL_NAME:-}:AT-VLA-S05-028:INT-VLA-067" \
		"VPA mode 설정 - Off - VPA와 연결될 Deployment 삭제 (DELETE):Deployment:${DEPLOYMENT_OFF_NAME:-}:AT-VLA-S05-030:INT-VLA-072"
	do
		IFS=':' read -r tc_title resource_type resource_name at_id int_id custom_fn <<< "$item"
		((phase_num++))
		vl_log_delete_tc_one "$tc_title" "$resource_type" "$resource_name" "$at_id" "$int_id" "$phase_num" "$custom_fn"
	done

	local duration _success=0
	duration=$(end_scenario_timer "$scenario_name")
	print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count" "$skip_count"
	[[ $failure_count -eq 0 ]] && _success=1
	unset VL_LOG_OMIT_API_STEP_FAIL
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
