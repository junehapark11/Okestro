#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 10: GPU 사용하는 Pod 부하 확인 (Delete)
# =============================================================================
# AT/INT/tc_name 매핑: report/tc_registry/viola/s10_auto_mat.tsv

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

# 템플릿 디렉토리
TEMPLATE_DIR="$PROJECT_ROOT/templates/s10"

# GPU 클러스터 provider 헤더 (create와 동일 — token reload 후에도 유지)
scen10_delete_set_cluster_api_headers() {
	local provider_id="${1:-}" provider_name="${2:-}"
	[[ -n "$provider_id" ]] && export VL_HTTP_PROVIDER_ID="$provider_id" || unset VL_HTTP_PROVIDER_ID
	if [[ -n "$provider_name" && "$provider_name" != "-" ]]; then
		export VL_HTTP_PROVIDER_NAME="$provider_name"
	else
		unset VL_HTTP_PROVIDER_NAME
	fi
}

scen10_delete_clear_cluster_api_headers() {
	unset VL_HTTP_PROVIDER_ID VL_HTTP_PROVIDER_NAME
}

# multi-cluster DELETE /multi-cluster/namespaces (body: namespace_delete.json)
delete_s10_namespace_multi_cluster() {
	local step_name="$1"

	if [[ -z "$NAMESPACE" ]]; then
		echo "❌ Namespace 이름이 지정되지 않았습니다."
		return 1
	fi

	local body_json
	body_json=$(envsubst '$NAMESPACE $X_PROVIDER_ID' < "$TEMPLATE_DIR/namespace_delete.json")

	start_step_timer_once "$step_name"
	local api_response
	api_response=$(api_delete_with_status "/multi-cluster/namespaces" "$step_name" "$body_json")
	parse_api_response "$api_response"
	local http_code="$API_PARSE_HTTP_CODE"
	local response_body="$API_PARSE_RESPONSE_BODY"

	export LAST_HTTP_CODE="$http_code"
	if [[ "$http_code" =~ ^(200|201|202|204)$ ]]; then
		print_api_success "🗑️ DELETE 결과:" "$http_code" "$response_body" "🗑️ DELETE 성공: HTTP $http_code, $NAMESPACE 삭제 완료"
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 0
	else
		viola_parse_api_failure "$http_code" "$response_body"
		export LAST_HTTP_CODE="$http_code"
		export LAST_FAILURE_MESSAGE="${VIOLA_FAIL_RAW_MESSAGE:-$response_body}"
		if [[ "${VL_CLEANUP_TREAT_NOT_FOUND_AS_OK:-}" == "1" \
			&& "${LAST_FAILURE_MESSAGE:-}" == *"Resource not found"* ]]; then
			return 1
		fi
		handle_api_failure "$http_code" "$response_body" "DELETE" "$step_name"
		record_failure "$step_name" "$http_code" "${LAST_FAILURE_MESSAGE:-$response_body}"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "${LAST_FAILURE_MESSAGE:-$response_body}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 1
	fi
}

# =============================================================================
# 시나리오 10: GPU 사용하는 Pod 부하 확인 (Delete)
# =============================================================================

scenario_10_gpu_pod_load_delete() {
	local scenario_name="10. GPU 사용하는 Pod 부하 확인 - 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_10_delete" "delete"

	if ! load_resource_ids; then
		end_scenario_timer "$scenario_name" >/dev/null
		finish_scenario_with_logging "$scenario_name" 0 1
		return 1
	fi

	# 삭제 시나리오: CSV 리포트 없음 — 콘솔에만 TC 줄 출력 (create run TSV 갱신 안 함)
	if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
		export TC_REPORT_CONSOLE_ONLY=1
		unset TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV
	else
		unset TC_REPORT_CONSOLE_ONLY
	fi

	vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

	local ns_name="${NAMESPACE_NAME:-}"
	if [[ -z "$ns_name" ]]; then
		echo -e "${RED}❌ 삭제할 Namespace가 ids.env에 없습니다 (NAMESPACE_NAME).${NC}"
		echo -e "${YELLOW}💡 먼저 시나리오 10 create를 실행해주세요.${NC}"
		end_scenario_timer "$scenario_name" >/dev/null
		finish_scenario_with_logging "$scenario_name" 0 1
		return 1
	fi

	export NAMESPACE="$ns_name"
	export X_PROVIDER_ID="${S10_PROVIDER_NAME:-$X_PROVIDER_ID}"
	scen10_delete_set_cluster_api_headers "${S10_PROVIDER_NAME:-}" "${S10_CLUSTER_PROVIDER_NAME:-}"

	local pod_name="${POD_NAME:-}"

	echo "  🖥️  클러스터: ${S10_CLUSTER_NAME:-(ids 미저장)}"
	echo "  📦 Namespace: $NAMESPACE"
	echo "  📦 Pod:       ${pod_name:-(ids 미저장)}"
	echo "  🔑 providerId: ${X_PROVIDER_ID:-없음}"
	echo ""

	# AT 는 report/tc_registry/viola/s10_auto_mat.tsv 삭제 행(009~010)과 일치
	local stage1_ok=true stage2_ok=true

	# =============================================================================
	# 1. gpu 사용 pod 삭제
	# =============================================================================
	if [[ -z "$pod_name" ]]; then
		echo "  ⚠️  POD_NAME이 ids.env에 없습니다. Pod 삭제 단계를 건너뜁니다."
		vl_log_phase_sep
	else
		local at_suffix="010" res_label="Pod"
		local at_id="AT-VLA-S10-$at_suffix"
		local tc_id=""
		if viola_tc_lookup_at "$at_id"; then
			tc_id="$VIOLA_TC_LOOKUP_TC_ID"
		fi
		local tc_paren=""
		[[ -n "$tc_id" ]] && tc_paren="(${tc_id}) "
		local step_get="1-1. ${tc_paren}[$at_id] ${res_label} 삭제 전 존재 확인 (GET)"
		local step_delete="1-2. ${tc_paren}[$at_id] ${res_label} 삭제 (DELETE)"
		local api_endpoint="/namespaces/$NAMESPACE/pods/$pod_name"

		vl_log_delete_phase_header "1" "$res_label"

		((step_count++))
		local timestamp_get
		timestamp_get=$(date '+%Y-%m-%d %H:%M:%S.%3N')
		start_step_timer "$step_get"
		local check_response
		check_response=$(api_get_with_status "$api_endpoint" "$step_get")
		parse_api_response "$check_response"
		local check_http_code="$API_PARSE_HTTP_CODE"
		local check_response_body="$API_PARSE_RESPONSE_BODY"
		local check_success
		check_success=$(echo "$check_response_body" | jq -r '.success // empty' 2>/dev/null)

		if [[ "$check_success" == "true" ]]; then
			vl_log_delete_get_ok "$step_get" "$res_label"
			record_step_result "$step_get" "true" "$(end_step_timer "$step_get")" "$check_http_code" "" "$timestamp_get"

			vl_log_delete_delete_begin "$step_delete"
			if delete_single_resource "Pod" "$pod_name" "$step_delete"; then
				((success_count++))
				vl_log_delete_delete_ok "$step_delete" "$res_label" "$pod_name"
			else
				stage1_ok=false
				((failure_count++))
				vl_log_delete_delete_fail "$step_delete" "$res_label" "$pod_name"
			fi
		else
			echo -e "  ${YELLOW}⚠️  Pod '$pod_name' 없음 (이미 삭제됨)${NC}"
			record_step_result "$step_get" "true" "$(end_step_timer "$step_get")" "${check_http_code:-404}" "" "$timestamp_get"
			vl_log_delete_step_pass "$step_get"
			((success_count++))
		fi
		vl_log_phase_sep
	fi

	# =============================================================================
	# 2. gpu cluster namespace 삭제
	# =============================================================================
	local at_suffix="009" res_label="Namespace"
	local at_id="AT-VLA-S10-$at_suffix"
	local tc_id=""
	if viola_tc_lookup_at "$at_id"; then
		tc_id="$VIOLA_TC_LOOKUP_TC_ID"
	fi
	local tc_paren=""
	[[ -n "$tc_id" ]] && tc_paren="(${tc_id}) "
	local step_get="2-1. ${tc_paren}[$at_id] ${res_label} 삭제 전 존재 확인 (GET)"
	local step_delete="2-2. ${tc_paren}[$at_id] ${res_label} 삭제 (DELETE)"

	vl_log_delete_phase_header "2" "$res_label"

	((step_count++))
	local timestamp_get
	timestamp_get=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	start_step_timer "$step_get"
	local check_response
	check_response=$(api_get_with_status "/namespaces/$NAMESPACE" "$step_get")
	parse_api_response "$check_response"
	local check_http_code="$API_PARSE_HTTP_CODE"
	local check_response_body="$API_PARSE_RESPONSE_BODY"
	local check_success
	check_success=$(echo "$check_response_body" | jq -r '.success // empty' 2>/dev/null)

	if [[ "$check_success" == "true" ]]; then
		vl_log_delete_get_ok "$step_get" "$res_label"
		record_step_result "$step_get" "true" "$(end_step_timer "$step_get")" "$check_http_code" "" "$timestamp_get"

		vl_log_delete_delete_begin "$step_delete"
		if delete_s10_namespace_multi_cluster "$step_delete"; then
			((success_count++))
			vl_log_delete_delete_ok "$step_delete" "$res_label" "$NAMESPACE"
		else
			stage2_ok=false
			((failure_count++))
			vl_log_delete_delete_fail "$step_delete" "$res_label" "$NAMESPACE"
		fi
	else
		echo -e "  ${YELLOW}⚠️  Namespace '$NAMESPACE' 없음 (이미 삭제됨)${NC}"
		record_step_result "$step_get" "true" "$(end_step_timer "$step_get")" "${check_http_code:-404}" "" "$timestamp_get"
		vl_log_delete_step_pass "$step_get"
		((success_count++))
	fi
	vl_log_phase_sep

	local total_stages=2
	local stage_success_count=0
	[[ "$stage1_ok" == true ]] && ((stage_success_count++))
	[[ "$stage2_ok" == true ]] && ((stage_success_count++))
	local stage_failure_count=$((total_stages - stage_success_count))

	local scenario_duration
	scenario_duration=$(end_scenario_timer "$scenario_name")

	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$stage_success_count" "$stage_failure_count"

	local _success=0
	[[ $stage_failure_count -eq 0 ]] && _success=1
	scen10_delete_clear_cluster_api_headers
	unset TC_REPORT_CONSOLE_ONLY
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
