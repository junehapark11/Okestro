#!/bin/bash

# 로깅·환경 로드
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true
SCENARIO_NAME_DISPLAY="scen3. 네트워크/Ingress/네트워크정책 검증 (post-script)"

if ! command -v kubectl >/dev/null 2>&1; then
  echo "❌ kubectl 명령을 찾을 수 없습니다. PATH를 확인하세요."
  echo "❌ scen3. 네트워크/Ingress/네트워크정책 검증 Fail"
  exit 1
fi

# 입력 파싱: NAMESPACE 및 대상 앱/라벨/Ingress/망 옵션
NAMESPACE="$1"
shift || true
if [[ -z "$NAMESPACE" ]]; then
  echo "사용법: $0 <NAMESPACE> [--app-a NAME] [--app-b NAME] [--app-c NAME] [--ingress-host HOST] [--prefix PREFIX] [--label-a app=VAL] [--label-b app=VAL] [--label-c app=VAL] [--tc-report-environment|-e \"망이름\"]"
  echo "❌ scen3. 네트워크/Ingress/네트워크정책 검증 Fail"
  exit 1
fi

APP_A=""; APP_B=""; APP_C=""; INGRESS_HOST=""; PREFIX_ARG=""
LABEL_A=""; LABEL_B=""; LABEL_C=""; TC_REPORT_ENV_ARG=""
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

# TC 리포트·UI·타이머 초기화
# shellcheck source=/dev/null
source "$SCRIPT_DIR/biz-common.sh" 2>/dev/null || true
biz_common_post_init_tc_report 3
declare -F biz_common_set_run_stamp_from_tc_report_dir >/dev/null 2>&1 && biz_common_set_run_stamp_from_tc_report_dir
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

_s3p_step_count=0
_s3p_pass_count=0
_s3p_fail_count=0
_s3p_skip_count=0
step_count=0
success_count=0
failure_count=0
skip_count=0
failed_steps=()
failed_http_codes=()
failed_messages=()
_s3p_any_fail=0
SCENARIO_STARTED_AT="$(date '+%Y-%m-%d %H:%M:%S')"
start_scenario_timer "$SCENARIO_NAME_DISPLAY"

biz_common_clear_screen
echo -e "\n📥 시나리오 3 네트워킹 및 서비스 자동화 검증을 시작합니다.\n"
declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 && viola_tc_report_ensure_writable_raw_tsv scenario_3_post

TITLE_EXPECT="Welcome to nginx!"
S03_CURL_MAX_TIME=5

# 헬퍼

# TC PASS/FAIL 집계 및 실패 목록 기록
_s3p_record_tc() {
  local at="$1" ok="$2" fail_msg="${3:-}" step_label="${4:-[$at]}"
  ((_s3p_step_count++)) || true
  step_count=$_s3p_step_count
  if [[ "$ok" == "1" ]]; then
    viola_tc_report_append_post "$at" "PASS" ""
    ((_s3p_pass_count++)) || true
    success_count=$_s3p_pass_count
  else
    viola_tc_report_append_post "$at" "FAIL" "$fail_msg"
    ((_s3p_fail_count++)) || true
    failure_count=$_s3p_fail_count
    _s3p_any_fail=1
    declare -f record_failure >/dev/null 2>&1 && record_failure "$step_label" "-" "$fail_msg"
  fi
}

# 시나리오 결과 요약 출력 후 종료
_s3p_exit() {
  local duration
  duration=$(end_scenario_timer "$SCENARIO_NAME_DISPLAY")
  echo ""
  print_scenario_result "$SCENARIO_NAME_DISPLAY" "$duration" \
    "$_s3p_step_count" "$_s3p_pass_count" "$_s3p_fail_count" "$_s3p_skip_count"
  exit "${1:-0}"
}

# 단계 헤더(구분선 + 제목) 출력
_s3p_phase_header() {
  ui_divider thin
  echo "📋 $1"
  ui_divider thin
  echo ""
}

# key-value 한 줄 출력
_s3p_kv() {
  printf '     %-*s : %s\n' 20 "$1" "$2"
}

# 단계 PASS/FAIL 라인 출력 및 TC 기록
_s3p_finish_step() {
  local at="$1" pass_title="$2" ok="$3" fail_msg="${4:-}"
  if [[ "$ok" == "1" ]]; then
    echo "  ✅ PASS | ${pass_title}"
    echo ""
    _s3p_record_tc "$at" "1" "" "[${at}] ${pass_title}"
  else
    echo "  ❌ FAIL | ${pass_title}"
    echo ""
    _s3p_record_tc "$at" "0" "$fail_msg" "[${at}] ${pass_title}"
  fi
}

# 라벨로 첫 파드명 조회
_s3p_first_pod() {
  kubectl get pod -n "$NAMESPACE" -l "$1" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null
}

# 라벨로 Service NodePort 조회
_s3p_svc_nodeport() {
  kubectl get svc -n "$NAMESPACE" -l "$1" -o jsonpath='{range .items[*]}{range .spec.ports[*]}{.nodePort}{"\n"}{end}{end}' 2>/dev/null \
    | sed '/^$/d' | head -n1
}

# 파드에서 curl 후 HTML title 추출 (없으면 빈 문자열)
_s3p_curl_title() {
  local pod="$1" url="$2"
  [[ -n "$pod" && -n "$url" && "$url" != "http://" && "$url" != "https://" ]] || return 0
  kubectl exec -n "$NAMESPACE" "$pod" -- curl -k -s --max-time "$S03_CURL_MAX_TIME" "$url" 2>/dev/null \
    | sed -n 's:.*<title>\(.*\)</title>.*:\1:p'
}

# 파드 IP/노드/노드IP 채움: _s3p_resolve_pod_meta POD_VAR IP_VAR NODE_VAR NODE_IP_VAR
_s3p_resolve_pod_meta() {
  local -n _pod="$1" _ip="$2" _node="$3" _nip="$4"
  _ip=""; _node=""; _nip=""
  [[ -n "$_pod" ]] || return 0
  _ip=$(kubectl get pod "$_pod" -n "$NAMESPACE" -o jsonpath='{.status.podIP}')
  _node=$(kubectl get pod "$_pod" -n "$NAMESPACE" -o jsonpath='{.spec.nodeName}')
  [[ -n "$_node" ]] && _nip=$(kubectl get node "$_node" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
}

# NetworkPolicy Actual: 기대 타이틀→Allow, 타이틀 없음→Deny
_s3p_np_obs_actual() {
  local title="${1:-}"
  if [[ "$title" == "$TITLE_EXPECT" ]]; then
    echo "Allow"
  elif [[ -z "$title" ]]; then
    echo "Deny"
  else
    echo "Allow"
  fi
}

# NetworkPolicy Response 표시값
_s3p_np_obs_response() {
  [[ -n "${1:-}" ]] && echo "$1" || echo "응답 없음"
}

# NetworkPolicy 표 헤더 출력
_s3p_np_print_table_header() {
  echo "  📄 통신 확인"
  printf '     %-11s  %-11s  %-11s  %-18s\n' "Path" "Expected" "Actual" "Response"
  printf '     %-11s  %-11s  %-11s  %-18s\n' "-----------" "-----------" "-----------" "------------------"
}

# NetworkPolicy 표 행 출력
_s3p_np_print_row() {
  printf '     %-11s  %-11s  %-11s  %-18s\n' \
    "$1" "$2" "$(_s3p_np_obs_actual "${3:-}")" "$(_s3p_np_obs_response "${3:-}")"
}

# 대상 파드·서비스 결정

# prefix/app 옵션으로 app= 라벨 구성
if [[ -n "$PREFIX_ARG" ]]; then
  APP_A="${APP_A:-${PREFIX_ARG}-a}"
  APP_B="${APP_B:-${PREFIX_ARG}-b}"
  APP_C="${APP_C:-${PREFIX_ARG}-c}"
fi
[[ -n "$APP_A" && -z "$LABEL_A" ]] && LABEL_A="app=$APP_A"
[[ -n "$APP_B" && -z "$LABEL_B" ]] && LABEL_B="app=$APP_B"
[[ -n "$APP_C" && -z "$LABEL_C" ]] && LABEL_C="app=$APP_C"

# 라벨 미지정 시 네임스페이스 app 라벨 자동 탐색(스탬프·deploy-1..3 우선)
if [[ -z "$LABEL_A" || -z "$LABEL_B" || -z "$LABEL_C" ]]; then
  mapfile -t UNIQUE_APPS < <(kubectl get pods -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.labels.app}{"\n"}{end}' | sed '/^$/d' | sort -u)
  if [[ -n "$S3_POST_RUN_STAMP_FILTER" ]]; then
    mapfile -t _S3_FILTERED_APPS < <(printf '%s\n' "${UNIQUE_APPS[@]}" | grep -F "$S3_POST_RUN_STAMP_FILTER" | grep -E -- '-deploy-[123]$' | LC_ALL=C sort -u)
    if (( ${#_S3_FILTERED_APPS[@]} >= 3 )); then
      UNIQUE_APPS=("${_S3_FILTERED_APPS[@]}")
    elif (( ${#UNIQUE_APPS[@]} >= 3 )); then
      echo "   WARN: fewer than 3 app labels for stamp ${S3_POST_RUN_STAMP_FILTER}; using first 3 from namespace (sorted)." >&2
    fi
    unset _S3_FILTERED_APPS
  fi
  if (( ${#UNIQUE_APPS[@]} >= 3 )); then
    LABEL_A="${LABEL_A:-app=${UNIQUE_APPS[0]}}"
    LABEL_B="${LABEL_B:-app=${UNIQUE_APPS[1]}}"
    LABEL_C="${LABEL_C:-app=${UNIQUE_APPS[2]}}"
  fi
fi

POD_A=$(_s3p_first_pod "$LABEL_A")
POD_B=$(_s3p_first_pod "$LABEL_B")
POD_C=$(_s3p_first_pod "$LABEL_C")
_s3p_resolve_pod_meta POD_A POD_A_IP NODE_A NODE_A_IP
_s3p_resolve_pod_meta POD_B POD_B_IP NODE_B NODE_B_IP
_s3p_resolve_pod_meta POD_C POD_C_IP NODE_C NODE_C_IP

# 검증 대상 파드 표 출력
RUN_DISP="${S3_POST_RUN_STAMP_FILTER:-${BIZ_POST_RUN_STAMP_FILTER:-N/A}}"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""
echo "📋 검증 대상 파드 (Run: ${RUN_DISP})"
printf '   %-5s  %-49s  %-14s  %s\n' "Pod" "Pod Name" "Pod IP" "Node"
printf '   %-5s  %-49s  %-14s  %s\n' "-----" "-------------------------------------------------" "--------------" "-----------------------------------"
printf '   %-5s  %-49s  %-14s  %s\n' "A" "${POD_A:-N/A}" "${POD_A_IP:-N/A}" "${NODE_A:-N/A} (${NODE_A_IP:-N/A})"
printf '   %-5s  %-49s  %-14s  %s\n' "B" "${POD_B:-N/A}" "${POD_B_IP:-N/A}" "${NODE_B:-N/A} (${NODE_B_IP:-N/A})"
printf '   %-5s  %-49s  %-14s  %s\n' "C" "${POD_C:-N/A}" "${POD_C_IP:-N/A}" "${NODE_C:-N/A} (${NODE_C_IP:-N/A})"
echo ""

if [[ -z "$POD_A" || -z "$POD_B" || -z "$POD_C" ]]; then
  echo "❌ 필요한 파드를 찾지 못했습니다. (A=$POD_A, B=$POD_B, C=$POD_C)"
  echo ""
  _s3p_any_fail=1
fi

NODEPORT_B=$(_s3p_svc_nodeport "$LABEL_B")
if [[ -z "$NODEPORT_B" ]]; then
  echo "❌ NodePort 서비스를 찾을 수 없습니다. (B)"
  echo ""
  _s3p_any_fail=1
fi

# 1. (INT-VLA-034) NodePort 적용 테스트 - NodePort 통신 확인
S03_STEP1_TITLE="1. (INT-VLA-034) NodePort 적용 테스트 - NodePort 통신 확인"
S03_STEP1_PASS_TITLE="${S03_STEP1_TITLE#*. }"

_s3p_phase_header "$S03_STEP1_TITLE"
echo "  ⚠️ NodePort 포트가 방화벽에서 차단된 경우 통신에 실패할 수 있습니다."
echo "     Pod A, C의 NodePort 통신은 NetworkPolicy 검증 단계에서 함께 확인합니다."
echo ""

TITLE_B_FROM_POD_B=""
[[ -n "$NODEPORT_B" && -n "$POD_B" && -n "$NODE_B_IP" ]] \
  && TITLE_B_FROM_POD_B=$(_s3p_curl_title "$POD_B" "http://${NODE_B_IP}:${NODEPORT_B}")

echo "  📄 통신 확인"
_s3p_kv "Path" "Pod B → Node B (NodePort)"
_s3p_kv "Expected Title" "$TITLE_EXPECT"
_s3p_kv "Response Title" "${TITLE_B_FROM_POD_B:-N/A}"
echo ""

if [[ "$TITLE_B_FROM_POD_B" == "$TITLE_EXPECT" ]]; then
  _s3p_finish_step "AT-VLA-S03-006" "$S03_STEP1_PASS_TITLE" "1"
else
  _s3p_finish_step "AT-VLA-S03-006" "$S03_STEP1_PASS_TITLE" "0" "nodeport 통신 실패"
fi

# 2. (INT-VLA-037) 적용된 Ingress 테스트를 위한 curl 명령 실행 1
S03_STEP2_TITLE="2. (INT-VLA-037) 적용된 Ingress 테스트를 위한 curl 명령 실행 1"
S03_STEP2_PASS_TITLE="${S03_STEP2_TITLE#*. }"

[[ -z "$INGRESS_HOST" ]] \
  && INGRESS_HOST=$(kubectl get ingress -n "$NAMESPACE" -o jsonpath='{.items[0].spec.rules[0].host}' 2>/dev/null)

_s3p_phase_header "$S03_STEP2_TITLE"

if [[ -z "$INGRESS_HOST" ]]; then
  echo "  📄 검증 정보"
  _s3p_kv "Host" "N/A"
  _s3p_kv "URL" "N/A"
  echo ""
  _s3p_finish_step "AT-VLA-S03-011" "$S03_STEP2_PASS_TITLE" "0" "ingress host 탐색 실패"
else
  INGRESS_URL="http://${INGRESS_HOST}:${NODEPORT_B}"
  echo "  📄 검증 정보"
  _s3p_kv "Host" "$INGRESS_HOST"
  _s3p_kv "URL" "$INGRESS_URL"
  echo ""

  # Pod B /etc/hosts에 Ingress host → Node IP 매핑 주입
  if [[ -n "$POD_B" && -n "$NODE_B_IP" ]]; then
    kubectl exec -n "$NAMESPACE" "$POD_B" -- bash -c "echo '$NODE_B_IP $INGRESS_HOST' >> /etc/hosts"
  fi

  echo "  📄 /etc/hosts 확인 (Pod B)"
  if [[ -n "$POD_B" ]]; then
    while IFS= read -r _hosts_line || [[ -n "$_hosts_line" ]]; do
      printf '     %s\n' "$_hosts_line"
    done < <(kubectl exec -n "$NAMESPACE" "$POD_B" -- cat /etc/hosts 2>/dev/null || true)
  else
    printf '     %s\n' "N/A"
  fi
  echo ""

  TITLE_HTTP=""
  [[ -n "$POD_B" && -n "$NODEPORT_B" ]] \
    && TITLE_HTTP=$(_s3p_curl_title "$POD_B" "http://${INGRESS_HOST}:${NODEPORT_B}")

  echo "  📄 통신 확인"
  _s3p_kv "Path" "Pod B → Ingress (NodePort HTTP)"
  _s3p_kv "Expected Title" "$TITLE_EXPECT"
  _s3p_kv "Response Title" "${TITLE_HTTP:-N/A}"
  echo ""

  if [[ "$TITLE_HTTP" == "$TITLE_EXPECT" ]]; then
    _s3p_finish_step "AT-VLA-S03-011" "$S03_STEP2_PASS_TITLE" "1"
  else
    _s3p_finish_step "AT-VLA-S03-011" "$S03_STEP2_PASS_TITLE" "0" "ingress 통신 실패"
  fi
fi

# 3. (INT-VLA-042) 검증용 curl 파드 생성하여 네트워크 정책 검증 1 - C → A,B 허용
S03_STEP3_TITLE="3. (INT-VLA-042) 검증용 curl 파드 생성하여 네트워크 정책 검증 1"
S03_STEP3_PASS_TITLE="${S03_STEP3_TITLE#*. }"

TITLE_C_TO_B=$(_s3p_curl_title "$POD_C" "http://${POD_B_IP}")
TITLE_C_TO_A=$(_s3p_curl_title "$POD_C" "http://${POD_A_IP}")

_s3p_phase_header "$S03_STEP3_TITLE"
_s3p_np_print_table_header
_s3p_np_print_row "Pod C -> B" "Allow" "$TITLE_C_TO_B"
_s3p_np_print_row "Pod C -> A" "Allow" "$TITLE_C_TO_A"
echo ""

if [[ "$TITLE_C_TO_B" == "$TITLE_EXPECT" && "$TITLE_C_TO_A" == "$TITLE_EXPECT" ]]; then
  _s3p_finish_step "AT-VLA-S03-021" "$S03_STEP3_PASS_TITLE" "1"
else
  _s3p_finish_step "AT-VLA-S03-021" "$S03_STEP3_PASS_TITLE" "0" "C → (A,B) 통신 실패"
fi

# 4. (INT-VLA-043) 검증용 curl 파드 생성하여 네트워크 정책 검증 2 - A → B 허용, A → C 차단
S03_STEP4_TITLE="4. (INT-VLA-043) 검증용 curl 파드 생성하여 네트워크 정책 검증 2"
S03_STEP4_PASS_TITLE="${S03_STEP4_TITLE#*. }"

TITLE_A_TO_B=$(_s3p_curl_title "$POD_A" "http://${POD_B_IP}")
TITLE_A_TO_C=$(_s3p_curl_title "$POD_A" "http://${POD_C_IP}")

_s3p_phase_header "$S03_STEP4_TITLE"
_s3p_np_print_table_header
_s3p_np_print_row "Pod A -> B" "Allow" "$TITLE_A_TO_B"
_s3p_np_print_row "Pod A -> C" "Deny" "$TITLE_A_TO_C"
echo ""

if [[ "$TITLE_A_TO_B" == "$TITLE_EXPECT" && -z "$TITLE_A_TO_C" ]]; then
  _s3p_finish_step "AT-VLA-S03-022" "$S03_STEP4_PASS_TITLE" "1"
elif [[ "$TITLE_A_TO_B" != "$TITLE_EXPECT" ]]; then
  _s3p_finish_step "AT-VLA-S03-022" "$S03_STEP4_PASS_TITLE" "0" "A → B 통신 실패"
else
  _s3p_finish_step "AT-VLA-S03-022" "$S03_STEP4_PASS_TITLE" "0" "A → C 차단 실패"
fi

# 5. (INT-VLA-044) 검증용 curl 파드 생성하여 네트워크 정책 검증 3 - B → C 허용, B → A 차단
S03_STEP5_TITLE="5. (INT-VLA-044) 검증용 curl 파드 생성하여 네트워크 정책 검증 3"
S03_STEP5_PASS_TITLE="${S03_STEP5_TITLE#*. }"

TITLE_B_TO_C=$(_s3p_curl_title "$POD_B" "http://${POD_C_IP}")
TITLE_B_TO_A=$(_s3p_curl_title "$POD_B" "http://${POD_A_IP}")

_s3p_phase_header "$S03_STEP5_TITLE"
_s3p_np_print_table_header
_s3p_np_print_row "Pod B -> C" "Allow" "$TITLE_B_TO_C"
_s3p_np_print_row "Pod B -> A" "Deny" "$TITLE_B_TO_A"
echo ""

if [[ "$TITLE_B_TO_C" == "$TITLE_EXPECT" && -z "$TITLE_B_TO_A" ]]; then
  _s3p_finish_step "AT-VLA-S03-023" "$S03_STEP5_PASS_TITLE" "1"
elif [[ "$TITLE_B_TO_C" != "$TITLE_EXPECT" ]]; then
  _s3p_finish_step "AT-VLA-S03-023" "$S03_STEP5_PASS_TITLE" "0" "B → C 통신 실패"
else
  _s3p_finish_step "AT-VLA-S03-023" "$S03_STEP5_PASS_TITLE" "0" "B → A 차단 실패"
fi

_s3p_exit "$_s3p_any_fail"
