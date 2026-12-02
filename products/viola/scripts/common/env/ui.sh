#!/bin/bash
# Viola 환경 설정 마법사 — 화면 UI (clear·단계 안내·환경 요약 블록·입력 처리)
# main.sh 가 source 한다 (순서: ui → store → steps → wizard). 직접 실행하지 않는다.

_vl_env_wizard_clear() {
    clear 2>/dev/null || true
    printf '\033[3J\033[H\033[2J' 2>/dev/null || true
}

# 공통 헤더 출력
_vl_env_print_header() {
    declare -f print_header &>/dev/null 2>&1 && print_header
}

# 단계 입력 옵션 안내
_print_step_options() {
    echo -e "   💡 ${CYAN}[Enter]${NC}: 현재값 유지
      ${CYAN}[입력]${NC}: 새값 변경
      ${CYAN}[b]${NC}: 이전 항목으로
      ${CYAN}[q]${NC}: 취소"
}

# 단계 옵션·배너 안내
_print_env_wizard_preamble() {
    _print_step_options
    echo ""
    echo "❯❯❯❯ VIOLA 환경변수를 설정합니다"
    echo ""
}

# 단계 입력 메타키 (b=이전, q=취소)
_step_input_handle() {
    local input="${1:-}"
    [[ "$input" == "b" || "$input" == "B" ]] && return 2
    [[ "$input" == "q" || "$input" == "Q" ]] && return 3
    return 0
}

# env.sh 저장 완료 안내
_print_env_saved_message() {
    echo -e "\n✅ config/env.sh 저장 완료"
}

# 현재값 유지 안내
_print_keep_message() {
    local label="$1"
    local suffix="${2:-}"
    echo -e "\n✅ 현재 ${label} 유지합니다.${suffix}"
}

# 요약 키·값 한 줄
_vl_env_print_kv_line() {
    local _k="$1" _v="${2:-}"
    if [[ -z "$_v" ]]; then
        printf '   %-20s: %b%s%b\n' "$_k" "${YELLOW}" "(not set)" "${NC}"
    else
        printf '   %-20s: %b%s%b\n' "$_k" "${LIGHT_MAGENTA}" "$_v" "${NC}"
    fi
}

# 조회된 사용자 정보 블록
_vl_env_print_user_info_block() {
    echo "🔎 사용자 정보"
    local _k
    for _k in USER_ID USER_EMAIL USER_NAME; do
        _vl_env_print_kv_line "$_k" "${!_k:-}"
    done
}

# 라벨 표시 폭 (터미널 기준: ASCII 1칸, 한글 등 3바이트 문자 2칸)
_vl_env_display_width() {
    local s="$1" bytes ascii nonascii stripped
    local LC_ALL=C
    bytes=${#s}
    stripped="${s//[$'\x80'-$'\xff']/}"
    ascii=${#stripped}
    nonascii=$((bytes - ascii))
    echo $((ascii + nonascii / 3 * 2))
}

# 라벨 목록 중 가장 넓은 표시 폭
_vl_env_label_width() {
    local max=0 w label
    for label in "$@"; do
        w=$(_vl_env_display_width "$label")
        (( w > max )) && max=$w
    done
    echo "$max"
}

# 요약 한 줄 ($1=라벨, $2=값, $3=라벨 정렬 폭 — 빈 값=(not set))
_vl_env_summary_line() {
    local _key="$1"
    local _val="${2:-}"
    local _width="${3:-0}"
    local _pad=$(( _width - $(_vl_env_display_width "$_key") ))
    (( _pad < 0 )) && _pad=0
    if [[ -z "$_val" ]]; then
        printf '   • %s%*s: %b%s%b\n' "$_key" "$_pad" "" "${YELLOW}" "(not set)" "${NC}"
    else
        printf '   • %s%*s: %b%s%b\n' "$_key" "$_pad" "" "${LIGHT_MAGENTA}" "$_val" "${NC}"
    fi
}

# 현재 환경변수 요약 블록
_print_current_env_block() {
    declare -f vl_normalize_portal_auth_env &>/dev/null && vl_normalize_portal_auth_env
    echo "📍 제품: VIOLA ｜ 인증 방식: $(vl_auth_kind_label "${ENVIRONMENT:-}") ｜ 환경 설정"
    echo ""
    echo "📌 현재 설정된 환경변수"
    echo ""

    local _gen="${SOLUTION_VERSION:-}" _svp="${SOLUTION_VERSION_VIOLA:-}"
    if [[ -n "$_gen" && "$_gen" != v* ]]; then
        _gen="v${_gen}"
    fi
    if [[ -n "$_svp" && "$_svp" != v* ]]; then
        _svp="v${_svp}"
    fi

    local _tok=""
    if [[ "${ENVIRONMENT:-}" == "Bearer" ]]; then
        _tok="${ACCESS_TOKEN:-${BEARER_TOKEN:-}}"
    else
        _tok="${AUTH_COOKIE:-${TOKEN:-}}"
    fi
    [[ -n "$_tok" ]] && _tok="$(preview_secret "$_tok")"

    local _cluster_disp=""
    if [[ -n "${X_PROVIDER_NAME:-}" && -n "${X_PROVIDER_ID:-}" ]]; then
        _cluster_disp="${X_PROVIDER_NAME} (${X_PROVIDER_ID})"
    elif [[ -n "${X_PROVIDER_NAME:-}" ]]; then
        _cluster_disp="${X_PROVIDER_NAME}"
    elif [[ -n "${X_PROVIDER_ID:-}" ]]; then
        _cluster_disp="(${X_PROVIDER_ID})"
    fi

    # 전체 라벨 중 가장 넓은 폭에 맞춰 ':' 위치를 한 줄로 맞춤
    local _lw
    _lw=$(_vl_env_label_width "솔루션 버전" "비올라 솔루션 버전" "포탈 주소" "사용자 ID" \
        "사용자 EMAIL" "토큰" "BIZ-CLUSTER" "네임스페이스" "HARBOR REPO")

    _vl_env_summary_line "솔루션 버전"       "$_gen" "$_lw"
    _vl_env_summary_line "비올라 솔루션 버전" "$_svp" "$_lw"
    echo ""
    _vl_env_summary_line "포탈 주소"         "$(_vl_domain_host)" "$_lw"
    _vl_env_summary_line "사용자 ID"         "${USER_ID:-}" "$_lw"
    _vl_env_summary_line "사용자 EMAIL"      "${USER_EMAIL:-}" "$_lw"
    _vl_env_summary_line "토큰"             "$_tok" "$_lw"
    echo ""
    _vl_env_summary_line "BIZ-CLUSTER"      "$_cluster_disp" "$_lw"
    _vl_env_summary_line "네임스페이스"      "${NAMESPACE:-}" "$_lw"
    _vl_env_summary_line "HARBOR REPO"      "${IMAGE_A:-}" "$_lw"
    echo ""
    ui_divider thin
    echo ""
}

