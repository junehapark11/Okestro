#!/bin/bash
# =============================================================================
# 시나리오 5: VPA 기반 오토스케일링 검증 - 리소스 삭제
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# S5_TEMPLATE_DIR 사용: all_scenarios_delete에서 scenario_4와 함께 source 해도 충돌 없음
S5_TEMPLATE_DIR="${S5_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s5}"

# =============================================================================
# VPA 삭제 (multi-cluster DELETE with body) 전용 함수
# =============================================================================

delete_vpa_multi_cluster() {
	local vpa_name="$1"
	local step_name="$2"

	if [[ -z "$vpa_name" ]]; then
		echo "❌ VPA 이름이 지정되지 않았습니다."
		return 1
	fi

	# envsubst용 변수 준비
	export VPA_NAME="$vpa_name"
	export x_provider_id="$X_PROVIDER_ID"
	local body_json=$(envsubst < "$S5_TEMPLATE_DIR/vpa_delete.json")

	start_step_timer "$step_name"
	local api_response=$(api_delete_with_status "/multi-cluster/verticalpodautoscalers" "$step_name" "$body_json")

	parse_api_response "$api_response"
	local http_code="$API_PARSE_HTTP_CODE"
	local response_body="$API_PARSE_RESPONSE_BODY"

	if [[ "$http_code" =~ ^(200|201|202|204)$ ]]; then
		if command -v jq >/dev/null 2>&1 && echo "$response_body" | jq -e . >/dev/null 2>&1; then
			local success=$(echo "$response_body" | jq -r '.success // "true"')
			local result_code=$(echo "$response_body" | jq -r '.resultCode // "K0000"')
			local message=$(echo "$response_body" | jq -r '.message // "vpa delete success"')
			echo "  🗑️ DELETE 성공: HTTP $http_code, success=$success, resultCode=$result_code, message=$message"
		else
			echo "  🗑️ DELETE 성공: HTTP $http_code, success=true, resultCode=K0000, message=vpa delete success"
		fi
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 0
	else
		local display_msg="$response_body"
		if command -v jq >/dev/null 2>&1 && echo "$response_body" | jq -e . >/dev/null 2>&1; then
			display_msg=$(echo "$response_body" | jq -r '.message // "Unknown error"')
		fi
		export LAST_FAILURE_HTTP_CODE="$http_code"
		export LAST_FAILURE_MESSAGE="$display_msg"
		echo "  ❌ DELETE 실패: HTTP $http_code"
		echo "    -> $display_msg"
		record_failure "$step_name" "$http_code" "$display_msg"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$display_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 1
	fi
}

# =============================================================================
# 시나리오 5 삭제 본문
# - VPA는 delete_vpa_multi_cluster 전용. Deployment는 scenario_common delete_single_resource 사용
# =============================================================================

scenario_5_vpa_autoscaling_delete() {
	local scenario_name="5. VPA 기반 오토스케일링 검증 - 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_5_delete" "delete"

	# 리소스 ID 로드
	if ! load_resource_ids; then
		echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
		return 1
	fi

	# 시작 정보 표시
	echo "📋 삭제할 시나리오: $SCENARIO_NAME"
	echo "📋 리소스 접두사: $RESOURCE_PREFIX_NAME"
	echo ""
	echo "=================================================="
	echo ""

	# 공통 변수
	export NAMESPACE="$NAMESPACE"

	# 삭제 순서 (VPA 3종 -> Deployment 3종)
	local resources_to_delete=()
	resources_to_delete+=(
		"1:VerticalPodAutoscaler:$VPA_AUTO_NAME"
		"2:VerticalPodAutoscaler:$VPA_INITIAL_NAME"
		"3:VerticalPodAutoscaler:$VPA_OFF_NAME"
		"4:Deployment:$DEPLOYMENT_AUTO_NAME"
		"5:Deployment:$DEPLOYMENT_INITIAL_NAME"
		"6:Deployment:$DEPLOYMENT_OFF_NAME"
	)

	# 그룹 판정 플래그 (총 6단계)
	local stage_ok=(true true true true true true)

	for resource_info in "${resources_to_delete[@]}"; do
		local step_number="${resource_info%%:*}"
		local resource_type_info="${resource_info#*:}"
		local resource_type="${resource_type_info%%:*}"
		local resource_name="${resource_type_info##*:}"

		((step_count++))

		if [[ -z "$resource_name" ]]; then
			((failure_count++))
			record_failure "$resource_type 삭제" "422" "리소스 이름이 정의되지 않음: $resource_type"
			echo "❌ ${step_number}단계 $resource_type: 이름이 정의되지 않음"
			stage_ok[$((step_number-1))]=false
			echo ""
			echo "--------------------------------------------------"
			echo ""
			continue
		fi

		echo "📋 ${step_number}단계: $resource_type 삭제"

		# 존재 확인용 엔드포인트 계산
		local api_endpoint=""
		case "$resource_type" in
			VerticalPodAutoscaler) api_endpoint="/namespaces/$NAMESPACE/verticalpodautoscalers/$resource_name" ;;
			Deployment) api_endpoint="/namespaces/$NAMESPACE/deployments/$resource_name" ;;
			*)
				((failure_count++))
				record_failure "$resource_type 삭제" "" "지원하지 않는 리소스 타입: $resource_type"
				echo "❌ ${step_number}단계 지원하지 않는 리소스 타입: $resource_type"
				echo ""
				echo "--------------------------------------------------"
				echo ""
				continue
				;;
		esac

		# 리소스 존재 확인
		local check_response=$(api_get_with_status "$api_endpoint" "$resource_type 존재 확인")
		parse_api_response "$check_response"
		local check_http_code="$API_PARSE_HTTP_CODE"
		local check_response_body="$API_PARSE_RESPONSE_BODY"
		local check_success_field=$(echo "$check_response_body" | jq -r '.success // empty' 2>/dev/null)

		if [[ "$check_success_field" == "true" ]]; then
			if [[ "$resource_type" == "VerticalPodAutoscaler" ]]; then
				if delete_vpa_multi_cluster "$resource_name" "VPA 삭제"; then
					((success_count++))
					echo "✅ ${step_number}단계 $resource_type 삭제 완료: $resource_name"
				else
					((failure_count++))
					echo "❌ ${step_number}단계 $resource_type 삭제 실패: $resource_name"
					echo "  >> DELETE 실패: HTTP $LAST_FAILURE_HTTP_CODE: $LAST_FAILURE_MESSAGE"
					stage_ok[$((step_number-1))]=false
				fi
			elif delete_single_resource "$resource_type" "$resource_name"; then
				((success_count++))
				echo "✅ ${step_number}단계 $resource_type 삭제 완료: $resource_name"
			else
				((failure_count++))
				echo "❌ ${step_number}단계 $resource_type 삭제 실패: $resource_name"
				echo "  >> DELETE 실패: HTTP $LAST_FAILURE_HTTP_CODE: $LAST_FAILURE_MESSAGE"
				stage_ok[$((step_number-1))]=false
			fi
		else
			((failure_count++))
			local error_message=$(echo "$check_response_body" | jq -r '.message // empty' 2>/dev/null)
			[[ -z "$error_message" || "$error_message" == "null" ]] && error_message="$resource_type가 존재하지 않음"
			record_failure "$resource_type 삭제" "$check_http_code" "$error_message"
			echo "❌ ${step_number}단계 $resource_type가 존재하지 않음: $resource_name"
			echo "  >> GET 확인 실패: HTTP $check_http_code: $error_message"
			stage_ok[$((step_number-1))]=false
		fi

		echo ""
		echo "--------------------------------------------------"
		echo ""
	done

	# 그룹 집계
	local grouped_total=${#resources_to_delete[@]}
	local grouped_success=0
	for ((i=0; i<grouped_total; i++)); do
		[[ "${stage_ok[$i]}" == true ]] && ((grouped_success++))
	done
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



