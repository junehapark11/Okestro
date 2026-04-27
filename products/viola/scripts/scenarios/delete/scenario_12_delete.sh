#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 12: 고객사 CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 (Delete)
# =============================================================================
# AT/INT/tc_name 매핑: lib/report/tc_registry/viola/s12_auto_mat.tsv (DELETE 024~029)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

scenario_12_nfs_mariadb_delete() {
  local scenario_name="12. 고객사 CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 - 리소스 삭제"
  start_scenario_common "$scenario_name" "scenario_12_delete" "delete"

  if ! load_resource_ids; then
    echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
    return 1
  fi

  if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
    if [[ -n "${VIOLA_TC_REPORT_RAW_TSV:-}" ]]; then
      export TC_REPORT_RAW_TSV="$VIOLA_TC_REPORT_RAW_TSV"
    elif [[ -n "${VIOLA_S12_REPORT_RAW_TSV:-}" ]]; then
      export TC_REPORT_RAW_TSV="$VIOLA_S12_REPORT_RAW_TSV"
    fi
    declare -F tc_report_apply_pinned_run_dir_from_env >/dev/null 2>&1 && tc_report_apply_pinned_run_dir_from_env
  fi

  echo "📋 삭제할 시나리오: $SCENARIO_NAME"
  echo "📋 리소스 접두사: $RESOURCE_PREFIX_NAME"
  echo ""
  echo "=================================================="
  echo ""

  export NAMESPACE="$NAMESPACE"

  local storage_class_name="$STORAGE_CLASS_NAME"
  local secret_name="$SECRET_NAME"
  local configmap_name="${CONFIGMAP_NAME:-}"
  [[ -z "$configmap_name" && -n "${RESOURCE_PREFIX_NAME:-}" ]] && configmap_name="${RESOURCE_PREFIX_NAME}-mariadb-persist-cm"
  local sql_job_name="${SQL_CHECK_JOB_NAME:-}"
  [[ -z "$sql_job_name" && -n "${RESOURCE_PREFIX_NAME:-}" ]] && sql_job_name="${RESOURCE_PREFIX_NAME}-mariadb-sql-post-upgrade"
  # 1-기반 인덱스 컨벤션(SERVICE_1_NAME=Headless, SERVICE_2_NAME=ClusterIP)
  # 구버전 ids.env 호환: SERVICE_HEADLESS_NAME / SERVICE_NAME 폴백
  local service_headless_name="${SERVICE_1_NAME:-$SERVICE_HEADLESS_NAME}"
  local service_name="${SERVICE_2_NAME:-$SERVICE_NAME}"
  local statefulset_name="$STATEFULSET_NAME"
  local x_provider_id="$X_PROVIDER_ID"

  # 집계: 1~6 리소스 삭제 + 7 PVC 목록(GET) + 8 scen12 PVC 삭제(0..N건). StorageClass 리소스 자체는 삭제하지 않음.
  local stage_success_count=0
  local pvc_match_count=0

  delete_resource() {
    local display="$1"; local type="$2"; local name="$3"; local endpoint="$4"; local body_optional="$5"; local list_endpoint="$6"; local skip_check="$7"; local quiet="$8"
    ((step_count++))
    if [[ "$quiet" != "true" ]]; then echo "📋 $display"; fi
    start_step_timer "$display"
    local exists=false
    if [[ "$skip_check" == "true" ]]; then exists=true; fi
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

  # 1) StatefulSet 삭제
  local _s_before=$success_count
  delete_resource "1.[AT-VLA-S12-028] StatefulSet 삭제 (delete)" "StatefulSet" "$statefulset_name" "/namespaces/$NAMESPACE/statefulsets/$statefulset_name" ""
  (( success_count > _s_before )) && ((stage_success_count++))

  # 2) 업그레이드 후 SQL 검증 Job 삭제 (create 6-3에서 생성)
  _s_before=$success_count
  delete_resource "2. [AT-VLA-S12-029] Job 삭제 (delete)" "Job" "$sql_job_name" "/namespaces/$NAMESPACE/jobs/$sql_job_name" ""
  (( success_count > _s_before )) && ((stage_success_count++))

  # 3) ClusterIP Service 삭제
  _s_before=$success_count
  delete_resource "3. [AT-VLA-S12-025] Service 삭제 1 (delete)" "Service" "$service_name" "/namespaces/$NAMESPACE/services/$service_name" ""
  (( success_count > _s_before )) && ((stage_success_count++))

  # 4) Headless Service 삭제
  _s_before=$success_count
  delete_resource "4. [AT-VLA-S12-026] Service 삭제 2 (delete)" "Service" "$service_headless_name" "/namespaces/$NAMESPACE/services/$service_headless_name" ""
  (( success_count > _s_before )) && ((stage_success_count++))

  # 5) Secret 삭제
  _s_before=$success_count
  delete_resource "5. [AT-VLA-S12-024] Secret 삭제 (delete)" "Secret" "$secret_name" "/namespaces/$NAMESPACE/secrets/$secret_name" ""
  (( success_count > _s_before )) && ((stage_success_count++))

  # 6) ConfigMap 삭제
  _s_before=$success_count
  delete_resource "6.  [AT-VLA-S12-027] ConfigMap 삭제 (delete)" "ConfigMap" "$configmap_name" "/namespaces/$NAMESPACE/configmaps/$configmap_name" ""
  (( success_count > _s_before )) && ((stage_success_count++))

  # 7) StorageClass 기준 PVC 목록 (8에서 scen12 PVC만 DELETE; PV는 reclaimPolicy에 따름)
  echo "📋 7. StorageClass PVC 목록 조회 (GET)"
  ((step_count++))
  local step_name="7. StorageClass PVC 목록 조회 (GET)"
  echo " 📋 $step_name"
  start_step_timer "$step_name"
  local pvc_list_resp=$(api_get_with_status "/storage-class/$storage_class_name/pvc" "$step_name")
  parse_api_response "$pvc_list_resp"
  local pvc_http="$API_PARSE_HTTP_CODE"
  local pvc_body="$API_PARSE_RESPONSE_BODY"
  local pvc_ok=$(echo "$pvc_body" | jq -r '.success // empty' 2>/dev/null)
  if [[ "$pvc_http" =~ ^(200|201|202)$ && "$pvc_ok" == "true" ]]; then
    echo "$pvc_body" | jq -r '.data[]? | "   · pvc=\(.name), pv=\(.persistentVolume)"' 2>/dev/null
    record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pvc_http" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo "  🎉 $step_name 완료"
    ((success_count++))
    ((stage_success_count++))

    # volumeClaimTemplate name=mariadb-data → PVC: mariadb-data-<STS>-<ordinal>
    local sts_for_pvc="${statefulset_name:-}"
    [[ -z "$sts_for_pvc" && -n "${RESOURCE_PREFIX_NAME:-}" ]] && sts_for_pvc="${RESOURCE_PREFIX_NAME}-mariadb"
    local pvc_name_prefix="mariadb-data-${sts_for_pvc}-"

    if [[ -n "$sts_for_pvc" ]]; then
      pvc_match_count=$(echo "$pvc_body" | jq -r --arg pfx "$pvc_name_prefix" '[.data[]? | select((.name // "") | startswith($pfx))] | length' 2>/dev/null)
      [[ "$pvc_match_count" =~ ^[0-9]+$ ]] || pvc_match_count=0
    else
      pvc_match_count=0
    fi

    echo ""
    if [[ -z "$sts_for_pvc" ]]; then
      echo "  ⚠️ STATEFULSET_NAME(및 접두사 폴백)을 알 수 없어 scen12 전용 PVC 삭제를 건너뜁니다."
    else
      echo "  ℹ️  scen12 전용 PVC만 삭제합니다 (이름 접두사: ${pvc_name_prefix})"
    fi
    echo ""
    echo "--------------------------------------------------"
    echo ""
    if [[ -n "$sts_for_pvc" ]]; then
      while read -r item; do
        [[ -z "$item" ]] && continue
        local pvc_name
        pvc_name=$(echo "$item" | jq -r '.name')
        echo " 📋 8. PVC 삭제 ($pvc_name) (delete)"
        _s_before=$success_count
        delete_resource "8. PVC 삭제 ($pvc_name) (delete)" "PVC" "$pvc_name" "/namespaces/$NAMESPACE/persistentvolumeclaims/$pvc_name" "" "" "true" "true"
        (( success_count > _s_before )) && ((stage_success_count++))
        echo ""
        local max_retry=5
        local attempt=0
        local released=false
        local last_status=""
        while (( attempt < max_retry )); do
          echo "  ⏰ PVC 상태 확인 대기: 30초 (재시도 $((attempt+1))/$max_retry)"
          sleep 30
          local chk_resp=$(api_get_with_status "/storage-class/$storage_class_name/pvc" "PVC 상태 확인")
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
          echo "  ⚠️ PVC가 Bound 상태를 유지합니다(status=$last_status). PV는 스토리지 정책에 따라 별도 정리하세요."
          echo ""
        fi
      done < <(echo "$pvc_body" | jq -c --arg pfx "$pvc_name_prefix" '.data[]? | select((.name // "") | startswith($pfx))' 2>/dev/null)
    fi
  else
    record_failure "$step_name" "$pvc_http" "$pvc_body"
    record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pvc_http" "$pvc_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
    echo "  ❌ $step_name 실패"; ((failure_count++))
  fi
  echo ""
  echo "--------------------------------------------------"
  echo ""

  # 요약: 6(메인) + 1(7 목록) + 8번 PVC 삭제 시도 수(pvc_match_count)
  local scenario_duration=$(end_scenario_timer "$scenario_name")
  local stage_count=$((6 + 1 + pvc_match_count))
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
