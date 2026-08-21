#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 2: 배치 잡 및 스케줄 자동화
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

TEMPLATE_DIR="$PROJECT_ROOT/templates/s2"

# -----------------------------------------------------------------------------
# 기록·출력
# -----------------------------------------------------------------------------

_s2_ts() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

_s2_norm_err() {
	local msg="$1" default="$2"
	if [[ -z "$msg" || "$msg" == "null" ]]; then
		echo "$default"
	else
		echo "$msg"
	fi
}

# $6=timestamp, $7=quiet(1이면 콘솔 PASS/FAIL 생략)
_s2_record() {
	local step_name="$1" success="$2" duration="$3" http_code="$4" detail="${5:-}" ts="${6:-}" quiet="${7:-0}"
	[[ -z "$ts" ]] && ts="$(_s2_ts)"
	if declare -f _vl_log_orig_record_step_result >/dev/null 2>&1; then
		_vl_log_orig_record_step_result "$step_name" "$success" "$duration" "$http_code" "$detail" "$ts"
	else
		record_step_result "$step_name" "$success" "$duration" "$http_code" "$detail" "$ts"
	fi
	[[ "$quiet" == "1" ]] && return 0
	if [[ "$success" == "true" ]]; then
		vl_log_step_pass "$step_name"
	elif [[ "$success" == "false" ]]; then
		vl_log_step_fail "$step_name" "$http_code" "$detail"
	fi
}

_s2_record_silent() { _s2_record "$1" "$2" "$3" "$4" "${5:-}" "${6:-}" 1; }

_s2_print_pv_row() {
	printf '     %-4s %s   %s\n' "$1" "$2" "$3"
}

_s2_print_pv_fail_detail() {
	local http="${1:-}" body="${2:-}"
	local rc msg
	rc=$(printf '%s' "$body" | jq -r '.resultCode // empty' 2>/dev/null)
	msg=$(printf '%s' "$body" | jq -r '.message // empty' 2>/dev/null)
	[[ -z "$msg" || "$msg" == "null" ]] && msg="$(_s2_norm_err "$LAST_FAILURE_MESSAGE" "")"
	printf '        HTTP %s' "${http:-?}"
	[[ -n "$rc" && "$rc" != "null" ]] && printf '  resultCode %s' "$rc"
	[[ -n "$msg" && "$msg" != "null" ]] && printf '  message %s' "$msg"
	printf '\n'
}

_s2_emit_at_result() {
	local step_name="$1" ok="$2" duration="$3" http_code="$4" detail="${5:-}"
	echo ""
	if [[ "$ok" == true ]]; then
		_s2_record "$step_name" "true" "$duration" "$http_code" ""
	else
		record_failure "$step_name" "$http_code" "$detail"
		((failure_count++))
		_s2_record_silent "$step_name" "false" "$duration" "$http_code" "$detail"
		printf '  ❌ FAIL | %s\n' "$(_vl_log_step_pass_token "$step_name")"
	fi
}

# $3 bump_success, $4 bump_failure (1=증가). AT 실패는 emit에서 이미 집계하므로 대부분 bump_failure=0
_s2_finish_phase() {
	local -n _ssc_ref="$1"
	local ok="$2"
	local bump_success="${3:-1}"
	local bump_failure="${4:-1}"
	local fail_step="${5:-}" fail_http="${6:-}" fail_msg="${7:-}"
	echo ""
	if [[ "$ok" == true ]]; then
		((_ssc_ref++))
		[[ "$bump_success" == "1" ]] && ((success_count++))
		vl_log_phase_pass
	else
		[[ "$bump_failure" == "1" ]] && ((failure_count++))
		[[ -n "$fail_step" ]] && record_failure "$fail_step" "$fail_http" "$fail_msg"
		vl_log_phase_fail
	fi
	vl_log_phase_sep
}

_s2_api_post() {
	local step="$1" endpoint="$2" template="$3" rtype="$4" rname="$5" err="${6:-생성 실패}"
	vl_log_step_open "$step"
	start_step_timer "$step"
	local payload
	payload=$(envsubst < "$TEMPLATE_DIR/$template")
	if call_api_post_with_parsing "$endpoint" "$payload" "$step" "$rtype" "$rname"; then
		_s2_record "$step" "true" "$(end_step_timer "$step")" "$LAST_HTTP_CODE" ""
		return 0
	fi
	local err_msg
	err_msg=$(_s2_norm_err "$LAST_FAILURE_MESSAGE" "$err")
	((failure_count++))
	record_failure "$step" "$LAST_FAILURE_HTTP_CODE" "$err_msg"
	_s2_record_silent "$step" "false" "$(end_step_timer "$step")" "$LAST_FAILURE_HTTP_CODE" "$err_msg"
	return 1
}

# $6=1 이면 이미 open_wait 등으로 단계가 열린 상태
_s2_api_get_verify() {
	local step="$1" endpoint="$2" verify_fn="$3" rname="$4" fail_msg="$5" already_open="${6:-0}"
	if [[ "$already_open" != "1" ]]; then
		vl_log_step_open "$step"
		start_step_timer "$step"
	fi
	local resp
	resp=$(api_get_with_status "$endpoint" "$step")
	parse_api_response "$resp"
	local ok=false
	if "$verify_fn" "$API_PARSE_RESPONSE_BODY" "$rname"; then
		ok=true
	fi
	_s2_emit_at_result "$step" "$ok" "$(end_step_timer "$step")" "$API_PARSE_HTTP_CODE" "$fail_msg"
	[[ "$ok" == true ]]
}

# -----------------------------------------------------------------------------
# 페이즈
# -----------------------------------------------------------------------------

_s2_create_and_verify_pv_pair() {
	local post_step="1-1. [AT-VLA-S02-018] PV 생성 (POST)"
	local get_step="1-2. [AT-VLA-S02-019] PV 확인 (GET)"
	local -a labels=("pv1" "pv2")
	local -a names=("$PV1_NAME" "$PV2_NAME")
	local -a templates=("pv1.json" "pv2.json")
	local -a rtypes=("PV1" "PV2")

	local post_all_ok=true get_all_ok=true
	local post_http="" get_http="" post_fail_msg="" get_fail_msg=""
	local i payload get_response get_body phase

	vl_log_step_open "$post_step"
	start_step_timer "$post_step"
	echo "  📄 POST 결과"
	for i in 0 1; do
		payload=$(envsubst < "$TEMPLATE_DIR/${templates[$i]}")
		VL_API_PRINT_QUIET=1
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		if call_api_post_with_parsing "/persistentvolumes" "$payload" "$post_step" "${rtypes[$i]}" "${names[$i]}"; then
			post_http="$LAST_HTTP_CODE"
			_s2_print_pv_row "${labels[$i]}" "${names[$i]}" "$LAST_HTTP_CODE"
		else
			post_all_ok=false
			post_http="${LAST_FAILURE_HTTP_CODE:-$LAST_HTTP_CODE}"
			post_fail_msg="$(_s2_norm_err "$LAST_FAILURE_MESSAGE" "${rtypes[$i]} 생성 실패")"
			_s2_print_pv_row "${labels[$i]}" "${names[$i]}" "${post_http:-?}"
			_s2_print_pv_fail_detail "$post_http" "${LAST_RESPONSE_BODY:-}"
		fi
		unset VL_API_PRINT_QUIET VL_LOG_API_FAIL_SUMMARY_DONE
	done
	_s2_emit_at_result "$post_step" "$post_all_ok" "$(end_step_timer "$post_step")" "$post_http" "$post_fail_msg"

	vl_log_step_open "$get_step"
	start_step_timer "$get_step"
	echo "  📄 GET 결과"
	for i in 0 1; do
		get_response=$(api_get_with_status "/persistentvolumes/${names[$i]}" "$get_step")
		parse_api_response "$get_response"
		get_http="$API_PARSE_HTTP_CODE"
		get_body="$API_PARSE_RESPONSE_BODY"
		if api_response_body_success "$get_body"; then
			phase=$(_pv_phase_from_body "$get_body")
			[[ -z "$phase" || "$phase" == "null" ]] && phase="-"
			_s2_print_pv_row "${labels[$i]}" "${names[$i]}" "$phase"
		else
			get_all_ok=false
			get_fail_msg=$(printf '%s' "$get_body" | jq -r '.message // empty' 2>/dev/null)
			[[ -z "$get_fail_msg" ]] && get_fail_msg="${rtypes[$i]} 확인 실패"
			_s2_print_pv_row "${labels[$i]}" "${names[$i]}" "${get_http:-?}"
			_s2_print_pv_fail_detail "$get_http" "$get_body"
		fi
	done
	_s2_emit_at_result "$get_step" "$get_all_ok" "$(end_step_timer "$get_step")" "$get_http" "$get_fail_msg"

	S2_PV_POST_OK="$post_all_ok"
	S2_PV_GET_OK="$get_all_ok"
	S2_PV_HTTP_CODE="${get_http:-$post_http}"
}

_s2_pv_available_phase() {
	vl_log_phase_header "2.(INT-VLA-028) PV Available(Bound) 상태 확인"
	((step_count++))
	local step2="2-1. [AT-VLA-S02-019] PV Available(Bound) 상태 확인"
	vl_log_step_open_wait "$step2" "PV 상태 확인을 위해 5초 대기 중..." 5

	local pv1_ok=false pv2_ok=false
	local fail_http="" fail_msg=""
	local resp body phase i
	local -a labels=("pv1" "pv2")
	local -a names=("$PV1_NAME" "$PV2_NAME")
	echo "  📄 확인 결과"
	for i in 0 1; do
		resp=$(api_get_with_status "/persistentvolumes/${names[$i]}" "$step2")
		parse_api_response "$resp"
		fail_http="$API_PARSE_HTTP_CODE"
		body="$API_PARSE_RESPONSE_BODY"
		if api_response_body_success "$body"; then
			phase=$(_pv_phase_from_body "$body")
			[[ -z "$phase" || "$phase" == "null" ]] && phase="Unknown"
			_s2_print_pv_row "${labels[$i]}" "${names[$i]}" "$phase"
			if [[ "$phase" == "Available" ]]; then
				if [[ "$i" -eq 0 ]]; then pv1_ok=true; else pv2_ok=true; fi
			else
				fail_msg="${labels[$i]}가 아직 Available 상태가 아님"
			fi
		else
			fail_msg=$(printf '%s' "$body" | jq -r '.message // empty' 2>/dev/null)
			[[ -z "$fail_msg" ]] && fail_msg="${labels[$i]} 상태 확인 실패"
			_s2_print_pv_row "${labels[$i]}" "${names[$i]}" "${fail_http:-?}"
			_s2_print_pv_fail_detail "$fail_http" "$body"
		fi
	done
	local phase2_ok=false
	[[ "$pv1_ok" == true && "$pv2_ok" == true ]] && phase2_ok=true
	_s2_emit_at_result "$step2" "$phase2_ok" "$(end_step_timer "$step2")" "$fail_http" \
		"${fail_msg:-PV1/PV2가 아직 Available 상태가 아님}"
	_s2_finish_phase "$1" "$phase2_ok" 1 1 "$step2" "$fail_http" "PV1/PV2가 아직 Available 상태가 아님"
}

_s2_cronjob_create_phase() {
	vl_log_phase_header "3.(INT-VLA-022) CronJob 스케줄 작성"
	((step_count++))

	local post_step="3-1. [AT-VLA-S02-001] CronJob 생성 (POST)"
	local get_step="3-2. [AT-VLA-S02-002] CronJob 확인 (GET)"
	local get_endpoint="/namespaces/$NAMESPACE/cronjobs/$CRONJOB_NAME"
	local post_ok=false get_ok=false

	_s2_api_post "$post_step" "/namespaces/$NAMESPACE/cronjobs" "cronjob.json" \
		"CRONJOB" "$CRONJOB_NAME" "CronJob 생성 실패" && post_ok=true

	echo ""
	vl_log_step_open "$get_step"
	start_step_timer "$get_step"
	local get_response get_body get_http
	get_response=$(api_get_with_status "$get_endpoint" "$get_step")
	parse_api_response "$get_response"
	get_http="$API_PARSE_HTTP_CODE"
	get_body="$API_PARSE_RESPONSE_BODY"
	if api_response_body_success "$get_body" && verify_cronjob_from_body "$get_body"; then
		get_ok=true
	fi
	local gerr=""
	if [[ "$get_ok" != true ]]; then
		gerr=$(echo "$get_body" | jq -r '.message // empty' 2>/dev/null)
		[[ -z "$gerr" ]] && gerr="$get_body"
	fi
	_s2_emit_at_result "$get_step" "$get_ok" "$(end_step_timer "$get_step")" "$get_http" "$gerr"

	local phase_ok=false
	[[ "$post_ok" == true && "$get_ok" == true ]] && phase_ok=true
	_s2_finish_phase "$1" "$phase_ok" 1 0
}

_s2_cronjob_schedule_verify_phases() {
	vl_log_phase_header "4.(INT-VLA-023) CronJob 스케줄링에 따른 Job 생성 확인"
	((step_count++))
	local jobs_step="4-1. [AT-VLA-S02-003] CronJob 실행 Job 확인"
	vl_log_step_open "$jobs_step"
	vl_log_wait "CronJob 스케줄에 따라 Job이 생성되고 정상 상태가 확인될 때까지 15분 대기 중..."
	viola_api_kv_line "Schedule" "${CRON_SCHEDULE} (3분 주기)"
	viola_api_kv_line "Started at" "$(date '+%Y-%m-%d %H:%M:%S')"
	sleep 900
	echo ""
	start_step_timer "$jobs_step"
	vl_capture_check_output 3 check_cronjob_jobs "$jobs_step" "$CRONJOB_NAME" "3"
	_s2_emit_at_result "$jobs_step" "$VL_CHECK_OK" "$(end_step_timer "$jobs_step")" "$VL_CHECK_HTTP" \
		"Job 개수/상태 불일치 또는 Failed 포함"
	_s2_finish_phase "$1" "$VL_CHECK_OK" 1 0

	vl_log_phase_header "5.(INT-VLA-024) Job 실행 및 Job 프로세스 진행 Pod 확인"
	((step_count++))
	local pods_step="5-1. [AT-VLA-S02-004] CronJob Pod 확인"
	vl_log_step_open "$pods_step"
	start_step_timer "$pods_step"
	vl_capture_check_output 3 check_pods_by_owner "$pods_step" "$CRONJOB_NAME" "3" \
		"CronJob에 의해 생성된 Pod" "Running|Succeeded|Completed"
	_s2_emit_at_result "$pods_step" "$VL_CHECK_OK" "$(end_step_timer "$pods_step")" "$VL_CHECK_HTTP" "Pod 개수/상태 불일치"
	_s2_finish_phase "$1" "$VL_CHECK_OK" 1 0
	sleep 10
}

_s2_job_workload_phase() {
	local phase_header="$2"
	local post_step="$3" post_template="$4" post_rtype="$5" job_name="$6"
	local get_step="$7" get_wait_msg="$8"
	local pods_step="$9" owner_pattern="${10}" pod_status_regex="${11}"
	local pod_sleep="${12:-10}"

	vl_log_phase_header "$phase_header"
	((step_count++))

	local post_ok=false
	_s2_api_post "$post_step" "/namespaces/$NAMESPACE/jobs" "$post_template" \
		"$post_rtype" "$job_name" "Job 생성 실패" && post_ok=true

	echo ""
	vl_log_step_open_wait "$get_step" "$get_wait_msg" 10
	vl_capture_check_output 3 check_job_by_label "$get_step" "$owner_pattern"
	_s2_emit_at_result "$get_step" "$VL_CHECK_OK" "$(end_step_timer "$get_step")" "$VL_CHECK_HTTP" "Job을 찾을 수 없습니다"
	local get_ok="$VL_CHECK_OK"

	echo ""
	vl_log_step_open "$pods_step"
	start_step_timer "$pods_step"
	[[ "$pod_sleep" -gt 0 ]] && sleep "$pod_sleep"
	vl_capture_check_output 3 check_pods_by_owner "$pods_step" "$owner_pattern" "" \
		"Job에 의해 생성된 Pod" "$pod_status_regex"
	_s2_emit_at_result "$pods_step" "$VL_CHECK_OK" "$(end_step_timer "$pods_step")" "$VL_CHECK_HTTP" "Pod 개수/상태 불일치"

	local phase_ok=false
	[[ "$post_ok" == true && "$get_ok" == true && "$VL_CHECK_OK" == true ]] && phase_ok=true
	_s2_finish_phase "$1" "$phase_ok" 1 0
}

_s2_daemonset_workload_phase() {
	vl_log_phase_header "8.(INT-VLA-027) DaemonSet 생성 및 수정"
	((step_count++))

	local post_step="8-1. [AT-VLA-S02-014] DaemonSet 생성 (POST)"
	local get_step="8-2. [AT-VLA-S02-015] DaemonSet 확인 (GET)"
	local pods_step="8-3. [AT-VLA-S02-016] DaemonSet Pod 확인"
	local post_ok=false get_ok=false

	_s2_api_post "$post_step" "/namespaces/$NAMESPACE/daemonsets" "daemonset.json" \
		"DAEMONSET" "$DAEMONSET_NAME" "DaemonSet 생성 실패" && post_ok=true

	echo ""
	sleep 10
	_s2_api_get_verify "$get_step" "/namespaces/$NAMESPACE/daemonsets/$DAEMONSET_NAME" \
		verify_daemonset_from_body "$DAEMONSET_NAME" "DaemonSet을 찾을 수 없습니다" && get_ok=true

	echo ""
	vl_log_step_open "$pods_step"
	start_step_timer "$pods_step"
	local expected_pods="" _sched_count=""
	if _sched_count=$(viol_count_nodes_without_noschedule_taint "$pods_step"); then
		if [[ -n "$_sched_count" && "$_sched_count" =~ ^[0-9]+$ ]]; then
			expected_pods="$_sched_count"
			viola_api_kv_line "Expected Pod Count" "NoSchedule taint가 없는 대상 노드 ${_sched_count}개"
		fi
	fi
	echo ""
	vl_capture_check_output 3 check_pods_by_owner "$pods_step" "$DAEMONSET_NAME" "$expected_pods" \
		"DaemonSet에 의해 생성된 Pod" "Running|Succeeded|Completed" "with_node"
	_s2_emit_at_result "$pods_step" "$VL_CHECK_OK" "$(end_step_timer "$pods_step")" "$VL_CHECK_HTTP" "Pod 개수/상태 불일치"

	local phase_ok=false
	[[ "$post_ok" == true && "$get_ok" == true && "$VL_CHECK_OK" == true ]] && phase_ok=true
	_s2_finish_phase "$1" "$phase_ok" 1 0
}

_s2_statefulset_workload_phase() {
	vl_log_phase_header "9.(INT-VLA-029) StatefulSet 생성 및 수정"
	((step_count++))

	local post_step="9-1. [AT-VLA-S02-020] StatefulSet 생성 (POST)"
	local get_step="9-2. [AT-VLA-S02-021] StatefulSet 확인 (GET)"
	local pods_step="9-3. [AT-VLA-S02-022] StatefulSet Pod 확인"
	local pvcs_step="9-4. [AT-VLA-S02-023] StatefulSet PVC 확인"
	local post_ok=false get_ok=false pod_ok=false

	_s2_api_post "$post_step" "/namespaces/$NAMESPACE/statefulsets" "statefulset.json" \
		"STATEFULSET" "$STATEFULSET_NAME" "StatefulSet 생성 실패" && post_ok=true

	echo ""
	vl_log_step_open_wait "$get_step" "StatefulSet 생성 후 command 수행 및 PVC 생성이 완료될 때까지 15초 대기 중..." 15
	_s2_api_get_verify "$get_step" "/namespaces/$NAMESPACE/statefulsets/$STATEFULSET_NAME" \
		verify_statefulset_from_body "$STATEFULSET_NAME" "StatefulSet을 찾을 수 없습니다" 1 && get_ok=true

	echo ""
	vl_log_step_open "$pods_step"
	start_step_timer "$pods_step"
	vl_capture_check_output 3 check_pods_by_owner "$pods_step" "$STATEFULSET_NAME" "2" \
		"StatefulSet에 의해 생성된 Pod" "Running|Succeeded|Completed"
	pod_ok="$VL_CHECK_OK"
	_s2_emit_at_result "$pods_step" "$pod_ok" "$(end_step_timer "$pods_step")" "$VL_CHECK_HTTP" "Pod 개수/상태 불일치"

	echo ""
	vl_log_step_open "$pvcs_step"
	start_step_timer "$pvcs_step"
	vl_capture_check_output 4 check_statefulset_pvcs "$pvcs_step" "$STATEFULSET_NAME" "2"
	_s2_emit_at_result "$pvcs_step" "$VL_CHECK_OK" "$(end_step_timer "$pvcs_step")" "$VL_CHECK_HTTP" "PVC 개수/상태 불일치"
	[[ -n "$VL_CHECK_EXTRA" ]] && add_pvc_names_to_ids "$VL_CHECK_EXTRA" "$resource_prefix"

	local phase_ok=false
	[[ "$post_ok" == true && "$get_ok" == true && "$pod_ok" == true && "$VL_CHECK_OK" == true ]] && phase_ok=true
	_s2_finish_phase "$1" "$phase_ok" 1 0
}

# =============================================================================
# 배치 잡 및 스케줄 자동화 시나리오
# =============================================================================

scenario_2_batch_jobs_create() {
	local scenario_name="2. 배치 잡 및 스케줄 자동화"
	start_scenario_common "$scenario_name" "scenario_2_create" "create"
	start_create_scenario_resources "$scenario_name" "bqa-s2"

	viola_tc_report_begin scenario_2 || return $?

	export PV1_NAME="$resource_prefix-pv1"
	export PV2_NAME="$resource_prefix-pv2"
	export STORAGE_SIZE="20Gi"
	export HOST_PATH="/tmp/senario"
	export MOUNT_PATH="/usr/share/senario"
	export CRONJOB_NAME="$resource_prefix-cronjob"
	export CRON_SCHEDULE="*/3 * * * *"
	export JOB1_NAME="$resource_prefix-job-success"
	export JOB2_NAME="$resource_prefix-job-fail"
	export DAEMONSET_NAME="$resource_prefix-daemonset"
	export STATEFULSET_NAME="$resource_prefix-statefulset"
	export IMAGE="$IMAGE_A"
	export WORKER_NODE_NAME="$WorkerNodeName"

	local stage_count=9
	local stage_success_count=0

	vl_log_phase_header "1.(INT-VLA-028) 스토리지 클래스를 대신할 PV 생성 (StatefulSet 생성용)"
	((step_count++))
	_s2_create_and_verify_pv_pair
	local phase1_ok=false
	[[ "$S2_PV_POST_OK" == "true" && "$S2_PV_GET_OK" == "true" ]] && phase1_ok=true
	_s2_finish_phase stage_success_count "$phase1_ok" 1 1 \
		"1.(INT-VLA-028) PV 2개 생성" "$S2_PV_HTTP_CODE" "PV1/PV2 생성 중 하나 이상 실패"

	_s2_pv_available_phase stage_success_count
	_s2_cronjob_create_phase stage_success_count
	_s2_cronjob_schedule_verify_phases stage_success_count

	_s2_job_workload_phase stage_success_count \
		"6.(INT-VLA-025) Job 단독 생성 및 실행(정상 동작)" \
		"6-1. [AT-VLA-S02-006] Job 생성 (정상 동작) (POST)" "job-success.json" "JOB1" "$JOB1_NAME" \
		"6-2. [AT-VLA-S02-007] Job 확인 (정상 동작) (GET)" \
		"Job이 생성되고 command 수행이 완료될 때까지 10초 대기 중..." \
		"6-3. [AT-VLA-S02-008] Job에 의해 생성된 Pod 확인 (정상 동작)" "$JOB1_NAME" \
		"Running|Succeeded|Completed" 10

	_s2_job_workload_phase stage_success_count \
		"7.(INT-VLA-026) Job 단독 생성 및 실행(오류 동작)" \
		"7-1. [AT-VLA-S02-010] Job 생성 (오류 동작) (POST)" "job-fail.json" "JOB2" "$JOB2_NAME" \
		"7-2. [AT-VLA-S02-011] Job 확인 (오류 동작) (GET)" \
		"Job이 생성되고 목록에 나타날 때까지 10초 대기..." \
		"7-3. [AT-VLA-S02-012] Job에 의해 생성된 Pod 확인 (오류 동작)" "$JOB2_NAME" \
		"Failed|StartError" 15

	_s2_daemonset_workload_phase stage_success_count
	_s2_statefulset_workload_phase stage_success_count

	local duration
	duration=$(end_scenario_timer "$scenario_name")
	local stage_failure_count=$((stage_count - stage_success_count))

	echo ""
	print_scenario_result "$scenario_name" "$duration" "$stage_count" "$stage_success_count" "$stage_failure_count"

	local _success=0
	[[ $stage_failure_count -eq 0 ]] && _success=1

	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}
