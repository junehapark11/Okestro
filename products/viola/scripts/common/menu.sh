#!/bin/bash

# 로거 공용 함수 로드 (PROJECT_ROOT 있으면 사용, 없을 때만 계산)
__MENU_THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
__MENU_ROOT="${PROJECT_ROOT:-$(cd "${__MENU_THIS_DIR}/../.." && pwd)}"
__MENU_LIB="$(cd "${__MENU_ROOT}/../../lib" 2>/dev/null && pwd)"
if [[ -n "$__MENU_LIB" && -f "${__MENU_LIB}/logger.sh" ]]; then
    source "${__MENU_LIB}/logger.sh"
fi
unset __MENU_LIB

# 시나리오 스크립트 경로 (절대경로 고정, CWD/심볼릭 링크 혼선 방지)
if [[ -d "${__MENU_ROOT}/scripts/scenarios" ]]; then
	SCENARIOS_BASE="$(cd "${__MENU_ROOT}/scripts/scenarios" && pwd)"
else
	SCENARIOS_BASE="${__MENU_ROOT}/scripts/scenarios"
fi

# shellcheck disable=SC2034
VL_MENU_MANUAL_SCENARIOS=(7 8 12)
VL_MENU_BOX_INNER_WIDTH=62
VL_MENU_BOX_INDENT='      '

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

vl_menu_box_repeat_char() {
	local _count="$1" _ch="${2:-─}" _i _out=""
	for ((_i = 0; _i < _count; _i++)); do
		_out+="${_ch}"
	done
	printf '%s' "$_out"
}

vl_menu_box_top() {
	local _title="$1"
	local _head _hw _dash
	_head="─ ${_title} ─"
	_hw="$(vl_menu_display_width "$_head")"
	_dash=$((VL_MENU_BOX_INNER_WIDTH - _hw))
	((_dash < 0)) && _dash=0
	printf '%s┌%s' "$VL_MENU_BOX_INDENT" "$_head"
	vl_menu_box_repeat_char "$_dash"
	printf '┐\n'
}

vl_menu_box_bottom() {
	printf '%s└' "$VL_MENU_BOX_INDENT"
	vl_menu_box_repeat_char "$VL_MENU_BOX_INNER_WIDTH"
	printf '┘\n'
}

vl_menu_box_content() {
	local _content="$1"
	local _cw _pad
	_cw="$(vl_menu_display_width "$_content")"
	_pad=$((VL_MENU_BOX_INNER_WIDTH - _cw - 1))
	((_pad < 0)) && _pad=0
	printf '%s│ %s' "$VL_MENU_BOX_INDENT" "$_content"
	vl_menu_box_repeat_char "$_pad" ' '
	printf '│\n'
}

vl_menu_manual_scenario_label() {
	case "$1" in
		7) echo "S07: 대시보드 확인" ;;
		8) echo "S08: 추가 클러스터 생성 및 검증" ;;
		12) echo "S12: Grafana 연동 확인" ;;
		*) echo "S${1}: (알 수 없음)" ;;
	esac
}

vl_menu_print_manual_scenarios_list_block() {
	local _n
	for _n in "${VL_MENU_MANUAL_SCENARIOS[@]}"; do
		vl_menu_box_content "$(vl_menu_manual_scenario_label "$_n")"
	done
}

vl_menu_print_manual_scenarios_notice() {
	echo -e " ${YELLOW:-}⚠️  수동 확인 필요${NC:-} ${LIGHT_GRAY:-}(UI 확인 · 개별 수행 시나리오)${NC:-}"
	vl_menu_box_top "수동 수행 시나리오"
	vl_menu_print_manual_scenarios_list_block
	vl_menu_box_bottom
}

# 시나리오 번호·모드(create|delete) → 스크립트파일명 함수명 (공백 구분)
get_scenario_script_and_func() {
    local num="$1"
    local mode="$2"
    case "$num" in
        1)  [[ "$mode" == "create" ]] && echo "scenario_1_create.sh scenario_1_basic_resources_create"   || echo "scenario_1_delete.sh scenario_1_delete_resources" ;;
        2)  [[ "$mode" == "create" ]] && echo "scenario_2_create.sh scenario_2_batch_jobs_create"         || echo "scenario_2_delete.sh scenario_2_batch_jobs_delete" ;;
        3)  [[ "$mode" == "create" ]] && echo "scenario_3_create.sh scenario_3_network_resources_create" || echo "scenario_3_delete.sh scenario_3_network_resources_delete" ;;
        4)  [[ "$mode" == "create" ]] && echo "scenario_4_create.sh scenario_4_autoscaling_create"         || echo "scenario_4_delete.sh scenario_4_autoscaling_delete" ;;
        5)  [[ "$mode" == "create" ]] && echo "scenario_5_create.sh scenario_5_vpa_autoscaling_create"   || echo "scenario_5_delete.sh scenario_5_vpa_autoscaling_delete" ;;
        6)  [[ "$mode" == "create" ]] && echo "scenario_6_create.sh scenario_6_service_mesh_create"       || echo "scenario_6_delete.sh scenario_6_service_mesh_delete" ;;
        9)  [[ "$mode" == "create" ]] && echo "scenario_9_create.sh scenario_9_mariadb_helm_create"     || echo "scenario_9_delete.sh scenario_9_mariadb_helm_delete" ;;
        10) [[ "$mode" == "create" ]] && echo "scenario_10_create.sh scenario_10_gpu_pod_load_create"    || echo "scenario_10_delete.sh scenario_10_gpu_pod_load_delete" ;;
        11) [[ "$mode" == "create" ]] && echo "scenario_11_create.sh scenario_11_csi_mariadb_create"      || echo "scenario_11_delete.sh scenario_11_csi_mariadb_delete" ;;
		abn) [[ "$mode" == "create" ]] && echo "scenario_abn_create.sh scenario_90_abnormal_dataset_create" || echo "scenario_abn_delete.sh scenario_90_abnormal_dataset_delete" ;;
        *)  echo "" ;;
    esac
}

# 시나리오/메뉴 UI 함수 모음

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
		# 조회 실패 + 토큰 모드면 ensure_valid_token(갱신→실패 시 재발급) 후 1회 재조회 (콘트라베이스 cb_main 동일)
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
	printf '%s' "$v"
}

show_menu() {
	clear
	if declare -f print_header &>/dev/null 2>&1; then
		print_header
	fi
	local _vl_sv
	_vl_sv="$(_vl_fetch_solution_version_string)"
	echo -e "📍 제품: VIOLA ｜ 환경: $(ui_auth_context_label) ｜ 메인 메뉴"
	echo ""
	echo "📌 테스트 환경 정보"
	# 라벨 ASCII + printf %-11s
	printf '  • %-11s : ' "VERSION"
	echo -e "${PURPLE}${_vl_sv}${NC}"
	printf '  • %-11s : ' "DOMAIN"
	echo -e "${PURPLE}${DOMAIN:-}${NC}"
	printf '  • %-11s : ' "NAMESPACE"
	echo -e "${PURPLE}${NAMESPACE:-}${NC}"
	echo ""
	echo -e "⚙️ [수행 방법]\n"
	echo "      1) Deploy 서버: 테스트 tool·검증 이미지(tar/zip) 반입"
	echo "      2) ./run.sh ➜ VIOLA ➜ 인증 방식 선택 ➜ 환경 설정 (Domain, Namespace 등)"
	echo "      3) ${CYAN}[p]${NC} 통합 파이프라인 ➜ 1) Docker, Helm 이미지 ➜ Harbor push"
	echo -e "      4) 시나리오 Create ➜  ${CYAN}[p]${NC} 통합 파이프라인 ➜ 2) API Post 검증 ➜ Delete\n"
	echo -e "     ℹ️ ${CYAN}[b]${NC} 시나리오 별 전체 일괄 실행 ➜ 4번(create→post→delete) 연속 수행 가능\n"
	ui_divider thin
	echo ""
	echo ""
	show_test_scenarios
	show_batch_execution
	show_admin_tools
	show_back_navigation
}

show_admin_tools() {
	echo "🛠️ 관리자 메뉴"
	echo -e " ${CYAN}[100]${NC} 🔄 환경 재선택 (Auth / Bearer)"
	echo -e " ${CYAN}[101]${NC} ⚙️ 환경 설정 변경"
	echo -e " ${CYAN}[102]${NC} 📋 로그 조회"
	echo -e " ${CYAN}[103]${NC} 🧹 잔여 리소스 전체 삭제"
	echo ""
}

show_test_scenarios() {
	echo "📝 테스트 시나리오"
	echo ""
	vl_menu_print_manual_scenarios_notice
	echo ""
	echo -e " ${CYAN}[p]${NC}  🔗 통합 파이프라인 - Docker·Helm 이미지 push & 시나리오 실행 후 Post 검증"
	echo ""
	echo -e " ${CYAN}[1]${NC}  S01: 기본 리소스 생성·배포 및 스케줄 백업/복원"
	echo -e " ${CYAN}[2]${NC}  S02: 배치 작업 및 스케줄"
	echo -e " ${CYAN}[3]${NC}  S03: 네트워크 검증"
	echo -e " ${CYAN}[4]${NC}  S04: HPA 오토스케일링"
	echo -e " ${CYAN}[5]${NC}  S05: VPA 오토스케일링"
	echo -e " ${CYAN}[6]${NC}  S06: 서비스 메시 구성"
	echo -e " ${CYAN}[9]${NC}  S09: Helm 기반 MariaDB 배포/업그레이드/롤백"
	echo -e " ${CYAN}[10]${NC} S10: GPU Pod 부하 테스트"
	echo -e " ${CYAN}[11]${NC} S11: 고객사 CSI 기반 MariaDB 배포/업그레이드/롤백"
	echo ""
	echo -e " ${CYAN}[abn]${NC} 비정상 dataset TC"
	echo ""
}

show_batch_execution() {
	echo "🚀 일괄 실행"
	echo -e " ${CYAN}[b]${NC} 시나리오 별 전체 일괄 실행 - create → post → delete"
	echo ""
}

show_back_navigation() {
	echo "🔙 이동"
	echo -e " ${CYAN}[0]${NC} 제품 선택으로 나가기"
	echo ""
}

go_back() {
	echo -e "${BLUE}🔙 이전 메뉴로 돌아갑니다...${NC}"
	echo ""
	return 0
}
scen_header() {
	local scenario_name="${1:-}"
	clear
	if declare -f print_header &>/dev/null 2>&1; then
		print_header
	fi
	echo -e "📍 제품: VIOLA ｜ 환경: $(ui_auth_context_label) ｜ 시나리오 실행"
	echo ""
	echo "📌 테스트 환경 정보"
	echo "  • DOMAIN      : ${DOMAIN:-}"
	echo "  • NAMESPACE   : ${NAMESPACE:-}"
	echo ""
	echo -e "🎯 선택한 시나리오:"
	echo -e "  ${PURPLE}${scenario_name:-?}${NC}"
	echo ""
}
select_scenario_action() {
	local scenario_number="$1"
	local scenario_name="$2"
	local action_choice

	while true; do
		ui_divider thin
		echo "👉 실행할 작업을 선택해주세요."
		ui_divider thin
		echo -e " ${CYAN}[1]${NC} 리소스 생성 (Create)"
		echo -e " ${CYAN}[2]${NC} 리소스 삭제 (Delete)"
		echo ""
		echo -e " ${CYAN}[0]${NC} 뒤로가기"
		echo ""

		read -rp "Select> " action_choice
		echo ""
		action_choice="${action_choice//[[:space:]]/}"
		[[ "$action_choice" == "０" ]] && action_choice="0"
		[[ "$action_choice" == "１" ]] && action_choice="1"
		[[ "$action_choice" == "２" ]] && action_choice="2"
		if [[ ! "$action_choice" =~ ^[012]$ ]]; then
			echo -e "${YELLOW}⚠️ 잘못된 입력입니다. 0, 1, 2 중에서 입력해 주세요.${NC}"
			sleep 1
			continue
		fi
		case "$action_choice" in
			1)
				run_scenario_create "$scenario_number" "$scenario_name"
				break
				;;
			2)
				run_scenario_delete "$scenario_number" "$scenario_name"
				break
				;;
			0)
				clear
				show_menu
				return 0
				;;
		esac
	done
}

# 시나리오 실행 공통 (create/delete 공통 루프, 경로는 SCENARIOS_BASE 기준)
_run_scenario() {
	local scenario_number="$1"
	local scenario_name="$2"
	local mode="$3"   # create | delete
	local verb_ok="$4"   # 생성 완료 | 삭제 완료
	local verb_fail="$5" # 생성 실패 | 삭제 실패

	local pair
	pair="$(get_scenario_script_and_func "$scenario_number" "$mode")"
	if [[ -z "$pair" ]]; then
		echo -e "${RED}❌ 지원하지 않는 시나리오입니다.${NC}"
		[[ "${VIOLA_BATCH_MODE:-}" == "1" ]] && return 1
		echo ""
		echo -e "${BLUE}계속하려면 Enter를 누르세요...${NC}"; read -r; clear; show_menu
		return 1
	fi
	local script_name="${pair%% *}"
	local func_name="${pair#* }"
	# 우선 create|delete 하위 디렉터리, 없으면 기존 flat 경로 (레이아웃 혼용·동기화 지연 대비)
	local script_path="${SCENARIOS_BASE}/${mode}/${script_name}"
	if [[ ! -f "$script_path" ]]; then
		script_path="${SCENARIOS_BASE}/${script_name}"
	fi

	if [[ ! -f "$script_path" ]]; then
		echo -e "${RED}❌ $script_name 없음${NC}"
		echo "   시도한 경로:"
		echo "   - ${SCENARIOS_BASE}/${mode}/${script_name}"
		echo "   - ${SCENARIOS_BASE}/${script_name}"
		[[ "${VIOLA_BATCH_MODE:-}" == "1" ]] && return 1
		echo ""
		echo -e "${BLUE}계속하려면 Enter를 누르세요...${NC}"; read -r; clear; show_menu
		return 1
	fi
	# source 실패 시 원인 파악을 위해 stderr 숨기지 않음 (이전 2>/dev/null 제거)
	if ! source "$script_path"; then
		echo -e "${RED}❌ $script_name 로드 실패${NC}"
		echo "   사용한 경로: $script_path"
		[[ "${VIOLA_BATCH_MODE:-}" == "1" ]] && return 1
		echo ""
		echo -e "${BLUE}계속하려면 Enter를 누르세요...${NC}"; read -r; clear; show_menu
		return 1
	fi
	"$func_name"
	local _run_rc=$?
	if [[ "$_run_rc" -eq 2 ]]; then
		return 2
	elif [[ "$_run_rc" -eq 0 ]]; then
		echo -e "${GREEN}✅ 시나리오 #${scenario_number} $verb_ok${NC}"
	else
		echo -e "${RED}❌ 시나리오 #${scenario_number} $verb_fail${NC}"
	fi
	if [[ "${VIOLA_BATCH_MODE:-}" == "1" ]]; then
		return "$_run_rc"
	fi
	echo ""
	echo -e "${BLUE}계속하려면 Enter를 누르세요...${NC}"; read -r; clear; show_menu
}

run_scenario_create() {
	local scenario_number="$1"
	local scenario_name="$2"
	echo -e "${GREEN}🚀 $scenario_name - 리소스 생성 시작${NC}"
	echo ""
	_run_scenario "$scenario_number" "$scenario_name" "create" "생성 완료" "생성 실패"
}

run_scenario_delete() {
	local scenario_number="$1"
	local scenario_name="$2"
	echo -e "${GREEN}🗑️ $scenario_name - 리소스 삭제 시작${NC}"
	echo ""
	_run_scenario "$scenario_number" "$scenario_name" "delete" "삭제 완료" "삭제 실패"
}

menu_loop() {
	while true; do
		show_menu
		read -rp "Select> " choice
		echo ""
		choice="${choice//[[:space:]]/}"
		[[ "$choice" == "０" ]] && choice="0"
		[[ "$choice" == "１" ]] && choice="1"
		[[ "$choice" == "２" ]] && choice="2"
		[[ "$choice" == "３" ]] && choice="3"
		[[ "$choice" == "４" ]] && choice="4"
		[[ "$choice" == "５" ]] && choice="5"
		[[ "$choice" == "６" ]] && choice="6"
		[[ "$choice" == "７" ]] && choice="7"
		[[ "$choice" == "８" ]] && choice="8"
		[[ "$choice" == "９" ]] && choice="9"
		choice="${choice,,}"
		if [[ ! "$choice" =~ ^(0|p|abn|b|100|101|102|103|10|11|12|[1-9])$ ]]; then
			echo -e "${YELLOW}⚠️ 잘못된 입력입니다. 메뉴에 표시된 번호(0, 1–12, p, abn, b, 100–103)를 입력해 주세요.${NC}"
			sleep 1
			continue
		fi
		case "$choice" in
			p)
				if declare -f run_pipeline_wizard >/dev/null 2>&1; then
					run_pipeline_wizard
				else
					echo -e "${RED}❌ 통합 파이프라인을 로드할 수 없습니다. scripts/common/pipeline/pipeline.sh 를 확인하세요.${NC}"
					read -rp "계속하려면 Enter..." _
				fi
				;;
			0)
				echo -e "${GREEN}🔙 제품 선택 메뉴로 돌아갑니다.${NC}"
				export SUPPRESS_CLEANUP_MESSAGE=1
				exit 0
				;;
			1) scen_header "S01: 기본 리소스 생성·배포 및 스케줄 백업/복원"
			   select_scenario_action "1" "S01: 기본 리소스 생성·배포 및 스케줄 백업/복원" ;;
			2) scen_header "S02: 배치 작업 및 스케줄"
			   select_scenario_action "2" "S02: 배치 작업 및 스케줄" ;;
			3) scen_header "S03: 네트워크 검증"
			   select_scenario_action "3" "S03: 네트워크 검증" ;;
		    4) scen_header "S04: HPA 오토스케일링"
			   select_scenario_action "4" "S04: HPA 오토스케일링" ;;
			5) scen_header "S05: VPA 오토스케일링"
			   select_scenario_action "5" "S05: VPA 오토스케일링" ;;
			6) scen_header "S06: 서비스 메시 구성"
			   select_scenario_action "6" "S06: 서비스 메시 구성" ;;
			7)
                scen_header "S07: 대시보드 확인"
                echo ">> warning : [시나리오 7. 대시보드 확인]은 스크립트로 수행이 불가합니다."
                echo -e "             직접 VIOLA UI 화면으로 확인해주세요\n"
				echo "             >> (INT-VLA-090) 대시보드 확인"
                echo ""
				read -rp "계속하려면 Enter를 누르세요..." _
				;;
			8)
				scen_header "S08: 추가 클러스터 생성 및 검증"
                echo ">> Information : [시나리오 8.추가 클러스터 생성 및 동작 확인]는 3.0.4버전부터 수행 가능합니다."
				echo -e "  ${YELLOW}🚧 시나리오 #8: 추가 클러스터 생성 및 동작 확인 - 준비 중입니다.${NC}"
				echo -e "\n  >> (INT-VLA-091) [추가 클러스터 생성 및 동작 확인1]신규 클러스터 생성"
				echo -e "     (INT-VLA-092) [추가 클러스터 생성 및 동작 확인2]생성된 노드 확인"
				echo -e "     (INT-VLA-093) [추가 클러스터 생성 및 동작 확인3]신규 클러스터 동작 확인- 서비스 배포"
				echo -e "     (INT-VLA-094) [추가 클러스터 생성 및 동작 확인4]서비스 동작 확인 - db 생성 및 확인"
				echo "" 
				read -rp "계속하려면 Enter를 누르세요..." _ ;;
			9) scen_header "S09: Helm 기반 MariaDB 배포/업그레이드/롤백"
			   select_scenario_action "9" "S09: Helm 기반 MariaDB 배포/업그레이드/롤백" ;;
			10)
				scen_header "S10: GPU Pod 부하 테스트"
				select_scenario_action "10" "S10: GPU Pod 부하 테스트"
				;;
			11)
				scen_header "S11: 고객사 CSI 기반 MariaDB 배포/업그레이드/롤백"
				select_scenario_action "11" "S11: 고객사 CSI 기반 MariaDB 배포/업그레이드/롤백"
				;;
			12)
				scen_header "S12: Grafana 연동 확인"
				echo ">> Information : [시나리오 12. grafana 연동 확인]는 3.0.5버전부터 수행 가능합니다."
				echo -e "\n>> warning : [시나리오 12. grafana 연동 확인]은 스크립트로 수행이 불가합니다."
                echo -e "             직접 VIOLA UI 화면으로 확인해주세요 \n"
				echo "             >> (INT-VLA-121) [grafana 연동 확인1] 대시보드 grafana 연동 확인"
				echo "                (INT-VLA-122) [grafana 연동 확인2] cilium grafana 연동 확인"
				echo "                (INT-VLA-123) [grafana 연동 확인3] logs grafana 연동 확인"
                echo ""
				read -rp "계속하려면 Enter를 누르세요..." _
				;;
			abn)
                scen_header "비정상 dataset TC"
                select_scenario_action "abn" "비정상 dataset TC" ;;
			b)
				local _batch_rc=0
				if declare -f run_all_scenarios_create >/dev/null 2>&1; then
					run_all_scenarios_create || _batch_rc=$?
				else
					echo -e "${RED}❌ 일괄 생성을 로드할 수 없습니다. scripts/common/batch/all_scenarios_create.sh 를 확인하세요.${NC}"
					_batch_rc=1
				fi
				if [[ "$_batch_rc" -eq 2 ]]; then
					continue
				fi
				read -rp "계속하려면 Enter..." _
				;;
            100)
                echo -e "${BLUE}🔄 환경 재선택 (Auth/Bearer) 중...${NC}"
                if declare -f log_execution >/dev/null 2>&1; then
                    log_execution "환경 재선택" "Auth/Bearer 환경 재선택 수행"
                fi
                if [[ "$BEARER_MODE_ENABLED" == "true" ]] && declare -f stop_token_refresh_daemon >/dev/null 2>&1; then
                    stop_token_refresh_daemon
                fi
                unset ENVIRONMENT
                # env.sh 재로드 후 구 TOKEN → AUTH_COOKIE 승격
                if [[ -f "${__MENU_ROOT}/config/env.sh" ]]; then
                    source "${__MENU_ROOT}/config/env.sh"
                    declare -f vl_normalize_portal_auth_env &>/dev/null && vl_normalize_portal_auth_env
                fi
                break
                ;;
            101)
                env_settings_menu
                local _env_menu_back=$?
                [[ "$_env_menu_back" -eq 2 ]] && continue
                ;;
            102)
                echo -e "${BLUE}📋 로그 확인 중...${NC}"
                if declare -f log_execution >/dev/null 2>&1; then
                    log_execution "로그 확인" "로그 파일 확인 수행"
                fi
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