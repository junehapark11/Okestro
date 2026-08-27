#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 10: GPU 사용 Pod 부하 확인 (Delete)
# =============================================================================
# AT/INT/tc_name 매핑: report/tc_registry/viola/s10_auto_mat.tsv

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

TEMPLATE_DIR="$PROJECT_ROOT/templates/s10"

# -----------------------------------------------------------------------------
# s10 delete 전용 출력 (공용 vl_log_delete_show_target 미사용)
# -----------------------------------------------------------------------------

scen10d_kv() {
	local label="$1" value="$2"
	if declare -f viola_api_kv_line &>/dev/null; then
		viola_api_kv_line "$label" "$value"
	else
		printf '     %-*s : %s\n' "${VIOLA_API_KV_LABEL_WIDTH:-20}" "$label" "$value"
	fi
}

scen10d_disp() {
	local v="${1:-}"
	[[ -n "$v" && "$v" != "-" ]] && printf '%s' "$v" || printf '%s' "-"
}

scen10d_show_target() {
	local scenario_name="${1:-}" prefix="${2:-}"
	local w="${VIOLA_API_KV_LABEL_WIDTH:-20}"
	echo ""
	echo "🎯 삭제 대상"
	printf '   %-*s : %s\n' "$w" "Scenario" "$(scen10d_disp "$scenario_name")"
	printf '   %-*s : %s\n' "$w" "Resource prefix" "$(scen10d_disp "$prefix")"
	echo ""
}

scen10d_print_precheck_result() {
	local cluster="${1:-}" provider="${2:-}" namespace="${3:-}" pod="${4:-}"
	echo "  📄 확인 결과"
	scen10d_kv "clusterName" "$(scen10d_disp "$cluster")"
	scen10d_kv "providerName" "$(scen10d_disp "$provider")"
	scen10d_kv "namespace" "$(scen10d_disp "$namespace")"
	scen10d_kv "pod" "$(scen10d_disp "$pod")"
	echo ""
}

scen10d_abort() {
	local scenario_name="$1"
	echo "  ⛔ 리소스 삭제를 종료합니다."
	echo ""
	scen10_delete_clear_cluster_api_headers
	unset TC_REPORT_CONSOLE_ONLY
	end_scenario_timer "$scenario_name" >/dev/null
	finish_scenario_with_logging "$scenario_name" 0 1
	return 1
}

scen10d_line() {
	local kind="$1" int_id="$2" at_id="$3" title="$4"
	case "$kind" in
		PASS) printf '  ✅ PASS | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		FAIL) printf '  ❌ FAIL | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		SKIP) printf '  ⚠️ SKIP | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
	esac
}

scen10d_skip() {
	local int_id="$1" at_id="$2" title="$3" message="$4"
	echo "  📄 확인 결과"
	scen10d_kv "message" "$message"
	echo ""
	((skip_count++)) || true
	scen10d_line SKIP "$int_id" "$at_id" "$title"
}

scen10d_quiet_get() {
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
	S10D_GET_HTTP="$API_PARSE_HTTP_CODE"
	S10D_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

# GET(quiet) → DELETE. PASS/FAIL/SKIP | INT | AT | 제목
# return: 0=pass/skip, 1=fail
scen10d_delete_one() {
	local title="$1" at_id="$2" int_id="$3" phase_no="$4"
	local resource_type="$5" resource_name="$6" get_endpoint="$7"
	local step_delete="[${at_id}] ${title}"
	local ts

	((step_count++))
	vl_log_phase_header "${phase_no}.(${int_id}) ${title}"
	echo ""

	if [[ -z "$resource_name" ]]; then
		scen10d_skip "$int_id" "$at_id" "$title" "ids.env에 저장된 ID가 없어 삭제를 건너뜁니다."
		return 0
	fi

	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_delete"
	ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	scen10d_quiet_get "$get_endpoint" "$step_delete"

	if ! api_response_body_success "$S10D_GET_BODY"; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		end_step_timer "$step_delete" >/dev/null || true
		scen10d_skip "$int_id" "$at_id" "$title" "조회된 리소스가 없어 삭제를 건너뜁니다."
		return 0
	fi

	record_step_result "$step_delete" "true" "$(end_step_timer "$step_delete")" \
		"$S10D_GET_HTTP" "" "$ts"
	export VL_LOG_STEP_OPEN_DONE=1

	local delete_ok=false
	local saved_omit="${VL_LOG_OMIT_API_STEP_FAIL:-}"
	export VL_LOG_OMIT_API_STEP_FAIL=1
	case "$resource_type" in
		Namespace)
			if delete_s10_namespace_multi_cluster "$step_delete"; then
				delete_ok=true
			fi
			;;
		*)
			if delete_single_resource "$resource_type" "$resource_name" "$step_delete"; then
				delete_ok=true
			fi
			;;
	esac
	if [[ -n "$saved_omit" ]]; then
		VL_LOG_OMIT_API_STEP_FAIL="$saved_omit"
	else
		unset VL_LOG_OMIT_API_STEP_FAIL
	fi

	if [[ "$delete_ok" == true ]]; then
		((success_count++))
		scen10d_line PASS "$int_id" "$at_id" "$title"
		return 0
	fi

	((failure_count++))
	unset VL_LOG_API_FAIL_SUMMARY_DONE
	scen10d_line FAIL "$int_id" "$at_id" "$title"
	return 1
}

# GPU 클러스터 provider 헤더 (create와 동일 — token reload 후에도 유지)
scen10_delete_set_cluster_api_headers() {
	local provider_id="${1:-}" provider_name="${2:-}"
	[[ -n "$provider_id" ]] && export VL_HTTP_PROVIDER_ID="$provider_id" || unset VL_HTTP_PROVIDER_ID
	if [[ -n "$provider_name" && "$provider_name" != "-" ]]; then
		export VL_HTTP_PROVIDER_NAME="$provider_name"
	else
		unset VL_HTTP_PROVIDER_NAME
	fi
}

scen10_delete_clear_cluster_api_headers() {
	unset VL_HTTP_PROVIDER_ID VL_HTTP_PROVIDER_NAME
}

# multi-cluster DELETE /multi-cluster/namespaces (body: namespace_delete.json)
delete_s10_namespace_multi_cluster() {
	local step_name="$1"

	if [[ -z "$NAMESPACE" ]]; then
		echo "❌ Namespace 이름이 지정되지 않았습니다."
		return 1
	fi

	local body_json
	body_json=$(envsubst '$NAMESPACE $X_PROVIDER_ID' < "$TEMPLATE_DIR/namespace_delete.json")

	start_step_timer_once "$step_name"
	local api_response
	api_response=$(api_delete_with_status "/multi-cluster/namespaces" "$step_name" "$body_json")
	parse_api_response "$api_response"
	local http_code="$API_PARSE_HTTP_CODE"
	local response_body="$API_PARSE_RESPONSE_BODY"

	export LAST_HTTP_CODE="$http_code"
	if [[ "$http_code" =~ ^(200|201|202|204)$ ]]; then
		print_api_success "🗑️ DELETE 결과:" "$http_code" "$response_body" \
			"🗑️ DELETE 성공: HTTP $http_code, $NAMESPACE 삭제 완료"
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" \
			"$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 0
	fi

	viola_parse_api_failure "$http_code" "$response_body"
	export LAST_HTTP_CODE="$http_code"
	export LAST_FAILURE_MESSAGE="${VIOLA_FAIL_RAW_MESSAGE:-$response_body}"
	if [[ "${VL_CLEANUP_TREAT_NOT_FOUND_AS_OK:-}" == "1" \
		&& "${LAST_FAILURE_MESSAGE:-}" == *"Resource not found"* ]]; then
		return 1
	fi
	handle_api_failure "$http_code" "$response_body" "DELETE" "$step_name"
	record_failure "$step_name" "$http_code" "${LAST_FAILURE_MESSAGE:-$response_body}"
	record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" \
		"${LAST_FAILURE_MESSAGE:-$response_body}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
	return 1
}

# =============================================================================
# 시나리오 10: GPU 사용 Pod 부하 확인 (Delete)
# =============================================================================

scenario_10_gpu_pod_load_delete() {
	local scenario_name="10. GPU 사용 Pod 부하 확인 - 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_10_delete" "delete"

	if ! load_resource_ids 10; then
		end_scenario_timer "$scenario_name" >/dev/null
		finish_scenario_with_logging "$scenario_name" 0 1
		return 1
	fi

	# 삭제 시나리오: CSV 리포트 없음 — 콘솔에만 TC 줄 출력 (create run TSV 갱신 안 함)
	if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
		export TC_REPORT_CONSOLE_ONLY=1
		unset TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV
	else
		unset TC_REPORT_CONSOLE_ONLY
	fi

	scen10d_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

	local ns_name="${NAMESPACE_NAME:-}"
	local pod_name="${POD_NAME:-}"
	# ids: S10_PROVIDER → S10_PROVIDER_NAME(providerId), S10_CLUSTER_PROVIDER → 표시명
	local cluster_name="${S10_CLUSTER_NAME:-}"
	local provider_name="${S10_CLUSTER_PROVIDER_NAME:-${S10_PROVIDER_NAME:-}}"

	# -------------------------------------------------------------------------
	# 0. 삭제 대상 정보 확인
	# -------------------------------------------------------------------------
	vl_log_phase_header "0. 삭제 대상 정보 확인"
	echo ""
	scen10d_print_precheck_result "$cluster_name" "$provider_name" "$ns_name" "$pod_name"

	# Namespace 필수. Pod만 없으면 Pod 단계 SKIP 후 Namespace 삭제 진행.
	if [[ -z "$ns_name" ]]; then
		echo "  ❌ 삭제 대상 정보 확인 실패"
		scen10d_kv "message" "삭제 수행에 필요한 리소스 정보가 없습니다."
		echo ""
		scen10d_abort "$scenario_name"
		return 1
	fi

	echo "  ✅ 삭제 대상 정보 확인 완료"
	echo ""

	export NAMESPACE="$ns_name"
	export X_PROVIDER_ID="${S10_PROVIDER_NAME:-$X_PROVIDER_ID}"
	scen10_delete_set_cluster_api_headers "${S10_PROVIDER_NAME:-}" "${S10_CLUSTER_PROVIDER_NAME:-}"

	local stage1_ok=true stage2_ok=true
	local stage1_skipped=false stage2_skipped=false
	local skip_before

	# -------------------------------------------------------------------------
	# 1. GPU 사용 Pod 삭제 — AT-VLA-S10-010 / INT-VLA-108
	# -------------------------------------------------------------------------
	skip_before=$skip_count
	if ! scen10d_delete_one \
		"GPU 사용 Pod 삭제 (DELETE)" \
		"AT-VLA-S10-010" "INT-VLA-108" "1" \
		"Pod" "$pod_name" \
		"/namespaces/$NAMESPACE/pods/${pod_name:-_}"; then
		stage1_ok=false
	elif [[ "$skip_count" -gt "$skip_before" ]]; then
		stage1_skipped=true
	fi

	# -------------------------------------------------------------------------
	# 2. GPU 클러스터 Namespace 삭제 — AT-VLA-S10-009 / INT-VLA-106
	# -------------------------------------------------------------------------
	skip_before=$skip_count
	if ! scen10d_delete_one \
		"GPU 클러스터 Namespace 삭제 (DELETE)" \
		"AT-VLA-S10-009" "INT-VLA-106" "2" \
		"Namespace" "$NAMESPACE" \
		"/namespaces/$NAMESPACE"; then
		stage2_ok=false
	elif [[ "$skip_count" -gt "$skip_before" ]]; then
		stage2_skipped=true
	fi

	local total_stages=2
	local stage_success_count=0
	local stage_skip_count=0
	if [[ "$stage1_skipped" == true ]]; then
		((stage_skip_count++))
	elif [[ "$stage1_ok" == true ]]; then
		((stage_success_count++))
	fi
	if [[ "$stage2_skipped" == true ]]; then
		((stage_skip_count++))
	elif [[ "$stage2_ok" == true ]]; then
		((stage_success_count++))
	fi
	local stage_failure_count=$((total_stages - stage_success_count - stage_skip_count))

	local scenario_duration
	scenario_duration=$(end_scenario_timer "$scenario_name")

	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" \
		"$stage_success_count" "$stage_failure_count" "$stage_skip_count"

	local _success=0
	[[ $stage_failure_count -eq 0 ]] && _success=1
	scen10_delete_clear_cluster_api_headers
	unset TC_REPORT_CONSOLE_ONLY
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
