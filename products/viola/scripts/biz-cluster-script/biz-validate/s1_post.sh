#!/bin/bash

# 로깅 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/scripts/common/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true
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
elif [[ -n "${VIOLA_S1_REPORT_RAW_TSV:-}" ]]; then
  export TC_REPORT_RAW_TSV="$VIOLA_S1_REPORT_RAW_TSV"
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
echo -e "\n📥 시나리오 1 리소스 생성 완료 후, 배포 리소스 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 && viola_tc_report_ensure_writable_raw_tsv scenario_1_post

# ids.env 또는 kubectl로 대상 리소스/라벨/경로 결정
DEPLOYMENT_NAME="${DEPLOYMENT_NAME_ARG}"
LABEL_VALUE=""
CONFIGMAP_NAME=""
SECRET_NAME=""
SERVICEACCOUNT_NAME_COMPUTED=""
QUOTA_NAME_COMPUTED=""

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
  exit 1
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
  exit 1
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
  exit 1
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
  exit 1
fi

echo ""
echo "---------------------------------------"
echo ""

# 6. (BQA-T163) auto healing 확인 — AT-VLA-S01-024
echo "6. (INT-VLA-017) [AT-VLA-S01-024] auto healing 확인 "
echo ""

OLD_PODS=($( kubectl get pod -n "$NAMESPACE" -l "$LABEL_FULL" -o jsonpath='{.items[*].metadata.name}'))
OLD_COUNT=${#OLD_PODS[@]}
if [ "$OLD_COUNT" -eq 0 ]; then
  echo "FAIL: 삭제할 기존 Pod가 없습니다."
   kubectl delete ns "$NAMESPACE2" 2>/dev/null || true
fi

POD_TO_DELETE="${OLD_PODS[0]}"
echo "- 삭제 대상 Pod: $POD_TO_DELETE"
 kubectl delete pod "$POD_TO_DELETE" -n "$NAMESPACE"

echo ""
echo "- 새로운 Pod 생성 대기..."
NEWEST_POD=""
NEWEST_STATUS=""
for i in {1..24}; do
  sleep 5
  NEW_PODS=($( kubectl get pod -n "$NAMESPACE" -l "$LABEL_FULL" -o jsonpath='{.items[*].metadata.name}'))
  NEW_COUNT=${#NEW_PODS[@]}
  if [ "$NEW_COUNT" -eq "$OLD_COUNT" ]; then
    NEWEST_POD=$( kubectl get pod -n "$NAMESPACE" -l "$LABEL_FULL" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}')
    NEWEST_STATUS=$( kubectl get pod "$NEWEST_POD" -n "$NAMESPACE" -o jsonpath='{.status.phase}')
    echo "새 Pod: $NEWEST_POD (상태: $NEWEST_STATUS)"
    if [ "$NEWEST_STATUS" == "Running" ]; then
      echo " 6.1 auto healing 에 의한 새로운 pod 생성 확인: PASS"
      result_1="pass"
      break
    fi
  fi
done

if [ "$NEWEST_STATUS" != "Running" ]; then
  echo " 6.1 auto healing 에 의한 새로운 pod 생성 확인: FAIL (Running 상태의 새 Pod 미발견)"
   kubectl delete ns "$NAMESPACE2" 2>/dev/null || true
fi

echo ""
echo ">> 새로 생성된 Pod($NEWEST_POD) 에서 파일 읽기: $SHARED_PATH"
test_txt3=$( kubectl exec -n "$NAMESPACE" "$NEWEST_POD" -- cat "$SHARED_PATH")
echo "     - $test_txt3"
if [[ "$test_txt1" == "$test_txt3" ]]; then
  echo " 6.2 새로운 pod 내 파일 읽기 확인: PASS"
  result_2="pass"
else
  echo " 6.2 새로운 pod 내 파일 읽기 확인: FAIL"
   kubectl delete ns "$NAMESPACE2" 2>/dev/null || true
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

   kubectl delete ns "$NAMESPACE2" 2>/dev/null || true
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
   kubectl delete ns "$NAMESPACE2" 2>/dev/null || true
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
  exit 1
fi

echo ""
echo "---------------------------------------"
echo ""

# 7. (BQA-T167) service account에 cluster role, cluster role binding 적용 확인 — AT-VLA-S01-029
echo "7. (INT-VLA-021) [AT-VLA-S01-029] service account에 cluster role, cluster role binding 적용 확인"

echo " 7.1. 임시 네임스페이스 생성"
NAMESPACE2="test-namespace"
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
  exit 1
fi

echo ""
echo "7.3 임시 네임스페이스 삭제: $NAMESPACE2"
 kubectl delete ns "$NAMESPACE2" 2>/dev/null || true

echo ""
echo "---------------------------------------"
echo ""

echo "✅ scen1. 기본 리소스 생성 및 배포 자동화 완료 (모든 검증 PASS)"

if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_write_final >/dev/null 2>&1; then
  tc_report_write_final && echo "📊 TC 리포트 CSV 갱신: ${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}"
fi

exit 0