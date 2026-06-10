#!/bin/bash
# Viola 시나리오 실행 화면 포맷 (단계·페이즈·TC pass/fail 한 줄)

if [[ "${VL_LOG_FORMAT_LOADED:-}" == "true" ]]; then
	return 0 2>/dev/null || exit 0
fi
export VL_LOG_FORMAT_LOADED="true"

export VL_LOG_STEP_DIVIDER_WIDTH="${VL_LOG_STEP_DIVIDER_WIDTH:-${UI_DIVIDER_WIDTH_SECTION:-76}}"
export VL_LOG_PHASE_DIVIDER_WIDTH="${VL_LOG_PHASE_DIVIDER_WIDTH:-100}"

_vl_log_ensure_tc_id_map() {
	declare -f viola_tc_lookup_at &>/dev/null && return 0
	local _map="" _repo=""
	if [[ -n "${PROJECT_ROOT:-}" ]]; then
		_repo="$(cd "${PROJECT_ROOT}/../.." 2>/dev/null && pwd)"
		[[ -f "${_repo}/report/product-script/viola/viola_tc_id_map.sh" ]] && _map="${_repo}/report/product-script/viola/viola_tc_id_map.sh"
	fi
	if [[ -z "$_map" && -n "${LIB_ROOT:-}" ]]; then
		_repo="$(dirname "$LIB_ROOT")"
		[[ -f "${_repo}/report/product-script/viola/viola_tc_id_map.sh" ]] && _map="${_repo}/report/product-script/viola/viola_tc_id_map.sh"
	fi
	if [[ -z "$_map" ]]; then
		local _here
		_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
		_repo="$(cd "${_here}/../../../../.." 2>/dev/null && pwd)"
		[[ -f "${_repo}/report/product-script/viola/viola_tc_id_map.sh" ]] && _map="${_repo}/report/product-script/viola/viola_tc_id_map.sh"
	fi
	[[ -n "$_map" ]] || return 1
	# shellcheck source=/dev/null
	source "$_map"
}

# step_name → VL_LOG_STEP_AT, VL_LOG_STEP_INT, VL_LOG_STEP_TITLE
_vl_log_parse_step_ids() {
	local step_name="${1:-}"
	VL_LOG_STEP_AT=""
	VL_LOG_STEP_INT=""
	VL_LOG_STEP_TITLE=""

	[[ -n "$step_name" ]] || return 1

	if [[ "$step_name" =~ \[?(AT-VLA-[A-Z0-9]+-[0-9]+)\]? ]]; then
		VL_LOG_STEP_AT="${BASH_REMATCH[1]}"
	fi
	if [[ "$step_name" =~ \((INT-VLA-[0-9]{3})\) ]]; then
		VL_LOG_STEP_INT="${BASH_REMATCH[1]}"
	fi

	local rest="$step_name"
	if [[ "$rest" =~ ^[0-9]+-[0-9]+\.[[:space:]]*(.*)$ ]]; then
		rest="${BASH_REMATCH[1]}"
	fi
	while [[ "$rest" =~ ^\([A-Z0-9_-]+\)[[:space:]]*(.*)$ ]]; do
		rest="${BASH_REMATCH[1]}"
	done
	while [[ "$rest" =~ ^\[[A-Z0-9_-]+\][[:space:]]*(.*)$ ]]; do
		rest="${BASH_REMATCH[1]}"
	done
	VL_LOG_STEP_TITLE="$rest"

	_vl_log_ensure_tc_id_map || return 0
	if [[ -n "$VL_LOG_STEP_AT" ]] && viola_tc_lookup_at "$VL_LOG_STEP_AT" "$step_name"; then
		VL_LOG_STEP_INT="${VIOLA_TC_LOOKUP_TC_ID}"
		VL_LOG_STEP_TITLE="${VIOLA_TC_LOOKUP_TC_NAME}"
	fi
}

# 소단계 pass/fail — step_name 그대로 (예: ✅ 1-1. [AT-VLA-S03-001] Deployment 생성 1 (post))
_vl_log_emit_step_pass_line() {
	local step_name="${1:-}"
	printf '  ✅ %s\n' "${step_name:-?}"
}

_vl_log_emit_step_fail_line() {
	local step_name="${1:-}"
	printf '  ❌ %s\n' "${step_name:-?}"
}

# 대단계 헤더 제목 → VL_LOG_PHASE_INT, VL_LOG_PHASE_TITLE
# 예: 1.(INT-VLA-031) nginx deployment 생성  /  6.(INT-VLA-040, INT-VLA-041) networkpolicy …
_vl_log_parse_phase_title() {
	local title="${1:-${VL_LOG_CURRENT_PHASE_TITLE:-}}"
	VL_LOG_PHASE_INT=""
	VL_LOG_PHASE_TITLE=""
	[[ -n "$title" ]] || return 1
	if [[ "$title" =~ (INT-VLA-[0-9]{3}) ]]; then
		VL_LOG_PHASE_INT="${BASH_REMATCH[1]}"
	fi
	# N.(INT-…) tcname — sed 로 괄호 블록 제거 (변수 regex + BASH_REMATCH[2] 는 일부 bash 에서 빈 값)
	if command -v sed >/dev/null 2>&1; then
		VL_LOG_PHASE_TITLE=$(printf '%s' "$title" | sed -E 's/^[0-9]+\.\([^)]*\)[[:space:]]*//')
	else
		local rest="${title#*.}"
		if [[ "$rest" == '('* ]]; then
			rest="${rest#*(}"
			rest="${rest#*)}"
			rest="${rest#"${rest%%[![:space:]]*}"}"
		fi
		VL_LOG_PHASE_TITLE="$rest"
	fi
	[[ -n "$VL_LOG_PHASE_TITLE" ]] || VL_LOG_PHASE_TITLE="$title"
}

_vl_log_emit_phase_pass_line() {
	_vl_log_parse_phase_title "${1:-}"
	printf '  ✅ pass | %s | %s\n' "${VL_LOG_PHASE_INT:--}" "${VL_LOG_PHASE_TITLE:-?}"
}

_vl_log_emit_phase_fail_line() {
	_vl_log_parse_phase_title "${1:-}"
	printf '  ❌ fail | %s | %s\n' "${VL_LOG_PHASE_INT:--}" "${VL_LOG_PHASE_TITLE:-?}"
}

_vl_log_format_fail_reason() {
	local http_code="${1:-?}" message="${2:-}"
	if [[ -n "$message" && "$message" != "null" ]]; then
		printf 'HTTP %s - %s' "$http_code" "$message"
	else
		printf 'HTTP %s' "$http_code"
	fi
}

_vl_log_should_skip_failed_summary_step() {
	local step_name="${1:-}"
	[[ "$step_name" =~ ^[0-9]+단계: ]] && return 0
	[[ ! "$step_name" =~ AT-VLA- ]] && return 0
	if [[ "$step_name" =~ \[AT-VLA[^\]]+\][[:space:]].*[[:space:]]-[[:space:]][^[:space:]]+ ]]; then
		return 0
	fi
	return 1
}

vl_log_print_scenario_failed_details() {
	local i step_name http_code message shown=0
	for i in "${!failed_steps[@]}"; do
		step_name="${failed_steps[$i]}"
		http_code="${failed_http_codes[$i]}"
		message="${failed_messages[$i]}"
		_vl_log_should_skip_failed_summary_step "$step_name" && continue
		_vl_log_parse_step_ids "$step_name"
		printf '   - %s | %s | %s | %s\n' \
			"${VL_LOG_STEP_INT:--}" \
			"${VL_LOG_STEP_AT:--}" \
			"${VL_LOG_STEP_TITLE:-$step_name}" \
			"$(_vl_log_format_fail_reason "$http_code" "$message")"
		shown=$((shown + 1))
	done
	[[ "$shown" -eq 0 ]] && echo "   (표시할 실패 단계 없음)"
}

_vl_log_phase_divider() {
	# 대단계: ASCII '-' 100자 (thin). ui.sh 스타일/색상과 무관하게 고정.
	local w="${VL_LOG_PHASE_DIVIDER_WIDTH:-${UI_DIVIDER_WIDTH:-100}}"
	local s="" i
	for ((i = 0; i < w; i++)); do s+='-'; done
	printf '%s\n' "$s"
}

# 대단계 사이 구분 (create/delete 공통) — thin + 전체 너비
vl_log_phase_sep() {
	echo ""
	_vl_log_phase_divider
	echo ""
}

_vl_log_step_divider() {
	# 서브단계: ASCII '-' 만 사용 (ui_divider light/─ 는 직선처럼 보임). S02 참조 로그와 동일.
	local w="${VL_LOG_STEP_DIVIDER_WIDTH:-${UI_DIVIDER_WIDTH_SECTION:-76}}"
	local s="" i
	for ((i = 0; i < w; i++)); do s+='-'; done
	printf '%s\n' "$s"
}

vl_log_phase_header() {
	local title="${1:-}"
	local divider_mode="${2:-divider}"
	export VL_LOG_CURRENT_PHASE_TITLE="$title"
	echo ""
	if [[ "${VL_LOG_PHASE_STYLE:-modern}" == "legacy" ]]; then
		echo "📋 ${title}"
	else
		echo "▶ ${title}"
		[[ "$divider_mode" != "no_divider" ]] && _vl_log_phase_divider
	fi
}

vl_log_step_open() {
	local step_name="${1:-}"
	echo ""
	_vl_log_step_divider
	echo "📋 ${step_name}"
	export VL_LOG_STEP_OPEN_DONE="1"
}

# S03 표준: 구분선 + 📋 + start_step_timer (POST/GET 즉시 실행)
vl_log_step_begin() {
	local step_name="${1:-}"
	vl_log_step_open "$step_name"
	start_step_timer "$step_name"
}

# S03 1-4 패턴: ──── 📋 step → ⏳ wait → sleep → timer → API/검증
vl_log_step_open_wait() {
	local step_name="${1:-}"
	local wait_msg="${2:-}"
	local wait_secs="${3:-0}"
	vl_log_step_open "$step_name"
	[[ -n "$wait_msg" ]] && vl_log_wait "$wait_msg"
	if [[ -n "$wait_secs" && "$wait_secs" =~ ^[0-9]+$ && "$wait_secs" -gt 0 ]]; then
		sleep "$wait_secs"
	fi
	start_step_timer "$step_name"
}

vl_log_step_pass() {
	local step_name="${1:-}"
	_vl_log_emit_step_pass_line "$step_name"
}

vl_log_step_fail() {
	local step_name="${1:-}"
	local http_code="${2:-}"
	local detail="${3:-}"

	if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" == "1" ]]; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		return 0
	fi

	if [[ -n "$http_code" ]]; then
		viola_parse_api_failure "$http_code" "${detail:-}"
	else
		viola_parse_failure_detail "${detail:-}"
	fi

	if declare -f _vl_log_api_emit_failure_block &>/dev/null; then
		_vl_log_api_emit_failure_block "$http_code" "$VIOLA_FAIL_RESULT_CODE" "$VIOLA_FAIL_SUCCESS" "$VIOLA_FAIL_RAW_MESSAGE"
	else
		[[ -n "$http_code" ]] && echo "  📄 실패 결과:" && echo "     HTTP : $http_code"
		[[ -n "$VIOLA_FAIL_RAW_MESSAGE" ]] && echo "     message : $VIOLA_FAIL_RAW_MESSAGE"
	fi
	_vl_log_emit_step_fail_line "$step_name"
}

# 대단계 요약만 pass | INT | tcname (vl_log_phase_header 제목 기준)
vl_log_phase_pass() {
	unset -v phase_no message
	echo ""
	_vl_log_emit_phase_pass_line "${VL_LOG_CURRENT_PHASE_TITLE:-}"
}

vl_log_phase_fail() {
	unset -v phase_no message
	echo ""
	_vl_log_emit_phase_fail_line "${VL_LOG_CURRENT_PHASE_TITLE:-}"
}

vl_log_wait() {
	local message="${1:-}"
	echo "  ⏳ ${message}"
}
