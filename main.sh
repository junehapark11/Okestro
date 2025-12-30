#!/bin/bash

# Contrabass 3.0.4 Automation Script
# 현재 스크립트의 디렉토리로 이동
cd "$(dirname "${BASH_SOURCE[0]}")"

source ./common/common_ui.sh
source ./common/common_check.sh

# 토큰 로그 파일 삭제 함수 (간단 버전)
cleanup_token_logs() {
    local script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ -f "$script_dir/logs/token_refresh.log" ]]; then
        rm -f "$script_dir/logs/token_refresh.log"
    fi
    if [[ -f "$script_dir/logs/token_daemon.log" ]]; then
        rm -f "$script_dir/logs/token_daemon.log"
    fi
}

# 스크립트 종료 시 토큰 데몬 자동 중지
cleanup_on_exit() {
    echo ""
    echo "🛑 [TOKEN] Script exit detected, stopping token daemon..."
    
    # 현재 디렉토리 확인 후 적절한 경로로 이동
    local script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    cd "$script_dir"
    
    if [[ -f "$script_dir/common/env.sh" ]]; then
        source "$script_dir/common/env.sh"
        if [[ -n "$TOKEN_REFRESH_PID" ]] && kill -0 "$TOKEN_REFRESH_PID" 2>/dev/null; then
            kill "$TOKEN_REFRESH_PID" 2>/dev/null
            echo "✅ Token daemon stopped (PID: $TOKEN_REFRESH_PID)"
        fi
        rm -f token_daemon.pid
    fi
    
    cd "$script_dir"
    
    # 토큰 로그 정리
    echo "🧹 [TOKEN] Cleaning up token logs..."
    cleanup_token_logs
    echo "🛑 [TOKEN] Cleanup completed"
}

# 종료 시그널 처리 (중복 실행 방지)
trap 'cleanup_on_exit; exit 0' INT TERM
trap cleanup_on_exit EXIT


# JSON 파서 선택 함수
select_json_parser() {
  while true; do
    clear
    print_header "SELECT JSON PARSER"
    cat <<EOF
-----------------------------------------------------------------------------------
[ JSON PARSER SELECTION ]

 1) jq Version
     📋 필요사항: curl, jq (시스템 설치 또는 프로젝트 바이너리)
     🔧 설치: brew install jq (macOS) / apt install jq (Ubuntu)
     📦 또는 프로젝트 jq 바이너리 자동 사용
     $(check_curl_status)
     $(check_jq_status)
     
 0) Exit
-----------------------------------------------------------------------------------
EOF
    read -rp "Select> " parser
    case "$parser" in
      1)
        # jq 버전 - 의존성 확인
        if ! check_curl || ! check_jq; then
          echo "❌ 필요한 도구가 설치되지 않았습니다."
          echo "🔧 설치 방법:"
          echo "   macOS: brew install curl jq"
          echo "   Ubuntu/Debian: sudo apt install -y curl jq"
          echo "   CentOS/RHEL: sudo yum install -y curl jq"
          read -rp "Press Enter to continue..." _
          continue
        fi
        
        echo "✅ jq 선택됨"
        echo "📦 경로: jq"
        JSON_PARSER="jq"
        JQ_PATH="jq"
        return 0
        ;;
      0) return 100 ;;  # Exit
      *) echo "❌ Invalid input."; sleep 1 ;;
    esac
  done
}

# Contrabass 3.0.4 함수 불러오기
source ./contrabass_3.0.4/cb_main.sh

# BF 3.0.4.33 함수 불러오기
source ./BF_3.0.4.33/bf_main.sh

# Ceph SDS+ 함수 불러오기
if [[ -f "./ceph_sds_plus/ceph_main.sh" ]]; then
  source ./ceph_sds_plus/ceph_main.sh
fi

# ─────────────────────────────────────────────────────────────
# 메인 루프: 1) JSON 파서 → 2) Contrabass 메뉴
# ─────────────────────────────────────────────────────────────
while true; do
  select_json_parser
  [[ $? -eq 100 ]] && { echo "🔚 Exiting"; break; }

  while true; do
    clear
    print_header "CONTRABASS 3.0.4 AUTOMATION"

    cat <<EOF
----------------------------------------------------------------------
API AUTOMATION MENU >

 1) CONTRABASS 3.0.4 (자동 토큰 관리)
 2) BF 3.0.4 (기능 테스트)
 3) Ceph SDS+ (스토리지 테스트)
 0) Exit TEST
----------------------------------------------------------------------
EOF

    read -rp "Select> " main_choice
    case "$main_choice" in
      1)
        clear
        echo "🚀 [INFO] Running Contrabass 3.0.4 Test with Auto Token Management..."
        
        # 토큰 데몬 자동 시작
        echo "🔄 [TOKEN] Starting automatic token management..."
        source ./common/env.sh
        start_token_refresh_daemon
        # 토큰 발급 후 env.sh 다시 로드 (업데이트된 ACCESS_TOKEN 반영)
        source ./common/env.sh
        
        # Contrabass 3.0.4 실행
        cd contrabass_3.0.4
        # contrabass_main 호출 전 env.sh 다시 로드 (최신 토큰 반영)
        source ../common/env.sh
        while true; do
          contrabass_main
          rc=$?
          case "$rc" in
            0) continue ;;   # Back to Select Env
            1|2) break ;;    # Back to MAIN MENU
          esac
        done
        cd ..
        
        # 토큰 데몬 자동 중지
        echo "🛑 [TOKEN] Stopping token daemon..."
        cd ..
        source ./common/env.sh
        stop_token_refresh_daemon
        
        # 토큰 로그 정리
        echo "🧹 [TOKEN] Cleaning up token logs..."
        cleanup_token_logs
        ;;
      2)
        clear
        echo "🚀 [INFO] Running BF 3.0.4.33 Test with Auto Token Management..."
        
        # 토큰 데몬 자동 시작
        echo "🔄 [TOKEN] Starting automatic token management..."
        source ./common/env.sh
        start_token_refresh_daemon
        # 토큰 발급 후 env.sh 다시 로드 (업데이트된 ACCESS_TOKEN 반영)
        source ./common/env.sh
        
        # BF 3.0.4.33 실행
        cd BF_3.0.4.33
        # bf_main 호출 전 env.sh 다시 로드 (최신 토큰 반영)
        source ../common/env.sh
        while true; do
          bf_main
          rc=$?
          case "$rc" in
            0) break ;;    # Back to MAIN MENU
            *) break ;;
          esac
        done
        cd ..
        
        # 토큰 데몬 자동 중지
        echo "🛑 [TOKEN] Stopping token daemon..."
        cd ..
        source ./common/env.sh
        stop_token_refresh_daemon
        ;;
      3)
        clear
        echo "🚀 [INFO] Running Ceph SDS+ Test with Auto Token Management..."
        
        if [[ ! -f "./ceph_sds_plus/ceph_main.sh" ]]; then
          echo "❌ Ceph SDS+ 모듈이 없습니다."
          read -rp "Press Enter to continue..." _
          continue
        fi
        
        # 토큰 데몬 자동 시작
        echo "🔄 [TOKEN] Starting automatic token management..."
        source ./common/env.sh
        # Ceph 전용 토큰 데몬 시작 (CEPH_DOMAIN 사용)
        cd ceph_sds_plus
        start_token_refresh_daemon
        # 토큰 발급 후 env.sh 다시 로드 (업데이트된 ACCESS_TOKEN 반영)
        source ../common/env.sh
        cd ..
        
        # Ceph SDS+ 실행
        cd ceph_sds_plus
        # ceph_main 호출 전 env.sh 다시 로드 (최신 토큰 반영)
        source ../common/env.sh
        while true; do
          ceph_main
          rc=$?
          case "$rc" in
            0) continue ;;   # Back to Select Env
            1|2) break ;;    # Back to MAIN MENU
          esac
        done
        cd ..
        
        # 토큰 데몬 자동 중지
        echo "🛑 [TOKEN] Stopping token daemon..."
        cd ceph_sds_plus
        source ../common/env.sh
        stop_token_refresh_daemon
        cd ..
        
        # 토큰 로그 정리
        echo "🧹 [TOKEN] Cleaning up token logs..."
        cleanup_token_logs
        ;;
      0)
        echo "🔚 Exiting Test"
        # 종료 전 로그 파일 정리
        cleanup_on_exit
        break 2
        ;;
      *)
        echo "❌ Invalid input."
        sleep 1
        ;;
    esac
  done
done
