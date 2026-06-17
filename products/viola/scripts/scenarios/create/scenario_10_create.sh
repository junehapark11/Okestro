#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 10: GPU 사용하는 Pod 부하 확인 (Create)
# =============================================================================
# AT/INT/tc_name 매핑: report/tc_registry/viola/s10_auto_mat.tsv

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

# 템플릿 디렉토리(필요 시 사용)
TEMPLATE_DIR="$PROJECT_ROOT/templates/s10"

# jq 바이너리 (main.sh / env_check에서 JQ_PATH 설정)
scen10_jq() {
	"${JQ_PATH:-jq}" "$@"
}

# cl_body → 파싱 레코드 (필드 구분: ASCII US \x1f) — STATUS = clusterStatus
scen10_cluster_records_from_body() {
	local body="$1"
	local clean_body
	clean_body=$(printf '%s' "$body" | tr -d '\r')
	scen10_jq -r '
		(if (.data | type) == "array" then .data
		 elif (.data.list | type) == "array" then .data.list
		 elif (.data.content | type) == "array" then .data.content
		 elif (.data | type) == "object" then (.data | to_entries | map(.value))
		 else [] end)
		| .[]
		| [
			(.clusterId // .id // "" | tostring),
			(.clusterName // .name // "-"),
			(if .providerName == null then "-" else (.providerName | tostring) end),
			(if .clusterStatus == null then "UNKNOWN" else (.clusterStatus | tostring) end),
			(if .isGpuUsed == true then "true" else "false" end),
			(if .gpuStatus == true
				or ((.gpuStatus // "" | tostring | ascii_downcase) == "true")
				or ((.gpuStatus // "" | tostring | ascii_upcase) == "ACTIVE") then "true" else "false" end),
			(if .providerId == null then "" else (.providerId | tostring) end)
		  ]
		| join("\u001f")
	' <<< "$clean_body" 2>/dev/null
}

# multi-cluster 목록 응답 → gpu-operator namespace 워크로드 (Deployment/DaemonSet 공통)
scen10_gpu_operator_workloads_from_body() {
	local body="$1"
	local clean_body
	clean_body=$(printf '%s' "$body" | tr -d '\r')
	scen10_jq -c '
		(.data // [])
		| if type == "array" then .[]
		  else (.list // .data // []) | .[]
		  end
		| select((.namespace // .metadata.namespace // "") == "gpu-operator")
		| {
			name:      (.name // .metadata.name // "-"),
			namespace: (.namespace // .metadata.namespace // "-"),
			status:    (.status // .status.phase // "-"),
			pod:       (.pod // .pods // "-")
		  }
	' <<< "$clean_body" 2>/dev/null
}

scen10_count_lines() {
	local text="$1"
	local n=0
	[[ -z "$text" ]] && { echo 0; return; }
	n=$(printf '%s\n' "$text" | sed '/^$/d' | wc -l | tr -d ' ')
	echo "${n:-0}"
}

scen10_print_gpu_operator_workloads() {
	local kind="$1" filtered="$2"
	local count
	count=$(scen10_count_lines "$filtered")
	echo "  📊 gpu-operator namespace ${kind} ${count}개 조회됨"
	if [[ "${count:-0}" -gt 0 ]]; then
		printf '%s\n' "$filtered" | scen10_jq -r --arg k "$kind" \
			'"   - \($k): \(.name)\n     Namespace: \(.namespace)\n     Status:    \(.status)\n     Pods:      \(.pod)\n"'
	else
		echo "  ℹ️  gpu-operator namespace에 ${kind}이(가) 없습니다."
	fi
	echo ""
}

# 선택 클러스터 provider 헤더 (reload_bearer_token→env.sh 재로드 후에도 유지)
scen10_set_cluster_api_headers() {
	local provider_id="${1:-}" provider_name="${2:-}"
	[[ -n "$provider_id" ]] && export VL_HTTP_PROVIDER_ID="$provider_id" || unset VL_HTTP_PROVIDER_ID
	if [[ -n "$provider_name" && "$provider_name" != "-" ]]; then
		export VL_HTTP_PROVIDER_NAME="$provider_name"
	else
		unset VL_HTTP_PROVIDER_NAME
	fi
}

scen10_clear_cluster_api_headers() {
	unset VL_HTTP_PROVIDER_ID VL_HTTP_PROVIDER_NAME
}

# multi-cluster nodes 응답 → 레코드 (필드 구분: \x1f)
scen10_node_records_from_body() {
	local body="$1"
	local cluster_filter="${2:-}"
	local clean_body
	clean_body=$(printf '%s' "$body" | tr -d '\r')
	scen10_jq -r --arg cluster "$cluster_filter" '
		(if (.data | type) == "array" then .data
		 elif (.data.list | type) == "array" then .data.list
		 else [] end)
		| .[]
		| select($cluster == "" or (.clusterName // "") == $cluster)
		| [
			(.name // "-" | tostring),
			(.clusterName // "-" | tostring),
			(if .status == null then "UNKNOWN" else (.status | tostring) end),
			(if .isGpuUsed == true then "true" else "false" end),
			(if (.role | type) == "array" then
				if (.role | length) == 0 then "-"
				else (.role | join(","))
				end
			 elif .role == null then "-"
			 else (.role | tostring) end)
		  ]
		| join("\u001f")
	' <<< "$clean_body" 2>/dev/null
}

scen10_ensure_cluster_api_headers() {
	if [[ -z "${VL_HTTP_PROVIDER_ID:-}" ]]; then
		scen10_set_cluster_api_headers "$selected_cluster_provider_id" "$selected_cluster_provider_name"
	fi
}

# IMAGE_A → IMAGE_REPO (경로·태그 제거, 예: .../library/nginx-golden:v1.1 → harbor.okestro.cloud)
scen10_set_image_repo_from_image_a() {
	local _image_a="${IMAGE_A:-}"
	if [[ -z "$_image_a" ]]; then
		export IMAGE_REPO=""
		return 1
	fi
	if [[ "$_image_a" == */library/nginx-golden:v1.1 ]]; then
		export IMAGE_REPO="${_image_a%/library/nginx-golden:v1.1}"
	else
		export IMAGE_REPO="${_image_a%%/*}"
	fi
	return 0
}

# GPU 리소스 타입 선택 → GPU_RESOURCE_TYPE export
scen10_prompt_gpu_resource_type() {
	if [[ -n "${VIOLA_BATCH_S10_GPU_RESOURCE_TYPE:-}" ]]; then
		export GPU_RESOURCE_TYPE="${VIOLA_BATCH_S10_GPU_RESOURCE_TYPE}"
		echo ""
		echo "  ✅ GPU_RESOURCE_TYPE: $GPU_RESOURCE_TYPE (배치 사전 확인)"
		return 0
	fi

	declare -a gpu_resource_options=(
		"nvidia.com/gpu"
		"nvidia.com/mig-1g.5gb"
		"nvidia.com/mig-2g.10gb"
		"nvidia.com/gpu.shared"
	)
	local custom_idx=$((${#gpu_resource_options[@]} + 1))

	echo ""
	echo "  GPU 리소스 타입을 선택하세요:"
	for i in "${!gpu_resource_options[@]}"; do
		printf "     %d) %s\n" "$((i + 1))" "${gpu_resource_options[$i]}"
	done
	printf "     %d) 직접입력\n" "$custom_idx"
	echo ""

	local gpu_choice="" custom_val=""
	while true; do
		read -r -p "  >> 번호 입력: " gpu_choice
		gpu_choice=$(printf "%s" "$gpu_choice" | tr -d '[:space:]')
		if [[ ! "$gpu_choice" =~ ^[0-9]+$ ]]; then
			echo "  ⚠️  올바른 번호를 입력하세요 (1 ~ $custom_idx)"
			continue
		fi
		if (( gpu_choice >= 1 && gpu_choice <= ${#gpu_resource_options[@]} )); then
			export GPU_RESOURCE_TYPE="${gpu_resource_options[$((gpu_choice - 1))]}"
			break
		fi
		if (( gpu_choice == custom_idx )); then
			read -r -p "  >> GPU_RESOURCE_TYPE 직접 입력: " custom_val
			custom_val=$(printf "%s" "$custom_val" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
			if [[ -n "$custom_val" ]]; then
				export GPU_RESOURCE_TYPE="$custom_val"
				break
			fi
			echo "  ⚠️  값을 입력해주세요."
			continue
		fi
		echo "  ⚠️  올바른 번호를 입력하세요 (1 ~ $custom_idx)"
	done
	echo ""
	echo "  ✅ GPU_RESOURCE_TYPE: $GPU_RESOURCE_TYPE"
}

# gpu-burn container 로그 API 쿼리 (tailingLines, timeoutSecond)
scen10_gpu_container_log_endpoint() {
	local ns="${1:-}" pod="${2:-}" container="${3:-gpu-burn}"
	local tail_lines="${4:-50}" timeout_sec="${5:-180}"
	printf '/namespaces/%s/pods/%s/containers/%s?tailingLines=%s&timeoutSecond=%s' \
		"$ns" "$pod" "$container" "$tail_lines" "$timeout_sec"
}

scen10_container_log_text_from_body() {
	local body="$1"
	local log_text
	log_text=$(printf '%s' "$body" | scen10_jq -r '
		if (.data | type) == "string" then .data
		elif (.data.log // "" | type) == "string" then .data.log
		elif (.data.content // "" | type) == "string" then .data.content
		elif (.data.lines | type) == "array" then (.data.lines | join("\n"))
		elif (.data | type) == "array" then (.data | join("\n"))
		else (.message // empty)
		end
	' 2>/dev/null)
	if [[ -z "$log_text" || "$log_text" == "null" ]]; then
		log_text=$(printf '%s' "$body" | sed -E 's/^data://g' | sed '/^[[:space:]]*$/d')
	fi
	printf '%s' "$log_text"
}

# JSON success 또는 SSE/gpu-burn 로그 본문이면 성공
scen10_container_log_is_success() {
	local http_code="$1" body="$2"
	[[ "$http_code" =~ ^(200|201|202)$ ]] || return 1

	local log_ok
	log_ok=$(printf '%s' "$body" | tr -d '\r' | scen10_jq -r '.success // empty' 2>/dev/null)
	[[ "$log_ok" == "true" ]] && return 0

	local log_text
	log_text=$(scen10_container_log_text_from_body "$body")
	[[ -n "$log_text" && "$log_text" != "null" ]] || return 1
	printf '%s' "$log_text" | grep -qE 'GPU|Burning for|gpu-burn|MIG ' && return 0
	return 1
}

scen10_print_container_log_from_body() {
	local body="$1"
	local log_text
	log_text=$(scen10_container_log_text_from_body "$body")
	echo ""
	if [[ -n "$log_text" && "$log_text" != "null" ]]; then
		echo "  📜 gpu-burn container 로그 (tailingLines=50):"
		printf '%s\n' "$log_text" | sed 's/^/     /'
	else
		echo "  ℹ️  container 로그 본문을 파싱하지 못했습니다. API 응답을 확인해주세요."
	fi
	echo ""
}

# =============================================================================
# 시나리오 10 Create: GPU 클러스터 구축 사전 확인
# =============================================================================
scenario_10_confirm_gpu_cluster_prereq() {
	local _div_w="${VL_LOG_PHASE_DIVIDER_WIDTH:-100}"
	echo ""
	ui_divider thin --color cyan "$_div_w"
	echo -e "${CYAN}[사전 확인] 시나리오 10 — GPU 클러스터${NC}"
	echo -e "${CYAN} 본 시나리오는 GPU cluster 가 구축되어야 진행할 수 있습니다.${NC}"
	ui_divider thin --color cyan "$_div_w"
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

# cluster_ids 등 배열이 채워진 뒤 사용자가 클러스터 번호 선택
# 설정: selected_idx, selected_cluster_name, selected_cluster_provider_id, selected_cluster_provider_name
scen10_interactive_pick_cluster() {
	local cl_choice=""
	while true; do
		read -r -p "  >> 클러스터를 선택하세요 (번호 입력): " cl_choice </dev/tty || true
		cl_choice=$(printf "%s" "$cl_choice" | tr -d '[:space:]')
		if [[ "$cl_choice" =~ ^[0-9]+$ ]] && (( cl_choice >= 1 && cl_choice <= ${#cluster_ids[@]} )); then
			break
		fi
		echo "  ⚠️  올바른 번호를 입력하세요 (1 ~ ${#cluster_ids[@]})"
	done

	selected_idx=$(( cl_choice - 1 ))
	selected_cluster_name="${cluster_names[$selected_idx]}"
	selected_cluster_provider_id="${cluster_provider_ids[$selected_idx]}"
	selected_cluster_provider_name="${cluster_provider_names[$selected_idx]}"
	if [[ "$selected_cluster_provider_name" == "-" || -z "$selected_cluster_provider_name" ]]; then
		selected_cluster_provider_name="$selected_cluster_name"
	fi
}

scen10_apply_cluster_selection() {
	local idx="${1:-$selected_idx}"
	scen10_set_cluster_api_headers "$selected_cluster_provider_id" "$selected_cluster_provider_name"
	if declare -f save_resource_id >/dev/null 2>&1; then
		[[ -n "$selected_cluster_provider_id" ]] && save_resource_id "S10_PROVIDER" "$selected_cluster_provider_id"
		[[ -n "$selected_cluster_provider_name" ]] && save_resource_id "S10_CLUSTER_PROVIDER" "$selected_cluster_provider_name"
		[[ -n "$selected_cluster_name" ]] && save_resource_id "S10_CLUSTER" "$selected_cluster_name"
	fi
	echo ""
	echo "  ✅ 선택된 클러스터: $selected_cluster_name"
	echo "     1. providerName: ${cluster_provider_names[$idx]}  |  clusterStatus: ${cluster_statuses[$idx]}"
	echo "     2. isGpuUsed: ${cluster_gpu_used[$idx]}  |  gpuStatus: ${cluster_gpu_statuses[$idx]}"
	if [[ -n "$selected_cluster_provider_id" ]]; then
		echo -e "     3. providerId: $selected_cluster_provider_id\n"
		echo "     →  X-Provider-Id=$selected_cluster_provider_id"
		echo "        X-Provider-Name=$selected_cluster_provider_name"
	else
		echo -e "     providerId: 없음 (후속 API 호출 시 X-Provider-Id 미설정)\n"
		scen10_clear_cluster_api_headers
	fi
}

scen10_apply_batch_cluster_selection() {
	selected_cluster_name="${VIOLA_BATCH_S10_CLUSTER_NAME:-}"
	selected_cluster_provider_id="${VIOLA_BATCH_S10_CLUSTER_PROVIDER_ID:-}"
	selected_cluster_provider_name="${VIOLA_BATCH_S10_CLUSTER_PROVIDER_NAME:-}"
	local idx=-1 i
	for i in "${!cluster_names[@]}"; do
		if [[ "${cluster_names[$i]}" == "$selected_cluster_name" ]]; then
			idx=$i
			break
		fi
	done
	if [[ "$idx" -lt 0 ]]; then
		echo "  ⚠️  배치 사전 확인 클러스터(${selected_cluster_name})를 목록에서 찾을 수 없습니다."
		return 1
	fi
	selected_idx=$idx
	scen10_apply_cluster_selection "$idx"
	echo "     (배치 사전 확인)"
	return 0
}

# node_names 등 배열이 채워진 뒤 사용자가 node 번호 선택 → WORKER_NODE_NAME export
scen10_interactive_pick_node() {
	local node_choice=""
	while true; do
		read -r -p "  >> node를 선택하세요 (번호 입력): " node_choice </dev/tty || true
		node_choice=$(printf "%s" "$node_choice" | tr -d '[:space:]')
		if [[ "$node_choice" =~ ^[0-9]+$ ]] && (( node_choice >= 1 && node_choice <= ${#node_names[@]} )); then
			break
		fi
		echo "  ⚠️  올바른 번호를 입력하세요 (1 ~ ${#node_names[@]})"
	done

	local selected_node_idx=$(( node_choice - 1 ))
	export WORKER_NODE_NAME="${node_names[$selected_node_idx]}"
	if declare -f save_resource_id >/dev/null 2>&1 && [[ "${VIOLA_BATCH_S10_PREFLIGHT_ACTIVE:-}" != "1" ]]; then
		save_resource_id "WORKER_NODE" "$WORKER_NODE_NAME"
	fi
	echo ""
	echo "  ✅ 선택된 node: $WORKER_NODE_NAME"
	echo "    >> WORKER_NODE_NAME: $WORKER_NODE_NAME"
	echo "       status: ${node_statuses[$selected_node_idx]}  |  isGpuUsed: ${node_gpu_used[$selected_node_idx]}  |  role: ${node_roles[$selected_node_idx]}"
}

scen10_apply_batch_node_selection() {
	export WORKER_NODE_NAME="${VIOLA_BATCH_S10_WORKER_NODE_NAME:-}"
	if [[ -z "$WORKER_NODE_NAME" ]]; then
		echo "  ⚠️  배치 사전 확인 WORKER_NODE_NAME 이 비어 있습니다."
		return 1
	fi
	if declare -f save_resource_id >/dev/null 2>&1; then
		save_resource_id "WORKER_NODE" "$WORKER_NODE_NAME"
	fi
	echo ""
	echo "  ✅ 선택된 node: $WORKER_NODE_NAME"
	echo "    >> WORKER_NODE_NAME: $WORKER_NODE_NAME (배치 사전 확인)"
	return 0
}

# =============================================================================
# 시나리오 10: GPU 사용하는 Pod 부하 확인 (Create)
# =============================================================================

scenario_10_gpu_pod_load_create() {
	local scenario_name="10. GPU 사용하는 Pod 부하 확인"
	start_scenario_common "$scenario_name" "scenario_10_create" "create"

	start_create_scenario_resources "$scenario_name" "bqa-s10"
	export NAMESPACE="${resource_prefix}-gpu-ns"

	viola_tc_report_begin scenario_10 || return $?

	if ! scenario_10_confirm_gpu_cluster_prereq; then
		end_scenario_timer "$scenario_name" >/dev/null
		viola_tc_report_finish
		finish_scenario_with_logging "$scenario_name" 0 0
		return 1
	fi

    vl_log_phase_sep

	# =============================================================================
	# 0. 클러스터 목록 조회 및 선택
	# =============================================================================
	vl_log_phase_header "0. 클러스터 목록 조회"

	((step_count++))
	local step_name="0-1. 클러스터 목록 조회 (get)"
	vl_log_step_begin "$step_name"

	# 전체 클러스터 목록 조회 — provider 헤더 제외 (reload_bearer_token이 env.sh 재로드하므로 플래그 사용)
	export VL_HTTP_OMIT_PROVIDER_HEADERS=1
	call_api_get_v2_with_parsing "/management/clusters" "$step_name"
	unset VL_HTTP_OMIT_PROVIDER_HEADERS

	local cl_code="$API_PARSE_HTTP_CODE"
	local cl_body="$API_PARSE_RESPONSE_BODY"
	local cl_ok
	cl_ok=$(printf '%s' "$cl_body" | tr -d '\r' | scen10_jq -r '.success // empty' 2>/dev/null)

	if [[ "$cl_code" =~ ^(200|201|202)$ && "$cl_ok" == "true" ]]; then
		declare -a cluster_ids=()
		declare -a cluster_names=()
		declare -a cluster_provider_names=()
		declare -a cluster_statuses=()
		declare -a cluster_gpu_used=()
		declare -a cluster_gpu_statuses=()
		declare -a cluster_provider_ids=()

		local rec cid cname pname cstatus gpu_used gpu_status cpid
		while IFS= read -r rec; do
			[[ -z "$rec" ]] && continue
			IFS=$'\x1f' read -r cid cname pname cstatus gpu_used gpu_status cpid <<< "$rec"
			[[ -z "$cname" || "$cname" == "-" || "$cname" == "null" ]] && continue
			[[ "$pname" == "null" || -z "$pname" ]] && pname="-"
			[[ "$cstatus" == "null" || -z "$cstatus" ]] && cstatus="UNKNOWN"
			[[ "$gpu_used" != "true" ]] && gpu_used="false"
			[[ "$gpu_status" != "true" ]] && gpu_status="false"
			[[ "$cpid" == "null" ]] && cpid=""
			cluster_ids+=("$cid")
			cluster_names+=("$cname")
			cluster_provider_names+=("$pname")
			cluster_statuses+=("$cstatus")
			cluster_gpu_used+=("$gpu_used")
			cluster_gpu_statuses+=("$gpu_status")
			cluster_provider_ids+=("$cpid")
		done < <(scen10_cluster_records_from_body "$cl_body")

		if [[ ${#cluster_ids[@]} -eq 0 ]]; then
			echo "  ⚠️  조회된 클러스터가 없습니다."
			local _data_len
			_data_len=$(printf '%s' "$cl_body" | tr -d '\r' | scen10_jq -r 'if (.data | type) == "array" then (.data | length) else 0 end' 2>/dev/null)
			if [[ "${_data_len:-0}" -gt 0 ]]; then
				echo "  ℹ️  data 배열(${_data_len}건)은 있으나 파싱에 실패했습니다. jq 설치·버전을 확인해주세요."
			fi
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$cl_code" "No clusters found" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			record_failure "$step_name" "$cl_code" "No clusters found"
			vl_log_step_fail "$step_name" "$cl_code" "No clusters found"
			((failure_count++))
			viola_tc_report_finish
			end_logging
			return 1
		fi

		echo -e "\n  📊 총 ${#cluster_ids[@]}개의 클러스터 조회됨"
		echo ""
		printf "     %-4s  %-18s  %-16s  %-10s  %-10s  %-12s\n" \
			"#" "CLUSTER" "PROVIDER" "STATUS" "GPU_USED" "GPU_STATUS"
		printf "     %-4s  %-18s  %-16s  %-10s  %-10s  %-12s\n" \
			"---" "------------------" "----------------" "----------" "----------" "------------"
		for i in "${!cluster_ids[@]}"; do
			printf "     %-4s  %-18s  %-16s  %-10s  %-10s  %-12s\n" \
				"$((i+1))" \
				"${cluster_names[$i]}" \
				"${cluster_provider_names[$i]}" \
				"${cluster_statuses[$i]}" \
				"${cluster_gpu_used[$i]}" \
				"${cluster_gpu_statuses[$i]}"
		done
		echo ""

		if [[ "${VIOLA_BATCH_S10_PREFLIGHT_DONE:-}" == "1" ]]; then
			if ! scen10_apply_batch_cluster_selection; then
				record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$cl_code" "Batch cluster not found" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				record_failure "$step_name" "$cl_code" "Batch cluster not found"
				vl_log_step_fail "$step_name" "$cl_code" "Batch cluster not found"
				((failure_count++))
				viola_tc_report_finish
				end_logging
				return 1
			fi
		else
			scen10_interactive_pick_cluster
			scen10_apply_cluster_selection
		fi

		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$cl_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		vl_log_step_pass "$step_name"
		vl_log_phase_pass "0"
		((success_count++))
	else
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$cl_code" "$cl_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		record_failure "$step_name" "$cl_code" "$cl_body"
		vl_log_step_fail "$step_name" "$cl_code" "$cl_body"
		vl_log_phase_fail "0"
		((failure_count++))
		viola_tc_report_finish
		end_logging
		return 1
	fi
    vl_log_phase_sep

	# =============================================================================
	# 1. (BQA-T1519) gpu 리소스 확인
	# =============================================================================
	local stage1_ok=true
	vl_log_phase_header "1. (INT-VLA-107) gpu 리소스 확인"

	((step_count++))
	local step_name="1-1. [AT-VLA-S10-003] [AT-VLA-S10-004] gpu 리소스 확인 (GET)"
	vl_log_step_begin "$step_name"

	# 선택 클러스터 provider 헤더 (VL_HTTP_PROVIDER_* — token reload 후에도 유지)
	if [[ -z "${VL_HTTP_PROVIDER_ID:-}" ]]; then
		scen10_set_cluster_api_headers "$selected_cluster_provider_id" "$selected_cluster_provider_name"
	fi

	call_api_get_with_parsing "/multi-cluster/deployments" "${step_name} (deployments)"
	local dep_code="$API_PARSE_HTTP_CODE"
	local dep_body="$API_PARSE_RESPONSE_BODY"
	local dep_ok
	dep_ok=$(printf '%s' "$dep_body" | tr -d '\r' | scen10_jq -r '.success // empty' 2>/dev/null)

	call_api_get_with_parsing "/multi-cluster/daemonsets" "${step_name} (daemonsets)"
	local ds_code="$API_PARSE_HTTP_CODE"
	local ds_body="$API_PARSE_RESPONSE_BODY"
	local ds_ok
	ds_ok=$(printf '%s' "$ds_body" | tr -d '\r' | scen10_jq -r '.success // empty' 2>/dev/null)

	if [[ "$dep_code" =~ ^(200|201|202)$ && "$dep_ok" == "true" \
		&& "$ds_code" =~ ^(200|201|202)$ && "$ds_ok" == "true" ]]; then
		local dep_filtered ds_filtered
		dep_filtered=$(scen10_gpu_operator_workloads_from_body "$dep_body")
		ds_filtered=$(scen10_gpu_operator_workloads_from_body "$ds_body")

		echo -e "\n  🖥️  클러스터: $selected_cluster_name"
		echo "  📂 Namespace: gpu-operator"
		echo ""
		scen10_print_gpu_operator_workloads "Deployment" "$dep_filtered"
		scen10_print_gpu_operator_workloads "DaemonSet" "$ds_filtered"

		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$dep_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		vl_log_step_pass "$step_name"
		vl_log_phase_pass "1"
		((success_count++))
	else
		local api_fail_body="" api_fail_code=""
		if [[ ! "$dep_code" =~ ^(200|201|202)$ || "$dep_ok" != "true" ]]; then
			api_fail_code="$dep_code"
			api_fail_body="$dep_body"
		else
			api_fail_code="$ds_code"
			api_fail_body="$ds_body"
		fi
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$api_fail_code" "$api_fail_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		record_failure "$step_name" "$api_fail_code" "$api_fail_body"
		vl_log_step_fail "$step_name" "$api_fail_code" "$api_fail_body"
		vl_log_phase_fail "1"
		stage1_ok=false
		((failure_count++))
	fi
    vl_log_phase_sep
	# =============================================================================
	# 2. gpu cluster에 namespace 생성
	# =============================================================================
	vl_log_phase_header "2. (INT-VLA-106) gpu cluster에 namespace 생성"

	local stage2_ok=true

	((step_count++))
	local step_name="2-1. [AT-VLA-S10-001] namespace 생성 (POST)"
	vl_log_step_begin "$step_name"

	if [[ -z "${VL_HTTP_PROVIDER_ID:-}" ]]; then
		scen10_set_cluster_api_headers "$selected_cluster_provider_id" "$selected_cluster_provider_name"
	fi

	local body_ns
	body_ns=$(envsubst '$NAMESPACE $USER_ID' < "$TEMPLATE_DIR/namespace.json")

	echo -e "\n  🖥️  클러스터: $selected_cluster_name"
	echo "  📦 Namespace: $NAMESPACE"
	echo ""

	if call_api_post_with_parsing "/namespaces" "$body_ns" "$step_name" "NAMESPACE" "$NAMESPACE"; then
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		vl_log_step_pass "$step_name"
		((success_count++))
	else
		stage2_ok=false
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "${LAST_FAILURE_HTTP_CODE:-$LAST_HTTP_CODE}" "${LAST_FAILURE_MESSAGE:-}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		record_failure "$step_name" "${LAST_FAILURE_HTTP_CODE:-$LAST_HTTP_CODE}" "${LAST_FAILURE_MESSAGE:-}"
		vl_log_step_fail "$step_name" "${LAST_FAILURE_HTTP_CODE:-$LAST_HTTP_CODE}" "${LAST_FAILURE_MESSAGE:-}"
		((failure_count++))
	fi

	if [[ "$stage2_ok" == true ]]; then
		((step_count++))
		step_name="2-2. [AT-VLA-S10-002] namespace 확인 (GET)"
		vl_log_step_begin "$step_name"

		call_api_get_with_parsing "/namespaces/$NAMESPACE" "$step_name"
		local ns_code="$API_PARSE_HTTP_CODE"
		local ns_body="$API_PARSE_RESPONSE_BODY"
		local ns_ok
		ns_ok=$(printf '%s' "$ns_body" | tr -d '\r' | scen10_jq -r '.success // empty' 2>/dev/null)

		if [[ "$ns_code" =~ ^(200|201|202)$ && "$ns_ok" == "true" ]]; then
			local ns_name
			ns_name=$(printf '%s' "$ns_body" | scen10_jq -r '
				.data.data.metadata.name // .data.metadata.name // .data.name // "-"
			' 2>/dev/null)
			echo ""
			echo "  ✅ Namespace 조회 완료: ${ns_name:-$NAMESPACE}"
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$ns_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			vl_log_step_pass "$step_name"
			((success_count++))
		else
			stage2_ok=false
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$ns_code" "$ns_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			record_failure "$step_name" "$ns_code" "$ns_body"
			vl_log_step_fail "$step_name" "$ns_code" "$ns_body"
			((failure_count++))
		fi
	fi

	if [[ "$stage2_ok" == true ]]; then
		vl_log_phase_pass "2"
	else
		vl_log_phase_fail "2"
	fi
    vl_log_phase_sep

	# =============================================================================
	# 3. gpu 사용하는 pod 생성
	# =============================================================================
	vl_log_phase_header "3. (INT-VLA-108) gpu 사용하는 pod 생성"

	local stage3_ok=true

	((step_count++))
	step_name="3-1. [AT-VLA-S10-005] gpu 클러스터 node 목록 조회 (GET)"
	vl_log_step_begin "$step_name"

	scen10_ensure_cluster_api_headers

	call_api_get_with_parsing "/multi-cluster/nodes" "$step_name"
	local node_code="$API_PARSE_HTTP_CODE"
	local node_body="$API_PARSE_RESPONSE_BODY"
	local node_ok
	node_ok=$(printf '%s' "$node_body" | tr -d '\r' | scen10_jq -r '.success // empty' 2>/dev/null)

	if [[ "$node_code" =~ ^(200|201|202)$ && "$node_ok" == "true" ]]; then
		declare -a node_names=()
		declare -a node_cluster_names=()
		declare -a node_statuses=()
		declare -a node_gpu_used=()
		declare -a node_roles=()

		local nrec nname ncluster nstatus ngpu nrole
		while IFS= read -r nrec; do
			[[ -z "$nrec" ]] && continue
			IFS=$'\x1f' read -r nname ncluster nstatus ngpu nrole <<< "$nrec"
			[[ -z "$nname" || "$nname" == "-" || "$nname" == "null" ]] && continue
			[[ "$nstatus" == "null" || -z "$nstatus" ]] && nstatus="UNKNOWN"
			[[ "$ngpu" != "true" ]] && ngpu="false"
			[[ "$nrole" == "null" || -z "$nrole" ]] && nrole="-"
			node_names+=("$nname")
			node_cluster_names+=("$ncluster")
			node_statuses+=("$nstatus")
			node_gpu_used+=("$ngpu")
			node_roles+=("$nrole")
		done < <(scen10_node_records_from_body "$node_body" "$selected_cluster_name")

		if [[ ${#node_names[@]} -eq 0 ]]; then
			echo ""
			echo "  ⚠️  클러스터 '${selected_cluster_name}'에 조회된 node가 없습니다."
			stage3_ok=false
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$node_code" "No nodes for cluster" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			record_failure "$step_name" "$node_code" "No nodes for cluster: $selected_cluster_name"
			vl_log_step_fail "$step_name" "$node_code" "No nodes for cluster: $selected_cluster_name"
			((failure_count++))
		else
			echo -e "\n  🖥️  클러스터: $selected_cluster_name"
			echo "  📊 총 ${#node_names[@]}개의 node 조회됨"
			echo ""
			printf "     %-4s  %-32s  %-10s  %-10s  %-20s\n" \
				"#" "NODE" "STATUS" "GPU_USED" "ROLE"
			printf "     %-4s  %-32s  %-10s  %-10s  %-20s\n" \
				"---" "--------------------------------" "----------" "----------" "--------------------"
			for i in "${!node_names[@]}"; do
				printf "     %-4s  %-32s  %-10s  %-10s  %-20s\n" \
					"$((i+1))" \
					"${node_names[$i]}" \
					"${node_statuses[$i]}" \
					"${node_gpu_used[$i]}" \
					"${node_roles[$i]}"
			done
			echo ""

			if [[ "${VIOLA_BATCH_S10_PREFLIGHT_DONE:-}" == "1" ]]; then
				if ! scen10_apply_batch_node_selection; then
					stage3_ok=false
					record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$node_code" "Batch node not set" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
					record_failure "$step_name" "$node_code" "Batch node not set"
					vl_log_step_fail "$step_name" "$node_code" "Batch node not set"
					((failure_count++))
				fi
			else
				scen10_interactive_pick_node
			fi

			if [[ "$stage3_ok" == true ]]; then
				record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$node_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				vl_log_step_pass "$step_name"
				((success_count++))
			fi
		fi
	else
		stage3_ok=false
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$node_code" "$node_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		record_failure "$step_name" "$node_code" "$node_body"
		vl_log_step_fail "$step_name" "$node_code" "$node_body"
		((failure_count++))
	fi

	if [[ "$stage3_ok" == true ]]; then
		((step_count++))
		step_name="3-2. [AT-VLA-S10-006] gpu 사용 pod 생성 (POST)"
		vl_log_step_begin "$step_name"

		scen10_ensure_cluster_api_headers

		if ! scen10_set_image_repo_from_image_a; then
			stage3_ok=false
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "422" "IMAGE_A not set" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			record_failure "$step_name" "422" "IMAGE_A not set"
			vl_log_step_fail "$step_name" "422" "IMAGE_A not set"
			((failure_count++))
		else
			export POD_NAME="${resource_prefix}-gpu-pod"

			scen10_prompt_gpu_resource_type

			local body_pod
			body_pod=$(envsubst '$POD_NAME $NAMESPACE $WORKER_NODE_NAME $IMAGE_REPO $GPU_RESOURCE_TYPE' \
				< "$TEMPLATE_DIR/pod.json")

			if call_api_post_with_parsing "/namespaces/$NAMESPACE/pods" "$body_pod" "$step_name" "POD" "$POD_NAME"; then
				record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				vl_log_step_pass "$step_name"
				((success_count++))
			else
				stage3_ok=false
				record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "${LAST_FAILURE_HTTP_CODE:-$LAST_HTTP_CODE}" "${LAST_FAILURE_MESSAGE:-}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				record_failure "$step_name" "${LAST_FAILURE_HTTP_CODE:-$LAST_HTTP_CODE}" "${LAST_FAILURE_MESSAGE:-}"
				vl_log_step_fail "$step_name" "${LAST_FAILURE_HTTP_CODE:-$LAST_HTTP_CODE}" "${LAST_FAILURE_MESSAGE:-}"
				((failure_count++))
			fi
		fi
	fi

	if [[ "$stage3_ok" == true ]]; then
		((step_count++))
		step_name="3-3. [AT-VLA-S10-007] gpu 사용 pod 확인 (GET)"
		vl_log_step_begin "$step_name"

		scen10_ensure_cluster_api_headers

		echo ""
		echo "  ⏳ pod Running 전환 대기 (10초)..."
		sleep 10

		call_api_get_with_parsing "/namespaces/$NAMESPACE/pods/$POD_NAME" "$step_name"
		local pod_code="$API_PARSE_HTTP_CODE"
		local pod_body="$API_PARSE_RESPONSE_BODY"
		local pod_ok pod_phase pod_name_got pod_node_got container_state
		pod_ok=$(printf '%s' "$pod_body" | tr -d '\r' | scen10_jq -r '.success // empty' 2>/dev/null)
		pod_phase=$(printf '%s' "$pod_body" | scen10_jq -r '.data.data.status.phase // .data.status.phase // empty' 2>/dev/null)
		pod_name_got=$(printf '%s' "$pod_body" | scen10_jq -r '.data.data.metadata.name // .data.metadata.name // empty' 2>/dev/null)
		pod_node_got=$(printf '%s' "$pod_body" | scen10_jq -r '.data.nodeName // .data.data.spec.nodeName // empty' 2>/dev/null)
		container_state=$(printf '%s' "$pod_body" | scen10_jq -r '
			.data.data.status.containerStatuses[]? | select(.name == "gpu-burn") | .state |
			if .running != null then "running"
			elif .waiting != null then "waiting"
			elif .terminated != null then "terminated"
			else "unknown" end
		' 2>/dev/null | head -1)

		if [[ "$pod_code" =~ ^(200|201|202)$ && "$pod_ok" == "true" \
			&& "$pod_phase" == "Running" \
			&& "$pod_name_got" == "$POD_NAME" \
			&& "$container_state" == "running" ]]; then
			echo ""
			print_pod_details_from_body "$pod_body"
			if [[ -n "$WORKER_NODE_NAME" && "$pod_node_got" != "$WORKER_NODE_NAME" ]]; then
				echo "  ⚠️  nodeName 불일치: expected=$WORKER_NODE_NAME, got=$pod_node_got"
			fi
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pod_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			vl_log_step_pass "$step_name"
			((success_count++))
		else
			stage3_ok=false
			echo ""
			[[ -n "$pod_body" && "$pod_ok" == "true" ]] && print_pod_details_from_body "$pod_body"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pod_code" "$pod_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			record_failure "$step_name" "$pod_code" "Pod verify failed (phase=$pod_phase, container=$container_state)"
			vl_log_step_fail "$step_name" "$pod_code" "Pod verify failed (phase=$pod_phase, container=$container_state)"
			((failure_count++))
		fi
	fi

	if [[ "$stage3_ok" == true ]]; then
		vl_log_phase_pass "3"
	else
		vl_log_phase_fail "3"
	fi
    vl_log_phase_sep

	# =============================================================================
	# 4. gpu 사용량 부하
	# =============================================================================
	local stage4_ok=false
	vl_log_phase_header "4. (INT-VLA-109) gpu 사용량 부하"

	((step_count++))
	step_name="4-1. [AT-VLA-S10-008] gpu-burn container 로그 조회 (GET)"
	vl_log_step_begin "$step_name"

	scen10_ensure_cluster_api_headers

	if [[ "$stage3_ok" != true ]]; then
		echo ""
		echo "  ⚠️  3단계 실패 — gpu-burn container 로그 조회를 수행할 수 없습니다."
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "422" "3단계 실패로 선행 조건 미충족" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		record_failure "$step_name" "422" "3단계 실패로 선행 조건 미충족"
		vl_log_step_fail "$step_name" "422" "3단계 실패로 선행 조건 미충족"
		vl_log_phase_fail "4"
		((failure_count++))
	elif [[ -z "${POD_NAME:-}" || -z "${NAMESPACE:-}" ]]; then
		echo ""
		echo "  ⚠️  Pod/Namespace 정보 없음 — gpu-burn container 로그 조회를 수행할 수 없습니다."
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "422" "POD_NAME 또는 NAMESPACE 미설정" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		record_failure "$step_name" "422" "POD_NAME 또는 NAMESPACE 미설정"
		vl_log_step_fail "$step_name" "422" "POD_NAME 또는 NAMESPACE 미설정"
		vl_log_phase_fail "4"
		((failure_count++))
	else
		local s10_gpu_burn_sec=60
		local s10_tail_lines=50
		local s10_log_timeout=60
		local s10_container_name="gpu-burn"
		local log_endpoint
		log_endpoint=$(scen10_gpu_container_log_endpoint "$NAMESPACE" "$POD_NAME" "$s10_container_name" \
			"$s10_tail_lines" "$s10_log_timeout")

		echo ""
		echo "  📦 Pod:       $POD_NAME"
		echo "  📦 Container: $s10_container_name"
		echo ""
		echo "  ⏳ gpu-burn ${s10_gpu_burn_sec}초 부하 실행 대기 (pod: ./gpu_burn ${s10_gpu_burn_sec})"
		sleep "$s10_gpu_burn_sec"
		echo ""
		echo "  ⏳ gpu-burn container 로그 조회 (get)"

		local _prev_timeout="${TIMEOUT_SECONDS:-30}"
		export TIMEOUT_SECONDS=$(( s10_log_timeout + 30 ))

		call_api_get_with_parsing "$log_endpoint" "$step_name"
		export TIMEOUT_SECONDS="$_prev_timeout"

		local log_code="$API_PARSE_HTTP_CODE"
		local log_body="$API_PARSE_RESPONSE_BODY"

		if scen10_container_log_is_success "$log_code" "$log_body"; then
			scen10_print_container_log_from_body "$log_body"
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$log_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			vl_log_step_pass "$step_name"
			vl_log_phase_pass "4"
			stage4_ok=true
			((success_count++))
		else
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$log_code" "$log_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			record_failure "$step_name" "$log_code" "$log_body"
			vl_log_step_fail "$step_name" "$log_code" "$log_body"
			vl_log_phase_fail "4"
			((failure_count++))
		fi
	fi
	vl_log_phase_sep

	# =============================================================================
	# 5. UI 확인 (부하 후 GPU graph)
	# =============================================================================

	echo " 5. Viola UI 화면을 확인해주세요"
	echo "  - (INT-VLA-110) 부하 후, graph 확인1 - 대시보드 > GPU cluster 대시보드 확인"
	echo "  - (INT-VLA-111) 부하 후, graph 확인2 - GPU Pod 대시보드 확인"
	echo "  - (INT-VLA-112) 부하 후, graph 확인3 - GPU 대시보드 확인"
	echo ""

	# =============================================================================
	# 시나리오 종료 및 요약
	# ===========================================================================
	
	local total_stages=4
	local success_stages=0
	[[ "$stage1_ok" == true ]] && ((success_stages++))
	[[ "$stage2_ok" == true ]] && ((success_stages++))
	[[ "$stage3_ok" == true ]] && ((success_stages++))
	[[ "$stage4_ok" == true ]] && ((success_stages++))
	local failure_stages=$((total_stages - success_stages))
	local scenario_duration=$(end_scenario_timer "$scenario_name")
	echo ""

	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$success_stages" "$failure_stages"
	
    local _success=0
    [[ $failure_stages -eq 0 ]] && _success=1
	scen10_clear_cluster_api_headers
	viola_tc_report_finish
    finish_scenario_with_logging "$scenario_name" "$_success" 0
}


