#!/bin/bash
# Viola 시나리오 로그·화면 포맷 진입점 (lib/logger.sh 는 변경하지 않음)

_VL_LOG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# VL_LOG_LOADED 는 export 하지 않음 — 메뉴 셸에서 시나리오 source 후 bash 서브셸(all delete 등)이
# 플래그만 상속받고 함수는 없어 vl_log_step_begin: command not found 가 나는 문제 방지
if [[ "${VL_LOG_LOADED:-}" == "true" ]] && declare -f vl_log_step_begin &>/dev/null; then
	# shellcheck source=/dev/null
	source "${_VL_LOG_DIR}/vl_log_format.sh"
	# shellcheck source=/dev/null
	source "${_VL_LOG_DIR}/vl_log_delete.sh"
	declare -f vl_log_hook_api_printers &>/dev/null && vl_log_hook_api_printers
	unset _VL_LOG_DIR
	return 0 2>/dev/null || exit 0
fi
VL_LOG_LOADED="true"
export VL_LOG_ENABLED="1"

if [[ -z "${LIB_ROOT:-}" && -n "${PROJECT_ROOT:-}" ]]; then
	LIB_ROOT="$(cd "${PROJECT_ROOT}/../../lib" 2>/dev/null && pwd)"
fi
if [[ -n "${LIB_ROOT:-}" && -f "${LIB_ROOT}/ui.sh" ]] && ! declare -f ui_divider &>/dev/null; then
	# shellcheck source=/dev/null
	source "${LIB_ROOT}/ui.sh"
fi
export UI_DIVIDER_STYLE="${UI_DIVIDER_STYLE:-thin}"

# shellcheck source=/dev/null
source "${_VL_LOG_DIR}/vl_log_format.sh"
# shellcheck source=/dev/null
source "${_VL_LOG_DIR}/vl_log_delete.sh"
# shellcheck source=/dev/null
source "$(cd "${_VL_LOG_DIR}/.." && pwd)/vl_get_resource_details.sh"
# shellcheck source=/dev/null
source "${_VL_LOG_DIR}/vl_log_api.sh"

if declare -f print_api_success &>/dev/null; then
	vl_log_hook_api_printers
fi

# start_step_timer 호출 시 📋 자동 출력 (vl_log_step_open 미사용 시). vl_log_step_begin 은 open 선행.
if declare -f start_step_timer &>/dev/null && ! declare -f _vl_log_orig_start_step_timer &>/dev/null; then
	eval "$(declare -f start_step_timer | sed '1s/start_step_timer/_vl_log_orig_start_step_timer/')"
	start_step_timer() {
		local step_name="${1:-}"
		if [[ -n "$step_name" && "${VL_LOG_STEP_OPEN_DONE:-}" != "1" ]]; then
			vl_log_step_open "$step_name"
		else
			unset VL_LOG_STEP_OPEN_DONE
		fi
		_vl_log_orig_start_step_timer "$@"
	}
fi

# record_step_result 직후 ✅/❌ 자동 출력 (S01/S09/S11/ABN 등). S03 은 명시적 vl_log_step_pass 사용.
if declare -f record_step_result &>/dev/null && ! declare -f _vl_log_orig_record_step_result &>/dev/null; then
	eval "$(declare -f record_step_result | sed '1s/record_step_result/_vl_log_orig_record_step_result/')"
	record_step_result() {
		_vl_log_orig_record_step_result "$@"
		[[ "${VL_LOG_AUTO_STEP_PASS:-1}" == "0" ]] && return 0
		local step_name="${1:-}"
		local success="${2:-}"
		local http_code="${4:-}"
		local detail="${5:-}"
		if [[ "$success" == "true" ]]; then
			vl_log_step_pass "$step_name"
		elif [[ "$success" == "false" ]]; then
			vl_log_step_fail "$step_name" "$http_code" "$detail"
		fi
	}
fi

unset _VL_LOG_DIR
