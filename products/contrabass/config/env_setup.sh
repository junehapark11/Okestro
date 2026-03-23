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

# 환경변수 목록 표시용 불릿 문자 반환
get_var_icon() {
  echo "•"
}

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

# DOMAIN에서 베이스 URL 추출 (.../v1/contrabass/admin → .../v1)
get_domain_base() {
  local domain="$1"
  if [[ -n "$domain" && "$domain" == *"/v1/"* ]]; then
    echo "${domain%%/v1/*}/v1"
  else
    echo ""
  fi
}

# CONTRABASS DOMAIN: 콘솔 URL 형태 (http(s) + /v1/ 포함) — BF/CEPH 베이스 파생과 동일 조건
is_valid_contrabass_domain() {
  local d="$1"
  [[ -z "$d" ]] && return 1
  [[ "$d" == *[[:space:]]* ]] && return 1
  [[ "$d" != http://* && "$d" != https://* ]] && return 1
  [[ "$d" != *"/v1/"* ]] && return 1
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
  local tmpf
  tmpf=$(mktemp)
  local first_done=0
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

# DOMAIN 입력 시 BF_DOMAIN, CEPH_DOMAIN 자동 설정 (CONTRABASS 전용)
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

# 제품별 필수 환경변수 목록 반환 (한 줄에 하나씩)
get_required_vars_for_product() {
  local product="$1"
  
  local vars=()
  
  if [[ "$product" == "CONTRABASS" ]]; then
    vars+=("DOMAIN")
    vars+=("COOKIE_HEADER")
    vars+=("ACCESS_TOKEN")
    vars+=("USER_ID")
    vars+=("PASSWORD_BASE64")
    vars+=("PROVIDER_ID")
    vars+=("PROJECT_ID")
    vars+=("IMAGE_ID")
  elif [[ "$product" == "BF" ]]; then
    vars+=("BF_PROVIDER_ID")
    vars+=("BF_USER_USER_ID")
  elif [[ "$product" == "Ceph" ]]; then
    vars+=("CEPH_DOMAIN")
    vars+=("CEPH_PROVIDER_ID")
  fi
  
  printf '%s\n' "${vars[@]}"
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
        echo "  ─────────────────"
      fi
      local val="${!var}"
      local icon_char
      icon_char=$(get_var_icon "$var")
      
      if [[ -n "$val" ]]; then
        if [[ ("$var" == "COOKIE_HEADER" || "$var" == "ACCESS_TOKEN" || "$var" == "REFRESH_TOKEN") && ${#val} -gt 120 ]]; then
          echo -e "  $icon_char $var: ${PURPLE}${val:0:30}.......${val: -30}${NC}"
        else
          echo -e "  $icon_char $var: ${PURPLE}${val}${NC}"
        fi
      else
        echo -e "  $icon_char $var: ${YELLOW}(not set)${NC}"
      fi
    done
    
    local has_cookie_or_token=false
    for var in "${temp_vars[@]}"; do
      if [[ "$var" == "COOKIE_HEADER" || "$var" == "ACCESS_TOKEN" || "$var" == "REFRESH_TOKEN" ]]; then
        has_cookie_or_token=true
        break
      fi
    done
    if [[ "$has_cookie_or_token" == true ]]; then
      echo ""
      echo "ℹ️  참고: COOKIE_HEADER/ACCESS_TOKEN/REFRESH_TOKEN 값은 앞 30자, 뒤 30자로 일부 표시됩니다."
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

  # CONTRABASS: 첫 변수 입력에서 [b] → 인증 모드 선택으로 복귀 (continue 2)
  while true; do
  local auth_mode=""
  if [[ "$product" == "CONTRABASS" ]]; then
    while true; do
      clear
      print_header "인증 모드 선택"
      echo "📍 제품: $product ｜ 환경 설정"
      echo ""
      echo "인증 방식을 선택해주세요:"
      echo ""
      echo -e "  ${CYAN}[1]${NC} COOKIE HEADER 모드"
      echo -e "  ${CYAN}[2]${NC} ACCESS_TOKEN 모드"
      echo ""
      echo -e "  ${CYAN}[0]${NC} 이전항목으로 돌아가기"
      echo ""
      echo -e -n "✨ ${CYAN}Select (1/2/0):${NC} "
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
          echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
          sleep 1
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
  load_current_values_to_vars "$product"
  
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
  
  # CONTRABASS: PROVIDER_ID, PROJECT_ID, IMAGE_ID는 입력 플로우에서 제외 → main.sh에서 cb_select_*.sh로 설정
  if [[ "$product" == "CONTRABASS" ]]; then
    local filtered_vars=()
    for var in "${vars[@]}"; do
      if [[ "$var" == "PROVIDER_ID" || "$var" == "PROJECT_ID" || "$var" == "IMAGE_ID" ]]; then
        continue
      fi
      filtered_vars+=("$var")
    done
    vars=("${filtered_vars[@]}")
  fi
  
  local ordered_vars=()
  for var in "${vars[@]}"; do
    if [[ "$var" == "DOMAIN" || "$var" == "BF_DOMAIN" || "$var" == "CEPH_DOMAIN" ]]; then
      ordered_vars+=("$var")
      break
    fi
  done
  for var in "${vars[@]}"; do
    if [[ "$var" == "COOKIE_HEADER" || "$var" == "ACCESS_TOKEN" || "$var" == "REFRESH_TOKEN" || "$var" == "USER_ID" || "$var" == "PASSWORD_BASE64" ]]; then
      ordered_vars+=("$var")
    fi
  done
  for var in "${vars[@]}"; do
    if [[ "$var" != "DOMAIN" && "$var" != "BF_DOMAIN" && "$var" != "CEPH_DOMAIN" && "$var" != "COOKIE_HEADER" && "$var" != "ACCESS_TOKEN" && "$var" != "REFRESH_TOKEN" && "$var" != "USER_ID" && "$var" != "PASSWORD_BASE64" ]]; then
      ordered_vars+=("$var")
    fi
  done
  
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
    echo "----------------------------------------------------------------------------------------------------"
    echo -e "📝 입력 중: ${BLUE}${var}${NC}"
    echo ""
    echo -e "   현재 값: ${PURPLE}${current_val}${NC}"
    echo "----------------------------------------------------------------------------------------------------"
    echo ""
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
      *) ;;
    esac
    echo ""
    echo "----------------------------------------------------------------------------------------------------"
    echo ""

    if [[ $i -gt 0 ]]; then
      echo "✅ 완료된 항목:"
      for ((j=0; j<i; j++)); do
        local completed_var="${vars[$j]}"
        local completed_val=$(get_env_var "$completed_var")
        if [[ ${#completed_val} -gt 160 ]]; then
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
        continue 2
      elif [[ $i -gt 0 ]]; then
        ((i--))
      fi
    elif [[ -n "$input" ]]; then
      if [[ "$var" == "DOMAIN" && "$product" == "CONTRABASS" ]] && ! is_valid_contrabass_domain "$input"; then
        echo ""
        echo -e "${YELLOW}⚠️ DOMAIN 형식이 올바르지 않습니다.${NC}"
        echo "   • https:// 또는 http:// 로 시작해야 합니다."
        echo "   • DOMAIN 설정 가이드를 확인하세요."
        echo ""
        sleep 2
        continue
      fi
      set_env_var "$var" "$input"
      write_single_var_to_env_file "$var"
      ((i++))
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
          echo "   ℹ️  같은 베이스로 BF_DOMAIN, CEPH_DOMAIN 자동 저장됨 (config/env.sh)"
          echo "      • BF_DOMAIN: ${base}/bootfactory"
          echo "      • CEPH_DOMAIN: ${base}/storage/ceph/api"
          echo ""
        fi
      fi
    fi
  done
  
  clear
  local complete_location="환경변수 입력 완료"
  if [[ -n "$auth_mode" ]]; then
    if [[ "$auth_mode" == "COOKIE_HEADER" ]]; then
      complete_location="COOKIE_HEADER 인증모드"
    elif [[ "$auth_mode" == "ACCESS_TOKEN" ]]; then
      complete_location="ACCESS_TOKEN 인증모드"
    fi
  fi
  print_header "$complete_location"
  echo "📍 제품: $product ｜ 환경 설정"
  echo ""
  echo "✅ 모든 변수 입력 완료"
  echo ""
  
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
        echo "ℹ️  DOMAIN 기준으로 BF_DOMAIN, CEPH_DOMAIN을 자동 설정했습니다. (필요 시 config/env.sh에서 수정 가능)"
        echo ""
      fi
    fi
  fi
  
  if ! update_common_env "$product" "$vars_list_all"; then
    return 1
  fi
  
  # 확인 화면에는 이번에 입력한 변수만 표시 (CONTRABASS는 4개, BF_DOMAIN/CEPH_DOMAIN은 DOMAIN 자동 파생이라 표시 제외)
  local vars_list_display="${vars[*]}"
  
  confirm_env_values "$product" "$vars_list_display"
  confirm_result=$?
  
  if [[ $confirm_result -eq 98 ]]; then
    return 98
  fi
  if [[ $confirm_result -eq 99 ]]; then
    return 99
  fi
  
  return 0
  done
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
  
  local temp_file
  temp_file=$(mktemp)
  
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

# 설정된 환경변수 확인 후 저장/재입력 선택
confirm_env_values() {
  local product="$1"
  local vars_list="$2"
  
  while true; do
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
            echo -e "  $icon_char $var_name: ${PURPLE}${val:0:25}.......${val: -25}${NC}"
          else
            echo -e "  $icon_char $var_name: ${PURPLE}${val}${NC}"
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
    echo -e -n "✨ ${CYAN}위 정보가 정확합니까? (1/2):${NC} "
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
