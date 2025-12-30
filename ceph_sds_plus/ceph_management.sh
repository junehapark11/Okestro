#!/bin/bash
# Ceph SDS+ Management 관리 스크립트
# - 서비스 / 데몬 생성/삭제

# CEPH_SCRIPT_DIR이 있으면 사용, 없으면 계산
SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
IDS_FILE="$SCRIPT_DIR/ids.env"

# 공통 함수 로드
if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/ceph_common.sh"
fi

# =============================================================================
# Management 리소스 생성
# =============================================================================
create_management_resources() {
  # 함수 안에서 SCRIPT_DIR 재설정 (스코프 문제 해결)
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  
  local script_start_time=$(date +%s)
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/ceph_management_create_${TIMESTAMP}.log"
  
  mkdir -p "$(dirname "$LOG_FILE")"
  
  exec 3>&1
  exec > >(tee -a "$LOG_FILE") 2>&1
  
  local total=0 success=0 fail=0
  local -a failed_steps=()
  
  # 타임스탬프 생성 (중복 방지용)
  local TS=$(date +%Y%m%d%H%M)
  
  echo "🚀 Management 리소스 생성 시작"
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
  # 1. NFS 서비스 생성
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "📦 [1] NFS 서비스 생성"
  echo "──────────────────────────────────────────────────────────"
  ((total++))
  
  local nfs_service_id="bqa-nfs-${TS}"
  local nfs_service_name="nfs.${nfs_service_id}"
  echo "→ Service ID: $nfs_service_id"
  echo "→ Service Name: $nfs_service_name"
  
  local resp
  resp=$(curl -ks -X POST "$DOMAIN/cluster/service?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    -d '{
      "serviceSpec": {
        "serviceType": "nfs",
        "unmanaged": false,
        "placement": {
          "count": "1"
        },
        "serviceId": "'"$nfs_service_id"'"
      },
      "serviceName": "'"$nfs_service_name"'"
    }')
  
  local return_code
  return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
  
  if [[ "$return_code" == "200" || "$return_code" == "201" || "$return_code" == "COMMON_OK" ]]; then
    ((success++))
    echo "✅ NFS 서비스 생성 성공: $nfs_service_name"
    MGMT_NFS_SERVICE_NAME="$nfs_service_name"
  else
    ((fail++))
    failed_steps+=("NFS 서비스 생성")
    echo "❌ NFS 서비스 생성 실패"
    echo "$resp" | $JQ_CMD '.' 2>/dev/null || echo "$resp"
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 2. MDS 서비스 생성
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "⏳ 서비스 생성 대기 중... (3초)"
  sleep 3
  
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "📦 [2] MDS 서비스 생성"
  echo "──────────────────────────────────────────────────────────"
  ((total++))
  
  local mds_service_id="bqa-mds-${TS}"
  local mds_service_name="mds.${mds_service_id}"
  echo "→ Service ID: $mds_service_id"
  echo "→ Service Name: $mds_service_name"
  
  resp=$(curl -ks -X POST "$DOMAIN/cluster/service?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    -d '{
      "serviceSpec": {
        "serviceType": "mds",
        "unmanaged": false,
        "placement": {
          "count": "1"
        },
        "serviceId": "'"$mds_service_id"'"
      },
      "serviceName": "'"$mds_service_name"'"
    }')
  
  return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
  
  if [[ "$return_code" == "200" || "$return_code" == "201" || "$return_code" == "COMMON_OK" ]]; then
    ((success++))
    echo "✅ MDS 서비스 생성 성공: $mds_service_name"
    MGMT_MDS_SERVICE_NAME="$mds_service_name"
  else
    ((fail++))
    failed_steps+=("MDS 서비스 생성")
    echo "❌ MDS 서비스 생성 실패"
    echo "$resp" | $JQ_CMD '.' 2>/dev/null || echo "$resp"
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 3. RGW 서비스 생성
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "⏳ 서비스 생성 대기 중... (3초)"
  sleep 3
  
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "📦 [3] RGW 서비스 생성"
  echo "──────────────────────────────────────────────────────────"
  ((total++))
  
  local rgw_service_id="bqa-rgw-${TS}"
  local rgw_service_name="rgw.${rgw_service_id}"
  echo "→ Service ID: $rgw_service_id"
  echo "→ Service Name: $rgw_service_name"
  
  resp=$(curl -ks -X POST "$DOMAIN/cluster/service?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    -d '{
      "serviceSpec": {
        "serviceType": "rgw",
        "unmanaged": false,
        "placement": {
          "count": "1"
        },
        "serviceId": "'"$rgw_service_id"'"
      },
      "serviceName": "'"$rgw_service_name"'"
    }')
  
  return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
  
  if [[ "$return_code" == "200" || "$return_code" == "201" || "$return_code" == "COMMON_OK" ]]; then
    ((success++))
    echo "✅ RGW 서비스 생성 성공: $rgw_service_name"
    MGMT_RGW_SERVICE_NAME="$rgw_service_name"
  else
    ((fail++))
    failed_steps+=("RGW 서비스 생성")
    echo "❌ RGW 서비스 생성 실패"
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
  local new_nfs_service_name="$MGMT_NFS_SERVICE_NAME"
  local new_mds_service_name="$MGMT_MDS_SERVICE_NAME"
  local new_rgw_service_name="$MGMT_RGW_SERVICE_NAME"
  
  # 기존 ids.env 로드 (다른 카테고리 데이터 유지)
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
  fi
  
  # 새로 생성된 Management 값으로 덮어쓰기
  MGMT_NFS_SERVICE_NAME="$new_nfs_service_name"
  MGMT_MDS_SERVICE_NAME="$new_mds_service_name"
  MGMT_RGW_SERVICE_NAME="$new_rgw_service_name"
  
  # ids.env 파일 업데이트
  {
    echo "#!/bin/bash"
    echo "# Ceph SDS+ 생성된 리소스 ID 저장 파일"
    echo "# Updated at $(date '+%Y-%m-%d %H:%M:%S')"
    echo ""
    echo "# ====== Management ======"
    echo "export MGMT_NFS_SERVICE_NAME=\"${MGMT_NFS_SERVICE_NAME:-}\""
    echo "export MGMT_MDS_SERVICE_NAME=\"${MGMT_MDS_SERVICE_NAME:-}\""
    echo "export MGMT_RGW_SERVICE_NAME=\"${MGMT_RGW_SERVICE_NAME:-}\""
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
  
  echo "→ MGMT_NFS_SERVICE_NAME=$MGMT_NFS_SERVICE_NAME"
  echo "→ MGMT_MDS_SERVICE_NAME=$MGMT_MDS_SERVICE_NAME"
  echo "→ MGMT_RGW_SERVICE_NAME=$MGMT_RGW_SERVICE_NAME"
  echo "✅ ids.env 저장 완료"
  
  # 결과 출력
  exec 1>&3 3>&-
  
  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))
  
  echo ""
  echo "======================================================================"
  echo "🛠️ Management Create Summary"
  echo "======================================================================"
  echo "Total: $total | Passed: $success | Failed: $fail"
  if (( fail > 0 )); then
    echo "❌ Failed: ${failed_steps[*]}"
  fi
  echo "======================================================================"
  
  [[ $fail -eq 0 ]]
}

# =============================================================================
# Management 리소스 삭제
# =============================================================================
delete_management_resources() {
  # 함수 안에서 SCRIPT_DIR 재설정 (스코프 문제 해결)
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  
  local script_start_time=$(date +%s)
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/ceph_management_delete_${TIMESTAMP}.log"
  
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
  
  echo "🗑️ Management 리소스 삭제 시작"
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
  # 1. RGW 서비스 삭제 (역순으로 삭제)
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$MGMT_RGW_SERVICE_NAME" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [1] RGW 서비스 삭제: $MGMT_RGW_SERVICE_NAME"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local resp http_code
    resp=$(curl -ks -w "\n%{http_code}" -X DELETE "$DOMAIN/cluster/service/$MGMT_RGW_SERVICE_NAME?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "X-User-Id: $USER_ID" \
      -H "Authorization: Bearer $ACCESS_TOKEN")
    
    http_code=$(echo "$resp" | tail -n1)
    resp=$(echo "$resp" | sed '$d')
    
    local return_code return_message
    return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)
    return_message=$(echo "$resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "COMMON_OK" || "$return_message" == "COMMON_OK" ]]; then
      ((success++))
      echo "✅ RGW 서비스 삭제 성공"
      MGMT_RGW_SERVICE_NAME=""
    else
      ((fail++))
      failed_steps+=("RGW 서비스 삭제")
      echo "❌ RGW 서비스 삭제 실패"
      if [[ -n "$return_message" ]]; then
        echo "→ 사유: $return_message"
      fi
    fi
  else
    echo ""
    echo "⚠️ 삭제할 RGW 서비스가 없습니다."
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 2. MDS 서비스 삭제
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$MGMT_MDS_SERVICE_NAME" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [2] MDS 서비스 삭제: $MGMT_MDS_SERVICE_NAME"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    resp=$(curl -ks -w "\n%{http_code}" -X DELETE "$DOMAIN/cluster/service/$MGMT_MDS_SERVICE_NAME?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "X-User-Id: $USER_ID" \
      -H "Authorization: Bearer $ACCESS_TOKEN")
    
    http_code=$(echo "$resp" | tail -n1)
    resp=$(echo "$resp" | sed '$d')
    
    return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)
    return_message=$(echo "$resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "COMMON_OK" || "$return_message" == "COMMON_OK" ]]; then
      ((success++))
      echo "✅ MDS 서비스 삭제 성공"
      MGMT_MDS_SERVICE_NAME=""
    else
      ((fail++))
      failed_steps+=("MDS 서비스 삭제")
      echo "❌ MDS 서비스 삭제 실패"
      if [[ -n "$return_message" ]]; then
        echo "→ 사유: $return_message"
      fi
    fi
  else
    echo ""
    echo "⚠️ 삭제할 MDS 서비스가 없습니다."
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 3. NFS 서비스 삭제
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$MGMT_NFS_SERVICE_NAME" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [3] NFS 서비스 삭제: $MGMT_NFS_SERVICE_NAME"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    resp=$(curl -ks -w "\n%{http_code}" -X DELETE "$DOMAIN/cluster/service/$MGMT_NFS_SERVICE_NAME?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "X-User-Id: $USER_ID" \
      -H "Authorization: Bearer $ACCESS_TOKEN")
    
    http_code=$(echo "$resp" | tail -n1)
    resp=$(echo "$resp" | sed '$d')
    
    return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)
    return_message=$(echo "$resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $return_code"
    
    if [[ "$return_code" == "200" || "$return_code" == "COMMON_OK" || "$return_message" == "COMMON_OK" ]]; then
      ((success++))
      echo "✅ NFS 서비스 삭제 성공"
      MGMT_NFS_SERVICE_NAME=""
    else
      ((fail++))
      failed_steps+=("NFS 서비스 삭제")
      echo "❌ NFS 서비스 삭제 실패"
      if [[ -n "$return_message" ]]; then
        echo "→ 사유: $return_message"
      fi
    fi
  else
    echo ""
    echo "⚠️ 삭제할 NFS 서비스가 없습니다."
  fi
  
  # ids.env 업데이트 (삭제된 리소스 제거)
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
    {
      echo "#!/bin/bash"
      echo "# Ceph SDS+ 생성된 리소스 ID 저장 파일"
      echo "# Updated at $(date '+%Y-%m-%d %H:%M:%S')"
      echo ""
      echo "# ====== Management ======"
      echo "export MGMT_NFS_SERVICE_NAME=\"${MGMT_NFS_SERVICE_NAME:-}\""
      echo "export MGMT_MDS_SERVICE_NAME=\"${MGMT_MDS_SERVICE_NAME:-}\""
      echo "export MGMT_RGW_SERVICE_NAME=\"${MGMT_RGW_SERVICE_NAME:-}\""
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
  echo "🗑️ Management Delete Summary"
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
  echo "Usage: source this file and call create_management_resources or delete_management_resources"
fi




