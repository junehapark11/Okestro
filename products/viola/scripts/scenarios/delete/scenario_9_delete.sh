#!/bin/bash
# =============================================================================
# 시나리오 9: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 - 리소스 삭제
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

# -----------------------------------------------------------------------------
# Step 결과 · API
# -----------------------------------------------------------------------------

_s9d_line() { vl_log_delete_tc_line "$@"; }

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
		*) get_delete_endpoint "$resource_type" "$resource_name" || true ;;
	esac
}

_s9d_del_resolved() {
	local name="$1" step="$2"
	call_api_delete_with_parsing "${_S9D_RESOLVED_EP:-}" "$step" "$name" || return 1
	declare -f drop_ids_entry_for_resource >/dev/null 2>&1 && drop_ids_entry_for_resource "${_S9D_RESOLVED_TYPE:-}" "$name"
	return 0
}

# GET(무음) → DELETE. 결과: PASS/FAIL/SKIP | INT | AT | 제목
_s9d_one() {
	local tc_title="$1" resource_type="$2" resource_name="$3" at_id="$4" int_id="$5" phase_no="$6"
	local custom_fn="" api_endpoint=""
	api_endpoint=$(_s9d_resolve_endpoint "$resource_type" "${resource_name:-}")
	case "$resource_type" in
		CatalogStatefulset)
			# ids 키는 CATALOG_DEPLOYMENT_NAME → CatalogDeploy
			resource_type="CatalogDeploy"
			custom_fn=_s9d_del_resolved
			export _S9D_RESOLVED_EP="$api_endpoint"
			export _S9D_RESOLVED_TYPE="CatalogDeploy"
			;;
		ServiceCatalog)
			custom_fn=_s9d_del_resolved
			export _S9D_RESOLVED_EP="$api_endpoint"
			export _S9D_RESOLVED_TYPE="$resource_type"
			;;
	esac
	vl_log_delete_tc_one "$tc_title" "$resource_type" "$resource_name" "$at_id" "$int_id" "$phase_no" "$custom_fn" "$api_endpoint"
}

_s9d_skip() {
	local int_id="$1" at_id="$2" title="$3" message="$4"
	echo "  📄 확인 결과"
	viola_api_kv_line "message" "$message"
	echo ""
	((skip_count++)) || true
	_s9d_line SKIP "$int_id" "$at_id" "$title"
}

_s9d_fail_tc() {
	local step_name="$1" http_code="$2" detail="$3" int_id="$4" at_id="$5" title="$6"
	((failure_count++))
	record_failure "$step_name" "$http_code" "$detail"
	if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" == "1" ]]; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
	else
		viola_parse_api_failure "$http_code" "${detail:-}"
		declare -f _vl_log_api_emit_failure_block &>/dev/null && \
			_vl_log_api_emit_failure_block "$http_code" "$VIOLA_FAIL_RESULT_CODE" "$VIOLA_FAIL_SUCCESS" "$VIOLA_FAIL_RAW_MESSAGE"
	fi
	_s9d_line FAIL "$int_id" "$at_id" "$title"
}

# -----------------------------------------------------------------------------
# PVC/PV
# -----------------------------------------------------------------------------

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
		declare -f drop_ids_entry_for_resource >/dev/null 2>&1 && drop_ids_entry_for_resource "$resource_type" "$resource_name"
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

# $1=phase_num  $2=1이면 static PV도 삭제, 0이면 PVC만
# AT-VLA-S09-020 / INT-VLA-096 = PVC (SC·static 공통)
# AT-VLA-S09-021 / INT-VLA-096 = static PV 만
_s9d_pvc_pv_delete_matches() {
	local -n _phase_num=$1
	local delete_pv="${2:-0}"
	shift 2
	local -a match_items=("$@")
	local int_id="INT-VLA-096"
	local pvc_at="AT-VLA-S09-020" pv_at="AT-VLA-S09-021"
	local pvc_title="MariaDB용 PVC 삭제 (DELETE)"
	local pv_title="MariaDB용 PV 삭제 (DELETE)"
	local ok=true item pvc_name pv_name

	for item in "${match_items[@]}"; do
		pvc_name=$(echo "$item" | jq -r '.name // empty')
		pv_name=$(echo "$item" | jq -r '.persistentVolume // empty')
		[[ -z "$pvc_name" || "$pvc_name" == "null" ]] && continue

		((_phase_num++))
		if ! _s9d_one "$pvc_title" "PVC" "$pvc_name" "$pvc_at" "$int_id" "$_phase_num"; then
			ok=false
		fi

		if [[ "$delete_pv" == "1" ]] \
			&& [[ -n "$pv_name" && "$pv_name" != "null" ]]; then
			((_phase_num++))
			if ! _s9d_one "$pv_title" "PV" "$pv_name" "$pv_at" "$int_id" "$_phase_num"; then
				ok=false
			fi
		fi
	done
	[[ "$ok" == true ]]
}

_s9d_static_pvc_pv() {
	local -n _phase_num=$1
	local int_id="INT-VLA-096" at_id="AT-VLA-S09-020"
	local title="MariaDB용 PVC 삭제 (DELETE)"
	local match_json

	if [[ -z "${PVC_NAME:-}" ]]; then
		((_phase_num++))
		((step_count++)) || true
		vl_log_phase_header "${_phase_num}.(${int_id}) ${title}"
		echo ""
		_s9d_skip "$int_id" "$at_id" "$title" "PVC 정보가 없습니다."
		return 0
	fi

	match_json=$(jq -nc --arg n "$PVC_NAME" --arg pv "${PV_NAME:-}" \
		'{name:$n, persistentVolume:(if $pv == "" then null else $pv end)}')
	_s9d_pvc_pv_delete_matches "$1" 1 "$match_json"
}

_s9d_sc_pvc_pv() {
	local -n _phase_num=$1
	local catalog_sts="$2"
	local int_id="INT-VLA-096" at_id="AT-VLA-S09-020"
	local title="MariaDB용 PVC 삭제 (DELETE)"
	local pvc_body="" pvc_pfx item
	local -a matches=()

	pvc_pfx=$(storage_pvc_prefix_for_catalog_statefulset "$catalog_sts") || true

	_s9d_quiet_get "/storage-class/$STORAGE_CLASS_NAME/pvc" "$title"
	if ! api_response_body_success "$S9D_GET_BODY"; then
		unset VL_LOG_API_FAIL_SUMMARY_DONE
		((_phase_num++))
		((step_count++)) || true
		vl_log_phase_header "${_phase_num}.(${int_id}) ${title}"
		echo ""
		_s9d_fail_tc "$title" "${S9D_GET_HTTP:-}" "${S9D_GET_BODY:-}" "$int_id" "$at_id" "$title"
		return 1
	fi
	pvc_body="$S9D_GET_BODY"

	while read -r item; do
		[[ -z "$item" ]] && continue
		local pvc_name
		pvc_name=$(echo "$item" | jq -r '.name // empty')
		[[ -z "$pvc_name" || "$pvc_name" == "null" ]] && continue
		storage_pvc_is_owned_from_ids "$pvc_name" "s9" || continue
		matches+=("$item")
	done < <(echo "$pvc_body" | jq -c '.data[]?' 2>/dev/null)

	if [[ ${#matches[@]} -eq 0 ]]; then
		((_phase_num++))
		((step_count++)) || true
		vl_log_phase_header "${_phase_num}.(${int_id}) ${title}"
		echo ""
		_s9d_skip "$int_id" "$at_id" "$title" \
			"접두사(${pvc_pfx:--})와 일치하는 PVC가 없습니다."
		return 0
	fi

	_s9d_pvc_pv_delete_matches "$1" 0 "${matches[@]}"
}

_s9d_pvc_pv_omit() {
	local -n _phase_num=$1
	local int_id="INT-VLA-096" at_id="AT-VLA-S09-020"
	local title="MariaDB용 PVC 삭제 (DELETE)"

	((_phase_num++))
	((step_count++)) || true
	vl_log_phase_header "${_phase_num}.(${int_id}) ${title}"
	echo ""
	_s9d_skip "$int_id" "$at_id" "$title" "StorageClass/PVC 정보가 없습니다."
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

	_s9_delete_one_run() {
		vl_log_delete_show_target "$SCENARIO_NAME" "$RESOURCE_PREFIX_NAME"
		local _fail_before=${failure_count:-0}

		local catalog_statefulset_name="${CATALOG_STATEFULSET_NAME:-${CATALOG_DEPLOYMENT_NAME:-}}"
		# 이전 create/다른 run에서 남은 설치 이름은 쓰지 않음
		if [[ -n "${RESOURCE_PREFIX_NAME:-}" ]]; then
			if [[ -z "$catalog_statefulset_name" \
				|| "$catalog_statefulset_name" != "${RESOURCE_PREFIX_NAME}"* ]]; then
				catalog_statefulset_name="${RESOURCE_PREFIX_NAME}-statefulset-mariadb"
			fi
		fi
		export CATALOG_STATEFULSET_NAME="$catalog_statefulset_name"
		export CATALOG_DEPLOYMENT_NAME="$catalog_statefulset_name"

		local phase_num=0 item tc_title resource_type resource_name at_id int_id
		for item in \
			"MariaDB Secret 삭제 (DELETE):Secret:${SECRET_NAME:-}:AT-VLA-S09-022:INT-VLA-097" \
			"카탈로그 설치 삭제 (DELETE):CatalogStatefulset:${catalog_statefulset_name}:AT-VLA-S09-024:INT-VLA-099" \
			"카탈로그 삭제 (DELETE):ServiceCatalog:${CATALOG_ID:-}:AT-VLA-S09-023:INT-VLA-098"
		do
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
		_s9d_one "DB 추가 Job 삭제 (DELETE)" "Job" "${JOB_NAME:-}" \
			"AT-VLA-S09-025" "INT-VLA-103" "$phase_num"

		# StorageClass는 삭제하지 않음. SKIP으로 남은 ids가 있으면 run 유지.
		if [[ ${failure_count:-0} -eq $_fail_before ]] \
			&& [[ -n "${RESOURCE_PREFIX_NAME:-}" ]] \
			&& declare -f viola_ids_latest_has_remaining_resources >/dev/null 2>&1 \
			&& ! viola_ids_latest_has_remaining_resources "$(viola_ids_file)" \
			&& declare -f viola_ids_remove_run_prefix >/dev/null 2>&1; then
			viola_ids_remove_run_prefix "$(viola_ids_file)" "$RESOURCE_PREFIX_NAME"
		fi
	}
	if ! viola_ids_each_delete_run 9 _s9_delete_one_run; then
		return 1
	fi

	local duration _success=0
	duration=$(end_scenario_timer "$scenario_name")
	print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count" "$skip_count"
	[[ $failure_count -eq 0 ]] && _success=1
	unset VL_LOG_OMIT_API_STEP_FAIL
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}
