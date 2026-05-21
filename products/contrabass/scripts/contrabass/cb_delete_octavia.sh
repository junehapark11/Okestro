#!/bin/bash
# Contrabass Octavia 리소스 삭제 스크립트
# cb_2_delete.sh와 동일한 구조로 Octavia 리소스만 삭제

CB_DELETE_TITLE_OCTAVIA="Octavia (로드밸런서) 리소스 삭제"

# 현재 스크립트 기준 경로 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 공통 함수 로드 (중복 로드 방지)
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_create_common.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_step_report.inc.sh"

delete_octavia_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_octavia_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"

  if [[ ! -f "$LOG_FILE" ]]; then
    echo "========================== New Log Created [$(date '+%y%m%d_%H%M')] ===========================" >> "$LOG_FILE"
  else
    echo "" >> "$LOG_FILE"
    echo "----------------------------- New Test Run [$(date '+%y%m%d_%H%M')] ---------------------------" >> "$LOG_FILE"
  fi

  exec 3>&1
  cb_step_log_redirect_tee "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  echo "🗑️ [Octavia] 리소스 삭제 시작"
  echo "📅 삭제 시간: $(date '+%Y-%m-%d %H:%M:%S')"
  echo ""

  # 삭제 대상 리소스 목록 (의존성 순서 고려)
  local deletes=()
  
  # 인스턴스 삭제 목록 추가 (Nova 스크립트와 동일한 방식)
  deletes+=("🗑️ [1] Octavia 인스턴스 1 삭제: $OCTAVIA_INSTANCE1_ID|$DOMAIN/compute/servers|INSTANCE_DELETE")
  deletes+=("🗑️ [2] Octavia 인스턴스 2 삭제: $OCTAVIA_INSTANCE2_ID|$DOMAIN/compute/servers|INSTANCE_DELETE")
  
  # 로드밸런서 ID가 있으면 삭제 목록에 추가
  if [[ -n "$LOAD_BALANCER_ID" && "$LOAD_BALANCER_ID" != "null" && "$LOAD_BALANCER_ID" != "" ]]; then
    deletes+=("🗑️ [3] 로드밸런서 삭제: $LOAD_BALANCER_ID|$DOMAIN/load-balancer/loadbalancers|DELETE")
  else
    cb_delete_skip_missing_id "-" "로드밸런서 삭제" "LOAD_BALANCER_ID"
  fi

  # 각 리소스에 대해 DELETE 요청 수행
  for entry in "${deletes[@]}"; do
    IFS='|' read -r desc url data <<<"$entry"
    
    # Instance 삭제는 특별 처리 (Nova 스크립트와 동일)
    if [[ "$data" == "INSTANCE_DELETE" ]]; then
      # 인스턴스 ID 추출 (desc에서 ID 추출)
      local instance_id=""
      if [[ "$desc" == *"Octavia 인스턴스 1"* ]]; then
        instance_id="$OCTAVIA_INSTANCE1_ID"
      elif [[ "$desc" == *"Octavia 인스턴스 2"* ]]; then
        instance_id="$OCTAVIA_INSTANCE2_ID"
      fi
      
      # ID가 비어있으면 건너뛰기
      if [[ -z "$instance_id" || "$instance_id" == "null" ]]; then
        if [[ "$desc" == *"인스턴스 1"* ]]; then
          cb_delete_skip_missing_id "-" "Octavia 인스턴스 1 삭제" "OCTAVIA_INSTANCE1_ID"
        else
          cb_delete_skip_missing_id "-" "Octavia 인스턴스 2 삭제" "OCTAVIA_INSTANCE2_ID"
        fi
        continue
      fi
      
      # 인스턴스 삭제 페이로드 생성
      local delete_payload="{\"serverIds\":[\"$instance_id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
      cb_delete_invoke_step_batch "$desc" "$url" "$delete_payload"
    else
      # 로드밸런서 삭제는 특별한 페이로드 필요
      if [[ "$desc" == *"로드밸런서 삭제"* ]]; then
        local lb_delete_payload="{\"loadbalancerIds\":[\"$LOAD_BALANCER_ID\"]}"
        cb_delete_invoke_step_batch "$desc" "$url" "$lb_delete_payload"
      else
        # 기타 리소스는 일반 DELETE
        cb_delete_invoke_step_batch "$desc" "$url" "$data"
      fi
    fi
  done

  exec 1>&3 3>&-

  cb_step_emit_summary_tee_log "$LOG_FILE" "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_OCTAVIA" "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  echo ""

  if [[ "${CB_BATCH_DELETE_RESOURCES:-}" != "1" ]]; then
    read -rp "계속하려면 Enter를 누르세요 > " _
  fi

  if [[ $fail -eq 0 ]]; then
    return 0
  fi
  return 1
}