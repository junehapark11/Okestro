#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 6: 백업/복원 및 스케줄 백업 확인 (Create)
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# 템플릿 디렉토리 설정
TEMPLATE_DIR="$PROJECT_ROOT/templates/s6"

# =============================================================================
# 시나리오 6: 백업/복원 및 스케줄 백업 확인 
# =============================================================================

scenario_6_backup_and_schedule_create() {
	local scenario_name="6. 백업/복원 및 스케줄 백업 확인 "
	start_scenario_common "$scenario_name" "scenario_6_create" "create"
	start_create_scenario_resources "$scenario_name" "bqa-s6"

	if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
		tc_report_init scenario_6
		{
			echo "export VIOLA_TC_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
			echo "export VIOLA_S6_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
			echo "export TC_REPORT_RUN_DIR=\"$TC_REPORT_RUN_DIR\""
			echo "export VIOLA_TC_REPORT_ENVIRONMENT=$(printf '%q' "${TC_REPORT_ENVIRONMENT:-내부망}")"
		} >>"$PROJECT_ROOT/config/ids/ids.env"
	fi

	local success_stages=0
	declare -a failed_stage_names=()

	# =============================================================================
	# 공통 변수 설정
	# =============================================================================

	export NAMESPACE="$NAMESPACE"
	export CONTAINER_NAME="$CONTAINER_NAME"
	export IMAGE_NAME="$IMAGE_A"
	export X_PROVIDER_ID="$X_PROVIDER_ID"
	export USER_ID="$USER_ID"
	export USER_EMAIL="$USER_EMAIL"

	# 리소스 이름들
	export CONFIGMAP_NAME="$resource_prefix-config"
	export BACKUP_NAME="$NAMESPACE-$(date +%y%m%d-%H%M%S)"
	export SCHEDULE_BACKUP_NAME="$resource_prefix-schedule"


	# 스케줄 대기 시간
	export S6_SCHEDULE_WAIT_SECS=200

	# -----------------------------------------------------------------------------
	# 시나리오6 전용: ConfigMap GET 응답 파싱/출력 공통 함수
	# -----------------------------------------------------------------------------
	s6_print_configmap_detail_from_body() {
		local body="$1"
		if ! command -v jq >/dev/null 2>&1 || ! echo "$body" | jq -e . >/dev/null 2>&1; then
			echo "$body"
			return 0
		fi
		local kind=$(echo "$body" | jq -r '.data.data.kind // .data.kind // "ConfigMap"' 2>/dev/null)
		echo "   ✅ Kind: \"$kind\""
		echo "$body" | jq -r '
			.data.data.data // .data.data // .data
			| to_entries[]
			| "   ✅ \(.key): \"\(.value)\""' 2>/dev/null
		return 0
	}

	# -----------------------------------------------------------------------------
	# 시나리오6 전용: Backup GET 응답 파싱/출력 공통 함수
	# -----------------------------------------------------------------------------
	s6_print_backup_detail_from_body() {
		local body="$1"
		if ! command -v jq >/dev/null 2>&1 || ! echo "$body" | jq -e . >/dev/null 2>&1; then
			echo "$body"
			return 0
		fi
		local name=$(echo "$body" | jq -r '.data.backupDetail.name // "-"' 2>/dev/null)
		local status=$(echo "$body" | jq -r '.data.backupDetail.status // "-"' 2>/dev/null)
		local type=$(echo "$body" | jq -r '.data.backupDetail.type // "-"' 2>/dev/null)
		local targets=$(echo "$body" | jq -r '[.data.backupDetail.target[]?] | join(", ")' 2>/dev/null)
		local created=$(echo "$body" | jq -r '.data.backupDetail.creationDateTime // "-"' 2>/dev/null)
		local start_ts=$(echo "$body" | jq -r '.data.backupDetail.startTimestamp // "-"' 2>/dev/null)
		local complete_ts=$(echo "$body" | jq -r '.data.backupDetail.completionTimestamp // "-"' 2>/dev/null)
		local total_items=$(echo "$body" | jq -r '.data.backupDetail.totalItems // "-"' 2>/dev/null)
		local items_backed=$(echo "$body" | jq -r '.data.backupDetail.itemsBackedUp // "-"' 2>/dev/null)
		local cluster=$(echo "$body" | jq -r '.data.backupDetail.clusterName // "-"' 2>/dev/null)
		local provider=$(echo "$body" | jq -r '.data.backupDetail.providerId // "-"' 2>/dev/null)

		echo "  🧾 Backup Name: \"$name\""
		echo "  📍 Status: \"$status\""
		echo "  📦 Type: \"$type\""
		echo "  🎯 Targets: $targets"
		echo "  🗓️ Created: $created"
		echo "  ⏱ Start: $start_ts / Completion: $complete_ts"
		echo "  📁 Total Items: $total_items / Backed Up: $items_backed"
		echo "  🧭 Cluster: $cluster"
		echo "  🆔 Provider ID: \"$provider\""
		echo "  🔧 Resource Types:"
		echo "$body" | jq -r '.data.backupResources.resources[]? | "      - \"\(.)\""' 2>/dev/null
		return 0
	}

	# -----------------------------------------------------------------------------
	# 시나리오6 전용: Backup 상태 추출 함수
	# -----------------------------------------------------------------------------
	s6_get_backup_status_from_body() {
		local body="$1"
		if command -v jq >/dev/null 2>&1 && echo "$body" | jq -e . >/dev/null 2>&1; then
			local st=$(echo "$body" | jq -r '
				.data.backupDetail.status //
				.data.status //
				.status //
				.data.backup.status //
				.data.backupDetailList[0].status //
				"-"' 2>/dev/null)
			echo "$st"
			return 0
		fi
		echo ""
		return 0
	}

	# -----------------------------------------------------------------------------
	# 시나리오6 전용: Restore POST 응답 파싱/출력 공통 함수
	# -----------------------------------------------------------------------------
	s6_print_restore_create_detail_from_body() {
		local body="$1"
		if ! command -v jq >/dev/null 2>&1 || ! echo "$body" | jq -e . >/dev/null 2>&1; then
			echo "$body"
			return 0
		fi
		local name=$(echo "$body" | jq -r '.data.name // "-"' 2>/dev/null)
		local restore_name=$(echo "$body" | jq -r '.data.restoreName // "-"' 2>/dev/null)
		local type=$(echo "$body" | jq -r '.data.type // "-"' 2>/dev/null)
		local target=$(echo "$body" | jq -r '
			.data.target
			| if type=="array" then (map(tostring) | join(", ")) else tostring end
			// "-"' 2>/dev/null)
		local creation=$(echo "$body" | jq -r '.data.creationDateTime // "-"' 2>/dev/null)
		local cluster=$(echo "$body" | jq -r '.data.clusterName // "-"' 2>/dev/null)
		local provider=$(echo "$body" | jq -r '.data.providerId // "-"' 2>/dev/null)
		local executor_id=$(echo "$body" | jq -r '.data.executorId // "-"' 2>/dev/null)
		local executor_email=$(echo "$body" | jq -r '.data.executorUserEmail // "-"' 2>/dev/null)

		echo ""
		echo "    📄 name: \"$name\""
		echo "    📄 restoreName: \"$restore_name\""
		echo "    📦 type: \"$type\""
		echo "    🎯 target: \"$target\""
		echo "    🗓️ creationDateTime: \"$creation\""
		echo "    🧭 clusterName: \"$cluster\""
		echo "    🔌 providerId: \"$provider\""
		echo "    👤 executorId: \"$executor_id\""
		echo "    📧 executorUserEmail: \"$executor_email\""
		echo ""
		return 0
	}

	# -----------------------------------------------------------------------------
	# 시나리오6 전용: Restore GET 응답 파싱/출력 공통 함수
	# -----------------------------------------------------------------------------
	s6_print_restore_get_detail_from_body() {
		local body="$1"
		if ! command -v jq >/dev/null 2>&1 || ! echo "$body" | jq -e . >/dev/null 2>&1; then
			echo "$body"
			return 0
		fi
		# 다양한 경로 대비
		local name=$(echo "$body" | jq -r '.data.name // .data.restoreDetail.name // "-"' 2>/dev/null)
		local restore_name=$(echo "$body" | jq -r '.data.restoreName // .data.restoreDetail.restoreName // "-"' 2>/dev/null)
		local type=$(echo "$body" | jq -r '.data.type // .data.restoreDetail.type // "-"' 2>/dev/null)
		local target=$(echo "$body" | jq -r '
			(.data.target // .data.restoreDetail.target)
			| if type=="array" then (map(tostring) | join(", ")) else tostring end
			// "-"' 2>/dev/null)
		local status=$(echo "$body" | jq -r '.data.status // .data.restoreDetail.status // "-"' 2>/dev/null)
		local creation=$(echo "$body" | jq -r '.data.creationDateTime // .data.restoreDetail.creationDateTime // "-"' 2>/dev/null)
		local cluster=$(echo "$body" | jq -r '.data.clusterName // .data.restoreDetail.clusterName // "-"' 2>/dev/null)
		local provider=$(echo "$body" | jq -r '.data.providerId // .data.restoreDetail.providerId // "-"' 2>/dev/null)

		echo ""
		echo "📄 name: \"$name\""
		echo "📄 restoreName: \"$restore_name\""
		echo "📦 type: \"$type\""
		echo "🎯 target: \"$target\""
		echo "📍 status: \"$status\""
		echo "🗓️ creationDateTime: \"$creation\""
		echo "🧭 clusterName: \"$cluster\""
		echo "🔌 providerId: \"$provider\""
		echo ""
		return 0
	}

	# -----------------------------------------------------------------------------
	# 시나리오6 전용: Restore 목록에서 단일 아이템 상세 출력 함수
	# -----------------------------------------------------------------------------
	s6_print_restore_list_item_detail() {
		local item_json="$1"
		if ! command -v jq >/dev/null 2>&1 || ! echo "$item_json" | jq -e . >/dev/null 2>&1; then
			echo "$item_json"
			return 0
		fi
		local name=$(echo "$item_json" | jq -r '.name // "-"' 2>/dev/null)
		local restore_name=$(echo "$item_json" | jq -r '.restoreName // "-"' 2>/dev/null)
		local type=$(echo "$item_json" | jq -r '.type // "-"' 2>/dev/null)
		local target=$(echo "$item_json" | jq -r '(.target | if type=="array" then (map(tostring) | join(", ")) else tostring end) // "-"' 2>/dev/null)
		local creation=$(echo "$item_json" | jq -r '.creationDateTime // "-"' 2>/dev/null)
		local cluster=$(echo "$item_json" | jq -r '.clusterName // "-"' 2>/dev/null)
		local provider=$(echo "$item_json" | jq -r '.providerId // "-"' 2>/dev/null)
		local executor_id=$(echo "$item_json" | jq -r '.executorId // "-"' 2>/dev/null)
		local executor_email=$(echo "$item_json" | jq -r '.executorUserEmail // "-"' 2>/dev/null)
		local status=$(echo "$item_json" | jq -r '.status // "-"' 2>/dev/null)

		echo "  🧾 name: \"$name\""
		echo "  📄 restoreName: \"$restore_name\""
		echo "  📦 type: \"$type\""
		echo "  🎯 target: \"$target\""
		echo "  🗓️ creationDateTime: \"$creation\""
		echo "  🧭 clusterName: \"$cluster\""
		echo "  🔌 providerId: \"$provider\""
		echo "  👤 executorId: \"$executor_id\""
		echo "  📧 executorUserEmail: \"$executor_email\""
		echo "  📍 status: \"$status\""
		return 0
	}
# =============================================================================
# 백업/스케줄 백업 확인을 위한 configmap 생성
# =============================================================================
	# ConfigMap 생성 (POST) + 확인(GET)
	# $3,$4: s6_auto_mat.tsv AT 접미사 (기본 001/002 — 백업 확인 리소스)
	create_and_check_configmap() {
		local order_prefix="$1"   # 예: 1
		local cm_name="$2"
		local at_post="${3:-001}"
		local at_get="${4:-002}"

		((step_count++))
		local step_name="${order_prefix}-1. [AT-VLA-S06-${at_post}] 백업 확인용 ConfigMap 생성 (post)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		local body_cm=$(CONFIGMAP_NAME="$cm_name" envsubst < "$TEMPLATE_DIR/config.json")
		local post_cm_endpoint="/namespaces/$NAMESPACE/configmaps"
		if call_api_post_with_parsing "$post_cm_endpoint" "$body_cm" "$step_name" "CONFIGMAP_NAME" "$cm_name"; then
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			return 1
		fi
		
		echo ""

		((step_count++))
		step_name="${order_prefix}-2. [AT-VLA-S06-${at_get}] 백업 확인용 ConfigMap 확인 (get)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		local get_resp=$(api_get_with_status "/namespaces/$NAMESPACE/configmaps/$cm_name" "$step_name")
		parse_api_response "$get_resp"
		local get_code="$API_PARSE_HTTP_CODE"
		local get_body="$API_PARSE_RESPONSE_BODY"
		local get_success=$(echo "$get_body" | jq -r '.success // empty' 2>/dev/null)
		if [[ "$get_code" == "200" && "$get_success" == "true" ]]; then
			s6_print_configmap_detail_from_body "$get_body"
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$get_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$get_code" "$get_body"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$get_code" "$get_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			return 1
		fi
	}

	# 단계 1: ConfigMap 생성 및 확인	
	echo "📋 1. (INT-VLA-076) 백업 확인을 위한 리소스 생성"
	echo ""
	if create_and_check_configmap "1" "$CONFIGMAP_NAME"; then
		((success_stages++))
		echo ""
		echo " 🎉 1단계 완료: ConfigMap($CONFIGMAP_NAME) 생성 완료"
	else
		((failure_count++))
		echo ""
		echo " ❌ 1단계 실패: 백업 확인을 위한 리소스 생성 실패"
		failed_stage_names+=("1단계: C백업 확인을 위한 리소스 생성 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

# =============================================================================
#  백업 확인 
# =============================================================================

	# 단계 2: 백업 생성 (POST) 및 확인(GET)
	# $3,$4: s6_auto_mat — 백업 생성 003/004
	create_and_check_backup() {
		local order_prefix="$1"   # 예: 2
		local backup_name="$2"
		local at_post="${3:-003}"
		local at_get="${4:-004}"

		((step_count++))
		local step_name="${order_prefix}-1. [AT-VLA-S06-${at_post}] 백업 생성 (post)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		local body_backup=$(BACKUP_NAME="$backup_name" NAMESPACE="$NAMESPACE" envsubst < "$TEMPLATE_DIR/backup.json")
		if call_api_post_with_parsing "/management/backups" "$body_backup" "$step_name" "BACKUP_NAME" "$backup_name"; then
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			return 1
		fi

		echo ""
		
		((step_count++))
		step_name="${order_prefix}-2. [AT-VLA-S06-${at_get}] 백업 확인 (get)"
		echo "📋 $step_name"
		
		local endpoint="/management/backups/$backup_name?backupType=Namespace"
		start_step_timer "$step_name"

		# 목록에서 ${NAMESPACE}- 접두 백업 중 creationDateTime 최신 선택
        local list_resp list_body latest
        list_resp=$(api_get_with_status "/management/backups" "$step_name")
        parse_api_response "$list_resp"
        list_body="$API_PARSE_RESPONSE_BODY"
        latest=$(echo "$list_body" | jq -r --arg p "${NAMESPACE}-" '
        	((.data // []) | map(select(.name? | startswith($p)))
        	| sort_by(.creationDateTime // .startTimestamp // "")
        	| last | .name) // empty' 2>/dev/null)
        if [[ -n "$latest" && "$latest" != "null" ]]; then
        	[[ "$latest" != "$backup_name" ]] && echo "  >> Created 최신: $latest (요청명: $backup_name)"
        	backup_name="$latest"
        	export BACKUP_NAME="$backup_name"
        fi

		echo "  ⏳ Backup파일 상태 확인 중..."
		sleep 5
		local max_retries=3
		local attempt=0
		local status=""
		local status_lower=""
		local last_code=""
		local last_body=""
		local was_completed=false
		while :; do
			local resp=$(api_get_with_status "$endpoint" "$step_name")
			parse_api_response "$resp"
			local code="$API_PARSE_HTTP_CODE"
			local body="$API_PARSE_RESPONSE_BODY"
			local ok=$(echo "$body" | jq -r '.success // empty' 2>/dev/null)
			last_code="$code"; last_body="$body"
			if [[ "$code" != "200" || "$ok" != "true" ]]; then
				break
			fi
			status=$(s6_get_backup_status_from_body "$body")
			status_lower=$(echo "$status" | tr '[:upper:]' '[:lower:]')
			if [[ "$status_lower" == "completed" ]]; then
				echo ""
				echo "   ✅ 백업 확인 완료"
				s6_print_backup_detail_from_body "$body"
				record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				was_completed=true
				break
			else
				if (( attempt < max_retries )); then
					((attempt++))
					echo "    >> 현재 상태: \"$status\" (재확인 ${attempt}/${max_retries} - 30초 대기)"
					sleep 30
					continue
				else
					break
				fi
			fi
		done
		
		echo ""

		# 완료되었으면 성공 반환
		if [[ "$was_completed" == true ]]; then
			echo "  🎉 $step_name 완료"
			return 0
		fi
		# 여기에 도달하면 완료되지 못했거나 응답이 비정상인 경우
		record_failure "$step_name" "$last_code" "$last_body"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$last_code" "$last_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
		return 1
	}

	echo "📋 2. (INT-VLA-077) 백업 생성"
	echo ""
	if create_and_check_backup "2" "$BACKUP_NAME"; then
		((success_stages++))
		echo ""
		echo " 🎉 2단계 완료: 백업 생성 완료"
	else
		((failure_count++))
		echo ""
		echo " ❌ 2단계 실패: 백업 생성 실패"
		failed_stage_names+=("2단계: 백업 생성 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# 단계 3: 리소스 삭제 후 복원 및 확인
	restore_from_backup_and_check() {
		local order_prefix="$1"   # 예: 3
		local cm_name="$2"
		local backup_name="$3"

		((step_count++))
		local step_name="${order_prefix}-1. [AT-VLA-S06-005] 복원 수행 준비 - configmap 리소스 삭제 (delete)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		if call_api_delete_with_parsing "/namespaces/$NAMESPACE/configmaps/$cm_name" "$step_name" "$cm_name"; then
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			return 1
		fi

		echo ""
		
		((step_count++))
		step_name="${order_prefix}-2. [AT-VLA-S06-006] 복원 수행 (post)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		local body_restore=$(BACKUP_NAME="$backup_name" USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" envsubst < "$TEMPLATE_DIR/restore.json")
		# 공통 함수로 POST (표준 결과 출력 포함) - BACKUP_NAME 저장하지 않음
		if call_api_post_with_parsing "/management/restores" "$body_restore" "$step_name"; then
			echo ""
			local post_body="$LAST_RESPONSE_BODY"
			# restoreName 저장
			if command -v jq >/dev/null 2>&1 && echo "$post_body" | jq -e . >/dev/null 2>&1; then
				local restore_name_from_post=$(echo "$post_body" | jq -r '.data.restoreName // .data.name // empty' 2>/dev/null)
				if [[ -n "$restore_name_from_post" && "$restore_name_from_post" != "null" ]]; then
					export RESTORE_NAME="$restore_name_from_post"
				fi
			fi
			s6_print_restore_create_detail_from_body "$post_body"
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			return 1
		fi

		echo ""
		
		((step_count++))
		step_name="${order_prefix}-3. [AT-VLA-S06-007] 복원 수행 (get)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		sleep 5
		
		# 3-3: /management/restores 목록에서 RESTORE_NAME 상태가 Completed가 될 때까지 폴링(최대 3회, 30초 간격)
		local max_retries=3
		local attempt=0
		local was_completed=false
		local last_code=""
		local last_body=""
		while :; do
			local g_resp=$(api_get_with_status "/management/restores" "$step_name")
			parse_api_response "$g_resp"
			local g_code="$API_PARSE_HTTP_CODE"
			local g_body="$API_PARSE_RESPONSE_BODY"
			last_code="$g_code"; last_body="$g_body"
			local matched_item=""
			if command -v jq >/dev/null 2>&1 && echo "$g_body" | jq -e . >/dev/null 2>&1; then
				matched_item=$(echo "$g_body" | jq -c --arg rn "$RESTORE_NAME" '.data[]? | select(.restoreName==$rn)')
			fi
			local g_status=""
			if [[ -n "$matched_item" ]]; then
				g_status=$(echo "$matched_item" | jq -r '.status // ""')
			fi
			local g_status_lower=$(echo "$g_status" | tr '[:upper:]' '[:lower:]')
			if [[ "$g_code" =~ ^(200|201|202)$ && -n "$g_status" && "$g_status_lower" == "completed" ]]; then
				echo ""
				echo "   ✅ 복원 수행 완료"
				s6_print_restore_list_item_detail "$matched_item"
				record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$g_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				echo "  🎉 $step_name 완료"
				was_completed=true
				break
			else
				if (( attempt < max_retries )); then
					((attempt++))
					echo "  ⏳ 현재 상태: \"${g_status:-Unknown}\" (재확인 ${attempt}/${max_retries} - 30초 대기)"
					sleep 30
					continue
				else
					break
				fi
			fi
		done
		if [[ "$was_completed" == true ]]; then
			:
		else
			local fail_msg="restore status: ${g_status:-Unknown}"
			record_failure "$step_name" "$last_code" "$last_body"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$last_code" "$fail_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			return 1
		fi

		echo ""
		
		((step_count++))
		step_name="${order_prefix}-4. [AT-VLA-S06-008] 복원 결과, configmap 리소스 확인 (get)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		local r_resp=$(api_get_with_status "/namespaces/$NAMESPACE/configmaps/$cm_name" "$step_name")
		parse_api_response "$r_resp"
		local r_code="$API_PARSE_HTTP_CODE"
		local r_body="$API_PARSE_RESPONSE_BODY"
		local r_ok=$(echo "$r_body" | jq -r '.success // empty' 2>/dev/null)
		if [[ "$r_code" == "200" && "$r_ok" == "true" ]]; then
			s6_print_configmap_detail_from_body "$r_body"
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$r_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$r_code" "$r_body"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$r_code" "$r_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			return 1
		fi
	}

	echo "📋 3. (INT-VLA-078) 복원 수행 및 확인"
	echo ""
	if restore_from_backup_and_check "3" "$CONFIGMAP_NAME" "$BACKUP_NAME"; then
		((success_stages++))
		echo ""
		echo " 🎉 3단계 완료: 복원 수행 및 확인"
	else
		((failure_count++))
		echo ""
		echo " ❌ 3단계 실패: 복원 수행 및 확인 실패"
		failed_stage_names+=("3단계: 복원 수행 및 확인 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

# =============================================================================
# 스케줄 백업 확인 
# =============================================================================


	local schedule_name_inline="$SCHEDULE_BACKUP_NAME"
	local cm_name_inline="$resource_prefix-config-schedule"

	# -------------------------------
	# 4단계: 스케줄용 ConfigMap 재생성 (4-1 delete, 4-2 post, 4-3 get)
	# -------------------------------
	echo "📋 4. (INT-VLA-079) 스케줄 백업 확인을 위한 리소스 생성"
	echo ""
	local stage4_ok=true

	# 4-1 delete 기존 ConfigMap
	((step_count++))
	local step_name="4-1. [AT-VLA-S06-005] 스케줄 백업 확인을 위해 이전에 생성한 configmap 리소스 삭제 (DELETE)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	if call_api_delete_with_parsing "/namespaces/$NAMESPACE/configmaps/$CONFIGMAP_NAME" "$step_name" "$CONFIGMAP_NAME"; then
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
		stage4_ok=false
	fi

	echo ""

	# 4-2 post 스케줄용 ConfigMap
	if [[ "$stage4_ok" == true ]]; then
		((step_count++))
		step_name="4-2. [AT-VLA-S06-009] 스케줄 백업 확인용 ConfigMap 생성 (post)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		local body_cm=$(CONFIGMAP_NAME="$cm_name_inline" envsubst < "$TEMPLATE_DIR/config.json")
		local post_cm_endpoint="/namespaces/$NAMESPACE/configmaps"
		if call_api_post_with_parsing "$post_cm_endpoint" "$body_cm" "$step_name" "CONFIGMAP_NAME" "$cm_name_inline"; then
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			stage4_ok=false
		fi
	fi

	echo ""

	# 4-3 get 스케줄용 ConfigMap 확인
	if [[ "$stage4_ok" == true ]]; then
		((step_count++))
		step_name="4-3. [AT-VLA-S06-010] 스케줄 백업 확인용 ConfigMap 확인 (get)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		local get_resp=$(api_get_with_status "/namespaces/$NAMESPACE/configmaps/$cm_name_inline" "$step_name")
		parse_api_response "$get_resp"
		local get_code="$API_PARSE_HTTP_CODE"
		local get_body="$API_PARSE_RESPONSE_BODY"
		local get_success=$(echo "$get_body" | jq -r '.success // empty' 2>/dev/null)
		if [[ "$get_code" == "200" && "$get_success" == "true" ]]; then
			s6_print_configmap_detail_from_body "$get_body"
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$get_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$get_code" "$get_body"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$get_code" "$get_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			stage4_ok=false
		fi
	fi

	echo ""

	if [[ "$stage4_ok" == true ]]; then
		((success_stages++))
		echo " 🎉 4단계 완료: 스케줄 백업 확인을 위한 리소스 생성"
	else
		((failure_count++))
		echo " ❌ 4단계 실패: 스케줄 백업 확인을 위한 리소스 생성 실패"
		failed_stage_names+=("4단계: 스케줄 백업 확인을 위한 리소스 생성 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# -------------------------------
	# 5단계: 스케줄 백업 생성/확인/대기 및 생성 파일 확인
	# -------------------------------
	echo "📋 5. (INT-VLA-080) 스케줄 백업 생성"
	echo ""
	local stage5_ok=true

	if [[ "$stage5_ok" == true ]]; then
		((step_count++))
		local step_name="5-1. [AT-VLA-S06-011] 스케줄 백업 생성 (post)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		local now_min=$(date +%M)
		local now_hour=$(date +%H)
		local next_min=$(( (10#$now_min + 2) % 60 )) # 현재 분 +2분
		local carry_hour=$(( (10#$now_min + 2) / 60 ))
		local cron_min="$next_min"
		local backup_schedule="$cron_min * * * *"
		local body_sch=$(SCHEDULE_BACKUP_NAME="$schedule_name_inline" NAMESPACE="$NAMESPACE" BACKUP_SCHEDULE="$backup_schedule" envsubst < "$TEMPLATE_DIR/schedule_backup.json")
		if call_api_post_with_parsing "/management/backup-schedules" "$body_sch" "$step_name" "SCHEDULE_BACKUP_NAME" "$schedule_name_inline"; then
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			stage5_ok=false
		fi
		fi

    echo ""

	if [[ "$stage5_ok" == true ]]; then
		((step_count++))
		step_name="5-2. [AT-VLA-S06-012] 스케줄 백업 확인 (get)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		sleep 3
		# 목록 조회
		local sch_resp=$(api_get_with_status "/management/backup-schedules" "$step_name")
		parse_api_response "$sch_resp"
		local sch_code="$API_PARSE_HTTP_CODE"
		local sch_body="$API_PARSE_RESPONSE_BODY"
		
		# 해당 스케줄 아이템 선택 (호환 경로 지원)
		local sch_item=$(echo "$sch_body" | jq -c --arg n "$schedule_name_inline" '.data.scheduleList[]? | select(.name==$n)' 2>/dev/null)
		if [[ -z "$sch_item" || "$sch_item" == "null" ]]; then
			sch_item=$(echo "$sch_body" | jq -c --arg n "$schedule_name_inline" '.data[]? | select(.name==$n)' 2>/dev/null)
		fi
		if [[ -z "$sch_item" || "$sch_item" == "null" ]]; then
			sch_item=$(echo "$sch_body" | jq -c --arg n "$schedule_name_inline" '.data.backupScheduleList[]? | select(.name==$n)' 2>/dev/null)
		fi
		# 필드 파싱
		local f_name=$(echo "$sch_item" | jq -r '.name // "-"' 2>/dev/null)
		local f_status=$(echo "$sch_item" | jq -r '.status // "-"' 2>/dev/null)
		local f_type=$(echo "$sch_item" | jq -r '.type // "-"' 2>/dev/null)
		local f_target=$(echo "$sch_item" | jq -r '(.target | if type=="array" then (map(tostring) | join(", ")) else tostring end) // "-"' 2>/dev/null)
		local f_cron=$(echo "$sch_item" | jq -r '.schedule // .cron // .cronExpression // "-"' 2>/dev/null)
		local f_last=$(echo "$sch_item" | jq -r '.lastBackup // .lastBackupTime // .lastBackupTimestamp // "-"' 2>/dev/null)
		local f_created=$(echo "$sch_item" | jq -r '.creationDateTime // .created // "-"' 2>/dev/null)
		local f_cluster=$(echo "$sch_item" | jq -r '.clusterName // "-"' 2>/dev/null)
		local f_provider=$(echo "$sch_item" | jq -r '.providerId // "-"' 2>/dev/null)

		# 출력 (이미지 예시 스타일)
		if [[ -n "$sch_item" && "$sch_item" != "null" ]]; then
			echo "  📅 Backup Schedule: \"$f_name\""
			echo "  🧷 Status: \"$f_status\""
			echo "  📦 Type: \"$f_type\""
			echo "  🎯 Target: $f_target"
			echo "  ⏲️ Schedule (cron): $f_cron"
			echo "  📀 Last Backup: $f_last"
			echo "  🗓️ Created: $f_created"
			echo "  🧭 Cluster: \"$f_cluster\""
			echo "  🆔 Provider ID: \"$f_provider\""
		fi

		# 상태 판정: status가 Enabled일 때만 통과
		local status_lc=$(echo "$f_status" | tr '[:upper:]' '[:lower:]')
		echo ""
		if [[ "$sch_code" =~ ^(200|201|202)$ && -n "$sch_item" && "$sch_item" != "null" && "$status_lc" == "enabled" ]]; then
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$sch_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$sch_code" "$sch_body"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$sch_code" "status: ${f_status:-Unknown}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			stage5_ok=false
		fi
		fi

	echo ""

	if [[ "$stage5_ok" == true ]]; then
		((step_count++))
		step_name="5-3. 스케줄 실행 대기 ${S6_SCHEDULE_WAIT_SECS}초 (wait)"
		echo "📋 $step_name"
		echo "  ⏳ ${S6_SCHEDULE_WAIT_SECS}초 대기합니다.."
		sleep "$S6_SCHEDULE_WAIT_SECS"
	fi

	echo ""

	if [[ "$stage5_ok" == true ]]; then
		((step_count++))
		step_name="5-4. [AT-VLA-S06-013] 스케줄 백업에 의해 생성된 백업 파일 확인 (get)"
		echo "📋 $step_name"
		echo ""
		start_step_timer "$step_name"

		# 발견한 백업 이름으로 개별 상태 확인 (최대 3회, 30초 간격)
		if [[ "$stage5_ok" == true ]]; then
			# 항상 최신 스케줄 산출 백업 파일명을 재탐색하여 사용
			local find_attempt=0
			local max_find_attempts=3   # 최대 3회, 20초 간격으로 2분 대기
			local found_name=""
			local list_code=""; local list_body=""
			while (( find_attempt < max_find_attempts )); do
				local list_resp=$(api_get_with_status "/management/backups" "$step_name")
				parse_api_response "$list_resp"
				list_code="$API_PARSE_HTTP_CODE"
				list_body="$API_PARSE_RESPONSE_BODY"

				# 폴백: 접두사 기반 (RESOURCE_PREFIX-schedule-)
				if [[ -z "$found_name" || "$found_name" == "null" ]]; then
					found_name=$(echo "$list_body" | jq -r --arg p "$resource_prefix" '((.data // []) | map(select(.name?|startswith($p+"-schedule-"))) | sort_by(.creationDateTime // .startTimestamp // .completionTimestamp // .resourceVersion // "") | last | .name) // empty' 2>/dev/null)
				fi
				if [[ -n "$found_name" && "$found_name" != "null" ]]; then
					break
				fi
				((find_attempt++))
				echo "  >> 스케줄 백업 파일 대기중... (${find_attempt}/${max_find_attempts})"
				sleep 20
			done
			if [[ -n "$found_name" && "$found_name" != "null" ]]; then
				export SCHEDULE_BACKUP_RESTORE_NAME="$found_name"
				save_resource_id "SCHEDULE_BACKUP_RESTORE_NAME" "$SCHEDULE_BACKUP_RESTORE_NAME"
				printf "  ✅ 스케줄 백업 파일 발견: %s\n" "$SCHEDULE_BACKUP_RESTORE_NAME"
			else
				record_failure "$step_name" "$list_code" "스케줄 백업 파일 미발견"
				record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$list_code" "${list_body:-schedule backup not found}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				stage5_ok=false
			fi
		fi

		echo ""

		# 발견한 백업 이름으로 개별 상태 확인
		if [[ "$stage5_ok" == true ]]; then
			# 이름에 개행/CR이 섞였을 수 있으니 정규화
			local clean_name=$(echo "$SCHEDULE_BACKUP_RESTORE_NAME" | tr -d '\r')
			local endpoint="/management/backups/$clean_name?backupType=Namespace"
			# 단일 상태 확인: completed면 PASS, 그 외는 FAIL
			local resp=$(api_get_with_status "$endpoint" "$step_name")
			parse_api_response "$resp"
			local code="$API_PARSE_HTTP_CODE"
			local body="$API_PARSE_RESPONSE_BODY"
			local st=$(s6_get_backup_status_from_body "$body")
			local succ=$(echo "$body" | jq -r '.success // "-"' 2>/dev/null)
			local rc=$(echo "$body" | jq -r '.resultCode // "-"' 2>/dev/null)
			local msg=$(echo "$body" | jq -r '.message // "-"' 2>/dev/null)
			echo "  -> HTTP ${code:--}, success=${succ}, resultCode=${rc}, status=${st}"
			[[ -n "$msg" && "$msg" != "-" ]] && echo "  -> message=${msg}"
			local st_lc=$(echo "$st" | tr '[:upper:]' '[:lower:]')
			if [[ "$code" =~ ^(200|201|202)$ && "$st_lc" == "completed" ]]; then
				echo ""
				echo "  ✅ 스케줄 백업 파일 상태 확인 완료"
				s6_print_backup_detail_from_body "$body"
				record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				echo "  🎉 $step_name 완료"
			else
				record_failure "$step_name" "$code" "$body"
				record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$code" "backup status: ${st:-Unknown}" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				echo "  ❌ $step_name 실패"
				stage5_ok=false
			fi
		fi
	fi

	echo ""
	if [[ "$stage5_ok" == true ]]; then
		((success_stages++))
		echo " 🎉 5단계 완료: 스케줄 백업 생성"
	else
		((failure_count++))
		echo " ❌ 5단계 실패: 스케줄 백업 생성 실패"
		failed_stage_names+=("5단계: 스케줄 백업 생성 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# -------------------------------
	# 6단계: 스케줄 복원 및 결과 확인
	# -------------------------------
	echo "📋 6. (INT-VLA-081) 스케줄 복원 수행 및 확인"
	echo ""
	local stage6_ok=true

	if [[ "$stage6_ok" == true ]]; then
		((step_count++))
		step_name="6-1. [AT-VLA-S06-014] 스케줄 복원 수행 준비 - 리소스 삭제 (delete)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		if call_api_delete_with_parsing "/namespaces/$NAMESPACE/configmaps/$cm_name_inline" "$step_name" "$cm_name_inline"; then
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			stage6_ok=false
		fi
	fi

	echo ""

	if [[ "$stage6_ok" == true ]]; then
		((step_count++))
		step_name="6-2. [AT-VLA-S06-015] 스케줄 백업에 의해 생성된 백업파일 복원 수행 (post)"
		echo "📋 $step_name"
		start_step_timer "$step_name"

		echo ""
		if [[ "$stage6_ok" == true ]]; then
		local body_restore_sch=$(SCHEDULE_BACKUP_RESTORE_NAME="$SCHEDULE_BACKUP_RESTORE_NAME" USER_ID="$USER_ID" USER_EMAIL="$USER_EMAIL" envsubst < "$TEMPLATE_DIR/schedule_backup_restore.json")
		if call_api_post_with_parsing "/management/restores" "$body_restore_sch" "$step_name" "SCHEDULE_BACKUP_RESTORE_NAME" "$SCHEDULE_BACKUP_RESTORE_NAME"; then
			local post_body="$LAST_RESPONSE_BODY"
			# restoreName 저장 및 상세 출력
			if command -v jq >/dev/null 2>&1 && echo "$post_body" | jq -e . >/dev/null 2>&1; then
				local restore_name_from_post=$(echo "$post_body" | jq -r '.data.restoreName // .data.name // empty' 2>/dev/null)
				if [[ -n "$restore_name_from_post" && "$restore_name_from_post" != "null" ]]; then
					export RESTORE_NAME="$restore_name_from_post"
				fi
			fi
			s6_print_restore_create_detail_from_body "$post_body"
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			stage6_ok=false
			fi
		fi
		fi

	echo ""
	if [[ "$stage6_ok" == true ]]; then
		((step_count++))
		step_name="6-3. [AT-VLA-S06-016] 스케줄 복원 수행 (get)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		sleep 5
		# /management/restores 목록에서 RESTORE_NAME 상태가 Completed가 될 때까지 폴링(최대 3회, 30초 간격)
		local max_retries=3
		local attempt=0
		local was_completed=false
		local last_code=""
		local last_body=""
		while :; do
			local g_resp=$(api_get_with_status "/management/restores" "$step_name")
			parse_api_response "$g_resp"
			local g_code="$API_PARSE_HTTP_CODE"
			local g_body="$API_PARSE_RESPONSE_BODY"
			last_code="$g_code"; last_body="$g_body"
			local matched_item=""
			if command -v jq >/dev/null 2>&1 && echo "$g_body" | jq -e . >/dev/null 2>&1; then
				matched_item=$(echo "$g_body" | jq -c --arg rn "$RESTORE_NAME" '.data[]? | select(.restoreName==$rn)')
			fi
			local g_status=""
			if [[ -n "$matched_item" ]]; then
				g_status=$(echo "$matched_item" | jq -r '.status // ""')
			fi
			local g_status_lower=$(echo "$g_status" | tr '[:upper:]' '[:lower:]')
			if [[ "$g_code" =~ ^(200|201|202)$ && -n "$g_status" && "$g_status_lower" == "completed" ]]; then
				echo "   ✅ 복원 수행 완료"
				s6_print_restore_list_item_detail "$matched_item"
				record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$g_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				echo "  🎉 $step_name 완료"
				was_completed=true
				break
			else
				if (( attempt < max_retries )); then
					((attempt++))
					echo "  ⏳ 현재 상태: \"${g_status:-Unknown}\" (재확인 ${attempt}/${max_retries} - 30초 대기)"
					sleep 30
					continue
				else
					break
				fi
			fi
		done
		if [[ "$was_completed" == true ]]; then
			:
		else
			local fail_msg="restore status: ${g_status:-Unknown}"
			record_failure "$step_name" "$last_code" "$last_body"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$last_code" "$fail_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			stage6_ok=false
		fi
	fi

	echo ""

	if [[ "$stage6_ok" == true ]]; then
		((step_count++))
		step_name="6-4. [AT-VLA-S06-017] 스케줄 복원 결과 리소스 확인 (get)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		local r_resp=$(api_get_with_status "/namespaces/$NAMESPACE/configmaps/$cm_name_inline" "$step_name")
		parse_api_response "$r_resp"
		local r_code="$API_PARSE_HTTP_CODE"
		local r_body="$API_PARSE_RESPONSE_BODY"
		local r_ok=$(echo "$r_body" | jq -r '.success // empty' 2>/dev/null)
		if [[ "$r_code" == "200" && "$r_ok" == "true" ]]; then
			s6_print_configmap_detail_from_body "$r_body"
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$r_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$r_code" "$r_body"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$r_code" "$r_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
			stage6_ok=false
		fi
	fi

	echo ""

	if [[ "$stage6_ok" == true ]]; then
		((success_stages++))
		echo " 🎉 6단계 완료: 스케줄 복원 수행 및 확인"
	else
		((failure_count++))
		echo " ❌ 6단계 실패: 스케줄 복원 수행 및 확인 실패"
		failed_stage_names+=("6단계: 스케줄 복원 수행 및 확인 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# =============================================================================
	# 시나리오 종료 및 요약
	# =============================================================================
	local total_stages=6
	local failure_stages=$((total_stages - success_stages))

	local scenario_duration=$(end_scenario_timer "$scenario_name")

	echo ""
	echo "=================================================="
	echo "✅ 생성된 리소스들:"
	echo "  - ConfigMap: $CONFIGMAP_NAME"
	echo "  - ConfigMap(schedule): $cm_name_inline"
	echo "  - Backup: $BACKUP_NAME"
	echo "  - Schedule Backup: $SCHEDULE_BACKUP_NAME"
	echo "  - Schedule Backup에 의해 생성된 Backup: $SCHEDULE_BACKUP_RESTORE_NAME"

	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$success_stages" "$failure_stages"

	local _success=0
	[[ $failure_stages -eq 0 ]] && _success=1

	if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
		if tc_report_write_final; then
			echo -e "\n ${CYAN}📊 TC 리포트 디렉터리: $TC_REPORT_RUN_DIR${NC}"
			echo -e "${CYAN}   · $(basename "$TC_REPORT_API_CSV") / $(basename "$TC_REPORT_POST_CSV") / $(basename "$TC_REPORT_FINAL_CSV")${NC} \n"
		fi
	fi
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}



