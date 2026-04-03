#!/bin/bash
# Ceph SDS+ Block Storage 관리 스크립트
# - RBD Image 생성/삭제

# CEPH_SCRIPT_DIR이 있으면 사용, 없으면 계산
SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
IDS_FILE="$SCRIPT_DIR/ids.env"

# 공통 함수 로드
if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/ceph_common.sh"
fi

# =============================================================================
# Block 리소스 생성
# 인자: "304" (3.0.4) 또는 "305" (3.0.5) - 305인 경우 NVMe Subsystem 생성 포함
# =============================================================================
create_block_resources() {
  # 함수 안에서 SCRIPT_DIR 재설정 (스코프 문제 해결)
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  local BLOCK_VERSION="${1:-304}"
  
  local script_start_time=$(date +%s)
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/ceph_block_create_${TIMESTAMP}.log"
  
  mkdir -p "$(dirname "$LOG_FILE")"
  
  exec 3>&1
  exec > >(tee -a "$LOG_FILE") 2>&1
  
  local total=0 success=0 fail=0
  local -a failed_steps=()
  
  # 타임스탬프 생성 (중복 방지용)
  local TS=$(date +%Y%m%d%H%M)
  
  echo "🚀 Block 리소스 생성 시작 (버전: $BLOCK_VERSION)"
  echo "======================================================================"
  
  # 토큰 발급
  echo ""
  echo "🔄 [TOKEN] 토큰 발급 중..."
  source "$SCRIPT_DIR/../common/env.sh"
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
    source "$SCRIPT_DIR/../common/env.sh"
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
  
  # JWT에서 sessionId 추출 (공통 사용)
  local session_id
  local payload=$(echo "$ACCESS_TOKEN" | cut -d'.' -f2)
  local padded_payload
  case $((${#payload} % 4)) in
      2) padded_payload="${payload}==" ;;
      3) padded_payload="${payload}=" ;;
      *) padded_payload="$payload" ;;
  esac
  session_id=$(echo "$padded_payload" | { base64 -D 2>/dev/null || base64 -d 2>/dev/null; } | $JQ_CMD -r '.sessionId // empty' 2>/dev/null)
  
  # ─────────────────────────────────────────────────────────────
  # [0] NVMe Subsystem 생성 (3.0.5 전용)
  # ※ 삭제 시 API 이슈로 스크립트 삭제가 실패할 수 있음 → 수동 삭제 필요
  # ─────────────────────────────────────────────────────────────
  if [[ "$BLOCK_VERSION" == "305" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "📦 [0] NVMe Subsystem 생성 (3.0.5)"
    echo "   ※ 삭제 시 수동 삭제가 필요할 수 있습니다. (API 제한)"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    # nqn: nqn.2026-03.com.ceph:{timestamp} (고유값)
    local nqn_ts=$(date +%s)000
    local nqn="nqn.2026-03.com.ceph:$nqn_ts"
    
    echo "→ NQN: $nqn"
    
    local nvme_resp
    nvme_resp=$(curl -ks -X POST "$DOMAIN/rbd/nvme/subsystem?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-User-Id: $USER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d '{
      "nqn": "'"$nqn"'",
      "maxNamespaces": 1024,
      "gwGroup": "default",
      "enableHa": true
    }')
    
    local nvme_return_code nvme_return_message
    nvme_return_code=$(echo "$nvme_resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
    nvme_return_message=$(echo "$nvme_resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $nvme_return_code"
    echo "→ Return Message: $nvme_return_message"
    echo "→ 전체 응답:"
    echo "$nvme_resp" | $JQ_CMD '.' 2>/dev/null || echo "$nvme_resp"
    
    if [[ "$nvme_return_code" == "200" || "$nvme_return_code" == "201" || "$nvme_return_code" == "COMMON_OK" || "$nvme_return_message" == "COMMON_OK" || "$nvme_return_message" == "COMMON_CREATED" ]]; then
      ((success++))
      echo "✅ NVMe Subsystem 생성 성공: $nqn"
      echo "   ※ 삭제 시: Ceph 콘솔에서 수동 삭제가 필요할 수 있습니다."
      BLOCK_NVME_NQN="$nqn"
    else
      ((fail++))
      failed_steps+=("NVMe Subsystem 생성")
      echo "❌ NVMe Subsystem 생성 실패"
    fi
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 1. RBD Image 생성
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "📦 [1] RBD Image 생성"
  echo "──────────────────────────────────────────────────────────"
  ((total++))
  
  local image_name="bqa-image-${TS}"
  
  # ids.env에서 CLUSTER_POOL_NAME 로드 (없으면 기본값 "images")
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
  fi
  local pool_name="${CLUSTER_POOL_NAME:-images}"
  echo "→ Image Name: $image_name"
  echo "→ Pool Name: $pool_name"
  echo "→ Session ID: $session_id"
  echo "→ User ID: $USER_ID"
  
  local resp
  resp=$(curl -ks -X POST "$DOMAIN/rbd/image?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "X-User-Id: $USER_ID" \
    -H "X-Session-Id: $session_id" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    -d '{
    "poolName": "'"$pool_name"'",
    "namespace": null,
    "name": "'"$image_name"'",
    "size": 1073741824,
    "configuration": {
      "rbdQosBpsLimit": null,
      "rbdQosIopsLimit": null,
      "rbdQosReadBpsLimit": null,
      "rbdQosReadIopsLimit": null,
      "rbdQosBpsBurst": null,
      "rbdQosIopsBurst": null,
      "rbdQosReadBpsBurst": null,
      "rbdQosReadIopsBurst": null,
      "rbdQosWriteBpsLimit": null,
      "rbdQosWriteIopsLimit": null,
      "rbdQosWriteBpsBurst": null,
      "rbdQosWriteIopsBurst": null
    },
    "features": ["deep-flatten", "exclusive-lock", "fast-diff", "layering", "object-map"],
    "imageMirrorMode": "",
    "objSize": 4194304,
    "scheduleInterval": "",
    "stripeCount": 1,
    "stripeUnit": 4194304
  }')
  
  local return_code return_message
  return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
  return_message=$(echo "$resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
  
  echo "→ Return Code: $return_code"
  echo "→ Return Message: $return_message"
  
  # 디버그: 전체 응답 출력
  echo "→ 전체 응답:"
  echo "$resp" | $JQ_CMD '.' 2>/dev/null || echo "$resp"
  
  if [[ "$return_code" == "200" || "$return_code" == "201" || "$return_code" == "COMMON_OK" || "$return_message" == "COMMON_OK" || "$return_message" == "COMMON_CREATED" ]]; then
    ((success++))
    echo "✅ RBD Image 생성 성공: $image_name"
    BLOCK_IMAGE_NAME="$image_name"
    BLOCK_IMAGE_POOL="$pool_name"
  else
    ((fail++))
    failed_steps+=("RBD Image 생성")
    echo "❌ RBD Image 생성 실패"
    echo "$resp" | $JQ_CMD '.' 2>/dev/null || echo "$resp"
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 2. RBD Image Snapshot 생성
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$BLOCK_IMAGE_NAME" && -n "$BLOCK_IMAGE_POOL" ]]; then
    echo ""
    echo "⏳ 이미지 생성 완료 대기 중... (3초)"
    sleep 3
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "📦 [2] RBD Image Snapshot 생성"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local snapshot_name="${BLOCK_IMAGE_NAME}_$(date '+%Y-%m-%dT%H:%M:%S')+09:00"
    echo "→ Snapshot Name: $snapshot_name"
    
    local snap_resp
    snap_resp=$(curl -ks -X POST "$DOMAIN/rbd/image/$BLOCK_IMAGE_POOL/$BLOCK_IMAGE_NAME/snapshot?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-User-Id: $USER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d '{
      "snapshotName": "'"$snapshot_name"'",
      "mirrorImageSnapshot": false
    }')
    
    local snap_return_code snap_return_message
    snap_return_code=$(echo "$snap_resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
    snap_return_message=$(echo "$snap_resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $snap_return_code"
    echo "→ Return Message: $snap_return_message"
    
    if [[ "$snap_return_code" == "200" || "$snap_return_code" == "201" || "$snap_return_message" == "COMMON_OK" || "$snap_return_message" == "COMMON_CREATED" ]]; then
      ((success++))
      echo "✅ Snapshot 생성 성공: $snapshot_name"
      BLOCK_SNAPSHOT_NAME="$snapshot_name"
    else
      ((fail++))
      failed_steps+=("Snapshot 생성")
      echo "❌ Snapshot 생성 실패"
      echo "$snap_resp" | $JQ_CMD '.' 2>/dev/null || echo "$snap_resp"
    fi
  fi
  
  # ─────────────────────────────────────────────────────────────
  # ids.env에 저장
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "💾 ids.env에 저장"
  echo "──────────────────────────────────────────────────────────"
  
  # 새로 생성된 값 임시 저장
  local new_image_name="$BLOCK_IMAGE_NAME"
  local new_image_pool="$BLOCK_IMAGE_POOL"
  local new_snapshot_name="$BLOCK_SNAPSHOT_NAME"
  local new_nvme_nqn="${BLOCK_NVME_NQN:-}"
  
  # 기존 ids.env 로드 (다른 카테고리 데이터 유지)
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
  fi
  
  # 새로 생성된 Block 값으로 덮어쓰기
  BLOCK_IMAGE_NAME="$new_image_name"
  BLOCK_IMAGE_POOL="$new_image_pool"
  BLOCK_SNAPSHOT_NAME="$new_snapshot_name"
  BLOCK_NVME_NQN="$new_nvme_nqn"
  
  # ids.env 파일 업데이트
  {
    echo "#!/bin/bash"
    echo "# Ceph SDS+ 생성된 리소스 ID 저장 파일"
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
    echo "export BLOCK_NVME_NQN=\"${BLOCK_NVME_NQN:-}\""
    echo ""
    echo "# ====== Object ======"
    echo "export OBJECT_BUCKET_NAME=\"${OBJECT_BUCKET_NAME:-}\""
    echo ""
    echo "# ====== File ======"
    echo "export FILE_FS_NAME=\"${FILE_FS_NAME:-}\""
  } > "$IDS_FILE"
  
  echo "→ BLOCK_IMAGE_NAME=$BLOCK_IMAGE_NAME"
  echo "→ BLOCK_IMAGE_POOL=$BLOCK_IMAGE_POOL"
  echo "→ BLOCK_SNAPSHOT_NAME=$BLOCK_SNAPSHOT_NAME"
  [[ -n "$BLOCK_NVME_NQN" ]] && echo "→ BLOCK_NVME_NQN=$BLOCK_NVME_NQN"
  echo "✅ ids.env 저장 완료"
  
  # 결과 출력
  exec 1>&3 3>&-
  
  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))
  
  echo ""
  echo "======================================================================"
  echo "🛠️ Block Create Summary"
  echo "======================================================================"
  echo "Total: $total | Passed: $success | Failed: $fail"
  if (( fail > 0 )); then
    echo "❌ Failed: ${failed_steps[*]}"
  fi
  echo "======================================================================"
  
  [[ $fail -eq 0 ]]
}

# =============================================================================
# Block 리소스 삭제
# =============================================================================
delete_block_resources() {
  # 함수 안에서 SCRIPT_DIR 재설정 (스코프 문제 해결)
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  
  local script_start_time=$(date +%s)
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/ceph_block_delete_${TIMESTAMP}.log"
  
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
  
  echo "🗑️ Block 리소스 삭제 시작"
  echo "======================================================================"
  
  # 토큰 발급
  echo ""
  echo "🔄 [TOKEN] 토큰 발급 중..."
  source "$SCRIPT_DIR/../common/env.sh"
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
    source "$SCRIPT_DIR/../common/env.sh"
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
  
  # JWT에서 sessionId 추출
  local session_id
  local payload=$(echo "$ACCESS_TOKEN" | cut -d'.' -f2)
  local padded_payload
  case $((${#payload} % 4)) in
      2) padded_payload="${payload}==" ;;
      3) padded_payload="${payload}=" ;;
      *) padded_payload="$payload" ;;
  esac
  session_id=$(echo "$padded_payload" | { base64 -D 2>/dev/null || base64 -d 2>/dev/null; } | $JQ_CMD -r '.sessionId // empty' 2>/dev/null)
  
  # ─────────────────────────────────────────────────────────────
  # 0. NVMe Subsystem 삭제 (3.0.5 - BLOCK_NVME_NQN 존재 시)
  # ※ API 이슈로 스크립트 삭제가 실패할 수 있음 → Ceph 콘솔에서 수동 삭제
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$BLOCK_NVME_NQN" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [0] NVMe Subsystem 삭제: $BLOCK_NVME_NQN"
    echo "   ※ 실패 시 Ceph 콘솔에서 수동 삭제가 필요합니다."
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    # nqn path 인코딩 (: → %3A)
    local nqn_encoded
    nqn_encoded=$(printf '%s' "$BLOCK_NVME_NQN" | sed 's/:/%3A/g; s/;/%3B/g')
    
    local nvme_del_resp nvme_del_code
    nvme_del_resp=$(curl -ks -w "\n%{http_code}" -X DELETE "$DOMAIN/rbd/nvme/subsystem/$nqn_encoded?gatewayGroup=default" \
      -H "Content-Type: application/json" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-User-Id: $USER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "Authorization: Bearer $ACCESS_TOKEN")
    
    nvme_del_code=$(echo "$nvme_del_resp" | tail -n1)
    nvme_del_resp=$(echo "$nvme_del_resp" | sed '$d')
    local nvme_return_code nvme_return_message
    nvme_return_code=$(echo "$nvme_del_resp" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)
    nvme_return_message=$(echo "$nvme_del_resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ HTTP Code: $nvme_del_code | Return: $nvme_return_code"
    echo "→ 응답: $nvme_del_resp"
    
    if [[ "$nvme_del_code" == "200" || "$nvme_del_code" == "204" || "$nvme_return_code" == "200" || "$nvme_return_message" == "COMMON_OK" ]]; then
      ((success++))
      echo "✅ NVMe Subsystem 삭제 성공"
      BLOCK_NVME_NQN=""
    else
      echo "⚠️ NVMe Subsystem 삭제 실패 (HTTP $nvme_del_code)"
      echo "   → Ceph 콘솔에서 수동 삭제가 필요합니다."
      echo "   → ids.env에서 BLOCK_NVME_NQN은 제거합니다."
      # 500 등 실패해도 ids.env에서는 제거 (수동 삭제 후 재실행 시 NVMe 단계 스킵)
      BLOCK_NVME_NQN=""
      # fail에는 반영하지 않음 - 나머지 RBD 삭제는 계속 진행
    fi
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 1. RBD Image 삭제
  # ─────────────────────────────────────────────────────────────
  # BLOCK_IMAGE_POOL이 없으면 기본값 "images" 사용
  if [[ -z "$BLOCK_IMAGE_POOL" ]]; then
    BLOCK_IMAGE_POOL="images"
  fi
  
  if [[ -n "$BLOCK_IMAGE_NAME" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [1] RBD Image 삭제: $BLOCK_IMAGE_NAME (Pool: $BLOCK_IMAGE_POOL)"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local resp http_code
    resp=$(curl -ks -w "\n%{http_code}" -X DELETE "$DOMAIN/rbd/image/$BLOCK_IMAGE_POOL/$BLOCK_IMAGE_NAME?provider=$PROVIDER_ID" \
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
      echo "✅ RBD Image 삭제 성공"
      BLOCK_IMAGE_NAME=""
      BLOCK_IMAGE_POOL=""
    else
      ((fail++))
      failed_steps+=("RBD Image 삭제")
      echo "❌ RBD Image 삭제 실패"
      if [[ -n "$return_message" ]]; then
        echo "→ 사유: $return_message"
      fi
    fi
  else
    echo "⚠️ 삭제할 RBD Image가 없습니다."
  fi
  
  # ids.env 업데이트 (삭제된 리소스 제거)
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
    {
      echo "#!/bin/bash"
      echo "# Ceph SDS+ 생성된 리소스 ID 저장 파일"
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
      echo "export BLOCK_NVME_NQN=\"${BLOCK_NVME_NQN:-}\""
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
  echo "🗑️ Block Delete Summary"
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
  echo "Usage: source this file and call create_block_resources or delete_block_resources"
fi
