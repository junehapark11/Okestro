#!/bin/bash
# 로깅: 시나리오 tee, 로그 확인 UI, 실행 감사 로그(옵션)
# 호출측: UI_TARGET_PRODUCT·LOG_VIEW_PRODUCT, show_logs용 LOG_DIR·LOG_CREATE_DIR·LOG_DELETE_DIR

# --- PROJECT_ROOT / LOG_ROOT 보정 ---
LOGGER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -z "${PROJECT_ROOT:-}" ]]; then
    _LOGGER_REPO="$(cd "${LOGGER_DIR}/.." && pwd)"
    if [[ -d "${_LOGGER_REPO}/products/viola" ]]; then
        PROJECT_ROOT="$(cd "${_LOGGER_REPO}/products/viola" && pwd)"
    fi
    unset _LOGGER_REPO
fi
if [[ -n "${PROJECT_ROOT:-}" ]]; then
    LOG_ROOT="${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}"
else
    LOG_ROOT="${LOG_ROOT:-$(cd "${LOGGER_DIR}/.." 2>/dev/null && pwd)/logs}"
fi

CURRENT_LOG_FILE=""

# --- 배너·제품 라벨·환경 스냅샷(내부) ---
# 필요 시 ui.sh 로드
_logger_ensure_ui() {
    if declare -f print_header >/dev/null 2>&1 && declare -f ui_divider >/dev/null 2>&1; then
        return 0
    fi
    if [[ -f "${LOGGER_DIR}/ui.sh" ]]; then
        # shellcheck source=/dev/null
        source "${LOGGER_DIR}/ui.sh"
    fi
}

# UI_TARGET_PRODUCT / LOG_VIEW_PRODUCT → 화면용 제품 라벨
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

# 제품별 환경 스냅샷 (설정된 변수만)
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

# print_header 시 제품 기본 서브헤더만 쓰도록 UI_SUB_HEADER 잠시 제거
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

# 배너 + 제품 라인 + 환경 블록 + 로그 요약·메뉴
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

# --- 시나리오 tee(init_logging ↔ end_logging 쌍으로 사용) ---
# 시나리오 로그 파일 열고 stdout/stderr를 tee
init_logging() {
    local requested_log_file="$1"
    local scenario_name="$2"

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

    local log_dir=$(dirname "$resolved_log_file")
    mkdir -p "$log_dir"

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

    CURRENT_LOG_FILE="$target_log_file"

    if [[ ! -s "$target_log_file" ]]; then
        echo "============= New Log Created ====================" >> "$target_log_file"
    else
        echo "" >> "$target_log_file"
        echo "-------------------- New Test Run --------------------" >> "$target_log_file"
    fi

    echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')" >> "$target_log_file"
    echo "Scenario: $scenario_name" >> "$target_log_file"
    echo "" >> "$target_log_file"

    exec 3>&1
    exec 1> >(tee -a "$target_log_file" >&3) 2>&1
}

# tee 복원 후 로그 파일에서 ANSI 제거
end_logging() {
    sleep 0.1 # tee 버퍼 반영 대기

    exec 1>&3 3>&-

    if [[ -n "$CURRENT_LOG_FILE" && -f "$CURRENT_LOG_FILE" ]]; then
        local temp_file=$(mktemp)
        LC_ALL=C sed -E \
            -e 's/\x1b\[[0-9;]*m//g' \
            -e 's/\x1b\[[0-9;?]*[A-Za-z]//g' \
            -e 's/\x1b\][^\a]*(\a|\x1b\\)//g' \
            -e 's/\r//g' \
            "$CURRENT_LOG_FILE" > "$temp_file" 2>/dev/null
        if [[ -s "$temp_file" ]]; then
            mv "$temp_file" "$CURRENT_LOG_FILE"
        else
            rm -f "$temp_file"
        fi
    fi
}

# --- 로그 경로·실행 감사(옵션) ---
# LOG_DIR 비어 있으면 LOG_ROOT/LOG_VIEW_PRODUCT(기본 viola)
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

# ENABLE_EXECUTION_AUDIT_LOG=true 일 때 execution.log에 누적
log_execution() {
    local action="$1"
    local description="$2"
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')

    if [[ "$ENABLE_EXECUTION_AUDIT_LOG" != "true" ]]; then
        return 0
    fi

    local resolved_log_dir
    resolved_log_dir=$(_logger_resolve_dir "$LOG_DIR")
    if [[ ! -d "$resolved_log_dir" ]]; then
        mkdir -p "$resolved_log_dir"
    fi

    echo "" >> "$resolved_log_dir/execution.log"
    echo "=== $action ===" >> "$resolved_log_dir/execution.log"
    echo "시간: $timestamp" >> "$resolved_log_dir/execution.log"
    echo "설명: $description" >> "$resolved_log_dir/execution.log"
    echo "환경: $ENVIRONMENT" >> "$resolved_log_dir/execution.log"
    echo "DOMAIN: $DOMAIN" >> "$resolved_log_dir/execution.log"
    echo "NAMESPACE: $NAMESPACE" >> "$resolved_log_dir/execution.log"
    echo "----------------------------------------" >> "$resolved_log_dir/execution.log"
}

# --- 대화형 로그 확인(show_logs) ---
# Enter만 허용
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

# read → echo "" → 오류 1줄 가정: Select 프롬프트만 같은 화면에서 다시
_logger_redraw_menu_prompt_after_invalid() {
    printf '%b' '\033[3A\r\033[0J'
}

# LOG_ROOT 하위 경로면 logs/... 형식으로 표시
_logger_rel_logs_display_path() {
    local abs="$1"
    if [[ -n "${LOG_ROOT:-}" && "$abs" == "${LOG_ROOT}/"* ]]; then
        printf 'logs/%s' "${abs#"${LOG_ROOT}/"}"
    else
        printf '%s' "$abs"
    fi
}

# 특정 로그 조회: 생성→삭제 순 번호, 디렉터리당 최대 5개·파일명 역순(최신에 가깝게), LOGGER_LOG_PICK_PATHS
_logger_paint_log_file_pick_screen() {
    local create_dir="$1" delete_dir="$2"
    local -a ca da
    ca=()
    da=()
    [[ -d "$create_dir" ]] && mapfile -t ca < <(find "$create_dir" -name "*.log" -type f 2>/dev/null | sort -r | head -5)
    [[ -d "$delete_dir" ]] && mapfile -t da < <(find "$delete_dir" -name "*.log" -type f 2>/dev/null | sort -r | head -5)
    LOGGER_LOG_PICK_PATHS=("${ca[@]}" "${da[@]}")
    local idx=1
    local logf log_name log_size log_date

    ui_divider thin
    echo "📄 로그 파일 선택"
    echo ""

    if [[ ${#ca[@]} -gt 0 ]]; then
        echo "📦 생성 로그 (최대 5개, 최신순)"
        echo ""
        for logf in "${ca[@]}"; do
            log_name=$(basename "$logf")
            log_size=$(du -h "$logf" 2>/dev/null | cut -f1)
            log_date=$(stat -c %y "$logf" 2>/dev/null | cut -d' ' -f1,2 | cut -d'.' -f1)
            echo -e " ${CYAN}[${idx}]${NC} $log_name ($log_size, $log_date)"
            ((idx++)) || true
        done
        echo ""
    fi

    if [[ ${#da[@]} -gt 0 ]]; then
        echo "🗑️ 삭제 로그 (최대 5개, 최신순)"
        echo ""
        for logf in "${da[@]}"; do
            log_name=$(basename "$logf")
            log_size=$(du -h "$logf" 2>/dev/null | cut -f1)
            log_date=$(stat -c %y "$logf" 2>/dev/null | cut -d' ' -f1,2 | cut -d'.' -f1)
            echo -e " ${CYAN}[${idx}]${NC} $log_name ($log_size, $log_date)"
            ((idx++)) || true
        done
        echo ""
    fi

    if [[ ${#LOGGER_LOG_PICK_PATHS[@]} -eq 0 ]]; then
        echo -e "${YELLOW}⚠️ 확인할 로그 파일이 없습니다.${NC}"
        echo ""
    fi

    ui_divider thin
    echo "ℹ️ 로그 위치"
    echo "  • 생성 로그 : $(_logger_rel_logs_display_path "$create_dir")"
    echo "  • 삭제 로그 : $(_logger_rel_logs_display_path "$delete_dir")"
    ui_divider thin
    echo ""
    echo -e " ${CYAN}[0]${NC} 🔙 뒤로가기"
    echo ""
}

# 최근 생성/삭제 로그 요약(디렉터리당 최대 5개·최신순) + 메뉴 항목
_print_log_menu_body() {
    local create_dir="$1"
    local delete_dir="$2"
    local show_choice="${3:-}"
    _logger_ensure_ui
    ui_divider thin
    if [[ -d "$create_dir" ]]; then
        echo -e "${CYAN}📦 생성 로그 (최대 5개, 최신순)${NC}"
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
        echo -e "${CYAN}📦 삭제 로그 (최대 5개, 최신순)${NC}"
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
    ui_divider thin
    echo ""
    echo "🔍 로그 조회"
    echo -e " ${CYAN}[1]${NC} 최신 생성 로그"
    echo -e " ${CYAN}[2]${NC} 최신 삭제 로그"
    echo -e " ${CYAN}[3]${NC} 특정 로그 파일 조회"
    echo ""
    echo "🔧 로그 관리"
    echo -e " ${CYAN}[4]${NC} 🗑️ 로그 삭제"
    echo ""
    echo -e " ${CYAN}[0]${NC} 🔙 뒤로가기"
    echo ""
    ui_divider thin
    echo ""
    if [[ -n "$show_choice" ]]; then
        echo "Select > ${show_choice}"
        echo ""
    fi
}

# 대화형 로그 뷰어·삭제
show_logs() {
    while true; do
        clear
        _logger_ensure_ui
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
        local log_choice=""
        while true; do
            read -rp "Select > " log_choice
            log_choice="${log_choice//[[:space:]]/}"
            echo ""
            case "$log_choice" in
                1|2|3|4|0) break ;;
                *)
                    echo -e "${RED}❌ 잘못된 선택입니다.${NC}"
                    sleep 1
                    _logger_redraw_menu_prompt_after_invalid
                    ;;
            esac
        done

        case "$log_choice" in
            4)
                local _lcreate_disp _ldelete_disp
                _lcreate_disp="$(_logger_rel_logs_display_path "$resolved_create_dir")"
                _ldelete_disp="$(_logger_rel_logs_display_path "$resolved_delete_dir")"
                echo "🧹 전체 삭제"
                echo -e " ${CYAN}[1]${NC} 생성 로그 전체 삭제"
                echo -e " ${CYAN}[2]${NC} 삭제 로그 전체 삭제"
                echo ""
                echo "📆 조건 삭제"
                echo -e " ${CYAN}[3]${NC} N일 이전 로그 삭제"
                echo ""
                echo "📄 선택 삭제"
                echo -e " ${CYAN}[4]${NC} 특정 로그 파일 삭제"
                echo ""
                echo -e " ${CYAN}[0]${NC} 🔙 뒤로가기"
                echo ""
                ui_divider thin
                echo "ℹ️ 로그 위치"
                echo "  • 생성 로그 : ${_lcreate_disp}"
                echo "  • 삭제 로그 : ${_ldelete_disp}"
                ui_divider thin
                echo ""
                while true; do
                    read -rp "Select > " del_choice
                    del_choice="${del_choice//[[:space:]]/}"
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
                            ui_divider thin
                            echo "📆 N일 이전 로그 삭제"
                            echo ""
                            echo "삭제 기준 일수를 입력하세요."
                            echo "(예: 7, 0 = 취소)"
                            echo ""
                            read -rp "➜ 입력 > " days
                            days="${days//[[:space:]]/}"
                            echo ""
                            if [[ "$days" == "0" ]]; then
                                # 삭제 서브메뉴 종료 → show_logs 다음 루프에서 clear 후 로그 조회 메인으로 복귀
                                break
                            elif [[ "$days" =~ ^[0-9]+$ && "$days" -gt 0 ]]; then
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
                            ;;
                        *)
                            echo -e "${RED}❌ 잘못된 선택입니다.${NC}"
                            sleep 1.5
                            ;;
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
                # clear 없음: 상위 로그 메인 메뉴가 그대로 보이고 이어서 목록이 붙음
                _logger_ensure_ui
                _logger_paint_log_file_pick_screen "$resolved_create_dir" "$resolved_delete_dir"
                local pick_total=${#LOGGER_LOG_PICK_PATHS[@]}
                while true; do
                    read -rp "➜ 확인할 로그 선택 > " log_number
                    log_number="${log_number//[[:space:]]/}"
                    echo ""
                    if [[ "$log_number" == "0" ]]; then
                        unset LOGGER_LOG_PICK_PATHS
                        break
                    fi
                    if [[ ${pick_total:-0} -eq 0 ]]; then
                        echo -e "${YELLOW}⚠️ 확인할 로그 파일이 없습니다. 0으로 돌아가세요.${NC}"
                        sleep 1.5
                        _logger_redraw_menu_prompt_after_invalid
                        continue
                    fi
                    if [[ -z "$log_number" || ! "$log_number" =~ ^[0-9]+$ ]] || (( log_number < 1 || log_number > pick_total )); then
                        echo -e "${RED}❌ 1~${pick_total} 또는 0을 입력하세요.${NC}"
                        sleep 1.5
                        _logger_redraw_menu_prompt_after_invalid
                        continue
                    fi
                    local selected_log="${LOGGER_LOG_PICK_PATHS[$((log_number - 1))]}"
                    if [[ -n "$selected_log" && -f "$selected_log" ]]; then
                        clear
                        echo -e "${CYAN}📄 선택된 로그: $(basename "$selected_log")${NC}\n"
                        cat "$selected_log"
                        echo ""
                        _wait_enter_to_continue
                        unset LOGGER_LOG_PICK_PATHS
                        break
                    fi
                    echo -e "${RED}❌ 로그 파일을 찾을 수 없습니다.${NC}"
                    sleep 1.5
                    _logger_redraw_menu_prompt_after_invalid
                    continue
                done
                ;;
            0)
                return 0 ;;
        esac
    done
}
