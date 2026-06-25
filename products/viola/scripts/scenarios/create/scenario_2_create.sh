#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 2: 배치 잡 및 스케줄 자동화
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

# =============================================================================
# 시나리오2 페이즈 오케스트레이션
# =============================================================================

s2_record_step_result() {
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

_s2_ts() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

_s2_norm_err() {
	local msg="$1" default="$2"
	if [[ -z "$msg" || "$msg" == "null" ]]; then
		echo "$default"
	else
		echo "$msg"
	fi
}

# $3 bump_success_count, $4 bump_failure_count (1=증가)
_s2_finish_phase() {
	local -n _ssc_ref="$1"
	local ok="$2"
	local bump_success="${3:-1}"
	local bump_failure="${4:-1}"
	local fail_step="${5:-}"
	local fail_http="${6:-}"
	local fail_msg="${7:-}"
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

_s2_post_get_phase() {
	local -n _ssc_ref="$1"
	local phase_header="$2"
	local record_step="$3"
	local post_step="$4" post_endpoint="$5" post_template="$6"
	local post_rtype="$7" post_rname="$8" post_err="$9"
	local get_step="${10}" get_endpoint="${11}" get_verify_fn="${12}"
	local bump_success="${13:-1}" bump_failure="${14:-1}"
	local get_wait="${15:-0}" get_wait_msg="${16:-확인 대기 중...}"
	local get_sleep_before="${17:-0}"

	vl_log_phase_header "$phase_header"
	((step_count++))

	local post_ok=false get_ok=false
	local shared_ts post_http get_http
	shared_ts=$(_s2_ts)

	vl_log_step_open "$post_step"
	start_step_timer "$record_step"
	local payload
	payload=$(envsubst < "$TEMPLATE_DIR/$post_template")
	if call_api_post_with_parsing "$post_endpoint" "$payload" "$post_step" "$post_rtype" "$post_rname"; then
		post_ok=true
		post_http="$LAST_HTTP_CODE"
		vl_log_step_pass "$post_step"
	else
		post_http="$LAST_FAILURE_HTTP_CODE"
		local err_msg
		err_msg=$(_s2_norm_err "$LAST_FAILURE_MESSAGE" "$post_err")
		((failure_count++))
		record_failure "$record_step" "$LAST_FAILURE_HTTP_CODE" "$err_msg"
		vl_log_step_fail "$post_step" "$LAST_FAILURE_HTTP_CODE" "$err_msg"
	fi

	echo ""
	[[ "$get_sleep_before" -gt 0 ]] && sleep "$get_sleep_before"
	if [[ "$get_wait" -gt 0 ]]; then
		vl_log_step_open_wait "$get_step" "$get_wait_msg" "$get_wait"
	else
		vl_log_step_open "$get_step"
		start_step_timer "$get_step"
	fi

	local get_response get_body
	get_response=$(api_get_with_status "$get_endpoint" "$get_step")
	parse_api_response "$get_response"
	get_http="$API_PARSE_HTTP_CODE"
	get_body="$API_PARSE_RESPONSE_BODY"

	if api_response_body_success "$get_body"; then
		echo ""
		if "$get_verify_fn" "$get_body"; then
			get_ok=true
			vl_log_step_pass "$get_step"
		fi
	else
		echo "    ⚠️  GET 확인 실패"
	fi

	if [[ "$get_ok" != true ]]; then
		local gerr
		gerr=$(echo "$get_body" | jq -r '.message // empty' 2>/dev/null)
		[[ -z "$gerr" ]] && gerr="$get_body"
		((failure_count++))
		record_failure "$get_step" "$get_http" "$gerr"
		vl_log_step_fail "$get_step" "$get_http" "$gerr"
	fi

	local phase_ok=false
	[[ "$post_ok" == true && "$get_ok" == true ]] && phase_ok=true

	if [[ "$phase_ok" == true ]]; then
		record_step_result "$record_step" "true" "$(end_step_timer "$record_step")" "$post_http" "" "$shared_ts"
	else
		local fail_http="$post_http" fail_msg="CronJob POST 또는 GET 실패"
		[[ "$post_ok" != true ]] || fail_http="$get_http"
		((failure_count++))
		record_failure "$record_step" "$fail_http" "$fail_msg"
		record_step_result "$record_step" "false" "$(end_step_timer "$record_step")" "$fail_http" "$fail_msg" "$shared_ts"
	fi

	S2_POST_OK="$post_ok"
	S2_GET_OK="$get_ok"
	_s2_finish_phase "$1" "$phase_ok" "$bump_success" 0
}

# PV POST+GET 한 쌍 — S2_PV_POST_OK, S2_PV_GET_OK, S2_PV_HTTP_CODE 설정
_s2_create_and_verify_pv() {
	local template="$1" post_step="$2" get_step="$3" record_step="$4"
	local pv_name="$5" pv_label="$6" default_err="$7" fail_record_step="${8:-$record_step}"
	local start_timer="${9:-1}" get_start_timer="${10:-0}"

	local post_ok=false get_ok=false post_http get_http get_body shared_ts
	shared_ts=$(_s2_ts)

	vl_log_step_open "$post_step"
	[[ "$start_timer" == "1" ]] && start_step_timer "$record_step"
	local payload
	payload=$(envsubst < "$TEMPLATE_DIR/$template")
	if call_api_post_with_parsing "/persistentvolumes" "$payload" "$post_step" "$pv_label" "$pv_name"; then
		post_ok=true
		post_http="$LAST_HTTP_CODE"
		vl_log_step_pass "$post_step"
	else
		post_http="$LAST_FAILURE_HTTP_CODE"
		local err_msg
		err_msg=$(_s2_norm_err "$LAST_FAILURE_MESSAGE" "$default_err")
		record_failure "$fail_record_step" "$LAST_FAILURE_HTTP_CODE" "$err_msg"
		((failure_count++))
		vl_log_step_fail "$post_step" "$LAST_FAILURE_HTTP_CODE" "$err_msg"
	fi

	echo ""
	vl_log_step_open "$get_step"
	[[ "$get_start_timer" == "1" ]] && start_step_timer "$get_step"
	local get_response
	get_response=$(api_get_with_status "/persistentvolumes/$pv_name" "$get_step")
	parse_api_response "$get_response"
	get_http="$API_PARSE_HTTP_CODE"
	get_body="$API_PARSE_RESPONSE_BODY"

	if verify_pv_exists_from_body "$get_body" "$pv_name"; then
		get_ok=true
		vl_log_step_pass "$get_step"
	else
		local err_msg
		err_msg=$(echo "$get_body" | jq -r '.message // empty' 2>/dev/null)
		record_failure "$get_step" "$get_http" "$err_msg"
		((failure_count++))
		vl_log_step_fail "$get_step" "$get_http" "$err_msg"
	fi

	if [[ "$post_ok" == true && "$get_ok" == true ]]; then
		record_step_result "$record_step" "true" "$(end_step_timer "$record_step")" "$post_http" "" "$shared_ts"
	else
		record_step_result "$record_step" "false" "$(end_step_timer "$record_step")" "$get_http" "$get_body" "$shared_ts"
	fi

	S2_PV_POST_OK="$post_ok"
	S2_PV_GET_OK="$get_ok"
	S2_PV_HTTP_CODE="$get_http"
}

# Job POST + GET(label) + Pod(owner) 페이즈
_s2_job_workload_phase() {
	local -n _ssc_ref="$1"
	local phase_header="$2" record_step="$3"
	local post_step="$4" post_template="$5" post_rtype="$6" job_name="$7"
	local get_step="$8" get_wait_msg="$9" get_desc="${10}"
	local pods_step="${11}" owner_pattern="${12}" pod_status_regex="${13}"
	local pod_sleep="${14:-10}" pod_wait_msg="${15:-}"

	vl_log_phase_header "$phase_header"
	((step_count++))

	local post_ok=false get_ok=false pod_ok=false
	local post_http pod_http shared_ts
	shared_ts=$(_s2_ts)

	vl_log_step_open "$post_step"
	start_step_timer "$record_step"
	local payload
	payload=$(envsubst < "$TEMPLATE_DIR/$post_template")
	if call_api_post_with_parsing "/namespaces/$NAMESPACE/jobs" "$payload" "$post_step" "$post_rtype" "$job_name"; then
		post_ok=true
		post_http="$LAST_HTTP_CODE"
		vl_log_step_pass "$post_step"
	else
		post_http="$LAST_FAILURE_HTTP_CODE"
		record_failure "$record_step" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		((failure_count++))
		vl_log_step_fail "$post_step" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	fi

	echo ""
	vl_log_step_open_wait "$get_step" "$get_wait_msg" 10
	echo ""
	vl_capture_check_output 3 check_job_by_label "$get_step" "$owner_pattern" "$get_desc"
	get_ok="$VL_CHECK_OK"
	if [[ "$get_ok" != "true" ]]; then
		record_failure "$record_step" "$VL_CHECK_HTTP" "${get_desc}을 찾을 수 없습니다"
		((failure_count++))
		vl_log_step_fail "$get_step" "$VL_CHECK_HTTP" "${get_desc}을 찾을 수 없습니다"
	else
		vl_log_step_pass "$get_step"
	fi

	vl_log_step_open "$pods_step"
	start_step_timer "$pods_step"
	echo ""
	[[ -n "$pod_wait_msg" ]] && echo -e "$pod_wait_msg"
	[[ "$pod_sleep" -gt 0 ]] && sleep "$pod_sleep"

	vl_capture_check_output 3 check_pods_by_owner "$pods_step" "$owner_pattern" "" "Job에 의해 생성된 Pod" "$pod_status_regex"
	pod_ok="$VL_CHECK_OK"
	pod_http="$VL_CHECK_HTTP"

	echo ""
	local phase_ok=false
	[[ "$post_ok" == true && "$get_ok" == true && "$pod_ok" == true ]] && phase_ok=true
	if [[ "$phase_ok" == true ]]; then
		vl_log_step_pass "$pods_step"
		record_step_result "$record_step" "true" "$(end_step_timer "$record_step")" "$pod_http" "" "$(_s2_ts)"
	else
		local err_msg="Job POST, Job GET, Pod GET 중 하나 이상 실패"
		record_failure "$record_step" "$pod_http" "$err_msg"
		vl_log_step_fail "$pods_step" "$pod_http" "$err_msg"
		record_step_result "$record_step" "false" "$(end_step_timer "$record_step")" "$pod_http" "$err_msg" "$(_s2_ts)"
	fi
	_s2_finish_phase "$1" "$phase_ok" 1 1
}

# DaemonSet POST + GET + Pod
_s2_daemonset_workload_phase() {
	local -n _ssc_ref="$1"

	vl_log_phase_header "8.(INT-VLA-027) DaemonSet 생성 및 수정"
	((step_count++))

	local record_step="8. [AT-VLA-S02-014] [AT-VLA-S02-015] [AT-VLA-S02-016] DaemonSet (POST/GET/Pod)"
	local post_step="8-1. [AT-VLA-S02-014] DaemonSet 생성 (POST)"
	local get_step="8-2. [AT-VLA-S02-015] DaemonSet 확인 (GET)"
	local pods_step="8-3. [AT-VLA-S02-016] DaemonSet에 의해 생성된 Pod 확인"

	local post_ok=false get_ok=false pod_ok=false
	local post_http get_http pod_http shared_ts
	shared_ts=$(_s2_ts)

	vl_log_step_open "$post_step"
	start_step_timer "$record_step"
	local payload
	payload=$(envsubst < "$TEMPLATE_DIR/daemonset.json")
	if call_api_post_with_parsing "/namespaces/$NAMESPACE/daemonsets" "$payload" "$post_step" "DAEMONSET" "$DAEMONSET_NAME"; then
		post_ok=true
		post_http="$LAST_HTTP_CODE"
		vl_log_step_pass "$post_step"
	else
		post_http="$LAST_FAILURE_HTTP_CODE"
		record_failure "$record_step" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		((failure_count++))
		vl_log_step_fail "$post_step" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	fi

	echo ""
	sleep 10
	vl_log_step_open "$get_step"
	start_step_timer "$get_step"
	echo ""
	local get_response get_body
	get_response=$(api_get_with_status "/namespaces/$NAMESPACE/daemonsets/$DAEMONSET_NAME" "$get_step")
	parse_api_response "$get_response"
	get_http="$API_PARSE_HTTP_CODE"
	get_body="$API_PARSE_RESPONSE_BODY"
	echo ""
	if verify_daemonset_from_body "$get_body" "$DAEMONSET_NAME"; then
		get_ok=true
		vl_log_step_pass "$get_step"
	else
		record_failure "$get_step" "$get_http" "$get_body"
		((failure_count++))
		vl_log_step_fail "$get_step" "$get_http" "DaemonSet 생성 확인 실패"
	fi

	vl_log_step_open "$pods_step"
	start_step_timer "$pods_step"
	local expected_pods="${NODE_NUM:-}"
	local _sched_count=""
	if _sched_count=$(viol_count_nodes_without_noschedule_taint "$pods_step"); then
		if [[ -n "$_sched_count" && "$_sched_count" =~ ^[0-9]+$ ]]; then
			expected_pods="$_sched_count"
			echo "        기대 Pod 수: Worker 중 NoSchedule taint 없는 노드 ${_sched_count}개 (환경변수 NODE_NUM=${NODE_NUM:-미설정} 참고)"
		fi
	else
		echo "        ⚠️  API로 Worker 스케줄 가능 노드 수를 구하지 못해 NODE_NUM(${NODE_NUM:-미설정})을 기대값으로 사용합니다."
	fi
	echo ""

	vl_capture_check_output 3 check_pods_by_owner "$pods_step" "$DAEMONSET_NAME" "$expected_pods" "DaemonSet에 의해 생성된 Pod" "Running|Succeeded|Completed"
	pod_ok="$VL_CHECK_OK"
	pod_http="$VL_CHECK_HTTP"

	echo ""
	local phase_ok=false
	[[ "$post_ok" == true && "$get_ok" == true && "$pod_ok" == true ]] && phase_ok=true
	if [[ "$phase_ok" == true ]]; then
		vl_log_step_pass "$pods_step"
		record_step_result "$record_step" "true" "$(end_step_timer "$record_step")" "$pod_http" "" "$(_s2_ts)"
	else
		local err_msg="DaemonSet POST, DaemonSet GET, Pod GET 중 하나 이상 실패"
		record_failure "$record_step" "$pod_http" "$err_msg"
		vl_log_step_fail "$pods_step" "$pod_http" "$err_msg"
		record_step_result "$record_step" "false" "$(end_step_timer "$record_step")" "$pod_http" "$err_msg" "$(_s2_ts)"
	fi
	_s2_finish_phase "$1" "$phase_ok" 1 1
}

# StatefulSet POST + GET + Pod + PVC
_s2_statefulset_workload_phase() {
	local -n _ssc_ref="$1"
	local -n _pvc_names_ref="$2"

	vl_log_phase_header "9.(INT-VLA-029) StatefulSet 생성 및 수정"
	((step_count++))

	local record_step="9. [AT-VLA-S02-020] [AT-VLA-S02-021] [AT-VLA-S02-022] [AT-VLA-S02-023] StatefulSet (POST/GET/Pod/PVC)"
	local post_step="9-1. [AT-VLA-S02-020] StatefulSet 생성 (POST)"
	local get_step="9-2. [AT-VLA-S02-021] StatefulSet 확인 (GET)"
	local pods_step="9-3. [AT-VLA-S02-022] StatefulSet에 의해 생성된 Pod 확인"
	local pvcs_step="9-4. [AT-VLA-S02-023] StatefulSet에 의해 생성된 PVC 확인"

	local post_ok=false get_ok=false pod_ok=false pvc_ok=false
	local post_http pod_http pvc_http pvc_names=""

	vl_log_step_open "$post_step"
	start_step_timer "$record_step"
	local payload
	payload=$(envsubst < "$TEMPLATE_DIR/statefulset.json")
	if call_api_post_with_parsing "/namespaces/$NAMESPACE/statefulsets" "$payload" "$post_step" "STATEFULSET" "$STATEFULSET_NAME"; then
		post_ok=true
		post_http="$LAST_HTTP_CODE"
		vl_log_step_pass "$post_step"
	else
		post_http="$LAST_FAILURE_HTTP_CODE"
		record_failure "$record_step" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		((failure_count++))
		vl_log_step_fail "$post_step" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	fi

	echo ""
	vl_log_step_open_wait "$get_step" "StatefulSet 생성 후 command 수행 및 PVC 생성 될 때까지 15초 대기..." 15
	local get_response get_body
	get_response=$(api_get_with_status "/namespaces/$NAMESPACE/statefulsets/$STATEFULSET_NAME" "$get_step")
	parse_api_response "$get_response"
	local get_http="$API_PARSE_HTTP_CODE"
	get_body="$API_PARSE_RESPONSE_BODY"
	echo ""
	if verify_statefulset_from_body "$get_body" "$STATEFULSET_NAME"; then
		get_ok=true
		vl_log_step_pass "$get_step"
	else
		record_failure "$get_step" "$get_http" "$get_body"
		((failure_count++))
		vl_log_step_fail "$get_step" "$get_http" "StatefulSet 생성 확인 실패"
	fi

	echo ""
	vl_log_step_open "$pods_step"
	start_step_timer "$pods_step"
	vl_capture_check_output 3 check_pods_by_owner "$pods_step" "$STATEFULSET_NAME" "2" "StatefulSet에 의해 생성된 Pod" "Running|Succeeded|Completed"
	pod_ok="$VL_CHECK_OK"
	pod_http="$VL_CHECK_HTTP"
	if [[ "$pod_ok" == "true" ]]; then
		vl_log_step_pass "$pods_step"
	else
		vl_log_step_fail "$pods_step" "$pod_http" "StatefulSet Pod 확인 실패"
	fi

	echo ""
	vl_log_step_begin "$pvcs_step"
	start_step_timer "$pvcs_step"
	vl_capture_check_output 4 check_statefulset_pvcs "$pvcs_step" "$STATEFULSET_NAME"
	pvc_ok="$VL_CHECK_OK"
	pvc_http="$VL_CHECK_HTTP"
	pvc_names="$VL_CHECK_EXTRA"

	if [[ "$pvc_ok" == "true" ]]; then
		vl_log_step_pass "$pvcs_step"
	else
		vl_log_step_fail "$pvcs_step" "$pvc_http" "StatefulSet PVC 확인 실패"
	fi

	echo ""
	local phase_ok=false
	[[ "$post_ok" == true && "$get_ok" == true && "$pod_ok" == true && "$pvc_ok" == true ]] && phase_ok=true
	if [[ "$phase_ok" == true ]]; then
		record_step_result "$record_step" "true" "$(end_step_timer "$record_step")" "$pvc_http" "" "$(_s2_ts)"
	else
		local err_msg="StatefulSet POST, StatefulSet GET, Pod GET, PVC GET 중 하나 이상 실패"
		record_failure "$record_step" "$pvc_http" "$err_msg"
		record_step_result "$record_step" "false" "$(end_step_timer "$record_step")" "$pvc_http" "$err_msg" "$(_s2_ts)"
	fi

	if [[ -n "$pvc_names" ]]; then
		echo "  📦 생성된 PVC: $pvc_names"
		add_pvc_names_to_ids "$pvc_names" "$resource_prefix"
	fi
	_pvc_names_ref="$pvc_names"
	_s2_finish_phase "$1" "$phase_ok" 1 1
}

# CronJob 4·5단계 (3단계 POST/GET 결과와 연계)
_s2_cronjob_schedule_verify_phases() {
	local -n _ssc_ref="$1"
	local cron_post_ok="$2" cron_get_ok="$3"

	# 4. Job 확인
	vl_log_phase_header "4.(INT-VLA-023) Cronjob 스케줄링에 따른 Job 생성 확인"
	((step_count++))
	local jobs_step="4-1. [AT-VLA-S02-003] CronJob Job 확인"
	vl_log_step_open "$jobs_step"
	vl_log_wait "CronJob이 실행되어 Job과 Pod가 생성될 때까지 15분 대기 중..."
	echo "    -> CronJob 스케줄에 따라 Job이 생성되고 Pod가 실행됩니다."
	echo "    -> 현재 스케줄: $CRON_SCHEDULE (3분마다 실행)"
	echo "    -> 현재 시간: $(date '+%Y-%m-%d %H:%M:%S')"
	sleep 900
	echo ""
	start_step_timer "$jobs_step"

	local jobs_ok=false jobs_http
	vl_capture_check_output 3 check_cronjob_jobs "$jobs_step" "$CRONJOB_NAME" "3"
	jobs_ok="$VL_CHECK_OK"
	jobs_http="$VL_CHECK_HTTP"

	echo ""
	if [[ "$jobs_ok" == "true" ]]; then
		record_step_result "$jobs_step" "true" "$(end_step_timer "$jobs_step")" "$jobs_http" "" "$(_s2_ts)"
		((_ssc_ref++))
		vl_log_phase_pass
	else
		local err_msg="Job 개수/상태 불일치 또는 Failed 포함"
		record_failure "$jobs_step" "$jobs_http" "$err_msg"
		record_step_result "$jobs_step" "false" "$(end_step_timer "$jobs_step")" "$jobs_http" "$err_msg" "$(_s2_ts)"
		vl_log_phase_fail
	fi
	vl_log_phase_sep

	# 5. Pod 확인 + Cron 구간 요약
	vl_log_phase_header "5.(INT-VLA-024) Job 실행 및 Job 프로세스 진행 Pod 확인"
	((step_count++))
	local pods_step="5-1. [AT-VLA-S02-004] CronJob Pod 확인"
	start_step_timer "$pods_step"

	vl_capture_check_output 3 check_pods_by_owner "$pods_step" "$CRONJOB_NAME" "3" "CronJob에 의해 생성된 Pod" "Running|Succeeded|Completed"
	local pods_ok="$VL_CHECK_OK" pods_http="$VL_CHECK_HTTP"

	echo ""
	local cron_all_ok=false
	if [[ "$pods_ok" == "true" ]]; then
		record_step_result "$pods_step" "true" "$(end_step_timer "$pods_step")" "$pods_http" "" "$(_s2_ts)"
		((_ssc_ref++))
		cron_all_ok=true
	else
		record_failure "$pods_step" "$pods_http" "Pod 개수/상태 불일치"
		record_step_result "$pods_step" "false" "$(end_step_timer "$pods_step")" "$pods_http" "Pod 개수/상태 불일치" "$(_s2_ts)"
	fi

	if [[ "$cron_all_ok" == true && "$cron_post_ok" == "true" && "$cron_get_ok" == "true" && "$jobs_ok" == "true" ]]; then
		vl_log_step_pass "CronJob 구간 요약: 생성·Job·Pod 검증 모두 성공"
	else
		vl_log_step_fail "CronJob 구간 요약: 생성·Job·Pod 중 일부 실패"
	fi
	if [[ "$pods_ok" == "true" ]]; then
		vl_log_phase_pass
	else
		vl_log_phase_fail
	fi
	sleep 10
	vl_log_phase_sep
}

TEMPLATE_DIR="$PROJECT_ROOT/templates/s2"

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

	if _cnt=$(viol_resolve_worker_node_count "시나리오2 NODE_NUM: nodes"); then
		NODE_NUM="$_cnt"
	fi
	export NODE_NUM="${NODE_NUM:-}"

	local stage_count=9
	local stage_success_count=0
	local pvc_names=""

	# 1. PV 2개 생성
	vl_log_phase_header "1.(INT-VLA-028) 스토리지 클래스를 대신할 PV 생성(StatefulSet 생성용)"
	((step_count++))

	local step_pv1="1-1. [AT-VLA-S02-018] [AT-VLA-S02-019] PV1 생성 및 확인 (POST/GET)"
	_s2_create_and_verify_pv "pv1.json" \
		"1-1. [AT-VLA-S02-018] PV1 생성 (POST)" \
		"1-2. [AT-VLA-S02-019] PV1 확인 (GET)" \
		"$step_pv1" "$PV1_NAME" "PV1" "PV1 생성 실패" "$step_pv1" 1 1
	local pv1_post_ok="$S2_PV_POST_OK" pv1_get_ok="$S2_PV_GET_OK" pv1_http="$S2_PV_HTTP_CODE"

	echo ""
	local step_pv2="1-3. [AT-VLA-S02-018] [AT-VLA-S02-019] PV2 생성 및 확인 (POST/GET)"
	_s2_create_and_verify_pv "pv2.json" \
		"1-3. [AT-VLA-S02-018] PV2 생성 (POST)" \
		"1-4. [AT-VLA-S02-019] PV2 확인 (GET)" \
		"$step_pv2" "$PV2_NAME" "PV2" "PV2 생성 실패" "$step_pv2" 1

	local pv2_post_ok="$S2_PV_POST_OK" pv2_get_ok="$S2_PV_GET_OK" pv2_http="$S2_PV_HTTP_CODE"
	local phase1_ok=false
	[[ "$pv1_post_ok" == "true" && "$pv1_get_ok" == "true" && "$pv2_post_ok" == "true" && "$pv2_get_ok" == "true" ]] && phase1_ok=true
	local fail_http="$pv1_http"
	[[ "$pv1_post_ok" == "true" && "$pv1_get_ok" == "true" ]] && fail_http="$pv2_http"
	_s2_finish_phase stage_success_count "$phase1_ok" 1 1 \
		"1.(INT-VLA-028) PV 2개 생성" "$fail_http" "PV1/PV2 생성 중 하나 이상 실패"

	# 2. PV Available 상태 확인
	vl_log_phase_header "2.(INT-VLA-028) PV Available(Bound) 상태 확인"
	((step_count++))
	local step2="2-1. [AT-VLA-S02-019] PV Available(Bound) 상태 확인"
	vl_log_step_open_wait "$step2" "PV 상태 확인을 위해 5초 대기중.." 5

	local pv1_ok=false pv2_ok=false pv1_http pv2_http
	local resp body
	resp=$(api_get_with_status "/persistentvolumes/$PV1_NAME" "PV1 상태 확인")
	parse_api_response "$resp"
	pv1_http="$API_PARSE_HTTP_CODE"
	body="$API_PARSE_RESPONSE_BODY"
	evaluate_pv_available_from_body "$body" "PV1" && pv1_ok="$VL_PV_AVAILABLE_OK"

	resp=$(api_get_with_status "/persistentvolumes/$PV2_NAME" "PV2 상태 확인")
	parse_api_response "$resp"
	pv2_http="$API_PARSE_HTTP_CODE"
	body="$API_PARSE_RESPONSE_BODY"
	evaluate_pv_available_from_body "$body" "PV2" && pv2_ok="$VL_PV_AVAILABLE_OK"

	local phase2_ok=false
	[[ "$pv1_ok" == "true" && "$pv2_ok" == "true" ]] && phase2_ok=true
	fail_http="$pv1_http"
	[[ "$pv1_ok" != "true" ]] || fail_http="$pv2_http"
	if [[ "$phase2_ok" == true ]]; then
		record_step_result "$step2" "true" "$(end_step_timer "$step2")" "$pv1_http" "" "$(_s2_ts)"
	else
		record_step_result "$step2" "false" "$(end_step_timer "$step2")" "$fail_http" "PV1/PV2가 아직 Available되지 않음" "$(_s2_ts)"
	fi
	_s2_finish_phase stage_success_count "$phase2_ok" 1 1 "$step2" "$fail_http" "PV1/PV2가 아직 Available되지 않음"

	# 3. CronJob 생성
	_s2_post_get_phase stage_success_count \
		"3.(INT-VLA-022) Cronjob 스케줄 작성" \
		"3-1. [AT-VLA-S02-001] [AT-VLA-S02-002] CronJob 생성 (POST/GET)" \
		"3-1. [AT-VLA-S02-001] CronJob 생성 (POST)" \
		"/namespaces/$NAMESPACE/cronjobs" "cronjob.json" \
		"CRONJOB" "$CRONJOB_NAME" "CronJob 생성 실패" \
		"3-2. [AT-VLA-S02-002] CronJob 확인 (GET)" \
		"/namespaces/$NAMESPACE/cronjobs/$CRONJOB_NAME" verify_cronjob_from_body

	local cron_post_ok="$S2_POST_OK" cron_get_ok="$S2_GET_OK"

	# 4·5. CronJob 스케줄 검증
	_s2_cronjob_schedule_verify_phases stage_success_count "$cron_post_ok" "$cron_get_ok"

	# 6. Job 정상 동작
	_s2_job_workload_phase stage_success_count \
		"6.(INT-VLA-025) Job 단독 생성 및 실행(정상 동작)" \
		"6. [AT-VLA-S02-006] [AT-VLA-S02-007] [AT-VLA-S02-008] Job 정상동작 (POST/GET/Pod)" \
		"6-1. [AT-VLA-S02-006] Job 생성 (정상 동작) (POST)" "job-success.json" "JOB1" "$JOB1_NAME" \
		"6-2. [AT-VLA-S02-007] Job 확인 (정상 동작) (GET)" \
		"Job이 생성되고 Command 수행 완료 될때까지 10초 대기..." "정상 동작 Job" \
		"6-3. [AT-VLA-S02-008] Job에 의해 생성된 Pod 확인 (정상 동작)" "$JOB1_NAME" \
		"Running|Succeeded|Completed" 10 "  🔍 Job에 의해 생성된 Pod 확인 중...\n"

	# 7. Job 오류 동작
	_s2_job_workload_phase stage_success_count \
		"7.(INT-VLA-026) Job 단독 생성 및 실행(오류 동작)" \
		"7. [AT-VLA-S02-010] [AT-VLA-S02-011] [AT-VLA-S02-012] Job 오류동작 (POST/GET/Pod)" \
		"7-1. [AT-VLA-S02-010] Job 생성 (오류 동작) (POST)" "job-fail.json" "JOB2" "$JOB2_NAME" \
		"7-2. [AT-VLA-S02-011] Job 확인 (오류 동작) (GET)" \
		"Job이 생성되고 목록에 나타날 때까지 10초 대기..." "오류 동작 Job" \
		"7-3. [AT-VLA-S02-012] Job에 의해 생성된 Pod 확인 (오류 동작)" "$JOB2_NAME" \
		"Failed|StartError" 15 "  🔍 Job에 의해 생성된 Pod 확인 중..."

	# 8. DaemonSet
	_s2_daemonset_workload_phase stage_success_count

	# 9. StatefulSet
	_s2_statefulset_workload_phase stage_success_count pvc_names

	# 시나리오 완료
	local duration
	duration=$(end_scenario_timer "$scenario_name")
	local stage_failure_count=$((stage_count - stage_success_count))

	echo ""
	ui_divider thin "${VL_LOG_PHASE_DIVIDER_WIDTH:-100}"
	echo "✅ 생성된 리소스들:"
	echo " * PV1: $PV1_NAME"
	echo " * PV2: $PV2_NAME"
	echo " * CronJob: $CRONJOB_NAME"
	echo " * Job (정상 동작): $JOB1_NAME"
	echo " * Job (오류 동작): $JOB2_NAME"
	echo " * DaemonSet: $DAEMONSET_NAME"
	echo " * StatefulSet: $STATEFULSET_NAME"
	[[ -n "$pvc_names" ]] && echo " * PVC ( by.statefulset): $pvc_names"

	print_scenario_result "$scenario_name" "$duration" "$stage_count" "$stage_success_count" "$stage_failure_count"

	local _success=0
	[[ $stage_failure_count -eq 0 ]] && _success=1

	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}
