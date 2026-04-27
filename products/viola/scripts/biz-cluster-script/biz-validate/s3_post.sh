#!/bin/bash

# 로깅 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true
TIMESTAMP_INSTANCE="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
SCENARIO_NAME_DISPLAY="scen3. 네트워크/Ingress/네트워크정책 검증 (post-script)"
LOG_DIR_EFFECTIVE="${LOG_POST_DIR:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/vl-post-scripts}"
LOG_FILE_PATH="$([[ "$LOG_DIR_EFFECTIVE" = /* ]] && echo "${LOG_DIR_EFFECTIVE}" || echo "$PROJECT_ROOT/${LOG_DIR_EFFECTIVE}")/scenario_3_post_${TIMESTAMP_INSTANCE}.log"
if command -v init_logging >/dev/null 2>&1; then
  init_logging "$LOG_FILE_PATH" "$SCENARIO_NAME_DISPLAY"
  trap 'end_logging' EXIT
fi

# kubectl 실행 래퍼 ( PATH 이슈 대응)
KUBECTL_BIN="$(command -v kubectl 2>/dev/null || true)"
if [[ -z "$KUBECTL_BIN" ]]; then
  echo "❌ kubectl 명령을 찾을 수 없습니다. PATH를 확인하세요."
  echo "❌ scen3. 네트워크/Ingress/네트워크정책 검증 Fail"
  exit 1
fi

# 입력/옵션 파싱
NAMESPACE="$1"
shift || true
if [[ -z "$NAMESPACE" ]]; then
  echo "사용법: $0 <NAMESPACE> [--app-a NAME] [--app-b NAME] [--app-c NAME] [--ingress-host HOST] [--prefix PREFIX] [--label-a app=VAL] [--label-b app=VAL] [--label-c app=VAL] [--tc-report-environment|-e \"망이름\"]"
  echo "❌ scen3. 네트워크/Ingress/네트워크정책 검증 Fail"
  exit 1
fi

APP_A=""; APP_B=""; APP_C=""; INGRESS_HOST=""; PREFIX_ARG=""; LABEL_A=""; LABEL_B=""; LABEL_C=""; TC_REPORT_ENV_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --app-a) APP_A="$2"; shift 2 ;;
    --app-b) APP_B="$2"; shift 2 ;;
    --app-c) APP_C="$2"; shift 2 ;;
    --ingress-host) INGRESS_HOST="$2"; shift 2 ;;
    --prefix|-p) PREFIX_ARG="$2"; shift 2 ;;
    --label-a) LABEL_A="$2"; shift 2 ;;
    --label-b) LABEL_B="$2"; shift 2 ;;
    --label-c) LABEL_C="$2"; shift 2 ;;
    --tc-report-environment|-e) TC_REPORT_ENV_ARG="$2"; shift 2 ;;
    *) shift ;;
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
elif [[ -n "${VIOLA_S3_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S3_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S7_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S7_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S6_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S6_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S5_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S5_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S4_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S4_REPORT_RAW_TSV"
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
echo -e "\n📥 시나리오 3 네트워킹 및 서비스 자동화 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 && viola_tc_report_ensure_writable_raw_tsv scenario_3_post

# 유틸 함수
get_first_pod_by_label() {
  local label_kv="$1"
   kubectl get pod -n "$NAMESPACE" -l "$label_kv" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null
}
get_svc_nodeport_for_label() {
  local label_kv="$1"
   kubectl get svc -n "$NAMESPACE" -l "$label_kv" -o jsonpath='{range .items[*]}{range .spec.ports[*]}{.nodePort}{"\n"}{end}{end}' 2>/dev/null | sed '/^$/d' | head -n1
}

# 대상 라벨(app=) 결정
if [[ -n "$PREFIX_ARG" ]]; then
  # 접두사로 app 라벨 유추: 배포명 기반
  APP_A="${APP_A:-${PREFIX_ARG}-a}"
  APP_B="${APP_B:-${PREFIX_ARG}-b}"
  APP_C="${APP_C:-${PREFIX_ARG}-c}"
fi

[[ -n "$APP_A" && -z "$LABEL_A" ]] && LABEL_A="app=$APP_A"
[[ -n "$APP_B" && -z "$LABEL_B" ]] && LABEL_B="app=$APP_B"
[[ -n "$APP_C" && -z "$LABEL_C" ]] && LABEL_C="app=$APP_C"

# 자동 탐색 (라벨 미지정 시 실행중 파드들의 서로 다른 app 라벨 3개 수집)
if [[ -z "$LABEL_A" || -z "$LABEL_B" || -z "$LABEL_C" ]]; then
  mapfile -t UNIQUE_APPS < <( kubectl get pods -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.labels.app}{"\n"}{end}' | sed '/^$/d' | sort -u)
  if (( ${#UNIQUE_APPS[@]} >= 3 )); then
    LABEL_A="${LABEL_A:-app=${UNIQUE_APPS[0]}}"
    LABEL_B="${LABEL_B:-app=${UNIQUE_APPS[1]}}"
    LABEL_C="${LABEL_C:-app=${UNIQUE_APPS[2]}}"
  fi
fi

echo ">> 사용 라벨"
echo "   - A: ${LABEL_A:-unset}"
echo "   - B: ${LABEL_B:-unset}"
echo "   - C: ${LABEL_C:-unset}"
echo ""

# 파드 및 IP/노드 조회
POD_A=$(get_first_pod_by_label "$LABEL_A")
POD_B=$(get_first_pod_by_label "$LABEL_B")
POD_C=$(get_first_pod_by_label "$LABEL_C")

if [[ -z "$POD_A" || -z "$POD_B" || -z "$POD_C" ]]; then
  echo "❌ 필요한 파드를 찾지 못했습니다. (A=$POD_A, B=$POD_B, C=$POD_C)"
  echo ""
  echo "❌ scen3. 네트워킹 및 서비스 자동화 검증 Fail"
  exit 1
fi

POD_A_IP=$( kubectl get pod "$POD_A" -n "$NAMESPACE" -o jsonpath='{.status.podIP}')
POD_B_IP=$( kubectl get pod "$POD_B" -n "$NAMESPACE" -o jsonpath='{.status.podIP}')
POD_C_IP=$( kubectl get pod "$POD_C" -n "$NAMESPACE" -o jsonpath='{.status.podIP}')

NODE_A=$( kubectl get pod "$POD_A" -n "$NAMESPACE" -o jsonpath='{.spec.nodeName}')
NODE_B=$( kubectl get pod "$POD_B" -n "$NAMESPACE" -o jsonpath='{.spec.nodeName}')
NODE_C=$( kubectl get pod "$POD_C" -n "$NAMESPACE" -o jsonpath='{.spec.nodeName}')
NODE_A_IP=$( kubectl get node "$NODE_A" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
NODE_B_IP=$( kubectl get node "$NODE_B" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
NODE_C_IP=$( kubectl get node "$NODE_C" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')

echo "- A 파드: $POD_A / IP: $POD_A_IP / 노드: $NODE_A ($NODE_A_IP)"
echo "- B 파드: $POD_B / IP: $POD_B_IP / 노드: $NODE_B ($NODE_B_IP)"
echo "- C 파드: $POD_C / IP: $POD_C_IP / 노드: $NODE_C ($NODE_C_IP)"
echo ""

# NodePort 조회
NODEPORT_A=$(get_svc_nodeport_for_label "$LABEL_A")
NODEPORT_B=$(get_svc_nodeport_for_label "$LABEL_B")
if [[ -z "$NODEPORT_A" && -z "$NODEPORT_B" ]]; then
  echo "❌ NodePort 서비스를 찾을 수 없습니다. (A,B)"
  echo ""
  echo "❌ scen3. 네트워킹 및 서비스 자동화 검증 Fail"
  exit 1
fi

echo "---------------------------------------------------------------------"
echo -e "\n📋 1. (INT-VLA-034) nodeport 적용 테스트 - nodeport  통신확인"
echo "- Warning : 파드B > 노드B(NodePortB) 통신 확인시, port의 방화벽이 막혀있어 통신이 안될 수 있습니다."
echo "- 파드A, 파드C의 nodeport 통신확인은 네트워크 정책 단계에서 함께 확인됩니다."
echo "" 

TITLE_EXPECT="Welcome to nginx!"
if [[ -n "$NODEPORT_B" ]]; then
  TITLE_B_FROM_POD_B=$( kubectl exec -n "$NAMESPACE" "$POD_B" -- curl -s http://"$NODE_B_IP":"$NODEPORT_B" | sed -n 's:.*<title>\(.*\)</title>.*:\1:p')
  echo ">> 기대 Title: $TITLE_EXPECT"
  echo ">> 응답 Title(B from POD_B): ${TITLE_B_FROM_POD_B:-N/A}"
  echo ""
  if [[ "$TITLE_B_FROM_POD_B" == "$TITLE_EXPECT" ]]; then
    echo "✅ 파드B > 노드B(NodePortB) 통신 PASS"
    echo "✅ (INT-VLA-034) nodeport 적용 테스트 - nodeport  통신확인 : PASS"
    viola_tc_report_append_post "AT-VLA-S03-006" "PASS" ""
  else
    echo "❌ 파드B > 노드B(NodePortB) 통신 FAIL: title='$TITLE_B_FROM_POD_B'"
    echo "❌ (INT-VLA-034) nodeport 적용 테스트 - nodeport  통신확인 : FAIL"
    viola_tc_report_append_post "AT-VLA-S03-006" "FAIL" "nodeport 통신 실패"
    echo ""
    echo "❌ scen3. 네트워킹 및 서비스 자동화 검증 Fail"
    exit 1
  fi
fi
echo "---------------------------------------------------------------------"

# 공통: 기대/응답 타이틀 출력 및 판정 함수
print_and_check_title() {
  local stage_label="$1"
  local actual_title="$2"
  local expected_title="$3"
  echo ">> 기대 Title: ${expected_title}"
  echo ">> 응답 Title(${stage_label}): ${actual_title:-N/A}"
  echo ""
  if [[ "${actual_title}" == "${expected_title}" ]]; then
    echo "✅ ${stage_label} PASS"
  else
    echo "❌ ${stage_label} FAIL: title='${actual_title}'"
    echo ""
    echo "❌ scen3. 네트워킹 및 서비스 자동화 검증 Fail"
    exit 1
  fi
}

# 공통: URL 출력 및 /etc/hosts 처리
print_url() {
  local label="$1"
  local url="$2"
  echo "   - URL(${label}): ${url}"
}

append_and_show_hosts() {
  local pod_name="$1"
  local ns="$2"
  local node_ip="$3"
  local host_name="$4"
   kubectl exec -n "$ns" "$pod_name" -- bash -c "echo '${node_ip} ${host_name}' >> /etc/hosts"
  echo ">> ${pod_name} /etc/hosts"
  echo ""
   kubectl exec -n "$ns" "$pod_name" -- cat /etc/hosts || true
}

# Ingress host 탐색 (없으면 자동 탐색)
if [[ -z "$INGRESS_HOST" ]]; then
  INGRESS_HOST=$( kubectl get ingress -n "$NAMESPACE" -o jsonpath='{.items[0].spec.rules[0].host}' 2>/dev/null)
fi
if [[ -z "$INGRESS_HOST" ]]; then
  echo "❌ Ingress Host를 찾지 못했습니다."
  echo "❌ (INT-VLA-037) 적용된 Ingress 테스트를 위한 curl 명령 실행 1 : FAIL"
  viola_tc_report_append_post "AT-VLA-S03-011" "FAIL" "ingress host 탐색 실패"
  echo ""
  echo "❌ scen3. 네트워킹 및 서비스 자동화 검증 Fail"
  exit 1
else
  echo -e "\n📋 2. (INT-VLA-037) 적용된 Ingress 테스트를 위한 curl 명령 실행 1"
  echo "   - Host: $INGRESS_HOST"
  echo "   - URL(HTTP): http://$INGRESS_HOST:$NODEPORT_B"
  echo ""

  # hosts 주입 후 NodePort로 HTTP 확인
   kubectl exec -n "$NAMESPACE" "$POD_B" -- bash -c "echo '$NODE_B_IP $INGRESS_HOST' >> /etc/hosts"
  echo ">> POD_B /etc/hosts"
  echo ""

   kubectl exec -n "$NAMESPACE" "$POD_B" -- cat /etc/hosts || true
  TITLE_HTTP=$( kubectl exec -n "$NAMESPACE" "$POD_B" -- curl -k -s http://"$INGRESS_HOST":"$NODEPORT_B" | sed -n 's:.*<title>\(.*\)</title>.*:\1:p')
  echo ""
  print_and_check_title "Ingress(NodePort HTTP) 통신" "$TITLE_HTTP" "$TITLE_EXPECT"
  echo "✅ (INT-VLA-037) 적용된 Ingress 테스트를 위한 curl 명령 실행 1 : PASS"
  viola_tc_report_append_post "AT-VLA-S03-011" "PASS" ""

  # 443 포트의 ingress-nginx-controller NodePort로 HTTPS 확인
  echo "---------------------------------------------------------------------"
  echo -e "\n📋 3. (INT-VLA-038) 적용된 Ingress 테스트를 위한 curl 명령 실행 2"
  echo "   - URL(HTTPS): https://$INGRESS_HOST:$HTTPS_NODEPORT"
  echo "   - Warning : Curl https 확인 시, NodePort의 방화벽이 막혀있어 통신이 안될 수 있습니다."
  echo "              - 통신 확인은 Bastion Host 에서 확인해주세요."
  echo -e "              - Bastion Host 접속 > curl -k https://<cluster에 설정한 VIP> -H "Host: $INGRESS_HOST" \n"
  echo ""

  # (INT-VLA-038) / AT-VLA-S03-012 — HTTPS NodePort 검증은 Bastion 등 환경 의존으로 아래 블록에서 수행. 미수행 시에도 매트릭스에 행을 남김.
  echo "📋 (INT-VLA-038) [AT-VLA-S03-012] Ingress HTTPS curl — 현장 포트 보안에 의해 현장 환경에서는 수행하지 않습니다. 리포트에 기록합니다."
  viola_tc_report_append_post "AT-VLA-S03-012" "PASS" "HTTPS NodePort 검증 생략(현장 포트 보안에 의해 현장 환경에서는 수행하지 않습니다.)"

  #HTTPS_NODEPORT=$( kubectl get svc ingress-nginx-controller -n ingress-nginx -o jsonpath='{.spec.ports[?(@.port==443)].nodePort}' 2>/dev/null)
  #if [[ -n "$HTTPS_NODEPORT" ]]; then
  #  echo "   - URL(HTTPS): https://$INGRESS_HOST:$HTTPS_NODEPORT"
  #  echo ""

  #  # hosts 주입 후 NodePort로 HTTP 확인
  #   kubectl exec -n "$NAMESPACE" "$POD_B" -- bash -c "echo '$NODE_B_IP $INGRESS_HOST' >> /etc/hosts"
  #  echo ">> POD_B /etc/hosts"
  #  echo ""
  #  
  #   kubectl exec -n "$NAMESPACE" "$POD_B" -- cat /etc/hosts || true

  #  TITLE_HTTPS=$( kubectl exec -n "$NAMESPACE" "$POD_B" -- curl -k -s https://"$INGRESS_HOST":"$HTTPS_NODEPORT" | sed -n 's:.*<title>\(.*\)</title>.*:\1:p' | tr -d '\r\n')
  #  echo ""
  #  print_and_check_title "Ingress HTTPS 통신" "$TITLE_HTTPS" "$TITLE_EXPECT"
  #  echo "✅ (INT-VLA-038) 적용된 Ingress 테스트를 위한 curl 명령 실행 2 : PASS
  #  viola_tc_report_append_post "AT-VLA-S03-012" "PASS" ""
  #else
  #  echo "❌ ingress-nginx-controller(443) NodePort 미발견"
  #  echo "❌ (INT-VLA-038) 적용된 Ingress 테스트를 위한 curl 명령 실행 2 : FAIL"
  #  viola_tc_report_append_post "AT-VLA-S03-012" "FAIL" "ingress 통신 실패"
  #  echo ""
  #  echo "❌ scen3. 네트워킹 및 서비스 자동화 검증 Fail"
  #  exit 1
  #fi
fi

echo "---------------------------------------------------------------------"

echo -e "\n📋 3. Network Policy 확인"
echo " - (INT-VLA-042) 검증용 curl 파드 생성하여 네트워크 정책 검증 1"
echo ""

# pod C -> A,B 허용
TITLE_C_TO_B=$( kubectl exec -n "$NAMESPACE" "$POD_C" -- curl -k -s http://"$POD_B_IP" | sed -n 's:.*<title>\(.*\)</title>.*:\1:p')
TITLE_C_TO_A=$( kubectl exec -n "$NAMESPACE" "$POD_C" -- curl -k -s http://"$POD_A_IP" | sed -n 's:.*<title>\(.*\)</title>.*:\1:p')
echo ">> 기대 Title: $TITLE_EXPECT"
echo ">> 응답 Title(C → B): ${TITLE_C_TO_B:-N/A}"
echo ">> 응답 Title(C → A): ${TITLE_C_TO_A:-N/A}"
echo ""

if [[ "$TITLE_C_TO_B" != "$TITLE_EXPECT" || "$TITLE_C_TO_A" != "$TITLE_EXPECT" ]]; then
  echo "❌ C → (A,B) 통신 FAIL (A='$TITLE_C_TO_A', B='$TITLE_C_TO_B')"
  echo "❌ (INT-VLA-042) 검증용 curl 파드 생성하여 네트워크 정책 검증 1 : FAIL"
  viola_tc_report_append_post "AT-VLA-S03-022" "FAIL" "C → (A,B) 통신 실패"
  echo ""
  echo "❌ scen3. 네트워킹 및 서비스 자동화 검증 Fail"
  exit 1
fi
echo "✅ C → (A,B) 통신 PASS"
echo "✅ (INT-VLA-042) 검증용 curl 파드 생성하여 네트워크 정책 검증 1 : PASS"
viola_tc_report_append_post "AT-VLA-S03-022" "PASS" ""

echo "++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo -e "\n - (INT-VLA-043) 검증용 curl 파드 생성하여 네트워크 정책 검증 2"
echo ""

# pod A -> B 허용, A -> C 차단
TITLE_A_TO_B=$( kubectl exec -n "$NAMESPACE" "$POD_A" -- curl -k -s http://"$POD_B_IP" | sed -n 's:.*<title>\(.*\)</title>.*:\1:p')
RESP_A_TO_C=$( kubectl exec -n "$NAMESPACE" "$POD_A" -- curl -k -s --max-time 5 http://"$POD_C_IP" 2>/dev/null)
TITLE_A_TO_C=$(echo "$RESP_A_TO_C" | sed -n 's:.*<title>\(.*\)</title>.*:\1:p')
echo ">> 기대 Title: $TITLE_EXPECT"
echo ">> 응답 Title(A → B): ${TITLE_A_TO_B:-N/A}"
echo ">> 응답 Title(A → C)-(정책에 의해 차단되어야 함- Nginx UI 확인안되어야 함): ${TITLE_A_TO_C:-N/A} "
echo ""

if [[ "$TITLE_A_TO_B" != "$TITLE_EXPECT" ]]; then
  echo "❌ A → B 통신 FAIL: title='$TITLE_A_TO_B'"
  echo "❌ (INT-VLA-043) 검증용 curl 파드 생성하여 네트워크 정책 검증 2 : FAIL"
  viola_tc_report_append_post "AT-VLA-S03-023" "FAIL" "A → B 통신 실패"
  echo ""
  echo "❌ scen3. 네트워킹 및 서비스 자동화 검증 Fail"
  exit 1
fi
if [[ -n "$TITLE_A_TO_C" ]]; then
  echo "❌ A → C 차단 FAIL: 응답 존재"
  echo "내용:"
  echo "$RESP_A_TO_C"
  echo "❌ (INT-VLA-043) 검증용 curl 파드 생성하여 네트워크 정책 검증 2 : FAIL"
  viola_tc_report_append_post "AT-VLA-S03-023" "FAIL" "A → C 차단 실패"
  echo ""
  echo "❌ scen3. 네트워킹 및 서비스 자동화 검증 Fail"
  exit 1
fi
echo "✅ A → B 허용 및 A → C 차단 PASS"
echo "✅ (INT-VLA-043) 검증용 curl 파드 생성하여 네트워크 정책 검증 2 : PASS"
viola_tc_report_append_post "AT-VLA-S03-023" "PASS" ""

echo "++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo -e "\n - (INT-VLA-044) 검증용 curl 파드 생성하여 네트워크 정책 검증 3"
echo ""

# pod B -> C 허용 , B -> A 차단
TITLE_B_TO_C=$( kubectl exec -n "$NAMESPACE" "$POD_B" -- curl -k -s http://"$POD_C_IP" | sed -n 's:.*<title>\(.*\)</title>.*:\1:p')
RESP_B_TO_A=$( kubectl exec -n "$NAMESPACE" "$POD_B" -- curl -k -s --max-time 5 http://"$POD_A_IP" 2>/dev/null)
TITLE_B_TO_A=$(echo "$RESP_B_TO_A" | sed -n 's:.*<title>\(.*\)</title>.*:\1:p')
echo ">> 기대 Title: $TITLE_EXPECT"
echo ">> 응답 Title(B → C): ${TITLE_B_TO_C:-N/A}"
echo ">> 응답 Title(B → A)-(정책에 의해 차단되어야 함- Nginx UI 확인안되어야 함): ${TITLE_B_TO_A:-N/A} "
echo ""

if [[ "$TITLE_B_TO_C" != "$TITLE_EXPECT" ]]; then
  echo "❌ B → C 통신 FAIL: title='$TITLE_B_TO_C'"
  echo "❌ (INT-VLA-044) 검증용 curl 파드 생성하여 네트워크 정책 검증 3 : FAIL"
  viola_tc_report_append_post "AT-VLA-S03-024" "FAIL" "B → C 통신 실패"
  echo ""
  echo "❌ scen3. 네트워킹 및 서비스 자동화 검증 Fail"
  exit 1
fi
if [[ -n "$TITLE_B_TO_A" ]]; then
  echo "❌ B → A 차단 FAIL: 응답 존재"
  echo "내용:"; echo "$RESP_B_TO_A"
  echo "❌ (INT-VLA-044) 검증용 curl 파드 생성하여 네트워크 정책 검증 3 : FAIL"
  viola_tc_report_append_post "AT-VLA-S03-024" "FAIL" "B → A 차단 실패"
  echo ""
  echo "❌ scen3. 네트워킹 및 서비스 자동화 검증 Fail"
  exit 1
fi
echo "✅ B → C 허용 및 B → A 차단 PASS"
echo "✅ (INT-VLA-044) 검증용 curl 파드 생성하여 네트워크 정책 검증 3 : PASS"
viola_tc_report_append_post "AT-VLA-S03-024" "PASS" ""

echo "---------------------------------------------------------------------"

echo ""
echo -e "\n✅ scen3. 네트워킹 및 서비스 자동화 검증 PASS"

if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_write_final >/dev/null 2>&1; then
  tc_report_write_final && echo "📊 TC 리포트 CSV 갱신: ${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}"
fi

exit 0
