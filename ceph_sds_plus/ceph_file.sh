#!/bin/bash
# Ceph SDS+ File Storage 관리 스크립트
# - CephFS 파일시스템 생성/삭제

# CEPH_SCRIPT_DIR이 있으면 사용, 없으면 계산
SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
IDS_FILE="$SCRIPT_DIR/ids.env"

# 공통 함수 로드
if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/ceph_common.sh"
fi

# =============================================================================
# File 리소스 생성
# =============================================================================
create_file_resources() {
  # 함수 안에서 SCRIPT_DIR 재설정 (스코프 문제 해결)
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  
  local script_start_time=$(date +%s)
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/ceph_file_create_${TIMESTAMP}.log"
  
  mkdir -p "$(dirname "$LOG_FILE")"
  
  exec 3>&1
  exec > >(tee -a "$LOG_FILE") 2>&1
  
  local total=0 success=0 fail=0
  local -a failed_steps=()
  
  # 타임스탬프 생성 (중복 방지용)
  local TS=$(date +%Y%m%d%H%M)
  
  echo "🚀 File 리소스 생성 시작"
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
  # 1. CephFS 파일시스템 생성
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "📦 [1] CephFS 파일시스템 생성"
  echo "──────────────────────────────────────────────────────────"
  ((total++))
  
  local fs_name="bqa-fs-${TS}"
  
  # 호스트 목록 동적 조회 (env.sh의 CEPH_HOSTS 대신 API로 조회)
  echo "→ 호스트 목록 조회 중..."
  local host_list_resp
  if ! host_list_resp=$(get_cluster_hosts); then
    ((fail++))
    failed_steps+=("CephFS 파일시스템 생성 (호스트 목록 조회 실패)")
    echo "❌ 호스트 목록 조회 실패"
    return 1
  fi
  
  # 호스트 이름 추출 및 JSON 배열로 변환
  local -a hostnames=()
  local host_count=$(echo "$host_list_resp" | $JQ_CMD '.data | length' 2>/dev/null || echo "0")
  
  if [[ "$host_count" -eq 0 ]]; then
    ((fail++))
    failed_steps+=("CephFS 파일시스템 생성 (호스트 없음)")
    echo "❌ 조회된 호스트가 없습니다."
    return 1
  fi
  
  # 각 호스트의 hostname 추출
  for ((i=0; i<host_count; i++)); do
    local hostname=$(echo "$host_list_resp" | $JQ_CMD -r ".data[$i].hostname // empty" 2>/dev/null)
    if [[ -n "$hostname" && "$hostname" != "null" ]]; then
      hostnames+=("$hostname")
    fi
  done
  
  # JSON 배열 형식으로 변환
  local hosts_json="["
  for ((i=0; i<${#hostnames[@]}; i++)); do
    if [[ $i -gt 0 ]]; then
      hosts_json+=", "
    fi
    hosts_json+="\"${hostnames[$i]}\""
  done
  hosts_json+="]"
  
  local hosts="$hosts_json"
  
  echo "→ FileSystem Name: $fs_name"
  echo "→ Hosts: $hosts (${#hostnames[@]}개 호스트)"
  
  local resp
  resp=$(curl -ks -X POST "$DOMAIN/file/fs?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "X-User-Id: $USER_ID" \
    -H "X-Session-Id: $session_id" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    -d '{
    "name": "'"$fs_name"'",
    "serviceSpec": {
      "placement": {
        "hosts": '"$hosts"'
      }
    },
    "unmanaged": false
  }')
  
  local return_code return_message
  return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
  return_message=$(echo "$resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
  
  echo "→ Return Code: $return_code"
  echo "→ Return Message: $return_message"
  
  if [[ "$return_code" == "200" || "$return_code" == "201" || "$return_message" == "COMMON_OK" || "$return_message" == "COMMON_CREATED" ]]; then
    ((success++))
    echo "✅ CephFS 파일시스템 생성 성공: $fs_name"
    FILE_FS_NAME="$fs_name"
  else
    ((fail++))
    failed_steps+=("CephFS 생성")
    echo "❌ CephFS 파일시스템 생성 실패"
    echo "$resp" | $JQ_CMD '.' 2>/dev/null || echo "$resp"
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 2. CephFS 스냅샷 생성
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$FILE_FS_NAME" ]]; then
    echo ""
    echo "⏳ 파일시스템 생성 완료 대기 중... (5초)"
    sleep 5
    
    # 파일시스템 ID 조회
    echo ""
    echo "🔍 파일시스템 ID 조회 중..."
    local fs_list_resp
    fs_list_resp=$(curl -ks -X GET "$DOMAIN/file/fs/list?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-User-Id: $USER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "Authorization: Bearer $ACCESS_TOKEN")
    
    echo "→ 찾는 파일시스템: $FILE_FS_NAME"
    
    local fs_id
    # fsName 필드로 검색해서 id 가져오기
    fs_id=$(echo "$fs_list_resp" | $JQ_CMD -r ".data[]? | select(.fsName == \"$FILE_FS_NAME\") | .id" 2>/dev/null)
    
    if [[ -z "$fs_id" || "$fs_id" == "null" ]]; then
      echo "⚠️ 파일시스템 ID를 찾을 수 없습니다."
    else
      echo "→ FileSystem ID: $fs_id"
      FILE_FS_ID="$fs_id"
    fi
    
    # ─────────────────────────────────────────────────────────────
    # 2. CephFS 볼륨그룹 생성 (서브볼륨 생성 전 선행)
    # ─────────────────────────────────────────────────────────────
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "📦 [2] CephFS 볼륨그룹 생성"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local volgroup_name="bqa-volgrp-${TS}"
    local pool_layout="cephfs.${FILE_FS_NAME}.data"
    
    echo "→ Volume Group Name: $volgroup_name"
    echo "→ Volume Name: $FILE_FS_NAME"
    echo "→ Pool Layout: $pool_layout"
    
    local volgrp_resp
    volgrp_resp=$(curl -ks -X POST "$DOMAIN/file/fs/subvolume/group?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-User-Id: $USER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d '{
      "volName": "'"$FILE_FS_NAME"'",
      "groupName": "'"$volgroup_name"'",
      "gid": "",
      "mode": "755",
      "poolLayout": "'"$pool_layout"'",
      "size": 0,
      "uid": ""
    }')
    
    local volgrp_return_code volgrp_return_message
    volgrp_return_code=$(echo "$volgrp_resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
    volgrp_return_message=$(echo "$volgrp_resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $volgrp_return_code"
    echo "→ Return Message: $volgrp_return_message"
    
    if [[ "$volgrp_return_code" == "200" || "$volgrp_return_code" == "201" || "$volgrp_return_message" == "COMMON_OK" || "$volgrp_return_message" == "COMMON_CREATED" ]]; then
      ((success++))
      echo "✅ CephFS 볼륨그룹 생성 성공: $volgroup_name"
      FILE_VOLGROUP_NAME="$volgroup_name"
    else
      ((fail++))
      failed_steps+=("CephFS 볼륨그룹 생성")
      echo "❌ CephFS 볼륨그룹 생성 실패"
      echo "$volgrp_resp" | $JQ_CMD '.' 2>/dev/null || echo "$volgrp_resp"
    fi
    
    echo ""
    echo "⏳ 볼륨그룹 생성 완료 대기 중... (3초)"
    sleep 3
    
    # ─────────────────────────────────────────────────────────────
    # 3. CephFS 서브볼륨 생성 (볼륨그룹 사용)
    # ─────────────────────────────────────────────────────────────
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "📦 [3] CephFS 서브볼륨 생성"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local subvol_name="bqa-vol-${TS}"
    local group_to_use="${FILE_VOLGROUP_NAME:-}"
    
    echo "→ Subvolume Name: $subvol_name"
    echo "→ Volume Name: $FILE_FS_NAME"
    echo "→ Group Name: $group_to_use"
    echo "→ Pool Layout: $pool_layout"
    
    local subvol_resp
    subvol_resp=$(curl -ks -X POST "$DOMAIN/file/fs/subvolume?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-User-Id: $USER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d '{
      "volName": "'"$FILE_FS_NAME"'",
      "groupName": "'"$group_to_use"'",
      "subvolName": "'"$subvol_name"'",
      "size": 107374182400,
      "uid": "",
      "gid": "",
      "mode": "755",
      "poolLayout": "'"$pool_layout"'",
      "namespaceIsolated": false
    }')
    
    local subvol_return_code subvol_return_message
    subvol_return_code=$(echo "$subvol_resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
    subvol_return_message=$(echo "$subvol_resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $subvol_return_code"
    echo "→ Return Message: $subvol_return_message"
    
    if [[ "$subvol_return_code" == "200" || "$subvol_return_code" == "201" || "$subvol_return_message" == "COMMON_OK" || "$subvol_return_message" == "COMMON_CREATED" ]]; then
      ((success++))
      echo "✅ CephFS 서브볼륨 생성 성공: $subvol_name"
      FILE_SUBVOL_NAME="$subvol_name"
    else
      ((fail++))
      failed_steps+=("CephFS 서브볼륨 생성")
      echo "❌ CephFS 서브볼륨 생성 실패"
      echo "$subvol_resp" | $JQ_CMD '.' 2>/dev/null || echo "$subvol_resp"
    fi
    
    echo ""
    echo "⏳ 서브볼륨 생성 완료 대기 중... (3초)"
    sleep 3
    
    # ─────────────────────────────────────────────────────────────
    # 4. CephFS 스냅샷 생성
    # ─────────────────────────────────────────────────────────────
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "📦 [4] CephFS 스냅샷 생성"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local snapshot_name="snap-${TS}"
    echo "→ Snapshot Name: $snapshot_name"
    echo "→ FileSystem: $FILE_FS_NAME (ID: $fs_id)"
    
    local snap_resp
    snap_resp=$(curl -ks -X POST "$DOMAIN/file/fs/$fs_id/snapshot?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-User-Id: $USER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d '{
      "name": "'"$snapshot_name"'",
      "path": "/"
    }')
    
    local snap_return_code snap_return_message
    snap_return_code=$(echo "$snap_resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
    snap_return_message=$(echo "$snap_resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $snap_return_code"
    echo "→ Return Message: $snap_return_message"
    
    if [[ "$snap_return_code" == "200" || "$snap_return_code" == "201" || "$snap_return_message" == "COMMON_OK" || "$snap_return_message" == "COMMON_CREATED" ]]; then
      ((success++))
      echo "✅ CephFS 스냅샷 생성 성공: $snapshot_name"
      FILE_SNAPSHOT_NAME="$snapshot_name"
    else
      ((fail++))
      failed_steps+=("CephFS 스냅샷 생성")
      echo "❌ CephFS 스냅샷 생성 실패"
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
  local new_fs_name="$FILE_FS_NAME"
  local new_fs_id="$FILE_FS_ID"
  local new_volgroup_name="$FILE_VOLGROUP_NAME"
  local new_subvol_name="$FILE_SUBVOL_NAME"
  local new_snapshot_name="$FILE_SNAPSHOT_NAME"
  
  # 기존 ids.env 로드 (다른 카테고리 데이터 유지)
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
  fi
  
  # 새로 생성된 File 값으로 덮어쓰기
  FILE_FS_NAME="$new_fs_name"
  FILE_FS_ID="$new_fs_id"
  FILE_VOLGROUP_NAME="$new_volgroup_name"
  FILE_SUBVOL_NAME="$new_subvol_name"
  FILE_SNAPSHOT_NAME="$new_snapshot_name"
  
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
    echo "export FILE_FS_ID=\"${FILE_FS_ID:-}\""
    echo "export FILE_VOLGROUP_NAME=\"${FILE_VOLGROUP_NAME:-}\""
    echo "export FILE_SUBVOL_NAME=\"${FILE_SUBVOL_NAME:-}\""
    echo "export FILE_SNAPSHOT_NAME=\"${FILE_SNAPSHOT_NAME:-}\""
  } > "$IDS_FILE"
  
  echo "→ FILE_FS_NAME=$FILE_FS_NAME"
  echo "→ FILE_FS_ID=$FILE_FS_ID"
  echo "→ FILE_VOLGROUP_NAME=$FILE_VOLGROUP_NAME"
  echo "→ FILE_SUBVOL_NAME=$FILE_SUBVOL_NAME"
  echo "→ FILE_SNAPSHOT_NAME=$FILE_SNAPSHOT_NAME"
  echo "✅ ids.env 저장 완료"
  
  # 결과 출력
  exec 1>&3 3>&-
  
  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))
  
  echo ""
  echo "======================================================================"
  echo "🛠️ File Create Summary"
  echo "======================================================================"
  echo "Total: $total | Passed: $success | Failed: $fail"
  if (( fail > 0 )); then
    echo "❌ Failed: ${failed_steps[*]}"
  fi
  echo "======================================================================"
  
  [[ $fail -eq 0 ]]
}

# =============================================================================
# File 리소스 삭제
# =============================================================================
delete_file_resources() {
  # 함수 안에서 SCRIPT_DIR 재설정 (스코프 문제 해결)
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  
  local script_start_time=$(date +%s)
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="$SCRIPT_DIR/../logs/ceph_file_delete_${TIMESTAMP}.log"
  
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
  
  echo "🗑️ File 리소스 삭제 시작"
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
  # 1. CephFS 파일시스템 삭제 (하위 스냅샷, 서브볼륨 자동 삭제됨)
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$FILE_FS_NAME" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [1] CephFS 파일시스템 삭제: $FILE_FS_NAME"
    echo "    (하위 스냅샷, 서브볼륨도 함께 삭제됨)"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local resp http_code
    resp=$(curl -ks -w "\n%{http_code}" -X DELETE "$DOMAIN/file/fs/$FILE_FS_NAME?provider=$PROVIDER_ID" \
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
      echo "✅ CephFS 파일시스템 삭제 성공 (볼륨그룹, 서브볼륨, 스냅샷 포함)"
      FILE_FS_NAME=""
      FILE_FS_ID=""
      FILE_VOLGROUP_NAME=""
      FILE_SUBVOL_NAME=""
      FILE_SNAPSHOT_NAME=""
    else
      ((fail++))
      failed_steps+=("CephFS 삭제")
      echo "❌ CephFS 파일시스템 삭제 실패"
      if [[ -n "$return_message" ]]; then
        echo "→ 사유: $return_message"
      fi
    fi
  else
    echo "⚠️ 삭제할 CephFS 파일시스템이 없습니다."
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
      echo "export FILE_FS_ID=\"${FILE_FS_ID:-}\""
      echo "export FILE_VOLGROUP_NAME=\"${FILE_VOLGROUP_NAME:-}\""
      echo "export FILE_SUBVOL_NAME=\"${FILE_SUBVOL_NAME:-}\""
      echo "export FILE_SNAPSHOT_NAME=\"${FILE_SNAPSHOT_NAME:-}\""
    } > "$IDS_FILE"
  fi
  
  # 결과 출력
  exec 1>&3 3>&-
  
  echo ""
  echo "======================================================================"
  echo "🗑️ File Delete Summary"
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
  echo "Usage: source this file and call create_file_resources or delete_file_resources"
fi
