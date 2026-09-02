#!/bin/bash
# 시나리오 실행 후 Post 검증 위자드 (메뉴 [p]) — Biz post · TC 리포트 동기화
# pipeline-lib.sh · pipeline/ssh/ 를 사용한다.

__POST_THIS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
__PIPELINE_DIR="$(cd "${__POST_THIS}/.." && pwd)"
PIPELINE_PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${__PIPELINE_DIR}/../../.." && pwd)}"
# shellcheck disable=SC1091
source "${__PIPELINE_DIR}/pipeline-lib.sh"

if ! declare -f init_logging >/dev/null 2>&1; then
	_PL_LOGGER_LIB="${LIB_ROOT:-$(cd "${PIPELINE_PROJECT_ROOT}/../../lib" 2>/dev/null && pwd)}"
	if [[ -n "$_PL_LOGGER_LIB" && -f "${_PL_LOGGER_LIB}/logger.sh" ]]; then
		# shellcheck disable=SC1091
		source "${_PL_LOGGER_LIB}/logger.sh"
	fi
	unset _PL_LOGGER_LIB
fi

# --- 시나리오 메타 (번호 → post 스크립트 · 표시명) ---

_post_scenario_meta() {
	local id="$1" field="$2"
	local script="" label=""
	case "$id" in
		1) script=s1_post.sh; label="시나리오 1: 기본 리소스 생성 및 배포 자동화" ;;
		2) script=s2_post.sh; label="시나리오 2: 배치 잡 및 스케줄" ;;
		3) script=s3_post.sh; label="시나리오 3: 네트워크 검증" ;;
		4) script=s4_post.sh; label="시나리오 4: HPA 기반 오토스케일링 검증" ;;
		5) script=s5_post.sh; label="시나리오 5: VPA 기반 오토스케일링 검증" ;;
		6) script=s6_post.sh; label="시나리오 6: 서비스 메시 구성 및 연결 확인" ;;
		9) script=s9_post.sh; label="시나리오 9: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드, 롤백" ;;
		11) script=s11_post.sh; label="시나리오 11: 고객사 CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드, 롤백" ;;
		abn) script=s_abn_post.sh; label="비정상 데이터셋 TC" ;;
	esac
	[[ "$field" == script ]] && echo "$script" || echo "$label"
}

get_scenario_post_script() {
	_post_scenario_meta "$1" script
}

_post_done_label() {
	local f="${1##*/}"
	f="${f#s}"
	f="${f%_post.sh}"
	echo "시나리오 ${f}"
}

_post_tc_auto_sync_enabled() {
	[[ "${TC_REPORT_DISABLE:-0}" != "1" && "${TC_REPORT_SKIP_AUTO_PULL_AFTER_BIZ_POST:-0}" != "1" ]]
}

# --- Biz post 실행 ---

_post_begin_logging() {
	local post_script="$1" ns="$2"
	_POST_LOG_ACTIVE=0
	declare -f init_logging >/dev/null 2>&1 || return 0
	declare -f end_logging >/dev/null 2>&1 || return 0
	local pts base plog
	pts="$(date '+%Y%m%d_%H%M%S')"
	base="${post_script%.sh}"
	base="${base//[^a-zA-Z0-9_.-]/_}"
	plog="$(pipeline_session_log_dir)" || plog="${PIPELINE_PROJECT_ROOT}/logs/pipeline"
	mkdir -p "$plog" || true
	init_logging "${plog}/post_${base}_${pts}.log" "Biz post: ${post_script} (ns=${ns})" && _POST_LOG_ACTIVE=1
}

_post_end_logging() {
	[[ "${_POST_LOG_ACTIVE:-0}" -eq 1 ]] && end_logging
	unset _POST_LOG_ACTIVE
}

_post_sync_tc_to_biz() {
	local tc_leaf="$1" local_reports="$2" remote_reports="$3"
	local rd stamp
	if ! command -v rsync >/dev/null 2>&1; then
		echo -e "   ${RED:-}❌ TC run 폴더 동기화에 rsync 가 필요합니다.${NC:-}" >&2
		return 1
	fi
	rd="${remote_reports}/${tc_leaf}"
	stamp="$(basename "$rd")"
	echo "   TC 리포트" >&2
	pipeline_biz_ssh_bash "mkdir -p $(printf '%q' "$rd")" || return 1
	pipeline_rsync_tc_report_leaf_to_biz "$local_reports" "$tc_leaf" "$remote_reports" || return 1
	echo -e "   ${GREEN:-}✅ ${tc_leaf} 동기화 완료${NC:-}" >&2
	printf 'export TC_REPORT_RUN_DIR=%q TC_REPORT_RAW_TSV=%q TC_REPORT_FINAL_CSV=%q TC_REPORT_API_CSV=%q TC_REPORT_POST_CSV=%q && ' \
		"$rd" \
		"$rd/raw_steps_${stamp}.tsv" \
		"$rd/final_result_${stamp}.csv" \
		"$rd/api_result_${stamp}.csv" \
		"$rd/post_result_${stamp}.csv"
}

_post_print_biz_deploy_sync() {
	local target="$1"
	echo -e "${CYAN}🔹 Biz → Deploy TC 리포트 동기화${NC}"
	echo ""
	echo "   대상: ${target}"
}

_post_report_rsync_outcome() {
	local ok="$1" fail_msg="${2:-TC run rsync 실패 — SSH/경로 확인}" pull_sh="${3:-}"
	if [[ "$ok" -eq 0 ]]; then
		echo -e "   ${GREEN}✅ 동기화 완료${NC}"
	elif ! command -v rsync >/dev/null 2>&1; then
		if [[ -n "$pull_sh" ]]; then
			echo -e "   ${YELLOW}⚠️  rsync 가 없어 자동 동기화를 건너뜁니다. 수동: bash ${pull_sh}${NC}"
		else
			echo -e "   ${YELLOW}⚠️  rsync 가 없어 run 폴더 동기화를 건너뜁니다.${NC}"
		fi
	else
		if [[ -n "$pull_sh" ]]; then
			echo -e "   ${YELLOW}⚠️  TC 리포트 rsync 실패 — SSH/경로 확인 후 수동 실행: bash ${pull_sh}${NC}"
		else
			echo -e "   ${YELLOW}⚠️  ${fail_msg}${NC}"
		fi
	fi
}

_post_pull_tc_from_biz() {
	local local_reports="$1" tc_leaf="$2" remote_reports="$3"
	local pull_sh rc=1

	_post_tc_auto_sync_enabled || return 0
	declare -f pipeline_biz_ssh_ensure_session_for_work >/dev/null 2>&1 \
		&& pipeline_biz_ssh_ensure_session_for_work || true

	if [[ -n "$tc_leaf" ]]; then
		_post_print_biz_deploy_sync "report/product-result/viola/${tc_leaf}"
		if command -v rsync >/dev/null 2>&1 \
			&& pipeline_rsync_tc_report_leaf_from_biz "$local_reports" "$tc_leaf" "$remote_reports"; then
			rc=0
		fi
		_post_report_rsync_outcome "$rc"
	else
		pull_sh="$(cd "${PIPELINE_PROJECT_ROOT}/../.." && pwd)/report/product-script/viola/pull_tc_report_from_biz.sh"
		if [[ -z "${BIZ_SSH_HOST:-}" || -z "${BIZ_TOOL_ROOT:-}" ]]; then
			return 0
		fi
		_post_print_biz_deploy_sync "report/product-result/viola"
		if [[ -z "${remote_reports:-}" ]]; then
			echo -e "   ${RED:-}❌ Biz TC 리포트 원격 경로를 알 수 없습니다.${NC:-}" >&2
		elif command -v rsync >/dev/null 2>&1 \
			&& declare -f pipeline_rsync_tc_report_all_from_biz >/dev/null 2>&1 \
			&& pipeline_rsync_tc_report_all_from_biz "$local_reports" "$remote_reports"; then
			rc=0
		elif command -v rsync >/dev/null 2>&1 && [[ -f "$pull_sh" ]] && bash "$pull_sh"; then
			rc=0
		elif [[ ! -f "$pull_sh" ]]; then
			echo -e "   ${YELLOW}⚠️  pull 스크립트 없음: ${pull_sh}${NC}" >&2
		fi
		_post_report_rsync_outcome "$rc" "" "$pull_sh"
	fi
	echo ""
}

# Biz post 실행 + TC 리포트 동기화 ($4=TC run leaf, 비우면 전체 pull)
pipeline_step_post_script() {
	local root="$1" post_script="$2" ns="$3" tc_leaf="${4:-}"

	[[ -n "$post_script" ]] || return 0

	pipeline_biz_ssh_ensure_session_for_work || true

	local remote_proj biz_au remote_reports local_reports
	remote_proj="$(pipeline_biz_resolve_remote_project_for_deploy "$root")" || return 1
	biz_au="${remote_proj%/products/viola}"
	if [[ "$biz_au" == "$remote_proj" ]]; then
		echo -e "   ${RED:-}❌ 원격 프로젝트 경로가 .../products/viola 로 끝나지 않습니다: ${remote_proj}${NC:-}" >&2
		return 1
	fi
	remote_reports="${biz_au}/report/product-result/viola"
	local_reports="$(cd "$root/../.." && pwd)/report/product-result/viola"

	_pipeline_ui_section "Deploy → Biz 파일 동기화"
	echo "   리소스 ID 파일"
	pipeline_biz_scp_deploy_ids_env "$root" "$remote_proj" || return 1

	local qr qns remote_export="" remote_line
	qr="$(printf '%q' "$remote_proj")"
	qns="$(printf '%q' "$ns")"

	if [[ -n "$tc_leaf" ]]; then
		remote_export="$(_post_sync_tc_to_biz "$tc_leaf" "$local_reports" "$remote_reports")" || return 1
	fi

	echo ""
	remote_line="${remote_export}cd $qr && set -a && source config/env.sh && set +a && export BIZ_POST_SKIP_CLEAR=1 && bash scripts/biz-cluster-script/biz-validate/${post_script} $qns"

	_post_begin_logging "$post_script" "$ns"
	_pipeline_ui_section "Biz-cluster Post 검증"
	echo "   실행: $post_script $ns"
	if ! pipeline_biz_ssh_bash_tty "$remote_line"; then
		_post_end_logging
		echo -e "\n ${RED}❌ 시나리오 별 POST 검증 실패${NC}"
		return 1
	fi
	_post_end_logging

	[[ "${TC_REPORT_DISABLE:-0}" != "1" && -n "$tc_leaf" ]] && echo "TC 리포트 CSV 갱신 완료"
	echo -e "${GREEN}✅ $(_post_done_label "$post_script") Post 검증 완료${NC}"
	echo ""

	_post_pull_tc_from_biz "$local_reports" "$tc_leaf" "$remote_reports"
	_pipeline_ssh_session_end
	return 0
}

# --- Post 위자드 UI ---

_post_print_run_summary() {
	local post_script="$1" ns="$2" tc_leaf="$3"
	local tc_env="${TC_REPORT_ENVIRONMENT:-${VIOLA_TC_REPORT_ENVIRONMENT:-내부망}}"

	echo ""
	echo -e "   ${CYAN:-}🔹 Post 검증 실행 정보${NC:-}"
	echo ""
	printf "   Script       : %s\n" "$post_script"
	printf "   Namespace    : %s\n" "$ns"
	printf "   Environment  : %s\n" "$tc_env"
	printf "   TC Report    : %s\n" "${tc_leaf:-(동기화 없음)}"
	echo ""
}

_post_wizard_draw_common_header() {
	local _dest="/dev/tty" _crumb="VIOLA ｜ 메인 메뉴 ｜ Post 검증"
	[[ -w /dev/tty ]] || _dest="/dev/stdout"
	declare -f vl_auth_kind_label &>/dev/null && _crumb="VIOLA ｜ 환경: $(vl_auth_kind_label) ｜ 메인 메뉴 ｜ Post 검증"
	{
		clear
		declare -f print_header &>/dev/null 2>&1 && print_header
		echo -e "📍 제품: ${_crumb}"
		echo ""
		declare -f _vl_print_test_env_info &>/dev/null 2>&1 && _vl_print_test_env_info
		echo ""
	} >"$_dest"
}

_post_wizard_draw_screen() {
	local id
	_post_wizard_draw_common_header
	ui_divider thin
	echo "☰ 시나리오 실행 후 Post 검증"
	ui_divider thin
	echo ""
	echo -e "   ${YELLOW}ℹ️ 메인 메뉴에서 API 시나리오를 수행한 뒤, 해당 시나리오의 Post 검증을 실행합니다.${NC}"
	echo -e "      ${YELLOW}목록에 없는 시나리오는 Post 검증을 지원하지 않습니다.${NC}"
	echo ""
	echo "   [Post 검증 지원 시나리오]"
	echo ""
	for id in 1 2 3 4 5 6 9 11; do
		echo -e "   ${CYAN}[${id}]${NC}  $(_post_scenario_meta "$id" label)"
	done
	echo ""
	echo -e "   ${CYAN}[a]${NC}  $(_post_scenario_meta abn label)"
	echo ""
	echo -e "   ${CYAN}[b]${NC} 뒤로가기"
	echo ""
}

_post_wizard_run() {
	local root="$1" scen_num post_f _tc_sync_leaf _tc_rc _ssh_rc

	while true; do
		_post_wizard_draw_screen

		while true; do
			read -r -p "   시나리오 선택 (1~6 / 9 / 11 / a / b) > " scen_num
			scen_num="${scen_num//[[:space:]]/}"
			scen_num="${scen_num,,}"
			[[ "$scen_num" == "b" || "$scen_num" == "0" ]] && return 2
			[[ "$scen_num" == "a" ]] && scen_num=abn
			post_f="$(_post_scenario_meta "$scen_num" script)"
			if [[ -z "$post_f" ]]; then
				if [[ -z "$scen_num" ]]; then
					echo -e "${YELLOW}   ⚠️ 시나리오 번호를 입력해 주세요.${NC}"
				else
					echo -e "${YELLOW}   ⚠️ 잘못된 입력입니다. 1~6, 9, 11, a, b 중에서 입력해 주세요.${NC}"
				fi
				_pl_reprompt_clear
				continue
			fi
			declare -f viola_ids_use_scenario >/dev/null 2>&1 && viola_ids_use_scenario "$scen_num"
			break
		done

		if [[ -z "${NAMESPACE:-}" ]]; then
			echo -e "   ${RED}❌ NAMESPACE 비어 있음 — env.sh 또는 102번 메뉴${NC}"
			_pipeline_pause
			return 1
		fi

		_post_wizard_draw_common_header
		echo "🎯 선택한 시나리오"
		echo -e "  ${PURPLE}$(_post_scenario_meta "$scen_num" label)${NC}"
		echo ""

		_tc_sync_leaf="${PIPELINE_TC_REPORT_SYNC_LEAF:-}"
		_tc_rc=0
		if [[ -z "$_tc_sync_leaf" ]]; then
			pipeline_prompt_select_tc_report_folder "$root" _tc_sync_leaf "$scen_num" || _tc_rc=$?
			if [[ "$_tc_rc" -eq 2 ]]; then
				continue
			fi
			if [[ "$_tc_rc" -ne 0 ]]; then
				_pipeline_pause
				return 1
			fi
		fi

		_post_print_run_summary "$post_f" "$NAMESPACE" "$_tc_sync_leaf"

		_ssh_rc=0
		while true; do
			_ssh_rc=0
			pipeline_prompt_biz_ssh_settings "$root" "" "" "뒤로가기" "back" || _ssh_rc=$?
			[[ "$_ssh_rc" -eq 2 ]] && break
			[[ "$_ssh_rc" -eq 0 ]] && break
			echo -e "   ${RED:-}❌ Biz-cluster SSH 연결에 실패했습니다. [1] 재시도 또는 [b] 뒤로가기.${NC:-}"
			_pipeline_pause
		done
		if [[ "$_ssh_rc" -eq 2 ]]; then
			continue
		fi

		if ! pipeline_step_post_script "$root" "$post_f" "$NAMESPACE" "$_tc_sync_leaf"; then
			_pipeline_ssh_session_end
			echo -e "   ${RED:-}❌ Post 검증 실패${NC:-}"
			_pipeline_pause
			continue
		fi

		_pipeline_pause
	done
}

run_post_wizard() {
	local root="${PROJECT_ROOT:-$PIPELINE_PROJECT_ROOT}"
	if [[ -f "${root}/config/env.sh" ]]; then
		# shellcheck disable=SC1090
		source "${root}/config/env.sh"
		root="${PROJECT_ROOT:-$root}"
	fi
	_post_wizard_run "$root"
}

# 하위 호환
run_pipeline_wizard() {
	run_post_wizard "$@"
}
