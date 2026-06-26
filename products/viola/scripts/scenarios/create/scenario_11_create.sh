#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 11: 고객사 CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 (Create)
# =============================================================================
# AT/INT/tc_name 매핑: report/tc_registry/viola/s11_auto_mat.tsv

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

TEMPLATE_DIR="$PROJECT_ROOT/templates/s11"

# -----------------------------------------------------------------------------
# 시나리오 11 공통 헬퍼 (scenario_6 패턴)
# -----------------------------------------------------------------------------

s11_record_step_result() {
  if declare -f _vl_log_orig_record_step_result >/dev/null 2>&1; then
    _vl_log_orig_record_step_result "$@"
  else
    record_step_result "$@"
  fi
  local step_name="$1" success="$2"
  if [[ "$success" == "true" ]]; then
    vl_log_step_pass "$step_name"
  elif [[ "$success" == "false" ]]; then
    vl_log_step_fail "$step_name" "${4:-}" "${5:-}"
  fi
}

_s11_ts() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

_s11_http_ok() {
  [[ "$1" =~ ^(200|201|202)$ ]]
}

_s11_response_ok() {
  _s11_http_ok "$1" && api_response_body_success "$2"
}

_s11_api_get() {
  local endpoint="$1" label="$2"
  local resp
  resp=$(api_get_with_status "$endpoint" "$label")
  parse_api_response "$resp"
  S11_GET_HTTP="$API_PARSE_HTTP_CODE"
  S11_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

_s11_finalize_step() {
  local step_name="$1" ok="$2" http_code="$3" err_msg="$4"
  local ts
  ts=$(_s11_ts)
  if [[ "$ok" == true ]]; then
    ((success_count++))
    s11_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
    return 0
  fi
  ((failure_count++))
  record_failure "$step_name" "$http_code" "$err_msg"
  s11_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$err_msg" "$ts"
  return 1
}

_s11_do_post() {
  local step_name="$1" endpoint="$2" payload="$3"
  local resource_type="${4:-}" resource_name="${5:-}"
  vl_log_step_begin "$step_name"
  if call_api_post_with_parsing "$endpoint" "$payload" "$step_name" "$resource_type" "$resource_name"; then
    _s11_finalize_step "$step_name" true "$LAST_HTTP_CODE" ""
    return 0
  fi
  _s11_finalize_step "$step_name" false "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
  return 1
}

_s11_do_put_sts_image() {
  local step_name="$1" new_tag="$2"
  vl_log_step_begin "$step_name"
  if scen11_put_statefulset_image "$new_tag" "$step_name"; then
    _s11_finalize_step "$step_name" true "$LAST_HTTP_CODE" ""
    return 0
  fi
  _s11_finalize_step "$step_name" false "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
  return 1
}

_s11_do_get_verify() {
  local step_name="$1" endpoint="$2" verify_fn="${3:-}"
  vl_log_step_begin "$step_name"
  _s11_api_get "$endpoint" "$step_name"
  if _s11_response_ok "$S11_GET_HTTP" "$S11_GET_BODY"; then
    if [[ -n "$verify_fn" ]] && declare -f "$verify_fn" >/dev/null 2>&1; then
      "$verify_fn" "$S11_GET_BODY" || {
        _s11_finalize_step "$step_name" false "$S11_GET_HTTP" "GET 검증 실패"
        return 1
      }
    fi
    _s11_finalize_step "$step_name" true "$S11_GET_HTTP" ""
    return 0
  fi
  _s11_finalize_step "$step_name" false "$S11_GET_HTTP" "$S11_GET_BODY"
  return 1
}

# =============================================================================
# 사전 확인: NFS CSI / Harbor 이미지 준비 확인
# =============================================================================
scenario_11_confirm_prereq() {
  echo ""
  ui_divider thin --color yellow
  echo -e "${YELLOW}[사전 확인] 시나리오 11 — 고객사 CSI · Harbor MariaDB 이미지${NC}\n"
  echo -e "${YELLOW} >> 본 시나리오는 (1) 고객사 선택 CSI Driver or NFS CSI Driver 서버"
  echo -e "                  (2) Harbor에 bitnami-mariadb 이미지가 사전 준비되어 있어야 합니다."
  ui_divider thin --color yellow
  echo ""
  echo "  ① 클러스터에 NFS CSI Driver(nfs.csi.k8s.io) 혹은 고객사가 선택한 CSI Driver가 설치되어 있나요?"
  read -r -p "      → y/n: " _q1
  echo ""
  echo "  ② 해당 CSI Driver의 서버가 동작 중인가요?"
  read -r -p "      → y/n: " _q2
  echo ""
  echo "  ③ Harbor($IMAGE_REGISTRY)에 $IMAGE_REPOSITORY 이미지($IMAGE_TAG_INITIAL, $IMAGE_TAG_UPGRADE)가 Push 되어 있나요?"
  read -r -p "      → y/n: " _q3
  echo ""

  local _n1 _n2 _n3
  _n1=$(printf "%s" "$_q1" | tr '[:upper:]' '[:lower:]' | sed -e 's/^\s*//' -e 's/\s*$//')
  _n2=$(printf "%s" "$_q2" | tr '[:upper:]' '[:lower:]' | sed -e 's/^\s*//' -e 's/\s*$//')
  _n3=$(printf "%s" "$_q3" | tr '[:upper:]' '[:lower:]' | sed -e 's/^\s*//' -e 's/\s*$//')

  if [[ ("$_n1" == "y" || "$_n1" == "yes") && ("$_n2" == "y" || "$_n2" == "yes") && ("$_n3" == "y" || "$_n3" == "yes") ]]; then
    echo -e "  ${GREEN} ✓ 사전 확인 완료${NC}\n"
    ui_divider thin
    echo ""
    return 0
  fi
  echo -e "${RED}❌ 사전 확인: 세 항목 모두 y(또는 yes)여야 진행 가능합니다.${NC}"
  ui_divider thin
  echo ""
  return 1
}

# =============================================================================
# StorageClass 목록 조회 → 사용자가 선택
# =============================================================================
scen11_select_storageclass() {
  echo -e "  🔍 클러스터에서 사용 중인 StorageClass 목록을 조회합니다..."
  unset STORAGE_CLASS_NAME
  viola_interactive_select_storageclass "full" 0 "" "full"
}

# =============================================================================
# 이미지 경로/태그 확인·override
# =============================================================================
scen11_confirm_image() {
  echo ""
  ui_divider thin
  echo ""
  echo "  🖼  MariaDB 이미지 기본값:"
  echo "     · registry   : $IMAGE_REGISTRY"
  echo "     · repository : $IMAGE_REPOSITORY"
  echo "     · initial tag: $IMAGE_TAG_INITIAL"
  echo "     · upgrade tag: $IMAGE_TAG_UPGRADE"
  echo ""
  read -r -p "  ➜ 이미지 값을 변경하시겠습니까? (y/N): " _ov
  _ov=$(printf "%s" "$_ov" | tr '[:upper:]' '[:lower:]' | sed -e 's/^\s*//' -e 's/\s*$//')
  if [[ "$_ov" == "y" || "$_ov" == "yes" ]]; then
    local _ir _ip _it _iu
    read -r -p "     registry (Enter=$IMAGE_REGISTRY): " _ir
    read -r -p "     repository (Enter=$IMAGE_REPOSITORY): " _ip
    read -r -p "     initial tag (Enter=$IMAGE_TAG_INITIAL): " _it
    read -r -p "     upgrade tag (Enter=$IMAGE_TAG_UPGRADE): " _iu
    export IMAGE_REGISTRY="${_ir:-$IMAGE_REGISTRY}"
    export IMAGE_REPOSITORY="${_ip:-$IMAGE_REPOSITORY}"
    export IMAGE_TAG_INITIAL="${_it:-$IMAGE_TAG_INITIAL}"
    export IMAGE_TAG_UPGRADE="${_iu:-$IMAGE_TAG_UPGRADE}"
  fi
  echo -e "    ✓ $IMAGE_REGISTRY/$IMAGE_REPOSITORY:$IMAGE_TAG_INITIAL → $IMAGE_TAG_UPGRADE\n"
  ui_divider thin
  echo ""
}

# =============================================================================
# StatefulSet PUT (이미지 변경) 공통 함수
# =============================================================================
scen11_put_statefulset_image() {
  local new_tag="$1"
  local step_label="$2"
  export IMAGE_TAG="$new_tag"
  local body
  body=$(envsubst < "$TEMPLATE_DIR/statefulset.json")
  local endpoint="/namespaces/$NAMESPACE/statefulsets/$STATEFULSET_NAME"
  call_api_put_with_parsing "$endpoint" "$body" "$step_label" "STATEFULSET" "$STATEFULSET_NAME"
  return $?
}

# =============================================================================
# StatefulSet GET 응답 요약 (.data.data 또는 .data 기준)
# =============================================================================
scen11_print_statefulset_get_summary() {
  local _b="${1:-}"
  [[ -z "$_b" ]] && return 1
  command -v jq >/dev/null 2>&1 || return 1
  [[ "$(echo "$_b" | jq -r '.success // empty' 2>/dev/null)" != "true" ]] && return 1
  local dd
  dd=$(echo "$_b" | jq -c '.data.data // .data // empty' 2>/dev/null)
  [[ -z "$dd" || "$dd" == "null" ]] && return 1

  echo -e "\n    · StatefulSet 요약:"
  echo "      - name / namespace       : $(echo "$dd" | jq -r '"\(.metadata.name // "-") / \(.metadata.namespace // "-")"')"
  echo "      - serviceName            : $(echo "$dd" | jq -r '.spec.serviceName // "-"')"
  echo "      - image  : $(echo "$dd" | jq -r '.spec.template.spec.containers[0].image // "-"')"
  echo "      - volumeClaim storageClass : $(echo "$dd" | jq -r '.spec.volumeClaimTemplates[0].spec.storageClassName // "-"')"
}

scen11_get_sts_container_image() {
  local body="$1"
  echo "$body" | jq -r '(.data.data.spec.template.spec.containers[0].image // .data.spec.template.spec.containers[0].image // "-")' 2>/dev/null
}

scen11_image_matches_expected_tag() {
  local cur_image="$1"
  local expected_tag="$2"
  [[ "$cur_image" == *"mariadb:${expected_tag}" ]] || [[ "$cur_image" == *"${IMAGE_REPOSITORY}:${expected_tag}" ]]
}

scen11_verify_sts_ready_and_image() {
  local step_name="$1"
  local expected_tag="$2"
  local timeout_sec="${3:-300}"
  local wait_open="${4:-0}"
  local wait_msg="${5:-}"

  if [[ "$wait_open" -gt 0 ]]; then
    vl_log_step_open_wait "$step_name" "$wait_msg" "$wait_open"
  else
    vl_log_step_begin "$step_name"
  fi

  if ! scen11_wait_sts_ready "$step_name" "$timeout_sec"; then
    _s11_finalize_step "$step_name" false "" "StatefulSet Pod Ready 타임아웃"
    return 1
  fi

  _s11_api_get "/namespaces/$NAMESPACE/statefulsets/$STATEFULSET_NAME" "$step_name - 이미지 확인"
  local cur_tag
  cur_tag=$(scen11_get_sts_container_image "$S11_GET_BODY")
  echo -e "\n >> current image     : $cur_tag"

  if scen11_image_matches_expected_tag "$cur_tag" "$expected_tag"; then
    _s11_finalize_step "$step_name" true "$S11_GET_HTTP" ""
    return 0
  fi
  local err_msg="예상 이미지(mariadb:${expected_tag} 또는 ${IMAGE_REPOSITORY}:${expected_tag})와 실제 불일치: $cur_tag"
  _s11_finalize_step "$step_name" false "$S11_GET_HTTP" "$err_msg"
  return 1
}

# =============================================================================
# StatefulSet Pod Ready 대기 (status.readyReplicas >= 1)
# =============================================================================
scen11_wait_sts_ready() {
  local label="$1"
  local timeout_sec="${2:-240}"
  local interval=15
  local elapsed=0
  local ready=false
  vl_log_wait "StatefulSet Ready 대기 (최대 ${timeout_sec}s)"
  while (( elapsed < timeout_sec )); do
    local gresp gbody ready_cnt desired
    gresp=$(api_get_with_status "/namespaces/$NAMESPACE/statefulsets/$STATEFULSET_NAME" "$label - 상태 조회")
    parse_api_response "$gresp"
    gbody="$API_PARSE_RESPONSE_BODY"
    ready_cnt=$(echo "$gbody" | jq -r '.data.data.status.readyReplicas // .data.status.readyReplicas // 0' 2>/dev/null)
    desired=$(echo "$gbody" | jq -r '.data.data.spec.replicas // .data.spec.replicas // 1' 2>/dev/null)
    local cur_tag
    cur_tag=$(scen11_get_sts_container_image "$gbody")
    echo "     · readyReplicas=${ready_cnt}/${desired}, image=${cur_tag} (elapsed=${elapsed}s)"
    if [[ "$ready_cnt" =~ ^[0-9]+$ ]] && (( ready_cnt >= desired )); then
      scen11_print_statefulset_get_summary "$gbody" || true
      ready=true
      break
    fi
    sleep "$interval"
    elapsed=$((elapsed + interval))
  done
  [[ "$ready" == true ]] && return 0 || return 1
}

# =============================================================================
# Job 완료 대기 (GET 반복)
# =============================================================================
scen11_wait_job_succeeded() {
  local label="$1"
  local job_name="$2"
  local timeout_sec="${3:-300}"
  local interval="${4:-10}"
  local elapsed=0
  S11_JOB_GET_HTTP=""
  while (( elapsed < timeout_sec )); do
    local gresp gbody gcode
    gresp=$(api_get_with_status "/namespaces/$NAMESPACE/jobs/$job_name" "$label")
    parse_api_response "$gresp"
    gcode="$API_PARSE_HTTP_CODE"
    gbody="$API_PARSE_RESPONSE_BODY"
    if _s11_response_ok "$gcode" "$gbody"; then
      S11_JOB_GET_HTTP="$gcode"
      local cond_complete succeeded_cnt failed_cond
      cond_complete=$(printf "%s" "$gbody" | jq -r '(.data.data.status.conditions[]? | select((.type|ascii_downcase)=="complete") | .status | ascii_downcase) // "false"' 2>/dev/null)
      succeeded_cnt=$(printf "%s" "$gbody" | jq -r '(.data.data.status.succeeded // 0)' 2>/dev/null)
      failed_cond=$(printf "%s" "$gbody" | jq -r '(.data.data.status.conditions[]? | select((.type|ascii_downcase)=="failed") | .status | ascii_downcase) // "false"' 2>/dev/null)
      if [[ "$failed_cond" == "true" ]]; then
        echo "   ❌ Job Failed 조건 (label=$label)"
        return 1
      fi
      if [[ "$cond_complete" == "true" || ${succeeded_cnt:-0} -ge 1 ]]; then
        echo "   ✓ Job 완료 (succeeded=${succeeded_cnt}, complete=${cond_complete}, ${elapsed}s 경과)"
        return 0
      fi
    fi
    vl_log_wait "Job 대기 중... (${elapsed}s / ${timeout_sec}s)"
    sleep "$interval"
    elapsed=$((elapsed + interval))
  done
  echo "   ❌ Job 완료 타임아웃 (${timeout_sec}s)"
  return 1
}

# =============================================================================
# 업그레이드·롤백 공통 (PUT → Ready·이미지 확인 → 선택적 SQL Job)
# =============================================================================
scen11_image_change_stage() {
  local phase_header="$1"
  local put_step="$2"
  local target_tag="$3"
  local verify_step="$4"
  local include_sql_job="${5:-0}"
  local sql_post_step="${6:-}"
  local sql_wait_step="${7:-}"

  vl_log_phase_header "$phase_header"
  local stage_ok=true
  echo ""

  ((step_count++))
  if ! _s11_do_put_sts_image "$put_step" "$target_tag"; then
    stage_ok=false
  fi
  echo ""

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    if ! scen11_verify_sts_ready_and_image "$verify_step" "$target_tag" 360 30 "Pod 재시작 및 이미지 Pull 대기..."; then
      stage_ok=false
    fi
  fi

  if [[ "$include_sql_job" == 1 && "$stage_ok" == true ]]; then
    ((step_count++))
    local job_body
    job_body=$(envsubst < "$TEMPLATE_DIR/job_sql_post_upgrade.json")
    if ! _s11_do_post "$sql_post_step" "/namespaces/$NAMESPACE/jobs" "$job_body" "SQL_CHECK_JOB" "$SQL_CHECK_JOB_NAME"; then
      stage_ok=false
    fi
    echo ""
  fi

  if [[ "$include_sql_job" == 1 && "$stage_ok" == true ]]; then
    ((step_count++))
    vl_log_step_begin "$sql_wait_step"
    if scen11_wait_job_succeeded "$sql_wait_step" "$SQL_CHECK_JOB_NAME" 300 10; then
      _s11_finalize_step "$sql_wait_step" true "${S11_JOB_GET_HTTP:-200}" ""
    else
      _s11_finalize_step "$sql_wait_step" false "" "SQL 검증 Job 미완료 또는 Failed"
      stage_ok=false
    fi
  fi

  echo ""
  if [[ "$stage_ok" == true ]]; then
    return 0
  fi
  return 1
}

_s11_print_secret_data() {
  local body="$1"
  echo "  📥 GET 성공 -> Secret 확인 완료"
  echo "    🔐 Secret Data:"
  if command -v jq >/dev/null 2>&1; then
    while IFS=$'\t' read -r skey sval; do
      [[ -z "$skey" || "$skey" == "null" ]] && continue
      local dec
      dec=$(printf '%s' "$sval" | base64 --decode 2>/dev/null || printf '%s' "$sval" | base64 -d 2>/dev/null || true)
      [[ -z "$dec" ]] && dec="(decode 실패)"
      echo "      ✅ \"$skey\": \"$sval\" (decoded: $dec)"
    done < <(echo "$body" | jq -r '(.data.data.data // .data.data // {}) | to_entries[] | "\(.key)\t\(.value)"' 2>/dev/null)
  else
    echo "      (jq 미설치 — Secret Data 상세 생략)"
  fi
}

_s11_print_configmap_summary() {
  local body="$1"
  echo "  📥 GET 성공 -> ConfigMap 확인 완료"
  local cm_name
  cm_name=$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // "-"' 2>/dev/null)
  echo "    - metadata.name : $cm_name"
  echo "    - data keys     : $(echo "$body" | jq -c '(.data.data.data // .data.data // {}) | keys' 2>/dev/null)"
}

_s11_print_service_summary() {
  local body="$1"
  echo "   - name              : $(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // "-"')"
  echo "   - type              : $(echo "$body" | jq -r '.data.data.spec.type // .data.spec.type // "-"')"
  echo "   - clusterIP         : $(echo "$body" | jq -r '.data.data.spec.clusterIP // .data.spec.clusterIP // "-"')"
  echo "   - ports             : $(echo "$body" | jq -r '[(.data.data.spec.ports // .data.spec.ports // [])[] | "\(.name)/\(.port)/\(.protocol)"] | join(", ")')"
}

_s11_print_storageclass_reverify() {
  local body="$1"
  echo "  · 3-1 StorageClass GET 요약 (재검증):"
  print_storageclass_details_from_body "$body" "full"
}

# =============================================================================
# Scenario 11 Main
# =============================================================================
scenario_11_csi_mariadb_create() {
  local scenario_name="11. 고객사 CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백"
  start_scenario_common "$scenario_name" "scenario_11_create" "create"
  start_create_scenario_resources "$scenario_name" "bqa-s11"

  viola_tc_report_begin scenario_11 || return $?

  # STORAGE_CLASS_NAME: scen11_1 → scen11_select_storageclass 에서 목록 선택.
  unset STORAGE_CLASS_NAME
  export SECRET_NAME="$resource_prefix-mariadb-auth"
  export CONFIGMAP_NAME="$resource_prefix-mariadb-persist-cm"
  export SERVICE_HEADLESS_NAME="$resource_prefix-mariadb-headless"
  export SERVICE_NAME="$resource_prefix-mariadb-primary"
  export STATEFULSET_NAME="$resource_prefix-mariadb"
  export SQL_CHECK_JOB_NAME="$resource_prefix-mariadb-sql-post-upgrade"

  export IMAGE_REGISTRY="${IMAGE_A%%/*}"
  export IMAGE_REPOSITORY="library/mariadb"
  export IMAGE_TAG_INITIAL="11.8.2-debian-12-r5"
  export IMAGE_TAG_UPGRADE="11.8.3-debian-12-r0"

  export DB_ROOT_PASSWORD="bqa"
  export DB_DATABASE="bqa_test_db"
  export DB_USER="bqa"
  export DB_PASSWORD="bqa"

  export MYSQL_PORT="3306"
  export PVC_STORAGE_SIZE="5Gi"

  save_resource_id "SECRET" "$SECRET_NAME"
  save_resource_id "CONFIGMAP" "$CONFIGMAP_NAME"
  save_resource_id "SERVICE_1" "$SERVICE_HEADLESS_NAME"
  save_resource_id "SERVICE_2" "$SERVICE_NAME"
  save_resource_id "STATEFULSET" "$STATEFULSET_NAME"
  save_resource_id "SQL_CHECK_JOB" "$SQL_CHECK_JOB_NAME"

  if ! scenario_11_confirm_prereq; then
    end_scenario_timer "$scenario_name" >/dev/null
    viola_tc_report_finish
    finish_scenario_with_logging "$scenario_name" 0 0
    return 1
  fi

  scen11_confirm_image

  local major_total=0 major_ok=0

  major_total=$((major_total+1))
  if scen11_1; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  major_total=$((major_total+1))
  if scen11_2; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  major_total=$((major_total+1))
  if scen11_3; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  major_total=$((major_total+1))
  if scen11_4; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  major_total=$((major_total+1))
  if scen11_5; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  major_total=$((major_total+1))
  if scen11_7; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  major_total=$((major_total+1))
  if scen11_8; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  local total_stages=$major_total
  local failure_stages=$((total_stages - major_ok))
  local scenario_duration=$(end_scenario_timer "$scenario_name")

  echo ""
  ui_divider thin "${VL_LOG_PHASE_DIVIDER_WIDTH:-100}"
  echo "✅ 생성된 리소스들:"
  echo "  - STORAGE_CLASS_NAME    : $STORAGE_CLASS_NAME"
  echo "  - SECRET_NAME           : $SECRET_NAME"
  echo "  - CONFIGMAP_NAME        : $CONFIGMAP_NAME"
  echo "  - SERVICE_HEADLESS_NAME : $SERVICE_HEADLESS_NAME "
  echo "  - SERVICE_NAME          : $SERVICE_NAME "
  echo "  - STATEFULSET_NAME      : $STATEFULSET_NAME"
  echo "  - SQL_CHECK_JOB_NAME    : $SQL_CHECK_JOB_NAME "
  echo ""
  ui_divider thin "${VL_LOG_PHASE_DIVIDER_WIDTH:-100}"

  print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$major_ok" "$failure_stages"

  local _success=0
  [[ $failure_stages -eq 0 ]] && _success=1

  viola_tc_report_finish
  finish_scenario_with_logging "$scenario_name" "$_success" 0
}

# =============================================================================
# Stage 1: INT-VLA-113 사전 환경 확인 + StorageClass 목록 선택
# =============================================================================
scen11_1(){
  vl_log_phase_header "1.(INT-VLA-113) 고객사 csi storageclass 설치 확인 - 환경 준비"
  local stage_ok=true

  ((step_count++))
  local step_name="1-1. [AT-VLA-S11-002][AT-VLA-S11-003] 고객사 csi storageclass 설치 확인 - 환경 준비"
  vl_log_step_begin "$step_name"

  if scen11_select_storageclass; then
    _s11_finalize_step "$step_name" true "200" ""
  else
    stage_ok=false
    _s11_finalize_step "$step_name" false "" "고객사 csi storageclass 설치 확인 실패 (scen11_select_storageclass fail)"
  fi

  echo ""
  if [[ "$stage_ok" == true ]]; then
    if [[ -n "${STORAGE_CLASS_NAME:-}" ]]; then
      save_resource_id "STORAGE_CLASS" "$STORAGE_CLASS_NAME"
    fi
    vl_log_phase_pass "1" "고객사 csi storageclass 설치 확인 - 환경 준비"
    return 0
  fi
  vl_log_phase_fail "1" "고객사 csi storageclass 설치 확인 - 환경 준비 실패"
  return 1
}

# =============================================================================
# Stage 2: INT-VLA-114 Mariadb Secret 생성
# =============================================================================
scen11_2(){
  vl_log_phase_header "2.(INT-VLA-114) Mariadb를 위한 secret 생성"
  local stage_ok=true
  echo ""

  ((step_count++))
  local step_name="2-1. [AT-VLA-S11-004] Secret 생성 (POST)"
  local body
  body=$(envsubst < "$TEMPLATE_DIR/secret.json")
  if ! _s11_do_post "$step_name" "/namespaces/$NAMESPACE/secrets" "$body" "SECRET" "$SECRET_NAME"; then
    stage_ok=false
  fi
  echo ""

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    step_name="2-2. [AT-VLA-S11-005] Secret 확인 (GET)"
    vl_log_step_open_wait "$step_name" "Secret 확인 대기 중..." 0
    _s11_api_get "/namespaces/$NAMESPACE/secrets/$SECRET_NAME" "$step_name"
    if _s11_response_ok "$S11_GET_HTTP" "$S11_GET_BODY"; then
      _s11_print_secret_data "$S11_GET_BODY"
      _s11_finalize_step "$step_name" true "$S11_GET_HTTP" ""
    else
      stage_ok=false
      _s11_finalize_step "$step_name" false "$S11_GET_HTTP" "$S11_GET_BODY"
    fi
  fi

  echo ""
  if [[ "$stage_ok" == true ]]; then
    vl_log_phase_pass "2" "Mariadb를 위한 secret 생성"
    return 0
  fi
  vl_log_phase_fail "2" "Mariadb를 위한 secret 생성 실패"
  return 1
}

# =============================================================================
# Stage 3: (INT-VLA-115) — API POST 생성 생략, GET 재검증만
# =============================================================================
scen11_3(){
  vl_log_phase_header "3.(INT-VLA-115) 고객사에서 사용하는 csi 기반 storageclass 생성"
  echo -e "  >> ℹ️  API POST 생성은 생략합니다. (INT-VLA-113)에서 선택한 StorageClass($STORAGE_CLASS_NAME)를 GET으로 확인합니다.\n"
  local stage_ok=true

  if [[ -z "${STORAGE_CLASS_NAME:-}" ]]; then
    echo "  ❌ STORAGE_CLASS_NAME 이 비어 있습니다."
    return 1
  fi

  ((step_count++))
  local step_name="3-1. [AT-VLA-S11-006] 사전 생성 StorageClass 확인 (GET): $STORAGE_CLASS_NAME"
  if ! _s11_do_get_verify "$step_name" "/storage-class/$STORAGE_CLASS_NAME" "_s11_print_storageclass_reverify"; then
    stage_ok=false
  fi
  echo ""

  if [[ "$stage_ok" == true ]]; then
    vl_log_phase_pass "3" "사전 생성 StorageClass 확인"
    return 0
  fi
  vl_log_phase_fail "3" "StorageClass 확인 실패"
  return 1
}

# =============================================================================
# Stage 4: INT-VLA-116 MariaDB Service 생성 (Headless + ClusterIP 2종)
# =============================================================================
scen11_4_create_single_service(){
  local step_label="$1"
  local template_file="$2"
  local svc_name="$3"
  local resource_key="${4:-SERVICE}"
  local body
  body=$(envsubst < "$TEMPLATE_DIR/$template_file")
  _s11_do_post "$step_label" "/namespaces/$NAMESPACE/services" "$body" "$resource_key" "$svc_name"
}

scen11_4_get_single_service(){
  local step_label="$1"
  local svc_name="$2"
  _s11_do_get_verify "$step_label" "/namespaces/$NAMESPACE/services/$svc_name" "_s11_print_service_summary"
}

scen11_4(){
  vl_log_phase_header "4.(INT-VLA-116) MariaDB StatefulSet 배포/초기 접속 검증1 - service 생성"
  local stage_ok=true
  echo ""

  ((step_count++))
  if ! scen11_4_create_single_service "4-1. [AT-VLA-S11-007] Headless Service 생성 (POST): $SERVICE_HEADLESS_NAME" "service_headless.json" "$SERVICE_HEADLESS_NAME" "SERVICE_1"; then
    stage_ok=false
  fi
  echo ""

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    if ! scen11_4_get_single_service "4-2. [AT-VLA-S11-008] Headless Service 확인 (GET): $SERVICE_HEADLESS_NAME" "$SERVICE_HEADLESS_NAME"; then
      stage_ok=false
    fi
    echo ""
  fi

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    if ! scen11_4_create_single_service "4-3. [AT-VLA-S11-009] ClusterIP Service 생성 (POST): $SERVICE_NAME" "service.json" "$SERVICE_NAME" "SERVICE_2"; then
      stage_ok=false
    fi
    echo ""
  fi

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    if ! scen11_4_get_single_service "4-4. [AT-VLA-S11-010] ClusterIP Service 확인 (GET): $SERVICE_NAME" "$SERVICE_NAME"; then
      stage_ok=false
    fi
    echo ""
  fi

  if [[ "$stage_ok" == true ]]; then
    vl_log_phase_pass "4" "MariaDB StatefulSet 배포/초기 접속 검증1 - service 생성"
    return 0
  fi
  vl_log_phase_fail "4" "MariaDB StatefulSet 배포/초기 접속 검증1 - service 생성 실패"
  return 1
}

# =============================================================================
# Stage 5: ConfigMap(5-1·5-2) + StatefulSet(5-3·5-4)
# =============================================================================
scen11_5(){
  vl_log_phase_header "5.(INT-VLA-117) MariaDB StatefulSet 배포/초기 접속 검증2 - statefulset 생성"
  local stage_ok=true
  echo ""

  ((step_count++))
  local step_name="5-1. [AT-VLA-S11-011] 데이터 지속성 검증용 ConfigMap 생성 (POST)"
  local body
  body=$(envsubst < "$TEMPLATE_DIR/configmap.json")
  if ! _s11_do_post "$step_name" "/namespaces/$NAMESPACE/configmaps" "$body" "CONFIGMAP" "$CONFIGMAP_NAME"; then
    stage_ok=false
  fi
  echo ""

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    step_name="5-2. [AT-VLA-S11-012] ConfigMap 확인 (GET)"
    vl_log_step_open_wait "$step_name" "ConfigMap 확인 대기 중..." 0
    _s11_api_get "/namespaces/$NAMESPACE/configmaps/$CONFIGMAP_NAME" "$step_name"
    if _s11_response_ok "$S11_GET_HTTP" "$S11_GET_BODY"; then
      _s11_print_configmap_summary "$S11_GET_BODY"
      _s11_finalize_step "$step_name" true "$S11_GET_HTTP" ""
    else
      stage_ok=false
      _s11_finalize_step "$step_name" false "$S11_GET_HTTP" "$S11_GET_BODY"
    fi
    echo ""
  fi

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    step_name="5-3. [AT-VLA-S11-013] StatefulSet 생성 (POST, tag=$IMAGE_TAG_INITIAL)"
    export IMAGE_TAG="$IMAGE_TAG_INITIAL"
    body=$(envsubst < "$TEMPLATE_DIR/statefulset.json")
    if ! _s11_do_post "$step_name" "/namespaces/$NAMESPACE/statefulsets" "$body" "STATEFULSET" "$STATEFULSET_NAME"; then
      stage_ok=false
    fi
    echo ""
  fi

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    step_name="5-4. [AT-VLA-S11-014] StatefulSet Pod Ready 대기 및 확인 (GET)"
    if ! scen11_verify_sts_ready_and_image "$step_name" "$IMAGE_TAG_INITIAL" 300; then
      stage_ok=false
    fi
  fi

  echo ""
  if [[ "$stage_ok" == true ]]; then
    vl_log_phase_pass "5" "MariaDB StatefulSet 배포/초기 접속 검증2 - statefulset 생성 완료"
    return 0
  fi
  vl_log_phase_fail "5" "MariaDB StatefulSet 배포/초기 접속 검증2 - statefulset 생성 실패"
  return 1
}

# =============================================================================
# Stage 6: INT-VLA-119 MariaDB 이미지 업그레이드
# =============================================================================
scen11_7(){
  local ok=0
  if scen11_image_change_stage \
    "6.(INT-VLA-119) MariaDB 이미지 업그레이드 ($IMAGE_TAG_INITIAL -> $IMAGE_TAG_UPGRADE)" \
    "6-1. [AT-VLA-S11-016] StatefulSet 이미지 업그레이드 (PUT, tag=$IMAGE_TAG_UPGRADE)" \
    "$IMAGE_TAG_UPGRADE" \
    "6-2. [AT-VLA-S11-017] 업그레이드 후 StatefulSet Ready 및 이미지 확인 (GET)" \
    1 \
    "6-3. [AT-VLA-S11-018] Job을 통한 신규 data 생성 (POST)" \
    "6-4. [AT-VLA-S11-019] SQL Job 완료 확인 (GET)"; then
    ok=1
  fi
  if [[ "$ok" -eq 1 ]]; then
    vl_log_phase_pass "6" "MariaDB 이미지 업그레이드"
    return 0
  fi
  vl_log_phase_fail "6" "MariaDB 이미지 업그레이드 실패"
  return 1
}

# =============================================================================
# Stage 7: INT-VLA-120 이미지 원복 (PUT, initial tag)
# =============================================================================
scen11_8(){
  local ok=0
  if scen11_image_change_stage \
    "7.(INT-VLA-120) MariaDB 이미지 원복 ($IMAGE_TAG_UPGRADE -> $IMAGE_TAG_INITIAL)" \
    "7-1. [AT-VLA-S11-021] StatefulSet 이미지 원복 (PUT, tag=$IMAGE_TAG_INITIAL)" \
    "$IMAGE_TAG_INITIAL" \
    "7-2. [AT-VLA-S11-022] 원복 후 StatefulSet Ready 및 이미지 확인 (GET)"; then
    ok=1
  fi
  if [[ "$ok" -eq 1 ]]; then
    vl_log_phase_pass "7" "MariaDB 이미지 원복"
    return 0
  fi
  vl_log_phase_fail "7" "MariaDB 이미지 원복 실패"
  return 1
}
