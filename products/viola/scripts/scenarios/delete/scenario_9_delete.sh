#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 9: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 (Delete)
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

S9_TEMPLATE_DIR="${S9_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s9}"
TEMPLATE_DIR="$S9_TEMPLATE_DIR"
S9_PV_PVC_WAIT_SEC="${S9_PV_PVC_WAIT_SEC:-20}"
S9_SC_PVC_WAIT_MAX="${S9_SC_PVC_WAIT_MAX:-5}"
S9_SC_PVC_WAIT_SEC="${S9_SC_PVC_WAIT_SEC:-30}"

scenario_9_mariadb_helm_delete() {
	local scenario_name="9. Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 - 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_9_delete" "delete"

	if ! load_resource_ids; then
		echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
		return 1
	fi

	viola_delete_tc_console_only_setup
	vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

	local catalog_id="$CATALOG_ID"
	# create 는 CATALOG_DEPLOYMENT_NAME 으로 저장 — CATALOG_STATEFULSET_NAME 폴백
	local catalog_statefulset_name="${CATALOG_STATEFULSET_NAME:-${CATALOG_DEPLOYMENT_NAME:-}}"
	if [[ -z "$catalog_statefulset_name" && -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
		catalog_statefulset_name="${RESOURCE_PREFIX_NAME}-statefulset-mariadb"
	fi
	export CATALOG_STATEFULSET_NAME="$catalog_statefulset_name"
	local deploy_endpoint
	deploy_endpoint=$(viola_catalog_deploy_helm_endpoint "$catalog_statefulset_name")

	# 메인 6단계 + SC 경로 PVC 삭제 시도(pvc_match_count)
	local stage_base=6
	local stage_success_count=0
	local pvc_match_count=0
	local stage_count=$stage_base

	# 1) Secret 삭제
	viola_delete_step_tracked "1. [AT-VLA-S09-023] (INT-VLA-097) Secret 삭제 (delete)" \
		"Secret" "$SECRET_NAME" "/namespaces/$NAMESPACE/secrets/$SECRET_NAME" "" \
		&& ((stage_success_count++))

	# 2) Catalog Deploy 삭제 (Helm release — Catalog 정의보다 먼저)
	viola_delete_step_tracked "2. [AT-VLA-S09-025] (INT-VLA-099) Catalog statefulset 삭제 (delete)" \
		"Catalog statefulset" "$catalog_statefulset_name" "$deploy_endpoint" "" "" "" "" "true" \
		&& ((stage_success_count++))

	# 3) ServiceCatalog 삭제
	viola_delete_step_tracked "3. [AT-VLA-S09-024] (INT-VLA-098) ServiceCatalog 삭제 (delete)" \
		"ServiceCatalog" "$catalog_id" "/service-catalogs/catalogs/$catalog_id" "" "" "true" \
		&& ((stage_success_count++))

	# 4) PVC/PV 삭제 (static / StorageClass / 생략)
	vl_log_phase_header "4단계: PVC/PV 삭제"

	if [[ -n "${S9_USE_STATIC_PVC:-}" && -n "${PVC_NAME:-}" ]]; then
		echo "  ℹ️  static PV/PVC 경로: $PVC_NAME / ${PV_NAME:-}"
		local _static_ok=true
		viola_delete_step_tracked "  4-1. [AT-VLA-S09-021] PVC 삭제 ($PVC_NAME)" \
			"PVC" "$PVC_NAME" "/namespaces/$NAMESPACE/persistentvolumeclaims/$PVC_NAME" "" "" "true" "true" \
			|| _static_ok=false
		echo ""
		vl_log_wait "PV/PVC 정리 대기 (${S9_PV_PVC_WAIT_SEC}초)"
		sleep "$S9_PV_PVC_WAIT_SEC"
		if [[ -n "${PV_NAME:-}" ]]; then
			viola_delete_step_tracked "  4-2. [AT-VLA-S09-022] PV 삭제 ($PV_NAME)" \
				"PV" "$PV_NAME" "/persistentvolumes/$PV_NAME" "" "" "true" "true" \
				|| _static_ok=false
		fi
		[[ "$_static_ok" == true ]] && ((stage_success_count++))
	elif [[ -n "${STORAGE_CLASS_NAME:-}" ]]; then
		local step_name="4-1. (INT-VLA-096) StorageClass PVC 목록 조회 (GET)"
		local pvc_body="" pvc_pfx
		if viola_storageclass_pvc_list_get "$STORAGE_CLASS_NAME" "$step_name" pvc_body; then
			((stage_success_count++))
			pvc_pfx=$(storage_pvc_prefix_for_catalog_statefulset "$catalog_statefulset_name") || true
			echo "  ℹ️  scen9 전용 PVC만 삭제합니다 (접두사: ${pvc_pfx:-ids 기준})"
			if [[ -n "$pvc_pfx" ]]; then
				echo "$pvc_body" | jq -r --arg p "$pvc_pfx" \
					'.data[]? | select(.name != null and (.name | startswith($p))) | "   · pvc=\(.name), pv=\(.persistentVolume)"' 2>/dev/null
			else
				echo "$pvc_body" | jq -r '.data[]? | "   · pvc=\(.name), pv=\(.persistentVolume)"' 2>/dev/null
			fi
			echo ""
			viola_delete_owned_pvcs_from_sc_body "$STORAGE_CLASS_NAME" "s9" "$pvc_body"
			pvc_match_count=${VIOLA_SC_PVC_MATCH_COUNT:-0}
			if [[ "$pvc_match_count" -eq 0 ]]; then
				echo -e "  ${YELLOW}⚠️ 접두사에 맞는 PVC가 StorageClass 목록에 없습니다. kubectl 등으로 data-<sts>-* PVC 잔존 여부를 확인하세요.${NC}"
			fi
			stage_count=$((stage_base + pvc_match_count))
			stage_success_count=$((stage_success_count + ${VIOLA_SC_PVC_STEP_SUCCESSES:-0}))
		fi
	else
		echo "  ⏭️  StorageClass/PVC 정보 없음 — 4단계 PVC/PV 삭제 생략"
		((stage_success_count++))
	fi
	vl_log_phase_sep

	# 5) StorageClass 삭제 (scen9 전용 SC만)
	vl_log_phase_header "5단계: StorageClass 삭제"
	if [[ -n "${S9_USE_STATIC_PVC:-}" ]]; then
		echo "📋 5. StorageClass 삭제 — static PV/PVC 경로이므로 생략"
		((stage_success_count++))
	elif [[ -n "${STORAGE_CLASS_NAME:-}" ]] && storageclass_is_owned_by_resource_prefix "$STORAGE_CLASS_NAME"; then
		local body_sc_del
		body_sc_del=$(STORAGE_CLASS_NAME="$STORAGE_CLASS_NAME" X_PROVIDER_ID="$X_PROVIDER_ID" \
			envsubst < "$TEMPLATE_DIR/storageclass_delete.json")
		viola_delete_step_tracked "5. [AT-VLA-S09-020] (INT-VLA-096) StorageClass 삭제 (delete)" \
			"StorageClass" "$STORAGE_CLASS_NAME" "/multi-cluster/storage-class" "$body_sc_del" \
			&& ((stage_success_count++))
	else
		echo "📋 5. StorageClass 삭제 — 공유/외부 StorageClass(${STORAGE_CLASS_NAME:-없음})이므로 생략"
		((stage_success_count++))
	fi
	vl_log_phase_sep

	# 6) Job 삭제
	vl_log_phase_header "6단계: Job 삭제"
	viola_delete_step_tracked "6. [AT-VLA-S09-026] (INT-VLA-103) Job 삭제 (delete)" \
		"Job" "$JOB_NAME" "/namespaces/$NAMESPACE/jobs/$JOB_NAME" "" \
		&& ((stage_success_count++))

	local scenario_duration stage_failure_count _success
	scenario_duration=$(end_scenario_timer "$scenario_name")
	stage_failure_count=$((stage_count - stage_success_count))

	print_scenario_result "$scenario_name" "$scenario_duration" "$stage_count" "$stage_success_count" "$stage_failure_count"

	_success=0
	[[ $stage_failure_count -eq 0 ]] && _success=1

	unset TC_REPORT_CONSOLE_ONLY
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
