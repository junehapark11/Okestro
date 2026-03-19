#!/bin/bash

# 로거 공용 함수 로드 (PROJECT_ROOT 있으면 사용, 없을 때만 계산)
__MENU_THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
__MENU_ROOT="${PROJECT_ROOT:-$(cd "${__MENU_THIS_DIR}/../.." && pwd)}"
if [[ -f "${__MENU_ROOT}/scripts/common/logger.sh" ]]; then
    source "${__MENU_ROOT}/scripts/common/logger.sh"
fi

# 시나리오 스크립트 경로 (CWD 무관하게 프로젝트 루트 기준)
SCENARIOS_BASE="${__MENU_ROOT}/scripts/scenarios"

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
        6)  [[ "$mode" == "create" ]] && echo "scenario_6_create.sh scenario_6_backup_and_schedule_create" || echo "scenario_6_delete.sh scenario_6_backup_and_schedule_delete" ;;
        7)  [[ "$mode" == "create" ]] && echo "scenario_7_create.sh scenario_7_service_mesh_create"       || echo "scenario_7_delete.sh scenario_7_service_mesh_delete" ;;
        10) [[ "$mode" == "create" ]] && echo "scenario_10_create.sh scenario_10_mariadb_helm_create"     || echo "scenario_10_delete.sh scenario_10_mariadb_helm_delete" ;;
        11) [[ "$mode" == "create" ]] && echo "scenario_11_create.sh scenario_11_gpu_pod_load_create"    || echo "scenario_11_delete.sh scenario_11_gpu_pod_load_delete" ;;
        *)  echo "" ;;
    esac
}

# 시나리오/메뉴 UI 함수 모음

show_menu() {
	clear
	echo -e "${CYAN}==================================================================================================${NC} \n"
	echo -e "💎 K8S API Automation Test\n" 
	echo -e "${CYAN}==================================================================================================${NC} \n"
	
	echo -e "🌍 [Current Status Information]\n"
    echo -e "   ▪ Environment: ${LIGHT_MAGENTA}$ENVIRONMENT${NC}"
    echo -e "   ▪ Domain: ${LIGHT_MAGENTA}$DOMAIN${NC}"
    echo -e "   ▪ Namespace: ${LIGHT_MAGENTA}$NAMESPACE${NC}\n"

	echo -e "----------------------------------------------------------------------------------------------------\n"
	echo -e "⚙️ [Get Ready for K8S API Automation Test] \n"
	echo "  ➤ 시나리오 수행 전, Biz-Cluster에서 검증을 위한 docker/helm 이미지를 Harbor에 Push 해주세요."
	echo -e "     → scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh, scripts/biz-cluster-script/harbor-image-push/helm-push.sh\n"
	echo -e "----------------------------------------------------------------------------------------------------\n"

	show_admin_tools
	
	show_test_scenarios
}

show_admin_tools() {
    echo -e "🧰 [Admin Tools]\n"
    echo "   100) 🔄 환경 재선택 (Auth/Bearer) - 환경 재선택 시, 환경설정 수정 및 변경이 필요합니다. (메뉴 102 선택)"
    echo "   101) 📋 로그 확인"
    echo "   102) 환경 설정 변경"
    echo "   0) 🔙 제품 선택으로 돌아가기"
    echo ""
}

show_test_scenarios() {
	echo -e "🧪 [Test Scenarios]\n"
    echo "   1)  시나리오 1: 기본 리소스 생성 및 배포 자동화"
    echo "   2)  시나리오 2: 배치 잡 및 스케줄"
    echo "   3)  시나리오 3: 네트워크 검증"
    echo "   4)  시나리오 4: HPA 기반 오토스케일링 검증"
    echo "   5)  시나리오 5: VPA 기반 오토스케일링 검증"
    echo "   6)  시나리오 6: 리소스 백업 시나리오"
    echo "   7)  시나리오 7: 서비스 메시 구성 및 연결 확인"
    echo "   8)  시나리오 8: 대시보드 확인"
    echo "   9)  시나리오 9: 추가 클러스터 생성 및 동작 확인"
    echo "   10) 시나리오 10: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백"
    echo -e "   11) 시나리오 11: GPU 사용하는 Pod 부하 확인 "
	echo -e "   12) 시나리오 12: nfs csi 기반  MariaDB 서비스 배포 및 버전 업그레이드·롤백 "
	echo -e "   13) 시나리오 13: grafana 연동 확인 \n"
    echo -e "   50) 잔여 리소스 전체 삭제 (전체 시나리오 대상) \n"
    echo -e "----------------------------------------------------------------------------------------------------"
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
	echo -e "${CYAN}==================================================================================================${NC}"
	echo -e "💎 K8S API Automation Test\n" 
	echo -e "${YELLOW} ➤  ${scenario_name} ${NC} \n"
	echo -e "   ▪ Environment: $ENVIRONMENT"
	echo -e "   ▪ Domain: $DOMAIN\n"
	echo -e "${CYAN}==================================================================================================${NC}\n"
}
select_scenario_action() {
	local scenario_number="$1"
	local scenario_name="$2"

	echo -e "실행할 작업을 선택해주세요:\n"
	echo "🚀 1)  리소스 생성 (Create)"
	echo "🗑️ 2)  리소스 삭제 (Delete)"
	echo -e "🔙 0)  뒤로가기 \n"
	echo -e "----------------------------------------------------------------------------------------------------\n"

	read -rp "➜ 선택 > " action_choice
	echo ""

	case "$action_choice" in
		1) run_scenario_create "$scenario_number" "$scenario_name" ;;
		2) run_scenario_delete "$scenario_number" "$scenario_name" ;;
		0) clear; show_menu; return 0 ;;
		*) echo -e "${RED}❌ 잘못된 선택입니다.${NC}" ;;
	esac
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
		echo ""
		echo -e "${BLUE}계속하려면 Enter를 누르세요...${NC}"; read -r; clear; show_menu
		return 1
	fi
	local script_name="${pair%% *}"
	local func_name="${pair#* }"
	local script_path="${SCENARIOS_BASE}/${script_name}"

	if [[ ! -f "$script_path" ]]; then
		echo -e "${RED}❌ $script_name 없음 (경로: $script_path)${NC}"
		echo ""
		echo -e "${BLUE}계속하려면 Enter를 누르세요...${NC}"; read -r; clear; show_menu
		return 1
	fi
	source "$script_path" 2>/dev/null || { echo -e "${RED}❌ $script_name 로드 실패${NC}"; echo ""; echo -e "${BLUE}계속하려면 Enter를 누르세요...${NC}"; read -r; clear; show_menu; return 1; }
	if "$func_name"; then
		echo -e "${GREEN}✅ 시나리오 #${scenario_number} $verb_ok${NC}"
	else
		echo -e "${RED}❌ 시나리오 #${scenario_number} $verb_fail${NC}"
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

run_scenario_1() { select_scenario_action "1" "시나리오 #1: 기본 리소스 생성 및 배포 자동화"; }
run_scenario_2() { select_scenario_action "2" "시나리오 #2: 배치 잡 및 스케줄 자동화"; }
run_scenario_3() { select_scenario_action "3" "시나리오 #3: 네트워킹 및 서비스 자동화"; }
run_scenario_4() { select_scenario_action "4" "시나리오 #4: HPA 기반 오토스케일링 검증 자동화"; }
run_scenario_5() { select_scenario_action "5" "시나리오 #5: VPA 기반 오토스케일링 검증 자동화"; }
run_scenario_6() { select_scenario_action "6" "시나리오 #6: 리소스 백업 시나리오"; }
run_scenario_7() { select_scenario_action "7" "시나리오 #7: 서비스 메시 구성 및 연결 확인"; }
run_scenario_10() { select_scenario_action "10" "시나리오 #10: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백"; }
run_scenario_11() { select_scenario_action "11" "시나리오 #11: GPU 사용하는 Pod 부하 확인"; }


menu_loop() {
	while true; do
		show_menu
		read -rp "선택 > " choice
		echo ""
		case "$choice" in
			1) scen_header "시나리오 #1: 기본 리소스 생성 및 배포 자동화"
			   select_scenario_action "1" "시나리오 #1: 기본 리소스 생성 및 배포 자동화" ;;
			2) scen_header "시나리오 #2: 배치 잡 및 스케줄"
			   select_scenario_action "2" "시나리오 #2: 배치 잡 및 스케줄" ;;
			3) scen_header "시나리오 #3: 네트워킹 및 서비스 자동화"
			   select_scenario_action "3" "시나리오 #3: 네트워킹 및 서비스 자동화" ;;
		    4) scen_header "시나리오 #4: HPA 기반 오토스케일링 검증"
			   select_scenario_action "4" "시나리오 #4: HPA 기반 오토스케일링 검증" ;;
			5) scen_header "시나리오 #5: VPA 기반 오토스케일링 검증"
			   select_scenario_action "5" "시나리오 #5: VPA 기반 오토스케일링 검증" ;;
			6) scen_header "시나리오 #6: 리소스 백업 시나리오"
			   select_scenario_action "6" "시나리오 #6: 리소스 백업 시나리오" ;;
			7) scen_header "시나리오 #7: 서비스 메시 구성 및 연결 확인"
			   select_scenario_action "7" "시나리오 #7: 서비스 메시 구성 및 연결 확인" ;;
			8)
                scen_header "시나리오 #8: 대시보드 확인"
                echo ">> warning : [시나리오 8. 대시보드 확인]은 스크립트로 수행이 불가합니다."
                echo -e "             직접 VIOLA UI 화면으로 확인해주세요\n"
				echo "             >> (INT-VLA-090) 대시보드 확인"
                echo ""
				read -rp "계속하려면 Enter를 누르세요..." _
				;;
			9)
				scen_header "시나리오 #9: 추가 클러스터 생성 및 동작 확인"
                echo ">> Information : [시나리오 9.추가 클러스터 생성 및 동작 확인]는 3.0.4버전부터 수행 가능합니다."
				echo -e "  ${YELLOW}🚧 시나리오 #9: 추가 클러스터 생성 및 동작 확인 - 준비 중입니다.${NC}"
				echo -e "\n  >> (INT-VLA-091) [추가 클러스터 생성 및 동작 확인1]신규 클러스터 생성"
				echo -e "     (INT-VLA-092) [추가 클러스터 생성 및 동작 확인2]생성된 노드 확인"
				echo -e "     (INT-VLA-093) [추가 클러스터 생성 및 동작 확인3]신규 클러스터 동작 확인- 서비스 배포"
				echo -e "     (INT-VLA-094) [추가 클러스터 생성 및 동작 확인4]서비스 동작 확인 - db 생성 및 확인"
				echo "" 
				read -rp "계속하려면 Enter를 누르세요..." _ ;;
			10) scen_header "시나리오 #10: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백"
			   select_scenario_action "10" "시나리오 #10: Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백" ;;
			11)
				scen_header "시나리오 #11: GPU 사용하는 Pod 부하 확인"
			 	echo ">> Information : [시나리오 11. GPU 사용하는 Pod 부하 확인]은 GPU 관련 daemonset과 pod 목록을 단순 조회(Get api)하는 자동화로 이루어져 있습니다."
				echo -e "	상세 TC 수행이 필요한 경우, 수동 TC로 수행해주세요(5초 대기중...)\n"
				echo -e "    >> (INT-VLA-106) [gpu 사용하는 pod 부하 확인1] gpu cluster에 namespace 생성"
				echo -e "       (INT-VLA-107) [gpu 사용하는 pod 부하 확인2] gpu 리소스 확인"
				echo -e "       (INT-VLA-108) [gpu 사용하는 pod 부하 확인3] gpu 사용하는 pod 생성"
				echo -e "       (INT-VLA-109) [gpu 사용하는 pod 부하 확인4] gpu 사용량 부하"
				echo -e "       (INT-VLA-110) [gpu 사용하는 pod 부하 확인5] 부하 후, graph 확인1"
				echo -e "       (INT-VLA-111) [gpu 사용하는 pod 부하 확인6] 부하 후, graph 확인2"
				echo -e "       (INT-VLA-112) [gpu 사용하는 pod 부하 확인7] 부하 후, graph 확인3 \n"
				sleep 5
				select_scenario_action "11" "시나리오 #11: GPU 사용하는 Pod 부하 확인"
				;;
			12)
				scen_header "시나리오 #12: nfs csi 기반  MariaDB 서비스 배포 및 버전 업그레이드·롤백"
				echo ">> Information : [시나리오 12. nfs csi 기반  MariaDB 서비스 배포 및 버전 업그레이드·롤백]는 3.0.4버전부터 수행 가능합니다."
				echo -e "  ${YELLOW}🚧 시나리오 #12: nfs csi 기반  MariaDB 서비스 배포 및 버전 업그레이드·롤백 - 준비 중입니다.${NC} \n"
				echo -e "  >> (INT-VLA-113) [nfs csi 기반  MariaDB 서비스 배포 및 버전 업그레이드·롤백1] nfs csi 기반  MariaDB 서비스 배포"
				echo -e "     (INT-VLA-114) [nfs csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 2] Mariadb를 위한 secret 생성 "
				echo -e "     (INT-VLA-115) [nfs csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 3] nfs storageclass 생성"
				echo -e "     (INT-VLA-116) [nfs csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 4] MariaDB(bitnami-mariadb_11.8.2-debian-12-r5) StatefulSet 배포 및 초기 접속 검증1 - service 생성"
				echo -e "     (INT-VLA-117) [nfs csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 5] MariaDB(lts-ubi9) StatefulSet 배포 및 초기 접속 검증2 - statefulset 생성"
				echo -e "     (INT-VLA-118) [nfs csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] 데이터 지속성(PVC Persistency) 검증"
				echo -e "     (INT-VLA-119) [nfs csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 7] MariaDB 이미지 업그레이드"
				echo -e "     (INT-VLA-120) [nfs csi 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 8] MariaDB 이미지 원복"
				echo "" 
				read -rp "계속하려면 Enter를 누르세요..." _ 
				;;
			13)
				scen_header "시나리오 #13: grafana 연동 확인"
				echo ">> Information : [시나리오 13. grafana 연동 확인]는 3.0.5버전부터 수행 가능합니다."
				echo -e "\n>> warning : [시나리오 13. grafana 연동 확인]은 스크립트로 수행이 불가합니다."
                echo -e "             직접 VIOLA UI 화면으로 확인해주세요 \n"
				echo "             >> (INT-VLA-121) [grafana 연동 확인1] 대시보드 grafana 연동 확인"
				echo "                (INT-VLA-122) [grafana 연동 확인2] cilium grafana 연동 확인"
				echo "                (INT-VLA-123) [grafana 연동 확인3] logs grafana 연동 확인"
                echo ""
				read -rp "계속하려면 Enter를 누르세요..." _
				;;
            50)
				clear
                echo -e "${CYAN}🗑️ 잔여 리소스 전체 삭제 스크립트 실행...${NC}\n"
                if [[ -f "${SCENARIOS_BASE}/all_scenarios_delete.sh" ]]; then
                    bash "${SCENARIOS_BASE}/all_scenarios_delete.sh"
                else
                    echo -e "${RED}❌ ${SCENARIOS_BASE}/all_scenarios_delete.sh 파일이 없습니다.${NC}"
                fi
                read -rp "계속하려면 Enter를 누르세요..." _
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
                # env.sh 파일을 다시 로드하여 TOKEN 등 설정 복원 (프로젝트 루트 기준)
                if [[ -f "${__MENU_ROOT}/config/env.sh" ]]; then
                    source "${__MENU_ROOT}/config/env.sh"
                fi
                break
                ;;
            101)
                echo -e "${BLUE}📋 로그 확인 중...${NC}"
                if declare -f log_execution >/dev/null 2>&1; then
                    log_execution "로그 확인" "로그 파일 확인 수행"
                fi
                if declare -f show_logs >/dev/null 2>&1; then
                    show_logs
                    continue
                fi
                ;;
            102)
                env_settings_menu
                ;; 
            0) 
			echo -e "${GREEN}🔙 제품 선택 메뉴로 돌아갑니다.${NC}"
			export SUPPRESS_CLEANUP_MESSAGE=1
			exit 0 ;;
            *) 
			echo -e "${RED}❌ 잘못된 선택입니다.${NC}" ;;
        esac
        echo ""
    done
}