#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 1: 기본 리소스 생성 및 배포 자동화
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
# shellcheck disable=SC1091
source "$PROJECT_ROOT/scripts/scenarios/create/scenario_1_create_sub.sh"

# 템플릿 디렉토리 설정
TEMPLATE_DIR="$PROJECT_ROOT/templates/s1"

# =============================================================================
# 기본 리소스 생성 및 배포 자동화 시나리오
# =============================================================================

scenario_1_basic_resources_create() {
    local scenario_name="1. 기본 리소스 생성·배포 및 스케줄 백업/복원"
    start_scenario_common "$scenario_name" "scenario_1_create" "create"
    start_create_scenario_resources "$scenario_name" "bqa-s1"

    if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
        tc_report_init scenario_1
        {
            echo "export VIOLA_TC_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
            echo "export VIOLA_S1_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
            echo "export TC_REPORT_RUN_DIR=\"$TC_REPORT_RUN_DIR\""
            echo "export VIOLA_TC_REPORT_ENVIRONMENT=$(printf '%q' "${TC_REPORT_ENVIRONMENT:-내부망}")"
        } >>"$PROJECT_ROOT/config/ids/ids.env"
    fi

    # =============================================================================
    # 공통 변수 설정
    # =============================================================================

    export NAMESPACE="$NAMESPACE"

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
    export CONTAINER_NAME="$CONTAINER_NAME"
    export IMAGE="$IMAGE_A"
    export WORKER_NODE_NAME="$WorkerNodeName"
    export MOUNT_PATH="/tmp/share/senario"

    export RESOURCEQUOTA_NAME="$resource_prefix-quota"
    export POD_LIMIT="4"

    # 시나리오 1 메인 단계 수 (결과 요약용, 서브스텝이 아닌 1~16단계 기준)
    local stage_count=16
    local stage_success_count=0

    # =============================================================================
    # 1. ConfigMap 생성 및 환경변수 값 적용
    # =============================================================================
    echo -e "${CYAN}📋 1.(INT-VLA-001) Configmap 생성 및 환경변수 값 적용${NC}"
    
    # Step 1: ConfigMap 생성 및 확인
    ((step_count++))
    local step_post="1-1. [AT-VLA-S01-001] ConfigMap 생성 (POST)"
    start_step_timer "$step_post"

    
    # envsubst를 사용하여 템플릿에서 ConfigMap 데이터 로드
    local configmap_data=$(envsubst < "$TEMPLATE_DIR/configmap.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_success=false
    local get_success=false
    
    # POST: ConfigMap 생성
    local post_http_code=""
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/configmaps" "$configmap_data" "$step_post" "CONFIGMAP" "$resource_prefix-configmap"; then
        post_success=true
        # 실제 HTTP 응답 코드 사용
        post_http_code="$LAST_HTTP_CODE"
    else
        # 실패 정보 수집
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        local error_message="$LAST_FAILURE_MESSAGE"
        # 에러 메시지가 비어있으면 기본 메시지 사용
        if [[ -z "$error_message" || "$error_message" == "null" ]]; then
            error_message="ConfigMap 생성 실패"
        fi
        record_failure "$step_post" "$LAST_FAILURE_HTTP_CODE" "$error_message"
        ((failure_count++))
    fi

    if [[ "$post_success" == "true" ]]; then
        record_step_result "$step_post" "true" "$(end_step_timer "$step_post")" "$post_http_code" "" "$timestamp_step"
    else
        record_step_result "$step_post" "false" "$(end_step_timer "$step_post")" "$post_http_code" "${error_message:-}" "$timestamp_step"
    fi
    
    # GET: ConfigMap 확인 (대기 후)
    echo ""
    echo -e "  ⏳ ConfigMap 확인 대기 중...\n"
    sleep 2
    
    # api_get_with_status 함수 활용
    local step_get="1-2. [AT-VLA-S01-002] ConfigMap 확인 (GET)"
    start_step_timer "$step_get"

    local get_response=$(api_get_with_status "/namespaces/$NAMESPACE/configmaps/$resource_prefix-configmap" "$step_get")
    parse_api_response "$get_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    local success_field=$(echo "$response_body" | jq -r '.success // empty' 2>/dev/null)
    
    if [[ "$success_field" == "true" ]]; then
        vl_http_echo_step_line "$step_get"
        echo "  📥 GET 성공 -> ConfigMap 확인 완료 "
        
        # ConfigMap data 파싱
        echo "    📋 ConfigMap Data:"
        
        # 다양한 경로에서 data 찾기 시도
        local app_config=$(echo "$response_body" | jq -r '.data.data.data.APP_CONFIG // .data.data.APP_CONFIG // .result.data.APP_CONFIG // .data.APP_CONFIG // .value.data.APP_CONFIG // empty' 2>/dev/null)
        local app_url=$(echo "$response_body" | jq -r '.data.data.data.APP_URL // .data.data.APP_URL // .result.data.APP_URL // .data.APP_URL // .value.data.APP_URL // empty' 2>/dev/null)
        
        if [[ -n "$app_config" && "$app_config" != "null" ]]; then
            echo "      ✅ APP_CONFIG: $app_config"
        fi
        
        if [[ -n "$app_url" && "$app_url" != "null" ]]; then
            echo "      ✅ APP_URL: $app_url"
        fi
        
        if [[ -z "$app_config" || "$app_config" == "null" ]] && [[ -z "$app_url" || "$app_url" == "null" ]]; then
            echo "      ⚠️  ConfigMap에 data를 찾을 수 없습니다."
        fi
        
        get_success=true
    else
        # GET 실패 정보 수집
        vl_http_echo_step_line "$step_get"
        local error_message=$(echo "$response_body" | jq -r '.message // empty' 2>/dev/null)
        record_failure "$step_get (GET)" "$http_code" "$error_message"
        ((failure_count++))
    fi

    if [[ "$get_success" == "true" ]]; then
        record_step_result "$step_get" "true" "$(end_step_timer "$step_get")" "$http_code" "" "$timestamp_step"
    else
        record_step_result "$step_get" "false" "$(end_step_timer "$step_get")" "$http_code" "$response_body" "$timestamp_step"
    fi
    
    # POST와 GET 모두 성공해야 전체 성공
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((success_count++))
    fi

    echo ""
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 1단계 완료: ConfigMap 생성 및 확인 성공!${NC}"
    else
        echo -e "  ${RED}❌ 1단계 실패: ConfigMap 생성 또는 확인 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 2. Secret 생성 및 환경변수 값 적용
    # =============================================================================
    echo -e "${CYAN}📋 2.(INT-VLA-002) secret 생성 및 환경변수 값 적용${NC}"
    
    # Step 2: Secret 생성 및 확인
    ((step_count++))
    local step_post="2-1. [AT-VLA-S01-003] Secret 생성 (POST)"
    start_step_timer "$step_post"
    
    # envsubst를 사용하여 템플릿에서 Secret 데이터 로드
    local secret_data=$(envsubst < "$TEMPLATE_DIR/k8s_secret.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_success=false
    local get_success=false
    
    # POST: Secret 생성
    local post_http_code=""
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/secrets" "$secret_data" "$step_post" "SECRET" "$resource_prefix-secret"; then
        post_success=true
        # 실제 HTTP 응답 코드 사용
        post_http_code="$LAST_HTTP_CODE"
    else
        # 실패 정보 수집
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        local error_message="$LAST_FAILURE_MESSAGE"
        # 에러 메시지가 비어있으면 기본 메시지 사용
        if [[ -z "$error_message" || "$error_message" == "null" ]]; then
            error_message="Secret 생성 실패"
        fi
        record_failure "$step_post" "$LAST_FAILURE_HTTP_CODE" "$error_message"
        ((failure_count++))
    fi

    if [[ "$post_success" == "true" ]]; then
        record_step_result "$step_post" "true" "$(end_step_timer "$step_post")" "$post_http_code" "" "$timestamp_step"
    else
        record_step_result "$step_post" "false" "$(end_step_timer "$step_post")" "$post_http_code" "${error_message:-}" "$timestamp_step"
    fi
    
    # GET: Secret 확인 (대기 후)
    echo ""
    echo -e "  ⏳ Secret 확인 대기 중...\n"
    sleep 2
    
    # api_get_with_status 함수 활용
    local step_get="2-2. [AT-VLA-S01-004] Secret 확인 (GET)"
    start_step_timer "$step_get"
    local get_response=$(api_get_with_status "/namespaces/$NAMESPACE/secrets/$resource_prefix-secret" "$step_get")
    parse_api_response "$get_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    local success_field=$(echo "$response_body" | jq -r '.success // empty' 2>/dev/null)
    
    if [[ "$success_field" == "true" ]]; then
        vl_http_echo_step_line "$step_get"
        echo "  📥 GET 성공 -> Secret 확인 완료 "
        
        # Secret data 파싱
        echo "    🔐 Secret Data:"
        
        # 다양한 경로에서 data 찾기 시도
        local username=$(echo "$response_body" | jq -r '.data.data.data.username // .data.data.username // .result.data.username // .data.username // .value.data.username // empty' 2>/dev/null)
        local password=$(echo "$response_body" | jq -r '.data.data.data.password // .data.data.password // .result.data.password // .data.password // .value.data.password // empty' 2>/dev/null)
        
        if [[ -n "$username" && "$username" != "null" ]]; then
            local username_decoded=$(echo "$username" | base64 -d 2>/dev/null || echo "디코딩 실패")
            echo "      ✅ \"username\": \"$username\" (decoded: $username_decoded)"
        fi
        
        if [[ -n "$password" && "$password" != "null" ]]; then
            local password_decoded=$(echo "$password" | base64 -d 2>/dev/null || echo "디코딩 실패")
            echo "      ✅ \"password\": \"$password\" (decoded: $password_decoded)"
        fi
        
        if [[ -z "$username" || "$username" == "null" ]] && [[ -z "$password" || "$password" == "null" ]]; then
            echo "      ⚠️  Secret에 data를 찾을 수 없습니다."
        fi
        
        get_success=true
    else
        # GET 실패 정보 수집
        vl_http_echo_step_line "$step_get"
        local error_message=$(echo "$response_body" | jq -r '.message // empty' 2>/dev/null)
        record_failure "$step_get (GET)" "$http_code" "$error_message"
        ((failure_count++))
    fi

    if [[ "$get_success" == "true" ]]; then
        record_step_result "$step_get" "true" "$(end_step_timer "$step_get")" "$http_code" "" "$timestamp_step"
    else
        record_step_result "$step_get" "false" "$(end_step_timer "$step_get")" "$http_code" "$response_body" "$timestamp_step"
    fi
    
    # POST와 GET 모두 성공해야 전체 성공
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((success_count++))
    fi

    echo ""
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 2단계 완료: Secret 생성 및 확인 성공!${NC}"
    else
        echo -e "  ${RED}❌ 2단계 실패: Secret 생성 또는 확인 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 3. PVC Create
    # =============================================================================
    echo -e "${CYAN}📋 3.(INT-VLA-003) pvc 생성${NC}"
    
    # Step 3-1: PVC 생성 (POST)
    ((step_count++))
    local step_name="3-1. [AT-VLA-S01-005] PVC 생성 (POST)"
    start_step_timer "$step_name"

    # envsubst를 사용하여 템플릿에서 PVC 데이터 로드
    local pvc_data=$(envsubst < "$TEMPLATE_DIR/pvc.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_http_code=""
    local step3_ok=false
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/persistentvolumeclaims" "$pvc_data" "$step_name" "PVC" "$resource_prefix-pvc"; then
        step3_ok=true
        ((success_count++))
        post_http_code="$LAST_HTTP_CODE"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$post_http_code" "" "$timestamp_step"
    else
        ((failure_count++))
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        local error_message="$LAST_FAILURE_MESSAGE"
        # 에러 메시지가 비어있으면 기본 메시지 사용
        if [[ -z "$error_message" || "$error_message" == "null" ]]; then
            error_message="PVC 생성 실패"
        fi
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$error_message"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$post_http_code" "$response_body" "$timestamp_step"
    fi
    
    echo ""
    if [[ "$step3_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 3단계 완료: PVC 생성 성공!${NC}"
    else
        echo -e "  ${RED}❌ 3단계 실패: PVC 생성 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 4. PV Create
    # =============================================================================
    echo -e "${CYAN}📋 4.(INT-VLA-004) pv 생성${NC}"
    
    # Step 4-1: PV 생성 (POST)
    ((step_count++))
    local step_name="4-1. [AT-VLA-S01-006] PV 생성 (POST)"
    start_step_timer "$step_name"
    
    # envsubst를 사용하여 템플릿에서 PV 데이터 로드
    local pv_data=$(envsubst < "$TEMPLATE_DIR/pv.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_http_code=""
    local step4_ok=false
    if call_api_post_with_parsing "/persistentvolumes" "$pv_data" "$step_name" "PV" "$resource_prefix-pv"; then
        step4_ok=true
        ((success_count++))
        post_http_code="$LAST_HTTP_CODE"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$post_http_code" "" "$timestamp_step"
    else
        ((failure_count++))
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        local error_message="$LAST_FAILURE_MESSAGE"
        # 에러 메시지가 비어있으면 기본 메시지 사용
        if [[ -z "$error_message" || "$error_message" == "null" ]]; then
            error_message="PV 생성 실패"
        fi
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$error_message"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$post_http_code" "$response_body" "$timestamp_step"
    fi
    
    echo ""
    if [[ "$step4_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 4단계 완료: PV 생성 성공!${NC}"
    else
        echo -e "  ${RED}❌ 4단계 실패: PV 생성 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 5. PV/PVC Bounding Check
    # =============================================================================
    echo -e "${CYAN}📋 5.(INT-VLA-005) pv/pvc 바운딩 확인${NC}"
    
    # PV/PVC Bound 상태 확인을 위한 대기
    echo "  ⏳ PV/PVC Bound 상태 확인을 위해 20초 대기 중..."
    echo "    -> PV와 PVC가 서로 연결되는데 시간이 필요합니다."
    sleep 20
    echo ""
    
    # Step 5: PV/PVC Bound 상태 확인
    ((step_count++))
    local step_name="5-1. [AT-VLA-S01-007] PV/PVC 바인딩 확인 (GET)"
    start_step_timer "$step_name"
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local pv_success=false
    local pvc_success=false
    
    # PV GET 요청
    local pv_response=$(api_get_with_status "/persistentvolumes/$resource_prefix-pv" "$step_name")
    parse_api_response "$pv_response"
    local pv_http_code="$API_PARSE_HTTP_CODE"
    local pv_response_body="$API_PARSE_RESPONSE_BODY"
    local pv_success_field=$(echo "$pv_response_body" | jq -r '.success // empty' 2>/dev/null)
    
    if [[ "$pv_success_field" == "true" ]]; then
        vl_http_echo_step_line "$step_name"
        echo "  📥 PV GET 성공 -> PV 확인 완료 "
        
        # PV 상태 파싱
        echo "    💾 PV 상태 확인:"
        local pv_status=$(echo "$pv_response_body" | jq -r '.data.data.data.status.phase // .data.data.status.phase // .result.data.status.phase // empty' 2>/dev/null)
        local pv_claim_ref=$(echo "$pv_response_body" | jq -r '.data.data.data.spec.claimRef.name // .data.data.spec.claimRef.name // .result.data.spec.claimRef.name // empty' 2>/dev/null)
        
        if [[ -n "$pv_status" && "$pv_status" != "null" ]]; then
            echo "      ✅ PV Status: $pv_status"
            
            if [[ "$pv_status" == "Bound" ]]; then
                if [[ -n "$pv_claim_ref" && "$pv_claim_ref" != "null" ]]; then
                    echo "      ✅ PV가 PVC와 Bound됨: $pv_claim_ref"
                    pv_success=true
                else
                    echo "      ⚠️  PV가 Bound 상태이지만 ClaimRef 정보가 없습니다."
                fi
            else
                echo "      ⚠️  PV가 아직 Bound되지 않음 (Status: $pv_status)"
            fi
        else
            echo "      ⚠️  PV 상태 정보를 찾을 수 없습니다."
        fi
    else
        vl_http_echo_step_line "$step_name"
        echo "  ❌ PV GET 실패: HTTP $pv_http_code"
        local error_message=$(echo "$pv_response_body" | jq -r '.message // empty' 2>/dev/null)
        record_failure "$step_name" "$pv_http_code" "$error_message"
    fi
    
    echo ""

    # PVC GET 요청
    local pvc_response=$(api_get_with_status "/namespaces/$NAMESPACE/persistentvolumeclaims/$resource_prefix-pvc" "$step_name")
    parse_api_response "$pvc_response"
    local pvc_http_code="$API_PARSE_HTTP_CODE"
    local pvc_response_body="$API_PARSE_RESPONSE_BODY"
    local pvc_success_field=$(echo "$pvc_response_body" | jq -r '.success // empty' 2>/dev/null)
    
    if [[ "$pvc_success_field" == "true" ]]; then
        vl_http_echo_step_line "$step_name"
        echo "  📥 PVC GET 성공 -> PVC 확인 완료 "
        
        # PVC 상태 파싱
        echo "    💾 PVC 상태 확인:"
        local pvc_status=$(echo "$pvc_response_body" | jq -r '.data.data.data.status.phase // .data.data.status.phase // .result.data.status.phase // empty' 2>/dev/null)
        local pvc_volume_name=$(echo "$pvc_response_body" | jq -r '.data.data.data.spec.volumeName // .data.data.spec.volumeName // .result.data.spec.volumeName // empty' 2>/dev/null)
        
        if [[ -n "$pvc_status" && "$pvc_status" != "null" ]]; then
            echo "      ✅ PVC Status: $pvc_status"
            
            if [[ "$pvc_status" == "Bound" ]]; then
                if [[ -n "$pvc_volume_name" && "$pvc_volume_name" != "null" ]]; then
                    echo "      ✅ PVC가 PV와 Bound됨: $pvc_volume_name"
                    pvc_success=true
                else
                    echo "      ⚠️  PVC가 Bound 상태이지만 VolumeName 정보가 없습니다."
                fi
            else
                echo "      ⚠️  PVC가 아직 Bound되지 않음 (Status: $pvc_status)"
            fi
        else
            echo "      ⚠️  PVC 상태 정보를 찾을 수 없습니다."
        fi
    else
        vl_http_echo_step_line "$step_name"
        echo "  ❌ PVC GET 실패: HTTP $pvc_http_code"
        local error_message=$(echo "$pvc_response_body" | jq -r '.message // empty' 2>/dev/null)
        record_failure "$step_name" "$pvc_http_code" "$error_message"
    fi
    
    # PV/PVC Bound 상태 종합 결과
    local step5_ok=false
    echo ""
    if [[ "$pv_success" == "true" && "$pvc_success" == "true" ]]; then
        step5_ok=true
        ((success_count++))
        # 성공 시 PV 또는 PVC의 HTTP 코드 사용 (둘 다 성공했으므로 PV HTTP 코드 사용)
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pv_http_code" "" "$timestamp_step"
        echo "  🎉 PV/PVC Bound 상태 확인 완료!"
    else
        echo "  ⏳ PV/PVC가 아직 Bound되지 않았습니다. 10초 더 대기 중..."
        sleep 10
        
        # 10초 후 다시 한 번 확인
        echo "  🔄 PV/PVC Bound 상태 재확인 중..."
        
        # PV 재확인
        local pv_retry_response=$(api_get_with_status "/persistentvolumes/$resource_prefix-pv" "$step_name")
        parse_api_response "$pv_retry_response"
        local pv_retry_http_code="$API_PARSE_HTTP_CODE"
        local pv_retry_response_body="$API_PARSE_RESPONSE_BODY"
        local pv_retry_success_field=$(echo "$pv_retry_response_body" | jq -r '.success // empty' 2>/dev/null)
        
        local pv_retry_success=false
        if [[ "$pv_retry_success_field" == "true" ]]; then
            local pv_retry_status=$(echo "$pv_retry_response_body" | jq -r '.data.data.data.status.phase // .data.data.status.phase // .result.data.status.phase // empty' 2>/dev/null)
            local pv_retry_claim_ref=$(echo "$pv_retry_response_body" | jq -r '.data.data.data.spec.claimRef.name // .data.data.spec.claimRef.name // .result.data.spec.claimRef.name // empty' 2>/dev/null)
            
            if [[ "$pv_retry_status" == "Bound" && -n "$pv_retry_claim_ref" && "$pv_retry_claim_ref" != "null" ]]; then
                pv_retry_success=true
            fi
        fi
        
        # PVC 재확인
        local pvc_retry_response=$(api_get_with_status "/namespaces/$NAMESPACE/persistentvolumeclaims/$resource_prefix-pvc" "$step_name")
        parse_api_response "$pvc_retry_response"
        local pvc_retry_http_code="$API_PARSE_HTTP_CODE"
        local pvc_retry_response_body="$API_PARSE_RESPONSE_BODY"
        local pvc_retry_success_field=$(echo "$pvc_retry_response_body" | jq -r '.success // empty' 2>/dev/null)
        
        local pvc_retry_success=false
        if [[ "$pvc_retry_success_field" == "true" ]]; then
            local pvc_retry_status=$(echo "$pvc_retry_response_body" | jq -r '.data.data.data.status.phase // .data.data.status.phase // .result.data.status.phase // empty' 2>/dev/null)
            local pvc_retry_volume_name=$(echo "$pvc_retry_response_body" | jq -r '.data.data.data.spec.volumeName // .data.data.spec.volumeName // .result.data.spec.volumeName // empty' 2>/dev/null)
            
            if [[ "$pvc_retry_status" == "Bound" && -n "$pvc_retry_volume_name" && "$pvc_retry_volume_name" != "null" ]]; then
                pvc_retry_success=true
            fi
        fi
        
        # 재확인 결과 처리
        if [[ "$pv_retry_success" == "true" && "$pvc_retry_success" == "true" ]]; then
            step5_ok=true
            ((success_count++))
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pv_retry_http_code" "" "$timestamp_step"
            echo "  🎉 PV/PVC Bound 상태 확인 완료! (재확인 성공)"
        else
            ((failure_count++))
            local error_message="PV/PVC가 아직 Bound되지 않음 (재확인 실패)"
            # 실패 시 실패한 쪽의 HTTP 코드 사용
            local failure_http_code=""
            if [[ "$pv_retry_success" != "true" ]]; then
                failure_http_code="$pv_retry_http_code"
            else
                failure_http_code="$pvc_retry_http_code"
            fi
            record_failure "$step_name" "$failure_http_code" "$error_message"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$failure_http_code" "$error_message" "$timestamp_step"
            echo "  ⚠️  PV/PVC가 아직 Bound되지 않았습니다. (재확인 실패)"
        fi
    fi
    
    echo ""
    if [[ "$step5_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 5단계 완료: PV/PVC 바운딩 확인 성공!${NC}"
    else
        echo -e "  ${RED}❌ 5단계 실패: PV/PVC 바운딩 확인 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 6. Service Account Create
    # =============================================================================
    echo -e "${CYAN}📋 6.(INT-VLA-006) service account 생성${NC}"
    
    # Step 6-1: Service Account 생성 (POST)
    ((step_count++))
    local step_sa_post="6-1. [AT-VLA-S01-008] Service Account 생성 (POST)"
    start_step_timer "$step_sa_post"
    
    # envsubst를 사용하여 템플릿에서 ServiceAccount 데이터 로드
    local sa_data=$(envsubst < "$TEMPLATE_DIR/serviceaccount.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_success=false
    local post_http_code=""
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/serviceaccounts" "$sa_data" "$step_sa_post" "SERVICEACCOUNT" "$resource_prefix-sa"; then
        post_success=true
        post_http_code="$LAST_HTTP_CODE"
    else
        ((failure_count++))
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        local error_message="$LAST_FAILURE_MESSAGE"
        # 에러 메시지가 비어있으면 기본 메시지 사용
        if [[ -z "$error_message" || "$error_message" == "null" ]]; then
            error_message="ServiceAccount 생성 실패"
        fi
        record_failure "$step_sa_post" "$LAST_FAILURE_HTTP_CODE" "$error_message"
    fi

    if [[ "$post_success" == "true" ]]; then
        record_step_result "$step_sa_post" "true" "$(end_step_timer "$step_sa_post")" "$post_http_code" "" "$timestamp_step"
    else
        record_step_result "$step_sa_post" "false" "$(end_step_timer "$step_sa_post")" "$post_http_code" "${error_message:-}" "$timestamp_step"
    fi
    
    # Step 6-2: Service Account 확인 (GET)
    local step_name="6-2. [AT-VLA-S01-009] Service Account 확인 (GET)"
    start_step_timer "$step_name"
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local get_success=false
    
    # Service Account GET 요청
    local get_response=$(api_get_with_status "/namespaces/$NAMESPACE/serviceaccounts/$resource_prefix-sa" "$step_name")
    parse_api_response "$get_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    local success_field=$(echo "$response_body" | jq -r '.success // empty' 2>/dev/null)
    
    echo ""
    if [[ "$success_field" == "true" ]]; then
        vl_http_echo_step_line "$step_name"
        echo "  📥 Service Account GET 성공 -> Service Account 확인 완료 "
        
        # Service Account 정보 파싱
        echo "    👤 Service Account 정보:"
        local kind=$(echo "$response_body" | jq -r '.data.data.data.kind // .data.data.kind // .result.data.kind // empty' 2>/dev/null)
        local account_name=$(echo "$response_body" | jq -r '.data.data.data.metadata.name // .data.data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
        local namespace=$(echo "$response_body" | jq -r '.data.data.data.metadata.namespace // .data.data.metadata.namespace // .result.data.metadata.namespace // empty' 2>/dev/null)
        
        if [[ -n "$kind" && "$kind" != "null" ]]; then
            echo "      📦 kind: \"$kind\""
        fi
        
        if [[ -n "$account_name" && "$account_name" != "null" ]]; then
            echo "      🆔 Account_name: \"$account_name\""
        fi
        
        if [[ -n "$namespace" && "$namespace" != "null" ]]; then
            echo "      🌐 namespace: \"$namespace\""
        fi
        
        if [[ -z "$kind" || "$kind" == "null" ]] && [[ -z "$account_name" || "$account_name" == "null" ]] && [[ -z "$namespace" || "$namespace" == "null" ]]; then
            echo "      ⚠️  Service Account 정보를 찾을 수 없습니다."
        fi
        
        get_success=true
    else
        vl_http_echo_step_line "$step_name"
        echo "  ❌ GET 실패: HTTP $http_code"
        local error_message=$(echo "$response_body" | jq -r '.message // empty' 2>/dev/null)
        record_failure "$step_name" "$http_code" "$error_message"
    fi
    
    if [[ "$get_success" == "true" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$timestamp_step"
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$response_body" "$timestamp_step"
    fi
    
    # POST와 GET 모두 성공해야 전체 성공
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((success_count++))
    fi
    
    echo ""
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 6단계 완료: Service Account 생성 및 확인 성공!${NC}"
    else
        echo -e "  ${RED}❌ 6단계 실패: Service Account 생성 또는 확인 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 7. Role Create
    # =============================================================================
    echo -e "${CYAN}📋 7.(INT-VLA-007) role 생성${NC}"
    
    # Step 7-1: Role 생성 (POST)
    ((step_count++))
    local step_role_post="7-1. [AT-VLA-S01-010] Role 생성 (POST)"
    start_step_timer "$step_role_post"
    
    # envsubst를 사용하여 템플릿에서 Role 데이터 로드
    local role_data=$(envsubst < "$TEMPLATE_DIR/role.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_success=false
    local post_http_code=""
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/roles" "$role_data" "$step_role_post" "ROLE" "$resource_prefix-role"; then
        post_success=true
        post_http_code="$LAST_HTTP_CODE"
    else
        ((failure_count++))
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        local error_message="$LAST_FAILURE_MESSAGE"
        # 에러 메시지가 비어있으면 기본 메시지 사용
        if [[ -z "$error_message" || "$error_message" == "null" ]]; then
            error_message="Role 생성 실패"
        fi
        record_failure "$step_role_post" "$LAST_FAILURE_HTTP_CODE" "$error_message"
    fi

    if [[ "$post_success" == "true" ]]; then
        record_step_result "$step_role_post" "true" "$(end_step_timer "$step_role_post")" "$post_http_code" "" "$timestamp_step"
    else
        record_step_result "$step_role_post" "false" "$(end_step_timer "$step_role_post")" "$post_http_code" "${error_message:-}" "$timestamp_step"
    fi
    
    # Step 7-2: Role 확인 (GET)
    echo ""
    local step_name="7-2. [AT-VLA-S01-011] Role 확인 (GET)"
    start_step_timer "$step_name"
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local get_success=false
    
    # Role GET 요청
    local get_response=$(api_get_with_status "/namespaces/$NAMESPACE/roles/$resource_prefix-role" "$step_name")
    parse_api_response "$get_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    local success_field=$(echo "$response_body" | jq -r '.success // empty' 2>/dev/null)
    
    if [[ "$success_field" == "true" ]]; then
        vl_http_echo_step_line "$step_name"
        echo "  📥 GET 성공 -> Role 확인 완료 "
        
        # Role 정보 파싱
        echo "    🎯 Role 정보:"
        local role_name=$(echo "$response_body" | jq -r '.data.data.data.metadata.name // .data.data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
        local namespace=$(echo "$response_body" | jq -r '.data.data.data.metadata.namespace // .data.data.metadata.namespace // .result.data.metadata.namespace // empty' 2>/dev/null)
        
        if [[ -n "$role_name" && "$role_name" != "null" ]]; then
            echo "      🎯 Role Name: $role_name"
        fi
        
        if [[ -n "$namespace" && "$namespace" != "null" ]]; then
            echo "      🌐 namespace: \"$namespace\""
        fi
        
        # Resources 파싱 - 정확한 경로로 수정
        local resources=$(echo "$response_body" | jq -r '.data.data.rules[0].resources // empty' 2>/dev/null)
        if [[ -n "$resources" && "$resources" != "null" ]]; then
            # 배열을 쉼표로 구분된 문자열로 변환
            local resources_str=$(echo "$resources" | jq -r 'join(", ")' 2>/dev/null)
            if [[ -n "$resources_str" && "$resources_str" != "null" ]]; then
                echo "      📦 Resources: $resources_str"
            fi
        fi
        
        # Verbs(권한) 파싱 - 정확한 경로로 수정
        local verbs=$(echo "$response_body" | jq -r '.data.data.rules[0].verbs // empty' 2>/dev/null)
        if [[ -n "$verbs" && "$verbs" != "null" ]]; then
            # 배열의 각 요소를 순회
            echo "$verbs" | jq -r '.[]' 2>/dev/null | while IFS= read -r verb; do
                if [[ -n "$verb" && "$verb" != "null" ]]; then
                    case "$verb" in
                        "get")
                            echo "       🔒 권한: $verb ▶ 개별 리소스 조회 권한"
                            ;;
                        "watch")
                            echo "       🔒 권한: $verb ▶ 리소스 변경 감시 권한"
                            ;;
                        "list")
                            echo "       🔒 권한: $verb ▶ 리소스 목록 조회 권한"
                            ;;
                        "create")
                            echo "       🔒 권한: $verb ▶ 리소스 생성 권한"
                            ;;
                        "update")
                            echo "       🔒 권한: $verb ▶ 리소스 수정 권한"
                            ;;
                        "patch")
                            echo "       🔒 권한: $verb ▶ 리소스 부분 수정 권한"
                            ;;
                        "delete")
                            echo "       🔒 권한: $verb ▶ 리소스 삭제 권한"
                            ;;
                        "deletecollection")
                            echo "       🔒 권한: $verb ▶ 리소스 일괄 삭제 권한"
                            ;;
                        *)
                            echo "       🔒 권한: $verb"
                            ;;
                    esac
                fi
            done
        fi
        
        if [[ -z "$role_name" || "$role_name" == "null" ]] && [[ -z "$resources" || "$resources" == "null" ]] && [[ -z "$verbs" || "$verbs" == "null" ]]; then
            echo "      ⚠️  Role 정보를 찾을 수 없습니다."
        fi
        
        get_success=true
    else
        vl_http_echo_step_line "$step_name"
        echo "  ❌ GET 실패: HTTP $http_code"
        local error_message=$(echo "$response_body" | jq -r '.message // empty' 2>/dev/null)
        record_failure "$step_name" "$http_code" "$error_message"
    fi
    
    if [[ "$get_success" == "true" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$timestamp_step"
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$response_body" "$timestamp_step"
    fi
    
    # POST와 GET 모두 성공해야 전체 성공
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((success_count++))
    fi
    
    echo ""
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 7단계 완료: Role 생성 및 확인 성공!${NC}"
    else
        echo -e "  ${RED}❌ 7단계 실패: Role 생성 또는 확인 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 8. Role Binding Create
    # =============================================================================
    echo -e "${CYAN}📋 8.(INT-VLA-008) role binding 생성${NC}"
    
    # Step 8-1: Role Binding 생성 (POST)
    ((step_count++))
    local step_rb_post="8-1. [AT-VLA-S01-012] Role Binding 생성 (POST)"
    start_step_timer "$step_rb_post"
    
    # envsubst를 사용하여 템플릿에서 RoleBinding 데이터 로드
    local rolebinding_data=$(envsubst < "$TEMPLATE_DIR/rolebinding.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_success=false
    local post_http_code=""
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/rolebindings" "$rolebinding_data" "$step_rb_post" "ROLEBINDING" "$resource_prefix-rolebinding"; then
        post_success=true
        post_http_code="$LAST_HTTP_CODE"
    else
        ((failure_count++))
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        local error_message="$LAST_FAILURE_MESSAGE"
        # 에러 메시지가 비어있으면 기본 메시지 사용
        if [[ -z "$error_message" || "$error_message" == "null" ]]; then
            error_message="RoleBinding 생성 실패"
        fi
        record_failure "$step_rb_post" "$LAST_FAILURE_HTTP_CODE" "$error_message"
    fi

    if [[ "$post_success" == "true" ]]; then
        record_step_result "$step_rb_post" "true" "$(end_step_timer "$step_rb_post")" "$post_http_code" "" "$timestamp_step"
    else
        record_step_result "$step_rb_post" "false" "$(end_step_timer "$step_rb_post")" "$post_http_code" "${error_message:-}" "$timestamp_step"
    fi
    
    # Step 8-2: Role Binding 확인 (GET)
    echo ""
    local step_name="8-2. [AT-VLA-S01-013] Role Binding 확인 (GET)"
    start_step_timer "$step_name"
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local get_success=false
    
    # Role Binding GET 요청
    local get_response=$(api_get_with_status "/namespaces/$NAMESPACE/rolebindings/$resource_prefix-rolebinding" "$step_name")
    parse_api_response "$get_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    local success_field=$(echo "$response_body" | jq -r '.success // empty' 2>/dev/null)
    
    if [[ "$success_field" == "true" ]]; then
        vl_http_echo_step_line "$step_name"
        echo "  📥 GET 성공 -> Role Binding 확인 완료 "
        
        # Role Binding 정보 파싱
        echo "    🔗 Role Binding 정보:"
        local rolebinding_name=$(echo "$response_body" | jq -r '.data.data.data.metadata.name // .data.data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
        local namespace=$(echo "$response_body" | jq -r '.data.data.data.metadata.namespace // .data.data.metadata.namespace // .result.data.metadata.namespace // empty' 2>/dev/null)
        local linked_role=$(echo "$response_body" | jq -r '.data.data.data.roleRef.name // .data.data.roleRef.name // .result.data.roleRef.name // empty' 2>/dev/null)
        local linked_serviceaccount=$(echo "$response_body" | jq -r '.data.data.data.subjects[0].name // .data.data.subjects[0].name // .result.data.subjects[0].name // empty' 2>/dev/null)

        if [[ -n "$rolebinding_name" && "$rolebinding_name" != "null" ]] && [[ -n "$namespace" && "$namespace" != "null" ]]; then
            echo "      🔒 RoleBinding: '$rolebinding_name' @ '$namespace'"
        fi
        
        if [[ -n "$linked_role" && "$linked_role" != "null" ]]; then
            echo "      🔧 연동된 Role: Role '$linked_role'"
        fi
        
        if [[ -n "$linked_serviceaccount" && "$linked_serviceaccount" != "null" ]]; then
            echo "      👥 연동된 ServiceAccount: $linked_serviceaccount"
        fi

        
        if [[ -z "$rolebinding_name" || "$rolebinding_name" == "null" ]] && [[ -z "$linked_role" || "$linked_role" == "null" ]] && [[ -z "$linked_serviceaccount" || "$linked_serviceaccount" == "null" ]]; then
            echo "      ⚠️  Role Binding 정보를 찾을 수 없습니다."
        fi
        
        get_success=true
    else
        vl_http_echo_step_line "$step_name"
        echo "  ❌ GET 실패: HTTP $http_code"
        local error_message=$(echo "$response_body" | jq -r '.message // empty' 2>/dev/null)
        record_failure "$step_name" "$http_code" "$error_message"
    fi
    
    if [[ "$get_success" == "true" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$timestamp_step"
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$response_body" "$timestamp_step"
    fi
    
    # POST와 GET 모두 성공해야 전체 성공
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((success_count++))
    fi
    
    echo ""
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 8단계 완료: Role Binding 생성 및 확인 성공!${NC}"
    else
        echo -e "  ${RED}❌ 8단계 실패: Role Binding 생성 또는 확인 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 9. 리소스쿼터 설정 생성
    # =============================================================================
    echo -e "${CYAN}📋 9.(INT-VLA-009) 리소스 쿼터 설정${NC}"
    
    # Step 9-1: Resource Quota 생성 (POST)
    ((step_count++))
    local step_name="9-1. [AT-VLA-S01-014] Resource Quota 생성 (POST)"
    start_step_timer "$step_name"
    
    # envsubst를 사용하여 템플릿에서 ResourceQuota 데이터 로드
    local quota_data=$(envsubst < "$TEMPLATE_DIR/resourcequota.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_http_code=""
    local step9_1_ok=false
    local step9_2_ok=false
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/resourcequotas" "$quota_data" "$step_name" "RESOURCEQUOTA" "$resource_prefix-quota"; then
        step9_1_ok=true
        ((success_count++))
        post_http_code="$LAST_HTTP_CODE"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$post_http_code" "" "$timestamp_step"
    else
        ((failure_count++))
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        local error_message="$LAST_FAILURE_MESSAGE"
        # 에러 메시지가 비어있으면 기본 메시지 사용
        if [[ -z "$error_message" || "$error_message" == "null" ]]; then
            error_message="ResourceQuota 생성 실패"
        fi
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$error_message"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$post_http_code" "$response_body" "$timestamp_step"
    fi
    
    # Step 9-2: Resource Quota 확인 (GET) — 9-1 성공 시에만 실행
    if [[ "$step9_1_ok" == true ]]; then
        ((step_count++))
        local step_name="9-2. [AT-VLA-S01-014] Resource Quota 확인 (GET)"
        start_step_timer "$step_name"
        echo ""
        echo "  ⏳ Resource Quota 확인 대기 중..."
        sleep 2
        echo ""
        
        local get_response=$(api_get_with_status "/namespaces/$NAMESPACE/resourcequotas/$resource_prefix-quota" "$step_name")
        parse_api_response "$get_response"
        local rq_http_code="$API_PARSE_HTTP_CODE"
        local rq_response_body="$API_PARSE_RESPONSE_BODY"
        local rq_success_field=$(echo "$rq_response_body" | jq -r '.success // empty' 2>/dev/null)
        
        if [[ "$rq_success_field" == "true" ]]; then
            step9_2_ok=true
            vl_http_echo_step_line "$step_name"
            echo "  📥 GET 성공 -> Resource Quota 확인 완료 "
            # 응답 구조: .data.data { metadata, spec: { hard }, status: { hard, used } }
            local rq_name=$(echo "$rq_response_body" | jq -r '.data.data.metadata.name // empty' 2>/dev/null)
            local rq_namespace=$(echo "$rq_response_body" | jq -r '.data.data.metadata.namespace // empty' 2>/dev/null)
            if [[ -n "$rq_name" && "$rq_name" != "null" ]]; then
                echo "    이름: $rq_name"
            fi
            if [[ -n "$rq_namespace" && "$rq_namespace" != "null" ]]; then
                echo "    Namespace: $rq_namespace"
            fi
            echo "    spec:"
            echo "$rq_response_body" | jq -r '.data.data.spec | to_entries[] | "      \(.key):", (.value | to_entries[] | "        \(.key): \(.value)")' 2>/dev/null
            echo "    status:"
            echo "$rq_response_body" | jq -r '.data.data.status | to_entries[] | "      \(.key):", (.value | to_entries[] | "        \(.key): \(.value)")' 2>/dev/null
            ((success_count++))
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$rq_http_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        else
            vl_http_echo_step_line "$step_name"
            echo "  ❌ GET 실패: HTTP $rq_http_code"
            local rq_error_message=$(echo "$rq_response_body" | jq -r '.message // empty' 2>/dev/null)
            record_failure "$step_name" "$rq_http_code" "$rq_error_message"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$rq_http_code" "$rq_response_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
            ((failure_count++))
        fi
    fi
    
    echo ""
    if [[ "$step9_1_ok" == true && "$step9_2_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 9단계 완료: Resource Quota 설정 성공!${NC}"
    else
        echo -e "  ${RED}❌ 9단계 실패: Resource Quota 설정 또는 확인 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 10. nginx deployment에 pv, pvc & configmap, secret & serviceaccount 적용 및 배포
    # =============================================================================
    echo -e "${CYAN}📋 10.(INT-VLA-010) nginx deployment 에 pv, pvc & configmap, secret &serviceaccount 적용 및 배포${NC}"
    
    # Step 10-1: nginx deployment 생성 (POST)
    ((step_count++))
    local step_name="10-1. [AT-VLA-S01-015] nginx deployment 생성 (POST)"
    start_step_timer "$step_name"
    
    # envsubst를 사용하여 템플릿에서 Deployment 데이터 로드
    local deployment_data=$(envsubst < "$TEMPLATE_DIR/deployment.json")
    
    # replicas 값을 정수로 변환
    deployment_data=$(echo "$deployment_data" | jq '.value.spec.replicas = (.value.spec.replicas | tonumber)' 2>/dev/null || echo "$deployment_data")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_http_code=""
    local step10_1_ok=false
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/deployments" "$deployment_data" "$step_name" "DEPLOYMENT" "$resource_prefix-deployment"; then
        step10_1_ok=true
        ((success_count++))
        post_http_code="$LAST_HTTP_CODE"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$post_http_code" "" "$timestamp_step"
    else
        ((failure_count++))
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        local error_message="$LAST_FAILURE_MESSAGE"
        # 에러 메시지가 비어있으면 기본 메시지 사용
        if [[ -z "$error_message" || "$error_message" == "null" ]]; then
            error_message="Deployment 생성 실패"
        fi
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$error_message"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$post_http_code" "$response_body" "$timestamp_step"
    fi
    
    # Step 10-2: 배포된 Deployment 확인 (GET) — 10-1 성공 시에만 실행
    local step10_2_ok=false
    if [[ "$step10_1_ok" == true ]]; then
        ((step_count++))
        local step_name="10-2. [AT-VLA-S01-016] 배포된 Deployment 확인 (GET)"
        start_step_timer "$step_name"
        echo ""
        echo "  ⏳ Deployment 확인 대기 중..."
        sleep 2
        echo ""
        
        local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        local get_success=false
        
        local get_response=$(api_get_with_status "/namespaces/$NAMESPACE/deployments/$resource_prefix-deployment" "$step_name")
        parse_api_response "$get_response"
        local http_code="$API_PARSE_HTTP_CODE"
        local response_body="$API_PARSE_RESPONSE_BODY"
        local success_field=$(echo "$response_body" | jq -r '.success // empty' 2>/dev/null)
        
        if [[ "$success_field" == "true" ]]; then
            vl_http_echo_step_line "$step_name"
            echo "  📥 Deployment GET 성공 -> Deployment 확인 완료 "
            
            local deployment_name=$(echo "$response_body" | jq -r '.data.data.metadata.name // empty' 2>/dev/null)
            local namespace=$(echo "$response_body" | jq -r '.data.data.metadata.namespace // empty' 2>/dev/null)
            
            if [[ -n "$deployment_name" && "$deployment_name" != "null" ]] && [[ -n "$namespace" && "$namespace" != "null" ]]; then
                echo "      🚀 Deployment: $deployment_name @ $namespace"
            fi
            
            local replicas_requested=$(echo "$response_body" | jq -r '.data.data.spec.replicas // empty' 2>/dev/null)
            local replicas_ready=$(echo "$response_body" | jq -r '.data.data.status.readyReplicas // 0' 2>/dev/null)
            local replicas_available=$(echo "$response_body" | jq -r '.data.data.status.availableReplicas // 0' 2>/dev/null)
            local replicas_updated=$(echo "$response_body" | jq -r '.data.data.status.updatedReplicas // 0' 2>/dev/null)
            local replicas_unavailable=$(echo "$response_body" | jq -r '.data.data.status.unavailableReplicas // 0' 2>/dev/null)
            
            if [[ -n "$replicas_requested" && "$replicas_requested" != "null" ]]; then
                echo "      📊 Replicas:"
                echo "        >> 요청: $replicas_requested"
                echo "        >> 준비: $replicas_ready, 가용: $replicas_available, 업데이트 완료: $replicas_updated "
                echo "        >> 사용 불가: $replicas_unavailable"
            fi
            
            echo ""
            
            local env_vars=$(echo "$response_body" | jq -r '.data.data.spec.template.spec.containers[0].env // empty' 2>/dev/null)
            if [[ -n "$env_vars" && "$env_vars" != "null" ]]; then
                echo "      🔧 [Env Variables]"
                echo "$env_vars" | jq -r '.[] | "         - ConfigMap(\"\(.valueFrom.configMapKeyRef.name)\", key=\"\(.valueFrom.configMapKeyRef.key)\")"' 2>/dev/null
            fi
            
            local env_from=$(echo "$response_body" | jq -r '.data.data.spec.template.spec.containers[0].envFrom // empty' 2>/dev/null)
            if [[ -n "$env_from" && "$env_from" != "null" ]]; then
                echo "      📋 [envFrom]"
                echo "$env_from" | jq -r '.[] | "        - Secret: \(.secretRef.name)"' 2>/dev/null
            fi
            
            echo ""
            
            local serviceaccount=$(echo "$response_body" | jq -r '.data.data.spec.template.spec.serviceAccountName // empty' 2>/dev/null)
            if [[ -n "$serviceaccount" && "$serviceaccount" != "null" ]]; then
                echo "      👤 ServiceAccount: $serviceaccount"
            fi
            
            local node_selector=$(echo "$response_body" | jq -r '.data.data.spec.template.spec.nodeSelector // empty' 2>/dev/null)
            if [[ -n "$node_selector" && "$node_selector" != "null" ]]; then
                echo "      🎯 NodeSelector:"
                echo "$node_selector" | jq -r 'to_entries[] | "        \(.key): \(.value)"' 2>/dev/null
            fi
            
            echo ""
            
            local volumes=$(echo "$response_body" | jq -r '.data.data.spec.template.spec.volumes // empty' 2>/dev/null)
            if [[ -n "$volumes" && "$volumes" != "null" ]]; then
                echo "      💾 PVC Usage:"
                echo "$volumes" | jq -r '.[] | select(.persistentVolumeClaim) | "        PVC \(.persistentVolumeClaim.claimName) <- Volume \(.name)"' 2>/dev/null
            fi
            
            local volume_mounts=$(echo "$response_body" | jq -r '.data.data.spec.template.spec.containers[0].volumeMounts // empty' 2>/dev/null)
            if [[ -n "$volume_mounts" && "$volume_mounts" != "null" ]]; then
                echo "      📁 Volume Mounts:"
                echo "$volume_mounts" | jq -r '.[] | "        > volume name: \(.name) <- mountPath: \(.mountPath)"' 2>/dev/null
            fi
            
            get_success=true
        else
            vl_http_echo_step_line "$step_name"
            echo "  ❌ GET 실패: HTTP $http_code"
            local error_message=$(echo "$response_body" | jq -r '.message // empty' 2>/dev/null)
            record_failure "$step_name" "$http_code" "$error_message"
            ((failure_count++))
        fi
        
        if [[ "$get_success" == "true" ]]; then
            step10_2_ok=true
            ((success_count++))
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$timestamp_step"
        else
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$response_body" "$timestamp_step"
        fi
    fi
    
    echo ""
    if [[ "$step10_1_ok" == true && "$step10_2_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 10단계 완료: Deployment 생성 및 확인 성공!${NC}"
    else
        echo -e "  ${RED}❌ 10단계 실패: Deployment 생성 또는 확인 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 11. 배포된 Deployment 확인 (리소스 쿼터 확인)
    # =============================================================================
    echo -e "${CYAN}📋 11.(INT-VLA-011) nginx deployment 에 리소스 쿼터 확인${NC}"
    
    # Step 11. Deployment 파드 확인 (get) — 이미지와 동일한 출력 형식
    ((step_count++))
    local step_name="11-1. [AT-VLA-S01-017][AT-VLA-S01-018] Deployment 파드 및 리소스쿼터 확인 (GET)"
    echo "📋 $step_name"
    echo "   🔄 pod running을 위해 10초 대기합니다.."
    sleep 10
    start_step_timer "$step_name"
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local get_success=false
    
    # Pods GET 요청
    local get_response=$(api_get_with_status "/multi-cluster/pods" "$step_name")
    parse_api_response "$get_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    local success_field=$(echo "$response_body" | jq -r '.success // empty' 2>/dev/null)
    
    if [[ "$success_field" == "true" ]]; then
        local pods=$(echo "$response_body" | jq -r '.data // empty' 2>/dev/null)
        
        if [[ -n "$pods" && "$pods" != "null" ]]; then
            local deployment_pods=$(echo "$pods" | jq -r ".[] | select(.owner[]? | contains(\"$resource_prefix-deployment\")) | .name" 2>/dev/null)
            local deployment_pod_count=0
            
            if [[ -n "$deployment_pods" ]]; then
                deployment_pod_count=$(echo "$deployment_pods" | wc -l)
                local expected_pod_count=4
                if [[ "$deployment_pod_count" -eq "$expected_pod_count" ]]; then
                    # 각 파드 상세 출력: 이미지 형식 (Name, Pod IP, Label(app), Node, 상태, 준비 여부, 구분선)
                    local all_running=true
                    local non_running_list=""
                    while IFS= read -r pod_name; do
                        if [[ -n "$pod_name" ]]; then
                            local pod_json=$(echo "$pods" | jq -c ".[] | select(.name==\"$pod_name\")" 2>/dev/null)
                            local pod_node=$(echo "$pod_json" | jq -r '.nodeName // .spec.nodeName // .node // "N/A"' 2>/dev/null)
                            local pod_status=$(echo "$pod_json" | jq -r '.phase // .status // "Unknown"' 2>/dev/null)
                            local ready_disp="❌ NotReady"
                            [[ "$(echo "$pod_status" | tr '[:upper:]' '[:lower:]')" == "running" ]] && ready_disp="✅ Ready"

                            echo "  * Pod"
                            echo "    🧩 Name        : ${pod_name:-N/A}"
                            echo "    🖥️ Node        : ${pod_node:-N/A}"
                            echo "    🧭 상태        : ${pod_status:-Unknown}"
                            echo "    💡 준비 여부   : ${ready_disp}"
                            echo "    ++++++++++++++++++++++++++++++++++"
                            if [[ "$(echo "$pod_status" | tr '[:upper:]' '[:lower:]')" != "running" ]]; then
                                all_running=false
                                non_running_list+="$pod_name:$pod_status"$'\n'
                            fi
                        fi
                    done <<< "$deployment_pods"
                    if [[ "$all_running" == true ]]; then
                        get_success=true
                        echo "  🎉 $step_name 완료"
                    else
                        get_success=false
                        local non_running_count=$(echo "$non_running_list" | grep -c . 2>/dev/null || echo 0)
                        local error_message="파드 상태 오류 - Running 아님: ${non_running_count}개 파드 (상세는 위 단계 11 로그 참조)"
                        record_failure "$step_name" "$http_code" "$error_message"
                        ((failure_count++))
                        echo "  ❌ $step_name 실패"
                    fi
                else
                    echo "      ❌ ResourceQuota 제한 위반: 파드 수가 $deployment_pod_count개 (제한: $expected_pod_count개)"
                    get_success=false
                    local error_message="ResourceQuota 제한 위반 - 파드 수: $deployment_pod_count개 (제한: $expected_pod_count개)"
                    record_failure "$step_name" "$http_code" "$error_message"
                    ((failure_count++))
                    echo "  ❌ $step_name 실패"
                fi
            else
                echo "      ⚠️  $resource_prefix-deployment에서 생성된 파드를 찾을 수 없습니다."
                get_success=false
                local error_message="Deployment에서 생성된 파드를 찾을 수 없습니다"
                record_failure "$step_name" "$http_code" "$error_message"
                ((failure_count++))
                echo "  ❌ $step_name 실패"
            fi
            
        else
            echo "      ⚠️  파드 정보를 찾을 수 없습니다."
            get_success=false
            local error_message="파드 정보를 찾을 수 없습니다"
            record_failure "$step_name" "$http_code" "$error_message"
            ((failure_count++))
            echo "  ❌ $step_name 실패"
        fi
    else
        echo "  ❌ GET 실패: HTTP $http_code"
        local error_message=$(echo "$response_body" | jq -r '.message // empty' 2>/dev/null)
        record_failure "$step_name" "$http_code" "$error_message"
        echo "  ❌ $step_name 실패"
    fi
    
    local step11_1_success=false
    if [[ "$get_success" == "true" ]]; then
        step11_1_success=true
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$timestamp_step"
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$response_body" "$timestamp_step"
    fi
    
    if [[ "$step11_1_success" == "true" ]]; then
        ((success_count++))
    fi
    # 실패는 이미 각 단계에서 record_failure로 기록됨
    
    echo ""
    if [[ "$step11_1_success" == "true" ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 11단계 완료: 리소스 쿼터 및 파드 확인 성공!${NC}"
    else
        echo -e "  ${RED}❌ 11단계 실패: 리소스 쿼터 또는 파드 확인 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 12. Cluster Role Create
    # =============================================================================
    echo -e "${CYAN}📋 12.(INT-VLA-019) cluster role 생성${NC}"
    
    # Step 12-1: Cluster Role 생성 (POST)
    ((step_count++))
    local step_cr_post="12-1. [AT-VLA-S01-025] Cluster Role 생성 (POST)"
    start_step_timer "$step_cr_post"
    
    # envsubst를 사용하여 템플릿에서 ClusterRole 데이터 로드
    local clusterrole_data=$(envsubst < "$TEMPLATE_DIR/clusterrole.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_success=false
    local post_http_code=""
    if call_api_post_with_parsing "/clusterroles" "$clusterrole_data" "$step_cr_post" "CLUSTERROLE" "$resource_prefix-clusterrole"; then
        post_success=true
        post_http_code="$LAST_HTTP_CODE"
    else
        ((failure_count++))
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        local error_message="$LAST_FAILURE_MESSAGE"
        # 에러 메시지가 비어있으면 기본 메시지 사용
        if [[ -z "$error_message" || "$error_message" == "null" ]]; then
            error_message="ClusterRole 생성 실패"
        fi
        record_failure "$step_cr_post" "$LAST_FAILURE_HTTP_CODE" "$error_message"
    fi

    if [[ "$post_success" == "true" ]]; then
        record_step_result "$step_cr_post" "true" "$(end_step_timer "$step_cr_post")" "$post_http_code" "" "$timestamp_step"
    else
        record_step_result "$step_cr_post" "false" "$(end_step_timer "$step_cr_post")" "$post_http_code" "${error_message:-}" "$timestamp_step"
    fi
    
    # Step 12-2: Cluster Role 확인 (GET)
    echo ""
    local step_name="12-2. [AT-VLA-S01-026] Cluster Role 확인 (GET)"
    start_step_timer "$step_name"
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local get_success=false
    
    # Cluster Role GET 요청
    local get_response=$(api_get_with_status "/clusterroles/$resource_prefix-clusterrole" "$step_name")
    parse_api_response "$get_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    local success_field=$(echo "$response_body" | jq -r '.success // empty' 2>/dev/null)
    
    if [[ "$success_field" == "true" ]]; then
        vl_http_echo_step_line "$step_name"
        echo "  📥 GET 성공 -> Cluster Role 확인 완료 "
        
        # Cluster Role 정보 파싱
        echo "    🔧 Cluster Role 정보:"
        local clusterrole_name=$(echo "$response_body" | jq -r '.data.data.metadata.name // empty' 2>/dev/null)
        
        if [[ -n "$clusterrole_name" && "$clusterrole_name" != "null" ]]; then
            echo "      🔧 ClusterRole: $clusterrole_name"
        fi
        
        # Rules 정보 파싱
        local rules=$(echo "$response_body" | jq -r '.data.data.rules // empty' 2>/dev/null)
        if [[ -n "$rules" && "$rules" != "null" ]]; then
            local rule_count=$(echo "$rules" | jq 'length' 2>/dev/null)
            
            for ((i=0; i<rule_count; i++)); do
                echo "      📋 [Rule #$((i+1))]"
                
                # API Groups 파싱
                local api_groups=$(echo "$rules" | jq -r ".[$i].apiGroups // empty" 2>/dev/null)
                if [[ -n "$api_groups" && "$api_groups" != "null" ]]; then
                    local api_groups_str=$(echo "$api_groups" | jq -r 'join(", ")' 2>/dev/null)
                    if [[ -n "$api_groups_str" && "$api_groups_str" != "null" ]]; then
                        echo "        📦 API Group: $api_groups_str"
                    fi
                fi
                
                # Resources 파싱
                local resources=$(echo "$rules" | jq -r ".[$i].resources // empty" 2>/dev/null)
                if [[ -n "$resources" && "$resources" != "null" ]]; then
                    local resources_str=$(echo "$resources" | jq -r 'join(", ")' 2>/dev/null)
                    if [[ -n "$resources_str" && "$resources_str" != "null" ]]; then
                        echo "        📦 Resources: $resources_str"
                    fi
                fi
                
                # Verbs(권한) 파싱 및 설명 추가
                local verbs=$(echo "$rules" | jq -r ".[$i].verbs // empty" 2>/dev/null)
                if [[ -n "$verbs" && "$verbs" != "null" ]]; then
                    echo "        🔒 권한 :"
                    echo "$verbs" | jq -r '.[]' 2>/dev/null | while IFS= read -r verb; do
                        if [[ -n "$verb" && "$verb" != "null" ]]; then
                            case "$verb" in
                                "get")
                                    echo "          🔒 $verb: 개별 리소스 조회 권한"
                                    ;;
                                "watch")
                                    echo "          🔒 $verb: 리소스 변경 감시 권한"
                                    ;;
                                "list")
                                    echo "          🔒 $verb: 리소스 목록 조회 권한"
                                    ;;
                                "create")
                                    echo "          🔒 $verb: 리소스 생성 권한"
                                    ;;
                                "update")
                                    echo "          🔒 $verb: 리소스 수정 권한"
                                    ;;
                                "patch")
                                    echo "          🔒 $verb: 리소스 부분 수정 권한"
                                    ;;
                                "delete")
                                    echo "          🔒 $verb: 리소스 삭제 권한"
                                    ;;
                                "deletecollection")
                                    echo "          🔒 $verb: 리소스 일괄 삭제 권한"
                                    ;;
                                *)
                                    echo "          🔒 $verb"
                                    ;;
                            esac
                        fi
                    done
                fi
            done
        else
            echo "      ⚠️  Cluster Role 규칙을 찾을 수 없습니다."
        fi
        
        get_success=true
    else
        vl_http_echo_step_line "$step_name"
        echo "  ❌ GET 실패: HTTP $http_code"
        local error_message=$(echo "$response_body" | jq -r '.message // empty' 2>/dev/null)
        record_failure "$step_name" "$http_code" "$error_message"
    fi
    
    if [[ "$get_success" == "true" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$timestamp_step"
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$response_body" "$timestamp_step"
    fi
    
    # POST와 GET 모두 성공해야 전체 성공
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((success_count++))
    fi
    
    echo ""
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 12단계 완료: Cluster Role 생성 및 확인 성공!${NC}"
    else
        echo -e "  ${RED}❌ 12단계 실패: Cluster Role 생성 또는 확인 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 13. Cluster Role Binding Create
    # =============================================================================
    echo -e "${CYAN}📋 13.(INT-VLA-020) cluster role binding 생성${NC}"
    
    # Step 13-1: Cluster Role Binding 생성 (POST)
    ((step_count++))
    local step_crb_post="13-1. [AT-VLA-S01-027] Cluster Role Binding 생성 (POST)"
    start_step_timer "$step_crb_post"
    
    # envsubst를 사용하여 템플릿에서 ClusterRoleBinding 데이터 로드
    local clusterrolebinding_data=$(envsubst < "$TEMPLATE_DIR/clusterrolebinding.json")
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local post_success=false
    local post_http_code=""
    if call_api_post_with_parsing "/clusterrolebindings" "$clusterrolebinding_data" "$step_crb_post" "CLUSTERROLEBINDING" "$resource_prefix-clusterrolebinding"; then
        post_success=true
        post_http_code="$LAST_HTTP_CODE"
    else
        ((failure_count++))
        post_http_code="$LAST_FAILURE_HTTP_CODE"
        local error_message="$LAST_FAILURE_MESSAGE"
        # 에러 메시지가 비어있으면 기본 메시지 사용
        if [[ -z "$error_message" || "$error_message" == "null" ]]; then
            error_message="ClusterRoleBinding 생성 실패"
        fi
        record_failure "$step_crb_post" "$LAST_FAILURE_HTTP_CODE" "$error_message"
    fi

    if [[ "$post_success" == "true" ]]; then
        record_step_result "$step_crb_post" "true" "$(end_step_timer "$step_crb_post")" "$post_http_code" "" "$timestamp_step"
    else
        record_step_result "$step_crb_post" "false" "$(end_step_timer "$step_crb_post")" "$post_http_code" "${error_message:-}" "$timestamp_step"
    fi
    
    # Step 13-2: Cluster Role Binding 확인 (GET)
    echo ""
    ((step_count++))
    local step_name="13-2. [AT-VLA-S01-028] Cluster Role Binding 확인 (GET)"
    start_step_timer "$step_name"
    
    local timestamp_step=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local get_success=false
    
    # Cluster Role Binding GET 요청
    local get_response=$(api_get_with_status "/clusterrolebindings/$resource_prefix-clusterrolebinding" "$step_name")
    parse_api_response "$get_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    local success_field=$(echo "$response_body" | jq -r '.success // empty' 2>/dev/null)
    
    if [[ "$success_field" == "true" ]]; then
        vl_http_echo_step_line "$step_name"
        echo "  📥 GET 성공 -> Cluster Role Binding 확인 완료 "
        
        # Cluster Role Binding 정보 파싱
        echo "    🔗 Cluster Role Binding 정보:"
        local clusterrolebinding_name=$(echo "$response_body" | jq -r '.data.data.metadata.name // empty' 2>/dev/null)
        local linked_clusterrole=$(echo "$response_body" | jq -r '.data.data.roleRef.name // empty' 2>/dev/null)
        local linked_serviceaccount=$(echo "$response_body" | jq -r '.data.data.subjects[0].name // empty' 2>/dev/null)
        
        if [[ -n "$clusterrolebinding_name" && "$clusterrolebinding_name" != "null" ]]; then
            echo "      🔒 RoleBinding: '$clusterrolebinding_name'"
        fi
        
        if [[ -n "$linked_clusterrole" && "$linked_clusterrole" != "null" ]]; then
            echo "      🔧 연동된 Role: ClusterRole '$linked_clusterrole'"
        fi
        
        if [[ -n "$linked_serviceaccount" && "$linked_serviceaccount" != "null" ]]; then
            echo "      👥 연동된 ServiceAccount: $linked_serviceaccount"
        fi
        
        if [[ -z "$clusterrolebinding_name" || "$clusterrolebinding_name" == "null" ]] && [[ -z "$linked_clusterrole" || "$linked_clusterrole" == "null" ]] && [[ -z "$linked_serviceaccount" || "$linked_serviceaccount" == "null" ]]; then
            echo "      ⚠️  Cluster Role Binding 정보를 찾을 수 없습니다."
        fi
        
        get_success=true
    else
        vl_http_echo_step_line "$step_name"
        echo "  ❌ GET 실패: HTTP $http_code"
        local error_message=$(echo "$response_body" | jq -r '.message // empty' 2>/dev/null)
        record_failure "$step_name" "$http_code" "$error_message"
    fi
    
    if [[ "$get_success" == "true" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$timestamp_step"
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$response_body" "$timestamp_step"
    fi
    
    # POST와 GET 모두 성공해야 전체 성공
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((success_count++))
    fi
    
    echo ""
    if [[ "$post_success" == "true" && "$get_success" == "true" ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 13단계 완료: Cluster Role Binding 생성 및 확인 성공!${NC}"
    else
        echo -e "  ${RED}❌ 13단계 실패: Cluster Role Binding 생성 또는 확인 실패${NC}"
    fi
    echo "" 
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 14. 스케줄 백업 생성 및 백업 파일 확인
    # =============================================================================
    echo -e "${CYAN}📋 14.(INT-VLA-080) 스케줄 백업 생성 및 백업 파일 확인${NC}"
    echo ""

    export S1_SCHEDULE_BACKUP_NAME="${resource_prefix}-schedule"
    export S1_SCHEDULE_WAIT_SECS="${S1_SCHEDULE_WAIT_SECS:-200}"
    s1_freeze_k8s_resource_ids

    local stage14_ok=false
    if s1_run_schedule_backup_flow "$S1_SCHEDULE_BACKUP_NAME" "$S1_SCHEDULE_WAIT_SECS"; then
        stage14_ok=true
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 14단계 완료: 스케줄 백업 생성 및 파일 확인 성공!${NC}"
    else
        ((failure_count++))
        echo -e "  ${RED}❌ 14단계 실패: 스케줄 백업 생성 또는 파일 확인 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 15. 백업 확인 후 1~13단계 리소스 삭제
    # =============================================================================
    echo -e "${CYAN}📋 15. 백업 확인 후 기존 K8s 리소스 삭제 (1~13단계)${NC}"
    echo ""

    local stage15_ok=false
    if [[ "$stage14_ok" == true ]]; then
        if s1_run_delete_k8s_after_backup_stage; then
            stage15_ok=true
            ((stage_success_count++))
            echo -e "  ${GREEN}✅ 15단계 완료: 기존 K8s 리소스 삭제 성공!${NC}"
        else
            ((failure_count++))
            echo -e "  ${RED}❌ 15단계 실패: 기존 K8s 리소스 삭제 실패${NC}"
        fi
    else
        ((failure_count++))
        local step15_skip_name="15. 백업 확인 후 기존 K8s 리소스 삭제 (1~13단계)"
        local step15_skip_msg="14단계 실패로 건너뜀"
        record_failure "$step15_skip_name" "SKIP" "$step15_skip_msg"
        record_step_result "$step15_skip_name" "false" "0" "SKIP" "$step15_skip_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        echo -e "  ${RED}❌ 15단계 건너뜀: 14단계 실패${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 16. 스케줄 백업 복원 및 리소스 확인 (PV/PVC 데이터는 post-script에서 검증)
    # =============================================================================
    echo -e "${CYAN}📋 16.(INT-VLA-081) 백업파일 확인 및 복원 확인${NC}"
    echo ""

    local stage16_ok=false
    if [[ "$stage14_ok" == true && "$stage15_ok" == true && -n "${S1_SCHEDULE_BACKUP_FILE_NAME:-}" ]]; then
        if s1_run_schedule_restore_flow "$S1_SCHEDULE_BACKUP_FILE_NAME"; then
            stage16_ok=true
            ((stage_success_count++))
            echo -e "  ${GREEN}✅ 16단계 완료: 백업파일 확인 및 복원 확인 성공!${NC}"
        else
            ((failure_count++))
            echo -e "  ${RED}❌ 16단계 실패: 백업파일 확인 및 복원 확인 실패${NC}"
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
        record_step_result "$step16_skip_name" "false" "0" "SKIP" "$step16_skip_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        echo -e "  ${RED}❌ 16단계 건너뜀: ${step16_skip_msg}${NC}"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""

    # =============================================================================
    # 시나리오 완료
    # =============================================================================
    
    local duration=$(end_scenario_timer "$scenario_name")
    local stage_failure_count=$((stage_count - stage_success_count))

    echo ""
    echo "=================================================="
    echo "✅생성된 리소스들:"
    echo "     * ConfigMap: $resource_prefix-configmap"
    echo "     * Secret: $resource_prefix-secret"
    echo "     * PVC: $resource_prefix-pvc"
    echo "     * PV: $resource_prefix-pv"
    echo "     * ServiceAccount: $resource_prefix-sa"
    echo "     * Role: $resource_prefix-role"
    echo "     * RoleBinding: $resource_prefix-rolebinding"
    echo "     * ResourceQuota: $resource_prefix-quota"
    echo "     * Deployment: $resource_prefix-deployment"
    echo "     * ClusterRole: $resource_prefix-clusterrole"
    echo "     * ClusterRoleBinding: $resource_prefix-clusterrolebinding"
    echo "     * Schedule Backup: ${S1_SCHEDULE_BACKUP_NAME:-$resource_prefix-schedule}"
    echo "     * Schedule Backup File: ${S1_SCHEDULE_BACKUP_FILE_NAME:-N/A}"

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