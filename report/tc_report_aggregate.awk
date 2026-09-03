# raw_steps TSV → api/post/final CSV 변환 (tc_report.sh 의 write_final 에서 호출).
# final 은 tc_id 단위 PASS/FAIL/BLOCK · api/post 는 스텝(AT) 단위 상세.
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
        # post 재실행 시 동일 AT 는 마지막 결과만 유지
        pkey = (automation_id != "" ? automation_id : tc_id SUBSEP NR)
        if (!(pkey in post_idx)) {
            post_n++
            post_idx[pkey] = post_n
        }
        post_rows[post_idx[pkey]] = product SUBSEP tc_id SUBSEP automation_id SUBSEP tc_name SUBSEP environment SUBSEP result SUBSEP note
    }

    if (!(tc_id in tc_first_name) || tc_first_name[tc_id] == "")
        tc_first_name[tc_id] = tc_name
    if (!(tc_id in tc_first_env) || tc_first_env[tc_id] == "")
        tc_first_env[tc_id] = environment
    if (!(tc_id in tc_first_product) || tc_first_product[tc_id] == "")
        tc_first_product[tc_id] = product

    # final: phase+AT 단위 최신 행만 반영 (이전 post FAIL 이 재실행 PASS 를 덮지 않음)
    step_key = phase SUBSEP (automation_id != "" ? automation_id : "__row_" NR)
    latest_tc[step_key] = tc_id
    latest_at[step_key] = automation_id
    latest_name[step_key] = tc_name
    latest_res[step_key] = result
    latest_note[step_key] = note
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

# FAIL / SKIP 메타 누적 (동일 tc_id 에 여러 AT)
function accumulate_status(tid, status, at, name, note) {
    if (status == "FAIL") {
        tc_any_fail[tid] = 1
        if (note != "") {
            if (tc_fail_notes[tid] != "")
                tc_fail_notes[tid] = tc_fail_notes[tid] "\n" note
            else
                tc_fail_notes[tid] = note
        }
        if (!(tid in tc_fail_name) || tc_fail_name[tid] == "")
            tc_fail_name[tid] = name
        if (at != "") {
            if (tc_fail_ats[tid] != "")
                tc_fail_ats[tid] = tc_fail_ats[tid] "\n" at
            else
                tc_fail_ats[tid] = at
        }
    } else if (status == "SKIP") {
        tc_any_skip[tid] = 1
        if (note != "") {
            if (tc_skip_notes[tid] != "")
                tc_skip_notes[tid] = tc_skip_notes[tid] "\n" note
            else
                tc_skip_notes[tid] = note
        }
        if (!(tid in tc_skip_name) || tc_skip_name[tid] == "")
            tc_skip_name[tid] = name
        if (at != "") {
            if (tc_skip_ats[tid] != "")
                tc_skip_ats[tid] = tc_skip_ats[tid] "\n" at
            else
                tc_skip_ats[tid] = at
        }
    }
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

    for (sk in latest_tc) {
        accumulate_status(latest_tc[sk], latest_res[sk], latest_at[sk], latest_name[sk], latest_note[sk])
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
        env = tc_first_env[tid]
        # 우선순위: FAIL > BLOCK(원본 SKIP) > PASS
        if (tc_any_fail[tid]) {
            res = "FAIL"
            atcol = tc_fail_ats[tid]
            if (atcol == "")
                atcol = "(automation_id 미상)"
            nnote = tc_fail_notes[tid]
            if (tid in tc_fail_name && tc_fail_name[tid] != "")
                tname = final_tc_name_strip_suffix(tc_fail_name[tid], prod)
            else
                tname = final_tc_name_strip_suffix(tc_first_name[tid], prod)
        } else if (tc_any_skip[tid]) {
            res = "BLOCK"
            atcol = tc_skip_ats[tid]
            if (atcol == "")
                atcol = "(automation_id 미상)"
            nnote = tc_skip_notes[tid]
            if (tid in tc_skip_name && tc_skip_name[tid] != "")
                tname = final_tc_name_strip_suffix(tc_skip_name[tid], prod)
            else
                tname = final_tc_name_strip_suffix(tc_first_name[tid], prod)
        } else {
            res = "PASS"
            atcol = ""
            nnote = ""
            tname = final_tc_name_strip_suffix(tc_first_name[tid], prod)
        }
        printf "%d,%s,%s,%s,%s,%s,%s,%s\n", i, csv_field(prod), csv_field(tid), csv_field(atcol), csv_field(tname), csv_field(env), csv_field(res), csv_field(nnote) >> final_path
    }
}
