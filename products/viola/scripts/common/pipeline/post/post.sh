#!/bin/bash
# 시나리오 실행 후 Post 검증 위자드 (메뉴 [p]) — Biz post · TC 리포트 동기화
# pipeline-lib.sh · pipeline/ssh/ 를 사용한다.

__POST_THIS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
__PIPELINE_DIR="$(cd "${__POST_THIS}/.." && pwd)"
PIPELINE_PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${__PIPELINE_DIR}/../../.." && pwd)}"
# shellcheck disable=SC1091
source "${__PIPELINE_DIR}/pipeline-lib.sh"

# logger 미로드 시에만 logger.sh 를 가져온다.
if ! declare -f init_logging >/dev/null 2>&1; then
	_PL_LOGGER_LIB="${LIB_ROOT:-$(cd "${PIPELINE_PROJECT_ROOT}/../../lib" 2>/dev/null && pwd)}"
	if [[ -n "$_PL_LOGGER_LIB" && -f "${_PL_LOGGER_LIB}/logger.sh" ]]; then
		# shellcheck disable=SC1091
		source "${_PL_LOGGER_LIB}/logger.sh"
	fi
	unset _PL_LOGGER_LIB
fi

# 시나리오 번호 → Biz post 스크립트명
get_scenario_post_script() {
	case "$1" in
		1) echo "s1_post.sh" ;;
		2) echo "s2_post.sh" ;;
		3) echo "s3_post.sh" ;;
		4) echo "s4_post.sh" ;;
		5) echo "s5_post.sh" ;;
		6) echo "s6_post.sh" ;;
		9) echo "s9_post.sh" ;;
		11) echo "s11_post.sh" ;;
		abn) echo "s_abn_post.sh" ;;
		*) echo "" ;;
	esac
}

# Biz post 실행 + TC 리포트 동기화 ($4=TC run leaf, 비우면 전체 pull)
pipeline_step_post_script() {
	local root="$1"
	local post_script="$2"
	local ns="$3"
	local tc_leaf="${4:-}"

	[[ -n "$post_script" ]] || return 0

	pipeline_biz_ssh_ensure_session_for_work || true

	local remote_proj
	remote_proj="$(pipeline_biz_resolve_remote_project_for_deploy "$root")" || return 1

	local biz_au="${remote_proj%/products/viola}"
	if [[ "$biz_au" == "$remote_proj" ]]; then
		echo -e "   ${RED:-}❌ 원격 프로젝트 경로가 .../products/viola 로 끝나지 않습니다: ${remote_proj}${NC:-}" >&2
		return 1
	fi
	local remote_reports="${biz_au}/report/product-result/viola"
	local au_root local_reports
	au_root="$(cd "$root/../.." && pwd)"
	local_reports="${au_root}/report/product-result/viola"

	echo -e "\n   ${CYAN}━━ Deploy → Biz: 리소스 ID 파일 동기화 ━━${NC}"
	pipeline_biz_scp_deploy_ids_env "$root" "$remote_proj" || return 1

	local qr qns post_path remote_export="" remote_line
	qr="$(printf '%q' "$remote_proj")"
	qns="$(printf '%q' "$ns")"
	post_path="scripts/biz-cluster-script/biz-validate/${post_script}"

	if [[ -n "$tc_leaf" ]]; then
		if ! command -v rsync >/dev/null 2>&1; then
			echo -e "   ${RED:-}❌ TC run 폴더 동기화에 rsync 가 필요합니다.${NC:-}" >&2
			return 1
		fi
		local rd="${remote_reports}/${tc_leaf}"
		local _tc_stamp
		_tc_stamp="$(basename "$rd")"
		echo -e "\n   ${CYAN}━━ Deploy → Biz: TC 리포트 run 동기화 (${tc_leaf}) ━━${NC}"
		pipeline_biz_ssh_bash "mkdir -p $(printf '%q' "$rd")" || return 1
		pipeline_rsync_tc_report_leaf_to_biz "$local_reports" "$tc_leaf" "$remote_reports" || return 1
		remote_export="export TC_REPORT_RUN_DIR=$(printf '%q' "$rd") TC_REPORT_RAW_TSV=$(printf '%q' "$rd/raw_steps_${_tc_stamp}.tsv") TC_REPORT_FINAL_CSV=$(printf '%q' "$rd/final_result_${_tc_stamp}.csv") TC_REPORT_API_CSV=$(printf '%q' "$rd/api_result_${_tc_stamp}.csv") TC_REPORT_POST_CSV=$(printf '%q' "$rd/post_result_${_tc_stamp}.csv") && "
	fi

	remote_line="${remote_export}cd $qr && set -a && source config/env.sh && set +a"
	if [[ -n "${TC_REPORT_ENVIRONMENT:-}" ]]; then
		remote_line+=" && export TC_REPORT_ENVIRONMENT=$(printf '%q' "$TC_REPORT_ENVIRONMENT") TC_REPORT_POST_ENV_FROM_CLI=1"
	fi
	remote_line+=" && bash $post_path $qns"

	local _post_log_active=0
	if declare -f init_logging >/dev/null 2>&1 && declare -f end_logging >/dev/null 2>&1; then
		local _pts _post_base _plog
		_pts="$(date '+%Y%m%d_%H%M%S')"
		_post_base="${post_script%.sh}"
		_post_base="${_post_base//[^a-zA-Z0-9_.-]/_}"
		_plog="$(pipeline_session_log_dir)" || _plog="${PIPELINE_PROJECT_ROOT}/logs/pipeline"
		mkdir -p "$_plog" || true
		if init_logging "${_plog}/post_${_post_base}_${_pts}.log" "Biz post: ${post_script} (ns=${ns})"; then
			_post_log_active=1
		fi
	fi

	echo -e "\n   ${CYAN}━━ Biz-cluster 서버 : 시나리오 별 POST 검증 ━━${NC}"
	echo -e "    ➜ $post_script $ns \n"
	if ! pipeline_biz_ssh_bash "$remote_line"; then
		[[ "$_post_log_active" -eq 1 ]] && end_logging
		echo -e "\n ${RED}❌ 시나리오 별 POST 검증 실패${NC}"
		return 1
	fi
	[[ "$_post_log_active" -eq 1 ]] && end_logging
	echo -e "\n ${GREEN}✅ 시나리오 별 POST 검증 완료${NC}"

	# Biz → Deploy TC 리포트 동기화
	if [[ "${TC_REPORT_DISABLE:-0}" != "1" && "${TC_REPORT_SKIP_AUTO_PULL_AFTER_BIZ_POST:-0}" != "1" ]]; then
		if [[ -n "$tc_leaf" ]]; then
			echo -e "\n   ${CYAN}━━ Biz → Deploy: TC 리포트 run 동기화 (${tc_leaf}) ━━${NC}"
			if command -v rsync >/dev/null 2>&1 && pipeline_rsync_tc_report_leaf_from_biz "$local_reports" "$tc_leaf" "$remote_reports"; then
				echo -e "   ${GREEN}✅ Deploy 의 report/product-result/viola/${tc_leaf} 에 반영되었습니다.${NC}"
			elif ! command -v rsync >/dev/null 2>&1; then
				echo -e "   ${YELLOW}⚠️  rsync 가 없어 run 폴더 동기화를 건너뜁니다.${NC}"
			else
				echo -e "   ${YELLOW}⚠️  TC run rsync 실패 — SSH/경로 확인${NC}"
			fi
		else
			local _pull_sh
			_pull_sh="$(cd "${PIPELINE_PROJECT_ROOT}/../.." && pwd)/report/product-script/viola/pull_tc_report_from_biz.sh"
			if [[ -f "$_pull_sh" && -n "${BIZ_SSH_HOST:-}" && -n "${BIZ_SSH_USER:-}" && -n "${BIZ_TOOL_ROOT:-}" ]]; then
				echo -e "\n   ${CYAN}━━ Biz → Deploy: TC 리포트 동기화 (rsync report/product-result/viola 전체) ━━${NC}"
				if command -v rsync >/dev/null 2>&1 && bash "$_pull_sh"; then
					echo -e "   ${GREEN}✅ TC 리포트가 Deploy 의 report/product-result/viola 에 반영되었습니다.${NC}"
				elif ! command -v rsync >/dev/null 2>&1; then
					echo -e "   ${YELLOW}⚠️  rsync 가 없어 자동 동기화를 건너뜁니다. 수동: bash ${_pull_sh}${NC}"
				else
					echo -e "   ${YELLOW}⚠️  TC 리포트 rsync 실패 — SSH/경로 확인 후 수동 실행: bash ${_pull_sh}${NC}"
				fi
			elif [[ ! -f "$_pull_sh" ]]; then
				echo -e "   ${YELLOW}⚠️  pull 스크립트 없음: ${_pull_sh}${NC}" >&2
			fi
		fi
	fi

	return 0
}

# API Post 검증 실행
_post_wizard_run() {
	local root="$1"

	while true; do
		scen_header "시나리오 실행 후 Post 검증"
		ui_divider thin
		echo -e "${CYAN}☰ 시나리오 실행 후 Post 검증${NC}"
		ui_divider thin
		echo ""
		echo -e "   ${YELLOW}ℹ️ 메인 메뉴에서 API 시나리오를 수행한 뒤, 해당 시나리오 post 검증을 실행합니다.${NC}"
		echo ""
		echo -e "   ℹ️ 목록에 없는 시나리오는 POST 검증이 없거나 지원하지 않습니다.\n"
		echo -e "    [POST 검증 지원 시나리오] \n"
		echo -e "     ${LIGHT_BLUE}(1)${NC}  시나리오 1: 기본 리소스 생성 및 배포 자동화"
		echo -e "     ${LIGHT_BLUE}(2)${NC}  시나리오 2: 배치 잡 및 스케줄"
		echo -e "     ${LIGHT_BLUE}(3)${NC}  시나리오 3: 네트워크 검증"
		echo -e "     ${LIGHT_BLUE}(4)${NC}  시나리오 4: HPA 기반 오토스케일링 검증"
		echo -e "     ${LIGHT_BLUE}(5)${NC}  시나리오 5: VPA 기반 오토스케일링 검증"
		echo -e "     ${LIGHT_BLUE}(6)${NC}  시나리오 6: 서비스 메시 구성 및 연결 확인"
		echo -e "     ${LIGHT_BLUE}(9)${NC}  시나리오 9: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 "
		echo -e "     ${LIGHT_BLUE}(11)${NC} 시나리오 11: 고객사 CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 \n"
		echo -e "     ${LIGHT_BLUE}(abn)${NC} 비정상 dataset TC: ABN 시나리오 생성 및 검증\n"
		echo -e "     ${CYAN}[b]${NC} 뒤로가기 \n"

		local scen_num
		read -r -p "   ➜ 시나리오 번호 (또는 b) > " scen_num
		scen_num="${scen_num//[[:space:]]/}"
		if [[ "$scen_num" == "b" || "$scen_num" == "B" || "$scen_num" == "0" ]]; then
			return 2
		fi
		if [[ -z "$scen_num" ]]; then
			echo -e "${RED}❌ 시나리오 번호가 필요합니다.${NC}"
			_pipeline_pause
			return 1
		fi

		local post_f
		declare -f viola_ids_use_scenario >/dev/null 2>&1 && viola_ids_use_scenario "$scen_num"
		post_f="$(get_scenario_post_script "$scen_num")"
		if [[ -z "$post_f" ]]; then
			echo -e "${RED}❌ 지원하지 않는 시나리오 번호입니다: ${scen_num}${NC}"
			_pipeline_pause
			return 1
		fi

		if [[ -z "${NAMESPACE:-}" ]]; then
			echo -e "   ${RED}❌ NAMESPACE 비어 있음 — env.sh 또는 102번 메뉴${NC}"
			_pipeline_pause
			return 1
		fi

		if [[ -z "${TC_REPORT_ENVIRONMENT:-}" ]]; then
			echo ""
			local _pw_tc_env
			read -r -p "   ➜ TC 리포트 실행 환경(망) — Biz 기준 (예: 운영망, 개발망 / Enter=내부망) > " _pw_tc_env
			[[ -n "${_pw_tc_env// }" ]] && export TC_REPORT_ENVIRONMENT="$_pw_tc_env"
		fi

		local _tc_sync_leaf="${PIPELINE_TC_REPORT_SYNC_LEAF:-}"
		local _tc_rc=0
		if [[ -z "$_tc_sync_leaf" ]]; then
			pipeline_prompt_select_tc_report_folder "$root" _tc_sync_leaf || _tc_rc=$?
			if [[ "$_tc_rc" -eq 2 ]]; then
				continue
			fi
			if [[ "$_tc_rc" -ne 0 ]]; then
				_pipeline_pause
				return 1
			fi
		fi

		echo -e "\n   ${GREEN}→ Biz post: ${post_f} (namespace: ${NAMESPACE})${NC}"
		[[ -n "${TC_REPORT_ENVIRONMENT:-}" ]] && echo -e "   ${CYAN}   (TC_REPORT_ENVIRONMENT=${TC_REPORT_ENVIRONMENT})${NC}"
		[[ -n "$_tc_sync_leaf" ]] && echo -e "   ${CYAN}   (TC run 동기화: report/product-result/viola/${_tc_sync_leaf})${NC}"

		if ! pipeline_step_post_script "$root" "$post_f" "$NAMESPACE" "$_tc_sync_leaf"; then
			_pipeline_ssh_session_end
			_pipeline_pause
			return 1
		fi

		_pipeline_ssh_session_end
		_pipeline_pause
		return 0
	done
}

# 시나리오 실행 후 Post 검증 진입점 (메뉴 [p])
run_post_wizard() {
	local root="${PROJECT_ROOT:-$PIPELINE_PROJECT_ROOT}"
	if [[ -f "${root}/config/env.sh" ]]; then
		# shellcheck disable=SC1090
		source "${root}/config/env.sh"
		root="${PROJECT_ROOT:-$root}"
	fi

	_post_wizard_run "$root"
}

# 하위 호환: 구 통합 파이프라인 진입점 → Post 검증
run_pipeline_wizard() {
	run_post_wizard "$@"
}
