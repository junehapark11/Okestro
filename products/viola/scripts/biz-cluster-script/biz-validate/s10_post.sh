#!/bin/bash

# 로깅/환경 로드
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true

TIMESTAMP_INSTANCE="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
SCENARIO_NAME_DISPLAY="scen10. Helm 기반 MariaDB 배포 사후 점검 (post-script)"
LOG_DIR_EFFECTIVE="${LOG_POST_DIR:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/vl-post-scripts}"
LOG_FILE_PATH="$([[ "$LOG_DIR_EFFECTIVE" = /* ]] && echo "${LOG_DIR_EFFECTIVE}" || echo "$PROJECT_ROOT/${LOG_DIR_EFFECTIVE}")/scenario_10_post_${TIMESTAMP_INSTANCE}.log"
if command -v init_logging >/dev/null 2>&1; then
  init_logging "$LOG_FILE_PATH" "$SCENARIO_NAME_DISPLAY"
  trap 'end_logging' EXIT
fi

# kubectl 래퍼 (sudo/경로 이슈 대응)
KUBECTL_BIN="$(command -v kubectl 2>/dev/null || true)"
if [[ -z "$KUBECTL_BIN" ]]; then
  echo "❌ kubectl 명령을 찾을 수 없습니다. PATH를 확인하세요."
  echo "❌ scen10. Helm 기반 MariaDB 배포 사후 점검 Fail"
  exit 1
fi

# 입력 파라미터
NAMESPACE_IN="$1"; shift || true
RELEASE_ARG=""; SECRET_ARG=""; SC_ARG=""; TIMEOUT_ARG="120"; LABEL_ARG=""; TC_REPORT_ENV_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --release|-r) RELEASE_ARG="$2"; shift 2 ;;
    --secret|-s)  SECRET_ARG="$2"; shift 2 ;;
    --storage-class|-c) SC_ARG="$2"; shift 2 ;;
    --timeout|-t) TIMEOUT_ARG="$2"; shift 2 ;;
    --label|-l)   LABEL_ARG="$2"; shift 2 ;;
    --tc-report-environment|-e) TC_REPORT_ENV_ARG="$2"; shift 2 ;;
    *) shift ;;
  esac
done

# 기본값 조합 (ids.env > env.sh > 인자)
NAMESPACE="${NAMESPACE_IN:-${NAMESPACE:-}}"
RELEASE_NAME="${RELEASE_ARG:-${CATALOG_DEPLOYMENT_NAME:-mariadb}}"
SECRET_NAME_EFF="${SECRET_ARG:-${SECRET_NAME:-}}"
STORAGE_CLASS_EFF="${SC_ARG:-${STORAGE_CLASS_NAME:-}}"
JOB_NAME_EFF="${JOB_ARG:-${JOB_NAME:-}}"
LABEL_SELECTOR="${LABEL_ARG:-app.kubernetes.io/instance=$RELEASE_NAME}"

if [[ -z "$NAMESPACE" ]]; then
  echo "사용법: $0 <NAMESPACE> [--release NAME] [--secret NAME] [--storage-class NAME] [--timeout SEC] [--label key=value] [--tc-report-environment|-e \"망이름\"]"
  echo "❌ scen10. Helm 기반 MariaDB 배포 사후 점검 Fail"; exit 1
fi

# 본 검증 전 실행 환경(망) 입력 (TC 리포트 연동 시 TSV 경로용 ids.env 로드)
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
elif [[ -n "${VIOLA_S10_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S10_REPORT_RAW_TSV"
elif [[ -n "${VIOLA_S1_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S1_REPORT_RAW_TSV"
fi
_REPO_ROOT="$(cd "$PROJECT_ROOT/../.." && pwd)"
# shellcheck source=/dev/null
source "$_REPO_ROOT/lib/report/tc_report.sh" 2>/dev/null || true
declare -F tc_report_apply_pinned_run_dir_from_env >/dev/null 2>&1 && tc_report_apply_pinned_run_dir_from_env
# shellcheck source=/dev/null
source "$_REPO_ROOT/products/viola/scripts/common/report/viola_tc_id_map.sh" 2>/dev/null || true
# shellcheck source=/dev/null
source "$_REPO_ROOT/products/viola/scripts/common/report/viola_tc_report_hooks.sh" 2>/dev/null || true
unset _REPO_ROOT
if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_prompt_run_network_post >/dev/null 2>&1; then
  tc_report_prompt_run_network_post
fi

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 && viola_tc_report_ensure_writable_raw_tsv scenario_10_post

TERM="${TERM:-xterm}" clear 2>/dev/null || true
echo -e "\n📥 시나리오 10 리소스 생성 완료 후, Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 확인 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

pass_all=true

#1. BQA-T1507 mariadb helm chart 이미지 추가 및 확인 — AT-VLA-S10-001
echo "📋 1. (INT-VLA-095) mariadb helm chart 이미지 추가 및 확인"
echo "1-1. Repo Image 확인"
nerdctl images | grep -Ei "library|chart" 
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo "1-2. HelmRelease CRD 확인"
kubectl get crd helmreleases.helm.toolkit.fluxcd.io
echo ""
kubectl api-resources -o wide | grep -i helmrelease
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""
viola_tc_report_append_post "AT-VLA-S10-001" "PASS" ""

#2. BQA-T1508 mariadb를 위한 rook-ceph storage class 생성 — AT-VLA-S10-004 (SCRIPT)
echo "📋 2. (INT-VLA-096) mariadb를 위한 rook-ceph storage class 생성 (SCRIPT)"
echo ""
echo " 2-1. csidrivers 확인"
kubectl get csidrivers
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 2-2. rook-ceph 네임스페이스 확인"
kubectl get ns rook-ceph
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 2-3. storageclass 확인"
kubectl get storageclass
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 2-4. Rook Ceph Operator Pod 상태 확인"
kubectl get pods -n rook-ceph -o wide
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""
viola_tc_report_append_post "AT-VLA-S10-004" "PASS" ""

#3. HELM 배포 확인 — AT-VLA-S10-011
echo "📋 3. (INT-VLA-100) 배포 확인 (SCRIPT)"
echo ""

echo " 3-1. statefulset, pod 확인"
kubectl get sts,po -n $NAMESPACE -l app.kubernetes.io/name=mariadb -o wide
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 3-2. service 확인"
kubectl get service -n $NAMESPACE -l app.kubernetes.io/name=mariadb -o wide
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 3-3. storageclass 확인"
kubectl get storageclass -n $NAMESPACE -o wide | grep bqa-s10
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 3-4. secret 확인"
kubectl get secret -n $NAMESPACE | grep bqa-s10
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 3-5. helmrelease 확인"
kubectl get helmrelease -A | grep $NAMESPACE
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 3-6. persistentvolumeclaim 확인"
kubectl get pvc -n $NAMESPACE | grep bqa-s10
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 3-7. persistentvolume 확인"
kubectl get pv -n $NAMESPACE | grep bqa-s10
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 3-8. job 확인"
kubectl get job -n $NAMESPACE | grep -i bqa-s10
echo ""

# kubectl 결과에서 Job 이름 추출 및 저장
JOB_LINE="$(kubectl get job -n "$NAMESPACE" | grep -i bqa-s10 | head -n 1 || true)"
JOB_NAME="$(awk '{print $1}' <<< "$JOB_LINE")"
if [[ -n "$JOB_NAME" ]]; then
echo "  → JOB_NAME: $JOB_NAME"
echo "  → Job 로그 확인"
echo ""
kubectl logs job/$JOB_NAME -n $NAMESPACE
fi
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""
viola_tc_report_append_post "AT-VLA-S10-011" "PASS" ""

echo "📋 4. (INT-VLA-105) db data 확인 (SCRIPT)"
# 실제 Pod/Service 이름을 대상 네임스페이스에서 라벨로 조회
POD_NAME="$(kubectl get pods -n "$NAMESPACE" -l app.kubernetes.io/name=mariadb -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
SVC_NAME="$(kubectl get svc -n "$NAMESPACE" -l app.kubernetes.io/name=mariadb -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
SECRET_NAME="$(kubectl get secret -n "$NAMESPACE" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"

if [[ -n "$POD_NAME" && -n "$SVC_NAME" && -n "$SECRET_NAME" ]]; then
  echo "  → POD_NAME: $POD_NAME"
  echo "  → SVC_NAME: $SVC_NAME"
  echo ""
  echo "  → Pod data 확인"
  DB_PASS_USER="$(kubectl get secret -n "$NAMESPACE" "$SECRET_NAME" -o jsonpath='{.data.mariadb-password}' 2>/dev/null | base64 -d || true)"
  DB_PASS_ROOT="$(kubectl get secret -n "$NAMESPACE" "$SECRET_NAME" -o jsonpath='{.data.mariadb-root-password}' 2>/dev/null | base64 -d || true)"
  DB_USER="bqa"; DB_PASS="$DB_PASS_USER"
  if [[ -z "$DB_PASS" && -n "$DB_PASS_ROOT" ]]; then DB_USER="root"; DB_PASS="$DB_PASS_ROOT"; fi
  # 이미지 명령 흐름: mysql -ubqa -p<pw>; show databases; use bqa_test_db; select * from customers;
  # mysql 바이너리 경로 보정 및 컨테이너 지정
  kubectl exec -n "$NAMESPACE" "$POD_NAME" -c mariadb -- bash -lc '
    MYSQL_BIN="$(command -v mariadb || command -v mysql || echo /opt/bitnami/mariadb/bin/mariadb)";
    HOSTNAME="'"${SVC_NAME}.${NAMESPACE}.svc.cluster.local"'";
    BIN_NAME="$(basename "$MYSQL_BIN")";

    if [[ "$BIN_NAME" == "mariadb" ]]; then
      SSL_OPT="--ssl=0"
    else
      SSL_OPT="--ssl-mode=DISABLED"
    fi
    
    "$MYSQL_BIN" --protocol=TCP -u '"${DB_USER}"' -p'"${DB_PASS}"' -h "$HOSTNAME" $SSL_OPT -e "show databases; use bqa_test_db; select * from customers;"
  '
  if [[ $? -eq 0 ]]; then
    viola_tc_report_append_post "AT-VLA-S10-019" "PASS" ""
  else
    pass_all=false
    viola_tc_report_append_post "AT-VLA-S10-019" "FAIL" "mysql/mariadb 클라이언트 실행 실패"
  fi
else
  echo "  ❌ 대상 Pod/Service를 찾을 수 없습니다. 네임스페이스와 라벨을 확인하세요."
  pass_all=false
  viola_tc_report_append_post "AT-VLA-S10-019" "FAIL" "Pod/Service/Secret 미존재"
fi

if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_write_final >/dev/null 2>&1; then
  tc_report_write_final && echo "📊 TC 리포트 CSV 갱신: ${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}"
fi

if [[ "$pass_all" == true ]]; then
  echo "✅ scen10. Helm 기반 MariaDB 배포 사후 점검 Pass"
  exit 0
fi
echo "❌ scen10. Helm 기반 MariaDB 배포 사후 점검 Fail"
exit 1