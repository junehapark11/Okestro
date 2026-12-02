#!/bin/bash
# Viola 환경 설정 마법사 — 단계별 변경 (DOMAIN · 토큰 · 사용자 · 클러스터 · 네임스페이스 · HARBOR REPO)
# main.sh 가 source 한다 (순서: ui → store → steps → wizard). 직접 실행하지 않는다.

# --- 마법사 단계 ---

# DOMAIN 단계 제목·현재값
_vl_env_print_domain_fields() {
    local total_steps="${1:-}"
    if [[ -n "$total_steps" ]]; then
        echo -e "📝 [1/$total_steps] ${BLUE}포탈 주소${NC}"
    else
        echo -e "📝 ${BLUE}포탈 주소${NC}"
    fi
    echo ""
    local _dh
    _dh="$(_vl_domain_host)"
    printf '현재 DOMAIN: %b%s%b\n' "${LIGHT_MAGENTA}" "${_dh:-설정값 없음}" "${NC}"
    echo ""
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
    [[ -f "${VL_CONFIG_DIR:-$sdir/config}/env.sh" ]] && source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
    _vl_env_wizard_clear
    _vl_env_print_header
    _print_current_env_block
    _print_env_wizard_preamble
    _vl_env_print_domain_fields "$total_steps"
}

# /etc/hosts에 한 줄 추가 (쓰기 권한 없으면 sudo 사용)
_vl_hosts_append() {
    local line="$1"
    if [[ -w /etc/hosts ]]; then
        echo "$line" >> /etc/hosts
    elif command -v sudo >/dev/null 2>&1; then
        echo "$line" | sudo tee -a /etc/hosts >/dev/null
    else
        return 1
    fi
}

# DOMAIN 변경·검증·hosts 선택 반영
change_domain() {
    local sdir="$1"
    local total_steps="${2:-}"
    _vl_env_print_domain_fields "$total_steps"
    local new_domain=""
    while true; do
        read -r -p "   ✏️ 새로운 DOMAIN 입력(ex: https://bqa.cmp.console.okestro.cloud ) > " new_domain
        _step_input_handle "$new_domain" || return $?
        if [[ -z "$new_domain" ]]; then
            _print_keep_message "DOMAIN을"
            sleep 2
            return 0
        fi
        if ! is_valid_viola_domain_input "$new_domain"; then
            echo -e "   ${YELLOW}⚠️ DOMAIN 형식이 올바르지 않습니다. (https:// 또는 http:// 로 시작)${NC}"
            sleep 2
            _vl_redraw_domain_wizard_screen "$sdir" "$total_steps"
            continue
        fi
        break
    done
    # 입력값은 호스트만 사용 (/v1/viola... 경로를 붙여 입력해도 제거).
    # 버전 확인 전이므로 기존 버전 값이 있으면 그에 맞게, 없으면 admin 경로로 임시 설정하고
    # 버전 확인 직후 _vl_apply_domain_for_version 에서 확정한다.
    local domain_host_only processed_domain
    domain_host_only="$(_vl_domain_host "$new_domain")"
    domain_host_only="${domain_host_only%/}"
    processed_domain="$(_vl_domain_with_version "$domain_host_only" "${SOLUTION_VERSION_VIOLA:-${SOLUTION_VERSION:-}}")"

    _vl_env_set "$sdir" "DOMAIN_AUTH" "$processed_domain"
    _vl_env_set "$sdir" "DOMAIN" "$processed_domain"
    echo -e "\n✅ DOMAIN이 변경되었습니다: $(_vl_domain_host)"
    log_execution "DOMAIN 변경" "DOMAIN을 $processed_domain으로 변경"
    _print_env_saved_message
    source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
    echo ""
    echo ">> Viola 자동화 스크립트를 실행하기 위해 /etc/hosts에 최초 등록이 필요합니다."
    read -r -p "   현재 DOMAIN 호스트를 /etc/hosts에 추가하시겠습니까? (y/N): " add_hosts_choice
    if [[ "$add_hosts_choice" == "y" || "$add_hosts_choice" == "Y" || "$add_hosts_choice" == "yes" || "$add_hosts_choice" == "Yes" ]]; then
        local domain_url="$new_domain"
        local domain_host="${domain_url#*://}"
        domain_host="${domain_host%%/*}"
        domain_host="${domain_host%%:*}"
        if [[ -z "$domain_host" ]]; then
            echo -e "\n   ${YELLOW}⚠️ DOMAIN 호스트명을 파싱하지 못했습니다. (/etc/hosts 추가 건너뜀)${NC}"
        else
            echo ""
            read -r -p "   ✏️ VIP 또는 Master Node IP 입력 (ex: 10.0.0.10) > " host_ip
            if [[ -z "$host_ip" ]]; then
                echo -e "   ${YELLOW}⚠️ IP가 비어 있습니다. (/etc/hosts 추가 건너뜀)${NC}"
            else
                local entry="$host_ip $domain_host"
                if grep -qE "^[[:space:]]*${host_ip}[[:space:]]+${domain_host}(\\s|$)" /etc/hosts 2>/dev/null; then
                    echo -e "   ${YELLOW}⚠️ 동일한 항목이 이미 /etc/hosts에 존재합니다: $entry${NC}"
                else
                    if grep -qE "^[[:space:]]*[^#].*[[:space:]]${domain_host}(\\s|$)" /etc/hosts 2>/dev/null; then
                        echo -e "   ${YELLOW}⚠️ /etc/hosts에 ${domain_host}가 다른 IP로 이미 존재합니다. 새 항목을 추가합니다.${NC}"
                    fi
                    if _vl_hosts_append "$entry"; then
                        echo "✅ /etc/hosts에 추가됨: $entry"
                    else
                        echo -e "   ${RED}❌ /etc/hosts 추가 실패 (sudo 권한 필요)${NC}"
                    fi
                    log_execution "/etc/hosts 추가" "$entry 추가"
                fi
            fi
        fi
    fi
    sleep 3
}

# 토큰·쿠키 입력 (0=유지, 1=신규, 2/3=이전/취소)
_vl_env_token_prompt_and_read() {
    local var_label="$1" current_val="$2" prompt_hint="$3" keep_label="$4"
    local preview="$(preview_secret "$current_val")"
    [[ -z "$current_val" ]] && preview="설정값 없음"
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
    source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"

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
        ' "${VL_CONFIG_DIR:-$sdir/config}/env.sh" > "${VL_CONFIG_DIR:-$sdir/config}/env.sh.tmp" && mv "${VL_CONFIG_DIR:-$sdir/config}/env.sh.tmp" "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
        echo -e "\n✅ AUTH_COOKIE 변경 완료"
        log_execution "AUTH_COOKIE 변경" "AUTH_COOKIE 변경 완료"
        _print_env_saved_message
        source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
        declare -f vl_normalize_portal_auth_env &>/dev/null && vl_normalize_portal_auth_env
    elif [[ "$ENVIRONMENT" == "Bearer" ]]; then
        local _jwt="${ACCESS_TOKEN:-$BEARER_TOKEN}"
        _vl_env_token_prompt_and_read "ACCESS_TOKEN" "$_jwt" "(ex. eyJhbGciOiJIUzI1NiIsIn.... )" "ACCESS_TOKEN을"
        _tok_rc=$?
        [[ "$_tok_rc" -eq 0 || "$_tok_rc" -eq 2 || "$_tok_rc" -eq 3 ]] && return "$_tok_rc"
        _vl_env_set "$sdir" "ACCESS_TOKEN" "$_vl_new_token"
        echo "✅ ACCESS_TOKEN 변경 완료"
        printf '현재 ACCESS_TOKEN: %b%s%b\n' "${LIGHT_MAGENTA}" "$(preview_secret "$ACCESS_TOKEN")" "${NC}"
        log_execution "ACCESS_TOKEN 변경" "ACCESS_TOKEN 변경 완료"
        _print_env_saved_message
        source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
    else
        echo -e "   ${YELLOW}⚠️ 현재 환경에서는 AUTH_COOKIE/ACCESS_TOKEN을 변경할 수 없습니다. (Auth/Bearer만 지원)${NC}"
    fi
    sleep 3
}

# USER_ID/EMAIL·PASSWORD·프로필 동기화
change_user_and_password() {
    local sdir="$1"
    if [[ "$ENVIRONMENT" == "Bearer" ]]; then
        printf '현재 USER_ID: %b%s%b\n' "${LIGHT_MAGENTA}" "${USER_ID:-설정값 없음}" "${NC}"
        echo ""
        read -r -p "   ✏️ 새로운 USER_ID 입력 > " new_user_input
    else
        printf '현재 USER_EMAIL: %b%s%b\n' "${LIGHT_MAGENTA}" "${USER_EMAIL:-설정값 없음}" "${NC}"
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
            _vl_env_set "$sdir" "USER_ID" "$new_user_input"
        else
            _vl_env_set "$sdir" "USER_EMAIL" "$new_user_input"
            if [[ -z "${USER_ID:-}" ]]; then
                _vl_env_set "$sdir" "USER_ID" "$new_user_input"
            fi
        fi
        log_execution "USER 정보 변경" "ENV=${ENVIRONMENT}, 입력=${new_user_input}"
        source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
        if [[ "$ENVIRONMENT" == "Bearer" ]]; then
            echo ""
            echo -e "   ${YELLOW}⚠️ USER_ID가 변경되면 새 계정에 맞는 PASSWORD 입력이 필요합니다.${NC}"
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
                echo -e "   ${YELLOW}⚠️ PASSWORD는 필수입니다. 새 PASSWORD를 입력하세요.${NC}"
                sleep 1
                printf '\033[1A\033[2K\033[1A\033[2K'
            done
            _vl_env_set "$sdir" "PASSWORD" "$new_password"
            echo ""
            echo "✅ PASSWORD 변경 완료"
            log_execution "PASSWORD 변경" "PASSWORD 변경 완료"
            echo ""
            if declare -f start_token_refresh_daemon >/dev/null 2>&1; then
                local _log_root="${LOG_ROOT:-$(cd "${PROJECT_ROOT:-$sdir}/../.." 2>/dev/null && pwd)/logs}"
                local _tk
                # 이전 계정 토큰으로 refresh하지 않도록 비움 → 새 USER_ID/PASSWORD로 발급
                for _tk in ACCESS_TOKEN REFRESH_TOKEN BEARER_TOKEN; do
                    unset "$_tk"
                    if grep -qE "^[[:space:]]*export[[:space:]]+${_tk}=" "${VL_CONFIG_DIR:-$sdir/config}/env.sh" 2>/dev/null; then
                        update_env_var_impl "$_tk" "" "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
                    fi
                done
                # 상세 과정은 token_viola.log만 — 화면에는 성공 한 줄, 실패 시 점검 결과
                if TOKEN_QUIET=1 \
                   LOG_ROOT="$_log_root" \
                   TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$_log_root/token_viola.log}" \
                   start_token_refresh_daemon 2>/dev/null; then
                    # shellcheck source=/dev/null
                    source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
                    echo "✅ ACCESS_TOKEN 발급 완료"
                else
                    # 실패 원인은 위 진단(❌ 토큰 발급 실패: …)에 나옴 — 다음 화면으로 넘어가며 지워지지 않도록 대기
                    echo ""
                    read -rp "   Enter를 누르면 계속합니다..." _
                fi
            else
                echo -e "   ${RED}❌ 토큰 모듈을 불러오지 못했습니다.${NC}"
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
    if [[ "$user_typed_new_value" -eq 1 ]] && [[ -f "$sdir/scripts/common/viola-http/vl_http.sh" ]]; then
        source "$sdir/scripts/common/viola-http/vl_http.sh"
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
            local found_user_id found_username found_user_email
            if [[ "$ENVIRONMENT" == "Bearer" ]]; then
                found_user_email=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.email // empty')
                found_user_id=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.userId // empty')
                found_username=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.userName // empty')
            else
                found_user_id=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.id // .data.userId // .userId // .id // empty')
                found_username=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.username // .data.userName // .username // .userName // .name // empty')
            fi
            if [[ -n "$found_user_id" ]]; then
                if [[ "$ENVIRONMENT" == "Bearer" && "$user_typed_new_value" -eq 1 && "$found_user_id" != "${USER_ID:-}" ]]; then
                    echo -e "   ${YELLOW}ℹ️ my-page USER_ID(${found_user_id}) ≠ 입력값(${USER_ID}) — 입력값을 유지합니다.${NC}"
                    echo -e "   ${LIGHT_GRAY:-}(토큰이 새 계정으로 갱신되지 않았을 수 있습니다. PASSWORD를 확인하세요)${NC}"
                else
                    _vl_env_set "$sdir" "USER_ID" "$found_user_id"
                fi
            fi
            if [[ -n "$found_user_email" ]]; then
                _vl_env_set "$sdir" "USER_EMAIL" "$found_user_email"
            fi
            if [[ -n "$found_username" ]]; then
                _vl_env_set "$sdir" "USER_NAME" "$found_username"
            fi
            _vl_env_print_user_info_block
        else
            echo -e "   ${YELLOW}⚠️ 사용자 정보 조회 실패 (HTTP $API_PARSE_HTTP_CODE)${NC}"
        fi
        if [[ "$ENVIRONMENT" == "Auth" ]]; then
            export ACCESS_TOKEN="$__saved_jwt"
            export BEARER_TOKEN="$__saved_jwt"
        fi
        export DOMAIN="$original_DOMAIN"
    elif [[ "$user_typed_new_value" -eq 1 ]] && [[ ! -f "$sdir/scripts/common/viola-http/vl_http.sh" ]]; then
        echo -e "   ${YELLOW}⚠️ vl_http.sh 파일을 찾을 수 없어 사용자 조회를 생략합니다.${NC}"
    fi
    source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
    sleep 4
}

# 클러스터 목록 선택·X_PROVIDER 저장
_change_provider_from_cluster_list() {
    local sdir="$1"

    if [[ ! -f "$sdir/scripts/common/viola-http/vl_http.sh" ]]; then
        echo -e "   ${YELLOW}⚠️ 클러스터 목록을 조회할 수 없습니다.${NC}"
        return 1
    fi
    if ! command -v jq >/dev/null 2>&1; then
        echo -e "   ${YELLOW}⚠️ 클러스터 목록을 파싱할 수 없습니다.${NC}"
        return 1
    fi
    _vl_env_ensure_http "$sdir" || return 1

    if ! declare -f api_get_v2_with_status >/dev/null 2>&1; then
        echo -e "   ${YELLOW}⚠️ 클러스터 목록을 조회할 수 없습니다.${NC}"
        return 1
    fi

    echo -e "   ${CYAN}⏳ 클러스터 목록 조회 중...${NC}\n"
    export VL_HTTP_OMIT_PROVIDER_HEADERS=1
    local resp
    resp=$(api_get_clusters_with_status "클러스터 목록 조회 (환경 설정)") || true
    unset VL_HTTP_OMIT_PROVIDER_HEADERS
    parse_api_response "$resp"

    local http_code="${API_PARSE_HTTP_CODE:-}"
    local body="${API_PARSE_RESPONSE_BODY:-}"
    local ok
    ok=$(printf '%s' "$body" | tr -d '\r' | jq -r '.success // empty' 2>/dev/null)

    if [[ ! "$http_code" =~ ^(200|201|202)$ || "$ok" != "true" ]]; then
        echo -e "   ${YELLOW}⚠️ 클러스터 목록 조회 실패 (HTTP ${http_code:-?})${NC}"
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
        echo -e "   ${YELLOW}⚠️ 조회된 클러스터가 없습니다.${NC}"
        return 1
    fi

    echo -e "   ${CYAN}현재 X_PROVIDER_NAME:${NC} ${X_PROVIDER_NAME:-설정값 없음}"
    echo -e "   ${CYAN}현재 X_PROVIDER_ID:${NC}   ${X_PROVIDER_ID:-설정값 없음}\n"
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
            "${c_pids[$i]:-"-"}"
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
            echo -e "   ${YELLOW}⚠️ 1~${#c_names[@]} 중에서 선택하세요.${NC}"
            sleep 1
            printf '\033[1A\033[2K\033[1A\033[2K'
            continue
        fi
        i=$((sel - 1))
        if [[ -z "${c_pids[$i]}" ]]; then
            echo -e "   ${RED}❌ 선택한 클러스터에 providerId가 없습니다. 다른 클러스터를 선택하세요.${NC}"
            sleep 1
            printf '\033[1A\033[2K\033[1A\033[2K'
            continue
        fi
        _vl_env_save_provider "$sdir" "${c_pids[$i]}" "${c_names[$i]}"
        echo ""
        echo "✅ 클러스터 선택 반영 완료"
        _vl_env_print_kv_line "X_PROVIDER_NAME" "${X_PROVIDER_NAME:-}"
        _vl_env_print_kv_line "X_PROVIDER_ID" "${X_PROVIDER_ID:-}"
        log_execution "클러스터 선택" "NAME=${X_PROVIDER_NAME} ID=${X_PROVIDER_ID}"
        source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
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
    source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"

    local _cl_ret=0
    _change_provider_from_cluster_list "$sdir" || _cl_ret=$?
    if [[ "$_cl_ret" -eq 2 || "$_cl_ret" -eq 3 ]]; then
        return "$_cl_ret"
    fi
    if [[ "$_cl_ret" -ne 0 ]]; then
        echo -e "\n   ${YELLOW}→ 수동 입력으로 전환합니다.${NC}\n"
        echo -e "   ${CYAN}현재 X_PROVIDER_ID:${NC} ${X_PROVIDER_ID:-설정값 없음}\n"
        local new_provider_id
        read -r -p "   ✏️ 새로운 X_PROVIDER_ID 입력 > " new_provider_id
        _step_input_handle "$new_provider_id" || return $?
        if [[ -z "$new_provider_id" ]]; then
            _print_keep_message "X_PROVIDER_ID를"
        else
            _vl_env_set "$sdir" "X_PROVIDER_ID" "$new_provider_id"
            echo -e "\n✅ X_PROVIDER_ID 변경 완료"
            log_execution "X_PROVIDER_ID 변경" "X_PROVIDER_ID를 $new_provider_id로 변경"
        fi
        echo ""
        echo -e "   ${CYAN}현재 X_PROVIDER_NAME:${NC} ${X_PROVIDER_NAME:-설정값 없음}\n"
        local new_provider_name
        read -r -p "   ✏️ 새로운 X_PROVIDER_NAME 입력 > " new_provider_name
        _step_input_handle "$new_provider_name" || return $?
        if [[ -n "$new_provider_name" ]]; then
            _vl_env_set "$sdir" "X_PROVIDER_NAME" "$new_provider_name"
            echo "✅ X_PROVIDER_NAME 변경 완료"
            log_execution "X_PROVIDER_NAME 변경" "X_PROVIDER_NAME를 $new_provider_name로 변경"
        else
            _print_keep_message "X_PROVIDER_NAME을"
        fi
    fi
    if [[ -f "$sdir/scripts/common/viola-http/vl_http.sh" ]]; then
        local __saved_BEARER_TOKEN="${BEARER_TOKEN:-}"
        _vl_env_ensure_http "$sdir" || true
        local resp
        resp=$(api_get_nodes_with_status "4-1. worker_node_name (get)")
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
                detail_resp=$(api_get_node_detail_with_status "$nname" "NODE_NUM: node detail ($nname)" 2>/dev/null) || true
                parse_api_response "$detail_resp"
                if [[ ! "$API_PARSE_HTTP_CODE" =~ ^(200|201|202)$ ]]; then
                    echo -e "   ${YELLOW}⚠️ 노드 상세 조회 실패: $nname (HTTP ${API_PARSE_HTTP_CODE:-?}) → taint 미검사, 스케줄 가능으로 간주${NC}" >&2
                    _vl_env_record_schedulable_node "$nname" "$worker_nodes_json" node_count first_schedulable
                    continue
                fi
                has_noschedule=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '
                    ((.data.data // .data // {}) | .spec.taints // [])
                    | map((.effect // "") | ascii_downcase)
                    | any(. == "noschedule")
                ' 2>/dev/null)
                if [[ -z "$has_noschedule" ]]; then
                    echo -e "   ${YELLOW}⚠️ 노드 $nname taint 파싱 실패 → 스케줄 가능으로 간주${NC}" >&2
                    _vl_env_record_schedulable_node "$nname" "$worker_nodes_json" node_count first_schedulable
                    continue
                fi
                if [[ "$has_noschedule" != "true" ]]; then
                    _vl_env_record_schedulable_node "$nname" "$worker_nodes_json" node_count first_schedulable
                fi
            done <<< "$(echo "$all_target_nodes_json" | jq -r '.[] | .name // empty')"
            [[ -z "$node_count" || "$node_count" -lt 0 ]] && node_count=0
            _vl_env_set "$sdir" "NODE_NUM" "$node_count"

            local node_pick="ok"
            local selected_worker_name="$first_schedulable"
            if [[ -z "$selected_worker_name" ]]; then
                selected_worker_name=$(echo "$worker_nodes_json" | jq -r '.[0].name // empty')
                [[ -n "$selected_worker_name" ]] && node_pick="nosched"
            fi
            if [[ -z "$selected_worker_name" ]]; then
                selected_worker_name=$(echo "$nodes_json" | jq -r '.[0].name // empty')
                [[ -n "$selected_worker_name" ]] && node_pick="cp"
            fi
            if [[ -z "$selected_worker_name" ]]; then
                node_pick="empty"
                _vl_env_set "$sdir" "WorkerNodeName" ""
            else
                _vl_env_set "$sdir" "WorkerNodeName" "$selected_worker_name"
            fi

            echo ""
            echo "⚙️ 노드 정보 자동 설정"
            _vl_env_print_kv_line "NODE_NUM" "${NODE_NUM:-}"
            _vl_env_print_kv_line "WORKER_NODE_NAME" "${WorkerNodeName:-}"
            case "$node_pick" in
                ok)
                    echo "   ℹ️ 기준: NoSchedule taint가 없는 노드 수 / 그중 첫 번째 워커 노드"
                    ;;
                nosched)
                    echo -e "   ${YELLOW}⚠️ NoSchedule taint가 없는 Worker Node가 없어 첫 번째 Worker Node를 사용합니다.${NC}"
                    ;;
                cp)
                    echo -e "   ${YELLOW}⚠️ control-plane 노드만 있어 첫 번째 노드를 사용합니다.${NC}"
                    ;;
                empty)
                    echo -e "   ${YELLOW}⚠️ 노드 목록이 비어 있습니다.${NC}"
                    ;;
            esac
        else
            echo -e "   ${YELLOW}⚠️ 노드 조회 실패 (HTTP $API_PARSE_HTTP_CODE)${NC}"
            echo "$API_PARSE_RESPONSE_BODY" | head -c 300
            echo ""
        fi
        if [[ "$ENVIRONMENT" == "Auth" ]]; then
            export BEARER_TOKEN="$__saved_BEARER_TOKEN"
        fi
    else
        echo -e "   ${YELLOW}⚠️ vl_http.sh 파일을 찾을 수 없어 노드 자동 설정을 생략합니다.${NC}"
    fi
    echo ""
    echo "✅ config/env.sh 저장 완료"
    source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
    sleep 4
}

# NAMESPACE 생성 후 확인·저장
_change_namespace_create() {
    local sdir="$1"

    local user_label="${USER_ID:-${USER_EMAIL:-}}"
    if [[ -z "$user_label" ]]; then
        echo -e "   ${RED}❌ 사용자 정보가 설정되지 않았습니다. 이전 단계에서 USER_ID 또는 USER_EMAIL을 설정하세요.${NC}"
        return 0
    fi
    if [[ -z "${X_PROVIDER_ID:-}" ]]; then
        echo -e "   ${RED}❌ X_PROVIDER_ID가 설정되지 않았습니다. 클러스터 선택 후 다시 시도하세요.${NC}"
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

    echo ""
    echo "   🔄 NAMESPACE 생성 및 확인 중..."
    printf '      %-20s: %s\n' "name" "$new_namespace"
    printf '      %-20s: %s\n' "userId" "$user_label"
    echo ""

    local post_resp post_code
    post_resp=$(api_post_with_status "/namespaces" "$body_ns" "NAMESPACE 생성 (환경 설정)") || true
    parse_api_response "$post_resp"
    post_code="${API_PARSE_HTTP_CODE:-}"

    if [[ ! "$post_code" =~ ^(200|201|202)$ ]]; then
        echo -e "   ${YELLOW}⚠️ NAMESPACE 생성 실패 (HTTP ${post_code:-?}) — 입력한 NAMESPACE 존재 여부를 확인합니다.${NC}"
    fi

    local get_resp get_code get_body
    get_resp=$(api_get_with_status "/namespaces/${new_namespace}" "NAMESPACE 확인 (환경 설정)") || true
    parse_api_response "$get_resp"
    get_code="${API_PARSE_HTTP_CODE:-}"
    get_body="${API_PARSE_RESPONSE_BODY:-}"

    local get_ok ns_phase
    get_ok=$(printf '%s' "$get_body" | tr -d '\r' | jq -r '.success // empty' 2>/dev/null)
    ns_phase=$(printf '%s' "$get_body" | tr -d '\r' | jq -r '
        .data.data.status.phase // .data.status.phase // empty
    ' 2>/dev/null)

    if [[ "$get_code" =~ ^(200|201|202)$ && "$get_ok" == "true" ]]; then
        _vl_env_set "$sdir" "NAMESPACE" "$new_namespace"
        log_execution "NAMESPACE 설정" "NAMESPACE=$new_namespace"
        source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
        echo "   ✅ NAMESPACE 설정 완료"
        printf '      %-20s: %s\n' "NAMESPACE" "${NAMESPACE}"
        printf '      %-20s: %s\n' "status.phase" "${ns_phase:-"(unknown)"}"
        echo ""
        echo "✅ config/env.sh 저장 완료"
    else
        echo -e "   ${RED}❌ NAMESPACE 확인 실패 (HTTP ${get_code:-?}) — NAMESPACE 설정을 변경하지 않습니다. (현재: ${NAMESPACE:-설정값 없음})${NC}"
    fi
    return 0
}

# NAMESPACE 목록 선택·저장
_change_namespace_select_from_list() {
    local sdir="$1"

    if [[ -z "${X_PROVIDER_ID:-}" ]]; then
        echo -e "   ${RED}❌ X_PROVIDER_ID가 설정되지 않았습니다. 클러스터 선택 후 다시 시도하세요.${NC}"
        return 0
    fi
    _vl_env_ensure_http "$sdir" || return 0

    echo -e "   ${CYAN}⏳ NAMESPACE 목록 조회 중...${NC}\n"
    local resp http_code body
    resp=$(api_get_namespaces_with_status "NAMESPACE 목록 조회 (환경 설정)") || true
    parse_api_response "$resp"
    http_code="${API_PARSE_HTTP_CODE:-}"
    body="${API_PARSE_RESPONSE_BODY:-}"

    local ok
    ok=$(printf '%s' "$body" | tr -d '\r' | jq -r '.success // empty' 2>/dev/null)
    if [[ ! "$http_code" =~ ^(200|201|202)$ || "$ok" != "true" ]]; then
        echo -e "   ${YELLOW}⚠️ NAMESPACE 목록 조회 실패 (HTTP ${http_code:-?})${NC}"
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
         elif (.data.items | type) == "array" then .data.items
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
        echo -e "   ${YELLOW}⚠️ 조회된 NAMESPACE가 없습니다. [1] 새로 생성을 선택하세요.${NC}"
        return 0
    fi

    echo -e "   ${CYAN}현재 NAMESPACE:${NC} ${NAMESPACE:-설정값 없음}\n"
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
            sleep 1
            printf '\033[1A\033[2K\033[1A\033[2K'
            continue
        fi
        i=$((sel - 1))
        echo ""
        echo "✅ NAMESPACE 선택 완료"
        printf '      %-20s: %s\n' "NAMESPACE" "${ns_names[$i]}"
        printf '      %-20s: %s\n' "status.phase" "${ns_phases[$i]}"
        echo ""
        _vl_env_save_namespace "$sdir" "${ns_names[$i]}"
        echo "✅ config/env.sh 저장 완료"
        return 0
    done
}

# NAMESPACE 생성 또는 목록 선택
change_namespace() {
    local sdir="$1"
    source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"

    printf '현재 NAMESPACE: %b%s%b\n' "${LIGHT_MAGENTA}" "${NAMESPACE:-설정값 없음}" "${NC}"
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
                sleep 1
                printf '\033[1A\033[2K\033[1A\033[2K'
                ;;
        esac
    done

    sleep 2
}

# IMAGE_REPO 호스트 정규화: 스킴·끝 슬래시 제거 (IMAGE_A 는 "<호스트>/library/..." 형식)
_vl_image_repo_host() {
    local v="${1:-}"
    v="${v#http://}"
    v="${v#https://}"
    printf '%s' "${v%/}"
}

# IMAGE_REPO(IMAGE_A) 저장 ($2=호스트)
_vl_env_save_image_repo() {
    local sdir="$1" host
    host="$(_vl_image_repo_host "$2")"
    local processed_image_name
    processed_image_name="$(_vl_env_with_suffix "$host" "/library/nginx-golden:v1.2")"
    _vl_env_set "$sdir" "IMAGE_A" "$processed_image_name"
    echo -e "\n✅ IMAGE_REPO 변경 완료"
    _print_env_saved_message
    log_execution "IMAGE_REPO 변경" "IMAGE_REPO를 $host(으)로 변경"
    source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
}

# IMAGE_REPO 직접 입력
_change_image_repo_manual() {
    local sdir="$1" new_image_name
    read -r -p "   ✏️ 새로운 IMAGE_REPO 입력(ex: bqa.harbor.okestro.cloud) > " new_image_name
    _step_input_handle "$new_image_name" || return $?
    if [[ -n "$new_image_name" ]]; then
        _vl_env_save_image_repo "$sdir" "$new_image_name"
    else
        _print_keep_message "IMAGE_REPO를"
    fi
    return 0
}

# IMAGE_REPO 목록 선택 (4.x). 반환: 0=완료/유지, 2=이전, 3=취소, 9=직접 입력으로 전환
_change_image_repo_select_from_list() {
    local sdir="$1"
    _vl_env_ensure_http "$sdir" || return 9

    echo -e "   ${CYAN}⏳ 이미지 저장소 목록 조회 중...${NC}\n"
    local resp http_code body ok
    resp=$(api_get_image_registries_with_status "이미지 저장소 목록 조회 (환경 설정)") || true
    parse_api_response "$resp"
    http_code="${API_PARSE_HTTP_CODE:-}"
    body="${API_PARSE_RESPONSE_BODY:-}"
    ok=$(printf '%s' "$body" | tr -d '\r' | jq -r '.success // empty' 2>/dev/null)
    if [[ ! "$http_code" =~ ^(200|201|202)$ || "$ok" != "true" ]]; then
        echo -e "   ${YELLOW}⚠️ 이미지 저장소 목록 조회 실패 (HTTP ${http_code:-?}) — 직접 입력으로 진행합니다.${NC}"
        printf '%s\n' "$body" | head -c 300
        echo ""
        return 9
    fi

    local -a reg_names=() reg_hosts=() reg_types=() reg_projects=()
    local rec rname rhost rtype rproj
    while IFS= read -r rec; do
        [[ -z "$rec" ]] && continue
        IFS=$'\x1f' read -r rname rhost rtype rproj <<< "$rec"
        [[ -z "$rhost" || "$rhost" == "null" ]] && continue
        reg_names+=("$rname")
        reg_hosts+=("$rhost")
        reg_types+=("$rtype")
        reg_projects+=("$rproj")
    done < <(printf '%s' "$body" | tr -d '\r' | jq -r '
        (if (.data | type) == "array" then .data
         elif (.data.list | type) == "array" then .data.list
         elif (.data.items | type) == "array" then .data.items
         else [] end)
        | .[]
        | [
            (.imageRegistryName // "-" | tostring),
            (.imageRegistryHost // "" | tostring),
            (.imageRegistryType // "-" | tostring),
            (.imageRegistryProjectCount // "-" | tostring)
          ]
        | join("\u001f")
    ' 2>/dev/null)

    local count=${#reg_hosts[@]}
    if [[ "$count" -eq 0 ]]; then
        echo -e "   ${YELLOW}⚠️ 조회된 이미지 저장소가 없습니다 — 직접 입력으로 진행합니다.${NC}\n"
        return 9
    fi

    local manual_no=$((count + 1))
    echo -e "   📊 총 ${count}개 이미지 저장소\n"
    printf "      %-4s  %-28s  %-36s  %-8s  %s\n" "#" "NAME" "HOST" "TYPE" "PROJECTS"
    printf "      %-4s  %-28s  %-36s  %-8s  %s\n" "----" "----------------------------" "------------------------------------" "--------" "--------"
    local i
    for i in "${!reg_hosts[@]}"; do
        printf "      %-4s  %-28s  %-36s  %-8s  %s\n" "$((i + 1))" "${reg_names[$i]}" "${reg_hosts[$i]}" "${reg_types[$i]}" "${reg_projects[$i]}"
    done
    printf "      %-4s  %s\n" "$manual_no" "(직접 입력)"
    echo ""
    echo -e "   💡 ${CYAN}[Enter]${NC}: 현재값 유지  ·  ${CYAN}[번호]${NC}: 이미지 저장소 선택  ·  ${CYAN}[b]${NC}: 이전  ·  ${CYAN}[q]${NC}: 취소"
    echo ""

    local sel
    while true; do
        read -r -p "   ✏️ 이미지 저장소 번호 선택 > " sel
        _step_input_handle "$sel" || return $?
        if [[ -z "$sel" ]]; then
            _print_keep_message "IMAGE_REPO를"
            return 0
        fi
        if ! [[ "$sel" =~ ^[0-9]+$ ]] || ((sel < 1 || sel > manual_no)); then
            echo -e "   ${RED}❌ 1~${manual_no} 번호를 입력하세요.${NC}"
            sleep 1
            printf '\033[1A\033[2K\033[1A\033[2K'
            continue
        fi
        if ((sel == manual_no)); then
            echo ""
            return 9
        fi
        i=$((sel - 1))
        echo ""
        echo "✅ 이미지 저장소 선택 완료"
        printf '      %-20s: %s\n' "NAME" "${reg_names[$i]}"
        printf '      %-20s: %s\n' "HOST" "${reg_hosts[$i]}"
        _vl_env_save_image_repo "$sdir" "${reg_hosts[$i]}"
        return 0
    done
}

# IMAGE_REPO(IMAGE_A) 변경 — 4.x: 목록 선택 + 직접 입력 / 3.x: 직접 입력
change_image_repo() {
    local sdir="$1" rc=0
    printf '현재 IMAGE_REPO: %b%s%b\n' "${LIGHT_MAGENTA}" "${IMAGE_A:-설정값 없음}" "${NC}"
    echo ""

    _vl_env_ensure_http "$sdir" >/dev/null 2>&1 || true
    if declare -f viola_is_v4_solution >/dev/null 2>&1 && viola_is_v4_solution \
        && [[ -n "${X_PROVIDER_ID:-}" ]]; then
        _change_image_repo_select_from_list "$sdir" || rc=$?
        if [[ "$rc" -eq 9 ]]; then
            rc=0
            _change_image_repo_manual "$sdir" || rc=$?
        fi
    else
        _change_image_repo_manual "$sdir" || rc=$?
    fi
    [[ "$rc" -ne 0 ]] && return "$rc"
    sleep 3
}

