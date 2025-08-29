#!/bin/bash
# Contrabass 3.0.4 Octavia 리소스 생성 스크립트
# - 로드밸런서, 리스너, 풀 생성 및 관리 (플레이스홀더)

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

create_octavia_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_create_octavia.log"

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

  echo "⚖️ Octavia 리소스 생성 기능은 아직 구현되지 않았습니다."
  echo ""
  echo "예정된 기능:"
  echo "  - 로드밸런서 생성"
  echo "  - 리스너 생성"
  echo "  - 풀 생성"
  echo "  - 멤버 추가"
  echo "  - 헬스체크 설정"
  echo ""

  # 원래 stdout으로 복원
  exec 1>&3 3>&-
  
  # 완료 후 잠시 대기
  read -rp "Press Enter to continue..."
}
