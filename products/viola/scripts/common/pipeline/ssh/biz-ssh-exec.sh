#!/bin/bash
# Biz SSH — 원격 bash 실행·stdin 스크립트 스트리밍

# Biz SSH 한 줄 실행 (원격은 bash -lc)
pipeline_biz_ssh_bash() {
	local remote_line="$1"
	pipeline_biz_ssh_ensure_config 2>/dev/null || true
	local cfg alias extra target port ssh_opts
	if [[ -n "${PIPELINE_BIZ_SSH_CONFIG_FILE:-}" && -f "${PIPELINE_BIZ_SSH_CONFIG_FILE}" ]]; then
		cfg="${PIPELINE_BIZ_SSH_CONFIG_FILE}"
		alias="$(pipeline_biz_ssh_config_host)"
		extra="${BIZ_SSH_EXTRA_OPTS:-}"
		# shellcheck disable=SC2086
		ssh -F "$cfg" $extra "$alias" "bash -lc $(printf '%q' "$remote_line")"
		return $?
	fi
	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	ssh_opts="$(pipeline_biz_ssh_opts_resolved)"
	# shellcheck disable=SC2086
	ssh $ssh_opts -p "$port" "$target" "bash -lc $(printf '%q' "$remote_line")"
}

# Biz SSH + 원격 PTY(-tt). nerdctl/helm 스크립트의 read·Harbor 확인 화면에 필요.
# 로컬 stdin이 터미널이 아닐 때도 강제하려면 PIPELINE_BIZ_SSH_FORCE_TTY=1
pipeline_biz_ssh_bash_tty() {
	local remote_line="$1"
	pipeline_biz_ssh_ensure_config 2>/dev/null || true
	local cfg alias extra target port ssh_opts
	if [[ -n "${PIPELINE_BIZ_SSH_CONFIG_FILE:-}" && -f "${PIPELINE_BIZ_SSH_CONFIG_FILE}" ]]; then
		cfg="${PIPELINE_BIZ_SSH_CONFIG_FILE}"
		alias="$(pipeline_biz_ssh_config_host)"
		extra="${BIZ_SSH_EXTRA_OPTS:-}"
		# shellcheck disable=SC2086
		ssh -F "$cfg" $extra -tt "$alias" "bash -lc $(printf '%q' "$remote_line")"
		return $?
	fi
	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	ssh_opts="$(pipeline_biz_ssh_opts_resolved)"
	# shellcheck disable=SC2086
	ssh $ssh_opts -tt -p "$port" "$target" "bash -lc $(printf '%q' "$remote_line")"
}

# Harbor push용: 터미널에서 파이프라인 돌리면 원격도 대화형, CI·리다이렉트면 비TTY 유지
pipeline_biz_ssh_bash_harbor_step() {
	local remote_line="$1"
	if [[ -t 0 ]] || [[ -n "${PIPELINE_BIZ_SSH_FORCE_TTY:-}" ]]; then
		pipeline_biz_ssh_bash_tty "$remote_line"
	else
		pipeline_biz_ssh_bash "$remote_line"
	fi
}

# 로컬 스크립트를 stdin 으로 원격 bash -s 실행 ($1=스크립트 경로, 이후=원격 인자)
pipeline_biz_ssh_bash_stdin() {
	local script_path="$1"
	shift
	[[ -f "$script_path" ]] || {
		echo -e "   ${RED:-}❌ 스크립트 없음: $script_path${NC:-}" >&2
		return 1
	}
	pipeline_biz_ssh_ensure_config 2>/dev/null || true
	if [[ -n "${PIPELINE_BIZ_SSH_CONFIG_FILE:-}" && -f "${PIPELINE_BIZ_SSH_CONFIG_FILE}" ]]; then
		local cfg alias extra
		cfg="${PIPELINE_BIZ_SSH_CONFIG_FILE}"
		alias="$(pipeline_biz_ssh_config_host)"
		extra="${BIZ_SSH_EXTRA_OPTS:-}"
		# shellcheck disable=SC2086
		ssh -F "$cfg" $extra "$alias" bash -s -- "$@" <"$script_path"
		return $?
	fi
	local target port ssh_opts
	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	ssh_opts="$(pipeline_biz_ssh_opts_resolved)"
	# shellcheck disable=SC2086
	ssh $ssh_opts -p "$port" "$target" bash -s -- "$@" <"$script_path"
}
