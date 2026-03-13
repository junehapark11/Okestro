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

# 리소스 ID 저장 함수
save_resource_id() {
    local resource_type="$1"
    local resource_name="$2"
    local ids_file="$PROJECT_ROOT/config/ids/ids.env"
    
    # 이미 _NAME이 포함되어 있으면 그대로 사용, 아니면 _NAME 추가
    local variable_name
    if [[ "$resource_type" == *"_NAME" ]]; then
        variable_name="$resource_type"
    else
        variable_name="$(echo "$resource_type" | tr '[:lower:]' '[:upper:]')_NAME"
    fi
    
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