#!/bin/bash
# Viola create 시나리오 — GET 응답 본문에서 Deployment/Service/Pod 등 상세 필드 출력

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
