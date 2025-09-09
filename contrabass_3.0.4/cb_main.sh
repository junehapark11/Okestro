#!/bin/bash
# CONTRABASS 3.0.4 환경에 대한 메인 흐름 함수
# - 환경(Auth / Noauth) 선택
# - env.sh 및 기능 모듈 로딩
# - 자원 생성/삭제 메뉴 제공
# - return 값으로 상위 흐름 제어 가능 (0: Select Env 재시작, 1: Main Menu로 복귀, 2: 종료)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"


contrabass_main() {
  local ENVIRONMENT=""

    # ────────────────────────────────────────────────
  # Step 1: 환경 선택 (Auth or Noauth)
  # - 선택 전까지 반복
  # - '0' 입력 시 main.sh로 돌아가기 (return 1)
  # ────────────────────────────────────────────────
  while [[ -z "$ENVIRONMENT" ]]; do
    cat <<EOF
----------------------------------------------------------------------
▶ MAIN MENU > CONTRABASS 3.0.4 TEST > Select Env

 1) Auth (Cookie Required)
 2) NoAuth (Bypass Mode)
 0) Back
----------------------------------------------------------------------
EOF

    read -rp "Select Env > " env_choice
    echo ""

    case "$env_choice" in
      1) ENVIRONMENT="Auth" ;;
      2) ENVIRONMENT="Noauth" ;;
      0) return 1 ;;  # main.sh로 돌아가기
      *) echo "❌ Invalid input." ;;
    esac
  done

  # ────────────────────────────────────────────────
  # Step 2: 환경변수 및 기능 모듈 로딩
  # - env.sh에서 DOMAIN, COOKIE 등 설정
  # - 각 기능별 리소스 모듈 로딩
  # ────────────────────────────────────────────────

  export ENVIRONMENT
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
  source "$SCRIPT_DIR/cb_create_cinder.sh"
  source "$SCRIPT_DIR/cb_create_neutron.sh"
  source "$SCRIPT_DIR/cb_create_keystone.sh"
  source "$SCRIPT_DIR/cb_create_swift.sh"
  source "$SCRIPT_DIR/cb_create_octavia.sh"
  source "$SCRIPT_DIR/cb_2_delete.sh"
  source "$SCRIPT_DIR/cb_3_delete_all.sh"
  source "$SCRIPT_DIR/cb_delete_preconditions.sh"
  source "$SCRIPT_DIR/cb_delete_nova.sh"
  source "$SCRIPT_DIR/cb_delete_cinder.sh"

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
        script_start_time=$(date +%s)
        create_resources "$script_start_time" 
        ;;
      2) 
        # Delete Resources 하위 메뉴
        while true; do
          cat <<EOF
----------------------------------------------------------------------
▶ MAIN MENU > CONTRABASS 3.0.4 TEST > Select Env > $ENVIRONMENT MODE > Delete Resources

 1) Delete All Resources
 2) Delete Preconditions Only
 3) Delete Nova Only
 4) Delete Cinder Only
 5) Back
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
              delete_cinder_resources "$script_start_time" 
              ;;
            5) 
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
