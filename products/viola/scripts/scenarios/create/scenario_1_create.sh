#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 1: 기본 리소스 생성 및 배포 자동화
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

s1_record_step_result() {
    if declare -f _vl_log_orig_record_step_result >/dev/null 2>&1; then
        _vl_log_orig_record_step_result "$@"
    else
        record_step_result "$@"
    fi
    local step_name="$1"
    local success="$2"
    if [[ "$success" == "true" ]]; then
        vl_log_step_pass "$step_name"
    elif [[ "$success" == "false" ]]; then
        vl_log_step_fail "$step_name" "${4:-}" "${5:-}"
    fi
}

_s1_ts() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

_s1_norm_err() {
    local msg="$1" default="$2"
    if [[ -z "$msg" || "$msg" == "null" ]]; then
        echo "$default"
    else
        echo "$msg"
    fi
}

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

# POST 단계 — 반환 0=성공
# $8: bump_success (1=success_count++), $9: bump_failure (1=failure_count++ on fail)
_s1_do_post() {
    local step_name="$1" endpoint="$2" template="$3"
    local resource_type="$4" resource_name="$5" default_err="$6"
    local bump_success="${7:-0}" bump_failure="${8:-1}"

    vl_log_step_begin "$step_name"
    local payload
    payload=$(envsubst < "$TEMPLATE_DIR/$template")
    local ts
    ts=$(_s1_ts)
    local http_code="" err_msg="" ok=false

    if call_api_post_with_parsing "$endpoint" "$payload" "$step_name" "$resource_type" "$resource_name"; then
        ok=true
        http_code="$LAST_HTTP_CODE"
        s1_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
        [[ "$bump_success" == "1" ]] && ((success_count++))
        return 0
    fi

    http_code="$LAST_FAILURE_HTTP_CODE"
    err_msg=$(_s1_norm_err "$LAST_FAILURE_MESSAGE" "$default_err")
    [[ "$bump_failure" == "1" ]] && ((failure_count++))
    record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$err_msg"
    s1_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "${LAST_RESPONSE_BODY:-$err_msg}" "$ts"
    return 1
}

# GET + verify 콜백 — S1_GET_* 전역 설정
# $4: bump_failure, $5: failure_step, $6: wait_secs, $7: wait_msg
_s1_do_get() {
    local step_name="$1" endpoint="$2" verify_fn="$3"
    local bump_failure="${4:-0}" failure_step="${5:-}"
    local wait_secs="${6:-0}" wait_msg="${7:-확인 대기 중...}"
    [[ -z "$failure_step" ]] && failure_step="$step_name"

    S1_GET_OK=false
    S1_GET_HTTP_CODE=""
    S1_GET_BODY=""

    if [[ "$wait_secs" -gt 0 ]]; then
        vl_log_step_open_wait "$step_name" "$wait_msg" "$wait_secs"
    else
        vl_log_step_begin "$step_name"
    fi

    local ts
    ts=$(_s1_ts)
    local get_response
    get_response=$(api_get_with_status "$endpoint" "$step_name")
    parse_api_response "$get_response"
    S1_GET_HTTP_CODE="$API_PARSE_HTTP_CODE"
    S1_GET_BODY="$API_PARSE_RESPONSE_BODY"

    if api_response_body_success "$S1_GET_BODY"; then
        if "$verify_fn" "$S1_GET_BODY"; then
            S1_GET_OK=true
            s1_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$S1_GET_HTTP_CODE" "" "$ts"
            return 0
        fi
    else
        echo "  ❌ GET 실패: HTTP $S1_GET_HTTP_CODE"
    fi

    local err_msg
    err_msg=$(echo "$S1_GET_BODY" | jq -r '.message // empty' 2>/dev/null)
    [[ -z "$err_msg" ]] && err_msg="$S1_GET_BODY"
    record_failure "$failure_step" "$S1_GET_HTTP_CODE" "$err_msg"
    [[ "$bump_failure" == "1" ]] && ((failure_count++))
    s1_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$S1_GET_HTTP_CODE" "$S1_GET_BODY" "$ts"
    return 1
}

# POST+GET 페이즈 (타입 B: GET 실패 시 failure_count++, 타입 C: GET 실패 시 failure_count 없음)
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
    local shared_ts
    shared_ts=$(_s1_ts)

    vl_log_step_begin "$post_step"
    local payload http_code err_msg
    payload=$(envsubst < "$TEMPLATE_DIR/$post_template")
    if call_api_post_with_parsing "$post_endpoint" "$payload" "$post_step" "$post_rtype" "$post_rname"; then
        post_ok=true
        http_code="$LAST_HTTP_CODE"
        s1_record_step_result "$post_step" "true" "$(end_step_timer "$post_step")" "$http_code" "" "$shared_ts"
    else
        http_code="$LAST_FAILURE_HTTP_CODE"
        err_msg=$(_s1_norm_err "$LAST_FAILURE_MESSAGE" "$post_err")
        ((failure_count++))
        record_failure "$post_step" "$LAST_FAILURE_HTTP_CODE" "$err_msg"
        s1_record_step_result "$post_step" "false" "$(end_step_timer "$post_step")" "$http_code" "$err_msg" "$shared_ts"
    fi

    echo ""
    if [[ "$get_wait" -gt 0 ]]; then
        vl_log_step_open_wait "$get_step" "$get_wait_msg" "$get_wait"
    else
        [[ "$get_count_step" == "1" ]] && ((step_count++))
        vl_log_step_begin "$get_step"
    fi
    [[ "$get_count_step" == "1" && "$get_wait" -gt 0 ]] && ((step_count++))

    local get_response
    get_response=$(api_get_with_status "$get_endpoint" "$get_step")
    parse_api_response "$get_response"
    local get_http="$API_PARSE_HTTP_CODE" get_body="$API_PARSE_RESPONSE_BODY"

    if api_response_body_success "$get_body"; then
        echo ""
        if "$get_verify_fn" "$get_body"; then
            get_ok=true
            local rec_http="$get_http" rec_ts
            rec_ts=$(_s1_ts)
            [[ "$get_bump_failure" == "0" ]] && rec_http="200"
            [[ "$get_bump_failure" == "1" ]] && rec_ts="$shared_ts"
            s1_record_step_result "$get_step" "true" "$(end_step_timer "$get_step")" "$rec_http" "" "$rec_ts"
        fi
    else
        echo "  ❌ GET 실패: HTTP $get_http"
    fi

    if [[ "$get_ok" != true ]]; then
        local gerr rec_ts
        gerr=$(echo "$get_body" | jq -r '.message // empty' 2>/dev/null)
        local fail_name="${get_failure_step:-$get_step}"
        [[ "$phase_num" == "1" || "$phase_num" == "2" ]] && fail_name="${get_step} (GET)"
        record_failure "$fail_name" "$get_http" "$gerr"
        [[ "$get_bump_failure" == "1" ]] && ((failure_count++))
        rec_ts=$(_s1_ts)
        [[ "$get_bump_failure" == "1" ]] && rec_ts="$shared_ts"
        s1_record_step_result "$get_step" "false" "$(end_step_timer "$get_step")" "$get_http" "$get_body" "$rec_ts"
    fi

    if [[ "$post_ok" == true && "$get_ok" == true ]]; then
        ((success_count++))
    fi

    local phase_ok=false
    [[ "$post_ok" == true && "$get_ok" == true ]] && phase_ok=true
    _s1_finish_phase "$1" "$phase_num" "$phase_ok" "$pass_msg" "$fail_msg"
}

TEMPLATE_DIR="$PROJECT_ROOT/templates/s1"

# =============================================================================
# 14~16단계: 스케줄 백업·복원 (templates/s1/schedule_backup*.json)
# - 삭제: scripts/scenarios/delete/scenario_1_delete.sh (delete_backup_* 함수)
# =============================================================================

# -----------------------------------------------------------------------------
# 응답 파싱/출력
# -----------------------------------------------------------------------------
_s1_bk_get_backup_status_from_body() {
    local body="$1"
    if command -v jq >/dev/null 2>&1 && echo "$body" | jq -e . >/dev/null 2>&1; then
        echo "$body" | jq -r '
            .data.backupDetail.status //
            .data.status //
            .status //
            .data.backup.status //
            .data.backupDetailList[0].status //
            "-"' 2>/dev/null
        return 0
    fi
    echo ""
}

_s1_bk_print_backup_detail_from_body() {
    local body="$1"
    if ! command -v jq >/dev/null 2>&1 || ! echo "$body" | jq -e . >/dev/null 2>&1; then
        echo "$body"
        return 0
    fi
    echo "  🧾 Backup Name: \"$(echo "$body" | jq -r '.data.backupDetail.name // "-"' 2>/dev/null)\""
    echo "  📍 Status: \"$(echo "$body" | jq -r '.data.backupDetail.status // "-"' 2>/dev/null)\""
    echo "  📦 Type: \"$(echo "$body" | jq -r '.data.backupDetail.type // "-"' 2>/dev/null)\""
    echo "  🎯 Targets: $(echo "$body" | jq -r '[.data.backupDetail.target[]?] | join(", ")' 2>/dev/null)"
}

_s1_bk_print_restore_create_detail_from_body() {
    local body="$1"
    if ! command -v jq >/dev/null 2>&1 || ! echo "$body" | jq -e . >/dev/null 2>&1; then
        echo "$body"
        return 0
    fi
    echo ""
    echo "    📄 restoreName: \"$(echo "$body" | jq -r '.data.restoreName // .data.name // "-"' 2>/dev/null)\""
    echo "    🎯 target: \"$(echo "$body" | jq -r '.data.target | if type=="array" then join(", ") else tostring end // "-"' 2>/dev/null)\""
}

_s1_bk_print_restore_list_item_detail() {
    local item_json="$1"
    if ! command -v jq >/dev/null 2>&1 || ! echo "$item_json" | jq -e . >/dev/null 2>&1; then
        echo "$item_json"
        return 0
    fi
    echo "  📄 restoreName: \"$(echo "$item_json" | jq -r '.restoreName // "-"' 2>/dev/null)\""
    echo "  📍 status: \"$(echo "$item_json" | jq -r '.status // "-"' 2>/dev/null)\""
}

# -----------------------------------------------------------------------------
# 15단계: 백업 확인 후 1~13단계에서 생성한 K8s 리소스 삭제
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
    local ok=true
    local sub=0
    for resource_info in "${resources[@]}"; do
        local resource_type="${resource_info%%:*}"
        local resource_name="${resource_info##*:}"
        ((sub++))
        ((step_count++))
        local step_name="15-${sub}. ${resource_type} 삭제 (delete)"
        vl_log_step_begin "$step_name"

        if [[ -z "$resource_name" ]]; then
            record_failure "$step_name" "422" "리소스 이름이 정의되지 않음"
            s1_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "422" "리소스 이름 미정의" "$(_s1_ts)"
            echo "  ❌ $resource_type: 이름이 정의되지 않음"
            ok=false
            echo ""
            continue
        fi

        local api_endpoint
        api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
        if [[ -z "$api_endpoint" ]]; then
            record_failure "$step_name" "422" "지원하지 않는 리소스 타입"
            s1_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "422" "지원하지 않는 리소스 타입" "$(_s1_ts)"
            echo "  ❌ 지원하지 않는 리소스 타입: $resource_type"
            ok=false
            echo ""
            continue
        fi

        local check_response
        check_response=$(api_get_with_status "$api_endpoint" "$resource_type 존재 확인")
        parse_api_response "$check_response"
        local check_success
        check_success=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.success // empty' 2>/dev/null)

        if [[ "$check_success" == "true" ]]; then
            echo "  🗑️ $resource_type 삭제 중: $resource_name"
            if delete_single_resource "$resource_type" "$resource_name"; then
                s1_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-200}" "" "$(_s1_ts)"
            else
                record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
                s1_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(_s1_ts)"
                echo "  ❌ $step_name 실패"
                ok=false
            fi
        else
            local error_message
            error_message=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.message // empty' 2>/dev/null)
            [[ -z "$error_message" || "$error_message" == "null" ]] && error_message="$resource_type가 존재하지 않음"
            record_failure "$step_name" "$API_PARSE_HTTP_CODE" "$error_message"
            s1_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "$error_message" "$(_s1_ts)"
            echo "  ❌ $resource_type가 존재하지 않음: $resource_name"
            ok=false
        fi
        echo ""
    done
    [[ "$ok" == true ]]
}

# -----------------------------------------------------------------------------
# 복원 후 핵심 리소스 GET 확인
# -----------------------------------------------------------------------------
s1_verify_restored_k8s_resources() {
    local ok=true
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
    for item in "${checks[@]}"; do
        local label="${item%%:*}"
        local name="${item##*:}"
        if [[ -z "$name" ]]; then
            echo "  ❌ $label 복원 확인 실패: 이름 미정의"
            ok=false
            continue
        fi
        local endpoint
        endpoint=$(get_delete_endpoint "$label" "$name") || true
        if [[ -z "$endpoint" ]]; then
            echo "  ❌ $label 복원 확인 실패: 지원하지 않는 리소스 타입"
            ok=false
            continue
        fi
        local resp
        resp=$(api_get_with_status "$endpoint" "복원 리소스 확인 ($label)")
        parse_api_response "$resp"
        local success
        success=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.success // empty' 2>/dev/null)
        if [[ "$API_PARSE_HTTP_CODE" == "200" && "$success" == "true" ]]; then
            echo "  ✅ $label 복원 확인: $name"
        else
            echo "  ❌ $label 복원 확인 실패: $name"
            ok=false
        fi
    done
    [[ "$ok" == true ]]
}

# -----------------------------------------------------------------------------
# 14단계: 스케줄 백업 생성·대기·백업 파일 확인
# -----------------------------------------------------------------------------
s1_run_schedule_backup_flow() {
    local schedule_name="$1"
    local wait_secs="${2:-200}"
    local stage_ok=true

    ((step_count++))
    local step_name="14-1. [AT-VLA-S01-030] 스케줄 백업 생성 (post)"
    vl_log_step_begin "$step_name"
    local schedule_ahead_min="${S1_SCHEDULE_AHEAD_MIN:-3}"
    local next_min
    next_min=$(date -d "+${schedule_ahead_min} minutes" +%M 2>/dev/null)
    if [[ -z "$next_min" ]]; then
        local now_min=$((10#$(date +%M)))
        next_min=$(( (now_min + schedule_ahead_min + 1) % 60 ))
    fi
    # cron 분 필드: 1~9는 01~09가 아닌 1~9로 전달
    next_min=$((10#${next_min}))

    local backup_schedule="${next_min} * * * *"
    local body_sch
    body_sch=$(SCHEDULE_BACKUP_NAME="$schedule_name" NAMESPACE="$NAMESPACE" BACKUP_SCHEDULE="$backup_schedule" \
        envsubst < "$TEMPLATE_DIR/schedule_backup.json")
    if call_api_post_with_parsing "/management/backup-schedules" "$body_sch" "$step_name" "S1_SCHEDULE_BACKUP_NAME" "$schedule_name"; then
        rewrite_resource_id "S1_SCHEDULE_BACKUP_NAME" "$schedule_name"
        s1_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(_s1_ts)"
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        s1_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(_s1_ts)"
        stage_ok=false
    fi

    echo ""
    [[ "$stage_ok" != true ]] && return 1

    ((step_count++))
    step_name="14-2. [AT-VLA-S01-031] 스케줄 백업 확인 (get)"
    vl_log_step_begin "$step_name"
    sleep 3
    local sch_resp
    sch_resp=$(api_get_with_status "/management/backup-schedules" "$step_name")
    parse_api_response "$sch_resp"
    local sch_item
    sch_item=$(echo "$API_PARSE_RESPONSE_BODY" | jq -c --arg n "$schedule_name" '.data.scheduleList[]? | select(.name==$n)' 2>/dev/null)
    [[ -z "$sch_item" || "$sch_item" == "null" ]] && \
        sch_item=$(echo "$API_PARSE_RESPONSE_BODY" | jq -c --arg n "$schedule_name" '.data[]? | select(.name==$n)' 2>/dev/null)
    local f_status
    f_status=$(echo "$sch_item" | jq -r '.status // "-"' 2>/dev/null)
    local status_lc
    status_lc=$(echo "$f_status" | tr '[:upper:]' '[:lower:]')
    if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ && -n "$sch_item" && "$status_lc" == "enabled" ]]; then
        s1_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "" "$(_s1_ts)"
    else
        record_failure "$step_name" "$API_PARSE_HTTP_CODE" "schedule status: ${f_status:-Unknown}"
        s1_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "status: ${f_status:-Unknown}" "$(_s1_ts)"
        return 1
    fi

    echo ""
    ((step_count++))
    step_name="14-3. 스케줄 실행 대기 ${wait_secs}초 (wait)"
    vl_log_step_open_wait "$step_name" "${wait_secs}초 대기합니다.." "$wait_secs"
    s1_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$(_s1_ts)"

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
        if [[ -n "$found_name" && "$found_name" != "null" ]]; then
            break
        fi
        ((find_attempt++))
        echo "  >> 스케줄 백업 파일 대기중... (${find_attempt}/${max_find_attempts})"
        sleep 20
    done
    if [[ -z "$found_name" || "$found_name" == "null" ]]; then
        record_failure "$step_name" "$API_PARSE_HTTP_CODE" "스케줄 백업 파일 미발견"
        s1_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "schedule backup not found" "$(_s1_ts)"
        return 1
    fi
    export S1_SCHEDULE_BACKUP_FILE_NAME="$found_name"
    rewrite_resource_id "S1_SCHEDULE_BACKUP_FILE_NAME" "$S1_SCHEDULE_BACKUP_FILE_NAME"
    printf "  ✅ 스케줄 백업 파일 발견: %s\n" "$S1_SCHEDULE_BACKUP_FILE_NAME"

    local clean_name
    clean_name=$(echo "$S1_SCHEDULE_BACKUP_FILE_NAME" | tr -d '\r')
    local endpoint="/management/backups/${clean_name}?backupType=Namespace"
    local resp
    resp=$(api_get_with_status "$endpoint" "$step_name")
    parse_api_response "$resp"
    local st
    st=$(_s1_bk_get_backup_status_from_body "$API_PARSE_RESPONSE_BODY")
    local st_lc
    st_lc=$(echo "$st" | tr '[:upper:]' '[:lower:]')
    if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ && "$st_lc" == "completed" ]]; then
        _s1_bk_print_backup_detail_from_body "$API_PARSE_RESPONSE_BODY"
        s1_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "" "$(_s1_ts)"
        return 0
    fi
    record_failure "$step_name" "$API_PARSE_HTTP_CODE" "backup status: ${st:-Unknown}"
    s1_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "backup status: ${st:-Unknown}" "$(_s1_ts)"
    return 1
}

# -----------------------------------------------------------------------------
# 16단계: 스케줄 백업 파일로 네임스페이스 복원 (15단계에서 리소스 삭제 완료 후 호출)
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
        local post_body="$LAST_RESPONSE_BODY"
        if command -v jq >/dev/null 2>&1 && echo "$post_body" | jq -e . >/dev/null 2>&1; then
            local restore_name_from_post
            restore_name_from_post=$(echo "$post_body" | jq -r '.data.restoreName // .data.name // empty' 2>/dev/null)
            [[ -n "$restore_name_from_post" && "$restore_name_from_post" != "null" ]] && export RESTORE_NAME="$restore_name_from_post"
        fi
        _s1_bk_print_restore_create_detail_from_body "$post_body"
        s1_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(_s1_ts)"
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        s1_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(_s1_ts)"
        return 1
    fi

    echo ""
    ((step_count++))
    step_name="16-2. [AT-VLA-S01-035] 백업파일 확인 및 복원 확인 (get)"
    vl_log_step_begin "$step_name"
    sleep 5
    local max_retries=3 attempt=0 was_completed=false last_code="" last_body="" g_status=""
    while :; do
        local g_resp
        g_resp=$(api_get_with_status "/management/restores" "$step_name")
        parse_api_response "$g_resp"
        last_code="$API_PARSE_HTTP_CODE"
        last_body="$API_PARSE_RESPONSE_BODY"
        local matched_item=""
        if command -v jq >/dev/null 2>&1; then
            matched_item=$(echo "$last_body" | jq -c --arg rn "$RESTORE_NAME" '.data[]? | select(.restoreName==$rn)' 2>/dev/null)
        fi
        g_status=""
        [[ -n "$matched_item" ]] && g_status=$(echo "$matched_item" | jq -r '.status // ""' 2>/dev/null)
        local g_status_lower
        g_status_lower=$(echo "$g_status" | tr '[:upper:]' '[:lower:]')
        if [[ "$last_code" =~ ^(200|201|202)$ && -n "$g_status" && "$g_status_lower" == "completed" ]]; then
            _s1_bk_print_restore_list_item_detail "$matched_item"
            s1_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$last_code" "" "$(_s1_ts)"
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
        s1_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$last_code" "restore status: ${g_status:-Unknown}" "$(_s1_ts)"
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
        s1_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$(_s1_ts)"
        return 0
    fi
    record_failure "$step_name" "500" "복원 리소스 확인 실패"
    s1_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "500" "복원 리소스 확인 실패" "$(_s1_ts)"
    return 1
}

# =============================================================================
# 기본 리소스 생성 및 배포 자동화 시나리오
# =============================================================================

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

    # 1. ConfigMap
    _s1_post_get_phase stage_success_count "1" "1.(INT-VLA-001) Configmap 생성 및 환경변수 값 적용" \
        "1-1. [AT-VLA-S01-001] ConfigMap 생성 (POST)" "/namespaces/$NAMESPACE/configmaps" "configmap.json" \
        "CONFIGMAP" "$CONFIGMAP_NAME" "ConfigMap 생성 실패" \
        "1-2. [AT-VLA-S01-002] ConfigMap 확인 (GET)" "/namespaces/$NAMESPACE/configmaps/$CONFIGMAP_NAME" "verify_configmap_from_body" \
        "ConfigMap 생성 및 확인 성공!" "ConfigMap 생성 또는 확인 실패" \
        2 "ConfigMap 확인 대기 중..." 1

    # 2. Secret
    _s1_post_get_phase stage_success_count "2" "2.(INT-VLA-002) secret 생성 및 환경변수 값 적용" \
        "2-1. [AT-VLA-S01-003] Secret 생성 (POST)" "/namespaces/$NAMESPACE/secrets" "k8s_secret.json" \
        "SECRET" "$SECRET_NAME" "Secret 생성 실패" \
        "2-2. [AT-VLA-S01-004] Secret 확인 (GET)" "/namespaces/$NAMESPACE/secrets/$SECRET_NAME" "verify_secret_from_body" \
        "Secret 생성 및 확인 성공!" "Secret 생성 또는 확인 실패" \
        2 "Secret 확인 대기 중..." 1

    # 3. PVC
    vl_log_phase_header "3.(INT-VLA-003) pvc 생성"
    ((step_count++))
    local step3_ok=false
    if _s1_do_post "3-1. [AT-VLA-S01-005] PVC 생성 (POST)" \
        "/namespaces/$NAMESPACE/persistentvolumeclaims" "pvc.json" "PVC" "$PVC_NAME" "PVC 생성 실패" 1 1; then
        step3_ok=true
    fi
    _s1_finish_phase stage_success_count "3" "$step3_ok" "PVC 생성 성공!" "PVC 생성 실패"

    # 4. PV
    vl_log_phase_header "4.(INT-VLA-004) pv 생성"
    ((step_count++))
    local step4_ok=false
    if _s1_do_post "4-1. [AT-VLA-S01-006] PV 생성 (POST)" \
        "/persistentvolumes" "pv.json" "PV" "$PV_NAME" "PV 생성 실패" 1 1; then
        step4_ok=true
    fi
    _s1_finish_phase stage_success_count "4" "$step4_ok" "PV 생성 성공!" "PV 생성 실패"

    # 5. PV/PVC Bound
    vl_log_phase_header "5.(INT-VLA-005) pv/pvc 바운딩 확인"
    ((step_count++))
    local step5_name="5-1. [AT-VLA-S01-007] PV/PVC 바인딩 확인 (GET)"
    vl_log_step_open "$step5_name"
    vl_log_wait "PV/PVC Bound 상태 확인을 위해 20초 대기 중..."
    echo "    -> PV와 PVC가 서로 연결되는데 시간이 필요합니다."
    sleep 20
    start_step_timer "$step5_name"
    local step5_ts pv_http pvc_http step5_ok=false
    step5_ts=$(_s1_ts)
    export VL_LOG_AUTO_STEP_PASS=0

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
        s1_record_step_result "$step5_name" "true" "$(end_step_timer "$step5_name")" "$pv_http" "" "$step5_ts"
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
            s1_record_step_result "$step5_name" "true" "$(end_step_timer "$step5_name")" "$pv_http" "" "$step5_ts"
        else
            ((failure_count++))
            local step5_err="PV/PVC가 아직 Bound되지 않음 (재확인 실패)" fail_http="$pv_http"
            [[ "$pv_bound_ok" != true ]] && fail_http="$pv_http" || fail_http="$pvc_http"
            record_failure "$step5_name" "$fail_http" "$step5_err"
            s1_record_step_result "$step5_name" "false" "$(end_step_timer "$step5_name")" "$fail_http" "$step5_err" "$step5_ts"
            echo "  ⚠️  PV/PVC가 아직 Bound되지 않았습니다. (재확인 실패)"
        fi
    fi
    unset VL_LOG_AUTO_STEP_PASS
    _s1_finish_phase stage_success_count "5" "$step5_ok" "PV/PVC 바운딩 확인 성공!" "PV/PVC 바운딩 확인 실패"

    # 6. ServiceAccount
    _s1_post_get_phase stage_success_count "6" "6.(INT-VLA-006) service account 생성" \
        "6-1. [AT-VLA-S01-008] Service Account 생성 (POST)" "/namespaces/$NAMESPACE/serviceaccounts" "serviceaccount.json" \
        "SERVICEACCOUNT" "$SERVICEACCOUNT_NAME" "ServiceAccount 생성 실패" \
        "6-2. [AT-VLA-S01-009] Service Account 확인 (GET)" "/namespaces/$NAMESPACE/serviceaccounts/$SERVICEACCOUNT_NAME" "verify_serviceaccount_from_body" \
        "Service Account 생성 및 확인 성공!" "Service Account 생성 또는 확인 실패"

    # 7. Role
    _s1_post_get_phase stage_success_count "7" "7.(INT-VLA-007) role 생성" \
        "7-1. [AT-VLA-S01-010] Role 생성 (POST)" "/namespaces/$NAMESPACE/roles" "role.json" \
        "ROLE" "$ROLE_NAME" "Role 생성 실패" \
        "7-2. [AT-VLA-S01-011] Role 확인 (GET)" "/namespaces/$NAMESPACE/roles/$ROLE_NAME" "verify_role_from_body" \
        "Role 생성 및 확인 성공!" "Role 생성 또는 확인 실패"

    # 8. RoleBinding
    _s1_post_get_phase stage_success_count "8" "8.(INT-VLA-008) role binding 생성" \
        "8-1. [AT-VLA-S01-012] Role Binding 생성 (POST)" "/namespaces/$NAMESPACE/rolebindings" "rolebinding.json" \
        "ROLEBINDING" "$ROLEBINDING_NAME" "RoleBinding 생성 실패" \
        "8-2. [AT-VLA-S01-013] Role Binding 확인 (GET)" "/namespaces/$NAMESPACE/rolebindings/$ROLEBINDING_NAME" "verify_rolebinding_from_body" \
        "Role Binding 생성 및 확인 성공!" "Role Binding 생성 또는 확인 실패"

    # 9. ResourceQuota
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

    # 10. Deployment
    vl_log_phase_header "10.(INT-VLA-010) nginx deployment 에 pv, pvc & configmap, secret &serviceaccount 적용 및 배포"
    local step10_1_ok=false step10_2_ok=false
    ((step_count++))
    vl_log_step_begin "10-1. [AT-VLA-S01-015] nginx deployment 생성 (POST)"
    local deployment_data ts10 http10
    deployment_data=$(envsubst < "$TEMPLATE_DIR/deployment.json")
    deployment_data=$(echo "$deployment_data" | jq '.value.spec.replicas = (.value.spec.replicas | tonumber)' 2>/dev/null || echo "$deployment_data")
    ts10=$(_s1_ts)
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/deployments" "$deployment_data" \
        "10-1. [AT-VLA-S01-015] nginx deployment 생성 (POST)" "DEPLOYMENT" "$DEPLOYMENT_NAME"; then
        step10_1_ok=true
        ((success_count++))
        http10="$LAST_HTTP_CODE"
        s1_record_step_result "10-1. [AT-VLA-S01-015] nginx deployment 생성 (POST)" "true" \
            "$(end_step_timer "10-1. [AT-VLA-S01-015] nginx deployment 생성 (POST)")" "$http10" "" "$ts10"
    else
        ((failure_count++))
        http10="$LAST_FAILURE_HTTP_CODE"
        local err10
        err10=$(_s1_norm_err "$LAST_FAILURE_MESSAGE" "Deployment 생성 실패")
        record_failure "10-1. [AT-VLA-S01-015] nginx deployment 생성 (POST)" "$LAST_FAILURE_HTTP_CODE" "$err10"
        s1_record_step_result "10-1. [AT-VLA-S01-015] nginx deployment 생성 (POST)" "false" \
            "$(end_step_timer "10-1. [AT-VLA-S01-015] nginx deployment 생성 (POST)")" "$http10" "${LAST_RESPONSE_BODY:-$err10}" "$ts10"
    fi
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

    # 11. Pod / Quota check
    vl_log_phase_header "11.(INT-VLA-011) nginx deployment 에 리소스 쿼터 확인"
    ((step_count++))
    local step11_name="11-1. [AT-VLA-S01-017][AT-VLA-S01-018] Deployment 파드 및 리소스쿼터 확인 (GET)"
    vl_log_step_open_wait "$step11_name" "pod running을 위해 10초 대기합니다.." 10
    local step11_ts get11_ok=false http11 body11
    step11_ts=$(_s1_ts)
    local get11_resp
    get11_resp=$(api_get_with_status "/multi-cluster/pods" "$step11_name")
    parse_api_response "$get11_resp"
    http11="$API_PARSE_HTTP_CODE"
    body11="$API_PARSE_RESPONSE_BODY"
    local step11_fail_msg=""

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
        s1_record_step_result "$step11_name" "true" "$(end_step_timer "$step11_name")" "$http11" "" "$step11_ts"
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
        s1_record_step_result "$step11_name" "false" "$(end_step_timer "$step11_name")" "$http11" "$body11" "$step11_ts"
    fi
    _s1_finish_phase stage_success_count "11" "$get11_ok" "리소스 쿼터 및 파드 확인 성공!" "리소스 쿼터 또는 파드 확인 실패"

    # 12. ClusterRole
    _s1_post_get_phase stage_success_count "12" "12.(INT-VLA-019) cluster role 생성" \
        "12-1. [AT-VLA-S01-025] Cluster Role 생성 (POST)" "/clusterroles" "clusterrole.json" \
        "CLUSTERROLE" "$CLUSTERROLE_NAME" "ClusterRole 생성 실패" \
        "12-2. [AT-VLA-S01-026] Cluster Role 확인 (GET)" "/clusterroles/$CLUSTERROLE_NAME" "verify_clusterrole_from_body" \
        "Cluster Role 생성 및 확인 성공!" "Cluster Role 생성 또는 확인 실패"

    # 13. ClusterRoleBinding (GET 단계도 step_count++)
    _s1_post_get_phase stage_success_count "13" "13.(INT-VLA-020) cluster role binding 생성" \
        "13-1. [AT-VLA-S01-027] Cluster Role Binding 생성 (POST)" "/clusterrolebindings" "clusterrolebinding.json" \
        "CLUSTERROLEBINDING" "$CLUSTERROLEBINDING_NAME" "ClusterRoleBinding 생성 실패" \
        "13-2. [AT-VLA-S01-028] Cluster Role Binding 확인 (GET)" "/clusterrolebindings/$CLUSTERROLEBINDING_NAME" "verify_clusterrolebinding_from_body" \
        "Cluster Role Binding 생성 및 확인 성공!" "Cluster Role Binding 생성 또는 확인 실패" \
        0 "" 0 "" 1

    # 14. Schedule backup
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

    # 15. Delete after backup
    vl_log_phase_header "15. 백업 확인 후 기존 K8s 리소스 삭제 (1~13단계)"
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
    else
        ((failure_count++))
        local step15_skip_name="15. 백업 확인 후 기존 K8s 리소스 삭제 (1~13단계)"
        local step15_skip_msg="14단계 실패로 건너뜀"
        record_failure "$step15_skip_name" "SKIP" "$step15_skip_msg"
        s1_record_step_result "$step15_skip_name" "false" "0" "SKIP" "$step15_skip_msg" "$(_s1_ts)"
        vl_log_phase_fail "15" "14단계 실패로 건너뜀"
    fi
    vl_log_phase_sep

    # 16. Restore
    vl_log_phase_header "16.(INT-VLA-081) 백업파일 확인 및 복원 확인"
    echo ""
    local stage16_ok=false
    if [[ "$stage14_ok" == true && "$stage15_ok" == true && -n "${S1_SCHEDULE_BACKUP_FILE_NAME:-}" ]]; then
        if s1_run_schedule_restore_flow "$S1_SCHEDULE_BACKUP_FILE_NAME"; then
            stage16_ok=true
            ((stage_success_count++))
            vl_log_phase_pass "16" "백업파일 확인 및 복원 확인 성공!"
        else
            ((failure_count++))
            vl_log_phase_fail "16" "백업파일 확인 및 복원 확인 실패"
        fi
    else
        ((failure_count++))
        local step16_skip_name="16.(INT-VLA-081) 백업파일 확인 및 복원 확인"
        local step16_skip_msg="14·15단계 실패 또는 백업 파일 미확인"
        if [[ "$stage14_ok" != true ]]; then
            step16_skip_msg="14단계 실패로 건너뜀"
        elif [[ "$stage15_ok" != true ]]; then
            step16_skip_msg="15단계 실패로 건너뜀"
        elif [[ -z "${S1_SCHEDULE_BACKUP_FILE_NAME:-}" ]]; then
            step16_skip_msg="백업 파일 미확인"
        fi
        record_failure "$step16_skip_name" "SKIP" "$step16_skip_msg"
        s1_record_step_result "$step16_skip_name" "false" "0" "SKIP" "$step16_skip_msg" "$(_s1_ts)"
        vl_log_phase_fail "16" "$step16_skip_msg"
    fi
    vl_log_phase_sep

    local duration
    duration=$(end_scenario_timer "$scenario_name")
    local stage_failure_count=$((stage_count - stage_success_count))

    echo ""
    ui_divider thin "${VL_LOG_PHASE_DIVIDER_WIDTH:-100}"
    echo "✅생성된 리소스들:"
    echo "     * ConfigMap: $CONFIGMAP_NAME"
    echo "     * Secret: $SECRET_NAME"
    echo "     * PVC: $PVC_NAME"
    echo "     * PV: $PV_NAME"
    echo "     * ServiceAccount: $SERVICEACCOUNT_NAME"
    echo "     * Role: $ROLE_NAME"
    echo "     * RoleBinding: $ROLEBINDING_NAME"
    echo "     * ResourceQuota: $RESOURCEQUOTA_NAME"
    echo "     * Deployment: $DEPLOYMENT_NAME"
    echo "     * ClusterRole: $CLUSTERROLE_NAME"
    echo "     * ClusterRoleBinding: $CLUSTERROLEBINDING_NAME"
    echo "     * Schedule Backup: ${S1_SCHEDULE_BACKUP_NAME:-$resource_prefix-schedule}"
    echo "     * Schedule Backup File: ${S1_SCHEDULE_BACKUP_FILE_NAME:-N/A}"

    print_scenario_result "$scenario_name" "$duration" "$stage_count" "$stage_success_count" "$stage_failure_count"

    local _success=0
    [[ $stage_failure_count -eq 0 ]] && _success=1

    viola_tc_report_finish
    finish_scenario_with_logging "$scenario_name" "$_success" 0
}
