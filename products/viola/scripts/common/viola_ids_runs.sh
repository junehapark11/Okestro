#!/bin/bash
# 시나리오 ID 파일 run 블록 (append · 최신 블록 갱신 · prefix 단위 삭제)

# -----------------------------------------------------------------------------
# awk 엔진
# actions: list_prefixes | extract_prefix | extract_latest | extract_run_ts |
#          latest_has_key | rewrite_latest | remove_latest | remove_prefix |
#          cleanup_empty | all_var_names
# -----------------------------------------------------------------------------
_viola_ids_run_awk() {
    local f="${1:?ids file}" action="${2:?action}"
    local arg="${3:-}"
    awk -v action="$action" -v arg="$arg" '
    function is_sep(l) { return (l ~ /^#[[:space:]]+-{20,}[[:space:]]*$/) }
    function parse_export(l,   t) {
        ev = evv = ""
        t = l
        if (t ~ /^export[[:space:]]+[A-Za-z_][A-Za-z0-9_]*=/) {
            sub(/^export[[:space:]]+/, "", t)
            ev = t
            sub(/=.*/, "", ev)
            evv = t
            sub(/^[^=]*=/, "", evv)
            gsub(/^"/, "", evv)
            gsub(/"$/, "", evv)
            return 1
        }
        return 0
    }
    function is_meta_var(v) {
        if (v == "SCENARIO_NAME" || v == "RESOURCE_PREFIX_NAME" || v == "ABN_RUN_SUFFIX") return 1
        if (v == "S1_BACKUP_CYCLE_DONE" || v == "S9_USE_STATIC_PVC" || v == "PVC_COUNT") return 1
        if (v == "WORKER_NODE_NAME") return 1
        if (v ~ /^S10_/) return 1
        if (v ~ /REPORT/ || v ~ /^TC_REPORT/ || v ~ /^VIOLA_TC/) return 1
        return 0
    }
    function is_resource_export(l) {
        if (!parse_export(l)) return 0
        if (is_meta_var(ev)) return 0
        if (ev == "CATALOG_ID" || ev ~ /^ABN_/ || ev ~ /_NAME$/) return 1
        return 0
    }
    function print_block_exports(bi,   j, found) {
        found = 0
        for (j = bstart[bi]; j <= bend[bi]; j++) {
            if (buf[j] ~ /^export[[:space:]]+/) { print buf[j]; found = 1 }
        }
        return found
    }
    function find_prefix_block(p,   i) {
        for (i = 1; i <= nb; i++) if (bprefix[i] == p) return i
        return 0
    }
    # keepb[] 기준으로 헤더+유지 블록만 출력 (앞뒤 빈 줄 정리)
    function emit_kept(   i, j, a, b, outc, hdr_end) {
        outc = 0
        hdr_end = 0
        for (j = 1; j <= n; j++) {
            if (is_sep(buf[j]) || parse_export(buf[j])) break
            hdr_end = j
        }
        for (j = 1; j <= hdr_end; j++) out[++outc] = buf[j]
        for (i = 1; i <= nb; i++) {
            if (!keepb[i]) continue
            for (j = bstart[i]; j <= bend[i]; j++) out[++outc] = buf[j]
        }
        a = 1
        while (a <= outc && out[a] == "") a++
        b = outc
        while (b >= a && out[b] == "") b--
        if (a > b) exit 0
        for (i = a; i <= b; i++) print out[i]
    }
    function find_blocks(   i, j, first_sep, has_pre, pref, abn, t) {
        nb = 0
        first_sep = 0
        for (i = 1; i <= n; i++) {
            if (is_sep(buf[i])) { first_sep = i; break }
        }
        if (first_sep > 1) {
            has_pre = 0
            for (j = 1; j < first_sep; j++) {
                if (parse_export(buf[j])) { has_pre = 1; break }
            }
            if (has_pre) {
                nb = 1
                bstart[1] = 1
                for (j = 1; j < first_sep; j++) {
                    if (parse_export(buf[j])) { bstart[1] = j; break }
                }
                bend[1] = first_sep - 1
            }
        }
        for (i = 1; i <= n; i++) {
            if (is_sep(buf[i])) {
                nb++
                bstart[nb] = i
                bend[nb] = n
                if (nb > 1) bend[nb - 1] = i - 1
            }
        }
        if (nb < 1) {
            nb = 1
            bstart[1] = 1
            bend[1] = n
        }
        for (i = 1; i <= nb; i++) {
            pref = abn = brun_ts[i] = ""
            for (j = bstart[i]; j <= bend[i]; j++) {
                if (parse_export(buf[j])) {
                    if (ev == "RESOURCE_PREFIX_NAME" && length(evv) > 0 && pref == "") pref = evv
                    else if (ev == "ABN_RUN_SUFFIX" && length(evv) > 0 && abn == "") abn = evv
                } else if (brun_ts[i] == "" && buf[j] ~ /^#[[:space:]]*run[[:space:]]+/) {
                    t = buf[j]
                    sub(/^#[[:space:]]*run[[:space:]]+/, "", t)
                    gsub(/^[[:space:]]+|[[:space:]]+$/, "", t)
                    if (length(t) > 0) brun_ts[i] = t
                }
            }
            bprefix[i] = (pref != "") ? pref : abn
        }
    }
    { buf[++n] = $0 }
    END {
        if (n < 1) {
            if (action ~ /^(extract_|latest_has_key)/) exit 1
            exit 0
        }
        find_blocks()

        if (action == "list_prefixes") {
            for (i = 1; i <= nb; i++) if (length(bprefix[i]) > 0) print bprefix[i]
            exit 0
        }
        if (action == "all_var_names") {
            delete seen
            for (i = 1; i <= n; i++) {
                if (parse_export(buf[i]) && length(ev) > 0) seen[ev] = 1
            }
            for (k in seen) print k
            exit 0
        }
        if (action == "extract_prefix") {
            i = find_prefix_block(arg)
            if (i > 0 && print_block_exports(i)) exit 0
            exit 1
        }
        if (action == "extract_latest") {
            if (print_block_exports(nb)) exit 0
            exit 1
        }
        if (action == "latest_has_key") {
            for (j = bstart[nb]; j <= bend[nb]; j++) {
                if (parse_export(buf[j]) && ev == arg) exit 0
            }
            exit 1
        }
        # arg 비면 최신, 있으면 해당 prefix 블록의 "# run ..." 시각
        if (action == "extract_run_ts") {
            i = (length(arg) > 0) ? find_prefix_block(arg) : nb
            if (i > 0 && length(brun_ts[i]) > 0) { print brun_ts[i]; exit 0 }
            exit 1
        }
        if (action == "rewrite_latest") {
            split(arg, a, "\t")
            key = a[1]
            line = a[2]
            replaced = 0
            for (j = 1; j <= n; j++) {
                if (j >= bstart[nb] && j <= bend[nb] && parse_export(buf[j]) && ev == key) {
                    if (!replaced) print line
                    replaced = 1
                    continue
                }
                print buf[j]
            }
            if (!replaced) print line
            exit 0
        }
        if (action == "remove_latest") {
            for (j = 1; j <= n; j++) {
                if (j >= bstart[nb] && j <= bend[nb] && parse_export(buf[j]) && ev == arg) continue
                print buf[j]
            }
            exit 0
        }
        if (action == "remove_prefix") {
            for (i = 1; i <= nb; i++) keepb[i] = (bprefix[i] != arg)
            emit_kept()
            exit 0
        }
        if (action == "cleanup_empty") {
            for (i = 1; i <= nb; i++) {
                keepb[i] = 0
                for (j = bstart[i]; j <= bend[i]; j++) {
                    if (is_resource_export(buf[j])) { keepb[i] = 1; break }
                }
            }
            emit_kept()
            exit 0
        }
        exit 1
    }
    ' "$f"
}

# -----------------------------------------------------------------------------
# 파일 갱신 헬퍼
# -----------------------------------------------------------------------------
_viola_ids_apply_tmp() {
    local ids_file="$1" tmp="$2"
    [[ -f "$tmp" ]] && mv -f "$tmp" "$ids_file"
}

# awk 결과를 ids_file 에 덮어씀. 실패 시 tmp 제거 후 return 1
_viola_ids_rewrite_file() {
    local ids_file="$1" action="$2" arg="${3:-}" tmp
    [[ -f "$ids_file" ]] || return 0
    tmp="${ids_file}.tmp.$$"
    if _viola_ids_run_awk "$ids_file" "$action" "$arg" >"$tmp"; then
        _viola_ids_apply_tmp "$ids_file" "$tmp"
        return 0
    fi
    rm -f "$tmp"
    return 1
}

# -----------------------------------------------------------------------------
# 조회 · source
# -----------------------------------------------------------------------------
viola_ids_list_run_prefixes() {
    local ids_file="${1:-$(viola_ids_file)}"
    [[ -f "$ids_file" ]] || return 0
    _viola_ids_run_awk "$ids_file" list_prefixes
}

_viola_ids_eval_export_lines() {
    local _line _n=0
    while IFS= read -r _line || [[ -n "$_line" ]]; do
        [[ "$_line" =~ ^export[[:space:]]+ ]] || continue
        eval "$_line"
        _n=$((_n + 1))
    done
    [[ $_n -gt 0 ]]
}

_viola_ids_source_action() {
    local ids_file="$1" action="$2" arg="${3:-}" _lines
    [[ -f "$ids_file" ]] || return 1
    _lines="$(_viola_ids_run_awk "$ids_file" "$action" "$arg")" || return 1
    _viola_ids_eval_export_lines <<< "$_lines"
}

viola_ids_unset_exports_in_file() {
    local ids_file="${1:-$(viola_ids_file)}" _v
    [[ -f "$ids_file" ]] || return 0
    while IFS= read -r _v || [[ -n "$_v" ]]; do
        [[ -n "$_v" ]] && unset -v "$_v" 2>/dev/null || true
    done < <(_viola_ids_run_awk "$ids_file" all_var_names)
}

viola_ids_source_run_prefix() {
    local ids_file="$1" prefix="$2"
    [[ -n "$prefix" ]] || return 1
    _viola_ids_source_action "$ids_file" extract_prefix "$prefix"
}

viola_ids_source_latest_run() {
    _viola_ids_source_action "${1:-$(viola_ids_file)}" extract_latest
}

_viola_ids_latest_has_key() {
    local ids_file="$1" key="$2"
    [[ -f "$ids_file" ]] || return 1
    _viola_ids_run_awk "$ids_file" latest_has_key "$key"
}

# 블록의 "# run YYYY-MM-DD HH:MM:SS". prefix 생략 시 최신 블록.
_viola_ids_run_timestamp() {
    local ids_file="$1" prefix="${2:-}"
    [[ -f "$ids_file" ]] || return 1
    _viola_ids_run_awk "$ids_file" extract_run_ts "$prefix"
}

_viola_ids_export_run_at() {
    local ids_file="$1" prefix="${2:-}" ts
    unset VIOLA_IDS_RUN_AT
    ts="$(_viola_ids_run_timestamp "$ids_file" "$prefix" 2>/dev/null)" || ts=""
    [[ -n "$ts" ]] && export VIOLA_IDS_RUN_AT="$ts"
}

# -----------------------------------------------------------------------------
# 블록 단위 변경
# -----------------------------------------------------------------------------
# RESOURCE_PREFIX_NAME 이 prefix 인 run 블록 전체 제거 (S11 공유 SC 등)
viola_ids_remove_run_prefix() {
    local ids_file="${1:-$(viola_ids_file)}" prefix="${2:-}"
    [[ -f "$ids_file" && -n "$prefix" ]] || return 0
    _viola_ids_rewrite_file "$ids_file" remove_prefix "$prefix"
}

viola_ids_cleanup_empty_runs() {
    local ids_file="${1:-$(viola_ids_file)}"
    [[ -f "$ids_file" ]] || return 0
    _viola_ids_rewrite_file "$ids_file" cleanup_empty || true
}

# 삭제 가드 중단 UI (파일 없음 · run 블록 없음)
_viola_ids_delete_abort() {
    vl_log_delete_abort "$1" "${2:-해당 시나리오 생성을 먼저 실행하세요.}"
    return 1
}

# -----------------------------------------------------------------------------
# 시나리오 개별 삭제: 최신 RESOURCE_PREFIX_NAME 블록만 callback (이전 run은 유지)
# 전체 블록 삭제는 all_scenarios_delete 가 파일의 모든 export 를 수집해 처리
# -----------------------------------------------------------------------------
viola_ids_each_delete_run() {
    local scen="$1" cb="$2"
    local ids_file prefix
    local -a prefixes=()

    [[ -n "$cb" ]] || return 1
    [[ -n "$scen" ]] && viola_ids_use_scenario "$scen"
    if ! ids_file="$(viola_ids_resolve_existing "$scen")"; then
        _viola_ids_delete_abort "리소스 ID 파일이 존재하지 않습니다."
        return 1
    fi

    echo ""
    echo -e "${GREEN}📁 리소스 ID 파일 로드: $ids_file${NC}"

    while IFS= read -r prefix || [[ -n "$prefix" ]]; do
        [[ -n "$prefix" ]] && prefixes+=("$prefix")
    done < <(viola_ids_list_run_prefixes "$ids_file")

    viola_ids_unset_exports_in_file "$ids_file"
    if [[ ${#prefixes[@]} -eq 0 ]]; then
        _viola_ids_delete_abort "ids에 삭제할 run 블록이 없어 삭제 대상을 확인할 수 없습니다."
        return 1
    fi

    prefix="${prefixes[-1]}"
    if ! viola_ids_source_run_prefix "$ids_file" "$prefix"; then
        echo -e "${YELLOW}⚠️ 최신 run 블록을 읽지 못했습니다: $prefix${NC}"
        return 1
    fi
    _viola_ids_export_run_at "$ids_file" "$prefix"
    "$cb"
    return 0
}
