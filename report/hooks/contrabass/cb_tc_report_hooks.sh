#!/bin/bash
# Contrabass try_step ↔ tc_report.sh
# CSV: report/runs/contrabass/<시나리오키>/<run_id>/ · 끄기: TC_REPORT_DISABLE=1

[[ "${CB_TC_REPORT_HOOKS_LOADED:-}" == "true" ]] && return 0
CB_TC_REPORT_HOOKS_LOADED=true

_CB_HOOKS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${_CB_HOOKS_DIR}/../tc_report_hooks_common.sh"

# 레지스트리 lookup 폴백 (TC_REPORT_REPO_ROOT 미설정 시)
cb_tc_report_repo_root() {
    (cd "${_CB_HOOKS_DIR}/../../.." && pwd)
}

tc_report_hooks_source_lib contrabass "$_CB_HOOKS_DIR" cb_tc_registry_lookup.sh || true

_cb_tc_report_in_batch() {
    [[ "${CB_BATCH_CREATE_RESOURCES:-}" == "1" || "${CB_BATCH_DELETE_RESOURCES:-}" == "1" ]]
}

# $1=시나리오 키 (예: nova, barbican-delete)
cb_tc_report_begin() {
    local scenario_key="${1:-preconditions}" _saved_skip _rc
    unset CB_TC_REPORT_ACTIVE CB_TC_REPORT_SAVED_DIR
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    tc_report_hooks_source_lib contrabass "$_CB_HOOKS_DIR" cb_tc_registry_lookup.sh || {
        tc_report_hooks_warn_load_failed
        return 0
    }

    _saved_skip="${TC_REPORT_SKIP_ENV_PROMPT:-0}"
    if [[ "${CB_TC_REPORT_BATCH_ENV_DONE:-}" == "1" ]] && _cb_tc_report_in_batch; then
        export TC_REPORT_SKIP_ENV_PROMPT=1
    fi
    tc_report_hooks_prompt_environment
    _rc=$?
    export TC_REPORT_SKIP_ENV_PROMPT="$_saved_skip"
    [[ $_rc -eq 0 ]] || return $_rc

    if ! tc_report_init "$scenario_key"; then
        tc_report_hooks_warn_init_continue
        return 0
    fi
    _cb_tc_report_in_batch && export CB_TC_REPORT_BATCH_ENV_DONE=1
    export CB_TC_REPORT_ACTIVE=1
}

# 저장 문구는 요약 블록의 cb_tc_report_print_saved 에서 출력
cb_tc_report_finish() {
    [[ "${CB_TC_REPORT_ACTIVE:-0}" != "1" ]] && return 0
    unset CB_TC_REPORT_SAVED_DIR
    declare -F tc_report_write_final >/dev/null 2>&1 || {
        unset CB_TC_REPORT_ACTIVE
        return 0
    }
    if tc_report_write_final; then
        export CB_TC_REPORT_SAVED_DIR="${TC_REPORT_RUN_DIR:-}"
    else
        tc_report_hooks_warn_csv_failed
    fi
    unset CB_TC_REPORT_ACTIVE
}

cb_tc_report_print_saved() {
    local dir="${CB_TC_REPORT_SAVED_DIR:-}"
    unset CB_TC_REPORT_SAVED_DIR
    [[ -n "$dir" ]] || return 0
    dir="${dir%/}"
    echo "📄 TC 리포트 저장 완료"
    echo "   ${dir%/*}/"
    echo "   ${dir##*/}"
}

cb_try_step_tc_report_hook() {
    tc_report_hooks_try_step CB_TC_REPORT_ACTIVE "$@"
}
