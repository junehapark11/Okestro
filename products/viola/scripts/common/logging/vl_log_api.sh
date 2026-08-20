#!/bin/bash
# Viola API 응답 출력 포맷 (vl_http.sh print_api_success / handle_api_failure 대체)

if [[ "${VL_LOG_API_LOADED:-}" == "true" ]] && declare -f vl_log_print_api_success &>/dev/null; then
	return 0 2>/dev/null || exit 0
fi
VL_LOG_API_LOADED="true"

export VL_LOG_API_LABEL_WIDTH="${VL_LOG_API_LABEL_WIDTH:-20}"
export VL_LOG_API_MESSAGE_MAX="${VL_LOG_API_MESSAGE_MAX:-240}"

_vl_log_api_kv_line() {
	if declare -f viola_api_kv_line &>/dev/null; then
		viola_api_kv_line "$@"
	else
		local label="$1" value="$2"
		local w="${VL_LOG_API_LABEL_WIDTH:-20}"
		printf '     %-*s : %s\n' "$w" "$label" "$value"
	fi
}

_vl_log_api_result_title() {
	local label="${1:-}"
	case "$label" in
		*DELETE*) printf '%s' "📄 DELETE 결과" ;;
		*GET*)    printf '%s' "📄 GET 결과" ;;
		*PUT*)    printf '%s' "📄 PUT 결과" ;;
		*)        printf '%s' "📄 POST 결과" ;;
	esac
}

# 화면용 한 줄 요약 — 기본 정제는 viola_normalize_failure_message, vl_log 전용 후처리만 여기서
_vl_log_api_extract_message() {
	local raw="${1:-}"
	if declare -f viola_normalize_failure_message &>/dev/null; then
		raw="$(viola_normalize_failure_message "$raw")"
	elif [[ -z "$raw" || "$raw" == "null" ]]; then
		printf '%s' "(message 없음)"
		return
	fi
	raw=$(printf '%s' "$raw" | sed 's/[[:space:]]*Received status:.*//')
	if [[ "$raw" == *"already defined in ingress"* ]]; then
		local host path existing
		host=$(printf '%s' "$raw" | sed -n 's/.*host "\([^"]*\)".*/\1/p')
		path=$(printf '%s' "$raw" | sed -n 's/.*path "\([^"]*\)".*/\1/p')
		existing=$(printf '%s' "$raw" | sed -n 's/.*ingress \([^[:space:]]*\).*/\1/p')
		printf 'Ingress host/path 중복 — host=%s, path=%s (기존: %s)' \
			"${host:-?}" "${path:-/}" "${existing:-?}"
		return
	fi
	local max="${VL_LOG_API_MESSAGE_MAX:-240}"
	if ((${#raw} > max)); then
		printf '%s...' "${raw:0:$((max - 3))}"
	else
		printf '%s' "$raw"
	fi
}

_vl_log_api_emit_failure_block() {
	local http_code="${1:-}" result_code="${2:-}" success="${3:-}" message="${4:-}"
	local block_title="${5:-📄 실패 결과}"
	local resource_name="${VL_API_RESOURCE_NAME:-}"
	echo "  ${block_title}"
	[[ -n "$http_code" ]] && _vl_log_api_kv_line "HTTP" "$http_code"
	[[ -n "$result_code" && "$result_code" != "unknown" ]] && _vl_log_api_kv_line "resultCode" "$result_code"
	[[ -n "$resource_name" ]] && _vl_log_api_kv_line "name" "$resource_name"
	[[ -n "$success" && "$success" != "unknown" ]] && _vl_log_api_kv_line "success" "$success"
	_vl_log_api_kv_line "message" "$(_vl_log_api_extract_message "$message")"
	echo ""
}

# POST/DELETE/GET 성공 KV 블록
vl_log_print_api_success() {
	local header_label="$1"
	local http_code="$2"
	local response_body="$3"
	local fallback_line="$4"
	local step_line="${5:-}"
	local block_title

	unset -v step_line
	if [[ "${VL_API_PRINT_QUIET:-}" == "1" ]]; then
		return 0
	fi
	block_title="$(_vl_log_api_result_title "$header_label")"

	if [[ "${VIOLA_API_SUCCESS_STYLE:-kv}" == "arrow" ]] && declare -f viola_print_api_success_arrow &>/dev/null; then
		viola_print_api_success_arrow "$block_title" "$http_code" "$response_body" "$fallback_line"
	elif declare -f viola_print_api_success_kv &>/dev/null; then
		viola_print_api_success_kv "$block_title" "$http_code" "$response_body" "$fallback_line"
	else
		echo "  $fallback_line"
	fi
	echo ""
}

vl_log_handle_api_failure() {
	local http_code="$1"
	local response_body="$2"
	local method_label="$3"
	local step_name="${4:-}"
	local block_title

	block_title="$(_vl_log_api_result_title "$method_label")"
	unset -v method_label
	viola_parse_api_failure "$http_code" "$response_body"
	export LAST_FAILURE_HTTP_CODE="$http_code"
	export LAST_FAILURE_MESSAGE="$VIOLA_FAIL_RAW_MESSAGE"
	if [[ "${VL_API_PRINT_QUIET:-}" == "1" ]]; then
		export VL_LOG_API_FAIL_SUMMARY_DONE="1"
		return 0
	fi

	_vl_log_api_emit_failure_block "$http_code" "$VIOLA_FAIL_RESULT_CODE" "$VIOLA_FAIL_SUCCESS" "$VIOLA_FAIL_RAW_MESSAGE" "$block_title"
	export VL_LOG_API_FAIL_SUMMARY_DONE="1"
	[[ "${VL_LOG_OMIT_API_STEP_FAIL:-}" == "1" ]] && return 0
	if [[ -n "$step_name" ]]; then
		if declare -f _vl_log_emit_step_fail_line &>/dev/null; then
			_vl_log_emit_step_fail_line "$step_name"
		else
			echo "  ❌ ${step_name}"
		fi
	fi
}

vl_log_echo_step_line() {
	# step 헤더는 vl_log_step_open / start_step_timer 훅이 출력 — 중복 방지
	:
}

vl_log_hook_api_printers() {
	# export된 플래그만 있으면 새 셸에서 원본 print_api_success가 그대로 남음
	if declare -f print_api_success &>/dev/null; then
		local _def
		_def="$(declare -f print_api_success 2>/dev/null)"
		[[ "$_def" == *vl_log_print_api_success* ]] && { VL_LOG_API_HOOKED="1"; return 0; }
	else
		return 1
	fi
	print_api_success() { vl_log_print_api_success "$@"; }
	handle_api_failure() { vl_log_handle_api_failure "$@"; }
	vl_http_echo_step_line() { vl_log_echo_step_line "$@"; }
	VL_LOG_API_HOOKED="1"
}
