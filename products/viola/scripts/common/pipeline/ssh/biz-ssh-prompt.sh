#!/bin/bash
# Biz SSH — 대화형 설정 입력 (config/env.sh 저장)

# 잘못된 입력 안내·프롬프트 줄 삭제
_pb_prompt_reprompt() {
	if declare -f _pl_reprompt_clear >/dev/null 2>&1; then
		_pl_reprompt_clear
		return 0
	fi
	sleep 1
	printf '\033[1A\033[2K\033[1A\033[2K'
}

# 좌우 공백 제거
_pb_prompt_trim() {
	local s="${1:-}"
	s="${s#"${s%%[![:space:]]*}"}"
	s="${s%"${s##*[![:space:]]}"}"
	printf '%s' "$s"
}

# SSH 확정 안내·세션 오픈
_pb_prompt_confirm_and_session() {
	local mode="$1" control_dir="${2:-}" show_saved="${3:-0}"
	[[ "$show_saved" == "1" && "$mode" != "input_only" ]] && pipeline_env_print_saved_message
	echo -e "✅ SSH 설정 : ${BIZ_SSH_USER}@${BIZ_SSH_HOST}:${BIZ_SSH_PORT}"
	[[ -n "${PIPELINE_LOCAL_TOOL_SRC:-}" ]] && echo -e "✅ PIPELINE_LOCAL_TOOL_SRC : ${PIPELINE_LOCAL_TOOL_SRC}"
	[[ -n "${BIZ_TOOL_ROOT:-}" ]] && echo -e "✅ BIZ_TOOL_ROOT : ${BIZ_TOOL_ROOT}"
	echo ""
	if [[ "$mode" != "input_only" ]]; then
		pipeline_biz_ssh_open_session_after_settings "$control_dir" || true
		echo ""
	fi
}

# Biz-cluster SSH 설정 요약
pipeline_env_print_biz_ssh_settings() {
	echo -e "${CYAN:-}🔹 Biz-cluster SSH 정보 (config/env.sh)${NC:-}"
	echo ""
	echo -e "   BIZ_SSH_HOST=$(pipeline_env_fmt_value "${BIZ_SSH_HOST:-}")"
	echo "   BIZ_SSH_USER=${BIZ_SSH_USER:-root}"
	echo "   BIZ_SSH_PORT=${BIZ_SSH_PORT:-22}"
	echo -e "   BIZ_TOOL_ROOT=$(pipeline_env_fmt_value "${BIZ_TOOL_ROOT:-}")"
	echo -e "   PIPELINE_LOCAL_TOOL_SRC=$(pipeline_env_fmt_value "${PIPELINE_LOCAL_TOOL_SRC:-}")"
	echo ""
}

# Biz SSH 설정 입력·저장 ($2=input_only|빈값)
pipeline_prompt_biz_ssh_settings() {
	local root="${1:-${PROJECT_ROOT:-${PIPELINE_PROJECT_ROOT:-}}}"
	local mode="${2:-}"
	local ssh_control_dir="${3:-}"
	local env_file in_host in_user in_port ssh_host host_prompt _reuse use_saved=0
	local local_tool_src="" remote_root=""

	[[ -n "$root" ]] || {
		echo -e "${RED:-}❌ PROJECT_ROOT 가 비어 있습니다.${NC:-}" >&2
		return 1
	}
	env_file="$(pipeline_env_resolve_env_file "$root")"
	if [[ -f "$env_file" ]]; then
		# shellcheck disable=SC1090
		source "$env_file"
	fi

	echo ""
	ui_divider light section 2>/dev/null || true
	echo ""
	if [[ "$mode" != "input_only" ]]; then
		echo -e "${CYAN:-}Biz-cluster SSH 연결 정보${NC:-}"
		echo ""
	fi
	pipeline_env_print_biz_ssh_settings

	# 저장값 재사용 여부
	if [[ "$mode" != "input_only" && -n "${BIZ_SSH_HOST:-}" ]]; then
		echo -e "   ${CYAN:-}[1]${NC:-} 현재 설정 사용"
		echo -e "   ${CYAN:-}[2]${NC:-} 재설정"
		echo -e "   ${CYAN:-}[q]${NC:-} 취소"
		echo ""
		while true; do
			read -r -p "선택 (1 / 2 / Enter=1 / q) > " _reuse
			_reuse="$(_pb_prompt_trim "${_reuse:-}")"
			_reuse="${_reuse:-1}"
			case "$_reuse" in
				1) use_saved=1; break ;;
				2) use_saved=0; break ;;
				q | Q)
					echo ""
					echo -e "${YELLOW:-}⚠️ SSH 연결 정보 입력을 취소했습니다.${NC:-}"
					echo ""
					return 2
					;;
				*)
					echo -e "${YELLOW:-}⚠️ 1, 2 또는 q 중에서 선택하세요.${NC:-}"
					_pb_prompt_reprompt
					;;
			esac
		done
		echo ""
	fi

	if [[ "$use_saved" -eq 1 ]]; then
		export BIZ_SSH_USER="${BIZ_SSH_USER:-root}"
		export BIZ_SSH_PORT="${BIZ_SSH_PORT:-22}"
		# Post·일괄: 저장 경로가 비어 있으면 [i]와 동일하게 경로 입력
		if [[ "$mode" != "input_only" ]] && declare -f pipeline_step1_ensure_copy_paths >/dev/null 2>&1; then
			local_tool_src="$(pipeline_env_local_tool_src_value)"
			remote_root="${BIZ_TOOL_ROOT:-}"
			pipeline_step1_ensure_copy_paths "$root" "$env_file" local_tool_src remote_root || return 1
		fi
		_pb_prompt_confirm_and_session "$mode" "$ssh_control_dir" 0
		return 0
	fi

	# Host
	if [[ "$mode" == "input_only" ]]; then
		if [[ -n "${BIZ_SSH_HOST:-}" ]]; then
			host_prompt="[1/5] Biz-cluster의 Master 1 서버 IP (Enter=현재: ${BIZ_SSH_HOST}) > "
		else
			host_prompt="[1/5] Biz-cluster의 Master 1 서버 IP > "
		fi
	else
		host_prompt="Biz-cluster의 Master 1 서버 IP > "
	fi
	while true; do
		read -r -p "$host_prompt" in_host
		ssh_host="$(_pb_prompt_trim "${in_host:-${BIZ_SSH_HOST:-}}")"
		[[ -n "$ssh_host" ]] && break
		echo -e "${YELLOW:-}⚠️ IP를 입력하세요.${NC:-}"
		_pb_prompt_reprompt
	done
	export BIZ_SSH_HOST="$ssh_host"
	pipeline_env_apply_key "$env_file" "BIZ_SSH_HOST" "$BIZ_SSH_HOST" || return 1

	# User
	if [[ "$mode" == "input_only" ]]; then
		read -r -p "[2/5] Biz-cluster의 Master 1 서버의 SSH 사용자 (Enter=현재: ${BIZ_SSH_USER:-root}) > " in_user
	else
		read -r -p "Biz-cluster의 Master 1 서버의 SSH 사용자 (예: ${BIZ_SSH_USER:-root}) > " in_user
	fi
	in_user="$(_pb_prompt_trim "${in_user:-}")"
	export BIZ_SSH_USER="${in_user:-${BIZ_SSH_USER:-root}}"
	pipeline_env_apply_key "$env_file" "BIZ_SSH_USER" "$BIZ_SSH_USER" || return 1

	# Port
	if [[ "$mode" == "input_only" ]]; then
		read -r -p "[3/5] SSH 포트 (Enter=현재: ${BIZ_SSH_PORT:-22}) > " in_port
	else
		read -r -p "SSH 포트 (예: ${BIZ_SSH_PORT:-22}) > " in_port
	fi
	in_port="$(_pb_prompt_trim "${in_port:-}")"
	export BIZ_SSH_PORT="${in_port:-${BIZ_SSH_PORT:-22}}"
	pipeline_env_apply_key "$env_file" "BIZ_SSH_PORT" "$BIZ_SSH_PORT" || return 1

	# Post·일괄 재설정: [i]와 같이 Deploy 경로·BIZ_TOOL_ROOT 까지 입력
	# input_only([i])는 repo.sh 가 pipeline_step1_ensure_copy_paths 를 이어서 호출
	if [[ "$mode" != "input_only" ]] && declare -f pipeline_step1_ensure_copy_paths >/dev/null 2>&1; then
		local_tool_src="$(pipeline_env_local_tool_src_value)"
		remote_root="${BIZ_TOOL_ROOT:-}"
		pipeline_step1_ensure_copy_paths "$root" "$env_file" local_tool_src remote_root 1 || return 1
		_pb_prompt_confirm_and_session "$mode" "$ssh_control_dir" 0
		return 0
	fi

	_pb_prompt_confirm_and_session "$mode" "$ssh_control_dir" 1
	return 0
}
