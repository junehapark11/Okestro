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

 1) Cluster    - 클러스터 / Pool 관리
 2) Block      - RBD 블록 스토리지 관리
 3) Object     - RGW 오브젝트 스토리지 관리
 4) File       - CephFS 파일 스토리지 관리
 5) Management - 관리 / 서비스 / 데몬 관리
 6) Back
 0) Exit Test
======================================================================
EOF

    read -rp "Select> " choice
    case "$choice" in
      1)
        clear
        create_cluster_resources
        read -rp "Press Enter to continue..." _
        ;;
      2)
        clear
        create_block_resources
        read -rp "Press Enter to continue..." _
        ;;
      3)
        clear
        create_object_resources
        read -rp "Press Enter to continue..." _
        ;;
      4)
        clear
        create_file_resources
        read -rp "Press Enter to continue..." _
        ;;
      5)
        clear
        create_management_resources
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

 1) Cluster    - 클러스터 / Pool 관리
 2) Block      - RBD 블록 스토리지 관리
 3) Object     - RGW 오브젝트 스토리지 관리
 4) File       - CephFS 파일 스토리지 관리
 5) Management - 관리 / 서비스 / 데몬 관리
 6) Back
 0) Exit Test
======================================================================
EOF

    read -rp "Select> " choice
    case "$choice" in
      1)
        clear
        delete_cluster_resources
        read -rp "Press Enter to continue..." _
        ;;
      2)
        clear
        delete_block_resources
        read -rp "Press Enter to continue..." _
        ;;
      3)
        clear
        delete_object_resources
        read -rp "Press Enter to continue..." _
        ;;
      4)
        clear
        delete_file_resources
        read -rp "Press Enter to continue..." _
        ;;
      5)
        clear
        delete_management_resources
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
# Ceph SDS+ 메인 메뉴
# =============================================================================
ceph_main() {
  # 전역 SCRIPT_DIR 설정 (local 사용하면 하위 모듈에서 참조 불가)
  SCRIPT_DIR="$CEPH_SCRIPT_DIR"
  
  # 환경변수 및 기능 모듈 로딩
  source "$SCRIPT_DIR/../common/env.sh"
  source "$SCRIPT_DIR/ceph_common.sh" 2>/dev/null || true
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

