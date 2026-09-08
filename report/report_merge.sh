#!/bin/bash
# report/report_merge.sh - TC final_result CSV merge (VIOLA / Contrabass common)
# Entry: run.sh [r] Report Merge

# 한글 environment / 파일명 slug — C locale 이면 UTF-8 이 _ 로 깨져 viola_result___외부.csv 등 중복 발생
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
_RM_PRODUCT_BASE="${_RM_REPO_ROOT}/report/product-result"
_RM_OUT_BASE="${_RM_REPO_ROOT}/report/product-result"

# 스캔 결과 (공통 배열)
declare -a _RM_SCENARIOS=()
declare -a _RM_KEYS=()       # scenario|run_id
declare -a _RM_CSV_PATHS=()
declare -a _RM_ENVIRONMENTS=()
declare -a _RM_PASS_COUNTS=()
declare -a _RM_FAIL_COUNTS=()

# 사용자 선택: scenario -> run_id
declare -A _RM_PICKED_RUN=()
declare -A _RM_PICKED_CSV=()
declare -A _RM_PICKED_ENV=()

_RM_PRODUCT=""
_RM_PRODUCT_LABEL=""
_RM_MERGE_MODE=""          # manual | by_env
_RM_FILTER_ENV=""          # by_env 모드에서 선택한 망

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

# environment → 파일명 slug (report/product-result/{product}_result_{slug}.csv)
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
    local slug
    slug="$(rm__env_filename_slug "$1")"
    printf '%s' "${_RM_OUT_BASE}/${_RM_PRODUCT}_result_${slug}.csv"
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
    [[ -f "$csv" && -f "$_RM_AWK" ]] || { echo "0 0"; return 1; }
    utf8="$(rm__ensure_utf8_csv "$csv")" || { echo "0 0"; return 1; }
    rm__run_awk -f "$_RM_AWK" -v mode=passfail "$utf8" 2>/dev/null || echo "0 0"
}

# api_result / post_result 에 데이터 행이 1건 이상 있는지
rm__csv_has_data_rows() {
    local csv="$1"
    [[ -f "$csv" ]] || return 1
    local stats pass fail
    stats="$(rm__csv_pass_fail "$csv")"
    pass="${stats%% *}"
    fail="${stats#* }"
    [[ $((pass + fail)) -gt 0 ]]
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

    [[ -d "$base" ]] || return 1

    local scen_dir scen run_dir final_csv run_id env stats pass fail key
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
        pass="${stats%% *}"
        fail="${stats#* }"

        key="${scen}|${run_id}"
        _RM_KEYS+=("$key")
        _RM_CSV_PATHS+=("$(rm__ensure_utf8_csv "$final_csv")")
        _RM_ENVIRONMENTS+=("$env")
        _RM_PASS_COUNTS+=("$pass")
        _RM_FAIL_COUNTS+=("$fail")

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

rm__clear_picks() {
    _RM_PICKED_RUN=()
    _RM_PICKED_CSV=()
    _RM_PICKED_ENV=()
}

# ---------------------------------------------------------------------------
# [4] merge CSV → master TC (xlsx)
# 제품 선택 → merge CSV 선택 → master_tc_{망}.xlsx 복사(없으면) / 재사용(있으면)
_RM_MASTER_TC_TEMPLATE="${_RM_REPO_ROOT}/report/tc_registry/Integration_Test_Result_Template.xlsx"
_RM_FILL_PRODUCT=""
_RM_FILL_PRODUCT_LABEL=""
_RM_FILL_CSV=""
_RM_FILL_ENV_SLUG=""
_RM_MASTER_TC_TARGET=""

rm__merge_csv_env_slug() {
    local product="$1"
    local path="$2"
    local base="${path##*/}"
    local rest="${base#${product}_result_}"
    rest="${rest%.csv}"
    rest="${rest%.CSV}"
    printf '%s' "$rest"
}

rm__list_merge_csvs() {
    local product="$1"
    local f
    MERGE_CSV_LIST=()
    shopt -s nullglob
    for f in "${_RM_OUT_BASE}/${product}_result_"*.csv; do
        [[ -f "$f" ]] || continue
        [[ "$f" == *.bak.* ]] && continue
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
        echo -e "${RED:-}❌ Master TC 템플릿이 없습니다.${NC:-}"
        echo "   ${src}"
        return 1
    fi

    if ! mkdir -p "$dest_dir"; then
        echo -e "${RED:-}❌ 디렉터리 생성 실패: ${dest_dir}${NC:-}"
        return 1
    fi

    if [[ -f "$dest" ]]; then
        echo -e "${CYAN:-}ℹ️  Master TC 가 이미 있습니다. 기존 파일을 재사용합니다.${NC:-}"
        echo "   ${dest}"
        return 0
    fi

    if cp -f "$src" "$dest"; then
        echo -e "${GREEN:-}✅ Master TC 복사 완료${NC:-}"
        echo "   ${src}"
        echo "   → ${dest}"
        return 0
    fi

    echo -e "${RED:-}❌ Master TC 복사 실패${NC:-}"
    echo "   ${src}"
    echo "   → ${dest}"
    return 1
}

rm__ensure_python_vendor() {
    local vendor_sh="${_RM_REPO_ROOT}/report/python/ensure_vendor.sh"
    [[ -f "$vendor_sh" ]] || {
        echo -e "${RED:-}❌ ensure_vendor.sh 없음: ${vendor_sh}${NC:-}" >&2
        return 1
    }
    # shellcheck source=/dev/null
    source "$vendor_sh"
    report_python_ensure_vendor
}

rm__fill_screen_python_env() {
    clear
    UI_TARGET_PRODUCT="REPORT_MERGE" print_header 2>/dev/null || true
    echo "📊 최종 통합 결과서 생성 ｜ ${_RM_FILL_PRODUCT_LABEL} ｜ python 환경확인"
    echo ""
    rm__ensure_python_vendor
}

rm__fill_master_tc_from_csv() {
    local fill_sh="${_RM_REPO_ROOT}/report/python/fill_master_tc.sh"
    [[ -f "$fill_sh" ]] || {
        echo -e "${RED:-}❌ fill_master_tc.sh 없음: ${fill_sh}${NC:-}" >&2
        return 1
    }
    bash "$fill_sh" \
        --product "$_RM_FILL_PRODUCT" \
        --csv "$_RM_FILL_CSV" \
        --xlsx "$_RM_MASTER_TC_TARGET"
}

rm__fill_screen_transfer() {
    clear
    UI_TARGET_PRODUCT="REPORT_MERGE" print_header 2>/dev/null || true
    echo "📊 최종 통합 결과서 생성 ｜ ${_RM_FILL_PRODUCT_LABEL} ｜ 결과 반영"
    echo ""
    echo "  CSV  : ${_RM_FILL_CSV}"
    echo "  XLSX : ${_RM_MASTER_TC_TARGET}"
    echo ""
    rm__fill_master_tc_from_csv
}

rm__fill_screen_product() {
    while true; do
        clear
        UI_TARGET_PRODUCT="REPORT_MERGE" print_header 2>/dev/null || true
        echo "📊 최종 통합 결과서 생성 ｜ 제품 선택"
        echo ""
        echo -e "  ${CYAN:-}[1]${NC:-} CONTRABASS"
        echo -e "  ${CYAN:-}[2]${NC:-} VIOLA"
        echo -e "  ${CYAN:-}[3]${NC:-} CONTRABASS SDS+ (CEPH)"
        echo ""
        echo -e "  ${CYAN:-}[0]${NC:-} 뒤로"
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
            0) return 1 ;;
            *) rm__pause_invalid ;;
        esac
    done
}

rm__fill_screen_csv() {
    local product="$_RM_FILL_PRODUCT"
    if ! rm__list_merge_csvs "$product"; then
        echo ""
        echo -e "${YELLOW:-}⚠️  merge CSV 가 없습니다.${NC:-}"
        echo "   경로: ${_RM_OUT_BASE}/${product}_result_{망}.csv"
        echo "   먼저 Report Merge 로 해당 제품 결과 CSV를 만들어 주세요."
        rm__pause_continue
        return 1
    fi

    while true; do
        clear
        UI_TARGET_PRODUCT="REPORT_MERGE" print_header 2>/dev/null || true
        echo "📊 최종 통합 결과서 생성 ｜ ${_RM_FILL_PRODUCT_LABEL} ｜ merge CSV 선택"
        echo ""
        echo "  선택한 CSV의 망 이름으로 master_tc_{망}.xlsx 를 준비합니다."
        echo ""
        local i=1 csv slug stats pass fail total
        for csv in "${MERGE_CSV_LIST[@]}"; do
            slug="$(rm__merge_csv_env_slug "$product" "$csv")"
            stats="$(rm__csv_pass_fail "$csv")"
            pass="${stats%% *}"
            fail="${stats#* }"
            total=$((pass + fail))
            echo -e "  ${CYAN:-}[${i}]${NC:-} ${csv##*/}"
            echo "       망: ${slug:-?}  ·  ${total} TC (PASS ${pass} / FAIL ${fail})"
            ((i++)) || true
        done
        echo ""
        echo -e "  ${CYAN:-}[0]${NC:-} 뒤로"
        echo ""
        local choice
        read -rp "Select > " choice
        choice="$(rm__normalize_choice "$choice")"
        [[ "$choice" == "0" ]] && return 1
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#MERGE_CSV_LIST[@]} )); then
            _RM_FILL_CSV="${MERGE_CSV_LIST[$((choice - 1))]}"
            _RM_FILL_ENV_SLUG="$(rm__merge_csv_env_slug "$product" "$_RM_FILL_CSV")"
            if [[ -z "$_RM_FILL_ENV_SLUG" ]]; then
                echo -e "${YELLOW:-}⚠️  CSV 파일명에서 망을 읽을 수 없습니다.${NC:-}"
                rm__pause_continue
                continue
            fi
            return 0
        fi
        rm__pause_invalid
    done
}

rm__wizard_fill_xlsx() {
    _RM_FILL_PRODUCT=""
    _RM_FILL_PRODUCT_LABEL=""
    _RM_FILL_CSV=""
    _RM_FILL_ENV_SLUG=""
    _RM_MASTER_TC_TARGET=""

    while true; do
        rm__fill_screen_product || return 0
        while true; do
            rm__fill_screen_csv || break

            _RM_MASTER_TC_TARGET="${_RM_OUT_BASE}/master_tc_${_RM_FILL_ENV_SLUG}.xlsx"

            echo ""
            echo "  제품: ${_RM_FILL_PRODUCT_LABEL}"
            echo "  CSV : ${_RM_FILL_CSV}"
            echo "  망  : ${_RM_FILL_ENV_SLUG}"
            echo ""
            rm__ensure_master_tc_copy "$_RM_MASTER_TC_TARGET" || {
                rm__pause_continue
                continue
            }
            sleep 10
            rm__fill_screen_python_env || {
                rm__pause_continue
                continue
            }
            rm__fill_screen_transfer || {
                rm__pause_continue
                continue
            }
            echo ""
            rm__pause_continue
            return 0
        done
    done
}

# ---------------------------------------------------------------------------
how_to_use() {
    echo " >> Report Merge는 여러 시나리오의 final_result.csv를 하나의 CSV 결과 파일로 합치는 기능입니다."
    echo ""
    echo " [사전 준비] API 검증 수행"
    echo "  - 각 솔루션의 모든 시나리오에 대해 API 검증을 완료합니다."
    echo "  - VIOLA는 API 검증 후, 통합 파이프라인에서 post 검증까지 수행해 주세요."
    echo ""
    echo " [1] Report Merge 실행"
    echo "  - run.sh > Report Merge에서 제품·시나리오를 선택해 merge합니다."
    echo "  - 결과 파일: report/product-result/{제품}_result_{망}.csv"
    echo "    (망: 내부망 · 외부망 · 개발망 · 운영망 · DR · DMZ)"
    echo "    (예: viola_result_DR.csv)"
    echo ""
    echo " [2] 통합 테스트 결과서(Excel)에 merge 결과 연결"
    echo "  2-1. report/tc_registry/Integration_Test_Result_Template.xlsx 를 복사한 뒤, 복사본을 엽니다. (원본은 수정하지 않습니다.)"
    echo "  2-2. 해당 솔루션 탭으로 이동합니다."
    echo "  2-3. Ctrl+F → [바꾸기]에서 아래처럼 파일명을 교체합니다."
    echo "       · 찾을 내용: L5 또는 O5 셀에 적힌 기존 CSV 파일명"
    echo "         (예: viola_result_외부망.csv)"
    echo "       · 바꿀 내용: [1]에서 생성한 merge 결과 파일명"
    echo "         (예: viola_result_DR.csv)"
    echo "  2-4. [모두 찾기] → [모두 바꾸기] 실행"
    echo "       → Excel이 새 CSV를 참조하며 merge 결과가 결과서에 반영됩니다."
    echo ""
    echo " ※ merge CSV 위치: report/product-result/"
    echo "   (시나리오 하위 폴더가 아니라, product-result 바로 아래에 생성됩니다.)"
}
rm__screen_product() {
    while true; do
        clear
        UI_TARGET_PRODUCT="REPORT_MERGE" print_header 2>/dev/null || true
        echo "📊 Report Merge ｜ 제품 선택"
        echo ""
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        how_to_use
        ui_divider thin 2>/dev/null || printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
        echo ""
        echo -e "  ${CYAN:-}[1]${NC:-} CONTRABASS"
        echo -e "  ${CYAN:-}[2]${NC:-} VIOLA"
        echo -e "  ${CYAN:-}[3]${NC:-} CONTRABASS SDS+ (CEPH)\n"
        echo -e "  ${CYAN:-}[4]${NC:-} 최종 통합 결과서 생성 (CSV → Excel)"
        echo ""
        echo -e "  ${CYAN:-}[0]${NC:-} 뒤로"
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
            4)
                rm__wizard_fill_xlsx
                continue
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

rm__screen_merge_mode() {
    while true; do
        clear
        UI_TARGET_PRODUCT="REPORT_MERGE" print_header 2>/dev/null || true
        local stats scen run_count
        stats="$(rm__scan_stats)"
        scen="${stats%% *}"
        run_count="${stats#* }"

        echo "📊 ${_RM_PRODUCT_LABEL} Report Merge"
        echo ""
        echo "  발견: 시나리오 폴더 ${scen}개 · run ${run_count}개"
        echo ""
        echo -e "  ${CYAN:-}[1]${NC:-} 수동 — 시나리오별 run 직접 선택"
        echo -e "  ${CYAN:-}[2]${NC:-} 망 별 선택"
        echo ""
        echo -e "  ${CYAN:-}[0]${NC:-} 뒤로"
        echo ""
        local choice
        read -rp "Select > " choice
        choice="$(rm__normalize_choice "$choice")"
        case "$choice" in
            1)
                _RM_MERGE_MODE="manual"
                _RM_FILTER_ENV=""
                rm__clear_picks
                return 0
                ;;
            2)
                _RM_MERGE_MODE="by_env"
                _RM_FILTER_ENV=""
                rm__clear_picks
                return 2
                ;;
            0) return 1 ;;
            *) rm__pause_invalid ;;
        esac
    done
}

rm__screen_environment() {
    rm__collect_environments
    while true; do
        clear
        UI_TARGET_PRODUCT="REPORT_MERGE" print_header 2>/dev/null || true
        echo "📊 ${_RM_PRODUCT_LABEL} Report Merge ｜ 망 선택"
        echo ""
        echo "  merge 결과: report/product-result/${_RM_PRODUCT}_result_{망}.csv"
        echo ""
        local i=1 env
        for env in "${ENV_LIST[@]}"; do
            echo -e "  ${CYAN:-}[${i}]${NC:-} ${env}  (run ${ENV_RUN_COUNTS[$env]:-0}개)"
            ((i++)) || true
        done
        echo ""
        echo -e "  ${CYAN:-}[0]${NC:-} 뒤로"
        echo ""
        local choice
        read -rp "Select > " choice
        choice="$(rm__normalize_choice "$choice")"
        [[ "$choice" == "0" ]] && return 1
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#ENV_LIST[@]} )); then
            _RM_FILTER_ENV="${ENV_LIST[$((choice - 1))]}"
            rm__clear_picks
            return 0
        fi
        rm__pause_invalid
    done
}

rm__screen_pick_runs() {
    local filter="${_RM_FILTER_ENV}"
    local env_label="(전체)"
    [[ -n "$filter" ]] && env_label="$filter"

    rm__clear_picks
    local scen idx_list=() choice indices run_count i idx key scen_part run_part env pass fail

    for scen in "${_RM_SCENARIOS[@]}"; do
        rm__index_keys_for_scenario "$scen" "$filter" indices
        run_count="${#indices[@]}"

        clear
        UI_TARGET_PRODUCT="REPORT_MERGE" print_header 2>/dev/null || true
        echo "📊 ${_RM_PRODUCT_LABEL} Report Merge ｜ 시나리오별 run 선택 ｜ 망: ${env_label}"
        echo ""
        ui_divider thin 60 2>/dev/null || echo "────────────────────────────────────────"

        if (( run_count == 0 )); then
            echo "  ${scen}"
            echo "    (merge 대상 run 없음 — 건너뜀)"
            echo ""
            ui_divider thin 60 2>/dev/null || true
            sleep 1
            continue
        fi

        echo "  ${scen}"
        idx_list=()
        local n=1
        for i in "${indices[@]}"; do
            key="${_RM_KEYS[$i]}"
            run_part="${key#*|}"
            env="${_RM_ENVIRONMENTS[$i]}"
            pass="${_RM_PASS_COUNTS[$i]}"
            fail="${_RM_FAIL_COUNTS[$i]}"
            idx_list+=("$i")
            if [[ -z "$filter" ]]; then
                echo -e "    ${CYAN:-}[${n}]${NC:-} ${run_part}   ${env} · ${pass}P / ${fail}F"
            else
                echo -e "    ${CYAN:-}[${n}]${NC:-} ${run_part}   ${pass}P / ${fail}F"
            fi
            ((n++)) || true
        done

        if (( run_count == 1 )); then
            echo ""
            ui_divider thin 60 2>/dev/null || true
            i="${indices[0]}"
            key="${_RM_KEYS[$i]}"
            scen_part="${key%%|*}"
            _RM_PICKED_RUN["$scen_part"]="${key#*|}"
            _RM_PICKED_CSV["$scen_part"]="${_RM_CSV_PATHS[$i]}"
            _RM_PICKED_ENV["$scen_part"]="${_RM_ENVIRONMENTS[$i]}"
            echo "  → 자동 선택: ${key#*|}"
            sleep 1
            continue
        fi

        echo -e "    ${CYAN:-}[s]${NC:-} 건너뛰기"
        echo -e "    ${CYAN:-}[m]${NC:-} 메인 메뉴"
        echo ""
        ui_divider thin 60 2>/dev/null || true

        while true; do
            read -rp "  Select > " choice
            choice="$(rm__normalize_choice "$choice")"
            if [[ "$choice" == "s" ]]; then
                break
            fi
            if [[ "$choice" == "m" ]]; then
                return 10
            fi
            if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= run_count )); then
                i="${indices[$((choice - 1))]}"
                key="${_RM_KEYS[$i]}"
                scen_part="${key%%|*}"
                _RM_PICKED_RUN["$scen_part"]="${key#*|}"
                _RM_PICKED_CSV["$scen_part"]="${_RM_CSV_PATHS[$i]}"
                _RM_PICKED_ENV["$scen_part"]="${_RM_ENVIRONMENTS[$i]}"
                break
            fi
            echo -e "  ${YELLOW:-}⚠️  [1-${run_count}] · s(건너뛰기) · m(메인 메뉴)${NC:-}"
        done
    done
    return 0
}

rm__picked_scenarios_sorted() {
    PICKED_SCENARIOS=()
    local s
    for s in "${_RM_SCENARIOS[@]}"; do
        [[ -n "${_RM_PICKED_RUN[$s]+x}" ]] && PICKED_SCENARIOS+=("$s")
    done
}

rm__group_picks_by_env() {
    declare -g -A _RM_ENV_GROUPS=()
    declare -g -a _RM_ENV_GROUP_ORDER=()
    local -A _seen=()
    local s env
    _RM_ENV_GROUP_ORDER=()
    for s in "${PICKED_SCENARIOS[@]}"; do
        env="${_RM_PICKED_ENV[$s]}"
        if [[ -z "${_seen[$env]+x}" ]]; then
            _seen["$env"]=1
            _RM_ENV_GROUP_ORDER+=("$env")
        fi
        _RM_ENV_GROUPS["${env}|${s}"]="${_RM_PICKED_RUN[$s]}|${_RM_PICKED_CSV[$s]}"
    done
}

rm__screen_preview() {
    rm__picked_scenarios_sorted
    if ((${#PICKED_SCENARIOS[@]} == 0)); then
        echo ""
        echo -e "${YELLOW:-}⚠️  선택된 run 이 없습니다.${NC:-}"
        rm__pause_continue
        return 1
    fi

    rm__group_picks_by_env
    local env_label="(전체)"
    [[ -n "${_RM_FILTER_ENV}" ]] && env_label="${_RM_FILTER_ENV}"

    while true; do
        clear
        UI_TARGET_PRODUCT="REPORT_MERGE" print_header 2>/dev/null || true
        echo "📊 ${_RM_PRODUCT_LABEL} Report Merge ｜ 미리보기 ｜ 망: ${env_label}"
        echo ""

        local n=1 s rid env pass fail csv stats
        for s in "${PICKED_SCENARIOS[@]}"; do
            rid="${_RM_PICKED_RUN[$s]}"
            env="${_RM_PICKED_ENV[$s]}"
            csv="${_RM_PICKED_CSV[$s]}"
            stats="$(rm__csv_pass_fail "$csv")"
            pass="${stats%% *}"
            fail="${stats#* }"
            printf "  %2d  %-18s  %-22s  %-8s  %sP/%sF  ✓\n" "$n" "$s" "$rid" "$env" "$pass" "$fail"
            ((n++)) || true
        done
        echo ""

        echo "  저장 예정:"
        local env out
        for env in "${_RM_ENV_GROUP_ORDER[@]}"; do
            out="$(rm__output_path_for_env "$env")"
            echo "    · ${out}"
        done
        echo ""
        echo "  포함: ${#PICKED_SCENARIOS[@]} 시나리오"
        echo ""
        echo -e "  ${CYAN:-}[Enter]${NC:-} Merge 실행"
        echo -e "  ${CYAN:-}[e]${NC:-}     시나리오별 선택 다시"
        echo -e "  ${CYAN:-}[f]${NC:-}     망/모드 다시 선택"
        echo -e "  ${CYAN:-}[0]${NC:-}     취소"
        echo ""

        local choice
        read -rp "Select > " choice
        choice="$(rm__normalize_choice "$choice")"
        case "$choice" in
            e) return 2 ;;
            f)
                if [[ "${_RM_MERGE_MODE}" == "by_env" ]]; then
                    return 3
                fi
                return 4
                ;;
            0) return 1 ;;
            *)
                if [[ -z "$choice" ]]; then
                    rm__execute_merge
                    return 0
                fi
                rm__pause_invalid
                ;;
        esac
    done
}

rm__execute_merge() {
    rm__picked_scenarios_sorted
    rm__group_picks_by_env

    local env scen rid csv manifest tmp out bom ts
    local -a written=()
    ts="$(date '+%Y%m%d_%H%M%S')"

    for env in "${_RM_ENV_GROUP_ORDER[@]}"; do
        manifest="$(mktemp "${TMPDIR:-/tmp}/rm_manifest.XXXXXX")"
        for scen in "${PICKED_SCENARIOS[@]}"; do
            [[ "${_RM_PICKED_ENV[$scen]}" == "$env" ]] || continue
            rid="${_RM_PICKED_RUN[$scen]}"
            csv="${_RM_PICKED_CSV[$scen]}"
            printf '%s\t%s\t%s\n' "$scen" "$rid" "$csv" >>"$manifest"
        done
        # Windows CRLF 제거 (awk getline 경로 오류 방지)
        sed -i 's/\r$//' "$manifest" 2>/dev/null || { tr -d '\r' <"$manifest" >"${manifest}.nl" && mv -f "${manifest}.nl" "$manifest"; }

        out="$(rm__output_path_for_env "$env")"
        tmp="$(mktemp "${TMPDIR:-/tmp}/rm_merge.XXXXXX")"
        if [[ -f "$out" ]]; then
            cp -f "$out" "${out}.bak.${ts}" 2>/dev/null || true
        fi

        if ! rm__run_awk -f "$_RM_AWK" -v product="$_RM_PRODUCT" "$manifest" >"$tmp"; then
            rm -f "$tmp" "$manifest"
            echo -e "${RED:-}❌ Merge 실패: ${out}${NC:-}" >&2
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
    echo -e "${GREEN:-}✅ Merge 완료${NC:-}"
    echo ""
    local f stats pass fail total
    for f in "${written[@]}"; do
        stats="$(rm__csv_pass_fail "$f")"
        pass="${stats%% *}"
        fail="${stats#* }"
        total=$((pass + fail))
        echo "  · ${f}"
        echo "      → ${total} TC (PASS ${pass} / FAIL ${fail})"
    done
    echo ""
    rm__pause_continue
}

# ---------------------------------------------------------------------------
report_merge_wizard() {
    [[ -f "$_RM_AWK" ]] || {
        echo "❌ report_merge.awk 없음: $_RM_AWK" >&2
        return 1
    }

    trap rm__cleanup_utf8_csv RETURN

    while true; do
        rm__screen_product || return 0

        while true; do
            rm__screen_merge_mode
            local mode_rc=$?
            [[ "$mode_rc" -eq 1 ]] && break

            if [[ "$mode_rc" -eq 2 ]]; then
                while true; do
                    rm__screen_environment || break
                    rm__screen_pick_runs
                    local pick_rc=$?
                    [[ "$pick_rc" -eq 10 ]] && return 0
                    while true; do
                        rm__screen_preview
                        local prev_rc=$?
                        case "$prev_rc" in
                            0) return 0 ;;
                            1) break 2 ;;
                            2)
                                rm__screen_pick_runs
                                pick_rc=$?
                                [[ "$pick_rc" -eq 10 ]] && return 0
                                ;;
                            3) break ;;
                            *) rm__pause_invalid ;;
                        esac
                    done
                done
            else
                rm__screen_pick_runs
                local pick_rc=$?
                [[ "$pick_rc" -eq 10 ]] && return 0
                while true; do
                    rm__screen_preview
                    local prev_rc=$?
                    case "$prev_rc" in
                        0) return 0 ;;
                        1) break ;;
                        2)
                            rm__screen_pick_runs
                            pick_rc=$?
                            [[ "$pick_rc" -eq 10 ]] && return 0
                            ;;
                        4) break ;;
                        *) rm__pause_invalid ;;
                    esac
                done
            fi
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
