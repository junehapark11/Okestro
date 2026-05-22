#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 9: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 (Delete)
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# 템플릿 디렉토리 (미사용, 호출 형태 유지)
TEMPLATE_DIR="$PROJECT_ROOT/templates/s9"

scenario_9_mariadb_helm_delete() {
  local scenario_name="9. Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 - 리소스 삭제"
  start_scenario_common "$scenario_name" "scenario_9_delete" "delete"

  # 리소스 ID 로드
  if ! load_resource_ids; then
    echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
    return 1
  fi

  # 삭제 시나리오: CSV 리포트 없음 — 콘솔에만 TC 줄 출력 (create run TSV 갱신 안 함)
  if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
    export TC_REPORT_CONSOLE_ONLY=1
    unset TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV
  else
    unset TC_REPORT_CONSOLE_ONLY
  fi

  # 시작 정보 표시
  echo "📋 삭제할 시나리오: $SCENARIO_NAME"
  echo "📋 리소스 접두사: $RESOURCE_PREFIX_NAME"
  echo ""
  echo "=================================================="
  echo ""
  
  # 공통 변수
  export NAMESPACE="$NAMESPACE"

  # 로드된 리소스 이름
  local storage_class_name="$STORAGE_CLASS_NAME"
  local x_provider_id="$X_PROVIDER_ID"
  local secret_name="$SECRET_NAME"
  local catalog_name="$CATALOG_NAME"
  local catalog_id="$CATALOG_ID"
  local catalog_statefulset_name="$CATALOG_STATEFULSET_NAME"    
  local job_name="$JOB_NAME"

  # 메인 6단계 기준 집계 (1.Secret 2.ServiceCatalog 3.Catalog statefulset 4.PVC/PV 5.StorageClass 6.Job)
  local stage_count=6
  local stage_success_count=0

  delete_resource() {
    local display="$1"; local type="$2"; local name="$3"; local endpoint="$4"; local body_optional="$5"; local list_endpoint="$6"; local skip_check="$7"; local quiet="$8"
	((step_count++))
	if [[ "$quiet" != "true" ]]; then echo "📋 $display"; fi
	start_step_timer "$display"
    local exists=false
    if [[ "$skip_check" == "true" ]]; then
      exists=true
    fi
    local last_check_code=""
    if [[ -z "$skip_check" || "$skip_check" != "true" ]]; then
      if [[ -n "$name" ]]; then
		if [[ -n "$list_endpoint" ]]; then
        local chk=$(api_get_with_status "$list_endpoint" "$type 존재 확인")
        parse_api_response "$chk"
        local code="$API_PARSE_HTTP_CODE"
        last_check_code="$code"
			local body="$API_PARSE_RESPONSE_BODY"
			local ok=$(echo "$body" | jq -r '.success // empty' 2>/dev/null)
			if [[ "$code" =~ ^(200|201|202)$ && "$ok" == "true" ]]; then
				local hit=$(echo "$body" | jq -r --arg n "$name" '.data[]? | select(.metadata.name==$n or .name==$n) | "hit"' 2>/dev/null)
				[[ "$hit" == "hit" ]] && exists=true
			fi
		else
        local chk=$(api_get_with_status "$endpoint" "$type 존재 확인")
        parse_api_response "$chk"
        local code="$API_PARSE_HTTP_CODE"
        last_check_code="$code"
			local body="$API_PARSE_RESPONSE_BODY"
			local ok=$(echo "$body" | jq -r '.success // empty' 2>/dev/null)
			[[ "$code" =~ ^(200|201|202)$ && "$ok" == "true" ]] && exists=true
		fi
      fi
    fi
	if [[ "$exists" == true ]]; then
		if call_api_delete_with_parsing "$endpoint" "$display" "$name" "$body_optional"; then
			record_step_result "$display" "true" "$(end_step_timer "$display")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			if [[ "$quiet" != "true" ]]; then echo "  🎉 $display 완료"; fi
			((success_count++))
		else
			record_failure "$display" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
			record_step_result "$display" "false" "$(end_step_timer "$display")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			if [[ "$quiet" != "true" ]]; then echo "  ❌ $display 실패"; fi; ((failure_count++))
		fi
    else
      record_failure "$display" "$last_check_code" "$type가 존재하지 않음"
      record_step_result "$display" "false" "$(end_step_timer "$display")" "$last_check_code" "$type가 존재하지 않음" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		if [[ "$quiet" != "true" ]]; then echo "  ❌ $display 실패 ($type 미존재)"; fi; ((failure_count++))
	fi
	if [[ "$quiet" != "true" ]]; then
		echo ""
		echo "--------------------------------------------------"
		echo ""
	fi
}

  # 1) Secret 삭제 (DELETE with body)
  local _s_before=$success_count
  delete_resource "1. [AT-VLA-S09-023] (INT-VLA-097) Secret 삭제 (delete)" "Secret" "$SECRET_NAME" "/namespaces/$NAMESPACE/secrets/$SECRET_NAME" ""
  (( success_count > _s_before )) && ((stage_success_count++))

  # 2) ServiceCatalog 삭제 (DELETE by id in path)
  _s_before=$success_count
  delete_resource "2. [AT-VLA-S09-024] (INT-VLA-098) ServiceCatalog 삭제 (delete)" "ServiceCatalog" "$catalog_id" "/service-catalogs/catalogs/$catalog_id" "" "" "true"
  (( success_count > _s_before )) && ((stage_success_count++))

  # 3) Catalog statefulset 삭제 (DELETE with body: deployType=helm)
  _s_before=$success_count
  delete_resource "3. [AT-VLA-S09-025] (INT-VLA-099) Catalog statefulset 삭제 (delete)" "Catalogstatefulset" "$catalog_statefulset_name" "/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$catalog_statefulset_name?deployType=helm" ""
  (( success_count > _s_before )) && ((stage_success_count++))

  # 4) scen9 전용 PVC/PV 삭제 (static PV/PVC 또는 StorageClass 경로)
  echo "📋 4. (INT-VLA-096) [AT-VLA-S09-020]~[AT-VLA-S09-022] scen9 PVC/PV 삭제"
  local _s4_before=$success_count

  if [[ -n "${S9_USE_STATIC_PVC:-}" && -n "${PVC_NAME:-}" ]]; then
    echo "  ℹ️  static PV/PVC 경로: $PVC_NAME / ${PV_NAME:-}"
    delete_resource "  4-1. [AT-VLA-S09-021] PVC 삭제 ($PVC_NAME)" "PVC" "$PVC_NAME" "/namespaces/$NAMESPACE/persistentvolumeclaims/$PVC_NAME" "" "" "true" "true"
    echo ""
    sleep 20
    if [[ -n "${PV_NAME:-}" ]]; then
      delete_resource "  4-2. [AT-VLA-S09-022] PV 삭제 ($PV_NAME)" "PV" "$PV_NAME" "/persistentvolumes/$PV_NAME" "" "" "true" "true"
    fi
    (( success_count > _s4_before )) && ((stage_success_count++))
  elif [[ -n "${STORAGE_CLASS_NAME:-}" ]]; then
    ((step_count++))
    local step_name="4-1. (INT-VLA-096) StorageClass PVC 목록 조회 (GET)"
    echo " 📋 $step_name"
    start_step_timer "$step_name"
    local pvc_list_resp
    pvc_list_resp=$(storageclass_fetch_pvcs "$STORAGE_CLASS_NAME" "$step_name")
    parse_api_response "$pvc_list_resp"
    local pvc_http="$API_PARSE_HTTP_CODE"
    local pvc_body="$API_PARSE_RESPONSE_BODY"
    local pvc_ok
    pvc_ok=$(echo "$pvc_body" | jq -r '.success // empty' 2>/dev/null)
    if [[ "$pvc_http" =~ ^(200|201|202)$ && "$pvc_ok" == "true" ]]; then
      local pvc_pfx
      pvc_pfx=$(storage_pvc_prefix_for_catalog_statefulset "$catalog_statefulset_name") || true
      echo "  ℹ️  scen9 전용 PVC만 삭제합니다 (접두사: ${pvc_pfx:-ids 기준})"
      echo "$pvc_body" | jq -c '.data[]?' 2>/dev/null | while read -r item; do
        [[ -z "$item" ]] && continue
        local pvc_name pv_name
        pvc_name=$(echo "$item" | jq -r '.name')
        pv_name=$(echo "$item" | jq -r '.persistentVolume')
        if ! storage_pvc_is_owned_from_ids "$pvc_name" "s9"; then
          continue
        fi
        echo "   · pvc=$pvc_name, pv=$pv_name"
        echo " 📋4-2. PVC 삭제 ($pvc_name)"
        delete_resource "  4-2. [AT-VLA-S09-021] PVC 삭제 ($pvc_name)" "PVC" "$pvc_name" "/namespaces/$NAMESPACE/persistentvolumeclaims/$pvc_name" "" "" "true" "true"
        echo ""
        storage_wait_pvc_released_from_storageclass "$STORAGE_CLASS_NAME" "$pvc_name" 5 30 || true
        if storage_pvc_should_delete_bound_pv "s9" && [[ -n "$pv_name" && "$pv_name" != "null" ]]; then
          echo " 📋4-3. PV 삭제 ($pv_name)"
          delete_resource "  4-3. [AT-VLA-S09-022] PV 삭제 ($pv_name)" "PV" "$pv_name" "/persistentvolumes/$pv_name" "" "" "true" "true"
        fi
      done
      record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pvc_http" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      echo "  🎉 $step_name 완료"
      ((success_count++))
      ((stage_success_count++))
    else
      record_failure "$step_name" "$pvc_http" "$pvc_body"
      record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pvc_http" "$pvc_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
      echo "  ❌ $step_name 실패"; ((failure_count++))
    fi
  else
    echo "  ⏭️  StorageClass/PVC 정보 없음 — 4단계 PVC/PV 삭제 생략"
    ((stage_success_count++))
  fi
  echo ""
  echo "--------------------------------------------------"
  echo ""

  # 5) StorageClass 삭제 (scen9 전용 SC만; 공유 SC·static 경로는 생략)
  _s_before=$success_count
  if [[ -n "${S9_USE_STATIC_PVC:-}" ]]; then
    echo "📋 5. StorageClass 삭제 — static PV/PVC 경로이므로 생략"
    ((stage_success_count++))
  elif [[ -n "${STORAGE_CLASS_NAME:-}" ]] && storageclass_is_owned_by_resource_prefix "$STORAGE_CLASS_NAME"; then
    local body_sc_del
    body_sc_del=$(STORAGE_CLASS_NAME="$STORAGE_CLASS_NAME" X_PROVIDER_ID="$X_PROVIDER_ID" envsubst < "$PROJECT_ROOT/templates/s9/storageclass_delete.json")
    delete_resource "5. [AT-VLA-S09-020] (INT-VLA-096) StorageClass 삭제 (delete)" "StorageClass" "$STORAGE_CLASS_NAME" "/multi-cluster/storage-class" "$body_sc_del"
    (( success_count > _s_before )) && ((stage_success_count++))
  else
    echo "📋 5. StorageClass 삭제 — 공유/외부 StorageClass($STORAGE_CLASS_NAME)이므로 생략"
    ((stage_success_count++))
  fi

  # 6) Job 삭제 (DELETE with body)
  _s_before=$success_count
  delete_resource "6. [AT-VLA-S09-026] (INT-VLA-103) Job 삭제 (delete)" "Job" "$JOB_NAME" "/namespaces/$NAMESPACE/jobs/$JOB_NAME" ""
  (( success_count > _s_before )) && ((stage_success_count++))

  # 요약 및 종료 (메인 6단계 기준)
  local scenario_duration=$(end_scenario_timer "$scenario_name")
  local stage_failure_count=$((stage_count - stage_success_count))

  print_scenario_result "$scenario_name" "$scenario_duration" "$stage_count" "$stage_success_count" "$stage_failure_count"

  local _success=0
  [[ $stage_failure_count -eq 0 ]] && _success=1

  unset TC_REPORT_CONSOLE_ONLY
  finish_scenario_with_logging "$scenario_name" "$_success" 1
}


