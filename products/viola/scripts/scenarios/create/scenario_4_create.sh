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
# 시나리오 4 공통 헬퍼 (scenario_3 패턴)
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

_s4_api_get() {
	local endpoint="$1" label="$2"
	local resp
	resp=$(api_get_with_status "$endpoint" "$label")
	parse_api_response "$resp"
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

_s4_do_post() {
	local step_name="$1" endpoint="$2" template_file="$3"
	local resource_type="$4" resource_name="$5"
	((step_count++))
	vl_log_step_begin "$step_name"
	local ts payload
	ts=$(_s4_ts)
	payload=$(envsubst < "$template_file")
	if call_api_post_with_parsing "$endpoint" "$payload" "$step_name" "$resource_type" "$resource_name"; then
		s4_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$ts"
		return 0
	fi
	((failure_count++))
	record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	s4_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
	S4_LAST_FAIL_CODE="$LAST_FAILURE_HTTP_CODE"
	return 1
}

_s4_do_get_verify() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	local failure_msg="${4:-GET 실패}"
	((step_count++))
	vl_log_step_begin "$step_name"
	S4_VERIFY_ERR=""
	_s4_api_get "$endpoint" "$step_name"
	if api_response_body_success "$S4_GET_BODY" && "$verify_fn" "$S4_GET_BODY"; then
		_s4_finalize_step "$step_name" true "$S4_GET_HTTP" ""
		return 0
	fi
	local err="${S4_VERIFY_ERR:-$failure_msg}"
	if ! api_response_body_success "$S4_GET_BODY"; then
		err=$(echo "$S4_GET_BODY" | head -c 300)
	fi
	_s4_finalize_step "$step_name" false "$S4_GET_HTTP" "$err"
	return 1
}

_s4_do_get_verify_wait() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	local wait_secs="${4:-10}" wait_msg="${5:-pod running을 위해 10초 대기합니다..}"
	local failure_msg="${6:-GET 실패}"
	((step_count++))
	vl_log_step_open_wait "$step_name" "$wait_msg" "$wait_secs"
	S4_VERIFY_ERR=""
	_s4_api_get "$endpoint" "$step_name"
	if api_response_body_success "$S4_GET_BODY" && "$verify_fn" "$S4_GET_BODY"; then
		_s4_finalize_step "$step_name" true "$S4_GET_HTTP" ""
		return 0
	fi
	local err="${S4_VERIFY_ERR:-$failure_msg}"
	if ! api_response_body_success "$S4_GET_BODY"; then
		err=$(echo "$S4_GET_BODY" | head -c 300)
	fi
	_s4_finalize_step "$step_name" false "$S4_GET_HTTP" "$err"
	return 1
}

_s4_finish_stage() {
	local -n _ok_ref="$1"
	local stage_num="$2"
	echo ""
	if [[ "$_ok_ref" == true ]]; then
		vl_log_phase_pass "$stage_num"
	else
		vl_log_phase_fail "$stage_num"
	fi
	vl_log_phase_sep
}

_s4_verify_criticalpoint() {
	local body="$1"
	print_criticalpoint_details_from_body "$body" "$CRITICAL_POINT_NAME" "$NAMESPACE"
}

_s4_verify_deployment() {
	local body="$1"
	print_deployment_details_from_body "$body" "1"
}

_s4_verify_deployment_pod() {
	local body="$1"
	local pods pod_json
	pods=$(echo "$body" | jq -r '.data // empty' 2>/dev/null)
	[[ -z "$pods" || "$pods" == "null" ]] && { S4_VERIFY_ERR="Deployment 파드 미발견"; return 1; }
	pod_json=$(find_pod_json_for_deployment "$pods" "$DEPLOYMENT_NAME" "$S4_DEPLOY_APP_LABEL")
	[[ -z "$pod_json" ]] && { S4_VERIFY_ERR="Deployment 파드 미발견"; return 1; }
	print_pod_details_with_enrichment "$pod_json"
	if [[ "$LAST_POD_STATUS" == "Running" ]]; then
		return 0
	fi
	S4_VERIFY_ERR="Deployment 파드가 Running 아님 (status=$LAST_POD_STATUS)"
	return 1
}

_s4_verify_hpa() {
	local body="$1"
	print_hpa_details_and_check "$body"
	local rc=$?
	if [[ $rc -ne 0 ]]; then
		local conditions able_status active_status
		conditions=$(echo "$body" | jq -c '.data.data.status.conditions // .data.status.conditions // []' 2>/dev/null)
		able_status=$(echo "$conditions" | jq -r '[ .[] | select(.type=="AbleToScale") ][0].status // ""')
		active_status=$(echo "$conditions" | jq -r '[ .[] | select(.type=="ScalingActive") ][0].status // ""')
		S4_VERIFY_ERR="AbleToScale=${able_status:-undefined}, ScalingActive=${active_status:-undefined}"
	fi
	return $rc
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

	local post_cp_ep="/namespaces/$NAMESPACE/criticalpoints"
	local post_dep_ep="/namespaces/$NAMESPACE/deployments"
	local post_hpa_ep="/namespaces/$NAMESPACE/horizontalpodautoscalers"

	local cp_post=false cp_get=false
	local dep_post=false dep_get=false pods_ok=false
	local hpa_post=false hpa_get=false
	local stage1_ok=false stage2_ok=false stage3_ok=false

	# -------------------------------------------------------------------------
	# 1. CriticalPoint 생성 및 확인 (INT-VLA-045)
	# -------------------------------------------------------------------------
	vl_log_phase_header "1.(INT-VLA-045) 임계치 설정"

	if _s4_do_post "1-1. [AT-VLA-S04-001] CriticalPoint 생성 (post)" "$post_cp_ep" \
		"$TEMPLATE_DIR/criticalpoints.json" "CRITICAL_POINT" "$CRITICAL_POINT_NAME"; then
		cp_post=true
	fi
	echo ""

	if _s4_do_get_verify "1-2. [AT-VLA-S04-002] CriticalPoint 확인 (get)" \
		"/namespaces/$NAMESPACE/criticalpoints/$CRITICAL_POINT_NAME" "_s4_verify_criticalpoint"; then
		cp_get=true
	fi

	[[ "$cp_post" == true && "$cp_get" == true ]] && stage1_ok=true
	_s4_finish_stage stage1_ok "1"

	# -------------------------------------------------------------------------
	# 2. Deployment 생성 및 확인 (INT-VLA-047) — HPA scaleTargetRef 선행
	# -------------------------------------------------------------------------
	vl_log_phase_header "2.(INT-VLA-047) Deployment 대상 생성"

	if _s4_do_post "2-1. [AT-VLA-S04-005] Deployment 생성 (post)" "$post_dep_ep" \
		"$TEMPLATE_DIR/deployment1.json" "DEPLOYMENT" "$DEPLOYMENT_NAME"; then
		dep_post=true
	fi
	echo ""

	if _s4_do_get_verify "2-2. [AT-VLA-S04-006] Deployment 확인 (get)" \
		"/namespaces/$NAMESPACE/deployments/$DEPLOYMENT_NAME" "_s4_verify_deployment"; then
		dep_get=true
	fi
	echo ""

	if _s4_do_get_verify_wait "2-3. [AT-VLA-S04-007] Deployment 파드 확인 (get)" \
		"/multi-cluster/pods" "_s4_verify_deployment_pod" \
		"$S4_POD_WAIT_SEC" "pod running을 위해 ${S4_POD_WAIT_SEC}초 대기합니다.." "Deployment 파드 확인 실패"; then
		pods_ok=true
	fi

	[[ "$dep_post" == true && "$dep_get" == true && "$pods_ok" == true ]] && stage2_ok=true
	_s4_finish_stage stage2_ok "2"

	# -------------------------------------------------------------------------
	# 3. HPA 생성 및 확인 (INT-VLA-046)
	# -------------------------------------------------------------------------
	vl_log_phase_header "3.(INT-VLA-046) AutoScaling HPA 리소스 생성"

	if _s4_do_post "3-1. [AT-VLA-S04-003] HPA 생성 (post)" "$post_hpa_ep" \
		"$TEMPLATE_DIR/hpa.json" "HPA" "$HPA_NAME"; then
		hpa_post=true
	fi
	echo ""

	if _s4_do_get_verify_wait "3-2. [AT-VLA-S04-004] HPA 확인 (get)" \
		"/namespaces/$NAMESPACE/horizontalpodautoscalers/$HPA_NAME" "_s4_verify_hpa" \
		"$S4_HPA_WAIT_SEC" "HPA 생성 후 HPA 활성화를 위해 ${S4_HPA_WAIT_SEC}초 대기합니다.." "HPA 확인 실패"; then
		hpa_get=true
	fi

	[[ "$hpa_post" == true && "$hpa_get" == true ]] && stage3_ok=true
	_s4_finish_stage stage3_ok "3"

	# -------------------------------------------------------------------------
	# 시나리오 종료 및 요약
	# -------------------------------------------------------------------------
	local total_stages=3 success_stages=0
	[[ "$stage1_ok" == true ]] && ((success_stages++))
	[[ "$stage2_ok" == true ]] && ((success_stages++))
	[[ "$stage3_ok" == true ]] && ((success_stages++))
	local failure_stages=$((total_stages - success_stages))
	local scenario_duration
	scenario_duration=$(end_scenario_timer "$scenario_name")

	echo ""
	ui_divider thin "${VL_LOG_PHASE_DIVIDER_WIDTH:-100}"
	echo "✅ 생성된 리소스들:"
	echo " * Deployment: $DEPLOYMENT_NAME"
	echo " * HPA: $HPA_NAME"
	echo " * CriticalPoint: $CRITICAL_POINT_NAME"

	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$success_stages" "$failure_stages"

	local _success=0
	[[ $failure_count -eq 0 ]] && _success=1

	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}