#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 5: VPA 기반 오토스케일링 검증
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

S5_TEMPLATE_DIR="${S5_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s5}"

S5_POD_WAIT_SEC="${S5_POD_WAIT_SEC:-10}"
S5_VPA_WAIT_SEC="${S5_VPA_WAIT_SEC:-60}"

# -----------------------------------------------------------------------------
# 시나리오 5 공통 헬퍼 (scenario_4 패턴)
# -----------------------------------------------------------------------------

s5_record_step_result() {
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

_s5_ts() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

_s5_api_get() {
	local endpoint="$1" label="$2"
	local resp
	resp=$(api_get_with_status "$endpoint" "$label")
	parse_api_response "$resp"
	S5_GET_HTTP="$API_PARSE_HTTP_CODE"
	S5_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

_s5_finalize_step() {
	local step_name="$1" ok="$2" http_code="$3" err_msg="$4"
	local ts
	ts=$(_s5_ts)
	if [[ "$ok" == true ]]; then
		s5_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
		return 0
	fi
	((failure_count++))
	record_failure "$step_name" "$http_code" "$err_msg"
	s5_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$err_msg" "$ts"
	return 1
}

_s5_do_post() {
	local step_name="$1" endpoint="$2" template_file="$3"
	local resource_type="$4" resource_name="$5"
	((step_count++))
	vl_log_step_begin "$step_name"
	local ts payload
	ts=$(_s5_ts)
	payload=$(envsubst < "$template_file")
	if call_api_post_with_parsing "$endpoint" "$payload" "$step_name" "$resource_type" "$resource_name"; then
		s5_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$ts"
		return 0
	fi
	((failure_count++))
	record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	s5_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
	return 1
}

_s5_do_get_verify() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	local failure_msg="${4:-GET 실패}"
	((step_count++))
	vl_log_step_begin "$step_name"
	S5_VERIFY_ERR=""
	_s5_api_get "$endpoint" "$step_name"
	if [[ "$S5_GET_HTTP" == "200" ]] && api_response_body_success "$S5_GET_BODY" && "$verify_fn" "$S5_GET_BODY"; then
		_s5_finalize_step "$step_name" true "$S5_GET_HTTP" ""
		return 0
	fi
	local err="${S5_VERIFY_ERR:-$failure_msg}"
	if [[ "$S5_GET_HTTP" != "200" ]] || ! api_response_body_success "$S5_GET_BODY"; then
		err=$(echo "$S5_GET_BODY" | head -c 300)
	fi
	_s5_finalize_step "$step_name" false "$S5_GET_HTTP" "$err"
	return 1
}

_s5_do_get_verify_wait() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	local wait_secs="${4:-10}" wait_msg="${5:-pod running을 위해 10초 대기합니다..}"
	local failure_msg="${6:-GET 실패}"
	((step_count++))
	vl_log_step_open_wait "$step_name" "$wait_msg" "$wait_secs"
	S5_VERIFY_ERR=""
	_s5_api_get "$endpoint" "$step_name"
	if [[ "$S5_GET_HTTP" == "200" ]] && api_response_body_success "$S5_GET_BODY" && "$verify_fn" "$S5_GET_BODY"; then
		_s5_finalize_step "$step_name" true "$S5_GET_HTTP" ""
		return 0
	fi
	local err="${S5_VERIFY_ERR:-$failure_msg}"
	if [[ "$S5_GET_HTTP" != "200" ]] || ! api_response_body_success "$S5_GET_BODY"; then
		err=$(echo "$S5_GET_BODY" | head -c 300)
	fi
	_s5_finalize_step "$step_name" false "$S5_GET_HTTP" "$err"
	return 1
}

_s5_finish_stage() {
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

_s5_verify_deployment() {
	local body="$1"
	local dep_name_field dep_selector
	dep_name_field=$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
	dep_selector=$(echo "$body" | jq -c '.data.data.spec.selector // .data.spec.selector // .result.data.spec.selector // empty' 2>/dev/null)
	if [[ -z "$dep_name_field" || "$dep_name_field" == "null" || -z "$dep_selector" || "$dep_selector" == "null" ]]; then
		S5_VERIFY_ERR="Deployment 상세 필드 누락"
		return 1
	fi
	print_deployment_details_from_body "$body" "1"
	return 0
}

_s5_verify_deployment_pod() {
	local body="$1"
	local pods pod_json
	pods=$(echo "$body" | jq -r '.data // empty' 2>/dev/null)
	[[ -z "$pods" || "$pods" == "null" ]] && { S5_VERIFY_ERR="파드 미발견"; return 1; }
	pod_json=$(find_pod_json_for_deployment "$pods" "$S5_VERIFY_DEPLOY_NAME")
	[[ -z "$pod_json" ]] && { S5_VERIFY_ERR="파드 미발견"; return 1; }
	print_pod_details_with_enrichment "$pod_json"
	if [[ "$LAST_POD_STATUS" == "Running" ]]; then
		return 0
	fi
	S5_VERIFY_ERR="파드가 Running 아님 (status=$LAST_POD_STATUS)"
	return 1
}

_s5_verify_vpa() {
	local body="$1"
	print_vpa_details_and_check "$body"
	local rc=$?
	if [[ $rc -ne 0 ]]; then
		local cond_json rec_type_status
		cond_json=$(echo "$body" | jq -c '.data.data.status.conditions // .data.status.conditions // []' 2>/dev/null)
		rec_type_status=$(echo "$cond_json" | jq -r '[ .[] | select(.type=="RecommendationProvided") ][0].status // ""' 2>/dev/null)
		S5_VERIFY_ERR="RecommendationProvided가 True가 아님 (status=${rec_type_status:-undefined})"
	fi
	return $rc
}

# $9: stage_ok nameref — s5_auto_mat.tsv AT 접미사 $6–$8
_s5_run_deployment_phase() {
	local stage_num="$1" mode_label="$2" dep_name="$3" template="$4"
	local banner="$5" at_post="$6" at_get="$7" at_pod="$8"
	local -n _stage_ok="$9"
	local post_ok=false get_ok=false pod_ok=false
	local mode_upper dep_rtype

	vl_log_phase_header "$banner"
	export S5_VERIFY_DEPLOY_NAME="$dep_name"
	mode_upper=$(echo "$mode_label" | tr '[:lower:]' '[:upper:]')
	dep_rtype="DEPLOYMENT_${mode_upper}_NAME"

	if _s5_do_post "${stage_num}-1. [AT-VLA-S05-${at_post}] vpa ${mode_label} mode target - ${dep_name} deployment (post)" \
		"/namespaces/$NAMESPACE/deployments" "$S5_TEMPLATE_DIR/$template" "$dep_rtype" "$dep_name"; then
		post_ok=true
	fi
	echo ""

	if _s5_do_get_verify "${stage_num}-2. [AT-VLA-S05-${at_get}] vpa ${mode_label} mode target - ${dep_name} (get)" \
		"/namespaces/$NAMESPACE/deployments/$dep_name" "_s5_verify_deployment" "Deployment GET 실패"; then
		get_ok=true
	fi
	echo ""

	if _s5_do_get_verify_wait "${stage_num}-3. [AT-VLA-S05-${at_pod}] vpa ${mode_label} mode target - ${dep_name} pod 확인 (get)" \
		"/multi-cluster/pods" "_s5_verify_deployment_pod" \
		"$S5_POD_WAIT_SEC" "pod running을 위해 ${S5_POD_WAIT_SEC}초 대기합니다.." "Deployment 파드 확인 실패"; then
		pod_ok=true
	fi

	_stage_ok=false
	[[ "$post_ok" == true && "$get_ok" == true && "$pod_ok" == true ]] && _stage_ok=true
	_s5_finish_stage "$9" "$stage_num"
}

# $8: stage_ok nameref — s5_auto_mat.tsv AT 접미사 $6–$7
_s5_run_vpa_phase() {
	local stage_num="$1" mode_label="$2" vpa_name="$3" template="$4"
	local banner="$5" at_post="$6" at_get="$7"
	local -n _stage_ok="$8"
	local post_ok=false get_ok=false
	local mode_upper vpa_rtype

	vl_log_phase_header "$banner"
	mode_upper=$(echo "$mode_label" | tr '[:lower:]' '[:upper:]')
	vpa_rtype="VPA_${mode_upper}_NAME"

	if _s5_do_post "${stage_num}-1. [AT-VLA-S05-${at_post}] VPA(${mode_label}) 생성 (post)" \
		"/namespaces/$NAMESPACE/verticalpodautoscalers" "$S5_TEMPLATE_DIR/$template" "$vpa_rtype" "$vpa_name"; then
		post_ok=true
	fi
	echo ""

	if _s5_do_get_verify_wait "${stage_num}-2. [AT-VLA-S05-${at_get}] VPA(${mode_label}) 확인 (get)" \
		"/namespaces/$NAMESPACE/verticalpodautoscalers/$vpa_name" "_s5_verify_vpa" \
		"$S5_VPA_WAIT_SEC" "VPA 활성화를 위해 ${S5_VPA_WAIT_SEC}초 대기합니다.." "VPA 확인 실패"; then
		get_ok=true
	fi

	_stage_ok=false
	[[ "$post_ok" == true && "$get_ok" == true ]] && _stage_ok=true
	_s5_finish_stage "$8" "$stage_num"
}

# =============================================================================
# 시나리오 5: VPA 기반 오토스케일링 검증
# =============================================================================

scenario_5_vpa_autoscaling_create() {
	local scenario_name="5. VPA 기반 오토스케일링 검증"
	start_scenario_common "$scenario_name" "scenario_5_create" "create"
	start_create_scenario_resources "$scenario_name" "bqa-s5"

	viola_tc_report_begin scenario_5 || return $?

	export IMAGE_NAME="$IMAGE_A"

	export DEPLOYMENT_AUTO_NAME="$resource_prefix-vpa-deploy-auto"
	export DEPLOYMENT_INITIAL_NAME="$resource_prefix-vpa-deploy-initial"
	export DEPLOYMENT_OFF_NAME="$resource_prefix-vpa-deploy-off"

	export VPA_AUTO_NAME="$resource_prefix-vpa-auto"
	export VPA_INITIAL_NAME="$resource_prefix-vpa-initial"
	export VPA_OFF_NAME="$resource_prefix-vpa-off"

	local stage1_ok=false stage2_ok=false stage3_ok=false
	local stage4_ok=false stage5_ok=false stage6_ok=false

	_s5_run_deployment_phase "1" "auto" "$DEPLOYMENT_AUTO_NAME" "deployment_auto.json" \
		"1.(INT-VLA-056) vpa mode 설정 - auto ) Deployment 생성" "001" "002" "003" stage1_ok

	_s5_run_deployment_phase "2" "initial" "$DEPLOYMENT_INITIAL_NAME" "deployment_initial.json" \
		"2.(INT-VLA-067) vpa mode 설정 - initial인 vpa와 연결될 deployment 생성" "011" "012" "013" stage2_ok

	_s5_run_deployment_phase "3" "off" "$DEPLOYMENT_OFF_NAME" "deployment_off.json" \
		"3.(INT-VLA-072) vpa mode 설정 - Off인 vpa와 연결될 deployment 생성" "019" "020" "021" stage3_ok

	_s5_run_vpa_phase "4" "auto" "$VPA_AUTO_NAME" "vpa_auto.json" \
		"4.(INT-VLA-057) vpa mode 설정 - auto ) AutoScaling VPA 리소스 생성" "004" "005" stage4_ok

	_s5_run_vpa_phase "5" "initial" "$VPA_INITIAL_NAME" "vpa_initial.json" \
		"5.(INT-VLA-066) vpa mode 설정 - initial" "009" "010" stage5_ok

	_s5_run_vpa_phase "6" "off" "$VPA_OFF_NAME" "vpa_off.json" \
		"6.(INT-VLA-071) vpa mode 설정 - Off" "017" "018" stage6_ok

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
	echo "  - Deployments"
	echo "    · $DEPLOYMENT_AUTO_NAME"
	echo "    · $DEPLOYMENT_INITIAL_NAME"
	echo "    · $DEPLOYMENT_OFF_NAME"
	echo "  - VPAs"
	echo "    · $VPA_AUTO_NAME"
	echo "    · $VPA_INITIAL_NAME"
	echo "    · $VPA_OFF_NAME"

	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$success_stages" "$failure_stages"

	local _success=0
	[[ $failure_count -eq 0 ]] && _success=1

	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}