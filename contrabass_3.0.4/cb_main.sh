#!/bin/bash
# CONTRABASS 3.0.4 환경에 대한 메인 흐름 함수
# - env.sh 및 기능 모듈 로딩
# - 자원 생성/삭제 메뉴 제공
# - return 값으로 상위 흐름 제어 가능 (0: 재시작, 1: Main Menu로 복귀, 2: 종료)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"


contrabass_main() {
  # ────────────────────────────────────────────────
  # 환경변수 및 기능 모듈 로딩
  # - env.sh에서 DOMAIN, COOKIE 등 설정
  # - 각 기능별 리소스 모듈 로딩
  # ────────────────────────────────────────────────

  source "$SCRIPT_DIR/env.sh"
  source "$SCRIPT_DIR/cb_common.sh"
  
  
  # ids.env 파일 로드 (사전조건 변수들)
  if [[ -f "$SCRIPT_DIR/ids.env" ]]; then
    source "$SCRIPT_DIR/ids.env"
    echo "✅ ids.env 파일이 로드되었습니다."
  else
    echo "⚠️ ids.env 파일이 존재하지 않습니다."
  fi
  
  source "$SCRIPT_DIR/cb_1_create.sh"
  source "$SCRIPT_DIR/cb_create_preconditions.sh"
  source "$SCRIPT_DIR/cb_create_nova.sh"
  source "$SCRIPT_DIR/cb_create_nova2.sh"
  source "$SCRIPT_DIR/cb_create_cinder.sh"
  source "$SCRIPT_DIR/cb_create_keystone.sh"
  source "$SCRIPT_DIR/cb_create_swift.sh"
  source "$SCRIPT_DIR/cb_create_octavia.sh"
  source "$SCRIPT_DIR/cb_2_delete.sh"
  source "$SCRIPT_DIR/cb_3_delete_all.sh"
  source "$SCRIPT_DIR/cb_delete_preconditions.sh"
  source "$SCRIPT_DIR/cb_delete_nova.sh"
  source "$SCRIPT_DIR/cb_delete_nova2.sh"
  source "$SCRIPT_DIR/cb_delete_cinder.sh"
  source "$SCRIPT_DIR/cb_delete_octavia.sh"
  source "$SCRIPT_DIR/cb_delete_keystone.sh"
  source "$SCRIPT_DIR/cb_delete_swift.sh"

  # ────────────────────────────────────────────────
  # Step 3: Contrabass 작업 메뉴 루프
  # - 자원 생성/삭제 기능 선택
  # - 5: Select Env로 돌아가기 (return 0)
  # - 0: main.sh로 완전히 돌아가기 (return 2)
  # ────────────────────────────────────────────────
  while true; do
    cat <<EOF
----------------------------------------------------------------------
▶ MAIN MENU > CONTRABASS 3.0.4 TEST > Select Env > $ENVIRONMENT MODE

 1) Create Resources
 2) Delete Resources
 3) Clear ids.env
 4) Back
 0) Exit Test
----------------------------------------------------------------------
EOF

    read -rp "Select > " choice
    echo ""

    case "$choice" in
      1) 
        # 토큰 갱신 후 자원 생성
        echo "🔄 [TOKEN] Refreshing before Create Resources..."
        if bash "$SCRIPT_DIR/cb_token_refresh.sh"; then
          echo "✅ 토큰 갱신 성공"
        else
          echo "❌ 토큰 갱신 실패, 새로운 토큰 발급 시도..."
          if bash "$SCRIPT_DIR/cb_token_issue.sh"; then
            echo "✅ 새로운 토큰 발급 성공"
          else
            echo "❌ 토큰 발급도 실패, Create Resources를 건너뜀"
            continue
          fi
        fi
        script_start_time=$(date +%s)
        create_resources "$script_start_time" 
        ;;
      2) 
        # 토큰 갱신 후 자원 삭제
        echo "🔄 [TOKEN] Refreshing before Delete Resources..."
        if bash "$SCRIPT_DIR/cb_token_refresh.sh"; then
          echo "✅ 토큰 갱신 성공"
        else
          echo "❌ 토큰 갱신 실패, 새로운 토큰 발급 시도..."
          if bash "$SCRIPT_DIR/cb_token_issue.sh"; then
            echo "✅ 새로운 토큰 발급 성공"
          else
            echo "❌ 토큰 발급도 실패, Delete Resources를 건너뜀"
            continue
          fi
        fi
        clear
        # Delete Resources 하위 메뉴
        while true; do
          cat <<EOF
----------------------------------------------------------------------
▶ MAIN MENU > CONTRABASS 3.0.4 TEST > Select Env > $ENVIRONMENT MODE > Delete Resources

 1) Delete All Resources
 2) Delete Preconditions Only
 3) Delete Nova Only
 4) Delete Nova2 Only
 5) Delete Cinder Only
 6) Delete Octavia Only
 7) Delete Keystone Only
 8) Delete Swift Only
 9) Back
 0) Exit Test
----------------------------------------------------------------------
EOF
          read -rp "Select Delete Option > " delete_choice
          echo ""
          
          case "$delete_choice" in
            1) 
              script_start_time=$(date +%s)
              delete_all_resources "$script_start_time" 
              ;;
            2) 
              script_start_time=$(date +%s)
              delete_preconditions_resources "$script_start_time" 
              ;;
            3) 
              script_start_time=$(date +%s)
              delete_nova_resources "$script_start_time" 
              ;;
            4) 
              script_start_time=$(date +%s)
              delete_nova2_resources "$script_start_time" 
              ;;
            5) 
              script_start_time=$(date +%s)
              delete_cinder_resources "$script_start_time" 
              ;;
            6) 
              script_start_time=$(date +%s)
              delete_octavia_resources "$script_start_time" 
              ;;
            7) 
              script_start_time=$(date +%s)
              delete_keystone_resources "$script_start_time" 
              ;;
            8) 
              script_start_time=$(date +%s)
              delete_swift_resources "$script_start_time" 
              ;;
            9) 
              break ;;  # 상위 메뉴로 돌아가기
            0) exit 0 ;;  # 스크립트 종료
            *) echo "❌ Invalid input." ;;
          esac
        done
        ;;
      3) clear_ids_env ;;
      4) return 0 ;;  # Select Env로 다시 진입
      0) exit 0 ;;  # 스크립트 종료
      *) echo "❌ Invalid input." ;;
    esac
  done
}
