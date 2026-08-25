#!/bin/bash
# =============================================================================
# 시나리오 11: CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 (Create)
# =============================================================================
# AT/INT/tc_name 매핑: report/tc_registry/viola/s11_auto_mat.tsv

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

TEMPLATE_DIR="$PROJECT_ROOT/templates/s11"

# -----------------------------------------------------------------------------
# Step / API 헬퍼
# -----------------------------------------------------------------------------

s11_record_step_result() {
	if declare -f _vl_log_orig_record_step_result >/dev/null 2>&1; then
		_vl_log_orig_record_step_result "$@"
	else
		record_step_result "$@"
	fi
	local step_name="$1" success="$2"
	if [[ "$success" == "true" ]]; then
		vl_log_step_pass "$step_name"
	elif [[ "$success" == "false" ]]; then
		vl_log_step_fail "$step_name" "${4:-}" "${5:-}"
	fi
}

_s11_ts() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

_s11_kv() { viola_api_kv_line "$1" "$2"; }

_s11_api_get() {
	local endpoint="$1" label="$2" resp
	resp=$(api_get_with_status "$endpoint" "$label")
	parse_api_response "$resp"
	S11_GET_HTTP="$API_PARSE_HTTP_CODE"
	S11_GET_BODY="$API_PARSE_RESPONSE_BODY"
}

_s11_api_get_quiet() {
	local endpoint="$1" label="$2"
	local saved_quiet="${VL_API_PRINT_QUIET:-}"
	VL_API_PRINT_QUIET=1
	_s11_api_get "$endpoint" "$label"
	if [[ -n "$saved_quiet" ]]; then
		VL_API_PRINT_QUIET="$saved_quiet"
	else
		unset VL_API_PRINT_QUIET
	fi
}

_s11_finalize_step() {
	local step_name="$1" ok="$2" http_code="$3" err_msg="$4"
	local ts
	ts=$(_s11_ts)
	if [[ "$ok" == true ]]; then
		((success_count++))
		s11_record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code" "" "$ts"
		return 0
	fi
	((failure_count++))
	record_failure "$step_name" "$http_code" "$err_msg"
	s11_record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code" "$err_msg" "$ts"
	return 1
}

_s11_do_post() {
	local step_name="$1" endpoint="$2" payload="$3"
	local resource_type="${4:-}" resource_name="${5:-}"
	vl_log_step_begin "$step_name"
	if call_api_post_with_parsing "$endpoint" "$payload" "$step_name" "$resource_type" "$resource_name"; then
		_s11_finalize_step "$step_name" true "$LAST_HTTP_CODE" ""
		return 0
	fi
	_s11_finalize_step "$step_name" false "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	return 1
}

_s11_do_put_sts_image() {
	local step_name="$1" new_tag="$2"
	vl_log_step_begin "$step_name"
	export IMAGE_TAG="$new_tag"
	local body endpoint
	body=$(envsubst < "$TEMPLATE_DIR/statefulset.json")
	endpoint="/namespaces/$NAMESPACE/statefulsets/$STATEFULSET_NAME"
	if call_api_put_with_parsing "$endpoint" "$body" "$step_name" "STATEFULSET" "$STATEFULSET_NAME"; then
		_s11_finalize_step "$step_name" true "$LAST_HTTP_CODE" ""
		return 0
	fi
	_s11_finalize_step "$step_name" false "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
	return 1
}

# GET → (선택) verify_fn(body) → finalize
_s11_do_get_verify() {
	local step_name="$1" endpoint="$2" verify_fn="${3:-}" quiet="${4:-0}"
	vl_log_step_begin "$step_name"
	if [[ "$quiet" == "1" ]]; then
		_s11_api_get_quiet "$endpoint" "$step_name"
	else
		_s11_api_get "$endpoint" "$step_name"
	fi
	if _viola_api_response_ok "$S11_GET_HTTP" "$S11_GET_BODY"; then
		if [[ -n "$verify_fn" ]] && declare -f "$verify_fn" >/dev/null 2>&1; then
			"$verify_fn" "$S11_GET_BODY" || {
				_s11_finalize_step "$step_name" false "$S11_GET_HTTP" "GET 검증 실패"
				return 1
			}
		fi
		_s11_finalize_step "$step_name" true "$S11_GET_HTTP" ""
		return 0
	fi
	_s11_finalize_step "$step_name" false "$S11_GET_HTTP" "$S11_GET_BODY"
	return 1
}

_s11_phase_end() {
	if [[ "$1" == true ]]; then
		vl_log_phase_pass
		return 0
	fi
	vl_log_phase_fail
	return 1
}

_s11_warn() {
	echo ""
	echo ""
	echo "  ⚠️ $1"
	echo ""
}

# -----------------------------------------------------------------------------
# 입력 / 출력
# -----------------------------------------------------------------------------

_s11_prompt_retry_clear() {
	local msg="$1"
	echo -e "${YELLOW}  ⚠️ ${msg}${NC}"
	[[ -t 0 ]] || return 0
	sleep 1
	if [[ -t 1 ]]; then
		printf '\033[1A\033[2K\033[1A\033[2K'
	elif [[ -w /dev/tty ]]; then
		printf '\033[1A\033[2K\033[1A\033[2K' >/dev/tty
	fi
}

# y/n 입력 → S11_YN. $2=y|n|1 이면 Enter 기본값 (1=n)
_s11_read_yn() {
	local prompt="$1" empty_default="${2:-}" ans norm
	while true; do
		printf "%s" "$prompt"
		read -r ans
		norm=$(printf "%s" "$ans" | tr '[:upper:]' '[:lower:]' | sed -e 's/^\s*//' -e 's/\s*$//')
		if [[ -z "$norm" && -n "$empty_default" ]]; then
			case "$empty_default" in
				y|Y) S11_YN=y; [[ -t 1 ]] || echo; return 0 ;;
				n|N|1) S11_YN=n; [[ -t 1 ]] || echo; return 0 ;;
			esac
		fi
		case "$norm" in
			y|yes) S11_YN=y; [[ -t 1 ]] || echo; return 0 ;;
			n|no) S11_YN=n; [[ -t 1 ]] || echo; return 0 ;;
		esac
		_s11_prompt_retry_clear "y 또는 n을 입력해 주세요."
	done
}

_s11_table_row() {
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

_s11_print_storageclass_detail_get() {
	local body="$1"
	echo "  📄 GET 결과"
	_s11_kv "name" "$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // .data.name // "-"' 2>/dev/null)"
	_s11_kv "provisioner" "$(echo "$body" | jq -r '.data.data.provisioner // .data.provisioner // "-"' 2>/dev/null)"
	_s11_kv "server" "$(echo "$body" | jq -r '.data.data.parameters.server // .data.parameters.server // "-"' 2>/dev/null)"
	_s11_kv "share" "$(echo "$body" | jq -r '.data.data.parameters.share // .data.parameters.share // "-"' 2>/dev/null)"
	_s11_kv "reclaimPolicy" "$(echo "$body" | jq -r '.data.data.reclaimPolicy // .data.reclaimPolicy // "-"' 2>/dev/null)"
	_s11_kv "volumeBindingMode" "$(echo "$body" | jq -r '.data.data.volumeBindingMode // .data.volumeBindingMode // "-"' 2>/dev/null)"
}

_s11_print_secret_data() {
	local body="$1" name skey sval dec
	echo "  📄 GET 결과"
	name=$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // .data.name // .metadata.name // "-"' 2>/dev/null)
	vl_get_kv_line "name" "${name:--}"
	echo ""
	echo "     ▪ Secret Data"
	if ! command -v jq >/dev/null 2>&1; then
		vl_get_kv_line "note" "jq 미설치 — Secret Data 상세 생략"
		echo ""
		return 0
	fi
	while IFS=$'\t' read -r skey sval; do
		[[ -z "$skey" || "$skey" == "null" ]] && continue
		if [[ "$skey" == *PASSWORD* ]]; then
			vl_get_kv_line "$skey" "(설정됨)"
			continue
		fi
		dec=$(printf '%s' "$sval" | base64 --decode 2>/dev/null || printf '%s' "$sval" | base64 -d 2>/dev/null || true)
		[[ -z "$dec" ]] && dec="(decode 실패)"
		vl_get_kv_line "$skey" "$dec"
	done < <(echo "$body" | jq -r '(.data.data.data // .data.data // {}) | to_entries[] | "\(.key)\t\(.value)"' 2>/dev/null)
	echo ""
}

_s11_print_configmap_summary() {
	local body="$1"
	echo "  📄 GET 결과"
	_s11_kv "name" "$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // "-"' 2>/dev/null)"
	_s11_kv "dataKeys" "$(echo "$body" | jq -r '(.data.data.data // .data.data // {}) | keys | join(", ")' 2>/dev/null)"
	echo ""
}

_s11_print_service_summary() {
	local body="$1"
	echo "  📄 GET 결과"
	_s11_kv "name" "$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // "-"')"
	_s11_kv "type" "$(echo "$body" | jq -r '.data.data.spec.type // .data.spec.type // "-"')"
	_s11_kv "clusterIP" "$(echo "$body" | jq -r '.data.data.spec.clusterIP // .data.spec.clusterIP // "-"')"
	_s11_kv "port" "$(echo "$body" | jq -r '[(.data.data.spec.ports // .data.spec.ports // [])[] | "\(.name)/\(.port)/\(.protocol)"] | join(", ")')"
	echo ""
}

scen11_print_statefulset_get_summary() {
	local body="${1:-}" name ns svc ready desired image sc
	[[ -z "$body" ]] && return 1
	command -v jq >/dev/null 2>&1 || return 1
	name=$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // "-"' 2>/dev/null)
	ns=$(echo "$body" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // "-"' 2>/dev/null)
	svc=$(echo "$body" | jq -r '.data.data.spec.serviceName // .data.spec.serviceName // "-"' 2>/dev/null)
	ready=$(echo "$body" | jq -r '.data.data.status.readyReplicas // .data.status.readyReplicas // 0' 2>/dev/null)
	desired=$(echo "$body" | jq -r '.data.data.spec.replicas // .data.spec.replicas // 1' 2>/dev/null)
	image=$(echo "$body" | jq -r '.data.data.spec.template.spec.containers[0].image // .data.spec.template.spec.containers[0].image // "-"' 2>/dev/null)
	sc=$(echo "$body" | jq -r '.data.data.spec.volumeClaimTemplates[0].spec.storageClassName // .data.spec.volumeClaimTemplates[0].spec.storageClassName // "-"' 2>/dev/null)
	echo "  📄 GET 결과"
	_s11_kv "name" "${name:--}"
	_s11_kv "namespace" "${ns:--}"
	_s11_kv "serviceName" "${svc:--}"
	_s11_kv "readyReplicas" "${ready:--}/${desired:--}"
	_s11_kv "image" "${image:--}"
	_s11_kv "storageClass" "${sc:--}"
	echo ""
}

scen11_print_job_get_summary() {
	local body="$1"
	echo "  📄 GET 결과"
	_s11_kv "name" "$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // "-"' 2>/dev/null)"
	_s11_kv "succeeded" "$(echo "$body" | jq -r '.data.data.status.succeeded // .data.status.succeeded // 0' 2>/dev/null)"
	_s11_kv "status" "$(scen11_job_status_label "$body")"
	echo ""
}

# -----------------------------------------------------------------------------
# 사전 확인 · StorageClass 선택 · 이미지 설정
# -----------------------------------------------------------------------------

_s11_prereq_fail() {
	echo ""
	echo "  ❌ 사전 확인 실패"
	_s11_kv "message" "$1"
	echo ""
	echo "  ⛔ 필수 사전 조건 미충족으로 시나리오를 종료합니다."
	echo ""
	return 1
}

_s11_skip_phase() {
	vl_log_phase_header "$1"
	echo "  📄 확인 결과"
	_s11_kv "message" "$2"
	((skip_count++)) || true
	vl_log_phase_skip
	return 0
}

scenario_11_confirm_prereq() {
	echo ""
	ui_divider thin --color yellow
	echo -e "${YELLOW}[사전 확인] 시나리오 11 - 고객사 CSI / Harbor${NC}"
	ui_divider thin --color yellow
	echo ""
	echo "  ℹ️ MariaDB 배포에 필요한 사전 환경을 확인합니다."
	echo ""

	_s11_read_yn "  ▪ 클러스터에 CSI Driver가 설치되어 있나요? (y/n, Enter=y) > " y
	[[ "$S11_YN" == "y" ]] || { _s11_prereq_fail "CSI Driver가 준비되지 않아 시나리오를 수행할 수 없습니다."; return 1; }

	_s11_read_yn "  ▪ CSI Driver가 사용할 스토리지 서버가 정상적으로 동작하고 있나요? (y/n, Enter=y) > " y
	[[ "$S11_YN" == "y" ]] || { _s11_prereq_fail "스토리지 서버가 준비되지 않아 시나리오를 수행할 수 없습니다."; return 1; }

	echo "  ▪ MariaDB 이미지가 Harbor에 등록되어 있나요?"
	_s11_kv "image" "${IMAGE_REGISTRY:--}/${IMAGE_REPOSITORY:--}"
	_s11_kv "tags" "${IMAGE_TAG_INITIAL:--}, ${IMAGE_TAG_UPGRADE:--}"
	echo ""
	_s11_read_yn "     확인 (y/n, Enter=y) > " y
	[[ "$S11_YN" == "y" ]] || { _s11_prereq_fail "MariaDB 이미지가 준비되지 않아 시나리오를 수행할 수 없습니다."; return 1; }

	echo ""
	echo -e "${GREEN}  ✅ 사전 확인 완료${NC}"
	return 0
}

scen11_select_storageclass() {
	unset STORAGE_CLASS_NAME S11_SC_EMPTY

	local list_resp lcode lbody rows_tsv
	local -a sc_names=() row_lines=()
	local idx=0

	echo "  🔍 StorageClass 목록 조회 중..."
	echo ""

	local saved_quiet="${VL_API_PRINT_QUIET:-}"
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

	echo "  📄 GET 결과"
	if ! _viola_api_response_ok "$lcode" "$lbody"; then
		_s11_kv "total" "0"
		echo ""
		return 1
	fi

	rows_tsv=$(echo "$lbody" | jq -r '
		(.data // [])
		| to_entries[]
		| [(.value.name // "-"), (.value.provisioner // "-"),
		   (.value.reclaimPolicy // "-"), (.value.volumeBindingMode // "-")]
		| @tsv' 2>/dev/null)

	if [[ -n "$rows_tsv" ]]; then
		local n p r v
		while IFS=$'\t' read -r n p r v; do
			[[ -z "$n" || "$n" == "-" ]] && continue
			sc_names+=("$n")
			row_lines+=("$n"$'\t'"${p:--}"$'\t'"${r:--}"$'\t'"${v:--}")
			idx=$((idx + 1))
		done <<< "$rows_tsv"
	fi

	_s11_kv "total" "$idx"
	echo ""
	_s11_table_row 5 "#" 32 "Name" 24 "Provisioner" 10 "Reclaim" 12 "Binding"
	_s11_table_row 5 "---" 32 "--------------------------------" 24 "------------------------" 10 "----------" 12 "------------"

	if (( idx == 0 )); then
		_s11_table_row 5 "-" 32 "(없음)" 24 "-" 10 "-" 12 "-"
		echo ""
		S11_SC_EMPTY=1
		return 1
	fi

	local i
	for i in "${!row_lines[@]}"; do
		IFS=$'\t' read -r n p r v <<< "${row_lines[$i]}"
		_s11_table_row 5 "$((i + 1))" 32 "$n" 24 "$p" 10 "$r" 12 "$v"
	done
	echo ""

	local _sel="" _range_label="1"
	(( idx > 1 )) && _range_label="1-${idx}"
	while true; do
		read -r -p "  사용할 StorageClass 번호 선택 (${_range_label}) > " _sel
		if [[ "$_sel" =~ ^[0-9]+$ ]] && (( _sel >= 1 && _sel <= idx )); then
			export STORAGE_CLASS_NAME="${sc_names[$((_sel - 1))]}"
			echo ""
			return 0
		fi
		_s11_prompt_retry_clear "목록 ${_range_label} 사이 번호를 입력해 주세요."
	done
}

scen11_confirm_image() {
	local _ir _ip _it _iu

	echo ""
	ui_divider thin
	echo "[설정] MariaDB 이미지"
	ui_divider thin
	echo ""
	echo "  📄 현재 설정"
	_s11_kv "registry" "${IMAGE_REGISTRY:--}"
	_s11_kv "repository" "${IMAGE_REPOSITORY:--}"
	_s11_kv "initialTag" "${IMAGE_TAG_INITIAL:--}"
	_s11_kv "upgradeTag" "${IMAGE_TAG_UPGRADE:--}"
	echo ""

	_s11_read_yn "  이미지 설정을 변경하시겠습니까? (y/n, Enter=n) > " 1
	echo ""
	if [[ "$S11_YN" == "y" ]]; then
		read -r -p "  ▪ registry (Enter=${IMAGE_REGISTRY}) > " _ir
		read -r -p "  ▪ repository (Enter=${IMAGE_REPOSITORY}) > " _ip
		read -r -p "  ▪ initial tag (Enter=${IMAGE_TAG_INITIAL}) > " _it
		read -r -p "  ▪ upgrade tag (Enter=${IMAGE_TAG_UPGRADE}) > " _iu
		export IMAGE_REGISTRY="${_ir:-$IMAGE_REGISTRY}"
		export IMAGE_REPOSITORY="${_ip:-$IMAGE_REPOSITORY}"
		export IMAGE_TAG_INITIAL="${_it:-$IMAGE_TAG_INITIAL}"
		export IMAGE_TAG_UPGRADE="${_iu:-$IMAGE_TAG_UPGRADE}"
		echo ""
	fi

	echo "  📄 적용 결과"
	_s11_kv "registry" "${IMAGE_REGISTRY:--}"
	_s11_kv "repository" "${IMAGE_REPOSITORY:--}"
	_s11_kv "initialTag" "${IMAGE_TAG_INITIAL:--}"
	_s11_kv "upgradeTag" "${IMAGE_TAG_UPGRADE:--}"
}

# -----------------------------------------------------------------------------
# StatefulSet / Job 대기 · 검증
# -----------------------------------------------------------------------------

scen11_wait_sts_ready() {
	local label="$1"
	local timeout_sec="${2:-240}"
	local interval=15 elapsed=0 ready=false
	local gresp gbody ready_cnt desired

	S11_STS_GET_HTTP=""
	S11_STS_GET_BODY=""
	vl_log_wait "StatefulSet Ready 대기 중... (최대 ${timeout_sec}초)"
	while (( elapsed < timeout_sec )); do
		gresp=$(api_get_with_status "/namespaces/$NAMESPACE/statefulsets/$STATEFULSET_NAME" "$label - 상태 조회")
		parse_api_response "$gresp"
		gbody="$API_PARSE_RESPONSE_BODY"
		S11_STS_GET_HTTP="$API_PARSE_HTTP_CODE"
		S11_STS_GET_BODY="$gbody"
		ready_cnt=$(echo "$gbody" | jq -r '.data.data.status.readyReplicas // .data.status.readyReplicas // 0' 2>/dev/null)
		desired=$(echo "$gbody" | jq -r '.data.data.spec.replicas // .data.spec.replicas // 1' 2>/dev/null)
		[[ -z "$ready_cnt" || "$ready_cnt" == "null" ]] && ready_cnt=0
		[[ -z "$desired" || "$desired" == "null" ]] && desired=1
		printf '     %-*s : %s/%s | elapsed : %s초\n' "${VIOLA_API_KV_LABEL_WIDTH:-20}" "readyReplicas" "$ready_cnt" "$desired" "$elapsed"
		if [[ "$ready_cnt" =~ ^[0-9]+$ ]] && (( ready_cnt >= desired )); then
			ready=true
			break
		fi
		sleep "$interval"
		elapsed=$((elapsed + interval))
	done
	[[ "$ready" == true ]]
}

scen11_image_matches_expected_tag() {
	local cur_image="$1" expected_tag="$2"
	[[ "$cur_image" == *"mariadb:${expected_tag}" || "$cur_image" == *"${IMAGE_REPOSITORY}:${expected_tag}" ]]
}

scen11_verify_sts_ready_and_image() {
	local step_name="$1" expected_tag="$2" timeout_sec="${3:-300}"
	local cur_tag

	vl_log_step_begin "$step_name"
	if ! scen11_wait_sts_ready "$step_name" "$timeout_sec"; then
		_s11_finalize_step "$step_name" false "${S11_STS_GET_HTTP:-}" "StatefulSet Pod Ready 타임아웃"
		return 1
	fi

	echo ""
	scen11_print_statefulset_get_summary "${S11_STS_GET_BODY:-}" || true

	cur_tag=$(echo "${S11_STS_GET_BODY:-}" | jq -r \
		'.data.data.spec.template.spec.containers[0].image // .data.spec.template.spec.containers[0].image // "-"' 2>/dev/null)
	if scen11_image_matches_expected_tag "$cur_tag" "$expected_tag"; then
		_s11_finalize_step "$step_name" true "${S11_STS_GET_HTTP:-200}" ""
		return 0
	fi
	_s11_finalize_step "$step_name" false "${S11_STS_GET_HTTP:-}" \
		"예상 이미지(mariadb:${expected_tag} 또는 ${IMAGE_REPOSITORY}:${expected_tag})와 실제 불일치: $cur_tag"
	return 1
}

scen11_job_status_label() {
	echo "$1" | jq -r '
		(.data.data.status // .data.status // {}) as $s
		| if ([ $s.conditions[]? | select((.type|ascii_downcase)=="failed") | .status | ascii_downcase ] | index("true")) then "Failed"
		  elif ([ $s.conditions[]? | select((.type|ascii_downcase)=="complete") | .status | ascii_downcase ] | index("true"))
		       or (($s.succeeded // 0) | tonumber) >= 1 then "Complete"
		  else "Running"
		  end
	' 2>/dev/null || printf '%s' "Unknown"
}

scen11_wait_job_succeeded() {
	local label="$1" job_name="$2"
	local timeout_sec="${3:-300}" interval="${4:-10}"
	local elapsed=0 done=false gresp gbody gcode status

	S11_JOB_GET_HTTP=""
	S11_JOB_GET_BODY=""
	vl_log_wait "Job 완료 대기 중... (최대 ${timeout_sec}초)"
	while (( elapsed < timeout_sec )); do
		gresp=$(api_get_with_status "/namespaces/$NAMESPACE/jobs/$job_name" "$label")
		parse_api_response "$gresp"
		gcode="$API_PARSE_HTTP_CODE"
		gbody="$API_PARSE_RESPONSE_BODY"
		S11_JOB_GET_HTTP="$gcode"
		S11_JOB_GET_BODY="$gbody"
		if _viola_api_response_ok "$gcode" "$gbody"; then
			status=$(scen11_job_status_label "$gbody")
			printf '     %-*s : %-8s | elapsed : %s초\n' "${VIOLA_API_KV_LABEL_WIDTH:-20}" "status" "$status" "$elapsed"
			[[ "$status" == "Failed" ]] && return 1
			if [[ "$status" == "Complete" ]]; then
				done=true
				break
			fi
		else
			printf '     %-*s : %-8s | elapsed : %s초\n' "${VIOLA_API_KV_LABEL_WIDTH:-20}" "status" "Unknown" "$elapsed"
		fi
		sleep "$interval"
		elapsed=$((elapsed + interval))
	done
	[[ "$done" == true ]]
}

# PUT → Ready·이미지 확인 → (선택) SQL Job
scen11_image_change_stage() {
	local phase_header="$1" put_step="$2" target_tag="$3" verify_step="$4"
	local include_sql_job="${5:-0}"
	local sql_post_step="${6:-}" sql_wait_step="${7:-}"
	local put_fail_skip_msg="${8:-}" verify_fail_skip_msg="${9:-}" job_post_fail_skip_msg="${10:-}"
	local stage_ok=true job_body

	vl_log_phase_header "$phase_header"

	((step_count++))
	if ! _s11_do_put_sts_image "$put_step" "$target_tag"; then
		[[ -n "$put_fail_skip_msg" ]] && { _s11_warn "$put_fail_skip_msg"; return 1; }
		stage_ok=false
	fi
	echo ""

	if [[ "$stage_ok" == true ]]; then
		((step_count++))
		if ! scen11_verify_sts_ready_and_image "$verify_step" "$target_tag" 360; then
			[[ -n "$verify_fail_skip_msg" ]] && { _s11_warn "$verify_fail_skip_msg"; return 1; }
			stage_ok=false
		fi
		[[ "$include_sql_job" == 1 ]] && echo ""
	fi

	if [[ "$include_sql_job" == 1 && "$stage_ok" == true ]]; then
		((step_count++))
		job_body=$(envsubst < "$TEMPLATE_DIR/job_sql_post_upgrade.json")
		if ! _s11_do_post "$sql_post_step" "/namespaces/$NAMESPACE/jobs" "$job_body" "SQL_CHECK_JOB" "$SQL_CHECK_JOB_NAME"; then
			[[ -n "$job_post_fail_skip_msg" ]] && { _s11_warn "$job_post_fail_skip_msg"; return 1; }
			stage_ok=false
		fi
		echo ""
	fi

	if [[ "$include_sql_job" == 1 && "$stage_ok" == true ]]; then
		((step_count++))
		vl_log_step_begin "$sql_wait_step"
		if scen11_wait_job_succeeded "$sql_wait_step" "$SQL_CHECK_JOB_NAME" 300 10; then
			echo ""
			scen11_print_job_get_summary "${S11_JOB_GET_BODY:-}"
			_s11_finalize_step "$sql_wait_step" true "${S11_JOB_GET_HTTP:-200}" ""
		else
			_s11_finalize_step "$sql_wait_step" false "${S11_JOB_GET_HTTP:-}" "SQL 검증 Job 미완료 또는 Failed"
			stage_ok=false
		fi
	fi

	echo ""
	_s11_phase_end "$stage_ok"
}

# -----------------------------------------------------------------------------
# Stage 1~7
# -----------------------------------------------------------------------------

# 1.(INT-VLA-113) StorageClass 목록 선택 + 상세 확인
scen11_1() {
	vl_log_phase_header "1.(INT-VLA-113) 고객사 CSI StorageClass 설치 확인"
	local stage_ok=true step_name err_msg

	((step_count++))
	step_name="1-1. [AT-VLA-S11-002] StorageClass 목록 확인 (GET)"
	vl_log_step_begin "$step_name"
	if scen11_select_storageclass; then
		_s11_finalize_step "$step_name" true "200" ""
	else
		stage_ok=false
		err_msg="StorageClass 목록 확인 실패"
		[[ "${S11_SC_EMPTY:-}" == "1" ]] && err_msg="조회된 StorageClass가 없습니다."
		_s11_finalize_step "$step_name" false "${API_PARSE_HTTP_CODE:-}" "$err_msg"
	fi

	if [[ "$stage_ok" == true ]]; then
		echo ""
		((step_count++))
		step_name="1-2. [AT-VLA-S11-003] StorageClass 상세 확인 (GET)"
		echo "  🔍 StorageClass 상세 조회 중..."
		echo ""
		if ! _s11_do_get_verify "$step_name" "/storage-class/$STORAGE_CLASS_NAME" \
			"_s11_print_storageclass_detail_get" 1; then
			stage_ok=false
		else
			echo ""
		fi
	fi

	echo ""
	if [[ "$stage_ok" == true ]]; then
		[[ -n "${STORAGE_CLASS_NAME:-}" ]] && save_resource_id "STORAGE_CLASS" "$STORAGE_CLASS_NAME"
		vl_log_phase_pass "1" "고객사 CSI StorageClass 설치 확인"
		return 0
	fi
	vl_log_phase_fail "1" "고객사 CSI StorageClass 설치 확인 실패"
	return 1
}

# 2.(INT-VLA-114) MariaDB 인증 Secret
scen11_2() {
	vl_log_phase_header "2.(INT-VLA-114) MariaDB 인증 Secret 생성"
	local stage_ok=true step_name body

	((step_count++))
	step_name="2-1. [AT-VLA-S11-004] MariaDB 인증 Secret 생성 (POST)"
	body=$(envsubst < "$TEMPLATE_DIR/secret.json")
	_s11_do_post "$step_name" "/namespaces/$NAMESPACE/secrets" "$body" "SECRET" "$SECRET_NAME" || stage_ok=false
	echo ""

	if [[ "$stage_ok" == true ]]; then
		((step_count++))
		step_name="2-2. [AT-VLA-S11-005] MariaDB 인증 Secret 확인 (GET)"
		_s11_do_get_verify "$step_name" "/namespaces/$NAMESPACE/secrets/$SECRET_NAME" \
			"_s11_print_secret_data" || stage_ok=false
	fi

	echo ""
	_s11_phase_end "$stage_ok"
}

# 3.(INT-VLA-115) StorageClass 재확인
scen11_3() {
	vl_log_phase_header "3.(INT-VLA-115) 고객사 CSI StorageClass 확인"
	local stage_ok=true step_name

	echo ""
	echo "  ℹ️ 1단계에서 선택한 StorageClass를 다시 확인합니다."
	_s11_kv "storageClass" "${STORAGE_CLASS_NAME:--}"

	((step_count++))
	step_name="3-1. [AT-VLA-S11-006] 고객사 CSI StorageClass 확인 (GET)"
	echo "  🔍 StorageClass 상세 조회 중..."
	echo ""
	if ! _s11_do_get_verify "$step_name" "/storage-class/$STORAGE_CLASS_NAME" \
		"_s11_print_storageclass_detail_get" 1; then
		stage_ok=false
	else
		echo ""
	fi

	echo ""
	_s11_phase_end "$stage_ok"
}

# 4.(INT-VLA-116) MariaDB Service
scen11_4() {
	vl_log_phase_header "4.(INT-VLA-116) MariaDB Service 생성"
	local stage_ok=true body

	((step_count++))
	body=$(envsubst < "$TEMPLATE_DIR/service_headless.json")
	if ! _s11_do_post "4-1. [AT-VLA-S11-007] MariaDB Headless Service 생성 (POST)" \
		"/namespaces/$NAMESPACE/services" "$body" "SERVICE_1" "$SERVICE_HEADLESS_NAME"; then
		_s11_warn "Headless Service 생성 실패로 이후 단계를 건너뜁니다."
		vl_log_phase_fail
		return 1
	fi
	echo ""

	((step_count++))
	_s11_do_get_verify "4-2. [AT-VLA-S11-008] MariaDB Headless Service 확인 (GET)" \
		"/namespaces/$NAMESPACE/services/$SERVICE_HEADLESS_NAME" "_s11_print_service_summary" || stage_ok=false
	echo ""

	if [[ "$stage_ok" == true ]]; then
		((step_count++))
		body=$(envsubst < "$TEMPLATE_DIR/service.json")
		_s11_do_post "4-3. [AT-VLA-S11-009] MariaDB ClusterIP Service 생성 (POST)" \
			"/namespaces/$NAMESPACE/services" "$body" "SERVICE_2" "$SERVICE_NAME" || stage_ok=false
		echo ""
	fi

	if [[ "$stage_ok" == true ]]; then
		((step_count++))
		_s11_do_get_verify "4-4. [AT-VLA-S11-010] MariaDB ClusterIP Service 확인 (GET)" \
			"/namespaces/$NAMESPACE/services/$SERVICE_NAME" "_s11_print_service_summary" || stage_ok=false
		echo ""
	fi

	_s11_phase_end "$stage_ok"
}

# 5.(INT-VLA-117) ConfigMap + StatefulSet
scen11_5() {
	vl_log_phase_header "5.(INT-VLA-117) MariaDB StatefulSet 배포"
	local stage_ok=true step_name body

	((step_count++))
	step_name="5-1. [AT-VLA-S11-011] 데이터 지속성 검증용 ConfigMap 생성 (POST)"
	body=$(envsubst < "$TEMPLATE_DIR/configmap.json")
	_s11_do_post "$step_name" "/namespaces/$NAMESPACE/configmaps" "$body" "CONFIGMAP" "$CONFIGMAP_NAME" || stage_ok=false
	echo ""

	if [[ "$stage_ok" == true ]]; then
		((step_count++))
		step_name="5-2. [AT-VLA-S11-012] 데이터 지속성 검증용 ConfigMap 확인 (GET)"
		_s11_do_get_verify "$step_name" "/namespaces/$NAMESPACE/configmaps/$CONFIGMAP_NAME" \
			"_s11_print_configmap_summary" || stage_ok=false
		echo ""
	fi

	if [[ "$stage_ok" == true ]]; then
		((step_count++))
		step_name="5-3. [AT-VLA-S11-013] MariaDB StatefulSet 생성 (POST)"
		export IMAGE_TAG="$IMAGE_TAG_INITIAL"
		body=$(envsubst < "$TEMPLATE_DIR/statefulset.json")
		_s11_do_post "$step_name" "/namespaces/$NAMESPACE/statefulsets" "$body" "STATEFULSET" "$STATEFULSET_NAME" || stage_ok=false
		echo ""
	fi

	if [[ "$stage_ok" == true ]]; then
		((step_count++))
		step_name="5-4. [AT-VLA-S11-014] MariaDB StatefulSet Ready 및 이미지 확인 (GET)"
		scen11_verify_sts_ready_and_image "$step_name" "$IMAGE_TAG_INITIAL" 300 || stage_ok=false
	fi

	echo ""
	_s11_phase_end "$stage_ok"
}

# 6.(INT-VLA-119) 이미지 업그레이드 (+ SQL Job)
scen11_7() {
	scen11_image_change_stage \
		"6.(INT-VLA-119) MariaDB 이미지 업그레이드" \
		"6-1. [AT-VLA-S11-016] MariaDB StatefulSet 이미지 업그레이드 (PUT)" \
		"$IMAGE_TAG_UPGRADE" \
		"6-2. [AT-VLA-S11-017] 업그레이드 후 StatefulSet Ready 및 이미지 확인 (GET)" \
		1 \
		"6-3. [AT-VLA-S11-018] 업그레이드 후 데이터 생성 Job 생성 (POST)" \
		"6-4. [AT-VLA-S11-019] 업그레이드 후 데이터 생성 Job 완료 확인 (GET)" \
		"이미지 업그레이드 실패로 이후 단계를 건너뜁니다." \
		"업그레이드 상태 확인 실패로 이후 단계를 건너뜁니다." \
		"데이터 생성 Job 생성 실패로 이후 확인 단계를 건너뜁니다."
}

# 7.(INT-VLA-120) 이미지 롤백
scen11_8() {
	scen11_image_change_stage \
		"7.(INT-VLA-120) MariaDB 이미지 롤백" \
		"7-1. [AT-VLA-S11-021] MariaDB StatefulSet 이미지 롤백 (PUT)" \
		"$IMAGE_TAG_INITIAL" \
		"7-2. [AT-VLA-S11-022] 롤백 후 StatefulSet Ready 및 이미지 확인 (GET)" \
		0 "" "" \
		"이미지 롤백 실패로 7-2 단계를 건너뜁니다."
}

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------

scenario_11_csi_mariadb_create() {
	local scenario_name="11. CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백"
	start_scenario_common "$scenario_name" "scenario_11_create" "create"
	start_create_scenario_resources "$scenario_name" "bqa-s11"

	viola_tc_report_begin scenario_11 || return $?

	unset STORAGE_CLASS_NAME
	export SECRET_NAME="$resource_prefix-mariadb-auth"
	export CONFIGMAP_NAME="$resource_prefix-mariadb-persist-cm"
	export SERVICE_HEADLESS_NAME="$resource_prefix-mariadb-headless"
	export SERVICE_NAME="$resource_prefix-mariadb-primary"
	export STATEFULSET_NAME="$resource_prefix-mariadb"
	export SQL_CHECK_JOB_NAME="$resource_prefix-mariadb-sql-post-upgrade"

	export IMAGE_REGISTRY="${IMAGE_A%%/*}"
	export IMAGE_REPOSITORY="library/mariadb"
	export IMAGE_TAG_INITIAL="11.8.2-debian-12-r5"
	export IMAGE_TAG_UPGRADE="11.8.3-debian-12-r0"

	export DB_ROOT_PASSWORD="bqa"
	export DB_DATABASE="bqa_test_db"
	export DB_USER="bqa"
	export DB_PASSWORD="bqa"
	export MYSQL_PORT="3306"
	export PVC_STORAGE_SIZE="5Gi"

	save_resource_id "SECRET" "$SECRET_NAME"
	save_resource_id "CONFIGMAP" "$CONFIGMAP_NAME"
	save_resource_id "SERVICE_1" "$SERVICE_HEADLESS_NAME"
	save_resource_id "SERVICE_2" "$SERVICE_NAME"
	save_resource_id "STATEFULSET" "$STATEFULSET_NAME"
	save_resource_id "SQL_CHECK_JOB" "$SQL_CHECK_JOB_NAME"

	if ! scenario_11_confirm_prereq; then
		end_scenario_timer "$scenario_name" >/dev/null
		viola_tc_report_finish
		finish_scenario_with_logging "$scenario_name" 0 0
		return 1
	fi

	scen11_confirm_image

	local major_total=0 major_ok=0 s5_ok=false

	major_total=$((major_total + 1))
	scen11_1 && major_ok=$((major_ok + 1))
	vl_log_phase_sep

	if [[ -z "${STORAGE_CLASS_NAME:-}" ]]; then
		echo ""
		echo "  ⛔ StorageClass를 선택할 수 없어 시나리오를 종료합니다."
		echo ""
		end_scenario_timer "$scenario_name" >/dev/null
		viola_tc_report_finish
		finish_scenario_with_logging "$scenario_name" 0 0
		return 1
	fi

	major_total=$((major_total + 1))
	scen11_2 && major_ok=$((major_ok + 1))
	vl_log_phase_sep

	major_total=$((major_total + 1))
	scen11_3 && major_ok=$((major_ok + 1))
	vl_log_phase_sep

	major_total=$((major_total + 1))
	scen11_4 && major_ok=$((major_ok + 1))
	vl_log_phase_sep

	major_total=$((major_total + 1))
	if scen11_5; then
		major_ok=$((major_ok + 1))
		s5_ok=true
	fi
	vl_log_phase_sep

	major_total=$((major_total + 1))
	if [[ "$s5_ok" == true ]]; then
		scen11_7 && major_ok=$((major_ok + 1))
	else
		_s11_skip_phase "6.(INT-VLA-119) MariaDB 이미지 업그레이드" \
			"MariaDB StatefulSet 배포 실패로 이미지 업그레이드를 수행할 수 없습니다."
	fi
	vl_log_phase_sep

	major_total=$((major_total + 1))
	if [[ "$s5_ok" == true ]]; then
		scen11_8 && major_ok=$((major_ok + 1))
	else
		_s11_skip_phase "7.(INT-VLA-120) MariaDB 이미지 롤백" \
			"MariaDB StatefulSet 배포 실패로 이미지 롤백을 수행할 수 없습니다."
	fi
	vl_log_phase_sep

	local skip_stages=${skip_count:-0}
	local failure_stages=$((major_total - major_ok - skip_stages))
	local scenario_duration
	scenario_duration=$(end_scenario_timer "$scenario_name")

	print_scenario_result "$scenario_name" "$scenario_duration" "$major_total" "$major_ok" "$failure_stages" "$skip_stages"

	local _success=0
	[[ $failure_stages -eq 0 ]] && _success=1

	viola_tc_report_finish
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}
