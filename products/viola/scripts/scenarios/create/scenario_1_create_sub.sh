#!/bin/bash
# =============================================================================
# 시나리오 1 서브모듈 (scenario_1_create_sub.sh): 스케줄 백업·복원 (create 전용)
# - scenario_1_create.sh 에서 source
# - 삭제: scripts/scenarios/delete/scenario_1_delete.sh (delete_backup_* 함수)
# - 템플릿: templates/s1/schedule_backup.json, schedule_backup_restore.json
# =============================================================================

_S1_BK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${_S1_BK_DIR}/../../.." && pwd)}"
S1_BACKUP_TEMPLATE_DIR="${S1_BACKUP_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s1}"
unset _S1_BK_DIR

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
        echo "📋 $step_name"
        start_step_timer "$step_name"

        if [[ -z "$resource_name" ]]; then
            record_failure "$step_name" "422" "리소스 이름이 정의되지 않음"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "422" "리소스 이름 미정의" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
            echo "  ❌ $resource_type: 이름이 정의되지 않음"
            ok=false
            echo ""
            continue
        fi

        local api_endpoint
        api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
        if [[ -z "$api_endpoint" ]]; then
            record_failure "$step_name" "422" "지원하지 않는 리소스 타입"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "422" "지원하지 않는 리소스 타입" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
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
                record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-200}" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
                echo "  🎉 $step_name 완료"
            else
                record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
                record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
                echo "  ❌ $step_name 실패"
                ok=false
            fi
        else
            local error_message
            error_message=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.message // empty' 2>/dev/null)
            [[ -z "$error_message" || "$error_message" == "null" ]] && error_message="$resource_type가 존재하지 않음"
            record_failure "$step_name" "$API_PARSE_HTTP_CODE" "$error_message"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "$error_message" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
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
    echo "📋 $step_name"
    start_step_timer "$step_name"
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
        envsubst < "$S1_BACKUP_TEMPLATE_DIR/schedule_backup.json")
    if call_api_post_with_parsing "/management/backup-schedules" "$body_sch" "$step_name" "S1_SCHEDULE_BACKUP_NAME" "$schedule_name"; then
        rewrite_resource_id "S1_SCHEDULE_BACKUP_NAME" "$schedule_name"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        echo "  🎉 $step_name 완료 (cron: $backup_schedule)"
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        stage_ok=false
    fi

    echo ""
    [[ "$stage_ok" != true ]] && return 1

    ((step_count++))
    step_name="14-2. [AT-VLA-S01-031] 스케줄 백업 확인 (get)"
    echo "📋 $step_name"
    start_step_timer "$step_name"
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
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        echo "  🎉 $step_name 완료"
    else
        record_failure "$step_name" "$API_PARSE_HTTP_CODE" "schedule status: ${f_status:-Unknown}"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "status: ${f_status:-Unknown}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        return 1
    fi

    echo ""
    ((step_count++))
    step_name="14-3. 스케줄 실행 대기 ${wait_secs}초 (wait)"
    echo "📋 $step_name"
    echo "  ⏳ ${wait_secs}초 대기합니다.."
    sleep "$wait_secs"

    echo ""
    ((step_count++))
    step_name="14-4. [AT-VLA-S01-032] 백업파일 확인 및 복원 확인 (get)"
    echo "📋 $step_name"
    start_step_timer "$step_name"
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
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "schedule backup not found" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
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
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        echo "  🎉 $step_name 완료"
        return 0
    fi
    record_failure "$step_name" "$API_PARSE_HTTP_CODE" "backup status: ${st:-Unknown}"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$API_PARSE_HTTP_CODE" "backup status: ${st:-Unknown}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    return 1
}

# -----------------------------------------------------------------------------
# 16단계: 스케줄 백업 파일로 네임스페이스 복원 (15단계에서 리소스 삭제 완료 후 호출)
# -----------------------------------------------------------------------------
s1_run_schedule_restore_flow() {
    local backup_file_name="$1"

    ((step_count++))
    local step_name="16-1. [AT-VLA-S01-034] 백업파일 확인 및 복원 확인 (post)"
    echo "📋 $step_name"
    start_step_timer "$step_name"
    local body_restore
    body_restore=$(SCHEDULE_BACKUP_RESTORE_NAME="$backup_file_name" USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" \
        envsubst < "$S1_BACKUP_TEMPLATE_DIR/schedule_backup_restore.json")
    if call_api_post_with_parsing "/management/restores" "$body_restore" "$step_name"; then
        local post_body="$LAST_RESPONSE_BODY"
        if command -v jq >/dev/null 2>&1 && echo "$post_body" | jq -e . >/dev/null 2>&1; then
            local restore_name_from_post
            restore_name_from_post=$(echo "$post_body" | jq -r '.data.restoreName // .data.name // empty' 2>/dev/null)
            [[ -n "$restore_name_from_post" && "$restore_name_from_post" != "null" ]] && export RESTORE_NAME="$restore_name_from_post"
        fi
        _s1_bk_print_restore_create_detail_from_body "$post_body"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        echo "  🎉 $step_name 완료"
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        return 1
    fi

    echo ""
    ((step_count++))
    step_name="16-2. [AT-VLA-S01-035] 백업파일 확인 및 복원 확인 (get)"
    echo "📋 $step_name"
    start_step_timer "$step_name"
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
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$last_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
            echo "  🎉 $step_name 완료"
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
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$last_code" "restore status: ${g_status:-Unknown}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        return 1
    fi

    echo ""
    ((step_count++))
    step_name="16-3. [AT-VLA-S01-036] 백업파일 확인 및 복원 확인 (get)"
    echo "📋 $step_name"
    start_step_timer "$step_name"
    echo "  ⏳ 복원 리소스(PV/RBAC/Deployment 등) 기동 대기 (20초)..."
    sleep 20
    if s1_verify_restored_k8s_resources; then
        s1_freeze_k8s_resource_ids
        rewrite_resource_id "S1_BACKUP_CYCLE_DONE" "true"
        export S1_BACKUP_CYCLE_DONE="true"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        echo "  🎉 $step_name 완료"
        return 0
    fi
    record_failure "$step_name" "500" "복원 리소스 확인 실패"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "500" "복원 리소스 확인 실패" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    return 1
}
