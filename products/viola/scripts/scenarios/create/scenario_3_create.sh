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

# =============================================================================
# Step 기록 · 공통 출력
# =============================================================================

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

_s3_record_step_only() {
	if declare -f _vl_log_orig_record_step_result >/dev/null 2>&1; then
		_vl_log_orig_record_step_result "$@"
	else
		record_step_result "$@"
	fi
}

_s3_ts() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

_s3_empty_dash() {
	local v="$1"
	if [[ -n "$v" && "$v" != "null" ]]; then
		printf '%s' "$v"
	else
		printf '-'
	fi
}

_s3_table_row() {
	local fmt="" w v
	local -a vals=()
	while (( $# >= 2 )); do
		w="$1"; v="$2"; shift 2
		fmt+='%-*s '
		vals+=("$w" "$v")
	done
	printf "     ${fmt% }\n" "${vals[@]}"
}

_s3_print_get_kv() {
	echo "  📄 GET 결과"
	while (( $# >= 2 )); do
		viola_api_kv_line "$1" "$(_s3_empty_dash "$2")"
		shift 2
	done
	echo ""
}

# =============================================================================
# API 호출 · Step 실행
# =============================================================================

_s3_api_get() {
	local endpoint="$1" label="$2"
	local resp saved_quiet="${VL_API_PRINT_QUIET:-}"
	VL_API_PRINT_QUIET=1
	# Pod 목록은 4.x 에서 POST(/multi-cluster/pods/list)이므로 전용 디스패처 사용 (3.x 는 GET 유지)
	if [[ "$endpoint" == "/multi-cluster/pods" ]]; then
		resp=$(api_list_pods_with_status "$label")
	else
		resp=$(api_get_with_status "$endpoint" "$label")
	fi
	parse_api_response "$resp"
	if [[ -n "$saved_quiet" ]]; then
		VL_API_PRINT_QUIET="$saved_quiet"
	else
		unset VL_API_PRINT_QUIET
	fi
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

_s3_on_post_success() {
	local step_name="$1" ts="$2"
	s3_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$ts"
}

_s3_on_post_failure() {
	local step_name="$1" ts="$2"
	((failure_count++))
	record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	s3_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
	S3_LAST_FAIL_CODE="$LAST_FAILURE_HTTP_CODE"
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
		_s3_on_post_success "$step_name" "$ts"
		return 0
	fi
	_s3_on_post_failure "$step_name" "$ts"
}

create_service_with_retry() {
	local template_path="$1" step_name_local="$2"
	local service_label="$3" service_name="$4" port_env_var="$5"
	local current_port="${!port_env_var}" attempts=0 max_attempts=3

	while (( attempts < max_attempts )); do
		export "$port_env_var"="$current_port"
		local body_json
		body_json=$(envsubst < "$template_path" | jq '.value.spec.ports[0].nodePort |= tonumber')
		if call_api_post_with_parsing "/namespaces/$NAMESPACE/services" "$body_json" "$step_name_local" "$service_label" "$service_name"; then
			return 0
		fi
		local code="$LAST_FAILURE_HTTP_CODE" msg="$LAST_FAILURE_MESSAGE"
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
	local ts
	ts=$(_s3_ts)
	if create_service_with_retry "$template_file" "$step_name" "$service_label" "$service_name" "$port_var"; then
		_s3_on_post_success "$step_name" "$ts"
		return 0
	fi
	_s3_on_post_failure "$step_name" "$ts"
}

_s3_do_get_verify() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	local failure_msg="${4:-GET 실패}" wait_secs="${5:-0}" wait_msg="${6:-}"
	((step_count++))
	if [[ "$wait_secs" =~ ^[0-9]+$ && "$wait_secs" -gt 0 ]]; then
		vl_log_step_open_wait "$step_name" "$wait_msg" "$wait_secs"
	else
		vl_log_step_begin "$step_name"
	fi
	_s3_api_get "$endpoint" "$step_name"
	if api_response_body_success "$S3_GET_BODY" && "$verify_fn" "$S3_GET_BODY"; then
		_s3_finalize_step "$step_name" true "$S3_GET_HTTP" ""
		return 0
	fi
	local err="$S3_GET_BODY"
	if [[ -n "$wait_secs" && "$wait_secs" -gt 0 ]]; then
		err="$failure_msg"
	elif [[ -n "$failure_msg" && "$failure_msg" != "GET 실패" ]]; then
		err="$failure_msg"
	fi
	_s3_finalize_step "$step_name" false "$S3_GET_HTTP" "$err"
	return 1
}

_s3_finish_stage() {
	local -n _ok_ref="$1"
	local stage_num="$2" fail_record="$3"
	shift 3
	if [[ "$_ok_ref" == true ]]; then
		((success_count++))
		vl_log_phase_pass "$stage_num"
	else
		((failure_count++))
		local failure_http_code="" code
		for code in "$@"; do
			[[ -n "$code" ]] && failure_http_code="$code" && break
		done
		record_failure "$fail_record" "${failure_http_code}" "단계 내 일부 실패"
		vl_log_phase_fail "$stage_num"
	fi
	vl_log_phase_sep
}

# =============================================================================
# 응답 body 파싱
# =============================================================================

_s3_dep_selector_from_body() {
	echo "$1" | jq -c '.data.data.spec.selector // .data.spec.selector // .result.data.spec.selector // {}' 2>/dev/null
}

_s3_svc_name_from_body() {
	echo "$1" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null
}

_s3_svc_type_from_body() {
	echo "$1" | jq -r '.data.data.spec.type // .data.spec.type // "N/A"' 2>/dev/null
}

_s3_svc_clusterip_from_body() {
	echo "$1" | jq -r '.data.data.spec.clusterIP // .data.spec.clusterIP // "-"' 2>/dev/null
}

_s3_svc_selector_from_body() {
	echo "$1" | jq -c '.data.data.spec.selector // .data.spec.selector // {}' 2>/dev/null
}

_s3_pod_field() {
	echo "$1" | jq -r "$2" 2>/dev/null
}

_s3_enrich_pod_ip_app() {
	local name="$1"
	local -n _ip_ref="$2" _app_ref="$3"
	[[ -n "$_ip_ref" && "$_ip_ref" != "null" && -n "$_app_ref" && "$_app_ref" != "null" ]] && return 0
	local detail body ip_d app_d
	detail=$(api_get_with_status "/namespaces/$NAMESPACE/pods/$name" "Pod 상세 조회")
	parse_api_response "$detail"
	body="$API_PARSE_RESPONSE_BODY"
	ip_d=$(echo "$body" | jq -r '.data.data.status.podIP // .data.status.podIP // .value.status.podIP // empty' 2>/dev/null)
	app_d=$(echo "$body" | jq -r '.data.data.metadata.labels.app // .data.metadata.labels.app // .value.metadata.labels.app // empty' 2>/dev/null)
	_vl_jq_has "$ip_d" && _ip_ref="$ip_d"
	_vl_jq_has "$app_d" && _app_ref="$app_d"
}

_s3_format_int_commas() {
	local n="$1" out=""
	[[ "$n" =~ ^[0-9]+$ ]] || { printf '%s' "$n"; return 0; }
	while ((${#n} > 3)); do
		out=",${n: -3}$out"
		n="${n:0:$((${#n} - 3))}"
	done
	printf '%s' "${n}${out}"
}

_s3_tls_presence() {
	local val="$1" nbytes
	if [[ -z "$val" || "$val" == "null" ]]; then
		printf '%s' "Absent"
		return 1
	fi
	nbytes=$(printf '%s' "$val" | tr -d '\n\r' | base64 -d 2>/dev/null | wc -c | awk '{print $1}')
	if [[ -z "$nbytes" || "$nbytes" == "0" ]]; then
		nbytes=${#val}
	fi
	printf 'Present (%s bytes)' "$(_s3_format_int_commas "$nbytes")"
	return 0
}

# =============================================================================
# 테이블 · NetworkPolicy 출력
# =============================================================================

_s3_print_deployment_table() {
	local found="$1" expected="$2"
	shift 2
	local -a names=() selectors=()
	local n=0 i name_w sel_w
	while (( $# >= 2 )); do
		names+=("$1"); selectors+=("$2"); shift 2; ((n++))
	done
	echo "  📄 GET 결과"
	viola_api_kv_line "Deployment Count" "${found}/${expected}"
	echo ""
	name_w=$(_vl_max_len 34 "Deployment Name" "${names[@]}")
	sel_w=$(_vl_max_len 8 "Selector" "${selectors[@]}")
	_s3_table_row 3 "#" "$name_w" "Deployment Name" "$sel_w" "Selector"
	_s3_table_row 3 "---" "$name_w" "$(_vl_dash "$name_w")" "$sel_w" "$(_vl_dash "$sel_w")"
	for ((i = 0; i < n; i++)); do
		_s3_table_row 3 "$((i + 1))" "$name_w" "${names[$i]}" "$sel_w" "${selectors[$i]}"
	done
	echo ""
}

_s3_print_service_table() {
	local found="$1" expected="$2"
	shift 2
	local -a names=() types=() ips=() selectors=()
	local n=0 i name_w type_w ip_w sel_w
	while (( $# >= 4 )); do
		names+=("$1"); types+=("$2"); ips+=("$3"); selectors+=("$4"); shift 4; ((n++))
	done
	echo "  📄 GET 결과"
	viola_api_kv_line "Service Count" "${found}/${expected}"
	echo ""
	name_w=$(_vl_max_len 12 "Service Name" "${names[@]}")
	type_w=$(_vl_max_len 10 "Type" "${types[@]}")
	ip_w=$(_vl_max_len 16 "Cluster IP" "${ips[@]}")
	sel_w=$(_vl_max_len 12 "Pod Selector" "${selectors[@]}")
	_s3_table_row 3 "#" "$name_w" "Service Name" "$type_w" "Type" "$ip_w" "Cluster IP" "$sel_w" "Pod Selector"
	_s3_table_row 3 "---" "$name_w" "$(_vl_dash "$name_w")" "$type_w" "$(_vl_dash "$type_w")" \
		"$ip_w" "$(_vl_dash "$ip_w")" "$sel_w" "$(_vl_dash "$sel_w")"
	for ((i = 0; i < n; i++)); do
		_s3_table_row 3 "$((i + 1))" "$name_w" "${names[$i]}" "$type_w" "${types[$i]}" \
			"$ip_w" "${ips[$i]}" "$sel_w" "${selectors[$i]}"
	done
	echo ""
}

_s3_print_pod_table() {
	local found="$1" expected="$2"
	shift 2
	local -a names=() statuses=() readies=() ips=() nodes=()
	local n=0 i name_w node_w
	while (( $# >= 5 )); do
		names+=("$1"); statuses+=("$2"); readies+=("$3"); ips+=("$4"); nodes+=("$5"); shift 5; ((n++))
	done
	echo "  📄 GET 결과"
	viola_api_kv_line "Pod Count" "${found}/${expected}"
	echo ""
	name_w=$(_vl_max_len 8 "Pod Name" "${names[@]}")
	node_w=$(_vl_max_len 4 "Node" "${nodes[@]}")
	_s3_table_row 3 "#" "$name_w" "Pod Name" 9 "Status" 7 "Ready" 15 "Pod IP" "$node_w" "Node"
	_s3_table_row 3 "---" "$name_w" "$(_vl_dash "$name_w")" 9 "---------" 7 "-------" 15 "---------------" "$node_w" "$(_vl_dash "$node_w")"
	for ((i = 0; i < n; i++)); do
		_s3_table_row 3 "$((i + 1))" "$name_w" "${names[$i]}" 9 "${statuses[$i]}" 7 "${readies[$i]}" 15 "${ips[$i]}" "$node_w" "${nodes[$i]}"
	done
	echo ""
}

_s3_print_np_policy_block() {
	local section_title="$1" name="$2" pod_sel="$3" peer_key="$4" peer_sel="$5" port_line="$6" result="$7"
	echo "     ${section_title}"
	viola_api_kv_line "name" "$(_s3_empty_dash "$name")"
	viola_api_kv_line "podSelector" "$(_s3_empty_dash "$pod_sel")"
	viola_api_kv_line "$peer_key" "$(_s3_empty_dash "$peer_sel")"
	viola_api_kv_line "port" "$(_s3_empty_dash "$port_line")"
	viola_api_kv_line "result" "$result"
	echo ""
}

# =============================================================================
# Twin GET (Deployment/Service 2개) · 6-3 finalize
# =============================================================================

_s3_verify_multi_deployments() {
	local step_name="$1" dep1_name="$2" dep2_name="$3"
	local dep1_ok=false dep2_ok=false dep1_code="" dep2_code=""
	local dep1_print="$dep1_name" dep2_print="$dep2_name" dep1_sel="{}" dep2_sel="{}"
	((step_count++))
	vl_log_step_begin "$step_name"
	_s3_api_get "/namespaces/$NAMESPACE/deployments/$dep1_name" "$step_name - dep1"
	dep1_code="$S3_GET_HTTP"
	if api_response_body_success "$S3_GET_BODY"; then
		dep1_ok=true
		dep1_print=$(vl_jq_meta_from_body "$S3_GET_BODY" "name")
		[[ -z "$dep1_print" ]] && dep1_print="$dep1_name"
		dep1_sel=$(_s3_dep_selector_from_body "$S3_GET_BODY")
	else
		record_failure "$step_name" "$dep1_code" "$S3_GET_BODY"
	fi
	_s3_api_get "/namespaces/$NAMESPACE/deployments/$dep2_name" "$step_name - dep2"
	dep2_code="$S3_GET_HTTP"
	if api_response_body_success "$S3_GET_BODY"; then
		dep2_ok=true
		dep2_print=$(vl_jq_meta_from_body "$S3_GET_BODY" "name")
		[[ -z "$dep2_print" ]] && dep2_print="$dep2_name"
		dep2_sel=$(_s3_dep_selector_from_body "$S3_GET_BODY")
	else
		record_failure "$step_name" "$dep2_code" "$S3_GET_BODY"
	fi
	local found=0
	[[ "$dep1_ok" == true ]] && ((found++))
	[[ "$dep2_ok" == true ]] && ((found++))
	_s3_print_deployment_table "$found" 2 "$dep1_print" "$dep1_sel" "$dep2_print" "$dep2_sel"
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
	local svc1_ok=false svc2_ok=false svc1_code="" svc2_code=""
	local n1="$svc1_name" n2="$svc2_name" t1="-" t2="-" ip1="-" ip2="-" s1="{}" s2="{}"
	((step_count++))
	vl_log_step_begin "$step_name"
	_s3_api_get "/namespaces/$NAMESPACE/services/$svc1_name" "$step_name - svc1"
	svc1_code="$S3_GET_HTTP"
	if api_response_body_success "$S3_GET_BODY"; then
		svc1_ok=true
		n1=$(_s3_svc_name_from_body "$S3_GET_BODY"); [[ -z "$n1" ]] && n1="$svc1_name"
		t1=$(_s3_svc_type_from_body "$S3_GET_BODY")
		ip1=$(_s3_svc_clusterip_from_body "$S3_GET_BODY")
		s1=$(_s3_svc_selector_from_body "$S3_GET_BODY")
	else
		record_failure "$step_name - $svc1_name" "$svc1_code" "$S3_GET_BODY"
	fi
	_s3_api_get "/namespaces/$NAMESPACE/services/$svc2_name" "$step_name - svc2"
	svc2_code="$S3_GET_HTTP"
	if api_response_body_success "$S3_GET_BODY"; then
		svc2_ok=true
		n2=$(_s3_svc_name_from_body "$S3_GET_BODY"); [[ -z "$n2" ]] && n2="$svc2_name"
		t2=$(_s3_svc_type_from_body "$S3_GET_BODY")
		ip2=$(_s3_svc_clusterip_from_body "$S3_GET_BODY")
		s2=$(_s3_svc_selector_from_body "$S3_GET_BODY")
	else
		record_failure "$step_name - $svc2_name" "$svc2_code" "$S3_GET_BODY"
	fi
	local found=0
	[[ "$svc1_ok" == true ]] && ((found++))
	[[ "$svc2_ok" == true ]] && ((found++))
	_s3_print_service_table "$found" 2 "$n1" "$t1" "$ip1" "$s1" "$n2" "$t2" "$ip2" "$s2"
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

_s3_finalize_np_list_step() {
	local step_name="$1" ok="$2" http_code="$3" err_msg="$4"
	local ts pass19 pass21
	ts=$(_s3_ts)
	pass19="6-3. [AT-VLA-S03-018] NetworkPolicy 목록 확인 (GET)"
	pass21="6-3. [AT-VLA-S03-020] NetworkPolicy 목록 확인 (GET)"
	if [[ "$ok" == true ]]; then
		_s3_record_step_only "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
		vl_log_step_pass "$pass19"
		vl_log_step_pass "$pass21"
		return 0
	fi
	((failure_count++))
	record_failure "$step_name" "$http_code" "$err_msg"
	_s3_record_step_only "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$err_msg" "$ts"
	if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" != "1" ]]; then
		viola_parse_api_failure "$http_code" "${err_msg:-}"
		if declare -f _vl_log_api_emit_failure_block &>/dev/null; then
			_vl_log_api_emit_failure_block "$http_code" "$VIOLA_FAIL_RESULT_CODE" "$VIOLA_FAIL_SUCCESS" "$VIOLA_FAIL_RAW_MESSAGE" "📄 실패 결과"
		fi
		export VL_LOG_API_FAIL_SUMMARY_DONE="1"
	fi
	_vl_log_emit_step_fail_line "$pass19"
	_vl_log_emit_step_fail_line "$pass21"
	return 1
}

# =============================================================================
# verify 콜백
# =============================================================================

_s3_pod_row_from_json() {
	local pod_json="$1" name ip node status ready pod_detail pod_detail_body ip_d
	name=$(_s3_pod_field "$pod_json" '.name // empty')
	ip=$(_s3_pod_field "$pod_json" '.status.podIP // .podIP // .ip // empty')
	node=$(_s3_pod_field "$pod_json" '.nodeName // .spec.nodeName // .node // empty')
	status=$(_s3_pod_field "$pod_json" '.phase // .status // "Unknown"')
	if [[ -z "$ip" || "$ip" == "null" || "$ip" == "N/A" ]]; then
		pod_detail=$(api_get_with_status "/namespaces/$NAMESPACE/pods/$name" "Pod 상세 조회")
		parse_api_response "$pod_detail"
		pod_detail_body="$API_PARSE_RESPONSE_BODY"
		ip_d=$(echo "$pod_detail_body" | jq -r '.data.data.status.podIP // .data.status.podIP // .value.status.podIP // empty' 2>/dev/null)
		_vl_jq_has "$ip_d" && ip="$ip_d"
		[[ -z "$node" || "$node" == "null" ]] && node=$(echo "$pod_detail_body" | jq -r '.data.data.spec.nodeName // .data.spec.nodeName // .data.nodeName // empty' 2>/dev/null)
	fi
	[[ -z "$ip" || "$ip" == "null" ]] && ip="-"
	[[ -z "$node" || "$node" == "null" ]] && node="-"
	[[ -z "$status" || "$status" == "null" ]] && status="Unknown"
	ready="No"
	[[ "$status" == "Running" ]] && ready="Yes"
	S3_POD_NAME="$name"
	S3_POD_STATUS="$status"
	S3_POD_READY="$ready"
	S3_POD_IP="$ip"
	S3_POD_NODE="$node"
	export LAST_POD_STATUS="$status"
}

_s3_verify_dep12_pods() {
	local body="$1" pods pod1_json pod2_json
	local n1 s1 r1 i1 nd1 n2 s2 r2 i2 nd2 found=0
	pods=$(echo "$body" | jq -r '.data // empty' 2>/dev/null)
	[[ -z "$pods" || "$pods" == "null" ]] && return 1
	pod1_json=$(find_pod_json_for_deployment "$pods" "$DEPLOYMENT_1_NAME")
	pod2_json=$(find_pod_json_for_deployment "$pods" "$DEPLOYMENT_2_NAME")
	[[ -z "$pod1_json" || -z "$pod2_json" ]] && return 1
	_s3_pod_row_from_json "$pod1_json"
	n1="$S3_POD_NAME"; s1="$S3_POD_STATUS"; r1="$S3_POD_READY"; i1="$S3_POD_IP"; nd1="$S3_POD_NODE"
	_s3_pod_row_from_json "$pod2_json"
	n2="$S3_POD_NAME"; s2="$S3_POD_STATUS"; r2="$S3_POD_READY"; i2="$S3_POD_IP"; nd2="$S3_POD_NODE"
	[[ "$s1" == "Running" ]] && ((found++))
	[[ "$s2" == "Running" ]] && ((found++))
	_s3_print_pod_table "$found" 2 "$n1" "$s1" "$r1" "$i1" "$nd1" "$n2" "$s2" "$r2" "$i2" "$nd2"
	[[ "$s1" == "Running" && "$s2" == "Running" ]]
}

_s3_verify_dep3_pod() {
	local body="$1" pods pod_json name status ip app_label
	pods=$(echo "$body" | jq -r '.data // empty' 2>/dev/null)
	[[ -z "$pods" || "$pods" == "null" ]] && return 1
	pod_json=$(find_pod_json_for_deployment "$pods" "$DEPLOYMENT_3_NAME")
	[[ -z "$pod_json" ]] && return 1
	name=$(_s3_pod_field "$pod_json" '.name // empty')
	status=$(_s3_pod_field "$pod_json" '.phase // .status // "Unknown"')
	ip=$(_s3_pod_field "$pod_json" '.status.podIP // .podIP // .ip // empty')
	app_label=$(_s3_pod_field "$pod_json" '.labels.app // .metadata.labels.app // empty')
	_s3_enrich_pod_ip_app "$name" ip app_label
	_s3_print_get_kv "name" "$name" "status" "$status" "podIP" "$ip" "label(app)" "$app_label"
	export LAST_POD_STATUS="$status"
	[[ "$status" == "Running" ]]
}

_s3_verify_secret_tls() {
	local body="$1" sec_name sec_type tls_crt tls_key crt_line key_line
	local crt_ok=1 key_ok=1
	sec_name=$(vl_jq_meta_from_body "$body" "name")
	[[ -z "$sec_name" ]] && sec_name="$SECRET_NAME"
	sec_type=$(echo "$body" | jq -r '.data.data.type // .data.type // .result.data.type // .type // "N/A"' 2>/dev/null)
	tls_crt=$(echo "$body" | jq -r '.data.data.data["tls.crt"] // .data.data["tls.crt"] // .data["tls.crt"] // .value.data["tls.crt"] // empty' 2>/dev/null)
	tls_key=$(echo "$body" | jq -r '.data.data.data["tls.key"] // .data.data["tls.key"] // .data["tls.key"] // .value.data["tls.key"] // empty' 2>/dev/null)
	crt_line=$(_s3_tls_presence "$tls_crt") && crt_ok=0 || crt_ok=1
	key_line=$(_s3_tls_presence "$tls_key") && key_ok=0 || key_ok=1
	echo "  📄 GET 결과"
	viola_api_kv_line "name" "$sec_name"
	viola_api_kv_line "type" "$sec_type"
	viola_api_kv_line "tls.crt" "$crt_line"
	viola_api_kv_line "tls.key" "$key_line"
	echo ""
	[[ "$crt_ok" -eq 0 && "$key_ok" -eq 0 ]]
}

_s3_verify_ingress() {
	local body="$1" name iclass tls_secret tls_host host path path_type backend_svc backend_port
	name=$(vl_jq_meta_from_body "$body" "name")
	[[ -z "$name" ]] && name="$INGRESS_NAME"
	iclass=$(echo "$body" | jq -r '.data.data.spec.ingressClassName // .data.spec.ingressClassName // empty' 2>/dev/null)
	tls_secret=$(echo "$body" | jq -r '(.data.data.spec.tls // .data.spec.tls // []) | if length>0 then .[0].secretName // empty else empty end' 2>/dev/null)
	tls_host=$(echo "$body" | jq -r '(.data.data.spec.tls // .data.spec.tls // []) | if length>0 then (.[0].hosts[0] // empty) else empty end' 2>/dev/null)
	host=$(echo "$body" | jq -r '.data.data.spec.rules[0].host // .data.spec.rules[0].host // empty' 2>/dev/null)
	path=$(echo "$body" | jq -r '.data.data.spec.rules[0].http.paths[0].path // .data.spec.rules[0].http.paths[0].path // "/"' 2>/dev/null)
	path_type=$(echo "$body" | jq -r '.data.data.spec.rules[0].http.paths[0].pathType // .data.spec.rules[0].http.paths[0].pathType // "Prefix"' 2>/dev/null)
	backend_svc=$(echo "$body" | jq -r '.data.data.spec.rules[0].http.paths[0].backend.service.name // .data.spec.rules[0].http.paths[0].backend.service.name // empty' 2>/dev/null)
	backend_port=$(echo "$body" | jq -r '.data.data.spec.rules[0].http.paths[0].backend.service.port.number // .data.spec.rules[0].http.paths[0].backend.service.port.number // .data.data.spec.rules[0].http.paths[0].backend.service.port.name // .data.spec.rules[0].http.paths[0].backend.service.port.name // empty' 2>/dev/null)
	_s3_print_get_kv "name" "$name" "ingressClass" "$iclass" "tlsSecret" "$tls_secret" "tlsHost" "$tls_host" \
		"host" "$host" "path" "${path:-/}" "pathType" "${path_type:-Prefix}" "service" "$backend_svc" "port" "$backend_port"
	[[ -n "$name" && "$name" != "-" && -n "$tls_secret" && -n "$backend_svc" ]]
}

_s3_verify_deploy3_from_body() {
	local body="$1" name selector
	name=$(vl_jq_meta_from_body "$body" "name")
	[[ -z "$name" ]] && name="$DEPLOYMENT_3_NAME"
	selector=$(_s3_dep_selector_from_body "$body")
	_s3_print_get_kv "name" "$name" "selector" "$selector"
	[[ -n "$name" && "$name" != "-" && -n "$selector" && "$selector" != "{}" && "$selector" != "-" ]]
}

_s3_verify_service3_from_body() {
	local body="$1" name svc_type cluster_ip selector
	name=$(_s3_svc_name_from_body "$body")
	[[ -z "$name" ]] && name="$SERVICE_3_NAME"
	svc_type=$(_s3_svc_type_from_body "$body")
	cluster_ip=$(_s3_svc_clusterip_from_body "$body")
	selector=$(_s3_svc_selector_from_body "$body")
	_s3_print_get_kv "name" "$name" "type" "$svc_type" "clusterIP" "$cluster_ip" "podSelector" "$selector"
	[[ -n "$name" && "$name" != "-" && -n "$svc_type" && "$svc_type" != "-" ]]
}

_s3_np_match_labels() {
	echo "$1" | jq -c '.matchLabels // {}' 2>/dev/null
}

_s3_np_app_matches() {
	local labels_json="$1" expected_app="$2"
	[[ "$(echo "$labels_json" | jq -r '.app // empty' 2>/dev/null)" == "$expected_app" ]]
}

_s3_np_port_line() {
	local policy_json="$1" rule_key="$2" port proto
	port=$(echo "$policy_json" | jq -r ".spec.${rule_key}[0].ports[0].port // empty" 2>/dev/null)
	proto=$(echo "$policy_json" | jq -r ".spec.${rule_key}[0].ports[0].protocol // \"TCP\"" 2>/dev/null)
	[[ -n "$port" && "$port" != "null" ]] && printf '%s/%s' "$port" "$proto" || printf '-'
}

_s3_np_check_policy() {
	local policy="$1" exp_name="$2" pod_app="$3" peer_app="$4" rule_key="$5"
	local -n _name="$6" _pod_sel="$7" _peer_sel="$8" _port="$9" _ok="${10}"
	_name=""; _pod_sel="{}"; _peer_sel="{}"; _port="-"; _ok=false
	[[ -n "$policy" ]] || return 0
	_name=$(echo "$policy" | jq -r '.metadata.name // empty' 2>/dev/null)
	_pod_sel=$(_s3_np_match_labels "$(echo "$policy" | jq -c '.spec.podSelector // {}' 2>/dev/null)")
	if [[ "$rule_key" == "ingress" ]]; then
		_peer_sel=$(_s3_np_match_labels "$(echo "$policy" | jq -c '.spec.ingress[0].from[0].podSelector // {}' 2>/dev/null)")
	else
		_peer_sel=$(_s3_np_match_labels "$(echo "$policy" | jq -c '.spec.egress[0].to[0].podSelector // {}' 2>/dev/null)")
	fi
	_port=$(_s3_np_port_line "$policy" "$rule_key")
	_ok=true
	[[ "$_name" == "$exp_name" ]] || _ok=false
	_s3_np_app_matches "$_pod_sel" "$pod_app" || _ok=false
	_s3_np_app_matches "$_peer_sel" "$peer_app" || _ok=false
	[[ "$_port" == "80/TCP" ]] || _ok=false
}

_s3_verify_networkpolicies() {
	local body="$1" np_items ing egr
	local ing_name="" ing_pod_sel="{}" ing_from="{}" ing_port="" ing_ok=false
	local egr_name="" egr_pod_sel="{}" egr_to="{}" egr_port="" egr_ok=false
	np_items=$(echo "$body" | jq -c '.data.items // .data.data.items // .data // []' 2>/dev/null)
	[[ -n "$np_items" && "$np_items" != "null" && "$np_items" != "[]" ]] || np_items="[]"
	ing=$(echo "$np_items" | jq -c --arg n "$NETWORK_POLICY_INGRESS_NAME" '.[] | select(.metadata.name==$n)' 2>/dev/null)
	egr=$(echo "$np_items" | jq -c --arg n "$NETWORK_POLICY_EGRESS_NAME" '.[] | select(.metadata.name==$n)' 2>/dev/null)
	_s3_np_check_policy "$ing" "$NETWORK_POLICY_INGRESS_NAME" "$DEPLOYMENT_1_NAME" "$DEPLOYMENT_3_NAME" "ingress" \
		ing_name ing_pod_sel ing_from ing_port ing_ok
	_s3_np_check_policy "$egr" "$NETWORK_POLICY_EGRESS_NAME" "$DEPLOYMENT_1_NAME" "$DEPLOYMENT_2_NAME" "egress" \
		egr_name egr_pod_sel egr_to egr_port egr_ok
	echo "  📄 GET 결과"
	_s3_print_np_policy_block "📥 Ingress Policy" "$ing_name" "$ing_pod_sel" "allowedFrom" "$ing_from" "$ing_port" \
		"$([[ "$ing_ok" == true ]] && echo PASS || echo FAIL)"
	_s3_print_np_policy_block "📤 Egress Policy" "$egr_name" "$egr_pod_sel" "allowedTo" "$egr_to" "$egr_port" \
		"$([[ "$egr_ok" == true ]] && echo PASS || echo FAIL)"
	[[ "$ing_ok" == true && "$egr_ok" == true ]]
}

# =============================================================================
# 시나리오 본문
# =============================================================================

scenario_3_network_resources_create() {
	local scenario_name="3. 네트워킹 및 서비스 자동화"
	start_scenario_common "$scenario_name" "scenario_3_create" "create"
	start_create_scenario_resources "$scenario_name" "bqa-s3"

	viola_tc_report_begin scenario_3 || return $?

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

	# 1. Deployment 2개 생성 및 Pod 확인
	vl_log_phase_header "1.(INT-VLA-031) nginx Deployment 생성"
	if _s3_do_post "1-1. [AT-VLA-S03-001] Deployment 1 생성 (POST)" "$post_deploy_ep" \
		"$TEMPLATE_DIR/deployment1.json" "DEPLOYMENT_1" "$DEPLOYMENT_1_NAME"; then dep1_post=true
	else dep1_fail_code="$S3_LAST_FAIL_CODE"; fi
	echo ""
	if _s3_do_post "1-2. [AT-VLA-S03-001] Deployment 2 생성 (POST)" "$post_deploy_ep" \
		"$TEMPLATE_DIR/deployment2.json" "DEPLOYMENT_2" "$DEPLOYMENT_2_NAME"; then dep2_post=true
	else dep2_fail_code="$S3_LAST_FAIL_CODE"; fi
	echo ""
	if _s3_verify_multi_deployments "1-3. [AT-VLA-S03-002] Deployment 목록 확인 (GET)" \
		"$DEPLOYMENT_1_NAME" "$DEPLOYMENT_2_NAME"; then dep_list_get=true; fi
	echo ""
	if _s3_do_get_verify "1-4. [AT-VLA-S03-003] Deployment Pod 확인 (GET)" \
		"/multi-cluster/pods" "_s3_verify_dep12_pods" "Deployment Pod 확인 실패" 10 \
		"Pod가 Running 상태가 될 때까지 최대 10초 대기 중..."; then pods_pair=true; fi
	echo ""
	[[ "$dep1_post" == true && "$dep2_post" == true && "$dep_list_get" == true && "$pods_pair" == true ]] && stage1_ok=true
	_s3_finish_stage stage1_ok "1" "1.(INT-VLA-031) nginx Deployment 생성" \
		"$S3_GET_HTTP" "$dep1_fail_code" "$dep2_fail_code"

	# 2. Service 2개 생성 및 목록 확인
	vl_log_phase_header "2.(INT-VLA-032) nginx Service를 NodePort 타입으로 생성"
	if _s3_do_service_post "2-1. [AT-VLA-S03-004] Service 1 생성 (POST)" \
		"$TEMPLATE_DIR/service1.json" "SERVICE_1" "$SERVICE_1_NAME" "NODE_PORT_1"; then svc1_post=true
	else svc1_fail_code="$S3_LAST_FAIL_CODE"; fi
	echo ""
	if _s3_do_service_post "2-2. [AT-VLA-S03-004] Service 2 생성 (POST)" \
		"$TEMPLATE_DIR/service2.json" "SERVICE_2" "$SERVICE_2_NAME" "NODE_PORT_2"; then svc2_post=true
	else svc2_fail_code="$S3_LAST_FAIL_CODE"; fi
	echo ""
	if _s3_verify_multi_services "2-3. [AT-VLA-S03-005] Service 목록 확인 (GET)" \
		"$SERVICE_1_NAME" "$SERVICE_2_NAME"; then svc_list_get=true; fi
	echo ""
	[[ "$svc1_post" == true && "$svc2_post" == true && "$svc_list_get" == true ]] && stage2_ok=true
	_s3_finish_stage stage2_ok "2" "2.(INT-VLA-032) nginx Service를 NodePort 타입으로 생성" \
		"$S3_GET_HTTP" "$svc1_fail_code" "$svc2_fail_code"

	# 3. TLS Secret 생성 및 확인
	vl_log_phase_header "3.(INT-VLA-035) Ingress HTTPS 접근을 위한 TLS Secret 생성"
	if _s3_do_post "3-1. [AT-VLA-S03-007] TLS Secret 생성 (POST)" "$post_secret_ep" \
		"$TEMPLATE_DIR/k8s_secret_tls.json" "SECRET" "$SECRET_NAME"; then secret_post=true
	else secret_fail_code="$S3_LAST_FAIL_CODE"; fi
	echo ""
	if _s3_do_get_verify "3-2. [AT-VLA-S03-008] TLS Secret 확인 (GET)" \
		"/namespaces/$NAMESPACE/secrets/$SECRET_NAME" "_s3_verify_secret_tls"; then secret_get=true; fi
	echo ""
	[[ "$secret_post" == true && "$secret_get" == true ]] && stage3_ok=true
	_s3_finish_stage stage3_ok "3" "3.(INT-VLA-035) Ingress HTTPS 접근을 위한 TLS Secret 생성" \
		"$S3_GET_HTTP" "$secret_fail_code"

	# 4. Ingress 생성 및 확인
	vl_log_phase_header "4.(INT-VLA-036) Ingress 리소스에 Secret 적용 및 생성"
	if _s3_do_post "4-1. [AT-VLA-S03-009] Ingress 생성 (POST)" "$post_ingress_ep" \
		"$TEMPLATE_DIR/ingress.json" "INGRESS" "$INGRESS_NAME"; then ingress_post=true
	else ingress_fail_code="$S3_LAST_FAIL_CODE"; fi
	echo ""
	if _s3_do_get_verify "4-2. [AT-VLA-S03-010] Ingress 확인 (GET)" \
		"/namespaces/$NAMESPACE/ingresses/$INGRESS_NAME" "_s3_verify_ingress"; then ingress_get=true; fi
	echo ""
	[[ "$ingress_post" == true && "$ingress_get" == true ]] && stage4_ok=true
	_s3_finish_stage stage4_ok "4" "4.(INT-VLA-036) Ingress 리소스에 Secret 적용 및 생성" \
		"$S3_GET_HTTP" "$ingress_fail_code"

	# 5. Deployment/Service 추가 생성 (NetworkPolicy 테스트용)
	vl_log_phase_header "5.(INT-VLA-039) NetworkPolicy 테스트를 위한 Deployment, Network 추가 생성"
	if _s3_do_post "5-1. [AT-VLA-S03-012] Deployment 생성 3 (POST)" "$post_deploy_ep" \
		"$TEMPLATE_DIR/deployment3.json" "DEPLOYMENT_3" "$DEPLOYMENT_3_NAME"; then dep3_post=true
	else dep3_fail_code="$S3_LAST_FAIL_CODE"; fi
	echo ""
	if _s3_do_get_verify "5-2. [AT-VLA-S03-013] Deployment 확인 (GET)" \
		"/namespaces/$NAMESPACE/deployments/$DEPLOYMENT_3_NAME" "_s3_verify_deploy3_from_body"; then dep3_get=true; fi
	echo ""
	if _s3_do_get_verify "5-3. [AT-VLA-S03-014] Deployment 파드 확인 (GET)" \
		"/multi-cluster/pods" "_s3_verify_dep3_pod" "Deployment 3 파드 확인 실패" 10 \
		"Pod가 Running 상태가 될 때까지 최대 10초 대기 중..."; then pod3_ok=true; fi
	echo ""
	if _s3_do_service_post "5-4. [AT-VLA-S03-015] Service(NodePort) 생성 3 (POST)" \
		"$TEMPLATE_DIR/service3.json" "SERVICE_3" "$SERVICE_3_NAME" "NODE_PORT_3"; then svc3_post=true
	else svc3_fail_code="$S3_LAST_FAIL_CODE"; fi
	echo ""
	if _s3_do_get_verify "5-5. [AT-VLA-S03-016] Service 확인 (GET)" \
		"/namespaces/$NAMESPACE/services/$SERVICE_3_NAME" "_s3_verify_service3_from_body"; then svc3_get=true; fi
	echo ""
	[[ "$dep3_post" == true && "$dep3_get" == true && "$pod3_ok" == true \
		&& "$svc3_post" == true && "$svc3_get" == true ]] && stage5_ok=true
	_s3_finish_stage stage5_ok "5" "5.(INT-VLA-039) NetworkPolicy 테스트를 위한 Deployment, Network 추가 생성" \
		"$S3_GET_HTTP" "$dep3_fail_code" "$svc3_fail_code"

	# 6. NetworkPolicy 생성 및 목록 확인
	vl_log_phase_header "6.(INT-VLA-040, INT-VLA-041) NetworkPolicy 생성 - Ingress, Egress 생성"
	if _s3_do_post "6-1. [AT-VLA-S03-017] NetworkPolicy 생성 - Ingress 생성 (POST)" "$post_np_ep" \
		"$TEMPLATE_DIR/networkpolicy_ingress.json" "NETWORK_POLICY_INGRESS" "$NETWORK_POLICY_INGRESS_NAME"; then np_ing_post=true
	else np_ing_fail_code="$S3_LAST_FAIL_CODE"; fi
	echo ""
	if _s3_do_post "6-2. [AT-VLA-S03-019] NetworkPolicy 생성 - Egress 생성 (POST)" "$post_np_ep" \
		"$TEMPLATE_DIR/networkpolicy_egress.json" "NETWORK_POLICY_EGRESS" "$NETWORK_POLICY_EGRESS_NAME"; then np_egr_post=true
	else np_egr_fail_code="$S3_LAST_FAIL_CODE"; fi
	echo ""
	((step_count++))
	local step_np_get="6-3. [AT-VLA-S03-018] [AT-VLA-S03-020] NetworkPolicy 목록 확인 (GET)"
	vl_log_step_begin "$step_np_get"
	_s3_api_get "/namespaces/$NAMESPACE/networkpolicies" "$step_np_get"
	if api_response_body_success "$S3_GET_BODY" && _s3_verify_networkpolicies "$S3_GET_BODY"; then
		np_list_get=true
		_s3_finalize_np_list_step "$step_np_get" true "$S3_GET_HTTP" ""
	else
		_s3_finalize_np_list_step "$step_np_get" false "$S3_GET_HTTP" "$S3_GET_BODY"
	fi
	echo ""
	[[ "$np_ing_post" == true && "$np_egr_post" == true && "$np_list_get" == true ]] && stage6_ok=true
	_s3_finish_stage stage6_ok "6" "6.(INT-VLA-040, INT-VLA-041) NetworkPolicy 생성 - Ingress, Egress 생성" \
		"$S3_GET_HTTP" "$np_ing_fail_code" "$np_egr_fail_code"

	# 시나리오 종료 및 요약
	local total_stages=6 success_stages=0
	[[ "$stage1_ok" == true ]] && ((success_stages++))
	[[ "$stage2_ok" == true ]] && ((success_stages++))
	[[ "$stage3_ok" == true ]] && ((success_stages++))
	[[ "$stage4_ok" == true ]] && ((success_stages++))
	[[ "$stage5_ok" == true ]] && ((success_stages++))
	[[ "$stage6_ok" == true ]] && ((success_stages++))
	local failure_stages=$((total_stages - success_stages))
	local scenario_duration _success=0
	scenario_duration=$(end_scenario_timer "$scenario_name")
	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$success_stages" "$failure_stages"
	[[ $failure_count -eq 0 ]] && _success=1
	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}
