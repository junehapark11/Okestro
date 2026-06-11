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

BEGIN {
    if (mode == "environment" || mode == "passfail") {
        # analysis modes: read FILENAME in pattern blocks below
    } else {
        mode = "merge"
        row_no = 0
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
    while ((line = read_csv_record(FILENAME)) != "") {
        if (is_header_row(line)) continue
        if (!parse_csv_row(line, f)) continue
        pad_csv_fields(f)
        if (f[7] == "PASS") pass++
        else if (f[7] == "FAIL") fail++
    }
    close(FILENAME)
    printf "%d %d", pass, fail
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
        print row_no "," csv_field(fields[2]) "," csv_field(fields[3]) "," csv_field(fields[4]) "," csv_field(fields[5]) "," csv_field(fields[6]) "," csv_field(fields[7]) "," csv_field(fields[8]) "," csv_field(scen) "," csv_field(rid)
    }
    close(csv)
}

END {
    if (mode == "merge" && row_no == 0) {
        print "report_merge.awk: no data rows merged" > "/dev/stderr"
        exit 1
    }
}
