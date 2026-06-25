#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 6: 서비스 메시 구성 및 연결 확인 (Create)
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

S6_TEMPLATE_DIR="${S6_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s6}"
TEMPLATE_DIR="$S6_TEMPLATE_DIR"

S6_DEPLOY_WAIT_SEC="${S6_DEPLOY_WAIT_SEC:-5}"
S6_POD_WAIT_SEC="${S6_POD_WAIT_SEC:-10}"
S6_GATEWAY_WAIT_SEC="${S6_GATEWAY_WAIT_SEC:-10}"
S6_NS_ISTIO_WAIT_SEC="${S6_NS_ISTIO_WAIT_SEC:-5}"

# -----------------------------------------------------------------------------
# Istio injection body (create/delete 대칭)
# -----------------------------------------------------------------------------

_s6_build_istio_body() {
	local enabled="${1:-true}"
	local template_file="$S6_TEMPLATE_DIR/istio.json"
	if [[ ! -f "$template_file" ]]; then
		echo "  ⚠️ Istio 템플릿 파일을 찾을 수 없습니다: $template_file" >&2
		return 1
	fi
	local body_raw body
	body_raw=$(ISTIO_ENABLED="$enabled" envsubst < "$template_file")
	body="$body_raw"
	if command -v jq >/dev/null 2>&1 && echo "$body_raw" | jq -e . >/dev/null 2>&1; then
		body=$(echo "$body_raw" | jq '.istio = ((.istio|tostring|ascii_downcase) == "true")')
	fi
	printf '%s' "$body"
}

enable_namespace_istio_injection() {
	local step_name="${1:-Namespace Istio 활성화}"
	local body
	body=$(_s6_build_istio_body "true") || return 1
	if call_api_post_with_parsing "/namespaces/$NAMESPACE/istio-injected" "$body" "$step_name"; then
		return 0
	fi
	return 1
}

# -----------------------------------------------------------------------------
# Istio 리소스 상세 출력
# -----------------------------------------------------------------------------

s6_print_configmap_index_html_from_body() {
	local body="$1"
	if ! command -v jq >/dev/null 2>&1 || ! echo "$body" | jq -e . >/dev/null 2>&1; then
		echo "$body"
		return 0
	fi
	local cm_name index_html
	cm_name=$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // .metadata.name // .data.name // "-"' 2>/dev/null)
	index_html=$(echo "$body" | jq -r '.data.data.data["index.html"] // .data.data["index.html"] // .data.data.binaryData["index.html"] // "-"' 2>/dev/null)
	echo ""
	echo "   ✔ ConfigMap 출력"
	echo "     >> ConfigMap Name: \"$cm_name\""
	echo "     >> Index.html Content: $index_html"
	echo ""
}

s6_print_destinationrule_detail_from_body() {
	local dr_body="$1"
	if ! command -v jq >/dev/null 2>&1 || ! echo "$dr_body" | jq -e . >/dev/null 2>&1; then
		echo "$dr_body"
		return 0
	fi
	local name ns host subsets
	name=$(echo "$dr_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .metadata.name // "-"' 2>/dev/null)
	ns=$(echo "$dr_body" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // .metadata.namespace // "-"' 2>/dev/null)
	host=$(echo "$dr_body" | jq -r '.data.data.spec.host // .data.spec.host // .spec.host // "-"' 2>/dev/null)
	subsets=$(echo "$dr_body" | jq -r '(.data.data.spec.subsets // .data.spec.subsets // .spec.subsets // []) | map(.name // .labels.version // "-") | join(", ")' 2>/dev/null)
	echo ""
	echo "  📄 DestinationRule #1"
	echo "   ...  Name                : \"$name\""
	echo "   ...  Namespace           : \"$ns\""
	echo "   ...  Host                : \"$host\""
	echo "   ...  Subsets             : \"$subsets\""
	if [[ -n "$VIRTUAL_SERVICE_NAME" ]]; then
		echo "   ...  Applied VirtualServices : \"$VIRTUAL_SERVICE_NAME\""
	fi
	echo "    +++++++++++++++++++++++++++++++++++++++++++++++++++"
	echo ""
}

s6_print_virtualservice_detail_from_bodies() {
	local vs_body="$1"
	if ! command -v jq >/dev/null 2>&1 || ! echo "$vs_body" | jq -e . >/dev/null 2>&1; then
		echo "$vs_body"
		return 0
	fi
	local name ns gateway hosts routes
	local route1_host route1_subset route1_weight route2_host route2_subset route2_weight unique_count
	name=$(echo "$vs_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .metadata.name // "-"' 2>/dev/null)
	ns=$(echo "$vs_body" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // .metadata.namespace // "-"' 2>/dev/null)
	gateway=$(echo "$vs_body" | jq -r '.data.data.spec.gateways[0] // .data.spec.gateways[0] // .spec.gateways[0] // "-"' 2>/dev/null)
	hosts=$(echo "$vs_body" | jq -r '.data.data.spec.hosts // .data.spec.hosts // .spec.hosts // [] | join(", ")' 2>/dev/null)
	routes=$(echo "$vs_body" | jq -c '.data.data.spec.http[0].route // .data.spec.http[0].route // .spec.http[0].route // []')
	route1_host=$(echo "$routes" | jq -r '.[0].destination.host // "-"')
	route1_subset=$(echo "$routes" | jq -r '.[0].destination.subset // "-"')
	route1_weight=$(echo "$routes" | jq -r '.[0].weight // "-"')
	route2_host=$(echo "$routes" | jq -r '.[1].destination.host // "-"')
	route2_subset=$(echo "$routes" | jq -r '.[1].destination.subset // "-"')
	route2_weight=$(echo "$routes" | jq -r '.[1].weight // "-"')
	unique_count=$(echo "$routes" | jq -r '[.[].destination.host] | unique | length' 2>/dev/null)
	echo "  📄 VirtualService #1"
	echo "   ...  Name                : \"$name\""
	echo "   ...  Namespace           : \"$ns\""
	echo "   ...  Gateway             : \"$gateway\""
	echo "   ...  Hosts               : \"$hosts\""
	echo "   ...  Route #1            : host=\"$route1_host\", subset=\"$route1_subset\", weight=$route1_weight"
	echo "   ...  Route #2            : host=\"$route2_host\", subset=\"$route2_subset\", weight=$route2_weight"
	echo "   ...  Connected SVC Count : \"$unique_count\""
	echo ""
}

s6_print_gateway_detail_from_bodies() {
	local gw_body="$1"
	if ! command -v jq >/dev/null 2>&1 || ! echo "$gw_body" | jq -e . >/dev/null 2>&1; then
		echo "$gw_body"
		return 0
	fi
	local name ns portnum selector kind hosts_join protocol
	name=$(echo "$gw_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .metadata.name // "-"' 2>/dev/null)
	ns=$(echo "$gw_body" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // .metadata.namespace // "-"' 2>/dev/null)
	portnum=$(echo "$gw_body" | jq -r '.data.data.spec.servers[0].port.number // .data.spec.servers[0].port.number // .spec.servers[0].port.number // "-"' 2>/dev/null)
	selector=$(echo "$gw_body" | jq -r '(.data.data.spec.selector // .data.spec.selector // .spec.selector // {}) | to_entries | map("\(.key)=\(.value)") | join(",") // "-"' 2>/dev/null)
	kind=$(echo "$gw_body" | jq -r '.data.data.kind // .data.kind // .kind // "Gateway"' 2>/dev/null)
	hosts_join=$(echo "$gw_body" | jq -r '.data.data.spec.servers[0].hosts // .data.spec.servers[0].hosts // .spec.servers[0].hosts // [] | join(", ")' 2>/dev/null)
	protocol=$(echo "$gw_body" | jq -r '.data.data.spec.servers[0].port.protocol // .data.spec.servers[0].port.protocol // .spec.servers[0].port.protocol // "-"' 2>/dev/null)
	echo ""
	echo "  📄 Gateway #1"
	echo "   ...  Name       : \"$name\""
	echo "   ...  Kind       : \"$kind\""
	echo "   ...  Namespace  : \"$ns\""
	echo "   ...  Hosts      : \"$hosts_join\""
	echo "   ...  Port       : $protocol : $portnum"
	echo "   ...  Selector   : \"$selector\""
	echo ""
}

# -----------------------------------------------------------------------------
# 시나리오 6 공통 헬퍼 (scenario_4 패턴)
# -----------------------------------------------------------------------------

s6_record_step_result() {
	if declare -f _vl_log_orig_record_step_result >/dev/null 2>&1; then
		_vl_log_orig_record_step_result "$@"
	else
		record_step_result "$@"
	fi
	local step_name="$1" success="$2"
	if [[ "$success" == "true" ]]; then
		vl_log_step_pass "$step_name"
	elif [[ "$success" == "false" ]]; then
		vl_log_step_fail "$step_name" "${4:-}" "${5:-}"
	fi
}

_s6_ts() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

_s6_http_ok() {
	[[ "$1" =~ ^(200|201|202)$ ]]
}

_s6_response_ok() {
	_s6_http_ok "$1" && api_response_body_success "$2"
}

_s6_api_get() {
	local endpoint="$1" label="$2"
	local resp
	resp=$(api_get_with_status "$endpoint" "$label")
	parse_api_response "$resp"
	S6_GET_HTTP="$API_PARSE_HTTP_CODE"
	S6_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

_s6_finalize_step() {
	local step_name="$1" ok="$2" http_code="$3" err_msg="$4"
	local ts
	ts=$(_s6_ts)
	if [[ "$ok" == true ]]; then
		s6_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
		return 0
	fi
	record_failure "$step_name" "$http_code" "$err_msg"
	s6_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$err_msg" "$ts"
	return 1
}

_s6_do_post() {
	local step_name="$1" endpoint="$2" payload="$3"
	local resource_type="${4:-}" resource_name="${5:-}"
	((step_count++))
	vl_log_step_begin "$step_name"
	local ts
	ts=$(_s6_ts)
	if call_api_post_with_parsing "$endpoint" "$payload" "$step_name" "$resource_type" "$resource_name"; then
		s6_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$ts"
		return 0
	fi
	record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	s6_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
	return 1
}

_s6_do_post_template() {
	local step_name="$1" endpoint="$2" template_file="$3"
	local resource_type="$4" resource_name="$5"
	local payload
	payload=$(envsubst < "$template_file")
	_s6_do_post "$step_name" "$endpoint" "$payload" "$resource_type" "$resource_name"
}

_s6_do_get_verify() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	local failure_msg="${4:-GET 실패}" pre_wait="${5:-0}"
	((step_count++))
	vl_log_step_begin "$step_name"
	[[ "$pre_wait" -gt 0 ]] && sleep "$pre_wait"
	S6_VERIFY_ERR=""
	_s6_api_get "$endpoint" "$step_name"
	if _s6_response_ok "$S6_GET_HTTP" "$S6_GET_BODY" && "$verify_fn" "$S6_GET_BODY"; then
		_s6_finalize_step "$step_name" true "$S6_GET_HTTP" ""
		return 0
	fi
	local err="${S6_VERIFY_ERR:-$failure_msg}"
	if ! _s6_response_ok "$S6_GET_HTTP" "$S6_GET_BODY"; then
		err=$(echo "$S6_GET_BODY" | head -c 300)
	fi
	_s6_finalize_step "$step_name" false "$S6_GET_HTTP" "$err"
	return 1
}

_s6_do_get_verify_wait() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	local wait_secs="${4:-10}" wait_msg="${5:-Pod running을 위해 10초 대기...}"
	local failure_msg="${6:-GET 실패}"
	((step_count++))
	vl_log_step_open_wait "$step_name" "$wait_msg" "$wait_secs"
	S6_VERIFY_ERR=""
	_s6_api_get "$endpoint" "$step_name"
	if _s6_response_ok "$S6_GET_HTTP" "$S6_GET_BODY" && "$verify_fn" "$S6_GET_BODY"; then
		_s6_finalize_step "$step_name" true "$S6_GET_HTTP" ""
		return 0
	fi
	local err="${S6_VERIFY_ERR:-$failure_msg}"
	if ! _s6_response_ok "$S6_GET_HTTP" "$S6_GET_BODY"; then
		err=$(echo "$S6_GET_BODY" | head -c 300)
	fi
	_s6_finalize_step "$step_name" false "$S6_GET_HTTP" "$err"
	return 1
}

_s6_finish_stage() {
	local -n _ok_ref="$1"
	echo ""
	if [[ "$_ok_ref" == true ]]; then
		vl_log_phase_pass
	else
		((failure_count++))
		vl_log_phase_fail
	fi
	vl_log_phase_sep
}

_s6_build_virtualservice_body() {
	local body_raw body
	body_raw=$(VIRTUAL_SERVICE_NAME="$VIRTUAL_SERVICE_NAME" GATEWAY_NAME="$GATEWAY_NAME" \
		SERVICE_NAME="$SERVICE_NAME" WEIGHT_1="$WEIGHT_1" WEIGHT_2="$WEIGHT_2" \
		envsubst < "$TEMPLATE_DIR/virtualservice.json")
	body="$body_raw"
	if command -v jq >/dev/null 2>&1 && echo "$body_raw" | jq -e . >/dev/null 2>&1; then
		body=$(echo "$body_raw" | jq '.value.spec.http[0].route[0].weight |= (.|tostring|tonumber) | .value.spec.http[0].route[1].weight |= (.|tostring|tonumber)')
	fi
	printf '%s' "$body"
}

_s6_verify_namespace_istio() {
	local body="$1"
	local ns_name istio_injection istio_injection_lc
	ns_name=$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // .data.name // "-"' 2>/dev/null)
	istio_injection=$(echo "$body" | jq -r '.data.data.metadata.labels["istio-injection"] // .data.metadata.labels["istio-injection"] // "-"' 2>/dev/null)
	istio_injection_lc=$(echo "$istio_injection" | tr '[:upper:]' '[:lower:]')
	if [[ "$istio_injection_lc" == "enabled" ]]; then
		echo "   ✔ Namespace Istio 활성화 완료"
		echo "    >> Namespace:  \"${ns_name:-\"-\"}\""
		echo "    >> Istio Injection:  \"${istio_injection:-\"-\"}\""
		return 0
	fi
	echo "   ✔ Namespace Istio 활성화 실패"
	echo "    >> Namespace:  \"${ns_name:-\"-\"}\""
	echo "    >> Istio Injection:  \"${istio_injection:-\"-\"}\""
	S6_VERIFY_ERR="Istio injection not enabled: ${istio_injection:-unknown}"
	return 1
}

_s6_verify_configmap() {
	s6_print_configmap_index_html_from_body "$1"
}

_s6_verify_deployment_v1() {
	print_deployment_details_from_body "$1" "1"
}

_s6_verify_deployment_v2() {
	print_deployment_details_from_body "$1" "2"
}

_s6_verify_service() {
	print_service_details_from_body "$1" "1"
}

_s6_verify_virtualservice() {
	echo ""
	s6_print_virtualservice_detail_from_bodies "$1"
}

_s6_verify_gateway() {
	s6_print_gateway_detail_from_bodies "$1"
}

_s6_verify_destinationrule() {
	s6_print_destinationrule_detail_from_body "$1"
}

_s6_verify_service_mesh_pods() {
	local pods_body="$1"
	local matched_list matched_count=0 all_running=true pod
	matched_list=$(echo "$pods_body" | jq -c '.data.items // .data.data.items // [] | map(select(.metadata.labels.app=="service-mesh" and (.metadata.labels.version=="v1" or .metadata.labels.version=="v2")))' 2>/dev/null)
	while IFS= read -r pod; do
		[[ -z "$pod" ]] && continue
		local pod_name ns phase pod_ip host_ip node_name c cname cimg cstatus crestart
		pod_name=$(echo "$pod" | jq -r '.metadata.name')
		ns=$(echo "$pod" | jq -r '.metadata.namespace')
		phase=$(echo "$pod" | jq -r '.status.phase')
		pod_ip=$(echo "$pod" | jq -r '.status.podIP // "-"')
		host_ip=$(echo "$pod" | jq -r '.status.hostIP // "-"')
		node_name=$(echo "$pod" | jq -r '.spec.nodeName // "-"')
		echo "    ✔ Matched Pod: \"$pod_name\""
		echo "     - Namespace : \"$ns\""
		echo "     - Phase     : \"$phase\""
		echo "     - Pod IP    : \"$pod_ip\""
		echo "     - Host IP   : \"$host_ip\""
		echo "     - Node      : \"$node_name\""
		echo ""
		echo "$pod" | jq -c '.spec.containers[]' | while IFS= read -r c; do
			cname=$(echo "$c" | jq -r '.name')
			cimg=$(echo "$c" | jq -r '.image')
			cstatus=$(echo "$pod" | jq -r --arg n "$cname" '.status.containerStatuses[]? | select(.name==$n) | .ready')
			crestart=$(echo "$pod" | jq -r --arg n "$cname" '.status.containerStatuses[]? | select(.name==$n) | .restartCount')
			echo "     - Container: $cname"
			echo "        - Image  : $cimg"
			echo "        - Ready  : \"${cstatus:-"-"}\""
			echo "        - Restart: \"${crestart:-"-"}\""
			echo ""
		done
		if [[ "$(echo "$phase" | tr '[:upper:]' '[:lower:]')" != "running" ]]; then
			all_running=false
		fi
		matched_count=$((matched_count + 1))
	done < <(echo "$matched_list" | jq -c '.[]')
	if [[ "$all_running" == true && $matched_count -gt 0 ]]; then
		return 0
	fi
	S6_VERIFY_ERR="service-mesh Pod 미발견 또는 Running 아님 (matched=$matched_count)"
	return 1
}

_s6_run_configmap_version() {
	local version="$1" config_name="$2" template="$3" resource_label="$4"
	local post_step="$5" get_step="$6"
	local -n _stage_ok="$7"
	local post_ok=false get_ok=false

	if _s6_do_post_template "$post_step" "/namespaces/$NAMESPACE/configmaps" "$template" "$resource_label" "$config_name"; then
		post_ok=true
	fi
	echo ""
	if [[ "$post_ok" == true ]]; then
		if _s6_do_get_verify "$get_step" "/namespaces/$NAMESPACE/configmaps/$config_name" "_s6_verify_configmap" "ConfigMap(${version}) 확인 실패"; then
			get_ok=true
		fi
	fi
	echo ""
	[[ "$post_ok" == true && "$get_ok" == true ]] || _stage_ok=false
}

_s6_run_deployment_version() {
	local version="$1" dep_name="$2" config_name="$3" template="$4" dep_label="$5"
	local post_step="$6" get_step="$7" verify_fn="$8"
	local -n _stage_ok="$9"
	local post_ok=false get_ok=false

	local body_d
	if [[ "$version" == "v1" ]]; then
		body_d=$(DEPLOYMENT_1_NAME="$dep_name" CONFIG_1_NAME="$config_name" \
			CONTAINER_NAME="$CONTAINER_NAME" IMAGE_A="$IMAGE_A" NAMESPACE="$NAMESPACE" \
			WORKER_NODE_NAME="$WORKER_NODE_NAME" envsubst < "$template")
	else
		body_d=$(DEPLOYMENT_2_NAME="$dep_name" CONFIG_2_NAME="$config_name" \
			CONTAINER_NAME="$CONTAINER_NAME" IMAGE_A="$IMAGE_A" NAMESPACE="$NAMESPACE" \
			WORKER_NODE_NAME="$WORKER_NODE_NAME" envsubst < "$template")
	fi
	if _s6_do_post "$post_step" "/namespaces/$NAMESPACE/deployments" "$body_d" "$dep_label" "$dep_name"; then
		post_ok=true
	fi
	echo ""
	if [[ "$post_ok" == true ]]; then
		if _s6_do_get_verify "$get_step" "/namespaces/$NAMESPACE/deployments/$dep_name" "$verify_fn" \
			"Deployment(${version}) 확인 실패" "$S6_DEPLOY_WAIT_SEC"; then
			get_ok=true
		fi
	fi
	echo ""
	[[ "$post_ok" == true && "$get_ok" == true ]] || _stage_ok=false
}

# =============================================================================
# 시나리오 6: 서비스 메시 구성 및 연결 확인
# =============================================================================

scenario_6_service_mesh_create() {
	local scenario_name="6. 서비스 메시 구성 및 연결 확인 "
	start_scenario_common "$scenario_name" "scenario_6_create" "create"
	start_create_scenario_resources "$scenario_name" "bqa-s6"

	viola_tc_report_begin scenario_6 || return $?

	export WORKER_NODE_NAME="${WorkerNodeName:-$WORKER_NODE_NAME}"

	export ISTIO_ENABLED="true"
	export CONFIG_1_NAME="$resource_prefix-config-v1"
	export CONFIG_2_NAME="$resource_prefix-config-v2"
	export DEPLOYMENT_1_NAME="$resource_prefix-deploy-v1"
	export DEPLOYMENT_2_NAME="$resource_prefix-deploy-v2"
	export SERVICE_NAME="$resource_prefix-svc"
	export GATEWAY_NAME="$resource_prefix-gw"
	export VIRTUAL_SERVICE_NAME="$resource_prefix-vs"
	export DESTINATION_RULE_NAME="$resource_prefix-dr"
	export WEIGHT_1=50
	export WEIGHT_2=50

	local stage1_ok=false stage2_ok=false stage3_ok=false stage4_ok=false
	local stage5_ok=false stage6_ok=false stage7_ok=false
	local istio_post=false istio_get=false
	local svc_post=false svc_get=false
	local vs_post=false vs_get=false
	local gw_post=false gw_get=false
	local dr_post=false dr_get=false
	local pods_ok=false

	# -------------------------------------------------------------------------
	# 1단계: 네임스페이스 Istio 활성화
	# -------------------------------------------------------------------------
	vl_log_phase_header "1.(INT-VLA-082) service-mesh pre-setting 1 - namespace에 istio 비활성화 > 활성화로 변경"
	echo ""

	local istio_body
	istio_body=$(_s6_build_istio_body "true") || stage1_ok=false
	if [[ -n "$istio_body" ]]; then
		if _s6_do_post "1-1. [AT-VLA-S06-001] Namespace Istio 활성화 (post)" \
			"/namespaces/$NAMESPACE/istio-injected" "$istio_body"; then
			istio_post=true
		fi
	fi
	echo ""

	if [[ "$istio_post" == true ]]; then
		if _s6_do_get_verify "1-2. [AT-VLA-S06-002] Namespace Istio 상태 확인 (get)" \
			"/namespaces/$NAMESPACE" "_s6_verify_namespace_istio" \
			"Namespace Istio 상태 확인 실패" "$S6_NS_ISTIO_WAIT_SEC"; then
			istio_get=true
		fi
	fi
	echo ""

	[[ "$istio_post" == true && "$istio_get" == true ]] && stage1_ok=true
	_s6_finish_stage stage1_ok

	# -------------------------------------------------------------------------
	# 2단계: 버전별 ConfigMap 생성 및 확인
	# -------------------------------------------------------------------------
	vl_log_phase_header "2.(INT-VLA-083) service-mesh pre-setting 2 - configmap 생성"
	echo ""
	stage2_ok=true

	_s6_run_configmap_version "v1" "$CONFIG_1_NAME" "$TEMPLATE_DIR/config1.json" "CONFIG_1_NAME" \
		"2-1. [AT-VLA-S06-003] ConfigMap(v1) 생성 (post)" \
		"2-2. [AT-VLA-S06-004] ConfigMap(v1) 확인 (get)" stage2_ok

	_s6_run_configmap_version "v2" "$CONFIG_2_NAME" "$TEMPLATE_DIR/config2.json" "CONFIG_2_NAME" \
		"2-3. [AT-VLA-S06-003] ConfigMap(v2) 생성 (post)" \
		"2-4. [AT-VLA-S06-004] ConfigMap(v2) 확인 (get)" stage2_ok

	_s6_finish_stage stage2_ok

	# -------------------------------------------------------------------------
	# 3단계: 버전별 Deployment 생성 및 확인
	# -------------------------------------------------------------------------
	vl_log_phase_header "3.(INT-VLA-084) servicemesh - deployment 생성"
	echo ""
	stage3_ok=true

	_s6_run_deployment_version "v1" "$DEPLOYMENT_1_NAME" "$CONFIG_1_NAME" "$TEMPLATE_DIR/deploy1.json" \
		"DEPLOYMENT_1_NAME" \
		"3-1. [AT-VLA-S06-005] Deployment(v1) 생성 (post)" \
		"3-2. [AT-VLA-S06-006] Deployment(v1) 확인 (get)" \
		"_s6_verify_deployment_v1" stage3_ok

	_s6_run_deployment_version "v2" "$DEPLOYMENT_2_NAME" "$CONFIG_2_NAME" "$TEMPLATE_DIR/deploy2.json" \
		"DEPLOYMENT_2_NAME" \
		"3-3. [AT-VLA-S06-005] Deployment(v2) 생성 (post)" \
		"3-4. [AT-VLA-S06-006] Deployment(v2) 확인 (get)" \
		"_s6_verify_deployment_v2" stage3_ok

	if [[ "$stage3_ok" == true ]]; then
		if _s6_do_get_verify_wait "3-5. [AT-VLA-S06-007] Deployment로부터 생성된 Pod 상세 확인 (get)" \
			"/namespaces/$NAMESPACE/pods" "_s6_verify_service_mesh_pods" \
			"$S6_POD_WAIT_SEC" "Pod running을 위해 ${S6_POD_WAIT_SEC}초 대기..." \
			"Deployment Pod 확인 실패"; then
			pods_ok=true
		else
			stage3_ok=false
		fi
		echo ""
	fi

	_s6_finish_stage stage3_ok

	# -------------------------------------------------------------------------
	# 4단계: Service 생성 및 확인
	# -------------------------------------------------------------------------
	vl_log_phase_header "4.(INT-VLA-085) servicemesh - service 생성"

	if _s6_do_post_template "4-1. [AT-VLA-S06-008] Service 생성 (post)" \
		"/namespaces/$NAMESPACE/services" "$TEMPLATE_DIR/service.json" "SERVICE_NAME" "$SERVICE_NAME"; then
		svc_post=true
	fi
	echo ""

	if [[ "$svc_post" == true ]]; then
		if _s6_do_get_verify "4-2. [AT-VLA-S06-009] Service 확인 (get)" \
			"/namespaces/$NAMESPACE/services/$SERVICE_NAME" "_s6_verify_service" "Service 확인 실패"; then
			svc_get=true
		fi
	fi
	echo ""

	[[ "$svc_post" == true && "$svc_get" == true ]] && stage4_ok=true
	_s6_finish_stage stage4_ok

	# -------------------------------------------------------------------------
	# 5단계: VirtualService 생성 및 확인 (TC 스펙 순서 — Gateway 선행 참조)
	# -------------------------------------------------------------------------
	vl_log_phase_header "5.(INT-VLA-087) servicemesh - virtualservice 생성"

	local vs_body
	vs_body=$(_s6_build_virtualservice_body)
	if _s6_do_post "5-1. [AT-VLA-S06-012] VirtualService 생성 (post)" \
		"/namespaces/$NAMESPACE/virtualservices" "$vs_body" "VIRTUAL_SERVICE_NAME" "$VIRTUAL_SERVICE_NAME"; then
		vs_post=true
	fi
	echo ""

	if [[ "$vs_post" == true ]]; then
		if _s6_do_get_verify "5-2. [AT-VLA-S06-013] VirtualService 상세 확인 (get)" \
			"/namespaces/$NAMESPACE/virtualservices/$VIRTUAL_SERVICE_NAME" "_s6_verify_virtualservice" \
			"VirtualService 확인 실패"; then
			vs_get=true
		fi
	fi
	echo ""

	[[ "$vs_post" == true && "$vs_get" == true ]] && stage5_ok=true
	_s6_finish_stage stage5_ok

	# -------------------------------------------------------------------------
	# 6단계: Gateway 생성 및 확인
	# -------------------------------------------------------------------------
	vl_log_phase_header "6.(INT-VLA-086) servicemesh - gateway 생성"

	if _s6_do_post_template "6-1. [AT-VLA-S06-010] Gateway 생성 (post)" \
		"/namespaces/$NAMESPACE/gateways" "$TEMPLATE_DIR/gateway.json" "GATEWAY_NAME" "$GATEWAY_NAME"; then
		gw_post=true
	fi
	echo ""

	if [[ "$gw_post" == true ]]; then
		vl_log_wait "Gateway 반영을 위해 ${S6_GATEWAY_WAIT_SEC}초 대기..."
		sleep "$S6_GATEWAY_WAIT_SEC"
		if _s6_do_get_verify "6-2. [AT-VLA-S06-011] Gateway 상세 확인 (get)" \
			"/namespaces/$NAMESPACE/gateways/$GATEWAY_NAME" "_s6_verify_gateway" "Gateway 확인 실패"; then
			gw_get=true
		fi
	fi
	echo ""

	[[ "$gw_post" == true && "$gw_get" == true ]] && stage6_ok=true
	_s6_finish_stage stage6_ok

	# -------------------------------------------------------------------------
	# 7단계: DestinationRule 생성 및 확인
	# -------------------------------------------------------------------------
	vl_log_phase_header "7.(INT-VLA-088) servicemesh - 트래픽 정책 생성"

	if _s6_do_post_template "7-1. [AT-VLA-S06-014] Destination Rule 생성 (post)" \
		"/namespaces/$NAMESPACE/destinationrules" "$TEMPLATE_DIR/destinationrules.json" \
		"DESTINATION_RULE_NAME" "$DESTINATION_RULE_NAME"; then
		dr_post=true
	fi
	echo ""

	if [[ "$dr_post" == true ]]; then
		if _s6_do_get_verify "7-2. [AT-VLA-S06-015] DestinationRule 목록 확인 (get)" \
			"/namespaces/$NAMESPACE/destinationrules/$DESTINATION_RULE_NAME" "_s6_verify_destinationrule" \
			"DestinationRule 확인 실패"; then
			dr_get=true
		fi
	fi
	echo ""

	[[ "$dr_post" == true && "$dr_get" == true ]] && stage7_ok=true
	_s6_finish_stage stage7_ok

	# -------------------------------------------------------------------------
	# 시나리오 종료 및 요약
	# -------------------------------------------------------------------------
	local total_stages=7 success_stages=0
	[[ "$stage1_ok" == true ]] && ((success_stages++))
	[[ "$stage2_ok" == true ]] && ((success_stages++))
	[[ "$stage3_ok" == true ]] && ((success_stages++))
	[[ "$stage4_ok" == true ]] && ((success_stages++))
	[[ "$stage5_ok" == true ]] && ((success_stages++))
	[[ "$stage6_ok" == true ]] && ((success_stages++))
	[[ "$stage7_ok" == true ]] && ((success_stages++))
	local failure_stages=$((total_stages - success_stages))
	local scenario_duration
	scenario_duration=$(end_scenario_timer "$scenario_name")

	echo ""
	ui_divider thin "${VL_LOG_PHASE_DIVIDER_WIDTH:-100}"
	echo "✅ 생성된 리소스들:"
	echo "  - ConfigMap(v1): $CONFIG_1_NAME"
	echo "  - ConfigMap(v2): $CONFIG_2_NAME"
	echo "  - Deployment(v1): $DEPLOYMENT_1_NAME"
	echo "  - Deployment(v2): $DEPLOYMENT_2_NAME"
	echo "  - Service: $SERVICE_NAME"
	echo "  - Gateway: $GATEWAY_NAME"
	echo "  - VirtualService: $VIRTUAL_SERVICE_NAME"
	echo "  - DestinationRule: $DESTINATION_RULE_NAME"

	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$success_stages" "$failure_stages"

	local _success=0
	[[ $failure_stages -eq 0 ]] && _success=1

	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}
