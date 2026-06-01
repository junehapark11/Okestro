#!/bin/bash
# Contrabass Octavia 리소스 삭제 (VM 1→2→3 → 임계치 LB → 분산 LB, ids·try_step·배치 DELETE)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.contrabass.env"

CB_DELETE_TITLE_OCTAVIA="Octavia (로드밸런서) 리소스 삭제"

# 공통·UI·단계 리포트 로드
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$SCRIPT_DIR/cb_step_common.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_step_report.inc.sh"

# CB_DELETE_RESOURCE_LINE_FN 콜백 — 삭제 PASS 블록에 Name·ID KV 추가
_cb_octavia_deleted_resource_line() {
  local _v1="${2:-}" _v2="${3:-}"
  local _l1="${4:-Name}"
  local _l2="${5:-ID}"
  if [[ -n "$_v1" && "$_v1" != "null" ]]; then
    cb_delete_result_pair "$_l1" "$_v1"
  fi
  if [[ -n "$_v2" && "$_v2" != "null" && "$_v2" != "${_v1:-}" ]]; then
    cb_delete_result_pair "$_l2" "$_v2"
  fi
}

# ids.contrabass.env Octavia 섹션 헤더의 최신 기록 시각을 삭제 대상 안내로 출력
_cb_octavia_delete_print_block_timestamps() {
  local f="${IDS_FILE:-}"
  if [[ -z "$f" || ! -f "$f" ]]; then
    echo "🎯 삭제 대상(Octavia 블록): 없음"
    echo ""
    return 0
  fi
  local _out
  _out=$(awk '
    /^#/ && index($0, "Octavia 리소스 (단계 성공 시 기록)") > 0 {
      if (match($0, /[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}/))
        last_ts = substr($0, RSTART, RLENGTH)
    }
    END {
      if (length(last_ts) > 0) print last_ts
    }
  ' "$f")
  if [[ -n "$_out" ]]; then
    echo "🎯 삭제 대상(Octavia 블록)"
    echo "$_out" | sed 's/^/   /'
  else
    echo "🎯 삭제 대상(Octavia 블록): 없음"
  fi
  echo ""
}

# 배치 DELETE 공통 — $6=1 이면 인스턴스 삭제 후 10초 대기
_cb_octavia_del_batch() {
  local url="$1" data="$2" rid="$3" name="${4:-}" skip_var="$5" instance_wait="${6:-0}"
  shift 6
  local -a id_vars=("$@")
  local _rc=1

  if [[ -z "$rid" || "$rid" == "null" ]]; then
    cb_step_skip_missing_id_here "$skip_var"
    return 0
  fi

  CB_DELETE_RESOURCE_LINE_FN() { _cb_octavia_deleted_resource_line "" "$name" "$rid" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    if ((${#id_vars[@]} > 0)); then
      cb_ids_remove_last_exports_for_vars "$IDS_FILE" "${id_vars[@]}"
    fi
    if [[ "$instance_wait" == 1 ]]; then
      echo -n "⏳ 인스턴스 삭제 반영 대기 중..."
      sleep 10
      echo " (10초 대기 완료)"
    fi
    _rc=0
  fi
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  return "$_rc"
}

# 1. INT-CON-057 — Octavia 인스턴스 1 삭제 (LB 백엔드 1)
delete_octavia_instance1() {
  _cb_octavia_del_batch \
    "$DOMAIN/compute/servers" \
    "{\"serverIds\":[\"${OCTAVIA_INSTANCE1_ID}\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}" \
    "${OCTAVIA_INSTANCE1_ID:-}" "${OCTAVIA_INSTANCE1_NAME:-}" \
    "OCTAVIA_INSTANCE1_ID" 1 \
    OCTAVIA_INSTANCE1_ID OCTAVIA_INSTANCE1_NAME OCTAVIA_INSTANCE1_IP
}

# 2. INT-CON-057 — Octavia 인스턴스 2 삭제 (LB 백엔드 2)
delete_octavia_instance2() {
  _cb_octavia_del_batch \
    "$DOMAIN/compute/servers" \
    "{\"serverIds\":[\"${OCTAVIA_INSTANCE2_ID}\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}" \
    "${OCTAVIA_INSTANCE2_ID:-}" "${OCTAVIA_INSTANCE2_NAME:-}" \
    "OCTAVIA_INSTANCE2_ID" 1 \
    OCTAVIA_INSTANCE2_ID OCTAVIA_INSTANCE2_NAME OCTAVIA_INSTANCE2_IP
}

# 3. INT-CON-057 — Octavia 인스턴스 3 삭제 (임계치/스케일용)
delete_octavia_instance3() {
  _cb_octavia_del_batch \
    "$DOMAIN/compute/servers" \
    "{\"serverIds\":[\"${OCTAVIA_INSTANCE3_ID}\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}" \
    "${OCTAVIA_INSTANCE3_ID:-}" "${OCTAVIA_INSTANCE3_NAME:-}" \
    "OCTAVIA_INSTANCE3_ID" 1 \
    OCTAVIA_INSTANCE3_ID OCTAVIA_INSTANCE3_NAME OCTAVIA_INSTANCE3_IP
}

# 4. INT-CON-057 — 임계치용 로드밸런서 삭제 (LB 2, 생성 역순)
delete_octavia_threshold_load_balancer() {
  _cb_octavia_del_batch \
    "$DOMAIN/load-balancer/loadbalancers" \
    "{\"loadbalancerIds\":[\"${THRESHOLD_LOAD_BALANCER_ID}\"]}" \
    "${THRESHOLD_LOAD_BALANCER_ID:-}" "${LB_NAME2:-}" \
    "THRESHOLD_LOAD_BALANCER_ID" 0 \
    THRESHOLD_LOAD_BALANCER_ID LB_NAME2
}

# 5. INT-CON-057 — 분산처리 로드밸런서 삭제
delete_octavia_dist_load_balancer() {
  _cb_octavia_del_batch \
    "$DOMAIN/load-balancer/loadbalancers" \
    "{\"loadbalancerIds\":[\"${LOAD_BALANCER_ID}\"]}" \
    "${LOAD_BALANCER_ID:-}" "${LB_NAME:-}" \
    "LOAD_BALANCER_ID" 0 \
    LOAD_BALANCER_ID LB_NAME
}

# Octavia 삭제 진입점 — tee 로그·try_step 집계·전체 성공 시 ids 섹션 정리
delete_octavia_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_octavia_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"
  cb_step_log_open "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  # shellcheck source=/dev/null
  source "$SCRIPT_DIR/cb_try_step.inc.sh"

  if [[ ! -f "$IDS_FILE" ]]; then
    cb_step_fail_reason "-" "$CB_DELETE_TITLE_OCTAVIA" "ids.contrabass.env 파일이 존재하지 않습니다." \
      "File" "$(basename "$IDS_FILE")" "Hint" "Octavia 생성을 먼저 실행하세요."
    cb_step_read_enter_to_continue
    return 1
  fi

  # shellcheck source=/dev/null
  source "$IDS_FILE"

  # 동일 export 키가 여러 번 있으면 파일에서 마지막 값만 사용
  local _qk _l
  for _qk in OCTAVIA_INSTANCE1_ID OCTAVIA_INSTANCE1_NAME OCTAVIA_INSTANCE2_ID OCTAVIA_INSTANCE2_NAME \
    OCTAVIA_INSTANCE3_ID OCTAVIA_INSTANCE3_NAME \
    LOAD_BALANCER_ID LB_NAME THRESHOLD_LOAD_BALANCER_ID LB_NAME2 \
    OCTAVIA_INSTANCE1_IP OCTAVIA_INSTANCE2_IP OCTAVIA_INSTANCE3_IP; do
    _l=$(grep "^export ${_qk}=" "$IDS_FILE" 2>/dev/null | tail -1) || continue
    [[ -z "$_l" ]] && continue
    eval "${_l#export }"
  done

  echo "▶ ${CB_BATCH_DELETE_RESOURCES:+[배치] }Octavia 리소스 삭제 실행 중 — cb_delete_octavia.sh"
  ui_divider thick
  echo ""
  _cb_octavia_delete_print_block_timestamps

  # INT-CON-057 — 백엔드 VM 선삭제 후 LB 삭제 (순서 고정)
  try_step "INT-CON-057" "Octavia 인스턴스 1 삭제 (LB 백엔드 1)" delete_octavia_instance1
  try_step "INT-CON-057" "Octavia 인스턴스 2 삭제 (LB 백엔드 2)" delete_octavia_instance2
  try_step "INT-CON-057" "Octavia 인스턴스 3 삭제 (임계치/스케일용)" delete_octavia_instance3
  try_step "INT-CON-057" "임계치용 로드밸런서 삭제 (LB 2)" delete_octavia_threshold_load_balancer
  try_step "INT-CON-057" "로드밸런서 삭제 (분산처리 LB)" delete_octavia_dist_load_balancer

  # 실패 0건일 때만 빈 Octavia ids 섹션 헤더 제거
  if (( fail == 0 )); then
    cb_ids_cleanup_empty_section_headers "$IDS_FILE" "Octavia 리소스 (단계 성공 시 기록)"
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_OCTAVIA" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"

  (( fail > 0 )) && return 1
  return 0
}

# 단독 실행 시 delete_octavia_resources 호출
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_octavia_resources "$@"
fi
