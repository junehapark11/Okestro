#!/bin/bash
# =============================================================================
# 통합 파이프라인 — 단계 실행·오케스트레이션 (Deploy에서 source)
# 공통: pipeline-env.sh (배너 함수만 본 파일)
# 메뉴(92): pipeline_precheck_confirm 후 1)[pre]~[3] · 2)post 검증 · 3)뒤로
# API 시나리오(create/delete)는 메인 메뉴에서 수행, (92)의 2)는 Biz post만
# menu.sh(92) 가 run_pipeline_wizard 호출
# =============================================================================

__PIPELINE_THIS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PIPELINE_PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${__PIPELINE_THIS}/../../.." && pwd)}"
# shellcheck disable=SC1091
source "${__PIPELINE_THIS}/pipeline-env.sh"

# init_logging / end_logging ([pre]~[3] 콘솔 캡처). main.sh·menu.sh 에서 이미 로드되는 경우가 많음.
if ! declare -f init_logging >/dev/null 2>&1 && [[ -f "${__PIPELINE_THIS}/../logger.sh" ]]; then
	# shellcheck disable=SC1091
	source "${__PIPELINE_THIS}/../logger.sh"
fi

# run_pipeline_wizard [pre]~[3] tee 세션: init_logging 성공 시 1, finalize에서 0으로 복귀
_PIPELINE_PRE3_LOGGING_ACTIVE=0

_pipeline_pre3_logging_finalize() {
	[[ "${_PIPELINE_PRE3_LOGGING_ACTIVE:-0}" -eq 1 ]] || return 0
	end_logging
	_PIPELINE_PRE3_LOGGING_ACTIVE=0
	echo -e "   ${CYAN}ℹ️  Docker, Helm 이미지 ➜  Harbor push 세션 로그: ${CURRENT_LOG_FILE}${NC}"
}

# clear 이후·단계 전환 시 상단 헤더 (ENVIRONMENT / DOMAIN 은 이미 source 된 값 사용)
pipeline_print_wizard_banner() {
	echo -e "${CYAN}==================================================================================================${NC}"
	echo -e "💎 K8S API Automation Test\n"
	echo -e "${YELLOW} ➤ 통합 파이프라인 ${NC} \n"
	echo -e "   ▪ Environment: ${ENVIRONMENT:-}"
	echo -e "   ▪ Domain: ${DOMAIN:-}\n"
	echo -e "${CYAN}==================================================================================================${NC}"
	echo ""
}

get_scenario_post_script() {
	case "$1" in
		1)  echo "s1_post.sh" ;;
		2)  echo "s2_post.sh" ;;
		3)  echo "s3_post.sh" ;;
		4)  echo "s4_post.sh" ;;
		5)  echo "s5_post.sh" ;;
		7)  echo "s7_post.sh" ;;
		10) echo "s10_post.sh" ;;
		*)  echo "" ;;
	esac
}

# [pre-condition] 사용자 확인
pipeline_precheck_confirm() {
	local root="$1"
	local remote="${BIZ_TOOL_ROOT:-$root}"
	local d="${BIZ_IMAGES_STAGING_DOCKER:-/data/images/docker}"
	local h="${BIZ_IMAGES_STAGING_HELM:-/data/images/helm}"

	echo -e "\n${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
	echo -e "${YELLOW}>> [pre-condition]${NC} 아래의 기준을 충족한 뒤 진행하세요.\n"

	echo "   1) Deploy 서버에서 Biz-cluster 서버로 SSH 가능 "
	echo "   2) Deploy 서버에 자동화 툴이 반입되어 있음 : ex. ${remote}"
	echo "   3) Deploy 서버에 Docker·Helm 이미지 파일이 반입되어 있음 : ex. ${remote}"
	echo -e "${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC} \n"

	echo -e "   ${YELLOW}💡- ${CYAN}[y or Y]${YELLOW}: 조건 충족 — 다음 단계 진행${NC}"
	echo -e "     ${YELLOW}- ${CYAN}[N or Enter]${YELLOW}: 취소 (파이프라인 중단)${NC}"
	echo -e "     ${YELLOW}- ${CYAN}[b or B]${YELLOW} 또는 ${CYAN}[0]${YELLOW}: 메인 메뉴로${NC}\n"

	read -r -p "위 조건을 충족했습니까? > " ok
	if [[ "$ok" == "b" || "$ok" == "B" || "$ok" == "0" ]]; then
		echo -e "\n${YELLOW}ℹ️ 메인 메뉴로 돌아갑니다.${NC}"
		return 2
	fi
	if [[ "$ok" == "y" || "$ok" == "Y" ]]; then
		return 0
	fi
	echo -e "\n${RED}❌ 중단합니다. 위 조건을 충족한 뒤 다시 실행하세요.${NC}"
	return 1
}

# [1] Deploy → Biz 반입 (SSH IP·계정·포트 입력 후 rsync, scp 와 동일 목적)
pipeline_step1_copy_deploy_to_biz() {
	local root="$1"
	local ssh_opts="${BIZ_SSH_EXTRA_OPTS:-}"
	local env_file="${root}/config/env.sh"
	if declare -f pipeline_env_resolve_env_file >/dev/null 2>&1; then
		env_file="$(pipeline_env_resolve_env_file "$root")"
	fi

	clear
	pipeline_print_wizard_banner

	echo -e "\n${CYAN}━━ [1] Deploy → Biz 파일/이미지 복사 ━━${NC}\n"
	echo -e "   [INFO] Deploy 서버 내 자동화 파일 및 검증 이미지를 Biz-cluster의 master 1번 서버의 /tmp/bqa 경로로 복사합니다.\n"

	local use_saved=0
	local local_tool_src local_images_src remote_root
	pipeline_step1_try_apply_saved_env "$root" use_saved local_tool_src local_images_src remote_root

	local def_host in_host ssh_host in_user in_port
	local _tool _img
	local user port target

	if [[ "$use_saved" -ne 1 ]]; then
		def_host="${BIZ_SSH_HOST:-}"
		read -r -p "   [1/5] Biz-cluster의 master 1번 서버 IP > " in_host
		ssh_host="${in_host:-$def_host}"
		if [[ -z "$ssh_host" ]]; then
			echo -e "${RED}❌ Biz-cluster의 master 1번 서버 IP가 필요합니다.${NC}"
			return 1
		fi
		export BIZ_SSH_HOST="$ssh_host"
		if declare -f pipeline_env_apply_key >/dev/null 2>&1; then
			pipeline_env_apply_key "$env_file" "BIZ_SSH_HOST" "$BIZ_SSH_HOST" || return 1
		fi

		read -r -p "   [2/5] Biz-cluster의 master 1번 서버의 user name [ex. ${BIZ_SSH_USER:-root}] > " in_user
		export BIZ_SSH_USER="${in_user:-${BIZ_SSH_USER:-root}}"
		if declare -f pipeline_env_apply_key >/dev/null 2>&1; then
			pipeline_env_apply_key "$env_file" "BIZ_SSH_USER" "$BIZ_SSH_USER" || return 1
		fi

		read -r -p "   [3/5] SSH 포트 [ex. ${BIZ_SSH_PORT:-22}] > " in_port
		export BIZ_SSH_PORT="${in_port:-${BIZ_SSH_PORT:-22}}"
		if declare -f pipeline_env_apply_key >/dev/null 2>&1; then
			pipeline_env_apply_key "$env_file" "BIZ_SSH_PORT" "$BIZ_SSH_PORT" || return 1
		fi
		echo ""

		read -r -p "   [4/5] Deploy 서버 내 자동화 tool의 tar/zip 파일이 위치한 경로 [ex. ${root}] > " _tool
		local_tool_src="${_tool:-${PIPELINE_LOCAL_TOOL_SRC:-$root}}"
		if declare -f pipeline_env_apply_key >/dev/null 2>&1; then
			pipeline_env_apply_key "$env_file" "PIPELINE_LOCAL_TOOL_SRC" "$local_tool_src" || return 1
		fi

		read -r -p "   [5/5] Deploy 서버 내 Docker·Helm 검증 이미지 파일(tar, tar.gz, zip)이 위치한 경로 [ex. ${local_tool_src}/config/images] > " _img
		local_images_src="${_img:-${PIPELINE_LOCAL_IMAGES_SRC:-${local_tool_src}}}"
		if declare -f pipeline_env_apply_key >/dev/null 2>&1; then
			pipeline_env_apply_key "$env_file" "PIPELINE_LOCAL_IMAGES_SRC" "$local_images_src" || return 1
		fi

		remote_root="${BIZ_TOOL_ROOT:-/tmp/bqa}"
		export BIZ_TOOL_ROOT="$remote_root"
		if declare -f pipeline_env_apply_key >/dev/null 2>&1; then
			pipeline_env_apply_key "$env_file" "BIZ_TOOL_ROOT" "$remote_root" || return 1
			if declare -f pipeline_env_print_saved_message >/dev/null 2>&1; then
				pipeline_env_print_saved_message
			fi
		fi
	fi

	user="$BIZ_SSH_USER"
	port="$BIZ_SSH_PORT"
	target="${user}@${BIZ_SSH_HOST}"

	echo -e "\n   → ${GREEN}Biz-cluster의 master 1번 서버의 ${remote_root}${NC} 경로로 선택한 파일을 복사합니다."
	read -r -p "    지금 파일을 위의 경로로 복사할까요? (y=실행 / N·Enter=사전 반입 완료 or 수동 복사 완료) > " do_copy
	if [[ "$do_copy" != "y" && "$do_copy" != "Y" ]]; then
		echo -e "\n   ${RED}❌ 반입 단계 건너뜁니다.(Biz-cluster 서버에 이미 반입되어 있거나 수동 복사 완료.)${NC}"
		sleep 2
		return 0
	fi

	if [[ ! -d "$local_tool_src" ]]; then
		echo -e "   ${RED}❌ 자동화 파일 경로가 없습니다: $local_tool_src${NC}"
		sleep 2
		return 1
	fi

	if ! command -v rsync >/dev/null 2>&1; then
		echo -e "   ${RED}❌ rsync 가 없습니다. 설치하거나 수동으로 scp를 이용하여 파일을 복사 해주세요.${NC}"
		sleep 2
		return 1
	fi

	local r_images="${remote_root}"
	local _img_ok=0

	if ! pipeline_select_and_rsync_archives "자동화 tool tar/zip 파일 선택" "$local_tool_src" "$remote_root" "$target" "$port" "$ssh_opts" 0 required; then
		sleep 2
		return 1
	fi

	if ! pipeline_select_and_rsync_docker_helm_archives "Docker·Helm 검증 이미지 파일" "$local_images_src" "$r_images" "$target" "$port" "$ssh_opts" optional; then
		sleep 2
		return 1
	fi
	[[ "${PIPELINE_LAST_ARCHIVE_COPIED:-0}" -gt 0 ]] && _img_ok=1

	if [[ "$_img_ok" -eq 0 ]]; then
		echo -e "   ${YELLOW}⚠️ Biz-cluster 서버로 복사할 Docker·Helm 이미지 파일이 없습니다.${NC}"
	fi

	echo -e "\n   ${GREEN}✅ [1] Deploy → Biz 반입 완료${NC}"

	sleep 2
	return 0
}

# [2] Biz: (1) 툴 tar 해제 → (2) 검증 묶음 tar 해제 → (3)(4) 묶음의 docker/·helm/ 를 툴의 config/images/ 로 mv
pipeline_step_extract_on_biz() {
	local root="$1"

	if ! pipeline_step1_copy_deploy_to_biz "$root"; then
		return 1
	fi

	clear
	pipeline_print_wizard_banner

	local remote_root="${BIZ_TOOL_ROOT:-$root}"
	local _tool_root_marker
	_tool_root_marker="$(printf '%q' "$remote_root/scripts/common/pipeline/pipeline.sh")"

	echo -e "\n${CYAN}━━ [2] Biz-cluster 서버 : 자동화 툴 & 검증 이미지 압축 해제 및 배치 ━━${NC}\n"
	echo -e "   [INFO] ${GREEN}Biz-cluster 서버의 ${remote_root}${NC} 아래 tar/zip 목록을 조회합니다. 해당 파일들을 압축해제한 후, 검증을 위한 파일구성을 진행합니다. \n"

	echo "   → Biz-cluster 서버에서 tar 목록 조회 중…"
	local list_out
	if ! list_out="$(pipeline_biz_fetch_remote_archive_list "$remote_root")"; then
		echo -e "   ${RED}❌ 압축파일 목록 조회 실패${NC}"
		sleep 2
		return 1
	fi
	PIPELINE_BIZ_REMOTE_ARCHIVES=()
	while IFS= read -r line; do
		[[ -n "$line" ]] && PIPELINE_BIZ_REMOTE_ARCHIVES+=("$line")
	done <<<"$list_out"

	local n="${#PIPELINE_BIZ_REMOTE_ARCHIVES[@]}"
	if [[ "$n" -eq 0 ]]; then
		echo -e "   ${YELLOW}⚠️ ${remote_root} 아래에 .tar/.zip/.tgz 가 없습니다. [1] 파일 반입 단계를 확인하세요.${NC}"
		sleep 2
		return 1
	fi

	echo -e "\n   ${CYAN}▼ Biz-cluster 서버 상 tar/zip 목록${NC}  ·  ${CYAN}총 ${n}개${NC}  (기준: ${remote_root})"
	echo ""
	local i rel
	for ((i = 0; i < n; i++)); do
		rel="${PIPELINE_BIZ_REMOTE_ARCHIVES[$i]#"${remote_root}/"}"
		[[ "$rel" == "${PIPELINE_BIZ_REMOTE_ARCHIVES[$i]}" ]] && rel="${PIPELINE_BIZ_REMOTE_ARCHIVES[$i]}"
		printf '      %2d.  %s\n' $((i + 1)) "$rel"
	done
	echo ""
	echo -e "   * 각각 단계별로 자동화 툴 / 검증 이미지 ${YELLOW}한 개${NC}의 번호만 입력하세요.\n     (0=파일 압축 해제 완료 또는 건너뜀)\n"

	local tool_idx bundle_idx
	while true; do
		read -r -p "   ➜ 자동화 툴 tar/zip 번호 : " tool_idx
		tool_idx="${tool_idx// /}"
		[[ -z "$tool_idx" ]] && tool_idx=0
		if [[ "$tool_idx" == "0" ]] || { [[ "$tool_idx" =~ ^[0-9]+$ ]] && (( tool_idx >= 1 && tool_idx <= n )); }; then
			break
		fi
		echo -e "   ${RED}❌ 0 또는 1~${n} 번호만 입력하세요.${NC}"
	done
	while true; do
		read -r -p "   ➜ 검증 이미지 묶음 tar/zip 번호 : " bundle_idx
		bundle_idx="${bundle_idx// /}"
		[[ -z "$bundle_idx" ]] && bundle_idx=0
		if [[ "$bundle_idx" == "0" ]] || { [[ "$bundle_idx" =~ ^[0-9]+$ ]] && (( bundle_idx >= 1 && bundle_idx <= n )); }; then
			break
		fi
		echo -e "   ${RED}❌ 0 또는 1~${n} 번호만 입력하세요.${NC}"
	done

	if [[ "$tool_idx" == "0" && "$bundle_idx" == "0" ]]; then
		if pipeline_biz_ssh_bash "test -f $_tool_root_marker"; then
			echo -e "\n   ${GREEN}ℹ️ 툴·검증 tar 모두 건너뜀 — ${remote_root} 에 자동화 툴이 이미 있는 것으로 확인되었습니다.${NC}"
		else
			echo -e "\n   ${YELLOW}ℹ️ 툴·검증 tar 압축 해제 단계를 건너뜁니다.${NC}"
			echo -e "\n   ${YELLOW}   (이후 [3] 등은 ${remote_root} 아래에 툴이 준비되어 있어야 합니다. 없으면 tar 번호를 다시 선택하세요.)${NC}"
		fi
		sleep 5
		return 0
	fi

	if [[ "$bundle_idx" != "0" && "$tool_idx" == "0" ]]; then
		if ! pipeline_biz_ssh_bash "test -f $_tool_root_marker"; then
			echo -e "   ${RED}❌ 검증 묶음만 풀려면 ${remote_root} 에 자동화 툴이 이미 풀려 있어야 합니다. 먼저 툴 tar 번호를 지정하세요.${NC}"
			return 1
		fi
	fi

	if [[ "$tool_idx" != "0" && "$bundle_idx" != "0" && "$tool_idx" == "$bundle_idx" ]]; then
		echo -e "   ${RED}❌ 자동화 툴 tar와 검증 묶음 tar는 서로 다른 번호를 지정하세요.${NC}"
		return 1
	fi

	local tool_path="NONE"
	local bundle_path="NONE"
	[[ "$tool_idx" != "0" ]] && tool_path="${PIPELINE_BIZ_REMOTE_ARCHIVES[$((tool_idx - 1))]}"
	[[ "$bundle_idx" != "0" ]] && bundle_path="${PIPELINE_BIZ_REMOTE_ARCHIVES[$((bundle_idx - 1))]}"

	echo -e "\n   → Biz-cluster 서버에서 tar / unzip 으로 파일 압축 해제…\n"
	if ! pipeline_biz_extract_archives_on_remote "$remote_root" "$tool_path" "$bundle_path" "0"; then
		echo -e "   ${RED}❌ [2] Biz-cluster 서버 압축 해제 실패${NC}"
		sleep 2
		return 1
	fi
	echo -e "   ${GREEN}✅ [2] Biz-cluster 서버 자동화 툴·검증 이미지 배치 완료${NC}"

	sleep 2
	return 0
}

# [3] Biz: Harbor docker / helm push (실행 범위는 사용자 선택)
pipeline_step_harbor_push() {
	local root="$1"

	clear
	pipeline_print_wizard_banner

	echo -e "\n${CYAN}━━ [3] Biz-cluster 서버 : Harbor에 docker, helm 이미지 push ━━${NC}"
	echo -e "\n   [INFO] Biz-cluster 서버에서 docker, helm 이미지를 Harbor에 push 합니다."
	
	if [[ -z "${BIZ_TOOL_ROOT:-}" ]]; then
		echo -e "\n   ${YELLOW}ℹ️ BIZ_TOOL_ROOT가 비어 있으면 Deploy의 PROJECT_ROOT와 동일 경로를 Biz에 두었다고 가정합니다.${NC}"
	fi
	local remote_proj
	if ! remote_proj="$(pipeline_biz_resolve_remote_project_for_deploy "$root")"; then
		return 1
	fi

	echo -e "\n   -- Deploy 서버에서 설정한 env.sh → Biz-cluster 서버의 ${remote_proj}/config/env.sh 로 복사 --"
	if ! pipeline_biz_scp_deploy_env_sh "$root" "$remote_proj"; then
		return 1
	fi

	sleep 3

	local qr
	qr="$(printf '%q' "$remote_proj")"

	local remote_prepare="cd $qr && set -a && source config/env.sh && set +a"
	local line_docker="${remote_prepare} && bash scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh"
	local line_helm="${remote_prepare} && bash scripts/biz-cluster-script/harbor-image-push/helm-push.sh"

	echo -e "\n  ${CYAN}━━ Harbor push 실행 범위를 선택하세요. ━━${NC}"
	echo "      1) Docker 이미지 push 만"
	echo "      2) Helm push 만"
	echo "      3) Docker 후 Helm (순서대로 모두)"
	echo "      0) 지금 단계 건너뛰기"
	echo ""
	local harbor_choice=""
	while true; do
		read -r -p "   ➜ 선택 (0~3) > " harbor_choice
		harbor_choice="${harbor_choice// /}"
		case "$harbor_choice" in
			0 | 1 | 2 | 3) break ;;
			*) echo -e "   ${RED}❌ 0, 1, 2, 3 중에서 선택하세요.${NC}" ;;
		esac
	done

	case "$harbor_choice" in
		0)
			echo -e "\n   ${YELLOW}ℹ️ [3] Harbor push 를 건너뜁니다.${NC}"
			sleep 2
			return 0
			;;
		1)
			echo -e "\n   → docker-image-push.sh"
			if ! pipeline_biz_ssh_bash_harbor_step "$line_docker"; then
				echo -e "   ${RED}❌ → docker 이미지 Harbor에 push 실패${NC}"
				sleep 2
				return 1
			fi
			;;
		2)
			echo -e "\n   → helm-push.sh"
			if ! pipeline_biz_ssh_bash_harbor_step "$line_helm"; then
				echo -e "   ${RED}❌ → helm Harbor에 push 실패${NC}"
				sleep 2
				return 1
			fi
			;;
		3)
			echo -e "\n   → docker-image-push.sh"
			if ! pipeline_biz_ssh_bash_harbor_step "$line_docker"; then
				echo -e "   ${RED}❌ → docker 이미지 Harbor에 push 실패${NC}"
				sleep 2
				return 1
			fi
			sleep 5
			echo -e "\n   → helm-push.sh"
			if ! pipeline_biz_ssh_bash_harbor_step "$line_helm"; then
				echo -e "   ${RED}❌ → helm Harbor에 push 실패${NC}"
				sleep 2
				return 1
			fi
			;;
	esac

	echo -e "\n   ${GREEN}✅ [3] Harbor Push 단계 완료${NC}\n"

	sleep 2
	return 0
}

#  Biz: post 스크립트 (Deploy 측 콘솔·SSH 스트림을 logs/pipeline 에 tee — Biz 서버의 logs/post 는 별도)
pipeline_step_post_script() {
	local root="$1"
	local post_script="$2"
	local ns="$3"

	if [[ -z "$post_script" ]]; then
		return 0
	fi
	local remote_proj
	if ! remote_proj="$(pipeline_biz_resolve_remote_project_for_deploy "$root")"; then
		return 1
	fi
	local qr
	qr="$(printf '%q' "$remote_proj")"
	local qns
	qns="$(printf '%q' "$ns")"
	local post_path="scripts/biz-cluster-script/biz-validate/${post_script}"
	local remote_line="cd $qr && set -a && source config/env.sh && set +a && bash $post_path $qns"

	local _post_log_active=0
	if declare -f init_logging >/dev/null 2>&1 && declare -f end_logging >/dev/null 2>&1; then
		local _pts="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
		local _post_base="${post_script%.sh}"
		_post_base="${_post_base//[^a-zA-Z0-9_.-]/_}"
		if init_logging "${root}/logs/pipeline/pipeline_post_${_post_base}_${_pts}.log" "Biz post: ${post_script} (ns=${ns})"; then
			_post_log_active=1
		fi
	fi

	echo -e "\n   ${CYAN}━━ Biz-cluster 서버 : 시나리오 별 POST 검증 ━━${NC}"
	echo -e "    ➜ $post_script $ns \n"
	if ! pipeline_biz_ssh_bash "$remote_line"; then
		if [[ "$_post_log_active" -eq 1 ]]; then
			end_logging
			echo -e "\n ${CYAN}ℹ️  Deploy 측 post 세션 로그: ${CURRENT_LOG_FILE}${NC}"
		fi
		echo -e "\n ${RED}❌ 시나리오 별 POST 검증 실패${NC}"
		return 1
	fi

	if [[ "$_post_log_active" -eq 1 ]]; then
		end_logging
		echo -e "\n ${CYAN}ℹ️  Deploy 측 post 세션 로그: ${CURRENT_LOG_FILE}${NC}"
	fi
	echo -e "\n ${GREEN}✅ 시나리오 별 POST 검증 완료${NC}"
	return 0
}

# Docker, Helm 이미지 ➜  Harbor push (precheck는 run_pipeline_wizard에서 선행)
_pipeline_wizard_run_pre3() {
	local root="$1"

	clear

	# Docker, Helm 이미지 ➜  Harbor push 만 콘솔 캡처 (API 시나리오는 메인 메뉴에서 수행하므로 init_logging 중첩 없음).
	_PIPELINE_PRE3_LOGGING_ACTIVE=0
	if declare -f init_logging >/dev/null 2>&1 && declare -f end_logging >/dev/null 2>&1; then
		local _pw_ts="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
		if init_logging "${root}/logs/pipeline/pipeline_${_pw_ts}.log" "Docker, Helm 이미지 ➜  Harbor push"; then
			_PIPELINE_PRE3_LOGGING_ACTIVE=1
		fi
	fi

	pipeline_print_wizard_banner
	echo -e "${CYAN}━━ 구간: Docker, Helm 이미지 ➜  Harbor push ━━${NC}\n"

	if ! pipeline_step_extract_on_biz "$root"; then
		_pipeline_pre3_logging_finalize
		read -rp "계속하려면 Enter..." _
		return 1
	fi

	if ! pipeline_step_harbor_push "$root"; then
		_pipeline_pre3_logging_finalize
		read -rp "계속하려면 Enter..." _
		return 1
	fi

	_pipeline_pre3_logging_finalize

	read -rp "계속하려면 Enter..." _
	return 0
}

# Biz post 검증만 (API 시나리오는 메인 메뉴에서 수행)
_pipeline_wizard_run_post_only() {
	local root="$1"

	clear
	pipeline_print_wizard_banner
	echo -e "\n${CYAN}━━ Biz-cluster 서버 : 시나리오 별 POST 검증 ━━${NC}"
	echo -e "\n   [INFO] Main Menu에서 API 시나리오(1~13)를 수행 후, 해당 시나리오 post 검증 스크립트 수행합니다.\n"
	echo -e "   ${YELLOW}ℹ️ 메인 메뉴의 시나리오 중 하나의 시나리오를 수행한 후, 해당 시나리오 post 검증 스크립트를 수행합니다.${NC}"
	echo -e "   ${YELLOW}ℹ️ 시나리오 번호가 없는 경우, POST 검증이 필요없거나 지원하지 않는 시나리오 입니다.${NC}\n"	

	echo -e "    [POST 검증 지원 시나리오] \n"
	echo -e "     ${LIGHT_BLUE}(1)${NC}  시나리오 1: 기본 리소스 생성 및 배포 자동화"
	echo -e "     ${LIGHT_BLUE}(2)${NC}  시나리오 2: 배치 잡 및 스케줄"
	echo -e "     ${LIGHT_BLUE}(3)${NC}  시나리오 3: 네트워크 검증"
	echo -e "     ${LIGHT_BLUE}(4)${NC}  시나리오 4: HPA 기반 오토스케일링 검증"
	echo -e "     ${LIGHT_BLUE}(5)${NC}  시나리오 5: VPA 기반 오토스케일링 검증"
	echo -e "     ${LIGHT_BLUE}(7)${NC}  시나리오 7: 서비스 메시 구성 및 연결 확인"
	echo -e "     ${LIGHT_BLUE}(10)${NC} 시나리오 10: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 \n"

	read -r -p "   ➜ 시나리오 번호 > " scen_num
	if [[ -z "$scen_num" ]]; then
		echo -e "${RED}❌ 시나리오 번호가 필요합니다.${NC}"
		read -rp "계속하려면 Enter..." _
		return 1
	fi

	local post_f
	post_f="$(get_scenario_post_script "$scen_num")"

	if [[ -z "${NAMESPACE:-}" ]]; then
		echo -e "   ${RED}❌ NAMESPACE 비어 있음 — env.sh 또는 102번 메뉴${NC}"
		read -rp "계속하려면 Enter..." _
		return 1
	fi

	echo -e "\n   ${GREEN}→ Biz post: ${post_f} (namespace: ${NAMESPACE})${NC}"
	if ! pipeline_step_post_script "$root" "$post_f" "$NAMESPACE"; then
		read -rp "계속하려면 Enter..." _
		return 1
	fi

	read -rp "계속하려면 Enter..." _
	return 0
}

run_pipeline_wizard() {
	local root="${PROJECT_ROOT:-$PIPELINE_PROJECT_ROOT}"
	if [[ -f "${root}/config/env.sh" ]]; then
		# shellcheck disable=SC1090
		source "${root}/config/env.sh"
		root="${PROJECT_ROOT:-$root}"
	fi

	clear
	pipeline_print_wizard_banner
	echo ""

	pipeline_precheck_confirm "$root"
	local _pre_ok=$?
	if [[ "$_pre_ok" -eq 2 ]]; then
		return 0
	fi
	if [[ "$_pre_ok" -ne 0 ]]; then
		read -rp "계속하려면 Enter..." _
		return 1
	fi

	while true; do
		echo -e "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"
		echo -e "${CYAN}통합 파이프라인 — 다음 단계를 선택하세요.${NC}\n"
		echo "  1) Docker, Helm 이미지 ➜  Harbor push"
		echo "  2) API Post 검증 — 메인 메뉴에서 API 시나리오 수행 후, 해당 시나리오 post 검증 스크립트 수행"
		echo "  3) 뒤로가기 — 메인 메뉴  (또는 0, b, B)"
		echo -e "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"
		read -r -p "➜ 선택 (1~3) > " _pw_phase
		case "$_pw_phase" in
			1)
				_pipeline_wizard_run_pre3 "$root"
				return $?
				;;
			2)
				_pipeline_wizard_run_post_only "$root"
				return $?
				;;
			3 | 0 | b | B)
				return 0
				;;
			*)
				echo -e "${RED}❌ 1, 2, 3 중에서 선택하세요.${NC}"
				;;
		esac
	done
}
