#!/bin/bash
# Biz SSH — config/env.sh 변수·ControlMaster 소켓·ssh config·rsync wrapper

# Biz SSH: user@host (실패 시 메시지)
pipeline_biz_ssh_target() {
	if [[ -z "${BIZ_SSH_HOST:-}" ]]; then
		echo -e "   ${RED:-}❌ BIZ_SSH_HOST 가 config/env.sh 에 설정되어 있지 않습니다.${NC:-}" >&2
		return 1
	fi
	printf '%s@%s' "${BIZ_SSH_USER:-root}" "$BIZ_SSH_HOST"
}

# ssh config Host 별칭 — rsync·scp 가 user@host 대신 사용 (ControlPath 해시 불일치 방지)
pipeline_biz_ssh_config_host() {
	printf 'viola-biz\n'
}

# ControlMaster 소켓 파일 (고정 경로 — %C 미사용, rsync 와 master 가 동일 소켓)
pipeline_biz_ssh_control_socket_path() {
	local control_dir user host port
	control_dir="${PIPELINE_BIZ_SSH_CONTROL_DIR:-$(pipeline_biz_ssh_resolve_control_dir)}"
	user="${BIZ_SSH_USER:-root}"
	host="${BIZ_SSH_HOST:?}"
	port="${BIZ_SSH_PORT:-22}"
	printf '%s/cm-%s-%s-%s.sock' "$control_dir" "$user" "${host//./_}" "$port"
}

pipeline_biz_ssh_config_file_path() {
	local control_dir="${PIPELINE_BIZ_SSH_CONTROL_DIR:-$(pipeline_biz_ssh_resolve_control_dir)}"
	printf '%s/viola-biz.sshconfig\n' "$control_dir"
}

pipeline_biz_ssh_rsync_wrapper_path() {
	local control_dir="${PIPELINE_BIZ_SSH_CONTROL_DIR:-$(pipeline_biz_ssh_resolve_control_dir)}"
	printf '%s/rsync-ssh.sh\n' "$control_dir"
}

# SSH config + rsync wrapper 생성 (session_open 직전 1회)
pipeline_biz_ssh_ensure_config() {
	[[ -n "${BIZ_SSH_HOST:-}" ]] || return 1
	if [[ -n "${PIPELINE_BIZ_SSH_MASTER_ACTIVE:-}" \
		&& -n "${PIPELINE_BIZ_SSH_CONFIG_FILE:-}" && -f "${PIPELINE_BIZ_SSH_CONFIG_FILE}" \
		&& -n "${PIPELINE_BIZ_SSH_RSYNC_WRAPPER:-}" && -x "${PIPELINE_BIZ_SSH_RSYNC_WRAPPER}" ]]; then
		return 0
	fi
	local control_dir control_path persist cfg wrapper alias user port extra
	control_dir="$(pipeline_biz_ssh_resolve_control_dir)"
	export PIPELINE_BIZ_SSH_CONTROL_DIR="$control_dir"
	control_path="$(pipeline_biz_ssh_control_socket_path)"
	export PIPELINE_BIZ_SSH_CONTROL_PATH="$control_path"
	cfg="$(pipeline_biz_ssh_config_file_path)"
	export PIPELINE_BIZ_SSH_CONFIG_FILE="$cfg"
	wrapper="$(pipeline_biz_ssh_rsync_wrapper_path)"
	export PIPELINE_BIZ_SSH_RSYNC_WRAPPER="$wrapper"
	alias="$(pipeline_biz_ssh_config_host)"
	user="${BIZ_SSH_USER:-root}"
	port="${BIZ_SSH_PORT:-22}"
	persist="${PIPELINE_BIZ_SSH_CONTROL_PERSIST:-1800}"
	extra="${BIZ_SSH_EXTRA_OPTS:-}"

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
EOF
	chmod 600 "$cfg" 2>/dev/null || true

	cat >"$wrapper" <<EOF
#!/bin/bash
exec ssh -F '${cfg}' ${extra} "\$@"
EOF
	chmod 700 "$wrapper"
	return 0
}

# rsync/scp 대상 — config Host 별칭 (viola-biz:path)
pipeline_biz_ssh_rsync_target() {
	pipeline_biz_ssh_config_host
}

# ControlMaster 소켓 디렉터리 — config/env.sh 의 BIZ_SSH_CONTROL_DIR 우선 ($1=일회성 override)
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

pipeline_biz_ssh_default_control_dir() {
	pipeline_biz_ssh_resolve_control_dir
}

# $1=auto|master — ssh -F config 또는 ControlPath CLI
pipeline_biz_ssh_opts_resolved() {
	local mode="${1:-auto}"
	local base="${BIZ_SSH_EXTRA_OPTS:-}"
	local cfg="${PIPELINE_BIZ_SSH_CONFIG_FILE:-}"
	if [[ -n "$cfg" && -f "$cfg" ]]; then
		if [[ -n "$base" ]]; then
			printf '%s -F %q' "$base" "$cfg"
		else
			printf '-F %q' "$cfg"
		fi
		return 0
	fi
	local control_path="${PIPELINE_BIZ_SSH_CONTROL_PATH:-}"
	if [[ -z "$control_path" ]]; then
		printf '%s' "$base"
		return 0
	fi
	local cm_master="yes"
	[[ "$mode" == "auto" ]] && cm_master="auto"
	if [[ -n "$base" ]]; then
		printf '%s -o ControlMaster=%s -o ControlPath=%s' "$base" "$cm_master" "$control_path"
	else
		printf '%s -o ControlMaster=%s -o ControlPath=%s' "" "$cm_master" "$control_path"
	fi
}

# rsync -e 용 wrapper 경로 (없으면 ssh 옵션 문자열)
pipeline_biz_ssh_rsync_e() {
	if [[ -n "${PIPELINE_BIZ_SSH_RSYNC_WRAPPER:-}" && -x "${PIPELINE_BIZ_SSH_RSYNC_WRAPPER}" ]]; then
		printf '%s' "${PIPELINE_BIZ_SSH_RSYNC_WRAPPER}"
		return 0
	fi
	pipeline_biz_ssh_opts_for_rsync_legacy
}

pipeline_biz_ssh_opts_for_rsync_legacy() {
	local port="${BIZ_SSH_PORT:-22}"
	printf 'ssh %s -p %s' "$(pipeline_biz_ssh_opts_resolved)" "$port"
}

pipeline_biz_ssh_opts_for_rsync() {
	pipeline_biz_ssh_rsync_e
}
