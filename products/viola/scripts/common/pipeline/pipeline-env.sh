#!/bin/bash
# 통합 파이프라인 공통: (1) env.sh 저장·재사용 (2) Biz SSH/SCP/원격 (3) 반입용 로컬 목록·선택·rsync
# pipeline.sh 에서 source. 상단 헤더는 menu.sh 의 scen_header 사용.

# =============================================================================
# env.sh 저장·재사용
# =============================================================================

# 프로젝트 루트 기준 env.sh 경로
pipeline_env_resolve_env_file() {
	local root="${1:?}"
	echo "${root}/config/env.sh"
}

# env_check.sh 의 update_env_var_impl (main → env_check 경유, 단독 source 시 로드)
pipeline_env_ensure_update_fn() {
	if declare -f update_env_var_impl >/dev/null 2>&1; then
		return 0
	fi
	local _ec
	_ec="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../env_check.sh"
	if [[ -f "$_ec" ]]; then
		# shellcheck disable=SC1091
		source "$_ec"
	fi
	if ! declare -f update_env_var_impl >/dev/null 2>&1; then
		echo -e "${RED:-}❌ env_check.sh 를 load 할 수 없어 env.sh 를 갱신할 수 없습니다.${NC:-}" >&2
		return 1
	fi
	return 0
}

# [1] 단계에서 «저장값 쓸 만큼» 채워졌는지 (IP만 있어도 true)
pipeline_env_has_saved_pipeline_settings() {
	[[ -n "${BIZ_SSH_HOST:-}" ]]
}

pipeline_env_print_saved_pipeline_settings() {
	echo -e "   ${CYAN:-}── config/env.sh 에 있는 통합 파이프라인 값 ──${NC:-}"
	echo "   BIZ_SSH_HOST=${BIZ_SSH_HOST:-<비어 있음>}"
	echo "   BIZ_SSH_USER=${BIZ_SSH_USER:-root}"
	echo "   BIZ_SSH_PORT=${BIZ_SSH_PORT:-22}"
	echo "   BIZ_TOOL_ROOT=${BIZ_TOOL_ROOT:-<비어 있음 → 기본 /tmp/bqa>}"
	echo "   PIPELINE_LOCAL_TOOL_SRC=${PIPELINE_LOCAL_TOOL_SRC:-<비어 있음 → PROJECT_ROOT>}"
	echo "   PIPELINE_LOCAL_IMAGES_SRC=${PIPELINE_LOCAL_IMAGES_SRC:-<비어 있음 → .../config/images>}"
	echo ""
}

# [1] env.sh 저장값 사용 여부 확인 → 사용 시 export·경로 채움 (nameref: use_saved, local_tool_src, local_images_src, remote_root)
pipeline_step1_try_apply_saved_env() {
	local root="$1"
	local -n _use_saved="$2"
	local -n _local_tool="$3"
	local -n _local_images="$4"
	local -n _remote_root="$5"

	_use_saved=0
	if declare -f pipeline_env_has_saved_pipeline_settings >/dev/null 2>&1 && pipeline_env_has_saved_pipeline_settings; then
		pipeline_env_print_saved_pipeline_settings
		echo -e "   ${YELLOW:-}[설정]${NC:-} (1) ${GREEN:-}config/env.sh${NC:-} 에 저장된 값 그대로 사용"
		echo "          (2) 다시 입력"
		echo "   ---------------------------------------------------------------"
		read -r -p "   선택 [1/2, 기본 1] > " _reuse
		_reuse="${_reuse:-1}"
		if [[ "$_reuse" != "2" ]]; then
			_use_saved=1
		fi
		echo ""
	fi

	if [[ "$_use_saved" -eq 1 ]] && [[ -z "${BIZ_SSH_HOST:-}" ]]; then
		echo -e "${RED:-}❌ BIZ_SSH_HOST 가 비어 있어 저장값을 쓸 수 없습니다. 다시 입력합니다.${NC:-}"
		_use_saved=0
	fi

	if [[ "$_use_saved" -eq 1 ]]; then
		export BIZ_SSH_HOST="${BIZ_SSH_HOST}"
		export BIZ_SSH_USER="${BIZ_SSH_USER:-root}"
		export BIZ_SSH_PORT="${BIZ_SSH_PORT:-22}"
		_local_tool="${PIPELINE_LOCAL_TOOL_SRC:-$root}"
		_local_images="${PIPELINE_LOCAL_IMAGES_SRC:-${_local_tool}}"
		_remote_root="${BIZ_TOOL_ROOT:-/tmp/bqa}"
		export BIZ_TOOL_ROOT="$_remote_root"
		echo -e "\n   ${GREEN:-}→ 저장된 env.sh 값으로 진행합니다.${NC:-}"
		echo "   IP=${BIZ_SSH_HOST} USER=${BIZ_SSH_USER} PORT=${BIZ_SSH_PORT}"
		echo "   BIZ_TOOL_ROOT=${_remote_root}"
		echo "   로컬 툴 경로=${_local_tool}"
		echo "   로컬 검증 이미지 경로=${_local_images}"
		echo ""
	fi
}

# env_setting.sh 과 동일: 입력 직후 env.sh 갱신 + source (메시지는 호출부에서 한 번)
pipeline_env_apply_key() {
	local env_file="$1"
	local key="$2"
	local value="$3"

	[[ -f "$env_file" ]] || {
		echo -e "${RED:-}❌ env 파일 없음: $env_file${NC:-}" >&2
		return 1
	}
	pipeline_env_ensure_update_fn || return 1
	update_env_var_impl "$key" "$value" "$env_file" || return 1
	# shellcheck disable=SC1090
	source "$env_file"
	return 0
}

pipeline_env_print_saved_message() {
	echo -e "\n   ${GREEN:-}✅ 설정이 config/env.sh 파일에 저장되었습니다.${NC:-}"
}

# =============================================================================
# Biz SSH (BIZ_SSH_* 는 config/env.sh, pipeline.sh 단계에서 사용)
# =============================================================================

# Biz SSH: user@host (실패 시 메시지)
pipeline_biz_ssh_target() {
	if [[ -z "${BIZ_SSH_HOST:-}" ]]; then
		echo -e "   ${RED:-}❌ BIZ_SSH_HOST 가 config/env.sh 에 설정되어 있지 않습니다.${NC:-}" >&2
		return 1
	fi
	printf '%s@%s' "${BIZ_SSH_USER:-root}" "$BIZ_SSH_HOST"
}

# Biz SSH 한 줄 실행 (원격은 bash -lc)
pipeline_biz_ssh_bash() {
	local remote_line="$1"
	local target port ssh_opts
	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	ssh_opts="${BIZ_SSH_EXTRA_OPTS:-}"
	# shellcheck disable=SC2086
	ssh $ssh_opts -p "$port" "$target" "bash -lc $(printf '%q' "$remote_line")"
}

# Biz SSH + 원격 PTY(-tt). nerdctl/helm 스크립트의 read·Harbor 확인 화면에 필요.
# 로컬 stdin이 터미널이 아닐 때도 강제하려면 PIPELINE_BIZ_SSH_FORCE_TTY=1
pipeline_biz_ssh_bash_tty() {
	local remote_line="$1"
	local target port ssh_opts
	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	ssh_opts="${BIZ_SSH_EXTRA_OPTS:-}"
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

# =============================================================================
# Biz 원격: biz-unpack 스트리밍·env scp·원격 아카이브 목록
# =============================================================================

pipeline_biz_unpack_script_path() {
	printf '%s/biz-unpack.sh' "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
}

# 툴·검증 묶음 해제 — biz-unpack.sh 를 stdin으로 원격 실행
# 인자: TOOL_ROOT, TOOL_TAR|NONE, BUNDLE_TAR|NONE, strip_components
pipeline_biz_extract_archives_on_remote() {
	local tool_root="$1"
	local tool_tar="${2:-NONE}"
	local bundle_tar="${3:-NONE}"
	local strip="${4:-0}"
	local script_path target port ssh_opts
	script_path="$(pipeline_biz_unpack_script_path)"
	[[ -f "$script_path" ]] || {
		echo -e "   ${RED:-}❌ 스크립트 없음: $script_path${NC:-}" >&2
		return 1
	}
	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	ssh_opts="${BIZ_SSH_EXTRA_OPTS:-}"
	echo "   → Biz에서 실행: biz-unpack.sh --pipeline-remote-unpack"
	# shellcheck disable=SC2086
	if ! ssh $ssh_opts -p "$port" "$target" bash -s -- \
		--pipeline-remote-unpack "$tool_root" "$tool_tar" "$bundle_tar" "$strip" <"$script_path"; then
		return 1
	fi
}

# TOOL_ROOT 기준 자동화 툴 프로젝트 루트(vl_* 등) 절대경로 1줄
pipeline_biz_resolve_remote_project_root() {
	local tool_root="$1"
	local script_path target port ssh_opts out
	script_path="$(pipeline_biz_unpack_script_path)"
	[[ -f "$script_path" ]] || {
		echo -e "   ${RED:-}❌ 스크립트 없음: $script_path${NC:-}" >&2
		return 1
	}
	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	ssh_opts="${BIZ_SSH_EXTRA_OPTS:-}"
	if ! out="$(ssh $ssh_opts -p "$port" "$target" bash -s -- \
		--pipeline-resolve-project-root "$tool_root" <"$script_path")"; then
		echo -e "   ${RED:-}❌ Biz에서 자동화 툴 프로젝트 루트를 찾지 못했습니다. (TOOL_ROOT=${tool_root})${NC:-}" >&2
		return 1
	fi
	out="${out//$'\r'/}"
	out="$(echo "$out" | sed '/^[[:space:]]*$/d' | tail -n1)"
	[[ -n "$out" ]] || {
		echo -e "   ${RED:-}❌ Biz 프로젝트 루트 경로가 비어 있습니다.${NC:-}" >&2
		return 1
	}
	printf '%s\n' "$out"
}

# Deploy 루트 기준: BIZ_TOOL_ROOT 스테이징에서 원격 툴 프로젝트 루트
pipeline_biz_resolve_remote_project_for_deploy() {
	pipeline_biz_resolve_remote_project_root "${BIZ_TOOL_ROOT:-$1}"
}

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
	ssh_opts="${BIZ_SSH_EXTRA_OPTS:-}"
	r_cfg="${remote_proj}/config"
	pipeline_biz_ssh_bash "mkdir -p $(printf '%q' "$r_cfg")" || return 1
	echo "   → scp: $(basename "$env_file")  →  ${r_cfg}/"
	# shellcheck disable=SC2086
	scp $ssh_opts -P "$port" "$env_file" "${target}:${r_cfg}/env.sh" || {
		echo -e "   ${RED:-}❌ env.sh scp 실패${NC:-}" >&2
		return 1
	}
}


# Biz 서버 TOOL_ROOT 이하 tar/zip/tgz 목록 (줄 단위)
pipeline_biz_fetch_remote_archive_list() {
	local root="$1"
	pipeline_biz_ssh_bash "find $(printf '%q' "$root") -maxdepth 8 -type f \( -name '*.tar' -o -name '*.tar.gz' -o -name '*.zip' -o -name '*.tgz' \) 2>/dev/null | sort"
}

# =============================================================================
# Deploy → Biz 반입: 로컬 아카이브 목록·번호 선택·rsync (pipeline_biz_ssh_bash 사용)
# =============================================================================

# .tar.gz / .tar / .zip (+ Helm용 .tgz) 후보 수집 (정렬)
pipeline_collect_archive_files() {
	local base="$1"
	local with_tgz="${2:-0}"
	unset PIPELINE_ARCHIVE_CANDS
	if [[ ! -d "$base" ]]; then
		return 1
	fi
	PIPELINE_ARCHIVE_CANDS=()
	if [[ "$with_tgz" == "1" ]]; then
		mapfile -t PIPELINE_ARCHIVE_CANDS < <(find "$base" -type f \( -name '*.tar.gz' -o -name '*.tar' -o -name '*.zip' -o -name '*.tgz' \) 2>/dev/null | sort)
	else
		mapfile -t PIPELINE_ARCHIVE_CANDS < <(find "$base" -type f \( -name '*.tar.gz' -o -name '*.tar' -o -name '*.zip' \) 2>/dev/null | sort)
	fi
	return 0
}

# 번호 목록 → PIPELINE_SELECTED_IDX (1-based, 고유)
pipeline_parse_file_selection() {
	local sel_raw="$1"
	local n="$2"
	unset PIPELINE_SELECTED_IDX
	PIPELINE_SELECTED_IDX=()

	local s
	s="$(echo "$sel_raw" | tr '[:upper:]' '[:lower:]' | tr -d ' ')"
	if [[ -z "$s" || "$s" == "0" ]]; then
		return 0
	fi
	if [[ "$s" == "a" || "$s" == "all" ]]; then
		local i
		for ((i = 1; i <= n; i++)); do
			PIPELINE_SELECTED_IDX+=("$i")
		done
		return 0
	fi

	declare -A seen=()
	local part a b i
	IFS=',' read -ra parts <<< "$s"
	for part in "${parts[@]}"; do
		[[ -z "$part" ]] && continue
		if [[ "$part" =~ ^([0-9]+)-([0-9]+)$ ]]; then
			a="${BASH_REMATCH[1]}"
			b="${BASH_REMATCH[2]}"
			((a > b)) && {
				local t="$a"
				a="$b"
				b="$t"
			}
			for ((i = a; i <= b; i++)); do
				((i >= 1 && i <= n)) && [[ -z "${seen[$i]:-}" ]] && {
					seen[$i]=1
					PIPELINE_SELECTED_IDX+=("$i")
				}
			done
		elif [[ "$part" =~ ^[0-9]+$ ]]; then
			i="$part"
			((i >= 1 && i <= n)) && [[ -z "${seen[$i]:-}" ]] && {
				seen[$i]=1
				PIPELINE_SELECTED_IDX+=("$i")
			}
		fi
	done
	return 0
}

# 아카이브 번호 선택 시 입력 규칙 (가독성용 블록)
pipeline_print_archive_selection_help() {
	echo -e "   ─────────────────────────────────────────────────────────"
	echo -e "   ${YELLOW:-}입력 형식${NC:-}"
	printf "      %-18s %-14s %s\n" "① 여러 개 파일인 경우" "" "예: 1,3,8"
	printf "      %-18s %-14s %s\n" "② 연속 구간 파일인 경우" "" "예: 2-4 → 2,3,4"
	printf "      %-18s %-14s %s\n" "③ 전체 파일인 경우" "a 또는 all" ""
	printf "      %-18s %-14s %s\n" "④ 건너뜀" "0 또는 Enter" ""
	echo -e "   ─────────────────────────────────────────────────────────\n"
}

# 목록 표시 → 선택 → 선택 파일만 rsync (원격 디렉터리)
pipeline_select_and_rsync_archives() {
	local step_label="$1"
	local src_dir="$2"
	local remote_abs="$3"
	local target="$4"
	local port="$5"
	local ssh_opts="$6"
	local with_tgz="${7:-0}"
	local mode="${8:-optional}" # required | optional

	PIPELINE_LAST_ARCHIVE_COPIED=0

	if [[ ! -d "$src_dir" ]]; then
		if [[ "$mode" == "required" ]]; then
			echo -e "${RED:-}❌ ${step_label}: 디렉터리가 없습니다: ${src_dir}${NC:-}"
			return 1
		fi
		echo -e "${YELLOW:-}⚠️ ${step_label}: 경로 없음, 건너뜀 — ${src_dir}${NC:-}"
		return 0
	fi

	local src_base="${src_dir%/}"
	pipeline_collect_archive_files "$src_base" "$with_tgz" || true
	local n="${#PIPELINE_ARCHIVE_CANDS[@]}"
	if [[ "$n" -eq 0 ]]; then
		if [[ "$mode" == "required" ]]; then
			echo -e "${RED:-}❌ ${step_label}: .tar / .tar.gz / .zip 파일이 없습니다: ${src_base}${NC:-}"
			return 1
		fi
		local ext_msg=".tar, .tar.gz, .zip"
		[[ "$with_tgz" == "1" ]] && ext_msg+=", .tgz"
		echo -e "${YELLOW:-}⚠️ ${step_label}: ${ext_msg} 없음, 건너뜀 — ${src_base}${NC:-}"
		return 0
	fi

	echo -e "\n   ${CYAN:-}━━ ${step_label} ━━${NC:-}"
	local ext_note=".tar, .tar.gz, .zip"
	[[ "$with_tgz" == "1" ]] && ext_note+=", .tgz"
	echo -e "   ${CYAN:-}▼ 파일 목록${NC:-}  (${ext_note})  ·  ${CYAN:-}총 ${n}개${NC:-}"
	echo ""
	local i rel
	for ((i = 0; i < n; i++)); do
		rel="${PIPELINE_ARCHIVE_CANDS[$i]#"${src_base}/"}"
		printf '      %2d.  %s\n' $((i + 1)) "$rel"
	done
	echo ""
	pipeline_print_archive_selection_help
	read -r -p "   ➜ 복사할 항목 번호: " _sel_in

	pipeline_parse_file_selection "$_sel_in" "$n"
	local m="${#PIPELINE_SELECTED_IDX[@]}"
	if [[ "$m" -eq 0 ]]; then
		if [[ "$mode" == "required" ]]; then
			echo -e "   ${RED:-}❌ ${step_label}: 항목을 선택하지 않았습니다.${NC:-}"
			return 1
		fi
		echo -e "   → 건너뜀\n"
		return 0
	fi

	if ! pipeline_biz_ssh_bash "mkdir -p $(printf '%q' "$remote_abs")"; then
		return 1
	fi

	local idx f
	for idx in "${PIPELINE_SELECTED_IDX[@]}"; do
		f="${PIPELINE_ARCHIVE_CANDS[$((idx - 1))]}"
		echo "   → rsync: $(basename "$f")"
		# shellcheck disable=SC2086
		if ! rsync -az -e "ssh $ssh_opts -p $port" "$f" "${target}:${remote_abs}/"; then
			echo -e "   ${RED:-}❌ rsync 실패: $f${NC:-}"
			return 1
		fi
	done
	PIPELINE_LAST_ARCHIVE_COPIED="$m"
	return 0
}

# Docker·Helm 묶음 아카이브: 한 디렉터리에서 수집 → Biz 로 파일당 rsync 1회
pipeline_select_and_rsync_docker_helm_archives() {
	local step_label="$1"
	local src_dir="$2"
	local remote_images="$3"
	local target="$4"
	local port="$5"
	local ssh_opts="$6"
	local mode="${7:-optional}" # required | optional

	PIPELINE_LAST_ARCHIVE_COPIED=0

	if [[ ! -d "$src_dir" ]]; then
		if [[ "$mode" == "required" ]]; then
			echo -e "${RED:-}❌ ${step_label}: 디렉터리가 없습니다: ${src_dir}${NC:-}"
			return 1
		fi
		echo -e "${YELLOW:-}⚠️ ${step_label}: 경로 없음, 건너뜀 — ${src_dir}${NC:-}"
		return 0
	fi

	local src_base="${src_dir%/}"
	pipeline_collect_archive_files "$src_base" "1" || true
	local n="${#PIPELINE_ARCHIVE_CANDS[@]}"
	if [[ "$n" -eq 0 ]]; then
		if [[ "$mode" == "required" ]]; then
			echo -e "${RED:-}❌ ${step_label}: .tar / .tar.gz / .zip / .tgz 파일이 없습니다: ${src_base}${NC:-}"
			return 1
		fi
		echo -e "${YELLOW:-}⚠️ ${step_label}: 아카이브 없음, 건너뜀 — ${src_base}${NC:-}"
		return 0
	fi

	echo -e "\n   ${CYAN:-}━━ ${step_label} ━━${NC:-}"
	echo -e "   ${CYAN:-}▼ 파일 목록${NC:-}  (Biz ${CYAN:-}${remote_images}${NC:-} 로 복사 — 파일당 1회)  ·  ${CYAN:-}총 ${n}개${NC:-}"
	echo ""
	local i rel
	for ((i = 0; i < n; i++)); do
		rel="${PIPELINE_ARCHIVE_CANDS[$i]#"${src_base}/"}"
		printf '      %2d.  %s\n' $((i + 1)) "$rel"
	done
	echo ""
	pipeline_print_archive_selection_help
	read -r -p "   ➜ 복사할 항목 번호: " _sel_in

	pipeline_parse_file_selection "$_sel_in" "$n"
	local m="${#PIPELINE_SELECTED_IDX[@]}"
	if [[ "$m" -eq 0 ]]; then
		if [[ "$mode" == "required" ]]; then
			echo -e "   ${RED:-}❌ ${step_label}: 항목을 선택하지 않았습니다.${NC:-}"
			return 1
		fi
		echo "   → 건너뜀"
		return 0
	fi

	if ! pipeline_biz_ssh_bash "mkdir -p $(printf '%q' "$remote_images")"; then
		return 1
	fi

	local idx f bn
	for idx in "${PIPELINE_SELECTED_IDX[@]}"; do
		f="${PIPELINE_ARCHIVE_CANDS[$((idx - 1))]}"
		bn="${f##*/}"
		echo "   → rsync: $bn  →  ${remote_images}/"
		# shellcheck disable=SC2086
		if ! rsync -az -e "ssh $ssh_opts -p $port" "$f" "${target}:${remote_images}/"; then
			echo -e "   ${RED:-}❌ rsync 실패: $f${NC:-}"
			return 1
		fi
	done
	PIPELINE_LAST_ARCHIVE_COPIED="$m"
	return 0
}

# =============================================================================
# TC 리포트 run 폴더: Deploy report/product-result/viola ↔ Biz (통합 파이프라인 post)
# leaf 형식: <scenario_key>/<run_id> (예: scenario_1/20260513_165625) 또는 레거시 단일 폴더명
# 비대화형: PIPELINE_TC_REPORT_SYNC_LEAF=<leaf> (빈 값이면 동기화 안 함)
# =============================================================================

pipeline_rsync_tc_report_leaf_to_biz() {
	local local_base="$1"
	local leaf="$2"
	local remote_reports="$3"
	local target port ssh_opts src
	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	ssh_opts="${BIZ_SSH_EXTRA_OPTS:-}"
	src="${local_base%/}/$leaf/"
	if [[ ! -d "${src%/}" ]]; then
		echo -e "   ${RED:-}❌ 로컬 TC run 폴더 없음: ${src%/}${NC:-}" >&2
		return 1
	fi
	# --inplace: drvfs(/mnt/c 등)에서 임시파일→rename 시 Permission denied(13) 나는 경우 완화
	# shellcheck disable=SC2086
	rsync -az --inplace ${PIPELINE_RSYNC_TC_REPORT_EXTRA:-} -e "ssh $ssh_opts -p $port" "$src" "${target}:${remote_reports}/${leaf}/" || return 1
	return 0
}

pipeline_rsync_tc_report_leaf_from_biz() {
	local local_base="$1"
	local leaf="$2"
	local remote_reports="$3"
	local target port ssh_opts
	target="$(pipeline_biz_ssh_target)" || return 1
	port="${BIZ_SSH_PORT:-22}"
	ssh_opts="${BIZ_SSH_EXTRA_OPTS:-}"
	mkdir -p "${local_base%/}/$leaf" || return 1
	# --inplace: 수신측이 /mnt/c(Windows 마운트)일 때 rename 실패 방지 (rsync code 23 등)
	# shellcheck disable=SC2086
	rsync -az --inplace ${PIPELINE_RSYNC_TC_REPORT_EXTRA:-} -e "ssh $ssh_opts -p $port" "${target}:${remote_reports}/${leaf}/" "${local_base%/}/$leaf/" || return 1
	return 0
}

# $1: viola PROJECT_ROOT  $2: 출력 변수명 (문자열 이름, printf -v 로 대입)
pipeline_prompt_select_tc_report_folder() {
	local viola_root="$1"
	local out_var="${2:-PIPELINE_SELECTED_TC_REPORT_LEAF}"
	local base repo_root
	repo_root="$(cd "$viola_root/../.." && pwd)" || return 1
	base="$repo_root/report/product-result/viola"
	mkdir -p "$base" 2>/dev/null || true

	if [[ ! -t 0 ]]; then
		printf -v "$out_var" '%s' "${PIPELINE_TC_REPORT_SYNC_LEAF:-}"
		return 0
	fi

	echo -e "\n   ${CYAN:-}━━ TC 리포트 동기화 여부 선택 ━━${NC:-}\n"
	echo -e "   [INFO] Deploy 서버 report/product-result/viola 기준 run 목록입니다."
	echo -e "    	  (형식: scenario_<N>/<run_id> 또는 예전 단일 폴더) — post 후 해당 run 과 Deploy 를 동기화합니다.\n"
	local -a dirs=()
	local d sorted scen run
	shopt -s nullglob
	for d in "$base"/*; do
		[[ -d "$d" ]] || continue
		if [[ -f "$d/raw_steps.tsv" ]] || compgen -G "$d/raw_steps_*.tsv" >/dev/null 2>&1; then
			dirs+=("$(basename "$d")")
			continue
		fi
		scen="$(basename "$d")"
		for run in "$d"/*; do
			[[ -d "$run" ]] || continue
			if [[ -f "$run/raw_steps.tsv" ]] || compgen -G "$run/raw_steps_*.tsv" >/dev/null 2>&1; then
				dirs+=("$scen/$(basename "$run")")
			fi
		done
	done
	shopt -u nullglob

	sorted=()
	while IFS= read -r line; do
		[[ -n "$line" ]] && sorted+=("$line")
	done < <(printf '%s\n' "${dirs[@]}" | sort)
	dirs=("${sorted[@]}")

	if [[ ${#dirs[@]} -eq 0 ]]; then
		echo "   (하위 폴더 없음) 0 = 동기화 안 함"
		read -r -p "   ➜ 선택 [0] > " sel || true
		sel="${sel:-0}"
		if [[ "$sel" != "0" ]]; then
			echo -e "   ${RED:-}❌ 폴더가 없습니다. create 단계 후 report/product-result/viola 를 확인하세요.${NC:-}" >&2
			return 1
		fi
		printf -v "$out_var" '%s' ""
		return 0
	fi

	local i
	for ((i = 0; i < ${#dirs[@]}; i++)); do
		echo "     $((i + 1))) ${dirs[$i]}"
	done
	echo -e "     0) post script 수행 후 생성된 report를 deploy서버의 report 폴더와 result를 동기화 안 합니다. (Biz 서버 에서만 run log 생성)\n"
	read -r -p "   ➜ 번호 > " sel || true
	sel="${sel:-0}"
	if [[ "$sel" == "0" ]]; then
		printf -v "$out_var" '%s' ""
		return 0
	fi
	if ! [[ "$sel" =~ ^[0-9]+$ ]] || ((sel < 1 || sel > ${#dirs[@]})); then
		echo -e "   ${RED:-}❌ 잘못된 번호${NC:-}" >&2
		return 1
	fi
	printf -v "$out_var" '%s' "${dirs[$((sel - 1))]}"
	return 0
}
