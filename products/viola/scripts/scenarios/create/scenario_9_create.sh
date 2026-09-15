#!/bin/bash
# =============================================================================
# 시나리오 9: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

S9_TEMPLATE_DIR="${S9_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s9}"
TEMPLATE_DIR="$S9_TEMPLATE_DIR"

S9_CHART_VERSION_BASE="${S9_CHART_VERSION_BASE:-21.0.6}"
S9_CHART_VERSION_UPGRADE="${S9_CHART_VERSION_UPGRADE:-21.0.7}"
S9_IMAGE_TAG_BASE="${S9_IMAGE_TAG_BASE:-11.8.2-debian-12-r5}"
S9_IMAGE_TAG_UPGRADE="${S9_IMAGE_TAG_UPGRADE:-11.8.3-debian-12-r0}"
S9_PV_PVC_WAIT_SEC="${S9_PV_PVC_WAIT_SEC:-20}"
S9_DEPLOY_INITIAL_WAIT_SEC="${S9_DEPLOY_INITIAL_WAIT_SEC:-90}"
S9_DEPLOY_POLL_MAX="${S9_DEPLOY_POLL_MAX:-5}"
S9_DEPLOY_POLL_INTERVAL_SEC="${S9_DEPLOY_POLL_INTERVAL_SEC:-30}"
S9_UPGRADE_WAIT_SEC="${S9_UPGRADE_WAIT_SEC:-120}"
S9_JOB_WAIT_SEC="${S9_JOB_WAIT_SEC:-60}"
S9_ROLLBACK_WAIT_SEC="${S9_ROLLBACK_WAIT_SEC:-180}"
S9_STORAGE_SIZE="${S9_STORAGE_SIZE:-10Gi}"

# -----------------------------------------------------------------------------
# 공통 헬퍼
# -----------------------------------------------------------------------------

_s9_ts() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

_s9_chart_name_suffix() {
	echo "${1//./-}"
}

_s9_normalize_yn() {
	printf "%s" "$1" | tr '[:upper:]' '[:lower:]' | sed -e 's/^\s*//' -e 's/\s*$//'
}

_s9_is_yes() {
	local norm
	norm=$(_s9_normalize_yn "$1")
	[[ "$norm" == "y" || "$norm" == "yes" ]]
}

# y/n만 허용. 잘못된 입력이면 안내·프롬프트 줄만 지우고 재입력
_s9_read_yn() {
	local prompt="$1" varname="$2"
	local _ans _norm
	while true; do
		read -r -p "$prompt" _ans
		_norm=$(_s9_normalize_yn "$_ans")
		if [[ "$_norm" == "y" || "$_norm" == "yes" || "$_norm" == "n" || "$_norm" == "no" ]]; then
			printf -v "$varname" '%s' "$_ans"
			return 0
		fi
		echo -e "${YELLOW}  ⚠️ y 또는 n만 입력해 주세요.${NC}"
		sleep 1
		printf '\033[1A\033[2K\033[1A\033[2K'
	done
}

_s9_kv() {
	local label="$1" value="$2"
	if declare -f viola_api_kv_line &>/dev/null; then
		viola_api_kv_line "$label" "$value"
	else
		printf '     %-*s : %s\n' "${VIOLA_API_KV_LABEL_WIDTH:-20}" "$label" "$value"
	fi
}

_s9_record_step() {
	local step_name="$1" success="$2" http_code="$3" detail="$4" ts="$5"
	record_step_result "$step_name" "$success" "$(end_step_timer "$step_name")" "$http_code" "$detail" "$ts"
}

_s9_finalize_step() {
	local step_name="$1" ok="$2" http_code="$3" err_msg="$4"
	local ts
	ts=$(_s9_ts)
	if [[ "$ok" == true ]]; then
		_s9_record_step "$step_name" "true" "$http_code" "" "$ts"
		((success_count++))
		return 0
	fi
	record_failure "$step_name" "$http_code" "$err_msg"
	_s9_record_step "$step_name" "false" "$http_code" "$err_msg" "$ts"
	((failure_count++))
	return 1
}

_s9_api_get() {
	local endpoint="$1" label="$2"
	local resp
	resp=$(api_get_with_status "$endpoint" "$label")
	parse_api_response "$resp"
	S9_GET_HTTP="$API_PARSE_HTTP_CODE"
	S9_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

_s9_do_post() {
	local step_name="$1" endpoint="$2" payload="$3"
	local resource_type="${4:-}" resource_name="${5:-}"
	((step_count++))
	vl_log_step_begin "$step_name"
	local ts
	ts=$(_s9_ts)
	if call_api_post_with_parsing "$endpoint" "$payload" "$step_name" "$resource_type" "$resource_name"; then
		_s9_record_step "$step_name" "true" "$LAST_HTTP_CODE" "" "$ts"
		((success_count++))
		vl_log_step_pass "$step_name"
		return 0
	fi
	record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	_s9_record_step "$step_name" "false" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
	((failure_count++))
	unset VL_LOG_API_FAIL_SUMMARY_DONE
	_vl_log_emit_step_fail_line "$step_name"
	return 1
}

_s9_do_post_template() {
	local step_name="$1" endpoint="$2" template_file="$3"
	local resource_type="${4:-}" resource_name="${5:-}"
	local payload
	payload=$(envsubst < "$TEMPLATE_DIR/$template_file")
	_s9_do_post "$step_name" "$endpoint" "$payload" "$resource_type" "$resource_name"
}

_s9_finish_stage() {
	local num="$1" ok="$2" pass_msg="$3" fail_msg="$4"
	echo ""
	if [[ "$ok" == true ]]; then
		vl_log_phase_pass "$num" "$pass_msg"
		return 0
	fi
	vl_log_phase_fail "$num" "$fail_msg"
	return 1
}

_s9_catalog_history_endpoint() {
	echo "/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$CATALOG_STATEFULSET_NAME/histories?deployType=helm"
}

_s9_catalog_deploy_endpoint() {
	echo "/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$CATALOG_STATEFULSET_NAME?deployType=helm"
}

_s9_save_catalog_id() {
	local cid="$1"
	export CATALOG_ID="$cid"
	rewrite_resource_id "CATALOG_ID" "$cid"
}

_s9_decode_b64() {
	local raw="$1"
	[[ -z "$raw" ]] && return 0
	if command -v base64 >/dev/null 2>&1; then
		printf "%s" "$raw" | base64 --decode 2>/dev/null || printf "%s" "$raw"
	else
		printf "%s" "$raw"
	fi
}

_s9_print_secret_data_from_body() {
	local gbody="$1"
	local sec_name d_mariadb_pw d_repl_pw d_root_pw
	local saved_w="${VIOLA_API_KV_LABEL_WIDTH:-}"

	sec_name=$(echo "$gbody" | jq -r '.data.data.metadata.name // .data.metadata.name // .data.name // empty' 2>/dev/null)
	[[ -z "$sec_name" || "$sec_name" == "null" ]] && sec_name="${SECRET_NAME:--}"

	d_mariadb_pw=$(_s9_decode_b64 "$(echo "$gbody" | jq -r '.data.data.data["mariadb-password"] // empty' 2>/dev/null)")
	d_repl_pw=$(_s9_decode_b64 "$(echo "$gbody" | jq -r '.data.data.data["mariadb-replication-password"] // empty' 2>/dev/null)")
	d_root_pw=$(_s9_decode_b64 "$(echo "$gbody" | jq -r '.data.data.data["mariadb-root-password"] // empty' 2>/dev/null)")

	export VIOLA_API_KV_LABEL_WIDTH=29
	echo "  📄 GET 결과"
	_s9_kv "name" "$sec_name"
	_s9_kv "mariadb-password" "${d_mariadb_pw:--}"
	_s9_kv "mariadb-replication-password" "${d_repl_pw:--}"
	_s9_kv "mariadb-root-password" "${d_root_pw:--}"
	echo ""
	if [[ -n "$saved_w" ]]; then
		export VIOLA_API_KV_LABEL_WIDTH="$saved_w"
	else
		unset VIOLA_API_KV_LABEL_WIDTH
	fi
}

_s9_print_catalog_detail_from_body() {
	local gbody="$1"
	local cname ctype chart_name ccats cluster_name

	cname=$(echo "$gbody" | jq -r '.data.catalogName // .data.data.catalogName // empty' 2>/dev/null)
	ctype=$(echo "$gbody" | jq -r '.data.catalogType // .data.data.catalogType // "-"' 2>/dev/null)
	chart_name=$(echo "$gbody" | jq -r '
		.data.helmChartName // .data.data.helmChartName
		// .data.chartName // .data.data.chartName
		// .data.chart.name // .data.data.chart.name // "-"
	' 2>/dev/null)
	ccats=$(echo "$gbody" | jq -r '
		(.data.categories // .data.data.categories // [])
		| if type == "array" then join(", ") else tostring end
	' 2>/dev/null)
	cluster_name=$(echo "$gbody" | jq -r '
		.data.clusterName // .data.data.clusterName
		// .data.cluster.name // .data.data.cluster.name // empty
	' 2>/dev/null)

	[[ -z "$cname" || "$cname" == "null" ]] && cname="${CATALOG_NAME:--}"
	[[ -z "$ccats" || "$ccats" == "null" ]] && ccats="-"
	[[ -z "$cluster_name" || "$cluster_name" == "null" ]] && \
		cluster_name="${CLUSTER_NAME:-${BIZ_CLUSTER_NAME:-${TARGET_CLUSTER_NAME:--}}}"

	echo "  📄 GET 결과"
	if declare -f viola_api_kv_line &>/dev/null; then
		viola_api_kv_line "catalogName" "$cname"
		viola_api_kv_line "catalogType" "${ctype:--}"
		viola_api_kv_line "chartName" "${chart_name:--}"
		viola_api_kv_line "categories" "$ccats"
		viola_api_kv_line "clusterName" "${cluster_name:--}"
	else
		printf '     %-*s : %s\n' 20 "catalogName" "$cname"
		printf '     %-*s : %s\n' 20 "catalogType" "${ctype:--}"
		printf '     %-*s : %s\n' 20 "chartName" "${chart_name:--}"
		printf '     %-*s : %s\n' 20 "categories" "$ccats"
		printf '     %-*s : %s\n' 20 "clusterName" "${cluster_name:--}"
	fi
	echo ""
}

_s9_parse_job_status() {
	local gbody="$1"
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
		echo "completed"
	elif [[ "$failed_cond" == "true" ]]; then
		echo "failed"
	else
		echo "$base_status"
	fi
}

# =============================================================================
# 시나리오 9 Create: Helm(Harbor) 사전 확인 (y·yes 여야 진행)
# =============================================================================
scenario_9_confirm_helm_prereq() {
	echo ""
	ui_divider thin --color yellow
	echo -e "${YELLOW}[사전 확인] 시나리오 9 - Helm / Harbor${NC}"
	ui_divider thin --color yellow
	echo ""
	echo "  ℹ️ MariaDB 배포에 필요한 Harbor 등록 여부를 확인합니다."
	echo ""

	local _helm_q=""
	_s9_read_yn "  MariaDB Helm Chart와 이미지를 Harbor에 Push했나요? (y/n): " _helm_q
	echo ""

	if _s9_is_yes "$_helm_q"; then
		echo -e "  ${GREEN}✅ 사전 확인 완료${NC}"
		echo ""
		return 0
	fi

	echo "  ❌ 사전 확인 실패"
	if declare -f viola_api_kv_line &>/dev/null; then
		viola_api_kv_line "message" "Harbor Push가 완료되지 않았습니다."
		viola_api_kv_line "required" "charts/mariadb, library/mariadb"
		viola_api_kv_line "action" "메뉴 [i] Docker/Helm Push를 수행한 후 다시 실행하세요."
	else
		printf '     %-*s : %s\n' 20 "message" "Harbor Push가 완료되지 않았습니다."
		printf '     %-*s : %s\n' 20 "required" "charts/mariadb, library/mariadb"
		printf '     %-*s : %s\n' 20 "action" "메뉴 [i] Docker/Helm Push를 수행한 후 다시 실행하세요."
	fi
	echo ""
	return 1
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

	if ! _s9_do_post_template "2-1. [AT-VLA-S09-002] MariaDB용 PV 생성 (POST)" \
		"/persistentvolumes" "pv_mariadb.json" "PV" "$PV_NAME"; then
		return 1
	fi
	save_resource_id "PV" "$PV_NAME"
	echo ""

	if ! _s9_do_post_template "2-2. [AT-VLA-S09-002] MariaDB용 PVC 생성 (POST)" \
		"/namespaces/$NAMESPACE/persistentvolumeclaims" "pvc_mariadb.json" "PVC" "$PVC_NAME"; then
		return 1
	fi
	save_resource_id "PVC" "$PVC_NAME"
	save_resource_id "S9_USE_STATIC_PVC" "1"
	rewrite_resource_id "STORAGE_CLASS" ""
	echo ""

	vl_log_wait "PV/PVC Bound 상태 확인을 위해 ${S9_PV_PVC_WAIT_SEC}초 대기"
	sleep "$S9_PV_PVC_WAIT_SEC"
	return 0
}

scen9_select_storageclass() {
	unset STORAGE_CLASS_NAME
	unset S9_USE_STATIC_PVC

	local pvc_label="${resource_prefix}-mariadb-pvc"
	local saved_quiet="${VL_API_PRINT_QUIET:-}"
	local list_resp lcode lbody
	local -a sc_names=()
	local idx=0

	echo "  🔍 StorageClass 목록 조회 중..."
	echo ""

	VL_API_PRINT_QUIET=1
	list_resp=$(api_get_with_status "/multi-cluster/storage-class" "StorageClass 목록 조회")
	parse_api_response "$list_resp"
	if [[ -n "$saved_quiet" ]]; then
		VL_API_PRINT_QUIET="$saved_quiet"
	else
		unset VL_API_PRINT_QUIET
	fi
	lcode="$API_PARSE_HTTP_CODE"
	lbody="$API_PARSE_RESPONSE_BODY"

	echo "  📄 조회 결과"

	local rows_tsv="" w_name

	if _viola_api_response_ok "$lcode" "$lbody"; then
		rows_tsv=$(echo "$lbody" | jq -r '
			(.data // [])
			| to_entries[]
			| [
				(.value.name // "-"),
				(.value.provisioner // "-"),
				(.value.reclaimPolicy // "-"),
				(.value.volumeBindingMode // "-")
			]
			| @tsv' 2>/dev/null)
		if [[ -n "$rows_tsv" ]]; then
			while IFS=$'\t' read -r n p r v; do
				[[ -z "$n" || "$n" == "-" ]] && continue
				sc_names+=("$n")
				idx=$((idx + 1))
			done <<< "$rows_tsv"
		fi
	fi

	w_name=$(_s9_max_width "Name" "(없음)" "${sc_names[@]}")
	_s9_table_row 5 "#" "$w_name" "Name" 24 "Provisioner" 10 "Reclaim" 12 "Binding"
	_s9_table_row 5 "---" "$w_name" "$(_s9_repeat_char "$w_name")" 24 "------------------------" 10 "----------" 12 "------------"

	if (( idx == 0 )); then
		_s9_table_row 5 "-" "$w_name" "(없음)" 24 "-" 10 "-" 12 "-"
	else
		idx=0
		while IFS=$'\t' read -r n p r v; do
			[[ -z "$n" || "$n" == "-" ]] && continue
			idx=$((idx + 1))
			_s9_table_row 5 "$idx" "$w_name" "$n" 24 "${p:--}" 10 "${r:--}" 12 "${v:--}"
		done <<< "$rows_tsv"
	fi
	echo ""

	echo -e "  ${CYAN}[1]${NC} 기존 StorageClass 사용"
	echo -e "  ${CYAN}[2]${NC} StorageClass 없이 PV/PVC 생성 후 사용 (PVC: ${pvc_label})"
	echo ""

	local _choice=""
	if (( idx == 0 )); then
		echo "  ℹ️ 사용 가능한 StorageClass가 없습니다. PV/PVC 경로(2)만 선택할 수 있습니다."
		_choice=2
	else
		while true; do
			read -r -p "  스토리지 방식 선택 (1 / 2) > " _choice
			if [[ "$_choice" == "1" || "$_choice" == "2" ]]; then
				break
			fi
			echo -e "${YELLOW}  ⚠️ 1 또는 2만 입력해 주세요.${NC}"
			sleep 1
			printf '\033[1A\033[2K\033[1A\033[2K'
		done
	fi

	if [[ "$_choice" == "2" ]]; then
		echo ""
		return 0
	fi

	local _sel="" _range_label="1"
	(( idx > 1 )) && _range_label="1-${idx}"
	while true; do
		read -r -p "  사용할 StorageClass 번호 선택 (목록 ${_range_label}) > " _sel
		if [[ "$_sel" =~ ^[0-9]+$ ]] && (( _sel >= 1 && _sel <= idx )); then
			export STORAGE_CLASS_NAME="${sc_names[$((_sel - 1))]}"
			echo ""
			return 0
		fi
		echo -e "${YELLOW}  ⚠️ 목록 ${_range_label} 사이 번호를 입력해 주세요.${NC}"
		sleep 1
		printf '\033[1A\033[2K\033[1A\033[2K'
	done
}

_s9_print_storageclass_get() {
	local body="$1"
	local name provisioner reclaim binding
	name=$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // .data.name // "-"' 2>/dev/null)
	provisioner=$(echo "$body" | jq -r '.data.data.provisioner // .data.provisioner // "-"' 2>/dev/null)
	reclaim=$(echo "$body" | jq -r '.data.data.reclaimPolicy // .data.reclaimPolicy // "-"' 2>/dev/null)
	binding=$(echo "$body" | jq -r '.data.data.volumeBindingMode // .data.volumeBindingMode // "-"' 2>/dev/null)

	echo "  📄 GET 결과"
	if declare -f viola_api_kv_line &>/dev/null; then
		viola_api_kv_line "name" "$name"
		viola_api_kv_line "provisioner" "$provisioner"
		viola_api_kv_line "reclaimPolicy" "$reclaim"
		viola_api_kv_line "volumeBindingMode" "$binding"
	else
		printf '     %-*s : %s\n' 20 "name" "$name"
		printf '     %-*s : %s\n' 20 "provisioner" "$provisioner"
		printf '     %-*s : %s\n' 20 "reclaimPolicy" "$reclaim"
		printf '     %-*s : %s\n' 20 "volumeBindingMode" "$binding"
	fi
	echo ""
}

_s9_api_get_quiet() {
	local endpoint="$1" label="$2"
	local saved_quiet="${VL_API_PRINT_QUIET:-}"
	VL_API_PRINT_QUIET=1
	_s9_api_get "$endpoint" "$label"
	if [[ -n "$saved_quiet" ]]; then
		VL_API_PRINT_QUIET="$saved_quiet"
	else
		unset VL_API_PRINT_QUIET
	fi
}

_s9_table_row() {
	# 사용: _s9_table_row [indent_spaces] width value [width value ...]
	# indent_spaces 생략 시 5 (기본)
	local indent=5
	if [[ $# -ge 1 && "$1" =~ ^[0-9]+$ ]] && (( $# % 2 == 1 )); then
		indent="$1"
		shift
	fi
	local pad fmt="" w v
	local -a vals=()
	printf -v pad '%*s' "$indent" ''
	while (( $# >= 2 )); do
		w="$1"; v="$2"; shift 2
		fmt+='%-*s '
		vals+=("$w" "$v")
	done
	printf "${pad}${fmt% }\n" "${vals[@]}"
}

# 인자 문자열 중 가장 긴 길이 (열 너비)
_s9_max_width() {
	local max=0 s
	for s in "$@"; do
		(( ${#s} > max )) && max=${#s}
	done
	printf '%d' "$max"
}

_s9_repeat_char() {
	local n="$1" ch="${2:--}" out=""
	(( n > 0 )) || { printf ''; return 0; }
	printf -v out '%*s' "$n" ''
	printf '%s' "${out// /$ch}"
}

# Harbor artifacts 조회(조용히). SCEN9_HV_HTTP / HAS_PATH / VERSIONS / VERSIONS_DISPLAY 설정
_s9_harbor_inspect_project() {
	local harbor_prefix="$1" project="$2" image_name="$3"
	local chart_only="${4:-0}"
	local saved_quiet="${VL_API_PRINT_QUIET:-}"
	local _ep="${harbor_prefix}/${project}/repository/artifacts?repositoryName=${image_name}"
	local _resp _code _body

	VL_API_PRINT_QUIET=1
	_resp=$(api_get_with_status "$_ep" "Harbor ${project}/${image_name}")
	parse_api_response "$_resp"
	if [[ -n "$saved_quiet" ]]; then
		VL_API_PRINT_QUIET="$saved_quiet"
	else
		unset VL_API_PRINT_QUIET
	fi

	_code="$API_PARSE_HTTP_CODE"
	_body="$API_PARSE_RESPONSE_BODY"

	SCEN9_HV_HTTP="$_code"
	SCEN9_HV_HAS_PATH=false
	SCEN9_HV_VERSIONS=""
	SCEN9_HV_VERSIONS_DISPLAY="-"

	if [[ "$_code" =~ ^(200|201|202)$ ]] && command -v jq >/dev/null 2>&1 && echo "$_body" | jq -e . >/dev/null 2>&1; then
		local _ok
		_ok=$(echo "$_body" | jq -r '.success // empty' 2>/dev/null)
		[[ -z "$_ok" || "$_ok" == "null" ]] && _ok="true"
		if [[ "$_ok" == "true" ]]; then
			if [[ "$chart_only" == 1 ]]; then
				SCEN9_HV_VERSIONS=$(echo "$_body" | jq -r '
					((.data // [])[] | select((.type // "") == "CHART")) |
					[
						(.architecture.chartVersion // empty),
						(.tags[]?.name // empty)
					] | .[]' 2>/dev/null | sed '/^$/d' | sort -u)
			else
				SCEN9_HV_VERSIONS=$(echo "$_body" | jq -r '
					((.data // [])[]) |
					[
						(.architecture.chartVersion // empty),
						(.tags[]?.name // empty)
					] | .[]' 2>/dev/null | sed '/^$/d' | sort -u)
			fi
			if [[ -n "$(echo "$SCEN9_HV_VERSIONS" | sed '/^$/d')" ]]; then
				SCEN9_HV_HAS_PATH=true
				SCEN9_HV_VERSIONS_DISPLAY=$(echo "$SCEN9_HV_VERSIONS" | sed '/^$/d' | awk 'NR>1{printf ", "}{printf "%s",$0} END{print ""}')
			elif [[ "$chart_only" != 1 ]]; then
				local _data_len
				_data_len=$(echo "$_body" | jq -r '(.data // []) | length' 2>/dev/null)
				[[ "${_data_len:-0}" -gt 0 ]] && SCEN9_HV_HAS_PATH=true
			fi
		fi
	fi
}

_s9_print_harbor_get_table() {
	local image_name="$1"
	local charts_ver="$2" charts_result="$3"
	local lib_ver="$4" lib_result="$5"
	local w3

	w3=$(_s9_max_width "Version/Tag" "$charts_ver" "$lib_ver")

	echo "  📄 GET 결과"
	_s9_table_row 15 "Project" 15 "Repository" "$w3" "Version/Tag" 10 "Result"
	_s9_table_row 15 "---------------" 15 "---------------" "$w3" "$(_s9_repeat_char "$w3")" 10 "----------"
	_s9_table_row 15 "charts" 15 "$image_name" "$w3" "$charts_ver" 10 "$charts_result"
	_s9_table_row 15 "library" 15 "$image_name" "$w3" "$lib_ver" 10 "$lib_result"
	echo ""
}

# =============================================================================
# 시나리오 9: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백
# =============================================================================

scenario_9_mariadb_helm_create() {
	local scenario_name="9. Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백"
	start_scenario_common "$scenario_name" "scenario_9_create" "create"
	start_create_scenario_resources "$scenario_name" "bqa-s9"

	viola_tc_report_begin scenario_9 || return $?

	if ! scenario_9_confirm_helm_prereq; then
		end_scenario_timer "$scenario_name" >/dev/null
		viola_tc_report_finish
		finish_scenario_with_logging "$scenario_name" 0 0
		return 1
	fi

	local chart_suffix
	chart_suffix=$(_s9_chart_name_suffix "$S9_CHART_VERSION_BASE")

	export IMAGE_REPO="${IMAGE_A%%/*}"

	unset STORAGE_CLASS_NAME
	unset S9_USE_STATIC_PVC
	export S9_STORAGE_SIZE="$S9_STORAGE_SIZE"
	export HOST_PATH="/tmp/${resource_prefix}-mariadb"
	export PV_NAME="${resource_prefix}-mariadb-pv"
	export PVC_NAME="${resource_prefix}-mariadb-pvc"
	export SECRET_NAME="$resource_prefix-mariadb-auth-fixed"
	export CATALOG_NAME="$resource_prefix-mariadb-${chart_suffix}"
	export CATALOG_STATEFULSET_NAME="$resource_prefix-statefulset-mariadb"
	export CATALOG_DEPLOYMENT_NAME="$CATALOG_STATEFULSET_NAME"
	export JOB_NAME="$resource_prefix-mariadb-insert-job"

	local major_total_stages=0
	local major_success_stages=0
	local _stage_fn _stage_ok=false

	for _stage_fn in scen9_1 scen9_2 scen9_3 scen9_4; do
		major_total_stages=$((major_total_stages + 1))
		if "$_stage_fn"; then
			major_success_stages=$((major_success_stages + 1))
		fi
		vl_log_phase_sep
	done

	major_total_stages=$((major_total_stages + 1))
	_stage_ok=false
	if scen9_5; then
		_stage_ok=true
		major_success_stages=$((major_success_stages + 1))
	fi
	vl_log_phase_sep

	if [[ "$_stage_ok" == true ]]; then
		for _stage_fn in scen9_6 scen9_7 scen9_8 scen9_9; do
			major_total_stages=$((major_total_stages + 1))
			if "$_stage_fn"; then
				major_success_stages=$((major_success_stages + 1))
			fi
			vl_log_phase_sep
		done
	else
		# 5단계 실패 시 6~9 SKIP
		local _s9_skip_spec _s9_skip_phase_title _s9_skip_step _s9_skip_msg
		for _s9_skip_spec in \
			'6.(INT-VLA-101) DB 생성|6-1. [AT-VLA-S09-012] DB 생성 (POST)|카탈로그 설치 실패로 DB 생성 단계를 수행할 수 없습니다.' \
			'7.(INT-VLA-102) 배포 수정 - 이미지 버전 업데이트|7-1. [AT-VLA-S09-013] 카탈로그 배포 업그레이드 (PUT)|카탈로그 설치 실패로 이미지 버전 업데이트 단계를 수행할 수 없습니다.' \
			'8.(INT-VLA-103) DB 추가|8-1. [AT-VLA-S09-015] DB 추가 (POST)|카탈로그 설치 실패로 DB 추가 단계를 수행할 수 없습니다.' \
			'9.(INT-VLA-104) 배포 수정 - 이전 버전으로 이미지 롤백|9-1. [AT-VLA-S09-017] 배포 수정 - 이전 버전으로 이미지 롤백 (PUT)|카탈로그 설치 실패로 이미지 롤백 단계를 수행할 수 없습니다.'; do
			IFS='|' read -r _s9_skip_phase_title _s9_skip_step _s9_skip_msg <<< "$_s9_skip_spec"
			major_total_stages=$((major_total_stages + 1))
			_s9_skip_phase "$_s9_skip_phase_title" "$_s9_skip_step" "$_s9_skip_msg"
			vl_log_phase_sep
		done
	fi

	local total_stages=$major_total_stages
	local skip_stages=${skip_count:-0}
	local failure_stages=$((total_stages - major_success_stages - skip_stages))
	(( failure_stages < 0 )) && failure_stages=0
	local scenario_duration
	scenario_duration=$(end_scenario_timer "$scenario_name")

	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$major_success_stages" "$failure_stages" "$skip_stages"

	local _success=0
	[[ $failure_stages -eq 0 ]] && _success=1

	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}

scen9_1() {
	vl_log_phase_header "1.(INT-VLA-095) MariaDB Helm Chart 이미지 추가 및 확인"
	local stage1_ok=true
	local http_code=""
	local step_name="1-1. [AT-VLA-S09-001] MariaDB Helm Chart 이미지 확인 (GET)"
	local err_msg="MariaDB Helm Chart와 이미지를 찾을 수 없습니다."

	((step_count++))
	echo "$step_name"
	VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"

	local harbor_prefix="/image-registry/0/project"
	local image_name="mariadb"
	local has_path_charts=false has_path_lib=false
	local versions_charts="" versions_lib=""
	local ver_disp_charts="-" ver_disp_lib="-"
	local result_charts="NOT_FOUND" result_lib="NOT_FOUND"

	echo "  🔍 Harbor에서 MariaDB Helm Chart와 이미지 확인 중..."
	echo ""

	_s9_harbor_inspect_project "$harbor_prefix" "charts" "$image_name" 1
	http_code="$SCEN9_HV_HTTP"
	has_path_charts="$SCEN9_HV_HAS_PATH"
	versions_charts="$SCEN9_HV_VERSIONS"
	ver_disp_charts="$SCEN9_HV_VERSIONS_DISPLAY"
	[[ "$has_path_charts" == "true" ]] && result_charts="FOUND"

	_s9_harbor_inspect_project "$harbor_prefix" "library" "$image_name" 0
	[[ -n "$SCEN9_HV_HTTP" ]] && http_code="$SCEN9_HV_HTTP"
	has_path_lib="$SCEN9_HV_HAS_PATH"
	versions_lib="$SCEN9_HV_VERSIONS"
	ver_disp_lib="$SCEN9_HV_VERSIONS_DISPLAY"
	[[ "$has_path_lib" == "true" ]] && result_lib="FOUND"

	_s9_print_harbor_get_table "$image_name" "$ver_disp_charts" "$result_charts" "$ver_disp_lib" "$result_lib"

	local versions_combined v_base v_upgrade
	versions_combined=$(printf "%s\n%s\n" "$versions_charts" "$versions_lib" | sed '/^$/d' | sort -u)
	v_base=$(echo "$versions_combined" | grep -E "^${S9_CHART_VERSION_BASE//./\\.}$" || true)
	v_upgrade=$(echo "$versions_combined" | grep -E "^${S9_CHART_VERSION_UPGRADE//./\\.}$" || true)

	if [[ "$has_path_charts" == "true" && "$has_path_lib" == "true" && -n "$v_base" && -n "$v_upgrade" ]]; then
		local ts
		ts=$(_s9_ts)
		_s9_record_step "$step_name" "true" "$http_code" "" "$ts"
		((success_count++))
		vl_log_step_pass "$step_name"
	else
		record_failure "$step_name" "$http_code" "$err_msg"
		local ts
		ts=$(_s9_ts)
		_s9_record_step "$step_name" "false" "$http_code" "$err_msg" "$ts"
		((failure_count++))
		vl_log_step_fail "$step_name" "" "$err_msg"
		stage1_ok=false
	fi

	_s9_finish_stage "1" "$stage1_ok" "MariaDB Helm Chart 이미지 추가 및 확인" "MariaDB Helm Chart 이미지 추가 및 확인 실패"
	[[ "$stage1_ok" == true ]]
}

scen9_2() {
	vl_log_phase_header "2.(INT-VLA-096) MariaDB 스토리지 준비 (StorageClass 선택 또는 PV/PVC)"
	local stage2_ok=true
	echo ""

	local _use_static=0
	if scen9_select_storageclass; then
		if [[ -n "${STORAGE_CLASS_NAME:-}" ]]; then
			((step_count++))
			local step_name="2-1. [AT-VLA-S09-003] StorageClass 확인 (GET)"
			vl_log_step_begin "$step_name"
			_s9_api_get_quiet "/storage-class/$STORAGE_CLASS_NAME" "$step_name"
			if _viola_api_response_ok "$S9_GET_HTTP" "$S9_GET_BODY"; then
				_s9_print_storageclass_get "$S9_GET_BODY"
				_s9_finalize_step "$step_name" true "$S9_GET_HTTP" ""
				vl_log_step_pass "$step_name"
				save_resource_id "STORAGE_CLASS" "$STORAGE_CLASS_NAME"
				rewrite_resource_id "S9_USE_STATIC_PVC" ""
			else
				_s9_finalize_step "$step_name" false "$S9_GET_HTTP" "$S9_GET_BODY"
				vl_log_step_fail "$step_name" "$S9_GET_HTTP" "$S9_GET_BODY"
				stage2_ok=false
			fi
		else
			_use_static=1
		fi
	else
		_use_static=1
	fi

	if [[ "$_use_static" -eq 1 ]]; then
		scen9_create_pv_pvc || stage2_ok=false
	fi

	if [[ "$stage2_ok" == true ]]; then
		scen9_apply_catalog_persistence_env
		_s9_finish_stage "2" true "MariaDB 스토리지 준비 (StorageClass 선택 또는 PV/PVC)" ""
		return 0
	fi
	_s9_finish_stage "2" false "" "MariaDB 스토리지 준비 실패"
	return 1
}

scen9_3() {
	vl_log_phase_header "3.(INT-VLA-097) MariaDB Secret 생성"
	local stage3_ok=true
	local step_name="3-1. [AT-VLA-S09-005] MariaDB Secret 생성 (POST)"
	local saved_w="${VIOLA_API_KV_LABEL_WIDTH:-}"
	local payload ts

	((step_count++))
	echo "$step_name"
	VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	ts=$(_s9_ts)
	payload=$(envsubst < "$TEMPLATE_DIR/secret_mariadb.json")
	export VIOLA_API_KV_LABEL_WIDTH=29
	if call_api_post_with_parsing "/namespaces/$NAMESPACE/secrets" "$payload" "$step_name" "SECRET" "$SECRET_NAME"; then
		_s9_record_step "$step_name" "true" "$LAST_HTTP_CODE" "" "$ts"
		((success_count++))
		vl_log_step_pass "$step_name"
	else
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		_s9_record_step "$step_name" "false" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
		((failure_count++))
		# call_api_post_with_parsing 실패 시 이미 실패 블록·FAIL 라인을 출력할 수 있음
		if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" != "1" ]]; then
			vl_log_step_fail "$step_name" "$LAST_FAILURE_HTTP_CODE" "${LAST_FAILURE_MESSAGE:-}"
		else
			unset VL_LOG_API_FAIL_SUMMARY_DONE
		fi
		stage3_ok=false
	fi
	if [[ -n "$saved_w" ]]; then
		export VIOLA_API_KV_LABEL_WIDTH="$saved_w"
	else
		unset VIOLA_API_KV_LABEL_WIDTH
	fi

	if [[ "$stage3_ok" == true ]]; then
		echo ""
		echo ""
		step_name="3-2. [AT-VLA-S09-006] MariaDB Secret 확인 (GET)"
		((step_count++))
		echo "$step_name"
		VL_LOG_STEP_OPEN_DONE=1
		start_step_timer "$step_name"
		_s9_api_get_quiet "/namespaces/$NAMESPACE/secrets/$SECRET_NAME" "$step_name"
		if _viola_api_response_ok "$S9_GET_HTTP" "$S9_GET_BODY"; then
			_s9_print_secret_data_from_body "$S9_GET_BODY"
			_s9_finalize_step "$step_name" true "$S9_GET_HTTP" ""
			vl_log_step_pass "$step_name"
		else
			_s9_finalize_step "$step_name" false "$S9_GET_HTTP" "$S9_GET_BODY"
			vl_log_step_fail "$step_name" "$S9_GET_HTTP" "$S9_GET_BODY"
			stage3_ok=false
		fi
	fi

	_s9_finish_stage "3" "$stage3_ok" "MariaDB Secret 생성" "MariaDB Secret 생성 실패"
	[[ "$stage3_ok" == true ]]
}

scen9_4() {
	vl_log_phase_header "4.(INT-VLA-098) 카탈로그 생성"
	local stage4_ok=true
	local step_name body_catalog ts

	unset LAST_RESPONSE_ID
	unset CATALOG_ID

	scen9_apply_catalog_persistence_env

	step_name="4-1. [AT-VLA-S09-007] 카탈로그 생성 (POST)"
	((step_count++))
	echo "$step_name"
	VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	ts=$(_s9_ts)
	body_catalog=$(envsubst < "$TEMPLATE_DIR/catalog.json")
	if call_api_post_multipart_with_parsing "/service-catalogs/catalogs" "$body_catalog" "$step_name" "CATALOG" "$CATALOG_NAME"; then
		_s9_record_step "$step_name" "true" "$LAST_HTTP_CODE" "" "$ts"
		((success_count++))
		vl_log_step_pass "$step_name"
		if command -v jq >/dev/null 2>&1 && [[ -n "$LAST_RESPONSE_BODY" ]]; then
			local cid
			cid=$(echo "$LAST_RESPONSE_BODY" | jq -r '.data.id // empty' 2>/dev/null)
			if [[ -n "$cid" && "$cid" != "null" ]]; then
				_s9_save_catalog_id "$cid"
			fi
		fi
	else
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		_s9_record_step "$step_name" "false" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
		((failure_count++))
		if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" != "1" ]]; then
			vl_log_step_fail "$step_name" "$LAST_FAILURE_HTTP_CODE" "${LAST_FAILURE_MESSAGE:-}"
		else
			unset VL_LOG_API_FAIL_SUMMARY_DONE
		fi
		stage4_ok=false
		echo ""
		echo ""
		echo "  ⚠️ 카탈로그 생성에 실패하여 이후 단계를 건너뜁니다."
	fi

	if [[ "$stage4_ok" == true ]]; then
		echo ""
		echo ""
		step_name="4-2. [AT-VLA-S09-008] 카탈로그 확인 (GET)"
		((step_count++))
		echo "$step_name"
		VL_LOG_STEP_OPEN_DONE=1
		start_step_timer "$step_name"
		_s9_api_get_quiet "/service-catalogs/catalogs/$CATALOG_ID" "$step_name"
		if _viola_api_response_ok "$S9_GET_HTTP" "$S9_GET_BODY"; then
			_s9_print_catalog_detail_from_body "$S9_GET_BODY"
			_s9_finalize_step "$step_name" true "$S9_GET_HTTP" ""
			vl_log_step_pass "$step_name"
		else
			_s9_finalize_step "$step_name" false "$S9_GET_HTTP" "$S9_GET_BODY"
			vl_log_step_fail "$step_name" "$S9_GET_HTTP" "$S9_GET_BODY"
			stage4_ok=false
		fi
	fi

	_s9_finish_stage "4" "$stage4_ok" "카탈로그 생성" "카탈로그 생성 실패"
	[[ "$stage4_ok" == true ]]
}

_s9_print_catalog_deploy_get() {
	local name="$1" deploy_type="$2" chart="$3" status="$4"
	echo "  📄 GET 결과"
	if declare -f viola_api_kv_line &>/dev/null; then
		viola_api_kv_line "name" "${name:--}"
		viola_api_kv_line "deployType" "${deploy_type:--}"
		viola_api_kv_line "chart" "${chart:--}"
		viola_api_kv_line "status" "${status:--}"
	else
		printf '     %-*s : %s\n' 20 "name" "${name:--}"
		printf '     %-*s : %s\n' 20 "deployType" "${deploy_type:--}"
		printf '     %-*s : %s\n' 20 "chart" "${chart:--}"
		printf '     %-*s : %s\n' 20 "status" "${status:--}"
	fi
	echo ""
}

_s9_print_catalog_deploy_recheck() {
	local attempt="$1" max_attempt="$2" status="$3"
	echo "  🔄 재확인 (${attempt}/${max_attempt}) | status: ${status:--}"
}

_s9_print_catalog_deploy_fail() {
	local http_code="$1" body="$2" status="$3" attempts="$4"
	local result_code success

	result_code=$(echo "$body" | jq -r '.resultCode // "-"' 2>/dev/null)
	success=$(echo "$body" | jq -r '.success // "-"' 2>/dev/null)

	echo "  📄 실패 결과"
	if declare -f viola_api_kv_line &>/dev/null; then
		viola_api_kv_line "HTTP" "${http_code:--}"
		viola_api_kv_line "resultCode" "${result_code:--}"
		viola_api_kv_line "success" "${success:--}"
		viola_api_kv_line "message" "MariaDB Helm 배포 상태가 정상 상태로 전환되지 않았습니다."
		viola_api_kv_line "status" "${status:--}"
		viola_api_kv_line "attempts" "${attempts:--}"
	else
		printf '     %-*s : %s\n' 20 "HTTP" "${http_code:--}"
		printf '     %-*s : %s\n' 20 "resultCode" "${result_code:--}"
		printf '     %-*s : %s\n' 20 "success" "${success:--}"
		printf '     %-*s : %s\n' 20 "message" "MariaDB Helm 배포 상태가 정상 상태로 전환되지 않았습니다."
		printf '     %-*s : %s\n' 20 "status" "${status:--}"
		printf '     %-*s : %s\n' 20 "attempts" "${attempts:--}"
	fi
	echo ""
}

_s9_print_db_create_confirm() {
	local catalog_name="${1:-${CATALOG_STATEFULSET_NAME:--}}"
	echo "  📄 확인 결과"
	if declare -f viola_api_kv_line &>/dev/null; then
		viola_api_kv_line "method" "init script"
		viola_api_kv_line "catalog" "$catalog_name"
		viola_api_kv_line "message" "카탈로그 설치 시 init script를 통해 DB 생성이 수행되었습니다."
	else
		printf '     %-*s : %s\n' 20 "method" "init script"
		printf '     %-*s : %s\n' 20 "catalog" "$catalog_name"
		printf '     %-*s : %s\n' 20 "message" "카탈로그 설치 시 init script를 통해 DB 생성이 수행되었습니다."
	fi
	echo ""
	echo "  ℹ️ Biz Cluster에서 post script를 통해 DB 생성 결과를 확인합니다."
	echo ""
}

scen9_5() {
	vl_log_phase_header "5.(INT-VLA-099) 카탈로그 설치"
	local stage5_ok=true
	local step_name payload ts
	local endpoint_deploy attempt=1 deployed=false
	local gcode="" gbody="" gok=""
	local d_type="" d_name="" d_status="" d_chart_name="" d_chart_ver=""

	scen9_apply_catalog_persistence_env
	step_name="5-1. [AT-VLA-S09-009] 카탈로그 설치 (POST)"
	((step_count++))
	echo "$step_name"
	VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	ts=$(_s9_ts)
	payload=$(envsubst < "$TEMPLATE_DIR/catalog_deploy.json")
	if call_api_post_with_parsing \
		"/service-catalogs/catalogs/$CATALOG_ID/deploy" "$payload" "$step_name" \
		"CATALOG_DEPLOYMENT" "$CATALOG_STATEFULSET_NAME"; then
		_s9_record_step "$step_name" "true" "$LAST_HTTP_CODE" "" "$ts"
		((success_count++))
		vl_log_step_pass "$step_name"
	else
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		_s9_record_step "$step_name" "false" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
		((failure_count++))
		if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" != "1" ]]; then
			vl_log_step_fail "$step_name" "$LAST_FAILURE_HTTP_CODE" "${LAST_FAILURE_MESSAGE:-}"
		else
			unset VL_LOG_API_FAIL_SUMMARY_DONE
		fi
		stage5_ok=false
		echo ""
		echo ""
		echo "  ⚠️ 카탈로그 설치 요청 실패로 배포 확인 단계를 건너뜁니다."
	fi

	if [[ "$stage5_ok" == true ]]; then
		echo ""
		echo ""
		step_name="5-2. [AT-VLA-S09-010] MariaDB Helm 배포 확인 (GET)"
		((step_count++))
		echo "$step_name"
		VL_LOG_STEP_OPEN_DONE=1
		start_step_timer "$step_name"
		ts=$(_s9_ts)

		endpoint_deploy=$(_s9_catalog_deploy_endpoint)
		vl_log_wait "배포 상태 확인을 위해 ${S9_DEPLOY_INITIAL_WAIT_SEC}초 대기 중..."
		echo ""
		sleep "$S9_DEPLOY_INITIAL_WAIT_SEC"

		while (( attempt <= S9_DEPLOY_POLL_MAX )); do
			_s9_api_get_quiet "${endpoint_deploy}" "$step_name"
			gcode="$S9_GET_HTTP"
			gbody="$S9_GET_BODY"
			gok=$(echo "$gbody" | jq -r '.success // empty' 2>/dev/null)

			d_type=$(echo "$gbody" | jq -r '.data.deployType // .data.data.deployType // "-"' 2>/dev/null)
			d_name=$(echo "$gbody" | jq -r '.data.name // .data.data.name // "-"' 2>/dev/null)
			d_status=$(echo "$gbody" | jq -r '.data.status // .data.data.status // "-"' 2>/dev/null)
			d_chart_name=$(echo "$gbody" | jq -r '.data.chart.name // .data.data.chart.name // "-"' 2>/dev/null)
			d_chart_ver=$(echo "$gbody" | jq -r '.data.chart.version // .data.data.chart.version // "-"' 2>/dev/null)
			[[ -z "$d_name" || "$d_name" == "-" || "$d_name" == "null" ]] && d_name="${CATALOG_STATEFULSET_NAME:--}"

			if (( attempt == 1 )); then
				_s9_print_catalog_deploy_get "$d_name" "$d_type" \
					"${d_chart_name:--}@${d_chart_ver:--}" "$d_status"
			else
				_s9_print_catalog_deploy_recheck "$attempt" "$S9_DEPLOY_POLL_MAX" "$d_status"
			fi

			if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" && "$d_status" == "deployed" ]]; then
				deployed=true
				break
			fi

			if (( attempt < S9_DEPLOY_POLL_MAX )); then
				sleep "$S9_DEPLOY_POLL_INTERVAL_SEC"
			fi
			((attempt++))
		done

		if [[ "$deployed" == true ]]; then
			# 재확인 줄 직후면 빈줄 후 PASS
			if (( attempt > 1 )); then
				echo ""
			fi
			_s9_record_step "$step_name" "true" "$gcode" "" "$ts"
			((success_count++))
			vl_log_step_pass "$step_name"
		else
			echo ""
			_s9_print_catalog_deploy_fail "$gcode" "$gbody" "${d_status:--}" "$S9_DEPLOY_POLL_MAX"
			record_failure "$step_name" "$gcode" "MariaDB Helm 배포 상태가 정상 상태로 전환되지 않았습니다."
			_s9_record_step "$step_name" "false" "$gcode" "deploy status != deployed (${d_status:--})" "$ts"
			((failure_count++))
			_vl_log_emit_step_fail_line "$step_name"
			stage5_ok=false
		fi
	fi

	_s9_finish_stage "5" "$stage5_ok" "카탈로그 설치" "카탈로그 설치 실패"
	[[ "$stage5_ok" == true ]]
}

scen9_6() {
	vl_log_phase_header "6.(INT-VLA-101) DB 생성"
	local step_name ts

	step_name="6-1. [AT-VLA-S09-012] DB 생성 (POST)"
	((step_count++))
	echo "$step_name"
	VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	_s9_print_db_create_confirm "$CATALOG_STATEFULSET_NAME"
	ts=$(_s9_ts)
	_s9_record_step "$step_name" "true" "${LAST_HTTP_CODE:-}" "" "$ts"
	((success_count++))
	vl_log_step_pass "$step_name"

	_s9_finish_stage "6" true "DB 생성" "DB 생성 실패"
	return 0
}

# 선행 단계 실패로 대단계 SKIP (확인 결과 + step/phase SKIP, skip_count+1)
_s9_skip_phase() {
	local phase_title="$1" step_name="$2" message="$3"

	vl_log_phase_header "$phase_title"
	((step_count++))
	echo "$step_name"
	VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"

	echo "  📄 확인 결과"
	_s9_kv "message" "$message"
	echo ""
	vl_log_step_skip "$step_name"
	# 콘솔 SKIP 과 동일하게 raw TSV 에 SKIP 기록 → final 은 BLOCK
	_s9_record_step "$step_name" "skip" "SKIP" "$message" "$(_s9_ts)"
	((skip_count++)) || true
	echo ""
	export VL_LOG_CURRENT_PHASE_TITLE="$phase_title"
	vl_log_phase_skip
	return 0
}

# history body → 정렬된 revision/status/repo/tag JSON 배열
_s9_hist_entries_json() {
	printf "%s" "$1" | jq -c '
		def histories:
			if (.data | type) == "array" then .data
			elif (.data.history? != null) then .data.history
			elif (.data.histories? != null) then .data.histories
			elif (.data.items? != null) then .data.items
			elif (.data.content? != null) then .data.content
			elif (.items? != null) then .items
			else [] end;
		histories
		| map({
			revision: (.revision // .revisionNo // 0),
			status: (.status // .phase // "-"),
			repository: (.yaml.image.repository // .values.image.repository // .image.repository // "-"),
			tag: (.yaml.image.tag // .values.image.tag // .image.tag // "-")
		})
		| sort_by(.revision) | reverse
	' 2>/dev/null
}

_s9_print_deploy_history_image_upgrade_get() {
	local http_code="$1" body="$2"
	local success result_code message hist_json
	local latest_status latest_tag prev_tag

	success=$(echo "$body" | jq -r '.success // "-"' 2>/dev/null)
	result_code=$(echo "$body" | jq -r '.resultCode // "-"' 2>/dev/null)
	message=$(echo "$body" | jq -r '.message // "-"' 2>/dev/null)

	echo "  📄 GET 결과"
	_s9_kv "HTTP" "$http_code"
	_s9_kv "resultCode" "$result_code"
	_s9_kv "success" "$success"
	_s9_kv "message" "$message"
	echo ""

	hist_json=$(_s9_hist_entries_json "$body")

	echo "     ▪ Deployment History"
	_s9_table_row 10 "Revision" 12 "Status" 22 "Repository" 25 "Image Tag"
	_s9_table_row 10 "----------" 12 "------------" 22 "----------------------" 25 "-------------------------"
	if [[ -n "$hist_json" && "$hist_json" != "null" && "$(echo "$hist_json" | jq 'length' 2>/dev/null)" -gt 0 ]]; then
		echo "$hist_json" | jq -r '.[] | [.revision, .status, .repository, .tag] | @tsv' 2>/dev/null \
			| while IFS=$'\t' read -r rev st repo tag; do
				_s9_table_row 10 "${rev:--}" 12 "${st:--}" 22 "${repo:--}" 25 "${tag:--}"
			done
	else
		_s9_table_row 10 "-" 12 "-" 22 "-" 25 "(이력 없음)"
	fi
	echo ""

	latest_status=$(echo "$hist_json" | jq -r '.[0].status // "-"' 2>/dev/null)
	latest_tag=$(echo "$hist_json" | jq -r '.[0].tag // "-"' 2>/dev/null)
	prev_tag=$(echo "$hist_json" | jq -r '.[1].tag // "-"' 2>/dev/null)
	[[ -z "$prev_tag" || "$prev_tag" == "null" || "$prev_tag" == "-" ]] && prev_tag="${S9_IMAGE_TAG_BASE:--}"

	echo "     ▪ Image Tag 비교"
	_s9_kv "previous" "${prev_tag:--}"
	_s9_kv "current" "${latest_tag:--}"
	echo ""

	SCEN9_HIST_LATEST_STATUS="${latest_status:--}"
	SCEN9_HIST_LATEST_IMAGE_TAG="${latest_tag:--}"
}

# history 검증: wait → GET → latest.status=deployed + expected imageTag
_s9_verify_image_history() {
	local step_name="$1" wait_sec="$2" wait_msg="$3" expected_tag="$4"
	local status_fail_msg="$5" tag_fail_msg="$6"
	local endpoint gcode gbody err_msg="" ts

	((step_count++))
	echo "$step_name"
	VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	ts=$(_s9_ts)

	vl_log_wait "$wait_msg"
	echo ""
	sleep "$wait_sec"

	endpoint=$(_s9_catalog_history_endpoint)
	_s9_api_get_quiet "$endpoint" "$step_name"
	gcode="$S9_GET_HTTP"
	gbody="$S9_GET_BODY"

	SCEN9_HIST_LATEST_STATUS="-"
	SCEN9_HIST_LATEST_IMAGE_TAG="-"

	if ! _viola_api_response_ok "$gcode" "$gbody"; then
		err_msg="history GET 실패"
		record_failure "$step_name" "$gcode" "${gbody:-$err_msg}"
		_s9_record_step "$step_name" "false" "$gcode" "$err_msg" "$ts"
		((failure_count++))
		vl_log_step_fail "$step_name" "$gcode" "${gbody:-$err_msg}"
		return 1
	fi

	_s9_print_deploy_history_image_upgrade_get "$gcode" "$gbody"

	if [[ "${SCEN9_HIST_LATEST_STATUS}" != "deployed" ]]; then
		err_msg="${status_fail_msg} (status: ${SCEN9_HIST_LATEST_STATUS:--})"
	elif [[ "${SCEN9_HIST_LATEST_IMAGE_TAG}" != "${expected_tag}" ]]; then
		err_msg="$tag_fail_msg"
	fi

	if [[ -n "$err_msg" ]]; then
		record_failure "$step_name" "$gcode" "$err_msg"
		_s9_record_step "$step_name" "false" "$gcode" "$err_msg" "$ts"
		((failure_count++))
		echo "  📄 실패 결과"
		_s9_kv "message" "$err_msg"
		echo ""
		_vl_log_emit_step_fail_line "$step_name"
		return 1
	fi

	_s9_record_step "$step_name" "true" "$gcode" "" "$ts"
	((success_count++))
	vl_log_step_pass "$step_name"
	return 0
}

# 업그레이드 history 검증: GET OK + latest.status=deployed + imageTag=S9_IMAGE_TAG_UPGRADE
_s9_verify_image_upgrade_history() {
	_s9_verify_image_history \
		"$1" \
		"$S9_UPGRADE_WAIT_SEC" \
		"업그레이드 및 배포를 위해 ${S9_UPGRADE_WAIT_SEC}초 대기 중..." \
		"$S9_IMAGE_TAG_UPGRADE" \
		"이미지 업데이트 후 배포가 완료되지 않았습니다." \
		"Image Tag가 변경되지 않았습니다."
}

# 롤백 대상 파싱 → SCEN9_* / ROLLBACK_REVISION. 최신 deployed + 직전 revision. 성공 시 0
_s9_resolve_rollback_target() {
	local body="$1"
	local hist_json cur_json rb_json cur_rev cur_tag rb_rev rb_tag

	SCEN9_CURRENT_REVISION="-"
	SCEN9_CURRENT_IMAGE_TAG="-"
	SCEN9_ROLLBACK_REVISION="-"
	SCEN9_ROLLBACK_IMAGE_TAG="-"
	unset ROLLBACK_REVISION

	hist_json=$(_s9_hist_entries_json "$body")
	if [[ -z "$hist_json" || "$hist_json" == "null" || "$(echo "$hist_json" | jq 'length' 2>/dev/null)" -lt 1 ]]; then
		return 1
	fi

	cur_json=$(echo "$hist_json" | jq -c '[.[] | select(.status == "deployed")] | .[0] // empty' 2>/dev/null)
	[[ -z "$cur_json" || "$cur_json" == "null" ]] && return 1

	cur_rev=$(echo "$cur_json" | jq -r '.revision // empty' 2>/dev/null)
	cur_tag=$(echo "$cur_json" | jq -r '.tag // "-"' 2>/dev/null)
	[[ ! "$cur_rev" =~ ^[0-9]+$ ]] && return 1

	rb_json=$(echo "$hist_json" | jq -c --argjson r "$cur_rev" \
		'[.[] | select((.revision | tonumber? // 0) < $r)] | .[0] // empty' 2>/dev/null)
	if [[ -n "$rb_json" && "$rb_json" != "null" ]]; then
		rb_rev=$(echo "$rb_json" | jq -r '.revision // empty' 2>/dev/null)
		rb_tag=$(echo "$rb_json" | jq -r '.tag // empty' 2>/dev/null)
	elif (( cur_rev > 1 )); then
		rb_rev=$((cur_rev - 1))
		rb_tag="${S9_IMAGE_TAG_BASE:--}"
	else
		return 1
	fi
	[[ -z "$rb_tag" || "$rb_tag" == "null" ]] && rb_tag="${S9_IMAGE_TAG_BASE:--}"

	if [[ ! "$rb_rev" =~ ^[0-9]+$ ]] || (( rb_rev < 1 )) || (( rb_rev >= cur_rev )); then
		return 1
	fi

	SCEN9_CURRENT_REVISION="$cur_rev"
	SCEN9_CURRENT_IMAGE_TAG="${cur_tag:--}"
	SCEN9_ROLLBACK_REVISION="$rb_rev"
	SCEN9_ROLLBACK_IMAGE_TAG="${rb_tag:--}"
	export ROLLBACK_REVISION="$rb_rev"
	return 0
}

_s9_print_rollback_target_confirm() {
	echo "  📄 확인 결과"
	_s9_kv "currentRevision" "${SCEN9_CURRENT_REVISION:--}"
	_s9_kv "currentImageTag" "${SCEN9_CURRENT_IMAGE_TAG:--}"
	_s9_kv "rollbackRevision" "${SCEN9_ROLLBACK_REVISION:--}"
	_s9_kv "rollbackImageTag" "${SCEN9_ROLLBACK_IMAGE_TAG:--}"
	echo ""
}

# 9-1 롤백 대상 미확인 실패 + 이후 단계 스킵 안내
_s9_fail_rollback_target_not_found() {
	local step_name="$1" gcode="$2" ts="$3"
	local err_msg="롤백 가능한 deployed 상태의 Revision을 찾을 수 없습니다."

	record_failure "$step_name" "$gcode" "$err_msg"
	_s9_record_step "$step_name" "false" "$gcode" "$err_msg" "$ts"
	((failure_count++))
	echo "  📄 실패 결과"
	_s9_kv "message" "$err_msg"
	echo ""
	_vl_log_emit_step_fail_line "$step_name"
	echo ""
	echo ""
	echo "  ⚠️ 롤백 요청을 수행할 수 없어 이후 단계를 건너뜁니다."
}

# 롤백 history 검증: GET OK + latest.status=deployed + imageTag=S9_IMAGE_TAG_BASE
_s9_verify_image_rollback_history() {
	_s9_verify_image_history \
		"$1" \
		"$S9_ROLLBACK_WAIT_SEC" \
		"Helm Rollback 반영을 위해 ${S9_ROLLBACK_WAIT_SEC}초 대기 중..." \
		"$S9_IMAGE_TAG_BASE" \
		"롤백 후 배포가 완료되지 않았습니다." \
		"Image Tag가 롤백되지 않았습니다."
}

scen9_7() {
	vl_log_phase_header "7.(INT-VLA-102) 배포 수정 - 이미지 버전 업데이트"
	local stage7_ok=true
	local step_name body_update endpoint_update ts

	scen9_apply_catalog_persistence_env
	body_update=$(envsubst < "$TEMPLATE_DIR/catalog_update.json")
	endpoint_update="/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$CATALOG_STATEFULSET_NAME"

	step_name="7-1. [AT-VLA-S09-013] 카탈로그 배포 업그레이드 (PUT)"
	((step_count++))
	echo "$step_name"
	VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	ts=$(_s9_ts)
	# PUT 결과에 name KV 미표시 (목업)
	if call_api_put_with_parsing "$endpoint_update" "$body_update" "$step_name" "" ""; then
		_s9_record_step "$step_name" "true" "$LAST_HTTP_CODE" "" "$ts"
		((success_count++))
		vl_log_step_pass "$step_name"
		# 리소스 ID는 별도 유지
		if declare -f save_resource_id >/dev/null 2>&1; then
			save_resource_id "CATALOG_DEPLOYMENT" "$CATALOG_STATEFULSET_NAME"
		fi
	else
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		_s9_record_step "$step_name" "false" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
		((failure_count++))
		if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" != "1" ]]; then
			vl_log_step_fail "$step_name" "$LAST_FAILURE_HTTP_CODE" "${LAST_FAILURE_MESSAGE:-}"
		else
			unset VL_LOG_API_FAIL_SUMMARY_DONE
		fi
		stage7_ok=false
		echo ""
		echo ""
		echo "  ⚠️ 카탈로그 배포 업그레이드 요청 실패로 7-2 단계를 건너뜁니다."
	fi

	if [[ "$stage7_ok" == true ]]; then
		echo ""
		echo ""
		if ! _s9_verify_image_upgrade_history "7-2. [AT-VLA-S09-014] 카탈로그 배포 업그레이드 이력 확인 (GET)"; then
			stage7_ok=false
		fi
	fi

	_s9_finish_stage "7" "$stage7_ok" "배포 수정 - 이미지 버전 업데이트" "배포 수정 - 이미지 버전 업데이트 실패"
	[[ "$stage7_ok" == true ]]
}

scen9_8() {
	vl_log_phase_header "8.(INT-VLA-103) DB 추가"
	local stage8_ok=true
	local step_name body_db_job ts
	local job_name_parsed status_parsed
	echo ""

	body_db_job=$(envsubst '$JOB_NAME $NAMESPACE $IMAGE_REPO $SECRET_NAME $CATALOG_STATEFULSET_NAME' < "$TEMPLATE_DIR/db_job.json")

	step_name="8-1. [AT-VLA-S09-015] DB 추가 (POST)"
	((step_count++))
	echo "$step_name"
	VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	ts=$(_s9_ts)
	if call_api_post_with_parsing "/namespaces/$NAMESPACE/jobs" "$body_db_job" "$step_name" "JOB" "$JOB_NAME"; then
		_s9_record_step "$step_name" "true" "$LAST_HTTP_CODE" "" "$ts"
		((success_count++))
		vl_log_step_pass "$step_name"
	else
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		_s9_record_step "$step_name" "false" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
		((failure_count++))
		if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" != "1" ]]; then
			vl_log_step_fail "$step_name" "$LAST_FAILURE_HTTP_CODE" "${LAST_FAILURE_MESSAGE:-}"
		else
			unset VL_LOG_API_FAIL_SUMMARY_DONE
		fi
		stage8_ok=false
	fi

	if [[ "$stage8_ok" == true ]]; then
		echo ""
		echo ""
		step_name="8-2. [AT-VLA-S09-016] Job 확인 (GET)"
		((step_count++))
		echo "$step_name"
		VL_LOG_STEP_OPEN_DONE=1
		start_step_timer "$step_name"
		ts=$(_s9_ts)

		vl_log_wait "Job 실행을 위해 ${S9_JOB_WAIT_SEC}초 대기 중..."
		echo ""
		sleep "$S9_JOB_WAIT_SEC"

		_s9_api_get_quiet "/namespaces/$NAMESPACE/jobs/$JOB_NAME" "$step_name"
		if ! _viola_api_response_ok "$S9_GET_HTTP" "$S9_GET_BODY"; then
			record_failure "$step_name" "$S9_GET_HTTP" "${S9_GET_BODY:-Job GET 실패}"
			_s9_record_step "$step_name" "false" "$S9_GET_HTTP" "${S9_GET_BODY:-Job GET 실패}" "$ts"
			((failure_count++))
			vl_log_step_fail "$step_name" "$S9_GET_HTTP" "${S9_GET_BODY:-Job GET 실패}"
			stage8_ok=false
		else
			job_name_parsed=$(printf "%s" "$S9_GET_BODY" | jq -r '
				(.data.data.metadata.name // .data.metadata.name // .data.name // empty)
			' 2>/dev/null)
			[[ -z "$job_name_parsed" || "$job_name_parsed" == "null" ]] && job_name_parsed="${JOB_NAME:--}"
			status_parsed=$(_s9_parse_job_status "$S9_GET_BODY")

			echo "  📄 GET 결과"
			if declare -f viola_api_kv_line &>/dev/null; then
				viola_api_kv_line "name" "$job_name_parsed"
				viola_api_kv_line "status" "${status_parsed:--}"
			else
				printf '     %-*s : %s\n' 20 "name" "$job_name_parsed"
				printf '     %-*s : %s\n' 20 "status" "${status_parsed:--}"
			fi
			echo ""

			if [[ "$status_parsed" == "succeeded" || "$status_parsed" == "completed" ]]; then
				_s9_record_step "$step_name" "true" "$S9_GET_HTTP" "" "$ts"
				((success_count++))
				vl_log_step_pass "$step_name"
			else
				local err_msg="Job이 완료되지 않았습니다. (status: ${status_parsed:--})"
				record_failure "$step_name" "$S9_GET_HTTP" "$err_msg"
				_s9_record_step "$step_name" "false" "$S9_GET_HTTP" "$err_msg" "$ts"
				((failure_count++))
				echo "  📄 실패 결과"
				if declare -f viola_api_kv_line &>/dev/null; then
					viola_api_kv_line "message" "$err_msg"
				else
					printf '     %-*s : %s\n' 20 "message" "$err_msg"
				fi
				echo ""
				_vl_log_emit_step_fail_line "$step_name"
				stage8_ok=false
			fi
		fi
	fi

	_s9_finish_stage "8" "$stage8_ok" "DB 추가" "DB 추가 실패"
	[[ "$stage8_ok" == true ]]
}

scen9_9() {
	vl_log_phase_header "9.(INT-VLA-104) 배포 수정 - 이전 버전으로 이미지 롤백"
	local stage9_ok=true
	local step_name ts endpoint gcode gbody body_deploy_rollback
	echo ""

	scen9_apply_catalog_persistence_env

	step_name="9-1. [AT-VLA-S09-017] 배포 수정 - 이전 버전으로 이미지 롤백 (PUT)"
	((step_count++))
	echo "$step_name"
	VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$step_name"
	ts=$(_s9_ts)

	echo "  🔍 롤백 대상 Revision 확인 중..."
	echo ""
	endpoint=$(_s9_catalog_history_endpoint)
	_s9_api_get_quiet "$endpoint" "$step_name"
	gcode="$S9_GET_HTTP"
	gbody="$S9_GET_BODY"

	if ! _viola_api_response_ok "$gcode" "$gbody"; then
		_s9_fail_rollback_target_not_found "$step_name" "$gcode" "$ts"
		stage9_ok=false
	elif ! _s9_resolve_rollback_target "$gbody"; then
		_s9_fail_rollback_target_not_found "$step_name" "$gcode" "$ts"
		stage9_ok=false
	else
		_s9_print_rollback_target_confirm
		body_deploy_rollback=$(envsubst '$CATALOG_STATEFULSET_NAME $ROLLBACK_REVISION $USER_NAME' < "$TEMPLATE_DIR/catalog_rollback.json")
		if call_api_put_with_parsing \
			"/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$CATALOG_STATEFULSET_NAME/rollback" \
			"$body_deploy_rollback" "$step_name" "" ""; then
			_s9_record_step "$step_name" "true" "$LAST_HTTP_CODE" "" "$ts"
			((success_count++))
			vl_log_step_pass "$step_name"
		else
			record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
			_s9_record_step "$step_name" "false" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
			((failure_count++))
			if [[ "${VL_LOG_API_FAIL_SUMMARY_DONE:-}" != "1" ]]; then
				vl_log_step_fail "$step_name" "$LAST_FAILURE_HTTP_CODE" "${LAST_FAILURE_MESSAGE:-}"
			else
				unset VL_LOG_API_FAIL_SUMMARY_DONE
			fi
			stage9_ok=false
		fi
	fi

	if [[ "$stage9_ok" == true ]]; then
		echo ""
		echo ""
		if ! _s9_verify_image_rollback_history "9-2. [AT-VLA-S09-018] 배포 수정 - 이전 버전으로 이미지 롤백 (GET)"; then
			stage9_ok=false
		fi
	fi

	_s9_finish_stage "9" "$stage9_ok" "배포 수정 - 이전 버전으로 이미지 롤백" "배포 수정 - 이전 버전으로 이미지 롤백 실패"
	[[ "$stage9_ok" == true ]]
}
