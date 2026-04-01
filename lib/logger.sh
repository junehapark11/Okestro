#!/bin/bash
# =============================================================================
# K8s API 자동화 - 로깅 시스템
# =============================================================================

# 스크립트 디렉토리 찾기 (전역 SCRIPT_DIR 오염 방지)
LOGGER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# lib/logger.sh 기준: 호출측에서 보통 PROJECT_ROOT(products/viola)가 이미 export 됨
if [[ -z "${PROJECT_ROOT:-}" ]]; then
    _LOGGER_REPO="$(cd "${LOGGER_DIR}/.." && pwd)"
    if [[ -d "${_LOGGER_REPO}/products/viola" ]]; then
        PROJECT_ROOT="$(cd "${_LOGGER_REPO}/products/viola" && pwd)"
    fi
    unset _LOGGER_REPO
fi
# automation-unified/logs (viola 기준 ../../logs, PROJECT_ROOT 없으면 repo 루트 기준 ./logs)
if [[ -n "${PROJECT_ROOT:-}" ]]; then
    LOG_ROOT="${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}"
else
    LOG_ROOT="${LOG_ROOT:-$(cd "${LOGGER_DIR}/.." 2>/dev/null && pwd)/logs}"
fi

# 전역 변수로 로그 파일 경로 저장
CURRENT_LOG_FILE=""

# ui.sh: print_header / ui_divider (로그 확인 화면과 동일한 상단 배너)
_logger_ensure_ui() {
    if declare -f print_header >/dev/null 2>&1 && declare -f ui_divider >/dev/null 2>&1; then
        return 0
    fi
    if [[ -f "${LOGGER_DIR}/ui.sh" ]]; then
        # shellcheck source=/dev/null
        source "${LOGGER_DIR}/ui.sh"
    fi
}

_logger_target_product_label() {
    case "${UI_TARGET_PRODUCT:-}" in
        CONTRABASS) echo "CONTRABASS" ;;
        VIOLA)      echo "VIOLA" ;;
        CEPH)       echo "Ceph SDS+" ;;
        "")
            case "${LOG_VIEW_PRODUCT:-viola}" in
                viola) echo "VIOLA" ;;
                contrabass) echo "CONTRABASS" ;;
                ceph) echo "Ceph SDS+" ;;
                *) echo "${LOG_VIEW_PRODUCT:-viola}" ;;
            esac
            ;;
        *) echo "${UI_TARGET_PRODUCT}" ;;
    esac
}

# Contrabass main 과 유사한 📌 블록 (설정된 변수만 출력)
_logger_print_env_snapshot_if_any() {
    _logger_ensure_ui
    local printed=false
    echo ""
    echo "📌 현재 환경"
    if [[ "${UI_TARGET_PRODUCT:-}" == "VIOLA" ]] || [[ "${LOG_VIEW_PRODUCT:-viola}" == "viola" ]]; then
        if [[ -n "${DOMAIN:-}" ]]; then
            printf '  • %-12s : ' "DOMAIN"
            echo -e "${PURPLE}${DOMAIN}${NC}"
            printed=true
        fi
        if [[ -n "${NAMESPACE:-}" ]]; then
            printf '  • %-12s : ' "NAMESPACE"
            echo -e "${PURPLE}${NAMESPACE}${NC}"
            printed=true
        fi
    elif [[ "${UI_TARGET_PRODUCT:-}" == "CONTRABASS" ]] || [[ "${LOG_VIEW_PRODUCT:-}" == "contrabass" ]]; then
        if [[ -n "${DOMAIN:-}" ]]; then
            printf '  • %-12s : ' "DOMAIN"
            echo -e "${PURPLE}${DOMAIN}${NC}"
            printed=true
        fi
        if [[ -n "${PROJECT_ID:-}" ]]; then
            printf '  • %-12s : ' "PROJECT_ID"
            echo -e "${PURPLE}${PROJECT_ID}${NC}"
            printed=true
        fi
    elif [[ "${UI_TARGET_PRODUCT:-}" == "CEPH" ]] || [[ "${LOG_VIEW_PRODUCT:-}" == "ceph" ]]; then
        if [[ -n "${CEPH_DOMAIN:-}" ]]; then
            printf '  • %-16s : ' "CEPH_DOMAIN"
            echo -e "${PURPLE}${CEPH_DOMAIN}${NC}"
            printed=true
        fi
        if [[ -n "${CEPH_PROVIDER_ID:-${PROVIDER_ID:-}}" ]]; then
            printf '  • %-16s : ' "CEPH_PROVIDER_ID"
            echo -e "${PURPLE}${CEPH_PROVIDER_ID:-${PROVIDER_ID:-}}${NC}"
            printed=true
        fi
    fi
    if [[ "$printed" != "true" ]]; then
        echo -e "  ${LIGHT_GRAY}(표시할 환경 변수가 없습니다.)${NC}"
    fi
    echo ""
}

# print_header 가 제품 기본 ▸ 줄을 쓰도록, 임시 UI_SUB_HEADER(서브메뉴 제목 등)는 잠깐 치웠다가 복구
_logger_print_header_product_default() {
    _logger_ensure_ui
    if [[ -n "${UI_SUB_HEADER+x}" ]]; then
        local _lh_save_sub="$UI_SUB_HEADER"
        unset UI_SUB_HEADER
        print_header
        export UI_SUB_HEADER="$_lh_save_sub"
    else
        print_header
    fi
}

# 상단 배너 + 📍 + 📌 + 로그 요약·메뉴 (제품 메인과 동일 헤더)
_logger_paint_log_main_screen() {
    local create_dir="$1"
    local delete_dir="$2"
    local show_choice="${3:-}"
    _logger_ensure_ui
    _logger_print_header_product_default
    echo -e "📍 제품: $(_logger_target_product_label) | 로그 확인"
    _logger_print_env_snapshot_if_any
    _print_log_menu_body "$create_dir" "$delete_dir" "$show_choice"
}

# =============================================================================
# 로깅 시스템 초기화
# =============================================================================

# 로그 파일 초기화 및 출력 리다이렉션 설정
init_logging() {
    local requested_log_file="$1"
    local scenario_name="$2"

    # 요청된 경로를 프로젝트 루트 기준 절대경로로 변환
    local resolved_log_file=""
    if [[ -z "$requested_log_file" ]]; then
        case "${LOG_VIEW_PRODUCT:-viola}" in
            viola) resolved_log_file="${LOG_ROOT}/viola/run_${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}.log" ;;
            contrabass|ceph) resolved_log_file="${LOG_ROOT}/${LOG_VIEW_PRODUCT}/create/run_${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}.log" ;;
            *) resolved_log_file="${LOG_ROOT}/${LOG_VIEW_PRODUCT}/run_${TIMESTAMP:-$(date '+%Y%m%d_%H%M%S')}.log" ;;
        esac
    elif [[ "$requested_log_file" = /* ]]; then
        resolved_log_file="$requested_log_file"
    else
        resolved_log_file="$PROJECT_ROOT/$requested_log_file"
    fi

    # 로그 디렉토리 생성 및 기본 경로 설정
    local log_dir=$(dirname "$resolved_log_file")
    mkdir -p "$log_dir"

    # 같은 초에 여러 실행될 때는 _1, _2 ... 를 붙여 새 파일을 생성
    local target_log_file="$resolved_log_file"
    if [[ -e "$target_log_file" ]]; then
        local base_name=$(basename "$requested_log_file")
        local base_stem="${base_name%.log}"
        local idx=1
        while : ; do
            local try_path="$log_dir/${base_stem}_$idx.log"
            if [[ ! -e "$try_path" ]]; then
                target_log_file="$try_path"
                break
            fi
            ((idx++))
        done
    fi

    # 전역 변수에 최종 로그 파일 경로 저장
    CURRENT_LOG_FILE="$target_log_file"

    # 헤더 또는 구분선 출력 (새 파일이면 헤더, 기존 파일이면 런 구분선)
    if [[ ! -s "$target_log_file" ]]; then
        echo "============= New Log Created ====================" >> "$target_log_file"
    else
        echo "" >> "$target_log_file"
        echo "-------------------- New Test Run --------------------" >> "$target_log_file"
    fi

    echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')" >> "$target_log_file"
    echo "Scenario: $scenario_name" >> "$target_log_file"
    echo "" >> "$target_log_file"

    # 원래 stdout을 백업하고 로그 파일로 리다이렉션
    exec 3>&1
    exec 1> >(tee -a "$target_log_file" >&3) 2>&1
}

# 로깅 종료 (원래 stdout 복원)
end_logging() {
    # tee 프로세스가 flush될 시간 확보 (Mac 호환성)
    sleep 0.1
    
    # 원래 stdout으로 복원
    exec 1>&3 3>&-
    
    # 로그 파일에서 ANSI 제어 시퀀스 제거 (색상/화면제어 포함)
    if [[ -n "$CURRENT_LOG_FILE" && -f "$CURRENT_LOG_FILE" ]]; then
        # 임시 파일 생성
        local temp_file=$(mktemp)
        # ANSI CSI/OSC/CR 등의 제어 시퀀스 제거
        #  - 색상 코드: ESC[[..]m
        #  - 화면 제어: ESC[[..][A-Za-z]  (H, J, K 등 포함)
        #  - OSC: ESC] ... (BEL or ST)  및 캐리지리턴 제거
        # LC_ALL=C로 설정하여 UTF-8 멀티바이트 문자(한글, 이모지) 처리 시 에러 방지 (Mac BSD sed 호환)
        LC_ALL=C sed -E \
            -e 's/\x1b\[[0-9;]*m//g' \
            -e 's/\x1b\[[0-9;?]*[A-Za-z]//g' \
            -e 's/\x1b\][^\a]*(\a|\x1b\\)//g' \
            -e 's/\r//g' \
            "$CURRENT_LOG_FILE" > "$temp_file" 2>/dev/null
        # 원본 파일 교체
        if [[ -s "$temp_file" ]]; then
            mv "$temp_file" "$CURRENT_LOG_FILE"
        else
            # sed 실패 시 원본 유지
            rm -f "$temp_file"
        fi
    fi
} 

# =============================================================================
# 공용 실행 감사 로그 기록 함수
# =============================================================================

# 프로젝트 루트 기준 경로 해석
_logger_resolve_dir() {
    local d="$1"
    if [[ -z "$d" ]]; then
        echo "${LOG_ROOT}/${LOG_VIEW_PRODUCT:-viola}"
    elif [[ "$d" = /* ]]; then
        echo "$d"
    else
        echo "$PROJECT_ROOT/$d"
    fi
}

log_execution() {
    local action="$1"
    local description="$2"
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    
    # 실행 감사 로그 비활성화 옵션 (env에서 ENABLE_EXECUTION_AUDIT_LOG=true 일 때만 기록)
    if [[ "$ENABLE_EXECUTION_AUDIT_LOG" != "true" ]]; then
        return 0
    fi

    # 로그 디렉토리 확인/생성
    local resolved_log_dir
    resolved_log_dir=$(_logger_resolve_dir "$LOG_DIR")
    if [[ ! -d "$resolved_log_dir" ]]; then
        mkdir -p "$resolved_log_dir"
    fi
    
    # execution.log 파일에 로그 기록 (누적)
    echo "" >> "$resolved_log_dir/execution.log"
    echo "=== $action ===" >> "$resolved_log_dir/execution.log"
    echo "시간: $timestamp" >> "$resolved_log_dir/execution.log"
    echo "설명: $description" >> "$resolved_log_dir/execution.log"
    echo "환경: $ENVIRONMENT" >> "$resolved_log_dir/execution.log"
    echo "DOMAIN: $DOMAIN" >> "$resolved_log_dir/execution.log"
    echo "NAMESPACE: $NAMESPACE" >> "$resolved_log_dir/execution.log"
    echo "----------------------------------------" >> "$resolved_log_dir/execution.log"
}

# =============================================================================
# 로그 확인 UI 
# =============================================================================

# Enter만 입력될 때까지 대기 (다른 키 입력 시 "잘못 누르셨습니다" 안내)
_wait_enter_to_continue() {
    local line
    while true; do
        read -r -p "계속하려면 Enter를 누르세요... " line
        if [[ -z "$line" ]]; then
            return 0
        fi
        echo -e "${YELLOW}잘못 누르셨습니다. 계속하시려면 Enter를 누르세요.${NC}"
    done
}

# 생성/삭제 로그 요약 + 로그 확인 메뉴 (상단 배너는 _logger_paint_log_main_screen 에서 print_header 로 출력)
_print_log_menu_body() {
    local create_dir="$1"
    local delete_dir="$2"
    local show_choice="${3:-}"
    _logger_ensure_ui
    ui_divider section --color
    if [[ -d "$create_dir" ]]; then
        echo -e "${CYAN}📁 생성 로그:${NC}"
        local create_logs
        create_logs=$(find "$create_dir" -name "*.log" -type f 2>/dev/null | sort -r | head -5)
        if [[ -n "$create_logs" ]]; then
            echo "$create_logs" | while read -r log_file; do
                local log_name=$(basename "$log_file")
                local log_size=$(du -h "$log_file" 2>/dev/null | cut -f1)
                local log_date=$(stat -c %y "$log_file" 2>/dev/null | cut -d' ' -f1,2 | cut -d'.' -f1)
                echo "  📄 $log_name ($log_size, $log_date)"
            done
        else
            echo "  📄 생성 로그가 없습니다."
        fi
        echo ""
    fi
    if [[ -d "$delete_dir" ]]; then
        echo -e "${CYAN}📁 삭제 로그:${NC}"
        local delete_logs
        delete_logs=$(find "$delete_dir" -name "*.log" -type f 2>/dev/null | sort -r | head -5)
        if [[ -n "$delete_logs" ]]; then
            echo "$delete_logs" | while read -r log_file; do
                local log_name=$(basename "$log_file")
                local log_size=$(du -h "$log_file" 2>/dev/null | cut -f1)
                local log_date=$(stat -c %y "$log_file" 2>/dev/null | cut -d' ' -f1,2 | cut -d'.' -f1)
                echo "  📄 $log_name ($log_size, $log_date)"
            done
        else
            echo "  📄 삭제 로그가 없습니다."
        fi
        echo ""
    fi
    ui_divider section --color
    echo ""
    echo -e "${CYAN}🔍 [로그 확인 메뉴]${NC}"
    echo ""
    echo -e " ${CYAN}[1]${NC} 📄 최신 생성 로그 보기"
    echo -e " ${CYAN}[2]${NC} 📄 최신 삭제 로그 보기"
    echo -e " ${CYAN}[3]${NC} 📄 특정 로그 파일 보기"
    echo -e " ${CYAN}[4]${NC} 🗑️ 로그 삭제"
    echo -e " ${CYAN}[0]${NC} 🔙 뒤로가기"
    echo ""
    ui_divider section --color
    echo ""
    if [[ -n "$show_choice" ]]; then
        echo -e "➜ 선택 > ${show_choice}"
        echo ""
    fi
}

show_logs() {
    while true; do
        clear
        _logger_ensure_ui
        # 로그 디렉토리 확인
        local resolved_log_dir
        resolved_log_dir=$(_logger_resolve_dir "$LOG_DIR")
        if [[ ! -d "$resolved_log_dir" ]]; then
            _logger_print_header_product_default
            echo -e "📍 제품: $(_logger_target_product_label) | 로그 확인"
            _logger_print_env_snapshot_if_any
            echo -e "${YELLOW}⚠️ 로그 디렉토리가 존재하지 않습니다:${NC} $resolved_log_dir"
            echo -e "현재 확인할 로그 파일이 없습니다. 시나리오 실행 후 다시 확인하세요.\n"
            read -rp "계속하려면 Enter를 누르세요..." _
            return 1
        fi

        # 전체 로그 파일 유무 사전 점검 (하위 디렉토리 포함)
        local any_logs
        any_logs=$(find "$resolved_log_dir" -name "*.log" -type f 2>/dev/null | head -1)
        if [[ -z "$any_logs" ]]; then
            _logger_print_header_product_default
            echo -e "📍 제품: $(_logger_target_product_label) | 로그 확인"
            _logger_print_env_snapshot_if_any
            echo -e "${YELLOW}⚠️ 현재 확인할 로그 파일이 없습니다.${NC}"
            echo "- 생성/삭제 작업을 수행하면 로그가 생성됩니다."
            echo "- 경로: $resolved_log_dir"
            echo ""
            read -rp "계속하려면 Enter를 누르세요..." _
            return 0
        fi

        local resolved_create_dir
        if [[ -n "$LOG_CREATE_DIR" ]]; then
            if [[ "$LOG_CREATE_DIR" = /* ]]; then
                resolved_create_dir="$LOG_CREATE_DIR"
            else
                resolved_create_dir="$PROJECT_ROOT/$LOG_CREATE_DIR"
            fi
        else
            case "${LOG_VIEW_PRODUCT:-viola}" in
                viola)
                    resolved_create_dir="${LOG_ROOT}/viola/create" ;;
                contrabass|ceph)
                    resolved_create_dir="${LOG_ROOT}/${LOG_VIEW_PRODUCT}/create" ;;
                *)
                    resolved_create_dir="${LOG_ROOT}/${LOG_VIEW_PRODUCT}/create" ;;
            esac
        fi
        local resolved_delete_dir
        if [[ -n "$LOG_DELETE_DIR" ]]; then
            if [[ "$LOG_DELETE_DIR" = /* ]]; then
                resolved_delete_dir="$LOG_DELETE_DIR"
            else
                resolved_delete_dir="$PROJECT_ROOT/$LOG_DELETE_DIR"
            fi
        else
            case "${LOG_VIEW_PRODUCT:-viola}" in
                viola)
                    resolved_delete_dir="${LOG_ROOT}/viola/delete" ;;
                contrabass|ceph)
                    resolved_delete_dir="${LOG_ROOT}/${LOG_VIEW_PRODUCT}/delete" ;;
                *)
                    resolved_delete_dir="${LOG_ROOT}/${LOG_VIEW_PRODUCT}/delete" ;;
            esac
        fi

        _logger_paint_log_main_screen "$resolved_create_dir" "$resolved_delete_dir"
        read -rp "➜ 선택 > " log_choice
        echo ""
        
        case "$log_choice" in
            4)
                echo -e "${CYAN}🗑️ [로그 삭제]${NC}\n"
                echo -e "  1) 생성 로그 전체 삭제 ($resolved_create_dir)"
                echo -e "  2) 삭제 로그 전체 삭제 ($resolved_delete_dir)"
                echo -e "  3) N일 이전 로그 삭제 (create + delete)"
                echo -e "  4) 특정 로그 파일 삭제"
                echo -e "  0) 뒤로가기\n"
                while true; do
                    read -rp "➜ 선택 > " del_choice
                    echo ""
                    case "$del_choice" in
                        1)
                            local count=0
                            [[ -d "$resolved_create_dir" ]] && count=$(find "$resolved_create_dir" -name "*.log" -type f 2>/dev/null | wc -l)
                            if [[ "${count:-0}" -eq 0 ]]; then
                                echo -e "${YELLOW}⚠️ 삭제할 생성 로그가 없습니다.${NC}"
                            else
                                read -rp "생성 로그 ${count}개를 삭제하시겠습니까? (y/N): " confirm
                                if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
                                    find "$resolved_create_dir" -name "*.log" -type f 2>/dev/null | while read -r f; do rm -f "$f"; done
                                    echo -e "${GREEN}✅ 생성 로그가 삭제되었습니다.${NC}"
                                else
                                    echo "취소되었습니다."
                                fi
                            fi
                            echo ""; _wait_enter_to_continue ;;
                        2)
                            local count=0
                            [[ -d "$resolved_delete_dir" ]] && count=$(find "$resolved_delete_dir" -name "*.log" -type f 2>/dev/null | wc -l)
                            if [[ "${count:-0}" -eq 0 ]]; then
                                echo -e "${YELLOW}⚠️ 삭제할 삭제 로그가 없습니다.${NC}"
                            else
                                read -rp "삭제 로그 ${count}개를 삭제하시겠습니까? (y/N): " confirm
                                if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
                                    find "$resolved_delete_dir" -name "*.log" -type f 2>/dev/null | while read -r f; do rm -f "$f"; done
                                    echo -e "${GREEN}✅ 삭제 로그가 삭제되었습니다.${NC}"
                                else
                                    echo "취소되었습니다."
                                fi
                            fi
                            echo ""; _wait_enter_to_continue ;;
                        3)
                            read -rp "몇 일 이전 로그를 삭제할까요? (숫자 입력, 예: 7): " days
                            if [[ "$days" =~ ^[0-9]+$ && "$days" -gt 0 ]]; then
                                local old_create=0 old_delete=0
                                [[ -d "$resolved_create_dir" ]] && old_create=$(find "$resolved_create_dir" -name "*.log" -type f -mtime "+$((days-1))" 2>/dev/null | wc -l)
                                [[ -d "$resolved_delete_dir" ]] && old_delete=$(find "$resolved_delete_dir" -name "*.log" -type f -mtime "+$((days-1))" 2>/dev/null | wc -l)
                                local total=$((old_create + old_delete))
                                if [[ "$total" -eq 0 ]]; then
                                    echo -e "${YELLOW}⚠️ ${days}일 이전 로그가 없습니다.${NC}"
                                else
                                    read -rp "${days}일 이전 로그 생성 ${old_create}개 + 삭제 ${old_delete}개 (총 ${total}개) 삭제하시겠습니까? (y/N): " confirm
                                    if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
                                        [[ -d "$resolved_create_dir" ]] && find "$resolved_create_dir" -name "*.log" -type f -mtime "+$((days-1))" 2>/dev/null | while read -r f; do rm -f "$f"; done
                                        [[ -d "$resolved_delete_dir" ]] && find "$resolved_delete_dir" -name "*.log" -type f -mtime "+$((days-1))" 2>/dev/null | while read -r f; do rm -f "$f"; done
                                        echo -e "${GREEN}✅ ${days}일 이전 로그가 삭제되었습니다.${NC}"
                                    else
                                        echo "취소되었습니다."
                                    fi
                                fi
                            else
                                echo -e "${RED}❌ 올바른 숫자를 입력해주세요.${NC}"
                            fi
                            echo ""; _wait_enter_to_continue ;;
                        4)
                            echo -e " ${CYAN}➤ 삭제할 로그 파일 선택:${NC}"
                            local all_logs
                            all_logs=$(find "$resolved_log_dir" -name "*.log" -type f 2>/dev/null | sort -r)
                            if [[ -z "$all_logs" ]]; then
                                echo -e "${YELLOW}⚠️ 로그 파일이 없습니다.${NC}"
                            else
                                echo "$all_logs" | nl
                                echo ""
                                read -rp "➜ 삭제할 로그 파일 번호 입력(0= 로그 확인메뉴로 뒤로가): " log_number
                                if [[ -z "$log_number" || "$log_number" == "0" ]]; then
                                    echo "취소되었습니다."
                                else
                                    local del_count
                                    del_count=$(echo "$all_logs" | wc -l)
                                    if [[ ! "$log_number" =~ ^[0-9]+$ || "$log_number" -lt 1 || "$log_number" -gt "$del_count" ]]; then
                                        echo -e "${RED}❌ 잘못된 번호입니다. (1~${del_count} 사이 번호를 입력하세요)${NC}"
                                    else
                                        local to_del
                                        to_del=$(echo "$all_logs" | sed -n "${log_number}p")
                                        if [[ -n "$to_del" && -f "$to_del" ]]; then
                                            read -rp "$(basename "$to_del") 을(를) 삭제하시겠습니까? (y/N): " confirm
                                            if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
                                                rm -f "$to_del" && echo -e "${GREEN}✅ 삭제되었습니다.${NC}" || echo -e "${RED}❌ 삭제 실패.${NC}"
                                            else
                                                echo "취소되었습니다."
                                            fi
                                        else
                                            echo -e "${RED}❌ 잘못된 번호입니다.${NC}"
                                        fi
                                    fi
                                fi
                            fi
                            echo ""; _wait_enter_to_continue ;;
                        0)
                            break ;;
                        "")
                            # 빈 입력 (Enter만 누른 경우): 무시하고 다시 선택 대기
                            ;;
                        *)
                            echo -e "${RED}❌ 잘못된 선택입니다.${NC}"; sleep 2 ;;
                    esac
                done
                ;;
            1)
                local latest_create_log=$(find "$resolved_create_dir" -name "*.log" -type f 2>/dev/null | sort -r | head -1)
                if [[ -n "$latest_create_log" ]]; then
                    echo -e "${CYAN}📄 최신 생성 로그: $(basename "$latest_create_log")${NC}"
                    echo "=================================================="
                    cat "$latest_create_log"
                    echo "=================================================="
                else
                    echo -e "${YELLOW}⚠️ 생성 로그가 없습니다.${NC}"
                fi
                echo ""
                read -rp "계속하려면 Enter를 누르세요..." ;;
            2)
                local latest_delete_log=$(find "$resolved_delete_dir" -name "*.log" -type f 2>/dev/null | sort -r | head -1)
                if [[ -n "$latest_delete_log" ]]; then
                    echo -e "${CYAN}📄 최신 삭제 로그: $(basename "$latest_delete_log")${NC}"
                    echo "=================================================="
                    cat "$latest_delete_log"
                    echo "=================================================="
                else
                    echo -e "${YELLOW}⚠️ 삭제 로그가 없습니다.${NC}"
                fi
                echo ""
                read -rp "계속하려면 Enter를 누르세요..." ;;
            3)
                echo -e " ${CYAN} ➤ 확인 가능한 로그 파일 목록:${NC}"
                local log_list
                log_list=$(find "$resolved_log_dir" -name "*.log" -type f 2>/dev/null | sort -r)
                local log_count
                log_count=$(echo "$log_list" | wc -l)
                echo "$log_list" | nl
                echo ""
                echo -e "   ${YELLOW}0 = 뒤로가기 (로그 확인 메뉴로)${NC}"
                echo ""
                read -rp "➜ 확인할 로그파일 선택 (0=뒤로가기) > " log_number
                while true; do
                    if [[ "$log_number" == "0" ]]; then
                        echo -e "${CYAN}로그 확인 메뉴로 돌아갑니다.${NC}"
                        break
                    fi
                    if [[ -z "$log_number" || ! "$log_number" =~ ^[0-9]+$ || "$log_number" -lt 1 || "$log_number" -gt "$log_count" ]]; then
                        clear
                        _logger_paint_log_main_screen "$resolved_create_dir" "$resolved_delete_dir" "3"
                        echo -e " ${CYAN} ➤ 확인 가능한 로그 파일 목록:${NC}"
                        echo "$log_list" | nl
                        echo ""
                        echo -e "   ${YELLOW}0 = 뒤로가기 (로그 확인 메뉴로)${NC}"
                        echo ""
                        read -rp "➜ 확인할 로그파일 선택 (0=뒤로가기) > " log_number
                        continue
                    fi
                    local selected_log
                    selected_log=$(echo "$log_list" | sed -n "${log_number}p")
                    if [[ -n "$selected_log" && -f "$selected_log" ]]; then
                        clear
                        echo -e "${CYAN}📄 선택된 로그: $(basename "$selected_log")${NC}\n"
                        cat "$selected_log"
                    else
                        clear
                        _logger_paint_log_main_screen "$resolved_create_dir" "$resolved_delete_dir" "3"
                        echo -e " ${CYAN} ➤ 확인 가능한 로그 파일 목록:${NC}"
                        echo "$log_list" | nl
                        echo ""
                        echo -e "   ${YELLOW}0 = 뒤로가기 (로그 확인 메뉴로)${NC}"
                        echo ""
                        read -rp "➜ 확인할 로그파일 선택 (0=뒤로가기) > " log_number
                        continue
                    fi
                    echo ""
                    _wait_enter_to_continue
                    break
                done ;;
            0)
                return 0 ;;
            *)
                echo -e "${RED}❌ 잘못된 선택입니다.${NC}"
                sleep 2 ;;
        esac
    done
}
