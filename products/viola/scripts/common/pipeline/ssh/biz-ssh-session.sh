#!/bin/bash
# Biz SSH — ControlMaster 세션 열기·닫기

# 잔여 ControlMaster 소켓 삭제 ($3=cfg, $4=alias — 있으면 ssh -O exit 후 삭제)
_pipeline_biz_ssh_rm_sockets() {
	local control_path="${1:-}" control_dir="${2:-}" cfg="${3:-}" alias="${4:-}" extra="${5:-}"
	if [[ -n "$cfg" && -f "$cfg" && -n "$alias" ]]; then
		# shellcheck disable=SC2086
		ssh -F "$cfg" $extra -O exit "$alias" 2>/dev/null || true
	fi
	rm -f "$control_path" 2>/dev/null || true
	[[ -n "$control_dir" && -d "$control_dir" ]] || return 0
	rm -f "${control_dir}"/cm-*.sock "${control_dir}"/cm-*.sock.* 2>/dev/null || true
}

# ControlMaster 연결 (1회 인증 후 재사용)
pipeline_biz_ssh_master_open() {
	local target port control_dir control_path persist extra cfg alias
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
	if ssh -F "$cfg" $extra -O check "$alias" 2>/dev/null \
		&& ssh -F "$cfg" $extra "$alias" true 2>/dev/null; then
		export PIPELINE_BIZ_SSH_MASTER_ACTIVE=1
		return 0
	fi
	unset PIPELINE_BIZ_SSH_MASTER_ACTIVE

	if [[ -e "$control_path" ]] || compgen -G "${control_dir}/cm-"*.sock* >/dev/null 2>&1; then
		echo -e "${YELLOW:-}⚠️ 이전 SSH ControlMaster 소켓 정리 중...${NC:-}"
		_pipeline_biz_ssh_rm_sockets "$control_path" "$control_dir" "$cfg" "$alias" "$extra"
	fi

	ui_divider light section 2>/dev/null || true
	echo ""
	echo -e "${CYAN:-}🔹 Biz-cluster SSH (ControlMaster)${NC:-}"
	echo -e "   ${YELLOW:-}비밀번호 인증 시 최초 연결에서 1회만 입력합니다. 이후 연결에서는 재사용합니다.${NC:-}"
	echo ""
	# 비밀번호 프롬프트는 stderr → create 로그 tee 후에도 /dev/tty 로 보이게
	local _ssh_rc=0
	# shellcheck disable=SC2086
	if [[ -r /dev/tty && -w /dev/tty ]]; then
		ssh -F "$cfg" $extra -o ControlMaster=yes -o "ControlPersist=${persist}" -Nf "$alias" \
			</dev/tty >/dev/tty 2>&1 || _ssh_rc=$?
	else
		ssh -F "$cfg" $extra -o ControlMaster=yes -o "ControlPersist=${persist}" -Nf "$alias" || _ssh_rc=$?
	fi
	if [[ "$_ssh_rc" -ne 0 ]]; then
		unset PIPELINE_BIZ_SSH_CONTROL_PATH PIPELINE_BIZ_SSH_CONFIG_FILE PIPELINE_BIZ_SSH_RSYNC_WRAPPER \
			PIPELINE_BIZ_SSH_MASTER_ACTIVE PIPELINE_BIZ_SSH_CONFIG_STAMP
		echo -e "${RED:-}❌ SSH ControlMaster 연결 실패${NC:-}" >&2
		return 1
	fi
	export PIPELINE_BIZ_SSH_MASTER_ACTIVE=1
	# shellcheck disable=SC2086
	if ! ssh -F "$cfg" $extra -O check "$alias" 2>/dev/null; then
		unset PIPELINE_BIZ_SSH_MASTER_ACTIVE
		echo -e "${YELLOW:-}⚠️ ControlMaster 확인 실패 — post/rsync 가 재인증을 요구할 수 있습니다.${NC:-}" >&2
	fi
	echo ""
	return 0
}

# ControlMaster·소켓·env 정리
pipeline_biz_ssh_session_close() {
	local target port cfg alias extra control_path control_dir ssh_opts
	cfg="${PIPELINE_BIZ_SSH_CONFIG_FILE:-}"
	alias="$(pipeline_biz_ssh_config_host 2>/dev/null || true)"
	extra="${BIZ_SSH_EXTRA_OPTS:-}"
	control_path="${PIPELINE_BIZ_SSH_CONTROL_PATH:-}"
	control_dir="${PIPELINE_BIZ_SSH_CONTROL_DIR:-}"
	port="${BIZ_SSH_PORT:-22}"

	if [[ -n "$cfg" && -f "$cfg" && -n "$alias" ]]; then
		# shellcheck disable=SC2086
		ssh -F "$cfg" $extra -O check "$alias" 2>/dev/null \
			&& ssh -F "$cfg" $extra -O exit "$alias" 2>/dev/null || true
	else
		target="$(pipeline_biz_ssh_target)" 2>/dev/null || true
		if [[ -n "$target" ]]; then
			ssh_opts="$(pipeline_biz_ssh_opts_resolved auto 2>/dev/null || true)"
			# shellcheck disable=SC2086
			ssh $ssh_opts -O exit -p "$port" "$target" 2>/dev/null || true
		fi
	fi

	_pipeline_biz_ssh_rm_sockets "$control_path" "$control_dir"
	unset PIPELINE_BIZ_SSH_CONTROL_PATH PIPELINE_BIZ_SSH_CONFIG_FILE PIPELINE_BIZ_SSH_RSYNC_WRAPPER \
		PIPELINE_BIZ_SSH_MASTER_ACTIVE PIPELINE_BIZ_SSH_CONFIG_STAMP
}

# 세션 오픈 ($1=소켓 dir override)
pipeline_biz_ssh_session_open() {
	local control_dir="${1:-}"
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

# 설정 확정 직후 세션 오픈
pipeline_biz_ssh_open_session_after_settings() {
	pipeline_biz_ssh_session_open "${1:-}"
}

# post/rsync 직전 세션 보장
pipeline_biz_ssh_ensure_session_for_work() {
	if ! pipeline_biz_ssh_session_open; then
		[[ -z "${BIZ_SSH_HOST:-}" ]] && return 1
		echo -e "   ${YELLOW:-}⚠️ SSH ControlMaster 미연결 — post/rsync 마다 비밀번호를 물어볼 수 있습니다.${NC:-}" >&2
		return 1
	fi
	return 0
}
