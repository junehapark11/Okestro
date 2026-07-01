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

  if ! ceph_require_ids_env_for_create "$IDS_FILE"; then
    return 1
  fi

  ceph_begin_tee_log "ceph_file_create"

  local total=0 success=0 fail=0
  local -a failed_steps=()

  # 타임스탬프 생성 (중복 방지용)
  local TS=$(date +%Y%m%d%H%M)

  echo "🚀 File 리소스 생성 시작"
  echo "======================================================================"

  ceph_issue_token_and_reload_env || { ceph_end_tee_log; return 1; }

  local session_id
  session_id=$(ceph_service_session_id)

  # ─────────────────────────────────────────────────────────────
  # 1. CephFS 파일시스템 생성
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "📦 [1] CephFS 파일시스템 생성"
  echo "──────────────────────────────────────────────────────────"
  ((total++))

  local fs_name="bqa-fs-${TS}"
  local placement_json
  placement_json=$(ceph_default_placement_json)

  echo "→ FileSystem Name: $fs_name"
  echo "→ placement: $placement_json (count 자동 배치)"

  local resp
  resp=$(curl -ks -X POST "$DOMAIN/file/fs?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "X-User-Id: $USER_ID" \
    -H "X-Session-Id: $session_id" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    -d "$( $JQ_CMD -n \
      --arg name "$fs_name" \
      --argjson placement "$placement_json" \
      '{
        name: $name,
        serviceSpec: {
          placement: $placement,
          unmanaged: false
        },
        unmanaged: false
      }' )")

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
      "size": 1073741824,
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

  ceph_save_ids_env_or_fail "$IDS_FILE"

  echo "→ FILE_FS_NAME=$FILE_FS_NAME"
  echo "→ FILE_FS_ID=$FILE_FS_ID"
  echo "→ FILE_VOLGROUP_NAME=$FILE_VOLGROUP_NAME"
  echo "→ FILE_SUBVOL_NAME=$FILE_SUBVOL_NAME"
  echo "→ FILE_SNAPSHOT_NAME=$FILE_SNAPSHOT_NAME"

  ceph_end_tee_log
  ceph_print_run_summary "🛠️ File Create Summary" "$total" "$success" "$fail" "${failed_steps[@]}"
}

# =============================================================================
# File 리소스 삭제
# =============================================================================
delete_file_resources() {
  # 함수 안에서 SCRIPT_DIR 재설정 (스코프 문제 해결)
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"

  ceph_begin_tee_log "ceph_file_delete"

  if [[ ! -f "$IDS_FILE" ]]; then
    echo "❌ ids.env 파일이 없습니다."
    ceph_end_tee_log
    return 1
  fi

  source "$IDS_FILE"

  local total=0 success=0 fail=0
  local -a failed_steps=()

  echo "🗑️ File 리소스 삭제 시작"
  echo "======================================================================"

  ceph_issue_token_and_reload_env || { ceph_end_tee_log; return 1; }

  local session_id
  session_id=$(ceph_service_session_id)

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

    local resp
    resp=$(curl -ks -w "\n%{http_code}" -X DELETE "$DOMAIN/file/fs/$FILE_FS_NAME?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "Content-Length: 0" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-User-Id: $USER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "Authorization: Bearer $ACCESS_TOKEN")

    ceph_split_http_response "$resp"
    ceph_print_delete_api_result 0 || true

    local _del_fs="$FILE_FS_NAME"
    if wait_ceph_resource_deleted "CephFS" 72 ceph_file_fs_exists "$_del_fs"; then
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
      echo "❌ CephFS 파일시스템 삭제 실패 (아직 존재)"
    fi
  else
    echo "⚠️ 삭제할 CephFS 파일시스템이 없습니다."
  fi

  # ids.env 업데이트 (삭제된 리소스 제거)
  if [[ -f "$IDS_FILE" ]]; then
    ceph_write_ids_env "$IDS_FILE"
    echo "✅ ids.env 업데이트 완료 (삭제된 File 리소스 제거됨)"
  fi

  ceph_end_tee_log
  ceph_print_run_summary "🗑️ File Delete Summary" "$total" "$success" "$fail" "${failed_steps[@]}"
}

# 스크립트가 직접 실행된 경우
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_file_resources or delete_file_resources"
fi
