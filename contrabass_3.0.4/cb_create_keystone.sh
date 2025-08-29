#!/bin/bash
# Contrabass 3.0.4 Keystone 리소스 생성 스크립트
# - 사용자, 프로젝트, 역할 생성 및 관리 (플레이스홀더)

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

create_keystone_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_create_keystone.log"

  mkdir -p "$(dirname "$LOG_FILE")"

  if [[ ! -f "$LOG_FILE" ]]; then
    echo "========================== New Log Created ===========================" >> "$LOG_FILE"
  else
    echo "" >> "$LOG_FILE"
    echo "----------------------------- New Test Run ---------------------------" >> "$LOG_FILE"
  fi
  echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')" >> "$LOG_FILE"

  exec 3>&1
  exec > >(tee -a "$LOG_FILE") 2>&1

  echo "🔐 Keystone 리소스 생성 기능은 아직 구현되지 않았습니다."
  echo ""
  echo "예정된 기능:"
  echo "  - 사용자 생성"
  echo "  - 프로젝트 생성"
  echo "  - 역할 생성"
  echo "  - 사용자-프로젝트-역할 연결"
  echo ""

  # 원래 stdout으로 복원
  exec 1>&3 3>&-
  
  # 완료 후 잠시 대기
  read -rp "Press Enter to continue..."
}
