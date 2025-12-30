#!/bin/bash
# BF 3.0.4.33 기능 테스트 메인 스크립트
# - Contrabass 스크립트 패턴 참고
# - 관리자 로그인 확인 테스트 포함

BF_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONTRA_ENV_FILE="$BF_SCRIPT_DIR/../common/env.sh"

# =============================================================================
# 토큰 갱신 데몬 관리 함수 (Contrabass 토큰 관리 시스템 사용)
# =============================================================================

# 토큰 갱신 데몬 시작
start_token_refresh_daemon() {
    # 이미 실행 중인 갱신 프로세스가 있으면 중복 실행 방지
    if [[ -n "$TOKEN_REFRESH_PID" ]] && kill -0 "$TOKEN_REFRESH_PID" 2>/dev/null; then
        echo "   - 토큰 자동 갱신이 이미 실행 중입니다 (PID: $TOKEN_REFRESH_PID)"
        return 0
    fi
    
    # Contrabass 토큰 관리 스크립트 사용 (Contrabass env.sh에 DOMAIN이 설정되어 있음)
    local contrabass_token_script="$BF_SCRIPT_DIR/../contrabass_3.0.4/cb_token_refresh.sh"
    
    if [[ ! -f "$contrabass_token_script" ]]; then
        echo "❌ Contrabass 토큰 관리 스크립트를 찾을 수 없습니다: $contrabass_token_script"
        return 1
    fi
        
    # 최초 토큰 발급 (Contrabass env.sh의 USER_ID, PASSWORD_BASE64, DOMAIN 사용)
    echo "🔑 토큰 최초 발급..."
    bash "$contrabass_token_script" issue
    
    if [[ $? -eq 0 ]]; then
        # env.sh 다시 로드 (새로 발급된 토큰 적용)
        source "$CONTRA_ENV_FILE"
        
        # 백그라운드로 토큰 갱신 데몬 실행
        nohup bash "$contrabass_token_script" daemon >/dev/null 2>&1 &
        export TOKEN_REFRESH_PID=$!
        
        # PID 파일에 저장 (재시작 시 참조)
        echo "$TOKEN_REFRESH_PID" > "$BF_SCRIPT_DIR/token_daemon.pid"
        
        echo "✅ 토큰 자동 갱신 시작 (PID: $TOKEN_REFRESH_PID)"
        echo "   - 갱신 주기: 480초 (8분)"
        echo "   - Contrabass 토큰 관리 시스템 사용"
    else
        echo "❌ 토큰 발급 실패. 토큰 데몬을 사용할 수 없습니다."
        return 1
    fi
}

# 토큰 갱신 데몬 중지
stop_token_refresh_daemon() {
    # PID 파일에서 PID 읽기 (환경변수가 없을 경우 대비)
    if [[ -z "$TOKEN_REFRESH_PID" ]] && [[ -f "$BF_SCRIPT_DIR/token_daemon.pid" ]]; then
        TOKEN_REFRESH_PID=$(cat "$BF_SCRIPT_DIR/token_daemon.pid" 2>/dev/null)
    fi
    
    if [[ -n "$TOKEN_REFRESH_PID" ]] && kill -0 "$TOKEN_REFRESH_PID" 2>/dev/null; then
        kill "$TOKEN_REFRESH_PID" 2>/dev/null
        echo "⏹️  토큰 자동 갱신 중지 (PID: $TOKEN_REFRESH_PID)"
        unset TOKEN_REFRESH_PID
    fi
    
    # PID 파일 삭제 (프로세스 실행 여부와 관계없이)
    if [[ -f "$BF_SCRIPT_DIR/token_daemon.pid" ]]; then
        rm -f "$BF_SCRIPT_DIR/token_daemon.pid"
    fi
    
    # 토큰 로그 정리 (Contrabass 토큰 로그와 동일)
    echo "🧹 [TOKEN] Cleaning up token logs..."
    if [[ -f "$BF_SCRIPT_DIR/../logs/token_refresh.log" ]]; then
        rm -f "$BF_SCRIPT_DIR/../logs/token_refresh.log"
        echo "✅ Token refresh log cleaned"
    fi
    if [[ -f "$BF_SCRIPT_DIR/../logs/token_daemon.log" ]]; then
        rm -f "$BF_SCRIPT_DIR/../logs/token_daemon.log"
        echo "✅ Token daemon log cleaned"
    fi
}

# 스크립트 종료 시 자동 정리 (EXIT trap)
cleanup_on_exit() {
    stop_token_refresh_daemon
}

# EXIT trap 등록 (스크립트 종료 시 자동으로 cleanup_on_exit 호출)
trap cleanup_on_exit EXIT

bf_main() {
  # Contrabass env.sh 로드 (BF 전용 변수 포함)
  if [[ ! -f "$CONTRA_ENV_FILE" ]]; then
    echo "❌ Contrabass env.sh 파일이 없습니다."
    echo "   $CONTRA_ENV_FILE을 확인하세요."
    read -rp "Press Enter to continue..."
    return 1
  fi
  
  source "$CONTRA_ENV_FILE"
  
  # 공통 함수 로드 (common_check.sh의 함수들 사용)
  source "$BF_SCRIPT_DIR/../common/common_check.sh"
  
  # BF_DOMAIN 확인
  if [[ -z "${BF_DOMAIN:-}" ]]; then
    echo "❌ BF_DOMAIN이 설정되지 않았습니다. common/env.sh를 확인하세요."
    read -rp "Press Enter to continue..."
    return 1
  fi
  
  echo "✅ BF 환경 변수 로딩 완료"
  echo "   - BF_DOMAIN: $BF_DOMAIN"
  echo ""
  
  # 간단한 메뉴 (Create Resources 선택 시 바로 실행)
  while true; do
    clear
    cat <<EOF
----------------------------------------------------------------------
▶ MAIN MENU > BF 3.0.4.33 TEST

 1) Create Resources (기능 테스트 실행)
 2) Back
 0) Exit Test
----------------------------------------------------------------------
EOF

    read -rp "Select> " choice
    echo ""

    case "$choice" in
      1)
        # 관리자 로그인 확인 테스트 실행
        test_admin_login
        ;;
      2)
        return 0  # main.sh로 돌아가기
        ;;
      0)
        exit 0
        ;;
      *)
        echo "❌ Invalid input."
        sleep 1
        ;;
    esac
  done
}

# 관리자 로그인 확인 테스트 함수
test_admin_login() {
  local script_start_time=$(date +%s)
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$BF_SCRIPT_DIR/../logs/bf_admin_login_${TIMESTAMP}.log"
  
  mkdir -p "$(dirname "$LOG_FILE")"
  
  if [[ ! -f "$LOG_FILE" ]]; then
    echo "========================== New Log Created [$(date '+%y%m%d_%H%M')] ===========================" >> "$LOG_FILE"
  else
    echo "" >> "$LOG_FILE"
    echo "----------------------------- New Test Run [$(date '+%y%m%d_%H%M')] ---------------------------" >> "$LOG_FILE"
  fi

  exec 3>&1
  exec > >(tee -a "$LOG_FILE") 2>&1

  local total=0 success=0 fail=0
  local -a failed_steps=()

  # safe_jq 함수 (common_check.sh에서 가져옴)
  safe_jq() {
    local filter="$1"
    local input="$2"
    local jq_cmd="${JQ_PATH:-jq}"
    echo "$input" | $jq_cmd -r "$filter" 2>/dev/null || echo ""
  }
  
  # safe_curl 함수 (BF 전용)
  safe_curl() {
    local desc="$1"
    shift
    
    local curl_cmd="${CURL_PATH:-curl}"
    local http_response http_code http_body
    
    http_response=$($curl_cmd "${CURL_OPTS[@]}" -s -L -w "\n%{http_code}" "$@" 2>/dev/null)
    http_code=$(tail -n1 <<<"$http_response")
    http_body=$(sed '$d' <<<"$http_response")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 ($desc): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      export SAFE_CURL_HTTP_CODE="$http_code"
      return 1
    fi
    
    printf "%s" "$http_body"
    return 0
  }

  # try_step 함수 (BF 전용)
  try_step() {
    local step_desc="$1"
    shift
    echo "➡️ $step_desc"
    echo "──────────────────────────────────────────────────────────"
    ((total++))

    # 발급받은 토큰 백업 (env.sh 재로드 전)
    local saved_access_token="${ACCESS_TOKEN:-}"
    local saved_refresh_token="${REFRESH_TOKEN:-}"
    
    # 환경변수 재로드 (Contrabass env.sh 사용)
    source "$CONTRA_ENV_FILE"
    
    # 발급받은 토큰이 있으면 복원 (env.sh에 빈 토큰이 있어도 덮어쓰지 않음)
    if [[ -n "$saved_access_token" ]]; then
      export ACCESS_TOKEN="$saved_access_token"
    fi
    if [[ -n "$saved_refresh_token" ]]; then
      export REFRESH_TOKEN="$saved_refresh_token"
    fi
    
    # CURL_OPTS 설정
    CURL_OPTS=(
      -ks
      -H "Content-Type: application/json"
    )
    
    # PROJECT_ID, BF_PROVIDER_ID가 있으면 추가
    if [[ -n "${PROJECT_ID:-}" ]]; then
      CURL_OPTS+=(-H "X-Project-Id: $PROJECT_ID")
    fi
    if [[ -n "${BF_PROVIDER_ID:-}" ]]; then
      CURL_OPTS+=(-H "X-Provider-Id: $BF_PROVIDER_ID")
    fi
    
    # 인증 헤더 추가
    if [[ -z "$COOKIE_HEADER" && -n "$ACCESS_TOKEN" ]]; then
      CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
    elif [[ -n "$COOKIE_HEADER" ]]; then
      CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
    fi
    
    export ACCESS_TOKEN REFRESH_TOKEN BF_DOMAIN PROJECT_ID BF_PROVIDER_ID COOKIE_HEADER
    
    # 실제 테스트 함수 실행
    if "$@"; then
      ((success++))
    else
      ((fail++))
      failed_steps+=("$step_desc")
    fi

    echo "──────────────────────────────────────────────────────────"
    echo ""
  }

  # 관리자 로그인 확인 테스트 함수
  test_login_api() {
    local resp http_code http_body
    
    # BF API 엔드포인트 생성 (BF_DOMAIN 사용)
    local bf_api_url="$BF_DOMAIN/api/token/issue"
    
    echo "→ API URL: $bf_api_url"
    echo "→ User ID: $USER_ID"
    
    # 로그인 API는 인증 헤더 없이 직접 curl 호출 (인증이 필요 없는 API)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X POST "$bf_api_url" \
      -H "Content-Type: application/json" \
      -d "{\"userId\": \"$USER_ID\", \"password\": \"$PASSWORD_BASE64\"}" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (관리자 로그인): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    # 응답 검증
    local access_token=$(safe_jq '.data.accessToken // .data.token // .accessToken' "$http_body")
    local refresh_token=$(safe_jq '.data.refreshToken // .refreshToken' "$http_body")
    local return_code=$(safe_jq '.returnCode' "$http_body")
    
    echo "→ 결과코드: $return_code"
    
    if [[ -n "$access_token" && "$access_token" != "null" && "$access_token" != "" ]]; then
      echo "→ Access Token 발급 성공"
      echo "→ Access Token (앞 50자): ${access_token:0:50}..."
      if [[ -n "$refresh_token" && "$refresh_token" != "null" ]]; then
        echo "→ Refresh Token (앞 50자): ${refresh_token:0:50}..."
      fi
      # 발급받은 토큰을 환경변수에 저장 (다음 테스트에서 사용)
      export ACCESS_TOKEN="$access_token"
      export REFRESH_TOKEN="$refresh_token"
      return 0
    else
      echo "❌ 토큰 발급 실패"
      echo "→ 응답 본문:"
      echo "$http_body" | head -20
      return 1
    fi
  }

  # 마이페이지 조회 테스트 함수
  test_my_page_api() {
    local resp http_code http_body
    
    # BF API 엔드포인트 생성 (BF_DOMAIN 사용)
    # BF_DOMAIN은 /v1/bootfactory까지 포함하므로 /api/user/my-page 추가
    local bf_api_url="$BF_DOMAIN/api/user/my-page"
    
    echo "→ API URL: $bf_api_url"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    echo "→ Access Token 존재 확인 (앞 30자): ${ACCESS_TOKEN:0:30}..."
    
    # GET 요청 (인증 헤더 필요) - 직접 curl 호출로 변경
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (마이페이지 조회): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local user_id=$(safe_jq '.data.userId // .data.user.userId' "$resp")
    local user_name=$(safe_jq '.data.userName // .data.user.userName' "$resp")
    local user_type=$(safe_jq '.data.userType // .data.user.userType' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ 마이페이지 조회 성공"
      if [[ -n "$user_id" && "$user_id" != "null" ]]; then
        echo "→ User ID: $user_id"
      fi
      if [[ -n "$user_name" && "$user_name" != "null" ]]; then
        echo "→ User Name: $user_name"
      fi
      if [[ -n "$user_type" && "$user_type" != "null" ]]; then
        echo "→ User Type: $user_type"
      fi
      return 0
    else
      echo "❌ 마이페이지 조회 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 시작 화면 설정 저장 테스트 함수
  test_first_page_setting() {
    local resp http_code http_body
    
    # Contrabass env.sh에서 PROVIDER_ID와 PROJECT_ID 가져오기
    local contrabass_env="$BF_SCRIPT_DIR/../common/env.sh"
    if [[ ! -f "$contrabass_env" ]]; then
      echo "❌ Contrabass env.sh 파일을 찾을 수 없습니다: $contrabass_env"
      return 1
    fi
    
    # Contrabass 환경변수 로드 (BF 환경변수와 충돌 방지를 위해 별도로)
    local contrabass_provider_id=$(grep '^export PROVIDER_ID=' "$contrabass_env" | cut -d'"' -f2)
    local contrabass_project_id=$(grep '^export PROJECT_ID=' "$contrabass_env" | cut -d'"' -f2)
    
    if [[ -z "$contrabass_provider_id" || -z "$contrabass_project_id" ]]; then
      echo "❌ Contrabass env.sh에서 PROVIDER_ID 또는 PROJECT_ID를 찾을 수 없습니다."
      return 1
    fi
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/user/first-page"
    
    echo "→ API URL: $bf_api_url"
    echo "→ Solution Type: CONTRABASS"
    echo "→ First Provider ID: $contrabass_provider_id"
    echo "→ First Tenant ID: $contrabass_project_id"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # PUT 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X PUT "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d "{
        \"solutionType\": \"CONTRABASS\",
        \"firstProviderId\": \"$contrabass_provider_id\",
        \"firstTenantId\": \"$contrabass_project_id\"
      }" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (시작 화면 설정 저장): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local solution_type=$(safe_jq '.data.solutionType // .data.firstPage.solutionType' "$resp")
    local provider_id=$(safe_jq '.data.firstProviderId // .data.firstPage.firstProviderId' "$resp")
    local tenant_id=$(safe_jq '.data.firstTenantId // .data.firstPage.firstTenantId' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ 시작 화면 설정 저장 성공"
      if [[ -n "$solution_type" && "$solution_type" != "null" ]]; then
        echo "→ Solution Type: $solution_type"
      fi
      if [[ -n "$provider_id" && "$provider_id" != "null" ]]; then
        echo "→ First Provider ID: $provider_id"
      fi
      if [[ -n "$tenant_id" && "$tenant_id" != "null" ]]; then
        echo "→ First Tenant ID: $tenant_id"
      fi
      return 0
    else
      echo "❌ 시작 화면 설정 저장 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 시작 화면 설정 반영 확인 테스트 함수
  test_first_page_verification() {
    local resp http_code http_body
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/user/my-page"
    
    echo "→ API URL: $bf_api_url"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # Contrabass env.sh에서 PROVIDER_ID와 PROJECT_ID 가져오기 (검증용)
    local contrabass_env="$BF_SCRIPT_DIR/../common/env.sh"
    if [[ ! -f "$contrabass_env" ]]; then
      echo "❌ Contrabass env.sh 파일을 찾을 수 없습니다: $contrabass_env"
      return 1
    fi
    
    local contrabass_provider_id=$(grep '^export PROVIDER_ID=' "$contrabass_env" | cut -d'"' -f2)
    local contrabass_project_id=$(grep '^export PROJECT_ID=' "$contrabass_env" | cut -d'"' -f2)
    
    if [[ -z "$contrabass_provider_id" || -z "$contrabass_project_id" ]]; then
      echo "❌ Contrabass env.sh에서 PROVIDER_ID 또는 PROJECT_ID를 찾을 수 없습니다."
      return 1
    fi
    
    echo "→ 검증 기준:"
    echo "  - Solution Type: CONTRABASS"
    echo "  - First Provider ID: $contrabass_provider_id"
    echo "  - First Tenant ID: $contrabass_project_id"
    
    # GET 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (마이페이지 조회): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local solution_type=$(safe_jq '.data.firstPage.solutionType' "$resp")
    local provider_id=$(safe_jq '.data.firstPage.firstProviderId' "$resp")
    local tenant_id=$(safe_jq '.data.firstPage.firstTenantId' "$resp")
    local provider_name=$(safe_jq '.data.firstPage.firstProviderName' "$resp")
    local tenant_name=$(safe_jq '.data.firstPage.firstTenantName' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ 마이페이지 조회 성공"
      echo "→ 시작 화면 설정 정보:"
      
      local verification_passed=true
      
      if [[ "$solution_type" == "CONTRABASS" ]]; then
        echo "  ✅ Solution Type: $solution_type"
      else
        echo "  ❌ Solution Type 불일치: 기대값=CONTRABASS, 실제값=$solution_type"
        verification_passed=false
      fi
      
      if [[ "$provider_id" == "$contrabass_provider_id" ]]; then
        echo "  ✅ First Provider ID: $provider_id"
        if [[ -n "$provider_name" && "$provider_name" != "null" ]]; then
          echo "     Provider Name: $provider_name"
        fi
      else
        echo "  ❌ First Provider ID 불일치: 기대값=$contrabass_provider_id, 실제값=$provider_id"
        verification_passed=false
      fi
      
      if [[ "$tenant_id" == "$contrabass_project_id" ]]; then
        echo "  ✅ First Tenant ID: $tenant_id"
        if [[ -n "$tenant_name" && "$tenant_name" != "null" ]]; then
          echo "     Tenant Name: $tenant_name"
        fi
      else
        echo "  ❌ First Tenant ID 불일치: 기대값=$contrabass_project_id, 실제값=$tenant_id"
        verification_passed=false
      fi
      
      if [[ "$verification_passed" == "true" ]]; then
        echo "→ 시작 화면 설정이 정상적으로 반영되었습니다."
        return 0
      else
        echo "❌ 시작 화면 설정 검증 실패"
        return 1
      fi
    else
      echo "❌ 마이페이지 조회 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # CONTRABASS 연결 관리 확인 테스트 함수
  test_contrabass_providers() {
    local resp http_code http_body
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/solution/providers/CONTRABASS"
    
    echo "→ API URL: $bf_api_url"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # GET 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (CONTRABASS 공급자 목록 조회): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ CONTRABASS 공급자 목록 조회 성공"
      
      # 응답 구조: data[0].providers 배열에 공급자들이 있음
      # data는 배열이고, 첫 번째 요소의 providers 배열에 공급자들이 있음
      local provider_count=$(safe_jq '.data[0].providers | length' "$resp")
      
      echo "→ 공급자 개수: $provider_count"
      
      if [[ -n "$provider_count" && "$provider_count" != "null" && "$provider_count" != "0" ]]; then
        # 모든 공급자 정보 출력
        local i=0
        while [[ $i -lt $provider_count ]]; do
          local provider_id=$(safe_jq ".data[0].providers[$i].providerId" "$resp")
          local provider_name=$(safe_jq ".data[0].providers[$i].providerName" "$resp")
          local tenant_count=$(safe_jq ".data[0].providers[$i].tenants | length" "$resp")
          
          echo "→ 공급자 $((i+1)):"
          if [[ -n "$provider_id" && "$provider_id" != "null" ]]; then
            echo "  - Provider ID: $provider_id"
          fi
          if [[ -n "$provider_name" && "$provider_name" != "null" ]]; then
            echo "  - Provider Name: $provider_name"
          fi
          if [[ -n "$tenant_count" && "$tenant_count" != "null" ]]; then
            echo "  - Tenant 개수: $tenant_count"
            
            # 각 테넌트 정보 출력
            local j=0
            while [[ $j -lt $tenant_count ]]; do
              local tenant_id=$(safe_jq ".data[0].providers[$i].tenants[$j].tenantId" "$resp")
              local tenant_name=$(safe_jq ".data[0].providers[$i].tenants[$j].tenantName" "$resp")
              
              echo "    테넌트 $((j+1)):"
              if [[ -n "$tenant_id" && "$tenant_id" != "null" ]]; then
                echo "      - Tenant ID: $tenant_id"
              fi
              if [[ -n "$tenant_name" && "$tenant_name" != "null" ]]; then
                echo "      - Tenant Name: $tenant_name"
              fi
              
              ((j++))
            done
          fi
          
          ((i++))
        done
        
        return 0
      else
        echo "⚠️ 공급자 목록이 비어있습니다."
        return 0  # 목록이 비어있어도 성공으로 처리 (데이터가 없을 수 있음)
      fi
    else
      echo "❌ CONTRABASS 공급자 목록 조회 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 설치된 솔루션 정보 조회 테스트 함수
  test_installed_solutions() {
    local resp http_code http_body
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/solution/installed"
    
    echo "→ API URL: $bf_api_url"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # GET 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (설치된 솔루션 조회): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local solution_count=$(safe_jq '.data | length' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ 설치된 솔루션 조회 성공"
      if [[ -n "$solution_count" && "$solution_count" != "null" && "$solution_count" != "0" ]]; then
        echo "→ 설치된 솔루션 개수: $solution_count"
        
        # 각 솔루션 정보 출력
        local i=0
        while [[ $i -lt $solution_count ]]; do
          local solution_type=$(safe_jq ".data[$i].solutionType // .data[$i].type" "$resp")
          local solution_version=$(safe_jq ".data[$i].version" "$resp")
          local solution_status=$(safe_jq ".data[$i].status" "$resp")
          
          echo "→ 솔루션 $((i+1)):"
          if [[ -n "$solution_type" && "$solution_type" != "null" ]]; then
            echo "  - Type: $solution_type"
          fi
          if [[ -n "$solution_version" && "$solution_version" != "null" ]]; then
            echo "  - Version: $solution_version"
          fi
          if [[ -n "$solution_status" && "$solution_status" != "null" ]]; then
            echo "  - Status: $solution_status"
          fi
          
          ((i++))
        done
        
        return 0
      else
        echo "⚠️ 설치된 솔루션이 없습니다."
        return 0  # 솔루션이 없어도 성공으로 처리
      fi
    else
      echo "❌ 설치된 솔루션 조회 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 계정 목록 조회 테스트 함수
  test_user_list() {
    local resp http_code http_body
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/user"
    
    echo "→ API URL: $bf_api_url"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # GET 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (계정 목록 조회): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local user_count=$(safe_jq '.data | length' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ 계정 목록 조회 성공"
      if [[ -n "$user_count" && "$user_count" != "null" && "$user_count" != "0" ]]; then
        echo "→ 계정 개수: $user_count"
        
        # 처음 5개 계정 정보 출력 (요약)
        local display_count=$((user_count < 5 ? user_count : 5))
        local i=0
        while [[ $i -lt $display_count ]]; do
          local user_id=$(safe_jq ".data[$i].userId" "$resp")
          local user_name=$(safe_jq ".data[$i].userName" "$resp")
          local user_type=$(safe_jq ".data[$i].userType" "$resp")
          local user_status=$(safe_jq ".data[$i].userStatus" "$resp")
          
          echo "→ 계정 $((i+1)):"
          if [[ -n "$user_id" && "$user_id" != "null" ]]; then
            echo "  - User ID: $user_id"
          fi
          if [[ -n "$user_name" && "$user_name" != "null" ]]; then
            echo "  - User Name: $user_name"
          fi
          if [[ -n "$user_type" && "$user_type" != "null" ]]; then
            echo "  - User Type: $user_type"
          fi
          if [[ -n "$user_status" && "$user_status" != "null" ]]; then
            echo "  - User Status: $user_status"
          fi
          
          ((i++))
        done
        
        if [[ $user_count -gt 5 ]]; then
          echo "  ... 외 $((user_count - 5))개 계정 더 있음"
        fi
        
        return 0
      else
        echo "⚠️ 계정 목록이 비어있습니다."
        return 0
      fi
    else
      echo "❌ 계정 목록 조회 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 계정 상세 조회 테스트 함수
  test_user_detail() {
    local resp http_code http_body
    
    # 현재 로그인한 사용자 ID 사용 (또는 env.sh의 USER_ID)
    local target_user_id="${USER_ID:-}"
    
    if [[ -z "$target_user_id" ]]; then
      echo "❌ USER_ID가 설정되지 않았습니다."
      return 1
    fi
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/user/$target_user_id"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 조회 대상 User ID: $target_user_id"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # GET 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (계정 상세 조회): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local user_id=$(safe_jq '.data.userId' "$resp")
    local user_name=$(safe_jq '.data.userName' "$resp")
    local user_type=$(safe_jq '.data.userType' "$resp")
    local user_status=$(safe_jq '.data.userStatus' "$resp")
    local email=$(safe_jq '.data.email' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ 계정 상세 조회 성공"
      if [[ -n "$user_id" && "$user_id" != "null" ]]; then
        echo "  - User ID: $user_id"
      fi
      if [[ -n "$user_name" && "$user_name" != "null" ]]; then
        echo "  - User Name: $user_name"
      fi
      if [[ -n "$user_type" && "$user_type" != "null" ]]; then
        echo "  - User Type: $user_type"
      fi
      if [[ -n "$user_status" && "$user_status" != "null" ]]; then
        echo "  - User Status: $user_status"
      fi
      if [[ -n "$email" && "$email" != "null" ]]; then
        echo "  - Email: $email"
      fi
      return 0
    else
      echo "❌ 계정 상세 조회 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 역할 목록 조회 테스트 함수
  test_role_list() {
    local resp http_code http_body
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/role"
    
    echo "→ API URL: $bf_api_url"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # GET 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (역할 목록 조회): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local role_count=$(safe_jq '.data | length' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ 역할 목록 조회 성공"
      if [[ -n "$role_count" && "$role_count" != "null" && "$role_count" != "0" ]]; then
        echo "→ 역할 개수: $role_count"
        
        # 처음 5개 역할 정보 출력 (요약)
        local display_count=$((role_count < 5 ? role_count : 5))
        local i=0
        while [[ $i -lt $display_count ]]; do
          local role_id=$(safe_jq ".data[$i].roleId // .data[$i].id" "$resp")
          local role_name=$(safe_jq ".data[$i].roleName // .data[$i].name" "$resp")
          local role_description=$(safe_jq ".data[$i].roleDescription // .data[$i].description" "$resp")
          
          echo "→ 역할 $((i+1)):"
          if [[ -n "$role_id" && "$role_id" != "null" ]]; then
            echo "  - Role ID: $role_id"
          fi
          if [[ -n "$role_name" && "$role_name" != "null" ]]; then
            echo "  - Role Name: $role_name"
          fi
          if [[ -n "$role_description" && "$role_description" != "null" ]]; then
            echo "  - Description: $role_description"
          fi
          
          ((i++))
        done
        
        if [[ $role_count -gt 5 ]]; then
          echo "  ... 외 $((role_count - 5))개 역할 더 있음"
        fi
        
        return 0
      else
        echo "⚠️ 역할 목록이 비어있습니다."
        return 0
      fi
    else
      echo "❌ 역할 목록 조회 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 역할 상세 조회 테스트 함수
  test_role_detail() {
    local resp http_code http_body
    
    # 먼저 역할 목록에서 첫 번째 역할 ID 가져오기
    local list_resp list_http_code list_http_body
    local list_url="$BF_DOMAIN/api/role"
    
    local curl_cmd="${CURL_PATH:-curl}"
    list_resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$list_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    list_http_code=$(tail -n1 <<<"$list_resp")
    list_http_body=$(sed '$d' <<<"$list_resp")
    
    local target_role_id=""
    
    if [[ "$list_http_code" -ge 200 && "$list_http_code" -lt 300 ]]; then
      target_role_id=$(safe_jq '.data[0].roleId // .data[0].id' "$list_http_body")
    fi
    
    if [[ -z "$target_role_id" || "$target_role_id" == "null" ]]; then
      echo "⚠️ 역할 목록에서 역할을 찾을 수 없습니다. 역할 상세 조회를 건너뜁니다."
      return 0  # 실패가 아닌 건너뛰기로 처리
    fi
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/role/detail"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 조회 대상 Role ID: $target_role_id"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # GET 요청 (인증 헤더 필요, roleId를 쿼리 파라미터로 전달)
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$bf_api_url?roleId=$target_role_id" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (역할 상세 조회): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local role_id=$(safe_jq '.data.roleId // .data.id' "$resp")
    local role_name=$(safe_jq '.data.roleName // .data.name' "$resp")
    local role_description=$(safe_jq '.data.roleDescription // .data.description' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ 역할 상세 조회 성공"
      if [[ -n "$role_id" && "$role_id" != "null" ]]; then
        echo "  - Role ID: $role_id"
      fi
      if [[ -n "$role_name" && "$role_name" != "null" ]]; then
        echo "  - Role Name: $role_name"
      fi
      if [[ -n "$role_description" && "$role_description" != "null" ]]; then
        echo "  - Description: $role_description"
      fi
      return 0
    else
      echo "❌ 역할 상세 조회 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 역할명 중복 확인 테스트 함수
  test_role_name_check() {
    local resp http_code http_body
    
    # 테스트용 역할명 (기존에 존재하지 않는 이름 사용)
    local test_role_name="BQA_TEST_ROLE_$(date +%y%m%d)"
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/role/check/$test_role_name"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 확인 대상 Role Name: $test_role_name"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # GET 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (역할명 중복 확인): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local available=$(safe_jq '.data.available' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ 역할명 중복 확인 성공"
      if [[ "$available" == "true" ]]; then
        echo "  ✅ Role Name 사용 가능: $test_role_name"
      else
        echo "  ❌ Role Name 사용 불가: $test_role_name (이미 존재함)"
      fi
      return 0
    else
      echo "❌ 역할명 중복 확인 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 역할 생성 테스트 함수
  test_role_create() {
    local resp http_code http_body
    
    # 테스트용 역할명 (타임스탬프 포함하여 고유성 보장)
    local test_role_name="qa_admin_$(date +%y%m%d)"
    local test_role_description="admin권한"
    
    # Contrabass env.sh에서 BF_PROVIDER_ID 가져오기
    local provider_id=""
    
    if [[ -f "$CONTRA_ENV_FILE" ]]; then
      source "$CONTRA_ENV_FILE"
      provider_id="${BF_PROVIDER_ID:-}"
    fi
    
    # BF_PROVIDER_ID가 없으면 실패
    if [[ -z "$provider_id" ]]; then
      echo "❌ BF_PROVIDER_ID가 설정되지 않았습니다. common/env.sh를 확인하세요."
      return 1
    fi
    
    echo "→ 사용할 Provider ID: $provider_id"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # CONTRABASS providers API를 호출하여 해당 provider의 모든 tenant 가져오기
    echo "→ CONTRABASS providers API 호출 중..."
    local providers_url="$BF_DOMAIN/api/solution/providers/CONTRABASS"
    local curl_cmd="${CURL_PATH:-curl}"
    local providers_resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$providers_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    local providers_http_code=$(tail -n1 <<<"$providers_resp")
    local providers_http_body=$(sed '$d' <<<"$providers_resp")
    
    if [[ "$providers_http_code" -lt 200 || "$providers_http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (CONTRABASS providers 조회): 코드 $providers_http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$providers_http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    # 해당 provider 찾기
    local provider_count=$(safe_jq '.data[0].providers | length' "$providers_http_body")
    local target_provider_index=-1
    local i=0
    
    while [[ $i -lt $provider_count ]]; do
      local current_provider_id=$(safe_jq ".data[0].providers[$i].providerId" "$providers_http_body")
      if [[ "$current_provider_id" == "$provider_id" ]]; then
        target_provider_index=$i
        break
      fi
      ((i++))
    done
    
    if [[ $target_provider_index -eq -1 ]]; then
      echo "❌ Provider ID '$provider_id'를 찾을 수 없습니다."
      return 1
    fi
    
    # 해당 provider의 모든 tenant 가져오기
    local tenant_count=$(safe_jq ".data[0].providers[$target_provider_index].tenants | length" "$providers_http_body")
    
    if [[ -z "$tenant_count" || "$tenant_count" == "null" || "$tenant_count" == "0" ]]; then
      echo "❌ 해당 provider에 연결된 tenant가 없습니다."
      return 1
    fi
    
    echo "→ 발견된 Tenant 개수: $tenant_count"
    
    # tenantDatas 배열 생성 ("all-" 접두사 제외)
    local tenant_datas=""
    local j=0
    while [[ $j -lt $tenant_count ]]; do
      local tenant_id=$(safe_jq ".data[0].providers[$target_provider_index].tenants[$j].tenantId" "$providers_http_body")
      local tenant_name=$(safe_jq ".data[0].providers[$target_provider_index].tenants[$j].tenantName" "$providers_http_body")
      
      # "all-" 접두사가 있는 tenant는 제외
      if [[ -n "$tenant_id" && "$tenant_id" != "null" && ! "$tenant_id" =~ ^all- ]]; then
        echo "  - Tenant $((j+1)): $tenant_id ($tenant_name)"
        
        if [[ -n "$tenant_datas" ]]; then
          tenant_datas="${tenant_datas},"
        fi
        tenant_datas="${tenant_datas}{\"tenantId\":\"$tenant_id\",\"tenantRole\":\"MANAGE\"}"
      else
        if [[ "$tenant_id" =~ ^all- ]]; then
          echo "  - Tenant $((j+1)): $tenant_id ($tenant_name) [제외됨: all- 접두사]"
        fi
      fi
      
      ((j++))
    done
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/role"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 생성할 Role Name: $test_role_name"
    echo "→ Role Description: $test_role_description"
    
    # 요청 본문 생성
    local request_body=$(cat <<EOF
{
  "roleName": "$test_role_name",
  "roleDescription": "$test_role_description",
  "providerDatas": [
    {
      "providerId": "$provider_id",
      "solutionType": "CONTRABASS",
      "tenantDatas": [
        $tenant_datas
      ]
    }
  ]
}
EOF
)
    
    echo "→ 요청 본문:"
    echo "$request_body" | head -30 | sed 's/^/     /'
    
    # POST 요청 (인증 헤더 필요)
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X POST "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d "$request_body" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (역할 생성): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local role_id=$(safe_jq '.data.roleId // .data[0].roleId // ""' "$resp")
    local role_name=$(safe_jq '.data.roleName // .data[0].roleName // ""' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ 역할 생성 성공"
      if [[ -n "$role_id" && "$role_id" != "null" ]]; then
        echo "  ✅ Role ID: $role_id"
        echo "  ✅ Role Name: $role_name"
        echo "  ✅ Provider: $provider_id"
        echo "  ✅ Tenant 개수: $tenant_count (모두 MANAGE 권한)"
        # 생성된 roleId를 전역 변수로 저장 (나중에 수정/삭제 테스트에 사용)
        export CREATED_ADMIN_ROLE_ID="$role_id"
        return 0
      else
        echo "  ⚠️ 역할 생성은 성공했지만 roleId를 찾을 수 없습니다."
        echo "→ 응답 본문:"
        echo "$resp" | head -30
        return 0
      fi
    else
      echo "❌ 역할 생성 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # user 역할 생성 테스트 함수 (VIEW 권한)
  test_role_create_user() {
    local resp http_code http_body
    
    # user 역할명 (타임스탬프 포함하여 고유성 보장)
    local test_role_name="qa_user_$(date +%y%m%d)"
    local test_role_description=""
    
    # Contrabass env.sh에서 BF_PROVIDER_ID 가져오기
    local provider_id=""
    
    if [[ -f "$CONTRA_ENV_FILE" ]]; then
      source "$CONTRA_ENV_FILE"
      provider_id="${BF_PROVIDER_ID:-}"
    fi
    
    # BF_PROVIDER_ID가 없으면 실패
    if [[ -z "$provider_id" ]]; then
      echo "❌ BF_PROVIDER_ID가 설정되지 않았습니다. common/env.sh를 확인하세요."
      return 1
    fi
    
    echo "→ 사용할 Provider ID: $provider_id"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # CONTRABASS providers API를 호출하여 해당 provider의 모든 tenant 가져오기
    echo "→ CONTRABASS providers API 호출 중..."
    local providers_url="$BF_DOMAIN/api/solution/providers/CONTRABASS"
    local curl_cmd="${CURL_PATH:-curl}"
    local providers_resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$providers_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    local providers_http_code=$(tail -n1 <<<"$providers_resp")
    local providers_http_body=$(sed '$d' <<<"$providers_resp")
    
    if [[ "$providers_http_code" -lt 200 || "$providers_http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (CONTRABASS providers 조회): 코드 $providers_http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$providers_http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    # 해당 provider 찾기
    local provider_count=$(safe_jq '.data[0].providers | length' "$providers_http_body")
    local target_provider_index=-1
    local i=0
    
    while [[ $i -lt $provider_count ]]; do
      local current_provider_id=$(safe_jq ".data[0].providers[$i].providerId" "$providers_http_body")
      if [[ "$current_provider_id" == "$provider_id" ]]; then
        target_provider_index=$i
        break
      fi
      ((i++))
    done
    
    if [[ $target_provider_index -eq -1 ]]; then
      echo "❌ Provider ID '$provider_id'를 찾을 수 없습니다."
      return 1
    fi
    
    # 해당 provider의 모든 tenant 가져오기
    local tenant_count=$(safe_jq ".data[0].providers[$target_provider_index].tenants | length" "$providers_http_body")
    
    if [[ -z "$tenant_count" || "$tenant_count" == "null" || "$tenant_count" == "0" ]]; then
      echo "❌ 해당 provider에 연결된 tenant가 없습니다."
      return 1
    fi
    
    echo "→ 발견된 Tenant 개수: $tenant_count"
    
    # tenantDatas 배열 생성 (VIEW 권한, "all-" 접두사 제외)
    local tenant_datas=""
    local j=0
    while [[ $j -lt $tenant_count ]]; do
      local tenant_id=$(safe_jq ".data[0].providers[$target_provider_index].tenants[$j].tenantId" "$providers_http_body")
      local tenant_name=$(safe_jq ".data[0].providers[$target_provider_index].tenants[$j].tenantName" "$providers_http_body")
      
      # "all-" 접두사가 있는 tenant는 제외
      if [[ -n "$tenant_id" && "$tenant_id" != "null" && ! "$tenant_id" =~ ^all- ]]; then
        echo "  - Tenant $((j+1)): $tenant_id ($tenant_name) - VIEW 권한"
        
        if [[ -n "$tenant_datas" ]]; then
          tenant_datas="${tenant_datas},"
        fi
        tenant_datas="${tenant_datas}{\"tenantId\":\"$tenant_id\",\"tenantRole\":\"VIEW\"}"
      else
        if [[ "$tenant_id" =~ ^all- ]]; then
          echo "  - Tenant $((j+1)): $tenant_id ($tenant_name) [제외됨: all- 접두사]"
        fi
      fi
      
      ((j++))
    done
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/role"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 생성할 Role Name: $test_role_name"
    echo "→ Role Description: (빈 문자열)"
    
    # 요청 본문 생성
    local request_body=$(cat <<EOF
{
  "roleName": "$test_role_name",
  "roleDescription": "$test_role_description",
  "providerDatas": [
    {
      "providerId": "$provider_id",
      "solutionType": "CONTRABASS",
      "tenantDatas": [
        $tenant_datas
      ]
    }
  ]
}
EOF
)
    
    echo "→ 요청 본문:"
    echo "$request_body" | head -30 | sed 's/^/     /'
    
    # POST 요청 (인증 헤더 필요)
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X POST "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d "$request_body" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (user 역할 생성): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local role_id=$(safe_jq '.data.roleId // .data[0].roleId // ""' "$resp")
    local role_name=$(safe_jq '.data.roleName // .data[0].roleName // ""' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ user 역할 생성 성공"
      if [[ -n "$role_id" && "$role_id" != "null" ]]; then
        echo "  ✅ Role ID: $role_id"
        echo "  ✅ Role Name: $role_name"
        echo "  ✅ Provider: $provider_id"
        echo "  ✅ Tenant 개수: $tenant_count (모두 VIEW 권한)"
        # 생성된 roleId를 전역 변수로 저장
        export CREATED_USER_ROLE_ID="$role_id"
        return 0
      else
        echo "  ⚠️ 역할 생성은 성공했지만 roleId를 찾을 수 없습니다."
        echo "→ 응답 본문:"
        echo "$resp" | head -30
        return 0
      fi
    else
      echo "❌ user 역할 생성 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 역할 수정 테스트 함수
  test_role_update() {
    local resp http_code http_body
    
    # 생성한 역할의 roleId 확인
    if [[ -z "${CREATED_ADMIN_ROLE_ID:-}" ]]; then
      echo "❌ 수정할 역할이 없습니다. 먼저 역할을 생성하세요."
      return 1
    fi
    
    local role_id="$CREATED_ADMIN_ROLE_ID"
    
    # 수정할 역할명 (접미사 추가)
    local original_role_name="qa_admin_$(date +%y%m%d)"
    local updated_role_name="${original_role_name}_update"
    local updated_role_description="admin권한"
    
    # Contrabass env.sh에서 BF_PROVIDER_ID 가져오기
    local provider_id=""
    
    if [[ -f "$CONTRA_ENV_FILE" ]]; then
      source "$CONTRA_ENV_FILE"
      provider_id="${BF_PROVIDER_ID:-}"
    fi
    
    # BF_PROVIDER_ID가 없으면 실패
    if [[ -z "$provider_id" ]]; then
      echo "❌ BF_PROVIDER_ID가 설정되지 않았습니다. common/env.sh를 확인하세요."
      return 1
    fi
    
    echo "→ 수정할 Role ID: $role_id"
    echo "→ 수정할 Provider ID: $provider_id"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # CONTRABASS providers API를 호출하여 해당 provider의 모든 tenant 가져오기
    echo "→ CONTRABASS providers API 호출 중..."
    local providers_url="$BF_DOMAIN/api/solution/providers/CONTRABASS"
    local curl_cmd="${CURL_PATH:-curl}"
    local providers_resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$providers_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    local providers_http_code=$(tail -n1 <<<"$providers_resp")
    local providers_http_body=$(sed '$d' <<<"$providers_resp")
    
    if [[ "$providers_http_code" -lt 200 || "$providers_http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (CONTRABASS providers 조회): 코드 $providers_http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$providers_http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    # 해당 provider 찾기
    local provider_count=$(safe_jq '.data[0].providers | length' "$providers_http_body")
    local target_provider_index=-1
    local i=0
    
    while [[ $i -lt $provider_count ]]; do
      local current_provider_id=$(safe_jq ".data[0].providers[$i].providerId" "$providers_http_body")
      if [[ "$current_provider_id" == "$provider_id" ]]; then
        target_provider_index=$i
        break
      fi
      ((i++))
    done
    
    if [[ $target_provider_index -eq -1 ]]; then
      echo "❌ Provider ID '$provider_id'를 찾을 수 없습니다."
      return 1
    fi
    
    # 해당 provider의 모든 tenant 가져오기
    local tenant_count=$(safe_jq ".data[0].providers[$target_provider_index].tenants | length" "$providers_http_body")
    
    if [[ -z "$tenant_count" || "$tenant_count" == "null" || "$tenant_count" == "0" ]]; then
      echo "❌ 해당 provider에 연결된 tenant가 없습니다."
      return 1
    fi
    
    echo "→ 발견된 Tenant 개수: $tenant_count"
    
    # tenantDatas 배열 생성 (MANAGE 권한 유지, "all-" 접두사 제외)
    local tenant_datas=""
    local j=0
    while [[ $j -lt $tenant_count ]]; do
      local tenant_id=$(safe_jq ".data[0].providers[$target_provider_index].tenants[$j].tenantId" "$providers_http_body")
      local tenant_name=$(safe_jq ".data[0].providers[$target_provider_index].tenants[$j].tenantName" "$providers_http_body")
      
      # "all-" 접두사가 있는 tenant는 제외
      if [[ -n "$tenant_id" && "$tenant_id" != "null" && ! "$tenant_id" =~ ^all- ]]; then
        echo "  - Tenant $((j+1)): $tenant_id ($tenant_name)"
        
        if [[ -n "$tenant_datas" ]]; then
          tenant_datas="${tenant_datas},"
        fi
        tenant_datas="${tenant_datas}{\"tenantId\":\"$tenant_id\",\"tenantRole\":\"MANAGE\"}"
      else
        if [[ "$tenant_id" =~ ^all- ]]; then
          echo "  - Tenant $((j+1)): $tenant_id ($tenant_name) [제외됨: all- 접두사]"
        fi
      fi
      
      ((j++))
    done
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/role/$role_id"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 수정할 Role Name: $updated_role_name"
    echo "→ Role Description: $updated_role_description"
    
    # 요청 본문 생성
    local request_body=$(cat <<EOF
{
  "roleName": "$updated_role_name",
  "roleDescription": "$updated_role_description",
  "providerDatas": [
    {
      "providerId": "$provider_id",
      "solutionType": "CONTRABASS",
      "tenantDatas": [
        $tenant_datas
      ]
    }
  ]
}
EOF
)
    
    echo "→ 요청 본문:"
    echo "$request_body" | head -30 | sed 's/^/     /'
    
    # PUT 요청 (인증 헤더 필요, 타임아웃 30초)
    echo "→ API 요청 전송 중..."
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      --max-time 30 \
      -X PUT "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d "$request_body" \
      -k -L 2>&1)
    
    local curl_exit_code=$?
    
    if [[ $curl_exit_code -ne 0 ]]; then
      echo "❌ curl 요청 실패 (exit code: $curl_exit_code)" >&2
      echo "   → 응답 내용:" >&2
      echo "$resp" | head -30 | sed 's/^/     /' >&2
      return 1
    fi
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    echo "→ HTTP 응답 코드: $http_code"
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (역할 수정): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 본문 확인
    if [[ -z "$resp" || "$resp" == "null" ]]; then
      echo "⚠️ 응답 본문이 비어있습니다. HTTP 코드만 확인: $http_code"
      if [[ "$http_code" == "200" || "$http_code" == "201" || "$http_code" == "204" ]]; then
        echo "→ HTTP 성공 코드이므로 역할 수정 성공으로 처리"
        return 0
      else
        return 1
      fi
    fi
    
    # 응답 검증
    echo "→ 응답 본문 확인 중..."
    
    # 응답 본문이 유효한 JSON인지 확인
    if ! echo "$resp" | jq empty 2>/dev/null; then
      echo "⚠️ 응답 본문이 유효한 JSON이 아닙니다."
      echo "→ 응답 본문 (처음 100자):"
      echo "$resp" | head -c 100
      echo ""
      # HTTP 코드가 성공이면 성공으로 처리
      if [[ "$http_code" == "200" || "$http_code" == "201" ]]; then
        echo "→ HTTP 성공 코드이므로 역할 수정 성공으로 처리"
        return 0
      else
        return 1
      fi
    fi
    
    local return_code=$(safe_jq '.returnCode' "$resp")
    local updated_role_id=$(safe_jq '.data.roleId // ""' "$resp")
    local updated_role_name_result=$(safe_jq '.data.roleName // ""' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    # returnCode가 없거나 200/201이면 성공
    if [[ -z "$return_code" || "$return_code" == "null" ]]; then
      if [[ "$http_code" == "200" || "$http_code" == "201" ]]; then
        echo "→ HTTP 성공 코드이므로 역할 수정 성공으로 처리"
        return 0
      fi
    fi
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ 역할 수정 성공"
      if [[ -n "$updated_role_id" && "$updated_role_id" != "null" ]]; then
        echo "  ✅ Role ID: $updated_role_id"
        echo "  ✅ Role Name: $updated_role_name_result"
        echo "  ✅ Provider: $provider_id"
        echo "  ✅ Tenant 개수: $tenant_count (모두 MANAGE 권한)"
        return 0
      else
        echo "  ⚠️ 역할 수정은 성공했지만 roleId를 찾을 수 없습니다."
        echo "→ 응답 본문:"
        echo "$resp" | head -30
        return 0
      fi
    else
      echo "❌ 역할 수정 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 역할 부여 테스트 함수 (admin 역할을 사용자에게 부여)
  test_role_assign_admin() {
    local resp http_code http_body
    
    # 부여할 Role ID (생성한 admin 역할)
    local target_role_id="${CREATED_ADMIN_ROLE_ID:-}"
    
    if [[ -z "$target_role_id" ]]; then
      echo "❌ 부여할 Role ID (CREATED_ADMIN_ROLE_ID)가 설정되지 않았습니다. 역할 생성을 먼저 실행하세요."
      return 1
    fi
    
    # 부여받을 계정 ID (사용자 계정)
    local target_user_id="${BF_USER_USER_ID:-}"
    
    if [[ -z "$target_user_id" ]]; then
      echo "❌ 부여받을 계정 ID (BF_USER_USER_ID)가 설정되지 않았습니다. env.sh를 확인하세요."
      return 1
    fi
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/role/user/$target_role_id"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 부여할 Role ID: $target_role_id (admin 역할)"
    echo "→ 부여받을 계정 ID: $target_user_id (사용자 계정)"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # 요청 본문 생성
    local request_body=$(cat <<EOF
{
  "userIds": ["$target_user_id"]
}
EOF
)
    
    echo "→ 요청 본문:"
    echo "$request_body" | sed 's/^/     /'
    
    # POST 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X POST "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d "$request_body" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (admin 역할 부여): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local user_count=$(safe_jq '.data | length' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ admin 역할을 사용자에게 부여 성공"
      if [[ -n "$user_count" && "$user_count" != "null" && "$user_count" != "0" ]]; then
        echo "  ✅ 부여된 계정 개수: $user_count"
        
        # 부여된 계정 정보 출력
        local i=0
        while [[ $i -lt $user_count ]]; do
          local user_id=$(safe_jq ".data[$i].userId" "$resp")
          local user_name=$(safe_jq ".data[$i].userName" "$resp")
          local granted_at=$(safe_jq ".data[$i].grantedAt" "$resp")
          
          echo "  - 계정 $((i+1)):"
          echo "    User ID: $user_id"
          if [[ -n "$user_name" && "$user_name" != "null" ]]; then
            echo "    User Name: $user_name"
          fi
          if [[ -n "$granted_at" && "$granted_at" != "null" ]]; then
            echo "    부여 시간: $granted_at"
          fi
          ((i++))
        done
      fi
      return 0
    else
      echo "❌ admin 역할 부여 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 역할 부여 테스트 함수 (user 역할을 사용자에게 부여)
  test_audit_log_list() {
    local resp http_code http_body
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/audit/list"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 조회 조건: keyword=['info'], size=10, page=0"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # 요청 본문 생성
    local request_body=$(cat <<EOF
{
  "page": 0,
  "size": 10,
  "keyword": ["info"],
  "columnFilters": {},
  "sortColumn": null,
  "sortDirection": "asc"
}
EOF
)
    
    echo "→ 요청 본문:"
    echo "$request_body" | sed 's/^/     /'
    
    # POST 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X POST "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d "$request_body" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (감사로그 조회): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local status=$(safe_jq '.status' "$resp")
    local message=$(safe_jq '.message' "$resp")
    
    echo "→ 결과코드: $return_code"
    echo "→ 상태: $status"
    if [[ -n "$message" && "$message" != "null" ]]; then
      echo "→ 메시지: $message"
    fi
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      # 페이지네이션 정보 (최상위 레벨)
      local total_items=$(safe_jq '.totalItemsCount // 0' "$resp")
      local total_pages=$(safe_jq '.totalPageCount // 0' "$resp")
      local current_page=$(safe_jq '.currentPageNumber // 0' "$resp")
      
      # data 배열 확인
      local log_count=$(safe_jq '.data | length' "$resp")
      
      echo "→ 조회 결과:"
      if [[ -n "$total_items" && "$total_items" != "0" ]]; then
        echo "  - 총 개수: $total_items"
      fi
      if [[ -n "$total_pages" && "$total_pages" != "0" ]]; then
        echo "  - 총 페이지: $total_pages"
      fi
      if [[ -n "$current_page" && "$current_page" != "null" ]]; then
        echo "  - 현재 페이지: $current_page"
      fi
      echo "  - 현재 페이지 항목 수: $log_count"
      
      # 감사로그 항목 출력
      if [[ "$log_count" -gt 0 ]]; then
        echo ""
        echo "→ 감사로그 항목 ($log_count개):"
        
        local i=0
        while [[ $i -lt $log_count ]]; do
          local log_item=$(safe_jq ".data[$i]" "$resp")
          local log_id=$(safe_jq '.id' "$log_item")
          local occur_at=$(safe_jq '.occurAt' "$log_item")
          local log_level=$(safe_jq '.logLevel' "$log_item")
          local log_message=$(safe_jq '.message' "$log_item")
          local solution_type=$(safe_jq '.solutionType' "$log_item")
          local operated_by=$(safe_jq '.operatedBy' "$log_item")
          local request_method=$(safe_jq '.requestMethod' "$log_item")
          local response_status=$(safe_jq '.responseStatus' "$log_item")
          
          # Provider 정보
          local provider_count=$(safe_jq '.providers | length' "$log_item")
          local provider_info=""
          if [[ "$provider_count" -gt 0 ]]; then
            local provider_name=$(safe_jq '.providers[0].providerName' "$log_item")
            local tenant_count=$(safe_jq '.providers[0].tenants | length' "$log_item")
            if [[ "$tenant_count" -gt 0 ]]; then
              local tenant_name=$(safe_jq '.providers[0].tenants[0].tenantName' "$log_item")
              provider_info="$provider_name / $tenant_name"
            else
              provider_info="$provider_name"
            fi
          fi
          
          echo ""
          echo "  [로그 $((i+1))]"
          if [[ -n "$log_id" && "$log_id" != "null" ]]; then
            echo "    ID: $log_id"
          fi
          if [[ -n "$occur_at" && "$occur_at" != "null" ]]; then
            echo "    발생 시간: $occur_at"
          fi
          if [[ -n "$log_level" && "$log_level" != "null" ]]; then
            echo "    로그 레벨: $log_level"
          fi
          if [[ -n "$log_message" && "$log_message" != "null" ]]; then
            echo "    메시지: $log_message"
          fi
          if [[ -n "$solution_type" && "$solution_type" != "null" ]]; then
            echo "    솔루션 타입: $solution_type"
          fi
          if [[ -n "$provider_info" && "$provider_info" != "null" ]]; then
            echo "    Provider/Tenant: $provider_info"
          fi
          if [[ -n "$operated_by" && "$operated_by" != "null" ]]; then
            echo "    실행자: $operated_by"
          fi
          if [[ -n "$request_method" && "$request_method" != "null" ]]; then
            echo "    요청 메서드: $request_method"
          fi
          if [[ -n "$response_status" && "$response_status" != "null" ]]; then
            echo "    응답 상태: $response_status"
          fi
          
          ((i++))
        done
      else
        echo "  → 조회된 감사로그가 없습니다."
      fi
      
      return 0
    else
      echo "❌ 감사로그 조회 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 최근 접속 로그 조회 테스트 함수 (최근 10개)
  test_access_log_recent() {
    local resp http_code http_body
    
    # BF API 엔드포인트 생성 (페이징: page=0, size=10)
    local bf_api_url="$BF_DOMAIN/api/user/access-log/page?page=0&size=10"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 조회: 최근 10개 접속 로그"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # GET 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (접속 로그 조회): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local status=$(safe_jq '.status' "$resp")
    local message=$(safe_jq '.message' "$resp")
    
    echo "→ 결과코드: $return_code"
    if [[ -n "$status" && "$status" != "null" ]]; then
      echo "→ 상태: $status"
    fi
    if [[ -n "$message" && "$message" != "null" ]]; then
      echo "→ 메시지: $message"
    fi
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      # data 배열 확인
      local log_count=$(safe_jq '.data | length' "$resp")
      
      # log_count가 비어있거나 null인 경우 0으로 설정
      if [[ -z "$log_count" || "$log_count" == "null" ]]; then
        log_count=0
      fi
      
      echo "→ 조회 결과: 최근 ${log_count}개 접속 로그"
      
      # 접속 로그 항목 출력
      if [[ "$log_count" -gt 0 ]]; then
        echo ""
        echo "→ 접속 로그 항목:"
        
        local i=0
        while [[ $i -lt $log_count ]]; do
          local log_item=$(safe_jq ".data[$i]" "$resp")
          local user_id=$(safe_jq '.userId' "$log_item")
          local log_type=$(safe_jq '.type' "$log_item")
          local log_status=$(safe_jq '.status' "$log_item")
          local log_result=$(safe_jq '.result' "$log_item")
          local timestamp=$(safe_jq '.timestamp' "$log_item")
          local user_deleted=$(safe_jq '.userDeletedFlag' "$log_item")
          
          echo ""
          echo "  [로그 $((i+1))]"
          if [[ -n "$user_id" && "$user_id" != "null" ]]; then
            echo "    사용자 ID: $user_id"
          fi
          if [[ -n "$log_type" && "$log_type" != "null" ]]; then
            echo "    계정 타입: $log_type"
          fi
          if [[ -n "$log_status" && "$log_status" != "null" ]]; then
            # LOGIN/LOGOUT을 한글로 표시
            if [[ "$log_status" == "LOGIN" ]]; then
              echo "    상태: 로그인"
            elif [[ "$log_status" == "LOGOUT" ]]; then
              echo "    상태: 로그아웃"
            else
              echo "    상태: $log_status"
            fi
          fi
          if [[ -n "$log_result" && "$log_result" != "null" ]]; then
            # SUCCESS/FAIL을 한글로 표시
            if [[ "$log_result" == "SUCCESS" ]]; then
              echo "    결과: 성공"
            elif [[ "$log_result" == "FAIL" ]]; then
              echo "    결과: 실패"
            else
              echo "    결과: $log_result"
            fi
          fi
          if [[ -n "$timestamp" && "$timestamp" != "null" ]]; then
            echo "    시간: $timestamp"
          fi
          if [[ -n "$user_deleted" && "$user_deleted" != "null" && "$user_deleted" == "true" ]]; then
            echo "    ⚠️  삭제된 사용자"
          fi
          
          ((i++))
        done
      else
        echo "  → 조회된 접속 로그가 없습니다."
      fi
      
      return 0
    else
      echo "❌ 접속 로그 조회 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 최근 알림 조회 테스트 함수 (최근 10개)
  test_notification_recent() {
    local resp http_code http_body
    
    # BF API 엔드포인트 생성 (페이징: pageNumber=0, pageSize=10)
    local bf_api_url="$BF_DOMAIN/api/notification?pageNumber=0&pageSize=10"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 조회: 최근 10개 알림"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # GET 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (알림 조회): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local status=$(safe_jq '.status' "$resp")
    local message=$(safe_jq '.message' "$resp")
    
    echo "→ 결과코드: $return_code"
    if [[ -n "$status" && "$status" != "null" ]]; then
      echo "→ 상태: $status"
    fi
    if [[ -n "$message" && "$message" != "null" ]]; then
      echo "→ 메시지: $message"
    fi
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      # data 배열 확인
      local notification_count=$(safe_jq '.data | length' "$resp")
      
      # notification_count가 비어있거나 null인 경우 0으로 설정
      if [[ -z "$notification_count" || "$notification_count" == "null" ]]; then
        notification_count=0
      fi
      
      echo "→ 조회 결과: 최근 ${notification_count}개 알림"
      
      # 알림 항목 출력
      if [[ "$notification_count" -gt 0 ]]; then
        echo ""
        echo "→ 알림 항목:"
        
        local i=0
        while [[ $i -lt $notification_count ]]; do
          local notification_item=$(safe_jq ".data[$i]" "$resp")
          local notification_id=$(safe_jq '.notificationId' "$notification_item")
          local solution=$(safe_jq '.solution' "$notification_item")
          local notification_status=$(safe_jq '.status' "$notification_item")
          local provider_id=$(safe_jq '.providerId' "$notification_item")
          local provider_name=$(safe_jq '.providerName' "$notification_item")
          local tenant_id=$(safe_jq '.tenantId' "$notification_item")
          local tenant_name=$(safe_jq '.tenantName' "$notification_item")
          local notification_message=$(safe_jq '.message' "$notification_item")
          local redirect_url=$(safe_jq '.redirectUrl' "$notification_item")
          local created_by=$(safe_jq '.createdBy' "$notification_item")
          local created_at=$(safe_jq '.createdAt' "$notification_item")
          local updated_at=$(safe_jq '.updatedAt' "$notification_item")
          local is_read=$(safe_jq '.isRead' "$notification_item")
          
          echo ""
          echo "  [알림 $((i+1))]"
          if [[ -n "$notification_id" && "$notification_id" != "null" ]]; then
            echo "    알림 ID: $notification_id"
          fi
          if [[ -n "$solution" && "$solution" != "null" ]]; then
            echo "    솔루션: $solution"
          fi
          if [[ -n "$notification_status" && "$notification_status" != "null" ]]; then
            # 상태를 한글로 표시
            if [[ "$notification_status" == "SUCCESS" ]]; then
              echo "    상태: 성공"
            elif [[ "$notification_status" == "FAIL" ]]; then
              echo "    상태: 실패"
            else
              echo "    상태: $notification_status"
            fi
          fi
          if [[ -n "$provider_name" && "$provider_name" != "null" ]]; then
            if [[ -n "$tenant_name" && "$tenant_name" != "null" ]]; then
              echo "    Provider/Tenant: $provider_name / $tenant_name"
            else
              echo "    Provider: $provider_name"
            fi
          elif [[ -n "$provider_id" && "$provider_id" != "null" ]]; then
            if [[ -n "$tenant_id" && "$tenant_id" != "null" ]]; then
              echo "    Provider ID/Tenant ID: $provider_id / $tenant_id"
            else
              echo "    Provider ID: $provider_id"
            fi
          fi
          if [[ -n "$notification_message" && "$notification_message" != "null" ]]; then
            echo "    메시지: $notification_message"
          fi
          if [[ -n "$created_at" && "$created_at" != "null" ]]; then
            echo "    생성 시간: $created_at"
          fi
          if [[ -n "$created_by" && "$created_by" != "null" ]]; then
            echo "    생성자: $created_by"
          fi
          if [[ -n "$is_read" && "$is_read" != "null" ]]; then
            # 읽음 여부를 한글로 표시
            if [[ "$is_read" == "true" ]]; then
              echo "    읽음 여부: 읽음"
            else
              echo "    읽음 여부: 안 읽음"
            fi
          fi
          if [[ -n "$redirect_url" && "$redirect_url" != "null" ]]; then
            echo "    리다이렉트 URL: $redirect_url"
          fi
          
          ((i++))
        done
      else
        echo "  → 조회된 알림이 없습니다."
      fi
      
      return 0
    else
      echo "❌ 알림 조회 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 실시간 알림 끄기 테스트 함수
  test_notification_disable() {
    local resp http_code http_body
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/user/notification"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 작업: 실시간 알림 끄기 (OFF)"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # 요청 본문 생성 (알림 끄기)
    local request_body=$(cat <<EOF
{
  "notification": false
}
EOF
)
    
    echo "→ 요청 본문:"
    echo "$request_body" | sed 's/^/     /'
    
    # PUT 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X PUT "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d "$request_body" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (알림 끄기): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local status=$(safe_jq '.status' "$resp")
    local message=$(safe_jq '.message' "$resp")
    local notification_setting=$(safe_jq '.data.notification' "$resp")
    local user_id=$(safe_jq '.data.userId' "$resp")
    
    echo "→ 결과코드: $return_code"
    if [[ -n "$status" && "$status" != "null" ]]; then
      echo "→ 상태: $status"
    fi
    if [[ -n "$message" && "$message" != "null" ]]; then
      echo "→ 메시지: $message"
    fi
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ 알림 설정 변경 결과:"
      if [[ -n "$user_id" && "$user_id" != "null" ]]; then
        echo "  - 사용자 ID: $user_id"
      fi
      if [[ -n "$notification_setting" && "$notification_setting" != "null" ]]; then
        if [[ "$notification_setting" == "false" ]]; then
          echo "  - 실시간 알림: 끔 (OFF)"
          echo "✅ 실시간 알림이 성공적으로 꺼졌습니다."
        else
          echo "  - 실시간 알림: 켜짐 (ON)"
          echo "⚠️  알림 설정이 예상과 다릅니다. (false가 아닌 $notification_setting)"
        fi
      else
        echo "  - 실시간 알림 설정: 확인 불가"
      fi
      
      return 0
    else
      echo "❌ 알림 끄기 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  test_role_assign_user() {
    local resp http_code http_body
    
    # 부여할 Role ID (생성한 user 역할)
    local target_role_id="${CREATED_USER_ROLE_ID:-}"
    
    if [[ -z "$target_role_id" ]]; then
      echo "❌ 부여할 Role ID (CREATED_USER_ROLE_ID)가 설정되지 않았습니다. 역할 생성을 먼저 실행하세요."
      return 1
    fi
    
    # 부여받을 계정 ID (사용자 계정)
    local target_user_id="${BF_USER_USER_ID:-}"
    
    if [[ -z "$target_user_id" ]]; then
      echo "❌ 부여받을 계정 ID (BF_USER_USER_ID)가 설정되지 않았습니다. env.sh를 확인하세요."
      return 1
    fi
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/role/user/$target_role_id"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 부여할 Role ID: $target_role_id (user 역할)"
    echo "→ 부여받을 계정 ID: $target_user_id (사용자 계정)"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # 요청 본문 생성
    local request_body=$(cat <<EOF
{
  "userIds": ["$target_user_id"]
}
EOF
)
    
    echo "→ 요청 본문:"
    echo "$request_body" | sed 's/^/     /'
    
    # POST 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X POST "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d "$request_body" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (user 역할 부여): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local user_count=$(safe_jq '.data | length' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ user 역할을 사용자에게 부여 성공"
      if [[ -n "$user_count" && "$user_count" != "null" && "$user_count" != "0" ]]; then
        echo "  ✅ 부여된 계정 개수: $user_count"
        
        # 부여된 계정 정보 출력
        local i=0
        while [[ $i -lt $user_count ]]; do
          local user_id=$(safe_jq ".data[$i].userId" "$resp")
          local user_name=$(safe_jq ".data[$i].userName" "$resp")
          local granted_at=$(safe_jq ".data[$i].grantedAt" "$resp")
          
          echo "  - 계정 $((i+1)):"
          echo "    User ID: $user_id"
          if [[ -n "$user_name" && "$user_name" != "null" ]]; then
            echo "    User Name: $user_name"
          fi
          if [[ -n "$granted_at" && "$granted_at" != "null" ]]; then
            echo "    부여 시간: $granted_at"
          fi
          ((i++))
        done
      fi
      return 0
    else
      echo "❌ user 역할 부여 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 해당 역할을 가진 계정 목록 조회 테스트 함수
  test_role_user_list() {
    local resp http_code http_body
    
    # 조회할 Role ID (부여한 admin 역할)
    local target_role_id="${CREATED_ADMIN_ROLE_ID:-}"
    
    if [[ -z "$target_role_id" ]]; then
      echo "❌ 조회할 Role ID (CREATED_ADMIN_ROLE_ID)가 설정되지 않았습니다. 역할 생성을 먼저 실행하세요."
      return 1
    fi
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/role/user/$target_role_id"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 조회 대상 Role ID: $target_role_id"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # GET 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X GET "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (해당 역할을 가진 계정 목록 조회): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local user_count=$(safe_jq '.data | length' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" ]]; then
      echo "→ 해당 역할을 가진 계정 목록 조회 성공"
      
      if [[ -n "$user_count" && "$user_count" != "null" && "$user_count" != "0" ]]; then
        echo "  ✅ 계정 개수: $user_count"
        
        # 계정 정보 출력
        local i=0
        while [[ $i -lt $user_count ]]; do
          local user_id=$(safe_jq ".data[$i].userId" "$resp")
          local user_name=$(safe_jq ".data[$i].userName" "$resp")
          local email=$(safe_jq ".data[$i].email" "$resp")
          local granted_at=$(safe_jq ".data[$i].grantedAt" "$resp")
          
          echo "  - 계정 $((i+1)):"
          echo "    User ID: $user_id"
          if [[ -n "$user_name" && "$user_name" != "null" ]]; then
            echo "    User Name: $user_name"
          fi
          if [[ -n "$email" && "$email" != "null" ]]; then
            echo "    Email: $email"
          fi
          if [[ -n "$granted_at" && "$granted_at" != "null" ]]; then
            echo "    부여 시간: $granted_at"
          fi
          ((i++))
        done
        return 0
      else
        echo "  ⚠️ 해당 역할을 가진 계정이 없습니다."
        return 0  # 계정이 없어도 성공으로 처리
      fi
    else
      echo "❌ 해당 역할을 가진 계정 목록 조회 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 역할 회수 테스트 함수 (사용자에서 admin 역할 회수)
  test_role_revoke() {
    local resp http_code http_body
    
    # 회수할 계정 ID (사용자 계정)
    local target_user_id="${BF_USER_USER_ID:-}"
    
    if [[ -z "$target_user_id" ]]; then
      echo "❌ 회수할 계정 ID (BF_USER_USER_ID)가 설정되지 않았습니다. env.sh를 확인하세요."
      return 1
    fi
    
    echo "→ 회수할 계정 ID: $target_user_id (사용자 계정)"
    echo "→ 회수할 역할: admin 역할"
    
    # BF API 엔드포인트 생성
    local bf_api_url="$BF_DOMAIN/api/role/user"
    
    echo "→ API URL: $bf_api_url"
    echo "→ 회수할 계정 ID: $target_user_id"
    
    # ACCESS_TOKEN 확인
    if [[ -z "$ACCESS_TOKEN" ]]; then
      echo "❌ ACCESS_TOKEN이 설정되지 않았습니다."
      return 1
    fi
    
    # 요청 본문 생성
    local request_body=$(cat <<EOF
{
  "userIds": ["$target_user_id"]
}
EOF
)
    
    echo "→ 요청 본문:"
    echo "$request_body" | sed 's/^/     /'
    
    # DELETE 요청 (인증 헤더 필요)
    local curl_cmd="${CURL_PATH:-curl}"
    resp=$($curl_cmd -s -w '\n%{http_code}' \
      -X DELETE "$bf_api_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d "$request_body" \
      -k -L 2>/dev/null)
    
    http_code=$(tail -n1 <<<"$resp")
    http_body=$(sed '$d' <<<"$resp")
    
    if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
      echo "❌ HTTP 실패 (역할 회수): 코드 $http_code" >&2
      echo "   → 응답 내용:" >&2
      echo "$http_body" | head -20 | sed 's/^/     /' >&2
      return 1
    fi
    
    resp="$http_body"
    
    # HTTP 204 (No Content)는 성공으로 처리
    if [[ "$http_code" == "204" ]]; then
      echo "→ HTTP 코드: 204 (No Content)"
      echo "→ 역할 회수 성공"
      return 0
    fi
    
    # 응답 검증
    local return_code=$(safe_jq '.returnCode' "$resp")
    local revoked_count=$(safe_jq '.data | length' "$resp")
    
    echo "→ 결과코드: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "201" || "$return_code" == "204" ]]; then
      echo "→ 역할 회수 성공"
      if [[ -n "$revoked_count" && "$revoked_count" != "null" && "$revoked_count" != "0" ]]; then
        echo "  ✅ 회수된 계정 개수: $revoked_count"
        
        # 회수된 계정 정보 출력
        local i=0
        while [[ $i -lt $revoked_count ]]; do
          local user_id=$(safe_jq ".data[$i].userId" "$resp")
          local user_name=$(safe_jq ".data[$i].userName" "$resp")
          local user_type=$(safe_jq ".data[$i].userType" "$resp")
          local role_id=$(safe_jq ".data[$i].roleId" "$resp")
          local role_name=$(safe_jq ".data[$i].roleName" "$resp")
          
          echo "  - 계정 $((i+1)):"
          echo "    User ID: $user_id"
          if [[ -n "$user_name" && "$user_name" != "null" ]]; then
            echo "    User Name: $user_name"
          fi
          if [[ -n "$user_type" && "$user_type" != "null" ]]; then
            echo "    User Type: $user_type"
          fi
          if [[ -n "$role_id" && "$role_id" != "null" ]]; then
            echo "    Role ID: $role_id"
          fi
          if [[ -n "$role_name" && "$role_name" != "null" ]]; then
            echo "    Role Name: $role_name"
          fi
          ((i++))
        done
      fi
      return 0
    else
      echo "❌ 역할 회수 실패"
      echo "→ 응답 본문:"
      echo "$resp" | head -20
      return 1
    fi
  }

  # 테스트 실행
  try_step "🔐 [1] 관리자 로그인 확인" test_login_api
  try_step "👤 [2] 마이페이지 조회" test_my_page_api
  try_step "⚙️ [3] 시작 화면 설정 저장" test_first_page_setting
  try_step "✅ [4] 시작 화면 설정 반영 확인" test_first_page_verification
  try_step "🔗 [5] CONTRABASS 연결 관리 확인" test_contrabass_providers
  try_step "📦 [6] 설치된 솔루션 정보 조회" test_installed_solutions
  try_step "👥 [7] 계정 목록 조회" test_user_list
  try_step "👤 [8] 계정 상세 조회" test_user_detail
  try_step "🎭 [9] 역할 목록 조회" test_role_list
  try_step "🎯 [10] 역할 상세 조회" test_role_detail
  try_step "🔍 [11] 역할명 중복 확인" test_role_name_check
  try_step "➕ [12] 역할 생성 (admin)" test_role_create
  try_step "👤 [13] 역할 생성 (user)" test_role_create_user
  try_step "✏️ [14] 역할 수정" test_role_update
  try_step "🎁 [15] admin 역할을 사용자에게 부여" test_role_assign_admin
  try_step "📋 [16] 해당 역할을 가진 계정 목록 조회" test_role_user_list
  try_step "🔙 [17] 사용자에서 admin 역할 회수" test_role_revoke
  try_step "🎁 [18] user 역할을 사용자에게 부여" test_role_assign_user
  try_step "📋 [19] 감사로그 조회 (info 키워드, 10개)" test_audit_log_list
  try_step "📝 [20] 최근 접속 로그 조회 (최근 10개)" test_access_log_recent
  try_step "🔔 [21] 최근 알림 조회 (최근 10개)" test_notification_recent
  try_step "🔕 [22] 실시간 알림 끄기" test_notification_disable

  # 결과 요약
  echo
  current_time=$(date '+%Y-%m-%d %H:%M:%S')
  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))
  local hours=$((elapsed / 3600))
  local minutes=$(((elapsed % 3600) / 60))
  local seconds=$((elapsed % 60))

  if (( total > 0 )); then
    success_rate=$(( success * 100 / total ))
    total_line=$(printf "%-15s : %2d ( ** Success Rate: %d%%)" "Total" "$total" "$success_rate")
  else
    total_line=$(printf "%-15s : %2d" "Total" "$total")
  fi

  echo "=🛠️ BF 3.0.4.33 관리자 로그인 테스트 요약 ==================="
  echo "Timestamp       : $current_time"
  printf "%-15s : %02d:%02d:%02d\n" "Elapsed Time" "$hours" "$minutes" "$seconds"
  echo "$total_line"
  printf "%-15s : %2d\n" "Passed" "$success"
  printf "%-15s : %2d\n" "Failed" "$fail"
  
  if (( fail > 0 )); then
    echo
    echo "❌ Failed Test Items:"
    for step in "${failed_steps[@]}"; do
      echo " - $step"
    done
  fi
  echo "======================================================================"

  exec 1>&3 3>&-
  read -rp "Press Enter to continue..."
}

