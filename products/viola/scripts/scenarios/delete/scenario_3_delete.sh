#!/bin/bash
# =============================================================================
# 시나리오 3: 네트워킹 및 서비스 자동화 - 리소스 삭제
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# =============================================================================
# 삭제 함수
# =============================================================================

delete_np() {
	local name="$1"
	local step_name="$2"
	start_step_timer "$step_name"
	if call_api_delete_with_parsing "/namespaces/$NAMESPACE/networkpolicies/$name" "$step_name" "$name"; then
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 0
	else
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 1
	fi
}

delete_ingress() {
	local name="$1"
	local step_name="$2"
	start_step_timer "$step_name"
	if call_api_delete_with_parsing "/namespaces/$NAMESPACE/ingresses/$name" "$step_name" "$name"; then
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 0
	else
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 1
	fi
}

delete_secret() {
	local name="$1"
	local step_name="$2"
	start_step_timer "$step_name"
	if call_api_delete_with_parsing "/namespaces/$NAMESPACE/secrets/$name" "$step_name" "$name"; then
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 0
	else
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 1
	fi
}

delete_service() {
	local name="$1"
	local step_name="$2"
	start_step_timer "$step_name"
	if call_api_delete_with_parsing "/namespaces/$NAMESPACE/services/$name" "$step_name" "$name"; then
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 0
	else
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 1
	fi
}

delete_deployment() {
	local name="$1"
	local step_name="$2"
	start_step_timer "$step_name"
	if call_api_delete_with_parsing "/namespaces/$NAMESPACE/deployments/$name" "$step_name" "$name"; then
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 0
	else
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 1
	fi
}

# =============================================================================
# 네트워킹 및 서비스 자동화 삭제 시나리오
# =============================================================================

# =============================================================================
# 시나리오 3 삭제 본문
# - get_delete_endpoint, delete_single_resource 는 scenario_common.sh 제공
# =============================================================================

scenario_3_network_resources_delete() {
	local scenario_name="3. 네트워크 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_3_delete" "delete"

	# 삭제 시나리오: scenario_1_delete 와 동일 — CSV 없이 콘솔만 (TC_REPORT_CONSOLE_ONLY)
	if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
		export TC_REPORT_CONSOLE_ONLY=1
		unset TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV
	else
		unset TC_REPORT_CONSOLE_ONLY
	fi

	# 리소스 ID 로드
	if ! load_resource_ids; then
		echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
		return 1
	fi

	# 시작 정보 표시 (시나리오 1/2 포맷 정렬)
	echo "📋 삭제할 시나리오: $SCENARIO_NAME"
	echo "📋 리소스 접두사: $RESOURCE_PREFIX_NAME"
	echo ""
	echo "=================================================="
	echo ""

	# 공통 변수
	export NAMESPACE="$NAMESPACE"

	# 삭제 순서 배열 (시나리오 2 스타일)
	# 형식: "단계번호:리소스타입:리소스명"
	local resources_to_delete=()
	# 세 번째 필드 앞 타입은 get_delete_endpoint / delete_single_resource 가 인식하는 API 타입만 (Service, Deployment, …)
	resources_to_delete+=(
		"1:NetworkPolicy(Ingress):$NETWORK_POLICY_INGRESS_NAME"
		"2:NetworkPolicy(Egress):$NETWORK_POLICY_EGRESS_NAME"
		"3:Ingress:$INGRESS_NAME"
		"4:Service:$SERVICE_1_NAME"
		"5:Service:$SERVICE_2_NAME"
		"6:Service:$SERVICE_3_NAME"
		"7:Deployment:$DEPLOYMENT_1_NAME"
		"8:Deployment:$DEPLOYMENT_2_NAME"
		"9:Deployment:$DEPLOYMENT_3_NAME"
		"10:Secret:$SECRET_NAME"
	)

	# 리소스 삭제 실행 — (step_number-1) GET → (step_number-2) DELETE
	# AT 접미사는 lib/report/tc_registry/viola/s3_auto_mat.tsv 삭제 행과 일치해야 📊 TC 이름이 맞음
	for resource_info in "${resources_to_delete[@]}"; do
		local step_number="${resource_info%%:*}"
		local resource_type_info="${resource_info#*:}"
		local resource_type="${resource_type_info%%:*}"
		local resource_name="${resource_type_info##*:}"

		# AT 매핑: S03 는 동일 타입이 여러 번 나와 "${step_number}:${resource_type}" 복합 키
		local at_suffix=""
		local res_label=""
		case "${step_number}:${resource_type}" in
			"1:NetworkPolicy(Ingress)") at_suffix="031"; res_label="NetworkPolicy(Ingress)" ;;
			"2:NetworkPolicy(Egress)")  at_suffix="032"; res_label="NetworkPolicy(Egress)" ;;
			"3:Ingress")               at_suffix="028"; res_label="Ingress" ;;
			"4:Service")                at_suffix="026"; res_label="Service(NodePort) 1" ;;
			"5:Service")                at_suffix="026"; res_label="Service(NodePort) 2" ;;
			"6:Service")                at_suffix="030"; res_label="Service(NodePort) 3" ;;
			"7:Deployment")            at_suffix="025"; res_label="Deployment 1" ;;
			"8:Deployment")            at_suffix="025"; res_label="Deployment 2" ;;
			"9:Deployment")            at_suffix="029"; res_label="Deployment 3" ;;
			"10:Secret")                 at_suffix="027"; res_label="Secret" ;;
			*)                           at_suffix="000"; res_label="$resource_type" ;;
		esac
		local at_id="AT-VLA-S03-$at_suffix"
		local tc_id=""
		if viola_tc_lookup_at "$at_id"; then
			tc_id="$VIOLA_TC_LOOKUP_TC_ID"
		fi
		local tc_paren=""
		[[ -n "$tc_id" ]] && tc_paren="(${tc_id}) "
		local step_get="${step_number}-1. ${tc_paren}[$at_id] ${res_label} 삭제 전 존재 확인 (GET)"
		local step_delete="${step_number}-2. ${tc_paren}[$at_id] ${res_label} 삭제 (DELETE)"

		if [[ -z "$resource_name" ]]; then
			((failure_count++))
			record_failure "$resource_type 삭제" "422" "리소스 이름이 정의되지 않음: $resource_type"
			echo -e "\n ${RED}❌ $step_number단계 $resource_type: 이름이 정의되지 않음${NC}\n 	"
			echo ""
			echo "--------------------------------------------------"
			echo ""
			continue
		fi

		echo "📋 $step_number단계: ${res_label} 삭제"

		((step_count++))

		local api_endpoint
		api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
		if [[ -z "$api_endpoint" ]]; then
			((failure_count++))
			record_failure "$resource_type 삭제" "422" "지원하지 않는 리소스 타입: $resource_type"
			echo -e "\n ${RED}❌ $step_number단계 지원하지 않는 리소스 타입: $resource_type${NC}\n 	"
			echo ""
			echo "--------------------------------------------------"
			echo ""
			continue
		fi

		local timestamp_get
		timestamp_get=$(date '+%Y-%m-%d %H:%M:%S.%3N')
		start_step_timer "$step_get"
		local check_response
		check_response=$(api_get_with_status "$api_endpoint" "$step_get")
		parse_api_response "$check_response"
		local check_http_code="$API_PARSE_HTTP_CODE"
		local check_response_body="$API_PARSE_RESPONSE_BODY"
		local check_success_field
		check_success_field=$(echo "$check_response_body" | jq -r '.success // empty' 2>/dev/null)

		if [[ "$check_success_field" == "true" ]]; then
			vl_http_echo_step_line "$step_get"
			echo "  📥 GET 성공 -> ${res_label} 삭제 전 존재 확인 완료 "
			record_step_result "$step_get" "true" "$(end_step_timer "$step_get")" "$check_http_code" "" "$timestamp_get"
			echo ""

			if delete_single_resource "$resource_type" "$resource_name" "$step_delete"; then
				((success_count++))
				echo -e "\n ${GREEN}✅ $step_number단계 ${res_label} 삭제 완료: $resource_name${NC}\n "
			else
				((failure_count++))
				echo -e "\n ${RED}❌ $step_number단계 ${res_label} 삭제 실패: $resource_name${NC}\n "
			fi
		else
			((failure_count++))
			vl_http_echo_step_line "$step_get"
			record_step_result "$step_get" "false" "$(end_step_timer "$step_get")" "$check_http_code" "$check_response_body" "$timestamp_get"
			local error_message
			error_message=$(echo "$check_response_body" | jq -r '.message // empty' 2>/dev/null)
			if [[ -z "$error_message" || "$error_message" == "null" ]]; then
				error_message="$resource_type가 존재하지 않음"
			fi
			record_failure "$step_get" "$check_http_code" "$error_message"
			echo -e "\n ${RED}❌ $step_number단계 $resource_type가 존재하지 않음: $resource_name${NC}\n "
		fi

		echo ""
		echo "--------------------------------------------------"
		echo ""
	done

	local scenario_duration
	scenario_duration=$(end_scenario_timer "$scenario_name")

	print_scenario_result "$scenario_name" "$scenario_duration" "$step_count" "$success_count" "$failure_count"

	unset TC_REPORT_CONSOLE_ONLY

	local _success=0
	[[ $failure_count -eq 0 ]] && _success=1
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
