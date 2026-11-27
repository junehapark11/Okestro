#!/bin/bash
# Viola 일괄 실행 공통 — create→post→(S1 쿼터/S6 Istio 정리)→delete · manifest · ids · pipeline

__VL_BATCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VL_BATCH_PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${__VL_BATCH_DIR}/../../.." && pwd)}"

# shellcheck disable=SC1091
source "${__VL_BATCH_DIR}/viola_batch_menu.sh"
if [[ -f "${VL_BATCH_PROJECT_ROOT}/scripts/common/resource_ids.sh" ]]; then
	# shellcheck disable=SC1091
	source "${VL_BATCH_PROJECT_ROOT}/scripts/common/resource_ids.sh"
fi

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
	printf '%s\n' "${VL_CONFIG_DIR:-${VL_BATCH_PROJECT_ROOT}/config}/ids/batch"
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

# TC 리포트 망 1회 입력 (create 망 있으면 재사용, 없을 때만 프롬프트)
viola_batch_prompt_tc_environment_once() {
	[[ -n "${VIOLA_BATCH_TC_ENV_DONE:-}" ]] && return 0
	if [[ -n "${VIOLA_TC_REPORT_ENVIRONMENT:-}" ]]; then
		if declare -F tc_report_apply_environment >/dev/null 2>&1; then
			tc_report_apply_environment "$VIOLA_TC_REPORT_ENVIRONMENT"
		else
			export TC_REPORT_ENVIRONMENT="$VIOLA_TC_REPORT_ENVIRONMENT"
		fi
		export TC_REPORT_SKIP_ENV_PROMPT=1
		export VIOLA_BATCH_TC_ENV_DONE=1
		echo -e "${CYAN:-}   (create TC 리포트 망 재사용: ${TC_REPORT_ENVIRONMENT})${NC:-}"
		echo ""
		return 0
	fi
	if ! declare -f tc_report_prompt_environment >/dev/null 2>&1; then
		local _repo
		_repo="$(cd "${VL_BATCH_PROJECT_ROOT}/../.." 2>/dev/null && pwd)"
		[[ -f "${_repo}/report/tc_report.sh" ]] && source "${_repo}/report/tc_report.sh"
	fi
	if ! declare -f tc_report_prompt_environment >/dev/null 2>&1; then
		echo -e "${YELLOW:-}⚠️ tc_report_prompt_environment 없음 — TC_REPORT_ENVIRONMENT=내부망${NC:-}"
		export TC_REPORT_ENVIRONMENT="${TC_REPORT_ENVIRONMENT:-내부망}"
	else
		export TC_REPORT_ENVIRONMENT_DEFAULT="내부망"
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
	viola_batch_result_reset
}

# --- 시나리오별 결과 취합 (최종 요약 화면용) ---
# 단계(create / post / delete)별로 시나리오 집계와 실패 항목을 따로 보관한다.
#   create : create API TC
#   post   : K8S 클러스터 내 검증 (post_result CSV 기준, 읽지 못하면 실행 결과 1건)
#   delete : delete API TC + post 후 생성 리소스 정리(cleanup) 1건
# 키 형식: "<phase>|<scenario>"

declare -gA VL_BR_TOTAL=() VL_BR_PASS=() VL_BR_FAIL=() VL_BR_SKIP=() VL_BR_FAILED=() VL_BR_RAN=()
VL_BR_START_EPOCH=""
VL_BR_STARTED_AT=""
VL_BR_CUR_SCEN=""
VL_BR_CUR_PHASE=""
VL_BR_PHASE_RECORDED=0

# 취합 초기화
viola_batch_result_reset() {
	VL_BR_TOTAL=()
	VL_BR_PASS=()
	VL_BR_FAIL=()
	VL_BR_SKIP=()
	VL_BR_FAILED=()
	VL_BR_RAN=()
	VL_BR_CUR_SCEN=""
	VL_BR_CUR_PHASE=""
	VL_BR_PHASE_RECORDED=0
	VL_BR_START_EPOCH="$(date +%s)"
	VL_BR_STARTED_AT="$(date '+%Y-%m-%d %H:%M:%S')"
}

# 실행 시작 시각 기록 (사전 확인·입력 대기 시간 제외)
viola_batch_result_mark_start() {
	VL_BR_START_EPOCH="$(date +%s)"
	VL_BR_STARTED_AT="$(date '+%Y-%m-%d %H:%M:%S')"
}

# 시나리오 집계 누적 ($1=phase $2=scen $3=total $4=pass $5=fail $6=skip)
viola_batch_result_add() {
	local ph="$1" s="$2" t="${3:-0}" p="${4:-0}" f="${5:-0}" k="${6:-0}"
	local key="${ph}|${s}"
	[[ "$t" =~ ^[0-9]+$ ]] || t=0
	[[ "$p" =~ ^[0-9]+$ ]] || p=0
	[[ "$f" =~ ^[0-9]+$ ]] || f=0
	[[ "$k" =~ ^[0-9]+$ ]] || k=0
	VL_BR_TOTAL["$key"]=$(( ${VL_BR_TOTAL["$key"]:-0} + t ))
	VL_BR_PASS["$key"]=$(( ${VL_BR_PASS["$key"]:-0} + p ))
	VL_BR_FAIL["$key"]=$(( ${VL_BR_FAIL["$key"]:-0} + f ))
	VL_BR_SKIP["$key"]=$(( ${VL_BR_SKIP["$key"]:-0} + k ))
	VL_BR_RAN["$key"]=1
}

# 실패 항목 추가 ($1=phase $2=scen $3=표시 문자열)
viola_batch_result_add_failed() {
	local ph="$1" s="$2" text="$3" sep=$'\x1e'
	local key="${ph}|${s}"
	[[ -n "$text" ]] || return 0
	if [[ -n "${VL_BR_FAILED["$key"]:-}" ]]; then
		VL_BR_FAILED["$key"]+="${sep}${text}"
	else
		VL_BR_FAILED["$key"]="$text"
	fi
}

# print_scenario_result 훅 — 일괄 실행 중 create/delete 시나리오 결과 취합
# ($1=total $2=pass $3=fail $4=skip). failed_steps 등은 호출 시점 전역 사용.
viola_batch_result_record_from_scenario() {
	[[ "${VIOLA_BATCH_CREATE:-}" == "1" && -n "${VL_BR_CUR_SCEN:-}" ]] || return 0
	local scen="$VL_BR_CUR_SCEN" phase="${VL_BR_CUR_PHASE:-create}"
	local total="${1:-0}" pass="${2:-0}" fail="${3:-0}" skip="${4:-0}"
	local i step http shown=0

	VL_BR_PHASE_RECORDED=1
	viola_batch_result_add "$phase" "$scen" "$total" "$pass" "$fail" "$skip"

	if declare -p failed_steps >/dev/null 2>&1; then
		for i in "${!failed_steps[@]}"; do
			step="${failed_steps[$i]}"
			http="${failed_http_codes[$i]:-}"
			[[ "$http" == "SKIP" ]] && continue
			if [[ "${VL_LOG_ENABLED:-}" == "1" ]] \
				&& declare -f _vl_log_should_skip_failed_summary_step >/dev/null 2>&1; then
				_vl_log_should_skip_failed_summary_step "$step" && continue
			fi
			viola_batch_result_add_failed "$phase" "$scen" "$step"
			shown=$((shown + 1))
		done
	fi
	if [[ "$fail" =~ ^[0-9]+$ && "$fail" -gt 0 && "$shown" -eq 0 ]]; then
		viola_batch_result_add_failed "$phase" "$scen" "${phase} 실패 ${fail}건 (상세는 ${phase} 로그 참조)"
	fi
	return 0
}

# --- post 결과 (post_result CSV) ---

# post_result CSV 경로 (Biz → Deploy 동기화 후 로컬 TC 리포트)
_viola_batch_post_csv_path() {
	local leaf="$1" repo_root base dir stamp f
	[[ -n "$leaf" ]] || return 1
	repo_root="$(cd "${VL_BATCH_PROJECT_ROOT}/../.." 2>/dev/null && pwd)" || return 1
	base="${TC_REPORT_RESULTS_ROOT:-$repo_root/report}/runs/viola"
	dir="${base}/${leaf}"
	stamp="${leaf##*/}"
	f="${dir}/post_result_${stamp}.csv"
	if [[ ! -f "$f" ]]; then
		f=""
		for f in "${dir}"/post_result_*.csv; do
			[[ -f "$f" ]] && break
			f=""
		done
	fi
	[[ -n "$f" && -f "$f" ]] || return 1
	printf '%s\n' "$f"
}

# post_result CSV 파싱 → _VL_PR_T/_P/_F/_S, _VL_PR_FAILED[] 설정 (0=1건 이상 파싱)
# CSV 컬럼: NO,product,tc_id,automation_id,tc_name,environment,result,Note
_VL_PR_T=0 _VL_PR_P=0 _VL_PR_F=0 _VL_PR_S=0
_VL_PR_FAILED=()
viola_batch_post_csv_parse() {
	local leaf="$1" f line at name res note text
	local re='^[0-9]+,"[^"]*","[^"]*","([^"]*)","(.*)","[^"]*","(PASS|FAIL|SKIP)","(.*)"$'

	_VL_PR_T=0 _VL_PR_P=0 _VL_PR_F=0 _VL_PR_S=0
	_VL_PR_FAILED=()
	f="$(_viola_batch_post_csv_path "$leaf")" || return 1

	while IFS= read -r line || [[ -n "$line" ]]; do
		line="${line%$'\r'}"
		[[ "$line" =~ $re ]] || continue
		at="${BASH_REMATCH[1]}"
		name="${BASH_REMATCH[2]}"
		res="${BASH_REMATCH[3]}"
		note="${BASH_REMATCH[4]//\"\"/\"}"
		_VL_PR_T=$((_VL_PR_T + 1))
		case "$res" in
			PASS) _VL_PR_P=$((_VL_PR_P + 1)) ;;
			SKIP) _VL_PR_S=$((_VL_PR_S + 1)) ;;
			FAIL)
				_VL_PR_F=$((_VL_PR_F + 1))
				text="[${at}] ${name}"
				[[ -n "$note" ]] && text+=" — ${note}"
				_VL_PR_FAILED+=("$text")
				;;
		esac
	done <"$f"

	((_VL_PR_T > 0))
}

# manifest 기록(post/cleanup)을 시나리오 집계에 반영
viola_batch_result_on_manifest() {
	local phase="$1" scen="$2" status="$3" reason="${4:-}" leaf="${5:-}" item
	case "$phase" in
		post)
			case "$status" in
				OK)
					if viola_batch_post_csv_parse "$leaf"; then
						viola_batch_result_add post "$scen" "$_VL_PR_T" "$_VL_PR_P" "$_VL_PR_F" "$_VL_PR_S"
					else
						viola_batch_result_add post "$scen" 1 1 0 0
					fi
					;;
				FAIL)
					if viola_batch_post_csv_parse "$leaf"; then
						viola_batch_result_add post "$scen" "$_VL_PR_T" "$_VL_PR_P" "$_VL_PR_F" "$_VL_PR_S"
						for item in "${_VL_PR_FAILED[@]}"; do
							viola_batch_result_add_failed post "$scen" "$item"
						done
						# 스크립트는 실패했는데 CSV에 FAIL 행이 없으면 실행 자체 실패로 1건 추가
						if ((_VL_PR_F == 0)); then
							viola_batch_result_add post "$scen" 1 0 1 0
							viola_batch_result_add_failed post "$scen" "K8S 클러스터 내 검증 스크립트 실행 실패 (상세는 post 로그 참조)"
						fi
					else
						viola_batch_result_add post "$scen" 1 0 1 0
						viola_batch_result_add_failed post "$scen" "K8S 클러스터 내 검증 실패 (상세는 post 로그 참조)"
					fi
					;;
				SKIP)
					# 검증 스크립트가 없는 시나리오는 집계 제외
					[[ "$reason" == "post 없음" ]] && return 0
					viola_batch_result_add post "$scen" 1 0 0 1
					;;
			esac
			;;
		cleanup)
			case "$status" in
				OK) viola_batch_result_add delete "$scen" 1 1 0 0 ;;
				FAIL)
					viola_batch_result_add delete "$scen" 1 0 1 0
					viola_batch_result_add_failed delete "$scen" "(cleanup) 생성 리소스 정리 실패"
					;;
			esac
			;;
	esac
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
	viola_batch_result_on_manifest "$phase" "$scen" "$status" "$reason" "$leaf"
}

# 시나리오 ID 파일 → 배치 스냅샷 (일괄 실행 [20]에서 init 한 뒤에만)
viola_batch_snapshot_ids() {
	local scen="$1" snap src run_dir
	[[ "${VIOLA_BATCH_CREATE:-}" == "1" ]] || return 1
	run_dir="$(viola_batch_run_dir)"
	[[ -d "$run_dir" ]] || return 1
	snap="$(viola_batch_ids_snapshot_path "$scen")"
	if declare -f viola_ids_file >/dev/null 2>&1; then
		src="$(viola_ids_file "$scen")"
	else
		src="${VL_CONFIG_DIR:-${VL_BATCH_PROJECT_ROOT}/config}/ids/ids.env"
	fi
	[[ -f "$src" ]] || return 1
	cp "$src" "$snap"
}

# 스냅샷 → 시나리오 ID 파일 복원 (일괄 실행만)
viola_batch_restore_ids() {
	local scen="$1" snap dest
	[[ "${VIOLA_BATCH_CREATE:-}" == "1" ]] || return 1
	snap="$(viola_batch_ids_snapshot_path "$scen")"
	[[ -f "$snap" ]] || return 1
	if declare -f viola_ids_file >/dev/null 2>&1; then
		dest="$(viola_ids_file "$scen")"
	else
		dest="${VL_CONFIG_DIR:-${VL_BATCH_PROJECT_ROOT}/config}/ids/ids.env"
	fi
	mkdir -p "$(dirname "$dest")"
	cp "$snap" "$dest"
	declare -f viola_ids_use_scenario >/dev/null 2>&1 && viola_ids_use_scenario "$scen"
}

# --- TC leaf ---

# TC_REPORT_RUN_DIR → scenario_N/run_id leaf
viola_batch_tc_leaf_from_run_dir() {
	local rd="$1"
	[[ -n "$rd" ]] || return 1
	local repo_root scen_key run_id parent base
	repo_root="$(cd "${VL_BATCH_PROJECT_ROOT}/../.." && pwd)" || return 1
	base="${TC_REPORT_RESULTS_ROOT:-$repo_root/report}/runs/viola"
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

# ids 파일의 TC_REPORT_RUN_DIR → leaf
_viola_batch_tc_leaf_from_ids_file() {
	local file="$1" rd
	[[ -f "$file" ]] || return 1
	rd="$(
		grep -E '^export TC_REPORT_RUN_DIR=' "$file" 2>/dev/null | tail -1 \
			| sed -E 's/^export TC_REPORT_RUN_DIR="?([^"]*)"?/\1/'
	)"
	viola_batch_tc_leaf_from_run_dir "$rd"
}

# 스냅샷 → 시나리오 ID 파일 → 현재 환경 순으로 TC leaf 추출
viola_batch_tc_leaf_from_ids_snapshot() {
	local scen="$1" snap src
	# 이전 일괄 실행 leftover 스냅샷이 개별 post 의 sN_id.env 를 덮지 않게
	if [[ "${VIOLA_BATCH_CREATE:-}" == "1" ]]; then
		snap="$(viola_batch_ids_snapshot_path "$scen")"
		if _viola_batch_tc_leaf_from_ids_file "$snap"; then
			return 0
		fi
	fi
	if declare -f viola_ids_file >/dev/null 2>&1; then
		src="$(viola_ids_file "$scen")"
		if _viola_batch_tc_leaf_from_ids_file "$src"; then
			return 0
		fi
	fi
	if [[ -n "${TC_REPORT_RUN_DIR:-}" ]]; then
		viola_batch_tc_leaf_from_run_dir "$TC_REPORT_RUN_DIR"
		return $?
	fi
	return 1
}

# TC run 목록 출력
_viola_batch_ui_section() {
	local title="$1"
	if ! declare -f ui_divider >/dev/null 2>&1; then
		local _lib="${LIB_ROOT:-}"
		if [[ -z "$_lib" || ! -f "${_lib}/ui.sh" ]]; then
			_lib="$(cd "${VL_BATCH_PROJECT_ROOT}/../../.." 2>/dev/null && pwd)/lib"
		fi
		# shellcheck disable=SC1091
		[[ -f "${_lib}/ui.sh" ]] && source "${_lib}/ui.sh"
	fi
	if declare -f ui_divider >/dev/null 2>&1; then
		ui_divider light section
	fi
	echo ""
	echo -e "${CYAN:-}🔹 ${title}${NC:-}"
	echo ""
}

_viola_batch_print_tc_dirs() {
	local -n _dirs="$1"
	local ids_leaf="${2:-}" i mark
	for ((i = 0; i < ${#_dirs[@]}; i++)); do
		mark=""
		[[ -n "$ids_leaf" && "${_dirs[$i]}" == "$ids_leaf" ]] && mark=" (현재 실행)"
		echo "   [$((i + 1))] ${_dirs[$i]}${mark}"
	done
}

# post용 TC leaf 자동 선택 ($2=out_var)
viola_batch_select_tc_leaf_for_post() {
	local scen="$1" out_var="${2:-_VIOLA_BATCH_SELECTED_TC_LEAF}"
	local scen_key repo_root base ids_leaf matched=0 leaf
	local -a dirs=()

	scen_key="$(viola_batch_scenario_key "$scen")"
	repo_root="$(cd "${VL_BATCH_PROJECT_ROOT}/../.." && pwd)" || return 1
	base="${TC_REPORT_RESULTS_ROOT:-$repo_root/report}/runs/viola"

	ids_leaf="$(viola_batch_tc_leaf_from_ids_snapshot "$scen" 2>/dev/null || true)"
	if [[ -z "$ids_leaf" ]]; then
		local _ids_hint="s${scen}_id.env"
		declare -f viola_ids_basename >/dev/null 2>&1 && _ids_hint="$(viola_ids_basename "$scen")"
		echo -e "   ${YELLOW:-}ℹ️ post SKIP — TC_REPORT_RUN_DIR 없음 (${_ids_hint} / 스냅샷 / 환경변수)${NC:-}" >&2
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
		echo -e "   ${YELLOW:-}ℹ️ post SKIP — TC run 폴더 없음 (report/runs/viola/${scen_key}, ids: ${ids_leaf})${NC:-}" >&2
		return 1
	fi

	for leaf in "${dirs[@]}"; do
		[[ "$leaf" == "$ids_leaf" ]] && matched=1 && break
	done
	if [[ "$matched" -ne 1 ]]; then
		echo -e "   ${YELLOW:-}ℹ️ post SKIP — ids TC run(${ids_leaf})과 일치하는 로컬 폴더 없음${NC:-}" >&2
		if [[ ${#dirs[@]} -ge 1 ]]; then
			_viola_batch_ui_section "시나리오 #${scen} TC 리포트 선택"
			_viola_batch_print_tc_dirs dirs
			echo ""
		fi
		return 1
	fi

	_viola_batch_ui_section "시나리오 #${scen} TC 리포트 선택"
	_viola_batch_print_tc_dirs dirs "$ids_leaf"
	echo ""
	echo -e "${GREEN:-}✅ TC 리포트 자동 선택: ${ids_leaf}${NC:-}"
	echo ""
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
				echo -e "  ${GREEN:-}✅ 사전 확인 완료 (배치 사전 확인)${NC:-}"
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
	declare -f viola_ids_use_scenario >/dev/null 2>&1 && viola_ids_use_scenario "$scenario_number"
	VL_BR_CUR_SCEN="$scenario_number"
	VL_BR_CUR_PHASE="$mode"
	"$func_name"
	_rc=$?
	VL_BR_CUR_SCEN=""
	VL_BR_CUR_PHASE=""
	unset VIOLA_BATCH_MODE

	[[ "$scenario_number" == "10" ]] && viola_batch_restore_base_ctx
	[[ "$mode" == "create" && "$_read_was_active" != "1" ]] && viola_batch_read_wrapper_disable
	return "$_rc"
}

# --- create+post 직후 부작용 정리 (S1 ResourceQuota / S6 Istio) ---

# post 정리용 시나리오 공통·로깅 로드
viola_post_cleanup_ensure_logging() {
	local root="${VL_BATCH_PROJECT_ROOT:-${PROJECT_ROOT:-}}"
	[[ -n "$root" ]] || return 1
	if ! declare -f call_api_delete_with_parsing >/dev/null 2>&1; then
		# shellcheck disable=SC1091
		[[ -f "${root}/scripts/common/scenario_common.sh" ]] \
			&& source "${root}/scripts/common/scenario_common.sh" || return 1
	fi
	if ! declare -f vl_log_phase_header >/dev/null 2>&1; then
		# shellcheck disable=SC1091
		[[ -f "${root}/scripts/common/logging/vl_log.sh" ]] \
			&& source "${root}/scripts/common/logging/vl_log.sh" || return 1
	fi
	declare -f call_api_delete_with_parsing >/dev/null 2>&1 \
		&& declare -f vl_log_phase_header >/dev/null 2>&1
}

# S6 Istio disable 헬퍼 로드 (함수만 재사용)
viola_post_cleanup_ensure_helpers() {
	local root="${VL_BATCH_PROJECT_ROOT:-${PROJECT_ROOT:-}}"
	[[ -n "$root" ]] || return 1
	if ! declare -f disable_namespace_istio_injection >/dev/null 2>&1; then
		# shellcheck disable=SC1091
		source "${root}/scripts/scenarios/delete/scenario_6_delete.sh" || return 1
	fi
}

# 삭제 성공한 키만 sx_id.env 에서 제거
_viola_post_cleanup_drop_id() {
	local key="$1"
	if declare -f remove_resource_id >/dev/null 2>&1; then
		remove_resource_id "$key"
		echo -e "   ${GREEN:-}✓ $(viola_ids_basename "${VIOLA_IDS_SCENARIO:-}") 에서 ${key} 제거${NC:-}"
	fi
}

# S1: ResourceQuota만 정리 (스케줄 백업은 delete 스크립트에서 삭제)
viola_post_cleanup_s1() {
	local _rc=0 _deleted_ok=0
	local int_id="INT-VLA-009" at_id="AT-VLA-S01-044"
	local title="리소스 쿼터 삭제 (DELETE)"
	local step_name="[${at_id}] ${title}"
	local api_endpoint
	local _omit="${VL_LOG_OMIT_API_STEP_FAIL:-}"

	viola_post_cleanup_ensure_logging || return 1

	declare -f viola_ids_use_scenario >/dev/null 2>&1 && viola_ids_use_scenario 1
	if ! load_resource_ids 1; then
		echo -e "   ${YELLOW:-}⚠️ S1 ID 파일 없음 — 생성 리소스 정리 건너뜀${NC:-}"
		return 0
	fi

	export VL_LOG_OMIT_API_STEP_FAIL=1

	vl_log_phase_header "1. (${int_id}) ${title}"
	echo ""

	if [[ -z "${RESOURCEQUOTA_NAME:-}" ]]; then
		echo "  📄 확인 결과"
		declare -f viola_api_kv_line >/dev/null 2>&1 \
			&& viola_api_kv_line "message" "ids.env에 ResourceQuota 이름이 없어 삭제를 건너뜁니다."
		echo ""
		vl_log_delete_tc_line SKIP "$int_id" "$at_id" "$title"
	else
		vl_log_step_open "$step_name"
		export VL_LOG_STEP_OPEN_DONE=1
		declare -f start_step_timer >/dev/null 2>&1 && start_step_timer "$step_name"

		api_endpoint=$(get_delete_endpoint "ResourceQuota" "$RESOURCEQUOTA_NAME") || true
		if [[ -z "$api_endpoint" ]]; then
			_rc=1
		elif call_api_delete_with_parsing "$api_endpoint" "$step_name" "$RESOURCEQUOTA_NAME"; then
			_deleted_ok=1
		elif [[ "${LAST_FAILURE_MESSAGE:-}" == *"Resource not found"* \
			|| "${LAST_FAILURE_MESSAGE:-}" == *"not found"* ]]; then
			echo "  ℹ️ 이미 삭제된 ResourceQuota입니다."
			_deleted_ok=1
		else
			_rc=1
		fi

		if [[ "$_deleted_ok" -eq 1 ]]; then
			echo ""
			_viola_post_cleanup_drop_id "RESOURCEQUOTA_NAME"
			echo ""
			vl_log_delete_tc_line PASS "$int_id" "$at_id" "$title"
		else
			vl_log_delete_tc_line FAIL "$int_id" "$at_id" "$title"
		fi
	fi

	if [[ -n "$_omit" ]]; then
		export VL_LOG_OMIT_API_STEP_FAIL="$_omit"
	else
		unset VL_LOG_OMIT_API_STEP_FAIL
	fi
	return "$_rc"
}

# S6: Namespace Istio injection 비활성화 (ids 키 없음)
viola_post_cleanup_s6() {
	declare -f viola_ids_use_scenario >/dev/null 2>&1 && viola_ids_use_scenario 6
	load_resource_ids 6 >/dev/null 2>&1 || true
	viola_post_cleanup_ensure_helpers || return 1
	if disable_namespace_istio_injection "Istio Injection 비활성화 (post 후 정리)"; then
		echo -e "   ${GREEN:-}✓ Namespace Istio injection disabled${NC:-}"
		return 0
	fi
	echo -e "   ${YELLOW:-}⚠️ Istio 비활성화 실패${NC:-}"
	return 1
}

# create+post 직후 훅 (create/post 성패와 무관, S1·S6만)
viola_post_cleanup_after_create() {
	local scen="$1" _hook_rc=0
	local _saved_disable _saved_raw _saved_run _saved_final _saved_api _saved_post
	case "$scen" in
		1 | 6) ;;
		*) return 0 ;;
	esac

	echo ""
	echo -e "${CYAN:-}━━ 시나리오 #${scen} — 생성 리소스 정리 ━━${NC:-}"

	_saved_disable="${TC_REPORT_DISABLE:-}"
	_saved_raw="${TC_REPORT_RAW_TSV:-}"
	_saved_run="${TC_REPORT_RUN_DIR:-}"
	_saved_final="${TC_REPORT_FINAL_CSV:-}"
	_saved_api="${TC_REPORT_API_CSV:-}"
	_saved_post="${TC_REPORT_POST_CSV:-}"
	export TC_REPORT_DISABLE=1
	unset TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV

	case "$scen" in
		1) viola_post_cleanup_s1 || _hook_rc=$? ;;
		6) viola_post_cleanup_s6 || _hook_rc=$? ;;
	esac

	if [[ -n "$_saved_disable" ]]; then
		export TC_REPORT_DISABLE="$_saved_disable"
	else
		unset TC_REPORT_DISABLE
	fi
	[[ -n "$_saved_raw" ]] && export TC_REPORT_RAW_TSV="$_saved_raw"
	[[ -n "$_saved_run" ]] && export TC_REPORT_RUN_DIR="$_saved_run"
	[[ -n "$_saved_final" ]] && export TC_REPORT_FINAL_CSV="$_saved_final"
	[[ -n "$_saved_api" ]] && export TC_REPORT_API_CSV="$_saved_api"
	[[ -n "$_saved_post" ]] && export TC_REPORT_POST_CSV="$_saved_post"

	if [[ "$_hook_rc" -eq 0 ]]; then
		echo ""
		echo -e "${GREEN:-}✅ 시나리오 #${scen} 생성 리소스 정리 완료${NC:-}"
		[[ -f "$(viola_batch_manifest_path)" ]] && viola_batch_manifest_append "cleanup" "$scen" "OK" "" "" ""
	else
		echo ""
		echo -e "${YELLOW:-}⚠️ 시나리오 #${scen} 생성 리소스 정리 일부 실패${NC:-}"
		[[ -f "$(viola_batch_manifest_path)" ]] && viola_batch_manifest_append "cleanup" "$scen" "FAIL" "post_cleanup" "" ""
	fi
	return 0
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
	VL_BR_PHASE_RECORDED=0
	viola_batch_invoke_scenario "$scen" create || _rc=$?
	[[ "$_rc" -eq 2 ]] && return 2
	# 결과 요약(print_scenario_result)에 도달하지 못한 create 실패도 집계
	if [[ "$_rc" -ne 0 && "${VL_BR_PHASE_RECORDED:-0}" -eq 0 ]]; then
		viola_batch_result_add create "$scen" 1 0 1 0
		viola_batch_result_add_failed create "$scen" "create 실행 실패 (rc=${_rc})"
	fi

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
				# 일부 post 스크립트는 TC FAIL 이 있어도 exit 0 — post_result CSV 의 FAIL 행으로 재판정
				if viola_batch_post_csv_parse "$_tc_leaf" && ((_VL_PR_F > 0)); then
					_post_rc=1
					viola_batch_manifest_append "post" "$scen" "FAIL" "post_result FAIL ${_VL_PR_F}건" "$_tc_leaf" ""
				else
					viola_batch_manifest_append "post" "$scen" "OK" "" "$_tc_leaf" ""
				fi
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

	viola_post_cleanup_after_create "$scen"
	if viola_batch_snapshot_ids "$scen"; then
		snap="$(viola_batch_ids_snapshot_path "$scen")"
	fi

	echo ""
	echo -e "${CYAN:-}━━ ${_scen_ref} — delete ━━${NC:-}"
	viola_batch_restore_ids "$scen" 2>/dev/null || true
	_del_rc=0
	VL_BR_PHASE_RECORDED=0
	viola_batch_invoke_scenario "$scen" delete || _del_rc=$?
	[[ "$_del_rc" -eq 2 ]] && return 2
	if [[ "$_del_rc" -ne 0 && "${VL_BR_PHASE_RECORDED:-0}" -eq 0 ]]; then
		viola_batch_result_add delete "$scen" 1 0 1 0
		viola_batch_result_add_failed delete "$scen" "delete 실행 실패 (rc=${_del_rc})"
	fi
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

	[[ "${VIOLA_BATCH_CREATE:-}" == "1" ]] && viola_batch_restore_ids "$scen" 2>/dev/null || true
	declare -f viola_ids_use_scenario >/dev/null 2>&1 && viola_ids_use_scenario "$scen"
	if [[ -z "${TC_REPORT_ENVIRONMENT:-}" && -n "${VIOLA_TC_REPORT_ENVIRONMENT:-}" ]]; then
		export TC_REPORT_ENVIRONMENT="$VIOLA_TC_REPORT_ENVIRONMENT"
	fi
	unset TC_REPORT_POST_ENV_FROM_CLI
	if [[ -n "${TC_REPORT_ENVIRONMENT:-}" ]]; then
		export TC_REPORT_POST_ENV_FROM_CLI=1
	fi
	export PIPELINE_TC_REPORT_SYNC_LEAF="$tc_leaf"
	pipeline_step_post_script "$root" "$post_f" "$NAMESPACE" "$tc_leaf"
	_rc=$?
	unset PIPELINE_TC_REPORT_SYNC_LEAF
	return "$_rc"
}

# 일괄 실행 요약 출력
_viola_batch_result_scen_key() {
	case "$1" in
		abn) printf '%s' "abn" ;;
		*[!0-9]* | "") printf '%s' "$1" ;;
		*) printf 'S%02d' "$((10#$1))" ;;
	esac
}

_viola_batch_result_status_color() {
	case "$1" in
		PASS) printf '%s' "${GREEN:-}" ;;
		FAIL) printf '%s' "${RED:-}" ;;
		SKIP) printf '%s' "${YELLOW:-}" ;;
		*) printf '%s' "${NC:-}" ;;
	esac
}

# 시나리오 결과 표 한 행
_viola_batch_result_print_row() {
	local name="$1" total="$2" pass="$3" fail="$4" skip="$5" status="$6"
	local kw="$7" nw="$8" sw="$9"
	printf '   %-*s  %*s  %*s  %*s  %*s  %b%*s%b\n' \
		"$kw" "$name" \
		"$nw" "$total" "$nw" "$pass" "$nw" "$fail" "$nw" "$skip" \
		"$(_viola_batch_result_status_color "$status")" "$sw" "$status" "${NC:-}"
}

# 단계 표시 이름
_viola_batch_result_phase_title() {
	case "$1" in
		create) printf '%s' "CREATE" ;;
		post) printf '%s' "K8S 클러스터 검증" ;;
		delete) printf '%s' "DELETE" ;;
		*) printf '%s' "$1" ;;
	esac
}

# 단계별 결과 표 + 실패 항목 ($1=phase $2=번호 $3=kw $4=nw $5=sw)
_viola_batch_result_print_phase() {
	local ph="$1" idx="$2" kw="$3" nw="$4" sw="$5"
	local scen key status blob step rk
	local -i st=0 sp=0 sf=0 ss=0 ran_count=0 table_w
	local overall rule
	local -a _steps=()

	for scen in "${VL_BATCH_CREATE_ORDER[@]}"; do
		rk="${ph}|${scen}"
		[[ "${VL_BR_RAN[$rk]:-}" == "1" ]] && ran_count=$((ran_count + 1))
		st+=${VL_BR_TOTAL[$rk]:-0}
		sp+=${VL_BR_PASS[$rk]:-0}
		sf+=${VL_BR_FAIL[$rk]:-0}
		ss+=${VL_BR_SKIP[$rk]:-0}
	done
	if ((sf > 0)); then
		overall="FAIL"
	elif ((ran_count == 0)); then
		overall="SKIP"
	else
		overall="PASS"
	fi

	table_w=$((kw + nw * 4 + sw + 10))
	rule="$(ui_divider thin "$table_w" 2>/dev/null || printf '%*s' "$table_w" '' | tr ' ' '-')"

	echo ""
	echo "[${idx}] $(_viola_batch_result_phase_title "$ph")"
	_viola_batch_result_print_row "Scenario" "Total" "PASS" "FAIL" "SKIP" "Status" "$kw" "$nw" "$sw"
	printf '   %s\n' "$rule"
	for scen in "${VL_BATCH_CREATE_ORDER[@]}"; do
		rk="${ph}|${scen}"
		key="$(_viola_batch_result_scen_key "$scen")"
		if [[ "${VL_BR_RAN[$rk]:-}" != "1" ]]; then
			status="SKIP"
		elif ((${VL_BR_FAIL[$rk]:-0} > 0)); then
			status="FAIL"
		else
			status="PASS"
		fi
		_viola_batch_result_print_row "$key" \
			"${VL_BR_TOTAL[$rk]:-0}" "${VL_BR_PASS[$rk]:-0}" \
			"${VL_BR_FAIL[$rk]:-0}" "${VL_BR_SKIP[$rk]:-0}" \
			"$status" "$kw" "$nw" "$sw"
	done
	printf '   %s\n' "$rule"
	_viola_batch_result_print_row "TOTAL" "$st" "$sp" "$sf" "$ss" "$overall" "$kw" "$nw" "$sw"

	local any_fail=0
	for scen in "${VL_BATCH_CREATE_ORDER[@]}"; do
		blob="${VL_BR_FAILED["${ph}|${scen}"]:-}"
		[[ -n "$blob" ]] || continue
		if ((any_fail == 0)); then
			echo ""
			echo "❌ 실패 항목"
			any_fail=1
		fi
		key="$(_viola_batch_result_scen_key "$scen")"
		IFS=$'\x1e' read -r -a _steps <<<"$blob"
		for step in "${_steps[@]}"; do
			[[ -n "$step" ]] || continue
			printf '   [%s] %s\n' "$key" "$step"
		done
	done
}

# 일괄 실행 최종 결과 (시나리오 × 단계별: CREATE / K8S 클러스터 검증 / DELETE)
viola_batch_print_summary() {
	local scen key services_line="" fs=""
	local -i kw=18 nw=8 sw=10

	((${#VL_BATCH_CREATE_ORDER[@]} > 0)) || return 0

	for scen in "${VL_BATCH_CREATE_ORDER[@]}"; do
		key="$(_viola_batch_result_scen_key "$scen")"
		services_line+="${fs}${key}"
		fs=" → "
		((${#key} > kw)) && kw=${#key}
	done

	local end_time elapsed hours minutes seconds
	end_time=$(date +%s)
	elapsed=$((end_time - ${VL_BR_START_EPOCH:-end_time}))
	((elapsed < 0)) && elapsed=0
	hours=$((elapsed / 3600))
	minutes=$(((elapsed % 3600) / 60))
	seconds=$((elapsed % 60))

	: "${GREEN:=}" "${RED:=}" "${YELLOW:=}" "${BLUE:=}" "${NC:=}"

	echo
	ui_divider thick --color cyan 2>/dev/null || true
	echo "📚 VIOLA 배치 테스트 결과"
	ui_divider thick --color cyan 2>/dev/null || true
	echo ""
	echo "📋 테스트 정보"
	printf '   %-11s : %b%s%b\n' "Mode" "$BLUE" "CREATE → K8S 클러스터 검증 → DELETE (일괄)" "$NC"
	printf '   %-11s : %s\n' "Started at" "${VL_BR_STARTED_AT:-}"
	printf '   %-11s : %02d:%02d:%02d\n' "Duration" "$hours" "$minutes" "$seconds"
	printf '   %-11s : %s\n' "Scenarios" "$services_line"
	local _scope_label="" _k _v _mf
	_mf="$(viola_batch_manifest_path)"
	if [[ -f "$_mf" ]]; then
		while IFS=$'\t' read -r _k _v; do
			[[ "$_k" == "batch_scope_label" ]] && _scope_label="$_v"
		done <"$_mf"
	fi
	[[ -n "$_scope_label" ]] && printf '   %-11s : %s\n' "Scope" "$_scope_label"
	echo ""
	echo "📈 시나리오별 결과"

	_viola_batch_result_print_phase create 1 "$kw" "$nw" "$sw"
	_viola_batch_result_print_phase post 2 "$kw" "$nw" "$sw"
	_viola_batch_result_print_phase delete 3 "$kw" "$nw" "$sw"

	echo ""
	echo "📄 단계별 상세: $(viola_batch_manifest_path)"
	echo ""
}
