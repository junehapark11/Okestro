#!/bin/bash
# =============================================================================
# 전체 시나리오 삭제 스크립트
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"
cd "$PROJECT_ROOT" || exit 1

# lib 경로 고정 (vl_http.sh에서 http_request, token 사용 시 필수) — repo 절대경로 + 소문자 /lib
if [[ -z "${LIB_ROOT:-}" ]]; then
    _LIB_REPO="$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)"
    [[ -n "$_LIB_REPO" ]] && export LIB_ROOT="${_LIB_REPO}/lib"
    unset _LIB_REPO
fi

# 공통 스크립트 로드 (env.sh, vl_http, logger, resource_ids, timing 포함)
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0
# HPA/VPA/Backup/BackupSchedule 삭제는 시나리오 4·5·1 delete 스크립트 함수 재사용
# 시나리오 6 Istio 비활성화는 scenario_6_delete.sh disable_namespace_istio_injection 재사용
# 시나리오 10 GPU Pod/Namespace 삭제는 scenario_10_delete.sh 함수 재사용
source "$PROJECT_ROOT/scripts/scenarios/delete/scenario_4_delete.sh"
source "$PROJECT_ROOT/scripts/scenarios/delete/scenario_5_delete.sh"
source "$PROJECT_ROOT/scripts/scenarios/delete/scenario_1_delete.sh"
source "$PROJECT_ROOT/scripts/scenarios/delete/scenario_6_delete.sh"
source "$PROJECT_ROOT/scripts/scenarios/delete/scenario_10_delete.sh"

# 메인 메뉴·시나리오 실행 화면과 동일한 상단 배너 (lib/ui.sh print_header)
_all_delete_print_viola_header() {
    export UI_TARGET_PRODUCT="${UI_TARGET_PRODUCT:-VIOLA}"
    # 메뉴에서 bash 서브셸로 실행 시 부모가 export한 LIB_UI_LOADED=true 만 넘어오고
    # print_header 등 함수는 상속되지 않음 → ui.sh 가 첫 줄에서 return 해 버리는 문제 방지
    if ! declare -f print_header >/dev/null 2>&1 && [[ -f "${LIB_ROOT}/ui.sh" ]]; then
        unset LIB_UI_LOADED
        # shellcheck source=/dev/null
        source "${LIB_ROOT}/ui.sh"
    fi
    [[ -f "$PROJECT_ROOT/config/env.sh" ]] && source "$PROJECT_ROOT/config/env.sh"
    clear
    if declare -f print_header >/dev/null 2>&1; then
        print_header
    else
        echo ""
        echo "  API Automation Test Suite (VIOLA — 잔여 리소스 전체 삭제)"
        echo ""
    fi
    local _vl_auth_lbl="?"
    case "${ENVIRONMENT:-}" in
      Auth) _vl_auth_lbl="Cookie" ;;
      Bearer) _vl_auth_lbl="Token" ;;
    esac
    echo -e "📍 제품: VIOLA ｜ 환경: ${_vl_auth_lbl} ｜ 시나리오 실행"
    echo ""
    echo "📌 현재 환경"
    printf '  • %-11s : ' "DOMAIN"
    echo -e "${PURPLE}${DOMAIN:-}${NC}"
    printf '  • %-11s : ' "NAMESPACE"
    echo -e "${PURPLE}${NAMESPACE:-}${NC}"
    echo ""
    echo -e "🎯 선택한 시나리오:"
    echo -e "  ${PURPLE}🧹 잔여 리소스 전체 삭제${NC} \n"

    ui_divider thin
    echo ""
}

# =============================================================================
# 전체 시나리오 삭제 함수
# =============================================================================

run_all_scenarios_delete() {
    _all_delete_print_viola_header

    # 시작 시간 기록
    local start_time=$(date +%s)
    
    # 로깅 시스템 초기화 (init_logging에서 이미 tee 리다이렉션 설정함)
    local _log_dir="${LOG_DELETE_DIR:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/delete}"
    [[ "$_log_dir" != /* ]] && _log_dir="$PROJECT_ROOT/$_log_dir"
    local log_file="${_log_dir}/all_scenarios_delete_${TIMESTAMP}.log"
    init_logging "$log_file" "잔여 리소스 전체 삭제"
    
    echo "🗑️ 잔여 리소스 전체 삭제 시작..."
    echo ""
    export VIOLA_IDS_DROP_ALL=1
    
    local total_resources=0
    local success_count=0
    local failure_count=0
    
    # 실패 정보를 저장할 배열
    declare -a failed_resources=()
    declare -a failed_http_codes=()
    declare -a failed_messages=()
    
    echo "📋 리소스 ID 파일에서 정보 수집 중..."
    
    # sN_id.env · ids.env 및 backup 에서 리소스 정보 수집 (전역 배열)
    declare -a all_resources=()
    
    local ids_context_path=""
    local -a current_id_files=() backup_files=()

    shopt -s nullglob
    local _idf
    for _idf in config/ids/s*_id.env config/ids/ids.env; do
        [[ -f "$_idf" ]] && current_id_files+=("$_idf")
    done
    for _idf in config/ids/s*_id.env.backup.* config/ids/ids.env.backup.*; do
        [[ -f "$_idf" ]] && backup_files+=("$_idf")
    done
    shopt -u nullglob

    if [[ ${#current_id_files[@]} -gt 0 ]]; then
        echo "📁 현재 시나리오 ID 파일 ${#current_id_files[@]} 개를 삭제 대상으로 사용합니다."
        for _idf in "${current_id_files[@]}"; do
            echo "   - $(basename "$_idf")"
            collect_resources_from_file "$_idf" "$(basename "$_idf") (현재 run)" "$log_file"
            ids_context_path="$_idf"
        done
    fi

    if [[ ${#backup_files[@]} -gt 0 ]]; then
        echo "📁 backup 파일 ${#backup_files[@]} 개도 삭제 대상으로 함께 사용합니다."
        local backup_file
        for backup_file in "${backup_files[@]}"; do
            echo "   - $(basename "$backup_file")"
            collect_resources_from_file "$backup_file" "$(basename "$backup_file") (이전 run)" "$log_file"
        done
        [[ -z "$ids_context_path" ]] && ids_context_path="${backup_files[-1]}"
    fi

    if [[ -z "$ids_context_path" ]]; then
        echo "📁 리소스 ID 파일 및 backup 이 없습니다."
    fi
    
    if [[ ${#all_resources[@]} -eq 0 ]]; then
        echo "⚠️ 삭제할 리소스가 없습니다."
        echo ""
        echo "=================================================="
        echo "✅ 잔여 리소스 전체 삭제 완료"
        echo "   - 총 리소스: 0"
        echo "   - 성공: 0"
        echo "   - 실패: 0"
        echo "   - 소요시간: 0초"
        echo ""
        echo "💡 리소스 ID 파일이나 backup 파일에 삭제할 리소스 정보가 없습니다."
        echo "=================================================="
        end_logging
        return 0
    fi
    
    # type:name 기준 중복 제거 (동일 파일 내 중복 라인)
    declare -A _all_delete_seen=()
    local -a _all_delete_deduped=()
    local _ri _key
    for _ri in "${all_resources[@]}"; do
        _key="${_ri%%|*}"
        [[ -n "${_all_delete_seen[$_key]:-}" ]] && continue
        _all_delete_seen[$_key]=1
        _all_delete_deduped+=("$_ri")
    done
    all_resources=("${_all_delete_deduped[@]}")

    if [[ -n "$ids_context_path" && -f "$ids_context_path" ]]; then
        # shellcheck source=/dev/null
        source "$ids_context_path"
        [[ -n "${NAMESPACE_NAME:-}" ]] && export NAMESPACE="$NAMESPACE_NAME"
        [[ -n "${RESOURCE_PREFIX_NAME:-}" ]] && echo "   - run prefix: $RESOURCE_PREFIX_NAME"
    fi

    total_resources=${#all_resources[@]}
    echo "📊 총 $total_resources 개의 리소스를 발견했습니다."
    echo ""
    
    # 리소스 삭제 순서 정렬 (시나리오 9 삭제 순서와 동일)
    echo "📋 리소스 삭제 순서 정렬 중..."
    local -a priority_1=()  # Secret (최우선)
    local -a priority_2=()  # ServiceCatalog
    local -a priority_3=()  # CatalogDeploy
    local -a priority_4=()  # StatefulSet
    local -a priority_5=()  # PVC, PV
    local -a priority_6=()  # StorageClass
    local -a priority_7=()  # Job
    local -a priority_8=()  # 나머지 (Pod 등)
    local -a priority_9=()  # Namespace (가장 마지막)
    
    for resource_info in "${all_resources[@]}"; do
        local resource_type="${resource_info%%:*}"
        case "$resource_type" in
            "Secret")
                priority_1+=("$resource_info")
                ;;
            "ServiceCatalog")
                priority_2+=("$resource_info")
                ;;
            "CatalogDeploy")
                priority_3+=("$resource_info")
                ;;
            "StatefulSet")
                priority_4+=("$resource_info")
                ;;
            "PVC"|"PV")
                priority_5+=("$resource_info")
                ;;
            "StorageClass")
                priority_6+=("$resource_info")
                ;;
            "Job")
                priority_7+=("$resource_info")
                ;;
            "Namespace")
                priority_9+=("$resource_info")
                ;;
            *)
                priority_8+=("$resource_info")
                ;;
        esac
    done
    
    # 우선순위에 따라 병합 (시나리오 9 삭제 순서와 동일, Namespace는 가장 마지막)
    all_resources=("${priority_1[@]}" "${priority_2[@]}" "${priority_3[@]}" "${priority_4[@]}" "${priority_5[@]}" "${priority_6[@]}" "${priority_7[@]}" "${priority_8[@]}" "${priority_9[@]}")

    # 리소스 삭제 실행
    echo ""
    echo "▶ 리소스 삭제"
    ui_divider thin
    echo ""
    
    # 6번 시나리오(서비스 메시) 리소스 삭제 여부 추적
    local scenario_6_deleted=false
    local del_idx=0
    
    for resource_info in "${all_resources[@]}"; do
        local resource_type="${resource_info%%:*}"
        local resource_name_with_source="${resource_info#*:}"
        local resource_name="${resource_name_with_source%%|*}"
        local source_file="${resource_info##*|}"
        
        if [[ -z "$resource_name" ]]; then
            ((failure_count++))
            failed_resources+=("$resource_type (이름 없음)")
            failed_http_codes+=("422")
            failed_messages+=("리소스 이름이 정의되지 않음")
            echo -e "${RED}❌ $resource_type: 이름이 정의되지 않음${NC}"
    vl_log_phase_sep
            continue
        fi
        
        # 6번 시나리오 리소스 확인 (Gateway, VirtualService, DestinationRule)
        if [[ "$resource_type" == "Gateway" || "$resource_type" == "VirtualService" || "$resource_type" == "DestinationRule" ]]; then
            scenario_6_deleted=true
        fi
        
        ((del_idx++))
        local step_name="${del_idx}. ${resource_type} 삭제 (DELETE)"
        vl_log_step_begin "$step_name"
        printf '  • 출처: %s\n' "$source_file"
        
        if delete_resource_from_k8s "$resource_type" "$resource_name" "$step_name"; then
            ((success_count++))
            declare -f drop_ids_entry_for_resource >/dev/null 2>&1 \
                && drop_ids_entry_for_resource "$resource_type" "$resource_name"
            vl_log_delete_delete_ok "$step_name" "$resource_type" "$resource_name"
        else
            ((failure_count++))
            failed_resources+=("$resource_type ($resource_name)")
            failed_http_codes+=("$LAST_FAILURE_HTTP_CODE")
            failed_messages+=("$LAST_FAILURE_MESSAGE")
            vl_log_delete_delete_fail "$step_name" "$resource_type" "$resource_name"
        fi
        
    vl_log_phase_sep
    done
    
    # 6번 시나리오 리소스(Gateway/VirtualService/DestinationRule)가 삭제되었으면 Namespace Istio 비활성화 (scenario_6_delete.sh 함수 재사용)
    if [[ "$scenario_6_deleted" == "true" ]]; then
        local step_istio="Istio Injection 비활성화 (post)"
        vl_log_step_begin "$step_istio"
        local ts_istio
        ts_istio=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        if disable_namespace_istio_injection; then
            record_step_result "$step_istio" "true" "$(end_step_timer "$step_istio")" "${LAST_HTTP_CODE:-200}" "" "$ts_istio"
            vl_log_delete_step_pass "$step_istio"
        else
            record_step_result "$step_istio" "false" "$(end_step_timer "$step_istio")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts_istio"
            vl_log_delete_step_fail "$step_istio" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        fi
    vl_log_phase_sep
    fi
    
    # 종료 시간 기록 및 소요 시간 계산
    local end_time=$(date +%s)
    local elapsed_time=$((end_time - start_time))
    local minutes=$((elapsed_time / 60))
    local seconds=$((elapsed_time % 60))
    
    # 소요 시간 포맷
    local time_display=""
    if [[ $minutes -gt 0 ]]; then
        time_display="${minutes}분 ${seconds}초"
    else
        time_display="${seconds}초"
    fi
    
    # 결과 표시
    echo "=================================================="
    echo "⏱️  소요 시간: $time_display"
    echo ""
    echo "📊 잔여 리소스 전체 삭제 결과:"
    echo "   - 총 리소스: $total_resources"
    echo "   - 성공: $success_count"
    echo "   - 실패: $failure_count"
    
    # 실패한 리소스가 있으면 상세 정보 표시
    if [[ $failure_count -gt 0 ]]; then
        echo ""
        echo "❌ 실패한 리소스 상세 정보:"
        for i in "${!failed_resources[@]}"; do
            local resource="${failed_resources[$i]}"
            local http_code="${failed_http_codes[$i]}"
            local message="${failed_messages[$i]}"
            echo "   - $resource: HTTP $http_code - $message"
        done
    fi
    
    echo ""
    
    # ids.env 파일들 정리
    echo "🗑️ 리소스 ID 파일들 정리 중..."
    cleanup_ids_files "$log_file"
    unset VIOLA_IDS_DROP_ALL
    
    # 로깅 종료
    end_logging
    
    if [[ $failure_count -eq 0 ]]; then
        echo "✅ 잔여 리소스 전체 삭제 완료"
        return 0
    else
        echo "⚠️ 일부 리소스 삭제에 실패했습니다."
        return 1
    fi
}

# =============================================================================
# 헬퍼 함수들 (HPA/VPA/Backup/BackupSchedule은 scenario_4/5/1_delete.sh 함수 재사용)
# =============================================================================

# ids.env 기준 시나리오 10 (GPU Pod) 잔여 리소스 여부
all_delete_is_s10_context() {
    [[ "${RESOURCE_PREFIX_NAME:-}" == *"s10"* || "${RESOURCE_PREFIX_NAME:-}" == *"S10"* ]] \
        || [[ "${SCENARIO_NAME:-}" == *"10."* && "${SCENARIO_NAME:-}" == *"GPU"* ]]
}

all_delete_apply_s10_api_headers() {
    [[ -n "${NAMESPACE_NAME:-}" ]] && export NAMESPACE="$NAMESPACE_NAME"
    export X_PROVIDER_ID="${S10_PROVIDER_NAME:-$X_PROVIDER_ID}"
    scen10_delete_set_cluster_api_headers "${S10_PROVIDER_NAME:-}" "${S10_CLUSTER_PROVIDER_NAME:-}"
}

# 시나리오 10 GPU namespace (bqa-s10-*-gpu-ns)
all_delete_is_s10_gpu_namespace() {
    local ns="${1:-}"
    [[ "$ns" == bqa-s10-*-gpu-ns ]]
}

# StorageClass 목록 조회 → 삭제 대상 선택 (0: 건너뛰기)
# 인자: ids.env 등에 기록된 StorageClass 이름(힌트, 없으면 빈 문자열)
# 결과: ALL_DELETE_SC_SELECTED (비어 있으면 건너뛰기)
all_delete_select_storageclass() {
    local ids_env_name="${1:-}"
    unset ALL_DELETE_SC_SELECTED

    echo ""
    echo -e "  ${YELLOW}📋 StorageClass 삭제 — 클러스터 목록에서 삭제할 StorageClass를 선택하세요.${NC}"
    if [[ -n "$ids_env_name" ]]; then
        echo "     (ids.env 기록 이름: $ids_env_name)"
    fi
    echo ""

    local list_resp
    list_resp=$(api_get_with_status "/multi-cluster/storage-class" "StorageClass 목록 조회")
    parse_api_response "$list_resp"
    local lcode="$API_PARSE_HTTP_CODE"
    local lbody="$API_PARSE_RESPONSE_BODY"
    local lok
    lok=$(echo "$lbody" | jq -r '.success // empty' 2>/dev/null)

    if [[ "$lcode" =~ ^(200|201|202)$ && "$lok" == "true" ]]; then
        local names_tsv
        names_tsv=$(echo "$lbody" | jq -r '
          (.data // [])
          | to_entries[]
          | [(.key|tostring), (.value.name // "-"), (.value.provisioner // "-"), (.value.clusterName // "-"), (.value.reclaimPolicy // "-"), (.value.volumeBindingMode // "-")]
          | @tsv' 2>/dev/null)

        if [[ -n "$names_tsv" ]]; then
            echo "  📋 StorageClass 목록:"
            printf "     %-3s  %-32s  %-24s  %-16s  %-10s  %-12s\n" "#" "NAME" "PROVISIONER" "CLUSTER" "RECLAIM" "BINDING"
            printf "     %-3s  %-32s  %-24s  %-16s  %-10s  %-12s\n" "---" "--------------------------------" "------------------------" "----------------" "----------" "------------"
            local idx=0
            local -a sc_names=()
            while IFS=$'\t' read -r i n p c r v; do
                sc_names+=("$n")
                local _mark=""
                [[ -n "$ids_env_name" && "$n" == "$ids_env_name" ]] && _mark=" *"
                printf "     %-3s  %-32s  %-24s  %-16s  %-10s  %-12s%s\n" "$((i+1))" "$n" "$p" "$c" "$r" "$v" "$_mark"
                idx=$((idx+1))
            done <<< "$names_tsv"
            echo ""
            [[ -n "$ids_env_name" ]] && echo "     (* = ids.env에 기록된 이름)"
            echo ""
            read -r -p "  ➜ 삭제할 StorageClass 번호 선택 (0=건너뛰기, 1-$idx): " _sel
            echo ""
            if [[ "$_sel" == "0" ]]; then
                echo "  ⏭️  StorageClass 삭제를 건너뜁니다."
                return 0
            fi
            if [[ "$_sel" =~ ^[0-9]+$ ]] && (( _sel >= 1 && _sel <= idx )); then
                local sel_name="${sc_names[$((_sel-1))]}"
                ALL_DELETE_SC_SELECTED="$sel_name"
                echo "  🔍 선택: '$sel_name' (상세 조회)"
                local detail
                detail=$(api_get_with_status "/storage-class/$sel_name" "StorageClass 상세 조회")
                parse_api_response "$detail"
                local dbody="$API_PARSE_RESPONSE_BODY"
                local dcode dok
                dcode="$API_PARSE_HTTP_CODE"
                dok=$(echo "$dbody" | jq -r '.success // empty' 2>/dev/null)
                if [[ "$dcode" =~ ^(200|201|202)$ && "$dok" == "true" ]]; then
                    print_storageclass_details_from_body "$dbody"
                else
                    echo "    ⚠️  StorageClass 상세 GET 실패 (HTTP $dcode)"
                fi
                echo ""
                return 0
            fi
            echo "  ⚠️  잘못된 번호입니다. StorageClass 삭제를 건너뜁니다."
            return 0
        fi
        echo "  ⚠️  StorageClass 목록이 비어 있습니다 (.data 없음)."
    else
        echo "  ⚠️  StorageClass 목록 조회 실패 (HTTP $lcode)"
    fi

    # 목록 조회 실패 시 ids.env 이름으로 수동 삭제 여부 확인
    if [[ -n "$ids_env_name" ]]; then
        echo ""
        read -r -p "  ➜ 목록 조회 불가. ids.env 기록 이름 '$ids_env_name' 으로 삭제할까요? (y/N): " _yn
        if [[ "$_yn" =~ ^[Yy]([Ee][Ss])?$ ]]; then
            ALL_DELETE_SC_SELECTED="$ids_env_name"
            return 0
        fi
    fi
    echo "  ⏭️  StorageClass 삭제를 건너뜁니다."
    return 0
}

# StorageClass 삭제 전 해당 StorageClass로 생성된 PVC/PV 목록 조회 후 scen9/scen11 전용만 삭제
delete_pvc_pv_for_storage_class() {
    local storage_class_name="$1"
    local _scenario="s9"
    if [[ "${SCENARIO_NAME:-}" == *"11"* || "${RESOURCE_PREFIX_NAME:-}" == *"s11"* ]]; then
        _scenario="s11"
    fi

    echo "  >> StorageClass 삭제 전 PVC/PV 확인 중... (시나리오 필터: $_scenario)"
    local pvc_list_resp pvc_http pvc_body pvc_ok
    pvc_list_resp=$(storageclass_fetch_pvcs "$storage_class_name" "StorageClass PVC 목록 조회")
    parse_api_response "$pvc_list_resp"
    pvc_http="$API_PARSE_HTTP_CODE"
    pvc_body="$API_PARSE_RESPONSE_BODY"
    pvc_ok=$(echo "$pvc_body" | jq -r '.success // empty' 2>/dev/null)

    if [[ ! "$pvc_http" =~ ^(200|201|202)$ || "$pvc_ok" != "true" ]]; then
        return 0
    fi

    if declare -F load_resource_ids >/dev/null 2>&1; then
        load_resource_ids >/dev/null 2>&1 || true
    fi

    while read -r item; do
        [[ -z "$item" ]] && continue
        local pvc_name pv_name
        pvc_name=$(echo "$item" | jq -r '.name')
        pv_name=$(echo "$item" | jq -r '.persistentVolume')

        if ! storage_pvc_is_owned_from_ids "$pvc_name" "$_scenario"; then
            continue
        fi

        if [[ -n "$pvc_name" && "$pvc_name" != "null" ]]; then
            echo "  >> PVC 삭제: $pvc_name"
            local pvc_endpoint="/namespaces/$NAMESPACE/persistentvolumeclaims/$pvc_name"
            local pvc_resp pvc_code
            pvc_resp=$(api_delete_with_status "$pvc_endpoint" "PVC 삭제")
            parse_api_response "$pvc_resp"
            pvc_code="$API_PARSE_HTTP_CODE"
            if [[ "$pvc_code" =~ ^(200|204)$ ]]; then
                echo "    ✅ PVC 삭제 완료: $pvc_name"
                storage_wait_pvc_released_from_storageclass "$storage_class_name" "$pvc_name" 1 30 || true
            else
                echo "    ⚠️ PVC 삭제 실패: $pvc_name (HTTP $pvc_code)"
            fi
        fi

        if storage_pvc_should_delete_bound_pv "$_scenario" && [[ -n "$pv_name" && "$pv_name" != "null" ]]; then
            echo "  >> PV 삭제: $pv_name"
            local pv_endpoint="/persistentvolumes/$pv_name"
            local pv_resp pv_code
            pv_resp=$(api_delete_with_status "$pv_endpoint" "PV 삭제")
            parse_api_response "$pv_resp"
            pv_code="$API_PARSE_HTTP_CODE"
            if [[ "$pv_code" =~ ^(200|204)$ ]]; then
                echo "    ✅ PV 삭제 완료: $pv_name"
            else
                echo "    ⚠️ PV 삭제 실패: $pv_name (HTTP $pv_code)"
            fi
        fi
    done < <(echo "$pvc_body" | jq -c '.data[]?' 2>/dev/null)
}

# StorageClass 삭제: 의존 PVC/PV 정리 후 delete_storage_class_resource 호출 (공유 SC는 SC DELETE 생략)
delete_storage_class_and_dependent_pvc_pv() {
    local storage_class_name="$1"
    delete_pvc_pv_for_storage_class "$storage_class_name"
    if storageclass_is_owned_by_resource_prefix "$storage_class_name"; then
        delete_storage_class_resource "$storage_class_name"
    else
        echo "  ⏭️  공유/외부 StorageClass($storage_class_name) — SC DELETE 생략"
    fi
}

# (호환) 기존 함수명 유지
delete_storage_class_with_dependencies() {
    delete_storage_class_and_dependent_pvc_pv "$@"
}

# ServiceCatalog 삭제 (ID로 삭제, 404는 이미 삭제로 간주)
delete_service_catalog_by_id() {
    local catalog_id="$1"
    if [[ ! "$catalog_id" =~ ^[0-9]+$ ]]; then
        echo "  ⚠️ ServiceCatalog 삭제 실패: ID가 숫자가 아닙니다 ($catalog_id). CATALOG_ID를 사용해야 합니다."
        export LAST_FAILURE_HTTP_CODE="422"
        export LAST_FAILURE_MESSAGE="ServiceCatalog ID는 숫자여야 합니다: $catalog_id"
        return 1
    fi
    local endpoint="/service-catalogs/catalogs/$catalog_id"
    echo "  >> API 호출: DELETE $endpoint"
    call_api_delete_with_parsing "$endpoint" "ServiceCatalog 삭제" "ID: $catalog_id" ""
}

# CatalogDeploy 삭제 (helm deployType, 404는 이미 삭제로 간주)
delete_catalog_deploy_by_name() {
    local resource_name="$1"
    local endpoint
    endpoint=$(viola_catalog_deploy_helm_endpoint "$resource_name")
    echo "  >> API 호출: DELETE $endpoint"
    call_api_delete_with_parsing "$endpoint" "CatalogDeploy 삭제" "$resource_name" ""
}

# StorageClass 삭제 함수 (templates/s9 — Helm MariaDB 시나리오)
delete_storage_class_resource() {
    local storage_class_name="$1"
    
    if [[ -z "$storage_class_name" ]]; then
        echo "❌ StorageClass 이름이 지정되지 않았습니다."
        export LAST_FAILURE_HTTP_CODE="422"
        export LAST_FAILURE_MESSAGE="StorageClass 이름이 지정되지 않음"
        return 1
    fi
    
    local template_file="$PROJECT_ROOT/templates/s9/storageclass_delete.json"
    if [[ ! -f "$template_file" ]]; then
        echo "❌ StorageClass 삭제 템플릿 파일을 찾을 수 없습니다: $template_file"
        export LAST_FAILURE_HTTP_CODE="500"
        export LAST_FAILURE_MESSAGE="템플릿 파일을 찾을 수 없음: $template_file"
        return 1
    fi
    
    # envsubst용 변수 준비
    local body_json=$(STORAGE_CLASS_NAME="$storage_class_name" X_PROVIDER_ID="$X_PROVIDER_ID" envsubst < "$template_file")
    
    # api_delete_with_status 사용 (scenario_9_delete.sh와 동일)
    start_step_timer_once "StorageClass 삭제"
    local api_response=$(api_delete_with_status "/multi-cluster/storage-class" "StorageClass 삭제" "$body_json")
    
    parse_api_response "$api_response"
    local http_code="$API_PARSE_HTTP_CODE"
    local response_body="$API_PARSE_RESPONSE_BODY"
    
    if [[ "$http_code" =~ ^(200|201|202|204)$ ]]; then
        export LAST_HTTP_CODE="$http_code"
        print_api_success "🗑️ DELETE 결과:" "$http_code" "$response_body" "🗑️ DELETE 성공: HTTP $http_code"
        return 0
    else
        local display_msg="$response_body"
        if command -v jq >/dev/null 2>&1 && echo "$response_body" | jq -e . >/dev/null 2>&1; then
            display_msg=$(echo "$response_body" | jq -r '.message // "Unknown error"')
        fi
        
        export LAST_FAILURE_HTTP_CODE="$http_code"
        export LAST_FAILURE_MESSAGE="$display_msg"
        echo "  ❌ DELETE 실패: HTTP $http_code"
        echo "    -> $display_msg"
        return 1
    fi
}

# ids.env 파일에서 리소스 정보 수집
collect_resources_from_file() {
    local file_path="$1"
    local source_label="$2"
    local log_file="$3"
    
    if [[ ! -f "$file_path" ]]; then
        # 파일이 없으면 조용히 리턴 (에러 메시지 출력하지 않음)
        return 1
    fi
    
    echo "   - 파일 처리 중: $(basename "$file_path")"
    
    # 파일에서 리소스 정보 추출
    while IFS= read -r line; do
        # export VARIABLE_NAME="value" 또는 export VARIABLE_ID=value 형태의 라인 처리
        local variable_name=""
        local resource_name=""
        
        # _NAME으로 끝나는 변수 처리
        if [[ "$line" =~ ^export[[:space:]]+([A-Z0-9_]+_NAME)=\"([^\"]+)\" ]]; then
            variable_name="${BASH_REMATCH[1]}"
            resource_name="${BASH_REMATCH[2]}"
        # _ID로 끝나는 변수 처리 (CATALOG_ID 등)
        elif [[ "$line" =~ ^export[[:space:]]+([A-Z0-9_]+_ID)=([0-9]+) ]]; then
            variable_name="${BASH_REMATCH[1]}"
            resource_name="${BASH_REMATCH[2]}"
        elif [[ "$line" =~ ^export[[:space:]]+(ABN_[A-Z0-9_]+)=\"([^\"]+)\" ]]; then
            variable_name="${BASH_REMATCH[1]}"
            resource_name="${BASH_REMATCH[2]}"
        elif [[ "$line" =~ ^export[[:space:]]+(S1_SCHEDULE_BACKUP(_FILE)?_NAME)=\"([^\"]+)\" ]]; then
            variable_name="${BASH_REMATCH[1]}"
            resource_name="${BASH_REMATCH[3]}"
        else
            continue
        fi
        
        # 리소스 타입 추출 및 변환
        local resource_type=""
        if declare -f _viola_ids_k8s_type_for_var >/dev/null 2>&1; then
            resource_type="$(_viola_ids_k8s_type_for_var "$variable_name")"
        fi
        if [[ -z "$resource_type" ]]; then
        case "$variable_name" in
            "CONFIGMAP_NAME"|"CONFIG_1_NAME"|"CONFIG_2_NAME") resource_type="ConfigMap" ;;
            "SECRET_NAME") resource_type="Secret" ;;
            "PVC_NAME"|"PVC1_NAME"|"PVC2_NAME") resource_type="PVC" ;;
            "PV_NAME"|"PV1_NAME"|"PV2_NAME") resource_type="PV" ;;
            "SERVICEACCOUNT_NAME") resource_type="ServiceAccount" ;;
            "ROLE_NAME") resource_type="Role" ;;
            "ROLEBINDING_NAME") resource_type="RoleBinding" ;;
            "RESOURCEQUOTA_NAME") resource_type="ResourceQuota" ;;
            "DEPLOYMENT_NAME"|"DEPLOYMENT_1_NAME"|"DEPLOYMENT_2_NAME"|"DEPLOYMENT_3_NAME"|"DEPLOYMENT_AUTO_NAME"|"DEPLOYMENT_INITIAL_NAME"|"DEPLOYMENT_OFF_NAME") resource_type="Deployment" ;;
            "CLUSTERROLE_NAME") resource_type="ClusterRole" ;;
            "CLUSTERROLEBINDING_NAME") resource_type="ClusterRoleBinding" ;;
            "CRONJOB_NAME") resource_type="CronJob" ;;
            "JOB_NAME"|"JOB1_NAME"|"JOB2_NAME") resource_type="Job" ;;
            "DAEMONSET_NAME") resource_type="DaemonSet" ;;
            "STATEFULSET_NAME") resource_type="StatefulSet" ;;
            "SERVICE_NAME"|"SERVICE_1_NAME"|"SERVICE_2_NAME"|"SERVICE_3_NAME") resource_type="Service" ;;
            "INGRESS_NAME") resource_type="Ingress" ;;
            "NETWORK_POLICY_INGRESS_NAME"|"NETWORK_POLICY_EGRESS_NAME") resource_type="NetworkPolicy" ;;
            "HPA_NAME") resource_type="HorizontalPodAutoscaler" ;;
            "VPA_AUTO_NAME"|"VPA_INITIAL_NAME"|"VPA_OFF_NAME") resource_type="VerticalPodAutoscaler" ;;
            "CRITICAL_POINT_NAME") resource_type="CriticalPoint" ;;
            "BACKUP_NAME"|"SCHEDULE_BACKUP_RESTORE_NAME") resource_type="Backup" ;;
            "SCHEDULE_BACKUP_NAME") resource_type="BackupSchedule" ;;
            "GATEWAY_NAME") resource_type="Gateway" ;;
            "VIRTUAL_SERVICE_NAME") resource_type="VirtualService" ;;
            "DESTINATION_RULE_NAME") resource_type="DestinationRule" ;;
            "STORAGE_CLASS_NAME") resource_type="StorageClass" ;;
            # CATALOG_NAME은 무시 (CATALOG_ID만 사용)
            "CATALOG_DEPLOYMENT_NAME"|"CATALOG_STATEFULSET_NAME") resource_type="CatalogDeploy" ;;
            "CATALOG_ID") 
                # CATALOG_ID는 숫자이므로 ServiceCatalog로 처리하되, 이름 대신 ID 사용
                resource_type="ServiceCatalog"
                # resource_name은 이미 CATALOG_ID 값이 됨
                ;;
            "POD_NAME") resource_type="Pod" ;;
            "NAMESPACE"|"NAMESPACE_NAME") resource_type="Namespace" ;;
            *) continue ;; # 지원하지 않는 리소스 타입은 건너뛰기
        esac
        fi
        
        if [[ -n "$resource_type" ]]; then
            # 리소스 정보를 배열에 추가 (형식: "리소스타입:리소스이름|출처")
            all_resources+=("$resource_type:$resource_name|$source_label")
            echo "     - 발견: $resource_type ($resource_name)  ← $source_label"
        fi
    done < "$file_path"
}

# k8s에서 리소스 삭제 (라우터: 공통 엔드포인트 → delete_single_resource, 전용 타입 → 개별 함수)
delete_resource_from_k8s() {
    local resource_type="$1"
    local resource_name="$2"
    local step_name="${3:-$resource_type 삭제}"
    
    if [[ -z "$resource_name" ]]; then
        return 1
    fi

    # 시나리오 10: GPU Pod·gpu-ns Namespace — provider 헤더 + multi-cluster namespace DELETE
    if all_delete_is_s10_context; then
		if [[ "$resource_type" == "Namespace" ]] && all_delete_is_s10_gpu_namespace "$resource_name"; then
			export NAMESPACE="$resource_name"
			all_delete_apply_s10_api_headers
			export VL_CLEANUP_TREAT_NOT_FOUND_AS_OK=1
			delete_s10_namespace_multi_cluster "$step_name"
			local _s10_rc=$?
			unset VL_CLEANUP_TREAT_NOT_FOUND_AS_OK
            if [[ "$_s10_rc" -ne 0 && "${LAST_FAILURE_MESSAGE:-}" == *"Resource not found"* ]]; then
                echo -e "  ${YELLOW}⏭️  이미 삭제됨: Namespace (${resource_name})${NC}"
                _s10_rc=0
            fi
            scen10_delete_clear_cluster_api_headers
            [[ -n "${NAMESPACE_NAME:-}" ]] && export NAMESPACE="$NAMESPACE_NAME"
            return "$_s10_rc"
        fi
        if [[ "$resource_type" == "Pod" && "$resource_name" == "${POD_NAME:-}" ]]; then
            all_delete_apply_s10_api_headers
            delete_single_resource "$resource_type" "$resource_name" "$step_name"
            local _s10_rc=$?
            scen10_delete_clear_cluster_api_headers
            return "$_s10_rc"
        fi
    fi
    
    # 공통 엔드포인트가 있으면 scenario_common.delete_single_resource 사용 (재시도·실패 기록 포함)
    local api_endpoint
    api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
    if [[ -n "$api_endpoint" ]]; then
        delete_single_resource "$resource_type" "$resource_name" "$step_name"
        return $?
    fi
    
    case "$resource_type" in
        HorizontalPodAutoscaler)
            delete_hpa_multi_cluster "$resource_name" "$step_name"
            return $?
            ;;
        VerticalPodAutoscaler)
            delete_vpa_multi_cluster "$resource_name" "$step_name"
            return $?
            ;;
        Backup)
            local use_schedule_restore="false"
            [[ "$resource_name" == *"-schedule-"* ]] && use_schedule_restore="true"
            delete_backup_multi_cluster "$resource_name" "$use_schedule_restore" "$step_name"
            return $?
            ;;
        BackupSchedule)
            delete_backup_schedule_multi_cluster "$resource_name" "$step_name"
            return $?
            ;;
        StorageClass)
            all_delete_select_storageclass "$resource_name"
            if [[ -z "${ALL_DELETE_SC_SELECTED:-}" ]]; then
                echo "  ⏭️ StorageClass 삭제 건너뜀 (사용자 선택 또는 목록 없음)"
                return 0
            fi
            echo "  >> 삭제 대상 StorageClass: $ALL_DELETE_SC_SELECTED"
            delete_storage_class_and_dependent_pvc_pv "$ALL_DELETE_SC_SELECTED"
            return $?
            ;;
        ServiceCatalog)
            delete_service_catalog_by_id "$resource_name"
            return $?
            ;;
        CatalogDeploy)
            delete_catalog_deploy_by_name "$resource_name"
            return $?
            ;;
        *)
            echo "❌ 지원하지 않는 리소스 타입: $resource_type"
            return 1
            ;;
    esac
}

# 시나리오 ID 파일들 정리 — 삭제 실패한 리소스 키는 유지
cleanup_ids_files() {
    local log_file="$1"
    local ids_dir="config/ids"
    local removed=0 kept=0 _idf _name

    echo "🗑️ 리소스 ID 파일들 정리 중..."

    if [[ ! -d "$ids_dir" ]]; then
        echo "   ⚠️ ids 디렉토리가 존재하지 않음: $ids_dir"
        return 0
    fi

    shopt -s nullglob
    for _idf in "$ids_dir"/s*_id.env "$ids_dir"/ids.env \
        "$ids_dir"/s*_id.env.backup.* "$ids_dir"/ids.env.backup.*; do
        [[ -f "$_idf" ]] || continue
        _name="$(basename "$_idf")"
        if declare -f viola_ids_has_remaining_resources >/dev/null 2>&1 \
            && viola_ids_has_remaining_resources "$_idf"; then
            echo "   ⚠️ $_name — 삭제 실패한 리소스 ID를 유지합니다."
            declare -f viola_ids_print_remaining_resources >/dev/null 2>&1 \
                && viola_ids_print_remaining_resources "$_idf"
            ((kept++))
            continue
        fi
        echo "   - $_name 삭제 중..."
        if rm -f "$_idf"; then
            echo "   ✅ $_name 삭제 완료"
            ((removed++))
        else
            echo "   ⚠️ $_name 삭제 실패"
        fi
    done
    shopt -u nullglob

    if [[ "$removed" -eq 0 && "$kept" -eq 0 ]]; then
        echo "   - 삭제할 리소스 ID 파일이 없음"
    else
        echo "   - ID 파일 삭제: $removed 개, 실패 항목 유지: $kept 개"
    fi
}


# =============================================================================
# 메인 실행
# =============================================================================

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # 스크립트가 직접 실행된 경우
    run_all_scenarios_delete
fi 