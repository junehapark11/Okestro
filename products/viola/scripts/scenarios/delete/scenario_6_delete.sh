#!/bin/bash
# =============================================================================
# 시나리오 6: 서비스 메시 구성 및 연결 확인 - 리소스 삭제
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

S6_TEMPLATE_DIR="${S6_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s6}"
S6_NS_ISTIO_WAIT_SEC="${S6_NS_ISTIO_WAIT_SEC:-3}"

# -----------------------------------------------------------------------------
# Namespace Istio 비활성화 (all_scenarios_delete 재사용)
# -----------------------------------------------------------------------------

_s6d_build_istio_body() {
	local enabled="${1:-false}"
	local template_file="$S6_TEMPLATE_DIR/istio.json" body_raw body
	if [[ ! -f "$template_file" ]]; then
		echo "  ⚠️ Istio 템플릿 파일을 찾을 수 없습니다: $template_file" >&2
		return 1
	fi
	body_raw=$(ISTIO_ENABLED="$enabled" envsubst < "$template_file")
	body="$body_raw"
	if command -v jq >/dev/null 2>&1 && echo "$body_raw" | jq -e . >/dev/null 2>&1; then
		body=$(echo "$body_raw" | jq '.istio = ((.istio|tostring|ascii_downcase) == "true")')
	fi
	printf '%s' "$body"
}

disable_namespace_istio_injection() {
	local step_name="${1:-Istio Injection 비활성화}" body
	export ISTIO_ENABLED="false"
	body=$(_s6d_build_istio_body "false") || return 1
	call_api_post_with_parsing "/namespaces/$NAMESPACE/istio-injected" "$body" "$step_name"
}

# -----------------------------------------------------------------------------
# Step 결과 · API
# -----------------------------------------------------------------------------

_s6d_line() {
	local kind="$1" int_id="$2" at_id="$3" title="$4"
	case "$kind" in
		PASS) printf '  ✅ PASS | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		FAIL) printf '  ❌ FAIL | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		SKIP) printf '  ⚠️ SKIP | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
	esac
}

_s6d_skip() {
	local int_id="$1" at_id="$2" title="$3" message="$4"
	echo "  📄 확인 결과"
	viola_api_kv_line "message" "$message"
	echo ""
	((skip_count++)) || true
	_s6d_line SKIP "$int_id" "$at_id" "$title"
}

_s6d_pass() {
	local step_name="$1" http_code="$2" ts="$3" int_id="$4" at_id="$5" title="$6"
	record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
	((success_count++))
	_s6d_line PASS "$int_id" "$at_id" "$title"
}

_s6d_fail() {
	local step_name="$1" http_code="$2" detail="$3" int_id="$4" at_id="$5" title="$6"
	((failure_count++))
	record_failure "$step_name" "$http_code" "$detail"
	if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" == "1" ]]; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
	else
		viola_parse_api_failure "$http_code" "${detail:-}"
		if declare -f _vl_log_api_emit_failure_block &>/dev/null; then
			_vl_log_api_emit_failure_block "$http_code" "$VIOLA_FAIL_RESULT_CODE" "$VIOLA_FAIL_SUCCESS" "$VIOLA_FAIL_RAW_MESSAGE"
		fi
	fi
	_s6d_line FAIL "$int_id" "$at_id" "$title"
}

_s6d_step_fail() {
	local step_name="$1" http_code="$2" detail="$3" ts="$4" int_id="$5" at_id="$6" title="$7"
	record_failure "$step_name" "$http_code" "$detail"
	record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$detail" "$ts"
	((failure_count++))
	unset VL_LOG_API_FAIL_SUMMARY_DONE
	_s6d_line FAIL "$int_id" "$at_id" "$title"
}

_s6d_quiet_get() {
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
	S6D_GET_HTTP="$API_PARSE_HTTP_CODE"
	S6D_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

_s6d_empty_dash() {
	local v="$1"
	if [[ -n "$v" && "$v" != "null" ]]; then
		printf '%s' "$v"
	else
		printf '-'
	fi
}

# GET(무음) → DELETE. 결과: PASS/FAIL/SKIP | INT | AT | 제목
_s6d_one() {
	local tc_title="$1" resource_type="$2" resource_name="$3" at_id="$4" int_id="$5" phase_no="$6"
	local title="$tc_title"
	local step_delete="[${at_id}] ${title}"
	local api_endpoint ts

	((step_count++))
	vl_log_phase_header "${phase_no}.(${int_id}) ${title}"
	echo ""

	if [[ -z "$resource_name" ]]; then
		_s6d_skip "$int_id" "$at_id" "$title" "ids.env에 저장된 ID가 없어 삭제를 건너뜁니다."
		return 0
	fi

	api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
	if [[ -z "$api_endpoint" ]]; then
		_s6d_fail "$step_delete" "422" "지원하지 않는 리소스 타입" "$int_id" "$at_id" "$title"
		return 1
	fi

	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_delete"
	ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	_s6d_quiet_get "$api_endpoint" "$step_delete"

	if ! api_response_body_success "$S6D_GET_BODY"; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		end_step_timer "$step_delete" >/dev/null || true
		_s6d_skip "$int_id" "$at_id" "$title" "조회된 리소스가 없어 삭제를 건너뜁니다."
		return 0
	fi

	record_step_result "$step_delete" "true" "$(end_step_timer "$step_delete")" "$S6D_GET_HTTP" "" "$ts"
	export VL_LOG_STEP_OPEN_DONE=1
	if delete_single_resource "$resource_type" "$resource_name" "$step_delete"; then
		((success_count++))
		_s6d_line PASS "$int_id" "$at_id" "$title"
		return 0
	fi
	((failure_count++))
	unset VL_LOG_API_FAIL_SUMMARY_DONE
	_s6d_line FAIL "$int_id" "$at_id" "$title"
	return 1
}

# -----------------------------------------------------------------------------
# Istio 비활성화 · 확인
# -----------------------------------------------------------------------------

_s6d_istio_disable() {
	local phase_no="$1"
	local int_id="INT-VLA-082"
	local title="Service Mesh 사전 설정 1 - Namespace Istio 비활성화"
	local step_name="[${int_id}] ${title} (POST)"
	local display="${title} (POST)" ts

	((step_count++))
	vl_log_phase_header "${phase_no}.(${int_id}) ${title}"
	echo ""
	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	if disable_namespace_istio_injection "$step_name"; then
		_s6d_pass "$step_name" "$LAST_HTTP_CODE" "$ts" "$int_id" "-" "$display"
		return 0
	fi
	_s6d_step_fail "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts" "$int_id" "-" "$display"
	return 1
}

_s6d_istio_verify() {
	local phase_no="$1"
	local int_id="INT-VLA-082"
	local title="Service Mesh 사전 설정 1 - Namespace Istio 상태 확인"
	local step_name="[${int_id}] ${title} (GET)"
	local display="${title} (GET)"
	local wait_sec="$S6_NS_ISTIO_WAIT_SEC"
	local ns_name istio_injection istio_injection_lc ts

	((step_count++))
	vl_log_phase_header "${phase_no}.(${int_id}) ${title}"
	echo "  ⏳ Namespace Istio 상태 확인 대기..."
	[[ "$wait_sec" =~ ^[0-9]+$ && "$wait_sec" -gt 0 ]] && sleep "$wait_sec"
	echo ""

	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	_s6d_quiet_get "/namespaces/$NAMESPACE" "$step_name"

	ns_name=$(echo "$S6D_GET_BODY" | jq -r '.data.data.metadata.name // .data.metadata.name // .data.name // empty' 2>/dev/null)
	[[ -z "$ns_name" || "$ns_name" == "null" ]] && ns_name="${NAMESPACE:-}"
	istio_injection=$(echo "$S6D_GET_BODY" | jq -r '.data.data.metadata.labels["istio-injection"] // .data.metadata.labels["istio-injection"] // empty' 2>/dev/null)
	istio_injection_lc=$(echo "${istio_injection:-}" | tr '[:upper:]' '[:lower:]')
	[[ -z "$istio_injection" || "$istio_injection" == "null" ]] && istio_injection="disabled"

	echo "  📄 GET 결과"
	viola_api_kv_line "namespace" "$(_s6d_empty_dash "$ns_name")"
	viola_api_kv_line "istioInjection" "$(_s6d_empty_dash "$istio_injection")"
	echo ""

	if api_response_body_success "$S6D_GET_BODY" && \
		{ [[ -z "$istio_injection_lc" ]] || [[ "$istio_injection_lc" == "disabled" ]] || [[ "$istio_injection_lc" == "false" ]]; }; then
		_s6d_pass "$step_name" "$S6D_GET_HTTP" "$ts" "$int_id" "-" "$display"
		return 0
	fi
	_s6d_step_fail "$step_name" "$S6D_GET_HTTP" "Istio injection not disabled: ${istio_injection:-unknown}" \
		"$ts" "$int_id" "-" "$display"
	return 1
}

# =============================================================================
# 시나리오 6 삭제
# =============================================================================

scenario_6_service_mesh_delete() {
	local scenario_name="6. 서비스 메시 구성 및 연결 확인 - 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_6_delete" "delete"
	export VL_LOG_OMIT_API_STEP_FAIL=1

	unset TC_REPORT_CONSOLE_ONLY TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR \
		TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV

	if ! load_resource_ids 6; then
		echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
		return 1
	fi

	vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

	if [[ -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
		CONFIG_1_NAME="${CONFIG_1_NAME:-$RESOURCE_PREFIX_NAME-config-v1}"
		CONFIG_2_NAME="${CONFIG_2_NAME:-$RESOURCE_PREFIX_NAME-config-v2}"
		DEPLOYMENT_1_NAME="${DEPLOYMENT_1_NAME:-$RESOURCE_PREFIX_NAME-deploy-v1}"
		DEPLOYMENT_2_NAME="${DEPLOYMENT_2_NAME:-$RESOURCE_PREFIX_NAME-deploy-v2}"
	fi

	local phase_num=0 item
	# tc_title:type:name:AT:INT — 의존성 역순 (VS → DR → GW → SVC → Deployment → ConfigMap)
	for item in \
		"Service Mesh - VirtualService 삭제 (DELETE):VirtualService:$VIRTUAL_SERVICE_NAME:AT-VLA-S06-021:INT-VLA-087" \
		"Service Mesh - 트래픽 정책 삭제 (DELETE):DestinationRule:$DESTINATION_RULE_NAME:AT-VLA-S06-022:INT-VLA-088" \
		"Service Mesh - Gateway 삭제 (DELETE):Gateway:$GATEWAY_NAME:AT-VLA-S06-020:INT-VLA-086" \
		"Service Mesh - Service 삭제 (DELETE):Service:$SERVICE_NAME:AT-VLA-S06-019:INT-VLA-085" \
		"Service Mesh - Deployment 삭제 (DELETE):Deployment:$DEPLOYMENT_2_NAME:AT-VLA-S06-018:INT-VLA-084" \
		"Service Mesh - Deployment 삭제 (DELETE):Deployment:$DEPLOYMENT_1_NAME:AT-VLA-S06-018:INT-VLA-084" \
		"Service Mesh 사전 설정 2 - ConfigMap 삭제 (DELETE):ConfigMap:$CONFIG_2_NAME:AT-VLA-S06-017:INT-VLA-083" \
		"Service Mesh 사전 설정 2 - ConfigMap 삭제 (DELETE):ConfigMap:$CONFIG_1_NAME:AT-VLA-S06-017:INT-VLA-083"
	do
		local tc_title resource_type resource_name at_id int_id
		IFS=':' read -r tc_title resource_type resource_name at_id int_id <<< "$item"
		((phase_num++))
		_s6d_one "$tc_title" "$resource_type" "$resource_name" "$at_id" "$int_id" "$phase_num"
	done

	# create+post 훅(viola_post_cleanup_s6)에서 Istio 를 이미 비활성화함.
	# ((phase_num++))
	# _s6d_istio_disable "$phase_num"
	# ((phase_num++))
	# _s6d_istio_verify "$phase_num"

	local duration _success=0
	duration=$(end_scenario_timer "$scenario_name")
	print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count" "$skip_count"
	[[ $failure_count -eq 0 ]] && _success=1
	unset VL_LOG_OMIT_API_STEP_FAIL
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
