#!/bin/bash
# Biz SSH — scp

# Deploy config/env.sh → Biz 자동화 툴 config/env.sh (scp)
pipeline_biz_scp_deploy_env_sh() {
	local root="$1"
	local remote_proj="$2"
	local env_file="${root}/config/env.sh"
	env_file="$(pipeline_env_resolve_env_file "$root")"
	if [[ ! -f "$env_file" ]]; then
		echo -e "   ${RED:-}❌ Deploy 측 env.sh 가 없습니다: $env_file${NC:-}" >&2
		return 1
	fi
	if ! command -v scp >/dev/null 2>&1; then
		echo -e "   ${RED:-}❌ scp 가 없습니다.${NC:-}" >&2
		return 1
	fi
	local target port ssh_opts r_cfg
	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	pipeline_biz_ssh_ensure_config 2>/dev/null || true
	r_cfg="${remote_proj}/config"
	pipeline_biz_ssh_bash "mkdir -p $(printf '%q' "$r_cfg")" || return 1
	echo "   → scp: $(basename "$env_file")  →  ${r_cfg}/"
	if [[ -n "${PIPELINE_BIZ_SSH_CONFIG_FILE:-}" && -f "${PIPELINE_BIZ_SSH_CONFIG_FILE}" ]]; then
		local cfg alias extra
		cfg="${PIPELINE_BIZ_SSH_CONFIG_FILE}"
		alias="$(pipeline_biz_ssh_config_host)"
		extra="${BIZ_SSH_EXTRA_OPTS:-}"
		# shellcheck disable=SC2086
		scp -F "$cfg" $extra "$env_file" "${alias}:${r_cfg}/env.sh" || {
			echo -e "   ${RED:-}❌ env.sh scp 실패${NC:-}" >&2
			return 1
		}
		return 0
	fi
	ssh_opts="$(pipeline_biz_ssh_opts_resolved)"
	# shellcheck disable=SC2086
	scp $ssh_opts -P "$port" "$env_file" "${target}:${r_cfg}/env.sh" || {
		echo -e "   ${RED:-}❌ env.sh scp 실패${NC:-}" >&2
		return 1
	}
}
