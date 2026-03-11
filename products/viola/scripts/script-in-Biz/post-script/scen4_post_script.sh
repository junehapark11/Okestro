#!/bin/bash

# 로깅 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$(dirname "$SCRIPT_DIR")")"
source "$PROJECT_ROOT/scripts/common/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true
TIMESTAMP_INSTANCE="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
SCENARIO_NAME_DISPLAY="scen4. HPA 기반 오토스케일링 검증 (post-script)"
LOG_DIR_EFFECTIVE="${LOG_POST_DIR:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/post}"
LOG_FILE_PATH="$([[ "$LOG_DIR_EFFECTIVE" = /* ]] && echo "${LOG_DIR_EFFECTIVE}" || echo "$PROJECT_ROOT/${LOG_DIR_EFFECTIVE}")/scenario_4_post_${TIMESTAMP_INSTANCE}.log"
if command -v init_logging >/dev/null 2>&1; then
  init_logging "$LOG_FILE_PATH" "$SCENARIO_NAME_DISPLAY"
  trap 'end_logging' EXIT
fi

# kubectl 실행 래퍼 ( PATH 이슈 대응)
KUBECTL_BIN="$(command -v kubectl 2>/dev/null || true)"
if [[ -z "$KUBECTL_BIN" ]]; then
  echo "❌ kubectl 명령을 찾을 수 없습니다. PATH를 확인하세요."
  echo "❌ scen4. HPA 기반 오토스케일링 검증 Fail"
  exit 1
fi

# 입력/옵션 파싱
NAMESPACE="$1"
shift || true
if [[ -z "$NAMESPACE" ]]; then
  echo "사용법: $0 <NAMESPACE> [--deploy NAME | --label app=VALUE] [--hpa NAME] [--duration SEC]"
  echo "❌ scen4. HPA 기반 오토스케일링 검증 Fail"
  exit 1
fi

DEPLOYMENT_NAME_ARG=""; LABEL_SELECTOR_ARG=""; HPA_NAME_ARG=""; DURATION=180
while [[ $# -gt 0 ]]; do
  case "$1" in
    --deploy|-d) DEPLOYMENT_NAME_ARG="$2"; shift 2 ;;
    --label|-l) LABEL_SELECTOR_ARG="$2"; shift 2 ;;
    --hpa) HPA_NAME_ARG="$2"; shift 2 ;;
    --duration) DURATION="$2"; shift 2 ;;
    *) shift ;;
  esac
done

clear
echo "📥 시나리오 4 HPA 기반 오토스케일링 검증을 시작합니다."
echo ""

# 공통 함수들 -------------------------------------------------------
check_hpa_conditions() {
  local hpa_json="$1"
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
        if [[ "$status" == "False" && "$type" == "ScalingActive" ]]; then
          echo -e "❌ type: $type"; echo -e "--status: $status"; echo -e "--message: $message\n"; has_error=1
        else
          echo -e "✅ type: $type"; echo -e "--status: $status"; echo -e "--message: $message\n"
        fi
      fi
      type=""; status=""; message=""
    fi
  done <<< "$(echo "$hpa_json" | grep -A25 '"conditions"')"
  return $has_error
}

run_stress_ng_and_monitor() {
  local namespace=$1
  local pod=$2
  local duration=${3:-$DURATION}
  local cpu_workers=2
  local vm_instances=1
  local vm_bytes="600M"
  local interval=10
  local metric_delay=10

  #cpu+mem 동시 부하 (stress-ng --cpu 2 --vm 1 --vm-bytes 600M --timeout 180s)
  echo -e "\n▶️ Pod($pod)에 부하 시작: ($duration)s 동안 stress-ng 실행 중...\n"
   kubectl exec -n "$namespace" "$pod" -- sh -c \
    "nohup stress-ng --cpu $cpu_workers --vm $vm_instances --vm-bytes $vm_bytes --timeout $duration > /dev/null 2>&1 & true"
  echo -e "⏳ 메트릭 수집 대기 (- ($metric_delay)s 간격으로 진행)...\n"
  sleep "$metric_delay"

  echo -e "\n>> POD 내 프로세스 확인 \n"
   kubectl exec -n "$namespace" "$pod" -- ps -ef

  local STRESS_CHECK=$( kubectl exec -n "$namespace" "$pod" -- ps -ef | grep "[s]tress-ng" | head -n 1 | awk '{for (i=8; i<=NF; i++) printf $i " "; print ""}')
  [[ -z "$STRESS_CHECK" ]] && STRESS_CHECK="(no process)"

  printf "\n>> 실시간 리소스 모니터링 (간격 $interval s)\n"
  printf "%-8s │ %-50s │ %-10s │ %-12s │ %s\n" "TIME" "POD NAME" "CPU" "MEMORY" "STRESS CMD"
   printf -- "─────────┼────────────────────────────────────────────────────┼────────────┼──────────────┼───────────────────────────────\n"

  local END_TIME=$((SECONDS + duration))
  while [[ $SECONDS -lt $END_TIME ]]; do
    local NOW=$(date +%H:%M:%S)
    local STATS=""
    # metrics-server 지연을 고려해 최대 5회 재시도
    for attempt in 1 2 3 4 5; do
      STATS=$( kubectl top pod "$pod" -n "$namespace" --no-headers 2>/dev/null)
      [[ -n "$STATS" ]] && break
      sleep 2
    done
    local CPU="N/A"; local MEM="N/A"
    if [[ -n "$STATS" ]]; then
      CPU=$(echo "$STATS" | awk '{print $2}')
      MEM=$(echo "$STATS" | awk '{print $3}')
    fi
    printf "%-8s │ %-50s │ %-10s │ %-12s │ %s\n" "$NOW" "$pod" "$CPU" "$MEM" "$STRESS_CHECK"
    sleep "$interval"
  done
  echo -e "\n✅ stress-ng 테스트 및 리소스 모니터링 종료."
}

check_running_pods() {
  local namespace="$1"; local selector="$2"; local expected_count="$3"; local stage_label="$4"; local expected_alt="$5"
  echo -e "\n++POD 확인 ++"
  echo "> Using label selector: $selector"
  local running_pods=$( kubectl get pods -n "$namespace" -l "$selector" --field-selector=status.phase=Running -o custom-columns=NAME:.metadata.name --no-headers 2>/dev/null)
  local pod_count=$(echo "$running_pods" | grep -c '^')
  echo -e "\n✅ Running Pod Count: $pod_count"
  echo "---> Pod Names:"; echo "$running_pods"

  if [[ -n "$expected_count" ]]; then
    if [[ "$pod_count" -eq "$expected_count" || ( -n "$expected_alt" && "$pod_count" -eq "$expected_alt" ) ]]; then
      if [[ -n "$expected_alt" ]]; then
        echo "✅ Running Pod Count in {$expected_count,$expected_alt} : PASS"
      else
        echo "✅ Running Pod Count == $expected_count : PASS"
      fi
    else
      echo "❌ Running Pod Count ($pod_count) != $expected_count : FAIL"
      [[ -n "$stage_label" ]] && echo "❌ ${stage_label} : FAIL"
      echo "❌ scen4. HPA 기반 오토스케일링 검증 Fail"
      exit 1
    fi
  fi
}

# 대상 Deployment/라벨 결정 -------------------------------------------------------
LABEL_SELECTOR=""
if [[ -n "$DEPLOYMENT_NAME_ARG" ]]; then
  # 배포의 selector에서 라벨 추출
  label_key=$( kubectl get deployment "$DEPLOYMENT_NAME_ARG" -n "$NAMESPACE" -o jsonpath='{.spec.selector.matchLabels}' | grep -o '"[^"]*"' | head -n 1 | tr -d '"')
  label_value=$( kubectl get deployment "$DEPLOYMENT_NAME_ARG" -n "$NAMESPACE" -o jsonpath="{.spec.selector.matchLabels.$label_key}")
  LABEL_SELECTOR="$label_key=$label_value"
elif [[ -n "$LABEL_SELECTOR_ARG" ]]; then
  LABEL_SELECTOR="$LABEL_SELECTOR_ARG"
else
  LABEL_SELECTOR="app=autoscale"
fi

POD_TARGET=$( kubectl get pod -n "$NAMESPACE" -l "$LABEL_SELECTOR" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | head -n1)
if [[ -z "$POD_TARGET" ]]; then
  echo "❌ 대상 파드를 찾지 못했습니다. selector=$LABEL_SELECTOR"
  echo "❌ scen4. HPA 기반 오토스케일링 검증 Fail"; exit 1
fi
echo "- 대상 파드: $POD_TARGET (selector: $LABEL_SELECTOR)"

# HPA 대상 결정 -------------------------------------------------------
if [[ -z "$HPA_NAME_ARG" ]]; then
  HPA_NAME_ARG=$( kubectl get hpa -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | head -n1)
fi
if [[ -z "$HPA_NAME_ARG" ]]; then
  echo "❌ HPA 리소스를 찾지 못했습니다."
  echo "❌ scen4. HPA 기반 오토스케일링 검증 Fail"; exit 1
fi
echo "- 대상 HPA: $HPA_NAME_ARG"

echo "---------------------------------------------------------------------"
echo -e "\n📋 1. HPA 상태 확인"
HPA_JSON=$( kubectl get hpa -n "$NAMESPACE" "$HPA_NAME_ARG" -o json)
check_hpa_conditions "$HPA_JSON" || true
echo ""

echo "---------------------------------------------------------------------"
echo "2. [Warning] Test 수행 전, cmp configuration에서 알림설정을 완료했는지 확인해주세요"
echo "- 임계치에 다달았을때 발생할 알림 설정"
echo "  (1) 알림을 받을 사용자 그룹 설정"
echo "   - GNB > Configuratuin > 이벤트 관리 > 수신자 그룹 설정 > Admin > 조직사용자 선택 > 수신받을 사용자 선택"
echo "  (2) 알림 내용 설정"
echo "   - GNB > Configuratuin > 이벤트 관리 > 이벤트 정책 설정 > admin > 이벤트 선택 > viola 관련 이벤트 선택 > 발송채널설정 ) email, portal"
echo ""

echo "---------------------------------------------------------------------"
echo "3. 알림, 매트릭 모니터링 확인"
echo " - 트래픽 과부하 과정이 진행되는 동안 다음의 TC를 VIOLA UI상에서 알림과 매트릭 모니터링을 확인해주세요"
echo "  - 1. (BQA-T196) 설정한 임계치 도달 시, 알림 동작 확인"
echo "  - 2. (BQA-T197) pod의 상세 탭에서 매트릭 확인"
echo "  - 3. (BQA-T198) 대시보드에서 매트릭 모니터링"
echo "  - 4. (BQA-T199) namespace의 대시보드에서 매트릭 모니터링"
echo "  - 5. (BQA-T200) 이벤트 모니터링 확인"
echo ""

echo "---------------------------------------------------------------------"

echo -e "\n📋  4. (BQA-T206)vpa mode 설정 - auto ) 검증용 트래픽 과부화 파드 생성 및 테스트"
echo "  -> (1) stress tools을 활용한 memory 트래픽 과부하 (duration=${DURATION}s)"
run_stress_ng_and_monitor "$NAMESPACE" "$POD_TARGET" "$DURATION"

# Stage 3: 부하 직후 러닝 파드가 정확히 10개인지 확인 (BQA-T206)
check_running_pods "$NAMESPACE" "$LABEL_SELECTOR" 10 "(BQA-T206)vpa mode 설정 - auto ) 검증용 트래픽 과부화 파드 생성 및 테스트"
stress_pod=$( kubectl get pods -n "$NAMESPACE" -l "$LABEL_SELECTOR" --field-selector=status.phase=Running --no-headers | wc -l)

echo ""
echo "✅ (BQA-T206)vpa mode 설정 - auto ) 검증용 트래픽 과부화 파드 생성 및 테스트 : PASS"
echo ""

echo "---------------------------------------------------------------------"
echo -e "\n📋 5. 스케일 인 관찰 (8분 대기)"
echo " - (BQA-T201)검증용 파드 제거 및 확인 - (1) stress tools을 활용한 memory 트래픽 과부하 "
echo " - (BQA-T202)검증용 파드 제거 및 확인 - (2) while문을 활용한 cpu 트래픽 과부하 "
echo ""

TOTAL_SECONDS=480
echo -e ">> HPA는 일반적으로 5분 간격으로 scale down을 시도합니다. \n POD 감소 확인을위해 8분 카운트다운 시작합니다..."
while [[ $TOTAL_SECONDS -gt 0 ]]; do
  MIN=$((TOTAL_SECONDS / 60)); SEC=$((TOTAL_SECONDS % 60)); printf "\r - 남은 시간: %02d:%02d " "$MIN" "$SEC"; sleep 1; ((TOTAL_SECONDS--));
done

#부하 종료 후 스케일 인 할때 pod수가 1개 or 2개면 pass
check_running_pods "$NAMESPACE" "$LABEL_SELECTOR" 1 "(BQA-T201)검증용 파드 제거 및 확인 - (1) stress tools을 활용한 memory 트래픽 과부하" 2
check_running_pods "$NAMESPACE" "$LABEL_SELECTOR" 1 "(BQA-T202)검증용 파드 제거 및 확인 - (2) while문을 활용한 cpu 트래픽 과부하" 2
normal_pod=$( kubectl get pods -n "$NAMESPACE" -l "$LABEL_SELECTOR" --field-selector=status.phase=Running --no-headers | wc -l)

if [[ "$stress_pod" -gt "$normal_pod" ]]; then
  echo -e "\n==> 부하 후 스케일 인 확인: PASS"
  echo " - (BQA-T201)검증용 파드 제거 및 확인 - (1) stress tools을 활용한 memory 트래픽 과부하 : PASS"
  echo " - (BQA-T202)검증용 파드 제거 및 확인 - (2) while문을 활용한 cpu 트래픽 과부하 : PASS"
  echo ""
  echo -e "✅ scen4. HPA 기반 오토스케일링 검증 PASS"
  exit 0
else
  echo -e "\n==> 스케일 인이 감지되지 않았습니다. (부하 후 Pod 수=$stress_pod, 현재=$normal_pod)"
  echo " - (BQA-T201)검증용 파드 제거 및 확인 - (1) stress tools을 활용한 memory 트래픽 과부하 : FAIL"
  echo " - (BQA-T202)검증용 파드 제거 및 확인 - (2) while문을 활용한 cpu 트래픽 과부하 : FAIL"
  echo ""
  echo -e "❌ scen4. HPA 기반 오토스케일링 검증 Fail"
  exit 1
fi


