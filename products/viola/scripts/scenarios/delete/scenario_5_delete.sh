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

_s5d_line() {
	local kind="$1" int_id="$2" at_id="$3" title="$4"
	case "$kind" in
		PASS) printf '  ✅ PASS | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		FAIL) printf '  ❌ FAIL | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		SKIP) printf '  ⚠️ SKIP | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
	esac
}

_s5d_fail() {
	local step_name="$1" http_code="$2" detail="$3" int_id="$4" at_id="$5" title="$6"
	((failure_count++))
	record_failure "$step_name" "$http_code" "$detail"
	if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" == "1" ]]; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
	else
		viola_parse_api_failure "$http_code" "${detail:-}"
		if declare -f _vl_log_api_emit_failure_block &>/dev/null; then
			_vl_log_api_emit_failure_block "$http_code" "$VIOLA_FAIL_RESULT_CODE" "$VIOLA_FAIL_SUCCESS" "$VIOLA_FAIL_RAW_MESSAGE"
		fi
	fi
	_s5d_line FAIL "$int_id" "$at_id" "$title"
}

# GET(무음) → DELETE. 결과: PASS/FAIL/SKIP | INT | AT | 제목
_s5d_one() {
	local tc_title="$1" resource_type="$2" resource_name="$3" at_id="$4" int_id="$5" phase_no="$6"
	local title="$tc_title"
	local step_delete="[${at_id}] ${title}"
	local api_endpoint check_response check_http_code check_response_body ts
	local saved_quiet="${VL_API_PRINT_QUIET:-}"

	((step_count++))
	vl_log_phase_header "${phase_no}.(${int_id}) ${title}"
	echo ""

	if [[ -z "$resource_name" ]]; then
		echo "  📄 확인 결과"
		viola_api_kv_line "message" "ids.env에 저장된 ID가 없어 삭제를 건너뜁니다."
		echo ""
		((skip_count++)) || true
		_s5d_line SKIP "$int_id" "$at_id" "$title"
		return 0
	fi

	if [[ "$resource_type" == "VerticalPodAutoscaler" ]]; then
		api_endpoint="/namespaces/$NAMESPACE/verticalpodautoscalers/$resource_name"
	else
		api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
	fi
	if [[ -z "$api_endpoint" ]]; then
		_s5d_fail "$step_delete" "422" "지원하지 않는 리소스 타입" "$int_id" "$at_id" "$title"
		return 1
	fi

	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_delete"
	ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	VL_API_PRINT_QUIET=1
	check_response=$(api_get_with_status "$api_endpoint" "$step_delete")
	parse_api_response "$check_response"
	if [[ -n "$saved_quiet" ]]; then
		VL_API_PRINT_QUIET="$saved_quiet"
	else
		unset VL_API_PRINT_QUIET
	fi
	check_http_code="$API_PARSE_HTTP_CODE"
	check_response_body="$API_PARSE_RESPONSE_BODY"

	if ! api_response_body_success "$check_response_body"; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		end_step_timer "$step_delete" >/dev/null || true
		echo "  📄 확인 결과"
		viola_api_kv_line "message" "조회된 리소스가 없어 삭제를 건너뜁니다."
		echo ""
		((skip_count++)) || true
		_s5d_line SKIP "$int_id" "$at_id" "$title"
		return 0
	fi

	record_step_result "$step_delete" "true" "$(end_step_timer "$step_delete")" "$check_http_code" "" "$ts"
	export VL_LOG_STEP_OPEN_DONE=1
	if [[ "$resource_type" == "VerticalPodAutoscaler" ]]; then
		if delete_vpa_multi_cluster "$resource_name" "$step_delete"; then
			((success_count++))
			_s5d_line PASS "$int_id" "$at_id" "$title"
			return 0
		fi
	elif delete_single_resource "$resource_type" "$resource_name" "$step_delete"; then
		((success_count++))
		_s5d_line PASS "$int_id" "$at_id" "$title"
		return 0
	fi
	((failure_count++))
	unset VL_LOG_API_FAIL_SUMMARY_DONE
	_s5d_line FAIL "$int_id" "$at_id" "$title"
	return 1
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

	local phase_num=0 item
	# tc_title:type:name:AT:INT — 의존성 역순 (VPA → Deployment)
	for item in \
		"VPA mode 설정 - Auto - VPA 리소스 삭제 (DELETE):VerticalPodAutoscaler:$VPA_AUTO_NAME:AT-VLA-S05-026:INT-VLA-057" \
		"VPA mode 설정 - Initial 삭제 (DELETE):VerticalPodAutoscaler:$VPA_INITIAL_NAME:AT-VLA-S05-027:INT-VLA-066" \
		"VPA mode 설정 - Off 삭제 (DELETE):VerticalPodAutoscaler:$VPA_OFF_NAME:AT-VLA-S05-029:INT-VLA-071" \
		"VPA mode 설정 - Auto - Deployment 삭제 (DELETE):Deployment:$DEPLOYMENT_AUTO_NAME:AT-VLA-S05-025:INT-VLA-056" \
		"VPA mode 설정 - Initial - VPA와 연결될 Deployment 삭제 (DELETE):Deployment:$DEPLOYMENT_INITIAL_NAME:AT-VLA-S05-028:INT-VLA-067" \
		"VPA mode 설정 - Off - VPA와 연결될 Deployment 삭제 (DELETE):Deployment:$DEPLOYMENT_OFF_NAME:AT-VLA-S05-030:INT-VLA-072"
	do
		local tc_title resource_type resource_name at_id int_id
		IFS=':' read -r tc_title resource_type resource_name at_id int_id <<< "$item"
		((phase_num++))
		_s5d_one "$tc_title" "$resource_type" "$resource_name" "$at_id" "$int_id" "$phase_num"
	done

	local duration _success=0
	duration=$(end_scenario_timer "$scenario_name")
	print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count" "$skip_count"
	[[ $failure_count -eq 0 ]] && _success=1
	unset VL_LOG_OMIT_API_STEP_FAIL
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
