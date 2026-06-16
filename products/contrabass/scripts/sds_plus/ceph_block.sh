#!/bin/bash
# CEPH (SDS+) Block Storage 관리 스크립트
# - RBD Image 생성/삭제

# CEPH_SCRIPT_DIR이 있으면 사용, 없으면 계산
SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
IDS_FILE="${CEPH_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.ceph.env"

# 공통 함수 로드
if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/ceph_common.sh"
fi

# =============================================================================
# Block 리소스 생성
# =============================================================================
create_block_resources() {
  # 함수 안에서 SCRIPT_DIR 재설정 (스코프 문제 해결)
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  
  local script_start_time=$(date +%s)
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/ceph/create/ceph_block_create_${TIMESTAMP}.log"
  
  ceph_step_log_begin "$LOG_FILE"
  
  local total=0 success=0 fail=0
  local -a failed_steps=()
  
  # 타임스탬프 생성 (중복 방지용)
  local TS=$(date +%Y%m%d%H%M)
  
  echo "🚀 Block 리소스 생성 시작"
  echo "======================================================================"
  
  if ! ceph_prepare_api_env; then
    ceph_step_log_end
    return 1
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

  # ids.ceph.env merge load — Cluster 섹션의 CLUSTER_POOL_NAME 등
  ceph_reload_ids_merged
  local pool_name="${CLUSTER_POOL_NAME:-images}"
  echo "→ Image Name: $image_name"
  echo "→ Pool Name: $pool_name"
  
  local session_id
  session_id=$(get_jwt_claim "$ACCESS_TOKEN" sessionId)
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
  # ids.ceph.env에 저장 (섹션 append)
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "💾 ids.ceph.env에 저장"
  echo "──────────────────────────────────────────────────────────"

  ceph_append_ids_section "$CEPH_IDS_SECTION_MARKER_BLOCK" \
    BLOCK_IMAGE_NAME BLOCK_IMAGE_POOL BLOCK_SNAPSHOT_NAME

  echo "→ BLOCK_IMAGE_NAME=${BLOCK_IMAGE_NAME:-}"
  echo "→ BLOCK_IMAGE_POOL=${BLOCK_IMAGE_POOL:-}"
  echo "→ BLOCK_SNAPSHOT_NAME=${BLOCK_SNAPSHOT_NAME:-}"
  echo "✅ ids.ceph.env 저장 완료"
  
  # 결과 출력
  ceph_step_log_end
  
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
  local LOG_FILE="${LOG_ROOT}/ceph/delete/ceph_block_delete_${TIMESTAMP}.log"
  
  ceph_step_log_begin "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  if ! ceph_delete_guard_ids_section "Block 리소스 삭제" \
      "$CEPH_IDS_SECTION_MARKER_BLOCK" "Block 생성을 먼저 실행하세요."; then
    ceph_step_log_end
    return 0
  fi

  local -a failed_steps=()
  local -a _block_ids_removed=()
  
  echo "🗑️ Block 리소스 삭제 시작"
  echo "======================================================================"
  
  if ! ceph_prepare_api_env; then
    ceph_step_log_end
    return 1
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
    
    # JWT에서 sessionId 추출
    local session_id
    session_id=$(get_jwt_claim "$ACCESS_TOKEN" sessionId)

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
      BLOCK_SNAPSHOT_NAME=""
      _block_ids_removed+=(BLOCK_IMAGE_NAME BLOCK_IMAGE_POOL BLOCK_SNAPSHOT_NAME)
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
  
  # ids.ceph.env 업데이트 (삭제 성공 export만 제거; re-source 금지)
  if [[ ${#_block_ids_removed[@]} -gt 0 ]]; then
    ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" "${_block_ids_removed[@]}"
    echo "✅ ids.ceph.env 업데이트 완료 (삭제된 Block 리소스 제거됨)"
  fi
  
  # 결과 출력
  ceph_step_log_end
  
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
