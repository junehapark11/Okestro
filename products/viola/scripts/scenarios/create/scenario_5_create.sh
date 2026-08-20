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
# Step 기록 · API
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

_s5_jq() { echo "$1" | jq -r "$2" 2>/dev/null; }
_s5_jqc() { echo "$1" | jq -c "$2" 2>/dev/null; }

_s5_api_get() {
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

_s5_eval_get_verify() {
	local step_name="$1" verify_fn="$2" failure_msg="${3:-GET 실패}"
	S5_VERIFY_ERR=""
	if [[ "$S5_GET_HTTP" == "200" ]] && api_response_body_success "$S5_GET_BODY" && "$verify_fn" "$S5_GET_BODY"; then
		_s5_finalize_step "$step_name" true "$S5_GET_HTTP" ""
		return 0
	fi
	local err="${S5_VERIFY_ERR:-$failure_msg}"
	if [[ "$S5_GET_HTTP" != "200" ]] || ! api_response_body_success "$S5_GET_BODY"; then
		err=$(printf '%s' "$S5_GET_BODY" | head -c 300)
	fi
	_s5_finalize_step "$step_name" false "$S5_GET_HTTP" "$err"
}

_s5_do_post() {
	local step_name="$1" endpoint="$2" template_file="$3"
	local resource_type="$4" resource_name="$5" payload
	((step_count++))
	vl_log_step_begin "$step_name"
	payload=$(envsubst < "$template_file")
	if call_api_post_with_parsing "$endpoint" "$payload" "$step_name" "$resource_type" "$resource_name"; then
		_s5_finalize_step "$step_name" true "$LAST_HTTP_CODE" ""
		return 0
	fi
	_s5_finalize_step "$step_name" false "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
}

_s5_do_get_verify() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	((step_count++))
	vl_log_step_begin "$step_name"
	_s5_api_get "$endpoint" "$step_name"
	_s5_eval_get_verify "$step_name" "$verify_fn" "${4:-GET 실패}"
}

_s5_do_get_verify_wait() {
	local step_name="$1" endpoint="$2" verify_fn="$3"
	local wait_secs="${4:-0}" wait_msg="${5:-}" failure_msg="${6:-GET 실패}"
	((step_count++))
	vl_log_step_open_wait "$step_name" "$wait_msg" "$wait_secs"
	_s5_api_get "$endpoint" "$step_name"
	_s5_eval_get_verify "$step_name" "$verify_fn" "$failure_msg"
}

_s5_finish_stage() {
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

_s5_empty_dash() {
	local v="$1"
	if [[ -n "$v" && "$v" != "null" ]]; then
		printf '%s' "$v"
	else
		printf '-'
	fi
}

_s5_print_get_kv() {
	echo "  📄 GET 결과"
	while (( $# >= 2 )); do
		viola_api_kv_line "$1" "$(_s5_empty_dash "$2")"
		shift 2
	done
	echo ""
}

_s5_table_row() {
	local fmt="" w v
	local -a vals=()
	while (( $# >= 2 )); do
		w="$1"; v="$2"; shift 2
		fmt+='%-*s '
		vals+=("$w" "$v")
	done
	printf "     ${fmt% }\n" "${vals[@]}"
}

_s5_print_vpa_recommendation() {
	local rec_json="$1"
	echo "     ▪ Recommendation"
	_s5_table_row 20 "Resource" 15 "Lower Bound" 15 "Target" 15 "Upper Bound"
	_s5_table_row 20 "--------------------" 15 "---------------" 15 "---------------" 15 "---------------"
	for resource in cpu memory; do
		_s5_table_row 20 "$resource" 15 \
			"$(_s5_empty_dash "$(_s5_jq "$rec_json" ".lowerBound.${resource} // empty")")" 15 \
			"$(_s5_empty_dash "$(_s5_jq "$rec_json" ".target.${resource} // empty")")" 15 \
			"$(_s5_empty_dash "$(_s5_jq "$rec_json" ".upperBound.${resource} // empty")")"
	done
	echo ""
}

_s5_print_vpa_conditions() {
	local cond_json="$1" c_type c_status
	echo "     ▪ Conditions"
	_s5_table_row 28 "Type" 10 "Status"
	_s5_table_row 28 "----------------------------" 10 "----------"
	if [[ -n "$cond_json" && "$cond_json" != "null" && "$cond_json" != "[]" ]]; then
		while IFS=$'\t' read -r c_type c_status; do
			[[ -z "$c_type" ]] && continue
			_s5_table_row 28 "$c_type" 10 "$(_s5_empty_dash "$c_status")"
		done < <(echo "$cond_json" | jq -r '.[] | [.type // empty, .status // empty] | @tsv' 2>/dev/null)
	else
		_s5_table_row 28 "RecommendationProvided" 10 "-"
	fi
	echo ""
}

# -----------------------------------------------------------------------------
# GET 검증
# -----------------------------------------------------------------------------

_s5_verify_deployment() {
	local body="$1" name selector
	name=$(_s5_jq "$body" '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty')
	selector=$(_s5_jqc "$body" '.data.data.spec.selector // .data.spec.selector // .result.data.spec.selector // empty')
	_s5_print_get_kv "name" "$name" "selector" "$selector"
	if [[ -z "$name" || "$name" == "null" || -z "$selector" || "$selector" == "null" ]]; then
		S5_VERIFY_ERR="Deployment 상세 필드 누락"
		return 1
	fi
	return 0
}

_s5_verify_deployment_pod() {
	local body="$1" pods pod_json
	pods=$(_s5_jq "$body" '.data // empty')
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
	local body="$1" rec_json cond_json rec_type_status
	local vpa_name update_mode target_kind target_name

	vpa_name=$(_s5_jq "$body" '.data.data.metadata.name // .data.metadata.name // empty')
	update_mode=$(_s5_jq "$body" '.data.data.spec.updatePolicy.updateMode // .data.spec.updatePolicy.updateMode // empty')
	target_kind=$(_s5_jq "$body" '.data.data.spec.targetRef.kind // .data.spec.targetRef.kind // empty')
	target_name=$(_s5_jq "$body" '.data.data.spec.targetRef.name // .data.spec.targetRef.name // empty')
	rec_json=$(_s5_jqc "$body" '.data.data.status.recommendation.containerRecommendations[0] // .data.status.recommendation.containerRecommendations[0] // {}')
	cond_json=$(_s5_jqc "$body" '.data.data.status.conditions // .data.status.conditions // []')
	rec_type_status=$(echo "$cond_json" | jq -r '[ .[] | select(.type=="RecommendationProvided") ][0].status // ""' 2>/dev/null)

	_s5_print_get_kv "name" "$vpa_name" "updateMode" "$update_mode"
	echo "     ▪ Target"
	viola_api_kv_line "kind" "$(_s5_empty_dash "$target_kind")"
	viola_api_kv_line "name" "$(_s5_empty_dash "$target_name")"
	echo ""
	_s5_print_vpa_recommendation "$rec_json"
	_s5_print_vpa_conditions "$cond_json"

	if [[ "$rec_type_status" == "True" ]]; then
		return 0
	fi
	S5_VERIFY_ERR="RecommendationProvided가 True가 아님 (status=${rec_type_status:-undefined})"
	return 1
}

# -----------------------------------------------------------------------------
# 대단계 실행 — s5_auto_mat.tsv AT 접미사 참조
# -----------------------------------------------------------------------------

_s5_run_deployment_phase() {
	local stage_num="$1" mode_label="$2" dep_name="$3" template="$4"
	local banner="$5" at_post="$6" at_get="$7" at_pod="$8"
	local -n _stage_ok="$9"
	local post_ok=false get_ok=false pod_ok=false
	local mode_display="${mode_label^}" mode_upper dep_rtype

	vl_log_phase_header "$banner"
	export S5_VERIFY_DEPLOY_NAME="$dep_name"
	mode_upper=$(echo "$mode_label" | tr '[:lower:]' '[:upper:]')
	dep_rtype="DEPLOYMENT_${mode_upper}_NAME"

	if _s5_do_post "${stage_num}-1. [AT-VLA-S05-${at_post}] VPA ${mode_display} 대상 Deployment 생성 (POST)" \
		"/namespaces/$NAMESPACE/deployments" "$S5_TEMPLATE_DIR/$template" "$dep_rtype" "$dep_name"; then
		post_ok=true
	fi
	echo ""

	if _s5_do_get_verify "${stage_num}-2. [AT-VLA-S05-${at_get}] VPA ${mode_display} 대상 Deployment 확인 (GET)" \
		"/namespaces/$NAMESPACE/deployments/$dep_name" "_s5_verify_deployment" "Deployment GET 실패"; then
		get_ok=true
	fi
	echo ""

	if _s5_do_get_verify_wait "${stage_num}-3. [AT-VLA-S05-${at_pod}] VPA ${mode_display} 대상 Deployment Pod 확인 (GET)" \
		"/multi-cluster/pods" "_s5_verify_deployment_pod" \
		"$S5_POD_WAIT_SEC" "Pod 상태 확인을 위해 ${S5_POD_WAIT_SEC}초 대기 중..." "Deployment 파드 확인 실패"; then
		pod_ok=true
	fi

	_stage_ok=false
	[[ "$post_ok" == true && "$get_ok" == true && "$pod_ok" == true ]] && _stage_ok=true
	_s5_finish_stage _stage_ok
}

_s5_run_vpa_phase() {
	local stage_num="$1" mode_label="$2" vpa_name="$3" template="$4"
	local banner="$5" at_post="$6" at_get="$7"
	local -n _stage_ok="$8"
	local post_ok=false get_ok=false
	local mode_display="${mode_label^}" mode_upper vpa_rtype

	vl_log_phase_header "$banner"
	mode_upper=$(echo "$mode_label" | tr '[:lower:]' '[:upper:]')
	vpa_rtype="VPA_${mode_upper}_NAME"

	if _s5_do_post "${stage_num}-1. [AT-VLA-S05-${at_post}] VPA ${mode_display} 리소스 생성 (POST)" \
		"/namespaces/$NAMESPACE/verticalpodautoscalers" "$S5_TEMPLATE_DIR/$template" "$vpa_rtype" "$vpa_name"; then
		post_ok=true
	fi
	echo ""

	if _s5_do_get_verify_wait "${stage_num}-2. [AT-VLA-S05-${at_get}] VPA ${mode_display} 리소스 확인 (GET)" \
		"/namespaces/$NAMESPACE/verticalpodautoscalers/$vpa_name" "_s5_verify_vpa" \
		"$S5_VPA_WAIT_SEC" "VPA 활성화를 위해 ${S5_VPA_WAIT_SEC}초 대기 중..." "VPA 확인 실패"; then
		get_ok=true
	fi

	_stage_ok=false
	[[ "$post_ok" == true && "$get_ok" == true ]] && _stage_ok=true
	_s5_finish_stage _stage_ok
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
	local total_stages=6 success_stages=0 _ok _success=0 scenario_duration

	_s5_run_deployment_phase "1" "auto" "$DEPLOYMENT_AUTO_NAME" "deployment_auto.json" \
		"1.(INT-VLA-056) VPA mode 설정 - Auto - Deployment 생성" "001" "002" "003" stage1_ok

	_s5_run_deployment_phase "2" "initial" "$DEPLOYMENT_INITIAL_NAME" "deployment_initial.json" \
		"2.(INT-VLA-067) VPA mode 설정 - Initial - VPA와 연결될 Deployment 생성" "011" "012" "013" stage2_ok

	_s5_run_deployment_phase "3" "off" "$DEPLOYMENT_OFF_NAME" "deployment_off.json" \
		"3.(INT-VLA-072) VPA mode 설정 - Off - VPA와 연결될 Deployment 생성" "019" "020" "021" stage3_ok

	_s5_run_vpa_phase "4" "auto" "$VPA_AUTO_NAME" "vpa_auto.json" \
		"4.(INT-VLA-057) VPA mode 설정 - Auto - VPA 리소스 생성" "004" "005" stage4_ok

	_s5_run_vpa_phase "5" "initial" "$VPA_INITIAL_NAME" "vpa_initial.json" \
		"5.(INT-VLA-066) VPA mode 설정 - Initial" "009" "010" stage5_ok

	_s5_run_vpa_phase "6" "off" "$VPA_OFF_NAME" "vpa_off.json" \
		"6.(INT-VLA-071) VPA mode 설정 - Off" "017" "018" stage6_ok

	for _ok in "$stage1_ok" "$stage2_ok" "$stage3_ok" "$stage4_ok" "$stage5_ok" "$stage6_ok"; do
		[[ "$_ok" == true ]] && ((success_stages++))
	done

	scenario_duration=$(end_scenario_timer "$scenario_name")
	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$success_stages" "$((total_stages - success_stages))"

	[[ $failure_count -eq 0 ]] && _success=1
	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}
