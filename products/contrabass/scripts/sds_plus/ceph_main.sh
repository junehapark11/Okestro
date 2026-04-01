#!/bin/bash
# Ceph SDS+ Automation Script
# 현재 파일이 위치한 디렉터리 기준으로 경로 고정 (source 시점에 절대 경로로 저장)
# export하여 하위 프로세스에서도 사용 가능하도록 함
export CEPH_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# 프로젝트 루트 (scripts/sds_plus 하위이므로 두 단계 상위)
CEPH_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$CEPH_SCRIPT_DIR")")}"
# automation-unified/logs (products/contrabass → ../../logs)
LOG_ROOT="${LOG_ROOT:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/logs}"

export TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-$CEPH_ROOT/config/env.sh}"
export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$LOG_ROOT/token_daemon_ceph.pid}"
export TOKEN_CLI="${TOKEN_CLI:-${LIB_ROOT:-$(cd "$CEPH_ROOT/../../lib" 2>/dev/null && pwd)}/token_cli.sh}"

# 토큰 갱신 데몬: lib/token.sh 의 start_token_daemon / stop_token_daemon (cb_main 과 동일 패턴)
start_ceph_token_daemon() {
  export TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-$CEPH_ROOT/config/env.sh}"
  export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
  export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$LOG_ROOT/token_daemon_ceph.pid}"
  export TOKEN_CLI="${TOKEN_CLI:-${LIB_ROOT:-$(cd "$CEPH_ROOT/../../lib" 2>/dev/null && pwd)}/token_cli.sh}"
  start_token_daemon
}

stop_ceph_token_daemon() {
  if [[ -z "${TOKEN_REFRESH_PID:-}" ]] && [[ -f "$LOG_ROOT/token_daemon_ceph.pid" ]]; then
    TOKEN_REFRESH_PID=$(cat "$LOG_ROOT/token_daemon_ceph.pid" 2>/dev/null)
  fi
  stop_token_daemon "$LOG_ROOT" "token_cli.sh daemon"
}

# 공통 UI (상위 lib/ui.sh — 공통화된 모듈)
# CEPH_ROOT = products/contrabass, repo root lib = CEPH_ROOT/../../lib
if [[ -f "$CEPH_ROOT/../../lib/ui.sh" ]]; then
  source "$CEPH_ROOT/../../lib/ui.sh"
  export SCRIPT_VERSION="${SCRIPT_VERSION:-3.1}"
  export AUTHOR_TEAM="${AUTHOR_TEAM:-BQA Team}"
fi

_CEPH_LOGGER_LIB="${LIB_ROOT:-$(cd "$CEPH_ROOT/../../lib" 2>/dev/null && pwd)}"
if [[ -f "$_CEPH_LOGGER_LIB/logger.sh" ]]; then
  # shellcheck source=/dev/null
  source "$_CEPH_LOGGER_LIB/logger.sh"
fi
unset _CEPH_LOGGER_LIB

# 📌 Ceph 메뉴용 환경 한 블록 (Contrabass _cb_print_current_env_contrabass 와 동일 역할)
_ceph_print_current_env() {
  echo ""
  echo "📌 현재 환경"
  printf '  • %-16s : ' "CEPH_DOMAIN"
  echo -e "${PURPLE}${CEPH_DOMAIN:-}${NC}"
  printf '  • %-16s : ' "CEPH_PROVIDER_ID"
  echo -e "${PURPLE}${CEPH_PROVIDER_ID:-${PROVIDER_ID:-}}${NC}"
  echo ""
}

# =============================================================================
# Create 메뉴 (Cluster / Block / Object / File)
# =============================================================================
create_menu() {
  while true; do
    clear
    export UI_SUB_HEADER="CEPH SDS+ — CREATE"
    print_header
    unset UI_SUB_HEADER
    echo -e "📍 제품: Ceph SDS+ ｜ 리소스 생성"
    _ceph_print_current_env
    echo -e " ${CYAN}[1]${NC} Management — 관리 / 서비스 / 데몬 (NFS, MDS)"
    echo -e " ${CYAN}[2]${NC} Cluster — 클러스터 / Pool"
    echo -e " ${CYAN}[3]${NC} Block — RBD 블록 스토리지"
    echo -e " ${CYAN}[4]${NC} Object — RGW 오브젝트 스토리지"
    echo -e " ${CYAN}[5]${NC} File — CephFS 파일 스토리지"
    echo -e " ${CYAN}[A]${NC} Check Ports — RGW 포트 조회 (테스트)"
    echo ""
    echo -e " ${CYAN}[6]${NC} Back"
    echo -e " ${CYAN}[0]${NC} Exit Test"
    echo ""

    read -rp "Select > " choice
    case "$choice" in
      1)
        clear
        create_management_resources
        read -rp "Press Enter to continue..." _
        ;;
      2)
        clear
        create_cluster_resources
        read -rp "Press Enter to continue..." _
        ;;
      3)
        clear
        create_block_resources
        read -rp "Press Enter to continue..." _
        ;;
      4)
        clear
        create_object_resources
        read -rp "Press Enter to continue..." _
        ;;
      5)
        clear
        create_file_resources
        read -rp "Press Enter to continue..." _
        ;;
      A|a)
        clear
        check_rgw_ports
        read -rp "Press Enter to continue..." _
        ;;
      6)
        return 0
        ;;
      0)
        export SUPPRESS_CLEANUP_MESSAGE=1
        exit 0
        ;;
      *)
        echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
        sleep 1
        ;;
    esac
  done
}

# =============================================================================
# Delete 메뉴 (Cluster / Block / Object / File)
# =============================================================================
delete_menu() {
  while true; do
    clear
    export UI_SUB_HEADER="CEPH SDS+ — DELETE"
    print_header
    unset UI_SUB_HEADER
    echo -e "📍 제품: Ceph SDS+ ｜ 리소스 삭제"
    _ceph_print_current_env
    echo -e " ${CYAN}[1]${NC} Management — 관리 / 서비스 / 데몬 (NFS, MDS)"
    echo -e " ${CYAN}[2]${NC} Cluster — 클러스터 / Pool"
    echo -e " ${CYAN}[3]${NC} Block — RBD 블록 스토리지"
    echo -e " ${CYAN}[4]${NC} Object — RGW 오브젝트 스토리지"
    echo -e " ${CYAN}[5]${NC} File — CephFS 파일 스토리지"
    echo ""
    echo -e " ${CYAN}[6]${NC} Back"
    echo -e " ${CYAN}[0]${NC} Exit Test"
    echo ""

    read -rp "Select > " choice
    case "$choice" in
      1)
        clear
        delete_management_resources
        read -rp "Press Enter to continue..." _
        ;;
      2)
        clear
        delete_cluster_resources
        read -rp "Press Enter to continue..." _
        ;;
      3)
        clear
        delete_block_resources
        read -rp "Press Enter to continue..." _
        ;;
      4)
        clear
        delete_object_resources
        read -rp "Press Enter to continue..." _
        ;;
      5)
        clear
        delete_file_resources
        read -rp "Press Enter to continue..." _
        ;;
      6)
        return 0
        ;;
      0)
        export SUPPRESS_CLEANUP_MESSAGE=1
        exit 0
        ;;
      *)
        echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
        sleep 1
        ;;
    esac
  done
}

# =============================================================================
# ids.env 정리 함수
# =============================================================================
clear_ids_file() {
  local IDS_FILE="$CEPH_ROOT/config/ids/ids.ceph.env"
  
  echo "🧹 ids.ceph.env 파일 정리"
  echo "======================================================================"
  
  if [[ -f "$IDS_FILE" ]]; then
    echo "현재 ids.ceph.env 내용:"
    echo "----------------------------------------------------------------------"
    cat "$IDS_FILE"
    echo "----------------------------------------------------------------------"
    echo ""
    read -rp "정말 초기화하시겠습니까? (y/N): " confirm
    
    if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
      {
        echo "#!/bin/bash"
        echo "# Ceph SDS+ 생성된 리소스 ID 저장 파일"
        echo "# Cleared at $(date '+%Y-%m-%d %H:%M:%S')"
        echo ""
        echo "# ====== Provider & Cluster ======"
        echo "export SELECTED_PROVIDER_ID=\"\""
        echo "export CEPH_PROVIDER_ID=\"\""
        echo "export CEPH_CLUSTER_ID=\"\""
        echo ""
        echo "# ====== Cluster ======"
        echo "export CLUSTER_POOL_NAME=\"\""
        echo ""
        echo "# ====== Block ======"
        echo "export BLOCK_IMAGE_NAME=\"\""
        echo ""
        echo "# ====== Object ======"
        echo "export OBJECT_BUCKET_NAME=\"\""
        echo ""
        echo "# ====== File ======"
        echo "export FILE_FS_NAME=\"\""
      } > "$IDS_FILE"
      
      echo "✅ ids.ceph.env 초기화 완료"
    else
      echo "❌ 취소되었습니다."
    fi
  else
    echo "⚠️ ids.ceph.env 파일이 없습니다."
  fi
  
  echo "======================================================================"
}

# =============================================================================
# ids.ceph.env 내용 보기
# =============================================================================
show_ids_file() {
  local IDS_FILE="$CEPH_ROOT/config/ids/ids.ceph.env"
  
  echo "📋 ids.ceph.env 파일 내용"
  echo "======================================================================"
  
  if [[ -f "$IDS_FILE" ]]; then
    cat "$IDS_FILE"
  else
    echo "⚠️ ids.ceph.env 파일이 없습니다."
  fi
  
  echo "======================================================================"
}

# =============================================================================
# Provider 선택 함수
# =============================================================================
select_ceph_provider() {
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  
  echo ""
  echo "[INFO] Ceph Provider 목록 조회 중..."
  
  source "$CEPH_ROOT/config/env.sh"
  local domain="${CEPH_DOMAIN:-$DOMAIN}"
  
  local JQ_CMD
  if command -v jq >/dev/null 2>&1; then
    JQ_CMD="jq"
  elif [[ -f "$CEPH_ROOT/jq" ]]; then
    JQ_CMD="$CEPH_ROOT/jq"
    chmod +x "$JQ_CMD" 2>/dev/null
  else
    JQ_CMD="jq"
  fi
  _CEPH_LIB="${LIB_ROOT:-$(cd "$CEPH_ROOT/../../lib" 2>/dev/null && pwd)}"
  if ! declare -f get_jwt_claim &>/dev/null; then
    if [[ -f "$_CEPH_LIB/token_cli.sh" && -f "$_CEPH_LIB/token.sh" ]]; then
      unset LIB_TOKEN_LOADED
      source "$_CEPH_LIB/token.sh"
    elif [[ -f "$_CEPH_LIB/token.sh" ]]; then
      unset LIB_TOKEN_LOADED
      source "$_CEPH_LIB/token.sh"
    fi
  fi
  if [[ -f "$_CEPH_LIB/token_cli.sh" ]]; then
    export TOKEN_ENV_FILE="$CEPH_ROOT/config/env.sh"
    export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
    export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$LOG_ROOT/token_daemon_ceph.pid}"
    bash "$_CEPH_LIB/token_cli.sh" ensure_valid_token 2>/dev/null || true
    source "$CEPH_ROOT/config/env.sh"
  fi

  # JWT에서 sessionId 추출 (ACCESS_TOKEN이 있는 경우)
  local session_id=""
  if [[ -n "$ACCESS_TOKEN" ]]; then
    session_id=$(get_jwt_claim "$ACCESS_TOKEN" sessionId)
  fi
  
  # Provider 목록 API 호출
  echo "   API: GET $domain/provider"
  local provider_list_resp
  if [[ -n "$ACCESS_TOKEN" ]]; then
    provider_list_resp=$(curl -ks -X GET "$domain/provider" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      $(if [[ -n "$session_id" ]]; then echo "-H \"X-Session-Id: $session_id\""; fi) \
      $(if [[ -n "$USER_ID" ]]; then echo "-H \"X-User-Id: $USER_ID\""; fi) 2>&1)
  elif [[ -n "$AUTH_COOKIE" ]]; then
    provider_list_resp=$(curl -ks -X GET "$domain/provider" \
      -H "Content-Type: application/json" \
      -H "Cookie: $AUTH_COOKIE" 2>&1)
  else
    echo "❌ 인증 정보가 없습니다."
    return 1
  fi
  
  # HTTP 에러 체크
  if echo "$provider_list_resp" | grep -q "curl:"; then
    echo "❌ API 호출 실패"
    echo "   에러: $provider_list_resp"
    return 1
  fi
  
  # 응답에서 provider 목록 추출
  local -a provider_ids=()
  local -a provider_names=()
  local provider_count
  
  # .data 배열이 있는지 확인
  if echo "$provider_list_resp" | $JQ_CMD -e '.data' >/dev/null 2>&1; then
    local data_count=$(echo "$provider_list_resp" | $JQ_CMD '.data | length' 2>/dev/null)
    echo "   응답: Provider 항목 수 $data_count"
    
    # 각 항목에서 providerId와 clusterName 추출 (삭제되지 않은 것만)
    for ((i=0; i<data_count; i++)); do
      local provider_id=$(echo "$provider_list_resp" | $JQ_CMD -r ".data[$i].providerId // .data[$i].uuid // empty" 2>/dev/null)
      local cluster_name=$(echo "$provider_list_resp" | $JQ_CMD -r ".data[$i].clusterName // .data[$i].name // empty" 2>/dev/null)
      local deleted_at=$(echo "$provider_list_resp" | $JQ_CMD -r ".data[$i].deletedAt // null" 2>/dev/null)
      
      # 삭제되지 않은 Provider만 추가 (deletedAt이 null이어야 함)
      if [[ -n "$provider_id" && "$provider_id" != "null" && "$provider_id" != "" ]]; then
        if [[ "$deleted_at" == "null" || -z "$deleted_at" ]]; then
          provider_ids+=("$provider_id")
          if [[ -z "$cluster_name" || "$cluster_name" == "null" ]]; then
            cluster_name="$provider_id"
          fi
          provider_names+=("$cluster_name")
        else
          echo "   [SKIP] 삭제된 Provider 제외: $cluster_name (deletedAt: $deleted_at)"
        fi
      fi
    done
  fi
  
  provider_count=${#provider_ids[@]}
  
  if [[ $provider_count -eq 0 ]]; then
    echo "[WARN] 조회된 Provider가 없습니다."
    echo ""
    echo "   전체 응답 내용:"
    echo "$provider_list_resp" | $JQ_CMD '.' 2>/dev/null || echo "$provider_list_resp"
    echo ""
    return 1
  fi
  
  # 사용자에게 Provider 선택 메뉴 표시
  echo ""
  echo "┌────────────────────────────────────────────────────────────┐"
  echo "│ 사용 가능한 Ceph Provider 목록                            │"
  echo "└────────────────────────────────────────────────────────────┘"
  echo ""
  
  local i=1
  for ((i=0; i<provider_count; i++)); do
    printf " %2d) %s\n" "$((i+1))" "${provider_names[$i]}"
  done
  echo ""
  printf "  0) 수동 입력\n"
  printf "  b) 이전항목으로 돌아가기\n"
  echo ""
  
  local selected_provider=""
  while true; do
    read -rp "Provider 선택 (1-$provider_count / 0=수동입력 / b=이전메뉴): " provider_choice
    
    if [[ "$provider_choice" == "b" || "$provider_choice" == "B" ]]; then
      return 2
    fi
    if [[ "$provider_choice" == "0" ]]; then
      read -rp "Provider ID를 직접 입력하세요: " manual_provider
      if [[ -n "$manual_provider" ]]; then
        selected_provider="$manual_provider"
        break
      else
        echo "❌ 입력이 비어있습니다."
        continue
      fi
    elif [[ "$provider_choice" =~ ^[0-9]+$ ]] && [[ "$provider_choice" -ge 1 && "$provider_choice" -le $provider_count ]]; then
      local selected_index=$((provider_choice-1))
      selected_provider="${provider_ids[$selected_index]}"
      local selected_name="${provider_names[$selected_index]}"
      break
    else
      echo "❌ 잘못된 입력입니다. 1-$provider_count, 0, b 중 하나를 입력하세요."
    fi
  done
  
  if [[ -n "$selected_provider" ]]; then
    # 전역 변수에 저장
    echo "[OK] 선택된 Provider: ${selected_name:-$selected_provider}"
    export SELECTED_PROVIDER_ID="$selected_provider"
    export CEPH_PROVIDER_ID="$selected_provider"
    export PROVIDER_ID="$selected_provider"
    echo "$selected_provider"
    return 0
  else
    return 1
  fi
}

# =============================================================================
# 사용 중인 RGW 포트 조회 함수 (테스트용)
# =============================================================================
check_rgw_ports() {
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  
  export UI_SUB_HEADER="CEPH SDS+ — RGW 포트 조회 (테스트)"
  print_header
  unset UI_SUB_HEADER
  
  echo ""
  echo "[INFO] 환경 변수 로딩 중..."
  source "$CEPH_ROOT/config/env.sh"
  export DOMAIN="$CEPH_DOMAIN"
  
  # 공통 함수 로드 (JQ_CMD 사용을 위해)
  if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
    source "$SCRIPT_DIR/ceph_common.sh" 2>/dev/null || true
  fi
  
  # 선택한 Provider ID가 있으면 우선 사용
  if [[ -n "${SELECTED_PROVIDER_ID:-}" ]]; then
    export CEPH_PROVIDER_ID="$SELECTED_PROVIDER_ID"
    export PROVIDER_ID="$SELECTED_PROVIDER_ID"
  else
    export PROVIDER_ID="${CEPH_PROVIDER_ID:-}"
  fi
  
  if [[ -z "$PROVIDER_ID" ]]; then
    echo "❌ Provider ID가 설정되지 않았습니다."
    return 1
  fi
  
  echo "→ Provider ID: $PROVIDER_ID"
  echo ""
  
  # 토큰 발급
  echo "[INFO] 토큰 발급 중..."
  if bash "$SCRIPT_DIR/ceph_token_refresh.sh" issue; then
    echo "✅ 토큰 발급 성공"
    source "$CEPH_ROOT/config/env.sh"
    export DOMAIN="$CEPH_DOMAIN"
    if [[ -n "${SELECTED_PROVIDER_ID:-}" ]]; then
      export CEPH_PROVIDER_ID="$SELECTED_PROVIDER_ID"
      export PROVIDER_ID="$SELECTED_PROVIDER_ID"
    else
      export PROVIDER_ID="${CEPH_PROVIDER_ID:-}"
    fi
  else
    echo "❌ 토큰 발급 실패"
    return 1
  fi
  
  # JWT에서 sessionId 추출
  local session_id
  session_id=$(get_jwt_claim "$ACCESS_TOKEN" sessionId)

  echo ""
  echo "======================================================================"
  echo "1. RGW Gateway 목록 조회"
  echo "======================================================================"
  echo ""
  
  local gateway_list_resp
  gateway_list_resp=$(curl -ks -X GET "$DOMAIN/rgw/gateway/list?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "X-User-Id: $USER_ID" \
    -H "X-Session-Id: $session_id" \
    -H "Authorization: Bearer $ACCESS_TOKEN" 2>&1)
  
  if echo "$gateway_list_resp" | grep -q "curl:"; then
    echo "❌ API 호출 실패"
    echo "   에러: $gateway_list_resp"
  else
    echo "✅ API 호출 성공"
    echo ""
    echo "[응답 구조]"
    echo "$gateway_list_resp" | $JQ_CMD '.' 2>/dev/null || echo "$gateway_list_resp"
    echo ""
    
    if echo "$gateway_list_resp" | $JQ_CMD -e '.data' >/dev/null 2>&1; then
      local data_count=$(echo "$gateway_list_resp" | $JQ_CMD '.data | length' 2>/dev/null)
      echo "→ Gateway 개수: $data_count"
      echo ""
      
      if [[ $data_count -gt 0 ]]; then
        echo "[포트 정보 추출 시도]"
        for ((i=0; i<data_count; i++)); do
          echo ""
          echo "--- Gateway #$((i+1)) ---"
          local gateway_data=$(echo "$gateway_list_resp" | $JQ_CMD ".data[$i]" 2>/dev/null)
          echo "$gateway_data"
          echo ""
          
          # 모든 숫자 필드 찾기 (포트일 가능성)
          echo "[모든 숫자 필드 검색]"
          echo "$gateway_data" | $JQ_CMD -r 'to_entries[] | select(.value | type == "number") | "\(.key) = \(.value)"' 2>/dev/null
          echo ""
          
          # 여러 가능한 포트 필드명 시도 (더 많은 변형 추가)
          local port=$(echo "$gateway_list_resp" | $JQ_CMD -r ".data[$i].port // .data[$i].frontendPort // .data[$i].rgwPort // .data[$i].portNumber // .data[$i].servicePort // .data[$i].frontend_config.port // .data[$i].frontend.port // .data[$i].rgw_frontend_port // .data[$i].rgwPortNumber // empty" 2>/dev/null)
          
          # 포트를 찾지 못했으면 모든 필드를 검색
          if [[ -z "$port" || "$port" == "null" || "$port" == "" ]]; then
            echo "[모든 필드에서 포트 검색]"
            # 8000-9000 범위의 숫자 찾기
            local all_numbers=$(echo "$gateway_data" | $JQ_CMD -r '.. | numbers | select(. >= 8000 and . <= 9000)' 2>/dev/null)
            if [[ -n "$all_numbers" ]]; then
              echo "   🔍 8000-9000 범위의 숫자 발견:"
              echo "$all_numbers" | while read num; do
                echo "      → $num"
              done
              # 첫 번째 숫자를 포트로 추정
              port=$(echo "$all_numbers" | head -1)
            fi
          fi
          
          if [[ -n "$port" && "$port" != "null" && "$port" != "" ]]; then
            echo "   ✅ 포트 발견: $port"
          else
            echo "   ⚠️  포트 정보를 찾을 수 없습니다."
          fi
        done
      fi
    fi
  fi
  
  echo ""
  echo "======================================================================"
  echo "2. RGW 서비스 목록 조회"
  echo "======================================================================"
  echo ""
  
  local service_list_resp
  service_list_resp=$(curl -ks -X GET "$DOMAIN/cluster/service?provider=$PROVIDER_ID&serviceType=rgw" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "X-User-Id: $USER_ID" \
    -H "X-Session-Id: $session_id" \
    -H "Authorization: Bearer $ACCESS_TOKEN" 2>&1)
  
  if echo "$service_list_resp" | grep -q "curl:"; then
    echo "❌ API 호출 실패"
    echo "   에러: $service_list_resp"
  else
    echo "✅ API 호출 성공"
    echo ""
    echo "[응답 구조]"
    echo "$service_list_resp" | $JQ_CMD '.' 2>/dev/null || echo "$service_list_resp"
    echo ""
    
    if echo "$service_list_resp" | $JQ_CMD -e '.data' >/dev/null 2>&1; then
      local service_count=$(echo "$service_list_resp" | $JQ_CMD '.data | length' 2>/dev/null)
      echo "→ 서비스 개수: $service_count"
      echo ""
      
      if [[ $service_count -gt 0 ]]; then
        echo "[포트 정보 추출 시도]"
        for ((i=0; i<service_count; i++)); do
          echo ""
          echo "--- Service #$((i+1)) ---"
          local service_data=$(echo "$service_list_resp" | $JQ_CMD ".data[$i]" 2>/dev/null)
          echo "$service_data"
          echo ""
          
          # 모든 숫자 필드 찾기 (포트일 가능성)
          echo "[모든 숫자 필드 검색]"
          echo "$service_data" | $JQ_CMD -r 'to_entries[] | select(.value | type == "number") | "\(.key) = \(.value)"' 2>/dev/null
          echo ""
          
          # 여러 가능한 포트 필드명 시도 (더 많은 변형 추가)
          local port=$(echo "$service_list_resp" | $JQ_CMD -r ".data[$i].port // .data[$i].spec.port // .data[$i].serviceSpec.port // .data[$i].rgwPort // .data[$i].frontendPort // empty" 2>/dev/null)
          
          # 포트를 찾지 못했으면 모든 필드를 검색
          if [[ -z "$port" || "$port" == "null" || "$port" == "" ]]; then
            echo "[모든 필드에서 포트 검색]"
            # 8000-9000 범위의 숫자 찾기
            local all_numbers=$(echo "$service_data" | $JQ_CMD -r '.. | numbers | select(. >= 8000 and . <= 9000)' 2>/dev/null)
            if [[ -n "$all_numbers" ]]; then
              echo "   🔍 8000-9000 범위의 숫자 발견:"
              echo "$all_numbers" | while read num; do
                echo "      → $num"
              done
              # 첫 번째 숫자를 포트로 추정
              port=$(echo "$all_numbers" | head -1)
            fi
          fi
          
          if [[ -n "$port" && "$port" != "null" && "$port" != "" ]]; then
            echo "   ✅ 포트 발견: $port"
          else
            echo "   ⚠️  포트 정보를 찾을 수 없습니다."
          fi
        done
      fi
    fi
  fi
  
  echo ""
  echo "======================================================================"
  echo "포트 조회 완료"
  echo "======================================================================"
}

# =============================================================================
# Ceph SDS+ 메인 메뉴
# =============================================================================
ceph_main() {
  local _ceph_prev_ui_target="${UI_TARGET_PRODUCT:-CONTRABASS}"
  export UI_TARGET_PRODUCT="CEPH"
  trap 'export UI_TARGET_PRODUCT="$_ceph_prev_ui_target"; trap - RETURN' RETURN

  # 전역 SCRIPT_DIR 설정 (local 사용하면 하위 모듈에서 참조 불가)
  SCRIPT_DIR="$CEPH_SCRIPT_DIR"
  
  # 환경변수 로딩 (Provider 선택 전 기본 환경 변수만)
  source "$CEPH_ROOT/config/env.sh"
  
  # 환경설정에서 이미 CEPH_PROVIDER_ID가 설정된 경우 선택 화면 건너뛰기 (Contrabass와 동일한 흐름)
  if [[ -n "${CEPH_PROVIDER_ID:-}" ]]; then
    export SELECTED_PROVIDER_ID="$CEPH_PROVIDER_ID"
    export PROVIDER_ID="$CEPH_PROVIDER_ID"
    echo ""
    echo "✅ env.sh에 설정된 Provider 사용: $CEPH_PROVIDER_ID"
    echo ""
  else
    # Provider 미설정 시: 선택 화면 없이 에러만 표시 후 환경설정으로 복귀
    clear
    export UI_SUB_HEADER="CEPH SDS+ — PROVIDER 미설정"
    print_header
    unset UI_SUB_HEADER
    echo ""
    echo "❌ Provider가 설정되지 않았습니다."
    echo ""
    echo "   환경설정을 통해 공급자(Provider)를 선택해주세요."
    echo "   → 메인 메뉴에서 Ceph SDS+ 선택 후, 1) 환경변수 설정(새로 입력) → [1] 새로운 설정 적용"
    echo ""
    read -rp "Press Enter to continue..." _
    return 1
  fi
  # 선택한 Provider ID를 전역 변수로 확실히 설정
  export CEPH_PROVIDER_ID="${SELECTED_PROVIDER_ID:-$CEPH_PROVIDER_ID}"
  export PROVIDER_ID="${CEPH_PROVIDER_ID:-}"
  
  # 환경변수 및 기능 모듈 로딩
  source "$SCRIPT_DIR/ceph_common.sh" 2>/dev/null || true
  
  # ceph_common.sh에서 env.sh를 source할 수 있으므로 다시 설정
  export CEPH_PROVIDER_ID="${SELECTED_PROVIDER_ID:-$CEPH_PROVIDER_ID}"
  export PROVIDER_ID="${CEPH_PROVIDER_ID:-}"
  source "$SCRIPT_DIR/ceph_cluster.sh" 2>/dev/null || true
  source "$SCRIPT_DIR/ceph_management.sh" 2>/dev/null || true
  source "$SCRIPT_DIR/ceph_block.sh" 2>/dev/null || true
  source "$SCRIPT_DIR/ceph_object.sh" 2>/dev/null || true
  source "$SCRIPT_DIR/ceph_file.sh" 2>/dev/null || true

  while true; do
    clear
    print_header
    echo -e "📍 제품: Ceph SDS+ ｜ 메인 메뉴"
    _ceph_print_current_env
    echo -e " ${CYAN}[1]${NC} Create — 리소스 생성"
    echo -e " ${CYAN}[2]${NC} Delete — 리소스 삭제"
    echo -e " ${CYAN}[3]${NC} Show IDs — 저장된 리소스 ID 보기"
    echo -e " ${CYAN}[4]${NC} Clear IDs — 저장된 리소스 ID 초기화"
    echo ""
    echo -e " ${CYAN}[5]${NC} Back"
    echo -e " ${CYAN}[6]${NC} log 확인"
    echo -e " ${CYAN}[0]${NC} Exit Test"
    echo ""

    read -rp "Select > " choice
    echo ""
    case "$choice" in
      1)
        create_menu
        ;;
      2)
        delete_menu
        ;;
      3)
        clear
        print_header
        echo -e "📍 제품: Ceph SDS+ ｜ Show IDs"
        _ceph_print_current_env
        show_ids_file
        read -rp "Press Enter to continue..." _
        ;;
      4)
        clear
        print_header
        echo -e "📍 제품: Ceph SDS+ ｜ Clear IDs"
        _ceph_print_current_env
        clear_ids_file
        read -rp "Press Enter to continue..." _
        ;;
      5)
        return 1  # Back to MAIN MENU
        ;;
      6)
        LOG_VIEW_PRODUCT=ceph
        export LOG_VIEW_PRODUCT
        if declare -f show_logs >/dev/null 2>&1; then
          show_logs
        else
          echo "⚠️ 로그 메뉴를 불러올 수 없습니다 (lib/logger.sh)."
          sleep 2
        fi
        unset LOG_VIEW_PRODUCT
        ;;
      0)
        export SUPPRESS_CLEANUP_MESSAGE=1
        echo "🔚 프로그램을 종료합니다."
        exit 0  # 프로그램 완전 종료
        ;;
      *)
        echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
        sleep 1
        ;;
    esac
  done
}

