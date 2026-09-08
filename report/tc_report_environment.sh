#!/bin/bash
# TC 리포트 수행 망 — 고정 선택지 + 정규화 (Viola / Contrabass / Ceph / Report Merge 공통)
# 사람마다 다른 표기(내부, 내부 망, 외부, dmz …)가 merge 파일명을 쪼개지 않도록 여기서만 이름을 정한다.

# 선택지 순서 = 프롬프트 번호. 파일명: {product}_result_{이이름}.csv
tc_report_environment_canonical_list() {
    printf '%s\n' "내부망" "외부망" "개발망" "운영망" "DR" "DMZ"
}

tc_report_normalize_environment() {
    local env="${1:-}"
    env="${env//$'\xEF\xBB\xBF'/}"
    env="${env//$'\xEF\xBF\xBD'/}"
    env="${env//$'\r'/}"
    env="$(printf '%s' "$env" | tr '\t\n' '  ')"
    env="${env#"${env%%[![:space:]]*}"}"
    env="${env%"${env##*[![:space:]]}"}"
    if [[ -z "${env//[[:space:]]/}" ]]; then
        printf '%s' "내부망"
        return 0
    fi

    local lower
    lower="$(printf '%s' "$env" | tr '[:upper:]' '[:lower:]')"
    case "$lower" in
        *내부*) printf '%s' "내부망" ;;
        *외부*) printf '%s' "외부망" ;;
        *개발*) printf '%s' "개발망" ;;
        *운영*) printf '%s' "운영망" ;;
        dr|dr망|*재해복구*) printf '%s' "DR" ;;
        dmz|dmz망) printf '%s' "DMZ" ;;
        *) printf '%s' "$env" ;;
    esac
}

# $1 값을 정규화해 TC_REPORT_ENVIRONMENT 로 export
tc_report_apply_environment() {
    export TC_REPORT_ENVIRONMENT="$(tc_report_normalize_environment "${1:-${TC_REPORT_ENVIRONMENT_DEFAULT:-내부망}}")"
}
