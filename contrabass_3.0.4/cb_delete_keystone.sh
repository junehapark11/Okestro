#!/bin/bash
# Contrabass 3.0.4 Keystone 리소스 삭제 스크립트
# - 프로젝트 쿼터 제한 테스트를 위해 생성된 리소스 삭제

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

# cb_common.sh 로드 (중복 로드 방지)
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi

delete_keystone_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_delete_keystone_${TIMESTAMP}.log"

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

  try_step() {
    local step_desc="$1"
    shift
    echo "➡️ $step_desc"
    ((total++))

    if "$@"; then
      ((success++))
    else
      ((fail++))
      failed_steps+=("$step_desc")
    fi

    echo ""
  }

  # ids.env에서 필요한 변수 로드
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
  fi

  # [1] 쿼터 테스트 인스턴스 삭제
  delete_quota_instances() {
    # 스마트 토큰 관리
    echo "🔄 [TOKEN] Checking token validity..."
    # COOKIE_HEADER 모드가 아니고 ACCESS_TOKEN이 필요할 때만 토큰 관리
    if [[ -n "$COOKIE_HEADER" ]]; then
      echo "✅ COOKIE_HEADER 모드: 토큰 갱신 불필요"
      source "$(dirname "$SCRIPT_DIR")/common/env.sh"
      # CURL_OPTS 업데이트 (COOKIE_HEADER 모드)
      CURL_OPTS=(
        -ks
        -H "Content-Type: application/json"
        -H "X-Project-Id: $PROJECT_ID"
        -H "X-Provider-Id: $PROVIDER_ID"
        -H "Cookie: $COOKIE_HEADER"
      )
    elif bash "$SCRIPT_DIR/cb_token_refresh.sh" ensure_valid_token; then
      echo "✅ 토큰 상태 확인 완료"
      # 환경변수 재로드 (최신 토큰 반영)
      source "$(dirname "$SCRIPT_DIR")/common/env.sh"
      # CURL_OPTS 업데이트 (인증 모드에 따라 적절한 헤더 추가)
      CURL_OPTS=(
        -ks
        -H "Content-Type: application/json"
        -H "X-Project-Id: $PROJECT_ID"
        -H "X-Provider-Id: $PROVIDER_ID"
      )
      # COOKIE_HEADER 모드가 아니고 ACCESS_TOKEN이 있을 때만 Authorization 헤더 추가
      if [[ -z "$COOKIE_HEADER" && -n "$ACCESS_TOKEN" ]]; then
        CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
      elif [[ -n "$COOKIE_HEADER" ]]; then
        CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
      fi
    else
      echo "❌ 토큰 확인 실패, 삭제를 건너뜀"
      return 1
    fi
    
    local resp
    local deleted_count=0
    
    if [[ -n "$QUOTA_INSTANCE1_ID" ]]; then
      # 쿼터 프로젝트 ID로 X-Project-Id 헤더를 동적으로 설정
      local custom_curl_opts=("${CURL_OPTS[@]}")
      # 기존 X-Project-Id 헤더를 쿼터 프로젝트 ID로 교체
      for i in "${!custom_curl_opts[@]}"; do
        if [[ "${custom_curl_opts[$i]}" == "X-Project-Id:"* ]]; then
          custom_curl_opts[$i]="X-Project-Id: $QUOTA_PROJECT_ID"
          break
        fi
      done
      
      # 3.0.4 API 스펙에 맞게 인스턴스 삭제 (DELETE 방식)
      local instance_data="{\"serverIds\":[\"$QUOTA_INSTANCE1_ID\"],\"migGpuServerIds\":[],\"projectId\":\"$QUOTA_PROJECT_ID\"}"
      resp=$(safe_curl "첫 번째 쿼터 인스턴스 삭제" "${custom_curl_opts[@]}" -X DELETE "$DOMAIN/compute/servers" -d "$instance_data")
      if [[ $? -eq 0 ]]; then
        echo "✅ 첫 번째 쿼터 인스턴스 삭제 성공: $QUOTA_INSTANCE1_ID"
        ((deleted_count++))
      else
        echo "❌ 첫 번째 쿼터 인스턴스 삭제 실패"
      fi
    fi
    
    # 두 번째 인스턴스는 쿼터 초과로 생성되지 않았으므로 삭제할 필요 없음
    
    if [[ $deleted_count -gt 0 ]]; then
      echo "✅ 총 $deleted_count 개의 쿼터 인스턴스 삭제 완료"
      return 0
    else
      echo "⚠️ 삭제할 쿼터 인스턴스가 없음"
      return 0
    fi
  }

  # [2] 쿼터 테스트 보안 그룹 삭제
  delete_quota_security_group() {
    # 스마트 토큰 관리
    echo "🔄 [TOKEN] Checking token validity..."
    # COOKIE_HEADER 모드가 아니고 ACCESS_TOKEN이 필요할 때만 토큰 관리
    if [[ -n "$COOKIE_HEADER" ]]; then
      echo "✅ COOKIE_HEADER 모드: 토큰 갱신 불필요"
      source "$(dirname "$SCRIPT_DIR")/common/env.sh"
      # CURL_OPTS 업데이트 (COOKIE_HEADER 모드)
      CURL_OPTS=(
        -ks
        -H "Content-Type: application/json"
        -H "X-Project-Id: $PROJECT_ID"
        -H "X-Provider-Id: $PROVIDER_ID"
        -H "Cookie: $COOKIE_HEADER"
      )
    elif bash "$SCRIPT_DIR/cb_token_refresh.sh" ensure_valid_token; then
      echo "✅ 토큰 상태 확인 완료"
      # 환경변수 재로드 (최신 토큰 반영)
      source "$(dirname "$SCRIPT_DIR")/common/env.sh"
      # CURL_OPTS 업데이트 (인증 모드에 따라 적절한 헤더 추가)
      CURL_OPTS=(
        -ks
        -H "Content-Type: application/json"
        -H "X-Project-Id: $PROJECT_ID"
        -H "X-Provider-Id: $PROVIDER_ID"
      )
      # COOKIE_HEADER 모드가 아니고 ACCESS_TOKEN이 있을 때만 Authorization 헤더 추가
      if [[ -z "$COOKIE_HEADER" && -n "$ACCESS_TOKEN" ]]; then
        CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
      elif [[ -n "$COOKIE_HEADER" ]]; then
        CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
      fi
    else
      echo "❌ 토큰 확인 실패, 삭제를 건너뜀"
      return 1
    fi
    
    local resp
    if [[ -n "$QUOTA_SG_ID" ]]; then
      # 쿼터 프로젝트 ID로 X-Project-Id 헤더를 동적으로 설정
      local custom_curl_opts=("${CURL_OPTS[@]}")
      # 기존 X-Project-Id 헤더를 쿼터 프로젝트 ID로 교체
      for i in "${!custom_curl_opts[@]}"; do
        if [[ "${custom_curl_opts[$i]}" == "X-Project-Id:"* ]]; then
          custom_curl_opts[$i]="X-Project-Id: $QUOTA_PROJECT_ID"
          break
        fi
      done
      
      resp=$(safe_curl "쿼터 테스트 보안 그룹 삭제" "${custom_curl_opts[@]}" -X DELETE "$DOMAIN/network/security-groups" -d "{\"securityGroupIds\":[\"$QUOTA_SG_ID\"]}")
      if [[ $? -eq 0 ]]; then
        echo "✅ 쿼터 테스트 보안 그룹 삭제 성공: $QUOTA_SG_ID"
        echo -n "⏳ 보안 그룹 삭제 대기 중..."; sleep 5; echo " (5초 대기 완료)"
        return 0
      else
        echo "❌ 쿼터 테스트 보안 그룹 삭제 실패"
        return 1
      fi
    else
      echo "⚠️ 삭제할 쿼터 테스트 보안 그룹이 없음"
      return 0
    fi
  }

  # [3] 쿼터 테스트 프로젝트 삭제
  delete_quota_project() {
    # 스마트 토큰 관리
    echo "🔄 [TOKEN] Checking token validity..."
    # COOKIE_HEADER 모드가 아니고 ACCESS_TOKEN이 필요할 때만 토큰 관리
    if [[ -n "$COOKIE_HEADER" ]]; then
      echo "✅ COOKIE_HEADER 모드: 토큰 갱신 불필요"
      source "$(dirname "$SCRIPT_DIR")/common/env.sh"
      # CURL_OPTS 업데이트 (COOKIE_HEADER 모드)
      CURL_OPTS=(
        -ks
        -H "Content-Type: application/json"
        -H "X-Project-Id: $PROJECT_ID"
        -H "X-Provider-Id: $PROVIDER_ID"
        -H "Cookie: $COOKIE_HEADER"
      )
    elif bash "$SCRIPT_DIR/cb_token_refresh.sh" ensure_valid_token; then
      echo "✅ 토큰 상태 확인 완료"
      # 환경변수 재로드 (최신 토큰 반영)
      source "$(dirname "$SCRIPT_DIR")/common/env.sh"
      # CURL_OPTS 업데이트 (인증 모드에 따라 적절한 헤더 추가)
      CURL_OPTS=(
        -ks
        -H "Content-Type: application/json"
        -H "X-Project-Id: $PROJECT_ID"
        -H "X-Provider-Id: $PROVIDER_ID"
      )
      # COOKIE_HEADER 모드가 아니고 ACCESS_TOKEN이 있을 때만 Authorization 헤더 추가
      if [[ -z "$COOKIE_HEADER" && -n "$ACCESS_TOKEN" ]]; then
        CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
      elif [[ -n "$COOKIE_HEADER" ]]; then
        CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
      fi
    else
      echo "❌ 토큰 확인 실패, 삭제를 건너뜀"
      return 1
    fi
    
    local resp
    if [[ -n "$QUOTA_PROJECT_ID" ]]; then
      resp=$(safe_curl "쿼터 테스트 프로젝트 삭제" "${CURL_OPTS[@]}" -X DELETE "$DOMAIN/identity/projects?providerId=$PROVIDER_ID" -d "{\"projectIds\":[\"$QUOTA_PROJECT_ID\"]}")
      if [[ $? -eq 0 ]]; then
        echo "✅ 쿼터 테스트 프로젝트 삭제 성공: $QUOTA_PROJECT_ID"
        return 0
      else
        echo "❌ 쿼터 테스트 프로젝트 삭제 실패"
        return 1
      fi
    else
      echo "⚠️ 삭제할 쿼터 테스트 프로젝트가 없음"
      return 0
    fi
  }

  # [4] 삭제 확인
  verify_deletion() {
    local resp
    if [[ -n "$QUOTA_PROJECT_ID" ]]; then
      # 쿼터 프로젝트 ID로 X-Project-Id 헤더를 동적으로 설정
      local custom_curl_opts=("${CURL_OPTS[@]}")
      # 기존 X-Project-Id 헤더를 쿼터 프로젝트 ID로 교체
      for i in "${!custom_curl_opts[@]}"; do
        if [[ "${custom_curl_opts[$i]}" == "X-Project-Id:"* ]]; then
          custom_curl_opts[$i]="X-Project-Id: $QUOTA_PROJECT_ID"
          break
        fi
      done
      
      resp=$(safe_curl "쿼터 테스트 리소스 삭제 확인" "${custom_curl_opts[@]}" -X GET "$DOMAIN/compute/servers?projectId=$QUOTA_PROJECT_ID")
      
      if [[ $? -eq 0 ]]; then
        local instance_count=$(echo "$resp" | $JQ_CMD '.servers | length // 0')
        if [[ $instance_count -eq 0 ]]; then
          echo "✅ 모든 쿼터 테스트 인스턴스 삭제 확인됨"
          return 0
        else
          echo "⚠️ 아직 $instance_count 개의 쿼터 테스트 인스턴스가 남아있음"
          return 1
        fi
      else
        echo "❌ 쿼터 테스트 리소스 삭제 확인 실패"
        return 1
      fi
    else
      echo "⚠️ 확인 대상 쿼터 테스트 프로젝트가 없음"
      return 0
    fi
  }

  # [5] ids.env 정리
  cleanup_ids_file() {
    if [[ -f "$IDS_FILE" ]]; then
      local temp_file=$(mktemp)
      grep -v "export QUOTA_" "$IDS_FILE" > "$temp_file"
      mv "$temp_file" "$IDS_FILE"
      echo "✅ ids.env 파일에서 쿼터 테스트 관련 변수 정리 완료"
      return 0
    else
      echo "⚠️ ids.env 파일이 존재하지 않음"
      return 0
    fi
  }

  # 테스트 실행
  echo "🗑️ Keystone 프로젝트 쿼터 제한 테스트 리소스 삭제 시작"
  echo ""

        try_step "쿼터 테스트 인스턴스 삭제" delete_quota_instances
        echo -n "⏳ 인스턴스 삭제 후 안정화 대기 중..."; sleep 15; echo " (15초 대기 완료)"
        try_step "쿼터 테스트 보안 그룹 삭제" delete_quota_security_group
  try_step "쿼터 테스트 프로젝트 삭제" delete_quota_project
  try_step "삭제 확인" verify_deletion

  # 결과 요약
  local script_end_time=$(date +%s)
  local elapsed_time=$((script_end_time - script_start_time))
  local elapsed_formatted=$(printf "%02d:%02d:%02d" $((elapsed_time/3600)) $((elapsed_time%3600/60)) $((elapsed_time%60)))

  echo ""
  echo "=🗑️ Keystone 프로젝트 쿼터 제한 테스트 리소스 삭제 요약 ==================="
  echo "Timestamp       : $(date '+%Y-%m-%d %H:%M:%S')"
  echo "Elapsed Time    : $elapsed_formatted"
  echo "Total           : $total ( ** Success Rate: $(( success * 100 / total ))%)"
  echo "Passed          : $success"
  echo "Failed          : $fail"

  if [[ $fail -gt 0 ]]; then
    echo ""
    echo "❌ Failed Test Items:"
    for step in "${failed_steps[@]}"; do
      echo " - $step"
    done
  fi

  echo "======================================================================"

  # 원래 stdout으로 복원
  exec 1>&3 3>&-
  
  # 완료 후 잠시 대기
  read -rp "Press Enter to continue..."
}

# 스크립트가 직접 실행된 경우에만 함수 호출
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_keystone_resources "$@"
fi