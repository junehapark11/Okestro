# raw_steps TSV → api/post/final CSV 변환 (tc_report.sh 의 write_final 에서 호출).
# final 은 tc_id 단위 PASS/FAIL · api/post 는 스텝(AT) 단위 상세.
BEGIN {
    FS = OFS = "\t"
    api_path = ARGV[2]
    post_path = ARGV[3]
    final_path = ARGV[4]
    ARGC = 2
    api_n = 0
    post_n = 0
}

NR == 1 { next }

{
    tc_id = $3
    if (tc_id == "")
        next

    phase = $1
    product = $2
    automation_id = $4
    tc_name = $5
    environment = $6
    result = $7
    note = ""
    for (i = 8; i <= NF; i++)
        note = (note == "" ? $i : note OFS $i)

    if (phase == "api") {
        api_n++
        api_rows[api_n] = product SUBSEP tc_id SUBSEP automation_id SUBSEP tc_name SUBSEP environment SUBSEP result SUBSEP note
    } else if (phase == "post") {
        post_n++
        post_rows[post_n] = product SUBSEP tc_id SUBSEP automation_id SUBSEP tc_name SUBSEP environment SUBSEP result SUBSEP note
    }

    if (!(tc_id in tc_first_name) || tc_first_name[tc_id] == "")
        tc_first_name[tc_id] = tc_name
    if (!(tc_id in tc_first_env) || tc_first_env[tc_id] == "")
        tc_first_env[tc_id] = environment
    if (!(tc_id in tc_first_product) || tc_first_product[tc_id] == "")
        tc_first_product[tc_id] = product

    if (result == "FAIL") {
        tc_any_fail[tc_id] = 1
        if (note != "") {
            if (tc_fail_notes[tc_id] != "")
                tc_fail_notes[tc_id] = tc_fail_notes[tc_id] "\n" note
            else
                tc_fail_notes[tc_id] = note
        }
        # final: 실패한 스텝의 tc_name 사용 (접미사는 final_tc_name_strip_suffix 에서 제거)
        if (!(tc_id in tc_fail_name) || tc_fail_name[tc_id] == "")
            tc_fail_name[tc_id] = tc_name
        if (automation_id != "") {
            if (tc_fail_ats[tc_id] != "")
                tc_fail_ats[tc_id] = tc_fail_ats[tc_id] "\n" automation_id
            else
                tc_fail_ats[tc_id] = automation_id
        }
    }
}

# 항상 따옴표로 감싸기 — tc_name 등에 쉼표가 있어도 엑셀에서 컬럼이 밀리지 않음
function csv_field(s) {
    gsub(/"/, "\"\"", s)
    return "\"" s "\""
}

# [3] final: 표시용 — (POST)/(GET)/(PUT)/(SCRIPT)/(DELETE) 접미사 모두 제거
# ceph 한정: 레지스트리 tc_name 이 "<TC명> - <스텝 제목>" 형태라 마지막 " - …" 구간을 제거(앞의 TC명만 표시)
function final_tc_name_strip_suffix(s, prod, t) {
    t = s
    sub(/[[:space:]]*\(DELETE\)$/, "", t)
    sub(/[[:space:]]*\(SCRIPT_\)$/, "", t)
    sub(/[[:space:]]*\(SCRIPT\)$/, "", t)
    sub(/[[:space:]]*\(PUT\)$/, "", t)
    sub(/[[:space:]]*\(POST\)$/, "", t)
    sub(/[[:space:]]*\(GET\)$/, "", t)
    if (prod == "ceph")
        sub(/[[:space:]]+-[[:space:]]+[^-]*$/, "", t)
    gsub(/[[:space:]]+$/, "", t)
    return t
}

END {
    printf "NO,product,tc_id,automation_id,tc_name,environment,result,Note\n" > api_path
    for (i = 1; i <= api_n; i++) {
        split(api_rows[i], a, SUBSEP)
        printf "%d,%s,%s,%s,%s,%s,%s,%s\n", i, csv_field(a[1]), csv_field(a[2]), csv_field(a[3]), csv_field(a[4]), csv_field(a[5]), csv_field(a[6]), csv_field(a[7]) >> api_path
    }

    printf "NO,product,tc_id,automation_id,tc_name,environment,result,Note\n" > post_path
    for (j = 1; j <= post_n; j++) {
        split(post_rows[j], p, SUBSEP)
        printf "%d,%s,%s,%s,%s,%s,%s,%s\n", j, csv_field(p[1]), csv_field(p[2]), csv_field(p[3]), csv_field(p[4]), csv_field(p[5]), csv_field(p[6]), csv_field(p[7]) >> post_path
    }

    printf "NO,product,tc_id,automation_id,tc_name,environment,result,Note\n" > final_path
    n = 0
    for (tid in tc_first_name)
        order[++n] = tid

    for (i = 1; i < n; i++) {
        for (j = i + 1; j <= n; j++) {
            if (order[i] > order[j]) {
                t = order[i]
                order[i] = order[j]
                order[j] = t
            }
        }
    }
    for (i = 1; i <= n; i++) {
        tid = order[i]
        prod = tc_first_product[tid]
        if (tc_any_fail[tid] && tid in tc_fail_name && tc_fail_name[tid] != "")
            tname = final_tc_name_strip_suffix(tc_fail_name[tid], prod)
        else
            tname = final_tc_name_strip_suffix(tc_first_name[tid], prod)
        env = tc_first_env[tid]
        if (tc_any_fail[tid]) {
            res = "FAIL"
            atcol = tc_fail_ats[tid]
            if (atcol == "")
                atcol = "(automation_id 미상)"
            nnote = tc_fail_notes[tid]
        } else {
            res = "PASS"
            atcol = ""
            nnote = ""
        }
        printf "%d,%s,%s,%s,%s,%s,%s,%s\n", i, csv_field(prod), csv_field(tid), csv_field(atcol), csv_field(tname), csv_field(env), csv_field(res), csv_field(nnote) >> final_path
    }
}
