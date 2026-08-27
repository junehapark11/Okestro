#!/bin/bash
# =============================================================================
# 시나리오 3: 네트워킹 및 서비스 자동화 - 리소스 삭제
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

_s3d_line() {
	local kind="$1" int_id="$2" at_id="$3" title="$4"
	case "$kind" in
		PASS) printf '  ✅ PASS | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		FAIL) printf '  ❌ FAIL | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		SKIP) printf '  ⚠️ SKIP | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
	esac
}

_s3d_fail() {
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
	_s3d_line FAIL "$int_id" "$at_id" "$title"
}

# GET(무음) → DELETE. 결과: PASS/FAIL/SKIP | INT | AT | 제목
_s3d_one() {
	local tc_title="$1" resource_type="$2" resource_name="$3" at_id="$4" int_id="$5" phase_no="$6"
	local title="$tc_title"
	local step_delete="[${at_id}] ${title}"
	local api_endpoint check_response check_http_code check_response_body ts msg

	((step_count++))
	vl_log_phase_header "${phase_no}.(${int_id}) ${title}"
	echo ""

	if [[ -z "$resource_name" ]]; then
		echo "  📄 확인 결과"
		viola_api_kv_line "message" "ids.env에 저장된 ID가 없어 삭제를 건너뜁니다."
		echo ""
		((skip_count++)) || true
		_s3d_line SKIP "$int_id" "$at_id" "$title"
		return 0
	fi

	api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
	if [[ -z "$api_endpoint" ]]; then
		_s3d_fail "$step_delete" "422" "지원하지 않는 리소스 타입" "$int_id" "$at_id" "$title"
		return 1
	fi

	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_delete"
	ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	check_response=$(api_get_with_status "$api_endpoint" "$step_delete")
	parse_api_response "$check_response"
	check_http_code="$API_PARSE_HTTP_CODE"
	check_response_body="$API_PARSE_RESPONSE_BODY"

	if ! api_response_body_success "$check_response_body"; then
		msg=$(echo "$check_response_body" | jq -r '.message // empty' 2>/dev/null)
		[[ -z "$msg" || "$msg" == "null" ]] && msg="${resource_type}가 존재하지 않음"
		record_step_result "$step_delete" "false" "$(end_step_timer "$step_delete")" "$check_http_code" "$check_response_body" "$ts"
		_s3d_fail "$step_delete" "$check_http_code" "$msg" "$int_id" "$at_id" "$title"
		return 1
	fi

	record_step_result "$step_delete" "true" "$(end_step_timer "$step_delete")" "$check_http_code" "" "$ts"
	export VL_LOG_STEP_OPEN_DONE=1
	if delete_single_resource "$resource_type" "$resource_name" "$step_delete"; then
		((success_count++))
		_s3d_line PASS "$int_id" "$at_id" "$title"
		return 0
	fi
	((failure_count++))
	unset VL_LOG_API_FAIL_SUMMARY_DONE
	_s3d_line FAIL "$int_id" "$at_id" "$title"
	return 1
}

scenario_3_network_resources_delete() {
	local scenario_name="3. 네트워크 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_3_delete" "delete"
	export VL_LOG_OMIT_API_STEP_FAIL=1

	unset TC_REPORT_CONSOLE_ONLY TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR \
		TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV

	if ! load_resource_ids 3; then
		echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
		return 1
	fi

	vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

	local phase_num=0
	# tc_title:type:name:AT:INT — 의존성 역순
	local item
	for item in \
		"NetworkPolicy(Ingress) 삭제 (DELETE):NetworkPolicy(Ingress):$NETWORK_POLICY_INGRESS_NAME:AT-VLA-S03-031:INT-VLA-040" \
		"NetworkPolicy(Egress) 삭제 (DELETE):NetworkPolicy(Egress):$NETWORK_POLICY_EGRESS_NAME:AT-VLA-S03-032:INT-VLA-041" \
		"Ingress 삭제 (DELETE):Ingress:$INGRESS_NAME:AT-VLA-S03-028:INT-VLA-036" \
		"nginx Service(NodePort) 삭제 (DELETE):Service:$SERVICE_1_NAME:AT-VLA-S03-026:INT-VLA-032" \
		"nginx Service(NodePort) 삭제 (DELETE):Service:$SERVICE_2_NAME:AT-VLA-S03-026:INT-VLA-032" \
		"검증용 Service(NodePort) 삭제 (DELETE):Service:$SERVICE_3_NAME:AT-VLA-S03-030:INT-VLA-039" \
		"nginx Deployment 삭제 (DELETE):Deployment:$DEPLOYMENT_1_NAME:AT-VLA-S03-025:INT-VLA-031" \
		"nginx Deployment 삭제 (DELETE):Deployment:$DEPLOYMENT_2_NAME:AT-VLA-S03-025:INT-VLA-031" \
		"검증용 Deployment 삭제 (DELETE):Deployment:$DEPLOYMENT_3_NAME:AT-VLA-S03-029:INT-VLA-039" \
		"TLS Secret 삭제 (DELETE):Secret:$SECRET_NAME:AT-VLA-S03-027:INT-VLA-035"
	do
		local tc_title resource_type resource_name at_id int_id
		IFS=':' read -r tc_title resource_type resource_name at_id int_id <<< "$item"
		((phase_num++))
		_s3d_one "$tc_title" "$resource_type" "$resource_name" "$at_id" "$int_id" "$phase_num"
	done

	local duration _success=0
	duration=$(end_scenario_timer "$scenario_name")
	print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count" "$skip_count"
	[[ $failure_count -eq 0 ]] && _success=1
	unset VL_LOG_OMIT_API_STEP_FAIL
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
