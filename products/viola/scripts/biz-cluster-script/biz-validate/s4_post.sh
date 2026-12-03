#!/bin/bash
# 시나리오 4 Biz-cluster post 검증 (HPA 기반 오토스케일링)
# ids.env·TC_REPORT 경로는 biz_common_post_init_tc_report 에서만 로드

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/env.sh" 2>/dev/null || true
SCENARIO_NAME_DISPLAY="scen4. HPA 기반 오토스케일링 검증 (post-script)"

if ! command -v kubectl >/dev/null 2>&1; then
  echo "❌ kubectl 명령을 찾을 수 없습니다. PATH를 확인하세요."
  echo "❌ scen4. HPA 기반 오토스케일링 검증 Fail"
  exit 1
fi

# 입력/옵션 파싱
NAMESPACE="$1"
shift || true

DEPLOYMENT_NAME_ARG=""; LABEL_SELECTOR_ARG=""; HPA_NAME_ARG=""; DURATION=180; TC_REPORT_ENV_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --deploy|-d) DEPLOYMENT_NAME_ARG="$2"; shift 2 ;;
    --label|-l) LABEL_SELECTOR_ARG="$2"; shift 2 ;;
    --hpa) HPA_NAME_ARG="$2"; shift 2 ;;
    --duration) DURATION="$2"; shift 2 ;;
    --tc-report-environment|-e) TC_REPORT_ENV_ARG="$2"; shift 2 ;;
    *) shift ;;
  esac
done
_s4p_cli_target=0
[[ -n "$DEPLOYMENT_NAME_ARG" || -n "$LABEL_SELECTOR_ARG" || -n "$HPA_NAME_ARG" ]] \
  && _s4p_cli_target=1

# TC 리포트·UI·타이머 초기화
# shellcheck source=/dev/null
source "$SCRIPT_DIR/biz-common.sh" 2>/dev/null || true
biz_common_post_init_tc_report 4
declare -F biz_common_set_run_stamp_from_tc_report_dir >/dev/null 2>&1 && biz_common_set_run_stamp_from_tc_report_dir
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

step_count=0
success_count=0
failure_count=0
skip_count=0
failed_steps=()
failed_http_codes=()
failed_messages=()
SCENARIO_STARTED_AT="$(date '+%Y-%m-%d %H:%M:%S')"
start_scenario_timer "$SCENARIO_NAME_DISPLAY"

biz_common_clear_screen
echo -e "\n📥 시나리오 4 HPA 기반 오토스케일링 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 \
  && viola_tc_report_ensure_writable_raw_tsv scenario_4_post

# =============================================================================
# 헬퍼
# =============================================================================

_s4p_kv() {
  biz_common_post_kv "$1" "$2" omit
}

_s4p_record_tc() {
  biz_common_post_record_tc "$@"
}

_s4p_exit() {
  biz_common_post_exit "$SCENARIO_NAME_DISPLAY" "${1:-0}"
}

# 조기 중단 (TC FAIL 아님)
_s4p_abort() {
  biz_common_post_abort "$1" "$2"
}

# running_pods 전역 → pods 목록 출력
_s4p_print_pods() {
  local first=1 line
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" ]] && continue
    if [[ $first -eq 1 ]]; then
      _s4p_kv "pods" "$line"
      first=0
    else
      printf '                            %s\n' "$line"
    fi
  done <<< "${running_pods:-}"
  echo ""
}

# PASS/FAIL 라인 + TC 기록 (ok!=1 이면 시나리오 종료)
_s4p_finish_tc() {
  local int_id="$1" title="$2" at="$3" ok="$4" fail_msg="${5:-}"
  if [[ "$ok" == "1" ]]; then
    printf '  ✅ PASS | %s | %s\n' "$int_id" "$title"
    echo ""
    _s4p_record_tc "$at" "1" "" "[${at}] ${title}"
  else
    echo "  📄 실패 결과"
    _s4p_kv "message" "$fail_msg"
    echo ""
    printf '  ❌ FAIL | %s | %s\n' "$int_id" "$title"
    _s4p_record_tc "$at" "0" "$fail_msg" "[${at}] ${title}"
    _s4p_exit 1
  fi
}

# HPA conditions → AbleToScale/ScalingActive/ScalingLimited + message
# 정상(AbleToScale·ScalingActive=True)이면 0, 아니면 1
_s4p_print_hpa_status() {
  local ns="$1" hpa="$2"
  local able="" active="" limited="" msg_able="" msg_active="" type status message
  while IFS=$'\t' read -r type status message || [[ -n "$type" ]]; do
    [[ -z "$type" ]] && continue
    case "$type" in
      AbleToScale) able="$status"; msg_able="$message" ;;
      ScalingActive) active="$status"; msg_active="$message" ;;
      ScalingLimited) limited="$status" ;;
    esac
  done < <(kubectl get hpa "$hpa" -n "$ns" \
    -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.message}{"\n"}{end}' 2>/dev/null)

  echo "  📄 HPA 상태"
  _s4p_kv "AbleToScale" "${able:--}"
  _s4p_kv "ScalingActive" "${active:--}"
  _s4p_kv "ScalingLimited" "${limited:--}"
  _s4p_kv "message" "${msg_able:-${msg_active:--}}"
  echo ""

  [[ "$able" == "True" && "$active" == "True" ]]
}

# stress-ng 시작 + 프로세스 확인 (0=실행중, 1=미확인)
_s4p_start_stress() {
  local namespace=$1 pod=$2 stress_timeout=$3
  local cpu_workers=2 vm_instances=1 vm_bytes="600M" metric_delay=10
  local cmd="stress-ng --cpu $cpu_workers --vm $vm_instances --vm-bytes $vm_bytes --timeout $stress_timeout"

  echo "  📄 부하 테스트 정보"
  _s4p_kv "pod" "$pod"
  _s4p_kv "duration" "${stress_timeout}s"
  _s4p_kv "command" "$cmd"
  echo ""

  kubectl exec -n "$namespace" "$pod" -- sh -c \
    "nohup $cmd > /dev/null 2>&1 & true"

  printf '  ⏳ 메트릭 수집 대기 중... (%s초)\n' "$metric_delay"
  echo ""
  sleep "$metric_delay"

  echo "  📄 프로세스 확인"
  local ps_out
  ps_out=$(kubectl exec -n "$namespace" "$pod" -- ps -ef 2>/dev/null || true)
  while IFS= read -r line || [[ -n "$line" ]]; do
    printf '     %s\n' "$line"
  done <<< "$ps_out"
  echo ""

  echo "$ps_out" | grep -q '[s]tress-ng'
}
_s4p_wait_stress_end() {
  local namespace="$1"
  local pod="$2"
  local timeout_sec="$3"

  local remaining=$timeout_sec

  while (( remaining > 0 )); do
    if ! kubectl exec -n "$namespace" "$pod" -- sh -c \
      "pgrep -f '[s]tress-ng' >/dev/null 2>&1" >/dev/null 2>&1; then

      echo -e "\n  ✅ stress-ng 종료 확인\n"
      return 0
    fi

    sleep 1
    ((remaining--)) || true
  done

  echo ""
  echo "  ⚠️ stress-ng 종료 대기 시간이 초과되었습니다."
  echo ""
  return 1
}
# Running Pod 목록 → running_pods / pod_count
_s4p_list_running_pods() {
  local namespace="$1" selector="$2"
  running_pods=$(kubectl get pods -n "$namespace" -l "$selector" \
    --field-selector=status.phase=Running -o custom-columns=NAME:.metadata.name --no-headers 2>/dev/null)
  pod_count=$(printf '%s\n' "$running_pods" | sed '/^$/d' | wc -l)
  pod_count="${pod_count//[[:space:]]/}"
}

_s4p_hpa_field() {
  kubectl get hpa "$2" -n "$1" -o jsonpath="$3" 2>/dev/null
}

_s4p_hpa_desired() { _s4p_hpa_field "$1" "$2" '{.status.desiredReplicas}'; }
_s4p_hpa_max()     { _s4p_hpa_field "$1" "$2" '{.spec.maxReplicas}'; }
_s4p_hpa_min()     { _s4p_hpa_field "$1" "$2" '{.spec.minReplicas}'; }

# Scale-out 재조회 (10초 간격, 최대 3분) + 리소스 모니터링
# 전역: S04_PODS_AFTER, S04_DESIRED_AFTER, running_pods / pod_count
_s4p_wait_scale_out() {
  local namespace="$1" selector="$2" hpa="$3"
  local pods_before="$4" desired_before="$5"
  local interval=10 retry_sec=180
  local END_TIME=$((SECONDS + retry_sec)) NOW STATS CPU MEM attempt
  local pods_now desired_now

  echo "  📄 실시간 리소스 모니터링 (${interval}초 간격, Scale-out 재조회 최대 ${retry_sec}초)"
  printf '     %-8s  %-9s  %s\n' "TIME" "CPU" "MEMORY"
  printf '     %-8s  %-9s  %s\n' "--------" "---------" "-----------"

  while true; do
    NOW=$(date +%H:%M:%S)
    STATS=""
    for attempt in 1 2 3 4 5; do
      STATS=$(kubectl top pod "$POD_TARGET" -n "$namespace" --no-headers 2>/dev/null)
      [[ -n "$STATS" ]] && break
      sleep 2
    done
    CPU="N/A"; MEM="N/A"
    if [[ -n "$STATS" ]]; then
      CPU=$(echo "$STATS" | awk '{print $2}')
      MEM=$(echo "$STATS" | awk '{print $3}')
    fi
    printf '     %-8s  %-9s  %s\n' "$NOW" "$CPU" "$MEM"

    _s4p_list_running_pods "$namespace" "$selector"
    pods_now="${pod_count:-0}"
    desired_now="$(_s4p_hpa_desired "$namespace" "$hpa")"
    desired_now="${desired_now:-0}"
    S04_PODS_AFTER="$pods_now"
    S04_DESIRED_AFTER="$desired_now"

    if [[ "$pods_now" -gt "$pods_before" && "$desired_now" -gt "$desired_before" ]]; then
      echo ""
      return 0
    fi
    [[ $SECONDS -ge $END_TIME ]] && break
    sleep "$interval"
  done
  echo ""
  _s4p_list_running_pods "$namespace" "$selector"
  S04_PODS_AFTER="${pod_count:-0}"
  S04_DESIRED_AFTER="$(_s4p_hpa_desired "$namespace" "$hpa")"
  S04_DESIRED_AFTER="${S04_DESIRED_AFTER:-0}"
  return 1
}

_s4p_048_fail_msg() {
  local pb="$1" pa="$2" db="$3" da="$4"
  if [[ "$pa" -le "$pb" && "$da" -le "$db" ]]; then
    printf '%s' "재조회 종료까지 Running Pod와 Desired Replicas가 증가하지 않았습니다."
  elif [[ "$da" -gt "$db" && "$pa" -le "$pb" ]]; then
    printf '%s' "HPA의 Desired Replicas는 증가했으나 Running Pod 수가 증가하지 않았습니다."
  elif [[ "$pa" -gt "$pb" && "$da" -le "$db" ]]; then
    printf '%s' "Running Pod 수는 증가했으나 HPA의 Desired Replicas가 증가하지 않았습니다."
  else
    printf '%s' "scale-out 조건을 충족하지 못했습니다."
  fi
}

# Scale-in 허용 범위: [minReplicas, minReplicas+1]
_s4p_in_min_range() {
  local val="$1"
  local min_r="$2"
  local max_allow=$((min_r + 1))
  [[ "$val" =~ ^[0-9]+$ ]] || return 1
  [[ "$min_r" =~ ^[0-9]+$ ]] || return 1
  [[ "$val" -ge "$min_r" && "$val" -le "$max_allow" ]]
}

# Scale-in용 Running·Desired 1회 조회 (0=성공, 1=kubectl 실패/빈·비정상 응답)
# 성공 시: running_pods, _s4p_q_pods, _s4p_q_desired
_s4p_query_scale_in() {
  local namespace="$1" selector="$2" hpa="$3"
  local pods_out desired_out rc_pods=0 rc_desired=0

  pods_out=$(kubectl get pods -n "$namespace" -l "$selector" \
    --field-selector=status.phase=Running -o custom-columns=NAME:.metadata.name --no-headers 2>/dev/null) || rc_pods=$?
  desired_out=$(kubectl get hpa "$hpa" -n "$namespace" -o jsonpath='{.status.desiredReplicas}' 2>/dev/null) || rc_desired=$?

  if [[ "$rc_pods" -ne 0 || "$rc_desired" -ne 0 ]]; then
    return 1
  fi
  # Desired 빈 값·비숫자는 조회 실패(0으로 치환하지 않음). Running 0개는 kubectl 성공 시 유효.
  if [[ -z "$desired_out" || ! "$desired_out" =~ ^[0-9]+$ ]]; then
    return 1
  fi

  running_pods="$pods_out"
  _s4p_q_pods=$(printf '%s\n' "$pods_out" | sed '/^$/d' | wc -l)
  _s4p_q_pods="${_s4p_q_pods//[[:space:]]/}"
  [[ -z "$_s4p_q_pods" ]] && _s4p_q_pods=0
  _s4p_q_desired="$desired_out"
  return 0
}

# Scale-in 재조회: Running·Desired 가 [min, min+1] 될 때까지 (10초마다 확인, 최대 10분)
# 전역: S04_PODS_IN, S04_DESIRED_IN, S04_SCALE_IN_HAVE_SAMPLE, running_pods
_s4p_wait_scale_in() {
  local namespace="$1" selector="$2" hpa="$3" min_r="$4"
  local retry_sec=600 tick=0 remaining MIN SEC

  S04_SCALE_IN_HAVE_SAMPLE=0
  S04_PODS_IN=""
  S04_DESIRED_IN=""

  printf '  ⏳ HPA scale-down 대기 중... (최대 %d분)\n' $((retry_sec / 60))
  remaining=$retry_sec
  while [[ $remaining -ge 0 ]]; do
    MIN=$((remaining / 60)); SEC=$((remaining % 60))
    printf '\r     - 남은 시간: %02d:%02d ' "$MIN" "$SEC"

    if (( tick % 10 == 0 )); then
      if _s4p_query_scale_in "$namespace" "$selector" "$hpa"; then
        S04_PODS_IN="$_s4p_q_pods"
        S04_DESIRED_IN="$_s4p_q_desired"
        S04_SCALE_IN_HAVE_SAMPLE=1
        if _s4p_in_min_range "$S04_PODS_IN" "$min_r" && _s4p_in_min_range "$S04_DESIRED_IN" "$min_r"; then
          echo ""
          echo ""
          return 0
        fi
      fi
      # 조회 실패 회차: 미확인 — 마지막 정상값·판정 유지, 다음 polling에서 재시도
    fi
    [[ $remaining -eq 0 ]] && break
    sleep 1
    ((remaining--)) || true
    ((tick++)) || true
  done
  echo ""
  echo ""
  # 종료 시 마지막 정상 조회값 기준 (추가 실패 조회로 덮어쓰지 않음)
  [[ "$S04_SCALE_IN_HAVE_SAMPLE" -eq 1 ]] \
    && _s4p_in_min_range "$S04_PODS_IN" "$min_r" \
    && _s4p_in_min_range "$S04_DESIRED_IN" "$min_r"
}

_s4p_054_fail_msg() {
  local min_r="$1" pods="$2" desired="$3"
  local max_allow=$((min_r + 1))
  local range="${min_r}~${max_allow}"
  local pods_ok=0 desired_ok=0

  if [[ "${S04_SCALE_IN_HAVE_SAMPLE:-0}" -ne 1 ]]; then
    printf '%s' "Running Pods와 Desired Replicas를 조회하지 못했습니다. (Scale-in 판정 불가)"
    return 0
  fi

  _s4p_in_min_range "$pods" "$min_r" && pods_ok=1
  _s4p_in_min_range "$desired" "$min_r" && desired_ok=1
  if [[ "$pods_ok" -eq 0 && "$desired_ok" -eq 0 ]]; then
    printf '%s' "Running Pods와 Desired Replicas가 허용 범위(${range})를 벗어났습니다. (Running=${pods}, Desired=${desired})"
  elif [[ "$pods_ok" -eq 0 ]]; then
    printf '%s' "Running Pods가 허용 범위(${range})를 벗어났습니다. (Running=${pods})"
  elif [[ "$desired_ok" -eq 0 ]]; then
    printf '%s' "Desired Replicas가 허용 범위(${range})를 벗어났습니다. (Desired=${desired})"
  else
    printf '%s' "Replica 수가 허용 범위(${range})를 벗어났습니다. (Running=${pods}, Desired=${desired})"
  fi
}

# =============================================================================
# 본문
# =============================================================================

_s4p_has_create_run=0
biz_common_post_has_create_run 4 && _s4p_has_create_run=1
if [[ "$_s4p_has_create_run" -eq 0 && "$_s4p_cli_target" -eq 0 ]]; then
  echo "  📄 검증 대상"
  biz_common_post_kv "namespace" "$NAMESPACE"
  biz_common_post_kv "label" ""
  biz_common_post_kv "pod" ""
  biz_common_post_kv "hpa" ""
  _s4p_abort "검증 대상 리소스를 확인할 수 없습니다." \
    "해당 시나리오의 리소스 생성을 먼저 실행하세요."
fi

# 대상 Deployment/라벨 결정
LABEL_SELECTOR=""
if [[ -n "$DEPLOYMENT_NAME_ARG" ]]; then
  label_key=$(kubectl get deployment "$DEPLOYMENT_NAME_ARG" -n "$NAMESPACE" -o jsonpath='{.spec.selector.matchLabels}' | grep -o '"[^"]*"' | head -n 1 | tr -d '"')
  label_value=$(kubectl get deployment "$DEPLOYMENT_NAME_ARG" -n "$NAMESPACE" -o jsonpath="{.spec.selector.matchLabels.$label_key}")
  LABEL_SELECTOR="$label_key=$label_value"
elif [[ -n "$LABEL_SELECTOR_ARG" ]]; then
  LABEL_SELECTOR="$LABEL_SELECTOR_ARG"
elif [[ "$_s4p_has_create_run" -eq 1 && -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
  DEPLOYMENT_NAME="${DEPLOYMENT_NAME:-${RESOURCE_PREFIX_NAME}-hpa-deploy}"
  label_key=$(kubectl get deployment "$DEPLOYMENT_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.selector.matchLabels}' | grep -o '"[^"]*"' | head -n 1 | tr -d '"')
  label_value=$(kubectl get deployment "$DEPLOYMENT_NAME" -n "$NAMESPACE" -o jsonpath="{.spec.selector.matchLabels.$label_key}")
  LABEL_SELECTOR="$label_key=$label_value"
elif [[ "$_s4p_has_create_run" -eq 1 && -n "${DEPLOYMENT_NAME:-}" ]]; then
  label_key=$(kubectl get deployment "$DEPLOYMENT_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.selector.matchLabels}' | grep -o '"[^"]*"' | head -n 1 | tr -d '"')
  label_value=$(kubectl get deployment "$DEPLOYMENT_NAME" -n "$NAMESPACE" -o jsonpath="{.spec.selector.matchLabels.$label_key}")
  LABEL_SELECTOR="$label_key=$label_value"
else
  LABEL_SELECTOR=""
fi

POD_TARGET=""
[[ -n "$LABEL_SELECTOR" ]] && POD_TARGET=$(kubectl get pod -n "$NAMESPACE" -l "$LABEL_SELECTOR" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | head -n1)

# HPA 대상 결정
if [[ -z "$HPA_NAME_ARG" && "$_s4p_has_create_run" -eq 1 && -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
  HPA_NAME_ARG="${RESOURCE_PREFIX_NAME}-autoscale"
elif [[ -z "$HPA_NAME_ARG" && "$_s4p_has_create_run" -eq 1 && -n "${HPA_NAME:-}" ]]; then
  HPA_NAME_ARG="$HPA_NAME"
fi

echo "  📄 검증 대상"
_s4p_kv "namespace" "$NAMESPACE"
_s4p_kv "label" "$LABEL_SELECTOR"
_s4p_kv "pod" "${POD_TARGET:--}"
_s4p_kv "hpa" "${HPA_NAME_ARG:--}"
echo ""

if [[ -z "$POD_TARGET" || -z "$HPA_NAME_ARG" ]]; then
  local_cause=""
  if [[ -z "$POD_TARGET" && -z "$HPA_NAME_ARG" ]]; then
    local_cause="검증 대상 Pod와 HPA를 확인할 수 없습니다."
  elif [[ -z "$POD_TARGET" ]]; then
    local_cause="검증 대상 Pod를 확인할 수 없습니다."
  else
    local_cause="검증 대상 HPA를 확인할 수 없습니다."
  fi
  _s4p_abort "$local_cause" "시나리오 4 Create 수행 결과와 리소스 상태를 확인하세요."
fi

ui_divider thin
echo "🔎 사전 상태 확인"
ui_divider thin
echo ""
if ! _s4p_print_hpa_status "$NAMESPACE" "$HPA_NAME_ARG"; then
  _s4p_abort "HPA 상태가 정상 조건을 충족하지 않습니다." \
    "HPA 상태와 설정을 확인한 후 다시 실행하세요."
fi

ui_divider thin
echo "ℹ️ 테스트 수행 안내"
ui_divider thin
echo ""
echo "  ⚠️ 테스트 수행 전 알림 수신 설정을 확인해주세요."
echo "     수신자와 VIOLA 관련 이벤트가 정상적으로 설정되어 있어야 합니다."
echo ""
echo "  ⚠️ 부하 테스트가 진행되는 동안 VIOLA 포털에서 아래 TC를 확인해주세요."
echo ""
echo "     1. (INT-VLA-049) 설정한 임계치 도달 시, 알림 동작 확인"
echo "     2. (INT-VLA-050) Pod 상세 탭에서 메트릭 확인"
echo "     3. (INT-VLA-051) 대시보드에서 메트릭 모니터링"
echo "     4. (INT-VLA-052) Namespace 대시보드에서 메트릭 모니터링"
echo "     5. (INT-VLA-053) 이벤트 모니터링 확인"
echo ""

# -----------------------------------------------------------------------------
# 1. INT-VLA-048
# -----------------------------------------------------------------------------
ui_divider thin
echo "📦 1. (INT-VLA-048) 검증용 부하 Pod 생성 및 테스트"
ui_divider thin
echo ""

S04_048_TITLE="검증용 부하 Pod 생성 및 테스트"
_s4p_list_running_pods "$NAMESPACE" "$LABEL_SELECTOR"
S04_PODS_BEFORE="${pod_count:-0}"
S04_DESIRED_BEFORE="$(_s4p_hpa_desired "$NAMESPACE" "$HPA_NAME_ARG")"
S04_DESIRED_BEFORE="${S04_DESIRED_BEFORE:-0}"
S04_MAX_REPLICAS="$(_s4p_hpa_max "$NAMESPACE" "$HPA_NAME_ARG")"
S04_MAX_REPLICAS="${S04_MAX_REPLICAS:-}"

# 이미 maxReplicas면 Scale-out 검증 불가 → 시나리오 중단 (TC FAIL 아님)
if [[ "$S04_MAX_REPLICAS" =~ ^[0-9]+$ ]] \
  && [[ "$S04_PODS_BEFORE" -ge "$S04_MAX_REPLICAS" && "$S04_DESIRED_BEFORE" -ge "$S04_MAX_REPLICAS" ]]; then
  _s4p_abort "Scale-out을 검증할 수 없는 초기 상태입니다. (이미 maxReplicas)" \
    "Pod 수가 감소한 후 다시 실행하세요."
fi

echo "1-1. [AT-VLA-S04-008] stress-ng 부하 및 메트릭 모니터링 (SCRIPT)"
echo ""
# 재조회 3분 + 메트릭 대기 10초를 커버하도록 stress timeout 설정
S04_STRESS_TIMEOUT=$((DURATION < 190 ? 190 : DURATION))
if ! _s4p_start_stress "$NAMESPACE" "$POD_TARGET" "$S04_STRESS_TIMEOUT"; then
  echo "1-2. [AT-VLA-S04-008] scale-out Pod 수 확인 (SCRIPT)"
  echo ""
  echo "  📄 GET 결과"
  _s4p_kv "selector" "$LABEL_SELECTOR"
  _s4p_kv "maxReplicas" "${S04_MAX_REPLICAS:--}"
  echo ""
  printf '     %-21s  %-8s  %s\n' "Metric" "Before" "After"
  printf '     %-21s  %-8s  %s\n' "---------------------" "--------" "--------"
  printf '     %-21s  %-8s  %s\n' "Running Pods" "$S04_PODS_BEFORE" "-"
  printf '     %-21s  %-8s  %s\n' "HPA Desired Replicas" "$S04_DESIRED_BEFORE" "-"
  echo ""
  _s4p_finish_tc "INT-VLA-048" "$S04_048_TITLE" "AT-VLA-S04-008" "0" \
    "stress-ng 프로세스를 확인할 수 없습니다."
fi

_s4p_wait_scale_out "$NAMESPACE" "$LABEL_SELECTOR" "$HPA_NAME_ARG" \
  "$S04_PODS_BEFORE" "$S04_DESIRED_BEFORE" || true

echo "1-2. [AT-VLA-S04-008] scale-out Pod 수 확인 (SCRIPT)"
echo ""
echo "  📄 GET 결과"
_s4p_kv "selector" "$LABEL_SELECTOR"
_s4p_kv "maxReplicas" "${S04_MAX_REPLICAS:--}"
echo ""
printf '     %-21s  %-8s  %s\n' "Metric" "Before" "After"
printf '     %-21s  %-8s  %s\n' "---------------------" "--------" "--------"
printf '     %-21s  %-8s  %s\n' "Running Pods" "$S04_PODS_BEFORE" "$S04_PODS_AFTER"
printf '     %-21s  %-8s  %s\n' "HPA Desired Replicas" "$S04_DESIRED_BEFORE" "$S04_DESIRED_AFTER"
echo ""
_s4p_print_pods

if [[ "$S04_PODS_AFTER" -gt "$S04_PODS_BEFORE" && "$S04_DESIRED_AFTER" -gt "$S04_DESIRED_BEFORE" ]]; then
   _s4p_wait_stress_end "$NAMESPACE" "$POD_TARGET"  $((S04_STRESS_TIMEOUT + 30))
   _s4p_finish_tc "INT-VLA-048" "$S04_048_TITLE" "AT-VLA-S04-008" "1"
else
  _s4p_finish_tc "INT-VLA-048" "$S04_048_TITLE" "AT-VLA-S04-008" "0" \
    "$(_s4p_048_fail_msg "$S04_PODS_BEFORE" "$S04_PODS_AFTER" "$S04_DESIRED_BEFORE" "$S04_DESIRED_AFTER")"
fi

# -----------------------------------------------------------------------------
# 2. INT-VLA-054
# -----------------------------------------------------------------------------
ui_divider thin
echo "📦 2. (INT-VLA-054) 검증용 Pod 제거 및 확인"
ui_divider thin
echo ""
echo "2-1. [AT-VLA-S04-009] scale-down 시도 및 대기 후 Pod 수 확인 (SCRIPT)"
echo ""

S04_054_TITLE="검증용 Pod 제거 및 확인"
S04_MIN_REPLICAS="$(_s4p_hpa_min "$NAMESPACE" "$HPA_NAME_ARG")"
S04_MIN_REPLICAS="${S04_MIN_REPLICAS:-1}"
S04_MIN_ALLOW_MAX=$((S04_MIN_REPLICAS + 1))

_s4p_wait_scale_in "$NAMESPACE" "$LABEL_SELECTOR" "$HPA_NAME_ARG" "$S04_MIN_REPLICAS" || true

echo "  📄 GET 결과"
_s4p_kv "selector" "$LABEL_SELECTOR"
_s4p_kv "minReplicas" "$S04_MIN_REPLICAS"
_s4p_kv "allowedRange" "${S04_MIN_REPLICAS} ~ ${S04_MIN_ALLOW_MAX}"
echo ""
printf '     %-21s  %-17s  %s\n' "Metric" "After Scale-out" "After Scale-in"
printf '     %-21s  %-17s  %s\n' "---------------------" "-----------------" "--------------"
if [[ "${S04_SCALE_IN_HAVE_SAMPLE:-0}" -eq 1 ]]; then
  printf '     %-21s  %-17s  %s\n' "Running Pods" "${S04_PODS_AFTER:--}" "${S04_PODS_IN}"
  printf '     %-21s  %-17s  %s\n' "HPA Desired Replicas" "${S04_DESIRED_AFTER:--}" "${S04_DESIRED_IN}"
else
  printf '     %-21s  %-17s  %s\n' "Running Pods" "${S04_PODS_AFTER:--}" "미확인"
  printf '     %-21s  %-17s  %s\n' "HPA Desired Replicas" "${S04_DESIRED_AFTER:--}" "미확인"
fi
echo ""
[[ "${S04_SCALE_IN_HAVE_SAMPLE:-0}" -eq 1 ]] && _s4p_print_pods

if [[ "${S04_SCALE_IN_HAVE_SAMPLE:-0}" -eq 1 ]] \
  && _s4p_in_min_range "$S04_PODS_IN" "$S04_MIN_REPLICAS" \
  && _s4p_in_min_range "$S04_DESIRED_IN" "$S04_MIN_REPLICAS"; then
  _s4p_finish_tc "INT-VLA-054" "$S04_054_TITLE" "AT-VLA-S04-009" "1"
  _s4p_exit 0
else
  _s4p_finish_tc "INT-VLA-054" "$S04_054_TITLE" "AT-VLA-S04-009" "0" \
    "$(_s4p_054_fail_msg "$S04_MIN_REPLICAS" "$S04_PODS_IN" "$S04_DESIRED_IN")"
fi
