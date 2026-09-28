#!/bin/bash
# TC 실행 결과를 raw TSV에 기록하고, 종료 시 CSV 리포트를 생성하는 공통 엔진.
# init(시나리오 시작) → append_raw(스텝마다) → write_final(CSV 저장)

# shellcheck disable=SC2030,SC2031

: "${TC_REPORT_PRODUCT:=viola}"

# 망 선택지·정규화 (report/tc_report_environment.sh)
# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tc_report_environment.sh"

# SSH·파이프 등에서 /dev/tty 노드는 있으나 controlling TTY 없음 — 실제 쓰기 가능할 때만 true
tc_report__tty_usable() {
	[[ -r /dev/tty && -w /dev/tty ]] || return 1
	printf '' >/dev/tty 2>/dev/null || return 1
}

# TC 리포트 시작 전 수행 망 선택 — Contrabass·Viola·Ceph 공통
# 기본값: TC_REPORT_ENVIRONMENT_DEFAULT (미설정 시 내부망) · 생략: TC_REPORT_SKIP_ENV_PROMPT=1
tc_report_prompt_environment() {
    if [[ "${TC_REPORT_SKIP_ENV_PROMPT:-0}" == "1" ]]; then
        tc_report_apply_environment "${TC_REPORT_ENVIRONMENT:-${TC_REPORT_ENVIRONMENT_DEFAULT:-내부망}}" \
            || tc_report_apply_environment "${TC_REPORT_ENVIRONMENT_DEFAULT:-내부망}"
        return 0
    fi

    local _default _choices=() _def_idx=1 _in="" _use_tty=0 i n
    _default="$(tc_report_normalize_environment "${TC_REPORT_ENVIRONMENT_DEFAULT:-내부망}")"
    mapfile -t _choices < <(tc_report_environment_canonical_list)
    for i in "${!_choices[@]}"; do
        if [[ "${_choices[$i]}" == "$_default" ]]; then
            _def_idx="$((i + 1))"
            break
        fi
    done

    unset _CB_PASS_BATCH_CONTINUOUS _CB_POLL_EMITTED_REACHED 2>/dev/null || true

    if tc_report__tty_usable; then
        _use_tty=1
    elif [[ -t 0 ]]; then
        _use_tty=0
    else
        if [[ -n "${TC_REPORT_ENVIRONMENT:-}" ]]; then
            tc_report_apply_environment "$TC_REPORT_ENVIRONMENT" \
                || tc_report_apply_environment "$_default"
        else
            tc_report_apply_environment "$_default"
        fi
        return 0
    fi

    unset TC_REPORT_ENVIRONMENT

    _tc_report__env_raw() {
        if [[ "$_use_tty" -eq 1 ]]; then
            printf '%b' "$1" >/dev/tty 2>/dev/null || printf '%b' "$1"
        else
            printf '%b' "$1"
        fi
    }

    _tc_report__env_emit() {
        _tc_report__env_raw "$1\n"
    }

    # Enter 뒤 커서가 다음 줄에 있을 때, 바로 위 N줄을 지운다 (목록 재출력 없음)
    _tc_report__env_erase_lines() {
        local _n="${1:-1}" _i
        for ((_i = 0; _i < _n; _i++)); do
            _tc_report__env_raw '\033[1A\033[2K'
        done
    }

    _tc_report__env_read() {
        local _prompt="$1"
        _tc_report__env_raw "$_prompt"
        if [[ "$_use_tty" -eq 1 ]]; then
            IFS= read -r _in </dev/tty 2>/dev/null || _in=""
        else
            IFS= read -r _in || _in=""
        fi
        _in="${_in#"${_in%%[![:space:]]*}"}"
        _in="${_in%"${_in##*[![:space:]]}"}"
        _in="${_in//$'\r'/}"
    }

    local _custom_n=$((${#_choices[@]} + 1))
    _tc_report__env_emit ""
    _tc_report__env_emit "📊 TC 리포트: 테스트 수행 환경을 선택하세요."
    _tc_report__env_emit ""
    for i in "${!_choices[@]}"; do
        n="$((i + 1))"
        if [[ "$n" == "$_def_idx" ]]; then
            _tc_report__env_emit "  ${CYAN:-}[${n}]${NC:-} ${_choices[$i]}  (Enter=기본)"
        else
            _tc_report__env_emit "  ${CYAN:-}[${n}]${NC:-} ${_choices[$i]}"
        fi
    done
    _tc_report__env_emit "  ${CYAN:-}[${_custom_n}]${NC:-} 직접 입력"
    _tc_report__env_emit ""
    _tc_report__env_emit "  ${CYAN:-}[q]${NC:-} 취소"
    _tc_report__env_emit ""

    while true; do
        _tc_report__env_read "Select > "

        if [[ -z "$_in" ]]; then
            tc_report_apply_environment "$_default"
            return 0
        fi
        if [[ "$_in" == "q" || "$_in" == "Q" ]]; then
            _tc_report__env_emit ""
            _tc_report__env_emit "↩️  TC 리포트 입력을 취소했습니다. 시나리오 선택으로 돌아갑니다."
            _tc_report__env_emit ""
            unset TC_REPORT_ENVIRONMENT
            return 2
        fi
        if [[ "$_in" == "$_custom_n" ]]; then
            local _custom_first=1
            while true; do
                if [[ "$_custom_first" -eq 1 ]]; then
                    _tc_report__env_read "\n  >> 망 이름을 입력하세요. (b=목록으로 / q=취소): "
                    _custom_first=0
                else
                    _tc_report__env_read "  >> 망 이름을 입력하세요. (b=목록으로 / q=취소): "
                fi
                if [[ -z "$_in" ]]; then
                    _tc_report__env_emit "${YELLOW:-}⚠️  망 이름을 입력하세요.${NC:-}"
                    sleep 1
                    _tc_report__env_erase_lines 2
                    continue
                fi
                if [[ "$_in" == "b" || "$_in" == "B" ]]; then
                    _tc_report__env_erase_lines 2
                    break
                fi
                if [[ "$_in" == "q" || "$_in" == "Q" ]]; then
                    _tc_report__env_emit ""
                    _tc_report__env_emit "↩️  TC 리포트 입력을 취소했습니다. 시나리오 선택으로 돌아갑니다."
                    _tc_report__env_emit ""
                    unset TC_REPORT_ENVIRONMENT
                    return 2
                fi
                if ! tc_report_environment_is_filename_safe "$_in"; then
                    _tc_report__env_emit "${YELLOW:-}⚠️  파일명에 사용할 수 없는 문자입니다. (/ \\ : * ? \" < > | · 제어문자 불가, 최대 64자)${NC:-}"
                    sleep 1
                    _tc_report__env_erase_lines 2
                    continue
                fi
                tc_report_apply_environment "$_in" || {
                    _tc_report__env_emit "${YELLOW:-}⚠️  망 이름을 입력하세요.${NC:-}"
                    sleep 1
                    _tc_report__env_erase_lines 2
                    continue
                }
                return 0
            done
            continue
        fi
        if [[ "$_in" =~ ^[0-9]+$ ]] && (( _in >= 1 && _in <= ${#_choices[@]} )); then
            tc_report_apply_environment "${_choices[$((_in - 1))]}"
            return 0
        fi
        _tc_report__env_emit "${YELLOW:-}⚠️  1-${_custom_n} 번호, Enter(기본), q(취소)만 입력해 주세요.${NC:-}"
        sleep 1
        _tc_report__env_erase_lines 2
    done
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
    root=$(tc_report__repo_root) || return 1

    local results_root="${TC_REPORT_RESULTS_ROOT:-}"
    if [[ -z "$results_root" && -d "$root/../report/runs" ]]; then
        results_root="$(cd "$root/../report" && pwd)"
    fi
    local base="${TC_REPORT_BASE_DIR:-${results_root:-$root/report}/runs/${TC_REPORT_PRODUCT}}"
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
        echo -e "${RED:-}❌ TC 리포트 저장 경로를 생성할 수 없습니다.${NC:-}" >&2
        echo "   경로: $TC_REPORT_RUN_DIR" >&2
        return 1
    }

    export TC_REPORT_RUN_DIR
    tc_report_apply_default_artifact_paths || return 1

    if ! printf '%s\n' "phase	product	tc_id	automation_id	tc_name	environment	result	note" >"$TC_REPORT_RAW_TSV"; then
        echo -e "${RED:-}❌ 테스트 결과를 기록할 수 없습니다.${NC:-}" >&2
        echo "   경로: $TC_REPORT_RAW_TSV" >&2
        return 1
    fi
    export TC_REPORT_RAW_TSV
    return 0
}

tc_report_append_raw() {
    if [[ -z "${TC_REPORT_RAW_TSV:-}" || ! -f "$TC_REPORT_RAW_TSV" ]]; then
        return 1
    fi
    local phase product tc_id at_id tc_name env_name res note
    phase=$(tc_report__sanitize_field "$1")
    product=$(tc_report__sanitize_field "${TC_REPORT_PRODUCT}")
    tc_id=$(tc_report__sanitize_field "$2")
    at_id=$(tc_report__sanitize_field "$3")
    tc_name=$(tc_report__sanitize_field "$4")
    env_name=$(tc_report__sanitize_field "$(tc_report_normalize_environment "${TC_REPORT_ENVIRONMENT:-내부망}")")
    res=$(tc_report__sanitize_field "$5")
    note=$(tc_report__sanitize_field "$6")

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$phase" "$product" "$tc_id" "$at_id" "$tc_name" "$env_name" "$res" "$note" >>"$TC_REPORT_RAW_TSV"
}

tc_report_write_final() {
    if [[ -z "${TC_REPORT_RAW_TSV:-}" ]]; then
        return 1
    fi
    if [[ ! -f "$TC_REPORT_RAW_TSV" ]]; then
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
        return 1
    fi

    chmod -f u+w "$run_dir" "$api_csv" "$post_csv" "$final_csv" 2>/dev/null || true
    rm -f "$api_csv" "$post_csv" "$final_csv" \
        "${api_csv}.tmp" "${post_csv}.tmp" "${final_csv}.tmp" 2>/dev/null || true

    local _td _api_tmp _post_tmp _final_tmp
    _td=$(mktemp -d "${TMPDIR:-/tmp}/tc_report.XXXXXX") || return 1
    _api_tmp="$_td/api_result.csv"
    _post_tmp="$_td/post_result.csv"
    _final_tmp="$_td/final_by_tc.csv"

    if ! LC_ALL=C.UTF-8 LANG=C.UTF-8 awk -f "$_awk" "$TC_REPORT_RAW_TSV" "$_api_tmp" "$_post_tmp" "$_final_tmp"; then
        rm -rf "$_td"
        return 1
    fi

    if ! cp -f "$_api_tmp" "$api_csv" || ! cp -f "$_post_tmp" "$post_csv" || ! cp -f "$_final_tmp" "$final_csv"; then
        echo -e "${RED:-}❌ TC 리포트 결과 파일을 저장할 수 없습니다.${NC:-}" >&2
        echo "   경로: ${api_csv}" >&2
        echo "   확인: 파일이 Excel 등에서 열려 있으면 닫고 다시 시도해주세요." >&2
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
