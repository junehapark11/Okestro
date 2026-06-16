#!/bin/bash
# =============================================================================
# Viola 일괄 실행 공통 — 시나리오 목록, manifest, ids 스냅샷, pipeline/ssh 연동
# =============================================================================

__VL_BATCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VL_BATCH_PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${__VL_BATCH_DIR}/../../.." && pwd)}"

# pipeline.sh · pipeline-env.sh · pipeline/ssh/ (main.sh 미경유 단독 실행 대비)
viola_batch_ensure_pipeline() {
	if declare -f pipeline_prompt_biz_ssh_settings >/dev/null 2>&1 \
		&& declare -f pipeline_step_post_script >/dev/null 2>&1; then
		return 0
	fi
	local _pl="${VL_BATCH_PROJECT_ROOT}/scripts/common/pipeline/pipeline.sh"
	if [[ ! -f "$_pl" ]]; then
		echo -e "${RED:-}❌ pipeline.sh 없음: ${_pl}${NC:-}" >&2
		return 1
	fi
	# shellcheck disable=SC1091
	source "$_pl"
}

# 일괄 create 순서 (S10·abn 제외) — 시나리오마다 create→post→delete
VL_BATCH_CREATE_ORDER=(1 2 3 4 5 6 9 11)

# post 스크립트 있는 시나리오
viola_batch_has_post() {
	case "$1" in
		1|2|3|4|5|6|9|11) return 0 ;;
		*) return 1 ;;
	esac
}

viola_batch_scenario_key() {
	case "$1" in
		1) echo "scenario_1" ;;
		2) echo "scenario_2" ;;
		3) echo "scenario_3" ;;
		4) echo "scenario_4" ;;
		5) echo "scenario_5" ;;
		6) echo "scenario_6" ;;
		9) echo "scenario_9" ;;
		11) echo "scenario_11" ;;
		*) echo "scenario_${1}" ;;
	esac
}

viola_batch_run_dir() {
	printf '%s\n' "${VL_BATCH_PROJECT_ROOT}/config/ids/batch"
}

_viola_batch_create_cleanup() {
	pipeline_biz_ssh_session_close 2>/dev/null || true
	unset VIOLA_BATCH_CREATE VIOLA_BATCH_TC_ENV_DONE TC_REPORT_SKIP_ENV_PROMPT
}

# 일괄 생성 시작 시 TC 리포트 실행 망(환경) 1회만 입력
viola_batch_prompt_tc_environment_once() {
	if [[ -n "${VIOLA_BATCH_TC_ENV_DONE:-}" ]]; then
		return 0
	fi
	if ! declare -f tc_report_prompt_environment >/dev/null 2>&1; then
		local _repo
		_repo="$(cd "${VL_BATCH_PROJECT_ROOT}/../.." 2>/dev/null && pwd)"
		if [[ -f "${_repo}/report/tc_report.sh" ]]; then
			# shellcheck disable=SC1091
			source "${_repo}/report/tc_report.sh"
		fi
	fi
	if ! declare -f tc_report_prompt_environment >/dev/null 2>&1; then
		echo -e "${YELLOW:-}⚠️ tc_report_prompt_environment 없음 — TC_REPORT_ENVIRONMENT=내부망${NC:-}"
		export TC_REPORT_ENVIRONMENT="${TC_REPORT_ENVIRONMENT:-내부망}"
	else
		export TC_REPORT_ENVIRONMENT_DEFAULT="${VIOLA_TC_REPORT_ENVIRONMENT:-${TC_REPORT_ENVIRONMENT:-내부망}}"
		tc_report_prompt_environment || return $?
		export VIOLA_TC_REPORT_ENVIRONMENT="${TC_REPORT_ENVIRONMENT}"
	fi
	export TC_REPORT_SKIP_ENV_PROMPT=1
	export VIOLA_BATCH_TC_ENV_DONE=1
	echo -e "${CYAN:-}   (일괄 생성 TC 리포트 망: ${TC_REPORT_ENVIRONMENT})${NC:-}"
	echo ""
	return 0
}

viola_batch_manifest_path() {
	printf '%s/manifest.tsv\n' "$(viola_batch_run_dir)"
}

viola_batch_ids_snapshot_path() {
	local scen="$1"
	printf '%s/ids_snapshot_%s.env\n' "$(viola_batch_run_dir)" "$scen"
}

viola_batch_init_run_state() {
	local run_dir
	run_dir="$(viola_batch_run_dir)"
	mkdir -p "$run_dir" || return 1
	local manifest
	manifest="$(viola_batch_manifest_path)"
	printf '%s\n' "batch_run_id	$(date '+%Y%m%d_%H%M%S')" >"$manifest"
	printf '%s\n' "phase	scenario	status	reason	tc_leaf	ids_snapshot" >>"$manifest"
	return 0
}

# $1=phase $2=scenario $3=status(OK|FAIL|SKIP) $4=reason $5=tc_leaf $6=ids_snapshot
viola_batch_manifest_append() {
	local manifest phase scen status reason leaf snap
	manifest="$(viola_batch_manifest_path)"
	phase="$(printf '%s' "${1:-}" | tr '\t' ' ')"
	scen="$(printf '%s' "${2:-}" | tr '\t' ' ')"
	status="$(printf '%s' "${3:-}" | tr '\t' ' ')"
	reason="$(printf '%s' "${4:-}" | tr '\t' ' ')"
	leaf="$(printf '%s' "${5:-}" | tr '\t' ' ')"
	snap="$(printf '%s' "${6:-}" | tr '\t' ' ')"
	printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$phase" "$scen" "$status" "$reason" "$leaf" "$snap" >>"$manifest"
}

viola_batch_snapshot_ids() {
	local scen="$1"
	local ids_src="${VL_BATCH_PROJECT_ROOT}/config/ids/ids.env"
	local snap
	snap="$(viola_batch_ids_snapshot_path "$scen")"
	[[ -f "$ids_src" ]] || return 1
	cp "$ids_src" "$snap" || return 1
	return 0
}

viola_batch_restore_ids() {
	local scen="$1"
	local snap ids_dst
	snap="$(viola_batch_ids_snapshot_path "$scen")"
	ids_dst="${VL_BATCH_PROJECT_ROOT}/config/ids/ids.env"
	[[ -f "$snap" ]] || return 1
	cp "$snap" "$ids_dst" || return 1
	return 0
}

# TC_REPORT_RUN_DIR → scenario_N/run_id leaf
viola_batch_tc_leaf_from_env() {
	local rd="${TC_REPORT_RUN_DIR:-}"
	[[ -n "$rd" ]] || return 1
	local repo_root scen_key run_id parent
	repo_root="$(cd "${VL_BATCH_PROJECT_ROOT}/../.." && pwd)" || return 1
	local base="${repo_root}/report/product-result/viola"
	rd="${rd%/}"
	case "$rd" in
		"$base"/*/*)
			parent="${rd%/*}"
			run_id="${rd##*/}"
			scen_key="${parent##*/}"
			printf '%s/%s\n' "$scen_key" "$run_id"
			return 0
			;;
		"$base"/*)
			printf '%s\n' "${rd##*/}"
			return 0
			;;
	esac
	return 1
}

# $1=scenario_num $2=default_leaf(optional) → stdout leaf, 0=ok
viola_batch_select_tc_leaf_for_post() {
	local scen="$1"
	local default_leaf="${2:-}"
	local scen_key repo_root base
	scen_key="$(viola_batch_scenario_key "$scen")"
	repo_root="$(cd "${VL_BATCH_PROJECT_ROOT}/../.." && pwd)" || return 1
	base="${repo_root}/report/product-result/viola"

	local -a dirs=()
	local run
	shopt -s nullglob
	if [[ -d "${base}/${scen_key}" ]]; then
		for run in "${base}/${scen_key}"/*; do
			[[ -d "$run" ]] || continue
			if [[ -f "$run/raw_steps.tsv" ]] || compgen -G "$run/raw_steps_*.tsv" >/dev/null 2>&1; then
				dirs+=("${scen_key}/$(basename "$run")")
			fi
		done
	fi
	shopt -u nullglob

	if [[ -n "$default_leaf" ]]; then
		local found=0 leaf
		for leaf in "${dirs[@]}"; do
			[[ "$leaf" == "$default_leaf" ]] && found=1 && break
		done
		if [[ "$found" -eq 1 && ${#dirs[@]} -le 1 ]]; then
			printf '%s\n' "$default_leaf"
			return 0
		fi
	fi

	if [[ ${#dirs[@]} -eq 0 ]]; then
		if [[ -n "$default_leaf" && -d "${base}/${default_leaf}" ]]; then
			printf '%s\n' "$default_leaf"
			return 0
		fi
		echo -e "   ${RED:-}❌ 시나리오 ${scen} TC run 폴더 없음 (report/product-result/viola/${scen_key})${NC:-}" >&2
		return 1
	fi

	if [[ ${#dirs[@]} -eq 1 ]]; then
		printf '%s\n' "${dirs[0]}"
		return 0
	fi

	echo ""
	echo -e "   ${CYAN:-}━━ 시나리오 ${scen} — TC 리포트 run 선택 ━━${NC:-}"
	local i
	for ((i = 0; i < ${#dirs[@]}; i++)); do
		local mark=""
		[[ "${dirs[$i]}" == "$default_leaf" ]] && mark=" (이번 배치)"
		echo "     $((i + 1))) ${dirs[$i]}${mark}"
	done
	echo ""
	local sel
	read -r -p "   ➜ 번호 > " sel || true
	sel="${sel:-1}"
	if ! [[ "$sel" =~ ^[0-9]+$ ]] || ((sel < 1 || sel > ${#dirs[@]})); then
		echo -e "   ${RED:-}❌ 잘못된 번호${NC:-}" >&2
		return 1
	fi
	printf '%s\n' "${dirs[$((sel - 1))]}"
	return 0
}

# get_scenario_script_and_func · SCENARIOS_BASE 는 menu.sh 에서 정의
viola_batch_invoke_scenario() {
	local scenario_number="$1"
	local mode="$2"
	local pair script_name func_name script_path

	if ! declare -f get_scenario_script_and_func >/dev/null 2>&1; then
		echo -e "${RED:-}❌ get_scenario_script_and_func 없음 — menu.sh 로드 확인${NC:-}" >&2
		return 1
	fi

	pair="$(get_scenario_script_and_func "$scenario_number" "$mode")"
	[[ -n "$pair" ]] || return 1

	script_name="${pair%% *}"
	func_name="${pair#* }"
	script_path="${SCENARIOS_BASE:-${VL_BATCH_PROJECT_ROOT}/scripts/scenarios}/${mode}/${script_name}"
	[[ -f "$script_path" ]] || script_path="${SCENARIOS_BASE:-${VL_BATCH_PROJECT_ROOT}/scripts/scenarios}/${script_name}"
	[[ -f "$script_path" ]] || return 1

	# shellcheck disable=SC1090
	source "$script_path" || return 1
	export VIOLA_BATCH_MODE=1
	"$func_name"
	local _rc=$?
	unset VIOLA_BATCH_MODE
	return "$_rc"
}

# 시나리오 1건 — create → post → delete (S1 정책: create API 일부 실패해도 post·delete 수행)
# 반환: 0=완료, 2=사용자 취소(일괄 중단)
viola_batch_run_micro_cycle() {
	local scen="$1"
	local leaf snap _rc _post_rc _del_rc _tc_leaf

	echo ""
	echo -e "${CYAN:-}━━ 시나리오 ${scen} — create ━━${NC:-}"
	_rc=0
	viola_batch_invoke_scenario "$scen" create || _rc=$?
	if [[ "$_rc" -eq 2 ]]; then
		return 2
	fi

	leaf=""
	snap=""
	if viola_batch_snapshot_ids "$scen"; then
		snap="$(viola_batch_ids_snapshot_path "$scen")"
	fi
	leaf="$(viola_batch_tc_leaf_from_env 2>/dev/null || true)"

	if [[ "$_rc" -eq 0 ]]; then
		viola_batch_manifest_append "create" "$scen" "OK" "" "$leaf" "$snap"
	else
		viola_batch_manifest_append "create" "$scen" "FAIL" "rc=${_rc} (post/delete 계속)" "$leaf" "$snap"
		echo -e "${YELLOW:-}⚠️ S${scen} create 일부 API 실패(rc=${_rc}) — post·delete 는 계속 수행합니다.${NC:-}"
	fi

	echo ""
	echo -e "${CYAN:-}━━ 시나리오 ${scen} — post ━━${NC:-}"
	_post_rc=0
	_tc_leaf=""
	if viola_batch_has_post "$scen"; then
		if _tc_leaf="$(viola_batch_select_tc_leaf_for_post "$scen" "$leaf")"; then
			if viola_batch_run_post "$scen" "$_tc_leaf"; then
				viola_batch_manifest_append "post" "$scen" "OK" "" "$_tc_leaf" ""
			else
				_post_rc=1
				viola_batch_manifest_append "post" "$scen" "FAIL" "pipeline_step_post_script" "$_tc_leaf" ""
			fi
		else
			_post_rc=1
			viola_batch_manifest_append "post" "$scen" "FAIL" "tc_leaf 선택 실패" "" ""
		fi
	else
		viola_batch_manifest_append "post" "$scen" "SKIP" "post 없음" "" ""
	fi

	echo ""
	echo -e "${CYAN:-}━━ 시나리오 ${scen} — delete ━━${NC:-}"
	viola_batch_restore_ids "$scen" 2>/dev/null || true
	_del_rc=0
	viola_batch_invoke_scenario "$scen" delete || _del_rc=$?
	if [[ "$_del_rc" -eq 2 ]]; then
		return 2
	fi
	if [[ "$_del_rc" -eq 0 ]]; then
		viola_batch_manifest_append "delete" "$scen" "OK" "" "" ""
	else
		viola_batch_manifest_append "delete" "$scen" "FAIL" "scenario_${scen}_delete" "" ""
	fi

	[[ "$_post_rc" -ne 0 ]] && echo -e "${YELLOW:-}⚠️ S${scen} post 실패 — delete 는 수행함${NC:-}"
	[[ "$_rc" -ne 0 ]] && echo -e "${YELLOW:-}⚠️ S${scen} create API 실패 있음 — post·delete 단계는 완료했습니다.${NC:-}"
	return 0
}

viola_batch_run_post() {
	local scen="$1"
	local tc_leaf="$2"
	local root="${PROJECT_ROOT:-$VL_BATCH_PROJECT_ROOT}"

	if ! viola_batch_ensure_pipeline; then
		return 1
	fi
	if ! declare -f get_scenario_post_script >/dev/null 2>&1; then
		echo -e "${RED:-}❌ pipeline 미로드 — get_scenario_post_script 없음${NC:-}" >&2
		return 1
	fi
	if ! declare -f pipeline_step_post_script >/dev/null 2>&1; then
		echo -e "${RED:-}❌ pipeline_step_post_script 없음${NC:-}" >&2
		return 1
	fi

	local post_f
	post_f="$(get_scenario_post_script "$scen")"
	[[ -n "$post_f" ]] || return 0

	if [[ -z "${NAMESPACE:-}" ]]; then
		echo -e "${RED:-}❌ NAMESPACE 비어 있음${NC:-}" >&2
		return 1
	fi

	viola_batch_restore_ids "$scen" 2>/dev/null || true

	[[ -n "${TC_REPORT_ENVIRONMENT:-}" ]] || export TC_REPORT_ENVIRONMENT="${VIOLA_TC_REPORT_ENVIRONMENT:-내부망}"
	export TC_REPORT_POST_ENV_FROM_CLI=1
	export PIPELINE_TC_REPORT_SYNC_LEAF="$tc_leaf"
	pipeline_step_post_script "$root" "$post_f" "$NAMESPACE" "$tc_leaf"
	local _rc=$?
	unset PIPELINE_TC_REPORT_SYNC_LEAF
	return "$_rc"
}

viola_batch_print_summary() {
	local manifest phase scen status reason
	manifest="$(viola_batch_manifest_path)"
	[[ -f "$manifest" ]] || return 0

	echo ""
	ui_divider thick 2>/dev/null || echo "======================================================================"
	echo "📋 일괄 실행 요약 (manifest: config/ids/batch/manifest.tsv)"
	ui_divider thin 2>/dev/null || true
	echo ""

	local ok=0 fail=0 skip=0
	while IFS=$'\t' read -r phase scen status reason _rest; do
		[[ "$phase" == "phase" || "$phase" == "batch_run_id" ]] && continue
		[[ -z "$phase" ]] && continue
		case "$status" in
			OK) ((ok++)) ;;
			FAIL) ((fail++)) ;;
			SKIP) ((skip++)) ;;
		esac
		printf '  %-8s S%-4s %-6s %s\n' "$phase" "$scen" "$status" "${reason:-}"
	done <"$manifest"

	echo ""
	echo "  합계: OK=${ok}  FAIL=${fail}  SKIP=${skip}"
	ui_divider thick 2>/dev/null || true
	echo ""
}
