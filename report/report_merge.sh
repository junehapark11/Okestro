#!/bin/bash
# report/report_merge.sh - TC final_result CSV merge + 제품별/최종 통합 결과서(XLSX)
# Entry: run.sh [3] 결과서 생성

# 한글 environment / 파일명 slug — C locale 이면 UTF-8 이 _ 로 깨져 파일명 중복·깨짐 발생
export LC_ALL="${LC_ALL:-C.UTF-8}"
export LANG="${LANG:-C.UTF-8}"
case "$LC_ALL" in
    C|C.*|POSIX|POSIX.*)
        export LC_ALL=C.UTF-8
        export LANG=C.UTF-8
        ;;
esac

_RM_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_RM_REPO_ROOT="${REPORT_MERGE_REPO_ROOT:-$(cd "${_RM_SCRIPT_DIR}/.." && pwd)}"
_RM_AWK="${_RM_SCRIPT_DIR}/report_merge.awk"
if [[ -z "${REPORT_MERGE_RESULTS_ROOT:-}" && -d "${_RM_REPO_ROOT}/../report/runs" ]]; then
    REPORT_MERGE_RESULTS_ROOT="$(cd "${_RM_REPO_ROOT}/../report" && pwd)"
fi
_RM_RESULTS_ROOT="${REPORT_MERGE_RESULTS_ROOT:-${_RM_REPO_ROOT}/report}"
_RM_PRODUCT_BASE="${_RM_RESULTS_ROOT}/runs"
_RM_OUT_BASE="${_RM_RESULTS_ROOT}/output"
_RM_MASTER_TC_TEMPLATE="${_RM_REPO_ROOT}/report/templates/Integration_Test_Result_Template.xlsx"

# shellcheck source=/dev/null
[[ -f "${_RM_SCRIPT_DIR}/tc_report_environment.sh" ]] && source "${_RM_SCRIPT_DIR}/tc_report_environment.sh"

# ---------------------------------------------------------------------------
# 스캔 / 선택 상태
# ---------------------------------------------------------------------------
declare -a _RM_SCENARIOS=()
declare -a _RM_KEYS=()       # scenario|run_id
declare -a _RM_CSV_PATHS=()
declare -a _RM_ENVIRONMENTS=()
declare -a _RM_PASS_COUNTS=()
declare -a _RM_FAIL_COUNTS=()
declare -a _RM_SKIP_COUNTS=()

declare -A _RM_PICKED_RUN=()
declare -A _RM_PICKED_CSV=()
declare -A _RM_PICKED_ENV=()

_RM_PRODUCT=""
_RM_PRODUCT_LABEL=""
declare -a _RM_SELECTED_ENVS=()

declare -A _RM_UTF8_CSV_CACHE=()
declare -a _RM_UTF8_CSV_TEMPS=()

_RM_FILL_PRODUCT=""
_RM_FILL_PRODUCT_LABEL=""
_RM_FILL_ENV_SLUG=""
declare -a _RM_FILL_CSVS=()
declare -a _RM_FILL_ENV_SLUGS=()
_RM_MASTER_TC_TARGET=""
declare -a _RM_FINAL_XLSX_PATHS=()
declare -a _RM_FINAL_PRODUCTS=()
_RM_FINAL_TARGET=""
_RM_FILL_FAIL_CAUSE=""
_RM_FILL_FAIL_PATH=""
_RM_FILL_FAIL_HINT=""
_RM_FILL_FAIL_OS=""
_RM_FILL_FAIL_ARCH=""

# ---------------------------------------------------------------------------
# UI
# ---------------------------------------------------------------------------
rm__thin_div() {
    ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
}

rm__opt() {
    echo -e "  ${CYAN:-}[$1]${NC:-} $2"
}

rm__nav_back_main() {
    rm__opt b "이전 단계로 돌아가기"
    rm__opt 0 "메인 메뉴로 돌아가기"
    echo ""
}

# return 1=[b] 이전, 10=[0] 메인
# $1=경고 제목, 나머지=본문(있으면 3칸 들여쓰기)
rm__warn_nav_back_main() {
    local msg="$1"
    shift
    local choice line
    while true; do
        clear
        UI_TARGET_PRODUCT="REPORT" print_header 2>/dev/null || true
        echo -e "${YELLOW:-}${msg}${NC:-}"
        echo ""
        if (($# > 0)); then
            for line in "$@"; do
                echo "   ${line}"
            done
            echo ""
        fi
        rm__nav_back_main
        choice="$(rm__read_choice)"
        case "$choice" in
            b) return 1 ;;
            0) return 10 ;;
            *) rm__pause_invalid ;;
        esac
    done
}

# $1=crumb(📍 뒤) $2=prompt(▶ 뒤) 나머지=안내 bullet
rm__screen_open() {
    local crumb="$1"
    local prompt="$2"
    shift 2
    local line
    clear
    UI_TARGET_PRODUCT="REPORT" print_header 2>/dev/null || true
    echo "📍 ${crumb}"
    echo ""
    echo "ℹ️ 작업 안내"
    for line in "$@"; do
        echo -e "   • ${line}"
    done
    echo ""
    rm__thin_div
    echo "▶  ${prompt}"
    rm__thin_div
    echo ""
}

rm__normalize_choice() {
    local c="${1//[[:space:]]/}"
    c="${c//$'\r'/}"
    c="${c//$'\xEF\xBB\xBF'/}"
    [[ "$c" == "０" ]] && c="0"
    [[ "$c" == "１" ]] && c="1"
    [[ "$c" == "２" ]] && c="2"
    [[ "$c" == "３" ]] && c="3"
    [[ "$c" == "４" ]] && c="4"
    [[ "$c" == "ｒ" || "$c" == "Ｒ" ]] && c="r"
    [[ "$c" == "ｓ" || "$c" == "Ｓ" ]] && c="s"
    [[ "$c" == "ｍ" || "$c" == "Ｍ" || "$c" == "M" ]] && c="m"
    [[ "$c" == "ｅ" || "$c" == "Ｅ" ]] && c="e"
    [[ "$c" == "ｆ" || "$c" == "Ｆ" ]] && c="f"
    [[ "$c" == "ａ" || "$c" == "Ａ" || "$c" == "A" ]] && c="a"
    [[ "$c" == "ｂ" || "$c" == "Ｂ" || "$c" == "B" ]] && c="b"
    printf '%s' "$c"
}

rm__read_choice() {
    local prompt="${1:-Select > }"
    local choice
    read -rp "$prompt" choice
    rm__normalize_choice "$choice"
}

rm__pause_invalid() {
    echo -e "${YELLOW:-}⚠️ 잘못된 입력입니다. 다시 시도해주세요.${NC:-}"
    sleep 1
}

rm__join() {
    local sep="$1" s="" item
    shift
    for item in "$@"; do
        [[ -n "$s" ]] && s+="$sep"
        s+="$item"
    done
    printf '%s' "$s"
}

# ---------------------------------------------------------------------------
# 제품 / 환경 이름
# ---------------------------------------------------------------------------
rm__print_product_options() {
    rm__opt 1 "CONTRABASS"
    rm__opt 2 "VIOLA"
    rm__opt 3 "CONTRABASS SDS+ (CEPH)"
}

# stdout: id<TAB>label
rm__product_choice() {
    case "$1" in
        1) printf '%s\t%s' "contrabass" "CONTRABASS" ;;
        2) printf '%s\t%s' "viola" "VIOLA" ;;
        3) printf '%s\t%s' "ceph" "CONTRABASS SDS+ (CEPH)" ;;
        *) return 1 ;;
    esac
}

rm__fill_product_filename() {
    case "${1:-}" in
        contrabass) printf '%s' "CONTRABASS" ;;
        viola)      printf '%s' "VIOLA" ;;
        ceph)       printf '%s' "SDS+" ;;
        *)          printf '%s' "${1:-unknown}" ;;
    esac
}

# 빈 값은 merge 표시용 "(미지정)". 그 외는 tc_report_normalize_environment 재사용.
rm__normalize_environment() {
    local env="${1:-}"
    env="${env//$'\xEF\xBB\xBF'/}"
    env="${env//$'\xEF\xBF\xBD'/}"
    env="${env//$'\r'/}"
    env="${env#"${env%%[![:space:]]*}"}"
    env="${env%"${env##*[![:space:]]}"}"
    if [[ -z "${env//[[:space:]]/}" ]]; then
        printf '%s' "(미지정)"
        return 0
    fi
    env="$(printf '%s' "$env" | LC_ALL=C.UTF-8 sed 's/[[:cntrl:]]//g')"
    if declare -F tc_report_normalize_environment >/dev/null 2>&1; then
        tc_report_normalize_environment "$env"
        return 0
    fi
    printf '%s' "$env"
}

rm__env_filename_slug() {
    local env slug
    env="$(rm__normalize_environment "${1:-unknown}")"
    slug="$(printf '%s' "$env" | tr '/\\' '__' | tr ' ' '_' | tr -d '\n')"
    slug="$(printf '%s' "$slug" | LC_ALL=C.UTF-8 sed 's/[[:cntrl:]]/_/g')"
    [[ -z "$slug" ]] && slug="unknown"
    printf '%s' "$slug"
}

rm__env_slug_display() {
    printf '%s' "${1//_/ }"
}

rm__output_path_for_env() {
    local slug pname
    slug="$(rm__env_filename_slug "$1")"
    pname="$(rm__fill_product_filename "${_RM_PRODUCT}")"
    printf '%s' "${_RM_OUT_BASE}/${pname}_통합테스트결과_${slug}.csv"
}

rm__selected_envs_guide() {
    if ((${#_RM_SELECTED_ENVS[@]} == 0)); then
        printf '%s' "(미선택)"
        return 0
    fi
    rm__join ", " "${_RM_SELECTED_ENVS[@]}"
}

rm__fill_selected_results_guide() {
    local s out=()
    for s in "${_RM_FILL_ENV_SLUGS[@]}"; do
        out+=("$(rm__env_slug_display "$s")")
    done
    rm__join ", " "${out[@]}"
}

# ---------------------------------------------------------------------------
# CSV / awk
# ---------------------------------------------------------------------------
# gawk+C.UTF-8 은 Linux/WSL에서 한글 처리용. Apple awk는 같은 로케일에서 towc 로 죽으므로 C(바이트)로 둔다.
rm__run_awk() {
    if awk --version 2>&1 | grep -qi 'GNU Awk'; then
        LC_ALL=C.UTF-8 LANG=C.UTF-8 GAWK_NO_UTF8_CHECK=1 awk "$@"
    else
        LC_ALL=C LANG=C awk "$@"
    fi
}

rm__cleanup_utf8_csv() {
    local t
    for t in "${_RM_UTF8_CSV_TEMPS[@]}"; do
        rm -f "$t"
    done
}

# final/api/post CSV — UTF-8 아니면 CP949 등에서 변환 (scenario_abn 등 레거시 산출물)
rm__ensure_utf8_csv() {
    local src="$1"
    [[ -f "$src" ]] || return 1
    [[ -n "${_RM_UTF8_CSV_CACHE[$src]+x}" ]] && {
        printf '%s' "${_RM_UTF8_CSV_CACHE[$src]}"
        return 0
    }

    if iconv -f UTF-8 -t UTF-8 "$src" -o /dev/null 2>/dev/null; then
        _RM_UTF8_CSV_CACHE[$src]="$src"
        printf '%s' "$src"
        return 0
    fi

    local tmp
    tmp="$(mktemp "${TMPDIR:-/tmp}/rm_utf8.XXXXXX.csv")"
    _RM_UTF8_CSV_TEMPS+=("$tmp")

    if iconv -f CP949 -t UTF-8 "$src" -o "$tmp" 2>/dev/null \
        || iconv -f EUC-KR -t UTF-8 "$src" -o "$tmp" 2>/dev/null \
        || iconv -f UTF-8 -t UTF-8//IGNORE "$src" -o "$tmp" 2>/dev/null; then
        _RM_UTF8_CSV_CACHE[$src]="$tmp"
        printf '%s' "$tmp"
        return 0
    fi

    rm -f "$tmp"
    _RM_UTF8_CSV_CACHE[$src]="$src"
    printf '%s' "$src"
}

rm__csv_primary_environment() {
    local csv="$1" utf8
    [[ -f "$csv" && -f "$_RM_AWK" ]] || { echo "(미지정)"; return 1; }
    utf8="$(rm__ensure_utf8_csv "$csv")" || { echo "(미지정)"; return 1; }
    rm__normalize_environment "$(rm__run_awk -f "$_RM_AWK" -v mode=environment "$utf8" 2>/dev/null)"
}

rm__csv_pass_fail() {
    local csv="$1" utf8
    [[ -f "$csv" && -f "$_RM_AWK" ]] || { echo "0 0 0"; return 1; }
    utf8="$(rm__ensure_utf8_csv "$csv")" || { echo "0 0 0"; return 1; }
    rm__run_awk -f "$_RM_AWK" -v mode=passfail "$utf8" 2>/dev/null || echo "0 0 0"
}

rm__load_pass_fail() {
    local csv="$1"
    local -n _pf_pass=$2 _pf_fail=$3 _pf_skip=$4
    local stats
    stats="$(rm__csv_pass_fail "$csv")"
    read -r _pf_pass _pf_fail _pf_skip <<<"$stats"
    _pf_pass="${_pf_pass:-0}"
    _pf_fail="${_pf_fail:-0}"
    _pf_skip="${_pf_skip:-0}"
}

rm__csv_has_data_rows() {
    local csv="$1" pass fail skip
    [[ -f "$csv" ]] || return 1
    rm__load_pass_fail "$csv" pass fail skip
    [[ $((pass + fail + skip)) -gt 0 ]]
}

# contrabass: api 필수 · viola: api 필수 + post_result 파일 존재 (post 스텝 없으면 CSV는 헤더만)
rm__run_has_required_phases() {
    local run_dir="$1"
    local product="$2"

    shopt -s nullglob
    local api_files=("$run_dir"/api_result_*.csv)
    local post_files=("$run_dir"/post_result_*.csv)
    shopt -u nullglob

    [[ ${#api_files[@]} -gt 0 ]] || return 1
    rm__csv_has_data_rows "${api_files[0]}" || return 1

    if [[ "$product" == "viola" ]]; then
        [[ ${#post_files[@]} -gt 0 ]] || return 1
    fi
    return 0
}

# ---------------------------------------------------------------------------
# 스캔
# ---------------------------------------------------------------------------
rm__scan_product() {
    local product="$1"
    local base="${_RM_PRODUCT_BASE}/${product}"

    _RM_SCENARIOS=()
    _RM_KEYS=()
    _RM_CSV_PATHS=()
    _RM_ENVIRONMENTS=()
    _RM_PASS_COUNTS=()
    _RM_FAIL_COUNTS=()
    _RM_SKIP_COUNTS=()

    [[ -d "$base" ]] || return 1

    local scen_dir scen run_dir final_csv run_id env pass fail skip key
    local -A _seen_scen=()

    while IFS= read -r -d '' final_csv; do
        run_dir="$(dirname "$final_csv")"
        scen_dir="$(dirname "$run_dir")"
        scen="$(basename "$scen_dir")"
        run_id="$(basename "$run_dir")"

        rm__run_has_required_phases "$run_dir" "$product" || continue

        env="$(rm__csv_primary_environment "$final_csv")"
        [[ "$env" == "MIXED" ]] && continue
        env="$(rm__normalize_environment "$env")"

        rm__load_pass_fail "$final_csv" pass fail skip

        key="${scen}|${run_id}"
        _RM_KEYS+=("$key")
        _RM_CSV_PATHS+=("$(rm__ensure_utf8_csv "$final_csv")")
        _RM_ENVIRONMENTS+=("$env")
        _RM_PASS_COUNTS+=("$pass")
        _RM_FAIL_COUNTS+=("$fail")
        _RM_SKIP_COUNTS+=("$skip")

        if [[ -z "${_seen_scen[$scen]+x}" ]]; then
            _seen_scen["$scen"]=1
            _RM_SCENARIOS+=("$scen")
        fi
    done < <(find "$base" -mindepth 3 -maxdepth 3 -type f -name 'final_result_*.csv' -print0 2>/dev/null | sort -z)

    ((${#_RM_SCENARIOS[@]} > 0)) || return 1

    local sorted=()
    mapfile -t sorted < <(printf '%s\n' "${_RM_SCENARIOS[@]}" | sort)
    _RM_SCENARIOS=("${sorted[@]}")
    return 0
}

rm__index_keys_for_scenario() {
    local target_scen="$1"
    local filter_env="${2:-}"
    local -n _out_ref=$3
    _out_ref=()
    local i scen env
    for i in "${!_RM_KEYS[@]}"; do
        scen="${_RM_KEYS[$i]%%|*}"
        [[ "$scen" == "$target_scen" ]] || continue
        env="${_RM_ENVIRONMENTS[$i]}"
        if [[ -n "$filter_env" && "$env" != "$filter_env" ]]; then
            continue
        fi
        _out_ref+=("$i")
    done
}

rm__collect_environments() {
    local -A _env_map=()
    local env i
    for i in "${!_RM_ENVIRONMENTS[@]}"; do
        _env_map["${_RM_ENVIRONMENTS[$i]}"]=1
    done
    local -a envs=()
    mapfile -t envs < <(printf '%s\n' "${!_env_map[@]}" | sort)
    ENV_LIST=("${envs[@]}")
}

# ---------------------------------------------------------------------------
# 선택 상태
# ---------------------------------------------------------------------------
rm__pick_key() {
    printf '%s|%s' "${1:-}" "${2:-}"
}

rm__clear_picks() {
    _RM_PICKED_RUN=()
    _RM_PICKED_CSV=()
    _RM_PICKED_ENV=()
}

rm__format_run_stamp() {
    local rid="${1:-}"
    if [[ "$rid" =~ ^([0-9]{4})([0-9]{2})([0-9]{2})_([0-9]{2})([0-9]{2})([0-9]{2})$ ]]; then
        printf '%s-%s-%s %s:%s' \
            "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" \
            "${BASH_REMATCH[4]}" "${BASH_REMATCH[5]}"
        return 0
    fi
    printf '%s' "$rid"
}

# 선택 결과 확인 표 — Scenario 열 고정 폭 (긴 시나리오명이 뒤 열을 밀지 않도록)
_RM_PREVIEW_SCENARIO_WIDTH=22

rm__preview_scenario_cell() {
    local text="${1:-}"
    local w="${2:-$_RM_PREVIEW_SCENARIO_WIDTH}"
    if ((${#text} <= w)); then
        printf '%s' "$text"
        return 0
    fi
    if (( w <= 3 )); then
        printf '%.*s' "$w" "$text"
        return 0
    fi
    printf '%s...' "${text:0:$((w - 3))}"
}

# PASS/FAIL/SKIP 한 줄 — Run Time ｜ Result ｜ Environment (SKIP = SKIP·BLOCK 합산)
rm__format_pass_fail_line() {
    local stamp pass fail skip env
    stamp="$(rm__format_run_stamp "$1")"
    pass="${2:-0}"
    fail="${3:-0}"
    skip="${4:-0}"
    env="${5:-}"
    if [[ -n "$env" ]]; then
        printf '%s ｜ PASS %s / FAIL %s / SKIP %s ｜ %s' "$stamp" "$pass" "$fail" "$skip" "$env"
    else
        printf '%s ｜ PASS %s / FAIL %s / SKIP %s' "$stamp" "$pass" "$fail" "$skip"
    fi
}

# 스캔 인덱스로 pick 기록. 표시용 한 줄은 _RM_PICK_LINE 에 저장.
# 주의: $(rm__assign_pick ...) 서브셸로 호출하면 pick 이 유실되므로 직접 호출할 것.
rm__assign_pick() {
    local i="$1" scen="$2"
    local key run_part pick_env pick_key
    key="${_RM_KEYS[$i]}"
    run_part="${key#*|}"
    pick_env="${_RM_ENVIRONMENTS[$i]}"
    pick_key="$(rm__pick_key "$pick_env" "$scen")"
    _RM_PICKED_RUN["$pick_key"]="$run_part"
    _RM_PICKED_CSV["$pick_key"]="${_RM_CSV_PATHS[$i]}"
    _RM_PICKED_ENV["$pick_key"]="$pick_env"
    _RM_PICK_LINE="$(rm__format_pass_fail_line "$run_part" \
        "${_RM_PASS_COUNTS[$i]}" "${_RM_FAIL_COUNTS[$i]}" "${_RM_SKIP_COUNTS[$i]:-0}" "$pick_env")"
}

# 복수 선택: "1,2,3" / "1" → PARSE_IDXS (1-based, 중복 제거·선택 순서 유지)
rm__parse_multi_choice() {
    local raw="$1"
    local max="$2"
    local token cleaned
    local -a tokens=()
    declare -g -a PARSE_IDXS=()
    declare -A seen=()

    raw="$(rm__normalize_choice "$raw")"
    raw="${raw// /}"
    [[ -z "$raw" ]] && return 1
    [[ "$raw" == "0" ]] && { PARSE_IDXS=(0); return 0; }

    IFS=',' read -ra tokens <<< "$raw"
    for token in "${tokens[@]}"; do
        cleaned="${token//[[:space:]]/}"
        [[ -z "$cleaned" ]] && continue
        [[ "$cleaned" =~ ^[0-9]+$ ]] || return 1
        (( cleaned < 1 || cleaned > max )) && return 1
        [[ -n "${seen[$cleaned]:-}" ]] && continue
        seen[$cleaned]=1
        PARSE_IDXS+=("$cleaned")
    done
    ((${#PARSE_IDXS[@]} >= 1))
}

rm__picked_keys_sorted() {
    PICKED_KEYS=()
    local env scen k
    for env in "${_RM_SELECTED_ENVS[@]}"; do
        for scen in "${_RM_SCENARIOS[@]}"; do
            k="$(rm__pick_key "$env" "$scen")"
            [[ -n "${_RM_PICKED_RUN[$k]+x}" ]] && PICKED_KEYS+=("$k")
        done
    done
}

rm__group_picks_by_env() {
    declare -g -a _RM_ENV_GROUP_ORDER=()
    local -A _seen=()
    local k env
    for k in "${PICKED_KEYS[@]}"; do
        env="${_RM_PICKED_ENV[$k]}"
        if [[ -z "${_seen[$env]+x}" ]]; then
            _seen["$env"]=1
            _RM_ENV_GROUP_ORDER+=("$env")
        fi
    done
}

# ---------------------------------------------------------------------------
# XLSX
# ---------------------------------------------------------------------------
rm__master_tc_output_path() {
    local product="$1"
    local env_slug="${2:-통합}"
    local pname
    pname="$(rm__fill_product_filename "$product")"
    [[ -z "$env_slug" ]] && env_slug="통합"
    printf '%s' "${_RM_OUT_BASE}/${pname}_통합테스트결과서_${env_slug}.xlsx"
}

rm__merge_csv_env_slug() {
    local product="$1"
    local path="$2"
    local pname base rest
    pname="$(rm__fill_product_filename "$product")"
    base="${path##*/}"
    rest="${base#${pname}_통합테스트결과_}"
    rest="${rest%.csv}"
    rest="${rest%.CSV}"
    [[ -z "$rest" ]] && rest="unknown"
    printf '%s' "$rest"
}

rm__list_merge_csvs() {
    local product="$1"
    local pname f
    pname="$(rm__fill_product_filename "$product")"
    MERGE_CSV_LIST=()
    shopt -s nullglob
    for f in "${_RM_OUT_BASE}/${pname}_통합테스트결과_"*.csv; do
        [[ -f "$f" ]] || continue
        MERGE_CSV_LIST+=("$f")
    done
    shopt -u nullglob
    (( ${#MERGE_CSV_LIST[@]} > 0 ))
}

rm__fill_fail_reset() {
    _RM_FILL_FAIL_CAUSE=""
    _RM_FILL_FAIL_PATH=""
    _RM_FILL_FAIL_HINT=""
    _RM_FILL_FAIL_OS=""
    _RM_FILL_FAIL_ARCH=""
}

rm__fill_fail_set() {
    rm__fill_fail_reset
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --cause) _RM_FILL_FAIL_CAUSE="$2"; shift 2 ;;
            --path)  _RM_FILL_FAIL_PATH="$2"; shift 2 ;;
            --hint)  _RM_FILL_FAIL_HINT="$2"; shift 2 ;;
            --os)    _RM_FILL_FAIL_OS="$2"; shift 2 ;;
            --arch)  _RM_FILL_FAIL_ARCH="$2"; shift 2 ;;
            *) shift ;;
        esac
    done
}

rm__echo_fill_fail() {
    [[ -n "${_RM_FILL_FAIL_CAUSE}" ]] || _RM_FILL_FAIL_CAUSE="테스트 결과를 Excel 결과서에 반영하지 못했습니다."
    echo ""
    echo -e "${RED:-}❌ 통합 결과서 생성 실패${NC:-}"
    echo ""
    echo "   원인: ${_RM_FILL_FAIL_CAUSE}"
    [[ -n "${_RM_FILL_FAIL_PATH}" ]] && echo "   경로: ${_RM_FILL_FAIL_PATH}"
    [[ -n "${_RM_FILL_FAIL_OS}" ]] && echo "   OS: ${_RM_FILL_FAIL_OS}"
    [[ -n "${_RM_FILL_FAIL_ARCH}" ]] && echo "   Architecture: ${_RM_FILL_FAIL_ARCH}"
    [[ -n "${_RM_FILL_FAIL_HINT}" ]] && echo "   확인: ${_RM_FILL_FAIL_HINT}"
    echo ""
    echo ""
    echo -e "${CYAN:-}[Enter]${NC:-} 결과서 생성 메뉴로 돌아가기"
    read -rp "" _
    clear
}

rm__ensure_master_tc_copy() {
    local dest="$1"
    local src="$_RM_MASTER_TC_TEMPLATE"
    local dest_dir="$_RM_OUT_BASE"

    if [[ ! -f "$src" ]]; then
        rm__fill_fail_set --cause "결과서 템플릿을 찾을 수 없습니다." --path "$src"
        return 1
    fi
    if ! mkdir -p "$dest_dir"; then
        rm__fill_fail_set --cause "결과서 저장 디렉터리를 생성할 수 없습니다." --path "$dest_dir"
        return 1
    fi
    if cp -f "$src" "$dest"; then
        return 0
    fi
    rm__fill_fail_set \
        --cause "결과서 파일을 준비할 수 없습니다." \
        --path "$dest" \
        --hint "파일이 Excel 등에서 열려 있으면 닫고 다시 시도해주세요."
    return 1
}

rm__report_xlsx_arch_dir() {
    local os m
    os="$(uname -s 2>/dev/null || echo unknown)"
    m="$(uname -m 2>/dev/null || echo unknown)"
    case "$os" in
        Linux) os="linux" ;;
        Darwin) os="darwin" ;;
        *)
            rm__fill_fail_set --cause "현재 운영체제는 결과서 생성을 지원하지 않습니다." --os "$os"
            return 1
            ;;
    esac
    case "$m" in
        x86_64|amd64) m="amd64" ;;
        aarch64|arm64) m="arm64" ;;
        *)
            rm__fill_fail_set --cause "현재 시스템 아키텍처는 결과서 생성을 지원하지 않습니다." --arch "$m"
            return 1
            ;;
    esac
    printf '%s' "${os}-${m}"
}

rm__report_xlsx_fill_bin() {
    local arch_dir bin
    arch_dir="$(rm__report_xlsx_arch_dir)" || return 1
    bin="${_RM_REPO_ROOT}/tools/report/${arch_dir}/report_xlsx_fill"
    if [[ ! -f "$bin" ]]; then
        rm__fill_fail_set --cause "결과서 생성에 필요한 실행 파일을 찾을 수 없습니다." --path "$bin"
        return 1
    fi
    chmod +x "$bin" 2>/dev/null || true
    printf '%s' "$bin"
}

rm__run_fill_master_tc() {
    local xlsx="$1"
    local product="$2"
    shift 2
    local -a csvs=("$@")
    local fill_bin c fill_err

    [[ -f "$xlsx" ]] || {
        rm__fill_fail_set --cause "결과서 파일을 찾을 수 없습니다." --path "$xlsx"
        return 1
    }
    ((${#csvs[@]} >= 1)) || {
        rm__fill_fail_set --cause "결과서에 반영할 입력 파일이 없습니다."
        return 1
    }
    for c in "${csvs[@]}"; do
        [[ -f "$c" ]] || {
            rm__fill_fail_set --cause "입력 파일을 찾을 수 없습니다." --path "$c"
            return 1
        }
    done
    fill_bin="$(rm__report_xlsx_fill_bin)" || return 1

    local -a args=(--xlsx "$xlsx" --product "$product")
    for c in "${csvs[@]}"; do
        args+=(--csv "$c")
    done
    fill_err="$("$fill_bin" "${args[@]}" 2>&1 >/dev/null)" || {
        if [[ "$fill_err" == *"시트"* ]]; then
            rm__fill_fail_set --cause "테스트 결과를 반영할 시트를 확인할 수 없습니다."
        else
            rm__fill_fail_set --cause "테스트 결과를 Excel 결과서에 반영하지 못했습니다."
        fi
        return 1
    }
    return 0
}

rm__resolve_product_sheet() {
    local xlsx="$1"
    local product="$2"
    local fill_bin sheet
    fill_bin="$(rm__report_xlsx_fill_bin)" || return 1
    sheet="$("$fill_bin" --xlsx "$xlsx" --product "$product" --resolve-sheet 2>/dev/null)" || return 1
    sheet="${sheet//$'\r'/}"
    sheet="${sheet%%$'\n'*}"
    [[ -n "$sheet" ]] || return 1
    printf '%s' "$sheet"
}

rm__report_xlsx_merge_bin() {
    local arch_dir bin
    arch_dir="$(rm__report_xlsx_arch_dir)" || return 1
    bin="${_RM_REPO_ROOT}/tools/report/${arch_dir}/report_xlsx_merge"
    if [[ ! -f "$bin" ]]; then
        rm__fill_fail_set --cause "최종 결과서 생성에 필요한 실행 파일을 찾을 수 없습니다." --path "$bin"
        return 1
    fi
    chmod +x "$bin" 2>/dev/null || true
    printf '%s' "$bin"
}

# stdout: contrabass|viola|ceph — 파일명 prefix 로 제품 추정
rm__product_from_xlsx_filename() {
    local base="${1##*/}"
    case "$base" in
        CONTRABASS_*) printf '%s' "contrabass"; return 0 ;;
        VIOLA_*)      printf '%s' "viola"; return 0 ;;
        SDS+_*|SDS_* ) printf '%s' "ceph"; return 0 ;;
        *) return 1 ;;
    esac
}

rm__product_sort_rank() {
    case "${1:-}" in
        contrabass) printf '%s' "1" ;;
        viola)      printf '%s' "2" ;;
        ceph)       printf '%s' "3" ;;
        *)          printf '%s' "9" ;;
    esac
}

rm__list_product_xlsx() {
    local f
    PRODUCT_XLSX_LIST=()
    shopt -s nullglob
    for f in "${_RM_OUT_BASE}"/*_통합테스트결과서_*.xlsx; do
        [[ -f "$f" ]] || continue
        [[ "$f" == *_통합테스트결과서_최종.xlsx ]] && continue
        PRODUCT_XLSX_LIST+=("$f")
    done
    shopt -u nullglob
    (( ${#PRODUCT_XLSX_LIST[@]} > 0 ))
}

# 선택 제품(정렬됨) → CONTRABASS_VIOLA_통합테스트결과서_최종.xlsx
rm__final_merge_output_path() {
    local -a ids=("$@")
    local -a sorted=()
    local id rank i j tmp
    for id in "${ids[@]}"; do
        sorted+=("$id")
    done
    for ((i = 0; i < ${#sorted[@]} - 1; i++)); do
        for ((j = i + 1; j < ${#sorted[@]}; j++)); do
            if [[ "$(rm__product_sort_rank "${sorted[$i]}")" -gt "$(rm__product_sort_rank "${sorted[$j]}")" ]]; then
                tmp="${sorted[$i]}"
                sorted[$i]="${sorted[$j]}"
                sorted[$j]="$tmp"
            fi
        done
    done
    local -a names=()
    for id in "${sorted[@]}"; do
        names+=("$(rm__fill_product_filename "$id")")
    done
    local joined
    joined="$(rm__join "_" "${names[@]}")"
    printf '%s' "${_RM_OUT_BASE}/${joined}_통합테스트결과서_최종.xlsx"
}

rm__run_merge_final_xlsx() {
    local target="$1"
    shift
    local -a products=("$@")
    local -a paths=()
    local merge_bin p path i
    local -a args=(--template "$_RM_MASTER_TC_TEMPLATE" --output "$target")

    merge_bin="$(rm__report_xlsx_merge_bin)" || return 1

    for p in "${products[@]}"; do
        for i in "${!_RM_FINAL_PRODUCTS[@]}"; do
            [[ "${_RM_FINAL_PRODUCTS[$i]}" == "$p" ]] || continue
            path="${_RM_FINAL_XLSX_PATHS[$i]}"
            args+=(--xlsx "${p}=${path}")
            paths+=("$path")
            break
        done
    done

    ((${#paths[@]} >= 1)) || {
        rm__fill_fail_set --cause "병합할 제품별 결과서가 선택되지 않았습니다."
        return 1
    }

    for path in "${paths[@]}"; do
        [[ -f "$path" ]] || {
            rm__fill_fail_set --cause "입력 파일을 찾을 수 없습니다." --path "$path"
            return 1
        }
    done

    if ! mkdir -p "$_RM_OUT_BASE"; then
        rm__fill_fail_set --cause "결과서 저장 디렉터리를 생성할 수 없습니다." --path "$_RM_OUT_BASE"
        return 1
    fi

    if ! "$merge_bin" "${args[@]}" 2>&1; then
        rm__fill_fail_set --cause "최종 통합 결과서를 생성하지 못했습니다."
        return 1
    fi
    return 0
}

# return 0=완료, 1=이전, 10=메인
rm__final_screen_xlsx() {
    local choice i idx xlsx prod label j
    local -a labels=()
    local -a prod_ids=()

    if ! rm__list_product_xlsx; then
        rm__warn_nav_back_main \
            "⚠️ 최종 통합 결과서에 사용할 제품별 결과서가 없습니다." \
            "확인 경로: ${_RM_OUT_BASE}/" \
            "먼저 [2] 제품별 통합결과서 생성에서 결과서를 만들어주세요."
        return $?
    fi

    while true; do
        rm__screen_open \
            "메인 메뉴 ｜ 결과서 생성 ｜ 최종 통합 결과서 생성 ｜ 결과서 선택" \
            "최종 통합 결과서에 포함할 제품별 결과서를 선택하세요." \
            "선택한 제품별 Excel 결과서를 하나의 최종 통합 결과서로 병합합니다." \
            "여러 제품을 선택하면 하나의 Excel 파일로 통합됩니다."

        labels=()
        prod_ids=()
        i=1
        for xlsx in "${PRODUCT_XLSX_LIST[@]}"; do
            prod="$(rm__product_from_xlsx_filename "$xlsx" 2>/dev/null || true)"
            label="${xlsx##*/}"
            if [[ -n "$prod" ]]; then
                label="$(rm__fill_product_filename "$prod") (${xlsx##*/})"
            fi
            labels+=("$label")
            prod_ids+=("$prod")
            rm__opt "$i" "$label"
            echo ""
            ((i++)) || true
        done
        rm__opt a "전체 선택"
        echo ""
        rm__nav_back_main
        choice="$(rm__read_choice "Select (복수 선택 가능, 예: 1,2) > ")"

        case "$choice" in
            0) return 10 ;;
            b) return 1 ;;
            a)
                PARSE_IDXS=()
                for ((j = 1; j <= ${#PRODUCT_XLSX_LIST[@]}; j++)); do
                    PARSE_IDXS+=("$j")
                done
                ;;
            *)
                if ! rm__parse_multi_choice "$choice" "${#PRODUCT_XLSX_LIST[@]}"; then
                    rm__pause_invalid
                    continue
                fi
                [[ "${PARSE_IDXS[0]}" == "0" ]] && return 10
                ;;
        esac

        _RM_FINAL_XLSX_PATHS=()
        _RM_FINAL_PRODUCTS=()
        for idx in "${PARSE_IDXS[@]}"; do
            xlsx="${PRODUCT_XLSX_LIST[$((idx - 1))]}"
            prod="${prod_ids[$((idx - 1))]}"
            [[ -n "$prod" ]] || {
                rm__pause_invalid
                continue 2
            }
            _RM_FINAL_XLSX_PATHS+=("$xlsx")
            _RM_FINAL_PRODUCTS+=("$prod")
        done

        ((${#_RM_FINAL_PRODUCTS[@]} >= 1)) || continue

        declare -A _seen_prod=()
        for prod in "${_RM_FINAL_PRODUCTS[@]}"; do
            [[ -z "${_seen_prod[$prod]+x}" ]] || {
                echo -e "${YELLOW:-}⚠️ 동일 제품 결과서를 중복 선택할 수 없습니다.${NC:-}"
                sleep 1
                continue 2
            }
            _seen_prod["$prod"]=1
        done

        _RM_FINAL_TARGET="$(rm__final_merge_output_path "${_RM_FINAL_PRODUCTS[@]}")"
        return 0
    done
}

rm__wizard_final_xlsx() {
    local pick_rc xlsx_one prod_one
    local -a product_labels

    _RM_FINAL_XLSX_PATHS=()
    _RM_FINAL_PRODUCTS=()
    _RM_FINAL_TARGET=""

    while true; do
        rm__final_screen_xlsx
        pick_rc=$?
        [[ "$pick_rc" -eq 1 ]] && return 0
        [[ "$pick_rc" -eq 10 ]] && return 10
        [[ "$pick_rc" -ne 0 ]] && continue

        product_labels=()
        for prod_one in "${_RM_FINAL_PRODUCTS[@]}"; do
            product_labels+=("$(rm__fill_product_filename "$prod_one")")
        done
        rm__screen_open \
            "메인 메뉴 ｜ 결과서 생성 ｜ 최종 통합 결과서 생성 ｜ 결과서 생성" \
            "최종 통합 결과서를 생성합니다." \
            "선택한 제품별 Excel 결과서를 병합하여 최종 통합 결과서를 생성합니다." \
            "선택 제품: $(rm__join ", " "${product_labels[@]}")"
        echo "  📄 입력 파일"
        for xlsx_one in "${_RM_FINAL_XLSX_PATHS[@]}"; do
            echo "     ${xlsx_one##*/}"
        done
        echo ""
        echo "  📄 생성 파일"
        echo "     ${_RM_FINAL_TARGET}"
        echo ""
        echo ""
        echo "⏳ 최종 통합 결과서 생성 중..."
        echo ""

        rm__fill_fail_reset
        if [[ ! -f "$_RM_MASTER_TC_TEMPLATE" ]]; then
            rm__fill_fail_set --cause "결과서 템플릿을 찾을 수 없습니다." --path "$_RM_MASTER_TC_TEMPLATE"
            rm__echo_fill_fail
            return 0
        fi

        rm__run_merge_final_xlsx "$_RM_FINAL_TARGET" "${_RM_FINAL_PRODUCTS[@]}" || {
            rm__echo_fill_fail
            return 0
        }

        echo ""
        echo -e "${GREEN:-}✅ 최종 통합 결과서 생성 완료${NC:-}"
        echo ""
        echo "  📄 ${_RM_FINAL_TARGET}"
        echo ""
        echo ""
        echo -e "${CYAN:-}[Enter]${NC:-} 결과서 생성 메뉴로 돌아가기"
        read -rp "" _
        clear
        return 0
    done
}

# ---------------------------------------------------------------------------
# 화면: 제품별 통합 결과서 생성
# return 0=완료, 1=이전, 10=메인
# ---------------------------------------------------------------------------
rm__fill_screen_product() {
    local choice pair
    rm__screen_open \
        "메인 메뉴 ｜ 결과서 생성 ｜ 제품별 통합결과서 생성 ｜ 제품 선택" \
        "제품을 선택하세요." \
        "취합된 테스트 결과를 사용하여 Excel 통합 결과서를 생성합니다." \
        "결과서를 생성할 제품을 선택하세요."
    rm__print_product_options
    echo ""
    rm__nav_back_main
    while true; do
        choice="$(rm__read_choice)"
        case "$choice" in
            b) return 1 ;;
            0) return 10 ;;
            *)
                pair="$(rm__product_choice "$choice")" || {
                    rm__pause_invalid
                    printf '\033[2A\033[J'
                    continue
                }
                _RM_FILL_PRODUCT="${pair%%$'\t'*}"
                _RM_FILL_PRODUCT_LABEL="${pair#*$'\t'}"
                return 0
                ;;
        esac
    done
}

rm__fill_screen_csv() {
    local product="$_RM_FILL_PRODUCT"
    if ! rm__list_merge_csvs "$product"; then
        rm__warn_nav_back_main \
            "⚠️ 통합 결과서에 사용할 테스트 결과가 없습니다." \
            "확인 경로: ${_RM_OUT_BASE}/" \
            "먼저 [1] 테스트 결과 취합에서 해당 제품의 결과를 생성해주세요."
        return $?
    fi

    local i csv pass fail skip total choice j idx slug_one
    while true; do
        rm__screen_open \
            "메인 메뉴 ｜ 결과서 생성 ｜ 제품별 통합결과서 생성 ｜ ${_RM_FILL_PRODUCT_LABEL} ｜ 결과 선택" \
            "결과서에 포함할 테스트 결과를 선택하세요." \
            "통합 결과서에 포함할 테스트 결과를 선택하세요." \
            "여러 결과를 선택하면 하나의 Excel 결과서로 통합됩니다."

        i=1
        for csv in "${MERGE_CSV_LIST[@]}"; do
            rm__load_pass_fail "$csv" pass fail skip
            total=$((pass + fail + skip))
            rm__opt "$i" "${csv##*/}"
            echo "      Total TC ${total} ｜ PASS ${pass} / FAIL ${fail} / SKIP ${skip}"
            echo ""
            ((i++)) || true
        done
        rm__opt a "전체 선택"
        echo ""
        rm__nav_back_main
        choice="$(rm__read_choice "Select (복수 선택 가능, 예: 1,2) > ")"

        case "$choice" in
            0) return 10 ;;
            b) return 1 ;;
            a)
                PARSE_IDXS=()
                for ((j = 1; j <= ${#MERGE_CSV_LIST[@]}; j++)); do
                    PARSE_IDXS+=("$j")
                done
                ;;
            *)
                if ! rm__parse_multi_choice "$choice" "${#MERGE_CSV_LIST[@]}"; then
                    rm__pause_invalid
                    continue
                fi
                [[ "${PARSE_IDXS[0]}" == "0" ]] && return 10
                ;;
        esac

        _RM_FILL_CSVS=()
        _RM_FILL_ENV_SLUGS=()
        for idx in "${PARSE_IDXS[@]}"; do
            csv="${MERGE_CSV_LIST[$((idx - 1))]}"
            slug_one="$(rm__merge_csv_env_slug "$product" "$csv")"
            _RM_FILL_CSVS+=("$csv")
            _RM_FILL_ENV_SLUGS+=("$slug_one")
        done

        if ((${#_RM_FILL_CSVS[@]} == 1)); then
            _RM_FILL_ENV_SLUG="${_RM_FILL_ENV_SLUGS[0]}"
        else
            _RM_FILL_ENV_SLUG="통합"
        fi
        return 0
    done
}

rm__wizard_fill_xlsx() {
    local prod_rc csv_rc env_guide sheet_name csv_one

    _RM_FILL_PRODUCT=""
    _RM_FILL_PRODUCT_LABEL=""
    _RM_FILL_ENV_SLUG=""
    _RM_FILL_CSVS=()
    _RM_FILL_ENV_SLUGS=()
    _RM_MASTER_TC_TARGET=""

    while true; do
        rm__fill_screen_product
        prod_rc=$?
        [[ "$prod_rc" -eq 1 ]] && return 0
        [[ "$prod_rc" -eq 10 ]] && return 10
        [[ "$prod_rc" -ne 0 ]] && continue

        while true; do
            rm__fill_screen_csv
            csv_rc=$?
            [[ "$csv_rc" -eq 1 ]] && break
            [[ "$csv_rc" -eq 10 ]] && return 10
            [[ "$csv_rc" -ne 0 ]] && continue

            _RM_MASTER_TC_TARGET="$(rm__master_tc_output_path "$_RM_FILL_PRODUCT" "$_RM_FILL_ENV_SLUG")"
            env_guide="$(rm__fill_selected_results_guide)"
            sheet_name="$(rm__resolve_product_sheet "$_RM_MASTER_TC_TEMPLATE" "$_RM_FILL_PRODUCT" 2>/dev/null || true)"
            [[ -n "$sheet_name" ]] || sheet_name="(시트 확인 실패)"

            rm__screen_open \
                "메인 메뉴 ｜ 결과서 생성 ｜ 제품별 통합결과서 생성 ｜ ${_RM_FILL_PRODUCT_LABEL} ｜ 결과서 생성" \
                "통합 결과서를 생성합니다." \
                "선택한 테스트 결과를 사용하여 Excel 통합 결과서를 생성합니다." \
                "선택 결과: ${LIGHT_MAGENTA:-}${env_guide}${NC:-}"
            echo "  📄 입력 파일"
            for csv_one in "${_RM_FILL_CSVS[@]}"; do
                echo "     ${csv_one##*/}"
            done
            echo ""
            echo "  📊 반영 시트"
            echo "     ${sheet_name}"
            echo ""
            echo "  📄 생성 파일"
            echo "     ${_RM_MASTER_TC_TARGET}"
            echo ""
            echo ""
            echo "⏳ 제품별 통합 결과서 생성 중..."
            echo ""

            rm__fill_fail_reset
            rm__ensure_master_tc_copy "$_RM_MASTER_TC_TARGET" || {
                rm__echo_fill_fail
                return 0
            }
            rm__run_fill_master_tc "$_RM_MASTER_TC_TARGET" "$_RM_FILL_PRODUCT" "${_RM_FILL_CSVS[@]}" || {
                rm__echo_fill_fail
                return 0
            }
            echo ""
            echo -e "${GREEN:-}✅ 제품별 통합 결과서 생성 완료${NC:-}"
            echo ""
            echo "  📄 ${_RM_MASTER_TC_TARGET}"
            echo ""
            echo ""
            echo -e "${CYAN:-}[Enter]${NC:-} 결과서 생성 메뉴로 돌아가기"
            read -rp "" _
            clear
            return 0
        done
    done
}

# ---------------------------------------------------------------------------
# 화면: 테스트 결과 취합
# ---------------------------------------------------------------------------
# return 0=merge, 2=제품별 fill, 3=최종 merge, 1=메인
rm__screen_work() {
    local choice
    rm__screen_open \
        "메인 메뉴 ｜ 결과서 생성 ｜ 작업 선택" \
        "실행할 작업을 선택하세요." \
        "시나리오별 수행 결과를 취합하여 통합 결과서를 생성할 수 있습니다." \
        "테스트 결과 취합 후, 취합된 결과를 사용하여 Excel 결과서를 생성합니다."
    echo "📥 결과 취합"
    rm__opt 1 "테스트 결과 취합"
    echo ""
    echo "📄 결과서 생성"
    rm__opt 2 "제품별 통합결과서 생성"
    rm__opt 3 "최종 통합 결과서 생성"
    echo ""
    echo "🔙 이동"
    rm__opt 0 "메인 메뉴로 돌아가기"
    echo ""
    while true; do
        choice="$(rm__read_choice)"
        case "$choice" in
            1) return 0 ;;
            2) return 2 ;;
            3) return 3 ;;
            0) return 1 ;;
            *)
                rm__pause_invalid
                printf '\033[2A\033[J'
                ;;
        esac
    done
}

# return 0=선택완료, 1=이전(작업 선택), 10=메인
rm__screen_product() {
    local choice pair
    while true; do
        rm__screen_open \
            "메인 메뉴 ｜ 결과서 생성 ｜ 테스트 결과 취합 ｜ 제품 선택" \
            "결과를 취합할 제품을 선택하세요." \
            "시나리오별 수행 결과를 선택하여 하나의 결과로 취합합니다." \
            "취합할 테스트 결과의 제품을 선택하세요."
        echo "📦 제품"
        rm__print_product_options
        echo ""
        echo "🔙 이동"
        rm__opt 0 "이전 메뉴로 돌아가기"
        echo ""
        while true; do
            choice="$(rm__read_choice)"
            pair="$(rm__product_choice "$choice")" || {
                [[ "$choice" == "0" ]] && return 1
                rm__pause_invalid
                printf '\033[2A\033[J'
                continue
            }
            break
        done
        _RM_PRODUCT="${pair%%$'\t'*}"
        _RM_PRODUCT_LABEL="${pair#*$'\t'}"

        if rm__scan_product "$_RM_PRODUCT"; then
            return 0
        fi
        rm__warn_nav_back_main "⚠️ 취합 가능한 수행 결과가 없습니다."
        case $? in
            1) continue ;;
            10) return 10 ;;
        esac
    done
}

# return 0=선택완료, 1=이전(제품), 10=메인
rm__screen_environment() {
    local choice i env idx
    rm__collect_environments
    rm__screen_open \
        "메인 메뉴 ｜ 결과서 생성 ｜ 테스트 결과 취합 ｜ ${_RM_PRODUCT_LABEL} ｜ 환경 선택" \
        "결과를 취합할 환경을 선택하세요." \
        "테스트 결과는 수행 환경별로 취합됩니다." \
        "결과를 취합할 환경을 선택하세요."
    if ((${#ENV_LIST[@]} == 0)); then
        echo -e "  ${YELLOW:-}⚠️ 취합 가능한 환경별 수행 결과가 없습니다.${NC:-}"
        echo ""
    else
        i=1
        for env in "${ENV_LIST[@]}"; do
            rm__opt "$i" "$env"
            ((i++)) || true
        done
        echo ""
        rm__opt a "전체 선택"
        echo ""
    fi
    rm__nav_back_main

    while true; do
        choice="$(rm__read_choice)"

        case "$choice" in
            0) return 10 ;;
            b) return 1 ;;
            a)
                if ((${#ENV_LIST[@]} == 0)); then
                    rm__pause_invalid
                    printf '\033[2A\033[J'
                    continue
                fi
                _RM_SELECTED_ENVS=("${ENV_LIST[@]}")
                rm__clear_picks
                return 0
                ;;
        esac

        if ((${#ENV_LIST[@]} == 0)) || ! rm__parse_multi_choice "$choice" "${#ENV_LIST[@]}"; then
            rm__pause_invalid
            printf '\033[2A\033[J'
            continue
        fi
        [[ "${PARSE_IDXS[0]}" == "0" ]] && return 10

        _RM_SELECTED_ENVS=()
        for idx in "${PARSE_IDXS[@]}"; do
            _RM_SELECTED_ENVS+=("${ENV_LIST[$((idx - 1))]}")
        done
        rm__clear_picks
        return 0
    done
}

rm__screen_pick_runs() {
    local env_guide
    env_guide="$(rm__selected_envs_guide)"

    local -A _snap_run=() _snap_csv=() _snap_env=()
    local _s
    for _s in "${!_RM_PICKED_RUN[@]}"; do
        _snap_run["$_s"]="${_RM_PICKED_RUN[$_s]}"
        _snap_csv["$_s"]="${_RM_PICKED_CSV[$_s]}"
        _snap_env["$_s"]="${_RM_PICKED_ENV[$_s]}"
    done

    local -A _decided=()
    local -a _decision_order=()
    local scen env choice indices run_count i key n line _last _dec _ord_len dec_key saw

    while true; do
        rm__clear_picks
        rm__screen_open \
            "메인 메뉴 ｜ 결과서 생성 ｜ 테스트 결과 취합 ｜ ${_RM_PRODUCT_LABEL} ｜ 수행 결과 선택" \
            "시나리오별 수행 결과를 선택하세요." \
            "선택 환경: ${LIGHT_MAGENTA:-}${env_guide}${NC:-}" \
            "환경별로 수행 결과가 1개이면 자동 선택되며, 한 환경에 여러 개이면 그 환경만 직접 선택합니다."

        for scen in "${_RM_SCENARIOS[@]}"; do
            echo -e "${BLUE:-}━━ ${scen} ━━${NC:-}"
            echo ""
            saw=0

            for env in "${_RM_SELECTED_ENVS[@]}"; do
                rm__index_keys_for_scenario "$scen" "$env" indices
                run_count="${#indices[@]}"
                (( run_count == 0 )) && continue
                saw=1
                dec_key="${env}|${scen}"

                if (( run_count == 1 )); then
                    rm__assign_pick "${indices[0]}" "$scen"
                    echo "  ✓ ${_RM_PICK_LINE}  (자동 선택)"
                    echo ""
                    continue
                fi

                if [[ -n "${_decided[$dec_key]+x}" ]]; then
                    _dec="${_decided[$dec_key]}"
                    if [[ "$_dec" == "skip" ]]; then
                        echo "  → ${env}의 이 시나리오 제외"
                        echo ""
                    else
                        rm__assign_pick "${indices[$((_dec - 1))]}" "$scen"
                        echo "  ✓ ${_RM_PICK_LINE}"
                        echo ""
                    fi
                    continue
                fi

                echo "  ${env} 수행 결과가 여러 개 있습니다."
                echo ""
                n=1
                for i in "${indices[@]}"; do
                    key="${_RM_KEYS[$i]}"
                    line="$(rm__format_pass_fail_line "${key#*|}" \
                        "${_RM_PASS_COUNTS[$i]}" "${_RM_FAIL_COUNTS[$i]}" "${_RM_SKIP_COUNTS[$i]:-0}" \
                        "${_RM_ENVIRONMENTS[$i]}")"
                    rm__opt "$n" "$line"
                    ((n++)) || true
                done
                echo ""
                rm__opt s "${env}의 이 시나리오 제외"
                rm__nav_back_main

                while true; do
                    choice="$(rm__read_choice)"
                    if [[ "$choice" == "0" ]]; then
                        return 10
                    fi
                    if [[ "$choice" == "b" ]]; then
                        if ((${#_decision_order[@]} == 0)); then
                            rm__clear_picks
                            for _s in "${!_snap_run[@]}"; do
                                _RM_PICKED_RUN["$_s"]="${_snap_run[$_s]}"
                                _RM_PICKED_CSV["$_s"]="${_snap_csv[$_s]}"
                                _RM_PICKED_ENV["$_s"]="${_snap_env[$_s]}"
                            done
                            return 1
                        fi
                        _ord_len=${#_decision_order[@]}
                        _last="${_decision_order[$((_ord_len - 1))]}"
                        unset "_decided[$_last]"
                        _decision_order=("${_decision_order[@]:0:$((_ord_len - 1))}")
                        continue 4
                    fi
                    if [[ "$choice" == "s" ]]; then
                        _decided["$dec_key"]="skip"
                        _decision_order+=("$dec_key")
                        echo ""
                        echo "  → ${env}의 이 시나리오 제외"
                        echo ""
                        break
                    fi
                    if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= run_count )); then
                        rm__assign_pick "${indices[$((choice - 1))]}" "$scen"
                        _decided["$dec_key"]="$choice"
                        _decision_order+=("$dec_key")
                        echo ""
                        echo "  ✓ ${_RM_PICK_LINE}"
                        echo ""
                        break
                    fi
                    echo -e "  ${YELLOW:-}⚠️  [1-${run_count}] · s(제외) · b(이전) · 0(메인)${NC:-}"
                    sleep 1
                    printf '\033[2A\033[J'
                done
            done

            if (( saw == 0 )); then
                echo "  → (선택 환경에 해당하는 결과 없음 — 건너뜀)"
                echo ""
            fi
        done

        rm__picked_keys_sorted
        if ((${#PICKED_KEYS[@]} == 0)); then
            rm__warn_nav_back_main "⚠️ 선택된 수행 결과가 없습니다."
            return $?
        fi

        echo -e "${GREEN:-}✓ 모든 시나리오의 수행 결과 선택이 완료되었습니다.${NC:-}"
        echo ""
        echo -e "  ${CYAN:-}[Enter]${NC:-} 선택 결과 확인 화면으로 이동"
        read -rp "" _
        return 0
    done
}

rm__echo_merge_fail() {
    echo ""
    echo -e "${RED:-}❌ 결과 취합 실패${NC:-}"
    echo ""
    echo "  📄 ${1}"
    echo "     결과 파일을 저장할 수 없습니다."
    echo "     파일이 Excel 등에서 열려 있으면 닫고 다시 시도해주세요."
    echo ""
    echo -e "${CYAN:-}[Enter]${NC:-} 결과서 생성 메뉴로 돌아가기"
    read -rp "" _
    clear
}

rm__execute_merge() {
    rm__picked_keys_sorted
    rm__group_picks_by_env

    local env scen rid csv manifest tmp out bom k
    local -a written=()

    mkdir -p "$_RM_OUT_BASE" 2>/dev/null || true

    for env in "${_RM_ENV_GROUP_ORDER[@]}"; do
        manifest="$(mktemp "${TMPDIR:-/tmp}/rm_manifest.XXXXXX")"
        for k in "${PICKED_KEYS[@]}"; do
            [[ "${_RM_PICKED_ENV[$k]}" == "$env" ]] || continue
            scen="${k#*|}"
            rid="${_RM_PICKED_RUN[$k]}"
            csv="${_RM_PICKED_CSV[$k]}"
            printf '%s\t%s\t%s\n' "$scen" "$rid" "$csv" >>"$manifest"
        done
        sed -i 's/\r$//' "$manifest" 2>/dev/null || { tr -d '\r' <"$manifest" >"${manifest}.nl" && mv -f "${manifest}.nl" "$manifest"; }

        out="$(rm__output_path_for_env "$env")"
        tmp="$(mktemp "${TMPDIR:-/tmp}/rm_merge.XXXXXX")"

        if ! rm__run_awk -f "$_RM_AWK" -v product="$_RM_PRODUCT" "$manifest" >"$tmp"; then
            rm -f "$tmp" "$manifest"
            rm__echo_merge_fail "$out"
            return 1
        fi
        rm -f "$manifest"

        bom=$'\xEF\xBB\xBF'
        if ! { printf '%s' "$bom"; cat "$tmp"; } >"${tmp}.out"; then
            rm -f "$tmp" "${tmp}.out"
            rm__echo_merge_fail "$out"
            return 1
        fi
        rm -f "$tmp"
        if ! mv -f "${tmp}.out" "$out" 2>/dev/null; then
            if ! cp -f "${tmp}.out" "$out" 2>/dev/null; then
                rm -f "${tmp}.out"
                rm__echo_merge_fail "$out"
                return 1
            fi
            rm -f "${tmp}.out"
        fi
        written+=("$out")
    done

    echo ""
    echo -e "${GREEN:-}✅ 결과 취합 완료${NC:-}"
    echo ""
    local f pass fail skip total
    for f in "${written[@]}"; do
        rm__load_pass_fail "$f" pass fail skip
        total=$((pass + fail + skip))
        echo "  📄 ${f}"
        echo "     Total TC ${total} ｜ PASS ${pass} / FAIL ${fail} / SKIP ${skip}"
        echo ""
    done
    echo -e "${CYAN:-}[Enter]${NC:-} 결과서 생성 메뉴로 돌아가기"
    read -rp "" _
    clear
    return 0
}

rm__screen_preview() {
    rm__picked_keys_sorted
    if ((${#PICKED_KEYS[@]} == 0)); then
        return 1
    fi

    rm__group_picks_by_env
    local env_guide
    env_guide="$(rm__selected_envs_guide)"

    local n k rid pass fail skip csv stamp env scen scen_disp result_s out choice scen_rule
    rm__screen_open \
        "메인 메뉴 ｜ 결과서 생성 ｜ 테스트 결과 취합 ｜ ${_RM_PRODUCT_LABEL} ｜ 선택 결과 확인" \
        "선택한 수행 결과를 확인하세요." \
        "선택 환경: ${LIGHT_MAGENTA:-}${env_guide}${NC:-}" \
        "아래 수행 결과와 저장 파일을 확인한 후 결과 취합을 실행하세요."

    scen_rule="$(printf '%*s' "$_RM_PREVIEW_SCENARIO_WIDTH" '' | tr ' ' '-')"
    printf "  %-4s %-${_RM_PREVIEW_SCENARIO_WIDTH}s %-18s %-28s %s\n" "No." "Scenario" "Run Time" "Result" "Env"
    printf "  %-4s %-${_RM_PREVIEW_SCENARIO_WIDTH}s %-18s %-28s %s\n" "---" "$scen_rule" "----------------" "--------------------------" "----------"

    n=1
    for k in "${PICKED_KEYS[@]}"; do
        rid="${_RM_PICKED_RUN[$k]}"
        csv="${_RM_PICKED_CSV[$k]}"
        env="${_RM_PICKED_ENV[$k]}"
        scen="${k#*|}"
        rm__load_pass_fail "$csv" pass fail skip
        stamp="$(rm__format_run_stamp "$rid")"
        result_s="PASS ${pass} / FAIL ${fail} / SKIP ${skip}"
        scen_disp="$(rm__preview_scenario_cell "$scen")"
        printf "  %-4s %-${_RM_PREVIEW_SCENARIO_WIDTH}s %-18s %-28s %s\n" "$n" "$scen_disp" "$stamp" "$result_s" "$env"
        ((n++)) || true
    done
    echo ""

    echo "  📄 저장 파일"
    for env in "${_RM_ENV_GROUP_ORDER[@]}"; do
        out="$(rm__output_path_for_env "$env")"
        echo "     ${out}"
    done
    echo ""

    rm__thin_div
    echo "▶  다음 작업을 선택하세요."
    rm__thin_div
    echo ""
    echo -e "  ${CYAN:-}[Enter]${NC:-} 결과 취합"
    echo ""
    rm__opt 1 "수행 결과 다시 선택"
    rm__opt 2 "환경 다시 선택"
    echo ""
    rm__opt 0 "메인 메뉴로 돌아가기"
    echo ""

    while true; do
        choice="$(rm__read_choice)"
        case "$choice" in
            0) return 10 ;;
            1) return 1 ;;
            2) return 2 ;;
            "")
                rm__execute_merge
                return 3
                ;;
            *)
                rm__pause_invalid
                printf '\033[2A\033[J'
                ;;
        esac
    done
}

# ---------------------------------------------------------------------------
report_merge_wizard() {
    local work_rc fill_rc final_rc prod_rc env_rc pick_rc prev_rc

    [[ -f "$_RM_AWK" ]] || {
        clear
        UI_TARGET_PRODUCT="REPORT" print_header 2>/dev/null || true
        echo -e "${RED:-}❌ 결과서 생성 기능을 실행할 수 없습니다.${NC:-}"
        echo ""
        echo "   원인: 실행에 필요한 파일을 찾을 수 없습니다."
        echo "   경로: ${_RM_AWK}"
        echo ""
        echo ""
        echo -e "${CYAN:-}[Enter]${NC:-} 메인 메뉴로 돌아가기"
        read -rp "" _
        clear
        return 0
    }

    trap rm__cleanup_utf8_csv RETURN

    while true; do
        rm__screen_work
        work_rc=$?
        [[ "$work_rc" -eq 1 ]] && return 0

        if [[ "$work_rc" -eq 2 ]]; then
            rm__wizard_fill_xlsx
            fill_rc=$?
            [[ "$fill_rc" -eq 10 ]] && return 0
            continue
        fi

        if [[ "$work_rc" -eq 3 ]]; then
            rm__wizard_final_xlsx
            final_rc=$?
            [[ "$final_rc" -eq 10 ]] && return 0
            continue
        fi

        while true; do
            rm__screen_product
            prod_rc=$?
            [[ "$prod_rc" -eq 10 ]] && return 0
            [[ "$prod_rc" -ne 0 ]] && break

            while true; do
                rm__screen_environment
                env_rc=$?
                [[ "$env_rc" -eq 1 ]] && break
                [[ "$env_rc" -eq 10 ]] && return 0
                [[ "$env_rc" -ne 0 ]] && continue

                rm__screen_pick_runs
                pick_rc=$?
                [[ "$pick_rc" -eq 10 ]] && return 0
                [[ "$pick_rc" -eq 1 ]] && continue
                [[ "$pick_rc" -ne 0 ]] && continue

                while true; do
                    rm__screen_preview
                    prev_rc=$?
                    case "$prev_rc" in
                        3) break 3 ;;
                        10) return 0 ;;
                        1)
                            rm__screen_pick_runs
                            pick_rc=$?
                            [[ "$pick_rc" -eq 10 ]] && return 0
                            [[ "$pick_rc" -eq 1 ]] && break
                            [[ "$pick_rc" -ne 0 ]] && break
                            ;;
                        2) break ;;
                        *) rm__pause_invalid ;;
                    esac
                done
            done
        done
    done
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    if [[ -f "${_RM_REPO_ROOT}/lib/ui.sh" ]]; then
        # shellcheck source=/dev/null
        source "${_RM_REPO_ROOT}/lib/ui.sh"
    fi
    report_merge_wizard
fi
