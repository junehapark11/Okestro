#!/bin/bash
# Ceph SDS+ Automation Script
# 현재 파일이 위치한 디렉터리 기준으로 경로 고정 (source 시점에 절대 경로로 저장)
# export하여 하위 프로세스에서도 사용 가능하도록 함
export CEPH_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 공통 함수 로드
source "$CEPH_SCRIPT_DIR/../common/common_ui.sh"

# =============================================================================
# 토큰 갱신 데몬 관리 함수
# =============================================================================

# 토큰 갱신 데몬 시작
start_ceph_token_daemon() {
    # 이미 실행 중인 갱신 프로세스가 있으면 중복 실행 방지
    if [[ -n "$TOKEN_REFRESH_PID" ]] && kill -0 "$TOKEN_REFRESH_PID" 2>/dev/null; then
        echo "   - 토큰 자동 갱신이 이미 실행 중입니다 (PID: $TOKEN_REFRESH_PID)"
        return 0
    fi
        
    # 최초 토큰 발급
    echo "🔑 토큰 최초 발급..."
    bash "$CEPH_SCRIPT_DIR/ceph_token_refresh.sh" issue
    
    if [[ $? -eq 0 ]]; then
        # common/env.sh 다시 로드 (새로 발급된 토큰 적용)
        source "$CEPH_SCRIPT_DIR/../common/env.sh"
        
        # 백그라운드로 토큰 갱신 데몬 실행
        nohup bash "$CEPH_SCRIPT_DIR/ceph_token_refresh.sh" daemon >/dev/null 2>&1 &
        export TOKEN_REFRESH_PID=$!
        
        # PID 파일에 저장 (재시작 시 참조)
        mkdir -p "$CEPH_SCRIPT_DIR/../logs"
        echo "$TOKEN_REFRESH_PID" > "$CEPH_SCRIPT_DIR/../logs/token_daemon_ceph.pid"
        
        echo "✅ 토큰 자동 갱신 시작 (PID: $TOKEN_REFRESH_PID)"
        echo "   - 갱신 주기: 480초 (8분)"
    else
        echo "❌ 토큰 발급 실패. 토큰 데몬을 사용할 수 없습니다."
        return 1
    fi
}

# 토큰 갱신 데몬 중지
stop_ceph_token_daemon() {
    # PID 파일에서 PID 읽기 (환경변수가 없을 경우 대비)
    if [[ -z "$TOKEN_REFRESH_PID" ]] && [[ -f "$CEPH_SCRIPT_DIR/../logs/token_daemon_ceph.pid" ]]; then
        TOKEN_REFRESH_PID=$(cat "$CEPH_SCRIPT_DIR/../logs/token_daemon_ceph.pid" 2>/dev/null)
    fi
    
    if [[ -n "$TOKEN_REFRESH_PID" ]] && kill -0 "$TOKEN_REFRESH_PID" 2>/dev/null; then
        kill "$TOKEN_REFRESH_PID" 2>/dev/null
        echo "⏹️  토큰 자동 갱신 중지 (PID: $TOKEN_REFRESH_PID)"
        unset TOKEN_REFRESH_PID
    fi
    
    # PID 파일 삭제 (프로세스 실행 여부와 관계없이)
    if [[ -f "$CEPH_SCRIPT_DIR/../logs/token_daemon_ceph.pid" ]]; then
        rm -f "$CEPH_SCRIPT_DIR/../logs/token_daemon_ceph.pid"
    fi
    
    # 토큰 로그 정리
    echo "🧹 [TOKEN] Cleaning up token logs..."
    if [[ -f "$CEPH_SCRIPT_DIR/../logs/token_refresh.log" ]]; then
        rm -f "$CEPH_SCRIPT_DIR/../logs/token_refresh.log"
        echo "✅ Token refresh log cleaned"
    fi
    if [[ -f "$CEPH_SCRIPT_DIR/../logs/token_daemon.log" ]]; then
        rm -f "$CEPH_SCRIPT_DIR/../logs/token_daemon.log"
        echo "✅ Token daemon log cleaned"
    fi
}

# =============================================================================
# Create 메뉴 (Cluster / Block / Object / File)
# =============================================================================
create_menu() {
  while true; do
    clear
    print_header "CEPH SDS+ - CREATE"

    cat <<EOF
======================================================================
CEPH SDS+ CREATE MENU >

 1) Management - 관리 / 서비스 / 데몬 관리 (NFS, MDS, RGW)
 2) Cluster    - 클러스터 / Pool 관리
 3) Block      - RBD 블록 스토리지 관리
 4) Object     - RGW 오브젝트 스토리지 관리
 5) File       - CephFS 파일 스토리지 관리
 A) Check Ports - 사용 중인 RGW 포트 조회 (테스트)
 6) Back
 0) Exit Test
======================================================================
EOF

    read -rp "Select> " choice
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
        exit 0
        ;;
      *)
        echo "❌ Invalid input."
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
    print_header "CEPH SDS+ - DELETE"

    cat <<EOF
======================================================================
CEPH SDS+ DELETE MENU >

 1) Management - 관리 / 서비스 / 데몬 관리 (NFS, MDS, RGW)
 2) Cluster    - 클러스터 / Pool 관리
 3) Block      - RBD 블록 스토리지 관리
 4) Object     - RGW 오브젝트 스토리지 관리
 5) File       - CephFS 파일 스토리지 관리
 6) Back
 0) Exit Test
======================================================================
EOF

    read -rp "Select> " choice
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
        exit 0
        ;;
      *)
        echo "❌ Invalid input."
        sleep 1
        ;;
    esac
  done
}

# =============================================================================
# ids.env 정리 함수
# =============================================================================
clear_ids_file() {
  local IDS_FILE="$CEPH_SCRIPT_DIR/ids.env"
  
  echo "🧹 ids.env 파일 정리"
  echo "======================================================================"
  
  if [[ -f "$IDS_FILE" ]]; then
    echo "현재 ids.env 내용:"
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
      
      echo "✅ ids.env 초기화 완료"
    else
      echo "❌ 취소되었습니다."
    fi
  else
    echo "⚠️ ids.env 파일이 없습니다."
  fi
  
  echo "======================================================================"
}

# =============================================================================
# ids.env 내용 보기
# =============================================================================
show_ids_file() {
  local IDS_FILE="$CEPH_SCRIPT_DIR/ids.env"
  
  echo "📋 ids.env 파일 내용"
  echo "======================================================================"
  
  if [[ -f "$IDS_FILE" ]]; then
    cat "$IDS_FILE"
  else
    echo "⚠️ ids.env 파일이 없습니다."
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
  
  # 환경 변수 로드 (토큰 발급 전이므로 COOKIE_HEADER 또는 기본 인증 사용)
  source "$SCRIPT_DIR/../common/env.sh"
  local domain="${CEPH_DOMAIN:-$DOMAIN}"
  
  # JQ_CMD 설정 (ceph_common.sh와 동일한 방식)
  local JQ_CMD
  if command -v jq >/dev/null 2>&1; then
    JQ_CMD="jq"
  elif [[ -f "$SCRIPT_DIR/../jq" ]]; then
    JQ_CMD="$SCRIPT_DIR/../jq"
    chmod +x "$JQ_CMD" 2>/dev/null
  else
    JQ_CMD="jq"
  fi
  
  # JWT에서 sessionId 추출 (ACCESS_TOKEN이 있는 경우)
  local session_id=""
  if [[ -n "$ACCESS_TOKEN" ]]; then
    local payload=$(echo "$ACCESS_TOKEN" | cut -d'.' -f2)
    local padded_payload
    case $((${#payload} % 4)) in
        2) padded_payload="${payload}==" ;;
        3) padded_payload="${payload}=" ;;
        *) padded_payload="$payload" ;;
    esac
    session_id=$(echo "$padded_payload" | { base64 -D 2>/dev/null || base64 -d 2>/dev/null; } | $JQ_CMD -r '.sessionId // empty' 2>/dev/null || echo "")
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
  elif [[ -n "$COOKIE_HEADER" ]]; then
    provider_list_resp=$(curl -ks -X GET "$domain/provider" \
      -H "Content-Type: application/json" \
      -H "Cookie: $COOKIE_HEADER" 2>&1)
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
    echo "   응답에 $data_count개의 Provider 항목이 있습니다."
    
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
  echo ""
  
  local selected_provider=""
  while true; do
    read -rp "Provider 선택 (1-$provider_count 또는 0): " provider_choice
    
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
      echo "❌ 잘못된 선택입니다. 1-$provider_count 또는 0을 입력하세요."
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
  
  print_header "RGW 포트 조회 (테스트)"
  
  echo ""
  echo "[INFO] 환경 변수 로딩 중..."
  source "$SCRIPT_DIR/../common/env.sh"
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
    source "$SCRIPT_DIR/../common/env.sh"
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
  local payload=$(echo "$ACCESS_TOKEN" | cut -d'.' -f2)
  local padded_payload
  case $((${#payload} % 4)) in
      2) padded_payload="${payload}==" ;;
      3) padded_payload="${payload}=" ;;
      *) padded_payload="$payload" ;;
  esac
  session_id=$(echo "$padded_payload" | { base64 -D 2>/dev/null || base64 -d 2>/dev/null; } | $JQ_CMD -r '.sessionId // empty' 2>/dev/null)
  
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
  # 전역 SCRIPT_DIR 설정 (local 사용하면 하위 모듈에서 참조 불가)
  SCRIPT_DIR="$CEPH_SCRIPT_DIR"
  
  # 환경변수 로딩 (Provider 선택 전 기본 환경 변수만)
  source "$SCRIPT_DIR/../common/env.sh"
  
  # Provider 선택 (무조건 선택 화면 표시)
  clear
  print_header "CEPH SDS+ - PROVIDER SELECTION"
  
  # 이전 Provider ID 초기화 (새로운 선택을 위해)
  unset SELECTED_PROVIDER_ID
  unset CEPH_PROVIDER_ID
  unset PROVIDER_ID
  
  if ! select_ceph_provider; then
    echo "❌ Provider 선택이 취소되었거나 유효하지 않습니다."
    echo ""
    echo "⚠️  유효한 Provider를 선택해주세요."
    # 실패 시 환경 변수 초기화 (이전 값이 사용되지 않도록)
    unset SELECTED_PROVIDER_ID
    unset CEPH_PROVIDER_ID
    unset PROVIDER_ID
    return 1
  fi
  
  echo ""
  echo "✅ Provider 설정 완료: $SELECTED_PROVIDER_ID"
  
  # common/env.sh에 Provider ID 저장 (ceph_token_refresh.sh의 update_env_file 방식 참고)
  local ENV_FILE="$SCRIPT_DIR/../common/env.sh"
  if [[ -f "$ENV_FILE" ]]; then
    # 백업 파일 생성
    cp "$ENV_FILE" "$ENV_FILE.backup" 2>/dev/null || true
    
    # CEPH_PROVIDER_ID 업데이트
    if grep -q '^export CEPH_PROVIDER_ID=' "$ENV_FILE"; then
      # sed를 사용한 안전한 업데이트 (macOS/Linux 호환)
      if [[ "$(uname -s)" == "Darwin" ]]; then
        if sed -i '' "s|^export CEPH_PROVIDER_ID=.*|export CEPH_PROVIDER_ID=\"$SELECTED_PROVIDER_ID\"|" "$ENV_FILE" 2>/dev/null; then
          echo "💾 Provider ID가 common/env.sh에 업데이트되었습니다."
        else
          echo "⚠️ common/env.sh 업데이트 실패, 백업에서 복구"
          mv "$ENV_FILE.backup" "$ENV_FILE" 2>/dev/null || true
        fi
      else
        if sed -i "s|^export CEPH_PROVIDER_ID=.*|export CEPH_PROVIDER_ID=\"$SELECTED_PROVIDER_ID\"|" "$ENV_FILE" 2>/dev/null; then
          echo "💾 Provider ID가 common/env.sh에 업데이트되었습니다."
        else
          echo "⚠️ common/env.sh 업데이트 실패, 백업에서 복구"
          mv "$ENV_FILE.backup" "$ENV_FILE" 2>/dev/null || true
        fi
      fi
    else
      # CEPH_PROVIDER_ID가 없으면 추가 (CEPH_DOMAIN 다음에)
      if grep -q '^export CEPH_DOMAIN=' "$ENV_FILE"; then
        # CEPH_DOMAIN 다음 줄에 추가
        local temp_file
        temp_file=$(mktemp 2>/dev/null || echo "/tmp/ceph_env_update_$$")
        local added=false
        while IFS= read -r line || [[ -n "$line" ]]; do
          echo "$line"
          if [[ "$line" =~ ^export[[:space:]]+CEPH_DOMAIN= ]] && [[ "$added" == false ]]; then
            echo "export CEPH_PROVIDER_ID=\"$SELECTED_PROVIDER_ID\""
            added=true
          fi
        done < "$ENV_FILE" > "$temp_file"
        mv "$temp_file" "$ENV_FILE" 2>/dev/null || true
        echo "💾 Provider ID가 common/env.sh에 추가되었습니다."
      else
        # CEPH_DOMAIN도 없으면 파일 끝에 추가
        echo "" >> "$ENV_FILE"
        echo "# ───────────────────────────────────────────────" >> "$ENV_FILE"
        echo "# Ceph SDS+ 전용 환경 변수" >> "$ENV_FILE"
        echo "# ───────────────────────────────────────────────" >> "$ENV_FILE"
        echo "export CEPH_PROVIDER_ID=\"$SELECTED_PROVIDER_ID\"" >> "$ENV_FILE"
        echo "💾 Provider ID가 common/env.sh에 추가되었습니다."
      fi
    fi
    
    # 백업 파일 삭제
    rm -f "$ENV_FILE.backup" 2>/dev/null || true
  fi
  
  # ids.env에도 Provider ID 저장
  local IDS_FILE="$SCRIPT_DIR/ids.env"
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
  fi
  
  # Provider ID를 ids.env에 저장
  {
    echo "#!/bin/bash"
    echo "# Ceph SDS+ 생성된 리소스 ID 저장 파일"
    echo "# Updated at $(date '+%Y-%m-%d %H:%M:%S')"
    echo ""
    echo "# ====== Provider & Cluster ======"
    echo "export SELECTED_PROVIDER_ID=\"$SELECTED_PROVIDER_ID\""
    echo "export CEPH_PROVIDER_ID=\"$SELECTED_PROVIDER_ID\""
    echo "export CEPH_CLUSTER_ID=\"${CEPH_CLUSTER_ID:-}\""
    echo ""
    echo "# ====== Cluster ======"
    echo "export CLUSTER_POOL_NAME=\"${CLUSTER_POOL_NAME:-}\""
    echo "export CLUSTER_EC_PROFILE_NAME=\"${CLUSTER_EC_PROFILE_NAME:-}\""
    echo "export CLUSTER_ERASURE_POOL_NAME=\"${CLUSTER_ERASURE_POOL_NAME:-}\""
    echo ""
    echo "# ====== Block ======"
    echo "export BLOCK_IMAGE_NAME=\"${BLOCK_IMAGE_NAME:-}\""
    echo "export BLOCK_IMAGE_POOL=\"${BLOCK_IMAGE_POOL:-}\""
    echo "export BLOCK_SNAPSHOT_NAME=\"${BLOCK_SNAPSHOT_NAME:-}\""
    echo ""
    echo "# ====== Object ======"
    echo "export OBJECT_USER_UID=\"${OBJECT_USER_UID:-}\""
    echo "export OBJECT_DAEMON_NAME=\"${OBJECT_DAEMON_NAME:-}\""
    echo "export OBJECT_ROLE_NAME=\"${OBJECT_ROLE_NAME:-}\""
    echo "export OBJECT_BUCKET_NAME=\"${OBJECT_BUCKET_NAME:-}\""
    echo "export OBJECT_BUCKET_ID=\"${OBJECT_BUCKET_ID:-}\""
    echo ""
    echo "# ====== File ======"
    echo "export FILE_FS_NAME=\"${FILE_FS_NAME:-}\""
    echo "export FILE_FS_ID=\"${FILE_FS_ID:-}\""
    echo "export FILE_VOLGROUP_NAME=\"${FILE_VOLGROUP_NAME:-}\""
    echo "export FILE_SUBVOL_NAME=\"${FILE_SUBVOL_NAME:-}\""
    echo "export FILE_SNAPSHOT_NAME=\"${FILE_SNAPSHOT_NAME:-}\""
  } > "$IDS_FILE"
  
  echo "💾 Provider ID가 ids.env에도 저장되었습니다."
  
  # 선택한 Provider ID를 전역 변수로 확실히 설정 (env.sh source 후에도 유지되도록)
  export CEPH_PROVIDER_ID="$SELECTED_PROVIDER_ID"
  export PROVIDER_ID="$SELECTED_PROVIDER_ID"
  
  # 환경변수 및 기능 모듈 로딩
  source "$SCRIPT_DIR/ceph_common.sh" 2>/dev/null || true
  
  # ceph_common.sh에서 env.sh를 source할 수 있으므로 다시 설정
  export CEPH_PROVIDER_ID="$SELECTED_PROVIDER_ID"
  export PROVIDER_ID="$SELECTED_PROVIDER_ID"
  source "$SCRIPT_DIR/ceph_cluster.sh" 2>/dev/null || true
  source "$SCRIPT_DIR/ceph_management.sh" 2>/dev/null || true
  source "$SCRIPT_DIR/ceph_block.sh" 2>/dev/null || true
  source "$SCRIPT_DIR/ceph_object.sh" 2>/dev/null || true
  source "$SCRIPT_DIR/ceph_file.sh" 2>/dev/null || true

  while true; do
    clear
    print_header "CEPH SDS+ AUTOMATION"

    cat <<EOF
======================================================================
CEPH SDS+ TEST MENU >

 1) Create    - 리소스 생성
 2) Delete    - 리소스 삭제
 3) Show IDs  - 저장된 리소스 ID 보기
 4) Clear IDs - 저장된 리소스 ID 초기화
 5) Back
 0) Exit Test
======================================================================
EOF

    read -rp "Select> " choice
    case "$choice" in
      1)
        create_menu
        ;;
      2)
        delete_menu
        ;;
      3)
        clear
        show_ids_file
        read -rp "Press Enter to continue..." _
        ;;
      4)
        clear
        clear_ids_file
        read -rp "Press Enter to continue..." _
        ;;
      5)
        return 1  # Back to MAIN MENU
        ;;
      0)
        echo "🔚 프로그램을 종료합니다."
        exit 0  # 프로그램 완전 종료
        ;;
      *)
        echo "❌ Invalid input."
        sleep 1
        ;;
    esac
  done
}

