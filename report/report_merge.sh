#!/bin/bash
# report/report_merge.sh - TC final_result CSV merge + 통합 결과서(XLSX)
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
# runs: 시나리오별 raw/final CSV · output: merge CSV + 제출 xlsx
_RM_PRODUCT_BASE="${_RM_REPO_ROOT}/report/runs"
_RM_OUT_BASE="${_RM_REPO_ROOT}/report/output"

# 스캔 결과 (공통 배열)
declare -a _RM_SCENARIOS=()
declare -a _RM_KEYS=()       # scenario|run_id
declare -a _RM_CSV_PATHS=()
declare -a _RM_ENVIRONMENTS=()
declare -a _RM_PASS_COUNTS=()
declare -a _RM_FAIL_COUNTS=()
declare -a _RM_SKIP_COUNTS=()

# 사용자 선택: key=환경|시나리오 → run_id / csv / env
declare -A _RM_PICKED_RUN=()
declare -A _RM_PICKED_CSV=()
declare -A _RM_PICKED_ENV=()

_RM_PRODUCT=""
_RM_PRODUCT_LABEL=""
declare -a _RM_SELECTED_ENVS=()   # 환경 선택 화면에서 고른 망(들)

declare -A _RM_UTF8_CSV_CACHE=()
declare -a _RM_UTF8_CSV_TEMPS=()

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
        || iconv -f EUC-KR -t UTF-8 "$src" -o "$tmp" 2>/dev/null; then
        _RM_UTF8_CSV_CACHE[$src]="$tmp"
        printf '%s' "$tmp"
        return 0
    fi

    if iconv -f UTF-8 -t UTF-8//IGNORE "$src" -o "$tmp" 2>/dev/null; then
        _RM_UTF8_CSV_CACHE[$src]="$tmp"
        printf '%s' "$tmp"
        return 0
    fi

    rm -f "$tmp"
    _RM_UTF8_CSV_CACHE[$src]="$src"
    printf '%s' "$src"
}

# ---------------------------------------------------------------------------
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

rm__pause_invalid() {
    echo -e "${YELLOW:-}⚠️  잘못된 입력입니다.${NC:-}"
    sleep 1
}

rm__pause_continue() {
    echo ""
    read -rp "계속하려면 Enter..." _
}

# gawk+C.UTF-8 은 Linux/WSL에서 한글 처리용. Apple awk는 같은 로케일에서 towc 로 죽으므로 C(바이트)로 둔다.
rm__run_awk() {
    if awk --version 2>&1 | grep -qi 'GNU Awk'; then
        LC_ALL=C.UTF-8 LANG=C.UTF-8 GAWK_NO_UTF8_CHECK=1 awk "$@"
    else
        LC_ALL=C LANG=C awk "$@"
    fi
}

# environment 표시/그룹핑용 정규화 — tc_report_environment.sh 와 동일 표기
# shellcheck source=/dev/null
[[ -f "${_RM_SCRIPT_DIR}/tc_report_environment.sh" ]] && source "${_RM_SCRIPT_DIR}/tc_report_environment.sh"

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
    case "$env" in
        *내부*) env="내부망" ;;
        *외부*) env="외부망" ;;
        *개발*) env="개발망" ;;
        *운영*) env="운영망" ;;
        [Dd][Rr]|[Dd][Rr]망) env="DR" ;;
        [Dd][Mm][Zz]|[Dd][Mm][Zz]망) env="DMZ" ;;
    esac
    printf '%s' "$env"
}

# 파일명용 제품명 (CSV / XLSX 공통)
rm__fill_product_filename() {
    case "${1:-}" in
        contrabass) printf '%s' "CONTRABASS" ;;
        viola)      printf '%s' "VIOLA" ;;
        ceph)       printf '%s' "SDS+" ;;
        *)          printf '%s' "${1:-unknown}" ;;
    esac
}

# environment → 파일명 slug (report/output/{제품}_통합테스트결과_{slug}.csv)
rm__env_filename_slug() {
    local env
    env="$(rm__normalize_environment "${1:-unknown}")"
    local slug
    slug="$(printf '%s' "$env" | tr '/\\' '__' | tr ' ' '_' | tr -d '\n')"
    slug="$(printf '%s' "$slug" | LC_ALL=C.UTF-8 sed 's/[[:cntrl:]]/_/g')"
    [[ -z "$slug" ]] && slug="unknown"
    printf '%s' "$slug"
}

rm__output_path_for_env() {
    local slug pname
    slug="$(rm__env_filename_slug "$1")"
    pname="$(rm__fill_product_filename "${_RM_PRODUCT}")"
    printf '%s' "${_RM_OUT_BASE}/${pname}_통합테스트결과_${slug}.csv"
}

# CSV environment (정상 파싱된 행만 비교 · multiline 깨진 행은 skip)
rm__csv_primary_environment() {
    local csv="$1" utf8
    [[ -f "$csv" && -f "$_RM_AWK" ]] || { echo "(미지정)"; return 1; }
    utf8="$(rm__ensure_utf8_csv "$csv")" || { echo "(미지정)"; return 1; }
    rm__normalize_environment "$(rm__run_awk -f "$_RM_AWK" -v mode=environment "$utf8" 2>/dev/null)" || echo "(미지정)"
}

rm__csv_pass_fail() {
    local csv="$1" utf8
    [[ -f "$csv" && -f "$_RM_AWK" ]] || { echo "0 0 0"; return 1; }
    utf8="$(rm__ensure_utf8_csv "$csv")" || { echo "0 0 0"; return 1; }
    # pass fail skip (skip = SKIP|BLOCK)
    rm__run_awk -f "$_RM_AWK" -v mode=passfail "$utf8" 2>/dev/null || echo "0 0 0"
}

# api_result / post_result 에 데이터 행이 1건 이상 있는지
rm__csv_has_data_rows() {
    local csv="$1"
    [[ -f "$csv" ]] || return 1
    local stats pass fail skip
    stats="$(rm__csv_pass_fail "$csv")"
    read -r pass fail skip <<<"$stats"
    pass="${pass:-0}"; fail="${fail:-0}"; skip="${skip:-0}"
    [[ $((pass + fail + skip)) -gt 0 ]]
}

# contrabass: api 필수 · viola: api 필수 + post_result 파일 존재 (post 스텝 없으면 CSV는 헤더만)
rm__run_has_required_phases() {
    local run_dir="$1"
    local product="$2"
    local api_csv post_csv

    shopt -s nullglob
    local api_files=("$run_dir"/api_result_*.csv)
    local post_files=("$run_dir"/post_result_*.csv)
    shopt -u nullglob

    [[ ${#api_files[@]} -gt 0 ]] || return 1
    api_csv="${api_files[0]}"
    rm__csv_has_data_rows "$api_csv" || return 1

    if [[ "$product" == "viola" ]]; then
        [[ ${#post_files[@]} -gt 0 ]] || return 1
    fi
    return 0
}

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

    local scen_dir scen run_dir final_csv run_id env stats pass fail skip key
    local -A _seen_scen=()

    while IFS= read -r -d '' final_csv; do
        run_dir="$(dirname "$final_csv")"
        scen_dir="$(dirname "$run_dir")"
        scen="$(basename "$scen_dir")"
        run_id="$(basename "$run_dir")"

        # final_result 있어도 api(contrabass) / api+post(viola) 비어 있으면 제외
        rm__run_has_required_phases "$run_dir" "$product" || continue

        env="$(rm__csv_primary_environment "$final_csv")"
        [[ "$env" == "MIXED" ]] && continue
        env="$(rm__normalize_environment "$env")"

        stats="$(rm__csv_pass_fail "$final_csv")"
        read -r pass fail skip <<<"$stats"
        pass="${pass:-0}"; fail="${fail:-0}"; skip="${skip:-0}"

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

    if ((${#_RM_SCENARIOS[@]} == 0)); then
        return 1
    fi

    local sorted=()
    mapfile -t sorted < <(printf '%s\n' "${_RM_SCENARIOS[@]}" | sort)
    _RM_SCENARIOS=("${sorted[@]}")
    return 0
}

rm__scan_stats() {
    local scen_count="${#_RM_SCENARIOS[@]}"
    local run_count="${#_RM_KEYS[@]}"
    printf '%s %s' "$scen_count" "$run_count"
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

# 시나리오 1건 — 선택된 모든 환경의 run 인덱스를 환경 선택 순으로 합침
rm__index_keys_for_scenario_selected_envs() {
    local target_scen="$1"
    local -n _out_ref=$2
    _out_ref=()
    local env partial=()
    for env in "${_RM_SELECTED_ENVS[@]}"; do
        partial=()
        rm__index_keys_for_scenario "$target_scen" "$env" partial
        ((${#partial[@]})) && _out_ref+=("${partial[@]}")
    done
}

rm__collect_environments() {
    local -A _env_map=()
    local -A _env_run_count=()
    local env i
    unset ENV_RUN_COUNTS
    declare -g -A ENV_RUN_COUNTS=()
    for i in "${!_RM_ENVIRONMENTS[@]}"; do
        env="${_RM_ENVIRONMENTS[$i]}"
        _env_map["$env"]=1
        _env_run_count["$env"]=$((${_env_run_count["$env"]:-0} + 1))
    done
    local -a envs=()
    mapfile -t envs < <(printf '%s\n' "${!_env_map[@]}" | sort)
    ENV_LIST=("${envs[@]}")
    for env in "${envs[@]}"; do
        ENV_RUN_COUNTS["$env"]="${_env_run_count[$env]}"
    done
}

rm__key_to_index() {
    local want="$1"
    local i
    for i in "${!_RM_KEYS[@]}"; do
        [[ "${_RM_KEYS[$i]}" == "$want" ]] && { echo "$i"; return 0; }
    done
    return 1
}

# run 폴더명 YYYYMMDD_HHMMSS → 2026-09-09 13:32 (파싱 실패 시 원문)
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

# PASS/FAIL/SKIP 한 줄 표기 — Run Time ｜ Result ｜ Environment
# SKIP 은 final CSV 의 SKIP·BLOCK 합산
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

rm__clear_picks() {
    _RM_PICKED_RUN=()
    _RM_PICKED_CSV=()
    _RM_PICKED_ENV=()
}

# ---------------------------------------------------------------------------
# [4] merge CSV → 통합 결과서 (xlsx)
# 제품 선택 → merge CSV 선택 → {제품}_통합테스트결과서_{망}.xlsx 템플릿 복사(덮어쓰기) 후 기입
_RM_MASTER_TC_TEMPLATE="${_RM_REPO_ROOT}/report/templates/Integration_Test_Result_Template.xlsx"
_RM_FILL_PRODUCT=""
_RM_FILL_PRODUCT_LABEL=""
_RM_FILL_CSV=""          # 하위 호환(단일); 실제는 _RM_FILL_CSVS
_RM_FILL_ENV_SLUG=""     # 단일 망 slug 또는 "통합"
declare -a _RM_FILL_CSVS=()
declare -a _RM_FILL_ENV_SLUGS=()
_RM_MASTER_TC_TARGET=""

# report/output/{제품}_통합테스트결과서_{망|통합}.xlsx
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

rm__ensure_master_tc_copy() {
    local dest="$1"
    local src="$_RM_MASTER_TC_TEMPLATE"
    local dest_dir="$_RM_OUT_BASE"

    if [[ ! -f "$src" ]]; then
        echo -e "${RED:-}❌ 결과서 템플릿이 없습니다.${NC:-}"
        echo "   ${src}"
        return 1
    fi

    if ! mkdir -p "$dest_dir"; then
        echo -e "${RED:-}❌ 디렉터리 생성 실패: ${dest_dir}${NC:-}"
        return 1
    fi

    # 동일 파일명이 있어도 템플릿으로 덮어쓴 뒤 CSV 기입 (bak 없음)
    if cp -f "$src" "$dest"; then
        return 0
    fi

    echo -e "${RED:-}❌ 결과서 복사 실패${NC:-}"
    echo "   ${src}"
    echo "   → ${dest}"
    echo "   (파일이 Excel 등에서 열려 있으면 닫고 다시 시도하세요.)"
    return 1
}

# uname -m → tools/report/linux-{amd64|arm64}/report_xlsx_fill
rm__report_xlsx_arch_dir() {
    local m
    m="$(uname -m 2>/dev/null || echo unknown)"
    case "$m" in
        x86_64|amd64) printf '%s' "linux-amd64" ;;
        aarch64|arm64) printf '%s' "linux-arm64" ;;
        *)
            echo -e "${RED:-}❌ 지원하지 않는 아키텍처: ${m}${NC:-}" >&2
            echo "   tools/report/linux-amd64|linux-arm64 바이너리가 필요합니다." >&2
            return 1
            ;;
    esac
}

rm__report_xlsx_fill_bin() {
    local arch_dir bin
    arch_dir="$(rm__report_xlsx_arch_dir)" || return 1
    bin="${_RM_REPO_ROOT}/tools/report/${arch_dir}/report_xlsx_fill"
    if [[ ! -f "$bin" ]]; then
        echo -e "${RED:-}❌ report_xlsx_fill 바이너리 없음: ${bin}${NC:-}" >&2
        echo "   (개발 PC에서 tools/report/build.sh 로 빌드하세요.)" >&2
        return 1
    fi
    chmod +x "$bin" 2>/dev/null || true
    printf '%s' "$bin"
}

# merge CSV → xlsx 기입. csv 인자는 1개 이상(나머지 인자).
# 정상 수행 시 내부 디버그 출력은 숨기고, 경고/오류(stderr)만 사용자에게 노출.
rm__run_fill_master_tc() {
    local xlsx="$1"
    local product="$2"
    shift 2
    local -a csvs=("$@")
    local fill_bin c

    [[ -f "$xlsx" ]] || {
        echo -e "${RED:-}❌ xlsx 없음: ${xlsx}${NC:-}" >&2
        return 1
    }
    ((${#csvs[@]} >= 1)) || {
        echo -e "${RED:-}❌ csv 없음${NC:-}" >&2
        return 1
    }
    for c in "${csvs[@]}"; do
        [[ -f "$c" ]] || {
            echo -e "${RED:-}❌ csv 없음: ${c}${NC:-}" >&2
            return 1
        }
    done
    fill_bin="$(rm__report_xlsx_fill_bin)" || return 1

    local -a args=(--xlsx "$xlsx" --product "$product")
    for c in "${csvs[@]}"; do
        args+=(--csv "$c")
    done
    if ! "$fill_bin" "${args[@]}" >/dev/null; then
        echo -e "${RED:-}❌ 통합 결과서 생성 실패${NC:-}" >&2
        return 1
    fi
    return 0
}

# 파일명 slug(A_환경) → 사용자 표시명(A 환경)
rm__env_slug_display() {
    local s="${1:-}"
    printf '%s' "${s//_/ }"
}

# 선택한 CSV 환경 표시: "A 환경, 외부망"
rm__fill_selected_results_guide() {
    local i s="" d
    for ((i = 0; i < ${#_RM_FILL_ENV_SLUGS[@]}; i++)); do
        d="$(rm__env_slug_display "${_RM_FILL_ENV_SLUGS[$i]}")"
        [[ -n "$s" ]] && s+=", "
        s+="$d"
    done
    printf '%s' "$s"
}

# 제품별 대상 시트명 (report_xlsx_fill 과 동일 매핑)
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

# 통합 결과서 생성 — 제품 선택
# return 0=선택완료, 1=이전(작업 선택), 10=메인
rm__fill_screen_product() {
    while true; do
        clear
        UI_TARGET_PRODUCT="REPORT" print_header 2>/dev/null || true
        echo "📍 메인 메뉴 ｜ 결과서 생성 ｜ 통합 결과서 생성 ｜ 제품 선택"
        echo ""
        echo "ℹ️ 작업 안내"
        echo "   • 취합된 테스트 결과를 사용하여 Excel 통합 결과서를 생성합니다."
        echo "   • 결과서를 생성할 제품을 선택하세요."
        echo ""
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo "▶  제품을 선택하세요."
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo ""
        echo -e "  ${CYAN:-}[1]${NC:-} CONTRABASS"
        echo -e "  ${CYAN:-}[2]${NC:-} VIOLA"
        echo -e "  ${CYAN:-}[3]${NC:-} CONTRABASS SDS+ (CEPH)"
        echo ""
        echo -e "  ${CYAN:-}[b]${NC:-} 이전 단계로 돌아가기"
        echo -e "  ${CYAN:-}[0]${NC:-} 메인 메뉴로 돌아가기"
        echo ""
        local choice
        read -rp "Select > " choice
        choice="$(rm__normalize_choice "$choice")"
        case "$choice" in
            1)
                _RM_FILL_PRODUCT="contrabass"
                _RM_FILL_PRODUCT_LABEL="CONTRABASS"
                return 0
                ;;
            2)
                _RM_FILL_PRODUCT="viola"
                _RM_FILL_PRODUCT_LABEL="VIOLA"
                return 0
                ;;
            3)
                _RM_FILL_PRODUCT="ceph"
                _RM_FILL_PRODUCT_LABEL="CONTRABASS SDS+ (CEPH)"
                return 0
                ;;
            b) return 1 ;;
            0) return 10 ;;
            *) rm__pause_invalid ;;
        esac
    done
}

# 복수 선택 파싱: "1,2,3" / "1" → 1-based 인덱스 배열(중복 제거·선택 순서 유지)
# 성공 시 PARSE_IDXS 설정, 실패 시 return 1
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
        if [[ ! "$cleaned" =~ ^[0-9]+$ ]]; then
            return 1
        fi
        if (( cleaned < 1 || cleaned > max )); then
            return 1
        fi
        if [[ -n "${seen[$cleaned]:-}" ]]; then
            continue
        fi
        seen[$cleaned]=1
        PARSE_IDXS+=("$cleaned")
    done
    ((${#PARSE_IDXS[@]} >= 1))
}

# 통합 결과서 생성 — 결과(CSV) 선택
# return 0=선택완료, 1=이전(제품 선택), 10=메인
rm__fill_screen_csv() {
    local product="$_RM_FILL_PRODUCT"
    if ! rm__list_merge_csvs "$product"; then
        echo ""
        echo -e "${YELLOW:-}⚠️  merge CSV 가 없습니다.${NC:-}"
        echo "   경로: ${_RM_OUT_BASE}/$(rm__fill_product_filename "$product")_통합테스트결과_{망}.csv"
        echo "   먼저 [1] 테스트 결과 취합 으로 해당 제품 결과 CSV를 만들어 주세요."
        rm__pause_continue
        return 1
    fi

    while true; do
        clear
        UI_TARGET_PRODUCT="REPORT" print_header 2>/dev/null || true
        echo "📍 메인 메뉴 ｜ 결과서 생성 ｜ 통합 결과서 생성 ｜ ${_RM_FILL_PRODUCT_LABEL} ｜ 결과 선택"
        echo ""
        echo "ℹ️ 작업 안내"
        echo "   • 통합 결과서에 포함할 테스트 결과를 선택하세요."
        echo "   • 여러 결과를 선택하면 하나의 Excel 결과서로 통합됩니다."
        echo ""
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo "▶  결과서에 포함할 테스트 결과를 선택하세요."
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo ""

        local i=1 csv stats pass fail skip total
        for csv in "${MERGE_CSV_LIST[@]}"; do
            stats="$(rm__csv_pass_fail "$csv")"
            read -r pass fail skip <<<"$stats"
            pass="${pass:-0}"; fail="${fail:-0}"; skip="${skip:-0}"
            total=$((pass + fail + skip))
            echo -e "  ${CYAN:-}[${i}]${NC:-} ${csv##*/}"
            echo "      Total TC ${total} ｜ PASS ${pass} / FAIL ${fail} / SKIP ${skip}"
            echo ""
            ((i++)) || true
        done
        echo -e "  ${CYAN:-}[a]${NC:-} 전체 선택"
        echo ""
        echo -e "  ${CYAN:-}[b]${NC:-} 이전 단계로 돌아가기"
        echo -e "  ${CYAN:-}[0]${NC:-} 메인 메뉴로 돌아가기"
        echo ""
        local choice
        read -rp "Select (복수 선택 가능, 예: 1,2) > " choice
        choice="$(rm__normalize_choice "$choice")"

        case "$choice" in
            0) return 10 ;;
            b) return 1 ;;
            a)
                PARSE_IDXS=()
                local j
                for ((j = 1; j <= ${#MERGE_CSV_LIST[@]}; j++)); do
                    PARSE_IDXS+=("$j")
                done
                ;;
            *)
                if ! rm__parse_multi_choice "$choice" "${#MERGE_CSV_LIST[@]}"; then
                    rm__pause_invalid
                    continue
                fi
                if [[ "${PARSE_IDXS[0]}" == "0" ]]; then
                    return 10
                fi
                ;;
        esac

        _RM_FILL_CSVS=()
        _RM_FILL_ENV_SLUGS=()
        local idx slug_one
        for idx in "${PARSE_IDXS[@]}"; do
            csv="${MERGE_CSV_LIST[$((idx - 1))]}"
            slug_one="$(rm__merge_csv_env_slug "$product" "$csv")"
            if [[ -z "$slug_one" ]]; then
                echo -e "${YELLOW:-}⚠️  CSV 파일명에서 망을 읽을 수 없습니다: ${csv##*/}${NC:-}"
                rm__pause_continue
                continue 2
            fi
            _RM_FILL_CSVS+=("$csv")
            _RM_FILL_ENV_SLUGS+=("$slug_one")
        done

        _RM_FILL_CSV="${_RM_FILL_CSVS[0]}"
        if ((${#_RM_FILL_CSVS[@]} == 1)); then
            _RM_FILL_ENV_SLUG="${_RM_FILL_ENV_SLUGS[0]}"
        else
            _RM_FILL_ENV_SLUG="통합"
        fi
        return 0
    done
}

rm__wizard_fill_xlsx() {
    _RM_FILL_PRODUCT=""
    _RM_FILL_PRODUCT_LABEL=""
    _RM_FILL_CSV=""
    _RM_FILL_ENV_SLUG=""
    _RM_FILL_CSVS=()
    _RM_FILL_ENV_SLUGS=()
    _RM_MASTER_TC_TARGET=""

    while true; do
        rm__fill_screen_product
        local prod_rc=$?
        [[ "$prod_rc" -eq 1 ]] && return 0    # 작업 선택
        [[ "$prod_rc" -eq 10 ]] && return 10  # 메인 메뉴
        [[ "$prod_rc" -ne 0 ]] && continue

        while true; do
            rm__fill_screen_csv
            local csv_rc=$?
            [[ "$csv_rc" -eq 1 ]] && break       # 제품 선택
            [[ "$csv_rc" -eq 10 ]] && return 10  # 메인 메뉴
            [[ "$csv_rc" -ne 0 ]] && continue

            _RM_MASTER_TC_TARGET="$(rm__master_tc_output_path "$_RM_FILL_PRODUCT" "$_RM_FILL_ENV_SLUG")"

            local env_guide sheet_name csv_one
            env_guide="$(rm__fill_selected_results_guide)"
            sheet_name="$(rm__resolve_product_sheet "$_RM_MASTER_TC_TEMPLATE" "$_RM_FILL_PRODUCT" 2>/dev/null || true)"
            [[ -n "$sheet_name" ]] || sheet_name="(시트 확인 실패)"

            clear
            UI_TARGET_PRODUCT="REPORT" print_header 2>/dev/null || true
            echo "📍 메인 메뉴 ｜ 결과서 생성 ｜ 통합 결과서 생성 ｜ ${_RM_FILL_PRODUCT_LABEL} ｜ 결과서 생성"
            echo ""
            echo "ℹ️ 작업 안내"
            echo "   • 선택한 테스트 결과를 사용하여 Excel 통합 결과서를 생성합니다."
            echo -e "   • 선택 결과: ${LIGHT_MAGENTA:-}${env_guide}${NC:-}"
            echo ""
            ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
            echo "▶  통합 결과서를 생성합니다."
            ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
            echo ""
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
            echo "⏳ 통합 결과서 생성 중..."
            echo ""

            rm__ensure_master_tc_copy "$_RM_MASTER_TC_TARGET" || {
                rm__pause_continue
                continue
            }
            rm__run_fill_master_tc "$_RM_MASTER_TC_TARGET" "$_RM_FILL_PRODUCT" "${_RM_FILL_CSVS[@]}" || {
                rm__pause_continue
                continue
            }
            rm__fill_screen_transfer || {
                rm__pause_continue
                continue
            }
            echo ""
            echo -e "${GREEN:-}✅ 통합 결과서 생성 완료${NC:-}"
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
# 작업 선택: [1] 테스트 결과 취합 · [2] 통합 결과서 생성
# return 0 = merge, 2 = fill, 1 = 뒤로(메인)
rm__screen_work() {
    while true; do
        clear
        UI_TARGET_PRODUCT="REPORT" print_header 2>/dev/null || true
        echo "📍 메인 메뉴 ｜ 결과서 생성 ｜ 작업 선택"
        echo ""
        echo "ℹ️ 작업 안내"
        echo "   • 시나리오별 수행 결과를 취합하여 통합 결과서를 생성할 수 있습니다."
        echo "   • 테스트 결과 취합 후, 취합된 결과를 사용하여 Excel 결과서를 생성합니다."
        echo ""
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo "▶  실행할 작업을 선택하세요."
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo ""
        echo "📥 결과 취합"
        echo -e "  ${CYAN:-}[1]${NC:-} 테스트 결과 취합"
        echo ""
        echo "📄 결과서 생성"
        echo -e "  ${CYAN:-}[2]${NC:-} 통합 결과서 생성"
        echo ""
        echo "🔙 이동"
        echo -e "  ${CYAN:-}[0]${NC:-} 메인 메뉴로 돌아가기"
        echo ""
        local choice
        read -rp "Select > " choice
        choice="$(rm__normalize_choice "$choice")"
        case "$choice" in
            1) return 0 ;;
            2) return 2 ;;
            0) return 1 ;;
            *) rm__pause_invalid ;;
        esac
    done
}

# 테스트 결과 취합 — 제품 선택
rm__screen_product() {
    while true; do
        clear
        UI_TARGET_PRODUCT="REPORT" print_header 2>/dev/null || true
        echo "📍 메인 메뉴 ｜ 결과서 생성 ｜ 테스트 결과 취합 ｜ 제품 선택"
        echo ""
        echo "ℹ️ 작업 안내"
        echo "   • 시나리오별 수행 결과를 선택하여 하나의 결과로 취합합니다."
        echo "   • 취합할 테스트 결과의 제품을 선택하세요."
        echo ""
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo "▶  결과를 취합할 제품을 선택하세요."
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo ""
        echo "📦 제품"
        echo -e "  ${CYAN:-}[1]${NC:-} CONTRABASS"
        echo -e "  ${CYAN:-}[2]${NC:-} VIOLA"
        echo -e "  ${CYAN:-}[3]${NC:-} CONTRABASS SDS+ (CEPH)"
        echo ""
        echo "🔙 이동"
        echo -e "  ${CYAN:-}[0]${NC:-} 이전 메뉴로 돌아가기"
        echo ""
        local choice
        read -rp "Select > " choice
        choice="$(rm__normalize_choice "$choice")"
        case "$choice" in
            1)
                _RM_PRODUCT="contrabass"
                _RM_PRODUCT_LABEL="CONTRABASS"
                ;;
            2)
                _RM_PRODUCT="viola"
                _RM_PRODUCT_LABEL="VIOLA"
                ;;
            3)
                _RM_PRODUCT="ceph"
                _RM_PRODUCT_LABEL="CONTRABASS SDS+ (CEPH)"
                ;;
            0) return 1 ;;
            *) rm__pause_invalid; continue ;;
        esac

        if ! rm__scan_product "$_RM_PRODUCT"; then
            echo ""
            echo -e "${YELLOW:-}⚠️  merge 가능한 final_result 가 없습니다.${NC:-}"
            echo "   경로: ${_RM_PRODUCT_BASE}/${_RM_PRODUCT}/"
            rm__pause_continue
            continue
        fi
        return 0
    done
}

rm__selected_envs_guide() {
    if ((${#_RM_SELECTED_ENVS[@]} == 0)); then
        printf '%s' "(미선택)"
        return 0
    fi
    local i s=""
    for ((i = 0; i < ${#_RM_SELECTED_ENVS[@]}; i++)); do
        [[ -n "$s" ]] && s+=", "
        s+="${_RM_SELECTED_ENVS[$i]}"
    done
    printf '%s' "$s"
}

rm__pick_key() {
    printf '%s|%s' "${1:-}" "${2:-}"
}

# 제품 선택 후 — 환경 단일/복수/[a]전체 · [b]제품 · [0]메인
# return 0=선택완료, 1=이전(제품), 10=메인
rm__screen_environment() {
    rm__collect_environments
    while true; do
        clear
        UI_TARGET_PRODUCT="REPORT" print_header 2>/dev/null || true
        echo "📍 메인 메뉴 ｜ 결과서 생성 ｜ 테스트 결과 취합 ｜ ${_RM_PRODUCT_LABEL} ｜ 환경 선택"
        echo ""
        echo "ℹ️ 작업 안내"
        echo "   • 테스트 결과는 수행 환경별로 취합됩니다."
        echo "   • 결과를 취합할 환경을 선택하세요."
        echo ""
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo "▶  결과를 취합할 환경을 선택하세요."
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo ""
        if ((${#ENV_LIST[@]} == 0)); then
            echo -e "  ${YELLOW:-}⚠️ 취합 가능한 환경별 수행 결과가 없습니다.${NC:-}"
            echo ""
        else
            local i=1 env
            for env in "${ENV_LIST[@]}"; do
                echo -e "  ${CYAN:-}[${i}]${NC:-} ${env}"
                ((i++)) || true
            done
            echo ""
            echo -e "  ${CYAN:-}[a]${NC:-} 전체 선택"
            echo ""
        fi
        echo -e "  ${CYAN:-}[b]${NC:-} 이전 단계로 돌아가기"
        echo -e "  ${CYAN:-}[0]${NC:-} 메인 메뉴로 돌아가기"
        echo ""

        local choice
        read -rp "Select > " choice
        choice="$(rm__normalize_choice "$choice")"

        case "$choice" in
            0) return 10 ;;
            b) return 1 ;;
            a)
                if ((${#ENV_LIST[@]} == 0)); then
                    rm__pause_invalid
                    continue
                fi
                _RM_SELECTED_ENVS=("${ENV_LIST[@]}")
                rm__clear_picks
                return 0
                ;;
        esac

        if ((${#ENV_LIST[@]} == 0)); then
            rm__pause_invalid
            continue
        fi

        if ! rm__parse_multi_choice "$choice" "${#ENV_LIST[@]}"; then
            rm__pause_invalid
            continue
        fi
        if [[ "${PARSE_IDXS[0]}" == "0" ]]; then
            return 10
        fi

        _RM_SELECTED_ENVS=()
        local idx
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

    # 사용자 직접 선택/제외: key=시나리오 (시나리오당 1건)
    local -A _decided=()
    local -a _decision_order=()

    local scen choice indices run_count i key pick_key pick_env run_part pass fail skip line n
    local _last _dec _ord_len

    while true; do
        rm__clear_picks

        clear
        UI_TARGET_PRODUCT="REPORT" print_header 2>/dev/null || true
        echo "📍 메인 메뉴 ｜ 결과서 생성 ｜ 테스트 결과 취합 ｜ ${_RM_PRODUCT_LABEL} ｜ 수행 결과 선택"
        echo ""
        echo "ℹ️ 작업 안내"
        echo -e "   • 선택 환경: ${LIGHT_MAGENTA:-}${env_guide}${NC:-}"
        echo "   • 수행 결과가 1개인 시나리오는 자동 선택되며, 여러 개인 경우 직접 선택합니다."
        echo ""
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo "▶  시나리오별 수행 결과를 선택하세요."
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo ""

        for scen in "${_RM_SCENARIOS[@]}"; do
            rm__index_keys_for_scenario_selected_envs "$scen" indices
            run_count="${#indices[@]}"

            echo -e "${BLUE:-}━━ ${scen} ━━${NC:-}"
            echo ""

            if (( run_count == 0 )); then
                echo "  → (선택 환경에 해당하는 결과 없음 — 건너뜀)"
                echo ""
                continue
            fi

            if (( run_count == 1 )); then
                i="${indices[0]}"
                key="${_RM_KEYS[$i]}"
                run_part="${key#*|}"
                pick_env="${_RM_ENVIRONMENTS[$i]}"
                pass="${_RM_PASS_COUNTS[$i]}"
                fail="${_RM_FAIL_COUNTS[$i]}"
                skip="${_RM_SKIP_COUNTS[$i]:-0}"
                pick_key="$(rm__pick_key "$pick_env" "$scen")"
                _RM_PICKED_RUN["$pick_key"]="$run_part"
                _RM_PICKED_CSV["$pick_key"]="${_RM_CSV_PATHS[$i]}"
                _RM_PICKED_ENV["$pick_key"]="$pick_env"
                line="$(rm__format_pass_fail_line "$run_part" "$pass" "$fail" "$skip" "$pick_env")"
                echo "  ✓ ${line}  (자동 선택)"
                echo ""
                continue
            fi

            if [[ -n "${_decided[$scen]+x}" ]]; then
                _dec="${_decided[$scen]}"
                if [[ "$_dec" == "skip" ]]; then
                    echo "  → 이 시나리오 제외"
                    echo ""
                else
                    i="${indices[$((_dec - 1))]}"
                    key="${_RM_KEYS[$i]}"
                    run_part="${key#*|}"
                    pick_env="${_RM_ENVIRONMENTS[$i]}"
                    pass="${_RM_PASS_COUNTS[$i]}"
                    fail="${_RM_FAIL_COUNTS[$i]}"
                    skip="${_RM_SKIP_COUNTS[$i]:-0}"
                    pick_key="$(rm__pick_key "$pick_env" "$scen")"
                    _RM_PICKED_RUN["$pick_key"]="$run_part"
                    _RM_PICKED_CSV["$pick_key"]="${_RM_CSV_PATHS[$i]}"
                    _RM_PICKED_ENV["$pick_key"]="$pick_env"
                    line="$(rm__format_pass_fail_line "$run_part" "$pass" "$fail" "$skip" "$pick_env")"
                    echo "  ✓ ${line}"
                    echo ""
                fi
                continue
            fi

            echo "  수행 결과가 여러 개 있습니다."
            echo ""
            n=1
            for i in "${indices[@]}"; do
                key="${_RM_KEYS[$i]}"
                run_part="${key#*|}"
                pick_env="${_RM_ENVIRONMENTS[$i]}"
                pass="${_RM_PASS_COUNTS[$i]}"
                fail="${_RM_FAIL_COUNTS[$i]}"
                skip="${_RM_SKIP_COUNTS[$i]:-0}"
                line="$(rm__format_pass_fail_line "$run_part" "$pass" "$fail" "$skip" "$pick_env")"
                echo -e "  ${CYAN:-}[${n}]${NC:-} ${line}"
                ((n++)) || true
            done
            echo ""
            echo -e "  ${CYAN:-}[s]${NC:-} 이 시나리오 제외"
            echo -e "  ${CYAN:-}[b]${NC:-} 이전 단계로 돌아가기"
            echo -e "  ${CYAN:-}[0]${NC:-} 메인 메뉴로 돌아가기"
            echo ""

            while true; do
                read -rp "Select > " choice
                choice="$(rm__normalize_choice "$choice")"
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
                    continue 3
                fi
                if [[ "$choice" == "s" ]]; then
                    _decided["$scen"]="skip"
                    _decision_order+=("$scen")
                    echo ""
                    echo "  → 이 시나리오 제외"
                    echo ""
                    break
                fi
                if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= run_count )); then
                    i="${indices[$((choice - 1))]}"
                    key="${_RM_KEYS[$i]}"
                    run_part="${key#*|}"
                    pick_env="${_RM_ENVIRONMENTS[$i]}"
                    pass="${_RM_PASS_COUNTS[$i]}"
                    fail="${_RM_FAIL_COUNTS[$i]}"
                    skip="${_RM_SKIP_COUNTS[$i]:-0}"
                    pick_key="$(rm__pick_key "$pick_env" "$scen")"
                    _RM_PICKED_RUN["$pick_key"]="$run_part"
                    _RM_PICKED_CSV["$pick_key"]="${_RM_CSV_PATHS[$i]}"
                    _RM_PICKED_ENV["$pick_key"]="$pick_env"
                    line="$(rm__format_pass_fail_line "$run_part" "$pass" "$fail" "$skip" "$pick_env")"
                    _decided["$scen"]="$choice"
                    _decision_order+=("$scen")
                    echo ""
                    echo "  ✓ ${line}"
                    echo ""
                    break
                fi
                echo -e "  ${YELLOW:-}⚠️  [1-${run_count}] · s(제외) · b(이전) · 0(메인)${NC:-}"
            done
        done

        echo -e "${GREEN:-}✓ 모든 시나리오의 수행 결과 선택이 완료되었습니다.${NC:-}"
        echo ""
        echo "  선택 결과 확인 화면으로 이동합니다..."
        echo ""
        sleep 1
        return 0
    done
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
    declare -g -A _RM_ENV_GROUPS=()
    declare -g -a _RM_ENV_GROUP_ORDER=()
    local -A _seen=()
    local k env scen
    _RM_ENV_GROUP_ORDER=()
    for k in "${PICKED_KEYS[@]}"; do
        env="${_RM_PICKED_ENV[$k]}"
        scen="${k#*|}"
        if [[ -z "${_seen[$env]+x}" ]]; then
            _seen["$env"]=1
            _RM_ENV_GROUP_ORDER+=("$env")
        fi
        _RM_ENV_GROUPS["${env}|${scen}"]="${_RM_PICKED_RUN[$k]}|${_RM_PICKED_CSV[$k]}"
    done
}

rm__screen_preview() {
    rm__picked_keys_sorted
    if ((${#PICKED_KEYS[@]} == 0)); then
        echo ""
        echo -e "${YELLOW:-}⚠️  선택된 run 이 없습니다.${NC:-}"
        rm__pause_continue
        return 1
    fi

    rm__group_picks_by_env
    local env_guide
    env_guide="$(rm__selected_envs_guide)"

    while true; do
        clear
        UI_TARGET_PRODUCT="REPORT" print_header 2>/dev/null || true
        echo "📍 메인 메뉴 ｜ 결과서 생성 ｜ 테스트 결과 취합 ｜ ${_RM_PRODUCT_LABEL} ｜ 선택 결과 확인"
        echo ""
        echo "ℹ️ 작업 안내"
        echo -e "   • 선택 환경: ${LIGHT_MAGENTA:-}${env_guide}${NC:-}"
        echo "   • 아래 수행 결과와 저장 파일을 확인한 후 결과 취합을 실행하세요."
        echo ""
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo "▶  선택한 수행 결과를 확인하세요."
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo ""

        printf "  %-4s %-14s %-18s %-28s %s\n" "No." "Scenario" "Run Time" "Result" "Env"
        printf "  %-4s %-14s %-18s %-28s %s\n" "---" "------------" "----------------" "--------------------------" "----------"

        local n=1 k rid pass fail skip csv stats stamp env scen result_s
        for k in "${PICKED_KEYS[@]}"; do
            rid="${_RM_PICKED_RUN[$k]}"
            csv="${_RM_PICKED_CSV[$k]}"
            env="${_RM_PICKED_ENV[$k]}"
            scen="${k#*|}"
            stats="$(rm__csv_pass_fail "$csv")"
            read -r pass fail skip <<<"$stats"
            pass="${pass:-0}"; fail="${fail:-0}"; skip="${skip:-0}"
            stamp="$(rm__format_run_stamp "$rid")"
            result_s="PASS ${pass} / FAIL ${fail} / SKIP ${skip}"
            printf "  %-4s %-14s %-18s %-28s %s\n" "$n" "$scen" "$stamp" "$result_s" "$env"
            ((n++)) || true
        done
        echo ""

        echo "  📄 저장 파일"
        local out
        for env in "${_RM_ENV_GROUP_ORDER[@]}"; do
            out="$(rm__output_path_for_env "$env")"
            echo "     ${out}"
        done
        echo ""

        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo "▶  다음 작업을 선택하세요."
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo ""
        echo -e "  ${CYAN:-}[Enter]${NC:-} 결과 취합"
        echo ""
        echo -e "  ${CYAN:-}[1]${NC:-} 수행 결과 다시 선택"
        echo -e "  ${CYAN:-}[2]${NC:-} 환경 다시 선택"
        echo ""
        echo -e "  ${CYAN:-}[0]${NC:-} 메인 메뉴로 돌아가기"
        echo ""

        local choice
        read -rp "Select > " choice
        choice="$(rm__normalize_choice "$choice")"
        case "$choice" in
            0) return 10 ;;
            1) return 1 ;;
            2) return 2 ;;
            "")
                if rm__execute_merge; then
                    return 3
                fi
                rm__pause_continue
                ;;
            *) rm__pause_invalid ;;
        esac
    done
}

rm__execute_merge() {
    rm__picked_keys_sorted
    rm__group_picks_by_env

    local env scen rid csv manifest tmp out bom k
    local -a written=()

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
            echo -e "${RED:-}❌ 결과 취합 실패: ${out}${NC:-}" >&2
            return 1
        fi
        rm -f "$manifest"

        bom=$'\xEF\xBB\xBF'
        if ! { printf '%s' "$bom"; cat "$tmp"; } >"${tmp}.out"; then
            rm -f "$tmp" "${tmp}.out"
            echo -e "${RED:-}❌ 저장 실패: ${out}${NC:-}" >&2
            echo "   (파일이 Excel 등에서 열려 있으면 닫고 다시 시도하세요.)" >&2
            return 1
        fi
        rm -f "$tmp"
        if ! mv -f "${tmp}.out" "$out" 2>/dev/null; then
            if ! cp -f "${tmp}.out" "$out" 2>/dev/null; then
                rm -f "${tmp}.out"
                echo -e "${RED:-}❌ 저장 실패: ${out}${NC:-}" >&2
                echo "   (파일이 Excel 등에서 열려 있으면 닫고 다시 시도하세요.)" >&2
                return 1
            fi
            rm -f "${tmp}.out"
        fi
        written+=("$out")
    done

    echo ""
    echo -e "${GREEN:-}✅ 결과 취합 완료${NC:-}"
    echo ""
    local f stats pass fail skip total
    for f in "${written[@]}"; do
        stats="$(rm__csv_pass_fail "$f")"
        read -r pass fail skip <<<"$stats"
        pass="${pass:-0}"; fail="${fail:-0}"; skip="${skip:-0}"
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

# ---------------------------------------------------------------------------
report_merge_wizard() {
    [[ -f "$_RM_AWK" ]] || {
        echo "❌ report_merge.awk 없음: $_RM_AWK" >&2
        return 1
    }

    trap rm__cleanup_utf8_csv RETURN

    while true; do
        rm__screen_work
        local work_rc=$?
        [[ "$work_rc" -eq 1 ]] && return 0

        if [[ "$work_rc" -eq 2 ]]; then
            rm__wizard_fill_xlsx
            local fill_rc=$?
            [[ "$fill_rc" -eq 10 ]] && return 0  # 메인 메뉴
            continue
        fi

        while true; do
            rm__screen_product || break

            while true; do
                rm__screen_environment
                local env_rc=$?
                [[ "$env_rc" -eq 1 ]] && break
                [[ "$env_rc" -eq 10 ]] && return 0
                [[ "$env_rc" -ne 0 ]] && continue

                rm__screen_pick_runs
                local pick_rc=$?
                [[ "$pick_rc" -eq 10 ]] && return 0
                [[ "$pick_rc" -eq 1 ]] && continue
                [[ "$pick_rc" -ne 0 ]] && continue

                while true; do
                    rm__screen_preview
                    local prev_rc=$?
                    case "$prev_rc" in
                        3) break 3 ;;               # 취합 완료 → 결과서 생성 작업 선택
                        10) return 0 ;;             # 메인 메뉴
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
