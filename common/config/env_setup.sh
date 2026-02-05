#!/usr/bin/env bash
# =============================================================================
# CONTRABASS 3.0.4 AUTOMATION - 환경변수 설정 및 업데이트 스크립트
# =============================================================================
# 이 스크립트는 환경변수 설정 및 업데이트를 수행합니다.
# =============================================================================

# 이 스크립트가 위치한 디렉터리(common/config) → 프로젝트 루트 기준으로 env.sh 경로 고정
# (cb_main.sh 등이 SCRIPT_DIR을 덮어써도 항상 프로젝트 루트/common/env.sh 사용)
ENV_SETUP_SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
  ENV_SETUP_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
fi
[[ -z "$ENV_SETUP_SCRIPT_DIR" ]] && ENV_SETUP_SCRIPT_DIR="$(pwd)"

# =============================================================================
# Bash 버전 및 기능 지원 확인
# =============================================================================
# Associative array 지원 확인
if declare -A _test_assoc 2>/dev/null; then
  HAS_ASSOC_ARRAY=true
  unset _test_assoc
else
  HAS_ASSOC_ARRAY=false
fi

# mapfile 지원 확인
if mapfile -t _test_map < <(echo "test") 2>/dev/null; then
  HAS_MAPFILE=true
  unset _test_map
else
  HAS_MAPFILE=false
fi

# 색상 정의 (common_ui.sh에서 가져올 수 있으면 가져오기)
if [[ -z "${BLUE:-}" ]]; then
  BLUE='\033[0;34m'
  CYAN='\033[0;36m'
  YELLOW='\033[1;33m'
  RED='\033[0;31m'
  GREEN='\033[0;32m'
  NC='\033[0m' # No Color
fi

get_var_icon() {
  echo "•"
}

# =============================================================================
# ENV_VARS 저장소 초기화 (하위 버전 bash 호환)
# =============================================================================
init_env_vars() {
  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    # 전역 스코프로 생성해야 입력 값이 유지됨 (bash 4+)
    declare -gA ENV_VARS
  else
    # 하위 버전 bash: 일반 배열 두 개 사용
    ENV_VAR_NAMES=()
    ENV_VAR_VALUES=()
  fi
}

# =============================================================================
# ENV_VARS 값 설정 (하위 버전 bash 호환)
# =============================================================================
set_env_var() {
  local key="$1"
  local value="$2"
  
  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    ENV_VARS[$key]="$value"
  else
    # 하위 버전 bash: 배열에서 찾아서 업데이트 또는 추가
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

# =============================================================================
# ENV_VARS 값 가져오기 (하위 버전 bash 호환)
# =============================================================================
get_env_var() {
  local key="$1"
  
  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    echo "${ENV_VARS[$key]:-}"
  else
    # 하위 버전 bash: 배열에서 찾기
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

# =============================================================================
# ENV_VARS 키 존재 확인 (하위 버전 bash 호환)
# =============================================================================
has_env_var() {
  local key="$1"
  
  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    [[ -n "${ENV_VARS[$key]+x}" ]]
    return $?
  else
    # 하위 버전 bash: 배열에서 찾기
    for name in "${ENV_VAR_NAMES[@]}"; do
      if [[ "$name" == "$key" ]]; then
        return 0
      fi
    done
    return 1
  fi
}

# =============================================================================
# ENV_VARS 모든 키 가져오기 (하위 버전 bash 호환)
# =============================================================================
get_all_env_var_keys() {
  if [[ "$HAS_ASSOC_ARRAY" == "true" ]]; then
    echo "${!ENV_VARS[@]}"
  else
    # 하위 버전 bash: 배열에서 모든 키 반환
    echo "${ENV_VAR_NAMES[@]}"
  fi
}

get_env_file_path() {
  # env.sh는 항상 프로젝트 루트의 common/env.sh (ENV_SETUP_SCRIPT_DIR = common/config 기준)
  # SCRIPT_DIR은 cb_main.sh 등에서 contrabass_3.0.4로 덮어써질 수 있으므로 사용하지 않음
  if [[ -n "${ENV_SETUP_SCRIPT_DIR:-}" ]]; then
    local project_root
    project_root="$(dirname "$(dirname "$ENV_SETUP_SCRIPT_DIR")")"
    if [[ -n "$project_root" ]]; then
      echo "$project_root/common/env.sh"
      return
    fi
  fi
  if [[ -n "${SCRIPT_DIR:-}" ]]; then
    echo "$SCRIPT_DIR/common/env.sh"
  else
    echo "./common/env.sh"
  fi
}

# =============================================================================
# DOMAIN에서 베이스 URL 추출 (같은 베이스 가정: /v1 까지)
# 예: https://tst.console.bf.okestro.cloud/v1/contrabass/admin → https://tst.console.bf.okestro.cloud/v1
# =============================================================================
get_domain_base() {
  local domain="$1"
  if [[ -n "$domain" && "$domain" == *"/v1/"* ]]; then
    echo "${domain%%/v1/*}/v1"
  else
    echo ""
  fi
}

# =============================================================================
# 단일 변수를 env.sh에 즉시 반영 (한 항목 입력할 때마다 호출)
# USER_ID, PASSWORD_BASE64는 인증 섹션(첫 번째 등장)만 갱신 (BF 섹션 등 중복 줄 무시)
# =============================================================================
write_single_var_to_env_file() {
  local var_name="$1"
  local env_file
  env_file=$(get_env_file_path)
  [[ ! -f "$env_file" ]] && return 1
  local var_value
  var_value=$(get_env_var "$var_name")
  local tmpf
  tmpf=$(mktemp)
  local first_done=0
  # USER_ID, PASSWORD_BASE64는 첫 번째 매칭만 교체 (인증 섹션만 반영)
  if [[ "$var_name" == "USER_ID" || "$var_name" == "PASSWORD_BASE64" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      if [[ $first_done -eq 0 ]] && { [[ "$line" == export*${var_name}=* ]] || [[ "$line" == "export ${var_name}="* ]]; }; then
        printf 'export %s="%s"\n' "$var_name" "$var_value"
        first_done=1
      else
        echo "$line"
      fi
    done < "$env_file" > "$tmpf"
  else
    while IFS= read -r line || [[ -n "$line" ]]; do
      if [[ "$line" == export*${var_name}=* ]] || [[ "$line" == "export ${var_name}="* ]]; then
        printf 'export %s="%s"\n' "$var_name" "$var_value"
      else
        echo "$line"
      fi
    done < "$env_file" > "$tmpf"
  fi
  if ! mv "$tmpf" "$env_file" 2>/dev/null; then
    rm -f "$tmpf"
    return 1
  fi
  return 0
}

# =============================================================================
# DOMAIN 기준으로 BF_DOMAIN, CEPH_DOMAIN을 env.sh에 즉시 반영 (CONTRABASS, DOMAIN 입력 직후 호출)
# 베이스(예: https://tst.console.bf.okestro.cloud/v1)는 동일, 뒤에만 /bootfactory, /storage/ceph/api 로 설정
# =============================================================================
apply_domain_derived_to_env_file() {
  local product="$1"
  [[ "$product" != "CONTRABASS" ]] && return 0
  local env_file
  env_file=$(get_env_file_path)
  [[ ! -f "$env_file" ]] && return 1
  local domain_val
  domain_val=$(get_env_var "DOMAIN")
  [[ -z "$domain_val" ]] && return 0
  local base
  base=$(get_domain_base "$domain_val")
  [[ -z "$base" ]] && return 0
  set_env_var "BF_DOMAIN" "${base}/bootfactory"
  set_env_var "CEPH_DOMAIN" "${base}/storage/ceph/api"
  local bf_val="${base}/bootfactory"
  local ceph_val="${base}/storage/ceph/api"
  local tmpf
  tmpf=$(mktemp)
  local domain_line_count=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == export*BF_DOMAIN=* ]] || [[ "$line" == "export BF_DOMAIN="* ]]; then
      printf 'export BF_DOMAIN="%s"\n' "$bf_val"
    elif [[ "$line" == export*CEPH_DOMAIN=* ]] || [[ "$line" == "export CEPH_DOMAIN="* ]]; then
      printf 'export CEPH_DOMAIN="%s"\n' "$ceph_val"
    elif [[ "$line" =~ ^export[[:space:]]+DOMAIN= ]]; then
      # 첫 번째 DOMAIN은 그대로, 두/세 번째는 BF_DOMAIN/CEPH_DOMAIN으로 치환 (과거 형식 호환)
      if [[ $domain_line_count -eq 0 ]]; then
        echo "$line"
        ((domain_line_count++)) || true
      elif [[ $domain_line_count -eq 1 ]]; then
        printf 'export BF_DOMAIN="%s"\n' "$bf_val"
        ((domain_line_count++)) || true
      else
        printf 'export CEPH_DOMAIN="%s"\n' "$ceph_val"
        ((domain_line_count++)) || true
      fi
    else
      echo "$line"
    fi
  done < "$env_file" > "$tmpf"
  if ! mv "$tmpf" "$env_file" 2>/dev/null; then
    rm -f "$tmpf"
    return 1
  fi
  return 0
}

# =============================================================================
# 제품별 필요한 변수 목록 반환
# =============================================================================
get_required_vars_for_product() {
  local product="$1"
  
  local vars=()
  
  if [[ "$product" == "CONTRABASS" ]]; then
    vars+=("DOMAIN")
    vars+=("COOKIE_HEADER")
    vars+=("ACCESS_TOKEN")
    vars+=("USER_ID")
    vars+=("PASSWORD_BASE64")
    # PROVIDER_ID, PROJECT_ID, IMAGE_ID는 4) 공급자/프로젝트/이미지 설정에서 설정
  elif [[ "$product" == "BF" ]]; then
    # BF_DOMAIN은 CONTRABASS DOMAIN 입력 시 자동 설정됨 (common/env.sh에서 수동 수정 가능)
    vars+=("BF_PROVIDER_ID")
    vars+=("BF_USER_USER_ID")
  elif [[ "$product" == "Ceph" ]]; then
    # CEPH_DOMAIN은 CONTRABASS DOMAIN 입력 시 자동 설정됨
    # CEPH_PROVIDER_ID, CEPH_CLUSTER_ID는 Ceph 테스트 실행 시 공급자 선택에서 설정됨 (env 설정에서 입력받지 않음)
    :
  fi
  
  printf '%s\n' "${vars[@]}"
}

# =============================================================================
# 현재 환경변수 출력
# =============================================================================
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
  
  (
    source "$env_file" 2>&1 || true
    
    echo ""
    echo "✅ $(basename "$env_file") 파일이 존재합니다."
    echo "📌 현재 설정되어 있는 $product 환경변수 정보를 출력합니다."
    echo ""
    
    for var in "${temp_vars[@]}"; do
      local val="${!var}"
      local icon_char
      icon_char=$(get_var_icon "$var")
      
      if [[ -n "$val" ]]; then
        if [[ ("$var" == "COOKIE_HEADER" || "$var" == "ACCESS_TOKEN" || "$var" == "REFRESH_TOKEN") && ${#val} -gt 70 ]]; then
          echo "  $icon_char $var: ${val:0:25}.......${val: -25}"
        else
          echo "  $icon_char $var: $val"
        fi
      else
        echo "  $icon_char $var: (not set)"
      fi
    done
    
    # COOKIE/TOKEN 참고 문구
    local has_cookie_or_token=false
    for var in "${temp_vars[@]}"; do
      if [[ "$var" == "COOKIE_HEADER" || "$var" == "ACCESS_TOKEN" || "$var" == "REFRESH_TOKEN" ]]; then
        has_cookie_or_token=true
        break
      fi
    done
    if [[ "$has_cookie_or_token" == true ]]; then
      echo ""
      echo "ℹ️  참고: COOKIE_HEADER/ACCESS_TOKEN/REFRESH_TOKEN 값은 앞 25자, 뒤 25자로 일부 표시됩니다."
    fi
  )
}

# =============================================================================
# 현재 환경변수를 ENV_VARS에 로드
# =============================================================================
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
  
  # 파일에서 읽어서 ENV_VARS에 저장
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

# =============================================================================
# 환경변수 입력 모드
# =============================================================================
input_env_values() {
  local product="$1"
  
  # ENV_VARS 초기화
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
    echo "💡 common/env.sh 파일을 생성한 뒤 다시 시도해주세요."
    echo ""
    read -r -p "Enter 키를 누르면 메뉴로 돌아갑니다. "
    return 100
  fi
  
  # CONTRABASS인 경우 먼저 인증 모드 선택
  local auth_mode=""
  if [[ "$product" == "CONTRABASS" ]]; then
    while true; do
      clear
      print_header "인증 모드 선택"
      echo "📍 제품: $product ｜ 환경 설정"
      echo ""
      echo "인증 방식을 선택해주세요:"
      echo ""
      echo "  1) COOKIE HEADER 모드"
      echo "  2) ACCESS_TOKEN 모드"
      echo "  0) 이전항목으로 돌아가기"
      echo ""
      echo -e -n "✨ ${CYAN}선택 (1/2/0):${NC} "
      read -r mode_choice
      mode_choice="${mode_choice//[[:space:]]/}"
      case "$mode_choice" in
        1)
          auth_mode="COOKIE_HEADER"
          break
          ;;
        2)
          auth_mode="ACCESS_TOKEN"
          break
          ;;
        0)
          return 99
          ;;
        *)
          echo -e "${RED}⚠️ 잘못된 입력입니다. 1, 2, 0 중 하나를 입력해주세요.${NC}"
          sleep 1.5
          ;;
      esac
    done
  fi
  
  clear
  local location_text="환경변수 설정"
  if [[ -n "$auth_mode" ]]; then
    if [[ "$auth_mode" == "COOKIE_HEADER" ]]; then
      location_text="COOKIE_HEADER 인증모드"
    elif [[ "$auth_mode" == "ACCESS_TOKEN" ]]; then
      location_text="ACCESS_TOKEN 인증모드"
    fi
  fi
  print_header "$location_text"
  echo "📍 제품: $product ｜ 환경 설정"
  if [[ -n "$auth_mode" ]]; then
    echo "🔐 인증 모드: $auth_mode"
  fi
  echo ""
  
  # 파일이 있으면 기존 값 표시
  show_current_env "$product"
  
  echo ""
  echo "💡 [1]: 새로운 설정 적용"
  echo "   [2]: 기존 설정 유지"
  echo "   [0]: 이전항목으로 돌아가기"
  echo ""
  
  while true; do
    echo -e -n "✨ ${CYAN}새로운 설정을 적용하시겠습니까? (1/2/0):${NC} "
    read -r answer
    
    if [[ "$answer" == "0" ]]; then
      return 99
    elif [[ "$answer" == "1" ]]; then
      break
    elif [[ "$answer" == "2" ]]; then
      load_current_values_to_vars "$product"
      
      local required_vars=()
      if [[ "$HAS_MAPFILE" == "true" ]]; then
        mapfile -t required_vars < <(get_required_vars_for_product "$product")
      else
        while IFS= read -r line || [[ -n "$line" ]]; do
          [[ -z "$line" ]] && continue
          required_vars+=("$line")
        done < <(get_required_vars_for_product "$product")
      fi
      local vars_list="${required_vars[*]}"
      
      confirm_env_values "$product" "$vars_list"
      confirm_result=$?
      
      if [[ $confirm_result -eq 98 ]]; then
        return 98
      fi
      
      return 97
    else
      echo -e "${RED}⚠️ 잘못된 입력입니다. 1, 2, 0 중 하나를 입력해주세요.${NC}"
      sleep 1.5
      printf "\r\033[K"
    fi
  done
  
  load_current_values_to_vars "$product"
  
  # 입력 모드로 전환
  clear
  print_header "환경변수 설정"
  echo "📍 제품: $product ｜ 환경 설정"
  if [[ -n "$auth_mode" ]]; then
    echo "🔐 인증 모드: $auth_mode"
  fi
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
  
  # CONTRABASS인 경우 선택한 모드에 따라 변수 필터링
  if [[ "$product" == "CONTRABASS" && -n "$auth_mode" ]]; then
    local filtered_vars=()
    for var in "${vars[@]}"; do
      if [[ "$auth_mode" == "COOKIE_HEADER" && "$var" == "ACCESS_TOKEN" ]]; then
        continue
      elif [[ "$auth_mode" == "ACCESS_TOKEN" && "$var" == "COOKIE_HEADER" ]]; then
        continue
      else
        filtered_vars+=("$var")
      fi
    done
    vars=("${filtered_vars[@]}")
  fi
  
  # 입력 순서 조정: DOMAIN과 인증 정보를 먼저
  local ordered_vars=()
  
  # DOMAIN 먼저
  for var in "${vars[@]}"; do
    if [[ "$var" == "DOMAIN" || "$var" == "BF_DOMAIN" || "$var" == "CEPH_DOMAIN" ]]; then
      ordered_vars+=("$var")
      break
    fi
  done
  
  # 인증 정보 다음
  for var in "${vars[@]}"; do
    if [[ "$var" == "COOKIE_HEADER" || "$var" == "ACCESS_TOKEN" || "$var" == "REFRESH_TOKEN" || "$var" == "USER_ID" || "$var" == "PASSWORD_BASE64" ]]; then
      ordered_vars+=("$var")
    fi
  done
  
  # 나머지 변수들
  for var in "${vars[@]}"; do
    if [[ "$var" != "DOMAIN" && "$var" != "BF_DOMAIN" && "$var" != "CEPH_DOMAIN" && "$var" != "COOKIE_HEADER" && "$var" != "ACCESS_TOKEN" && "$var" != "REFRESH_TOKEN" && "$var" != "USER_ID" && "$var" != "PASSWORD_BASE64" ]]; then
      ordered_vars+=("$var")
    fi
  done
  
  vars=("${ordered_vars[@]}")
  
  # vars 배열이 비어있으면 에러
  if [[ ${#vars[@]} -eq 0 ]]; then
    echo "❌ 설정할 환경변수가 없습니다."
    return 1
  fi
  
  # 각 변수 입력 (확인 화면에서 [0] 이전항목 시 마지막 변수 입력 화면으로 복귀하기 위해 외부 루프)
  local i=0
  while true; do
  while [[ $i -lt ${#vars[@]} ]]; do
    local var="${vars[$i]}"
    local current_val=""
    
    current_val=$(get_env_var "$var")
    
    if [[ -z "${current_val}" ]]; then
      current_val="(not set)"
    fi
    
    # 진행 상황 표시
    clear
    # Location 설정
    local progress_location="환경변수 입력"
    if [[ -n "$auth_mode" ]]; then
      if [[ "$auth_mode" == "COOKIE_HEADER" ]]; then
        progress_location="COOKIE_HEADER 인증모드"
      elif [[ "$auth_mode" == "ACCESS_TOKEN" ]]; then
        progress_location="ACCESS_TOKEN 인증모드"
      fi
    fi
    print_header "$progress_location"
    echo "📍 제품: $product ｜ 환경 설정"
    if [[ -n "$auth_mode" ]]; then
      echo "🔐 인증 모드: $auth_mode"
    fi
    echo ""
    echo "❯❯❯❯ 선택한 제품에 대한 환경변수를 설정합니다"
    echo ""
    echo ""
    echo "📊 진행률: [$((i+1))/${#vars[@]}]"
    echo ""
    
    # 현재 입력할 항목 강조
    echo "-----------------------------------------------------------------------------------"
    echo -e "📝 입력 중: ${BLUE}${var}${NC}"
    echo ""
    echo "   현재 값: $current_val"
    echo "-----------------------------------------------------------------------------------"
    echo ""
    # 환경변수별 가이드 출력
    case "$var" in
      "DOMAIN"|"BF_DOMAIN"|"CEPH_DOMAIN")
        echo "   ℹ️  ${var} 설정 가이드"
        echo "      • 웹 포털(콘솔)에 접속할 때 사용하는 도메인 주소를 입력"
        echo "      • 예시: https://tst.console.bf.okestro.cloud/v1/contrabass/admin"
        echo "      • 예시: https://tst.console.bf.okestro.cloud/v1/bootfactory"
        echo "      • 예시: https://tst.console.bf.okestro.cloud/v1/storage/ceph/api"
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
      "COOKIE_HEADER")
        echo "   ℹ️  COOKIE_HEADER 설정 가이드"
        echo "      • 웹 포털 로그인 후 개발자 도구(F12) 실행"
        echo "      • Network 탭에서 로그인 후 호출된 API 요청 중 하나를 선택"
        echo "      • Headers 탭의 Request Headers 영역에서 'Cookie' 항목 확인"
        echo "      • 'Cookie' 항목의 전체 값을 그대로 COOKIE_HEADER에 입력"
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
        # 기본 가이드 (없는 경우)
        ;;
    esac
    echo ""
    
    # 입력 완료된 항목들 (한 줄로 간략히 표시)
    if [[ $i -gt 0 ]]; then
      echo "✅ 완료된 항목:"
      for ((j=0; j<i; j++)); do
        local completed_var="${vars[$j]}"
        local completed_val=$(get_env_var "$completed_var")
        # 긴 값은 잘라서 표시
        if [[ ${#completed_val} -gt 50 ]]; then
          completed_val="${completed_val:0:47}..."
        fi
        printf "   ✓ %-18s: %s\n" "$completed_var" "$completed_val"
      done
      echo ""
    fi
    
    # 남은 항목 미리보기 (간략히)
    if [[ $i -lt $((${#vars[@]} - 1)) ]]; then
      echo "⏳ 남은 항목 ($((${#vars[@]} - i - 1))개):"
      local remaining_list=""
      for ((j=i+1; j<${#vars[@]}; j++)); do
        remaining_list="${remaining_list}${vars[$j]}, "
      done
      # 마지막 쉼표 제거
      remaining_list="${remaining_list%, }"
      echo "   $remaining_list"
      echo ""
    fi
    
    # 입력 필드
    echo "💡 [Enter]: 현재값 유지"
    echo "   [입력]: 새값 변경"
    echo "   [1]: 이전 항목으로"
    echo "   [2]: 취소"
    echo ""
    
    echo -e -n "✏️  ${BLUE}${var}${NC} > "
    read -r input
    
    if [[ "$input" == "2" ]]; then
      echo "❌ 입력이 취소되었습니다."
      return 100
    elif [[ "$input" == "1" ]]; then
      ((i--))
      [[ $i -lt 0 ]] && i=0
    elif [[ -n "$input" ]]; then
      set_env_var "$var" "$input"
      write_single_var_to_env_file "$var"
      ((i++))
      if [[ "$var" == "DOMAIN" && "$product" == "CONTRABASS" ]]; then
        if apply_domain_derived_to_env_file "$product"; then
          local base
          base=$(get_domain_base "$(get_env_var "DOMAIN")")
          echo ""
          echo "   ℹ️  같은 베이스로 BF_DOMAIN, CEPH_DOMAIN 자동 저장됨 (common/env.sh)"
          echo "      • BF_DOMAIN: ${base}/bootfactory"
          echo "      • CEPH_DOMAIN: ${base}/storage/ceph/api"
          echo ""
        fi
      fi
    else
      if ! has_env_var "$var"; then
        set_env_var "$var" ""
      fi
      write_single_var_to_env_file "$var"
      ((i++))
      if [[ "$var" == "DOMAIN" && "$product" == "CONTRABASS" ]]; then
        if apply_domain_derived_to_env_file "$product"; then
          local base
          base=$(get_domain_base "$(get_env_var "DOMAIN")")
          echo ""
          echo "   ℹ️  같은 베이스로 BF_DOMAIN, CEPH_DOMAIN 자동 저장됨 (common/env.sh)"
          echo "      • BF_DOMAIN: ${base}/bootfactory"
          echo "      • CEPH_DOMAIN: ${base}/storage/ceph/api"
          echo ""
        fi
      fi
    fi
  done
  
  # 마지막 변수 입력 완료 후 확인 화면
  clear
  # Location 설정
  local complete_location="환경변수 입력 완료"
  if [[ -n "$auth_mode" ]]; then
    [[ "$auth_mode" == "USER_PASSWORD" ]] && complete_location="CMP (ID/비밀번호)" || complete_location="BF (액세스 토큰)"
  fi
  print_header "$complete_location"
  echo "📍 제품: $product ｜ 환경 설정"
  echo ""
  echo "✅ 모든 변수 입력 완료"
  echo ""
  
  # CONTRABASS: DOMAIN 입력 시 같은 베이스로 BF_DOMAIN, CEPH_DOMAIN 자동 설정
  local vars_list_all="${vars[*]}"
  if [[ "$product" == "CONTRABASS" ]]; then
    local domain_val
    domain_val=$(get_env_var "DOMAIN")
    if [[ -n "$domain_val" ]]; then
      local base
      base=$(get_domain_base "$domain_val")
      if [[ -n "$base" ]]; then
        set_env_var "BF_DOMAIN" "${base}/bootfactory"
        set_env_var "CEPH_DOMAIN" "${base}/storage/ceph/api"
        vars_list_all="${vars_list_all} BF_DOMAIN CEPH_DOMAIN"
        echo "ℹ️  DOMAIN 기준으로 BF_DOMAIN, CEPH_DOMAIN을 자동 설정했습니다. (필요 시 common/env.sh에서 수정 가능)"
        echo ""
      fi
    fi
  fi
  
  if ! update_common_env "$product" "$vars_list_all"; then
    return 1
  fi
  
  local vars_list_display_vars=()
  if [[ "$HAS_MAPFILE" == "true" ]]; then
    mapfile -t vars_list_display_vars < <(get_required_vars_for_product "$product")
  else
    while IFS= read -r line || [[ -n "$line" ]]; do
      [[ -z "$line" ]] && continue
      vars_list_display_vars+=("$line")
    done < <(get_required_vars_for_product "$product")
  fi
  
  local vars_list_display="${vars_list_display_vars[*]}"
  
  confirm_env_values "$product" "$vars_list_display"
  confirm_result=$?
  
  if [[ $confirm_result -eq 98 ]]; then
    return 98
  fi
  if [[ $confirm_result -eq 99 ]]; then
    return 99
  fi
  if [[ $confirm_result -eq 96 ]]; then
    i=$((${#vars[@]} - 1))
    [[ $i -lt 0 ]] && i=0
    continue
  fi
  
  return 0
  done
}

# =============================================================================
# 환경변수 파일 업데이트
# =============================================================================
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
  
  local temp_file
  temp_file=$(mktemp)
  
  local vars_to_update=()
  if [[ -n "$vars_list" ]]; then
    for var_name in $vars_list; do
      # vars_list에 포함된 변수는 모두 갱신 대상 (BF_DOMAIN/CEPH_DOMAIN 자동 설정값 반영)
      vars_to_update+=("$var_name")
    done
  else
    for var_name in $(get_all_env_var_keys); do
      vars_to_update+=("$var_name")
    done
  fi
  
  while IFS= read -r line || [[ -n "$line" ]]; do
    local updated=false
    for var_name in "${vars_to_update[@]}"; do
      if [[ "$line" =~ ^export[[:space:]]*${var_name}[[:space:]]*= ]]; then
        local var_value=$(get_env_var "$var_name")
        if [[ -n "$var_value" ]]; then
          printf "export %s=\"%s\"\n" "$var_name" "$var_value"
        else
          printf "export %s=\"\"\n" "$var_name"
        fi
        updated=true
        break
      fi
    done
    if [[ "$updated" == false ]]; then
      echo "$line"
    fi
  done < "$env_file" > "$temp_file"
  
  # CONTRABASS: BF_DOMAIN/CEPH_DOMAIN이 갱신 대상이면 값이 반영되었는지 확인 후 없으면 추가
  if [[ "$product" == "CONTRABASS" ]]; then
    for var_name in BF_DOMAIN CEPH_DOMAIN; do
      local var_value=$(get_env_var "$var_name")
      if [[ -z "$var_value" ]]; then
        continue
      fi
      if grep -q "^export[[:space:]]*${var_name}[[:space:]]*=" "$temp_file" 2>/dev/null; then
        if [[ "$(uname -s)" == "Darwin" ]]; then
          sed -i '' "s|^export[[:space:]]*${var_name}[[:space:]]*=.*|export ${var_name}=\"${var_value}\"|" "$temp_file" 2>/dev/null || true
        else
          sed -i "s|^export[[:space:]]*${var_name}[[:space:]]*=.*|export ${var_name}=\"${var_value}\"|" "$temp_file" 2>/dev/null || true
        fi
      else
        echo "export ${var_name}=\"${var_value}\"" >> "$temp_file"
      fi
    done
  fi
  
  mv "$temp_file" "$env_file" 2>/dev/null || true
  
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

confirm_env_values() {
  local product="$1"
  local vars_list="$2"
  
  clear
  print_header "환경변수 확인"
  echo "📍 제품: $product ｜ 환경 설정"
  echo ""
  echo "✅ 모든 변수 입력이 완료되었습니다."
  echo ""
  echo "📝 설정된 환경변수:"
  echo ""
  
  if [[ -n "$vars_list" ]]; then
    for var_name in $vars_list; do
      local var_value=$(get_env_var "$var_name")
      if [[ -n "$var_value" ]]; then
        local icon_char
        icon_char=$(get_var_icon "$var_name")
        
        local val="$var_value"
        if [[ ("$var_name" == "COOKIE_HEADER" || "$var_name" == "ACCESS_TOKEN" || "$var_name" == "REFRESH_TOKEN") && ${#val} -gt 70 ]]; then
          echo "  $icon_char $var_name: ${val:0:25}.......${val: -25}"
        else
          echo "  $icon_char $var_name: $val"
        fi
      fi
    done
  else
    for var_name in $(get_all_env_var_keys); do
      local var_value=$(get_env_var "$var_name")
      echo "  $var_name: $var_value"
    done
  fi
  
  echo ""
  echo "💡 [1]: 확인 (설정 저장)"
  echo "   [2]: 다시 입력"
  echo "   [0]: 이전 항목으로 돌아가기"
  echo ""
  while true; do
    echo -e -n "✨ ${CYAN}위 정보가 정확합니까? (1/2/0):${NC} "
    read -r confirm_answer
    
    if [[ "$confirm_answer" == "1" ]]; then
      return 0
    elif [[ "$confirm_answer" == "2" ]]; then
      echo ""
      echo "ℹ️ 환경 설정을 다시 시작합니다."
      echo ""
      sleep 1
      return 98
    elif [[ "$confirm_answer" == "0" ]]; then
      return 96
    else
      echo -e "${RED}⚠️ 잘못된 입력입니다. 1, 2, 0 중 하나를 입력해주세요.${NC}"
      sleep 1.5
      printf "\r\033[K"
    fi
  done
}
