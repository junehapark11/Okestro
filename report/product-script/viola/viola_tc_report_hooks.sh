#!/bin/bash
# =============================================================================
# Viola 전 시나리오 — tc_report 연동 (API: record_step_result / Post: 구간별 호출)
# 선행: scenario_common.sh 가 report/tc_report.sh · viola_tc_id_map.sh 를 로드한 뒤 source
# =============================================================================

# record_step_result 와 동일 인자: step_name, 성공여부, duration, http_code, body, timestamp
# TC_REPORT_CONSOLE_ONLY=1 이면 CSV 없이 콘솔에만 TC 한 줄 출력 (삭제 시나리오 등)
viola_tc_record_step_result_tc_report() {
    local step_name="${1:-}"
    local success_flag="${2:-}"
    local http_code="${4:-}"
    local response_body="${5:-}"
    local res="PASS"
    [[ "$success_flag" != "true" ]] && res="FAIL"
    local note=""
    if [[ "$res" == "FAIL" ]]; then
        if [[ -n "${http_code//[[:space:]]/}" ]]; then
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

# post-script 구간 1건 (AT ID 는 맵에 있어야 함)
# $1 automation_id  $2 PASS|FAIL  $3 note(선택)
# 끄기: TC_REPORT_SKIP_POST_ECHO=1
viola_tc_report_append_post() {
    [[ -n "${TC_REPORT_RAW_TSV:-}" && -f "${TC_REPORT_RAW_TSV}" ]] || return 0
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    local at="${1:-}"
    local res="${2:-PASS}"
    local note="${3:-}"
    # post 검증은 맵상 (SCRIPT) 행만 사용 — 구버전 037=DELETE 오매칭 방지
    if ! viola_tc_lookup_at "$at" "SCRIPT"; then
        echo "⚠️  TC 맵 조회 실패: post automation_id=$at (SCRIPT 행 없음). s1_auto_mat.tsv 확인." >&2
        return 0
    fi

    if [[ "$VIOLA_TC_LOOKUP_TC_NAME" != *"(SCRIPT)"* ]]; then
        echo "⚠️  TC 레지스트리 불일치: post automation_id=$at → ($VIOLA_TC_LOOKUP_TC_ID) $VIOLA_TC_LOOKUP_TC_NAME" >&2
        return 0
    fi

    if [[ "${TC_REPORT_SKIP_POST_ECHO:-0}" != "1" ]]; then
        if [[ -n "${GREEN:-}" && -n "${RED:-}" && -n "${CYAN:-}" && -n "${NC:-}" ]]; then
            local res_disp="${GREEN}PASS${NC}"
            [[ "$res" == "FAIL" ]] && res_disp="${RED}FAIL${NC}"
            echo -e "  ${CYAN}📊 TC (post)${NC}  (${VIOLA_TC_LOOKUP_TC_ID})  [${at}]  ${res_disp}  ${VIOLA_TC_LOOKUP_TC_NAME}"
        else
            echo "  📊 TC (post)  (${VIOLA_TC_LOOKUP_TC_ID})  [${at}]  ${res}  ${VIOLA_TC_LOOKUP_TC_NAME}"
        fi
        if [[ "$res" == "FAIL" && -n "$note" ]]; then
            if [[ -n "${RED:-}" && -n "${NC:-}" ]]; then
                echo -e "      ${RED}→ ${note:0:200}${NC}"
            else
                echo "      → ${note:0:200}"
            fi
        fi
    fi

    tc_report_append_raw post "$VIOLA_TC_LOOKUP_TC_ID" "$at" "$VIOLA_TC_LOOKUP_TC_NAME" "$res" "$(tc_report__sanitize_field "$note")"
}

# Biz 등 다른 호스트에서 post 실행 시 ids.env 의 TSV 경로가 Deploy 절대경로로만 있으면 -f 검사 실패 → post 가 CSV 에 안 쌓임.
# $1: scenario_key — 신규 run 시 <base>/<scenario_key>/<run_id>/ (run_id 는 TC_REPORT_RUN_ID·TIMESTAMP·date)
viola_tc_report_ensure_writable_raw_tsv() {
    local scenario_key="${1:-unknown}"
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    local repo_root="${TC_REPORT_REPO_ROOT:-}"
    if [[ -z "$repo_root" && -n "${PROJECT_ROOT:-}" ]]; then
        repo_root="$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)" || true
    fi
    [[ -z "$repo_root" || ! -d "$repo_root" ]] && return 0

    local base="${TC_REPORT_BASE_DIR:-$repo_root/report/product-result/${TC_REPORT_PRODUCT:-viola}}"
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
            return 0
        fi
    fi

    if [[ -n "${TC_REPORT_RUN_DIR:-}" ]]; then
        mkdir -p "$TC_REPORT_RUN_DIR" 2>/dev/null || true
        if [[ -d "$TC_REPORT_RUN_DIR" ]] && { [[ -w "$TC_REPORT_RUN_DIR" ]] || [[ -w "$(dirname "$TC_REPORT_RUN_DIR")" ]]; }; then
            export TC_REPORT_RUN_DIR
            if declare -F tc_report_apply_default_artifact_paths >/dev/null 2>&1; then
                tc_report_apply_default_artifact_paths || return 1
            else
                local _st
                _st="$(basename "$TC_REPORT_RUN_DIR")"
                export TC_REPORT_RAW_TSV="${TC_REPORT_RAW_TSV:-$TC_REPORT_RUN_DIR/raw_steps_${_st}.tsv}"
                export TC_REPORT_FINAL_CSV="${TC_REPORT_FINAL_CSV:-$TC_REPORT_RUN_DIR/final_result_${_st}.csv}"
                export TC_REPORT_API_CSV="${TC_REPORT_API_CSV:-$TC_REPORT_RUN_DIR/api_result_${_st}.csv}"
                export TC_REPORT_POST_CSV="${TC_REPORT_POST_CSV:-$TC_REPORT_RUN_DIR/post_result_${_st}.csv}"
            fi
            if [[ ! -f "$TC_REPORT_RAW_TSV" ]]; then
                printf '%s\n' "phase	product	tc_id	automation_id	tc_name	environment	result	note" >"$TC_REPORT_RAW_TSV" || return 1
                echo "   ⚠️  TC 리포트: ids.env 의 TSV 경로가 이 서버에 없어 $TC_REPORT_RUN_DIR 에 새 $(basename "$TC_REPORT_RAW_TSV") 를 만들었습니다." >&2
                echo -e "       API(create) 단계가 비어 있습니다. Deploy 의 동일 run 폴더에서 raw TSV 를 복사한 뒤 post 를 다시 실행하면 통합됩니다. \n" >&2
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
    if declare -F tc_report_apply_default_artifact_paths >/dev/null 2>&1; then
        tc_report_apply_default_artifact_paths || return 1
    else
        export TC_REPORT_RAW_TSV="$TC_REPORT_RUN_DIR/raw_steps_${run_id}.tsv"
        export TC_REPORT_FINAL_CSV="$TC_REPORT_RUN_DIR/final_result_${run_id}.csv"
        export TC_REPORT_API_CSV="$TC_REPORT_RUN_DIR/api_result_${run_id}.csv"
        export TC_REPORT_POST_CSV="$TC_REPORT_RUN_DIR/post_result_${run_id}.csv"
    fi

    if [[ ! -f "$TC_REPORT_RAW_TSV" ]]; then
        printf '%s\n' "phase	product	tc_id	automation_id	tc_name	environment	result	note" >"$TC_REPORT_RAW_TSV" || return 1
        echo "   ⚠️  TC 리포트: ids.env 의 TSV 경로가 이 서버에 없어 $TC_REPORT_RUN_DIR 에 새 $(basename "$TC_REPORT_RAW_TSV") 를 만들었습니다." >&2
        echo -e "       API(create) 단계가 비어 있습니다. Deploy 의 동일 run 폴더에서 raw TSV 를 복사한 뒤 post 를 다시 실행하면 통합됩니다. \n" >&2
    fi
    return 0
}
