#!/bin/bash
# Viola K8s API 자동화 — 순차 입력 마법사 (config/env.sh 반영)

# PROJECT_ROOT / SCRIPT_DIR (미설정 시 이 스크립트 기준으로 보정)
if [[ -z "${PROJECT_ROOT:-}" ]]; then
    _BOOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    export PROJECT_ROOT="$(cd "${_BOOT_DIR}/../.." && pwd)"
    unset _BOOT_DIR
fi
SCRIPT_DIR="${SCRIPT_DIR:-$PROJECT_ROOT}"
export SCRIPT_DIR

# --- 마법사 공통 UI (단계 입력 전 안내) ---

# [Enter]/입력/[b]/[q] 안내 출력
_print_step_options() {
    echo -e "   💡 ${CYAN}[Enter]${NC}: 현재값 유지
      ${CYAN}[입력]${NC}: 새값 변경
      ${CYAN}[b]${NC}: 이전 항목으로
      ${CYAN}[q]${NC}: 취소"
}

# 옵션 안내 + "VIOLA 환경변수를 설정합니다" 배너 (완료 전용 요약 화면에서는 미호출)
_print_env_wizard_preamble() {
    _print_step_options
    echo ""
    echo "❯❯❯❯ VIOLA 환경변수를 설정합니다"
    echo ""
}

# NAMESPACE 단계 직전 Pre-Condition 안내
_print_namespace_precondition_hint() {
    echo "   >> [Pre-Condition] VIOLA에서 NAMESPACE 사전 생성 필요"
    echo ""
}

# 단계 입력 메타키: b→2(이전), q→3(취소), 그 외→0. (DOMAIN 입력은 $? 직접 저장 권장)
_step_input_handle() {
    local input="${1:-}"
    [[ "$input" == "b" || "$input" == "B" ]] && return 2
    [[ "$input" == "q" || "$input" == "Q" ]] && return 3
    return 0
}

# preview_secret 미로드 시 동일 축약 규칙(SECRET_PREVIEW_*)
_secret_preview_trunc() {
    local s="${1:-}"
    if [[ -z "$s" ]]; then
        echo "(empty)"
        return
    fi
    local h="${SECRET_PREVIEW_HEAD_LEN:-25}"
    local t="${SECRET_PREVIEW_TAIL_LEN:-25}"
    [[ "$h" =~ ^[0-9]+$ ]] && (( h >= 1 )) || h=25
    [[ "$t" =~ ^[0-9]+$ ]] && (( t >= 1 )) || t=25
    local len=${#s}
    local max=$(( h + 3 + t ))
    if (( len <= max )); then
        printf '%s' "$s"
    else
        printf '%s' "${s:0:$h}...${s: -$t}"
    fi
}

# 토큰/비밀 한 줄 표시 — 있으면 preview_secret, 없으면 _secret_preview_trunc
_secret_preview_line() {
    local s="$1"
    if declare -f preview_secret >/dev/null 2>&1; then
        preview_secret "$s"
    else
        _secret_preview_trunc "$s"
    fi
}

# env.sh 저장 완료 안내
_print_env_saved_message() {
    echo -e "\n${GREEN}✅ 설정이 config/env.sh 파일에 저장되었습니다.${NC}"
}

# $1=항목명(조사 포함), $2=추가 문구(옵션)
_print_keep_message() {
    local label="$1"
    local suffix="${2:-}"
    echo -e "\n${GREEN}✅ 현재 ${label} 유지합니다.${suffix}${NC}"
}

# DOMAIN 입력값 검사: http(s) 스킴·비어 있지 않은 호스트 (경로 접미는 change_domain에서 보정)
is_valid_viola_domain_input() {
    local d="$1"
    [[ -z "$d" ]] && return 1
    [[ "$d" == *[[:space:]]* ]] && return 1
    if [[ "$d" == https://* ]]; then
        [[ -n "${d#https://}" ]] || return 1
    elif [[ "$d" == http://* ]]; then
        [[ -n "${d#http://}" ]] || return 1
    else
        return 1
    fi
    return 0
}

# DOMAIN 단계 화면 전체 재출력. $1=sdir, $2=total_steps (검증 실패 후 재입력용)
_vl_redraw_domain_wizard_screen() {
    local sdir="$1"
    local total_steps="${2:-}"
    [[ -f "$sdir/config/env.sh" ]] && source "$sdir/config/env.sh"
    clear
    if declare -f print_header &>/dev/null 2>&1; then
        print_header
    fi
    _print_current_env_block
    _print_env_wizard_preamble
    if [[ -n "$total_steps" ]]; then
        echo -e "📝 [1/$total_steps] ${BLUE}DOMAIN${NC}"
    else
        echo -e "📝 ${BLUE}DOMAIN${NC}"
    fi
    echo ""
    printf '현재 DOMAIN: %b%s%b\n' "${LIGHT_MAGENTA}" "$DOMAIN" "${NC}"
    echo ""
}

# --- 마법사 단계별 change_* (인자: $1=sdir 프로젝트 루트) ---

# DOMAIN 입력·검증·env 반영·선택적 /etc/hosts. $2=total_steps(재그리기용)
# 반환: 0 완료/유지, 2 이전(첫 단계 b → 호출측), 3 취소
change_domain() {
    local sdir="$1"
    local total_steps="${2:-}"
    if [[ -n "$total_steps" ]]; then
        echo -e "📝 [1/$total_steps] ${BLUE}DOMAIN${NC}"
    else
        echo -e "📝 ${BLUE}DOMAIN${NC}"
    fi
    echo ""
    printf '현재 DOMAIN: %b%s%b\n' "${LIGHT_MAGENTA}" "$DOMAIN" "${NC}"
    echo ""
    local new_domain=""
    while true; do
        read -r -p "   ✏️ 새로운 DOMAIN 입력(ex: https://bqa.cmp.console.okestro.cloud ) > " new_domain
        _step_input_handle "$new_domain"
        local _step_h=$?
        if [[ "$_step_h" -eq 2 ]]; then
            return 2
        fi
        if [[ "$_step_h" -eq 3 ]]; then
            return 3
        fi
        if [[ -z "$new_domain" ]]; then
            _print_keep_message "DOMAIN을"
            sleep 2
            return 0
        fi
        if ! is_valid_viola_domain_input "$new_domain"; then
            echo ""
            echo -e "${YELLOW}DOMAIN 형식 오류: http:// 또는 https://로 시작해야 합니다${NC}"
            echo ""
            sleep 2
            _vl_redraw_domain_wizard_screen "$sdir" "$total_steps"
            continue
        fi
        break
    done
    local suffix="/v1/viola/admin/v1/k8s"
    local processed_domain="$new_domain"
    processed_domain="${processed_domain%/}"
    if [[ "$processed_domain" != *"$suffix"* ]]; then
        processed_domain="$processed_domain$suffix"
    fi

    export DOMAIN="$processed_domain"
    update_env_var_impl "DOMAIN_AUTH" "$processed_domain" "$sdir/config/env.sh"
    update_env_var_impl "DOMAIN" "$processed_domain" "$sdir/config/env.sh"
    echo -e "\n${GREEN}✅ DOMAIN이 변경되었습니다:${NC} $DOMAIN "
    log_execution "DOMAIN 변경" "DOMAIN을 $processed_domain으로 변경"
    _print_env_saved_message
    source "$sdir/config/env.sh"
    echo ""
    echo ">> Viola 자동화 스크립트를 실행하기 위해 /etc/hosts에 최초 등록이 필요합니다."
    read -r -p "   현재 DOMAIN 호스트를 /etc/hosts에 추가하시겠습니까? (y/N): " add_hosts_choice
    if [[ "$add_hosts_choice" == "y" || "$add_hosts_choice" == "Y" || "$add_hosts_choice" == "yes" || "$add_hosts_choice" == "Yes" ]]; then
        local domain_url="$new_domain"
        local domain_host="${domain_url#*://}"
        domain_host="${domain_host%%/*}"
        domain_host="${domain_host%%:*}"
        if [[ -z "$domain_host" ]]; then
            echo -e "${YELLOW}⚠️ DOMAIN 호스트명을 파싱하지 못했습니다. (/etc/hosts 추가 건너뜀)${NC}"
        else
            read -r -p ">> Viola의 VIP or Master Node 1번의 IP를 입력해주세요 (ex: 10.0.0.10): " host_ip
            if [[ -z "$host_ip" ]]; then
                echo -e "${YELLOW}⚠️ IP가 비어 있습니다. (/etc/hosts 추가 건너뜀)${NC}"
            else
                local entry="$host_ip $domain_host"
                if grep -qE "^[[:space:]]*${host_ip}[[:space:]]+${domain_host}(\\s|$)" /etc/hosts 2>/dev/null; then
                    echo -e "${YELLOW}⚠️ 동일한 항목이 이미 /etc/hosts에 존재합니다: $entry${NC}"
                else
                    if grep -qE "^[[:space:]]*[^#].*[[:space:]]${domain_host}(\\s|$)" /etc/hosts 2>/dev/null; then
                        echo -e "${YELLOW}⚠️ /etc/hosts에 ${domain_host}가 다른 IP로 이미 존재합니다. 새 항목을 추가합니다.${NC}"
                    fi
                    if [[ -w "/etc/hosts" ]]; then
                        echo "$entry" >> /etc/hosts && echo -e "${GREEN}✅ /etc/hosts에 추가됨: $entry${NC}" || echo -e "${RED}❌ /etc/hosts 추가 실패${NC}"
                    else
                        echo "$entry" | tee -a /etc/hosts >/dev/null && echo -e "${GREEN}✅ /etc/hosts에 추가됨: $entry${NC}" || echo -e "${RED}❌ /etc/hosts 추가 실패 (sudo 권한 필요)${NC}"
                    fi
                    log_execution "/etc/hosts 추가" "$entry 추가"
                fi
            fi
        fi
    fi
    sleep 3
}

# USER_ID/USER_EMAIL(및 Bearer 시 PASSWORD)·선택 시 my-page 등으로 프로필 동기화
# 반환: _step_input_handle 동일 (2 이전, 3 취소)
change_user_and_password() {
    local sdir="$1"
    if [[ "$ENVIRONMENT" == "Bearer" ]]; then
        printf '현재 USER_ID: %b%s%b\n' "${LIGHT_MAGENTA}" "$USER_ID" "${NC}"
        echo ""
        read -r -p "   ✏️ 새로운 USER_ID 입력 > " new_user_input
    else
        printf '현재 USER_EMAIL: %b%s%b\n' "${LIGHT_MAGENTA}" "$USER_EMAIL" "${NC}"
        echo ""
        read -r -p "   ✏️ 새로운 USER_EMAIL 입력 > " new_user_input
    fi

    _step_input_handle "$new_user_input" || return $?
    local user_typed_new_value=0
    if [[ -z "$new_user_input" ]]; then
        if [[ "$ENVIRONMENT" == "Bearer" ]]; then
            new_user_input="${USER_ID:-}"
        else
            new_user_input="${USER_EMAIL:-}"
        fi
    else
        user_typed_new_value=1
    fi
    
    if [[ "$user_typed_new_value" -eq 1 ]]; then
        if [[ "$ENVIRONMENT" == "Bearer" ]]; then
            export USER_ID="$new_user_input"
            update_env_var_impl "USER_ID" "$new_user_input" "$sdir/config/env.sh"
        else
            export USER_EMAIL="$new_user_input"
            update_env_var_impl "USER_EMAIL" "$new_user_input" "$sdir/config/env.sh"
            if [[ -z "${USER_ID:-}" ]]; then
                export USER_ID="$new_user_input"
                update_env_var_impl "USER_ID" "$new_user_input" "$sdir/config/env.sh"
            fi
        fi
        echo -e "\n${GREEN}✅ 사용자 식별 정보가 변경되었습니다.${NC} : $new_user_input"
        _print_env_saved_message
        log_execution "USER 정보 변경" "ENV=${ENVIRONMENT}, 입력=${new_user_input}"
        source "$sdir/config/env.sh"
        if [[ "$ENVIRONMENT" == "Bearer" ]]; then
            echo ""
            printf '현재 PASSWORD: %b%s%b\n' "${LIGHT_MAGENTA}" "$(_secret_preview_line "$PASSWORD")" "${NC}"
            echo ""
            echo "   >> [참고] 개발자 도구 켠 상태 > 로그인 > Network > issue API > Payload > password 값"
            echo ""
            read -r -p "   ✏️ 새로운 PASSWORD 입력 > " new_password
            if [[ -n "$new_password" ]]; then
                export PASSWORD="$new_password"
                if grep -q '^export PASSWORD=' "$sdir/config/env.sh"; then
                    update_env_var_impl "PASSWORD" "$new_password" "$sdir/config/env.sh"
                else
                    echo "export PASSWORD=\"$new_password\"" >> "$sdir/config/env.sh"
                fi
                echo -e "\n${GREEN}✅ PASSWORD가 변경되었습니다.${NC} : $new_password"
                log_execution "PASSWORD 변경" "PASSWORD 변경 완료"
                echo ""
                echo -e "\n${BLUE}🔑 Bearer 토큰 발급 시도 중...${NC}"
                sleep 2
                if declare -f start_token_refresh_daemon >/dev/null 2>&1; then
                    LOG_ROOT="${LOG_ROOT:-$(cd "${PROJECT_ROOT:-$sdir}/../.." 2>/dev/null && pwd)/logs}" start_token_refresh_daemon
                else
                    echo -e "${RED}❌ lib/token.sh를 로드해주세요.${NC}"
                fi
            fi
        fi
    else
        if [[ "$ENVIRONMENT" == "Bearer" ]]; then
            _print_keep_message "USER_ID를" " (토큰 발급/갱신 시 이 값이 사용됩니다.)"
        else
            _print_keep_message "USER_EMAIL을"
        fi
    fi

    echo ""
    if [[ "$user_typed_new_value" -eq 1 ]] && [[ -f "$sdir/scripts/common/vl_http.sh" ]]; then
        source "$sdir/scripts/common/vl_http.sh"
        local original_DOMAIN="$DOMAIN"
        local suffix_user
        if [[ "$ENVIRONMENT" == "Bearer" ]]; then
            suffix_user="/v1/bootfactory/api/user/my-page"
        else
            suffix_user="/v1/maestro/admin/admin/profile/info"
        fi
        local base_for_user="${DOMAIN%%/v1*}"
        [[ -z "$base_for_user" ]] && base_for_user="$DOMAIN"
        local user_info_url="$base_for_user$suffix_user"
        export DOMAIN="$user_info_url"
        local query_args=""
        if [[ "$ENVIRONMENT" != "Bearer" ]]; then
            query_args="?email=$USER_EMAIL"
        fi
        local __saved_jwt="${ACCESS_TOKEN:-$BEARER_TOKEN}"
        if [[ "$ENVIRONMENT" == "Auth" ]]; then
            export ACCESS_TOKEN=""
            export BEARER_TOKEN=""
        fi
        # 사용자 정보 API 호출 시에만 TOKEN_ENV_FILE 해제(DOMAIN 일시 전환과 token 경로 충돌 방지)
        local __saved_TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-}"
        unset TOKEN_ENV_FILE
        local resp=$(api_get_with_status "$query_args" "7-1. 사용자 정보 조회 (get)")
        [[ -n "$__saved_TOKEN_ENV_FILE" ]] && export TOKEN_ENV_FILE="$__saved_TOKEN_ENV_FILE"
        parse_api_response "$resp"
        if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]] && command -v jq >/dev/null 2>&1 && echo "$API_PARSE_RESPONSE_BODY" | jq -e . >/dev/null 2>&1; then
            local found_user_id found_username found_user_email found_provider_id
            if [[ "$ENVIRONMENT" == "Bearer" ]]; then
                found_user_email=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.email // empty')
                found_user_id=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.userId // empty')
                found_username=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.userName // empty')
                found_provider_id=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.firstPage.firstProviderId // empty')
            else
                found_user_id=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.id // .data.userId // .userId // .id // empty')
                found_username=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.username // .data.userName // .username // .userName // .name // empty')
            fi
            if [[ -n "$found_user_id" ]]; then
                export USER_ID="$found_user_id"
                if grep -q '^export USER_ID=' "$sdir/config/env.sh"; then
                    update_env_var_impl "USER_ID" "$found_user_id" "$sdir/config/env.sh"
                else
                    echo "export USER_ID=\"$found_user_id\"" >> "$sdir/config/env.sh"
                fi
                echo -e "\n${GREEN}✅ USER_ID가 자동 설정되었습니다:${NC} $USER_ID"
            fi
            if [[ -n "$found_user_email" ]]; then
                export USER_EMAIL="$found_user_email"
                update_env_var_impl "USER_EMAIL" "$found_user_email" "$sdir/config/env.sh"
                echo -e "\n${GREEN}✅ USER_EMAIL이 응답값으로 갱신되었습니다:${NC} $USER_EMAIL"
            fi
            if [[ -n "$found_provider_id" ]]; then
                export USER_PROVIDER_ID="$found_provider_id"
                if grep -q '^export USER_PROVIDER_ID=' "$sdir/config/env.sh"; then
                    update_env_var_impl "USER_PROVIDER_ID" "$found_provider_id" "$sdir/config/env.sh"
                else
                    echo "export USER_PROVIDER_ID=\"$found_provider_id\"" >> "$sdir/config/env.sh"
                fi
                echo -e "\n${GREEN}✅ USER_PROVIDER_ID가 자동 설정되었습니다:${NC} $USER_PROVIDER_ID"
            fi
            if [[ -n "$found_username" ]]; then
                export USER_NAME="$found_username"
                if grep -q '^export USER_NAME=' "$sdir/config/env.sh"; then
                    update_env_var_impl "USER_NAME" "$found_username" "$sdir/config/env.sh"
                else
                    echo "export USERNAME=\"$found_username\"" >> "$sdir/config/env.sh"
                fi
                echo -e "\n${GREEN}✅ USER_NAME이 자동 설정되었습니다:${NC} $USER_NAME"
            fi
        else
            echo -e "${YELLOW}⚠️ 사용자 정보 조회 실패(HTTP $API_PARSE_HTTP_CODE).${NC}"
        fi
        if [[ "$ENVIRONMENT" == "Auth" ]]; then
            export ACCESS_TOKEN="$__saved_jwt"
            export BEARER_TOKEN="$__saved_jwt"
        fi
        export DOMAIN="$original_DOMAIN"
    elif [[ "$user_typed_new_value" -eq 1 ]] && [[ ! -f "$sdir/scripts/common/vl_http.sh" ]]; then
        echo -e "${YELLOW}⚠️ vl_http.sh 없음으로 사용자 조회 생략${NC}"
    fi
    source "$sdir/config/env.sh"
    sleep 5
}

# NAMESPACE 갱신
change_namespace() {
    local sdir="$1"
    printf '현재 NAMESPACE: %b%s%b\n' "${LIGHT_MAGENTA}" "$NAMESPACE" "${NC}"
    echo ""
    read -r -p "   ✏️ 새로운 NAMESPACE 입력 > " new_namespace
    _step_input_handle "$new_namespace" || return $?
    if [[ -n "$new_namespace" ]]; then
        export NAMESPACE="$new_namespace"
        update_env_var_impl "NAMESPACE" "$new_namespace" "$sdir/config/env.sh"
        echo -e "\n${GREEN}✅ NAMESPACE가 변경되었습니다:${NC} $NAMESPACE"
        _print_env_saved_message
        log_execution "NAMESPACE 변경" "NAMESPACE를 $new_namespace로 변경"
        source "$sdir/config/env.sh"
    else
        _print_keep_message "NAMESPACE를"
    fi
    sleep 3
}

# Auth: AUTH_COOKIE / Bearer: ACCESS_TOKEN 수동 입력 (포털 변수명 통일)
change_token() {
    local sdir="$1"
    if [[ "$ENVIRONMENT" == "Auth" ]]; then
        source "$sdir/config/env.sh"
        declare -f vl_normalize_portal_auth_env &>/dev/null && vl_normalize_portal_auth_env
        local ck_preview
        ck_preview="$(_secret_preview_line "${AUTH_COOKIE:-}")"
        [[ -z "${AUTH_COOKIE:-}" ]] && ck_preview="(empty)"
        printf '현재 AUTH_COOKIE: %b%s%b\n' "${LIGHT_MAGENTA}" "${ck_preview}" "${NC}"
        echo ""
        read -r -p "   ✏️ 새로운 AUTH_COOKIE 입력(ex. _oauth2_proxy=xxx ) > " new_token
        _step_input_handle "$new_token" || return $?
        if [[ -z "$new_token" ]]; then
            _print_keep_message "AUTH_COOKIE를"
            sleep 2
            return 0
        fi
        if [[ -n "$new_token" ]]; then
            export AUTH_COOKIE="$new_token"
            awk -v v="$new_token" '
                /^export TOKEN=/ { next }
                /^export AUTH_COOKIE=/ { print "export AUTH_COOKIE=\"" v "\""; h=1; next }
                { print }
                END { if (h != 1) print "export AUTH_COOKIE=\"" v "\"" }
            ' "$sdir/config/env.sh" > "$sdir/config/env.sh.tmp" && mv "$sdir/config/env.sh.tmp" "$sdir/config/env.sh"
            echo -e "\n${GREEN}✅ AUTH_COOKIE가 변경되었습니다.${NC} : $new_token"
            log_execution "AUTH_COOKIE 변경" "AUTH_COOKIE 변경 완료"
            _print_env_saved_message
            source "$sdir/config/env.sh"
            declare -f vl_normalize_portal_auth_env &>/dev/null && vl_normalize_portal_auth_env
        fi
    elif [[ "$ENVIRONMENT" == "Bearer" ]]; then
        source "$sdir/config/env.sh"
        local _jwt="${ACCESS_TOKEN:-$BEARER_TOKEN}"
        local bearer_preview
        bearer_preview="$(_secret_preview_line "$_jwt")"
        [[ -z "$_jwt" ]] && bearer_preview="(empty)"
        printf '현재 ACCESS_TOKEN: %b%s%b\n' "${LIGHT_MAGENTA}" "${bearer_preview}" "${NC}"
        echo ""
        read -r -p "   ✏️ 새로운 ACCESS_TOKEN 입력(ex. eyJhbGciOiJIUzI1NiIsIn.... ) > " new_bearer
        _step_input_handle "$new_bearer" || return $?
        if [[ -z "$new_bearer" ]]; then
            _print_keep_message "ACCESS_TOKEN을"
            sleep 2
            return 0
        fi
        if [[ -n "$new_bearer" ]]; then
            local jwt_value="$new_bearer"
            export ACCESS_TOKEN="$jwt_value"
            if grep -q '^export ACCESS_TOKEN=' "$sdir/config/env.sh"; then
                update_env_var_impl "ACCESS_TOKEN" "$jwt_value" "$sdir/config/env.sh"
            else
                echo "export ACCESS_TOKEN=\"$jwt_value\"" >> "$sdir/config/env.sh"
            fi
            echo -e "${GREEN}✅ ACCESS_TOKEN이 변경되었습니다.${NC} : $new_bearer"
            local bearer_preview_after
            bearer_preview_after="$(_secret_preview_line "$ACCESS_TOKEN")"
            printf '현재 ACCESS_TOKEN: %b%s%b\n' "${LIGHT_MAGENTA}" "${bearer_preview_after}" "${NC}"
            log_execution "ACCESS_TOKEN 변경" "ACCESS_TOKEN 변경 완료"
            _print_env_saved_message
            source "$sdir/config/env.sh"
        fi
    else
        echo -e "${YELLOW}⚠️ 현재 환경에서는 AUTH_COOKIE/ACCESS_TOKEN을 변경할 수 없습니다. (Auth/Bearer만 지원)${NC}"
    fi
    sleep 3
}

change_provider_id() {
    local sdir="$1"
    source "$sdir/config/env.sh"

    echo -e "   [참고] 개발자 도구(F12) 켠 상태 > VIOLA 접속 && 클러스터 선택 > Network > Cluster-dashboard API"
    echo -e "      > Header > 요청헤더 > X-Provider-Id && X_PROVIDER_NAME 값 복사\n"

    echo -e "${CYAN}현재 X_PROVIDER_ID: $X_PROVIDER_ID${NC} \n"
    read -r -p "   >> 새로운 X_PROVIDER_ID 입력 > " new_provider_id
    _step_input_handle "$new_provider_id" || return $?
    if [[ -z "$new_provider_id" ]]; then
        _print_keep_message "X_PROVIDER_ID를"
    else
    if [[ -n "$new_provider_id" ]]; then
        before=$(cat "$sdir/config/env.sh")
        export X_PROVIDER_ID="$new_provider_id"
        update_env_var_impl "X_PROVIDER_ID" "$new_provider_id" "$sdir/config/env.sh"
        after=$(cat "$sdir/config/env.sh")
        echo -e "\n${GREEN}✅ X_PROVIDER_ID가 변경되었습니다:${NC} $X_PROVIDER_ID"
        log_execution "X_PROVIDER_ID 변경" "X_PROVIDER_ID를 $new_provider_id로 변경"
    fi
    fi
    if [[ "$ENVIRONMENT" == "Bearer" ]]; then
        echo ""
        echo -e "${CYAN}현재 X_PROVIDER_NAME: ${X_PROVIDER_NAME:-"(empty)"}${NC} \n"
        read -r -p "   >> 새로운 X_PROVIDER_NAME 입력 > " new_provider_name
        _step_input_handle "$new_provider_name" || return $?
        if [[ -n "$new_provider_name" ]]; then
            before=$(cat "$sdir/config/env.sh")
            export X_PROVIDER_NAME="$new_provider_name"
            if grep -q '^export X_PROVIDER_NAME=' "$sdir/config/env.sh"; then
                update_env_var_impl "X_PROVIDER_NAME" "$new_provider_name" "$sdir/config/env.sh"
            else
                echo "export X_PROVIDER_NAME=\"$new_provider_name\"" >> "$sdir/config/env.sh"
            fi
            after=$(cat "$sdir/config/env.sh")
            echo -e "${GREEN}✅ X_PROVIDER_NAME가 변경되었습니다:${NC} $X_PROVIDER_NAME"
            log_execution "X_PROVIDER_NAME 변경" "X_PROVIDER_NAME를 $new_provider_name로 변경"
        else
            _print_keep_message "X_PROVIDER_NAME을"
        fi
    fi
    if [[ -f "$sdir/scripts/common/vl_http.sh" ]]; then
        local __saved_BEARER_TOKEN="$BEARER_TOKEN"
        local __pr_mark="${PROJECT_ROOT+x}"
        local __saved_PROJECT_ROOT="$PROJECT_ROOT"
        export PROJECT_ROOT="$sdir"
        # shellcheck source=/dev/null
        source "$sdir/scripts/common/vl_http.sh"
        if [[ -n "$__pr_mark" ]]; then
            export PROJECT_ROOT="$__saved_PROJECT_ROOT"
        else
            unset PROJECT_ROOT
        fi
        if [[ "$ENVIRONMENT" == "Auth" ]]; then
            export BEARER_TOKEN=""
        fi
        local resp=$(api_get_with_status "/multi-cluster/nodes" "4-1. worker_node_name (get)")
        parse_api_response "$resp"
        if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]] && command -v jq >/dev/null 2>&1 && echo "$API_PARSE_RESPONSE_BODY" | jq -e . >/dev/null 2>&1; then
            local nodes_json
            nodes_json=$(echo "$API_PARSE_RESPONSE_BODY" | jq -c '
                if (.data and (.data|type=="array")) then .data
                elif (.data and .data.list) then .data.list
                elif .list then .list
                elif .items then .items
                else [] end')
            # NODE_NUM: 전체 노드(control-plane 포함)를 대상으로 GET /nodes/{name} 후 NoSchedule taint 가 없는 노드만 집계
            local all_target_nodes_json
            all_target_nodes_json=$(echo "$nodes_json" | jq --arg pid "${X_PROVIDER_ID:-}" '
                if $pid != "" then [.[] | select((.providerId // .provider_id // "") == "" or (.providerId // .provider_id) == $pid)] else . end')
            local worker_nodes_json
            worker_nodes_json=$(echo "$nodes_json" | jq --arg pid "${X_PROVIDER_ID:-}" '
                [.[] | select((.role // "") != "control-plane")]
                | if $pid != "" then [.[] | select((.providerId // .provider_id // "") == "" or (.providerId // .provider_id) == $pid)] else . end')
            local node_count=0
            local first_schedulable=""
            local nname
            while IFS= read -r nname; do
                [[ -z "$nname" ]] && continue
                local detail_resp
                detail_resp=$(api_get_with_status "/nodes/${nname}" "NODE_NUM: node detail ($nname)" 2>/dev/null) || true
                parse_api_response "$detail_resp"
                if [[ ! "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]]; then
                    echo -e "${YELLOW}⚠️ 노드 상세 조회 실패: $nname (HTTP ${API_PARSE_HTTP_CODE:-?}) → taint 미검사, 스케줄 가능으로 간주${NC}" >&2
                    ((node_count++)) || true
                    if [[ -z "$first_schedulable" ]] && echo "$worker_nodes_json" | jq -e --arg n "$nname" 'any(.[]; (.name // "") == $n)' >/dev/null 2>&1; then
                        first_schedulable="$nname"
                    fi
                    continue
                fi
                local has_noschedule
                has_noschedule=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '
                    ((.data.data // .data // {}) | .spec.taints // [])
                    | map((.effect // "") | ascii_downcase)
                    | any(. == "noschedule")
                ' 2>/dev/null)
                if [[ -z "$has_noschedule" ]]; then
                    echo -e "${YELLOW}⚠️ 노드 $nname taint 파싱 실패 → 스케줄 가능으로 간주${NC}" >&2
                    ((node_count++)) || true
                    if [[ -z "$first_schedulable" ]] && echo "$worker_nodes_json" | jq -e --arg n "$nname" 'any(.[]; (.name // "") == $n)' >/dev/null 2>&1; then
                        first_schedulable="$nname"
                    fi
                    continue
                fi
                if [[ "$has_noschedule" != "true" ]]; then
                    ((node_count++)) || true
                    if [[ -z "$first_schedulable" ]] && echo "$worker_nodes_json" | jq -e --arg n "$nname" 'any(.[]; (.name // "") == $n)' >/dev/null 2>&1; then
                        first_schedulable="$nname"
                    fi
                fi
            done <<< "$(echo "$all_target_nodes_json" | jq -r '.[] | .name // empty')"
            [[ -z "$node_count" || "$node_count" -lt 0 ]] && node_count=0
            if [[ "$node_count" -ge 0 ]]; then
                export NODE_NUM="$node_count"
                if grep -qE '^[[:space:]]*export[[:space:]]+NODE_NUM=' "$sdir/config/env.sh"; then
                    update_env_var_impl "NODE_NUM" "$node_count" "$sdir/config/env.sh"
                else
                    echo "export NODE_NUM=\"$node_count\"" >> "$sdir/config/env.sh"
                fi
                echo -e "\n${GREEN}✅ NODE_NUM 자동 설정:${NC} $NODE_NUM (전체 노드 중 NoSchedule taint가 없는 노드 수)" >&2
            fi
            local selected_worker_name="$first_schedulable"
            if [[ -z "$selected_worker_name" ]]; then
                selected_worker_name=$(echo "$worker_nodes_json" | jq -r '.[0].name // empty')
            fi
            if [[ -z "$selected_worker_name" ]]; then
                selected_worker_name=$(echo "$nodes_json" | jq -r '.[0].name // empty')
                [[ -n "$selected_worker_name" ]] && echo -e "${YELLOW}ℹ️ control-plane이 아닌 노드 없음 → 첫 번째 노드 사용: $selected_worker_name${NC}" >&2
            fi
            if [[ -n "$selected_worker_name" ]]; then
                before=$(cat "$sdir/config/env.sh")
                local prev_worker_name
                prev_worker_name=$(grep -E '^[[:space:]]*export[[:space:]]+WorkerNodeName=' "$sdir/config/env.sh" | sed -E 's/^[[:space:]]*export[[:space:]]+WorkerNodeName=\"?([^\"]*)\"?.*/\1/' | tail -1)
                export WorkerNodeName="$selected_worker_name"
                if grep -qE '^[[:space:]]*export[[:space:]]+WorkerNodeName=' "$sdir/config/env.sh"; then
                    update_env_var_impl "WorkerNodeName" "$selected_worker_name" "$sdir/config/env.sh"
                else
                    echo "export WorkerNodeName=\"$selected_worker_name\"" >> "$sdir/config/env.sh"
                fi
                after=$(cat "$sdir/config/env.sh")
                echo -e "\n${GREEN}✅ WORKER_NODE_NAME 자동 설정:${NC} $WorkerNodeName"
                echo -e "\n>> 이전 값: ${prev_worker_name:-"(없음)"} → 새 값: $selected_worker_name"
            else
                echo -e "${YELLOW}⚠️ 노드 목록이 비어있습니다. (HTTP $API_PARSE_HTTP_CODE)${NC}"
                echo "$API_PARSE_RESPONSE_BODY" | head -c 300
                echo ""
            fi
        else
            echo -e "${YELLOW}⚠️ 노드 조회 실패(HTTP $API_PARSE_HTTP_CODE).${NC}"
            echo "$API_PARSE_RESPONSE_BODY" | head -c 300
            echo ""
        fi
        if [[ "$ENVIRONMENT" == "Auth" ]]; then
            export BEARER_TOKEN="$__saved_BEARER_TOKEN"
        fi
    else
        echo -e "${YELLOW}⚠️ vl_http.sh 없음으로 노드 자동 설정(NODE_NUM, WorkerNodeName) 생략${NC}"
    fi
    _print_env_saved_message
    source "$sdir/config/env.sh"
    sleep 5
}


# IMAGE_A(레지스트리 + nginx-golden 접미 보정)
change_image_repo() {
    local sdir="$1"
    printf '현재 IMAGE_REPO: %b%s%b\n' "${LIGHT_MAGENTA}" "$IMAGE_A" "${NC}"
    echo ""
    read -r -p "   ✏️ 새로운 IMAGE_REPO 입력(ex: bqa.harbor.okestro.cloud) > " new_image_name
    _step_input_handle "$new_image_name" || return $?
    if [[ -n "$new_image_name" ]]; then
        local suffix="/library/nginx-golden:v1.1"
        local processed_image_name="$new_image_name"
        processed_image_name="${processed_image_name%/}"
        if [[ "$processed_image_name" != *"$suffix"* ]]; then
            processed_image_name="$processed_image_name$suffix"
        fi
        export IMAGE_A="$new_image_name"
        update_env_var_impl "IMAGE_A" "$processed_image_name" "$sdir/config/env.sh"
        echo -e "\n${GREEN}✅ IMAGE_REPO가 변경되었습니다:${NC} $IMAGE_A"
        _print_env_saved_message
        log_execution "IMAGE_REPO 변경" "IMAGE_REPO를 $new_image_name으로 변경"
        source "$sdir/config/env.sh"
    else
        _print_keep_message "IMAGE_REPO를"
    fi
    sleep 3
}

# 요약 한 줄 ($1=키, $2=값; 비어 있으면 (not set))
_vl_env_summary_line() {
    local _key="$1"
    local _val="${2:-}"
    if [[ -z "$_val" ]]; then
        echo -e "   • ${_key}: ${YELLOW}(not set)${NC}"
    else
        echo -e "   • ${_key}: ${LIGHT_MAGENTA}${_val}${NC}"
    fi
}

# 현재 env 요약 블록 (마법사 각 화면·완료 화면)
_print_current_env_block() {
    declare -f vl_normalize_portal_auth_env &>/dev/null && vl_normalize_portal_auth_env
    echo "📍 제품: VIOLA ｜ 인증방식: ${ENVIRONMENT:-?} ｜ 환경 설정"
    echo ""
    echo "📌 현재 설정된 환경변수"
    echo ""

    _vl_env_summary_line "DOMAIN" "${DOMAIN:-}"
    _vl_env_summary_line "NAMESPACE" "${NAMESPACE:-}"
    _vl_env_summary_line "IMAGE_A" "${IMAGE_A:-}"
    _vl_env_summary_line "USER_ID" "${USER_ID:-}"
    _vl_env_summary_line "USER_EMAIL" "${USER_EMAIL:-}"
    _vl_env_summary_line "X_PROVIDER_ID" "${X_PROVIDER_ID:-}"

    if [[ "${ENVIRONMENT:-}" == "Bearer" ]]; then
        local _jwt="${ACCESS_TOKEN:-$BEARER_TOKEN}"
        if [[ -z "$_jwt" ]]; then
            echo -e "   • ACCESS_TOKEN: ${YELLOW}(not set)${NC}"
        else
            # JWT에 백슬래시 등이 있으면 echo -e가 깨질 수 있어 printf 사용
            printf '   • ACCESS_TOKEN: %b%s%b\n' "${LIGHT_MAGENTA}" "$(_secret_preview_line "$_jwt")" "${NC}"
        fi
    else
        local _ac="${AUTH_COOKIE:-${TOKEN:-}}"
        if [[ -z "$_ac" ]]; then
            echo -e "   • AUTH_COOKIE: ${YELLOW}(not set)${NC}"
        else
            printf '   • AUTH_COOKIE: %b%s%b\n' "${LIGHT_MAGENTA}" "$(_secret_preview_line "$_ac")" "${NC}"
        fi
    fi
    echo ""
    echo "----------------------------------------------------------------------------------------------------"
    echo ""
}

# DOMAIN부터 순차 마법사 (Enter 유지 / b 이전 / q 취소·종료)
# 반환: 2 = 첫 단계에서 b(호출측이 이전 메뉴로)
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

    if [[ ! -f "$sdir/config/env.sh" ]]; then
        echo "❌ 환경 설정 파일을 찾을 수 없습니다: $sdir/config/env.sh" 1>&2
        return 1
    fi
    source "$sdir/config/env.sh"

    log_execution "환경 설정 변경" "환경 설정 순차 진행 (Domain부터)"

    local total_steps
    [[ "$ENVIRONMENT" == "Auth" ]] && total_steps=6 || total_steps=5
    local current_step=1

    while [[ "$current_step" -le "$total_steps" ]]; do
        [[ -f "$sdir/config/env.sh" ]] && source "$sdir/config/env.sh"
        clear
        if declare -f print_header &>/dev/null 2>&1; then
            print_header
        fi
        _print_current_env_block
        _print_env_wizard_preamble

        local step_ret=0
        case "$current_step" in
            1)
                change_domain "$sdir" "$total_steps" || step_ret=$?
                ;;
            2)
                if [[ "$ENVIRONMENT" == "Auth" ]]; then
                    echo -e "📝 [2/$total_steps] ${BLUE}AUTH_COOKIE (Auth)${NC}"
                    echo ""
                    change_token "$sdir" || step_ret=$?
                else
                    echo -e "📝 [2/$total_steps] ${BLUE}USER_ID / USER_EMAIL / Password${NC}"
                    echo ""
                    change_user_and_password "$sdir" || step_ret=$?
                fi
                ;;
            3)
                if [[ "$ENVIRONMENT" == "Auth" ]]; then
                    echo -e "📝 [3/$total_steps] ${BLUE}USER_ID / USER_EMAIL / Password${NC}"
                    echo ""
                    change_user_and_password "$sdir" || step_ret=$?
                else
                    echo -e "📝 [3/$total_steps] ${BLUE}NAMESPACE${NC}"
                    echo ""
                    _print_namespace_precondition_hint
                    change_namespace "$sdir" || step_ret=$?
                fi
                ;;
            4)
                if [[ "$ENVIRONMENT" == "Auth" ]]; then
                    echo -e "📝 [4/$total_steps] ${BLUE}NAMESPACE${NC}"
                    echo ""
                    _print_namespace_precondition_hint
                    change_namespace "$sdir" || step_ret=$?
                else
                    echo -e "📝 [4/$total_steps] ${BLUE}X_PROVIDER_ID${NC}"
                    echo ""
                    change_provider_id "$sdir" || step_ret=$?
                fi
                ;;
            5)
                if [[ "$ENVIRONMENT" == "Auth" ]]; then
                    echo -e "📝 [5/$total_steps] ${BLUE}X_PROVIDER_ID${NC}"
                    echo ""
                    change_provider_id "$sdir" || step_ret=$?
                else
                    echo -e "📝 [5/$total_steps] ${BLUE}IMAGE_REPO${NC}"
                    echo ""
                    change_image_repo "$sdir" || step_ret=$?
                fi
                ;;
            6)
                echo -e "📝 [6/$total_steps] ${BLUE}IMAGE_REPO${NC}"
                echo ""
                change_image_repo "$sdir" || step_ret=$?
                ;;
        esac

        [[ -f "$sdir/config/env.sh" ]] && source "$sdir/config/env.sh"

        if [[ "$step_ret" -eq 2 ]]; then
            if [[ "$current_step" -gt 1 ]]; then
                current_step=$((current_step - 1))
            else
                # 1단계 DOMAIN에서 b → 호출측으로(return 2); 호출측에서 헤더 재출력
                clear
                return 2
            fi
        elif [[ "$step_ret" -eq 3 ]]; then
            echo -e "\n${YELLOW}K8S API Automation Test 스크립트 실행을 취소했습니다.${NC}"
            exit 0
        else
            current_step=$((current_step + 1))
        fi
    done

    clear
    if declare -f print_header &>/dev/null 2>&1; then
        print_header
    fi
    _print_current_env_block
    echo -e "${GREEN}✅ 환경 설정이 완료되었습니다.${NC}"
    sleep 2
}