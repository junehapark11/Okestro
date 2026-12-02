#!/usr/bin/env bash
# Contrabass/CEPH 환경 설정 — main.sh에서 source하여 env.sh 입력·확인·검증 처리

ENV_SETUP_SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
  ENV_SETUP_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
fi
[[ -z "$ENV_SETUP_SCRIPT_DIR" ]] && ENV_SETUP_SCRIPT_DIR="$(pwd)"

# shellcheck source=env_setup_guides.sh disable=SC1091
source "${ENV_SETUP_SCRIPT_DIR}/env_setup_guides.sh"

# Bash 3.x에서 연관 배열·mapfile 사용 가능 여부 판별
if declare -A _test_assoc 2>/dev/null; then
  HAS_ASSOC_ARRAY=true
  unset _test_assoc
else
  HAS_ASSOC_ARRAY=false
fi
if mapfile -t _test_map < <(echo "test") 2>/dev/null; then
  HAS_MAPFILE=true
  unset _test_map
else
  HAS_MAPFILE=false
fi

# 위저드 입력 세션용 ENV_VARS 메모리 초기화
init_env_vars() {
  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    declare -gA ENV_VARS
    _ENV_VARS_INITIALIZED=1
  else
    ENV_VAR_NAMES=()
    ENV_VAR_VALUES=()
    _ENV_VARS_INITIALIZED=1
  fi
}

# ENV_VARS 미초기화 시 init_env_vars 호출
_ensure_env_vars_initialized() {
  [[ "${_ENV_VARS_INITIALIZED:-}" == "1" ]] && return 0
  init_env_vars
}

# ENV_VARS 메모리에 키·값 저장
set_env_var() {
  local key="$1"
  local value="$2"

  [[ -n "$key" && "$key" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || return 1
  _ensure_env_vars_initialized

  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    ENV_VARS["$key"]="$value"
  else
    local found=false
    local i=0
    for name in "${ENV_VAR_NAMES[@]}"; do
      if [[ "$name" == "$key" ]]; then
        ENV_VAR_VALUES[$i]="$value"
        found=true
        break
      fi
      ((i++))
    done
    if [[ "$found" == "false" ]]; then
      ENV_VAR_NAMES+=("$key")
      ENV_VAR_VALUES+=("$value")
    fi
  fi
}

# ENV_VARS에서 변수 값 조회
get_env_var() {
  local key="$1"

  _ensure_env_vars_initialized

  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    echo "${ENV_VARS["$key"]:-}"
  else
    local i=0
    for name in "${ENV_VAR_NAMES[@]}"; do
      if [[ "$name" == "$key" ]]; then
        echo "${ENV_VAR_VALUES[$i]}"
        return 0
      fi
      ((i++))
    done
    echo ""
  fi
}

# ENV_VARS에 변수 키 존재 여부 확인
has_env_var() {
  local key="$1"

  _ensure_env_vars_initialized

  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    [[ -n "${ENV_VARS["$key"]+x}" ]]
    return $?
  else
    for name in "${ENV_VAR_NAMES[@]}"; do
      if [[ "$name" == "$key" ]]; then
        return 0
      fi
    done
    return 1
  fi
}

# ENV_VARS에 저장된 변수명 목록 반환
get_all_env_var_keys() {
  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    echo "${!ENV_VARS[@]}"
  else
    echo "${ENV_VAR_NAMES[@]}"
  fi
}

# config/env.sh 절대 경로 반환
get_env_file_path() {
  if [[ -n "${ENV_FILE:-}" ]]; then
    echo "$ENV_FILE"
    return
  fi
  if [[ -n "${CB_CONFIG_DIR:-}" ]]; then
    echo "$CB_CONFIG_DIR/env.sh"
    return
  fi
  if [[ -n "${PROJECT_ROOT:-}" ]]; then
    echo "$PROJECT_ROOT/config/env.sh"
    return
  fi
  if [[ -n "${ENV_SETUP_SCRIPT_DIR:-}" ]]; then
    local project_root
    project_root="$(dirname "$ENV_SETUP_SCRIPT_DIR")"
    if [[ -n "$project_root" ]]; then
      echo "$project_root/config/env.sh"
      return
    fi
  fi
  if [[ -n "${SCRIPT_DIR:-}" ]]; then
    echo "$SCRIPT_DIR/config/env.sh"
  else
    echo "./config/env.sh"
  fi
}

# DOMAIN URL에서 API 베이스(/v1) 주소 추출
get_domain_base() {
  local domain="$1"
  [[ -z "$domain" ]] && { echo ""; return; }
  [[ "$domain" == *[[:space:]]* ]] && { echo ""; return; }
  [[ "$domain" != http://* && "$domain" != https://* ]] && { echo ""; return; }
  if [[ "$domain" == *"/v1/"* ]]; then
    echo "${domain%%/v1/*}/v1"
  elif [[ "$domain" == */v1 ]]; then
    echo "${domain%/v1}/v1"
  else
    echo "${domain%/}/v1"
  fi
}

# 포털 URL을 Contrabass DOMAIN 형식으로 보정
normalize_contrabass_domain_input() {
  local d="$1"
  [[ -z "$d" ]] && { echo ""; return; }
  [[ "$d" == *[[:space:]]* ]] && { echo ""; return; }
  [[ "$d" != http://* && "$d" != https://* ]] && { echo ""; return; }
  if [[ "$d" == *"/v1/"* ]]; then
    echo "$d"
  elif [[ "$d" == */v1 ]]; then
    echo "${d}/contrabass/admin"
  else
    echo "${d%/}/v1/contrabass/admin"
  fi
}

# DOMAIN이 유효한 http(s) URL인지 검사
is_valid_contrabass_domain() {
  local d="$1"
  [[ -n "$(get_domain_base "$d")" ]]
}

# AUTH_COOKIE가 _oauth2_proxy= 형식인지 검사
is_valid_contrabass_auth_cookie() {
  local c="$1"
  [[ -z "$c" ]] && return 1
  [[ "$c" == _oauth2_proxy=* ]] && return 0
  return 1
}

# 리소스 ID가 UUID 형식인지 검사
is_valid_contrabass_resource_id() {
  local id="$1"
  [[ -n "$id" ]] && [[ "$id" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]
}

# lib/token_cli.sh 실행 파일 경로 탐색
_cb_contrabass_get_token_cli_path() {
  if [[ -n "${TOKEN_CLI:-}" && -f "${TOKEN_CLI}" ]]; then
    echo "$TOKEN_CLI"
    return 0
  fi
  if [[ -n "${LIB_ROOT:-}" && -f "${LIB_ROOT}/token_cli.sh" ]]; then
    echo "${LIB_ROOT}/token_cli.sh"
    return 0
  fi
  if [[ -n "${PROJECT_ROOT:-}" ]]; then
    local p
    p="$(cd "$PROJECT_ROOT/../../lib" 2>/dev/null && pwd)/token_cli.sh"
    [[ -f "$p" ]] && { echo "$p"; return 0; }
  fi
  local fallback
  fallback="$(cd "$ENV_SETUP_SCRIPT_DIR/../../.." 2>/dev/null && pwd)/lib/token_cli.sh"
  [[ -f "$fallback" ]] && { echo "$fallback"; return 0; }
  return 1
}

# 메뉴 오입력 안내 후 1초 대기
_env_setup_menu_invalid() {
  echo "⚠️ $1 중에서 선택하세요."
  sleep 1
}

# Token 모드에서 PASSWORD_BASE64로 ACCESS/REFRESH 토큰 발급
_cb_contrabass_issue_tokens_after_password() {
  local domain user pass env_file token_cli
  : "${YELLOW:=}" "${GREEN:=}" "${NC:=}"
  env_file=$(get_env_file_path)
  domain=$(get_env_var "DOMAIN")
  user=$(get_env_var "USER_ID")
  pass=$(get_env_var "PASSWORD_BASE64")
  if [[ -z "$domain" || -z "$user" || -z "$pass" ]]; then
    :
  elif [[ -z "$(get_domain_base "$domain")" ]]; then
    :
  else
    token_cli=$(_cb_contrabass_get_token_cli_path)
    if [[ -n "$token_cli" && -f "$token_cli" ]]; then
      # 실패 원인 진단(token_diag_report)에 쓰도록 토큰 로그를 남김
      local token_log="${TOKEN_LOG_FILE:-${LOG_ROOT:+$LOG_ROOT/token_contrabass.log}}"
      token_log="${token_log:-/dev/null}"
      echo ""
      echo "🔑 Bootfactory 토큰 발급 중..."
      declare -f _token_clear_last_error >/dev/null 2>&1 && TOKEN_LOG_FILE="$token_log" _token_clear_last_error
      if TOKEN_ENV_FILE="$env_file" TOKEN_LOG_FILE="$token_log" bash "$token_cli" issue >/dev/null 2>&1; then
        # shellcheck source=/dev/null
        source "$env_file" 2>/dev/null || true
        set_env_var "ACCESS_TOKEN" "${ACCESS_TOKEN:-}"
        set_env_var "REFRESH_TOKEN" "${REFRESH_TOKEN:-}"
        echo -e "${GREEN}✅ ACCESS_TOKEN · REFRESH_TOKEN이 config에 저장되었습니다.${NC}"
        echo ""
        sleep 1
        return 0
      fi
      # 입력 화면이 다시 그려지며 지워지므로 Enter 대기
      if declare -f token_diag_report >/dev/null 2>&1; then
        TOKEN_LOG_FILE="$token_log" token_diag_report
        echo ""
        read -rp "Enter를 누르면 입력 화면으로 돌아갑니다..." _
        return 1
      fi
    fi
  fi
  echo ""
  echo -e "${YELLOW}⚠️ 토큰 발급에 실패했습니다. DOMAIN·USER_ID·PASSWORD_BASE64를 확인하세요.${NC}"
  echo ""
  sleep 2
  return 1
}

# env.sh에 export 한 줄 추가 또는 기존 값 갱신
_upsert_env_var_in_file() {
  local env_file="$1"
  local var_name="$2"
  local var_value="$3"
  local first_only="${4:-false}"
  [[ ! -f "$env_file" ]] && return 1

  local tmpf
  tmpf=$(mktemp)
  local replaced=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^export[[:space:]]*${var_name}[[:space:]]*= ]]; then
      if [[ "$first_only" == "true" && $replaced -gt 0 ]]; then
        echo "$line"
      else
        printf 'export %s="%s"\n' "$var_name" "$var_value"
        replaced=1
      fi
    else
      echo "$line"
    fi
  done < "$env_file" > "$tmpf"

  if [[ $replaced -eq 0 ]]; then
    printf 'export %s="%s"\n' "$var_name" "$var_value" >> "$tmpf"
  fi
  if ! mv "$tmpf" "$env_file" 2>/dev/null; then
    rm -f "$tmpf"
    return 1
  fi
  return 0
}

# ENV_VARS 값을 env.sh 해당 변수 한 줄에 반영
write_single_var_to_env_file() {
  local var_name="$1"
  local env_file
  env_file=$(get_env_file_path)
  [[ ! -f "$env_file" ]] && return 1
  local var_value
  var_value=$(get_env_var "$var_name")
  local first_only="false"
  if [[ "$var_name" == "USER_ID" || "$var_name" == "PASSWORD_BASE64" ]]; then
    first_only="true"
  fi
  _upsert_env_var_in_file "$env_file" "$var_name" "$var_value" "$first_only"
}

# DOMAIN으로 BF_DOMAIN·CEPH_DOMAIN 계산 후 ENV_VARS에 저장
apply_contrabass_domain_derived_vars() {
  local product="$1"
  [[ "$product" != "CONTRABASS" && "$product" != "CEPH (SDS+)" ]] && return 1
  local domain_val
  domain_val=$(get_env_var "DOMAIN")
  [[ -z "$domain_val" ]] && return 1
  local base
  base=$(get_domain_base "$domain_val")
  [[ -z "$base" ]] && return 1
  set_env_var "BF_DOMAIN" "${base}/bootfactory"
  set_env_var "CEPH_DOMAIN" "${base}/storage/ceph/api"
  return 0
}

# 파생 도메인(BF_DOMAIN·CEPH_DOMAIN)을 env.sh에 저장
apply_domain_derived_to_env_file() {
  local product="$1"
  local env_file
  env_file=$(get_env_file_path)
  [[ ! -f "$env_file" ]] && return 1
  if ! apply_contrabass_domain_derived_vars "$product"; then
    return 0
  fi
  write_single_var_to_env_file "BF_DOMAIN" || return 1
  write_single_var_to_env_file "CEPH_DOMAIN" || return 1
  return 0
}

# DOMAIN 저장 후 파생 도메인 안내 출력
_cb_after_contrabass_domain_saved() {
  local product="$1"
  local auto_corrected="${2:-0}"
  [[ "$product" != "CONTRABASS" && "$product" != "CEPH (SDS+)" ]] && return 0
  if apply_domain_derived_to_env_file "$product"; then
    echo ""
    if [[ "$auto_corrected" == "1" ]]; then
      echo "✅ DOMAIN 자동 보정 후 저장되었습니다."
    else
      echo "✅ DOMAIN이 저장되었습니다."
    fi
    echo "✅ 관련 도메인(BF_DOMAIN, CEPH_DOMAIN)이 자동 저장되었습니다."
    echo ""
    sleep 1.5
  fi
}

# 제품별 필수 환경변수 이름 목록 반환
get_required_vars_for_product() {
  local product="$1"

  local vars=()

  if [[ "$product" == "CONTRABASS" ]]; then
    vars+=("DOMAIN")
    vars+=("AUTH_COOKIE")
    vars+=("ACCESS_TOKEN")
    vars+=("USER_ID")
    vars+=("PASSWORD_BASE64")
    vars+=("PROVIDER_ID")
    vars+=("PROJECT_ID")
    vars+=("IMAGE_ID")
    vars+=("CUSTOMER_VOL_TYPE_ID")
    vars+=("CUSTOMER_VOL_TYPE_NAME")
  elif [[ "$product" == "BF" || "$product" == "BootFactory API" ]]; then
    vars+=("BF_PROVIDER_ID")
    vars+=("BF_USER_USER_ID")
  elif [[ "$product" == "CEPH (SDS+)" ]]; then
    vars+=("DOMAIN")
    vars+=("AUTH_COOKIE")
    vars+=("ACCESS_TOKEN")
    vars+=("USER_ID")
    vars+=("PASSWORD_BASE64")
  fi

  printf '%s\n' "${vars[@]}"
}

# cookie/token 값을 화면 표시명으로 변환
_cb_contrabass_auth_kind() {
  case "${1:-}" in
    cookie) echo "Cookie" ;;
    token)  echo "Token" ;;
    *) echo "${1:-}" ;;
  esac
}

# 자격증명 값으로 cookie/token 인증 모드 추론
_cb_contrabass_infer_auth_mode_from_credentials() {
  if [[ -n "${ACCESS_TOKEN:-}" || -n "${PASSWORD_BASE64:-}" ]]; then
    echo "token"
    return 0
  fi
  if [[ -n "${AUTH_COOKIE:-}" ]]; then
    echo "cookie"
    return 0
  fi
  return 1
}

# env.sh·메모리·인자에서 cookie/token 인증 모드 해석
_cb_contrabass_resolve_auth_mode() {
  local candidate="${1:-${CONTRABASS_AUTH_MODE:-}}"
  if [[ "$candidate" == "cookie" || "$candidate" == "token" ]]; then
    echo "$candidate"
    return 0
  fi
  local _inferred=""
  if _inferred=$(_cb_contrabass_infer_auth_mode_from_credentials); then
    echo "$_inferred"
    return 0
  fi
  local _ef
  _ef=$(get_env_file_path)
  if [[ -f "$_ef" ]]; then
    # shellcheck source=/dev/null
    source "$_ef" 2>/dev/null || true
    candidate="${CONTRABASS_AUTH_MODE:-}"
    if [[ "$candidate" == "cookie" || "$candidate" == "token" ]]; then
      echo "$candidate"
      return 0
    fi
    if _inferred=$(_cb_contrabass_infer_auth_mode_from_credentials); then
      echo "$_inferred"
      return 0
    fi
  fi
  return 1
}

# 환경 설정 화면 breadcrumb 한 줄 출력
_env_setup_breadcrumb_line() {
  local product="$1"
  local section="${2:-}"
  local auth_mode="${3:-}"
  local resolved=""
  if [[ "$auth_mode" == "cookie" || "$auth_mode" == "token" ]]; then
    resolved="$auth_mode"
  elif resolved=$(_cb_contrabass_resolve_auth_mode "$auth_mode"); then
    :
  else
    resolved=""
  fi
  local line="📍 제품: $product"
  if [[ -n "$resolved" ]]; then
    line+=" ｜ 인증 방식: $(_cb_contrabass_auth_kind "$resolved")"
  else
    : "${YELLOW:=}" "${NC:=}"
    line+=" ｜ 인증 방식: ${YELLOW}(not set)${NC}"
  fi
  line+=" ｜ 환경 설정"
  if [[ -n "$section" ]]; then
    line+=" > ${section}"
  fi
  echo -e "$line"
}

# 제품·인증·구역 breadcrumb 출력
_env_setup_product_line() {
  local product="$1"
  local auth_mode="${2:-}"
  local section="${3:-}"
  if [[ "$product" == "CONTRABASS" || "$product" == "CEPH (SDS+)" ]]; then
    _env_setup_breadcrumb_line "$product" "$section" "$auth_mode"
  else
    echo "📍 제품: $product ｜ 환경 설정"
  fi
}

# 연결/인증 입력 위저드 화면 제목 반환
_cb_contrabass_input_screen_title() {
  local phase="${1:-}"
  local am="${2:-}"
  if [[ -n "$am" ]]; then
    case "$am" in
      cookie) echo "Cookie 인증 (CMP)" ;;
      token)  echo "Token 인증 (Bootfactory)" ;;
      *) [[ "$phase" == "complete" ]] && echo "환경변수 입력 완료" || echo "환경변수 입력" ;;
    esac
    return 0
  fi
  [[ "$phase" == "complete" ]] && echo "환경변수 입력 완료" || echo "환경변수 입력"
}

# Enter 유지 시 빈 값을 허용하지 않는 필수 변수 판별
_env_var_required_when_kept_empty() {
  local product="$1"
  local auth_mode="$2"
  local var="$3"
  case "$product" in
    CONTRABASS)
      case "${auth_mode:-}" in
        cookie)
          case "$var" in DOMAIN|AUTH_COOKIE|USER_ID) return 0 ;; esac
          ;;
        token)
          case "$var" in DOMAIN|USER_ID|PASSWORD_BASE64) return 0 ;; esac
          ;;
      esac
      ;;
    BF|"BootFactory API")
      case "$var" in BF_PROVIDER_ID|BF_USER_USER_ID) return 0 ;; esac
      ;;
    "CEPH (SDS+)")
      case "${auth_mode:-}" in
        cookie)
          case "$var" in DOMAIN|AUTH_COOKIE|USER_ID) return 0 ;; esac
          ;;
        token)
          case "$var" in DOMAIN|USER_ID|PASSWORD_BASE64) return 0 ;; esac
          ;;
      esac
      ;;
  esac
  return 1
}

# Cookie/Token 인증 방식 선택 메뉴
select_contrabass_auth_mode_menu() {
  local env_file current_mode resolved_label
  env_file=$(get_env_file_path)
  current_mode=""
  if [[ -f "$env_file" ]]; then
    # shellcheck source=/dev/null
    source "$env_file" 2>/dev/null || true
    current_mode="${CONTRABASS_AUTH_MODE:-}"
    [[ "$current_mode" != "cookie" && "$current_mode" != "token" ]] && current_mode=""
  fi

  while true; do
    clear
    print_header
    _env_setup_product_line "CONTRABASS" "$current_mode" "연결/인증"
    echo ""
    echo ""
    echo "❯❯❯❯ 사용할 인증 방식을 선택합니다."
    echo ""
    if [[ -n "$current_mode" ]]; then
      resolved_label=$(_cb_contrabass_auth_kind "$current_mode")
    else
      resolved_label="(미설정)"
    fi
    : "${PURPLE:=}" "${NC:=}"
    ui_divider thin
    echo ""
    echo -e "  현재 선택: ${PURPLE}${resolved_label}${NC}"
    echo ""
    ui_divider thin
    echo ""
    echo -e "  ${CYAN}[1]${NC} Cookie 인증 (CMP)"
    echo -e "  ${CYAN}[2]${NC} Bearer Token 인증 (Bootfactory)"
    echo ""
    echo -e "  ${CYAN}[0]${NC} 이전 메뉴로 돌아가기"
    echo ""
    echo -n "Select > "
    read -r mode_choice
    mode_choice="${mode_choice//$'\r'/}"
    case "$mode_choice" in
      1)
        export CONTRABASS_AUTH_MODE="cookie"
        if ! _cb_contrabass_persist_auth_mode_selection "cookie"; then
          echo ""
          echo -e "${YELLOW}⚠️ env.sh에 인증 방식을 저장하지 못했습니다.${NC}"
          sleep 1
          continue
        fi
        return 0
        ;;
      2)
        export CONTRABASS_AUTH_MODE="token"
        if ! _cb_contrabass_persist_auth_mode_selection "token"; then
          echo ""
          echo -e "${YELLOW}⚠️ env.sh에 인증 방식을 저장하지 못했습니다.${NC}"
          sleep 1
          continue
        fi
        return 0
        ;;
      0)
        return 99
        ;;
      ""|*)
        _env_setup_menu_invalid "0, 1, 2"
        ;;
    esac
  done
}

# 화면 출력 시 마스킹 대상 변수 여부
_cb_is_masked_env_var() {
  case "$1" in
    AUTH_COOKIE|ACCESS_TOKEN|REFRESH_TOKEN) return 0 ;;
  esac
  return 1
}

# 화면용 변수 값 마스킹 및 긴 문자열 축약
_cb_preview_env_var_value() {
  local var="$1" val="$2"
  if _cb_is_masked_env_var "$var"; then
    preview_secret "$val"
  elif [[ ${#val} -gt 160 ]]; then
    echo "${val:0:157}..."
  else
    echo "$val"
  fi
}

# 테스트 리소스 이름·ID 요약 한 줄 출력
_cb_echo_resource_line() {
  local label="$1" name="$2" id="$3"
  local pad="${4:-  }"
  local max_label_len="${5:-${#label}}"
  : "${PURPLE:=}" "${NC:=}"
  [[ -z "$id" ]] && return 0
  if [[ -n "$name" && "$name" != "$id" ]]; then
    printf '%s• %-*s : ' "$pad" "$max_label_len" "$label"
    echo -e "${PURPLE}${name} (${id})${NC}"
  else
    printf '%s• %-*s : ' "$pad" "$max_label_len" "$label"
    echo -e "${PURPLE}${id}${NC}"
  fi
}

# CB_RES_PREFIX 유효값 반환 및 끝 하이픈 보정
_cb_res_prefix_effective() {
  local p="${CB_RES_PREFIX:-bqa-}"
  [[ -z "$p" ]] && p="bqa-"
  [[ "$p" != *- ]] && p="${p}-"
  printf '%s' "$p"
}

# Enter 유지 항목 한 줄 입력 (연타 Enter 무시, 결과는 _CB_ENV_ITEM_LINE)
_cb_env_read_keep_item_line() {
  local __line="" _ch _tty=""
  _CB_ENV_ITEM_LINE=""
  [[ -r /dev/tty ]] && _tty="/dev/tty"

  # 대기 입력 비우기 → 한 줄 읽기 → 연타 종료(0.3초 유휴)까지 대기
  if [[ -n "$_tty" ]]; then
    while IFS= read -r -n 1 -t 0.01 _ch <"$_tty" 2>/dev/null; do :; done
    IFS= read -r __line <"$_tty" || __line=""
    while IFS= read -r -n 1 -t 0.3 _ch <"$_tty" 2>/dev/null; do :; done
  else
    while IFS= read -r -n 1 -t 0.01 _ch 2>/dev/null; do :; done
    IFS= read -r __line || __line=""
    while IFS= read -r -n 1 -t 0.3 _ch 2>/dev/null; do :; done
  fi

  __line="${__line//$'\r'/}"
  _CB_ENV_ITEM_LINE="$__line"
}

# Prefix 입력 메뉴 키 안내 출력
_cb_print_res_prefix_menu() {
  local back_label="${1:-}"
  : "${CYAN:=}" "${NC:=}"
  echo -e "💡 ${CYAN}[Enter]${NC}: 현재값 유지"
  echo -e "   ${CYAN}[입력]${NC}: 새값 변경"
  if [[ -n "$back_label" ]]; then
    echo -e "   ${CYAN}[b]${NC}: ${back_label}"
  else
    echo -e "   ${CYAN}[b]${NC}: 이전 항목으로"
  fi
  echo -e "   ${CYAN}[0]${NC}: 환경 설정으로 돌아가기"
  echo ""
}

# Prefix 입력·검증 후 CB_RES_PREFIX를 env.sh에 저장
_cb_prompt_res_prefix_to_env() {
  local back_label="${1:-}"
  local redraw_fn="${2:-}"
  local env_file current input new_prefix nav
  env_file=$(get_env_file_path)
  # shellcheck source=/dev/null
  [[ -f "$env_file" ]] && source "$env_file"
  current="$(_cb_res_prefix_effective)"
  : "${BLUE:=}" "${CYAN:=}" "${NC:=}"

  while true; do
    if [[ -n "$redraw_fn" ]] && declare -F "$redraw_fn" &>/dev/null; then
      "$redraw_fn"
    fi

    _cb_print_res_prefix_menu "$back_label"
    echo -e -n "✏️  ${BLUE}Prefix (1~6자 영문·숫자)${NC} > "
    _cb_env_read_keep_item_line
    input="$_CB_ENV_ITEM_LINE"
    nav="${input//[[:space:]]/}"
    case "$nav" in
      b|B) return 2 ;;
      0) return 5 ;;
    esac
    if [[ -z "${input//[[:space:]]/}" ]]; then
      new_prefix="$current"
    else
      input="${input//[[:space:]]/}"
      if [[ ! "$input" =~ ^[a-zA-Z0-9]+$ ]]; then
        echo "⚠️ 영문·숫자만 입력할 수 있습니다."
        sleep 1.5
        continue
      fi
      if ((${#input} < 1 || ${#input} > 6)); then
        echo "⚠️ 1~6자로 입력하세요. (현재 ${#input}자)"
        sleep 1.5
        continue
      fi
      new_prefix="${input}-"
    fi
    if ! _write_env_vars_flush CB_RES_PREFIX "$new_prefix"; then
      echo "❌ env.sh에 CB_RES_PREFIX를 저장하지 못했습니다."
      return 1
    fi
    echo "→ env.sh에 CB_RES_PREFIX 반영됨: ${new_prefix}"
    echo ""
    return 0
  done
}

# CONTRABASS 테스트 리소스 요약 블록 출력
_cb_show_contrabass_resource_summary() {
  local phase="${1:-volume}"
  local with_vol_type="${2:-0}"
  local show_header="${3:-0}"
  local pad="${4:-  }"
  local max_label_len=8
  local -a _res_labels=("PROVIDER")

  if [[ "$phase" == "image" || "$phase" == "volume_type" || "$phase" == "availability_zone" || \
        "$phase" == "storage_backend" || "$phase" == "prefix" || "$phase" == "volume" ]]; then
    _res_labels+=("PROJECT")
  fi
  if [[ "$phase" == "volume_type" || "$phase" == "availability_zone" || \
        "$phase" == "storage_backend" || "$phase" == "prefix" || "$phase" == "volume" ]] && \
     [[ -n "${IMAGE_ID:-}" ]]; then
    _res_labels+=("IMAGE")
  fi
  if [[ "$phase" == "availability_zone" || "$phase" == "storage_backend" || \
        "$phase" == "prefix" || "$phase" == "volume" ]] && [[ "$with_vol_type" == "1" ]]; then
    _res_labels+=("CUSTOMER_VOL_TYPE")
  fi
  if [[ "$phase" == "storage_backend" || "$phase" == "prefix" || "$phase" == "volume" ]]; then
    _res_labels+=("AVAILABILITY_ZONE")
  fi
  if [[ "$phase" == "prefix" || "$phase" == "volume" ]]; then
    _res_labels+=("STORAGE_BACKEND")
  fi
  if [[ "$phase" == "volume" ]]; then
    _res_labels+=("PREFIX")
  fi
  local _lbl
  for _lbl in "${_res_labels[@]}"; do
    ((${#_lbl} > max_label_len)) && max_label_len=${#_lbl}
  done

  if [[ "$show_header" == "1" ]]; then
    echo ""
    echo "📌 선택된 리소스"
  fi
  _cb_echo_resource_line "PROVIDER" "${PROVIDER_NAME:-}" "${PROVIDER_ID:-}" "$pad" "$max_label_len"
  if [[ "$phase" == "image" || "$phase" == "volume_type" || "$phase" == "availability_zone" || \
        "$phase" == "storage_backend" || "$phase" == "prefix" || "$phase" == "volume" ]]; then
    _cb_echo_resource_line "PROJECT" "${PROJECT_NAME:-}" "${PROJECT_ID:-}" "$pad" "$max_label_len"
  fi
  if [[ "$phase" == "volume_type" || "$phase" == "availability_zone" || \
        "$phase" == "storage_backend" || "$phase" == "prefix" || "$phase" == "volume" ]] && \
     [[ -n "${IMAGE_ID:-}" ]]; then
    _cb_echo_resource_line "IMAGE" "${IMAGE_NAME:-}" "${IMAGE_ID}" "$pad" "$max_label_len"
  fi
  if [[ "$phase" == "availability_zone" || "$phase" == "storage_backend" || \
        "$phase" == "prefix" || "$phase" == "volume" ]] && [[ "$with_vol_type" == "1" ]]; then
    if [[ -n "${CUSTOMER_VOL_TYPE_ID:-}" && "$CUSTOMER_VOL_TYPE_ID" != "null" ]]; then
      _cb_echo_resource_line "CUSTOMER_VOL_TYPE" "${CUSTOMER_VOL_TYPE_NAME:-}" "${CUSTOMER_VOL_TYPE_ID}" "$pad" "$max_label_len"
    else
      printf '%s• %-*s : (미지정 — 사전조건 QA 볼륨 타입 사용)\n' "$pad" "$max_label_len" "CUSTOMER_VOL_TYPE"
    fi
  fi
  if [[ "$phase" == "storage_backend" || "$phase" == "prefix" || "$phase" == "volume" ]]; then
    if [[ -n "${AVAILABILITY_ZONE:-}" && "$AVAILABILITY_ZONE" != "null" ]]; then
      : "${PURPLE:=}" "${NC:=}"
      printf '%s• %-*s : ' "$pad" "$max_label_len" "AVAILABILITY_ZONE"
      echo -e "${PURPLE}${AVAILABILITY_ZONE}${NC}"
    else
      printf '%s• %-*s : (자동선택 — OpenStack 스케줄러 자동 배치)\n' "$pad" "$max_label_len" "AVAILABILITY_ZONE"
    fi
  fi
  if [[ "$phase" == "prefix" || "$phase" == "volume" ]]; then
    if [[ -n "${STORAGE_BACKEND_NAME:-}" && "$STORAGE_BACKEND_NAME" != "null" ]]; then
      : "${PURPLE:=}" "${NC:=}"
      printf '%s• %-*s : ' "$pad" "$max_label_len" "STORAGE_BACKEND"
      echo -e "${PURPLE}${STORAGE_BACKEND_NAME}${NC}"
    else
      printf '%s• %-*s : (미지정)\n' "$pad" "$max_label_len" "STORAGE_BACKEND"
    fi
  fi
  if [[ "$phase" == "volume" ]]; then
    : "${PURPLE:=}" "${NC:=}"
    printf '%s• %-*s : ' "$pad" "$max_label_len" "PREFIX"
    echo -e "${PURPLE}$(_cb_res_prefix_effective)${NC}"
  fi
  if [[ "$show_header" == "1" ]]; then
    echo ""
    echo ""
  fi
}

# 환경변수 한 줄 출력 (라벨 정렬·마스킹 적용)
_show_env_var_line() {
  local max_var_len="$1"
  local var="$2"
  local val="${!var}"
  if [[ -n "$val" ]]; then
    printf '  • %-*s : ' "$max_var_len" "$var"
    echo -e "${PURPLE}$(_cb_preview_env_var_value "$var" "$val")${NC}"
  else
    printf '  • %-*s : ' "$max_var_len" "$var"
    echo -e "${YELLOW}(not set)${NC}"
  fi
}

# 테스트 리소스 이름 한 줄 출력
_show_env_resource_name_line() {
  local max_label_len="$1"
  local label="$2"
  local name_val="$3"
  printf '  • %-*s : ' "$max_label_len" "$label"
  if [[ -n "$name_val" ]]; then
    echo -e "${PURPLE}${name_val}${NC}"
  else
    echo -e "${YELLOW}(not set)${NC}"
  fi
}

# 인증 모드별 연결/인증 변수 목록 반환
_cb_contrabass_connection_vars() {
  local auth_mode="${1:-}"
  local for_input="${2:-0}"
  if [[ -z "$auth_mode" ]]; then
    auth_mode=$(_cb_contrabass_resolve_auth_mode) || auth_mode=""
  fi
  local -a _vars=(DOMAIN)
  case "$auth_mode" in
    cookie)
      _vars+=(USER_ID AUTH_COOKIE)
      ;;
    token)
      _vars+=(USER_ID PASSWORD_BASE64)
      [[ "$for_input" != "1" ]] && _vars+=(ACCESS_TOKEN)
      ;;
    *)
      ;;
  esac
  printf '%s\n' "${_vars[@]}"
}

# 확인 화면용 연결/인증 변수 목록 반환
_connection_confirm_vars() {
  local product="$1"
  local auth_mode="$2"
  if [[ "$product" == "CONTRABASS" || "$product" == "CEPH (SDS+)" ]]; then
    _cb_contrabass_connection_vars "$auth_mode"
  else
    _order_env_input_vars $(get_required_vars_for_product "$product")
  fi
}

# 연결/인증 확인 화면 변수 요약 출력
_show_connection_env_summary() {
  local product="$1"
  local auth_mode="$2"
  local env_file
  env_file=$(get_env_file_path)
  local -a conn_vars=()
  if [[ "$HAS_MAPFILE" == "true" ]]; then
    mapfile -t conn_vars < <(_connection_confirm_vars "$product" "$auth_mode")
  else
    while IFS= read -r line || [[ -n "$line" ]]; do
      [[ -z "$line" ]] && continue
      conn_vars+=("$line")
    done < <(_connection_confirm_vars "$product" "$auth_mode")
  fi
  local max_var_len=0 var
  for var in "${conn_vars[@]}"; do
    ((${#var} > max_var_len)) && max_var_len=${#var}
  done
  # shellcheck source=/dev/null
  source "$env_file" 2>/dev/null || true
  for var in "${conn_vars[@]}"; do
    [[ -n "${!var:-}" ]] && _show_env_var_line "$max_var_len" "$var"
  done
}

# 환경변수 입력 표시 순서 정렬
_order_env_input_vars() {
  local -a vars=("$@")
  local -a priority=(DOMAIN BF_DOMAIN CEPH_DOMAIN AUTH_COOKIE ACCESS_TOKEN REFRESH_TOKEN USER_ID PASSWORD_BASE64)
  local -a order=() v p skip
  for p in "${priority[@]}"; do
    for v in "${vars[@]}"; do
      [[ "$v" == "$p" ]] && order+=("$v")
    done
  done
  for v in "${vars[@]}"; do
    skip=0
    for p in "${priority[@]}"; do
      [[ "$v" == "$p" ]] && skip=1
    done
    [[ $skip -eq 0 ]] && order+=("$v")
  done
  printf '%s\n' "${order[@]}"
}

# 테스트 환경(Tier-2) 관련 env.sh 변수 초기화
_cb_contrabass_clear_tier2_resources() {
  local env_file
  env_file=$(get_env_file_path)
  local -a _tier2=(
    PROVIDER_ID PROVIDER_NAME PROJECT_ID PROJECT_NAME
    IMAGE_ID IMAGE_NAME CUSTOMER_VOL_TYPE_ID CUSTOMER_VOL_TYPE_NAME
    BF_PROVIDER_ID CB_TIER2_SYNC_AUTH
    CEPH_PROVIDER_ID CEPH_PROVIDER_NAME CEPH_TIER2_SYNC_AUTH
  )
  local v
  for v in "${_tier2[@]}"; do
    set_env_var "$v" ""
    _upsert_env_var_in_file "$env_file" "$v" "" "false" || return 1
  done
  return 0
}

# Tier-1 기준값을 Tier-2 동기화 마커에 저장
_cb_mark_tier2_synced() {
  local sync_key="$1"
  local env_file sync
  env_file=$(get_env_file_path)
  # shellcheck source=/dev/null
  source "$env_file" 2>/dev/null || true
  sync="${CONTRABASS_AUTH_MODE:-}:${DOMAIN:-}"
  _upsert_env_var_in_file "$env_file" "$sync_key" "$sync" "false" || return 1
}

# 연결/인증 변경으로 Tier-2 재설정이 필요한지 판별
_cb_contrabass_should_invalidate_tier2() {
  local auth_mode="$1" prev_auth_mode="$2" prev_domain="$3" new_domain="$4"
  local prev_access_token="$5" prev_auth_cookie="$6"
  [[ -n "$prev_auth_mode" && "$prev_auth_mode" != "$auth_mode" ]] && return 0
  [[ -n "$prev_domain" && "$prev_domain" != "$new_domain" ]] && return 0
  [[ "$auth_mode" == "cookie" && -n "$prev_access_token" ]] && return 0
  [[ "$auth_mode" == "token" && -n "$prev_auth_cookie" ]] && return 0
  return 1
}

# Tier-1·Tier-2 불일치 시 경고 후 계속 여부 확인
_cb_prompt_tier2_resync_if_needed() {
  local product_kind="${1:-contrabass}"
  local env_file current sync_key stored_sync
  env_file=$(get_env_file_path)
  # shellcheck source=/dev/null
  source "$env_file" 2>/dev/null || true
  case "$product_kind" in
    ceph)
      [[ -n "${CEPH_PROVIDER_ID:-}" ]] || return 0
      sync_key="CEPH_TIER2_SYNC_AUTH"
      ;;
    *)
      [[ -n "${PROVIDER_ID:-}" ]] || return 0
      sync_key="CB_TIER2_SYNC_AUTH"
      ;;
  esac
  current="${CONTRABASS_AUTH_MODE:-}:${DOMAIN:-}"
  case "$sync_key" in
    CEPH_TIER2_SYNC_AUTH) stored_sync="${CEPH_TIER2_SYNC_AUTH:-}" ;;
    *) stored_sync="${CB_TIER2_SYNC_AUTH:-}" ;;
  esac
  if [[ -n "$stored_sync" && "$stored_sync" == "$current" ]]; then
    return 0
  fi
  : "${YELLOW:=}" "${NC:=}"
  echo ""
  echo -e "${YELLOW}⚠️ 연결/인증(Tier-1)과 테스트 환경(Tier-2)이 일치하지 않을 수 있습니다.${NC}"
  echo "   [2] 테스트 환경 설정을 다시 실행하는 것을 권장합니다."
  echo ""
  local ans
  read -rp "그래도 계속하시겠습니까? (y/n, Enter=n) > " ans
  [[ "$ans" == "y" || "$ans" == "Y" ]]
}

# 인증 모드 변경을 env.sh에 반영하고 Tier-2 무효화 처리
_cb_contrabass_apply_auth_mode_to_env() {
  local auth_mode="$1"
  local prev_auth_mode="${2:-}"
  local prev_domain="${3:-}"
  local prev_access_token="${4:-}"
  local prev_auth_cookie="${5:-}"
  local set_tier2_cleared="${6:-0}"
  local env_file new_domain v
  env_file=$(get_env_file_path)
  [[ -f "$env_file" ]] || return 1

  export CONTRABASS_AUTH_MODE="$auth_mode"
  _upsert_env_var_in_file "$env_file" "CONTRABASS_AUTH_MODE" "$auth_mode" "false" || return 1

  if [[ "$auth_mode" == "cookie" ]]; then
    for v in ACCESS_TOKEN REFRESH_TOKEN; do
      set_env_var "$v" ""
      _upsert_env_var_in_file "$env_file" "$v" "" "false" || return 1
    done
  elif [[ "$auth_mode" == "token" ]]; then
    set_env_var "AUTH_COOKIE" ""
    _upsert_env_var_in_file "$env_file" "AUTH_COOKIE" "" "false" || return 1
  fi

  new_domain=$(get_env_var "DOMAIN")
  if [[ -z "$new_domain" ]]; then
    # shellcheck source=/dev/null
    source "$env_file" 2>/dev/null || true
    new_domain="${DOMAIN:-}"
  fi

  if [[ "$set_tier2_cleared" == "1" ]]; then
    unset CB_TIER2_CLEARED
  fi
  if _cb_contrabass_should_invalidate_tier2 \
      "$auth_mode" "$prev_auth_mode" "$prev_domain" "$new_domain" \
      "$prev_access_token" "$prev_auth_cookie"; then
    _cb_contrabass_clear_tier2_resources || return 1
    if [[ "$set_tier2_cleared" == "1" ]]; then
      export CB_TIER2_CLEARED=1
    fi
  elif [[ "$set_tier2_cleared" == "1" ]]; then
    unset CB_TIER2_CLEARED
  fi

  # shellcheck source=/dev/null
  source "$env_file" 2>/dev/null || true
  export CONTRABASS_AUTH_MODE="$auth_mode"
  return 0
}

# 인증 방식 메뉴 선택 결과를 env.sh에 저장
_cb_contrabass_persist_auth_mode_selection() {
  local auth_mode="$1"
  local env_file
  env_file=$(get_env_file_path)
  [[ -f "$env_file" ]] || return 1
  # shellcheck source=/dev/null
  source "$env_file" 2>/dev/null || true
  _cb_contrabass_apply_auth_mode_to_env "$auth_mode" \
    "${CONTRABASS_AUTH_MODE:-}" "${DOMAIN:-}" \
    "${ACCESS_TOKEN:-}" "${AUTH_COOKIE:-}" 0
}

# 연결/인증 위저드 완료 시 인증 모드 및 Tier-2 정리
_cb_contrabass_finalize_connection_env() {
  _cb_contrabass_apply_auth_mode_to_env \
    "$1" "${2:-}" "${3:-}" "${4:-}" "${5:-}" 1
}

_cb_ensure_solution_version_lib() {
  declare -f sv_capture_installed_version >/dev/null 2>&1 && return 0
  local _lib="${LIB_ROOT:-}"
  if [[ -z "$_lib" && -n "${PROJECT_ROOT:-}" ]]; then
    _lib="$(cd "$PROJECT_ROOT/../../lib" 2>/dev/null && pwd)"
  fi
  [[ -n "$_lib" && -f "$_lib/solution_version.sh" ]] && source "$_lib/solution_version.sh"
}

# [1] 연결/인증 저장 후 설치 솔루션 버전을 env.sh에 보관
_cb_capture_solution_version_after_connection() {
  local product="${1:-CONTRABASS}"
  local st="CONTRABASS"
  local env_file ver=""
  [[ "$product" == "CEPH (SDS+)" ]] && st="OKESTRO_CEPH"
  _cb_ensure_solution_version_lib
  declare -f sv_capture_installed_version >/dev/null 2>&1 || return 1
  env_file=$(get_env_file_path)
  [[ -n "$env_file" && -f "$env_file" ]] && source "$env_file" 2>/dev/null || true
  echo ""
  echo "🔍 솔루션 버전을 확인합니다..."
  ver="$(TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-$env_file}" ENV_FILE="${ENV_FILE:-$env_file}" \
    sv_capture_installed_version "$st" "$env_file" 2>/dev/null || true)"
  if declare -f sv_print_captured_version >/dev/null 2>&1; then
    sv_print_captured_version "$ver"
  else
    echo "✅ 솔루션 버전: ${ver:-"(조회 실패)"}"
  fi
  echo ""
  sleep 2
}

# 연결/인증(Tier-1) 필수값 검증, 누락 항목은 CB_VALIDATE_MISSING
validate_contrabass_connection_env() {
  CB_VALIDATE_MISSING=()
  local env_file
  env_file=$(get_env_file_path)
  # shellcheck source=/dev/null
  source "$env_file" 2>/dev/null || true

  [[ -z "${DOMAIN:-}" ]] && CB_VALIDATE_MISSING+=("DOMAIN")
  if [[ "${CONTRABASS_AUTH_MODE:-}" == "cookie" ]]; then
    [[ -z "${AUTH_COOKIE:-}" ]] && CB_VALIDATE_MISSING+=("AUTH_COOKIE (Cookie 인증 모드)")
    [[ -z "${USER_ID:-}" ]] && CB_VALIDATE_MISSING+=("USER_ID")
  elif [[ "${CONTRABASS_AUTH_MODE:-}" == "token" ]]; then
    if [[ -z "${ACCESS_TOKEN:-}" ]]; then
      [[ -z "${USER_ID:-}" ]] && CB_VALIDATE_MISSING+=("USER_ID")
      [[ -z "${PASSWORD_BASE64:-}" ]] && CB_VALIDATE_MISSING+=("PASSWORD_BASE64")
    fi
  else
    [[ -z "${AUTH_COOKIE:-}" && -z "${ACCESS_TOKEN:-}" ]] && \
      CB_VALIDATE_MISSING+=("AUTH_COOKIE 또는 ACCESS_TOKEN (둘 중 하나 필수)")
    if [[ -n "${AUTH_COOKIE:-}" && -z "${ACCESS_TOKEN:-}" ]]; then
      [[ -z "${USER_ID:-}" ]] && CB_VALIDATE_MISSING+=("USER_ID")
    fi
  fi
  ((${#CB_VALIDATE_MISSING[@]} == 0))
}

# CONTRABASS 테스트 환경(Tier-2) 필수값 검증
validate_contrabass_resource_env() {
  CB_VALIDATE_MISSING=()
  local env_file
  env_file=$(get_env_file_path)
  # shellcheck source=/dev/null
  source "$env_file" 2>/dev/null || true

  [[ -z "${PROVIDER_ID:-}" ]] && CB_VALIDATE_MISSING+=("PROVIDER_ID")
  [[ -z "${PROJECT_ID:-}" ]] && CB_VALIDATE_MISSING+=("PROJECT_ID")
  [[ -z "${IMAGE_ID:-}" ]] && CB_VALIDATE_MISSING+=("IMAGE_ID")
  ((${#CB_VALIDATE_MISSING[@]} == 0))
}

# CEPH 테스트 환경(Tier-2) 필수값 검증
validate_ceph_resource_env() {
  CB_VALIDATE_MISSING=()
  local env_file
  env_file=$(get_env_file_path)
  # shellcheck source=/dev/null
  source "$env_file" 2>/dev/null || true

  [[ -z "${CEPH_DOMAIN:-}" ]] && CB_VALIDATE_MISSING+=("CEPH_DOMAIN (DOMAIN 저장 시 자동 파생)")
  [[ -z "${CEPH_PROVIDER_ID:-}" ]] && CB_VALIDATE_MISSING+=("CEPH_PROVIDER_ID")
  ((${#CB_VALIDATE_MISSING[@]} == 0))
}

# 필수값 검증 실패 시 누락 항목 안내
_cb_prompt_validate_missing() {
  local category="$1"
  local action_hint="$2"
  : "${RED:=}" "${NC:=}"
  echo ""
  echo "❌ ${category} 정보가 설정되지 않았습니다."
  echo ""
  echo "다음 항목이 필요합니다:"
  local _m
  for _m in "${CB_VALIDATE_MISSING[@]}"; do
    echo -e "  - ${RED}${_m}${NC}"
  done
  echo ""
  echo "⚠️ ${action_hint}"
  echo ""
  read -rp "Enter를 누르면 메뉴로 돌아갑니다..." _
}

# 수동 편집용 편집기 결정 ($EDITOR, nano, vi 순)
_resolve_env_editor() {
  if [[ -n "${EDITOR:-}" ]]; then
    local _ed_base="${EDITOR%% *}"
    if command -v "$_ed_base" &>/dev/null; then
      echo "$EDITOR"
      return 0
    fi
  fi
  if command -v nano &>/dev/null; then
    echo "nano"
    return 0
  fi
  if command -v vi &>/dev/null; then
    echo "vi"
    return 0
  fi
  return 1
}

# env.sh 문법·export 형식·source 로드 검증
_validate_env_sh_file() {
  local env_file="$1"
  local err_file="$2"
  local line_num=0 line trimmed

  : >"$err_file"

  if ! bash -n "$env_file" 2>>"$err_file"; then
    return 1
  fi

  while IFS= read -r line || [[ -n "$line" ]]; do
    line_num=$((line_num + 1))
    trimmed="${line#"${line%%[![:space:]]*}"}"
    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
    [[ -z "$trimmed" ]] && continue
    [[ "$trimmed" == \#* ]] && continue
    if [[ "$line_num" -eq 1 && "$trimmed" == \#!* ]]; then
      continue
    fi
    if [[ ! "$trimmed" =~ ^export[[:space:]]+[A-Za-z_][A-Za-z0-9_]*= ]]; then
      printf '%s:%s: export VAR=\"값\" 형식이 아닙니다: %s\n' \
        "$env_file" "$line_num" "$trimmed" >>"$err_file"
      return 1
    fi
  done <"$env_file"

  if ! ( set -a; # shellcheck source=/dev/null
    source "$env_file" ) 2>>"$err_file"; then
    return 1
  fi

  return 0
}

# 수동 편집 화면 헤더 clear 및 breadcrumb 출력
_cb_env_manual_edit_screen() {
  local product="$1"
  clear
  print_header "환경변수 설정"
  _env_setup_product_line "$product" "${CONTRABASS_AUTH_MODE:-}" "환경변수 수동 설정"
  echo ""
}

# 수동 편집 Enter/q 선택 프롬프트 출력
_cb_env_manual_edit_prompt() {
  echo -e "${CYAN}Enter${NC} — $1  |  ${CYAN}q${NC} — $2"
}

# Enter 입력 대기 후 환경 설정 메뉴로 복귀
_cb_env_manual_wait_menu() {
  read -rp "Enter를 누르면 메뉴로 돌아갑니다..." _
}

# 메뉴 [3] env.sh 수동 편집 위저드
edit_env_file_manual() {
  local product="${1:-CONTRABASS}"
  local env_file editor backup_file intro_choice retry_choice syntax_err cancel_msg
  : "${CYAN:=}" "${YELLOW:=}" "${RED:=}" "${GREEN:=}" "${NC:=}"

  env_file="${ENV_FILE:-$(get_env_file_path)}"
  backup_file="${env_file}.bak"

  if [[ ! -f "$env_file" ]]; then
    _cb_env_manual_edit_screen "$product"
    echo -e "${RED}❌ env.sh 파일을 찾을 수 없습니다.${NC}"
    echo "  $env_file"
    echo ""
    _cb_env_manual_wait_menu
    return 1
  fi

  if ! editor=$(_resolve_env_editor); then
    _cb_env_manual_edit_screen "$product"
    echo -e "${RED}❌ 사용 가능한 편집기가 없습니다.${NC}"
    echo "  EDITOR 환경변수를 설정하거나 nano/vi를 설치하세요."
    echo ""
    echo "  파일 경로: $env_file"
    echo ""
    _cb_env_manual_wait_menu
    return 1
  fi

  while true; do
    _cb_env_manual_edit_screen "$product"
    echo ""
    echo -e "${YELLOW}⚠️ 환경변수 수동 설정${NC}"
    echo ""
    _cb_print_env_manual_edit_guides
    echo ""
    echo "  편집기 : $editor"
    echo "  파일   : $env_file"
    echo ""
    _cb_env_manual_edit_prompt "편집기 실행" "취소"
    echo ""
    read -r intro_choice
    intro_choice="${intro_choice//$'\r'/}"
    case "$intro_choice" in
      q|Q) return 0 ;;
      "") break ;;
      *)
        echo ""
        echo "⚠️ Enter 또는 q를 입력하세요."
        sleep 1
        ;;
    esac
  done

  [[ -f "$env_file" ]] && cp "$env_file" "$backup_file"

  while true; do
    if [[ "$editor" == *" "* ]]; then
      # shellcheck disable=SC2086
      eval "$editor \"$env_file\""
    else
      "$editor" "$env_file"
    fi

    syntax_err="$(mktemp)"
    if _validate_env_sh_file "$env_file" "$syntax_err"; then
      rm -f "$syntax_err"
      apply_domain_derived_to_env_file "$product" || true
      # shellcheck source=/dev/null
      source "$env_file"
      _cb_env_manual_edit_screen "$product"
      echo -e "${GREEN}✅ env.sh 저장 및 문법 검사를 통과했습니다.${NC}"
      echo ""
      echo "  [4] 현재 설정으로 계속하기 전에 연결/인증 및 테스트 환경을 한 번 더 확인하세요."
      echo ""
      _cb_env_manual_wait_menu
      return 0
    fi

    _cb_env_manual_edit_screen "$product"
    echo -e "${RED}❌ env.sh 문법 오류${NC}"
    echo ""
    sed 's/^/  /' "$syntax_err"
    rm -f "$syntax_err"
    echo ""
    while true; do
      _cb_env_manual_edit_prompt "다시 편집" "취소 (백업에서 복원)"
      echo ""
      read -r retry_choice
      retry_choice="${retry_choice//$'\r'/}"
      case "$retry_choice" in
        q|Q)
          cancel_msg="⚠️ 편집을 취소했습니다. env.sh는 문법 오류 상태일 수 있습니다."
          if [[ -f "$backup_file" ]]; then
            cp "$backup_file" "$env_file"
            # shellcheck source=/dev/null
            source "$env_file" 2>/dev/null || true
            cancel_msg="⚠️ 편집을 취소하고 백업(env.sh.bak)에서 복원했습니다."
          fi
          _cb_env_manual_edit_screen "$product"
          echo -e "${YELLOW}${cancel_msg}${NC}"
          echo ""
          _cb_env_manual_wait_menu
          return 0
          ;;
        "") break ;;
        *)
          echo ""
          echo "⚠️ Enter 또는 q를 입력하세요."
          sleep 1
          ;;
      esac
    done
  done
}

# 인자로 받은 변수들을 env.sh에 저장 후 source
_write_env_vars_flush() {
  local env_file="${ENV_FILE:-$(get_env_file_path)}"
  local name val
  while [[ $# -ge 2 ]]; do
    name="$1"
    val="$2"
    shift 2
    [[ -z "$val" ]] && continue
    _upsert_env_var_in_file "$env_file" "$name" "$val" "false" || return 1
  done
  # shellcheck source=/dev/null
  source "$env_file"
}

# 토큰 사용 불가 시 메뉴 복귀 대기 (원인·조치는 직전 token_diag_report 출력)
_cb_prompt_token_unavailable() {
  echo ""
  read -rp "Enter를 누르면 메뉴로 돌아갑니다..." _
}

# CEPH 테스트 환경 PROVIDER·PREFIX 요약 출력
_cb_show_ceph_resource_summary() {
  local pad="${1:-  }"
  local max_label_len=10
  # shellcheck source=/dev/null
  _cb_echo_resource_line "PROVIDER" "${CEPH_PROVIDER_NAME:-}" "${CEPH_PROVIDER_ID:-}" "$pad" "$max_label_len"
  : "${PURPLE:=}" "${NC:=}"
  printf '%s• %-*s : ' "$pad" "$max_label_len" "PREFIX"
  echo -e "${PURPLE}$(_cb_res_prefix_effective)${NC}"
}

# CONTRABASS 환경 설정 메뉴용 현재값 출력
_show_current_env_contrabass_tiered() {
  local env_file auth_mode=""
  env_file=$(get_env_file_path)
  if auth_mode=$(_cb_contrabass_resolve_auth_mode); then
    :
  else
    auth_mode=""
  fi

  local -a _conn_vars=()
  if [[ -n "$auth_mode" ]]; then
    if [[ "$HAS_MAPFILE" == "true" ]]; then
      mapfile -t _conn_vars < <(_cb_contrabass_connection_vars "$auth_mode")
    else
      while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        _conn_vars+=("$line")
      done < <(_cb_contrabass_connection_vars "$auth_mode")
    fi
  fi

  local max_var_len=0 var _lbl
  for var in "${_conn_vars[@]}"; do
    [[ -z "$var" ]] && continue
    ((${#var} > max_var_len)) && max_var_len=${#var}
  done
  for _lbl in SOLUTION_VERSION_CONTRABASS SOLUTION_VERSION PROVIDER PROJECT IMAGE CUSTOMER_VOL_TYPE AVAILABILITY_ZONE STORAGE_BACKEND PREFIX; do
    ((${#_lbl} > max_var_len)) && max_var_len=${#_lbl}
  done

  (
    # shellcheck source=/dev/null
    source "$env_file" 2>&1 || true
    echo ""
    echo "✅ $(basename "$env_file") 파일이 존재합니다."
    echo "✅ 현재 설정된 CONTRABASS 환경변수 정보를 출력합니다."
    echo ""
    echo "🔐 연결 및 인증"
    if [[ -z "$auth_mode" ]]; then
      echo "  ⚠️ 인증 방식이 설정되지 않았습니다."
      : "${LIGHT_CYAN:=}" "${NC:=}"
      echo -e "     ${LIGHT_CYAN}연결/인증 설정에서 Cookie 또는 Token 방식을 선택하세요.${NC}"
    else
      for var in "${_conn_vars[@]}"; do
        _show_env_var_line "$max_var_len" "$var"
      done
      local _svp="${SOLUTION_VERSION_CONTRABASS:-}" _svg="${SOLUTION_VERSION:-}"
      if [[ -n "$_svp" && "$_svp" != v* ]]; then
        _svp="v${_svp}"
      fi
      if [[ -n "$_svg" && "$_svg" != v* ]]; then
        _svg="v${_svg}"
      fi
      _show_env_resource_name_line "$max_var_len" "SOLUTION_VERSION_CONTRABASS" "$_svp"
      _show_env_resource_name_line "$max_var_len" "SOLUTION_VERSION" "$_svg"
    fi
    echo ""
    echo "⚙️ 테스트 환경"
    _show_env_resource_name_line "$max_var_len" "PROVIDER" "${PROVIDER_NAME:-}"
    _show_env_resource_name_line "$max_var_len" "PROJECT" "${PROJECT_NAME:-}"
    _show_env_resource_name_line "$max_var_len" "IMAGE" "${IMAGE_NAME:-}"
    _show_env_resource_name_line "$max_var_len" "CUSTOMER_VOL_TYPE" "${CUSTOMER_VOL_TYPE_NAME:-}"
    _show_env_resource_name_line "$max_var_len" "AVAILABILITY_ZONE" "${AVAILABILITY_ZONE:-자동선택}"
    _show_env_resource_name_line "$max_var_len" "STORAGE_BACKEND" "${STORAGE_BACKEND_NAME:-미지정}"
    _show_env_resource_name_line "$max_var_len" "PREFIX" "$(_cb_res_prefix_effective)"
  )
}

# CEPH 환경 설정 메뉴용 현재값 출력
_show_current_env_ceph_tiered() {
  local env_file auth_mode=""
  env_file=$(get_env_file_path)
  if auth_mode=$(_cb_contrabass_resolve_auth_mode); then
    :
  else
    auth_mode=""
  fi

  local -a _conn_vars=()
  if [[ -n "$auth_mode" ]]; then
    if [[ "$HAS_MAPFILE" == "true" ]]; then
      mapfile -t _conn_vars < <(_cb_contrabass_connection_vars "$auth_mode")
    else
      while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        _conn_vars+=("$line")
      done < <(_cb_contrabass_connection_vars "$auth_mode")
    fi
  fi

  local max_var_len=0 var _lbl
  for var in "${_conn_vars[@]}"; do
    [[ -z "$var" ]] && continue
    ((${#var} > max_var_len)) && max_var_len=${#var}
  done
  for _lbl in SOLUTION_VERSION_OKESTRO_CEPH SOLUTION_VERSION PROVIDER PREFIX; do
    ((${#_lbl} > max_var_len)) && max_var_len=${#_lbl}
  done

  (
    # shellcheck source=/dev/null
    source "$env_file" 2>&1 || true
    echo ""
    echo "✅ $(basename "$env_file") 파일이 존재합니다."
    echo "✅ 현재 설정된 CEPH (SDS+) 환경변수 정보를 출력합니다."
    echo ""
    echo "🔐 연결 및 인증"
    if [[ -z "$auth_mode" ]]; then
      echo "  ⚠️ 인증 방식이 설정되지 않아 연결 정보를 표시할 수 없습니다."
      : "${LIGHT_CYAN:=}" "${NC:=}"
      echo -e "     ${LIGHT_CYAN}연결/인증 설정에서 Cookie 또는 Token 방식을 선택하세요.${NC}"
    else
      for var in "${_conn_vars[@]}"; do
        _show_env_var_line "$max_var_len" "$var"
      done
      local _svp="${SOLUTION_VERSION_OKESTRO_CEPH:-}" _svg="${SOLUTION_VERSION:-}"
      if [[ -n "$_svp" && "$_svp" != v* ]]; then
        _svp="v${_svp}"
      fi
      if [[ -n "$_svg" && "$_svg" != v* ]]; then
        _svg="v${_svg}"
      fi
      _show_env_resource_name_line "$max_var_len" "SOLUTION_VERSION_OKESTRO_CEPH" "$_svp"
      _show_env_resource_name_line "$max_var_len" "SOLUTION_VERSION" "$_svg"
    fi
    echo ""
    echo "⚙️ 테스트 환경"
    local _pid="${CEPH_PROVIDER_ID:-}"
    local _pname="${CEPH_PROVIDER_NAME:-}"
    if [[ -n "$_pid" ]]; then
      _cb_echo_resource_line "PROVIDER" "$_pname" "$_pid" "  " "$max_var_len"
    else
      printf '  • %-*s : ' "$max_var_len" "PROVIDER"
      echo -e "${YELLOW}(not set)${NC}"
    fi
    _show_env_resource_name_line "$max_var_len" "PREFIX" "$(_cb_res_prefix_effective)"
  )
}

# 제품별 env.sh 현재 설정 요약 출력
show_current_env() {
  local product="$1"

  if [[ "$product" == "CONTRABASS" ]]; then
    _show_current_env_contrabass_tiered
    return 0
  fi

  if [[ "$product" == "CEPH (SDS+)" ]]; then
    _show_current_env_ceph_tiered
    return 0
  fi

  local env_file
  env_file=$(get_env_file_path)

  local temp_vars=()
  if [[ "$HAS_MAPFILE" == "true" ]]; then
    mapfile -t temp_vars < <(get_required_vars_for_product "$product")
  else
    while IFS= read -r line || [[ -n "$line" ]]; do
      [[ -z "$line" ]] && continue
      temp_vars+=("$line")
    done < <(get_required_vars_for_product "$product")
  fi

  local max_var_len=0
  for var in "${temp_vars[@]}"; do
    [[ -z "$var" ]] && continue
    [[ ${#var} -gt $max_var_len ]] && max_var_len=${#var}
  done

  (
    # shellcheck source=/dev/null
    source "$env_file" 2>&1 || true

    echo ""
    echo "✅ $(basename "$env_file") 파일이 존재합니다."
    echo "✅ 현재 설정되어 있는 $product 환경변수 정보를 출력합니다."
    echo ""

    for var in "${temp_vars[@]}"; do
      [[ -z "$var" ]] && continue
      _show_env_var_line "$max_var_len" "$var"
    done
  )
}

# env.sh 값을 위저드 입력 세션 ENV_VARS로 로드
load_current_values_to_vars() {
  local product="$1"

  local env_file
  env_file=$(get_env_file_path)

  local temp_env
  temp_env=$(mktemp)

  (
    source "$env_file" 2>/dev/null || true

    local required_vars=()
    if [[ "$HAS_MAPFILE" == "true" ]]; then
      mapfile -t required_vars < <(get_required_vars_for_product "$product")
    else
      while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        required_vars+=("$line")
      done < <(get_required_vars_for_product "$product")
    fi

    for var_name in "${required_vars[@]}"; do
      local var_value=""
      if [[ -n "${!var_name+x}" ]]; then
        var_value="${!var_name}"
      fi
      printf "%s=" "$var_name"
      printf "%s\n" "$var_value"
    done
  ) > "$temp_env"

  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" ]] && continue

    if [[ "$line" != *"="* ]]; then
      continue
    fi

    local key="${line%%=*}"
    local value="${line#*=}"

    if [[ -z "$key" || "$key" =~ [[:space:]] ]]; then
      continue
    fi

    if [[ ! "$key" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]]; then
      continue
    fi

    set_env_var "$key" "$value"
  done < "$temp_env"

  rm -f "$temp_env"
}

# 변수 저장 후 DOMAIN 파생·토큰 발급 처리
_input_env_after_var_saved() {
  local var="$1" product="$2" auth_mode="$3" tier1="$4" domain_auto_corrected="$5"
  if [[ "$var" == "DOMAIN" ]]; then
    _cb_after_contrabass_domain_saved "$product" "$domain_auto_corrected"
  fi
  if [[ "$var" == "PASSWORD_BASE64" && "$tier1" -eq 1 && "${auth_mode:-}" == "token" ]]; then
    _cb_contrabass_issue_tokens_after_password || return 1
  fi
  return 0
}

# 메뉴 [1] 연결/인증 입력 위저드 (인증 재선택·[b] 복귀 시 루프 재시작)
input_env_values() {
  local product="$1"

  init_env_vars
  local env_file
  env_file=$(get_env_file_path)

  while true; do
  local auth_mode=""
  local _prev_auth_mode="" _prev_domain="" _prev_access_token="" _prev_auth_cookie=""
  unset CB_TIER2_CLEARED
  local _tier1_product=0
  [[ "$product" == "CONTRABASS" || "$product" == "CEPH (SDS+)" ]] && _tier1_product=1
  if [[ $_tier1_product -eq 1 ]]; then
    # shellcheck source=/dev/null
    source "$env_file" 2>/dev/null || true
    _prev_auth_mode="${CONTRABASS_AUTH_MODE:-}"
    _prev_domain="${DOMAIN:-}"
    _prev_access_token="${ACCESS_TOKEN:-}"
    _prev_auth_cookie="${AUTH_COOKIE:-}"
    select_contrabass_auth_mode_menu || return $?
    auth_mode="${CONTRABASS_AUTH_MODE:-}"
  fi

  load_current_values_to_vars "$product"

  local vars=()
  if [[ $_tier1_product -eq 1 && -n "$auth_mode" ]]; then
    if [[ "$HAS_MAPFILE" == "true" ]]; then
      mapfile -t vars < <(_cb_contrabass_connection_vars "$auth_mode" 1)
    else
      while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        vars+=("$line")
      done < <(_cb_contrabass_connection_vars "$auth_mode" 1)
    fi
  else
    if [[ "$HAS_MAPFILE" == "true" ]]; then
      mapfile -t vars < <(get_required_vars_for_product "$product")
    else
      while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        vars+=("$line")
      done < <(get_required_vars_for_product "$product")
    fi
    local ordered_vars=()
    if [[ "$HAS_MAPFILE" == "true" ]]; then
      mapfile -t ordered_vars < <(_order_env_input_vars "${vars[@]}")
    else
      while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        ordered_vars+=("$line")
      done < <(_order_env_input_vars "${vars[@]}")
    fi
    vars=("${ordered_vars[@]}")
  fi
  if [[ ${#vars[@]} -eq 0 ]]; then
    echo "❌ 설정할 환경변수가 없습니다."
    return 1
  fi

  local i=0
  while [[ $i -lt ${#vars[@]} ]]; do
    local var="${vars[$i]}"
    local current_val=""

    current_val=$(get_env_var "$var")

    if [[ -z "${current_val}" ]]; then
      current_val="(not set)"
    else
      current_val=$(_cb_preview_env_var_value "$var" "$current_val")
    fi

    clear
    local progress_location
    progress_location=$(_cb_contrabass_input_screen_title progress "$auth_mode")
    print_header "$progress_location"
    _env_setup_product_line "$product" "$auth_mode" "연결/인증"
    echo ""
    echo ""
    echo "❯❯❯❯ API 호출에 사용할 연결 및 인증 정보를 설정합니다."
    echo ""
    echo ""
    echo "📊 진행률: [$((i+1))/${#vars[@]}]"
    echo ""
    ui_divider thin
    echo -e "📝 입력 중: ${BLUE}${var}${NC}"
    echo ""
    echo -e "   현재 값: ${PURPLE}${current_val}${NC}"
    ui_divider thin
    echo ""
    print_env_var_guide "$var"
    echo ""
    ui_divider thin
    echo ""

    if [[ $i -gt 0 ]]; then
      echo "✅ 완료된 항목:"
      for ((j=0; j<i; j++)); do
        local completed_var="${vars[$j]}"
        local completed_val=$(get_env_var "$completed_var")
        completed_val="$(_cb_preview_env_var_value "$completed_var" "$completed_val")"
        printf "   ✓ %-18s: " "$completed_var"
        echo -e "${PURPLE}${completed_val}${NC}"
      done
      echo ""
    fi

    if [[ $i -lt $((${#vars[@]} - 1)) ]]; then
      echo "⏳ 남은 항목 ($((${#vars[@]} - i - 1))개):"
      local remaining_list=""
      for ((j=i+1; j<${#vars[@]}; j++)); do
        remaining_list="${remaining_list}${vars[$j]}, "
      done
      remaining_list="${remaining_list%, }"
      echo "   $remaining_list"
      echo ""
    fi

    echo -e "💡 ${CYAN}[Enter]${NC}: 현재값 유지"
    echo -e "   ${CYAN}[입력]${NC}: 새값 변경"
    echo -e "   ${CYAN}[b]${NC}: 이전 항목으로"
    echo -e "   ${CYAN}[q]${NC}: 취소"
    echo ""

    echo -e -n "✏️  ${BLUE}${var}${NC} > "
    _cb_env_read_keep_item_line
    input="$_CB_ENV_ITEM_LINE"

    if [[ "$input" == "q" || "$input" == "Q" ]]; then
      echo ""
      echo "ℹ️ 입력을 취소하고 환경 설정 메뉴로 돌아갑니다."
      echo ""
      return 100
    elif [[ "$input" == "b" || "$input" == "B" ]]; then
      if [[ $i -eq 0 && $_tier1_product -eq 1 ]]; then
        continue 2
      elif [[ $i -gt 0 ]]; then
        ((i--))
      fi
    elif [[ -n "$input" ]]; then
      local domain_auto_corrected=0
      if [[ "$var" == "DOMAIN" && $_tier1_product -eq 1 ]]; then
        local normalized_domain
        normalized_domain=$(normalize_contrabass_domain_input "$input")
        if ! is_valid_contrabass_domain "$normalized_domain"; then
          echo ""
          echo -e "${YELLOW}⚠️ DOMAIN 형식이 올바르지 않습니다. (https:// 또는 http:// 로 시작)${NC}"
          echo ""
          sleep 2
          continue
        fi
        if [[ "$normalized_domain" != "$input" ]]; then
          domain_auto_corrected=1
        fi
        input="$normalized_domain"
      fi
      if [[ "$var" == "AUTH_COOKIE" && $_tier1_product -eq 1 ]] && ! is_valid_contrabass_auth_cookie "$input"; then
        echo ""
        echo -e "${YELLOW}⚠️ AUTH_COOKIE 형식이 올바르지 않습니다. (_oauth2_proxy= 로 시작)${NC}"
        echo ""
        sleep 2
        continue
      fi
      set_env_var "$var" "$input"
      write_single_var_to_env_file "$var"
      if ! _input_env_after_var_saved "$var" "$product" "$auth_mode" "$_tier1_product" "$domain_auto_corrected"; then
        continue
      fi
      ((i++))
    else
      local _eff_kept
      _eff_kept=$(get_env_var "$var")
      if [[ -z "$_eff_kept" ]] && _env_var_required_when_kept_empty "$product" "$auth_mode" "$var"; then
        echo ""
        echo -e "${YELLOW}⚠️ 필수 항목입니다. 값을 입력하거나 [b]로 이동하세요.${NC}"
        echo ""
        sleep 2
        continue
      fi
      if ! has_env_var "$var"; then
        set_env_var "$var" ""
      fi
      write_single_var_to_env_file "$var"
      if ! _input_env_after_var_saved "$var" "$product" "$auth_mode" "$_tier1_product" 0; then
        continue
      fi
      ((i++))
    fi
  done

  local vars_list_all="${vars[*]}"
  if [[ $_tier1_product -eq 1 && "${auth_mode:-}" == "token" ]]; then
    vars_list_all="${vars_list_all} ACCESS_TOKEN REFRESH_TOKEN"
  fi

  if ! update_common_env "$product" "$vars_list_all" 1; then
    return 1
  fi

  if [[ $_tier1_product -eq 1 && -n "$auth_mode" ]]; then
    if ! _cb_contrabass_finalize_connection_env \
        "$auth_mode" "$_prev_auth_mode" "$_prev_domain" \
        "$_prev_access_token" "$_prev_auth_cookie"; then
      return 1
    fi
    export CONTRABASS_AUTH_MODE="$auth_mode"
  fi

  confirm_env_values "$product" "${auth_mode:-}"
  confirm_result=$?

  if [[ $confirm_result -eq 98 ]]; then
    return 98
  fi
  if [[ $confirm_result -eq 99 ]]; then
    return 99
  fi

  _cb_capture_solution_version_after_connection "$product"

  break
  done
  return 0
}

# 지정 변수 목록을 env.sh에 일괄 반영
update_common_env() {
  local product="$1"
  local vars_list="$2"
  local quiet="${3:-0}"

  local env_file
  env_file=$(get_env_file_path)

  if [[ ! -f "$env_file" ]]; then
    echo "❌ 환경변수 파일을 찾을 수 없습니다: $env_file"
    echo "❌ 스크립트를 종료합니다."
    exit 1
  fi

  if [[ "$quiet" != "1" ]]; then
    echo "🔄 업데이트 중..."
  fi

  local vars_to_update=()
  if [[ -n "$vars_list" ]]; then
    for var_name in $vars_list; do
      vars_to_update+=("$var_name")
    done
  else
    for var_name in $(get_all_env_var_keys); do
      vars_to_update+=("$var_name")
    done
  fi

  if apply_contrabass_domain_derived_vars "$product"; then
    vars_to_update+=("BF_DOMAIN" "CEPH_DOMAIN")
  fi

  for var_name in "${vars_to_update[@]}"; do
    write_single_var_to_env_file "$var_name" || return 1
  done

  if [[ "$quiet" != "1" ]]; then
    echo "✅ $env_file 처리 완료"
    echo ""

    if [[ -n "$vars_list" ]]; then
      echo "📝 설정된 변수:"
      for var_name in $vars_list; do
        local var_value=$(get_env_var "$var_name")
        if [[ -n "$var_value" ]]; then
          echo "  $var_name: $var_value"
        fi
      done
    else
      echo "📝 설정된 변수:"
      for var_name in $(get_all_env_var_keys); do
        local var_value=$(get_env_var "$var_name")
        echo "  $var_name: $var_value"
      done
    fi
  fi

  return 0
}

# 연결/인증·테스트 환경 저장 확인 화면 루프
_confirm_contrabass_env_screen_loop() {
  local body_mode="$1"
  local section="$2"
  local auth_mode="$3"
  local product="${4:-CONTRABASS}"
  local complete_msg list_heading opt1 opt2 input_prompt retry_msg

  case "$body_mode" in
    connection)
      complete_msg="✅ 모든 변수 입력이 완료되었습니다."
      list_heading="📝 설정된 환경변수:"
      opt1="설정 저장"
      opt2="전체 재입력"
      input_prompt="Select > "
      retry_msg="ℹ️ 연결/인증 설정을 다시 시작합니다."
      ;;
    test_env)
      complete_msg="✅ 모든 테스트 환경 설정이 완료되었습니다."
      list_heading="📝 설정된 테스트 환경:"
      opt1="설정 저장"
      opt2="전체 재선택"
      input_prompt="Select > "
      retry_msg="ℹ️ 테스트 환경 선택을 다시 시작합니다."
      ;;
    *)
      return 1
      ;;
  esac

  local env_file
  env_file=$(get_env_file_path)

  while true; do
    clear
    print_header
    _env_setup_product_line "$product" "$auth_mode" "$section"
    echo ""
    echo "$complete_msg"
    echo ""
    if [[ "$body_mode" == "connection" && "${CB_TIER2_CLEARED:-}" == "1" ]]; then
      : "${YELLOW:=}" "${NC:=}"
      if [[ "$product" == "CEPH (SDS+)" ]]; then
        echo -e "${YELLOW}ℹ️  연결/인증 변경으로 테스트 환경(Provider) 설정이 초기화되었습니다.${NC}"
      else
        echo -e "${YELLOW}ℹ️  연결/인증 변경으로 테스트 환경(공급자·프로젝트·이미지) 설정이 초기화되었습니다.${NC}"
      fi
      echo "   [2] 테스트 환경 설정을 다시 실행하세요."
      echo ""
    fi
    echo "$list_heading"
    echo ""

    if [[ "$body_mode" == "connection" ]]; then
      _show_connection_env_summary "$product" "$auth_mode"
    elif [[ "$product" == "CEPH (SDS+)" ]]; then
      # shellcheck source=/dev/null
      source "$env_file" 2>/dev/null || true
      _cb_show_ceph_resource_summary "  "
    else
      # shellcheck source=/dev/null
      source "$env_file" 2>/dev/null || true
      _cb_show_contrabass_resource_summary volume 1 0 "  "
    fi

    echo ""
    echo -e "💡 ${CYAN}[1]${NC}: ${opt1}"
    echo -e "   ${CYAN}[2]${NC}: ${opt2}"
    echo ""
    echo -n "$input_prompt"
    read -r confirm_answer
    confirm_answer="${confirm_answer//$'\r'/}"
    confirm_answer="${confirm_answer//[[:space:]]/}"

    if [[ "$confirm_answer" == "1" ]]; then
      unset CB_TIER2_CLEARED
      return 0
    elif [[ "$confirm_answer" == "2" ]]; then
      echo ""
      echo "$retry_msg"
      echo ""
      sleep 1
      unset CB_TIER2_CLEARED
      return 98
    else
      _env_setup_menu_invalid "1, 2"
    fi
  done
}

# 연결/인증 입력 완료 확인 화면
confirm_env_values() {
  _confirm_contrabass_env_screen_loop connection "연결/인증" "${2:-}" "$1"
}

# CONTRABASS 테스트 환경 선택 완료 확인 화면
confirm_contrabass_test_env_values() {
  _confirm_contrabass_env_screen_loop test_env "테스트 환경" "${1:-${CONTRABASS_AUTH_MODE:-}}" CONTRABASS
}

# CEPH 테스트 환경 선택 완료 확인 화면
confirm_ceph_test_env_values() {
  _confirm_contrabass_env_screen_loop test_env "테스트 환경" "${1:-${CONTRABASS_AUTH_MODE:-}}" "CEPH (SDS+)"
}
