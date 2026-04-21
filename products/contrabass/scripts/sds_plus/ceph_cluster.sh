#!/bin/bash
# CEPH (SDS+) Cluster 관리 스크립트
# - Pool 생성/삭제

# CEPH_SCRIPT_DIR이 있으면 사용, 없으면 계산
SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
IDS_FILE="${CEPH_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.ceph.env"

# 공통 함수 로드
if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/ceph_common.sh"
fi

# =============================================================================
# Cluster 리소스 생성
# =============================================================================
create_cluster_resources() {
  # 함수 안에서 SCRIPT_DIR 재설정 (스코프 문제 해결)
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  
  local script_start_time=$(date +%s)
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/ceph/create/ceph_cluster_create_${TIMESTAMP}.log"
  
  mkdir -p "$(dirname "$LOG_FILE")"
  
  exec 3>&1
  exec > >(tee -a "$LOG_FILE") 2>&1
  
  local total=0 success=0 fail=0
  local -a failed_steps=()
  
  # 타임스탬프 생성 (중복 방지용)
  local TS=$(date +%Y%m%d%H%M)
  
  echo "🚀 Cluster 리소스 생성 시작"
  echo "======================================================================"
  
  # 토큰 발급
  echo ""
  echo "🔄 [TOKEN] 토큰 발급 중..."
  source "$_ROOT/config/env.sh"
  # CEPH_DOMAIN을 DOMAIN으로 설정 (CEPH 스크립트용)
  export DOMAIN="$CEPH_DOMAIN"
  # 선택한 Provider ID가 있으면 우선 사용, 없으면 env.sh의 값 사용
  if [[ -n "${SELECTED_PROVIDER_ID:-}" ]]; then
    export CEPH_PROVIDER_ID="$SELECTED_PROVIDER_ID"
    export PROVIDER_ID="$SELECTED_PROVIDER_ID"
  else
    export PROVIDER_ID="${CEPH_PROVIDER_ID:-}"
  fi
  
  if bash "$SCRIPT_DIR/ceph_token_refresh.sh" issue; then
    echo "✅ 토큰 발급 성공"
    source "$_ROOT/config/env.sh"
    # CEPH_DOMAIN을 DOMAIN으로 재설정 (source 후 덮어씌워진 경우 대비)
    export DOMAIN="$CEPH_DOMAIN"
    # 선택한 Provider ID가 있으면 우선 사용, 없으면 env.sh의 값 사용 (source 후 덮어씌워진 경우 대비)
    if [[ -n "${SELECTED_PROVIDER_ID:-}" ]]; then
      export CEPH_PROVIDER_ID="$SELECTED_PROVIDER_ID"
      export PROVIDER_ID="$SELECTED_PROVIDER_ID"
    else
      export PROVIDER_ID="${CEPH_PROVIDER_ID:-}"
    fi
  else
    echo "❌ 토큰 발급 실패"
    exec 1>&3 3>&-
    return 1
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 1. Pool 생성 (Replicated)
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "📦 [1] Pool 생성 (Replicated)"
  echo "──────────────────────────────────────────────────────────"
  ((total++))
  
  local pool_name="bqa-pool-${TS}"
  echo "→ Pool Name: $pool_name"
  
  local resp
  resp=$(curl -ks -X POST "$DOMAIN/cluster/pool?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    -d '{
    "pool": "'"$pool_name"'",
    "poolType": "replicated",
    "pgAutoscaleMode": "on",
    "pgNum": 32,
    "size": 3,
    "flags": [],
    "applicationMetadata": ["cephfs", "rbd", "rgw"],
    "compressionMode": "none",
    "quotaMaxBytes": 536870912000,
    "quotaMaxObjects": "128000",
    "ruleName": "replicated_rule"
  }')
  
  local return_code
  return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
  
  if [[ "$return_code" == "200" || "$return_code" == "201" || "$return_code" == "COMMON_OK" ]]; then
    ((success++))
    echo "✅ Pool 생성 성공: $pool_name"
    CLUSTER_POOL_NAME="$pool_name"
  else
    ((fail++))
    failed_steps+=("Pool 생성")
    echo "❌ Pool 생성 실패"
    echo "$resp" | $JQ_CMD '.' 2>/dev/null || echo "$resp"
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 2. EC Profile 생성
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "⏳ Pool 생성 완료 대기 중... (3초)"
  sleep 3
  
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "📦 [2] EC Profile 생성"
  echo "──────────────────────────────────────────────────────────"
  ((total++))
  
  local ec_profile_name="bqa-ec-${TS}"
  echo "→ EC Profile Name: $ec_profile_name"
  
  resp=$(curl -ks -X POST "$DOMAIN/cluster/pool/ec-profile?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    -d '{
    "name": "'"$ec_profile_name"'",
    "plugin": "jerasure",
    "k": 4,
    "m": 2,
    "crushFailureDomain": "osd",
    "crushRoot": "default",
    "directory": "/usr/lib64/ceph/erasure-code",
    "packetsize": 2048,
    "technique": "reed_sol_van"
  }')
  
  return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
  
  if [[ "$return_code" == "200" || "$return_code" == "201" || "$return_code" == "COMMON_OK" ]]; then
    ((success++))
    echo "✅ EC Profile 생성 성공: $ec_profile_name"
    CLUSTER_EC_PROFILE_NAME="$ec_profile_name"
  else
    ((fail++))
    failed_steps+=("EC Profile 생성")
    echo "❌ EC Profile 생성 실패"
    echo "$resp" | $JQ_CMD '.' 2>/dev/null || echo "$resp"
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 3. Erasure Pool 생성
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "⏳ EC Profile 생성 완료 대기 중... (3초)"
  sleep 3
  
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "📦 [3] Erasure Pool 생성"
  echo "──────────────────────────────────────────────────────────"
  ((total++))
  
  local erasure_pool_name="bqa-erasure-pool-${TS}"
  echo "→ Erasure Pool Name: $erasure_pool_name"
  
  resp=$(curl -ks -X POST "$DOMAIN/cluster/pool?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    -d '{
    "pool": "'"$erasure_pool_name"'",
    "poolType": "erasure",
    "pgAutoscaleMode": "on",
    "pgNum": 32,
    "size": 4,
    "applicationMetadata": ["cephfs", "rbd", "rgw"],
    "compressionMode": "none",
    "erasureCodeProfile": "'"$ec_profile_name"'",
    "flags": ["ec_overwrites"],
    "quotaMaxBytes": 536870912000,
    "quotaMaxObjects": "12800"
  }')
  
  return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
  
  if [[ "$return_code" == "200" || "$return_code" == "201" || "$return_code" == "COMMON_OK" ]]; then
    ((success++))
    echo "✅ Erasure Pool 생성 성공: $erasure_pool_name"
    CLUSTER_ERASURE_POOL_NAME="$erasure_pool_name"
  else
    ((fail++))
    failed_steps+=("Erasure Pool 생성")
    echo "❌ Erasure Pool 생성 실패"
    echo "$resp" | $JQ_CMD '.' 2>/dev/null || echo "$resp"
  fi
  
  # ─────────────────────────────────────────────────────────────
  # ids.env에 저장
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "💾 ids.env에 저장"
  echo "──────────────────────────────────────────────────────────"
  
  # 새로 생성된 값 임시 저장
  local new_ec_profile_name="$CLUSTER_EC_PROFILE_NAME"
  local new_pool_name="$CLUSTER_POOL_NAME"
  local new_erasure_pool_name="$CLUSTER_ERASURE_POOL_NAME"
  
  # 기존 ids.env 로드 (다른 카테고리 데이터 유지)
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
  fi
  
  # 새로 생성된 Cluster 값으로 덮어쓰기
  CLUSTER_EC_PROFILE_NAME="$new_ec_profile_name"
  CLUSTER_POOL_NAME="$new_pool_name"
  CLUSTER_ERASURE_POOL_NAME="$new_erasure_pool_name"
  
  # ids.env 파일 업데이트
  {
    echo "#!/bin/bash"
    echo "# CEPH (SDS+) 생성된 리소스 ID 저장 파일"
    echo "# Updated at $(date '+%Y-%m-%d %H:%M:%S')"
    echo ""
    echo "# ====== Provider & Cluster ======"
    echo "export SELECTED_PROVIDER_ID=\"${SELECTED_PROVIDER_ID:-}\""
    echo "export CEPH_PROVIDER_ID=\"${CEPH_PROVIDER_ID:-}\""
    echo "export CEPH_CLUSTER_ID=\"${CEPH_CLUSTER_ID:-}\""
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
    echo "export OBJECT_BUCKET_ID=\"${OBJECT_BUCKET_ID:-}\""
    echo ""
    echo "# ====== File ======"
    echo "export FILE_FS_NAME=\"${FILE_FS_NAME:-}\""
    echo "export FILE_FS_ID=\"${FILE_FS_ID:-}\""
    echo "export FILE_VOLGROUP_NAME=\"${FILE_VOLGROUP_NAME:-}\""
    echo "export FILE_SUBVOL_NAME=\"${FILE_SUBVOL_NAME:-}\""
    echo "export FILE_SNAPSHOT_NAME=\"${FILE_SNAPSHOT_NAME:-}\""
  } > "$IDS_FILE"
  
  echo "→ CLUSTER_POOL_NAME=$CLUSTER_POOL_NAME"
  echo "→ CLUSTER_EC_PROFILE_NAME=$CLUSTER_EC_PROFILE_NAME"
  echo "→ CLUSTER_ERASURE_POOL_NAME=$CLUSTER_ERASURE_POOL_NAME"
  
  echo "✅ ids.env 저장 완료"
  
  # 결과 출력
  exec 1>&3 3>&-
  
  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))
  
  echo ""
  echo "======================================================================"
  echo "🛠️ Cluster Create Summary"
  echo "======================================================================"
  echo "Total: $total | Passed: $success | Failed: $fail"
  if (( fail > 0 )); then
    echo "❌ Failed: ${failed_steps[*]}"
  fi
  echo "======================================================================"
  
  [[ $fail -eq 0 ]]
}

# =============================================================================
# Cluster 리소스 삭제
# =============================================================================
delete_cluster_resources() {
  # 함수 안에서 SCRIPT_DIR 재설정 (스코프 문제 해결)
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  
  local script_start_time=$(date +%s)
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/ceph/delete/ceph_cluster_delete_${TIMESTAMP}.log"
  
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
  
  echo "🗑️ Cluster 리소스 삭제 시작"
  echo "======================================================================"
  
  # 토큰 발급
  echo ""
  echo "🔄 [TOKEN] 토큰 발급 중..."
  source "$_ROOT/config/env.sh"
  # CEPH_DOMAIN을 DOMAIN으로 설정 (CEPH 스크립트용)
  export DOMAIN="$CEPH_DOMAIN"
  # 선택한 Provider ID가 있으면 우선 사용, 없으면 env.sh의 값 사용
  if [[ -n "${SELECTED_PROVIDER_ID:-}" ]]; then
    export CEPH_PROVIDER_ID="$SELECTED_PROVIDER_ID"
    export PROVIDER_ID="$SELECTED_PROVIDER_ID"
  else
    export PROVIDER_ID="${CEPH_PROVIDER_ID:-}"
  fi
  
  if bash "$SCRIPT_DIR/ceph_token_refresh.sh" issue; then
    echo "✅ 토큰 발급 성공"
    source "$_ROOT/config/env.sh"
    # CEPH_DOMAIN을 DOMAIN으로 재설정 (source 후 덮어씌워진 경우 대비)
    export DOMAIN="$CEPH_DOMAIN"
    # 선택한 Provider ID가 있으면 우선 사용, 없으면 env.sh의 값 사용 (source 후 덮어씌워진 경우 대비)
    if [[ -n "${SELECTED_PROVIDER_ID:-}" ]]; then
      export CEPH_PROVIDER_ID="$SELECTED_PROVIDER_ID"
      export PROVIDER_ID="$SELECTED_PROVIDER_ID"
    else
      export PROVIDER_ID="${CEPH_PROVIDER_ID:-}"
    fi
  else
    echo "❌ 토큰 발급 실패"
    exec 1>&3 3>&-
    return 1
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 1. Erasure Pool 삭제 (먼저 삭제해야 EC Profile 삭제 가능)
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$CLUSTER_ERASURE_POOL_NAME" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [1] Erasure Pool 삭제: $CLUSTER_ERASURE_POOL_NAME"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local resp http_code
    resp=$(curl -ks -w "\n%{http_code}" -X DELETE "$DOMAIN/cluster/pool/$CLUSTER_ERASURE_POOL_NAME?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "Content-Length: 0" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "Authorization: Bearer $ACCESS_TOKEN")
    
    http_code=$(echo "$resp" | tail -n1)
    resp=$(echo "$resp" | sed '$d')
    
    local return_code return_message
    return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)
    return_message=$(echo "$resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "COMMON_OK" || "$return_message" == "COMMON_OK" ]]; then
      ((success++))
      echo "✅ Erasure Pool 삭제 성공"
      CLUSTER_ERASURE_POOL_NAME=""
    else
      ((fail++))
      failed_steps+=("Erasure Pool 삭제")
      echo "❌ Erasure Pool 삭제 실패"
      if [[ -n "$return_message" ]]; then
        echo "→ 사유: $return_message"
      fi
    fi
  else
    echo "⚠️ 삭제할 Erasure Pool이 없습니다."
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 2. EC Profile 삭제
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$CLUSTER_EC_PROFILE_NAME" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [2] EC Profile 삭제: $CLUSTER_EC_PROFILE_NAME"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local resp2 http_code2
    resp2=$(curl -ks -w "\n%{http_code}" -X DELETE "$DOMAIN/cluster/pool/ec-profile/$CLUSTER_EC_PROFILE_NAME?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "Content-Length: 0" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "Authorization: Bearer $ACCESS_TOKEN")
    
    http_code2=$(echo "$resp2" | tail -n1)
    resp2=$(echo "$resp2" | sed '$d')
    
    local return_code2 return_message2
    return_code2=$(echo "$resp2" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)
    return_message2=$(echo "$resp2" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $return_code2"
    
    if [[ "$return_code2" == "200" || "$return_code2" == "COMMON_OK" || "$return_message2" == "COMMON_OK" ]]; then
      ((success++))
      echo "✅ EC Profile 삭제 성공"
      CLUSTER_EC_PROFILE_NAME=""
    else
      ((fail++))
      failed_steps+=("EC Profile 삭제")
      echo "❌ EC Profile 삭제 실패"
      if [[ -n "$return_message2" ]]; then
        echo "→ 사유: $return_message2"
      fi
    fi
  else
    echo "⚠️ 삭제할 EC Profile이 없습니다."
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 3. Pool 삭제 (Replicated)
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$CLUSTER_POOL_NAME" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [3] Pool 삭제: $CLUSTER_POOL_NAME"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local resp3 http_code3
    resp3=$(curl -ks -w "\n%{http_code}" -X DELETE "$DOMAIN/cluster/pool/$CLUSTER_POOL_NAME?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "Content-Length: 0" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "Authorization: Bearer $ACCESS_TOKEN")
    
    http_code3=$(echo "$resp3" | tail -n1)
    resp3=$(echo "$resp3" | sed '$d')
    
    local return_code3 return_message3
    return_code3=$(echo "$resp3" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)
    return_message3=$(echo "$resp3" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $return_code3"
    
    if [[ "$return_code3" == "200" || "$return_code3" == "COMMON_OK" || "$return_message3" == "COMMON_OK" ]]; then
      ((success++))
      echo "✅ Pool 삭제 성공"
      CLUSTER_POOL_NAME=""
    else
      ((fail++))
      failed_steps+=("Pool 삭제")
      echo "❌ Pool 삭제 실패"
      if [[ -n "$return_message3" ]]; then
        echo "→ 사유: $return_message3"
      fi
    fi
  else
    echo "⚠️ 삭제할 Pool이 없습니다."
  fi
  
  # ids.env 업데이트 (삭제된 리소스 제거)
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
    {
      echo "#!/bin/bash"
      echo "# CEPH (SDS+) 생성된 리소스 ID 저장 파일"
      echo "# Updated at $(date '+%Y-%m-%d %H:%M:%S')"
      echo ""
      echo "# ====== Cluster ======"
      echo "export CLUSTER_POOL_NAME=\"${CLUSTER_POOL_NAME:-}\""
      echo "export CLUSTER_EC_PROFILE_NAME=\"${CLUSTER_EC_PROFILE_NAME:-}\""
      echo "export CLUSTER_ERASURE_POOL_NAME=\"${CLUSTER_ERASURE_POOL_NAME:-}\""
      echo ""
      echo "# ====== Block ======"
      echo "export BLOCK_IMAGE_NAME=\"${BLOCK_IMAGE_NAME:-}\""
      echo ""
      echo "# ====== Object ======"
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
  echo "🗑️ Cluster Delete Summary"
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
  echo "Usage: source this file and call create_cluster_resources or delete_cluster_resources"
fi
