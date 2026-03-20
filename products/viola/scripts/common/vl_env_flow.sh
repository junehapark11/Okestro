#!/bin/bash
# vl_env_flow.sh - Auth/Bearer 환경 선택 및 설정
# 의존: lib/ui.sh, lib/env_check.sh, lib/token.sh (update_env_var_impl)

_DEPS_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_DEPS_PROJECT_ROOT="$(cd "${_DEPS_SCRIPT_DIR}/../.." && pwd)"
PROJECT_ROOT="${PROJECT_ROOT:-$_DEPS_PROJECT_ROOT}"

# update_env_var_impl: lib/token.sh에서 제공 (main.sh에서 token.sh 먼저 로드)

# --- Auth / Bearer 환경 설정 ---
setup_auth_environment() {
    echo "🔐 Auth 환경 설정 중..."

    if [[ "$DOMAIN" == "$DOMAIN_AUTH" ]] || [[ -z "$DOMAIN" ]]; then
        export DOMAIN="$DOMAIN_AUTH"
    else
        echo "   - 사용자 설정 DOMAIN 유지: $DOMAIN"
    fi

    if [[ -z "$TOKEN" ]]; then
        echo -e "${YELLOW}⚠️ Auth 환경에서는 TOKEN이 필요합니다.${NC}"
        echo ""
        echo -e ">> ${LIGHT_CYAN}환경설정으로 이동합니다...${NC}"
        sleep 6
        if declare -f env_settings_menu >/dev/null 2>&1; then
            env_settings_menu
            if [[ -n "${SCRIPT_DIR:-}" && -f "${SCRIPT_DIR}/config/env.sh" ]]; then
                source "${SCRIPT_DIR}/config/env.sh"
            fi
        else
            echo -e "${YELLOW}메뉴에서 102번을 선택해 환경 설정을 진행해주세요.${NC}"
        fi
    else
        if declare -f mask_secret >/dev/null 2>&1; then
            local preview
            preview=$(mask_secret "$TOKEN")
            echo "   - TOKEN이 설정되어 있습니다: $preview"
        else
            echo "   - TOKEN이 설정되어 있습니다: ${TOKEN:0:10}...${TOKEN: -10}"
        fi
        echo ""
        read -rp ">> 현 환경설정을 유지하시겠습니까? [1] 유지  [2] 변경 > " auth_keep
        if [[ "$auth_keep" == "2" ]]; then
            echo -e "\n>> ${LIGHT_CYAN}환경설정으로 이동합니다...${NC}"
            sleep 2
            if declare -f env_settings_menu >/dev/null 2>&1; then
                env_settings_menu
                if [[ -n "${SCRIPT_DIR:-}" && -f "${SCRIPT_DIR}/config/env.sh" ]]; then
                    source "${SCRIPT_DIR}/config/env.sh"
                fi
            else
                echo -e "${YELLOW}메뉴에서 102번을 선택해 환경 설정을 진행해주세요.${NC}"
            fi
        fi
    fi

    echo -e "\n${GREEN}✅ Auth 환경 준비 완료${NC}"
    sleep 3
}

setup_bearer_environment() {
    echo "🛡️ Bearer 환경 설정 중..."
    if [[ "$DOMAIN" == "$DOMAIN_AUTH" ]] || [[ -z "$DOMAIN" ]]; then
        export DOMAIN="$DOMAIN_AUTH"
    else
        echo "   - 사용자 설정 DOMAIN 유지: $DOMAIN"
    fi
    export TOKEN=""

    if [[ -z "${ACCESS_TOKEN:-$BEARER_TOKEN}" ]]; then
        echo -e "${YELLOW}⚠️ Bearer 환경에서는 ACCESS_TOKEN이 필요합니다.${NC}"
        echo ""
        echo -e ">> ${LIGHT_CYAN}환경설정으로 이동합니다...${NC}"
        sleep 6
        if declare -f env_settings_menu >/dev/null 2>&1; then
            env_settings_menu
            if [[ -n "${SCRIPT_DIR:-}" && -f "${SCRIPT_DIR}/config/env.sh" ]]; then
                source "${SCRIPT_DIR}/config/env.sh"
            fi
        else
            echo -e "${YELLOW}메뉴에서 102번을 선택해 환경 설정을 진행해주세요.${NC}"
        fi
    else
        local _jwt="${ACCESS_TOKEN:-$BEARER_TOKEN}"
        if declare -f mask_secret >/dev/null 2>&1; then
            local preview
            preview=$(mask_secret "$_jwt")
            echo "   - ACCESS_TOKEN이 설정되어 있습니다: $preview"
        else
            echo "   - ACCESS_TOKEN이 설정되어 있습니다: ${_jwt:0:10}...${_jwt: -10}"
        fi
        echo ""
        read -rp ">> 현 환경설정을 유지하시겠습니까? [1] 유지  [2] 변경 > " bearer_keep
        if [[ "$bearer_keep" == "2" ]]; then
            echo -e "\n>> ${LIGHT_CYAN}환경설정으로 이동합니다...${NC}"
            sleep 2
            if declare -f env_settings_menu >/dev/null 2>&1; then
                env_settings_menu
                if [[ -n "${SCRIPT_DIR:-}" && -f "${SCRIPT_DIR}/config/env.sh" ]]; then
                    source "${SCRIPT_DIR}/config/env.sh"
                fi
            else
                echo -e "${YELLOW}메뉴에서 102번을 선택해 환경 설정을 진행해주세요.${NC}"
            fi
        fi
    fi
    echo -e "\n${GREEN}✅ Bearer 환경 준비 완료${NC}"
    sleep 4
}

# --- 환경 선택 (Auth/Bearer) ---
select_environment() {
    while [[ -z "$ENVIRONMENT" ]]; do
        clear
        if declare -f print_header &>/dev/null 2>&1; then
            print_header
        fi
        echo -e "${CYAN}====================================================================${NC}\n"
        echo -e " 💎 K8S API Automation Test "
        echo -e "   ➤ 실행할 인증 환경을 아래에서 선택해주세요.\n"
        echo -e "${CYAN}====================================================================${NC}\n"

        echo -e "${CYAN} [1]${NC} Auth  ${CYAN}(Cookie Token)${NC}   - CMP version"
        echo -e "${CYAN} [2]${NC} Bearer ${CYAN}(Authorization Header)${NC} - Bootfactory version"
        echo ""
        echo -e "${CYAN} [0]${NC} 🔙 제품 선택으로 돌아가기"

        echo -e "\n${CYAN}--------------------------------------------------------------------${NC}"
        read -rp "➜ Select Env > " env_choice
        echo ""

        case "$env_choice" in
            1)
                ENVIRONMENT="Auth"
                if [[ "$BEARER_MODE_ENABLED" == "true" ]]; then
                    stop_token_refresh_daemon
                fi
                ;;
            2)
                ENVIRONMENT="Bearer"
                export BEARER_MODE_ENABLED="true"
                _env_file="${TOKEN_ENV_FILE:-${PROJECT_ROOT:-$_DEPS_PROJECT_ROOT}/config/env.sh}"
                if [[ -f "$_env_file" ]] && grep -q '^export BEARER_MODE_ENABLED=' "$_env_file"; then
                    if sed --version >/dev/null 2>&1; then
                        sed -i 's|^export BEARER_MODE_ENABLED=.*|export BEARER_MODE_ENABLED="true"|' "$_env_file"
                    else
                        sed -i '' 's|^export BEARER_MODE_ENABLED=.*|export BEARER_MODE_ENABLED="true"|' "$_env_file"
                    fi
                elif [[ -f "$_env_file" ]]; then
                    echo 'export BEARER_MODE_ENABLED="true"' >> "$_env_file"
                fi
                ;;
            0)
                echo -e "${GREEN}🔙 제품 선택 메뉴로 돌아갑니다.${NC}"
                export SUPPRESS_CLEANUP_MESSAGE=1
                if [[ "$BEARER_MODE_ENABLED" == "true" ]]; then
                    stop_token_refresh_daemon
                fi
                exit 0
                ;;
            *) echo -e "${RED}⚠ 잘못된 입력입니다!${NC}"
            sleep 1 ;;
        esac
    done

    export ENVIRONMENT
    echo -e "${GREEN}✅ 선택된 환경: $ENVIRONMENT${NC}"
    log_execution "환경 선택" "$ENVIRONMENT 환경 선택 완료"
    echo ""
    return 0
}

# --- 종료 시 정리 ---
cleanup_on_exit() {
    if [[ "$BEARER_MODE_ENABLED" == "true" ]]; then
        stop_token_refresh_daemon
    fi
    if [[ "${SUPPRESS_CLEANUP_MESSAGE:-}" != "1" ]]; then
        echo ""
        echo -e "${YELLOW}📋 프로그램 종료 중...${NC}"
        echo -e "${GREEN}✅ 정리 완료${NC}"
    fi
    exit 0
}
