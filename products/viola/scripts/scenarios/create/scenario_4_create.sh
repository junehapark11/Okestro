#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 4: HPA 오토스케일링 + CriticalPoint 자동화
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

TEMPLATE_DIR="$PROJECT_ROOT/templates/s4"
S4_POD_WAIT_SEC="${S4_POD_WAIT_SEC:-10}"
S4_HPA_WAIT_SEC="${S4_HPA_WAIT_SEC:-120}"
S4_DEPLOY_APP_LABEL="${S4_DEPLOY_APP_LABEL:-autoscale}"

# -----------------------------------------------------------------------------
# Step 기록 · API
# -----------------------------------------------------------------------------

s4_record_step_result() {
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

_s4_ts() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

_s4_jq() { echo "$1" | jq -r "$2" 2>/dev/null; }
_s4_jqc() { echo "$1" | jq -c "$2" 2>/dev/null; }

_s4_coalesce() {
	local v="$1"
	if [[ -n "$v" && "$v" != "null" ]]; then
		printf '%s' "$v"
	else
		printf '%s' "${2:-}"
	fi
}

_s4_api_get() {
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
	S4_GET_HTTP="$API_PARSE_HTTP_CODE"
	S4_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

_s4_finalize_step() {
	local step_name="$1" ok="$2" http_code="$3" err_msg="$4"
	local ts
	ts=$(_s4_ts)
	if [[ "$ok" == true ]]; then
		s4_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
		return 0
	fi
	((failure_count++))
	record_failure "$step_name" "$http_code" "$err_msg"
	s4_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$err_msg" "$ts"
	return 1
}

_s4_eval_get_verify() {
	local step_name="$1" verify_fn="$2" failure_msg="${3:-GET 실패}"
	S4_VERIFY_ERR=""
	if api_response_body_success "$S4_GET_BODY" && "$verify_fn" "$S4_GET_BODY"; then
		_s4_finalize_step "$step_name" true "$S4_GET_HTTP" ""
		return 0
	fi
	local err="${S4_VERIFY_ERR:-$failure_msg}"
	if ! api_response_body_success "$S4_GET_BODY"; then
		err=$(printf '%s' "$S4_GET_BODY" | head -c 300)
	fi
	_s4_finalize_step "$step_name" false "$S4_GET_HTTP" "$err"
}

_s4_do_post() {
	local step_name="$1" endpoint="$2" template_file="$3"
	local resource_type="$4" resource_name="$5" payload
	((step_count++))
	vl_log_step_begin "$step_name"
	payload=$(envsubst < "$template_file")
	if call_api_post_with_parsing "$endpoint" "$payload" "$step_name" "$resource_type" "$resource_name"; then
		_s4_finalize_step "$step_name" true "$LAST_HTTP_CODE" ""
		return 0
	fi
	_s4_finalize_step "$step_name" false "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
}

_s4_do_get_verify() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	((step_count++))
	vl_log_step_begin "$step_name"
	_s4_api_get "$endpoint" "$step_name"
	_s4_eval_get_verify "$step_name" "$verify_fn" "${4:-GET 실패}"
}

_s4_do_get_verify_wait() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	local wait_secs="${4:-0}" wait_msg="${5:-}" failure_msg="${6:-GET 실패}"
	((step_count++))
	vl_log_step_open_wait "$step_name" "$wait_msg" "$wait_secs"
	_s4_api_get "$endpoint" "$step_name"
	_s4_eval_get_verify "$step_name" "$verify_fn" "$failure_msg"
}

_s4_finish_stage() {
	local -n _ok_ref="$1"
	echo ""
	if [[ "$_ok_ref" == true ]]; then
		vl_log_phase_pass
	else
		vl_log_phase_fail
	fi
}

# -----------------------------------------------------------------------------
# GET 출력
# -----------------------------------------------------------------------------

_s4_empty_dash() {
	local v="$1"
	if [[ -n "$v" && "$v" != "null" ]]; then
		printf '%s' "$v"
	else
		printf '-'
	fi
}

_s4_print_get_kv() {
	echo "  📄 GET 결과"
	while (( $# >= 2 )); do
		viola_api_kv_line "$1" "$(_s4_empty_dash "$2")"
		shift 2
	done
	echo ""
}

_s4_table_row() {
	local fmt="" w v
	local -a vals=()
	while (( $# >= 2 )); do
		w="$1"; v="$2"; shift 2
		fmt+='%-*s '
		vals+=("$w" "$v")
	done
	printf "     ${fmt% }\n" "${vals[@]}"
}

_s4_hpa_pct() {
	local v="$1"
	[[ -z "$v" || "$v" == "null" ]] && { printf '-'; return; }
	[[ "$v" == *% ]] && { printf '%s' "$v"; return; }
	printf '%s%%' "$v"
}

_s4_print_hpa_metrics() {
	local spec_metrics="$1" current_metrics="$2" m_name m_target cur_val
	echo "     ▪ Metrics"
	_s4_table_row 20 "Resource" 11 "Target" 11 "Current"
	_s4_table_row 20 "--------------------" 11 "-----------" 11 "-----------"
	[[ -z "$spec_metrics" || "$spec_metrics" == "null" ]] && { echo ""; return; }
	while IFS=$'\t' read -r m_name m_target; do
		[[ -z "$m_name" ]] && continue
		cur_val=$(echo "$current_metrics" | jq -r --arg n "$m_name" \
			'[ .[] | select(.resource.name==$n) | (.resource.current.averageUtilization // .resource.current.averageValue // empty) ][0] // empty' 2>/dev/null)
		_s4_table_row 20 "$m_name" 11 "$(_s4_hpa_pct "$m_target")" 11 "$(_s4_hpa_pct "$cur_val")"
	done < <(echo "$spec_metrics" | jq -r '.[] | [.resource.name // empty, (.resource.target.averageUtilization // .resource.target.averageValue // empty)] | @tsv' 2>/dev/null)
	echo ""
}

_s4_print_hpa_conditions() {
	local conditions="$1" c_type c_status c_reason
	echo "     ▪ Conditions"
	_s4_table_row 20 "Type" 11 "Status" 20 "Reason"
	_s4_table_row 20 "--------------------" 11 "-----------" 20 "--------------------"
	[[ -z "$conditions" || "$conditions" == "null" ]] && { echo ""; return; }
	while IFS=$'\t' read -r c_type c_status c_reason; do
		[[ -z "$c_type" ]] && continue
		_s4_table_row 20 "$c_type" 11 "$c_status" 20 "$c_reason"
	done < <(echo "$conditions" | jq -r '.[] | [.type // empty, .status // empty, .reason // "-"] | @tsv' 2>/dev/null)
	echo ""
}

# -----------------------------------------------------------------------------
# GET 검증
# -----------------------------------------------------------------------------

_s4_verify_criticalpoint() {
	local body="$1" name ns rtype operator threshold
	name=$(_s4_coalesce "$(_s4_jq "$body" '.data.data.ruleName // .data.ruleName // .data.data.metadata.name // .data.metadata.name // empty')" "$CRITICAL_POINT_NAME")
	ns=$(_s4_coalesce "$(_s4_jq "$body" '.data.data.namespace // .data.namespace // empty')" "$NAMESPACE")
	rtype=$(_s4_jq "$body" '.data.data.type // .data.type // empty')
	operator=$(_s4_jq "$body" '.data.data.inequality // .data.inequality // empty')
	threshold=$(_s4_jq "$body" '.data.data.thresholdValue // .data.thresholdValue // empty')
	_s4_print_get_kv "name" "$name" "namespace" "$ns" "resourceType" "$rtype" "operator" "$operator" "threshold" "$threshold"
	[[ -n "$name" && "$name" != "-" && -n "$rtype" && "$rtype" != "-" && -n "$operator" && "$operator" != "-" && -n "$threshold" && "$threshold" != "-" ]]
}

_s4_verify_deployment() {
	local body="$1" name selector
	name=$(_s4_coalesce "$(vl_jq_meta_from_body "$body" "name")" "$DEPLOYMENT_NAME")
	selector=$(_s4_jqc "$body" '.data.data.spec.selector // .data.spec.selector // .result.data.spec.selector // empty')
	_s4_print_get_kv "name" "$name" "selector" "$selector"
	[[ -n "$name" && "$name" != "-" && -n "$selector" && "$selector" != "{}" && "$selector" != "-" ]]
}

_s4_pod_app_label() {
	local pod_json="$1" name="$2" app_label app_d q
	app_label=$(_s4_jq "$pod_json" '.labels.app // .metadata.labels.app // empty')
	if [[ -z "$app_label" || "$app_label" == "null" ]]; then
		app_label=$(_s4_jq "$pod_json" 'try ([.labels[]? | select(test("^app=")) | split("=")[1]][0] // empty) catch empty')
	fi
	if [[ -z "$app_label" || "$app_label" == "null" ]] && [[ -n "$name" ]]; then
		q="${VL_API_PRINT_QUIET:-}"
		VL_API_PRINT_QUIET=1
		parse_api_response "$(api_get_with_status "/namespaces/$NAMESPACE/pods/$name" "Pod 상세 조회")"
		[[ -n "$q" ]] && VL_API_PRINT_QUIET="$q" || unset VL_API_PRINT_QUIET
		app_d=$(_s4_jq "$API_PARSE_RESPONSE_BODY" '.data.data.metadata.labels.app // .data.metadata.labels.app // .value.metadata.labels.app // empty')
		app_label=$(_s4_coalesce "$app_d" "$app_label")
	fi
	printf '%s' "$app_label"
}

_s4_verify_deployment_pod() {
	local body="$1" pods pod_json name status app_label
	pods=$(_s4_jqc "$body" '.data // empty')
	[[ -z "$pods" || "$pods" == "null" ]] && { S4_VERIFY_ERR="Deployment 파드 미발견"; return 1; }
	pod_json=$(find_pod_json_for_deployment "$pods" "$DEPLOYMENT_NAME" "$S4_DEPLOY_APP_LABEL")
	[[ -z "$pod_json" ]] && { S4_VERIFY_ERR="Deployment 파드 미발견"; return 1; }
	name=$(_s4_jq "$pod_json" '.name // empty')
	status=$(_s4_jq "$pod_json" '.phase // .status // "Unknown"')
	app_label=$(_s4_pod_app_label "$pod_json" "$name")
	export LAST_POD_STATUS="$status"
	# KV 출력 순서를 label(app) → status 로 맞춤
	_s4_print_get_kv "name" "$name" "label(app)" "$app_label" "status" "$status"
	[[ "$status" == "Running" ]] && return 0
	S4_VERIFY_ERR="Deployment 파드가 Running 아님 (status=$status)"
	return 1
}

_s4_verify_hpa() {
	local body="$1" name ns target min_r max_r cur_r des_r
	local spec_metrics current_metrics conditions able_status active_status
	name=$(_s4_coalesce "$(vl_jq_meta_from_body "$body" "name")" "$HPA_NAME")
	ns=$(_s4_coalesce "$(_s4_jq "$body" '.data.data.metadata.namespace // .data.metadata.namespace // .result.data.metadata.namespace // empty')" "$NAMESPACE")
	target=$(_s4_coalesce "$(_s4_jq "$body" '.data.data.spec.scaleTargetRef.name // .data.spec.scaleTargetRef.name // empty')" "$DEPLOYMENT_NAME")
	min_r=$(_s4_jq "$body" '.data.data.spec.minReplicas // .data.spec.minReplicas // 1')
	max_r=$(_s4_jq "$body" '.data.data.spec.maxReplicas // .data.spec.maxReplicas // 10')
	cur_r=$(_s4_jq "$body" '.data.data.status.currentReplicas // .data.status.currentReplicas // 1')
	des_r=$(_s4_jq "$body" '.data.data.status.desiredReplicas // .data.status.desiredReplicas // 1')
	_s4_print_get_kv "name" "$name" "namespace" "$ns" "target" "$target" \
		"minReplicas" "$min_r" "maxReplicas" "$max_r" \
		"currentReplicas" "$cur_r" "desiredReplicas" "$des_r"

	spec_metrics=$(_s4_jqc "$body" '.data.data.spec.metrics // .data.spec.metrics // .result.data.spec.metrics // []')
	current_metrics=$(_s4_jqc "$body" '.data.data.status.currentMetrics // .data.status.currentMetrics // []')
	_s4_print_hpa_metrics "$spec_metrics" "$current_metrics"

	conditions=$(_s4_jqc "$body" '.data.data.status.conditions // .data.status.conditions // []')
	_s4_print_hpa_conditions "$conditions"

	able_status=$(_s4_jq "$conditions" '[ .[] | select(.type=="AbleToScale") ][0].status // ""')
	active_status=$(_s4_jq "$conditions" '[ .[] | select(.type=="ScalingActive") ][0].status // ""')
	[[ "$able_status" == "True" && "$active_status" == "True" ]] && return 0
	S4_VERIFY_ERR="AbleToScale=${able_status:-undefined}, ScalingActive=${active_status:-undefined}"
	return 1
}

# =============================================================================
# 시나리오 4: HPA 기반 오토스케일링 검증
# =============================================================================

scenario_4_autoscaling_create() {
	local scenario_name="4. HPA 기반 오토스케일링 검증"
	start_scenario_common "$scenario_name" "scenario_4_create" "create"
	start_create_scenario_resources "$scenario_name" "bqa-s4"
	viola_tc_report_begin scenario_4 || return $?

	export IMAGE_NAME="$IMAGE_A"
	export HPA_NAME="$resource_prefix-autoscale"
	export DEPLOYMENT_NAME="$resource_prefix-hpa-deploy"
	export CRITICAL_POINT_NAME="$resource_prefix-critical"

	local cp_post=false cp_get=false
	local dep_post=false dep_get=false pods_ok=false
	local hpa_post=false hpa_get=false
	local stage1_ok=false stage2_ok=false stage3_ok=false
	local total_stages=3 success_stages=0 _ok _success=0 scenario_duration

	# 1. CriticalPoint 생성 및 확인 (INT-VLA-045)
	vl_log_phase_header "1.(INT-VLA-045) 임계치 설정"
	if _s4_do_post "1-1. [AT-VLA-S04-001] 임계치 설정 (POST)" \
		"/namespaces/$NAMESPACE/criticalpoints" \
		"$TEMPLATE_DIR/criticalpoints.json" "CRITICAL_POINT" "$CRITICAL_POINT_NAME"; then
		cp_post=true
	fi
	echo ""
	if _s4_do_get_verify "1-2. [AT-VLA-S04-002] 임계치 확인 (GET)" \
		"/namespaces/$NAMESPACE/criticalpoints/$CRITICAL_POINT_NAME" "_s4_verify_criticalpoint"; then
		cp_get=true
	fi
	[[ "$cp_post" == true && "$cp_get" == true ]] && stage1_ok=true
	_s4_finish_stage stage1_ok

	# 2. Deployment 생성 및 확인 (INT-VLA-047) — HPA scaleTargetRef 선행
	vl_log_phase_header "2.(INT-VLA-047) HPA 대상 Deployment 생성"
	if _s4_do_post "2-1. [AT-VLA-S04-005] HPA 대상 Deployment 생성 (POST)" \
		"/namespaces/$NAMESPACE/deployments" \
		"$TEMPLATE_DIR/deployment1.json" "DEPLOYMENT" "$DEPLOYMENT_NAME"; then
		dep_post=true
	fi
	echo ""
	if _s4_do_get_verify "2-2. [AT-VLA-S04-006] HPA 대상 Deployment 확인 (GET)" \
		"/namespaces/$NAMESPACE/deployments/$DEPLOYMENT_NAME" "_s4_verify_deployment"; then
		dep_get=true
	fi
	echo ""
	if _s4_do_get_verify_wait "2-3. [AT-VLA-S04-007] HPA 대상 Deployment 파드 확인 (GET)" \
		"/multi-cluster/pods" "_s4_verify_deployment_pod" \
		"$S4_POD_WAIT_SEC" "Pod가 Running 상태가 될 때까지 ${S4_POD_WAIT_SEC}초 대기 중..." \
		"Deployment 파드 확인 실패"; then
		pods_ok=true
	fi
	[[ "$dep_post" == true && "$dep_get" == true && "$pods_ok" == true ]] && stage2_ok=true
	_s4_finish_stage stage2_ok

	# 3. HPA 생성 및 확인 (INT-VLA-046)
	vl_log_phase_header "3.(INT-VLA-046) HPA 리소스 생성"
	if _s4_do_post "3-1. [AT-VLA-S04-003] HPA 리소스 생성 (POST)" \
		"/namespaces/$NAMESPACE/horizontalpodautoscalers" \
		"$TEMPLATE_DIR/hpa.json" "HPA" "$HPA_NAME"; then
		hpa_post=true
	fi
	echo ""
	if _s4_do_get_verify_wait "3-2. [AT-VLA-S04-004] HPA 리소스 확인 (GET)" \
		"/namespaces/$NAMESPACE/horizontalpodautoscalers/$HPA_NAME" "_s4_verify_hpa" \
		"$S4_HPA_WAIT_SEC" "HPA 활성화를 위해 ${S4_HPA_WAIT_SEC}초 대기 중..." "HPA 확인 실패"; then
		hpa_get=true
	fi
	[[ "$hpa_post" == true && "$hpa_get" == true ]] && stage3_ok=true
	_s4_finish_stage stage3_ok

	for _ok in "$stage1_ok" "$stage2_ok" "$stage3_ok"; do
		[[ "$_ok" == true ]] && ((success_stages++))
	done
	scenario_duration=$(end_scenario_timer "$scenario_name")
	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$success_stages" "$((total_stages - success_stages))"
	[[ $failure_count -eq 0 ]] && _success=1
	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}
