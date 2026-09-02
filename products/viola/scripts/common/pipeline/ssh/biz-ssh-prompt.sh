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

# 프롬프트 줄 출력 후 입력 (tee 로그에서도 단계별 줄바꿈 유지)
_pb_prompt_read_line() {
	_pipeline_prompt_read_line "$1" "$2"
}

# SSH 확정 안내·세션 오픈
_pb_prompt_confirm_and_session() {
	local mode="$1" control_dir="${2:-}" show_saved="${3:-0}"
	[[ "$show_saved" == "1" && "$mode" != "input_only" ]] && pipeline_env_print_saved_message
	if [[ "$mode" != "input_only" ]]; then
		pipeline_biz_ssh_open_session_after_settings "$control_dir" || return 1
	fi
	return 0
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

# [1/5]~[5/5] SSH·경로 입력 ([i] 직접 입력·post/일괄 재설정 공통)
_pb_prompt_enter_all_settings() {
	local root="$1"
	local env_file="$2"
	local in_host in_user in_port ssh_host host_prompt
	local local_tool_src="" remote_root=""

	ui_divider light section 2>/dev/null || true
	echo ""
	pipeline_env_print_biz_ssh_settings

	if [[ -n "${BIZ_SSH_HOST:-}" ]]; then
		host_prompt="   [1/5] Biz-cluster Master 1 서버 IP (Enter=현재: ${BIZ_SSH_HOST}) > "
	else
		host_prompt="   [1/5] Biz-cluster Master 1 서버 IP > "
	fi
	while true; do
		_pb_prompt_read_line "$host_prompt" in_host
		ssh_host="$(_pb_prompt_trim "${in_host:-${BIZ_SSH_HOST:-}}")"
		[[ -n "$ssh_host" ]] && break
		echo -e "${YELLOW:-}⚠️ IP를 입력하세요.${NC:-}"
		_pb_prompt_reprompt
	done
	export BIZ_SSH_HOST="$ssh_host"
	pipeline_env_apply_key "$env_file" "BIZ_SSH_HOST" "$BIZ_SSH_HOST" || return 1

	_pb_prompt_read_line "   [2/5] SSH 사용자 (Enter=현재: ${BIZ_SSH_USER:-root}) > " in_user
	in_user="$(_pb_prompt_trim "${in_user:-}")"
	export BIZ_SSH_USER="${in_user:-${BIZ_SSH_USER:-root}}"
	pipeline_env_apply_key "$env_file" "BIZ_SSH_USER" "$BIZ_SSH_USER" || return 1

	_pb_prompt_read_line "   [3/5] SSH 포트 (Enter=현재: ${BIZ_SSH_PORT:-22}) > " in_port
	in_port="$(_pb_prompt_trim "${in_port:-}")"
	export BIZ_SSH_PORT="${in_port:-${BIZ_SSH_PORT:-22}}"
	pipeline_env_apply_key "$env_file" "BIZ_SSH_PORT" "$BIZ_SSH_PORT" || return 1

	if declare -f pipeline_step1_ensure_copy_paths >/dev/null 2>&1; then
		local_tool_src="$(pipeline_env_local_tool_src_value)"
		remote_root="${BIZ_TOOL_ROOT:-}"
		pipeline_step1_ensure_copy_paths "$root" "$env_file" local_tool_src remote_root 1 || return 1
	fi
	return 0
}

# Biz SSH 설정 입력·저장 ($2=input_only|빈값, $4=back_label, $5=back_on_b: back|skip)
pipeline_prompt_biz_ssh_settings() {
	local root="${1:-${PROJECT_ROOT:-${PIPELINE_PROJECT_ROOT:-}}}"
	local mode="${2:-}"
	local ssh_control_dir="${3:-}"
	local back_label="${4:-뒤로가기}"
	local back_on_b="${5:-back}"
	local env_file use_saved=0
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

	if [[ "$mode" == "input_only" ]]; then
		_pb_prompt_enter_all_settings "$root" "$env_file" || return 1
		return 0
	fi

	# Post·일괄: [i] 와 동일 — 현재 설정 / 직접 입력 / [b] (상황별 문구)
	if declare -f pipeline_step1_try_apply_saved_env >/dev/null 2>&1; then
		pipeline_step1_try_apply_saved_env "$root" use_saved local_tool_src remote_root "$back_label" "$back_on_b" || return $?
	else
		use_saved=0
	fi

	if [[ "$use_saved" -ne 1 ]]; then
		_pb_prompt_enter_all_settings "$root" "$env_file" || return 1
	else
		_pl_normalize_biz_ssh_env
		# 직접 입력 시 apply_key 로 갱신되던 config·소켓 경로를 env 기준으로 재생성
		unset PIPELINE_BIZ_SSH_MASTER_ACTIVE PIPELINE_BIZ_SSH_CONFIG_STAMP \
			PIPELINE_BIZ_SSH_CONFIG_FILE PIPELINE_BIZ_SSH_CONTROL_PATH PIPELINE_BIZ_SSH_RSYNC_WRAPPER
		if declare -f pipeline_step1_ensure_copy_paths >/dev/null 2>&1; then
			pipeline_step1_ensure_copy_paths "$root" "$env_file" local_tool_src remote_root || return 1
		fi
	fi

	_pb_prompt_confirm_and_session "$mode" "$ssh_control_dir" 0 || return 1
}
