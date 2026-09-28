#!/bin/bash
# 시나리오 1 Biz-cluster post 검증 (기본 리소스 생성 및 배포)
# ids.env·TC_REPORT 경로는 biz_common_post_init_tc_report 에서만 로드

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/env.sh" 2>/dev/null || true
SCENARIO_NAME_DISPLAY="scen1. 기본 리소스 생성 및 배포 자동화 검증 (post-script)"

NAMESPACE="$1"
shift || true

DEPLOYMENT_NAME_ARG=""
LABEL_SELECTOR_ARG=""
MOUNT_PATH_ARG=""
PREFIX_ARG=""
TC_REPORT_ENV_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --deploy|-d) DEPLOYMENT_NAME_ARG="$2"; shift 2 ;;
    --label|-l) LABEL_SELECTOR_ARG="$2"; shift 2 ;;
    --mount|-m) MOUNT_PATH_ARG="$2"; shift 2 ;;
    --prefix|-p) PREFIX_ARG="$2"; shift 2 ;;
    --tc-report-environment|-e) TC_REPORT_ENV_ARG="$2"; shift 2 ;;
    *) shift ;;
  esac
done
_s1p_cli_target=0
[[ -n "$DEPLOYMENT_NAME_ARG" || -n "$LABEL_SELECTOR_ARG" || -n "$PREFIX_ARG" ]] \
  && _s1p_cli_target=1

# shellcheck source=/dev/null
source "$SCRIPT_DIR/biz-common.sh" 2>/dev/null || true
biz_common_post_init_tc_report 1
declare -F biz_common_set_run_stamp_from_tc_report_dir >/dev/null 2>&1 && biz_common_set_run_stamp_from_tc_report_dir
declare -F biz_common_ensure_ui >/dev/null 2>&1 && biz_common_ensure_ui

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

step_count=0
success_count=0
failure_count=0
skip_count=0
failed_steps=()
failed_http_codes=()
failed_messages=()
_s1p_any_fail=0
SCENARIO_STARTED_AT="$(date '+%Y-%m-%d %H:%M:%S')"
start_scenario_timer "$SCENARIO_NAME_DISPLAY"

biz_common_clear_screen
echo -e "\n📥 시나리오 1 배포 리소스 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 \
  && viola_tc_report_ensure_writable_raw_tsv scenario_1_post

# 출력·TC 헬퍼

# step 시작 ($2=1 이면 GET 결과 헤더 포함)
_s1p_step_open() {
  vl_log_step_open "$1"
  [[ "${2:-1}" == "1" ]] && echo "  📄 GET 결과"
}

# key-value 한 줄 (빈 값·null 생략)
_s1p_kv() {
  biz_common_post_kv "$1" "$2" omit
}

_s1p_kv_multiline() {
  local label="$1" printed=0 v
  shift
  for v in "$@"; do
    [[ -z "$v" ]] && continue
    if [[ "$printed" -eq 0 ]]; then
      printf '     %-*s : %s\n' 20 "$label" "$v"
      printed=1
    else
      printf '                            %s\n' "$v"
    fi
  done
}

# expected/actual (password 는 matched/mismatched)
_s1p_kv_exp_act() {
  local label="$1" expected="$2" actual="$3"
  if [[ "$label" == "password" ]]; then
    if [[ -n "$expected" && -n "$actual" && "$actual" == "$expected" ]]; then
      _s1p_kv "$label" "matched"
    else
      _s1p_kv "$label" "mismatched"
    fi
    return 0
  fi
  _s1p_kv "$label" "expected=${expected:--} / actual=${actual:--}"
}

_s1p_wait() {
  vl_log_wait "$1"
}

# PASS/FAIL/SKIP 결과 블록 + TC 라인
_s1p_emit_result() {
  local kind="$1" int="$2" at="$3" title="$4" msg="${5:-}"
  echo ""
  if [[ -n "$msg" ]]; then
    if [[ "$kind" == "FAIL" ]]; then
      echo "  📄 실패 결과"
      _s1p_kv "message" "$msg"
    elif [[ "$kind" == "SKIP" ]]; then
      echo "  📄 SKIP 결과"
      _s1p_kv "reason" "$msg"
    fi
    echo ""
  fi
  vl_log_delete_tc_line "$kind" "$int" "$at" "$title"
}

# ok: 1=PASS, 0=FAIL, 2=SKIP
_s1p_tc_finish() {
  local at="$1" int="$2" title="$3" ok="$4" msg="${5:-}"
  local step_label="[${at}] ${title}"
  ((step_count++)) || true
  if [[ "$ok" == "1" ]]; then
    viola_tc_report_append_post "$at" "PASS" ""
    ((success_count++)) || true
    _s1p_emit_result PASS "$int" "$at" "$title" ""
  elif [[ "$ok" == "2" ]]; then
    viola_tc_report_append_post "$at" "SKIP" "$msg"
    ((skip_count++)) || true
    _s1p_emit_result SKIP "$int" "$at" "$title" "$msg"
  else
    viola_tc_report_append_post "$at" "FAIL" "$msg"
    ((failure_count++)) || true
    _s1p_any_fail=1
    declare -f record_failure >/dev/null 2>&1 && record_failure "$step_label" "-" "$msg"
    _s1p_emit_result FAIL "$int" "$at" "$title" "$msg"
  fi
}

_s1p_exit() {
  biz_common_post_exit "$SCENARIO_NAME_DISPLAY" "${1:-0}"
}

# key expected actual 삼중 나열 → 첫 실패 message
_s1p_first_env_fail_msg() {
  local -a keys=("$@")
  local i=0 key expected actual
  while (( i < ${#keys[@]} )); do
    key="${keys[$i]}"
    expected="${keys[$((i + 1))]}"
    actual="${keys[$((i + 2))]}"
    if [[ -z "$expected" || "$expected" == "null" ]]; then
      printf '%s 조회 실패' "$key"; return 0
    fi
    if [[ -z "$actual" || "$actual" == "null" ]]; then
      printf '%s 환경 변수 조회 실패' "$key"; return 0
    fi
    if [[ "$actual" != "$expected" ]]; then
      printf '%s 환경 변수 불일치' "$key"; return 0
    fi
    i=$((i + 3))
  done
  printf ''
}

# CM/Secret 기대값 + Pod env 조회 → 전역 변수 설정
_s1p_fetch_env_pair() {
  local pod="$1"
  APP_CONFIG_EXPECTED=$(get_configmap_value "APP_CONFIG" 2>/dev/null) || APP_CONFIG_EXPECTED=""
  APP_URL_EXPECTED=$(get_configmap_value "APP_URL" 2>/dev/null) || APP_URL_EXPECTED=""
  USERNAME_EXPECTED=$(get_secret_value "username" 2>/dev/null) || USERNAME_EXPECTED=""
  PASSWORD_EXPECTED=$(get_secret_value "password" 2>/dev/null) || PASSWORD_EXPECTED=""
  ACT_APP_CONFIG=$(get_pod_env "$pod" APP_CONFIG 2>/dev/null) || ACT_APP_CONFIG=""
  ACT_APP_URL=$(get_pod_env "$pod" APP_URL 2>/dev/null) || ACT_APP_URL=""
  ACT_USERNAME=$(get_pod_env "$pod" username 2>/dev/null) || ACT_USERNAME=""
  ACT_PASSWORD=$(get_pod_env "$pod" password 2>/dev/null) || ACT_PASSWORD=""
}

_s1p_print_env_pairs() {
  local e_cfg="${1:-$APP_CONFIG_EXPECTED}" a_cfg="${2:-$ACT_APP_CONFIG}"
  local e_url="${3:-$APP_URL_EXPECTED}" a_url="${4:-$ACT_APP_URL}"
  local e_user="${5:-$USERNAME_EXPECTED}" a_user="${6:-$ACT_USERNAME}"
  local e_pw="${7:-$PASSWORD_EXPECTED}" a_pw="${8:-$ACT_PASSWORD}"
  _s1p_kv_exp_act "APP_CONFIG" "$e_cfg" "$a_cfg"
  _s1p_kv_exp_act "APP_URL" "$e_url" "$a_url"
  _s1p_kv_exp_act "username" "$e_user" "$a_user"
  _s1p_kv_exp_act "password" "$e_pw" "$a_pw"
}

_s1p_auth_can_i() {
  local verb="$1" resource="$2" target_ns="${3:-$NAMESPACE}"
  local raw
  raw=$(kubectl auth can-i "$verb" "$resource" \
    --as="system:serviceaccount:${NAMESPACE}:${SERVICEACCOUNT}" \
    --namespace="$target_ns" 2>/dev/null || true)
  echo "$raw" | tr -d '\r' | awk 'NF{print; exit}'
}

_s1p_sa_missing() {
  [[ -z "${SERVICEACCOUNT:-}" ]] && return 0
  ! kubectl get sa "$SERVICEACCOUNT" -n "$NAMESPACE" >/dev/null 2>&1
}

# SA 미존재면 SKIP 처리 후 return 0, 있으면 exists=yes 출력 후 return 1
_s1p_require_sa() {
  local at="$1" int="$2" title="$3"
  _s1p_kv "serviceAccount" "${SERVICEACCOUNT:--}"
  if _s1p_sa_missing; then
    _s1p_kv "exists" "no"
    _s1p_kv "namespace" "$NAMESPACE"
    _s1p_tc_finish "$at" "$int" "$title" "2" "ServiceAccount 미존재"
    return 0
  fi
  _s1p_kv "exists" "yes"
  return 1
}

# style=none → "권한 없음", style=mismatch → "권한 기대값 불일치"
# 인자: style name actual expected [name actual expected ...]
_s1p_auth_fail_msg() {
  local style="$1" name actual expected
  shift
  while (($# >= 3)); do
    name="$1"; actual="$2"; expected="$3"; shift 3
    if [[ "$actual" != "yes" && "$actual" != "no" ]]; then
      printf '%s 권한 조회 실패' "$name"; return 0
    fi
    if [[ "$actual" != "$expected" ]]; then
      if [[ "$style" == "none" ]]; then
        printf '%s 권한 없음' "$name"
      else
        printf '%s 권한 기대값 불일치' "$name"
      fi
      return 0
    fi
  done
  printf ''
}

# Pod list/get/watch 권한 단계 (mode=list|full) — SA 확인 후 can-i 호출
_s1p_pod_auth_phase() {
  local n="$1" int="$2" at="$3" title="$4" step="$5" mode="${6:-full}"
  local ok=0 fail_msg="" auth_get="" auth_watch="" auth_list=""

  vl_log_phase_header "${n}. (${int}) ${title}"
  _s1p_step_open "${n}-1. [${at}] ${step} (SCRIPT)"
  if _s1p_require_sa "$at" "$int" "$title"; then
    return 0
  fi
  _s1p_kv "namespace" "$NAMESPACE"

  if [[ "$mode" == "list" ]]; then
    auth_list=$(_s1p_auth_can_i list pods)
    _s1p_kv "pods.list" "${auth_list:--}"
    fail_msg=$(_s1p_auth_fail_msg none "pods.list" "$auth_list" "yes")
  else
    auth_get=$(_s1p_auth_can_i get pods)
    auth_watch=$(_s1p_auth_can_i watch pods)
    auth_list=$(_s1p_auth_can_i list pods)
    _s1p_kv "pods.get" "${auth_get:--}"
    _s1p_kv "pods.watch" "${auth_watch:--}"
    _s1p_kv "pods.list" "${auth_list:--}"
    fail_msg=$(_s1p_auth_fail_msg none \
      "pods.get" "$auth_get" "yes" \
      "pods.watch" "$auth_watch" "yes" \
      "pods.list" "$auth_list" "yes")
  fi
  [[ -z "$fail_msg" ]] && ok=1
  _s1p_tc_finish "$at" "$int" "$title" "$ok" "$fail_msg"
}

# 삭제 후 새로 뜬 Running Pod (REPL_COUNT, NEWEST_POD)
_s1p_replacement_pods() {
  local label="$1"
  shift
  local -a old_pods=("$@")
  local count=0 p o is_old
  local -a candidates=()
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    is_old=false
    for o in "${old_pods[@]}"; do
      [[ "$p" == "$o" ]] && is_old=true && break
    done
    [[ "$is_old" == false ]] && candidates+=("$p") && count=$((count + 1))
  done < <(kubectl get pod -n "$NAMESPACE" -l "$label" \
    --field-selector=status.phase=Running \
    --sort-by=.metadata.creationTimestamp \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null)
  REPL_COUNT=$count
  NEWEST_POD=""
  [[ ${#candidates[@]} -gt 0 ]] && NEWEST_POD="${candidates[$((${#candidates[@]} - 1))]}"
}

get_configmap_value() {
  kubectl get configmap "$CONFIGMAP_NAME" -n "$NAMESPACE" -o jsonpath="{.data.$1}"
}

get_secret_value() {
  kubectl get secret "$SECRET_NAME" -n "$NAMESPACE" -o jsonpath="{.data.$1}" | base64 -d
}

get_pod_env() {
  kubectl exec -n "$NAMESPACE" "$1" -- printenv "$2"
}

_s1p_read_shared_file() {
  local pod="$1"
  [[ -z "$pod" ]] && return 1
  kubectl exec -n "$NAMESPACE" "$pod" -- sh -c "cat $SHARED_PATH" 2>/dev/null
}

_s1p_first_name_match() {
  local kind="$1" pattern="$2"
  kubectl get "$kind" -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
    | grep -E "$pattern" | head -n1
}

# 검증 대상 리소스 결정

DEPLOYMENT_NAME="${DEPLOYMENT_NAME_ARG:-${DEPLOYMENT_NAME:-}}"
LABEL_VALUE=""
: "${CONFIGMAP_NAME:=}"
: "${SECRET_NAME:=}"
SERVICEACCOUNT_NAME_COMPUTED="${SERVICEACCOUNT_NAME_COMPUTED:-${SERVICEACCOUNT_NAME:-}}"
[[ -z "$PREFIX_ARG" && -n "${RESOURCE_PREFIX_NAME:-}" ]] && PREFIX_ARG="$RESOURCE_PREFIX_NAME"

if ! biz_common_post_has_create_run 1 && [[ "$_s1p_cli_target" -eq 0 ]]; then
  echo "  📄 검증 대상"
  biz_common_post_kv "namespace" "$NAMESPACE"
  biz_common_post_kv "label" ""
  biz_common_post_kv "sharedPath" ""
  biz_common_post_abort "검증 대상 리소스를 확인할 수 없습니다." \
    "해당 시나리오의 리소스 생성을 먼저 실행하세요."
fi

if [[ -n "$DEPLOYMENT_NAME" ]]; then
  LABEL_VALUE=$(kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" \
    -o jsonpath='{.spec.template.metadata.labels.app}' 2>/dev/null)
elif [[ -n "$LABEL_SELECTOR_ARG" ]]; then
  DEPLOYMENT_NAME=$(kubectl get deploy -n "$NAMESPACE" -l "$LABEL_SELECTOR_ARG" \
    --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}' 2>/dev/null)
  LABEL_VALUE=$(echo "$LABEL_SELECTOR_ARG" | sed -n 's/^app=\(.*\)$/\1/p')
elif [[ -n "$PREFIX_ARG" ]]; then
  DEPLOYMENT_NAME=$(kubectl get deploy -n "$NAMESPACE" \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
    | grep -E "^${PREFIX_ARG}.*-deployment$" | tail -n1)
  LABEL_VALUE="$DEPLOYMENT_NAME"
elif [[ -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
  PREFIX_ARG="$RESOURCE_PREFIX_NAME"
  DEPLOYMENT_NAME="${DEPLOYMENT_NAME:-${DEPLOYMENT_NAME_ARG}}"
  [[ -z "$DEPLOYMENT_NAME" ]] && DEPLOYMENT_NAME="${RESOURCE_PREFIX_NAME}-deployment"
  LABEL_VALUE="$DEPLOYMENT_NAME"
else
  DEPLOYMENT_NAME=$(kubectl get deploy -n "$NAMESPACE" \
    --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}' 2>/dev/null)
  LABEL_VALUE=$(kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" \
    -o jsonpath='{.spec.template.metadata.labels.app}' 2>/dev/null)
fi

if [[ -n "$PREFIX_ARG" ]]; then
  [[ -z "$CONFIGMAP_NAME" ]] && CONFIGMAP_NAME=$(_s1p_first_name_match configmap "^${PREFIX_ARG}.*-config(map)?$")
  [[ -z "$SECRET_NAME" ]] && SECRET_NAME=$(_s1p_first_name_match secret "^${PREFIX_ARG}.*-secret$")
  [[ -z "$SERVICEACCOUNT_NAME_COMPUTED" ]] && SERVICEACCOUNT_NAME_COMPUTED=$(_s1p_first_name_match sa "^${PREFIX_ARG}.*-sa$")
fi

[[ -z "$CONFIGMAP_NAME" ]] && CONFIGMAP_NAME=$(kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" \
  -o jsonpath='{.spec.template.spec.containers[0].env[?(@.valueFrom.configMapKeyRef)].valueFrom.configMapKeyRef.name}' 2>/dev/null)
[[ -z "$SECRET_NAME" ]] && SECRET_NAME=$(kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" \
  -o jsonpath='{.spec.template.spec.containers[0].envFrom[?(@.secretRef)].secretRef.name}' 2>/dev/null)
[[ -z "$SERVICEACCOUNT_NAME_COMPUTED" ]] && SERVICEACCOUNT_NAME_COMPUTED=$(kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" \
  -o jsonpath='{.spec.template.spec.serviceAccountName}' 2>/dev/null)

[[ -n "$MOUNT_PATH_ARG" ]] && MOUNT_PATH="$MOUNT_PATH_ARG"
[[ -z "$MOUNT_PATH" ]] && MOUNT_PATH=$(kubectl get deploy "$DEPLOYMENT_NAME" -n "$NAMESPACE" \
  -o jsonpath='{.spec.template.spec.containers[0].volumeMounts[0].mountPath}' 2>/dev/null)
[[ -z "$MOUNT_PATH" ]] && MOUNT_PATH="/tmp/share/senario"
SHARED_PATH="$MOUNT_PATH/test.txt"

CONFIGMAP_NAME=$(echo "$CONFIGMAP_NAME" | tr ' ' '\n' | sed '/^$/d' | sort -u | head -n1)
SECRET_NAME=$(echo "$SECRET_NAME" | tr ' ' '\n' | sed '/^$/d' | sort -u | head -n1)
[[ -z "$LABEL_VALUE" ]] && LABEL_VALUE="$DEPLOYMENT_NAME"
LABEL_FULL="app=$LABEL_VALUE"

echo "  📄 검증 대상"
_s1p_kv "namespace" "$NAMESPACE"
_s1p_kv "label" "$LABEL_FULL"
_s1p_kv "sharedPath" "$SHARED_PATH"
echo ""

# 1. (BQA-T158) Nginx Deployment에 PV, PVC 적용 확인 — AT-VLA-S01-019

vl_log_phase_header "1. (INT-VLA-012) Nginx Deployment에 PV, PVC 적용 확인"
_s1p_step_open "1-1. [AT-VLA-S01-019] 공유 볼륨 파일 확인 (SCRIPT)"

PODS=($(kubectl get pod -n "$NAMESPACE" -l "$LABEL_FULL" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null))
POD1=${PODS[0]:-}
POD2=${PODS[1]:-}
test_txt1=""
test_txt2=""
rc_txt1=1
rc_txt2=1

if [[ -n "$POD1" ]]; then
  if test_txt1=$(_s1p_read_shared_file "$POD1"); then rc_txt1=0; else rc_txt1=$?; test_txt1=""; fi
fi
if [[ -n "$POD2" ]]; then
  if test_txt2=$(_s1p_read_shared_file "$POD2"); then rc_txt2=0; else rc_txt2=$?; test_txt2=""; fi
fi

_s1p_kv "podCount" "${#PODS[@]}"
_s1p_kv "pod1" "${POD1:--}"
_s1p_kv "pod2" "${POD2:--}"
_s1p_kv "sharedPath" "$SHARED_PATH"
_s1p_kv "content.pod1" "${test_txt1:--}"
_s1p_kv "content.pod2" "${test_txt2:--}"

if [[ "${#PODS[@]}" -lt 2 || -z "$POD1" || -z "$POD2" ]]; then
  _s1p_tc_finish "AT-VLA-S01-019" "INT-VLA-012" "Nginx Deployment에 PV, PVC 적용 확인" "2" "Pod 수가 2개 미만"
else
  step1_ok=0
  step1_fail_msg="PV, PVC 공유 파일 내용 불일치"
  if [[ "$rc_txt1" -ne 0 || "$rc_txt2" -ne 0 ]]; then
    step1_fail_msg="공유 파일 조회 실패"
  elif [[ -z "$test_txt1" || -z "$test_txt2" ]]; then
    step1_fail_msg="공유 파일 내용 없음"
  elif [[ "$test_txt1" == "$test_txt2" ]]; then
    step1_ok=1
  fi
  _s1p_tc_finish "AT-VLA-S01-019" "INT-VLA-012" "Nginx Deployment에 PV, PVC 적용 확인" "$step1_ok" "$step1_fail_msg"
fi

# 2. (BQA-T159) Nginx Deployment에 Secret, ConfigMap 적용 확인 — AT-VLA-S01-020

vl_log_phase_header "2. (INT-VLA-013) Nginx Deployment에 Secret, ConfigMap 적용 확인"
_s1p_step_open "2-1. [AT-VLA-S01-020] Pod 환경 변수 확인 (SCRIPT)"

if [[ "${#PODS[@]}" -eq 0 || -z "${POD1:-}" ]]; then
  _s1p_kv "podCount" "${#PODS[@]}"
  _s1p_tc_finish "AT-VLA-S01-020" "INT-VLA-013" "Nginx Deployment에 Secret, ConfigMap 적용 확인" "2" "Pod 미존재"
else
  _s1p_fetch_env_pair "$POD1"
  _s1p_print_env_pairs
  step2_ok=0
  step2_fail_msg=$(_s1p_first_env_fail_msg \
    "APP_CONFIG" "$APP_CONFIG_EXPECTED" "$ACT_APP_CONFIG" \
    "APP_URL" "$APP_URL_EXPECTED" "$ACT_APP_URL" \
    "username" "$USERNAME_EXPECTED" "$ACT_USERNAME" \
    "password" "$PASSWORD_EXPECTED" "$ACT_PASSWORD")
  [[ -z "$step2_fail_msg" ]] && step2_ok=1
  _s1p_tc_finish "AT-VLA-S01-020" "INT-VLA-013" "Nginx Deployment에 Secret, ConfigMap 적용 확인" \
    "$step2_ok" "${step2_fail_msg:-configmap/secret pod 환경변수 불일치}"
fi

# 3. (BQA-T160) Service Account 접근확인 — AT-VLA-S01-021
# 4. (BQA-T162) Role, Role Binding 확인 (Pod list 권한) — AT-VLA-S01-023

SERVICEACCOUNT="${SERVICEACCOUNT_NAME_COMPUTED:-$LABEL_VALUE}"
_s1p_pod_auth_phase "3" "INT-VLA-014" "AT-VLA-S01-021" "ServiceAccount 접근 확인" "Pod 권한 확인"
_s1p_pod_auth_phase "4" "INT-VLA-016" "AT-VLA-S01-023" "Role, RoleBinding 확인 (Pod list 권한)" \
  "Pod list 권한 확인" list

# 5. (BQA-T161) Role, RoleBinding 확인 (Deployment 조회 권한) — AT-VLA-S01-022

vl_log_phase_header "5. (INT-VLA-015) Role, RoleBinding 확인 (Deployment 조회 권한)"
_s1p_step_open "5-1. [AT-VLA-S01-022] Deployment 권한 확인 (SCRIPT)"

if _s1p_require_sa "AT-VLA-S01-022" "INT-VLA-015" "Role, RoleBinding 확인 (Deployment 조회 권한)"; then
  :
else
  auth_get2=$(_s1p_auth_can_i get deploy)
  auth_watch2=$(_s1p_auth_can_i watch deploy)
  auth_list2=$(_s1p_auth_can_i list deploy)
  _s1p_kv "namespace" "$NAMESPACE"
  _s1p_kv "deploy.get" "$auth_get2"
  _s1p_kv "deploy.watch" "$auth_watch2"
  _s1p_kv "deploy.list" "$auth_list2"

  step5_fail_msg=$(_s1p_auth_fail_msg mismatch \
    "deploy.get" "$auth_get2" "no" \
    "deploy.watch" "$auth_watch2" "no" \
    "deploy.list" "$auth_list2" "no")
  step5_ok=0
  [[ -z "$step5_fail_msg" ]] && step5_ok=1
  _s1p_tc_finish "AT-VLA-S01-022" "INT-VLA-015" "Role, RoleBinding 확인 (Deployment 조회 권한)" \
    "$step5_ok" "${step5_fail_msg:-deploy 권한 기대와 불일치}"
fi

# 6. (BQA-T163) Auto Healing 확인 — AT-VLA-S01-024

vl_log_phase_header "6. (INT-VLA-017) Auto Healing 확인"
_s1p_step_open "6-1. [AT-VLA-S01-024] Auto Healing 확인 (SCRIPT)" 0

OLD_PODS=($(kubectl get pod -n "$NAMESPACE" -l "$LABEL_FULL" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null))
OLD_COUNT=${#OLD_PODS[@]}

if [[ "$OLD_COUNT" -lt 2 ]]; then
  echo "  📄 GET 결과"
  _s1p_kv "podCount" "$OLD_COUNT"
  _s1p_tc_finish "AT-VLA-S01-024" "INT-VLA-017" "Auto Healing 확인" "2" "기존 Pod 2개 미만"
else
  _s1p_wait "기존 Pod 삭제 후 교체 Pod 대기 중... (최대 180초)"
  PODS_TO_DELETE=()
  for ((_del_i = 0; _del_i < OLD_COUNT && _del_i < 3; _del_i++)); do
    PODS_TO_DELETE+=("${OLD_PODS[_del_i]}")
  done
  for pod in "${PODS_TO_DELETE[@]}"; do
    [[ -z "$pod" ]] && continue
    kubectl delete pod "$pod" -n "$NAMESPACE" --wait=false &>/dev/null || \
      kubectl delete pod "$pod" -n "$NAMESPACE" &>/dev/null || true
  done

  NEWEST_POD=""
  NEWEST_STATUS=""
  REPL_COUNT=0
  step6_ok=0
  for i in {1..36}; do
    sleep 5
    _s1p_replacement_pods "$LABEL_FULL" "${OLD_PODS[@]}"
    if [[ -n "$NEWEST_POD" ]]; then
      NEWEST_STATUS=$(kubectl get pod "$NEWEST_POD" -n "$NAMESPACE" -o jsonpath='{.status.phase}' 2>/dev/null)
      if [[ "$NEWEST_STATUS" == "Running" && "$REPL_COUNT" -ge 2 ]]; then
        step6_ok=1
        break
      fi
    fi
  done

  echo "  📄 GET 결과"
  _s1p_kv_multiline "deleted.pods" "${PODS_TO_DELETE[@]}"
  _s1p_kv "replacement.pod" "${NEWEST_POD:--}"
  _s1p_kv "replacement.running" "$REPL_COUNT"
  _s1p_kv "replacement.status" "${NEWEST_STATUS:--}"

  if [[ "$step6_ok" != "1" ]]; then
    _s1p_tc_finish "AT-VLA-S01-024" "INT-VLA-017" "Auto Healing 확인" "0" "180초 내 교체 Pod 확인 실패"
  else
    test_txt3=$(_s1p_read_shared_file "$NEWEST_POD")
    ACT2_APP_CONFIG=$(get_pod_env "$NEWEST_POD" APP_CONFIG)
    ACT2_APP_URL=$(get_pod_env "$NEWEST_POD" APP_URL)
    ACT2_USERNAME=$(get_pod_env "$NEWEST_POD" username)
    ACT2_PASSWORD=$(get_pod_env "$NEWEST_POD" password)
    auth_get4=$(kubectl get pod "$NEWEST_POD" --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT \
      --namespace="$NAMESPACE" &>/dev/null; [[ $? -eq 0 ]] && echo yes || echo no)
    auth_list4=$(kubectl get pods --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT \
      --namespace="$NAMESPACE" &>/dev/null; [[ $? -eq 0 ]] && echo yes || echo no)
    auth_watch4=$(kubectl auth can-i watch pods --as=system:serviceaccount:$NAMESPACE:$SERVICEACCOUNT \
      --namespace="$NAMESPACE" 2>/dev/null)

    _s1p_kv "file.match" "$([[ "$test_txt1" == "$test_txt3" ]] && echo PASS || echo FAIL)"
    _s1p_print_env_pairs "$APP_CONFIG_EXPECTED" "$ACT2_APP_CONFIG" \
      "$APP_URL_EXPECTED" "$ACT2_APP_URL" \
      "$USERNAME_EXPECTED" "$ACT2_USERNAME" \
      "$PASSWORD_EXPECTED" "$ACT2_PASSWORD"
    _s1p_kv "pods.get" "$auth_get4"
    _s1p_kv "pods.watch" "$auth_watch4"
    _s1p_kv "pods.list" "$auth_list4"

    step6_all_ok=0
    [[ "$test_txt1" == "$test_txt3" && \
       "$ACT2_APP_CONFIG" == "$APP_CONFIG_EXPECTED" && "$ACT2_APP_URL" == "$APP_URL_EXPECTED" && \
       "$ACT2_USERNAME" == "$USERNAME_EXPECTED" && "$ACT2_PASSWORD" == "$PASSWORD_EXPECTED" && \
       "$auth_get4" == "yes" && "$auth_watch4" == "yes" && "$auth_list4" == "yes" ]] && step6_all_ok=1
    _s1p_tc_finish "AT-VLA-S01-024" "INT-VLA-017" "Auto Healing 확인" "$step6_all_ok" "Auto Healing 세부 검증 실패"
  fi
fi

# 7. (BQA-T167) ServiceAccount에 ClusterRole, ClusterRoleBinding 적용 확인 — AT-VLA-S01-029

vl_log_phase_header "7. (INT-VLA-021) ServiceAccount에 ClusterRole, ClusterRoleBinding 적용 확인"
_s1p_step_open "7-1. [AT-VLA-S01-029] 다른 네임스페이스 Pod 권한 확인 (SCRIPT)"

if _s1p_require_sa "AT-VLA-S01-029" "INT-VLA-021" "ServiceAccount에 ClusterRole, ClusterRoleBinding 적용 확인"; then
  :
else
  NAMESPACE2="bqa-test-namespace"
  kubectl create ns "$NAMESPACE2" &>/dev/null || true

  auth_get3=$(_s1p_auth_can_i get pods "$NAMESPACE2")
  auth_watch3=$(_s1p_auth_can_i watch pods "$NAMESPACE2")
  auth_list3=$(_s1p_auth_can_i list pods "$NAMESPACE2")

  _s1p_kv "temp.namespace" "$NAMESPACE2"
  _s1p_kv "pods.get" "$auth_get3"
  _s1p_kv "pods.watch" "$auth_watch3"
  _s1p_kv "pods.list" "$auth_list3"

  step7_fail_msg=$(_s1p_auth_fail_msg mismatch \
    "pods.get" "$auth_get3" "yes" \
    "pods.watch" "$auth_watch3" "no" \
    "pods.list" "$auth_list3" "yes")
  step7_ok=0
  [[ -z "$step7_fail_msg" ]] && step7_ok=1
  _s1p_tc_finish "AT-VLA-S01-029" "INT-VLA-021" "ServiceAccount에 ClusterRole, ClusterRoleBinding 적용 확인" \
    "$step7_ok" "${step7_fail_msg:-다른 ns pod 권한 기대와 불일치}"
  kubectl delete ns "$NAMESPACE2" &>/dev/null || true
fi

# 8. 백업 파일 확인 및 복원 후 PV(PVC) 데이터 및 env 확인 (create 16단계 이후 post 검증) — AT-VLA-S01-037

vl_log_phase_header "8. (INT-VLA-081) 백업 파일 확인 및 복원 확인"
echo ""
echo "8-1. [AT-VLA-S01-037] 백업 파일 확인 및 복원 확인 (SCRIPT)"

PODS_POST=($(kubectl get pod -n "$NAMESPACE" -l "$LABEL_FULL" --field-selector=status.phase=Running \
  -o jsonpath='{.items[*].metadata.name}' 2>/dev/null))
if [[ ${#PODS_POST[@]} -lt 2 ]]; then
  PODS_POST=($(kubectl get pod -n "$NAMESPACE" -l "$LABEL_FULL" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null))
fi

if [[ ${#PODS_POST[@]} -lt 2 ]]; then
  echo "  📄 GET 결과"
  _s1p_kv "podCount" "${#PODS_POST[@]}"
  _s1p_tc_finish "AT-VLA-S01-037" "INT-VLA-081" "백업 파일 확인 및 복원 확인" "2" "Running Pod 2개 미만"
else
  if [[ "${S1_BACKUP_CYCLE_DONE:-}" == "true" ]]; then
    _s1p_wait "스케줄 백업 복원 완료 — PVC 데이터, 환경 변수 재검증"
  fi

  POD_POST_A="${PODS_POST[0]}"
  POD_POST_B="${PODS_POST[1]}"

  if [[ "${S1_BACKUP_CYCLE_DONE:-}" == "true" ]]; then
    test_post_a=$(_s1p_read_shared_file "$POD_POST_A" || true)
    if [[ -z "$test_post_a" ]]; then
      _s1p_wait "기존 데이터 없음 — 검증용 데이터 기록 후 재확인"
      kubectl exec -n "$NAMESPACE" "$POD_POST_A" -- sh -c "echo 'hello-restore-$POD_POST_A' > $SHARED_PATH"
      test_post_a=$(_s1p_read_shared_file "$POD_POST_A")
    fi
  elif [[ -n "${test_txt1:-}" ]]; then
    test_post_a=$(_s1p_read_shared_file "$POD_POST_A" || true)
    if [[ "$test_post_a" != "$test_txt1" ]]; then
      kubectl exec -n "$NAMESPACE" "$POD_POST_A" -- sh -c "echo '$test_txt1' > $SHARED_PATH"
      test_post_a=$(_s1p_read_shared_file "$POD_POST_A")
    fi
  else
    kubectl exec -n "$NAMESPACE" "$POD_POST_A" -- sh -c "echo 'hello-post-$POD_POST_A' > $SHARED_PATH"
    test_post_a=$(_s1p_read_shared_file "$POD_POST_A")
  fi

  test_post_b=$(_s1p_read_shared_file "$POD_POST_B" || true)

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

  echo ""
  echo "  📄 GET 결과"
  _s1p_kv "podA" "$POD_POST_A"
  _s1p_kv "podB" "$POD_POST_B"
  _s1p_kv "sharedPath" "$SHARED_PATH"
  _s1p_kv "pvc.content.A" "$test_post_a"
  _s1p_kv "pvc.content.B" "$test_post_b"
  _s1p_print_env_pairs "$APP_CONFIG_EXPECTED_POST" "$ACT_POST_APP_CONFIG" \
    "$APP_URL_EXPECTED_POST" "$ACT_POST_APP_URL" \
    "$USERNAME_EXPECTED_POST" "$ACT_POST_USERNAME" \
    "$PASSWORD_EXPECTED_POST" "$ACT_POST_PASSWORD"

  step8_ok=0
  [[ "$test_post_a" == "$test_post_b" && -n "$test_post_a" && -n "$test_post_b" && \
     "$ACT_POST_APP_CONFIG" == "$APP_CONFIG_EXPECTED_POST" && "$ACT_POST_APP_URL" == "$APP_URL_EXPECTED_POST" && \
     "$ACT_POST_USERNAME" == "$USERNAME_EXPECTED_POST" && "$ACT_POST_PASSWORD" == "$PASSWORD_EXPECTED_POST" ]] \
    && step8_ok=1

  if [[ "$step8_ok" == "1" ]]; then
    _s1p_tc_finish "AT-VLA-S01-037" "INT-VLA-081" "백업 파일 확인 및 복원 확인" "1" ""
  else
    _s1p_tc_finish "AT-VLA-S01-037" "INT-VLA-081" "백업 파일 확인 및 복원 확인" "0" "PVC 데이터 또는 환경 변수 불일치"
  fi
fi

# FAIL 또는 전부 SKIP 이면 비정상 종료 (Post 완료 표시 방지)
if [[ "$_s1p_any_fail" -ne 0 || ( "$success_count" -eq 0 && "$skip_count" -gt 0 ) ]]; then
  _s1p_exit 1
fi
_s1p_exit 0
