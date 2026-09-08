#!/bin/bash
# report/python/ensure_vendor.sh — offline openpyxl (wheels/*.whl → lib/)
# pip / sudo 불필요. PYTHONPATH=report/python/lib 로 import.

_RP_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_RP_WHEELS_DIR="${REPORT_PYTHON_WHEELS_DIR:-${_RP_SCRIPT_DIR}/wheels}"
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
    local py
    py="$(report_python__find_python)" || return 1
    # shellcheck disable=SC2086
    $py "$@"
}

report_python__vendor_import_ok() {
    [[ -d "${_RP_LIB_DIR}/openpyxl" && -f "${_RP_LIB_DIR}/openpyxl/__init__.py" ]] || return 1
    [[ -d "${_RP_LIB_DIR}/et_xmlfile" && -f "${_RP_LIB_DIR}/et_xmlfile/__init__.py" ]] || return 1
    report_python__run -c "import sys; sys.path.insert(0, '${_RP_LIB_DIR}'); import openpyxl, et_xmlfile; print(openpyxl.__version__)" >/dev/null 2>&1
}

report_python__extract_wheels() {
    local whl count=0
    if [[ ! -d "$_RP_WHEELS_DIR" ]]; then
        echo "❌ wheels 디렉터리 없음: ${_RP_WHEELS_DIR}" >&2
        return 1
    fi
    shopt -s nullglob
    local wheels=( "${_RP_WHEELS_DIR}"/*.whl )
    shopt -u nullglob
    if (( ${#wheels[@]} == 0 )); then
        echo "❌ 압축 해제할 .whl 파일이 없습니다: ${_RP_WHEELS_DIR}" >&2
        return 1
    fi
    mkdir -p "$_RP_LIB_DIR" || return 1
    for whl in "${wheels[@]}"; do
        if ! report_python__run -c "import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$whl" "$_RP_LIB_DIR"; then
            echo "❌ whl 압축 해제 실패: ${whl}" >&2
            return 1
        fi
        ((count++)) || true
    done
    echo "📦 Python lib 압축 해제 (${count}개 whl → ${_RP_LIB_DIR})"
    return 0
}

# 이미 lib/ 에서 import 가능하면 통과, 아니면 wheels/*.whl 압축 해제 후 재검사
report_python_ensure_vendor() {
    local py ver

    py="$(report_python__find_python)" || {
        echo "❌ python3 를 찾을 수 없습니다. (결과서 xlsx 반영에 필요)" >&2
        return 1
    }

    if report_python__vendor_import_ok; then
        ver="$(report_python__run -c "import sys; sys.path.insert(0, '${_RP_LIB_DIR}'); import openpyxl; print(openpyxl.__version__)")"
        echo "✔️  Python lib 준비됨 (openpyxl ${ver})"
        export REPORT_PYTHON_VENDOR_LIB="$_RP_LIB_DIR"
        return 0
    fi

    echo "📦 Python lib 준비 중 (openpyxl / et_xmlfile)..."
    if ! report_python__extract_wheels; then
        return 1
    fi

    if ! report_python__vendor_import_ok; then
        echo "❌ lib 압축 해제 후에도 openpyxl import 실패" >&2
        echo "   lib: ${_RP_LIB_DIR}" >&2
        return 1
    fi

    ver="$(report_python__run -c "import sys; sys.path.insert(0, '${_RP_LIB_DIR}'); import openpyxl; print(openpyxl.__version__)")"
    echo "✔️  Python lib 준비됨 (openpyxl ${ver})"
    export REPORT_PYTHON_VENDOR_LIB="$_RP_LIB_DIR"
    return 0
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    report_python_ensure_vendor
    exit $?
fi
