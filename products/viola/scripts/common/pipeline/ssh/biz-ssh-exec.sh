#!/bin/bash
# Biz SSH — 원격 bash 실행·stdin 스트리밍·scp

# ssh 실행 (config 우선, $1=추가 플래그)
_pipeline_biz_ssh_invoke() {
	local extra_flags="${1:-}"
	shift
	pipeline_biz_ssh_ensure_config 2>/dev/null || true

	local cfg alias extra target port ssh_opts
	if [[ -n "${PIPELINE_BIZ_SSH_CONFIG_FILE:-}" && -f "${PIPELINE_BIZ_SSH_CONFIG_FILE}" ]]; then
		cfg="${PIPELINE_BIZ_SSH_CONFIG_FILE}"
		alias="$(pipeline_biz_ssh_config_host)"
		extra="${BIZ_SSH_EXTRA_OPTS:-}"
		# shellcheck disable=SC2086
		ssh -F "$cfg" $extra $extra_flags "$alias" "$@"
		return $?
	fi

	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	ssh_opts="$(pipeline_biz_ssh_opts_resolved)"
	# shellcheck disable=SC2086
	ssh $ssh_opts $extra_flags -p "$port" "$target" "$@"
}

# 원격 bash -lc 한 줄 실행
pipeline_biz_ssh_bash() {
	_pipeline_biz_ssh_invoke "" "bash -lc $(printf '%q' "$1")"
}

# 원격 bash -lc + PTY(-tt)
pipeline_biz_ssh_bash_tty() {
	_pipeline_biz_ssh_invoke "-tt" "bash -lc $(printf '%q' "$1")"
}

# Harbor push용 TTY 선택 (FORCE_TTY=1 강제)
pipeline_biz_ssh_bash_harbor_step() {
	if [[ -t 0 ]] || [[ -n "${PIPELINE_BIZ_SSH_FORCE_TTY:-}" ]]; then
		pipeline_biz_ssh_bash_tty "$1"
	else
		pipeline_biz_ssh_bash "$1"
	fi
}

# 로컬 스크립트 → 원격 bash -s
pipeline_biz_ssh_bash_stdin() {
	local script_path="$1"
	shift
	[[ -f "$script_path" ]] || {
		echo -e "   ${RED:-}❌ 스크립트 없음: $script_path${NC:-}" >&2
		return 1
	}
	_pipeline_biz_ssh_invoke "" bash -s -- "$@" <"$script_path"
}

# 로컬 파일 → 원격 경로 scp
_pipeline_biz_scp_to_remote() {
	local local_file="$1" remote_path="$2"
	pipeline_biz_ssh_ensure_config 2>/dev/null || true

	local cfg alias extra target port ssh_opts
	if [[ -n "${PIPELINE_BIZ_SSH_CONFIG_FILE:-}" && -f "${PIPELINE_BIZ_SSH_CONFIG_FILE}" ]]; then
		cfg="${PIPELINE_BIZ_SSH_CONFIG_FILE}"
		alias="$(pipeline_biz_ssh_config_host)"
		extra="${BIZ_SSH_EXTRA_OPTS:-}"
		# shellcheck disable=SC2086
		scp -F "$cfg" $extra "$local_file" "${alias}:${remote_path}"
		return $?
	fi

	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	ssh_opts="$(pipeline_biz_ssh_opts_resolved)"
	# shellcheck disable=SC2086
	scp $ssh_opts -P "$port" "$local_file" "${target}:${remote_path}"
}

# Deploy env.sh → Biz config/env.sh
pipeline_biz_scp_deploy_env_sh() {
	local root="$1" remote_proj="$2"
	local env_file r_cfg

	env_file="$(pipeline_env_resolve_env_file "$root")"
	[[ -f "$env_file" ]] || {
		echo -e "   ${RED:-}❌ Deploy 측 env.sh 가 없습니다: $env_file${NC:-}" >&2
		return 1
	}
	command -v scp >/dev/null 2>&1 || {
		echo -e "   ${RED:-}❌ scp 가 없습니다.${NC:-}" >&2
		return 1
	}

	r_cfg="${remote_proj}/config"
	pipeline_biz_ssh_bash "mkdir -p $(printf '%q' "$r_cfg")" || return 1
	_pipeline_biz_scp_to_remote "$env_file" "${r_cfg}/env.sh" || {
		echo -e "   ${RED:-}❌ env.sh scp 실패${NC:-}" >&2
		return 1
	}
}
