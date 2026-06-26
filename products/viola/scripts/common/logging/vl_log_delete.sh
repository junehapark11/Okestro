#!/bin/bash
# Viola delete 시나리오 공통 화면 포맷

if [[ "${VL_LOG_DELETE_LOADED:-}" == "true" ]] && declare -f vl_log_delete_delete_ok &>/dev/null; then
	return 0 2>/dev/null || exit 0
fi
VL_LOG_DELETE_LOADED="true"

vl_log_delete_show_target() {
	local scenario_name="${1:-}" prefix="${2:-}"
	echo ""
	echo "▶ 삭제 대상"
	printf '  • %-18s : %s\n' "시나리오" "$scenario_name"
	printf '  • %-18s : %s\n' "리소스 접두사" "$prefix"
	if declare -f _vl_log_phase_divider &>/dev/null; then
		_vl_log_phase_divider
	elif declare -f ui_divider &>/dev/null; then
		ui_divider thin "${VL_LOG_PHASE_DIVIDER_WIDTH:-100}"
	fi
	echo ""
}

vl_log_delete_phase_header() {
	vl_log_phase_header "${1}단계: ${2} 삭제"
}

vl_log_delete_get_ok() {
	local step_get="${1:-}" res_label="${2:-}"
	# GET step 은 start_step_timer/vl_log_step_begin 으로 이미 📋 출력됨
	echo "  📥 GET 성공 → ${res_label} 삭제 전 존재 확인 완료"
	echo ""
	vl_log_step_pass "$step_get"
	echo ""
}

vl_log_delete_get_fail() {
	local step_get="${1:-}" http_code="${2:-}" body="${3:-}"
	local resource_type="${4:-}" resource_name="${5:-}"
	echo ""
	vl_log_step_fail "$step_get" "$http_code" "$body"
	echo ""
	echo -e "  ${RED}→ ${resource_type}가 존재하지 않음: ${resource_name}${NC}"
}

# DELETE/GET 서브스텝 pass·fail — TC·API 블록과 ✅ 사이 개행 (S03 delete 로그 기준)
vl_log_delete_step_pass() {
	echo ""
	vl_log_step_pass "${1:-}"
}

vl_log_delete_step_fail() {
	echo ""
	vl_log_step_fail "$@"
}

# DELETE 호출 전 — S03: ──── 📋 step → DELETE KV
vl_log_delete_delete_begin() {
	vl_log_step_begin "${1:-}"
}

vl_log_delete_delete_ok() {
	local step_delete="${1:-}" res_label="${2:-}" resource_name="${3:-}"
	echo ""
	vl_log_step_pass "$step_delete"
	echo ""
	echo -e "  ${GREEN}→ ${res_label} 삭제 완료: ${resource_name}${NC}"
}

vl_log_delete_delete_fail() {
	local step_delete="${1:-}" res_label="${2:-}" resource_name="${3:-}"
	echo ""
	if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" == "1" ]]; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
	else
		vl_log_step_fail "$step_delete"
	fi
	echo ""
	echo -e "  ${RED}→ ${res_label} 삭제 실패: ${resource_name}${NC}"
}

# S9/S11 등 — 단일 display 로 GET(선택) + DELETE (combined step)
# $9 missing_ok: true 이면 GET 존재 확인 실패 시 이미 삭제된 것으로 PASS
vl_log_delete_resource_step() {
	local display="${1:-}" type="${2:-}" name="${3:-}" endpoint="${4:-}"
	local body_optional="${5:-}" list_endpoint="${6:-}" skip_check="${7:-}" quiet="${8:-}"
	local missing_ok="${9:-}"

	((step_count++))
	[[ "$quiet" != "true" ]] && vl_log_step_begin "$display"
	local exists=false last_check_code="" chk code body ok hit

	if [[ "$skip_check" == "true" ]]; then
		exists=true
	elif [[ -n "$name" ]]; then
		if [[ -n "$list_endpoint" ]]; then
			chk=$(api_get_with_status "$list_endpoint" "$type 존재 확인")
			parse_api_response "$chk"
			code="$API_PARSE_HTTP_CODE"
			last_check_code="$code"
			body="$API_PARSE_RESPONSE_BODY"
			ok=$(echo "$body" | jq -r '.success // empty' 2>/dev/null)
			if [[ "$code" =~ ^(200|201|202)$ && "$ok" == "true" ]]; then
				hit=$(echo "$body" | jq -r --arg n "$name" '.data[]? | select(.metadata.name==$n or .name==$n) | "hit"' 2>/dev/null)
				[[ "$hit" == "hit" ]] && exists=true
			fi
		else
			chk=$(api_get_with_status "$endpoint" "$type 존재 확인")
			parse_api_response "$chk"
			code="$API_PARSE_HTTP_CODE"
			last_check_code="$code"
			body="$API_PARSE_RESPONSE_BODY"
			ok=$(echo "$body" | jq -r '.success // empty' 2>/dev/null)
			[[ "$code" =~ ^(200|201|202)$ && "$ok" == "true" ]] && exists=true
		fi
	fi

	if [[ "$exists" == true ]]; then
		if call_api_delete_with_parsing "$endpoint" "$display" "$name" "$body_optional"; then
			record_step_result "$display" "true" "$(end_step_timer "$display")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			[[ "$quiet" != "true" ]] && vl_log_delete_delete_ok "$display" "$type" "$name"
			((success_count++))
		else
			record_failure "$display" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
			record_step_result "$display" "false" "$(end_step_timer "$display")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			[[ "$quiet" != "true" ]] && vl_log_delete_delete_fail "$display" "$type" "$name"
			((failure_count++))
		fi
	else
		if [[ "$missing_ok" == "true" ]]; then
			record_step_result "$display" "true" "$(end_step_timer "$display")" "${last_check_code:-}" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			[[ "$quiet" != "true" ]] && echo "  ⏭️  ${type}가 존재하지 않음 — 이미 삭제된 것으로 간주"
			[[ "$quiet" != "true" ]] && vl_log_delete_step_pass "$display"
			((success_count++))
		else
			record_failure "$display" "$last_check_code" "$type가 존재하지 않음"
			record_step_result "$display" "false" "$(end_step_timer "$display")" "$last_check_code" "$type가 존재하지 않음" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			[[ "$quiet" != "true" ]] && vl_log_delete_step_fail "$display" "$last_check_code" "$type가 존재하지 않음"
			((failure_count++))
		fi
	fi
	if [[ "$quiet" != "true" ]]; then
		vl_log_phase_sep
	fi
}

# 삭제 시나리오: CSV 리포트 없음 — 콘솔에만 TC 줄 출력
viola_delete_tc_console_only_setup() {
	if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
		export TC_REPORT_CONSOLE_ONLY=1
		unset TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV
	else
		unset TC_REPORT_CONSOLE_ONLY
	fi
}

# vl_log_delete_resource_step 호출 후 success_count 증가 여부 반환 (0=성공)
viola_delete_step_tracked() {
	local _b=$success_count
	vl_log_delete_resource_step "$@"
	(( success_count > _b ))
}
