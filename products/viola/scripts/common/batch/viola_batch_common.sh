#!/bin/bash
# Viola 일괄 실행 공통 — create→post→delete · manifest · ids · pipeline

__VL_BATCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VL_BATCH_PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${__VL_BATCH_DIR}/../../.." && pwd)}"

# shellcheck disable=SC1091
source "${__VL_BATCH_DIR}/viola_batch_menu.sh"

# --- read 래퍼 (배치 사전 확인 → create 대화형 대체) ---

VIOLA_BATCH_READ_QUEUE=()

# read 래퍼 설치
viola_batch_read_wrapper_install() {
	if declare -f read >/dev/null 2>&1 && [[ "$(type -t read)" == "function" ]]; then
		return 0
	fi
	# shellcheck disable=SC2120
	read() {
		if [[ "${VIOLA_BATCH_READ_WRAPPER_ACTIVE:-}" == "1" && ${#VIOLA_BATCH_READ_QUEUE[@]} -gt 0 ]]; then
			local _val="${VIOLA_BATCH_READ_QUEUE[0]}"
			VIOLA_BATCH_READ_QUEUE=("${VIOLA_BATCH_READ_QUEUE[@]:1}")
			REPLY="$_val"
			local _arg _var=""
			for _arg in "$@"; do
				case "$_arg" in
					-*) ;;
					*) _var="$_arg" ;;
				esac
			done
			[[ -n "$_var" ]] && printf -v "$_var" '%s' "$_val"
			return 0
		fi
		builtin read "$@"
	}
}

# read 래퍼 활성
viola_batch_read_wrapper_enable() {
	export VIOLA_BATCH_READ_WRAPPER_ACTIVE=1
}

# read 래퍼 해제
viola_batch_read_wrapper_disable() {
	unset VIOLA_BATCH_READ_WRAPPER_ACTIVE
	unset -f read 2>/dev/null || true
	viola_batch_read_wrapper_install
}

# 큐에 응답 추가
viola_batch_read_queue_push() {
	VIOLA_BATCH_READ_QUEUE+=("$1")
}

# 응답 큐 비우기
viola_batch_read_queue_clear() {
	VIOLA_BATCH_READ_QUEUE=()
}

viola_batch_read_wrapper_install

# --- pipeline · 시나리오 메타 ---

# post/post.sh 로드 (Biz post · TC 동기화)
viola_batch_ensure_pipeline() {
	if declare -f pipeline_prompt_biz_ssh_settings >/dev/null 2>&1 \
		&& declare -f pipeline_step_post_script >/dev/null 2>&1; then
		return 0
	fi
	local _pl="${VL_BATCH_PROJECT_ROOT}/scripts/common/pipeline/post/post.sh"
	[[ -f "$_pl" ]] || {
		echo -e "${RED:-}❌ post.sh 없음: ${_pl}${NC:-}" >&2
		return 1
	}
	# shellcheck disable=SC1091
	source "$_pl"
}

# 일괄 create 순서 (scope 선택으로 갱신, 기본 S01~S06)
VL_BATCH_CREATE_ORDER=(1 2 3 4 5 6)

# post 스크립트 보유 여부
viola_batch_has_post() {
	case "$1" in
		1 | 2 | 3 | 4 | 5 | 6 | 9 | 11 | abn) return 0 ;;
		*) return 1 ;;
	esac
}

# 시나리오 번호 → TC 폴더 키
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
		abn) echo "scenario_abn" ;;
		*) echo "scenario_${1}" ;;
	esac
}

# 배치 run 디렉터리
viola_batch_run_dir() {
	printf '%s\n' "${VL_BATCH_PROJECT_ROOT}/config/ids/batch"
}

# --- base ctx (S10이 ns·cluster·repo 덮어쓰기 방지) ---

# 값 있으면 export, 없으면 unset
_viola_batch_export_or_unset() {
	local _var="$1" _val="${2:-}"
	if [[ -n "$_val" ]]; then
		export "${_var}=${_val}"
	else
		unset "$_var"
	fi
}

# 공통 환경 스냅샷 저장
viola_batch_save_base_ctx() {
	[[ -n "${VIOLA_BATCH_BASE_CTX_SAVED:-}" ]] && return 0
	export VIOLA_BATCH_BASE_NAMESPACE="${NAMESPACE:-}"
	export VIOLA_BATCH_BASE_X_PROVIDER_ID="${X_PROVIDER_ID:-}"
	export VIOLA_BATCH_BASE_X_PROVIDER_NAME="${X_PROVIDER_NAME:-}"
	export VIOLA_BATCH_BASE_WORKER_NODE="${WORKER_NODE_NAME:-${WorkerNodeName:-}}"
	export VIOLA_BATCH_BASE_IMAGE_REPO="${IMAGE_REPO:-}"
	export VIOLA_BATCH_BASE_GPU_RESOURCE_TYPE="${GPU_RESOURCE_TYPE:-}"
	export VIOLA_BATCH_BASE_VL_HTTP_PROVIDER_ID="${VL_HTTP_PROVIDER_ID:-}"
	export VIOLA_BATCH_BASE_VL_HTTP_PROVIDER_NAME="${VL_HTTP_PROVIDER_NAME:-}"
	export VIOLA_BATCH_BASE_CTX_SAVED=1
}

# 공통 환경 스냅샷 복원
viola_batch_restore_base_ctx() {
	[[ "${VIOLA_BATCH_BASE_CTX_SAVED:-}" != "1" ]] && return 0
	export NAMESPACE="${VIOLA_BATCH_BASE_NAMESPACE:-}"
	export X_PROVIDER_ID="${VIOLA_BATCH_BASE_X_PROVIDER_ID:-}"
	export X_PROVIDER_NAME="${VIOLA_BATCH_BASE_X_PROVIDER_NAME:-}"
	export WORKER_NODE_NAME="${VIOLA_BATCH_BASE_WORKER_NODE:-}"
	export WorkerNodeName="${VIOLA_BATCH_BASE_WORKER_NODE:-}"
	_viola_batch_export_or_unset IMAGE_REPO "${VIOLA_BATCH_BASE_IMAGE_REPO:-}"
	_viola_batch_export_or_unset GPU_RESOURCE_TYPE "${VIOLA_BATCH_BASE_GPU_RESOURCE_TYPE:-}"
	_viola_batch_export_or_unset VL_HTTP_PROVIDER_ID "${VIOLA_BATCH_BASE_VL_HTTP_PROVIDER_ID:-}"
	_viola_batch_export_or_unset VL_HTTP_PROVIDER_NAME "${VIOLA_BATCH_BASE_VL_HTTP_PROVIDER_NAME:-}"
}

# S10 사전 확인값 적용
viola_batch_apply_s10_ctx() {
	[[ "${VIOLA_BATCH_S10_PREFLIGHT_DONE:-}" != "1" ]] && return 0
	_viola_batch_export_or_unset VL_HTTP_PROVIDER_ID "${VIOLA_BATCH_S10_CLUSTER_PROVIDER_ID:-}"
	if [[ -n "${VIOLA_BATCH_S10_CLUSTER_PROVIDER_NAME:-}" && "${VIOLA_BATCH_S10_CLUSTER_PROVIDER_NAME}" != "-" ]]; then
		export VL_HTTP_PROVIDER_NAME="${VIOLA_BATCH_S10_CLUSTER_PROVIDER_NAME}"
	else
		unset VL_HTTP_PROVIDER_NAME
	fi
	[[ -n "${VIOLA_BATCH_S10_WORKER_NODE_NAME:-}" ]] && export WORKER_NODE_NAME="${VIOLA_BATCH_S10_WORKER_NODE_NAME}"
	[[ -n "${VIOLA_BATCH_S10_GPU_RESOURCE_TYPE:-}" ]] && export GPU_RESOURCE_TYPE="${VIOLA_BATCH_S10_GPU_RESOURCE_TYPE}"
}

# S10 preflight 임시 런타임 env 정리
viola_batch_clear_s10_runtime_leaks() {
	unset WORKER_NODE_NAME GPU_RESOURCE_TYPE
	unset VL_HTTP_PROVIDER_ID VL_HTTP_PROVIDER_NAME
}

# 일괄 생성 종료 정리
_viola_batch_create_cleanup() {
	pipeline_biz_ssh_session_close 2>/dev/null || true
	viola_batch_read_wrapper_disable
	viola_batch_read_queue_clear
	unset VIOLA_BATCH_CREATE VIOLA_BATCH_TC_ENV_DONE TC_REPORT_SKIP_ENV_PROMPT
	unset VIOLA_BATCH_SCOPE_KEY VIOLA_BATCH_SCOPE_LABEL
	unset VIOLA_BATCH_S9_HELM_OK VIOLA_BATCH_S9_HARBOR_PUSH_OK VIOLA_BATCH_S9_PREFLIGHT_DONE
	unset VIOLA_BATCH_S9_SC_MODE VIOLA_BATCH_S9_SC_NAME
	unset VIOLA_BATCH_S11_PREREQ_OK VIOLA_BATCH_S11_PREFLIGHT_DONE VIOLA_BATCH_S11_IMAGE_PREFLIGHT_DONE
	unset VIOLA_BATCH_S11_SC_NAME
	unset VIOLA_BATCH_S11_IMAGE_REGISTRY VIOLA_BATCH_S11_IMAGE_REPOSITORY
	unset VIOLA_BATCH_S11_IMAGE_TAG_INITIAL VIOLA_BATCH_S11_IMAGE_TAG_UPGRADE
	unset VIOLA_BATCH_S10_GPU_CLUSTER_OK VIOLA_BATCH_S10_PREFLIGHT_DONE
	unset VIOLA_BATCH_S10_CLUSTER_NAME VIOLA_BATCH_S10_CLUSTER_PROVIDER_ID VIOLA_BATCH_S10_CLUSTER_PROVIDER_NAME
	unset VIOLA_BATCH_S10_WORKER_NODE_NAME VIOLA_BATCH_S10_GPU_RESOURCE_TYPE
	unset VIOLA_BATCH_S10_PREFLIGHT_ACTIVE
	unset VIOLA_BATCH_BASE_CTX_SAVED
	unset VIOLA_BATCH_BASE_NAMESPACE VIOLA_BATCH_BASE_X_PROVIDER_ID VIOLA_BATCH_BASE_X_PROVIDER_NAME
	unset VIOLA_BATCH_BASE_WORKER_NODE VIOLA_BATCH_BASE_IMAGE_REPO VIOLA_BATCH_BASE_GPU_RESOURCE_TYPE
	unset VIOLA_BATCH_BASE_VL_HTTP_PROVIDER_ID VIOLA_BATCH_BASE_VL_HTTP_PROVIDER_NAME
}

# TC 리포트 망 1회 입력
viola_batch_prompt_tc_environment_once() {
	[[ -n "${VIOLA_BATCH_TC_ENV_DONE:-}" ]] && return 0
	if ! declare -f tc_report_prompt_environment >/dev/null 2>&1; then
		local _repo
		_repo="$(cd "${VL_BATCH_PROJECT_ROOT}/../.." 2>/dev/null && pwd)"
		[[ -f "${_repo}/report/tc_report.sh" ]] && source "${_repo}/report/tc_report.sh"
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

# --- manifest · ids 스냅샷 ---

# manifest.tsv 경로
viola_batch_manifest_path() {
	printf '%s/manifest.tsv\n' "$(viola_batch_run_dir)"
}

# ids 스냅샷 경로
viola_batch_ids_snapshot_path() {
	printf '%s/ids_snapshot_%s.env\n' "$(viola_batch_run_dir)" "$1"
}

# 배치 run 상태 초기화
viola_batch_init_run_state() {
	local run_dir manifest
	run_dir="$(viola_batch_run_dir)"
	mkdir -p "$run_dir" || return 1
	manifest="$(viola_batch_manifest_path)"
	printf '%s\n' "batch_run_id	$(date '+%Y%m%d_%H%M%S')" >"$manifest"
	printf '%s\n' "batch_scope	${VIOLA_BATCH_SCOPE_KEY:-base}" >>"$manifest"
	printf '%s\n' "batch_scope_label	${VIOLA_BATCH_SCOPE_LABEL:-}" >>"$manifest"
	printf '%s\n' "phase	scenario	status	reason	tc_leaf	ids_snapshot" >>"$manifest"
}

# manifest 한 줄 추가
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

# ids.env → 시나리오 스냅샷
viola_batch_snapshot_ids() {
	local scen="$1" snap
	snap="$(viola_batch_ids_snapshot_path "$scen")"
	[[ -f "${VL_BATCH_PROJECT_ROOT}/config/ids/ids.env" ]] || return 1
	cp "${VL_BATCH_PROJECT_ROOT}/config/ids/ids.env" "$snap"
}

# 스냅샷 → ids.env 복원
viola_batch_restore_ids() {
	local scen="$1" snap
	snap="$(viola_batch_ids_snapshot_path "$scen")"
	[[ -f "$snap" ]] || return 1
	cp "$snap" "${VL_BATCH_PROJECT_ROOT}/config/ids/ids.env"
}

# --- TC leaf ---

# TC_REPORT_RUN_DIR → scenario_N/run_id leaf
viola_batch_tc_leaf_from_run_dir() {
	local rd="$1"
	[[ -n "$rd" ]] || return 1
	local repo_root scen_key run_id parent base
	repo_root="$(cd "${VL_BATCH_PROJECT_ROOT}/../.." && pwd)" || return 1
	base="${repo_root}/report/product-result/viola"
	rd="${rd%/}"
	case "$rd" in
		"$base"/*/*)
			parent="${rd%/*}"
			run_id="${rd##*/}"
			scen_key="${parent##*/}"
			printf '%s/%s\n' "$scen_key" "$run_id"
			;;
		"$base"/*)
			printf '%s\n' "${rd##*/}"
			;;
		*/*)
			scen_key="${rd%/*}"
			run_id="${rd##*/}"
			printf '%s/%s\n' "${scen_key##*/}" "$run_id"
			;;
		*) return 1 ;;
	esac
}

# ids 스냅샷의 TC_REPORT_RUN_DIR → leaf
viola_batch_tc_leaf_from_ids_snapshot() {
	local scen="$1" snap rd
	snap="$(viola_batch_ids_snapshot_path "$scen")"
	[[ -f "$snap" ]] || return 1
	rd="$(
		grep -E '^export TC_REPORT_RUN_DIR=' "$snap" 2>/dev/null | tail -1 \
			| sed -E 's/^export TC_REPORT_RUN_DIR="?([^"]*)"?/\1/'
	)"
	viola_batch_tc_leaf_from_run_dir "$rd"
}

# TC run 목록 출력
_viola_batch_print_tc_dirs() {
	local -n _dirs="$1"
	local ids_leaf="${2:-}" i mark
	for ((i = 0; i < ${#_dirs[@]}; i++)); do
		mark=""
		[[ -n "$ids_leaf" && "${_dirs[$i]}" == "$ids_leaf" ]] && mark=" (이번 create — 자동 선택)"
		echo "     $((i + 1))) ${_dirs[$i]}${mark}" >&2
	done
}

# post용 TC leaf 자동 선택 ($2=out_var)
viola_batch_select_tc_leaf_for_post() {
	local scen="$1" out_var="${2:-_VIOLA_BATCH_SELECTED_TC_LEAF}"
	local scen_key repo_root base ids_leaf matched=0 leaf
	local -a dirs=()

	scen_key="$(viola_batch_scenario_key "$scen")"
	repo_root="$(cd "${VL_BATCH_PROJECT_ROOT}/../.." && pwd)" || return 1
	base="${repo_root}/report/product-result/viola"

	ids_leaf="$(viola_batch_tc_leaf_from_ids_snapshot "$scen" 2>/dev/null || true)"
	if [[ -z "$ids_leaf" ]]; then
		echo -e "   ${YELLOW:-}ℹ️ post SKIP — ids 스냅샷에 TC_REPORT_RUN_DIR 없음 (create 미완료 또는 TC 리포트 미생성)${NC:-}" >&2
		return 1
	fi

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

	if [[ ${#dirs[@]} -eq 0 ]]; then
		echo -e "   ${YELLOW:-}ℹ️ post SKIP — TC run 폴더 없음 (report/product-result/viola/${scen_key}, ids: ${ids_leaf})${NC:-}" >&2
		return 1
	fi

	for leaf in "${dirs[@]}"; do
		[[ "$leaf" == "$ids_leaf" ]] && matched=1 && break
	done
	if [[ "$matched" -ne 1 ]]; then
		echo -e "   ${YELLOW:-}ℹ️ post SKIP — ids TC run(${ids_leaf})과 일치하는 로컬 폴더 없음${NC:-}" >&2
		if [[ ${#dirs[@]} -ge 2 ]]; then
			echo "" >&2
			echo -e "   ${CYAN:-}━━ 시나리오 ${scen} — TC 리포트 run (로컬) ━━${NC:-}" >&2
			_viola_batch_print_tc_dirs dirs
			echo "" >&2
		fi
		return 1
	fi

	if [[ ${#dirs[@]} -ge 2 ]]; then
		echo "" >&2
		echo -e "   ${CYAN:-}━━ 시나리오 ${scen} — TC 리포트 run 선택 ━━${NC:-}" >&2
		_viola_batch_print_tc_dirs dirs "$ids_leaf"
		echo "" >&2
	fi
	echo -e "   ${GREEN:-}→ TC run 자동 선택: ${ids_leaf}${NC:-}" >&2
	printf -v "$out_var" '%s' "$ids_leaf"
	return 0
}

# --- 시나리오 실행 ---

# create 대화형을 배치 사전 확인으로 대체
viola_batch_patch_create_interactive() {
	local scen="$1"
	[[ "$scen" == "9" && "${VIOLA_BATCH_S9_PREFLIGHT_DONE:-}" == "1" ]] \
		|| [[ "$scen" == "10" && "${VIOLA_BATCH_S10_PREFLIGHT_DONE:-}" == "1" ]] \
		|| [[ "$scen" == "11" && "${VIOLA_BATCH_S11_PREFLIGHT_DONE:-}" == "1" ]] \
		|| return 0

	case "$scen" in
		9)
			scenario_9_confirm_helm_prereq() {
				[[ "${VIOLA_BATCH_S9_HELM_OK:-}" == "1" ]] || return 1
				echo -e "  ${GREEN:-}✓ Helm · Harbor 사전 확인 완료 (배치 사전 확인)${NC:-}"
			}
			scen9_select_storageclass() {
				unset STORAGE_CLASS_NAME S9_USE_STATIC_PVC
				[[ "${VIOLA_BATCH_S9_SC_MODE:-}" == "2" ]] && return 0
				if [[ "${VIOLA_BATCH_S9_SC_MODE:-}" == "1" && -n "${VIOLA_BATCH_S9_SC_NAME:-}" ]]; then
					export STORAGE_CLASS_NAME="${VIOLA_BATCH_S9_SC_NAME}"
					echo "  ✓ StorageClass: ${STORAGE_CLASS_NAME} (배치 사전 확인)"
					return 0
				fi
				return 1
			}
			viola_batch_read_queue_clear
			viola_batch_read_queue_push "y"
			viola_batch_read_wrapper_enable
			;;
		10)
			scenario_10_confirm_gpu_cluster_prereq() {
				[[ "${VIOLA_BATCH_S10_GPU_CLUSTER_OK:-}" == "1" ]] || return 1
				echo -e "  ${GREEN:-}✓ GPU 클러스터 사전 확인 완료 (배치 사전 확인)${NC:-}"
			}
			;;
		11)
			scenario_11_confirm_prereq() {
				[[ "${VIOLA_BATCH_S11_PREREQ_OK:-}" == "1" ]] || return 1
				echo -e "  ${GREEN:-} ✓ 사전 확인 완료 (배치 사전 확인)${NC:-}"
			}
			scen11_confirm_image() {
				[[ "${VIOLA_BATCH_S11_IMAGE_PREFLIGHT_DONE:-}" == "1" ]] || return 1
				export IMAGE_REGISTRY="${VIOLA_BATCH_S11_IMAGE_REGISTRY:-${IMAGE_A%%/*}}"
				export IMAGE_REPOSITORY="${VIOLA_BATCH_S11_IMAGE_REPOSITORY:-library/mariadb}"
				export IMAGE_TAG_INITIAL="${VIOLA_BATCH_S11_IMAGE_TAG_INITIAL:-11.8.2-debian-12-r5}"
				export IMAGE_TAG_UPGRADE="${VIOLA_BATCH_S11_IMAGE_TAG_UPGRADE:-11.8.3-debian-12-r0}"
				echo -e "    ✓ ${IMAGE_REGISTRY}/${IMAGE_REPOSITORY}:${IMAGE_TAG_INITIAL} → ${IMAGE_TAG_UPGRADE} (배치 사전 확인)"
			}
			scen11_select_storageclass() {
				unset STORAGE_CLASS_NAME
				[[ -n "${VIOLA_BATCH_S11_SC_NAME:-}" ]] || return 1
				export STORAGE_CLASS_NAME="${VIOLA_BATCH_S11_SC_NAME}"
				echo "  ✓ StorageClass: ${STORAGE_CLASS_NAME} (배치 사전 확인)"
			}
			;;
	esac
}

# 시나리오 create|delete 실행
viola_batch_invoke_scenario() {
	local scenario_number="$1" mode="$2"
	local pair script_name func_name script_path _read_was_active=0 _rc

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

	[[ "${VIOLA_BATCH_READ_WRAPPER_ACTIVE:-}" == "1" ]] && _read_was_active=1
	# shellcheck disable=SC1090
	source "$script_path" || return 1
	[[ "$mode" == "create" ]] && viola_batch_patch_create_interactive "$scenario_number"

	if [[ "$scenario_number" == "10" && "${VIOLA_BATCH_S10_PREFLIGHT_DONE:-}" == "1" ]]; then
		viola_batch_apply_s10_ctx
	else
		viola_batch_restore_base_ctx
	fi

	export VIOLA_BATCH_MODE=1
	"$func_name"
	_rc=$?
	unset VIOLA_BATCH_MODE

	[[ "$scenario_number" == "10" ]] && viola_batch_restore_base_ctx
	[[ "$mode" == "create" && "$_read_was_active" != "1" ]] && viola_batch_read_wrapper_disable
	return "$_rc"
}

# 시나리오 1건 create → post → delete (0=완료, 2=취소)
viola_batch_run_micro_cycle() {
	local scen="$1"
	local leaf snap _rc _post_rc _del_rc _tc_leaf _scen_ref

	_scen_ref="$(viola_batch_scenario_display_ref "$scen")"

	echo ""
	echo -e "${CYAN:-}━━ ${_scen_ref} — create ━━${NC:-}"
	echo "  $(viola_batch_scenario_label "$scen")"
	_rc=0
	viola_batch_invoke_scenario "$scen" create || _rc=$?
	[[ "$_rc" -eq 2 ]] && return 2

	leaf=""
	snap=""
	if viola_batch_snapshot_ids "$scen"; then
		snap="$(viola_batch_ids_snapshot_path "$scen")"
		leaf="$(viola_batch_tc_leaf_from_ids_snapshot "$scen" 2>/dev/null || true)"
	fi

	if [[ "$_rc" -eq 0 ]]; then
		viola_batch_manifest_append "create" "$scen" "OK" "" "$leaf" "$snap"
	else
		viola_batch_manifest_append "create" "$scen" "FAIL" "rc=${_rc} (post/delete 계속)" "$leaf" "$snap"
		echo -e "${YELLOW:-}⚠️ ${_scen_ref} create 일부 API 실패(rc=${_rc}) — post·delete 는 계속 수행합니다.${NC:-}"
	fi

	echo ""
	echo -e "${CYAN:-}━━ ${_scen_ref} — post ━━${NC:-}"
	_post_rc=0
	_tc_leaf=""
	if viola_batch_has_post "$scen"; then
		if viola_batch_select_tc_leaf_for_post "$scen" _tc_leaf; then
			if viola_batch_run_post "$scen" "$_tc_leaf"; then
				viola_batch_manifest_append "post" "$scen" "OK" "" "$_tc_leaf" ""
			else
				_post_rc=1
				viola_batch_manifest_append "post" "$scen" "FAIL" "pipeline_step_post_script" "$_tc_leaf" ""
			fi
		else
			viola_batch_manifest_append "post" "$scen" "SKIP" "tc_leaf 자동 선택 불가" "" ""
		fi
	else
		viola_batch_manifest_append "post" "$scen" "SKIP" "post 없음" "" ""
	fi

	echo ""
	echo -e "${CYAN:-}━━ ${_scen_ref} — delete ━━${NC:-}"
	viola_batch_restore_ids "$scen" 2>/dev/null || true
	_del_rc=0
	viola_batch_invoke_scenario "$scen" delete || _del_rc=$?
	[[ "$_del_rc" -eq 2 ]] && return 2
	if [[ "$_del_rc" -eq 0 ]]; then
		viola_batch_manifest_append "delete" "$scen" "OK" "" "" ""
	else
		viola_batch_manifest_append "delete" "$scen" "FAIL" "scenario_${scen}_delete" "" ""
	fi

	[[ "$_post_rc" -ne 0 ]] && echo -e "${YELLOW:-}⚠️ ${_scen_ref} post 실패 — delete 는 수행함${NC:-}"
	[[ "$_rc" -ne 0 ]] && echo -e "${YELLOW:-}⚠️ ${_scen_ref} create API 실패 있음 — post·delete 단계는 완료했습니다.${NC:-}"
	return 0
}

# Biz post 실행
viola_batch_run_post() {
	local scen="$1" tc_leaf="$2"
	local root="${PROJECT_ROOT:-$VL_BATCH_PROJECT_ROOT}" post_f _rc

	viola_batch_ensure_pipeline || return 1
	if ! declare -f get_scenario_post_script >/dev/null 2>&1; then
		echo -e "${RED:-}❌ pipeline 미로드 — get_scenario_post_script 없음${NC:-}" >&2
		return 1
	fi
	if ! declare -f pipeline_step_post_script >/dev/null 2>&1; then
		echo -e "${RED:-}❌ pipeline_step_post_script 없음${NC:-}" >&2
		return 1
	fi

	post_f="$(get_scenario_post_script "$scen")"
	[[ -n "$post_f" ]] || return 0
	[[ -n "${NAMESPACE:-}" ]] || {
		echo -e "${RED:-}❌ NAMESPACE 비어 있음${NC:-}" >&2
		return 1
	}

	viola_batch_restore_ids "$scen" 2>/dev/null || true
	[[ -n "${TC_REPORT_ENVIRONMENT:-}" ]] || export TC_REPORT_ENVIRONMENT="${VIOLA_TC_REPORT_ENVIRONMENT:-내부망}"
	export TC_REPORT_POST_ENV_FROM_CLI=1
	export PIPELINE_TC_REPORT_SYNC_LEAF="$tc_leaf"
	pipeline_step_post_script "$root" "$post_f" "$NAMESPACE" "$tc_leaf"
	_rc=$?
	unset PIPELINE_TC_REPORT_SYNC_LEAF
	return "$_rc"
}

# 일괄 실행 요약 출력
viola_batch_print_summary() {
	local manifest phase scen status reason _scope_label="" ok=0 fail=0 skip=0
	manifest="$(viola_batch_manifest_path)"
	[[ -f "$manifest" ]] || return 0

	echo ""
	ui_divider thick 2>/dev/null || echo "======================================================================"
	echo "📋 일괄 실행 요약 (manifest: config/ids/batch/manifest.tsv)"
	while IFS=$'\t' read -r _k _v; do
		[[ "$_k" == "batch_scope_label" ]] && _scope_label="$_v"
	done <"$manifest"
	[[ -n "$_scope_label" ]] && echo "   범위: ${_scope_label}"
	ui_divider thin 2>/dev/null || true
	echo ""

	while IFS=$'\t' read -r phase scen status reason _rest; do
		[[ "$phase" == "phase" || "$phase" == "batch_run_id" || "$phase" == "batch_scope" || "$phase" == "batch_scope_label" ]] && continue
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
