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
# StorageClass 목록 조회 → 사용자가 선택 → server/share 추출
# =============================================================================
scen11_select_storageclass() {
  echo -e "  🔍 클러스터에서 사용 중인 StorageClass 목록을 조회합니다..."
  local list_resp
  list_resp=$(api_get_with_status "/multi-cluster/storage-class" "StorageClass 목록 조회")
  parse_api_response "$list_resp"
  local lcode="$API_PARSE_HTTP_CODE"
  local lbody="$API_PARSE_RESPONSE_BODY"
  local lok
  lok=$(echo "$lbody" | jq -r '.success // empty' 2>/dev/null)

  if [[ "$lcode" =~ ^(200|201|202)$ && "$lok" == "true" ]]; then
    local names_tsv
    names_tsv=$(echo "$lbody" | jq -r '
      (.data // [])
      | to_entries[]
      | [(.key|tostring), (.value.name // "-"), (.value.provisioner // "-"), (.value.clusterName // "-"), (.value.reclaimPolicy // "-"), (.value.volumeBindingMode // "-")]
      | @tsv' 2>/dev/null)

    if [[ -n "$names_tsv" ]]; then
      echo ""
      echo "  📋 StorageClass 목록 (API 응답 전체):"
      printf "     %-3s  %-32s  %-24s  %-16s  %-10s  %-12s\n" "#" "NAME" "PROVISIONER" "CLUSTER" "RECLAIM" "BINDING"
      printf "     %-3s  %-32s  %-24s  %-16s  %-10s  %-12s\n" "---" "--------------------------------" "------------------------" "----------------" "----------" "------------"
      local idx=0
      local -a sc_names=()
      while IFS=$'\t' read -r i n p c r v; do
        sc_names+=("$n")
        printf "     %-3s  %-32s  %-24s  %-16s  %-10s  %-12s\n" "$((i+1))" "$n" "$p" "$c" "$r" "$v"
        idx=$((idx+1))
      done <<< "$names_tsv"
      echo ""
      read -r -p "  ➜ 참조할 StorageClass 번호 선택 (1-$idx): " _sel
      echo ""
      if [[ "$_sel" =~ ^[0-9]+$ ]] && (( _sel >= 1 && _sel <= idx )); then
        local sel_name="${sc_names[$((_sel-1))]}"
        export STORAGE_CLASS_NAME="$sel_name"
        echo "  🔍 선택된 StorageClass '$sel_name'의 상세 정보 조회..."
        local detail
        detail=$(api_get_with_status "/storage-class/$sel_name" "StorageClass 상세 조회")
        parse_api_response "$detail"
        local dbody="$API_PARSE_RESPONSE_BODY"
        local dcode dok
        dcode="$API_PARSE_HTTP_CODE"
        dok=$(echo "$dbody" | jq -r '.success // empty' 2>/dev/null)
        if [[ "$dcode" =~ ^(200|201|202)$ && "$dok" == "true" ]]; then
          print_storageclass_details_from_body "$dbody" "full"
        else
          echo "    ⚠️  StorageClass 상세 GET 실패 또는 success 아님 (HTTP $dcode)"
        fi
      fi
    else
      echo "  ⚠️  StorageClass 목록이 비어 있습니다 (.data 없음)."
    fi
  else
    echo "  ⚠️  StorageClass 목록 조회 실패 (HTTP $lcode)"
  fi

  echo ""
  if [[ -n "${STORAGE_CLASS_NAME:-}" ]]; then
    #echo -e "  ${GREEN}✓ storageclass 조회 완료${NC}\n"
    return 0
  fi
  #echo -e "  ${RED}❌ storageclass 조회 실패 (STORAGE_CLASS_NAME 미확보)${NC}\n"
  return 1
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
# — scen11_wait_sts_ready 등에서 response body 정리 출력용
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
    cur_tag=$(echo "$gbody" | jq -r '(.data.data.spec.template.spec.containers[0].image // .data.spec.template.spec.containers[0].image // "-")' 2>/dev/null)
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
# Job 완료 대기 (GET 반복) — 인자: 단계 라벨, Job 이름, 타임아웃(초), 간격(초)
# =============================================================================
scen11_wait_job_succeeded() {
  local label="$1"
  local job_name="$2"
  local timeout_sec="${3:-300}"
  local interval="${4:-10}"
  local elapsed=0
  while (( elapsed < timeout_sec )); do
    local gresp gbody gcode gok
    gresp=$(api_get_with_status "/namespaces/$NAMESPACE/jobs/$job_name" "$label")
    parse_api_response "$gresp"
    gcode="$API_PARSE_HTTP_CODE"
    gbody="$API_PARSE_RESPONSE_BODY"
    gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)
    if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" ]]; then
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
# Scenario 11 Main
# =============================================================================
scenario_11_csi_mariadb_create() {
  local scenario_name="11. 고객사 CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백"
  start_scenario_common "$scenario_name" "scenario_11_create" "create"
  start_create_scenario_resources "$scenario_name" "bqa-s11"

  if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
    tc_report_init scenario_11
    {
      echo "export VIOLA_TC_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
      echo "export VIOLA_S11_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
      echo "export TC_REPORT_RUN_DIR=\"$TC_REPORT_RUN_DIR\""
      echo "export VIOLA_TC_REPORT_ENVIRONMENT=$(printf '%q' "${TC_REPORT_ENVIRONMENT:-내부망}")"
    } >>"$PROJECT_ROOT/config/ids/ids.env"
  fi

  # =============================================================================
  # 공통 변수 설정
  # =============================================================================

  export NAMESPACE="$NAMESPACE"

  # STORAGE_CLASS_NAME: scen11_1 → scen11_select_storageclass 에서 목록 선택. 
  unset STORAGE_CLASS_NAME
  export SECRET_NAME="$resource_prefix-mariadb-auth"
  export CONFIGMAP_NAME="$resource_prefix-mariadb-persist-cm"
  export SERVICE_HEADLESS_NAME="$resource_prefix-mariadb-headless"
  export SERVICE_NAME="$resource_prefix-mariadb-primary"
  export STATEFULSET_NAME="$resource_prefix-mariadb"
  export SQL_CHECK_JOB_NAME="$resource_prefix-mariadb-sql-post-upgrade"

  # MariaDB 이미지 (scen11_confirm_image 에서 사용자 override 가능)
  export IMAGE_REGISTRY="${IMAGE_A%%/*}"
  export IMAGE_REPOSITORY="library/mariadb"
  export IMAGE_TAG_INITIAL="11.8.2-debian-12-r5"
  export IMAGE_TAG_UPGRADE="11.8.3-debian-12-r0"

  # MariaDB 인증값 (Secret stringData 용 고정값)
  export DB_ROOT_PASSWORD="bqa"
  export DB_DATABASE="bqa_test_db"
  export DB_USER="bqa"
  export DB_PASSWORD="bqa"

  # MySQL 포트 및 PVC 요청 크기
  export MYSQL_PORT="3306"
  export PVC_STORAGE_SIZE="5Gi"

  # 삭제 시나리오·post 스크립트용 ids.env (STORAGE_CLASS_NAME은 1단계 선택 후 기록)
  save_resource_id "SECRET" "$SECRET_NAME"
  save_resource_id "CONFIGMAP" "$CONFIGMAP_NAME"
  save_resource_id "SERVICE_1" "$SERVICE_HEADLESS_NAME"
  save_resource_id "SERVICE_2" "$SERVICE_NAME"
  save_resource_id "STATEFULSET" "$STATEFULSET_NAME"
  save_resource_id "SQL_CHECK_JOB" "$SQL_CHECK_JOB_NAME"

  if ! scenario_11_confirm_prereq; then
    end_scenario_timer "$scenario_name" >/dev/null
    if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F tc_report_write_final >/dev/null 2>&1; then
      if tc_report_write_final; then
        echo -e "\n ${CYAN}📊 TC 리포트 디렉터리: $TC_REPORT_RUN_DIR${NC}"
        echo -e "${CYAN}   · $(basename "$TC_REPORT_API_CSV") / $(basename "$TC_REPORT_POST_CSV") / $(basename "$TC_REPORT_FINAL_CSV")${NC} \n"
      fi
    fi
    finish_scenario_with_logging "$scenario_name" 0 0
    return 1
  fi

  # 이미지 override 여부 확인
  scen11_confirm_image

  local major_total=0 major_ok=0

  # --- Stage 1: INT-VLA-113 사전 환경 확인
  major_total=$((major_total+1))
  if scen11_1; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  # --- Stage 2: INT-VLA-114 Secret 생성
  major_total=$((major_total+1))
  if scen11_2; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  # --- Stage 3: (INT-VLA-115) 사전 생성 고객사 CSI StorageClass 확인 (API POST 생성은 생략)
  major_total=$((major_total+1))
  if scen11_3; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  # --- Stage 4: INT-VLA-116 Headless Service 생성
  major_total=$((major_total+1))
  if scen11_4; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  # --- Stage 5: 5-1~5-4 → AT-VLA-S11-011 ~ AT-VLA-S11-014 (s11_auto_mat.tsv)
  major_total=$((major_total+1))
  if scen11_5; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  # --- Stage 6: INT-VLA-119 이미지 업그레이드 (PUT)
  major_total=$((major_total+1))
  if scen11_7; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  # --- Stage 7: INT-VLA-120 이미지 원복 (PUT)
  major_total=$((major_total+1))
  if scen11_8; then major_ok=$((major_ok+1)); fi
    vl_log_phase_sep

  # =============================================================================
  # 시나리오 종료 및 요약
  # =============================================================================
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

  if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
    if declare -F tc_report_write_final >/dev/null 2>&1 && tc_report_write_final; then
      echo -e "\n ${CYAN}📊 TC 리포트 디렉터리: $TC_REPORT_RUN_DIR${NC}"
      echo -e "${CYAN}   · $(basename "$TC_REPORT_API_CSV") / $(basename "$TC_REPORT_POST_CSV") / $(basename "$TC_REPORT_FINAL_CSV")${NC} \n"
    fi
  fi
  finish_scenario_with_logging "$scenario_name" "$_success" 0
}

# =============================================================================
# Stage 1: INT-VLA-113 사전 환경 확인 + NFS StorageClass 목록 선택
# =============================================================================
scen11_1(){
  vl_log_phase_header "1.(INT-VLA-113) 고객사 csi storageclass 설치 확인 - 환경 준비"
  local stage_ok=true

  ((step_count++))
  local step_name="1-1. [AT-VLA-S11-002][AT-VLA-S11-003] 고객사 csi storageclass 설치 확인 - 환경 준비"
  vl_log_step_begin "$step_name"

  if scen11_select_storageclass; then
    ((success_count++))
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_pass "$step_name"
  else
    ((failure_count++))
    stage_ok=false
    local err_msg="고객사 csi storageclass 설치 확인 실패 (scen11_select_storageclass fail)"
    record_failure "$step_name" "" "$err_msg"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "" "$err_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_fail "$step_name" "" "$err_msg"
  fi

  echo ""
  if [[ "$stage_ok" == true ]]; then
    if [[ -n "${STORAGE_CLASS_NAME:-}" ]]; then
      save_resource_id "STORAGE_CLASS" "$STORAGE_CLASS_NAME"
    fi
    vl_log_phase_pass "1" "고객사 csi storageclass 설치 확인 - 환경 준비"
    return 0
  else
    vl_log_phase_fail "1" "고객사 csi storageclass 설치 확인 - 환경 준비 실패"
    return 1
  fi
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
  vl_log_step_begin "$step_name"

  local body
  body=$(envsubst < "$TEMPLATE_DIR/secret.json")
  if call_api_post_with_parsing "/namespaces/$NAMESPACE/secrets" "$body" "$step_name" "SECRET" "$SECRET_NAME"; then
    ((success_count++))
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_pass "$step_name"
  else
    ((failure_count++))
    stage_ok=false
    record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_fail "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
  fi
  echo ""

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    local step_name="2-2. [AT-VLA-S11-005] Secret 확인 (GET)"
    vl_log_step_open_wait "$step_name" "Secret 확인 대기 중..." 0
    local gresp gbody gcode gok
    gresp=$(api_get_with_status "/namespaces/$NAMESPACE/secrets/$SECRET_NAME" "$step_name")
    parse_api_response "$gresp"
    gcode="$API_PARSE_HTTP_CODE"
    gbody="$API_PARSE_RESPONSE_BODY"
    gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)
    if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" ]]; then
      echo "  📥 GET 성공 -> Secret 확인 완료"
      echo "    🔐 Secret Data:"
      if command -v jq >/dev/null 2>&1; then
        while IFS=$'\t' read -r skey sval; do
          [[ -z "$skey" || "$skey" == "null" ]] && continue
          local dec
          dec=$(printf '%s' "$sval" | base64 --decode 2>/dev/null || printf '%s' "$sval" | base64 -d 2>/dev/null || true)
          [[ -z "$dec" ]] && dec="(decode 실패)"
          echo "      ✅ \"$skey\": \"$sval\" (decoded: $dec)"
        done < <(echo "$gbody" | jq -r '(.data.data.data // .data.data // {}) | to_entries[] | "\(.key)\t\(.value)"' 2>/dev/null)
      else
        echo "      (jq 미설치 — Secret Data 상세 생략)"
      fi
      ((success_count++))
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$gcode" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_pass "$step_name"
    else
      ((failure_count++))
      stage_ok=false
      record_failure "$step_name" "$gcode" "$gbody"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "$gbody" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_fail "$step_name" "$gcode" "$gbody"
    fi
  fi

  echo ""
  if [[ "$stage_ok" == true ]]; then
    vl_log_phase_pass "2" "Mariadb를 위한 secret 생성"
    return 0
  else
    vl_log_phase_fail "2" "Mariadb를 위한 secret 생성 실패"
    return 1
  fi
}

# =============================================================================
# Stage 3: (INT-VLA-115) — API로 StorageClass를 새로 만들지 않음(scen11_1에서 고른 이름 사용).
# 사전 생성된 고객사 CSI StorageClass 존재 여부만 GET으로 확인한다 (major_total/major_ok 집계에 포함).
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
  vl_log_step_begin "$step_name"
  local gresp gbody gcode gok
  gresp=$(api_get_with_status "/storage-class/$STORAGE_CLASS_NAME" "$step_name")
  parse_api_response "$gresp"
  gcode="$API_PARSE_HTTP_CODE"
  gbody="$API_PARSE_RESPONSE_BODY"
  gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)
  if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" ]]; then
    echo "  · 3-1 StorageClass GET 요약 (재검증):"
    print_storageclass_details_from_body "$gbody" "full"
    ((success_count++))
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$gcode" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_pass "$step_name"
  else
    ((failure_count++))
    stage_ok=false
    record_failure "$step_name" "$gcode" "$gbody"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "$gbody" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_fail "$step_name" "$gcode" "$gbody"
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
  vl_log_step_begin "$step_label"
  local body
  body=$(envsubst < "$TEMPLATE_DIR/$template_file")
  if call_api_post_with_parsing "/namespaces/$NAMESPACE/services" "$body" "$step_label" "$resource_key" "$svc_name"; then
    ((success_count++))
    record_step_result "$step_label" "true" "$(end_step_timer "$step_label")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_pass "$step_label"
    return 0
  else
    ((failure_count++))
    record_failure "$step_label" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    record_step_result "$step_label" "false" "$(end_step_timer "$step_label")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_fail "$step_label" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    return 1
  fi
}

scen11_4_get_single_service(){
  local step_label="$1"
  local svc_name="$2"
  vl_log_step_begin "$step_label"
  local gresp gbody gcode gok
  gresp=$(api_get_with_status "/namespaces/$NAMESPACE/services/$svc_name" "$step_label")
  parse_api_response "$gresp"
  gcode="$API_PARSE_HTTP_CODE"
  gbody="$API_PARSE_RESPONSE_BODY"
  gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)
  if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" ]]; then
    echo "   - name              : $(echo "$gbody" | jq -r '.data.data.metadata.name // .data.metadata.name // "-"')"
    echo "   - type              : $(echo "$gbody" | jq -r '.data.data.spec.type // .data.spec.type // "-"')"
    echo "   - clusterIP         : $(echo "$gbody" | jq -r '.data.data.spec.clusterIP // .data.spec.clusterIP // "-"')"
    echo "   - ports             : $(echo "$gbody" | jq -r '[(.data.data.spec.ports // .data.spec.ports // [])[] | "\(.name)/\(.port)/\(.protocol)"] | join(", ")')"
    ((success_count++))
    record_step_result "$step_label" "true" "$(end_step_timer "$step_label")" "$gcode" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_pass "$step_label"
    return 0
  else
    ((failure_count++))
    record_failure "$step_label" "$gcode" "$gbody"
    record_step_result "$step_label" "false" "$(end_step_timer "$step_label")" "$gcode" "$gbody" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_fail "$step_label" "$gcode" "$gbody"
    return 1
  fi
}

scen11_4(){
  vl_log_phase_header "4.(INT-VLA-116) MariaDB StatefulSet 배포/초기 접속 검증1 - service 생성"
  local stage_ok=true
  echo ""

  # 4-1: Headless Service 생성 (ids.env: SERVICE_1_NAME)
  ((step_count++))
  if ! scen11_4_create_single_service "4-1. [AT-VLA-S11-007] Headless Service 생성 (POST): $SERVICE_HEADLESS_NAME" "service_headless.json" "$SERVICE_HEADLESS_NAME" "SERVICE_1"; then
    stage_ok=false
  fi
  echo ""

  # 4-2: Headless Service 확인
  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    if ! scen11_4_get_single_service "4-2. [AT-VLA-S11-008] Headless Service 확인 (GET): $SERVICE_HEADLESS_NAME" "$SERVICE_HEADLESS_NAME"; then
      stage_ok=false
    fi
    echo ""
  fi

  # 4-3: ClusterIP Service 생성 (ids.env: SERVICE_2_NAME)
  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    if ! scen11_4_create_single_service "4-3. [AT-VLA-S11-009] ClusterIP Service 생성 (POST): $SERVICE_NAME" "service.json" "$SERVICE_NAME" "SERVICE_2"; then
      stage_ok=false
    fi
    echo ""
  fi

  # 4-4: ClusterIP Service 확인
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
  else
    vl_log_phase_fail "4" "MariaDB StatefulSet 배포/초기 접속 검증1 - service 생성 실패"
    return 1
  fi
}

# =============================================================================
# Stage 5: ConfigMap(5-1·5-2) + StatefulSet(5-3·5-4) — AT-VLA-S11-011~014 각 단계 1:1
# =============================================================================
scen11_5(){
  vl_log_phase_header "5.(INT-VLA-117) MariaDB StatefulSet 배포/초기 접속 검증2 - statefulset 생성"
  local stage_ok=true
  echo ""

  ((step_count++))
  local step_name="5-1. [AT-VLA-S11-011] 데이터 지속성 검증용 ConfigMap 생성 (POST)"
  vl_log_step_begin "$step_name"

  local body
  body=$(envsubst < "$TEMPLATE_DIR/configmap.json")
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/configmaps" "$body" "$step_name" "CONFIGMAP" "$CONFIGMAP_NAME"; then
      ((success_count++))
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_pass "$step_name"
    else
    ((failure_count++))
    stage_ok=false
    record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_fail "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
  fi
  echo ""

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    local step_name="5-2. [AT-VLA-S11-012] ConfigMap 확인 (GET)"
    vl_log_step_open_wait "$step_name" "ConfigMap 확인 대기 중..." 0
    local gresp gbody gcode gok
    gresp=$(api_get_with_status "/namespaces/$NAMESPACE/configmaps/$CONFIGMAP_NAME" "$step_name")
    parse_api_response "$gresp"
    gcode="$API_PARSE_HTTP_CODE"
    gbody="$API_PARSE_RESPONSE_BODY"
    gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)
    if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" ]]; then
      echo "  📥 GET 성공 -> ConfigMap 확인 완료"
      local cm_name
      cm_name=$(echo "$gbody" | jq -r '.data.data.metadata.name // .data.metadata.name // "-"' 2>/dev/null)
      echo "    - metadata.name : $cm_name"
      echo "    - data keys     : $(echo "$gbody" | jq -c '(.data.data.data // .data.data // {}) | keys' 2>/dev/null)"
      ((success_count++))
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$gcode" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_pass "$step_name"
    else
      ((failure_count++))
      stage_ok=false
      record_failure "$step_name" "$gcode" "$gbody"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "$gbody" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_fail "$step_name" "$gcode" "$gbody"
    fi
    echo ""
  fi

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    local step_name="5-3. [AT-VLA-S11-013] StatefulSet 생성 (POST, tag=$IMAGE_TAG_INITIAL)"
    vl_log_step_begin "$step_name"

    export IMAGE_TAG="$IMAGE_TAG_INITIAL"
    body=$(envsubst < "$TEMPLATE_DIR/statefulset.json")
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/statefulsets" "$body" "$step_name" "STATEFULSET" "$STATEFULSET_NAME"; then
      ((success_count++))
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_pass "$step_name"
    else
      ((failure_count++))
      stage_ok=false
      record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_fail "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    fi
    echo ""
  fi

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    local step_name="5-4. [AT-VLA-S11-014] StatefulSet Pod Ready 대기 및 확인 (GET)"
    vl_log_step_begin "$step_name"
    if scen11_wait_sts_ready "$step_name" 300; then
      local g2resp g2body cur_tag
      g2resp=$(api_get_with_status "/namespaces/$NAMESPACE/statefulsets/$STATEFULSET_NAME" "$step_name - 이미지 확인")
      parse_api_response "$g2resp"
      g2body="$API_PARSE_RESPONSE_BODY"
      cur_tag=$(echo "$g2body" | jq -r '(.data.data.spec.template.spec.containers[0].image // .data.spec.template.spec.containers[0].image // "-")' 2>/dev/null)
      echo -e "\n >> current image     : $cur_tag"
      # 기대: mariadb:11.8.2-debian-12-r5 형태(경로는 레지스트리에 따라 가변) — 태그 + repository/mariadb 쌍으로 검증
      if [[ "$cur_tag" == *"mariadb:$IMAGE_TAG_INITIAL" ]] || [[ "$cur_tag" == *"$IMAGE_REPOSITORY:$IMAGE_TAG_INITIAL" ]]; then
        ((success_count++))
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        vl_log_step_pass "$step_name"
      else
        ((failure_count++))
        stage_ok=false
        local err_msg="예상 이미지(mariadb:$IMAGE_TAG_INITIAL 또는 $IMAGE_REPOSITORY:$IMAGE_TAG_INITIAL)와 실제 불일치: $cur_tag"
        record_failure "$step_name" "" "$err_msg"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "" "$err_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        vl_log_step_fail "$step_name" "" "$err_msg"
      fi
    else
      ((failure_count++))
      stage_ok=false
      local err_msg="StatefulSet Pod Ready 타임아웃"
      record_failure "$step_name" "" "$err_msg"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "" "$err_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_fail "$step_name" "" "$err_msg"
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
# Stage 6: INT-VLA-119 [고객사 csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 7] MariaDB 이미지 업그레이드(예: bitnami-mariadb_11.8.2-debian-12-r5 → bitnami-mariadb_11.8.3-debian-12-r0)
# =============================================================================
scen11_7(){
  vl_log_phase_header "6.(INT-VLA-119) MariaDB 이미지 업그레이드 ($IMAGE_TAG_INITIAL -> $IMAGE_TAG_UPGRADE)"
  local stage_ok=true
  echo ""

  ((step_count++))
  local step_name="6-1. [AT-VLA-S11-016] StatefulSet 이미지 업그레이드 (PUT, tag=$IMAGE_TAG_UPGRADE)"
  vl_log_step_begin "$step_name"

  if scen11_put_statefulset_image "$IMAGE_TAG_UPGRADE" "$step_name"; then
    ((success_count++))
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_pass "$step_name"
  else
    ((failure_count++))
    stage_ok=false
    record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_fail "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
  fi
  echo ""

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    local step_name="6-2. [AT-VLA-S11-017] 업그레이드 후 StatefulSet Ready 및 이미지 확인 (GET)"
    vl_log_step_open_wait "$step_name" "Pod 재시작 및 이미지 Pull 대기..." 30
    if scen11_wait_sts_ready "$step_name" 360; then
      local gresp gbody cur_tag
      gresp=$(api_get_with_status "/namespaces/$NAMESPACE/statefulsets/$STATEFULSET_NAME" "$step_name - 이미지 확인")
      parse_api_response "$gresp"
      gbody="$API_PARSE_RESPONSE_BODY"
      cur_tag=$(echo "$gbody" | jq -r '(.data.data.spec.template.spec.containers[0].image // .data.spec.template.spec.containers[0].image // "-")' 2>/dev/null)
      echo -e "\n >> current image     : $cur_tag"
      if [[ "$cur_tag" == *"$IMAGE_TAG_UPGRADE" ]]; then
        ((success_count++))
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        vl_log_step_pass "$step_name"
      else
        ((failure_count++))
        stage_ok=false
        local err_msg="예상 태그($IMAGE_TAG_UPGRADE)와 실제 이미지($cur_tag) 불일치"
        record_failure "$step_name" "" "$err_msg"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "" "$err_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        vl_log_step_fail "$step_name" "" "$err_msg"
      fi
    else
      ((failure_count++))
      stage_ok=false
      local err_msg="업그레이드 후 Ready 타임아웃"
      record_failure "$step_name" "" "$err_msg"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "" "$err_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_fail "$step_name" "" "$err_msg"
    fi
  fi

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    local step_name="6-3. [AT-VLA-S11-018] Job을 통한 신규 data 생성 (POST)"
    vl_log_step_begin "$step_name"
    local job_body
    job_body=$(envsubst < "$TEMPLATE_DIR/job_sql_post_upgrade.json")
    if call_api_post_with_parsing "/namespaces/$NAMESPACE/jobs" "$job_body" "$step_name" "SQL_CHECK_JOB" "$SQL_CHECK_JOB_NAME"; then
      ((success_count++))
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_pass "$step_name"
    else
      ((failure_count++))
      stage_ok=false
      record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_fail "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    fi
    echo ""
  fi

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    local step_name="6-4. [AT-VLA-S11-019] SQL Job 완료 확인 (GET)"
    vl_log_step_begin "$step_name"
    if scen11_wait_job_succeeded "$step_name" "$SQL_CHECK_JOB_NAME" 300 10; then
      ((success_count++))
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_pass "$step_name"
    else
      ((failure_count++))
      stage_ok=false
      local err_msg="SQL 검증 Job 미완료 또는 Failed"
      record_failure "$step_name" "" "$err_msg"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "" "$err_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_fail "$step_name" "" "$err_msg"
    fi
  fi

  echo ""
  if [[ "$stage_ok" == true ]]; then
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
  vl_log_phase_header "7.(INT-VLA-120) MariaDB 이미지 원복 ($IMAGE_TAG_UPGRADE -> $IMAGE_TAG_INITIAL)"
  local stage_ok=true
  echo ""

  ((step_count++))
  local step_name="7-1. [AT-VLA-S11-021] StatefulSet 이미지 원복 (PUT, tag=$IMAGE_TAG_INITIAL)"
  vl_log_step_begin "$step_name"

  if scen11_put_statefulset_image "$IMAGE_TAG_INITIAL" "$step_name"; then
    ((success_count++))
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_pass "$step_name"
  else
    ((failure_count++))
    stage_ok=false
    record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    vl_log_step_fail "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
  fi
  echo ""

  if [[ "$stage_ok" == true ]]; then
    ((step_count++))
    local step_name="7-2. [AT-VLA-S11-022] 원복 후 StatefulSet Ready 및 이미지 확인 (GET)"
    vl_log_step_open_wait "$step_name" "Pod 재시작 및 이미지 Pull 대기..." 30
    if scen11_wait_sts_ready "$step_name" 360; then
      local gresp gbody cur_tag
      gresp=$(api_get_with_status "/namespaces/$NAMESPACE/statefulsets/$STATEFULSET_NAME" "$step_name - 이미지 확인")
      parse_api_response "$gresp"
      gbody="$API_PARSE_RESPONSE_BODY"
      cur_tag=$(echo "$gbody" | jq -r '(.data.data.spec.template.spec.containers[0].image // .data.spec.template.spec.containers[0].image // "-")' 2>/dev/null)
      echo -e "\n >> current image     : $cur_tag"
      if [[ "$cur_tag" == *"$IMAGE_TAG_INITIAL" ]]; then
        ((success_count++))
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        vl_log_step_pass "$step_name"
      else
        ((failure_count++))
        stage_ok=false
        local err_msg="예상 태그($IMAGE_TAG_INITIAL)와 실제 이미지($cur_tag) 불일치"
        record_failure "$step_name" "" "$err_msg"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "" "$err_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        vl_log_step_fail "$step_name" "" "$err_msg"
      fi
    else
      ((failure_count++))
      stage_ok=false
      local err_msg="원복 후 Ready 타임아웃"
      record_failure "$step_name" "" "$err_msg"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "" "$err_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      vl_log_step_fail "$step_name" "" "$err_msg"
    fi
  fi

  echo ""
  if [[ "$stage_ok" == true ]]; then
    vl_log_phase_pass "7" "MariaDB 이미지 원복"
    return 0
  else
    vl_log_phase_fail "7" "MariaDB 이미지 원복 실패"
    return 1
  fi
}
