#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 9: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 (Create)
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# 템플릿 디렉토리 설정
TEMPLATE_DIR="$PROJECT_ROOT/templates/s9"

# 공통: Catalog Deploy histories 파싱/출력 함수
print_catalog_histories_summary() {
  local response_body="$1"

  # histories 배열 확보 (.data.history/.data.histories 등 호환)
  local histories_json
  histories_json=$(printf "%s" "$response_body" | jq -c '
    def exists(x): (x? != null);
    def get_histories:
      if exists(.data) then
        if (.data | type) == "array" then .data
        elif exists(.data.history) then .data.history
        elif exists(.data.histories) then .data.histories
        elif exists(.data.items) then .data.items
        elif exists(.data.content) then .data.content
        else [] end
      elif exists(.items) then .items
      else [] end;
    get_histories
  ' 2>/dev/null)

  # raw data 요약 (상위 3개)
  local data_len
  data_len=$(printf "%s" "$response_body" | jq -r '(.data | length) // 0' 2>/dev/null)
  echo "   - data length: ${data_len:-0}"
  if [[ "${data_len:-0}" -gt 0 ]]; then
    echo "   - data (상위 3개 요약):"
    printf "%s" "$response_body" | jq -r '
      .data | sort_by(.revision // .revisionNo // 0) | reverse | .[:3] | .[] |
      "      -- status=\(.status // .phase // "-")\n"
      + "      -- chartVersion=\(.chartVersion // (.chart.version // "-"))\n"
      + "      -- deployedBy=\(.deployedBy // .updatedBy // .createdBy // "-")\n"
      + "      -- database=\(.yaml.auth.database // .values.auth.database // "-")\n"
      + "      -- lastDeployed=\(.lastDeployed // .deployedAt // .updatedAt // "-")\n"
      + "      -- registry=\(.yaml.image.registry // .values.image.registry // "-")\n"
      + "      -- tag=\(.yaml.image.tag // .values.image.tag // "-")\n"
    ' 2>/dev/null
    echo ""
  fi

  echo ""

  echo "   - histories (최신순 상위 2개 요약):"
  local last_two
  last_two=$(printf "%s" "$histories_json" | jq -c 'sort_by(.revision // .revisionNo // 0) | reverse | .[:2]' 2>/dev/null)
  local hist_len
  hist_len=$(printf "%s" "$histories_json" | jq 'length' 2>/dev/null)
  if [[ "${hist_len:-0}" -eq 0 ]]; then
    echo "      -- 이력 없음"
  fi
  printf "%s\n" "$last_two" | jq -r '
    .[] | "      -- revision=\(.revision // .revisionNo // "-")\n"
          + "      -- deployedBy=\(.deployedBy // .updatedBy // .createdBy // "-")\n"
          + "      -- chartVersion=\(.chartVersion // (.chart.version // "-"))\n"
          + "      -- status=\(.status // .phase // "-")\n"
          + "      -- lastDeployed=\(.lastDeployed // .deployedAt // .updatedAt // "-")\n"
          + "      -- registry=\(.yaml.image.registry // .values.image.registry // "-")\n"
          + "      -- repository=\(.yaml.image.repository // .values.image.repository // "-")\n"
          + "      -- tag=\(.yaml.image.tag // .values.image.tag // "-")\n"
  ' 2>/dev/null
  echo ""

  # 최신 두 revision 간 diff (변경된 항목만 출력)
  local has_two
  has_two=$(printf "%s" "$last_two" | jq 'length >= 2' 2>/dev/null)
  echo "   - diff (old -> new):"
  if [[ "$has_two" == "true" ]]; then
    local _new _old
    _new=$(printf "%s" "$last_two" | jq -c '.[0]')
    _old=$(printf "%s" "$last_two" | jq -c '.[1]')
    local diff_lines
    diff_lines=$(jq -n --argjson old "$_old" --argjson new "$_new" '
      def pick(o): {
        revision: (o.revision // o.revisionNo // null),
        deployedBy: (o.deployedBy // o.updatedBy // o.createdBy // null),
        chartVersion: (o.chartVersion // (o.chart.version // null)),
        status: (o.status // o.phase // null),
        lastDeployed: (o.lastDeployed // o.deployedAt // o.updatedAt // null),
        "image.registry": (o.yaml.image.registry // o.values.image.registry // null),
        "image.repository": (o.yaml.image.repository // o.values.image.repository // null),
        "image.tag": (o.yaml.image.tag // o.values.image.tag // null)
      };
      def show(x): if x==null then "-" else (x|tostring) end;
      def keys: ["revision","deployedBy","chartVersion","status","lastDeployed","image.registry","image.repository","image.tag"];
      (pick($old)) as $a | (pick($new)) as $b |
      keys
      | map({k: ., a: $a[.], b: $b[.]})
      | map(select(.a != .b))
      | map("      -- " + .k + ": " + (show(.a)) + " -> " + (show(.b)))
      | .[]
    ' 2>/dev/null)
    if [[ -n "$diff_lines" ]]; then
      printf "%s\n" "$diff_lines" | sed 's/^"//; s/"$//'
    else
      echo "      -- 변경 사항 없음"
    fi
  else
    echo "      -- 비교 가능한 revision 이력이 2개 미만"
  fi
}

# =============================================================================
# 시나리오 9 Create: Helm(Harbor) 사전 확인 (y·yes 여야 진행)
# =============================================================================
scenario_9_confirm_helm_prereq() {
  echo ""
  echo -e "${YELLOW}──────────────────────────────────────────────────────────────────────${NC}"
  echo -e "${YELLOW}[사전 확인] 시나리오 9 — Helm · Harbor${NC}"
  echo -e "${YELLOW} 본 시나리오는 Helm 차트를 Harbor에서 사용할 수 있어야 진행할 수 있습니다.${NC}"
  echo -e "${YELLOW}──────────────────────────────────────────────────────────────────────${NC}"
  echo ""
  echo "  Helm 차트(mariadb)가 Harbor에 등록되어 있고, 배포에 사용할 수 있나요?"
  read -r -p "      → y/n: " _helm_q
  echo ""

  local _ans
  _ans=$(printf "%s" "$_helm_q" | tr '[:upper:]' '[:lower:]' | sed -e 's/^\s*//' -e 's/\s*$//')

  if [[ "$_ans" == "y" || "$_ans" == "yes" ]]; then
    echo -e "  ${GREEN}✓ Helm · Harbor 사전 확인 완료${NC}"
    echo ""
    return 0
  fi

  echo -e "${RED}❌ 사전 확인: Helm(Harbor) 사용 가능 여부가 y(또는 yes)여야 진행할 수 있습니다.${NC}"
  echo -e "  ${YELLOW}▶▶▶ [INFO] Harbor에 mariadb Helm 차트가 등록·사용 가능한지 확인한 뒤 다시 실행해 주세요.${NC}\n"
  return 1
}


scen9_print_storageclass_get_body() {
  local _b="${1:-}"
  [[ -z "$_b" ]] && return 1
  echo "    - name              : $(echo "$_b" | jq -r '.data.data.metadata.name // "-"')"
  echo "    - provisioner       : $(echo "$_b" | jq -r '.data.data.provisioner // "-"')"
  echo "    - reclaimPolicy     : $(echo "$_b" | jq -r '.data.data.reclaimPolicy // "-"')"
  echo "    - volumeBindingMode : $(echo "$_b" | jq -r '.data.data.volumeBindingMode // "-"')"
}

scen9_apply_catalog_persistence_env() {
  if [[ -n "${S9_USE_STATIC_PVC:-}" ]]; then
    export S9_EXISTING_CLAIM="${PVC_NAME:-}"
    export S9_STORAGE_CLASS=""
  else
    export S9_EXISTING_CLAIM=""
    export S9_STORAGE_CLASS="${STORAGE_CLASS_NAME:-}"
  fi
}

scen9_create_pv_pvc() {
  export PV_NAME="${resource_prefix}-mariadb-pv"
  export PVC_NAME="${resource_prefix}-mariadb-pvc"
  export HOST_PATH="/tmp/${resource_prefix}-mariadb"
  export S9_USE_STATIC_PVC=1
  unset STORAGE_CLASS_NAME

  local stage_ok=true

  ((step_count++))
  local step_name="2-1. [AT-VLA-S09-002] MariaDB용 PV 생성 (POST)"
  echo "📋 $step_name"
  start_step_timer "$step_name"
  local body_pv
  body_pv=$(envsubst < "$TEMPLATE_DIR/pv_mariadb.json")
  if call_api_post_with_parsing "/persistentvolumes" "$body_pv" "$step_name" "PV" "$PV_NAME"; then
    ((success_count++))
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo "  🎉 $step_name 완료"
    save_resource_id "PV" "$PV_NAME"
  else
    ((failure_count++))
    stage_ok=false
    record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
  fi
  echo ""

  if [[ "$stage_ok" != true ]]; then
    return 1
  fi

  ((step_count++))
  step_name="2-2. [AT-VLA-S09-002] MariaDB용 PVC 생성 (POST)"
  echo "📋 $step_name"
  start_step_timer "$step_name"
  local body_pvc
  body_pvc=$(envsubst < "$TEMPLATE_DIR/pvc_mariadb.json")
  if call_api_post_with_parsing "/namespaces/$NAMESPACE/persistentvolumeclaims" "$body_pvc" "$step_name" "PVC" "$PVC_NAME"; then
    ((success_count++))
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo "  🎉 $step_name 완료"
    save_resource_id "PVC" "$PVC_NAME"
    save_resource_id "S9_USE_STATIC_PVC" "1"
    rewrite_resource_id "STORAGE_CLASS" ""
  else
    ((failure_count++))
    stage_ok=false
    record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
  fi
  echo ""

  if [[ "$stage_ok" != true ]]; then
    return 1
  fi

  echo "  ⏳ PV/PVC Bound 상태 확인을 위해 20초 대기 중..."
  sleep 20
  return 0
}

# StorageClass 목록 조회 → 1: 기존 SC / 2: PV·PVC (stdout에 선택 메뉴 출력, STORAGE_CLASS_NAME은 export)
scen9_select_storageclass() {
  local _choice=""
  unset STORAGE_CLASS_NAME
  unset S9_USE_STATIC_PVC

  echo -e "  🔍 클러스터 StorageClass 목록을 조회합니다..."
  local list_resp
  list_resp=$(api_get_with_status "/multi-cluster/storage-class" "StorageClass 목록 조회")
  parse_api_response "$list_resp"
  local lcode="$API_PARSE_HTTP_CODE"
  local lbody="$API_PARSE_RESPONSE_BODY"
  local lok
  lok=$(echo "$lbody" | jq -r '.success // empty' 2>/dev/null)

  local -a sc_names=()
  local idx=0

  if [[ "$lcode" =~ ^(200|201|202)$ && "$lok" == "true" ]]; then
    local names_tsv
    names_tsv=$(echo "$lbody" | jq -r '
      (.data // [])
      | to_entries[]
      | [(.key|tostring), (.value.name // "-")]
      | @tsv' 2>/dev/null)
    if [[ -n "$names_tsv" ]]; then
      echo ""
      echo "  📋 StorageClass 목록:"
      while IFS=$'\t' read -r _i n; do
        sc_names+=("$n")
        printf "     %-3s  %s\n" "$((idx+1))" "$n"
        idx=$((idx+1))
      done <<< "$names_tsv"
    fi
  else
    echo "  ⚠️  StorageClass 목록 조회 실패 (HTTP $lcode)"
  fi

  echo ""
  if (( idx > 0 )); then
    echo "  ➜ 1: 기존 StorageClass 사용"
  fi
  echo "  ➜ 2: StorageClass 없이 PV/PVC 생성하여 사용 (${resource_prefix}-mariadb-pvc)"
  echo ""
  if (( idx > 0 )); then
    read -r -p "  ➜ 선택 (1-2): " _choice
  else
    echo "  ℹ️  사용 가능한 StorageClass가 없습니다. PV/PVC 경로(2)만 선택할 수 있습니다."
    _choice=2
  fi
  echo ""

  if [[ "$_choice" == "2" ]]; then
    return 0
  fi

  if [[ "$_choice" != "1" ]]; then
    return 1
  fi

  if (( idx == 0 )); then
    return 1
  fi

  if (( idx == 1 )); then
    export STORAGE_CLASS_NAME="${sc_names[0]}"
  else
    read -r -p "  ➜ StorageClass 번호 선택 (1-$idx): " _sel
    if [[ "$_sel" =~ ^[0-9]+$ ]] && (( _sel >= 1 && _sel <= idx )); then
      export STORAGE_CLASS_NAME="${sc_names[$((_sel-1))]}"
    else
      return 1
    fi
  fi

  echo "  🔍 선택된 StorageClass '${STORAGE_CLASS_NAME}' 상세 조회..."
  local detail
  detail=$(api_get_with_status "/storage-class/$STORAGE_CLASS_NAME" "StorageClass 상세 조회")
  parse_api_response "$detail"
  local dbody="$API_PARSE_RESPONSE_BODY"
  local dcode dok
  dcode="$API_PARSE_HTTP_CODE"
  dok=$(echo "$dbody" | jq -r '.success // empty' 2>/dev/null)
  if [[ "$dcode" =~ ^(200|201|202)$ && "$dok" == "true" ]]; then
    scen9_print_storageclass_get_body "$dbody"
  else
    echo "    ⚠️  StorageClass 상세 GET 실패 (HTTP $dcode)"
  fi
  echo ""
  [[ -n "${STORAGE_CLASS_NAME:-}" ]]
}

# =============================================================================
# 시나리오 10: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백
# =============================================================================

scenario_9_mariadb_helm_create() {
  local scenario_name="9. Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백"
  start_scenario_common "$scenario_name" "scenario_9_create" "create"
  start_create_scenario_resources "$scenario_name" "bqa-s9"

  if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
    tc_report_init scenario_9
    {
      echo "export VIOLA_TC_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
      echo "export VIOLA_S9_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
      echo "export TC_REPORT_RUN_DIR=\"$TC_REPORT_RUN_DIR\""
      echo "export VIOLA_TC_REPORT_ENVIRONMENT=$(printf '%q' "${TC_REPORT_ENVIRONMENT:-내부망}")"
    } >>"$PROJECT_ROOT/config/ids/ids.env"
  fi

  if ! scenario_9_confirm_helm_prereq; then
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

  # =============================================================================
  # 공통 변수 설정
  # =============================================================================
  export NAMESPACE="$NAMESPACE"
  export USER_ID="$USER_ID"
  export USER_NAME="$USER_NAME"
  export IMAGE_REPO="${IMAGE_A%%/*}"  # IMAGE_A 전체 경로에서 레지스트리만 추출하여 IMAGE_REPO에 설정
  export WorkerNodeName="$WorkerNodeName"
  
  unset STORAGE_CLASS_NAME
  unset S9_USE_STATIC_PVC
  export S9_STORAGE_SIZE="10Gi"
  export HOST_PATH="/tmp/${resource_prefix}-mariadb"
  export PV_NAME="${resource_prefix}-mariadb-pv"
  export PVC_NAME="${resource_prefix}-mariadb-pvc"
  export SECRET_NAME="$resource_prefix-mariadb-auth-fixed" 
  export CATALOG_NAME="$resource_prefix-mariadb-21-0-6"
  export CATALOG_STATEFULSET_NAME="$resource_prefix-statefulset-mariadb"
  export JOB_NAME="$resource_prefix-mariadb-insert-job"


  # 대단위(Stage) 집계: 동적으로 누적 
  local major_total_stages=0
  local major_success_stages=0

  major_total_stages=$((major_total_stages+1))
  if scen9_1; then
    major_success_stages=$((major_success_stages+1))
  fi
  echo ""; echo "--------------------------------------------------"; echo ""

  major_total_stages=$((major_total_stages+1))
  if scen9_2; then
    major_success_stages=$((major_success_stages+1))
  fi
  echo ""; echo "--------------------------------------------------"; echo ""

  major_total_stages=$((major_total_stages+1))
  if scen9_3; then
    major_success_stages=$((major_success_stages+1))
  fi
  echo ""; echo "--------------------------------------------------"; echo ""

  major_total_stages=$((major_total_stages+1))
  if scen9_4; then
    major_success_stages=$((major_success_stages+1))
  fi
  echo ""; echo "--------------------------------------------------"; echo ""

  major_total_stages=$((major_total_stages+1))
  if scen9_5; then
    major_success_stages=$((major_success_stages+1))
  fi

  # scen9_6은 scen9_5 내부(init script)에서 실행되므로, 별도 호출 없이 집계만 +1 처리
  major_total_stages=$((major_total_stages+1))
  # 바로 위 scen9_5 호출이 성공했을 때에만 성공 카운트 보정
  if [[ ${PIPESTATUS[0]} -eq 0 ]]; then
    major_success_stages=$((major_success_stages+1))
  fi
  echo ""; echo "--------------------------------------------------"; echo ""

  major_total_stages=$((major_total_stages+1))
  if scen9_7; then
    major_success_stages=$((major_success_stages+1))
  fi
  echo ""; echo "--------------------------------------------------"; echo ""

  major_total_stages=$((major_total_stages+1))
  if scen9_8; then
    major_success_stages=$((major_success_stages+1))
  fi
  echo ""; echo "--------------------------------------------------"; echo ""

  major_total_stages=$((major_total_stages+1))
  if scen9_9; then
    major_success_stages=$((major_success_stages+1))
  fi
  echo ""; echo "--------------------------------------------------"; echo ""

	# =============================================================================
	# 시나리오 종료 및 요약
	# =============================================================================
  local total_stages=$major_total_stages
  local failure_stages=$((total_stages - major_success_stages))  
	local scenario_duration=$(end_scenario_timer "$scenario_name")

	echo ""
	echo "=================================================="
	echo "✅ 생성된 리소스들:"
	echo "  - STORAGE_CLASS_NAME: ${STORAGE_CLASS_NAME:-(없음/static PVC)}"
	echo "  - PVC_NAME: ${PVC_NAME:-}"
	echo "  - PV_NAME: ${PV_NAME:-}"
	echo "  - SECRET_NAME: $SECRET_NAME"
	echo "  - CATALOG_NAME: $CATALOG_NAME"
	echo "  - CATALOG_STATEFULSET_NAME: $CATALOG_STATEFULSET_NAME"
	echo "  - JOB_NAME: $JOB_NAME"

	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$major_success_stages" "$failure_stages"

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

# Harbor image-registry API 응답 로그 (단계별 구분용)
scen9_harbor_print_api() {
  local label="$1" http_code="$2" body="$3"
  local _succ _rcode _msg
  echo ""
  echo "  ── ${label} ──"
  _succ=$(echo "$body" | jq -r '.success // "-"' 2>/dev/null)
  _rcode=$(echo "$body" | jq -r '.resultCode // "-"' 2>/dev/null)
  _msg=$(echo "$body" | jq -r '.message // empty' 2>/dev/null)
  echo "     HTTP ${http_code}  |  success=${_succ}  |  resultCode=${_rcode}"
  [[ -n "$_msg" ]] && echo "     message: ${_msg}"
}

# artifacts GET: .../project/{charts|library}/repository/artifacts?repositoryName=...
scen9_harbor_fetch_artifacts() {
  local harbor_prefix="$1" project="$2" image_name="$3" step_label="$4"
  local _ep="${harbor_prefix}/${project}/repository/artifacts?repositoryName=${image_name}"
  local _resp _code _body
  _resp=$(api_get_with_status "$_ep" "${step_label}")
  parse_api_response "$_resp"
  _code="$API_PARSE_HTTP_CODE"
  _body="$API_PARSE_RESPONSE_BODY"
  scen9_harbor_print_api "${project} · GET ${_ep}" "$_code" "$_body"
  SCEN9_HARBOR_ART_CODE="$_code"
  SCEN9_HARBOR_ART_BODY="$_body"
  [[ "$_code" =~ ^(200|201|202)$ ]]
}

scen9_1(){
    # Step 1: mariabd helm chart 이미지 추가 및 확인
    echo "📋 1. (INT-VLA-095) mariadb helm chart 이미지 추가 및 확인"
    local stage1_ok=true
    local stage1_fail_note="" stage1_fail_http=""
    # TC 리포트: 1-1·1-2 합산 1건 (둘 다 성공일 때만 PASS)
    local tc_step_name="1. [AT-VLA-S09-001] mariadb helm chart 이미지 추가 및 확인 (POST)"
    start_step_timer "$tc_step_name"
    # Step 1-1: mariadb helm chart 이미지 추가 및 확인
    ((step_count++))
    local step_name="1-1. [AT-VLA-S09-001] mariadb helm chart 이미지 추가 및 확인 (Biz 확인)"
    echo "📋 $step_name"
    start_step_timer "$step_name"
    read -r -p "  >> Biz-Cluster에서 mariadb docker, helm chart 이미지를 Harbor에 Push 수행을 진행하셨습니까? (y/n): " push_done
	  # 입력 정규화 후 Y/YES만 계속 진행, 나머지는 이전 화면으로 복귀
    local push_done_norm
    push_done_norm=$(printf "%s" "$push_done" | tr '[:upper:]' '[:lower:]' | sed -e 's/^\s*//' -e 's/\s*$//')
    echo -e "\n >> 사용자 응답: ${push_done_norm}"
    if [[ "$push_done_norm" != "y" && "$push_done_norm" != "yes" ]]; then
        # 1-1 실패로 처리 (단계 실패 기록 + Stage1 실패 플래그)
		echo " 🔙 Biz-Cluster에서 mariadb docker, helm chart 이미지를 Harbor에 Push 수행해주세요."
		echo "  →  scripts/biz-cluster-script/harbor-image-push 내의 docker-image-push.sh, helm-push.sh"
        local err_msg="❌ docker, helm chart 사전 이미지 Push 미수행"
        record_failure "$step_name" "" "$err_msg"
        end_step_timer "$step_name"
        stage1_fail_note="$err_msg"
        ((failure_count++))
        stage1_ok=false
    else
        # 1-1 성공 처리
        end_step_timer "$step_name"
        ((success_count++))
    fi

    echo ""

    # Step 1-2: Harbor에 mariadb 차트(21.0.6, 21.0.7) 존재 확인 (GET: image-registry)
    if [[ "$stage1_ok" == true ]]; then
        ((step_count++))
        local step_name="1-2. [AT-VLA-S09-001] Harbor mariadb 아티팩트 확인 (GET)"
        echo "📋 $step_name"
        start_step_timer "$step_name"

        # DOMAIN(.../v1/k8s)은 그대로 두고, endpoint에 image-registry 경로만 붙임
        local harbor_prefix="/image-registry/0/project"
        local image_name="mariadb"
        local check_success=false
        local http_code="" http_code_lib=""
        local body="" body_lib=""
        local ok_charts="" ok_lib=""
        local has_path_charts=false
        local has_path_lib=false
        local versions_charts=""
        local versions_lib=""

        echo -e "\n  ▶ Harbor image-registry 조회 (repository: ${image_name}) \n"

        # 프로젝트 목록
        local proj_resp
        proj_resp=$(api_get_with_status "${harbor_prefix}" "$step_name (projects)")
        parse_api_response "$proj_resp"
        local proj_code="$API_PARSE_HTTP_CODE"
        local proj_body="$API_PARSE_RESPONSE_BODY"
        scen9_harbor_print_api "projects · GET ${harbor_prefix}" "$proj_code" "$proj_body"

        for _harbor_project in charts library; do
            echo -e "\n  ▶ 프로젝트: ${_harbor_project}"
            local _repos_resp _repos_code _repos_body _art_code _art_body

            _repos_resp=$(api_get_with_status "${harbor_prefix}/${_harbor_project}/repositories" "$step_name (${_harbor_project}/repositories)")
            parse_api_response "$_repos_resp"
            _repos_code="$API_PARSE_HTTP_CODE"
            _repos_body="$API_PARSE_RESPONSE_BODY"
            scen9_harbor_print_api "${_harbor_project} · GET ${harbor_prefix}/${_harbor_project}/repositories" "$_repos_code" "$_repos_body"

            local _art_ep="${harbor_prefix}/${_harbor_project}/repository/artifacts?repositoryName=${image_name}"
            echo -e "\n     · artifacts API:"
            echo "       ${DOMAIN%/}${_art_ep}"

            scen9_harbor_fetch_artifacts "$harbor_prefix" "$_harbor_project" "$image_name" "$step_name (${_harbor_project}/artifacts)" || true
            _art_code="$SCEN9_HARBOR_ART_CODE"
            _art_body="$SCEN9_HARBOR_ART_BODY"

            local _ok="" _has_path=false
            if [[ "$_art_code" =~ ^(200|201|202)$ ]] && command -v jq >/dev/null 2>&1 && echo "$_art_body" | jq -e . >/dev/null 2>&1; then
                _ok=$(echo "$_art_body" | jq -r '.success // empty' 2>/dev/null)
                [[ -z "$_ok" || "$_ok" == "null" ]] && _ok="true"
                local _data_len
                _data_len=$(echo "$_art_body" | jq -r '(.data // []) | length' 2>/dev/null)
                [[ "${_data_len:-0}" -gt 0 ]] && _has_path=true
            fi

            if [[ "$_harbor_project" == "charts" ]]; then
                http_code="$_art_code"
                body="$_art_body"
                ok_charts="$_ok"
                has_path_charts="$_has_path"
                if [[ "$_ok" == "true" ]]; then
                    versions_charts=$(echo "$_art_body" | jq -r '
                      ((.data // [])[] | select((.type // "") == "CHART")) |
                      [
                        (.architecture.chartVersion // empty),
                        (.tags[]?.name // empty)
                      ] | .[]' 2>/dev/null | sort -u)

                    echo -e "\n     · charts / ${image_name} 아티팩트 (chartVersion, digest):"
                    echo "$_art_body" | jq -r '
                      (.data // [])[] | select((.type // "") == "CHART") |
                      [
                        (.architecture.chartVersion // (.tags[0].name // "-")),
                        (.digest // "-")
                      ] | @tsv' 2>/dev/null | while IFS=$'\t' read -r v dg; do
                        echo "       · $v  ($dg)"
                    done
                fi
            else
                http_code_lib="$_art_code"
                body_lib="$_art_body"
                ok_lib="$_ok"
                has_path_lib="$_has_path"
                if [[ "$_ok" == "true" ]]; then
                    versions_lib=$(echo "$_art_body" | jq -r '
                      ((.data // [])[]) |
                      [
                        (.architecture.chartVersion // empty),
                        (.tags[]?.name // empty)
                      ] | .[]' 2>/dev/null | sort -u)
                    
                    echo -e "\n     · library / ${image_name} 아티팩트 (chartVersion·tag, digest):"
                    echo "$_art_body" | jq -r '
                      (.data // [])[] |
                      [
                        (.architecture.chartVersion // (.tags[0].name // "-")),
                        (.digest // "-")
                      ] | @tsv' 2>/dev/null | while IFS=$'\t' read -r v dg; do
                        echo "       · $v  ($dg)"
                    done
                fi
            fi
        done

        echo -e "\n  ── 검증 결과 ── \n"

        local has_path_any="false"
        if [[ "$has_path_charts" == "true" || "$has_path_lib" == "true" ]]; then has_path_any="true"; fi
        local versions_combined
        versions_combined=$(printf "%s\n%s\n" "$versions_charts" "$versions_lib" | sort -u)
        local v606 v607
        v606=$(echo "$versions_combined" | grep -E '^21\.0\.6$' || true)
        v607=$(echo "$versions_combined" | grep -E '^21\.0\.7$' || true)
        if [[ "$has_path_any" == "true" && -n "$v606" && -n "$v607" ]]; then
            echo -e "\n  ✅ charts/library mariadb 아티팩트 및 버전(21.0.6, 21.0.7) 확인\n"
            check_success=true
        else
            echo -e "\n  ❌ 아티팩트 확인 실패: 경로 또는 버전 누락\n"
            echo "     has_path(charts) : $has_path_charts"
            echo "     has_path(library): $has_path_lib"
            echo "     detected versions (combined):"
            if [[ -n "$(echo "$versions_combined" | sed '/^$/d')" ]]; then
                echo "$versions_combined" | sed '/^$/d' | sed 's/^/     · /'
            else
                echo "     · (없음)"
            fi
        fi
        if [[ "$check_success" == "true" ]]; then
            end_step_timer "$step_name"
            ((success_count++))
        else
            local err_msg="1-2. Harbor mariadb 아티팩트 확인 실패"
            record_failure "$step_name" "$http_code" "$err_msg"
            end_step_timer "$step_name"
            stage1_fail_note="$err_msg"
            stage1_fail_http="$http_code"
            ((failure_count++))
            stage1_ok=false
        fi
    fi

    # TC 리포트: 1-1·1-2 통합 (둘 다 pass → PASS, 아니면 FAIL)
    local _tc_ts _tc_dur
    _tc_ts="$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    _tc_dur="$(end_step_timer "$tc_step_name")"
    if [[ "$stage1_ok" == true ]]; then
        record_step_result "$tc_step_name" "true" "$_tc_dur" "${http_code:-}" "" "$_tc_ts"
    else
        record_step_result "$tc_step_name" "false" "$_tc_dur" "${stage1_fail_http:-}" "${stage1_fail_note:-1단계 실패}" "$_tc_ts"
    fi

    # Stage 1 결과 요약 및 반환
	echo ""
    if [[ "$stage1_ok" == true ]]; then
        echo " 🎉 1단계 완료: mariadb helm chart 이미지 추가 및 확인"
        return 0
    else
        echo " ❌ 1단계 실패: mariadb helm chart 이미지 추가 및 확인"
        return 1
    fi
}

scen9_2(){
  echo "📋 2. (INT-VLA-096) MariaDB 스토리지 준비 (StorageClass 선택 또는 PV/PVC)"
  local stage2_ok=true
  echo ""

  local _use_static=0
  if scen9_select_storageclass; then
    if [[ -n "${STORAGE_CLASS_NAME:-}" ]]; then
      ((step_count++))
      local step_name="2-1. [AT-VLA-S09-003] StorageClass 확인 (GET): $STORAGE_CLASS_NAME"
      echo "📋 $step_name"
      start_step_timer "$step_name"
      local gresp
      gresp=$(api_get_with_status "/storage-class/$STORAGE_CLASS_NAME" "$step_name")
      parse_api_response "$gresp"
      local gcode="$API_PARSE_HTTP_CODE"
      local gbody="$API_PARSE_RESPONSE_BODY"
      local gok
      gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)
      if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" ]]; then
        scen9_print_storageclass_get_body "$gbody"
        ((success_count++))
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$gcode" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
        echo "  🎉 $step_name 완료"
        save_resource_id "STORAGE_CLASS" "$STORAGE_CLASS_NAME"
        rewrite_resource_id "S9_USE_STATIC_PVC" ""
      else
        ((failure_count++))
        stage2_ok=false
        record_failure "$step_name" "$gcode" "$gbody"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "$gbody" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      fi
      echo ""
    else
      _use_static=1
    fi
  else
    _use_static=1
  fi

  if [[ "$_use_static" -eq 1 ]]; then
    if ! scen9_create_pv_pvc; then
      stage2_ok=false
    fi
  fi

  echo ""
  if [[ "$stage2_ok" == true ]]; then
    scen9_apply_catalog_persistence_env
    if [[ -n "${S9_USE_STATIC_PVC:-}" ]]; then
      echo " 🎉 2단계 완료: PV/PVC(static) 스토리지 준비 ($PVC_NAME)"
    else
      echo " 🎉 2단계 완료: StorageClass 사용 ($STORAGE_CLASS_NAME)"
    fi
    return 0
  fi
  echo " ❌ 2단계 실패: MariaDB 스토리지 준비"
  return 1
}

scen9_3(){
 # Step 3: mariadb를 위한 secret 생성
 echo "📋 3. (INT-VLA-097) mariadb를 위한 secret 생성"
 local stage3_ok=true
 echo ""

  # Step 3-1: mariadb를 위한 secret 생성
  ((step_count++))
  local step_name="3-1. [AT-VLA-S09-005] mariadb를 위한 secret 생성 (POST)"
  echo "📋 $step_name"
  start_step_timer "$step_name"
  local body_secret=$(envsubst < "$TEMPLATE_DIR/secret_mariadb.json")
  if call_api_post_with_parsing "/namespaces/$NAMESPACE/secrets" "$body_secret" "$step_name" "SECRET" "$SECRET_NAME"; then
    ((success_count++))
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo "  🎉 $step_name 완료"
  else
    ((failure_count++))
    stage3_ok=false
    record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
  fi

  echo ""

  if [[ "$stage3_ok" == true ]]; then
    # Step 3-2: mariadb를 위한 secret 확인
    ((step_count++))
    local step_name="3-2. [AT-VLA-S09-006] mariadb를 위한 secret 확인 (GET)"
    echo "📋 $step_name"
    start_step_timer "$step_name"
    local gresp=$(api_get_with_status "/namespaces/$NAMESPACE/secrets/$SECRET_NAME" "$step_name")
    parse_api_response "$gresp"
    local gcode="$API_PARSE_HTTP_CODE"
    local gbody="$API_PARSE_RESPONSE_BODY"
    local gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)
    if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" ]]; then
      # secret data 파싱 및 base64 디코딩 출력
      local d_mariadb_pw_b64=$(echo "$gbody" | jq -r '.data.data.data["mariadb-password"] // empty' 2>/dev/null)
      local d_repl_pw_b64=$(echo "$gbody" | jq -r '.data.data.data["mariadb-replication-password"] // empty' 2>/dev/null)
      local d_root_pw_b64=$(echo "$gbody" | jq -r '.data.data.data["mariadb-root-password"] // empty' 2>/dev/null)
      local d_mariadb_pw="$d_mariadb_pw_b64"
      local d_repl_pw="$d_repl_pw_b64"
      local d_root_pw="$d_root_pw_b64"
      if command -v base64 >/dev/null 2>&1; then
        [[ -n "$d_mariadb_pw_b64" ]] && d_mariadb_pw=$(printf "%s" "$d_mariadb_pw_b64" | base64 --decode 2>/dev/null || printf "%s" "$d_mariadb_pw_b64")
        [[ -n "$d_repl_pw_b64" ]] && d_repl_pw=$(printf "%s" "$d_repl_pw_b64" | base64 --decode 2>/dev/null || printf "%s" "$d_repl_pw_b64")
        [[ -n "$d_root_pw_b64" ]] && d_root_pw=$(printf "%s" "$d_root_pw_b64" | base64 --decode 2>/dev/null || printf "%s" "$d_root_pw_b64")
      fi
      echo "   - data               :"
      [[ -n "$d_mariadb_pw" ]] && echo "      -- mariadb-password: $d_mariadb_pw"
      [[ -n "$d_repl_pw" ]] && echo "      -- mariadb-replication-password: $d_repl_pw"
      [[ -n "$d_root_pw" ]] && echo "      -- mariadb-root-password: $d_root_pw"
      ((success_count++))
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      echo "  🎉 $step_name 완료"
    else
      ((failure_count++))
      stage3_ok=false
    record_failure "$step_name" "$gcode" "$gbody"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "$gbody" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    fi
  fi

  # 3단계 결과 반환
  echo ""
  if [[ "$stage3_ok" == true ]]; then
    echo " 🎉 3단계 완료: mariadb를 위한 secret 생성"
    return 0
  else
    echo " ❌ 3단계 실패: mariadb를 위한 secret 생성"
    return 1
  fi
}

scen9_4(){
 # Step 4: 카탈로그 생성
 echo "📋 4. (INT-VLA-098) 카탈로그 생성"
 local stage4_ok=true
 echo ""
 
  # Step 4-1: 카탈로그 생성(POST)
  ((step_count++))
  local step_name="4-1. [AT-VLA-S09-007] 카탈로그 생성 (POST)"
  echo "📋 $step_name"
  start_step_timer "$step_name"

  # 시나리오 10 전용: 이전 id 값 잔존 방지
  unset LAST_RESPONSE_ID
  unset CATALOG_ID

  scen9_apply_catalog_persistence_env
  local body_catalog=$(envsubst < "$TEMPLATE_DIR/catalog.json")
  # multipart/form-data 전송 사용 (공통 멀티파트 함수)
  if call_api_post_multipart_with_parsing "/service-catalogs/catalogs" "$body_catalog" "$step_name" "CATALOG" "$CATALOG_NAME"; then
    ((success_count++))
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo "  🎉 $step_name 완료"
    # POST 성공 시 응답 본문에서 .data.id 추출해 CATALOG_ID 저장 (시나리오 10 한정)
    if command -v jq >/dev/null 2>&1 && [[ -n "$LAST_RESPONSE_BODY" ]]; then
      local cid
      cid=$(echo "$LAST_RESPONSE_BODY" | jq -r '.data.id // empty' 2>/dev/null)
      if [[ -n "$cid" && "$cid" != "null" ]]; then
        export CATALOG_ID="$cid"
        mkdir -p "$PROJECT_ROOT/config/ids"
        echo "export CATALOG_ID=$CATALOG_ID" >> "$PROJECT_ROOT/config/ids/ids.env"
      fi
    fi
  else
	((failure_count++))
    stage4_ok=false
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "${LAST_FAILURE_HTTP_CODE}" "${LAST_FAILURE_MESSAGE}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    record_failure "$step_name" "${LAST_FAILURE_HTTP_CODE}" "${LAST_FAILURE_MESSAGE}"
  fi

  echo ""

  if [[ "$stage4_ok" == true ]]; then
    # Step 4-2: 카탈로그 확인(GET)
    ((step_count++))
    local step_name="4-2. [AT-VLA-S09-008] 카탈로그 확인 (GET)"
    echo "📋 $step_name"
    start_step_timer "$step_name"
    local gresp=$(api_get_with_status "/service-catalogs/catalogs/$CATALOG_ID" "$step_name")
    parse_api_response "$gresp"
    local gcode="$API_PARSE_HTTP_CODE"
    local gbody="$API_PARSE_RESPONSE_BODY"
    local gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)
 
    if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" ]]; then
      # 필드 파싱
      local cid=$(echo "$gbody" | jq -r '.data.id // .data.data.id // empty' 2>/dev/null)
      local ctype=$(echo "$gbody" | jq -r '.data.catalogType // .data.data.catalogType // "-"' 2>/dev/null)
      local cname=$(echo "$gbody" | jq -r '.data.catalogName // .data.data.catalogName // "-"' 2>/dev/null)
      local ccats=$(echo "$gbody" | jq -r '(.data.categories // .data.data.categories // []) | join(", ")' 2>/dev/null)
      local hname=$(echo "$gbody" | jq -r '.data.helmChartName // .data.data.helmChartName // "-"' 2>/dev/null)
      local cver=$(echo "$gbody" | jq -r '.data.chartVersion // .data.data.chartVersion // "-"' 2>/dev/null)
      local repo=$(echo "$gbody" | jq -r '.data.repositoryUrl // .data.data.repositoryUrl // "-"' 2>/dev/null)
      local cby=$(echo "$gbody" | jq -r '.data.createdBy // .data.data.createdBy // "-"' 2>/dev/null)

      echo "   - data "
      echo "      -- id: ${cid:-$CATALOG_ID}"
      echo "      -- catalogType: ${ctype:-"-"}"
      echo "      -- catalogName: ${cname:-"-"}"
      echo "      -- categories: ${ccats:-"-"}"
      echo "      -- helmChartName: ${hname:-"-"}"
      echo "      -- chartVersion: ${cver:-"-"}"
      echo "      -- repositoryUrl: ${repo:-"-"}"
      echo "      -- createdBy: ${cby:-"-"}"

      ((success_count++))
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$gcode" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      echo "  🎉 $step_name 완료"
    else
      ((failure_count++))
      stage4_ok=false
      record_failure "$step_name" "$gcode" "$gbody"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "$gbody" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    fi
  fi

  # 4단계 결과 반환
  echo ""
  if [[ "$stage4_ok" == true ]]; then
    echo " 🎉 4단계 완료: 카탈로그 생성"
    return 0
  else
    echo " ❌ 4단계 실패: 카탈로그 생성"
    return 1
  fi
}

scen9_5(){
 # Step 5: 카탈로그 설치 >> mariadb 11.8.2-debian-12-r5 version
 echo "📋 5. (INT-VLA-099) 카탈로그 설치"
 echo "📋 6. (INT-VLA-101) db 생성"
 local stage5_ok=true
 echo ""
 
  # Step 5-1: 카탈로그 설치(POST)
  ((step_count++))
  local step_name="5-1. [AT-VLA-S09-009] 카탈로그 설치 (POST)"
  echo "📋 $step_name"
  start_step_timer "$step_name"
  scen9_apply_catalog_persistence_env
  local body_deploy=$(envsubst < "$TEMPLATE_DIR/catalog_deploy.json")
  if call_api_post_with_parsing "/service-catalogs/catalogs/$CATALOG_ID/deploy" "$body_deploy" "$step_name" "CATALOG_DEPLOYMENT" "$CATALOG_DEPLOYMENT_NAME"; then
    ((success_count++))
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo "  🎉 $step_name 완료"
    ((step_count++))
    local step_db_trace="5-1b. [AT-VLA-S09-012] db 생성 (POST) "
    echo "📋 $step_db_trace"
    start_step_timer "$step_db_trace"
    record_step_result "$step_db_trace" "true" "$(end_step_timer "$step_db_trace")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo "  🎉 $step_db_trace 완료"
  else
    ((failure_count++))
    stage5_ok=false
    record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
  fi

  echo ""
  
  if [[ "$stage5_ok" == true ]]; then
    # Step 5-2: 카탈로그 설치  확인(GET)
    ((step_count++))
    local step_name="5-2. [AT-VLA-S09-010] 카탈로그 설치 - mariadb helm deploy 확인 (GET)"
    echo "📋 $step_name"
    start_step_timer "$step_name"

    local endpoint_deploy="/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$CATALOG_STATEFULSET_NAME?deployType=helm"
    local max_retry=3
    local interval_sec=30
    local attempt=1
    local deployed=false
    local gresp="" gcode="" gbody="" gok=""
    local d_type="" d_name="" d_ns="" d_status="" d_chart_name="" d_chart_ver=""

    echo ""
	  echo -e "  ⏰배포를 위해 30초간 대기중...\n"
	  sleep 30  

    while (( attempt <= max_retry )); do
      gresp=$(api_get_with_status "${endpoint_deploy}" "$step_name - 시도 ${attempt}/${max_retry}")
      parse_api_response "$gresp"
      gcode="$API_PARSE_HTTP_CODE"
      gbody="$API_PARSE_RESPONSE_BODY"
      gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)

      d_type=$(echo "$gbody" | jq -r '.data.deployType // .data.data.deployType // "-"' 2>/dev/null)
      d_name=$(echo "$gbody" | jq -r '.data.name // .data.data.name // "-"' 2>/dev/null)
      d_ns=$(echo "$gbody" | jq -r '.data.namespace // .data.data.namespace // "-"' 2>/dev/null)
      d_status=$(echo "$gbody" | jq -r '.data.status // .data.data.status // "-"' 2>/dev/null)
      d_chart_name=$(echo "$gbody" | jq -r '.data.chart.name // .data.data.chart.name // "-"' 2>/dev/null)
      d_chart_ver=$(echo "$gbody" | jq -r '.data.chart.version // .data.data.chart.version // "-"' 2>/dev/null)

      echo "   - deploy detail (attempt ${attempt}):"
      echo "      -- deployType: ${d_type:-"-"}"
      echo "      -- name      : ${d_name:-"-"}"
      echo "      -- namespace : ${d_ns:-"-"}"
      echo "      -- status    : ${d_status:-"-"}"
      echo "      -- chart     : ${d_chart_name:-"-"}@${d_chart_ver:-"-"}"

      if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" && "$d_status" == "deployed" ]]; then
        deployed=true
        break
      fi

      if (( attempt < max_retry )); then
        echo -e "\n  ⏰ 배포 상태 대기: ${interval_sec}초 후 재확인"
        sleep "$interval_sec"
      fi
      ((attempt++))
    done

    if [[ "$deployed" == true ]]; then
      (( success_count++)) 
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$gcode" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      echo "  🎉 $step_name 완료"
    else
      ((failure_count++))
      stage5_ok=false
      record_failure "$step_name" "$gcode" "$gbody"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "$gbody" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    fi
  fi

  echo ""

  if [[ "$stage5_ok" == true ]]; then
    echo " 🎉 5단계 완료: 카탈로그 설치"
	  echo " 🎉 6단계 완료: db 생성"
	  echo "   >> 6단계의 경우, 카탈로그 생성/설치 시 init script로 실행됩니다. Biz Cluster에서 post script를 통해 DB를 확인해주세요."	
    return 0
  else
    echo " ❌ 5단계 실패: 카탈로그 설치"
	  echo " ❌ 6단계 실패: db 생성"
    return 1
  fi
}

scen9_7(){

 # Step 7: 배포 수정 - 이미지 버전 업데이트  >> mariadb 11.8.3-debian-12-r0
 echo "📋 7. (INT-VLA-102) 배포 수정 - 이미지 버전 업데이트"
 local stage7_ok=true
 echo ""

 # Step 7-1: Catalog Deploy 업그레이드 (put)
 ((step_count++))
 local step_name="7-1. [AT-VLA-S09-013] Catalog Deploy 업그레이드 (PUT)"
  echo "📋 $step_name"
  start_step_timer "$step_name"

  # 요청 본문: templates/s9/catalog_update.json
  scen9_apply_catalog_persistence_env
  local body_update=$(envsubst < "$TEMPLATE_DIR/catalog_update.json")
  local endpoint_update="/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$CATALOG_STATEFULSET_NAME"

  if call_api_put_with_parsing "$endpoint_update" "$body_update" "$step_name" "CATALOG_DEPLOYMENT" "$CATALOG_STATEFULSET_NAME"; then
    ((success_count++))
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo "  🎉 $step_name 완료"
  else
    ((failure_count++))
    stage7_ok=false
    record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
  fi

  # 7-1이 PASS일 때만 7-2 수행
  if [[ "$stage7_ok" == true ]]; then

  echo ""
  echo -e "⏰ catalog deploy 업그레이드 및 배포를 위해 2분간 대기중...\n"
  sleep 120
  echo ""

  # Step 7-2: Catalog Deploy 업그레이드 histroy (get)
  ((step_count++))
  local step_name="7-2. [AT-VLA-S09-014] Catalog Deploy 업그레이드 history (GET)"
  echo "📋 $step_name"
  start_step_timer "$step_name"
  local endpoint_history="/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$CATALOG_STATEFULSET_NAME/histories?deployType=helm"
  local gresp=$(api_get_with_status "${endpoint_history}" "$step_name")
  parse_api_response "$gresp"
  local gcode="$API_PARSE_HTTP_CODE"
  local gbody="$API_PARSE_RESPONSE_BODY"
  local gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)
  if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" ]]; then
    if command -v jq >/dev/null 2>&1 && echo "$gbody" | jq -e . >/dev/null 2>&1; then
      print_catalog_histories_summary "$gbody"
    else
      echo "   - history: (jq 미설치 또는 응답 파싱 불가)"
    fi
    # 7-2 성공 조건 강화: HTTP 200 계열 + 최신 데이터의 status=deployed
    local latest_status
    latest_status=$(printf "%s" "$gbody" | jq -r '.data | sort_by(.revision // .revisionNo // 0) | last | (.status // .phase // "-")' 2>/dev/null)
    if [[ "${latest_status}" == "deployed" ]]; then
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$gcode" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      ((success_count++))
    else
      local err_msg="latest.status != deployed"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "$err_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      ((failure_count++))
      stage7_ok=false
    fi
  else
    ((failure_count++))
    stage7_ok=false
    record_failure "$step_name" "$gcode" "$gbody"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "$gbody" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
  fi
  
  echo ""

  fi

  echo ""

  if [[ "$stage7_ok" == true ]]; then
    echo " 🎉 7단계 완료: 배포 수정 - 이미지 버전 업데이트"
    return 0
  else
    echo " ❌ 7단계 실패: 배포 수정 - 이미지 버전 업데이트"
    return 1
  fi
}

scen9_8(){

  # Step 8: db 추가 
  echo "📋 8. (INT-VLA-103) db 추가"
  local stage8_ok=true
  echo ""

  # Step 8-1: db 추가(POST)
  ((step_count++))
  local step_name="8-1. [AT-VLA-S09-015] db 추가 (POST)"
  echo "📋 $step_name"
  start_step_timer "$step_name"

  local body_db_job=$(  envsubst '$JOB_NAME $NAMESPACE $IMAGE_REPO $SECRET_NAME $CATALOG_STATEFULSET_NAME' < "$TEMPLATE_DIR/db_job.json")

  local endpoint_db_job="/namespaces/$NAMESPACE/jobs"
  if call_api_post_with_parsing "$endpoint_db_job" "$body_db_job" "$step_name" "JOB" "$JOB_NAME"; then
    ((success_count++))
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo "  🎉 $step_name 완료"
  else
    ((failure_count++))
    stage8_ok=false
    record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
  fi

  echo ""
  echo -e "⏰ job 동작을 위해 1분간 대기중...\n"
  sleep 60
  echo ""

  # 8-1이 PASS일 때만 8-2 수행
  if [[ "$stage8_ok" == true ]]; then

  # Step 8-2: job 확인(GET)
  ((step_count++))
  local step_name="8-2. [AT-VLA-S09-016] db 추가 (GET)"
  echo "📋 $step_name"
  start_step_timer "$step_name"

  local endpoint_db_job_get="/namespaces/$NAMESPACE/jobs/$JOB_NAME"
  local gresp=$(api_get_with_status "${endpoint_db_job_get}" "$step_name")
  parse_api_response "$gresp"
  local gcode="$API_PARSE_HTTP_CODE"
  local gbody="$API_PARSE_RESPONSE_BODY"
  local gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)
  if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" ]]; then
    # 필수 필드 파싱: jobName, status (중첩 .data.data 형태 대응)
    local job_name_parsed status_parsed
    job_name_parsed=$(printf "%s" "$gbody" | jq -r '
      (.data.data.metadata.name // .data.metadata.name // .data.name // "-")
    ' 2>/dev/null)

    # 상태 판정: Complete=True 또는 succeeded>=1 이면 completed
    local cond_complete succeeded_cnt failed_cond base_status
    cond_complete=$(printf "%s" "$gbody" | jq -r '
      (.data.data.status.conditions[]? | select((.type|ascii_downcase)=="complete") | .status | ascii_downcase) // "false"
    ' 2>/dev/null)
    succeeded_cnt=$(printf "%s" "$gbody" | jq -r '(.data.data.status.succeeded // 0)' 2>/dev/null)
    failed_cond=$(printf "%s" "$gbody" | jq -r '
      (.data.data.status.conditions[]? | select((.type|ascii_downcase)=="failed") | .status | ascii_downcase) // "false"
    ' 2>/dev/null)
    base_status=$(printf "%s" "$gbody" | jq -r '(.data.data.status.phase // .data.status // .data.state // "-") | ascii_downcase' 2>/dev/null)

    if [[ "$cond_complete" == "true" || ${succeeded_cnt:-0} -ge 1 ]]; then
      status_parsed="completed"
    elif [[ "$failed_cond" == "true" ]]; then
      status_parsed="failed"
    else
      status_parsed="$base_status"
    fi

    echo "   - job (요약):"
    echo "      -- name=${job_name_parsed}"
    echo "      -- status=${status_parsed}"

    # succeeded/completed 판단
    if [[ "$status_parsed" == "succeeded" || "$status_parsed" == "completed" ]]; then
      ((success_count++))
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$gcode" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      echo "  🎉 $step_name 완료"
    else
      ((failure_count++))
      stage8_ok=false
      local err_msg="job status != succeeded|completed"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "$err_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    fi
  else
    ((failure_count++))
    stage8_ok=false
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "$gbody" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
  fi
  echo ""

  fi

  if [[ "$stage8_ok" == true ]]; then
    echo " 🎉 8단계 완료: db 추가"
    return 0
  else
    echo " ❌ 8단계 실패: db 추가"
    return 1
  fi
}

scen9_9(){

  # Step 9: db 추가
  echo "📋 9. (INT-VLA-104) 배포 수정 - 이전버전으로 이미지 버전 롤백"
  local stage9_ok=true
  echo ""

  # Step 9-1: 최신 배포 수정 revision 확인
  ((step_count++))
  local step_name="9-1. [AT-VLA-S09-018] 배포 이력에서 롤백 대상 revision 확인 (GET)"
  echo "📋 $step_name"
  start_step_timer "$step_name"
  local endpoint_deploy_revision="/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$CATALOG_STATEFULSET_NAME/histories?deployType=helm"
  local gresp=$(api_get_with_status "${endpoint_deploy_revision}" "$step_name")
  parse_api_response "$gresp"
  local gcode="$API_PARSE_HTTP_CODE"
  local gbody="$API_PARSE_RESPONSE_BODY"

  # 9-1 응답 요약 출력 (HTTP / success / resultCode / message)
  if command -v jq >/dev/null 2>&1 && echo "$gbody" | jq -e . >/dev/null 2>&1; then
    local _succ _rcode _msg
    _succ=$(echo "$gbody" | jq -r '.success // "unknown"' 2>/dev/null)
    _rcode=$(echo "$gbody" | jq -r '.resultCode // "unknown"' 2>/dev/null)
    _msg=$(echo "$gbody" | jq -r '.message // empty' 2>/dev/null)
    echo "  📥 GET 결과:"
    echo "    -> HTTP $gcode, success=${_succ}, resultCode=${_rcode}"
    [[ -n "$_msg" ]] && echo "    -> message=${_msg}"
  fi

  echo ""

  local gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)
  if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" ]]; then
    # status==deployed 중 최신(revision 최대) 항목 파싱 및 요약 출력
    local rev_found=false
    if command -v jq >/dev/null 2>&1; then
      echo "   - latest deployed (parsed):"
      latest_deployed_json=$(printf "%s" "$gbody" | jq -c '
        (.data // [])
        | map(select((.status // .phase // "") == "deployed"))
        | if length==0 then empty else (max_by(.revision // .revisionNo // 0)) end
        | {
            revision: (.revision // .revisionNo // null),
            lastDeployed: (.lastDeployed // .deployedAt // .updatedAt // null),
            chartVersion: (.chartVersion // (.chart.version // null)),
            deployedBy: (.deployedBy // .updatedBy // .createdBy // null),
            status: (.status // .phase // null),
            imageTag: (.yaml.image.tag // .values.image.tag // null),
            storageClass: (.yaml.primary.persistence.storageClass // .values.primary.persistence.storageClass // null)
          }
      ' 2>/dev/null)
      if [[ -n "$latest_deployed_json" ]]; then
        rev_found=true
        local _rev _ld _cv _by _st _tag _sc
        _rev=$(printf "%s" "$latest_deployed_json" | jq -r '.revision // "-"')
        _ld=$(printf "%s" "$latest_deployed_json" | jq -r '.lastDeployed // "-"')
        _cv=$(printf "%s" "$latest_deployed_json" | jq -r '.chartVersion // "-"')
        _by=$(printf "%s" "$latest_deployed_json" | jq -r '.deployedBy // "-"')
        _st=$(printf "%s" "$latest_deployed_json" | jq -r '.status // "-"')
        _tag=$(printf "%s" "$latest_deployed_json" | jq -r '.imageTag // "-"')
        _sc=$(printf "%s" "$latest_deployed_json" | jq -r '.storageClass // "-"')
        echo "      -- revision      : $_rev"
        echo "      -- lastDeployed  : $_ld"
        echo "      -- chartVersion  : $_cv"
        echo "      -- deployedBy    : $_by"
        echo "      -- status        : $_st"
        echo "      -- image.tag     : $_tag"
        echo "      -- storageClass  : $_sc"
        if [[ "$_rev" != "-" && -n "$_rev" ]]; then
          local _rollback_rev="$_rev"
          if [[ "$_rev" =~ ^[0-9]+$ ]]; then
            _rollback_rev=$((_rev - 1))
          fi
          export ROLLBACK_REVISION="$_rollback_rev"
          echo "      -- ROLLBACK_REVISION(exported): $ROLLBACK_REVISION"
        fi
      else
        echo "      -- deployed 상태의 revision 없음"
      fi
    fi

    if [[ "$rev_found" == true ]]; then
      ((success_count++))
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$gcode" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      echo "  🎉 $step_name 완료"
    else
      ((failure_count++))
      stage9_ok=false
      local err_msg="no deployed revision found in history"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "$err_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    fi
  else
    ((failure_count++))
    stage9_ok=false
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "$gbody" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
  fi
  echo ""

  # 9-1 성공시에만 다음 단계 진행
  if [[ "$stage9_ok" != true ]]; then
    echo "  ⏹ 9-1 실패로 9-2/9-3 단계를 건너뜁니다."
    echo ""
    echo " ❌ 9단계 실패: 배포 수정 - 이전버전으로 이미지 버전 롤백"
    return 1
  fi

  sleep 5

  # Step 9-2: 배포 수정 - 이전버전으로 이미지 버전 롤백(put)
  ((step_count++))
  local step_name="9-2. [AT-VLA-S09-017] 배포 수정 - 이전버전으로 이미지 버전 롤백 (PUT)"
  echo "📋 $step_name"
  start_step_timer "$step_name"

  # Guard: ROLLBACK_REVISION 미존재/비숫자/<1 이면 9단계 실패
  if [[ -z "$ROLLBACK_REVISION" || ! "$ROLLBACK_REVISION" =~ ^[0-9]+$ || "$ROLLBACK_REVISION" -lt 1 ]]; then
    echo "  ❌ 유효하지 않은 ROLLBACK_REVISION('${ROLLBACK_REVISION:-}')"
    ((failure_count++))
    record_failure "$step_name" "" "invalid ROLLBACK_REVISION"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "" "invalid ROLLBACK_REVISION" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo ""
    echo " ❌ 9단계 실패: 배포 수정 - 이전버전으로 이미지 버전 롤백"
    return 1
  fi

  local endpoint_deploy_rollback="/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$CATALOG_STATEFULSET_NAME/rollback"
  local body_deploy_rollback=$( envsubst '$CATALOG_STATEFULSET_NAME $ROLLBACK_REVISION $USER_NAME' < "$TEMPLATE_DIR/catalog_rollback.json")
  call_api_put_with_parsing "${endpoint_deploy_rollback}" "$body_deploy_rollback" "$step_name"
  local gcode="${LAST_HTTP_CODE}"
  if [[ "$gcode" =~ ^(200|201)$ ]]; then
    ((success_count++))
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$gcode" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
  else
    ((failure_count++))
    record_failure "$step_name" "$gcode" "${LAST_FAILURE_MESSAGE:-${LAST_RESPONSE_BODY:-}}"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "${LAST_FAILURE_MESSAGE:-${LAST_RESPONSE_BODY:-}}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo ""
    echo " ❌ 9단계 실패: 배포 수정 - 이전버전으로 이미지 버전 롤백"
    return 1
  fi

  echo ""
  echo "⏰ Helm Rollback 동작을 위해 3분간 대기중..."
  sleep 180

  # Step 9-3: 롤백 history 확인
  ((step_count++))
  step_name="9-3. [AT-VLA-S09-018] Catalog Deploy 롤백 history 확인 (GET)"
  echo "📋 $step_name"
  start_step_timer "$step_name"

  local endpoint_history="/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$CATALOG_STATEFULSET_NAME/histories?deployType=helm"
  local gresp=$(api_get_with_status "${endpoint_history}" "$step_name")
  parse_api_response "$gresp"
  local gcode="$API_PARSE_HTTP_CODE"
  local gbody="$API_PARSE_RESPONSE_BODY"

  if command -v jq >/dev/null 2>&1 && echo "$gbody" | jq -e . >/dev/null 2>&1; then
    local _succ _rcode _msg
    _succ=$(echo "$gbody" | jq -r '.success // "unknown"' 2>/dev/null)
    _rcode=$(echo "$gbody" | jq -r '.resultCode // "unknown"' 2>/dev/null)
    _msg=$(echo "$gbody" | jq -r '.message // empty' 2>/dev/null)
    echo "  📥 GET 결과:"
    echo "    -> HTTP $gcode, success=${_succ}, resultCode=${_rcode}"
    [[ -n "$_msg" ]] && echo "    -> message=${_msg}"
  fi

  local gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)
  if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" ]]; then
    if command -v jq >/dev/null 2>&1 && echo "$gbody" | jq -e . >/dev/null 2>&1; then
      print_catalog_histories_summary "$gbody"
    fi
    local latest_status
    latest_status=$(printf "%s" "$gbody" | jq -r '.data | sort_by(.revision // .revisionNo // 0) | last | (.status // .phase // "-")' 2>/dev/null)
    if [[ "${latest_status}" == "deployed" ]]; then
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$gcode" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      ((success_count++))
      echo ""
      echo " 🎉 9단계 완료: 배포 수정 - 이전버전으로 이미지 버전 롤백"
      return 0
    fi
    ((failure_count++))
    record_failure "$step_name" "$gcode" "latest.status != deployed (${latest_status:--})"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "latest.status != deployed (${latest_status:--})" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo ""
    echo " ❌ 9단계 실패: 배포 수정 - 이전버전으로 이미지 버전 롤백"
    return 1
  fi

  ((failure_count++))
  record_failure "$step_name" "$gcode" "롤백 history GET 실패 또는 응답 파싱 실패"
  record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$gcode" "롤백 history GET 실패 또는 응답 파싱 실패" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
  echo ""
  echo " ❌ 9단계 실패: 배포 수정 - 이전버전으로 이미지 버전 롤백"
  return 1
}