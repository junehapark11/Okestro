#!/bin/bash
# =============================================================================
# TC 리포트 공통 (원시 API / Post → tc_id 단위 final CSV)
# 위치: report/ (레포 루트) — Viola·Contrabass·Ceph 등 제품에서 source 후 사용.
# - 시나리오 시작: tc_report_init <scenario_key>
# - 스텝마다: tc_report_append_raw
# - 종료: tc_report_write_final (선택)
# - 삭제 시나리오 등: TC_REPORT_CONSOLE_ONLY=1 + TSV 없음 → CSV 없이 콘솔만
# - TC_REPORT_PRODUCT 기본 viola; TC_REPORT_BASE_DIR 기본 report/product-result/<product>
# - run 디렉터리: <base>/<scenario_key>/<run_id>/ (scenario_key 는 경로용으로 슬래시·백슬래시 치환, run_id 는 TC_REPORT_RUN_ID·TIMESTAMP·date)
# - 산출물 파일명: run 폴더 basename 과 동일 접미 (예: raw_steps_20260513_120000.tsv, final_result_20260513_120000.csv)
# - environment: TC_REPORT_ENVIRONMENT, VIOLA_TC_REPORT_ENVIRONMENT(ids.env Enter 기본값)
#   대화형(TTY): 시나리오 create/post마다 망을 다시 묻음(동일 셸의 이전 TC 재사용 안 함)
# - TC_REPORT_SKIP_ENV_PROMPT=1 이면 대화형 입력 생략(미설정 시 VIOLA_TC_REPORT_ENVIRONMENT·내부망)
# - post 스크립트: tc_report_prompt_run_network_post (create 직후 동일 셸에서 남은 환경변수 무시)
#   비대화형: --tc-report-environment 로 설정 시 TC_REPORT_POST_ENV_FROM_CLI=1 (프롬프트·unset 생략)
#   또는 TC_REPORT_SKIP_ENV_PROMPT=1 + TC_REPORT_ENVIRONMENT 미리 설정
#   post에서 비-TTY일 때만 TC unset 생략: TC_REPORT_REUSE_ENV=1 (TTY는 매번 망 입력)
# =============================================================================

# shellcheck disable=SC2030,SC2031

: "${TC_REPORT_PRODUCT:=viola}"

tc_report_prompt_run_network() {
    if [[ "${TC_REPORT_SKIP_ENV_PROMPT:-0}" == "1" ]]; then
        [[ -z "${TC_REPORT_ENVIRONMENT:-}" ]] && export TC_REPORT_ENVIRONMENT="${VIOLA_TC_REPORT_ENVIRONMENT:-내부망}"
        return 0
    fi
    # ids.env 의 VIOLA_TC_REPORT_ENVIRONMENT 는 Enter 기본값으로만 사용(이 값만으로 프롬프트 생략하지 않음)
    local _default="${VIOLA_TC_REPORT_ENVIRONMENT:-내부망}"
    local _in=""
    local _prompt="📊 TC 리포트: 어떤 망(실행 환경)에서 실행 중인가요? (예: 개발망, 운영망 / Enter=${_default}): "
    echo ""
    if [[ -t 0 ]]; then
        # 동일 Bash 세션에서 이전 시나리오의 TC 가 남아 있어도 매번 다시 묻기
        unset TC_REPORT_ENVIRONMENT
        read -rp "$_prompt" _in || _in=""
        export TC_REPORT_ENVIRONMENT="${_in:-$_default}"
    else
        # 비대화형(Biz SSH -T, 파이프, cron): 물을 수 없으면 이미 export 된 값 유지, 없으면 기본값
        [[ -n "${TC_REPORT_ENVIRONMENT:-}" ]] && return 0
        export TC_REPORT_ENVIRONMENT="$_default"
    fi
    echo ""
}

tc_report_prompt_run_network_post() {
    if [[ "${TC_REPORT_SKIP_ENV_PROMPT:-0}" == "1" ]]; then
        return 0
    fi
    # post 스크립트 CLI (--tc-report-environment) 등으로 이미 고정된 경우 재입력·unset 하지 않음
    if [[ "${TC_REPORT_POST_ENV_FROM_CLI:-0}" == "1" ]]; then
        return 0
    fi
    [[ "${TC_REPORT_REUSE_ENV:-0}" != "1" ]] && unset TC_REPORT_ENVIRONMENT
    # ids.env 의 VIOLA_TC_REPORT_ENVIRONMENT 는 create(배포) 측 망 — Biz post 망과 다를 수 있음.
    # post 망이 ids(배포 측)와 다를 수 있어, 프롬프트 기본값 오염을 막기 위해 일시 제거 후 입력(TTY 없으면 복원).
    local _post_saved_ids_env="${VIOLA_TC_REPORT_ENVIRONMENT:-}"
    unset VIOLA_TC_REPORT_ENVIRONMENT
    tc_report_prompt_run_network
    if [[ -z "${TC_REPORT_ENVIRONMENT:-}" ]]; then
        export TC_REPORT_ENVIRONMENT="${_post_saved_ids_env:-내부망}"
    fi
}

# 파이프라인 SSH 등에서 상위가 export TC_REPORT_RUN_DIR=<Biz 절대경로> 한 경우,
# ids.env 의 VIOLA_* TSV 경로보다 우선해 같은 run 폴더에 post 를 이어 씀.
tc_report_apply_pinned_run_dir_from_env() {
    if [[ "${TC_REPORT_DISABLE:-0}" == "1" ]]; then
        return 0
    fi
    local rd="${TC_REPORT_RUN_DIR:-}"
    [[ -n "$rd" && -d "$rd" ]] || return 0
    export TC_REPORT_RUN_DIR="$rd"
    tc_report_apply_default_artifact_paths
    return 0
}

tc_report_prompt_environment() {
    tc_report_prompt_run_network
}

tc_report__repo_root() {
    if [[ -n "${TC_REPORT_REPO_ROOT:-}" ]]; then
        printf '%s' "$TC_REPORT_REPO_ROOT"
        return 0
    fi
    local _here
    _here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ "$_here" == */lib/report ]]; then
        (cd "$_here/../.." && pwd) && return 0
    fi
    # 레포 루트의 report/ 디렉터리(tc_report_aggregate.awk · tc_registry 와 동위)
    if [[ -f "$_here/tc_report_aggregate.awk" && -d "$_here/tc_registry" ]]; then
        (cd "$_here/.." && pwd) && return 0
    fi
    if [[ -n "${PROJECT_ROOT:-}" ]]; then
        (cd "${PROJECT_ROOT}/../.." && pwd) 2>/dev/null && return 0
    fi
    return 1
}

tc_report__sanitize_field() {
    printf '%s' "${1:-}" | tr '\t\n\r' '   ' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

# 시나리오 키 등 경로 한 단에 쓸 문자열(슬래시·백슬래시 제거)
tc_report__fs_segment() {
    printf '%s' "${1:-unknown}" | tr '/\\' '__' | tr -d '\n\r'
}

# TC_REPORT_RUN_DIR 의 basename 을 파일 접미로 사용 (run 폴더와 산출물 이름이 대응)
tc_report_apply_default_artifact_paths() {
    local rd="${TC_REPORT_RUN_DIR:-}"
    [[ -n "$rd" ]] || return 1
    local stamp
    stamp="$(basename "$rd")"
    if [[ -f "$rd/raw_steps_${stamp}.tsv" ]]; then
        export TC_REPORT_RAW_TSV="$rd/raw_steps_${stamp}.tsv"
    elif [[ -f "$rd/raw_steps.tsv" ]]; then
        export TC_REPORT_RAW_TSV="$rd/raw_steps.tsv"
    else
        export TC_REPORT_RAW_TSV="$rd/raw_steps_${stamp}.tsv"
    fi
    export TC_REPORT_POST_CSV="$rd/post_result_${stamp}.csv"
    export TC_REPORT_API_CSV="$rd/api_result_${stamp}.csv"
    export TC_REPORT_FINAL_CSV="$rd/final_result_${stamp}.csv"
    return 0
}

tc_report_csv_escape_field() {
    local s="${1:-}"
    if [[ "$s" == *'"'* ]]; then
        s="${s//\"/\"\"}"
    fi
    if [[ "$s" == *','* || "$s" == *'"'* || "$s" == $'\n'* ]]; then
        printf '"%s"' "$s"
    else
        printf '%s' "$s"
    fi
}

# 인자: scenario_key (예: scenario_1)
tc_report_init() {
    local scenario_key="${1:-unknown}"
    unset TC_REPORT_CONSOLE_ONLY
    tc_report_prompt_run_network
    local root
    root=$(tc_report__repo_root) || {
        echo "tc_report_init: TC_REPORT_REPO_ROOT, PROJECT_ROOT, 또는 report/ 기준 레포 루트를 결정할 수 없습니다." >&2
        return 1
    }

    local base="${TC_REPORT_BASE_DIR:-$root/report/product-result/${TC_REPORT_PRODUCT}}"
    if [[ "${TC_REPORT_REUSE_RUN_DIR:-0}" == "1" && -n "${TC_REPORT_RUN_DIR:-}" && -d "${TC_REPORT_RUN_DIR}" ]]; then
        :
    else
        local run_id scen_safe
        scen_safe="$(tc_report__fs_segment "$scenario_key")"
        if [[ -n "${TC_REPORT_RUN_ID:-}" ]]; then
            run_id="$TC_REPORT_RUN_ID"
        else
            run_id="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
        fi
        TC_REPORT_RUN_DIR="$base/$scen_safe/$run_id"
    fi
    mkdir -p "$TC_REPORT_RUN_DIR" || return 1

    export TC_REPORT_RUN_DIR
    tc_report_apply_default_artifact_paths || return 1

    printf '%s\n' "phase	product	tc_id	automation_id	tc_name	environment	result	note" >"$TC_REPORT_RAW_TSV"
    return 0
}

tc_report_append_raw() {
    if [[ -z "${TC_REPORT_RAW_TSV:-}" || ! -f "$TC_REPORT_RAW_TSV" ]]; then
        echo "tc_report_append_raw: tc_report_init 을 먼저 호출하세요." >&2
        return 1
    fi
    local phase product tc_id at_id tc_name env_name res note
    phase=$(tc_report__sanitize_field "$1")
    product=$(tc_report__sanitize_field "${TC_REPORT_PRODUCT}")
    tc_id=$(tc_report__sanitize_field "$2")
    at_id=$(tc_report__sanitize_field "$3")
    tc_name=$(tc_report__sanitize_field "$4")
    env_name=$(tc_report__sanitize_field "${TC_REPORT_ENVIRONMENT:-내부망}")
    res=$(tc_report__sanitize_field "$5")
    note=$(tc_report__sanitize_field "$6")

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$phase" "$product" "$tc_id" "$at_id" "$tc_name" "$env_name" "$res" "$note" >>"$TC_REPORT_RAW_TSV"
}

tc_report_write_final() {
    if [[ -z "${TC_REPORT_RAW_TSV:-}" || ! -f "$TC_REPORT_RAW_TSV" ]]; then
        echo "tc_report_write_final: tc_report_init 을 먼저 호출하세요." >&2
        return 1
    fi

    local run_dir="${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}"
    local api_csv post_csv final_csv stamp
    stamp="$(basename "$run_dir")"
    api_csv="${TC_REPORT_API_CSV:-$run_dir/api_result_${stamp}.csv}"
    post_csv="${TC_REPORT_POST_CSV:-$run_dir/post_result_${stamp}.csv}"
    final_csv="${TC_REPORT_FINAL_CSV:-$run_dir/final_result_${stamp}.csv}"

    TC_REPORT_API_CSV="$api_csv"
    TC_REPORT_POST_CSV="$post_csv"
    TC_REPORT_FINAL_CSV="$final_csv"

    local _awk="${BASH_SOURCE[0]%/*}/tc_report_aggregate.awk"
    if [[ ! -f "$_awk" ]]; then
        echo "tc_report_write_final: $_awk 없음" >&2
        return 1
    fi

    chmod -f u+w "$run_dir" "$api_csv" "$post_csv" "$final_csv" 2>/dev/null || true
    rm -f "$api_csv" "$post_csv" "$final_csv" \
        "${api_csv}.tmp" "${post_csv}.tmp" "${final_csv}.tmp" 2>/dev/null || true

    local _td _api_tmp _post_tmp _final_tmp
    _td=$(mktemp -d "${TMPDIR:-/tmp}/tc_report.XXXXXX") || {
        echo "tc_report_write_final: mktemp 실패" >&2
        return 1
    }
    _api_tmp="$_td/api_result.csv"
    _post_tmp="$_td/post_result.csv"
    _final_tmp="$_td/final_by_tc.csv"

    if ! awk -f "$_awk" "$TC_REPORT_RAW_TSV" "$_api_tmp" "$_post_tmp" "$_final_tmp"; then
        rm -rf "$_td"
        return 1
    fi

    if ! cp -f "$_api_tmp" "$api_csv" || ! cp -f "$_post_tmp" "$post_csv" || ! cp -f "$_final_tmp" "$final_csv"; then
        echo "tc_report_write_final: CSV 복사 실패 — ${api_csv} 등이 엑셀·다른 프로그램에 열려 있지 않은지 확인하세요." >&2
        echo "tc_report_write_final: 임시 산출물: $_api_tmp $_post_tmp $_final_tmp" >&2
        rm -rf "$_td"
        return 1
    fi
    rm -rf "$_td"

    local bom=$'\xEF\xBB\xBF'
    for _f in "$api_csv" "$post_csv" "$final_csv"; do
        [[ -f "$_f" ]] || continue
        { printf '%s' "$bom"; cat "$_f"; } >"${_f}.tmp" && mv "${_f}.tmp" "$_f"
    done
    return 0
}
