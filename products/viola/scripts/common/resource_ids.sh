#!/bin/bash
# =============================================================================
# K8s API 자동화 - 리소스 ID 관리 시스템
# =============================================================================

# PROJECT_ROOT: 이미 설정돼 있으면 유지, 없을 때만 계산
_RI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${_RI_DIR}/../.." && pwd)}"
unset _RI_DIR

# =============================================================================
# 리소스 ID 파일 경로 (시나리오별 s1_id.env — 백업도 시나리오 구분)
# =============================================================================

# 시나리오 번호 → 파일명 (1 → s1_id.env, abn → s_abn_id.env)
viola_ids_basename() {
    local scen="${1:-${VIOLA_IDS_SCENARIO:-}}"
    case "$scen" in
        abn | 90 | ABN) echo "s_abn_id.env" ;;
        [0-9]*) echo "s${scen}_id.env" ;;
        *) echo "ids.env" ;;
    esac
}

viola_ids_dir() {
    echo "${PROJECT_ROOT}/config/ids"
}

# 시나리오 ID 파일 절대경로. 인자 있으면 해당 시나리오, 없으면 현재(VIOLA_IDS_FILE) 사용
viola_ids_file() {
    local scen="${1:-}"
    if [[ -n "$scen" ]]; then
        echo "$(viola_ids_dir)/$(viola_ids_basename "$scen")"
        return 0
    fi
    if [[ -n "${VIOLA_IDS_FILE:-}" ]]; then
        echo "$VIOLA_IDS_FILE"
        return 0
    fi
    echo "$(viola_ids_dir)/$(viola_ids_basename)"
}

# 이후 save/load/init 가 쓸 시나리오 ID 파일 고정
viola_ids_use_scenario() {
    local scen="$1"
    [[ -n "$scen" ]] || return 1
    export VIOLA_IDS_SCENARIO="$scen"
    export VIOLA_IDS_FILE="$(viola_ids_dir)/$(viola_ids_basename "$scen")"
}

# 로드용: 시나리오 파일 → 구 ids.env 폴백
viola_ids_resolve_existing() {
    local preferred
    preferred="$(viola_ids_file "${1:-}")"
    if [[ -f "$preferred" ]]; then
        echo "$preferred"
        return 0
    fi
    if [[ -f "$(viola_ids_dir)/ids.env" ]]; then
        echo "$(viola_ids_dir)/ids.env"
        return 0
    fi
    return 1
}

# =============================================================================
# 리소스 ID 관리 함수
# =============================================================================

# ids.env export 변수명 결정 (기본: TYPE → TYPE_NAME, 예외 키는 그대로)
_resource_ids_var_name() {
    local resource_type="$1"
    if [[ "$resource_type" == *"_NAME" || "$resource_type" == "S1_BACKUP_CYCLE_DONE" || "$resource_type" == "S9_USE_STATIC_PVC" || "$resource_type" == "CATALOG_ID" ]]; then
        echo "$resource_type"
    elif [[ "$resource_type" == "RESOURCE_PREFIX" ]]; then
        echo "RESOURCE_PREFIX_NAME"
    else
        echo "$(echo "$resource_type" | tr '[:lower:]' '[:upper:]')_NAME"
    fi
}

# 시나리오 ID 파일에서 특정 export 키 한 줄을 갱신 (동일 키 중복 방지)
rewrite_resource_id() {
    local resource_type="$1"
    local resource_name="$2"
    local ids_file
    ids_file="$(viola_ids_file)"

    local variable_name
    variable_name="$(_resource_ids_var_name "$resource_type")"

    mkdir -p "$PROJECT_ROOT/config/ids"
    local line="export ${variable_name}=\"${resource_name}\""
    if [[ -f "$ids_file" ]]; then
        grep -v "^export ${variable_name}=" "$ids_file" > "${ids_file}.tmp" 2>/dev/null || true
        {
            cat "${ids_file}.tmp" 2>/dev/null
            echo "$line"
        } > "$ids_file"
        rm -f "${ids_file}.tmp"
    else
        echo "$line" >> "$ids_file"
    fi
}

# 시나리오 ID 파일에서 특정 export 키 한 줄만 제거 (파일의 나머지 키는 유지)
remove_resource_id() {
    local resource_type="$1"
    local ids_file variable_name
    ids_file="$(viola_ids_file)"
    variable_name="$(_resource_ids_var_name "$resource_type")"

    if [[ -f "$ids_file" ]]; then
        grep -v "^export ${variable_name}=" "$ids_file" > "${ids_file}.tmp" 2>/dev/null || true
        mv "${ids_file}.tmp" "$ids_file"
    fi
    unset "$variable_name" 2>/dev/null || true
}

# ids export 변수 → k8s/API 리소스 타입 (메타·TC 키는 빈 문자열)
_viola_ids_k8s_type_for_var() {
    case "$1" in
        CONFIGMAP_NAME | CONFIG_1_NAME | CONFIG_2_NAME) echo "ConfigMap" ;;
        SECRET_NAME) echo "Secret" ;;
        PVC_NAME | PVC1_NAME | PVC2_NAME) echo "PVC" ;;
        PV_NAME | PV1_NAME | PV2_NAME) echo "PV" ;;
        SERVICEACCOUNT_NAME) echo "ServiceAccount" ;;
        ROLE_NAME) echo "Role" ;;
        ROLEBINDING_NAME) echo "RoleBinding" ;;
        RESOURCEQUOTA_NAME) echo "ResourceQuota" ;;
        DEPLOYMENT_NAME | DEPLOYMENT_1_NAME | DEPLOYMENT_2_NAME | DEPLOYMENT_3_NAME | DEPLOYMENT_AUTO_NAME | DEPLOYMENT_INITIAL_NAME | DEPLOYMENT_OFF_NAME) echo "Deployment" ;;
        CLUSTERROLE_NAME) echo "ClusterRole" ;;
        CLUSTERROLEBINDING_NAME) echo "ClusterRoleBinding" ;;
        CRONJOB_NAME) echo "CronJob" ;;
        JOB_NAME | JOB1_NAME | JOB2_NAME | SQL_CHECK_JOB_NAME) echo "Job" ;;
        DAEMONSET_NAME) echo "DaemonSet" ;;
        STATEFULSET_NAME) echo "StatefulSet" ;;
        SERVICE_NAME | SERVICE_1_NAME | SERVICE_2_NAME | SERVICE_3_NAME) echo "Service" ;;
        INGRESS_NAME) echo "Ingress" ;;
        NETWORK_POLICY_INGRESS_NAME | NETWORK_POLICY_EGRESS_NAME) echo "NetworkPolicy" ;;
        HPA_NAME) echo "HorizontalPodAutoscaler" ;;
        VPA_AUTO_NAME | VPA_INITIAL_NAME | VPA_OFF_NAME) echo "VerticalPodAutoscaler" ;;
        CRITICAL_POINT_NAME) echo "CriticalPoint" ;;
        BACKUP_NAME | SCHEDULE_BACKUP_RESTORE_NAME | S1_SCHEDULE_BACKUP_FILE_NAME) echo "Backup" ;;
        SCHEDULE_BACKUP_NAME | S1_SCHEDULE_BACKUP_NAME) echo "BackupSchedule" ;;
        GATEWAY_NAME) echo "Gateway" ;;
        VIRTUAL_SERVICE_NAME) echo "VirtualService" ;;
        DESTINATION_RULE_NAME) echo "DestinationRule" ;;
        STORAGE_CLASS_NAME) echo "StorageClass" ;;
        CATALOG_DEPLOYMENT_NAME | CATALOG_STATEFULSET_NAME) echo "CatalogDeploy" ;;
        CATALOG_ID) echo "ServiceCatalog" ;;
        POD_NAME) echo "Pod" ;;
        NAMESPACE | NAMESPACE_NAME) echo "Namespace" ;;
        ABN_DEPLOY_*) echo "Deployment" ;;
        ABN_SVC_*) echo "Service" ;;
        ABN_POD_*) echo "Pod" ;;
        ABN_PVC_*) echo "PVC" ;;
        ABN_PV_*) echo "PV" ;;
        ABN_HPA_*) echo "HorizontalPodAutoscaler" ;;
        ABN_CONFIGMAP_*) echo "ConfigMap" ;;
        ABN_SECRET_*) echo "Secret" ;;
        *) echo "" ;;
    esac
}

# 삭제 API 타입 별칭과 ids 변수 매핑이 같은 리소스인지
_viola_ids_var_matches_type() {
    local var="$1" typ="$2" mapped
    mapped="$(_viola_ids_k8s_type_for_var "$var")"
    [[ -n "$mapped" ]] || return 1
    [[ -z "$typ" || "$typ" == "$mapped" ]] && return 0
    case "$typ" in
        HPA) [[ "$mapped" == "HorizontalPodAutoscaler" ]] ;;
        VPA) [[ "$mapped" == "VerticalPodAutoscaler" ]] ;;
        NetworkPolicy | "NetworkPolicy(Ingress)" | "NetworkPolicy(Egress)") [[ "$mapped" == "NetworkPolicy" ]] ;;
        CatalogStatefulset | CatalogDeploy) [[ "$mapped" == "CatalogDeploy" ]] ;;
        *) return 1 ;;
    esac
}

# 한 ids 파일에서 type+name 에 해당하는 export 줄만 제거 (실패 항목은 유지)
_viola_ids_drop_entry_in_file() {
    local resource_type="$1" resource_name="$2" ids_file="$3"
    local line var val tmp dropped=0

    [[ -n "$resource_name" && -f "$ids_file" ]] || return 0
    tmp="${ids_file}.tmp.$$"
    : >"$tmp" || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        var=""
        val=""
        if [[ "$line" =~ ^export[[:space:]]+([A-Z0-9_]+)=\"([^\"]*)\" ]]; then
            var="${BASH_REMATCH[1]}"
            val="${BASH_REMATCH[2]}"
        elif [[ "$line" =~ ^export[[:space:]]+([A-Z0-9_]+)=([^[:space:]]+) ]]; then
            var="${BASH_REMATCH[1]}"
            val="${BASH_REMATCH[2]}"
            val="${val%\"}"
            val="${val#\"}"
        fi
        if [[ -n "$var" && "$val" == "$resource_name" ]] && _viola_ids_var_matches_type "$var" "$resource_type"; then
            dropped=1
            unset "$var" 2>/dev/null || true
            continue
        fi
        printf '%s\n' "$line" >>"$tmp"
    done <"$ids_file"
    if [[ "$dropped" -eq 1 ]]; then
        mv "$tmp" "$ids_file"
    else
        rm -f "$tmp"
    fi
    return 0
}

# config/ids 아래 현재·backup ids 파일 목록
viola_ids_list_files() {
    local ids_dir
    ids_dir="$(viola_ids_dir)"
    [[ -d "$ids_dir" ]] || return 0
    shopt -s nullglob
    local f
    for f in "$ids_dir"/s*_id.env "$ids_dir"/ids.env \
        "$ids_dir"/s*_id.env.backup.* "$ids_dir"/ids.env.backup.*; do
        [[ -f "$f" ]] && printf '%s\n' "$f"
    done
    shopt -u nullglob
}

# 삭제 성공(또는 이미 없음)한 리소스의 ids 기록 제거
# $1=타입 $2=이름 $3=파일(생략 시 VIOLA_IDS_DROP_FILE → 현재 시나리오 파일)
# VIOLA_IDS_DROP_ALL=1 이면 config/ids 전체에서 동일 type+name 제거
drop_ids_entry_for_resource() {
    local resource_type="$1" resource_name="$2" ids_file="${3:-}"
    local f
    # 시나리오1 15단계: 복원 검증용으로 ids·셸 변수는 유지
    [[ "${VIOLA_IDS_SKIP_DROP:-0}" == "1" ]] && return 0
    [[ -n "$resource_name" ]] || return 0
    if [[ "${VIOLA_IDS_DROP_ALL:-0}" == "1" ]]; then
        while IFS= read -r f; do
            [[ -n "$f" ]] && _viola_ids_drop_entry_in_file "$resource_type" "$resource_name" "$f"
        done < <(viola_ids_list_files)
        return 0
    fi
    if [[ -z "$ids_file" ]]; then
        ids_file="${VIOLA_IDS_DROP_FILE:-}"
    fi
    if [[ -z "$ids_file" ]]; then
        ids_file="$(viola_ids_file)"
    fi
    _viola_ids_drop_entry_in_file "$resource_type" "$resource_name" "$ids_file"
}

# ids 파일에 아직 k8s/API 리소스 키가 남아 있는지
viola_ids_has_remaining_resources() {
    local ids_file="${1:-$(viola_ids_file)}" line var mapped
    [[ -f "$ids_file" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" =~ ^export[[:space:]]+([A-Z0-9_]+)= ]]; then
            var="${BASH_REMATCH[1]}"
            mapped="$(_viola_ids_k8s_type_for_var "$var")"
            [[ -n "$mapped" ]] && return 0
        fi
    done <"$ids_file"
    return 1
}

# 남은 리소스 키=값 한 줄씩 출력
viola_ids_print_remaining_resources() {
    local ids_file="${1:-$(viola_ids_file)}" line var val mapped
    [[ -f "$ids_file" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        var=""
        val=""
        if [[ "$line" =~ ^export[[:space:]]+([A-Z0-9_]+)=\"([^\"]*)\" ]]; then
            var="${BASH_REMATCH[1]}"
            val="${BASH_REMATCH[2]}"
        elif [[ "$line" =~ ^export[[:space:]]+([A-Z0-9_]+)=([^[:space:]]+) ]]; then
            var="${BASH_REMATCH[1]}"
            val="${BASH_REMATCH[2]}"
        fi
        [[ -n "$var" ]] || continue
        mapped="$(_viola_ids_k8s_type_for_var "$var")"
        [[ -n "$mapped" ]] || continue
        echo "   - ${var}=${val}"
    done <"$ids_file"
}

# 시나리오1 K8s 리소스 이름을 ids.env 에 고정 (백업 API 저장 시 덮어쓰기 방지)
s1_freeze_k8s_resource_ids() {
    rewrite_resource_id "CONFIGMAP_NAME" "${CONFIGMAP_NAME:-}"
    rewrite_resource_id "SECRET_NAME" "${SECRET_NAME:-}"
    rewrite_resource_id "PVC_NAME" "${PVC_NAME:-}"
    rewrite_resource_id "PV_NAME" "${PV_NAME:-}"
    rewrite_resource_id "SERVICEACCOUNT_NAME" "${SERVICEACCOUNT_NAME:-}"
    rewrite_resource_id "ROLE_NAME" "${ROLE_NAME:-}"
    rewrite_resource_id "ROLEBINDING_NAME" "${ROLEBINDING_NAME:-}"
    rewrite_resource_id "RESOURCEQUOTA_NAME" "${RESOURCEQUOTA_NAME:-}"
    rewrite_resource_id "DEPLOYMENT_NAME" "${DEPLOYMENT_NAME:-}"
    rewrite_resource_id "CLUSTERROLE_NAME" "${CLUSTERROLE_NAME:-}"
    rewrite_resource_id "CLUSTERROLEBINDING_NAME" "${CLUSTERROLEBINDING_NAME:-}"
    rewrite_resource_id "RESOURCE_PREFIX_NAME" "${resource_prefix:-}"
}

# 리소스 ID 저장 함수
save_resource_id() {
    local resource_type="$1"
    local resource_name="$2"
    local ids_file
    ids_file="$(viola_ids_file)"
    
    local variable_name
    variable_name="$(_resource_ids_var_name "$resource_type")"
    
    # 동일한 key-value 라인이 이미 있으면 중복 추가하지 않음
    local line="export $variable_name=\"$resource_name\""
    if [[ -f "$ids_file" ]] && grep -Fxq "$line" "$ids_file"; then
        return 0
    fi
    echo "$line" >> "$ids_file"
}

# 리소스 ID 파일 초기화 ($1=시나리오 번호, 생략 시 VIOLA_IDS_SCENARIO)
init_resource_ids() {
    local scen="${1:-${VIOLA_IDS_SCENARIO:-}}"
    local ids_file ids_dir
    [[ -n "$scen" ]] && viola_ids_use_scenario "$scen"
    ids_file="$(viola_ids_file)"
    ids_dir="$(viola_ids_dir)"

    mkdir -p "$ids_dir"

    if [[ -f "$ids_file" ]]; then
        mv "$ids_file" "${ids_file}.backup.$(date +%y%m%d%H%M%S)"
    fi

    cat > "$ids_file" << EOF
# =============================================================================
# 생성된 리소스 ID 목록 ($(basename "$ids_file"))
# 생성 시간: $(date '+%Y-%m-%d %H:%M:%S')
# =============================================================================

EOF

    echo ""
    echo "📁 리소스 ID 파일 초기화: $ids_file"
}

# StatefulSet 등으로 생성된 PVC 이름들을 ids.env에 추가 (시나리오2)
add_pvc_names_to_ids() {
    local pvc_names="$1"
    local resource_prefix="$2"

    if [[ -n "$pvc_names" ]]; then
        local ids_file
        ids_file="$(viola_ids_file)"
        mkdir -p "$(viola_ids_dir)"

        IFS=',' read -ra pvc_array <<< "$pvc_names"

        local pvc_count=${#pvc_array[@]}
        if ! grep -q "^export PVC_COUNT=" "$ids_file"; then
            echo "export PVC_COUNT=\"${pvc_count}\"" >> "$ids_file"
        else
            echo "    ⚠️  PVC_COUNT는 이미 존재합니다" >&2
        fi

        for i in "${!pvc_array[@]}"; do
            local pvc_name="${pvc_array[$i]}"
            local pvc_var_name="PVC$((i+1))_NAME"

            if ! grep -q "^export ${pvc_var_name}=" "$ids_file"; then
                echo "export ${pvc_var_name}=\"${pvc_name}\"" >> "$ids_file"
            else
                echo "    ⚠️  $pvc_var_name는 이미 존재합니다" >&2
            fi
        done
    fi
}

# 시나리오 ID 파일 로드 ($1=시나리오 번호, 생략 시 VIOLA_IDS_SCENARIO → ids.env 폴백)
load_resource_ids() {
    local scen="${1:-${VIOLA_IDS_SCENARIO:-}}"
    local ids_file
    [[ -n "$scen" ]] && viola_ids_use_scenario "$scen"
    if ! ids_file="$(viola_ids_resolve_existing "$scen")"; then
        echo -e "${RED}❌ 리소스 ID 파일을 찾을 수 없습니다: $(viola_ids_file)${NC}"
        echo -e "${YELLOW}💡 먼저 해당 시나리오 리소스를 생성해주세요.${NC}"
        return 1
    fi

    echo ""
    echo -e "${GREEN}📁 리소스 ID 파일 로드: $ids_file${NC}"
    # shellcheck disable=SC1090
    source "$ids_file"
    return 0
}
