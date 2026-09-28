#!/bin/bash
# CONTRABASS / Ceph TC 리포트 훅 공통 (경고 문구 · 망 선택 · try_step 기록)
# 제품별 begin/finish · ACTIVE 플래그 · 레지스트리 조회는 각 훅 파일에서 처리.

[[ "${_TC_REPORT_HOOKS_COMMON_LOADED:-}" == "true" ]] && return 0
_TC_REPORT_HOOKS_COMMON_LOADED=true

tc_report_hooks_warn_load_failed() {
    echo "⚠️  TC 리포트: report/tc_report.sh 로드 실패 — 건너뜁니다." >&2
}

tc_report_hooks_warn_init_continue() {
    echo "⚠️ TC 리포트 초기화 실패 — 결과 기록 없이 테스트를 계속합니다." >&2
}

tc_report_hooks_warn_csv_failed() {
    echo "⚠️ TC 리포트 생성 실패 — 테스트 결과 CSV를 생성하지 못했습니다." >&2
    [[ -n "${TC_REPORT_RUN_DIR:-}" ]] && echo "   경로: ${TC_REPORT_RUN_DIR}" >&2
}

# $1=product  $2=hooks 디렉터리  $3=레지스트리 lookup 파일명
tc_report_hooks_source_lib() {
    local product="$1" hooks_dir="$2" lookup="$3"
    local root tc_sh
    root="$(cd "${hooks_dir}/../../.." && pwd)" || return 1
    tc_sh="${root}/report/tc_report.sh"
    [[ -f "$tc_sh" ]] || return 1
    export TC_REPORT_REPO_ROOT="${TC_REPORT_REPO_ROOT:-$root}"
    if [[ -z "${TC_REPORT_RESULTS_ROOT:-}" && -d "${TC_REPORT_REPO_ROOT}/../report/runs" ]]; then
        export TC_REPORT_RESULTS_ROOT="$(cd "${TC_REPORT_REPO_ROOT}/../report" && pwd)"
    fi
    export TC_REPORT_PRODUCT="$product"
    # shellcheck source=/dev/null
    source "$tc_sh" || return 1
    # shellcheck source=/dev/null
    source "${hooks_dir}/${lookup}" || return 1
}

# 망 선택. q(취소, rc=2) 이면 스텝 로그 stdout 복구. SKIP_ENV_PROMPT 는 호출측에서 관리.
tc_report_hooks_prompt_environment() {
    export TC_REPORT_ENVIRONMENT_DEFAULT="${TC_REPORT_ENVIRONMENT_DEFAULT:-내부망}"
    tc_report_prompt_environment || {
        local _rc=$?
        if [[ $_rc -eq 2 ]] && declare -F cb_step_log_restore_stdout >/dev/null 2>&1; then
            cb_step_log_restore_stdout
        fi
        return $_rc
    }
}

# $1=ACTIVE 변수명 (CB_TC_REPORT_ACTIVE | CEPH_TC_REPORT_ACTIVE)
tc_report_hooks_try_step() {
    local active_var="$1"
    shift
    [[ "${!active_var:-0}" != "1" ]] && return 0
    [[ -n "${TC_REPORT_RAW_TSV:-}" && -f "${TC_REPORT_RAW_TSV}" ]] || return 0

    local tc_id="${1:--}"
    local step_title="${2:-}"
    local st="${3:-1}"
    local note="${4:-}"
    local res="FAIL"
    [[ "$st" == "0" ]] && res="PASS"
    if [[ "$res" == "FAIL" && -n "$note" && ${#note} -gt 500 ]]; then
        note="${note:0:497}..."
    fi

    cb_tc_lookup_step "$tc_id" "$step_title" || return 0
    tc_report_append_raw api "$CB_TC_LOOKUP_TC_ID" "$CB_TC_LOOKUP_AT" "$CB_TC_LOOKUP_TC_NAME" "$res" "$note"
}
