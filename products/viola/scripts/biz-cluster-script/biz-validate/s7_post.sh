#!/bin/bash

# 로깅 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/scripts/common/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true

TIMESTAMP_INSTANCE="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
SCENARIO_NAME_DISPLAY="scen7. 서비스 메시 구성 및 연결 확인 검증 (post-script)"
LOG_DIR_EFFECTIVE="${LOG_POST_DIR:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/post}"
LOG_FILE_PATH="$([[ "$LOG_DIR_EFFECTIVE" = /* ]] && echo "${LOG_DIR_EFFECTIVE}" || echo "$PROJECT_ROOT/${LOG_DIR_EFFECTIVE}")/scenario_7_post_${TIMESTAMP_INSTANCE}.log"
if command -v init_logging >/dev/null 2>&1; then
  init_logging "$LOG_FILE_PATH" "$SCENARIO_NAME_DISPLAY"
  trap 'end_logging' EXIT
fi

# kubectl 실행 래퍼 ( PATH 이슈 대응)
KUBECTL_BIN="$(command -v kubectl 2>/dev/null || true)"
if [[ -z "$KUBECTL_BIN" ]]; then
  echo "❌ kubectl 명령을 찾을 수 없습니다. PATH를 확인하세요."
  echo "❌ scen7. 서비스 메시 구성 및 연결 확인 검증 Fail"
  exit 1
fi

# 변수 설정 및 옵션 파싱 (scen1과 유사한 방식)
NAMESPACE="$1"
COUNT=10  # curl 요청 횟수

if [[ -z "$NAMESPACE" ]]; then
  echo "사용법: $0 <NAMESPACE> [--deploy NAME | --label app=VALUE | --prefix PREFIX]"
  echo "❌ scen7. 서비스 메시 구성 및 연결 확인 검증 Fail"
  exit 1
fi

shift || true
DEPLOYMENT_NAME_ARG=""
LABEL_SELECTOR_ARG=""
PREFIX_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --deploy|-d)
      DEPLOYMENT_NAME_ARG="$2"; shift 2 ;;
    --label|-l)
      LABEL_SELECTOR_ARG="$2"; shift 2 ;;
    --prefix|-p)
      PREFIX_ARG="$2"; shift 2 ;;
    *)
      shift ;;
  esac
done

clear
echo "📥 시나리오 7 리소스 생성 완료 후, 서비스 메시 구성 및 연결 확인 검증을 시작합니다."

# 대상 Deployment 및 라벨 결정 
DEPLOYMENT_NAME="$DEPLOYMENT_NAME_ARG"
LABEL_VALUE=""
if [ -n "$DEPLOYMENT_NAME" ]; then
  LABEL_VALUE=$( kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.template.metadata.labels.app}' 2>/dev/null)
else
  if [ -n "$LABEL_SELECTOR_ARG" ]; then
    DEPLOYMENT_NAME=$( kubectl get deploy -n "$NAMESPACE" -l "$LABEL_SELECTOR_ARG" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}' 2>/dev/null)
    LABEL_VALUE=$(echo "$LABEL_SELECTOR_ARG" | sed -n 's/^app=\(.*\)$/\1/p')
  elif [ -n "$PREFIX_ARG" ]; then
    DEPLOYMENT_NAME=$( kubectl get deploy -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -E "^${PREFIX_ARG}.*-deployment$" | tail -n1)
    LABEL_VALUE="$DEPLOYMENT_NAME"
  else
    DEPLOYMENT_NAME=$( kubectl get deploy -n "$NAMESPACE" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}' 2>/dev/null)
    LABEL_VALUE=$( kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.template.metadata.labels.app}' 2>/dev/null)
  fi
fi

[ -z "$LABEL_VALUE" ] && LABEL_VALUE="$DEPLOYMENT_NAME"
LABEL_FULL=""
if [[ -n "$LABEL_VALUE" ]]; then
  LABEL_FULL="app=$LABEL_VALUE"
  echo ">> 리소스 라벨(필터): $LABEL_FULL"
  echo ""
fi


# 1) 네임스페이스 라벨 상태 확인
echo "📋 1. istio 리소스 확인"
echo -e "\n-1) namespace의 istio 주입 라벨 확인"
 kubectl get ns --show-labels -n "$NAMESPACE" | grep istio || true
echo ""

# 2) 컴포넌트 생성 확인
echo -e "\n-2) service-mesh component 생성확인"
echo ">> deploy, service configmap, service-mesh(virtual service, gateway, destinationRule)"
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
 kubectl get configmap,deploy,svc -n "$NAMESPACE" || true
echo -e "\n"
 kubectl get virtualservice,gateway,destinationrule -n "$NAMESPACE" || true
echo ""

# 3) Istio Gateway NodePort 및 노드 IP 수집
echo "📋 2. (INT-VLA-089) Service mesh 확인"
echo -e ">> node ip 및 istio gateway nodePort 확인"
echo ">> Node의 ip, ISTIO의 port 확인"
echo "+++++++++++++++++++++++++++++++++++++"
NODE_PORT=$( kubectl get svc istio-gateway -n istio-system -o jsonpath='{.spec.ports[?(@.port==80)].nodePort}')
if [[ -z "$NODE_PORT" ]]; then
  echo "❌ Istio Gateway의 NodePort 가 조회되지 않습니다."
  echo "❌(INT-VLA-089) Service mesh 확인 Fail"
  echo ""
  echo "❌ scen7. 서비스 메시 구성 및 연결 확인 검증 Fail"
  exit 1
fi
echo "Istio Gateway NodePort: $NODE_PORT"
echo ""
if [[ -n "$LABEL_FULL" ]]; then
  RUNNING_NODES=$( kubectl get pod -n "$NAMESPACE" -l "$LABEL_FULL" --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u)
else
  RUNNING_NODES=$( kubectl get pod -n "$NAMESPACE" --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u)
fi
if [[ -z "$RUNNING_NODES" ]]; then
  echo "❌ 실행중인 Pod가 없습니다. 노드 목록을 확인할 수 없습니다."    
  echo "❌(INT-VLA-089) Service mesh 확인 Fail"
  echo ""
  echo "❌ scen7. 서비스 메시 구성 및 연결 확인 검증 Fail"
  exit 1
fi

declare -A NODE_IP_MAP
for NODE in $RUNNING_NODES; do
  IP=$( kubectl get node "$NODE" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
  if [[ -z "$IP" ]]; then
    echo "❌ 노드 $NODE 의 InternalIP를 조회하지 못했습니다."
    echo "❌(INT-VLA-089) Service mesh 확인 Fail"
    echo ""
    echo "❌ scen7. 서비스 메시 구성 및 연결 확인 검증 Fail"
    exit 1
  fi
  NODE_IP_MAP["$NODE"]=$IP
done

# 4) 각 노드로 HTTP 요청하여 응답 비율 확인
echo -e "\n >> 각 노드별로 $COUNT회씩 curl 요청하여 응답 확인"
TOTAL_REQ=0
v1_total=0
v2_total=0
other_total=0

for NODE in "${!NODE_IP_MAP[@]}"; do
  IP=${NODE_IP_MAP[$NODE]}
  echo -e "\n[$NODE] IP: $IP"
  v1_count=0
  v2_count=0
  other_count=0
  for ((i=1; i<=COUNT; i++)); do
    RESPONSE=$(curl -s "http://$IP:$NODE_PORT")
    echo "[$i] $RESPONSE"
    if [[ "$RESPONSE" == *"Hello, I'm v1!"* ]]; then
      ((v1_count++))
    elif [[ "$RESPONSE" == *"Hello, I'm v2!"* ]]; then
      ((v2_count++))
    else
      ((other_count++))
    fi
  done
  echo -e "\n>>응답 통계"
  echo "→ Hello, I'm v1!: $v1_count 회"
  echo "→ Hello, I'm v2!: $v2_count 회"
  [[ "$other_count" -gt 0 ]] && echo "→ 기타 응답: $other_count 회"

  ((TOTAL_REQ+=COUNT))
  ((v1_total+=v1_count))
  ((v2_total+=v2_count))
  ((other_total+=other_count))
done

# 5) 판정: 유효한 응답(v1/v2)이 존재하고, 기타 응답이 없을 때 PASS
echo -e "\n-- 종합 결과 --"
echo "총 요청 수: $TOTAL_REQ, v1: $v1_total, v2: $v2_total, 기타: $other_total"
echo -e "\n"

if (( (v1_total + v2_total) > 0 )) && (( other_total == 0 )); then
  echo "✅ scen7. 서비스 메시 구성 및 연결 확인 검증 PASS"
  exit 0
else
  echo "❌ scen7. 서비스 메시 구성 및 연결 확인 검증 Fail"
  exit 1
fi


