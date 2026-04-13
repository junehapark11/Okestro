#!/bin/bash
# =============================================================================
# 시나리오 4: HPA 기반 오토스케일링 검증 - 리소스 삭제
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# =============================================================================
# HPA 삭제 (multi-cluster DELETE with body) 전용 함수
# - S4_TEMPLATE_DIR 사용: all_scenarios_delete에서 scenario_5와 함께 source 해도 충돌 없음
# =============================================================================

S4_TEMPLATE_DIR="${S4_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s4}"

delete_hpa_multi_cluster() {
    local hpa_name="$1"
    local step_name="$2"

    if [[ -z "$hpa_name" ]]; then
        echo "❌ HPA 이름이 지정되지 않았습니다."
        return 1
    fi

    # envsubst용 변수 준비
    export HPA_NAME="$hpa_name"
    export x_provider_id="$X_PROVIDER_ID"
    local body_json=$(envsubst < "$S4_TEMPLATE_DIR/hpa_delete.json")

    # 공통 API 직접 호출하여 일관된 출력 제공
    start_step_timer "$step_name"
    local api_response=$(api_delete_with_status "/multi-cluster/horizontalpodautoscalers" "$step_name" "$body_json")

    # 응답 파싱
    parse_api_response "$api_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"

    if [[ "$http_code" =~ ^(200|201|202|204)$ ]]; then
        # 가능하면 JSON 파싱, 없으면 기본 메시지 출력
        if command -v jq >/dev/null 2>&1 && echo "$response_body" | jq -e . >/dev/null 2>&1; then
            local success=$(echo "$response_body" | jq -r '.success // "true"')
            local result_code=$(echo "$response_body" | jq -r '.resultCode // "K0000"')
            local message=$(echo "$response_body" | jq -r '.message // "hpa delete success"')
            echo "  🗑️ DELETE 성공:"
            echo "    -> HTTP $http_code, success=$success, resultCode=$result_code"
            echo "    -> message=$message"
        else
            echo "  🗑️ DELETE 성공:"
            echo "    -> HTTP $http_code, success=true, resultCode=K0000"
            echo "    -> message=hpa delete success"
        fi
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        return 0
    else
        # 실패 처리 (all_scenarios_delete 등 호출부에서 LAST_FAILURE_* 수집 가능하도록 export)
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
# 시나리오 4 삭제 본문
# - HPA는 delete_hpa_multi_cluster 전용. CriticalPoint/Deployment는 scenario_common delete_single_resource 사용
# =============================================================================

scenario_4_autoscaling_delete() {
	local scenario_name="4. HPA 기반 오토스케일링 검증 - 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_4_delete" "delete"

	# 삭제 시나리오: CSV 없이 콘솔만 (TC_REPORT_CONSOLE_ONLY)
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

	# 시작 정보 표시
	echo "📋 삭제할 시나리오: $SCENARIO_NAME"
	echo "📋 리소스 접두사: $RESOURCE_PREFIX_NAME"
	echo ""
	echo "=================================================="
	echo ""

	# 공통 변수
	export NAMESPACE="$NAMESPACE"

	# 삭제 순서 (의존관계 고려: HPA -> CriticalPoint -> Deployment)
	# AT 는 lib/report/tc_registry/viola/s4_auto_mat.tsv 삭제 행(011~013)과 일치
	local resources_to_delete=()
	resources_to_delete+=(
		"1:HorizontalPodAutoscaler:$HPA_NAME"
		"2:CriticalPoint:$CRITICAL_POINT_NAME"
		"3:Deployment:$DEPLOYMENT_NAME"
	)

	for resource_info in "${resources_to_delete[@]}"; do
		local step_number="${resource_info%%:*}"
		local resource_type_info="${resource_info#*:}"
		local resource_type="${resource_type_info%%:*}"
		local resource_name="${resource_type_info##*:}"

		local at_suffix=""
		local res_label=""
		case "${step_number}:${resource_type}" in
			"1:HorizontalPodAutoscaler") at_suffix="012"; res_label="HPA" ;;
			"2:CriticalPoint") at_suffix="011"; res_label="CriticalPoint" ;;
			"3:Deployment") at_suffix="013"; res_label="Deployment" ;;
			*) at_suffix="000"; res_label="$resource_type" ;;
		esac
		local at_id="AT-VLA-S04-$at_suffix"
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
			echo -e "\n ${RED}❌ $step_number단계 $resource_type: 이름이 정의되지 않음${NC}\n "
			echo ""
			echo "--------------------------------------------------"
			echo ""
			continue
		fi

		echo "📋 $step_number단계: ${res_label} 삭제"

		((step_count++))

		local api_endpoint=""
		case "$resource_type" in
			HorizontalPodAutoscaler) api_endpoint="/namespaces/$NAMESPACE/horizontalpodautoscalers/$resource_name" ;;
			CriticalPoint) api_endpoint="/namespaces/$NAMESPACE/criticalpoints/$resource_name" ;;
			Deployment) api_endpoint="/namespaces/$NAMESPACE/deployments/$resource_name" ;;
			*)
				((failure_count++))
				record_failure "$resource_type 삭제" "422" "지원하지 않는 리소스 타입: $resource_type"
				echo -e "\n ${RED}❌ $step_number단계 지원하지 않는 리소스 타입: $resource_type${NC}\n "
				echo ""
				echo "--------------------------------------------------"
				echo ""
				continue
				;;
		esac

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

			if [[ "$resource_type" == "HorizontalPodAutoscaler" ]]; then
				if delete_hpa_multi_cluster "$resource_name" "$step_delete"; then
					((success_count++))
					echo -e "\n ${GREEN}✅ $step_number단계 ${res_label} 삭제 완료: $resource_name${NC}\n "
				else
					((failure_count++))
					echo -e "\n ${RED}❌ $step_number단계 ${res_label} 삭제 실패: $resource_name${NC}\n "
				fi
			elif delete_single_resource "$resource_type" "$resource_name" "$step_delete"; then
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
			[[ -z "$error_message" || "$error_message" == "null" ]] && error_message="$resource_type가 존재하지 않음"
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


