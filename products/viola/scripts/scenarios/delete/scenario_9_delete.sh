#!/bin/bash
# =============================================================================
# 시나리오 9: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 - 리소스 삭제
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

S9_TEMPLATE_DIR="${S9_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s9}"
S9_SC_PVC_WAIT_MAX="${S9_SC_PVC_WAIT_MAX:-5}"
S9_SC_PVC_WAIT_SEC="${S9_SC_PVC_WAIT_SEC:-30}"

# -----------------------------------------------------------------------------
# Step 결과 · API
# -----------------------------------------------------------------------------

_s9d_line() {
	local kind="$1" int_id="$2" at_id="$3" title="$4"
	case "$kind" in
		PASS) printf '  ✅ PASS | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		FAIL) printf '  ❌ FAIL | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
		SKIP) printf '  ⚠️ SKIP | %s | %s | %s\n' "$int_id" "$at_id" "$title" ;;
	esac
}

_s9d_skip() {
	local int_id="$1" at_id="$2" title="$3" message="$4"
	echo "  📄 확인 결과"
	viola_api_kv_line "message" "$message"
	echo ""
	((skip_count++)) || true
	_s9d_line SKIP "$int_id" "$at_id" "$title"
}

_s9d_fail() {
	local step_name="$1" http_code="$2" detail="$3" int_id="$4" at_id="$5" title="$6"
	((failure_count++))
	record_failure "$step_name" "$http_code" "$detail"
	if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" == "1" ]]; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
	else
		viola_parse_api_failure "$http_code" "${detail:-}"
		if declare -f _vl_log_api_emit_failure_block &>/dev/null; then
			_vl_log_api_emit_failure_block "$http_code" "$VIOLA_FAIL_RESULT_CODE" "$VIOLA_FAIL_SUCCESS" "$VIOLA_FAIL_RAW_MESSAGE"
		fi
	fi
	_s9d_line FAIL "$int_id" "$at_id" "$title"
}

_s9d_quiet_get() {
	local endpoint="$1" label="$2"
	local resp saved_quiet="${VL_API_PRINT_QUIET:-}"
	VL_API_PRINT_QUIET=1
	resp=$(api_get_with_status "$endpoint" "$label")
	parse_api_response "$resp"
	if [[ -n "$saved_quiet" ]]; then
		VL_API_PRINT_QUIET="$saved_quiet"
	else
		unset VL_API_PRINT_QUIET
	fi
	S9D_GET_HTTP="$API_PARSE_HTTP_CODE"
	S9D_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

_s9d_resolve_endpoint() {
	local resource_type="$1" resource_name="$2"
	case "$resource_type" in
		CatalogStatefulset) viola_catalog_deploy_helm_endpoint "$resource_name" ;;
		ServiceCatalog) echo "/service-catalogs/catalogs/$resource_name" ;;
		StorageClass) echo "/storage-class/$resource_name" ;;
		*) get_delete_endpoint "$resource_type" "$resource_name" || true ;;
	esac
}

_s9d_delete_storageclass() {
	local sc_name="$1" step_name="$2" body_json
	export STORAGE_CLASS_NAME="$sc_name"
	export X_PROVIDER_ID="${X_PROVIDER_ID:-}"
	body_json=$(STORAGE_CLASS_NAME="$sc_name" X_PROVIDER_ID="$X_PROVIDER_ID" \
		envsubst < "$S9_TEMPLATE_DIR/storageclass_delete.json")
	delete_multi_cluster_with_body "/multi-cluster/storage-class" "$body_json" "$step_name" "$sc_name" "StorageClass"
}

# GET(무음) → DELETE. 결과: PASS/FAIL/SKIP | INT | AT | 제목
_s9d_one() {
	local tc_title="$1" resource_type="$2" resource_name="$3" at_id="$4" int_id="$5" phase_no="$6"
	local title="$tc_title"
	local step_delete="[${at_id}] ${title}"
	local api_endpoint ts

	((step_count++))
	vl_log_phase_header "${phase_no}.(${int_id}) ${title}"
	echo ""

	if [[ -z "$resource_name" ]]; then
		_s9d_skip "$int_id" "$at_id" "$title" "ids.env에 저장된 ID가 없어 삭제를 건너뜁니다."
		return 0
	fi

	api_endpoint=$(_s9d_resolve_endpoint "$resource_type" "$resource_name")
	if [[ -z "$api_endpoint" ]]; then
		_s9d_fail "$step_delete" "422" "지원하지 않는 리소스 타입" "$int_id" "$at_id" "$title"
		return 1
	fi

	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_delete"
	ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	_s9d_quiet_get "$api_endpoint" "$step_delete"

	if ! api_response_body_success "$S9D_GET_BODY"; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		end_step_timer "$step_delete" >/dev/null || true
		_s9d_skip "$int_id" "$at_id" "$title" "조회된 리소스가 없어 삭제를 건너뜁니다."
		return 0
	fi

	record_step_result "$step_delete" "true" "$(end_step_timer "$step_delete")" "$S9D_GET_HTTP" "" "$ts"
	export VL_LOG_STEP_OPEN_DONE=1

	case "$resource_type" in
		CatalogStatefulset|ServiceCatalog)
			if call_api_delete_with_parsing "$api_endpoint" "$step_delete" "$resource_name"; then
				((success_count++))
				_s9d_line PASS "$int_id" "$at_id" "$title"
				return 0
			fi
			;;
		*)
			if delete_single_resource "$resource_type" "$resource_name" "$step_delete"; then
				((success_count++))
				_s9d_line PASS "$int_id" "$at_id" "$title"
				return 0
			fi
			;;
	esac

	((failure_count++))
	unset VL_LOG_API_FAIL_SUMMARY_DONE
	_s9d_line FAIL "$int_id" "$at_id" "$title"
	return 1
}

# -----------------------------------------------------------------------------
# PVC/PV · StorageClass
# -----------------------------------------------------------------------------

_s9d_phase_pass() {
	local step_name="$1" http_code="$2" ts="$3" int_id="$4" title="$5"
	record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
	((success_count++))
	echo ""
	printf '  ✅ PASS | %s | %s\n' "$int_id" "$title"
}

_s9d_phase_fail() {
	local step_name="$1" http_code="$2" detail="$3" ts="$4" int_id="$5" title="$6"
	record_failure "$step_name" "$http_code" "$detail"
	record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$detail" "$ts"
	((failure_count++))
	unset VL_LOG_API_FAIL_SUMMARY_DONE
	echo ""
	printf '  ❌ FAIL | %s | %s\n' "$int_id" "$title"
}

_s9d_phase_summary() {
	local ok="$1" int_id="$2" title="$3"
	if [[ "$ok" == true ]]; then
		printf '  ✅ PASS | %s | %s\n' "$int_id" "$title"
	else
		printf '  ❌ FAIL | %s | %s\n' "$int_id" "$title"
	fi
}

_s9d_at_pass() {
	local at_id="$1"
	echo ""
	printf '  ✅ PASS | %s\n' "$at_id"
	echo ""
	echo ""
}

_s9d_at_fail() {
	local at_id="$1"
	echo ""
	echo ""
	printf '  ❌ FAIL | %s\n' "$at_id"
	echo ""
	echo ""
}

_s9d_empty_dash() {
	local v="$1"
	[[ -n "$v" && "$v" != "null" ]] && printf '%s' "$v" || printf '-'
}

# 4-N. [AT] 제목 → DELETE. PASS는 호출측에서 대기 후 출력
_s9d_sub_delete() {
	local sub_no="$1" at_id="$2" title="$3" resource_type="$4" resource_name="$5"
	local step_name="${sub_no}. [${at_id}] ${title}"
	local api_endpoint ts

	((step_count++))
	echo "$step_name"
	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')

	api_endpoint=$(_s9d_resolve_endpoint "$resource_type" "$resource_name")
	if [[ -z "$api_endpoint" || -z "$resource_name" ]]; then
		_s9d_at_fail "$at_id"
		record_failure "$step_name" "422" "삭제 대상 없음"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "422" "삭제 대상 없음" "$ts"
		((failure_count++))
		return 1
	fi

	export VL_API_RESOURCE_NAME="$resource_name"
	if call_api_delete_with_parsing "$api_endpoint" "$step_name" "$resource_name"; then
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-200}" "" "$ts"
		((success_count++))
		unset VL_API_RESOURCE_NAME
		return 0
	fi
	record_failure "$step_name" "${LAST_FAILURE_HTTP_CODE:-}" "${LAST_FAILURE_MESSAGE:-}"
	record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" \
		"${LAST_FAILURE_HTTP_CODE:-}" "${LAST_FAILURE_MESSAGE:-}" "$ts"
	((failure_count++))
	unset VL_LOG_API_FAIL_SUMMARY_DONE
	unset VL_API_RESOURCE_NAME
	_s9d_at_fail "$at_id"
	return 1
}

# 삭제 후 상태 확인: 30초 간격 × 최대 5회. 조회 실패/목록에서 사라지면 성공.
# kind=PVC|PV, name, sc_name(PVC+SC 경로일 때만)
_s9d_wait_gone() {
	local kind="$1" name="$2" sc_name="${3:-}"
	local max_retry="${S9_SC_PVC_WAIT_MAX:-5}"
	local wait_sec="${S9_SC_PVC_WAIT_SEC:-30}"
	local attempt=0 saved_quiet="${VL_API_PRINT_QUIET:-}"

	echo "  ⏳ ${kind} 삭제 상태 확인 중... (${wait_sec}초 간격, 최대 ${max_retry}회)"
	while (( attempt < max_retry )); do
		sleep "$wait_sec"
		if [[ "$kind" == "PVC" && -n "$sc_name" ]]; then
			local chk_resp chk_body hit
			VL_API_PRINT_QUIET=1
			chk_resp=$(storageclass_fetch_pvcs "$sc_name" "PVC 상태 확인")
			parse_api_response "$chk_resp"
			chk_body="$API_PARSE_RESPONSE_BODY"
			if [[ -n "$saved_quiet" ]]; then
				VL_API_PRINT_QUIET="$saved_quiet"
			else
				unset VL_API_PRINT_QUIET
			fi
			hit=$(echo "$chk_body" | jq -r --arg n "$name" \
				'.data[]? | select(.name == $n) | .name // empty' 2>/dev/null)
			[[ -z "$hit" || "$hit" == "null" ]] && return 0
		elif [[ "$kind" == "PVC" ]]; then
			_s9d_quiet_get "/namespaces/$NAMESPACE/persistentvolumeclaims/$name" "PVC 상태 확인"
			if ! api_response_body_success "$S9D_GET_BODY"; then
				unset VL_LOG_API_FAIL_SUMMARY_DONE
				return 0
			fi
		else
			_s9d_quiet_get "/persistentvolumes/$name" "PV 상태 확인"
			if ! api_response_body_success "$S9D_GET_BODY"; then
				unset VL_LOG_API_FAIL_SUMMARY_DONE
				return 0
			fi
		fi
		((attempt++))
	done
	echo -e "  ${YELLOW}⚠️ 최대 재시도 후에도 ${kind}가 남아 있습니다 (${name}).${NC}"
	return 0
}

_s9d_pvc_pv_open() {
	local phase_no="$1" prefix="${2:--}"
	vl_log_phase_header "${phase_no}.(INT-VLA-096) MariaDB PVC/PV 삭제"
	echo ""
	echo "  ℹ️ 시나리오 9에서 생성된 PVC/PV만 삭제합니다."
	viola_api_kv_line "prefix" "$prefix"
	echo ""
}

_s9d_pvc_pv_pass_empty() {
	local step_name="$1" ts="$2" message="${3:-접두사와 일치하는 PVC가 없습니다.}"
	echo "  📄 확인 결과"
	viola_api_kv_line "message" "$message"
	echo ""
	echo "  ℹ️ 삭제할 PVC/PV가 없어 삭제를 건너뜁니다."
	_s9d_phase_pass "$step_name" "200" "$ts" "INT-VLA-096" "MariaDB PVC/PV 삭제"
}

_s9d_pvc_pv_delete_matches() {
	local phase_no="$1"
	shift
	local -a match_items=("$@")
	local int_id="INT-VLA-096" title="MariaDB PVC/PV 삭제"
	local sub=0 ok=true item pvc_name pv_name sc_for_wait=""

	[[ -n "${STORAGE_CLASS_NAME:-}" && -z "${S9_USE_STATIC_PVC:-}" ]] && sc_for_wait="$STORAGE_CLASS_NAME"

	echo "  🔍 삭제 대상 PVC/PV 확인 중..."
	echo ""

	for item in "${match_items[@]}"; do
		pvc_name=$(echo "$item" | jq -r '.name // empty')
		pv_name=$(echo "$item" | jq -r '.persistentVolume // empty')
		[[ -z "$pvc_name" || "$pvc_name" == "null" ]] && continue

		echo "  📄 확인 결과"
		viola_api_kv_line "pvc" "$pvc_name"
		viola_api_kv_line "pv" "$(_s9d_empty_dash "$pv_name")"
		echo ""

		((sub++))
		if _s9d_sub_delete "${phase_no}-${sub}" "AT-VLA-S09-021" \
			"MariaDB용 PVC 삭제 (DELETE)" "PVC" "$pvc_name"; then
			_s9d_wait_gone "PVC" "$pvc_name" "$sc_for_wait"
			_s9d_at_pass "AT-VLA-S09-021"
		else
			ok=false
		fi

		if storage_pvc_should_delete_bound_pv "s9" \
			&& [[ -n "$pv_name" && "$pv_name" != "null" ]]; then
			((sub++))
			if _s9d_sub_delete "${phase_no}-${sub}" "AT-VLA-S09-022" \
				"MariaDB용 PV 삭제 (DELETE)" "PV" "$pv_name"; then
				_s9d_wait_gone "PV" "$pv_name"
				_s9d_at_pass "AT-VLA-S09-022"
			else
				ok=false
			fi
		fi
	done

	_s9d_phase_summary "$ok" "$int_id" "$title"
	[[ "$ok" == true ]]
}

_s9d_static_pvc_pv() {
	local -n _phase_num=$1
	local step_name="[AT-VLA-S09-021] MariaDB PVC/PV 삭제"
	local ts match_json

	((_phase_num++))
	_s9d_pvc_pv_open "$_phase_num" "${PVC_NAME:-}"

	if [[ -z "${PVC_NAME:-}" ]]; then
		((step_count++))
		export VL_LOG_STEP_OPEN_DONE=1
		start_step_timer "$step_name"
		ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
		_s9d_pvc_pv_pass_empty "$step_name" "$ts"
		return 0
	fi

	match_json=$(jq -nc --arg n "$PVC_NAME" --arg pv "${PV_NAME:-}" \
		'{name:$n, persistentVolume:(if $pv == "" then null else $pv end)}')
	_s9d_pvc_pv_delete_matches "$_phase_num" "$match_json"
}

_s9d_sc_pvc_pv() {
	local -n _phase_num=$1
	local catalog_sts="$2"
	local int_id="INT-VLA-096" title="MariaDB PVC/PV 삭제"
	local step_name="[AT-VLA-S09-021] ${title}"
	local ts pvc_body="" pvc_pfx item
	local -a matches=()

	((_phase_num++))
	pvc_pfx=$(storage_pvc_prefix_for_catalog_statefulset "$catalog_sts") || true
	_s9d_pvc_pv_open "$_phase_num" "${pvc_pfx:--}"

	_s9d_quiet_get "/storage-class/$STORAGE_CLASS_NAME/pvc" "$step_name"
	if ! api_response_body_success "$S9D_GET_BODY"; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		((step_count++))
		export VL_LOG_STEP_OPEN_DONE=1
		start_step_timer "$step_name"
		ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
		echo "  📄 확인 결과"
		viola_api_kv_line "message" "StorageClass PVC 목록 조회에 실패했습니다."
		_s9d_phase_fail "$step_name" "${S9D_GET_HTTP:-}" "${S9D_GET_BODY:-}" "$ts" "$int_id" "$title"
		return 1
	fi
	pvc_body="$S9D_GET_BODY"

	while read -r item; do
		[[ -z "$item" ]] && continue
		local pvc_name
		pvc_name=$(echo "$item" | jq -r '.name // empty')
		storage_pvc_is_owned_from_ids "$pvc_name" "s9" || continue
		matches+=("$item")
	done < <(echo "$pvc_body" | jq -c '.data[]?' 2>/dev/null)

	if [[ ${#matches[@]} -eq 0 ]]; then
		((step_count++))
		export VL_LOG_STEP_OPEN_DONE=1
		start_step_timer "$step_name"
		ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
		_s9d_pvc_pv_pass_empty "$step_name" "$ts"
		return 0
	fi

	_s9d_pvc_pv_delete_matches "$_phase_num" "${matches[@]}"
}

_s9d_pvc_pv_omit() {
	local -n _phase_num=$1
	local step_name="[AT-VLA-S09-021] MariaDB PVC/PV 삭제"
	local ts

	((_phase_num++))
	_s9d_pvc_pv_open "$_phase_num" "-"
	((step_count++))
	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	_s9d_pvc_pv_pass_empty "$step_name" "$ts" "StorageClass/PVC 정보가 없습니다."
}

_s9d_sc_skip() {
	local step_name="$1" ts="$2" int_id="$3" title="$4"
	local sc_name="$5" sc_type="$6" info_msg="$7" http_code="${8:-200}"
	echo "  📄 확인 결과"
	viola_api_kv_line "storageClass" "$sc_name"
	viola_api_kv_line "type" "$sc_type"
	echo ""
	echo "  ℹ️ ${info_msg}"
	_s9d_phase_pass "$step_name" "$http_code" "$ts" "$int_id" "$title"
}

_s9d_storageclass_delete() {
	local phase_no="$1"
	local int_id="INT-VLA-096"
	local title="StorageClass 삭제"
	local step_name="[AT-VLA-S09-020] ${title}"
	local ts

	((step_count++))
	vl_log_phase_header "${phase_no}.(${int_id}) ${title}"
	echo ""
	export VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')

	if [[ -n "${S9_USE_STATIC_PVC:-}" ]]; then
		_s9d_sc_skip "$step_name" "$ts" "$int_id" "$title" \
			"${STORAGE_CLASS_NAME:--}" "static PV/PVC 경로" \
			"static PV/PVC 경로이므로 삭제를 건너뜁니다."
		return 0
	fi

	if [[ -z "${STORAGE_CLASS_NAME:-}" ]]; then
		_s9d_sc_skip "$step_name" "$ts" "$int_id" "$title" \
			"-" "없음" "StorageClass 정보가 없어 삭제를 건너뜁니다."
		return 0
	fi

	if ! storageclass_is_owned_by_resource_prefix "$STORAGE_CLASS_NAME"; then
		_s9d_sc_skip "$step_name" "$ts" "$int_id" "$title" \
			"$STORAGE_CLASS_NAME" "공유/외부 StorageClass" \
			"공유/외부 StorageClass이므로 삭제를 건너뜁니다."
		return 0
	fi

	_s9d_quiet_get "/storage-class/$STORAGE_CLASS_NAME" "$step_name"
	if ! api_response_body_success "$S9D_GET_BODY"; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		_s9d_sc_skip "$step_name" "$ts" "$int_id" "$title" \
			"$STORAGE_CLASS_NAME" "시나리오 전용 StorageClass" \
			"조회된 StorageClass가 없어 삭제를 건너뜁니다." "${S9D_GET_HTTP:-200}"
		return 0
	fi

	if _s9d_delete_storageclass "$STORAGE_CLASS_NAME" "$step_name"; then
		_s9d_phase_pass "$step_name" "${LAST_HTTP_CODE:-200}" "$ts" "$int_id" "$title"
		return 0
	fi
	_s9d_phase_fail "$step_name" "${LAST_FAILURE_HTTP_CODE:-500}" "${LAST_FAILURE_MESSAGE:-StorageClass 삭제 실패}" \
		"$ts" "$int_id" "$title"
	return 1
}

# =============================================================================
# 시나리오 9 삭제
# =============================================================================

scenario_9_mariadb_helm_delete() {
	local scenario_name="9. Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 - 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_9_delete" "delete"
	export VL_LOG_OMIT_API_STEP_FAIL=1

	unset TC_REPORT_CONSOLE_ONLY TC_REPORT_RAW_TSV TC_REPORT_RUN_DIR \
		TC_REPORT_FINAL_CSV TC_REPORT_API_CSV TC_REPORT_POST_CSV

	if ! load_resource_ids 9; then
		echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
		return 1
	fi

	vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"

	# create 는 CATALOG_DEPLOYMENT_NAME 으로 저장 — CATALOG_STATEFULSET_NAME 폴백
	local catalog_statefulset_name="${CATALOG_STATEFULSET_NAME:-${CATALOG_DEPLOYMENT_NAME:-}}"
	if [[ -z "$catalog_statefulset_name" && -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
		catalog_statefulset_name="${RESOURCE_PREFIX_NAME}-statefulset-mariadb"
	fi
	export CATALOG_STATEFULSET_NAME="$catalog_statefulset_name"

	local phase_num=0 item
	# tc_title:type:name:AT:INT — 의존성 역순
	for item in \
		"MariaDB Secret 삭제 (DELETE):Secret:${SECRET_NAME:-}:AT-VLA-S09-023:INT-VLA-097" \
		"카탈로그 설치 삭제 (DELETE):CatalogStatefulset:${catalog_statefulset_name}:AT-VLA-S09-025:INT-VLA-099" \
		"카탈로그 삭제 (DELETE):ServiceCatalog:${CATALOG_ID:-}:AT-VLA-S09-024:INT-VLA-098"
	do
		local tc_title resource_type resource_name at_id int_id
		IFS=':' read -r tc_title resource_type resource_name at_id int_id <<< "$item"
		((phase_num++))
		_s9d_one "$tc_title" "$resource_type" "$resource_name" "$at_id" "$int_id" "$phase_num"
	done

	if [[ -n "${S9_USE_STATIC_PVC:-}" && -n "${PVC_NAME:-}" ]]; then
		_s9d_static_pvc_pv phase_num
	elif [[ -n "${STORAGE_CLASS_NAME:-}" ]]; then
		_s9d_sc_pvc_pv phase_num "$catalog_statefulset_name"
	else
		_s9d_pvc_pv_omit phase_num
	fi

	((phase_num++))
	_s9d_storageclass_delete "$phase_num"

	((phase_num++))
	_s9d_one "DB 추가 Job 삭제 (DELETE)" "Job" "${JOB_NAME:-}" \
		"AT-VLA-S09-026" "INT-VLA-103" "$phase_num"

	local duration _success=0
	duration=$(end_scenario_timer "$scenario_name")
	print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count" "$skip_count"
	[[ $failure_count -eq 0 ]] && _success=1
	unset VL_LOG_OMIT_API_STEP_FAIL
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
