#!/bin/bash
# Viola Auth/Bearer 선택·준비 흐름 (lib/ui.sh · token.sh)
# main.sh 가 source 한다 (순서: flow → ui → store → steps → wizard). 직접 실행하지 않는다.

_DEPS_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# 이 파일은 products/viola/scripts/common/env/ 에 있으므로 viola 루트는 세 단계 위
_DEPS_PROJECT_ROOT="$(cd "${_DEPS_SCRIPT_DIR}/../../.." && pwd)"
PROJECT_ROOT="${PROJECT_ROOT:-$_DEPS_PROJECT_ROOT}"

# --- 공통 ---

# ENVIRONMENT → 화면 표시명 (Cookie/Token)
vl_auth_kind_label() {
	case "${1:-${ENVIRONMENT:-}}" in
		Auth) printf '%s' "Cookie" ;;
		Bearer) printf '%s' "Token" ;;
		*) printf '%s' "?" ;;
	esac
}

# 구 TOKEN → AUTH_COOKIE 승격
vl_normalize_portal_auth_env() {
	if [[ -z "${AUTH_COOKIE:-}" && -n "${TOKEN:-}" ]]; then
		export AUTH_COOKIE="$TOKEN"
	fi
}

# print_header 출력
_vl_flow_print_header() {
	declare -f print_header &>/dev/null 2>&1 && print_header
}

# DOMAIN을 DOMAIN_AUTH와 동기화
_vl_flow_sync_domain() {
	if [[ "$DOMAIN" == "$DOMAIN_AUTH" || -z "$DOMAIN" ]]; then
		export DOMAIN="$DOMAIN_AUTH"
	else
		echo "   - 사용자 설정 DOMAIN 유지: ${DOMAIN%%/v1/viola*}"
	fi
}

# 메뉴 입력 정규화 (전각 0·1·2 포함)
_vl_flow_normalize_choice() {
	local c="${1//[[:space:]]/}"
	[[ "$c" == "０" ]] && c="0"
	[[ "$c" == "１" ]] && c="1"
	[[ "$c" == "２" ]] && c="2"
	printf '%s' "$c"
}

# env.sh 경로
_vl_flow_env_file() {
	printf '%s' "${TOKEN_ENV_FILE:-${VL_CONFIG_DIR:-${PROJECT_ROOT:-$_DEPS_PROJECT_ROOT}/config}/env.sh}"
}

# env.sh export 갱신·추가 (셸 export 포함)
_vl_flow_upsert_env_var() {
	local key="$1" value="$2"
	local f
	f="$(_vl_flow_env_file)"
	export "${key}=${value}"
	[[ -f "$f" ]] || return 1
	if declare -f update_env_var_impl >/dev/null 2>&1 && grep -qE "^[[:space:]]*export[[:space:]]+${key}=" "$f"; then
		update_env_var_impl "$key" "$value" "$f"
	elif grep -qE "^[[:space:]]*export[[:space:]]+${key}=" "$f"; then
		if sed --version >/dev/null 2>&1; then
			sed -i "s|^export ${key}=.*|export ${key}=\"${value}\"|" "$f"
		else
			sed -i '' "s|^export ${key}=.*|export ${key}=\"${value}\"|" "$f"
		fi
	else
		echo "export ${key}=\"${value}\"" >>"$f"
	fi
}

# env.sh에 저장된 마지막 인증 방식 (Auth|Bearer)
_vl_flow_persisted_auth_mode() {
	local f line val
	f="$(_vl_flow_env_file)"
	[[ -f "$f" ]] || return 1
	line=$(grep -E '^[[:space:]]*export[[:space:]]+ENVIRONMENT=' "$f" 2>/dev/null | tail -1) || true
	[[ -n "$line" ]] || return 1
	val="${line#*=}"
	val="${val#\"}"
	val="${val%\"}"
	val="${val#\'}"
	val="${val%\'}"
	case "$val" in
		Auth|Bearer) printf '%s' "$val"; return 0 ;;
	esac
	return 1
}

# 인증 방식 변경·반대편 자격 증명이 남아 있으면 클러스터 값 재설정 필요
_vl_flow_should_invalidate_cluster_env() {
	local mode="$1" prev_mode="$2" prev_access="$3" prev_cookie="$4"
	[[ -n "$prev_mode" && "$prev_mode" != "$mode" ]] && return 0
	[[ "$mode" == "Auth" && -n "$prev_access" ]] && return 0
	[[ "$mode" == "Bearer" && -n "$prev_cookie" ]] && return 0
	return 1
}

# BEARER_MODE_ENABLED env·파일 반영
_vl_flow_set_bearer_mode() {
	_vl_flow_upsert_env_var "BEARER_MODE_ENABLED" "$1" || return 0
}

# 셸에서 비우고, env.sh에 있는 키만 파일에도 반영
_vl_flow_clear_env_keys() {
	local f k
	f="$(_vl_flow_env_file)"
	for k in "$@"; do
		unset "$k" 2>/dev/null || true
		export "${k}="
		[[ -f "$f" ]] || continue
		if grep -qE "^[[:space:]]*export[[:space:]]+${k}=" "$f"; then
			_vl_flow_upsert_env_var "$k" "" || return 1
		fi
	done
	return 0
}

# Contrabass와 동일: 선택한 인증 방식만 남기고 반대편 자격·클러스터 값을 비움
_vl_flow_apply_auth_mode_to_env() {
	local mode="$1"
	local prev_mode="${2:-}"
	local prev_access="${3:-}"
	local prev_cookie="${4:-}"
	local f
	f="$(_vl_flow_env_file)"
	[[ -f "$f" ]] || return 1

	_vl_flow_upsert_env_var "ENVIRONMENT" "$mode" || return 1
	if [[ "$mode" == "Auth" ]]; then
		_vl_flow_set_bearer_mode "false"
		_vl_flow_clear_env_keys ACCESS_TOKEN REFRESH_TOKEN BEARER_TOKEN \
			BEARER_TOKEN_VIOLA BEARER_REFRESH_TOKEN || return 1
	else
		_vl_flow_set_bearer_mode "true"
		_vl_flow_clear_env_keys AUTH_COOKIE TOKEN || return 1
	fi

	if _vl_flow_should_invalidate_cluster_env "$mode" "$prev_mode" "$prev_access" "$prev_cookie"; then
		_vl_flow_clear_env_keys X_PROVIDER_ID X_PROVIDER_NAME USER_PROVIDER_ID \
			NAMESPACE IMAGE_A WorkerNodeName || return 1
	fi
	return 0
}

# 마법사 후 env.sh 재로드 ($1=Auth|Bearer)
_vl_flow_reload_env_after_wizard() {
	local mode="$1"
	[[ -n "${VL_CONFIG_DIR:-}" && -f "${VL_CONFIG_DIR}/env.sh" ]] || [[ -n "${SCRIPT_DIR:-}" && -f "${SCRIPT_DIR}/config/env.sh" ]] || return 0
	# shellcheck source=/dev/null
	source "${VL_CONFIG_DIR:-${SCRIPT_DIR}/config}/env.sh"
	if [[ "$mode" == "Auth" ]]; then
		vl_normalize_portal_auth_env
	else
		export AUTH_COOKIE="" TOKEN=""
	fi
}

# env_settings_menu 실행 후 env 재로드
_vl_flow_run_env_wizard() {
	local mode="$1" rc=0
	if declare -f env_settings_menu >/dev/null 2>&1; then
		env_settings_menu || rc=$?
		_vl_flow_reload_env_after_wizard "$mode"
		return "$rc"
	fi
	echo -e "${YELLOW}메뉴에서 102번을 선택해 환경 설정을 진행해주세요.${NC}"
	return 0
}

# 필수 env 누락이면 0
_vl_flow_env_incomplete() {
	local mode="$1"
	[[ -z "${DOMAIN:-}" || -z "${USER_ID:-}" || -z "${USER_EMAIL:-}" || -z "${X_PROVIDER_ID:-}" || -z "${NAMESPACE:-}" || -z "${IMAGE_A:-}" ]] && return 0
	if [[ "$mode" == "Auth" ]]; then
		[[ -z "${AUTH_COOKIE:-}" ]] && return 0
	else
		[[ -z "${ACCESS_TOKEN:-$BEARER_TOKEN}" ]] && return 0
	fi
	return 1
}

# 마법사 실행. [q]/첫 단계 [b]면 인증 선택으로 (0=완료, 2=복귀)
_vl_flow_require_env_wizard() {
	local mode="$1" rc=0
	_vl_flow_run_env_wizard "$mode" || rc=$?
	if [[ "$rc" -eq 2 ]]; then
		unset ENVIRONMENT
		return 2
	fi
}

# 기존 설정 유지/변경 메뉴 ($1=Auth|Bearer, $2=비밀 라벨 — 호환용, 요약은 _print_current_env_block 사용)
# 반환: 0=완료, 2=인증 선택으로 복귀(ENVIRONMENT unset)
_vl_flow_keep_settings_menu() {
	local mode="$1"
	local choice esm_ret

	while true; do
		clear
		_vl_flow_print_header
		if declare -f _print_current_env_block >/dev/null 2>&1; then
			_print_current_env_block
		else
			echo "📍 제품: VIOLA ｜ 인증 방식: $(vl_auth_kind_label "${ENVIRONMENT:-$mode}") ｜ 환경 설정"
			echo ""
		fi
		echo -e "  ${CYAN}[1]${NC} 새로운 설정 적용"
		echo -e "  ${CYAN}[2]${NC} 기존 설정 유지"
		echo ""
		echo -e "  ${CYAN}[0]${NC} 이전 메뉴로 돌아가기"
		echo ""
		while true; do
			read -rp "Select> " choice
			choice="$(_vl_flow_normalize_choice "$choice")"
			[[ "$choice" =~ ^[012]$ ]] && break
			echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
			sleep 1
			printf '\033[1A\033[2K\033[1A\033[2K'
		done
		case "$choice" in
			1)
				echo -e "\n>> ${LIGHT_CYAN}환경설정으로 이동합니다...${NC}"
				sleep 2
				esm_ret=0
				_vl_flow_run_env_wizard "$mode" || esm_ret=$?
				[[ "$esm_ret" -eq 2 ]] && continue
				return 0
				;;
			2) return 0 ;;
			0)
				unset ENVIRONMENT
				echo -e "\n${LIGHT_CYAN}🔙 인증 환경 선택으로 돌아갑니다.${NC}"
				sleep 2
				return 2
				;;
		esac
	done
}

# --- Auth / Bearer 준비 ---

# Auth 환경 준비
setup_auth_environment() {
	_vl_flow_sync_domain
	vl_normalize_portal_auth_env

	if _vl_flow_env_incomplete "Auth"; then
		_vl_flow_require_env_wizard "Auth" || return 0
	else
		_vl_flow_keep_settings_menu "Auth" "AUTH_COOKIE" || return 0
	fi

	if [[ -z "${SOLUTION_VERSION_VIOLA:-${SOLUTION_VERSION:-}}" ]] \
		&& declare -f _vl_capture_solution_version >/dev/null 2>&1; then
		_vl_capture_solution_version || true
	fi

	declare -f _vl_apply_domain_for_version >/dev/null 2>&1 && _vl_apply_domain_for_version

	echo -e "\n${GREEN}✅ Auth 환경 준비 완료${NC}"
	sleep 3
}

# Bearer 환경 준비
setup_bearer_environment() {
	_vl_flow_sync_domain
	export AUTH_COOKIE="" TOKEN=""

	if _vl_flow_env_incomplete "Bearer"; then
		_vl_flow_require_env_wizard "Bearer" || return 0
	else
		_vl_flow_keep_settings_menu "Bearer" "ACCESS_TOKEN" || return 0
	fi

	if [[ -z "${SOLUTION_VERSION_VIOLA:-${SOLUTION_VERSION:-}}" ]] \
		&& declare -f _vl_capture_solution_version >/dev/null 2>&1; then
		_vl_capture_solution_version || true
	fi

	declare -f _vl_apply_domain_for_version >/dev/null 2>&1 && _vl_apply_domain_for_version

	echo -e "\n${GREEN}✅ Bearer 환경 준비 완료${NC}"
	sleep 3
}

# --- 인증 방식 선택 ---

# Auth/Bearer 확정 (0=제품 선택으로 exit)
select_environment() {
	local env_choice prev_mode prev_access prev_cookie

	while [[ -z "$ENVIRONMENT" ]]; do
		prev_mode="$(_vl_flow_persisted_auth_mode 2>/dev/null || true)"
		prev_access="${ACCESS_TOKEN:-${BEARER_TOKEN:-}}"
		prev_cookie="${AUTH_COOKIE:-${TOKEN:-}}"

		clear
		_vl_flow_print_header
		echo "📍 제품: VIOLA ｜ 인증 방식 선택"
		echo ""
		echo -e "  ${CYAN}[1]${NC} Cookie 기반 인증 (CMP)"
		echo -e "  ${CYAN}[2]${NC} Bearer Token 인증 (Bootfactory)"
		echo ""
		echo -e "  ${CYAN}[0]${NC} 🔙 제품 선택으로 돌아가기"
		echo ""
		while true; do
			read -rp "Select> " env_choice
			env_choice="$(_vl_flow_normalize_choice "$env_choice")"
			[[ "$env_choice" =~ ^[012]$ ]] && break
			echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
			sleep 1
			printf '\033[1A\033[2K\033[1A\033[2K'
		done
		echo ""

		case "$env_choice" in
			1)
				ENVIRONMENT="Auth"
				if [[ "${BEARER_MODE_ENABLED:-}" == "true" ]] && declare -f stop_token_refresh_daemon >/dev/null 2>&1; then
					stop_token_refresh_daemon
				fi
				_vl_flow_apply_auth_mode_to_env "Auth" "$prev_mode" "$prev_access" "$prev_cookie"
				;;
			2)
				ENVIRONMENT="Bearer"
				_vl_flow_apply_auth_mode_to_env "Bearer" "$prev_mode" "$prev_access" "$prev_cookie"
				;;
			0)
				echo -e "${GREEN}🔙 제품 선택 메뉴로 돌아갑니다.${NC}"
				export SUPPRESS_CLEANUP_MESSAGE=1
				if [[ "${BEARER_MODE_ENABLED:-}" == "true" ]]; then
					stop_token_refresh_daemon
				fi
				exit 0
				;;
		esac
	done

	export ENVIRONMENT
	log_execution "환경 선택" "$ENVIRONMENT 환경 선택 완료"
	clear
	_vl_flow_print_header
	return 0
}

# --- 종료 ---

# Bearer 토큰 데몬 정리 후 종료
cleanup_on_exit() {
	if [[ "${BEARER_MODE_ENABLED:-}" == "true" ]] \
		&& ! { declare -f portal_cookie_auth_active &>/dev/null && portal_cookie_auth_active; }; then
		stop_token_refresh_daemon
	fi
	if [[ "${SUPPRESS_CLEANUP_MESSAGE:-}" != "1" ]]; then
		echo ""
		echo -e "${YELLOW}📋 프로그램 종료 중...${NC}"
		echo -e "${GREEN}✅ 정리 완료${NC}"
	fi
	exit 0
}
