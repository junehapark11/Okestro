#!/bin/bash

# 로깅 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true

TIMESTAMP_INSTANCE="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
SCENARIO_NAME_DISPLAY="scen7. 서비스 메시 구성 및 연결 확인 검증 (post-script)"
LOG_DIR_EFFECTIVE="${LOG_POST_DIR:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/vl-post-scripts}"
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
  echo "사용법: $0 <NAMESPACE> [--deploy NAME | --label app=VALUE | --prefix PREFIX] [--tc-report-environment|-e \"망이름\"]"
  echo "❌ scen7. 서비스 메시 구성 및 연결 확인 검증 Fail"
  exit 1
fi

shift || true
DEPLOYMENT_NAME_ARG=""
LABEL_SELECTOR_ARG=""
PREFIX_ARG=""
TC_REPORT_ENV_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --deploy|-d)
      DEPLOYMENT_NAME_ARG="$2"; shift 2 ;;
    --label|-l)
      LABEL_SELECTOR_ARG="$2"; shift 2 ;;
    --prefix|-p)
      PREFIX_ARG="$2"; shift 2 ;;
    --tc-report-environment|-e)
      TC_REPORT_ENV_ARG="$2"; shift 2 ;;
    *)
      shift ;;
  esac
done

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
echo -e "\n📥 시나리오 7 리소스 생성 완료 후, 서비스 메시 구성 및 연결 확인 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 && viola_tc_report_ensure_writable_raw_tsv scenario_7_post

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

# 3) INT-VLA-089: istio-gateway SVC IP 확인 후 curl 로 서비스 메시 연결 검증
echo "📋 2. (INT-VLA-089) Service mesh 확인"
echo ">> kubectl get svc -n istio-system istio-gateway"
echo "+++++++++++++++++++++++++++++++++++++"
if ! kubectl get svc istio-gateway -n istio-system &>/dev/null; then
  echo "❌ istio-system 네임스페이스에 istio-gateway 서비스를 찾을 수 없습니다."
  echo "❌(INT-VLA-089) Service mesh 확인 Fail"
  echo ""
  echo "❌ scen7. 서비스 메시 구성 및 연결 확인 검증 Fail"
  exit 1
fi
kubectl get svc -n istio-system istio-gateway
echo ""

LB_IP=$( kubectl get svc istio-gateway -n istio-system -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null )
LB_HOST=$( kubectl get svc istio-gateway -n istio-system -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null )
CLUSTER_IP=$( kubectl get svc istio-gateway -n istio-system -o jsonpath='{.spec.clusterIP}' 2>/dev/null )

ISTIO_GATEWAY_IP=""
if [[ -n "$LB_IP" ]]; then
  ISTIO_GATEWAY_IP="$LB_IP"
elif [[ -n "$LB_HOST" ]]; then
  ISTIO_GATEWAY_IP="$LB_HOST"
elif [[ -n "$CLUSTER_IP" && "$CLUSTER_IP" != "None" ]]; then
  ISTIO_GATEWAY_IP="$CLUSTER_IP"
fi

if [[ -z "$ISTIO_GATEWAY_IP" ]]; then
  echo "❌ istio-gateway 의 접속 주소(EXTERNAL-IP/hostname/CLUSTER-IP)를 확인할 수 없습니다."
  echo "❌(INT-VLA-089) Service mesh 확인 Fail"
  echo ""
  echo "❌ scen7. 서비스 메시 구성 및 연결 확인 검증 Fail"
  exit 1
fi

echo ">> Istio Gateway 접속 주소: $ISTIO_GATEWAY_IP "
echo ">> 문서 절차: curl -v http://${ISTIO_GATEWAY_IP}:80/ — 아래 ${COUNT}회 요청으로 동일 경로 검증 및 v1/v2 집계"
echo ""

# 4) 동일 주소로 COUNT회 호출하여 v1 / v2 응답 비율 확인
echo ">> istio-gateway 로 ${COUNT}회 curl 요청하여 응답(v1/v2) 집계"
v1_total=0
v2_total=0
other_total=0

for ((i=1; i<=COUNT; i++)); do
  RESPONSE=$(curl -sS --connect-timeout 15 --max-time 60 "http://${ISTIO_GATEWAY_IP}:80/")
  echo "[$i] $RESPONSE"
  if [[ "$RESPONSE" == *"Hello, I'm v1!"* ]]; then
    ((v1_total++))
  elif [[ "$RESPONSE" == *"Hello, I'm v2!"* ]]; then
    ((v2_total++))
  else
    ((other_total++))
  fi
done

echo -e "\n>> 응답 통계 (${COUNT}회 중)"
echo "→ Hello, I'm v1!: $v1_total 회"
echo "→ Hello, I'm v2!: $v2_total 회"
[[ "$other_total" -gt 0 ]] && echo "→ 기타 응답: $other_total 회"

# 5) 판정: 유효한 응답(v1/v2)이 존재하고, 기타 응답이 없을 때 PASS
echo -e "\n-- 종합 결과 --"
echo "총 요청 수: $COUNT, v1: $v1_total, v2: $v2_total, 기타: $other_total"
echo -e "\n"


if (( (v1_total + v2_total) > 0 )) && (( other_total == 0 )); then
  echo "✅ scen7. 서비스 메시 구성 및 연결 확인 검증 PASS"
  viola_tc_report_append_post "AT-VLA-S07-016" "PASS" ""
  if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_write_final >/dev/null 2>&1; then
    tc_report_write_final && echo "📊 TC 리포트 CSV 갱신: ${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}"
  fi
  exit 0
else
  echo "❌ scen7. 서비스 메시 구성 및 연결 확인 검증 Fail"
  viola_tc_report_append_post "AT-VLA-S07-016" "FAIL" "트래픽 분배(v1/v2) 검증 실패"
  exit 1
fi


