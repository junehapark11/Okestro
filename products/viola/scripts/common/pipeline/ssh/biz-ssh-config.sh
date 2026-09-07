#!/bin/bash
# Biz SSH — env 변수·ControlMaster 소켓·ssh config·rsync wrapper

# user@host 반환 (BIZ_SSH_HOST 필수)
pipeline_biz_ssh_target() {
	if [[ -z "${BIZ_SSH_HOST:-}" ]]; then
		echo -e "   ${RED:-}❌ BIZ_SSH_HOST 가 config/env.sh 에 설정되어 있지 않습니다.${NC:-}" >&2
		return 1
	fi
	printf '%s@%s' "${BIZ_SSH_USER:-root}" "$BIZ_SSH_HOST"
}

# ssh config Host 별칭 (viola-biz)
pipeline_biz_ssh_config_host() {
	printf 'viola-biz\n'
}

# ControlMaster 소켓 디렉터리 결정
pipeline_biz_ssh_resolve_control_dir() {
	local override="${1:-}"
	if [[ -n "$override" ]]; then
		printf '%s\n' "$override"
		return 0
	fi
	if [[ -n "${BIZ_SSH_CONTROL_DIR:-}" ]]; then
		printf '%s\n' "$BIZ_SSH_CONTROL_DIR"
		return 0
	fi
	printf '%s\n' "${TMPDIR:-/tmp}/viola-ssh-control"
}

# 현재 env 와 생성된 ssh config 일치 여부
_pipeline_biz_ssh_config_stamp() {
	printf '%s@%s:%s' "${BIZ_SSH_USER:-root}" "${BIZ_SSH_HOST}" "${BIZ_SSH_PORT:-22}"
}

# SSH config·rsync wrapper 생성
pipeline_biz_ssh_ensure_config() {
	local stamp
	[[ -n "${BIZ_SSH_HOST:-}" ]] || return 1
	stamp="$(_pipeline_biz_ssh_config_stamp)"
	if [[ "${PIPELINE_BIZ_SSH_CONFIG_STAMP:-}" != "$stamp" ]]; then
		unset PIPELINE_BIZ_SSH_MASTER_ACTIVE PIPELINE_BIZ_SSH_CONFIG_STAMP
	fi
	if [[ -n "${PIPELINE_BIZ_SSH_MASTER_ACTIVE:-}" \
		&& -n "${PIPELINE_BIZ_SSH_CONFIG_FILE:-}" && -f "${PIPELINE_BIZ_SSH_CONFIG_FILE}" \
		&& -n "${PIPELINE_BIZ_SSH_RSYNC_WRAPPER:-}" && -x "${PIPELINE_BIZ_SSH_RSYNC_WRAPPER}" \
		&& "${PIPELINE_BIZ_SSH_CONFIG_STAMP:-}" == "$stamp" ]]; then
		return 0
	fi

	local control_dir control_path cfg wrapper alias user port persist extra
	control_dir="$(pipeline_biz_ssh_resolve_control_dir)"
	export PIPELINE_BIZ_SSH_CONTROL_DIR="$control_dir"

	user="${BIZ_SSH_USER:-root}"
	port="${BIZ_SSH_PORT:-22}"
	persist="${PIPELINE_BIZ_SSH_CONTROL_PERSIST:-1800}"
	extra="${BIZ_SSH_EXTRA_OPTS:-}"
	alias="$(pipeline_biz_ssh_config_host)"

	control_path="${control_dir}/cm-${user}-${BIZ_SSH_HOST//./_}-${port}.sock"
	cfg="${control_dir}/viola-biz.sshconfig"
	wrapper="${control_dir}/rsync-ssh.sh"
	export PIPELINE_BIZ_SSH_CONTROL_PATH="$control_path"
	export PIPELINE_BIZ_SSH_CONFIG_FILE="$cfg"
	export PIPELINE_BIZ_SSH_RSYNC_WRAPPER="$wrapper"

	mkdir -p "$control_dir" || return 1
	chmod 700 "$control_dir" 2>/dev/null || true

	cat >"$cfg" <<EOF
Host ${alias}
  HostName ${BIZ_SSH_HOST}
  User ${user}
  Port ${port}
  ControlMaster auto
  ControlPath ${control_path}
  ControlPersist ${persist}
  ServerAliveInterval 30
  ServerAliveCountMax 3
EOF
	chmod 600 "$cfg" 2>/dev/null || true

	cat >"$wrapper" <<EOF
#!/bin/bash
exec ssh -F '${cfg}' ${extra} "\$@"
EOF
	chmod 700 "$wrapper"
	export PIPELINE_BIZ_SSH_CONFIG_STAMP="$stamp"
	return 0
}

# rsync/scp 대상 Host 별칭
pipeline_biz_ssh_rsync_target() {
	pipeline_biz_ssh_config_host
}

# ssh 옵션 문자열 (config 우선, $1=auto|master)
pipeline_biz_ssh_opts_resolved() {
	local mode="${1:-auto}"
	local base="${BIZ_SSH_EXTRA_OPTS:-}"
	local cfg="${PIPELINE_BIZ_SSH_CONFIG_FILE:-}"
	local control_path cm_master

	if [[ -n "$cfg" && -f "$cfg" ]]; then
		[[ -n "$base" ]] && printf '%s ' "$base"
		printf -- '-F %q' "$cfg"
		return 0
	fi

	control_path="${PIPELINE_BIZ_SSH_CONTROL_PATH:-}"
	if [[ -z "$control_path" ]]; then
		printf '%s' "$base"
		return 0
	fi
	cm_master="yes"
	[[ "$mode" == "auto" ]] && cm_master="auto"
	[[ -n "$base" ]] && printf '%s ' "$base"
	printf -- '-o ControlMaster=%s -o ControlPath=%s' "$cm_master" "$control_path"
}

# rsync -e 값 (wrapper 우선)
pipeline_biz_ssh_rsync_e() {
	if [[ -n "${PIPELINE_BIZ_SSH_RSYNC_WRAPPER:-}" && -x "${PIPELINE_BIZ_SSH_RSYNC_WRAPPER}" ]]; then
		printf '%s' "${PIPELINE_BIZ_SSH_RSYNC_WRAPPER}"
		return 0
	fi
	printf 'ssh %s -p %s' "$(pipeline_biz_ssh_opts_resolved)" "${BIZ_SSH_PORT:-22}"
}
