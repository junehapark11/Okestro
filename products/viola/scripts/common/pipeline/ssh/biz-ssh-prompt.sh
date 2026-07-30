#!/bin/bash
# Biz SSH — 대화형 설정 입력 (config/env.sh 저장)

# Biz-cluster SSH 만 표시 (일괄 생성·post 등)
pipeline_env_print_biz_ssh_settings() {
	echo -e "   ${CYAN:-}── Biz-cluster SSH (config/env.sh) ──${NC:-}"
	echo "   BIZ_SSH_HOST=${BIZ_SSH_HOST:-<비어 있음>}"
	echo "   BIZ_SSH_USER=${BIZ_SSH_USER:-root}"
	echo "   BIZ_SSH_PORT=${BIZ_SSH_PORT:-22}"
	echo ""
}

# $1=viola PROJECT_ROOT
# $2=모드 — 비우면 (1)유지/(2)재입력 포함 전체 UI / input_only = IP·user·port 입력만 (step1 재입력 시)
# $3=ControlMaster 소켓 디렉터리 override(선택)
pipeline_prompt_biz_ssh_settings() {
	local root="${1:-${PROJECT_ROOT:-${PIPELINE_PROJECT_ROOT:-}}}"
	local mode="${2:-}"
	local ssh_control_dir="${3:-}"
	local env_file in_host in_user in_port ssh_host _reuse use_saved=0

	[[ -n "$root" ]] || {
		echo -e "${RED:-}❌ PROJECT_ROOT 가 비어 있습니다.${NC:-}" >&2
		return 1
	}
	env_file="$(pipeline_env_resolve_env_file "$root")"
	if [[ -f "$env_file" ]]; then
		# shellcheck disable=SC1090
		source "$env_file"
	fi

	if [[ "$mode" != "input_only" ]]; then
		echo ""
		ui_divider thin 2>/dev/null || echo "----------------------------------------------------------------"
		echo -e "${CYAN:-}Biz-cluster SSH 연결 정보${NC:-}"
		ui_divider thin 2>/dev/null || true
		echo ""
	fi

	pipeline_env_print_biz_ssh_settings

	if [[ "$mode" == "input_only" ]]; then
		use_saved=0
	elif [[ -n "${BIZ_SSH_HOST:-}" ]]; then
		echo -e "   ${YELLOW:-}[설정]${NC:-} (1) ${GREEN:-}config/env.sh${NC:-} 에 저장된 SSH 값 그대로 사용"
		echo "          (2) 다시 입력"
		echo "   ---------------------------------------------------------------"
		read -r -p "   선택 [1/2, 기본 1] > " _reuse
		_reuse="${_reuse:-1}"
		[[ "$_reuse" != "2" ]] && use_saved=1
		echo ""
	fi

	if [[ "$use_saved" -eq 1 ]]; then
		export BIZ_SSH_USER="${BIZ_SSH_USER:-root}"
		export BIZ_SSH_PORT="${BIZ_SSH_PORT:-22}"
		echo -e "   ${GREEN:-}→ 저장된 SSH 설정 사용: ${BIZ_SSH_USER}@${BIZ_SSH_HOST}:${BIZ_SSH_PORT}${NC:-}"
		echo ""
		if [[ "$mode" != "input_only" ]]; then
			pipeline_biz_ssh_open_session_after_settings "$ssh_control_dir" || true
		fi
		return 0
	fi

	if [[ "$mode" == "input_only" ]]; then
		read -r -p "   [1/5] Biz-cluster의 master 1번 서버 IP > " in_host
	else
		read -r -p "   Biz-cluster master 서버 IP > " in_host
	fi
	ssh_host="${in_host:-${BIZ_SSH_HOST:-}}"
	if [[ -z "${ssh_host// }" ]]; then
		echo -e "${RED:-}❌ BIZ_SSH_HOST(IP) 가 필요합니다.${NC:-}" >&2
		return 1
	fi
	export BIZ_SSH_HOST="$ssh_host"
	pipeline_env_apply_key "$env_file" "BIZ_SSH_HOST" "$BIZ_SSH_HOST" || return 1

	if [[ "$mode" == "input_only" ]]; then
		read -r -p "   [2/5] Biz-cluster의 master 1번 서버의 user name [ex. ${BIZ_SSH_USER:-root}] > " in_user
	else
		read -r -p "   SSH user name [Enter=${BIZ_SSH_USER:-root}] > " in_user
	fi
	export BIZ_SSH_USER="${in_user:-${BIZ_SSH_USER:-root}}"
	pipeline_env_apply_key "$env_file" "BIZ_SSH_USER" "$BIZ_SSH_USER" || return 1

	if [[ "$mode" == "input_only" ]]; then
		read -r -p "   [3/5] SSH 포트 [ex. ${BIZ_SSH_PORT:-22}] > " in_port
	else
		read -r -p "   SSH 포트 [Enter=${BIZ_SSH_PORT:-22}] > " in_port
	fi
	export BIZ_SSH_PORT="${in_port:-${BIZ_SSH_PORT:-22}}"
	pipeline_env_apply_key "$env_file" "BIZ_SSH_PORT" "$BIZ_SSH_PORT" || return 1

	if [[ "$mode" != "input_only" ]]; then
		pipeline_env_print_saved_message
	fi
	echo -e "   ${GREEN:-}→ SSH 설정: ${BIZ_SSH_USER}@${BIZ_SSH_HOST}:${BIZ_SSH_PORT}${NC:-}"
	echo ""
	if [[ "$mode" != "input_only" ]]; then
		pipeline_biz_ssh_open_session_after_settings "$ssh_control_dir" || true
	fi
	return 0
}
