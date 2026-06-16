#!/bin/bash
# Biz SSH — ControlMaster 세션 열기·닫기

# Biz SSH ControlMaster — 최초 1회 인증(비밀번호·키) 후 동일 세션 재사용
pipeline_biz_ssh_master_open() {
	local target port control_dir control_path persist extra cfg alias
	[[ -n "${PIPELINE_BIZ_SSH_MASTER_ACTIVE:-}" ]] && return 0
	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	control_dir="${PIPELINE_BIZ_SSH_CONTROL_DIR:-$(pipeline_biz_ssh_resolve_control_dir)}"
	export PIPELINE_BIZ_SSH_CONTROL_DIR="$control_dir"
	if ! pipeline_biz_ssh_ensure_config; then
		echo -e "   ${RED:-}❌ SSH config 생성 실패${NC:-}" >&2
		return 1
	fi
	control_path="${PIPELINE_BIZ_SSH_CONTROL_PATH}"
	cfg="${PIPELINE_BIZ_SSH_CONFIG_FILE}"
	alias="$(pipeline_biz_ssh_config_host)"
	extra="${BIZ_SSH_EXTRA_OPTS:-}"
	persist="${PIPELINE_BIZ_SSH_CONTROL_PERSIST:-1800}"

	# shellcheck disable=SC2086
	if ssh -F "$cfg" $extra -O check "$alias" 2>/dev/null; then
		export PIPELINE_BIZ_SSH_MASTER_ACTIVE=1
		echo ""
		echo -e "   ${GREEN:-}✅ SSH ControlMaster 세션 재사용 (${target}:${port})${NC:-}"
		echo ""
		return 0
	fi

	if [[ -e "$control_path" ]] || compgen -G "${control_dir}/cm-"*.sock* >/dev/null 2>&1; then
		echo -e "   ${YELLOW:-}⚠️ 이전 SSH ControlMaster 소켓 정리 중...${NC:-}"
		rm -f "$control_path" "${control_dir}"/cm-*.sock "${control_dir}"/cm-*.sock.* 2>/dev/null || true
	fi

	echo ""
	echo -e "   ${CYAN:-}━━ Biz-cluster SSH (ControlMaster) ━━${NC:-}"
	echo -e "   ${YELLOW:-}비밀번호 인증이면 아래 연결에서 1회만 입력합니다. 이후 post/rsync 가 재사용합니다.${NC:-}"
	echo ""
	# shellcheck disable=SC2086
	if ! ssh -F "$cfg" $extra -o ControlMaster=yes -o "ControlPersist=${persist}" -Nf "$alias"; then
		unset PIPELINE_BIZ_SSH_CONTROL_PATH PIPELINE_BIZ_SSH_CONFIG_FILE PIPELINE_BIZ_SSH_RSYNC_WRAPPER
		echo -e "   ${RED:-}❌ SSH ControlMaster 연결 실패${NC:-}" >&2
		return 1
	fi
	export PIPELINE_BIZ_SSH_MASTER_ACTIVE=1
	# shellcheck disable=SC2086
	if ! ssh -F "$cfg" $extra -O check "$alias" 2>/dev/null; then
		echo -e "   ${YELLOW:-}⚠️ ControlMaster 확인 실패 — post/rsync 가 재인증을 요구할 수 있습니다.${NC:-}" >&2
	else
		echo -e "   ${GREEN:-}✅ SSH ControlMaster 연결됨 (${target}:${port})${NC:-}"
	fi
	echo ""
	return 0
}

pipeline_biz_ssh_master_close() {
	local target port cfg alias extra control_path
	[[ -n "${PIPELINE_BIZ_SSH_MASTER_ACTIVE:-}" ]] || return 0
	target="$(pipeline_biz_ssh_target)" 2>/dev/null || {
		rm -f "${PIPELINE_BIZ_SSH_CONTROL_PATH:-}" 2>/dev/null || true
		unset PIPELINE_BIZ_SSH_CONTROL_PATH PIPELINE_BIZ_SSH_MASTER_ACTIVE PIPELINE_BIZ_SSH_CONFIG_FILE PIPELINE_BIZ_SSH_RSYNC_WRAPPER
		return 0
	}
	port="${BIZ_SSH_PORT:-22}"
	cfg="${PIPELINE_BIZ_SSH_CONFIG_FILE:-}"
	alias="$(pipeline_biz_ssh_config_host)"
	extra="${BIZ_SSH_EXTRA_OPTS:-}"
	control_path="${PIPELINE_BIZ_SSH_CONTROL_PATH:-}"
	if [[ -n "$cfg" && -f "$cfg" ]]; then
		# shellcheck disable=SC2086
		ssh -F "$cfg" $extra -O exit "$alias" 2>/dev/null || true
	else
		local ssh_opts
		ssh_opts="$(pipeline_biz_ssh_opts_resolved auto)"
		# shellcheck disable=SC2086
		ssh $ssh_opts -O exit -p "$port" "$target" 2>/dev/null || true
	fi
	rm -f "$control_path" 2>/dev/null || true
	unset PIPELINE_BIZ_SSH_CONTROL_PATH PIPELINE_BIZ_SSH_MASTER_ACTIVE PIPELINE_BIZ_SSH_CONFIG_FILE PIPELINE_BIZ_SSH_RSYNC_WRAPPER
}

# $1=소켓 디렉터리 override(선택, 없으면 BIZ_SSH_CONTROL_DIR·/tmp/viola-ssh-control)
pipeline_biz_ssh_session_open() {
	local control_dir="${1:-}"
	if [[ -n "${PIPELINE_BIZ_SSH_MASTER_ACTIVE:-}" ]]; then
		return 0
	fi
	if [[ -z "${BIZ_SSH_HOST:-}" ]]; then
		echo -e "   ${RED:-}❌ BIZ_SSH_HOST 가 비어 있습니다. config/env.sh 를 확인하세요.${NC:-}" >&2
		return 1
	fi
	if [[ -n "$control_dir" ]]; then
		export PIPELINE_BIZ_SSH_CONTROL_DIR="$control_dir"
	elif [[ -z "${PIPELINE_BIZ_SSH_CONTROL_DIR:-}" ]]; then
		export PIPELINE_BIZ_SSH_CONTROL_DIR="$(pipeline_biz_ssh_resolve_control_dir)"
	fi
	pipeline_biz_ssh_master_open
}

pipeline_biz_ssh_session_close() {
	pipeline_biz_ssh_master_close
}

# post·rsync·원격 bash 직전 — ControlMaster 없으면 1회 연결 (post 스크립트·배치 post 공용)
pipeline_biz_ssh_ensure_session_for_work() {
	if [[ -n "${PIPELINE_BIZ_SSH_MASTER_ACTIVE:-}" ]]; then
		return 0
	fi
	if [[ -z "${BIZ_SSH_HOST:-}" ]]; then
		echo -e "   ${RED:-}❌ BIZ_SSH_HOST 가 비어 있습니다. config/env.sh 를 확인하세요.${NC:-}" >&2
		return 1
	fi
	pipeline_biz_ssh_open_session_after_settings
}

# SSH host/user/port 확정 직후 ControlMaster 연결 (비밀번호·키 1회 인증)
# $1=소켓 디렉터리(선택)
pipeline_biz_ssh_open_session_after_settings() {
	local control_dir="${1:-}"
	if [[ -n "${PIPELINE_BIZ_SSH_MASTER_ACTIVE:-}" ]]; then
		return 0
	fi
	if ! pipeline_biz_ssh_session_open "$control_dir"; then
		echo -e "   ${YELLOW:-}⚠️ SSH ControlMaster 미연결 — rsync/원격 작업마다 비밀번호를 물어볼 수 있습니다.${NC:-}" >&2
		return 1
	fi
	return 0
}
