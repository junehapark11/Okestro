#!/bin/bash
# Contrabass Barbican 리소스 삭제 (인스턴스 → LB → SSL Secret)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config/ids/ids.contrabass.env"

CB_DELETE_TITLE_BARBICAN="Barbican SSL 인증서 리소스 삭제"

if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$CB_COMMON_DIR/cb_common.sh"
fi
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$CB_COMMON_DIR/cb_step_common.sh"
# shellcheck source=/dev/null
source "$CB_COMMON_DIR/cb_step_report.inc.sh"

CB_REPORT_DIR="$(cd "$_ROOT/../.." && pwd)/report/product-script/contrabass"
# shellcheck source=/dev/null
[[ -f "$CB_REPORT_DIR/cb_tc_report_hooks.sh" ]] && source "$CB_REPORT_DIR/cb_tc_report_hooks.sh"

# GET loadbalancer 응답에서 provisioning/operating status 추출
_cb_barbican_parse_lb_status() {
  local resp="${1:-}" st rc msg
  [[ -n "$resp" ]] || return 0
  st=$(safe_jq '.data.loadbalancer.provisioningStatus // .data.loadbalancer.provisioning_status // .data.loadbalancer.status // .data.loadbalancer.operatingStatus // .data.loadbalancer.operating_status // .data.provisioningStatus // .data.status // .loadbalancer.provisioning_status // .loadbalancer.status // empty' "$resp")
  [[ -n "$st" && "$st" != "null" ]] && {
    printf '%s' "$st"
    return 0
  }
  rc=$(safe_jq '.returnCode // empty' "$resp")
  msg=$(safe_jq '.message // .returnMessage // .data.message // empty' "$resp")
  [[ "$msg" == "null" ]] && msg=""
  if [[ -n "$rc" && "$rc" != "null" ]] && declare -f cb_step_rc_ok >/dev/null 2>&1 && ! cb_step_rc_ok "$rc"; then
    if [[ -n "$msg" ]]; then
      printf 'RC:%s %s' "$rc" "$msg"
    else
      printf 'RC:%s' "$rc"
    fi
  fi
}

# GET /load-balancer/loadbalancers/{id} — status 1회 (단계 FAIL 없음)
_cb_barbican_fetch_lb_status() {
  local lb_id="$1" resp="" st=""

  [[ -z "$lb_id" || "$lb_id" == "null" ]] && return 0
  _cb_step_poll_maybe_sync_curl_auth 0 || true
  export CB_STEP_SERVER_POLL_QUIET=1
  cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" \
    -X GET "$DOMAIN/load-balancer/loadbalancers/$lb_id" || true
  unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
  st=$(_cb_barbican_parse_lb_status "$resp")
  if _cb_step_poll_status_needs_auth_retry "$st"; then
    if _cb_step_poll_maybe_sync_curl_auth 1; then
      resp=""
      cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" \
        -X GET "$DOMAIN/load-balancer/loadbalancers/$lb_id" || true
      st=$(_cb_barbican_parse_lb_status "$resp")
    fi
  fi
  printf '%s' "$st"
}

# 삭제 가능한 LB 상태(ACTIVE·ONLINE) 여부
_cb_barbican_lb_status_is_ready() {
  local st
  st=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
  [[ "$st" == "active" || "$st" == "online" ]] && return 0
  return 1
}

# 단일 LB status 1회 조회 (출력 없음)
_cb_barbican_query_lb_status() {
  local lb_id="$1"
  [[ -z "$lb_id" || "$lb_id" == "null" ]] && return 0
  _cb_barbican_fetch_lb_status "$lb_id"
}

# LB ACTIVE 미충족 시 삭제 중단 안내
_cb_barbican_abort_delete_lb_not_active() {
  echo ""
  ui_divider double
  echo -e "${RED}⛔ Barbican 삭제를 중단합니다.${NC}"
  ui_divider double
  echo ""
  echo "   원인: 삭제 대상 로드밸런서 중 ACTIVE 상태가 아닌 항목이 있음"
  echo "   조치: 삭제 대상 로드밸런서가 모두 ACTIVE 상태가 된 후 재실행주세요"
  echo ""
  return 1
}

# 삭제 전 SSL LB ACTIVE 확인 — ID 없으면 통과(LB 단계 SKIP 가능)
_cb_barbican_preflight_load_balancer_for_delete() {
  local st _mark

  if [[ -z "${BARBICAN_LOAD_BALANCER_ID:-}" || "$BARBICAN_LOAD_BALANCER_ID" == "null" ]]; then
    echo "ℹ️  확인할 로드밸런서 ID 없음 — LB 삭제 단계는 SKIP될 수 있습니다."
    echo ""
    return 0
  fi

  echo "🔍 삭제 전 로드밸런서 ACTIVE 확인 (1건)"
  echo ""

  st=$(_cb_barbican_query_lb_status "$BARBICAN_LOAD_BALANCER_ID")
  st="${st:-?}"

  if _cb_barbican_lb_status_is_ready "$st"; then
    _mark="✓"
  else
    _mark="✗"
  fi
  printf '   [1/1] SSL LB (%s) %s\n' "${BARBICAN_LB_NAME:-?}" "$_mark"
  printf '           ID: %s\n' "$BARBICAN_LOAD_BALANCER_ID"
  printf '           Status: %s\n' "$st"
  echo ""

  if ! _cb_barbican_lb_status_is_ready "$st"; then
    _cb_barbican_abort_delete_lb_not_active
    return 1
  fi

  echo "✅ 삭제 대상 로드밸런서 ACTIVE 확인 완료 — 삭제 시나리오를 시작합니다."
  echo ""
  return 0
}

# 삭제 PASS 블록 Name·ID 출력 (CB_DELETE_RESOURCE_LINE_FN용)
_cb_barbican_deleted_resource_line() {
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

# ids Barbican 섹션 주석 블록의 최신 기록 시각 출력
_cb_barbican_delete_print_block_timestamps() {
  local f="${IDS_FILE:-}"
  if [[ -z "$f" || ! -f "$f" ]]; then
    echo "🎯 삭제 대상(Barbican 블록): 없음"
    echo ""
    return 0
  fi
  local _out
  _out=$(awk '
    /^#/ && index($0, "Barbican 리소스 (단계 성공 시 기록)") > 0 {
      if (match($0, /[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}/))
        last_ts = substr($0, RSTART, RLENGTH)
    }
    END {
      if (length(last_ts) > 0) print last_ts
    }
  ' "$f")
  if [[ -n "$_out" ]]; then
    echo "🎯 삭제 대상(Barbican 블록)"
    echo "$_out" | sed 's/^/   /'
  else
    echo "🎯 삭제 대상(Barbican 블록): 없음"
  fi
  echo ""
}

# 배치 DELETE 공통 — $6=1 이면 인스턴스 삭제 후 10초 대기
_cb_barbican_del_batch() {
  local url="$1" data="$2" rid="$3" name="${4:-}" skip_var="$5" instance_wait="${6:-0}"
  shift 6
  local -a id_vars=("$@")
  local _rc=1

  if [[ -z "$rid" || "$rid" == "null" ]]; then
    cb_step_skip_missing_id_here "$skip_var"
    return 0
  fi

  CB_DELETE_RESOURCE_LINE_FN() { _cb_barbican_deleted_resource_line "" "$name" "$rid" "Name" "ID"; }
  if _cb_delete_batch_delete "$url" "$data"; then
    if ((${#id_vars[@]} > 0)); then
      cb_ids_remove_from_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_BARBICAN}" "${id_vars[@]}"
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

# 1. INT-CON-057 — Barbican 인스턴스 1 삭제 (AT-CON-BARB-008)
delete_barbican_instance1() {
  _cb_barbican_del_batch \
    "$DOMAIN/compute/servers" \
    "{\"serverIds\":[\"${BARBICAN_INSTANCE1_ID}\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}" \
    "${BARBICAN_INSTANCE1_ID:-}" "${BARBICAN_INSTANCE1_NAME:-}" \
    "BARBICAN_INSTANCE1_ID" 1 \
    BARBICAN_INSTANCE1_ID BARBICAN_INSTANCE1_NAME
}

# 2. INT-CON-057 — Barbican 인스턴스 2 삭제 (AT-CON-BARB-009)
delete_barbican_instance2() {
  _cb_barbican_del_batch \
    "$DOMAIN/compute/servers" \
    "{\"serverIds\":[\"${BARBICAN_INSTANCE2_ID}\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}" \
    "${BARBICAN_INSTANCE2_ID:-}" "${BARBICAN_INSTANCE2_NAME:-}" \
    "BARBICAN_INSTANCE2_ID" 1 \
    BARBICAN_INSTANCE2_ID BARBICAN_INSTANCE2_NAME
}

# 3. INT-CON-057 — SSL 로드밸런서 삭제 (AT-CON-BARB-010)
delete_barbican_load_balancer() {
  _cb_barbican_del_batch \
    "$DOMAIN/load-balancer/loadbalancers" \
    "{\"loadbalancerIds\":[\"${BARBICAN_LOAD_BALANCER_ID}\"]}" \
    "${BARBICAN_LOAD_BALANCER_ID:-}" "${BARBICAN_LB_NAME:-}" \
    "BARBICAN_LOAD_BALANCER_ID" 0 \
    BARBICAN_LOAD_BALANCER_ID BARBICAN_LB_NAME
}

# 4. INT-CON-057 — SSL 인증서 Secret 삭제 (AT-CON-BARB-011)
delete_barbican_secret() {
  _cb_barbican_del_batch \
    "$DOMAIN/key-manager/secret" \
    "{\"secretIds\":[\"${BARBICAN_SECRET_ID}\"]}" \
    "${BARBICAN_SECRET_ID:-}" "${BARBICAN_SECRET_NAME:-}" \
    "BARBICAN_SECRET_ID" 0 \
    BARBICAN_SECRET_ID BARBICAN_SECRET_NAME
}

# Barbican 삭제 시나리오: try_step · tee 로그 · ids 정리
delete_barbican_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_barbican_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"
  cb_step_log_open "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  if [[ ! -f "$IDS_FILE" ]]; then
    cb_delete_skip_no_ids "INT-CON-057" "$CB_DELETE_TITLE_BARBICAN" \
      "ids.contrabass.env 파일이 존재하지 않습니다." "Barbican 생성을 먼저 실행하세요."
    cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_BARBICAN" "$total" "$success" "$fail" "$skip"
    return 0
  fi

  if ! cb_ids_source_latest_section "$IDS_FILE" "${CB_IDS_SECTION_MARKER_BARBICAN}"; then
    cb_delete_skip_no_ids "INT-CON-057" "$CB_DELETE_TITLE_BARBICAN" \
      "ids에 Barbican 블록이 없습니다." "Barbican 생성을 먼저 실행하세요."
    cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_BARBICAN" "$total" "$success" "$fail" "$skip"
    return 0
  fi

  echo "▶ ${CB_BATCH_DELETE_RESOURCES:+[배치] }Barbican 리소스 삭제 실행 중 — cb_delete_barbican.sh"
  ui_divider thick
  echo ""
  _cb_barbican_delete_print_block_timestamps

  if ! _cb_barbican_preflight_load_balancer_for_delete; then
    cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_BARBICAN" \
      0 0 1 0 "로드밸런서 ACTIVE 미충족 — 삭제 시나리오 미실행"
    return 1
  fi

  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_try_step.inc.sh"
  if declare -F cb_tc_report_begin >/dev/null 2>&1; then
    cb_tc_report_begin barbican-delete || return $?
  fi

  # INT-CON-057 — try_step 실행 (순서·의존성 고정: VM → LB → Secret; preflight 통과 후에만 실행)
  try_step "INT-CON-057" "Barbican 인스턴스 1 삭제" delete_barbican_instance1
  try_step "INT-CON-057" "Barbican 인스턴스 2 삭제" delete_barbican_instance2
  try_step "INT-CON-057" "SSL 로드밸런서 삭제" delete_barbican_load_balancer
  try_step "INT-CON-057" "SSL 인증서 Secret 삭제" delete_barbican_secret

  cb_ids_cleanup_latest_section_if_empty "$IDS_FILE" "${CB_IDS_SECTION_MARKER_BARBICAN}"

  if declare -F cb_tc_report_finish >/dev/null 2>&1; then
    cb_tc_report_finish
  fi

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_BARBICAN" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"

  (( fail > 0 )) && return 1
  return 0
}

# 단독 실행 시 delete_barbican_resources 호출
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_barbican_resources "$@"
fi
