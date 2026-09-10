#!/bin/bash
# TC 리포트 수행 망 — 고정 선택지 + 정규화 (Viola / Contrabass / Ceph / Report Merge 공통)
# 사람마다 다른 표기(내부, 내부 망, 외부, dmz …)가 merge 파일명을 쪼개지 않도록 여기서만 이름을 정한다.

# 선택지 순서 = 프롬프트 번호. merge 파일명: {제품}_통합테스트결과_{이이름}.csv
# (예: VIOLA_통합테스트결과_내부망.csv)
tc_report_environment_canonical_list() {
    printf '%s\n' "내부망" "외부망" "DMZ" "개발망" "운영망" "DR"
}

# 직접 입력 망 이름 — merge CSV/XLSX 파일명에 쓸 수 있는지 (0=안전, 1=불가)
# 금지: / \ : * ? " < > | · 제어문자 · . / .. · 길이 64 초과
tc_report_environment_is_filename_safe() {
    local env="${1:-}"
    env="${env#"${env%%[![:space:]]*}"}"
    env="${env%"${env##*[![:space:]]}"}"
    [[ -n "$env" ]] || return 1
    [[ "$env" == "." || "$env" == ".." ]] && return 1
    ((${#env} > 64)) && return 1
    if printf '%s' "$env" | LC_ALL=C grep -q '[[:cntrl:]]'; then
        return 1
    fi
    if printf '%s' "$env" | LC_ALL=C grep -q '[/\\:*?"<>|]'; then
        return 1
    fi
    return 0
}

tc_report_normalize_environment() {
    local env="${1:-}"
    env="${env//$'\xEF\xBB\xBF'/}"
    # U+FFFD — printf %q/$'\octal' 깨짐·잘못된 디코딩 잔여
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
    # ASCII만 소문자화 — [:upper:]/[:lower:] 는 UTF-8 한글 바이트를 깨뜨릴 수 있음
    lower="$(printf '%s' "$env" | tr 'A-Z' 'a-z')"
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

# $1 값을 정규화해 TC_REPORT_ENVIRONMENT 로 export. 공백만이면 실패(기본 망으로 바꾸지 않음).
tc_report_apply_environment() {
    local env="${1:-}"
    env="${env#"${env%%[![:space:]]*}"}"
    env="${env%"${env##*[![:space:]]}"}"
    if [[ -z "${env//[[:space:]]/}" ]]; then
        return 1
    fi
    env="$(tc_report_normalize_environment "$env")"
    env="${env#"${env%%[![:space:]]*}"}"
    env="${env%"${env##*[![:space:]]}"}"
    if [[ -z "${env//[[:space:]]/}" ]]; then
        return 1
    fi
    if ! tc_report_environment_is_filename_safe "$env"; then
        return 1
    fi
    export TC_REPORT_ENVIRONMENT="$env"
    return 0
}
