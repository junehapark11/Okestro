#!/bin/bash

# 로깅 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true
TIMESTAMP_INSTANCE="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
SCENARIO_NAME_DISPLAY="scen2. 배치 잡 및 스케줄 검증 (post-script)"
LOG_DIR_EFFECTIVE="${LOG_POST_DIR:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/vl-post-scripts}"
LOG_FILE_PATH="$([[ "$LOG_DIR_EFFECTIVE" = /* ]] && echo "${LOG_DIR_EFFECTIVE}" || echo "$PROJECT_ROOT/${LOG_DIR_EFFECTIVE}")/scenario_2_post_${TIMESTAMP_INSTANCE}.log"
if command -v init_logging >/dev/null 2>&1; then
  init_logging "$LOG_FILE_PATH" "$SCENARIO_NAME_DISPLAY"
  trap 'end_logging' EXIT
fi

# kubectl 실행 래퍼 ( PATH 이슈 대응)
KUBECTL_BIN="$(command -v kubectl 2>/dev/null || true)"
if [[ -z "$KUBECTL_BIN" ]]; then
  echo "❌ kubectl 명령을 찾을 수 없습니다. PATH를 확인하세요."
  echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"
  exit 1
fi
# 입력/옵션 파싱
NAMESPACE="$1"
shift || true
CRONJOB_ARG=""; DAEMONSET_ARG=""; STATEFUL_LABEL_ARG=""; STATEFUL_NAME_ARG=""; SHARED_FILE_ARG=""; JOB_SUCCESS_ARG=""; JOB_FAIL_ARG=""; TC_REPORT_ENV_ARG=""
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
if [[ -z "$NAMESPACE" ]]; then
  echo "사용법: $0 <NAMESPACE> [--cronjob NAME] [--job-success NAME] [--job-fail NAME] [--daemonset NAME] [--stateful-label app=VAL | --stateful-name NAME] [--shared-file /mount/path/test.txt] [--tc-report-environment|-e \"망이름\"]"
  echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"
  exit 1
fi

# TC 리포트 경로 및 공통 — 본 검증(kubectl 조회 등) 전 실행 환경(망) 입력
if [[ -f "$PROJECT_ROOT/config/ids/ids.env" ]]; then
  # shellcheck source=/dev/null
  source "$PROJECT_ROOT/config/ids/ids.env"
fi
if [[ -n "${TC_REPORT_ENV_ARG:-}" ]]; then
  export TC_REPORT_ENVIRONMENT="$TC_REPORT_ENV_ARG"
  export TC_REPORT_POST_ENV_FROM_CLI=1
fi
if [[ -z "${TC_REPORT_ENVIRONMENT:-}" && -n "${VIOLA_TC_REPORT_ENVIRONMENT:-}" ]]; then
  export TC_REPORT_ENVIRONMENT="$VIOLA_TC_REPORT_ENVIRONMENT"
fi
if [[ -n "${VIOLA_TC_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_TC_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S2_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S2_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S7_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S7_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S6_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S6_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S5_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S5_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S4_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S4_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S3_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S3_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S1_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S1_REPORT_RAW_TSV"
fi
_REPO_ROOT="$(cd "$PROJECT_ROOT/../.." && pwd)"
# shellcheck source=/dev/null
source "$_REPO_ROOT/lib/report/tc_report.sh" 2>/dev/null || true
unset _REPO_ROOT
declare -F tc_report_apply_pinned_run_dir_from_env >/dev/null 2>&1 && tc_report_apply_pinned_run_dir_from_env
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/report/viola_tc_id_map.sh" 2>/dev/null || true
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/report/viola_tc_report_hooks.sh" 2>/dev/null || true
if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_prompt_run_network_post >/dev/null 2>&1; then
  tc_report_prompt_run_network_post
fi

TERM="${TERM:-xterm}" clear 2>/dev/null || true
echo -e "\n📥 시나리오 2 배치 잡 및 스케줄 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 && viola_tc_report_ensure_writable_raw_tsv scenario_2_post

# 유틸 함수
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

# DaemonSet selector 추출
get_selector_from_daemonset() {
  local ns=$1; local ds=$2
   kubectl get daemonset "$ds" -n "$ns" -o jsonpath='{range .spec.selector.matchLabels}{@key}={@} {end}' 2>/dev/null | xargs
}

# NoSchedule taint가 없는 노드 수 (라벨이 아닌 spec.taints 기준; --show-labels에는 taint 미표시)
count_nodes_without_noschedule_taint() {
  local count=0
  local names
  mapfile -t names < <( kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null )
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

# DaemonSet 소유 파드만 수집
collect_daemonset_owned_pods() {
  local ns=$1; local ds=$2
  local lines
  mapfile -t lines < <( kubectl get pods -n "$ns" -o jsonpath='{range .items[*]}{.metadata.name}{"|"}{range .metadata.ownerReferences[*]}{.kind}{":"}{.name}{";"}{end}{"\n"}{end}' 2>/dev/null)
  DS_PODS=()
  for line in "${lines[@]}"; do
    local pod_name=${line%%|*}
    local owners=${line#*|}
    if echo "$owners" | grep -q "DaemonSet:$ds"; then
      DS_PODS+=("$pod_name")
    fi
  done
}

# StatefulSet 소유 파드만 수집
collect_statefulset_owned_pods() {
  local ns=$1; local ss=$2
  local lines
  mapfile -t lines < <( kubectl get pods -n "$ns" -o jsonpath='{range .items[*]}{.metadata.name}{"|"}{range .metadata.ownerReferences[*]}{.kind}{":"}{.name}{";"}{end}{"\n"}{end}' 2>/dev/null)
  SS_PODS=()
  for line in "${lines[@]}"; do
    local pod_name=${line%%|*}
    local owners=${line#*|}
    if echo "$owners" | grep -q "StatefulSet:$ss"; then
      SS_PODS+=("$pod_name")
    fi
  done
}

# 유틸: 특정 Job의 첫 번째 Pod 이름 조회
get_first_pod_of_job() {
  local ns=$1; local job_name=$2
   kubectl get pods -n "$ns" -l job-name="$job_name" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null
}

# 유틸: 상태 기준 Job 자동 탐색 (최신순)
find_recent_job_by_status() {
  local ns=$1; local status_field=$2  # succeeded | failed
  mapfile -t JOB_CANDIDATES < <( kubectl get jobs -n "$ns" --sort-by=.metadata.creationTimestamp -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null)
  for (( idx=${#JOB_CANDIDATES[@]}-1; idx>=0; idx-- )); do
    local jname="${JOB_CANDIDATES[$idx]}"
    [[ -z "$jname" ]] && continue
    local cnt
    if [[ "$status_field" == "succeeded" ]]; then
      cnt=$( kubectl get job "$jname" -n "$ns" -o jsonpath='{.status.succeeded}' 2>/dev/null)
    else
      cnt=$( kubectl get job "$jname" -n "$ns" -o jsonpath='{.status.failed}' 2>/dev/null)
    fi
    [[ -n "$cnt" && "$cnt" != "0" ]] && { echo "$jname"; return 0; }
  done
  return 1
}

# 유틸: CronJob이 아닌(스탠드얼론) Job만 찾기
find_recent_standalone_job_by_status() {
  local ns=$1; local status_field=$2; local cronjob_prefix=$3
  mapfile -t JOB_CANDIDATES < <( kubectl get jobs -n "$ns" --sort-by=.metadata.creationTimestamp -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null)
  for (( idx=${#JOB_CANDIDATES[@]}-1; idx>=0; idx-- )); do
    local jname="${JOB_CANDIDATES[$idx]}"
    [[ -z "$jname" ]] && continue
    # CronJob이 오너인 Job 제외 및 CronJob prefix 제외
    local owners
    owners=$( kubectl get job "$jname" -n "$ns" -o jsonpath='{range .metadata.ownerReferences[*]}{.kind}{"\n"}{end}' 2>/dev/null)
    if echo "$owners" | grep -q "CronJob"; then
      continue
    fi
    if [[ -n "$cronjob_prefix" && "$jname" == ${cronjob_prefix}* ]]; then
      continue
    fi
    # 상태 매칭
    local cnt
    if [[ "$status_field" == "succeeded" ]]; then
      cnt=$( kubectl get job "$jname" -n "$ns" -o jsonpath='{.status.succeeded}' 2>/dev/null)
    else
      cnt=$( kubectl get job "$jname" -n "$ns" -o jsonpath='{.status.failed}' 2>/dev/null)
    fi
    if [[ -n "$cnt" && "$cnt" != "0" ]]; then
      echo "$jname"; return 0
    fi
  done
  return 1
}

# 공통 함수: CronJob이 생성한 Job/Pod 수집
collect_cronjob_pods() {
  local ns=$1; local cronjob_name=$2
  mapfile -t JOBS < <( kubectl get jobs -n "$ns" --no-headers 2>/dev/null | grep "^$cronjob_name" | awk '{print $1}')
  PODS=()
  for job in "${JOBS[@]}"; do
    mapfile -t pods_for_job < <( kubectl get pods -n "$ns" --no-headers 2>/dev/null | grep "^$job" | awk '{print $1}')
    PODS+=("${pods_for_job[@]}")
  done
  POD_COUNT=${#PODS[@]}
}

# 공통 함수: 특정 Job의 Pod 수집
collect_job_pods() {
  local ns=$1; local job_name=$2
  mapfile -t PODS < <( kubectl get pods -n "$ns" -l job-name="$job_name" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null)
  POD_COUNT=${#PODS[@]}
}

# 공통 함수: Pod 로그 출력 및 기대 문자열 포함 여부 카운트
print_cronjob_pod_logs() {
  local ns=$1; local expected_msg=${2:-"Hello World"}
  LOG_OK_COUNT=0
  for pod in "${PODS[@]}"; do
    local container_name
    container_name=$(get_first_container "$pod" "$ns")
    local pod_log
    pod_log=$( kubectl logs "$pod" -n "$ns" -c "$container_name" 2>/dev/null || sudo kubectl logs "$pod" -n "$ns" 2>/dev/null)
    echo "+++++ 로그 시작: $pod (container: ${container_name:-default}) +++++"
    echo "$pod_log"
    echo "+++++ 로그 종료: $pod +++++"
    echo ""
    if echo "$pod_log" | grep -q "$expected_msg"; then
      ((LOG_OK_COUNT++))
    fi
  done
}

# 대상 리소스 결정
CRONJOB_NAME=${CRONJOB_ARG:-$(get_first_cronjob "$NAMESPACE")}
if [[ -z "$CRONJOB_NAME" ]]; then
  echo "❌ 대상 CronJob을 찾지 못했습니다. --cronjob NAME 으로 지정하세요."
  viola_tc_report_append_post "AT-VLA-S02-005" "FAIL" "대상 CronJob 없음"
  echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"; exit 1
fi

echo "---------------------------------------------------------------------"
echo -e "\n📋 1.(INT-VLA-024) Job 실행 및 Job 프로세스 진행한 pod 확인"

echo "- 네임스페이스: $NAMESPACE"
echo "- CronJob 이름: $CRONJOB_NAME"
echo ""

collect_cronjob_pods "$NAMESPACE" "$CRONJOB_NAME"
print_cronjob_pod_logs "$NAMESPACE" "Hello from cronjob"

if [[ $LOG_OK_COUNT -eq $POD_COUNT && $POD_COUNT -gt 0 ]]; then
  echo "✅ 모든 Pod 로그에 'Hello from cronjo' 메시지 존재!"
  echo "✅ (INT-VLA-024) Job 실행 및 Job 프로세스 진행한 pod 확인 : PASS"
  viola_tc_report_append_post "AT-VLA-S02-005" "PASS" ""
elif [[ $POD_COUNT -eq 0 ]]; then
  echo "ℹ️ 아직 생성된 Pod가 없습니다."
else
  echo "❌ 일부 Pod 로그에 정상 메시지가 없습니다. (정상:$LOG_OK_COUNT / 전체:$POD_COUNT)"
  echo "❌ (INT-VLA-024) Job 실행 및 Job 프로세스 진행한 pod 확인 : FAIL"
  viola_tc_report_append_post "AT-VLA-S02-005" "FAIL" "CronJob Pod 로그 검증 실패 (정상:$LOG_OK_COUNT / 전체:$POD_COUNT)"
  echo ""
  echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"
  exit 1
fi

echo "---------------------------------------------------------------------"

echo -e "\n📋 2.(INT-VLA-025) job 단독 생성 및 실행 - 정상동작"

# 이미 생성된 성공 Job 확인 및 로그 검증 (CronJob 소유 제외)
JOB_SUCCESS_NAME="${JOB_SUCCESS_ARG}"
if [[ -z "$JOB_SUCCESS_NAME" ]]; then
  JOB_SUCCESS_NAME=$(find_recent_standalone_job_by_status "$NAMESPACE" "succeeded" "$CRONJOB_NAME")
fi

if [[ -z "$JOB_SUCCESS_NAME" ]]; then
  echo "❌ 성공 상태의 기존 Job을 찾지 못했습니다. (--job-success NAME 으로 지정 가능)"
  echo "❌ (INT-VLA-025) job 단독 생성 및 실행 - 정상동작 : FAIL"
  viola_tc_report_append_post "AT-VLA-S02-009" "FAIL" "성공 Job 없음"
  echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"; exit 1
fi

collect_job_pods "$NAMESPACE" "$JOB_SUCCESS_NAME"
OLD_PODS=("${PODS[@]}"); OLD_POD_COUNT=$POD_COUNT
print_cronjob_pod_logs "$NAMESPACE" "Hello from the kubernetes"
if [[ $POD_COUNT -gt 0 && $LOG_OK_COUNT -eq $POD_COUNT ]]; then
  echo "✅ Pod 로그에 'Hello from the kubernetes' 메시지 존재!"
  echo "✅ (INT-VLA-025) job 단독 생성 및 실행 - 정상동작 : PASS"
  viola_tc_report_append_post "AT-VLA-S02-009" "PASS" ""
else
  echo "❌ (INT-VLA-025) job 단독 생성 및 실행 - 정상동작 : FAIL (정상:$LOG_OK_COUNT / 전체:$POD_COUNT)"
  viola_tc_report_append_post "AT-VLA-S02-009" "FAIL" "정상 Job Pod 로그 검증 실패"
  echo ""
  echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"; exit 1
fi
PODS=("${OLD_PODS[@]}"); POD_COUNT=$OLD_POD_COUNT

echo "---------------------------------------------------------------------"

echo -e "\n📋 3.(INT-VLA-026) job 단독 생성 및 실행 - 실패"

# 이미 생성된 실패 Job 확인 및 로그 검증 (CronJob 소유 제외)
JOB_FAIL_NAME="${JOB_FAIL_ARG}"
if [[ -z "$JOB_FAIL_NAME" ]]; then
  JOB_FAIL_NAME=$(find_recent_standalone_job_by_status "$NAMESPACE" "failed" "$CRONJOB_NAME")
fi

if [[ -z "$JOB_FAIL_NAME" ]]; then
  echo "❌ 실패 상태의 기존 Job을 찾지 못했습니다. (--job-fail NAME 으로 지정 가능)"
  echo "❌ (INT-VLA-026) job 단독 생성 및 실행 - 실패 : FAIL"
  viola_tc_report_append_post "AT-VLA-S02-013" "FAIL" "실패 Job 없음"
  echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"; exit 1
fi

collect_job_pods "$NAMESPACE" "$JOB_FAIL_NAME"
OLD_PODS=("${PODS[@]}"); OLD_POD_COUNT=$POD_COUNT
print_cronjob_pod_logs "$NAMESPACE" "DO_NOT_EXPECT_ANY_MATCH_____"

# 판정: 모든 파드 로그에서 기대 문자열이 없어야 하며, Job 상태는 Failed여야 함
JOB_FAILED_COUNT=$( kubectl get job "$JOB_FAIL_NAME" -n "$NAMESPACE" -o jsonpath='{.status.failed}' 2>/dev/null)
if [[ $POD_COUNT -gt 0 && $LOG_OK_COUNT -eq 0 && -n "$JOB_FAILED_COUNT" && "$JOB_FAILED_COUNT" != "0" ]]; then
  echo "✅ Pod 로그에 정상 메시지 미존재 및 Job 실패 상태 확인!"
  echo "✅ (INT-VLA-026) job 단독 생성 및 실행 - 실패 : PASS"
  viola_tc_report_append_post "AT-VLA-S02-013" "PASS" ""
else
  echo "❌ (INT-VLA-026) job 단독 생성 및 실행 - 실패 : FAIL (로그매치:$LOG_OK_COUNT / 전체:$POD_COUNT, failed=${JOB_FAILED_COUNT:-0})"
  viola_tc_report_append_post "AT-VLA-S02-013" "FAIL" "오류 동작 Job 검증 실패"
  echo ""
  echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"; exit 1
fi
PODS=("${OLD_PODS[@]}"); POD_COUNT=$OLD_POD_COUNT

echo "---------------------------------------------------------------------"
echo -e "\n📋 4. (INT-VLA-027) DaemonSet 생성 및 수정"

# DaemonSet 대상 결정
DAEMONSET_NAME=${DAEMONSET_ARG:-$(get_first_daemonset "$NAMESPACE")}
if [[ -z "$DAEMONSET_NAME" ]]; then
  echo "❌ 대상 DaemonSet을 찾지 못했습니다. --daemonset NAME 으로 지정하세요."
  viola_tc_report_append_post "AT-VLA-S02-017" "FAIL" "대상 DaemonSet 없음"
  echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"; exit 1
fi

# DaemonSet 소유 파드 수집 (개수 비교·로그 검증 공통)
collect_daemonset_owned_pods "$NAMESPACE" "$DAEMONSET_NAME"
DS_POD_COUNT=${#DS_PODS[@]}

echo "Daemonsets & Nodes 확인"
echo "++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
 kubectl get daemonsets -n "$NAMESPACE" || true
echo ""
 kubectl get nodes -o wide -n "$NAMESPACE" || true
echo ""
echo "(참고) 노드 라벨"
 kubectl get nodes --show-labels 2>/dev/null || true

SCHEDULABLE_NODE_COUNT=$(count_nodes_without_noschedule_taint)
READY_COUNT=$( kubectl get daemonset "$DAEMONSET_NAME" -n "$NAMESPACE" -o jsonpath='{.status.numberReady}' 2>/dev/null)
DESIRED_COUNT=$( kubectl get daemonset "$DAEMONSET_NAME" -n "$NAMESPACE" -o jsonpath='{.status.desiredNumberScheduled}' 2>/dev/null)
CURRENT_COUNT=$( kubectl get daemonset "$DAEMONSET_NAME" -n "$NAMESPACE" -o jsonpath='{.status.currentNumberScheduled}' 2>/dev/null)

echo -e "\nDaemonSet Pod 상태"
echo "   - NoSchedule taint 없는 노드 수 : $SCHEDULABLE_NODE_COUNT"
echo "   - DaemonSet 소유 Pod 수         : $DS_POD_COUNT"
echo "   - 기대 Pod 수 (DESIRED)         : $DESIRED_COUNT"
echo "   - 현재 배포된 Pod 수 (CURRENT)  : $CURRENT_COUNT"
echo "   - 준비된 Pod 수 (READY)         : $READY_COUNT"

# DaemonSet 파드 로그 조회 (ownerReferences 기준; 이미 수집됨)
echo -e "\n[DaemonSet Pod 로그 출력] (owner: $DAEMONSET_NAME)"
OLD_PODS=("${PODS[@]}"); OLD_POD_COUNT=$POD_COUNT
PODS=("${DS_PODS[@]}"); POD_COUNT=${#DS_PODS[@]}
print_cronjob_pod_logs "$NAMESPACE" "Hello from the daemonset"
if [[ $POD_COUNT -gt 0 && $LOG_OK_COUNT -eq $POD_COUNT ]]; then
  echo "✅ 모든 DaemonSet Pod 로그에 'Hello from the daemonset' 메시지 존재!"
else
  echo "❌ 일부 DaemonSet Pod 로그에 'Hello from the daemonset' 메시지가 없습니다. (정상:$LOG_OK_COUNT / 전체:$POD_COUNT)"
  echo "❌ (INT-VLA-027) DaemonSet 생성: FAIL"
  viola_tc_report_append_post "AT-VLA-S02-017" "FAIL" "DaemonSet Pod 로그 검증 실패"
  echo ""
  echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"
  exit 1
fi
PODS=("${OLD_PODS[@]}"); POD_COUNT=$OLD_POD_COUNT

if [[ -n "$DESIRED_COUNT" && -n "$CURRENT_COUNT" && -n "$READY_COUNT" && -n "$SCHEDULABLE_NODE_COUNT" ]] \
   && [[ "$SCHEDULABLE_NODE_COUNT" -eq "$DS_POD_COUNT" ]] \
   && [[ "$DESIRED_COUNT" -eq "$SCHEDULABLE_NODE_COUNT" && "$DESIRED_COUNT" -eq "$CURRENT_COUNT" && "$CURRENT_COUNT" -eq "$READY_COUNT" ]]; then
  echo -e "\n✅ NoSchedule 미부여 노드 수와 DaemonSet Pod 수가 일치하고, DS 상태가 정상입니다."
  echo -e "\n✅ (INT-VLA-027) DaemonSet 생성: PASS"
  viola_tc_report_append_post "AT-VLA-S02-017" "PASS" ""
else
  echo -e "\n⚠️ NoSchedule 미부여 노드 수·DaemonSet Pod 수·DS DESIRED/CURRENT/READY 가 일치하지 않습니다."
  echo "   (노드:$SCHEDULABLE_NODE_COUNT, DS Pod:$DS_POD_COUNT, DESIRED:$DESIRED_COUNT, CURRENT:${CURRENT_COUNT:-?}, READY:${READY_COUNT:-?})"
  echo "❌ (INT-VLA-027) DaemonSet 생성: FAIL"
  viola_tc_report_append_post "AT-VLA-S02-017" "FAIL" "DaemonSet 노드/Pod 수 불일치"
  echo ""
  echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"
  exit 1
fi

echo "---------------------------------------------------------------------"
echo -e "\n📋 5.(INT-VLA-030) StatefulSet 데이터 유지 확인"

# StatefulSet 대상/라벨 결정
if [[ -n "$STATEFUL_NAME_ARG" ]]; then
  SS_NAME="$STATEFUL_NAME_ARG"
  SS_SELECTOR=$(get_selector_from_statefulset "$NAMESPACE" "$SS_NAME")
elif [[ -n "$STATEFUL_LABEL_ARG" ]]; then
  SS_SELECTOR="$STATEFUL_LABEL_ARG"
else
  SS_NAME=$(get_first_statefulset "$NAMESPACE")
  if [[ -z "$SS_NAME" ]]; then
    echo "" 
    echo "❌ StatefulSet을 찾지 못했습니다. --stateful-name NAME 또는 --stateful-label app=VAL 로 지정하세요."
    echo "❌ (INT-VLA-030) StatefulSet 데이터 유지 확인: FAIL"
    viola_tc_report_append_post "AT-VLA-S02-024" "FAIL" "StatefulSet 없음"
    echo ""
    echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"; exit 1
  fi
fi

echo -e "\n- 대상 StatefulSet: ${SS_NAME:-N/A}"

# Selector 기반이 아닌 ownerReferences 기반으로 파드 수집
collect_statefulset_owned_pods "$NAMESPACE" "$SS_NAME"

if [[ ${#SS_PODS[@]} -lt 2 ]]; then
  echo -e "\n❌ StatefulSet('$SS_NAME') 소유 Pod가 2개 미만입니다. 현재: ${#SS_PODS[@]}"
  echo "❌ (INT-VLA-030) StatefulSet 데이터 유지 확인: FAIL"
  viola_tc_report_append_post "AT-VLA-S02-024" "FAIL" "StatefulSet Pod 2개 미만"
  echo ""
  echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"
  exit 1
fi

POD1=${SS_PODS[0]}
echo -e "\n>> POD1($POD1) 에서 파일 작성 후 파드 재기동"

# 공유 파일 경로 결정
if [[ -n "$SHARED_FILE_ARG" ]]; then
  SHARED_PATH="$SHARED_FILE_ARG"
else
  # 자동 추정: 첫 번째 volumeMount의 mountPath 하위에 test.txt 사용
  MOUNT_PATH=$(get_mount_path_from_pod "$NAMESPACE" "$POD1")
  SHARED_PATH="${MOUNT_PATH%/}/test.txt"
fi

 kubectl exec -n "$NAMESPACE" "$POD1" -- bash -c "echo 'hello from $POD1' > $SHARED_PATH"
test_txt1=$( kubectl exec -n "$NAMESPACE" "$POD1" -- cat "$SHARED_PATH" 2>/dev/null)
echo "  >>>> 작성된 파일 내용: $test_txt1"

echo -e "\n++ 15초 대기..."
 kubectl delete pod "$POD1" -n "$NAMESPACE"
sleep 15

echo -e "\n>> POD1 재기동 후 파일 읽기 결과:"
test_txt2=$( kubectl exec -n "$NAMESPACE" "$POD1" -- cat "$SHARED_PATH" 2>/dev/null)
echo "  >>>> POD1 삭제 후 재생성된 POD 내의의 파일 내용: $test_txt2"

if [[ "$test_txt1" == "$test_txt2" && -n "$test_txt1" ]]; then
  echo -e "\n✅ StatefulSet의 PV/PVC 데이터 유지 확인: PASS"
  echo -e "✅ (INT-VLA-030) StatefulSet 데이터 유지 확인: PASS"
  viola_tc_report_append_post "AT-VLA-S02-024" "PASS" ""
else
  echo -e "\n❌ StatefulSet의 PV/PVC 데이터 유지 실패: FAIL"
  echo "❌ (INT-VLA-030) StatefulSet 데이터 유지 확인: FAIL"
  viola_tc_report_append_post "AT-VLA-S02-024" "FAIL" "PV/PVC 데이터 불일치"
  echo ""
  echo "❌ scen2. 배치 잡 및 스케줄 검증 Fail"
  exit 1
fi

echo ""
echo -e "\n✅ scen2. 배치 잡 및 스케줄 검증 PASS"

if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_write_final >/dev/null 2>&1; then
  tc_report_write_final && echo "📊 TC 리포트 CSV 갱신: ${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}"
fi

exit 0
