#!/bin/bash
# 시나리오 2 Biz-cluster post 검증 (배치 Job 및 스케줄)
# ids.env·TC_REPORT 경로는 biz_common_post_init_tc_report 에서만 로드

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/env.sh" 2>/dev/null || true
SCENARIO_NAME_DISPLAY="scen2. 배치 Job 및 스케줄 검증 (post-script)"

# kubectl 실행 래퍼 ( PATH 이슈 대응)
KUBECTL_BIN="$(command -v kubectl 2>/dev/null || true)"
if [[ -z "$KUBECTL_BIN" ]]; then
  echo "❌ kubectl 명령을 찾을 수 없습니다. PATH를 확인하세요."
  echo "❌ scen2. 배치 Job 및 스케줄 검증 Fail"
  exit 1
fi

# 입력/옵션 파싱
NAMESPACE="$1"
shift || true
CRONJOB_ARG=""; DAEMONSET_ARG=""; STATEFUL_LABEL_ARG=""; STATEFUL_NAME_ARG=""
SHARED_FILE_ARG=""; JOB_SUCCESS_ARG=""; JOB_FAIL_ARG=""; TC_REPORT_ENV_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --cronjob) CRONJOB_ARG="$2"; shift 2 ;;
    --daemonset) DAEMONSET_ARG="$2"; shift 2 ;;
    --stateful-label) STATEFUL_LABEL_ARG="$2"; shift 2 ;;
    --stateful-name) STATEFUL_NAME_ARG="$2"; shift 2 ;;
    --shared-file) SHARED_FILE_ARG="$2"; shift 2 ;;
    --job-success) JOB_SUCCESS_ARG="$2"; shift 2 ;;
    --job-fail) JOB_FAIL_ARG="$2"; shift 2 ;;
    --tc-report-environment|-e) TC_REPORT_ENV_ARG="$2"; shift 2 ;;
    *) shift ;;
  esac
done
_s2p_cli_target=0
[[ -n "$CRONJOB_ARG" || -n "$DAEMONSET_ARG" || -n "$STATEFUL_LABEL_ARG" \
  || -n "$STATEFUL_NAME_ARG" || -n "$JOB_SUCCESS_ARG" || -n "$JOB_FAIL_ARG" ]] \
  && _s2p_cli_target=1

# TC 리포트 경로 및 공통 (biz-common.sh)
# shellcheck source=/dev/null
source "$SCRIPT_DIR/biz-common.sh" 2>/dev/null || true
biz_common_post_init_tc_report 2
declare -F biz_common_set_run_stamp_from_tc_report_dir >/dev/null 2>&1 && biz_common_set_run_stamp_from_tc_report_dir
declare -F biz_common_ensure_ui >/dev/null 2>&1 && biz_common_ensure_ui

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

_s2p_any_fail=0
step_count=0
success_count=0
failure_count=0
skip_count=0
failed_steps=()
failed_http_codes=()
failed_messages=()
_s2p_any_fail=0
SCENARIO_STARTED_AT="$(date '+%Y-%m-%d %H:%M:%S')"
start_scenario_timer "$SCENARIO_NAME_DISPLAY"

biz_common_clear_screen
echo -e "\n📥 시나리오 2 배치 Job 및 스케줄 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 \
  && viola_tc_report_ensure_writable_raw_tsv scenario_2_post

# =============================================================================
# 출력·TC 단계 헬퍼
# =============================================================================

_s2p_phase_header() {
  vl_log_phase_header "$1"
}

_s2p_step_open() {
  vl_log_step_open "$1"
  [[ "${2:-1}" == "1" ]] && echo "  📄 GET 결과"
}

_s2p_kv() {
  biz_common_post_kv "$1" "$2" omit
}

_s2p_wait() {
  vl_log_wait "$1"
}

# PASS: ✅ PASS | INT | 제목  (AT 코드는 TC 리포트에만 기록)
_s2p_finish_pass() {
  local int_id="$1" title="$2"
  echo ""
  printf '  ✅ PASS | %s | %s\n' "$int_id" "$title"
}

_s2p_finish_fail() {
  local int_id="$1" title="$2" fail_msg="${3:-}"
  _s2p_any_fail=1
  echo ""
  if [[ -n "$fail_msg" ]]; then
    echo "  📄 실패 결과"
    _s2p_kv "message" "$fail_msg"
    echo ""
  fi
  printf '  ❌ FAIL | %s | %s\n' "$int_id" "$title"
}

_s2p_tc_finish() {
  local at="$1" int="$2" title="$3" ok="$4" fail_msg="$5"
  local step_label="[${at}] ${title}"
  if [[ "$ok" == "1" ]]; then
    biz_common_post_record_tc "$at" "1" "" "$step_label"
    _s2p_finish_pass "$int" "$title"
  else
    biz_common_post_record_tc "$at" "0" "$fail_msg" "$step_label"
    _s2p_finish_fail "$int" "$title" "$fail_msg"
  fi
  vl_log_phase_sep
}

_s2p_exit() {
  biz_common_post_exit "$SCENARIO_NAME_DISPLAY" "${1:-0}"
}

# Pod | 로그 표 출력 (PODS / POD_LOGS 배열 사용; 폭은 파드명·로그 내용 기준)
_s2p_print_pod_log_table() {
  local pod_w=3 log_w=2
  local i pod log_line len
  local -a norm_logs=()

  for i in "${!PODS[@]}"; do
    pod="${PODS[$i]}"
    len=${#pod}
    (( len > pod_w )) && pod_w=$len
    log_line=$(printf '%s' "${POD_LOGS[$i]:-}" | tr '\n' ' ' | sed 's/[[:space:]]*$//')
    [[ -z "$log_line" ]] && log_line="-"
    norm_logs+=("$log_line")
    len=${#log_line}
    (( len > log_w )) && log_w=$len
  done
  # 헤더 "Pod"(3) / "로그"(표시용 최소 폭) 보정
  (( pod_w < 3 )) && pod_w=3
  (( log_w < 4 )) && log_w=4

  printf '     %-*s  %s\n' "$pod_w" "Pod" "log"
  printf '     '
  printf '%*s' "$pod_w" '' | tr ' ' '-'
  printf '  '
  printf '%*s\n' "$log_w" '' | tr ' ' '-'
  if [[ ${#PODS[@]} -eq 0 ]]; then
    printf '     %-*s  %s\n' "$pod_w" "-" "-"
    return 0
  fi
  for i in "${!PODS[@]}"; do
    printf '     %-*s  %s\n' "$pod_w" "${PODS[$i]}" "${norm_logs[$i]}"
  done
}

# =============================================================================
# kubectl 조회 헬퍼
# =============================================================================

get_first_container() {
  local pod=$1; local ns=$2
  kubectl get pod "$pod" -n "$ns" -o jsonpath='{.spec.containers[0].name}' 2>/dev/null
}

get_first_cronjob() {
  local ns=$1
  kubectl get cronjob -n "$ns" --no-headers 2>/dev/null | awk '{print $1}' | head -n1
}

get_first_daemonset() {
  local ns=$1
  kubectl get daemonset -n "$ns" --no-headers 2>/dev/null | awk '{print $1}' | head -n1
}

get_first_statefulset() {
  local ns=$1
  kubectl get statefulset -n "$ns" --no-headers 2>/dev/null | awk '{print $1}' | head -n1
}

get_selector_from_statefulset() {
  local ns=$1; local ss=$2
  kubectl get statefulset "$ss" -n "$ns" -o jsonpath='{range .spec.selector.matchLabels}{@key}={@} {end}' 2>/dev/null | xargs
}

get_mount_path_from_pod() {
  local ns=$1; local pod=$2
  kubectl get pod "$pod" -n "$ns" -o jsonpath='{.spec.containers[0].volumeMounts[0].mountPath}' 2>/dev/null
}

count_nodes_without_noschedule_taint() {
  local count=0
  local names
  mapfile -t names < <(kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null)
  local n
  for n in "${names[@]}"; do
    [[ -z "$n" ]] && continue
    if kubectl get node "$n" -o jsonpath='{range .spec.taints[*]}{.effect}{"\n"}{end}' 2>/dev/null | grep -qx 'NoSchedule'; then
      continue
    fi
    ((count++)) || true
  done
  echo "$count"
}

collect_daemonset_owned_pods() {
  local ns=$1; local ds=$2
  local lines
  mapfile -t lines < <(kubectl get pods -n "$ns" -o jsonpath='{range .items[*]}{.metadata.name}{"|"}{range .metadata.ownerReferences[*]}{.kind}{":"}{.name}{";"}{end}{"\n"}{end}' 2>/dev/null)
  DS_PODS=()
  for line in "${lines[@]}"; do
    local pod_name=${line%%|*}
    local owners=${line#*|}
    if echo "$owners" | grep -q "DaemonSet:$ds"; then
      DS_PODS+=("$pod_name")
    fi
  done
}

collect_statefulset_owned_pods() {
  local ns=$1; local ss=$2
  local lines
  mapfile -t lines < <(kubectl get pods -n "$ns" -o jsonpath='{range .items[*]}{.metadata.name}{"|"}{range .metadata.ownerReferences[*]}{.kind}{":"}{.name}{";"}{end}{"\n"}{end}' 2>/dev/null)
  SS_PODS=()
  for line in "${lines[@]}"; do
    local pod_name=${line%%|*}
    local owners=${line#*|}
    if echo "$owners" | grep -q "StatefulSet:$ss"; then
      SS_PODS+=("$pod_name")
    fi
  done
}

find_recent_standalone_job_by_status() {
  local ns=$1; local status_field=$2; local cronjob_prefix=$3
  mapfile -t JOB_CANDIDATES < <(kubectl get jobs -n "$ns" --sort-by=.metadata.creationTimestamp -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null)
  for (( idx=${#JOB_CANDIDATES[@]}-1; idx>=0; idx-- )); do
    local jname="${JOB_CANDIDATES[$idx]}"
    [[ -z "$jname" ]] && continue
    local owners
    owners=$(kubectl get job "$jname" -n "$ns" -o jsonpath='{range .metadata.ownerReferences[*]}{.kind}{"\n"}{end}' 2>/dev/null)
    if echo "$owners" | grep -q "CronJob"; then
      continue
    fi
    if [[ -n "$cronjob_prefix" && "$jname" == ${cronjob_prefix}* ]]; then
      continue
    fi
    local cnt
    if [[ "$status_field" == "succeeded" ]]; then
      cnt=$(kubectl get job "$jname" -n "$ns" -o jsonpath='{.status.succeeded}' 2>/dev/null)
    else
      cnt=$(kubectl get job "$jname" -n "$ns" -o jsonpath='{.status.failed}' 2>/dev/null)
    fi
    if [[ -n "$cnt" && "$cnt" != "0" ]]; then
      echo "$jname"; return 0
    fi
  done
  return 1
}

collect_cronjob_pods() {
  local ns=$1; local cronjob_name=$2
  mapfile -t JOBS < <(kubectl get jobs -n "$ns" --no-headers 2>/dev/null | grep "^$cronjob_name" | awk '{print $1}')
  PODS=()
  for job in "${JOBS[@]}"; do
    mapfile -t pods_for_job < <(kubectl get pods -n "$ns" --no-headers 2>/dev/null | grep "^$job" | awk '{print $1}')
    PODS+=("${pods_for_job[@]}")
  done
  POD_COUNT=${#PODS[@]}
}

collect_job_pods() {
  local ns=$1; local job_name=$2
  mapfile -t PODS < <(kubectl get pods -n "$ns" -l job-name="$job_name" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null)
  POD_COUNT=${#PODS[@]}
}

# Pod 로그 수집 + 기대 문자열 매칭 카운트 (출력은 별도 표)
collect_pod_logs_match() {
  local ns=$1; local expected_msg=${2:-"Hello World"}
  LOG_OK_COUNT=0
  POD_LOGS=()
  local pod container_name pod_log
  for pod in "${PODS[@]}"; do
    container_name=$(get_first_container "$pod" "$ns")
    pod_log=$(kubectl logs "$pod" -n "$ns" -c "$container_name" 2>/dev/null || sudo kubectl logs "$pod" -n "$ns" 2>/dev/null)
    POD_LOGS+=("$pod_log")
    if echo "$pod_log" | grep -q "$expected_msg"; then
      ((LOG_OK_COUNT++)) || true
    fi
  done
}

# =============================================================================
# 검증 대상 리소스 결정
# =============================================================================

_s2p_has_create_run=0
biz_common_post_has_create_run 2 && _s2p_has_create_run=1
if [[ "$_s2p_has_create_run" -eq 0 && "$_s2p_cli_target" -eq 0 ]]; then
  echo "  📄 검증 대상"
  biz_common_post_kv "namespace" "$NAMESPACE"
  biz_common_post_kv "cronJob" ""
  biz_common_post_abort "검증 대상 리소스를 확인할 수 없습니다." \
    "해당 시나리오의 리소스 생성을 먼저 실행하세요."
fi

if [[ "$_s2p_has_create_run" -eq 1 ]]; then
  CRONJOB_NAME="${CRONJOB_ARG:-${CRONJOB_NAME:-}}"
  DAEMONSET_NAME="${DAEMONSET_ARG:-${DAEMONSET_NAME:-}}"
  JOB_SUCCESS_NAME="${JOB_SUCCESS_ARG:-${JOB1_NAME:-}}"
  JOB_FAIL_NAME="${JOB_FAIL_ARG:-${JOB2_NAME:-}}"
  if [[ -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
    [[ -z "$CRONJOB_NAME" ]] && CRONJOB_NAME="${RESOURCE_PREFIX_NAME}-cronjob"
    [[ -z "$DAEMONSET_NAME" ]] && DAEMONSET_NAME="${RESOURCE_PREFIX_NAME}-daemonset"
    [[ -z "$JOB_SUCCESS_NAME" ]] && JOB_SUCCESS_NAME="${RESOURCE_PREFIX_NAME}-job-success"
    [[ -z "$JOB_FAIL_NAME" ]] && JOB_FAIL_NAME="${RESOURCE_PREFIX_NAME}-job-fail"
  fi
else
  CRONJOB_NAME="$CRONJOB_ARG"
  DAEMONSET_NAME="$DAEMONSET_ARG"
  JOB_SUCCESS_NAME="$JOB_SUCCESS_ARG"
  JOB_FAIL_NAME="$JOB_FAIL_ARG"
fi

if [[ -n "$STATEFUL_NAME_ARG" ]]; then
  SS_NAME="$STATEFUL_NAME_ARG"
elif [[ -n "$STATEFUL_LABEL_ARG" ]]; then
  SS_NAME=$(kubectl get statefulset -n "$NAMESPACE" -l "$STATEFUL_LABEL_ARG" \
    --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}' 2>/dev/null)
elif [[ "$_s2p_has_create_run" -eq 1 && -n "${STATEFULSET_NAME:-}" ]]; then
  SS_NAME="$STATEFULSET_NAME"
elif [[ "$_s2p_has_create_run" -eq 1 && -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
  SS_NAME="${RESOURCE_PREFIX_NAME}-statefulset"
else
  SS_NAME=""
fi

echo "  📄 검증 대상"
_s2p_kv "namespace" "$NAMESPACE"
_s2p_kv "cronJob" "${CRONJOB_NAME:--}"
echo ""

# =============================================================================
# 1. (INT-VLA-024) Job 실행 및 Job Pod 동작 확인 — AT-VLA-S02-005
# =============================================================================

_s2p_phase_header "1. (INT-VLA-024) Job 실행 및 Job Pod 동작 확인"
_s2p_step_open "1-1. CronJob 실행 결과 확인 (SCRIPT)"

step1_ok=0
step1_fail_msg="CronJob Pod 로그 검증 실패"

if [[ -z "$CRONJOB_NAME" ]]; then
  _s2p_kv "cronJob" "-"
  step1_fail_msg="대상 CronJob 없음"
else
  collect_cronjob_pods "$NAMESPACE" "$CRONJOB_NAME"
  collect_pod_logs_match "$NAMESPACE" "Hello from cronjob"
  _s2p_print_pod_log_table
  if [[ $POD_COUNT -gt 0 && $LOG_OK_COUNT -eq $POD_COUNT ]]; then
    step1_ok=1
  elif [[ $POD_COUNT -eq 0 ]]; then
    step1_fail_msg="CronJob Pod 없음"
  else
    step1_fail_msg="CronJob Pod 로그 검증 실패 (matched=$LOG_OK_COUNT / total=$POD_COUNT)"
  fi
fi
_s2p_tc_finish "AT-VLA-S02-005" "INT-VLA-024" "Job 실행 및 Job Pod 동작 확인" "$step1_ok" "$step1_fail_msg"

# =============================================================================
# 2. (INT-VLA-025) Job 단독 생성 및 정상 실행 — AT-VLA-S02-009
# =============================================================================

_s2p_phase_header "2. (INT-VLA-025) Job 단독 생성 및 정상 실행"
_s2p_step_open "2-1. Job 실행 결과 확인 (SCRIPT)"

if [[ -z "$JOB_SUCCESS_NAME" && "$_s2p_has_create_run" -eq 1 ]]; then
  JOB_SUCCESS_NAME=$(find_recent_standalone_job_by_status "$NAMESPACE" "succeeded" "$CRONJOB_NAME")
fi

step2_ok=0
step2_fail_msg="정상 Job Pod 로그 검증 실패"
if [[ -z "$JOB_SUCCESS_NAME" ]]; then
  _s2p_kv "pod" "-"
  _s2p_kv "log" "-"
  step2_fail_msg="성공 Job 없음"
else
  collect_job_pods "$NAMESPACE" "$JOB_SUCCESS_NAME"
  collect_pod_logs_match "$NAMESPACE" "Hello from the job-success"
  _disp_pod="${PODS[0]:--}"
  _disp_log=$(printf '%s' "${POD_LOGS[0]:-}" | tr '\n' ' ' | sed 's/[[:space:]]*$//')
  [[ -z "$_disp_log" ]] && _disp_log="-"
  _s2p_kv "pod" "$_disp_pod"
  _s2p_kv "log" "$_disp_log"
  if [[ $POD_COUNT -gt 0 && $LOG_OK_COUNT -eq $POD_COUNT ]]; then
    step2_ok=1
  else
    step2_fail_msg="정상 Job Pod 로그 검증 실패 (matched=$LOG_OK_COUNT / total=$POD_COUNT)"
  fi
fi
_s2p_tc_finish "AT-VLA-S02-009" "INT-VLA-025" "Job 단독 생성 및 정상 실행" "$step2_ok" "$step2_fail_msg"

# =============================================================================
# 3. (INT-VLA-026) Job 단독 생성 및 실행 실패 확인 — AT-VLA-S02-013
# =============================================================================

_s2p_phase_header "3. (INT-VLA-026) Job 단독 생성 및 실행 실패 확인"
_s2p_step_open "3-1. Job 실패 상태 확인 (SCRIPT)"

if [[ -z "$JOB_FAIL_NAME" && "$_s2p_has_create_run" -eq 1 ]]; then
  JOB_FAIL_NAME=$(find_recent_standalone_job_by_status "$NAMESPACE" "failed" "$CRONJOB_NAME")
fi

step3_ok=0
step3_fail_msg="오류 동작 Job 검증 실패"
JOB_FAILED_COUNT=""
if [[ -z "$JOB_FAIL_NAME" ]]; then
  _s2p_kv "pod" "-"
  _s2p_kv "log" "-"
  _s2p_kv "expectedMessage" "미출력"
  step3_fail_msg="실패 Job 없음"
else
  collect_job_pods "$NAMESPACE" "$JOB_FAIL_NAME"
  collect_pod_logs_match "$NAMESPACE" "DO_NOT_EXPECT_ANY_MATCH_____"
  JOB_FAILED_COUNT=$(kubectl get job "$JOB_FAIL_NAME" -n "$NAMESPACE" -o jsonpath='{.status.failed}' 2>/dev/null)
  _disp_pod="${PODS[0]:--}"
  _disp_log=$(printf '%s' "${POD_LOGS[0]:-}" | tr '\n' ' ' | sed 's/[[:space:]]*$//')
  [[ -z "$_disp_log" ]] && _disp_log="-"
  _s2p_kv "pod" "$_disp_pod"
  _s2p_kv "log" "$_disp_log"
  _s2p_kv "expectedMessage" "미출력"
  if [[ $POD_COUNT -gt 0 && $LOG_OK_COUNT -eq 0 && -n "$JOB_FAILED_COUNT" && "$JOB_FAILED_COUNT" != "0" ]]; then
    step3_ok=1
  else
    step3_fail_msg="오류 동작 Job 검증 실패 (log.matched=$LOG_OK_COUNT / total=$POD_COUNT, failed=${JOB_FAILED_COUNT:-0})"
  fi
fi
_s2p_tc_finish "AT-VLA-S02-013" "INT-VLA-026" "Job 단독 생성 및 실행 실패 확인" "$step3_ok" "$step3_fail_msg"

# =============================================================================
# 4. (INT-VLA-027) DaemonSet 생성 및 수정 — AT-VLA-S02-017
# =============================================================================

_s2p_phase_header "4. (INT-VLA-027) DaemonSet 생성 및 수정"

step4_ok=0
step4_fail_msg="DaemonSet 검증 실패"
count_ok=0
log_ok=0
SCHEDULABLE_NODE_COUNT=""
DS_POD_COUNT=0
DESIRED_COUNT=""; CURRENT_COUNT=""; READY_COUNT=""

_s2p_step_open "4-1. DaemonSet 배포 상태 확인 (SCRIPT)"
if [[ -z "$DAEMONSET_NAME" ]]; then
  _s2p_kv "daemonSet" "-"
  step4_fail_msg="대상 DaemonSet 없음"
else
  collect_daemonset_owned_pods "$NAMESPACE" "$DAEMONSET_NAME"
  DS_POD_COUNT=${#DS_PODS[@]}
  SCHEDULABLE_NODE_COUNT=$(count_nodes_without_noschedule_taint)
  READY_COUNT=$(kubectl get daemonset "$DAEMONSET_NAME" -n "$NAMESPACE" -o jsonpath='{.status.numberReady}' 2>/dev/null)
  DESIRED_COUNT=$(kubectl get daemonset "$DAEMONSET_NAME" -n "$NAMESPACE" -o jsonpath='{.status.desiredNumberScheduled}' 2>/dev/null)
  CURRENT_COUNT=$(kubectl get daemonset "$DAEMONSET_NAME" -n "$NAMESPACE" -o jsonpath='{.status.currentNumberScheduled}' 2>/dev/null)

  _s2p_kv "daemonSet" "$DAEMONSET_NAME"
  _s2p_kv "noScheduleFreeNodes" "$SCHEDULABLE_NODE_COUNT"
  _s2p_kv "ownedPods" "$DS_POD_COUNT"
  _s2p_kv "desired" "${DESIRED_COUNT:--}"
  _s2p_kv "current" "${CURRENT_COUNT:--}"
  _s2p_kv "ready" "${READY_COUNT:--}"

  if [[ -n "$DESIRED_COUNT" && -n "$CURRENT_COUNT" && -n "$READY_COUNT" && -n "$SCHEDULABLE_NODE_COUNT" ]] \
     && [[ "$SCHEDULABLE_NODE_COUNT" -eq "$DS_POD_COUNT" ]] \
     && [[ "$DESIRED_COUNT" -eq "$SCHEDULABLE_NODE_COUNT" && "$DESIRED_COUNT" -eq "$CURRENT_COUNT" && "$CURRENT_COUNT" -eq "$READY_COUNT" ]]; then
    count_ok=1
  else
    step4_fail_msg="DaemonSet 노드/Pod 수 불일치 (nodes=$SCHEDULABLE_NODE_COUNT, pods=$DS_POD_COUNT, desired=$DESIRED_COUNT, current=$CURRENT_COUNT, ready=$READY_COUNT)"
  fi
fi

_s2p_step_open "4-2. DaemonSet Pod 로그 확인 (SCRIPT)"
if [[ -z "$DAEMONSET_NAME" ]]; then
  _s2p_kv "daemonSet" "-"
else
  PODS=("${DS_PODS[@]}")
  POD_COUNT=${#DS_PODS[@]}
  collect_pod_logs_match "$NAMESPACE" "Hello from the daemonset"
  _s2p_print_pod_log_table
  if [[ $POD_COUNT -gt 0 && $LOG_OK_COUNT -eq $POD_COUNT ]]; then
    log_ok=1
  else
    [[ "$count_ok" == "1" ]] && step4_fail_msg="DaemonSet Pod 로그 검증 실패 (matched=$LOG_OK_COUNT / total=$POD_COUNT)"
  fi
fi

if [[ "$count_ok" == "1" && "$log_ok" == "1" ]]; then
  step4_ok=1
fi
_s2p_tc_finish "AT-VLA-S02-017" "INT-VLA-027" "DaemonSet 생성 및 수정" "$step4_ok" "$step4_fail_msg"

# =============================================================================
# 5. (INT-VLA-030) StatefulSet 데이터 유지 확인 — AT-VLA-S02-024
# =============================================================================

_s2p_phase_header "5. (INT-VLA-030) StatefulSet 데이터 유지 확인"

step5_ok=0
step5_fail_msg="PV/PVC 데이터 불일치"
test_txt1=""
test_txt2=""
POD1=""
SHARED_PATH=""
SS_PODS=()

_s2p_step_open "5-1. Pod 삭제 전 데이터 확인 (SCRIPT)"
if [[ -z "$SS_NAME" ]]; then
  _s2p_kv "statefulSet" "-"
  step5_fail_msg="StatefulSet 없음"
else
  collect_statefulset_owned_pods "$NAMESPACE" "$SS_NAME"
  if [[ ${#SS_PODS[@]} -lt 2 ]]; then
    _s2p_kv "statefulSet" "$SS_NAME"
    _s2p_kv "podCount" "${#SS_PODS[@]}"
    step5_fail_msg="StatefulSet Pod 2개 미만"
  else
    POD1=${SS_PODS[0]}
    if [[ -n "$SHARED_FILE_ARG" ]]; then
      SHARED_PATH="$SHARED_FILE_ARG"
    else
      MOUNT_PATH=$(get_mount_path_from_pod "$NAMESPACE" "$POD1")
      SHARED_PATH="${MOUNT_PATH%/}/test.txt"
    fi
    test_txt1=$(kubectl exec -n "$NAMESPACE" "$POD1" -- cat "$SHARED_PATH" 2>/dev/null)
    _s2p_kv "statefulSet" "$SS_NAME"
    _s2p_kv "pod" "$POD1"
    _s2p_kv "content" "${test_txt1:--}"
    if [[ -z "$test_txt1" ]]; then
      step5_fail_msg="삭제 전 공유 파일 내용 없음"
    fi
  fi
fi

_s2p_step_open "5-2. Pod 재생성 후 데이터 확인 (SCRIPT)" 0
if [[ -z "$SS_NAME" || ${#SS_PODS[@]} -lt 2 || -z "$POD1" ]]; then
  echo "  📄 GET 결과"
  _s2p_kv "pod" "${POD1:--}"
  _s2p_kv "content" "-"
  _s2p_kv "data.match" "FAIL"
else
  _s2p_wait "기존 Pod 삭제 후 재생성 대기 중... (최대 15초)"
  kubectl delete pod "$POD1" -n "$NAMESPACE" &>/dev/null || true
  sleep 15
  test_txt2=$(kubectl exec -n "$NAMESPACE" "$POD1" -- cat "$SHARED_PATH" 2>/dev/null)
  echo ""
  echo "  📄 GET 결과"
  _s2p_kv "pod" "$POD1"
  _s2p_kv "content" "${test_txt2:--}"
  if [[ -n "$test_txt1" && "$test_txt1" == "$test_txt2" ]]; then
    _s2p_kv "data.match" "PASS"
    step5_ok=1
  else
    _s2p_kv "data.match" "FAIL"
  fi
fi
_s2p_tc_finish "AT-VLA-S02-024" "INT-VLA-030" "StatefulSet 데이터 유지 확인" "$step5_ok" "$step5_fail_msg"

_s2p_exit "$_s2p_any_fail"
