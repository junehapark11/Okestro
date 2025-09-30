#!/bin/bash

# Contrabass 3.0.4 Automation Script
# 현재 스크립트의 디렉토리로 이동
cd "$(dirname "${BASH_SOURCE[0]}")"

source ./common/common_ui.sh
source ./common/common_check.sh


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
     
 0) Exit
-----------------------------------------------------------------------------------
EOF
    read -rp "Select> " parser
    case "$parser" in
      1)
        # jq 버전 - curl 설치 확인
        if ! check_curl; then
          echo "❌ curl이 설치되지 않았습니다."
          echo "🔧 설치 방법:"
          echo "   macOS: brew install curl"
          echo "   Ubuntu/Debian: sudo apt install -y curl"
          echo "   CentOS/RHEL: sudo yum install -y curl"
          read -rp "Press Enter to continue..." _
          continue
        fi
        
        if ! check_jq; then
          echo "❌ 시스템에 jq가 설치되지 않았습니다."
          echo "🔧 설치 방법:"
          echo "   macOS: brew install jq"
          echo "   Ubuntu/Debian: sudo apt install -y jq"
          echo "   CentOS/RHEL: sudo yum install -y jq"
          read -rp "Press Enter to continue..." _
          continue
        fi
        
        echo "✅ jq 선택됨"
        echo "📦 경로: jq"
        echo ""
        read -rp "Press Enter to continue..." _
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
CONTRABASS 3.0.4 AUTOMATION MENU >

 1) CONTRABASS 3.0.4
 0) Exit TEST
----------------------------------------------------------------------
EOF

    read -rp "Select> " main_choice
    case "$main_choice" in
      1)
        cd contrabass_3.0.4
        while true; do
          contrabass_main
          rc=$?
          case "$rc" in
            0) continue ;;   # Back to Select Env
            1|2) break ;;    # Back to MAIN MENU
          esac
        done
        cd ..
        ;;
      0)
        echo "🔚 Exiting Test"
        break 2
        ;;
      *)
        echo "❌ Invalid input."
        sleep 1
        ;;
    esac
  done
done
