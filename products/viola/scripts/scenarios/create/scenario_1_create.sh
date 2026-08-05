#!/bin/bash
# =============================================================================
# 시나리오 1: 기본 리소스 생성·배포 및 스케줄 백업/복원
# 실행 순서: 1~13(리소스) → 14(INT-VLA-080 백업) → 15(삭제) → 16(INT-VLA-081 복원)
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"
TEMPLATE_DIR="$PROJECT_ROOT/templates/s1"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

# -----------------------------------------------------------------------------
# 공통 헬퍼
# -----------------------------------------------------------------------------
_s1_ts() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

_s1_norm_err() {
    local msg="$1" default="$2"
    [[ -z "$msg" || "$msg" == "null" ]] && msg="$default"
    printf '%s' "$msg"
}

_s1_http_or_dash() {
    local v="${1:-}"
    [[ -n "$v" && "$v" != "-" ]] && printf '%s' "$v" || printf '%s' "-"
}

# $6=quiet(1이면 ✅/❌ 콘솔 생략). ts는 내부에서 갱신.
_s1_record() {
    local step_name="$1" success="$2" duration="$3" http_code="$4" detail="${5:-}" quiet="${6:-0}"
    if declare -f _vl_log_orig_record_step_result >/dev/null 2>&1; then
        _vl_log_orig_record_step_result "$step_name" "$success" "$duration" "$http_code" "$detail" "$(_s1_ts)"
    else
        record_step_result "$step_name" "$success" "$duration" "$http_code" "$detail" "$(_s1_ts)"
    fi
    [[ "$quiet" == "1" ]] && return 0
    if [[ "$success" == "true" ]]; then
        vl_log_step_pass "$step_name"
    elif [[ "$success" == "false" ]]; then
        vl_log_step_fail "$step_name" "$http_code" "$detail"
    fi
}

_s1_record_silent() { _s1_record "$1" "$2" "$3" "$4" "${5:-}" 1; }

_s1_finish_phase() {
    local -n _ssc_ref="$1"
    local num="$2" ok="$3" pass_msg="$4" fail_msg="$5"
    echo ""
    if [[ "$ok" == true ]]; then
        ((_ssc_ref++))
        vl_log_phase_pass "$num" "$pass_msg"
    else
        vl_log_phase_fail "$num" "$fail_msg"
    fi
    vl_log_phase_sep
}

_s1_skip_phase() {
    local num="$1" title="$2" msg="$3"
    ((failure_count++))
    record_failure "$title" "SKIP" "$msg"
    _s1_record "$title" "false" "0" "SKIP" "$msg"
    vl_log_phase_fail "$num" "$msg"
    vl_log_phase_sep
}

# POST — bump_success($7), bump_failure($8), payload_override($9)
_s1_do_post() {
    local step_name="$1" endpoint="$2" template="$3"
    local resource_type="$4" resource_name="$5" default_err="$6"
    local bump_success="${7:-0}" bump_failure="${8:-1}" payload_override="${9:-}"

    vl_log_step_begin "$step_name"
    local payload http_code err_msg
    if [[ -n "$payload_override" ]]; then
        payload="$payload_override"
    else
        payload=$(envsubst < "$TEMPLATE_DIR/$template")
    fi

    if call_api_post_with_parsing "$endpoint" "$payload" "$step_name" "$resource_type" "$resource_name"; then
        http_code="$LAST_HTTP_CODE"
        _s1_record "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" ""
        [[ "$bump_success" == "1" ]] && ((success_count++))
        return 0
    fi

    http_code="$LAST_FAILURE_HTTP_CODE"
    err_msg=$(_s1_norm_err "$LAST_FAILURE_MESSAGE" "$default_err")
    [[ "$bump_failure" == "1" ]] && ((failure_count++))
    record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$err_msg"
    _s1_record "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "${LAST_RESPONSE_BODY:-$err_msg}"
    return 1
}

# GET + verify — bump_failure($4), failure_step($5), wait_secs($6), wait_msg($7)
# skip_begin($8)=1 이면 begin/wait 헤더를 호출하지 않음 (post_get에서 이미 연 경우)
_s1_do_get() {
    local step_name="$1" endpoint="$2" verify_fn="$3"
    local bump_failure="${4:-0}" failure_step="${5:-$step_name}"
    local wait_secs="${6:-0}" wait_msg="${7:-확인 대기 중...}" skip_begin="${8:-0}"

    S1_GET_OK=false
    S1_GET_HTTP_CODE=""
    S1_GET_BODY=""

    if [[ "$skip_begin" != "1" ]]; then
        if [[ "$wait_secs" -gt 0 ]]; then
            vl_log_step_open_wait "$step_name" "$wait_msg" "$wait_secs"
        else
            vl_log_step_begin "$step_name"
        fi
    fi

    local get_response
    get_response=$(api_get_with_status "$endpoint" "$step_name")
    parse_api_response "$get_response"
    S1_GET_HTTP_CODE="$API_PARSE_HTTP_CODE"
    S1_GET_BODY="$API_PARSE_RESPONSE_BODY"

    if api_response_body_success "$S1_GET_BODY" && "$verify_fn" "$S1_GET_BODY"; then
        S1_GET_OK=true
        _s1_record "$step_name" "true" "$(end_step_timer "$step_name")" "$S1_GET_HTTP_CODE" ""
        return 0
    fi

    if ! api_response_body_success "$S1_GET_BODY"; then
        echo "  ❌ GET 실패: HTTP $S1_GET_HTTP_CODE"
    fi

    local err_msg
    err_msg=$(echo "$S1_GET_BODY" | jq -r '.message // empty' 2>/dev/null)
    [[ -z "$err_msg" ]] && err_msg="$S1_GET_BODY"
    record_failure "$failure_step" "$S1_GET_HTTP_CODE" "$err_msg"
    [[ "$bump_failure" == "1" ]] && ((failure_count++))
    _s1_record "$step_name" "false" "$(end_step_timer "$step_name")" "$S1_GET_HTTP_CODE" "$S1_GET_BODY"
    return 1
}

# POST+GET 페이즈 (GET은 POST 실패와 무관하게 실행)
_s1_post_get_phase() {
    local -n _ssc_ref="$1"
    local phase_num="$2" phase_header="$3"
    local post_step="$4" post_endpoint="$5" post_template="$6"
    local post_rtype="$7" post_rname="$8" post_err="$9"
    local get_step="${10}" get_endpoint="${11}" get_verify_fn="${12}"
    local pass_msg="${13}" fail_msg="${14}"
    local get_wait="${15:-0}" get_wait_msg="${16:-확인 대기 중...}"
    local get_bump_failure="${17:-0}" get_failure_step="${18:-}"
    local get_count_step="${19:-0}"

    vl_log_phase_header "$phase_header"
    ((step_count++))

    local post_ok=false get_ok=false
    _s1_do_post "$post_step" "$post_endpoint" "$post_template" "$post_rtype" "$post_rname" "$post_err" 0 1 && post_ok=true

    echo ""
    [[ "$get_count_step" == "1" ]] && ((step_count++))
    if [[ "$get_wait" -gt 0 ]]; then
        vl_log_step_open_wait "$get_step" "$get_wait_msg" "$get_wait"
    else
        vl_log_step_begin "$get_step"
    fi

    local fail_name="${get_failure_step:-$get_step}"
    [[ "$phase_num" == "1" || "$phase_num" == "2" ]] && fail_name="${get_step} (GET)"

    if _s1_do_get "$get_step" "$get_endpoint" "$get_verify_fn" "$get_bump_failure" "$fail_name" 0 "" 1; then
        get_ok=true
    fi

    [[ "$post_ok" == true && "$get_ok" == true ]] && ((success_count++))
    local phase_ok=false
    [[ "$post_ok" == true && "$get_ok" == true ]] && phase_ok=true
    _s1_finish_phase "$1" "$phase_num" "$phase_ok" "$pass_msg" "$fail_msg"
}

# -----------------------------------------------------------------------------
# 스케줄 백업·복원 응답 출력
# -----------------------------------------------------------------------------
_s1_jq_ok() { command -v jq >/dev/null 2>&1 && echo "$1" | jq -e . >/dev/null 2>&1; }

_s1_bk_get_backup_status_from_body() {
    local body="$1"
    _s1_jq_ok "$body" || { echo ""; return 0; }
    echo "$body" | jq -r '
        .data.backupDetail.status // .data.status // .status //
        .data.backup.status // .data.backupDetailList[0].status // "-"' 2>/dev/null
}

_s1_bk_print_backup_detail_from_body() {
    local body="$1"
    _s1_jq_ok "$body" || { echo "$body"; return 0; }
    echo "  🧾 Backup Name: \"$(echo "$body" | jq -r '.data.backupDetail.name // "-"' 2>/dev/null)\""
    echo "  📍 Status: \"$(echo "$body" | jq -r '.data.backupDetail.status // "-"' 2>/dev/null)\""
    echo "  📦 Type: \"$(echo "$body" | jq -r '.data.backupDetail.type // "-"' 2>/dev/null)\""
    echo "  🎯 Targets: $(echo "$body" | jq -r '[.data.backupDetail.target[]?] | join(", ")' 2>/dev/null)"
}

_s1_bk_print_restore_create_detail_from_body() {
    local body="$1"
    _s1_jq_ok "$body" || { echo "$body"; return 0; }
    echo ""
    echo "    📄 restoreName: \"$(echo "$body" | jq -r '.data.restoreName // .data.name // "-"' 2>/dev/null)\""
    echo "    🎯 target: \"$(echo "$body" | jq -r '.data.target | if type=="array" then join(", ") else tostring end // "-"' 2>/dev/null)\""
}

_s1_bk_print_restore_list_item_detail() {
    local item_json="$1"
    _s1_jq_ok "$item_json" || { echo "$item_json"; return 0; }
    echo "  📄 restoreName: \"$(echo "$item_json" | jq -r '.restoreName // "-"' 2>/dev/null)\""
    echo "  📍 status: \"$(echo "$item_json" | jq -r '.status // "-"' 2>/dev/null)\""
}

# -----------------------------------------------------------------------------
# 리소스 표 / 15 삭제 / 16-3 복원 확인
# -----------------------------------------------------------------------------
_s1_resource_table_header() {
    echo "  ${1} (${2}종)"
    printf '     %-3s %-20s %-48s %-5s %s\n' "#" "Type" "Name" "HTTP" "결과"
    printf '     %-3s %-20s %-48s %-5s %s\n' "---" "----" "----" "----" "----"
}

_s1_resource_table_row() {
    printf '     %-3s %-20s %-48s %-5s %s\n' "$1" "$2" "${3:--}" "$(_s1_http_or_dash "$4")" "$5"
}

_s1_print_created_resources_summary() {
    echo "  📦 생성된 리소스"
    printf '     %-22s %s\n' "Type" "Name"
    printf '     %-22s %s\n' "----" "----"
    local row
    for row in \
        "ConfigMap:$CONFIGMAP_NAME" \
        "Secret:$SECRET_NAME" \
        "PVC:$PVC_NAME" \
        "PV:$PV_NAME" \
        "ServiceAccount:$SERVICEACCOUNT_NAME" \
        "Role:$ROLE_NAME" \
        "RoleBinding:$ROLEBINDING_NAME" \
        "ResourceQuota:$RESOURCEQUOTA_NAME" \
        "Deployment:$DEPLOYMENT_NAME" \
        "ClusterRole:$CLUSTERROLE_NAME" \
        "ClusterRoleBinding:$CLUSTERROLEBINDING_NAME" \
        "Schedule Backup:${S1_SCHEDULE_BACKUP_NAME:-$resource_prefix-schedule}" \
        "Schedule Backup File:${S1_SCHEDULE_BACKUP_FILE_NAME:-N/A}"
    do
        printf '     %-22s %s\n' "${row%%:*}" "${row#*:}"
    done
}

# nameref로 http/result 반환. 성공 시 0
_s1_delete_one_resource() {
    local step_name="$1" resource_type="$2" resource_name="$3"
    local -n _http_ref="$4" _result_ref="$5"

    if [[ -z "$resource_name" ]]; then
        record_failure "$step_name" "422" "리소스 이름이 정의되지 않음"
        _s1_record_silent "$step_name" "false" "0" "422" "리소스 이름 미정의"
        _http_ref="422"; _result_ref="FAIL"
        return 1
    fi

    local api_endpoint
    api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
    if [[ -z "$api_endpoint" ]]; then
        record_failure "$step_name" "422" "지원하지 않는 리소스 타입"
        _s1_record_silent "$step_name" "false" "0" "422" "지원하지 않는 리소스 타입"
        _http_ref="422"; _result_ref="FAIL"
        return 1
    fi

    local check_response check_success
    check_response=$(api_get_with_status "$api_endpoint" "$resource_type 존재 확인")
    parse_api_response "$check_response"
    check_success=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.success // empty' 2>/dev/null)

    if [[ "$check_success" != "true" ]]; then
        local error_message
        error_message=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.message // empty' 2>/dev/null)
        [[ -z "$error_message" || "$error_message" == "null" ]] && error_message="$resource_type가 존재하지 않음"
        _http_ref="$(_s1_http_or_dash "$API_PARSE_HTTP_CODE")"
        record_failure "$step_name" "$API_PARSE_HTTP_CODE" "$error_message"
        _s1_record_silent "$step_name" "false" "0" "$API_PARSE_HTTP_CODE" "$error_message"
        _result_ref="FAIL"
        return 1
    fi

    # PVC/PV: delete_single_resource 내부에서 30초 대기 (quiet — 콘솔 문구 없음)
    local waited=""
    [[ "$resource_type" == "PVC" || "$resource_type" == "PV" ]] && waited=" (대기 30s)"

    if delete_single_resource "$resource_type" "$resource_name"; then
        _http_ref="${LAST_HTTP_CODE:-200}"
        [[ -z "$_http_ref" || "$_http_ref" == "-" ]] && _http_ref="200"
        _s1_record_silent "$step_name" "true" "0" "$_http_ref" ""
        _result_ref="OK${waited}"
        return 0
    fi

    _http_ref="$(_s1_http_or_dash "${LAST_FAILURE_HTTP_CODE:-}")"
    record_failure "$step_name" "$_http_ref" "${LAST_FAILURE_MESSAGE:-삭제 실패}"
    _s1_record_silent "$step_name" "false" "0" "$_http_ref" "${LAST_FAILURE_MESSAGE:-}"
    _result_ref="FAIL${waited}"
    return 1
}

# -----------------------------------------------------------------------------
# 15. 백업 확인 후 K8s 리소스 삭제 (1~13단계 생성분)
#     TC 매핑 없음 — 의존성 역순 삭제 (ClusterRoleBinding → ConfigMap)
# -----------------------------------------------------------------------------
s1_run_delete_k8s_after_backup_stage() {
    local -a resources=(
        "ClusterRoleBinding:${CLUSTERROLEBINDING_NAME}"
        "ClusterRole:${CLUSTERROLE_NAME}"
        "Deployment:${DEPLOYMENT_NAME}"
        "ResourceQuota:${RESOURCEQUOTA_NAME}"
        "RoleBinding:${ROLEBINDING_NAME}"
        "Role:${ROLE_NAME}"
        "ServiceAccount:${SERVICEACCOUNT_NAME}"
        "PVC:${PVC_NAME}"
        "PV:${PV_NAME}"
        "Secret:${SECRET_NAME}"
        "ConfigMap:${CONFIGMAP_NAME}"
    )
    local ok=true sub=0 total=${#resources[@]}

    _s1_resource_table_header "🗑️ 삭제 진행 (의존성 역순)" "$total"
    export VL_DELETE_QUIET=1

    for resource_info in "${resources[@]}"; do
        local resource_type="${resource_info%%:*}" resource_name="${resource_info##*:}"
        ((sub++)); ((step_count++))
        local step_name="15-${sub}. ${resource_type} 삭제 (delete)"
        local row_http="-" row_result="FAIL"

        _s1_delete_one_resource "$step_name" "$resource_type" "$resource_name" row_http row_result || ok=false
        _s1_resource_table_row "$sub" "$resource_type" "${resource_name:--}" "$row_http" "$row_result"
    done

    unset VL_DELETE_QUIET VL_API_PRINT_QUIET
    echo ""
    [[ "$ok" == true ]]
}

# -----------------------------------------------------------------------------
# 16-3. [AT-VLA-S01-036] 복원 리소스 확인 (GET)
#     (INT-VLA-081) 백업파일 확인 및 복원 확인 — 하위 검증
# -----------------------------------------------------------------------------
s1_verify_restored_k8s_resources() {
    local ok=true sub=0
    local -a checks=(
        "ConfigMap:${CONFIGMAP_NAME}"
        "Secret:${SECRET_NAME}"
        "PVC:${PVC_NAME}"
        "PV:${PV_NAME}"
        "Deployment:${DEPLOYMENT_NAME}"
        "ServiceAccount:${SERVICEACCOUNT_NAME}"
        "Role:${ROLE_NAME}"
        "RoleBinding:${ROLEBINDING_NAME}"
        "ClusterRole:${CLUSTERROLE_NAME}"
        "ClusterRoleBinding:${CLUSTERROLEBINDING_NAME}"
    )
    _s1_resource_table_header "🔍 복원 리소스 확인" "${#checks[@]}"

    for item in "${checks[@]}"; do
        local label="${item%%:*}" name="${item##*:}"
        ((sub++))
        local row_http="-" row_result="FAIL"

        if [[ -z "$name" ]]; then
            _s1_resource_table_row "$sub" "$label" "-" "422" "FAIL"
            ok=false
            continue
        fi
        local endpoint
        endpoint=$(get_delete_endpoint "$label" "$name") || true
        if [[ -z "$endpoint" ]]; then
            _s1_resource_table_row "$sub" "$label" "$name" "422" "FAIL"
            ok=false
            continue
        fi
        local resp success
        resp=$(api_get_with_status "$endpoint" "복원 리소스 확인 ($label)")
        parse_api_response "$resp"
        success=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.success // empty' 2>/dev/null)
        row_http="$(_s1_http_or_dash "$API_PARSE_HTTP_CODE")"
        if [[ "$API_PARSE_HTTP_CODE" == "200" && "$success" == "true" ]]; then
            row_result="OK"
        else
            ok=false
        fi
        _s1_resource_table_row "$sub" "$label" "$name" "$row_http" "$row_result"
    done
    echo ""
    [[ "$ok" == true ]]
}

# -----------------------------------------------------------------------------
# 14. (INT-VLA-080) 스케줄 백업 생성 및 백업 파일 확인
#     14-1. [AT-VLA-S01-030] 스케줄 백업 생성 (POST)
#     14-2. [AT-VLA-S01-031] 스케줄 백업 확인 (GET)
#     14-3. 스케줄 실행 대기 (wait, TC 없음)
#     14-4. [AT-VLA-S01-032] 백업파일 확인 (GET)
# -----------------------------------------------------------------------------
s1_run_schedule_backup_flow() {
    local schedule_name="$1"
    local wait_secs="${2:-200}"

    ((step_count++))
    local step_name="14-1. [AT-VLA-S01-030] 스케줄 백업 생성 (post)"
    vl_log_step_begin "$step_name"

    local schedule_ahead_min="${S1_SCHEDULE_AHEAD_MIN:-3}" next_min
    next_min=$(date -d "+${schedule_ahead_min} minutes" +%M 2>/dev/null)
    if [[ -z "$next_min" ]]; then
        local now_min=$((10#$(date +%M)))
        next_min=$(( (now_min + schedule_ahead_min + 1) % 60 ))
    fi
    next_min=$((10#${next_min}))

    local backup_schedule="${next_min} * * * *" body_sch
    body_sch=$(SCHEDULE_BACKUP_NAME="$schedule_name" NAMESPACE="$NAMESPACE" BACKUP_SCHEDULE="$backup_schedule" \
        envsubst < "$TEMPLATE_DIR/schedule_backup.json")
    if call_api_post_with_parsing "/management/backup-schedules" "$body_sch" "$step_name" "S1_SCHEDULE_BACKUP_NAME" "$schedule_name"; then
        rewrite_resource_id "S1_SCHEDULE_BACKUP_NAME" "$schedule_name"
        _s1_record "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" ""
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        _s1_record "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        return 1
    fi

    echo ""
    ((step_count++))
    step_name="14-2. [AT-VLA-S01-031] 스케줄 백업 확인 (get)"
    vl_log_step_begin "$step_name"
    sleep 3
    local sch_resp sch_item f_status status_lc
    sch_resp=$(api_get_with_status "/management/backup-schedules" "$step_name")
    parse_api_response "$sch_resp"
    sch_item=$(echo "$API_PARSE_RESPONSE_BODY" | jq -c --arg n "$schedule_name" '.data.scheduleList[]? | select(.name==$n)' 2>/dev/null)
    [[ -z "$sch_item" || "$sch_item" == "null" ]] && \
        sch_item=$(echo "$API_PARSE_RESPONSE_BODY" | jq -c --arg n "$schedule_name" '.data[]? | select(.name==$n)' 2>/dev/null)
    f_status=$(echo "$sch_item" | jq -r '.status // "-"' 2>/dev/null)
    status_lc=$(echo "$f_status" | tr '[:upper:]' '[:lower:]')
    if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ && -n "$sch_item" && "$status_lc" == "enabled" ]]; then
        _s1_record "$step_name" "true" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" ""
    else
        record_failure "$step_name" "$API_PARSE_HTTP_CODE" "schedule status: ${f_status:-Unknown}"
        _s1_record "$step_name" "false" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "status: ${f_status:-Unknown}"
        return 1
    fi

    echo ""
    ((step_count++))
    step_name="14-3. 스케줄 실행 대기 ${wait_secs}초 (wait)"
    vl_log_step_open_wait "$step_name" "${wait_secs}초 대기합니다.." "$wait_secs"
    _s1_record "$step_name" "true" "$(end_step_timer "$step_name")" "200" ""

    echo ""
    ((step_count++))
    step_name="14-4. [AT-VLA-S01-032] 백업파일 확인 및 복원 확인 (get)"
    vl_log_step_begin "$step_name"
    local find_attempt=0 max_find_attempts=3 found_name=""
    while (( find_attempt < max_find_attempts )); do
        local list_resp
        list_resp=$(api_get_with_status "/management/backups" "$step_name")
        parse_api_response "$list_resp"
        found_name=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r --arg p "$resource_prefix" \
            '((.data // []) | map(select(.name?|startswith($p+"-schedule-"))) | sort_by(.creationDateTime // .startTimestamp // "") | last | .name) // empty' 2>/dev/null)
        [[ -n "$found_name" && "$found_name" != "null" ]] && break
        ((find_attempt++))
        echo "  >> 스케줄 백업 파일 대기중... (${find_attempt}/${max_find_attempts})"
        sleep 20
    done
    if [[ -z "$found_name" || "$found_name" == "null" ]]; then
        record_failure "$step_name" "$API_PARSE_HTTP_CODE" "스케줄 백업 파일 미발견"
        _s1_record "$step_name" "false" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "schedule backup not found"
        return 1
    fi
    export S1_SCHEDULE_BACKUP_FILE_NAME="$found_name"
    rewrite_resource_id "S1_SCHEDULE_BACKUP_FILE_NAME" "$S1_SCHEDULE_BACKUP_FILE_NAME"
    printf "  ✅ 스케줄 백업 파일 발견: %s\n" "$S1_SCHEDULE_BACKUP_FILE_NAME"

    local clean_name st st_lc resp
    clean_name=$(echo "$S1_SCHEDULE_BACKUP_FILE_NAME" | tr -d '\r')
    resp=$(api_get_with_status "/management/backups/${clean_name}?backupType=Namespace" "$step_name")
    parse_api_response "$resp"
    st=$(_s1_bk_get_backup_status_from_body "$API_PARSE_RESPONSE_BODY")
    st_lc=$(echo "$st" | tr '[:upper:]' '[:lower:]')
    if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ && "$st_lc" == "completed" ]]; then
        _s1_bk_print_backup_detail_from_body "$API_PARSE_RESPONSE_BODY"
        _s1_record "$step_name" "true" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" ""
        return 0
    fi
    record_failure "$step_name" "$API_PARSE_HTTP_CODE" "backup status: ${st:-Unknown}"
    _s1_record "$step_name" "false" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "backup status: ${st:-Unknown}"
    return 1
}

# -----------------------------------------------------------------------------
# 16. (INT-VLA-081) 백업파일 확인 및 복원 확인
#     16-1. [AT-VLA-S01-034] 복원 요청 (POST)
#     16-2. [AT-VLA-S01-035] 복원 상태 확인 (GET)
#     16-3. [AT-VLA-S01-036] 복원 리소스 확인 (GET) → s1_verify_restored_k8s_resources
# -----------------------------------------------------------------------------
s1_run_schedule_restore_flow() {
    local backup_file_name="$1"

    ((step_count++))
    local step_name="16-1. [AT-VLA-S01-034] 백업파일 확인 및 복원 확인 (post)"
    vl_log_step_begin "$step_name"
    local body_restore
    body_restore=$(SCHEDULE_BACKUP_RESTORE_NAME="$backup_file_name" USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" \
        envsubst < "$TEMPLATE_DIR/schedule_backup_restore.json")
    if call_api_post_with_parsing "/management/restores" "$body_restore" "$step_name"; then
        local post_body="$LAST_RESPONSE_BODY" restore_name_from_post
        if _s1_jq_ok "$post_body"; then
            restore_name_from_post=$(echo "$post_body" | jq -r '.data.restoreName // .data.name // empty' 2>/dev/null)
            [[ -n "$restore_name_from_post" && "$restore_name_from_post" != "null" ]] && export RESTORE_NAME="$restore_name_from_post"
        fi
        _s1_bk_print_restore_create_detail_from_body "$post_body"
        _s1_record "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" ""
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        _s1_record "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        return 1
    fi

    echo ""
    ((step_count++))
    step_name="16-2. [AT-VLA-S01-035] 백업파일 확인 및 복원 확인 (get)"
    vl_log_step_begin "$step_name"
    sleep 5
    local max_retries=3 attempt=0 was_completed=false last_code="" g_status=""
    while :; do
        local g_resp matched_item="" g_status_lower
        g_resp=$(api_get_with_status "/management/restores" "$step_name")
        parse_api_response "$g_resp"
        last_code="$API_PARSE_HTTP_CODE"
        if command -v jq >/dev/null 2>&1; then
            matched_item=$(echo "$API_PARSE_RESPONSE_BODY" | jq -c --arg rn "$RESTORE_NAME" '.data[]? | select(.restoreName==$rn)' 2>/dev/null)
        fi
        g_status=""
        [[ -n "$matched_item" ]] && g_status=$(echo "$matched_item" | jq -r '.status // ""' 2>/dev/null)
        g_status_lower=$(echo "$g_status" | tr '[:upper:]' '[:lower:]')
        if [[ "$last_code" =~ ^(200|201|202)$ && -n "$g_status" && "$g_status_lower" == "completed" ]]; then
            _s1_bk_print_restore_list_item_detail "$matched_item"
            _s1_record "$step_name" "true" "$(end_step_timer "$step_name")" "$last_code" ""
            was_completed=true
            break
        fi
        if (( attempt < max_retries )); then
            ((attempt++))
            echo "  ⏳ 현재 상태: \"${g_status:-Unknown}\" (재확인 ${attempt}/${max_retries} - 30초 대기)"
            sleep 30
            continue
        fi
        break
    done
    if [[ "$was_completed" != true ]]; then
        record_failure "$step_name" "$last_code" "restore status: ${g_status:-Unknown}"
        _s1_record "$step_name" "false" "$(end_step_timer "$step_name")" "$last_code" "restore status: ${g_status:-Unknown}"
        return 1
    fi

    echo ""
    ((step_count++))
    step_name="16-3. [AT-VLA-S01-036] 백업파일 확인 및 복원 확인 (get)"
    vl_log_step_begin "$step_name"
    echo "  ⏳ 복원 리소스(PV/RBAC/Deployment 등) 기동 대기 (20초)..."
    sleep 20
    if s1_verify_restored_k8s_resources; then
        s1_freeze_k8s_resource_ids
        rewrite_resource_id "S1_BACKUP_CYCLE_DONE" "true"
        export S1_BACKUP_CYCLE_DONE="true"
        _s1_record "$step_name" "true" "$(end_step_timer "$step_name")" "200" ""
        return 0
    fi
    record_failure "$step_name" "500" "복원 리소스 확인 실패"
    _s1_record "$step_name" "false" "$(end_step_timer "$step_name")" "500" "복원 리소스 확인 실패"
    return 1
}

# 메인
scenario_1_basic_resources_create() {
    local scenario_name="1. 기본 리소스 생성·배포 및 스케줄 백업/복원"
    start_scenario_common "$scenario_name" "scenario_1_create" "create"
    start_create_scenario_resources "$scenario_name" "bqa-s1"

    viola_tc_report_begin scenario_1 || return $?

    export CONFIGMAP_NAME="$resource_prefix-configmap"
    export SECRET_NAME="$resource_prefix-secret"
    export PV_NAME="$resource_prefix-pv"
    export PVC_NAME="$resource_prefix-pvc"
    export STORAGE_SIZE="20Gi"
    export HOST_PATH="/tmp/senario"
    export SERVICEACCOUNT_NAME="$resource_prefix-sa"
    export ROLE_NAME="$resource_prefix-role"
    export ROLEBINDING_NAME="$resource_prefix-rolebinding"
    export CLUSTERROLEBINDING_NAME="$resource_prefix-clusterrolebinding"
    export CLUSTERROLE_NAME="$resource_prefix-clusterrole"
    export DEPLOYMENT_NAME="$resource_prefix-deployment"
    export REPLICAS="5"
    export APP_LABEL="$resource_prefix-deployment"
    export IMAGE="$IMAGE_A"
    export WORKER_NODE_NAME="$WorkerNodeName"
    export MOUNT_PATH="/tmp/share/senario"
    export RESOURCEQUOTA_NAME="$resource_prefix-quota"
    export POD_LIMIT="4"

    local stage_count=16
    local stage_success_count=0

    # 1. (INT-VLA-001) ConfigMap — [AT-VLA-S01-001] POST / [AT-VLA-S01-002] GET
    _s1_post_get_phase stage_success_count "1" "1.(INT-VLA-001) Configmap 생성 및 환경변수 값 적용" \
        "1-1. [AT-VLA-S01-001] ConfigMap 생성 (POST)" "/namespaces/$NAMESPACE/configmaps" "configmap.json" \
        "CONFIGMAP" "$CONFIGMAP_NAME" "ConfigMap 생성 실패" \
        "1-2. [AT-VLA-S01-002] ConfigMap 확인 (GET)" "/namespaces/$NAMESPACE/configmaps/$CONFIGMAP_NAME" "verify_configmap_from_body" \
        "ConfigMap 생성 및 확인 성공!" "ConfigMap 생성 또는 확인 실패" \
        2 "ConfigMap 확인 대기 중..." 1

    # 2. (INT-VLA-002) Secret — [AT-VLA-S01-003] POST / [AT-VLA-S01-004] GET
    _s1_post_get_phase stage_success_count "2" "2.(INT-VLA-002) secret 생성 및 환경변수 값 적용" \
        "2-1. [AT-VLA-S01-003] Secret 생성 (POST)" "/namespaces/$NAMESPACE/secrets" "k8s_secret.json" \
        "SECRET" "$SECRET_NAME" "Secret 생성 실패" \
        "2-2. [AT-VLA-S01-004] Secret 확인 (GET)" "/namespaces/$NAMESPACE/secrets/$SECRET_NAME" "verify_secret_from_body" \
        "Secret 생성 및 확인 성공!" "Secret 생성 또는 확인 실패" \
        2 "Secret 확인 대기 중..." 1

    # 3. (INT-VLA-003) PVC — [AT-VLA-S01-005] POST
    vl_log_phase_header "3.(INT-VLA-003) pvc 생성"
    ((step_count++))
    local step3_ok=false
    if _s1_do_post "3-1. [AT-VLA-S01-005] PVC 생성 (POST)" \
        "/namespaces/$NAMESPACE/persistentvolumeclaims" "pvc.json" "PVC" "$PVC_NAME" "PVC 생성 실패" 1 1; then
        step3_ok=true
    fi
    _s1_finish_phase stage_success_count "3" "$step3_ok" "PVC 생성 성공!" "PVC 생성 실패"

    # 4. (INT-VLA-004) PV — [AT-VLA-S01-006] POST
    vl_log_phase_header "4.(INT-VLA-004) pv 생성"
    ((step_count++))
    local step4_ok=false
    if _s1_do_post "4-1. [AT-VLA-S01-006] PV 생성 (POST)" \
        "/persistentvolumes" "pv.json" "PV" "$PV_NAME" "PV 생성 실패" 1 1; then
        step4_ok=true
    fi
    _s1_finish_phase stage_success_count "4" "$step4_ok" "PV 생성 성공!" "PV 생성 실패"

    # 5. (INT-VLA-005) PV/PVC Bound — [AT-VLA-S01-007] GET
    vl_log_phase_header "5.(INT-VLA-005) pv/pvc 바운딩 확인"
    ((step_count++))
    local step5_name="5-1. [AT-VLA-S01-007] PV/PVC 바인딩 확인 (GET)"
    vl_log_step_open "$step5_name"
    vl_log_wait "PV/PVC Bound 상태 확인을 위해 20초 대기 중..."
    sleep 20
    start_step_timer "$step5_name"
    local pv_http pvc_http step5_ok=false
    local pv_resp pvc_resp pv_bound_ok=false pvc_bound_ok=false

    pv_resp=$(api_get_with_status "/persistentvolumes/$PV_NAME" "$step5_name")
    parse_api_response "$pv_resp"
    pv_http="$API_PARSE_HTTP_CODE"
    if api_response_body_success "$API_PARSE_RESPONSE_BODY"; then
        evaluate_pv_pvc_bound_from_body "$API_PARSE_RESPONSE_BODY" "pv" 1
        [[ "$VL_BOUND_OK" == true ]] && pv_bound_ok=true
    else
        echo "  ❌ PV GET 실패: HTTP $pv_http"
        record_failure "$step5_name" "$pv_http" "$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.message // empty' 2>/dev/null)"
    fi
    echo ""
    pvc_resp=$(api_get_with_status "/namespaces/$NAMESPACE/persistentvolumeclaims/$PVC_NAME" "$step5_name")
    parse_api_response "$pvc_resp"
    pvc_http="$API_PARSE_HTTP_CODE"
    if api_response_body_success "$API_PARSE_RESPONSE_BODY"; then
        evaluate_pv_pvc_bound_from_body "$API_PARSE_RESPONSE_BODY" "pvc" 1
        [[ "$VL_BOUND_OK" == true ]] && pvc_bound_ok=true
    else
        echo "  ❌ PVC GET 실패: HTTP $pvc_http"
        record_failure "$step5_name" "$pvc_http" "$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.message // empty' 2>/dev/null)"
    fi

    echo ""
    if [[ "$pv_bound_ok" == true && "$pvc_bound_ok" == true ]]; then
        step5_ok=true
        ((success_count++))
        _s1_record "$step5_name" "true" "$(end_step_timer "$step5_name")" "$pv_http" ""
    else
        vl_log_wait "PV/PVC가 아직 Bound되지 않아 10초 더 대기"
        sleep 10
        echo "  🔄 PV/PVC Bound 상태 재확인 중..."
        pv_resp=$(api_get_with_status "/persistentvolumes/$PV_NAME" "$step5_name")
        parse_api_response "$pv_resp"
        pv_http="$API_PARSE_HTTP_CODE"
        evaluate_pv_pvc_bound_from_body "$API_PARSE_RESPONSE_BODY" "pv" 0
        pv_bound_ok="$VL_BOUND_OK"
        pvc_resp=$(api_get_with_status "/namespaces/$NAMESPACE/persistentvolumeclaims/$PVC_NAME" "$step5_name")
        parse_api_response "$pvc_resp"
        pvc_http="$API_PARSE_HTTP_CODE"
        evaluate_pv_pvc_bound_from_body "$API_PARSE_RESPONSE_BODY" "pvc" 0
        pvc_bound_ok="$VL_BOUND_OK"
        if [[ "$pv_bound_ok" == true && "$pvc_bound_ok" == true ]]; then
            step5_ok=true
            ((success_count++))
            _s1_record "$step5_name" "true" "$(end_step_timer "$step5_name")" "$pv_http" ""
        else
            ((failure_count++))
            local step5_err="PV/PVC가 아직 Bound되지 않음 (재확인 실패)" fail_http="$pv_http"
            [[ "$pv_bound_ok" == true ]] && fail_http="$pvc_http"
            record_failure "$step5_name" "$fail_http" "$step5_err"
            _s1_record "$step5_name" "false" "$(end_step_timer "$step5_name")" "$fail_http" "$step5_err"
            echo "  ⚠️  PV/PVC가 아직 Bound되지 않았습니다. (재확인 실패)"
        fi
    fi
    _s1_finish_phase stage_success_count "5" "$step5_ok" "PV/PVC 바운딩 확인 성공!" "PV/PVC 바운딩 확인 실패"

    # 6. (INT-VLA-006) ServiceAccount — [AT-VLA-S01-008] POST / [AT-VLA-S01-009] GET
    _s1_post_get_phase stage_success_count "6" "6.(INT-VLA-006) service account 생성" \
        "6-1. [AT-VLA-S01-008] Service Account 생성 (POST)" "/namespaces/$NAMESPACE/serviceaccounts" "serviceaccount.json" \
        "SERVICEACCOUNT" "$SERVICEACCOUNT_NAME" "ServiceAccount 생성 실패" \
        "6-2. [AT-VLA-S01-009] Service Account 확인 (GET)" "/namespaces/$NAMESPACE/serviceaccounts/$SERVICEACCOUNT_NAME" "verify_serviceaccount_from_body" \
        "Service Account 생성 및 확인 성공!" "Service Account 생성 또는 확인 실패"

    # 7. (INT-VLA-007) Role — [AT-VLA-S01-010] POST / [AT-VLA-S01-011] GET
    _s1_post_get_phase stage_success_count "7" "7.(INT-VLA-007) role 생성" \
        "7-1. [AT-VLA-S01-010] Role 생성 (POST)" "/namespaces/$NAMESPACE/roles" "role.json" \
        "ROLE" "$ROLE_NAME" "Role 생성 실패" \
        "7-2. [AT-VLA-S01-011] Role 확인 (GET)" "/namespaces/$NAMESPACE/roles/$ROLE_NAME" "verify_role_from_body" \
        "Role 생성 및 확인 성공!" "Role 생성 또는 확인 실패"

    # 8. (INT-VLA-008) RoleBinding — [AT-VLA-S01-012] POST / [AT-VLA-S01-013] GET
    _s1_post_get_phase stage_success_count "8" "8.(INT-VLA-008) role binding 생성" \
        "8-1. [AT-VLA-S01-012] Role Binding 생성 (POST)" "/namespaces/$NAMESPACE/rolebindings" "rolebinding.json" \
        "ROLEBINDING" "$ROLEBINDING_NAME" "RoleBinding 생성 실패" \
        "8-2. [AT-VLA-S01-013] Role Binding 확인 (GET)" "/namespaces/$NAMESPACE/rolebindings/$ROLEBINDING_NAME" "verify_rolebinding_from_body" \
        "Role Binding 생성 및 확인 성공!" "Role Binding 생성 또는 확인 실패"

    # 9. (INT-VLA-009) ResourceQuota — [AT-VLA-S01-014] POST/GET
    vl_log_phase_header "9.(INT-VLA-009) 리소스 쿼터 설정"
    local step9_1_ok=false step9_2_ok=false
    ((step_count++))
    if _s1_do_post "9-1. [AT-VLA-S01-014] Resource Quota 생성 (POST)" \
        "/namespaces/$NAMESPACE/resourcequotas" "resourcequota.json" "RESOURCEQUOTA" "$RESOURCEQUOTA_NAME" "ResourceQuota 생성 실패" 1 1; then
        step9_1_ok=true
    fi
    if [[ "$step9_1_ok" == true ]]; then
        ((step_count++))
        if _s1_do_get "9-2. [AT-VLA-S01-014] Resource Quota 확인 (GET)" \
            "/namespaces/$NAMESPACE/resourcequotas/$RESOURCEQUOTA_NAME" "verify_resourcequota_from_body" 1 "" 2 "Resource Quota 확인 대기 중..."; then
            step9_2_ok=true
            ((success_count++))
        fi
    fi
    local step9_ok=false
    [[ "$step9_1_ok" == true && "$step9_2_ok" == true ]] && step9_ok=true
    _s1_finish_phase stage_success_count "9" "$step9_ok" "Resource Quota 설정 성공!" "Resource Quota 설정 또는 확인 실패"

    # 10. (INT-VLA-010) Deployment — [AT-VLA-S01-015] POST / [AT-VLA-S01-016] GET
    vl_log_phase_header "10.(INT-VLA-010) nginx deployment 에 pv, pvc & configmap, secret &serviceaccount 적용 및 배포"
    local step10_1_ok=false step10_2_ok=false
    ((step_count++))
    local deployment_data
    deployment_data=$(envsubst < "$TEMPLATE_DIR/deployment.json")
    deployment_data=$(echo "$deployment_data" | jq '.value.spec.replicas = (.value.spec.replicas | tonumber)' 2>/dev/null || echo "$deployment_data")
    _s1_do_post "10-1. [AT-VLA-S01-015] nginx deployment 생성 (POST)" \
        "/namespaces/$NAMESPACE/deployments" "deployment.json" "DEPLOYMENT" "$DEPLOYMENT_NAME" \
        "Deployment 생성 실패" 1 1 "$deployment_data" && step10_1_ok=true
    if [[ "$step10_1_ok" == true ]]; then
        ((step_count++))
        if _s1_do_get "10-2. [AT-VLA-S01-016] 배포된 Deployment 확인 (GET)" \
            "/namespaces/$NAMESPACE/deployments/$DEPLOYMENT_NAME" "verify_deployment_from_body" 1 "" 2 "Deployment 확인 대기 중..."; then
            step10_2_ok=true
            ((success_count++))
        fi
    fi
    local step10_ok=false
    [[ "$step10_1_ok" == true && "$step10_2_ok" == true ]] && step10_ok=true
    _s1_finish_phase stage_success_count "10" "$step10_ok" "Deployment 생성 및 확인 성공!" "Deployment 생성 또는 확인 실패"

    # 11. (INT-VLA-011) Pod/Quota — [AT-VLA-S01-017][AT-VLA-S01-018] GET
    vl_log_phase_header "11.(INT-VLA-011) nginx deployment 에 리소스 쿼터 확인"
    ((step_count++))
    local step11_name="11-1. [AT-VLA-S01-017][AT-VLA-S01-018] Deployment 파드 및 리소스쿼터 확인 (GET)"
    vl_log_step_open_wait "$step11_name" "pod running을 위해 10초 대기합니다.." 10
    local get11_ok=false http11 body11 step11_fail_msg=""
    local get11_resp
    get11_resp=$(api_get_with_status "/multi-cluster/pods" "$step11_name")
    parse_api_response "$get11_resp"
    http11="$API_PARSE_HTTP_CODE"
    body11="$API_PARSE_RESPONSE_BODY"

    if api_response_body_success "$body11"; then
        local pods deployment_pods deployment_pod_count expected_pod_count
        pods=$(echo "$body11" | jq -r '.data // empty' 2>/dev/null)
        expected_pod_count="$POD_LIMIT"
        if [[ -n "$pods" && "$pods" != "null" ]]; then
            deployment_pods=$(echo "$pods" | jq -r ".[] | select(.owner[]? | contains(\"$DEPLOYMENT_NAME\")) | .name" 2>/dev/null)
            if [[ -n "$deployment_pods" ]]; then
                deployment_pod_count=$(echo "$deployment_pods" | wc -l)
                if [[ "$deployment_pod_count" -eq "$expected_pod_count" ]]; then
                    local all_running=true non_running_list="" pod_name pod_json
                    while IFS= read -r pod_name; do
                        [[ -z "$pod_name" ]] && continue
                        pod_json=$(echo "$pods" | jq -c ".[] | select(.name==\"$pod_name\")" 2>/dev/null)
                        local pod_node pod_status
                        pod_node=$(echo "$pod_json" | jq -r '.nodeName // .spec.nodeName // .node // "N/A"' 2>/dev/null)
                        pod_status=$(echo "$pod_json" | jq -r '.phase // .status // "Unknown"' 2>/dev/null)
                        print_pod_details_simple "$pod_name" "N/A" "-" "$pod_node" "$pod_status"
                        if [[ "$(echo "$pod_status" | tr '[:upper:]' '[:lower:]')" != "running" ]]; then
                            all_running=false
                            non_running_list+="$pod_name:$pod_status"$'\n'
                        fi
                    done <<< "$deployment_pods"
                    if [[ "$all_running" == true ]]; then
                        get11_ok=true
                    else
                        local non_running_count
                        non_running_count=$(echo "$non_running_list" | grep -c . 2>/dev/null || echo 0)
                        step11_fail_msg="파드 상태 오류 - Running 아님: ${non_running_count}개 파드 (상세는 위 단계 11 로그 참조)"
                    fi
                else
                    echo "      ❌ ResourceQuota 제한 위반: 파드 수가 $deployment_pod_count개 (제한: $expected_pod_count개)"
                    step11_fail_msg="ResourceQuota 제한 위반 - 파드 수: $deployment_pod_count개 (제한: $expected_pod_count개)"
                fi
            else
                echo "      ⚠️  $DEPLOYMENT_NAME에서 생성된 파드를 찾을 수 없습니다."
                step11_fail_msg="Deployment에서 생성된 파드를 찾을 수 없습니다"
            fi
        else
            echo "      ⚠️  파드 정보를 찾을 수 없습니다."
            step11_fail_msg="파드 정보를 찾을 수 없습니다"
        fi
    else
        echo "  ❌ GET 실패: HTTP $http11"
        step11_fail_msg=$(echo "$body11" | jq -r '.message // empty' 2>/dev/null)
    fi

    if [[ "$get11_ok" == true ]]; then
        _s1_record "$step11_name" "true" "$(end_step_timer "$step11_name")" "$http11" ""
        ((success_count++))
    else
        if [[ -n "$step11_fail_msg" ]]; then
            record_failure "$step11_name" "$http11" "$step11_fail_msg"
            if api_response_body_success "$body11"; then
                ((failure_count++))
            fi
            echo "  ❌ $step11_name 실패"
        else
            record_failure "$step11_name" "$http11" "$(echo "$body11" | jq -r '.message // empty' 2>/dev/null)"
            echo "  ❌ $step11_name 실패"
        fi
        _s1_record "$step11_name" "false" "$(end_step_timer "$step11_name")" "$http11" "$body11"
    fi
    _s1_finish_phase stage_success_count "11" "$get11_ok" "리소스 쿼터 및 파드 확인 성공!" "리소스 쿼터 또는 파드 확인 실패"

    # 12. (INT-VLA-019) ClusterRole — [AT-VLA-S01-025] POST / [AT-VLA-S01-026] GET
    _s1_post_get_phase stage_success_count "12" "12.(INT-VLA-019) cluster role 생성" \
        "12-1. [AT-VLA-S01-025] Cluster Role 생성 (POST)" "/clusterroles" "clusterrole.json" \
        "CLUSTERROLE" "$CLUSTERROLE_NAME" "ClusterRole 생성 실패" \
        "12-2. [AT-VLA-S01-026] Cluster Role 확인 (GET)" "/clusterroles/$CLUSTERROLE_NAME" "verify_clusterrole_from_body" \
        "Cluster Role 생성 및 확인 성공!" "Cluster Role 생성 또는 확인 실패"

    # 13. (INT-VLA-020) ClusterRoleBinding — [AT-VLA-S01-027] POST / [AT-VLA-S01-028] GET
    _s1_post_get_phase stage_success_count "13" "13.(INT-VLA-020) cluster role binding 생성" \
        "13-1. [AT-VLA-S01-027] Cluster Role Binding 생성 (POST)" "/clusterrolebindings" "clusterrolebinding.json" \
        "CLUSTERROLEBINDING" "$CLUSTERROLEBINDING_NAME" "ClusterRoleBinding 생성 실패" \
        "13-2. [AT-VLA-S01-028] Cluster Role Binding 확인 (GET)" "/clusterrolebindings/$CLUSTERROLEBINDING_NAME" "verify_clusterrolebinding_from_body" \
        "Cluster Role Binding 생성 및 확인 성공!" "Cluster Role Binding 생성 또는 확인 실패" \
        0 "" 0 "" 1

    # 14. (INT-VLA-080) 스케줄 백업 — [AT-VLA-S01-030][AT-VLA-S01-031][AT-VLA-S01-032]
    vl_log_phase_header "14.(INT-VLA-080) 스케줄 백업 생성 및 백업 파일 확인"
    echo ""
    export S1_SCHEDULE_BACKUP_NAME="${resource_prefix}-schedule"
    export S1_SCHEDULE_WAIT_SECS="${S1_SCHEDULE_WAIT_SECS:-200}"
    s1_freeze_k8s_resource_ids
    local stage14_ok=false
    if s1_run_schedule_backup_flow "$S1_SCHEDULE_BACKUP_NAME" "$S1_SCHEDULE_WAIT_SECS"; then
        stage14_ok=true
        ((stage_success_count++))
        vl_log_phase_pass "14" "스케줄 백업 생성 및 파일 확인 성공!"
    else
        ((failure_count++))
        vl_log_phase_fail "14" "스케줄 백업 생성 또는 파일 확인 실패"
    fi
    vl_log_phase_sep

    # 15. 백업 후 K8s 삭제 (TC 없음)
    vl_log_phase_header "15. 백업 확인 후 K8s 리소스 삭제 (1~13단계 생성분)"
    echo ""
    local stage15_ok=false
    if [[ "$stage14_ok" == true ]]; then
        if s1_run_delete_k8s_after_backup_stage; then
            stage15_ok=true
            ((stage_success_count++))
            vl_log_phase_pass "15" "기존 K8s 리소스 삭제 성공!"
        else
            ((failure_count++))
            vl_log_phase_fail "15" "기존 K8s 리소스 삭제 실패"
        fi
        vl_log_phase_sep
    else
        _s1_skip_phase "15" "15. 백업 확인 후 K8s 리소스 삭제 (1~13단계 생성분)" "14단계 실패로 건너뜀"
    fi

    # 16. (INT-VLA-081) 복원 — [AT-VLA-S01-034][AT-VLA-S01-035][AT-VLA-S01-036]
    vl_log_phase_header "16.(INT-VLA-081) 백업파일 확인 및 복원 확인"
    echo ""
    if [[ "$stage14_ok" == true && "$stage15_ok" == true && -n "${S1_SCHEDULE_BACKUP_FILE_NAME:-}" ]]; then
        if s1_run_schedule_restore_flow "$S1_SCHEDULE_BACKUP_FILE_NAME"; then
            ((stage_success_count++))
            vl_log_phase_pass "16" "백업파일 확인 및 복원 확인 성공!"
        else
            ((failure_count++))
            vl_log_phase_fail "16" "백업파일 확인 및 복원 확인 실패"
        fi
        vl_log_phase_sep
    else
        local step16_skip_msg="14·15단계 실패 또는 백업 파일 미확인"
        if [[ "$stage14_ok" != true ]]; then
            step16_skip_msg="14단계 실패로 건너뜀"
        elif [[ "$stage15_ok" != true ]]; then
            step16_skip_msg="15단계 실패로 건너뜀"
        elif [[ -z "${S1_SCHEDULE_BACKUP_FILE_NAME:-}" ]]; then
            step16_skip_msg="백업 파일 미확인"
        fi
        _s1_skip_phase "16" "16.(INT-VLA-081) 백업파일 확인 및 복원 확인" "$step16_skip_msg"
    fi

    local duration
    duration=$(end_scenario_timer "$scenario_name")
    local stage_failure_count=$((stage_count - stage_success_count))

    echo ""
    ui_divider thin "${VL_LOG_PHASE_DIVIDER_WIDTH:-100}"
    _s1_print_created_resources_summary

    print_scenario_result "$scenario_name" "$duration" "$stage_count" "$stage_success_count" "$stage_failure_count"

    local _success=0
    [[ $stage_failure_count -eq 0 ]] && _success=1

    viola_tc_report_finish
    finish_scenario_with_logging "$scenario_name" "$_success" 0
}
