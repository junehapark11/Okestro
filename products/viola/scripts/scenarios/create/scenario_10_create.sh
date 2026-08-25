#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 10: GPU 사용하는 Pod 부하 확인 (Create)
# =============================================================================
# AT/INT/tc_name 매핑: report/tc_registry/viola/s10_auto_mat.tsv
# 배치 사전확인이 아래 함수를 source 함:
#   scen10_jq, scen10_cluster_records_from_body, scen10_interactive_pick_cluster,
#   scen10_set/ensure_cluster_api_headers, scen10_node_records_from_body,
#   scen10_interactive_pick_node, scen10_prompt_gpu_resource_type,
#   scenario_10_confirm_gpu_cluster_prereq

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

TEMPLATE_DIR="$PROJECT_ROOT/templates/s10"

# -----------------------------------------------------------------------------
# 공통 유틸
# -----------------------------------------------------------------------------

scen10_jq() {
	"${JQ_PATH:-jq}" "$@"
}

scen10_kv() {
	local label="$1" value="$2"
	if declare -f viola_api_kv_line &>/dev/null; then
		viola_api_kv_line "$label" "$value"
	else
		printf '     %-*s : %s\n' "${VIOLA_API_KV_LABEL_WIDTH:-20}" "$label" "$value"
	fi
}

scen10_blank2() { echo ""; echo ""; }

scen10_prompt_retry_clear() {
	local msg="$1"
	echo -e "${YELLOW}  ⚠️ ${msg}${NC}"
	sleep 1
	printf '\033[1A\033[2K\033[1A\033[2K'
}

scen10_http_ok() {
	[[ "${1:-}" =~ ^(200|201|202)$ ]]
}

scen10_fail_msg_block() {
	echo "  📄 실패 결과"
	scen10_kv "message" "$1"
	echo ""
}

scen10_warn_skip() {
	echo "  ⚠️ $1"
	scen10_blank2
}

scen10_step_open() {
	local step_name="$1"
	((step_count++))
	echo "$step_name"
	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
}

scen10_step_pass() {
	local step_name="$1" http_code="${2:-200}"
	record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" \
		"$(date '+%Y-%m-%d %H:%M:%S.%3N')"
	((success_count++))
	vl_log_step_pass "$step_name"
	scen10_blank2
}

# call_api_* 실패 후(이미 실패 블록·FAIL 라인 출력됨) 기록만
scen10_step_fail_after_api() {
	local step_name="$1" http_code="$2" detail="$3"
	record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$detail" \
		"$(date '+%Y-%m-%d %H:%M:%S.%3N')"
	record_failure "$step_name" "$http_code" "$detail"
	((failure_count++))
	vl_log_step_fail "$step_name" "$http_code" "$detail"
	scen10_blank2
}

# 실패 블록을 직접 출력한 뒤 FAIL 라인만
scen10_step_fail_line() {
	local step_name="$1" http_code="$2" detail="$3"
	record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$detail" \
		"$(date '+%Y-%m-%d %H:%M:%S.%3N')"
	record_failure "$step_name" "$http_code" "$detail"
	((failure_count++))
	_vl_log_emit_step_fail_line "$step_name"
	scen10_blank2
}

# 실패 블록 미출력 상태에서 API/본문 기준 FAIL
scen10_step_fail_api() {
	local step_name="$1" http_code="$2" detail="$3"
	record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$detail" \
		"$(date '+%Y-%m-%d %H:%M:%S.%3N')"
	record_failure "$step_name" "$http_code" "$detail"
	((failure_count++))
	unset VL_LOG_API_FAIL_SUMMARY_DONE
	vl_log_step_fail "$step_name" "$http_code" "$detail"
	scen10_blank2
}

scen10_emit_phase_result() {
	if [[ "${1:-}" == true ]]; then
		_vl_log_emit_phase_pass_line "${VL_LOG_CURRENT_PHASE_TITLE:-}"
	else
		_vl_log_emit_phase_fail_line "${VL_LOG_CURRENT_PHASE_TITLE:-}"
	fi
}

scen10_count_lines() {
	local text="$1" n=0
	[[ -z "$text" ]] && { echo 0; return; }
	n=$(printf '%s\n' "$text" | sed '/^$/d' | wc -l | tr -d ' ')
	echo "${n:-0}"
}

# quiet GET → S10_GET_HTTP / S10_GET_BODY
# usage: scen10_quiet_get <endpoint> <label> [v2|omit_provider]
scen10_quiet_get() {
	local endpoint="$1" label="$2" mode="${3:-}"
	local resp saved_quiet="${VL_API_PRINT_QUIET:-}"
	VL_API_PRINT_QUIET=1
	if [[ "$mode" == "omit_provider" ]]; then
		export VL_HTTP_OMIT_PROVIDER_HEADERS=1
		resp=$(api_get_v2_with_status "$endpoint" "$label")
		unset VL_HTTP_OMIT_PROVIDER_HEADERS
	else
		resp=$(api_get_with_status "$endpoint" "$label")
	fi
	parse_api_response "$resp"
	if [[ -n "$saved_quiet" ]]; then
		VL_API_PRINT_QUIET="$saved_quiet"
	else
		unset VL_API_PRINT_QUIET
	fi
	S10_GET_HTTP="$API_PARSE_HTTP_CODE"
	S10_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

scen10_quiet_get_clusters() {
	scen10_quiet_get "/management/clusters" "${1:-클러스터 목록 조회}" "omit_provider"
}

# -----------------------------------------------------------------------------
# Cluster API headers
# -----------------------------------------------------------------------------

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

scen10_ensure_cluster_api_headers() {
	[[ -z "${VL_HTTP_PROVIDER_ID:-}" ]] && \
		scen10_set_cluster_api_headers "$selected_cluster_provider_id" "$selected_cluster_provider_name"
}

# -----------------------------------------------------------------------------
# Cluster 선택
# -----------------------------------------------------------------------------

scen10_cluster_records_from_body() {
	local body="$1" clean_body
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

scen10_print_cluster_table() {
	printf "     %-4s  %-18s  %-17s  %-11s  %-11s  %-11s\n" \
		"#" "Cluster" "Provider" "Status" "GPU Used" "GPU Status"
	printf "     %-4s  %-18s  %-17s  %-11s  %-11s  %-11s\n" \
		"---" "------------------" "-----------------" "-----------" "-----------" "-----------"
	local i
	for i in "${!cluster_ids[@]}"; do
		printf "     %-4s  %-18s  %-17s  %-11s  %-11s  %-11s\n" \
			"$((i + 1))" \
			"${cluster_names[$i]}" \
			"${cluster_provider_names[$i]}" \
			"${cluster_statuses[$i]}" \
			"${cluster_gpu_used[$i]}" \
			"${cluster_gpu_statuses[$i]}"
	done
}

scen10_interactive_pick_cluster() {
	local n="${#cluster_ids[@]}" range="1" cl_choice=""
	(( n > 1 )) && range="1-${n}"

	echo "  조회된 클러스터: ${n}개"
	echo ""
	while true; do
		read -r -p "  사용할 클러스터 번호 선택 (${range}) > " cl_choice </dev/tty || true
		cl_choice=$(printf "%s" "$cl_choice" | tr -d '[:space:]')
		if [[ "$cl_choice" =~ ^[0-9]+$ ]] && (( cl_choice >= 1 && cl_choice <= n )); then
			break
		fi
		scen10_prompt_retry_clear "목록 ${range} 사이 번호를 입력해 주세요."
	done

	selected_idx=$(( cl_choice - 1 ))
	selected_cluster_name="${cluster_names[$selected_idx]}"
	selected_cluster_provider_id="${cluster_provider_ids[$selected_idx]}"
	selected_cluster_provider_name="${cluster_provider_names[$selected_idx]}"
	if [[ "$selected_cluster_provider_name" == "-" || -z "$selected_cluster_provider_name" ]]; then
		selected_cluster_provider_name="$selected_cluster_name"
	fi
}

scen10_cluster_meets_gpu_req() {
	local idx="${1:-$selected_idx}"
	[[ "${cluster_gpu_used[$idx]:-}" == "true" && "${cluster_gpu_statuses[$idx]:-}" == "true" ]]
}

scen10_print_cluster_selection_result() {
	local idx="${1:-$selected_idx}"
	echo "  📄 선택 결과"
	scen10_kv "clusterName" "${selected_cluster_name:--}"
	scen10_kv "providerName" "${cluster_provider_names[$idx]:--}"
	scen10_kv "clusterStatus" "${cluster_statuses[$idx]:--}"
	scen10_kv "isGpuUsed" "${cluster_gpu_used[$idx]:--}"
	scen10_kv "gpuStatus" "${cluster_gpu_statuses[$idx]:--}"
	scen10_kv "providerId" "${selected_cluster_provider_id:--}"
	echo ""
}

scen10_commit_cluster_selection() {
	local idx="${1:-$selected_idx}"
	if [[ -n "$selected_cluster_provider_id" ]]; then
		scen10_set_cluster_api_headers "$selected_cluster_provider_id" "$selected_cluster_provider_name"
	else
		scen10_clear_cluster_api_headers
	fi
	if declare -f save_resource_id >/dev/null 2>&1; then
		[[ -n "$selected_cluster_provider_id" ]] && save_resource_id "S10_PROVIDER" "$selected_cluster_provider_id"
		[[ -n "$selected_cluster_provider_name" ]] && save_resource_id "S10_CLUSTER_PROVIDER" "$selected_cluster_provider_name"
		[[ -n "$selected_cluster_name" ]] && save_resource_id "S10_CLUSTER" "$selected_cluster_name"
	fi
	scen10_print_cluster_selection_result "$idx"
}

scen10_apply_cluster_selection() {
	local idx="${1:-$selected_idx}"
	scen10_commit_cluster_selection "$idx"
	scen10_cluster_meets_gpu_req "$idx" || return 1
	echo "  ✅ 클러스터 선택 완료"
	echo ""
	return 0
}

# return 1: 목록에 없음 / return 2: GPU 조건 미충족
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
	[[ "$idx" -lt 0 ]] && return 1

	selected_idx=$idx
	selected_cluster_name="${cluster_names[$idx]}"
	selected_cluster_provider_id="${cluster_provider_ids[$idx]}"
	selected_cluster_provider_name="${cluster_provider_names[$idx]}"
	if [[ "$selected_cluster_provider_name" == "-" || -z "$selected_cluster_provider_name" ]]; then
		selected_cluster_provider_name="$selected_cluster_name"
	fi
	echo "  조회된 클러스터: ${#cluster_ids[@]}개"
	echo ""
	scen10_apply_cluster_selection "$idx" || return 2
	return 0
}

scen10_abort_cluster_select() {
	local scenario_name="$1"
	echo "  ❌ 클러스터 선택 실패"
	echo ""
	echo "  ⛔ 필수 사전 단계 실패로 시나리오를 종료합니다."
	echo ""
	end_scenario_timer "$scenario_name" >/dev/null
	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" 0 0
	return 1
}

scen10_fail_cluster_gpu_req() {
	scen10_fail_msg_block "선택한 클러스터가 GPU 시나리오 수행 조건을 충족하지 않습니다."
	scen10_abort_cluster_select "$1"
}

# -----------------------------------------------------------------------------
# Node 선택
# -----------------------------------------------------------------------------

scen10_node_records_from_body() {
	local body="$1" cluster_filter="${2:-}" clean_body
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
				if (.role | length) == 0 then "-" else (.role | join(",")) end
			 elif .role == null then "-"
			 else (.role | tostring) end)
		  ]
		| join("\u001f")
	' <<< "$clean_body" 2>/dev/null
}

scen10_print_node_table() {
	printf "     %-4s  %-32s  %-12s  %-11s  %-20s\n" \
		"#" "Node" "Status" "GPU Used" "Role"
	printf "     %-4s  %-32s  %-12s  %-11s  %-20s\n" \
		"---" "--------------------------------" "------------" "-----------" "--------------------"
	local i
	for i in "${!node_names[@]}"; do
		printf "     %-4s  %-32s  %-12s  %-11s  %-20s\n" \
			"$((i + 1))" \
			"${node_names[$i]}" \
			"${node_statuses[$i]}" \
			"${node_gpu_used[$i]}" \
			"${node_roles[$i]}"
	done
}

scen10_print_node_selection_result() {
	local idx="${1:-$selected_node_idx}"
	echo "  📄 선택 결과"
	scen10_kv "nodeName" "${WORKER_NODE_NAME:--}"
	scen10_kv "status" "${node_statuses[$idx]:--}"
	scen10_kv "isGpuUsed" "${node_gpu_used[$idx]:--}"
	scen10_kv "role" "${node_roles[$idx]:--}"
	echo ""
}

scen10_node_meets_gpu_req() {
	local idx="${1:-$selected_node_idx}"
	[[ "${node_gpu_used[$idx]:-}" == "true" ]]
}

scen10_interactive_pick_node() {
	local n="${#node_names[@]}" range="1" node_choice=""
	(( n > 1 )) && range="1-${n}"

	echo "  조회된 Node: ${n}개"
	echo ""
	while true; do
		read -r -p "  사용할 Node 번호 선택 (${range}) > " node_choice </dev/tty || true
		node_choice=$(printf "%s" "$node_choice" | tr -d '[:space:]')
		if [[ "$node_choice" =~ ^[0-9]+$ ]] && (( node_choice >= 1 && node_choice <= n )); then
			break
		fi
		scen10_prompt_retry_clear "목록 ${range} 사이 번호를 입력해 주세요."
	done

	selected_node_idx=$(( node_choice - 1 ))
	export WORKER_NODE_NAME="${node_names[$selected_node_idx]}"
	if declare -f save_resource_id >/dev/null 2>&1 && [[ "${VIOLA_BATCH_S10_PREFLIGHT_ACTIVE:-}" != "1" ]]; then
		save_resource_id "WORKER_NODE" "$WORKER_NODE_NAME"
	fi
}

# return 1: 미설정/목록에 없음
scen10_apply_batch_node_selection() {
	export WORKER_NODE_NAME="${VIOLA_BATCH_S10_WORKER_NODE_NAME:-}"
	[[ -z "$WORKER_NODE_NAME" ]] && return 1
	local idx=-1 i
	for i in "${!node_names[@]}"; do
		if [[ "${node_names[$i]}" == "$WORKER_NODE_NAME" ]]; then
			idx=$i
			break
		fi
	done
	[[ "$idx" -lt 0 ]] && return 1
	selected_node_idx=$idx
	if declare -f save_resource_id >/dev/null 2>&1; then
		save_resource_id "WORKER_NODE" "$WORKER_NODE_NAME"
	fi
	echo "  조회된 Node: ${#node_names[@]}개"
	echo ""
	return 0
}

# -----------------------------------------------------------------------------
# GPU 워크로드 (Deployment / DaemonSet)
# -----------------------------------------------------------------------------

scen10_gpu_operator_workloads_from_body() {
	local body="$1" clean_body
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

scen10_print_gpu_workload_get_result() {
	local kind="$1" count_label="$2" filtered="$3"
	local count item name status pods
	count=$(scen10_count_lines "$filtered")
	echo "  📄 GET 결과"
	scen10_kv "clusterName" "${selected_cluster_name:--}"
	scen10_kv "namespace" "gpu-operator"
	scen10_kv "$count_label" "${count:-0}"
	echo ""
	[[ -z "$filtered" ]] && return 0
	while IFS= read -r item; do
		[[ -z "$item" ]] && continue
		name=$(printf '%s' "$item" | scen10_jq -r '.name // "-"' 2>/dev/null)
		status=$(printf '%s' "$item" | scen10_jq -r '.status // "-"' 2>/dev/null)
		pods=$(printf '%s' "$item" | scen10_jq -r '.pod // "-"' 2>/dev/null)
		echo "     ▪ ${kind}"
		scen10_kv "name" "${name:--}"
		scen10_kv "status" "${status:--}"
		scen10_kv "pods" "${pods:--}"
		echo ""
	done <<< "$filtered"
}

# HTTP 성공이어도 gpu-operator 대상 count=0 이면 FAIL
scen10_gpu_workload_get_step() {
	local step_name="$1" endpoint="$2" kind="$3" count_label="$4"
	local code body filtered count msg

	scen10_step_open "$step_name"
	scen10_quiet_get "$endpoint" "$step_name"
	code="$S10_GET_HTTP"
	body="$S10_GET_BODY"

	if scen10_http_ok "$code" && api_response_body_success "$body"; then
		filtered=$(scen10_gpu_operator_workloads_from_body "$body")
		count=$(scen10_count_lines "$filtered")
		scen10_print_gpu_workload_get_result "$kind" "$count_label" "$filtered"
		if [[ "${count:-0}" -gt 0 ]]; then
			scen10_step_pass "$step_name" "$code"
			return 0
		fi
		msg="gpu-operator Namespace에서 ${kind}를 찾을 수 없습니다."
		scen10_fail_msg_block "$msg"
		scen10_step_fail_line "$step_name" "$code" "$msg"
		return 1
	fi

	scen10_step_fail_api "$step_name" "$code" "$body"
	return 1
}

# -----------------------------------------------------------------------------
# GPU Pod · 이미지 · 리소스 타입 · 로그
# -----------------------------------------------------------------------------

scen10_set_image_repo_from_image_a() {
	local _image_a="${IMAGE_A:-}"
	if [[ -z "$_image_a" ]]; then
		export IMAGE_REPO=""
		return 1
	fi
	if [[ "$_image_a" == */library/nginx-golden:* ]]; then
		export IMAGE_REPO="${_image_a%%/library/nginx-golden:*}"
	else
		export IMAGE_REPO="${_image_a%%/*}"
	fi
	return 0
}

scen10_print_resource_type_result() {
	echo "  📄 선택 결과"
	scen10_kv "resourceType" "$GPU_RESOURCE_TYPE"
	echo ""
}

scen10_prompt_gpu_resource_type() {
	if [[ -n "${VIOLA_BATCH_S10_GPU_RESOURCE_TYPE:-}" ]]; then
		export GPU_RESOURCE_TYPE="${VIOLA_BATCH_S10_GPU_RESOURCE_TYPE}"
		scen10_print_resource_type_result
		return 0
	fi

	declare -a gpu_resource_options=(
		"nvidia.com/gpu"
		"nvidia.com/mig-1g.5gb"
		"nvidia.com/mig-2g.10gb"
		"nvidia.com/gpu.shared"
	)
	local custom_idx=$((${#gpu_resource_options[@]} + 1))
	local i gpu_choice="" custom_val=""

	echo "  GPU 리소스 타입을 선택하세요."
	echo ""
	for i in "${!gpu_resource_options[@]}"; do
		printf "  [%d] %s\n" "$((i + 1))" "${gpu_resource_options[$i]}"
	done
	printf "  [%d] 직접 입력\n" "$custom_idx"
	echo ""

	while true; do
		read -r -p "  GPU 리소스 타입 선택 (1-${custom_idx}) > " gpu_choice
		gpu_choice=$(printf "%s" "$gpu_choice" | tr -d '[:space:]')
		if [[ "$gpu_choice" =~ ^[0-9]+$ ]] && (( gpu_choice >= 1 && gpu_choice <= ${#gpu_resource_options[@]} )); then
			export GPU_RESOURCE_TYPE="${gpu_resource_options[$((gpu_choice - 1))]}"
			break
		fi
		if [[ "$gpu_choice" =~ ^[0-9]+$ ]] && (( gpu_choice == custom_idx )); then
			read -r -p "  >> GPU_RESOURCE_TYPE 직접 입력: " custom_val
			custom_val=$(printf "%s" "$custom_val" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
			if [[ -n "$custom_val" ]]; then
				export GPU_RESOURCE_TYPE="$custom_val"
				break
			fi
			scen10_prompt_retry_clear "값을 입력해 주세요."
			continue
		fi
		scen10_prompt_retry_clear "목록 1-${custom_idx} 사이 번호를 입력해 주세요."
	done

	echo ""
	scen10_print_resource_type_result
}

scen10_gpu_container_log_endpoint() {
	local ns="${1:-}" pod="${2:-}" container="${3:-gpu-burn}"
	local tail_lines="${4:-50}" timeout_sec="${5:-180}"
	printf '/namespaces/%s/pods/%s/containers/%s?tailingLines=%s&timeoutSecond=%s' \
		"$ns" "$pod" "$container" "$tail_lines" "$timeout_sec"
}

scen10_container_log_text_from_body() {
	local body="$1" log_text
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

scen10_container_log_is_success() {
	local http_code="$1" body="$2" log_text
	scen10_http_ok "$http_code" || return 1
	api_response_body_success "$body" && return 0
	log_text=$(scen10_container_log_text_from_body "$body")
	[[ -n "$log_text" && "$log_text" != "null" ]] || return 1
	printf '%s' "$log_text" | grep -qE 'GPU|Burning for|gpu-burn|MIG '
}

scen10_print_container_log_from_body() {
	local body="$1" log_text
	log_text=$(scen10_container_log_text_from_body "$body")
	echo "     ▪ Container Log (tailLines=50)"
	if [[ -n "$log_text" && "$log_text" != "null" ]]; then
		printf '%s\n' "$log_text" | sed 's/^/     /'
	else
		echo "     (로그 본문을 파싱하지 못했습니다)"
	fi
	echo ""
}

scen10_print_pod_verify_kv() {
	local body="$1"
	local pod_name ns_name node_name pod_ip phase has_gpu container_name container_state ready_disp
	local rec

	rec=$(printf '%s' "$body" | scen10_jq -r '
		[
			(.data.data.metadata.name // .data.metadata.name // ""),
			(.data.data.metadata.namespace // .data.metadata.namespace // ""),
			(.data.nodeName // .data.data.spec.nodeName // .data.spec.nodeName // ""),
			(.data.data.status.podIP // .data.status.podIP // ""),
			(.data.data.status.phase // .data.status.phase // ""),
			(.data.hasGpu // false | tostring),
			((.data.data.status.containerStatuses // .data.status.containerStatuses // [])
				| map(select(.name == "gpu-burn")) | .[0].name // "gpu-burn"),
			((.data.data.status.containerStatuses // .data.status.containerStatuses // [])
				| map(select(.name == "gpu-burn")) | .[0].state
				| if .running != null then "Running"
				  elif .waiting != null then "Waiting"
				  elif .terminated != null then "Terminated"
				  else "Unknown" end),
			((.data.data.status.containerStatuses // .data.status.containerStatuses // [])
				| map(select(.name == "gpu-burn")) | .[0].ready // false | tostring)
		] | join("\u001f")
	' 2>/dev/null)

	IFS=$'\x1f' read -r pod_name ns_name node_name pod_ip phase has_gpu container_name container_state ready_disp <<< "$rec"
	[[ -z "$ns_name" || "$ns_name" == "null" ]] && ns_name="${NAMESPACE:--}"
	[[ "$ready_disp" == "true" ]] || ready_disp="false"

	echo "     ▪ Pod"
	scen10_kv "name" "${pod_name:--}"
	scen10_kv "namespace" "${ns_name:--}"
	scen10_kv "nodeName" "${node_name:--}"
	scen10_kv "podIP" "${pod_ip:--}"
	scen10_kv "phase" "${phase:--}"
	scen10_kv "hasGpu" "${has_gpu:-false}"
	scen10_kv "container" "${container_name:--}"
	scen10_kv "containerStatus" "${container_state:--}"
	scen10_kv "ready" "$ready_disp"
	echo ""
}

# -----------------------------------------------------------------------------
# 사전 확인
# -----------------------------------------------------------------------------

scenario_10_confirm_gpu_cluster_prereq() {
	echo ""
	ui_divider thin
	echo "[사전 확인] 시나리오 10 - GPU 클러스터"
	ui_divider thin
	echo ""
	echo "  ℹ️ GPU 클러스터 구축 여부를 확인합니다."
	echo ""

	local _gpu_q="" _n
	read -r -p "  GPU 클러스터가 구축되어 있나요? (y/n): " _gpu_q
	echo ""

	_n=$(printf "%s" "$_gpu_q" | tr '[:upper:]' '[:lower:]' | sed -e 's/^\s*//' -e 's/\s*$//')
	if [[ "$_n" == "y" || "$_n" == "yes" ]]; then
		echo "  ✅ 사전 확인 완료"
		echo ""
		return 0
	fi

	echo "  ❌ 사전 확인 실패"
	scen10_kv "message" "GPU 클러스터 구축이 확인되지 않았습니다."
	scen10_kv "action" "GPU 클러스터 구축 요구사항을 확인한 후 다시 실행하세요."
	echo ""
	return 1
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

	# -------------------------------------------------------------------------
	# 0. 클러스터 선택 (사전 조건 — PASS 없음)
	# -------------------------------------------------------------------------
	vl_log_phase_header "0. 클러스터 선택"
	echo ""
	echo "  🔍 클러스터 목록 조회 중..."
	echo ""

	scen10_quiet_get_clusters "클러스터 목록 조회"
	local cl_code="$S10_GET_HTTP"
	local cl_body="$S10_GET_BODY"

	declare -a cluster_ids=()
	declare -a cluster_names=()
	declare -a cluster_provider_names=()
	declare -a cluster_statuses=()
	declare -a cluster_gpu_used=()
	declare -a cluster_gpu_statuses=()
	declare -a cluster_provider_ids=()

	if ! scen10_http_ok "$cl_code" || ! api_response_body_success "$cl_body"; then
		echo "  📄 실패 결과"
		scen10_kv "HTTP" "${cl_code:--}"
		scen10_kv "message" "클러스터 목록 조회에 실패했습니다."
		echo ""
		scen10_abort_cluster_select "$scenario_name"
		return 1
	fi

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
		local _data_len fail_msg="조회된 클러스터가 없습니다."
		_data_len=$(printf '%s' "$cl_body" | tr -d '\r' | scen10_jq -r \
			'if (.data | type) == "array" then (.data | length) else 0 end' 2>/dev/null)
		if [[ "${_data_len:-0}" -gt 0 ]]; then
			fail_msg="data 배열(${_data_len}건)은 있으나 파싱에 실패했습니다."
		fi
		echo "  📄 조회 결과"
		scen10_kv "HTTP" "${cl_code:-200}"
		scen10_kv "clusterCount" "0"
		echo ""
		scen10_fail_msg_block "$fail_msg"
		scen10_abort_cluster_select "$scenario_name"
		return 1
	fi

	echo "  📄 조회 결과"
	scen10_print_cluster_table
	echo ""

	if [[ "${VIOLA_BATCH_S10_PREFLIGHT_DONE:-}" == "1" ]]; then
		local _batch_rc=0
		scen10_apply_batch_cluster_selection || _batch_rc=$?
		if [[ "$_batch_rc" -eq 1 ]]; then
			scen10_fail_msg_block \
				"배치 사전 확인 클러스터(${VIOLA_BATCH_S10_CLUSTER_NAME:-})를 목록에서 찾을 수 없습니다."
			scen10_abort_cluster_select "$scenario_name"
			return 1
		fi
		if [[ "$_batch_rc" -eq 2 ]]; then
			scen10_fail_cluster_gpu_req "$scenario_name"
			return 1
		fi
	else
		scen10_interactive_pick_cluster
		echo ""
		if ! scen10_apply_cluster_selection; then
			scen10_fail_cluster_gpu_req "$scenario_name"
			return 1
		fi
	fi

	# -------------------------------------------------------------------------
	# 1. GPU 리소스 확인
	# -------------------------------------------------------------------------
	local stage1_ok=true
	vl_log_phase_header "1.(INT-VLA-107) GPU 리소스 확인"
	scen10_ensure_cluster_api_headers

	if ! scen10_gpu_workload_get_step \
		"1-1. [AT-VLA-S10-003] GPU Deployment 확인 (GET)" \
		"/multi-cluster/deployments" "Deployment" "deploymentCount"; then
		stage1_ok=false
	fi
	if ! scen10_gpu_workload_get_step \
		"1-2. [AT-VLA-S10-004] GPU DaemonSet 확인 (GET)" \
		"/multi-cluster/daemonsets" "DaemonSet" "daemonSetCount"; then
		stage1_ok=false
	fi
	scen10_emit_phase_result "$stage1_ok"

	# -------------------------------------------------------------------------
	# 2. GPU 클러스터에 Namespace 생성
	# -------------------------------------------------------------------------
	vl_log_phase_header "2.(INT-VLA-106) GPU 클러스터에 Namespace 생성"
	local stage2_ok=true
	local step_name body_ns
	scen10_ensure_cluster_api_headers

	step_name="2-1. [AT-VLA-S10-001] Namespace 생성 (POST)"
	scen10_step_open "$step_name"
	body_ns=$(envsubst '$NAMESPACE $USER_ID' < "$TEMPLATE_DIR/namespace.json")

	if call_api_post_with_parsing "/namespaces" "$body_ns" "$step_name" "NAMESPACE" "$NAMESPACE"; then
		scen10_step_pass "$step_name" "$LAST_HTTP_CODE"
	else
		stage2_ok=false
		scen10_step_fail_after_api "$step_name" \
			"${LAST_FAILURE_HTTP_CODE:-$LAST_HTTP_CODE}" "${LAST_FAILURE_MESSAGE:-}"
		scen10_warn_skip "Namespace 생성 실패로 이후 확인 단계를 건너뜁니다."
	fi

	if [[ "$stage2_ok" == true ]]; then
		step_name="2-2. [AT-VLA-S10-002] Namespace 확인 (GET)"
		scen10_step_open "$step_name"
		export VL_API_RESOURCE_NAME="$NAMESPACE"
		if call_api_get_with_parsing "/namespaces/$NAMESPACE" "$step_name"; then
			unset VL_API_RESOURCE_NAME
			local ns_code="$API_PARSE_HTTP_CODE" ns_body="$API_PARSE_RESPONSE_BODY"
			if api_response_body_success "$ns_body"; then
				scen10_step_pass "$step_name" "$ns_code"
			else
				stage2_ok=false
				scen10_step_fail_api "$step_name" "$ns_code" "$ns_body"
			fi
		else
			unset VL_API_RESOURCE_NAME
			stage2_ok=false
			scen10_step_fail_after_api "$step_name" \
				"${API_PARSE_HTTP_CODE:-}" "${API_PARSE_RESPONSE_BODY:-}"
		fi
	fi
	scen10_emit_phase_result "$stage2_ok"

	# -------------------------------------------------------------------------
	# 3. GPU 사용 Pod 생성
	# -------------------------------------------------------------------------
	vl_log_phase_header "3.(INT-VLA-108) GPU 사용 Pod 생성"
	local stage3_ok=true
	local selected_node_idx=-1

	# --- 3-1 Node 확인 ---
	step_name="3-1. [AT-VLA-S10-005] GPU 클러스터 Node 확인 (GET)"
	scen10_step_open "$step_name"
	scen10_ensure_cluster_api_headers

	if ! call_api_get_with_parsing "/multi-cluster/nodes" "$step_name"; then
		stage3_ok=false
		scen10_step_fail_after_api "$step_name" \
			"${API_PARSE_HTTP_CODE:-}" "${API_PARSE_RESPONSE_BODY:-}"
		scen10_warn_skip "Node 확인 실패로 이후 Pod 생성 단계를 건너뜁니다."
	else
		local node_code="$API_PARSE_HTTP_CODE" node_body="$API_PARSE_RESPONSE_BODY"
		declare -a node_names=()
		declare -a node_cluster_names=()
		declare -a node_statuses=()
		declare -a node_gpu_used=()
		declare -a node_roles=()

		if ! api_response_body_success "$node_body"; then
			stage3_ok=false
			scen10_step_fail_api "$step_name" "$node_code" "$node_body"
			scen10_warn_skip "Node 확인 실패로 이후 Pod 생성 단계를 건너뜁니다."
		else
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
				scen10_print_node_table
				echo ""
				echo "  조회된 Node: 0개"
				echo ""
				scen10_fail_msg_block "클러스터 '${selected_cluster_name}'에 조회된 Node가 없습니다."
				stage3_ok=false
				scen10_step_fail_line "$step_name" "$node_code" "No nodes for cluster: $selected_cluster_name"
				scen10_warn_skip "Node 확인 실패로 이후 Pod 생성 단계를 건너뜁니다."
			else
				scen10_print_node_table
				echo ""

				if [[ "${VIOLA_BATCH_S10_PREFLIGHT_DONE:-}" == "1" ]]; then
					if ! scen10_apply_batch_node_selection; then
						scen10_fail_msg_block \
							"배치 사전 확인 Node(${VIOLA_BATCH_S10_WORKER_NODE_NAME:-})를 목록에서 찾을 수 없습니다."
						stage3_ok=false
						scen10_step_fail_line "$step_name" "$node_code" "Batch node not set"
						scen10_warn_skip "Node 선택 실패로 이후 Pod 생성 단계를 건너뜁니다."
					fi
				else
					scen10_interactive_pick_node
					echo ""
				fi

				if [[ "$stage3_ok" == true ]]; then
					scen10_print_node_selection_result "$selected_node_idx"
					if ! scen10_node_meets_gpu_req "$selected_node_idx"; then
						scen10_fail_msg_block "선택한 Node가 GPU 시나리오 수행 조건을 충족하지 않습니다."
						stage3_ok=false
						scen10_step_fail_line "$step_name" "$node_code" "Node isGpuUsed=false"
						scen10_warn_skip "Node 선택 실패로 이후 Pod 생성 단계를 건너뜁니다."
					else
						scen10_step_pass "$step_name" "$node_code"
					fi
				fi
			fi
		fi
	fi

	# --- 3-2 Pod 생성 ---
	if [[ "$stage3_ok" == true ]]; then
		step_name="3-2. [AT-VLA-S10-006] GPU 사용 Pod 생성 (POST)"
		scen10_step_open "$step_name"
		scen10_ensure_cluster_api_headers

		if ! scen10_set_image_repo_from_image_a; then
			stage3_ok=false
			echo "  📄 실패 결과"
			scen10_kv "HTTP" "422"
			scen10_kv "message" "IMAGE_A not set"
			echo ""
			scen10_step_fail_line "$step_name" "422" "IMAGE_A not set"
			scen10_warn_skip "Pod 생성 실패로 이후 확인 단계를 건너뜁니다."
		else
			export POD_NAME="${resource_prefix}-gpu-pod"
			scen10_prompt_gpu_resource_type
			local body_pod
			body_pod=$(envsubst '$POD_NAME $NAMESPACE $WORKER_NODE_NAME $IMAGE_REPO $GPU_RESOURCE_TYPE' \
				< "$TEMPLATE_DIR/pod.json")

			if call_api_post_with_parsing "/namespaces/$NAMESPACE/pods" "$body_pod" "$step_name" "POD" "$POD_NAME"; then
				scen10_step_pass "$step_name" "$LAST_HTTP_CODE"
			else
				stage3_ok=false
				scen10_step_fail_after_api "$step_name" \
					"${LAST_FAILURE_HTTP_CODE:-$LAST_HTTP_CODE}" "${LAST_FAILURE_MESSAGE:-}"
				scen10_warn_skip "Pod 생성 실패로 이후 확인 단계를 건너뜁니다."
			fi
		fi
	fi

	# --- 3-3 Pod 확인 ---
	if [[ "$stage3_ok" == true ]]; then
		step_name="3-3. [AT-VLA-S10-007] GPU 사용 Pod 확인 (GET)"
		scen10_step_open "$step_name"
		scen10_ensure_cluster_api_headers

		echo "  ⏳ Pod Running 상태 확인을 위해 10초 대기 중..."
		sleep 10
		echo ""

		export VL_API_RESOURCE_NAME="$POD_NAME"
		call_api_get_with_parsing "/namespaces/$NAMESPACE/pods/$POD_NAME" "$step_name"
		unset VL_API_RESOURCE_NAME

		local pod_code="$API_PARSE_HTTP_CODE" pod_body="$API_PARSE_RESPONSE_BODY"
		local pod_ok pod_phase pod_name_got pod_node_got container_state
		pod_ok=$(printf '%s' "$pod_body" | tr -d '\r' | scen10_jq -r '.success // empty' 2>/dev/null)
		pod_phase=$(printf '%s' "$pod_body" | scen10_jq -r \
			'.data.data.status.phase // .data.status.phase // empty' 2>/dev/null)
		pod_name_got=$(printf '%s' "$pod_body" | scen10_jq -r \
			'.data.data.metadata.name // .data.metadata.name // empty' 2>/dev/null)
		pod_node_got=$(printf '%s' "$pod_body" | scen10_jq -r \
			'.data.nodeName // .data.data.spec.nodeName // empty' 2>/dev/null)
		container_state=$(printf '%s' "$pod_body" | scen10_jq -r '
			.data.data.status.containerStatuses[]? | select(.name == "gpu-burn") | .state |
			if .running != null then "running"
			elif .waiting != null then "waiting"
			elif .terminated != null then "terminated"
			else "unknown" end
		' 2>/dev/null | head -1)

		if scen10_http_ok "$pod_code" && [[ "$pod_ok" == "true" \
			&& "$pod_phase" == "Running" \
			&& "$pod_name_got" == "$POD_NAME" \
			&& "$container_state" == "running" ]]; then
			scen10_print_pod_verify_kv "$pod_body"
			if [[ -n "$WORKER_NODE_NAME" && "$pod_node_got" != "$WORKER_NODE_NAME" ]]; then
				echo "  ⚠️  nodeName 불일치: expected=$WORKER_NODE_NAME, got=$pod_node_got"
				echo ""
			fi
			scen10_step_pass "$step_name" "$pod_code"
		else
			stage3_ok=false
			[[ -n "$pod_body" && "$pod_ok" == "true" ]] && scen10_print_pod_verify_kv "$pod_body"
			scen10_step_fail_api "$step_name" "$pod_code" \
				"Pod verify failed (phase=$pod_phase, container=$container_state)"
		fi
	fi
	scen10_emit_phase_result "$stage3_ok"

	# -------------------------------------------------------------------------
	# 4. GPU 사용량 부하
	# -------------------------------------------------------------------------
	local stage4_ok=false stage4_skipped=false
	vl_log_phase_header "4.(INT-VLA-109) GPU 사용량 부하"

	step_name="4-1. [AT-VLA-S10-008] gpu-burn Container 로그 확인 (GET)"
	scen10_step_open "$step_name"
	scen10_ensure_cluster_api_headers

	if [[ "$stage3_ok" != true || -z "${POD_NAME:-}" || -z "${NAMESPACE:-}" ]]; then
		echo "  📄 확인 결과"
		scen10_kv "message" "GPU 사용 Pod가 없어 로그 확인을 수행할 수 없습니다."
		echo ""
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" \
			"SKIP: GPU Pod 없음" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		((skip_count++)) || true
		_vl_log_emit_step_skip_line "$step_name"
		scen10_blank2
		_vl_log_emit_phase_skip_line "${VL_LOG_CURRENT_PHASE_TITLE:-}"
		stage4_skipped=true
	else
		local s10_gpu_burn_sec=60 s10_tail_lines=50 s10_log_timeout=60 s10_container_name="gpu-burn"
		local log_endpoint log_code log_body _prev_timeout
		log_endpoint=$(scen10_gpu_container_log_endpoint "$NAMESPACE" "$POD_NAME" "$s10_container_name" \
			"$s10_tail_lines" "$s10_log_timeout")

		echo "  📄 확인 정보"
		scen10_kv "pod" "$POD_NAME"
		scen10_kv "container" "$s10_container_name"
		echo ""
		echo "  ⏳ gpu-burn 부하 실행을 위해 ${s10_gpu_burn_sec}초 대기 중..."
		sleep "$s10_gpu_burn_sec"
		echo ""

		_prev_timeout="${TIMEOUT_SECONDS:-30}"
		export TIMEOUT_SECONDS=$(( s10_log_timeout + 30 ))
		scen10_quiet_get "$log_endpoint" "$step_name"
		export TIMEOUT_SECONDS="$_prev_timeout"

		log_code="$S10_GET_HTTP"
		log_body="$S10_GET_BODY"

		if scen10_container_log_is_success "$log_code" "$log_body"; then
			print_api_success "📥 GET 결과:" "$log_code" "$log_body" \
				"📥 GET 성공: HTTP $log_code" "$step_name"
			scen10_print_container_log_from_body "$log_body"
			scen10_step_pass "$step_name" "$log_code"
			_vl_log_emit_phase_pass_line "${VL_LOG_CURRENT_PHASE_TITLE:-}"
			stage4_ok=true
		else
			viola_parse_api_failure "$log_code" "${log_body:-}"
			_vl_log_api_emit_failure_block "$log_code" "$VIOLA_FAIL_RESULT_CODE" \
				"$VIOLA_FAIL_SUCCESS" "$VIOLA_FAIL_RAW_MESSAGE" "📄 실패 결과"
			scen10_step_fail_line "$step_name" "$log_code" "$log_body"
			_vl_log_emit_phase_fail_line "${VL_LOG_CURRENT_PHASE_TITLE:-}"
		fi
	fi

	# -------------------------------------------------------------------------
	# 5. UI 확인 (부하 후 GPU graph)
	# -------------------------------------------------------------------------
	vl_log_phase_header "5. GPU 부하 결과 확인"
	echo ""
	echo "  ℹ️ GPU 부하 실행 결과를 VIOLA 포털에서 직접 확인해 주세요."
	echo ""
	echo "  [INT-VLA-110] 부하 후 그래프 확인 1"
	scen10_kv "확인 위치" "대시보드 > GPU 클러스터 대시보드"
	echo ""
	echo "  [INT-VLA-111] 부하 후 그래프 확인 2"
	scen10_kv "확인 위치" "GPU Pod 대시보드"
	echo ""
	echo "  [INT-VLA-112] 부하 후 그래프 확인 3"
	scen10_kv "확인 위치" "GPU 대시보드"
	echo ""

	# -------------------------------------------------------------------------
	# 시나리오 종료 및 요약
	# -------------------------------------------------------------------------
	local total_stages=4 success_stages=0 skip_stages=0
	[[ "$stage1_ok" == true ]] && ((success_stages++))
	[[ "$stage2_ok" == true ]] && ((success_stages++))
	[[ "$stage3_ok" == true ]] && ((success_stages++))
	[[ "$stage4_ok" == true ]] && ((success_stages++))
	[[ "${stage4_skipped:-}" == true ]] && ((skip_stages++))
	local failure_stages=$((total_stages - success_stages - skip_stages))
	local scenario_duration
	scenario_duration=$(end_scenario_timer "$scenario_name")
	echo ""

	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" \
		"$success_stages" "$failure_stages" "$skip_stages"

	local _success=0
	[[ $failure_stages -eq 0 ]] && _success=1
	scen10_clear_cluster_api_headers
	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}
