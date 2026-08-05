#!/bin/bash
# Viola 환경변수 순차 마법사 — config/env.sh 반영

# --- 경로 ---

if [[ -z "${PROJECT_ROOT:-}" ]]; then
    _BOOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    export PROJECT_ROOT="$(cd "${_BOOT_DIR}/../.." && pwd)"
    unset _BOOT_DIR
fi
SCRIPT_DIR="${SCRIPT_DIR:-$PROJECT_ROOT}"
export SCRIPT_DIR

# --- 마법사 UI ---

# 화면 clear·스크롤백 정리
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

# 비밀값 한 줄 미리보기
_secret_preview_line() {
    preview_secret "$1"
}

# env.sh 저장 완료 안내
_print_env_saved_message() {
    echo -e "\n${GREEN}✅ 설정이 config/env.sh 파일에 저장되었습니다.${NC}"
}

# 현재값 유지 안내
_print_keep_message() {
    local label="$1"
    local suffix="${2:-}"
    echo -e "\n${GREEN}✅ 현재 ${label} 유지합니다.${suffix}${NC}"
}


# DOMAIN 입력 형식 검사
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

# DOMAIN 단계 화면 재출력
_vl_redraw_domain_wizard_screen() {
    local sdir="$1"
    local total_steps="${2:-}"
    [[ -f "$sdir/config/env.sh" ]] && source "$sdir/config/env.sh"
    _vl_env_wizard_clear
    _vl_env_print_header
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

# --- env 저장 ---

# env.sh export 갱신·추가
_vl_env_upsert() {
    local key="$1" value="$2" env_file="$3"
    if grep -qE "^[[:space:]]*export[[:space:]]+${key}=" "$env_file"; then
        update_env_var_impl "$key" "$value" "$env_file"
    else
        echo "export ${key}=\"$value\"" >> "$env_file"
    fi
}

# vl_http.sh 로드
_vl_env_ensure_http() {
    local sdir="$1"
    if [[ ! -f "$sdir/scripts/common/vl_http.sh" ]]; then
        echo -e "${RED}❌ vl_http.sh 없음${NC}"
        return 1
    fi
    if ! command -v jq >/dev/null 2>&1; then
        echo -e "${RED}❌ jq 없음${NC}"
        return 1
    fi
    local __pr_mark="${PROJECT_ROOT+x}"
    local __saved_PROJECT_ROOT="${PROJECT_ROOT:-}"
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
    return 0
}

# NAMESPACE env.sh 저장
_vl_env_save_namespace() {
    local sdir="$1"
    local ns="$2"
    export NAMESPACE="$ns"
    update_env_var_impl "NAMESPACE" "$ns" "$sdir/config/env.sh"
    echo -e "\n${GREEN}✅ NAMESPACE가 저장되었습니다:${NC} $NAMESPACE"
    _print_env_saved_message
    log_execution "NAMESPACE 설정" "NAMESPACE=$ns"
    source "$sdir/config/env.sh"
}

# X_PROVIDER_* env.sh 저장
_vl_env_save_provider() {
    local sdir="$1"
    local pid="$2"
    local pname="$3"

    export X_PROVIDER_ID="$pid"
    update_env_var_impl "X_PROVIDER_ID" "$pid" "$sdir/config/env.sh"
    export X_PROVIDER_NAME="$pname"
    _vl_env_upsert "X_PROVIDER_NAME" "$pname" "$sdir/config/env.sh"
}

# --- 마법사 단계 ---

# DOMAIN 변경·검증·hosts 선택 반영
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

# USER_ID/EMAIL·PASSWORD·프로필 동기화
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
            echo -e "${YELLOW}⚠️ USER_ID가 변경되면 새 계정에 맞는 PASSWORD 입력이 필요합니다.${NC}"
            echo ""
            echo "   ℹ️ F12 > 로그인 > Network의 로그인 요청(issue/session 등) Payload에서 password 값을 입력"
            echo ""
            local new_password=""
            while true; do
                read -r -p "   ✏️ 새로운 PASSWORD 입력 (필수) > " new_password
                _step_input_handle "$new_password" || return $?
                if [[ -n "$new_password" ]]; then
                    break
                fi
                # 오류·직전 프롬프트 줄만 지우고 재입력 (스크롤 누적 방지)
                echo -e "${YELLOW}   ⚠️ PASSWORD는 필수입니다. 새 PASSWORD를 입력하세요.${NC}"
                sleep 1
                printf '\033[1A\033[2K\033[1A\033[2K'
            done
            export PASSWORD="$new_password"
            _vl_env_upsert "PASSWORD" "$new_password" "$sdir/config/env.sh"
            echo -e "\n${GREEN}✅ PASSWORD가 변경되었습니다.${NC} : $new_password"
            log_execution "PASSWORD 변경" "PASSWORD 변경 완료"
            echo ""
            if declare -f start_token_refresh_daemon >/dev/null 2>&1; then
                local _log_root="${LOG_ROOT:-$(cd "${PROJECT_ROOT:-$sdir}/../.." 2>/dev/null && pwd)/logs}"
                local _tk
                # 이전 계정 토큰으로 refresh하지 않도록 비움 → 새 USER_ID/PASSWORD로 발급
                for _tk in ACCESS_TOKEN REFRESH_TOKEN BEARER_TOKEN; do
                    unset "$_tk"
                    if grep -qE "^[[:space:]]*export[[:space:]]+${_tk}=" "$sdir/config/env.sh" 2>/dev/null; then
                        update_env_var_impl "$_tk" "" "$sdir/config/env.sh"
                    fi
                done
                # 상세 과정은 token_viola.log만 — 화면에는 성공/실패 한 줄
                if TOKEN_QUIET=1 \
                   LOG_ROOT="$_log_root" \
                   TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$_log_root/token_viola.log}" \
                   start_token_refresh_daemon 2>/dev/null; then
                    # shellcheck source=/dev/null
                    source "$sdir/config/env.sh"
                    echo -e "${GREEN}✅ ACCESS_TOKEN이 발급되었습니다.${NC}"
                else
                    echo -e "${RED}❌ Bearer 토큰 발급에 실패했습니다. USER_ID/PASSWORD를 확인하세요.${NC}"
                fi
            else
                echo -e "${RED}❌ lib/token.sh를 로드해주세요.${NC}"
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
        local __saved_TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-}"
        unset TOKEN_ENV_FILE
        local resp
        resp=$(api_get_with_status "$query_args" "7-1. 사용자 정보 조회 (get)")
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
                if [[ "$ENVIRONMENT" == "Bearer" && "$user_typed_new_value" -eq 1 && "$found_user_id" != "${USER_ID:-}" ]]; then
                    echo -e "${YELLOW}ℹ️ my-page USER_ID(${found_user_id}) ≠ 입력값(${USER_ID}) — 입력값을 유지합니다.${NC}"
                    echo -e "   ${LIGHT_GRAY:-}(토큰이 새 계정으로 갱신되지 않았을 수 있습니다. PASSWORD를 확인하세요)${NC}"
                else
                    export USER_ID="$found_user_id"
                    _vl_env_upsert "USER_ID" "$found_user_id" "$sdir/config/env.sh"
                    echo -e "${GREEN}✅ USER_ID가 자동 설정되었습니다:${NC} $USER_ID"
                fi
            fi
            if [[ -n "$found_user_email" ]]; then
                export USER_EMAIL="$found_user_email"
                update_env_var_impl "USER_EMAIL" "$found_user_email" "$sdir/config/env.sh"
                echo -e "${GREEN}✅ USER_EMAIL이 응답값으로 갱신되었습니다:${NC} $USER_EMAIL"
            fi
            if [[ -n "$found_provider_id" ]]; then
                export USER_PROVIDER_ID="$found_provider_id"
                _vl_env_upsert "USER_PROVIDER_ID" "$found_provider_id" "$sdir/config/env.sh"
                echo -e "${GREEN}✅ USER_PROVIDER_ID가 자동 설정되었습니다:${NC} $USER_PROVIDER_ID"
            fi
            if [[ -n "$found_username" ]]; then
                export USER_NAME="$found_username"
                _vl_env_upsert "USER_NAME" "$found_username" "$sdir/config/env.sh"
                echo -e "${GREEN}✅ USER_NAME이 자동 설정되었습니다:${NC} $USER_NAME"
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

# NAMESPACE 생성 후 확인·저장
_change_namespace_create() {
    local sdir="$1"

    local user_label="${USER_ID:-${USER_EMAIL:-}}"
    if [[ -z "$user_label" ]]; then
        echo -e "${RED}❌ USER_ID(또는 USER_EMAIL)가 비어 있습니다. 이전 단계에서 사용자 정보를 설정하세요.${NC}"
        return 0
    fi
    if [[ -z "${X_PROVIDER_ID:-}" ]]; then
        echo -e "${YELLOW}⚠️ X_PROVIDER_ID가 비어 있습니다. 클러스터 선택 후 다시 시도하세요.${NC}"
        return 0
    fi
    _vl_env_ensure_http "$sdir" || return 0

    local new_namespace
    read -r -p "   ✏️ 생성할 NAMESPACE 입력 > " new_namespace
    _step_input_handle "$new_namespace" || return $?
    if [[ -z "$new_namespace" ]]; then
        _print_keep_message "NAMESPACE를"
        return 0
    fi

    local body_ns
    body_ns=$(jq -n \
        --arg name "$new_namespace" \
        --arg uid "$user_label" \
        '{
            value: {
                apiVersion: "v1",
                kind: "Namespace",
                metadata: {
                    name: $name,
                    labels: {
                        userId: $uid,
                        "istio-injection": "disabled"
                    }
                }
            }
        }')

    echo -e "\n   ${CYAN}→ namespaces 생성 중...${NC}"
    echo "   • name: $new_namespace"
    echo "   • userId label: $user_label"
    echo ""

    local post_resp post_code post_body
    post_resp=$(api_post_with_status "/namespaces" "$body_ns" "NAMESPACE 생성 (환경 설정)") || true
    parse_api_response "$post_resp"
    post_code="${API_PARSE_HTTP_CODE:-}"
    post_body="${API_PARSE_RESPONSE_BODY:-}"

    if [[ "$post_code" =~ ^(200|201|202)$ ]]; then
        echo -e "   ${GREEN}✅ NAMESPACE POST 성공 (HTTP ${post_code})${NC}"
    else
        echo -e "   ${YELLOW}⚠️ NAMESPACE POST 실패 (HTTP ${post_code:-?}) — GET으로 존재 여부 확인합니다${NC}"
        printf '%s\n' "$post_body" | head -c 300
        echo ""
    fi

    echo -e "\n   ${CYAN}→ ${new_namespace} 확인 중...${NC}"
    local get_resp get_code get_body
    get_resp=$(api_get_with_status "/namespaces/${new_namespace}" "NAMESPACE 확인 (환경 설정)") || true
    parse_api_response "$get_resp"
    get_code="${API_PARSE_HTTP_CODE:-}"
    get_body="${API_PARSE_RESPONSE_BODY:-}"

    local get_ok ns_name ns_phase
    get_ok=$(printf '%s' "$get_body" | tr -d '\r' | jq -r '.success // empty' 2>/dev/null)
    ns_name=$(printf '%s' "$get_body" | tr -d '\r' | jq -r '
        .data.data.metadata.name // .data.metadata.name // .data.name // empty
    ' 2>/dev/null)
    ns_phase=$(printf '%s' "$get_body" | tr -d '\r' | jq -r '
        .data.data.status.phase // .data.status.phase // empty
    ' 2>/dev/null)

    if [[ "$get_code" =~ ^(200|201|202)$ && "$get_ok" == "true" ]]; then
        echo -e "   ${GREEN}✅ NAMESPACE GET 확인 성공${NC}"
        echo -e "   • name:         ${LIGHT_MAGENTA}${ns_name:-$new_namespace}${NC}"
        echo -e "   • status.phase: ${LIGHT_MAGENTA}${ns_phase:-"(unknown)"}${NC}"
        _vl_env_save_namespace "$sdir" "$new_namespace"
    else
        echo -e "   ${RED}❌ NAMESPACE GET 확인 실패 (HTTP ${get_code:-?})${NC}"
        printf '%s\n' "$get_body" | head -c 300
        echo ""
        echo -e "${YELLOW}⚠️ env.sh NAMESPACE는 변경하지 않습니다. (현재: ${NAMESPACE:-empty})${NC}"
    fi
    return 0
}

# NAMESPACE 목록 선택·저장
_change_namespace_select_from_list() {
    local sdir="$1"

    if [[ -z "${X_PROVIDER_ID:-}" ]]; then
        echo -e "${YELLOW}⚠️ X_PROVIDER_ID가 비어 있습니다. 클러스터 선택 후 다시 시도하세요.${NC}"
        return 0
    fi
    _vl_env_ensure_http "$sdir" || return 0

    echo -e "   ${CYAN}→ GET /multi-cluster/namespaces (목록 조회)${NC}\n"
    local resp http_code body
    resp=$(api_get_with_status "/multi-cluster/namespaces" "NAMESPACE 목록 조회 (환경 설정)") || true
    parse_api_response "$resp"
    http_code="${API_PARSE_HTTP_CODE:-}"
    body="${API_PARSE_RESPONSE_BODY:-}"

    local ok
    ok=$(printf '%s' "$body" | tr -d '\r' | jq -r '.success // empty' 2>/dev/null)
    if [[ ! "$http_code" =~ ^(200|201|202)$ || "$ok" != "true" ]]; then
        echo -e "${YELLOW}⚠️ NAMESPACE 목록 조회 실패 (HTTP ${http_code:-?})${NC}"
        printf '%s\n' "$body" | head -c 300
        echo ""
        return 0
    fi

    local -a ns_names=() ns_phases=()
    local rec nname nphase
    local pid="${X_PROVIDER_ID:-}"
    while IFS= read -r rec; do
        [[ -z "$rec" ]] && continue
        IFS=$'\x1f' read -r nname nphase <<< "$rec"
        [[ -z "$nname" || "$nname" == "-" || "$nname" == "null" ]] && continue
        [[ "$nphase" == "null" || -z "$nphase" ]] && nphase="-"
        [[ "$nphase" == \{* ]] && nphase="-"
        ns_names+=("$nname")
        ns_phases+=("$nphase")
    done < <(printf '%s' "$body" | tr -d '\r' | jq -r --arg pid "$pid" '
        (if (.data | type) == "array" then .data
         elif (.data.list | type) == "array" then .data.list
         elif (.data.data | type) == "array" then .data.data
         elif (.data.content | type) == "array" then .data.content
         elif (.data | type) == "object" then (.data | to_entries | map(.value))
         else [] end)
        | if $pid != "" then
            map(select(
              ((.providerId // .provider_id // "") == "")
              or ((.providerId // .provider_id) == $pid)
            ))
          else . end
        | .[]
        | [
            (.metadata.name // .name // .namespace // "-" | tostring),
            (
              if (.status | type) == "object" then (.status.phase // "-")
              elif (.status | type) == "string" then .status
              else (.phase // "-")
              end | tostring
            )
          ]
        | join("\u001f")
    ' 2>/dev/null)

    if [[ ${#ns_names[@]} -eq 0 ]]; then
        echo -e "${YELLOW}⚠️ 조회된 NAMESPACE가 없습니다. [1] 새로 생성을 선택하세요.${NC}"
        return 0
    fi

    echo -e "   ${CYAN}현재 NAMESPACE:${NC} ${NAMESPACE:-"(empty)"}\n"
    echo -e "   📊 총 ${#ns_names[@]}개 NAMESPACE\n"
    printf "      %-4s  %-40s  %s\n" "#" "NAME" "PHASE"
    printf "      %-4s  %-40s  %s\n" "----" "----------------------------------------" "----------"
    local i
    for i in "${!ns_names[@]}"; do
        printf "      %-4s  %-40s  %s\n" "$((i + 1))" "${ns_names[$i]}" "${ns_phases[$i]}"
    done
    echo ""
    echo -e "   💡 ${CYAN}[Enter]${NC}: 현재값 유지  ·  ${CYAN}[번호]${NC}: 선택  ·  ${CYAN}[b]${NC}: 이전  ·  ${CYAN}[q]${NC}: 취소"
    echo ""

    local sel
    while true; do
        read -r -p "   ✏️ NAMESPACE 번호 선택 > " sel
        _step_input_handle "$sel" || return $?
        if [[ -z "$sel" ]]; then
            _print_keep_message "NAMESPACE를"
            return 0
        fi
        if ! [[ "$sel" =~ ^[0-9]+$ ]] || ((sel < 1 || sel > ${#ns_names[@]})); then
            echo -e "   ${RED}❌ 1~${#ns_names[@]} 번호를 입력하세요.${NC}"
            continue
        fi
        i=$((sel - 1))
        echo -e "\n${GREEN}✅ NAMESPACE 선택:${NC}"
        echo -e "   • name:  ${LIGHT_MAGENTA}${ns_names[$i]}${NC}"
        echo -e "   • phase: ${LIGHT_MAGENTA}${ns_phases[$i]}${NC}"
        _vl_env_save_namespace "$sdir" "${ns_names[$i]}"
        return 0
    done
}

# NAMESPACE 생성 또는 목록 선택
change_namespace() {
    local sdir="$1"
    source "$sdir/config/env.sh"

    printf '현재 NAMESPACE: %b%s%b\n' "${LIGHT_MAGENTA}" "${NAMESPACE:-"(empty)"}" "${NC}"
    echo ""
    echo -e "   ${CYAN}[1]${NC} 새로 생성"
    echo -e "   ${CYAN}[2]${NC} 기존 목록에서 선택"
    echo ""
    echo -e "   💡 ${CYAN}[Enter]${NC}: 현재값 유지  ·  ${CYAN}[b]${NC}: 이전  ·  ${CYAN}[q]${NC}: 취소"
    echo ""

    local choice
    while true; do
        read -r -p "   ✏️ 선택 [1/2] > " choice
        _step_input_handle "$choice" || return $?
        if [[ -z "$choice" ]]; then
            _print_keep_message "NAMESPACE를"
            sleep 2
            return 0
        fi
        case "$choice" in
            1)
                echo ""
                _change_namespace_create "$sdir" || return $?
                break
                ;;
            2)
                echo ""
                _change_namespace_select_from_list "$sdir" || return $?
                break
                ;;
            *)
                echo -e "   ${RED}❌ 1 또는 2를 입력하세요.${NC}"
                ;;
        esac
    done

    sleep 2
}

# 토큰·쿠키 입력 (0=유지, 1=신규, 2/3=이전/취소)
_vl_env_token_prompt_and_read() {
    local var_label="$1" current_val="$2" prompt_hint="$3" keep_label="$4"
    local preview="$(_secret_preview_line "$current_val")"
    [[ -z "$current_val" ]] && preview="(empty)"
    printf '현재 %s: %b%s%b\n' "$var_label" "${LIGHT_MAGENTA}" "$preview" "${NC}"
    echo ""
    read -r -p "   ✏️ 새로운 ${var_label} 입력${prompt_hint} > " _vl_new_token
    _step_input_handle "$_vl_new_token" || return $?
    if [[ -z "$_vl_new_token" ]]; then
        _print_keep_message "$keep_label"
        sleep 2
        return 0
    fi
    return 1
}

# AUTH_COOKIE 또는 ACCESS_TOKEN 입력
change_token() {
    local sdir="$1" _tok_rc=0
    source "$sdir/config/env.sh"

    if [[ "$ENVIRONMENT" == "Auth" ]]; then
        declare -f vl_normalize_portal_auth_env &>/dev/null && vl_normalize_portal_auth_env
        _vl_env_token_prompt_and_read "AUTH_COOKIE" "${AUTH_COOKIE:-}" "(ex. _oauth2_proxy=xxx )" "AUTH_COOKIE를"
        _tok_rc=$?
        [[ "$_tok_rc" -eq 0 || "$_tok_rc" -eq 2 || "$_tok_rc" -eq 3 ]] && return "$_tok_rc"
        export AUTH_COOKIE="$_vl_new_token"
        awk -v v="$_vl_new_token" '
            /^export TOKEN=/ { next }
            /^export AUTH_COOKIE=/ { print "export AUTH_COOKIE=\"" v "\""; h=1; next }
            { print }
            END { if (h != 1) print "export AUTH_COOKIE=\"" v "\"" }
        ' "$sdir/config/env.sh" > "$sdir/config/env.sh.tmp" && mv "$sdir/config/env.sh.tmp" "$sdir/config/env.sh"
        echo -e "\n${GREEN}✅ AUTH_COOKIE가 변경되었습니다.${NC} : $_vl_new_token"
        log_execution "AUTH_COOKIE 변경" "AUTH_COOKIE 변경 완료"
        _print_env_saved_message
        source "$sdir/config/env.sh"
        declare -f vl_normalize_portal_auth_env &>/dev/null && vl_normalize_portal_auth_env
    elif [[ "$ENVIRONMENT" == "Bearer" ]]; then
        local _jwt="${ACCESS_TOKEN:-$BEARER_TOKEN}"
        _vl_env_token_prompt_and_read "ACCESS_TOKEN" "$_jwt" "(ex. eyJhbGciOiJIUzI1NiIsIn.... )" "ACCESS_TOKEN을"
        _tok_rc=$?
        [[ "$_tok_rc" -eq 0 || "$_tok_rc" -eq 2 || "$_tok_rc" -eq 3 ]] && return "$_tok_rc"
        export ACCESS_TOKEN="$_vl_new_token"
        _vl_env_upsert "ACCESS_TOKEN" "$_vl_new_token" "$sdir/config/env.sh"
        echo -e "${GREEN}✅ ACCESS_TOKEN이 변경되었습니다.${NC} : $_vl_new_token"
        printf '현재 ACCESS_TOKEN: %b%s%b\n' "${LIGHT_MAGENTA}" "$(_secret_preview_line "$ACCESS_TOKEN")" "${NC}"
        log_execution "ACCESS_TOKEN 변경" "ACCESS_TOKEN 변경 완료"
        _print_env_saved_message
        source "$sdir/config/env.sh"
    else
        echo -e "${YELLOW}⚠️ 현재 환경에서는 AUTH_COOKIE/ACCESS_TOKEN을 변경할 수 없습니다. (Auth/Bearer만 지원)${NC}"
    fi
    sleep 3
}

# 클러스터 목록 선택·X_PROVIDER 저장
_change_provider_from_cluster_list() {
    local sdir="$1"

    if [[ ! -f "$sdir/scripts/common/vl_http.sh" ]]; then
        echo -e "${YELLOW}⚠️ 클러스터 목록 조회 불가${NC}"
        return 1
    fi
    if ! command -v jq >/dev/null 2>&1; then
        echo -e "${YELLOW}⚠️ 클러스터 목록 파싱 불가${NC}"
        return 1
    fi
    _vl_env_ensure_http "$sdir" || return 1

    if ! declare -f api_get_v2_with_status >/dev/null 2>&1; then
        echo -e "${YELLOW}⚠️ 클러스터 목록 조회 불가${NC}"
        return 1
    fi

    echo -e "   ${CYAN}⏳ 클러스터 목록 조회 중...${NC}\n"
    export VL_HTTP_OMIT_PROVIDER_HEADERS=1
    local resp
    resp=$(api_get_v2_with_status "/management/clusters" "클러스터 목록 조회 (환경 설정)") || true
    unset VL_HTTP_OMIT_PROVIDER_HEADERS
    parse_api_response "$resp"

    local http_code="${API_PARSE_HTTP_CODE:-}"
    local body="${API_PARSE_RESPONSE_BODY:-}"
    local ok
    ok=$(printf '%s' "$body" | tr -d '\r' | jq -r '.success // empty' 2>/dev/null)

    if [[ ! "$http_code" =~ ^(200|201|202)$ || "$ok" != "true" ]]; then
        echo -e "${YELLOW}⚠️ 클러스터 목록 조회 실패 (HTTP ${http_code:-?})${NC}"
        printf '%s\n' "$body" | head -c 300
        echo ""
        return 1
    fi

    local -a c_names=() c_gpu=() c_status=() c_pids=()
    local rec cname gpu_used cstatus cpid
    while IFS= read -r rec; do
        [[ -z "$rec" ]] && continue
        IFS=$'\x1f' read -r cname gpu_used cstatus cpid <<< "$rec"
        [[ -z "$cname" || "$cname" == "-" || "$cname" == "null" ]] && continue
        [[ "$gpu_used" != "true" ]] && gpu_used="false"
        [[ "$cstatus" == "null" || -z "$cstatus" ]] && cstatus="-"
        [[ "$cpid" == "null" ]] && cpid=""
        c_names+=("$cname")
        c_gpu+=("$gpu_used")
        c_status+=("$cstatus")
        c_pids+=("$cpid")
    done < <(printf '%s' "$body" | tr -d '\r' | jq -r '
        (if (.data | type) == "array" then .data
         elif (.data.list | type) == "array" then .data.list
         elif (.data.content | type) == "array" then .data.content
         else [] end)
        | .[]
        | [
            (.clusterName // .name // "-" | tostring),
            (if .isGpuUsed == true then "true" else "false" end),
            (if .clusterStatus == null then "-" else (.clusterStatus | tostring) end),
            (if .providerId == null then "" else (.providerId | tostring) end)
          ]
        | join("\u001f")
    ' 2>/dev/null)

    if [[ ${#c_names[@]} -eq 0 ]]; then
        echo -e "${YELLOW}⚠️ 조회된 클러스터가 없습니다.${NC}"
        return 1
    fi

    echo -e "   ${CYAN}현재 X_PROVIDER_NAME:${NC} ${X_PROVIDER_NAME:-"(empty)"}"
    echo -e "   ${CYAN}현재 X_PROVIDER_ID:${NC}   ${X_PROVIDER_ID:-"(empty)"}\n"
    echo -e "   📊 총 ${#c_names[@]}개 클러스터\n"
    printf "      %-4s  %-20s  %-10s  %-12s  %s\n" "#" "CLUSTER_NAME" "GPU_USED" "STATUS" "PROVIDER_ID"
    printf "      %-4s  %-20s  %-10s  %-12s  %s\n" "----" "--------------------" "----------" "------------" "------------------------------------"
    local i
    for i in "${!c_names[@]}"; do
        printf "      %-4s  %-20s  %-10s  %-12s  %s\n" \
            "$((i + 1))" \
            "${c_names[$i]}" \
            "${c_gpu[$i]}" \
            "${c_status[$i]}" \
            "${c_pids[$i]:-"(없음)"}"
    done
    echo ""
    echo -e "   💡 ${CYAN}[Enter]${NC}: 현재값 유지  ·  ${CYAN}[번호]${NC}: 클러스터 선택  ·  ${CYAN}[b]${NC}: 이전  ·  ${CYAN}[q]${NC}: 취소"
    echo ""

    local sel
    while true; do
        read -r -p "   ✏️ 클러스터 번호 선택 > " sel
        _step_input_handle "$sel" || return $?
        if [[ -z "$sel" ]]; then
            _print_keep_message "X_PROVIDER_ID / X_PROVIDER_NAME을"
            return 0
        fi
        if ! [[ "$sel" =~ ^[0-9]+$ ]] || ((sel < 1 || sel > ${#c_names[@]})); then
            echo -e "   ${RED}❌ 1~${#c_names[@]} 번호를 입력하세요.${NC}"
            continue
        fi
        i=$((sel - 1))
        if [[ -z "${c_pids[$i]}" ]]; then
            echo -e "   ${RED}❌ 선택한 클러스터에 providerId가 없습니다. 다른 클러스터를 선택하세요.${NC}"
            continue
        fi
        _vl_env_save_provider "$sdir" "${c_pids[$i]}" "${c_names[$i]}"
        echo -e "\n${GREEN}✅ 클러스터 선택 반영:${NC}"
        echo -e "   • X_PROVIDER_NAME: ${LIGHT_MAGENTA}${X_PROVIDER_NAME}${NC}"
        echo -e "   • X_PROVIDER_ID:   ${LIGHT_MAGENTA}${X_PROVIDER_ID}${NC}"
        log_execution "클러스터 선택" "NAME=${X_PROVIDER_NAME} ID=${X_PROVIDER_ID}"
        source "$sdir/config/env.sh"
        return 0
    done
}

# 스케줄 가능 노드 집계
_vl_env_record_schedulable_node() {
    local nname="$1" worker_nodes_json="$2"
    local -n _nc="$3" _fs="$4"
    ((_nc++)) || true
    if [[ -z "$_fs" ]] && echo "$worker_nodes_json" | jq -e --arg n "$nname" 'any(.[]; (.name // "") == $n)' >/dev/null 2>&1; then
        _fs="$nname"
    fi
}

# 클러스터 선택 및 노드 자동 설정
change_provider_id() {
    local sdir="$1"
    source "$sdir/config/env.sh"

    local _cl_ret=0
    _change_provider_from_cluster_list "$sdir" || _cl_ret=$?
    if [[ "$_cl_ret" -eq 2 || "$_cl_ret" -eq 3 ]]; then
        return "$_cl_ret"
    fi
    if [[ "$_cl_ret" -ne 0 ]]; then
        echo -e "\n${YELLOW}→ 수동 입력으로 전환합니다.${NC}\n"
        echo -e "${CYAN}현재 X_PROVIDER_ID: ${X_PROVIDER_ID:-"(empty)"}${NC} \n"
        local new_provider_id
        read -r -p "   >> 새로운 X_PROVIDER_ID 입력 > " new_provider_id
        _step_input_handle "$new_provider_id" || return $?
        if [[ -z "$new_provider_id" ]]; then
            _print_keep_message "X_PROVIDER_ID를"
        else
            export X_PROVIDER_ID="$new_provider_id"
            update_env_var_impl "X_PROVIDER_ID" "$new_provider_id" "$sdir/config/env.sh"
            echo -e "\n${GREEN}✅ X_PROVIDER_ID가 변경되었습니다:${NC} $X_PROVIDER_ID"
            log_execution "X_PROVIDER_ID 변경" "X_PROVIDER_ID를 $new_provider_id로 변경"
        fi
        echo ""
        echo -e "${CYAN}현재 X_PROVIDER_NAME: ${X_PROVIDER_NAME:-"(empty)"}${NC} \n"
        local new_provider_name
        read -r -p "   >> 새로운 X_PROVIDER_NAME 입력 > " new_provider_name
        _step_input_handle "$new_provider_name" || return $?
        if [[ -n "$new_provider_name" ]]; then
            export X_PROVIDER_NAME="$new_provider_name"
            _vl_env_upsert "X_PROVIDER_NAME" "$new_provider_name" "$sdir/config/env.sh"
            echo -e "${GREEN}✅ X_PROVIDER_NAME가 변경되었습니다:${NC} $X_PROVIDER_NAME"
            log_execution "X_PROVIDER_NAME 변경" "X_PROVIDER_NAME를 $new_provider_name로 변경"
        else
            _print_keep_message "X_PROVIDER_NAME을"
        fi
    fi
    if [[ -f "$sdir/scripts/common/vl_http.sh" ]]; then
        local __saved_BEARER_TOKEN="${BEARER_TOKEN:-}"
        _vl_env_ensure_http "$sdir" || true
        local resp
        resp=$(api_get_with_status "/multi-cluster/nodes" "4-1. worker_node_name (get)")
        parse_api_response "$resp"
        if [[ "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]] && command -v jq >/dev/null 2>&1 && echo "$API_PARSE_RESPONSE_BODY" | jq -e . >/dev/null 2>&1; then
            local nodes_json
            nodes_json=$(echo "$API_PARSE_RESPONSE_BODY" | jq -c '
                if (.data and (.data|type=="array")) then .data
                elif (.data and .data.list) then .data.list
                elif .list then .list
                elif .items then .items
                else [] end')
            local all_target_nodes_json worker_nodes_json
            all_target_nodes_json=$(echo "$nodes_json" | jq --arg pid "${X_PROVIDER_ID:-}" '
                if $pid != "" then [.[] | select((.providerId // .provider_id // "") == "" or (.providerId // .provider_id) == $pid)] else . end')
            worker_nodes_json=$(echo "$nodes_json" | jq --arg pid "${X_PROVIDER_ID:-}" '
                [.[] | select((.role // "") != "control-plane")]
                | if $pid != "" then [.[] | select((.providerId // .provider_id // "") == "" or (.providerId // .provider_id) == $pid)] else . end')
            local node_count=0 first_schedulable="" nname
            while IFS= read -r nname; do
                [[ -z "$nname" ]] && continue
                local detail_resp has_noschedule
                detail_resp=$(api_get_with_status "/nodes/${nname}" "NODE_NUM: node detail ($nname)" 2>/dev/null) || true
                parse_api_response "$detail_resp"
                if [[ ! "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]]; then
                    echo -e "${YELLOW}⚠️ 노드 상세 조회 실패: $nname (HTTP ${API_PARSE_HTTP_CODE:-?}) → taint 미검사, 스케줄 가능으로 간주${NC}" >&2
                    _vl_env_record_schedulable_node "$nname" "$worker_nodes_json" node_count first_schedulable
                    continue
                fi
                has_noschedule=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '
                    ((.data.data // .data // {}) | .spec.taints // [])
                    | map((.effect // "") | ascii_downcase)
                    | any(. == "noschedule")
                ' 2>/dev/null)
                if [[ -z "$has_noschedule" ]]; then
                    echo -e "${YELLOW}⚠️ 노드 $nname taint 파싱 실패 → 스케줄 가능으로 간주${NC}" >&2
                    _vl_env_record_schedulable_node "$nname" "$worker_nodes_json" node_count first_schedulable
                    continue
                fi
                if [[ "$has_noschedule" != "true" ]]; then
                    _vl_env_record_schedulable_node "$nname" "$worker_nodes_json" node_count first_schedulable
                fi
            done <<< "$(echo "$all_target_nodes_json" | jq -r '.[] | .name // empty')"
            [[ -z "$node_count" || "$node_count" -lt 0 ]] && node_count=0
            if [[ "$node_count" -ge 0 ]]; then
                export NODE_NUM="$node_count"
                _vl_env_upsert "NODE_NUM" "$node_count" "$sdir/config/env.sh"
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
                local prev_worker_name
                prev_worker_name=$(grep -E '^[[:space:]]*export[[:space:]]+WorkerNodeName=' "$sdir/config/env.sh" | sed -E 's/^[[:space:]]*export[[:space:]]+WorkerNodeName=\"?([^\"]*)\"?.*/\1/' | tail -1)
                export WorkerNodeName="$selected_worker_name"
                _vl_env_upsert "WorkerNodeName" "$selected_worker_name" "$sdir/config/env.sh"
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

# IMAGE_REPO(IMAGE_A) 변경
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
        export IMAGE_A="$processed_image_name"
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

# --- 요약 ---

_VL_ENV_SUMMARY_KEY_WIDTH=17

# 요약 한 줄 (빈 값=(not set))
_vl_env_summary_line() {
    local _key="$1"
    local _val="${2:-}"
    if [[ -z "$_val" ]]; then
        printf '   • %-*s: %b%s%b\n' "$_VL_ENV_SUMMARY_KEY_WIDTH" "$_key" "${YELLOW}" "(not set)" "${NC}"
    else
        printf '   • %-*s: %b%s%b\n' "$_VL_ENV_SUMMARY_KEY_WIDTH" "$_key" "${LIGHT_MAGENTA}" "$_val" "${NC}"
    fi
}

# 현재 환경변수 요약 블록
_print_current_env_block() {
    declare -f vl_normalize_portal_auth_env &>/dev/null && vl_normalize_portal_auth_env
    echo "📍 제품: VIOLA ｜ 인증 방식: $(vl_auth_kind_label "${ENVIRONMENT:-}") ｜ 환경 설정"
    echo ""
    echo "📌 현재 설정된 환경변수"
    echo ""

    _vl_env_summary_line "DOMAIN" "${DOMAIN:-}"
    _vl_env_summary_line "USER_ID" "${USER_ID:-}"
    _vl_env_summary_line "USER_EMAIL" "${USER_EMAIL:-}"
    local _cluster_disp=""
    if [[ -n "${X_PROVIDER_NAME:-}" && -n "${X_PROVIDER_ID:-}" ]]; then
        _cluster_disp="${X_PROVIDER_NAME} (${X_PROVIDER_ID})"
    elif [[ -n "${X_PROVIDER_NAME:-}" ]]; then
        _cluster_disp="${X_PROVIDER_NAME}"
    elif [[ -n "${X_PROVIDER_ID:-}" ]]; then
        _cluster_disp="(${X_PROVIDER_ID})"
    fi
    _vl_env_summary_line "CLUSTER" "$_cluster_disp"
    _vl_env_summary_line "NAMESPACE" "${NAMESPACE:-}"
    _vl_env_summary_line "IMAGE_A" "${IMAGE_A:-}"

    if [[ "${ENVIRONMENT:-}" == "Bearer" ]]; then
        local _jwt="${ACCESS_TOKEN:-$BEARER_TOKEN}"
        if [[ -z "$_jwt" ]]; then
            _vl_env_summary_line "ACCESS_TOKEN" ""
        else
            _vl_env_summary_line "ACCESS_TOKEN" "$(_secret_preview_line "$_jwt")"
        fi
    else
        local _ac="${AUTH_COOKIE:-${TOKEN:-}}"
        if [[ -z "$_ac" ]]; then
            _vl_env_summary_line "AUTH_COOKIE" ""
        else
            _vl_env_summary_line "AUTH_COOKIE" "$(_secret_preview_line "$_ac")"
        fi
    fi
    echo ""
    ui_divider thin
    echo ""
}

# 마법사 단계 제목
_vl_env_step_title() {
    case "$1" in
        token)    echo "AUTH_COOKIE (Auth)" ;;
        user)     echo "USER_ID / USER_EMAIL / Password" ;;
        provider) echo "클러스터 선택" ;;
        namespace) echo "NAMESPACE" ;;
        image)    echo "IMAGE_REPO" ;;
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

    if [[ ! -f "$sdir/config/env.sh" ]]; then
        echo "❌ 환경 설정 파일을 찾을 수 없습니다: $sdir/config/env.sh" 1>&2
        return 1
    fi
    source "$sdir/config/env.sh"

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
        [[ -f "$sdir/config/env.sh" ]] && source "$sdir/config/env.sh"
        _vl_env_wizard_clear
        _vl_env_print_header
        _print_current_env_block
        _print_env_wizard_preamble

        local step_ret=0
        _vl_env_run_wizard_step "$sdir" "$total_steps" "$current_step" "${step_keys[$((current_step - 1))]}" || step_ret=$?

        [[ -f "$sdir/config/env.sh" ]] && source "$sdir/config/env.sh"

        if [[ "$step_ret" -eq 2 ]]; then
            if [[ "$current_step" -gt 1 ]]; then
                current_step=$((current_step - 1))
            else
                _vl_env_wizard_clear
                return 2
            fi
        elif [[ "$step_ret" -eq 3 ]]; then
            echo -e "\n${YELLOW}K8S API Automation Test 스크립트 실행을 취소했습니다.${NC}"
            exit 0
        else
            current_step=$((current_step + 1))
        fi
    done

    _vl_env_wizard_clear
    _vl_env_print_header
    _print_current_env_block
    echo -e "${GREEN}✅ 환경 설정이 완료되었습니다.${NC}"
    sleep 3
}
