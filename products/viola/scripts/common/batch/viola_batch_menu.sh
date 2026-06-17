#!/bin/bash
# =============================================================================
# Viola 일괄 실행 — 범위 선택 UI · S9/S10/S11 사전 확인 (preflight)
# =============================================================================

# shellcheck disable=SC2034
VL_BATCH_SCOPE_BASE=(1 2 3 4 5 6)
VL_BATCH_SCOPE_EXCLUDED=(7 8 12)
VL_BATCH_BOX_INNER_WIDTH=62
VL_BATCH_BOX_INDENT='      '

viola_batch_display_width() {
	local _w
	_w="$(
		VIOLA_BATCH_WC_STR="$1" python3 - <<'PY' 2>/dev/null || echo "${#1}"
import os
import unicodedata

s = os.environ.get("VIOLA_BATCH_WC_STR", "")
w = 0
for ch in s:
    if unicodedata.combining(ch):
        continue
    w += 2 if unicodedata.east_asian_width(ch) in ("F", "W") else 1
print(w)
PY
	)"
	printf '%s' "${_w:-0}"
}

viola_batch_box_repeat_char() {
	local _count="$1" _ch="${2:-─}" _i _out=""
	for ((_i = 0; _i < _count; _i++)); do
		_out+="${_ch}"
	done
	printf '%s' "$_out"
}

viola_batch_box_top() {
	local _title="$1"
	local _head _hw _dash _n
	_head="─ ${_title} ─"
	_hw="$(viola_batch_display_width "$_head")"
	_dash=$((VL_BATCH_BOX_INNER_WIDTH - _hw))
	((_dash < 0)) && _dash=0
	printf '%s┌%s' "$VL_BATCH_BOX_INDENT" "$_head"
	viola_batch_box_repeat_char "$_dash"
	printf '┐\n'
}

viola_batch_box_bottom() {
	printf '%s└' "$VL_BATCH_BOX_INDENT"
	viola_batch_box_repeat_char "$VL_BATCH_BOX_INNER_WIDTH"
	printf '┘\n'
}

viola_batch_box_content() {
	local _content="$1"
	local _cw _pad
	_cw="$(viola_batch_display_width "$_content")"
	_pad=$((VL_BATCH_BOX_INNER_WIDTH - _cw - 1))
	((_pad < 0)) && _pad=0
	printf '%s│ %s' "$VL_BATCH_BOX_INDENT" "$_content"
	viola_batch_box_repeat_char "$_pad" ' '
	printf '│\n'
}

viola_batch_scenario_display_ref() {
	case "$1" in
		abn) echo "abn" ;;
		*) echo "S${1}" ;;
	esac
}

viola_batch_scenario_label() {
	case "$1" in
		1) echo "S01: 기본 리소스 생성·배포 및 스케줄 백업/복원" ;;
		2) echo "S02: 배치 작업 및 스케줄" ;;
		3) echo "S03: 네트워크 검증" ;;
		4) echo "S04: HPA 오토스케일링" ;;
		5) echo "S05: VPA 오토스케일링" ;;
		6) echo "S06: 서비스 메시 구성" ;;
		9) echo "S09: Helm 기반 MariaDB 배포/업그레이드/롤백" ;;
		11) echo "S11: 고객사 CSI 기반 MariaDB 배포/업그레이드/롤백" ;;
		7) echo "S07: 대시보드 확인" ;;
		8) echo "S08: 추가 클러스터 생성 및 검증" ;;
		10) echo "S10: GPU Pod 부하 테스트" ;;
		12) echo "S12: Grafana 연동 확인" ;;
		abn) echo "abn: 비정상 dataset TC" ;;
		*) echo "S${1}: (알 수 없음)" ;;
	esac
}

viola_batch_normalize_yn() {
	printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | sed -e 's/^\s*//' -e 's/\s*$//'
}

viola_batch_is_yes() {
	local _n
	_n="$(viola_batch_normalize_yn "$1")"
	[[ "$_n" == "y" || "$_n" == "yes" ]]
}

viola_batch_scope_order_label() {
	local _parts=() _n
	for _n in "${VL_BATCH_CREATE_ORDER[@]}"; do
		if [[ "$_n" == "abn" ]]; then
			_parts+=("abn")
		else
			_parts+=("S${_n}")
		fi
	done
	local IFS=' → '
	printf '%s' "${_parts[*]}"
}

viola_batch_print_scope_list_block() {
	local _n
	for _n in "${VL_BATCH_SCOPE_BASE[@]}"; do
		viola_batch_box_content "$(viola_batch_scenario_label "$_n")"
	done
}

viola_batch_print_excluded_list_block() {
	local _n
	for _n in "${VL_BATCH_SCOPE_EXCLUDED[@]}"; do
		viola_batch_box_content "$(viola_batch_scenario_label "$_n")"
	done
}

viola_batch_show_scope_screen() {
	if declare -f scen_header >/dev/null 2>&1; then
		scen_header "시나리오 별 전체 일괄 실행"
	else
		clear
		if declare -f print_header >/dev/null 2>&1; then
			print_header
		fi
		echo -e "📍 제품: VIOLA ｜ 환경: $(ui_auth_context_label 2>/dev/null || echo "?") ｜ 시나리오 실행"
		echo ""
		echo "📌 테스트 환경 정보"
		echo "  • DOMAIN      : ${DOMAIN:-}"
		echo "  • NAMESPACE   : ${NAMESPACE:-}"
		echo ""
		echo -e "🎯 선택한 시나리오:"
		echo -e "  ${PURPLE:-}시나리오 별 전체 일괄 실행${NC:-}"
		echo ""
	fi
}

viola_batch_print_excluded_notice() {
	echo ""
	echo -e " ${YELLOW:-}⚠️  일괄 대상 제외${NC:-} ${LIGHT_GRAY:-}(개별 수행 · UI 확인 필요 시나리오)${NC:-}"
	viola_batch_box_top "제외 시나리오"
	viola_batch_print_excluded_list_block
	viola_batch_box_bottom
}

viola_batch_print_action_option_desc() {
	while [[ $# -gt 0 ]]; do
		echo "      $1"
		shift
	done
}

viola_batch_print_scope_action_menu() {
	local _n
	ui_divider thin 2>/dev/null || echo "──────────────────────────────────────────────────────────────────────"
	echo "👉 실행할 작업을 선택해주세요."
	ui_divider thin 2>/dev/null || echo "──────────────────────────────────────────────────────────────────────"
	echo -e " ${CYAN:-}[1]${NC} 기본 Scenario set (고객사 공통 API 검증용)"
	viola_batch_print_action_option_desc 
	 for _n in "${VL_BATCH_SCOPE_BASE[@]}"; do
	 	viola_batch_print_action_option_desc "· $(viola_batch_scenario_label "$_n")"
	 done
	echo ""
	echo -e " ${CYAN:-}[2]${NC} 기본 Scenario set + Helm + StorageClass"
	viola_batch_print_action_option_desc \
		"· S01~S06 + $(viola_batch_scenario_label 9)" 
	echo ""
	echo -e " ${CYAN:-}[3]${NC} 기본 scenario set + GPU"
	viola_batch_print_action_option_desc \
		"· S01~S06 + $(viola_batch_scenario_label 10)"
	echo ""
	echo -e " ${CYAN:-}[4]${NC} 기본 Scenario set + StorageClass"
	viola_batch_print_action_option_desc \
		"· S01~S06 + $(viola_batch_scenario_label 11)"
	echo ""
	echo -e " ${CYAN:-}[5]${NC} 전체 Scenario set"
	viola_batch_print_action_option_desc \
		"· S01~S06 + S09 + S10 + S11 + $(viola_batch_scenario_label abn)"
	echo ""
	echo -e " ${CYAN:-}[0]${NC} 뒤로가기"
	viola_batch_print_excluded_notice
	echo ""
}

# 반환: 0=선택 완료, 2=메인 메뉴(취소)
viola_batch_select_scope() {
	local choice=""
	while true; do
		viola_batch_show_scope_screen
		viola_batch_print_scope_action_menu
		read -rp "Select> " choice
		echo ""
		choice="${choice//[[:space:]]/}"
		[[ "$choice" == "０" ]] && choice="0"
		[[ "$choice" == "１" ]] && choice="1"
		[[ "$choice" == "２" ]] && choice="2"
		[[ "$choice" == "３" ]] && choice="3"
		[[ "$choice" == "４" ]] && choice="4"
		[[ "$choice" == "５" ]] && choice="5"

		if [[ ! "$choice" =~ ^[012345]$ ]]; then
			echo -e "${YELLOW:-}⚠️ 잘못된 입력입니다. 0, 1, 2, 3, 4, 5 중에서 입력해 주세요.${NC:-}"
			sleep 1
			continue
		fi

		case "$choice" in
			0)
				return 2
				;;
			1)
				VL_BATCH_CREATE_ORDER=(1 2 3 4 5 6)
				export VIOLA_BATCH_SCOPE_KEY="base"
				export VIOLA_BATCH_SCOPE_LABEL="S01~S06"
				return 0
				;;
			2)
				VL_BATCH_CREATE_ORDER=(1 2 3 4 5 6 9)
				export VIOLA_BATCH_SCOPE_KEY="base+s9"
				export VIOLA_BATCH_SCOPE_LABEL="S01~S06 + S09"
				return 0
				;;
			3)
				VL_BATCH_CREATE_ORDER=(1 2 3 4 5 6 10)
				export VIOLA_BATCH_SCOPE_KEY="base+s10"
				export VIOLA_BATCH_SCOPE_LABEL="S01~S06 + S10"
				return 0
				;;
			4)
				VL_BATCH_CREATE_ORDER=(1 2 3 4 5 6 11)
				export VIOLA_BATCH_SCOPE_KEY="base+s11"
				export VIOLA_BATCH_SCOPE_LABEL="S01~S06 + S11"
				return 0
				;;
			5)
				VL_BATCH_CREATE_ORDER=(1 2 3 4 5 6 9 10 11 abn)
				export VIOLA_BATCH_SCOPE_KEY="full"
				export VIOLA_BATCH_SCOPE_LABEL="S01~S06 + S09 + S10 + S11 + abn"
				return 0
				;;
		esac
	done
}

viola_batch_ensure_api_helpers() {
	if declare -f api_get_with_status >/dev/null 2>&1 \
		&& declare -f parse_api_response >/dev/null 2>&1; then
		return 0
	fi
	local _root="${VL_BATCH_PROJECT_ROOT}"
	# shellcheck disable=SC1091
	[[ -f "${_root}/scripts/common/vl_http.sh" ]] && source "${_root}/scripts/common/vl_http.sh"
	# shellcheck disable=SC1091
	[[ -f "${_root}/scripts/common/vl_get_resource_details.sh" ]] && source "${_root}/scripts/common/vl_get_resource_details.sh"
	declare -f api_get_with_status >/dev/null 2>&1
}

# S9 StorageClass 사전 선택 → VIOLA_BATCH_S9_SC_MODE(1|2), VIOLA_BATCH_S9_SC_NAME
viola_batch_preflight_s9_storageclass() {
	viola_batch_ensure_api_helpers || return 1

	local _choice="" idx=0
	local -a sc_names=()
	unset VIOLA_BATCH_S9_SC_MODE VIOLA_BATCH_S9_SC_NAME

	echo "  (선택) MariaDB StorageClass"
	echo -e "  🔍 클러스터 StorageClass 목록을 조회합니다..."
	local list_resp lcode lbody lok names_tsv
	list_resp=$(api_get_with_status "/multi-cluster/storage-class" "StorageClass 목록 조회 (배치 사전 확인)")
	parse_api_response "$list_resp"
	lcode="$API_PARSE_HTTP_CODE"
	lbody="$API_PARSE_RESPONSE_BODY"
	lok=$(echo "$lbody" | jq -r '.success // empty' 2>/dev/null)

	if [[ "$lcode" =~ ^(200|201|202)$ && "$lok" == "true" ]]; then
		names_tsv=$(echo "$lbody" | jq -r '
			(.data // [])
			| to_entries[]
			| [(.key|tostring), (.value.name // "-")]
			| @tsv' 2>/dev/null)
		if [[ -n "$names_tsv" ]]; then
			echo ""
			echo "  📋 StorageClass 목록:"
			while IFS=$'\t' read -r _i n; do
				sc_names+=("$n")
				printf "     %-3s  %s\n" "$((idx + 1))" "$n"
				idx=$((idx + 1))
			done <<< "$names_tsv"
		fi
	else
		echo "  ⚠️  StorageClass 목록 조회 실패 (HTTP ${lcode:-?})"
	fi

	echo ""
	if (( idx > 0 )); then
		echo "  ➜ 1: 기존 StorageClass 사용"
	fi
	echo "  ➜ 2: StorageClass 없이 PV/PVC 생성하여 사용"
	echo ""
	if (( idx > 0 )); then
		read -r -p "  ➜ 선택 (1-2): " _choice </dev/tty || true
	else
		echo "  ℹ️  사용 가능한 StorageClass가 없습니다. PV/PVC 경로(2)만 선택할 수 있습니다."
		_choice=2
	fi
	echo ""

	if [[ "$_choice" == "2" ]]; then
		export VIOLA_BATCH_S9_SC_MODE=2
		return 0
	fi
	if [[ "$_choice" != "1" ]]; then
		echo -e "${RED:-}❌ StorageClass 선택이 올바르지 않습니다.${NC:-}"
		return 1
	fi
	if (( idx == 0 )); then
		return 1
	fi

	local _sel _sc_name=""
	if (( idx == 1 )); then
		_sc_name="${sc_names[0]}"
	else
		read -r -p "  ➜ StorageClass 번호 선택 (1-${idx}): " _sel </dev/tty || true
		if [[ "$_sel" =~ ^[0-9]+$ ]] && (( _sel >= 1 && _sel <= idx )); then
			_sc_name="${sc_names[$((_sel - 1))]}"
		else
			echo -e "${RED:-}❌ 잘못된 StorageClass 번호입니다.${NC:-}"
			return 1
		fi
	fi

	export VIOLA_BATCH_S9_SC_MODE=1
	export VIOLA_BATCH_S9_SC_NAME="$_sc_name"
	echo "  ✓ S09 StorageClass: ${_sc_name}"
	echo ""
	return 0
}

viola_batch_preflight_s9() {
	echo ""
	ui_divider thin --color yellow 2>/dev/null || true
	echo -e "${YELLOW:-}[사전 확인] 시나리오 9 — Helm · Harbor${NC:-}"
	echo -e "${YELLOW:-} 본 시나리오는 Helm 차트(mariadb)가 Harbor에 등록되어 있어야 합니다.${NC:-}"
	echo -e "${YELLOW:-} (고객사에 Helm 미도입 시 [1] 기본 일괄만 사용하세요.)${NC:-}"
	ui_divider thin --color yellow 2>/dev/null || true
	echo ""

	local _helm_q _push_q
	echo "  ① Helm 차트(mariadb)가 Harbor에 등록·사용 가능합니까?"
	read -r -p "      → y/n: " _helm_q </dev/tty || true
	echo ""
	echo "  ② Biz-Cluster에서 mariadb docker / helm chart 를 Harbor에 Push 했습니까?"
	read -r -p "      → y/n: " _push_q </dev/tty || true
	echo ""

	if ! viola_batch_is_yes "$_helm_q"; then
		echo -e "${RED:-}❌ 사전 확인: Helm(Harbor) 사용 가능 여부가 y(또는 yes)여야 합니다.${NC:-}"
		return 1
	fi
	if ! viola_batch_is_yes "$_push_q"; then
		echo -e "${RED:-}❌ 사전 확인: Harbor Push 완료(y) 후 다시 실행하세요.${NC:-}"
		return 1
	fi

	export VIOLA_BATCH_S9_HELM_OK=1
	export VIOLA_BATCH_S9_HARBOR_PUSH_OK=1
	export VIOLA_BATCH_S9_PREFLIGHT_DONE=1
	echo -e "  ${GREEN:-}✓ S09 Helm · Harbor 사전 확인 완료${NC:-}"
	echo ""

	if ! viola_batch_preflight_s9_storageclass; then
		return 1
	fi
	return 0
}

# S11 StorageClass 사전 선택 → VIOLA_BATCH_S11_SC_NAME
viola_batch_preflight_s11_storageclass() {
	viola_batch_ensure_api_helpers || return 1

	unset VIOLA_BATCH_S11_SC_NAME
	echo "  (선택) MariaDB StorageClass"
	echo -e "  🔍 클러스터 StorageClass 목록을 조회합니다..."
	local list_resp lcode lbody lok names_tsv idx=0
	local -a sc_names=()
	list_resp=$(api_get_with_status "/multi-cluster/storage-class" "StorageClass 목록 조회 (배치 사전 확인)")
	parse_api_response "$list_resp"
	lcode="$API_PARSE_HTTP_CODE"
	lbody="$API_PARSE_RESPONSE_BODY"
	lok=$(echo "$lbody" | jq -r '.success // empty' 2>/dev/null)

	if [[ "$lcode" =~ ^(200|201|202)$ && "$lok" == "true" ]]; then
		names_tsv=$(echo "$lbody" | jq -r '
			(.data // [])
			| to_entries[]
			| [(.key|tostring), (.value.name // "-")]
			| @tsv' 2>/dev/null)
		if [[ -n "$names_tsv" ]]; then
			echo ""
			echo "  📋 StorageClass 목록:"
			while IFS=$'\t' read -r _i n; do
				sc_names+=("$n")
				printf "     %-3s  %s\n" "$((idx + 1))" "$n"
				idx=$((idx + 1))
			done <<< "$names_tsv"
		fi
	else
		echo "  ⚠️  StorageClass 목록 조회 실패 (HTTP ${lcode:-?})"
	fi

	echo ""
	if (( idx == 0 )); then
		echo -e "${RED:-}❌ 사용 가능한 StorageClass가 없습니다.${NC:-}"
		return 1
	fi

	local _sel _sc_name=""
	if (( idx == 1 )); then
		_sc_name="${sc_names[0]}"
	else
		read -r -p "  ➜ StorageClass 번호 선택 (1-${idx}): " _sel </dev/tty || true
		if [[ "$_sel" =~ ^[0-9]+$ ]] && (( _sel >= 1 && _sel <= idx )); then
			_sc_name="${sc_names[$((_sel - 1))]}"
		else
			echo -e "${RED:-}❌ 잘못된 StorageClass 번호입니다.${NC:-}"
			return 1
		fi
	fi

	export VIOLA_BATCH_S11_SC_NAME="$_sc_name"
	echo "  ✓ S11 StorageClass: ${_sc_name}"
	echo ""
	return 0
}

viola_batch_preflight_s11() {
	local _reg _repo _it _iu _ov
	_reg="${IMAGE_A%%/*}"
	_repo="library/mariadb"
	_it="11.8.2-debian-12-r5"
	_iu="11.8.3-debian-12-r0"

	echo ""
	ui_divider thin --color yellow 2>/dev/null || true
	echo -e "${YELLOW:-}[사전 확인] 시나리오 11 — 고객사 CSI · Harbor MariaDB 이미지${NC:-}"
	echo -e "${YELLOW:-} >> (1) NFS CSI Driver 또는 고객사 CSI Driver 설치${NC:-}"
	echo -e "${YELLOW:-} >> (2) Harbor에 bitnami-mariadb 이미지 사전 Push${NC:-}"
	ui_divider thin --color yellow 2>/dev/null || true
	echo ""

	local _q1 _q2 _q3
	echo "  ① 클러스터에 NFS CSI Driver(nfs.csi.k8s.io) 혹은 고객사 CSI Driver가 설치되어 있나요?"
	read -r -p "      → y/n: " _q1 </dev/tty || true
	echo ""
	echo "  ② 해당 CSI Driver의 서버가 동작 중인가요?"
	read -r -p "      → y/n: " _q2 </dev/tty || true
	echo ""
	echo "  ③ Harbor(${_reg})에 ${_repo} 이미지(${_it}, ${_iu})가 Push 되어 있나요?"
	read -r -p "      → y/n: " _q3 </dev/tty || true
	echo ""

	if ! viola_batch_is_yes "$_q1" || ! viola_batch_is_yes "$_q2" || ! viola_batch_is_yes "$_q3"; then
		echo -e "${RED:-}❌ 사전 확인: 세 항목 모두 y(또는 yes)여야 진행 가능합니다.${NC:-}"
		return 1
	fi

	echo ""
	ui_divider thin 2>/dev/null || true
	echo ""
	echo "  🖼  MariaDB 이미지 기본값:"
	echo "     · registry   : ${_reg}"
	echo "     · repository : ${_repo}"
	echo "     · initial tag: ${_it}"
	echo "     · upgrade tag: ${_iu}"
	echo ""
	read -r -p "  ➜ 이미지 값을 변경하시겠습니까? (y/N): " _ov </dev/tty || true
	_ov=$(viola_batch_normalize_yn "$_ov")
	if viola_batch_is_yes "$_ov"; then
		local _ir _ip _it_in _iu_in
		read -r -p "     registry (Enter=${_reg}): " _ir </dev/tty || true
		read -r -p "     repository (Enter=${_repo}): " _ip </dev/tty || true
		read -r -p "     initial tag (Enter=${_it}): " _it_in </dev/tty || true
		read -r -p "     upgrade tag (Enter=${_iu}): " _iu_in </dev/tty || true
		_reg="${_ir:-$_reg}"
		_repo="${_ip:-$_repo}"
		_it="${_it_in:-$_it}"
		_iu="${_iu_in:-$_iu}"
	fi

	export VIOLA_BATCH_S11_IMAGE_REGISTRY="$_reg"
	export VIOLA_BATCH_S11_IMAGE_REPOSITORY="$_repo"
	export VIOLA_BATCH_S11_IMAGE_TAG_INITIAL="$_it"
	export VIOLA_BATCH_S11_IMAGE_TAG_UPGRADE="$_iu"
	export VIOLA_BATCH_S11_PREREQ_OK=1
	export VIOLA_BATCH_S11_IMAGE_PREFLIGHT_DONE=1
	export VIOLA_BATCH_S11_PREFLIGHT_DONE=1

	echo -e "    ✓ ${_reg}/${_repo}:${_it} → ${_iu}"
	echo -e "  ${GREEN:-}✓ S11 CSI · Harbor 사전 확인 완료${NC:-}"
	echo ""

	if ! viola_batch_preflight_s11_storageclass; then
		return 1
	fi
	return 0
}

viola_batch_preflight_s10_load_helpers() {
	if declare -f scen10_cluster_records_from_body >/dev/null 2>&1; then
		return 0
	fi
	local _root="${VL_BATCH_PROJECT_ROOT}"
	viola_batch_ensure_api_helpers || return 1
	if ! declare -f call_api_get_v2_with_parsing >/dev/null 2>&1; then
		# shellcheck disable=SC1091
		[[ -f "${_root}/scripts/common/vl_http.sh" ]] && source "${_root}/scripts/common/vl_http.sh"
	fi
	# shellcheck disable=SC1091
	[[ -f "${_root}/scripts/common/scenario_common.sh" ]] && source "${_root}/scripts/common/scenario_common.sh"
	# shellcheck disable=SC1091
	[[ -f "${_root}/scripts/scenarios/create/scenario_10_create.sh" ]] && source "${_root}/scripts/scenarios/create/scenario_10_create.sh"
	declare -f scen10_cluster_records_from_body >/dev/null 2>&1
}

# S10 GPU 클러스터·node·리소스 타입 사전 선택
viola_batch_preflight_s10() {
	viola_batch_preflight_s10_load_helpers || return 1

	export VIOLA_BATCH_S10_PREFLIGHT_ACTIVE=1
	unset VIOLA_BATCH_S10_GPU_CLUSTER_OK VIOLA_BATCH_S10_PREFLIGHT_DONE
	unset VIOLA_BATCH_S10_CLUSTER_NAME VIOLA_BATCH_S10_CLUSTER_PROVIDER_ID VIOLA_BATCH_S10_CLUSTER_PROVIDER_NAME
	unset VIOLA_BATCH_S10_WORKER_NODE_NAME VIOLA_BATCH_S10_GPU_RESOURCE_TYPE

	echo ""
	ui_divider thin --color yellow 2>/dev/null || true
	echo -e "${YELLOW:-}[사전 확인] 시나리오 10 — GPU 클러스터 · Node · 리소스 타입${NC:-}"
	echo -e "${YELLOW:-} 본 시나리오는 GPU cluster 가 구축되어 있어야 진행할 수 있습니다.${NC:-}"
	ui_divider thin --color yellow 2>/dev/null || true
	echo ""

	local _gpu_q
	echo "  ① GPU cluster가 구축되어 있나요?"
	read -r -p "      → y/n: " _gpu_q </dev/tty || true
	echo ""
	if ! viola_batch_is_yes "$_gpu_q"; then
		echo -e "${RED:-}❌ 사전 확인: GPU cluster 구축이 확인되지 않았습니다.${NC:-}"
		unset VIOLA_BATCH_S10_PREFLIGHT_ACTIVE
		return 1
	fi
	export VIOLA_BATCH_S10_GPU_CLUSTER_OK=1

	echo -e "  ${GREEN:-}✓ GPU 클러스터 사전 확인 완료${NC:-}"
	echo ""
	echo "  ② GPU 클러스터 · Node · GPU 리소스 타입을 선택합니다."
	echo ""

	declare -a cluster_ids=()
	declare -a cluster_names=()
	declare -a cluster_provider_names=()
	declare -a cluster_statuses=()
	declare -a cluster_gpu_used=()
	declare -a cluster_gpu_statuses=()
	declare -a cluster_provider_ids=()

	local selected_idx selected_cluster_name selected_cluster_provider_id selected_cluster_provider_name

	export VL_HTTP_OMIT_PROVIDER_HEADERS=1
	call_api_get_v2_with_parsing "/management/clusters" "클러스터 목록 조회 (배치 사전 확인)"
	unset VL_HTTP_OMIT_PROVIDER_HEADERS

	local cl_code="$API_PARSE_HTTP_CODE"
	local cl_body="$API_PARSE_RESPONSE_BODY"
	local cl_ok
	cl_ok=$(printf '%s' "$cl_body" | tr -d '\r' | scen10_jq -r '.success // empty' 2>/dev/null)

	if [[ ! "$cl_code" =~ ^(200|201|202)$ || "$cl_ok" != "true" ]]; then
		echo -e "${RED:-}❌ 클러스터 목록 조회 실패 (HTTP ${cl_code:-?})${NC:-}"
		unset VIOLA_BATCH_S10_PREFLIGHT_ACTIVE
		return 1
	fi

	local rec cid cname pname cstatus gpu_used gpu_status cpid
	while IFS= read -r rec; do
		[[ -z "$rec" ]] && continue
		IFS=$'\x1f' read -r cid cname pname cstatus gpu_used gpu_status cpid <<< "$rec"
		[[ -z "$cname" || "$cname" == "-" || "$cname" == "null" ]] && continue
		[[ "$pname" == "null" || -z "$pname" ]] && pname="-"
		[[ "$cstatus" == "null" || -z "$cstatus" ]] && cstatus="UNKNOWN"
		[[ "$gpu_used" != "true" ]] && gpu_used="false"
		[[ "$gpu_status" != "true" ]] && gpu_status="false"
		[[ "$cpid" == "null" ]] && cpid=""
		cluster_ids+=("$cid")
		cluster_names+=("$cname")
		cluster_provider_names+=("$pname")
		cluster_statuses+=("$cstatus")
		cluster_gpu_used+=("$gpu_used")
		cluster_gpu_statuses+=("$gpu_status")
		cluster_provider_ids+=("$cpid")
	done < <(scen10_cluster_records_from_body "$cl_body")

	if [[ ${#cluster_ids[@]} -eq 0 ]]; then
		echo -e "${RED:-}❌ 조회된 클러스터가 없습니다.${NC:-}"
		unset VIOLA_BATCH_S10_PREFLIGHT_ACTIVE
		return 1
	fi

	echo -e "  📊 총 ${#cluster_ids[@]}개의 클러스터 조회됨"
	echo ""
	printf "     %-4s  %-18s  %-16s  %-10s  %-10s  %-12s\n" \
		"#" "CLUSTER" "PROVIDER" "STATUS" "GPU_USED" "GPU_STATUS"
	printf "     %-4s  %-18s  %-16s  %-10s  %-10s  %-12s\n" \
		"---" "------------------" "----------------" "----------" "----------" "------------"
	local i
	for i in "${!cluster_ids[@]}"; do
		printf "     %-4s  %-18s  %-16s  %-10s  %-10s  %-12s\n" \
			"$((i+1))" \
			"${cluster_names[$i]}" \
			"${cluster_provider_names[$i]}" \
			"${cluster_statuses[$i]}" \
			"${cluster_gpu_used[$i]}" \
			"${cluster_gpu_statuses[$i]}"
	done
	echo ""

	scen10_interactive_pick_cluster
	scen10_set_cluster_api_headers "$selected_cluster_provider_id" "$selected_cluster_provider_name"
	echo ""
	echo "  ✅ 선택된 클러스터: $selected_cluster_name"
	echo "     1. providerName: ${cluster_provider_names[$selected_idx]}  |  clusterStatus: ${cluster_statuses[$selected_idx]}"
	echo "     2. isGpuUsed: ${cluster_gpu_used[$selected_idx]}  |  gpuStatus: ${cluster_gpu_statuses[$selected_idx]}"
	if [[ -n "$selected_cluster_provider_id" ]]; then
		echo -e "     3. providerId: $selected_cluster_provider_id"
	fi
	echo ""

	export VIOLA_BATCH_S10_CLUSTER_NAME="$selected_cluster_name"
	export VIOLA_BATCH_S10_CLUSTER_PROVIDER_ID="$selected_cluster_provider_id"
	export VIOLA_BATCH_S10_CLUSTER_PROVIDER_NAME="$selected_cluster_provider_name"

	declare -a node_names=()
	declare -a node_cluster_names=()
	declare -a node_statuses=()
	declare -a node_gpu_used=()
	declare -a node_roles=()

	scen10_ensure_cluster_api_headers
	call_api_get_with_parsing "/multi-cluster/nodes" "node 목록 조회 (배치 사전 확인)"
	local node_code="$API_PARSE_HTTP_CODE"
	local node_body="$API_PARSE_RESPONSE_BODY"
	local node_ok
	node_ok=$(printf '%s' "$node_body" | tr -d '\r' | scen10_jq -r '.success // empty' 2>/dev/null)

	if [[ ! "$node_code" =~ ^(200|201|202)$ || "$node_ok" != "true" ]]; then
		echo -e "${RED:-}❌ node 목록 조회 실패 (HTTP ${node_code:-?})${NC:-}"
		unset VIOLA_BATCH_S10_PREFLIGHT_ACTIVE
		return 1
	fi

	local nrec nname ncluster nstatus ngpu nrole
	while IFS= read -r nrec; do
		[[ -z "$nrec" ]] && continue
		IFS=$'\x1f' read -r nname ncluster nstatus ngpu nrole <<< "$nrec"
		[[ -z "$nname" || "$nname" == "-" || "$nname" == "null" ]] && continue
		[[ "$nstatus" == "null" || -z "$nstatus" ]] && nstatus="UNKNOWN"
		[[ "$ngpu" != "true" ]] && ngpu="false"
		[[ "$nrole" == "null" || -z "$nrole" ]] && nrole="-"
		node_names+=("$nname")
		node_cluster_names+=("$ncluster")
		node_statuses+=("$nstatus")
		node_gpu_used+=("$ngpu")
		node_roles+=("$nrole")
	done < <(scen10_node_records_from_body "$node_body" "$selected_cluster_name")

	if [[ ${#node_names[@]} -eq 0 ]]; then
		echo -e "${RED:-}❌ 클러스터 '${selected_cluster_name}'에 조회된 node가 없습니다.${NC:-}"
		unset VIOLA_BATCH_S10_PREFLIGHT_ACTIVE
		return 1
	fi

	echo -e "\n  🖥️  클러스터: $selected_cluster_name"
	echo "  📊 총 ${#node_names[@]}개의 node 조회됨"
	echo ""
	printf "     %-4s  %-32s  %-10s  %-10s  %-20s\n" \
		"#" "NODE" "STATUS" "GPU_USED" "ROLE"
	printf "     %-4s  %-32s  %-10s  %-10s  %-20s\n" \
		"---" "--------------------------------" "----------" "----------" "--------------------"
	for i in "${!node_names[@]}"; do
		printf "     %-4s  %-32s  %-10s  %-10s  %-20s\n" \
			"$((i+1))" \
			"${node_names[$i]}" \
			"${node_statuses[$i]}" \
			"${node_gpu_used[$i]}" \
			"${node_roles[$i]}"
	done
	echo ""

	scen10_interactive_pick_node
	export VIOLA_BATCH_S10_WORKER_NODE_NAME="${WORKER_NODE_NAME:-}"

	unset VIOLA_BATCH_S10_GPU_RESOURCE_TYPE
	scen10_prompt_gpu_resource_type
	export VIOLA_BATCH_S10_GPU_RESOURCE_TYPE="${GPU_RESOURCE_TYPE:-}"

	export VIOLA_BATCH_S10_PREFLIGHT_DONE=1
	unset VIOLA_BATCH_S10_PREFLIGHT_ACTIVE
	if declare -f viola_batch_clear_s10_runtime_leaks >/dev/null 2>&1; then
		viola_batch_clear_s10_runtime_leaks
	fi
	echo -e "  ${GREEN:-}✓ S10 GPU 클러스터 · Node · 리소스 타입 사전 확인 완료${NC:-}"
	echo ""
	return 0
}

# 선택된 범위에 따라 S9/S10/S11 사전 확인 수행
viola_batch_run_preflight_for_scope() {
	local _n
	for _n in "${VL_BATCH_CREATE_ORDER[@]}"; do
		case "$_n" in
			9)
				if ! viola_batch_preflight_s9; then
					return 1
				fi
				;;
			10)
				if ! viola_batch_preflight_s10; then
					return 1
				fi
				;;
			11)
				if ! viola_batch_preflight_s11; then
					return 1
				fi
				;;
		esac
	done
	return 0
}
