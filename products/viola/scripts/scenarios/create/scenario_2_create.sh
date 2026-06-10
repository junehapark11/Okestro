#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 2: 배치 잡 및 스케줄 자동화
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

# PVC 이름을 ids.env에 추가하는 함수
add_pvc_names_to_ids() {
    local pvc_names="$1"
    local resource_prefix="$2"
    
    if [[ -n "$pvc_names" ]]; then
        
        # 쉼표로 구분된 PVC 이름들을 개별 PVC로 분리
        IFS=',' read -ra pvc_array <<< "$pvc_names"
        
        # PVC 개수 추가
        local pvc_count=${#pvc_array[@]}
        if ! grep -q "^export PVC_COUNT=" "$PROJECT_ROOT/config/ids/ids.env"; then
            echo "export PVC_COUNT=\"${pvc_count}\"" >> "$PROJECT_ROOT/config/ids/ids.env"
        else
            echo "    ⚠️  PVC_COUNT는 이미 존재합니다" >&2
        fi
        
        # ids.env 파일에 PVC 이름들 추가
        for i in "${!pvc_array[@]}"; do
            local pvc_name="${pvc_array[$i]}"
            local pvc_var_name="PVC$((i+1))_NAME"
            
            # 중복 방지를 위해 기존 항목이 있는지 확인
            if ! grep -q "^export ${pvc_var_name}=" "$PROJECT_ROOT/config/ids/ids.env"; then
                echo "export ${pvc_var_name}=\"${pvc_name}\"" >> "$PROJECT_ROOT/config/ids/ids.env"
            else
                echo "    ⚠️  $pvc_var_name는 이미 존재합니다" >&2
            fi
        done
        

    fi
}

# =============================================================================
# 공통 함수들
# =============================================================================

# Pod 확인 및 파싱 함수
check_pods_by_owner() {
    local step_name="$1"
    local owner_pattern="$2"
    local expected_count="$3"
    local description="$4"
    local expected_status_regex="$5"  # 예: "Completed|Succeeded", "Running", "StartError" 등
    
    local pods_response=$(api_get_with_status "/multi-cluster/pods" "$step_name")
    parse_api_response "$pods_response"
    local pods_http_code="$API_PARSE_HTTP_CODE"
    local pods_response_body="$API_PARSE_RESPONSE_BODY"
    local pods_success_field=$(echo "$pods_response_body" | jq -r '.success // empty' 2>/dev/null)
    
    local check_success=false
    
    if [[ "$pods_success_field" == "true" ]]; then
        echo "  📥 Pods GET 성공 -> Pod 목록 확인 완료" >&2
        
        # 해당 owner에 의해 생성된 Pod 필터링
        local owner_pods=$(echo "$pods_response_body" | jq -r '.data[] | select(.owner[] | contains("'$owner_pattern'")) | .name' 2>/dev/null)
        
        if [[ -n "$owner_pods" ]]; then
            local pod_count=$(echo "$owner_pods" | wc -l)
            echo "    📦 $description 수: $pod_count" >&2
            
            # Pod 개수 검증 (expected_count가 제공된 경우)
            if [[ -n "$expected_count" ]]; then
                if [[ "$pod_count" -eq "$expected_count" ]]; then
                    echo "    ✅ Pod 개수 검증 성공: $pod_count개 (기대값: $expected_count개)" >&2
                    check_success=true
                else
                    echo "    Pod 개수 검증 실패: $pod_count개 (기대값: $expected_count개)" >&2
                    check_success=false
                fi
            else
                check_success=true
            fi
            
            # 각 Pod의 상세 정보 출력
            echo "    📦 Pod 목록:" >&2
            echo "$owner_pods" | while IFS= read -r pod_name; do
                if [[ -n "$pod_name" ]]; then
                    # Pod 상태 확인 (phase 기준으로 수정)
                    local pod_status=$(echo "$pods_response_body" | jq -r '.data[] | select(.name=="'$pod_name'") | .status // "Unknown"' 2>/dev/null)
                    local pod_node=$(echo "$pods_response_body" | jq -r '.data[] | select(.name=="'$pod_name'") | .nodeName // "N/A"' 2>/dev/null)
                    local pod_start_time=$(echo "$pods_response_body" | jq -r '.data[] | select(.name=="'$pod_name'") | .createdTimeStamp // "N/A"' 2>/dev/null)
                    
                    case "$pod_status" in
                        "Running")
                            echo "      🟢 $pod_name (Status: $pod_status, Node: $pod_node, 완료시간: $pod_start_time)" >&2
                            ;;
                        "Succeeded")
                            echo "      🟢 $pod_name (Status: $pod_status, Node: $pod_node, 완료시간: $pod_start_time)" >&2
                            ;;
                        "Completed")
                            echo "      🟢 $pod_name (Status: $pod_status, Node: $pod_node, 완료시간: $pod_start_time)" >&2
                            ;;
                        "Failed")
                            echo "      🔴 $pod_name (Status: $pod_status, Node: $pod_node, 완료시간: $pod_start_time)" >&2
                            ;;
                        "StartError")
                            echo "      🔴 $pod_name (Status: $pod_status, Node: $pod_node, 완료시간: $pod_start_time)" >&2
                            ;;
                        "CrashLoopBackOff")
                            echo "      🔴 $pod_name (Status: $pod_status, Node: $pod_node, 완료시간: $pod_start_time)" >&2
                            ;;
                        "Pending")
                            echo "      🟡 $pod_name (Status: $pod_status, Node: $pod_node, 완료시간: $pod_start_time)" >&2
                            ;;
                        *)
                            echo "      ⚪ $pod_name (Status: $pod_status, Node: $pod_node, 완료시간: $pod_start_time)" >&2
                            ;;
                    esac
                fi
            done

            # 상태 검증(선택): expected_status_regex가 주어지면 모든 Pod가 해당 상태여야 성공
            if [[ -n "$expected_status_regex" ]]; then
                local status_total=0
                local status_match=0
                while IFS= read -r pod_name; do
                    [[ -z "$pod_name" ]] && continue
                    local st=$(echo "$pods_response_body" | jq -r '.data[] | select(.name=="'$pod_name'") | .status // "Unknown"' 2>/dev/null)
                    ((status_total++))
                    if [[ "$st" =~ ^($expected_status_regex)$ ]]; then
                        ((status_match++))
                    fi
                done <<< "$owner_pods"
                echo "" >&2
                echo "    📊 상태 검증: 매칭 $status_match/$status_total (허용: $expected_status_regex)" >&2
                if [[ -n "$expected_count" ]]; then
                    if [[ "$status_match" -ne "$expected_count" ]]; then
                        echo "    상태 검증 실패: status_match($status_match) != expected_count($expected_count)" >&2
                        check_success=false
                    fi
                else
                    if [[ "$status_match" -ne "$status_total" ]]; then
                        echo "    상태 검증 실패: status_match($status_match) != status_total($status_total)" >&2
                        check_success=false
                    fi
                fi
            fi
        else
            echo "    ⚠️  $description을 찾을 수 없습니다." >&2
            check_success=false
        fi
    else
        echo "  Pods GET 실패: HTTP $pods_http_code" >&2
        check_success=false
    fi
    
    # 결과 반환 (배열로 반환) - 표준 출력과 분리
    printf "%s|%s|%s" "$check_success" "$pods_http_code" "$pods_response_body"
}

# Viola API: X_PROVIDER_ID·Worker(role≠control-plane) 노드만 대상으로, spec.taints 에 NoSchedule 이 없는 노드 수 (DaemonSet 기대 파드 수, 공통 변수 NODE_NUM 과 동일 worker 범위)
viol_count_nodes_without_noschedule_taint() {
    local step_label="${1:-[AT-VLA-S02-016] DaemonSet 기대 파드 수 (NoSchedule 미적용 Worker 노드)}"
    local resp
    resp=$(api_get_with_status "/multi-cluster/nodes" "$step_label")
    parse_api_response "$resp"
    if [[ ! "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]] || ! command -v jq >/dev/null 2>&1; then
        return 1
    fi
    local body="$API_PARSE_RESPONSE_BODY"
    echo "$body" | jq -e . >/dev/null 2>&1 || return 1
    local nodes_json
    nodes_json=$(echo "$body" | jq -c '
        if (.data and (.data|type=="array")) then .data
        elif (.data and .data.list) then .data.list
        elif .list then .list
        elif .items then .items
        else [] end')
    local all_target_nodes_json
    all_target_nodes_json=$(echo "$nodes_json" | jq --arg pid "${X_PROVIDER_ID:-}" '
        if $pid != "" then [.[] | select((.providerId // .provider_id // "") == "" or (.providerId // .provider_id) == $pid)] else . end')
    # Worker만 (공통 변수 NODE_NUM 산정과 동일: role 이 control-plane 이 아닌 노드)
    local worker_target_nodes_json
    worker_target_nodes_json=$(echo "$all_target_nodes_json" | jq -c '[.[] | select((.role // "") != "control-plane")]')
    local node_count=0
    local nname
    while IFS= read -r nname; do
        [[ -z "$nname" ]] && continue
        local detail_resp
        detail_resp=$(api_get_with_status "/nodes/${nname}" "node detail ($nname)" 2>/dev/null) || true
        parse_api_response "$detail_resp"
        if [[ ! "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]]; then
            ((node_count++)) || true
            continue
        fi
        local has_noschedule
        has_noschedule=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '
            ((.data.data // .data // {}) | .spec.taints // [])
            | map((.effect // "") | ascii_downcase)
            | any(. == "noschedule")
        ' 2>/dev/null)
        if [[ -z "$has_noschedule" ]]; then
            ((node_count++)) || true
            continue
        fi
        if [[ "$has_noschedule" != "true" ]]; then
            ((node_count++)) || true
        fi
    done <<< "$(echo "$worker_target_nodes_json" | jq -r '.[] | .name // empty')"
    [[ -z "$node_count" || "$node_count" -lt 0 ]] && node_count=0
    echo "$node_count"
    return 0
}

# Job 확인 및 파싱 함수
check_job_by_label() {
    local step_name="$1"
    local label_pattern="$2"
    local description="$3"
    
    echo "  🔍 $description 확인 중..." >&2
    local jobs_response=$(api_get_with_status "/multi-cluster/jobs" "$step_name")
    parse_api_response "$jobs_response"
    local jobs_http_code="$API_PARSE_HTTP_CODE"
    local jobs_response_body="$API_PARSE_RESPONSE_BODY"
    local jobs_success_field=$(echo "$jobs_response_body" | jq -r '.success // empty' 2>/dev/null)
    
    local check_success=false
    
    if [[ "$jobs_success_field" == "true" ]]; then
        echo "  📥 Jobs GET 성공 -> Job 목록 확인 완료" >&2
        
        # 해당 label 패턴으로 Job 찾기
        local target_job=$(echo "$jobs_response_body" | jq -r '.data[] | select(.labels[] | contains("'$label_pattern'")) | .name' 2>/dev/null)
        
        if [[ -n "$target_job" ]]; then
            check_success=true
            
            # Job 정보 파싱
            echo "      Job 정보:" >&2
            
            # Job 정보를 개별적으로 파싱하여 중복 방지
            local job_name=$(echo "$jobs_response_body" | jq -r '.data[] | select(.labels[] | contains("'$label_pattern'")) | .name' 2>/dev/null | head -1 2>/dev/null)
            local namespace=$(echo "$jobs_response_body" | jq -r '.data[] | select(.labels[] | contains("'$label_pattern'")) | .namespace' 2>/dev/null | head -1 2>/dev/null)
            local status=$(echo "$jobs_response_body" | jq -r '.data[] | select(.labels[] | contains("'$label_pattern'")) | .status' 2>/dev/null | head -1 2>/dev/null)
            local type=$(echo "$jobs_response_body" | jq -r '.data[] | select(.labels[] | contains("'$label_pattern'")) | .type' 2>/dev/null | head -1 2>/dev/null)
            local created_time=$(echo "$jobs_response_body" | jq -r '.data[] | select(.labels[] | contains("'$label_pattern'")) | .createdTimeStamp' 2>/dev/null | head -1 2>/dev/null)
            
            if [[ -n "$job_name" && "$job_name" != "null" ]]; then
                
                echo "        📌 이름: $job_name" >&2
                echo "        📦 네임스페이스: $namespace" >&2
                echo "        📊 상태: $status" >&2
            fi
        else
            echo "      ⚠️  Job 생성 확인 실패" >&2
            check_success=false
        fi
    else
        echo "      ⚠️  Job 생성 확인 실패" >&2
        check_success=false
    fi
    
    # 결과 반환 (배열로 반환) - 표준 출력과 분리
    printf "%s|%s|%s" "$check_success" "$jobs_http_code" "$jobs_response_body"
}

# CronJob Job 확인 및 파싱 함수
check_cronjob_jobs() {
    local step_name="$1"
    local cronjob_pattern="$2"
    local expected_count="$3"
    
    echo "  🔍 CronJob에 의해 생성된 Job 확인 중..." >&2
    echo "" >&2

    local jobs_response=$(api_get_with_status "/multi-cluster/jobs" "$step_name")
    parse_api_response "$jobs_response"
    local jobs_http_code="$API_PARSE_HTTP_CODE"
    local jobs_response_body="$API_PARSE_RESPONSE_BODY"
    local jobs_success_field=$(echo "$jobs_response_body" | jq -r '.success // empty' 2>/dev/null)
    
    local check_success=false
    
    if [[ "$jobs_success_field" == "true" ]]; then
        echo "  📥 Jobs GET 성공 -> Job 목록 확인 완료" >&2
        
        # CronJob에 의해 생성된 Job 필터링 (labels에서 job-name 확인, 중복 제거)
        local cronjob_jobs=$(echo "$jobs_response_body" | jq -r '.data[] | select(.labels[] | contains("'$cronjob_pattern'")) | .name' 2>/dev/null | sort -u)
        
        if [[ -n "$cronjob_jobs" ]]; then
            # Job 목록을 배열로 변환하여 정확한 개수 계산
            local job_array=()
            while IFS= read -r job_name; do
                if [[ -n "$job_name" && "$job_name" != "null" ]]; then
                    job_array+=("$job_name")
                fi
            done <<< "$cronjob_jobs"
            
            local job_count=${#job_array[@]}
            echo "    CronJob에 의해 생성된 Job 수: $job_count" >&2
            
            # 각 Job의 상세 정보 출력 및 상태 집계
            local complete_count=0
            local failed_count=0
            echo "" >&2
            echo "    Job 목록:" >&2
            for job_name in "${job_array[@]}"; do
                if [[ -n "$job_name" ]]; then
                    # Job 상태 확인
                    local job_status_response=$(api_get_with_status "/namespaces/$NAMESPACE/jobs/$job_name" "Job 상태 확인")
                    parse_api_response "$job_status_response"
                    local job_status_body="$API_PARSE_RESPONSE_BODY"
                    local job_status=$(echo "$job_status_body" | jq -r '.data.data.status.conditions[1].type // "Unknown"' 2>/dev/null)
                    # Job 조건 배열 순서는 클러스터/버전마다 달라 conditions[1] 고정은 Unknown 유발 → succeeded/failed/active 및 True 조건으로 판별
                    local succeeded=$(echo "$job_status_body" | jq -r '(.data.data.status.succeeded // 0)' 2>/dev/null)
                    local failed=$(echo "$job_status_body" | jq -r '(.data.data.status.failed // 0)' 2>/dev/null)
                    local active=$(echo "$job_status_body" | jq -r '(.data.data.status.active // 0)' 2>/dev/null)
                    [[ "$succeeded" =~ ^[0-9]+$ ]] || succeeded=0
                    [[ "$failed" =~ ^[0-9]+$ ]] || failed=0
                    [[ "$active" =~ ^[0-9]+$ ]] || active=0
                    local job_status="Unknown"
                    if (( succeeded >= 1 )); then
                        job_status="Complete"
                    elif (( failed >= 1 )); then
                        job_status="Failed"
                    elif (( active >= 1 )); then
                        job_status="Running"
                    else
                        job_status=$(echo "$job_status_body" | jq -r '
                          [.data.data.status.conditions[]? | select(.status == "True") | .type] |
                          if index("Failed") != null then "Failed"
                          elif index("Complete") != null then "Complete"
                          elif index("Suspended") != null then "Suspended"
                          else "Unknown" end' 2>/dev/null)
                    fi
                    
                    local job_completion_time=$(echo "$job_status_body" | jq -r '.data.data.status.completionTime // "N/A"' 2>/dev/null)
                    
                    case "$job_status" in
                        "Complete"|"Succeeded")
                            echo "      🟢 $job_name (Status: $job_status, 완료시간: $job_completion_time)" >&2
                            ((complete_count++))
                            ;;
                        "Failed")
                            echo "      🔴 $job_name (Status: $job_status, 완료시간: $job_completion_time)" >&2
                            ((failed_count++))
                            ;;
                        "Running")
                            echo "      🟢 $job_name (Status: $job_status)" >&2
                            ((complete_count++))
                            ;;
                        *)
                            echo "      ⚪ $job_name (Status: $job_status)" >&2
                            ;;
                    esac
                fi
            done

            # 요약 출력 및 최종 성공 판정 (개수 일치 + 전부 Succeeded/Completed/Running + 실패 0)
            echo "" >&2
            echo "    📊 Job 상태 검증: (Succeeded|Complete|Running) $complete_count/$job_count, Failed $failed_count" >&2
            if [[ "$job_count" -eq "$expected_count" && "$failed_count" -eq 0 && "$complete_count" -eq "$expected_count" ]]; then
                echo "      ✅ Job 상태 검증 성공: 모두 Succeeded/Complete/Running" >&2
                check_success=true
            else
                echo "      Job 상태 검증 실패: 개수/상태 불일치" >&2
                check_success=false
            fi
        else
            echo "    ⚠️  CronJob에 의해 생성된 Job을 찾을 수 없습니다." >&2
            check_success=false
        fi
    else
        echo "  Jobs GET 실패: HTTP $jobs_http_code" >&2
        check_success=false
    fi
    
    # 결과 반환 (배열로 반환) - 표준 출력과 분리
    printf "%s|%s|%s" "$check_success" "$jobs_http_code" "$jobs_response_body"
}

# PVC 확인 및 파싱 함수
check_statefulset_pvcs() {
    local step_name="$1"
    local statefulset_pattern="$2"
    
    echo "  🔍 StatefulSet에 의해 생성된 PVC 확인 중..." >&2
    local pvcs_response=$(api_get_with_status "/multi-cluster/persistentvolumeclaims" "$step_name")
    parse_api_response "$pvcs_response"
    local pvcs_http_code="$API_PARSE_HTTP_CODE"
    local pvcs_response_body="$API_PARSE_RESPONSE_BODY"
    local pvcs_success_field=$(echo "$pvcs_response_body" | jq -r '.success // empty' 2>/dev/null)
    
    local check_success=false
    
    if [[ "$pvcs_success_field" == "true" ]]; then
        echo "  📥 PVCs GET 성공 -> PVC 목록 확인 완료" >&2
        
        # 해당 StatefulSet에 의해 생성된 PVC 필터링 (StatefulSet 이름 패턴으로 찾기)
        local statefulset_pvcs=$(echo "$pvcs_response_body" | jq -r '.data[] | select(.name | contains("'$statefulset_pattern'")) | .name' 2>/dev/null)
        
        if [[ -n "$statefulset_pvcs" ]]; then
            local pvc_count=$(echo "$statefulset_pvcs" | wc -l)
            echo "    📦 StatefulSet에 의해 생성된 PVC 수: $pvc_count" >&2
            
            # PVC 이름들을 쉼표로 구분하여 저장
            local pvc_names=$(echo "$statefulset_pvcs" | tr '\n' ',' | sed 's/,$//')
            
            # PVC 상태 검증
            local bound_count=0
            local total_count=0
            
            # 각 PVC의 상세 정보 출력 및 상태 검증
            echo "    📦 PVC 목록:" >&2
            while IFS= read -r pvc_name; do
                if [[ -n "$pvc_name" ]]; then
                    ((total_count++))
                    # PVC 상태 확인
                    local pvc_status=$(echo "$pvcs_response_body" | jq -r '.data[] | select(.name=="'$pvc_name'") | .status' 2>/dev/null)
                    local pvc_volume_name=$(echo "$pvcs_response_body" | jq -r '.data[] | select(.name=="'$pvc_name'") | .volumeName // "N/A"' 2>/dev/null)
                    local pvc_capacity=$(echo "$pvcs_response_body" | jq -r '.data[] | select(.name=="'$pvc_name'") | .capacity.storage // "N/A"' 2>/dev/null)
                    
                    case "$pvc_status" in
                        "Bound")
                            echo "      🟢 $pvc_name (Status: $pvc_status, Volume: $pvc_volume_name, Capacity: $pvc_capacity)" >&2
                            ((bound_count++))
                            ;;
                        "Pending")
                            echo "      🟡 $pvc_name (Status: $pvc_status, Volume: $pvc_volume_name, Capacity: $pvc_capacity)" >&2
                            ;;
                        "Failed")
                            echo "      🔴 $pvc_name (Status: $pvc_status, Volume: $pvc_volume_name, Capacity: $pvc_capacity)" >&2
                            ;;
                        *)
                            echo "      ⚪ $pvc_name (Status: $pvc_status, Volume: $pvc_volume_name, Capacity: $pvc_capacity)" >&2
                            ;;
                    esac
                fi
            done <<< "$statefulset_pvcs"
            
            # PVC 상태 검증 결과 출력
            echo "    📊 PVC 상태 검증: Bound $bound_count/$total_count" >&2
            if [[ "$bound_count" -eq "$total_count" && "$total_count" -gt 0 ]]; then
                echo "      ✅ PVC 상태 검증 성공: 모두 Bound 상태" >&2
                check_success=true
            else
                echo "      PVC 상태 검증 실패: 일부가 Bound 상태가 아님" >&2
                check_success=false
            fi
        else
            echo "    ⚠️  StatefulSet에 의해 생성된 PVC를 찾을 수 없습니다."
            check_success=false
        fi
    else
        echo "  PVCs GET 실패: HTTP $pvcs_http_code"
        check_success=false
    fi
    
    # 결과 반환 (배열로 반환) - 표준 출력과 분리
    printf "%s|%s|%s|%s" "$check_success" "$pvcs_http_code" "$pvcs_response_body" "$pvc_names"
}

# 템플릿 디렉토리 설정
TEMPLATE_DIR="$PROJECT_ROOT/templates/s2"

# =============================================================================
# 배치 잡 및 스케줄 자동화 시나리오
# =============================================================================

scenario_2_batch_jobs_create() {
    local scenario_name="2. 배치 잡 및 스케줄 자동화"
    start_scenario_common "$scenario_name" "scenario_2_create" "create"
    start_create_scenario_resources "$scenario_name" "bqa-s2"

    if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
        tc_report_init scenario_2
        {
            echo "export VIOLA_TC_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
            echo "export VIOLA_S2_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
            echo "export TC_REPORT_RUN_DIR=\"$TC_REPORT_RUN_DIR\""
            echo "export VIOLA_TC_REPORT_ENVIRONMENT=$(printf '%q' "${TC_REPORT_ENVIRONMENT:-내부망}")"
        } >>"$PROJECT_ROOT/config/ids/ids.env"
    fi

    # =============================================================================
    # 공통 변수 설정
    # =============================================================================

    export NAMESPACE="$NAMESPACE"
    
    export PV1_NAME="$resource_prefix-pv1"
    export PV2_NAME="$resource_prefix-pv2"
    export STORAGE_SIZE="20Gi"
    export HOST_PATH="/tmp/senario"
    export MOUNT_PATH="/usr/share/senario"
    
    export CRONJOB_NAME="$resource_prefix-cronjob"
    export CRON_SCHEDULE="*/3 * * * *"

    export JOB1_NAME="$resource_prefix-job-success"
    export JOB2_NAME="$resource_prefix-job-fail"

    export DAEMONSET_NAME="$resource_prefix-daemonset"
    export STATEFULSET_NAME="$resource_prefix-statefulset"
    
    export CONTAINER_NAME="$CONTAINER_NAME"
    export IMAGE="$IMAGE_A"

    # NODE_NUM: Worker 노드 수로 설정 (DaemonSet Pod 기대 개수와 맞춤)
    # 1) kubectl 가능 시 control-plane/master 역할 라벨 제외 노드 수
    # 2) 아니면 GET /multi-cluster/nodes + jq (env_setup 의 worker_nodes_json 과 동일 규칙)
    local _node_num_from_cluster=""
    if command -v kubectl >/dev/null 2>&1; then
        _node_num_from_cluster=$(kubectl get nodes \
            -l '!node-role.kubernetes.io/control-plane' \
            -l '!node-role.kubernetes.io/master' \
            --no-headers 2>/dev/null | wc -l | tr -d '[:space:]')
    fi
    if [[ -n "$_node_num_from_cluster" && "$_node_num_from_cluster" =~ ^[0-9]+$ && "$_node_num_from_cluster" -gt 0 ]]; then
        NODE_NUM="$_node_num_from_cluster"
    elif command -v jq >/dev/null 2>&1 && declare -F api_get_with_status >/dev/null 2>&1; then
        local _nodes_resp _api_cnt
        _nodes_resp=$(api_get_with_status "/multi-cluster/nodes" "시나리오2 NODE_NUM: nodes")
        parse_api_response "$_nodes_resp"
        if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]]; then
            _api_cnt=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r --arg pid "${X_PROVIDER_ID:-}" '
                (if (.data and (.data|type=="array")) then .data
                 elif (.data and .data.list) then .data.list
                 elif .list then .list
                 elif .items then .items
                 else [] end)
                | [.[] | select((.role // "") != "control-plane")]
                | if $pid != "" then [.[] | select((.providerId // .provider_id // "") == "" or (.providerId // .provider_id) == $pid)] else . end
                | length
            ' 2>/dev/null)
            if [[ -n "$_api_cnt" && "$_api_cnt" =~ ^[0-9]+$ && "$_api_cnt" -gt 0 ]]; then
                NODE_NUM="$_api_cnt"
            fi
        fi
    fi
    export NODE_NUM="$NODE_NUM"
    
    # 시나리오 2 메인 단계 수 (결과 요약용) — 화면 📋 1~9 와 동일
    # 1 PV생성 2 PV상태 3 CronJob 생성 4 CronJob Job 5 CronJob Pod 6 Job정상 7 Job오류 8 DaemonSet 9 StatefulSet
    local stage_count=9
    local stage_success_count=0
    
    # =============================================================================
    # 1. PV 2개 생성
    # =============================================================================
    vl_log_phase_header "1.(INT-VLA-028) 스토리지 클래스를 대신할 PV 생성(StatefulSet 생성용)"
    
    ((step_count++))
    local step_name="1-1. [AT-VLA-S02-018] [AT-VLA-S02-019] PV1 생성 및 확인 (POST/GET)"
    
    # Step 1-1: PV1 생성 (POST)
    local step_name_pv1="1-1. [AT-VLA-S02-018] PV1 생성 (POST)"
    vl_log_step_open "$step_name_pv1"
    start_step_timer "$step_name"
    
    # envsubst를 사용하여 템플릿에서 PV1 데이터 로드
    local pv1_data=$(envsubst < "$TEMPLATE_DIR/pv1.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local pv1_post_success=false
    local pv1_get_success=false
    
    # POST: PV1 생성
    local pv1_post_http_code=""
    if call_api_post_with_parsing "/persistentvolumes" "$pv1_data" "$step_name_pv1" "PV1" "$resource_prefix-pv1"; then
        pv1_post_success=true
        pv1_post_http_code="$LAST_HTTP_CODE"
        vl_log_step_pass "$step_name_pv1"
    else
        pv1_post_http_code="$LAST_FAILURE_HTTP_CODE"
        local error_message="$LAST_FAILURE_MESSAGE"
        [[ -z "$error_message" || "$error_message" == "null" ]] && error_message="PV1 생성 실패"
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$error_message"
        ((failure_count++))
        vl_log_step_fail "$step_name_pv1" "$LAST_FAILURE_HTTP_CODE" "$error_message"
    fi
    
    echo ""
    # GET: PV1 확인
    local step_name_pv1_get="1-2. [AT-VLA-S02-019] PV1 확인 (GET)"
    vl_log_step_open "$step_name_pv1_get"
    start_step_timer "$step_name_pv1_get"
    
    local pv1_get_response=$(api_get_with_status "/persistentvolumes/$resource_prefix-pv1" "$step_name_pv1_get")
    parse_api_response "$pv1_get_response"
    local pv1_http_code="$API_PARSE_HTTP_CODE"
    local pv1_response_body="$API_PARSE_RESPONSE_BODY"
    local pv1_get_success_field=$(echo "$pv1_response_body" | jq -r '.success // empty' 2>/dev/null)
    
    if [[ "$pv1_get_success_field" == "true" ]]; then
        pv1_get_success=true
        echo "    ✅ PV1 생성 확인 완료: $resource_prefix-pv1"
        vl_log_step_pass "$step_name_pv1_get"
    else
        pv1_get_success=false
        local error_message=$(echo "$pv1_response_body" | jq -r '.message // empty' 2>/dev/null)
        record_failure "$step_name_pv1_get" "$pv1_http_code" "$error_message"
        ((failure_count++))
        vl_log_step_fail "$step_name_pv1_get" "$pv1_http_code" "$error_message"
    fi
    
    # PV1 POST와 GET 모두 성공해야 PV1 성공 (s2_auto_mat 018/019)
    if [[ "$pv1_post_success" == "true" && "$pv1_get_success" == "true" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pv1_post_http_code" "" "$timestamp_step"
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pv1_http_code" "$pv1_response_body" "$timestamp_step"
    fi
    
    echo ""
    
    # Step 1-3: PV2 생성 (POST) + GET (단일 타이머로 리포트 duration 정합)
    local step_name_pv2="1-3. [AT-VLA-S02-018] PV2 생성 (POST)"
    local step_record_pv2_timer="1-3. [AT-VLA-S02-018] [AT-VLA-S02-019] PV2 생성 및 확인 (POST/GET)"
    vl_log_step_open "$step_name_pv2"
    start_step_timer "$step_record_pv2_timer"
    
    # envsubst를 사용하여 템플릿에서 PV2 데이터 로드
    local pv2_data=$(envsubst < "$TEMPLATE_DIR/pv2.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local pv2_post_success=false
    local pv2_get_success=false
    
    # POST: PV2 생성
    local pv2_post_http_code=""
    if call_api_post_with_parsing "/persistentvolumes" "$pv2_data" "$step_name_pv2" "PV2" "$resource_prefix-pv2"; then
        pv2_post_success=true
        pv2_post_http_code="$LAST_HTTP_CODE"
        vl_log_step_pass "$step_name_pv2"
    else
        pv2_post_http_code="$LAST_FAILURE_HTTP_CODE"
        local error_message="$LAST_FAILURE_MESSAGE"
        [[ -z "$error_message" || "$error_message" == "null" ]] && error_message="PV2 생성 실패"
        record_failure "$step_name_pv2" "$LAST_FAILURE_HTTP_CODE" "$error_message"
        ((failure_count++))
        vl_log_step_fail "$step_name_pv2" "$LAST_FAILURE_HTTP_CODE" "$error_message"
    fi
    
    echo ""
    # GET: PV2 확인
    local step_name_pv2_get="1-4. [AT-VLA-S02-019] PV2 확인 (GET)"
    vl_log_step_open "$step_name_pv2_get"
    local pv2_get_response=$(api_get_with_status "/persistentvolumes/$resource_prefix-pv2" "$step_name_pv2_get")
    parse_api_response "$pv2_get_response"
    local pv2_http_code="$API_PARSE_HTTP_CODE"
    local pv2_response_body="$API_PARSE_RESPONSE_BODY"
    local pv2_get_success_field=$(echo "$pv2_response_body" | jq -r '.success // empty' 2>/dev/null)
    
    if [[ "$pv2_get_success_field" == "true" ]]; then
        pv2_get_success=true
        echo "    ✅ PV2 생성 확인 완료: $resource_prefix-pv2"
        vl_log_step_pass "$step_name_pv2_get"
    else
        pv2_get_success=false
        local error_message=$(echo "$pv2_response_body" | jq -r '.message // empty' 2>/dev/null)
        record_failure "$step_name_pv2_get" "$pv2_http_code" "$error_message"
        ((failure_count++))
        vl_log_step_fail "$step_name_pv2_get" "$pv2_http_code" "$error_message"
    fi
    
    # PV2 POST와 GET 모두 성공해야 PV2 성공 (동일 TC 계열 018/019)
    if [[ "$pv2_post_success" == "true" && "$pv2_get_success" == "true" ]]; then
        record_step_result "$step_record_pv2_timer" "true" "$(end_step_timer "$step_record_pv2_timer")" "$pv2_post_http_code" "" "$timestamp_step"
    else
        record_step_result "$step_record_pv2_timer" "false" "$(end_step_timer "$step_record_pv2_timer")" "$pv2_http_code" "$pv2_response_body" "$timestamp_step"
    fi
    
    # 1단계: PV 2개 생성 - PV1과 PV2 모두 성공해야 전체 성공
    echo ""
    if [[ "$pv1_post_success" == "true" && "$pv1_get_success" == "true" && "$pv2_post_success" == "true" && "$pv2_get_success" == "true" ]]; then
        ((stage_success_count++))
        ((success_count++))
        vl_log_phase_pass
    else
        ((failure_count++))
        local error_message="PV1/PV2 생성 중 하나 이상 실패"
        local failure_http_code=""
        if [[ "$pv1_post_success" != "true" || "$pv1_get_success" != "true" ]]; then
            failure_http_code="$pv1_http_code"
        else
            failure_http_code="$pv2_http_code"
        fi
        record_failure "1.(INT-VLA-028) PV 2개 생성" "$failure_http_code" "$error_message"
        vl_log_phase_fail
    fi
    
    vl_log_phase_sep
    # =============================================================================
    # 2. PV 상태 확인
    # =============================================================================
    vl_log_phase_header "2.(INT-VLA-028) PV Available(Bound) 상태 확인"
    
    ((step_count++))
    local step_name="2-1. [AT-VLA-S02-019] PV Available(Bound) 상태 확인"
    vl_log_step_open_wait "$step_name" "PV 상태 확인을 위해 5초 대기중.." 5
    
    # PV1 상태 확인
    local pv1_response=$(api_get_with_status "/persistentvolumes/$resource_prefix-pv1" "PV1 상태 확인")
    parse_api_response "$pv1_response"
    local pv1_http_code="$API_PARSE_HTTP_CODE"
    local pv1_response_body="$API_PARSE_RESPONSE_BODY"
    local pv1_success_field=$(echo "$pv1_response_body" | jq -r '.success // empty' 2>/dev/null)

    local pv1_success=false
    if [[ "$pv1_success_field" == "true" ]]; then
        local pv1_status=$(echo "$pv1_response_body" | jq -r '.data.data.data.status.phase // .data.data.status.phase // .result.data.status.phase // empty' 2>/dev/null)
        if [[ "$pv1_status" == "Available" ]]; then
            echo "      ✅ PV1 상태: $pv1_status"
            pv1_success=true
        else
            echo "      ⚠️  PV1 상태: $pv1_status (Available 대기 중)"
            pv1_success=false
        fi
    else
        echo "      ⚠️  PV1 상태 확인 실패"
        pv1_success=false
    fi
    
    # PV2 상태 확인
    local pv2_response=$(api_get_with_status "/persistentvolumes/$resource_prefix-pv2" "PV2 상태 확인")
    parse_api_response "$pv2_response"
    local pv2_http_code="$API_PARSE_HTTP_CODE"
    local pv2_response_body="$API_PARSE_RESPONSE_BODY"
    local pv2_success_field=$(echo "$pv2_response_body" | jq -r '.success // empty' 2>/dev/null)
    
    local pv2_success=false
    if [[ "$pv2_success_field" == "true" ]]; then
        local pv2_status=$(echo "$pv2_response_body" | jq -r '.data.data.data.status.phase // .data.data.status.phase // .result.data.status.phase // empty' 2>/dev/null)
        if [[ "$pv2_status" == "Available" ]]; then
            echo "      ✅ PV2 상태: $pv2_status"
            pv2_success=true
        else
            echo "      ⚠️  PV2 상태: $pv2_status (Available 대기 중)"
            pv2_success=false
        fi
    else
        echo "      ⚠️  PV2 상태 확인 실패"
        pv2_success=false
    fi
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    echo ""
    # 2단계: PV 상태 확인 - PV1과 PV2 모두 Available이어야 성공
    if [[ "$pv1_success" == "true" && "$pv2_success" == "true" ]]; then
        ((success_count++))
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pv1_http_code" "" "$timestamp_step"
        ((stage_success_count++))
        vl_log_phase_pass
    else
        ((failure_count++))
        local error_message="PV1/PV2가 아직 Available되지 않음"
        local failure_http_code=""
        if [[ "$pv1_success" != "true" ]]; then
            failure_http_code="$pv1_http_code"
        else
            failure_http_code="$pv2_http_code"
        fi
        record_failure "$step_name" "$failure_http_code" "$error_message"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$failure_http_code" "$error_message" "$timestamp_step"
        vl_log_phase_fail
    fi
    
    vl_log_phase_sep
    # =============================================================================
    # 3. CronJob 생성
    # =============================================================================
    vl_log_phase_header "3.(INT-VLA-022) Cronjob 스케줄 작성"
    
    ((step_count++))
    local step_name="3-1. [AT-VLA-S02-001] [AT-VLA-S02-002] CronJob 생성 (POST/GET)"
    
    # Step 3-1: CronJob 생성 (POST)
    local step_name_cronjob_post="3-1. [AT-VLA-S02-001] CronJob 생성 (POST)"
    vl_log_step_open "$step_name_cronjob_post"
    start_step_timer "$step_name"
    # envsubst를 사용하여 템플릿에서 CronJob 데이터 로드
    local cronjob_data=$(envsubst < "$TEMPLATE_DIR/cronjob.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_success=false
    local get_success=false
    
    # POST: CronJob 생성
    local post_http_code=""
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/cronjobs" "$cronjob_data" "$step_name_cronjob_post" "CRONJOB" "$resource_prefix-cronjob"; then
        post_success=true
        post_http_code="$LAST_HTTP_CODE"
        vl_log_step_pass "$step_name_cronjob_post"
    else
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        ((failure_count++))
        vl_log_step_fail "$step_name_cronjob_post" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    fi
    
    echo ""
    # GET: 대단계 3의 두 번째 AT (S02-002)
    local step_name_cronjob_get="3-2. [AT-VLA-S02-002] CronJob 확인 (GET)"
    vl_log_step_open "$step_name_cronjob_get"
    start_step_timer "$step_name_cronjob_get"
    
    local get_response=$(api_get_with_status "/namespaces/$NAMESPACE/cronjobs/$resource_prefix-cronjob" "$step_name_cronjob_get")
    parse_api_response "$get_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    local get_success_field=$(echo "$response_body" | jq -r '.success // empty' 2>/dev/null)
    
    if [[ "$get_success_field" == "true" ]]; then
        get_success=true
        echo ""
        echo "    ✅ CronJob 생성 확인 완료: $resource_prefix-cronjob"
        
        # CronJob 정보 파싱
        echo "    CronJob 정보 파싱 결과:"
        
        # CronJob 이름 파싱
        local cronjob_name=$(echo "$response_body" | jq -r '.data.data.metadata.name // empty' 2>/dev/null)
        if [[ -n "$cronjob_name" && "$cronjob_name" != "null" ]]; then
            echo "      📌 CronJob 이름: $cronjob_name"
        fi
        
        # Namespace 파싱
        local namespace=$(echo "$response_body" | jq -r '.data.data.metadata.namespace // empty' 2>/dev/null)
        if [[ -n "$namespace" && "$namespace" != "null" ]]; then
            echo "      📦 Namespace: $namespace"
        fi
        
        # Schedule 파싱
        local schedule=$(echo "$response_body" | jq -r '.data.data.spec.schedule // empty' 2>/dev/null)
        if [[ -n "$schedule" && "$schedule" != "null" ]]; then
            echo "      ⏰ Schedule: $schedule"
        fi
        
        # Container 정보 파싱
        local container_name=$(echo "$response_body" | jq -r '.data.data.spec.jobTemplate.spec.template.spec.containers[0].name // empty' 2>/dev/null)
        if [[ -n "$container_name" && "$container_name" != "null" ]]; then
            echo "      🐳 컨테이너 이름: $container_name"
        fi
        
        # Image 파싱
        local image=$(echo "$response_body" | jq -r '.data.data.spec.jobTemplate.spec.template.spec.containers[0].image // empty' 2>/dev/null)
        if [[ -n "$image" && "$image" != "null" ]]; then
            echo "      🖼️ 이미지: $image"
        fi
        
        # Command 파싱
        local command=$(echo "$response_body" | jq -r '.data.data.spec.jobTemplate.spec.template.spec.containers[0].command // empty' 2>/dev/null)
        if [[ -n "$command" && "$command" != "null" ]]; then
            local command_str=$(echo "$command" | jq -r 'join(" ")' 2>/dev/null)
            if [[ -n "$command_str" && "$command_str" != "null" ]]; then
                echo "      🔧 명령어: $command_str"
            fi
        fi
        
        # Args 파싱 (command가 없을 경우)
        if [[ -z "$command" || "$command" == "null" ]]; then
            local args=$(echo "$response_body" | jq -r '.data.data.spec.jobTemplate.spec.template.spec.containers[0].args // empty' 2>/dev/null)
            if [[ -n "$args" && "$args" != "null" ]]; then
                local args_str=$(echo "$args" | jq -r 'join(" ")' 2>/dev/null)
                if [[ -n "$args_str" && "$args_str" != "null" ]]; then
                    echo "      🔧 명령어: $args_str"
                fi
            fi
        fi
        
        vl_log_step_pass "$step_name_cronjob_get"
    else
        echo "    ⚠️  CronJob 생성 확인 실패"
        get_success=false
        record_failure "$step_name_cronjob_get" "$http_code" "$response_body"
        ((failure_count++))
        vl_log_step_fail "$step_name_cronjob_get" "$http_code" "$response_body"
    fi
    
    # 3단계: CronJob POST+GET — 리포트용 combined step_name; 대단계 pass/fail은 서브스텝 pass와 별도
    echo ""
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((success_count++))
        ((stage_success_count++))
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$post_http_code" "" "$timestamp_step"
        vl_log_phase_pass
    else
        ((failure_count++))
        local error_message="CronJob POST 또는 GET 실패"
        local failure_http_code=""
        if [[ "$post_success" != "true" ]]; then
            failure_http_code="$post_http_code"
        else
            failure_http_code="$http_code"
        fi
        record_failure "$step_name" "$failure_http_code" "$error_message"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$failure_http_code" "$error_message" "$timestamp_step"
        vl_log_phase_fail
    fi
    
    vl_log_phase_sep
    # =============================================================================
    # 4.(INT-VLA-023) CronJob 실행 결과 — Job 확인 (AT 4-1, 대단계 번호는 AT 3-2 GET 과 겹치지 않게 함)
    # =============================================================================
    vl_log_phase_header "4.(INT-VLA-023) Cronjob 스케줄링에 따른 Job 생성 확인"
    
    # Step 4-1: CronJob Job 확인
    local step_name_cronjob_jobs="4-1. [AT-VLA-S02-003] CronJob Job 확인"
    vl_log_step_open "$step_name_cronjob_jobs"
    vl_log_wait "CronJob이 실행되어 Job과 Pod가 생성될 때까지 15분 대기 중..."
    echo "    -> CronJob 스케줄에 따라 Job이 생성되고 Pod가 실행됩니다."
    echo "    -> 현재 스케줄: $CRON_SCHEDULE (3분마다 실행)"
    echo "    -> 현재 시간: $(date '+%Y-%m-%d %H:%M:%S')"
    sleep 900  # 15분 = 900초
    echo ""
    start_step_timer "$step_name_cronjob_jobs"
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local cronjob_jobs_success=false
    local cronjob_pods_success=false
    
    # CronJob에 의해 생성된 Job 확인 (함수 사용)
    check_cronjob_jobs "$step_name_cronjob_jobs" "$resource_prefix-cronjob" "3" > /tmp/cronjob_jobs_result.tmp
    local cronjob_jobs_result=$(cat /tmp/cronjob_jobs_result.tmp)
    rm -f /tmp/cronjob_jobs_result.tmp
    
    # 결과 파싱: 응답 body(JSON)에 줄바꿈이 있으므로 첫 줄만으로 success/http_code 추출
    local first_line=$(echo "$cronjob_jobs_result" | head -1)
    local cronjob_jobs_success=$(echo "$first_line" | cut -d'|' -f1 | tr -d ' \n\r')
    local jobs_http_code=$(echo "$first_line" | cut -d'|' -f2 | tr -d ' \n\r')
    local jobs_response_body=$(echo "$cronjob_jobs_result" | cut -d'|' -f3-)
    
    echo ""
    # 4단계(표시): CronJob Job 확인 - 개수, 상태 모두 확인
    if [[ "$cronjob_jobs_success" == "true" ]]; then
        ((stage_success_count++))
        record_step_result "$step_name_cronjob_jobs" "true" "$(end_step_timer "$step_name_cronjob_jobs")" "$jobs_http_code" "" "$timestamp_step"
        vl_log_phase_pass
    else
        local error_message="Job 개수/상태 불일치 또는 Failed 포함"
        record_failure "$step_name_cronjob_jobs" "$jobs_http_code" "$error_message"
        record_step_result "$step_name_cronjob_jobs" "false" "$(end_step_timer "$step_name_cronjob_jobs")" "$jobs_http_code" "$error_message" "$timestamp_step"
        vl_log_phase_fail
    fi
    
    vl_log_phase_sep
    # =============================================================================
    # 5.(INT-VLA-024) Job 실행 및 CronJob Pod 확인 (AT 5-1)
    # =============================================================================
    vl_log_phase_header "5.(INT-VLA-024) Job 실행 및 Job 프로세스 진행 Pod 확인"
    
    # Step 5-1: CronJob Pod 확인
    local step_name_cronjob_pods="5-1. [AT-VLA-S02-004] CronJob Pod 확인"
    start_step_timer "$step_name_cronjob_pods"
    
    # CronJob에 의해 생성된 Pod 확인 (함수 사용)
    # 상태 기준: Running, Succeeded, Completed 모두 허용
    check_pods_by_owner "$step_name_cronjob_pods" "$resource_prefix-cronjob" "3" "CronJob에 의해 생성된 Pod" "Running|Succeeded|Completed" > /tmp/cronjob_pods_result.tmp
    local cronjob_pods_result=$(cat /tmp/cronjob_pods_result.tmp)
    rm -f /tmp/cronjob_pods_result.tmp
    
    # 결과 파싱을 더 안전하게 처리
    local cronjob_pods_success=$(echo "$cronjob_pods_result" | cut -d'|' -f1 | tr -d ' \n\r')
    local pods_http_code=$(echo "$cronjob_pods_result" | cut -d'|' -f2 | tr -d ' \n\r')
    local pods_response_body=$(echo "$cronjob_pods_result" | cut -d'|' -f3-)
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S')
    
    echo ""
    # 5단계(표시): CronJob Pod 확인 - 개수, 상태 모두 확인
    local stage3_ok=false
    if [[ "$cronjob_pods_success" == "true" ]]; then
        ((stage_success_count++))
        record_step_result "$step_name_cronjob_pods" "true" "$(end_step_timer "$step_name_cronjob_pods")" "$pods_http_code" "" "$timestamp_step"
        stage3_ok=true
    else
        local error_message="Pod 개수/상태 불일치"
        record_failure "$step_name_cronjob_pods" "$pods_http_code" "$error_message"
        record_step_result "$step_name_cronjob_pods" "false" "$(end_step_timer "$step_name_cronjob_pods")" "$pods_http_code" "$error_message" "$timestamp_step"
    fi
    
    # Cron 구간(📋 3·4·5) 전체 요약 → 대단계 pass/fail (요약 먼저, INT pass/fail 다음)
    if [[ "$stage3_ok" == true && "$post_success" == "true" && "$get_success" == "true" && "$cronjob_jobs_success" == "true" ]]; then
        vl_log_step_pass "CronJob 구간 요약: 생성·Job·Pod 검증 모두 성공"
    else
        vl_log_step_fail "CronJob 구간 요약: 생성·Job·Pod 중 일부 실패"
    fi
    if [[ "$cronjob_pods_success" == "true" ]]; then
        vl_log_phase_pass
    else
        vl_log_phase_fail
    fi
    
    sleep 10s  #job 생성 전 10초 대기
    vl_log_phase_sep
    # =============================================================================
    # 6. Job 생성 (정상 동작)
    # =============================================================================
    vl_log_phase_header "6.(INT-VLA-025) Job 단독 생성 및 실행(정상 동작)"
    
    ((step_count++))
    local step_name="6. [AT-VLA-S02-006] [AT-VLA-S02-007] [AT-VLA-S02-008] Job 정상동작 (POST/GET/Pod)"
    
    # Step 6-1: Job 생성 (POST)
    local step_name_job_success_post="6-1. [AT-VLA-S02-006] Job 생성 (정상 동작) (POST)"
    vl_log_step_open "$step_name_job_success_post"
    start_step_timer "$step_name"
    
    # envsubst를 사용하여 템플릿에서 Job 데이터 로드
    local job_data=$(envsubst < "$TEMPLATE_DIR/job-success.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_success=false
    local get_success=false
    
    # POST: Job 생성
    local post_http_code=""
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/jobs" "$job_data" "$step_name_job_success_post" "JOB1" "$resource_prefix-job-success"; then
        post_success=true
        post_http_code="$LAST_HTTP_CODE"
        vl_log_step_pass "$step_name_job_success_post"
    else
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        ((failure_count++))
        vl_log_step_fail "$step_name_job_success_post" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    fi
    
    echo ""
    # 6-2.GET: Job 확인
    local step_name_job_success_get="6-2. [AT-VLA-S02-007] Job 확인 (정상 동작) (GET)"
    vl_log_step_open_wait "$step_name_job_success_get" "Job이 생성되고 Command 수행 완료 될때까지 10초 대기..." 10
    echo ""
    
    # Job 확인 (함수 사용)
    check_job_by_label "$step_name_job_success_get" "$resource_prefix-job-success" "정상 동작 Job" > /tmp/job_success_result.tmp
    local job_result=$(cat /tmp/job_success_result.tmp)
    local get_success=$(echo "$job_result" | cut -d'|' -f1 | tr -d ' \n\r')
    local http_code=$(echo "$job_result" | cut -d'|' -f2 | tr -d ' \n\r')
    local response_body=$(echo "$job_result" | cut -d'|' -f3-)
    rm -f /tmp/job_success_result.tmp
    
    if [[ "$get_success" != "true" ]]; then
        record_failure "$step_name" "$http_code" "정상 동작 Job을 찾을 수 없습니다"
        ((failure_count++))
        vl_log_step_fail "$step_name_job_success_get" "$http_code" "정상 동작 Job을 찾을 수 없습니다"
    else
        vl_log_step_pass "$step_name_job_success_get"
    fi
    
    # POST와 GET 성공 여부 저장 (Pod 확인 후 최종 판정)
    local job_post_success="$post_success"
    local job_get_success="$get_success"
    local job_post_http_code="$post_http_code"
    local job_get_http_code="$http_code"
    local job_response_body="$response_body"
    
    # Step 6-3: Job에 의해 생성된 Pod 확인
    local step_name_job_success_pods="6-3. [AT-VLA-S02-008] Job에 의해 생성된 Pod 확인 (정상 동작)"
    vl_log_step_open "$step_name_job_success_pods"
    start_step_timer "$step_name_job_success_pods"
    
    echo ""
    echo -e "  🔍 Job에 의해 생성된 Pod 확인 중...\n"
    sleep 10s  #pod 확인 전 command 수행을 위한 10초 대기
    
    # Job에 의해 생성된 Pod 확인 (함수 사용)
    # 상태 기준: Running, Succeeded, Completed 모두 허용
    check_pods_by_owner "$step_name_job_success_pods" "$resource_prefix-job-success" "" "Job에 의해 생성된 Pod" "Running|Succeeded|Completed" > /tmp/job_success_pods_result.tmp
    local job_pods_result=$(cat /tmp/job_success_pods_result.tmp)
    rm -f /tmp/job_success_pods_result.tmp
    local pod_check_success=$(echo "$job_pods_result" | cut -d'|' -f1 | tr -d ' \n\r')
    local pods_http_code=$(echo "$job_pods_result" | cut -d'|' -f2 | tr -d ' \n\r')
    local pods_response_body=$(echo "$job_pods_result" | cut -d'|' -f3-)
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S')
    
    echo ""
    # 6단계: Job 생성 (정상 동작) - POST, GET, Pod GET 모두 성공해야 성공
    if [[ "$job_post_success" == "true" && "$job_get_success" == "true" && "$pod_check_success" == "true" ]]; then
        ((success_count++))
        vl_log_step_pass "$step_name_job_success_pods"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pods_http_code" "" "$timestamp_step"
        ((stage_success_count++))
        vl_log_phase_pass
    else
        ((failure_count++))
        local error_message="Job POST, Job GET, Pod GET 중 하나 이상 실패"
        record_failure "$step_name" "$pods_http_code" "$error_message"
        vl_log_step_fail "$step_name_job_success_pods" "$pods_http_code" "$error_message"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pods_http_code" "$error_message" "$timestamp_step"
        vl_log_phase_fail
    fi
    
    vl_log_phase_sep
    # =============================================================================
    # 7. Job 생성 (오류 동작)
    # =============================================================================
    vl_log_phase_header "7.(INT-VLA-026) Job 단독 생성 및 실행(오류 동작)"
    
    ((step_count++))
    local step_name="7. [AT-VLA-S02-010] [AT-VLA-S02-011] [AT-VLA-S02-012] Job 오류동작 (POST/GET/Pod)"
    
    # Step 7-1: Job 생성 (POST)
    local step_name_job_fail_post="7-1. [AT-VLA-S02-010] Job 생성 (오류 동작) (POST)"
    vl_log_step_open "$step_name_job_fail_post"
    start_step_timer "$step_name"
    
    # envsubst를 사용하여 템플릿에서 Job 데이터 로드
    local job_data=$(envsubst < "$TEMPLATE_DIR/job-fail.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_success=false
    local get_success=false
    
    # POST: Job 생성
    local post_http_code=""
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/jobs" "$job_data" "$step_name_job_fail_post" "JOB2" "$resource_prefix-job-fail"; then
        post_success=true
        post_http_code="$LAST_HTTP_CODE"
        vl_log_step_pass "$step_name_job_fail_post"
    else
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        ((failure_count++))
        vl_log_step_fail "$step_name_job_fail_post" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    fi
    
    echo ""
    # 7-2.GET: Job 확인
    local step_name_job_fail_get="7-2. [AT-VLA-S02-011] Job 확인 (오류 동작) (GET)"
    vl_log_step_open_wait "$step_name_job_fail_get" "Job이 생성되고 목록에 나타날 때까지 10초 대기..." 10
    echo ""
    
    # Job 확인 (함수 사용)
    check_job_by_label "$step_name_job_fail_get" "$resource_prefix-job-fail" "오류 동작 Job" > /tmp/job_fail_result.tmp
    local job_result=$(cat /tmp/job_fail_result.tmp)
    local get_success=$(echo "$job_result" | cut -d'|' -f1 | tr -d ' \n\r')
    local http_code=$(echo "$job_result" | cut -d'|' -f2 | tr -d ' \n\r')
    local response_body=$(echo "$job_result" | cut -d'|' -f3-)
    rm -f /tmp/job_fail_result.tmp
    
    if [[ "$get_success" != "true" ]]; then
        record_failure "$step_name" "$http_code" "오류 동작 Job을 찾을 수 없습니다"
        ((failure_count++))
        vl_log_step_fail "$step_name_job_fail_get" "$http_code" "오류 동작 Job을 찾을 수 없습니다"
    else
        vl_log_step_pass "$step_name_job_fail_get"
    fi
    
    # POST와 GET 성공 여부 저장 (Pod 확인 후 최종 판정)
    local job_post_success="$post_success"
    local job_get_success="$get_success"
    local job_post_http_code="$post_http_code"
    local job_get_http_code="$http_code"
    local job_response_body="$response_body"
    
    # Step 7-3: Job에 의해 생성된 Pod 확인
    local step_name_job_fail_pods="7-3. [AT-VLA-S02-012] Job에 의해 생성된 Pod 확인 (오류 동작)"
    vl_log_step_open "$step_name_job_fail_pods"
    start_step_timer "$step_name_job_fail_pods"
    
    echo ""
    echo "  🔍 Job에 의해 생성된 Pod 확인 중..."
    sleep 15s  #pod 확인 전 command 수행을 위한 15초 대기
    
    # Job에 의해 생성된 Pod 확인 (함수 사용)
    # 상태 기준: Failed, StartError만 허용
    check_pods_by_owner "$step_name_job_fail_pods" "$resource_prefix-job-fail" "" "Job에 의해 생성된 Pod" "Failed|StartError" > /tmp/job_fail_pods_result.tmp
    local job_pods_result=$(cat /tmp/job_fail_pods_result.tmp)
    rm -f /tmp/job_fail_pods_result.tmp
    local pod_check_success=$(echo "$job_pods_result" | cut -d'|' -f1 | tr -d ' \n\r')
    local pods_http_code=$(echo "$job_pods_result" | cut -d'|' -f2 | tr -d ' \n\r')
    local pods_response_body=$(echo "$job_pods_result" | cut -d'|' -f3-)
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    
    # 7단계: Job 생성 (오류 동작) - POST, GET, Pod GET 모두 성공해야 성공
    echo ""
    if [[ "$job_post_success" == "true" && "$job_get_success" == "true" && "$pod_check_success" == "true" ]]; then
        ((success_count++))
        vl_log_step_pass "$step_name_job_fail_pods"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pods_http_code" "" "$timestamp_step"
        ((stage_success_count++))
        vl_log_phase_pass
    else
        ((failure_count++))
        local error_message="Job POST, Job GET, Pod GET 중 하나 이상 실패"
        record_failure "$step_name" "$pods_http_code" "$error_message"
        vl_log_step_fail "$step_name_job_fail_pods" "$pods_http_code" "$error_message"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pods_http_code" "$error_message" "$timestamp_step"
        vl_log_phase_fail
    fi
    
    vl_log_phase_sep
    # =============================================================================
    # 8. DaemonSet 생성
    # =============================================================================
    vl_log_phase_header "8.(INT-VLA-027) DaemonSet 생성 및 수정"
    
    ((step_count++))
    local step_name="8. [AT-VLA-S02-014] [AT-VLA-S02-015] [AT-VLA-S02-016] DaemonSet (POST/GET/Pod)"
    
    # Step 8-1: DaemonSet 생성 (POST)
    local step_name_daemonset_post="8-1. [AT-VLA-S02-014] DaemonSet 생성 (POST)"
    vl_log_step_open "$step_name_daemonset_post"
    start_step_timer "$step_name"
    
    # envsubst를 사용하여 템플릿에서 DaemonSet 데이터 로드
    local daemonset_data=$(envsubst < "$TEMPLATE_DIR/daemonset.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_success=false
    local get_success=false
    
    # POST: DaemonSet 생성
    local post_http_code=""
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/daemonsets" "$daemonset_data" "$step_name_daemonset_post" "DAEMONSET" "$resource_prefix-daemonset"; then
        post_success=true
        post_http_code="$LAST_HTTP_CODE"
        vl_log_step_pass "$step_name_daemonset_post"
    else
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        ((failure_count++))
        vl_log_step_fail "$step_name_daemonset_post" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    fi
    
    echo ""
    # 8-2.GET: DaemonSet 확인
    local step_name_daemonset_get="8-2. [AT-VLA-S02-015] DaemonSet 확인 (GET)"
    sleep 10s  #pod 확인 전 command 수행을 위한 10초 대기
    vl_log_step_open "$step_name_daemonset_get"
    start_step_timer "$step_name_daemonset_get"
    echo ""
    
    local get_response=$(api_get_with_status "/namespaces/$NAMESPACE/daemonsets/$resource_prefix-daemonset" "$step_name_daemonset_get")
    parse_api_response "$get_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    local get_success_field=$(echo "$response_body" | jq -r '.success // empty' 2>/dev/null)
    
    echo ""
    if [[ "$get_success_field" == "true" ]]; then
        get_success=true
        echo "    ✅ DaemonSet 생성 확인 완료: $resource_prefix-daemonset"
        vl_log_step_pass "$step_name_daemonset_get"
    else
        echo "    ⚠️  DaemonSet 생성 확인 실패"
        get_success=false
        record_failure "$step_name_daemonset_get" "$http_code" "$response_body"
        ((failure_count++))
        vl_log_step_fail "$step_name_daemonset_get" "$http_code" "DaemonSet 생성 확인 실패"
    fi
    
    # POST와 GET 성공 여부 저장 (Pod 확인 후 최종 판정)
    local daemonset_post_success="$post_success"
    local daemonset_get_success="$get_success"
    local daemonset_post_http_code="$post_http_code"
    local daemonset_get_http_code="$http_code"
    local daemonset_response_body="$response_body"
    
    # Step 8-3: DaemonSet에 의해 생성된 Pod 확인
    local step_name_daemonset_pods="8-3. [AT-VLA-S02-016] DaemonSet에 의해 생성된 Pod 확인"
    vl_log_step_open "$step_name_daemonset_pods"
    start_step_timer "$step_name_daemonset_pods"
    
    local daemonset_expected_pods="${NODE_NUM:-}"
    local _sched_count=""
    if _sched_count=$(viol_count_nodes_without_noschedule_taint "$step_name_daemonset_pods"); then
        if [[ -n "$_sched_count" && "$_sched_count" =~ ^[0-9]+$ ]]; then
            daemonset_expected_pods="$_sched_count"
            echo "        기대 Pod 수: Worker 중 NoSchedule taint 없는 노드 ${_sched_count}개 (환경변수 NODE_NUM=${NODE_NUM:-미설정} 참고)"
        fi
    else
        echo "        ⚠️  API로 Worker 스케줄 가능 노드 수를 구하지 못해 NODE_NUM(${NODE_NUM:-미설정})을 기대값으로 사용합니다."
    fi
    echo ""
    
    # DaemonSet에 의해 생성된 Pod 확인 (함수 사용)
    # 상태 기준: Running, Succeeded, Completed 모두 허용
    check_pods_by_owner "$step_name_daemonset_pods" "$resource_prefix-daemonset" "$daemonset_expected_pods" "DaemonSet에 의해 생성된 Pod" "Running|Succeeded|Completed" > /tmp/daemonset_pods_result.tmp
    local daemonset_pods_result=$(cat /tmp/daemonset_pods_result.tmp)
    rm -f /tmp/daemonset_pods_result.tmp
    local pod_check_success=$(echo "$daemonset_pods_result" | cut -d'|' -f1 | tr -d ' \n\r')
    local pods_http_code=$(echo "$daemonset_pods_result" | cut -d'|' -f2 | tr -d ' \n\r')
    local pods_response_body=$(echo "$daemonset_pods_result" | cut -d'|' -f3-)
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S')
    
    # 8단계: DaemonSet 생성 - POST, GET, Pod GET 모두 성공해야 성공
    echo ""
    if [[ "$daemonset_post_success" == "true" && "$daemonset_get_success" == "true" && "$pod_check_success" == "true" ]]; then
        ((success_count++))
        vl_log_step_pass "$step_name_daemonset_pods"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pods_http_code" "" "$timestamp_step"
        ((stage_success_count++))
        vl_log_phase_pass
    else
        ((failure_count++))
        local error_message="DaemonSet POST, DaemonSet GET, Pod GET 중 하나 이상 실패"
        record_failure "$step_name" "$pods_http_code" "$error_message"
        vl_log_step_fail "$step_name_daemonset_pods" "$pods_http_code" "$error_message"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pods_http_code" "$error_message" "$timestamp_step"
        vl_log_phase_fail
    fi
    
    vl_log_phase_sep
    # =============================================================================
    # 9. StatefulSet 생성
    # =============================================================================
    vl_log_phase_header "9.(INT-VLA-029) StatefulSet 생성 및 수정"
    
    ((step_count++))
    local step_name="9. [AT-VLA-S02-020] [AT-VLA-S02-021] [AT-VLA-S02-022] [AT-VLA-S02-023] StatefulSet (POST/GET/Pod/PVC)"
    
    # Step 9-1: StatefulSet 생성 (POST)
    local step_name_statefulset_post="9-1. [AT-VLA-S02-020] StatefulSet 생성 (POST)"
    vl_log_step_open "$step_name_statefulset_post"
    start_step_timer "$step_name"
    
    # envsubst를 사용하여 템플릿에서 StatefulSet 데이터 로드
    local statefulset_data=$(envsubst < "$TEMPLATE_DIR/statefulset.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_success=false
    local get_success=false
    
    # POST: StatefulSet 생성
    local post_http_code=""
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/statefulsets" "$statefulset_data" "$step_name_statefulset_post" "STATEFULSET" "$resource_prefix-statefulset"; then
        post_success=true
        post_http_code="$LAST_HTTP_CODE"
        vl_log_step_pass "$step_name_statefulset_post"
    else
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        ((failure_count++))
        vl_log_step_fail "$step_name_statefulset_post" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    fi
    
    echo ""
    local step_name_statefulset_get="9-2. [AT-VLA-S02-021] StatefulSet 확인 (GET)"
    vl_log_step_open_wait "$step_name_statefulset_get" "StatefulSet 생성 후 command 수행 및 PVC 생성 될 때까지 15초 대기..." 15
    
    local get_response=$(api_get_with_status "/namespaces/$NAMESPACE/statefulsets/$resource_prefix-statefulset" "$step_name_statefulset_get")
    parse_api_response "$get_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    local get_success_field=$(echo "$response_body" | jq -r '.success // empty' 2>/dev/null)
    
    echo ""
    if [[ "$get_success_field" == "true" ]]; then
        get_success=true
        echo "    ✅ StatefulSet 생성 확인 완료: $resource_prefix-statefulset"
        vl_log_step_pass "$step_name_statefulset_get"
    else
        echo "    ⚠️  StatefulSet 생성 확인 실패"
        get_success=false
        record_failure "$step_name_statefulset_get" "$http_code" "$response_body"
        ((failure_count++))
        vl_log_step_fail "$step_name_statefulset_get" "$http_code" "StatefulSet 생성 확인 실패"
    fi
    
    echo ""

    # POST와 GET 성공 여부 저장 (Pod 확인 후 최종 판정)
    local statefulset_post_success="$post_success"
    local statefulset_get_success="$get_success"
    local statefulset_post_http_code="$post_http_code"
    local statefulset_get_http_code="$http_code"
    local statefulset_response_body="$response_body"
    
    # Step 9-3: StatefulSet에 의해 생성된 Pod 확인
    local step_name_statefulset_pods="9-3. [AT-VLA-S02-022] StatefulSet에 의해 생성된 Pod 확인"
    vl_log_step_open "$step_name_statefulset_pods"
    start_step_timer "$step_name_statefulset_pods"
    
    
    # StatefulSet에 의해 생성된 Pod 확인 (함수 사용)
    # 상태 기준: Running, Succeeded, Completed 모두 허용
    check_pods_by_owner "$step_name_statefulset_pods" "$resource_prefix-statefulset" "2" "StatefulSet에 의해 생성된 Pod" "Running|Succeeded|Completed" > /tmp/statefulset_pods_result.tmp
    local statefulset_pods_result=$(cat /tmp/statefulset_pods_result.tmp)
    rm -f /tmp/statefulset_pods_result.tmp
    local pod_check_success=$(echo "$statefulset_pods_result" | cut -d'|' -f1 | tr -d ' \n\r')
    local pods_http_code=$(echo "$statefulset_pods_result" | cut -d'|' -f2 | tr -d ' \n\r')
    local pods_response_body=$(echo "$statefulset_pods_result" | cut -d'|' -f3-)
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S')
    
    if [[ "$pod_check_success" == "true" ]]; then
        vl_log_step_pass "$step_name_statefulset_pods"
    else
        vl_log_step_fail "$step_name_statefulset_pods" "$pods_http_code" "StatefulSet Pod 확인 실패"
    fi
    
    # Step 9-4: StatefulSet에 의해 생성된 PVC 확인
    echo ""
    local step_name_statefulset_pvcs="9-4. [AT-VLA-S02-023] StatefulSet에 의해 생성된 PVC 확인"
    vl_log_step_open "$step_name_statefulset_pvcs"
    start_step_timer "$step_name_statefulset_pvcs"
    
    # StatefulSet에 의해 생성된 PVC 확인 (함수 사용)
    check_statefulset_pvcs "$step_name_statefulset_pvcs" "$resource_prefix-statefulset" > /tmp/statefulset_pvcs_result.tmp
    local statefulset_pvcs_result=$(cat /tmp/statefulset_pvcs_result.tmp)
    rm -f /tmp/statefulset_pvcs_result.tmp
    local pvc_check_success=$(echo "$statefulset_pvcs_result" | cut -d'|' -f1 | tr -d ' \n\r')
    local pvcs_http_code=$(echo "$statefulset_pvcs_result" | cut -d'|' -f2 | tr -d ' \n\r')
    local pvcs_response_body=$(echo "$statefulset_pvcs_result" | cut -d'|' -f3-)
    local pvc_names=$(echo "$statefulset_pvcs_result" | cut -d'|' -f4 | tr -d ' \n\r')
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S')
    
    if [[ "$pvc_check_success" == "true" ]]; then
        vl_log_step_pass "$step_name_statefulset_pvcs"
    else
        vl_log_step_fail "$step_name_statefulset_pvcs" "$pvcs_http_code" "StatefulSet PVC 확인 실패"
    fi
    
    # 9단계: StatefulSet 생성 - POST, GET, Pod GET, PVC GET 모두 성공해야 성공
    echo ""
    if [[ "$statefulset_post_success" == "true" && "$statefulset_get_success" == "true" && "$pod_check_success" == "true" && "$pvc_check_success" == "true" ]]; then
        ((success_count++))
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pvcs_http_code" "" "$timestamp_step"
        ((stage_success_count++))
        if [[ -n "$pvc_names" ]]; then
            echo "  📦 생성된 PVC: $pvc_names"
            add_pvc_names_to_ids "$pvc_names" "$resource_prefix"
        fi
        vl_log_phase_pass
    else
        ((failure_count++))
        local error_message="StatefulSet POST, StatefulSet GET, Pod GET, PVC GET 중 하나 이상 실패"
        record_failure "$step_name" "$pvcs_http_code" "$error_message"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pvcs_http_code" "$error_message" "$timestamp_step"
        # 9단계가 실패하더라도 PVC가 생성되었다면 ids.env에 추가
        if [[ -n "$pvc_names" ]]; then
            add_pvc_names_to_ids "$pvc_names" "$resource_prefix"
        fi
        vl_log_phase_fail
    fi
    
    vl_log_phase_sep
    # =============================================================================
    # 시나리오 완료
    # =============================================================================
    
    local duration=$(end_scenario_timer "$scenario_name")
    local stage_failure_count=$((stage_count - stage_success_count))

    echo ""
    ui_divider thin "${VL_LOG_PHASE_DIVIDER_WIDTH:-100}"
    echo "✅ 생성된 리소스들:"
    echo " * PV1: $resource_prefix-pv1"
    echo " * PV2: $resource_prefix-pv2"
    echo " * CronJob: $resource_prefix-cronjob"
    echo " * Job (정상 동작): $resource_prefix-job-success"
    echo " * Job (오류 동작): $resource_prefix-job-fail"
    echo " * DaemonSet: $resource_prefix-daemonset"
    echo " * StatefulSet: $resource_prefix-statefulset"
    if [[ -n "$pvc_names" ]]; then
        echo " * PVC ( by.statefulset): $pvc_names"
    fi

    print_scenario_result "$scenario_name" "$duration" "$stage_count" "$stage_success_count" "$stage_failure_count"

    local _success=0
    [[ $stage_failure_count -eq 0 ]] && _success=1

    if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
        if tc_report_write_final; then
            echo -e "\n ${CYAN}📊 TC 리포트 디렉터리: $TC_REPORT_RUN_DIR${NC}"
            echo -e "${CYAN}   · $(basename "$TC_REPORT_API_CSV") / $(basename "$TC_REPORT_POST_CSV") / $(basename "$TC_REPORT_FINAL_CSV")${NC} \n"
        fi
    fi
    finish_scenario_with_logging "$scenario_name" "$_success" 0
}
