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
# s9/s11 StorageClass 소유 PVC는 개별 delete와 동일 함수 재사용
source "$PROJECT_ROOT/scripts/scenarios/delete/scenario_9_delete.sh"
source "$PROJECT_ROOT/scripts/scenarios/delete/scenario_11_delete.sh"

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
    [[ -f "${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/env.sh" ]] && source "${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/env.sh"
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
    echo -e "${PURPLE}${DOMAIN%%/v1/viola*}${NC}"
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

    local scenario_name="잔여 리소스 전체 삭제"
    SCENARIO_STARTED_AT="$(date '+%Y-%m-%d %H:%M:%S')"
    start_scenario_timer "$scenario_name"

    # 로깅 시스템 초기화 (init_logging에서 이미 tee 리다이렉션 설정함)
    local _log_dir="${LOG_DELETE_DIR:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/delete}"
    [[ "$_log_dir" != /* ]] && _log_dir="$PROJECT_ROOT/$_log_dir"
    local log_file="${_log_dir}/all_scenarios_delete_${TIMESTAMP}.log"
    init_logging "$log_file" "잔여 리소스 전체 삭제"
    
    echo "🗑️ 잔여 리소스 전체 삭제 시작..."
    echo ""
    export VIOLA_IDS_DROP_ALL=1
    declare -g -A ALL_DELETE_FAILED_PREFIX=()
    
    local total_resources=0
    local success_count=0
    local failure_count=0
    local skip_count=0
    failed_steps=()
    failed_http_codes=()
    failed_messages=()
    
    # sN_id.env · ids.env (및 구 backup) 에서 리소스 정보 수집 (전역 배열)
    declare -a all_resources=()
    ALL_DELETE_DISCOVER_FILES=0
    ALL_DELETE_DISCOVER_RUNS=0

    echo ""
    if declare -f vl_log_phase_header >/dev/null 2>&1; then
        vl_log_phase_header "잔여 리소스 발견"
    else
        echo "📋 잔여 리소스 발견"
        ui_divider thin
    fi
    echo ""
    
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
        for _idf in "${current_id_files[@]}"; do
            collect_resources_from_file "$_idf" "id" "$log_file"
            ids_context_path="$_idf"
        done
    fi

    # DROP_ALL 이 run 블록을 비우기 전에 s9/s11 ids를 복제 — PVC 정리는 이 스냅샷으로 수행
    all_delete_snapshot_sc_id_files

    if [[ ${#backup_files[@]} -gt 0 ]]; then
        for backup_file in "${backup_files[@]}"; do
            collect_resources_from_file "$backup_file" "backup" "$log_file"
        done
        [[ -z "$ids_context_path" ]] && ids_context_path="${backup_files[-1]}"
    fi

    if [[ -z "$ids_context_path" ]]; then
        echo "   (ID 파일 없음)"
        echo ""
    fi
    
    local _sc_leftover_runs=0
    if all_delete_ids_has_sc_runs "config/ids/s9_id.env" \
        || all_delete_ids_has_sc_runs "config/ids/s11_id.env" \
        || all_delete_ids_has_sc_runs "${ALL_DELETE_SC_SNAP_DIR:-}/s9_id.env" \
        || all_delete_ids_has_sc_runs "${ALL_DELETE_SC_SNAP_DIR:-}/s11_id.env"; then
        _sc_leftover_runs=1
    fi

    if [[ ${#all_resources[@]} -eq 0 && "$_sc_leftover_runs" -eq 0 ]]; then
        echo "⚠️ 삭제할 리소스가 없습니다."
        echo "💡 리소스 ID 파일이나 backup 파일에 삭제할 리소스 정보가 없습니다."
        local duration
        duration=$(end_scenario_timer "$scenario_name")
        print_scenario_result "$scenario_name" "$duration" 0 0 0 0
        all_delete_cleanup_sc_snapshots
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
    fi

    total_resources=${#all_resources[@]}
    echo ""
    echo "📊 발견 합계"
    printf '   • %-12s : %s\n' "ID 파일" "${ALL_DELETE_DISCOVER_FILES:-0}"
    printf '   • %-12s : %s\n' "run 블록" "${ALL_DELETE_DISCOVER_RUNS:-0}"
    printf '   • %-12s : %s\n' "리소스" "$total_resources"
    echo ""
    
    # 리소스 삭제 순서:
    # Secret → CatalogDeploy → ServiceCatalog → Deployment/StatefulSet/DaemonSet
    # → Job → Backup → BackupSchedule → 나머지 → PVC → PV → Namespace
    local -a priority_1=()  # Secret
    local -a priority_2=()  # CatalogDeploy
    local -a priority_3=()  # ServiceCatalog
    local -a priority_4=()  # Deployment / StatefulSet / DaemonSet
    local -a priority_7=()  # Job
    local -a priority_7b=() # Backup
    local -a priority_7c=() # BackupSchedule
    local -a priority_8=()  # 나머지
    local -a priority_5=()  # PVC (Namespace 직전, PV보다 먼저)
    local -a priority_5b=() # PV (Namespace 직전)
    local -a priority_9=()  # Namespace
    
    for resource_info in "${all_resources[@]}"; do
        local resource_type="${resource_info%%:*}"
        case "$resource_type" in
            "Secret")
                priority_1+=("$resource_info")
                ;;
            "CatalogDeploy")
                priority_2+=("$resource_info")
                ;;
            "ServiceCatalog")
                priority_3+=("$resource_info")
                ;;
            "Deployment"|"StatefulSet"|"DaemonSet")
                priority_4+=("$resource_info")
                ;;
            "Job")
                priority_7+=("$resource_info")
                ;;
            "Backup")
                priority_7b+=("$resource_info")
                ;;
            "BackupSchedule")
                priority_7c+=("$resource_info")
                ;;
            "PVC")
                priority_5+=("$resource_info")
                ;;
            "PV")
                priority_5b+=("$resource_info")
                ;;
            "StorageClass")
                # 공유/고객사 StorageClass는 all-delete 대상에서 제외
                continue
                ;;
            "Namespace")
                priority_9+=("$resource_info")
                ;;
            *)
                priority_8+=("$resource_info")
                ;;
        esac
    done
    
    all_resources=("${priority_1[@]}" "${priority_2[@]}" "${priority_3[@]}" "${priority_4[@]}" "${priority_7[@]}" "${priority_7b[@]}" "${priority_7c[@]}" "${priority_8[@]}" "${priority_5[@]}" "${priority_5b[@]}" "${priority_9[@]}")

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
            record_failure "$resource_type (이름 없음)" "422" "리소스 이름이 정의되지 않음"
            echo -e "${RED}❌ $resource_type: 이름이 정의되지 않음${NC}"
            all_delete_mark_failed_prefix "$source_file"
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

        # 시나리오 delete와 동일: GET → 없으면 SKIP, 있으면 DELETE 후 확인 GET
        if all_delete_precheck_then_skip "$resource_type" "$resource_name" "$step_name"; then
            ((skip_count++)) || true
            vl_log_phase_sep
            continue
        fi
        
        if delete_resource_from_k8s "$resource_type" "$resource_name" "$step_name"; then
            local _verify_ep=""
            _verify_ep=$(all_delete_resolve_get_endpoint "$resource_type" "$resource_name") || true
            if [[ -n "$_verify_ep" ]]; then
                all_delete_apply_get_headers "$resource_type" "$resource_name"
                if ! vl_delete_verify_gone "$_verify_ep" "$resource_type" "$resource_name"; then
                    all_delete_clear_get_headers
                    ((failure_count++))
                    record_failure "$step_name" "${VL_DELETE_GET_HTTP:-}" "삭제 후에도 리소스가 조회됨"
                    vl_log_delete_delete_fail "$step_name" "$resource_type" "$resource_name"
                    all_delete_mark_failed_prefix "$source_file"
                    vl_log_phase_sep
                    continue
                fi
                all_delete_clear_get_headers
            fi
            ((success_count++))
            declare -f drop_ids_entry_for_resource >/dev/null 2>&1 \
                && drop_ids_entry_for_resource "$resource_type" "$resource_name"
            vl_log_delete_delete_ok "$step_name" "$resource_type" "$resource_name"
        else
            ((failure_count++))
            record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
            vl_log_delete_delete_fail "$step_name" "$resource_type" "$resource_name"
            all_delete_mark_failed_prefix "$source_file"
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

    # s9/s11: 공유 StorageClass는 삭제하지 않음. 소유 PVC 삭제 성공 시 개별 delete와 같이 run 블록 제거
    all_delete_cleanup_sc_runs "s9" "config/ids/s9_id.env" success_count failure_count skip_count
    all_delete_cleanup_sc_runs "s11" "config/ids/s11_id.env" success_count failure_count skip_count
    
    local duration
    duration=$(end_scenario_timer "$scenario_name")
    print_scenario_result "$scenario_name" "$duration" \
        "$((success_count + failure_count + skip_count))" \
        "$success_count" "$failure_count" "$skip_count"
    
    cleanup_ids_files "$log_file" >/dev/null
    unset VIOLA_IDS_DROP_ALL
    all_delete_cleanup_sc_snapshots
    
    end_logging
    
    if [[ $failure_count -eq 0 ]]; then
        echo "✅ $scenario_name 완료"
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

all_delete_mark_failed_prefix() {
    local src="${1:-}"
    local pfx="${src##* · }"
    [[ -n "$pfx" && "$pfx" != "$src" ]] && ALL_DELETE_FAILED_PREFIX["$pfx"]=1
}

all_delete_ids_has_sc_runs() {
    local ids_file="${1:-}"
    [[ -f "$ids_file" ]] || return 1
    if declare -f viola_ids_list_run_prefixes >/dev/null 2>&1 \
        && [[ -n "$(viola_ids_list_run_prefixes "$ids_file" 2>/dev/null)" ]]; then
        return 0
    fi
    grep -q '^export STORAGE_CLASS_NAME=' "$ids_file" 2>/dev/null
}

all_delete_snapshot_sc_id_files() {
    ALL_DELETE_SC_SNAP_DIR="${TMPDIR:-/tmp}/viola_all_delete_sc_$$"
    mkdir -p "$ALL_DELETE_SC_SNAP_DIR"
    local sc
    for sc in s9 s11; do
        if [[ -f "config/ids/${sc}_id.env" ]]; then
            cp -f "config/ids/${sc}_id.env" "${ALL_DELETE_SC_SNAP_DIR}/${sc}_id.env"
        fi
    done
}

all_delete_cleanup_sc_snapshots() {
    if [[ -n "${ALL_DELETE_SC_SNAP_DIR:-}" && -d "$ALL_DELETE_SC_SNAP_DIR" ]]; then
        rm -rf "$ALL_DELETE_SC_SNAP_DIR"
    fi
    unset ALL_DELETE_SC_SNAP_DIR
}

all_delete_sc_src_file() {
    local scenario="${1:-}" live="${2:-}"
    local snap="${ALL_DELETE_SC_SNAP_DIR:-}/${scenario}_id.env"
    if [[ -f "$snap" ]]; then
        printf '%s\n' "$snap"
    else
        printf '%s\n' "$live"
    fi
}

# $1=s9|s11  $2=ids 파일  $3/$4/$5=카운터 이름
all_delete_cleanup_sc_runs() {
    local scenario="${1:-}"
    local ids_file="${2:-}"
    local cnt_ok="${3:-success_count}" cnt_fail="${4:-failure_count}" cnt_skip="${5:-skip_count}"
    local prefix src_file
    local -a prefixes=()

    [[ -n "$scenario" ]] || return 0
    src_file="$(all_delete_sc_src_file "$scenario" "$ids_file")"
    [[ -f "$src_file" ]] || return 0
    declare -f viola_ids_list_run_prefixes >/dev/null 2>&1 || return 0

    while IFS= read -r prefix || [[ -n "$prefix" ]]; do
        [[ -n "$prefix" ]] && prefixes+=("$prefix")
    done < <(viola_ids_list_run_prefixes "$src_file")

    if [[ ${#prefixes[@]} -eq 0 ]]; then
        if declare -f viola_ids_source_latest_run >/dev/null 2>&1 \
            && viola_ids_source_latest_run "$src_file" \
            && [[ -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
            prefixes+=("$RESOURCE_PREFIX_NAME")
        else
            return 0
        fi
    fi

    echo ""
    echo "▶ ${scenario} PVC 정리 (StorageClass는 삭제하지 않음)"
    ui_divider thin
    echo ""

    declare -f viola_ids_unset_exports_in_file >/dev/null 2>&1 \
        && viola_ids_unset_exports_in_file "$src_file"

    for prefix in "${prefixes[@]}"; do
        if ! viola_ids_source_run_prefix "$src_file" "$prefix"; then
            echo "  ⚠️ ${scenario} run 블록을 읽지 못했습니다: $prefix"
            continue
        fi
        [[ -n "${NAMESPACE_NAME:-}" ]] && export NAMESPACE="$NAMESPACE_NAME"
        if [[ "$scenario" == "s9" && -z "${CATALOG_STATEFULSET_NAME:-}" && -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
            export CATALOG_STATEFULSET_NAME="${RESOURCE_PREFIX_NAME}-statefulset-mariadb"
        fi

        echo "  • run ${prefix}"
        if ! all_delete_run_scen_pvc "$scenario" "$cnt_ok" "$cnt_fail" "$cnt_skip"; then
            ALL_DELETE_FAILED_PREFIX["$prefix"]=1
            echo "  ⏭️ PVC 삭제 실패 — ${scenario} run 블록 유지: $prefix"
            echo ""
            continue
        fi
        if [[ -n "${ALL_DELETE_FAILED_PREFIX[$prefix]:-}" ]]; then
            echo "  ⏭️ 이 run의 다른 리소스 삭제 실패 — ${scenario} run 블록 유지: $prefix"
            echo ""
            continue
        fi
        if [[ -f "$ids_file" ]] && declare -f viola_ids_cleanup_empty_runs >/dev/null 2>&1; then
            viola_ids_cleanup_empty_runs "$ids_file"
            if viola_ids_list_run_prefixes "$ids_file" 2>/dev/null | grep -Fxq "$prefix"; then
                echo "  ⏭️ ids에 남은 항목이 있어 ${scenario} run 유지: $prefix"
            else
                echo "  ✅ ${scenario} run 블록 제거: $prefix"
            fi
        fi
        echo ""
    done
}

# 개별 s9/s11 delete 의 StorageClass PVC(또는 s9 static PV/PVC) 삭제와 동일
all_delete_run_scen_pvc() {
    local scenario="${1:-}"
    local phase_num=0
    local sts

    case "$scenario" in
        s9)
            if [[ -n "${S9_USE_STATIC_PVC:-}" && -n "${PVC_NAME:-}" ]]; then
                declare -f _s9d_static_pvc_pv >/dev/null 2>&1 || return 1
                _s9d_static_pvc_pv phase_num
            elif [[ -n "${STORAGE_CLASS_NAME:-}" ]]; then
                declare -f _s9d_sc_pvc_pv >/dev/null 2>&1 || return 1
                _s9d_sc_pvc_pv phase_num "${CATALOG_STATEFULSET_NAME:-}"
            elif declare -f _s9d_pvc_pv_omit >/dev/null 2>&1; then
                _s9d_pvc_pv_omit phase_num
            else
                return 0
            fi
            ;;
        s11)
            sts="${STATEFULSET_NAME:-}"
            [[ -z "$sts" && -n "${RESOURCE_PREFIX_NAME:-}" ]] && sts="${RESOURCE_PREFIX_NAME}-mariadb"
            export STATEFULSET_NAME="$sts"
            declare -f _s11d_sc_pvc >/dev/null 2>&1 || return 1
            _s11d_sc_pvc phase_num "$sts"
            ;;
        *)
            return 0
            ;;
    esac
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

# ids 파일에서 리소스 수집 후 파일·run prefix 단위로 화면 출력
collect_resources_from_file() {
    local file_path="$1"
    local source_kind="${2:-id}"
    local log_file="$3"
    local file_base current_prefix="-"
    local -a _disc_rows=()
    local -A _disc_seen_prefix=()
    local file_n=0 run_n=0
    
    if [[ ! -f "$file_path" ]]; then
        return 1
    fi

    file_base="$(basename "$file_path")"
    
    while IFS= read -r line || [[ -n "$line" ]]; do
        local variable_name=""
        local resource_name=""

        if [[ "$line" =~ ^export[[:space:]]+RESOURCE_PREFIX_NAME=\"([^\"]+)\" ]]; then
            current_prefix="${BASH_REMATCH[1]}"
            continue
        fi
        if [[ "$line" =~ ^export[[:space:]]+ABN_RUN_SUFFIX=\"([^\"]+)\" ]]; then
            [[ "$current_prefix" == "-" || -z "$current_prefix" ]] && current_prefix="${BASH_REMATCH[1]}"
        fi
        
        if [[ "$line" =~ ^export[[:space:]]+([A-Z0-9_]+_NAME)=\"([^\"]+)\" ]]; then
            variable_name="${BASH_REMATCH[1]}"
            resource_name="${BASH_REMATCH[2]}"
        elif [[ "$line" =~ ^export[[:space:]]+([A-Z0-9_]+_ID)=\"?([0-9]+)\"? ]]; then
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
        [[ "$variable_name" == "RESOURCE_PREFIX_NAME" || "$variable_name" == "SCENARIO_NAME" || "$variable_name" == "STORAGE_CLASS_NAME" ]] && continue
        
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
            local src_label="$file_base"
            [[ -n "$current_prefix" && "$current_prefix" != "-" ]] && src_label="${file_base} · ${current_prefix}"
            all_resources+=("$resource_type:$resource_name|$src_label")
            _disc_rows+=("${current_prefix}|${resource_type}|${resource_name}")
            file_n=$((file_n + 1))
            if [[ -z "${_disc_seen_prefix[$current_prefix]:-}" ]]; then
                _disc_seen_prefix[$current_prefix]=1
                run_n=$((run_n + 1))
            fi
        fi
    done < "$file_path"

    # s9: ids에 CATALOG_STATEFULSET_NAME이 없어도 개별 delete와 같이 prefix로 설치본 삭제
    if [[ "$file_base" == s9_id.env* ]]; then
        local _pfx _has_deploy _deploy _drow
        for _pfx in "${!_disc_seen_prefix[@]}"; do
            [[ -z "$_pfx" || "$_pfx" == "-" ]] && continue
            _has_deploy=0
            for _drow in "${_disc_rows[@]}"; do
                [[ "$_drow" == "${_pfx}|CatalogDeploy|"* ]] && { _has_deploy=1; break; }
            done
            if [[ "$_has_deploy" -eq 0 ]]; then
                _deploy="${_pfx}-statefulset-mariadb"
                all_resources+=("CatalogDeploy:${_deploy}|${file_base} · ${_pfx}")
                _disc_rows+=("${_pfx}|CatalogDeploy|${_deploy}")
                file_n=$((file_n + 1))
            fi
        done
    fi

    ALL_DELETE_DISCOVER_FILES=$((ALL_DELETE_DISCOVER_FILES + 1))
    ALL_DELETE_DISCOVER_RUNS=$((ALL_DELETE_DISCOVER_RUNS + run_n))

    echo -e "📁 ${CYAN:-}${file_base}${NC:-}"
    if [[ "$source_kind" == "backup" ]]; then
        echo "   구분: 이전 backup"
    fi
    if [[ "$file_n" -eq 0 ]]; then
        echo "   (삭제 대상 리소스 없음)"
        echo ""
        return 0
    fi

    local _prev="" _row _rp _rt _rn
    for _row in "${_disc_rows[@]}"; do
        _rp="${_row%%|*}"
        _rt="${_row#*|}"
        _rn="${_rt#*|}"
        _rt="${_rt%%|*}"
        if [[ "$_rp" != "$_prev" ]]; then
            echo ""
            if [[ -n "$_rp" && "$_rp" != "-" ]]; then
                echo "   ▶ run  ${_rp}"
            else
                echo "   ▶ run  (prefix 없음)"
            fi
            _prev="$_rp"
        fi
        printf '      %-22s %s\n' "$_rt" "$_rn"
    done
    echo ""
    printf '   소계 %s개  ·  run %s\n' "$file_n" "$run_n"
    echo ""
}

# GET 경로 (시나리오 delete와 동일). Backup/BackupSchedule은 GET 엔드포인트가 없어 생략.
all_delete_resolve_get_endpoint() {
    local resource_type="$1"
    local resource_name="$2"
    case "$resource_type" in
        ServiceCatalog)
            echo "/service-catalogs/catalogs/$resource_name"
            ;;
        CatalogDeploy)
            viola_catalog_deploy_helm_endpoint "$resource_name"
            ;;
        StorageClass)
            echo "/storage-class/$resource_name"
            ;;
        Backup|BackupSchedule)
            return 1
            ;;
        *)
            get_delete_endpoint "$resource_type" "$resource_name" || return 1
            ;;
    esac
    return 0
}

all_delete_quiet_get() {
    local endpoint="$1" label="$2"
    if declare -f vl_delete_quiet_get >/dev/null 2>&1; then
        vl_delete_quiet_get "$endpoint" "$label"
        ALL_DELETE_GET_HTTP="$VL_DELETE_GET_HTTP"
        ALL_DELETE_GET_BODY="$VL_DELETE_GET_BODY"
        return 0
    fi
    local resp saved_quiet="${VL_API_PRINT_QUIET:-}"
    VL_API_PRINT_QUIET=1
    resp=$(api_get_with_status "$endpoint" "$label")
    parse_api_response "$resp"
    if [[ -n "$saved_quiet" ]]; then
        VL_API_PRINT_QUIET="$saved_quiet"
    else
        unset VL_API_PRINT_QUIET
    fi
    ALL_DELETE_GET_HTTP="$API_PARSE_HTTP_CODE"
    ALL_DELETE_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

all_delete_apply_get_headers() {
    local resource_type="$1" resource_name="$2"
    ALL_DELETE_GET_S10_HEADERS=0
    if ! all_delete_is_s10_context; then
        return 0
    fi
    if [[ "$resource_type" == "Namespace" ]] && all_delete_is_s10_gpu_namespace "$resource_name"; then
        export NAMESPACE="$resource_name"
        all_delete_apply_s10_api_headers
        ALL_DELETE_GET_S10_HEADERS=1
    elif [[ "$resource_type" == "Pod" && "$resource_name" == "${POD_NAME:-}" ]]; then
        all_delete_apply_s10_api_headers
        ALL_DELETE_GET_S10_HEADERS=1
    fi
}

all_delete_clear_get_headers() {
    if [[ "${ALL_DELETE_GET_S10_HEADERS:-0}" -eq 1 ]]; then
        declare -f scen10_delete_clear_cluster_api_headers >/dev/null 2>&1 \
            && scen10_delete_clear_cluster_api_headers
        [[ -n "${NAMESPACE_NAME:-}" ]] && export NAMESPACE="$NAMESPACE_NAME"
        ALL_DELETE_GET_S10_HEADERS=0
    fi
}

# 0=리소스 없음 → SKIP (호출측에서 continue). 1=존재함 또는 GET 생략 → DELETE 진행
all_delete_precheck_then_skip() {
    local resource_type="$1" resource_name="$2" step_name="$3"
    local get_ep=""

    all_delete_apply_get_headers "$resource_type" "$resource_name"
    get_ep=$(all_delete_resolve_get_endpoint "$resource_type" "$resource_name") || true
    if [[ -z "$get_ep" ]]; then
        all_delete_clear_get_headers
        return 1
    fi

    all_delete_quiet_get "$get_ep" "$step_name"
    unset VL_LOG_API_FAIL_SUMMARY_DONE
    if declare -f vl_delete_is_gone >/dev/null 2>&1 \
        && vl_delete_is_gone "$ALL_DELETE_GET_HTTP" "$ALL_DELETE_GET_BODY"; then
        echo "  📄 확인 결과"
        if declare -f viola_api_kv_line >/dev/null 2>&1; then
            viola_api_kv_line "message" "조회된 리소스가 없어 삭제를 건너뛰고 ids에서 제거합니다."
        else
            printf '     %-*s : %s\n' "${VIOLA_API_KV_LABEL_WIDTH:-20}" "message" \
                "조회된 리소스가 없어 삭제를 건너뛰고 ids에서 제거합니다."
        fi
        echo ""
        declare -f drop_ids_entry_for_resource >/dev/null 2>&1 \
            && drop_ids_entry_for_resource "$resource_type" "$resource_name"
        all_delete_clear_get_headers
        return 0
    fi

    if declare -f vl_delete_print_get_block >/dev/null 2>&1; then
        vl_delete_print_get_block "pre" "$ALL_DELETE_GET_HTTP" "$ALL_DELETE_GET_BODY" "$resource_name"
    fi
    all_delete_clear_get_headers
    return 1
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
    
    # HPA/VPA DELETE는 개별 scen4/5와 동일 — /multi-cluster/... (namespace DELETE는 500)
    case "$resource_type" in
        HorizontalPodAutoscaler)
            delete_hpa_multi_cluster "$resource_name" "$step_name"
            return $?
            ;;
        VerticalPodAutoscaler)
            delete_vpa_multi_cluster "$resource_name" "$step_name"
            return $?
            ;;
    esac

    # 공통 엔드포인트가 있으면 scenario_common.delete_single_resource 사용 (재시도·실패 기록 포함)
    local api_endpoint
    api_endpoint=$(get_delete_endpoint "$resource_type" "$resource_name") || true
    if [[ -n "$api_endpoint" ]]; then
        delete_single_resource "$resource_type" "$resource_name" "$step_name"
        return $?
    fi
    
    case "$resource_type" in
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
            echo "  ⏭️ StorageClass는 all-delete에서 삭제하지 않습니다."
            return 0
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

# 시나리오 ID 파일 정리 — 화면 출력 없음. s*_id.env 는 삭제하지 않음
cleanup_ids_files() {
    local ids_dir="config/ids"
    local _idf _name

    [[ -d "$ids_dir" ]] || return 0

    shopt -s nullglob
    for _idf in "$ids_dir"/s*_id.env "$ids_dir"/ids.env \
        "$ids_dir"/s*_id.env.backup.* "$ids_dir"/ids.env.backup.*; do
        [[ -f "$_idf" ]] || continue
        _name="$(basename "$_idf")"
        declare -f viola_ids_cleanup_empty_runs >/dev/null 2>&1 \
            && viola_ids_cleanup_empty_runs "$_idf"
        if declare -f viola_ids_has_remaining_resources >/dev/null 2>&1 \
            && viola_ids_has_remaining_resources "$_idf"; then
            continue
        fi
        if [[ "$_name" == *.backup.* ]]; then
            rm -f "$_idf" 2>/dev/null || true
        fi
    done
    shopt -u nullglob
}


# =============================================================================
# 메인 실행
# =============================================================================

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # 스크립트가 직접 실행된 경우
    run_all_scenarios_delete
fi 