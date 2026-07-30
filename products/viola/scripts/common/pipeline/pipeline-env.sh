#!/bin/bash
# 통합 파이프라인 공통: (1) env.sh 저장·재사용 (2) Biz SSH — pipeline/ssh/ (3) 반입용 로컬 목록·선택·rsync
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

# Biz-cluster SSH (ControlMaster·config·원격 실행) — pipeline/ssh/
__VL_PIPELINE_ENV_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${__VL_PIPELINE_ENV_DIR}/ssh/ssh.sh"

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
	local script_path
	script_path="$(pipeline_biz_unpack_script_path)"
	echo "   → Biz에서 실행: biz-unpack.sh --pipeline-remote-unpack"
	pipeline_biz_ssh_bash_stdin "$script_path" \
		--pipeline-remote-unpack "$tool_root" "$tool_tar" "$bundle_tar" "$strip"
}

# TOOL_ROOT 기준 자동화 툴 프로젝트 루트(vl_* 등) 절대경로 1줄
pipeline_biz_resolve_remote_project_root() {
	local tool_root="$1"
	local script_path out
	script_path="$(pipeline_biz_unpack_script_path)"
	if ! out="$(pipeline_biz_ssh_bash_stdin "$script_path" --pipeline-resolve-project-root "$tool_root")"; then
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

# 아카이브 번호 선택 입력 규칙 (전체 블록)
pipeline_print_archive_selection_help() {
	echo -e "   ─────────────────────────────────────────────────────────"
	echo -e "   ${YELLOW:-}입력 형식${NC:-}"
	printf "      %-18s %-14s %s\n" "① 여러 개" "" "예: 1,3,8"
	printf "      %-18s %-14s %s\n" "② 연속 구간" "" "예: 2-4 → 2,3,4"
	printf "      %-18s %-14s %s\n" "③ 전체" "a 또는 all" ""
	printf "      %-18s %-14s %s\n" "④ 건너뜀" "0 또는 Enter" ""
	echo -e "   ─────────────────────────────────────────────────────────\n"
	PIPELINE_ARCHIVE_HELP_SHOWN=1
}

# PIPELINE_ARCHIVE_CANDS 번호 목록 출력 ($1=src_base)
pipeline_print_archive_file_list() {
	local src_base="${1%/}"
	local n="${#PIPELINE_ARCHIVE_CANDS[@]}"
	local i rel
	for ((i = 0; i < n; i++)); do
		rel="${PIPELINE_ARCHIVE_CANDS[$i]#"${src_base}/"}"
		printf '      %2d.  %s\n' $((i + 1)) "$rel"
	done
	echo ""
}

# 선택 직후 요약
pipeline_print_archive_selection_summary() {
	local src_base="$1"
	local m="${#PIPELINE_SELECTED_IDX[@]}"
	[[ "$m" -eq 0 ]] && return 0
	echo -e "   ${GREEN:-}선택 ${m}개${NC:-}:"
	local idx f
	for idx in "${PIPELINE_SELECTED_IDX[@]}"; do
		f="${PIPELINE_ARCHIVE_CANDS[$((idx - 1))]}"
		echo "      · ${f#"${src_base}/"}"
	done
	echo ""
}

# 현재 PIPELINE_ARCHIVE_CANDS 기준 번호 입력 → rsync
# $1=step_label $2=src_base $3=remote_abs $4=mode(required|optional)
pipeline_prompt_and_rsync_from_cands() {
	local step_label="$1"
	local src_base="${2%/}"
	local remote_abs="$3"
	local mode="${4:-optional}"
	local rsync_e rsync_tgt
	local n="${#PIPELINE_ARCHIVE_CANDS[@]}"

	PIPELINE_LAST_ARCHIVE_COPIED=0

	if [[ "$n" -eq 0 ]]; then
		if [[ "$mode" == "required" ]]; then
			echo -e "   ${RED:-}❌ ${step_label}: 선택 가능한 파일이 없습니다.${NC:-}"
			return 1
		fi
		echo -e "   → 건너뜀\n"
		return 0
	fi

	pipeline_biz_ssh_ensure_config 2>/dev/null || true
	rsync_e="$(pipeline_biz_ssh_rsync_e)"
	rsync_tgt="$(pipeline_biz_ssh_rsync_target)"

	read -r -p "   ➜ [${step_label}] 복사할 항목 번호: " _sel_in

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

	pipeline_print_archive_selection_summary "$src_base"

	if ! pipeline_biz_ssh_bash "mkdir -p $(printf '%q' "$remote_abs")"; then
		return 1
	fi

	local idx f bn
	for idx in "${PIPELINE_SELECTED_IDX[@]}"; do
		f="${PIPELINE_ARCHIVE_CANDS[$((idx - 1))]}"
		bn="${f##*/}"
		echo "   → rsync: $bn  →  ${remote_abs}/"
		if ! rsync -az -e "$rsync_e" "$f" "${rsync_tgt}:${remote_abs}/"; then
			echo -e "   ${RED:-}❌ rsync 실패: $f${NC:-}"
			return 1
		fi
	done
	PIPELINE_LAST_ARCHIVE_COPIED="$m"
	echo ""
	return 0
}

# Deploy → Biz: tool/이미지 경로 동일·상이 UI
# $1=local_tool_src $2=local_images_src $3=remote_root
# 동일: 목록 1회 + 입력형식 1회 → [1]/[2] 선택만
# 상이: 입력형식 1회 → [1]목록·선택 → [2]목록·선택
pipeline_deploy_select_and_rsync() {
	local tool_src="${1%/}"
	local images_src="${2%/}"
	local remote_root="${3%/}"
	local tool_base images_base
	local _img_copied=0

	PIPELINE_ARCHIVE_HELP_SHOWN=0
	PIPELINE_LAST_ARCHIVE_COPIED=0

	tool_base="$(cd "$tool_src" 2>/dev/null && pwd)" || tool_base="$tool_src"
	if [[ -d "$images_src" ]]; then
		images_base="$(cd "$images_src" 2>/dev/null && pwd)" || images_base="$images_src"
	else
		images_base="$images_src"
	fi

	if [[ "$tool_base" == "$images_base" ]]; then
		# ── 동일 경로: 목록 1회 ─────────────────────────────
		if [[ ! -d "$tool_base" ]]; then
			echo -e "   ${RED:-}❌ 디렉터리가 없습니다: ${tool_base}${NC:-}"
			return 1
		fi
		pipeline_collect_archive_files "$tool_base" "1" || true
		local n="${#PIPELINE_ARCHIVE_CANDS[@]}"
		if [[ "$n" -eq 0 ]]; then
			echo -e "   ${RED:-}❌ .tar / .tar.gz / .zip / .tgz 파일이 없습니다: ${tool_base}${NC:-}"
			return 1
		fi

		echo -e "\n   ${CYAN:-}▼ Deploy 서버의 ${tool_base} 경로의 tar/zip 파일목록${NC:-}  ·  ${CYAN:-}총 ${n}개${NC:-}\n"
		pipeline_print_archive_file_list "$tool_base"
		pipeline_print_archive_selection_help

		echo -e "   ${CYAN:-}[1] 자동화 tool tar/zip 파일 선택${NC:-}"
		if ! pipeline_prompt_and_rsync_from_cands "1" "$tool_base" "$remote_root" "required"; then
			return 1
		fi

		echo -e "   ${CYAN:-}[2] Docker·Helm 검증 이미지 선택${NC:-}"
		if ! pipeline_prompt_and_rsync_from_cands "2" "$tool_base" "$remote_root" "optional"; then
			return 1
		fi
		[[ "${PIPELINE_LAST_ARCHIVE_COPIED:-0}" -gt 0 ]] && _img_copied=1
	else
		# ── 상이 경로: 입력형식 1회 → 구간별 목록 ───────────
		echo -e "\n   ${CYAN:-}▼ Deploy 서버의 tar/zip 파일목록${NC:-}\n"
		pipeline_print_archive_selection_help

		# [1] tool
		echo -e "   ${CYAN:-}[1] 자동화 tool tar/zip 파일 선택${NC:-}  (${tool_base})"
		if [[ ! -d "$tool_base" ]]; then
			echo -e "   ${RED:-}❌ 디렉터리가 없습니다: ${tool_base}${NC:-}"
			return 1
		fi
		pipeline_collect_archive_files "$tool_base" "0" || true
		local n_tool="${#PIPELINE_ARCHIVE_CANDS[@]}"
		if [[ "$n_tool" -eq 0 ]]; then
			echo -e "   ${RED:-}❌ .tar / .tar.gz / .zip 파일이 없습니다: ${tool_base}${NC:-}"
			return 1
		fi
		echo -e "   ${CYAN:-}▼ 파일 목록${NC:-}  ·  ${CYAN:-}총 ${n_tool}개${NC:-}\n"
		pipeline_print_archive_file_list "$tool_base"
		if ! pipeline_prompt_and_rsync_from_cands "1" "$tool_base" "$remote_root" "required"; then
			return 1
		fi

		# [2] images
		echo -e "   ${CYAN:-}[2] Docker·Helm 검증 이미지 선택${NC:-}  (${images_base})"
		if [[ ! -d "$images_base" ]]; then
			echo -e "   ${YELLOW:-}⚠️ 경로 없음, 건너뜀 — ${images_base}${NC:-}"
			PIPELINE_LAST_ARCHIVE_COPIED=0
		else
			pipeline_collect_archive_files "$images_base" "1" || true
			local n_img="${#PIPELINE_ARCHIVE_CANDS[@]}"
			if [[ "$n_img" -eq 0 ]]; then
				echo -e "   ${YELLOW:-}⚠️ 아카이브 없음, 건너뜀 — ${images_base}${NC:-}"
				PIPELINE_LAST_ARCHIVE_COPIED=0
			else
				echo -e "   ${CYAN:-}▼ 파일 목록${NC:-}  ·  ${CYAN:-}총 ${n_img}개${NC:-}\n"
				pipeline_print_archive_file_list "$images_base"
				if ! pipeline_prompt_and_rsync_from_cands "2" "$images_base" "$remote_root" "optional"; then
					return 1
				fi
				[[ "${PIPELINE_LAST_ARCHIVE_COPIED:-0}" -gt 0 ]] && _img_copied=1
			fi
		fi
	fi

	if [[ "$_img_copied" -eq 0 ]]; then
		echo -e "   ${YELLOW:-}⚠️ Biz-cluster 서버로 복사할 Docker·Helm 이미지 파일이 없습니다.${NC:-}"
	fi
	return 0
}

# (하위 호환) 단일 디렉터리 선택·rsync — 목록+도움말+복사
pipeline_select_and_rsync_archives() {
	local step_label="$1"
	local src_dir="$2"
	local remote_abs="$3"
	local with_tgz="${7:-0}"
	local mode="${8:-optional}"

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
			echo -e "${RED:-}❌ ${step_label}: 아카이브 없음: ${src_base}${NC:-}"
			return 1
		fi
		echo -e "${YELLOW:-}⚠️ ${step_label}: 아카이브 없음, 건너뜀 — ${src_base}${NC:-}"
		return 0
	fi
	echo -e "\n   ${CYAN:-}━━ ${step_label} ━━${NC:-}"
	echo -e "   ${CYAN:-}▼ 파일 목록${NC:-}  ·  ${CYAN:-}총 ${n}개${NC:-}\n"
	pipeline_print_archive_file_list "$src_base"
	if [[ "${PIPELINE_ARCHIVE_HELP_SHOWN:-0}" != "1" ]]; then
		pipeline_print_archive_selection_help
	fi
	pipeline_prompt_and_rsync_from_cands "$step_label" "$src_base" "$remote_abs" "$mode"
}

pipeline_select_and_rsync_docker_helm_archives() {
	local step_label="$1"
	local src_dir="$2"
	local remote_images="$3"
	local mode="${7:-optional}"
	pipeline_select_and_rsync_archives "$step_label" "$src_dir" "$remote_images" "" "" "" "1" "$mode"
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
	local rsync_e rsync_tgt src
	pipeline_biz_ssh_ensure_config 2>/dev/null || true
	rsync_e="$(pipeline_biz_ssh_rsync_e)"
	rsync_tgt="$(pipeline_biz_ssh_rsync_target)"
	src="${local_base%/}/$leaf/"
	if [[ ! -d "${src%/}" ]]; then
		echo -e "   ${RED:-}❌ 로컬 TC run 폴더 없음: ${src%/}${NC:-}" >&2
		return 1
	fi
	# --inplace: drvfs(/mnt/c 등)에서 임시파일→rename 시 Permission denied(13) 나는 경우 완화
	# shellcheck disable=SC2086
	rsync -az --inplace ${PIPELINE_RSYNC_TC_REPORT_EXTRA:-} -e "$rsync_e" "$src" "${rsync_tgt}:${remote_reports}/${leaf}/" || return 1
	return 0
}

pipeline_rsync_tc_report_leaf_from_biz() {
	local local_base="$1"
	local leaf="$2"
	local remote_reports="$3"
	local rsync_e rsync_tgt
	pipeline_biz_ssh_ensure_config 2>/dev/null || true
	rsync_e="$(pipeline_biz_ssh_rsync_e)"
	rsync_tgt="$(pipeline_biz_ssh_rsync_target)"
	mkdir -p "${local_base%/}/$leaf" || return 1
	# --inplace: 수신측이 /mnt/c(Windows 마운트)일 때 rename 실패 방지 (rsync code 23 등)
	# shellcheck disable=SC2086
	rsync -az --inplace ${PIPELINE_RSYNC_TC_REPORT_EXTRA:-} -e "$rsync_e" "${rsync_tgt}:${remote_reports}/${leaf}/" "${local_base%/}/$leaf/" || return 1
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
