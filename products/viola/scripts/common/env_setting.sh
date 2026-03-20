#!/bin/bash
# =============================================================================
# K8s API 자동화 - env 환경 설정 변경 시스템
# =============================================================================

# PROJECT_ROOT / SCRIPT_DIR 일괄 설정 (common 스크립트 공통, 이미 설정돼 있으면 유지)
if [[ -z "${PROJECT_ROOT:-}" ]]; then
    _BOOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    export PROJECT_ROOT="$(cd "${_BOOT_DIR}/../.." && pwd)"
    unset _BOOT_DIR
fi
SCRIPT_DIR="${SCRIPT_DIR:-$PROJECT_ROOT}"
export SCRIPT_DIR

# =============================================================================
# 단계별 공통 옵션 안내 (Enter 유지 / 입력 변경 / b 이전 / q 취소)
# =============================================================================
_print_step_options() {
    echo -e "   ${YELLOW}💡- [Enter]: 현재값 유지   "
    echo -e "     - [입력]: 새값 변경   "
    echo -e "     - [b or B]: 이전 항목으로   "
    echo -e "     - [q or Q]: K8S API Automation Test 종료${NC}\n"
}

# 단계 입력 처리: b/B → return 2(이전), q/Q → return 3(취소), 그 외 → return 0
# 사용: read -r -p "   LABEL > " var; _step_input_handle "$var" || return $?
_step_input_handle() {
    local input="${1:-}"
    [[ "$input" == "b" || "$input" == "B" ]] && return 2
    [[ "$input" == "q" || "$input" == "Q" ]] && return 3
    return 0
}

# 설정 저장 안내 메시지 (공통)
_print_env_saved_message() {
    echo -e "\n${GREEN}✅ 설정이 config/env.sh 파일에 저장되었습니다.${NC}"
}

# 현재값 유지 안내 메시지 (공통). $1=항목명(조사 포함, 예: DOMAIN을), $2=추가 문구(옵션)
_print_keep_message() {
    local label="$1"
    local suffix="${2:-}"
    echo -e "\n${GREEN}✅ 현재 ${label} 유지합니다.${suffix}${NC}"
}

# =============================================================================
# 환경 설정 메뉴 - 항목별 함수 (인자: 프로젝트 루트 경로 sdir)
# return: 0=다음단계, 2=이전항목, 3=취소
# =============================================================================
change_domain() {
    local sdir="$1"
    echo -e "${CYAN}현재 DOMAIN: $DOMAIN${NC} \n"
    read -r -p "   >> 새로운 DOMAIN 입력(ex: https://bqa.cmp.console.okestro.cloud ) > " new_domain
    _step_input_handle "$new_domain" || return $?
    if [[ -z "$new_domain" ]]; then
        _print_keep_message "DOMAIN을"
        sleep 2
        return 0
    fi
    before=$(cat "$sdir/config/env.sh")
    local suffix="/v1/viola/admin/v1/k8s"
    local processed_domain="$new_domain"
    processed_domain="${processed_domain%/}"
    if [[ "$processed_domain" != *"$suffix"* ]]; then
        processed_domain="$processed_domain$suffix"
    fi

    export DOMAIN="$processed_domain"
    update_env_var_impl "DOMAIN_AUTH" "$processed_domain" "$sdir/config/env.sh"
    update_env_var_impl "DOMAIN" "$processed_domain" "$sdir/config/env.sh"
    after=$(cat "$sdir/config/env.sh")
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

change_user_and_password() {
    local sdir="$1"
    if [[ "$ENVIRONMENT" == "Bearer" ]]; then
        echo -e "${CYAN}현재 USER_ID: $USER_ID${NC} \n"
        read -r -p "   >> 새로운 USER_ID 입력 > " new_user_input
    else  #auth 환경
        echo -e "${CYAN}현재 USER_EMAIL: $USER_EMAIL${NC} \n"
        read -r -p "   >> 새로운 USER_EMAIL 입력 > " new_user_input
    fi

    _step_input_handle "$new_user_input" || return $?
    # 엔터(빈 입력) 시 기존 값을 new에 반영하여 하단 로직에서 오류 나지 않도록 함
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
        before=$(cat "$sdir/config/env.sh")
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
        after=$(cat "$sdir/config/env.sh")
        echo -e "\n${GREEN}✅ 사용자 식별 정보가 변경되었습니다.${NC} : $new_user_input"
        _print_env_saved_message
        log_execution "USER 정보 변경" "ENV=${ENVIRONMENT}, 입력=${new_user_input}"
        source "$sdir/config/env.sh"
        if [[ "$ENVIRONMENT" == "Bearer" ]]; then
            echo -e "\n${CYAN}현재 PASSWORD: $(mask_secret "$PASSWORD")${NC}"
            echo -e ">> [참고] 개발자 도구 켠 상태 > 로그인 > Network > issue API > Payload > password 값\n"
            read -r -p "   >> 새로운 PASSWORD 입력 > " new_password
            if [[ -n "$new_password" ]]; then
                before=$(cat "$sdir/config/env.sh")
                export PASSWORD="$new_password"
                if grep -q '^export PASSWORD=' "$sdir/config/env.sh"; then
                    update_env_var_impl "PASSWORD" "$new_password" "$sdir/config/env.sh"
                else
                    echo "export PASSWORD=\"$new_password\"" >> "$sdir/config/env.sh"
                fi
                after=$(cat "$sdir/config/env.sh")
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
        # 엔터로 현재값 유지 시 안내 (토큰 발급/갱신에 이 값이 사용됨을 명시)
        if [[ "$ENVIRONMENT" == "Bearer" ]]; then
            _print_keep_message "USER_ID를" " (토큰 발급/갱신 시 이 값이 사용됩니다.)"
        else
            _print_keep_message "USER_EMAIL을"
        fi
    fi
    
     echo ""
    # 새 값을 입력한 경우에만 사용자 정보 조회 API 호출 (엔터로 유지 시 404 등 오류 방지)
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
        # ensure_valid_bearer_token → reload_bearer_token → reload_token_env가 config/env.sh를 source하면서
        # DOMAIN을 viola/k8s URL로 덮어쓰므로, 사용자 정보 API 호출 시에만 TOKEN_ENV_FILE 비우기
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
                before=$(cat "$sdir/config/env.sh")
                export USER_ID="$found_user_id"
                if grep -q '^export USER_ID=' "$sdir/config/env.sh"; then
                    update_env_var_impl "USER_ID" "$found_user_id" "$sdir/config/env.sh"
                else
                    echo "export USER_ID=\"$found_user_id\"" >> "$sdir/config/env.sh"
                fi
                after=$(cat "$sdir/config/env.sh")
                echo -e "\n${GREEN}✅ USER_ID가 자동 설정되었습니다:${NC} $USER_ID"
            fi
            if [[ -n "$found_user_email" ]]; then
                before=$(cat "$sdir/config/env.sh")
                export USER_EMAIL="$found_user_email"
                update_env_var_impl "USER_EMAIL" "$found_user_email" "$sdir/config/env.sh"
                after=$(cat "$sdir/config/env.sh")
                echo -e "\n${GREEN}✅ USER_EMAIL이 응답값으로 갱신되었습니다:${NC} $USER_EMAIL"
            fi
            if [[ -n "$found_provider_id" ]]; then
                before=$(cat "$sdir/config/env.sh")
                export USER_PROVIDER_ID="$found_provider_id"
                if grep -q '^export USER_PROVIDER_ID=' "$sdir/config/env.sh"; then
                    update_env_var_impl "USER_PROVIDER_ID" "$found_provider_id" "$sdir/config/env.sh"
                else
                    echo "export USER_PROVIDER_ID=\"$found_provider_id\"" >> "$sdir/config/env.sh"
                fi
                after=$(cat "$sdir/config/env.sh")
                echo -e "\n${GREEN}✅ USER_PROVIDER_ID가 자동 설정되었습니다:${NC} $USER_PROVIDER_ID"
            fi
            if [[ -n "$found_username" ]]; then
                before=$(cat "$sdir/config/env.sh")
                export USER_NAME="$found_username"
                if grep -q '^export USER_NAME=' "$sdir/config/env.sh"; then
                    update_env_var_impl "USER_NAME" "$found_username" "$sdir/config/env.sh"
                else
                    echo "export USERNAME=\"$found_username\"" >> "$sdir/config/env.sh"
                fi
                after=$(cat "$sdir/config/env.sh")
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

change_namespace() {
    local sdir="$1"
    echo -e "${CYAN}현재 NAMESPACE: $NAMESPACE${NC}\n"
    read -r -p "   >> 새로운 NAMESPACE 입력 > " new_namespace
    _step_input_handle "$new_namespace" || return $?
    if [[ -n "$new_namespace" ]]; then
        before=$(cat "$sdir/config/env.sh")
        export NAMESPACE="$new_namespace"
        update_env_var_impl "NAMESPACE" "$new_namespace" "$sdir/config/env.sh"
        after=$(cat "$sdir/config/env.sh")
        echo -e "\n${GREEN}✅ NAMESPACE가 변경되었습니다:${NC} $NAMESPACE"
        _print_env_saved_message
        log_execution "NAMESPACE 변경" "NAMESPACE를 $new_namespace로 변경"
        source "$sdir/config/env.sh"
    else
        _print_keep_message "NAMESPACE를"
    fi
    sleep 3
}

change_token() {
    local sdir="$1"
    if [[ "$ENVIRONMENT" == "Auth" ]]; then
        source "$sdir/config/env.sh"
        local token_preview
        if declare -f mask_secret >/dev/null 2>&1; then
            token_preview=$(mask_secret "$TOKEN")
        else
            token_preview="${TOKEN:0:10}...${TOKEN: -10}"
        fi
        [[ -z "$TOKEN" ]] && token_preview="(empty)"
        echo -e "${CYAN}현재 TOKEN: ${token_preview}${NC}"
        read -r -p "   새로운 TOKEN 입력(ex. _oauth2_proxy=xxx ) > " new_token
        _step_input_handle "$new_token" || return $?
        if [[ -z "$new_token" ]]; then
            _print_keep_message "TOKEN을"
            sleep 2
            return 0
        fi
        if [[ -n "$new_token" ]]; then
            before=$(cat "$sdir/config/env.sh")
            export TOKEN="$new_token"
            awk -v new_token="$new_token" '{
                if ($0 ~ /^export TOKEN=/) { print "export TOKEN=\"" new_token "\"" } else { print $0 }
            }' "$sdir/config/env.sh" > "$sdir/config/env.sh.tmp" && mv "$sdir/config/env.sh.tmp" "$sdir/config/env.sh"
            after=$(cat "$sdir/config/env.sh")
            echo -e "\n${GREEN}✅ TOKEN이 변경되었습니다.${NC} : $new_token"
            log_execution "TOKEN 변경" "TOKEN 변경 완료"
            _print_env_saved_message
            source "$sdir/config/env.sh"
        fi
    elif [[ "$ENVIRONMENT" == "Bearer" ]]; then
        source "$sdir/config/env.sh"
        local _jwt="${ACCESS_TOKEN:-$BEARER_TOKEN}"
        local bearer_preview
        if declare -f mask_secret >/dev/null 2>&1; then
            bearer_preview=$(mask_secret "$_jwt")
        else
            bearer_preview="${_jwt:0:10}...${_jwt: -10}"
        fi
        [[ -z "$_jwt" ]] && bearer_preview="(empty)"
        echo -e "${CYAN}현재 ACCESS_TOKEN: ${bearer_preview}${NC}"
        read -r -p "   새로운 ACCESS_TOKEN 입력(ex. eyJhbGciOiJIUzI1NiIsIn.... ) > " new_bearer
        _step_input_handle "$new_bearer" || return $?
        if [[ -z "$new_bearer" ]]; then
            _print_keep_message "ACCESS_TOKEN을"
            sleep 2
            return 0
        fi
        if [[ -n "$new_bearer" ]]; then
            before=$(cat "$sdir/config/env.sh")
            local jwt_value="$new_bearer"
            export ACCESS_TOKEN="$jwt_value"
            if grep -q '^export ACCESS_TOKEN=' "$sdir/config/env.sh"; then
                update_env_var_impl "ACCESS_TOKEN" "$jwt_value" "$sdir/config/env.sh"
            else
                echo "export ACCESS_TOKEN=\"$jwt_value\"" >> "$sdir/config/env.sh"
            fi
            after=$(cat "$sdir/config/env.sh")
            echo -e "${GREEN}✅ ACCESS_TOKEN이 변경되었습니다.${NC} : $new_bearer"
            local bearer_preview_after
            if declare -f mask_secret >/dev/null 2>&1; then
                bearer_preview_after=$(mask_secret "$ACCESS_TOKEN")
            else
                bearer_preview_after="${ACCESS_TOKEN:0:10}...${ACCESS_TOKEN: -10}"
            fi
            echo -e "${CYAN}현재 ACCESS_TOKEN: ${bearer_preview_after}${NC}"
            log_execution "ACCESS_TOKEN 변경" "ACCESS_TOKEN 변경 완료"
            _print_env_saved_message
            source "$sdir/config/env.sh"
        fi
    else
        echo -e "${YELLOW}⚠️ 현재 환경에서는 TOKEN을 변경할 수 없습니다. (Auth/Bearer만 지원)${NC}"
    fi
    sleep 3
}

change_provider_id() {
    local sdir="$1"
    source "$sdir/config/env.sh"

    echo -e "\n [NOTE] 대시보드에서 X_PROVIDER_ID를 확인할 수 있습니다.(개발자 도구 활성화 필요) \n"
    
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
        local __saved_BEARER_TOKEN="${BEARER_TOKEN:-}"
        source "$sdir/scripts/common/vl_http.sh"
        if [[ "$ENVIRONMENT" == "Auth" ]]; then
            export ACCESS_TOKEN=""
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
            local provider_nodes_json
            provider_nodes_json=$(echo "$nodes_json" | jq --arg pid "${X_PROVIDER_ID:-}" '
                if $pid != "" then [.[] | select((.providerId // .provider_id // "") == $pid)] else . end')
            local node_count
            node_count=$(echo "$provider_nodes_json" | jq 'length')
            [[ -z "$node_count" || "$node_count" -lt 0 ]] && node_count=0
            if [[ "$node_count" -ge 0 ]]; then
                export NODE_NUM="$node_count"
                if grep -qE '^[[:space:]]*export[[:space:]]+NODE_NUM=' "$sdir/config/env.sh"; then
                    update_env_var_impl "NODE_NUM" "$node_count" "$sdir/config/env.sh"
                else
                    echo "export NODE_NUM=\"$node_count\"" >> "$sdir/config/env.sh"
                fi
                echo -e "\n${GREEN}✅ NODE_NUM 자동 설정:${NC} $NODE_NUM (providerId에 속한 노드 수)" >&2
            fi
            local worker_nodes_json
            worker_nodes_json=$(echo "$nodes_json" | jq --arg pid "${X_PROVIDER_ID:-}" '
                [.[] | select((.role // "") != "control-plane")]
                | if $pid != "" then [.[] | select((.providerId // .provider_id // "") == "" or (.providerId // .provider_id) == $pid)] else . end')
            local selected_worker_name
            selected_worker_name=$(echo "$worker_nodes_json" | jq -r '.[0].name // empty')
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
            export ACCESS_TOKEN="$__saved_jwt"
            export BEARER_TOKEN="$__saved_jwt"
        fi
    else
        echo -e "${YELLOW}⚠️ vl_http.sh 없음으로 사용자 조회 생략${NC}"
    fi
    _print_env_saved_message
    source "$sdir/config/env.sh"
    sleep 5
}

change_image_repo() {
    local sdir="$1"
    echo -e "${CYAN}현재 IMAGE_REPO: $IMAGE_A${NC}\n"
    read -r -p "   >> 새로운 IMAGE_REPO 입력(ex: bqa.harbor.okestro.cloud) > " new_image_name
    _step_input_handle "$new_image_name" || return $?
    if [[ -n "$new_image_name" ]]; then
        before=$(cat "$sdir/config/env.sh")
        local suffix="/library/nginx-golden:v1.1"
        local processed_image_name="$new_image_name"
        processed_image_name="${processed_image_name%/}"
        if [[ "$processed_image_name" != *"$suffix"* ]]; then
            processed_image_name="$processed_image_name$suffix"
        fi
        export IMAGE_A="$new_image_name"
        update_env_var_impl "IMAGE_A" "$processed_image_name" "$sdir/config/env.sh"
        after=$(cat "$sdir/config/env.sh")
        echo -e "\n${GREEN}✅ IMAGE_REPO가 변경되었습니다:${NC} $IMAGE_A"
        _print_env_saved_message
        log_execution "IMAGE_REPO 변경" "IMAGE_REPO를 $new_image_name으로 변경"
        source "$sdir/config/env.sh"
    else
        _print_keep_message "IMAGE_REPO를"
    fi
    sleep 3
}

# 헤더 + 현재 설정된 환경 변수 블록 출력 (env_settings_menu 내에서 재사용)
_print_current_env_block() {
    echo -e "${CYAN}==================================================================================================${NC}\n"
    echo -e " 💎 K8S API Automation Test"
    echo -e "   ➤ 환경 설정 및 수정 \n"
    echo -e "${CYAN}==================================================================================================${NC}\n"
    echo -e "${CYAN}🌍 [현재 설정된 환경 변수]${NC} \n"

    echo -e "   ▪ Environment: ${LIGHT_MAGENTA}${ENVIRONMENT}${NC}"
    echo -e "   ▪ Domain: ${LIGHT_MAGENTA}${DOMAIN}${NC}"
    echo -e "   ▪ Namespace: ${LIGHT_MAGENTA}${NAMESPACE}${NC}"
    echo -e "   ▪ Image Repo: ${LIGHT_MAGENTA}${IMAGE_A}${NC}"
    echo -e "   ▪ User ID: ${LIGHT_MAGENTA}${USER_ID}${NC}"
    echo -e "   ▪ User Email: ${LIGHT_MAGENTA}${USER_EMAIL}${NC}"
    echo -e "   ▪ X Provider ID: ${LIGHT_MAGENTA}${X_PROVIDER_ID}${NC}"

    if [[ "${ENVIRONMENT:-}" == "Bearer" ]]; then
        local _jwt="${ACCESS_TOKEN:-$BEARER_TOKEN}"
        if declare -f mask_secret >/dev/null 2>&1 && [[ -n "$_jwt" ]]; then
            echo -e "   ▪ Access Token: $(mask_secret "$_jwt")"
        elif [[ -n "$_jwt" ]]; then
            echo -e "   ▪ Access Token: ${_jwt:0:10}...${_jwt: -10}"
        else
            echo -e "   ▪ Access Token: ${LIGHT_MAGENTA}${NC}"
        fi
    else
        if [[ -n "${TOKEN:-}" ]]; then
            echo -e "   ▪ Cookie Token: ${TOKEN:0:20}...${TOKEN: -10}"
        else
            echo -e "   ▪ Cookie Token: ${LIGHT_MAGENTA}${NC}"
        fi
    fi
    echo -e "\n--------------------------------------------------------------------\n"
    _print_step_options
}

# =============================================================================
# 환경 설정 (Domain부터 차례대로 진행, Enter 유지 / b 이전 / q 취소)
# =============================================================================
env_settings_menu() {
    # 프로젝트 루트 사용 (시나리오 실행 후 SCRIPT_DIR 오염 방지 → PROJECT_ROOT 우선)
    local sdir="${PROJECT_ROOT:-$SCRIPT_DIR}"
    if [[ -z "$sdir" ]]; then
        _BOOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        sdir="$(cd "${_BOOT_DIR}/../.." && pwd)"
        unset _BOOT_DIR
    fi
    if [[ -f "$sdir/scripts/common/logger.sh" ]]; then
        source "$sdir/scripts/common/logger.sh"
    fi
    [[ -f "$sdir/scripts/common/vl_env_flow.sh" ]] && source "$sdir/scripts/common/vl_env_flow.sh"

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

        local step_ret=0
        case "$current_step" in
            1)
                echo -e "${CYAN}━━━ [1/$total_steps] DOMAIN ━━━${NC}\n"
                change_domain "$sdir" || step_ret=$?
                ;;
            2)
                if [[ "$ENVIRONMENT" == "Auth" ]]; then
                    echo -e "${CYAN}━━━ [2/$total_steps] TOKEN (Auth) ━━━${NC}\n"
                    change_token "$sdir" || step_ret=$?
                else
                    echo -e "${CYAN}━━━ [2/$total_steps] USER_ID / USER_EMAIL / Password ━━━${NC}\n"
                    change_user_and_password "$sdir" || step_ret=$?
                fi
                ;;
            3)
                if [[ "$ENVIRONMENT" == "Auth" ]]; then
                    echo -e "${CYAN}━━━ [3/$total_steps] USER_ID / USER_EMAIL / Password ━━━${NC}\n"
                    change_user_and_password "$sdir" || step_ret=$?
                else
                    echo -e "${CYAN}━━━ [3/$total_steps] NAMESPACE ━━━${NC}\n"
                    echo -e " >> [Pre-Condition] VIOLA에서 NAMESPACE 사전 생성 필요 \n"
                    change_namespace "$sdir" || step_ret=$?
                fi
                ;;
            4)
                if [[ "$ENVIRONMENT" == "Auth" ]]; then
                    echo -e "${CYAN}━━━ [4/$total_steps] NAMESPACE ━━━${NC}\n"
                    echo -e " >> [Pre-Condition] VIOLA에서 NAMESPACE 사전 생성 필요 \n"
                    change_namespace "$sdir" || step_ret=$?
                else
                    echo -e "${CYAN}━━━ [4/$total_steps] X_PROVIDER_ID ━━━${NC}\n"
                    change_provider_id "$sdir" || step_ret=$?
                fi
                ;;
            5)
                if [[ "$ENVIRONMENT" == "Auth" ]]; then
                    echo -e "${CYAN}━━━ [5/$total_steps] X_PROVIDER_ID ━━━${NC}\n"
                    change_provider_id "$sdir" || step_ret=$?
                else
                    echo -e "${CYAN}━━━ [5/$total_steps] IMAGE_REPO ━━━${NC}\n"
                    change_image_repo "$sdir" || step_ret=$?
                fi
                ;;
            6)
                echo -e "${CYAN}━━━ [6/$total_steps] IMAGE_REPO ━━━${NC}\n"
                change_image_repo "$sdir" || step_ret=$?
                ;;
        esac

        [[ -f "$sdir/config/env.sh" ]] && source "$sdir/config/env.sh"

        if [[ "$step_ret" -eq 2 ]]; then
            [[ "$current_step" -gt 1 ]] && current_step=$((current_step - 1))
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