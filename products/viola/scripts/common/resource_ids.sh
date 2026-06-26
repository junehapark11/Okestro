#!/bin/bash
# =============================================================================
# K8s API 자동화 - 리소스 ID 관리 시스템
# =============================================================================

# PROJECT_ROOT: 이미 설정돼 있으면 유지, 없을 때만 계산
_RI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "${_RI_DIR}/../.." && pwd)}"
unset _RI_DIR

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

# ids.env 에서 특정 export 키 한 줄을 갱신 (동일 키 중복 방지)
rewrite_resource_id() {
    local resource_type="$1"
    local resource_name="$2"
    local ids_file="$PROJECT_ROOT/config/ids/ids.env"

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
    local ids_file="$PROJECT_ROOT/config/ids/ids.env"
    
    local variable_name
    variable_name="$(_resource_ids_var_name "$resource_type")"
    
    # 동일한 key-value 라인이 이미 있으면 중복 추가하지 않음
    local line="export $variable_name=\"$resource_name\""
    if [[ -f "$ids_file" ]] && grep -Fxq "$line" "$ids_file"; then
        return 0
    fi
    echo "$line" >> "$ids_file"
}

# 리소스 ID 파일 초기화
init_resource_ids() {
    local ids_file="$PROJECT_ROOT/config/ids/ids.env"
    
    # config/ids 디렉토리가 없으면 생성
    mkdir -p "$PROJECT_ROOT/config/ids"
    
    # 기존 파일 백업 (있다면)
    if [[ -f "$ids_file" ]]; then
        mv "$ids_file" "${ids_file}.backup.$(date +%y%m%d%H%M%S)"
    fi
    
    # 새 파일 생성
    cat > "$ids_file" << EOF
# =============================================================================
# 생성된 리소스 ID 목록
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
        local ids_file="$PROJECT_ROOT/config/ids/ids.env"
        mkdir -p "$PROJECT_ROOT/config/ids"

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

# ids.env 파일 로드 함수
load_resource_ids() {
    local ids_file="$PROJECT_ROOT/config/ids/ids.env"
    
    if [[ ! -f "$ids_file" ]]; then
        echo -e "${RED}❌ ids.env 파일을 찾을 수 없습니다: $ids_file${NC}"
        echo -e "${YELLOW}💡 먼저 리소스를 생성해주세요.${NC}"
        return 1
    fi
    
    echo ""
    echo -e "${GREEN}📁 리소스 ID 파일 로드: $ids_file${NC}"
    source "$ids_file"
    return 0
}
