#!/bin/bash
# =============================================================================
# 시나리오 11: CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 - 리소스 삭제
# =============================================================================
# AT/INT/tc_name 매핑: report/tc_registry/viola/s11_auto_mat.tsv (DELETE 024~029)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

# -----------------------------------------------------------------------------
# Step 결과 · API
# -----------------------------------------------------------------------------

_s11d_line() { vl_log_delete_tc_line "$@"; }

_s11d_confirm() {
	echo "  📄 확인 결과"
	viola_api_kv_line "message" "$1"
	echo ""
}

_s11d_skip() {
	local int_id="$1" at_id="$2" title="$3" message="$4"
	_s11d_confirm "$message"
	((skip_count++)) || true
	_s11d_line SKIP "$int_id" "$at_id" "$title"
}

_s11d_fail() {
	local step_name="$1" http_code="$2" detail="$3" int_id="$4" at_id="$5" title="$6"
	((failure_count++))
	record_failure "$step_name" "$http_code" "$detail"
	if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" == "1" ]]; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
	else
		viola_parse_api_failure "$http_code" "${detail:-}"
		declare -f _vl_log_api_emit_failure_block &>/dev/null && \
			_vl_log_api_emit_failure_block "$http_code" "$VIOLA_FAIL_RESULT_CODE" "$VIOLA_FAIL_SUCCESS" "$VIOLA_FAIL_RAW_MESSAGE"
	fi
	_s11d_line FAIL "$int_id" "$at_id" "$title"
}

_s11d_quiet_get() {
	local endpoint="$1" label="$2" resp
	local saved_quiet="${VL_API_PRINT_QUIET:-}"
	VL_API_PRINT_QUIET=1
	resp=$(api_get_with_status "$endpoint" "$label")
	parse_api_response "$resp"
	if [[ -n "$saved_quiet" ]]; then
		VL_API_PRINT_QUIET="$saved_quiet"
	else
		unset VL_API_PRINT_QUIET
	fi
	S11D_GET_HTTP="$API_PARSE_HTTP_CODE"
	S11D_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

# ids 값 없으면 prefix+suffix 로 폴백
_s11d_name() {
	local cur="$1" suffix="$2"
	if [[ -n "$cur" ]]; then
		printf '%s' "$cur"
	elif [[ -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
		printf '%s' "${RESOURCE_PREFIX_NAME}${suffix}"
	fi
}

_s11d_one() {
	vl_log_delete_tc_one "$@"
}

# -----------------------------------------------------------------------------
# PVC (StorageClass 목록 → 소유 PVC만 삭제, StatefulSet와 동일 tc_one)
# -----------------------------------------------------------------------------

_s11d_sc_pvc() {
	local -n _phase_num=$1
	local sts_name="$2"
	local title="MariaDB StatefulSet pvc 삭제 (DELETE)"
	local at_id="AT-VLA-S11-029" int_id="INT-VLA-117"
	local pvc_body="" pvc_pfx item pvc_name
	local -a pvc_names=()

	pvc_pfx=$(storage_pvc_prefix_for_mariadb_sts "$sts_name") || true

	if [[ -z "${STORAGE_CLASS_NAME:-}" ]]; then
		((_phase_num++))
		((step_count++)) || true
		vl_log_phase_header "${_phase_num}.(${int_id}) ${title}"
		echo ""
		_s11d_skip "$int_id" "$at_id" "$title" "StorageClass 정보가 없습니다."
		return 0
	fi

	_s11d_quiet_get "/storage-class/$STORAGE_CLASS_NAME/pvc" "$title"
	if ! api_response_body_success "$S11D_GET_BODY"; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		((_phase_num++))
		((step_count++)) || true
		vl_log_phase_header "${_phase_num}.(${int_id}) ${title}"
		echo ""
		_s11d_fail "$title" "${S11D_GET_HTTP:-}" "${S11D_GET_BODY:-}" "$int_id" "$at_id" "$title"
		return 1
	fi
	pvc_body="$S11D_GET_BODY"

	while read -r item; do
		[[ -z "$item" ]] && continue
		pvc_name=$(echo "$item" | jq -r '.name // empty')
		[[ -z "$pvc_name" || "$pvc_name" == "null" ]] && continue
		storage_pvc_is_owned_from_ids "$pvc_name" "s11" || continue
		pvc_names+=("$pvc_name")
	done < <(echo "$pvc_body" | jq -c '.data[]?' 2>/dev/null)

	if [[ ${#pvc_names[@]} -eq 0 ]]; then
		((_phase_num++))
		((step_count++)) || true
		vl_log_phase_header "${_phase_num}.(${int_id}) ${title}"
		echo ""
		_s11d_skip "$int_id" "$at_id" "$title" \
			"접두사(${pvc_pfx:--})와 일치하는 PVC가 없습니다."
		return 0
	fi

	local pvc_rc=0
	for pvc_name in "${pvc_names[@]}"; do
		((_phase_num++))
		if ! _s11d_one "$title" "PVC" "$pvc_name" "$at_id" "$int_id" "$_phase_num"; then
			pvc_rc=1
		fi
	done
	return "$pvc_rc"
}

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------

scenario_11_csi_mariadb_delete() {
	local scenario_name="11. CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 - 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_11_delete" "delete"
	export VL_LOG_OMIT_API_STEP_FAIL=1

	unset TC_REPORT_CONSOLE_ONLY TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR \
		TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV

	_s11_delete_one_run() {
		vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

		local statefulset_name configmap_name sql_job_name
		local service_headless_name service_name secret_name
		local phase_num=0 item title resource_type resource_name at_id int_id
		local _fail_before=${failure_count:-0}

		statefulset_name="$(_s11d_name "${STATEFULSET_NAME:-}" "-mariadb")"
		export STATEFULSET_NAME="$statefulset_name"
		configmap_name="$(_s11d_name "${CONFIGMAP_NAME:-}" "-mariadb-persist-cm")"
		sql_job_name="$(_s11d_name "${SQL_CHECK_JOB_NAME:-}" "-mariadb-sql-post-upgrade")"
		secret_name="$(_s11d_name "${SECRET_NAME:-}" "-mariadb-auth")"
		service_headless_name="${SERVICE_1_NAME:-${SERVICE_HEADLESS_NAME:-}}"
		[[ -z "$service_headless_name" ]] && service_headless_name="$(_s11d_name "" "-mariadb-headless")"
		service_name="${SERVICE_2_NAME:-${SERVICE_NAME:-}}"
		[[ -z "$service_name" ]] && service_name="$(_s11d_name "" "-mariadb-primary")"

		for item in \
			"MariaDB StatefulSet 삭제 (DELETE):StatefulSet:${statefulset_name}:AT-VLA-S11-028:INT-VLA-117" \
			"데이터 생성 Job 삭제 (DELETE):Job:${sql_job_name}:AT-VLA-S11-030:INT-VLA-119" \
			"MariaDB ClusterIP Service 삭제 (DELETE):Service:${service_name}:AT-VLA-S11-026:INT-VLA-116" \
			"MariaDB Headless Service 삭제 (DELETE):Service:${service_headless_name}:AT-VLA-S11-025:INT-VLA-116" \
			"MariaDB 인증 Secret 삭제 (DELETE):Secret:${secret_name}:AT-VLA-S11-024:INT-VLA-114" \
			"데이터 지속성 검증용 ConfigMap 삭제 (DELETE):ConfigMap:${configmap_name}:AT-VLA-S11-027:INT-VLA-117"
		do
			IFS=':' read -r title resource_type resource_name at_id int_id <<< "$item"
			((phase_num++))
			_s11d_one "$title" "$resource_type" "$resource_name" "$at_id" "$int_id" "$phase_num"
		done

		# StorageClass 는 공유라 삭제하지 않음. SKIP으로 남은 ids가 있으면 run 유지.
		if _s11d_sc_pvc phase_num "$statefulset_name" \
			&& [[ ${failure_count:-0} -eq $_fail_before ]] \
			&& [[ -n "${RESOURCE_PREFIX_NAME:-}" ]] \
			&& declare -f viola_ids_latest_has_remaining_resources >/dev/null 2>&1 \
			&& ! viola_ids_latest_has_remaining_resources "$(viola_ids_file)" \
			&& declare -f viola_ids_remove_run_prefix >/dev/null 2>&1; then
			viola_ids_remove_run_prefix "$(viola_ids_file)" "$RESOURCE_PREFIX_NAME"
		fi
	}
	if ! viola_ids_each_delete_run 11 _s11_delete_one_run; then
		return 1
	fi

	local duration _success=0
	duration=$(end_scenario_timer "$scenario_name")
	print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count" "$skip_count"
	[[ $failure_count -eq 0 ]] && _success=1
	unset VL_LOG_OMIT_API_STEP_FAIL
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
