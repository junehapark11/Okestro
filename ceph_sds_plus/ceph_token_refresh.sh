#!/bin/bash
# ceph_token_refresh.sh — Ceph SDS+ 통합 토큰 관리 스크립트
# 사용법: 
#   bash ceph_token_refresh.sh issue   - 최초 토큰 발급
#   bash ceph_token_refresh.sh refresh - 토큰 갱신
#   bash ceph_token_refresh.sh daemon  - 백그라운드 자동 갱신 데몬

set +e  # 오류나도 종료하지 않음
set -u

# CEPH_SCRIPT_DIR이 있으면 사용, 없으면 계산
SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
ENV_FILE="${SCRIPT_DIR}/../common/env.sh"  # 통합된 common/env.sh 사용
LOG_FILE="${SCRIPT_DIR}/../logs/token_refresh.log"
PID_FILE="${SCRIPT_DIR}/../logs/token_daemon_ceph.pid"

# JQ_CMD 설정 (항상 먼저 설정)
if command -v jq >/dev/null 2>&1; then
  JQ_CMD="jq"
elif [[ -f "$SCRIPT_DIR/../jq" ]] && "$SCRIPT_DIR/../jq" --version >/dev/null 2>&1; then
  JQ_CMD="$SCRIPT_DIR/../jq"
else
  JQ_CMD="jq"  # 기본값
fi

# ceph_common.sh 로드 시도 (실패해도 계속 진행)
if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/ceph_common.sh" 2>/dev/null || true
fi

# 토큰 데몬 설정 (스크립트 내부 관리)
TOKEN_REFRESH_INTERVAL=480  # 토큰 갱신 주기 (초, 기본 8분)
TOKEN_DAEMON_LOG_FILE="${SCRIPT_DIR}/../logs/token_daemon.log"

# 로그 디렉토리 생성
mkdir -p "$(dirname "$LOG_FILE")"

# 로그 함수
log_token() {
    local level="$1"
    local message="$2"
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    echo "[$timestamp] [$level] $message" | tee -a "$LOG_FILE"
}

# =============================================================================
# JWT 토큰 만료 시간 추출 함수
# =============================================================================
get_token_expiry() {
    local token="$1"
    if [[ -z "$token" ]]; then
        echo "0"
        return 1
    fi
    
    # JWT 토큰에서 payload 부분 추출 (두 번째 부분)
    local payload=$(echo "$token" | cut -d'.' -f2)
    if [[ -z "$payload" ]]; then
        echo "0"
        return 1
    fi
    
    # Base64 패딩 추가 및 디코딩
    local padded_payload
    case $((${#payload} % 4)) in
        2) padded_payload="${payload}==" ;;
        3) padded_payload="${payload}=" ;;
        *) padded_payload="$payload" ;;
    esac
    
    # JSON에서 exp 필드 추출
    local exp_time
    if exp_time=$(echo "$padded_payload" | { base64 -D 2>/dev/null || base64 -d 2>/dev/null; } | $JQ_CMD -r '.exp // 0' 2>/dev/null); then
        echo "$exp_time"
    else
        echo "0"
        return 1
    fi
}

# =============================================================================
# 토큰 만료 시간 확인 및 필요시 갱신
# =============================================================================
ensure_valid_token() {
    # 환경 변수 재로드 (최신 상태 확인)
    if [[ -f "$ENV_FILE" ]]; then
        source "$ENV_FILE"
    fi
    
    # COOKIE_HEADER만 있는 경우 토큰 갱신 건너뛰기
    if [[ -n "$COOKIE_HEADER" && -z "$ACCESS_TOKEN" ]]; then
        log_token "DEBUG" "✅ COOKIE_HEADER 인증 모드: 토큰 갱신 불필요"
        return 0
    fi
    
    # 현재 토큰이 없으면 발급
    if [[ -z "$ACCESS_TOKEN" ]]; then
        log_token "INFO" "🔑 ACCESS_TOKEN이 없습니다. 토큰 발급 중..."
        if bash "$SCRIPT_DIR/ceph_token_refresh.sh" issue; then
            source "$SCRIPT_DIR/../common/env.sh"
            log_token "INFO" "✅ 토큰 발급 완료"
            return 0
        else
            log_token "ERROR" "❌ 토큰 발급 실패"
            return 1
        fi
    fi
    
    # 토큰 만료 시간 확인
    local exp_time=$(get_token_expiry "$ACCESS_TOKEN")
    local current_time=$(date +%s)
    local time_left=$((exp_time - current_time))
    
    # 토큰 만료 시간 파싱 실패 시에만 로그 출력
    if [[ $exp_time -le 0 ]]; then
        log_token "DEBUG" "   - 토큰 만료 시간 파싱 실패, 갱신 시도"
    fi
    
    # 3분 이하 남으면 갱신
    if [[ $time_left -lt 180 ]]; then
        log_token "INFO" "🔄 토큰 만료 예정 (${time_left}초), 갱신 중..."
        if bash "$SCRIPT_DIR/ceph_token_refresh.sh" refresh; then
            source "$SCRIPT_DIR/../common/env.sh"
            log_token "INFO" "✅ 토큰 갱신 완료"
            return 0
        else
            log_token "WARN" "⚠️ 토큰 갱신 실패, 새로운 토큰 발급 시도..."
            if bash "$SCRIPT_DIR/ceph_token_refresh.sh" issue; then
                source "$SCRIPT_DIR/../common/env.sh"
                log_token "INFO" "✅ 새로운 토큰 발급 완료"
                return 0
            else
                log_token "ERROR" "❌ 토큰 발급도 실패"
                return 1
            fi
        fi
    else
        log_token "DEBUG" "✅ 토큰 유효 (${time_left}초 남음)"
        return 0
    fi
}

# 첫 번째 인자로 모드 결정
MODE="${1:-refresh}"

# =============================================================================
# 최초 토큰 발급 함수 (POST /token/issue)
# =============================================================================
issue_token() {
    log_token "INFO" "🔑 최초 토큰 발급 시작..."
    
    # API 엔드포인트 (Ceph SDS+: /storage/ceph/api 제거, /v1은 유지)
    local base_domain="${CEPH_DOMAIN%/storage/ceph/api}"
    local issue_url="$base_domain/bootfactory/api/token/issue"
    
    log_token "INFO" "   - 엔드포인트: $issue_url"
    
    # POST 요청
    local response=$(curl -s -w '\nHTTP_CODE:%{http_code}\n' \
        -X POST "$issue_url" \
        -H "Content-Type: application/json" \
        -d "{\"userId\": \"$USER_ID\", \"password\": \"$PASSWORD_BASE64\"}" \
        -k -L 2>&1)
    
    local http_code=$(echo "$response" | grep "HTTP_CODE:" | cut -d: -f2)
    local response_body=$(echo "$response" | sed '/HTTP_CODE:/d')
    
    log_token "DEBUG" "   - HTTP 상태 코드: $http_code"
    
    if [[ "$http_code" =~ ^(200|201)$ ]]; then
        local access_token=$(echo "$response_body" | $JQ_CMD -r '.data.accessToken // empty')
        local refresh_token=$(echo "$response_body" | $JQ_CMD -r '.data.refreshToken // empty')
        
        if [[ -n "$access_token" ]]; then
            # env.sh 파일 업데이트
            update_env_file "$access_token" "$refresh_token"
            
            log_token "INFO" "✅ 토큰 발급 성공"
            echo "✅ 토큰 발급 성공"
            return 0
        else
            log_token "ERROR" "❌ 응답에서 accessToken을 찾을 수 없습니다."
            return 1
        fi
    else
        log_token "ERROR" "❌ 토큰 발급 실패 (HTTP $http_code)"
        return 1
    fi
}

# =============================================================================
# 토큰 갱신 함수 (POST /token/extend)
# =============================================================================
refresh_token() {
    log_token "INFO" "🔄 토큰 갱신 시작..."
    
    # API 엔드포인트 (Ceph SDS+: /storage/ceph/api 제거, /v1은 유지)
    local base_domain="${CEPH_DOMAIN%/storage/ceph/api}"
    local refresh_url="$base_domain/bootfactory/api/token/extend"
    
    log_token "INFO" "   - 엔드포인트: $refresh_url"
    
    # POST 요청
    local response=$(curl -s -w '\nHTTP_CODE:%{http_code}\n' \
        -X POST "$refresh_url" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer ${REFRESH_TOKEN}" \
        -k -L 2>&1)
    
    local http_code=$(echo "$response" | grep "HTTP_CODE:" | cut -d: -f2)
    local response_body=$(echo "$response" | sed '/HTTP_CODE:/d')
    
    log_token "DEBUG" "   - HTTP 상태 코드: $http_code"
    
    if [[ "$http_code" =~ ^(200|201)$ ]]; then
        local access_token=$(echo "$response_body" | $JQ_CMD -r '.data.accessToken // empty')
        local refresh_token=$(echo "$response_body" | $JQ_CMD -r '.data.refreshToken // empty')
        
        if [[ -n "$access_token" ]]; then
            # env.sh 파일 업데이트
            update_env_file "$access_token" "$refresh_token"
            
            log_token "INFO" "✅ 토큰 갱신 성공"
            echo "✅ 토큰 갱신 성공"
            return 0
        else
            log_token "ERROR" "❌ 응답에서 accessToken을 찾을 수 없습니다."
            return 1
        fi
    else
        log_token "ERROR" "❌ 토큰 갱신 실패 (HTTP $http_code)"
        
        # 갱신 실패 시 최초 발급 재시도
        if [[ "$http_code" == "401" || "$http_code" == "403" ]]; then
            log_token "WARN" "⚠️ Refresh Token이 만료되었습니다. 최초 발급을 재시도합니다."
            issue_token
            return $?
        fi
        
        return 1
    fi
}

# =============================================================================
# env.sh 파일 업데이트 함수
# =============================================================================
update_env_file() {
    local access_token="$1"
    local refresh_token="$2"
    
    # 백업 파일 생성
    cp "$ENV_FILE" "$ENV_FILE.backup"
    
    # ACCESS_TOKEN 업데이트
    if grep -q '^export ACCESS_TOKEN=' "$ENV_FILE"; then
        # sed를 사용한 안전한 업데이트 (macOS/Linux 호환)
        if [[ "$(uname -s)" == "Darwin" ]]; then
            if sed -i '' "s|^export ACCESS_TOKEN=.*|export ACCESS_TOKEN=\"$access_token\"|" "$ENV_FILE"; then
                log_token "DEBUG" "   - ACCESS_TOKEN 업데이트 성공"
            else
                log_token "ERROR" "❌ ACCESS_TOKEN 업데이트 실패, 백업에서 복구"
                mv "$ENV_FILE.backup" "$ENV_FILE"
                return 1
            fi
        else
            if sed -i "s|^export ACCESS_TOKEN=.*|export ACCESS_TOKEN=\"$access_token\"|" "$ENV_FILE"; then
                log_token "DEBUG" "   - ACCESS_TOKEN 업데이트 성공"
            else
                log_token "ERROR" "❌ ACCESS_TOKEN 업데이트 실패, 백업에서 복구"
                mv "$ENV_FILE.backup" "$ENV_FILE"
                return 1
            fi
        fi
    else
        echo "export ACCESS_TOKEN=\"$access_token\"" >> "$ENV_FILE"
    fi
    
    # REFRESH_TOKEN 업데이트 (값이 있는 경우만)
    if [[ -n "$refresh_token" ]]; then
        if grep -q '^export REFRESH_TOKEN=' "$ENV_FILE"; then
            # sed를 사용한 안전한 업데이트 (macOS/Linux 호환)
            if [[ "$(uname -s)" == "Darwin" ]]; then
                if sed -i '' "s|^export REFRESH_TOKEN=.*|export REFRESH_TOKEN=\"$refresh_token\"|" "$ENV_FILE"; then
                    log_token "DEBUG" "   - REFRESH_TOKEN 업데이트 성공"
                else
                    log_token "ERROR" "❌ REFRESH_TOKEN 업데이트 실패, 백업에서 복구"
                    mv "$ENV_FILE.backup" "$ENV_FILE"
                    return 1
                fi
            else
                if sed -i "s|^export REFRESH_TOKEN=.*|export REFRESH_TOKEN=\"$refresh_token\"|" "$ENV_FILE"; then
                    log_token "DEBUG" "   - REFRESH_TOKEN 업데이트 성공"
                else
                    log_token "ERROR" "❌ REFRESH_TOKEN 업데이트 실패, 백업에서 복구"
                    mv "$ENV_FILE.backup" "$ENV_FILE"
                    return 1
                fi
            fi
        else
            echo "export REFRESH_TOKEN=\"$refresh_token\"" >> "$ENV_FILE"
        fi
    fi
    
    # 백업 파일 삭제
    rm -f "$ENV_FILE.backup"
    
    log_token "DEBUG" "   - env.sh 파일 업데이트 완료"
}

# =============================================================================
# 데몬 모드 (백그라운드 실행)
# =============================================================================
run_daemon() {
    log_token "INFO" "========================================"
    log_token "INFO" "🚀 토큰 자동 갱신 데몬 시작"
    log_token "INFO" "   - PID: $$"
    log_token "INFO" "   - 갱신 주기: ${TOKEN_REFRESH_INTERVAL}초 ($(($TOKEN_REFRESH_INTERVAL / 60))분)"
    log_token "INFO" "========================================"
    
    # 무한 루프 (주기적으로 토큰 갱신)
    while true; do
        # 환경 변수 다시 로드 (최신 상태 반영)
        if [[ -f "$ENV_FILE" ]]; then
            source "$ENV_FILE"
        fi
        
        # 데몬 실행 중지 조건 (PID 파일이 삭제되면 종료)
        if [[ ! -f "$PID_FILE" ]]; then
            log_token "INFO" "⏹️ PID 파일이 삭제되었습니다. 데몬 종료."
            break
        fi
        
        # 대기 (설정된 갱신 주기)
        sleep "$TOKEN_REFRESH_INTERVAL"
        
        # 토큰 갱신
        log_token "INFO" "🔄 토큰 갱신 시도..."
        if refresh_token; then
            log_token "INFO" "✅ 토큰 갱신 성공"
        else
            log_token "WARN" "⚠️ 토큰 갱신 실패, 새로운 토큰 발급 시도..."
            if issue_token; then
                log_token "INFO" "✅ 새로운 토큰 발급 성공"
            else
                log_token "ERROR" "❌ 토큰 발급도 실패, 1분 후 재시도"
                sleep 60
            fi
        fi
    done
    
    log_token "INFO" "🛑 토큰 자동 갱신 데몬 종료"
    
    # 토큰 로그 정리
    log_token "INFO" "🧹 토큰 로그 정리 중..."
    if [[ -f "$LOG_FILE" ]]; then
        rm -f "$LOG_FILE"
        log_token "INFO" "✅ Token refresh log cleaned"
    fi
    if [[ -f "$TOKEN_DAEMON_LOG_FILE" ]]; then
        rm -f "$TOKEN_DAEMON_LOG_FILE"
        log_token "INFO" "✅ Token daemon log cleaned"
    fi
}

# =============================================================================
# 메인 실행 로직
# =============================================================================

# 환경 변수 로드
if [[ -f "$ENV_FILE" ]]; then
    source "$ENV_FILE"
else
    echo "❌ env.sh 파일을 찾을 수 없습니다."
    exit 1
fi

case "$MODE" in
    issue)
        # 최초 토큰 발급만 실행
        issue_token
        exit $?
        ;;

    refresh)
        # 토큰 갱신만 실행
        refresh_token
        exit $?
        ;;

    ensure_valid_token)
        # 스마트 토큰 관리 (만료 시간 기반)
        ensure_valid_token
        exit $?
        ;;

    daemon)
        # 백그라운드 갱신 데몬 모드
        run_daemon
        ;;

    *)
        echo "사용법: $0 {issue|refresh|ensure_valid_token|daemon}"
        echo "  issue              : 최초 토큰 발급만 수행"
        echo "  refresh            : 토큰 갱신만 수행"
        echo "  ensure_valid_token : 스마트 토큰 관리 (만료 시간 기반)"
        echo "  daemon             : 백그라운드에서 주기적으로 토큰 갱신"
        exit 1
        ;;
esac
