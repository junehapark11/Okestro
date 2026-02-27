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
# RGW 데몬 선택 함수 (버킷 리스트에서 데몬 목록 조회)
# =============================================================================
select_rgw_daemon() {
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
  
  # 반환값을 저장할 전역 변수 (또는 함수 내부 변수로 처리)
  local selected_daemon=""
  
  echo ""
  echo "[INFO] RGW 데몬 목록 조회 중..."
  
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
  
  # RGW Gateway(데몬) 목록 API 호출
  echo "   API: GET $DOMAIN/rgw/gateway/list?provider=$PROVIDER_ID"
  local gateway_list_resp
  gateway_list_resp=$(curl -ks -X GET "$DOMAIN/rgw/gateway/list?provider=$PROVIDER_ID" \
    -H "Content-Type: application/json" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -H "X-User-Id: $USER_ID" \
    -H "X-Session-Id: $session_id" \
    -H "Authorization: Bearer $ACCESS_TOKEN" 2>&1)
  
  # HTTP 에러 체크
  if echo "$gateway_list_resp" | grep -q "curl:"; then
    echo "❌ API 호출 실패"
    echo "   에러: $gateway_list_resp"
    return 1
  fi
  
  # 응답에서 daemonName과 zonegroupName 추출 (id 필드에 데몬 이름이 있음)
  local -a daemon_names=()
  local -a daemon_zonegroups=()  # zonegroupName 저장용 배열
  local daemon_count
  
  # .data 배열이 있는지 확인
  if echo "$gateway_list_resp" | $JQ_CMD -e '.data' >/dev/null 2>&1; then
    # .data 배열의 각 요소에서 id와 zonegroupName 추출
    local data_count=$(echo "$gateway_list_resp" | $JQ_CMD '.data | length' 2>/dev/null)
    echo "   응답에 $data_count개의 Gateway 항목이 있습니다."
    
    # 각 항목에서 id와 zonegroupName 추출
    for ((i=0; i<data_count; i++)); do
      local daemon_id=$(echo "$gateway_list_resp" | $JQ_CMD -r ".data[$i].id // empty" 2>/dev/null)
      local zonegroup_name=$(echo "$gateway_list_resp" | $JQ_CMD -r ".data[$i].zonegroupName // empty" 2>/dev/null)
      
      if [[ -n "$daemon_id" && "$daemon_id" != "null" && "$daemon_id" != "" ]]; then
        daemon_names+=("$daemon_id")
        # zonegroupName이 없으면 빈 문자열로 저장
        if [[ -z "$zonegroup_name" || "$zonegroup_name" == "null" ]]; then
          zonegroup_name=""
        fi
        daemon_zonegroups+=("$zonegroup_name")
      fi
    done
  fi
  
  # 중복 제거 및 정렬 (id와 zonegroupName을 함께 관리)
  if [[ ${#daemon_names[@]} -gt 0 ]]; then
    # 배열을 정렬하고 중복 제거 (id 기준)
    local -a unique_daemons=()
    local -a unique_zonegroups=()
    local -a seen_ids=()
    
    for ((i=0; i<${#daemon_names[@]}; i++)); do
      local daemon="${daemon_names[$i]}"
      local zonegroup="${daemon_zonegroups[$i]}"
      local is_duplicate=false
      
      # 중복 체크
      for seen_id in "${seen_ids[@]}"; do
        if [[ "$seen_id" == "$daemon" ]]; then
          is_duplicate=true
          break
        fi
      done
      
      if [[ "$is_duplicate" == false ]]; then
        unique_daemons+=("$daemon")
        unique_zonegroups+=("$zonegroup")
        seen_ids+=("$daemon")
      fi
    done
    
    daemon_names=("${unique_daemons[@]}")
    daemon_zonegroups=("${unique_zonegroups[@]}")
  fi
  
  daemon_count=${#daemon_names[@]}
  
  # 디버깅: 추출된 데몬 목록 확인
  if [[ $daemon_count -gt 0 ]]; then
    echo "   [OK] $daemon_count개의 데몬을 찾았습니다:"
    for ((i=0; i<daemon_count; i++)); do
      local display_name="${daemon_names[$i]}"
      if [[ -n "${daemon_zonegroups[$i]}" ]]; then
        display_name="${daemon_names[$i]} (${daemon_zonegroups[$i]})"
      fi
      echo "      - $display_name"
    done
  else
    echo "   [WARN] 데몬 추출 실패"
  fi
  
  if [[ $daemon_count -eq 0 ]]; then
    echo "[WARN] 조회된 RGW 데몬이 없습니다."
    echo ""
    echo "   전체 응답 내용:"
    echo "$gateway_list_resp" | $JQ_CMD '.' 2>/dev/null || echo "$gateway_list_resp"
    echo ""
    echo "   가능한 원인:"
    echo "   1. RGW Gateway가 존재하지 않음"
    echo "   2. API 응답 구조가 예상과 다름"
    echo ""
    return 1
  fi
  
  # 사용자에게 데몬 선택 메뉴 표시 (zonegroupName 포함)
  echo ""
  echo "┌────────────────────────────────────────────────────────────┐"
  echo "│ 사용 가능한 RGW 데몬 목록                                  │"
  echo "└────────────────────────────────────────────────────────────┘"
  echo ""
  
  local i=1
  for ((i=0; i<daemon_count; i++)); do
    local display_name="${daemon_names[$i]}"
    if [[ -n "${daemon_zonegroups[$i]}" ]]; then
      display_name="${daemon_names[$i]} (${daemon_zonegroups[$i]})"
    fi
    printf " %2d) %s\n" "$((i+1))" "$display_name"
  done
  echo ""
  printf "  0) 수동 입력\n"
  echo ""
  
  while true; do
    read -rp "RGW 데몬 선택 (1-$daemon_count 또는 0): " daemon_choice
    
    if [[ "$daemon_choice" == "0" ]]; then
      read -rp "RGW 데몬 이름을 직접 입력하세요: " manual_daemon
      if [[ -n "$manual_daemon" ]]; then
        selected_daemon="$manual_daemon"
        # 수동 입력 시 zonegroupName은 빈 값
        export SELECTED_ZONEGROUP_NAME=""
        break
      else
        echo "❌ 입력이 비어있습니다."
        continue
      fi
    elif [[ "$daemon_choice" =~ ^[0-9]+$ ]] && [[ "$daemon_choice" -ge 1 && "$daemon_choice" -le $daemon_count ]]; then
      local selected_index=$((daemon_choice-1))
      selected_daemon="${daemon_names[$selected_index]}"
      # 선택한 데몬의 zonegroupName 저장
      export SELECTED_ZONEGROUP_NAME="${daemon_zonegroups[$selected_index]}"
      break
    else
      echo "❌ 잘못된 선택입니다. 1-$daemon_count 또는 0을 입력하세요."
    fi
  done
  
  if [[ -n "$selected_daemon" ]]; then
    local display_selected="$selected_daemon"
    if [[ -n "$SELECTED_ZONEGROUP_NAME" ]]; then
      display_selected="$selected_daemon ($SELECTED_ZONEGROUP_NAME)"
    fi
    echo "[OK] 선택된 데몬: $display_selected"
    # 전역 변수에 저장 (호출자가 사용할 수 있도록)
    export SELECTED_RGW_DAEMON="$selected_daemon"
    echo "$selected_daemon"
    return 0
  else
    return 1
  fi
}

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
  echo "[TOKEN] 토큰 발급 중..."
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
    echo "[OK] 토큰 발급 성공"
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
  
  # 항상 버킷 리스트에서 데몬 선택 (env.sh의 RGW_DAEMON_NAME 무시)
  # 표준 출력을 원래대로 복원 (메뉴 표시용)
  exec 1>&3 3>&-
  
  # 표준 입력도 터미널로 보장 (사용자 입력을 받기 위해)
  if [[ -t 1 ]] && [[ ! -t 0 ]]; then
    exec < /dev/tty
  fi
  
  # 데몬 선택 함수 직접 호출 (서브셸 사용 안 함 - 메뉴가 먼저 표시됨)
  if ! select_rgw_daemon; then
    echo "❌ RGW 데몬 선택이 취소되었습니다."
    return 1
  fi
  
  # 선택한 데몬을 RGW_DAEMON_NAME으로 설정
  local selected_daemon="${SELECTED_RGW_DAEMON:-}"
  if [[ -z "$selected_daemon" ]]; then
    echo "❌ 선택된 데몬을 가져올 수 없습니다."
    return 1
  fi
  
  export RGW_DAEMON_NAME="$selected_daemon"
  # 선택한 데몬의 zonegroupName도 저장
  local selected_zonegroup="${SELECTED_ZONEGROUP_NAME:-}"
  export SELECTED_ZONEGROUP_NAME="$selected_zonegroup"
  
  echo ""
  echo "[OK] 선택된 RGW 데몬: $RGW_DAEMON_NAME"
  if [[ -n "$selected_zonegroup" ]]; then
    echo "[OK] 선택된 Zonegroup: $selected_zonegroup"
  fi
  echo ""
  
  # 로그 파일로 다시 리다이렉트
  exec 3>&1
  exec > >(tee -a "$LOG_FILE") 2>&1
  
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
  local daemon_name="$RGW_DAEMON_NAME"
  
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
    echo "[OK] RGW User 생성 성공: $user_uid"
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
    echo "[OK] RGW User Role 생성 성공: $role_name"
    OBJECT_ROLE_NAME="$role_name"
  else
    ((fail++))
    failed_steps+=("RGW User Role 생성")
    echo "❌ RGW User Role 생성 실패"
    echo "$role_resp" | $JQ_CMD '.' 2>/dev/null || echo "$role_resp"
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 3. RGW Bucket 생성
  # ─────────────────────────────────────────────────────────────
  echo ""
  echo "⏳ Role 생성 완료 대기 중... (3초)"
  sleep 3
  
  echo ""
  echo "──────────────────────────────────────────────────────────"
  echo "📦 [3] RGW Bucket 생성"
  echo "──────────────────────────────────────────────────────────"
  ((total++))
  
  if [[ -z "$OBJECT_USER_UID" ]]; then
    ((fail++))
    failed_steps+=("RGW Bucket 생성 (User UID 없음)")
    echo "❌ RGW Bucket 생성 실패: OBJECT_USER_UID가 없습니다."
  else
    local bucket_name="bqa-bucket-${TS}"
    local daemon_name="${OBJECT_DAEMON_NAME:-$RGW_DAEMON_NAME}"
    # zonegroupName이 있으면 사용, 없으면 기본값 "default"
    local zonegroup_name="${SELECTED_ZONEGROUP_NAME:-default}"
    
    echo ""
    echo "📋 버킷 생성 정보:"
    echo "   → Bucket Name: $bucket_name"
    echo "   → User UID: $OBJECT_USER_UID"
    echo "   → Daemon Name: $daemon_name"
    echo "   → Zonegroup: $zonegroup_name"
    echo ""
    
    local bucket_resp
    bucket_resp=$(curl -ks -X POST "$DOMAIN/rgw/bucket?provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-User-Id: $USER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -d '{
      "daemonName": "'"$daemon_name"'",
      "zonegroup": "'"$zonegroup_name"'",
      "bucket": "'"$bucket_name"'",
      "uid": "'"$OBJECT_USER_UID"'",
      "lockEnabled": false,
      "lockMode": "COMPLIANCE",
      "lockRetentionPeriodDays": 10,
      "encryptionState": false,
      "tags": {
        "tagging": {
          "tagSet": []
        }
      },
      "bucketPolicy": null,
      "cannedAcl": "private",
      "replication": false,
      "placementTarget": "default-placement",
      "lifecycle": null
    }')
    
    local bucket_return_code bucket_return_message
    bucket_return_code=$(echo "$bucket_resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
    bucket_return_message=$(echo "$bucket_resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $bucket_return_code"
    echo "→ Return Message: $bucket_return_message"
    
    if [[ "$bucket_return_code" == "200" || "$bucket_return_code" == "201" || "$bucket_return_message" == "COMMON_OK" || "$bucket_return_message" == "COMMON_CREATED" ]]; then
      ((success++))
      echo "[OK] RGW Bucket 생성 성공: $bucket_name"
      OBJECT_BUCKET_NAME="$bucket_name"
      
      # bucketId 추출 (lifecycle 설정에 필요)
      # 응답 구조: data.id (예: "9a387580-3d82-4f1a-af4c-d4f1d5903382.175523681.3")
      local bucket_id
      bucket_id=$(echo "$bucket_resp" | $JQ_CMD -r '.data.id // .data.bucketId // .id // .bucketId // empty' 2>/dev/null)
      
      if [[ -n "$bucket_id" && "$bucket_id" != "null" ]]; then
        OBJECT_BUCKET_ID="$bucket_id"
        echo "→ Bucket ID: $bucket_id"
      else
        # 버킷 생성 응답에 bucketId가 없으면 조회로 가져오기 (owner 필수)
        echo "→ Bucket ID를 응답에서 찾을 수 없어 조회 중... (owner=$OBJECT_USER_UID)"
        sleep 3
        local zonegroup_for_get="${SELECTED_ZONEGROUP_NAME:-default}"
        local bucket_info_resp
        bucket_info_resp=$(curl -ks -G -X GET "$DOMAIN/rgw/bucket/$bucket_name" \
          --data-urlencode "daemonName=$daemon_name" \
          --data-urlencode "provider=$PROVIDER_ID" \
          --data-urlencode "owner=$OBJECT_USER_UID" \
          --data-urlencode "zonegroup=$zonegroup_for_get" \
          -H "Content-Type: application/json" \
          -H "X-Provider-Id: $PROVIDER_ID" \
          -H "X-User-Id: $USER_ID" \
          -H "X-Session-Id: $session_id" \
          -H "Authorization: Bearer $ACCESS_TOKEN")
        
        # 조회 응답: data.id (실제 조회 응답 구조)
        bucket_id=$(echo "$bucket_info_resp" | $JQ_CMD -r '.data.id // .data.bucketId // .id // .bucketId // empty' 2>/dev/null)
        if [[ -n "$bucket_id" && "$bucket_id" != "null" ]]; then
          OBJECT_BUCKET_ID="$bucket_id"
          echo "→ Bucket ID (조회): $bucket_id"
        else
          echo "[WARN] Bucket ID를 가져올 수 없습니다."
          echo "→ 디버깅: 조회 응답 returnCode=$(echo "$bucket_info_resp" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)"
          echo "→ 응답 구조 (data.id 등 확인):"
          echo "$bucket_info_resp" | $JQ_CMD '.' 2>/dev/null | head -25
        fi
      fi
    else
      ((fail++))
      failed_steps+=("RGW Bucket 생성")
      echo "❌ RGW Bucket 생성 실패"
      echo "$bucket_resp" | $JQ_CMD '.' 2>/dev/null || echo "$bucket_resp"
    fi
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 4. RGW Bucket Lifecycle 설정
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$OBJECT_BUCKET_NAME" ]]; then
    echo ""
    echo "⏳ Bucket 생성 완료 대기 중... (3초)"
    sleep 3
    
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "📦 [4] RGW Bucket Lifecycle 설정"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local daemon_name="${OBJECT_DAEMON_NAME:-$RGW_DAEMON_NAME}"
    
    echo "→ Bucket Name: $OBJECT_BUCKET_NAME"
    echo "→ Daemon Name: $daemon_name"
    
    # bucketId가 없으면 조회로 가져오기 (owner 필수 - API: CPH-500-1)
    if [[ -z "$OBJECT_BUCKET_ID" || "$OBJECT_BUCKET_ID" == "null" ]]; then
      echo "→ Bucket ID 조회 중... (owner=$OBJECT_USER_UID)"
      if [[ -z "$OBJECT_USER_UID" ]]; then
        echo "[WARN] OBJECT_USER_UID가 비어있습니다. Bucket 소유자 UID가 필요합니다."
      fi
      local zonegroup_for_get="${SELECTED_ZONEGROUP_NAME:-default}"
      # -G: URL에 --data 파라미터 추가, --data-urlencode: 파라미터 인코딩 (owner 필수)
      local bucket_info_resp
      bucket_info_resp=$(curl -ks -G -X GET "$DOMAIN/rgw/bucket/$OBJECT_BUCKET_NAME" \
        --data-urlencode "daemonName=$daemon_name" \
        --data-urlencode "provider=$PROVIDER_ID" \
        --data-urlencode "owner=$OBJECT_USER_UID" \
        --data-urlencode "zonegroup=$zonegroup_for_get" \
        -H "Content-Type: application/json" \
        -H "X-Provider-Id: $PROVIDER_ID" \
        -H "X-User-Id: $USER_ID" \
        -H "X-Session-Id: $session_id" \
        -H "Authorization: Bearer $ACCESS_TOKEN")
      
      # 조회 응답: data.id
      OBJECT_BUCKET_ID=$(echo "$bucket_info_resp" | $JQ_CMD -r '.data.id // .data.bucketId // .id // .bucketId // empty' 2>/dev/null)
      
      if [[ -n "$OBJECT_BUCKET_ID" && "$OBJECT_BUCKET_ID" != "null" ]]; then
        echo "→ Bucket ID (조회): $OBJECT_BUCKET_ID"
      else
        echo "[WARN] Bucket ID 조회 실패"
        echo "→ 디버깅: 조회 응답 returnCode=$(echo "$bucket_info_resp" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)"
        echo "→ 응답 구조 (data.id 등 확인):"
        echo "$bucket_info_resp" | $JQ_CMD '.' 2>/dev/null | head -30
      fi
    fi
    
    if [[ -z "$OBJECT_BUCKET_ID" || "$OBJECT_BUCKET_ID" == "null" ]]; then
      ((fail++))
      failed_steps+=("RGW Bucket Lifecycle 설정 (Bucket ID 없음)")
      echo "❌ RGW Bucket Lifecycle 설정 실패: Bucket ID를 가져올 수 없습니다."
    else
      echo "→ Bucket ID: $OBJECT_BUCKET_ID"
      
      # zonegroupName이 있으면 사용, 없으면 기본값 "default"
      local zonegroup_name="${SELECTED_ZONEGROUP_NAME:-default}"
      
      local lifecycle_resp lifecycle_http_code
      lifecycle_resp=$(curl -ks -w "\nHTTP_CODE:%{http_code}" -X PUT "$DOMAIN/rgw/bucket/$OBJECT_BUCKET_NAME?daemonName=$daemon_name&provider=$PROVIDER_ID" \
        -H "Content-Type: application/json" \
        -H "X-Provider-Id: $PROVIDER_ID" \
        -H "X-User-Id: $USER_ID" \
        -H "X-Session-Id: $session_id" \
        -H "Authorization: Bearer $ACCESS_TOKEN" \
        -d '{
        "daemonName": "'"$daemon_name"'",
        "zonegroup": "'"$zonegroup_name"'",
        "bucketId": "'"$OBJECT_BUCKET_ID"'",
        "uid": "'"$OBJECT_USER_UID"'",
        "versioningState": "Suspended",
        "lockMode": "compliance",
        "lockRetentionPeriodDays": 0,
        "encryptionState": false,
        "keyId": null,
        "tags": {
          "tagging": {
            "tagSet": []
          }
        },
        "bucketPolicy": {
          "Version": "2012-10-17",
          "Statement": [
            {
              "Effect": "Allow",
              "Principal": {
                "AWS": "dashboard"
              },
              "Action": [
                "s3:*"
              ],
              "Resource": [
                "arn:aws:s3:::'"$OBJECT_BUCKET_NAME"'",
                "arn:aws:s3:::'"$OBJECT_BUCKET_NAME"'/*"
              ]
            }
          ]
        },
        "cannedAcl": "private",
        "replication": false,
        "lifecycle": {
          "LifecycleConfiguration": {
            "Rules": [
              {
                "ID": "Move to Glacier after sixty days (objects in logs/2015/)",
                "Prefix": "logs/2015/",
                "Status": "Enabled",
                "Transition": {
                  "Days": "60",
                  "StorageClass": "GLACIER"
                }
              }
            ]
          }
        },
        "mfaDelete": "Disabled"
      }')
    
      # HTTP 상태 코드 추출
      lifecycle_http_code=$(echo "$lifecycle_resp" | grep "HTTP_CODE:" | cut -d: -f2)
      lifecycle_resp=$(echo "$lifecycle_resp" | grep -v "HTTP_CODE:")
      
      local lifecycle_return_code lifecycle_return_message
      lifecycle_return_code=$(echo "$lifecycle_resp" | $JQ_CMD -r '.returnCode // .status // empty' 2>/dev/null)
      lifecycle_return_message=$(echo "$lifecycle_resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
      
      echo "→ HTTP Code: $lifecycle_http_code"
      echo "→ Return Code: $lifecycle_return_code"
      echo "→ Return Message: $lifecycle_return_message"
      
      # 응답이 비어있거나 JSON이 아닌 경우도 확인
      if [[ -z "$lifecycle_resp" || "$lifecycle_resp" == "" ]]; then
        echo "→ 응답 본문이 비어있습니다."
      else
        echo "→ 응답 본문 (일부):"
        echo "$lifecycle_resp" | $JQ_CMD '.' 2>/dev/null | head -10 || echo "$lifecycle_resp" | head -10
      fi
      
      # 200, 204, COMMON_OK 모두 성공으로 처리
      if [[ "$lifecycle_http_code" == "200" || "$lifecycle_http_code" == "204" || "$lifecycle_return_code" == "200" || "$lifecycle_return_code" == "204" || "$lifecycle_return_code" == "COMMON_OK" || "$lifecycle_return_message" == "COMMON_OK" ]]; then
        ((success++))
        echo "[OK] RGW Bucket Lifecycle 설정 성공"
      else
        ((fail++))
        failed_steps+=("RGW Bucket Lifecycle 설정")
        echo "❌ RGW Bucket Lifecycle 설정 실패"
        echo "→ 전체 응답:"
        echo "$lifecycle_resp" | $JQ_CMD '.' 2>/dev/null || echo "$lifecycle_resp"
      fi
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
  local new_user_uid="$OBJECT_USER_UID"
  local new_daemon_name="$OBJECT_DAEMON_NAME"
  local new_role_name="$OBJECT_ROLE_NAME"
  local new_bucket_name="$OBJECT_BUCKET_NAME"
  local new_bucket_id="$OBJECT_BUCKET_ID"
  
  # 기존 ids.env 로드 (다른 카테고리 데이터 유지)
  if [[ -f "$IDS_FILE" ]]; then
    source "$IDS_FILE"
  fi
  
  # 새로 생성된 Object 값으로 덮어쓰기
  OBJECT_USER_UID="$new_user_uid"
  OBJECT_DAEMON_NAME="$new_daemon_name"
  OBJECT_ROLE_NAME="$new_role_name"
  OBJECT_BUCKET_NAME="$new_bucket_name"
  OBJECT_BUCKET_ID="$new_bucket_id"
  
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
  } > "$IDS_FILE"
  
  echo "→ OBJECT_USER_UID=$OBJECT_USER_UID"
  echo "→ OBJECT_DAEMON_NAME=$OBJECT_DAEMON_NAME"
  echo "→ OBJECT_ROLE_NAME=$OBJECT_ROLE_NAME"
  echo "→ OBJECT_BUCKET_NAME=$OBJECT_BUCKET_NAME"
  echo "→ OBJECT_BUCKET_ID=$OBJECT_BUCKET_ID"
  echo "[OK] ids.env 저장 완료"
  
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
  echo "[TOKEN] 토큰 발급 중..."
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
    echo "[OK] 토큰 발급 성공"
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
  # 1. RGW Bucket 삭제 (User 삭제 전에 먼저 삭제)
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$OBJECT_BUCKET_NAME" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [1] RGW Bucket 삭제: $OBJECT_BUCKET_NAME"
    echo "──────────────────────────────────────────────────────────"
    ((total++))
    
    local daemon="${OBJECT_DAEMON_NAME:-$RGW_DAEMON_NAME}"
    
    local bucket_resp bucket_http_code
    bucket_resp=$(curl -ks -w "\n%{http_code}" -X DELETE "$DOMAIN/rgw/bucket/$OBJECT_BUCKET_NAME?daemonName=$daemon&purgeObjects=true&provider=$PROVIDER_ID" \
      -H "Content-Type: application/json" \
      -H "Content-Length: 0" \
      -H "X-Provider-Id: $PROVIDER_ID" \
      -H "X-User-Id: $USER_ID" \
      -H "X-Session-Id: $session_id" \
      -H "Authorization: Bearer $ACCESS_TOKEN")
    
    bucket_http_code=$(echo "$bucket_resp" | tail -n1)
    bucket_resp=$(echo "$bucket_resp" | sed '$d')
    
    local bucket_return_code bucket_return_message
    bucket_return_code=$(echo "$bucket_resp" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)
    bucket_return_message=$(echo "$bucket_resp" | $JQ_CMD -r '.returnMessage // empty' 2>/dev/null)
    
    echo "→ Return Code: $bucket_return_code"
    
    if [[ "$bucket_return_code" == "200" || "$bucket_return_code" == "204" || "$bucket_http_code" == "204" || "$bucket_return_code" == "COMMON_OK" || "$bucket_return_message" == "COMMON_OK" ]]; then
      ((success++))
      echo "[OK] RGW Bucket 삭제 성공"
      OBJECT_BUCKET_NAME=""
      OBJECT_BUCKET_ID=""
    else
      ((fail++))
      failed_steps+=("RGW Bucket 삭제")
      echo "❌ RGW Bucket 삭제 실패"
      if [[ -n "$bucket_return_message" ]]; then
        echo "→ 사유: $bucket_return_message"
      fi
    fi
  else
    echo "[WARN] 삭제할 RGW Bucket이 없습니다."
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 2. RGW User Role 삭제 (User 삭제 전에 먼저 삭제)
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$OBJECT_ROLE_NAME" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [2] RGW User Role 삭제: $OBJECT_ROLE_NAME"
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
      echo "[OK] RGW User Role 삭제 성공"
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
    echo "[WARN] 삭제할 RGW User Role이 없습니다."
  fi
  
  # ─────────────────────────────────────────────────────────────
  # 3. RGW User 삭제
  # ─────────────────────────────────────────────────────────────
  if [[ -n "$OBJECT_USER_UID" ]]; then
    echo ""
    echo "──────────────────────────────────────────────────────────"
    echo "🗑️ [3] RGW User 삭제: $OBJECT_USER_UID"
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
      echo "[OK] RGW User 삭제 성공"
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
    echo "[WARN] 삭제할 RGW User가 없습니다."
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
 