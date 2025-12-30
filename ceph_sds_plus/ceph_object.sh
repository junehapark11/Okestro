#!/bin/bash
# Ceph SDS+ Object Storage 관리 스크립트
# - RGW User 생성/삭제

# CEPH_SCRIPT_DIR이 있으면 사용, 없으면 계산
SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
IDS_FILE="$SCRIPT_DIR/ids.env"

# 공통 함수 로드
if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/ceph_common.sh"
fi

# =============================================================================
# Object 리소스 생성
# =============================================================================
create_object_resources() {
  # 함수 안에서 SCRIPT_DIR 재설정 (스코프 문제 해결)
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  
  local script_start_time=$(date +%s)
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/ceph_object_create_${TIMESTAMP}.log"
  
  mkdir -p "$(dirname "$LOG_FILE")"
  
  exec 3>&1
  exec > >(tee -a "$LOG_FILE") 2>&1
  
  local total=0 success=0 fail=0
  local -a failed_steps=()
  
  # 타임스탬프 생성 (중복 방지용)
  local TS=$(date +%Y%m%d%H%M)
  
  echo "🚀 Object 리소스 생성 시작"
  echo "======================================================================"
  
  # 토큰 발급
  echo ""
  echo "🔄 [TOKEN] 토큰 발급 중..."
  source "$SCRIPT_DIR/../common/env.sh"
  # CEPH_DOMAIN을 DOMAIN으로 설정 (CEPH 스크립트용)
  export DOMAIN="$CEPH_DOMAIN"
  # CEPH_PROVIDER_ID를 PROVIDER_ID로 설정 (CEPH 스크립트용)
  export PROVIDER_ID="$CEPH_PROVIDER_ID"
  
  if bash "$SCRIPT_DIR/ceph_token_refresh.sh" issue; then
    echo "✅ 토큰 발급 성공"
    source "$SCRIPT_DIR/../common/env.sh"
    # CEPH_DOMAIN을 DOMAIN으로 재설정 (source 후 덮어씌워진 경우 대비)
    export DOMAIN="$CEPH_DOMAIN"
    # CEPH_PROVIDER_ID를 PROVIDER_ID로 재설정 (source 후 덮어씌워진 경우 대비)
    export PROVIDER_ID="$CEPH_PROVIDER_ID"
  else
    echo "❌ 토큰 발급 실패"
    exec 1>&3 3>&-
    return 1
  fi
  
  # RGW_DAEMON_NAME 체크
  if [[ -z "$RGW_DAEMON_NAME" ]]; then
    echo ""
    echo "⚠️  [WARNING] RGW_DAEMON_NAME이 설정되지 않았습니다!"
    echo "📝 env.sh 파일에서 RGW_DAEMON_NAME 값을 확인해주세요."
    echo "   예: export RGW_DAEMON_NAME=\"152_rados.ceph152.lpcwjk\""
    echo ""
    exec 1>&3 3>&-
    return 1
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 1. RGW User 생성
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "📦 [1] RGW User 생성"
  echo "──────────────────────────────────────────────────────────"
  ((total++))
  
  local user_uid="bqa-object-user-${TS}"
  local display_name="bqa-${TS}"
  local email="bqa-${TS}@okestro.com"
  local daemon_name="${RGW_DAEMON_NAME:-test.ceph153.larirr}"
  
  echo "→ User UID: $user_uid"
  echo "→ Display Name: $display_name"
  echo "→ Email: $email"
  echo "→ Daemon Name: $daemon_name"
  
  # JWT에서 sessionId 추출
  local session_id
  # JWT에서 sessionId 추출 (패딩 추가하여 macOS/Linux 호환)
  local payload=$(echo "$ACCESS_TOKEN" | cut -d'.' -f2)
  local padded_payload
  case $((${#payload} % 4)) in
      2) padded_payload="${payload}==" ;;
      3) padded_payload="${payload}=" ;;
      *) padded_payload="$payload" ;;
  esac
  session_id=$(echo "$padded_payload" | { base64 -D 2>/dev/null || base64 -d 2>/dev/null; } | $JQ_CMD -r '.sessionId // empty' 2>/dev/null)
  
  local resp
  resp=$(curl -ks -X POST "$DOMAIN/rgw/user?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "X-User-Id: $USER_ID" \
    -H "X-Session-Id: $session_id" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    -d '{
    "daemonName": "'"$daemon_name"'",
    "uid": "'"$user_uid"'",
    "displayName": "'"$display_name"'",
    "system": false,
    "accessKey": "",
    "secretKey": "",
    "email": "'"$email"'",
    "generateKey": true,
    "maxBuckets": 1000,
    "suspended": false,
    "quotas": [
      {"quotaType": "user", "enabled": true, "maxSizeKb": -1, "maxObjects": -1},
      {"quotaType": "bucket", "enabled": true, "maxSizeKb": -1, "maxObjects": -1}
    ]
  }')
  
  local return_code return_message
  return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
  return_message=$(echo "$resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
  
  echo "→ Return Code: $return_code"
  echo "→ Return Message: $return_message"
  
  if [[ "$return_code" == "200" || "$return_code" == "201" || "$return_message" == "COMMON_OK" || "$return_message" == "COMMON_CREATED" ]]; then
    ((success++))
    echo "✅ RGW User 생성 성공: $user_uid"
    OBJECT_USER_UID="$user_uid"
    OBJECT_DAEMON_NAME="$daemon_name"
  else
    ((fail++))
    failed_steps+=("RGW User 생성")
    echo "❌ RGW User 생성 실패"
    echo "$resp" | $JQ_CMD '.' 2>/dev/null || echo "$resp"
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 2. RGW User Role 생성
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "⏳ User 생성 완료 대기 중... (3초)"
  sleep 3
  
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "📦 [2] RGW User Role 생성"
  echo "──────────────────────────────────────────────────────────"
  ((total++))
  
  local role_name="bqa-role-${TS}"
  echo "→ Role Name: $role_name"
  
  local policy_doc='{ 
    "Version": "2012-10-17", 
    "Statement": [ 
        { 
            "Sid": "ExampleToAssumeRole", 
            "Effect": "Allow", 
            "Principal": { 
                 "AWS": "arn:aws:iam:::user/dashboard" 
            }, 
            "Action": "sts:AssumeRole", 
            "Resource": "arn:aws:iam:::role/example-role"    
        } 
    ] 
}'
  
  local role_resp
  role_resp=$(curl -ks -X POST "$DOMAIN/rgw/user/role?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "X-User-Id: $USER_ID" \
    -H "X-Session-Id: $session_id" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    -d '{
    "roleName": "'"$role_name"'",
    "rolePath": "/",
    "roleAssumePolicyDoc": "'"$(echo "$policy_doc" | sed 's/"/\\"/g' | tr '\n' ' ')"'"
  }')
  
  local role_return_code role_return_message
  role_return_code=$(echo "$role_resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
  role_return_message=$(echo "$role_resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
  
  echo "→ Return Code: $role_return_code"
  echo "→ Return Message: $role_return_message"
  
  if [[ "$role_return_code" == "200" || "$role_return_code" == "201" || "$role_return_message" == "COMMON_OK" || "$role_return_message" == "COMMON_CREATED" ]]; then
    ((success++))
    echo "✅ RGW User Role 생성 성공: $role_name"
    OBJECT_ROLE_NAME="$role_name"
  else
    ((fail++))
    failed_steps+=("RGW User Role 생성")
    echo "❌ RGW User Role 생성 실패"
    echo "$role_resp" | $JQ_CMD '.' 2>/dev/null || echo "$role_resp"
  fi
  
  # ─────────────────────────────────────────────────────────────
  # ids.env에 저장
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "💾 ids.env에 저장"
  echo "──────────────────────────────────────────────────────────"
  
  # 새로 생성된 값 임시 저장
  local new_user_uid="$OBJECT_USER_UID"
  local new_daemon_name="$OBJECT_DAEMON_NAME"
  local new_role_name="$OBJECT_ROLE_NAME"
  
  # 기존 ids.env 로드 (다른 카테고리 데이터 유지)
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
  fi
  
  # 새로 생성된 Object 값으로 덮어쓰기
  OBJECT_USER_UID="$new_user_uid"
  OBJECT_DAEMON_NAME="$new_daemon_name"
  OBJECT_ROLE_NAME="$new_role_name"
  
  # ids.env 파일 업데이트
  {
    echo "#!/bin/bash"
    echo "# Ceph SDS+ 생성된 리소스 ID 저장 파일"
    echo "# Updated at $(date '+%Y-%m-%d %H:%M:%S')"
    echo ""
    echo "# ====== Cluster ======"
    echo "export CLUSTER_POOL_NAME=\"${CLUSTER_POOL_NAME:-}\""
    echo "export CLUSTER_EC_PROFILE_NAME=\"${CLUSTER_EC_PROFILE_NAME:-}\""
    echo "export CLUSTER_ERASURE_POOL_NAME=\"${CLUSTER_ERASURE_POOL_NAME:-}\""
    echo ""
    echo "# ====== Block ======"
    echo "export BLOCK_IMAGE_NAME=\"${BLOCK_IMAGE_NAME:-}\""
    echo "export BLOCK_IMAGE_POOL=\"${BLOCK_IMAGE_POOL:-}\""
    echo "export BLOCK_SNAPSHOT_NAME=\"${BLOCK_SNAPSHOT_NAME:-}\""
    echo ""
    echo "# ====== Object ======"
    echo "export OBJECT_USER_UID=\"${OBJECT_USER_UID:-}\""
    echo "export OBJECT_DAEMON_NAME=\"${OBJECT_DAEMON_NAME:-}\""
    echo "export OBJECT_ROLE_NAME=\"${OBJECT_ROLE_NAME:-}\""
    echo "export OBJECT_BUCKET_NAME=\"${OBJECT_BUCKET_NAME:-}\""
    echo ""
    echo "# ====== File ======"
    echo "export FILE_FS_NAME=\"${FILE_FS_NAME:-}\""
  } > "$IDS_FILE"
  
  echo "→ OBJECT_USER_UID=$OBJECT_USER_UID"
  echo "→ OBJECT_DAEMON_NAME=$OBJECT_DAEMON_NAME"
  echo "→ OBJECT_ROLE_NAME=$OBJECT_ROLE_NAME"
  echo "✅ ids.env 저장 완료"
  
  # 결과 출력
  exec 1>&3 3>&-
  
  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))
  
  echo ""
  echo "======================================================================"
  echo "🛠️ Object Create Summary"
  echo "======================================================================"
  echo "Total: $total | Passed: $success | Failed: $fail"
  if (( fail > 0 )); then
    echo "❌ Failed: ${failed_steps[*]}"
  fi
  echo "======================================================================"
  
  [[ $fail -eq 0 ]]
}

# =============================================================================
# Object 리소스 삭제
# =============================================================================
delete_object_resources() {
  # 함수 안에서 SCRIPT_DIR 재설정 (스코프 문제 해결)
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  
  local script_start_time=$(date +%s)
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/ceph_object_delete_${TIMESTAMP}.log"
  
  mkdir -p "$(dirname "$LOG_FILE")"
  
  exec 3>&1
  exec > >(tee -a "$LOG_FILE") 2>&1
  
  if [[ ! -f "$IDS_FILE" ]]; then
    echo "❌ ids.env 파일이 없습니다."
    exec 1>&3 3>&-
    return 1
  fi
  
  source "$IDS_FILE"
  
  local total=0 success=0 fail=0
  local -a failed_steps=()
  
  echo "🗑️ Object 리소스 삭제 시작"
  echo "======================================================================"
  
  # 토큰 발급
  echo ""
  echo "🔄 [TOKEN] 토큰 발급 중..."
  source "$SCRIPT_DIR/../common/env.sh"
  # CEPH_DOMAIN을 DOMAIN으로 설정 (CEPH 스크립트용)
  export DOMAIN="$CEPH_DOMAIN"
  # CEPH_PROVIDER_ID를 PROVIDER_ID로 설정 (CEPH 스크립트용)
  export PROVIDER_ID="$CEPH_PROVIDER_ID"
  
  if bash "$SCRIPT_DIR/ceph_token_refresh.sh" issue; then
    echo "✅ 토큰 발급 성공"
    source "$SCRIPT_DIR/../common/env.sh"
    # CEPH_DOMAIN을 DOMAIN으로 재설정 (source 후 덮어씌워진 경우 대비)
    export DOMAIN="$CEPH_DOMAIN"
    # CEPH_PROVIDER_ID를 PROVIDER_ID로 재설정 (source 후 덮어씌워진 경우 대비)
    export PROVIDER_ID="$CEPH_PROVIDER_ID"
  else
    echo "❌ 토큰 발급 실패"
    exec 1>&3 3>&-
    return 1
  fi
  
  # JWT에서 sessionId 추출
  local session_id
  # JWT에서 sessionId 추출 (패딩 추가하여 macOS/Linux 호환)
  local payload=$(echo "$ACCESS_TOKEN" | cut -d'.' -f2)
  local padded_payload
  case $((${#payload} % 4)) in
      2) padded_payload="${payload}==" ;;
      3) padded_payload="${payload}=" ;;
      *) padded_payload="$payload" ;;
  esac
  session_id=$(echo "$padded_payload" | { base64 -D 2>/dev/null || base64 -d 2>/dev/null; } | $JQ_CMD -r '.sessionId // empty' 2>/dev/null)
  
  # ─────────────────────────────────────────────────────────────
  # 1. RGW User Role 삭제 (User 삭제 전에 먼저 삭제)
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$OBJECT_ROLE_NAME" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [1] RGW User Role 삭제: $OBJECT_ROLE_NAME"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local role_resp role_http_code
    role_resp=$(curl -ks -w "\n%{http_code}" -X DELETE "$DOMAIN/rgw/user/role/$OBJECT_ROLE_NAME?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "Content-Length: 0" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-User-Id: $USER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "Authorization: Bearer $ACCESS_TOKEN")
    
    role_http_code=$(echo "$role_resp" | tail -n1)
    role_resp=$(echo "$role_resp" | sed '$d')
    
    local role_return_code role_return_message
    role_return_code=$(echo "$role_resp" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)
    role_return_message=$(echo "$role_resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $role_return_code"
    
    if [[ "$role_return_code" == "200" || "$role_return_code" == "COMMON_OK" || "$role_return_message" == "COMMON_OK" ]]; then
      ((success++))
      echo "✅ RGW User Role 삭제 성공"
      OBJECT_ROLE_NAME=""
    else
      ((fail++))
      failed_steps+=("RGW User Role 삭제")
      echo "❌ RGW User Role 삭제 실패"
      if [[ -n "$role_return_message" ]]; then
        echo "→ 사유: $role_return_message"
      fi
    fi
  else
    echo "⚠️ 삭제할 RGW User Role이 없습니다."
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 2. RGW User 삭제
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$OBJECT_USER_UID" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [2] RGW User 삭제: $OBJECT_USER_UID"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local daemon="${OBJECT_DAEMON_NAME:-${RGW_DAEMON_NAME:-test.ceph153.larirr}}"
    
    local resp http_code
    resp=$(curl -ks -w "\n%{http_code}" -X DELETE "$DOMAIN/rgw/user/$OBJECT_USER_UID?daemonName=$daemon&provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "Content-Length: 0" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-User-Id: $USER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "Authorization: Bearer $ACCESS_TOKEN")
    
    http_code=$(echo "$resp" | tail -n1)
    resp=$(echo "$resp" | sed '$d')
    
    local return_code return_message
    return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)
    return_message=$(echo "$resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "COMMON_OK" || "$return_message" == "COMMON_OK" ]]; then
      ((success++))
      echo "✅ RGW User 삭제 성공"
      OBJECT_USER_UID=""
      OBJECT_DAEMON_NAME=""
    else
      ((fail++))
      failed_steps+=("RGW User 삭제")
      echo "❌ RGW User 삭제 실패"
      if [[ -n "$return_message" ]]; then
        echo "→ 사유: $return_message"
      fi
    fi
  else
    echo "⚠️ 삭제할 RGW User가 없습니다."
  fi
  
  # ids.env 업데이트 (삭제된 리소스 제거)
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
    {
      echo "#!/bin/bash"
      echo "# Ceph SDS+ 생성된 리소스 ID 저장 파일"
      echo "# Updated at $(date '+%Y-%m-%d %H:%M:%S')"
      echo ""
      echo "# ====== Cluster ======"
      echo "export CLUSTER_POOL_NAME=\"${CLUSTER_POOL_NAME:-}\""
      echo "export CLUSTER_EC_PROFILE_NAME=\"${CLUSTER_EC_PROFILE_NAME:-}\""
      echo "export CLUSTER_ERASURE_POOL_NAME=\"${CLUSTER_ERASURE_POOL_NAME:-}\""
      echo ""
      echo "# ====== Block ======"
      echo "export BLOCK_IMAGE_NAME=\"${BLOCK_IMAGE_NAME:-}\""
      echo "export BLOCK_IMAGE_POOL=\"${BLOCK_IMAGE_POOL:-}\""
      echo "export BLOCK_SNAPSHOT_NAME=\"${BLOCK_SNAPSHOT_NAME:-}\""
      echo ""
      echo "# ====== Object ======"
      echo "export OBJECT_USER_UID=\"${OBJECT_USER_UID:-}\""
      echo "export OBJECT_DAEMON_NAME=\"${OBJECT_DAEMON_NAME:-}\""
      echo "export OBJECT_ROLE_NAME=\"${OBJECT_ROLE_NAME:-}\""
      echo "export OBJECT_BUCKET_NAME=\"${OBJECT_BUCKET_NAME:-}\""
      echo ""
      echo "# ====== File ======"
      echo "export FILE_FS_NAME=\"${FILE_FS_NAME:-}\""
    } > "$IDS_FILE"
  fi
  
  # 결과 출력
  exec 1>&3 3>&-
  
  echo ""
  echo "======================================================================"
  echo "🗑️ Object Delete Summary"
  echo "======================================================================"
  echo "Total: $total | Passed: $success | Failed: $fail"
  if (( fail > 0 )); then
    echo "❌ Failed: ${failed_steps[*]}"
  fi
  echo "======================================================================"
  
  [[ $fail -eq 0 ]]
}

# 스크립트가 직접 실행된 경우
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_object_resources or delete_object_resources"
fi
