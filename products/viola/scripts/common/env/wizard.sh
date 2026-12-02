#!/bin/bash
# Viola 환경 설정 마법사 — 단계 실행 루프 (env_settings_menu)
# main.sh 가 source 한다 (순서: ui → store → steps → wizard). 직접 실행하지 않는다.

# --- 마법사 실행 ---

# 마법사 단계 제목
_vl_env_step_title() {
    case "$1" in
        token)    echo "AUTH_COOKIE (Auth)" ;;
        user)     echo "사용자 ID" ;;
        provider) echo "클러스터 선택" ;;
        namespace) echo "네임스페이스" ;;
        image)    echo "HARBOR REPO" ;;
    esac
}

# 마법사 단계 1건 실행
_vl_env_run_wizard_step() {
    local sdir="$1" total_steps="$2" step_num="$3" step_key="$4"
    local step_ret=0

    case "$step_key" in
        domain)
            change_domain "$sdir" "$total_steps" || step_ret=$?
            ;;
        token|user|provider|namespace|image)
            echo -e "📝 [${step_num}/${total_steps}] ${BLUE}$(_vl_env_step_title "$step_key")${NC}"
            echo ""
            case "$step_key" in
                token)     change_token "$sdir" || step_ret=$? ;;
                user)      change_user_and_password "$sdir" || step_ret=$? ;;
                provider)  change_provider_id "$sdir" || step_ret=$? ;;
                namespace) change_namespace "$sdir" || step_ret=$? ;;
                image)     change_image_repo "$sdir" || step_ret=$? ;;
            esac
            ;;
    esac
    return "$step_ret"
}

# DOMAIN부터 순차 환경 설정 마법사
env_settings_menu() {
    local sdir="${PROJECT_ROOT:-$SCRIPT_DIR}"
    if [[ -z "$sdir" ]]; then
        _BOOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        sdir="$(cd "${_BOOT_DIR}/../.." && pwd)"
        unset _BOOT_DIR
    fi
    _ENV_LOGGER_LIB="${LIB_ROOT:-$(cd "$sdir/../../lib" 2>/dev/null && pwd)}"
    if [[ -n "$_ENV_LOGGER_LIB" && -f "${_ENV_LOGGER_LIB}/logger.sh" ]]; then
        source "${_ENV_LOGGER_LIB}/logger.sh"
    fi
    unset _ENV_LOGGER_LIB

    if [[ ! -f "${VL_CONFIG_DIR:-$sdir/config}/env.sh" ]]; then
        echo "❌ 환경 설정 파일을 찾을 수 없습니다: $sdir/config/env.sh" 1>&2
        return 1
    fi
    source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"

    log_execution "환경 설정 변경" "환경 설정 순차 진행 (Domain부터)"

    local -a step_keys
    if [[ "$ENVIRONMENT" == "Auth" ]]; then
        step_keys=(domain token user provider namespace image)
    else
        step_keys=(domain user provider namespace image)
    fi
    local total_steps=${#step_keys[@]}
    local current_step=1

    while [[ "$current_step" -le "$total_steps" ]]; do
        [[ -f "${VL_CONFIG_DIR:-$sdir/config}/env.sh" ]] && source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
        _vl_env_wizard_clear
        _vl_env_print_header
        _print_current_env_block
        _print_env_wizard_preamble

        local step_ret=0
        _vl_env_run_wizard_step "$sdir" "$total_steps" "$current_step" "${step_keys[$((current_step - 1))]}" || step_ret=$?

        [[ -f "${VL_CONFIG_DIR:-$sdir/config}/env.sh" ]] && source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"

        if [[ "$step_ret" -eq 2 ]]; then
            if [[ "$current_step" -gt 1 ]]; then
                current_step=$((current_step - 1))
            else
                _vl_env_wizard_clear
                return 2
            fi
        elif [[ "$step_ret" -eq 3 ]]; then
            echo -e "\n   ${YELLOW}⚠️ 환경 설정을 취소하고 이전 화면으로 돌아갑니다.${NC}"
            sleep 2
            return 2
        else
            local _done_key="${step_keys[$((current_step - 1))]}"
            if [[ "$ENVIRONMENT" == "Auth" && "$_done_key" == "token" ]] \
                || [[ "$ENVIRONMENT" == "Bearer" && "$_done_key" == "user" ]]; then
                _vl_capture_solution_version || true
            fi
            current_step=$((current_step + 1))
        fi
    done

    _vl_env_wizard_clear
    _vl_env_print_header
    _print_current_env_block
    echo "✅ 환경 설정이 완료되었습니다."
    sleep 3
}
