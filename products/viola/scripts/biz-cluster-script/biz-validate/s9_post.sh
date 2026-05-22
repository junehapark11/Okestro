#!/bin/bash

# 로깅/환경 로드
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true

TIMESTAMP_INSTANCE="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
SCENARIO_NAME_DISPLAY="scen9. Helm 기반 MariaDB 배포 사후 점검 (post-script)"
LOG_DIR_EFFECTIVE="${LOG_POST_DIR:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/vl-post-scripts}"
LOG_FILE_PATH="$([[ "$LOG_DIR_EFFECTIVE" = /* ]] && echo "${LOG_DIR_EFFECTIVE}" || echo "$PROJECT_ROOT/${LOG_DIR_EFFECTIVE}")/scenario_9_post_${TIMESTAMP_INSTANCE}.log"
if command -v init_logging >/dev/null 2>&1; then
  init_logging "$LOG_FILE_PATH" "$SCENARIO_NAME_DISPLAY"
  trap 'end_logging' EXIT
fi

# kubectl 래퍼 (sudo/경로 이슈 대응)
KUBECTL_BIN="$(command -v kubectl 2>/dev/null || true)"
if [[ -z "$KUBECTL_BIN" ]]; then
  echo "❌ kubectl 명령을 찾을 수 없습니다. PATH를 확인하세요."
  echo "❌ scen9. Helm 기반 MariaDB 배포 사후 점검 Fail"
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
  echo "❌ scen9. Helm 기반 MariaDB 배포 사후 점검 Fail"; exit 1
fi

# 본 검증 전 실행 환경(망) 및 TC 리포트 (biz-common.sh)
# shellcheck source=/dev/null
source "$SCRIPT_DIR/biz-common.sh" 2>/dev/null || true
biz_common_post_init_tc_report 9
declare -F biz_common_set_run_stamp_from_tc_report_dir >/dev/null 2>&1 && biz_common_set_run_stamp_from_tc_report_dir

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 && viola_tc_report_ensure_writable_raw_tsv scenario_9_post

pass_all=true

# bqa-s9-YYMMDDHHMMSS → TC run 폴더 20YYMMDD_HHMMSS (create와 동일)
s9_tc_run_id_from_bqa_prefix() {
  local p="$1"
  [[ "$p" =~ ^bqa-s9-([0-9]{12})$ ]] || return 1
  local ts="${BASH_REMATCH[1]}"
  echo "20${ts:0:2}${ts:2:4}_${ts:6:6}"
}

# post TSV/CSV를 create run 폴더에 쓰도록 고정 (ids.env·VIOLA_S9 TSV가 이전 run이면 post_result가 비어 보임)
s9_pin_tc_report_run_dir() {
  local pfx="${1:-}"
  local run_id repo rd
  [[ -z "$pfx" ]] && return 1
  run_id="$(s9_tc_run_id_from_bqa_prefix "$pfx")" || return 1
  repo="$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)" || return 1
  rd="$repo/report/product-result/viola/scenario_9/$run_id"
  [[ -d "$rd" && -f "$rd/raw_steps_${run_id}.tsv" ]] || return 1
  export TC_REPORT_RUN_DIR="$rd"
  export TC_REPORT_RAW_TSV="$rd/raw_steps_${run_id}.tsv"
  export TC_REPORT_API_CSV="$rd/api_result_${run_id}.csv"
  export TC_REPORT_POST_CSV="$rd/post_result_${run_id}.csv"
  export TC_REPORT_FINAL_CSV="$rd/final_result_${run_id}.csv"
  export VIOLA_S9_REPORT_RAW_TSV="$TC_REPORT_RAW_TSV"
  export VIOLA_TC_REPORT_RAW_TSV="$TC_REPORT_RAW_TSV"
  return 0
}

# insert Job 이름 (ids.env가 이전 실행(다른 타임스탬프)이면 NotFound — 클러스터에 있는 Job만 사용)
s9_resolve_insert_job_name() {
  local ns="$1"
  local candidate _found

  for candidate in \
    "${RESOURCE_PREFIX_NAME:+$RESOURCE_PREFIX_NAME-mariadb-insert-job}" \
    "${JOB_NAME_EFF:-}" \
    "${JOB_NAME:-}"; do
    [[ -z "$candidate" || "$candidate" == "NAME" ]] && continue
    if kubectl get job -n "$ns" "$candidate" >/dev/null 2>&1; then
      echo "$candidate"
      return 0
    fi
  done

  _found=$(kubectl get jobs -n "$ns" --no-headers -o custom-columns=NAME:.metadata.name 2>/dev/null \
    | grep -E '^bqa-s9-[0-9]+-mariadb-insert-job$' | sort -r | head -n 1 || true)
  if [[ -n "$_found" ]]; then
    echo "$_found"
    return 0
  fi
  return 1
}

# scen9 MariaDB Pod 선택 (동일 ns에 여러 bqa-s9 인스턴스가 있을 때 ids 기준)
s9_resolve_mariadb_pod() {
  local ns="$1"
  local pod=""

  if [[ -n "${CATALOG_STATEFULSET_NAME:-}" ]]; then
    pod=$(kubectl get pods -n "$ns" \
      -l "app.kubernetes.io/instance=${CATALOG_STATEFULSET_NAME},app.kubernetes.io/name=mariadb" \
      --field-selector=status.phase=Running \
      -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  fi
  if [[ -z "$pod" && -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
    pod=$(kubectl get pods -n "$ns" -l app.kubernetes.io/name=mariadb --field-selector=status.phase=Running \
      -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
      | grep "${RESOURCE_PREFIX_NAME}" | head -n 1 || true)
  fi
  if [[ -z "$pod" ]]; then
    pod=$(kubectl get pods -n "$ns" -l app.kubernetes.io/name=mariadb --field-selector=status.phase=Running \
      -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  fi
  echo "$pod"
}

# Pod Ready(1/1) + mysqld 응답까지 대기 (재시작 직후 간헐 실패 방지)
s9_wait_mariadb_ready() {
  local ns="$1" pod="$2"
  local max_try="${3:-30}"
  local i ready

  echo "  ⏳ MariaDB Pod/DB 준비 대기 (최대 ${max_try}회, 5초 간격)..."
  for ((i = 1; i <= max_try; i++)); do
    ready=$(kubectl get pod -n "$ns" "$pod" -o jsonpath='{.status.containerStatuses[?(@.name=="mariadb")].ready}' 2>/dev/null || echo "false")
    if [[ "$ready" == "true" ]]; then
      if kubectl exec -n "$ns" "$pod" -c mariadb -- bash -lc \
        'MYSQL_BIN="$(command -v mariadb 2>/dev/null || command -v mysql 2>/dev/null || echo /opt/bitnami/mariadb/bin/mariadb)";
         _user="${MARIADB_USER:-bqa}";
         if [[ -r "${MARIADB_PASSWORD_FILE:-}" ]]; then _pw="$(cat "$MARIADB_PASSWORD_FILE")";
         elif [[ -r /opt/bitnami/mariadb/secrets/mariadb-password ]]; then _pw="$(cat /opt/bitnami/mariadb/secrets/mariadb-password)";
         else exit 1; fi;
         "$MYSQL_BIN" --ssl=0 -u"$_user" -p"$_pw" -e "SELECT 1" "${MARIADB_DATABASE:-bqa_test_db}" >/dev/null 2>&1' \
        2>/dev/null; then
        echo "  ✓ MariaDB 준비 완료 (try=$i)"
        return 0
      fi
    fi
    sleep 5
  done
  echo "  ⚠️ MariaDB가 제한 시간 내에 응답하지 않습니다 (Pod 재시작 중일 수 있음)."
  return 1
}

# Pod 로컬 소켓으로 mysql 실행 (Service DNS·bash HOSTNAME 변수 사용 안 함)
s9_mysql_exec_in_pod() {
  local ns="$1" pod="$2" mode="$3"
  kubectl exec -n "$ns" "$pod" -c mariadb -- env S9_MYSQL_MODE="$mode" bash -lc '
    MYSQL_BIN="$(command -v mariadb 2>/dev/null || command -v mysql 2>/dev/null || echo /opt/bitnami/mariadb/bin/mariadb)";
    _b="$(basename "$MYSQL_BIN")";
    [[ "$_b" == mariadb ]] && _ssl=--ssl=0 || _ssl=--ssl-mode=DISABLED;
    _user="${MARIADB_USER:-bqa}";
    _db="${MARIADB_DATABASE:-bqa_test_db}";
    if [[ -r "${MARIADB_PASSWORD_FILE:-}" ]]; then
      _pw="$(cat "$MARIADB_PASSWORD_FILE")";
    elif [[ -r /opt/bitnami/mariadb/secrets/mariadb-password ]]; then
      _pw="$(cat /opt/bitnami/mariadb/secrets/mariadb-password)";
    else
      echo "ERROR: mariadb password file not found" >&2; exit 1;
    fi
    if [[ "$S9_MYSQL_MODE" == "dump" ]]; then
      "$MYSQL_BIN" $_ssl -N -B -u"$_user" -p"$_pw" -e \
        "SELECT id, name, email, DATE_FORMAT(created_at, '\''%Y-%m-%d %H:%i:%s'\'') FROM customers ORDER BY id;" "$_db"
    else
      "$MYSQL_BIN" $_ssl -u"$_user" -p"$_pw" -e "USE $_db; SELECT * FROM customers ORDER BY id;"
    fi
  '
}

s9_validate_customers_data() {
  local raw="$1"
  local expected_rows=(
    "1|Alice|alice@example.com"
    "2|Bob|bob@example.com"
    "3|Carol|carol@example.com"
    "4|Cindy|cindy@example.com"
  )
  local -a got=()
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    [[ "$line" == ERROR:* ]] && continue
    [[ "$line" == *"Can't connect"* ]] && continue
    [[ "$line" == *"command terminated"* ]] && continue
    [[ "$line" =~ ^[0-9]+([[:space:]]|$) ]] || continue
    got+=("$line")
  done <<< "$(printf '%s\n' "$raw" | tr -d '\r')"

  if [[ "${#got[@]}" -ne 4 ]]; then
    echo "  ❌ customers 행 수 불일치 (기대 4, 실제 ${#got[@]})"
    return 1
  fi

  local i row id name email created_at
  for i in "${!expected_rows[@]}"; do
    IFS='|' read -r id name email <<< "${expected_rows[$i]}"
    IFS=$'\t' read -r _id _name _email _created_at <<< "${got[$i]}"
    if [[ "$_id" != "$id" || "$_name" != "$name" || "$_email" != "$email" ]]; then
      echo "  ❌ 행 $((i+1)) 불일치 (기대: $id $name $email / 실제: $_id $_name $_email)"
      return 1
    fi
    if [[ ! "$_created_at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}[[:space:]][0-9]{2}:[0-9]{2}:[0-9]{2}$ ]]; then
      echo "  ❌ 행 $((i+1)) created_at 형식 오류: $_created_at"
      return 1
    fi
  done
  return 0
}

TERM="${TERM:-xterm}" clear 2>/dev/null || true
echo -e "\n📥 시나리오 9 리소스 생성 완료 후, Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 확인 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

#1. BQA-T1507 mariadb helm chart 이미지 추가 및 확인 — AT-VLA-S09-001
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

#2. BQA-T1508 MariaDB 스토리지 준비 — AT-VLA-S09-004 (SCRIPT)
echo "📋 2. (INT-VLA-096) MariaDB 스토리지 준비 (StorageClass 선택 또는 PV/PVC) (SCRIPT)"
echo ""
echo " 2-1. csidrivers 확인"
kubectl get csidrivers
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 2-2. storageclass 확인"
kubectl get storageclass
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""
viola_tc_report_append_post "AT-VLA-S09-004" "PASS" "" "SCRIPT"

echo ""

#3. HELM 배포 확인 — AT-VLA-S09-011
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
kubectl get storageclass -n $NAMESPACE -o wide
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 3-4. secret 확인"
kubectl get secret -n $NAMESPACE 
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 3-5. helmrelease 확인"
kubectl get helmrelease -A | grep $NAMESPACE
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 3-6. persistentvolumeclaim 확인"
kubectl get pvc -n $NAMESPACE 
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 3-7. persistentvolume 확인"
kubectl get pv -n $NAMESPACE
echo ""
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

echo " 3-8. job 확인"
kubectl get job -n "$NAMESPACE" 2>/dev/null | grep -E 'bqa-s9|NAME' || kubectl get job -n "$NAMESPACE" 2>/dev/null || true
echo ""

JOB_NAME="$(s9_resolve_insert_job_name "$NAMESPACE" || true)"
if [[ -n "${JOB_NAME_EFF:-}" && -n "$JOB_NAME" && "$JOB_NAME_EFF" != "$JOB_NAME" ]]; then
  echo "  ℹ️  ids.env JOB_NAME($JOB_NAME_EFF)와 클러스터 Job($JOB_NAME) 불일치 — 클러스터 기준으로 로그 조회"
fi
if [[ -n "$JOB_NAME" ]]; then
  echo "  → JOB_NAME: $JOB_NAME"
  echo "  → Job 로그 확인"
  echo ""
  kubectl logs "job/$JOB_NAME" -n "$NAMESPACE" 2>/dev/null || echo "  ⚠️ Job 로그 조회 실패"
else
  echo "  ⚠️ hl-namespace에 bqa-s9 mariadb-insert Job을 찾지 못했습니다."
fi
echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""
viola_tc_report_append_post "AT-VLA-S09-011" "PASS" "" "SCRIPT"

echo ""

echo "📋 4. (INT-VLA-105) db data 확인 (SCRIPT)"
POD_NAME="$(s9_resolve_mariadb_pod "$NAMESPACE")"
SVC_NAME="$(kubectl get svc -n "$NAMESPACE" -l app.kubernetes.io/name=mariadb \
  -o jsonpath='{range .items[?(@.spec.clusterIP!="None")]}{.metadata.name}{"\n"}{end}' 2>/dev/null | head -n 1 || true)"
SECRET_NAME="${SECRET_NAME_EFF:-}"
if [[ -z "$SECRET_NAME" && -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
  SECRET_NAME="${RESOURCE_PREFIX_NAME}-mariadb-auth-fixed"
fi
if [[ -z "$SECRET_NAME" ]]; then
  SECRET_NAME="$(kubectl get secret -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
    | grep -E 'mariadb-auth|bqa-s9.*mariadb' | head -n 1 || true)"
fi

if [[ -n "$POD_NAME" ]]; then
  echo "  → POD_NAME: $POD_NAME"
  [[ -n "$SVC_NAME" ]] && echo "  → SVC_NAME: $SVC_NAME"
  [[ -n "$SECRET_NAME" ]] && echo "  → SECRET_NAME: $SECRET_NAME"
  [[ -n "${RESOURCE_PREFIX_NAME:-}" ]] && echo "  → RESOURCE_PREFIX: $RESOURCE_PREFIX_NAME"
  echo ""

  if s9_wait_mariadb_ready "$NAMESPACE" "$POD_NAME" 30; then
    echo "  → customers 데이터 확인 (Pod 로컬 MariaDB — Service DNS 미사용)"
    echo "  >> SELECT * FROM customers (표시)"
    s9_mysql_exec_in_pod "$NAMESPACE" "$POD_NAME" show 2>&1 || true
    echo ""

    DB_ROWS_OUT=""
    DB_ROWS_OUT=$(s9_mysql_exec_in_pod "$NAMESPACE" "$POD_NAME" dump 2>/dev/null) || true

    if s9_validate_customers_data "$DB_ROWS_OUT"; then
    echo ""
    echo "  ✅ (INT-VLA-105) db data 확인 — PASS"
    echo "     · customers 4건 (Alice, Bob, Carol, Cindy) 일치"
    echo ""
    viola_tc_report_append_post "AT-VLA-S09-019" "PASS" "" "SCRIPT"
    else
      echo ""
      echo "  ❌ (INT-VLA-105) db data 확인 — FAIL"
      if [[ -z "$DB_ROWS_OUT" ]]; then
        echo "  ⚠️  DB 조회 결과 없음"
      else
        echo "  >> 검증용 조회 결과 (-N -B):"
        printf '%s\n' "$DB_ROWS_OUT"
      fi
      pass_all=false
      viola_tc_report_append_post "AT-VLA-S09-019" "FAIL" "customers 데이터 불일치" "SCRIPT"
    fi
  else
    echo "  ❌ (INT-VLA-105) db data 확인 — FAIL (MariaDB 미준비)"
    pass_all=false
    viola_tc_report_append_post "AT-VLA-S09-019" "FAIL" "MariaDB Pod/DB 미준비" "SCRIPT"
  fi
else
  echo ""
  echo "  ❌ (INT-VLA-105) db data 확인 — FAIL (MariaDB Pod 미존재)"
  pass_all=false
  viola_tc_report_append_post "AT-VLA-S09-019" "FAIL" "Pod/Service/Secret 미존재" "SCRIPT"
fi

echo "+++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++"
echo ""

if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_write_final >/dev/null 2>&1; then
  tc_report_write_final && echo "📊 TC 리포트 CSV 갱신: ${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}"
fi

if [[ "$pass_all" == true ]]; then
  echo "✅ scen9. Helm 기반 MariaDB 배포 사후 점검 Pass"
  exit 0
fi
echo "❌ scen9. Helm 기반 MariaDB 배포 사후 점검 Fail"
exit 1