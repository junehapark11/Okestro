#!/bin/bash
# 파이프라인 공통 라이브러리 (repo/repo.sh · post/post.sh 가 source)
# env 저장·Biz SSH·아카이브 rsync·원격 unpack·TC 리포트 sync

# 이중 source 방지 (main.sh 가 repo·post 모두 로드)
[[ -n "${__VL_PIPELINE_LIB_LOADED:-}" ]] && return 0 2>/dev/null || true
__VL_PIPELINE_LIB_LOADED=1

__VL_PIPELINE_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PIPELINE_PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${__VL_PIPELINE_LIB_DIR}/../../.." && pwd)}"

# lib/ui.sh 로드
if [[ -z "${LIB_ROOT:-}" || ! -f "${LIB_ROOT}/ui.sh" ]]; then
	_pl_viola_root="$(cd "${__VL_PIPELINE_LIB_DIR}/../../.." 2>/dev/null && pwd)"
	export LIB_ROOT="$(cd "${_pl_viola_root}/../../lib" 2>/dev/null && pwd)"
	unset _pl_viola_root
fi
if [[ ! -f "${LIB_ROOT}/ui.sh" ]]; then
	echo -e "${RED:-}❌ lib/ui.sh 를 찾을 수 없습니다: ${LIB_ROOT:-?}/ui.sh${NC:-}" >&2
	return 1 2>/dev/null || exit 1
fi
# shellcheck disable=SC1091
source "${LIB_ROOT}/ui.sh"

# =============================================================================
# 공통 UI·입력 헬퍼
# =============================================================================

# 잘못된 입력 안내·프롬프트 줄만 삭제
_pl_reprompt_clear() {
	sleep 1
	printf '\033[1A\033[2K\033[1A\033[2K'
}

# repo/post 공통 alias
_pipeline_reprompt_clear() { _pl_reprompt_clear; }

# 문자열 앞뒤 공백 제거
_pl_trim() {
	local v="$1"
	v="${v#"${v%%[![:space:]]*}"}"
	v="${v%"${v##*[![:space:]]}"}"
	printf '%s' "$v"
}

# 파이프라인 세션 로그 디렉터리 (LOG_PIPELINE_DIR 절대경로 우선)
pipeline_session_log_dir() {
	if [[ -n "${LOG_PIPELINE_DIR:-}" && "$LOG_PIPELINE_DIR" == /* ]]; then
		printf '%s\n' "$LOG_PIPELINE_DIR"
		return 0
	fi
	local _repo_root _lr
	_repo_root="$(cd "${PIPELINE_PROJECT_ROOT}/../.." 2>/dev/null && pwd)" || return 1
	_lr="${LOG_ROOT:-$_repo_root/logs}"
	[[ "$_lr" == /* ]] || _lr="$_repo_root/logs"
	printf '%s\n' "$_lr/viola/pipeline"
}

# Enter 대기
_pipeline_pause() {
	read -rp "계속하려면 Enter를 누르세요. . ." _
}

# 섹션 구분선 + 🔹 제목 (선행 빈줄 없음 — 이전 섹션 말미 빈줄과 이어짐)
_pipeline_ui_section() {
	ui_divider light section
	echo ""
	echo -e "${CYAN}🔹 ${1}${NC}"
	echo ""
}

# Biz SSH ControlMaster 종료
_pipeline_ssh_session_end() {
	pipeline_biz_ssh_session_close 2>/dev/null || true
}

# rsync용 SSH 옵션·대상 Host 준비
_pl_rsync_setup() {
	pipeline_biz_ssh_ensure_config 2>/dev/null || true
	_PL_RSYNC_E="$(pipeline_biz_ssh_rsync_e)"
	_PL_RSYNC_TGT="$(pipeline_biz_ssh_rsync_target)"
}

# 프롬프트 입력 (TTY·로그 tee 순서 보장)
_pipeline_prompt_read_line() {
	local prompt="$1"
	local -n _out_ref="$2"

	if [[ -n "${CURRENT_LOG_FILE:-}" && -f "$CURRENT_LOG_FILE" && -t 0 ]]; then
		read -r -p "$prompt" _out_ref || true
		printf '%s%s\n' "$prompt" "${_out_ref}" >> "$CURRENT_LOG_FILE"
	elif [[ -r /dev/tty ]]; then
		IFS= read -r -p "$prompt" _out_ref </dev/tty 2>/dev/tty || read -r _out_ref || true
	else
		printf '%s\n' "$prompt"
		read -r _out_ref || true
	fi
}

# Enter=기본값, 없으면 필수 입력
pipeline_read_value_default() {
	local title="$1" example="${2:-}" _default="${3:-}"
	local -n _out="$4"
	local _in

	printf '   %s\n' "$title"
	if [[ -n "$_default" ]]; then
		printf '         Enter=현재: %s\n' "$_default"
	elif [[ -n "$example" ]]; then
		printf '         (예: %s)\n' "$example"
	fi
	while true; do
		_pipeline_prompt_read_line "         입력 >" _in
		_in="$(_pl_trim "$_in")"
		if [[ -n "$_in" ]]; then
			_out="$_in"
			return 0
		fi
		if [[ -n "$_default" ]]; then
			_out="$_default"
			return 0
		fi
		echo -e "${YELLOW:-}⚠️ 값을 입력하세요.${NC:-}"
		_pl_reprompt_clear
	done
}

# =============================================================================
# config/env.sh 저장·재사용
# =============================================================================

# config/env.sh 절대 경로 반환
pipeline_env_resolve_env_file() {
	echo "${VL_CONFIG_DIR:-${1:?}/config}/env.sh"
}

# update_env_var_impl 로드 (env_check.sh)
pipeline_env_ensure_update_fn() {
	declare -f update_env_var_impl >/dev/null 2>&1 && return 0
	local _ec="${__VL_PIPELINE_LIB_DIR}/../env_check.sh"
	[[ -f "$_ec" ]] && source "$_ec"
	declare -f update_env_var_impl >/dev/null 2>&1 || {
		echo -e "${RED:-}❌ env_check.sh 를 load 할 수 없어 env.sh 를 갱신할 수 없습니다.${NC:-}" >&2
		return 1
	}
}

# Biz SSH env 정규화 (공백·기본값) — [1] 현재 설정 과 [2] 직접 입력 동일 기준
_pl_normalize_biz_ssh_env() {
	BIZ_SSH_HOST="$(_pl_trim "${BIZ_SSH_HOST:-}")"
	BIZ_SSH_USER="$(_pl_trim "${BIZ_SSH_USER:-root}")"
	BIZ_SSH_PORT="$(_pl_trim "${BIZ_SSH_PORT:-22}")"
	[[ -z "$BIZ_SSH_USER" ]] && BIZ_SSH_USER=root
	[[ -z "$BIZ_SSH_PORT" ]] && BIZ_SSH_PORT=22
	export BIZ_SSH_HOST BIZ_SSH_USER BIZ_SSH_PORT
}

# 저장된 파이프라인 SSH 설정 존재 여부
pipeline_env_has_saved_pipeline_settings() {
	[[ -n "$(_pl_trim "${BIZ_SSH_HOST:-}")" ]]
}

# Deploy .tar.gz 기준 경로 반환
pipeline_env_local_tool_src_value() {
	if [[ -n "${PIPELINE_LOCAL_TOOL_SRC:-}" ]]; then
		printf '%s\n' "$PIPELINE_LOCAL_TOOL_SRC"
	elif [[ -n "${PIPELINE_LOCAL_IMAGES_SRC:-}" ]]; then
		printf '%s\n' "$PIPELINE_LOCAL_IMAGES_SRC"
	fi
}

# 빈 값 → (not set) 표시
pipeline_env_fmt_value() {
	local v="${1:-}"
	if [[ -n "$v" ]]; then
		printf '%s' "$v"
	else
		printf '%b' "${YELLOW:-\033[0;33m}(not set)${NC:-\033[0m}"
	fi
}

# config/env.sh 파이프라인 설정 요약 출력
pipeline_env_print_saved_pipeline_settings() {
	ui_divider light section
	echo ""
	echo -e "${CYAN:-}🔹 현재 설정 (config/env.sh)${NC:-}"
	echo ""
	echo -e "   BIZ_SSH_HOST=$(pipeline_env_fmt_value "${BIZ_SSH_HOST:-}")"
	echo -e "   BIZ_SSH_USER=${BIZ_SSH_USER:-root}"
	echo -e "   BIZ_SSH_PORT=${BIZ_SSH_PORT:-22}"
	echo -e "   BIZ_TOOL_ROOT=$(pipeline_env_fmt_value "${BIZ_TOOL_ROOT:-}")"
	echo -e "   PIPELINE_LOCAL_TOOL_SRC=$(pipeline_env_fmt_value "${PIPELINE_LOCAL_TOOL_SRC:-}")"
	echo ""
}

# env.sh 키 갱신 후 source
pipeline_env_apply_key() {
	local env_file="$1" key="$2" value="$3"
	[[ -f "$env_file" ]] || {
		echo -e "${RED:-}❌ env 파일 없음: $env_file${NC:-}" >&2
		return 1
	}
	pipeline_env_ensure_update_fn || return 1
	update_env_var_impl "$key" "$value" "$env_file" || return 1
	# shellcheck disable=SC1090
	source "$env_file"
}

# env.sh 저장 완료 메시지
pipeline_env_print_saved_message() {
	echo -e "\n${GREEN:-}✅ 설정이 config/env.sh 파일에 저장되었습니다.${NC:-}"
}

# Deploy/Biz 복사 경로 확보 후 env.sh 저장
pipeline_step1_ensure_copy_paths() {
	local root="$1" env_file="$2" force="${5:-0}"
	local -n _local_tool="$3"
	local -n _remote_root="$4"
	local _ex _saved=0 _cur_local _cur_remote

	[[ -n "${_local_tool:-}" ]] || _local_tool="$(pipeline_env_local_tool_src_value)"
	[[ -n "${_remote_root:-}" ]] || _remote_root="${BIZ_TOOL_ROOT:-}"

	if [[ "$force" == "1" || -z "${_local_tool// }" ]]; then
		_ex="${root}"
		_cur_local="${_local_tool}"
		pipeline_read_value_default \
			"[4/5] Deploy 서버 내 .tar.gz 파일이 위치한 경로" \
			"$_ex" "$_cur_local" _local_tool
		pipeline_env_apply_key "$env_file" "PIPELINE_LOCAL_TOOL_SRC" "$_local_tool" || return 1
		export PIPELINE_LOCAL_TOOL_SRC="$_local_tool"
		_saved=1
	fi

	if [[ "$force" == "1" || -z "${_remote_root// }" ]]; then
		_cur_remote="${_remote_root}"
		pipeline_read_value_default \
			"[5/5] Biz-cluster 서버 반입 경로" \
			"/tmp/bqa" "${_cur_remote:-/tmp/bqa}" _remote_root
		pipeline_env_apply_key "$env_file" "BIZ_TOOL_ROOT" "$_remote_root" || return 1
		_saved=1
	fi

	export BIZ_TOOL_ROOT="$_remote_root"
	if [[ "$_saved" -eq 1 ]]; then
		pipeline_env_print_saved_message
	fi
	return 0
}

# 저장된 env 재사용 여부 확인·적용 ($5 back_label, $6 back_on_b: back→2 | skip→3)
pipeline_step1_try_apply_saved_env() {
	local root="$1" back_label="${5:-뒤로가기}" back_on_b="${6:-back}"
	local -n _use_saved="$2"
	local -n _local_tool="$3"
	local -n _remote_root="$4"
	local _reuse

	_use_saved=0
	_local_tool=""
	_remote_root=""

	if pipeline_env_has_saved_pipeline_settings; then
		pipeline_env_print_saved_pipeline_settings
		echo -e "   ${CYAN:-}[1]${NC:-} 현재 설정 사용"
		echo -e "   ${CYAN:-}[2]${NC:-} 직접 입력"
		echo ""
		echo -e "   ${CYAN:-}[b]${NC:-} ${back_label}"
		echo ""
		while true; do
			_pipeline_prompt_read_line "선택 (1 / 2 / Enter=1 / b) > " _reuse
			_reuse="$(_pl_trim "${_reuse:-1}")"
			case "$_reuse" in
				1) _use_saved=1; break ;;
				2) _use_saved=0; break ;;
				b | B)
					[[ "$back_on_b" == "skip" ]] && return 3
					return 2
					;;
				*)
					echo -e "${YELLOW:-}⚠️ 1, 2 또는 b 중에서 선택하세요.${NC:-}"
					_pl_reprompt_clear
					;;
			esac
		done
		echo ""
	fi

	if [[ "$_use_saved" -eq 1 && -z "${BIZ_SSH_HOST:-}" ]]; then
		echo -e "${RED:-}❌ BIZ_SSH_HOST 가 비어 있어 저장값을 쓸 수 없습니다. 다시 입력합니다.${NC:-}"
		_use_saved=0
	fi

	if [[ "$_use_saved" -eq 1 ]]; then
		_pl_normalize_biz_ssh_env
		_local_tool="$(pipeline_env_local_tool_src_value)"
		_remote_root="${BIZ_TOOL_ROOT:-}"
		echo -e "✅️ 현재 설정 사용 : ${BIZ_SSH_USER}@${BIZ_SSH_HOST}:${BIZ_SSH_PORT}"
		echo ""
	fi
}

# Biz SSH 모듈 로드
# shellcheck disable=SC1091
source "${__VL_PIPELINE_LIB_DIR}/ssh/ssh.sh"

# =============================================================================
# Biz 원격 unpack·경로
# =============================================================================

# biz-unpack.sh 경로 반환 (repo/)
pipeline_biz_unpack_script_path() {
	printf '%s/repo/biz-unpack.sh' "${__VL_PIPELINE_LIB_DIR}"
}

# Biz 툴·검증 아카이브 원격 해제
pipeline_biz_extract_archives_on_remote() {
	pipeline_biz_ssh_bash_stdin "$(pipeline_biz_unpack_script_path)" \
		--pipeline-remote-unpack "$1" "${2:-NONE}" "${3:-NONE}" "${4:-0}"
}

# Biz SSH stdout 마지막 비어 있지 않은 줄 추출
_pl_biz_ssh_last_line() {
	local out="$1"
	out="${out//$'\r'/}"
	printf '%s' "$(echo "$out" | sed '/^[[:space:]]*$/d' | tail -n1)"
}

# Biz TOOL_ROOT 기준 자동화 툴 프로젝트 루트 반환
pipeline_biz_resolve_remote_project_root() {
	local tool_root="$1" out
	if ! out="$(pipeline_biz_ssh_bash_stdin "$(pipeline_biz_unpack_script_path)" --pipeline-resolve-project-root "$tool_root")"; then
		echo -e "   ${RED:-}❌ Biz에서 자동화 툴 프로젝트 루트를 찾지 못했습니다. (TOOL_ROOT=${tool_root})${NC:-}" >&2
		return 1
	fi
	out="$(_pl_biz_ssh_last_line "$out")"
	[[ -n "$out" ]] || {
		echo -e "   ${RED:-}❌ Biz 프로젝트 루트 경로가 비어 있습니다.${NC:-}" >&2
		return 1
	}
	printf '%s\n' "$out"
}

# BIZ_TOOL_ROOT 기준 원격 프로젝트 루트 반환
pipeline_biz_resolve_remote_project_for_deploy() {
	pipeline_biz_resolve_remote_project_root "${BIZ_TOOL_ROOT:-$1}"
}

# Biz TOOL_ROOT 이하 .tar.gz 목록 조회
pipeline_biz_fetch_remote_archive_list() {
	pipeline_biz_ssh_bash "find $(printf '%q' "$1") -maxdepth 8 -type f -name '*.tar.gz' 2>/dev/null | sort"
}

# =============================================================================
# Deploy → Biz 아카이브 선택·rsync
# =============================================================================

# 디렉터리 .tar.gz 후보 수집
pipeline_collect_archive_files() {
	local base="$1"
	PIPELINE_ARCHIVE_CANDS=()
	[[ -d "$base" ]] || return 1
	mapfile -t PIPELINE_ARCHIVE_CANDS < <(find "$base" -type f -name '*.tar.gz' 2>/dev/null | sort)
}

# 선택 입력(a·번호·범위) → 인덱스 배열 파싱
pipeline_parse_file_selection() {
	local sel_raw="$1" n="$2"
	PIPELINE_SELECTED_IDX=()

	local s part a b i t
	s="$(echo "$sel_raw" | tr '[:upper:]' '[:lower:]')"
	s="$(_pl_trim "$s")"
	s="$(echo "$s" | tr ',[:space:]' ' ' | tr -s ' ')"
	s="${s// /,}"
	s="${s#,}"
	s="${s%,}"

	[[ -z "$s" || "$s" == "0" ]] && return 0
	if [[ "$s" == "a" || "$s" == "all" ]]; then
		for ((i = 1; i <= n; i++)); do PIPELINE_SELECTED_IDX+=("$i"); done
		return 0
	fi

	declare -A seen=()
	IFS=',' read -ra parts <<< "$s"
	for part in "${parts[@]}"; do
		[[ -z "$part" ]] && continue
		if [[ "$part" =~ ^([0-9]+)-([0-9]+)$ ]]; then
			a="${BASH_REMATCH[1]}"
			b="${BASH_REMATCH[2]}"
			((a > b)) && { t="$a"; a="$b"; b="$t"; }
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
}

# .tar.gz 후보 번호 목록 출력
pipeline_print_archive_file_list() {
	local src_base="${1%/}" n="${#PIPELINE_ARCHIVE_CANDS[@]}" i rel
	for ((i = 0; i < n; i++)); do
		rel="${PIPELINE_ARCHIVE_CANDS[$i]#"${src_base}/"}"
		echo -e "   ${CYAN:-}[$((i + 1))]${NC:-} ${rel}"
	done
	echo ""
}

# .tar.gz 선택 UI · 선택 파일 기록 (PIPELINE_SECTION_SELECTED_FILES)
pipeline_ui_select_archives_section() {
	local title="$1" src_base="${2%/}" mode="${3:-optional}"
	local n _sel_in m idx f

	PIPELINE_SECTION_SELECTED_FILES=()

	echo ""
	ui_divider light section
	echo ""
	echo -e "${CYAN:-}🔹 ${title}${NC:-}"
	echo ""

	if [[ ! -d "$src_base" ]]; then
		[[ "$mode" == "required" ]] \
			&& { echo -e "${RED:-}❌ 디렉터리가 없습니다: ${src_base}${NC:-}"; return 1; }
		echo -e "${YELLOW:-}⚠️ 경로 없음, 건너뜀 — ${src_base}${NC:-}"
		return 0
	fi

	pipeline_collect_archive_files "$src_base" || true
	n="${#PIPELINE_ARCHIVE_CANDS[@]}"
	if [[ "$n" -eq 0 ]]; then
		[[ "$mode" == "required" ]] \
			&& { echo -e "${RED:-}❌ .tar.gz 파일이 없습니다: ${src_base}${NC:-}"; return 1; }
		echo -e "${YELLOW:-}⚠️ .tar.gz 없음, 건너뜀 — ${src_base}${NC:-}"
		return 0
	fi

	echo "   경로 : ${src_base}"
	echo ""
	pipeline_print_archive_file_list "$src_base"

	while true; do
		if [[ "$mode" == "required" ]]; then
			read -r -p "선택 (1~${n} / a=전체 / 예: 1,3 또는 1-2) > " _sel_in
		else
			read -r -p "선택 (1~${n} / a=전체 / Enter=건너뛰기 / 예: 1,3 또는 1-2) > " _sel_in
		fi
		pipeline_parse_file_selection "$_sel_in" "$n"
		m="${#PIPELINE_SELECTED_IDX[@]}"
		if [[ "$m" -eq 0 ]]; then
			[[ "$mode" == "required" ]] \
				&& { echo -e "${YELLOW:-}⚠️ 1~${n} 번호 또는 a 중에서 선택하세요.${NC:-}"; _pl_reprompt_clear; continue; }
			echo -e "→ 건너뜀"
			echo ""
			return 0
		fi
		break
	done

	for idx in "${PIPELINE_SELECTED_IDX[@]}"; do
		PIPELINE_SECTION_SELECTED_FILES+=("${PIPELINE_ARCHIVE_CANDS[$((idx - 1))]}")
	done
}

# Deploy→Biz .tar.gz 선택 후 rsync 복사
pipeline_deploy_select_and_rsync() {
	local src_dir="${1%/}" remote_root="${2%/}" src_base f

	src_base="$(cd "$src_dir" 2>/dev/null && pwd)" || src_base="$src_dir"
	pipeline_ui_select_archives_section "복사할 파일 선택 (.tar.gz)" "$src_base" "required" || return 1

	echo ""
	ui_divider light section
	echo ""
	echo -e "${CYAN:-}🔹 Deploy → Biz 복사${NC:-}"
	echo ""
	echo "   📂 복사 대상"
	for f in "${PIPELINE_SECTION_SELECTED_FILES[@]}"; do
		echo "   ${f##*/}"
	done
	echo ""
	echo "⏳ Biz-cluster (${remote_root})로 복사 중..."
	echo ""

	_pl_rsync_setup
	pipeline_biz_ssh_bash "mkdir -p $(printf '%q' "$remote_root")" || return 1
	for f in "${PIPELINE_SECTION_SELECTED_FILES[@]}"; do
		rsync -az -e "$_PL_RSYNC_E" "$f" "${_PL_RSYNC_TGT}:${remote_root}/" || {
			echo -e "${RED:-}❌ rsync 실패: $f${NC:-}"
			return 1
		}
	done
	echo -e "${GREEN:-}✅ Deploy → Biz 복사 완료${NC:-}"
	echo ""
}

# =============================================================================
# TC 리포트 run 폴더 sync
# =============================================================================

# TC run 디렉터리에 raw_steps TSV 존재 여부
_pl_tc_report_has_raw_tsv() {
	local d="$1"
	[[ -f "$d/raw_steps.tsv" ]] || compgen -G "$d/raw_steps_*.tsv" >/dev/null 2>&1
}

# TC 리포트 run leaf rsync (to_biz | from_biz)
_pl_rsync_tc_report_leaf() {
	local direction="$1" local_base="$2" leaf="$3" remote_reports="$4"
	local src dst
	_pl_rsync_setup
	if [[ "$direction" == to_biz ]]; then
		src="${local_base%/}/$leaf/"
		[[ -d "${src%/}" ]] || {
			echo -e "   ${RED:-}❌ 로컬 TC run 폴더 없음: ${src%/}${NC:-}" >&2
			return 1
		}
		dst="${_PL_RSYNC_TGT}:${remote_reports}/${leaf}/"
	else
		mkdir -p "${local_base%/}/$leaf" || return 1
		src="${_PL_RSYNC_TGT}:${remote_reports}/${leaf}/"
		dst="${local_base%/}/$leaf/"
	fi
	# --inplace: drvfs(/mnt/c) rename Permission denied 완화
	# shellcheck disable=SC2086
	rsync -az --inplace ${PIPELINE_RSYNC_TC_REPORT_EXTRA:-} -e "$_PL_RSYNC_E" "$src" "$dst"
}

# TC 리포트 leaf Deploy→Biz rsync
pipeline_rsync_tc_report_leaf_to_biz() {
	_pl_rsync_tc_report_leaf to_biz "$@"
}

# TC 리포트 leaf Biz→Deploy rsync
pipeline_rsync_tc_report_leaf_from_biz() {
	_pl_rsync_tc_report_leaf from_biz "$@"
}

# TC 리포트 전체 트리 Biz→Deploy rsync (remote_reports=.../report/runs/viola)
pipeline_rsync_tc_report_all_from_biz() {
	local local_base="$1" remote_reports="$2"
	_pl_rsync_setup
	mkdir -p "${local_base%/}" || return 1
	# shellcheck disable=SC2086
	rsync -az --inplace ${PIPELINE_RSYNC_TC_REPORT_EXTRA:-} -e "$_PL_RSYNC_E" \
		"${_PL_RSYNC_TGT}:${remote_reports%/}/" "${local_base%/}/"
}

# 시나리오 번호 → TC 리포트 상위 폴더명 (scenario_1, scenario_abn, …)
pipeline_tc_report_folder_prefix_for_scenario() {
	case "$1" in
		abn) echo "scenario_abn" ;;
		[0-9]*) echo "scenario_${1}" ;;
		*) echo "" ;;
	esac
}

# report/runs/viola 하위 TC run leaf 목록 수집
_pl_tc_report_collect_leaf_dirs() {
	local base="$1"
	local -n _out_ref="$2"
	local d scen run

	_out_ref=()
	shopt -s nullglob
	for d in "$base"/*; do
		[[ -d "$d" ]] || continue
		if _pl_tc_report_has_raw_tsv "$d"; then
			_out_ref+=("$(basename "$d")")
			continue
		fi
		scen="$(basename "$d")"
		for run in "$d"/*; do
			[[ -d "$run" ]] && _pl_tc_report_has_raw_tsv "$run" \
				&& _out_ref+=("$scen/$(basename "$run")")
		done
	done
	shopt -u nullglob
	mapfile -t _out_ref < <(printf '%s\n' "${_out_ref[@]}" | sort)
}

# 시나리오 필터로 TC run leaf 목록 축소
_pl_tc_report_filter_by_scenario() {
	local scen_filter="$1"
	local -n _dirs_ref="$2"
	local _prefix d

	[[ -n "$scen_filter" ]] || return 0
	_prefix="$(pipeline_tc_report_folder_prefix_for_scenario "$scen_filter")"
	[[ -n "$_prefix" ]] || return 0

	local -a _filtered=()
	for d in "${_dirs_ref[@]}"; do
		[[ "$d" == "${_prefix}/"* || "$d" == "$_prefix" ]] && _filtered+=("$d")
	done
	_dirs_ref=("${_filtered[@]}")
}

# TC run 폴더 선택 → 변수 기록 (비TTY는 env, $3=시나리오 번호로 목록 필터)
pipeline_prompt_select_tc_report_folder() {
	local viola_root="$1" out_var="${2:-PIPELINE_SELECTED_TC_REPORT_LEAF}" scen_filter="${3:-}"
	local base repo_root _sel_prompt
	local -a dirs=()
	local i sel _n

	repo_root="$(cd "$viola_root/../.." && pwd)" || return 1
	base="${TC_REPORT_RESULTS_ROOT:-$repo_root/report}/runs/viola"
	mkdir -p "$base" 2>/dev/null || true

	if [[ ! -t 0 ]]; then
		printf -v "$out_var" '%s' "${PIPELINE_TC_REPORT_SYNC_LEAF:-}"
		return 0
	fi

	_pl_tc_report_collect_leaf_dirs "$base" dirs
	_pl_tc_report_filter_by_scenario "$scen_filter" dirs

	_pipeline_ui_section "TC 리포트 동기화 설정"
	echo "   ℹ️ K8S 클러스터 내 검증 결과를 동기화할 TC 리포트를 선택하세요."
	echo ""

	for ((i = 0; i < ${#dirs[@]}; i++)); do
		_n=$((i + 1))
		if ((_n < 10)); then
			printf "   ${CYAN:-}[%d]${NC:-}  %s\n" "$_n" "${dirs[$i]}"
		else
			printf "   ${CYAN:-}[%d]${NC:-} %s\n" "$_n" "${dirs[$i]}"
		fi
	done
	[[ ${#dirs[@]} -gt 0 ]] && echo ""
	echo -e "   ${CYAN:-}[0]${NC:-} TC 리포트 동기화 안 함"
	echo -e "   ${CYAN:-}[b]${NC:-} 뒤로가기"
	echo ""

	_sel_prompt="   리포트 선택 (0"
	[[ ${#dirs[@]} -gt 0 ]] && _sel_prompt+=", 1~${#dirs[@]}"
	_sel_prompt+=" / b) > "

	while true; do
		read -r -p "$_sel_prompt" sel || true
		sel="${sel//[[:space:]]/}"
		[[ "$sel" == "b" || "$sel" == "B" ]] && return 2
		[[ -z "$sel" ]] && sel=0
		if [[ "$sel" == "0" ]]; then
			printf -v "$out_var" '%s' ""
			echo ""
			ui_divider light section
			return 0
		fi
		if [[ ${#dirs[@]} -eq 0 ]]; then
			echo -e "${YELLOW:-}   ⚠️ 잘못된 입력입니다. 0 또는 b 중에서 입력해 주세요.${NC:-}"
			_pl_reprompt_clear
			continue
		fi
		if ! [[ "$sel" =~ ^[0-9]+$ ]] || ((sel < 1 || sel > ${#dirs[@]})); then
			echo -e "${YELLOW:-}   ⚠️ 잘못된 입력입니다. 0~${#dirs[@]} 또는 b 중에서 입력해 주세요.${NC:-}"
			_pl_reprompt_clear
			continue
		fi
		printf -v "$out_var" '%s' "${dirs[$((sel - 1))]}"
		echo ""
		ui_divider light section
		return 0
	done
}
