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
		if [[ -n "$base" && -f "${root}/config/ids/${base}" ]]; then
			echo "${root}/config/ids/${base}"
			return 0
		fi
	fi
	[[ -f "${root}/config/ids/ids.env" ]] && echo "${root}/config/ids/ids.env" && return 0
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
		echo -e "   ${YELLOW:-}⚠️ Deploy 측 리소스 ID 파일 없음 — post 는 kubectl 탐색에 의존합니다${NC:-}" >&2
		return 0
	fi
	ids_base="$(basename "$ids_file")"
	command -v scp >/dev/null 2>&1 || {
		echo -e "   ${RED:-}❌ scp 가 없습니다.${NC:-}" >&2
		return 1
	}

	remote_au="${remote_proj%/products/viola}"
	if [[ "$remote_au" == "$remote_proj" ]]; then
		echo -e "   ${RED:-}❌ 원격 프로젝트 경로가 .../products/viola 로 끝나지 않습니다: ${remote_proj}${NC:-}" >&2
		return 1
	fi
	remote_reports="${remote_au}/report/product-result/viola"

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

	r_ids="${remote_proj}/config/ids"
	pipeline_biz_ssh_bash "mkdir -p $(printf '%q' "$r_ids")" || return 1
	_pipeline_biz_scp_to_remote "$tmp_ids" "${r_ids}/${ids_base}" || {
		echo -e "   ${RED:-}❌ ${ids_base} scp 실패${NC:-}" >&2
		return 1
	}
	if [[ "$ids_base" != "ids.env" ]]; then
		_pipeline_biz_scp_to_remote "$tmp_ids" "${r_ids}/ids.env" || {
			echo -e "   ${YELLOW:-}⚠️ ids.env 호환 복사 실패 — ${ids_base} 만 동기화됨${NC:-}" >&2
		}
	fi
	if [[ "$rewritten" -eq 1 ]]; then
		echo -e "   ${GREEN:-}✅ ${ids_base} → ${r_ids}/${ids_base} (TC 경로를 Biz report 로 변환)${NC:-}"
	else
		echo -e "   ${GREEN:-}✅ ${ids_base} → ${r_ids}/${ids_base}${NC:-}"
	fi
}
