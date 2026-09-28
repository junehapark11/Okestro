#!/bin/bash
# Docker·Helm 이미지 Push 위자드 (메뉴 [i]) — Deploy→Biz 반입·해제·Harbor
# pipeline-lib.sh · pipeline/ssh/ · repo/biz-unpack.sh 를 사용한다.

__REPO_THIS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
__PIPELINE_DIR="$(cd "${__REPO_THIS}/.." && pwd)"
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

# --- UI ---

# 진행 전 확인 (y 진행 / q 취소→return 2)
pipeline_precheck_confirm() {
	ui_divider thin
	echo -e "${CYAN}☰ Docker·Helm 이미지 Push > 진행 전 확인${NC}"
	ui_divider thin
	echo ""
	echo "   ℹ️ 아래의 기준을 충족한 뒤 진행하세요."
	echo ""
	echo "   1. Deploy 서버에서 Biz-cluster 서버로 SSH 접속 가능"
	echo "   2. Deploy 서버에 자동화 툴 반입 완료"
	echo "   3. Deploy 서버에 Docker/Helm 이미지 반입 완료"
	echo ""
	ui_divider thin
	echo -e "   ${CYAN}[y]${NC} 확인 완료 — 계속 진행"
	echo -e "   ${CYAN}[q]${NC} 취소"
	echo ""

	local ok
	while true; do
		_pipeline_prompt_read_line "선택 (y / q / Enter=y) > " ok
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
	echo -e "${CYAN}☰ Docker·Helm 이미지 Push${NC}"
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

	scen_header "Docker·Helm 이미지 Push"
	pipeline_print_push_progress 1

	_pipeline_ui_section "Deploy → Biz 파일 및 이미지 복사"
	echo "   ℹ️ Deploy 서버의 자동화 Tool과 Docker/Helm 이미지를 Biz-cluster 서버로 복사합니다."
	echo ""

	local use_saved=0
	local local_tool_src remote_root
	local _s1_env_rc=0
	pipeline_step1_try_apply_saved_env "$root" use_saved local_tool_src remote_root || _s1_env_rc=$?
	[[ "$_s1_env_rc" -eq 2 ]] && return 2
	[[ "$_s1_env_rc" -ne 0 ]] && return 1

	if [[ "$use_saved" -ne 1 ]]; then
		# 직접 입력: SSH·경로 전부 재입력 후 ControlMaster 재연결
		pipeline_prompt_biz_ssh_settings "$root" input_only || return 1
		local_tool_src="$(pipeline_env_local_tool_src_value)"
		remote_root="${BIZ_TOOL_ROOT:-}"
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
	echo -e "   ℹ️ 이미 반입되었거나 수동 복사를 완료한 경우 건너뛰세요."
	echo ""
	local do_copy
	_pipeline_prompt_read_line "   Biz-cluster로 복사하시겠습니까? (y=복사 / Enter=건너뛰기) > " do_copy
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
		_pipeline_prompt_read_line "${label} (0 / 1~${n} / b / Enter=0) > " _pick_out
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

	scen_header "Docker·Helm 이미지 Push"
	pipeline_print_push_progress 2

	local remote_root="${BIZ_TOOL_ROOT:-/tmp/bqa}"
	local _tool_root_marker
	_tool_root_marker="$(printf '%q' "$remote_root/scripts/common/pipeline/pipeline-lib.sh")"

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

	scen_header "Docker·Helm 이미지 Push"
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
			_pipeline_prompt_read_line "선택 (0~3 / b) > " harbor_choice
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
				echo ""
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

# --- 위자드 ---

# Docker/Helm Push Step1~3 실행
_repo_wizard_run_push() {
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

# Docker·Helm 이미지 Push 진입점 (메뉴 [i])
run_repo_wizard() {
	local root="${PROJECT_ROOT:-$PIPELINE_PROJECT_ROOT}"
	if [[ -f "${VL_CONFIG_DIR:-${root}/config}/env.sh" ]]; then
		# shellcheck disable=SC1090
		source "${VL_CONFIG_DIR:-${root}/config}/env.sh"
		root="${PROJECT_ROOT:-$root}"
	fi

	scen_header "Docker·Helm 이미지 Push"

	local _pre_ok=0
	pipeline_precheck_confirm "$root" || _pre_ok=$?
	[[ "$_pre_ok" -eq 2 ]] && return 0
	if [[ "$_pre_ok" -ne 0 ]]; then
		_pipeline_pause
		return 1
	fi

	_repo_wizard_run_push "$root"
}
