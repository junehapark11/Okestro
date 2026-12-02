#!/bin/bash
# 시나리오 tee·로그 확인 UI·실행 감사(옵션). 호출측: LOG_DIR, LOG_CREATE_DIR, LOG_DELETE_DIR, UI_TARGET_PRODUCT, LOG_VIEW_PRODUCT

# PROJECT_ROOT·LOG_ROOT 초기화
LOGGER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -z "${PROJECT_ROOT:-}" ]]; then
    _LOGGER_REPO="$(cd "${LOGGER_DIR}/.." && pwd)"
    if [[ -d "${_LOGGER_REPO}/products/viola" ]]; then
        PROJECT_ROOT="$(cd "${_LOGGER_REPO}/products/viola" && pwd)"
    fi
    unset _LOGGER_REPO
fi
if [[ -n "${PROJECT_ROOT:-}" ]]; then
    LOG_ROOT="${AU_LOG_ROOT:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/logs}}"
else
    LOG_ROOT="${LOG_ROOT:-$(cd "${LOGGER_DIR}/.." 2>/dev/null && pwd)/logs}"
fi

CURRENT_LOG_FILE=""
LOGGER_RECENT_LOG_LIST_MAX=15

# ui.sh가 없으면 로드
_logger_ensure_ui() {
    if declare -f print_header >/dev/null 2>&1 && declare -f ui_divider >/dev/null 2>&1; then
        return 0
    fi
    if [[ -f "${LOGGER_DIR}/ui.sh" ]]; then
        # shellcheck source=/dev/null
        source "${LOGGER_DIR}/ui.sh"
    fi
}

# 화면용 제품 라벨
_logger_target_product_label() {
    case "${UI_TARGET_PRODUCT:-}" in
        CONTRABASS) echo "CONTRABASS" ;;
        VIOLA)      echo "VIOLA" ;;
        "")
            case "${LOG_VIEW_PRODUCT:-viola}" in
                viola) echo "VIOLA" ;;
                contrabass) echo "CONTRABASS" ;;
                ceph) echo "CEPH (SDS+)" ;;
                *) echo "${LOG_VIEW_PRODUCT:-viola}" ;;
            esac
            ;;
        *) echo "${UI_TARGET_PRODUCT}" ;;
    esac
}

# 제품별로 설정된 환경 변수만 표시
_logger_print_env_snapshot_if_any() {
    _logger_ensure_ui
    local printed=false
    echo ""
    echo "📌 현재 환경"
    if [[ "${UI_TARGET_PRODUCT:-}" == "VIOLA" ]] || [[ "${LOG_VIEW_PRODUCT:-viola}" == "viola" ]]; then
        if [[ -n "${DOMAIN:-}" ]]; then
            printf '  • %-12s : ' "DOMAIN"
            echo -e "${PURPLE}${DOMAIN%%/v1/viola*}${NC}"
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
    elif [[ "${UI_TARGET_PRODUCT:-}" == "CEPH (SDS+)" ]] || [[ "${LOG_VIEW_PRODUCT:-}" == "ceph" ]]; then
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

# 기본 배너만 출력(UI_SUB_HEADER 잠시 제거)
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

# 로그 화면 상단 고정 영역(배너·제품·환경)
_logger_paint_log_screen_header() {
    local context_label="${1:-로그 확인}"
    _logger_ensure_ui
    _logger_print_header_product_default
    echo -e "📍 제품: $(_logger_target_product_label) | ${context_label}"
    _logger_print_env_snapshot_if_any
}

# 화면 clear 후 고정 헤더만 다시 그림(특정 로그 조회 등 하위 화면용)
_logger_begin_log_subscreen() {
    local context_label="${1:-특정 로그 파일 조회}"
    clear
    _logger_paint_log_screen_header "$context_label"
}

# 로그 메인 화면(배너·환경·목록)
_logger_paint_log_main_screen() {
    local create_dir="$1"
    local delete_dir="$2"
    local show_choice="${3:-}"
    _logger_paint_log_screen_header "로그 확인"
    _print_log_menu_body "$create_dir" "$delete_dir" "$show_choice"
}

# 로그에서 색·커서·clear(CSI)와 CR 덮어쓰기를 제거한다.
# ESC/CR은 bash $'...'로 바이트 주입 → GNU sed(Linux)·BSD sed(macOS) 공통.
# CSI만 있던 줄(clear 등)은 빈 줄로 남기지 않고 삭제. 의도적 빈 줄은 유지.
_logger_strip_ansi() {
    # -u: tee 파이프에서 줄 단위로 즉시 기록 (Linux/macOS sed 모두 지원)
    LC_ALL=C sed -u -E \
        -e $'s/\r$//' \
        -e $'s/.*\r//' \
        -e $'/\033/{ s/\033\\[[0-9;?]*[A-Za-z]//g; /^[[:space:]]*$/d; }' \
        "$@"
}

# 시나리오 stdout/stderr를 로그 파일에 tee(init_logging ↔ end_logging)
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

    _logger_ensure_ui
    if [[ ! -s "$target_log_file" ]]; then
        if declare -f ui_divider >/dev/null 2>&1; then
            ui_divider double >> "$target_log_file"
            echo "New Log Created" >> "$target_log_file"
            ui_divider double >> "$target_log_file"
        else
            echo "============= New Log Created ====================" >> "$target_log_file"
        fi
    else
        echo "" >> "$target_log_file"
        if declare -f ui_divider >/dev/null 2>&1; then
            ui_divider light >> "$target_log_file"
            echo "New Test Run" >> "$target_log_file"
            ui_divider light >> "$target_log_file"
        else
            echo "-------------------- New Test Run --------------------" >> "$target_log_file"
        fi
    fi

    echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')" >> "$target_log_file"
    echo "Scenario: $scenario_name" >> "$target_log_file"
    echo "" >> "$target_log_file"

    exec 3>&1 4>&2
    exec 1> >(tee >(_logger_strip_ansi >> "$target_log_file") >&3) 2>&1
}

# tee 해제 후 버퍼 반영 대기·로그에서 ANSI 제거
end_logging() {
    [[ -n "${CURRENT_LOG_FILE:-}" ]] || return 0

    sleep 0.1

    exec 1>&3 2>&4 3>&- 4>&-

    if [[ -n "${CURRENT_LOG_FILE:-}" && -f "$CURRENT_LOG_FILE" ]]; then
        local temp_file=$(mktemp)
        if _logger_strip_ansi "$CURRENT_LOG_FILE" > "$temp_file" 2>/dev/null && [[ -s "$temp_file" ]]; then
            mv "$temp_file" "$CURRENT_LOG_FILE"
        else
            rm -f "$temp_file"
        fi
    fi
    unset CURRENT_LOG_FILE
}

# LOG_DIR를 절대 경로로 해석(비어 있으면 LOG_ROOT/LOG_VIEW_PRODUCT)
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

# 감사 로그가 켜져 있을 때만 execution.log에 기록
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

# Enter만 허용
_wait_enter_to_continue() {
    local line
    while true; do
        read -r -p "계속하려면 Enter를 누르세요... " line
        if [[ -z "$line" ]]; then
            return 0
        fi
        echo -e "${YELLOW}⚠️ Enter만 눌러 주세요.${NC}"
    done
}

# less/more/cat으로 로그 페이징($2: +1 또는 +G)
_logger_run_log_pager() {
    local f="$1" start="${2:-+1}"
    local _lp=' q 종료  g 맨위  G 맨아래 '
    if command -v less >/dev/null 2>&1; then
        env LESS="${LESS:--R}" less -Ps"${_lp}" "${start}" -- "$f"
    elif command -v more >/dev/null 2>&1; then
        more "$f"
    else
        cat "$f"
        echo ""
        read -rp "$(echo -e "${YELLOW}less가 없어 전체를 출력했습니다. Enter로 계속...${NC}")" _
    fi
}

# 단일 파일 페이징 뷰 (q/↑↓/g/G — less 위임). ids.env 보기 등에서 사용.
view_file_pager() {
    _logger_run_log_pager "$@"
}

# 페이저로 본 뒤 맨 위/아래/메뉴 복귀 선택
_logger_view_log_fullscreen() {
    local logf="$1"
    local title="$2"
    local key invalid_hint less_start="+1"

    [[ -f "$logf" ]] || return 1
    _logger_ensure_ui
    invalid_hint=""

    while true; do
        clear
        echo -e "${CYAN}${title}${NC}\n"
        view_file_pager "$logf" "$less_start"
        echo ""
        ui_divider thin
        if [[ -n "$invalid_hint" ]]; then
            echo -e "${YELLOW}${invalid_hint}${NC}"
            invalid_hint=""
        fi
        echo "다시 열 위치를 선택하세요."
        echo -e " ${CYAN}[1]${NC} 맨 위에서 보기  ${CYAN}[2]${NC} 맨 아래에서 보기  ${CYAN}[Enter]${NC} 로그 메뉴로 돌아가기"
        IFS= read -rs -n 1 key || true
        echo ""
        case "$key" in
            1)
                less_start="+1"
                ;;
            2)
                less_start="+G"
                ;;
            "")
                return 0
                ;;
            *)
                invalid_hint="1, 2 또는 Enter만 사용할 수 있습니다."
                less_start="+1"
                ;;
        esac
    done
}

# 잘못 입력 후 Select 프롬프트만 같은 화면에서 다시 그림
_logger_redraw_menu_prompt_after_invalid() {
    printf '%b' '\033[3A\r\033[0J'
}

# LOG_ROOT 아래면 logs/... 형태로 표시
_logger_rel_logs_display_path() {
    local abs="$1"
    if [[ -n "${LOG_ROOT:-}" && "$abs" == "${LOG_ROOT}/"* ]]; then
        printf 'logs/%s' "${abs#"${LOG_ROOT}/"}"
    else
        printf '%s' "$abs"
    fi
}

# dir 내 *.log 전체를 파일 수정 시각 내림차순(최신 먼저)으로 경로 출력 (GNU find -printf)
_logger_all_log_files_sorted() {
    local dir="$1"
    [[ -d "$dir" ]] || return 0
    find "$dir" -maxdepth 1 -name '*.log' -type f -printf '%T@\t%p\n' 2>/dev/null \
        | LC_ALL=C sort -t $'\t' -k1,1rn \
        | cut -f2-
}

# dir 내 *.log 를 최신순으로 최대 max개만 출력
_logger_recent_log_files() {
    local dir="$1"
    local max="${2:-${LOGGER_RECENT_LOG_LIST_MAX}}"
    _logger_all_log_files_sorted "$dir" | head -n "$max"
}

# dir 내 *.log 개수
_logger_count_log_files() {
    local dir="$1"
    [[ -d "$dir" ]] || { echo 0; return 0; }
    find "$dir" -maxdepth 1 -name '*.log' -type f 2>/dev/null | wc -l | tr -d '[:space:]'
}

# 특정 로그 조회: 생성/삭제 종류 선택 화면
_logger_paint_log_kind_select_screen() {
    local create_dir="$1" delete_dir="$2"
    local create_n delete_n
    create_n=$(_logger_count_log_files "$create_dir")
    delete_n=$(_logger_count_log_files "$delete_dir")

    ui_divider thin
    echo "📄 조회할 로그 종류를 선택해 주세요."
    ui_divider thin
    echo ""
    echo -e " ${CYAN}[1]${NC} 생성 로그 (${create_n}개)"
    echo -e " ${CYAN}[2]${NC} 삭제 로그 (${delete_n}개)"
    echo ""
    echo -e " ${CYAN}[0]${NC} 취소"
    echo ""
    ui_divider thin
    echo "ℹ️ 로그 위치"
    echo "  • 생성 로그 : $(_logger_rel_logs_display_path "$create_dir")"
    echo "  • 삭제 로그 : $(_logger_rel_logs_display_path "$delete_dir")"
    ui_divider thin
    echo ""
    echo "조회할 종류를 선택하세요. (1~2, 0 = 취소)"
    echo ""
}

# 선택한 종류 로그를 페이지별로 표시(LOGGER_LOG_PICK_PATHS=현재 페이지, LOGGER_LOG_PICK_ALL_PATHS=전체)
# kind: create | delete, page: 0-based
_logger_paint_log_file_pick_screen() {
    local log_dir="$1"
    local kind="$2"
    local page="${3:-0}"

    if [[ -z "${LOGGER_LOG_PICK_ALL_PATHS+x}" ]]; then
        LOGGER_LOG_PICK_ALL_PATHS=()
        [[ -d "$log_dir" ]] && mapfile -t LOGGER_LOG_PICK_ALL_PATHS < <(_logger_all_log_files_sorted "$log_dir")
    fi

    local total=${#LOGGER_LOG_PICK_ALL_PATHS[@]}
    local page_size=$LOGGER_RECENT_LOG_LIST_MAX
    local total_pages=1
    if (( total > 0 )); then
        total_pages=$(( (total + page_size - 1) / page_size ))
    fi
    if (( page >= total_pages )); then
        page=$((total_pages - 1))
    fi
    if (( page < 0 )); then
        page=0
    fi
    LOGGER_LOG_PICK_PAGE=$page

    local start=$(( page * page_size ))
    LOGGER_LOG_PICK_PATHS=()
    if (( total > 0 && start < total )); then
        LOGGER_LOG_PICK_PATHS=("${LOGGER_LOG_PICK_ALL_PATHS[@]:start:page_size}")
    fi

    local _pick_max_num=${#LOGGER_LOG_PICK_PATHS[@]}
    local _idxw=${#_pick_max_num}
    ((_idxw < 1)) && _idxw=1
    local idx=1
    local logf log_name log_size log_date
    local kind_label section_title
    local range_label="${total}개"
    if (( total > 0 )); then
        local range_end=$(( start + ${#LOGGER_LOG_PICK_PATHS[@]} ))
        range_label="${total}개 중 $((start + 1))~${range_end}번째"
    fi
    if [[ "$kind" == "create" ]]; then
        kind_label="생성"
        section_title="📦 생성 로그 (${range_label}, 최신순) — $((page + 1))/${total_pages} 페이지"
    else
        kind_label="삭제"
        section_title="🗑️ 삭제 로그 (${range_label}, 최신순) — $((page + 1))/${total_pages} 페이지"
    fi

    ui_divider thin
    echo "📄 ${kind_label} 로그 파일을 선택해 주세요."
    ui_divider thin
    echo ""
    echo "$section_title"
    echo ""

    if [[ ${#LOGGER_LOG_PICK_PATHS[@]} -gt 0 ]]; then
        for logf in "${LOGGER_LOG_PICK_PATHS[@]}"; do
            log_name=$(basename "$logf")
            log_size=$(du -h "$logf" 2>/dev/null | cut -f1)
            log_date=$(stat -c %y "$logf" 2>/dev/null | cut -d' ' -f1,2 | cut -d'.' -f1)
            echo -e " ${CYAN}[$(printf "%${_idxw}d" "$idx")]${NC} $log_name ($log_size, $log_date)"
            ((idx++)) || true
        done
        echo ""
    else
        echo -e "${YELLOW}⚠️ 확인할 ${kind_label} 로그 파일이 없습니다.${NC}"
        echo ""
    fi

    ui_divider thin
    echo "ℹ️ 로그 위치"
    echo "  • ${kind_label} 로그 : $(_logger_rel_logs_display_path "$log_dir")"
    ui_divider thin
    echo ""
    local _pick_max=${#LOGGER_LOG_PICK_PATHS[@]}
    echo "확인할 로그 번호를 입력하세요."
    if [[ "$_pick_max" -gt 0 ]]; then
        local nav_hint="1~${_pick_max}"
        if (( total_pages > 1 )); then
            (( page > 0 )) && nav_hint="${nav_hint}, p=이전 페이지"
            (( page < total_pages - 1 )) && nav_hint="${nav_hint}, n=다음 페이지"
        fi
        echo "(${nav_hint}, 0 = 취소)"
    else
        echo "(0 = 취소)"
    fi
    echo ""
}

# 최근 로그 요약과 조회·삭제 메뉴
_print_log_menu_body() {
    local create_dir="$1"
    local delete_dir="$2"
    local show_choice="${3:-}"
    _logger_ensure_ui
    ui_divider thin
    echo "☰ 로그 목록"
    ui_divider thin
    if [[ -d "$create_dir" ]]; then
        echo -e "${BLUE}📦 생성 로그 (최대 ${LOGGER_RECENT_LOG_LIST_MAX}개, 최신순)${NC}"
        local create_logs
        create_logs=$(_logger_recent_log_files "$create_dir")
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
        echo -e "${BLUE}📦 삭제 로그 (최대 ${LOGGER_RECENT_LOG_LIST_MAX}개, 최신순)${NC}"
        local delete_logs
        delete_logs=$(_logger_recent_log_files "$delete_dir")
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
    echo -e " ${CYAN}[1]${NC} 최신 생성 로그 보기"
    echo -e " ${CYAN}[2]${NC} 최신 삭제 로그 보기"
    echo -e " ${CYAN}[3]${NC} 특정 로그 파일 조회"
    echo ""
    echo "🔧 로그 관리"
    echo -e " ${CYAN}[4]${NC} 로그 삭제"
    echo ""
    echo "🔙 이동"
    echo -e " ${CYAN}[0]${NC} 이전 메뉴로 돌아가기"
    echo ""
    if [[ -n "$show_choice" ]]; then
        echo "Select > ${show_choice}"
        echo ""
    fi
}

# 디렉터리 내 *.log 전부 삭제 확인
_logger_prompt_delete_all_logs_in_dir() {
    local dir="$1"
    local label="$2"
    local count=0
    [[ -d "$dir" ]] && count=$(find "$dir" -name "*.log" -type f 2>/dev/null | wc -l)
    if [[ "${count:-0}" -eq 0 ]]; then
        echo -e "${YELLOW}⚠️ 삭제할 ${label} 로그가 없습니다.${NC}"
    else
        read -rp "${label} 로그 ${count}개를 삭제하시겠습니까? (y/N): " confirm
        if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
            find "$dir" -name "*.log" -type f 2>/dev/null | while read -r f; do rm -f "$f"; done
            echo -e "${GREEN}✅ ${label} 로그가 삭제되었습니다.${NC}"
        else
            echo "취소되었습니다."
        fi
    fi
    echo ""
    _wait_enter_to_continue
}

# 대화형 로그 조회·삭제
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
            echo -e "${YELLOW}⚠️ 로그 디렉토리가 존재하지 않습니다.${NC}"
            echo "  - 경로: $resolved_log_dir"
            echo "  - 시나리오 실행 후 다시 확인하세요."
            echo ""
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
            echo "  - 경로: $resolved_log_dir"
            echo "  - 생성/삭제 작업을 수행하면 로그가 생성됩니다."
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
                    echo -e "${YELLOW}⚠️ 1~4 또는 0을 입력해 주세요.${NC}"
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
                ui_divider thin
                echo "☷ 로그 삭제 메뉴"
                ui_divider thin
                echo ""
                echo "🧹 전체 삭제"
                echo -e " ${CYAN}[1]${NC} 생성 로그 전체 삭제"
                echo -e " ${CYAN}[2]${NC} 삭제 로그 전체 삭제"
                echo ""
                echo "📆 조건 삭제"
                echo -e " ${CYAN}[3]${NC} N일 이전 로그 삭제"
                echo ""
                echo -e " ${CYAN}[0]${NC} 취소"
                echo ""
                ui_divider thin
                echo "ℹ️ 로그 위치"
                echo "  • 생성 로그 : ${_lcreate_disp}"
                echo "  • 삭제 로그 : ${_ldelete_disp}"
                ui_divider thin
                echo ""
                while true; do
                    read -rp "Select (1~3, 0=취소) > " del_choice
                    del_choice="${del_choice//[[:space:]]/}"
                    echo ""
                    case "$del_choice" in
                        1)
                            _logger_prompt_delete_all_logs_in_dir "$resolved_create_dir" "생성"
                            break ;;
                        2)
                            _logger_prompt_delete_all_logs_in_dir "$resolved_delete_dir" "삭제"
                            break ;;
                        3)
                            ui_divider thin
                            echo "📆 N일 이전 로그 삭제"
                            echo ""
                            echo -e "${BLUE}삭제 기준 일수를 입력하세요.${NC}"
                            echo "(예: 7 → 7일 이전 로그 삭제, 0 입력 시 취소)"
                            echo ""
                            read -rp "Select > " days
                            days="${days//[[:space:]]/}"
                            echo ""
                            if [[ "$days" == "0" ]]; then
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
                                echo -e "${YELLOW}⚠️ 0 또는 양의 정수(일수)만 입력해 주세요.${NC}"
                            fi
                            echo ""; _wait_enter_to_continue
                            break ;;
                        0)
                            break ;;
                        "")
                            ;;
                        *)
                            echo -e "${YELLOW}⚠️ 잘못된 입력입니다. 다시 선택해 주세요.${NC}"
                            sleep 1
                            _logger_redraw_menu_prompt_after_invalid
                            ;;
                    esac
                done
                ;;
            1)
                local latest_create_log
                latest_create_log=$(_logger_recent_log_files "$resolved_create_dir" 1)
                if [[ -n "$latest_create_log" ]]; then
                    _logger_view_log_fullscreen "$latest_create_log" "📄 최신 생성 로그: $(basename "$latest_create_log")"
                else
                    clear
                    echo -e "${YELLOW}⚠️ 생성 로그가 없습니다.${NC}\n"
                    _wait_enter_to_continue
                fi
                ;;
            2)
                local latest_delete_log
                latest_delete_log=$(_logger_recent_log_files "$resolved_delete_dir" 1)
                if [[ -n "$latest_delete_log" ]]; then
                    _logger_view_log_fullscreen "$latest_delete_log" "📄 최신 삭제 로그: $(basename "$latest_delete_log")"
                else
                    clear
                    echo -e "${YELLOW}⚠️ 삭제 로그가 없습니다.${NC}\n"
                    _wait_enter_to_continue
                fi
                ;;
            3)
                _logger_ensure_ui
                local pick_dir="" pick_kind="" pick_total log_number selected_log
                local kind_choice_done=false
                while [[ "$kind_choice_done" != "true" ]]; do
                    _logger_begin_log_subscreen
                    _logger_paint_log_kind_select_screen "$resolved_create_dir" "$resolved_delete_dir"
                    while true; do
                        read -rp "Select > " kind_choice
                        kind_choice="${kind_choice//[[:space:]]/}"
                        echo ""
                        case "$kind_choice" in
                            0)
                                pick_dir=""
                                kind_choice_done=true
                                break
                                ;;
                            1)
                                pick_dir="$resolved_create_dir"
                                pick_kind="create"
                                break
                                ;;
                            2)
                                pick_dir="$resolved_delete_dir"
                                pick_kind="delete"
                                break
                                ;;
                            "")
                                ;;
                            *)
                                echo -e "${YELLOW}⚠️ 1~2 또는 0을 입력해 주세요.${NC}"
                                sleep 1
                                break
                                ;;
                        esac
                    done
                    [[ -z "$pick_dir" ]] && continue

                    if [[ $(_logger_count_log_files "$pick_dir") -eq 0 ]]; then
                        if [[ "$pick_kind" == "create" ]]; then
                            echo -e "${YELLOW}⚠️ 생성 로그가 없습니다.${NC}"
                        else
                            echo -e "${YELLOW}⚠️ 삭제 로그가 없습니다.${NC}"
                        fi
                        echo ""
                        sleep 1
                        continue
                    fi

                    unset LOGGER_LOG_PICK_ALL_PATHS LOGGER_LOG_PICK_PAGE
                    _logger_begin_log_subscreen
                    _logger_paint_log_file_pick_screen "$pick_dir" "$pick_kind" 0
                    pick_total=${#LOGGER_LOG_PICK_PATHS[@]}
                    local file_pick_done=false
                    local total_pick_pages=1
                    if (( ${#LOGGER_LOG_PICK_ALL_PATHS[@]} > 0 )); then
                        total_pick_pages=$(( (${#LOGGER_LOG_PICK_ALL_PATHS[@]} + LOGGER_RECENT_LOG_LIST_MAX - 1) / LOGGER_RECENT_LOG_LIST_MAX ))
                    fi
                    while [[ "$file_pick_done" != "true" ]]; do
                        read -rp "Select > " log_number
                        log_number="${log_number//[[:space:]]/}"
                        echo ""
                        if [[ "$log_number" == "0" ]]; then
                            unset LOGGER_LOG_PICK_PATHS LOGGER_LOG_PICK_ALL_PATHS LOGGER_LOG_PICK_PAGE
                            kind_choice_done=true
                            file_pick_done=true
                            break
                        fi
                        if [[ "$log_number" == "n" || "$log_number" == "N" ]]; then
                            if (( LOGGER_LOG_PICK_PAGE < total_pick_pages - 1 )); then
                                _logger_begin_log_subscreen
                                _logger_paint_log_file_pick_screen "$pick_dir" "$pick_kind" $((LOGGER_LOG_PICK_PAGE + 1))
                                pick_total=${#LOGGER_LOG_PICK_PATHS[@]}
                            else
                                echo -e "${YELLOW}⚠️ 마지막 페이지입니다.${NC}"
                                sleep 1
                                _logger_begin_log_subscreen
                                _logger_paint_log_file_pick_screen "$pick_dir" "$pick_kind" "$LOGGER_LOG_PICK_PAGE"
                                pick_total=${#LOGGER_LOG_PICK_PATHS[@]}
                            fi
                            continue
                        fi
                        if [[ "$log_number" == "p" || "$log_number" == "P" ]]; then
                            if (( LOGGER_LOG_PICK_PAGE > 0 )); then
                                _logger_begin_log_subscreen
                                _logger_paint_log_file_pick_screen "$pick_dir" "$pick_kind" $((LOGGER_LOG_PICK_PAGE - 1))
                                pick_total=${#LOGGER_LOG_PICK_PATHS[@]}
                            else
                                echo -e "${YELLOW}⚠️ 첫 페이지입니다.${NC}"
                                sleep 1
                                _logger_begin_log_subscreen
                                _logger_paint_log_file_pick_screen "$pick_dir" "$pick_kind" "$LOGGER_LOG_PICK_PAGE"
                                pick_total=${#LOGGER_LOG_PICK_PATHS[@]}
                            fi
                            continue
                        fi
                        if [[ ${pick_total:-0} -eq 0 ]]; then
                            echo -e "${YELLOW}⚠️ 확인할 로그 파일이 없습니다. (0 = 취소)${NC}"
                            sleep 1
                            _logger_begin_log_subscreen
                            _logger_paint_log_file_pick_screen "$pick_dir" "$pick_kind" "$LOGGER_LOG_PICK_PAGE"
                            pick_total=${#LOGGER_LOG_PICK_PATHS[@]}
                            continue
                        fi
                        if [[ -z "$log_number" || ! "$log_number" =~ ^[0-9]+$ ]] || (( log_number < 1 || log_number > pick_total )); then
                            local pick_hint="1~${pick_total} 또는 0"
                            if (( total_pick_pages > 1 )); then
                                pick_hint="${pick_hint}, n/p"
                            fi
                            echo -e "${YELLOW}⚠️ ${pick_hint}을(를) 입력해 주세요.${NC}"
                            sleep 1
                            _logger_begin_log_subscreen
                            _logger_paint_log_file_pick_screen "$pick_dir" "$pick_kind" "$LOGGER_LOG_PICK_PAGE"
                            pick_total=${#LOGGER_LOG_PICK_PATHS[@]}
                            continue
                        fi
                        selected_log="${LOGGER_LOG_PICK_PATHS[$((log_number - 1))]}"
                        if [[ -n "$selected_log" && -f "$selected_log" ]]; then
                            _logger_view_log_fullscreen "$selected_log" "📄 선택된 로그: $(basename "$selected_log")"
                            unset LOGGER_LOG_PICK_PATHS LOGGER_LOG_PICK_ALL_PATHS LOGGER_LOG_PICK_PAGE
                            kind_choice_done=true
                            file_pick_done=true
                            break
                        fi
                        echo -e "${YELLOW}⚠️ 해당 번호의 로그 파일을 찾을 수 없습니다.${NC}"
                        sleep 1
                        _logger_begin_log_subscreen
                        _logger_paint_log_file_pick_screen "$pick_dir" "$pick_kind" "$LOGGER_LOG_PICK_PAGE"
                        pick_total=${#LOGGER_LOG_PICK_PATHS[@]}
                    done
                done
                ;;
            0)
                return 0 ;;
        esac
    done
}