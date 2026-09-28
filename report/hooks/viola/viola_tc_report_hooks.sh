#!/bin/bash
# Viola 전 시나리오 — tc_report 연동

[[ "${VIOLA_TC_REPORT_HOOKS_LOADED:-}" == "true" ]] && return 0
VIOLA_TC_REPORT_HOOKS_LOADED=true

_VIOLA_HOOKS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${_VIOLA_HOOKS_DIR}/../tc_report_hooks_common.sh"

_VIOLA_TC_RAW_HEADER="phase	product	tc_id	automation_id	tc_name	environment	result	note"

# ---------------------------------------------------------------------------
# 망 선택
# ---------------------------------------------------------------------------
# create/API: Enter 기본은 항상 내부망 (직전 ids.env 망은 기본값으로 쓰지 않음)
viola_tc_report_prompt_run_network() {
    export TC_REPORT_ENVIRONMENT_DEFAULT="내부망"
    tc_report_hooks_prompt_environment
}

# Biz post: create 가 ids.env 에 저장한 망 우선, 없을 때만 Biz 에서 post 망 선택
viola_tc_report_prompt_run_network_post() {
    if [[ "${TC_REPORT_SKIP_ENV_PROMPT:-0}" == "1" ]]; then
        tc_report_apply_environment "${TC_REPORT_ENVIRONMENT:-${VIOLA_TC_REPORT_ENVIRONMENT:-내부망}}" \
            || tc_report_apply_environment "내부망"
        return 0
    fi
    if [[ "${TC_REPORT_POST_ENV_FROM_CLI:-0}" == "1" ]]; then
        tc_report_apply_environment "${TC_REPORT_ENVIRONMENT:-내부망}" \
            || tc_report_apply_environment "내부망"
        return 0
    fi
    if [[ -n "${VIOLA_TC_REPORT_ENVIRONMENT:-}" ]]; then
        tc_report_apply_environment "$VIOLA_TC_REPORT_ENVIRONMENT"
        return 0
    fi
    if [[ -n "${TC_REPORT_ENVIRONMENT:-}" ]]; then
        tc_report_apply_environment "$TC_REPORT_ENVIRONMENT"
        return 0
    fi
    export TC_REPORT_ENVIRONMENT_DEFAULT="내부망"
    tc_report_hooks_prompt_environment || return $?
    [[ -z "${TC_REPORT_ENVIRONMENT:-}" ]] && tc_report_apply_environment "내부망"
}

# ---------------------------------------------------------------------------
# create 시작 / 종료
# ---------------------------------------------------------------------------
# UTF-8 안전 셸 인용 — printf %q 는 일부 환경에서 한글을 $'\octal' 혼합으로 깨뜨림
_viola_tc_report_shell_quote() {
    local s="${1-}"
    printf "'%s'" "${s//\'/\'\\\'\'}"
}

# create 종료 후 ids.env 에 TSV·run_dir·environment 기록 ($2=ids.env 경로, 생략 시 PROJECT_ROOT/config/ids/ids.env)
viola_tc_report__write_ids_env() {
    local scenario_key="${1:-unknown}"
    local ids_file="${2:-}"
    local env_norm
    [[ -n "${TC_REPORT_RAW_TSV:-}" ]] || return 0
    if [[ -z "$ids_file" && -n "${PROJECT_ROOT:-}" ]]; then
        if declare -f viola_ids_file >/dev/null 2>&1; then
            ids_file="$(viola_ids_file)"
        else
            ids_file="${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/ids/ids.env"
        fi
    fi
    [[ -n "$ids_file" ]] || return 0
    env_norm="$(tc_report_normalize_environment "${TC_REPORT_ENVIRONMENT:-내부망}")"
    {
        echo "export VIOLA_TC_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
        case "$scenario_key" in
            scenario_abn)
                echo "export VIOLA_ABN_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\"" ;;
            scenario_1|scenario_2|scenario_3|scenario_4|scenario_5|scenario_6|scenario_9|scenario_10|scenario_11)
                echo "export VIOLA_S${scenario_key#scenario_}_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\"" ;;
        esac
        echo "export TC_REPORT_RUN_DIR=\"$TC_REPORT_RUN_DIR\""
        echo "export VIOLA_TC_REPORT_ENVIRONMENT=$(_viola_tc_report_shell_quote "$env_norm")"
    } >>"$ids_file"
}

# $1=scenario_key, $2=ids.env 경로(선택)
viola_tc_report_begin() {
    local scenario_key="${1:-unknown}"
    local ids_file="${2:-}"
    unset VIOLA_TC_REPORT_ACTIVE VIOLA_TC_REPORT_SAVED_DIR VIOLA_TC_REPORT_FINISH_DONE
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    export TC_REPORT_PRODUCT=viola
    viola_tc_report_prompt_run_network || return $?
    if ! tc_report_init "$scenario_key"; then
        tc_report_hooks_warn_init_continue
        return 0
    fi
    viola_tc_report__write_ids_env "$scenario_key" "$ids_file"
    export VIOLA_TC_REPORT_ACTIVE=1
}

viola_tc_report_print_saved() {
    local dir="${VIOLA_TC_REPORT_SAVED_DIR:-}"
    unset VIOLA_TC_REPORT_SAVED_DIR
    [[ -n "$dir" ]] || return 0
    dir="${dir%/}"
    echo "📄 TC 리포트 저장 완료"
    echo "   ${dir}"
}

# VIOLA_TC_REPORT_QUIET=1 이면 출력 생략(요약 블록에서 print_saved 호출)
viola_tc_report_finish() {
    local quiet="${VIOLA_TC_REPORT_QUIET:-0}"
    unset VIOLA_TC_REPORT_QUIET
    [[ "${VIOLA_TC_REPORT_FINISH_DONE:-0}" == "1" ]] && return 0
    [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] || return 0
    declare -F tc_report_write_final >/dev/null 2>&1 || return 0
    if tc_report_write_final; then
        export VIOLA_TC_REPORT_SAVED_DIR="${TC_REPORT_RUN_DIR:-}"
        if [[ "$quiet" != "1" ]]; then
            echo ""
            viola_tc_report_print_saved
            echo ""
        fi
    fi
    export VIOLA_TC_REPORT_FINISH_DONE=1
    unset VIOLA_TC_REPORT_ACTIVE
}

# 파이프라인 SSH 등: TC_REPORT_RUN_DIR 이 있으면 create run 폴더에 post 이어 씀
viola_tc_report_apply_pinned_run_dir_from_env() {
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    local rd="${TC_REPORT_RUN_DIR:-}"
    [[ -n "$rd" && -d "$rd" ]] || return 0
    viola_tc_report__apply_run_dir_artifacts "$rd" || true
}

# ---------------------------------------------------------------------------
# 스텝 / post 기록
# ---------------------------------------------------------------------------
_viola_tc_report__echo_console_tc() {
    local res="$1" at="$2" note="$3" res_disp
    if [[ -n "${GREEN:-}" && -n "${RED:-}" && -n "${CYAN:-}" && -n "${NC:-}" ]]; then
        res_disp="${GREEN}PASS${NC}"
        [[ "$res" == "FAIL" ]] && res_disp="${RED}FAIL${NC}"
        [[ "$res" == "SKIP" ]] && res_disp="${YELLOW:-}SKIP${NC}"
        echo -e "📊 TC  (${VIOLA_TC_LOOKUP_TC_ID}) [${at}] ｜ ${res_disp} ｜ ${VIOLA_TC_LOOKUP_TC_NAME}"
        [[ "$res" == "FAIL" && -n "$note" ]] && echo -e "   ${RED}→ ${note:0:200}${NC}"
    else
        echo "📊 TC  (${VIOLA_TC_LOOKUP_TC_ID}) [${at}] ｜ ${res} ｜ ${VIOLA_TC_LOOKUP_TC_NAME}"
        [[ "$res" == "FAIL" && -n "$note" ]] && echo "   → ${note:0:200}"
    fi
}

# record_step_result 와 동일 인자. TC_REPORT_CONSOLE_ONLY=1 이면 콘솔만 출력
viola_tc_record_step_result_tc_report() {
    local step_name="${1:-}"
    local success_flag="${2:-}"
    local http_code="${4:-}"
    local response_body="${5:-}"
    local res="PASS"
    if [[ "$success_flag" == [Ss][Kk][Ii][Pp] || "$http_code" == [Ss][Kk][Ii][Pp] ]]; then
        res="SKIP"
    elif [[ "$success_flag" != "true" ]]; then
        res="FAIL"
    fi
    local note=""
    if [[ "$res" == "FAIL" || "$res" == "SKIP" ]]; then
        if [[ "$res" == "FAIL" && -n "${http_code//[[:space:]]/}" && "$http_code" != [Ss][Kk][Ii][Pp] ]]; then
            note="HTTP ${http_code} ${response_body:-}"
        else
            note="${response_body:-}"
        fi
        note="${note#"${note%%[![:space:]]*}"}"
        note="${note%"${note##*[![:space:]]}"}"
        note="${note:0:500}"
    fi

    local _csv=0 _console=0
    [[ -n "${TC_REPORT_RAW_TSV:-}" && -f "${TC_REPORT_RAW_TSV:-}" ]] && _csv=1
    [[ "${TC_REPORT_CONSOLE_ONLY:-0}" == "1" ]] && _console=1
    [[ "$_csv" -eq 0 && "$_console" -eq 0 ]] && return 0

    local at _hint
    _hint="$(viola_tc_phase_hint_from_text "$step_name")"
    while read -r at; do
        [[ -z "$at" ]] && continue
        if [[ -n "$_hint" ]]; then
            viola_tc_lookup_at "$at" "$_hint" || continue
        else
            viola_tc_lookup_at "$at" || continue
        fi
        [[ "$_console" -eq 1 ]] && _viola_tc_report__echo_console_tc "$res" "$at" "$note"
        [[ "$_csv" -eq 1 ]] && \
            tc_report_append_raw api "$VIOLA_TC_LOOKUP_TC_ID" "$at" "$VIOLA_TC_LOOKUP_TC_NAME" "$res" "$note"
    done < <(printf '%s\n' "$step_name" | grep -oE 'AT-VLA-(S[0-9]{2}|ABN)-[0-9]{3}' | sort -u)
}

# $1 automation_id  $2 PASS|FAIL|SKIP  $3 note(선택)
viola_tc_report_append_post() {
    [[ -n "${TC_REPORT_RAW_TSV:-}" && -f "${TC_REPORT_RAW_TSV}" ]] || return 0
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    local at="${1:-}"
    local res="${2:-PASS}"
    local note="${3:-}"
    if ! viola_tc_lookup_at "$at"; then
        local _map_hint=""
        declare -F viola_tc_registry_file_hint_from_at >/dev/null 2>&1 && \
            _map_hint="$(viola_tc_registry_file_hint_from_at "$at" 2>/dev/null || true)"
        echo "⚠️ Post TC 매핑 정보를 확인할 수 없습니다." >&2
        echo "   Automation ID: ${at}" >&2
        [[ -n "${_map_hint}" ]] && echo "   확인 파일: ${_map_hint}" >&2
        return 0
    fi
    tc_report_append_raw post "$VIOLA_TC_LOOKUP_TC_ID" "$at" "$VIOLA_TC_LOOKUP_TC_NAME" "$res" "$(tc_report__sanitize_field "$note")"
}

# ---------------------------------------------------------------------------
# Biz post — Deploy 경로 remap / 기록 파일 확보
# ---------------------------------------------------------------------------
viola_tc_report_leaf_from_path() {
    local p="${1:-}"
    [[ -n "$p" ]] || return 1
    p="${p//\\//}"
    if [[ "$p" =~ (scenario_[^/]+)/([0-9]{8}_[0-9]{6})(/|$) ]]; then
        printf '%s/%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
        return 0
    fi
    return 1
}

viola_tc_report_run_dir_under_base() {
    local run_dir="${1:-}" base="${2:-}"
    [[ -n "$run_dir" && -n "$base" ]] || return 1
    case "$run_dir" in
        "$base"|"$base"/*) return 0 ;;
        *) return 1 ;;
    esac
}

viola_tc_report__apply_run_dir_artifacts() {
    local run_dir="${1:-}"
    [[ -n "$run_dir" ]] || return 1
    export TC_REPORT_RUN_DIR="$run_dir"
    tc_report_apply_default_artifact_paths
}

viola_tc_report_reset_post_rows() {
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    local tsv="${TC_REPORT_RAW_TSV:-}" tmp
    [[ -n "$tsv" && -f "$tsv" ]] || return 0
    tmp="$(mktemp "${TMPDIR:-/tmp}/tc_report_reset_post.XXXXXX")" || return 1
    if awk -F'\t' 'NR == 1 || $1 != "post"' "$tsv" >"$tmp"; then
        mv "$tmp" "$tsv" || { rm -f "$tmp"; return 1; }
    else
        rm -f "$tmp"
        return 1
    fi
}

viola_tc_report__warn_create_results_missing() {
    echo "⚠️ Create 단계의 테스트 결과를 찾을 수 없습니다." >&2
    echo "" >&2
    echo "   새 결과 기록 경로: ${TC_REPORT_RUN_DIR}" >&2
    echo "   Create 결과 없이 Post 결과만 기록됩니다." >&2
    echo "   전체 결과가 필요한 경우 Create 단계부터 다시 수행해주세요." >&2
    echo "" >&2
}

_viola_tc_report__writable_dir() {
    local d="${1:-}"
    [[ -n "$d" && -d "$d" ]] && { [[ -w "$d" ]] || [[ -w "$(dirname "$d")" ]]; }
}

# 기록 파일이 있으면 post 행만 리셋, 없으면 헤더 생성 후 Create 누락 안내
_viola_tc_report__ensure_raw_header() {
    [[ -f "${TC_REPORT_RAW_TSV:-}" ]] && return 0
    printf '%s\n' "$_VIOLA_TC_RAW_HEADER" >"$TC_REPORT_RAW_TSV" || return 1
    viola_tc_report__warn_create_results_missing
}

_viola_tc_report__init_or_reset_raw() {
    if [[ -f "${TC_REPORT_RAW_TSV:-}" ]]; then
        viola_tc_report_reset_post_rows
        return 0
    fi
    _viola_tc_report__ensure_raw_header
}

# $1: scenario_key — Deploy 절대경로는 mkdir 하지 않고 $base/<scenario>/<stamp> 로 remap
viola_tc_report_ensure_writable_raw_tsv() {
    local scenario_key="${1:-unknown}"
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0

    local repo_root=""
    if declare -F tc_report__repo_root >/dev/null 2>&1; then
        repo_root="$(tc_report__repo_root)" || true
    fi
    [[ -z "$repo_root" || ! -d "$repo_root" ]] && return 0

    local base="${TC_REPORT_BASE_DIR:-${TC_REPORT_RESULTS_ROOT:-$repo_root/report}/runs/${TC_REPORT_PRODUCT:-viola}}"
    local tsv="${TC_REPORT_RAW_TSV:-}"
    if [[ -n "$tsv" && -f "$tsv" ]] && { [[ -w "$tsv" ]] || [[ -w "$(dirname "$tsv")" ]]; }; then
        export TC_REPORT_RUN_DIR="${TC_REPORT_RUN_DIR:-$(dirname "$tsv")}"
        viola_tc_report__apply_run_dir_artifacts "$TC_REPORT_RUN_DIR" || return 1
        export TC_REPORT_RAW_TSV="$tsv"
        viola_tc_report_reset_post_rows
        return 0
    fi

    local leaf="" mapped="" mapped_tsv=""
    leaf="$(viola_tc_report_leaf_from_path "${tsv:-}")" \
        || leaf="$(viola_tc_report_leaf_from_path "${TC_REPORT_RUN_DIR:-}")" \
        || true
    if [[ -n "$leaf" ]]; then
        mapped="$base/$leaf"
        mapped_tsv="$mapped/raw_steps_$(basename "$leaf").tsv"
        if [[ -f "$mapped_tsv" ]]; then
            viola_tc_report__apply_run_dir_artifacts "$mapped" || return 1
            export TC_REPORT_RAW_TSV="$mapped_tsv"
            viola_tc_report_reset_post_rows
            return 0
        fi
        if [[ -d "$mapped" ]] || mkdir -p "$mapped" 2>/dev/null; then
            if _viola_tc_report__writable_dir "$mapped"; then
                unset TC_REPORT_RAW_TSV TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV
                viola_tc_report__apply_run_dir_artifacts "$mapped" || return 1
                _viola_tc_report__init_or_reset_raw || return 1
                return 0
            fi
        fi
    fi

    if [[ -n "${TC_REPORT_RUN_DIR:-}" ]] && viola_tc_report_run_dir_under_base "$TC_REPORT_RUN_DIR" "$base"; then
        mkdir -p "$TC_REPORT_RUN_DIR" 2>/dev/null || true
        if _viola_tc_report__writable_dir "$TC_REPORT_RUN_DIR"; then
            viola_tc_report__apply_run_dir_artifacts "$TC_REPORT_RUN_DIR" || return 1
            _viola_tc_report__init_or_reset_raw || return 1
            return 0
        fi
    fi

    local scen_safe run_id
    if declare -F tc_report__fs_segment >/dev/null 2>&1; then
        scen_safe="$(tc_report__fs_segment "$scenario_key")"
    else
        scen_safe="$(printf '%s' "${scenario_key:-unknown}" | tr '/\\' '__' | tr -d '\n\r')"
    fi
    run_id="${TC_REPORT_RUN_ID:-${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}}"

    export TC_REPORT_RUN_DIR="$base/$scen_safe/$run_id"
    mkdir -p "$TC_REPORT_RUN_DIR" || return 1
    unset TC_REPORT_RAW_TSV TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV
    viola_tc_report__apply_run_dir_artifacts "$TC_REPORT_RUN_DIR" || return 1
    _viola_tc_report__ensure_raw_header || return 1
}
