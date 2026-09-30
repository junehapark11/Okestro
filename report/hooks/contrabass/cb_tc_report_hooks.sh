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

# 생성 레지스트리 파일명. 삭제 배치(INT-CON-057 공유)에는 쓰지 않는다.
_cb_tc_report_create_tsv() {
    case "${1:-}" in
        preconditions) printf '%s' "precon_auto_mat.tsv" ;;
        nova) printf '%s' "nova_auto_mat.tsv" ;;
        cinder) printf '%s' "cinder_auto_mat.tsv" ;;
        keystone) printf '%s' "keystone_auto_mat.tsv" ;;
        swift) printf '%s' "swift_auto_mat.tsv" ;;
        octavia) printf '%s' "octavia_auto_mat.tsv" ;;
        barbican) printf '%s' "barbican_auto_mat.tsv" ;;
        *) return 1 ;;
    esac
}

# 레지스트리 한 줄의 tc_id 칸에서 INT-CON-* 를 꺼낸다. 이름 칸의 · 는 건드리지 않는다.
_cb_tc_report_split_tc_ids() {
    local tid="${1:-}" part
    local -n _out="$2"
    _out=()
    [[ -n "$tid" ]] || return 0
    if [[ "$tid" == *" · "* ]]; then
        local IFS='·'
        local -a raw=()
        read -ra raw <<<"$tid"
        for part in "${raw[@]}"; do
            part="${part#"${part%%[![:space:]]*}"}"
            part="${part%"${part##*[![:space:]]}"}"
            [[ "$part" =~ ^INT-CON-[0-9]+$ ]] || return 1
            _out+=("$part")
        done
        return 0
    fi
    [[ "$tid" =~ ^INT-CON-[0-9]+$ ]] || return 1
    _out=("$tid")
}

# $1=tsv $2=연상배열 nameref. 파일 안의 INT-CON id 를 표시한다.
_cb_tc_report_mark_registry_ids() {
    local file="$1"
    local -n _seen="$2"
    local line at tid tname
    local -a ids=()
    local id
    [[ -f "$file" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line//$'\r'/}"
        [[ -z "${line//[[:space:]]/}" ]] && continue
        [[ "$line" == automation_id* ]] && continue
        at="" tid="" tname=""
        if [[ "$line" == *$'\t'* ]]; then
            IFS=$'\t' read -r at tid tname <<<"$line"
        elif [[ "$line" =~ ^([^[:space:]]+)[[:space:]]+([^[:space:]]+)[[:space:]]+(.*)$ ]]; then
            tid="${BASH_REMATCH[2]}"
        else
            continue
        fi
        _cb_tc_report_split_tc_ids "$tid" ids || continue
        for id in "${ids[@]}"; do
            _seen["$id"]=1
        done
    done <"$file"
}

# $1=tsv $2=이미 기록된 id $3=이번에 쓸 id→이름 $4=순서 배열
_cb_tc_report_collect_new_ids() {
    local file="$1"
    local -n _seen="$2"
    local -n _names="$3"
    local -n _order="$4"
    local line at tid tname
    local -a ids=()
    local id
    [[ -f "$file" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line//$'\r'/}"
        [[ -z "${line//[[:space:]]/}" ]] && continue
        [[ "$line" == automation_id* ]] && continue
        at="" tid="" tname=""
        if [[ "$line" == *$'\t'* ]]; then
            IFS=$'\t' read -r at tid tname <<<"$line"
        elif [[ "$line" =~ ^([^[:space:]]+)[[:space:]]+([^[:space:]]+)[[:space:]]+(.*)$ ]]; then
            tid="${BASH_REMATCH[2]}"
            tname="${BASH_REMATCH[3]}"
        else
            continue
        fi
        tname="${tname#"${tname%%[![:space:]]*}"}"
        tname="${tname%"${tname##*[![:space:]]}"}"
        _cb_tc_report_split_tc_ids "$tid" ids || continue
        for id in "${ids[@]}"; do
            [[ -n "${_seen[$id]+x}" ]] && continue
            [[ -n "${_names[$id]+x}" ]] && continue
            _names["$id"]="$tname"
            _order+=("$id")
        done
    done <"$file"
}

# 필수 값이 없어 시작하지 못한 현재 서비스의 고유 TC 를 SKIP 으로 남긴다.
# 집계가 SKIP 을 BLOCK 으로 바꾼다. cb_tc_report_begin 으로 세션이 열린 뒤에만 호출할 것.
# $1=서비스 키(nova 등) $2=Note
cb_tc_report_block_missing_preconditions() {
    local svc="${1:-}" note="${2:-}"
    [[ -n "$svc" && -n "$note" ]] || return 0
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    [[ "${CB_TC_REPORT_ACTIVE:-0}" == "1" ]] || return 0
    declare -F tc_report_append_raw >/dev/null 2>&1 || return 0

    local regdir tsv file
    regdir="$(_cb_tc_registry_dir)" || return 0
    tsv="$(_cb_tc_report_create_tsv "$svc")" || return 0
    file="${regdir}/${tsv}"

    declare -A seen=() block_name=()
    local -a block_ids=()
    _cb_tc_report_collect_new_ids "$file" seen block_name block_ids
    local n=${#block_ids[@]}
    ((n > 0)) || return 0

    local id tname
    for id in "${block_ids[@]}"; do
        tname="${block_name[$id]}"
        tc_report_append_raw api "$id" "" "$tname" SKIP "$note" || true
    done

    if [[ "${CB_BATCH_CREATE_RESOURCES:-}" == "1" ]] && declare -F cb_batch_result_note_not_run >/dev/null 2>&1; then
        cb_batch_result_note_not_run "$svc" "$n"
    fi
}

# 생성 배치에서 시작하지 못한 서비스의 고유 TC 를 SKIP 으로 남긴다.
# 집계가 SKIP 을 BLOCK 으로 바꾼다. 이미 수행한 서비스 레지스트리에 있는 ID 는 제외한다.
# 호출: cb_tc_report_block_unstarted <실패서비스> <수행한키...> -- <미수행키...>
# 배치 플래그가 켜져 있고 망 선택이 끝난 뒤에만 호출할 것.
cb_tc_report_block_unstarted() {
    local failed="${1:-}"
    shift || true
    [[ -n "$failed" ]] || return 0
    [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
    [[ "${CB_TC_REPORT_BATCH_ENV_DONE:-}" == "1" ]] || return 0
    [[ "${CB_BATCH_CREATE_RESOURCES:-}" == "1" ]] || return 0

    local -a started=() unrun=()
    local arg phase="started"
    for arg in "$@"; do
        if [[ "$arg" == "--" ]]; then
            phase="unrun"
            continue
        fi
        [[ -n "$arg" ]] || continue
        if [[ "$phase" == "started" ]]; then
            started+=("$arg")
        else
            unrun+=("$arg")
        fi
    done
    ((${#unrun[@]} > 0)) || return 0

    local regdir file
    regdir="$(_cb_tc_registry_dir)" || return 0
    declare -A seen=()
    local key tsv
    for key in "${started[@]}"; do
        tsv="$(_cb_tc_report_create_tsv "$key")" || continue
        file="${regdir}/${tsv}"
        _cb_tc_report_mark_registry_ids "$file" seen
    done

    local svc note n id tname
    declare -A block_name=()
    local -a block_ids=()
    for svc in "${unrun[@]}"; do
        tsv="$(_cb_tc_report_create_tsv "$svc")" || continue
        file="${regdir}/${tsv}"
        unset block_name
        declare -A block_name=()
        block_ids=()
        _cb_tc_report_collect_new_ids "$file" seen block_name block_ids
        n=${#block_ids[@]}
        ((n > 0)) || continue
        note="선행 서비스 ${failed} 실패로 ${svc} 미수행"
        cb_tc_report_begin "$svc" || return $?
        [[ "${CB_TC_REPORT_ACTIVE:-0}" == "1" ]] || continue
        for id in "${block_ids[@]}"; do
            tname="${block_name[$id]}"
            tc_report_append_raw api "$id" "" "$tname" SKIP "$note" || true
            seen["$id"]=1
        done
        cb_tc_report_finish
        echo ""
        echo "⚠️ ${svc}: 선행 서비스 ${failed} 실패로 TC ${n}건을 수행하지 않았습니다."
        if [[ -n "${CB_TC_REPORT_SAVED_DIR:-}" ]]; then
            echo ""
            cb_tc_report_print_saved
        fi
        echo ""
        if declare -F cb_batch_result_note_not_run >/dev/null 2>&1; then
            cb_batch_result_note_not_run "$svc" "$n"
        fi
    done
}
