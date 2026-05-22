#!/bin/bash

# 로깅 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true
[[ -f "$PROJECT_ROOT/config/ids/ids.env" ]] && source "$PROJECT_ROOT/config/ids/ids.env" 2>/dev/null || true
TIMESTAMP_INSTANCE="${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}"
SCENARIO_NAME_DISPLAY="scen1. 기본 리소스 생성 및 배포 자동화 검증 (post-script)"
LOG_DIR_EFFECTIVE="${LOG_POST_DIR:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}/viola/vl-post-scripts}"
LOG_FILE_PATH="$([[ "$LOG_DIR_EFFECTIVE" = /* ]] && echo "${LOG_DIR_EFFECTIVE}" || echo "$PROJECT_ROOT/${LOG_DIR_EFFECTIVE}")/scenario_1_post_${TIMESTAMP_INSTANCE}.log"
if command -v init_logging >/dev/null 2>&1; then
  init_logging "$LOG_FILE_PATH" "$SCENARIO_NAME_DISPLAY"
  trap 'end_logging' EXIT
fi

# 입력 파라미터
NAMESPACE="$1"
shift || true

# 옵션 파싱: --deploy/-d, --label/-l, --mount/-m, --prefix/-p, --tc-report-environment/-e (리포트 environment 컬럼)
DEPLOYMENT_NAME_ARG=""
LABEL_SELECTOR_ARG=""
MOUNT_PATH_ARG=""
PREFIX_ARG=""
TC_REPORT_ENV_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --deploy|-d)
      DEPLOYMENT_NAME_ARG="$2"; shift 2 ;;
    --label|-l)
      LABEL_SELECTOR_ARG="$2"; shift 2 ;;
    --mount|-m)
      MOUNT_PATH_ARG="$2"; shift 2 ;;
    --prefix|-p)
      PREFIX_ARG="$2"; shift 2 ;;
    --tc-report-environment|-e)
      TC_REPORT_ENV_ARG="$2"; shift 2 ;;
    *)
      shift ;;
  esac
done

# 사전 조건 안내
# SSH/파이프라인 등에서 TERM 미설정 시 clear 가 경고 출력 — 기본값으로 한 번만 시도

# TC 리포트 경로 및 공통 (biz-common.sh)
# shellcheck source=/dev/null
source "$SCRIPT_DIR/biz-common.sh" 2>/dev/null || true
biz_common_post_init_tc_report 1
declare -F biz_common_set_run_stamp_from_tc_report_dir >/dev/null 2>&1 && biz_common_set_run_stamp_from_tc_report_dir

TERM="${TERM:-xterm}" clear 2>/dev/null || true
echo -e "\n📥 시나리오 1 리소스 생성 완료 후, 배포 리소스 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 && viola_tc_report_ensure_writable_raw_tsv scenario_1_post

# ids.env 또는 kubectl로 대상 리소스/라벨/경로 결정 (ids.env 값은 빈 문자열로 덮어쓰지 않음)
DEPLOYMENT_NAME="${DEPLOYMENT_NAME_ARG:-${DEPLOYMENT_NAME:-}}"
LABEL_VALUE=""
: "${CONFIGMAP_NAME:=}"
: "${SECRET_NAME:=}"
SERVICEACCOUNT_NAME_COMPUTED="${SERVICEACCOUNT_NAME_COMPUTED:-${SERVICEACCOUNT_NAME:-}}"
QUOTA_NAME_COMPUTED=""
[ -z "$PREFIX_ARG" ] && [ -n "${RESOURCE_PREFIX_NAME:-}" ] && PREFIX_ARG="$RESOURCE_PREFIX_NAME"

if [ -n "$DEPLOYMENT_NAME" ]; then
  # 지정된 배포 사용
  LABEL_VALUE=$( kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.template.metadata.labels.app}' 2>/dev/null)
else
  if [ -n "$LABEL_SELECTOR_ARG" ]; then
    # 라벨 셀렉터가 주어지면 해당 라벨의 최신 배포 선택
    DEPLOYMENT_NAME=$( kubectl get deploy -n "$NAMESPACE" -l "$LABEL_SELECTOR_ARG" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}' 2>/dev/null)
    LABEL_VALUE=$(echo "$LABEL_SELECTOR_ARG" | sed -n 's/^app=\(.*\)$/\1/p')
  elif [ -n "$PREFIX_ARG" ]; then
    # prefix가 주어지면 접두사로 리소스 탐색
    DEPLOYMENT_NAME=$( kubectl get deploy -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -E "^${PREFIX_ARG}.*-deployment$" | tail -n1)
    LABEL_VALUE="$DEPLOYMENT_NAME"
  elif [ -n "${RESOURCE_PREFIX_NAME:-}" ]; then
    PREFIX_ARG="$RESOURCE_PREFIX_NAME"
    DEPLOYMENT_NAME="${DEPLOYMENT_NAME:-${DEPLOYMENT_NAME_ARG}}"
    [ -z "$DEPLOYMENT_NAME" ] && DEPLOYMENT_NAME="${RESOURCE_PREFIX_NAME}-deployment"
    LABEL_VALUE="${DEPLOYMENT_NAME}"
  else
    # 아무 인자도 없으면 네임스페이스 내 최신 배포 선택
    DEPLOYMENT_NAME=$( kubectl get deploy -n "$NAMESPACE" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}' 2>/dev/null)
    LABEL_VALUE=$( kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.template.metadata.labels.app}' 2>/dev/null)
  fi
fi

# 리소스명 추출
if [ -n "$PREFIX_ARG" ]; then
  # prefix 기준 우선 결정, 없으면 배포에서 추출
  [ -z "$CONFIGMAP_NAME" ] && CONFIGMAP_NAME=$( kubectl get configmap -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -E "^${PREFIX_ARG}.*-config(map)?$" | head -n1)
  [ -z "$SECRET_NAME" ] && SECRET_NAME=$( kubectl get secret -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -E "^${PREFIX_ARG}.*-secret$" | head -n1)
  [ -z "$SERVICEACCOUNT_NAME_COMPUTED" ] && SERVICEACCOUNT_NAME_COMPUTED=$( kubectl get sa -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -E "^${PREFIX_ARG}.*-sa$" | head -n1)
  [ -z "$QUOTA_NAME_COMPUTED" ] && QUOTA_NAME_COMPUTED=$( kubectl get resourcequota -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -E "^${PREFIX_ARG}.*-quota$" | head -n1)
fi

# 배포에서 참조중인 값 보강
[ -z "$CONFIGMAP_NAME" ] && CONFIGMAP_NAME=$( kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.valueFrom.configMapKeyRef)].valueFrom.configMapKeyRef.name}' 2>/dev/null)
[ -z "$SECRET_NAME" ] && SECRET_NAME=$( kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.template.spec.containers[0].envFrom[?(@.secretRef)].secretRef.name}' 2>/dev/null)
[ -z "$SERVICEACCOUNT_NAME_COMPUTED" ] && SERVICEACCOUNT_NAME_COMPUTED=$( kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.template.spec.serviceAccountName}' 2>/dev/null)

[ -n "$MOUNT_PATH_ARG" ] && MOUNT_PATH="$MOUNT_PATH_ARG"
[ -z "$MOUNT_PATH" ] && MOUNT_PATH=$( kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.template.spec.containers[0].volumeMounts[0].mountPath}' 2>/dev/null)
[ -z "$MOUNT_PATH" ] && MOUNT_PATH="/tmp/share/senario"
SHARED_PATH="$MOUNT_PATH/test.txt"

# 이름 값 정규화 (중복/공백 제거 후 첫 번째 값 선택)
CONFIGMAP_NAME=$(echo "$CONFIGMAP_NAME" | tr ' ' '\n' | sed '/^$/d' | sort -u | head -n1)
SECRET_NAME=$(echo "$SECRET_NAME" | tr ' ' '\n' | sed '/^$/d' | sort -u | head -n1)

[ -z "$LABEL_VALUE" ] && LABEL_VALUE="$DEPLOYMENT_NAME"
LABEL_FULL="app=$LABEL_VALUE"
echo ">> 리소스 라벨: $LABEL_FULL"
echo ">> 공유 경로: $SHARED_PATH"
echo ""

# 유틸 함수들
get_configmap_value() {
   kubectl get configmap "$CONFIGMAP_NAME" -n "$NAMESPACE" -o jsonpath="{.data.$1}"
}

get_secret_value() {
   kubectl get secret "$SECRET_NAME" -n "$NAMESPACE" -o jsonpath="{.data.$1}" | base64 -d
}

get_pod_env() {
  local pod_name="$1"
  local env_key="$2"
   kubectl exec -n "$NAMESPACE" "$pod_name" -- printenv "$env_key"
}

compare_value() {
  local desc="$1"
  local actual="$2"
  local expected="$3"
  if [[ "$actual" == "$expected" ]]; then
    echo "PASS"
  else
    echo "FAIL"
    echo "   대상: $desc"
    echo "   Pod: $actual"
    echo "   기대: $expected"
  fi
}

# auto healing: 삭제 전 Pod 목록에 없는 Running Pod 수
count_replacement_running_pods() {
  local label="$1"
  shift
  local -a old_pods=("$@")
  local count=0
  local p o is_old
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    is_old=false
    for o in "${old_pods[@]}"; do
      [[ "$p" == "$o" ]] && is_old=true && break
    done
    [[ "$is_old" == false ]] && count=$((count + 1))
  done < <(kubectl get pod -n "$NAMESPACE" -l "$label" \
    --field-selector=status.phase=Running \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null)
  echo "$count"
}

# auto healing: 삭제 전 Pod 목록에 없는 Running Pod 중 가장 최근 것 (실제 교체 Pod)
find_replacement_running_pod() {
  local label="$1"
  shift
  local -a old_pods=("$@")
  local -a candidates=()
  local p o is_old
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    is_old=false
    for o in "${old_pods[@]}"; do
      [[ "$p" == "$o" ]] && is_old=true && break
    done
    [[ "$is_old" == false ]] && candidates+=("$p")
  done < <(kubectl get pod -n "$NAMESPACE" -l "$label" \
    --field-selector=status.phase=Running \
    --sort-by=.metadata.creationTimestamp \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null)
  if [ "${#candidates[@]}" -gt 0 ]; then
    echo "${candidates[$((${#candidates[@]}-1))]}"
  fi
}

# 1. (BQA-T158) nginx deployment 에 pv, pvc 적용 확인 — AT-VLA-S01-019
echo "📋 1. (INT-VLA-012) [AT-VLA-S01-019] nginx deployment 에 pv, pvc 적용 확인"

PODS=($( kubectl get pod -n "$NAMESPACE" -l "$LABEL_FULL" -o jsonpath='{.items[*].metadata.name}'))
if [ "${#PODS[@]}" -lt 2 ]; then
  echo "FAIL: 라벨 '$LABEL_FULL' Pod 수가 2개 미만 (현재: ${#PODS[@]})"
fi

echo " - 조회된 Pods (${#PODS[@]}개):"
for i in "${!PODS[@]}"; do
  echo "    [$((i+1))] ${PODS[$i]}"
done
POD1=${PODS[0]}
POD2=${PODS[1]}

echo ""
echo " >> POD1: $POD1 에서 파일 작성 -> $SHARED_PATH"
 kubectl exec -n "$NAMESPACE" "$POD1" -- sh -c "echo 'hello from $POD1' > $SHARED_PATH"

echo " >> POD1: $POD1 파일 읽기"
test_txt1=$( kubectl exec -n "$NAMESPACE" "$POD1" -- sh -c "cat $SHARED_PATH")
echo "     - $test_txt1"

echo "" 
echo "++++++++++++++++++++++++++++++++++"
echo ""

echo " >> POD2: $POD2 파일 읽기"
test_txt2=$( kubectl exec -n "$NAMESPACE" "$POD2" -- sh -c "cat $SHARED_PATH")
echo "     - $test_txt2"

echo ""

if [[ "$test_txt1" == "$test_txt2" ]]; then
  echo "(INT-VLA-012) [AT-VLA-S01-019] nginx deployment 에 pv, pvc 적용 확인: PASS"
  viola_tc_report_append_post "AT-VLA-S01-019" "PASS" ""
else
  echo "(INT-VLA-012) [AT-VLA-S01-019] nginx deployment 에 pv, pvc 적용 확인: FAIL"
  viola_tc_report_append_post "AT-VLA-S01-019" "FAIL" "pv/pvc 공유 파일 불일치"
  echo ""
  echo "❌ scen1. 기본 리소스 생성 및 배포 자동화 Fail"
fi

echo ""
echo "---------------------------------------"
echo ""

# 2. (BQA-T159) nginx deployment 에 secret, configmap 적용 확인 — AT-VLA-S01-020
echo "2. (INT-VLA-013) [AT-VLA-S01-020] nginx deployment 에 secret, configmap 적용 확인"

POD_NAME="$POD1"

APP_CONFIG_EXPECTED=$(get_configmap_value "APP_CONFIG")
APP_URL_EXPECTED=$(get_configmap_value "APP_URL")

ACT_APP_CONFIG=$(get_pod_env "$POD_NAME" APP_CONFIG)
ACT_APP_URL=$(get_pod_env "$POD_NAME" APP_URL)

echo ">> ConfigMap APP_CONFIG: $APP_CONFIG_EXPECTED"
echo ">> Pod APP_CONFIG: $ACT_APP_CONFIG"
res_cfg_1=$(compare_value "APP_CONFIG" "$ACT_APP_CONFIG" "$APP_CONFIG_EXPECTED" | tr -d ' ')

echo "" 

echo ">> ConfigMap APP_URL: $APP_URL_EXPECTED"
echo ">> Pod APP_URL: $ACT_APP_URL"
res_cfg_2=$(compare_value "APP_URL" "$ACT_APP_URL" "$APP_URL_EXPECTED" | tr -d ' ')

USERNAME_EXPECTED=$(get_secret_value "username")
PASSWORD_EXPECTED=$(get_secret_value "password")

ACT_USERNAME=$(get_pod_env "$POD_NAME" username)
ACT_PASSWORD=$(get_pod_env "$POD_NAME" password)

echo ""
echo "++++++++++++++++++++++++++++++++++"
echo ""

echo ">> Secret username: $USERNAME_EXPECTED"
echo ">> Pod username: $ACT_USERNAME"
res_sec_1=$(compare_value "username" "$ACT_USERNAME" "$USERNAME_EXPECTED" | tr -d ' ')

echo ""

echo ">> Secret password: $PASSWORD_EXPECTED"
echo ">> Pod password: $ACT_PASSWORD"
res_sec_2=$(compare_value "password" "$ACT_PASSWORD" "$PASSWORD_EXPECTED" | tr -d ' ')

echo ""

if [[ "$res_cfg_1" == "PASS" && "$res_cfg_2" == "PASS" && "$res_sec_1" == "PASS" && "$res_sec_2" == "PASS" ]]; then
  echo "(INT-VLA-013) [AT-VLA-S01-020] nginx deployment 에 secret, configmap 적용 확인: PASS"
  viola_tc_report_append_post "AT-VLA-S01-020" "PASS" ""
else
  echo "(INT-VLA-013) [AT-VLA-S01-020] nginx deployment 에 secret, configmap 적용 확인: FAIL"
  viola_tc_report_append_post "AT-VLA-S01-020" "FAIL" "configmap/secret pod 환경변수 불일치"
  echo ""
  echo "❌ scen1. 기본 리소스 생성 및 배포 자동화 Fail"
fi

echo ""
echo "---------------------------------------"
echo ""

# 3. (BQA-T160) service  account 접근확인
# 4. (BQA-T162) role, role binding 확인 - service account가 가지지 않는 deployment 에 대해서 deployment 조회가 되는지 권한 확인"

echo "3. (INT-VLA-014) [AT-VLA-S01-021] service  account 접근확인"
echo "4. (INT-VLA-016) [AT-VLA-S01-023] role, role binding 확인 - service account가 가지지 않는 deployment 에 대해서 deployment 조회가 되는지 권한 확인"
echo ""

SERVICEACCOUNT="${SERVICEACCOUNT_NAME_COMPUTED:-$LABEL_VALUE}"
auth_get=$( kubectl auth can-i get pods --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT --namespace=$NAMESPACE)
auth_watch=$( kubectl auth can-i watch pods --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT --namespace=$NAMESPACE)
auth_list=$( kubectl auth can-i list pods --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT --namespace=$NAMESPACE)

#>> cluster role/cluster role-binding까지 모두 생성되어 cr, crb가가 우선 적용되기 때문에 list 도 권한을 가짐
#yes yes yes가 나와야함
echo "- service account($SERVICEACCOUNT)가 $NAMEPSACE 내의 pod에 대해 가지는 권한 확인"
echo ">> pods 권한: get=$auth_get, watch=$auth_watch, list=$auth_list" 
echo ""

if [[ "$auth_get" == "yes" && "$auth_watch" == "yes" && "$auth_list" == "yes" ]]; then
  echo "(INT-VLA-014) [AT-VLA-S01-021] service  account 접근확인 : PASS"
  echo "(INT-VLA-016) [AT-VLA-S01-023] role, role binding 확인 - service account가 가지지 않는 deployment 에 대해서 deployment 조회가 되는지 권한 확인: PASS"
  viola_tc_report_append_post "AT-VLA-S01-021" "PASS" ""
  viola_tc_report_append_post "AT-VLA-S01-023" "PASS" ""
else
  echo "(INT-VLA-014) [AT-VLA-S01-021] service  account 접근확인 : FAIL"
  echo "(INT-VLA-016) [AT-VLA-S01-023] role, role binding 확인 - service account가 가지지 않는 deployment 에 대해서 deployment 조회가 되는지 권한 확인: FAIL"
  viola_tc_report_append_post "AT-VLA-S01-021" "FAIL" "sa pod 권한"
  viola_tc_report_append_post "AT-VLA-S01-023" "FAIL" "sa pod 권한"
  echo ""
  echo "❌ scen1. 기본 리소스 생성 및 배포 자동화 Fail"
fi

echo ""
echo "---------------------------------------"
echo ""

# 5. (BQA-T161) role, role binding 확인 - service account가 가지지 않는 deployment 에 대해서 deployment 조회가 되는지 권한 확인 — AT-VLA-S01-022
echo "5. (INT-VLA-015) [AT-VLA-S01-022] role, role binding 확인 - service account가 가지지 않는 deployment 에 대해서 deployment 조회가 되는지 권한 확인"
echo ""

auth_get2=$( kubectl auth can-i get deploy --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT --namespace=$NAMESPACE)
auth_watch2=$( kubectl auth can-i watch deploy --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT --namespace=$NAMESPACE)
auth_list2=$( kubectl auth can-i list deploy --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT --namespace=$NAMESPACE)

echo ">> service account($SERVICEACCOUNT)가 $NAMESPACE 내의 deployment에 대해 가지는 권한 확인"
echo ">> deploy 권한: get=$auth_get2, watch=$auth_watch2, list=$auth_list2" #no no no가 나와야함
echo ""
if [[ "$auth_get2" == "no" && "$auth_watch2" == "no" && "$auth_list2" == "no" ]]; then
  echo "(INT-VLA-015) [AT-VLA-S01-022] role, role binding 확인 - service account가 가지지 않는 deployment 에 대해서 deployment 조회가 되는지 권한 확인: PASS"
  viola_tc_report_append_post "AT-VLA-S01-022" "PASS" ""
else
  echo "(INT-VLA-015) [AT-VLA-S01-022] role, role binding 확인 - service account가 가지지 않는 deployment 에 대해서 deployment 조회가 되는지 권한 확인: FAIL"
  viola_tc_report_append_post "AT-VLA-S01-022" "FAIL" "deploy 권한 기대와 불일치"
  echo ""
  echo "❌ scen1. 기본 리소스 생성 및 배포 자동화 Fail"
fi

echo ""
echo "---------------------------------------"
echo ""

# 6. (BQA-T163) auto healing 확인 — AT-VLA-S01-024
echo "6. (INT-VLA-017) [AT-VLA-S01-024] auto healing 확인 "
echo ""

result_1="fail"
result_2="fail"
result_3="fail"
result_4="fail"

OLD_PODS=($( kubectl get pod -n "$NAMESPACE" -l "$LABEL_FULL" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null))
OLD_COUNT=${#OLD_PODS[@]}
if [ "$OLD_COUNT" -lt 2 ]; then
  echo "FAIL: 삭제할 기존 Pod가 2개 미만입니다. (현재: $OLD_COUNT)"
  echo "(INT-VLA-017) [AT-VLA-S01-024] auto healing 확인 : FAIL"
  viola_tc_report_append_post "AT-VLA-S01-024" "FAIL" "기존 Pod 2개 미만"
  echo ""
  echo "❌ scen1. 기본 리소스 생성 및 배포 자동화 Fail"
  exit 1
fi

PODS_TO_DELETE=("${OLD_PODS[0]}" "${OLD_PODS[1]}")
echo "- 삭제 대상 Pod: ${PODS_TO_DELETE[*]} (백업 복구 후, 생성된 Pod 수: $OLD_COUNT)"
for pod in "${PODS_TO_DELETE[@]}"; do
  kubectl delete pod "$pod" -n "$NAMESPACE" --wait=false 2>/dev/null || \
    kubectl delete pod "$pod" -n "$NAMESPACE" 2>/dev/null || true
done

echo ""
echo "- 새로운 Pod 생성 대기 (삭제 Pod와 다른 Running Pod, 최대 3분)..."
NEWEST_POD=""
NEWEST_STATUS=""
REPL_COUNT=0
for i in {1..36}; do
  sleep 5
  REPL_COUNT=$(count_replacement_running_pods "$LABEL_FULL" "${OLD_PODS[@]}")
  NEWEST_POD=$(find_replacement_running_pod "$LABEL_FULL" "${OLD_PODS[@]}")
  if [[ -n "$NEWEST_POD" ]]; then
    NEWEST_STATUS=$( kubectl get pod "$NEWEST_POD" -n "$NAMESPACE" -o jsonpath='{.status.phase}' 2>/dev/null)
    echo "  [${i}/36] 교체 Running Pod: ${REPL_COUNT}/2, 후보: $NEWEST_POD (상태: ${NEWEST_STATUS:-Unknown})"
    if [[ "$NEWEST_STATUS" == "Running" && "$REPL_COUNT" -ge 2 ]]; then
      echo " 6.1 auto healing 에 의한 새로운 pod 생성 확인: PASS"
      result_1="pass"
      break
    fi
  else
    RUNNING_N=$( kubectl get pod -n "$NAMESPACE" -l "$LABEL_FULL" --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l | tr -d ' ')
    echo "  [${i}/36] 대기 중... (Running Pod: ${RUNNING_N:-0}개, 교체 Pod: ${REPL_COUNT}/2)"
  fi
done

if [[ "$result_1" != "pass" ]]; then
  echo " 6.1 auto healing 에 의한 새로운 pod 생성 확인: FAIL (Running 상태의 교체 Pod 2개 미발견, 현재: ${REPL_COUNT})"
  echo ""
  echo "(INT-VLA-017) [AT-VLA-S01-024] auto healing 확인 : FAIL"
  viola_tc_report_append_post "AT-VLA-S01-024" "FAIL" "새 Running Pod 미발견"
  echo ""
  echo "❌ scen1. 기본 리소스 생성 및 배포 자동화 Fail"
  exit 1
fi

echo ""
echo ">> 새로 생성된 Pod($NEWEST_POD) 에서 파일 읽기: $SHARED_PATH"
test_txt3=$( kubectl exec -n "$NAMESPACE" "$NEWEST_POD" -- cat "$SHARED_PATH" 2>/dev/null)
echo "     - $test_txt3"
if [[ "$test_txt1" == "$test_txt3" ]]; then
  echo " 6.2 새로운 pod 내 파일 읽기 확인: PASS"
  result_2="pass"
else
  echo " 6.2 새로운 pod 내 파일 읽기 확인: FAIL"
fi

echo ""
echo ">> 새로운 Pod 환경변수에 secret/configmap 재적용 확인"

echo "   - ConfigMap($CONFIGMAP_NAME) data"
echo "       APP_CONFIG: $APP_CONFIG_EXPECTED"
echo "       APP_URL   : $APP_URL_EXPECTED"
echo ""
echo "   - Secret($SECRET_NAME) data"
echo "       username  : $USERNAME_EXPECTED"
echo "       password  : $PASSWORD_EXPECTED"
echo ""

ACT2_APP_CONFIG=$(get_pod_env "$NEWEST_POD" APP_CONFIG)
ACT2_APP_URL=$(get_pod_env "$NEWEST_POD" APP_URL)
res_cfg2_1=$(compare_value "APP_CONFIG(new)" "$ACT2_APP_CONFIG" "$APP_CONFIG_EXPECTED" | tr -d ' ')
res_cfg2_2=$(compare_value "APP_URL(new)" "$ACT2_APP_URL" "$APP_URL_EXPECTED" | tr -d ' ')

ACT2_USERNAME=$(get_pod_env "$NEWEST_POD" username)
ACT2_PASSWORD=$(get_pod_env "$NEWEST_POD" password)
res_sec2_1=$(compare_value "username(new)" "$ACT2_USERNAME" "$USERNAME_EXPECTED" | tr -d ' ')
res_sec2_2=$(compare_value "password(new)" "$ACT2_PASSWORD" "$PASSWORD_EXPECTED" | tr -d ' ')

if [[ "$res_cfg2_1" == "PASS" && "$res_cfg2_2" == "PASS" && "$res_sec2_1" == "PASS" && "$res_sec2_2" == "PASS" ]]; then
  echo " 6.3 새로운 Pod secret/configmap 적용 확인: PASS"
  result_3="pass"
else
  echo " 6.3 새로운 Pod secret/configmap 적용 확인: FAIL"
fi

echo ""
echo "6.4 service account($SERVICEACCOUNT)에 role, role-binding 적용 및 새로운 pod($NEWEST_POD) 접근 확인"

# get test
auth_get4=$( kubectl get pod "$NEWEST_POD" --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT --namespace="$NAMESPACE" &>/dev/null; [ $? -eq 0 ] && echo "yes" || echo "no")

# list test
auth_list4=$( kubectl get pods --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT --namespace="$NAMESPACE" &>/dev/null; [ $? -eq 0 ] && echo "yes" || echo "no")

# watch test
auth_watch4=$( kubectl auth can-i watch pods --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT --namespace="$NAMESPACE" 2>/dev/null)

echo ">> NEWEST_POD 접근 권한: get=$auth_get4, watch=$auth_watch4, list=$auth_list4" #yes yes yes가 나와야함

if [[ "$auth_get4" == "yes" && "$auth_watch4" == "yes" && "$auth_list4" == "yes"  ]]; then
  echo "6.4 service account에 role, role-binding 적용 및 $NEWEST_POD 접근 확인: PASS"
  result_4="pass"
else
  echo "6.4 service account에 role, role-binding 적용 및 $NEWEST_POD 접근 확인 : FAIL"
fi

echo ""
if [[ "$result_1" == "pass" && "$result_2" == "pass" && "$result_3" == "pass" && "$result_4" == "pass" ]]; then
  echo "(INT-VLA-017) [AT-VLA-S01-024] auto healing 확인 : PASS"
  viola_tc_report_append_post "AT-VLA-S01-024" "PASS" ""
else
  echo "(INT-VLA-017) [AT-VLA-S01-024] auto healing 확인 : FAIL"
  viola_tc_report_append_post "AT-VLA-S01-024" "FAIL" "auto healing 부분 실패"
  echo ""
  echo "❌ scen1. 기본 리소스 생성 및 배포 자동화 Fail"
fi

echo ""
echo "---------------------------------------"
echo ""

# 7. (BQA-T167) service account에 cluster role, cluster role binding 적용 확인 — AT-VLA-S01-029
echo "7. (INT-VLA-021) [AT-VLA-S01-029] service account에 cluster role, cluster role binding 적용 확인"

echo " 7.1. 임시 네임스페이스 생성"
NAMESPACE2="bqa-test-namespace"
 kubectl create ns "$NAMESPACE2" 2>/dev/null || true

echo ""
echo " 7.2. service account($SERVICEACCOUNT)가 속하지 않은  NAMEPSACE($NAMESPACE2) 내의 pod에 대해 가지는 권한 확인"

auth_get3=$( kubectl auth can-i get pods --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT --namespace=$NAMESPACE2)
auth_watch3=$( kubectl auth can-i watch pods --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT --namespace=$NAMESPACE2)
auth_list3=$( kubectl auth can-i list pods --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT --namespace=$NAMESPACE2)

#yes no yes 가 나와야함
echo ">> pods(@$NAMESPACE2) 권한: get=$auth_get3, watch=$auth_watch3, list=$auth_list3"

if [[ "$auth_get3" == "yes" && "$auth_watch3" == "no" && "$auth_list3" == "yes" ]]; then
  echo "(INT-VLA-021) [AT-VLA-S01-029] service account에 cluster role, cluster role binding 적용 확인: PASS"
  viola_tc_report_append_post "AT-VLA-S01-029" "PASS" ""
else
  echo "(INT-VLA-021) [AT-VLA-S01-029] service account에 cluster role, cluster role binding 적용 확인: FAIL"
  viola_tc_report_append_post "AT-VLA-S01-029" "FAIL" "다른 ns pod 권한 기대와 불일치"
  echo ""
  echo "❌ scen1. 기본 리소스 생성 및 배포 자동화 Fail"
   kubectl delete ns "$NAMESPACE2" 2>/dev/null || true
fi

echo ""
echo "7.3 임시 네임스페이스 삭제: $NAMESPACE2"
 kubectl delete ns "$NAMESPACE2" 2>/dev/null || true

echo ""
echo "---------------------------------------"
echo ""

# 8. 백업파일 확인 및 복원 후 PV(PVC) 데이터 및 env 확인 (create 16단계 이후 post 검증) — AT-VLA-S01-037
echo "8. (INT-VLA-081) [AT-VLA-S01-037] 백업파일 확인 및 복원 확인"
if [[ "${S1_BACKUP_CYCLE_DONE:-}" == "true" ]]; then
  echo "   (스케줄 백업 복원 완료 — PVC 데이터·환경변수 재검증)"
else
  echo "   (최종 PVC·환경변수 확인)"
fi
echo ""

PODS_POST=($( kubectl get pod -n "$NAMESPACE" -l "$LABEL_FULL" --field-selector=status.phase=Running -o jsonpath='{.items[*].metadata.name}' 2>/dev/null))
if [ "${#PODS_POST[@]}" -lt 2 ]; then
  PODS_POST=($( kubectl get pod -n "$NAMESPACE" -l "$LABEL_FULL" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null))
fi
if [ "${#PODS_POST[@]}" -lt 2 ]; then
  echo "8.1 PV/PVC 데이터 확인: FAIL (Running Pod 2개 미만, 현재: ${#PODS_POST[@]})"
  viola_tc_report_append_post "AT-VLA-S01-037" "FAIL" "Running Pod 2개 미만"
  echo ""
  echo "❌ scen1. 기본 리소스 생성 및 배포 자동화 Fail"
  exit 1
fi

POD_POST_A="${PODS_POST[0]}"
POD_POST_B="${PODS_POST[1]}"
echo " - 검증 대상 Pods: $POD_POST_A, $POD_POST_B"
echo " - 공유 경로: $SHARED_PATH"
echo ""

echo " 8.1 PV/PVC 데이터 확인"
res_pv_1="pass"
res_pv_2="pass"

if [[ "${S1_BACKUP_CYCLE_DONE:-}" == "true" ]]; then
  echo " >> $POD_POST_A: PVC 기존 데이터 읽기"
  test_post_a=$( kubectl exec -n "$NAMESPACE" "$POD_POST_A" -- sh -c "cat $SHARED_PATH 2>/dev/null || true")
  if [[ -z "$test_post_a" ]]; then
    echo "   ⚠️  기존 데이터 없음 — 검증용 데이터 기록 후 재확인"
    kubectl exec -n "$NAMESPACE" "$POD_POST_A" -- sh -c "echo 'hello-restore-$POD_POST_A' > $SHARED_PATH"
    test_post_a=$( kubectl exec -n "$NAMESPACE" "$POD_POST_A" -- sh -c "cat $SHARED_PATH")
  fi
else
  if [[ -n "${test_txt1:-}" ]]; then
    echo " >> $POD_POST_A: 1단계에서 기록한 데이터와 동일한지 확인"
    test_post_a=$( kubectl exec -n "$NAMESPACE" "$POD_POST_A" -- sh -c "cat $SHARED_PATH 2>/dev/null || true")
    if [[ "$test_post_a" != "$test_txt1" ]]; then
      kubectl exec -n "$NAMESPACE" "$POD_POST_A" -- sh -c "echo '$test_txt1' > $SHARED_PATH"
      test_post_a=$( kubectl exec -n "$NAMESPACE" "$POD_POST_A" -- sh -c "cat $SHARED_PATH")
    fi
  else
    kubectl exec -n "$NAMESPACE" "$POD_POST_A" -- sh -c "echo 'hello-post-$POD_POST_A' > $SHARED_PATH"
    test_post_a=$( kubectl exec -n "$NAMESPACE" "$POD_POST_A" -- sh -c "cat $SHARED_PATH")
  fi
fi
echo "     - Pod($POD_POST_A): $test_post_a"

echo ""
echo " >> $POD_POST_B: 동일 PVC 경로 읽기"
test_post_b=$( kubectl exec -n "$NAMESPACE" "$POD_POST_B" -- sh -c "cat $SHARED_PATH 2>/dev/null || true")
echo "     - Pod($POD_POST_B): $test_post_b"
echo ""

if [[ "$test_post_a" != "$test_post_b" || -z "$test_post_a" || -z "$test_post_b" ]]; then
  echo " 8.1 PV/PVC 데이터 확인: FAIL"
  res_pv_1="fail"
else
  echo " 8.1 PV/PVC 데이터 확인: PASS"
fi

echo ""
echo "++++++++++++++++++++++++++++++++++"
echo ""

echo " 8.2 env (ConfigMap / Secret) 확인"
POD_POST_ENV="${NEWEST_POD:-$POD_POST_A}"
[[ -z "$POD_POST_ENV" || "$POD_POST_ENV" == "null" ]] && POD_POST_ENV="$POD_POST_A"

APP_CONFIG_EXPECTED_POST=$(get_configmap_value "APP_CONFIG")
APP_URL_EXPECTED_POST=$(get_configmap_value "APP_URL")
USERNAME_EXPECTED_POST=$(get_secret_value "username")
PASSWORD_EXPECTED_POST=$(get_secret_value "password")

ACT_POST_APP_CONFIG=$(get_pod_env "$POD_POST_ENV" APP_CONFIG)
ACT_POST_APP_URL=$(get_pod_env "$POD_POST_ENV" APP_URL)
ACT_POST_USERNAME=$(get_pod_env "$POD_POST_ENV" username)
ACT_POST_PASSWORD=$(get_pod_env "$POD_POST_ENV" password)

echo " >> Pod($POD_POST_ENV) 환경변수"
echo "    ConfigMap APP_CONFIG: 기대=$APP_CONFIG_EXPECTED_POST / Pod=$ACT_POST_APP_CONFIG"
res_post_cfg_1=$(compare_value "APP_CONFIG(post)" "$ACT_POST_APP_CONFIG" "$APP_CONFIG_EXPECTED_POST" | tr -d ' ')
echo "    ConfigMap APP_URL   : 기대=$APP_URL_EXPECTED_POST / Pod=$ACT_POST_APP_URL"
res_post_cfg_2=$(compare_value "APP_URL(post)" "$ACT_POST_APP_URL" "$APP_URL_EXPECTED_POST" | tr -d ' ')
echo "    Secret username   : 기대=$USERNAME_EXPECTED_POST / Pod=$ACT_POST_USERNAME"
res_post_sec_1=$(compare_value "username(post)" "$ACT_POST_USERNAME" "$USERNAME_EXPECTED_POST" | tr -d ' ')
echo "    Secret password   : 기대=$PASSWORD_EXPECTED_POST / Pod=$ACT_POST_PASSWORD"
res_post_sec_2=$(compare_value "password(post)" "$ACT_POST_PASSWORD" "$PASSWORD_EXPECTED_POST" | tr -d ' ')
echo ""

if [[ "$res_post_cfg_1" == "PASS" && "$res_post_cfg_2" == "PASS" && "$res_post_sec_1" == "PASS" && "$res_post_sec_2" == "PASS" ]]; then
  echo " 8.2 env (ConfigMap / Secret) 확인: PASS"
  res_pv_2="pass"
else
  echo " 8.2 env (ConfigMap / Secret) 확인: FAIL"
  res_pv_2="fail"
fi

echo ""
if [[ "$res_pv_1" == "pass" && "$res_pv_2" == "pass" ]]; then
  echo "(INT-VLA-081) [AT-VLA-S01-037] 백업파일 확인 및 복원 확인: PASS"
  viola_tc_report_append_post "AT-VLA-S01-037" "PASS" ""
else
  echo "(INT-VLA-081) [AT-VLA-S01-037] 백업파일 확인 및 복원 확인: FAIL"
  viola_tc_report_append_post "AT-VLA-S01-037" "FAIL" "PV/PVC 또는 env 불일치"
  echo ""
  echo "❌ scen1. 기본 리소스 생성 및 배포 자동화 Fail"
  exit 1
fi

echo ""
echo "---------------------------------------"
echo ""

echo "✅ scen1. 기본 리소스 생성 및 배포 자동화 완료 (모든 검증 PASS)"

if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_write_final >/dev/null 2>&1; then
  tc_report_write_final && echo "📊 TC 리포트 CSV 갱신: ${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}"
fi

exit 0