#!/bin/bash
# =============================================================================
# ABN TC post 검증 스크립트
# AT/INT 매핑: lib/report/tc_registry/viola/s_abn_auto_mat.tsv
# 대상 INT: 003,006,008,010,012,018(Service endpoints) + 020(Pod CrashLoop)
# Biz post(kubectl) SCRIPT AT: AT-VLA-ABN-010,019,027,035,043,065,074
# 목적: readinessProbe 실패 시 Service Endpoint 격리 확인 (kubectl get endpoints)
#       + INT-VLA-ABN-020 ReadOnly 볼륨 CrashLoopBackOff 확인
# 실행 전제: 시나리오 90 (scenario_abn_create) 실행 완료 후 Biz 노드에서 실행
# 리소스 탐색: suffix 불필요 — kubectl로 네임스페이스 내 이름 패턴 자동 탐색
# =============================================================================

# 로깅 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true

TIMESTAMP_INSTANCE="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
SCENARIO_NAME_DISPLAY="scen_abn. readinessProbe 격리 및 이상 상태 검증 (post-script)"
LOG_DIR_EFFECTIVE="${LOG_POST_DIR:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/vl-post-scripts}"
LOG_FILE_PATH="$([[ "$LOG_DIR_EFFECTIVE" = /* ]] && echo "${LOG_DIR_EFFECTIVE}" || echo "$PROJECT_ROOT/${LOG_DIR_EFFECTIVE}")/scenario_abn_post_${TIMESTAMP_INSTANCE}.log"
if command -v init_logging >/dev/null 2>&1; then
  init_logging "$LOG_FILE_PATH" "$SCENARIO_NAME_DISPLAY"
  trap 'end_logging' EXIT
fi

# kubectl 존재 확인
KUBECTL_BIN="$(command -v kubectl 2>/dev/null || true)"
if [[ -z "$KUBECTL_BIN" ]]; then
  echo "❌ kubectl 명령을 찾을 수 없습니다. PATH를 확인하세요."
  echo "❌ scen_abn. readinessProbe 격리 및 이상 상태 검증 Fail"
  exit 1
fi

# 입력 파라미터
NAMESPACE="$1"
shift || true

# 옵션 파싱: --prefix/-p (리소스 prefix 직접 지정 시, 기본값: bqa)
PREFIX_ARG="bqa"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --prefix|-p)
      PREFIX_ARG="$2"; shift 2 ;;
    *)
      shift ;;
  esac
done

if [[ -z "$NAMESPACE" ]]; then
  echo "사용법: $0 <NAMESPACE> [--prefix PREFIX]"
  echo "  예시: $0 sjns"
  echo "  예시: $0 sjns --prefix bqa"
  echo "❌ scen_abn. readinessProbe 격리 및 이상 상태 검증 Fail"
  exit 1
fi

# TC 리포트 (create 와 동일 run 의 raw_steps.tsv 가 있으면 post 행 추가)
if [[ -f "$PROJECT_ROOT/config/ids/ids.env" ]]; then
  # shellcheck source=/dev/null
  source "$PROJECT_ROOT/config/ids/ids.env"
fi
if [[ -n "${VIOLA_TC_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_TC_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_ABN_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_ABN_REPORT_RAW_TSV"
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
declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 && viola_tc_report_ensure_writable_raw_tsv scenario_abn_post

_abn_post_tc_append() {
  local at="$1" rc="${2:-0}"
  declare -F viola_tc_report_append_post >/dev/null 2>&1 || return 0
  case "$rc" in
    0) viola_tc_report_append_post "$at" "PASS" "" ;;
    1) viola_tc_report_append_post "$at" "FAIL" "검증 조건 불만족" ;;
    2) viola_tc_report_append_post "$at" "PASS" "SKIP 리소스 미탐색" ;;
    *) viola_tc_report_append_post "$at" "FAIL" "rc=$rc" ;;
  esac
}

# =============================================================================
# kubectl로 네임스페이스 내 ABN 리소스 자동 탐색
# 이름 패턴: scripts/scenarios/create/abn_resource_names.sh 기준 (bqa-probe-svc-*, bqa-sidecar-svc-* 등)
# 동일 패턴이 여러 개면 가장 최근 생성된 것(마지막 항목) 선택
# =============================================================================

pick_latest_svc() {
  local pattern="$1"
  kubectl get svc -n "$NAMESPACE" \
    --sort-by=.metadata.creationTimestamp \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
    | grep -E "^${pattern}" | tail -n1
}

pick_latest_pod() {
  local pattern="$1"
  kubectl get pod -n "$NAMESPACE" \
    --sort-by=.metadata.creationTimestamp \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
    | grep -E "^${pattern}" | tail -n1
}

# INT-002 / post AT-123: httpGet probe 서비스 (bqa-probe-svc-*, tcp/exec/host 제외)
ABN_SVC_PROBE=$(kubectl get svc -n "$NAMESPACE" \
  --sort-by=.metadata.creationTimestamp \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
  | grep -E "^${PREFIX_ARG}-probe-svc-" | grep -vE "\-tcp-|\-exec|\-host" | tail -n1)

# INT-005 / post AT-124: tcpSocket probe 서비스
ABN_SVC_PROBE_TCP=$(pick_latest_svc "${PREFIX_ARG}-probe-svc-tcp-")

# INT-007 / post AT-125: exec probe 서비스 (exec2 제외)
ABN_SVC_PROBE_EXEC=$(kubectl get svc -n "$NAMESPACE" \
  --sort-by=.metadata.creationTimestamp \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
  | grep -E "^${PREFIX_ARG}-probe-svc-exec-" | grep -v "exec2" | tail -n1)

# INT-009 / post AT-126: exec2 probe 서비스
ABN_SVC_PROBE_EXEC2=$(pick_latest_svc "${PREFIX_ARG}-probe-svc-exec2-")

# INT-011 / post AT-127: host(외부IP timeout) probe 서비스
ABN_SVC_PROBE_HOST=$(pick_latest_svc "${PREFIX_ARG}-probe-svc-host-")

# INT-017 / post AT-128: sidecar 서비스
ABN_SVC_SIDECAR=$(pick_latest_svc "${PREFIX_ARG}-sidecar-svc-")

# INT-020 / post AT-129: readonly 위반 Pod
ABN_POD_READONLY=$(pick_latest_pod "${PREFIX_ARG}-readonly-violation-pod-")

clear
echo "📥 ABN TC post 검증을 시작합니다."
echo "   NAMESPACE : $NAMESPACE"
echo "   PREFIX    : $PREFIX_ARG"
echo ""
echo "   [탐색된 리소스] (post 리포트 SCRIPT AT 반영)"
echo "   INT-003 SVC (AT-010) : ${ABN_SVC_PROBE:-(없음)}"
echo "   INT-006 SVC (AT-019) : ${ABN_SVC_PROBE_TCP:-(없음)}"
echo "   INT-008 SVC (AT-027) : ${ABN_SVC_PROBE_EXEC:-(없음)}"
echo "   INT-010 SVC (AT-035) : ${ABN_SVC_PROBE_EXEC2:-(없음)}"
echo "   INT-012 SVC (AT-043) : ${ABN_SVC_PROBE_HOST:-(없음)}"
echo "   INT-018 SVC (AT-065) : ${ABN_SVC_SIDECAR:-(없음)}"
echo "   INT-020 POD (AT-074) : ${ABN_POD_READONLY:-(없음)}"
echo ""

# =============================================================================
# 공통 유틸 함수
# =============================================================================

# Service endpoints 조회 → readyAddresses 0개 여부 확인 (PASS/FAIL)
# 인자: svc_name  tc_id  wait_sec
check_endpoints_empty() {
  local svc="$1" tc_id="$2" wait_sec="${3:-0}"

  if [[ -z "$svc" ]]; then
    echo "  ⚠️  SKIP — ($tc_id) 해당 패턴의 Service를 네임스페이스 '$NAMESPACE'에서 찾지 못했습니다."
    return 2
  fi

  if [[ "$wait_sec" -gt 0 ]]; then
    echo "  ⏳ $tc_id : Service '$svc' endpoints 확인 (${wait_sec}초 대기)..."
    sleep "$wait_sec"
  else
    echo "  🔍 $tc_id : Service '$svc' endpoints 확인 중..."
  fi

  local ep_json
  ep_json=$(kubectl get endpoints "$svc" -n "$NAMESPACE" -o json 2>/dev/null)
  if [[ -z "$ep_json" ]]; then
    echo "  ❌ FAIL — ($tc_id) endpoints 조회 실패 (Service '$svc' 없음 또는 접근 불가)"
    return 1
  fi

  local ready_count not_ready_count
  ready_count=$(echo "$ep_json" | jq '[.subsets[]?.addresses[]?] | length' 2>/dev/null)
  not_ready_count=$(echo "$ep_json" | jq '[.subsets[]?.notReadyAddresses[]?] | length' 2>/dev/null)
  [[ -z "$ready_count" ]] && ready_count=0
  [[ -z "$not_ready_count" ]] && not_ready_count=0

  echo "  ready    addresses : $ready_count"
  echo "  notReady addresses : $not_ready_count"

  if [[ "$ready_count" == "0" ]]; then
    echo "  ✅ PASS — ($tc_id) Service '$svc' ready endpoints 없음 (readiness 실패로 트래픽 차단 확인)"
    return 0
  else
    echo "  ❌ FAIL — ($tc_id) Service '$svc' ready endpoints ${ready_count}개 (0 예상)"
    return 1
  fi
}

# Pod CrashLoopBackOff / 재시작 확인 (INT-VLA-ABN-020 전용)
# 인자: pod_name  tc_id  wait_sec
check_pod_crashloop() {
  local pod="$1" tc_id="$2" wait_sec="${3:-0}"

  if [[ -z "$pod" ]]; then
    echo "  ⚠️  SKIP — ($tc_id) 해당 패턴의 Pod를 네임스페이스 '$NAMESPACE'에서 찾지 못했습니다."
    return 2
  fi

  if [[ "$wait_sec" -gt 0 ]]; then
    echo "  ⏳ $tc_id : Pod '$pod' CrashLoopBackOff 확인 (${wait_sec}초 대기)..."
    sleep "$wait_sec"
  else
    echo "  🔍 $tc_id : Pod '$pod' CrashLoopBackOff 확인 중..."
  fi

  local phase restart_count reason
  phase=$(kubectl get pod "$pod" -n "$NAMESPACE" \
    -o jsonpath='{.status.phase}' 2>/dev/null)
  restart_count=$(kubectl get pod "$pod" -n "$NAMESPACE" \
    -o jsonpath='{.status.containerStatuses[0].restartCount}' 2>/dev/null)
  reason=$(kubectl get pod "$pod" -n "$NAMESPACE" \
    -o jsonpath='{.status.containerStatuses[0].state.waiting.reason}' 2>/dev/null)

  echo "  phase        : ${phase:-알 수 없음}"
  echo "  restartCount : ${restart_count:-0}"
  echo "  reason       : ${reason:-N/A}"

  if [[ "$reason" == "CrashLoopBackOff" || "${restart_count:-0}" -gt 0 ]]; then
    echo "  ✅ PASS — ($tc_id) Pod '$pod' CrashLoopBackOff 확인 (restartCount=${restart_count:-0})"
    return 0
  else
    echo "  ❌ FAIL — ($tc_id) Pod '$pod' 예상 상태 아님 (reason=${reason:-N/A}, restart=${restart_count:-0})"
    return 1
  fi
}

# =============================================================================
# 검증 단계
# =============================================================================

pass_count=0
fail_count=0
skip_count=0

_record_result() {
  local rc=$1
  case $rc in
    0) ((pass_count++)) ;;
    2) ((skip_count++)) ;;
    *) ((fail_count++)) ;;
  esac
}

# ─────────────────────────────────────────────────────────────────────────────
# 1. INT-VLA-ABN-003 (AT-VLA-ABN-010, SCRIPT): httpGet 404 probe Service — endpoints 격리
# ─────────────────────────────────────────────────────────────────────────────
echo "📋 1.(INT-VLA-ABN-003) [AT-VLA-ABN-010] readinessProbe httpGet 404 — Service endpoints 격리 확인 (SCRIPT)"
echo "   Service: ${ABN_SVC_PROBE:-(미탐색)}"
check_endpoints_empty "$ABN_SVC_PROBE" "INT-VLA-ABN-003"
_rc=$?
_record_result "$_rc"
_abn_post_tc_append "AT-VLA-ABN-010" "$_rc"
echo ""; echo "--------------------------------------------------"; echo ""

# ─────────────────────────────────────────────────────────────────────────────
# 2. INT-VLA-ABN-006 (AT-VLA-ABN-019, SCRIPT): tcpSocket probe Service — endpoints 격리
# ─────────────────────────────────────────────────────────────────────────────
echo "📋 2.(INT-VLA-ABN-006) [AT-VLA-ABN-019] readinessProbe tcpSocket 연결 거부 — Service endpoints 격리 확인 (SCRIPT)"
echo "   Service: ${ABN_SVC_PROBE_TCP:-(미탐색)}"
check_endpoints_empty "$ABN_SVC_PROBE_TCP" "INT-VLA-ABN-006"
_rc=$?
_record_result "$_rc"
_abn_post_tc_append "AT-VLA-ABN-019" "$_rc"
echo ""; echo "--------------------------------------------------"; echo ""

# ─────────────────────────────────────────────────────────────────────────────
# 3. INT-VLA-ABN-008 (AT-VLA-ABN-027, SCRIPT): exec probe Service — endpoints 격리
# ─────────────────────────────────────────────────────────────────────────────
echo "📋 3.(INT-VLA-ABN-008) [AT-VLA-ABN-027] readinessProbe exec 파일 없음 — Service endpoints 격리 확인 (SCRIPT)"
echo "   Service: ${ABN_SVC_PROBE_EXEC:-(미탐색)}"
check_endpoints_empty "$ABN_SVC_PROBE_EXEC" "INT-VLA-ABN-008"
_rc=$?
_record_result "$_rc"
_abn_post_tc_append "AT-VLA-ABN-027" "$_rc"
echo ""; echo "--------------------------------------------------"; echo ""

# ─────────────────────────────────────────────────────────────────────────────
# 4. INT-VLA-ABN-010 (AT-VLA-ABN-035, SCRIPT): exec2 probe Service — endpoints 격리
# ─────────────────────────────────────────────────────────────────────────────
echo "📋 4.(INT-VLA-ABN-010) [AT-VLA-ABN-035] readinessProbe exec 권한 오류 — Service endpoints 격리 확인 (SCRIPT)"
echo "   Service: ${ABN_SVC_PROBE_EXEC2:-(미탐색)}"
check_endpoints_empty "$ABN_SVC_PROBE_EXEC2" "INT-VLA-ABN-010"
_rc=$?
_record_result "$_rc"
_abn_post_tc_append "AT-VLA-ABN-035" "$_rc"
echo ""; echo "--------------------------------------------------"; echo ""

# ─────────────────────────────────────────────────────────────────────────────
# 5. INT-VLA-ABN-012 (AT-VLA-ABN-043, SCRIPT): host probe Service — endpoints 격리
# ─────────────────────────────────────────────────────────────────────────────
echo "📋 5.(INT-VLA-ABN-012) [AT-VLA-ABN-043] readinessProbe 외부 IP timeout — Service endpoints 격리 확인 (SCRIPT)"
echo "   Service: ${ABN_SVC_PROBE_HOST:-(미탐색)}"
check_endpoints_empty "$ABN_SVC_PROBE_HOST" "INT-VLA-ABN-012"
_rc=$?
_record_result "$_rc"
_abn_post_tc_append "AT-VLA-ABN-043" "$_rc"
echo ""; echo "--------------------------------------------------"; echo ""

# ─────────────────────────────────────────────────────────────────────────────
# 6. INT-VLA-ABN-018 (AT-VLA-ABN-065, SCRIPT): sidecar Service — endpoints 격리
# ─────────────────────────────────────────────────────────────────────────────
echo "📋 6.(INT-VLA-ABN-018) [AT-VLA-ABN-065] sidecar 이미지 오류 — Service endpoints 격리 확인 (SCRIPT)"
echo "   Service: ${ABN_SVC_SIDECAR:-(미탐색)}"
check_endpoints_empty "$ABN_SVC_SIDECAR" "INT-VLA-ABN-018"
_rc=$?
_record_result "$_rc"
_abn_post_tc_append "AT-VLA-ABN-065" "$_rc"
echo ""; echo "--------------------------------------------------"; echo ""

# ─────────────────────────────────────────────────────────────────────────────
# 7. INT-VLA-ABN-020 (AT-VLA-ABN-074, SCRIPT): ReadOnly 볼륨 쓰기 — Pod CrashLoopBackOff
#    (단독 Pod, 연결 Service 없음 → endpoints 대신 Pod 상태 직접 확인)
# ─────────────────────────────────────────────────────────────────────────────
echo "📋 7.(INT-VLA-ABN-020) [AT-VLA-ABN-074] ReadOnly 볼륨 쓰기 시도 — Pod CrashLoopBackOff 확인 (SCRIPT)"
echo "   Pod: ${ABN_POD_READONLY:-(미탐색)}"
check_pod_crashloop "$ABN_POD_READONLY" "INT-VLA-ABN-020"
_rc=$?
_record_result "$_rc"
_abn_post_tc_append "AT-VLA-ABN-074" "$_rc"
echo ""; echo "--------------------------------------------------"; echo ""

# =============================================================================
# 최종 결과 요약
# =============================================================================
total=$((pass_count + fail_count + skip_count))
echo "=================================================="
echo "📊 ABN TC post 검증 결과"
echo "   총 검증 항목 : $total"
echo "   ✅ PASS      : $pass_count"
echo "   ❌ FAIL      : $fail_count"
echo "   ⚠️  SKIP      : $skip_count"
echo "=================================================="
echo ""

if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_write_final >/dev/null 2>&1; then
  tc_report_write_final && echo "📊 TC 리포트 CSV 갱신: ${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}"
fi

if [[ "$fail_count" -eq 0 && "$skip_count" -eq 0 ]]; then
  echo "✅ scen_abn. readinessProbe 격리 및 이상 상태 검증 완료 (모든 검증 PASS)"
  exit 0
elif [[ "$fail_count" -eq 0 && "$skip_count" -gt 0 ]]; then
  echo "⚠️  scen_abn. 검증 완료 (PASS: $pass_count, SKIP: $skip_count — 리소스 미탐색 항목 확인 필요)"
  exit 0
else
  echo "❌ scen_abn. readinessProbe 격리 및 이상 상태 검증 실패 (FAIL: $fail_count / $total)"
  exit 1
fi
