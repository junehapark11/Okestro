#!/bin/bash
# =============================================================================
# Viola 전 시나리오 — tc_report 연동 (API: record_step_result / Post: 구간별 호출)
# 선행: scenario_common.sh 가 lib/report/tc_report.sh · viola_tc_id_map.sh 를 로드한 뒤 source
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
        note="HTTP ${http_code:-} ${response_body:-}"
        note="${note:0:500}"
    fi

    local _csv=0
    [[ -n "${TC_REPORT_RAW_TSV:-}" && -f "${TC_REPORT_RAW_TSV:-}" ]] && _csv=1
    local _console=0
    [[ "${TC_REPORT_CONSOLE_ONLY:-0}" == "1" ]] && _console=1
    [[ "$_csv" -eq 0 && "$_console" -eq 0 ]] && return 0

    local at
    # step_name 안의 모든 AT-VLA-Sxx-xxx 또는 AT-VLA-ABN-xxx (중복 제거)
    while read -r at; do
        [[ -z "$at" ]] && continue
        viola_tc_lookup_at "$at" || continue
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
    viola_tc_lookup_at "$at" || return 0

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
# $1: scenario_key — run 폴더 leaf 재사용. post 스크립트는 scenario_N_post 로 호출 → viola_scenario_N_post_<timestamp>_...
viola_tc_report_ensure_writable_raw_tsv() {
    local scenario_key="${1:-unknown}"
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    local repo_root="${TC_REPORT_REPO_ROOT:-}"
    if [[ -z "$repo_root" && -n "${PROJECT_ROOT:-}" ]]; then
        repo_root="$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)" || true
    fi
    [[ -z "$repo_root" || ! -d "$repo_root" ]] && return 0

    local base="${TC_REPORT_BASE_DIR:-$repo_root/logs/viola/reports}"
    local tsv="${TC_REPORT_RAW_TSV:-}"
    if [[ -n "$tsv" && -f "$tsv" ]]; then
        if [[ -w "$tsv" ]] || [[ -w "$(dirname "$tsv")" ]]; then
            export TC_REPORT_RUN_DIR="${TC_REPORT_RUN_DIR:-$(dirname "$tsv")}"
            export TC_REPORT_FINAL_CSV="${TC_REPORT_FINAL_CSV:-$TC_REPORT_RUN_DIR/final_by_tc.csv}"
            export TC_REPORT_API_CSV="${TC_REPORT_API_CSV:-$TC_REPORT_RUN_DIR/api_result.csv}"
            export TC_REPORT_POST_CSV="${TC_REPORT_POST_CSV:-$TC_REPORT_RUN_DIR/post_result.csv}"
            return 0
        fi
    fi

    local leaf=""
    if [[ -n "${TC_REPORT_RUN_DIR:-}" ]]; then
        leaf="$(basename "$TC_REPORT_RUN_DIR")"
    elif [[ -n "$tsv" ]]; then
        leaf="$(basename "$(dirname "$tsv")")"
    fi
    if [[ -z "$leaf" || "$leaf" == "." ]]; then
        leaf="${TC_REPORT_PRODUCT:-viola}_${scenario_key}_$(date '+%Y%m%d_%H%M%S')_${BASHPID:-$$}_$RANDOM"
    fi

    export TC_REPORT_RUN_DIR="$base/$leaf"
    mkdir -p "$TC_REPORT_RUN_DIR" || return 1
    export TC_REPORT_RAW_TSV="$TC_REPORT_RUN_DIR/raw_steps.tsv"
    export TC_REPORT_FINAL_CSV="$TC_REPORT_RUN_DIR/final_by_tc.csv"
    export TC_REPORT_API_CSV="$TC_REPORT_RUN_DIR/api_result.csv"
    export TC_REPORT_POST_CSV="$TC_REPORT_RUN_DIR/post_result.csv"

    if [[ ! -f "$TC_REPORT_RAW_TSV" ]]; then
        printf '%s\n' "phase	product	tc_id	automation_id	tc_name	environment	result	note" >"$TC_REPORT_RAW_TSV" || return 1
        echo "   ⚠️  TC 리포트: ids.env 의 TSV 경로가 이 서버에 없어 $TC_REPORT_RUN_DIR 에 새 raw_steps.tsv 를 만들었습니다." >&2
        echo -e "       API(create) 단계가 비어 있습니다. Deploy 의 동일 run 폴더에서 raw_steps.tsv 를 복사한 뒤 post 를 다시 실행하면 통합됩니다. \n" >&2
    fi
    return 0
}
