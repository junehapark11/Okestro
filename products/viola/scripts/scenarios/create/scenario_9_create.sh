#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 9: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 (Create)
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
S9_PV_PVC_WAIT_SEC="${S9_PV_PVC_WAIT_SEC:-20}"
S9_DEPLOY_INITIAL_WAIT_SEC="${S9_DEPLOY_INITIAL_WAIT_SEC:-30}"
S9_DEPLOY_POLL_MAX="${S9_DEPLOY_POLL_MAX:-4}"
S9_DEPLOY_POLL_INTERVAL_SEC="${S9_DEPLOY_POLL_INTERVAL_SEC:-30}"
S9_UPGRADE_WAIT_SEC="${S9_UPGRADE_WAIT_SEC:-120}"
S9_JOB_WAIT_SEC="${S9_JOB_WAIT_SEC:-60}"
S9_ROLLBACK_PRE_WAIT_SEC="${S9_ROLLBACK_PRE_WAIT_SEC:-5}"
S9_ROLLBACK_WAIT_SEC="${S9_ROLLBACK_WAIT_SEC:-180}"
S9_STORAGE_SIZE="${S9_STORAGE_SIZE:-10Gi}"

# Catalog Deploy histories 파싱/출력 (upgrade·rollback)
print_catalog_histories_summary() {
	local response_body="$1"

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

	local has_two
	has_two=$(printf "%s" "$last_two" | jq 'length >= 2' 2>/dev/null)
	echo "   - diff (old -> new):"
	if [[ "$has_two" == "true" ]]; then
		local _new _old diff_lines
		_new=$(printf "%s" "$last_two" | jq -c '.[0]')
		_old=$(printf "%s" "$last_two" | jq -c '.[1]')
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

# -----------------------------------------------------------------------------
# 시나리오 9 공통 헬퍼 (scenario_6 패턴)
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
		return 0
	fi
	record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	_s9_record_step "$step_name" "false" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
	((failure_count++))
	return 1
}

_s9_do_post_template() {
	local step_name="$1" endpoint="$2" template_file="$3"
	local resource_type="${4:-}" resource_name="${5:-}"
	local payload
	payload=$(envsubst < "$TEMPLATE_DIR/$template_file")
	_s9_do_post "$step_name" "$endpoint" "$payload" "$resource_type" "$resource_name"
}

_s9_do_put() {
	local step_name="$1" endpoint="$2" payload="$3"
	local resource_type="${4:-}" resource_name="${5:-}"
	((step_count++))
	vl_log_step_begin "$step_name"
	local ts
	ts=$(_s9_ts)
	if call_api_put_with_parsing "$endpoint" "$payload" "$step_name" "$resource_type" "$resource_name"; then
		_s9_record_step "$step_name" "true" "$LAST_HTTP_CODE" "" "$ts"
		((success_count++))
		return 0
	fi
	record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	_s9_record_step "$step_name" "false" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
	((failure_count++))
	return 1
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

# GET 성공 + optional history 요약 + latest status=deployed 검증
_s9_verify_catalog_history_deployed() {
	local step_name="$1" show_summary="${2:-1}"
	((step_count++))
	vl_log_step_begin "$step_name"
	local ts endpoint gcode gbody
	ts=$(_s9_ts)
	endpoint=$(_s9_catalog_history_endpoint)
	call_api_get_with_parsing "$endpoint" "$step_name" || true
	gcode="$API_PARSE_HTTP_CODE"
	gbody="$API_PARSE_RESPONSE_BODY"
	if _viola_api_response_ok "$gcode" "$gbody"; then
		if [[ "$show_summary" == 1 ]]; then
			if command -v jq >/dev/null 2>&1 && echo "$gbody" | jq -e . >/dev/null 2>&1; then
				print_catalog_histories_summary "$gbody"
			else
				echo "   - history: (jq 미설치 또는 응답 파싱 불가)"
			fi
		fi
		local latest_status
		latest_status=$(printf "%s" "$gbody" | jq -r '.data | sort_by(.revision // .revisionNo // 0) | last | (.status // .phase // "-")' 2>/dev/null)
		if [[ "${latest_status}" == "deployed" ]]; then
			_s9_record_step "$step_name" "true" "$gcode" "" "$ts"
			((success_count++))
			return 0
		fi
		local err_msg="latest.status != deployed (${latest_status:--})"
		record_failure "$step_name" "$gcode" "$err_msg"
		_s9_record_step "$step_name" "false" "$gcode" "$err_msg" "$ts"
		((failure_count++))
		return 1
	fi
	record_failure "$step_name" "$gcode" "$gbody"
	_s9_record_step "$step_name" "false" "$gcode" "$gbody" "$ts"
	((failure_count++))
	return 1
}

_s9_print_secret_data_from_body() {
	local gbody="$1"
	local d_mariadb_pw_b64 d_repl_pw_b64 d_root_pw_b64
	local d_mariadb_pw d_repl_pw d_root_pw
	d_mariadb_pw_b64=$(echo "$gbody" | jq -r '.data.data.data["mariadb-password"] // empty' 2>/dev/null)
	d_repl_pw_b64=$(echo "$gbody" | jq -r '.data.data.data["mariadb-replication-password"] // empty' 2>/dev/null)
	d_root_pw_b64=$(echo "$gbody" | jq -r '.data.data.data["mariadb-root-password"] // empty' 2>/dev/null)
	d_mariadb_pw="$d_mariadb_pw_b64"
	d_repl_pw="$d_repl_pw_b64"
	d_root_pw="$d_root_pw_b64"
	if command -v base64 >/dev/null 2>&1; then
		[[ -n "$d_mariadb_pw_b64" ]] && d_mariadb_pw=$(printf "%s" "$d_mariadb_pw_b64" | base64 --decode 2>/dev/null || printf "%s" "$d_mariadb_pw_b64")
		[[ -n "$d_repl_pw_b64" ]] && d_repl_pw=$(printf "%s" "$d_repl_pw_b64" | base64 --decode 2>/dev/null || printf "%s" "$d_repl_pw_b64")
		[[ -n "$d_root_pw_b64" ]] && d_root_pw=$(printf "%s" "$d_root_pw_b64" | base64 --decode 2>/dev/null || printf "%s" "$d_root_pw_b64")
	fi
	echo "   - data               :"
	[[ -n "$d_mariadb_pw" ]] && echo "      -- mariadb-password: $d_mariadb_pw"
	[[ -n "$d_repl_pw" ]] && echo "      -- mariadb-replication-password: $d_repl_pw"
	[[ -n "$d_root_pw" ]] && echo "      -- mariadb-root-password: $d_root_pw"
}

_s9_print_catalog_detail_from_body() {
	local gbody="$1"
	local cid ctype cname ccats hname cver repo cby
	cid=$(echo "$gbody" | jq -r '.data.id // .data.data.id // empty' 2>/dev/null)
	ctype=$(echo "$gbody" | jq -r '.data.catalogType // .data.data.catalogType // "-"' 2>/dev/null)
	cname=$(echo "$gbody" | jq -r '.data.catalogName // .data.data.catalogName // "-"' 2>/dev/null)
	ccats=$(echo "$gbody" | jq -r '(.data.categories // .data.data.categories // []) | join(", ")' 2>/dev/null)
	hname=$(echo "$gbody" | jq -r '.data.helmChartName // .data.data.helmChartName // "-"' 2>/dev/null)
	cver=$(echo "$gbody" | jq -r '.data.chartVersion // .data.data.chartVersion // "-"' 2>/dev/null)
	repo=$(echo "$gbody" | jq -r '.data.repositoryUrl // .data.data.repositoryUrl // "-"' 2>/dev/null)
	cby=$(echo "$gbody" | jq -r '.data.createdBy // .data.data.createdBy // "-"' 2>/dev/null)
	echo "   - data "
	echo "      -- id: ${cid:-$CATALOG_ID}"
	echo "      -- catalogType: ${ctype:-"-"}"
	echo "      -- catalogName: ${cname:-"-"}"
	echo "      -- categories: ${ccats:-"-"}"
	echo "      -- helmChartName: ${hname:-"-"}"
	echo "      -- chartVersion: ${cver:-"-"}"
	echo "      -- repositoryUrl: ${repo:-"-"}"
	echo "      -- createdBy: ${cby:-"-"}"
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
	echo -e "${YELLOW}[사전 확인] 시나리오 9 — Helm · Harbor${NC}"
	echo -e "${YELLOW} 본 시나리오는 Helm 차트를 Harbor에서 사용할 수 있어야 진행할 수 있습니다.${NC}"
	ui_divider thin --color yellow
	echo ""
	echo "  Helm 차트(mariadb)가 Harbor에 등록되어 있고, 배포에 사용할 수 있나요?"
	read -r -p "      → y/n: " _helm_q
	echo ""

	if _s9_is_yes "$_helm_q"; then
		echo -e "  ${GREEN}✓ Helm · Harbor 사전 확인 완료${NC}"
		echo ""
		return 0
	fi

	echo -e "${RED}❌ 사전 확인: Helm(Harbor) 사용 가능 여부가 y(또는 yes)여야 진행할 수 있습니다.${NC}"
	echo -e "  ${YELLOW}▶▶▶ [INFO] Harbor에 mariadb Helm 차트가 등록·사용 가능한지 확인한 뒤 다시 실행해 주세요.${NC}\n"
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

	local stage_ok=true

	if _s9_do_post_template "2-1. [AT-VLA-S09-002] MariaDB용 PV 생성 (POST)" \
		"/persistentvolumes" "pv_mariadb.json" "PV" "$PV_NAME"; then
		save_resource_id "PV" "$PV_NAME"
	else
		stage_ok=false
	fi
	echo ""

	if [[ "$stage_ok" != true ]]; then
		return 1
	fi

	if _s9_do_post_template "2-2. [AT-VLA-S09-002] MariaDB용 PVC 생성 (POST)" \
		"/namespaces/$NAMESPACE/persistentvolumeclaims" "pvc_mariadb.json" "PVC" "$PVC_NAME"; then
		save_resource_id "PVC" "$PVC_NAME"
		save_resource_id "S9_USE_STATIC_PVC" "1"
		rewrite_resource_id "STORAGE_CLASS" ""
	else
		stage_ok=false
	fi
	echo ""

	if [[ "$stage_ok" != true ]]; then
		return 1
	fi

	vl_log_wait "PV/PVC Bound 상태 확인을 위해 ${S9_PV_PVC_WAIT_SEC}초 대기"
	sleep "$S9_PV_PVC_WAIT_SEC"
	return 0
}

scen9_select_storageclass() {
	unset STORAGE_CLASS_NAME
	unset S9_USE_STATIC_PVC
	echo -e "  🔍 클러스터 StorageClass 목록을 조회합니다..."
	viola_interactive_select_storageclass "simple" 1 "${resource_prefix}-mariadb-pvc" "brief"
}

# Harbor image-registry API 응답 로그 (단계별 구분용)
scen9_harbor_print_api() {
	local label="$1" http_code="$2" body="$3"
	local _succ _rcode _msg
	echo ""
	echo "  ── ${label} ──"
	_succ=$(echo "$body" | jq -r '.success // "-"' 2>/dev/null)
	local _rcode
	_rcode=$(echo "$body" | jq -r '.resultCode // "-"' 2>/dev/null)
	_msg=$(echo "$body" | jq -r '.message // empty' 2>/dev/null)
	echo "     HTTP ${http_code}  |  success=${_succ}  |  resultCode=${_rcode}"
	[[ -n "$_msg" ]] && echo "     message: ${_msg}"
}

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

# Harbor 프로젝트(charts|library) 아티팩트 조회·출력. 결과는 SCEN9_HV_* 변수에 설정
_s9_harbor_inspect_project() {
	local harbor_prefix="$1" project="$2" image_name="$3" step_label="$4"
	local chart_only="${5:-0}"

	echo -e "\n  ▶ 프로젝트: ${project}"
	local _repos_resp _repos_code _repos_body
	_repos_resp=$(api_get_with_status "${harbor_prefix}/${project}/repositories" "$step_label (${project}/repositories)")
	parse_api_response "$_repos_resp"
	_repos_code="$API_PARSE_HTTP_CODE"
	_repos_body="$API_PARSE_RESPONSE_BODY"
	scen9_harbor_print_api "${project} · GET ${harbor_prefix}/${project}/repositories" "$_repos_code" "$_repos_body"

	local _art_ep="${harbor_prefix}/${project}/repository/artifacts?repositoryName=${image_name}"
	echo -e "\n     · artifacts API:"
	echo "       ${DOMAIN%/}${_art_ep}"

	scen9_harbor_fetch_artifacts "$harbor_prefix" "$project" "$image_name" "$step_label (${project}/artifacts)" || true
	local _art_code="$SCEN9_HARBOR_ART_CODE"
	local _art_body="$SCEN9_HARBOR_ART_BODY"

	SCEN9_HV_HTTP="$_art_code"
	SCEN9_HV_OK=""
	SCEN9_HV_HAS_PATH=false
	SCEN9_HV_VERSIONS=""

	if [[ "$_art_code" =~ ^(200|201|202)$ ]] && command -v jq >/dev/null 2>&1 && echo "$_art_body" | jq -e . >/dev/null 2>&1; then
		SCEN9_HV_OK=$(echo "$_art_body" | jq -r '.success // empty' 2>/dev/null)
		[[ -z "$SCEN9_HV_OK" || "$SCEN9_HV_OK" == "null" ]] && SCEN9_HV_OK="true"
		local _data_len
		_data_len=$(echo "$_art_body" | jq -r '(.data // []) | length' 2>/dev/null)
		[[ "${_data_len:-0}" -gt 0 ]] && SCEN9_HV_HAS_PATH=true
	fi

	if [[ "$SCEN9_HV_OK" == "true" ]]; then
		if [[ "$chart_only" == 1 ]]; then
			SCEN9_HV_VERSIONS=$(echo "$_art_body" | jq -r '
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
		else
			SCEN9_HV_VERSIONS=$(echo "$_art_body" | jq -r '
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
}

_s9_confirm_harbor_push() {
	local step_name="$1"
	((step_count++))
	vl_log_step_begin "$step_name"
	local push_done
	if [[ "${VIOLA_BATCH_MODE:-}" == "1" ]]; then
		push_done="y"
		echo -e "  >> (배치) Biz-Cluster Harbor Push 확인: y"
	else
		read -r -p "  >> Biz-Cluster에서 mariadb docker, helm chart 이미지를 Harbor에 Push 수행을 진행하셨습니까? (y/n): " push_done
	fi
	local push_done_norm
	push_done_norm=$(_s9_normalize_yn "$push_done")
	echo -e "\n >> 사용자 응답: ${push_done_norm}"
	if _s9_is_yes "$push_done"; then
		((success_count++))
		end_step_timer "$step_name" >/dev/null
		return 0
	fi
	echo " 🔙 Biz-Cluster에서 mariadb docker, helm chart 이미지를 Harbor에 Push 수행해주세요."
	echo "  →  scripts/biz-cluster-script/harbor-image-push 내의 docker-image-push.sh, helm-push.sh"
	local err_msg="❌ docker, helm chart 사전 이미지 Push 미수행"
	record_failure "$step_name" "" "$err_msg"
	end_step_timer "$step_name" >/dev/null
	((failure_count++))
	echo "$err_msg"
	return 1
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

	export NAMESPACE="$NAMESPACE"
	export USER_ID="$USER_ID"
	export USER_NAME="$USER_NAME"
	export IMAGE_REPO="${IMAGE_A%%/*}"
	export WorkerNodeName="$WorkerNodeName"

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
	# scen9_6: 카탈로그 설치 init script(db 생성) — scen9_5와 동일 성공 여부
	major_total_stages=$((major_total_stages + 1))
	[[ "$_stage_ok" == true ]] && major_success_stages=$((major_success_stages + 1))
	vl_log_phase_sep

	for _stage_fn in scen9_7 scen9_8 scen9_9; do
		major_total_stages=$((major_total_stages + 1))
		if "$_stage_fn"; then
			major_success_stages=$((major_success_stages + 1))
		fi
		vl_log_phase_sep
	done

	local total_stages=$major_total_stages
	local failure_stages=$((total_stages - major_success_stages))
	local scenario_duration
	scenario_duration=$(end_scenario_timer "$scenario_name")

	echo ""
	ui_divider thin "${VL_LOG_PHASE_DIVIDER_WIDTH:-100}"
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

	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}

scen9_1() {
	vl_log_phase_header "1.(INT-VLA-095) mariadb helm chart 이미지 추가 및 확인"
	local stage1_ok=true
	local stage1_fail_note="" stage1_fail_http="" http_code=""
	local tc_step_name="1. [AT-VLA-S09-001] mariadb helm chart 이미지 추가 및 확인 (POST)"
	VL_LOG_STEP_OPEN_DONE=1
	start_step_timer "$tc_step_name"

	local step_name="1-1. [AT-VLA-S09-001] mariadb helm chart 이미지 추가 및 확인 (POST)"
	if ! _s9_confirm_harbor_push "$step_name"; then
		stage1_fail_note="❌ docker, helm chart 사전 이미지 Push 미수행"
		stage1_ok=false
	fi
	echo ""

	if [[ "$stage1_ok" == true ]]; then
		step_name="1-2. [AT-VLA-S09-001] mariabd helm chart 이미지 추가 및 확인 (POST)"
		((step_count++))
		vl_log_step_begin "$step_name"

		local harbor_prefix="/image-registry/0/project"
		local image_name="mariadb"
		local check_success=false
		local has_path_charts=false has_path_lib=false
		local versions_charts="" versions_lib=""

		echo -e "\n  ▶ Harbor image-registry 조회 (repository: ${image_name}) \n"

		local proj_resp proj_code proj_body
		proj_resp=$(api_get_with_status "${harbor_prefix}" "$step_name (projects)")
		parse_api_response "$proj_resp"
		proj_code="$API_PARSE_HTTP_CODE"
		proj_body="$API_PARSE_RESPONSE_BODY"
		scen9_harbor_print_api "projects · GET ${harbor_prefix}" "$proj_code" "$proj_body"

		_s9_harbor_inspect_project "$harbor_prefix" "charts" "$image_name" "$step_name" 1
		http_code="$SCEN9_HV_HTTP"
		has_path_charts="$SCEN9_HV_HAS_PATH"
		versions_charts="$SCEN9_HV_VERSIONS"

		_s9_harbor_inspect_project "$harbor_prefix" "library" "$image_name" "$step_name" 0
		has_path_lib="$SCEN9_HV_HAS_PATH"
		versions_lib="$SCEN9_HV_VERSIONS"

		echo -e "\n  ── 검증 결과 ── \n"

		local has_path_any=false
		[[ "$has_path_charts" == "true" || "$has_path_lib" == "true" ]] && has_path_any=true
		local versions_combined v_base v_upgrade
		versions_combined=$(printf "%s\n%s\n" "$versions_charts" "$versions_lib" | sort -u)
		v_base=$(echo "$versions_combined" | grep -E "^${S9_CHART_VERSION_BASE//./\\.}$" || true)
		v_upgrade=$(echo "$versions_combined" | grep -E "^${S9_CHART_VERSION_UPGRADE//./\\.}$" || true)

		if [[ "$has_path_any" == true && -n "$v_base" && -n "$v_upgrade" ]]; then
			echo -e "\n  ✅ charts/library mariadb 아티팩트 및 버전(${S9_CHART_VERSION_BASE}, ${S9_CHART_VERSION_UPGRADE}) 확인\n"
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

		if [[ "$check_success" == true ]]; then
			end_step_timer "$step_name" >/dev/null
			((success_count++))
		else
			local err_msg="1-2. Harbor mariadb 아티팩트 확인 실패"
			record_failure "$step_name" "$http_code" "$err_msg"
			end_step_timer "$step_name" >/dev/null
			stage1_fail_note="$err_msg"
			stage1_fail_http="$http_code"
			((failure_count++))
			stage1_ok=false
		fi
	fi

	local _tc_ts _tc_dur
	_tc_ts=$(_s9_ts)
	_tc_dur="$(end_step_timer "$tc_step_name")"
	if [[ "$stage1_ok" == true ]]; then
		record_step_result "$tc_step_name" "true" "$_tc_dur" "${http_code:-}" "" "$_tc_ts"
	else
		record_step_result "$tc_step_name" "false" "$_tc_dur" "${stage1_fail_http:-}" "${stage1_fail_note:-1단계 실패}" "$_tc_ts"
	fi

	_s9_finish_stage "1" "$stage1_ok" "mariadb helm chart 이미지 추가 및 확인" "mariadb helm chart 이미지 추가 및 확인 실패"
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
			local step_name="2-1. [AT-VLA-S09-003] StorageClass 확인 (GET): $STORAGE_CLASS_NAME"
			vl_log_step_begin "$step_name"
			_s9_api_get "/storage-class/$STORAGE_CLASS_NAME" "$step_name"
			if _viola_api_response_ok "$S9_GET_HTTP" "$S9_GET_BODY"; then
				print_storageclass_details_from_body "$S9_GET_BODY"
				_s9_finalize_step "$step_name" true "$S9_GET_HTTP" ""
				save_resource_id "STORAGE_CLASS" "$STORAGE_CLASS_NAME"
				rewrite_resource_id "S9_USE_STATIC_PVC" ""
			else
				_s9_finalize_step "$step_name" false "$S9_GET_HTTP" "$S9_GET_BODY"
				stage2_ok=false
			fi
			echo ""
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
		if [[ -n "${S9_USE_STATIC_PVC:-}" ]]; then
			_s9_finish_stage "2" true "PV/PVC(static) 스토리지 준비 ($PVC_NAME)" ""
			return 0
		fi
		_s9_finish_stage "2" true "StorageClass 사용 ($STORAGE_CLASS_NAME)" ""
		return 0
	fi
	_s9_finish_stage "2" false "" "MariaDB 스토리지 준비 실패"
	return 1
}

scen9_3() {
	vl_log_phase_header "3.(INT-VLA-097) mariadb를 위한 secret 생성"
	local stage3_ok=true
	echo ""

	if _s9_do_post_template "3-1. [AT-VLA-S09-005] mariadb를 위한 secret 생성 (POST)" \
		"/namespaces/$NAMESPACE/secrets" "secret_mariadb.json" "SECRET" "$SECRET_NAME"; then
		:
	else
		stage3_ok=false
	fi
	echo ""

	if [[ "$stage3_ok" == true ]]; then
		((step_count++))
		local step_name="3-2. [AT-VLA-S09-006] mariadb를 위한 secret 확인 (GET)"
		vl_log_step_begin "$step_name"
		_s9_api_get "/namespaces/$NAMESPACE/secrets/$SECRET_NAME" "$step_name"
		if _viola_api_response_ok "$S9_GET_HTTP" "$S9_GET_BODY"; then
			_s9_print_secret_data_from_body "$S9_GET_BODY"
			_s9_finalize_step "$step_name" true "$S9_GET_HTTP" ""
		else
			_s9_finalize_step "$step_name" false "$S9_GET_HTTP" "$S9_GET_BODY"
			stage3_ok=false
		fi
	fi

	_s9_finish_stage "3" "$stage3_ok" "mariadb를 위한 secret 생성" "mariadb를 위한 secret 생성 실패"
	[[ "$stage3_ok" == true ]]
}

scen9_4() {
	vl_log_phase_header "4.(INT-VLA-098) 카탈로그 생성"
	local stage4_ok=true
	echo ""

	unset LAST_RESPONSE_ID
	unset CATALOG_ID

	scen9_apply_catalog_persistence_env
	((step_count++))
	local step_name="4-1. [AT-VLA-S09-007] 카탈로그 생성 (POST)"
	vl_log_step_begin "$step_name"
	local body_catalog ts
	body_catalog=$(envsubst < "$TEMPLATE_DIR/catalog.json")
	ts=$(_s9_ts)
	if call_api_post_multipart_with_parsing "/service-catalogs/catalogs" "$body_catalog" "$step_name" "CATALOG" "$CATALOG_NAME"; then
		_s9_record_step "$step_name" "true" "$LAST_HTTP_CODE" "" "$ts"
		((success_count++))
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
		stage4_ok=false
	fi
	echo ""

	if [[ "$stage4_ok" == true ]]; then
		((step_count++))
		step_name="4-2. [AT-VLA-S09-008] 카탈로그 확인 (GET)"
		vl_log_step_begin "$step_name"
		_s9_api_get "/service-catalogs/catalogs/$CATALOG_ID" "$step_name"
		if _viola_api_response_ok "$S9_GET_HTTP" "$S9_GET_BODY"; then
			_s9_print_catalog_detail_from_body "$S9_GET_BODY"
			_s9_finalize_step "$step_name" true "$S9_GET_HTTP" ""
		else
			_s9_finalize_step "$step_name" false "$S9_GET_HTTP" "$S9_GET_BODY"
			stage4_ok=false
		fi
	fi

	_s9_finish_stage "4" "$stage4_ok" "카탈로그 생성" "카탈로그 생성 실패"
	[[ "$stage4_ok" == true ]]
}

scen9_5() {
	vl_log_phase_header "5.(INT-VLA-099) 카탈로그 설치" no_divider
	vl_log_phase_header "6.(INT-VLA-101) db 생성"
	local stage5_ok=true
	echo ""

	scen9_apply_catalog_persistence_env
	local body_deploy
	body_deploy=$(envsubst < "$TEMPLATE_DIR/catalog_deploy.json")
	if _s9_do_post "5-1. [AT-VLA-S09-009] 카탈로그 설치 (POST)" \
		"/service-catalogs/catalogs/$CATALOG_ID/deploy" "$body_deploy" \
		"CATALOG_DEPLOYMENT" "$CATALOG_STATEFULSET_NAME"; then
		# init script db 생성은 배포 본문에 포함 — TC 추적용 가상 단계
		((step_count++))
		local step_db_trace="5-1b. [AT-VLA-S09-012] db 생성 (POST) "
		vl_log_step_begin "$step_db_trace"
		record_step_result "$step_db_trace" "true" "$(end_step_timer "$step_db_trace")" "$LAST_HTTP_CODE" "" "$(_s9_ts)"
	else
		stage5_ok=false
	fi
	echo ""

	if [[ "$stage5_ok" == true ]]; then
		((step_count++))
		local step_name="5-2. [AT-VLA-S09-010] 카탈로그 설치 - mariadb helm deploy 확인 (GET)"
		vl_log_step_begin "$step_name"

		local endpoint_deploy attempt=1 deployed=false
		local gcode="" gbody="" gok=""
		local d_type="" d_name="" d_ns="" d_status="" d_chart_name="" d_chart_ver=""

		endpoint_deploy=$(_s9_catalog_deploy_endpoint)
		echo ""
		vl_log_wait "배포를 위해 ${S9_DEPLOY_INITIAL_WAIT_SEC}초 대기"
		sleep "$S9_DEPLOY_INITIAL_WAIT_SEC"

		while (( attempt <= S9_DEPLOY_POLL_MAX )); do
			call_api_get_with_parsing "${endpoint_deploy}" "$step_name - 시도 ${attempt}/${S9_DEPLOY_POLL_MAX}" || true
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
			echo -e "      -- chart     : ${d_chart_name:-"-"}@${d_chart_ver:-"-"} \n"

			if [[ "$gcode" =~ ^(200|201|202)$ && "$gok" == "true" && "$d_status" == "deployed" ]]; then
				deployed=true
				break
			fi

			if (( attempt < S9_DEPLOY_POLL_MAX )); then
				vl_log_wait "배포 상태 대기: ${S9_DEPLOY_POLL_INTERVAL_SEC}초 후 재확인"
        echo ""
				sleep "$S9_DEPLOY_POLL_INTERVAL_SEC"
			fi
			((attempt++))
		done

		if [[ "$deployed" == true ]]; then
			_s9_finalize_step "$step_name" true "$gcode" ""
		else
			_s9_finalize_step "$step_name" false "$gcode" "$gbody"
			stage5_ok=false
		fi
	fi

	echo ""
	if [[ "$stage5_ok" == true ]]; then
		export VL_LOG_CURRENT_PHASE_TITLE="5.(INT-VLA-099) 카탈로그 설치"
		vl_log_phase_pass
		export VL_LOG_CURRENT_PHASE_TITLE="6.(INT-VLA-101) db 생성"
		vl_log_phase_pass
		echo "   >> INT-VLA-101의 경우, 카탈로그 생성/설치 시 init script로 실행됩니다. Biz Cluster에서 post script를 통해 DB를 확인해주세요."
		return 0
	fi
	export VL_LOG_CURRENT_PHASE_TITLE="5.(INT-VLA-099) 카탈로그 설치"
	vl_log_phase_fail
	export VL_LOG_CURRENT_PHASE_TITLE="6.(INT-VLA-101) db 생성"
	vl_log_phase_fail
	return 1
}

scen9_7() {
	vl_log_phase_header "7.(INT-VLA-102) 배포 수정 - 이미지 버전 업데이트"
	local stage7_ok=true
	echo ""

	scen9_apply_catalog_persistence_env
	local body_update endpoint_update
	body_update=$(envsubst < "$TEMPLATE_DIR/catalog_update.json")
	endpoint_update="/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$CATALOG_STATEFULSET_NAME"

	if ! _s9_do_put "7-1. [AT-VLA-S09-013] Catalog Deploy 업그레이드 (PUT)" \
		"$endpoint_update" "$body_update" "CATALOG_DEPLOYMENT" "$CATALOG_STATEFULSET_NAME"; then
		stage7_ok=false
	fi

	if [[ "$stage7_ok" == true ]]; then
		echo ""
		vl_log_wait "catalog deploy 업그레이드 배포를 위해 ${S9_UPGRADE_WAIT_SEC}초 대기"
		sleep "$S9_UPGRADE_WAIT_SEC"
		echo ""

		if ! _s9_verify_catalog_history_deployed "7-2. [AT-VLA-S09-014] Catalog Deploy 업그레이드 history (GET)"; then
			stage7_ok=false
		fi
		echo ""
	fi

	_s9_finish_stage "7" "$stage7_ok" "배포 수정 - 이미지 버전 업데이트" "배포 수정 - 이미지 버전 업데이트 실패"
	[[ "$stage7_ok" == true ]]
}

scen9_8() {
	vl_log_phase_header "8.(INT-VLA-103) db 추가"
	local stage8_ok=true
	echo ""

	local body_db_job
	body_db_job=$(envsubst '$JOB_NAME $NAMESPACE $IMAGE_REPO $SECRET_NAME $CATALOG_STATEFULSET_NAME' < "$TEMPLATE_DIR/db_job.json")
	if ! _s9_do_post "8-1. [AT-VLA-S09-015] db 추가 (POST)" \
		"/namespaces/$NAMESPACE/jobs" "$body_db_job" "JOB" "$JOB_NAME"; then
		stage8_ok=false
	fi

	echo ""
	vl_log_wait "job 동작을 위해 ${S9_JOB_WAIT_SEC}초 대기"
	sleep "$S9_JOB_WAIT_SEC"
	echo ""

	if [[ "$stage8_ok" == true ]]; then
		((step_count++))
		local step_name="8-2. [AT-VLA-S09-016] db 추가 (GET)"
		vl_log_step_begin "$step_name"
		_s9_api_get "/namespaces/$NAMESPACE/jobs/$JOB_NAME" "$step_name"
		if _viola_api_response_ok "$S9_GET_HTTP" "$S9_GET_BODY"; then
			local job_name_parsed status_parsed
			job_name_parsed=$(printf "%s" "$S9_GET_BODY" | jq -r '
				(.data.data.metadata.name // .data.metadata.name // .data.name // "-")
			' 2>/dev/null)
			status_parsed=$(_s9_parse_job_status "$S9_GET_BODY")
			echo "   - job (요약):"
			echo "      -- name=${job_name_parsed}"
			echo "      -- status=${status_parsed}"
			if [[ "$status_parsed" == "succeeded" || "$status_parsed" == "completed" ]]; then
				_s9_finalize_step "$step_name" true "$S9_GET_HTTP" ""
			else
				_s9_finalize_step "$step_name" false "$S9_GET_HTTP" "job status != succeeded|completed"
				stage8_ok=false
			fi
		else
			_s9_finalize_step "$step_name" false "$S9_GET_HTTP" "$S9_GET_BODY"
			stage8_ok=false
		fi
		echo ""
	fi

	_s9_finish_stage "8" "$stage8_ok" "db 추가" "db 추가 실패"
	[[ "$stage8_ok" == true ]]
}

scen9_9() {
	vl_log_phase_header "9.(INT-VLA-104) 배포 수정 - 이전버전으로 이미지 버전 롤백"
	local stage9_ok=true
	echo ""

	((step_count++))
	local step_name="9-1. [AT-VLA-S09-018] 배포 이력에서 롤백 대상 revision 확인 (GET)"
	vl_log_step_begin "$step_name"
	local endpoint ts gcode gbody
	endpoint=$(_s9_catalog_history_endpoint)
	ts=$(_s9_ts)
	call_api_get_with_parsing "${endpoint}" "$step_name" || true
	gcode="$API_PARSE_HTTP_CODE"
	gbody="$API_PARSE_RESPONSE_BODY"
	echo ""

	if _viola_api_response_ok "$gcode" "$gbody"; then
		local rev_found=false latest_deployed_json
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
			_s9_record_step "$step_name" "true" "$gcode" "" "$ts"
			((success_count++))
		else
			local err_msg="no deployed revision found in history"
			_s9_record_step "$step_name" "false" "$gcode" "$err_msg" "$ts"
			((failure_count++))
			stage9_ok=false
		fi
	else
		_s9_record_step "$step_name" "false" "$gcode" "$gbody" "$ts"
		((failure_count++))
		stage9_ok=false
	fi
	echo ""

	if [[ "$stage9_ok" != true ]]; then
		echo "  ⏹ 9-1 실패로 9-2/9-3 단계를 건너뜁니다."
		echo ""
		vl_log_phase_fail "9" "배포 수정 - 이전버전 이미지 롤백 실패"
		return 1
	fi

	sleep "$S9_ROLLBACK_PRE_WAIT_SEC"

	step_name="9-2. [AT-VLA-S09-017] 배포 수정 - 이전버전으로 이미지 버전 롤백 (PUT)"
	if [[ -z "$ROLLBACK_REVISION" || ! "$ROLLBACK_REVISION" =~ ^[0-9]+$ || "$ROLLBACK_REVISION" -lt 1 ]]; then
		echo "  ❌ 유효하지 않은 ROLLBACK_REVISION('${ROLLBACK_REVISION:-}')"
		((step_count++))
		vl_log_step_begin "$step_name"
		record_failure "$step_name" "" "invalid ROLLBACK_REVISION"
		_s9_record_step "$step_name" "false" "" "invalid ROLLBACK_REVISION" "$(_s9_ts)"
		((failure_count++))
		echo ""
		vl_log_phase_fail "9" "배포 수정 - 이전버전 이미지 롤백 실패"
		return 1
	fi

	local body_deploy_rollback
	body_deploy_rollback=$(envsubst '$CATALOG_STATEFULSET_NAME $ROLLBACK_REVISION $USER_NAME' < "$TEMPLATE_DIR/catalog_rollback.json")
	if ! _s9_do_put "$step_name" \
		"/service-catalogs/namespaces/$NAMESPACE/catalog-deploys/$CATALOG_STATEFULSET_NAME/rollback" \
		"$body_deploy_rollback"; then
		echo ""
		vl_log_phase_fail "9" "배포 수정 - 이전버전 이미지 롤백 실패"
		return 1
	fi

	echo ""
	vl_log_wait "Helm Rollback 동작을 위해 ${S9_ROLLBACK_WAIT_SEC}초 대기"
	sleep "$S9_ROLLBACK_WAIT_SEC"

	if _s9_verify_catalog_history_deployed "9-3. [AT-VLA-S09-018] Catalog Deploy 롤백 history 확인 (GET)"; then
		echo ""
		vl_log_phase_pass "9" "배포 수정 - 이전버전 이미지 롤백"
		return 0
	fi
	echo ""
	vl_log_phase_fail "9" "배포 수정 - 이전버전 이미지 롤백 실패"
	return 1
}