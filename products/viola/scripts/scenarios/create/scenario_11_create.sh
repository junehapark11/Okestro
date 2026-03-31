#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 11: GPU 사용하는 Pod 부하 확인 (Create)
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# 템플릿 디렉토리(필요 시 사용)
TEMPLATE_DIR="$PROJECT_ROOT/templates/s11"

# =============================================================================
# 시나리오 11 Create: GPU 클러스터 구축 사전 확인
# =============================================================================
scenario_11_confirm_gpu_cluster_prereq() {
	echo ""
	echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
	echo -e "${CYAN}[사전 확인] 시나리오 11 — GPU 클러스터${NC}"
	echo -e "${CYAN} 본 시나리오는 GPU cluster 가 구축되어야 진행할 수 있습니다.${NC}"
	echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
	echo ""
	echo "  ① GPU cluster가 구축되어 있나요?"
	read -r -p "      → y/n: " _gpu_q
	echo ""

	local _n
	_n=$(printf "%s" "$_gpu_q" | tr '[:upper:]' '[:lower:]' | sed -e 's/^\s*//' -e 's/\s*$//')
	if [[ "$_n" == "y" || "$_n" == "yes" ]]; then
		echo -e "  ${GREEN}✓ GPU 클러스터 사전 확인 완료${NC}"
		echo ""
		return 0
	fi

	echo -e "${RED}❌ 사전 확인: GPU cluster 구축이 확인되지 않았습니다.${NC}"
	echo -e "  ${YELLOW}▶▶▶ [INFO] GPU cluster가 구축되어 있어야 진행할 수 있습니다. 프로젝트의 GPU cluster 구축 요구사항을 확인해주세요. ${NC}\n"
	return 1
}

# =============================================================================
# 시나리오 11: GPU 사용하는 Pod 부하 확인 (Create)
# =============================================================================

scenario_11_gpu_pod_load_create() {
	local scenario_name="11. GPU 사용하는 Pod 부하 확인"
	start_scenario_common "$scenario_name" "scenario_11_create" "create"

	if ! scenario_11_confirm_gpu_cluster_prereq; then
		end_scenario_timer "$scenario_name" >/dev/null
		finish_scenario_with_logging "$scenario_name" 0 0
		return 1
	fi

	echo -e "\n >> 본 TC는 gpu cluster의 daemonset과 pod 목록을 단순 조회(Get api)하는 자동화로 이루어져 있습니다."
	echo ""
	echo "=================================================="
	echo ""

	# =============================================================================
	# 0. 클러스터 목록 조회 및 선택
	# =============================================================================
	echo "📋 0. 클러스터 목록 조회"
	echo ""

	((step_count++))
	local step_name="0-1. 클러스터 목록 조회 (get)"
	echo "📋 $step_name"
	start_step_timer "$step_name"

	# X-Provider-Id 헤더 없이 전체 클러스터 목록 조회
	local saved_provider_id="$X_PROVIDER_ID"
	export X_PROVIDER_ID=""

	call_api_get_with_parsing "/management/clusters" "$step_name"
	local cl_resp=$(api_get_with_status "/management/clusters" "$step_name")

	export X_PROVIDER_ID="$saved_provider_id"

	parse_api_response "$cl_resp"
	local cl_code="$API_PARSE_HTTP_CODE"
	local cl_body="$API_PARSE_RESPONSE_BODY"
	local cl_ok=$(echo "$cl_body" | jq -r '.success // empty' 2>/dev/null)

	if [[ "$cl_code" =~ ^(200|201|202)$ && "$cl_ok" == "true" ]]; then
		# clusterId(숫자), clusterName, providerId 목록 추출
		declare -a cluster_ids=()
		declare -a cluster_names=()
		declare -a cluster_provider_ids=()
		while IFS='|' read -r cid cname cpid; do
			cluster_ids+=("$cid")
			cluster_names+=("$cname")
			cluster_provider_ids+=("$cpid")
		done < <(echo "$cl_body" | jq -r '
			.data[]
			| "\(.clusterId // "-")|\(.clusterName // "-")|\(.providerId // "")"
		' 2>/dev/null)

		if [[ ${#cluster_ids[@]} -eq 0 ]]; then
			echo "  ⚠️  조회된 클러스터가 없습니다."
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$cl_code" "No clusters found" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			record_failure "$step_name" "$cl_code" "No clusters found"
			((failure_count++))
			end_logging
			return 1
		fi

		echo -e "\n  📊 총 ${#cluster_ids[@]}개의 클러스터 조회됨"
		echo ""
		for i in "${!cluster_ids[@]}"; do
			local pid="${cluster_provider_ids[$i]}"
			if [[ -n "$pid" && "$pid" != "null" ]]; then
				echo "   [$((i+1))] ${cluster_names[$i]}  (providerId: $pid)"
			else
				echo "   [$((i+1))] ${cluster_names[$i]}  (providerId: 없음)"
			fi
		done
		echo ""

		local cl_choice=""
		while true; do
			read -r -p "  >> 클러스터를 선택하세요 (번호 입력): " cl_choice
			cl_choice=$(printf "%s" "$cl_choice" | tr -d '[:space:]')
			if [[ "$cl_choice" =~ ^[0-9]+$ ]] && (( cl_choice >= 1 && cl_choice <= ${#cluster_ids[@]} )); then
				break
			fi
			echo "  ⚠️  올바른 번호를 입력하세요 (1 ~ ${#cluster_ids[@]})"
		done

		local selected_idx=$(( cl_choice - 1 ))
		local selected_cluster_name="${cluster_names[$selected_idx]}"
		local selected_cluster_provider_id="${cluster_provider_ids[$selected_idx]}"
		echo ""
		echo "  ✅ 선택된 클러스터: $selected_cluster_name (providerId: ${selected_cluster_provider_id:-없음})"

		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$cl_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo -e "\n  🎉 0. 클러스터 목록 조회 완료"
		((success_count++))
	else
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$cl_code" "$cl_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		record_failure "$step_name" "$cl_code" "$cl_body"
		echo -e "\n  ❌ 0. 클러스터 목록 조회 실패"
		((failure_count++))
		end_logging
		return 1
	fi
	echo ""
	echo "--------------------------------------------------"
		echo ""

	# =============================================================================
	# 1. (BQA-T1519) gpu 리소스 확인
	# =============================================================================
	echo "📋 1. (BQA-T1519) gpu 리소스 확인"
	echo ""

	((step_count++))
	local step_name="1-1. gpu 리소스 확인 (get)"
	echo "📋 $step_name"
	start_step_timer "$step_name"

	# 선택된 클러스터의 providerId로 헤더 교체 후 호출
	local saved_provider_id="$X_PROVIDER_ID"
	export X_PROVIDER_ID="$selected_cluster_provider_id"

	call_api_get_with_parsing "/multi-cluster/daemonsets" "$step_name"
	local ds_resp=$(api_get_with_status "/multi-cluster/daemonsets" "$step_name")

	export X_PROVIDER_ID="$saved_provider_id"

	parse_api_response "$ds_resp"
	local ds_code="$API_PARSE_HTTP_CODE"
	local ds_body="$API_PARSE_RESPONSE_BODY"
	local ds_ok=$(echo "$ds_body" | jq -r '.success // empty' 2>/dev/null)

	if [[ "$ds_code" =~ ^(200|201|202)$ && "$ds_ok" == "true" ]]; then
		# gpu-operator namespace의 DaemonSet만 필터
		local ds_filtered=$(echo "$ds_body" | jq -c '
			.data[]
			| select(.namespace == "gpu-operator")
			| {
				name:      .name,
				namespace: .namespace,
				status:    .status,
				pod:       .pod
			}
		' 2>/dev/null)

		local ds_count=0
		if [[ -n "$ds_filtered" ]]; then
			ds_count=$(echo "$ds_filtered" | wc -l | tr -d ' ')
		fi

		echo -e "\n  🖥️  클러스터: $selected_cluster_name"
		echo "  📊 gpu-operator namespace DaemonSet ${ds_count}개 조회됨"
		echo ""

		if [[ "$ds_count" -gt 0 ]]; then
			echo "$ds_filtered" | jq -r '"   - DaemonSet: \(.name)\n     Namespace:   \(.namespace)\n     Status:      \(.status)\n     Pods:        \(.pod)\n"'
		else
			echo "  ℹ️  선택된 클러스터의 gpu-operator namespace에 DaemonSet이 없습니다."
		fi

		# Pass: 조회됨(ds_count>0) 이고 모든 DaemonSet이 running 상태 / Fail: 조회 안됨 또는 running 아님
		local step_pass="false"
		local fail_reason=""
		if [[ "$ds_count" -eq 0 ]]; then
			fail_reason="gpu-operator namespace에 DaemonSet이 조회되지 않음"
		else
			local all_running=$(echo "$ds_filtered" | jq -s 'all(.[]; ((.status // "") | ascii_downcase) == "running")' 2>/dev/null)
			if [[ "$all_running" == "true" ]]; then
				step_pass="true"
			else
				fail_reason="DaemonSet이 조회되었으나 running 상태가 아님 (status 확인 필요)"
			fi
		fi

		if [[ "$step_pass" == "true" ]]; then
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$ds_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo -e "\n  🎉 1. gpu 리소스 확인 완료 (조회됨, running)"
			((success_count++))
		else
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$ds_code" "$fail_reason" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			record_failure "$step_name" "$ds_code" "$fail_reason"
			echo -e "\n  ❌ 1. gpu 리소스 확인 실패 - $fail_reason"
			((failure_count++))
		fi
	else
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$ds_code" "$ds_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		record_failure "$step_name" "$ds_code" "$ds_body"
		echo -e "\n  ❌ 1. gpu 리소스 확인 실패 (API 오류)"
		((failure_count++))
	fi
	echo ""
	echo "--------------------------------------------------"
	echo ""

	# =============================================================================
	# 2. gpu-operator namespace의 GPU 파드 리스트 조회
	# =============================================================================
	echo "📋 2.  gpu-operator namespace의 GPU 파드 리스트 조회"
	echo ""

	((step_count++))
	local step_name="2-1. gpu-operator namespace의 GPU 파드 리스트 조회 (get)"
	echo "📋 $step_name"
	start_step_timer "$step_name"

	# 선택된 클러스터의 providerId로 헤더 교체 후 호출
	local saved_provider_id="$X_PROVIDER_ID"
	export X_PROVIDER_ID="$selected_cluster_provider_id"

	call_api_get_with_parsing "/multi-cluster/pods" "$step_name"
	local pod_resp=$(api_get_with_status "/multi-cluster/pods" "$step_name")

	export X_PROVIDER_ID="$saved_provider_id"

	parse_api_response "$pod_resp"
	local pod_code="$API_PARSE_HTTP_CODE"
	local pod_body="$API_PARSE_RESPONSE_BODY"
	local pod_ok=$(echo "$pod_body" | jq -r '.success // empty' 2>/dev/null)

	if [[ "$pod_code" =~ ^(200|201|202)$ && "$pod_ok" == "true" ]]; then
		# 선택한 클러스터 기준, gpu-operator namespace 이면서 hasGpu: true 인 파드만 필터링
		local gpu_pods=$(echo "$pod_body" | jq -c '
			(.data // [])
			| if type == "array" then .[]
			  else (.list // .data // []) | .[]
			  end
			| select(.hasGpu == true)
			| select((.namespace // .metadata.namespace // "") == "gpu-operator")
			| {
				name:      (.name // .metadata.name // "-"),
				namespace: (.namespace // .metadata.namespace // "-"),
				status:    (.status // .status.phase // "-"),
				hasGpu:    (.hasGpu // false)
			}
		' 2>/dev/null)

		local gpu_pod_count=0
		if [[ -n "$gpu_pods" ]]; then
			gpu_pod_count=$(echo "$gpu_pods" | wc -l | tr -d ' ')
		fi

		echo -e "\n  🖥️  클러스터: $selected_cluster_name (선택한 클러스터)"
		echo "  📊 gpu-operator namespace GPU 파드(hasGpu: true) ${gpu_pod_count}개 조회됨"
		echo ""

		if [[ "$gpu_pod_count" -gt 0 ]]; then
			echo "$gpu_pods" | jq -r '"   - Pod:       \(.name)\n     Namespace: \(.namespace)\n     Status:    \(.status)\n     hasGpu:    \(.hasGpu)\n"'
		else
			echo "  ℹ️  선택한 클러스터의 gpu-operator namespace에 hasGpu: true 인 파드가 없습니다."
		fi

		# Pass: hasGpu 파드 있음 + 모든 파드 running / Fail: hasGpu 파드 없음 또는 running 아님
		local step_pass="false"
		local fail_reason=""
		if [[ "$gpu_pod_count" -eq 0 ]]; then
			fail_reason="클러스터 내 gpu-operator namespace에 hasGpu 파드가 없음"
		else
			local all_running=$(echo "$gpu_pods" | jq -s 'all(.[]; ((.status // "") | ascii_downcase) == "running")' 2>/dev/null)
			if [[ "$all_running" == "true" ]]; then
				step_pass="true"
			else
				fail_reason="hasGpu 파드는 조회되었으나 pod 상태가 running이 아님 (status 확인 필요)"
			fi
		fi

		if [[ "$step_pass" == "true" ]]; then
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pod_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo -e "\n  🎉 2. gpu-operator namespace의 GPU 파드 리스트 조회 완료 (hasGpu 파드 있음, running)"
			((success_count++))
		else
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pod_code" "$fail_reason" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			record_failure "$step_name" "$pod_code" "$fail_reason"
			echo -e "\n  ❌ 2. gpu-operator namespace의 GPU 파드 리스트 조회 실패 - $fail_reason"
			((failure_count++))
		fi
	else
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pod_code" "$pod_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		record_failure "$step_name" "$pod_code" "$pod_body"
		echo -e "\n  ❌ 2. gpu-operator namespace의 GPU 파드 리스트 조회 실패 (API 오류)"
 		((failure_count++))
	fi
	echo ""

	echo "--------------------------------------------------"
	echo ""


	# =============================================================================
	# 시나리오 종료 및 요약
	# ===========================================================================
	
    local total_stages=2
    local failure_stages=$((total_stages - success_stages))
	local scenario_duration=$(end_scenario_timer "$scenario_name")
	local timestamp_scenario=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    record_scenario_result "$scenario_name" "$success_stages" "$total_stages" "$scenario_duration" "$timestamp_scenario"
	echo ""

    print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$success_stages" "$failure_stages"
	
    local _success=0
    [[ $failure_stages -eq 0 ]] && _success=1
    finish_scenario_with_logging "$scenario_name" "$_success" 0
}


