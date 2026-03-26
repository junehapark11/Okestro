#!/bin/bash
# Contrabass 3.0.4 리소스 생성 메뉴 허브 (Hub)
# - 모듈화된 리소스 생성 스크립트들을 호출하는 중앙 제어 센터

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# 리소스 ID는 config/ids/에서 제품별 관리 (CB_ROOT은 cb_main에서 설정됨)
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.contrabass.env"

# ids.contrabass.env 파일 내용 삭제 함수
clear_ids_env() {
  if [[ -f "$IDS_FILE" ]]; then
    echo "# ids.env file cleared at $(date '+%Y-%m-%d %H:%M:%S')" > "$IDS_FILE"
    echo "# This file contains exported resource IDs for Contrabass testing" >> "$IDS_FILE"
    echo "" >> "$IDS_FILE"
    echo "✅ ids.contrabass.env 파일 내용이 삭제되었습니다."
  else
    echo "⚠️ ids.contrabass.env 파일이 존재하지 않습니다. ($IDS_FILE)"
  fi
}


# 새로운 create_resources 함수 - 서브메뉴 제공
create_resources() {
  local script_start_time="${1:-$(date +%s)}"
  
  while true; do
    clear
    print_header
    local _env_disp
    if declare -f _cb_contrabass_env_display &>/dev/null; then
      _env_disp="$(_cb_contrabass_env_display)"
    else
      _env_disp="${ENVIRONMENT:-}"
      [[ -z "$_env_disp" && -n "${ACCESS_TOKEN:-}" ]] && _env_disp="ACCESS_TOKEN"
      [[ -z "$_env_disp" && -n "${AUTH_COOKIE:-}" ]] && _env_disp="AUTH_COOKIE"
      [[ -z "$_env_disp" ]] && _env_disp="?"
    fi
    echo "📍 제품: ${PRODUCT:-CONTRABASS} ｜ 환경: ${_env_disp} ｜ 리소스 생성"
    if declare -f _cb_print_current_env_contrabass &>/dev/null; then
      _cb_print_current_env_contrabass
    fi
    echo "----------------------------------------------------------------------------------------------------"
    echo ""
    echo -e " ${CYAN}[1]${NC} 사전조건 (Prerequisites)"
    echo -e " ${CYAN}[2]${NC} Nova"
    echo -e " ${CYAN}[3]${NC} Cinder"
    echo -e " ${CYAN}[4]${NC} Keystone"
    echo -e " ${CYAN}[5]${NC} Swift"
    echo -e " ${CYAN}[6]${NC} Octavia"
    echo -e " ${CYAN}[7]${NC} Barbican"
    echo ""
    echo -e " ${CYAN}[8]${NC} Back"
    echo -e " ${CYAN}[0]${NC} Exit Test"
    echo ""

    read -rp "Select Resource Type > " resource_choice
    echo ""

    case "$resource_choice" in
      1)
        create_preconditions "$script_start_time"
        ;;
      2) 
        create_nova_resources "$script_start_time"
        ;;
      3) 
        create_cinder_resources "$script_start_time"
        ;;
      4) 
        create_keystone_resources "$script_start_time"
        ;;
      5) 
        create_swift_resources "$script_start_time"
        ;;
      6) 
        create_octavia_resources "$script_start_time"
        ;;
      7) 
        # Barbican SSL 인증서 업로드 스크립트 로드
        if [[ -f "$SCRIPT_DIR/cb_create_barbican.sh" ]]; then
          source "$SCRIPT_DIR/cb_create_barbican.sh"
          create_barbican_resources "$script_start_time"
        else
          echo "❌ cb_create_barbican.sh 파일을 찾을 수 없습니다."
          sleep 2
        fi
        ;;
      8) 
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



# 메인 실행부 추가 (주석 처리 - cb_main.sh에서 호출)
# script_start_time=$(date +%s)
# create_resources "$script_start_time"