#!/bin/bash
# Viola delete 시나리오 공통 화면 포맷

# 메뉴 셸에 이전 버전이 남아 있어도 항상 최신 함수로 다시 정의한다.
VL_LOG_DELETE_LOADED="true"

# ids.env 없음·삭제 블록 없음 — 안내 후 로그 tee 종료
vl_log_delete_abort() {
	local cause="$1" action="${2:-해당 시나리오 생성을 먼저 실행하세요.}"
	local scen="${VIOLA_IDS_SCENARIO:-}"
	echo ""
	if declare -f ui_divider >/dev/null 2>&1; then
		ui_divider double
		echo -e "${RED}⛔ 리소스 삭제를 중단합니다.${NC}"
		ui_divider double
	else
		echo "════════════════════════════════════════════════════════════════"
		echo -e "${RED}⛔ 리소스 삭제를 중단합니다.${NC}"
		echo "════════════════════════════════════════════════════════════════"
	fi
	echo ""
	echo "   원인: ${cause}"
	echo "   조치: ${action}"
	echo ""
	[[ -n "$scen" ]] && echo -e "${RED}❌ 시나리오 #${scen} 삭제 실패${NC}"
	echo ""
	declare -f ui_divider >/dev/null 2>&1 && ui_divider thick
	export VL_DELETE_ABORTED=1
	declare -f end_logging >/dev/null 2>&1 && end_logging
}

vl_log_delete_show_target() {
	local scenario_name="${1:-}" prefix="${2:-}" run_at="${3:-${VIOLA_IDS_RUN_AT:-}}"
	local w="${VIOLA_API_KV_LABEL_WIDTH:-20}"
	echo ""
	echo "🎯 삭제 대상"
	[[ -n "$scenario_name" ]] && printf '   • %-*s : %s\n' "$w" "Scenario" "$scenario_name"
	[[ -n "$prefix" ]] && printf '   • %-*s : %s\n' "$w" "Resource prefix" "$prefix"
	[[ -n "$run_at" ]] && printf '   • %-*s : %s\n' "$w" "Run" "$run_at"
}

# ids.env에 이름이 없어 삭제할 대상이 없을 때 — PASS/FAIL이 아니라 SKIP
# $1=단계 표시명 (예: Schedule Backup File 삭제)
vl_log_delete_skip_missing_ids() {
	local step_name="${1:-삭제}"
	local msg="ids.env에 저장된 ID가 없어 삭제를 건너뜁니다."
	echo "  📄 확인 결과"
	if declare -f viola_api_kv_line &>/dev/null; then
		viola_api_kv_line "message" "$msg"
	else
		printf '     %-*s : %s\n' "${VIOLA_API_KV_LABEL_WIDTH:-20}" "message" "$msg"
	fi
	echo ""
	vl_log_step_skip "$step_name"
	((skip_count++)) || true
}

# $3=INT-VLA-xxx 이면 Create와 같은 "N.(INT) 제목" 페이즈 헤더
vl_log_delete_phase_header() {
	local num="$1" label="$2" int_id="${3:-}"
	if [[ -n "$int_id" ]]; then
		vl_log_phase_header "${num}.(${int_id}) ${label} 삭제"
	else
		vl_log_phase_header "${num}단계: ${label} 삭제"
	fi
}

# $3=http $4=body $5=resource_name (없으면 제목+PASS만)
vl_log_delete_get_ok() {
	local step_get="${1:-}" http="${3:-}" body="${4:-}" name="${5:-}"
	echo "  📄 GET 결과"
	[[ -n "$http" ]] && vl_get_kv_line "HTTP" "$http"
	[[ -n "$name" ]] && vl_get_kv_line "name" "$name"
	if [[ -n "$body" ]] && command -v jq >/dev/null 2>&1; then
		vl_get_kv_line "success" "$(echo "$body" | jq -r '.success // empty' 2>/dev/null)"
	fi
	echo ""
	vl_log_step_pass "$step_get"
	echo ""
}

vl_log_delete_get_fail() {
	local step_get="${1:-}" http_code="${2:-}" body="${3:-}"
	vl_log_step_fail "$step_get" "$http_code" "$body"
}

vl_log_delete_step_pass() {
	vl_log_step_pass "${1:-}"
}

vl_log_delete_step_fail() {
	vl_log_step_fail "$@"
}

vl_log_delete_delete_begin() {
	vl_log_step_begin "${1:-}"
}

vl_log_delete_delete_ok() {
	vl_log_step_pass "${1:-}"
}

vl_log_delete_delete_fail() {
	local step_delete="${1:-}"
	if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" == "1" ]]; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
	else
		vl_log_step_fail "$step_delete"
	fi
}

# -----------------------------------------------------------------------------
# GET → DELETE → 확인 GET (없음) — 개별·all delete 공통
# 없음: HTTP 404가 아니어도 .success != true / Resource not found 이면 삭제된 것으로 본다.
# -----------------------------------------------------------------------------

vl_delete_quiet_get() {
	local endpoint="$1" label="${2:-GET}"
	local resp saved_quiet="${VL_API_PRINT_QUIET:-}"
	VL_API_PRINT_QUIET=1
	resp=$(api_get_with_status "$endpoint" "$label")
	parse_api_response "$resp"
	if [[ -n "$saved_quiet" ]]; then
		VL_API_PRINT_QUIET="$saved_quiet"
	else
		unset VL_API_PRINT_QUIET
	fi
	VL_DELETE_GET_HTTP="$API_PARSE_HTTP_CODE"
	VL_DELETE_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

# 0=없음(삭제됨), 1=아직 조회됨
vl_delete_is_gone() {
	local http="${1:-}" body="${2:-}"
	local msg=""
	if declare -f api_response_body_success >/dev/null 2>&1 \
		&& api_response_body_success "$body"; then
		return 1
	fi
	msg=$(echo "$body" | jq -r '.message // empty' 2>/dev/null)
	if [[ "$http" =~ ^(200|201|202)$ && -z "$msg" ]]; then
		# success 필드 없는 200 — 남아 있는 것으로 간주
		return 1
	fi
	return 0
}

vl_delete_verify_max_sec() {
	local resource_type="${1:-}"
	case "$resource_type" in
		PVC|PV|Namespace)
			echo "${VL_DELETE_VERIFY_SLOW_SEC:-45}"
			;;
		Deployment|Pod|Job|StatefulSet|DaemonSet)
			echo "${VL_DELETE_VERIFY_WORKLOAD_SEC:-30}"
			;;
		*)
			echo "${VL_DELETE_VERIFY_SEC:-15}"
			;;
	esac
}

vl_delete_print_get_block() {
	local kind="${1:-}" http="${2:-}" body="${3:-}" name="${4:-}"
	local title="📄 GET 결과"
	local success="" result_code="" message=""
	[[ "$kind" == "verify" ]] && title="📄 GET 결과 (삭제 확인)"

	if command -v jq >/dev/null 2>&1 && [[ -n "$body" ]] && echo "$body" | jq -e . >/dev/null 2>&1; then
		success=$(echo "$body" | jq -r '.success // empty' 2>/dev/null)
		result_code=$(echo "$body" | jq -r '.resultCode // empty' 2>/dev/null)
		message=$(echo "$body" | jq -r '.message // empty' 2>/dev/null)
		if [[ -z "$name" || "$name" == "null" ]]; then
			name=$(echo "$body" | jq -r '.data.restoreName // .data.name // empty' 2>/dev/null)
		fi
	fi
	[[ -z "$success" ]] && success="-"
	[[ -z "$result_code" ]] && result_code="-"
	[[ -z "$message" ]] && {
		if [[ "$http" == "204" || "$http" == "404" ]]; then
			message="리소스가 존재하지 않음"
		else
			message="-"
		fi
	}
	[[ -z "$name" || "$name" == "null" ]] && name="-"

	echo "  $title"
	if declare -f viola_api_kv_line >/dev/null 2>&1; then
		viola_api_kv_line "HTTP" "${http:--}"
		viola_api_kv_line "resultCode" "$result_code"
		viola_api_kv_line "name" "$name"
		viola_api_kv_line "success" "$success"
		viola_api_kv_line "message" "$message"
	else
		printf '     HTTP : %s\n' "${http:--}"
		printf '     resultCode : %s\n' "$result_code"
		printf '     name : %s\n' "$name"
		printf '     success : %s\n' "$success"
		printf '     message : %s\n' "$message"
	fi
	echo ""
}

# DELETE 이후 같은 GET 경로로 폴링. 0=없음 확인, 1=아직 남음. 엔드포인트 없으면 생략(0).
vl_delete_verify_gone() {
	local endpoint="$1" resource_type="${2:-}" resource_name="${3:-}"
	local max_sec interval elapsed=0

	[[ -n "$endpoint" ]] || return 0
	max_sec="$(vl_delete_verify_max_sec "$resource_type")"
	interval="${VL_DELETE_VERIFY_INTERVAL:-3}"
	[[ "$interval" =~ ^[0-9]+$ && "$interval" -gt 0 ]] || interval=3
	[[ "$max_sec" =~ ^[0-9]+$ ]] || max_sec=15

	if declare -f vl_log_wait >/dev/null 2>&1; then
		vl_log_wait "삭제 확인 GET (최대 ${max_sec}초)"
	else
		echo "  ⏳ 삭제 확인 GET 대기 중... (최대 ${max_sec}초)"
	fi

	while true; do
		vl_delete_quiet_get "$endpoint" "삭제 확인 GET"
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		if vl_delete_is_gone "$VL_DELETE_GET_HTTP" "$VL_DELETE_GET_BODY"; then
			echo ""
			vl_delete_print_get_block "verify" "$VL_DELETE_GET_HTTP" "$VL_DELETE_GET_BODY" "$resource_name"
			return 0
		fi
		if (( elapsed >= max_sec )); then
			echo ""
			vl_delete_print_get_block "verify" "$VL_DELETE_GET_HTTP" "$VL_DELETE_GET_BODY" "$resource_name"
			echo "  ⚠️ 삭제 요청은 성공했으나 리소스가 아직 조회됩니다."
			echo ""
			return 1
		fi
		sleep "$interval"
		elapsed=$((elapsed + interval))
	done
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
			if [[ -n "$endpoint" ]] && ! vl_delete_verify_gone "$endpoint" "$type" "$name"; then
				record_failure "$display" "${VL_DELETE_GET_HTTP:-}" "삭제 후에도 리소스가 조회됨"
				record_step_result "$display" "false" "$(end_step_timer "$display")" \
					"${VL_DELETE_GET_HTTP:-}" "삭제 후에도 리소스가 조회됨" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				[[ "$quiet" != "true" ]] && vl_log_delete_delete_fail "$display" "$type" "$name"
				((failure_count++))
			else
				record_step_result "$display" "true" "$(end_step_timer "$display")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				[[ "$quiet" != "true" ]] && vl_log_delete_delete_ok "$display" "$type" "$name"
				((success_count++))
			fi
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

# PASS/FAIL/SKIP | INT | AT | 제목 (시나리오 5 삭제와 동일 포맷)
vl_log_delete_tc_line() {
	local kind="$1" int_id="$2" at_id="$3" title="$4"
	case "$kind" in
		PASS) printf '  ✅ PASS | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		FAIL) printf '  ❌ FAIL | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		SKIP) printf '  ⚠️ SKIP | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
	esac
}

vl_log_delete_tc_fail() {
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
	vl_log_delete_tc_line FAIL "$int_id" "$at_id" "$title"
}

# GET → DELETE → 확인 GET. 결과: PASS/FAIL/SKIP | INT | AT | 제목
# $7=커스텀 삭제 함수(name, step). 엔드포인트가 없으면 GET/확인 GET 생략(백업 등).
# $8=GET 엔드포인트 오버라이드 (카탈로그 등)
vl_log_delete_tc_one() {
	local tc_title="$1" resource_type="$2" resource_name="$3" at_id="$4" int_id="$5" phase_no="$6"
	local custom_fn="${7:-}"
	local api_endpoint="${8:-}"
	local title="$tc_title"
	local step_delete="${phase_no}. [${at_id}] ${title}"
	local ts deleted=0

	((step_count++))
	vl_log_phase_header "${phase_no}.(${int_id}) ${title}"
	echo ""

	if [[ -z "$resource_name" ]]; then
		echo "  📄 확인 결과"
		viola_api_kv_line "message" "ids.env에 저장된 ID가 없어 삭제를 건너뜁니다."
		echo ""
		((skip_count++)) || true
		vl_log_delete_tc_line SKIP "$int_id" "$at_id" "$title"
		return 0
	fi

	if [[ -z "$api_endpoint" ]]; then
		api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
	fi

	# 엔드포인트 없는 커스텀 삭제(스케줄 백업 등) — GET 없이 바로 삭제
	if [[ -n "$custom_fn" && -z "$api_endpoint" ]]; then
		export VL_LOG_STEP_OPEN_DONE=1
		start_step_timer "$step_delete"
		ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
		if "$custom_fn" "$resource_name" "$step_delete"; then
			record_step_result "$step_delete" "true" "$(end_step_timer "$step_delete")" \
				"${LAST_HTTP_CODE:-200}" "" "$ts"
			((success_count++))
			vl_log_delete_tc_line PASS "$int_id" "$at_id" "$title"
			return 0
		fi
		((failure_count++))
		record_failure "$step_delete" "${LAST_FAILURE_HTTP_CODE:-${LAST_HTTP_CODE:-}}" \
			"${LAST_FAILURE_MESSAGE:-삭제 실패}"
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		vl_log_delete_tc_line FAIL "$int_id" "$at_id" "$title"
		return 1
	fi

	if [[ -z "$api_endpoint" ]]; then
		vl_log_delete_tc_fail "$step_delete" "422" "지원하지 않는 리소스 타입" "$int_id" "$at_id" "$title"
		return 1
	fi

	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_delete"
	ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	vl_delete_quiet_get "$api_endpoint" "$step_delete"
	unset VL_LOG_API_FAIL_SUMMARY_DONE

	if vl_delete_is_gone "$VL_DELETE_GET_HTTP" "$VL_DELETE_GET_BODY"; then
		end_step_timer "$step_delete" >/dev/null || true
		vl_delete_print_get_block "pre" "$VL_DELETE_GET_HTTP" "$VL_DELETE_GET_BODY" "$resource_name"
		echo "  📄 확인 결과"
		viola_api_kv_line "name" "$resource_name"
		viola_api_kv_line "message" "조회된 리소스가 없어 삭제를 건너뛰고 ids에서 제거합니다."
		echo ""
		declare -f drop_ids_entry_for_resource >/dev/null 2>&1 \
			&& drop_ids_entry_for_resource "$resource_type" "$resource_name"
		((skip_count++)) || true
		vl_log_delete_tc_line SKIP "$int_id" "$at_id" "$title"
		return 0
	fi

	vl_delete_print_get_block "pre" "$VL_DELETE_GET_HTTP" "$VL_DELETE_GET_BODY" "$resource_name"

	export VL_LOG_STEP_OPEN_DONE=1
	if [[ -n "$custom_fn" ]]; then
		"$custom_fn" "$resource_name" "$step_delete" && deleted=1
	elif delete_single_resource "$resource_type" "$resource_name" "$step_delete"; then
		deleted=1
	fi
	if [[ "$deleted" -ne 1 ]]; then
		((failure_count++))
		record_failure "$step_delete" "${LAST_FAILURE_HTTP_CODE:-${LAST_HTTP_CODE:-}}" \
			"${LAST_FAILURE_MESSAGE:-삭제 실패}"
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		vl_log_delete_tc_line FAIL "$int_id" "$at_id" "$title"
		return 1
	fi

	if ! vl_delete_verify_gone "$api_endpoint" "$resource_type" "$resource_name"; then
		((failure_count++))
		record_failure "$step_delete" "${VL_DELETE_GET_HTTP:-}" "삭제 후에도 리소스가 조회됨"
		record_step_result "$step_delete" "false" "$(end_step_timer "$step_delete")" \
			"${VL_DELETE_GET_HTTP:-}" "삭제 후에도 리소스가 조회됨" "$ts"
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		vl_log_delete_tc_line FAIL "$int_id" "$at_id" "$title"
		return 1
	fi

	record_step_result "$step_delete" "true" "$(end_step_timer "$step_delete")" \
		"${LAST_HTTP_CODE:-200}" "" "$ts"
	((success_count++))
	declare -f drop_ids_entry_for_resource >/dev/null 2>&1 \
		&& drop_ids_entry_for_resource "$resource_type" "$resource_name"
	vl_log_delete_tc_line PASS "$int_id" "$at_id" "$title"
	return 0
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
	local resource_type="${2:-}" resource_name="${3:-}"
	vl_log_delete_resource_step "$@"
	if (( success_count > _b )); then
		declare -f drop_ids_entry_for_resource >/dev/null 2>&1 \
			&& drop_ids_entry_for_resource "$resource_type" "$resource_name"
		return 0
	fi
	return 1
}
