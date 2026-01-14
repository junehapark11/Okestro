#!/bin/bash
#Contrabass 리소스 삭제 스크립트 (최신 세트만 삭제)


# 현재 스크립트의 디렉토리를 기준으로 경로 고정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"


# 리소스를 DELETE 요청으로 삭제하고 결과에 따라 성공/실패 카운트를 집계하는 함수
delete_and_count() {
  local desc="$1"
  local url="$2"
  local data="$3"
  local resp code succ failc
  ((total++))  # 총 시도 횟수 증가

  echo "$desc"

  # DELETE 요청 실행
  resp=$(curl -s "${CURL_OPTS[@]}" -X DELETE "$url" -d "$data")

  # 디버깅(250801)
  echo "🔍 curl 요청 정보:"
  echo "URL: $url"
  echo "Payload: $data"
 
  # 응답이 없거나 curl 실패 시 실패로 처리
  if [[ -z "$resp" ]]; then
    ((fail++))
    failed_steps+=("$desc")  # 실패 항목 기록
    echo "❌ 삭제 실패: 응답 없음 (curl 실패 또는 빈 응답)" >&2
    echo ""
    return
  fi

  # 응답에서 상태 코드와 성공/실패 카운트 파싱
  code=$($JQ_CMD -r 'if .returnCode then (.returnCode|tostring) elif .returnMessage then .returnMessage else empty end' <<<"$resp")
  succ=$($JQ_CMD -r '.data.successCount // -1' <<<"$resp")
  failc=$($JQ_CMD -r '.data.failedCount  // -1' <<<"$resp")

  # 1. 성공 조건: 성공 카운트 ≥ 1, 실패 0
  if (( succ >= 1 && failc == 0 )); then
    ((success++))
    echo "→ 삭제 성공: successCount=$succ"
    # 볼륨 스냅샷 삭제는 더 긴 대기 시간 적용
    if [[ "$desc" == *"볼륨 스냅샷"* ]]; then
      echo "⏳ 비동기 처리 완료 대기 중... (8초)"
      sleep 8
    else
      echo "⏳ 비동기 처리 완료 대기 중... (3초)"
      sleep 3
    fi

  # 2. 코드가 200 또는 COMMON_OK인 경우도 성공으로 간주
  elif [[ "$code" == "200" || "$code" == "COMMON_OK" ]]; then
    ((success++))
    echo "→ 삭제 성공: returnCode=$code"
    # 볼륨 스냅샷 삭제는 더 긴 대기 시간 적용
    if [[ "$desc" == *"볼륨 스냅샷"* ]]; then
      echo "⏳ 비동기 처리 완료 대기 중... (8초)"
      sleep 8
    else
      echo "⏳ 비동기 처리 완료 대기 중... (3초)"
      sleep 3
    fi

  # 3. 응답 구조가 없으면 실패로 처리
  elif [[ -z "$code" && $succ -eq -1 && $failc -eq -1 ]]; then
    ((fail++))
    failed_steps+=("$desc")  # 실패 항목 기록
    echo "❌ 삭제 실패: 응답 구조 없음 (실제 삭제 여부 확인 필요)" >&2
    echo "🔍 실제 응답: $response" >&2

  # 4. 위 조건에 해당하지 않으면 실패 처리
  else
    ((fail++))
    failed_steps+=("$desc")  # 실패 항목 기록
    if [[ -n "$code" ]]; then
      echo "❌ 삭제 실패: returnCode=$code, failedCount=$failc" >&2
    else
      echo "❌ 삭제 실패: successCount=$succ, failedCount=$failc" >&2
    fi
  fi

  echo ""  # 출력 마무리 공백
}

delete_resources() {
  local script_start_time="${1:-$(date +%s)}"
  # 로그 파일 및 임시 env 파일 설정
  local LOG_FILE="$SCRIPT_DIR/../logs/cb_2_delete.log"
  local IDS_FILE="$SCRIPT_DIR/ids.env"
  local TEMP_ENV_FILE="$SCRIPT_DIR/.latest_ids.env"

  # 필수 환경 변수 확인
  if [[ -z "$DOMAIN" || -z "$PROJECT_ID" ]]; then
    echo "❌ 필수 환경 변수가 설정되지 않았습니다."
    echo "   DOMAIN: $DOMAIN"
    echo "   PROJECT_ID: $PROJECT_ID"
    echo "   cb_common.sh가 제대로 로드되었는지 확인하세요."
    echo ""
    return 1
  fi

  # logs 디렉토리가 없으면 생성
  mkdir -p "$(dirname "$LOG_FILE")"

  # ⬇️ 구분선 출력
  if [[ ! -f "$LOG_FILE" ]]; then
    echo "==================== New Delete Log Created ====================" >> "$LOG_FILE"
  else
    echo "" >> "$LOG_FILE"
    echo "------------------------ New Delete Run ------------------------" >> "$LOG_FILE"
  fi
  echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')" >> "$LOG_FILE"
  echo "" >> "$LOG_FILE"

  # delete_resources 함수의 출력을 로그 파일과 화면에 동시 출력
  exec 3>&1  # 원래 stdout을 fd 3에 백업
  exec > >(tee -a "$LOG_FILE") 2>&1

  # 통계용 카운터 및 실패 항목 배열
  local total=0 success=0 fail=0
  local -a failed_steps=()

  # ids.env 파일 존재 여부 확인
  if [[ ! -f "$IDS_FILE" ]]; then
    echo "⚠️ ids.env 없음. 먼저 생성하세요."
    echo ""
    return 1
  fi

  echo "📄 삭제 대상 리소스: 최신 생성된 항목 기준"
  echo "----------------------------------------------------------------------"

  # # ids.env 내에서 가장 마지막으로 생성된 export 블록만 추출
  # 최신 블록의 export 줄만 정확히 추출
  awk '
    /^# Created at/ {
      count++
      block = ""
    }
    /^export/ || /^# Created at/ {
      block = block $0 "\n"
    }
    END {
      print block
    }
' "$IDS_FILE" > "$TEMP_ENV_FILE"


  if [[ ! -s "$TEMP_ENV_FILE" ]]; then
    echo "❌ 최신 리소스 정보를 찾을 수 없습니다. "
    echo ""
    return 1
  fi

  # 추출된 삭제 대상 리소스 ID 출력
  echo "📋 추출된 삭제 대상 리소스 ID:"
  echo "----------------------------------------------------------------------"
  cat "$TEMP_ENV_FILE"
  echo "----------------------------------------------------------------------"
  
  # ID 값들을 개별적으로 표시
  echo "🔍 상세 ID 목록:"
  while IFS='=' read -r key value; do
    if [[ "$key" =~ ^export[[:space:]]+[A-Z_]+$ ]]; then
      # export 제거하고 변수명만 추출
      var_name=$(echo "$key" | sed 's/^export[[:space:]]*//')
      echo "  $var_name: $value"
    fi
  done < "$TEMP_ENV_FILE"
  echo ""

  # 리소스 ID 환경 변수 로드
  source "$TEMP_ENV_FILE"

  # 새로운 변수명들을 기존 변수명으로 매핑
  local NETWORK_ID="$DHCP_NETWORK_ID"
  local SUBNET_ID="$DHCP_SUBNET_ID"
  local VOL_ID="$VOLUME_GROUP_ID"
  local BACKUP_ID=""
  local SERVER_ID=""
  
  # Nova 모듈에서 생성된 인스턴스들 확인
  if [[ -n "$SERVER_ID1" ]]; then
    echo "🔍 Nova 인스턴스 발견: SERVER_ID1 = $SERVER_ID1"
  fi
  if [[ -n "$SERVER_ID2" ]]; then
    echo "🔍 Nova 인스턴스 발견: SERVER_ID2 = $SERVER_ID2"
  fi
  if [[ -n "$SERVER_ID3" ]]; then
    echo "🔍 Nova 인스턴스 발견: SERVER_ID3 = $SERVER_ID3"
  fi

  # 삭제 대상 리소스 목록 (의존성 순서 고려)
  local deletes=(
    "🗑️ [1] Instance 1 삭제 (DHCP): $SERVER_ID1|$DOMAIN/compute/servers|INSTANCE_DELETE"
    "🗑️ [2] Instance 2 삭제 (STATIC): $SERVER_ID2|$DOMAIN/compute/servers|INSTANCE_DELETE"
    "🗑️ [3] Instance 3 삭제 (NONSTOP): $SERVER_ID3|$DOMAIN/compute/servers|INSTANCE_DELETE"
    "🗑️ [4] 볼륨 스냅샷 인스턴스 삭제: $VOL_SNAP_SERVER_ID|$DOMAIN/compute/servers|INSTANCE_DELETE"
    "🗑️ [5] 스냅샷 인스턴스 삭제: $SNAP_SERVER_ID|$DOMAIN/compute/servers|INSTANCE_DELETE"
    "🗑️ [6] 인스턴스 스냅샷 삭제: $SNAPSHOT_ID|$DOMAIN/compute/images|{\"imageIds\":[\"$SNAPSHOT_ID\"]}"
    "🗑️ [7] 볼륨 스냅샷 삭제: $VOLUME_SNAPSHOT_ID|$DOMAIN/block-storage/volumes/snapshots|{\"snapshotIds\":[\"$VOLUME_SNAPSHOT_ID\"]}"
    "🗑️ [7-1] 인스턴스 스냅샷으로 자동 생성된 볼륨 스냅샷 삭제: $SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID|$DOMAIN/block-storage/volumes/snapshots|{\"snapshotIds\":[\"$SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID\"]}"
    "🗑️ [7-2] 인스턴스 스냅샷 원본 볼륨 삭제: $SNAPSHOT_SOURCE_VOLUME_ID|$DOMAIN/block-storage/volumes|{\"volumeIds\":[\"$SNAPSHOT_SOURCE_VOLUME_ID\"]}"
    "🗑️ [8] Volume Group 삭제: $VOLUME_GROUP_ID|$DOMAIN/block-storage/volume-groups|{\"volumeGroupIds\":[\"$VOLUME_GROUP_ID\"]}"
    "🗑️ [9] Volume Group Type 삭제: $VOLUME_GROUP_TYPE_ID|$DOMAIN/block-storage/volume-group-types|{\"volumeGroupTypeIds\":[\"$VOLUME_GROUP_TYPE_ID\"]}"
    "🗑️ [10] VolumeType 삭제: $VOLUME_TYPE_ID|$DOMAIN/block-storage/volumes/volume-type|{\"volumeTypeIds\":[\"$VOLUME_TYPE_ID\"]}"
    "🗑️ [11] Keypair 삭제: $KEYPAIR_NAME|$DOMAIN/compute/keypairs|{\"keypairNames\":[\"$KEYPAIR_NAME\"]}"
    "🗑️ [12] Flavor 삭제: $FLAVOR_ID|$DOMAIN/compute/flavors|{\"flavorIds\":[\"$FLAVOR_ID\"]}"
    "🗑️ [12-1] Migration Flavor 삭제: $MIG_FLAVOR_ID|$DOMAIN/compute/flavors|{\"flavorIds\":[\"$MIG_FLAVOR_ID\"]}"
    "🗑️ [12-2] Non-Stop Flavor 삭제: $NONSTOP_FLAVOR_ID|$DOMAIN/compute/flavors|{\"flavorIds\":[\"$NONSTOP_FLAVOR_ID\"]}"
    "🗑️ [13] 로드밸런서 삭제: $LOAD_BALANCER_ID|$DOMAIN/load-balancer/loadbalancers|DELETE"
    "🗑️ [13-1] Barbican 로드밸런서 삭제: $BARBICAN_LOAD_BALANCER_ID|$DOMAIN/load-balancer/loadbalancers|DELETE"
    "🗑️ [14] Octavia 인스턴스 1 삭제: $OCTAVIA_INSTANCE1_ID|$DOMAIN/compute/servers|INSTANCE_DELETE"
    "🗑️ [15] Octavia 인스턴스 2 삭제: $OCTAVIA_INSTANCE2_ID|$DOMAIN/compute/servers|INSTANCE_DELETE"
    "🗑️ [15-1] Barbican 인스턴스 1 삭제: $BARBICAN_INSTANCE1_ID|$DOMAIN/compute/servers|INSTANCE_DELETE"
    "🗑️ [15-2] Barbican 인스턴스 2 삭제: $BARBICAN_INSTANCE2_ID|$DOMAIN/compute/servers|INSTANCE_DELETE"
    "🗑️ [15-3] SSL 인증서 Secret 삭제: $BARBICAN_SECRET_ID|$DOMAIN/key-manager/secret|SECRET_DELETE"
    "🗑️ [13] STATIC Port 삭제: $PORT_ID|$DOMAIN/network/ports|{\"portIds\":[\"$PORT_ID\"]}"
    "🗑️ [13-1] 추가 STATIC Port 삭제: $ADDITIONAL_PORT_ID|$DOMAIN/network/ports|{\"portIds\":[\"$ADDITIONAL_PORT_ID\"]}"
    "🗑️ [14] Router STATIC Interface 제거: $ROUTER_ID|$DOMAIN/network/routers/$ROUTER_ID/remove-router-interface|{\"subnetId\":\"$STATIC_SUBNET_ID\"}"
    "🗑️ [15] Router DHCP Interface 제거: $ROUTER_ID|$DOMAIN/network/routers/$ROUTER_ID/remove-router-interface|{\"subnetId\":\"$DHCP_SUBNET_ID\"}"
    "🗑️ [16] Router 삭제: $ROUTER_ID|$DOMAIN/network/routers|{\"routerIds\":[\"$ROUTER_ID\"]}"
    "🗑️ [17] DHCP Subnet 삭제: $DHCP_SUBNET_ID|$DOMAIN/network/subnets|{\"subnetIds\":[\"$DHCP_SUBNET_ID\"]}"
    "🗑️ [17-1] STATIC Subnet 삭제: $STATIC_SUBNET_ID|$DOMAIN/network/subnets|{\"subnetIds\":[\"$STATIC_SUBNET_ID\"]}"
    "🗑️ [18] DHCP Network 삭제: $DHCP_NETWORK_ID|$DOMAIN/network/networks|{\"networkIds\":[\"$DHCP_NETWORK_ID\"]}"
    "🗑️ [18-1] STATIC Network 삭제: $STATIC_NETWORK_ID|$DOMAIN/network/networks|{\"networkIds\":[\"$STATIC_NETWORK_ID\"]}"
    "🗑️ [19] Security Group 삭제: $SG_ID|$DOMAIN/network/security-groups?ownerProjectId=$PROJECT_ID|{\"securityGroupIds\":[\"$SG_ID\"]}"
  )

  # 각 리소스에 대해 DELETE 요청 수행
  for entry in "${deletes[@]}"; do
    IFS='|' read -r desc url data <<<"$entry"
    
    # Instance 삭제는 특별 처리
    if [[ "$data" == "INSTANCE_DELETE" ]]; then
      # 인스턴스 ID 추출 (desc에서 ID 추출)
      local instance_id=""
      if [[ "$desc" == *"Instance 1"* ]]; then
        instance_id="$SERVER_ID1"
      elif [[ "$desc" == *"Instance 2"* ]]; then
        instance_id="$SERVER_ID2"
      elif [[ "$desc" == *"Instance 3"* ]]; then
        instance_id="$SERVER_ID3"
      elif [[ "$desc" == *"볼륨 스냅샷 인스턴스"* ]]; then
        instance_id="$VOL_SNAP_SERVER_ID"
      elif [[ "$desc" == *"스냅샷 인스턴스"* ]]; then
        instance_id="$SNAP_SERVER_ID"
      elif [[ "$desc" == *"Octavia 인스턴스 1"* ]]; then
        instance_id="$OCTAVIA_INSTANCE1_ID"
      elif [[ "$desc" == *"Octavia 인스턴스 2"* ]]; then
        instance_id="$OCTAVIA_INSTANCE2_ID"
      elif [[ "$desc" == *"Barbican 인스턴스 1"* ]]; then
        instance_id="$BARBICAN_INSTANCE1_ID"
      elif [[ "$desc" == *"Barbican 인스턴스 2"* ]]; then
        instance_id="$BARBICAN_INSTANCE2_ID"
      else
        instance_id="$SERVER_ID"  # 기존 호환성
      fi
      
      # 3.0.4 API 스펙에 맞게 migGpuServerIds 필드 추가
      local instance_data="{\"serverIds\":[\"$instance_id\"],\"migGpuServerIds\":[],\"projectId\":\"$PROJECT_ID\"}"
      delete_and_count "$desc" "$url" "$instance_data"
    # 로드밸런서 삭제는 특별한 페이로드 필요
    elif [[ "$desc" == *"로드밸런서 삭제"* ]]; then
      local lb_id=""
      if [[ "$desc" == *"Barbican 로드밸런서"* ]]; then
        lb_id="$BARBICAN_LOAD_BALANCER_ID"
      elif [[ "$desc" == *"로드밸런서 삭제"* ]] && [[ "$desc" != *"Barbican"* ]]; then
        lb_id="$LOAD_BALANCER_ID"
      fi
      
      if [[ -z "$lb_id" || "$lb_id" == "null" ]]; then
        echo "⚠️ $desc - ID가 없어 건너뜁니다."
        continue
      fi
      
      local lb_delete_payload="{\"loadbalancerIds\":[\"$lb_id\"]}"
      delete_and_count "$desc" "$url" "$lb_delete_payload"
    # Secret 삭제는 특별 처리 (API 문서: DELETE /key-manager/secret, Body: {"secretIds": ["string"]})
    elif [[ "$data" == "SECRET_DELETE" ]]; then
      local secret_id=""
      if [[ "$desc" == *"SSL 인증서 Secret"* ]]; then
        secret_id="$BARBICAN_SECRET_ID"
      fi
      
      # ID가 비어있으면 건너뛰기
      if [[ -z "$secret_id" || "$secret_id" == "null" ]]; then
        echo "⚠️ $desc - ID가 없어 건너뜁니다."
        continue
      fi
      
      # Secret 삭제 페이로드 생성 (API 문서에 따름)
      local secret_delete_payload="{\"secretIds\":[\"$secret_id\"]}"
      delete_and_count "$desc" "$url" "$secret_delete_payload"
    # 라우터 인터페이스 제거는 PUT 요청으로 처리
    elif [[ "$desc" == *"Interface 제거"* ]]; then
      ((total++))  # 총 시도 횟수 증가
      local resp
      resp=$(curl -s "${CURL_OPTS[@]}" -X PUT "$url" -d "$data")
      local return_code=$(echo "$resp" | $JQ_CMD -r '.returnCode // empty')
      if [[ "$return_code" == "200" ]]; then
        ((success++))
        echo "→ $desc 성공"
      else
        ((fail++))
        failed_steps+=("$desc")
        echo "❌ $desc 실패: $return_code" >&2
      fi
      echo ""
    else
      delete_and_count "$desc" "$url" "$data"
    fi
    
    # 인스턴스 삭제 후 안정화를 위한 대기
    [[ "$desc" == *"Instance"* ]] && { echo -n "⏳ 인스턴스 삭제 대기 중..."; sleep 10; echo " (10초 대기 완료)"; }

    # 키페어 삭제 시 PEM 파일도 삭제
    [[ "$desc" == *"Keypair"* ]] && rm -f "./${KEYPAIR_NAME}.pem"
  done

  # ids.env는 delete_all_resources용으로 보존
  echo "→ ids.env 파일은 삭제되지 않고 보존됩니다."
  echo

  # 성공률 계산 및 요약 정보 출력
  if (( total > 0 )); then
    success_rate=$(( success * 100 / total ))
    total_line=$(printf "%-15s : %2d ( ** Success Rate: %d%%)" "Total" "$total" "$success_rate")
  else
    total_line=$(printf "%-15s : %2d" "Total" "$total")
  fi

  # 수행시간 계산
  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))
  
  # 수행시간을 시:분:초 형식으로 변환
  local hours=$((elapsed / 3600))
  local minutes=$(((elapsed % 3600) / 60))
  local seconds=$((elapsed % 60))

  echo "=🗑️ Contrabass Resource Deletion Test Summary ========================="
  echo "Timestamp       : $(date '+%Y-%m-%d %H:%M:%S')"
  printf "%-15s : %02d:%02d:%02d\n" "Elapsed Time" "$hours" "$minutes" "$seconds"
  echo "$total_line"
  printf "%-15s : %2d\n" "Passed"      "$success"
  printf "%-15s : %2d\n" "Failed"      "$fail"

  # 실패한 항목 목록 출력
  if (( fail > 0 )); then
    echo ""
    echo "❌ Failed Test Items:"
    for step in "${failed_steps[@]}"; do
      echo " - $step"
    done
  fi
  echo "======================================================================="

  # 임시 env 파일 삭제
  rm -f "$TEMP_ENV_FILE"

  # 원래 stdout으로 복원
  exec 1>&3 3>&-
}

# 메인 실행부 추가 (주석 처리 - cb_main.sh에서 호출)
# script_start_time=$(date +%s)
# delete_resources "$script_start_time"