#!/bin/bash

# 로깅/환경 로드
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/env.sh" 2>/dev/null || true

SCENARIO_NAME_DISPLAY="scen9. Helm 기반 MariaDB 배포 사후 점검 (post-script)"

# kubectl 필요
if ! command -v kubectl >/dev/null 2>&1; then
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
SECRET_NAME_EFF="${SECRET_ARG:-${SECRET_NAME:-}}"
STORAGE_CLASS_EFF="${SC_ARG:-${STORAGE_CLASS_NAME:-}}"
JOB_NAME_EFF="${JOB_ARG:-${JOB_NAME:-}}"
S9P_MARIADB_LABEL="app.kubernetes.io/name=mariadb"

# 배포 대상 MariaDB 이미지 (create 시나리오·카탈로그 템플릿과 동일 기본값)
S9_IMAGE_REGISTRY="${S9_IMAGE_REGISTRY:-${IMAGE_REPO:-${IMAGE_A%%/*}}}"
S9_IMAGE_REPOSITORY="${S9_IMAGE_REPOSITORY:-library/mariadb}"
S9_IMAGE_TAG_BASE="${S9_IMAGE_TAG_BASE:-11.8.2-debian-12-r5}"
S9_IMAGE_TAG_UPGRADE="${S9_IMAGE_TAG_UPGRADE:-11.8.3-debian-12-r0}"

if [[ -z "$NAMESPACE" ]]; then
  echo "사용법: $0 <NAMESPACE> [--release NAME] [--secret NAME] [--storage-class NAME] [--timeout SEC] [--label key=value] [--tc-report-environment|-e \"망이름\"]"
  echo "❌ scen9. Helm 기반 MariaDB 배포 사후 점검 Fail"; exit 1
fi

# 본 검증 전 실행 환경(망) 및 TC 리포트 (biz-common.sh)
# shellcheck source=/dev/null
source "$SCRIPT_DIR/biz-common.sh" 2>/dev/null || true
biz_common_post_init_tc_report 9
declare -F biz_common_set_run_stamp_from_tc_report_dir >/dev/null 2>&1 && biz_common_set_run_stamp_from_tc_report_dir
declare -F biz_common_ensure_ui >/dev/null 2>&1 && biz_common_ensure_ui

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh" 2>/dev/null || true
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/scenario_common.sh" 2>/dev/null || true
export VL_LOG_AUTO_STEP_PASS=0

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 && viola_tc_report_ensure_writable_raw_tsv scenario_9_post

step_count=0
success_count=0
failure_count=0
skip_count=0
failed_steps=()
failed_http_codes=()
failed_messages=()
SCENARIO_STARTED_AT="$(date '+%Y-%m-%d %H:%M:%S')"
declare -F start_scenario_timer >/dev/null 2>&1 && start_scenario_timer "$SCENARIO_NAME_DISPLAY"

# insert Job 이름 (ids.env가 이전 실행이면 NotFound — 클러스터 Job 사용)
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
  echo "  ⚠️ MariaDB가 제한 시간 내에 응답하지 않습니다."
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
  local -a got=() names=()
  local created_ok=1
  local line _id _name _email _created_at id name email i

  S9_CUST_ACTUAL_ROWS=0
  S9_CUST_ROWS_TEXT="-"
  S9_CUST_CREATED_AT="-"

  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    [[ "$line" == ERROR:* ]] && continue
    [[ "$line" == *"Can't connect"* ]] && continue
    [[ "$line" == *"command terminated"* ]] && continue
    [[ "$line" =~ ^[0-9]+([[:space:]]|$) ]] || continue
    got+=("$line")
  done <<< "$(printf '%s\n' "$raw" | tr -d '\r')"

  S9_CUST_ACTUAL_ROWS=${#got[@]}
  if [[ "${#got[@]}" -eq 0 ]]; then
    return 1
  fi

  for line in "${got[@]}"; do
    IFS=$'\t' read -r _id _name _email _created_at <<< "$line"
    names+=("$_name")
    if [[ ! "$_created_at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}[[:space:]][0-9]{2}:[0-9]{2}:[0-9]{2}$ ]]; then
      created_ok=0
    fi
  done
  S9_CUST_ROWS_TEXT="$(IFS=', '; echo "${names[*]}")"
  if [[ "$created_ok" -eq 1 ]]; then
    S9_CUST_CREATED_AT="형식 일치"
  else
    S9_CUST_CREATED_AT="형식 불일치"
  fi

  if [[ "${#got[@]}" -ne 4 ]]; then
    return 1
  fi
  for i in "${!expected_rows[@]}"; do
    IFS='|' read -r id name email <<< "${expected_rows[$i]}"
    IFS=$'\t' read -r _id _name _email _created_at <<< "${got[$i]}"
    if [[ "$_id" != "$id" || "$_name" != "$name" || "$_email" != "$email" ]]; then
      return 1
    fi
  done
  [[ "$created_ok" -eq 1 ]]
}

# -----------------------------------------------------------------------------
# 출력 헬퍼
# -----------------------------------------------------------------------------
_s9p_phase_header() {
  ui_divider thin
  echo "📦 $1"
  ui_divider thin
}

_s9p_step_open() {
  echo ""
  echo "$1"
  echo ""
}

_s9p_pass() {
  echo ""
  printf '  ✅ PASS | %s | %s\n' "$1" "$2"
  echo ""
}

_s9p_fail() {
  echo ""
  echo "  📄 실패 결과"
  biz_common_post_kv "message" "${3:-}"
  echo ""
  printf '  ❌ FAIL | %s | %s\n' "$1" "$2"
  echo ""
}

# 화면 PASS/FAIL + 공통 TC 카운터/리포트
_s9p_finish() {
  local at="$1" int_id="$2" title="$3" ok="$4" fail_msg="${5:-}"
  biz_common_post_record_tc "$at" "$ok" "$fail_msg" "[${at}] ${title}"
  if [[ "$ok" == "1" ]]; then
    _s9p_pass "$int_id" "$title"
  else
    _s9p_fail "$int_id" "$title" "$fail_msg"
  fi
}

# INT-VLA-100 배포 확인 결과 표시만 변환. s9p_*_res · s9p_tc3_ok 판정은 그대로 둔다.
_s9p_tc3_result_label() {
  local kind="$1" v="${2:-}"
  case "$kind" in
    Job)
      case "$v" in
        완료) printf '%s' "정상" ;;
        *) printf '%s' "$v" ;;
      esac
      ;;
    *)
      case "$v" in
        정상|존재|Running|Ready|Bound) printf '%s' "정상" ;;
        미존재|비정상) printf '%s' "$v" ;;
        *) printf '비정상 (%s)' "$v" ;;
      esac
      ;;
  esac
}

_s9p_exit() {
  local duration=0 rc=0
  declare -F end_scenario_timer >/dev/null 2>&1 && duration=$(end_scenario_timer "$SCENARIO_NAME_DISPLAY")
  echo ""
  declare -F print_scenario_result >/dev/null 2>&1 \
    && print_scenario_result "$SCENARIO_NAME_DISPLAY" "$duration" \
      "$step_count" "$success_count" "$failure_count" "$skip_count"
  if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] \
    && declare -F tc_report_write_final >/dev/null 2>&1; then
    tc_report_write_final && echo "📊 TC 리포트 CSV 갱신: ${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}"
  fi
  [[ "${failure_count:-0}" -gt 0 ]] && rc=1
  exit "$rc"
}

_s9p_indent_block() {
  local text="$1" empty="${2:--}"
  if [[ -z "$text" ]]; then
    printf '     %s\n' "$empty"
    return 0
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    printf '     %s\n' "${line%$'\r'}"
  done <<< "$text"
}

_s9p_mysql_query_failed() {
  local rc="$1" out="$2"
  [[ "$rc" -ne 0 ]] && return 0
  printf '%s\n' "$out" | grep -qiE '^ERROR:|ERROR [[:digit:]]+|Can'\''t connect|command terminated|Unknown table|doesn'\''t exist'
}

_s9p_k8s_exists() {
  kubectl get "$@" -o name >/dev/null 2>&1
}

_s9p_doc_tsv() {
  echo "  📄 $1"
  _s9p_print_tsv_table "$2" "$3"
}

# 헤더 컬럼(2칸 이상 공백 구분)마다 ----- 구분선
_s9p_dashes_from_header() {
  local header="$1"
  local result="" rest="$header" field gap pad i
  while [[ "$rest" =~ ^([^[:space:]]+([[:space:]][^[:space:]]+)*)([[:space:]]{2,})(.*)$ ]]; do
    field="${BASH_REMATCH[1]}"
    gap="${BASH_REMATCH[3]}"
    rest="${BASH_REMATCH[4]}"
    result+="-----"
    pad=$(( ${#field} + ${#gap} - 5 ))
    (( pad < 1 )) && pad=1
    for ((i = 0; i < pad; i++)); do
      result+=" "
    done
  done
  result+="-----"
  printf '%s' "$result"
}

# kubectl 표: 헤더 컬럼마다 ----- 구분선
_s9p_print_table() {
  local text="${1:-}" header="" line first=1
  text="${text//$'\r'/}"
  if [[ -z "$text" ]]; then
    printf '     %s\n' "-"
    printf '     %s\n' "-----"
    return 0
  fi
  header=$(printf '%s\n' "$text" | sed -n '1p')
  printf '     %s\n' "$header"
  printf '     %s\n' "$(_s9p_dashes_from_header "$header")"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$first" -eq 1 ]]; then
      first=0
      continue
    fi
    [[ -z "$line" ]] && continue
    printf '     %s\n' "$line"
  done <<< "$text"
}

_s9p_doc_table() {
  local title="$1" out=""
  shift
  echo "  📄 $title"
  out=$("$@" 2>/dev/null) || out=""
  _s9p_print_table "$out"
}

# 탭 구분 헤더/행을 컬럼 폭에 맞춰 출력 (컬럼마다 ----- 구분선)
_s9p_print_tsv_table() {
  local header="$1" rows="$2"
  local -a w=()
  local line col i n=0 dash_tsv=""

  i=0
  while IFS= read -r col || [[ -n "$col" ]]; do
    w[i]=${#col}
    (( w[i] < 5 )) && w[i]=5
    i=$((i + 1))
  done < <(printf '%s' "$header" | tr '\t' '\n')
  n=$i

  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" ]] && continue
    i=0
    while IFS= read -r col || [[ -n "$col" ]]; do
      (( i < n )) && (( ${#col} > w[i] )) && w[i]=${#col}
      i=$((i + 1))
    done < <(printf '%s' "$line" | tr '\t' '\n')
  done <<< "$rows"

  _s9p_tsv_row() {
    local text="$1" idx=0 acc="" c
    while IFS= read -r c || [[ -n "$c" ]]; do
      if (( idx < n - 1 )); then
        acc+=$(printf '%-*s  ' "${w[idx]}" "$c")
      else
        acc+="$c"
      fi
      idx=$((idx + 1))
    done < <(printf '%s' "$text" | tr '\t' '\n')
    printf '     %s\n' "${acc%"${acc##*[![:space:]]}"}"
  }

  _s9p_tsv_row "$header"
  for ((i = 0; i < n; i++)); do
    [[ -n "$dash_tsv" ]] && dash_tsv+=$'\t'
    dash_tsv+="-----"
  done
  _s9p_tsv_row "$dash_tsv"
  if [[ -z "$rows" ]]; then
    printf '     %s\n' "-"
    return 0
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" ]] && continue
    _s9p_tsv_row "$line"
  done <<< "$rows"
}

# MariaDB 이미지만 "repository<TAB>tag<TAB>id" 로 수집
# 템플릿 구분자는 '|' — 이미지명·태그·ID에는 나타나지 않는다 (출력 시 탭으로 변환)
_s9p_mariadb_image_rows() {
  local out=""
  command -v nerdctl >/dev/null 2>&1 || return 0
  out=$(nerdctl images --format '{{.Repository}}|{{.Tag}}|{{.ID}}' 2>/dev/null \
    | tr -d '\r' | tr '|' '\t' | awk -F'\t' 'tolower($1) ~ /mariadb/ && NF >= 3' || true)
  if [[ -z "$out" ]]; then
    # --format 미지원 환경 폴백 (REPOSITORY TAG IMAGE ID 순서)
    out=$(nerdctl images 2>/dev/null | tr -d '\r' | tail -n +2 \
      | awk 'tolower($1) ~ /mariadb/ { printf "%s\t%s\t%s\n", $1, $2, $3 }' || true)
  fi
  printf '%s' "$out"
}

# 배포 대상 image:tag 존재 여부 (레지스트리를 알면 정확히 일치할 때만)
_s9p_has_target_image() {
  local rows="$1" tag="$2"
  local repo tg _id
  while IFS=$'\t' read -r repo tg _id; do
    [[ -z "$repo" || "$tg" != "$tag" ]] && continue
    if [[ -n "$S9_IMAGE_REGISTRY" ]]; then
      [[ "$repo" == "${S9_IMAGE_REGISTRY}/${S9_IMAGE_REPOSITORY}" ]] && return 0
    else
      [[ "$repo" == "$S9_IMAGE_REPOSITORY" || "$repo" == */"$S9_IMAGE_REPOSITORY" ]] && return 0
    fi
  done <<< "$rows"
  return 1
}

_s9p_image_ref() {
  local tag="$1"
  if [[ -n "$S9_IMAGE_REGISTRY" ]]; then
    printf '%s/%s:%s' "$S9_IMAGE_REGISTRY" "$S9_IMAGE_REPOSITORY" "$tag"
  else
    printf '%s:%s' "$S9_IMAGE_REPOSITORY" "$tag"
  fi
}

# CSIDriver: NAME / MODES / AGE 만 수집 (kubectl 기본 AGE 표기 유지)
_s9p_csidriver_rows() {
  kubectl get csidrivers --no-headers 2>/dev/null | tr -d '\r' \
    | awk 'NF >= 2 { printf "%s\t%s\t%s\n", $1, $(NF-1), $NF }' || true
}

# StorageClass: NAME / PROVISIONER / RECLAIMPOLICY / AGE
_s9p_storageclass_rows() {
  kubectl get storageclass --no-headers 2>/dev/null | tr -d '\r' \
    | awk '{
        if (NF < 4) next
        if ($2 == "(default)") {
          printf "%s (default)\t%s\t%s\t%s\n", $1, $3, $4, $NF
        } else {
          printf "%s\t%s\t%s\t%s\n", $1, $2, $3, $NF
        }
      }' || true
}

# ids prefix가 있으면 해당 run 대상만 (임의 리소스 선택 방지)
_s9p_ready_complete() {
  local r="${1:-}"
  local a b
  [[ "$r" == */* ]] || return 1
  a="${r%%/*}"
  b="${r##*/}"
  [[ "$a" =~ ^[0-9]+$ && "$b" =~ ^[0-9]+$ ]] || return 1
  (( a > 0 && a == b ))
}

_s9p_sts_rows() {
  kubectl get sts -n "$NAMESPACE" -l "$S9P_MARIADB_LABEL" -o wide --no-headers 2>/dev/null | tr -d '\r' \
    | awk -v pfx="${RESOURCE_PREFIX_NAME:-}" 'NF >= 5 {
        if (pfx != "" && index($1, pfx) == 0) next
        images=$5
        for (i = 6; i <= NF; i++) images = images " " $i
        printf "%s\t%s\t%s\t%s\t%s\n", $1, $2, $3, $4, images
      }' || true
}

_s9p_pod_rows() {
  kubectl get po -n "$NAMESPACE" -l "$S9P_MARIADB_LABEL" --no-headers 2>/dev/null | tr -d '\r' \
    | awk -v pfx="${RESOURCE_PREFIX_NAME:-}" 'NF >= 5 {
        if (pfx != "" && index($1, pfx) == 0) next
        restarts=$4
        for (i = 5; i < NF; i++) restarts = restarts " " $i
        printf "%s\t%s\t%s\t%s\t%s\n", $1, $2, $3, restarts, $NF
      }' || true
}

_s9p_svc_rows() {
  kubectl get svc -n "$NAMESPACE" -l "$S9P_MARIADB_LABEL" --no-headers 2>/dev/null | tr -d '\r' \
    | awk -v pfx="${RESOURCE_PREFIX_NAME:-}" 'NF >= 6 {
        if (pfx != "" && index($1, pfx) == 0) next
        printf "%s\t%s\t%s\t%s\t%s\n", $1, $2, $3, $5, $NF
      }' || true
}

_s9p_secret_rows() {
  local name="$1"
  [[ -n "$name" ]] || return 0
  kubectl get secret -n "$NAMESPACE" "$name" --no-headers 2>/dev/null | tr -d '\r' \
    | awk 'NF >= 4 { printf "%s\t%s\t%s\t%s\n", $1, $2, $3, $NF }' || true
}

_s9p_helmrelease_rows() {
  kubectl get helmrelease -n "$NAMESPACE" --no-headers 2>/dev/null | tr -d '\r' \
    | awk -v pfx="${RESOURCE_PREFIX_NAME:-}" 'NF >= 4 {
        if (pfx != "" && index($1, pfx) == 0) next
        status=$4
        for (i = 5; i <= NF; i++) status = status " " $i
        printf "%s\t%s\t%s\t%s\n", $1, $2, $3, status
      }' || true
}

_s9p_pvc_rows() {
  kubectl get pvc -n "$NAMESPACE" --no-headers 2>/dev/null | tr -d '\r' \
    | awk -v pfx="${RESOURCE_PREFIX_NAME:-}" -v pvc="${PVC_NAME:-}" 'NF >= 6 {
        if (pfx != "" && index($1, pfx) == 0 && $1 != pvc) next
        printf "%s\t%s\t%s\t%s\t%s\n", $1, $2, $3, $(NF-1), $NF
      }' || true
}

_s9p_pv_rows() {
  kubectl get pv --no-headers 2>/dev/null | tr -d '\r' \
    | awk -v pfx="${RESOURCE_PREFIX_NAME:-}" -v pvc="${PVC_NAME:-}" -v pv="${PV_NAME:-}" 'NF >= 8 {
        claim=$6
        sc=$7
        age=$NF
        if (pfx != "" && index($1, pfx) == 0 && index(claim, pfx) == 0 && $1 != pv && (pvc == "" || index(claim, pvc) == 0)) next
        if (pfx == "" && pv == "" && pvc == "" && index(tolower($1), "mariadb") == 0 && index(tolower(claim), "mariadb") == 0) next
        printf "%s\t%s\t%s\t%s\t%s\n", $1, $5, claim, sc, age
      }' || true
}

# kubectl get job: NAME [STATUS] COMPLETIONS [DURATION] AGE
# 1.31+ 는 STATUS(Complete/Failed/…)가 끼어 $2를 completions로 쓰면 미완료 오판
_s9p_job_rows() {
  local name="$1"
  [[ -n "$name" ]] || return 0
  kubectl get job -n "$NAMESPACE" "$name" --no-headers 2>/dev/null | tr -d '\r' \
    | awk 'NF >= 3 {
        name=$1
        age=$NF
        comp=""; dur=""
        for (i = 2; i < NF; i++) {
          if ($i ~ /^[0-9]+\/[0-9]+$/) { comp=$i; continue }
          if (comp != "" && dur == "") dur=$i
        }
        if (comp == "") { comp=$2; if (NF >= 4) dur=$3 }
        if (dur == "") dur="-"
        printf "%s\t%s\t%s\t%s\n", name, comp, dur, age
      }' || true
}

_s9p_resolve_secret_name() {
  local s="${SECRET_NAME_EFF:-}"
  if [[ -z "$s" && -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
    s="${RESOURCE_PREFIX_NAME}-mariadb-auth-fixed"
  fi
  if [[ -z "$s" ]]; then
    s="$(kubectl get secret -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
      | grep -E 'mariadb-auth|bqa-s9.*mariadb' | head -n 1 || true)"
  fi
  printf '%s' "$s"
}

# 헤더 유지 + 본문만 패턴 필터
_s9p_doc_table_filter() {
  local title="$1" all="$2" pattern="$3"
  local header="" body=""
  echo "  📄 $title"
  all="${all//$'\r'/}"
  header=$(printf '%s\n' "$all" | sed -n '1p')
  body=$(printf '%s\n' "$all" | tail -n +2 | grep -Ei "$pattern" || true)
  if [[ -n "$body" ]]; then
    _s9p_print_table "${header}"$'\n'"${body}"
  else
    _s9p_print_table "$header"
  fi
}

biz_common_clear_screen
echo -e "\n📥 시나리오 9 리소스 생성 완료 후, Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 확인 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

echo "  📄 검증 대상"
biz_common_post_kv "namespace" "$NAMESPACE"
biz_common_post_kv "prefix" "${RESOURCE_PREFIX_NAME:-}"
echo ""

#1. BQA-T1507 mariadb helm chart 이미지 추가 및 확인 — AT-VLA-S09-001
S9P_TC1_TITLE="mariadb helm chart 이미지 추가 및 확인"
S9P_TC1_FAIL_MSG="MariaDB Helm 배포 사전 구성 확인 실패"
s9p_tc1_ok=1

_s9p_phase_header "1. (INT-VLA-095) ${S9P_TC1_TITLE}"

# 1-1. 배포·업그레이드/Job 대상 MariaDB image:tag 존재 확인
_s9p_step_open "1-1. Repo Image 확인 (SCRIPT)"
s9p_img_rows="$(_s9p_mariadb_image_rows)"
_s9p_doc_tsv "MariaDB Image" "REPOSITORY"$'\t'"TAG"$'\t'"IMAGE ID" "$s9p_img_rows"
echo ""
echo "  📄 이미지 확인 결과"
for s9p_tag in "$S9_IMAGE_TAG_BASE" "$S9_IMAGE_TAG_UPGRADE"; do
  [[ "$s9p_tag" == "$S9_IMAGE_TAG_BASE" ]] && s9p_label="deployImage" || s9p_label="upgradeImage"
  if command -v nerdctl >/dev/null 2>&1 && _s9p_has_target_image "$s9p_img_rows" "$s9p_tag"; then
    biz_common_post_kv "$s9p_label" "$(_s9p_image_ref "$s9p_tag") (존재)"
  else
    biz_common_post_kv "$s9p_label" "$(_s9p_image_ref "$s9p_tag") (미존재)"
    s9p_tc1_ok=0
  fi
done

# 1-2. HelmRelease CRD 존재 확인 (API Resource는 증적만)
_s9p_step_open "1-2. HelmRelease CRD 확인 (SCRIPT)"
_s9p_doc_table "HelmRelease CRD" kubectl get crd helmreleases.helm.toolkit.fluxcd.io
if ! _s9p_k8s_exists crd helmreleases.helm.toolkit.fluxcd.io; then
  s9p_tc1_ok=0
fi
echo ""

s9p_api_out="$(kubectl api-resources --api-group=helm.toolkit.fluxcd.io 2>/dev/null || true)"
[[ -z "$(printf '%s\n' "$s9p_api_out" | tail -n +2 | sed '/^$/d')" ]] \
  && s9p_api_out="$(kubectl api-resources 2>/dev/null || true)"
_s9p_doc_table_filter "HelmRelease API Resource" "$s9p_api_out" "helmrelease"

# INT-VLA-095 최종 판정 (화면 결과와 TC 리포트 동일)
_s9p_finish "AT-VLA-S09-001" "INT-VLA-095" "$S9P_TC1_TITLE" "$s9p_tc1_ok" "$S9P_TC1_FAIL_MSG"

#2. BQA-T1508 MariaDB 스토리지 준비 — AT-VLA-S09-004 (SCRIPT)
S9P_TC2_TITLE="MariaDB 스토리지 준비 (StorageClass 선택 또는 PV/PVC)"
S9P_TC2_FAIL_MSG="MariaDB 스토리지 구성 확인 실패"
s9p_tc2_ok=1
s9p_sc_name="${SC_ARG:-${STORAGE_CLASS_EFF:-${STORAGE_CLASS_NAME:-}}}"

_s9p_phase_header "2. (INT-VLA-096) ${S9P_TC2_TITLE}"
_s9p_step_open "2-1. CSIDriver 확인 (SCRIPT)"
_s9p_doc_tsv "CSIDriver" "NAME"$'\t'"MODES"$'\t'"AGE" "$(_s9p_csidriver_rows)"
_s9p_step_open "2-2. StorageClass 확인 (SCRIPT)"
_s9p_doc_tsv "StorageClass" "NAME"$'\t'"PROVISIONER"$'\t'"RECLAIMPOLICY"$'\t'"AGE" "$(_s9p_storageclass_rows)"
echo ""
echo "  📄 스토리지 확인 결과"

if [[ "${S9_USE_STATIC_PVC:-}" == "1" && -n "${PV_NAME:-}" && -n "${PVC_NAME:-}" ]]; then
  biz_common_post_kv "mode" "PV/PVC"
  _s9p_k8s_exists pv "$PV_NAME" && biz_common_post_kv "PV" "$PV_NAME (존재)" \
    || { biz_common_post_kv "PV" "$PV_NAME (미존재)"; s9p_tc2_ok=0; }
  _s9p_k8s_exists pvc "$PVC_NAME" -n "$NAMESPACE" && biz_common_post_kv "PVC" "$PVC_NAME (존재)" \
    || { biz_common_post_kv "PVC" "$PVC_NAME (미존재)"; s9p_tc2_ok=0; }
elif [[ -n "$s9p_sc_name" ]]; then
  biz_common_post_kv "mode" "StorageClass"
  _s9p_k8s_exists storageclass "$s9p_sc_name" && biz_common_post_kv "storageClass" "$s9p_sc_name (존재)" \
    || { biz_common_post_kv "storageClass" "$s9p_sc_name (미존재)"; s9p_tc2_ok=0; }
else
  biz_common_post_kv "mode" "-"
  s9p_tc2_ok=0
fi

_s9p_finish "AT-VLA-S09-004" "INT-VLA-096" "$S9P_TC2_TITLE" "$s9p_tc2_ok" "$S9P_TC2_FAIL_MSG"

#3. HELM 배포 확인 — AT-VLA-S09-011
S9P_TC3_TITLE="배포 확인"
S9P_TC3_FAIL_MSG="MariaDB 배포 상태 확인 실패"
s9p_tc3_ok=1
s9p_sts_res="미존재"
s9p_pod_res="미존재"
s9p_svc_res="미존재"
s9p_sec_res="미존재"
s9p_hr_res="미존재"
s9p_pvc_res="미존재"
s9p_job_res="미존재"

s9p_sts_rows="$(_s9p_sts_rows)"
s9p_pod_rows="$(_s9p_pod_rows)"
s9p_svc_rows="$(_s9p_svc_rows)"
s9p_secret="$(_s9p_resolve_secret_name)"
s9p_sec_rows="$(_s9p_secret_rows "$s9p_secret")"
s9p_hr_rows="$(_s9p_helmrelease_rows)"
s9p_pvc_rows="$(_s9p_pvc_rows)"
s9p_pv_rows="$(_s9p_pv_rows)"
JOB_NAME="$(s9_resolve_insert_job_name "$NAMESPACE" || true)"
s9p_job_rows="$(_s9p_job_rows "$JOB_NAME")"

_s9p_phase_header "3. (INT-VLA-100) ${S9P_TC3_TITLE}"
_s9p_step_open "3-1. MariaDB 워크로드 확인 (SCRIPT)"
_s9p_doc_tsv "StatefulSet" "NAME"$'\t'"READY"$'\t'"AGE"$'\t'"CONTAINERS"$'\t'"IMAGES" "$s9p_sts_rows"
echo ""
_s9p_doc_tsv "Pod" "NAME"$'\t'"READY"$'\t'"STATUS"$'\t'"RESTARTS"$'\t'"AGE" "$s9p_pod_rows"

_s9p_step_open "3-2. MariaDB 배포 리소스 확인 (SCRIPT)"
_s9p_doc_tsv "Service" "NAME"$'\t'"TYPE"$'\t'"CLUSTER-IP"$'\t'"PORT(S)"$'\t'"AGE" "$s9p_svc_rows"
echo ""
_s9p_doc_tsv "Secret" "NAME"$'\t'"TYPE"$'\t'"DATA"$'\t'"AGE" "$s9p_sec_rows"
echo ""
_s9p_doc_tsv "HelmRelease" "NAME"$'\t'"AGE"$'\t'"READY"$'\t'"STATUS" "$s9p_hr_rows"

_s9p_step_open "3-3. 스토리지 연결 확인 (SCRIPT)"
_s9p_doc_tsv "PersistentVolumeClaim" "NAME"$'\t'"STATUS"$'\t'"VOLUME"$'\t'"STORAGECLASS"$'\t'"AGE" "$s9p_pvc_rows"
echo ""
_s9p_doc_tsv "PersistentVolume" "NAME"$'\t'"STATUS"$'\t'"CLAIM"$'\t'"STORAGECLASS"$'\t'"AGE" "$s9p_pv_rows"

_s9p_step_open "3-4. 초기화 Job 확인 (SCRIPT)"
_s9p_doc_tsv "Job" "NAME"$'\t'"COMPLETIONS"$'\t'"DURATION"$'\t'"AGE" "$s9p_job_rows"
if [[ -n "${JOB_NAME_EFF:-}" && -n "$JOB_NAME" && "$JOB_NAME_EFF" != "$JOB_NAME" ]]; then
  echo ""
  biz_common_post_kv "note" "ids.env JOB_NAME($JOB_NAME_EFF)와 클러스터 Job($JOB_NAME) 불일치 — 클러스터 기준으로 로그 조회"
fi
if [[ -n "$JOB_NAME" ]]; then
  echo ""
  biz_common_post_kv "job" "$JOB_NAME"
  echo ""
  echo "  📄 Job 로그"
  _s9p_indent_block "$(kubectl logs "job/$JOB_NAME" -n "$NAMESPACE" 2>/dev/null || true)" "Job 로그 조회 실패"
else
  echo ""
  biz_common_post_kv "message" "${NAMESPACE}에 bqa-s9 mariadb-insert Job을 찾지 못했습니다."
fi

# 판정 (PV는 증적만)
if [[ -n "$s9p_sts_rows" ]]; then
  s9p_sts_res="비정상"
  while IFS=$'\t' read -r _n _ready _age _c _img || [[ -n "${_n:-}" ]]; do
    [[ -z "${_n:-}" ]] && continue
    if _s9p_ready_complete "$_ready"; then
      s9p_sts_res="정상"
      break
    fi
  done <<< "$s9p_sts_rows"
fi
[[ "$s9p_sts_res" == "정상" ]] || s9p_tc3_ok=0

if [[ -n "$s9p_pod_rows" ]]; then
  s9p_pod_res="NotReady"
  s9p_pod_all_ok=1
  while IFS=$'\t' read -r _n _ready _st _r _a || [[ -n "${_n:-}" ]]; do
    [[ -z "${_n:-}" ]] && continue
    if [[ "$_st" == "Running" ]] && _s9p_ready_complete "$_ready"; then
      continue
    fi
    s9p_pod_all_ok=0
    if [[ "$_st" == "Running" ]]; then
      s9p_pod_res="NotReady"
    else
      s9p_pod_res="${_st:-NotReady}"
    fi
  done <<< "$s9p_pod_rows"
  if [[ "$s9p_pod_all_ok" -eq 1 ]]; then
    s9p_pod_res="Running"
  fi
fi
[[ "$s9p_pod_res" == "Running" ]] || s9p_tc3_ok=0

if [[ -n "$s9p_svc_rows" ]]; then
  s9p_svc_res="존재"
else
  s9p_tc3_ok=0
fi

if [[ -n "$s9p_sec_rows" ]]; then
  s9p_sec_res="존재"
else
  s9p_tc3_ok=0
fi

if [[ -n "$s9p_hr_rows" ]]; then
  s9p_hr_res="NotReady"
  while IFS=$'\t' read -r _n _a _ready _st || [[ -n "${_n:-}" ]]; do
    [[ -z "${_n:-}" ]] && continue
    if [[ "${_ready}" == [Tt][Rr][Uu][Ee] ]]; then
      s9p_hr_res="Ready"
      break
    fi
  done <<< "$s9p_hr_rows"
fi
[[ "$s9p_hr_res" == "Ready" ]] || s9p_tc3_ok=0

if [[ -n "$s9p_pvc_rows" ]]; then
  s9p_pvc_res=""
  s9p_pvc_all_ok=1
  while IFS=$'\t' read -r _n _st _v _sc _a || [[ -n "${_n:-}" ]]; do
    [[ -z "${_n:-}" ]] && continue
    if [[ "$_st" == "Bound" ]]; then
      continue
    fi
    s9p_pvc_all_ok=0
    s9p_pvc_res="${_st:-}"
  done <<< "$s9p_pvc_rows"
  if [[ "$s9p_pvc_all_ok" -eq 1 ]]; then
    s9p_pvc_res="Bound"
  elif [[ -z "$s9p_pvc_res" ]]; then
    s9p_pvc_res="Pending"
  fi
fi
[[ "$s9p_pvc_res" == "Bound" ]] || s9p_tc3_ok=0

if [[ -n "$s9p_job_rows" ]]; then
  s9p_job_res="미완료"
  while IFS=$'\t' read -r _n _comp _d _a || [[ -n "${_n:-}" ]]; do
    [[ -z "${_n:-}" ]] && continue
    if _s9p_ready_complete "$_comp"; then
      s9p_job_res="완료"
      break
    fi
  done <<< "$s9p_job_rows"
fi
[[ "$s9p_job_res" == "완료" ]] || s9p_tc3_ok=0

echo ""
echo "  📄 배포 확인 결과"
biz_common_post_kv "StatefulSet" "$(_s9p_tc3_result_label StatefulSet "$s9p_sts_res")"
biz_common_post_kv "Pod" "$(_s9p_tc3_result_label Pod "$s9p_pod_res")"
biz_common_post_kv "Service" "$(_s9p_tc3_result_label Service "$s9p_svc_res")"
biz_common_post_kv "Secret" "$(_s9p_tc3_result_label Secret "$s9p_sec_res")"
biz_common_post_kv "HelmRelease" "$(_s9p_tc3_result_label HelmRelease "$s9p_hr_res")"
biz_common_post_kv "PVC" "$(_s9p_tc3_result_label PVC "$s9p_pvc_res")"
biz_common_post_kv "Job" "$(_s9p_tc3_result_label Job "$s9p_job_res")"

_s9p_finish "AT-VLA-S09-011" "INT-VLA-100" "$S9P_TC3_TITLE" "$s9p_tc3_ok" "$S9P_TC3_FAIL_MSG"

#4. db data 확인 — AT-VLA-S09-019
_s9p_phase_header "4. (INT-VLA-105) db data 확인"
_s9p_step_open "4-1. customers 데이터 확인 (SCRIPT)"

POD_NAME="$(s9_resolve_mariadb_pod "$NAMESPACE")"
SVC_NAME="$(kubectl get svc -n "$NAMESPACE" -l "$S9P_MARIADB_LABEL" \
  -o jsonpath='{range .items[?(@.spec.clusterIP!="None")]}{.metadata.name}{"\n"}{end}' 2>/dev/null | head -n 1 || true)"
SECRET_NAME="$(_s9p_resolve_secret_name)"

echo "  📄 검증 대상"
biz_common_post_kv "pod" "${POD_NAME:-}"
biz_common_post_kv "service" "${SVC_NAME:-}"
biz_common_post_kv "secret" "${SECRET_NAME:-}"
biz_common_post_kv "prefix" "${RESOURCE_PREFIX_NAME:-}"
echo ""

if [[ -n "$POD_NAME" ]]; then
  if s9_wait_mariadb_ready "$NAMESPACE" "$POD_NAME" 30; then
    echo ""

    DB_ROWS_OUT=$(s9_mysql_exec_in_pod "$NAMESPACE" "$POD_NAME" dump 2>&1)
    s9p_dump_rc=$?
    if _s9p_mysql_query_failed "$s9p_dump_rc" "$DB_ROWS_OUT"; then
      _s9p_finish "AT-VLA-S09-019" "INT-VLA-105" "db data 확인" "0" "customers 데이터 조회 실패"
    else
      S9_CUST_ACTUAL_ROWS=0
      S9_CUST_ROWS_TEXT="-"
      S9_CUST_CREATED_AT="-"
      s9_validate_customers_data "$DB_ROWS_OUT"
      s9p_cust_ok=$?

      echo "  📄 customers"
      if [[ "${S9_CUST_ACTUAL_ROWS:-0}" -eq 0 ]]; then
        printf '     %s\n' "-"
      else
        cust_show=$(s9_mysql_exec_in_pod "$NAMESPACE" "$POD_NAME" show 2>&1)
        if _s9p_mysql_query_failed "$?" "$cust_show" || [[ -z "$cust_show" ]]; then
          printf '     %s\n' "-"
        else
          _s9p_indent_block "$cust_show"
        fi
      fi
      echo ""

      echo "  📄 검증 결과"
      biz_common_post_kv "expectedRows" "4"
      biz_common_post_kv "actualRows" "${S9_CUST_ACTUAL_ROWS:-0}"
      biz_common_post_kv "rows" "${S9_CUST_ROWS_TEXT:--}"
      biz_common_post_kv "createdAt" "${S9_CUST_CREATED_AT:--}"

      if [[ "$s9p_cust_ok" -eq 0 ]]; then
        _s9p_finish "AT-VLA-S09-019" "INT-VLA-105" "db data 확인" "1"
      else
        _s9p_finish "AT-VLA-S09-019" "INT-VLA-105" "db data 확인" "0" "customers 데이터 불일치"
      fi
    fi
  else
    _s9p_finish "AT-VLA-S09-019" "INT-VLA-105" "db data 확인" "0" "MariaDB Pod/DB 미준비"
  fi
else
  _s9p_finish "AT-VLA-S09-019" "INT-VLA-105" "db data 확인" "0" "MariaDB Pod 미존재"
fi

_s9p_exit
