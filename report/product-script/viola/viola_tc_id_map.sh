#!/bin/bash
# =============================================================================
# Viola — automation_id(AT-VLA-Sxx-xxx) → tc_id, tc_name
# 데이터 원본: report/tc_registry/viola/s*_auto_mat.tsv (시나리오별, 탭 구분 3열)
# 디렉터리 덮어쓰기: export VIOLA_TC_REGISTRY_DIR=/path/to/viola
# 단일 파일만 쓰기: export VIOLA_TC_MAP_TSV=/path/to/file.tsv
#   (구명) VIOLA_S1_MAP_TSV — 레거시 호환 (단일 파일)
# 출력: VIOLA_TC_LOOKUP_TC_ID, VIOLA_TC_LOOKUP_TC_NAME (성공 시 return 0)
# =============================================================================

viola_tc_lookup_at() {
    VIOLA_TC_LOOKUP_TC_ID=""
    VIOLA_TC_LOOKUP_TC_NAME=""
    local at="${1:-}"
    [[ -n "$at" ]] || return 1

    local _dir _tc_dir _repo map line
    _dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ -n "${VIOLA_TC_REGISTRY_DIR:-}" ]]; then
        _tc_dir="${VIOLA_TC_REGISTRY_DIR}"
    elif [[ -n "${LIB_ROOT:-}" && -d "$(dirname "$LIB_ROOT")/report/tc_registry/viola" ]]; then
        _tc_dir="$(dirname "$LIB_ROOT")/report/tc_registry/viola"
    elif [[ -n "${PROJECT_ROOT:-}" ]]; then
        _repo="$(cd "${PROJECT_ROOT}/../.." && pwd)" || return 1
        _tc_dir="$_repo/report/tc_registry/viola"
    else
        _repo="$(cd "$_dir/../../.." && pwd)" || return 1
        _tc_dir="$_repo/report/tc_registry/viola"
    fi

    local -a _maps=()
    if [[ -n "${VIOLA_TC_MAP_TSV:-}" ]]; then
        _maps=("$VIOLA_TC_MAP_TSV")
    elif [[ -n "${VIOLA_S1_MAP_TSV:-}" ]]; then
        _maps=("$VIOLA_S1_MAP_TSV")
    else
        local _c
        shopt -s nullglob
        for _c in "$_tc_dir"/s*_auto_mat.tsv; do
            _maps+=("$_c")
        done
        shopt -u nullglob
        if [[ ${#_maps[@]} -eq 0 ]]; then
            return 1
        fi
        # s1, s2, … s10 순으로 (버전 정렬)
        if command -v sort >/dev/null 2>&1; then
            readarray -t _maps < <(printf '%s\n' "${_maps[@]}" | LC_ALL=C sort -V)
        fi
    fi

    line=""
    for map in "${_maps[@]}"; do
        [[ -f "$map" ]] || continue
        line=$(awk -F'\t' -v q="$at" '
            {
                sub(/\r$/, "")
            }
            NR == 1 {
                sub(/^\357\273\277/, "")
                next
            }
            $1 == q {
                print $2 "\t" $3
                exit
            }
        ' "$map")
        [[ -n "$line" ]] && break
    done
    [[ -n "$line" ]] || return 1

    VIOLA_TC_LOOKUP_TC_ID="${line%%$'\t'*}"
    VIOLA_TC_LOOKUP_TC_NAME="${line#*$'\t'}"
    [[ -n "$VIOLA_TC_LOOKUP_TC_ID" ]] || return 1
    return 0
}
