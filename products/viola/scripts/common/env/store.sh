#!/bin/bash
# Viola 환경 설정 마법사 — env.sh 저장·솔루션 버전·API 도메인·HTTP 준비
# main.sh 가 source 한다 (순서: ui → store → steps → wizard). 직접 실행하지 않는다.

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

# 도메인·토큰 준비 후 VIOLA 솔루션 버전을 env.sh에 보관
_vl_capture_solution_version() {
    local env_file="${VL_CONFIG_DIR:-${PROJECT_ROOT:-$SCRIPT_DIR}/config}/env.sh"
    local ver=""
    if ! declare -f sv_capture_installed_version >/dev/null 2>&1; then
        local _lib="${LIB_ROOT:-$(cd "${PROJECT_ROOT:-$SCRIPT_DIR}/../../lib" 2>/dev/null && pwd)}"
        [[ -n "$_lib" && -f "${_lib}/solution_version.sh" ]] && source "${_lib}/solution_version.sh"
    fi
    declare -f sv_capture_installed_version >/dev/null 2>&1 || return 1
    [[ -f "$env_file" ]] && source "$env_file" 2>/dev/null || true
    declare -f vl_normalize_portal_auth_env >/dev/null 2>&1 && vl_normalize_portal_auth_env
    [[ -z "${ACCESS_TOKEN:-}" && -n "${BEARER_TOKEN:-}" ]] && export ACCESS_TOKEN="$BEARER_TOKEN"
    if [[ -z "${ACCESS_TOKEN:-}" && -z "${AUTH_COOKIE:-}" ]]; then
        return 1
    fi
    echo ""
    echo "🔍 솔루션 버전을 확인합니다..."
    ver="$(TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-$env_file}" \
        sv_capture_installed_version VIOLA "$env_file" 2>/dev/null || true)"
    if [[ -n "$ver" ]]; then
        echo "✅ 솔루션 버전: v${ver#[vV]}"
        # 버전에 맞는 API base 경로 적용 (3.x → admin, 4.x → kubernetes/api)
        _vl_apply_domain_for_version "$ver"
    else
        echo "⚠️ 솔루션 버전 조회에 실패했습니다."
    fi
    echo ""
    sleep 2
}

# export 후 env.sh 반영
_vl_env_set() {
    local sdir="$1" key="$2" value="$3"
    export "${key}=${value}"
    _vl_env_upsert "$key" "$value" "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
}

# DOMAIN에서 호스트만 추출 (화면 표시용): /v1/viola... 경로 제거
_vl_domain_host() {
    local d="${1:-${DOMAIN:-}}"
    printf '%s' "${d%%/v1/viola*}"
}

# 호스트 + 솔루션 버전 → API base ($1=호스트, $2=솔루션 버전)
#   4.x.x : vl_api_v4.sh 의 api_v4_domain_base
#   그 외  : <host>/v1/viola/admin/v1/k8s  (3.x.x 및 버전 미확인 시 기본값)
_vl_domain_with_version() {
    local host="${1%/}" v="${2#[vV]}"
    case "$v" in
        4.*)
            # 4.x 정의 로드 (이미 로드됐으면 다시 읽지 않음)
            if ! declare -f api_v4_domain_base >/dev/null 2>&1; then
                # shellcheck source=/dev/null
                source "${PROJECT_ROOT:-$SCRIPT_DIR}/scripts/common/viola-http/version4/vl_api_v4.sh" || return 1
            fi
            declare -f api_v4_domain_base >/dev/null 2>&1 || return 1
            api_v4_domain_base "$host"
            ;;
        *) printf '%s%s' "$host" "/v1/viola/admin/v1/k8s" ;;
    esac
}

# 버전 확인 후 DOMAIN·DOMAIN_AUTH를 버전에 맞는 API base로 설정 ($1=솔루션 버전, 생략 시 env 값)
# 3.x.x / 4.x.x 가 아니면(조회 실패 등) 현재 값을 유지한다.
_vl_apply_domain_for_version() {
    local v="${1:-${SOLUTION_VERSION_VIOLA:-${SOLUTION_VERSION:-}}}"
    v="${v#[vV]}"
    case "$v" in
        3.*|4.*) ;;
        *) return 0 ;;
    esac
    local host new_domain sdir="${PROJECT_ROOT:-$SCRIPT_DIR}"
    host="$(_vl_domain_host)"
    [[ -z "$host" ]] && return 0
    new_domain="$(_vl_domain_with_version "$host" "$v")" || return 1
    [[ -z "$new_domain" ]] && return 1
    if [[ "$new_domain" != "${DOMAIN:-}" || "$new_domain" != "${DOMAIN_AUTH:-}" ]]; then
        _vl_env_set "$sdir" "DOMAIN_AUTH" "$new_domain"
        _vl_env_set "$sdir" "DOMAIN" "$new_domain"
        log_execution "DOMAIN 설정(버전 ${v})" "DOMAIN=${new_domain}" 2>/dev/null || true
    fi
}

# 접미사 없으면 붙임 (끝 슬래시 제거)
_vl_env_with_suffix() {
    local value="${1%/}" suffix="$2"
    [[ "$value" == *"$suffix"* ]] || value="${value}${suffix}"
    printf '%s' "$value"
}

# vl_http.sh 로드
_vl_env_ensure_http() {
    local sdir="$1"
    if [[ ! -f "$sdir/scripts/common/viola-http/vl_http.sh" ]]; then
        echo -e "   ${RED}❌ vl_http.sh 파일을 찾을 수 없습니다.${NC}"
        return 1
    fi
    if ! command -v jq >/dev/null 2>&1; then
        echo -e "   ${RED}❌ jq 명령어를 찾을 수 없습니다.${NC}"
        return 1
    fi
    local __pr_mark="${PROJECT_ROOT+x}"
    local __saved_PROJECT_ROOT="${PROJECT_ROOT:-}"
    export PROJECT_ROOT="$sdir"
    # shellcheck source=/dev/null
    source "$sdir/scripts/common/viola-http/vl_http.sh"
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
    _vl_env_set "$sdir" "NAMESPACE" "$ns"
    log_execution "NAMESPACE 설정" "NAMESPACE=$ns"
    source "${VL_CONFIG_DIR:-$sdir/config}/env.sh"
}

# X_PROVIDER_* env.sh 저장
_vl_env_save_provider() {
    local sdir="$1"
    local pid="$2"
    local pname="$3"
    _vl_env_set "$sdir" "X_PROVIDER_ID" "$pid"
    _vl_env_set "$sdir" "X_PROVIDER_NAME" "$pname"
}

