#!/bin/bash
# =============================================================================
# Viola 일괄 생성 — 시나리오마다 create → post → delete (S10·abn 제외)
# =============================================================================

__VL_BATCH_CREATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${__VL_BATCH_CREATE_DIR}/viola_batch_common.sh"

run_all_scenarios_create() {
	local root="${PROJECT_ROOT:-$VL_BATCH_PROJECT_ROOT}"
	local scen _rc

	if declare -f scen_header >/dev/null 2>&1; then
		scen_header "일괄 생성 테스트"
	fi

	echo ""
	ui_divider thick 2>/dev/null || true
	echo "▶ 일괄 생성: S1→S2→S3→S4→S5→S6→S9→S11 각각 create → post → delete"
	ui_divider thick 2>/dev/null || true
	echo ""

	if [[ -z "${NAMESPACE:-}" ]]; then
		echo -e "${RED:-}❌ NAMESPACE 가 비어 있습니다. 환경 설정을 확인하세요.${NC:-}"
		return 1
	fi

	if ! viola_batch_init_run_state; then
		echo -e "${RED:-}❌ 배치 상태 폴더 초기화 실패${NC:-}"
		return 1
	fi

	if ! viola_batch_ensure_pipeline; then
		return 1
	fi

	if ! pipeline_prompt_biz_ssh_settings "$root"; then
		return 1
	fi

	if ! viola_batch_prompt_tc_environment_once; then
		return 1
	fi

	export VIOLA_BATCH_CREATE=1

	for scen in "${VL_BATCH_CREATE_ORDER[@]}"; do
		_rc=0
		viola_batch_run_micro_cycle "$scen" || _rc=$?
		if [[ "$_rc" -eq 2 ]]; then
			_viola_batch_create_cleanup
			viola_batch_print_summary
			return 0
		fi
	done

	_viola_batch_create_cleanup
	viola_batch_print_summary
	return 0
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
	run_all_scenarios_create
fi
