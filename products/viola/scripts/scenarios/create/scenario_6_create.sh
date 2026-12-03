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
# Step 기록 · API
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
_s6_jq() { echo "$1" | jq -r "$2" 2>/dev/null; }
_s6_jqc() { echo "$1" | jq -c "$2" 2>/dev/null; }

_s6_api_get() {
	local endpoint="$1" label="$2"
	local resp saved_quiet="${VL_API_PRINT_QUIET:-}"
	VL_API_PRINT_QUIET=1
	resp=$(api_get_with_status "$endpoint" "$label")
	parse_api_response "$resp"
	if [[ -n "$saved_quiet" ]]; then
		VL_API_PRINT_QUIET="$saved_quiet"
	else
		unset VL_API_PRINT_QUIET
	fi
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
	((failure_count++))
	record_failure "$step_name" "$http_code" "$err_msg"
	s6_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$err_msg" "$ts"
	return 1
}

_s6_eval_get_verify() {
	local step_name="$1" verify_fn="$2" failure_msg="${3:-GET 실패}"
	S6_VERIFY_ERR=""
	if [[ "$S6_GET_HTTP" =~ ^(200|201|202)$ ]] && api_response_body_success "$S6_GET_BODY" && "$verify_fn" "$S6_GET_BODY"; then
		_s6_finalize_step "$step_name" true "$S6_GET_HTTP" ""
		return 0
	fi
	local err="${S6_VERIFY_ERR:-$failure_msg}"
	if [[ ! "$S6_GET_HTTP" =~ ^(200|201|202)$ ]] || ! api_response_body_success "$S6_GET_BODY"; then
		err=$(printf '%s' "$S6_GET_BODY" | head -c 300)
	fi
	_s6_finalize_step "$step_name" false "$S6_GET_HTTP" "$err"
}

_s6_do_post() {
	local step_name="$1" endpoint="$2" payload="$3"
	local resource_type="${4:-}" resource_name="${5:-}"
	((step_count++))
	vl_log_step_begin "$step_name"
	if call_api_post_with_parsing "$endpoint" "$payload" "$step_name" "$resource_type" "$resource_name"; then
		_s6_finalize_step "$step_name" true "$LAST_HTTP_CODE" ""
		return 0
	fi
	_s6_finalize_step "$step_name" false "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
}

_s6_do_post_template() {
	local step_name="$1" endpoint="$2" template_file="$3"
	local resource_type="$4" resource_name="$5" payload
	payload=$(envsubst < "$template_file")
	_s6_do_post "$step_name" "$endpoint" "$payload" "$resource_type" "$resource_name"
}

_s6_do_get_verify() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	local failure_msg="${4:-GET 실패}" pre_wait="${5:-0}"
	((step_count++))
	vl_log_step_begin "$step_name"
	[[ "$pre_wait" -gt 0 ]] && sleep "$pre_wait"
	_s6_api_get "$endpoint" "$step_name"
	_s6_eval_get_verify "$step_name" "$verify_fn" "$failure_msg"
}

_s6_do_get_verify_wait() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	local wait_secs="${4:-0}" wait_msg="${5:-}" failure_msg="${6:-GET 실패}"
	((step_count++))
	vl_log_step_open_wait "$step_name" "$wait_msg" "$wait_secs"
	_s6_api_get "$endpoint" "$step_name"
	_s6_eval_get_verify "$step_name" "$verify_fn" "$failure_msg"
}

_s6_finish_stage() {
	local -n _ok_ref="$1"
	if [[ "$_ok_ref" == true ]]; then
		vl_log_phase_pass
	else
		vl_log_phase_fail
	fi
	vl_log_phase_sep
}

# -----------------------------------------------------------------------------
# Body builders
# -----------------------------------------------------------------------------

_s6_build_istio_body() {
	local enabled="${1:-true}"
	local template_file="$S6_TEMPLATE_DIR/istio.json" body_raw body
	if [[ ! -f "$template_file" ]]; then
		echo "  ⚠️ Istio 템플릿 파일을 찾을 수 없습니다: $template_file" >&2
		return 1
	fi
	body_raw=$(ISTIO_ENABLED="$enabled" envsubst < "$template_file")
	body="$body_raw"
	if command -v jq >/dev/null 2>&1 && echo "$body_raw" | jq -e . >/dev/null 2>&1; then
		body=$(echo "$body_raw" | jq '.istio = ((.istio|tostring|ascii_downcase) == "true")')
	fi
	printf '%s' "$body"
}

_s6_build_virtualservice_body() {
	local body_raw body
	body_raw=$(VIRTUAL_SERVICE_NAME="$VIRTUAL_SERVICE_NAME" GATEWAY_NAME="$GATEWAY_NAME" \
		SERVICE_NAME="$SERVICE_NAME" WEIGHT_1="$WEIGHT_1" WEIGHT_2="$WEIGHT_2" \
		envsubst < "$TEMPLATE_DIR/virtualservice.json")
	body="$body_raw"
	if command -v jq >/dev/null 2>&1 && echo "$body_raw" | jq -e . >/dev/null 2>&1; then
		body=$(echo "$body_raw" | jq '
			.value.spec.http[0].route[0].weight |= (.|tostring|tonumber)
			| .value.spec.http[0].route[1].weight |= (.|tostring|tonumber)')
	fi
	printf '%s' "$body"
}

# -----------------------------------------------------------------------------
# GET 출력 · 검증
# -----------------------------------------------------------------------------

_s6_empty_dash() {
	local v="$1"
	if [[ -n "$v" && "$v" != "null" ]]; then
		printf '%s' "$v"
	else
		printf '-'
	fi
}

_s6_print_get_kv() {
	echo "  📄 GET 결과"
	while (( $# >= 2 )); do
		viola_api_kv_line "$1" "$(_s6_empty_dash "$2")"
		shift 2
	done
	echo ""
}

_s6_table_row() {
	local fmt="" w v
	local -a vals=()
	while (( $# >= 2 )); do
		w="$1"; v="$2"; shift 2
		fmt+='%-*s '
		vals+=("$w" "$v")
	done
	printf "     ${fmt% }\n" "${vals[@]}"
}

_s6_verify_namespace_istio() {
	local body="$1" ns_name istio_injection istio_injection_lc
	ns_name=$(_s6_jq "$body" '.data.data.metadata.name // .data.metadata.name // .data.name // empty')
	[[ -z "$ns_name" || "$ns_name" == "null" ]] && ns_name="${NAMESPACE:-}"
	istio_injection=$(_s6_jq "$body" '.data.data.metadata.labels["istio-injection"] // .data.metadata.labels["istio-injection"] // empty')
	istio_injection_lc=$(echo "$istio_injection" | tr '[:upper:]' '[:lower:]')
	_s6_print_get_kv "namespace" "$ns_name" "istioInjection" "$istio_injection"
	[[ "$istio_injection_lc" == "enabled" ]] && return 0
	S6_VERIFY_ERR="Istio injection not enabled: ${istio_injection:-unknown}"
	return 1
}

_s6_verify_configmap() {
	local body="$1" cm_name index_html
	cm_name=$(_s6_jq "$body" '.data.data.metadata.name // .data.metadata.name // .metadata.name // .data.name // empty')
	index_html=$(_s6_jq "$body" '.data.data.data["index.html"] // .data.data["index.html"] // .data.data.binaryData["index.html"] // empty')
	_s6_print_get_kv "name" "$cm_name" "index.html" "$index_html"
	return 0
}

_s6_verify_deployment() {
	local body="$1" name selector
	name=$(_s6_jq "$body" '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty')
	selector=$(_s6_jqc "$body" '.data.data.spec.selector // .data.spec.selector // .result.data.spec.selector // empty')
	_s6_print_get_kv "name" "$name" "selector" "$selector"
	[[ -n "$name" && "$name" != "-" && -n "$selector" && "$selector" != "{}" && "$selector" != "null" ]]
}

_s6_print_service_mesh_pod_section() {
	local pod_json="$1" version="$2"
	local pod_name pod_ip phase c cname cimg cready crestart
	pod_name=$(_s6_jq "$pod_json" '.metadata.name // "-"')
	pod_ip=$(_s6_jq "$pod_json" '.status.podIP // "-"')
	phase=$(_s6_jq "$pod_json" '.status.phase // "Unknown"')
	echo "     ▪ Pod(${version})"
	viola_api_kv_line "name" "$pod_name"
	viola_api_kv_line "podIP" "$pod_ip"
	viola_api_kv_line "status" "$phase"
	echo ""
	_s6_table_row 20 "Container" 55 "Image" 7 "Ready" 7 "Restart"
	_s6_table_row 20 "--------------------" 55 "-------------------------------------------------------" 7 "-------" 7 "-------"
	while IFS= read -r c; do
		[[ -z "$c" ]] && continue
		cname=$(_s6_jq "$c" '.name // "-"')
		cimg=$(_s6_jq "$c" '.image // "-"')
		cready=$(echo "$pod_json" | jq -r --arg n "$cname" '.status.containerStatuses[]? | select(.name==$n) | .ready // "-"' 2>/dev/null)
		crestart=$(echo "$pod_json" | jq -r --arg n "$cname" '.status.containerStatuses[]? | select(.name==$n) | .restartCount // "-"' 2>/dev/null)
		_s6_table_row 20 "$cname" 55 "$cimg" 7 "${cready:--}" 7 "${crestart:--}"
	done < <(echo "$pod_json" | jq -c '.spec.containers[]?' 2>/dev/null)
	echo ""
	S6_LAST_POD_PHASE="$phase"
}

_s6_verify_service_mesh_pods() {
	local pods_body="$1" version pod_json phase found_v1=false found_v2=false all_running=true

	echo "  📄 GET 결과"
	echo ""
	for version in v1 v2; do
		pod_json=$(echo "$pods_body" | jq -c --arg v "$version" \
			'.data.items // .data.data.items // [] | map(select(.metadata.labels.app=="service-mesh" and .metadata.labels.version==$v)) | .[0] // empty' 2>/dev/null)
		if [[ -z "$pod_json" || "$pod_json" == "null" ]]; then
			all_running=false
			continue
		fi
		[[ "$version" == "v1" ]] && found_v1=true
		[[ "$version" == "v2" ]] && found_v2=true
		_s6_print_service_mesh_pod_section "$pod_json" "$version"
		phase="${S6_LAST_POD_PHASE:-Unknown}"
		[[ "$(echo "$phase" | tr '[:upper:]' '[:lower:]')" != "running" ]] && all_running=false
	done
	[[ "$found_v1" == true && "$found_v2" == true && "$all_running" == true ]] && return 0
	S6_VERIFY_ERR="service-mesh Pod 미발견 또는 Running 아님 (v1=${found_v1}, v2=${found_v2})"
	return 1
}

_s6_verify_service() {
	local body="$1" name type cluster_ip selector
	name=$(_s6_jq "$body" '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty')
	[[ -z "$name" || "$name" == "null" ]] && name="${SERVICE_NAME:-}"
	type=$(_s6_jq "$body" '.data.data.spec.type // .data.spec.type // empty')
	cluster_ip=$(_s6_jq "$body" '.data.data.spec.clusterIP // .data.spec.clusterIP // empty')
	selector=$(_s6_jqc "$body" '.data.data.spec.selector // .data.spec.selector // empty')
	_s6_print_get_kv "name" "$name" "type" "$type" "clusterIP" "$cluster_ip" "selector" "$selector"
	[[ -n "$name" && "$name" != "-" && -n "$type" && "$type" != "-" && -n "$selector" && "$selector" != "{}" && "$selector" != "null" ]]
}

_s6_verify_virtualservice() {
	local body="$1" name gateway hosts routes route_count subset host weight
	name=$(_s6_jq "$body" '.data.data.metadata.name // .data.metadata.name // .metadata.name // empty')
	[[ -z "$name" || "$name" == "null" ]] && name="${VIRTUAL_SERVICE_NAME:-}"
	gateway=$(_s6_jq "$body" '.data.data.spec.gateways[0] // .data.spec.gateways[0] // .spec.gateways[0] // empty')
	hosts=$(_s6_jq "$body" '(.data.data.spec.hosts // .data.spec.hosts // .spec.hosts // []) | join(", ")')
	routes=$(_s6_jqc "$body" '.data.data.spec.http[0].route // .data.spec.http[0].route // .spec.http[0].route // []')

	echo "  📄 GET 결과"
	viola_api_kv_line "name" "$(_s6_empty_dash "$name")"
	viola_api_kv_line "gateway" "$(_s6_empty_dash "$gateway")"
	viola_api_kv_line "hosts" "$(_s6_empty_dash "$hosts")"
	echo ""
	echo "     ▪ Routes"
	_s6_table_row 8 "Subset" 41 "Host" 10 "Weight"
	_s6_table_row 8 "--------" 41 "-----------------------------------------" 10 "----------"
	if [[ -n "$routes" && "$routes" != "null" ]]; then
		while IFS=$'\t' read -r subset host weight; do
			[[ -z "$subset" && -z "$host" ]] && continue
			_s6_table_row 8 "$(_s6_empty_dash "$subset")" 41 "$(_s6_empty_dash "$host")" 10 "$(_s6_empty_dash "$weight")"
		done < <(echo "$routes" | jq -r '.[] | [(.destination.subset // empty), (.destination.host // empty), (.weight // empty)] | @tsv' 2>/dev/null)
	fi
	echo ""

	route_count=$(echo "$routes" | jq -r 'length // 0' 2>/dev/null)
	[[ -n "$name" && "$name" != "-" && -n "$gateway" && "$gateway" != "-" && "${route_count:-0}" -gt 0 ]]
}

_s6_verify_gateway() {
	local body="$1" name hosts port protocol selector
	name=$(_s6_jq "$body" '.data.data.metadata.name // .data.metadata.name // .metadata.name // empty')
	[[ -z "$name" || "$name" == "null" ]] && name="${GATEWAY_NAME:-}"
	hosts=$(_s6_jq "$body" '(.data.data.spec.servers[0].hosts // .data.spec.servers[0].hosts // .spec.servers[0].hosts // []) | join(", ")')
	port=$(_s6_jq "$body" '.data.data.spec.servers[0].port.number // .data.spec.servers[0].port.number // .spec.servers[0].port.number // empty')
	protocol=$(_s6_jq "$body" '.data.data.spec.servers[0].port.protocol // .data.spec.servers[0].port.protocol // .spec.servers[0].port.protocol // empty')
	selector=$(_s6_jqc "$body" '.data.data.spec.selector // .data.spec.selector // .spec.selector // empty')
	_s6_print_get_kv "name" "$name" "hosts" "$hosts" "port" "$port" "protocol" "$protocol" "selector" "$selector"
	[[ -n "$name" && "$name" != "-" && -n "$port" && "$port" != "-" && -n "$protocol" && "$protocol" != "-" ]]
}

_s6_verify_destinationrule() {
	local body="$1" name host subsets
	name=$(_s6_jq "$body" '.data.data.metadata.name // .data.metadata.name // .metadata.name // empty')
	[[ -z "$name" || "$name" == "null" ]] && name="${DESTINATION_RULE_NAME:-}"
	host=$(_s6_jq "$body" '.data.data.spec.host // .data.spec.host // .spec.host // empty')
	subsets=$(_s6_jq "$body" '(.data.data.spec.subsets // .data.spec.subsets // .spec.subsets // []) | map(.name // .labels.version // empty) | map(select(length > 0)) | join(", ")')
	_s6_print_get_kv "name" "$name" "host" "$host" "subsets" "$subsets" "virtualService" "${VIRTUAL_SERVICE_NAME:-}"
	[[ -n "$name" && "$name" != "-" && -n "$host" && "$host" != "-" && -n "$subsets" && "$subsets" != "-" ]]
}

# -----------------------------------------------------------------------------
# Stage runners
# -----------------------------------------------------------------------------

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
		if _s6_do_get_verify "$get_step" "/namespaces/$NAMESPACE/configmaps/$config_name" \
			"_s6_verify_configmap" "ConfigMap(${version}) 확인 실패"; then
			get_ok=true
		fi
	fi
	echo ""
	[[ "$post_ok" == true && "$get_ok" == true ]] || _stage_ok=false
}

_s6_run_deployment_version() {
	local version="$1" dep_name="$2" config_name="$3" template="$4" dep_label="$5"
	local post_step="$6" get_step="$7"
	local -n _stage_ok="$8"
	local post_ok=false get_ok=false body_d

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
		if _s6_do_get_verify "$get_step" "/namespaces/$NAMESPACE/deployments/$dep_name" \
			"_s6_verify_deployment" "Deployment(${version}) 확인 실패" "$S6_DEPLOY_WAIT_SEC"; then
			get_ok=true
		fi
	fi
	echo ""
	[[ "$post_ok" == true && "$get_ok" == true ]] || _stage_ok=false
}

_s6_run_post_get() {
	local -n _stage_ok="$1"
	local post_step="$2" endpoint="$3" template="$4" rtype="$5" rname="$6"
	local get_step="$7" verify_fn="$8" failure_msg="$9"
	local wait_secs="${10:-0}" wait_msg="${11:-}"
	local post_ok=false get_ok=false

	if _s6_do_post_template "$post_step" "$endpoint" "$template" "$rtype" "$rname"; then
		post_ok=true
	fi
	echo ""
	if [[ "$post_ok" == true ]]; then
		if [[ "$wait_secs" -gt 0 ]]; then
			if _s6_do_get_verify_wait "$get_step" "${endpoint}/${rname}" "$verify_fn" \
				"$wait_secs" "$wait_msg" "$failure_msg"; then
				get_ok=true
			fi
		elif _s6_do_get_verify "$get_step" "${endpoint}/${rname}" "$verify_fn" "$failure_msg"; then
			get_ok=true
		fi
	fi
	echo ""
	[[ "$post_ok" == true && "$get_ok" == true ]] && _stage_ok=true
}

# =============================================================================
# 시나리오 6: 서비스 메시 구성 및 연결 확인
# =============================================================================

scenario_6_service_mesh_create() {
	local scenario_name="6. 서비스 메시 구성 및 연결 확인"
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

	# Istio API 버전: 4.x 는 networking.istio.io/v1, 그 외(3.x 및 버전 미확인)는 v1beta1 유지
	if declare -f viola_is_v4_solution >/dev/null 2>&1 && viola_is_v4_solution; then
		export ISTIO_API_VERSION="networking.istio.io/v1"
	else
		export ISTIO_API_VERSION="networking.istio.io/v1beta1"
	fi

	local stage1_ok=false stage2_ok=false stage3_ok=false stage4_ok=false
	local stage5_ok=false stage6_ok=false stage7_ok=false
	local istio_post=false istio_get=false
	local vs_post=false vs_get=false
	local total_stages=7 success_stages=0 _ok _success=0 scenario_duration

	# 1. Namespace Istio 활성화 (INT-VLA-082)
	vl_log_phase_header "1.(INT-VLA-082) Service Mesh 사전 설정 1 - Namespace의 Istio 비활성화 → 활성화"
	local istio_body
	istio_body=$(_s6_build_istio_body "true") || true
	if [[ -n "$istio_body" ]]; then
		if _s6_do_post "1-1. [AT-VLA-S06-001] Namespace Istio 활성화 (POST)" \
			"/namespaces/$NAMESPACE/istio-injected" "$istio_body"; then
			istio_post=true
		fi
	fi
	echo ""
	if [[ "$istio_post" == true ]]; then
		if _s6_do_get_verify "1-2. [AT-VLA-S06-002] Namespace Istio 상태 확인 (GET)" \
			"/namespaces/$NAMESPACE" "_s6_verify_namespace_istio" \
			"Namespace Istio 상태 확인 실패" "$S6_NS_ISTIO_WAIT_SEC"; then
			istio_get=true
		fi
	fi
	echo ""
	[[ "$istio_post" == true && "$istio_get" == true ]] && stage1_ok=true
	_s6_finish_stage stage1_ok

	# 2. ConfigMap (INT-VLA-083)
	vl_log_phase_header "2.(INT-VLA-083) Service Mesh 사전 설정 2 - ConfigMap 생성"
	stage2_ok=true
	_s6_run_configmap_version "v1" "$CONFIG_1_NAME" "$TEMPLATE_DIR/config1.json" "CONFIG_1_NAME" \
		"2-1. [AT-VLA-S06-003] ConfigMap(v1) 생성 (POST)" \
		"2-2. [AT-VLA-S06-004] ConfigMap(v1) 확인 (GET)" stage2_ok
	_s6_run_configmap_version "v2" "$CONFIG_2_NAME" "$TEMPLATE_DIR/config2.json" "CONFIG_2_NAME" \
		"2-3. [AT-VLA-S06-003] ConfigMap(v2) 생성 (POST)" \
		"2-4. [AT-VLA-S06-004] ConfigMap(v2) 확인 (GET)" stage2_ok
	_s6_finish_stage stage2_ok

	# 3. Deployment + Pod (INT-VLA-084)
	vl_log_phase_header "3.(INT-VLA-084) Service Mesh - Deployment 생성"
	stage3_ok=true
	_s6_run_deployment_version "v1" "$DEPLOYMENT_1_NAME" "$CONFIG_1_NAME" "$TEMPLATE_DIR/deploy1.json" \
		"DEPLOYMENT_1_NAME" \
		"3-1. [AT-VLA-S06-005] Deployment(v1) 생성 (POST)" \
		"3-2. [AT-VLA-S06-006] Deployment(v1) 확인 (GET)" stage3_ok
	_s6_run_deployment_version "v2" "$DEPLOYMENT_2_NAME" "$CONFIG_2_NAME" "$TEMPLATE_DIR/deploy2.json" \
		"DEPLOYMENT_2_NAME" \
		"3-3. [AT-VLA-S06-005] Deployment(v2) 생성 (POST)" \
		"3-4. [AT-VLA-S06-006] Deployment(v2) 확인 (GET)" stage3_ok
	if [[ "$stage3_ok" == true ]]; then
		if ! _s6_do_get_verify_wait "3-5. [AT-VLA-S06-007] Deployment Pod 확인 (GET)" \
			"/namespaces/$NAMESPACE/pods" "_s6_verify_service_mesh_pods" \
			"$S6_POD_WAIT_SEC" "Pod 상태 확인을 위해 ${S6_POD_WAIT_SEC}초 대기 중..." \
			"Deployment Pod 확인 실패"; then
			stage3_ok=false
		fi
		echo ""
	fi
	_s6_finish_stage stage3_ok

	# 4. Service (INT-VLA-085)
	vl_log_phase_header "4.(INT-VLA-085) Service Mesh - Service 생성"
	_s6_run_post_get stage4_ok \
		"4-1. [AT-VLA-S06-008] Service 생성 (POST)" \
		"/namespaces/$NAMESPACE/services" "$TEMPLATE_DIR/service.json" "SERVICE_NAME" "$SERVICE_NAME" \
		"4-2. [AT-VLA-S06-009] Service 확인 (GET)" "_s6_verify_service" "Service 확인 실패"
	_s6_finish_stage stage4_ok

	# 5. VirtualService (INT-VLA-087) — Gateway 이름 선행 참조
	vl_log_phase_header "5.(INT-VLA-087) Service Mesh - VirtualService 생성"
	local vs_body
	vs_body=$(_s6_build_virtualservice_body)
	if _s6_do_post "5-1. [AT-VLA-S06-012] VirtualService 생성 (POST)" \
		"/namespaces/$NAMESPACE/virtualservices" "$vs_body" "VIRTUAL_SERVICE_NAME" "$VIRTUAL_SERVICE_NAME"; then
		vs_post=true
	fi
	echo ""
	if [[ "$vs_post" == true ]]; then
		if _s6_do_get_verify "5-2. [AT-VLA-S06-013] VirtualService 확인 (GET)" \
			"/namespaces/$NAMESPACE/virtualservices/$VIRTUAL_SERVICE_NAME" "_s6_verify_virtualservice" \
			"VirtualService 확인 실패"; then
			vs_get=true
		fi
	fi
	echo ""
	[[ "$vs_post" == true && "$vs_get" == true ]] && stage5_ok=true
	_s6_finish_stage stage5_ok

	# 6. Gateway (INT-VLA-086)
	vl_log_phase_header "6.(INT-VLA-086) Service Mesh - Gateway 생성"
	_s6_run_post_get stage6_ok \
		"6-1. [AT-VLA-S06-010] Gateway 생성 (POST)" \
		"/namespaces/$NAMESPACE/gateways" "$TEMPLATE_DIR/gateway.json" "GATEWAY_NAME" "$GATEWAY_NAME" \
		"6-2. [AT-VLA-S06-011] Gateway 확인 (GET)" "_s6_verify_gateway" "Gateway 확인 실패" \
		"$S6_GATEWAY_WAIT_SEC" "Gateway 반영을 위해 ${S6_GATEWAY_WAIT_SEC}초 대기 중..."
	_s6_finish_stage stage6_ok

	# 7. DestinationRule (INT-VLA-088)
	vl_log_phase_header "7.(INT-VLA-088) Service Mesh - 트래픽 정책 생성"
	_s6_run_post_get stage7_ok \
		"7-1. [AT-VLA-S06-014] DestinationRule 생성 (POST)" \
		"/namespaces/$NAMESPACE/destinationrules" "$TEMPLATE_DIR/destinationrules.json" \
		"DESTINATION_RULE_NAME" "$DESTINATION_RULE_NAME" \
		"7-2. [AT-VLA-S06-015] DestinationRule 확인 (GET)" "_s6_verify_destinationrule" "DestinationRule 확인 실패"
	_s6_finish_stage stage7_ok

	for _ok in "$stage1_ok" "$stage2_ok" "$stage3_ok" "$stage4_ok" "$stage5_ok" "$stage6_ok" "$stage7_ok"; do
		[[ "$_ok" == true ]] && ((success_stages++))
	done
	scenario_duration=$(end_scenario_timer "$scenario_name")
	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$success_stages" "$((total_stages - success_stages))"
	[[ $failure_count -eq 0 ]] && _success=1
	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}
