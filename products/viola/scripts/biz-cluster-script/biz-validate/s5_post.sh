#!/bin/bash

# 로깅 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true

TIMESTAMP_INSTANCE="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
SCENARIO_NAME_DISPLAY="scen5. VPA 기반 오토스케일링 검증 (post-script)"
LOG_DIR_EFFECTIVE="${LOG_POST_DIR:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/vl-post-scripts}"
LOG_FILE_PATH="$([[ "$LOG_DIR_EFFECTIVE" = /* ]] && echo "${LOG_DIR_EFFECTIVE}" || echo "$PROJECT_ROOT/${LOG_DIR_EFFECTIVE}")/scenario_5_post_${TIMESTAMP_INSTANCE}.log"
if command -v init_logging >/dev/null 2>&1; then
  init_logging "$LOG_FILE_PATH" "$SCENARIO_NAME_DISPLAY"
  trap 'end_logging' EXIT
fi

# kubectl 실행 래퍼 ( PATH 이슈 대응)
KUBECTL_BIN="$(command -v kubectl 2>/dev/null || true)"
if [[ -z "$KUBECTL_BIN" ]]; then
  echo "❌ kubectl 명령을 찾을 수 없습니다. PATH를 확인하세요."
  echo "❌ scen5. VPA 기반 오토스케일링 검증 Fail"
  exit 1
fi

# 입력/옵션 파싱
NAMESPACE="$1"
shift || true

VPA_AUTO_ARG=""; VPA_INITIAL_ARG=""; VPA_OFF_ARG=""; DURATION=180; TC_REPORT_ENV_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --duration) DURATION="$2"; shift 2 ;;
    --vpa-auto) VPA_AUTO_ARG="$2"; shift 2 ;;
    --vpa-initial) VPA_INITIAL_ARG="$2"; shift 2 ;;
    --vpa-off) VPA_OFF_ARG="$2"; shift 2 ;;
    --tc-report-environment|-e) TC_REPORT_ENV_ARG="$2"; shift 2 ;;
    *) shift ;;
  esac
done

if [[ -z "$NAMESPACE" ]]; then
  echo "사용법: $0 <NAMESPACE> [--vpa-auto NAME] [--vpa-initial NAME] [--vpa-off NAME] [--duration SEC] [--tc-report-environment|-e \"망이름\"]"
  echo "❌ scen5. VPA 기반 오토스케일링 검증 Fail"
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
elif [[ -n "${VIOLA_S5_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S5_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S7_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S7_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S6_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S6_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S4_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S4_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S3_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S3_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S2_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S2_REPORT_RAW_TSV"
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
echo -e "\n📥 시나리오 5 VPA 기반 오토스케일링 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 && viola_tc_report_ensure_writable_raw_tsv scenario_5_post

# 공통 함수 -------------------------------------------------------
convert_mem() { # 메모리 단위를 Mi로 단순 변환 표현
  local raw=$1
  [[ "$raw" =~ k$ ]] && echo "${raw%k} / 1024" | bc || echo "$raw"
}

check_vpa_conditions() {
  local vpa_json="$1"
  local has_error=0

  local type=""; local status=""; local message=""

  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ $line =~ "type" ]]; then
      type=$(echo "$line" | awk -F'"' '{print $4}' | xargs)
    elif [[ $line =~ "status" ]]; then
      status=$(echo "$line" | awk -F'"' '{print $4}' | xargs)
    elif [[ $line =~ "message" ]]; then
      message=$(echo "$line" | sed -E 's/.*"message":[[:space:]]*"([^"]*)".*/\1/' | xargs)
    elif [[ $line =~ ^[[:space:]]*[\},] ]]; then
      if [[ -n "$type" && -n "$status" ]]; then
        if [[ "$status" == "False" ]]; then
          echo -e "❌ type: $type"; echo -e "--status: $status"; echo -e "--message: $message\n"; has_error=1
        else
          echo -e "✅ type: $type"; echo -e "--status: $status"; echo -e "--message: $message\n"
        fi
      fi
      type=""; status=""; message=""
    fi
  done <<< "$(echo "$vpa_json" | grep -A25 '"conditions"')"

  return $has_error
}

print_vpa_recommendation() {
  local vpa_json=$1
  local lower_cpu lower_mem target_cpu target_mem upper_cpu upper_mem

  lower_cpu=$(echo "$vpa_json" | grep -A2 '"lowerBound"' | grep '"cpu"' | awk -F'"' '{print $4}')
  lower_mem=$(echo "$vpa_json" | grep -A2 '"lowerBound"' | grep '"memory"' | awk -F'"' '{print $4}')
  target_cpu=$(echo "$vpa_json" | grep -A2 '"target"' | grep '"cpu"' | awk -F'"' '{print $4}')
  target_mem=$(echo "$vpa_json" | grep -A2 '"target"' | grep '"memory"' | awk -F'"' '{print $4}')
  upper_cpu=$(echo "$vpa_json" | grep -A2 '"upperBound"' | grep '"cpu"' | awk -F'"' '{print $4}')
  upper_mem=$(echo "$vpa_json" | grep -A2 '"upperBound"' | grep '"memory"' | awk -F'"' '{print $4}')

  local lower_mem_mb target_mem_mb upper_mem_mb
  lower_mem_mb=$(convert_mem "$lower_mem")
  target_mem_mb=$(convert_mem "$target_mem")
  upper_mem_mb=$(convert_mem "$upper_mem")

  printf ">>Lower Bound:   CPU: %-8s | Memory: %-8s (%s)\n" "$lower_cpu" "$lower_mem" "$lower_mem_mb"
  printf ">>Target:        CPU: %-8s | Memory: %-8s (%s)\n" "$target_cpu" "$target_mem" "$target_mem_mb"
  printf ">>Upper Bound:   CPU: %-8s | Memory: %-8s (%s)\n" "$upper_cpu" "$upper_mem" "$upper_mem_mb"
}

get_target_values() {
  local vpa_json=$1
  local cpu memory
  cpu=$(echo "$vpa_json" | grep -A2 '"target"' | grep '"cpu"' | awk -F'"' '{print $4}' | head -n1)
  memory=$(echo "$vpa_json" | grep -A2 '"target"' | grep '"memory"' | awk -F'"' '{print $4}' | head -n1)
  echo "$cpu $memory"
}

convert_mem_to_mi() {
  local raw=$1
  if [[ "$raw" =~ ^[0-9]+[Kk]$ ]]; then
    echo "$(( ${raw%[Kk]} / 1024 ))"
  elif [[ "$raw" =~ ^[0-9]+[Mm]i?$ ]]; then
    echo "${raw%%[Mm]*}"
  elif [[ "$raw" =~ ^[0-9]+[Gg]i?$ ]]; then
    echo "$(( ${raw%%[Gg]*} * 1024 ))"
  elif [[ "$raw" =~ ^[0-9]+$ ]]; then
    echo "$raw"
  else
    echo "0"
  fi
}

convert_cpu_to_m() {
  local raw=$1
  if [[ "$raw" =~ ^[0-9]+m$ ]]; then
    echo "${raw%m}"
  else
    echo "$((raw * 1000))"
  fi
}

compare_targets() {
  local cpu1_m=$(convert_cpu_to_m "$1")
  local mem1_mi=$(convert_mem_to_mi "$2")
  local cpu2_m=$(convert_cpu_to_m "$3")
  local mem2_mi=$(convert_mem_to_mi "$4")

  echo -e "\n>>VPA Target 값 비교 결과:"
  echo "이전 Target: CPU=$1 ($cpu1_m m), Memory=$2 ($mem1_mi Mi)"
  echo "현재 Target: CPU=$3 ($cpu2_m m), Memory=$4 ($mem2_mi Mi)"

  if [[ "$cpu2_m" -ge "$cpu1_m" ]] || [[ "$mem2_mi" -ge "$mem1_mi" ]]; then
    echo -e "\n✅ 부하 후 vpa의 target data 값이 증가 또는 유지되었습니다!"
    echo -e "-> target cpu/mem 데이터 비교 결과 : PASS"
    echo -e "\n✅ vpa mode 설정 - AUTO/INIT/OFF ) 부하 후, vpa recommend 값 확인 : PASS"
  else
    echo -e "\n❌ target 값이 오히려 감소했습니다. 확인 필요!"
    echo -e "-> target cpu/mem 데이터 비교 결과 : FAIL"
    echo -e "\n❌ vpa mode 설정 - AUTO/INIT/OFF ) 부하 후, vpa recommend 값 확인 : FAIL"
    exit 1
  fi
}

compare_request_to_target() {
  local target_cpu="$1"
  local target_mem="$2"
  local pod_name="$3"
  local namespace="$4"
  local vpa_name="$5"

  local pod_yaml req_cpu req_mem target_cpu_m req_cpu_m target_mem_mi req_mem_mi vpa_mode

  pod_yaml=$( kubectl get pod "$pod_name" -n "$namespace" -o yaml)
  req_cpu=$(echo "$pod_yaml" | grep 'cpu:' | awk '{print $2}' | head -n1 | tr -d '"')
  req_mem=$(echo "$pod_yaml" | grep 'memory:' | awk '{print $2}' | head -n1 | tr -d '"')

  target_cpu_m=$(convert_cpu_to_m "$target_cpu")
  req_cpu_m=$(convert_cpu_to_m "$req_cpu")
  target_mem_mi=$(convert_mem_to_mi "$target_mem")
  req_mem_mi=$(convert_mem_to_mi "$req_mem")

  vpa_mode=$( kubectl get vpa "$vpa_name" -n "$namespace" -o jsonpath='{.spec.updatePolicy.updateMode}')

  echo -e "\n[VPA Mode: $vpa_mode] Target vs Request 비교"
  echo " > VPA RECOMMENDATION(Target)  : CPU=$target_cpu ($target_cpu_m m), Mem=$target_mem ($target_mem_mi Mi)"
  echo " > POD VALUE (Request) : CPU=$req_cpu    ($req_cpu_m m), Mem=$req_mem    ($req_mem_mi Mi)"

  if [[ "$vpa_mode" == "Auto" || "$vpa_mode" == "Initial" ]]; then
    if [[ "$target_cpu_m" -le "$req_cpu_m" && "$target_mem_mi" -le "$req_mem_mi" ]]; then
      echo -e "\n✅ VPA 적용 결과: Target 값이 request 값보다 작거나 같음 → 정상 적용됨!"
      echo "TC ) vpa mode = $vpa_mode pod 신규 생성/삭제 후, vpa recommend 값 적용 확인 : PASS"
    else
      echo -e "\n❌ VPA 적용 실패: Target 값이 request보다 큼 → 적용 안 됨"
      echo "TC ) vpa mode = $vpa_mode pod 신규 생성/삭제 후, vpa recommend 값 적용 확인 : FAIL"
      exit 1
    fi
  elif [[ "$vpa_mode" == "Off" ]]; then
    if [[ "$target_cpu_m" -gt "$req_cpu_m" || "$target_mem_mi" -gt "$req_mem_mi" ]]; then
      echo -e "\n✅ VPA Off 모드에서 Target ≠ Request → 정상적으로 미적용 상태!"
      echo "TC ) vpa mode = Off, request 미적용 확인 : PASS"
    else
      echo -e "\n❌ VPA Off인데도 Target = Request → 적용된 것처럼 보임!"
      echo "TC ) vpa mode = Off, request 미적용 확인 : FAIL"
      exit 1
    fi
  else
    echo -e "\n❓ 알 수 없는 VPA 모드: $vpa_mode"
    exit 1
  fi
}

run_stress_ng_and_monitor() {
  local namespace=$1
  local pod=$2
  local duration=${3:-$DURATION}
  local cpu_workers=4
  local vm_instances=1
  local vm_bytes="600M"
  local interval=10
  local metric_delay=10

  #cpu+mem 동시 부하 (stress-ng --cpu 4 --vm 1 --vm-bytes 600M --timeout 180s)
  echo -e "\n▶️ Pod($pod)에 부하 시작: ($duration)s 동안 stress-ng 실행 중...\n"
   kubectl exec -n "$namespace" "$pod" -- sh -c \
    "nohup stress-ng --cpu $cpu_workers --vm $vm_instances --vm-bytes $vm_bytes --timeout $duration > /dev/null 2>&1 & true"

  echo -e "⏳ 메트릭 수집 대기 (- ($metric_delay)s 간격으로 진행)...\n"
  sleep "$metric_delay"

  echo -e "\n>> POD 내 프로세스 확인 \n"
   kubectl exec -n "$namespace" "$pod" -- ps -ef

  local STRESS_CHECK
  STRESS_CHECK=$( kubectl exec -n "$namespace" "$pod" -- ps -ef \
    | grep "[s]tress-ng" \
    | head -n 1 \
    | awk '{for (i=8; i<=NF; i++) printf $i " "; print ""}')
  [[ -z "$STRESS_CHECK" ]] && STRESS_CHECK="(no process)"

  printf "\n>> 실시간 리소스 모니터링 (간격 %ss)\n" "$interval"
  printf "%-8s │ %-50s │ %-10s │ %-12s │ %s\n" "TIME" "POD NAME" "CPU" "MEMORY" "STRESS CMD"
  printf -- "─────────┼────────────────────────────────────────────────────┼────────────┼──────────────┼───────────────────────────────\n"

  local END_TIME=$((SECONDS + duration))
  while [[ $SECONDS -lt $END_TIME ]]; do
    local NOW=$(date +%H:%M:%S)
    local STATS=$( kubectl top pod "$pod" -n "$namespace" --no-headers 2>/dev/null)
    local CPU="N/A"; local MEM="N/A"
    if [[ -n "$STATS" ]]; then
      CPU=$(echo "$STATS" | awk '{print $2}')
      MEM=$(echo "$STATS" | awk '{print $3}')
    fi
    printf "%-8s │ %-35s │ %-10s │ %-12s │ %s\n" "$NOW" "$pod" "$CPU" "$MEM" "$STRESS_CHECK"
    sleep "$interval"
  done

  echo -e "\n✅ stress-ng 테스트 및 리소스 모니터링 종료."
}

scale_deployment() {
  local namespace=$1
  local deployment_name=$2
  local target_replicas=$3

  echo -e "\n>> Deployment '$deployment_name' 의 replicas 수를 $target_replicas 로 조정 중..."
   kubectl scale deployment "$deployment_name" -n "$namespace" --replicas="$target_replicas"

  echo -e "\n⏳ 새로운 Pod가 생성될 때까지 대기 중..."
   kubectl rollout status deployment "$deployment_name" -n "$namespace"

  # 최신 생성된 Pod 상태 확인 (kubectl jsonpath의 map range 한계 때문에 key/value를 별도 추출)
  local selector label_key label_value
  label_key=$( kubectl get deployment "$deployment_name" -n "$namespace" -o jsonpath='{.spec.selector.matchLabels}' | grep -o '"[^"]*"' | head -n 1 | tr -d '"')
  if [[ -z "$label_key" ]]; then
    echo "❌ Deployment selector의 key를 찾지 못했습니다."
    echo "❌ scen5. VPA 오토스케일링 검증 Fail"; exit 1
  fi
  label_value=$( kubectl get deployment "$deployment_name" -n "$namespace" -o jsonpath="{.spec.selector.matchLabels.$label_key}")
  selector="$label_key=$label_value"
  local new_pod
  new_pod=$( kubectl get pods -n "$namespace" -l "$selector" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}')
  if [[ -z "$new_pod" ]]; then
    echo "❌ 새로 생성된 Pod를 찾지 못했습니다."
    echo "❌ scen5. VPA 오토스케일링 검증 Fail"; exit 1
  fi
  local pod_phase
  pod_phase=$( kubectl get pod "$new_pod" -n "$namespace" -o jsonpath='{.status.phase}')
  echo "-> 새 Pod: $new_pod (상태: $pod_phase)"
  if [[ "$pod_phase" != "Running" ]]; then
    echo "❌ 새 Pod가 Running 상태가 아닙니다."
    echo "❌ scen5. VPA 오토스케일링 검증 Fail"; exit 1
  else
    echo "✅ 새 Pod Running 상태 확인"
  fi
}

# VPA 자동 탐색
AUTO_NAME="$VPA_AUTO_ARG"
INIT_NAME="$VPA_INITIAL_ARG"
OFF_NAME="$VPA_OFF_ARG"

if [[ -z "$AUTO_NAME" || -z "$INIT_NAME" || -z "$OFF_NAME" ]]; then
  VPA_LINES=$( kubectl get vpa -n "$NAMESPACE" -o custom-columns=NAME:.metadata.name,MODE:.spec.updatePolicy.updateMode --no-headers 2>/dev/null | sed '/^$/d')
  if [[ -z "$VPA_LINES" ]]; then
    echo "❌ namespace 내 VPA 리소스를 찾지 못했습니다. (ns=$NAMESPACE)"
    echo "❌ scen5. VPA 오토스케일링 검증 Fail"; exit 1
  fi
  AUTO_NAME=${AUTO_NAME:-$(echo "$VPA_LINES" | awk '$2=="Auto"{print $1}' | head -n1)}
  INIT_NAME=${INIT_NAME:-$(echo "$VPA_LINES" | awk '$2=="Initial"{print $1}' | head -n1)}
  OFF_NAME=${OFF_NAME:-$(echo "$VPA_LINES" | awk '$2=="Off"{print $1}' | head -n1)}
fi

[[ -z "$AUTO_NAME" ]] && echo "❌ Auto 모드 VPA를 찾지 못했습니다. --vpa-auto로 지정하세요." && exit 1
[[ -z "$INIT_NAME" ]] && echo "❌ Initial 모드 VPA를 찾지 못했습니다. --vpa-initial로 지정하세요." && exit 1
[[ -z "$OFF_NAME" ]] && echo "❌ Off 모드 VPA를 찾지 못했습니다. --vpa-off로 지정하세요." && exit 1

# ----------------------------------------------------------------------------
# AUTO 모드
echo -e "\n---------------------------------------------------------------------"

echo -e "\n+++ VPA-AUTO +++"
echo "-1) (INT-VLA-057)  vpa mode 설정 - auto ) AutoScaling VPA 리소스 생성"
echo " - vpa recommendation 값 확인"

echo -e "\n>> VPA NAME : $AUTO_NAME"
VPA_JSON_A=$( kubectl get vpa -n "$NAMESPACE" "$AUTO_NAME" -o json)
DEPLOYMENT_AUTO_NAME=$(echo "$VPA_JSON_A" | grep -A10 '"targetRef"' | sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)

echo -e "\n>> VPA의 status 확인"
check_vpa_conditions "$VPA_JSON_A"
if [[ $? -ne 0 ]]; then
  echo "❗ 하나 이상의 조건에서 오류가 감지되어 종료합니다."
  exit 1
fi

echo -e "\n[VPA Recommendation 확인]"
RECO_OUT=$(print_vpa_recommendation "$VPA_JSON_A" 2>/dev/null)
echo "$RECO_OUT"
if [[ -z "$RECO_OUT" ]]; then
  echo "❌ VPA Recommendation 조회 실패"
  echo -e "❌ (INT-VLA-057) vpa mode 설정 - auto ) AutoScaling VPA 리소스 생성 : FAIL \n"
  viola_tc_report_append_post "AT-VLA-S05-004" "FAIL" "VPA Recommendation 조회 실패"
  viola_tc_report_append_post "AT-VLA-S05-005" "FAIL" "VPA Recommendation 조회 실패"
  echo ""
  echo "❌ scen5. VPA 오토스케일링 검증 Fail"; exit 1
fi

echo ""
echo -e "\n ✅ (INT-VLA-057)  vpa mode 설정 - auto ) AutoScaling VPA 리소스 생성 : PASS\n"
viola_tc_report_append_post "AT-VLA-S05-004" "PASS" ""
viola_tc_report_append_post "AT-VLA-S05-005" "PASS" ""

echo -e "\n---------------------------------------------------------------------"

echo -e "\n-2) (INT-VLA-056) Deployment  생성"
echo " - deployment recommendation 값 확인"

label_a="app=$DEPLOYMENT_AUTO_NAME"
PODS_A=$( kubectl get pods -n "$NAMESPACE" -l "$label_a" -o jsonpath='{.items[*].metadata.name}')
[[ -z "$PODS_A" ]] && echo "❌ 해당 Deployment의 Pod이 없습니다." && exit 1
for POD in $PODS_A; do
  echo -e "\nPod: $POD"
  pod_yaml=$( kubectl get pod "$POD" -n "$NAMESPACE" -o yaml)
  container=$(echo "$pod_yaml" | grep 'name:' | awk '{print $2}' | head -n1)
  cpu_req=$(echo "$pod_yaml" | grep 'cpu:' | awk '{print $2}' | head -n1)
  mem_req=$(echo "$pod_yaml" | grep 'memory:' | awk '{print $2}' | head -n1)
  mem_req_mi=$(convert_mem "$mem_req")
  printf ">>컨테이너 : %-10s\n  CPU Request: %-6s | Memory Request: %-8s (%s)\n" "$container" "$cpu_req" "$mem_req" "$mem_req_mi"
done

POD1=$(echo "$PODS_A" | awk '{print $1}')
read rec_cpu rec_mem < <(get_target_values "$VPA_JSON_A")
if [[ -z "$rec_cpu" && -z "$rec_mem" ]]; then
  echo "❌ Pod Recommendation(Target) 조회 실패 (VPA Target 비어있음)"
  echo -e "❌ (INT-VLA-056) Deployment  생성 : FAIL \n"
  viola_tc_report_append_post "AT-VLA-S05-001" "FAIL" "Pod Recommendation(Target) 조회 실패 (VPA Target 비어있음)"
  viola_tc_report_append_post "AT-VLA-S05-002" "FAIL" "Pod Recommendation(Target) 조회 실패 (VPA Target 비어있음)"
  viola_tc_report_append_post "AT-VLA-S05-003" "FAIL" "Pod Recommendation(Target) 조회 실패 (VPA Target 비어있음)"
  echo "❌ scen5. VPA 오토스케일링 검증 Fail"; exit 1
else
  echo ">> Recommendation(Target): CPU=$rec_cpu, Memory=$rec_mem"
  echo -e "\n ✅ (INT-VLA-056) Deployment  생성 : PASS\n"
  viola_tc_report_append_post "AT-VLA-S05-001" "PASS" ""
  viola_tc_report_append_post "AT-VLA-S05-002" "PASS" ""
  viola_tc_report_append_post "AT-VLA-S05-003" "PASS" ""
fi

echo -e "\n---------------------------------------------------------------------"

echo -e "\n-3. 매트릭 모니터링 확인"
echo " - 트래픽 과부하 과정이 진행되는 동안 다음의 TC를 VIOLA UI상에서 알림과 매트릭 모니터링을 확인해주세요"
echo "  - 1. (INT-VLA-059) vpa mode 설정 - auto ) pod의 상세 탭에서 매트릭 확인"
echo "  - 2. (INT-VLA-060) vpa mode 설정 - auto ) 대시보드에서 매트릭 모니터링"
echo "  - 3. (INT-VLA-061) vpa mode 설정 - auto ) namespace의 대시보드에서 매트릭 모니터링"
echo "  - 4. (INT-VLA-062) vpa mode 설정 - auto ) 이벤트 모니터링 확인"
echo ""
echo "---------------------------------------------------------------------"

echo -e "\n-4) (INT-VLA-058) vpa mode 설정 - auto ) 검증용 트래픽 과부화 파드 생성 및 테스트"
echo " -> stress tools을 활용한 memory 트래픽 과부하 "
echo "    (${DURATION}s 동안 pod cpu/memory 과부하 (stress-ng))"

run_stress_ng_and_monitor "$NAMESPACE" "$POD1" "$DURATION"
echo -e "\n ✅ (INT-VLA-058) vpa mode 설정 - auto ) 검증용 트래픽 과부화 파드 생성 및 테스트 : PASS\n"
viola_tc_report_append_post "AT-VLA-S05-006" "PASS" ""

echo "---------------------------------------------------------------------"

echo -e "\n-5)(INT-VLA-063) vpa mode 설정 - auto ) vpa recommend 값 확인"
VPA_JSON_A_RETEST=$( kubectl get vpa -n "$NAMESPACE" "$AUTO_NAME" -o json)
RECO_RETEST_OUT=$(print_vpa_recommendation "$VPA_JSON_A_RETEST" 2>/dev/null)
echo "$RECO_RETEST_OUT"

if [[ -z "$RECO_RETEST_OUT" ]]; then
  echo "❌ VPA Recommendation 재조회 실패"
  echo -e "❌ (INT-VLA-063) vpa mode 설정 - auto ) vpa recommend 값 확인 : FAIL \n"
  viola_tc_report_append_post "AT-VLA-S05-007" "FAIL" "VPA Recommendation 재조회 실패"
  echo "❌ scen5. VPA 오토스케일링 검증 Fail"; exit 1
fi

read cpu_before mem_before < <(get_target_values "$VPA_JSON_A")
read cpu_after mem_after < <(get_target_values "$VPA_JSON_A_RETEST")
compare_targets "$cpu_before" "$mem_before" "$cpu_after" "$mem_after"
echo -e "\n ✅ (INT-VLA-063) vpa mode 설정 - auto ) vpa recommend 값 확인 : PASS"
viola_tc_report_append_post "AT-VLA-S05-007" "PASS" ""

echo "---------------------------------------------------------------------"

echo -e "\n-6) (INT-VLA-064) vpa mode 설정 - auto ) pod 삭제 후, vpa recommand 값 적용 확인"
 kubectl delete pod "$POD1" -n "$NAMESPACE"
sleep 40
NEW_POD=$( kubectl get pods -n "$NAMESPACE" -l "$label_a" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}')
[[ -z "$NEW_POD" ]] && echo -e "❌ 새로 생성된 Pod을 찾지 못했습니다.\n" && viola_tc_report_append_post "AT-VLA-S05-008" "FAIL" "새로 생성된 Pod을 찾지 못했습니다." && exit 1
echo "새로 생성된 Pod: $NEW_POD"
compare_request_to_target "$cpu_after" "$mem_after" "$NEW_POD" "$NAMESPACE" "$AUTO_NAME"
echo -e "\n ✅ (INT-VLA-064) vpa mode 설정 - auto ) pod 삭제 후, vpa recommand 값 적용 확인 : PASS\n"
viola_tc_report_append_post "AT-VLA-S05-008" "PASS" ""

echo "---------------------------------------------------------------------"

echo -e "\n-7) (INT-VLA-065) vpa mode 설정 - auto ) 대시보드의 매트릭 모니터링"
echo " - 5분간 대기 하는 동안 VIOLA UI상에서 매트릭 모니터링을 확인해주세요"
echo " >>확인 point : cpu/memory 리소스 사용량 그래프가 안정화되는지(낮아졌는지) 확인"

TOTAL_SECONDS=300
echo -e "\n⏳ 5분 카운트다운 시작합니다..."
while [[ $TOTAL_SECONDS -gt 0 ]]; do
  MIN=$((TOTAL_SECONDS / 60)); SEC=$((TOTAL_SECONDS % 60)); printf "\r - 남은 시간: %02d:%02d " "$MIN" "$SEC"; sleep 1; ((TOTAL_SECONDS--));
done
echo -e "\n---------------------------------------------------------------------"

# ----------------------------------------------------------------------------
# INITIAL 모드

echo -e "\n+++ VPA-INIT +++"
echo "-1) (INT-VLA-066) vpa mode 설정 - initial"
echo " - vpa recommendation 값 확인"

echo -e "\n>> VPA NAME : $INIT_NAME"
VPA_JSON_B=$( kubectl get vpa -n "$NAMESPACE" "$INIT_NAME" -o json)
DEPLOYMENT_INITIAL_NAME=$(echo "$VPA_JSON_B" | grep -A10 '"targetRef"' | sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)

echo -e "\n>> VPA의 status 확인"
check_vpa_conditions "$VPA_JSON_B"
if [[ $? -ne 0 ]]; then
  echo "❗ 하나 이상의 조건에서 오류가 감지되어 종료합니다."
  exit 1
fi

echo -e "\n[VPA Recommendation]"
RECO_OUT=$(print_vpa_recommendation "$VPA_JSON_B" 2>/dev/null)
echo "$RECO_OUT"
if [[ -z "$RECO_OUT" ]]; then
  echo "❌ VPA Recommendation 조회 실패"
  echo -e "❌ (INT-VLA-066) vpa mode 설정 - initial : FAIL \n"
  viola_tc_report_append_post "AT-VLA-S05-009" "FAIL" "VPA Recommendation 조회 실패"
  viola_tc_report_append_post "AT-VLA-S05-010" "FAIL" "VPA Recommendation 조회 실패"
  echo "❌ scen5. VPA 오토스케일링 검증 Fail"; exit 1
fi
echo ""
echo -e "\n ✅ (INT-VLA-066) vpa mode 설정 - initial : PASS\n"
viola_tc_report_append_post "AT-VLA-S05-009" "PASS" ""
viola_tc_report_append_post "AT-VLA-S05-010" "PASS" ""

echo -e "\n---------------------------------------------------------------------"

echo -e "\n-2) (INT-VLA-067) vpa mode 설정 - initial인 vpa와 연결될 deployment 생성"
echo " - deployment recommendation 값 확인"

label_b="app=$DEPLOYMENT_INITIAL_NAME"
PODS_B=$( kubectl get pods -n "$NAMESPACE" -l "$label_b" -o jsonpath='{.items[*].metadata.name}')
[[ -z "$PODS_B" ]] && echo -e "❌ 해당 Deployment의 Pod이 없습니다.\n" && viola_tc_report_append_post "AT-VLA-S05-011" "FAIL" "해당 Deployment의 Pod이 없습니다." && viola_tc_report_append_post "AT-VLA-S05-012" "FAIL" "해당 Deployment의 Pod이 없습니다." && viola_tc_report_append_post "AT-VLA-S05-013" "FAIL" "해당 Deployment의 Pod이 없습니다." && exit 1

for POD in $PODS_B; do
  echo -e "\nPod: $POD"
  pod_yaml=$( kubectl get pod "$POD" -n "$NAMESPACE" -o yaml)
  container=$(echo "$pod_yaml" | grep 'name:' | awk '{print $2}' | head -n1)
  cpu_req=$(echo "$pod_yaml" | grep 'cpu:' | awk '{print $2}' | head -n1)
  mem_req=$(echo "$pod_yaml" | grep 'memory:' | awk '{print $2}' | head -n1)
  mem_req_mi=$(convert_mem "$mem_req")
  printf ">>컨테이너 : %-10s\n  CPU Request: %-6s | Memory Request: %-8s (%s)\n" "$container" "$cpu_req" "$mem_req" "$mem_req_mi"
done

POD2=$(echo "$PODS_B" | awk '{print $1}')
read rec_cpu rec_mem < <(get_target_values "$VPA_JSON_B")
if [[ -z "$rec_cpu" && -z "$rec_mem" ]]; then
  echo "❌ Pod Recommendation(Target) 조회 실패 (VPA Target 비어있음)"
  echo -e "❌ (INT-VLA-067) vpa mode 설정 - initial인 vpa와 연결될 deployment 생성 : FAIL \n"
  viola_tc_report_append_post "AT-VLA-S05-011" "FAIL" "Pod Recommendation(Target) 조회 실패 (VPA Target 비어있음)"
  viola_tc_report_append_post "AT-VLA-S05-012" "FAIL" "Pod Recommendation(Target) 조회 실패 (VPA Target 비어있음)"
  viola_tc_report_append_post "AT-VLA-S05-013" "FAIL" "Pod Recommendation(Target) 조회 실패 (VPA Target 비어있음)"
  echo "❌ scen5. VPA 오토스케일링 검증 Fail"; exit 1
fi
echo ">> Recommendation(Target): CPU=$rec_cpu, Memory=$rec_mem"

echo -e "\n ✅ (INT-VLA-067) vpa mode 설정 - initial인 vpa와 연결될 deployment 생성 : PASS\n"
viola_tc_report_append_post "AT-VLA-S05-011" "PASS" ""
viola_tc_report_append_post "AT-VLA-S05-012" "PASS" ""
viola_tc_report_append_post "AT-VLA-S05-013" "PASS" ""

echo -e "\n---------------------------------------------------------------------"

echo -e "\n-3) (INT-VLA-068) vpa mode 설정 - initial ) 검증용 트래픽 과부화 파드 생성 및 테스트"
echo " -> stress tools을 활용한 memory 트래픽 과부하"
echo "    (${DURATION}s 동안 pod cpu/memory 과부하 (stress-ng))"
run_stress_ng_and_monitor "$NAMESPACE" "$POD2" "$DURATION"
echo -e "\n ✅ (INT-VLA-068) vpa mode 설정 - initial ) 검증용 트래픽 과부화 파드 생성 및 테스트 : PASS"
viola_tc_report_append_post "AT-VLA-S05-014" "PASS" ""
echo -e "\n---------------------------------------------------------------------"

echo -e "\n-4) (INT-VLA-069) vpa mode 설정 - initial ) vpa recommend 값 확인"
VPA_JSON_B_RETEST=$( kubectl get vpa -n "$NAMESPACE" "$INIT_NAME" -o json)
RECO_RETEST_OUT=$(print_vpa_recommendation "$VPA_JSON_B_RETEST" 2>/dev/null)
echo "$RECO_RETEST_OUT"
if [[ -z "$RECO_RETEST_OUT" ]]; then
  echo "❌ VPA Recommendation 재조회 실패"
  echo -e "❌ (INT-VLA-069) vpa mode 설정 - initial ) vpa recommend 값 확인 : FAIL \n"
  viola_tc_report_append_post "AT-VLA-S05-015" "FAIL" "VPA Recommendation 재조회 실패"
  echo "❌ scen5. VPA 오토스케일링 검증 Fail"; exit 1
fi

read cpu_before mem_before < <(get_target_values "$VPA_JSON_B")
read cpu_after mem_after < <(get_target_values "$VPA_JSON_B_RETEST")
compare_targets "$cpu_before" "$mem_before" "$cpu_after" "$mem_after"
echo -e "\n ✅ (INT-VLA-069) vpa mode 설정 - initial ) vpa recommend 값 확인 : PASS \n"
viola_tc_report_append_post "AT-VLA-S05-015" "PASS" ""
echo -e "\n---------------------------------------------------------------------"

echo -e "\n-5) (INT-VLA-070) vpa mode 설정 - initial ) replica 수를 늘려서 새로 생성된 pod에 vpa의 recommand 값이 적용되는지 확인"
scale_deployment "$NAMESPACE" "$DEPLOYMENT_INITIAL_NAME" 2
sleep 20

NEW_POD_B=$( kubectl get pods -n "$NAMESPACE" -l "$label_b" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}')
[[ -z "$NEW_POD_B" ]] && echo -e "❌ 새로 생성된 Pod을 찾지 못했습니다.\n" && viola_tc_report_append_post "AT-VLA-S05-016" "FAIL" "새로 생성된 Pod을 찾지 못했습니다." && exit 1

pod_yaml=$( kubectl get pod "$NEW_POD_B" -n "$NAMESPACE" -o yaml)
container=$(echo "$pod_yaml" | grep 'name:' | awk '{print $2}' | head -n1)
cpu_req=$(echo "$pod_yaml" | grep 'cpu:' | awk '{print $2}' | head -n1)
mem_req=$(echo "$pod_yaml" | grep 'memory:' | awk '{print $2}' | head -n1)
mem_req_mi=$(convert_mem "$mem_req")

echo ""
printf ">>컨테이너 : %-10s\n  CPU Request: %-6s | Memory Request: %-8s (%s)\n" "$container" "$cpu_req" "$mem_req" "$mem_req_mi"
compare_request_to_target "$cpu_after" "$mem_after" "$NEW_POD_B" "$NAMESPACE" "$INIT_NAME"

echo -e "\n ✅ (INT-VLA-070) vpa mode 설정 - initial ) replica 수를 늘려서 새로 생성된 pod에 vpa의 recommand 값이 적용되는지 확인 : PASS\n"
viola_tc_report_append_post "AT-VLA-S05-016" "PASS" ""
echo -e "\n---------------------------------------------------------------------"

# ----------------------------------------------------------------------------
# OFF 모드

echo -e "\n+++ VPA-OFF +++"
echo "-1) (INT-VLA-071) vpa mode 설정 - Off"
echo " - vpa recommendation 값 확인"

echo -e "\n>> VPA NAME : $OFF_NAME"
VPA_JSON_C=$( kubectl get vpa -n "$NAMESPACE" "$OFF_NAME" -o json)
DEPLOYMENT_OFF_NAME=$(echo "$VPA_JSON_C" | grep -A10 '"targetRef"' | sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)

echo -e "\n>> VPA의 status 확인"
check_vpa_conditions "$VPA_JSON_C"
if [[ $? -ne 0 ]]; then
  echo "❗ 하나 이상의 조건에서 오류가 감지되어 종료합니다."
  exit 1
fi

echo -e "\n[VPA Recommendation]"
RECO_OUT=$(print_vpa_recommendation "$VPA_JSON_C" 2>/dev/null)
echo "$RECO_OUT"
if [[ -z "$RECO_OUT" ]]; then
  echo "❌ VPA Recommendation 조회 실패"
  echo -e "❌ (INT-VLA-071) vpa mode 설정 - Off : FAIL \n"
  viola_tc_report_append_post "AT-VLA-S05-017" "FAIL" "VPA Recommendation 조회 실패"
  viola_tc_report_append_post "AT-VLA-S05-018" "FAIL" "VPA Recommendation 조회 실패"
  echo "❌ scen5. VPA 오토스케일링 검증 Fail"; exit 1
fi

echo ""
echo -e "\n ✅ (INT-VLA-071) vpa mode 설정 - Off : PASS\n"
viola_tc_report_append_post "AT-VLA-S05-017" "PASS" ""
viola_tc_report_append_post "AT-VLA-S05-018" "PASS" ""
echo -e "\n---------------------------------------------------------------------"

echo -e "\n-2) (INT-VLA-072) vpa mode 설정 - Off인 vpa와 연결될 deployment 생성"
echo " - deployment recommendation 값 확인"

label_c="app=$DEPLOYMENT_OFF_NAME"
PODS_C=$( kubectl get pods -n "$NAMESPACE" -l "$label_c" -o jsonpath='{.items[*].metadata.name}')
[[ -z "$PODS_C" ]] && echo -e "❌ 해당 Deployment의 Pod이 없습니다.\n" && viola_tc_report_append_post "AT-VLA-S05-019" "FAIL" "해당 Deployment의 Pod이 없습니다." && viola_tc_report_append_post "AT-VLA-S05-020" "FAIL" "해당 Deployment의 Pod이 없습니다." && viola_tc_report_append_post "AT-VLA-S05-021" "FAIL" "해당 Deployment의 Pod이 없습니다." && exit 1

for POD in $PODS_C; do
  echo -e "\nPod: $POD"
  pod_yaml=$( kubectl get pod "$POD" -n "$NAMESPACE" -o yaml)
  container=$(echo "$pod_yaml" | grep 'name:' | awk '{print $2}' | head -n1)
  cpu_req=$(echo "$pod_yaml" | grep 'cpu:' | awk '{print $2}' | head -n1)
  mem_req=$(echo "$pod_yaml" | grep 'memory:' | awk '{print $2}' | head -n1)
  mem_req_mi=$(convert_mem "$mem_req")
  printf ">>컨테이너 : %-10s\n  CPU Request: %-6s | Memory Request: %-8s (%s)\n" "$container" "$cpu_req" "$mem_req" "$mem_req_mi"
done

POD3=$(echo "$PODS_C" | awk '{print $1}')
read rec_cpu rec_mem < <(get_target_values "$VPA_JSON_C")
if [[ -z "$rec_cpu" && -z "$rec_mem" ]]; then
  echo "❌ Pod Recommendation(Target) 조회 실패 (VPA Target 비어있음)"
  echo -e "❌ (INT-VLA-072) vpa mode 설정 - Off인 vpa와 연결될 deployment 생성 : FAIL \n"
  viola_tc_report_append_post "AT-VLA-S05-019" "FAIL" "Pod Recommendation(Target) 조회 실패 (VPA Target 비어있음)"
  viola_tc_report_append_post "AT-VLA-S05-020" "FAIL" "Pod Recommendation(Target) 조회 실패 (VPA Target 비어있음)"
  viola_tc_report_append_post "AT-VLA-S05-021" "FAIL" "Pod Recommendation(Target) 조회 실패 (VPA Target 비어있음)"
  echo "❌ scen5. VPA 오토스케일링 검증 Fail"; exit 1
fi
echo ">> Recommendation(Target): CPU=$rec_cpu, Memory=$rec_mem"

echo -e "\n ✅ (INT-VLA-072) vpa mode 설정 - Off인 vpa와 연결될 deployment 생성 : PASS\n"
viola_tc_report_append_post "AT-VLA-S05-019" "PASS" ""
viola_tc_report_append_post "AT-VLA-S05-020" "PASS" ""
viola_tc_report_append_post "AT-VLA-S05-021" "PASS" ""

echo -e "\n---------------------------------------------------------------------"

echo -e "\n-3) (INT-VLA-073) vpa mode 설정 - Off) 검증용 트래픽 과부화 파드 생성 및 테스트"
echo " -> stress tools을 활용한 memory 트래픽 과부하"
echo "    (${DURATION}s 동안 pod cpu/memory 과부하 (stress-ng))"
run_stress_ng_and_monitor "$NAMESPACE" "$POD3" "$DURATION"
echo -e "\n ✅ (INT-VLA-073) vpa mode 설정 - Off ) 검증용 트래픽 과부화 파드 생성 및 테스트 : PASS\n"
viola_tc_report_append_post "AT-VLA-S05-022" "PASS" ""

echo -e "\n---------------------------------------------------------------------"

echo -e "\n-4) (INT-VLA-074) vpa mode 설정 - Off) vpa recommend 값 확인"
VPA_JSON_C_RETEST=$( kubectl get vpa -n "$NAMESPACE" "$OFF_NAME" -o json)
RECO_RETEST_OUT=$(print_vpa_recommendation "$VPA_JSON_C_RETEST" 2>/dev/null)
echo "$RECO_RETEST_OUT"

if [[ -z "$RECO_RETEST_OUT" ]]; then
  echo "❌ VPA Recommendation 재조회 실패"
  echo -e "❌ (INT-VLA-074) vpa mode 설정 - Off ) vpa recommend 값 확인 : FAIL \n"
  viola_tc_report_append_post "AT-VLA-S05-023" "FAIL" "VPA Recommendation 재조회 실패"
  echo "❌ scen5. VPA 오토스케일링 검증 Fail"; exit 1
fi

read cpu_before mem_before < <(get_target_values "$VPA_JSON_C")
read cpu_after mem_after < <(get_target_values "$VPA_JSON_C_RETEST")
compare_targets "$cpu_before" "$mem_before" "$cpu_after" "$mem_after"
echo -e "\n ✅ (INT-VLA-074) vpa mode 설정 - Off ) vpa recommend 값 확인 : PASS\n"
viola_tc_report_append_post "AT-VLA-S05-023" "PASS" ""

echo -e "\n---------------------------------------------------------------------"

echo -e "\n-5) (INT-VLA-075) vpa mode 설정 - Off) replica 수를 늘려서 새로 생성된 pod에 vpa의 recommand 값이 적용되는지 확인"
scale_deployment "$NAMESPACE" "$DEPLOYMENT_OFF_NAME" 2
sleep 20

NEW_POD_C=$( kubectl get pods -n "$NAMESPACE" -l "$label_c" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}')
[[ -z "$NEW_POD_C" ]] && echo -e "❌ 새로 생성된 Pod을 찾지 못했습니다.\n" && viola_tc_report_append_post "AT-VLA-S05-024" "FAIL" "새로 생성된 Pod을 찾지 못했습니다." && exit 1

pod_yaml=$( kubectl get pod "$NEW_POD_C" -n "$NAMESPACE" -o yaml)
container=$(echo "$pod_yaml" | grep 'name:' | awk '{print $2}' | head -n1)
cpu_req=$(echo "$pod_yaml" | grep 'cpu:' | awk '{print $2}' | head -n1)
mem_req=$(echo "$pod_yaml" | grep 'memory:' | awk '{print $2}' | head -n1)
mem_req_mi=$(convert_mem "$mem_req")

echo ""
printf ">>컨테이너 : %-10s\n  CPU Request: %-6s | Memory Request: %-8s (%s)\n" "$container" "$cpu_req" "$mem_req" "$mem_req_mi"
compare_request_to_target "$cpu_after" "$mem_after" "$NEW_POD_C" "$NAMESPACE" "$OFF_NAME"

echo -e "\n ✅ (INT-VLA-075) vpa mode 설정 - Off) replica 수를 늘려서 새로 생성된 pod에 vpa의 recommand 값이 적용되는지 확인 : PASS"
viola_tc_report_append_post "AT-VLA-S05-024" "PASS" ""
echo -e "\n---------------------------------------------------------------------"

echo ""
echo -e "\n✅ scen5. VPA 기반 오토스케일링 검증 PASS"
if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_write_final >/dev/null 2>&1; then
  tc_report_write_final && echo "📊 TC 리포트 CSV 갱신: ${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}"
fi
exit 0
