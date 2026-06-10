#!/usr/bin/env bash
# env_setup.sh - 환경변수 설정 공통 (multi-product)
# 새 제품 추가: get_required_vars_for_product, input_env_values, case "$var"

ENV_SETUP_SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
  ENV_SETUP_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
fi
[[ -z "$ENV_SETUP_SCRIPT_DIR" ]] && ENV_SETUP_SCRIPT_DIR="$(pwd)"

# Bash 3.x 호환: declare -A/mapfile 미지원 시 대체 로직 사용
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

# ENV_VARS 저장소 초기화
init_env_vars() {
  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    declare -gA ENV_VARS
  else
    ENV_VAR_NAMES=()
    ENV_VAR_VALUES=()
  fi
}

# ENV_VARS에 key=value 저장
set_env_var() {
  local key="$1"
  local value="$2"
  
  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    ENV_VARS[$key]="$value"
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

# ENV_VARS에서 key에 해당하는 값 반환
get_env_var() {
  local key="$1"
  
  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    echo "${ENV_VARS[$key]:-}"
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

# ENV_VARS에 key 존재 여부 반환
has_env_var() {
  local key="$1"
  
  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    [[ -n "${ENV_VARS[$key]+x}" ]]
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

# ENV_VARS에 저장된 모든 키 목록 반환
get_all_env_var_keys() {
  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    echo "${!ENV_VARS[@]}"
  else
    echo "${ENV_VAR_NAMES[@]}"
  fi
}

# env.sh 경로: PROJECT_ROOT > config 상위 > SCRIPT_DIR 순으로 탐색
get_env_file_path() {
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

# DOMAIN에서 베이스 URL 추출
# - https://host                  -> https://host/v1
# - https://host/v1               -> https://host/v1
# - https://host/v1/contrabass/...-> https://host/v1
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

# 포털 기본 주소 입력 시 기본 콘솔 경로를 자동 보정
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

# CONTRABASS DOMAIN 형식 검증 (http(s) + 베이스 추출 가능)
is_valid_contrabass_domain() {
  local d="$1"
  [[ -n "$(get_domain_base "$d")" ]]
  return $?
}

# CEPH_DOMAIN: 포털·베이스 URL → ${get_domain_base}/storage/ceph/api (CONTRABASS에서 DOMAIN 파생 시와 동일)
# 이미 …/storage/ceph/api 가 포함된 전체 API URL이면 앞뒤 슬래시만 정리해 그대로 반환
normalize_ceph_domain_input() {
  local d="$1"
  [[ -z "$d" ]] && { echo ""; return 1; }
  [[ "$d" == *[[:space:]]* ]] && { echo ""; return 1; }
  if [[ "$d" == *"/storage/ceph/api"* ]]; then
    echo "${d%/}"
    return 0
  fi
  local base
  base=$(get_domain_base "$d")
  [[ -z "$base" ]] && { echo ""; return 1; }
  echo "${base}/storage/ceph/api"
  return 0
}

# AUTH_COOKIE: CMP OAuth 프록시 쿠키(_oauth2_proxy=...) 권장
is_valid_contrabass_auth_cookie() {
  local c="$1"
  [[ -z "$c" ]] && return 1
  [[ "$c" == _oauth2_proxy=* ]] && return 0
  return 1
}

# token_cli.sh 경로 탐색 (공통 발급 경로 사용)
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

# Token 인증: USER_ID·PASSWORD_BASE64 입력 후 공통 token_cli.sh issue 호출
_cb_contrabass_issue_tokens_after_password() {
  local domain user pass env_file token_cli
  env_file=$(get_env_file_path)
  domain=$(get_env_var "DOMAIN")
  user=$(get_env_var "USER_ID")
  pass=$(get_env_var "PASSWORD_BASE64")
  if [[ -z "$domain" || -z "$user" || -z "$pass" ]]; then
    echo ""
    echo -e "${YELLOW}⚠️ DOMAIN, USER_ID, PASSWORD_BASE64가 모두 필요합니다.${NC}"
    return 1
  fi
  if [[ -z "$(get_domain_base "$domain")" ]]; then
    echo ""
    echo -e "${YELLOW}⚠️ DOMAIN에서 /v1/ 베이스 URL을 찾을 수 없습니다.${NC}"
    return 1
  fi
  token_cli=$(_cb_contrabass_get_token_cli_path)
  if [[ -z "$token_cli" || ! -f "$token_cli" ]]; then
    echo ""
    echo -e "${RED}❌ lib/token_cli.sh를 찾을 수 없습니다.${NC}"
    return 1
  fi
  echo ""
  echo "🔑 Bootfactory 토큰 발급 중..."
  if TOKEN_ENV_FILE="$env_file" TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-/dev/null}" bash "$token_cli" issue >/dev/null 2>&1; then
    # 발급 후 env.sh 기준으로 현재 셸 변수/ENV_VARS를 동기화
    source "$env_file" 2>/dev/null || true
    set_env_var "ACCESS_TOKEN" "${ACCESS_TOKEN:-}"
    set_env_var "REFRESH_TOKEN" "${REFRESH_TOKEN:-}"
    echo -e "${GREEN}✅ ACCESS_TOKEN · REFRESH_TOKEN이 config에 저장되었습니다.${NC}"
    echo ""
    sleep 1
    return 0
  fi
  echo ""
  echo -e "${RED}⚠️ 토큰 발급에 실패했습니다. USER_ID·PASSWORD_BASE64·네트워크를 확인하세요.${NC}"
  echo ""
  sleep 3
  return 1
}

# env 파일에서 단일 변수 upsert (첫 매칭만 갱신 옵션 지원)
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

# 단일 변수 env.sh 반영. USER_ID/PASSWORD_BASE64는 첫 매칭만 갱신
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

# CONTRABASS DOMAIN 파생값(BF_DOMAIN/CEPH_DOMAIN) 메모리 반영
apply_contrabass_domain_derived_vars() {
  local product="$1"
  [[ "$product" != "CONTRABASS" ]] && return 1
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

# DOMAIN 입력 시 BF_DOMAIN, CEPH_DOMAIN 자동 설정 (CONTRABASS 전용)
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

# 제품별 필수 환경변수 목록 반환 (한 줄에 하나씩)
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
    vars+=("CUSTOMER_VOLUME_TYPE_ID")
    vars+=("CUSTOMER_VOLUME_TYPE_NAME")
  elif [[ "$product" == "BF" || "$product" == "BootFactory API" ]]; then
    vars+=("BF_PROVIDER_ID")
    vars+=("BF_USER_USER_ID")
  elif [[ "$product" == "CEPH (SDS+)" ]]; then
    vars+=("CEPH_DOMAIN")
    vars+=("CEPH_PROVIDER_ID")
  fi
  
  printf '%s\n' "${vars[@]}"
}

# CONTRABASS_AUTH_MODE(cookie|token) 내부값 → 화면용 한 단어
_cb_contrabass_auth_kind() {
  case "${1:-}" in
    cookie) echo "Cookie" ;;
    token)  echo "Token" ;;
    *) echo "${1:-}" ;;
  esac
}

# input_env_values: print_header 인자·진행/완료 화면 제목 (auth_mode 없으면 기본 문구)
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

# [Enter]로 현재값 유지 시, 비어 있으면 진행 불가인 변수(제품·CONTRABASS 인증 모드)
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
      case "$var" in CEPH_DOMAIN|CEPH_PROVIDER_ID) return 0 ;; esac
      ;;
  esac
  return 1
}

# 변수별 입력 가이드 출력
print_env_var_guide() {
  local var="$1"
  case "$var" in
    "DOMAIN"|"BF_DOMAIN"|"CEPH_DOMAIN")
      echo "   ℹ️  ${var} 설정 가이드"
      echo "      • 웹 포털(콘솔)에 접속할 때 사용하는 도메인 주소를 입력"
      echo "      • 포털 기본 주소만 입력해도 자동 보정됨 (변수별 규칙 적용)"
      echo "      • 예시: https://tst.console.bf.okestro.cloud"
      ;;
    "PROJECT_ID")
      echo "   ℹ️  PROJECT_ID 설정 가이드"
      echo "      • 웹 포털 로그인 > CONTRABASS > 관리 > 프로젝트 > (필요 시) 생성"
      echo "      • 프로젝트 목록에서 생성한 프로젝트의 '프로젝트 ID' 값을 확인해 PROJECT_ID에 입력"
      ;;
    "BF_PROVIDER_ID")
      echo "   ℹ️  BF_PROVIDER_ID 조회 방법"
      echo "      • 솔루션 연결 관리 > contrabass > 공급자 선택 > ID값 복사"
      ;;
    "PROVIDER_ID")
      echo "   ℹ️  PROVIDER_ID 조회 방법"
      echo "      • 콘트라베이스 > 관리 > CONTRABASS 엔진 > 공급자 > ID 복사"
      ;;
    "CEPH_PROVIDER_ID")
      echo "   ℹ️  CEPH_PROVIDER_ID 조회 방법"
      echo "      • 웹 포털 로그인 > 해당 제품 화면 진입"
      echo "      • 개발자 도구(F12) > Network 탭 > API 호출 선택"
      echo "      • Headers 탭의 'X-Provider-Id' 값을 CEPH_PROVIDER_ID에 입력"
      ;;
    "IMAGE_ID")
      echo "   ℹ️  IMAGE_ID 설정 가이드:"
      echo "      • 웹 포털 로그인 > CONTRABASS > 기본 설정 > 이미지 메뉴로 이동"
      echo "      • 인스턴스 생성에 사용할 이미지를 업로드하고 이미지 항목을 생성"
      echo "      • 생성된 이미지 항목을 클릭해 상세 화면으로 이동"
      echo "      • 상세 화면의 'ID' 값을 확인하여 IMAGE_ID에 입력"
      ;;
    "CUSTOMER_VOLUME_TYPE_ID"|"CUSTOMER_VOLUME_TYPE_NAME")
      echo "   ℹ️  ${var} 설정 가이드 (선택)"
      echo "      • CONTRABASS 실행 시 [4/4] 볼륨 타입 단계에서 선택되면 env.sh에 반영됨"
      echo "      • 비우면 사전조건에서 만든 QA_VOLUME_TYPE_* 를 사용"
      ;;
    "USER_ID")
      echo "   ℹ️  USER_ID 설정 가이드:"
      echo "      • 웹 포털 로그인에 사용하는 사용자 ID를 그대로 입력"
      ;;
    "PASSWORD_BASE64")
      echo "   ℹ️  PASSWORD_BASE64 설정 가이드"
      echo "      • 웹 포털에서 개발자 도구(F12) 켠 후 로그인"
      echo "      • Network 탭에서 로그인 요청 또는 'issue' API 호출을 선택"
      echo "      • Payload 탭으로 이동해 인코딩된 비밀번호(password) 값을 확인"
      echo "      • 해당 password 값을 PASSWORD_BASE64에 입력"
      ;;
    "AUTH_COOKIE")
      echo "   ℹ️  AUTH_COOKIE 설정 가이드"
      echo "      • 웹 포털 로그인 후 개발자 도구(F12) 실행"
      echo "      • Network 탭에서 로그인 후 호출된 API 요청 중 하나를 선택"
      echo "      • Headers 탭의 Request Headers 영역에서 'Cookie' 항목 확인"
      echo "      • 전체 값이 _oauth2_proxy= 로 시작하는지 확인 후 그대로 입력 (형식 검증됨)"
      echo "      • 예시: _oauth2_proxy=X29hdXRoMl...(중략)..._De4HNTaj1RXfe3aZWk="
      ;;
    "ACCESS_TOKEN"|"REFRESH_TOKEN")
      echo "   ℹ️  ${var} 설정 가이드"
      echo "      • USER_ID와 PASSWORD_BASE64를 이용해 Bearer 토큰이 자동으로 발급·설정됨"
      echo "      • 또는 개발자 도구(F12) > Network 탭 > Cookie > \"accessToken=\" 제외하고 복사"
      ;;
    "BF_USER_USER_ID")
      echo "   ℹ️  BF_USER_USER_ID 설정 가이드"
      echo "      • 역할을 부여받을 사용자 계정 ID를 입력"
      ;;
    "CEPH_CLUSTER_ID")
      echo "   ℹ️  CEPH_CLUSTER_ID 설정 가이드"
      echo "      • Ceph 클러스터 ID를 입력"
      echo "      • 일반적으로 CEPH_PROVIDER_ID와 동일한 값일 수 있음"
      ;;
    *)
      ;;
  esac
}

# Contrabass: main.sh 환경 메뉴 직전 또는 input_env_values 내부에서 호출.
# export CONTRABASS_AUTH_MODE=cookie|token, 0 선택 시 unset 후 return 99
select_contrabass_auth_mode_menu() {
  while true; do
    clear
    print_header
    echo "📍 제품: CONTRABASS ｜ 인증 방식 선택"
    echo ""
    echo -e "  ${CYAN}[1]${NC} Cookie 기반 인증 (CMP)"
    echo -e "  ${CYAN}[2]${NC} Bearer Token 인증 (Bootfactory)"
    echo ""
    echo -e "  ${CYAN}[0]${NC} 이전 메뉴로 돌아가기"
    echo ""
    echo -n "Select > "
    read -r mode_choice
    mode_choice="${mode_choice//[[:space:]]/}"
    case "$mode_choice" in
      1)
        export CONTRABASS_AUTH_MODE="cookie"
        return 0
        ;;
      2)
        export CONTRABASS_AUTH_MODE="token"
        return 0
        ;;
      0)
        unset CONTRABASS_AUTH_MODE
        return 99
        ;;
      *)
        echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
        sleep 1
        ;;
    esac
  done
}

# 현재 env.sh에 설정된 환경변수 목록 출력
show_current_env() {
  local product="$1"
  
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

  # CONTRABASS + CONTRABASS_AUTH_MODE: input_env_values와 동일하게 인증 관련 변수만 필터
  if [[ "$product" == "CONTRABASS" && -n "${CONTRABASS_AUTH_MODE:-}" ]]; then
    local _cb_filt=()
    for var in "${temp_vars[@]}"; do
      [[ -z "$var" ]] && continue
      if [[ "$CONTRABASS_AUTH_MODE" == "cookie" && "$var" == "ACCESS_TOKEN" ]]; then
        continue
      fi
      if [[ "$CONTRABASS_AUTH_MODE" == "cookie" && "$var" == "PASSWORD_BASE64" ]]; then
        continue
      fi
      if [[ "$CONTRABASS_AUTH_MODE" == "token" && "$var" == "AUTH_COOKIE" ]]; then
        continue
      fi
      _cb_filt+=("$var")
    done
    temp_vars=("${_cb_filt[@]}")
  fi

  # 라벨(변수명) 최대 길이 → ':' 열 정렬
  local max_var_len=0
  for var in "${temp_vars[@]}"; do
    [[ -z "$var" ]] && continue
    [[ ${#var} -gt $max_var_len ]] && max_var_len=${#var}
  done
  
  (
    source "$env_file" 2>&1 || true
    
    echo ""
    echo "✅ $(basename "$env_file") 파일이 존재합니다."
    echo "📌 현재 설정되어 있는 $product 환경변수 정보를 출력합니다."
    echo ""
    
    for var in "${temp_vars[@]}"; do
      [[ -z "$var" ]] && continue
      # CONTRABASS: 리소스 ID 섹션 구분 (PROVIDER_ID 직전)
      if [[ "$product" == "CONTRABASS" && "$var" == "PROVIDER_ID" ]]; then
        echo "  ───────────────────────────"
      fi
      # CONTRABASS: 볼륨 타입(위저드) 구분 (CUSTOMER_* 직전)
      if [[ "$product" == "CONTRABASS" && "$var" == "CUSTOMER_VOLUME_TYPE_ID" ]]; then
        echo "  ───────────────────────────"
      fi
      local val="${!var}"
      
      if [[ -n "$val" ]]; then
        if [[ "$var" == "AUTH_COOKIE" || "$var" == "ACCESS_TOKEN" || "$var" == "REFRESH_TOKEN" ]]; then
          printf '  • %-*s : ' "$max_var_len" "$var"
          echo -e "${PURPLE}$(preview_secret "$val")${NC}"
        else
          printf '  • %-*s : ' "$max_var_len" "$var"
          echo -e "${PURPLE}${val}${NC}"
        fi
      else
        printf '  • %-*s : ' "$max_var_len" "$var"
        echo -e "${YELLOW}(not set)${NC}"
      fi
    done
    
    local has_cookie_or_token=false
    for var in "${temp_vars[@]}"; do
      if [[ "$var" == "AUTH_COOKIE" || "$var" == "ACCESS_TOKEN" || "$var" == "REFRESH_TOKEN" ]]; then
        has_cookie_or_token=true
        break
      fi
    done
    if [[ "$has_cookie_or_token" == true ]]; then
      echo ""
      echo "ℹ️  참고: AUTH_COOKIE/ACCESS_TOKEN/REFRESH_TOKEN 값은 앞 ${SECRET_PREVIEW_HEAD_LEN}자, 뒤 ${SECRET_PREVIEW_TAIL_LEN}자로 일부 표시됩니다."
    fi
  )
}

# env.sh 내용을 ENV_VARS에 로드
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

# 환경변수 입력 플로우 (인증 모드 선택 → 변수별 입력 → 확인)
input_env_values() {
  local product="$1"
  
  init_env_vars
  local env_file
  env_file=$(get_env_file_path)
  
  if [[ ! -f "$env_file" ]]; then
    clear
    print_header "환경변수 파일 오류"
    echo "📍 제품: $product ｜ 환경 설정"
    echo ""
    echo -e "${YELLOW}❌ 환경변수 파일이 존재하지 않습니다: $env_file${NC}"
    echo ""
    echo "💡 config/env.sh 파일을 생성한 뒤 다시 시도해주세요."
    echo ""
    read -r -p "Enter 키를 누르면 메뉴로 돌아갑니다. "
    return 100
  fi

  # CONTRABASS: main.sh에서 이미 CONTRABASS_AUTH_MODE가 있으면 재질문 생략.
  # 첫 변수에서 [b] → continue 2 시 unset 후 인증 모드부터 다시 (기존 동작 유지)
  while true; do
  local auth_mode=""
  if [[ "$product" == "CONTRABASS" ]]; then
    if [[ -n "${CONTRABASS_AUTH_MODE:-}" ]]; then
      auth_mode="$CONTRABASS_AUTH_MODE"
    else
      select_contrabass_auth_mode_menu || return $?
      auth_mode="$CONTRABASS_AUTH_MODE"
    fi
  fi
  
  clear
  load_current_values_to_vars "$product"
  
  clear
  print_header "환경변수 설정"
  if [[ "$product" == "CONTRABASS" && -n "$auth_mode" ]]; then
    echo "📍 제품: CONTRABASS ｜ 인증 방식: $(_cb_contrabass_auth_kind "$auth_mode") ｜ 환경 설정 (기본 입력)"
  else
    echo "📍 제품: $product ｜ 환경 설정 (기본 입력)"
  fi
  echo ""
  echo ""
  echo "❯❯❯❯ 선택한 제품에 대한 환경변수를 설정합니다"
  echo ""
  sleep 1.5
  
  local vars=()
  if [[ "$HAS_MAPFILE" == "true" ]]; then
    mapfile -t vars < <(get_required_vars_for_product "$product")
  else
    while IFS= read -r line || [[ -n "$line" ]]; do
      [[ -z "$line" ]] && continue
      vars+=("$line")
    done < <(get_required_vars_for_product "$product")
  fi
  
  if [[ "$product" == "CONTRABASS" && -n "$auth_mode" ]]; then
    local filtered_vars=()
    for var in "${vars[@]}"; do
      if [[ "$auth_mode" == "cookie" && "$var" == "ACCESS_TOKEN" ]]; then
        continue
      elif [[ "$auth_mode" == "cookie" && "$var" == "PASSWORD_BASE64" ]]; then
        continue
      elif [[ "$auth_mode" == "token" && "$var" == "AUTH_COOKIE" ]]; then
        continue
      elif [[ "$auth_mode" == "token" && "$var" == "ACCESS_TOKEN" ]]; then
        continue
      else
        filtered_vars+=("$var")
      fi
    done
    vars=("${filtered_vars[@]}")
  fi
  
  # CONTRABASS: PROVIDER_ID, PROJECT_ID, IMAGE_ID, CUSTOMER_VOLUME_TYPE_* 는 입력 플로우에서 제외 → main 위저드에서 설정
  if [[ "$product" == "CONTRABASS" ]]; then
    local filtered_vars=()
    for var in "${vars[@]}"; do
      if [[ "$var" == "PROVIDER_ID" || "$var" == "PROJECT_ID" || "$var" == "IMAGE_ID" || \
            "$var" == "CUSTOMER_VOLUME_TYPE_ID" || "$var" == "CUSTOMER_VOLUME_TYPE_NAME" ]]; then
        continue
      fi
      filtered_vars+=("$var")
    done
    vars=("${filtered_vars[@]}")
  fi
  
  local ordered_vars=()
  if [[ "$product" == "CONTRABASS" && "${auth_mode:-}" == "token" ]]; then
    for var in "${vars[@]}"; do
      [[ "$var" == "DOMAIN" ]] && ordered_vars+=("$var")
    done
    for var in "${vars[@]}"; do
      [[ "$var" == "USER_ID" ]] && ordered_vars+=("$var")
    done
    for var in "${vars[@]}"; do
      [[ "$var" == "PASSWORD_BASE64" ]] && ordered_vars+=("$var")
    done
    for var in "${vars[@]}"; do
      [[ "$var" != "DOMAIN" && "$var" != "USER_ID" && "$var" != "PASSWORD_BASE64" ]] && ordered_vars+=("$var")
    done
  else
    for var in "${vars[@]}"; do
      if [[ "$var" == "DOMAIN" || "$var" == "BF_DOMAIN" || "$var" == "CEPH_DOMAIN" ]]; then
        ordered_vars+=("$var")
        break
      fi
    done
    for var in "${vars[@]}"; do
      if [[ "$var" == "AUTH_COOKIE" || "$var" == "ACCESS_TOKEN" || "$var" == "REFRESH_TOKEN" || "$var" == "USER_ID" || "$var" == "PASSWORD_BASE64" ]]; then
        ordered_vars+=("$var")
      fi
    done
    for var in "${vars[@]}"; do
      if [[ "$var" != "DOMAIN" && "$var" != "BF_DOMAIN" && "$var" != "CEPH_DOMAIN" && "$var" != "AUTH_COOKIE" && "$var" != "ACCESS_TOKEN" && "$var" != "REFRESH_TOKEN" && "$var" != "USER_ID" && "$var" != "PASSWORD_BASE64" ]]; then
        ordered_vars+=("$var")
      fi
    done
  fi
  
  vars=("${ordered_vars[@]}")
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
    fi
    
    clear
    local progress_location
    progress_location=$(_cb_contrabass_input_screen_title progress "$auth_mode")
    print_header "$progress_location"
    if [[ "$product" == "CONTRABASS" && -n "$auth_mode" ]]; then
      echo "📍 제품: CONTRABASS ｜ 인증 방식: $(_cb_contrabass_auth_kind "$auth_mode") ｜ 환경 설정 (기본 입력)"
    else
      echo "📍 제품: $product ｜ 환경 설정 (기본 입력)"
    fi
    echo ""
    echo ""
    echo "❯❯❯❯ 선택한 제품에 대한 환경변수를 설정합니다"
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
        if [[ "$completed_var" == "AUTH_COOKIE" || "$completed_var" == "ACCESS_TOKEN" || "$completed_var" == "REFRESH_TOKEN" ]]; then
          completed_val="$(preview_secret "$completed_val")"
        elif [[ ${#completed_val} -gt 160 ]]; then
          completed_val="${completed_val:0:157}..."
        fi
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
    read -r input
    
    if [[ "$input" == "q" || "$input" == "Q" ]]; then
      echo "❌ 입력이 취소되었습니다."
      return 100
    elif [[ "$input" == "b" || "$input" == "B" ]]; then
      if [[ $i -eq 0 && "$product" == "CONTRABASS" ]]; then
        unset CONTRABASS_AUTH_MODE
        continue 2
      elif [[ $i -gt 0 ]]; then
        ((i--))
      fi
    elif [[ -n "$input" ]]; then
      if [[ "$var" == "DOMAIN" && "$product" == "CONTRABASS" ]]; then
        local normalized_domain
        normalized_domain=$(normalize_contrabass_domain_input "$input")
        if ! is_valid_contrabass_domain "$normalized_domain"; then
          echo ""
          echo -e "${YELLOW}⚠️ DOMAIN 형식이 올바르지 않습니다.${NC}"
          echo "   • https:// 또는 http:// 로 시작해야 합니다."
          echo "   • 예: https://tst.console.bf.okestro.cloud"
          echo "   • DOMAIN 설정 가이드를 확인하세요."
          echo ""
          sleep 2
          continue
        fi
        if [[ "$normalized_domain" != "$input" ]]; then
          echo ""
          echo "   ℹ️  ${var} 자동 보정: ${normalized_domain}"
          echo ""
        fi
        input="$normalized_domain"
      elif [[ "$var" == "CEPH_DOMAIN" && "$product" == "CEPH (SDS+)" ]]; then
        local normalized_domain
        normalized_domain=$(normalize_ceph_domain_input "$input")
        if [[ -z "$normalized_domain" ]]; then
          echo ""
          echo -e "${YELLOW}⚠️ DOMAIN 형식이 올바르지 않습니다.${NC}"
          echo "   • https:// 또는 http:// 로 시작해야 합니다."
          echo "   • 예: https://tst.console.bf.okestro.cloud"
          echo "   • DOMAIN 설정 가이드를 확인하세요."
          echo ""
          sleep 2
          continue
        fi
        if [[ "$normalized_domain" != "$input" ]]; then
          echo ""
          echo "   ℹ️  ${var} 자동 보정: ${normalized_domain}"
          echo ""
        fi
        input="$normalized_domain"
      fi
      if [[ "$var" == "AUTH_COOKIE" && "$product" == "CONTRABASS" ]] && ! is_valid_contrabass_auth_cookie "$input"; then
        echo ""
        echo -e "${YELLOW}⚠️ AUTH_COOKIE 형식이 올바르지 않습니다.${NC}"
        echo "   • Cookie 문자열은 _oauth2_proxy= 로 시작해야 합니다."
        echo ""
        sleep 2
        continue
      fi
      set_env_var "$var" "$input"
      write_single_var_to_env_file "$var"
      if [[ "$var" == "DOMAIN" && "$product" == "CONTRABASS" ]]; then
        if apply_domain_derived_to_env_file "$product"; then
          local base
          base=$(get_domain_base "$(get_env_var "DOMAIN")")
          echo ""
          echo "   ℹ️  같은 베이스로 BF_DOMAIN, CEPH_DOMAIN 자동 저장됨 (config/env.sh)"
          echo "      • BF_DOMAIN: ${base}/bootfactory"
          echo "      • CEPH_DOMAIN: ${base}/storage/ceph/api"
          echo ""
        fi
      fi
      if [[ "$var" == "PASSWORD_BASE64" && "$product" == "CONTRABASS" && "${auth_mode:-}" == "token" ]]; then
        if ! _cb_contrabass_issue_tokens_after_password; then
          continue
        fi
      fi
      ((i++))
    else
      # [Enter] 현재값 유지 — (not set)·빈 값인데 필수 항목이면 다음 단계로 넘어가지 않음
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
      if [[ "$var" == "DOMAIN" && "$product" == "CONTRABASS" ]]; then
        if apply_domain_derived_to_env_file "$product"; then
          local base
          base=$(get_domain_base "$(get_env_var "DOMAIN")")
          echo ""
          echo "   ℹ️  같은 베이스로 BF_DOMAIN, CEPH_DOMAIN 자동 저장됨 (config/env.sh)"
          echo "      • BF_DOMAIN: ${base}/bootfactory"
          echo "      • CEPH_DOMAIN: ${base}/storage/ceph/api"
          echo ""
        fi
      fi
      if [[ "$var" == "PASSWORD_BASE64" && "$product" == "CONTRABASS" && "${auth_mode:-}" == "token" ]]; then
        if ! _cb_contrabass_issue_tokens_after_password; then
          continue
        fi
      fi
      ((i++))
    fi
  done
  
  clear
  local complete_location
  complete_location=$(_cb_contrabass_input_screen_title complete "$auth_mode")
  print_header "$complete_location"
  if [[ "$product" == "CONTRABASS" && -n "$auth_mode" ]]; then
    echo "📍 제품: CONTRABASS ｜ 인증 방식: $(_cb_contrabass_auth_kind "$auth_mode") ｜ 환경 설정 (기본 입력)"
  else
    echo "📍 제품: $product ｜ 환경 설정 (기본 입력)"
  fi
  echo ""
  echo "✅ 모든 변수 입력 완료"
  echo ""
  
  local vars_list_all="${vars[*]}"
  if apply_contrabass_domain_derived_vars "$product"; then
    vars_list_all="${vars_list_all} BF_DOMAIN CEPH_DOMAIN"
    echo "ℹ️  DOMAIN 기준으로 BF_DOMAIN, CEPH_DOMAIN을 자동 설정했습니다. (필요 시 config/env.sh에서 수정 가능)"
    echo ""
  fi
  if [[ "$product" == "CONTRABASS" && "${auth_mode:-}" == "token" ]]; then
    vars_list_all="${vars_list_all} ACCESS_TOKEN REFRESH_TOKEN"
  fi
  
  if ! update_common_env "$product" "$vars_list_all"; then
    return 1
  fi
  
  # 확인 화면: 입력한 변수 + Token 모드 시 자동 발급된 ACCESS_TOKEN/REFRESH_TOKEN (BF_DOMAIN/CEPH_DOMAIN은 DOMAIN 파생이라 생략 가능)
  local vars_list_display="${vars[*]}"
  if [[ "$product" == "CONTRABASS" && "${auth_mode:-}" == "token" ]]; then
    vars_list_display="${vars_list_display} ACCESS_TOKEN REFRESH_TOKEN"
  fi
  
  confirm_env_values "$product" "$vars_list_display" "${auth_mode:-}"
  confirm_result=$?
  
  if [[ $confirm_result -eq 98 ]]; then
    return 98
  fi
  if [[ $confirm_result -eq 99 ]]; then
    return 99
  fi
  
  break
  done
  return 0
}

# vars_list에 있는 변수들을 env.sh에 반영
update_common_env() {
  local product="$1"
  local vars_list="$2"
  
  local env_file
  env_file=$(get_env_file_path)
  
  if [[ ! -f "$env_file" ]]; then
    echo "❌ 환경변수 파일을 찾을 수 없습니다: $env_file"
    echo "❌ 스크립트를 종료합니다."
    exit 1
  fi
  
  echo "🔄 업데이트 중..."

  local   vars_to_update=()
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
  
  return 0
}

# 설정된 환경변수 확인 후 저장/재입력 선택
confirm_env_values() {
  local product="$1"
  local vars_list="$2"
  local auth_mode="${3:-}"
  
  while true; do
    clear
    print_header
    if [[ "$product" == "CONTRABASS" && -n "$auth_mode" ]]; then
      echo "📍 제품: $product ｜ 인증 방식: $(_cb_contrabass_auth_kind "$auth_mode") ｜ 환경 설정 (기본 입력)"
    else
      echo "📍 제품: $product ｜ 환경 설정 (기본 입력)"
    fi
    echo ""
    echo "✅ 모든 변수 입력이 완료되었습니다."
    echo ""
    echo "📝 설정된 환경변수:"
    echo ""
    
    if [[ -n "$vars_list" ]]; then
      for var_name in $vars_list; do
        local var_value=$(get_env_var "$var_name")
        if [[ -n "$var_value" ]]; then
          local val="$var_value"
          if [[ "$var_name" == "AUTH_COOKIE" || "$var_name" == "ACCESS_TOKEN" || "$var_name" == "REFRESH_TOKEN" ]]; then
            echo -e "  • $var_name: ${PURPLE}$(preview_secret "$val")${NC}"
          else
            echo -e "  • $var_name: ${PURPLE}${val}${NC}"
          fi
        fi
      done
    else
      for var_name in $(get_all_env_var_keys); do
        local var_value=$(get_env_var "$var_name")
        echo -e "  $var_name: ${PURPLE}${var_value}${NC}"
      done
    fi
    
    echo ""
    echo "💡 [1]: 설정 저장"
    echo "   [2]: 전체 재입력"
    echo ""
    echo -n "✨ 설정을 저장하시겠습니까? > "
    read -r confirm_answer
    
    if [[ "$confirm_answer" == "1" ]]; then
      return 0
    elif [[ "$confirm_answer" == "2" ]]; then
      echo ""
      echo "ℹ️ 환경 설정을 다시 시작합니다."
      echo ""
      sleep 1
      return 98
    else
      echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
      sleep 1
    fi
  done
}
