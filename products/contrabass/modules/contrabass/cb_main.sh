#!/bin/bash
# CONTRABASS 3.0.4 환경에 대한 메인 흐름 함수
# - env.sh 및 기능 모듈 로딩
# - 자원 생성/삭제 메뉴 제공
# - return 값으로 상위 흐름 제어 가능 (0: 재시작, 1: Main Menu로 복귀, 2: 종료)

# Contrabass 모듈의 스크립트 디렉토리 (다른 모듈과 충돌 방지를 위해 함수 내에서 재설정)
CB_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# 프로젝트 루트 (modules/contrabass 하위이므로 두 단계 상위)
CB_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_DIR")")}"
# automation-unified/logs (products/contrabass → ../../logs)
LOG_ROOT="${LOG_ROOT:-$(cd "$CB_ROOT/../.." 2>/dev/null && pwd)/logs}"

# 토큰 경로 (cb_token_refresh.sh, start/stop에서 사용)
export TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-$CB_ROOT/config/env.sh}"
export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$LOG_ROOT/token_daemon_contrabass.pid}"
export TOKEN_CLI="${TOKEN_CLI:-${LIB_ROOT:-$(cd "$CB_ROOT/../../lib" 2>/dev/null && pwd)}/token_cli.sh}"

# =============================================================================
# 토큰 갱신 데몬 관리 (lib/token.sh)
# =============================================================================

start_contrabass_token_daemon() {
    if [[ -n "$TOKEN_REFRESH_PID" ]] && kill -0 "$TOKEN_REFRESH_PID" 2>/dev/null; then
        token_print_already_running "$TOKEN_REFRESH_PID"
        return 0
    fi
    start_token_daemon
}

stop_contrabass_token_daemon() {
    if [[ -z "$TOKEN_REFRESH_PID" ]] && [[ -f "$LOG_ROOT/token_daemon_contrabass.pid" ]]; then
        TOKEN_REFRESH_PID=$(cat "$LOG_ROOT/token_daemon_contrabass.pid" 2>/dev/null)
    fi
    stop_token_daemon "$LOG_ROOT" "token_cli.sh daemon"
    token_print_cleanup
}

contrabass_main() {
  # ────────────────────────────────────────────────
  # 환경변수 및 기능 모듈 로딩
  # - env.sh에서 DOMAIN, COOKIE 등 설정
  # - 각 기능별 리소스 모듈 로딩
  # ────────────────────────────────────────────────
  
  # Contrabass 모듈의 SCRIPT_DIR 재설정 (다른 모듈에 의해 덮어씌워진 경우 대비)
  SCRIPT_DIR="$CB_SCRIPT_DIR"

  source "$CB_ROOT/config/env.sh"
  source "$SCRIPT_DIR/cb_common.sh"
  
  
  # ids.env 파일 로드 (config/ids/에서 제품별 관리)
  local _IDS_FILE="${CB_ROOT}/config/ids/ids.contrabass.env"
  if [[ -f "$_IDS_FILE" ]]; then
    source "$_IDS_FILE"
    echo "✅ ids.contrabass.env 파일이 로드되었습니다."
  else
    echo "⚠️ ids.contrabass.env 파일이 존재하지 않습니다. ($_IDS_FILE)"
  fi
  
  source "$SCRIPT_DIR/cb_create_menu.sh"
  source "$SCRIPT_DIR/cb_create_preconditions-edit.sh"  # 임시: -edit 버전으로 테스트
  source "$SCRIPT_DIR/cb_create_nova.sh"
  source "$SCRIPT_DIR/cb_create_cinder.sh"
  source "$SCRIPT_DIR/cb_create_keystone.sh"
  source "$SCRIPT_DIR/cb_create_swift.sh"
  source "$SCRIPT_DIR/cb_create_octavia.sh"
  source "$SCRIPT_DIR/cb_create_barbican.sh"
  source "$SCRIPT_DIR/cb_delete_all.sh"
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

  # config/env.sh 경로 (선택 값 저장용)
  CB_ENV_FILE="$CB_ROOT/config/env.sh"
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
    [[ "${_CB_FIRST_MENU:-true}" == "true" ]] && { sleep 5; _CB_FIRST_MENU=false; }
    clear
    print_header "CONTRABASS 3.0.4 > $ENVIRONMENT MODE"
    cat <<EOF
----------------------------------------------------------------------
▶ MAIN MENU > CONTRABASS 3.0.4 TEST > Select Env > $ENVIRONMENT MODE

 1) Create Resources
 2) Delete Resources
 3) Clear ids.contrabass.env
 4) Back
 0) Exit Test
----------------------------------------------------------------------
EOF

    read -rp "Select > " choice
    echo ""

    case "$choice" in
      1) 
        # 토큰 갱신 후 자원 생성
        start_contrabass_token_daemon
        script_start_time=$(date +%s)
        create_resources "$script_start_time" 
        ;;
      2) 
        # 토큰 갱신 후 자원 삭제
        start_contrabass_token_daemon
        clear
        print_header "CONTRABASS 3.0.4 > Delete Resources"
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
              export SUPPRESS_CLEANUP_MESSAGE=1
              [[ -f "$LOG_ROOT/token.log" ]] && rm -f "$LOG_ROOT/token.log"
              exit 0 ;;  # 스크립트 종료
            *) echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요." ;;
          esac
        done
        ;;
      3) clear_ids_env ;;
      4) return 1 ;;  # Main Menu로 돌아가기
      0) 
        export SUPPRESS_CLEANUP_MESSAGE=1
        [[ -f "$LOG_ROOT/token.log" ]] && rm -f "$LOG_ROOT/token.log"
        exit 0 ;;  # 스크립트 종료
      *) echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요." ;;
    esac
  done
}
