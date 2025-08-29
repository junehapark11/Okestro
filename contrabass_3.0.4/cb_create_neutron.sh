#!/bin/bash
# Contrabass 3.0.4 Neutron 리소스 생성 스크립트
# - Router 생성 및 관리

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

create_neutron_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_create_neutron.log"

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

  local total=0 success=0 fail=0
  local -a failed_steps=()

  try_step() {
    local step_desc="$1"
    shift
    echo "➡️ $step_desc"
    ((total++))

    if "$@"; then
      ((success++))
    else
      ((fail++))
      failed_steps+=("$step_desc")
    fi

    echo ""
  }

  TS=$(date +%Y%m%d%H%M%S)
  ROUTER_NAME="304bqa-router-$TS"

  # 사전조건 확인
  if [[ -z "$PROJECT_ID" ]]; then
    echo "❌ 사전조건이 충족되지 않았습니다."
    echo "   다음 리소스들이 필요합니다:"
    echo "   - PROJECT_ID: $PROJECT_ID"
    echo ""
    echo "   먼저 '사전조건'을 실행해주세요."
    read -rp "Press Enter to continue..."
    return 1
  fi

  # 1. 라우터 생성
  create_router() {
    local resp
    resp=$(safe_curl "Router 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/network/routers" -d '{
      "router": {
        "name": "'"$ROUTER_NAME"'",
        "description": "",
        "projectId": "'"$PROJECT_ID"'",
        "routerExternal": false,
        "availabilityZoneHints": ["nova"]
      }
    }') || return 1

    ROUTER_ID=$(safe_jq '.data.router.id' "$resp") || return 1
    echo "→ Router ID: $ROUTER_ID"
    ROUTER_ID="$ROUTER_ID"
    [[ -n "$ROUTER_ID" && "$ROUTER_ID" != "null" ]]
  }

  # Neutron 리소스 생성 함수 순차 실행
  try_step "🌐 [1] Router 생성" create_router

  # 결과를 ids.env 파일에 저장
  echo "" >> "$IDS_FILE"
  echo "----------------------------------------------------------------------" >> "$IDS_FILE"
  echo "# Neutron resources created at $(date '+%Y-%m-%d %H:%M:%S') " >> "$IDS_FILE"
  cat >> "$IDS_FILE" <<EOF
export ROUTER_ID=$ROUTER_ID
EOF

  echo
  current_time=$(date '+%Y-%m-%d %H:%M:%S')
  
  # 수행시간 계산
  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))

  if (( total > 0 )); then
    success_rate=$(( success * 100 / total ))
    total_line=$(printf "%-15s : %2d ( ** Success Rate: %d%%)" "Total" "$total" "$success_rate")
  else
    total_line=$(printf "%-15s : %2d" "Total" "$total")
  fi
  
  # 수행시간을 시:분:초 형식으로 변환
  local hours=$((elapsed / 3600))
  local minutes=$(((elapsed % 3600) / 60))
  local seconds=$((elapsed % 60))

  echo "=🌐 Contrabass Neutron Resource Creation Test Summary =================="
  echo "Timestamp       : $current_time"
  printf "%-15s : %02d:%02d:%02d\n" "Elapsed Time" "$hours" "$minutes" "$seconds"
  echo "$total_line"
  printf "%-15s : %2d\n" "Passed"      "$success"
  printf "%-15s : %2d\n" "Failed"      "$fail"
  
  # 실패 목록 출력
  if (( fail > 0 )); then
    echo
    echo "❌ Failed Test Items:"
    for step in "${failed_steps[@]}"; do
      echo " - $step"
    done
  fi
  echo "======================================================================"

  # 원래 stdout으로 복원
  exec 1>&3 3>&-
  
  # 완료 후 잠시 대기
  read -rp "Press Enter to continue..."
}
