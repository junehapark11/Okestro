#!/bin/bash
# Viola create 시나리오 — GET 응답 본문 파싱·출력·verify 콜백

if [[ "${VL_GET_RESOURCE_DETAILS_LOADED:-}" == "true" ]]; then
	return 0 2>/dev/null || exit 0
fi
export VL_GET_RESOURCE_DETAILS_LOADED="true"

vl_get_resource_detail_sep() {
	printf '   %s\n' '──────────────────────────────────'
}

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
	local ready_disp="❌ NotReady"
	if [[ "$status" == "Running" ]]; then
		ready_disp="✅ Ready"
	fi
	echo "  * Pod"
	echo "    🧩 Name        : ${name:-N/A}"
	echo "    🌐 Pod IP      : ${ip:-N/A}"
	echo "    🔖 Label(app)  : ${app_label:--}"
	echo "    🖥️ Node        : ${node:-N/A}"
	echo "    🧭 상태        : ${status:-Unknown}"
	echo "    💡 준비 여부   : ${ready_disp}"
	vl_get_resource_detail_sep
}

# Pod JSON을 받아 IP/Label 보강 후 출력하고, 상태를 LAST_POD_STATUS에 기록
print_pod_details_with_enrichment() {
	local pod_json="$1"
	local name ip node status app_label pod_detail pod_detail_body ip_d app_d
	name=$(echo "$pod_json" | jq -r '.name // empty' 2>/dev/null)
	ip=$(echo "$pod_json" | jq -r '.status.podIP // .podIP // .ip // "N/A"' 2>/dev/null)
	node=$(echo "$pod_json" | jq -r '.nodeName // .spec.nodeName // .node // "N/A"' 2>/dev/null)
	status=$(echo "$pod_json" | jq -r '.phase // .status // "Unknown"' 2>/dev/null)
	app_label=$(echo "$pod_json" | jq -r '.labels.app // .metadata.labels.app // (try (.labels[]? | select(test("^app=.*")) | split("=")[1]) catch "") // "-"' 2>/dev/null | head -1)

	if [[ "$ip" == "N/A" || -z "$ip" || "$ip" == "null" || "$app_label" == "-" || -z "$app_label" || "$app_label" == "null" ]]; then
		pod_detail=$(api_get_with_status "/namespaces/$NAMESPACE/pods/$name" "Pod 상세 조회")
		parse_api_response "$pod_detail"
		pod_detail_body="$API_PARSE_RESPONSE_BODY"
		ip_d=$(echo "$pod_detail_body" | jq -r '.data.data.status.podIP // .data.status.podIP // .value.status.podIP // empty' 2>/dev/null)
		app_d=$(echo "$pod_detail_body" | jq -r '.data.data.metadata.labels.app // .data.metadata.labels.app // .value.metadata.labels.app // empty' 2>/dev/null)
		[[ -n "$ip_d" && "$ip_d" != "null" ]] && ip="$ip_d"
		[[ -n "$app_d" && "$app_d" != "null" ]] && app_label="$app_d"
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
	if [[ -n "$app_label_fallback" ]]; then
		echo "$pods_json" | jq -c --arg n "$deployment_name" --arg app "$app_label_fallback" \
			'.[] | select((.owner[]? | tostring | contains($n)) or (.labels[]? | tostring | contains($n)) or (.labels.app? == $n or .metadata.labels.app? == $n or .labels.app? == $app or .metadata.labels.app? == $app))' \
			2>/dev/null | head -1
	else
		echo "$pods_json" | jq -c --arg n "$deployment_name" \
			'.[] | select((.owner[]? | tostring | contains($n)) or (.labels[]? | tostring | contains($n)) or (.labels.app? == $n or .metadata.labels.app? == $n))' \
			2>/dev/null | head -1
	fi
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
		echo "  🔐 [Ingress Policy #1] ([AT-VLA-S03-019])"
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
		echo "   🎀 [Egress Policy #1] ([AT-VLA-S03-021])"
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
# Viola API 응답 본문 jq 헬퍼
# -----------------------------------------------------------------------------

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

# -----------------------------------------------------------------------------
# RBAC verbs 출력 (Role / ClusterRole)
# style: role (기본) | cluster
# -----------------------------------------------------------------------------

print_verbs() {
	local verbs="$1" style="${2:-role}"
	[[ -z "$verbs" || "$verbs" == "null" ]] && return 0

	local indent header_line=false
	case "$style" in
		cluster)
			header_line=true
			indent="          "
			;;
		*)
			indent="       "
			;;
	esac

	[[ "$header_line" == true ]] && echo "        🔒 권한 :"

	echo "$verbs" | jq -r '.[]' 2>/dev/null | while IFS= read -r verb; do
		[[ -z "$verb" || "$verb" == "null" ]] && continue
		local desc
		case "$verb" in
			get)              desc="개별 리소스 조회 권한" ;;
			watch)            desc="리소스 변경 감시 권한" ;;
			list)             desc="리소스 목록 조회 권한" ;;
			create)           desc="리소스 생성 권한" ;;
			update)           desc="리소스 수정 권한" ;;
			patch)            desc="리소스 부분 수정 권한" ;;
			delete)           desc="리소스 삭제 권한" ;;
			deletecollection) desc="리소스 일괄 삭제 권한" ;;
			*)                desc="" ;;
		esac
		if [[ "$style" == "cluster" ]]; then
			if [[ -n "$desc" ]]; then
				echo "${indent}🔒 ${verb}: ${desc}"
			else
				echo "${indent}🔒 ${verb}"
			fi
		else
			if [[ -n "$desc" ]]; then
				echo "${indent}🔒 권한: ${verb} ▶ ${desc}"
			else
				echo "${indent}🔒 권한: ${verb}"
			fi
		fi
	done
}

# -----------------------------------------------------------------------------
# GET verify 콜백 (시나리오 create 공통)
# -----------------------------------------------------------------------------

verify_configmap_from_body() {
	local body="$1"
	echo "  📥 GET 성공 -> ConfigMap 확인 완료 "
	echo "    📋 ConfigMap Data:"
	local app_config app_url
	app_config=$(vl_jq_pick_data "$body" "APP_CONFIG")
	app_url=$(vl_jq_pick_data "$body" "APP_URL")
	[[ -n "$app_config" && "$app_config" != "null" ]] && echo "      ✅ APP_CONFIG: $app_config"
	[[ -n "$app_url" && "$app_url" != "null" ]] && echo "      ✅ APP_URL: $app_url"
	if [[ -z "$app_config" || "$app_config" == "null" ]] && [[ -z "$app_url" || "$app_url" == "null" ]]; then
		echo "      ⚠️  ConfigMap에 data를 찾을 수 없습니다."
	fi
	return 0
}

verify_secret_from_body() {
	local body="$1"
	echo "  📥 GET 성공 -> Secret 확인 완료 "
	echo "    🔐 Secret Data:"
	local username password
	username=$(vl_jq_pick_data "$body" "username")
	password=$(vl_jq_pick_data "$body" "password")
	if [[ -n "$username" && "$username" != "null" ]]; then
		echo "      ✅ \"username\": \"$username\" (decoded: $(echo "$username" | base64 -d 2>/dev/null || echo "디코딩 실패"))"
	fi
	if [[ -n "$password" && "$password" != "null" ]]; then
		echo "      ✅ \"password\": \"$password\" (decoded: $(echo "$password" | base64 -d 2>/dev/null || echo "디코딩 실패"))"
	fi
	if [[ -z "$username" || "$username" == "null" ]] && [[ -z "$password" || "$password" == "null" ]]; then
		echo "      ⚠️  Secret에 data를 찾을 수 없습니다."
	fi
	return 0
}

verify_serviceaccount_from_body() {
	local body="$1"
	echo ""
	echo "  📥 Service Account GET 성공 -> Service Account 확인 완료 "
	echo "    👤 Service Account 정보:"
	local kind account_name namespace
	kind=$(echo "$body" | jq -r '.data.data.data.kind // .data.data.kind // .result.data.kind // empty' 2>/dev/null)
	account_name=$(vl_jq_meta_from_body "$body" "name")
	namespace=$(vl_jq_meta_from_body "$body" "namespace")
	[[ -n "$kind" && "$kind" != "null" ]] && echo "      📦 kind: \"$kind\""
	[[ -n "$account_name" && "$account_name" != "null" ]] && echo "      🆔 Account_name: \"$account_name\""
	[[ -n "$namespace" && "$namespace" != "null" ]] && echo "      🌐 namespace: \"$namespace\""
	if [[ -z "$kind" || "$kind" == "null" ]] && [[ -z "$account_name" || "$account_name" == "null" ]] && [[ -z "$namespace" || "$namespace" == "null" ]]; then
		echo "      ⚠️  Service Account 정보를 찾을 수 없습니다."
	fi
	return 0
}

verify_role_from_body() {
	local body="$1"
	echo "  📥 GET 성공 -> Role 확인 완료 "
	echo "    🎯 Role 정보:"
	local role_name namespace resources verbs resources_str
	role_name=$(vl_jq_meta_from_body "$body" "name")
	namespace=$(vl_jq_meta_from_body "$body" "namespace")
	[[ -n "$role_name" && "$role_name" != "null" ]] && echo "      🎯 Role Name: $role_name"
	[[ -n "$namespace" && "$namespace" != "null" ]] && echo "      🌐 namespace: \"$namespace\""
	resources=$(echo "$body" | jq -r '.data.data.rules[0].resources // empty' 2>/dev/null)
	if [[ -n "$resources" && "$resources" != "null" ]]; then
		resources_str=$(echo "$resources" | jq -r 'join(", ")' 2>/dev/null)
		[[ -n "$resources_str" && "$resources_str" != "null" ]] && echo "      📦 Resources: $resources_str"
	fi
	verbs=$(echo "$body" | jq -r '.data.data.rules[0].verbs // empty' 2>/dev/null)
	print_verbs "$verbs"
	if [[ -z "$role_name" || "$role_name" == "null" ]] && [[ -z "$resources" || "$resources" == "null" ]] && [[ -z "$verbs" || "$verbs" == "null" ]]; then
		echo "      ⚠️  Role 정보를 찾을 수 없습니다."
	fi
	return 0
}

verify_rolebinding_from_body() {
	local body="$1"
	echo "  📥 GET 성공 -> Role Binding 확인 완료 "
	echo "    🔗 Role Binding 정보:"
	local rb_name namespace linked_role linked_sa
	rb_name=$(vl_jq_meta_from_body "$body" "name")
	namespace=$(vl_jq_meta_from_body "$body" "namespace")
	linked_role=$(echo "$body" | jq -r '.data.data.data.roleRef.name // .data.data.roleRef.name // .result.data.roleRef.name // empty' 2>/dev/null)
	linked_sa=$(echo "$body" | jq -r '.data.data.data.subjects[0].name // .data.data.subjects[0].name // .result.data.subjects[0].name // empty' 2>/dev/null)
	[[ -n "$rb_name" && "$rb_name" != "null" && -n "$namespace" && "$namespace" != "null" ]] && \
		echo "      🔒 RoleBinding: '$rb_name' @ '$namespace'"
	[[ -n "$linked_role" && "$linked_role" != "null" ]] && echo "      🔧 연동된 Role: Role '$linked_role'"
	[[ -n "$linked_sa" && "$linked_sa" != "null" ]] && echo "      👥 연동된 ServiceAccount: $linked_sa"
	if [[ -z "$rb_name" || "$rb_name" == "null" ]] && [[ -z "$linked_role" || "$linked_role" == "null" ]] && [[ -z "$linked_sa" || "$linked_sa" == "null" ]]; then
		echo "      ⚠️  Role Binding 정보를 찾을 수 없습니다."
	fi
	return 0
}

verify_resourcequota_from_body() {
	local body="$1"
	echo "  📥 GET 성공 -> Resource Quota 확인 완료 "
	local rq_name rq_namespace
	rq_name=$(echo "$body" | jq -r '.data.data.metadata.name // empty' 2>/dev/null)
	rq_namespace=$(echo "$body" | jq -r '.data.data.metadata.namespace // empty' 2>/dev/null)
	[[ -n "$rq_name" && "$rq_name" != "null" ]] && echo "    이름: $rq_name"
	[[ -n "$rq_namespace" && "$rq_namespace" != "null" ]] && echo "    Namespace: $rq_namespace"
	echo "    spec:"
	echo "$body" | jq -r '.data.data.spec | to_entries[] | "      \(.key):", (.value | to_entries[] | "        \(.key): \(.value)")' 2>/dev/null
	echo "    status:"
	echo "$body" | jq -r '.data.data.status | to_entries[] | "      \(.key):", (.value | to_entries[] | "        \(.key): \(.value)")' 2>/dev/null
	return 0
}

verify_deployment_from_body() {
	local body="$1"
	echo "  📥 Deployment GET 성공 -> Deployment 확인 완료 "
	print_deployment_details_from_body "$body" "1"
	local deployment_name namespace
	deployment_name=$(echo "$body" | jq -r '.data.data.metadata.name // empty' 2>/dev/null)
	namespace=$(echo "$body" | jq -r '.data.data.metadata.namespace // empty' 2>/dev/null)
	[[ -n "$deployment_name" && "$deployment_name" != "null" && -n "$namespace" && "$namespace" != "null" ]] && \
		echo "      🚀 Deployment: $deployment_name @ $namespace"
	local replicas_requested replicas_ready replicas_available replicas_updated replicas_unavailable
	replicas_requested=$(echo "$body" | jq -r '.data.data.spec.replicas // empty' 2>/dev/null)
	replicas_ready=$(echo "$body" | jq -r '.data.data.status.readyReplicas // 0' 2>/dev/null)
	replicas_available=$(echo "$body" | jq -r '.data.data.status.availableReplicas // 0' 2>/dev/null)
	replicas_updated=$(echo "$body" | jq -r '.data.data.status.updatedReplicas // 0' 2>/dev/null)
	replicas_unavailable=$(echo "$body" | jq -r '.data.data.status.unavailableReplicas // 0' 2>/dev/null)
	if [[ -n "$replicas_requested" && "$replicas_requested" != "null" ]]; then
		echo "      📊 Replicas:"
		echo "        >> 요청: $replicas_requested"
		echo "        >> 준비: $replicas_ready, 가용: $replicas_available, 업데이트 완료: $replicas_updated "
		echo "        >> 사용 불가: $replicas_unavailable"
	fi
	echo ""
	local env_vars env_from serviceaccount node_selector volumes volume_mounts
	env_vars=$(echo "$body" | jq -r '.data.data.spec.template.spec.containers[0].env // empty' 2>/dev/null)
	if [[ -n "$env_vars" && "$env_vars" != "null" ]]; then
		echo "      🔧 [Env Variables]"
		echo "$env_vars" | jq -r '.[] | "         - ConfigMap(\"\(.valueFrom.configMapKeyRef.name)\", key=\"\(.valueFrom.configMapKeyRef.key)\")"' 2>/dev/null
	fi
	env_from=$(echo "$body" | jq -r '.data.data.spec.template.spec.containers[0].envFrom // empty' 2>/dev/null)
	if [[ -n "$env_from" && "$env_from" != "null" ]]; then
		echo "      📋 [envFrom]"
		echo "$env_from" | jq -r '.[] | "        - Secret: \(.secretRef.name)"' 2>/dev/null
	fi
	echo ""
	serviceaccount=$(echo "$body" | jq -r '.data.data.spec.template.spec.serviceAccountName // empty' 2>/dev/null)
	[[ -n "$serviceaccount" && "$serviceaccount" != "null" ]] && echo "      👤 ServiceAccount: $serviceaccount"
	node_selector=$(echo "$body" | jq -r '.data.data.spec.template.spec.nodeSelector // empty' 2>/dev/null)
	if [[ -n "$node_selector" && "$node_selector" != "null" ]]; then
		echo "      🎯 NodeSelector:"
		echo "$node_selector" | jq -r 'to_entries[] | "        \(.key): \(.value)"' 2>/dev/null
	fi
	echo ""
	volumes=$(echo "$body" | jq -r '.data.data.spec.template.spec.volumes // empty' 2>/dev/null)
	if [[ -n "$volumes" && "$volumes" != "null" ]]; then
		echo "      💾 PVC Usage:"
		echo "$volumes" | jq -r '.[] | select(.persistentVolumeClaim) | "        PVC \(.persistentVolumeClaim.claimName) <- Volume \(.name)"' 2>/dev/null
	fi
	volume_mounts=$(echo "$body" | jq -r '.data.data.spec.template.spec.containers[0].volumeMounts // empty' 2>/dev/null)
	if [[ -n "$volume_mounts" && "$volume_mounts" != "null" ]]; then
		echo "      📁 Volume Mounts:"
		echo "$volume_mounts" | jq -r '.[] | "        > volume name: \(.name) <- mountPath: \(.mountPath)"' 2>/dev/null
	fi
	return 0
}

verify_clusterrole_from_body() {
	local body="$1"
	echo "  📥 GET 성공 -> Cluster Role 확인 완료 "
	echo "    🔧 Cluster Role 정보:"
	local clusterrole_name rules rule_count i
	clusterrole_name=$(echo "$body" | jq -r '.data.data.metadata.name // empty' 2>/dev/null)
	[[ -n "$clusterrole_name" && "$clusterrole_name" != "null" ]] && echo "      🔧 ClusterRole: $clusterrole_name"
	rules=$(echo "$body" | jq -r '.data.data.rules // empty' 2>/dev/null)
	if [[ -n "$rules" && "$rules" != "null" ]]; then
		rule_count=$(echo "$rules" | jq 'length' 2>/dev/null)
		for ((i=0; i<rule_count; i++)); do
			echo "      📋 [Rule #$((i+1))]"
			local api_groups resources verbs api_groups_str resources_str
			api_groups=$(echo "$rules" | jq -r ".[$i].apiGroups // empty" 2>/dev/null)
			if [[ -n "$api_groups" && "$api_groups" != "null" ]]; then
				api_groups_str=$(echo "$api_groups" | jq -r 'join(", ")' 2>/dev/null)
				[[ -n "$api_groups_str" && "$api_groups_str" != "null" ]] && echo "        📦 API Group: $api_groups_str"
			fi
			resources=$(echo "$rules" | jq -r ".[$i].resources // empty" 2>/dev/null)
			if [[ -n "$resources" && "$resources" != "null" ]]; then
				resources_str=$(echo "$resources" | jq -r 'join(", ")' 2>/dev/null)
				[[ -n "$resources_str" && "$resources_str" != "null" ]] && echo "        📦 Resources: $resources_str"
			fi
			verbs=$(echo "$rules" | jq -r ".[$i].verbs // empty" 2>/dev/null)
			print_verbs "$verbs" cluster
		done
	else
		echo "      ⚠️  Cluster Role 규칙을 찾을 수 없습니다."
	fi
	return 0
}

verify_clusterrolebinding_from_body() {
	local body="$1"
	echo "  📥 GET 성공 -> Cluster Role Binding 확인 완료 "
	echo "    🔗 Cluster Role Binding 정보:"
	local crb_name linked_cr linked_sa
	crb_name=$(echo "$body" | jq -r '.data.data.metadata.name // empty' 2>/dev/null)
	linked_cr=$(echo "$body" | jq -r '.data.data.roleRef.name // empty' 2>/dev/null)
	linked_sa=$(echo "$body" | jq -r '.data.data.subjects[0].name // empty' 2>/dev/null)
	[[ -n "$crb_name" && "$crb_name" != "null" ]] && echo "      🔒 RoleBinding: '$crb_name'"
	[[ -n "$linked_cr" && "$linked_cr" != "null" ]] && echo "      🔧 연동된 Role: ClusterRole '$linked_cr'"
	[[ -n "$linked_sa" && "$linked_sa" != "null" ]] && echo "      👥 연동된 ServiceAccount: $linked_sa"
	if [[ -z "$crb_name" || "$crb_name" == "null" ]] && [[ -z "$linked_cr" || "$linked_cr" == "null" ]] && [[ -z "$linked_sa" || "$linked_sa" == "null" ]]; then
		echo "      ⚠️  Cluster Role Binding 정보를 찾을 수 없습니다."
	fi
	return 0
}

# PV/PVC bound 판정 — VL_BOUND_OK=true/false, verbose=1 이면 상세 출력
evaluate_pv_pvc_bound_from_body() {
	local body="$1" kind="$2" verbose="${3:-1}"
	VL_BOUND_OK=false
	if ! api_response_body_success "$body"; then
		return 1
	fi
	local phase ref_val
	phase=$(echo "$body" | jq -r '.data.data.data.status.phase // .data.data.status.phase // .result.data.status.phase // empty' 2>/dev/null)
	if [[ "$kind" == "pv" ]]; then
		ref_val=$(echo "$body" | jq -r '.data.data.data.spec.claimRef.name // .data.data.spec.claimRef.name // .result.data.spec.claimRef.name // empty' 2>/dev/null)
		[[ "$verbose" == "1" ]] && echo "  📥 PV GET 성공 -> PV 확인 완료 " && echo "    💾 PV 상태 확인:"
	else
		ref_val=$(echo "$body" | jq -r '.data.data.data.spec.volumeName // .data.data.spec.volumeName // .result.data.spec.volumeName // empty' 2>/dev/null)
		[[ "$verbose" == "1" ]] && echo "  📥 PVC GET 성공 -> PVC 확인 완료 " && echo "    💾 PVC 상태 확인:"
	fi
	if [[ -n "$phase" && "$phase" != "null" ]]; then
		[[ "$verbose" == "1" ]] && echo "      ✅ ${kind^^} Status: $phase"
		if [[ "$phase" == "Bound" && -n "$ref_val" && "$ref_val" != "null" ]]; then
			[[ "$verbose" == "1" ]] && echo "      ✅ ${kind^^}가 $( [[ "$kind" == "pv" ]] && echo "PVC" || echo "PV" )와 Bound됨: $ref_val"
			VL_BOUND_OK=true
			return 0
		fi
		[[ "$verbose" == "1" ]] && echo "      ⚠️  ${kind^^}가 아직 Bound되지 않음 (Status: $phase)"
	else
		[[ "$verbose" == "1" ]] && echo "      ⚠️  ${kind^^} 상태 정보를 찾을 수 없습니다."
	fi
	return 1
}

# -----------------------------------------------------------------------------
# 시나리오2 PV / CronJob / DaemonSet / StatefulSet verify
# -----------------------------------------------------------------------------

_pv_phase_from_body() {
	echo "$1" | jq -r '.data.data.data.status.phase // .data.data.status.phase // .result.data.status.phase // empty' 2>/dev/null
}

verify_pv_exists_from_body() {
	local body="$1" pv_name="${2:-}"
	if api_response_body_success "$body"; then
		[[ -n "$pv_name" ]] && echo "    ✅ PV 생성 확인 완료: $pv_name"
		return 0
	fi
	return 1
}

evaluate_pv_available_from_body() {
	local body="$1" label="${2:-PV}"
	VL_PV_AVAILABLE_OK=false
	if ! api_response_body_success "$body"; then
		echo "      ⚠️  ${label} 상태 확인 실패"
		return 1
	fi
	local phase
	phase=$(_pv_phase_from_body "$body")
	if [[ "$phase" == "Available" ]]; then
		echo "      ✅ ${label} 상태: $phase"
		VL_PV_AVAILABLE_OK=true
		return 0
	fi
	echo "      ⚠️  ${label} 상태: ${phase:-Unknown} (Available 대기 중)"
	return 1
}

print_cronjob_details_from_body() {
	local body="$1"
	local cronjob_name namespace schedule container_name image command args command_str args_str
	echo "    CronJob 정보 파싱 결과:"
	cronjob_name=$(vl_jq_meta_from_body "$body" "name")
	[[ -n "$cronjob_name" && "$cronjob_name" != "null" ]] && echo "      📌 CronJob 이름: $cronjob_name"
	namespace=$(vl_jq_meta_from_body "$body" "namespace")
	[[ -n "$namespace" && "$namespace" != "null" ]] && echo "      📦 Namespace: $namespace"
	schedule=$(echo "$body" | jq -r '.data.data.spec.schedule // empty' 2>/dev/null)
	[[ -n "$schedule" && "$schedule" != "null" ]] && echo "      ⏰ Schedule: $schedule"
	container_name=$(echo "$body" | jq -r '.data.data.spec.jobTemplate.spec.template.spec.containers[0].name // empty' 2>/dev/null)
	[[ -n "$container_name" && "$container_name" != "null" ]] && echo "      🐳 컨테이너 이름: $container_name"
	image=$(echo "$body" | jq -r '.data.data.spec.jobTemplate.spec.template.spec.containers[0].image // empty' 2>/dev/null)
	[[ -n "$image" && "$image" != "null" ]] && echo "      🖼️ 이미지: $image"
	command=$(echo "$body" | jq -r '.data.data.spec.jobTemplate.spec.template.spec.containers[0].command // empty' 2>/dev/null)
	if [[ -n "$command" && "$command" != "null" ]]; then
		command_str=$(echo "$command" | jq -r 'join(" ")' 2>/dev/null)
		[[ -n "$command_str" && "$command_str" != "null" ]] && echo "      🔧 명령어: $command_str"
	elif [[ -z "$command" || "$command" == "null" ]]; then
		args=$(echo "$body" | jq -r '.data.data.spec.jobTemplate.spec.template.spec.containers[0].args // empty' 2>/dev/null)
		if [[ -n "$args" && "$args" != "null" ]]; then
			args_str=$(echo "$args" | jq -r 'join(" ")' 2>/dev/null)
			[[ -n "$args_str" && "$args_str" != "null" ]] && echo "      🔧 명령어: $args_str"
		fi
	fi
}

verify_cronjob_from_body() {
	local body="$1"
	local name
	name=$(vl_jq_meta_from_body "$body" "name")
	[[ -z "$name" || "$name" == "null" ]] && return 1
	echo ""
	echo "    ✅ CronJob 생성 확인 완료: $name"
	print_cronjob_details_from_body "$body"
	return 0
}

verify_daemonset_from_body() {
	local body="$1" ds_name="${2:-}"
	api_response_body_success "$body" || return 1
	echo "    ✅ DaemonSet 생성 확인 완료: ${ds_name:-$(vl_jq_meta_from_body "$body" name)}"
	return 0
}

verify_statefulset_from_body() {
	local body="$1" sts_name="${2:-}"
	api_response_body_success "$body" || return 1
	echo "    ✅ StatefulSet 생성 확인 완료: ${sts_name:-$(vl_jq_meta_from_body "$body" name)}"
	return 0
}

# multi-cluster nodes 목록 JSON (배열)
_viol_nodes_array_from_body() {
	local body="$1"
	echo "$body" | jq -c '
		if (.data and (.data|type=="array")) then .data
		elif (.data and .data.list) then .data.list
		elif .list then .list
		elif .items then .items
		else [] end' 2>/dev/null
}

_viol_worker_nodes_json() {
	local nodes_json="$1"
	echo "$nodes_json" | jq -c --arg pid "${X_PROVIDER_ID:-}" '
		[.[] | select((.role // "") != "control-plane")]
		| if $pid != "" then [.[] | select((.providerId // .provider_id // "") == "" or (.providerId // .provider_id) == $pid)] else . end' 2>/dev/null
}

# Worker 노드 수 (DaemonSet NODE_NUM)
viol_resolve_worker_node_count() {
	local step_label="${1:-시나리오2 NODE_NUM: nodes}"
	local count=""
	if command -v kubectl >/dev/null 2>&1; then
		count=$(kubectl get nodes \
			-l '!node-role.kubernetes.io/control-plane' \
			-l '!node-role.kubernetes.io/master' \
			--no-headers 2>/dev/null | wc -l | tr -d '[:space:]')
	fi
	if [[ -n "$count" && "$count" =~ ^[0-9]+$ && "$count" -gt 0 ]]; then
		echo "$count"
		return 0
	fi
	if ! command -v jq >/dev/null 2>&1 || ! declare -F api_get_with_status >/dev/null 2>&1; then
		return 1
	fi
	local resp
	resp=$(api_get_with_status "/multi-cluster/nodes" "$step_label")
	parse_api_response "$resp"
	if [[ ! "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]]; then
		return 1
	fi
	count=$(echo "$(_viol_worker_nodes_json "$(_viol_nodes_array_from_body "$API_PARSE_RESPONSE_BODY")")" | jq -r 'length' 2>/dev/null)
	if [[ -n "$count" && "$count" =~ ^[0-9]+$ && "$count" -gt 0 ]]; then
		echo "$count"
		return 0
	fi
	return 1
}

# NoSchedule taint 없는 Worker 노드 수 (DaemonSet 기대 Pod 수)
viol_count_nodes_without_noschedule_taint() {
	local step_label="${1:-[AT-VLA-S02-016] DaemonSet 기대 파드 수 (NoSchedule 미적용 Worker 노드)}"
	local resp
	resp=$(api_get_with_status "/multi-cluster/nodes" "$step_label")
	parse_api_response "$resp"
	if [[ ! "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]] || ! command -v jq >/dev/null 2>&1; then
		return 1
	fi
	local body="$API_PARSE_RESPONSE_BODY"
	echo "$body" | jq -e . >/dev/null 2>&1 || return 1
	local worker_target_nodes_json
	worker_target_nodes_json=$(_viol_worker_nodes_json "$(_viol_nodes_array_from_body "$body")")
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
	done <<< "$(echo "$worker_target_nodes_json" | jq -r '.[] | .name // empty')"
	[[ -z "$node_count" || "$node_count" -lt 0 ]] && node_count=0
	echo "$node_count"
	return 0
}

# check_* stdout 파싱 — VL_CHECK_OK, VL_CHECK_HTTP, VL_CHECK_BODY, VL_CHECK_EXTRA(optional)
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

# -----------------------------------------------------------------------------
# 시나리오2 워크로드 검증 (Pod / Job / CronJob Job / StatefulSet PVC)
# - stdout: success|http_code|body(|pvc_names) — 로그는 stderr
# -----------------------------------------------------------------------------

check_pods_by_owner() {
	local step_name="$1"
	local owner_pattern="$2"
	local expected_count="$3"
	local description="$4"
	local expected_status_regex="$5"

	local pods_response
	pods_response=$(api_get_with_status "/multi-cluster/pods" "$step_name")
	parse_api_response "$pods_response"
	local pods_http_code="$API_PARSE_HTTP_CODE"
	local pods_response_body="$API_PARSE_RESPONSE_BODY"
	local pods_success_field
	pods_success_field=$(echo "$pods_response_body" | jq -r '.success // empty' 2>/dev/null)

	local check_success=false

	if [[ "$pods_success_field" == "true" ]]; then
		echo "  📥 Pods GET 성공 -> Pod 목록 확인 완료" >&2

		local owner_pods
		owner_pods=$(echo "$pods_response_body" | jq -r '.data[] | select(.owner[] | contains("'$owner_pattern'")) | .name' 2>/dev/null)

		if [[ -n "$owner_pods" ]]; then
			local pod_count
			pod_count=$(echo "$owner_pods" | wc -l)
			echo "    📦 $description 수: $pod_count" >&2

			if [[ -n "$expected_count" ]]; then
				if [[ "$pod_count" -eq "$expected_count" ]]; then
					echo "    ✅ Pod 개수 검증 성공: $pod_count개 (기대값: $expected_count개)" >&2
					check_success=true
				else
					echo "    Pod 개수 검증 실패: $pod_count개 (기대값: $expected_count개)" >&2
					check_success=false
				fi
			else
				check_success=true
			fi

			echo "    📦 Pod 목록:" >&2
			echo "$owner_pods" | while IFS= read -r pod_name; do
				if [[ -n "$pod_name" ]]; then
					local pod_status pod_node pod_start_time
					pod_status=$(echo "$pods_response_body" | jq -r '.data[] | select(.name=="'$pod_name'") | .status // "Unknown"' 2>/dev/null)
					pod_node=$(echo "$pods_response_body" | jq -r '.data[] | select(.name=="'$pod_name'") | .nodeName // "N/A"' 2>/dev/null)
					pod_start_time=$(echo "$pods_response_body" | jq -r '.data[] | select(.name=="'$pod_name'") | .createdTimeStamp // "N/A"' 2>/dev/null)

					case "$pod_status" in
						"Running"|"Succeeded"|"Completed")
							echo "      🟢 $pod_name (Status: $pod_status, Node: $pod_node, 완료시간: $pod_start_time)" >&2
							;;
						"Failed"|"StartError"|"CrashLoopBackOff")
							echo "      🔴 $pod_name (Status: $pod_status, Node: $pod_node, 완료시간: $pod_start_time)" >&2
							;;
						"Pending")
							echo "      🟡 $pod_name (Status: $pod_status, Node: $pod_node, 완료시간: $pod_start_time)" >&2
							;;
						*)
							echo "      ⚪ $pod_name (Status: $pod_status, Node: $pod_node, 완료시간: $pod_start_time)" >&2
							;;
					esac
				fi
			done

			if [[ -n "$expected_status_regex" ]]; then
				local status_total=0 status_match=0 st
				while IFS= read -r pod_name; do
					[[ -z "$pod_name" ]] && continue
					st=$(echo "$pods_response_body" | jq -r '.data[] | select(.name=="'$pod_name'") | .status // "Unknown"' 2>/dev/null)
					((status_total++))
					if [[ "$st" =~ ^($expected_status_regex)$ ]]; then
						((status_match++))
					fi
				done <<< "$owner_pods"
				echo "" >&2
				echo "    📊 상태 검증: 매칭 $status_match/$status_total (허용: $expected_status_regex)" >&2
				if [[ -n "$expected_count" ]]; then
					if [[ "$status_match" -ne "$expected_count" ]]; then
						echo "    상태 검증 실패: status_match($status_match) != expected_count($expected_count)" >&2
						check_success=false
					fi
				else
					if [[ "$status_match" -ne "$status_total" ]]; then
						echo "    상태 검증 실패: status_match($status_match) != status_total($status_total)" >&2
						check_success=false
					fi
				fi
			fi
		else
			echo "    ⚠️  $description을 찾을 수 없습니다." >&2
			check_success=false
		fi
	else
		echo "  Pods GET 실패: HTTP $pods_http_code" >&2
		check_success=false
	fi

	printf "%s|%s|%s" "$check_success" "$pods_http_code" "$pods_response_body"
}

check_job_by_label() {
	local step_name="$1"
	local label_pattern="$2"
	local description="$3"

	echo "  🔍 $description 확인 중..." >&2
	local jobs_response
	jobs_response=$(api_get_with_status "/multi-cluster/jobs" "$step_name")
	parse_api_response "$jobs_response"
	local jobs_http_code="$API_PARSE_HTTP_CODE"
	local jobs_response_body="$API_PARSE_RESPONSE_BODY"
	local jobs_success_field
	jobs_success_field=$(echo "$jobs_response_body" | jq -r '.success // empty' 2>/dev/null)

	local check_success=false

	if [[ "$jobs_success_field" == "true" ]]; then
		echo "  📥 Jobs GET 성공 -> Job 목록 확인 완료" >&2

		local target_job
		target_job=$(echo "$jobs_response_body" | jq -r '.data[] | select(.labels[] | contains("'$label_pattern'")) | .name' 2>/dev/null)

		if [[ -n "$target_job" ]]; then
			check_success=true
			echo "      Job 정보:" >&2

			local job_name namespace status
			job_name=$(echo "$jobs_response_body" | jq -r '.data[] | select(.labels[] | contains("'$label_pattern'")) | .name' 2>/dev/null | head -1 2>/dev/null)
			namespace=$(echo "$jobs_response_body" | jq -r '.data[] | select(.labels[] | contains("'$label_pattern'")) | .namespace' 2>/dev/null | head -1 2>/dev/null)
			status=$(echo "$jobs_response_body" | jq -r '.data[] | select(.labels[] | contains("'$label_pattern'")) | .status' 2>/dev/null | head -1 2>/dev/null)

			if [[ -n "$job_name" && "$job_name" != "null" ]]; then
				echo "        📌 이름: $job_name" >&2
				echo "        📦 네임스페이스: $namespace" >&2
				echo "        📊 상태: $status" >&2
			fi
		else
			echo "      ⚠️  Job 생성 확인 실패" >&2
			check_success=false
		fi
	else
		echo "      ⚠️  Job 생성 확인 실패" >&2
		check_success=false
	fi

	printf "%s|%s|%s" "$check_success" "$jobs_http_code" "$jobs_response_body"
}

check_cronjob_jobs() {
	local step_name="$1"
	local cronjob_pattern="$2"
	local expected_count="$3"

	echo "  🔍 CronJob에 의해 생성된 Job 확인 중..." >&2
	echo "" >&2

	local jobs_response
	jobs_response=$(api_get_with_status "/multi-cluster/jobs" "$step_name")
	parse_api_response "$jobs_response"
	local jobs_http_code="$API_PARSE_HTTP_CODE"
	local jobs_response_body="$API_PARSE_RESPONSE_BODY"
	local jobs_success_field
	jobs_success_field=$(echo "$jobs_response_body" | jq -r '.success // empty' 2>/dev/null)

	local check_success=false

	if [[ "$jobs_success_field" == "true" ]]; then
		echo "  📥 Jobs GET 성공 -> Job 목록 확인 완료" >&2

		local cronjob_jobs
		cronjob_jobs=$(echo "$jobs_response_body" | jq -r '.data[] | select(.labels[] | contains("'$cronjob_pattern'")) | .name' 2>/dev/null | sort -u)

		if [[ -n "$cronjob_jobs" ]]; then
			local job_array=() job_name
			while IFS= read -r job_name; do
				if [[ -n "$job_name" && "$job_name" != "null" ]]; then
					job_array+=("$job_name")
				fi
			done <<< "$cronjob_jobs"

			local job_count=${#job_array[@]}
			echo "    CronJob에 의해 생성된 Job 수: $job_count" >&2

			local complete_count=0 failed_count=0
			echo "" >&2
			echo "    Job 목록:" >&2
			for job_name in "${job_array[@]}"; do
				if [[ -n "$job_name" ]]; then
					local job_status_response job_status_body job_status
					local succeeded failed active job_completion_time
					job_status_response=$(api_get_with_status "/namespaces/$NAMESPACE/jobs/$job_name" "Job 상태 확인")
					parse_api_response "$job_status_response"
					job_status_body="$API_PARSE_RESPONSE_BODY"
					succeeded=$(echo "$job_status_body" | jq -r '(.data.data.status.succeeded // 0)' 2>/dev/null)
					failed=$(echo "$job_status_body" | jq -r '(.data.data.status.failed // 0)' 2>/dev/null)
					active=$(echo "$job_status_body" | jq -r '(.data.data.status.active // 0)' 2>/dev/null)
					[[ "$succeeded" =~ ^[0-9]+$ ]] || succeeded=0
					[[ "$failed" =~ ^[0-9]+$ ]] || failed=0
					[[ "$active" =~ ^[0-9]+$ ]] || active=0
					job_status="Unknown"
					if (( succeeded >= 1 )); then
						job_status="Complete"
					elif (( failed >= 1 )); then
						job_status="Failed"
					elif (( active >= 1 )); then
						job_status="Running"
					else
						job_status=$(echo "$job_status_body" | jq -r '
						  [.data.data.status.conditions[]? | select(.status == "True") | .type] |
						  if index("Failed") != null then "Failed"
						  elif index("Complete") != null then "Complete"
						  elif index("Suspended") != null then "Suspended"
						  else "Unknown" end' 2>/dev/null)
					fi

					job_completion_time=$(echo "$job_status_body" | jq -r '.data.data.status.completionTime // "N/A"' 2>/dev/null)

					case "$job_status" in
						"Complete"|"Succeeded")
							echo "      🟢 $job_name (Status: $job_status, 완료시간: $job_completion_time)" >&2
							((complete_count++))
							;;
						"Failed")
							echo "      🔴 $job_name (Status: $job_status, 완료시간: $job_completion_time)" >&2
							((failed_count++))
							;;
						"Running")
							echo "      🟢 $job_name (Status: $job_status)" >&2
							((complete_count++))
							;;
						*)
							echo "      ⚪ $job_name (Status: $job_status)" >&2
							;;
					esac
				fi
			done

			echo "" >&2
			echo "    📊 Job 상태 검증: (Succeeded|Complete|Running) $complete_count/$job_count, Failed $failed_count" >&2
			if [[ "$job_count" -eq "$expected_count" && "$failed_count" -eq 0 && "$complete_count" -eq "$expected_count" ]]; then
				echo "      ✅ Job 상태 검증 성공: 모두 Succeeded/Complete/Running" >&2
				check_success=true
			else
				echo "      Job 상태 검증 실패: 개수/상태 불일치" >&2
				check_success=false
			fi
		else
			echo "    ⚠️  CronJob에 의해 생성된 Job을 찾을 수 없습니다." >&2
			check_success=false
		fi
	else
		echo "  Jobs GET 실패: HTTP $jobs_http_code" >&2
		check_success=false
	fi

	printf "%s|%s|%s" "$check_success" "$jobs_http_code" "$jobs_response_body"
}

check_statefulset_pvcs() {
	local step_name="$1"
	local statefulset_pattern="$2"
	local pvc_names=""

	echo "  🔍 StatefulSet에 의해 생성된 PVC 확인 중..." >&2
	local pvcs_response
	pvcs_response=$(api_get_with_status "/multi-cluster/persistentvolumeclaims" "$step_name")
	parse_api_response "$pvcs_response"
	local pvcs_http_code="$API_PARSE_HTTP_CODE"
	local pvcs_response_body="$API_PARSE_RESPONSE_BODY"
	local pvcs_success_field
	pvcs_success_field=$(echo "$pvcs_response_body" | jq -r '.success // empty' 2>/dev/null)

	local check_success=false

	if [[ "$pvcs_success_field" == "true" ]]; then
		echo "  📥 PVCs GET 성공 -> PVC 목록 확인 완료" >&2

		local statefulset_pvcs
		statefulset_pvcs=$(echo "$pvcs_response_body" | jq -r '.data[] | select(.name | contains("'$statefulset_pattern'")) | .name' 2>/dev/null)

		if [[ -n "$statefulset_pvcs" ]]; then
			local pvc_count
			pvc_count=$(echo "$statefulset_pvcs" | wc -l)
			echo "    📦 StatefulSet에 의해 생성된 PVC 수: $pvc_count" >&2

			pvc_names=$(echo "$statefulset_pvcs" | tr '\n' ',' | sed 's/,$//')

			local bound_count=0 total_count=0 pvc_name
			echo "    📦 PVC 목록:" >&2
			while IFS= read -r pvc_name; do
				if [[ -n "$pvc_name" ]]; then
					((total_count++))
					local pvc_status pvc_volume_name pvc_capacity
					pvc_status=$(echo "$pvcs_response_body" | jq -r '.data[] | select(.name=="'$pvc_name'") | .status' 2>/dev/null)
					pvc_volume_name=$(echo "$pvcs_response_body" | jq -r '.data[] | select(.name=="'$pvc_name'") | .volumeName // "N/A"' 2>/dev/null)
					pvc_capacity=$(echo "$pvcs_response_body" | jq -r '.data[] | select(.name=="'$pvc_name'") | .capacity.storage // "N/A"' 2>/dev/null)

					case "$pvc_status" in
						"Bound")
							echo "      🟢 $pvc_name (Status: $pvc_status, Volume: $pvc_volume_name, Capacity: $pvc_capacity)" >&2
							((bound_count++))
							;;
						"Pending")
							echo "      🟡 $pvc_name (Status: $pvc_status, Volume: $pvc_volume_name, Capacity: $pvc_capacity)" >&2
							;;
						"Failed")
							echo "      🔴 $pvc_name (Status: $pvc_status, Volume: $pvc_volume_name, Capacity: $pvc_capacity)" >&2
							;;
						*)
							echo "      ⚪ $pvc_name (Status: $pvc_status, Volume: $pvc_volume_name, Capacity: $pvc_capacity)" >&2
							;;
					esac
				fi
			done <<< "$statefulset_pvcs"

			echo "    📊 PVC 상태 검증: Bound $bound_count/$total_count" >&2
			if [[ "$bound_count" -eq "$total_count" && "$total_count" -gt 0 ]]; then
				echo "      ✅ PVC 상태 검증 성공: 모두 Bound 상태" >&2
				check_success=true
			else
				echo "      PVC 상태 검증 실패: 일부가 Bound 상태가 아님" >&2
				check_success=false
			fi
		else
			echo "    ⚠️  StatefulSet에 의해 생성된 PVC를 찾을 수 없습니다."
			check_success=false
		fi
	else
		echo "  PVCs GET 실패: HTTP $pvcs_http_code"
		check_success=false
	fi

	printf "%s|%s|%s|%s" "$check_success" "$pvcs_http_code" "$pvcs_response_body" "$pvc_names"
}
