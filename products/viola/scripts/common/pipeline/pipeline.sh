#!/bin/bash
# 통합 파이프라인 위자드 (메뉴 [p]) — Deploy→Biz 반입·해제·Harbor·post
# pipeline-lib.sh · pipeline/ssh/ 를 로드한다.

__PIPELINE_THIS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PIPELINE_PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${__PIPELINE_THIS}/../../.." && pwd)}"
# shellcheck disable=SC1091
source "${__PIPELINE_THIS}/pipeline-lib.sh"

# logger 미로드 시에만 logger.sh 를 가져온다.
if ! declare -f init_logging >/dev/null 2>&1; then
	_PL_LOGGER_LIB="${LIB_ROOT:-$(cd "${PIPELINE_PROJECT_ROOT}/../../lib" 2>/dev/null && pwd)}"
	if [[ -n "$_PL_LOGGER_LIB" && -f "${_PL_LOGGER_LIB}/logger.sh" ]]; then
		# shellcheck disable=SC1091
		source "${_PL_LOGGER_LIB}/logger.sh"
	fi
	unset _PL_LOGGER_LIB
fi

# --- 공통 헬퍼 ---

# 파이프라인 세션 로그 디렉터리 (LOG_PIPELINE_DIR 절대경로 우선)
pipeline_session_log_dir() {
	if [[ -n "${LOG_PIPELINE_DIR:-}" && "$LOG_PIPELINE_DIR" == /* ]]; then
		printf '%s\n' "$LOG_PIPELINE_DIR"
		return 0
	fi
	local _repo_root _lr
	_repo_root="$(cd "${PIPELINE_PROJECT_ROOT}/../.." 2>/dev/null && pwd)" || return 1
	_lr="${LOG_ROOT:-$_repo_root/logs}"
	[[ "$_lr" == /* ]] || _lr="$_repo_root/logs"
	printf '%s\n' "$_lr/viola/pipeline"
}

# Enter 대기
_pipeline_pause() {
	read -rp "계속하려면 Enter를 누르세요. . ." _
}

# 잘못된 입력 안내·프롬프트 줄만 지운다
_pipeline_reprompt_clear() {
	sleep 1
	printf '\033[1A\033[2K\033[1A\033[2K'
}

# 섹션 구분선 + 🔹 제목
_pipeline_ui_section() {
	echo ""
	ui_divider light section
	echo ""
	echo -e "${CYAN}🔹 ${1}${NC}"
	echo ""
}

# Biz SSH ControlMaster 종료
_pipeline_ssh_session_end() {
	pipeline_biz_ssh_session_close 2>/dev/null || true
}

# Docker/Helm Push 구간 로깅 활성 여부
_PIPELINE_PRE3_LOGGING_ACTIVE=0

# Docker/Helm Push 세션 로그를 닫는다
_pipeline_pre3_logging_finalize() {
	[[ "${_PIPELINE_PRE3_LOGGING_ACTIVE:-0}" -eq 1 ]] || return 0
	end_logging
	_PIPELINE_PRE3_LOGGING_ACTIVE=0
}

# SSH 세션·Push 로그를 함께 정리한다
_pipeline_pre3_cleanup() {
	_pipeline_ssh_session_end
	_pipeline_pre3_logging_finalize
}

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

# --- UI ---

# 진행 전 확인 (y 진행 / q 취소→return 2)
pipeline_precheck_confirm() {
	local root="$1"
	local remote="${BIZ_TOOL_ROOT:-$root}"

	ui_divider thin
	echo -e "${CYAN}☰ 통합 파이프라인 > 진행 전 확인${NC}"
	ui_divider thin
	echo ""
	echo "   ℹ️ 아래의 기준을 충족한 뒤 진행하세요."
	echo ""
	echo "   1. Deploy 서버에서 Biz-cluster 서버로 SSH 접속 가능"
	echo "   2. Deploy 서버에 자동화 툴 반입 완료 (예: ${remote})"
	echo "   3. Deploy 서버에 Docker/Helm 이미지 반입 완료 (예: ${remote})"
	echo ""
	ui_divider thin
	echo -e "   ${CYAN}[y]${NC} 확인 완료 — 계속 진행"
	echo -e "   ${CYAN}[q]${NC} 취소"
	echo ""

	local ok
	while true; do
		read -r -p "선택 (y / q / Enter=y) > " ok
		ok="${ok:-y}"
		case "$ok" in
			y | Y) return 0 ;;
			q | Q)
				echo -e "${RED}❌ 취소되었습니다.${NC}"
				return 2
				;;
			*)
				echo -e "${YELLOW}⚠️ y 또는 q 중에서 선택하세요.${NC}"
				_pipeline_reprompt_clear
				;;
		esac
	done
}

# Docker/Helm Push 진행 단계 표시 ($1=현재 단계 1|2|3)
pipeline_print_push_progress() {
	local current="${1:-1}"
	local d1="" d2="" d3=""
	local m1="     " m2="     " m3="     "

	case "$current" in
		1) m1="   ${CYAN}▶${NC} " ;;
		2) m2="   ${CYAN}▶${NC} "; d1="  ${GREEN}[완료]${NC}" ;;
		3) m3="   ${CYAN}▶${NC} "; d1="  ${GREEN}[완료]${NC}"; d2="  ${GREEN}[완료]${NC}" ;;
	esac

	ui_divider thin
	echo -e "${CYAN}☰ 통합 파이프라인 > 작업 선택 > Docker/Helm 이미지 Push${NC}"
	ui_divider thin
	echo ""
	echo -e "${CYAN}🔹 진행 단계${NC}"
	echo ""
	echo -e "${m1}[1] Deploy → Biz 복사${d1}"
	echo -e "${m2}[2] Biz 압축 해제 및 배치${d2}"
	echo -e "${m3}[3] Harbor Push${d3}"
}

# --- [1] Deploy → Biz 반입 ---

# Deploy 파일을 Biz로 복사 (설정·확인·rsync)
pipeline_step1_copy_deploy_to_biz() {
	local root="$1"
	local env_file
	env_file="$(pipeline_env_resolve_env_file "$root")"

	scen_header "통합 파이프라인"
	pipeline_print_push_progress 1

	_pipeline_ui_section "Deploy → Biz 파일 및 이미지 복사"
	echo "   ℹ️ Deploy 서버의 자동화 Tool과 Docker/Helm 이미지를 Biz-cluster 서버로 복사합니다."

	local use_saved=0
	local local_tool_src remote_root
	local _s1_env_rc=0
	pipeline_step1_try_apply_saved_env "$root" use_saved local_tool_src remote_root || _s1_env_rc=$?
	[[ "$_s1_env_rc" -eq 2 ]] && return 2
	[[ "$_s1_env_rc" -ne 0 ]] && return 1

	if [[ "$use_saved" -ne 1 ]]; then
		# 직접 입력: SSH·경로 전부 재입력 후 ControlMaster 재연결
		pipeline_prompt_biz_ssh_settings "$root" input_only || return 1
		pipeline_step1_ensure_copy_paths "$root" "$env_file" local_tool_src remote_root 1 || return 1
		pipeline_biz_ssh_session_close 2>/dev/null || true
	else
		pipeline_step1_ensure_copy_paths "$root" "$env_file" local_tool_src remote_root || return 1
	fi

	# SSH 실패 시에도 복사 건너뛰기는 가능 (이후 Step2·3은 SSH 필요)
	if ! pipeline_biz_ssh_open_session_after_settings; then
		echo -e "ℹ️ SSH 미연결 — 이미 Biz에 반입된 경우 아래 복사 확인에서 Enter로 건너뛸 수 있습니다."
		echo -e "${YELLOW}⚠️ 이후 압축 해제·Harbor 단계에는 SSH 연결이 필요합니다.${NC}"
		echo ""
	fi

	_pipeline_ui_section "복사 확인"
	echo "   대상 서버 : ${BIZ_SSH_HOST:-?}"
	echo "   대상 경로 : ${remote_root}"
	echo "   원본 경로 : ${local_tool_src}"
	echo ""
	echo -e "ℹ️ 이미 반입되었거나 수동 복사를 완료한 경우 Enter를 누르세요."
	echo ""
	local do_copy
	read -r -p "파일을 Biz로 복사하시겠습니까? (y=복사 / Enter=건너뛰기) > " do_copy
	if [[ "$do_copy" != "y" && "$do_copy" != "Y" ]]; then
		echo -e "ℹ️ 반입 단계를 건너뜁니다."
		sleep 2
		return 0
	fi

	if [[ ! -d "$local_tool_src" ]]; then
		echo -e "${YELLOW}⚠️ 자동화 파일 경로를 찾을 수 없습니다. ($local_tool_src)${NC}"
		sleep 2
		return 1
	fi
	if ! command -v rsync >/dev/null 2>&1; then
		echo -e "${YELLOW}⚠️ rsync가 설치되어 있지 않습니다. scp로 수동 복사하세요.${NC}"
		sleep 2
		return 1
	fi
	if ! pipeline_deploy_select_and_rsync "$local_tool_src" "$remote_root"; then
		sleep 2
		return 1
	fi

	sleep 2
	return 0
}

# --- [2] Biz 압축 해제 ---

# .tar.gz 단일 번호 선택 (nameref 기록, [b]→return 2)
_pipeline_read_archive_pick() {
	local label="$1"
	local n="$2"
	local -n _pick_out="$3"
	while true; do
		read -r -p "${label} (0 / 1~${n} / b / Enter=0) > " _pick_out
		_pick_out="${_pick_out// /}"
		[[ -z "$_pick_out" ]] && _pick_out=0
		if [[ "$_pick_out" == "b" || "$_pick_out" == "B" ]]; then
			return 2
		fi
		if [[ "$_pick_out" == "0" ]] || { [[ "$_pick_out" =~ ^[0-9]+$ ]] && (( _pick_out >= 1 && _pick_out <= n )); }; then
			return 0
		fi
		echo -e "${YELLOW}⚠️ 번호 하나만 입력하세요. (0, 1~${n} 또는 b)${NC}"
		_pipeline_reprompt_clear
	done
}

# Step1 후 Biz에서 툴·검증 아카이브 해제
pipeline_step_extract_on_biz() {
	local root="$1"
	local _s1_rc=0

	pipeline_step1_copy_deploy_to_biz "$root" || _s1_rc=$?
	[[ "$_s1_rc" -eq 2 ]] && return 2
	[[ "$_s1_rc" -ne 0 ]] && return 1

	scen_header "통합 파이프라인"
	pipeline_print_push_progress 2

	local remote_root="${BIZ_TOOL_ROOT:-/tmp/bqa}"
	local _tool_root_marker
	_tool_root_marker="$(printf '%q' "$remote_root/scripts/common/pipeline/pipeline.sh")"

	_pipeline_ui_section "Biz 압축 해제 및 배치"
	echo "   ℹ️ Biz-cluster 서버의 ${remote_root} 아래 파일 목록을 조회합니다."
	echo "      압축 해제 후 검증용 파일 구성을 진행합니다."
	echo ""
	echo "⏳ Biz-cluster 서버에서 파일 목록 조회 중..."

	local list_out
	if ! list_out="$(pipeline_biz_fetch_remote_archive_list "$remote_root")"; then
		echo -e "${RED}❌ 압축파일 목록 조회 실패${NC}"
		sleep 2
		return 1
	fi
	PIPELINE_BIZ_REMOTE_ARCHIVES=()
	local line
	while IFS= read -r line; do
		[[ -n "$line" ]] && PIPELINE_BIZ_REMOTE_ARCHIVES+=("$line")
	done <<<"$list_out"

	local n="${#PIPELINE_BIZ_REMOTE_ARCHIVES[@]}"
	if [[ "$n" -eq 0 ]]; then
		echo -e "${YELLOW}⚠️ ${remote_root} 아래에 .tar.gz 가 없습니다. [1] 파일 반입 단계를 확인하세요.${NC}"
		sleep 2
		return 1
	fi

	_pipeline_ui_section "압축 해제할 파일 선택 (.tar.gz)"
	echo "   경로 : ${remote_root}"
	echo ""
	local i rel
	for ((i = 0; i < n; i++)); do
		rel="${PIPELINE_BIZ_REMOTE_ARCHIVES[$i]#"${remote_root}/"}"
		[[ "$rel" == "${PIPELINE_BIZ_REMOTE_ARCHIVES[$i]}" ]] && rel="${PIPELINE_BIZ_REMOTE_ARCHIVES[$i]}"
		echo -e "   ${CYAN}[$((i + 1))]${NC} ${rel}"
	done
	echo ""
	echo -e "   ℹ️ 자동화 툴 / 검증 이미지는 각각 ${YELLOW}한 개${NC}만 선택하세요. (복수 번호·구간 입력 불가)"
	echo ""
	echo -e "   ${CYAN}[0]${NC} 건너뛰기"
	echo -e "   ${CYAN}[b]${NC} 뒤로가기"
	echo ""

	local tool_idx bundle_idx
	_pipeline_read_archive_pick "자동화 툴 선택" "$n" tool_idx || return 2
	_pipeline_read_archive_pick "검증 이미지 선택" "$n" bundle_idx || return 2

	if [[ "$tool_idx" == "0" && "$bundle_idx" == "0" ]]; then
		if pipeline_biz_ssh_bash "test -f $_tool_root_marker"; then
			echo -e "ℹ️ 툴·검증 파일 모두 건너뜀 — ${remote_root} 에 자동화 툴이 이미 있는 것으로 확인되었습니다."
		else
			echo -e "${YELLOW}ℹ️ 툴·검증 압축 해제 단계를 건너뜁니다.${NC}"
			echo -e "${YELLOW}   (이후 [3] 등은 ${remote_root} 아래에 툴이 준비되어 있어야 합니다. 없으면 번호를 다시 선택하세요.)${NC}"
		fi
		sleep 5
		return 0
	fi

	if [[ "$bundle_idx" != "0" && "$tool_idx" == "0" ]]; then
		if ! pipeline_biz_ssh_bash "test -f $_tool_root_marker"; then
			echo -e "${RED}❌ 검증 묶음만 풀려면 ${remote_root} 에 자동화 툴이 이미 풀려 있어야 합니다. 먼저 툴 번호를 지정하세요.${NC}"
			return 1
		fi
	fi
	if [[ "$tool_idx" != "0" && "$bundle_idx" != "0" && "$tool_idx" == "$bundle_idx" ]]; then
		echo -e "${RED}❌ 자동화 툴과 검증 이미지 묶음은 서로 다른 번호를 지정하세요.${NC}"
		return 1
	fi

	local tool_path="NONE" bundle_path="NONE"
	[[ "$tool_idx" != "0" ]] && tool_path="${PIPELINE_BIZ_REMOTE_ARCHIVES[$((tool_idx - 1))]}"
	[[ "$bundle_idx" != "0" ]] && bundle_path="${PIPELINE_BIZ_REMOTE_ARCHIVES[$((bundle_idx - 1))]}"

	_pipeline_ui_section "Biz 압축 해제"
	echo "   📂 해제 대상"
	[[ "$tool_path" != "NONE" ]] && echo "   ${tool_path##*/}"
	[[ "$bundle_path" != "NONE" ]] && echo "   ${bundle_path##*/}"
	echo ""
	echo "⏳ Biz-cluster (${remote_root})에서 압축 해제 중..."
	echo ""
	if ! pipeline_biz_extract_archives_on_remote "$remote_root" "$tool_path" "$bundle_path" "0"; then
		echo -e "${RED}❌ Biz 압축 해제 실패${NC}"
		sleep 2
		return 1
	fi
	echo ""
	echo -e "${GREEN}✅ Biz 압축 해제 완료${NC}"
	echo ""
	sleep 2
	return 0
}

# --- [3] Harbor Push ---

# Harbor 확인 [q] 취소 시 push 스크립트 exit 코드
_PIPELINE_HARBOR_CANCEL_RC=75

# Harbor Push 실행 범위 메뉴
_pipeline_harbor_print_scope_menu() {
	_pipeline_ui_section "Harbor Push 실행 범위"
	echo -e "   ${CYAN}[1]${NC} Docker 이미지만 Push"
	echo -e "   ${CYAN}[2]${NC} Helm 차트만 Push"
	echo -e "   ${CYAN}[3]${NC} Docker → Helm 순서로 모두 Push"
	echo ""
	echo -e "   ${CYAN}[0]${NC} 현재 단계 건너뛰기"
	echo -e "   ${CYAN}[b]${NC} 뒤로가기"
	echo ""
}

# 원격 Harbor push 1회 (0 성공 / 2 취소·재선택 / 1 실패)
_pipeline_harbor_run_remote() {
	local remote_line="$1"
	local rc=0
	pipeline_biz_ssh_bash_harbor_step "$remote_line" || rc=$?
	if [[ "$rc" -eq "$_PIPELINE_HARBOR_CANCEL_RC" ]]; then
		echo ""
		echo -e "${YELLOW}ℹ️ 범위를 다시 선택하세요.${NC}"
		return 2
	fi
	if [[ "$rc" -ne 0 ]]; then
		sleep 2
		return 1
	fi
	return 0
}

# env.sh 복사 후 Docker/Helm Harbor Push (범위 선택 루프)
pipeline_step_harbor_push() {
	local root="$1"

	scen_header "통합 파이프라인"
	pipeline_print_push_progress 3

	_pipeline_ui_section "Harbor Push"
	echo "   ℹ️ Biz-cluster 서버에서 Docker/Helm 이미지를 Harbor에 Push합니다."

	if [[ -z "${BIZ_TOOL_ROOT:-}" ]]; then
		echo ""
		echo -e "   ${YELLOW}ℹ️ BIZ_TOOL_ROOT가 비어 있으면 Deploy의 PROJECT_ROOT와 동일 경로를 Biz에 두었다고 가정합니다.${NC}"
	fi
	local remote_proj
	remote_proj="$(pipeline_biz_resolve_remote_project_for_deploy "$root")" || return 1

	_pipeline_ui_section "Deploy 환경 설정 복사"
	echo "⏳ Biz-cluster로 env.sh 복사 중..."
	echo "   >> ${remote_proj}/config/env.sh"
	pipeline_biz_scp_deploy_env_sh "$root" "$remote_proj" || return 1
	sleep 3

	local qr remote_prepare line_docker line_helm line_helm_after_docker
	qr="$(printf '%q' "$remote_proj")"
	remote_prepare="cd $qr && set -a && source config/env.sh && set +a"
	line_docker="${remote_prepare} && bash scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh"
	line_helm="${remote_prepare} && bash scripts/biz-cluster-script/harbor-image-push/helm-push.sh"
	# [3] 연속 실행 시 Helm 확인 UI 생략
	line_helm_after_docker="${remote_prepare} && HARBOR_PUSH_SKIP_CONFIRM=1 bash scripts/biz-cluster-script/harbor-image-push/helm-push.sh"

	local harbor_choice harbor_rc
	while true; do
		_pipeline_harbor_print_scope_menu
		while true; do
			read -r -p "선택 (0~3 / b) > " harbor_choice
			harbor_choice="${harbor_choice// /}"
			case "$harbor_choice" in
				0 | 1 | 2 | 3 | b | B) break ;;
				*)
					echo -e "${YELLOW}⚠️ 0, 1, 2, 3 또는 b 중에서 선택하세요.${NC}"
					_pipeline_reprompt_clear
					;;
			esac
		done

		case "$harbor_choice" in
			0)
				echo -e "ℹ️ [3] Harbor Push를 건너뜁니다."
				sleep 2
				return 0
				;;
			b | B)
				return 2
				;;
			1)
				echo ""
				_pipeline_harbor_run_remote "$line_docker"
				harbor_rc=$?
				[[ "$harbor_rc" -eq 2 ]] && continue
				[[ "$harbor_rc" -ne 0 ]] && return 1
				echo ""
				_pipeline_pause
				continue
				;;
			2)
				echo ""
				_pipeline_harbor_run_remote "$line_helm"
				harbor_rc=$?
				[[ "$harbor_rc" -eq 2 ]] && continue
				[[ "$harbor_rc" -ne 0 ]] && return 1
				echo ""
				_pipeline_pause
				continue
				;;
			3)
				echo ""
				_pipeline_harbor_run_remote "$line_docker"
				harbor_rc=$?
				[[ "$harbor_rc" -eq 2 ]] && continue
				[[ "$harbor_rc" -ne 0 ]] && return 1
				sleep 5
				echo ""
				echo -e "ℹ️ Docker에서 확인한 Harbor 설정으로 Helm Push를 이어서 진행합니다."
				echo ""
				_pipeline_harbor_run_remote "$line_helm_after_docker"
				harbor_rc=$?
				[[ "$harbor_rc" -eq 2 ]] && continue
				[[ "$harbor_rc" -ne 0 ]] && return 1
				;;
		esac

		echo ""
		echo -e "${GREEN}✅ [3] Harbor Push 단계 완료${NC}"
		echo ""
		sleep 2
		return 0
	done
}

# --- Biz post ---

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

# --- 위자드 ---

# Docker/Helm Push Step1~3 실행 (precheck는 run_pipeline_wizard에서 선행)
_pipeline_wizard_run_pre3() {
	local root="$1"

	_PIPELINE_PRE3_LOGGING_ACTIVE=0
	if declare -f init_logging >/dev/null 2>&1 && declare -f end_logging >/dev/null 2>&1; then
		local _pw_ts _plog
		_pw_ts="$(date '+%Y%m%d_%H%M%S')"
		_plog="$(pipeline_session_log_dir)" || _plog="${PIPELINE_PROJECT_ROOT}/logs/pipeline"
		mkdir -p "$_plog" || true
		if init_logging "${_plog}/docker_helm_${_pw_ts}.log" "Docker/Helm 이미지 Push"; then
			_PIPELINE_PRE3_LOGGING_ACTIVE=1
		fi
	fi

	local _extract_rc=0
	pipeline_step_extract_on_biz "$root" || _extract_rc=$?
	if [[ "$_extract_rc" -eq 2 ]]; then
		_pipeline_pre3_cleanup
		return 2
	fi
	if [[ "$_extract_rc" -ne 0 ]]; then
		_pipeline_pre3_cleanup
		_pipeline_pause
		return 1
	fi

	local _harbor_rc=0
	pipeline_step_harbor_push "$root" || _harbor_rc=$?
	if [[ "$_harbor_rc" -eq 2 ]]; then
		_pipeline_pre3_cleanup
		return 2
	fi
	if [[ "$_harbor_rc" -ne 0 ]]; then
		_pipeline_pre3_cleanup
		_pipeline_pause
		return 1
	fi

	_pipeline_pre3_cleanup
	_pipeline_pause
	return 0
}

# API Post 검증만 실행
_pipeline_wizard_run_post_only() {
	local root="$1"

	scen_header "통합 파이프라인"
	echo -e "\n${CYAN}━━ Biz-cluster 서버 : 시나리오 별 POST 검증 ━━${NC}"
	echo -e "\n   ℹ️ 메인 메뉴에서 API 시나리오를 수행한 뒤, 해당 시나리오 post 검증을 실행합니다."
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
	if [[ -z "$_tc_sync_leaf" ]]; then
		if ! pipeline_prompt_select_tc_report_folder "$root" _tc_sync_leaf; then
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
}

# 통합 파이프라인 진입점 (작업 선택 루프)
run_pipeline_wizard() {
	local root="${PROJECT_ROOT:-$PIPELINE_PROJECT_ROOT}"
	if [[ -f "${root}/config/env.sh" ]]; then
		# shellcheck disable=SC1090
		source "${root}/config/env.sh"
		root="${PROJECT_ROOT:-$root}"
	fi

	scen_header "통합 파이프라인"

	local _pre_ok=0
	pipeline_precheck_confirm "$root" || _pre_ok=$?
	[[ "$_pre_ok" -eq 2 ]] && return 0
	if [[ "$_pre_ok" -ne 0 ]]; then
		_pipeline_pause
		return 1
	fi

	local _pw_phase _pre3_rc
	while true; do
		scen_header "통합 파이프라인"
		ui_divider thin
		echo -e "${CYAN}☰ 통합 파이프라인 > 작업 선택${NC}"
		ui_divider thin
		echo ""
		echo "   ℹ️ API Post 검증은 메인 메뉴에서 API 시나리오 수행 후 실행할 수 있습니다."
		echo ""
		echo -e "   ${CYAN}[1]${NC} Docker/Helm 이미지 Push"
		echo -e "   ${CYAN}[2]${NC} API Post 검증"
		echo ""
		echo -e "   ${CYAN}[q]${NC} 취소"
		echo ""
		while true; do
			read -r -p "선택 > " _pw_phase
			_pw_phase="${_pw_phase// /}"
			case "$_pw_phase" in
				1)
					_pipeline_wizard_run_pre3 "$root"
					_pre3_rc=$?
					# 완료·뒤로가기·Harbor 건너뛰기는 작업 선택으로 복귀
					[[ "$_pre3_rc" -eq 0 || "$_pre3_rc" -eq 2 ]] && break
					return "$_pre3_rc"
					;;
				2)
					_pipeline_wizard_run_post_only "$root"
					return $?
					;;
				q | Q)
					echo -e "${RED}❌ 취소되었습니다.${NC}"
					return 0
					;;
				*)
					echo -e "${YELLOW}⚠️ 1, 2 또는 q 중에서 선택하세요.${NC}"
					_pipeline_reprompt_clear
					;;
			esac
		done
	done
}
