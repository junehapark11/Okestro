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
  
  ceph_step_log_begin "$LOG_FILE"
  
  local total=0 success=0 fail=0
  local -a failed_steps=()
  
  # 타임스탬프 생성 (중복 방지용)
  local TS=$(date +%Y%m%d%H%M)
  
  echo "🚀 Cluster 리소스 생성 시작"
  echo "======================================================================"
  
  if ! ceph_prepare_api_env; then
    ceph_step_log_end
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
  # ids.ceph.env에 저장 (섹션 append)
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "💾 ids.ceph.env에 저장"
  echo "──────────────────────────────────────────────────────────"

  ceph_append_ids_section "$CEPH_IDS_SECTION_MARKER_CLUSTER" \
    CLUSTER_POOL_NAME CLUSTER_EC_PROFILE_NAME CLUSTER_ERASURE_POOL_NAME

  echo "→ CLUSTER_POOL_NAME=${CLUSTER_POOL_NAME:-}"
  echo "→ CLUSTER_EC_PROFILE_NAME=${CLUSTER_EC_PROFILE_NAME:-}"
  echo "→ CLUSTER_ERASURE_POOL_NAME=${CLUSTER_ERASURE_POOL_NAME:-}"
  echo "✅ ids.ceph.env 저장 완료"
  
  # 결과 출력
  ceph_step_log_end
  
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
  
  ceph_step_log_begin "$LOG_FILE"

  local total=0 success=0 fail=0 skip=0
  if ! ceph_delete_guard_ids_section "Cluster 리소스 삭제" \
      "$CEPH_IDS_SECTION_MARKER_CLUSTER" "Cluster 생성을 먼저 실행하세요."; then
    ceph_step_log_end
    return 0
  fi

  local -a failed_steps=()
  local -a _cluster_ids_removed=()
  
  echo "🗑️ Cluster 리소스 삭제 시작"
  echo "======================================================================"
  
  if ! ceph_prepare_api_env; then
    ceph_step_log_end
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
      _cluster_ids_removed+=(CLUSTER_ERASURE_POOL_NAME)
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
      _cluster_ids_removed+=(CLUSTER_EC_PROFILE_NAME)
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
      _cluster_ids_removed+=(CLUSTER_POOL_NAME)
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
  
  # ids.ceph.env 업데이트 (삭제 성공 export만 제거; re-source 금지)
  if [[ ${#_cluster_ids_removed[@]} -gt 0 ]]; then
    ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_CLUSTER" "${_cluster_ids_removed[@]}"
    echo "✅ ids.ceph.env 업데이트 완료 (삭제된 Cluster 리소스 제거됨)"
  fi
  
  # 결과 출력
  ceph_step_log_end
  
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
