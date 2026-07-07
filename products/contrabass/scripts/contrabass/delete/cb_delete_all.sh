#!/bin/bash
# Contrabass 전체 리소스 삭제 함수
# ids.env 파일 내 여러 export 블록을 순회하며 잔여 리소스를 모두 삭제


# 현재 스크립트 기준 경로 설정
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"

if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_common.sh"
fi
# shellcheck source=/dev/null
source "$CB_COMMON_DIR/cb_step_common.sh"

delete_all_resources() {
  local script_start_time="${1:-$(date +%s)}"
  # 파일명 및 로그 설정
  IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config/ids/ids.contrabass.env"
  LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_all.log"

  # logs 디렉토리가 없으면 생성
  mkdir -p "$(dirname "$LOG_FILE")"

  # 로그 파일 초기화 또는 분리선 추가
  if [[ ! -f "$LOG_FILE" ]]; then
    echo "==================== New Delete All Log Created ====================" >> "$LOG_FILE"
  else
    echo "" >> "$LOG_FILE"
    echo "-------------------- New Delete All Run --------------------" >> "$LOG_FILE"
  fi
  echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')" >> "$LOG_FILE"
  echo "" >> "$LOG_FILE"

  # delete_all_resources 함수의 출력을 로그 파일과 화면에 동시 출력
  cb_step_log_open "$LOG_FILE"

  # 필수 파일 존재 확인
  if [[ ! -f "$IDS_FILE" ]]; then
    echo "❌ ids.env 파일이 존재하지 않습니다."
    cb_step_log_restore_stdout
    return 1
  fi

  echo "🧹 전체 리소스 세트 순회하며 잔여 리소스 삭제 시작"
  echo "----------------------------------------------------------------------"

  # 통계 변수 초기화
  total=0
  success=0
  fail=0
  set_index=0
  failed_steps=()

  # ids.env 내 export 블록을 분리하여 .env_block_00N 형태로 저장
  csplit -sf "$SCRIPT_DIR/.env_block_" -z "$IDS_FILE" '/^# Created at/' '{*}' >/dev/null 2>&1

  # 각 export 블록에 대해 순차 삭제 (빈 파일 제외)
  # for file in "$SCRIPT_DIR"/.env_block_*; do
  #   # 파일이 비어있거나 export 문이 없으면 스킵
  #   if [[ ! -s "$file" ]] || ! grep -q "^export " "$file"; then
  #     echo "🔍 빈 파일 스킵: $file"
  #     continue
  #   fi
    
  #   ((set_index++))
  #   echo "🔍 [세트 $set_index] 로드 중: $file"
  #   source "$file"  # 해당 세트의 리소스 변수 로드

  for file in "$SCRIPT_DIR"/.env_block_*; do
    if [[ ! -s "$file" ]] || ! grep -q "^export " "$file"; then
      echo "🔍 빈 파일 스킵: $file"
      continue
    fi

    ((set_index++))
    echo "🔍 [세트 $set_index] 로드 중: $file"

    created_line=$(grep '^# Created at' "$file" | head -1)
    if [[ -n "$created_line" ]]; then
      echo "   ↪️ $created_line"
    fi

    source "$file"


    # 삭제 시도 함수 정의 (내부 함수)
    delete_attempt() {
      local name="$1"
      local id="$2"
      local url="$3"
      local body="$4"
      local should_delay="$5"  # 딜레이 여부를 결정하는 플래그
      ((total++))

      # ID가 비어있거나 null이면 스킵
      if [[ -z "$id" || "$id" == "null" ]]; then
        ((success++))
        echo "✅ $name ID가 유효하지 않음 (이미 삭제되었거나 생성되지 않음)"
        return
      fi

      # 존재 여부 확인
      check=$(curl -s "${CURL_OPTS[@]}" -X GET "$url/$id")
      
      # 각 리소스 타입별로 다른 응답 구조 처리
      if [[ "$name" == "Security Group" ]]; then
        # Security Group은 배열 형태로 응답이 오므로 해당 ID가 배열에 있는지 확인
        exists=$($JQ_CMD -r --arg target_id "$id" '.data[] | select(.id == $target_id) | .id // empty' <<<"$check" 2>/dev/null)
      elif [[ "$name" == "Instance" ]]; then
        exists=$($JQ_CMD -r '.data.server.id // .data.id // empty' <<<"$check" 2>/dev/null)
      elif [[ "$name" == "Volume" ]]; then
        exists=$($JQ_CMD -r '.data.volume.id // .data.id // empty' <<<"$check" 2>/dev/null)
      elif [[ "$name" == "Keypair" ]]; then
        # Keypair는 name으로 조회하므로 name이 응답에 있는지 확인
        exists=$($JQ_CMD -r --arg target_name "$id" '.data[] | select(.name == $target_name) | .name // empty' <<<"$check" 2>/dev/null)
      elif [[ "$name" == "Backup" ]]; then
        exists=$($JQ_CMD -r '.data.backup.id // .data.id // empty' <<<"$check" 2>/dev/null)
      else
        exists=$($JQ_CMD -r '.data.id // empty' <<<"$check" 2>/dev/null)
      fi

      if [[ -z "$exists" ]]; then
        ((success++))
        echo "✅ $name ID가 유효하지 않음 (이미 삭제되었거나 생성되지 않음)"
        return
      fi

      # 삭제 요청 실행
      echo "🗑️ $name 삭제 (세트 $set_index)"
      resp=$(curl -s "${CURL_OPTS[@]}" -X DELETE "$url" --data "$body")
      rc=$($JQ_CMD -r '.returnCode // .returnMessage // empty' <<<"$resp")
      succ=$($JQ_CMD -r '.data.successCount // -1' <<<"$resp")
      failc=$($JQ_CMD -r '.data.failedCount  // -1' <<<"$resp")

      # 결과 판단 및 요약
      local deletion_success=false
      if (( succ >= 1 && failc == 0 )); then
        ((success++))
        deletion_success=true
        echo "→ 삭제 성공: successCount=$succ"
        # Keypair 삭제 성공 시 PEM 파일도 삭제
        [[ "$name" == "Keypair" ]] && rm -f "$CB_SCRIPT_ROOT/${id}.pem"
      elif [[ "$rc" == "200" || "$rc" == "COMMON_OK" ]]; then
        ((success++))
        deletion_success=true
        echo "→ 삭제 성공: returnCode=$rc"
        # Keypair 삭제 성공 시 PEM 파일도 삭제
        [[ "$name" == "Keypair" ]] && rm -f "./${id}.pem"
      elif [[ -z "$rc" && $succ -eq -1 && $failc -eq -1 ]]; then
        ((success++))
        deletion_success=true
        echo "→ 삭제 성공 (응답 구조 없음, 성공으로 간주)"
        # Keypair 삭제 성공 시 PEM 파일도 삭제
        [[ "$name" == "Keypair" ]] && rm -f "./${id}.pem"
      else
        ((fail++))
        failed_steps+=("🗑️ $name 삭제 (세트 $set_index) - ID=$id")
        echo "❌ 삭제 실패: returnCode=$rc, failedCount=$failc" >&2
      fi

      # 딜레이가 필요한 리소스이고 삭제가 성공했을 때만 딜레이 적용
      if [[ "$should_delay" == "true" && "$deletion_success" == "true" ]]; then
        local delay_time="${TIMEOUT_DELETE_SETTLE:-5}"
        [[ "$name" == "Instance" ]] && delay_time="${TIMEOUT_DELETE_SETTLE_VM:-10}"
        [[ "$name" == "Volume Snapshot" || "$name" == "Snapshot for Snapshot Volume" ]] && \
          delay_time="${TIMEOUT_DELETE_SETTLE_SNAP:-8}"
        echo -n "⏳ ${name} 삭제 대기 중..."; sleep $delay_time; echo
      fi

      echo ""
    }

    # 조회 없이 바로 삭제하는 함수 (Keypair, Backup용)
    delete_direct() {
      local name="$1"
      local id="$2"
      local url="$3"
      local body="$4"
      
      if [[ -n "$id" && "$id" != "null" ]]; then
        ((total++))
        echo "🗑️ $name 삭제 (세트 $set_index)"
        resp=$(curl -s "${CURL_OPTS[@]}" -X DELETE "$url" --data "$body")
        
        rc=$($JQ_CMD -r '.returnCode // .returnMessage // empty' <<<"$resp")
        succ=$($JQ_CMD -r '.data.successCount // -1' <<<"$resp")
        failc=$($JQ_CMD -r '.data.failedCount  // -1' <<<"$resp")

        # 결과 판단 및 요약
        if (( succ >= 1 && failc == 0 )); then
          ((success++))
          echo "→ 삭제 성공: successCount=$succ"
          # Keypair 삭제 성공 시 PEM 파일도 삭제
          [[ "$name" == "Keypair" ]] && rm -f "./${id}.pem"
        elif [[ "$rc" == "200" || "$rc" == "COMMON_OK" ]]; then
          ((success++))
          echo "→ 삭제 성공: returnCode=$rc"
          # Keypair 삭제 성공 시 PEM 파일도 삭제
          [[ "$name" == "Keypair" ]] && rm -f "./${id}.pem"
        elif [[ -z "$rc" && $succ -eq -1 && $failc -eq -1 ]]; then
          ((success++))
          echo "→ 삭제 성공 (응답 구조 없음, 성공으로 간주)"
          # Keypair 삭제 성공 시 PEM 파일도 삭제
          [[ "$name" == "Keypair" ]] && rm -f "./${id}.pem"
        elif [[ "$rc" == "400" && $failc -eq 1 ]]; then
          # 이미 삭제된 경우도 성공으로 간주
          ((success++))
          echo "→ 삭제 성공 (이미 삭제됨): returnCode=$rc"
          # Keypair 삭제 성공 시 PEM 파일도 삭제
          [[ "$name" == "Keypair" ]] && rm -f "./${id}.pem"
        else
          ((fail++))
          failed_steps+=("🗑️ $name 삭제 (세트 $set_index) - ID=$id")
          echo "❌ 삭제 실패: returnCode=$rc, failedCount=$failc" >&2
        fi
        echo ""
      else
        ((total++))
        ((success++))
        echo "✅ $name ID가 유효하지 않음 (이미 삭제되었거나 생성되지 않음)"
      fi
    }

    # 리소스 항목별 삭제 시도 (딜레이 포함)
    delete_attempt "Instance" "$SERVER_ID" "$DOMAIN/compute/servers" "{\"serverIds\":[\"$SERVER_ID\"]}" "true"
    delete_attempt "Subnet" "$SUBNET_ID" "$DOMAIN/network/subnets" "{\"subnetIds\":[\"$SUBNET_ID\"]}" "true"
    delete_attempt "Network" "$NETWORK_ID" "$DOMAIN/network/networks" "{\"networkIds\":[\"$NETWORK_ID\"]}" "true"
    delete_attempt "Flavor" "$FLAVOR_ID" "$DOMAIN/compute/flavors" "{\"flavorIds\":[\"$FLAVOR_ID\"]}" "false"
    
    # Keypair는 조회 없이 바로 삭제 시도 (cb_2_delete.sh와 동일)
    if [[ -n "$KEYPAIR_NAME" && "$KEYPAIR_NAME" != "null" ]]; then
      delete_direct "Keypair" "$KEYPAIR_NAME" "$DOMAIN/compute/keypairs" "{\"keypairNames\":[\"$KEYPAIR_NAME\"]}"
    else
      ((total++))
      ((success++))
      echo "✅ Keypair ID가 유효하지 않음 (이미 삭제되었거나 생성되지 않음)"
    fi
    delete_attempt "VolumeType" "$CUSTOMER_VOL_TYPE_ID" "$DOMAIN/block-storage/volumes/volume-type" "{\"volumeTypeIds\":[\"$CUSTOMER_VOL_TYPE_ID\"]}" "false"
    delete_attempt "Router" "$ROUTER_ID" "$DOMAIN/network/routers" "{\"routerIds\":[\"$ROUTER_ID\"]}" "false"
    delete_attempt "Security Group" "$SG_ID" "$DOMAIN/network/security-groups?ownerProjectId=$PROJECT_ID" "{\"securityGroupIds\":[\"$SG_ID\"]}" "false"
    
    delete_attempt "Volume" "$VOL_ID" "$DOMAIN/block-storage/volumes" "{\"volumeIds\":[\"$VOL_ID\"]}" "true"
    
    # 일반 볼륨 스냅샷 삭제
    if [[ -n "$VOLUME_SNAPSHOT_ID" && "$VOLUME_SNAPSHOT_ID" != "" ]]; then
      delete_attempt "Volume Snapshot" "$VOLUME_SNAPSHOT_ID" "$DOMAIN/block-storage/volumes/snapshots" "{\"snapshotIds\":[\"$VOLUME_SNAPSHOT_ID\"]}" "true"
    fi
    
    # 인스턴스 스냅샷으로 자동 생성된 볼륨 스냅샷 삭제
    if [[ -n "$SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID" && "$SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID" != "" ]]; then
      delete_attempt "Snapshot for Snapshot Volume" "$SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID" "$DOMAIN/block-storage/volumes/snapshots" "{\"snapshotIds\":[\"$SNAPSHOT_FOR_SNAPSHOT_VOLUME_ID\"]}" "true"
    fi
    
    delete_attempt "Instance1 Volume" "$INSTANCE1_VOLUME_ID" "$DOMAIN/block-storage/volumes" "{\"volumeIds\":[\"$INSTANCE1_VOLUME_ID\"]}" "true"
    
    
    # Backup은 조회와 삭제 API가 다를 수 있으므로 별도 처리
    if [[ -n "$BACKUP_ID" && "$BACKUP_ID" != "null" ]]; then
      delete_direct "Backup" "$BACKUP_ID" "$DOMAIN/block-storage/volumes/backups" "{\"backupIds\":[\"$BACKUP_ID\"]}"
    else
      ((total++))
      ((success++))
      echo "✅ Backup ID가 유효하지 않음 (이미 삭제되었거나 생성되지 않음)"
    fi
    echo "----------------------------------------------------------------------"
  done

  # 임시 블록 파일 제거
  rm -f .env_block_*

  # 최종 요약 출력
  echo
  
  # 수행시간 계산
  local script_end_time=$(date +%s)
  local elapsed=$((script_end_time - script_start_time))
  
  # 수행시간을 시:분:초 형식으로 변환
  local hours=$((elapsed / 3600))
  local minutes=$(((elapsed % 3600) / 60))
  local seconds=$((elapsed % 60))

  echo "=🧹 Contrabass Full Resource Cleanup Summary ========================="
  echo "Timestamp       : $(date '+%Y-%m-%d %H:%M:%S')"
  printf "%-15s : %02d:%02d:%02d\n" "Elapsed Time" "$hours" "$minutes" "$seconds"
  
  if (( total > 0 )); then
    success_rate=$(( success * 100 / total ))
    total_line=$(printf "%-15s : %2d ( ** Success Rate: %d%%)" "Total" "$total" "$success_rate")
  else
    total_line=$(printf "%-15s : %2d" "Total" "$total")
  fi
  echo "$total_line"
  printf "%-15s : %2d\n" "Passed"      "$success"
  printf "%-15s : %2d\n" "Failed"      "$fail"

  if (( fail > 0 )); then
    echo ""
    echo "❌ Failed Items:"
    for step in "${failed_steps[@]}"; do
      echo " - $step"
    done
  fi
  echo "======================================================================"

  cb_step_log_restore_stdout
}

# 메인 실행부 추가 (주석 처리 - cb_main.sh에서 호출)
# script_start_time=$(date +%s)
# delete_all_resources "$script_start_time"
