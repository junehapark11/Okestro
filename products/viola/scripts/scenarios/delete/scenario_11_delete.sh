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

S11_SC_PVC_WAIT_MAX="${S11_SC_PVC_WAIT_MAX:-5}"
S11_SC_PVC_WAIT_SEC="${S11_SC_PVC_WAIT_SEC:-30}"

# -----------------------------------------------------------------------------
# Step 결과 · API
# -----------------------------------------------------------------------------

_s11d_line() {
	local kind="$1" int_id="$2" at_id="$3" title="$4"
	case "$kind" in
		PASS) printf '  ✅ PASS | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		FAIL) printf '  ❌ FAIL | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		SKIP) printf '  ⚠️ SKIP | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
	esac
}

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

_s11d_begin_step() {
	((step_count++))
	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$1"
}

_s11d_now() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

# ids 값 없으면 prefix+suffix 로 폴백
_s11d_name() {
	local cur="$1" suffix="$2"
	if [[ -n "$cur" ]]; then
		printf '%s' "$cur"
	elif [[ -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
		printf '%s' "${RESOURCE_PREFIX_NAME}${suffix}"
	fi
}

# GET(무음) → DELETE → PASS/FAIL/SKIP | INT | AT | 제목
_s11d_one() {
	local title="$1" resource_type="$2" resource_name="$3" at_id="$4" int_id="$5" phase_no="$6"
	local step_delete="[${at_id}] ${title}"
	local api_endpoint ts

	((step_count++))
	vl_log_phase_header "${phase_no}.(${int_id}) ${title}"
	echo ""

	if [[ -z "$resource_name" ]]; then
		_s11d_skip "$int_id" "$at_id" "$title" "ids.env에 저장된 ID가 없어 삭제를 건너뜁니다."
		return 0
	fi

	api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
	if [[ -z "$api_endpoint" ]]; then
		_s11d_fail "$step_delete" "422" "지원하지 않는 리소스 타입" "$int_id" "$at_id" "$title"
		return 1
	fi

	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_delete"
	ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	_s11d_quiet_get "$api_endpoint" "$step_delete"

	if ! api_response_body_success "$S11D_GET_BODY"; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		end_step_timer "$step_delete" >/dev/null || true
		_s11d_skip "$int_id" "$at_id" "$title" "조회된 리소스가 없어 삭제를 건너뜁니다."
		return 0
	fi

	record_step_result "$step_delete" "true" "$(end_step_timer "$step_delete")" "$S11D_GET_HTTP" "" "$ts"
	export VL_LOG_STEP_OPEN_DONE=1

	if delete_single_resource "$resource_type" "$resource_name" "$step_delete"; then
		((success_count++))
		_s11d_line PASS "$int_id" "$at_id" "$title"
		return 0
	fi

	((failure_count++))
	unset VL_LOG_API_FAIL_SUMMARY_DONE
	_s11d_line FAIL "$int_id" "$at_id" "$title"
	return 1
}

# -----------------------------------------------------------------------------
# PVC (StorageClass 목록 → 소유 PVC만 삭제)
# -----------------------------------------------------------------------------

_s11d_phase_pass() {
	local step_name="$1" http_code="$2" ts="$3" int_id="$4" title="$5"
	record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
	((success_count++))
	echo ""
	printf '  ✅ PASS | %s | %s\n' "$int_id" "$title"
}

_s11d_phase_fail() {
	local step_name="$1" http_code="$2" detail="$3" ts="$4" int_id="$5" title="$6"
	record_failure "$step_name" "$http_code" "$detail"
	record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$detail" "$ts"
	((failure_count++))
	unset VL_LOG_API_FAIL_SUMMARY_DONE
	echo ""
	printf '  ❌ FAIL | %s | %s\n' "$int_id" "$title"
}

_s11d_pvc_result() {
	local ok="$1"
	echo ""
	if [[ "$ok" == true ]]; then
		printf '  ✅ PASS | MariaDB용 PVC 삭제\n'
	else
		echo ""
		printf '  ❌ FAIL | MariaDB용 PVC 삭제\n'
	fi
	echo ""
	echo ""
}

_s11d_sub_delete() {
	local sub_no="$1" title="$2" resource_type="$3" resource_name="$4"
	local step_name="${sub_no}. ${title}"
	local api_endpoint ts

	((step_count++))
	echo "$step_name"
	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')

	api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
	if [[ -z "$api_endpoint" || -z "$resource_name" ]]; then
		_s11d_pvc_result false
		record_failure "$step_name" "422" "삭제 대상 없음"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "422" "삭제 대상 없음" "$ts"
		((failure_count++))
		return 1
	fi

	export VL_API_RESOURCE_NAME="$resource_name"
	if call_api_delete_with_parsing "$api_endpoint" "$step_name" "$resource_name"; then
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-200}" "" "$ts"
		((success_count++))
		unset VL_API_RESOURCE_NAME
		return 0
	fi
	record_failure "$step_name" "${LAST_FAILURE_HTTP_CODE:-}" "${LAST_FAILURE_MESSAGE:-}"
	record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" \
		"${LAST_FAILURE_HTTP_CODE:-}" "${LAST_FAILURE_MESSAGE:-}" "$ts"
	((failure_count++))
	unset VL_LOG_API_FAIL_SUMMARY_DONE VL_API_RESOURCE_NAME
	_s11d_pvc_result false
	return 1
}

# 삭제 후 목록에서 사라질 때까지 대기 (기본 30초 × 최대 5회)
_s11d_wait_pvc_gone() {
	local name="$1" sc_name="${2:-}"
	local max_retry="${S11_SC_PVC_WAIT_MAX:-5}" wait_sec="${S11_SC_PVC_WAIT_SEC:-30}"
	local attempt=0

	echo "  ⏳ PVC 삭제 상태 확인 중... (${wait_sec}초 간격, 최대 ${max_retry}회)"
	while (( attempt < max_retry )); do
		sleep "$wait_sec"
		if [[ -n "$sc_name" ]]; then
			local chk_resp hit saved_quiet="${VL_API_PRINT_QUIET:-}"
			VL_API_PRINT_QUIET=1
			chk_resp=$(storageclass_fetch_pvcs "$sc_name" "PVC 상태 확인")
			parse_api_response "$chk_resp"
			if [[ -n "$saved_quiet" ]]; then
				VL_API_PRINT_QUIET="$saved_quiet"
			else
				unset VL_API_PRINT_QUIET
			fi
			hit=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r --arg n "$name" \
				'.data[]? | select(.name == $n) | .name // empty' 2>/dev/null)
			[[ -z "$hit" || "$hit" == "null" ]] && return 0
		else
			_s11d_quiet_get "/namespaces/$NAMESPACE/persistentvolumeclaims/$name" "PVC 상태 확인"
			if ! api_response_body_success "$S11D_GET_BODY"; then
				unset VL_LOG_API_FAIL_SUMMARY_DONE
				return 0
			fi
		fi
		((attempt++))
	done
	echo -e "  ${YELLOW}⚠️ 최대 재시도 후에도 PVC가 남아 있습니다 (${name}).${NC}"
	return 0
}

_s11d_pvc_pass_empty() {
	local step_name="$1" ts="$2" message="${3:-접두사와 일치하는 PVC가 없습니다.}"
	_s11d_confirm "$message"
	echo "  ℹ️ 삭제할 PVC가 없어 삭제를 건너뜁니다."
	_s11d_phase_pass "$step_name" "200" "$ts" "INT-VLA-117" "MariaDB PVC 삭제"
}

_s11d_pvc_delete_matches() {
	local phase_no="$1"
	shift
	local -a match_items=("$@")
	local int_id="INT-VLA-117" title="MariaDB PVC 삭제"
	local sub=0 ok=true item pvc_name pv_name

	echo "  🔍 삭제 대상 PVC 확인 중..."
	echo ""

	for item in "${match_items[@]}"; do
		pvc_name=$(echo "$item" | jq -r '.name // empty')
		pv_name=$(echo "$item" | jq -r '.persistentVolume // empty')
		[[ -z "$pvc_name" || "$pvc_name" == "null" ]] && continue

		echo "  📄 확인 결과"
		viola_api_kv_line "pvc" "$pvc_name"
		[[ -n "$pv_name" && "$pv_name" != "null" ]] && viola_api_kv_line "pv" "$pv_name"
		echo ""

		((sub++))
		if _s11d_sub_delete "${phase_no}-${sub}" "MariaDB용 PVC 삭제 (DELETE)" "PVC" "$pvc_name"; then
			_s11d_wait_pvc_gone "$pvc_name" "${STORAGE_CLASS_NAME:-}"
			_s11d_pvc_result true
		else
			ok=false
		fi
	done

	if [[ "$ok" == true ]]; then
		printf '  ✅ PASS | %s | %s\n' "$int_id" "$title"
	else
		printf '  ❌ FAIL | %s | %s\n' "$int_id" "$title"
	fi
	[[ "$ok" == true ]]
}

_s11d_sc_pvc() {
	local -n _phase_num=$1
	local sts_name="$2"
	local int_id="INT-VLA-117" title="MariaDB PVC 삭제"
	local step_name="MariaDB PVC 삭제"
	local pvc_body="" pvc_pfx item
	local -a matches=()

	((_phase_num++))
	pvc_pfx=$(storage_pvc_prefix_for_mariadb_sts "$sts_name") || true

	vl_log_phase_header "${_phase_num}.(${int_id}) ${title}"
	echo ""
	echo "  ℹ️ 시나리오 11에서 생성된 PVC만 삭제합니다."
	viola_api_kv_line "prefix" "${pvc_pfx:--}"
	echo ""

	if [[ -z "${STORAGE_CLASS_NAME:-}" ]]; then
		_s11d_begin_step "$step_name"
		_s11d_pvc_pass_empty "$step_name" "$(_s11d_now)" "StorageClass 정보가 없습니다."
		return 0
	fi

	_s11d_quiet_get "/storage-class/$STORAGE_CLASS_NAME/pvc" "$step_name"
	if ! api_response_body_success "$S11D_GET_BODY"; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		_s11d_begin_step "$step_name"
		_s11d_confirm "StorageClass PVC 목록 조회에 실패했습니다."
		_s11d_phase_fail "$step_name" "${S11D_GET_HTTP:-}" "${S11D_GET_BODY:-}" "$(_s11d_now)" "$int_id" "$title"
		return 1
	fi
	pvc_body="$S11D_GET_BODY"

	while read -r item; do
		[[ -z "$item" ]] && continue
		local pvc_name
		pvc_name=$(echo "$item" | jq -r '.name // empty')
		storage_pvc_is_owned_from_ids "$pvc_name" "s11" || continue
		matches+=("$item")
	done < <(echo "$pvc_body" | jq -c '.data[]?' 2>/dev/null)

	if [[ ${#matches[@]} -eq 0 ]]; then
		_s11d_begin_step "$step_name"
		_s11d_pvc_pass_empty "$step_name" "$(_s11d_now)"
		return 0
	fi

	_s11d_pvc_delete_matches "$_phase_num" "${matches[@]}"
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

	if ! load_resource_ids 11; then
		echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
		return 1
	fi

	vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

	local statefulset_name configmap_name sql_job_name
	local service_headless_name service_name secret_name
	local phase_num=0 item

	statefulset_name="$(_s11d_name "${STATEFULSET_NAME:-}" "-mariadb")"
	export STATEFULSET_NAME="$statefulset_name"
	configmap_name="$(_s11d_name "${CONFIGMAP_NAME:-}" "-mariadb-persist-cm")"
	sql_job_name="$(_s11d_name "${SQL_CHECK_JOB_NAME:-}" "-mariadb-sql-post-upgrade")"
	secret_name="$(_s11d_name "${SECRET_NAME:-}" "-mariadb-auth")"
	service_headless_name="${SERVICE_1_NAME:-${SERVICE_HEADLESS_NAME:-}}"
	[[ -z "$service_headless_name" ]] && service_headless_name="$(_s11d_name "" "-mariadb-headless")"
	service_name="${SERVICE_2_NAME:-${SERVICE_NAME:-}}"
	[[ -z "$service_name" ]] && service_name="$(_s11d_name "" "-mariadb-primary")"

	# title:type:name:AT:INT — 의존성 역순
	for item in \
		"MariaDB StatefulSet 삭제 (DELETE):StatefulSet:${statefulset_name}:AT-VLA-S11-028:INT-VLA-117" \
		"데이터 생성 Job 삭제 (DELETE):Job:${sql_job_name}:AT-VLA-S11-029:INT-VLA-119" \
		"MariaDB ClusterIP Service 삭제 (DELETE):Service:${service_name}:AT-VLA-S11-026:INT-VLA-116" \
		"MariaDB Headless Service 삭제 (DELETE):Service:${service_headless_name}:AT-VLA-S11-025:INT-VLA-116" \
		"MariaDB 인증 Secret 삭제 (DELETE):Secret:${secret_name}:AT-VLA-S11-024:INT-VLA-114" \
		"데이터 지속성 검증용 ConfigMap 삭제 (DELETE):ConfigMap:${configmap_name}:AT-VLA-S11-027:INT-VLA-117"
	do
		local title resource_type resource_name at_id int_id
		IFS=':' read -r title resource_type resource_name at_id int_id <<< "$item"
		((phase_num++))
		_s11d_one "$title" "$resource_type" "$resource_name" "$at_id" "$int_id" "$phase_num"
	done

	_s11d_sc_pvc phase_num "$statefulset_name"

	local duration _success=0
	duration=$(end_scenario_timer "$scenario_name")
	print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count" "$skip_count"
	[[ $failure_count -eq 0 ]] && _success=1
	unset VL_LOG_OMIT_API_STEP_FAIL
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
