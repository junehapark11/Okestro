#!/bin/bash
# =============================================================================
# Viola 전 시나리오 — tc_report 연동
# =============================================================================

# create/API: Enter 기본은 항상 내부망 (직전 ids.env 망은 기본값으로 쓰지 않음)
viola_tc_report_prompt_run_network() {
    export TC_REPORT_ENVIRONMENT_DEFAULT="내부망"
    tc_report_prompt_environment || return $?
}

# Biz post: create 가 ids.env 에 저장한 망 우선, 없을 때만 Biz 에서 post 망 선택
viola_tc_report_prompt_run_network_post() {
    if [[ "${TC_REPORT_SKIP_ENV_PROMPT:-0}" == "1" ]]; then
        tc_report_apply_environment "${TC_REPORT_ENVIRONMENT:-${VIOLA_TC_REPORT_ENVIRONMENT:-내부망}}"
        return 0
    fi
    if [[ "${TC_REPORT_POST_ENV_FROM_CLI:-0}" == "1" ]]; then
        tc_report_apply_environment "${TC_REPORT_ENVIRONMENT:-내부망}"
        return 0
    fi
    # scenario_N_create 가 sN_id.env 에 저장한 VIOLA_TC_REPORT_ENVIRONMENT
    if [[ -n "${VIOLA_TC_REPORT_ENVIRONMENT:-}" ]]; then
        tc_report_apply_environment "$VIOLA_TC_REPORT_ENVIRONMENT"
        return 0
    fi
    if [[ -n "${TC_REPORT_ENVIRONMENT:-}" ]]; then
        tc_report_apply_environment "$TC_REPORT_ENVIRONMENT"
        return 0
    fi
    # create 망 없음 — Biz 에서 post 망 선택
    export TC_REPORT_ENVIRONMENT_DEFAULT="내부망"
    tc_report_prompt_environment || return $?
    [[ -z "${TC_REPORT_ENVIRONMENT:-}" ]] && tc_report_apply_environment "내부망"
}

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
            ids_file="$PROJECT_ROOT/config/ids/ids.env"
        fi
    fi
    [[ -n "$ids_file" ]] || return 0
    env_norm="$(tc_report_normalize_environment "${TC_REPORT_ENVIRONMENT:-내부망}")"
    {
        echo "export VIOLA_TC_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
        case "$scenario_key" in
            scenario_1) echo "export VIOLA_S1_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\"" ;;
            scenario_2) echo "export VIOLA_S2_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\"" ;;
            scenario_3) echo "export VIOLA_S3_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\"" ;;
            scenario_4) echo "export VIOLA_S4_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\"" ;;
            scenario_5) echo "export VIOLA_S5_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\"" ;;
            scenario_6) echo "export VIOLA_S6_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\"" ;;
            scenario_9) echo "export VIOLA_S9_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\"" ;;
            scenario_10) echo "export VIOLA_S10_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\"" ;;
            scenario_11) echo "export VIOLA_S11_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\"" ;;
            scenario_abn) echo "export VIOLA_ABN_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\"" ;;
        esac
        echo "export TC_REPORT_RUN_DIR=\"$TC_REPORT_RUN_DIR\""
        echo "export VIOLA_TC_REPORT_ENVIRONMENT=$(_viola_tc_report_shell_quote "$env_norm")"
    } >>"$ids_file"
}

# create 시나리오 시작 — $1=scenario_key, $2=ids.env 경로(선택)
viola_tc_report_begin() {
    local scenario_key="${1:-unknown}"
    local ids_file="${2:-}"
    unset VIOLA_TC_REPORT_ACTIVE VIOLA_TC_REPORT_SAVED_DIR VIOLA_TC_REPORT_FINISH_DONE
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    export TC_REPORT_PRODUCT=viola
    viola_tc_report_prompt_run_network || return $?
    if ! tc_report_init "$scenario_key"; then
        echo "⚠️  TC 리포트: tc_report_init 실패 — raw TSV 없이 계속합니다." >&2
        return 0
    fi
    viola_tc_report__write_ids_env "$scenario_key" "$ids_file"
    export VIOLA_TC_REPORT_ACTIVE=1
    return 0
}

# 테스트 결과 요약 하단 — TC run 디렉터리 출력 (print_scenario_result / 조기 종료용)
viola_tc_report_print_saved() {
    local dir="${VIOLA_TC_REPORT_SAVED_DIR:-}"
    unset VIOLA_TC_REPORT_SAVED_DIR
    [[ -n "$dir" ]] || return 0
    dir="${dir%/}"
    echo "📄 TC 리포트 저장 완료"
    echo "   ${dir}"
}

# create 시나리오 종료 — raw TSV → CSV.
# VIOLA_TC_REPORT_QUIET=1 이면 출력 생략(요약 블록에서 print_saved 호출).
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

# 파이프라인 SSH 등: export TC_REPORT_RUN_DIR 이 있으면 create run 폴더에 post 이어 씀
viola_tc_report_apply_pinned_run_dir_from_env() {
    if [[ "${TC_REPORT_DISABLE:-0}" == "1" ]]; then
        return 0
    fi
    local rd="${TC_REPORT_RUN_DIR:-}"
    [[ -n "$rd" && -d "$rd" ]] || return 0
    export TC_REPORT_RUN_DIR="$rd"
    tc_report_apply_default_artifact_paths
    return 0
}

# record_step_result 와 동일 인자: step_name, 성공여부, duration, http_code, body, timestamp
# TC_REPORT_CONSOLE_ONLY=1 이면 CSV 없이 콘솔에만 TC 한 줄 출력 (삭제 시나리오 등)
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

    local _csv=0
    [[ -n "${TC_REPORT_RAW_TSV:-}" && -f "${TC_REPORT_RAW_TSV:-}" ]] && _csv=1
    local _console=0
    [[ "${TC_REPORT_CONSOLE_ONLY:-0}" == "1" ]] && _console=1
    [[ "$_csv" -eq 0 && "$_console" -eq 0 ]] && return 0

    local at _hint
    _hint="$(viola_tc_phase_hint_from_text "$step_name")"
    # step_name 안의 모든 AT-VLA-Sxx-xxx 또는 AT-VLA-ABN-xxx (중복 제거)
    while read -r at; do
        [[ -z "$at" ]] && continue
        if [[ -n "$_hint" ]]; then
            viola_tc_lookup_at "$at" "$_hint" || continue
        else
            viola_tc_lookup_at "$at" || continue
        fi
        if [[ "$_console" -eq 1 ]]; then
            if [[ -n "${GREEN:-}" && -n "${RED:-}" && -n "${CYAN:-}" && -n "${NC:-}" ]]; then
                local res_disp="${GREEN}PASS${NC}"
                [[ "$res" == "FAIL" ]] && res_disp="${RED}FAIL${NC}"
                [[ "$res" == "SKIP" ]] && res_disp="${YELLOW:-}SKIP${NC}"
                echo -e "  ${CYAN}📊 TC${NC}  (${VIOLA_TC_LOOKUP_TC_ID})  [${at}]  ${res_disp}  ${VIOLA_TC_LOOKUP_TC_NAME}"
            else
                echo "  📊 TC  (${VIOLA_TC_LOOKUP_TC_ID})  [${at}]  ${res}  ${VIOLA_TC_LOOKUP_TC_NAME}"
            fi
            if [[ "$res" == "FAIL" && -n "$note" ]]; then
                if [[ -n "${RED:-}" && -n "${NC:-}" ]]; then
                    echo -e "      ${RED}→ ${note:0:200}${NC}"
                else
                    echo "      → ${note:0:200}"
                fi
            fi
        fi
        if [[ "$_csv" -eq 1 ]]; then
            tc_report_append_raw api "$VIOLA_TC_LOOKUP_TC_ID" "$at" "$VIOLA_TC_LOOKUP_TC_NAME" "$res" "$note"
        fi
    done < <(printf '%s\n' "$step_name" | grep -oE 'AT-VLA-(S[0-9]{2}|ABN)-[0-9]{3}' | sort -u)
}

# post-script 구간 1건 (AT ID 는 맵에 있어야 함) — TSV 기록만 (콘솔 출력은 각 post 스크립트)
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
        echo "⚠️  TC 맵 조회 실패: post automation_id=$at${_map_hint:+ (${_map_hint} 확인)}." >&2
        return 0
    fi

    tc_report_append_raw post "$VIOLA_TC_LOOKUP_TC_ID" "$at" "$VIOLA_TC_LOOKUP_TC_NAME" "$res" "$(tc_report__sanitize_field "$note")"
}

# ids.env·Deploy 절대경로에서 scenario_N/YYYYMMDD_HHMMSS leaf 추출 (Biz remap 용)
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

# run_dir 가 이 호스트 report base 아래인지 (Deploy /mnt/c/... 등 외래 경로 거부)
viola_tc_report_run_dir_under_base() {
    local run_dir="${1:-}" base="${2:-}"
    [[ -n "$run_dir" && -n "$base" ]] || return 1
    case "$run_dir" in
        "$base"|"$base"/*) return 0 ;;
        *) return 1 ;;
    esac
}

# TC_REPORT_* 아티팩트 경로를 run_dir 기준으로 맞춤
viola_tc_report__apply_run_dir_artifacts() {
    local run_dir="${1:-}"
    [[ -n "$run_dir" ]] || return 1
    export TC_REPORT_RUN_DIR="$run_dir"
    if declare -F tc_report_apply_default_artifact_paths >/dev/null 2>&1; then
        tc_report_apply_default_artifact_paths || return 1
    else
        local _st
        _st="$(basename "$run_dir")"
        export TC_REPORT_RAW_TSV="${TC_REPORT_RAW_TSV:-$run_dir/raw_steps_${_st}.tsv}"
        export TC_REPORT_FINAL_CSV="${TC_REPORT_FINAL_CSV:-$run_dir/final_result_${_st}.csv}"
        export TC_REPORT_API_CSV="${TC_REPORT_API_CSV:-$run_dir/api_result_${_st}.csv}"
        export TC_REPORT_POST_CSV="${TC_REPORT_POST_CSV:-$run_dir/post_result_${_st}.csv}"
    fi
    return 0
}

# post 재실행 시 이전 post 행을 제거하고 이번 결과만 남긴다 (API/create 행은 유지)
viola_tc_report_reset_post_rows() {
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    local tsv="${TC_REPORT_RAW_TSV:-}"
    [[ -n "$tsv" && -f "$tsv" ]] || return 0
    local tmp
    tmp="$(mktemp "${TMPDIR:-/tmp}/tc_report_reset_post.XXXXXX")" || return 1
    if awk -F'\t' 'NR == 1 || $1 != "post"' "$tsv" >"$tmp"; then
        mv "$tmp" "$tsv" || { rm -f "$tmp"; return 1; }
    else
        rm -f "$tmp"
        return 1
    fi
    return 0
}

# Biz 등 다른 호스트에서 post 실행 시 ids.env 의 TSV 경로가 Deploy 절대경로로만 있으면 -f 검사 실패 → post 가 CSV 에 안 쌓임.
# Deploy 경로(/mnt/c/...)는 mkdir 하지 않고 $base/<scenario>/<stamp> 로 remap 한다.
# $1: scenario_key — 신규 run 시 <base>/<scenario_key>/<run_id>/ (run_id 는 TC_REPORT_RUN_ID·TIMESTAMP·date)
viola_tc_report_ensure_writable_raw_tsv() {
    local scenario_key="${1:-unknown}"
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    local repo_root="${TC_REPORT_REPO_ROOT:-}"
    if [[ -z "$repo_root" && -n "${PROJECT_ROOT:-}" ]]; then
        repo_root="$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)" || true
    fi
    [[ -z "$repo_root" || ! -d "$repo_root" ]] && return 0

    local base="${TC_REPORT_BASE_DIR:-$repo_root/report/runs/${TC_REPORT_PRODUCT:-viola}}"
    local tsv="${TC_REPORT_RAW_TSV:-}"
    if [[ -n "$tsv" && -f "$tsv" ]]; then
        if [[ -w "$tsv" ]] || [[ -w "$(dirname "$tsv")" ]]; then
            export TC_REPORT_RUN_DIR="${TC_REPORT_RUN_DIR:-$(dirname "$tsv")}"
            export TC_REPORT_RAW_TSV="$tsv"
            local _st
            _st="$(basename "$TC_REPORT_RUN_DIR")"
            export TC_REPORT_FINAL_CSV="${TC_REPORT_FINAL_CSV:-$TC_REPORT_RUN_DIR/final_result_${_st}.csv}"
            export TC_REPORT_API_CSV="${TC_REPORT_API_CSV:-$TC_REPORT_RUN_DIR/api_result_${_st}.csv}"
            export TC_REPORT_POST_CSV="${TC_REPORT_POST_CSV:-$TC_REPORT_RUN_DIR/post_result_${_st}.csv}"
            viola_tc_report_reset_post_rows
            return 0
        fi
    fi

    # Deploy 절대경로 → 이 서버 report base 의 동일 leaf (pipeline rsync 대상)
    local leaf="" mapped="" mapped_tsv=""
    leaf="$(viola_tc_report_leaf_from_path "${tsv:-}")" \
        || leaf="$(viola_tc_report_leaf_from_path "${TC_REPORT_RUN_DIR:-}")" \
        || true
    if [[ -n "$leaf" ]]; then
        mapped="$base/$leaf"
        mapped_tsv="$mapped/raw_steps_$(basename "$leaf").tsv"
        if [[ -f "$mapped_tsv" ]]; then
            export TC_REPORT_RAW_TSV="$mapped_tsv"
            viola_tc_report__apply_run_dir_artifacts "$mapped" || return 1
            viola_tc_report_reset_post_rows
            return 0
        fi
        if [[ -d "$mapped" ]] || mkdir -p "$mapped" 2>/dev/null; then
            if [[ -d "$mapped" ]] && { [[ -w "$mapped" ]] || [[ -w "$(dirname "$mapped")" ]]; }; then
                # ids.env 외래 경로 폐기 후 remap
                unset TC_REPORT_RAW_TSV TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV
                viola_tc_report__apply_run_dir_artifacts "$mapped" || return 1
                if [[ ! -f "$TC_REPORT_RAW_TSV" ]]; then
                    printf '%s\n' "phase	product	tc_id	automation_id	tc_name	environment	result	note" >"$TC_REPORT_RAW_TSV" || return 1
                    echo "   ⚠️  TC 리포트: ids.env 의 Deploy 경로 TSV 가 이 서버에 없어 $TC_REPORT_RUN_DIR 에 새 $(basename "$TC_REPORT_RAW_TSV") 를 만들었습니다." >&2
                    echo -e "       API(create) 단계가 비어 있습니다. 파이프라인에서 동일 run 폴더를 동기화한 뒤 post 를 다시 실행하세요. \n" >&2
                else
                    viola_tc_report_reset_post_rows
                fi
                return 0
            fi
        fi
    fi

    # 로컬 report base 아래 run_dir 만 그대로 사용 (외래 /mnt/c/... 등은 mkdir 금지)
    if [[ -n "${TC_REPORT_RUN_DIR:-}" ]] && viola_tc_report_run_dir_under_base "$TC_REPORT_RUN_DIR" "$base"; then
        mkdir -p "$TC_REPORT_RUN_DIR" 2>/dev/null || true
        if [[ -d "$TC_REPORT_RUN_DIR" ]] && { [[ -w "$TC_REPORT_RUN_DIR" ]] || [[ -w "$(dirname "$TC_REPORT_RUN_DIR")" ]]; }; then
            viola_tc_report__apply_run_dir_artifacts "$TC_REPORT_RUN_DIR" || return 1
            if [[ ! -f "$TC_REPORT_RAW_TSV" ]]; then
                printf '%s\n' "phase	product	tc_id	automation_id	tc_name	environment	result	note" >"$TC_REPORT_RAW_TSV" || return 1
                echo "   ⚠️  TC 리포트: ids.env 의 TSV 경로가 이 서버에 없어 $TC_REPORT_RUN_DIR 에 새 $(basename "$TC_REPORT_RAW_TSV") 를 만들었습니다." >&2
                echo -e "       API(create) 단계가 비어 있습니다. Deploy 의 동일 run 폴더에서 raw TSV 를 복사한 뒤 post 를 다시 실행하면 통합됩니다. \n" >&2
            else
                viola_tc_report_reset_post_rows
            fi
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

    if [[ ! -f "$TC_REPORT_RAW_TSV" ]]; then
        printf '%s\n' "phase	product	tc_id	automation_id	tc_name	environment	result	note" >"$TC_REPORT_RAW_TSV" || return 1
        echo "   ⚠️  TC 리포트: ids.env 의 TSV 경로가 이 서버에 없어 $TC_REPORT_RUN_DIR 에 새 $(basename "$TC_REPORT_RAW_TSV") 를 만들었습니다." >&2
        echo -e "       API(create) 단계가 비어 있습니다. Deploy 의 동일 run 폴더에서 raw TSV 를 복사한 뒤 post 를 다시 실행하면 통합됩니다. \n" >&2
    fi
    return 0
}
