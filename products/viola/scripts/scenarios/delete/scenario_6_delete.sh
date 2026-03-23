#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 6: 백업/복원 및 스케줄 백업 확인  - 리소스 삭제
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# 템플릿 디렉토리 (all_scenarios_delete에서 scenario_4/5와 함께 source 해도 충돌 없도록 S6_ 유지)
S6_TEMPLATE_DIR="${S6_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s6}"
TEMPLATE_DIR="$S6_TEMPLATE_DIR"

# =============================================================================
# Backup / BackupSchedule 삭제 함수 (all_scenarios_delete에서도 재사용)
# - delete_backup_multi_cluster backup_name [use_schedule_restore]
#   use_schedule_restore="true" 이면 schedule_backup_delete_backup.json 사용
# =============================================================================
delete_backup_multi_cluster() {
	local backup_name="$1"
	local use_schedule_restore="${2:-false}"

	if [[ -z "$backup_name" ]]; then
		echo "❌ Backup 이름이 지정되지 않았습니다."
		export LAST_FAILURE_HTTP_CODE="422"
		export LAST_FAILURE_MESSAGE="Backup 이름이 지정되지 않음"
		return 1
	fi

	local body_json=""
	if [[ "$use_schedule_restore" == "true" || "$use_schedule_restore" == "1" ]]; then
		body_json=$(X_PROVIDER_ID="$X_PROVIDER_ID" SCHEDULE_BACKUP_RESTORE_NAME="$backup_name" USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" envsubst < "$S6_TEMPLATE_DIR/schedule_backup_delete_backup.json")
	else
		body_json=$(X_PROVIDER_ID="$X_PROVIDER_ID" BACKUP_NAME="$backup_name" USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" envsubst < "$S6_TEMPLATE_DIR/backup_delete.json")
	fi
	start_step_timer "Backup 삭제"
	if call_api_delete_with_parsing "/management/backups" "Backup 삭제" "$backup_name" "$body_json"; then
		record_step_result "Backup 삭제" "true" "$(end_step_timer "Backup 삭제")" "${LAST_HTTP_CODE:-200}" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 0
	else
		record_failure "Backup 삭제" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "Backup 삭제" "false" "$(end_step_timer "Backup 삭제")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 1
	fi
}

delete_backup_schedule_multi_cluster() {
	local schedule_name="$1"

	if [[ -z "$schedule_name" ]]; then
		echo "❌ BackupSchedule 이름이 지정되지 않았습니다."
		export LAST_FAILURE_HTTP_CODE="422"
		export LAST_FAILURE_MESSAGE="BackupSchedule 이름이 지정되지 않음"
		return 1
	fi

	local body_sch=$(X_PROVIDER_ID="$X_PROVIDER_ID" SCHEDULE_BACKUP_NAME="$schedule_name" USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" envsubst < "$S6_TEMPLATE_DIR/schedule_backup_delete.json")
	start_step_timer "BackupSchedule 삭제"
	if call_api_delete_with_parsing "/management/backup-schedules" "BackupSchedule 삭제" "$schedule_name" "$body_sch"; then
		record_step_result "BackupSchedule 삭제" "true" "$(end_step_timer "BackupSchedule 삭제")" "${LAST_HTTP_CODE:-200}" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 0
	else
		record_failure "BackupSchedule 삭제" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "BackupSchedule 삭제" "false" "$(end_step_timer "BackupSchedule 삭제")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 1
	fi
}

# =============================================================================
# 시나리오 6 삭제 본문
# =============================================================================

scenario_6_backup_and_schedule_delete() {
	local scenario_name="6. 백업/복원 및 스케줄 백업 확인  - 리소스 삭제"
	start_scenario_common "$scenario_name" "scenario_6_delete" "delete"

	# 리소스 ID 로드
	if ! load_resource_ids; then
		echo -e "${RED}❌ 리소스 ID 로드 실패${NC}"
		return 1
	fi

	# 시작 정보 표시
	echo "📋 삭제할 시나리오: $SCENARIO_NAME"
	echo "📋 리소스 접두사: $RESOURCE_PREFIX_NAME"
	echo ""
	echo "=================================================="
	echo ""

	# 공통 변수
	export NAMESPACE="$NAMESPACE"

	# 로드된 리소스 이름
	# ids.env에서 ConfigMap 이름들을 직접 수집 (중복 허용 후 uniq)
	local ids_env_file="$PROJECT_ROOT/config/ids/ids.env"
	local -a cm_names=()
	if [[ -f "$ids_env_file" ]]; then
		# export CONFIGMAP_NAME="..." 형태를 모두 추출 (기본 config는 제외)
		while IFS= read -r line; do
			local val=$(echo "$line" | sed -n 's/^export[[:space:]]\+CONFIGMAP_NAME="\(.*\)"/\1/p')
			if [[ -n "$val" && "$val" != "${RESOURCE_PREFIX_NAME}-config" ]]; then cm_names+=("$val"); fi
		done < "$ids_env_file"
	fi
	# 누락/덮어쓰기 대비: 접두사 기반 예상 이름도 보강
	cm_names+=("${RESOURCE_PREFIX_NAME}-config-schedule")
	# uniq 처리
	local -a cm_names_unique=()
	for n in "${cm_names[@]}"; do
		local exists=false
		for m in "${cm_names_unique[@]}"; do [[ "$n" == "$m" ]] && exists=true && break; done
		[[ "$exists" == false ]] && cm_names_unique+=("$n")
	done
	local backup_name="$BACKUP_NAME"
	local schedule_backup_name="$SCHEDULE_BACKUP_NAME"
	local schedule_backup_restore_name="$SCHEDULE_BACKUP_RESTORE_NAME"

	# 단일 ConfigMap 삭제 대상 선정 (-config-schedule 우선)
	local cm_target=""
	for n in "${cm_names_unique[@]}"; do
		if [[ "$n" == "${RESOURCE_PREFIX_NAME}-config-schedule" ]]; then
			cm_target="$n"
			break
		fi
		# 패턴 매칭 보조: 접두사+config-schedule로 끝나는 경우
		if [[ "$n" == *"-config-schedule" && "$n" == "${RESOURCE_PREFIX_NAME}-config-schedule" ]]; then
			cm_target="$n"
			break
		fi
	done
	# ids.env에 없으면 접두사 기반 기본값 사용
	[[ -z "$cm_target" ]] && cm_target="${RESOURCE_PREFIX_NAME}-config-schedule"

	# 디버그: 삭제 대상 요약 출력
	echo "🔎 대상 이름 요약:"
	echo "  - ConfigMap: $cm_target"
	echo "  - Backup: $backup_name"
	echo "  - BackupSchedule: $schedule_backup_name"
	echo "  - ScheduleBackupFile: $schedule_backup_restore_name"
    echo ""

	local resources_to_delete=()
	# 단일 ConfigMap만 삭제 대상으로 추가
	resources_to_delete+=("1:ConfigMap:$cm_target")
	# 나머지 리소스
	resources_to_delete+=("2:Backup:$backup_name")
	resources_to_delete+=("3:BackupSchedule:$schedule_backup_name")
	# 스케줄 산출 백업 파일이 존재하면 항목 추가
	if [[ -n "$schedule_backup_restore_name" ]]; then
		resources_to_delete+=("4:Backup:$schedule_backup_restore_name")
	fi

	# 그룹 판정 플래그 구성
	local total_items=${#resources_to_delete[@]}
	local -a stage_ok
	for ((i=0; i<total_items; i++)); do stage_ok[$i]=true; done

	for resource_info in "${resources_to_delete[@]}"; do
		local step_number="${resource_info%%:*}"
		local resource_type_info="${resource_info#*:}"
		local resource_type="${resource_type_info%%:*}"
		local resource_name="${resource_type_info##*:}"

		((step_count++))

		if [[ -z "$resource_name" ]]; then
			((failure_count++))
			record_failure "$resource_type 삭제" "422" "리소스 이름이 정의되지 않음: $resource_type"
			echo "❌ ${step_number}단계 $resource_type: 이름이 정의되지 않음"
			stage_ok[$((step_number-1))]=false
			echo ""
			echo "--------------------------------------------------"
			echo ""
			continue
		fi

		echo "📋 ${step_number}단계: $resource_type 삭제"

		# 존재 확인용 엔드포인트 계산
		local api_check_endpoint=""
		case "$resource_type" in
			ConfigMap) api_check_endpoint="/namespaces/$NAMESPACE/configmaps/$resource_name" ;;
			Backup) api_check_endpoint="/management/backups/$resource_name?backupType=Namespace" ;;
			BackupSchedule) api_check_endpoint="/management/backup-schedules" ;;
			*)
				((failure_count++))
				record_failure "$resource_type 삭제" "" "지원하지 않는 리소스 타입: $resource_type"
				echo "❌ ${step_number}단계 지원하지 않는 리소스 타입: $resource_type"
				stage_ok[$((step_number-1))]=false
				echo ""
				echo "--------------------------------------------------"
				echo ""
				continue
				;;
		esac

		# 리소스 존재 확인
		local check_response=$(api_get_with_status "$api_check_endpoint" "$resource_type 존재 확인")
		parse_api_response "$check_response"
		local check_http_code="$API_PARSE_HTTP_CODE"
		local check_body="$API_PARSE_RESPONSE_BODY"
		local check_success=$(echo "$check_body" | jq -r '.success // empty' 2>/dev/null)

		# BackupSchedule은 리스트에서 이름 매칭으로 존재 여부 확인
		if [[ "$resource_type" == "BackupSchedule" ]]; then
			local sch_item=$(echo "$check_body" | jq -c --arg n "$resource_name" '.data[]? // .data.backupScheduleList[]? | select(.name==$n)' 2>/dev/null | head -1)
			if [[ -n "$sch_item" && "$sch_item" != "null" ]]; then
				check_success="true"
			else
				check_success=""
			fi
		fi

		if [[ "$check_success" == "true" ]]; then
			# 삭제 실행
			local delete_ok=false
			case "$resource_type" in
				ConfigMap)
					start_step_timer "$resource_type 삭제"
					if call_api_delete_with_parsing "/namespaces/$NAMESPACE/configmaps/$resource_name" "$resource_type 삭제" "$resource_name"; then
						delete_ok=true
					fi
					;;
				Backup)
					local use_schedule="false"
					[[ "$resource_name" == "$schedule_backup_restore_name" ]] && use_schedule="true"
					if delete_backup_multi_cluster "$resource_name" "$use_schedule"; then
						delete_ok=true
					fi
					;;
				BackupSchedule)
					if delete_backup_schedule_multi_cluster "$resource_name"; then
						delete_ok=true
					fi
					;;
			esac

			if [[ "$delete_ok" == true ]]; then
				((success_count++))
				echo "✅ ${step_number}단계 $resource_type 삭제 완료: $resource_name"
			else
				((failure_count++))
				echo "❌ ${step_number}단계 $resource_type 삭제 실패: $resource_name"
				record_failure "$resource_type 삭제" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
				stage_ok[$((step_number-1))]=false
			fi
		else
			((failure_count++))
			local err_msg=$(echo "$check_body" | jq -r '.message // empty' 2>/dev/null)
			[[ -z "$err_msg" || "$err_msg" == "null" ]] && err_msg="$resource_type가 존재하지 않음"
			record_failure "$resource_type 삭제" "$check_http_code" "$err_msg"
			echo "❌ ${step_number}단계 $resource_type가 존재하지 않음: $resource_name"
			echo "  >> GET 확인 실패: HTTP $check_http_code: $err_msg"
			stage_ok[$((step_number-1))]=false
		fi

		echo ""
		echo "--------------------------------------------------"
		echo ""
	done

	#  삭제 이력 확인 (get)
	((step_count++))
	local next_top_step=$((total_items + 1))
	local step_name_hist="${next_top_step}. 백업 삭제 이력 확인 (get)"
	echo "📋 $step_name_hist"
	start_step_timer "$step_name_hist"
	local hist_resp=$(api_get_with_status "/management/backup-deletion-history" "$step_name_hist")
	parse_api_response "$hist_resp"
	local hist_code="$API_PARSE_HTTP_CODE"
	local hist_body="$API_PARSE_RESPONSE_BODY"
	# HTTP 결과 요약 표시
	if command -v jq >/dev/null 2>&1 && echo "$hist_body" | jq -e . >/dev/null 2>&1; then
		local hist_success=$(echo "$hist_body" | jq -r '.success // "-"' 2>/dev/null)
		local hist_result_code=$(echo "$hist_body" | jq -r '.resultCode // "-"' 2>/dev/null)
		local hist_message=$(echo "$hist_body" | jq -r '.message // "-"' 2>/dev/null)
	else
		local hist_success="-"; local hist_result_code="-"; local hist_message="-"
	fi
	echo "  -> HTTP ${hist_code:--}, success=${hist_success:--}, resultCode=${hist_result_code:--}"
	echo "  -> message=${hist_message}"

    echo ""
	if [[ "$hist_code" =~ ^(200|201|202)$ && "$hist_success" == "true" ]]; then
		# 총 건수 출력 (관측 JSON: .data 는 배열)
		local total_count=$(echo "$hist_body" | jq -r 'if (.data|type)=="array" then (.data|length) elif (.data.items?|type)=="array" then (.data.items|length) elif (.data.deletionHistoryList?|type)=="array" then (.data.deletionHistoryList|length) elif (.data.totalCount?) then .data.totalCount else 0 end' 2>/dev/null)
		[[ -z "$total_count" || "$total_count" == "null" ]] && total_count=0
		echo " 🧾 총 삭제 이력: ${total_count}건(삭제 List 중, 최대 3건 출력)"
		# 항목 리스트 추출 (호환 경로 지원)
		local list_json=$(echo "$hist_body" | jq -c 'if (.data|type)=="array" then .data elif (.data.items?|type)=="array" then .data.items elif (.data.deletionHistoryList?|type)=="array" then .data.deletionHistoryList else [] end' 2>/dev/null)
		if [[ -n "$list_json" && "$list_json" != "null" ]]; then
			local idx=1
			echo "$list_json" | jq -c '.[0:3][]' 2>/dev/null | while IFS= read -r item; do
				local name=$(echo "$item" | jq -r '.name // .backupName // "-"')
				local type=$(echo "$item" | jq -r '.type // "-"')
				local ns=$(echo "$item" | jq -r '(.target // []) | if type=="array" then (.[0] // "-") else (.|tostring) end' 2>/dev/null)
				local when=$(echo "$item" | jq -r '.deletionDateTime // .deletionTime // .deletedAt // .completionTimestamp // .endTime // .deleteTimestamp // "-"')
				local cluster=$(echo "$item" | jq -r '.clusterName // "-"')
				echo ""
				echo "🔹 삭제 이력 $idx"
				echo "  🧾 이름                : ${name}"
				echo "  📁 타입                : ${type}"
				echo "  🎯 대상 네임스페이스     : ${ns}"
				echo "  🕒 삭제 일시           : ${when}"
				echo "  🧭 클러스터            : ${cluster}"
				idx=$((idx+1))
			done
		fi
		record_step_result "$step_name_hist" "true" "$(end_step_timer "$step_name_hist")" "$hist_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		((success_count++))
	else
		# 실패 시에도 본문 전체가 아닌 요약 메시지만 기록
		local concise_msg="$hist_message"
		[[ -z "$concise_msg" || "$concise_msg" == "-" ]] && concise_msg="backup deletion history search failed"
		record_failure "$step_name_hist" "$hist_code" "$concise_msg"
		record_step_result "$step_name_hist" "false" "$(end_step_timer "$step_name_hist")" "$hist_code" "$concise_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		((failure_count++))
	fi

	# 요약 및 종료
	local scenario_duration=$(end_scenario_timer "$scenario_name")
	local timestamp_scenario=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	record_scenario_result "$scenario_name" "$success_count" "$step_count" "$scenario_duration" "$timestamp_scenario"

	print_scenario_result "$scenario_name" "$scenario_duration" "$step_count" "$success_count" "$failure_count"

	local _success=0
	[[ $failure_count -eq 0 ]] && _success=1
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}



