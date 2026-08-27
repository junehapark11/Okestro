#!/bin/bash
# Viola 시나리오 실행 화면 포맷 (단계·페이즈·TC pass/fail 한 줄)

# 메뉴 셸에 이전 버전이 남아 있어도 항상 최신 함수로 다시 정의한다.
VL_LOG_FORMAT_LOADED="true"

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

# step_name → VL_LOG_STEP_KIND(sub|phase), VL_LOG_STEP_AT, VL_LOG_STEP_INT, VL_LOG_STEP_TITLE
# 제목 기준:
#   소단계(N-M.) → N-M. 소단계 제목
#   대단계(소단계 없음) → N. TC명 ([AT]/(INT) 접두만 제거)
_vl_log_parse_step_ids() {
	local step_name="${1:-}"
	VL_LOG_STEP_KIND="phase"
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

	local rest="$step_name" num_prefix=""
	if [[ "$rest" =~ ^([0-9]+-[0-9]+\.)[[:space:]]*(.*)$ ]]; then
		VL_LOG_STEP_KIND="sub"
		num_prefix="${BASH_REMATCH[1]} "
		rest="${BASH_REMATCH[2]}"
	elif [[ "$rest" =~ ^([0-9]+\.)[[:space:]]*(.*)$ ]]; then
		num_prefix="${BASH_REMATCH[1]} "
		rest="${BASH_REMATCH[2]}"
	fi
	while [[ "$rest" =~ ^\([A-Z0-9_-]+\)[[:space:]]*(.*)$ ]]; do
		rest="${BASH_REMATCH[1]}"
	done
	while [[ "$rest" =~ ^\[[A-Z0-9_-]+\][[:space:]]*(.*)$ ]]; do
		rest="${BASH_REMATCH[1]}"
	done
	VL_LOG_STEP_TITLE="${num_prefix}${rest}"

	# 소단계: INT만 TSV에서 보강. 제목은 소단계 문구를 유지한다.
	[[ "$VL_LOG_STEP_KIND" == "sub" ]] || return 0
	[[ -n "$VL_LOG_STEP_AT" && -z "$VL_LOG_STEP_INT" ]] || return 0
	_vl_log_ensure_tc_id_map || return 0
	if viola_tc_lookup_at "$VL_LOG_STEP_AT" "$step_name"; then
		VL_LOG_STEP_INT="${VIOLA_TC_LOOKUP_TC_ID}"
	fi
}

# 소단계 PASS 식별자 — AT가 있으면 AT 전체(", " 구분), 없으면 N-M, 둘 다 없으면 step_name
# lookup 함수는 호출하지 않음 (TC 리포트 전역값 보존)
_vl_log_step_pass_token() {
	local step_name="${1:-}"
	local rest="$step_name" ats="" at
	while [[ "$rest" =~ (AT-VLA-[A-Z0-9]+-[0-9]+) ]]; do
		at="${BASH_REMATCH[1]}"
		[[ ", ${ats}," == *", ${at},"* ]] || ats="${ats:+${ats}, }${at}"
		rest="${rest#*"$at"}"
	done
	if [[ -n "$ats" ]]; then
		printf '%s' "$ats"
		return 0
	fi
	if [[ "$step_name" =~ ^([0-9]+-[0-9]+) ]]; then
		printf '%s' "${BASH_REMATCH[1]}"
		return 0
	fi
	printf '%s' "${step_name:-?}"
}

# 소단계 PASS — 헤더에 제목이 있으므로 식별자만
_vl_log_emit_step_pass_line() {
	local step_name="${1:-}"
	printf '  ✅ PASS | %s\n' "$(_vl_log_step_pass_token "$step_name")"
}

_vl_log_emit_step_fail_line() {
	local step_name="${1:-}"
	printf '  ❌ FAIL | %s\n' "$(_vl_log_step_pass_token "$step_name")"
}

_vl_log_emit_step_skip_line() {
	local step_name="${1:-}"
	printf '  ⚠️ SKIP | %s\n' "$(_vl_log_step_pass_token "$step_name")"
}

# 대단계 헤더 제목 → VL_LOG_PHASE_INT(첫 번째), VL_LOG_PHASE_INTS(전체), VL_LOG_PHASE_TITLE
# 예: 1.(INT-VLA-031) nginx deployment 생성  /  6.(INT-VLA-040, INT-VLA-041) networkpolicy …
_vl_log_parse_phase_title() {
	local title="${1:-${VL_LOG_CURRENT_PHASE_TITLE:-}}"
	VL_LOG_PHASE_INT=""
	VL_LOG_PHASE_INTS=()
	VL_LOG_PHASE_TITLE=""
	[[ -n "$title" ]] || return 1
	local rest_int="$title" int
	while [[ "$rest_int" =~ (INT-VLA-[0-9]{3}) ]]; do
		int="${BASH_REMATCH[1]}"
		rest_int="${rest_int#*"$int"}"
		[[ " ${VL_LOG_PHASE_INTS[*]:-} " == *" $int "* ]] || VL_LOG_PHASE_INTS+=("$int")
	done
	[[ ${#VL_LOG_PHASE_INTS[@]} -gt 0 ]] && VL_LOG_PHASE_INT="${VL_LOG_PHASE_INTS[0]}"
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

# INT ID 가 여러 개인 대단계는 ID 마다 한 줄
_vl_log_emit_phase_int_lines() {
	local mark="${1:-}" int
	for int in "${VL_LOG_PHASE_INTS[@]}"; do
		printf '  %s | %s | %s\n' "$mark" "$int" "${VL_LOG_PHASE_TITLE:-?}"
	done
}

_vl_log_emit_phase_pass_line() {
	_vl_log_parse_phase_title "${1:-}"
	if [[ ${#VL_LOG_PHASE_INTS[@]} -gt 0 ]]; then
		_vl_log_emit_phase_int_lines "✅ PASS"
	else
		printf '  ✅ PASS | %s\n' "${VL_LOG_PHASE_TITLE:-?}"
	fi
}

_vl_log_emit_phase_fail_line() {
	_vl_log_parse_phase_title "${1:-}"
	if [[ ${#VL_LOG_PHASE_INTS[@]} -gt 0 ]]; then
		_vl_log_emit_phase_int_lines "❌ FAIL"
	else
		printf '  ❌ FAIL | - | %s\n' "${VL_LOG_PHASE_TITLE:-?}"
	fi
}

_vl_log_emit_phase_skip_line() {
	_vl_log_parse_phase_title "${1:-}"
	if [[ ${#VL_LOG_PHASE_INTS[@]} -gt 0 ]]; then
		_vl_log_emit_phase_int_lines "⚠️ SKIP"
	else
		printf '  ⚠️ SKIP | %s\n' "${VL_LOG_PHASE_TITLE:-?}"
	fi
}

_vl_log_format_fail_reason() {
	local http_code="${1:-?}" message="${2:-}"
	if [[ -n "$message" && "$message" != "null" ]]; then
		printf 'HTTP %s | %s' "$http_code" "$message"
	else
		printf 'HTTP %s' "$http_code"
	fi
}

_vl_log_should_skip_failed_summary_step() {
	local step_name="${1:-}"
	[[ "$step_name" =~ ^[0-9]+단계: ]] && return 0
	# 소단계
	[[ "$step_name" =~ ^[0-9]+-[0-9]+\. ]] && return 1
	# 대단계 TC (INT) 또는 삭제 단계
	[[ "$step_name" =~ INT-VLA- ]] && return 1
	[[ "$step_name" =~ 삭제 ]] && return 1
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
		if [[ "$http_code" != "SKIP" ]]; then
			_vl_log_should_skip_failed_summary_step "$step_name" && continue
		fi
		printf '   - %s\n' "$step_name"
		printf '     %s\n' "$(_vl_log_format_fail_reason "$http_code" "$message")"
		shown=$((shown + 1))
	done
	[[ "$shown" -eq 0 ]] && echo "   (표시할 실패 단계 없음)"
}

_vl_log_phase_divider() {
	ui_divider thin
}

# header가 위·아래 thin을 그리므로 no-op (호출부 호환)
vl_log_phase_sep() { :; }

vl_log_phase_header() {
	local title="${1:-}" divider_mode="${2:-divider}"
	export VL_LOG_CURRENT_PHASE_TITLE="$title"
	echo ""
	if [[ "${VL_LOG_PHASE_STYLE:-modern}" == "legacy" ]]; then
		echo "📋 ${title}"
		return 0
	fi
	[[ "$divider_mode" != "no_divider" ]] && _vl_log_phase_divider
	echo "📦 ${title}"
	[[ "$divider_mode" != "no_divider" ]] && _vl_log_phase_divider
}

vl_log_step_open() {
	local step_name="${1:-}"
	echo ""
	echo "${step_name}"
	export VL_LOG_STEP_OPEN_DONE="1"
}

# 대기 메시지 (S03 1-4 패턴의 ⏳ 단계)
# 다음 블로킹 GET/sleep 전에 한 줄이 보이게 stdout을 flush
vl_log_wait() {
	local msg="${1:-}"
	[[ -n "$msg" ]] || return 0
	printf '  ⏳ %s\n' "$msg"
	awk 'BEGIN { fflush(); exit }' </dev/null 2>/dev/null || true
}

# S03 표준: 📋 + start_step_timer (POST/GET 즉시 실행)
vl_log_step_begin() {
	local step_name="${1:-}"
	vl_log_step_open "$step_name"
	start_step_timer "$step_name"
}

# S03 1-4 패턴: 📋 step → ⏳ wait → sleep → timer → API/검증
vl_log_step_open_wait() {
	local step_name="${1:-}"
	local wait_msg="${2:-}"
	local wait_secs="${3:-0}"
	vl_log_step_open "$step_name"
	[[ -n "$wait_msg" ]] && vl_log_wait "$wait_msg"
	if [[ -n "$wait_secs" && "$wait_secs" =~ ^[0-9]+$ && "$wait_secs" -gt 0 ]]; then
		sleep "$wait_secs"
	fi
	[[ -n "$wait_msg" ]] && echo ""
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
		[[ -n "$http_code" ]] && echo "  📄 실패 결과" && echo "     HTTP : $http_code"
		[[ -n "$VIOLA_FAIL_RAW_MESSAGE" ]] && echo "     message : $VIOLA_FAIL_RAW_MESSAGE"
		echo ""
	fi
	_vl_log_emit_step_fail_line "$step_name"
}

vl_log_step_skip() {
	_vl_log_emit_step_skip_line "${1:-}"
}

# 대단계 요약만 PASS | INT | tcname (vl_log_phase_header 제목 기준)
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

vl_log_phase_skip() {
	unset -v phase_no message
	echo ""
	_vl_log_emit_phase_skip_line "${VL_LOG_CURRENT_PHASE_TITLE:-}"
}
