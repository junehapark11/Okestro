#!/bin/bash
# =============================================================================
# 시나리오 3: 네트워킹 및 서비스 자동화 - 리소스 삭제
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

scenario_3_network_resources_delete() {
	local scenario_name="3. 네트워크 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_3_delete" "delete"
	export VL_LOG_OMIT_API_STEP_FAIL=1

	unset TC_REPORT_CONSOLE_ONLY TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR \
		TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV

	_s3_delete_one_run() {
		vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

		local phase_num=0 item tc_title resource_type resource_name at_id int_id
		for item in \
			"NetworkPolicy(Ingress) 삭제 (DELETE):NetworkPolicy(Ingress):$NETWORK_POLICY_INGRESS_NAME:AT-VLA-S03-030:INT-VLA-040" \
			"NetworkPolicy(Egress) 삭제 (DELETE):NetworkPolicy(Egress):$NETWORK_POLICY_EGRESS_NAME:AT-VLA-S03-031:INT-VLA-041" \
			"Ingress 삭제 (DELETE):Ingress:$INGRESS_NAME:AT-VLA-S03-027:INT-VLA-036" \
			"nginx Service(NodePort) 삭제 (DELETE):Service:$SERVICE_1_NAME:AT-VLA-S03-025:INT-VLA-032" \
			"nginx Service(NodePort) 삭제 (DELETE):Service:$SERVICE_2_NAME:AT-VLA-S03-025:INT-VLA-032" \
			"검증용 Service(NodePort) 삭제 (DELETE):Service:$SERVICE_3_NAME:AT-VLA-S03-029:INT-VLA-039" \
			"nginx Deployment 삭제 (DELETE):Deployment:$DEPLOYMENT_1_NAME:AT-VLA-S03-024:INT-VLA-031" \
			"nginx Deployment 삭제 (DELETE):Deployment:$DEPLOYMENT_2_NAME:AT-VLA-S03-024:INT-VLA-031" \
			"검증용 Deployment 삭제 (DELETE):Deployment:$DEPLOYMENT_3_NAME:AT-VLA-S03-028:INT-VLA-039" \
			"TLS Secret 삭제 (DELETE):Secret:$SECRET_NAME:AT-VLA-S03-026:INT-VLA-035"
		do
			IFS=':' read -r tc_title resource_type resource_name at_id int_id <<< "$item"
			((phase_num++))
			vl_log_delete_tc_one "$tc_title" "$resource_type" "$resource_name" "$at_id" "$int_id" "$phase_num"
		done
	}
	if ! viola_ids_each_delete_run 3 _s3_delete_one_run; then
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
