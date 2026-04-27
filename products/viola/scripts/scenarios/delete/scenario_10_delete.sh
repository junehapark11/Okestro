#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 10: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 (Delete)
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# 템플릿 디렉토리 (미사용, 호출 형태 유지)
TEMPLATE_DIR="$PROJECT_ROOT/templates/s10"

scenario_10_mariadb_helm_delete() {
  local scenario_name="10. Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 - 리소스 삭제"
  start_scenario_common "$scenario_name" "scenario_10_delete" "delete"

  # 리소스 ID 로드
  if ! load_resource_ids; then
    echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
    return 1
  fi

  if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
    if [[ -n "${VIOLA_TC_REPORT_RAW_TSV:-}" ]]; then
      export TC_REPORT_RAW_TSV="$VIOLA_TC_REPORT_RAW_TSV"
    elif [[ -n "${VIOLA_S10_REPORT_RAW_TSV:-}" ]]; then
      export TC_REPORT_RAW_TSV="$VIOLA_S10_REPORT_RAW_TSV"
    fi
    declare -F tc_report_apply_pinned_run_dir_from_env >/dev/null 2>&1 && tc_report_apply_pinned_run_dir_from_env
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
  delete_resource "1. [AT-VLA-S10-023] (INT-VLA-097) Secret 삭제 (delete)" "Secret" "$SECRET_NAME" "/namespaces/$NAMESPACE/secrets/$SECRET_NAME" ""
  (( success_count > _s_before )) && ((stage_success_count++))

  # 2) ServiceCatalog 삭제 (DELETE by id in path)
  _s_before=$success_count
  delete_resource "2. [AT-VLA-S10-024] (INT-VLA-098) ServiceCatalog 삭제 (delete)" "ServiceCatalog" "$catalog_id" "/service-catalogs/catalogs/$catalog_id" "" "" "true"
  (( success_count > _s_before )) && ((stage_success_count++))

  # 3) Catalog statefulset 삭제 (DELETE with body: deployType=helm)
  _s_before=$success_count
  delete_resource "3. [AT-VLA-S10-025] (INT-VLA-099) Catalog statefulset 삭제 (delete)" "Catalogstatefulset" "$catalog_statefulset_name" "/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$catalog_statefulset_name?deployType=helm" ""
  (( success_count > _s_before )) && ((stage_success_count++))

  # 4) StorageClass로 생성된 PVC/PV 삭제
  echo "📋 4. (INT-VLA-096) [AT-VLA-S10-020]~[AT-VLA-S10-022] StorageClass로 생성된 PVC/PV 삭제"
  ((step_count++))
  local step_name="4-1. (INT-VLA-096) StorageClass PVC 목록 조회 (GET)"
  echo " 📋 $step_name"
  start_step_timer "$step_name"
  local pvc_list_resp=$(api_get_with_status "/storage-class/$STORAGE_CLASS_NAME/pvc" "$step_name")
  parse_api_response "$pvc_list_resp"
  local pvc_http="$API_PARSE_HTTP_CODE"
  local pvc_body="$API_PARSE_RESPONSE_BODY"
  local pvc_ok=$(echo "$pvc_body" | jq -r '.success // empty' 2>/dev/null)
  if [[ "$pvc_http" =~ ^(200|201|202)$ && "$pvc_ok" == "true" ]]; then
    echo "$pvc_body" | jq -r '.data[]? | "   · pvc=\(.name), pv=\(.persistentVolume)"' 2>/dev/null
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pvc_http" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo "  🎉 $step_name 완료"
    ((success_count++))
    ((stage_success_count++))   # 4단계(StorageClass PVC/PV 삭제) 메인 성공

    # PVC > 20초 대기 > PV 삭제
    echo ""
    echo "$pvc_body" | jq -c '.data[]?' 2>/dev/null | while read -r item; do
      local pvc_name=$(echo "$item" | jq -r '.name')
      local pv_name=$(echo "$item" | jq -r '.persistentVolume')
      echo " 📋4-2. PVC 삭제 ($pvc_name)"
      delete_resource "  4-2. [AT-VLA-S10-021] PVC 삭제 ($pvc_name)" "PVC" "$pvc_name" "/namespaces/$NAMESPACE/persistentvolumeclaims/$pvc_name" "" "" "true" "true"

      echo ""
      # PVC Bound 해제 대기 및 재시도 (최대 3회)
      local max_retry=5
      local attempt=0
      local released=false
      local last_status=""
      while (( attempt < max_retry )); do
        echo "  ⏰ PVC 상태 확인 대기: 30초 (재시도 $((attempt+1))/$max_retry)"
        sleep 30
        local chk_resp=$(api_get_with_status "/storage-class/$STORAGE_CLASS_NAME/pvc" "PVC 상태 확인")
        parse_api_response "$chk_resp"
        local chk_body="$API_PARSE_RESPONSE_BODY"
        last_status=$(echo "$chk_body" | jq -r --arg n "$pvc_name" '.data[]? | select(.name==$n) | .status // empty' 2>/dev/null)
        if [[ -z "$last_status" || "$last_status" == "null" || "$last_status" != "Bound" ]]; then
          released=true
          break
        fi
        ((attempt++))
      done
      if [[ "$released" != true ]]; then
        echo "  ⚠️ PVC가 Bound 상태를 유지합니다(status=$last_status). PV 상태 확인 후, 수동 삭제 시도해주세요."
        echo ""
      fi
      echo " 📋4-3. PV 삭제 ($pv_name)"
      delete_resource "  4-3. [AT-VLA-S10-022] PV 삭제 ($pv_name)" "PV" "$pv_name" "/persistentvolumes/$pv_name" "" "" "true" "true"
    done
  else
    record_failure "$step_name" "$pvc_http" "$pvc_body"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pvc_http" "$pvc_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo "  ❌ $step_name 실패"; ((failure_count++))
  fi
  echo ""
  echo "--------------------------------------------------"
  echo ""

  # 5) StorageClass 삭제 (DELETE with body)
  _s_before=$success_count
  local body_sc_del=$(STORAGE_CLASS_NAME="$STORAGE_CLASS_NAME" X_PROVIDER_ID="$X_PROVIDER_ID" envsubst < "$PROJECT_ROOT/templates/s10/storageclass_delete.json")
  delete_resource "5. [AT-VLA-S10-020] (INT-VLA-096) StorageClass 삭제 (delete)" "StorageClass" "$STORAGE_CLASS_NAME" "/multi-cluster/storage-class" "$body_sc_del"
  (( success_count > _s_before )) && ((stage_success_count++))

  # 6) Job 삭제 (DELETE with body)
  _s_before=$success_count
  delete_resource "6. [AT-VLA-S10-026] (INT-VLA-103) Job 삭제 (delete)" "Job" "$JOB_NAME" "/namespaces/$NAMESPACE/jobs/$JOB_NAME" ""
  (( success_count > _s_before )) && ((stage_success_count++))

  # 요약 및 종료 (메인 6단계 기준)
  local scenario_duration=$(end_scenario_timer "$scenario_name")
  local stage_failure_count=$((stage_count - stage_success_count))

  print_scenario_result "$scenario_name" "$scenario_duration" "$stage_count" "$stage_success_count" "$stage_failure_count"

  local _success=0
  [[ $stage_failure_count -eq 0 ]] && _success=1

  if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
    if declare -F tc_report_write_final >/dev/null 2>&1 && tc_report_write_final; then
      echo -e "\n ${CYAN}📊 TC 리포트 갱신: ${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}${NC}\n"
    fi
  fi
  finish_scenario_with_logging "$scenario_name" "$_success" 1
}


