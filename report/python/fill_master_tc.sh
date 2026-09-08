#!/bin/bash
# report/python/fill_master_tc.sh — merge CSV → master_tc xlsx 결과/비고 반영
# Usage: fill_master_tc.sh --product viola --csv path.csv --xlsx path.xlsx

_RP_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=report_python_common.sh
source "${_RP_SCRIPT_DIR}/report_python_common.sh"
# shellcheck source=ensure_vendor.sh
source "${_RP_SCRIPT_DIR}/ensure_vendor.sh"

fill_master_tc__usage() {
    echo "Usage: fill_master_tc.sh --product {contrabass|viola|ceph} --csv FILE --xlsx FILE" >&2
}

fill_master_tc_main() {
    local product="" csv="" xlsx=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --product)
                product="${2:-}"
                shift 2
                ;;
            --csv)
                csv="${2:-}"
                shift 2
                ;;
            --xlsx)
                xlsx="${2:-}"
                shift 2
                ;;
            -h|--help)
                fill_master_tc__usage
                return 0
                ;;
            *)
                echo "❌ 알 수 없는 인자: $1" >&2
                fill_master_tc__usage
                return 1
                ;;
        esac
    done

    [[ -n "$product" && -n "$csv" && -n "$xlsx" ]] || {
        fill_master_tc__usage
        return 1
    }

    case "$product" in
        contrabass|viola|ceph) ;;
        *)
            echo "❌ 지원하지 않는 product: ${product}" >&2
            return 1
            ;;
    esac

    [[ -f "$csv" ]] || {
        echo "❌ CSV 없음: ${csv}" >&2
        return 1
    }
    [[ -f "$xlsx" ]] || {
        echo "❌ XLSX 없음: ${xlsx}" >&2
        return 1
    }

    report_python_ensure_vendor || return 1

    local py_script="${_RP_SCRIPT_DIR}/fill_master_tc.py"
    [[ -f "$py_script" ]] || {
        echo "❌ fill_master_tc.py 없음: ${py_script}" >&2
        return 1
    }

    report_python__run "$py_script" --product "$product" --csv "$csv" --xlsx "$xlsx"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    fill_master_tc_main "$@"
    exit $?
fi
