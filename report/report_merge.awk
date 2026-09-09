# report_merge.awk — TC final_result CSV merge 및 분석
# Usage:
#   awk -f report_merge.awk manifest.tsv
#   awk -f report_merge.awk -v mode=environment  file.csv
#   awk -f report_merge.awk -v mode=passfail     file.csv

function parse_csv_row(line, f,    i, c, inq, field, nf, len) {
    delete f
    nf = 0
    field = ""
    inq = 0
    len = length(line)
    for (i = 1; i <= len; i++) {
        c = substr(line, i, 1)
        if (inq) {
            if (c == "\"") {
                if (i < len && substr(line, i + 1, 1) == "\"") {
                    field = field "\""
                    i++
                } else {
                    inq = 0
                }
            } else {
                field = field c
            }
        } else if (c == "\"") {
            inq = 1
        } else if (c == ",") {
            f[++nf] = field
            field = ""
        } else {
            field = field c
        }
    }
    f[++nf] = field
    return (nf >= 7)
}

# quoted field 안의 줄바꿈까지 한 레코드로 읽기 (FAIL Note / automation_id multiline 대응)
function quote_closed(line,    i, len, c, inq) {
    inq = 0
    len = length(line)
    for (i = 1; i <= len; i++) {
        c = substr(line, i, 1)
        if (c == "\"") {
            if (inq && i < len && substr(line, i + 1, 1) == "\"") {
                i++
            } else {
                inq = !inq
            }
        }
    }
    return !inq
}

function read_csv_record(fh,    part, first, line) {
    line = ""
    first = 1
    while ((getline part < fh) > 0) {
        gsub(/\r$/, "", part)
        if (first) {
            sub(/^\xEF\xBB\xBF/, "", part)
            line = part
            first = 0
        } else {
            line = line "\n" part
        }
        if (quote_closed(line)) return line
    }
    return line
}

function csv_field(s,    t) {
    t = s
    gsub(/"/, "\"\"", t)
    return "\"" t "\""
}

function pad_csv_fields(f,    i) {
    for (i = 1; i <= 8; i++)
        if (!(i in f)) f[i] = ""
}

function normalize_env(s,    t) {
    t = s
    gsub(/\xEF\xBB\xBF/, "", t)
    gsub(/\xEF\xBF\xBD/, "", t)
    gsub(/\r/, "", t)
    gsub(/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/, "", t)
    return t
}

# 알려진 망 이름으로 통일 (U+FFFD 등 깨진 접두사: 외부 → 외부)
function canonical_env(s,    t) {
    t = normalize_env(s)
    if (t == "") return "(미지정)"
    if (index(t, "내부") > 0) return "내부망"
    if (index(t, "외부") > 0) return "외부"
    if (tolower(t) == "dmz") return "dmz"
    return t
}

function is_header_row(line) {
    return (line ~ /^NO,product,/ || line ~ /^\xEF\xBB\xBFNO,product,/)
}

# contrabass/ceph: tc_id 토큰 (INT-CON-015 / INT-CEPH-002 등)
function is_tc_id_token(s) {
    return (s ~ /^INT-CON-[0-9]+$/ || s ~ /^INT-CEPH-[0-9]+$/)
}

# contrabass: "INT-CON-015 · INT-CON-018" → 개별 tc_id 배열 (tc_name 의 · 는 대상 아님)
function split_compound_tc_id(tc_id, parts,    n, i, t, np, tok) {
    if (index(tc_id, " · ") == 0) {
        parts[1] = tc_id
        return 1
    }
    n = split(tc_id, t, " · ")
    np = 0
    for (i = 1; i <= n; i++) {
        tok = t[i]
        gsub(/^[ \t]+|[ \t]+$/, "", tok)
        if (tok == "") continue
        if (!is_tc_id_token(tok)) {
            parts[1] = tc_id
            return 1
        }
        parts[++np] = tok
    }
    if (np <= 1) {
        parts[1] = tc_id
        return 1
    }
    return np
}

function cb_dedup_key(env, tc_id) {
    return env "\034" tc_id
}

# 중복 병합 시 필드 값 누적 (이미 포함된 값은 생략)
function cb_append_unique(existing, val) {
    if (val == "") return existing
    if (existing == "") return val
    if (index(existing, val) > 0) return existing
    return existing "\n" val
}

# contrabass: 동일 tc_id 충돌 — 하나라도 FAIL 이면 FAIL, automation_id/tc_name/Note/source_* 전부 누적
function cb_merge_into_dedup(key, f,    i) {
    if (!(key in cb_dedup_seen)) {
        cb_dedup_seen[key] = 1
        cb_key_order[key] = ++cb_key_order_n
        cb_key_list[cb_key_order_n] = key
        for (i = 2; i <= 10; i++) cb_dedup[key, i] = f[i]
        return
    }
    if (f[7] == "FAIL") cb_dedup[key, 7] = "FAIL"
    cb_dedup[key, 4] = cb_append_unique(cb_dedup[key, 4], f[4])
    cb_dedup[key, 5] = cb_append_unique(cb_dedup[key, 5], f[5])
    cb_dedup[key, 8] = cb_append_unique(cb_dedup[key, 8], f[8])
    cb_dedup[key, 9] = cb_append_unique(cb_dedup[key, 9], f[9])
    cb_dedup[key, 10] = cb_append_unique(cb_dedup[key, 10], f[10])
}

function cb_emit_row_to_dedup(f, scen, rid,    tc_parts, n, i, tc, g, key) {
    n = split_compound_tc_id(f[3], tc_parts)
    for (i = 1; i <= n; i++) {
        tc = tc_parts[i]
        g[2] = f[2]
        g[3] = tc
        g[4] = f[4]
        g[5] = f[5]
        g[6] = f[6]
        g[7] = f[7]
        g[8] = f[8]
        g[9] = scen
        g[10] = rid
        key = cb_dedup_key(g[6], g[3])
        cb_merge_into_dedup(key, g)
    }
}

function cb_print_deduped_rows(    i, key, out_no) {
    out_no = 0
    for (i = 1; i <= cb_key_order_n; i++) {
        key = cb_key_list[i]
        out_no++
        print out_no "," csv_field(cb_dedup[key, 2]) "," csv_field(cb_dedup[key, 3]) "," \
            csv_field(cb_dedup[key, 4]) "," csv_field(cb_dedup[key, 5]) "," \
            csv_field(cb_dedup[key, 6]) "," csv_field(cb_dedup[key, 7]) "," \
            csv_field(cb_dedup[key, 8]) "," csv_field(cb_dedup[key, 9]) "," \
            csv_field(cb_dedup[key, 10])
    }
    row_no = out_no
}

BEGIN {
    if (mode == "environment" || mode == "passfail") {
        # analysis modes: read FILENAME in pattern blocks below
    } else {
        mode = "merge"
        row_no = 0
        cb_key_order_n = 0
        cb_contrabass = (product == "contrabass" || product == "ceph")
        if (!cb_contrabass)
            print "NO,product,tc_id,automation_id,tc_name,environment,result,Note,source_scenario,source_run_id"
    }
}

mode == "environment" {
    seen = ""
    mixed = 0
    found = 0
    while ((line = read_csv_record(FILENAME)) != "") {
        if (is_header_row(line)) continue
        if (!parse_csv_row(line, f)) continue
        pad_csv_fields(f)
        env = canonical_env(f[6])
        if (!found) {
            seen = env
            found = 1
        } else if (seen != env) {
            mixed = 1
        }
    }
    close(FILENAME)
    if (mixed) print "MIXED"
    else if (found) print seen
    else print "(미지정)"
    exit
}

mode == "passfail" {
    pass = 0
    fail = 0
    skip = 0
    while ((line = read_csv_record(FILENAME)) != "") {
        if (is_header_row(line)) continue
        if (!parse_csv_row(line, f)) continue
        pad_csv_fields(f)
        if (f[7] == "PASS") pass++
        else if (f[7] == "FAIL") fail++
        else if (f[7] == "SKIP" || f[7] == "BLOCK") skip++
    }
    close(FILENAME)
    printf "%d %d %d", pass, fail, skip
    exit
}

mode == "merge" {
    n = split($0, parts, "\t")
    if (n < 3) next
    scen = parts[1]
    rid = parts[2]
    csv = parts[3]
    gsub(/\r/, "", scen)
    gsub(/\r/, "", rid)
    gsub(/\r/, "", csv)
    if (csv == "" || scen == "") next
    while ((line = read_csv_record(csv)) != "") {
        if (is_header_row(line)) continue
        if (!parse_csv_row(line, fields)) continue
        pad_csv_fields(fields)
        fields[6] = canonical_env(fields[6])
        row_no++
        if (cb_contrabass) {
            cb_emit_row_to_dedup(fields, scen, rid)
        } else {
            print row_no "," csv_field(fields[2]) "," csv_field(fields[3]) "," csv_field(fields[4]) "," csv_field(fields[5]) "," csv_field(fields[6]) "," csv_field(fields[7]) "," csv_field(fields[8]) "," csv_field(scen) "," csv_field(rid)
        }
    }
    close(csv)
}

END {
    if (mode == "merge" && cb_contrabass) {
        if (row_no == 0) {
            print "report_merge.awk: no data rows merged" > "/dev/stderr"
            exit 1
        }
        print "NO,product,tc_id,automation_id,tc_name,environment,result,Note,source_scenario,source_run_id"
        cb_print_deduped_rows()
    }
    if (mode == "merge" && row_no == 0) {
        print "report_merge.awk: no data rows merged" > "/dev/stderr"
        exit 1
    }
}
