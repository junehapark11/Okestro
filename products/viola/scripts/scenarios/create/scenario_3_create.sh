#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 3: 네트워킹 및 서비스 자동화 (Deployment/Service/Secret/Ingress/NetworkPolicy)
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

TEMPLATE_DIR="$PROJECT_ROOT/templates/s3"

# -----------------------------------------------------------------------------
# 시나리오 3 공통 헬퍼 (scenario_1 패턴)
# -----------------------------------------------------------------------------

s3_record_step_result() {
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

_s3_ts() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

_s3_api_get() {
	local endpoint="$1" label="$2"
	local resp
	resp=$(api_get_with_status "$endpoint" "$label")
	parse_api_response "$resp"
	S3_GET_HTTP="$API_PARSE_HTTP_CODE"
	S3_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

_s3_finalize_step() {
	local step_name="$1" ok="$2" http_code="$3" err_msg="$4"
	local ts
	ts=$(_s3_ts)
	if [[ "$ok" == true ]]; then
		s3_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
		return 0
	fi
	((failure_count++))
	record_failure "$step_name" "$http_code" "$err_msg"
	s3_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$err_msg" "$ts"
	return 1
}

_s3_do_post() {
	local step_name="$1" endpoint="$2" template_file="$3"
	local resource_type="$4" resource_name="$5"
	((step_count++))
	vl_log_step_begin "$step_name"
	local ts payload
	ts=$(_s3_ts)
	payload=$(envsubst < "$template_file")
	if call_api_post_with_parsing "$endpoint" "$payload" "$step_name" "$resource_type" "$resource_name"; then
		s3_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$ts"
		return 0
	fi
	((failure_count++))
	record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	s3_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
	S3_LAST_FAIL_CODE="$LAST_FAILURE_HTTP_CODE"
	return 1
}

# Service 생성 재시도: nodePort 충돌 시 +1 하여 최대 3회 재시도
create_service_with_retry() {
	local template_path="$1"
	local step_name_local="$2"
	local service_label="$3"   # SERVICE_1 | SERVICE_2 | SERVICE_3
	local service_name="$4"
	local port_env_var="$5"    # NODE_PORT_1 | NODE_PORT_2 | NODE_PORT_3

	local current_port="${!port_env_var}"
	local attempts=0
	local max_attempts=3

	while (( attempts < max_attempts )); do
		export "$port_env_var"="$current_port"
		local body_json
		body_json=$(envsubst < "$template_path" | jq '.value.spec.ports[0].nodePort |= tonumber')
		if call_api_post_with_parsing "/namespaces/$NAMESPACE/services" "$body_json" "$step_name_local" "$service_label" "$service_name"; then
			return 0
		fi
		local code="$LAST_FAILURE_HTTP_CODE"
		local msg="$LAST_FAILURE_MESSAGE"
		if { [[ "$code" == "400" || "$code" == "409" || "$code" == "422" ]] && [[ "$msg" == *"nodePort"* || "$msg" == *"in use"* || "$msg" == *"already allocated"* || "$msg" == *"already"* ]]; }; then
			((current_port++))
			((attempts++))
			echo "    ↻ nodePort 충돌 감지, 다음 포트로 재시도: $current_port (시도: $attempts/$max_attempts)"
			echo ""
			continue
		fi
		return 1
	done
	return 1
}

_s3_do_service_post() {
	local step_name="$1" template_file="$2" service_label="$3" service_name="$4" port_var="$5"
	((step_count++))
	vl_log_step_begin "$step_name"
	echo ""
	local ts
	ts=$(_s3_ts)
	if create_service_with_retry "$template_file" "$step_name" "$service_label" "$service_name" "$port_var"; then
		s3_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$ts"
		return 0
	fi
	((failure_count++))
	record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	s3_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
	S3_LAST_FAIL_CODE="$LAST_FAILURE_HTTP_CODE"
	return 1
}

_s3_do_get_verify() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	local failure_msg="${4:-GET 실패}"
	((step_count++))
	vl_log_step_begin "$step_name"
	_s3_api_get "$endpoint" "$step_name"
	if api_response_body_success "$S3_GET_BODY" && "$verify_fn" "$S3_GET_BODY"; then
		_s3_finalize_step "$step_name" true "$S3_GET_HTTP" ""
		return 0
	fi
	local err="$S3_GET_BODY"
	[[ -n "$failure_msg" && "$failure_msg" != "GET 실패" ]] && err="$failure_msg"
	_s3_finalize_step "$step_name" false "$S3_GET_HTTP" "$err"
	return 1
}

_s3_do_get_verify_wait() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	local wait_secs="${4:-10}" wait_msg="${5:-pod running을 위해 10초 대기합니다..}"
	local failure_msg="${6:-GET 실패}"
	((step_count++))
	vl_log_step_open_wait "$step_name" "$wait_msg" "$wait_secs"
	_s3_api_get "$endpoint" "$step_name"
	if api_response_body_success "$S3_GET_BODY" && "$verify_fn" "$S3_GET_BODY"; then
		_s3_finalize_step "$step_name" true "$S3_GET_HTTP" ""
		return 0
	fi
	local err="$failure_msg"
	_s3_finalize_step "$step_name" false "$S3_GET_HTTP" "$err"
	return 1
}

_s3_verify_multi_deployments() {
	local step_name="$1" dep1_name="$2" dep2_name="$3"
	((step_count++))
	vl_log_step_begin "$step_name"
	local dep1_ok=false dep2_ok=false dep1_code="" dep2_code=""
	_s3_api_get "/namespaces/$NAMESPACE/deployments/$dep1_name" "$step_name - dep1"
	dep1_code="$S3_GET_HTTP"
	if api_response_body_success "$S3_GET_BODY"; then
		dep1_ok=true
		print_deployment_details_from_body "$S3_GET_BODY" "1"
	else
		record_failure "$step_name" "$dep1_code" "$S3_GET_BODY"
	fi
	_s3_api_get "/namespaces/$NAMESPACE/deployments/$dep2_name" "$step_name - dep2"
	dep2_code="$S3_GET_HTTP"
	if api_response_body_success "$S3_GET_BODY"; then
		dep2_ok=true
		print_deployment_details_from_body "$S3_GET_BODY" "2"
	else
		record_failure "$step_name" "$dep2_code" "$S3_GET_BODY"
	fi
	if [[ "$dep1_ok" == true && "$dep2_ok" == true ]]; then
		_s3_finalize_step "$step_name" true "200" ""
		return 0
	fi
	local fail_code="$dep2_code"
	[[ -z "$fail_code" ]] && fail_code="$dep1_code"
	S3_GET_HTTP="$fail_code"
	_s3_finalize_step "$step_name" false "$fail_code" "Deployment GET 실패"
	return 1
}

_s3_verify_multi_services() {
	local step_name="$1" svc1_name="$2" svc2_name="$3"
	((step_count++))
	vl_log_step_begin "$step_name"
	local svc1_ok=false svc2_ok=false svc1_code="" svc2_code=""
	_s3_api_get "/namespaces/$NAMESPACE/services/$svc1_name" "$step_name - svc1"
	svc1_code="$S3_GET_HTTP"
	if api_response_body_success "$S3_GET_BODY"; then
		svc1_ok=true
		print_service_details_from_body "$S3_GET_BODY" "1"
	else
		record_failure "$step_name - $svc1_name" "$svc1_code" "$S3_GET_BODY"
	fi
	_s3_api_get "/namespaces/$NAMESPACE/services/$svc2_name" "$step_name - svc2"
	svc2_code="$S3_GET_HTTP"
	if api_response_body_success "$S3_GET_BODY"; then
		svc2_ok=true
		print_service_details_from_body "$S3_GET_BODY" "2"
	else
		record_failure "$step_name - $svc2_name" "$svc2_code" "$S3_GET_BODY"
	fi
	if [[ "$svc1_ok" == true && "$svc2_ok" == true ]]; then
		_s3_finalize_step "$step_name" true "200" ""
		return 0
	fi
	local fail_code="$svc2_code"
	[[ -z "$fail_code" ]] && fail_code="$svc1_code"
	S3_GET_HTTP="$fail_code"
	_s3_finalize_step "$step_name" false "$fail_code" "Service GET 실패"
	return 1
}

# verify 콜백: Deployment 파드 2개 Running 확인 (1-4)
_s3_verify_dep12_pods() {
	local body="$1"
	local pods pod1_json pod2_json
	pods=$(echo "$body" | jq -r '.data // empty' 2>/dev/null)
	[[ -z "$pods" || "$pods" == "null" ]] && return 1
	pod1_json=$(find_pod_json_for_deployment "$pods" "$DEPLOYMENT_1_NAME")
	pod2_json=$(find_pod_json_for_deployment "$pods" "$DEPLOYMENT_2_NAME")
	[[ -z "$pod1_json" || -z "$pod2_json" ]] && return 1
	print_pod_details_with_enrichment "$pod1_json"
	[[ "$LAST_POD_STATUS" != "Running" ]] && return 1
	print_pod_details_with_enrichment "$pod2_json"
	[[ "$LAST_POD_STATUS" == "Running" ]]
}

# verify 콜백: Deployment3 파드 Running 확인 (5-3)
_s3_verify_dep3_pod() {
	local body="$1"
	local pods pod_json
	pods=$(echo "$body" | jq -r '.data // empty' 2>/dev/null)
	[[ -z "$pods" || "$pods" == "null" ]] && return 1
	pod_json=$(find_pod_json_for_deployment "$pods" "$DEPLOYMENT_3_NAME")
	[[ -z "$pod_json" ]] && return 1
	print_pod_details_with_enrichment "$pod_json"
	[[ "$LAST_POD_STATUS" == "Running" ]]
}

_s3_verify_secret_tls() {
	local body="$1"
	print_secret_tls_details_from_body "$body" "$SECRET_NAME"
}

_s3_verify_ingress() {
	local body="$1"
	print_ingress_details_from_body "$body"
}

_s3_verify_networkpolicies() {
	local body="$1"
	local np_items
	np_items=$(echo "$body" | jq -r '.data.items // .data // empty' 2>/dev/null)
	[[ -n "$np_items" && "$np_items" != "null" ]] || return 0
	print_networkpolicy_details_from_items "$np_items" "$NETWORK_POLICY_INGRESS_NAME" "$NETWORK_POLICY_EGRESS_NAME"
}

_s3_verify_deploy3_from_body() {
	local body="$1"
	print_deployment_details_from_body "$body" "3"
}

_s3_verify_service3_from_body() {
	local body="$1"
	print_service_details_from_body "$body" "3"
}

_s3_finish_stage() {
	local -n _ok_ref="$1"
	local stage_num="$2" pass_msg="$3" fail_record="$4" fail_msg="$5"
	shift 5
	if [[ "$_ok_ref" == true ]]; then
		((success_count++))
		vl_log_phase_pass "$stage_num" "$pass_msg"
	else
		((failure_count++))
		local failure_http_code=""
		local code
		for code in "$@"; do
			[[ -n "$code" ]] && failure_http_code="$code" && break
		done
		record_failure "$fail_record" "${failure_http_code}" "단계 내 일부 실패"
		vl_log_phase_fail "$stage_num" "$fail_msg"
	fi
	vl_log_phase_sep
}

# =============================================================================
# 네트워크 리소스 생성 시나리오
# =============================================================================

scenario_3_network_resources_create() {
	local scenario_name="3. 네트워킹 및 서비스 자동화"
	start_scenario_common "$scenario_name" "scenario_3_create" "create"
	start_create_scenario_resources "$scenario_name" "bqa-s3"

	viola_tc_report_begin scenario_3 || return $?

	export CONTAINER_NAME="$CONTAINER_NAME"
	export IMAGE="$IMAGE_A"
	export WORKER_NODE_NAME="$WorkerNodeName"
	export SERVICE_TYPE="NodePort"
	export NODE_PORT_1="30095"
	export NODE_PORT_2="30096"
	export NODE_PORT_3="30097"
	export INGRESS_HOST="qa-nginx.okestro.com"
	export DEPLOYMENT_1_NAME="$resource_prefix-deploy-1"
	export DEPLOYMENT_2_NAME="$resource_prefix-deploy-2"
	export DEPLOYMENT_3_NAME="$resource_prefix-deploy-3"
	export SERVICE_1_NAME="$resource_prefix-svc-1"
	export SERVICE_2_NAME="$resource_prefix-svc-2"
	export SERVICE_3_NAME="$resource_prefix-svc-3"
	export SECRET_NAME="$resource_prefix-tls-secret"
	export INGRESS_NAME="$resource_prefix-ingress"
	export NETWORK_POLICY_INGRESS_NAME="$resource_prefix-np-ingress"
	export NETWORK_POLICY_EGRESS_NAME="$resource_prefix-np-egress"

	local post_deploy_ep="/namespaces/$NAMESPACE/deployments"
	local post_secret_ep="/namespaces/$NAMESPACE/secrets"
	local post_ingress_ep="/namespaces/$NAMESPACE/ingresses"
	local post_np_ep="/namespaces/$NAMESPACE/networkpolicies"

	local stage1_ok=false stage2_ok=false stage3_ok=false
	local stage4_ok=false stage5_ok=false stage6_ok=false
	local dep1_post=false dep2_post=false dep_list_get=false pods_pair=false
	local svc1_post=false svc2_post=false svc_list_get=false
	local secret_post=false secret_get=false
	local ingress_post=false ingress_get=false
	local dep3_post=false dep3_get=false pod3_ok=false svc3_post=false svc3_get=false
	local np_ing_post=false np_egr_post=false np_list_get=false
	local dep1_fail_code="" dep2_fail_code="" svc1_fail_code="" svc2_fail_code=""
	local secret_fail_code="" ingress_fail_code=""
	local dep3_fail_code="" svc3_fail_code=""
	local np_ing_fail_code="" np_egr_fail_code=""

	# -------------------------------------------------------------------------
	# 1. Deployment 2개 생성 및 Pod 확인
	# -------------------------------------------------------------------------
	vl_log_phase_header "1.(INT-VLA-031) nginx deployment 생성"

	if _s3_do_post "1-1. [AT-VLA-S03-001] Deployment 생성 1 (post)" "$post_deploy_ep" \
		"$TEMPLATE_DIR/deployment1.json" "DEPLOYMENT_1" "$DEPLOYMENT_1_NAME"; then
		dep1_post=true
	else
		dep1_fail_code="$S3_LAST_FAIL_CODE"
	fi
	echo ""

	if _s3_do_post "1-2. [AT-VLA-S03-001] Deployment 생성 2 (post)" "$post_deploy_ep" \
		"$TEMPLATE_DIR/deployment2.json" "DEPLOYMENT_2" "$DEPLOYMENT_2_NAME"; then
		dep2_post=true
	else
		dep2_fail_code="$S3_LAST_FAIL_CODE"
	fi
	echo ""

	if _s3_verify_multi_deployments "1-3. [AT-VLA-S03-002] Deployment 목록 확인 (get)" \
		"$DEPLOYMENT_1_NAME" "$DEPLOYMENT_2_NAME"; then
		dep_list_get=true
	fi
	echo ""

	if _s3_do_get_verify_wait "1-4. [AT-VLA-S03-003] Deployment 파드 확인 (get)" \
		"/multi-cluster/pods" "_s3_verify_dep12_pods" 10 "pod running을 위해 10초 대기합니다.." \
		"Deployment 파드 확인 실패"; then
		pods_pair=true
	fi
	echo ""

	if [[ "$dep1_post" == true && "$dep2_post" == true && "$dep_list_get" == true && "$pods_pair" == true ]]; then
		stage1_ok=true
	fi
	_s3_finish_stage stage1_ok "1" "Deployment 2개 생성 성공!" \
		"1단계: Deployment 2개 생성 (POST/GET)" "Deployment 2개 생성 중 하나 이상 실패" \
		"$S3_GET_HTTP" "$dep1_fail_code" "$dep2_fail_code"

	# -------------------------------------------------------------------------
	# 2. Service 2개 생성 및 목록 확인
	# -------------------------------------------------------------------------
	vl_log_phase_header "2.(INT-VLA-032) nginx service type을 nodeport로 생성"

	if _s3_do_service_post "2-1. [AT-VLA-S03-004] Service(NodePort) 생성 1 (post)" \
		"$TEMPLATE_DIR/service1.json" "SERVICE_1" "$SERVICE_1_NAME" "NODE_PORT_1"; then
		svc1_post=true
	else
		svc1_fail_code="$S3_LAST_FAIL_CODE"
	fi
	echo ""

	if _s3_do_service_post "2-2. [AT-VLA-S03-004] Service(NodePort) 생성 2 (post)" \
		"$TEMPLATE_DIR/service2.json" "SERVICE_2" "$SERVICE_2_NAME" "NODE_PORT_2"; then
		svc2_post=true
	else
		svc2_fail_code="$S3_LAST_FAIL_CODE"
	fi
	echo ""

	if _s3_verify_multi_services "2-3. [AT-VLA-S03-005] Service 목록 확인 (get)" \
		"$SERVICE_1_NAME" "$SERVICE_2_NAME"; then
		svc_list_get=true
	fi
	echo ""

	if [[ "$svc1_post" == true && "$svc2_post" == true && "$svc_list_get" == true ]]; then
		stage2_ok=true
	fi
	_s3_finish_stage stage2_ok "2" "Service 2개 생성 성공!" \
		"2단계: Service 2개 생성 (POST/GET)" "Service 2개 생성 중 하나 이상 실패" \
		"$S3_GET_HTTP" "$svc1_fail_code" "$svc2_fail_code"

	# -------------------------------------------------------------------------
	# 3. TLS Secret 생성 및 확인
	# -------------------------------------------------------------------------
	vl_log_phase_header "3.(INT-VLA-035) ingress https 접근을 위한 secret tls 생성"

	if _s3_do_post "3-1. [AT-VLA-S03-007] TLS Secret 생성 (post)" "$post_secret_ep" \
		"$TEMPLATE_DIR/k8s_secret_tls.json" "SECRET" "$SECRET_NAME"; then
		secret_post=true
	else
		secret_fail_code="$S3_LAST_FAIL_CODE"
	fi
	echo ""

	if _s3_do_get_verify "3-2. [AT-VLA-S03-008] Secret 목록 확인 (get)" \
		"/namespaces/$NAMESPACE/secrets/$SECRET_NAME" "_s3_verify_secret_tls"; then
		secret_get=true
	fi
	echo ""

	if [[ "$secret_post" == true && "$secret_get" == true ]]; then
		stage3_ok=true
	fi
	_s3_finish_stage stage3_ok "3" "TLS Secret 생성 성공!" \
		"3단계: TLS Secret 생성 (POST/GET)" "TLS Secret 생성 중 하나 이상 실패" \
		"$S3_GET_HTTP" "$secret_fail_code"

	# -------------------------------------------------------------------------
	# 4. Ingress 생성 및 확인
	# -------------------------------------------------------------------------
	vl_log_phase_header "4.(INT-VLA-036) ingress 리소스 에 secret 작성 및 생성"

	if _s3_do_post "4-1. [AT-VLA-S03-009] Ingress 생성 (post)" "$post_ingress_ep" \
		"$TEMPLATE_DIR/ingress.json" "INGRESS" "$INGRESS_NAME"; then
		ingress_post=true
	else
		ingress_fail_code="$S3_LAST_FAIL_CODE"
	fi
	echo ""

	if _s3_do_get_verify "4-2. [AT-VLA-S03-010] Ingress 확인 (get)" \
		"/namespaces/$NAMESPACE/ingresses/$INGRESS_NAME" "_s3_verify_ingress"; then
		ingress_get=true
	fi
	echo ""

	if [[ "$ingress_post" == true && "$ingress_get" == true ]]; then
		stage4_ok=true
	fi
	_s3_finish_stage stage4_ok "4" "Ingress 생성 성공!" \
		"4단계: Ingress 생성 (POST/GET)" "Ingress 생성 중 하나 이상 실패" \
		"$S3_GET_HTTP" "$ingress_fail_code"

	# -------------------------------------------------------------------------
	# 5. 추가 Deployment/Service 생성 및 Pod 확인
	# -------------------------------------------------------------------------
	vl_log_phase_header "5.(INT-VLA-039) network policy test를 위한 deploy, network 추가 생성"

	if _s3_do_post "5-1. [AT-VLA-S03-013] Deployment 생성 3 (post)" "$post_deploy_ep" \
		"$TEMPLATE_DIR/deployment3.json" "DEPLOYMENT_3" "$DEPLOYMENT_3_NAME"; then
		dep3_post=true
	else
		dep3_fail_code="$S3_LAST_FAIL_CODE"
	fi
	echo ""

	if _s3_do_get_verify "5-2. [AT-VLA-S03-014] Deployment 확인 (get)" \
		"/namespaces/$NAMESPACE/deployments/$DEPLOYMENT_3_NAME" \
		'_s3_verify_deploy3_from_body'; then
		dep3_get=true
	fi
	echo ""

	if _s3_do_get_verify_wait "5-3. [AT-VLA-S03-015] Deployment 파드 확인 (get)" \
		"/multi-cluster/pods" "_s3_verify_dep3_pod" 10 "pod running을 위해 10초 대기합니다.." \
		"Deployment3 파드 확인 실패"; then
		pod3_ok=true
	fi
	echo ""

	if _s3_do_service_post "5-4. [AT-VLA-S03-016] Service(NodePort) 생성 3 (post)" \
		"$TEMPLATE_DIR/service3.json" "SERVICE_3" "$SERVICE_3_NAME" "NODE_PORT_3"; then
		svc3_post=true
	else
		svc3_fail_code="$S3_LAST_FAIL_CODE"
	fi
	echo ""

	if _s3_do_get_verify "5-5. [AT-VLA-S03-017] Service 확인 (get)" \
		"/namespaces/$NAMESPACE/services/$SERVICE_3_NAME" '_s3_verify_service3_from_body'; then
		svc3_get=true
	fi
	echo ""

	if [[ "$dep3_post" == true && "$dep3_get" == true && "$pod3_ok" == true \
		&& "$svc3_post" == true && "$svc3_get" == true ]]; then
		stage5_ok=true
	fi
	_s3_finish_stage stage5_ok "5" "추가 Deployment/Service 생성 및 확인 성공!" \
		"5단계: 추가 Deployment/Service 생성 및 확인 (POST/GET)" "추가 Deployment/Service 생성 또는 확인 실패" \
		"$S3_GET_HTTP" "$dep3_fail_code" "$svc3_fail_code"

	# -------------------------------------------------------------------------
	# 6. NetworkPolicy 생성 및 목록 확인
	# -------------------------------------------------------------------------
	vl_log_phase_header "6.(INT-VLA-040, INT-VLA-041) networkpolicy 생성 - ingress, egress 생성"

	if _s3_do_post "6-1. [AT-VLA-S03-018] NetworkPolicy(Ingress) 생성 (post)" "$post_np_ep" \
		"$TEMPLATE_DIR/networkpolicy_ingress.json" "NETWORK_POLICY_INGRESS" "$NETWORK_POLICY_INGRESS_NAME"; then
		np_ing_post=true
	else
		np_ing_fail_code="$S3_LAST_FAIL_CODE"
	fi
	echo ""

	if _s3_do_post "6-2. [AT-VLA-S03-020] NetworkPolicy(Egress) 생성 (post)" "$post_np_ep" \
		"$TEMPLATE_DIR/networkpolicy_egress.json" "NETWORK_POLICY_EGRESS" "$NETWORK_POLICY_EGRESS_NAME"; then
		np_egr_post=true
	else
		np_egr_fail_code="$S3_LAST_FAIL_CODE"
	fi
	echo ""

	((step_count++))
	local step_np_get="6-3. [AT-VLA-S03-019] [AT-VLA-S03-021] NetworkPolicy 목록 확인 (get)"
	vl_log_step_open "$step_np_get"
	echo ""
	start_step_timer "$step_np_get"
	_s3_api_get "/namespaces/$NAMESPACE/networkpolicies" "$step_np_get"
	if api_response_body_success "$S3_GET_BODY" && _s3_verify_networkpolicies "$S3_GET_BODY"; then
		np_list_get=true
		_s3_finalize_step "$step_np_get" true "$S3_GET_HTTP" ""
		echo ""
	else
		_s3_finalize_step "$step_np_get" false "$S3_GET_HTTP" "$S3_GET_BODY"
	fi
	echo ""

	if [[ "$np_ing_post" == true && "$np_egr_post" == true && "$np_list_get" == true ]]; then
		stage6_ok=true
	fi
	_s3_finish_stage stage6_ok "6" "NetworkPolicy 생성 성공!" \
		"6단계: NetworkPolicy 생성 (POST/GET)" "NetworkPolicy 생성 중 하나 이상 실패" \
		"$S3_GET_HTTP" "$np_ing_fail_code" "$np_egr_fail_code"

	# -------------------------------------------------------------------------
	# 시나리오 종료 및 요약
	# -------------------------------------------------------------------------
	local total_stages=6 success_stages=0
	[[ "$stage1_ok" == true ]] && ((success_stages++))
	[[ "$stage2_ok" == true ]] && ((success_stages++))
	[[ "$stage3_ok" == true ]] && ((success_stages++))
	[[ "$stage4_ok" == true ]] && ((success_stages++))
	[[ "$stage5_ok" == true ]] && ((success_stages++))
	[[ "$stage6_ok" == true ]] && ((success_stages++))
	local failure_stages=$((total_stages - success_stages))
	local scenario_duration
	scenario_duration=$(end_scenario_timer "$scenario_name")

	echo ""
	ui_divider thin "${VL_LOG_PHASE_DIVIDER_WIDTH:-100}"
	echo "✅ 생성된 리소스들:"
	echo " * Deployment1: $DEPLOYMENT_1_NAME"
	echo " * Deployment2: $DEPLOYMENT_2_NAME"
	echo " * Deployment3: $DEPLOYMENT_3_NAME"
	echo " * Service1: $SERVICE_1_NAME"
	echo " * Service2: $SERVICE_2_NAME"
	echo " * Service3: $SERVICE_3_NAME"
	echo " * Secret(TLS): $SECRET_NAME"
	echo " * Ingress: $INGRESS_NAME"
	echo " * NetworkPolicy(Ingress): $NETWORK_POLICY_INGRESS_NAME"
	echo " * NetworkPolicy(Egress): $NETWORK_POLICY_EGRESS_NAME"

	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$success_stages" "$failure_stages"

	local _success=0
	[[ $failure_count -eq 0 ]] && _success=1

	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}