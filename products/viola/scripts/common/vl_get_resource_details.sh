#!/bin/bash
# Viola create 시나리오 — GET 응답 본문 파싱·출력·verify 콜백

# 메뉴 셸에 이전 버전이 남아 있어도 항상 최신 함수로 다시 정의한다.
VL_GET_RESOURCE_DETAILS_LOADED="true"

# GET 결과 KV — POST 결과와 동일 들여쓰기 (스페이스 5, 라벨 폭 20)
vl_get_kv_line() {
	local label="$1" value="$2"
	[[ -z "$value" || "$value" == "null" ]] && return 0
	if declare -f viola_api_kv_line &>/dev/null; then
		viola_api_kv_line "$label" "$value"
	else
		printf '     %-*s : %s\n' "${VIOLA_API_KV_LABEL_WIDTH:-20}" "$label" "$value"
	fi
}

vl_get_resource_detail_sep() {
	printf '   %s\n' '──────────────────────────────────'
}

_vl_jq_has() { [[ -n "$1" && "$1" != "null" ]]; }

_vl_jq_join() { echo "$1" | jq -r 'join(", ")' 2>/dev/null; }

_vl_echo_get() { echo "  📄 GET 결과"; }

_vl_note_if_all_empty() {
	local note="$1"; shift
	local v
	for v in "$@"; do
		_vl_jq_has "$v" && return 0
	done
	vl_get_kv_line "note" "$note"
}

_vl_dash() { printf '%*s' "$1" '' | tr ' ' '-'; }

_vl_max_len() {
	local w="$1"; shift
	local s
	for s in "$@"; do
		(( ${#s} > w )) && w=${#s}
	done
	printf '%s' "$w"
}

# stderr 테이블: (width value)... last_unpadded
_vl_table_row() {
	local fmt="" w v
	local -a vals=()
	while (( $# > 1 )); do
		w="$1"; v="$2"; shift 2
		fmt+='%-*s '
		vals+=("$w" "$v")
	done
	printf "     ${fmt}%s\n" "${vals[@]}" "$1" >&2
}

_vl_lines_to_array() {
	local -n _vl_arr=$1
	local src="$2"
	_vl_arr=()
	[[ -z "$src" ]] && return 0
	local line
	while IFS= read -r line || [[ -n "$line" ]]; do
		[[ -n "$line" && "$line" != "null" ]] && _vl_arr+=("$line")
	done <<< "$src"
}

_vl_data_field() {
	local body="$1" name="$2" field="$3" default="${4:--}"
	local v
	v=$(echo "$body" | jq -r --arg n "$name" --arg f "$field" \
		'.data[] | select(.name==$n) | .[$f] // empty' 2>/dev/null)
	_vl_jq_has "$v" && printf '%s' "$v" || printf '%s' "$default"
}

_vl_emit_check() {
	printf "%s|%s|%s" "$1" "$2" "$3"
	[[ $# -ge 4 ]] && printf "|%s" "$4"
}

api_response_body_success() {
	[[ "$(echo "$1" | jq -r '.success // empty' 2>/dev/null)" == "true" ]]
}

vl_jq_pick_data() {
	local body="$1" key="$2"
	echo "$body" | jq -r "
		.data.data.data.${key} // .data.data.${key} //
		.result.data.${key} // .data.${key} // .value.data.${key} // empty" 2>/dev/null
}

vl_jq_meta_from_body() {
	local body="$1" field="$2"
	echo "$body" | jq -r "
		.data.data.data.metadata.${field} // .data.data.metadata.${field} //
		.result.data.metadata.${field} // .data.metadata.${field} // empty" 2>/dev/null
}

print_verbs() {
	local verbs="$1"
	_vl_jq_has "$verbs" || return 0
	vl_get_kv_line "verbs" "$(_vl_jq_join "$verbs")"
}

_pv_phase_from_body() {
	echo "$1" | jq -r '.data.data.data.status.phase // .data.data.status.phase // .result.data.status.phase // empty' 2>/dev/null
}

# check_* stdout 파싱 — VL_CHECK_OK, VL_CHECK_HTTP, VL_CHECK_BODY, VL_CHECK_EXTRA
vl_capture_check_output() {
	local field_count="${1:-3}"
	shift
	local fn="$1"
	shift
	local result first_line
	result=$("$fn" "$@")
	first_line=$(echo "$result" | head -1)
	VL_CHECK_OK=$(echo "$first_line" | cut -d'|' -f1 | tr -d ' \n\r')
	VL_CHECK_HTTP=$(echo "$first_line" | cut -d'|' -f2 | tr -d ' \n\r')
	if [[ "$field_count" == "4" ]]; then
		VL_CHECK_EXTRA=$(echo "$first_line" | cut -d'|' -f4 | tr -d ' \n\r')
		VL_CHECK_BODY=$(echo "$result" | cut -d'|' -f3-)
	else
		VL_CHECK_EXTRA=""
		VL_CHECK_BODY=$(echo "$result" | cut -d'|' -f3-)
	fi
}

_vl_verify_named_from_body() {
	local body="$1" fallback="$2" missing_msg="$3"
	_vl_echo_get
	if ! api_response_body_success "$body"; then
		viola_api_kv_line "message" "$missing_msg"
		return 1
	fi
	local name
	name=$(vl_jq_meta_from_body "$body" "name")
	[[ -z "$name" || "$name" == "null" ]] && name="$fallback"
	if [[ -z "$name" || "$name" == "null" ]]; then
		viola_api_kv_line "message" "$missing_msg"
		return 1
	fi
	viola_api_kv_line "name" "$name"
}

# -----------------------------------------------------------------------------
# GET 상세 출력 (시나리오 3~11)
# -----------------------------------------------------------------------------

print_deployment_details_from_body() {
	local response_body="$1"
	local index_label="$2"
	local dep_name
	dep_name=$(echo "$response_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
	local dep_selector
	dep_selector=$(echo "$response_body" | jq -c '.data.data.spec.selector // .data.spec.selector // .result.data.spec.selector // empty' 2>/dev/null)
	echo "  * Deployment #${index_label}"
	echo "    🧩 Name        : ${dep_name:-N/A}"
	if [[ -n "$dep_selector" && "$dep_selector" != "null" ]]; then
		echo "    🔎 Selector    : $dep_selector"
	fi
	vl_get_resource_detail_sep
}

print_criticalpoint_details_from_body() {
	local body="$1"
	local fallback_name="${2:-}"
	local fallback_ns="${3:-}"
	local ns rname rtype inequality threshold
	ns=$(echo "$body" | jq -r '.data.data.namespace // .data.namespace // empty' 2>/dev/null)
	rname=$(echo "$body" | jq -r '.data.data.ruleName // .data.ruleName // empty' 2>/dev/null)
	rtype=$(echo "$body" | jq -r '.data.data.type // .data.type // empty' 2>/dev/null)
	inequality=$(echo "$body" | jq -r '.data.data.inequality // .data.inequality // empty' 2>/dev/null)
	threshold=$(echo "$body" | jq -r '.data.data.thresholdValue // .data.thresholdValue // empty' 2>/dev/null)
	local ns_disp="$ns"
	[[ -z "$ns_disp" || "$ns_disp" == "null" ]] && ns_disp="$fallback_ns"
	local rname_disp="$rname"
	[[ -z "$rname_disp" || "$rname_disp" == "null" ]] && rname_disp="$fallback_name"
	echo "    >> Namespace: ${ns_disp}에 임계치: ${rname_disp} 생성 성공"
	[[ -n "$rtype" && "$rtype" != "null" ]] && echo "    >> 리소스유형 : ${rtype}"
	[[ -n "$inequality" && "$inequality" != "null" ]] && echo "    >> 부등식: ${inequality}"
	[[ -n "$threshold" && "$threshold" != "null" ]] && echo "    >> 임계치 : ${threshold}"
}

# HPA GET 응답 상세 출력 및 AbleToScale/ScalingActive=True 여부 평가
print_hpa_details_and_check() {
	local hpa_body="$1"
	local hpa_name hpa_ns minReplicas maxReplicas targetName desiredReplicas currentReplicas
	hpa_name=$(echo "$hpa_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
	hpa_ns=$(echo "$hpa_body" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // .result.data.metadata.namespace // empty' 2>/dev/null)
	minReplicas=$(echo "$hpa_body" | jq -r '.data.data.spec.minReplicas // .data.spec.minReplicas // 1' 2>/dev/null)
	maxReplicas=$(echo "$hpa_body" | jq -r '.data.data.spec.maxReplicas // .data.spec.maxReplicas // 10' 2>/dev/null)
	targetName=$(echo "$hpa_body" | jq -r '.data.data.spec.scaleTargetRef.name // .data.spec.scaleTargetRef.name // empty' 2>/dev/null)
	desiredReplicas=$(echo "$hpa_body" | jq -r '.data.data.status.desiredReplicas // .data.status.desiredReplicas // 1' 2>/dev/null)
	currentReplicas=$(echo "$hpa_body" | jq -r '.data.data.status.currentReplicas // .data.status.currentReplicas // 1' 2>/dev/null)

	echo ""
	echo "  🔎 HPA 상세 정보"
	vl_get_resource_detail_sep
	[[ -n "$hpa_name" ]] && echo "  ✨ 이름         : $hpa_name"
	[[ -n "$hpa_ns" ]] && echo "  🗂 네임스페이스 : $hpa_ns"
	[[ -n "$targetName" ]] && echo "  🎯 타겟 리소스 : $targetName"
	echo "  📊 최소/최대 파드 수 : ${minReplicas:-1} / ${maxReplicas:-10}"
	echo "  👥 현재/요청된 파드 수 : ${currentReplicas:-1} / ${desiredReplicas:-1}"
	echo ""

	echo "  [Metrics 정보]"
	local spec_metrics current_metrics
	spec_metrics=$(echo "$hpa_body" | jq -c '.data.data.spec.metrics // .data.spec.metrics // .result.data.spec.metrics // []' 2>/dev/null)
	current_metrics=$(echo "$hpa_body" | jq -c '.data.data.status.currentMetrics // .data.status.currentMetrics // []' 2>/dev/null)
	if [[ -n "$spec_metrics" && "$spec_metrics" != "null" ]]; then
		echo "$spec_metrics" | jq -c '.[]' | while read -r m; do
			local m_name m_target cur_val
			m_name=$(echo "$m" | jq -r '.resource.name // empty')
			m_target=$(echo "$m" | jq -r '.resource.target.averageUtilization // .resource.target.averageValue // empty')
			cur_val=$(echo "$current_metrics" | jq -r --arg n "$m_name" '[ .[] | select(.resource.name==$n) | (.resource.current.averageUtilization // .resource.current.averageValue // empty) ][0] // "undefined"')
			[[ -n "$m_name" && "$m_name" != "null" ]] && echo "  · 자원: $m_name"
			[[ -n "$m_target" && "$m_target" != "null" ]] && echo "    ..  목표 평균 사용량: ${m_target}%"
			[[ -n "$cur_val" && "$cur_val" != "null" ]] && echo "    ..  현재 평균 사용량: ${cur_val}%"
		done
	fi
	echo ""

	echo "  [HPA 상태 조건]"
	vl_get_resource_detail_sep
	local conditions
	conditions=$(echo "$hpa_body" | jq -c '.data.data.status.conditions // .data.status.conditions // []' 2>/dev/null)
	if [[ -n "$conditions" && "$conditions" != "null" ]]; then
		echo "$conditions" | jq -c '.[]' | while read -r c; do
			local c_type c_status c_time c_reason c_msg
			c_type=$(echo "$c" | jq -r '.type // empty')
			c_status=$(echo "$c" | jq -r '.status // empty')
			c_time=$(echo "$c" | jq -r '.lastTransitionTime // .lastUpdateTime // "undefined"' 2>/dev/null)
			c_reason=$(echo "$c" | jq -r '.reason // "-"')
			c_msg=$(echo "$c" | jq -r '.message // "-"')
			[[ -n "$c_type" ]] && echo "  ▪ 유형   : $c_type"
			[[ -n "$c_status" ]] && echo "  ✚ 상태   : $c_status"
			echo "  ⏱ 업데이트 일시 : $c_time"
			echo "  💡 이유   : $c_reason"
			echo "  📝 메시지 : $c_msg"
			vl_get_resource_detail_sep
		done
	fi

	local able_status active_status
	able_status=$(echo "$conditions" | jq -r '[ .[] | select(.type=="AbleToScale") ][0].status // ""')
	active_status=$(echo "$conditions" | jq -r '[ .[] | select(.type=="ScalingActive") ][0].status // ""')
	[[ "$able_status" == "True" && "$active_status" == "True" ]]
}

# VPA GET 응답 상세 출력 및 RecommendationProvided=True 여부 평가
print_vpa_details_and_check() {
	local vpa_body_json="$1"
	local kind vpa_name vpa_ns update_mode target_kind target_name
	local rec_json lower_cpu lower_mem target_cpu target_mem upper_cpu upper_mem
	local cond_json rec_type_status

	kind=$(echo "$vpa_body_json" | jq -r '.data.data.kind // .data.kind // "VerticalPodAutoscaler"' 2>/dev/null)
	vpa_name=$(echo "$vpa_body_json" | jq -r '.data.data.metadata.name // .data.metadata.name // empty' 2>/dev/null)
	vpa_ns=$(echo "$vpa_body_json" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // empty' 2>/dev/null)
	update_mode=$(echo "$vpa_body_json" | jq -r '.data.data.spec.updatePolicy.updateMode // .data.spec.updatePolicy.updateMode // "-"' 2>/dev/null)

	echo "  🔎 VPA 정보"
	vl_get_resource_detail_sep
	[[ -n "$kind" && "$kind" != "null" ]] && echo "  ✨ Kind        : $kind"
	[[ -n "$vpa_name" && "$vpa_name" != "null" ]] && echo "  🧩 Name        : $vpa_name"
	[[ -n "$vpa_ns" && "$vpa_ns" != "null" ]] && echo "  🗂 Namespace   : $vpa_ns"
	[[ -n "$update_mode" && "$update_mode" != "null" ]] && echo "  ⚙️ Update Mode : $update_mode"
	echo ""

	target_kind=$(echo "$vpa_body_json" | jq -r '.data.data.spec.targetRef.kind // .data.spec.targetRef.kind // "-"' 2>/dev/null)
	target_name=$(echo "$vpa_body_json" | jq -r '.data.data.spec.targetRef.name // .data.spec.targetRef.name // "-"' 2>/dev/null)
	echo "  🌟 VPA Target"
	vl_get_resource_detail_sep
	echo "  Target Kind : ${target_kind}"
	echo "  Target Name : ${target_name}"
	echo ""

	rec_json=$(echo "$vpa_body_json" | jq -c '.data.data.status.recommendation.containerRecommendations[0] // .data.status.recommendation.containerRecommendations[0] // {}' 2>/dev/null)
	lower_cpu=$(echo "$rec_json" | jq -r '.lowerBound.cpu // "-"' 2>/dev/null)
	lower_mem=$(echo "$rec_json" | jq -r '.lowerBound.memory // "-"' 2>/dev/null)
	target_cpu=$(echo "$rec_json" | jq -r '.target.cpu // "-"' 2>/dev/null)
	target_mem=$(echo "$rec_json" | jq -r '.target.memory // "-"' 2>/dev/null)
	upper_cpu=$(echo "$rec_json" | jq -r '.upperBound.cpu // "-"' 2>/dev/null)
	upper_mem=$(echo "$rec_json" | jq -r '.upperBound.memory // "-"' 2>/dev/null)
	echo "  📊 VPA Recommendation"
	vl_get_resource_detail_sep
	echo "  - Lower Bound: CPU=${lower_cpu}, MEM=${lower_mem}"
	echo "  - Target     : CPU=${target_cpu}, MEM=${target_mem}"
	echo "  - Upper Bound: CPU=${upper_cpu}, MEM=${upper_mem}"
	echo ""

	cond_json=$(echo "$vpa_body_json" | jq -c '.data.data.status.conditions // .data.status.conditions // []' 2>/dev/null)
	rec_type_status=$(echo "$cond_json" | jq -r '[ .[] | select(.type=="RecommendationProvided") ][0].status // ""' 2>/dev/null)
	echo "  📌 VPA 상태 조건"
	vl_get_resource_detail_sep
	if [[ -n "$cond_json" && "$cond_json" != "null" ]]; then
		echo "  [1] Type: RecommendationProvided"
		echo "  [2] Status: ${rec_type_status:-"-"}"
		echo ""
	else
		echo "  (조건 정보 없음)"
		echo ""
	fi

	[[ "$rec_type_status" == "True" ]]
}

print_service_details_from_body() {
	local response_body="$1"
	local index_label="$2"
	local svc_name
	svc_name=$(echo "$response_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
	local svc_type
	svc_type=$(echo "$response_body" | jq -r '.data.data.spec.type // .data.spec.type // "N/A"' 2>/dev/null)
	local svc_clusterip
	svc_clusterip=$(echo "$response_body" | jq -r '.data.data.spec.clusterIP // .data.spec.clusterIP // "N/A"' 2>/dev/null)
	echo "  * Service #${index_label}"
	echo "    🧩 Name        : ${svc_name:-N/A}"
	echo "    🧭 Type        : ${svc_type}"
	echo "    🌐 ClusterIP   : ${svc_clusterip}"
	echo "$response_body" | jq -r '(.data.data.spec.ports // .data.spec.ports // []) | to_entries[] | "    🔌 Port #\(.key+1): \(.value.port // \"-\") , NodePort: \(.value.nodePort // \"-\") , TargetPort: \(.value.targetPort // \"-\")"' 2>/dev/null
	local svc_selector
	svc_selector=$(echo "$response_body" | jq -c '.data.data.spec.selector // .data.spec.selector // {}' 2>/dev/null)
	echo "    🏷️ Pod Selector :  ${svc_selector}"
	vl_get_resource_detail_sep
}

print_pod_details_simple() {
	local name="$1"
	local ip="$2"
	local app_label="$3"
	local node="$4"
	local status="$5"
	echo "  📄 GET 결과"
	vl_get_kv_line "name" "${name:-}"
	vl_get_kv_line "podIP" "${ip:-}"
	vl_get_kv_line "node" "${node:-}"
	vl_get_kv_line "label(app)" "${app_label:-}"
	vl_get_kv_line "status" "${status:-}"
	echo ""
}

# Pod JSON을 받아 IP/Label 보강 후 출력하고, 상태를 LAST_POD_STATUS에 기록
print_pod_details_with_enrichment() {
	local pod_json="$1"
	local name ip node status app_label pod_detail pod_detail_body ip_d app_d node_d
	name=$(echo "$pod_json" | jq -r '.name // empty' 2>/dev/null)
	ip=$(echo "$pod_json" | jq -r '.status.podIP // .podIP // .ip // "N/A"' 2>/dev/null)
	node=$(echo "$pod_json" | jq -r '.nodeName // .spec.nodeName // .node // "N/A"' 2>/dev/null)
	status=$(echo "$pod_json" | jq -r '.phase // .status // "Unknown"' 2>/dev/null)
	app_label=$(echo "$pod_json" | jq -r '.labels.app // .metadata.labels.app // (try (.labels[]? | select(test("^app=.*")) | split("=")[1]) catch "") // "-"' 2>/dev/null | head -1)

	if [[ "$ip" == "N/A" || -z "$ip" || "$ip" == "null" || "$app_label" == "-" || -z "$app_label" || "$app_label" == "null" || "$node" == "N/A" || -z "$node" || "$node" == "null" ]]; then
		pod_detail=$(api_get_with_status "/namespaces/$NAMESPACE/pods/$name" "Pod 상세 조회")
		parse_api_response "$pod_detail"
		pod_detail_body="$API_PARSE_RESPONSE_BODY"
		ip_d=$(echo "$pod_detail_body" | jq -r '.data.data.status.podIP // .data.status.podIP // .value.status.podIP // empty' 2>/dev/null)
		app_d=$(echo "$pod_detail_body" | jq -r '.data.data.metadata.labels.app // .data.metadata.labels.app // .value.metadata.labels.app // empty' 2>/dev/null)
		node_d=$(echo "$pod_detail_body" | jq -r '.data.data.spec.nodeName // .data.spec.nodeName // .data.nodeName // .value.spec.nodeName // empty' 2>/dev/null)
		[[ -n "$ip_d" && "$ip_d" != "null" ]] && ip="$ip_d"
		[[ -n "$app_d" && "$app_d" != "null" ]] && app_label="$app_d"
		[[ -n "$node_d" && "$node_d" != "null" ]] && node="$node_d"
	fi

	print_pod_details_simple "$name" "$ip" "$app_label" "$node" "$status"
	export LAST_POD_STATUS="$status"
}

# Pod GET 응답 본문 요약 (S10 등 /namespaces/{ns}/pods/{name} 단건 조회)
print_pod_details_from_body() {
	local response_body="$1"
	local pod_name pod_ip node_name phase gpu_label has_gpu container_name container_ready container_state
	pod_name=$(echo "$response_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
	pod_ip=$(echo "$response_body" | jq -r '.data.data.status.podIP // .data.status.podIP // "N/A"' 2>/dev/null)
	node_name=$(echo "$response_body" | jq -r '.data.nodeName // .data.data.spec.nodeName // .data.spec.nodeName // "N/A"' 2>/dev/null)
	phase=$(echo "$response_body" | jq -r '.data.data.status.phase // .data.status.phase // "Unknown"' 2>/dev/null)
	gpu_label=$(echo "$response_body" | jq -r '.data.data.metadata.labels.gpu // .data.metadata.labels.gpu // "-"' 2>/dev/null)
	has_gpu=$(echo "$response_body" | jq -r '.data.hasGpu // false' 2>/dev/null)
	container_name=$(echo "$response_body" | jq -r '.data.data.status.containerStatuses[0].name // "-"' 2>/dev/null)
	container_ready=$(echo "$response_body" | jq -r '.data.data.status.containerStatuses[0].ready // false' 2>/dev/null)
	container_state=$(echo "$response_body" | jq -r '
		.data.data.status.containerStatuses[0].state //
		.data.status.containerStatuses[0].state // {} |
		if .running != null then "running"
		elif .waiting != null then "waiting (\(.waiting.reason // "unknown"))"
		elif .terminated != null then "terminated (\(.terminated.reason // "unknown"))"
		else "unknown" end
	' 2>/dev/null)

	local ready_disp="❌ NotReady"
	if [[ "$phase" == "Running" && "$container_ready" == "true" ]]; then
		ready_disp="✅ Ready"
	fi

	echo "  * Pod"
	echo "    🧩 Name        : ${pod_name:-N/A}"
	echo "    🌐 Pod IP      : ${pod_ip:-N/A}"
	echo "    🔖 Label(gpu)  : ${gpu_label:--}"
	echo "    🖥️ Node        : ${node_name:-N/A}"
	echo "    🧭 Phase       : ${phase:-Unknown}"
	echo "    🎮 hasGpu      : ${has_gpu}"
	echo "    📦 Container   : ${container_name} (${container_state})"
	echo "    💡 준비 여부   : ${ready_disp}"
	vl_get_resource_detail_sep
	export LAST_POD_STATUS="$phase"
	export LAST_POD_CONTAINER_STATE="$container_state"
}

# StorageClass GET 응답 요약 (S09·S11·all delete 공통)
# detail_level: brief (기본 4필드) | full (CSI server/share/parameters 포함)
print_storageclass_details_from_body() {
	local _b="${1:-}"
	local detail_level="${2:-brief}"
	[[ -z "$_b" ]] && return 1
	echo "    - name              : $(echo "$_b" | jq -r '.data.data.metadata.name // "-"')"
	echo "    - provisioner       : $(echo "$_b" | jq -r '.data.data.provisioner // "-"')"
	if [[ "$detail_level" == "full" ]]; then
		echo "    - server            : $(echo "$_b" | jq -r '.data.data.parameters.server // "-"')"
		echo "    - share             : $(echo "$_b" | jq -r '.data.data.parameters.share // "-"')"
	fi
	echo "    - reclaimPolicy     : $(echo "$_b" | jq -r '.data.data.reclaimPolicy // "-"')"
	echo "    - volumeBindingMode : $(echo "$_b" | jq -r '.data.data.volumeBindingMode // "-"')"
	if [[ "$detail_level" == "full" ]]; then
		echo "    - parameters        :"
		local _pl
		_pl=$(echo "$_b" | jq -r '.data.data.parameters // {} | to_entries[] | "       \(.key): \(.value)"' 2>/dev/null)
		if [[ -n "$_pl" ]]; then
			printf '%s\n' "$_pl"
		else
			echo "       (없음)"
		fi
	fi
}

# multi-cluster/pods .data 배열에서 Deployment 이름으로 Pod JSON 1건 선택
# $3: app label fallback (Deployment 이름과 app label이 다를 때, 예: autoscale)
find_pod_json_for_deployment() {
	local pods_json="$1"
	local deployment_name="$2"
	local app_label_fallback="${3:-}"
	echo "$pods_json" | jq -c --arg n "$deployment_name" --arg app "$app_label_fallback" '
		.[] | select(
			(.owner[]? | tostring | contains($n)) or
			(.labels[]? | tostring | contains($n)) or
			(.labels.app? == $n or .metadata.labels.app? == $n) or
			($app != "" and (.labels.app? == $app or .metadata.labels.app? == $app))
		)' 2>/dev/null | head -1
}

print_secret_tls_details_from_body() {
	local body="$1"
	local fallback_name="${2:-}"
	local sec_name sec_type tls_crt tls_key
	sec_name=$(vl_jq_meta_from_body "$body" "name")
	sec_type=$(echo "$body" | jq -r '.data.data.type // .data.type // .result.data.type // .type // "N/A"' 2>/dev/null)
	tls_crt=$(echo "$body" | jq -r '.data.data.data["tls.crt"] // .data.data["tls.crt"] // .data["tls.crt"] // .value.data["tls.crt"] // empty' 2>/dev/null)
	tls_key=$(echo "$body" | jq -r '.data.data.data["tls.key"] // .data.data["tls.key"] // .data["tls.key"] // .value.data["tls.key"] // empty' 2>/dev/null)
	echo "  * Secret #1: ${sec_name:-$fallback_name}"
	echo "    🧭 Type: ${sec_type}"
	echo ""
	[[ -n "$tls_crt" ]] && echo "    🔐 tls.crt: $tls_crt"
	echo ""
	[[ -n "$tls_key" ]] && echo "    🔐 tls.key: $tls_key"
}

print_ingress_details_from_body() {
	local body="$1"
	local name ns created iclass tls_secret tls_hosts host path path_type backend_svc backend_port
	name=$(vl_jq_meta_from_body "$body" "name")
	ns=$(vl_jq_meta_from_body "$body" "namespace")
	created=$(echo "$body" | jq -r '.data.data.metadata.creationTimestamp // .data.metadata.creationTimestamp // .result.data.metadata.creationTimestamp // .metadata.creationTimestamp // empty' 2>/dev/null)
	iclass=$(echo "$body" | jq -r '.data.data.spec.ingressClassName // .data.spec.ingressClassName // empty' 2>/dev/null)
	tls_secret=$(echo "$body" | jq -r '(.data.data.spec.tls // .data.spec.tls // []) | if length>0 then .[0].secretName else empty end' 2>/dev/null)
	tls_hosts=$(echo "$body" | jq -r '(.data.data.spec.tls // .data.spec.tls // []) | if length>0 then (.[0].hosts // []) | join(", ") else empty end' 2>/dev/null)
	host=$(echo "$body" | jq -r '.data.data.spec.rules[0].host // .data.spec.rules[0].host // empty' 2>/dev/null)
	path=$(echo "$body" | jq -r '.data.data.spec.rules[0].http.paths[0].path // .data.spec.rules[0].http.paths[0].path // "/"' 2>/dev/null)
	path_type=$(echo "$body" | jq -r '.data.data.spec.rules[0].http.paths[0].pathType // .data.spec.rules[0].http.paths[0].pathType // "Prefix"' 2>/dev/null)
	backend_svc=$(echo "$body" | jq -r '.data.data.spec.rules[0].http.paths[0].backend.service.name // .data.spec.rules[0].http.paths[0].backend.service.name // empty' 2>/dev/null)
	backend_port=$(echo "$body" | jq -r '.data.data.spec.rules[0].http.paths[0].backend.service.port.number // .data.spec.rules[0].http.paths[0].backend.service.port.number // .data.data.spec.rules[0].http.paths[0].backend.service.port.name // .data.spec.rules[0].http.paths[0].backend.service.port.name // empty' 2>/dev/null)
	echo "  📒 Ingress 상세 정보:"
	[[ -n "$name" ]] && echo "  - 이름: $name"
	[[ -n "$ns" ]] && echo "  - 네임스페이스: $ns"
	[[ -n "$created" ]] && echo "  - 생성 시간: $created"
	[[ -n "$iclass" ]] && echo "  - Ingress Class: $iclass"
	[[ -n "$tls_secret" ]] && echo "  - TLS Secret: $tls_secret"
	[[ -n "$tls_hosts" ]] && echo "  - TLS Hosts: $tls_hosts"
	[[ -n "$host" ]] && echo "  - Host: $host"
	echo "   ┗━ Path #1"
	echo "     • Path: ${path:-/}"
	echo "     • Path Type: ${path_type:-Prefix}"
	[[ -n "$backend_svc" ]] && echo "     • Service: $backend_svc"
	[[ -n "$backend_port" ]] && echo "     • Port: $backend_port"
}

print_networkpolicy_details_from_items() {
	local np_items="$1"
	local ingress_name="$2"
	local egress_name="$3"
	local ing egr ing_name ing_target ing_from ing_port ing_proto
	local egr_name egr_source egr_to egr_port egr_proto
	ing=$(echo "$np_items" | jq -c --arg n "$ingress_name" '.[] | select(.metadata.name==$n)' 2>/dev/null)
	if [[ -n "$ing" ]]; then
		echo "  🔐 [Ingress Policy #1] ([AT-VLA-S03-018])"
		ing_name=$(echo "$ing" | jq -r '.metadata.name // empty' 2>/dev/null)
		ing_target=$(echo "$ing" | jq -c '.spec.podSelector.matchLabels // .spec.podSelector // {}' 2>/dev/null)
		echo "   💬 Name: ${ing_name:-$ingress_name}"
		echo "   🎯 Target Pod Selector:  ${ing_target}"
		echo "    ..└─ Rule #1"
		ing_from=$(echo "$ing" | jq -c '(.spec.ingress[0].from // []) | (.[0].podSelector.matchLabels // .[0].namespaceSelector.matchLabels // .[0].podSelector // .[0].namespaceSelector // {})' 2>/dev/null)
		[[ -z "$ing_from" || "$ing_from" == "null" ]] && ing_from="{}"
		echo "    ✅ Allowed From Label #1:  ${ing_from}"
		ing_port=$(echo "$ing" | jq -r '(.spec.ingress[0].ports[0].port // "-")' 2>/dev/null)
		ing_proto=$(echo "$ing" | jq -r '(.spec.ingress[0].ports[0].protocol // "TCP")' 2>/dev/null)
		echo "    🔧 Port #1: ${ing_port}/${ing_proto}"
		vl_get_resource_detail_sep
	fi
	egr=$(echo "$np_items" | jq -c --arg n "$egress_name" '.[] | select(.metadata.name==$n)' 2>/dev/null)
	if [[ -n "$egr" ]]; then
		echo "   🎀 [Egress Policy #1] ([AT-VLA-S03-020])"
		egr_name=$(echo "$egr" | jq -r '.metadata.name // empty' 2>/dev/null)
		egr_source=$(echo "$egr" | jq -c '.spec.podSelector.matchLabels // .spec.podSelector // {}' 2>/dev/null)
		echo "   💬 Name: ${egr_name:-$egress_name}"
		echo "   🎯 Source Pod Selector:  ${egr_source}"
		echo "    ..└─ Rule #1"
		egr_to=$(echo "$egr" | jq -c '(.spec.egress[0].to // []) | (.[0].podSelector.matchLabels // .[0].namespaceSelector.matchLabels // .[0].podSelector // .[0].namespaceSelector // {})' 2>/dev/null)
		[[ -z "$egr_to" || "$egr_to" == "null" ]] && egr_to="{}"
		echo "    📍 Allowed To Label #1:  ${egr_to}"
		egr_port=$(echo "$egr" | jq -r '(.spec.egress[0].ports[0].port // "-")' 2>/dev/null)
		egr_proto=$(echo "$egr" | jq -r '(.spec.egress[0].ports[0].protocol // "TCP")' 2>/dev/null)
		echo "    🔧 Port #1: ${egr_port}/${egr_proto}"
		vl_get_resource_detail_sep
	fi
}

# -----------------------------------------------------------------------------
# GET verify 콜백 (시나리오 1)
# -----------------------------------------------------------------------------

verify_configmap_from_body() {
	local body="$1"
	_vl_echo_get
	local app_config app_url
	app_config=$(vl_jq_pick_data "$body" "APP_CONFIG")
	app_url=$(vl_jq_pick_data "$body" "APP_URL")
	vl_get_kv_line "APP_CONFIG" "$app_config"
	vl_get_kv_line "APP_URL" "$app_url"
	_vl_note_if_all_empty "ConfigMap에 data를 찾을 수 없습니다." "$app_config" "$app_url"
	return 0
}

verify_secret_from_body() {
	local body="$1"
	_vl_echo_get
	local username password
	username=$(vl_jq_pick_data "$body" "username")
	password=$(vl_jq_pick_data "$body" "password")
	_vl_jq_has "$username" && vl_get_kv_line "username" "$username (decoded: $(echo "$username" | base64 -d 2>/dev/null || echo "디코딩 실패"))"
	_vl_jq_has "$password" && vl_get_kv_line "password" "$password (decoded: $(echo "$password" | base64 -d 2>/dev/null || echo "디코딩 실패"))"
	_vl_note_if_all_empty "Secret에 data를 찾을 수 없습니다." "$username" "$password"
	return 0
}

verify_serviceaccount_from_body() {
	local body="$1"
	_vl_echo_get
	local kind account_name namespace
	kind=$(echo "$body" | jq -r '.data.data.data.kind // .data.data.kind // .result.data.kind // empty' 2>/dev/null)
	account_name=$(vl_jq_meta_from_body "$body" "name")
	namespace=$(vl_jq_meta_from_body "$body" "namespace")
	vl_get_kv_line "kind" "$kind"
	vl_get_kv_line "Account_name" "$account_name"
	vl_get_kv_line "namespace" "$namespace"
	_vl_note_if_all_empty "Service Account 정보를 찾을 수 없습니다." "$kind" "$account_name" "$namespace"
	return 0
}

verify_role_from_body() {
	local body="$1"
	_vl_echo_get
	local role_name namespace resources verbs resources_str
	role_name=$(vl_jq_meta_from_body "$body" "name")
	namespace=$(vl_jq_meta_from_body "$body" "namespace")
	vl_get_kv_line "Role Name" "$role_name"
	vl_get_kv_line "namespace" "$namespace"
	resources=$(echo "$body" | jq -r '.data.data.rules[0].resources // empty' 2>/dev/null)
	if _vl_jq_has "$resources"; then
		resources_str=$(_vl_jq_join "$resources")
		vl_get_kv_line "Resources" "$resources_str"
	fi
	verbs=$(echo "$body" | jq -r '.data.data.rules[0].verbs // empty' 2>/dev/null)
	print_verbs "$verbs"
	_vl_note_if_all_empty "Role 정보를 찾을 수 없습니다." "$role_name" "$resources" "$verbs"
	return 0
}

verify_rolebinding_from_body() {
	local body="$1"
	_vl_echo_get
	local rb_name namespace linked_role linked_sa
	rb_name=$(vl_jq_meta_from_body "$body" "name")
	namespace=$(vl_jq_meta_from_body "$body" "namespace")
	linked_role=$(echo "$body" | jq -r '.data.data.data.roleRef.name // .data.data.roleRef.name // .result.data.roleRef.name // empty' 2>/dev/null)
	linked_sa=$(echo "$body" | jq -r '.data.data.data.subjects[0].name // .data.data.subjects[0].name // .result.data.subjects[0].name // empty' 2>/dev/null)
	vl_get_kv_line "RoleBinding" "$rb_name"
	vl_get_kv_line "namespace" "$namespace"
	vl_get_kv_line "Role" "$linked_role"
	vl_get_kv_line "ServiceAccount" "$linked_sa"
	_vl_note_if_all_empty "Role Binding 정보를 찾을 수 없습니다." "$rb_name" "$linked_role" "$linked_sa"
	return 0
}

verify_resourcequota_from_body() {
	local body="$1"
	_vl_echo_get
	local rq_name rq_namespace
	rq_name=$(echo "$body" | jq -r '.data.data.metadata.name // empty' 2>/dev/null)
	rq_namespace=$(echo "$body" | jq -r '.data.data.metadata.namespace // empty' 2>/dev/null)
	vl_get_kv_line "name" "$rq_name"
	vl_get_kv_line "Namespace" "$rq_namespace"
	echo "$body" | jq -r '
		(.data.data.spec // {}) | to_entries[] |
		"spec.\(.key)" as $k |
		(.value | if type=="object" then to_entries[] | "\($k).\(.key)\t\(.value)" else "\($k)\t\(.)" end)
	' 2>/dev/null | while IFS=$'\t' read -r k v; do
		vl_get_kv_line "$k" "$v"
	done
	echo "$body" | jq -r '
		(.data.data.status // {}) | to_entries[] |
		"status.\(.key)" as $k |
		(.value | if type=="object" then to_entries[] | "\($k).\(.key)\t\(.value)" else "\($k)\t\(.)" end)
	' 2>/dev/null | while IFS=$'\t' read -r k v; do
		vl_get_kv_line "$k" "$v"
	done
	return 0
}

verify_deployment_from_body() {
	local body="$1"
	_vl_echo_get
	local deployment_name namespace
	deployment_name=$(echo "$body" | jq -r '.data.data.metadata.name // empty' 2>/dev/null)
	namespace=$(echo "$body" | jq -r '.data.data.metadata.namespace // empty' 2>/dev/null)
	vl_get_kv_line "Deployment" "$deployment_name"
	vl_get_kv_line "namespace" "$namespace"
	local replicas_requested replicas_ready replicas_available replicas_updated replicas_unavailable
	replicas_requested=$(echo "$body" | jq -r '.data.data.spec.replicas // empty' 2>/dev/null)
	replicas_ready=$(echo "$body" | jq -r '.data.data.status.readyReplicas // 0' 2>/dev/null)
	replicas_available=$(echo "$body" | jq -r '.data.data.status.availableReplicas // 0' 2>/dev/null)
	replicas_updated=$(echo "$body" | jq -r '.data.data.status.updatedReplicas // 0' 2>/dev/null)
	replicas_unavailable=$(echo "$body" | jq -r '.data.data.status.unavailableReplicas // 0' 2>/dev/null)
	if [[ -n "$replicas_requested" && "$replicas_requested" != "null" ]]; then
		vl_get_kv_line "replicas.requested" "$replicas_requested"
		vl_get_kv_line "replicas.ready" "$replicas_ready"
		vl_get_kv_line "replicas.available" "$replicas_available"
		vl_get_kv_line "replicas.updated" "$replicas_updated"
		vl_get_kv_line "replicas.unavailable" "$replicas_unavailable"
	fi
	local env_vars env_from serviceaccount node_selector volumes volume_mounts
	env_vars=$(echo "$body" | jq -r '.data.data.spec.template.spec.containers[0].env // empty' 2>/dev/null)
	if _vl_jq_has "$env_vars"; then
		local env_str
		env_str=$(echo "$env_vars" | jq -r '[.[] | select(.valueFrom.configMapKeyRef) | "\(.valueFrom.configMapKeyRef.name)/\(.valueFrom.configMapKeyRef.key)"] | join(", ")' 2>/dev/null)
		vl_get_kv_line "env.ConfigMap" "$env_str"
	fi
	env_from=$(echo "$body" | jq -r '.data.data.spec.template.spec.containers[0].envFrom // empty' 2>/dev/null)
	if _vl_jq_has "$env_from"; then
		local env_from_str
		env_from_str=$(echo "$env_from" | jq -r '[.[] | select(.secretRef) | .secretRef.name] | join(", ")' 2>/dev/null)
		vl_get_kv_line "envFrom.Secret" "$env_from_str"
	fi
	serviceaccount=$(echo "$body" | jq -r '.data.data.spec.template.spec.serviceAccountName // empty' 2>/dev/null)
	vl_get_kv_line "ServiceAccount" "$serviceaccount"
	node_selector=$(echo "$body" | jq -r '.data.data.spec.template.spec.nodeSelector // empty' 2>/dev/null)
	if _vl_jq_has "$node_selector"; then
		local ns_str
		ns_str=$(echo "$node_selector" | jq -r 'to_entries | map("\(.key)=\(.value)") | join(", ")' 2>/dev/null)
		vl_get_kv_line "NodeSelector" "$ns_str"
	fi
	volumes=$(echo "$body" | jq -r '.data.data.spec.template.spec.volumes // empty' 2>/dev/null)
	if _vl_jq_has "$volumes"; then
		local pvc_str
		pvc_str=$(echo "$volumes" | jq -r '[.[] | select(.persistentVolumeClaim) | "\(.persistentVolumeClaim.claimName) <- \(.name)"] | join(", ")' 2>/dev/null)
		vl_get_kv_line "PVC" "$pvc_str"
	fi
	volume_mounts=$(echo "$body" | jq -r '.data.data.spec.template.spec.containers[0].volumeMounts // empty' 2>/dev/null)
	if _vl_jq_has "$volume_mounts"; then
		local mount_str
		mount_str=$(echo "$volume_mounts" | jq -r '[.[] | "\(.name) <- \(.mountPath)"] | join(", ")' 2>/dev/null)
		vl_get_kv_line "VolumeMounts" "$mount_str"
	fi
	return 0
}

verify_clusterrole_from_body() {
	local body="$1"
	_vl_echo_get
	local clusterrole_name rules rule_count i
	clusterrole_name=$(echo "$body" | jq -r '.data.data.metadata.name // empty' 2>/dev/null)
	vl_get_kv_line "ClusterRole" "$clusterrole_name"
	rules=$(echo "$body" | jq -r '.data.data.rules // empty' 2>/dev/null)
	if _vl_jq_has "$rules"; then
		rule_count=$(echo "$rules" | jq 'length' 2>/dev/null)
		for ((i=0; i<rule_count; i++)); do
			local api_groups resources verbs n
			n=$((i + 1))
			api_groups=$(echo "$rules" | jq -r ".[$i].apiGroups // empty" 2>/dev/null)
			if _vl_jq_has "$api_groups"; then
				vl_get_kv_line "rule.${n}.apiGroups" "$(_vl_jq_join "$api_groups")"
			fi
			resources=$(echo "$rules" | jq -r ".[$i].resources // empty" 2>/dev/null)
			if _vl_jq_has "$resources"; then
				vl_get_kv_line "rule.${n}.resources" "$(_vl_jq_join "$resources")"
			fi
			verbs=$(echo "$rules" | jq -r ".[$i].verbs // empty" 2>/dev/null)
			if _vl_jq_has "$verbs"; then
				vl_get_kv_line "rule.${n}.verbs" "$(_vl_jq_join "$verbs")"
			fi
		done
	else
		vl_get_kv_line "note" "Cluster Role 규칙을 찾을 수 없습니다."
	fi
	return 0
}

verify_clusterrolebinding_from_body() {
	local body="$1"
	_vl_echo_get
	local crb_name linked_cr linked_sa
	crb_name=$(echo "$body" | jq -r '.data.data.metadata.name // empty' 2>/dev/null)
	linked_cr=$(echo "$body" | jq -r '.data.data.roleRef.name // empty' 2>/dev/null)
	linked_sa=$(echo "$body" | jq -r '.data.data.subjects[0].name // empty' 2>/dev/null)
	vl_get_kv_line "RoleBinding" "$crb_name"
	vl_get_kv_line "ClusterRole" "$linked_cr"
	vl_get_kv_line "ServiceAccount" "$linked_sa"
	_vl_note_if_all_empty "Cluster Role Binding 정보를 찾을 수 없습니다." "$crb_name" "$linked_cr" "$linked_sa"
	return 0
}

# PV/PVC bound 판정 — VL_BOUND_OK=true/false, verbose=1 이면 상세 출력
evaluate_pv_pvc_bound_from_body() {
	local body="$1" kind="$2" verbose="${3:-1}"
	local prefix="PV"
	[[ "$kind" == "pv" ]] || prefix="PVC"
	VL_BOUND_OK=false
	api_response_body_success "$body" || return 1
	[[ "$verbose" == "1" ]] && _vl_echo_get
	local phase ref_val
	phase=$(_pv_phase_from_body "$body")
	if [[ "$kind" == "pv" ]]; then
		ref_val=$(echo "$body" | jq -r '.data.data.data.spec.claimRef.name // .data.data.spec.claimRef.name // .result.data.spec.claimRef.name // empty' 2>/dev/null)
	else
		ref_val=$(echo "$body" | jq -r '.data.data.data.spec.volumeName // .data.data.spec.volumeName // .result.data.spec.volumeName // empty' 2>/dev/null)
	fi
	if ! _vl_jq_has "$phase"; then
		[[ "$verbose" == "1" ]] && vl_get_kv_line "note" "${prefix} 상태 정보를 찾을 수 없습니다."
		return 1
	fi
	[[ "$verbose" == "1" ]] && vl_get_kv_line "${prefix} status" "$phase"
	if [[ "$phase" == "Bound" ]] && _vl_jq_has "$ref_val"; then
		[[ "$verbose" == "1" ]] && vl_get_kv_line "${prefix} bound" "$ref_val"
		VL_BOUND_OK=true
		return 0
	fi
	[[ "$verbose" == "1" ]] && vl_get_kv_line "note" "${prefix}가 아직 Bound되지 않음 (Status: $phase)"
	return 1
}

# -----------------------------------------------------------------------------
# 시나리오2 CronJob / DaemonSet / StatefulSet
# -----------------------------------------------------------------------------

print_cronjob_details_from_body() {
	local body="$1"
	local cronjob_name namespace schedule container_name image command args command_str
	cronjob_name=$(vl_jq_meta_from_body "$body" "name")
	_vl_jq_has "$cronjob_name" && viola_api_kv_line "name" "$cronjob_name"
	namespace=$(vl_jq_meta_from_body "$body" "namespace")
	_vl_jq_has "$namespace" && viola_api_kv_line "namespace" "$namespace"
	schedule=$(echo "$body" | jq -r '.data.data.spec.schedule // empty' 2>/dev/null)
	_vl_jq_has "$schedule" && viola_api_kv_line "schedule" "$schedule"
	container_name=$(echo "$body" | jq -r '.data.data.spec.jobTemplate.spec.template.spec.containers[0].name // empty' 2>/dev/null)
	_vl_jq_has "$container_name" && viola_api_kv_line "container" "$container_name"
	image=$(echo "$body" | jq -r '.data.data.spec.jobTemplate.spec.template.spec.containers[0].image // empty' 2>/dev/null)
	_vl_jq_has "$image" && viola_api_kv_line "image" "$image"
	command=$(echo "$body" | jq -r '.data.data.spec.jobTemplate.spec.template.spec.containers[0].command // empty' 2>/dev/null)
	if _vl_jq_has "$command"; then
		command_str=$(echo "$command" | jq -r 'join(" ")' 2>/dev/null)
		_vl_jq_has "$command_str" && viola_api_kv_line "command" "$command_str"
		return 0
	fi
	args=$(echo "$body" | jq -r '.data.data.spec.jobTemplate.spec.template.spec.containers[0].args // empty' 2>/dev/null)
	if _vl_jq_has "$args"; then
		command_str=$(echo "$args" | jq -r 'join(" ")' 2>/dev/null)
		_vl_jq_has "$command_str" && viola_api_kv_line "command" "$command_str"
	fi
}

verify_cronjob_from_body() {
	local body="$1"
	local name
	name=$(vl_jq_meta_from_body "$body" "name")
	_vl_jq_has "$name" || return 1
	_vl_echo_get
	print_cronjob_details_from_body "$body"
}

verify_daemonset_from_body() {
	_vl_verify_named_from_body "$1" "${2:-}" "DaemonSet을 찾을 수 없습니다"
}

verify_statefulset_from_body() {
	_vl_verify_named_from_body "$1" "${2:-}" "StatefulSet을 찾을 수 없습니다"
}

_viol_nodes_array_from_body() {
	echo "$1" | jq -c '
		if (.data and (.data|type=="array")) then .data
		elif (.data and .data.list) then .data.list
		elif .list then .list
		elif .items then .items
		else [] end' 2>/dev/null
}

_viol_provider_nodes_json() {
	echo "$1" | jq -c --arg pid "${X_PROVIDER_ID:-}" '
		if $pid != "" then [.[] | select((.providerId // .provider_id // "") == "" or (.providerId // .provider_id) == $pid)] else . end' 2>/dev/null
}

# NoSchedule taint 없는 노드 수 (마스터 포함, DaemonSet 기대 Pod 수)
viol_count_nodes_without_noschedule_taint() {
	local step_label="${1:-[AT-VLA-S02-016] DaemonSet 기대 파드 수 (NoSchedule 미적용 노드)}"
	local resp
	resp=$(api_get_with_status "/multi-cluster/nodes" "$step_label")
	parse_api_response "$resp"
	if [[ ! "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]] || ! command -v jq >/dev/null 2>&1; then
		return 1
	fi
	local body="$API_PARSE_RESPONSE_BODY"
	echo "$body" | jq -e . >/dev/null 2>&1 || return 1
	local target_nodes_json
	target_nodes_json=$(_viol_provider_nodes_json "$(_viol_nodes_array_from_body "$body")")
	local node_count=0 nname
	while IFS= read -r nname; do
		[[ -z "$nname" ]] && continue
		local detail_resp
		detail_resp=$(api_get_with_status "/nodes/${nname}" "node detail ($nname)" 2>/dev/null) || true
		parse_api_response "$detail_resp"
		if [[ ! "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]]; then
			((node_count++)) || true
			continue
		fi
		local has_noschedule
		has_noschedule=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '
			((.data.data // .data // {}) | .spec.taints // [])
			| map((.effect // "") | ascii_downcase)
			| any(. == "noschedule")
		' 2>/dev/null)
		if [[ -z "$has_noschedule" ]]; then
			((node_count++)) || true
			continue
		fi
		if [[ "$has_noschedule" != "true" ]]; then
			((node_count++)) || true
		fi
	done <<< "$(echo "$target_nodes_json" | jq -r '.[] | .name // empty')"
	[[ -z "$node_count" || "$node_count" -lt 0 ]] && node_count=0
	echo "$node_count"
	return 0
}

# -----------------------------------------------------------------------------
# 시나리오2 워크로드 검증 (Pod / Job / CronJob Job / StatefulSet PVC)
# stdout: success|http_code|body(|pvc_names) — 로그는 stderr
# -----------------------------------------------------------------------------

_vl_check_get_fail() {
	local count_label="$1" expected="$2" http="$3" fail_msg="$4"
	echo "  📄 GET 결과" >&2
	viola_api_kv_line "$count_label" "0/${expected:-0}" >&2
	echo "" >&2
	viola_api_kv_line "message" "$fail_msg" >&2
}

_vl_counts_ok() {
	local got="$1" expected="$2" matched="$3"
	if [[ -n "$expected" ]]; then
		[[ "$got" -eq "$expected" && "$matched" -eq "$expected" ]]
	else
		[[ "$got" -gt 0 && "$matched" -eq "$got" ]]
	fi
}

check_pods_by_owner() {
	local step_name="$1"
	local owner_pattern="$2"
	local expected_count="$3"
	local expected_status_regex="$5"
	local show_node=0
	[[ "${6:-}" == "with_node" ]] && show_node=1

	local pods_response
	pods_response=$(api_get_with_status "/multi-cluster/pods" "$step_name")
	parse_api_response "$pods_response"
	local pods_http_code="$API_PARSE_HTTP_CODE"
	local pods_response_body="$API_PARSE_RESPONSE_BODY"
	local check_success=false

	if ! api_response_body_success "$pods_response_body"; then
		_vl_check_get_fail "Pod Count" "$expected_count" "$pods_http_code" "Pods GET 실패: HTTP $pods_http_code"
		_vl_emit_check "$check_success" "$pods_http_code" "$pods_response_body"
		return 0
	fi

	local owner_pods
	owner_pods=$(echo "$pods_response_body" | jq -r --arg p "$owner_pattern" \
		'.data[] | select((.owner // [])[] | contains($p)) | .name' 2>/dev/null)
	local -a _pod_array=()
	_vl_lines_to_array _pod_array "$owner_pods"
	local pod_count=${#_pod_array[@]}
	echo "  📄 GET 결과" >&2
	viola_api_kv_line "Pod Count" "${pod_count}/${expected_count:-$pod_count}" >&2
	echo "" >&2

	local _idx_col_w=3 _status_col_w=11 _result_col_w=8
	local _pod_col_w _node_col_w
	_pod_col_w=$(_vl_max_len 8 "Pod Name" "${_pod_array[@]}")
	_node_col_w=4
	local pod_name pod_node
	if [[ "$show_node" -eq 1 ]]; then
		for pod_name in "${_pod_array[@]}"; do
			pod_node=$(_vl_data_field "$pods_response_body" "$pod_name" "nodeName" "-")
			(( ${#pod_node} > _node_col_w )) && _node_col_w=${#pod_node}
		done
		_vl_table_row "$_idx_col_w" "#" "$_pod_col_w" "Pod Name" "$_node_col_w" "Node" \
			"$_status_col_w" "Status" "$_result_col_w" "Result" "Created Time"
		_vl_table_row "$_idx_col_w" "---" "$_pod_col_w" "$(_vl_dash "$_pod_col_w")" \
			"$_node_col_w" "$(_vl_dash "$_node_col_w")" "$_status_col_w" "$(_vl_dash "$_status_col_w")" \
			"$_result_col_w" "$(_vl_dash "$_result_col_w")" "--------------------"
	else
		_vl_table_row "$_idx_col_w" "#" "$_pod_col_w" "Pod Name" \
			"$_status_col_w" "Status" "$_result_col_w" "Result" "Created Time"
		_vl_table_row "$_idx_col_w" "---" "$_pod_col_w" "$(_vl_dash "$_pod_col_w")" \
			"$_status_col_w" "$(_vl_dash "$_status_col_w")" \
			"$_result_col_w" "$(_vl_dash "$_result_col_w")" "--------------------"
	fi

	local status_match=0 _idx=1 pod_status pod_start_time pod_result
	for pod_name in "${_pod_array[@]}"; do
		pod_status=$(_vl_data_field "$pods_response_body" "$pod_name" "status" "Unknown")
		pod_start_time=$(_vl_data_field "$pods_response_body" "$pod_name" "createdTimeStamp" "-")
		pod_result="FAIL"
		if [[ -z "$expected_status_regex" || "$pod_status" =~ ^($expected_status_regex)$ ]]; then
			pod_result="PASS"
			((status_match++))
		fi
		if [[ "$show_node" -eq 1 ]]; then
			pod_node=$(_vl_data_field "$pods_response_body" "$pod_name" "nodeName" "-")
			_vl_table_row "$_idx_col_w" "$_idx" "$_pod_col_w" "$pod_name" "$_node_col_w" "$pod_node" \
				"$_status_col_w" "$pod_status" "$_result_col_w" "$pod_result" "$pod_start_time"
		else
			_vl_table_row "$_idx_col_w" "$_idx" "$_pod_col_w" "$pod_name" \
				"$_status_col_w" "$pod_status" "$_result_col_w" "$pod_result" "$pod_start_time"
		fi
		((_idx++))
	done

	_vl_counts_ok "$pod_count" "$expected_count" "$status_match" && check_success=true
	_vl_emit_check "$check_success" "$pods_http_code" "$pods_response_body"
}

check_job_by_label() {
	local step_name="$1" label_pattern="$2"
	local jobs_response
	jobs_response=$(api_get_with_status "/multi-cluster/jobs" "$step_name")
	parse_api_response "$jobs_response"
	local jobs_http_code="$API_PARSE_HTTP_CODE"
	local jobs_response_body="$API_PARSE_RESPONSE_BODY"
	local check_success=false
	echo "  📄 GET 결과" >&2

	if api_response_body_success "$jobs_response_body"; then
		local job_json job_name namespace status
		job_json=$(echo "$jobs_response_body" | jq -c --arg p "$label_pattern" \
			'.data[] | select((.labels // [])[] | contains($p))' 2>/dev/null | head -1)
		job_name=$(echo "$job_json" | jq -r '.name // empty' 2>/dev/null)
		if _vl_jq_has "$job_name"; then
			check_success=true
			namespace=$(echo "$job_json" | jq -r '.namespace // "-"' 2>/dev/null)
			status=$(echo "$job_json" | jq -r '.status // "-"' 2>/dev/null)
			viola_api_kv_line "name" "$job_name" >&2
			viola_api_kv_line "namespace" "${namespace:--}" >&2
			viola_api_kv_line "status" "${status:--}" >&2
		else
			viola_api_kv_line "message" "Job을 찾을 수 없습니다" >&2
		fi
	else
		viola_api_kv_line "message" "Jobs GET 실패: HTTP $jobs_http_code" >&2
	fi
	_vl_emit_check "$check_success" "$jobs_http_code" "$jobs_response_body"
}

_vl_cronjob_job_status() {
	local body="$1"
	local succeeded failed active
	succeeded=$(echo "$body" | jq -r '(.data.data.status.succeeded // 0)' 2>/dev/null)
	failed=$(echo "$body" | jq -r '(.data.data.status.failed // 0)' 2>/dev/null)
	active=$(echo "$body" | jq -r '(.data.data.status.active // 0)' 2>/dev/null)
	[[ "$succeeded" =~ ^[0-9]+$ ]] || succeeded=0
	[[ "$failed" =~ ^[0-9]+$ ]] || failed=0
	[[ "$active" =~ ^[0-9]+$ ]] || active=0
	if (( succeeded >= 1 )); then
		printf '%s' "Complete"
	elif (( failed >= 1 )); then
		printf '%s' "Failed"
	elif (( active >= 1 )); then
		printf '%s' "Running"
	else
		echo "$body" | jq -r '
			[.data.data.status.conditions[]? | select(.status == "True") | .type] |
			if index("Failed") != null then "Failed"
			elif index("Complete") != null then "Complete"
			elif index("Suspended") != null then "Suspended"
			else "Unknown" end' 2>/dev/null
	fi
}

check_cronjob_jobs() {
	local step_name="$1" cronjob_pattern="$2" expected_count="$3"
	local jobs_response
	jobs_response=$(api_get_with_status "/multi-cluster/jobs" "$step_name")
	parse_api_response "$jobs_response"
	local jobs_http_code="$API_PARSE_HTTP_CODE"
	local jobs_response_body="$API_PARSE_RESPONSE_BODY"
	local check_success=false

	echo "  📄 확인 결과" >&2
	if ! api_response_body_success "$jobs_response_body"; then
		viola_api_kv_line "Job Count" "0" >&2
		echo "" >&2
		viola_api_kv_line "message" "Jobs GET 실패: HTTP $jobs_http_code" >&2
		_vl_emit_check "$check_success" "$jobs_http_code" "$jobs_response_body"
		return 0
	fi

	local cronjob_jobs
	cronjob_jobs=$(echo "$jobs_response_body" | jq -r --arg p "$cronjob_pattern" \
		'.data[] | select((.labels // [])[] | contains($p)) | .name' 2>/dev/null | sort -u)
	local -a job_array=()
	_vl_lines_to_array job_array "$cronjob_jobs"
	local job_count=${#job_array[@]}
	viola_api_kv_line "Job Count" "$job_count" >&2
	echo "" >&2

	local _idx_col_w=3 _status_col_w=11 _result_col_w=8
	local _job_col_w
	_job_col_w=$(_vl_max_len 8 "Job Name" "${job_array[@]}")
	_vl_table_row "$_idx_col_w" "#" "$_job_col_w" "Job Name" \
		"$_status_col_w" "Status" "$_result_col_w" "Result" "Completion Time"
	_vl_table_row "$_idx_col_w" "---" "$_job_col_w" "$(_vl_dash "$_job_col_w")" \
		"$_status_col_w" "$(_vl_dash "$_status_col_w")" \
		"$_result_col_w" "$(_vl_dash "$_result_col_w")" "--------------------"

	local complete_count=0 failed_count=0 _idx=1 job_name job_status job_result
	local job_status_response job_status_body job_completion_time _completion_disp
	for job_name in "${job_array[@]}"; do
		job_status_response=$(api_get_with_status "/namespaces/$NAMESPACE/jobs/$job_name" "Job 상태 확인")
		parse_api_response "$job_status_response"
		job_status_body="$API_PARSE_RESPONSE_BODY"
		job_status=$(_vl_cronjob_job_status "$job_status_body")
		job_completion_time=$(echo "$job_status_body" | jq -r '.data.data.status.completionTime // "N/A"' 2>/dev/null)
		_completion_disp="-"
		[[ "$job_completion_time" != "N/A" && -n "$job_completion_time" ]] && _completion_disp="$job_completion_time"
		job_result="FAIL"
		case "$job_status" in
			Complete|Succeeded|Running)
				job_result="PASS"
				((complete_count++))
				;;
			Failed)
				((failed_count++))
				;;
		esac
		_vl_table_row "$_idx_col_w" "$_idx" "$_job_col_w" "$job_name" \
			"$_status_col_w" "$job_status" "$_result_col_w" "$job_result" "$_completion_disp"
		((_idx++))
	done

	[[ "$job_count" -eq "$expected_count" && "$failed_count" -eq 0 && "$complete_count" -eq "$expected_count" ]] && check_success=true
	_vl_emit_check "$check_success" "$jobs_http_code" "$jobs_response_body"
}

# PVC 의 PV 이름 — 목록 항목의 필드명이 엔드포인트마다 달라 없을 수 있어, 그때는 단건 GET 으로 조회
_vl_pvc_volume_name() {
	local body="$1" pvc_name="$2" step_name="$3" v resp
	v=$(echo "$body" | jq -r --arg n "$pvc_name" \
		'.data[] | select(.name==$n) | (.persistentVolume // .volumeName // .spec.volumeName // empty)' 2>/dev/null)
	if ! _vl_jq_has "$v"; then
		resp=$(api_get_with_status "/namespaces/$NAMESPACE/persistentvolumeclaims/$pvc_name" "$step_name")
		parse_api_response "$resp"
		v=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '
			.data.data.data.spec.volumeName // .data.data.spec.volumeName //
			.result.data.spec.volumeName // .data.data.persistentVolume //
			.data.persistentVolume // empty' 2>/dev/null)
	fi
	_vl_jq_has "$v" && printf '%s' "$v" || printf '%s' "-"
}

check_statefulset_pvcs() {
	local step_name="$1" statefulset_pattern="$2" expected_count="${3:-2}"
	local pvc_names=""
	local pvcs_response
	pvcs_response=$(api_get_with_status "/multi-cluster/persistentvolumeclaims" "$step_name")
	parse_api_response "$pvcs_response"
	local pvcs_http_code="$API_PARSE_HTTP_CODE"
	local pvcs_response_body="$API_PARSE_RESPONSE_BODY"
	local check_success=false

	if ! api_response_body_success "$pvcs_response_body"; then
		_vl_check_get_fail "PVC Count" "$expected_count" "$pvcs_http_code" "PVCs GET 실패: HTTP $pvcs_http_code"
		_vl_emit_check "$check_success" "$pvcs_http_code" "$pvcs_response_body" "$pvc_names"
		return 0
	fi

	local statefulset_pvcs
	statefulset_pvcs=$(echo "$pvcs_response_body" | jq -r --arg p "$statefulset_pattern" \
		'.data[] | select(.name | contains($p)) | .name' 2>/dev/null)
	local -a _pvc_array=()
	_vl_lines_to_array _pvc_array "$statefulset_pvcs"
	local pvc_count=${#_pvc_array[@]}
	echo "  📄 GET 결과" >&2
	viola_api_kv_line "PVC Count" "${pvc_count}/${expected_count:-$pvc_count}" >&2
	echo "" >&2

	local _idx_col_w=3 _status_col_w=11 _result_col_w=8
	local _pvc_col_w
	_pvc_col_w=$(_vl_max_len 8 "PVC Name" "${_pvc_array[@]}")
	_vl_table_row "$_idx_col_w" "#" "$_pvc_col_w" "PVC Name" \
		"$_status_col_w" "Status" "$_result_col_w" "Result" "Volume"
	_vl_table_row "$_idx_col_w" "---" "$_pvc_col_w" "$(_vl_dash "$_pvc_col_w")" \
		"$_status_col_w" "$(_vl_dash "$_status_col_w")" \
		"$_result_col_w" "$(_vl_dash "$_result_col_w")" "--------------------"

	local bound_count=0 _idx=1 pvc_name pvc_status pvc_volume pvc_result
	for pvc_name in "${_pvc_array[@]}"; do
		pvc_status=$(_vl_data_field "$pvcs_response_body" "$pvc_name" "status" "Unknown")
		pvc_volume=$(_vl_pvc_volume_name "$pvcs_response_body" "$pvc_name" "$step_name")
		pvc_result="FAIL"
		if [[ "$pvc_status" == "Bound" ]]; then
			pvc_result="PASS"
			((bound_count++))
		fi
		_vl_table_row "$_idx_col_w" "$_idx" "$_pvc_col_w" "$pvc_name" \
			"$_status_col_w" "$pvc_status" "$_result_col_w" "$pvc_result" "$pvc_volume"
		((_idx++))
		pvc_names="${pvc_names:+$pvc_names,}$pvc_name"
	done

	_vl_counts_ok "$pvc_count" "$expected_count" "$bound_count" && check_success=true
	_vl_emit_check "$check_success" "$pvcs_http_code" "$pvcs_response_body" "$pvc_names"
}
