#!/bin/bash
# 시나리오 6 Biz-cluster post 검증 (서비스 메시 구성 및 연결)
# ids.env·TC_REPORT 경로는 biz_common_post_init_tc_report 에서만 로드

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/env.sh" 2>/dev/null || true
SCENARIO_NAME_DISPLAY="scen6. 서비스 메시 구성 및 연결 확인 검증 (post-script)"

NAMESPACE="$1"
COUNT=10
shift || true

DEPLOYMENT_NAME_ARG=""
LABEL_SELECTOR_ARG=""
PREFIX_ARG=""
TC_REPORT_ENV_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --deploy|-d) DEPLOYMENT_NAME_ARG="$2"; shift 2 ;;
    --label|-l) LABEL_SELECTOR_ARG="$2"; shift 2 ;;
    --prefix|-p) PREFIX_ARG="$2"; shift 2 ;;
    --tc-report-environment|-e) TC_REPORT_ENV_ARG="$2"; shift 2 ;;
    *) shift ;;
  esac
done
_s6p_cli_target=0
[[ -n "$DEPLOYMENT_NAME_ARG" || -n "$PREFIX_ARG" ]] && _s6p_cli_target=1

# shellcheck source=/dev/null
source "$SCRIPT_DIR/biz-common.sh" 2>/dev/null || true
biz_common_post_init_tc_report 6
declare -F biz_common_set_run_stamp_from_tc_report_dir >/dev/null 2>&1 && biz_common_set_run_stamp_from_tc_report_dir
declare -F biz_common_ensure_ui >/dev/null 2>&1 && biz_common_ensure_ui

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

_s6p_any_fail=0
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
echo -e "\n📥 시나리오 6 리소스 생성 완료 후, 서비스 메시 구성 및 연결 확인 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 \
  && viola_tc_report_ensure_writable_raw_tsv scenario_6_post

S06_INT_ID="INT-VLA-089"
S06_AT_ID="AT-VLA-S06-016"
S06_TC_TITLE="Service mesh 확인"

# =============================================================================
# 헬퍼
# =============================================================================

# 호스트 curl — CURL_PATH(번들) 우선, 없으면 PATH curl, 마지막으로 tools/curl-linux-x86_64
_s6p_curl_bin() {
  if [[ -n "${CURL_PATH:-}" ]] \
    && { command -v "$CURL_PATH" &>/dev/null || [[ -x "$CURL_PATH" ]]; }; then
    printf '%s\n' "$CURL_PATH"
    return 0
  fi
  if command -v curl &>/dev/null; then
    printf 'curl\n'
    return 0
  fi
  local bundled
  bundled="$(cd "${PROJECT_ROOT}/../.." && pwd)/tools/curl-linux-x86_64"
  if [[ -f "$bundled" ]]; then
    chmod +x "$bundled" 2>/dev/null || true
    printf '%s\n' "$bundled"
    return 0
  fi
  printf 'curl\n'
}

# INT/AT 없는 선행 단계 — 화면은 호출부에서 출력, 요약 카운터만 반영 (TC 리포트 미기록)
_s6p_phase_check_pass() {
  ((step_count++)) || true
  ((success_count++)) || true
}

# INT/AT 없는 선행 단계 FAIL — 화면·요약만 반영, 이후 단계 계속
# 화면: message 여러 줄 / record_failure: 단계 번호 + ", "로 이은 한 줄
# (실패 항목 요약은 AT/INT 없는 이름을 제외하므로 "N-M. 제목" 형식으로 기록)
_s6p_phase_check_fail() {
  local step_no="$1" title="$2"
  shift 2
  local fail_msg_joined="" line first=1
  echo "  📄 실패 결과"
  for line in "$@"; do
    [[ -z "$line" ]] && continue
    if [[ $first -eq 1 ]]; then
      biz_common_post_kv "message" "$line"
      first=0
      fail_msg_joined="$line"
    else
      printf '                            %s\n' "$line"
      fail_msg_joined+=", $line"
    fi
  done
  echo ""
  printf '  ❌ FAIL | %s\n' "$title"
  _s6p_any_fail=1
  ((step_count++)) || true
  ((failure_count++)) || true
  declare -f record_failure >/dev/null 2>&1 \
    && record_failure "${step_no}. ${title}" "-" "$fail_msg_joined"
}

_s6p_finish_tc() {
  local ok="$1" fail_msg="${2:-}"
  if [[ "$ok" == "1" ]]; then
    printf '  ✅ PASS | %s | %s\n' "$S06_INT_ID" "$S06_TC_TITLE"
    echo ""
    biz_common_post_record_tc "$S06_AT_ID" "1" "" "[${S06_AT_ID}] ${S06_TC_TITLE}"
    [[ "$_s6p_any_fail" -ne 0 ]] && biz_common_post_exit "$SCENARIO_NAME_DISPLAY" 1
    biz_common_post_exit "$SCENARIO_NAME_DISPLAY" 0
  fi
  echo "  📄 실패 결과"
  biz_common_post_kv "message" "$fail_msg"
  echo ""
  printf '  ❌ FAIL | %s | %s\n' "$S06_INT_ID" "$S06_TC_TITLE"
  biz_common_post_record_tc "$S06_AT_ID" "0" "$fail_msg" "[${S06_AT_ID}] ${S06_TC_TITLE}"
  biz_common_post_exit "$SCENARIO_NAME_DISPLAY" 1
}

_s6p_hdr() {
  local out="     " dash="     " w name
  while (($# >= 2)); do
    w="$1"
    name="$2"
    shift 2
    out+=$(printf '%-*s  ' "$w" "$name")
    dash+=$(printf '%*s  ' "$w" '' | tr ' ' '-')
  done
  printf '%s\n' "${out%"  "}"
  printf '%s\n' "${dash%"  "}"
}

# 시나리오 6 리소스 판별: prefix(있으면) + 종류별 이름 접미
_s6p_match_target() {
  local name="$1" suffix
  shift
  [[ -z "$name" ]] && return 1
  [[ -n "$PREFIX_ARG" && "$name" != "${PREFIX_ARG}"* ]] && return 1
  for suffix in "$@"; do
    [[ "$name" == *"$suffix" ]] && return 0
  done
  return 1
}

_s6p_print_targets() {
  echo "  📄 검증 대상"
  biz_common_post_kv "namespace" "$NAMESPACE"
  biz_common_post_kv "prefix" "$PREFIX_ARG"
  biz_common_post_kv "selector" "$LABEL_SELECTOR_ARG"
}

# create+post cleanup 후 [p] 재실행용: istio-injection 만 임시 복구 후 종료 시 원복
_s6p_istio_orig_kind=""
_s6p_istio_orig_val=""
_s6p_istio_saved=0

_s6p_istio_read() {
  kubectl get ns "$NAMESPACE" -o jsonpath='{.metadata.labels.istio-injection}' 2>/dev/null
}

_s6p_istio_restore() {
  [[ "${_s6p_istio_saved:-0}" -eq 1 ]] || return 0
  _s6p_istio_saved=0
  case "${_s6p_istio_orig_kind}" in
    enabled)
      kubectl label ns "$NAMESPACE" istio-injection=enabled --overwrite >/dev/null 2>&1 || true
      ;;
    disabled)
      kubectl label ns "$NAMESPACE" istio-injection=disabled --overwrite >/dev/null 2>&1 || true
      ;;
    missing)
      kubectl label ns "$NAMESPACE" istio-injection- >/dev/null 2>&1 || true
      ;;
    *)
      kubectl label ns "$NAMESPACE" "istio-injection=${_s6p_istio_orig_val}" --overwrite >/dev/null 2>&1 || true
      ;;
  esac
}

_s6p_istio_on_signal() {
  _s6p_istio_restore
  exit 130
}

_s6p_maybe_restore_istio_injection() {
  local cur cur_lc
  [[ -n "$PREFIX_ARG" ]] || return 0
  kubectl get deploy "${PREFIX_ARG}-deploy-v1" -n "$NAMESPACE" -o name >/dev/null 2>&1 || return 0
  kubectl get deploy "${PREFIX_ARG}-deploy-v2" -n "$NAMESPACE" -o name >/dev/null 2>&1 || return 0

  cur="$(_s6p_istio_read)"
  cur_lc=$(printf '%s' "${cur:-}" | tr '[:upper:]' '[:lower:]')
  if [[ -z "$cur" || "$cur" == "null" ]]; then
    _s6p_istio_orig_kind="missing"
    _s6p_istio_orig_val=""
  elif [[ "$cur_lc" == "enabled" ]]; then
    _s6p_istio_orig_kind="enabled"
    _s6p_istio_orig_val="$cur"
  elif [[ "$cur_lc" == "disabled" ]]; then
    _s6p_istio_orig_kind="disabled"
    _s6p_istio_orig_val="$cur"
  else
    _s6p_istio_orig_kind="other"
    _s6p_istio_orig_val="$cur"
  fi
  _s6p_istio_saved=1
  trap _s6p_istio_restore EXIT
  trap _s6p_istio_on_signal INT TERM

  [[ "$_s6p_istio_orig_kind" == "enabled" ]] && return 0
  kubectl label ns "$NAMESPACE" istio-injection=enabled --overwrite >/dev/null 2>&1 || true
}

# =============================================================================
# 대상 결정
# =============================================================================
# Deployment/Service 오브젝트에는 app 라벨이 없고 Pod 템플릿·Service selector 에만
# 있으므로, 조회는 prefix + 이름 접미로 판별한다. --label 을 준 경우에만 라벨로 좁힌다.

_s6p_label_flags=()
[[ -n "$LABEL_SELECTOR_ARG" ]] && _s6p_label_flags=(-l "$LABEL_SELECTOR_ARG")

if [[ -z "$PREFIX_ARG" && -n "$DEPLOYMENT_NAME_ARG" ]]; then
  PREFIX_ARG="${DEPLOYMENT_NAME_ARG%-deploy-v1}"
  PREFIX_ARG="${PREFIX_ARG%-deploy-v2}"
fi
_s6p_has_create_run=0
biz_common_post_has_create_run 6 && _s6p_has_create_run=1
if [[ "$_s6p_has_create_run" -eq 1 && -z "$PREFIX_ARG" && -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
  PREFIX_ARG="$RESOURCE_PREFIX_NAME"
fi

# kubectl 없음: 클러스터 조회 없이 알고 있는 대상만 출력 후 중단
if ! command -v kubectl >/dev/null 2>&1; then
  _s6p_print_targets
  biz_common_post_abort "kubectl 명령을 찾을 수 없습니다." \
    "PATH에 kubectl이 포함되어 있는지 확인하세요."
fi

# ids run/create 식별과 CLI 대상이 모두 없음: 클러스터 추측 없이 중단 (TC FAIL 아님)
if [[ "$_s6p_has_create_run" -eq 0 && "$_s6p_cli_target" -eq 0 ]]; then
  _s6p_print_targets
  biz_common_post_abort "Service Mesh 검증 대상 리소스를 확인할 수 없습니다." \
    "해당 시나리오의 리소스 생성을 먼저 실행하세요."
fi

_s6p_print_targets
_s6p_maybe_restore_istio_injection

# =============================================================================
# 1. Istio 주입 설정 확인
# =============================================================================

vl_log_phase_header "1. Istio 주입 설정 확인"
vl_log_step_open "1-1. Namespace Istio 주입 라벨 확인 (SCRIPT)"
echo ""

echo "  📄 Istio 주입 설정"
ISTIO_INJECTION=$(kubectl get ns "$NAMESPACE" \
  -o jsonpath='{.metadata.labels.istio-injection}' 2>/dev/null)
ISTIO_INJECTION_LC=$(printf '%s' "${ISTIO_INJECTION:-}" | tr '[:upper:]' '[:lower:]')
biz_common_post_kv "namespace" "$NAMESPACE"
biz_common_post_kv "istio-injection" "${ISTIO_INJECTION:-}"
echo ""
if [[ -z "$ISTIO_INJECTION" || "$ISTIO_INJECTION" == "null" ]]; then
  _s6p_phase_check_fail "1-1" "Istio 주입 설정 확인" "istio-injection 라벨 확인 실패"
elif [[ "$ISTIO_INJECTION_LC" != "enabled" ]]; then
  _s6p_phase_check_fail "1-1" "Istio 주입 설정 확인" "istio-injection=enabled 확인 실패"
else
  echo "  ✅ Istio 주입 설정 확인 완료"
  _s6p_phase_check_pass
fi

# =============================================================================
# 2. Service Mesh 구성 리소스 확인
# =============================================================================

vl_log_phase_header "2. Service Mesh 구성 리소스 확인"
vl_log_step_open "2-1. Service Mesh 리소스 생성 및 상태 확인 (SCRIPT)"
echo ""

_s6p_res_fails=()
_EXPECT_CM_V1="${PREFIX_ARG}-config-v1"
_EXPECT_CM_V2="${PREFIX_ARG}-config-v2"
_EXPECT_DEP_V1="${PREFIX_ARG}-deploy-v1"
_EXPECT_DEP_V2="${PREFIX_ARG}-deploy-v2"
_EXPECT_SVC="${PREFIX_ARG}-svc"
_EXPECT_VS="${PREFIX_ARG}-vs"
_EXPECT_GW="${PREFIX_ARG}-gw"
_EXPECT_DR="${PREFIX_ARG}-dr"

_found_cm_v1=0
_found_cm_v2=0
_found_dep_v1=0
_found_dep_v2=0
_dep_v1_ready_ok=0
_dep_v2_ready_ok=0
_found_svc=0
_found_vs=0
_found_gw=0
_found_dr=0

echo "  📄 ConfigMap"
_s6p_hdr 40 "NAME" 5 "DATA" 6 "AGE"
_cm_printed=0
while read -r name data age _; do
  _s6p_match_target "$name" "-config-v1" "-config-v2" || continue
  printf '     %-*s  %-*s  %s\n' 40 "$name" 5 "$data" "$age"
  _cm_printed=1
  [[ "$name" == "$_EXPECT_CM_V1" ]] && _found_cm_v1=1
  [[ "$name" == "$_EXPECT_CM_V2" ]] && _found_cm_v2=1
done < <(kubectl get configmap -n "$NAMESPACE" --no-headers 2>/dev/null)
[[ "$_cm_printed" -eq 0 ]] && printf '     %-*s  %-*s  %s\n' 40 "-" 5 "-" "-"
echo ""
[[ "$_found_cm_v1" -eq 0 ]] && _s6p_res_fails+=("ConfigMap config-v1 미존재")
[[ "$_found_cm_v2" -eq 0 ]] && _s6p_res_fails+=("ConfigMap config-v2 미존재")

echo "  📄 Deployment"
_s6p_hdr 40 "NAME" 6 "READY" 11 "UP-TO-DATE" 10 "AVAILABLE" 6 "AGE"
_dep_printed=0
while read -r name ready uptodate available age _; do
  _s6p_match_target "$name" "-deploy-v1" "-deploy-v2" || continue
  printf '     %-*s  %-*s  %-*s  %-*s  %s\n' \
    40 "$name" 6 "$ready" 11 "$uptodate" 10 "$available" "$age"
  _dep_printed=1
  if [[ "$name" == "$_EXPECT_DEP_V1" ]]; then
    _found_dep_v1=1
    [[ "$ready" == "1/1" ]] && _dep_v1_ready_ok=1
  fi
  if [[ "$name" == "$_EXPECT_DEP_V2" ]]; then
    _found_dep_v2=1
    [[ "$ready" == "1/1" ]] && _dep_v2_ready_ok=1
  fi
done < <(kubectl get deploy -n "$NAMESPACE" "${_s6p_label_flags[@]}" --no-headers 2>/dev/null)
[[ "$_dep_printed" -eq 0 ]] && printf '     %-*s  %-*s  %-*s  %-*s  %s\n' \
  40 "-" 6 "-" 11 "-" 10 "-" "-"
echo ""
if [[ "$_found_dep_v1" -eq 0 ]]; then
  _s6p_res_fails+=("Deployment deploy-v1 미존재")
elif [[ "$_dep_v1_ready_ok" -eq 0 ]]; then
  _s6p_res_fails+=("Deployment deploy-v1 Ready 상태 미충족")
fi
if [[ "$_found_dep_v2" -eq 0 ]]; then
  _s6p_res_fails+=("Deployment deploy-v2 미존재")
elif [[ "$_dep_v2_ready_ok" -eq 0 ]]; then
  _s6p_res_fails+=("Deployment deploy-v2 Ready 상태 미충족")
fi

echo "  📄 Service"
_s6p_hdr 40 "NAME" 10 "TYPE" 14 "CLUSTER-IP" 8 "PORT"
_svc_printed=0
while IFS=$'\t' read -r name stype cip ports; do
  _s6p_match_target "$name" "-svc" || continue
  printf '     %-*s  %-*s  %-*s  %s\n' 40 "$name" 10 "$stype" 14 "$cip" "$ports"
  _svc_printed=1
  [[ "$name" == "$_EXPECT_SVC" ]] && _found_svc=1
done < <(
  if command -v jq >/dev/null 2>&1; then
    kubectl get svc -n "$NAMESPACE" "${_s6p_label_flags[@]}" -o json 2>/dev/null | jq -r '
      .items[]? | [
        .metadata.name,
        (.spec.type // "-"),
        (.spec.clusterIP // "-"),
        (([.spec.ports[]? | "\(.port)/\(.protocol)"] | join(", ")) // "-")
      ] | @tsv' || true
  else
    kubectl get svc -n "$NAMESPACE" "${_s6p_label_flags[@]}" \
      -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.type}{"\t"}{.spec.clusterIP}{"\t"}{.spec.ports[0].port}{"/"}{.spec.ports[0].protocol}{"\n"}{end}' \
      2>/dev/null
  fi
)
[[ "$_svc_printed" -eq 0 ]] && printf '     %-*s  %-*s  %-*s  %s\n' 40 "-" 10 "-" 14 "-" "-"
echo ""
[[ "$_found_svc" -eq 0 ]] && _s6p_res_fails+=("Service 미존재")

echo "  📄 VirtualService"
_s6p_hdr 40 "NAME" 26 "GATEWAY" 4 "HOST"
_vs_printed=0
while IFS=$'\t' read -r name gw hosts; do
  _s6p_match_target "$name" "-vs" || continue
  printf '     %-*s  %-*s  %s\n' 40 "$name" 26 "${gw:--}" "${hosts:--}"
  _vs_printed=1
  [[ "$name" == "$_EXPECT_VS" ]] && _found_vs=1
done < <(
  if command -v jq >/dev/null 2>&1; then
    kubectl get virtualservices.networking.istio.io -n "$NAMESPACE" -o json 2>/dev/null | jq -r '
      .items[]? | [
        .metadata.name,
        ((.spec.gateways // []) | join(", ")),
        ((.spec.hosts // []) | join(", "))
      ] | @tsv' || true
  else
    kubectl get virtualservices.networking.istio.io -n "$NAMESPACE" \
      -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.gateways[0]}{"\t"}{.spec.hosts[0]}{"\n"}{end}' \
      2>/dev/null
  fi
)
[[ "$_vs_printed" -eq 0 ]] && printf '     %-*s  %-*s  %s\n' 40 "-" 26 "-" "-"
echo ""
[[ "$_found_vs" -eq 0 ]] && _s6p_res_fails+=("VirtualService 미존재")

echo "  📄 Gateway"
_s6p_hdr 40 "NAME"
_gw_printed=0
while read -r name _; do
  _s6p_match_target "$name" "-gw" || continue
  printf '     %s\n' "$name"
  _gw_printed=1
  [[ "$name" == "$_EXPECT_GW" ]] && _found_gw=1
done < <(kubectl get gateways.networking.istio.io -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null)
[[ "$_gw_printed" -eq 0 ]] && printf '     %s\n' "-"
echo ""
[[ "$_found_gw" -eq 0 ]] && _s6p_res_fails+=("Gateway 미존재")

echo "  📄 DestinationRule"
_s6p_hdr 40 "NAME" 28 "HOST"
_dr_printed=0
while IFS=$'\t' read -r name host; do
  _s6p_match_target "$name" "-dr" || continue
  printf '     %-*s  %s\n' 40 "$name" "${host:--}"
  _dr_printed=1
  [[ "$name" == "$_EXPECT_DR" ]] && _found_dr=1
done < <(
  kubectl get destinationrules.networking.istio.io -n "$NAMESPACE" \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.host}{"\n"}{end}' \
    2>/dev/null
)
[[ "$_dr_printed" -eq 0 ]] && printf '     %-*s  %s\n' 40 "-" "-"
echo ""
[[ "$_found_dr" -eq 0 ]] && _s6p_res_fails+=("DestinationRule 미존재")

if [[ ${#_s6p_res_fails[@]} -eq 0 ]]; then
  echo "  ✅ PASS | Service Mesh 구성 리소스 확인"
  _s6p_phase_check_pass
else
  _s6p_phase_check_fail "2-1" "Service Mesh 구성 리소스 확인" "${_s6p_res_fails[@]}"
fi

# =============================================================================
# 3. (INT-VLA-089) Service mesh 확인
# =============================================================================

vl_log_phase_header "3. (${S06_INT_ID}) ${S06_TC_TITLE}"
vl_log_step_open "3-1. Istio Gateway 연결 및 v1/v2 응답 확인 (SCRIPT)"
echo ""

vl_log_wait "istiod 재시작 중..."
kubectl rollout restart -n istio-system deployment istiod >/dev/null 2>&1 || true
kubectl rollout status -n istio-system deployment istiod --timeout=60s >/dev/null 2>&1 || true
echo ""

echo "  📄 Gateway 정보"
GW_CLUSTER_IP=""
GW_PORTS=""
ISTIO_GATEWAY_IP=""
if kubectl get svc istio-gateway -n istio-system &>/dev/null; then
  GW_CLUSTER_IP=$(kubectl get svc istio-gateway -n istio-system \
    -o jsonpath='{.spec.clusterIP}' 2>/dev/null)
  if command -v jq >/dev/null 2>&1; then
    GW_PORTS=$(kubectl get svc istio-gateway -n istio-system -o json 2>/dev/null \
      | jq -r '[.spec.ports[]? | "\(.port)/\(.protocol)"] | join(", ")' || true)
  else
    GW_PORTS=$(kubectl get svc istio-gateway -n istio-system \
      -o jsonpath='{range .spec.ports[*]}{.port}/{.protocol}{", "}{end}' 2>/dev/null \
      | sed 's/, $//')
  fi
  LB_IP=$(kubectl get svc istio-gateway -n istio-system \
    -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null)
  LB_HOST=$(kubectl get svc istio-gateway -n istio-system \
    -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null)
  if [[ -n "$LB_IP" ]]; then
    ISTIO_GATEWAY_IP="$LB_IP"
  elif [[ -n "$LB_HOST" ]]; then
    ISTIO_GATEWAY_IP="$LB_HOST"
  elif [[ -n "$GW_CLUSTER_IP" && "$GW_CLUSTER_IP" != "None" ]]; then
    ISTIO_GATEWAY_IP="$GW_CLUSTER_IP"
  fi
  biz_common_post_kv "service" "istio-gateway"
  biz_common_post_kv "clusterIP" "$GW_CLUSTER_IP"
  biz_common_post_kv "ports" "$GW_PORTS"
  if [[ -n "$ISTIO_GATEWAY_IP" ]]; then
    biz_common_post_kv "endpoint" "http://${ISTIO_GATEWAY_IP}:80/"
  else
    biz_common_post_kv "endpoint" ""
  fi
  echo ""
else
  biz_common_post_kv "service" "istio-gateway"
  biz_common_post_kv "status" "Not Found"
  echo ""
  _s6p_finish_tc "0" "istio-gateway Service 확인 실패"
fi

if [[ -z "$ISTIO_GATEWAY_IP" ]]; then
  _s6p_finish_tc "0" "Gateway 접속 주소 확인 실패"
fi

echo "  📄 Gateway 요청 응답"
echo "     Gateway Endpoint로 curl 요청을 ${COUNT}회 수행하여 v1/v2 서비스 응답을 확인합니다."
echo ""
_s6p_curl_cmd="$(_s6p_curl_bin)"
v1_total=0
v2_total=0
other_total=0
for ((i = 1; i <= COUNT; i++)); do
  RESPONSE=$("$_s6p_curl_cmd" -sS --connect-timeout 15 --max-time 60 \
    "http://${ISTIO_GATEWAY_IP}:80/" 2>/dev/null || true)
  if [[ "$RESPONSE" == *"Hello, I'm v1!"* ]]; then
    display="Hello, I'm v1!"
    v1_total=$((v1_total + 1))
  elif [[ "$RESPONSE" == *"Hello, I'm v2!"* ]]; then
    display="Hello, I'm v2!"
    v2_total=$((v2_total + 1))
  else
    display=$(printf '%s' "$RESPONSE" | tr -d '\r' | sed 's/<[^>]*>//g' \
      | tr '\n' ' ' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    [[ -z "$display" ]] && display="(empty)"
    other_total=$((other_total + 1))
  fi
  printf '     %-4s %s\n' "[$i]" "$display"
done
echo ""

echo "  📄 응답 집계"
echo "     Total: ${COUNT} | v1: ${v1_total} | v2: ${v2_total} | Other: ${other_total}"
echo ""

if (( (v1_total + v2_total) > 0 )) && (( other_total == 0 )); then
  _s6p_finish_tc "1"
else
  _s6p_finish_tc "0" "Gateway 응답 검증 실패"
fi
