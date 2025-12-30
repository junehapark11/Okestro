#!/bin/bash
# Contrabass 3.0.4 Keystone 리소스 생성 스크립트
# - 프로젝트 생성, 쿼터 제한 확인 및 인스턴스 생성 테스트

# 현재 파일이 위치한 디렉터리 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="$SCRIPT_DIR/ids.env"

# cb_common.sh 로드 (공통 함수 및 설정)
if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi

create_keystone_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_create_keystone_${TIMESTAMP}.log"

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
    echo "──────────────────────────────────────────────────────────"
    ((total++))

    # 💡 STEP 1: 스마트 토큰 관리
    echo "🔄 [TOKEN] Checking token validity..."
    if bash "$SCRIPT_DIR/cb_token_refresh.sh" ensure_valid_token; then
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
      echo "❌ 토큰 확인 실패, 이 단계를 건너뜀"
      ((fail++))
      failed_steps+=("$step_desc")
      echo "──────────────────────────────────────────────────────────"
      echo ""
      return 1
    fi
    
    # 💡 STEP 2: 최신 env 즉시 반영
    source "$(dirname "$SCRIPT_DIR")/common/env.sh"
    export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID COOKIE_HEADER
    
    # 💡 STEP 3: 토큰 유효성 확인
    # COOKIE_HEADER가 있으면 토큰 발급 생략
    if [[ -n "$COOKIE_HEADER" ]]; then
      echo "✅ COOKIE_HEADER 모드: 토큰 발급 불필요"
    elif [[ -z "$ACCESS_TOKEN" || "$ACCESS_TOKEN" == "" ]]; then
      echo "❌ 토큰이 비어있음, 새로운 토큰 발급 시도..."
      if bash "$SCRIPT_DIR/cb_token_refresh.sh" issue; then
        source "$(dirname "$SCRIPT_DIR")/common/env.sh"
        export ACCESS_TOKEN REFRESH_TOKEN DOMAIN PROJECT_ID COOKIE_HEADER
      else
        echo "❌ 토큰 발급 실패, 이 단계를 건너뜀"
        ((fail++))
        failed_steps+=("$step_desc")
        echo "──────────────────────────────────────────────────────────"
        echo ""
        return 1
      fi
    fi

    # 💡 STEP 4: 실제 단계 함수 실행
    if "$@"; then
      ((success++))
    else
      ((fail++))
      failed_steps+=("$step_desc")
    fi

    echo "──────────────────────────────────────────────────────────"
    echo ""
  }

  TS=$(date +%y%m%d%H%M)    # 10자리로 단축 (년도 2자리, 초 제거)
  PROJECT_NAME="304-quota-test-$TS"
  INSTANCE_NAME1="304-quota-inst1-$TS"
  INSTANCE_NAME2="304-quota-inst2-$TS"
  SG_NAME="304-quota-sg-$TS"
  
  # 대기 시간 설정 (초 단위)
  INSTANCE_WAIT_TIMEOUT=300  # 60회 × 5초 = 300초 (5분)
  INSTANCE_WAIT_INTERVAL=5

  # 사전조건 확인
  if [[ -z "$FLAVOR_ID" || -z "$DHCP_NETWORK_ID" || -z "$SG_ID" || -z "$VOLUME_TYPE_ID" || -z "$IMAGE_ID" ]]; then
    echo "❌ 사전조건이 충족되지 않았습니다."
    echo "   다음 리소스들이 필요합니다:"
    echo "   - FLAVOR_ID: $FLAVOR_ID"
    echo "   - DHCP_NETWORK_ID: $DHCP_NETWORK_ID"
    echo "   - SG_ID: $SG_ID"
    echo "   - VOLUME_TYPE_ID: $VOLUME_TYPE_ID"
    echo "   - IMAGE_ID2: $IMAGE_ID"
    echo ""
    echo "   먼저 '사전조건'을 실행해주세요."
    read -rp "Press Enter to continue..."
    return 1
  fi

  # ids.env 파일에서 리소스 ID 로드
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
    echo "✅ 사전조건 리소스 ID 로드 완료"
    
    # 중복 저장된 QUOTA_PROJECT_ID 중 마지막 값만 사용
    if [[ -f "$IDS_FILE" ]]; then
      QUOTA_PROJECT_ID=$(grep "^export QUOTA_PROJECT_ID=" "$IDS_FILE" | tail -1 | cut -d'"' -f2)
      QUOTA_PROJECT_NAME=$(grep "^export QUOTA_PROJECT_NAME=" "$IDS_FILE" | tail -1 | cut -d'"' -f2)
      echo "🔍 최신 프로젝트 ID 사용: $QUOTA_PROJECT_ID"
      echo "🔍 최신 프로젝트 이름: $QUOTA_PROJECT_NAME"
    fi
  else
    echo "❌ ids.env 파일이 없습니다. 사전조건을 먼저 실행해주세요."
    return 1
  fi

  # [1] 보안 그룹 생성
  create_quota_security_group() {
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
      echo "❌ 토큰 확인 실패, 보안 그룹 생성을 건너뜀"
      return 1
    fi
    
    local resp
    # 쿼터 프로젝트 ID로 X-Project-Id 헤더를 동적으로 설정
    local custom_curl_opts=("${CURL_OPTS[@]}")
    # 기존 X-Project-Id 헤더를 쿼터 프로젝트 ID로 교체
    for i in "${!custom_curl_opts[@]}"; do
      if [[ "${custom_curl_opts[$i]}" == "X-Project-Id:"* ]]; then
        custom_curl_opts[$i]="X-Project-Id: $QUOTA_PROJECT_ID"
        break
      fi
    done
    
    resp=$(safe_curl "쿼터 테스트 보안 그룹 생성" "${custom_curl_opts[@]}" -X POST "$DOMAIN/network/security-groups?ownerProjectId=$QUOTA_PROJECT_ID" -d '{
      "securityGroup": {
        "name": "'"$SG_NAME"'",
        "description": "쿼터 테스트용 보안 그룹",
        "projectId": "'"$QUOTA_PROJECT_ID"'"
      }
    }')
    
    if [[ $? -eq 0 ]]; then
      echo "API 응답: $resp"
      local sg_id=$(echo "$resp" | $JQ_CMD -r '.data.securityGroup.id // .securityGroup.id // .data.id // .id // empty')
      if [[ -n "$sg_id" && "$sg_id" != "null" ]]; then
        echo "✅ 쿼터 테스트 보안 그룹 생성 성공: $sg_id"
        echo "export QUOTA_SG_ID=\"$sg_id\"" >> "$IDS_FILE"
        echo "export QUOTA_SG_NAME=\"$SG_NAME\"" >> "$IDS_FILE"
        # 전역 변수로 설정
        export QUOTA_SG_ID="$sg_id"
        export QUOTA_SG_NAME="$SG_NAME"
        return 0
      else
        echo "❌ 보안 그룹 ID 추출 실패"
        echo "응답 구조: $(echo "$resp" | $JQ_CMD '.')"
        return 1
      fi
    else
      echo "❌ 쿼터 테스트 보안 그룹 생성 실패"
      return 1
    fi
  }

  # [2] 프로젝트 생성
  create_project() {
    local resp
    resp=$(safe_curl "프로젝트 생성" "${CURL_OPTS[@]}" -X POST "$DOMAIN/identity/projects?providerId=$PROVIDER_ID" -d '{
      "project": {
        "domainId": "default",
        "name": "'"$PROJECT_NAME"'",
        "description": "쿼터 테스트용 프로젝트",
        "enabled": true,
        "tags": []
      }
    }')
    
    local curl_exit_code=$?
    local http_code="${SAFE_CURL_HTTP_CODE:-}"
    
    if [[ $curl_exit_code -eq 0 ]]; then
      echo "API 응답: $resp"
      # 프로젝트 생성 성공 시 응답에서 ID 추출
      local project_id=$(echo "$resp" | $JQ_CMD -r '.data.project.id // .project.id // .data.id // .id // empty')
      if [[ -n "$project_id" && "$project_id" != "null" ]]; then
        echo "✅ 프로젝트 생성 성공: $project_id"
        echo "export QUOTA_PROJECT_ID=\"$project_id\"" >> "$IDS_FILE"
        echo "export QUOTA_PROJECT_NAME=\"$PROJECT_NAME\"" >> "$IDS_FILE"
        # 전역 변수로 설정
        export QUOTA_PROJECT_ID="$project_id"
        export QUOTA_PROJECT_NAME="$PROJECT_NAME"
        return 0
      else
        # 응답이 비어있거나 ID가 없는 경우 프로젝트 목록에서 찾기
        local list_resp
        list_resp=$(safe_curl "프로젝트 목록 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/identity/projects?page=0&size=2000")
        
        if [[ $? -eq 0 ]]; then
          echo "프로젝트 목록 응답: $list_resp"
          local found_project_id=$(echo "$list_resp" | $JQ_CMD -r --arg name "$PROJECT_NAME" '.data[]? | select(.name == $name) | .id // empty')
          
          if [[ -n "$found_project_id" && "$found_project_id" != "null" ]]; then
            echo "✅ 프로젝트 목록에서 찾음: $found_project_id"
            echo "export QUOTA_PROJECT_ID=\"$found_project_id\"" >> "$IDS_FILE"
            echo "export QUOTA_PROJECT_NAME=\"$PROJECT_NAME\"" >> "$IDS_FILE"
            export QUOTA_PROJECT_ID="$found_project_id"
            export QUOTA_PROJECT_NAME="$PROJECT_NAME"
            return 0
          else
            echo "❌ 프로젝트 목록에서도 찾을 수 없습니다."
            return 1
          fi
        else
          echo "❌ 프로젝트 목록 조회 실패"
          return 1
        fi
      fi
    elif [[ "$http_code" == "409" ]]; then
      # 409 Conflict: 프로젝트가 이미 존재하는 경우, 기존 프로젝트를 찾아서 사용
      echo "⚠️ 프로젝트가 이미 존재합니다 (409). 기존 프로젝트를 찾는 중..."
      local list_resp
      list_resp=$(safe_curl "프로젝트 목록 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/identity/projects?page=0&size=2000")
      
      if [[ $? -eq 0 ]]; then
        local found_project_id=$(echo "$list_resp" | $JQ_CMD -r --arg name "$PROJECT_NAME" '.data[]? | select(.name == $name) | .id // empty')
        
        if [[ -n "$found_project_id" && "$found_project_id" != "null" ]]; then
          echo "✅ 기존 프로젝트를 찾았습니다: $found_project_id"
          echo "export QUOTA_PROJECT_ID=\"$found_project_id\"" >> "$IDS_FILE"
          echo "export QUOTA_PROJECT_NAME=\"$PROJECT_NAME\"" >> "$IDS_FILE"
          export QUOTA_PROJECT_ID="$found_project_id"
          export QUOTA_PROJECT_NAME="$PROJECT_NAME"
          return 0
        else
          echo "❌ 기존 프로젝트를 찾을 수 없습니다."
          return 1
        fi
      else
        echo "❌ 프로젝트 목록 조회 실패"
        return 1
      fi
    else
      echo "❌ 프로젝트 생성 실패"
      return 1
    fi
  }

  # [2] 프로젝트 쿼터 조회
  get_project_quota() {
    # 스마트 토큰 관리
    echo "🔄 [TOKEN] Checking token validity..."
    # COOKIE_HEADER 모드가 아니고 ACCESS_TOKEN이 필요할 때만 토큰 관리
    if [[ -n "$COOKIE_HEADER" ]]; then
      echo "✅ COOKIE_HEADER 모드: 토큰 갱신 불필요"
      source "$(dirname "$SCRIPT_DIR")/common/env.sh"
      # CURL_OPTS 업데이트 (COOKIE_HEADER 모드)
      # 쿼터 조회는 쿼터 테스트용 프로젝트 ID를 사용해야 함
      CURL_OPTS=(
        -ks
        -H "Content-Type: application/json"
        -H "X-Project-Id: $QUOTA_PROJECT_ID"
        -H "X-Provider-Id: $PROVIDER_ID"
        -H "Cookie: $COOKIE_HEADER"
      )
    elif bash "$SCRIPT_DIR/cb_token_refresh.sh" ensure_valid_token; then
      echo "✅ 토큰 상태 확인 완료"
      # 환경변수 재로드 (최신 토큰 반영)
      source "$(dirname "$SCRIPT_DIR")/common/env.sh"
      # CURL_OPTS 업데이트 (인증 모드에 따라 적절한 헤더 추가)
      # 쿼터 조회는 쿼터 테스트용 프로젝트 ID를 사용해야 함
      CURL_OPTS=(
        -ks
        -H "Content-Type: application/json"
        -H "X-Project-Id: $QUOTA_PROJECT_ID"
        -H "X-Provider-Id: $PROVIDER_ID"
      )
      # COOKIE_HEADER 모드가 아니고 ACCESS_TOKEN이 있을 때만 Authorization 헤더 추가
      if [[ -z "$COOKIE_HEADER" && -n "$ACCESS_TOKEN" ]]; then
        CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
      elif [[ -n "$COOKIE_HEADER" ]]; then
        CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
      fi
    else
      echo "❌ 토큰 확인 실패, 쿼터 조회를 건너뜀"
      return 1
    fi
    
    local resp
    resp=$(safe_curl "프로젝트 쿼터 조회" "${CURL_OPTS[@]}" -X GET "$DOMAIN/identity/projects/$QUOTA_PROJECT_ID/quota?providerId=$PROVIDER_ID")
    
    if [[ $? -eq 0 ]]; then
      echo "✅ 프로젝트 쿼터 조회 성공"
      echo "현재 쿼터 설정:"
      echo "$resp" | $JQ_CMD '.'
      return 0
    else
      echo "❌ 프로젝트 쿼터 조회 실패"
      return 1
    fi
  }

  # [3] 프로젝트 쿼터 수정 (인스턴스 수를 1로 제한)
  update_project_quota() {
    # 스마트 토큰 관리
    echo "🔄 [TOKEN] Checking token validity..."
    # COOKIE_HEADER 모드가 아니고 ACCESS_TOKEN이 필요할 때만 토큰 관리
    if [[ -n "$COOKIE_HEADER" ]]; then
      echo "✅ COOKIE_HEADER 모드: 토큰 갱신 불필요"
      source "$(dirname "$SCRIPT_DIR")/common/env.sh"
      # CURL_OPTS 업데이트 (COOKIE_HEADER 모드)
      # 쿼터 수정은 쿼터 테스트용 프로젝트 ID를 사용해야 함
      CURL_OPTS=(
        -ks
        -H "Content-Type: application/json"
        -H "X-Project-Id: $QUOTA_PROJECT_ID"
        -H "X-Provider-Id: $PROVIDER_ID"
        -H "Cookie: $COOKIE_HEADER"
      )
    elif bash "$SCRIPT_DIR/cb_token_refresh.sh" ensure_valid_token; then
      echo "✅ 토큰 상태 확인 완료"
      # 환경변수 재로드 (최신 토큰 반영)
      source "$(dirname "$SCRIPT_DIR")/common/env.sh"
      # CURL_OPTS 업데이트 (인증 모드에 따라 적절한 헤더 추가)
      # 쿼터 수정은 쿼터 테스트용 프로젝트 ID를 사용해야 함
      CURL_OPTS=(
        -ks
        -H "Content-Type: application/json"
        -H "X-Project-Id: $QUOTA_PROJECT_ID"
        -H "X-Provider-Id: $PROVIDER_ID"
      )
      # COOKIE_HEADER 모드가 아니고 ACCESS_TOKEN이 있을 때만 Authorization 헤더 추가
      if [[ -z "$COOKIE_HEADER" && -n "$ACCESS_TOKEN" ]]; then
        CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
      elif [[ -n "$COOKIE_HEADER" ]]; then
        CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
      fi
    else
      echo "❌ 토큰 확인 실패, 쿼터 수정을 건너뜀"
      return 1
    fi
    
    local resp
    # 쿼터 수정 API 엔드포인트를 PUT 방식으로 시도 (실제 수동 테스트 결과 기반)
    resp=$(safe_curl "프로젝트 쿼터 수정" "${CURL_OPTS[@]}" -X PUT "$DOMAIN/identity/projects/$QUOTA_PROJECT_ID/quota" -d '{
      "computeQuota": {
        "cores": -1,
        "instances": 1,
        "ram": -1,
        "keyPairs": 100,
        "metadataItems": 128
      },
      "volumeQuota": {
        "volumes": -1,
        "snapshots": -1,
        "backups": 10,
        "gigabytes": -1,
        "groups": 10,
        "backupGigabytes": 1000
      },
      "networkQuota": {
        "floatingip": 50,
        "network": 100,
        "port": 500,
        "router": 10,
        "subnet": 100,
        "securityGroup": 10,
        "securityGroupRule": 100
      }
    }')
    
    if [[ $? -eq 0 ]]; then
      echo "✅ 프로젝트 쿼터 수정 성공 (인스턴스 수: 1로 제한)"
      return 0
    else
      echo "❌ 프로젝트 쿼터 수정 실패"
      return 1
    fi
  }

  # [4] 첫 번째 인스턴스 생성 (성공해야 함)
  create_first_instance() {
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
      echo "❌ 토큰 확인 실패, 인스턴스 생성을 건너뜀"
      return 1
    fi
    
    local resp
    # 쿼터 프로젝트 ID로 X-Project-Id 헤더를 동적으로 설정
    local custom_curl_opts=("${CURL_OPTS[@]}")
    # 기존 X-Project-Id 헤더를 쿼터 프로젝트 ID로 교체
    for i in "${!custom_curl_opts[@]}"; do
      if [[ "${custom_curl_opts[$i]}" == "X-Project-Id:"* ]]; then
        custom_curl_opts[$i]="X-Project-Id: $QUOTA_PROJECT_ID"
        break
      fi
    done
    
    resp=$(safe_curl "첫 번째 인스턴스 생성" "${custom_curl_opts[@]}" -X POST "$DOMAIN/compute/servers?projectId=$QUOTA_PROJECT_ID" -d '{
      "server": {
        "name": "'"$INSTANCE_NAME1"'",
        "description": "쿼터 테스트 첫 번째 인스턴스",
        "imageRef": "'"$IMAGE_ID"'",
        "flavorRef": "'"$FLAVOR_ID"'",
        "networks": [
          {
            "uuid": "'"$DHCP_NETWORK_ID"'"
          }
        ],
        "securityGroups": [
          {
            "name": "'"$QUOTA_SG_NAME"'"
          }
        ],
        "blockDeviceMappingV2": [
          {
            "volumeSize": 10,
            "volumeType": "'"$VOLUME_TYPE_ID"'",
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "image",
            "uuid": "'"$IMAGE_ID"'",
            "bootIndex": 0
          }
        ]
      }
    }')
    
    if [[ $? -eq 0 ]]; then
      echo "API 응답: $resp"
      local instance_id=$(echo "$resp" | $JQ_CMD -r '.data.server.id // .server.id // .data.id // .id')
      if [[ "$instance_id" != "null" && -n "$instance_id" ]]; then
        echo "✅ 첫 번째 인스턴스 생성 성공: $instance_id"
        echo "export QUOTA_INSTANCE1_ID=\"$instance_id\"" >> "$IDS_FILE"
        echo "export QUOTA_INSTANCE1_NAME=\"$INSTANCE_NAME1\"" >> "$IDS_FILE"
        return 0
      else
        echo "❌ 첫 번째 인스턴스 ID 추출 실패"
        echo "응답 구조: $(echo "$resp" | $JQ_CMD '.')"
        return 1
      fi
    else
      echo "❌ 첫 번째 인스턴스 생성 실패"
      return 1
    fi
  }


  # [5] 두 번째 인스턴스 생성 (실패해야 함 - 쿼터 초과)
  create_second_instance() {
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
      echo "❌ 토큰 확인 실패, 인스턴스 생성을 건너뜀"
      return 1
    fi
    
    local resp
    # 쿼터 프로젝트 ID로 X-Project-Id 헤더를 동적으로 설정
    local custom_curl_opts=("${CURL_OPTS[@]}")
    # 기존 X-Project-Id 헤더를 쿼터 프로젝트 ID로 교체
    for i in "${!custom_curl_opts[@]}"; do
      if [[ "${custom_curl_opts[$i]}" == "X-Project-Id:"* ]]; then
        custom_curl_opts[$i]="X-Project-Id: $QUOTA_PROJECT_ID"
        break
      fi
    done
    
    resp=$(safe_curl "두 번째 인스턴스 생성 (쿼터 초과 예상)" "${custom_curl_opts[@]}" -X POST "$DOMAIN/compute/servers?projectId=$QUOTA_PROJECT_ID" -d '{
      "server": {
        "name": "'"$INSTANCE_NAME2"'",
        "description": "쿼터 테스트 두 번째 인스턴스 (실패 예상)",
        "imageRef": "'"$IMAGE_ID"'",
        "flavorRef": "'"$FLAVOR_ID"'",
        "networks": [
          {
            "uuid": "'"$DHCP_NETWORK_ID"'"
          }
        ],
        "securityGroups": [
          {
            "name": "'"$QUOTA_SG_NAME"'"
          }
        ],
        "blockDeviceMappingV2": [
          {
            "volumeSize": 10,
            "volumeType": "'"$VOLUME_TYPE_ID"'",
            "deleteOnTermination": true,
            "destinationType": "volume",
            "sourceType": "image",
            "uuid": "'"$IMAGE_ID"'",
            "bootIndex": 0
          }
        ]
      }
    }')
    
    # 두 번째 인스턴스 생성은 실패해야 함 (쿼터 초과)
    if [[ $? -ne 0 ]]; then
      echo "✅ 두 번째 인스턴스 생성 실패 (예상된 결과 - 쿼터 초과)"
      return 0
    else
      local instance_id=$(echo "$resp" | $JQ_CMD -r '.server.id')
      if [[ "$instance_id" != "null" && -n "$instance_id" ]]; then
        echo "⚠️ 두 번째 인스턴스 생성 성공 (예상과 다름): $instance_id"
        echo "export QUOTA_INSTANCE2_ID=\"$instance_id\"" >> "$IDS_FILE"
        echo "export QUOTA_INSTANCE2_NAME=\"$INSTANCE_NAME2\"" >> "$IDS_FILE"
        return 1
      else
        echo "✅ 두 번째 인스턴스 생성 실패 (예상된 결과 - 쿼터 초과)"
        return 0
      fi
    fi
  }

  # [6] 생성된 인스턴스 확인
  check_instances() {
    # 쿼터 프로젝트 ID로 X-Project-Id 헤더를 동적으로 설정
    local custom_curl_opts=("${CURL_OPTS[@]}")
    # 기존 X-Project-Id 헤더를 쿼터 프로젝트 ID로 교체
    for i in "${!custom_curl_opts[@]}"; do
      if [[ "${custom_curl_opts[$i]}" == "X-Project-Id:"* ]]; then
        custom_curl_opts[$i]="X-Project-Id: $QUOTA_PROJECT_ID"
        break
      fi
    done
    
    echo "🔍 디버깅: 사용 중인 프로젝트 ID: $QUOTA_PROJECT_ID"
    echo "🔍 디버깅: 사용 중인 헤더:"
    for opt in "${custom_curl_opts[@]}"; do
      echo "   $opt"
    done
    
    local resp
    resp=$(safe_curl "생성된 인스턴스 확인" "${custom_curl_opts[@]}" -X GET "$DOMAIN/compute/servers?size=2000&page=0")
    
    if [[ $? -eq 0 ]]; then
      echo "🔍 디버깅: API 응답:"
      echo "$resp" | $JQ_CMD '.'
      
      local instance_count=$(echo "$resp" | $JQ_CMD '.servers | length // 0')
      echo "✅ 프로젝트 내 인스턴스 수: $instance_count"
      echo "인스턴스 목록:"
      if [[ $instance_count -gt 0 ]]; then
        echo "$resp" | $JQ_CMD '.servers[] | {id: .id, name: .name, status: .status}'
      else
        echo "인스턴스가 없습니다."
      fi
      
      if [[ $instance_count -eq 1 ]]; then
        echo "✅ 쿼터 제한이 올바르게 적용됨 (인스턴스 수: 1개)"
        return 0
      else
        echo "❌ 쿼터 제한이 올바르게 적용되지 않음 (인스턴스 수: $instance_count개)"
        return 1
      fi
    else
      echo "❌ 인스턴스 확인 실패"
      return 1
    fi
  }


          # 테스트 실행
          echo "🔐 Keystone 프로젝트 쿼터 제한 테스트 시작"
          echo "프로젝트명: $PROJECT_NAME"
          echo ""

          try_step "프로젝트 생성" create_project
          try_step "프로젝트 쿼터 조회" get_project_quota
          try_step "프로젝트 쿼터 수정 (인스턴스 수: 1로 제한)" update_project_quota
          try_step "쿼터 테스트 보안 그룹 생성" create_quota_security_group
          try_step "첫 번째 인스턴스 생성" create_first_instance
          try_step "두 번째 인스턴스 생성 (쿼터 초과 예상)" create_second_instance

  # 결과 요약
  local script_end_time=$(date +%s)
  local elapsed_time=$((script_end_time - script_start_time))
  local elapsed_formatted=$(printf "%02d:%02d:%02d" $((elapsed_time/3600)) $((elapsed_time%3600/60)) $((elapsed_time%60)))

  echo ""
  echo "=🔐 Keystone 프로젝트 쿼터 제한 테스트 요약 ==================="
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
