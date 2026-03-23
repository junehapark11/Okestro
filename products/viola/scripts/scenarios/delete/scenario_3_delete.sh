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
	resources_to_delete+=(
		"1-1:NetworkPolicy(Ingress):$NETWORK_POLICY_INGRESS_NAME"
		"1-2:NetworkPolicy(Egress):$NETWORK_POLICY_EGRESS_NAME"
		"2-1:Ingress:$INGRESS_NAME"
		"3-1:Service:$SERVICE_1_NAME"
		"3-2:Service:$SERVICE_2_NAME"
		"3-3:Service:$SERVICE_3_NAME"
		"4-1:Deployment:$DEPLOYMENT_1_NAME"
		"4-2:Deployment:$DEPLOYMENT_2_NAME"
		"4-3:Deployment:$DEPLOYMENT_3_NAME"
		"5-1:Secret:$SECRET_NAME"
	)

	# 리소스 삭제 실행 (시나리오 2와 동일한 상세 포맷)
	# 그룹 판정 플래그 (총 5단계)
	local stage1_ok=true   # 1-1, 1-2: NetworkPolicy Ingress/Egress
	local stage2_ok=true   # 2-1: Ingress
	local stage3_ok=true   # 3-1, 3-2, 3-3: Services
	local stage4_ok=true   # 4-1, 4-2, 4-3: Deployments
	local stage5_ok=true   # 5-1: Secret

	for resource_info in "${resources_to_delete[@]}"; do
		local step_number="${resource_info%%:*}"
		local resource_type_info="${resource_info#*:}"
		local resource_type="${resource_type_info%%:*}"
		local resource_name="${resource_type_info##*:}"

		# 모든 단계를 카운트
		((step_count++))

		# 리소스 이름 검증
		if [[ -z "$resource_name" ]]; then
			((failure_count++))
			record_failure "$resource_type 삭제" "422" "리소스 이름이 정의되지 않음: $resource_type"
			echo "❌ $step_number단계 $resource_type: 이름이 정의되지 않음"
			case "$step_number" in
				1-*) stage1_ok=false ;;
				2-*) stage2_ok=false ;;
				3-*) stage3_ok=false ;;
				4-*) stage4_ok=false ;;
				5-*) stage5_ok=false ;;
			esac
			echo ""
			echo "--------------------------------------------------"
			echo ""
			continue
		fi

		echo "📋 $step_number단계: $resource_type 삭제"

		local api_endpoint
		api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
		if [[ -z "$api_endpoint" ]]; then
			((failure_count++))
			record_failure "$resource_type 삭제" "" "지원하지 않는 리소스 타입: $resource_type"
			echo "❌ $step_number단계 지원하지 않는 리소스 타입: $resource_type"
			echo ""
			echo "--------------------------------------------------"
			echo ""
			continue
		fi

		# 리소스 존재 확인
		local check_response=$(api_get_with_status "$api_endpoint" "$resource_type 존재 확인")
		parse_api_response "$check_response"
		local check_http_code="$API_PARSE_HTTP_CODE"
		local check_response_body="$API_PARSE_RESPONSE_BODY"
		local check_success_field=$(echo "$check_response_body" | jq -r '.success // empty' 2>/dev/null)

		if [[ "$check_success_field" == "true" ]]; then
			# 삭제 수행
			if delete_single_resource "$resource_type" "$resource_name"; then
				((success_count++))
				echo "✅ $step_number단계 $resource_type 삭제 완료: $resource_name"
			else
				((failure_count++))
				echo "❌ $step_number단계 $resource_type 삭제 실패: $resource_name"
				echo "  >> DELETE 실패:"
				echo "  -> HTTP $LAST_FAILURE_HTTP_CODE: $LAST_FAILURE_MESSAGE"
				case "$step_number" in
					1-*) stage1_ok=false ;;
					2-*) stage2_ok=false ;;
					3-*) stage3_ok=false ;;
					4-*) stage4_ok=false ;;
					5-*) stage5_ok=false ;;
				esac
			fi
		else
			((failure_count++))
			local error_message=$(echo "$check_response_body" | jq -r '.message // empty' 2>/dev/null)
			[[ -z "$error_message" || "$error_message" == "null" ]] && error_message="$resource_type가 존재하지 않음"
			record_failure "$resource_type 삭제" "$check_http_code" "$error_message"
			echo "❌ $step_number단계 $resource_type가 존재하지 않음: $resource_name"
			echo "  >> GET 확인 실패:"
			echo "  -> HTTP $check_http_code: $error_message"
			case "$step_number" in
				1-*) stage1_ok=false ;;
				2-*) stage2_ok=false ;;
				3-*) stage3_ok=false ;;
				4-*) stage4_ok=false ;;
				5-*) stage5_ok=false ;;
			esac
		fi

		# 구분선 출력
		echo ""
		echo "--------------------------------------------------"
		echo ""
	done

	# 그룹별 집계로 최종 성공/실패 계산 (총 5단계)
	local grouped_total=5
	local grouped_success=0
	[[ "$stage1_ok" == true ]] && ((grouped_success++))
	[[ "$stage2_ok" == true ]] && ((grouped_success++))
	[[ "$stage3_ok" == true ]] && ((grouped_success++))
	[[ "$stage4_ok" == true ]] && ((grouped_success++))
	[[ "$stage5_ok" == true ]] && ((grouped_success++))
	local grouped_failure=$((grouped_total - grouped_success))

	# 요약
	local scenario_duration=$(end_scenario_timer "$scenario_name")
	local timestamp_scenario=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	record_scenario_result "$scenario_name" "$success_count" "$step_count" "$scenario_duration" "$timestamp_scenario"

	print_scenario_result "$scenario_name" "$scenario_duration" "$grouped_total" "$grouped_success" "$grouped_failure"

	local _success=0
	[[ $grouped_failure -eq 0 ]] && _success=1
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
