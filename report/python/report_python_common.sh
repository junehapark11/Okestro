#!/bin/bash
# report/python/report_python_common.sh — python 실행 · PYTHONPATH 공통

if [[ "${REPORT_PYTHON_COMMON_LOADED:-}" == "true" ]]; then
    return 0 2>/dev/null || exit 0
fi
export REPORT_PYTHON_COMMON_LOADED="true"

_RP_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_RP_LIB_DIR="${REPORT_PYTHON_VENDOR_LIB:-${_RP_SCRIPT_DIR}/lib}"

report_python__find_python() {
    if [[ -n "${REPORT_PYTHON_BIN:-}" ]] && command -v "$REPORT_PYTHON_BIN" >/dev/null 2>&1; then
        printf '%s' "$REPORT_PYTHON_BIN"
        return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        printf '%s' python3
        return 0
    fi
    if command -v py >/dev/null 2>&1; then
        printf '%s' "py -3"
        return 0
    fi
    return 1
}

report_python__run() {
    local py vendor_lib
    py="$(report_python__find_python)" || return 1
    vendor_lib="${REPORT_PYTHON_VENDOR_LIB:-${_RP_SCRIPT_DIR}/lib}"
    PYTHONPATH="${vendor_lib}${PYTHONPATH:+:${PYTHONPATH}}"
    export PYTHONPATH
    # shellcheck disable=SC2086
    $py "$@"
}
