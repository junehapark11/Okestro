#!/bin/bash
# Ceph (SDS+) try_step ↔ tc_report.sh
# CSV: report/runs/ceph/<시나리오키>/<run_id>/ · 끄기: TC_REPORT_DISABLE=1

[[ "${CEPH_TC_REPORT_HOOKS_LOADED:-}" == "true" ]] && return 0
CEPH_TC_REPORT_HOOKS_LOADED=true

_CEPH_HOOKS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${_CEPH_HOOKS_DIR}/../tc_report_hooks_common.sh"

# 레지스트리 lookup 폴백 (TC_REPORT_REPO_ROOT 미설정 시)
ceph_tc_report_repo_root() {
    (cd "${_CEPH_HOOKS_DIR}/../../.." && pwd)
}

tc_report_hooks_source_lib ceph "$_CEPH_HOOKS_DIR" ceph_tc_registry_lookup.sh || true

# $1=시나리오 키 (예: management, cluster-delete). 영역 TSV 고정: CEPH_TC_REGISTRY_TSV
ceph_tc_report_begin() {
    local scenario_key="${1:-management}"
    unset CEPH_TC_REPORT_ACTIVE
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    tc_report_hooks_source_lib ceph "$_CEPH_HOOKS_DIR" ceph_tc_registry_lookup.sh || {
        tc_report_hooks_warn_load_failed
        return 0
    }
    tc_report_hooks_prompt_environment || return $?
    if ! tc_report_init "$scenario_key"; then
        tc_report_hooks_warn_init_continue
        return 0
    fi
    export CEPH_TC_REPORT_ACTIVE=1
}

ceph_tc_report_finish() {
    [[ "${CEPH_TC_REPORT_ACTIVE:-0}" != "1" ]] && return 0
    declare -F tc_report_write_final >/dev/null 2>&1 || {
        unset CEPH_TC_REPORT_ACTIVE
        return 0
    }
    if tc_report_write_final; then
        echo ""
        echo "📊 TC 리포트: ${TC_REPORT_RUN_DIR:-}"
    else
        tc_report_hooks_warn_csv_failed
    fi
    unset CEPH_TC_REPORT_ACTIVE
}

cb_try_step_tc_report_hook() {
    tc_report_hooks_try_step CEPH_TC_REPORT_ACTIVE "$@"
}
