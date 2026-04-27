#!/bin/bash

# 로깅/환경 로드 (products/viola 기준 — automation-unified/lib/logger.sh)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true

TIMESTAMP_INSTANCE="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
SCENARIO_NAME_DISPLAY="scen12. 고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 사후 점검 (post-script)"
LOG_DIR_EFFECTIVE="${LOG_POST_DIR:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/vl-post-scripts}"
LOG_FILE_PATH="$([[ "$LOG_DIR_EFFECTIVE" = /* ]] && echo "${LOG_DIR_EFFECTIVE}" || echo "$PROJECT_ROOT/${LOG_DIR_EFFECTIVE}")/scenario_12_post_${TIMESTAMP_INSTANCE}.log"
if command -v init_logging >/dev/null 2>&1; then
  init_logging "$LOG_FILE_PATH" "$SCENARIO_NAME_DISPLAY"
  trap 'end_logging' EXIT
fi

# kubectl 래퍼 (sudo/경로 이슈 대응)
KUBECTL_BIN="$(command -v kubectl 2>/dev/null || true)"
if [[ -z "$KUBECTL_BIN" ]]; then
  echo "❌ kubectl 명령을 찾을 수 없습니다. PATH를 확인하세요."
  echo "❌ scen12. 고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 사후 점검 Fail"
  exit 1
fi

# 입력 파라미터
NAMESPACE_IN="$1"; shift || true
RELEASE_ARG=""; SECRET_ARG=""; SC_ARG=""; SVC_ARG=""; SVC_HL_ARG=""; TIMEOUT_ARG="240"; LABEL_ARG=""; TC_REPORT_ENV_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --release|-r) RELEASE_ARG="$2"; shift 2 ;;
    --secret|-s)  SECRET_ARG="$2"; shift 2 ;;
    --storage-class|-c) SC_ARG="$2"; shift 2 ;;
    --service-primary) SVC_ARG="$2"; shift 2 ;;
    --service-headless) SVC_HL_ARG="$2"; shift 2 ;;
    --timeout|-t) TIMEOUT_ARG="$2"; shift 2 ;;
    --label|-l)   LABEL_ARG="$2"; shift 2 ;;
    --tc-report-environment|-e) TC_REPORT_ENV_ARG="$2"; shift 2 ;;
    *) shift ;;
  esac
done

# ids.env (STATEFULSET_NAME / SECRET_NAME / STORAGE_CLASS / SERVICE_1_NAME·SERVICE_2_NAME 등)
if [[ -f "$PROJECT_ROOT/config/ids/ids.env" ]]; then
  # shellcheck source=/dev/null
  source "$PROJECT_ROOT/config/ids/ids.env"
fi

if [[ -n "${TC_REPORT_ENV_ARG:-}" ]]; then
  export TC_REPORT_ENVIRONMENT="$TC_REPORT_ENV_ARG"
  export TC_REPORT_POST_ENV_FROM_CLI=1
fi
if [[ -n "${VIOLA_TC_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_TC_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S12_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S12_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S1_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S1_REPORT_RAW_TSV"
fi
_REPO_ROOT="$(cd "$PROJECT_ROOT/../.." && pwd)"
# shellcheck source=/dev/null
source "$_REPO_ROOT/lib/report/tc_report.sh" 2>/dev/null || true
declare -F tc_report_apply_pinned_run_dir_from_env >/dev/null 2>&1 && tc_report_apply_pinned_run_dir_from_env
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/report/viola_tc_id_map.sh" 2>/dev/null || true
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/report/viola_tc_report_hooks.sh" 2>/dev/null || true
unset _REPO_ROOT
if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_prompt_run_network_post >/dev/null 2>&1; then
  tc_report_prompt_run_network_post
fi
declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 && viola_tc_report_ensure_writable_raw_tsv scenario_12_post

_s12_tc_post_append() {
  local at="$1" res="$2" note="${3:-}"
  declare -F viola_tc_report_append_post >/dev/null 2>&1 && viola_tc_report_append_post "$at" "$res" "$note"
}

# 기본값 조합 (인자 > ids.env > 라벨 기반 자동 탐색)
NAMESPACE="${NAMESPACE_IN:-${NAMESPACE:-}}"
RELEASE_NAME="${RELEASE_ARG:-${STATEFULSET_NAME:-}}"
SECRET_NAME_EFF="${SECRET_ARG:-${SECRET_NAME:-}}"
STORAGE_CLASS_EFF="${SC_ARG:-${STORAGE_CLASS_NAME:-}}"
# 인덱스 컨벤션 우선(SERVICE_1_NAME=Headless, SERVICE_2_NAME=ClusterIP), 구버전 키로 폴백
SVC_PRIMARY_EFF="${SVC_ARG:-${SERVICE_2_NAME:-${SERVICE_NAME:-}}}"
SVC_HEADLESS_EFF="${SVC_HL_ARG:-${SERVICE_1_NAME:-${SERVICE_HEADLESS_NAME:-}}}"

if [[ -z "$NAMESPACE" ]]; then
  echo "사용법: $0 <NAMESPACE> [--release NAME] [--secret NAME] [--storage-class NAME] [--service-primary NAME] [--service-headless NAME] [--timeout SEC] [--label key=value]"
  echo "❌ scen12. 고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 사후 점검 Fail"; exit 1
fi

# 자동 탐색 (bqa-s12-*-mariadb 네이밍 기반)
if [[ -z "$RELEASE_NAME" ]]; then
  RELEASE_NAME="$(kubectl get sts -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -E '^bqa-s12-.*-mariadb$' | head -n 1)"
fi
if [[ -z "$SECRET_NAME_EFF" ]]; then
  SECRET_NAME_EFF="$(kubectl get secret -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -E '^bqa-s12-.*-mariadb-auth$' | head -n 1)"
fi
if [[ -z "$STORAGE_CLASS_EFF" ]]; then
  STORAGE_CLASS_EFF="$(kubectl get sc -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | head -n 1)"
fi
if [[ -z "$SVC_HEADLESS_EFF" && -n "$RELEASE_NAME" ]]; then
  SVC_HEADLESS_EFF="$(kubectl get svc -n "$NAMESPACE" -l "app=$RELEASE_NAME,service-type=headless" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
fi
if [[ -z "$SVC_PRIMARY_EFF" && -n "$RELEASE_NAME" ]]; then
  SVC_PRIMARY_EFF="$(kubectl get svc -n "$NAMESPACE" -l "app=$RELEASE_NAME,service-type=primary" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
fi

LABEL_SELECTOR="${LABEL_ARG:-app=$RELEASE_NAME}"

clear
echo "📥 시나리오 12 리소스 생성 완료 후, NFS CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 확인 검증을 시작합니다."
echo ""
echo "   ▪ NAMESPACE              : $NAMESPACE"
echo "   ▪ STATEFULSET            : ${RELEASE_NAME:-(탐색 실패)}"
echo "   ▪ SERVICE (Headless)     : ${SVC_HEADLESS_EFF:-(탐색 실패)}"
echo "   ▪ SERVICE (ClusterIP)    : ${SVC_PRIMARY_EFF:-(탐색 실패)}"
echo "   ▪ SECRET                 : ${SECRET_NAME_EFF:-(탐색 실패)}"
echo "   ▪ STORAGE_CLASS          : ${STORAGE_CLASS_EFF:-(탐색 실패)}"
echo "   ▪ LABEL_SELECTOR         : $LABEL_SELECTOR"
echo ""

pass_all=true
SEPLINE="+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"

# --- Pod mariadb 컨테이너 exec 가능할 때까지 대기 ---
_s12_post_wait_pod_exec_ready() {
  local _ns="$1" _pod="$2" _max="${3:-30}"
  local _try
  for ((_try = 1; _try <= _max; _try++)); do
    if kubectl exec -n "$_ns" "$_pod" -c mariadb -- sh -c 'exit 0' >/dev/null 2>&1; then
      echo "  ✓ 컨테이너 exec 준비 완료 (try=$_try)"
      return 0
    fi
    sleep 2
  done
  return 1
}

# --- testdb 검증용 MySQL 묶음: SHOW DATABASES / SHOW TABLES / SELECT t1 (로그에 [1/3]~[3/3] 구분) ---
s12_post_run_scen12_db_checks() {
  local _ns="$1" _pod="$2" _pw="$3"
  [[ -z "$_ns" || -z "$_pod" || -z "$_pw" ]] && return 2
  kubectl exec -n "$_ns" "$_pod" -c mariadb -- \
    env S12_ROOT_PW="$_pw" \
    bash -lc 'MYSQL_BIN="$(command -v mariadb 2>/dev/null || command -v mysql 2>/dev/null || echo /opt/bitnami/mariadb/bin/mariadb)";
      _b="$(basename "$MYSQL_BIN")";
      [[ "$_b" == mariadb ]] && _ssl=--ssl=0 || _ssl=--ssl-mode=DISABLED;
      set -e;
      echo "";
      echo "  ----- [1/3] SHOW DATABASES -----";
      "$MYSQL_BIN" --protocol=TCP -uroot -p"$S12_ROOT_PW" $_ssl -e "SHOW DATABASES";
      echo "";
      echo "  ----- [2/3] USE testdb; SHOW TABLES -----";
      "$MYSQL_BIN" --protocol=TCP -uroot -p"$S12_ROOT_PW" $_ssl -e "USE testdb; SHOW TABLES;";
      echo "";
      echo "  ----- [3/3] USE testdb; SELECT * FROM t1 -----";
      "$MYSQL_BIN" --protocol=TCP -uroot -p"$S12_ROOT_PW" $_ssl -e "USE testdb; SELECT * FROM t1;"
    '
}

# --- testdb.t1 행 덤프(탭·헤더 생략, id 정렬) — 재기동 전·후 cmp 비교용 ---
s12_post_dump_testdb_t1_for_compare() {
  local _ns="$1" _pod="$2" _pw="$3" _out="$4"
  [[ -z "$_out" ]] && return 2
  kubectl exec -n "$_ns" "$_pod" -c mariadb -- \
    env S12_ROOT_PW="$_pw" \
    bash -lc 'MYSQL_BIN="$(command -v mariadb 2>/dev/null || command -v mysql 2>/dev/null || echo /opt/bitnami/mariadb/bin/mariadb)";
      _b="$(basename "$MYSQL_BIN")";
      [[ "$_b" == mariadb ]] && _ssl=--ssl=0 || _ssl=--ssl-mode=DISABLED;
      "$MYSQL_BIN" --protocol=TCP -uroot -p"$S12_ROOT_PW" $_ssl -N -B -e "USE testdb; SELECT id, v FROM t1 ORDER BY id;"
    ' >"$_out" 2>/dev/null || return 1
  return 0
}

# 1. INT-VLA-113 NFS CSI 기반 MariaDB 서비스 배포 - 환경 확인
echo -e "📋 1. (INT-VLA-113) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백1] 고객사 csi storageclass 설치 확인 - 환경 확인 \n"
echo "1-1. CSIDriver 확인 "
tc_s12_001_result="PASS"
kubectl get csidrivers || tc_s12_001_result="FAIL"
echo ""

echo "1-2. 고객사 StorageClass 확인"
if [[ -n "${KUBE_CONFIG:-}" ]]; then
  kubectl --kubeconfig="$KUBE_CONFIG" get storageclass || tc_s12_001_result="FAIL"
else
  echo "  (KUBE_CONFIG 미설정 — 기본 kubeconfig로 조회)"
  kubectl get storageclass || tc_s12_001_result="FAIL"
fi
echo "$SEPLINE"
echo ""
if [[ "$tc_s12_001_result" == "PASS" ]]; then
  _s12_tc_post_append "AT-VLA-S12-001" "PASS" ""
else
  _s12_tc_post_append "AT-VLA-S12-001" "FAIL" "CSIDriver/StorageClass 사전 환경 확인 실패"
fi
echo ""

# 2. INT-VLA-114 Mariadb Secret 확인
echo -e "📋 2. (INT-VLA-114) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 2] Mariadb를 위한 secret 생성\n"
echo ""
echo " 2-1. Secret 확인"
kubectl get secret -n "$NAMESPACE" | grep -E "bqa-s12|NAME" || true
echo ""
if [[ -n "$SECRET_NAME_EFF" ]]; then
  echo " 2-2. Secret keys"
  kubectl get secret -n "$NAMESPACE" "$SECRET_NAME_EFF" -o json 2>/dev/null | jq -r '.data | keys[] | "    · \(.)"' 2>/dev/null
fi
tc_s12_secret_at_result="PASS"
if [[ -z "$SECRET_NAME_EFF" ]]; then
  tc_s12_secret_at_result="FAIL"
elif ! kubectl get secret -n "$NAMESPACE" "$SECRET_NAME_EFF" -o name >/dev/null 2>&1; then
  tc_s12_secret_at_result="FAIL"
fi
if [[ "$tc_s12_secret_at_result" == "PASS" ]]; then
  _s12_tc_post_append "AT-VLA-S12-004" "PASS" ""
  _s12_tc_post_append "AT-VLA-S12-005" "PASS" ""
else
  _s12_tc_post_append "AT-VLA-S12-004" "FAIL" "Secret 존재 확인 실패 (${SECRET_NAME_EFF:-이름 없음})"
  _s12_tc_post_append "AT-VLA-S12-005" "FAIL" "Secret GET 확인 실패 (${SECRET_NAME_EFF:-이름 없음})"
  pass_all=false
fi
echo "$SEPLINE"
echo ""

# 3. INT-VLA-115 NFS StorageClass 확인
echo -e "📋 3. (INT-VLA-115) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 3] 고객사에서 사용하는 csi기반 storageclass 생성 \n"
echo ""
echo " 3-1. StorageClass 목록"
kubectl get sc | grep -E "NAME" || true
echo ""
if [[ -n "$STORAGE_CLASS_EFF" ]]; then
  echo " 3-2. StorageClass 상세 ($STORAGE_CLASS_EFF)"
  kubectl get sc "$STORAGE_CLASS_EFF" -o wide
  echo ""
  echo " 3-3. parameters"
  kubectl get sc "$STORAGE_CLASS_EFF" -o json 2>/dev/null | jq -r '.parameters | to_entries[] | "    · \(.key)=\(.value)"' 2>/dev/null
fi
tc_s12_sc_at_result="PASS"
if [[ -z "$STORAGE_CLASS_EFF" ]]; then
  tc_s12_sc_at_result="FAIL"
elif ! kubectl get sc "$STORAGE_CLASS_EFF" -o name >/dev/null 2>&1; then
  tc_s12_sc_at_result="FAIL"
fi
if [[ "$tc_s12_sc_at_result" == "PASS" ]]; then
  _s12_tc_post_append "AT-VLA-S12-006" "PASS" ""
else
  _s12_tc_post_append "AT-VLA-S12-006" "FAIL" "StorageClass GET 확인 실패 (${STORAGE_CLASS_EFF:-이름 없음})"
  pass_all=false
fi
echo "$SEPLINE"
echo ""

# 4. INT-VLA-116 MariaDB Services 확인 (Headless + ClusterIP)
echo -e "📋 4. (INT-VLA-116) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 4] MariaDB(bitnami-mariadb_11.8.2-debian-12-r5) StatefulSet 배포 및 초기 접속 검증1 - service 생성 \n"
echo ""
echo " 4-1. Service 목록"
kubectl get svc -n "$NAMESPACE" -l "app=$RELEASE_NAME" -o wide 2>/dev/null || kubectl get svc -n "$NAMESPACE" | grep -E "bqa-s12|NAME"
echo ""
if [[ -n "$SVC_HEADLESS_EFF" ]]; then
  echo " 4-2. Headless Service 상세 ($SVC_HEADLESS_EFF)"
  kubectl get svc -n "$NAMESPACE" "$SVC_HEADLESS_EFF" -o wide
  kubectl get endpoints -n "$NAMESPACE" "$SVC_HEADLESS_EFF" -o wide
fi
echo ""
if [[ -n "$SVC_PRIMARY_EFF" ]]; then
  echo " 4-3. ClusterIP Service 상세 ($SVC_PRIMARY_EFF)"
  kubectl get svc -n "$NAMESPACE" "$SVC_PRIMARY_EFF" -o wide
  kubectl get endpoints -n "$NAMESPACE" "$SVC_PRIMARY_EFF" -o wide
fi
tc_s12_svc_hl="PASS"
if [[ -z "$SVC_HEADLESS_EFF" ]] || ! kubectl get svc -n "$NAMESPACE" "$SVC_HEADLESS_EFF" -o name >/dev/null 2>&1; then
  tc_s12_svc_hl="FAIL"
fi
if [[ "$tc_s12_svc_hl" == "PASS" ]]; then
  _s12_tc_post_append "AT-VLA-S12-007" "PASS" ""
  _s12_tc_post_append "AT-VLA-S12-008" "PASS" ""
else
  _s12_tc_post_append "AT-VLA-S12-007" "FAIL" "Headless Service 확인 실패 (${SVC_HEADLESS_EFF:-이름 없음})"
  _s12_tc_post_append "AT-VLA-S12-008" "FAIL" "Headless Service GET 확인 실패 (${SVC_HEADLESS_EFF:-이름 없음})"
  pass_all=false
fi
tc_s12_svc_pri="PASS"
if [[ -z "$SVC_PRIMARY_EFF" ]] || ! kubectl get svc -n "$NAMESPACE" "$SVC_PRIMARY_EFF" -o name >/dev/null 2>&1; then
  tc_s12_svc_pri="FAIL"
fi
if [[ "$tc_s12_svc_pri" == "PASS" ]]; then
  _s12_tc_post_append "AT-VLA-S12-009" "PASS" ""
  _s12_tc_post_append "AT-VLA-S12-010" "PASS" ""
else
  _s12_tc_post_append "AT-VLA-S12-009" "FAIL" "ClusterIP Service 확인 실패 (${SVC_PRIMARY_EFF:-이름 없음})"
  _s12_tc_post_append "AT-VLA-S12-010" "FAIL" "ClusterIP Service GET 확인 실패 (${SVC_PRIMARY_EFF:-이름 없음})"
  pass_all=false
fi
echo "$SEPLINE"
echo ""

# 5. INT-VLA-117 StatefulSet / Pod / PVC / PV 확인
echo -e "📋 5. (INT-VLA-117) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 5] MariaDB((bitnami-mariadb_11.8.2-debian-12-r5) StatefulSet 배포 및 초기 접속 검증2 - statefulset 생성 검증 \n"
echo ""
echo " 5-1. statefulset, pod 확인"
kubectl get sts,po -n "$NAMESPACE" -l "$LABEL_SELECTOR" -o wide
echo ""

echo " 5-2. persistentvolumeclaim 확인"
kubectl get pvc -n "$NAMESPACE" | grep -E "bqa-s12|NAME" || true
echo ""

echo " 5-3. persistentvolume 확인"
kubectl get pv | grep -E "$NAMESPACE|NAME" || true
echo ""

echo " 5-4. StatefulSet 이미지 확인"
if [[ -n "$RELEASE_NAME" ]]; then
  CURRENT_IMAGE="$(kubectl get sts -n "$NAMESPACE" "$RELEASE_NAME" -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)"
  echo "   >> current image: $CURRENT_IMAGE"
fi
echo ""
tc_s12_sts_at_result="PASS"
if [[ -z "$RELEASE_NAME" ]] || ! kubectl get sts -n "$NAMESPACE" "$RELEASE_NAME" -o name >/dev/null 2>&1; then
  tc_s12_sts_at_result="FAIL"
fi
if [[ "$tc_s12_sts_at_result" == "PASS" ]]; then
  _s12_tc_post_append "AT-VLA-S12-011" "PASS" ""
  _s12_tc_post_append "AT-VLA-S12-012" "PASS" ""
  _s12_tc_post_append "AT-VLA-S12-013" "PASS" ""
  _s12_tc_post_append "AT-VLA-S12-014" "PASS" ""
else
  _s12_tc_post_append "AT-VLA-S12-011" "FAIL" "StatefulSet 확인 실패 (${RELEASE_NAME:-이름 없음})"
  _s12_tc_post_append "AT-VLA-S12-012" "FAIL" "StatefulSet GET 확인 실패 (${RELEASE_NAME:-이름 없음})"
  _s12_tc_post_append "AT-VLA-S12-013" "FAIL" "StatefulSet 확인 실패 (${RELEASE_NAME:-이름 없음})"
  _s12_tc_post_append "AT-VLA-S12-014" "FAIL" "StatefulSet GET 확인 실패 (${RELEASE_NAME:-이름 없음})"
  pass_all=false
fi
echo "$SEPLINE"
echo ""

# 6. INT-VLA-118 데이터 지속성(PVC Persistency) 검증
echo -e "📋 6. (INT-VLA-118) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증 \n"
tc_s12_015_result="PASS"
POD_NAME="$(kubectl get pods -n "$NAMESPACE" -l "$LABEL_SELECTOR" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"

if [[ -z "$POD_NAME" || -z "$SECRET_NAME_EFF" ]]; then
  echo "  ❌ 대상 Pod 또는 Secret을 찾을 수 없습니다 (label=$LABEL_SELECTOR, secret=${SECRET_NAME_EFF:-미확보})."
  echo -e "(INT-VLA-118) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증 실패\n"
  pass_all=false
  tc_s12_015_result="FAIL"
else
  echo "  → POD_NAME: $POD_NAME"
  echo "  → SECRET  : $SECRET_NAME_EFF"
  echo ""

  DB_ROOT_PASS="$(kubectl get secret -n "$NAMESPACE" "$SECRET_NAME_EFF" -o jsonpath='{.data.MARIADB_ROOT_PASSWORD}' 2>/dev/null | base64 -d || true)"
  DB_ROOT_PASS="$(printf '%s' "$DB_ROOT_PASS" | tr -d '\r\n')"
  DB_NAME="$(kubectl get secret -n "$NAMESPACE" "$SECRET_NAME_EFF" -o jsonpath='{.data.MARIADB_DATABASE}' 2>/dev/null | base64 -d || true)"
  DB_NAME="${DB_NAME:-bqa_test_db}"
  DB_NAME="$(printf '%s' "$DB_NAME" | tr -d '\r\n')"

  echo "  ⏰ 삭제 전 Pod — 컨테이너 exec 준비 대기..."
  if ! _s12_post_wait_pod_exec_ready "$NAMESPACE" "$POD_NAME" 30; then
    echo "  ❌ 삭제 전 컨테이너 exec 준비 타임아웃"
    echo -e "(INT-VLA-118) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증 실패\n"
    pass_all=false
    tc_s12_015_result="FAIL"
  fi
  echo ""

  echo " 6-0. Pod 삭제 전 DB 쿼리"
  echo "  → 검증 대상: testdb.t1 "
  echo ""
  if s12_post_run_scen12_db_checks "$NAMESPACE" "$POD_NAME" "$DB_ROOT_PASS"; then
    :
  else
    echo -e "\n  ❌ 삭제 전 MariaDB 쿼리 묶음 실패\n"
    echo -e "(INT-VLA-118) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증 실패\n"
    pass_all=false
    tc_s12_015_result="FAIL"
  fi
  echo ""

  S12_T1_SNAP_BEFORE="${TMPDIR:-/tmp}/s12_t1_before_$$.txt"
  if s12_post_dump_testdb_t1_for_compare "$NAMESPACE" "$POD_NAME" "$DB_ROOT_PASS" "$S12_T1_SNAP_BEFORE"; then
    echo "  → 재기동 전 비교용 스냅샷(SELECT id,v ORDER BY id, -N -B): $S12_T1_SNAP_BEFORE"
  else
    echo -e "\n  ❌ 재기동 전 t1 스냅샷 덤프 실패\n"
    echo -e "(INT-VLA-118) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증 실패\n"
    pass_all=false
    tc_s12_015_result="FAIL"
  fi
  echo -e "\n\n"

  echo " 6-1. Pod 강제 재기동 (delete pod → StatefulSet 재스케줄)"
  OLD_UID="$(kubectl get pod -n "$NAMESPACE" "$POD_NAME" -o jsonpath='{.metadata.uid}' 2>/dev/null || true)"
  echo "  → 이전 Pod UID: ${OLD_UID:-unknown}"
  kubectl delete pod -n "$NAMESPACE" "$POD_NAME" --wait=false || true
  echo ""

  echo "  ⏰ 이전 Pod 종료 대기 (UID 교체까지)..."
  _terminated=false
  for i in $(seq 1 120); do
    cur_uid="$(kubectl get pod -n "$NAMESPACE" "$POD_NAME" -o jsonpath='{.metadata.uid}' 2>/dev/null || true)"
    if [[ -z "$cur_uid" || "$cur_uid" != "$OLD_UID" ]]; then
      _terminated=true
      break
    fi
    sleep 2
  done
  if [[ "$_terminated" != true ]]; then
    echo "  ⚠️ 이전 Pod 종료 타임아웃 (진행은 계속)"
  fi

  echo "  ⏰ StatefulSet rollout status 대기 (timeout=${TIMEOUT_ARG}s)..."
  if [[ -n "$RELEASE_NAME" ]] && kubectl rollout status statefulset/"$RELEASE_NAME" -n "$NAMESPACE" --timeout="${TIMEOUT_ARG}s"; then
    echo "  ✅ StatefulSet rollout 완료"
    echo -e " ✅(INT-VLA-118) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증 완료\n"
  else
    echo "  ⚠️ rollout status 실패, condition=Ready 폴백 대기"
    kubectl wait --for=condition=Ready pod -n "$NAMESPACE" "$POD_NAME" --timeout="${TIMEOUT_ARG}s" 2>/dev/null || {
      echo "  ⚠️ Pod Ready 타임아웃"
      echo -e "(INT-VLA-118) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증 실패\n"
      pass_all=false
      tc_s12_015_result="FAIL"
    }
  fi
  echo -e "\n\n"

  POD_NAME_NEW="$(kubectl get pods -n "$NAMESPACE" -l "$LABEL_SELECTOR" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  echo " 6-2. 재기동 후 DB 쿼리 및 PVC 데이터 일치"
  echo "  → 재기동 POD_NAME: ${POD_NAME_NEW:-없음}"
  echo ""

  if [[ -z "$POD_NAME_NEW" ]]; then
    echo -e "\n  ❌ 재기동 후 대상 Pod를 찾을 수 없음 (label=$LABEL_SELECTOR)\n"
    echo -e "(INT-VLA-118) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증 실패\n"
    pass_all=false
    tc_s12_015_result="FAIL"
  else
    echo "  ⏰ 재기동 Pod — 컨테이너 exec 준비 대기..."
    if ! _s12_post_wait_pod_exec_ready "$NAMESPACE" "$POD_NAME_NEW" 30; then
      echo -e "\n  ❌ 재기동 후 컨테이너 exec 준비 타임아웃\n"
      echo -e "(INT-VLA-118) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증 실패\n"
      pass_all=false
      tc_s12_015_result="FAIL"
    fi
    echo ""

    if s12_post_run_scen12_db_checks "$NAMESPACE" "$POD_NAME_NEW" "$DB_ROOT_PASS"; then
      :
    else
      echo -e "\n  ❌ 재기동 후 MariaDB 쿼리 묶음 실패\n"
      echo -e "(INT-VLA-118) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증 실패\n"
      pass_all=false
      tc_s12_015_result="FAIL"
    fi
    echo ""

    S12_T1_SNAP_AFTER="${TMPDIR:-/tmp}/s12_t1_after_$$.txt"
    if s12_post_dump_testdb_t1_for_compare "$NAMESPACE" "$POD_NAME_NEW" "$DB_ROOT_PASS" "$S12_T1_SNAP_AFTER"; then
      echo "  → 재기동 후 비교용 스냅샷: $S12_T1_SNAP_AFTER"
    else
      echo -e "\n  ❌ 재기동 후 t1 스냅샷 덤프 실패\n"
      echo -e "(INT-VLA-118) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증 실패\n"
      pass_all=false
      tc_s12_015_result="FAIL"
    fi
    echo ""
  fi

  if [[ "$pass_all" == true ]] && [[ -f "$S12_T1_SNAP_BEFORE" ]] && [[ -f "${S12_T1_SNAP_AFTER:-}" ]] && cmp -s "$S12_T1_SNAP_BEFORE" "$S12_T1_SNAP_AFTER"; then
    echo -e "\n  ✓ INT-VLA-118 Pass: 재기동 전·후 testdb.t1(id,v 정렬) 내용 동일\n"
    echo -e " ✅(INT-VLA-118) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증 완료\n"
  else
    if [[ "$pass_all" == true ]]; then
      echo -e "\n  ❌ INT-VLA-118 Fail: 재기동 전·후 t1 데이터 불일치 또는 스냅샷 비어 있음\n"
      echo -e "(INT-VLA-118) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증 실패\n"
      if [[ -f "$S12_T1_SNAP_BEFORE" && -f "$S12_T1_SNAP_AFTER" ]]; then
        echo "  --- diff (before vs after) ---"
        diff -u "$S12_T1_SNAP_BEFORE" "$S12_T1_SNAP_AFTER" || true
      fi
    fi
    pass_all=false
    tc_s12_015_result="FAIL"
  fi
  rm -f "$S12_T1_SNAP_BEFORE" "$S12_T1_SNAP_AFTER" 2>/dev/null || true
  echo "$SEPLINE"
  echo ""
fi
if [[ "$tc_s12_015_result" == "PASS" ]]; then
  _s12_tc_post_append "AT-VLA-S12-015" "PASS" ""
else
  _s12_tc_post_append "AT-VLA-S12-015" "FAIL" "데이터 지속성(PVC Persistency) 검증 실패"
fi

echo -e "📋 7. (INT-VLA-119) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 7] MariaDB 이미지 업그레이드(예: bitnami-mariadb_11.8.2-debian-12-r5 → bitnami-mariadb_11.8.3-debian-12-r0) "
echo -e "📋 8. (INT-VLA-120) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 8] MariaDB 이미지 원복 (예: bitnami-mariadb_11.8.3-debian-12-r0 → bitnami-mariadb_11.8.2-debian-12-r5 )\n"
echo -e " >>> DATABASE 데이터 유지 확인 \n"

# StatefulSet이 기동한 Running Pod → exec로 DB·테이블 확인 (수동 가이드와 동일: SHOW DATABASES / USE testdb / SHOW TABLES / SELECT)
echo "  ▪ StatefulSet Pod 찾기 (label=$LABEL_SELECTOR, Running)"
tc_s12_020_result="PASS"
tc_s12_023_result="PASS"
POD_DB=""
if [[ -n "$RELEASE_NAME" ]]; then
  POD_DB="$(kubectl get pods -n "$NAMESPACE" -l "$LABEL_SELECTOR" --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
fi
DB_ROOT_FOR_EXEC="bqa"
if [[ -n "$SECRET_NAME_EFF" ]]; then
  _rp="$(kubectl get secret -n "$NAMESPACE" "$SECRET_NAME_EFF" -o jsonpath='{.data.MARIADB_ROOT_PASSWORD}' 2>/dev/null | base64 -d 2>/dev/null || true)"
  [[ -n "$_rp" ]] && DB_ROOT_FOR_EXEC="$(printf '%s' "$_rp" | tr -d '\r\n')"
fi
DB_ROOT_FOR_EXEC="$(printf '%s' "$DB_ROOT_FOR_EXEC" | tr -d '\r\n')"

if [[ -z "$POD_DB" ]]; then
  echo -e "\n  ❌ Running Pod 없음 — DB 쿼리 생략 (StatefulSet=${RELEASE_NAME:-?})\n"
  pass_all=false
  tc_s12_020_result="FAIL"
  tc_s12_023_result="FAIL"
else
  echo "  → POD_NAME: $POD_DB"
  echo "  >> pod에서 DB 확인 (s12_post_run_scen12_db_checks)"
  if s12_post_run_scen12_db_checks "$NAMESPACE" "$POD_DB" "$DB_ROOT_FOR_EXEC"; then
    echo -e "\n  ✓ MariaDB 쿼리 완료 \n"
    echo -e " ✅(INT-VLA-119) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 7] MariaDB 이미지 업그레이드(예: bitnami-mariadb_11.8.2-debian-12-r5 → bitnami-mariadb_11.8.3-debian-12-r0) 검증 완료"
    echo -e " ✅(INT-VLA-120) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 8] MariaDB 이미지 원복 (예: bitnami-mariadb_11.8.3-debian-12-r0 → bitnami-mariadb_11.8.2-debian-12-r5 ) 검증 완료\n"
    pass_all=true
  else
    echo -e "\n  ❌ MariaDB 쿼리 실패 (exec 또는 SQL 오류)\n"
    echo -e "(INT-VLA-119) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 7] MariaDB 이미지 업그레이드(예: bitnami-mariadb_11.8.2-debian-12-r5 → bitnami-mariadb_11.8.3-debian-12-r0) 검증 실패"
    echo -e "(INT-VLA-120) [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 8] MariaDB 이미지 원복 (예: bitnami-mariadb_11.8.3-debian-12-r0 → bitnami-mariadb_11.8.2-debian-12-r5 ) 검증 실패\n"
    pass_all=false
    tc_s12_020_result="FAIL"
    tc_s12_023_result="FAIL"
  fi
fi
echo ""
if [[ "$tc_s12_020_result" == "PASS" ]]; then
  _s12_tc_post_append "AT-VLA-S12-020" "PASS" ""
else
  _s12_tc_post_append "AT-VLA-S12-020" "FAIL" "업그레이드 이후 DB 데이터 확인(SCRIPT) 실패"
fi
if [[ "$tc_s12_023_result" == "PASS" ]]; then
  _s12_tc_post_append "AT-VLA-S12-023" "PASS" ""
else
  _s12_tc_post_append "AT-VLA-S12-023" "FAIL" "롤백 이후 DB 데이터 확인(SCRIPT) 실패"
fi
echo "$SEPLINE"
echo ""

if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_write_final >/dev/null 2>&1; then
  tc_report_write_final && echo "📊 TC 리포트 CSV 갱신: ${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}"
fi

if [[ "$pass_all" == true ]]; then
  echo "✅ scen12. NFS CSI 기반 MariaDB 배포 사후 점검 Pass"
  exit 0
else
  echo "❌ scen12. NFS CSI 기반 MariaDB 배포 사후 점검 Fail"
  exit 1
fi
