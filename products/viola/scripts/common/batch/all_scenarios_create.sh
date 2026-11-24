#!/bin/bash
# =============================================================================
# Viola 일괄 생성 — 범위 선택 후 시나리오마다 create → post → delete
# =============================================================================

__VL_BATCH_CREATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${__VL_BATCH_CREATE_DIR}/viola_batch_common.sh"

run_all_scenarios_create() {
	local root="${PROJECT_ROOT:-$VL_BATCH_PROJECT_ROOT}"
	local scen _rc _scope_rc

	_scope_rc=0
	viola_batch_select_scope || _scope_rc=$?
	if [[ "$_scope_rc" -eq 2 ]]; then
		return 2
	fi
	if [[ "$_scope_rc" -ne 0 ]]; then
		return 1
	fi

	echo ""
	ui_divider thick 2>/dev/null || true
	echo "▶ 일괄 생성: $(viola_batch_scope_order_label)"
	echo "   범위: ${VIOLA_BATCH_SCOPE_LABEL:-}"
	echo "   (각 시나리오: Create → K8S 클러스터 내 검증 → Delete)"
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

	local _ssh_rc=0
	pipeline_prompt_biz_ssh_settings "$root" "" "" "일괄 실행 취소" "back" || _ssh_rc=$?
	if [[ "$_ssh_rc" -eq 2 ]]; then
		echo -e "${YELLOW:-}⚠️ SSH 연결 정보 입력을 취소했습니다 — 일괄 실행을 중단합니다.${NC:-}"
		return 2
	fi
	if [[ "$_ssh_rc" -ne 0 ]]; then
		return 1
	fi

	if ! viola_batch_prompt_tc_environment_once; then
		return 1
	fi

	viola_batch_save_base_ctx

	if ! viola_batch_run_preflight_for_scope; then
		echo -e "${RED:-}❌ 사전 확인 실패 — 일괄 실행을 중단합니다.${NC:-}"
		return 1
	fi

	viola_batch_clear_s10_runtime_leaks
	viola_batch_restore_base_ctx

	export VIOLA_BATCH_CREATE=1
	viola_batch_result_mark_start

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
