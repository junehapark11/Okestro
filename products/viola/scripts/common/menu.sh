#!/bin/bash
# VIOLA 메인 메뉴 — 시나리오 선택·실행·관리자 도구

# logger 로드
__MENU_THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
__MENU_ROOT="${PROJECT_ROOT:-$(cd "${__MENU_THIS_DIR}/../.." && pwd)}"
__MENU_LIB="$(cd "${__MENU_ROOT}/../../lib" 2>/dev/null && pwd)"
[[ -n "$__MENU_LIB" && -f "${__MENU_LIB}/logger.sh" ]] && source "${__MENU_LIB}/logger.sh"
unset __MENU_LIB

# 시나리오 스크립트 경로
if [[ -d "${__MENU_ROOT}/scripts/scenarios" ]]; then
	SCENARIOS_BASE="$(cd "${__MENU_ROOT}/scripts/scenarios" && pwd)"
else
	SCENARIOS_BASE="${__MENU_ROOT}/scripts/scenarios"
fi

VL_MENU_MANUAL_SCENARIOS=(7 8 12)
VL_MENU_BOX_INNER_WIDTH=62
VL_MENU_BOX_INDENT='      '

# --- 박스 UI ---

# 표시 폭 계산 (동아시아 문자 2칸)
vl_menu_display_width() {
	local _w
	_w="$(
		VIOLA_MENU_WC_STR="$1" python3 - <<'PY' 2>/dev/null || echo "${#1}"
import os
import unicodedata

s = os.environ.get("VIOLA_MENU_WC_STR", "")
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

# 문자 반복 출력
vl_menu_box_repeat_char() {
	local _count="$1" _ch="${2:-─}" _i _out=""
	for ((_i = 0; _i < _count; _i++)); do
		_out+="${_ch}"
	done
	printf '%s' "$_out"
}

# 박스 상단
vl_menu_box_top() {
	local _title="$1" _head _hw _dash
	_head="─ ${_title} ─"
	_hw="$(vl_menu_display_width "$_head")"
	_dash=$((VL_MENU_BOX_INNER_WIDTH - _hw))
	((_dash < 0)) && _dash=0
	printf '%s┌%s' "$VL_MENU_BOX_INDENT" "$_head"
	vl_menu_box_repeat_char "$_dash"
	printf '┐\n'
}

# 박스 하단
vl_menu_box_bottom() {
	printf '%s└' "$VL_MENU_BOX_INDENT"
	vl_menu_box_repeat_char "$VL_MENU_BOX_INNER_WIDTH"
	printf '┘\n'
}

# 박스 본문 한 줄
vl_menu_box_content() {
	local _content="$1" _cw _pad
	_cw="$(vl_menu_display_width "$_content")"
	_pad=$((VL_MENU_BOX_INNER_WIDTH - _cw - 1))
	((_pad < 0)) && _pad=0
	printf '%s│ %s' "$VL_MENU_BOX_INDENT" "$_content"
	vl_menu_box_repeat_char "$_pad" ' '
	printf '│\n'
}

# --- 시나리오 메타 ---

# 수동 시나리오 라벨
vl_menu_manual_scenario_label() {
	case "$1" in
		7) echo "S07: 대시보드 확인" ;;
		8) echo "S08: 추가 클러스터 생성 및 검증" ;;
		12) echo "S12: Grafana 연동 확인" ;;
		*) echo "S${1}: (알 수 없음)" ;;
	esac
}

# 자동 시나리오 제목
vl_menu_scenario_title() {
	case "$1" in
		1) echo "S01: 기본 리소스 생성·배포 및 스케줄 백업/복원" ;;
		2) echo "S02: 배치 작업 및 스케줄" ;;
		3) echo "S03: 네트워크 검증" ;;
		4) echo "S04: HPA 오토스케일링" ;;
		5) echo "S05: VPA 오토스케일링" ;;
		6) echo "S06: 서비스 메시 구성" ;;
		9) echo "S09: Helm 기반 MariaDB 배포/업그레이드/롤백" ;;
		10) echo "S10: GPU Pod 부하 테스트" ;;
		11) echo "S11: CSI 기반 MariaDB 배포/업그레이드/롤백" ;;
		abn) echo "비정상 데이터셋 TC" ;;
		*) echo "" ;;
	esac
}

# 수동 시나리오 박스 본문
vl_menu_print_manual_scenarios_list_block() {
	local _n
	for _n in "${VL_MENU_MANUAL_SCENARIOS[@]}"; do
		vl_menu_box_content "$(vl_menu_manual_scenario_label "$_n")"
	done
}

# 수동 시나리오 안내 (메인 메뉴)
vl_menu_print_manual_scenarios_notice() {
	local _n
	echo -e "  --${YELLOW:-}⚠️ 수동 수행 시나리오${NC:-} ${LIGHT_GRAY:-}(UI 확인)${NC:-}--"
	for _n in "${VL_MENU_MANUAL_SCENARIOS[@]}"; do
		echo "    $(vl_menu_manual_scenario_label "$_n")"
	done
}

# 시나리오 번호·모드 → 스크립트·함수명
get_scenario_script_and_func() {
	local num="$1" mode="$2"
	case "$num" in
		1) [[ "$mode" == "create" ]] && echo "scenario_1_create.sh scenario_1_basic_resources_create" || echo "scenario_1_delete.sh scenario_1_delete_resources" ;;
		2) [[ "$mode" == "create" ]] && echo "scenario_2_create.sh scenario_2_batch_jobs_create" || echo "scenario_2_delete.sh scenario_2_batch_jobs_delete" ;;
		3) [[ "$mode" == "create" ]] && echo "scenario_3_create.sh scenario_3_network_resources_create" || echo "scenario_3_delete.sh scenario_3_network_resources_delete" ;;
		4) [[ "$mode" == "create" ]] && echo "scenario_4_create.sh scenario_4_autoscaling_create" || echo "scenario_4_delete.sh scenario_4_autoscaling_delete" ;;
		5) [[ "$mode" == "create" ]] && echo "scenario_5_create.sh scenario_5_vpa_autoscaling_create" || echo "scenario_5_delete.sh scenario_5_vpa_autoscaling_delete" ;;
		6) [[ "$mode" == "create" ]] && echo "scenario_6_create.sh scenario_6_service_mesh_create" || echo "scenario_6_delete.sh scenario_6_service_mesh_delete" ;;
		9) [[ "$mode" == "create" ]] && echo "scenario_9_create.sh scenario_9_mariadb_helm_create" || echo "scenario_9_delete.sh scenario_9_mariadb_helm_delete" ;;
		10) [[ "$mode" == "create" ]] && echo "scenario_10_create.sh scenario_10_gpu_pod_load_create" || echo "scenario_10_delete.sh scenario_10_gpu_pod_load_delete" ;;
		11) [[ "$mode" == "create" ]] && echo "scenario_11_create.sh scenario_11_csi_mariadb_create" || echo "scenario_11_delete.sh scenario_11_csi_mariadb_delete" ;;
		abn) [[ "$mode" == "create" ]] && echo "scenario_abn_create.sh scenario_90_abnormal_dataset_create" || echo "scenario_abn_delete.sh scenario_90_abnormal_dataset_delete" ;;
		*) echo "" ;;
	esac
}

# --- 메뉴 헬퍼 ---

# 전각 숫자 → 반각
_vl_menu_normalize_input() {
	local c="${1//[[:space:]]/}"
	case "$c" in
		０) c=0 ;; １) c=1 ;; ２) c=2 ;; ３) c=3 ;; ４) c=4 ;;
		５) c=5 ;; ６) c=6 ;; ７) c=7 ;; ８) c=8 ;; ９) c=9 ;;
	esac
	printf '%s' "$c"
}

# Enter 대기 후 복귀 (메뉴 재표시는 menu_loop의 show_menu에 위임)
_vl_menu_pause_show() {
	echo ""
	echo -e "${BLUE}계속하려면 Enter를 누르세요...${NC}"
	read -r
}

# 잘못된 입력 안내·프롬프트 줄만 삭제 (메뉴 전체 재그리지 않음)
_vl_menu_reprompt_clear() {
	sleep 1
	printf '\033[1A\033[2K\033[1A\033[2K'
}

# 솔루션 버전 조회
_vl_fetch_solution_version_string() {
	local v=""
	local _lib="${LIB_ROOT:-$(cd "${__MENU_ROOT}/../../lib" 2>/dev/null && pwd)}"
	if ! declare -f fetch_installed_solution_version &>/dev/null; then
		[[ -f "${_lib}/solution_version.sh" ]] && source "${_lib}/solution_version.sh"
	fi
	[[ -z "${ACCESS_TOKEN:-}" && -n "${BEARER_TOKEN:-}" ]] && export ACCESS_TOKEN="$BEARER_TOKEN"
	declare -f vl_normalize_portal_auth_env &>/dev/null && vl_normalize_portal_auth_env
	if declare -f fetch_installed_solution_version &>/dev/null; then
		v="$(fetch_installed_solution_version VIOLA 2>/dev/null || true)"
		if [[ -z "$v" && -n "${ACCESS_TOKEN:-}" ]] \
			&& ! { declare -f portal_cookie_auth_active &>/dev/null && portal_cookie_auth_active; }; then
			local _vl_token_cli="${TOKEN_CLI:-${_lib}/token_cli.sh}"
			if [[ -f "$_vl_token_cli" ]]; then
				TOKEN_QUIET=1 TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-${__MENU_ROOT}/config/env.sh}" \
					TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-/dev/null}" TOKEN_BEARER_MODE="${TOKEN_BEARER_MODE:-true}" \
					bash "$_vl_token_cli" ensure_valid_token >/dev/null 2>&1 || true
				declare -f reload_token_env &>/dev/null && reload_token_env 2>/dev/null || true
				v="$(fetch_installed_solution_version VIOLA 2>/dev/null || true)"
			fi
		fi
	fi
	[[ -z "$v" ]] && v="(조회 실패)"
	# Contrabass 메뉴와 동일하게 표시용 v 접두
	if [[ "$v" != "(조회 실패)" && "$v" != v* ]]; then
		v="v${v}"
	fi
	printf '%s' "$v"
}

# 테스트 환경 정보 블록 (메인·시나리오·일괄 공통)
_vl_print_test_env_info() {
	local _vl_sv _cluster
	_vl_sv="$(_vl_fetch_solution_version_string)"
	_cluster="${X_PROVIDER_NAME:-}"
	echo "📌 테스트 환경 정보"
	printf '  • %-11s : ' "VERSION"
	echo -e "${PURPLE}${_vl_sv}${NC}"
	printf '  • %-11s : ' "DOMAIN"
	echo -e "${PURPLE}${DOMAIN:-}${NC}"
	printf '  • %-11s : ' "CLUSTER"
	echo -e "${PURPLE}${_cluster}${NC}"
	printf '  • %-11s : ' "NAMESPACE"
	echo -e "${PURPLE}${NAMESPACE:-}${NC}"
	echo ""
}

# 자동 시나리오 진입
_vl_menu_enter_scenario() {
	local num="$1" title
	title="$(vl_menu_scenario_title "$num")"
	select_scenario_action "$num" "$title"
}

# --- 화면 ---

# 메인 메뉴 출력
show_menu() {
	clear
	declare -f print_header &>/dev/null 2>&1 && print_header
	echo -e "📍 제품: VIOLA ｜ 환경: $(vl_auth_kind_label) ｜ 메인 메뉴"
	echo ""
	_vl_print_test_env_info
	ui_divider thin
	echo "▶  실행할 작업을 선택하세요."
	ui_divider thin
	echo ""
	show_test_scenarios
	show_batch_execution
	show_admin_tools
	show_back_navigation
}

# 관리 메뉴 출력
show_admin_tools() {
	echo "🛠️ 관리 메뉴"
	echo -e "  ${CYAN}[100]${NC} 환경 재선택 (Auth / Bearer)"
	echo -e "  ${CYAN}[101]${NC} 환경 설정"
	echo -e "  ${CYAN}[102]${NC} 로그 조회"
	echo -e "  ${CYAN}[103]${NC} 잔여 리소스 삭제"
	echo ""
}

# 테스트 시나리오 목록 출력
show_test_scenarios() {
	echo "📋 테스트 시나리오"
	echo -e "  ${CYAN}[i]${NC}  Docker/Helm 이미지 Push - 시나리오 수행 전 실행"
	echo ""
	echo -e "  ${CYAN}[1]${NC}  $(vl_menu_scenario_title 1)"
	echo -e "  ${CYAN}[2]${NC}  $(vl_menu_scenario_title 2)"
	echo -e "  ${CYAN}[3]${NC}  $(vl_menu_scenario_title 3)"
	echo -e "  ${CYAN}[4]${NC}  $(vl_menu_scenario_title 4)"
	echo -e "  ${CYAN}[5]${NC}  $(vl_menu_scenario_title 5)"
	echo -e "  ${CYAN}[6]${NC}  $(vl_menu_scenario_title 6)"
	echo -e "  ${CYAN}[9]${NC}  $(vl_menu_scenario_title 9)"
	echo -e "  ${CYAN}[10]${NC} $(vl_menu_scenario_title 10)"
	echo -e "  ${CYAN}[11]${NC} $(vl_menu_scenario_title 11)"
	echo ""
	echo -e "  ${CYAN}[p]${NC}  Scenario Post 검증 - 시나리오별 Create 후 실행"
	echo -e "  ${CYAN}[a]${NC}  $(vl_menu_scenario_title abn)"
	echo ""
	vl_menu_print_manual_scenarios_notice
	echo ""
}

# 일괄 실행 메뉴 출력
show_batch_execution() {
	echo "🚀 일괄 실행"
	echo -e "  ${CYAN}[20]${NC} 시나리오 전체 일괄 실행 - Create → Post → Delete"
	echo ""
}

# 이동 메뉴 출력
show_back_navigation() {
	echo "🔙 이동"
	echo -e "  ${CYAN}[0]${NC} 제품 선택으로 나가기"
	echo ""
}

# 시나리오 상단 배너
scen_header() {
	local scenario_name="${1:-}"
	local _dest="/dev/tty"
	[[ -w /dev/tty ]] || _dest="/dev/stdout"
	{
		clear
		declare -f print_header &>/dev/null 2>&1 && print_header
		echo -e "📍 제품: VIOLA ｜ 환경: $(vl_auth_kind_label) ｜ 메인 메뉴 ｜ 시나리오 실행"
		echo ""
		_vl_print_test_env_info
		echo "🎯 선택한 시나리오"
		echo -e "  ${PURPLE}${scenario_name:-?}${NC}"
		echo ""
	} >"$_dest"
}

# Create·Delete 선택
select_scenario_action() {
	local scenario_number="$1" scenario_name="$2" action_choice

	while true; do
		scen_header "$scenario_name"
		ui_divider thin
		echo "▶  실행할 작업을 선택하세요."
		ui_divider thin
		echo ""
		echo -e "  ${CYAN}[1]${NC} 리소스 생성 + Post 검증 (Create → Post)"
		echo -e "  ${CYAN}[2]${NC} 리소스 삭제 (Delete)"
		echo ""
		echo -e "  ${CYAN}[0]${NC} 뒤로가기"
		echo ""

		while true; do
			read -rp "Select > " action_choice
			action_choice="$(_vl_menu_normalize_input "$action_choice")"
			if [[ "$action_choice" =~ ^[012]$ ]]; then
				break
			fi
			echo -e "${YELLOW}⚠️ 잘못된 입력입니다. 0, 1, 2 중에서 입력해 주세요.${NC}"
			_vl_menu_reprompt_clear
		done
		echo ""
		case "$action_choice" in
			1) run_scenario_create "$scenario_number" "$scenario_name" ;;
			2) run_scenario_delete "$scenario_number" "$scenario_name" ;;
			0) return 0 ;;
		esac
	done
}

# Create 직후 Post 검증 (post 지원 시나리오만, 일괄 실행과 동일 pipeline)
_vl_run_scenario_post_after_create() {
	local scenario_number="$1"
	local root="${PROJECT_ROOT:-$__MENU_ROOT}" _tc_leaf _post_rc=0

	if ! declare -f viola_batch_has_post >/dev/null 2>&1; then
		local _batch_common="${__MENU_ROOT}/scripts/common/batch/viola_batch_common.sh"
		[[ -f "$_batch_common" ]] && source "$_batch_common"
	fi
	viola_batch_has_post "$scenario_number" || return 0

	echo ""
	echo -e "${CYAN}━━ 시나리오 #${scenario_number} — Post 검증 ━━${NC}"
	echo ""

	# 개별 시나리오는 sN_id.env 를 그대로 사용. config/ids/batch 는 일괄 실행([b]/[20])만 생성
	viola_batch_ensure_pipeline || return 1
	local _ssh_rc=0
	pipeline_prompt_biz_ssh_settings "$root" || _ssh_rc=$?
	if [[ "$_ssh_rc" -eq 2 ]]; then
		echo -e "${YELLOW}⚠️ Post 검증을 취소합니다.${NC}"
		return 2
	fi
	[[ "$_ssh_rc" -ne 0 ]] && return "$_ssh_rc"

	if [[ -z "${TC_REPORT_ENVIRONMENT:-}" ]]; then
		if declare -f viola_batch_prompt_tc_environment_once >/dev/null 2>&1; then
			viola_batch_prompt_tc_environment_once || return 1
		else
			local _tc_env=""
			read -r -p "   ➜ TC 리포트 실행 환경(망) — Biz 기준 (예: 운영망, 개발망 / Enter=내부망) > " _tc_env
			[[ -n "${_tc_env// }" ]] && export TC_REPORT_ENVIRONMENT="$_tc_env"
			export TC_REPORT_ENVIRONMENT="${TC_REPORT_ENVIRONMENT:-내부망}"
		fi
	fi

	if ! viola_batch_select_tc_leaf_for_post "$scenario_number" _tc_leaf; then
		echo -e "${YELLOW}⚠️ Post 검증을 건너뜁니다 — create TC run 폴더를 찾을 수 없습니다.${NC}"
		return 0
	fi

	viola_batch_run_post "$scenario_number" "$_tc_leaf" || _post_rc=$?
	declare -f _pipeline_ssh_session_end >/dev/null 2>&1 && _pipeline_ssh_session_end

	if [[ "$_post_rc" -eq 0 ]]; then
		echo -e "${GREEN}✅ 시나리오 #${scenario_number} Post 검증 완료${NC}"
	else
		echo -e "${RED}❌ 시나리오 #${scenario_number} Post 검증 실패${NC}"
	fi
	return "$_post_rc"
}

# 시나리오 실행 공통
_run_scenario() {
	local scenario_number="$1" scenario_name="$2" mode="$3" verb_ok="$4" verb_fail="$5"
	local skip_pause="${6:-0}"
	local pair script_name func_name script_path _run_rc

	pair="$(get_scenario_script_and_func "$scenario_number" "$mode")"
	if [[ -z "$pair" ]]; then
		echo -e "${RED}❌ 지원하지 않는 시나리오입니다.${NC}"
		[[ "${VIOLA_BATCH_MODE:-}" == "1" ]] && return 1
		_vl_menu_pause_show
		return 1
	fi
	script_name="${pair%% *}"
	func_name="${pair#* }"
	script_path="${SCENARIOS_BASE}/${mode}/${script_name}"
	[[ -f "$script_path" ]] || script_path="${SCENARIOS_BASE}/${script_name}"

	if [[ ! -f "$script_path" ]]; then
		echo -e "${RED}❌ $script_name 없음${NC}"
		echo "   시도한 경로:"
		echo "   - ${SCENARIOS_BASE}/${mode}/${script_name}"
		echo "   - ${SCENARIOS_BASE}/${script_name}"
		[[ "${VIOLA_BATCH_MODE:-}" == "1" ]] && return 1
		_vl_menu_pause_show
		return 1
	fi
	if ! source "$script_path"; then
		echo -e "${RED}❌ $script_name 로드 실패${NC}"
		echo "   사용한 경로: $script_path"
		[[ "${VIOLA_BATCH_MODE:-}" == "1" ]] && return 1
		_vl_menu_pause_show
		return 1
	fi
	declare -f viola_ids_use_scenario >/dev/null 2>&1 && viola_ids_use_scenario "$scenario_number"
	"$func_name"
	_run_rc=$?
	if [[ "$_run_rc" -eq 2 ]]; then
		return 2
	elif [[ "$_run_rc" -eq 0 ]]; then
		echo -e "${GREEN}✅ 시나리오 #${scenario_number} $verb_ok${NC}"
	else
		echo -e "${RED}❌ 시나리오 #${scenario_number} $verb_fail${NC}"
	fi
	[[ "${VIOLA_BATCH_MODE:-}" == "1" || "$skip_pause" == "1" ]] && return "$_run_rc"
	_vl_menu_pause_show
}

# 시나리오 Create 실행 (+ post 지원 시 Create → Post)
run_scenario_create() {
	local scenario_number="$1" scenario_name="$2"
	local _create_rc=0 _post_rc=0 _has_post=0 _skip_pause=0

	if declare -f viola_batch_has_post >/dev/null 2>&1 && viola_batch_has_post "$scenario_number"; then
		_has_post=1
		_skip_pause=1
	fi

	echo -e "${GREEN}🚀 $scenario_name - 리소스 생성 시작${NC}"
	echo ""
	_run_scenario "$scenario_number" "$scenario_name" "create" "생성 완료" "생성 실패" "$_skip_pause" || _create_rc=$?
	[[ "$_create_rc" -eq 2 ]] && return 2

	if [[ "$_has_post" -eq 1 ]]; then
		_vl_run_scenario_post_after_create "$scenario_number" || _post_rc=$?
		[[ "$_create_rc" -ne 0 && "$_post_rc" -eq 0 ]] \
			&& echo -e "${YELLOW}⚠️ create API 실패 있음 — post 단계는 완료했습니다.${NC}"
	fi

	# S1 ResourceQuota / S6 Istio — create·post 성패와 무관하게 정리
	if [[ "$scenario_number" == "1" || "$scenario_number" == "6" ]]; then
		if ! declare -f viola_post_cleanup_after_create >/dev/null 2>&1; then
			local _batch_common="${__MENU_ROOT}/scripts/common/batch/viola_batch_common.sh"
			[[ -f "$_batch_common" ]] && source "$_batch_common"
		fi
		declare -f viola_post_cleanup_after_create >/dev/null 2>&1 \
			&& viola_post_cleanup_after_create "$scenario_number"
	fi

	if [[ "$_has_post" -eq 1 ]]; then
		_vl_menu_pause_show
		[[ "$_post_rc" -ne 0 ]] && return "$_post_rc"
	fi

	return "$_create_rc"
}

# 시나리오 Delete 실행
run_scenario_delete() {
	echo -e "${GREEN}🗑️ $2 - 리소스 삭제 시작${NC}"
	echo ""
	_run_scenario "$1" "$2" "delete" "삭제 완료" "삭제 실패"
}

# 메뉴 루프
menu_loop() {
	local choice _batch_rc _env_menu_back
	while true; do
		show_menu
		while true; do
			read -rp "Select > " choice
			choice="$(_vl_menu_normalize_input "$choice")"
			choice="${choice,,}"
			if [[ "$choice" =~ ^(0|p|i|a|20|100|101|102|103|10|11|12|[1-9])$ ]]; then
				break
			fi
			echo -e "${YELLOW}⚠️ 잘못된 입력입니다. 메뉴에 표시된 번호(0, 1–12, i, a, p, 20, 100–103)를 입력해 주세요.${NC}"
			_vl_menu_reprompt_clear
		done
		echo ""
		case "$choice" in
			i)
				if declare -f run_repo_wizard >/dev/null 2>&1; then
					run_repo_wizard
				else
					echo -e "${RED}❌ Docker/Helm Push를 로드할 수 없습니다. scripts/common/pipeline/repo/repo.sh 를 확인하세요.${NC}"
					read -rp "계속하려면 Enter..." _
				fi
				;;
			p)
				if declare -f run_post_wizard >/dev/null 2>&1; then
					run_post_wizard
				else
					echo -e "${RED}❌ Post 검증을 로드할 수 없습니다. scripts/common/pipeline/post/post.sh 를 확인하세요.${NC}"
					read -rp "계속하려면 Enter..." _
				fi
				;;
			0)
				echo -e "${GREEN}🔙 제품 선택 메뉴로 돌아갑니다.${NC}"
				export SUPPRESS_CLEANUP_MESSAGE=1
				exit 0
				;;
			1 | 2 | 3 | 4 | 5 | 6 | 9 | 10 | 11)
				_vl_menu_enter_scenario "$choice"
				;;
			a)
				_vl_menu_enter_scenario abn
				;;
			7)
				scen_header "$(vl_menu_manual_scenario_label 7)"
				echo ">> warning : [시나리오 7. 대시보드 확인]은 스크립트로 수행이 불가합니다."
				echo -e "             직접 VIOLA UI 화면으로 확인해주세요\n"
				echo "             >> (INT-VLA-090) 대시보드 확인"
				echo ""
				read -rp "계속하려면 Enter를 누르세요..." _
				;;
			8)
				scen_header "$(vl_menu_manual_scenario_label 8)"
				echo ">> Information : [시나리오 8.추가 클러스터 생성 및 동작 확인]는 3.0.4버전부터 수행 가능합니다."
				echo -e "  ${YELLOW}🚧 시나리오 #8: 추가 클러스터 생성 및 동작 확인 - 준비 중입니다.${NC}"
				echo -e "\n  >> (INT-VLA-091) [추가 클러스터 생성 및 동작 확인1]신규 클러스터 생성"
				echo -e "     (INT-VLA-092) [추가 클러스터 생성 및 동작 확인2]생성된 노드 확인"
				echo -e "     (INT-VLA-093) [추가 클러스터 생성 및 동작 확인3]신규 클러스터 동작 확인- 서비스 배포"
				echo -e "     (INT-VLA-094) [추가 클러스터 생성 및 동작 확인4]서비스 동작 확인 - db 생성 및 확인"
				echo ""
				read -rp "계속하려면 Enter를 누르세요..." _
				;;
			12)
				scen_header "$(vl_menu_manual_scenario_label 12)"
				echo ">> Information : [시나리오 12. grafana 연동 확인]는 3.0.5버전부터 수행 가능합니다."
				echo -e "\n>> warning : [시나리오 12. grafana 연동 확인]은 스크립트로 수행이 불가합니다."
				echo -e "             직접 VIOLA UI 화면으로 확인해주세요 \n"
				echo "             >> (INT-VLA-121) [grafana 연동 확인1] 대시보드 grafana 연동 확인"
				echo "                (INT-VLA-122) [grafana 연동 확인2] cilium grafana 연동 확인"
				echo "                (INT-VLA-123) [grafana 연동 확인3] logs grafana 연동 확인"
				echo ""
				read -rp "계속하려면 Enter를 누르세요..." _
				;;
			20)
				_batch_rc=0
				if declare -f run_all_scenarios_create >/dev/null 2>&1; then
					run_all_scenarios_create || _batch_rc=$?
				else
					echo -e "${RED}❌ 일괄 생성을 로드할 수 없습니다. scripts/common/batch/all_scenarios_create.sh 를 확인하세요.${NC}"
					_batch_rc=1
				fi
				[[ "$_batch_rc" -eq 2 ]] && continue
				read -rp "계속하려면 Enter..." _
				;;
			100)
				echo -e "${BLUE}🔄 환경 재선택 (Auth/Bearer) 중...${NC}"
				declare -f log_execution >/dev/null 2>&1 && log_execution "환경 재선택" "Auth/Bearer 환경 재선택 수행"
				if [[ "$BEARER_MODE_ENABLED" == "true" ]] && declare -f stop_token_refresh_daemon >/dev/null 2>&1; then
					stop_token_refresh_daemon
				fi
				unset ENVIRONMENT
				if [[ -f "${__MENU_ROOT}/config/env.sh" ]]; then
					# shellcheck disable=SC1090
					source "${__MENU_ROOT}/config/env.sh"
					declare -f vl_normalize_portal_auth_env &>/dev/null && vl_normalize_portal_auth_env
				fi
				break
				;;
			101)
				env_settings_menu
				_env_menu_back=$?
				[[ "$_env_menu_back" -eq 2 ]] && continue
				;;
			102)
				echo -e "${BLUE}📋 로그 확인 중...${NC}"
				declare -f log_execution >/dev/null 2>&1 && log_execution "로그 확인" "로그 파일 확인 수행"
				if declare -f show_logs >/dev/null 2>&1; then
					show_logs
					continue
				fi
				;;
			103)
				if [[ -f "${SCENARIOS_BASE}/delete/all_scenarios_delete.sh" ]]; then
					bash "${SCENARIOS_BASE}/delete/all_scenarios_delete.sh"
				else
					echo -e "${RED}❌ ${SCENARIOS_BASE}/delete/all_scenarios_delete.sh 파일이 없습니다.${NC}"
				fi
				read -rp "계속하려면 Enter를 누르세요..." _
				;;
		esac
		echo ""
	done
}
