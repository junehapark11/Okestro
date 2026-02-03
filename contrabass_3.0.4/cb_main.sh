#!/bin/bash
# CONTRABASS 3.0.4 환경에 대한 메인 흐름 함수
# - env.sh 및 기능 모듈 로딩
# - 자원 생성/삭제 메뉴 제공
# - return 값으로 상위 흐름 제어 가능 (0: 재시작, 1: Main Menu로 복귀, 2: 종료)

# Contrabass 모듈의 스크립트 디렉토리 (다른 모듈과 충돌 방지를 위해 함수 내에서 재설정)
CB_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# =============================================================================
# 토큰 갱신 데몬 관리 함수 (bearer 스타일)
# =============================================================================

# 토큰 갱신 데몬 시작
start_contrabass_token_daemon() {
    # Contrabass 모듈의 SCRIPT_DIR 재설정 (다른 모듈에 의해 덮어씌워진 경우 대비)
    local SCRIPT_DIR="$CB_SCRIPT_DIR"
    
    # 이미 실행 중인 갱신 프로세스가 있으면 중복 실행 방지
    if [[ -n "$TOKEN_REFRESH_PID" ]] && kill -0 "$TOKEN_REFRESH_PID" 2>/dev/null; then
        echo "   - 토큰 자동 갱신이 이미 실행 중입니다 (PID: $TOKEN_REFRESH_PID)"
        return 0
    fi
        
    # 최초 토큰 발급
    echo "🔑 토큰 최초 발급..."
    bash "$SCRIPT_DIR/cb_token_refresh.sh" issue
    
    if [[ $? -eq 0 ]]; then
        # env.sh 다시 로드 (새로 발급된 토큰 적용)
        source "$(dirname "$SCRIPT_DIR")/common/env.sh"
        
        # 백그라운드로 토큰 갱신 데몬 실행
        nohup bash "$SCRIPT_DIR/cb_token_refresh.sh" daemon >/dev/null 2>&1 &
        export TOKEN_REFRESH_PID=$!
        
        # PID 파일에 저장 (재시작 시 참조)
        mkdir -p "$SCRIPT_DIR/../logs"
        echo "$TOKEN_REFRESH_PID" > "$SCRIPT_DIR/../logs/token_daemon_contrabass.pid"
        
        echo "✅ 토큰 자동 갱신 시작 (PID: $TOKEN_REFRESH_PID)"
        echo "   - 갱신 주기: 480초 (8분)"
    else
        echo "❌ 토큰 발급 실패. 토큰 데몬을 사용할 수 없습니다."
        return 1
    fi
}

# 토큰 갱신 데몬 중지
stop_contrabass_token_daemon() {
    # Contrabass 모듈의 SCRIPT_DIR 재설정 (다른 모듈에 의해 덮어씌워진 경우 대비)
    local SCRIPT_DIR="$CB_SCRIPT_DIR"
    
    # PID 파일에서 PID 읽기 (환경변수가 없을 경우 대비)
    if [[ -z "$TOKEN_REFRESH_PID" ]] && [[ -f "$SCRIPT_DIR/../logs/token_daemon_contrabass.pid" ]]; then
        TOKEN_REFRESH_PID=$(cat "$SCRIPT_DIR/../logs/token_daemon_contrabass.pid" 2>/dev/null)
    fi
    
    if [[ -n "$TOKEN_REFRESH_PID" ]] && kill -0 "$TOKEN_REFRESH_PID" 2>/dev/null; then
        kill "$TOKEN_REFRESH_PID" 2>/dev/null
        echo "⏹️  토큰 자동 갱신 중지 (PID: $TOKEN_REFRESH_PID)"
        unset TOKEN_REFRESH_PID
    fi
    
    # PID 파일 삭제 (프로세스 실행 여부와 관계없이)
    if [[ -f "$SCRIPT_DIR/../logs/token_daemon_contrabass.pid" ]]; then
        rm -f "$SCRIPT_DIR/../logs/token_daemon_contrabass.pid"
    fi
    
    # 토큰 데몬 중지 완료
    
    # 토큰 로그 정리
    echo "🧹 [TOKEN] Cleaning up token logs..."
    if [[ -f "$SCRIPT_DIR/../logs/token_refresh.log" ]]; then
        rm -f "$SCRIPT_DIR/../logs/token_refresh.log"
        echo "✅ Token refresh log cleaned"
    fi
    if [[ -f "$SCRIPT_DIR/../logs/token_daemon.log" ]]; then
        rm -f "$SCRIPT_DIR/../logs/token_daemon.log"
        echo "✅ Token daemon log cleaned"
    fi
}

contrabass_main() {
  # ────────────────────────────────────────────────
  # 환경변수 및 기능 모듈 로딩
  # - env.sh에서 DOMAIN, COOKIE 등 설정
  # - 각 기능별 리소스 모듈 로딩
  # ────────────────────────────────────────────────
  
  # Contrabass 모듈의 SCRIPT_DIR 재설정 (다른 모듈에 의해 덮어씌워진 경우 대비)
  SCRIPT_DIR="$CB_SCRIPT_DIR"

  source "$(dirname "$SCRIPT_DIR")/common/env.sh"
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
  source "$SCRIPT_DIR/cb_create_keystone.sh"
  source "$SCRIPT_DIR/cb_create_swift.sh"
  source "$SCRIPT_DIR/cb_create_octavia.sh"
  source "$SCRIPT_DIR/cb_create_barbican.sh"
  source "$SCRIPT_DIR/cb_2_delete.sh"
  source "$SCRIPT_DIR/cb_3_delete_all.sh"
  source "$SCRIPT_DIR/cb_delete_preconditions.sh"
  source "$SCRIPT_DIR/cb_delete_nova.sh"
  source "$SCRIPT_DIR/cb_delete_cinder.sh"
  source "$SCRIPT_DIR/cb_delete_octavia.sh"
  source "$SCRIPT_DIR/cb_delete_barbican.sh"
  source "$SCRIPT_DIR/cb_delete_keystone.sh"
  source "$SCRIPT_DIR/cb_delete_swift.sh"
  source "$SCRIPT_DIR/cb_select_provider.sh"
  source "$SCRIPT_DIR/cb_select_project.sh"
  source "$SCRIPT_DIR/cb_select_image.sh"

  # common/env.sh 경로 (선택 값 저장용)
  CB_ENV_FILE="$(dirname "$SCRIPT_DIR")/common/env.sh"
  _write_cb_env_var() {
    local name="$1" val="$2"
    [[ -z "$val" ]] && return 0
    if grep -q "^export ${name}=" "$CB_ENV_FILE" 2>/dev/null; then
      if [[ "$(uname -s)" == "Darwin" ]]; then
        sed -i '' "s|^export ${name}=.*|export ${name}=\"${val}\"|" "$CB_ENV_FILE" 2>/dev/null || true
      else
        sed -i "s|^export ${name}=.*|export ${name}=\"${val}\"|" "$CB_ENV_FILE" 2>/dev/null || true
      fi
    else
      echo "export ${name}=\"${val}\"" >> "$CB_ENV_FILE"
    fi
    source "$CB_ENV_FILE" 2>/dev/null || true
  }

  # PROVIDER_ID, PROJECT_ID, IMAGE_ID는 env.sh에 설정하여 사용 (토큰 데몬 등에서 필요)

  # ────────────────────────────────────────────────
  # Step 3: Contrabass 작업 메뉴 루프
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
        echo "🔄 [TOKEN] Starting token daemon before Create Resources..."
        start_contrabass_token_daemon
        script_start_time=$(date +%s)
        create_resources "$script_start_time" 
        ;;
      2) 
        # 토큰 갱신 후 자원 삭제
        echo "🔄 [TOKEN] Starting token daemon before Delete Resources..."
        start_contrabass_token_daemon
        clear
        # Delete Resources 하위 메뉴
        while true; do
          cat <<EOF
----------------------------------------------------------------------
▶ MAIN MENU > CONTRABASS 3.0.4 TEST > Select Env > $ENVIRONMENT MODE > Delete Resources

 1) Delete All Resources
 2) Delete Preconditions Only
 3) Delete Nova Only
 4) Delete Cinder Only
 5) Delete Octavia Only
 6) Delete Barbican Only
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
              delete_cinder_resources "$script_start_time" 
              ;;
            5) 
              script_start_time=$(date +%s)
              delete_octavia_resources "$script_start_time" 
              ;;
            6) 
              script_start_time=$(date +%s)
              delete_barbican_resources "$script_start_time" 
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
            0) 
              # 종료 전 토큰 로그 파일 정리
              if [[ -f "$SCRIPT_DIR/../logs/token_refresh.log" ]]; then
                  rm -f "$SCRIPT_DIR/../logs/token_refresh.log"
              fi
              if [[ -f "$SCRIPT_DIR/../logs/token_daemon.log" ]]; then
                  rm -f "$SCRIPT_DIR/../logs/token_daemon.log"
              fi
              exit 0 ;;  # 스크립트 종료
            *) echo "❌ Invalid input." ;;
          esac
        done
        ;;
      3) clear_ids_env ;;
      4) return 1 ;;  # Main Menu로 돌아가기
      0) 
        # 종료 전 토큰 로그 파일 정리
        if [[ -f "$SCRIPT_DIR/../logs/token_refresh.log" ]]; then
            rm -f "$SCRIPT_DIR/../logs/token_refresh.log"
        fi
        if [[ -f "$SCRIPT_DIR/../logs/token_daemon.log" ]]; then
            rm -f "$SCRIPT_DIR/../logs/token_daemon.log"
        fi
        exit 0 ;;  # 스크립트 종료
      *) echo "❌ Invalid input." ;;
    esac
  done
}
