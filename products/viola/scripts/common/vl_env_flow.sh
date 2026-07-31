#!/bin/bash
# Viola — Auth/Bearer 선택 전후 흐름 (의존: lib/ui.sh, lib/env_check.sh, lib/token.sh)

_DEPS_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_DEPS_PROJECT_ROOT="$(cd "${_DEPS_SCRIPT_DIR}/../.." && pwd)"
PROJECT_ROOT="${PROJECT_ROOT:-$_DEPS_PROJECT_ROOT}"

# ENVIRONMENT(Auth/Bearer) → 화면 표시명 Cookie/Token
vl_auth_kind_label() {
  case "${1:-${ENVIRONMENT:-}}" in
    Auth) printf '%s' "Cookie" ;;
    Bearer) printf '%s' "Token" ;;
    *) printf '%s' "?" ;;
  esac
}

# 구 export TOKEN= → AUTH_COOKIE (포털 변수명 통일)
vl_normalize_portal_auth_env() {
  if [[ -z "${AUTH_COOKIE:-}" && -n "${TOKEN:-}" ]]; then
    export AUTH_COOKIE="$TOKEN"
  fi
}

# Auth: DOMAIN 정리 후 AUTH_COOKIE 없으면 마법사만, 있으면 1·2·0(한 자리) 메뉴
setup_auth_environment() {
    if [[ "$DOMAIN" == "$DOMAIN_AUTH" ]] || [[ -z "$DOMAIN" ]]; then
        export DOMAIN="$DOMAIN_AUTH"
    else
        echo "   - 사용자 설정 DOMAIN 유지: $DOMAIN"
    fi

    vl_normalize_portal_auth_env
    if [[ -z "${AUTH_COOKIE:-}" ]]; then
        echo "📍 제품: VIOLA ｜ 인증 방식: $(vl_auth_kind_label "${ENVIRONMENT:-Auth}") ｜ 환경 설정"
        echo ""
        echo -e "${YELLOW}⚠️ AUTH_COOKIE가 설정되어 있지 않습니다.${NC}"
        echo -e "${LIGHT_CYAN}   환경 설정 화면으로 이동합니다.${NC}"
        sleep 6
        if declare -f env_settings_menu >/dev/null 2>&1; then
            env_settings_menu
            if [[ -n "${SCRIPT_DIR:-}" && -f "${SCRIPT_DIR}/config/env.sh" ]]; then
                source "${SCRIPT_DIR}/config/env.sh"
                vl_normalize_portal_auth_env
            fi
        else
            echo -e "${YELLOW}메뉴에서 102번을 선택해 환경 설정을 진행해주세요.${NC}"
        fi
    else
        while true; do
            clear
            if declare -f print_header &>/dev/null 2>&1; then
                print_header
            fi
            local _esm_ret=0
            echo "📍 제품: VIOLA ｜ 인증 방식: $(vl_auth_kind_label "${ENVIRONMENT:-Auth}") ｜ 환경 설정"
            echo ""
            local preview
            preview=$(preview_secret "${AUTH_COOKIE:-}")
            printf '   - AUTH_COOKIE: %b%s%b\n' "${LIGHT_MAGENTA}" "$preview" "${NC}"
            echo ""
            echo -e " ${CYAN}[1]${NC} 새로운 설정 적용"
            echo -e " ${CYAN}[2]${NC} 기존 설정 유지"
            echo ""
            echo -e " ${CYAN}[0]${NC} 이전 메뉴로 돌아가기"
            echo ""
            read -rp "Select> " auth_keep
            auth_keep="${auth_keep//[[:space:]]/}"
            [[ "$auth_keep" == "０" ]] && auth_keep="0"
            [[ "$auth_keep" == "１" ]] && auth_keep="1"
            [[ "$auth_keep" == "２" ]] && auth_keep="2"
            if [[ ! "$auth_keep" =~ ^[012]$ ]]; then
                echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
                sleep 1
                continue
            fi
            case "$auth_keep" in
                1)
                    echo -e "\n>> ${LIGHT_CYAN}환경설정으로 이동합니다...${NC}"
                    sleep 2
                    if declare -f env_settings_menu >/dev/null 2>&1; then
                        env_settings_menu
                        _esm_ret=$?
                        if [[ -n "${SCRIPT_DIR:-}" && -f "${SCRIPT_DIR}/config/env.sh" ]]; then
                            source "${SCRIPT_DIR}/config/env.sh"
                            vl_normalize_portal_auth_env
                        fi
                        if [[ "$_esm_ret" -eq 2 ]]; then
                            continue
                        fi
                    else
                        echo -e "${YELLOW}메뉴에서 102번을 선택해 환경 설정을 진행해주세요.${NC}"
                    fi
                    break
                    ;;
                2)
                    break
                    ;;
                0)
                    unset ENVIRONMENT
                    echo -e "\n${LIGHT_CYAN}🔙 인증 환경 선택으로 돌아갑니다.${NC}"
                    sleep 2
                    return 0
                    ;;
                *)
                    echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
                    sleep 1
                    ;;
            esac
        done
    fi

    echo -e "\n${GREEN}✅ Auth 환경 준비 완료${NC}"
    sleep 3
}

# Bearer: 쿠키 비우고 ACCESS_TOKEN 없으면 마법사만, 있으면 Auth와 동일 1·2·0 메뉴
setup_bearer_environment() {
    if [[ "$DOMAIN" == "$DOMAIN_AUTH" ]] || [[ -z "$DOMAIN" ]]; then
        export DOMAIN="$DOMAIN_AUTH"
    else
        echo "   - 사용자 설정 DOMAIN 유지: $DOMAIN"
    fi
    export AUTH_COOKIE="" TOKEN=""

    if [[ -z "${ACCESS_TOKEN:-$BEARER_TOKEN}" ]]; then
        echo "📍 제품: VIOLA ｜ 인증 방식: $(vl_auth_kind_label "${ENVIRONMENT:-Bearer}") ｜ 환경 설정"
        echo ""
        echo -e "${YELLOW}⚠️ ACCESS_TOKEN이 설정되어 있지 않습니다.${NC}"
        echo -e "${LIGHT_CYAN}   환경 설정 화면으로 이동합니다.${NC}"
        sleep 6
        if declare -f env_settings_menu >/dev/null 2>&1; then
            env_settings_menu
            if [[ -n "${SCRIPT_DIR:-}" && -f "${SCRIPT_DIR}/config/env.sh" ]]; then
                source "${SCRIPT_DIR}/config/env.sh"
                export AUTH_COOKIE="" TOKEN=""
            fi
        else
            echo -e "${YELLOW}메뉴에서 102번을 선택해 환경 설정을 진행해주세요.${NC}"
        fi
    else
        while true; do
            clear
            if declare -f print_header &>/dev/null 2>&1; then
                print_header
            fi
            local _esm_ret=0
            echo "📍 제품: VIOLA ｜ 인증 방식: $(vl_auth_kind_label "${ENVIRONMENT:-Bearer}") ｜ 환경 설정"
            echo ""
            local _jwt="${ACCESS_TOKEN:-$BEARER_TOKEN}"
            local preview
            preview=$(preview_secret "$_jwt")
            printf '   - ACCESS_TOKEN: %b%s%b\n' "${LIGHT_MAGENTA}" "$preview" "${NC}"
            echo ""
            echo -e " ${CYAN}[1]${NC} 새로운 설정 적용"
            echo -e " ${CYAN}[2]${NC} 기존 설정 유지"
            echo ""
            echo -e " ${CYAN}[0]${NC} 이전 메뉴로 돌아가기"
            echo ""
            read -rp "Select> " bearer_keep
            bearer_keep="${bearer_keep//[[:space:]]/}"
            [[ "$bearer_keep" == "０" ]] && bearer_keep="0"
            [[ "$bearer_keep" == "１" ]] && bearer_keep="1"
            [[ "$bearer_keep" == "２" ]] && bearer_keep="2"
            if [[ ! "$bearer_keep" =~ ^[012]$ ]]; then
                echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
                sleep 1
                continue
            fi
            case "$bearer_keep" in
                1)
                    echo -e "\n>> ${LIGHT_CYAN}환경설정으로 이동합니다...${NC}"
                    sleep 2
                    if declare -f env_settings_menu >/dev/null 2>&1; then
                        env_settings_menu
                        _esm_ret=$?
                        if [[ -n "${SCRIPT_DIR:-}" && -f "${SCRIPT_DIR}/config/env.sh" ]]; then
                            source "${SCRIPT_DIR}/config/env.sh"
                            export AUTH_COOKIE="" TOKEN=""
                        fi
                        if [[ "$_esm_ret" -eq 2 ]]; then
                            continue
                        fi
                    else
                        echo -e "${YELLOW}메뉴에서 102번을 선택해 환경 설정을 진행해주세요.${NC}"
                    fi
                    break
                    ;;
                2)
                    break
                    ;;
                0)
                    unset ENVIRONMENT
                    echo -e "\n${LIGHT_CYAN}🔙 인증 환경 선택으로 돌아갑니다.${NC}"
                    sleep 2
                    return 0
                    ;;
                *)
                    echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
                    sleep 1
                    ;;
            esac
        done
    fi
    echo -e "\n${GREEN}✅ Bearer 환경 준비 완료${NC}"
    sleep 4
}

# ENVIRONMENT를 Auth/Bearer로 확정; 0은 제품 선택으로 돌아가며 exit 0
select_environment() {
    while [[ -z "$ENVIRONMENT" ]]; do
        clear
        if declare -f print_header &>/dev/null 2>&1; then
            print_header
        fi
        echo "📍 제품: VIOLA ｜ 인증 방식 선택"
        echo ""
        echo -e "  ${CYAN}[1]${NC} Cookie 기반 인증 (CMP)"
        echo -e "  ${CYAN}[2]${NC} Bearer Token 인증 (Bootfactory)"
        echo ""
        echo -e "  ${CYAN}[0]${NC} 🔙 제품 선택으로 돌아가기"
        echo ""
        read -rp "Select> " env_choice
        env_choice="${env_choice//[[:space:]]/}"
        [[ "$env_choice" == "０" ]] && env_choice="0"
        [[ "$env_choice" == "１" ]] && env_choice="1"
        [[ "$env_choice" == "２" ]] && env_choice="2"
        if [[ ! "$env_choice" =~ ^[012]$ ]]; then
            echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
            sleep 1
            continue
        fi
        echo ""

        case "$env_choice" in
            1)
                ENVIRONMENT="Auth"
                if [[ "${BEARER_MODE_ENABLED:-}" == "true" ]] && declare -f stop_token_refresh_daemon >/dev/null 2>&1; then
                    stop_token_refresh_daemon
                fi
                export BEARER_MODE_ENABLED="false"
                _env_file="${TOKEN_ENV_FILE:-${PROJECT_ROOT:-$_DEPS_PROJECT_ROOT}/config/env.sh}"
                if [[ -f "$_env_file" ]] && grep -q '^export BEARER_MODE_ENABLED=' "$_env_file"; then
                    if sed --version >/dev/null 2>&1; then
                        sed -i 's|^export BEARER_MODE_ENABLED=.*|export BEARER_MODE_ENABLED="false"|' "$_env_file"
                    else
                        sed -i '' 's|^export BEARER_MODE_ENABLED=.*|export BEARER_MODE_ENABLED="false"|' "$_env_file"
                    fi
                elif [[ -f "$_env_file" ]]; then
                    echo 'export BEARER_MODE_ENABLED="false"' >> "$_env_file"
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
            *)
                echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
                sleep 1
                ;;
        esac
    done

    export ENVIRONMENT
    log_execution "환경 선택" "$ENVIRONMENT 환경 선택 완료"
    clear
    if declare -f print_header &>/dev/null 2>&1; then
        print_header
    fi
    return 0
}

# 종료 시 Bearer 토큰 데몬 정리 후 프로세스 종료 (Cookie/Auth 모드는 데몬 미사용)
cleanup_on_exit() {
    if [[ "${BEARER_MODE_ENABLED:-}" == "true" ]] && \
       ! { declare -f portal_cookie_auth_active &>/dev/null && portal_cookie_auth_active; }; then
        stop_token_refresh_daemon
    fi
    if [[ "${SUPPRESS_CLEANUP_MESSAGE:-}" != "1" ]]; then
        echo ""
        echo -e "${YELLOW}📋 프로그램 종료 중...${NC}"
        echo -e "${GREEN}✅ 정리 완료${NC}"
    fi
    exit 0
}