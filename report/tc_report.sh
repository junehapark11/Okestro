#!/bin/bash
# TC 실행 결과를 raw TSV에 기록하고, 종료 시 CSV 리포트를 생성하는 공통 엔진.
# init(시나리오 시작) → append_raw(스텝마다) → write_final(CSV 저장)

# shellcheck disable=SC2030,SC2031

: "${TC_REPORT_PRODUCT:=viola}"

# SSH·파이프 등에서 /dev/tty 노드는 있으나 controlling TTY 없음 — 실제 쓰기 가능할 때만 true
tc_report__tty_usable() {
	[[ -r /dev/tty && -w /dev/tty ]] || return 1
	printf '' >/dev/tty 2>/dev/null || return 1
}

# TC 리포트 시작 전 실행 환경(망) 입력 — Contrabass·Viola 공통 UX
# 기본값: TC_REPORT_ENVIRONMENT_DEFAULT (미설정 시 내부망) · 생략: TC_REPORT_SKIP_ENV_PROMPT=1
tc_report_prompt_environment() {
    if [[ "${TC_REPORT_SKIP_ENV_PROMPT:-0}" == "1" ]]; then
        [[ -z "${TC_REPORT_ENVIRONMENT:-}" ]] && export TC_REPORT_ENVIRONMENT="${TC_REPORT_ENVIRONMENT_DEFAULT:-내부망}"
        return 0
    fi
    local _default="${TC_REPORT_ENVIRONMENT_DEFAULT:-내부망}"
    local _in=""
    local _prompt="📊 TC 리포트: 테스트 수행 환경을 입력하세요. (예: 개발망, 운영망 / Enter=${_default} / q=취소): "
    unset _CB_PASS_BATCH_CONTINUOUS _CB_POLL_EMITTED_REACHED 2>/dev/null || true
    if tc_report__tty_usable; then
        # tee stdout과 분리 — 프롬프트·입력을 같은 줄에 유지
        unset TC_REPORT_ENVIRONMENT
        printf '\n%s' "$_prompt" >/dev/tty 2>/dev/null || true
        IFS= read -r _in </dev/tty 2>/dev/null || _in=""
    elif [[ -t 0 ]]; then
        unset TC_REPORT_ENVIRONMENT
        echo ""
        read -rp "$_prompt" _in || _in=""
    else
        [[ -n "${TC_REPORT_ENVIRONMENT:-}" ]] && return 0
        export TC_REPORT_ENVIRONMENT="$_default"
        return 0
    fi
    if [[ "$_in" == "q" || "$_in" == "Q" ]]; then
        echo ""
        echo "↩️  TC 리포트 입력을 취소했습니다. 시나리오 선택으로 돌아갑니다."
        echo ""
        unset TC_REPORT_ENVIRONMENT
        return 2
    fi
    export TC_REPORT_ENVIRONMENT="${_in:-$_default}"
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
    local v="${1:-}"
    v="${v//$'\xEF\xBB\xBF'/}"
    v="${v//$'\xEF\xBF\xBD'/}"
    printf '%s' "$v" | tr '\t\n\r' '   ' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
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

# 인자: scenario_key (예: scenario_1)
tc_report_init() {
    local scenario_key="${1:-unknown}"
    unset TC_REPORT_CONSOLE_ONLY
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
    mkdir -p "$TC_REPORT_RUN_DIR" || {
        echo "tc_report_init: run 디렉터리 생성 실패: $TC_REPORT_RUN_DIR" >&2
        return 1
    }

    export TC_REPORT_RUN_DIR
    tc_report_apply_default_artifact_paths || return 1

    if ! printf '%s\n' "phase	product	tc_id	automation_id	tc_name	environment	result	note" >"$TC_REPORT_RAW_TSV"; then
        echo "tc_report_init: raw TSV 쓰기 실패: $TC_REPORT_RAW_TSV" >&2
        return 1
    fi
    export TC_REPORT_RAW_TSV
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
    if [[ -z "${TC_REPORT_RAW_TSV:-}" ]]; then
        echo "tc_report_write_final: tc_report_init 을 먼저 호출하세요." >&2
        return 1
    fi
    if [[ ! -f "$TC_REPORT_RAW_TSV" ]]; then
        echo "tc_report_write_final: raw TSV 없음: $TC_REPORT_RAW_TSV" >&2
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

    if ! LC_ALL=C.UTF-8 LANG=C.UTF-8 awk -f "$_awk" "$TC_REPORT_RAW_TSV" "$_api_tmp" "$_post_tmp" "$_final_tmp"; then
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
        if [[ "$(head -c 3 "$_f" 2>/dev/null || true)" == "$bom" ]]; then
            continue
        fi
        { printf '%s' "$bom"; cat "$_f"; } >"${_f}.tmp" && mv "${_f}.tmp" "$_f"
    done
    return 0
}
