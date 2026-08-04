#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 11: 고객사 CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 (Delete)
# =============================================================================
# AT/INT/tc_name 매핑: report/tc_registry/viola/s11_auto_mat.tsv (DELETE 024~029)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

scenario_11_csi_mariadb_delete() {
	local scenario_name="11. 고객사 CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 - 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_11_delete" "delete"

	if ! load_resource_ids; then
		echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
		return 1
	fi

	viola_delete_tc_console_only_setup
	vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

	local storage_class_name="$STORAGE_CLASS_NAME"
	local configmap_name="${CONFIGMAP_NAME:-}"
	[[ -z "$configmap_name" && -n "${RESOURCE_PREFIX_NAME:-}" ]] && configmap_name="${RESOURCE_PREFIX_NAME}-mariadb-persist-cm"
	local sql_job_name="${SQL_CHECK_JOB_NAME:-}"
	[[ -z "$sql_job_name" && -n "${RESOURCE_PREFIX_NAME:-}" ]] && sql_job_name="${RESOURCE_PREFIX_NAME}-mariadb-sql-post-upgrade"
	local service_headless_name="${SERVICE_1_NAME:-$SERVICE_HEADLESS_NAME}"
	local service_name="${SERVICE_2_NAME:-$SERVICE_NAME}"
	local statefulset_name="$STATEFULSET_NAME"

	local stage_success_count=0
	local pvc_match_count=0

	viola_delete_step_tracked "1. [AT-VLA-S11-028] StatefulSet 삭제 (delete)" \
		"StatefulSet" "$statefulset_name" "/namespaces/$NAMESPACE/statefulsets/$statefulset_name" "" \
		&& ((stage_success_count++))

	viola_delete_step_tracked "2. [AT-VLA-S11-029] Job 삭제 (delete)" \
		"Job" "$sql_job_name" "/namespaces/$NAMESPACE/jobs/$sql_job_name" "" \
		&& ((stage_success_count++))

	viola_delete_step_tracked "3. [AT-VLA-S11-025] Service 삭제 1 (delete)" \
		"Service" "$service_name" "/namespaces/$NAMESPACE/services/$service_name" "" \
		&& ((stage_success_count++))

	viola_delete_step_tracked "4. [AT-VLA-S11-026] Service 삭제 2 (delete)" \
		"Service" "$service_headless_name" "/namespaces/$NAMESPACE/services/$service_headless_name" "" \
		&& ((stage_success_count++))

	viola_delete_step_tracked "5. [AT-VLA-S11-024] Secret 삭제 (delete)" \
		"Secret" "$SECRET_NAME" "/namespaces/$NAMESPACE/secrets/$SECRET_NAME" "" \
		&& ((stage_success_count++))

	viola_delete_step_tracked "6. [AT-VLA-S11-027] ConfigMap 삭제 (delete)" \
		"ConfigMap" "$configmap_name" "/namespaces/$NAMESPACE/configmaps/$configmap_name" "" \
		&& ((stage_success_count++))

	vl_log_phase_header "7단계: StorageClass PVC 목록 조회"
	if [[ -z "${storage_class_name:-}" ]]; then
		echo "  ⏭️  StorageClass 정보 없음 — 7~8단계 PVC 삭제 생략"
		((stage_success_count++))
	else
		local step_name="7. StorageClass PVC 목록 조회 (GET)"
		local pvc_body="" pvc_name_prefix
		if viola_storageclass_pvc_list_get "$storage_class_name" "$step_name" pvc_body; then
			((stage_success_count++))
			echo "$pvc_body" | jq -r '.data[]? | "   · pvc=\(.name), pv=\(.persistentVolume)"' 2>/dev/null
			pvc_name_prefix=$(storage_pvc_prefix_for_mariadb_sts "$statefulset_name") || true
			echo ""
			if [[ -z "$pvc_name_prefix" ]]; then
				echo "  ⚠️ STATEFULSET_NAME(및 접두사 폴백)을 알 수 없어 scen11 전용 PVC 삭제를 건너뜁니다."
			else
				echo "  ℹ️  scen11 전용 PVC만 삭제합니다 (이름 접두사: ${pvc_name_prefix})"
			fi
			vl_log_phase_sep
			viola_delete_owned_pvcs_from_sc_body "$storage_class_name" "s11" "$pvc_body"
			pvc_match_count=${VIOLA_SC_PVC_MATCH_COUNT:-0}
			stage_success_count=$((stage_success_count + ${VIOLA_SC_PVC_STEP_SUCCESSES:-0}))
		fi
	fi
	vl_log_phase_sep

	local scenario_duration stage_count stage_failure_count _success
	scenario_duration=$(end_scenario_timer "$scenario_name")
	stage_count=$((6 + 1 + pvc_match_count))
	stage_failure_count=$((stage_count - stage_success_count))

	print_scenario_result "$scenario_name" "$scenario_duration" "$stage_count" "$stage_success_count" "$stage_failure_count"

	_success=0
	[[ $stage_failure_count -eq 0 ]] && _success=1

	unset TC_REPORT_CONSOLE_ONLY
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
