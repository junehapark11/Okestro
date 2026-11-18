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
		scp -q -F "$cfg" $extra "$local_file" "${alias}:${remote_path}"
		return $?
	fi

	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	ssh_opts="$(pipeline_biz_ssh_opts_resolved)"
	# shellcheck disable=SC2086
	scp -q $ssh_opts -P "$port" "$local_file" "${target}:${remote_path}"
}

# 원격 코드 루트에서 사용자 데이터·설정 경로 계산 (로컬 파일 탐색 없음).
pipeline_biz_data_root() {
	local proj="$1" runtime="${1%/products/viola}"
	if [[ "$runtime" == "$proj" ]]; then
		return 1
	fi
	printf '%s\n' "${runtime%/.runtime}"
}

pipeline_biz_config_dir() {
	if [[ "$1" == */.runtime/products/viola ]]; then
		printf '%s/config/viola\n' "${1%/.runtime/products/viola}"
	else
		printf '%s/config\n' "$1"
	fi
}

# 원격 프로세스에 Biz 전용 경로를 전달해 Deploy 경로의 상속을 방지한다.
pipeline_biz_prepare_command() {
	local proj="$1" data cfg runtime
	data="$(pipeline_biz_data_root "$proj")" || return 1
	cfg="$(pipeline_biz_config_dir "$proj")"
	runtime="${proj%/products/viola}"
	printf 'export AU_RUNTIME_ROOT=%q AU_DATA_ROOT=%q AU_CONFIG_ROOT=%q AU_LOG_ROOT=%q AU_RESULTS_ROOT=%q VL_CONFIG_DIR=%q TC_REPORT_REPO_ROOT=%q TC_REPORT_RESULTS_ROOT=%q REPORT_MERGE_REPO_ROOT=%q REPORT_MERGE_RESULTS_ROOT=%q && cd %q && set -a && source %q && set +a' \
		"$runtime" "$data" "$data/config" "$data/logs" "$data/report" "$cfg" "$runtime" "$data/report" "$runtime" "$data/report" "$proj" "$cfg/env.sh"
}

# Deploy env.sh → Biz config/env.sh
pipeline_biz_scp_deploy_env_sh() {
	local root="$1" remote_proj="$2"
	local env_file r_cfg

	env_file="$(pipeline_env_resolve_env_file "$root")"
	[[ -f "$env_file" ]] || {
		echo -e "   ${RED:-}❌ Deploy 측 env.sh가 없습니다: $env_file${NC:-}" >&2
		return 1
	}
	command -v scp >/dev/null 2>&1 || {
		echo -e "   ${RED:-}❌ scp 명령어가 없습니다.${NC:-}" >&2
		return 1
	}

	r_cfg="$(pipeline_biz_config_dir "$remote_proj")"
	pipeline_biz_ssh_bash "mkdir -p $(printf '%q' "$r_cfg")" || return 1
	_pipeline_biz_scp_to_remote "$env_file" "${r_cfg}/env.sh" || {
		echo -e "   ${RED:-}❌ env.sh 전송 실패${NC:-}" >&2
		return 1
	}
}

# Deploy 시나리오 ID 파일 경로 (s1_id.env → ids.env 폴백)
pipeline_biz_resolve_deploy_ids_file() {
	local root="$1"
	local f base
	if [[ -n "${VIOLA_IDS_FILE:-}" && -f "${VIOLA_IDS_FILE}" ]]; then
		echo "$VIOLA_IDS_FILE"
		return 0
	fi
	if declare -f viola_ids_file >/dev/null 2>&1; then
		f="$(viola_ids_file)"
		[[ -f "$f" ]] && echo "$f" && return 0
	fi
	if [[ -n "${VIOLA_IDS_SCENARIO:-}" ]]; then
		case "${VIOLA_IDS_SCENARIO}" in
			abn | 90 | ABN) base="s_abn_id.env" ;;
			[0-9]*) base="s${VIOLA_IDS_SCENARIO}_id.env" ;;
		esac
		if [[ -n "$base" && -f "${VL_CONFIG_DIR:-${root}/config}/ids/${base}" ]]; then
			echo "${VL_CONFIG_DIR:-${root}/config}/ids/${base}"
			return 0
		fi
	fi
	[[ -f "${VL_CONFIG_DIR:-${root}/config}/ids/ids.env" ]] && echo "${VL_CONFIG_DIR:-${root}/config}/ids/ids.env" && return 0
	return 1
}

# Deploy sN_id.env → Biz config/ids/ (동일 파일명 + ids.env 호환 복사)
# TC_REPORT_* / VIOLA_*_REPORT_* Deploy 절대경로를 Biz report leaf 경로로 치환해
# 구버전 s1_post(ids.env 선 source)가 /mnt/c/... 로 mkdir 하지 않게 함
pipeline_biz_scp_deploy_ids_env() {
	local root="$1" remote_proj="$2"
	local ids_file r_ids remote_au remote_reports tmp_ids ids_base
	local line key val leaf stamp rewritten=0

	if ! ids_file="$(pipeline_biz_resolve_deploy_ids_file "$root")"; then
		echo -e "   ${YELLOW:-}⚠️ Deploy 측 리소스 ID 파일 없음 — K8S 클러스터 내 검증은 kubectl 탐색으로 진행합니다.${NC:-}" >&2
		return 0
	fi
	ids_base="$(basename "$ids_file")"
	command -v scp >/dev/null 2>&1 || {
		echo -e "   ${RED:-}❌ scp 명령어가 없습니다.${NC:-}" >&2
		return 1
	}

	remote_au="$(pipeline_biz_data_root "$remote_proj")" || return 1
	if [[ "$remote_au" == "$remote_proj" ]]; then
		echo -e "   ${RED:-}❌ 원격 프로젝트 경로가 .../products/viola로 끝나지 않습니다: ${remote_proj}${NC:-}" >&2
		return 1
	fi
	remote_reports="${remote_au}/report/runs/viola"

	tmp_ids="$(mktemp "${TMPDIR:-/tmp}/viola-ids.env.XXXXXX")" || return 1
	# shellcheck disable=SC2064
	trap 'rm -f -- '"$tmp_ids" RETURN

	while IFS= read -r line || [[ -n "$line" ]]; do
		if [[ "$line" =~ ^(export[[:space:]]+)(TC_REPORT_RUN_DIR|TC_REPORT_RAW_TSV|VIOLA_TC_REPORT_RAW_TSV|VIOLA_S[0-9]+_REPORT_RAW_TSV|VIOLA_ABN_REPORT_RAW_TSV)=(.*)$ ]]; then
			key="${BASH_REMATCH[2]}"
			val="${BASH_REMATCH[3]}"
			val="${val#\"}"
			val="${val%\"}"
			val="${val#\'}"
			val="${val%\'}"
			leaf=""
			if [[ "$val" =~ (scenario_[^/\\]+)/([0-9]{8}_[0-9]{6}) ]]; then
				leaf="${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"
				stamp="${BASH_REMATCH[2]}"
			fi
			if [[ -n "$leaf" ]]; then
				if [[ "$key" == "TC_REPORT_RUN_DIR" ]]; then
					printf 'export %s="%s/%s"\n' "$key" "$remote_reports" "$leaf"
				else
					printf 'export %s="%s/%s/raw_steps_%s.tsv"\n' "$key" "$remote_reports" "$leaf" "$stamp"
				fi
				rewritten=1
				continue
			fi
		fi
		printf '%s\n' "$line"
	done <"$ids_file" >"$tmp_ids"

	r_ids="$(pipeline_biz_config_dir "$remote_proj")/ids"
	pipeline_biz_ssh_bash "mkdir -p $(printf '%q' "$r_ids")" || return 1
	_pipeline_biz_scp_to_remote "$tmp_ids" "${r_ids}/${ids_base}" || {
		echo -e "   ${RED:-}❌ ${ids_base} 전송 실패${NC:-}" >&2
		return 1
	}
	if [[ "$ids_base" != "ids.env" ]]; then
		_pipeline_biz_scp_to_remote "$tmp_ids" "${r_ids}/ids.env" || {
			echo -e "   ${YELLOW:-}⚠️ ids.env 호환 복사 실패 — ${ids_base}만 동기화되었습니다.${NC:-}" >&2
		}
	fi
	echo -e "   ${GREEN:-}✅ ${ids_base} 동기화 완료${NC:-}"
}
