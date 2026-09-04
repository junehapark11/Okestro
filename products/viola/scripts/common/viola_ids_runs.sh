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
    awk -v action="$action" -v arg="$arg" -v ids_base="$(basename "$f")" '
    function is_sep(l) { return (l ~ /^#[[:space:]]+-{20,}[[:space:]]*$/) }
    function is_run_mark(l) { return (l ~ /^#[[:space:]]+run[[:space:]]+/) }
    function is_banner_line(l) {
        if (l ~ /^#[[:space:]]*={10,}/) return 1
        if (l ~ /생성된 리소스 ID 목록/) return 1
        if (l ~ /시나리오 재실행 시 run 블록/) return 1
        return 0
    }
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
        if (ev == "STORAGE_CLASS_NAME") return 0
        if (ev == "CATALOG_ID") return 1
        if (ev ~ /^ABN_/) return 1
        if (ev ~ /_NAME$/) return 1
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
    function block_has_body(bi, lim,   j) {
        for (j = bstart[bi]; j <= lim; j++) {
            if (is_run_mark(buf[j])) return 1
            if (parse_export(buf[j])) return 1
        }
        return 0
    }
    function is_lead_line(l) {
        if (l == "") return 1
        if (is_sep(l) || is_run_mark(l)) return 1
        if (!parse_export(l)) return 0
        return is_meta_var(ev)
    }
    function walk_back(from, limit,   k) {
        k = from
        while (k - 1 >= limit && is_lead_line(buf[k - 1])) k--
        return k
    }
    function start_block(at,   s, lim) {
        lim = (nb >= 1) ? (bstart[nb] + 0) : 1
        s = walk_back(at, lim)
        if (nb >= 1 && s <= bstart[nb]) s = at
        nb++
        bstart[nb] = s
        bend[nb] = n
        if (nb > 1) bend[nb - 1] = s - 1
    }
    function find_blocks(   i, j, curp, pref, abn, t) {
        nb = 0
        for (i = 1; i <= n; i++) {
            if (is_sep(buf[i])) {
                if (nb < 1 || block_has_body(nb, i - 1)) start_block(i)
                continue
            }
            if (is_run_mark(buf[i])) {
                if (nb < 1 || block_has_body(nb, i - 1)) start_block(i)
                continue
            }
            if (!parse_export(buf[i])) continue
            if (nb < 1) {
                start_block(i)
                continue
            }
            if (ev == "RESOURCE_PREFIX_NAME" && length(evv) > 0) {
                curp = ""
                for (j = bstart[nb]; j < i; j++) {
                    if (!parse_export(buf[j])) continue
                    if (ev == "RESOURCE_PREFIX_NAME" && length(evv) > 0) { curp = evv; break }
                }
                parse_export(buf[i])
                if (curp != "" && curp != evv) start_block(i)
                continue
            }
            if (ev == "SCENARIO_NAME" && block_has_body(nb, i - 1)) {
                for (j = bstart[nb]; j < i; j++) {
                    if (parse_export(buf[j]) && ev == "SCENARIO_NAME") { start_block(i); break }
                }
            }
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
    function header_end(   j) {
        for (j = 1; j <= n; j++) {
            if (is_sep(buf[j]) || is_run_mark(buf[j]) || parse_export(buf[j])) return j - 1
            if (buf[j] != "" && !is_banner_line(buf[j])) return j - 1
        }
        return n
    }
    function emit_file_header(   j, copied, hend) {
        copied = 0
        hend = header_end()
        for (j = 1; j <= hend; j++) {
            print buf[j]
            copied = 1
        }
        if (copied) return
        print "# ============================================================================="
        print "# 생성된 리소스 ID 목록 (" ids_base ")"
        print "# 시나리오 재실행 시 run 블록을 이 파일에 추가합니다. 파일은 삭제하지 않습니다."
        print "# ============================================================================="
    }
    function emit_block(i,   j) {
        for (j = bstart[i]; j <= bend[i]; j++) print buf[j]
    }
    function emit_kept_runs(   i, j, skip) {
        for (j = 1; j <= n; j++) {
            skip = 0
            for (i = 1; i <= nb; i++) {
                if (!keepb[i] && j >= bstart[i] && j <= bend[i]) { skip = 1; break }
            }
            if (!skip) print buf[j]
        }
    }
    function trim_orphan_run_tail(bi,   j, seen, start, k, has) {
        seen = 0
        start = 0
        for (j = bstart[bi]; j <= bend[bi]; j++) {
            if (is_run_mark(buf[j])) {
                if (seen) { start = j; break }
                seen = 1
            }
        }
        if (start < 1) return
        has = 0
        for (k = start; k <= bend[bi]; k++) {
            if (is_resource_export(buf[k])) { has = 1; break }
        }
        if (has) return
        bend[bi] = start - 1
        while (bend[bi] >= bstart[bi] && buf[bend[bi]] == "") bend[bi]--
    }
    { sub(/\r$/, ""); buf[++n] = $0 }
    END {
        if (n < 1) {
            if (action == "extract_prefix" || action == "extract_latest" || action == "latest_has_key" || action == "extract_run_ts") exit 1
            if (action == "remove_prefix" || action == "cleanup_empty") emit_file_header()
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
            seen_body = 0
            for (j = 1; j <= n; j++) {
                if (is_sep(buf[j]) || is_run_mark(buf[j]) || buf[j] ~ /^export[[:space:]]+/) seen_body = 1
                if (is_banner_line(buf[j]) && seen_body) continue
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
            seen_body = 0
            for (j = 1; j <= n; j++) {
                if (is_sep(buf[j]) || is_run_mark(buf[j]) || buf[j] ~ /^export[[:space:]]+/) seen_body = 1
                if (is_banner_line(buf[j]) && seen_body) continue
                if (j >= bstart[nb] && j <= bend[nb] && parse_export(buf[j]) && ev == arg) continue
                print buf[j]
            }
            exit 0
        }
        if (action == "remove_prefix") {
            for (i = 1; i <= nb; i++) {
                keepb[i] = (bprefix[i] != arg)
                if (bprefix[i] == "") {
                    has_ex = 0
                    for (j = bstart[i]; j <= bend[i]; j++) {
                        if (parse_export(buf[j])) { has_ex = 1; break }
                    }
                    if (!has_ex) keepb[i] = 0
                }
            }
            emit_kept_runs()
            exit 0
        }
        if (action == "cleanup_empty") {
            for (i = 1; i <= nb; i++) {
                trim_orphan_run_tail(i)
                keepb[i] = 0
                for (j = bstart[i]; j <= bend[i]; j++) {
                    if (is_resource_export(buf[j])) { keepb[i] = 1; break }
                }
            }
            emit_kept_runs()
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
    if [[ ! -f "$tmp" ]]; then
        return 0
    fi
    if [[ ! -s "$tmp" ]]; then
        rm -f "$tmp"
        return 0
    fi
    mv -f "$tmp" "$ids_file"
    rm -f "${ids_file}".tmp.* 2>/dev/null || true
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

# create·이전 run에서 남은 리소스 변수 (파일에 키가 없으면 unset_exports_in_file이 못 지움)
_viola_ids_unset_stale_resource_vars() {
    local _v
    local -a _keys=(
        CONFIGMAP_NAME CONFIG_1_NAME CONFIG_2_NAME SECRET_NAME
        PVC_NAME PVC1_NAME PVC2_NAME PV_NAME PV1_NAME PV2_NAME
        SERVICEACCOUNT_NAME ROLE_NAME ROLEBINDING_NAME RESOURCEQUOTA_NAME
        DEPLOYMENT_NAME DEPLOYMENT_1_NAME DEPLOYMENT_2_NAME DEPLOYMENT_3_NAME
        DEPLOYMENT_AUTO_NAME DEPLOYMENT_INITIAL_NAME DEPLOYMENT_OFF_NAME
        CLUSTERROLE_NAME CLUSTERROLEBINDING_NAME CRONJOB_NAME
        JOB_NAME JOB1_NAME JOB2_NAME SQL_CHECK_JOB_NAME
        DAEMONSET_NAME STATEFULSET_NAME
        SERVICE_NAME SERVICE_1_NAME SERVICE_2_NAME SERVICE_3_NAME
        INGRESS_NAME NETWORK_POLICY_INGRESS_NAME NETWORK_POLICY_EGRESS_NAME
        HPA_NAME VPA_AUTO_NAME VPA_INITIAL_NAME VPA_OFF_NAME
        CRITICAL_POINT_NAME BACKUP_NAME SCHEDULE_BACKUP_RESTORE_NAME
        S1_SCHEDULE_BACKUP_FILE_NAME SCHEDULE_BACKUP_NAME S1_SCHEDULE_BACKUP_NAME
        GATEWAY_NAME VIRTUAL_SERVICE_NAME DESTINATION_RULE_NAME
        STORAGE_CLASS_NAME S9_USE_STATIC_PVC PVC_COUNT
        CATALOG_NAME CATALOG_ID CATALOG_DEPLOYMENT_NAME CATALOG_STATEFULSET_NAME
        POD_NAME NAMESPACE_NAME
    )
    for _v in "${_keys[@]}"; do
        unset -v "$_v" 2>/dev/null || true
    done
}

viola_ids_source_run_prefix() {
    local ids_file="$1" prefix="$2"
    [[ -f "$ids_file" && -n "$prefix" ]] || return 1
    _viola_ids_unset_stale_resource_vars
    _viola_ids_source_action "$ids_file" extract_prefix "$prefix"
}

viola_ids_source_latest_run() {
    local ids_file="${1:-$(viola_ids_file)}"
    [[ -f "$ids_file" ]] || return 1
    _viola_ids_unset_stale_resource_vars
    _viola_ids_source_action "$ids_file" extract_latest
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
    if ! viola_ids_latest_has_remaining_resources "$ids_file"; then
        viola_ids_remove_run_prefix "$ids_file" "$prefix"
    fi
    viola_ids_cleanup_empty_runs "$ids_file"
    return 0
}
