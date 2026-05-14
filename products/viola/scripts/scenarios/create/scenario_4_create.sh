#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 4: HPA 오토스케일링 + CriticalPoint 자동화
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# 템플릿 디렉토리 설정
TEMPLATE_DIR="$PROJECT_ROOT/templates/s4"

# =============================================================================
# 시나리오 4: HPA 기반 오토스케일링 검증
# =============================================================================

scenario_4_autoscaling_create() {
	local scenario_name="4. HPA 기반 오토스케일링 검증"
	start_scenario_common "$scenario_name" "scenario_4_create" "create"
	start_create_scenario_resources "$scenario_name" "bqa-s4"

	if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
		tc_report_init scenario_4
		{
			echo "export VIOLA_TC_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
			echo "export VIOLA_S4_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
			echo "export TC_REPORT_RUN_DIR=\"$TC_REPORT_RUN_DIR\""
			echo "export VIOLA_TC_REPORT_ENVIRONMENT=$(printf '%q' "${TC_REPORT_ENVIRONMENT:-내부망}")"
		} >>"$PROJECT_ROOT/config/ids/ids.env"
	fi

	# =============================================================================
	# 공통 변수 설정
	# =============================================================================
	export NAMESPACE="$NAMESPACE"

	# 컨테이너/이미지
	export CONTAINER_NAME="$CONTAINER_NAME"
	export IMAGE_NAME="$IMAGE_A"

	# 사용자 정보 (criticalpoints용) 
	export USER_ID="$USER_ID"
	export USER_EMAIL="$USER_EMAIL"

	# 리소스 이름 (Deployment와 HPA는 동일 이름 사용)
	export HPA_NAME="$resource_prefix-autoscale"
	export DEPLOYMENT_NAME="$resource_prefix-hpa-deploy"
	export CRITICAL_POINT_NAME="$resource_prefix-critical"

	# =============================================================================
	# 1. CriticalPoint 생성 및 확인
	# =============================================================================
	local cp_post_success=false
	local cp_get_success=false

    local step_name="1.(INT-VLA-045) 임계치 설정"
    echo "📋 $step_name"
	echo ""

	# 1-1. CriticalPoint 생성 (post)
	((step_count++))
	local step_name="1-1. [AT-VLA-S04-001] CriticalPoint 생성 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local body_cp=$(envsubst < "$TEMPLATE_DIR/criticalpoints.json")
	local post_cp_endpoint="/namespaces/$NAMESPACE/criticalpoints"
	if call_api_post_with_parsing "$post_cp_endpoint" "$body_cp" "$step_name" "CRITICAL_POINT" "$CRITICAL_POINT_NAME"; then
		cp_post_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	echo ""

	# 1-2. CriticalPoint 확인 (get)
	((step_count++))
	step_name="1-2. [AT-VLA-S04-002] CriticalPoint 확인 (get)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local cp_resp=$(api_get_with_status "/namespaces/$NAMESPACE/criticalpoints/$CRITICAL_POINT_NAME" "$step_name")
	parse_api_response "$cp_resp"
	local cp_code="$API_PARSE_HTTP_CODE"
	local cp_body="$API_PARSE_RESPONSE_BODY"
	local cp_success=$(echo "$cp_body" | jq -r '.success // empty' 2>/dev/null)
	if [[ "$cp_success" == "true" ]]; then
		cp_get_success=true
		# 응답 본문에서 필요한 필드 추출
		local ns=$(echo "$cp_body" | jq -r '.data.data.namespace // .data.namespace // empty' 2>/dev/null)
		local rname=$(echo "$cp_body" | jq -r '.data.data.ruleName // .data.ruleName // empty' 2>/dev/null)
		local rtype=$(echo "$cp_body" | jq -r '.data.data.type // .data.type // empty' 2>/dev/null)
		local inequality=$(echo "$cp_body" | jq -r '.data.data.inequality // .data.inequality // empty' 2>/dev/null)
		local threshold=$(echo "$cp_body" | jq -r '.data.data.thresholdValue // .data.thresholdValue // empty' 2>/dev/null)

		local ns_disp="$ns"; [[ -z "$ns_disp" || "$ns_disp" == "null" ]] && ns_disp="$NAMESPACE"
		local rname_disp="$rname"; [[ -z "$rname_disp" || "$rname_disp" == "null" ]] && rname_disp="$CRITICAL_POINT_NAME"

		# 이미지와 동일한 출력 포맷
		echo "    >> Namespace: ${ns_disp}에 임계치: ${rname_disp} 생성 성공"
		[[ -n "$rtype" && "$rtype" != "null" ]] && echo "    >> 리소스유형 : ${rtype}"
		[[ -n "$inequality" && "$inequality" != "null" ]] && echo "    >> 최대값: ${inequality}"
		[[ -n "$threshold" && "$threshold" != "null" ]] && echo "    >> 임계치 : ${threshold}"

		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$cp_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$cp_code" "$cp_body"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$cp_code" "$cp_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	# 1단계 그룹 최종 판정 및 요약 출력
	echo ""
	if [[ "$cp_post_success" == true && "$cp_get_success" == true ]]; then
		echo " 🎉 1단계 완료: CriticalPoint 생성 성공!"
	else
		echo " ❌ 1단계 실패: CriticalPoint 생성 중 하나 이상 실패"
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# =============================================================================
	# 2. Deployment 생성 및 확인
	# =============================================================================
	local dep_post_success=false
	local dep_get_success=false
	local pods_ok=false

    local step_name="2.(INT-VLA-047) Deployment 대상 생성"
    echo "📋 $step_name"
	echo ""

	# 2-1. Deployment 생성 (post)
	((step_count++))
	step_name="2-1. [AT-VLA-S04-005] Deployment 생성 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local body_deploy=$(envsubst < "$TEMPLATE_DIR/deployment1.json")
	local post_dep_endpoint="/namespaces/$NAMESPACE/deployments"
	if call_api_post_with_parsing "$post_dep_endpoint" "$body_deploy" "$step_name" "DEPLOYMENT" "$DEPLOYMENT_NAME"; then
		dep_post_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	echo ""

	# 2-2. Deployment 확인 (get)
	((step_count++))
	step_name="2-2. [AT-VLA-S04-006] Deployment 확인 (get)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local dep_resp=$(api_get_with_status "/namespaces/$NAMESPACE/deployments/$DEPLOYMENT_NAME" "$step_name")
	parse_api_response "$dep_resp"
	local dep_code="$API_PARSE_HTTP_CODE"
	local dep_body="$API_PARSE_RESPONSE_BODY"
	local dep_success=$(echo "$dep_body" | jq -r '.success // empty' 2>/dev/null)
	if [[ "$dep_success" == "true" ]]; then
		dep_get_success=true
		# 이미지와 유사한 포맷으로 상세 출력
		local dep_name=$(echo "$dep_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
		local dep_selector=$(echo "$dep_body" | jq -c '.data.data.spec.selector // .data.spec.selector // .result.data.spec.selector // empty' 2>/dev/null)
		echo "  * Deployment #1"
		echo "    🧩 Name        : ${dep_name:-$DEPLOYMENT_NAME}"
		echo "    🔎 Selector    : ${dep_selector:-{}}"
		echo "    ++++++++++++++++++++++++++++++++++"
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$dep_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$dep_code" "$dep_body"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$dep_code" "$dep_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	echo ""

	# 2-3. Deployment 파드 확인 (get)
	((step_count++))
	step_name="2-3. [AT-VLA-S04-007] Deployment 파드 확인 (get)"
	echo "📋 $step_name"
	echo "  🔄 pod running을 위해 10초 대기합니다.."
	sleep 10
	start_step_timer "$step_name"

	local pods_list=$(api_get_with_status "/multi-cluster/pods" "$step_name")
	parse_api_response "$pods_list"
	local pods_code="$API_PARSE_HTTP_CODE"
	local pods_body="$API_PARSE_RESPONSE_BODY"
	local pods_success=$(echo "$pods_body" | jq -r '.success // empty' 2>/dev/null)

	if [[ "$pods_success" == "true" ]]; then
		local pods_json=$(echo "$pods_body" | jq -r '.data // empty' 2>/dev/null)
		local pod_json=$(echo "$pods_json" | jq -c --arg n "$DEPLOYMENT_NAME" '.[] | select((.owner[]? | tostring | contains($n)) or (.labels[]? | tostring | contains($n)) or (.labels.app? == $n or .metadata.labels.app? == $n or .labels.app? == "autoscale"))' 2>/dev/null | head -1)
		if [[ -n "$pod_json" ]]; then
			# 인라인 Pod 출력 (공통 함수 없이)
			local p_name=$(echo "$pod_json" | jq -r '.name // .metadata.name // empty' 2>/dev/null)
			local p_ip=$(echo "$pod_json" | jq -r '.status.podIP // .podIP // .ip // "N/A"' 2>/dev/null)
			local p_node=$(echo "$pod_json" | jq -r '.nodeName // .spec.nodeName // .node // "N/A"' 2>/dev/null)
			local p_status=$(echo "$pod_json" | jq -r '.phase // .status // "Unknown"' 2>/dev/null)
			local p_app=$(echo "$pod_json" | jq -r '.labels.app // .metadata.labels.app // (try (.labels[]? | select(test("^app=.*")) | split("=")[1]) catch "") // "-"' 2>/dev/null | head -1)

			# 세부 정보 보강 필요 시 단건 GET
			if [[ "$p_ip" == "N/A" || -z "$p_ip" || "$p_ip" == "null" || "$p_app" == "-" || -z "$p_app" || "$p_app" == "null" ]]; then
				local pod_detail=$(api_get_with_status "/namespaces/$NAMESPACE/pods/$p_name" "Pod 상세 조회")
				parse_api_response "$pod_detail"
				local pod_detail_body="$API_PARSE_RESPONSE_BODY"
				local ip_d=$(echo "$pod_detail_body" | jq -r '.data.data.status.podIP // .data.status.podIP // .value.status.podIP // empty' 2>/dev/null)
				local app_d=$(echo "$pod_detail_body" | jq -r '.data.data.metadata.labels.app // .data.metadata.labels.app // .value.metadata.labels.app // empty' 2>/dev/null)
				[[ -n "$ip_d" && "$ip_d" != "null" ]] && p_ip="$ip_d"
				[[ -n "$app_d" && "$app_d" != "null" ]] && p_app="$app_d"
			fi

			# 상태 판정 (대소문자 무시)
			local p_status_l=$(echo "$p_status" | tr '[:upper:]' '[:lower:]')
			local ready_disp="❌ NotReady"; [[ "$p_status_l" == "running" ]] && ready_disp="✅ Ready"
			echo "  * Pod"
			echo "    🧩 Name        : ${p_name:-N/A}"
			echo "    🌐 Pod IP      : ${p_ip:-N/A}"
			echo "    🔖 Label(app)  : ${p_app:--}"
			echo "    🖥️ Node        : ${p_node:-N/A}"
			echo "    🧭 상태        : ${p_status:-Unknown}"
			echo "    💡 준비 여부   : ${ready_disp}"
			echo "    ++++++++++++++++++++++++++++++++++"
			export LAST_POD_STATUS="$p_status"

			if [[ "$p_status_l" == "running" ]]; then
				pods_ok=true
				record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pods_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				echo "  🎉 $step_name 완료"
			else
				((failure_count++))
				record_failure "$step_name" "$pods_code" "Deployment 파드가 Running 아님 (status=$p_status)"
				record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pods_code" "Deployment 파드가 Running 아님 (status=$p_status)" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				echo "  ❌ $step_name 실패"
			fi
		else
			((failure_count++))
			record_failure "$step_name" "$pods_code" "Deployment 파드 미발견"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pods_code" "Deployment 파드 미발견" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
		fi
	else
		((failure_count++))
		local pods_head=$(echo "$pods_body" | head -c 300)
		record_failure "$step_name" "$pods_code" "$pods_head"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pods_code" "$pods_head" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	# 2단계 그룹 최종 판정 및 요약 출력
	echo ""
	if [[ "$dep_post_success" == true && "$dep_get_success" == true && "$pods_ok" == true ]]; then
		echo " 🎉 2단계 완료: Deployment 생성 성공!"
	else
		echo " ❌ 2단계 실패: Deployment 생성 또는 확인 실패"
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# =============================================================================
	# 3. HPA 생성 및 확인
	# =============================================================================
	local hpa_post_success=false
	local hpa_get_success=false

    local step_name="3.(INT-VLA-046) AutoScaling HPA 리소스 생성"
    echo "📋 $step_name"
	echo ""

	# 3-1. HPA 생성 (post)
	((step_count++))
	step_name="3-1. [AT-VLA-S04-003] HPA 생성 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local body_hpa=$(envsubst < "$TEMPLATE_DIR/hpa.json")
	local post_hpa_endpoint="/namespaces/$NAMESPACE/horizontalpodautoscalers"
	if call_api_post_with_parsing "$post_hpa_endpoint" "$body_hpa" "$step_name" "HPA" "$HPA_NAME"; then
		hpa_post_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	echo ""

	# 3-2. HPA 확인 (get)
	((step_count++))
	step_name="3-2. [AT-VLA-S04-004] HPA 확인 (get)"
	echo "📋 $step_name"
	echo "  🔄 HPA 생성 후 HPA 활성화를 위해 2분 대기합니다.."
	sleep 120
	start_step_timer "$step_name"
	local hpa_resp=$(api_get_with_status "/namespaces/$NAMESPACE/horizontalpodautoscalers/$HPA_NAME" "$step_name")
	parse_api_response "$hpa_resp"
	local hpa_code="$API_PARSE_HTTP_CODE"
	local hpa_body="$API_PARSE_RESPONSE_BODY"
	local hpa_success=$(echo "$hpa_body" | jq -r '.success // empty' 2>/dev/null)
	if [[ "$hpa_success" == "true" ]]; then
		# 인라인 HPA 출력 (공통 함수 없이) - 상세/메트릭/조건
		local hpa_name=$(echo "$hpa_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
		local hpa_ns=$(echo "$hpa_body" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // .result.data.metadata.namespace // empty' 2>/dev/null)
		local minReplicas=$(echo "$hpa_body" | jq -r '.data.data.spec.minReplicas // .data.spec.minReplicas // 1' 2>/dev/null)
		local maxReplicas=$(echo "$hpa_body" | jq -r '.data.data.spec.maxReplicas // .data.spec.maxReplicas // 10' 2>/dev/null)
		local targetName=$(echo "$hpa_body" | jq -r '.data.data.spec.scaleTargetRef.name // .data.spec.scaleTargetRef.name // empty' 2>/dev/null)
		local desiredReplicas=$(echo "$hpa_body" | jq -r '.data.data.status.desiredReplicas // .data.status.desiredReplicas // 1' 2>/dev/null)
		local currentReplicas=$(echo "$hpa_body" | jq -r '.data.data.status.currentReplicas // .data.status.currentReplicas // 1' 2>/dev/null)

        echo "" 
		echo "  🔎 HPA 상세 정보"
		echo "  ++++++++++++++++++++++++++++++++++++++++"
		[[ -n "$hpa_name" ]] && echo "  ✨ 이름         : $hpa_name"
		[[ -n "$hpa_ns" ]] && echo "  🗂 네임스페이스 : $hpa_ns"
		[[ -n "$targetName" ]] && echo "  🎯 타겟 리소스 : $targetName"
		echo "  📊 최소/최대 파드 수 : ${minReplicas:-1} / ${maxReplicas:-10}"
		echo "  👥 현재/요청된 파드 수 : ${currentReplicas:-1} / ${desiredReplicas:-1}"
		echo ""

		# Metrics 정보
		echo "  [Metrics 정보]"
		local spec_metrics=$(echo "$hpa_body" | jq -c '.data.data.spec.metrics // .data.spec.metrics // .result.data.spec.metrics // []' 2>/dev/null)
		local current_metrics=$(echo "$hpa_body" | jq -c '.data.data.status.currentMetrics // .data.status.currentMetrics // []' 2>/dev/null)
		if [[ -n "$spec_metrics" && "$spec_metrics" != "null" ]]; then
			# 각 리소스 메트릭(cpu/memory) 대상/현재 사용량 출력
			echo "$spec_metrics" | jq -c '.[]' | while read -r m; do
				local m_name=$(echo "$m" | jq -r '.resource.name // empty')
				local m_target=$(echo "$m" | jq -r '.resource.target.averageUtilization // .resource.target.averageValue // empty')
				local cur_val=$(echo "$current_metrics" | jq -r --arg n "$m_name" '[ .[] | select(.resource.name==$n) | (.resource.current.averageUtilization // .resource.current.averageValue // empty) ][0] // "undefined"')
				[[ -n "$m_name" && "$m_name" != "null" ]] && echo "  · 자원: $m_name"
				[[ -n "$m_target" && "$m_target" != "null" ]] && echo "  ""..""  목표 평균 사용량: ${m_target}%"
				[[ -n "$cur_val" && "$cur_val" != "null" ]] && echo "  ""..""  현재 평균 사용량: ${cur_val}%"
			done
		fi
		echo ""

		# HPA 상태 조건
		echo "  [HPA 상태 조건]"
		echo "  ++++++++++++++++++++++++++++++++++++++++"
		local conditions=$(echo "$hpa_body" | jq -c '.data.data.status.conditions // .data.status.conditions // []' 2>/dev/null)
		if [[ -n "$conditions" && "$conditions" != "null" ]]; then
			echo "$conditions" | jq -c '.[]' | while read -r c; do
				local c_type=$(echo "$c" | jq -r '.type // empty')
				local c_status=$(echo "$c" | jq -r '.status // empty')
				local c_time=$(echo "$c" | jq -r '.lastTransitionTime // .lastUpdateTime // "undefined"' 2>/dev/null)
				local c_reason=$(echo "$c" | jq -r '.reason // "-"')
				local c_msg=$(echo "$c" | jq -r '.message // "-"')
				[[ -n "$c_type" ]] && echo "  ▪ 유형   : $c_type"
				[[ -n "$c_status" ]] && echo "  ✚ 상태   : $c_status"
				echo "  ⏱ 업데이트 일시 : $c_time"
				echo "  💡 이유   : $c_reason"
				echo "  📝 메시지 : $c_msg"
				echo "  ++++++++++++++++++++++++++++++++++++++++"
			done
		fi

		# 조건 평가: AbleToScale=True AND ScalingActive=True 일 때만 PASS
		local able_status=$(echo "$conditions" | jq -r '[ .[] | select(.type=="AbleToScale") ][0].status // ""')
		local active_status=$(echo "$conditions" | jq -r '[ .[] | select(.type=="ScalingActive") ][0].status // ""')
		if [[ "$able_status" == "True" && "$active_status" == "True" ]]; then
			hpa_get_success=true
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$hpa_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			((failure_count++))
			local cond_msg="AbleToScale=${able_status:-undefined}, ScalingActive=${active_status:-undefined}"
			record_failure "$step_name" "$hpa_code" "$cond_msg"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$hpa_code" "$cond_msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
		fi
	else
		((failure_count++))
		record_failure "$step_name" "$hpa_code" "$hpa_body"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$hpa_code" "$hpa_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	# 3단계 그룹 최종 판정 및 요약 출력
	echo ""
	if [[ "$hpa_post_success" == true && "$hpa_get_success" == true ]]; then
		echo " 🎉 3단계 완료: HPA 생성 성공!"
	else
		echo " ❌ 3단계 실패: HPA 생성 중 하나 이상 실패"
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# =============================================================================
	# 시나리오 종료 및 요약
	# =============================================================================
	local total_stages=3
	local success_stages=0
	[[ "$cp_post_success" == true && "$cp_get_success" == true ]] && ((success_stages++))
	[[ "$hpa_post_success" == true && "$hpa_get_success" == true ]] && ((success_stages++))
	[[ "$dep_post_success" == true && "$dep_get_success" == true && "$pods_ok" == true ]] && ((success_stages++))
	local failure_stages=$((total_stages - success_stages))

	local scenario_duration=$(end_scenario_timer "$scenario_name")

	echo ""
	echo "=================================================="
	echo "✅ 생성된 리소스들:"
	echo " * Deployment: $DEPLOYMENT_NAME"
	echo " * HPA: $HPA_NAME"
	echo " * CriticalPoint: $CRITICAL_POINT_NAME"

	print_scenario_result "$scenario_name" "$scenario_duration" "$total_stages" "$success_stages" "$failure_stages"

	local _success=0
	[[ $failure_count -eq 0 ]] && _success=1

	if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
		if tc_report_write_final; then
			echo -e "\n ${CYAN}📊 TC 리포트 디렉터리: $TC_REPORT_RUN_DIR${NC}"
			echo -e "${CYAN}   · $(basename "$TC_REPORT_API_CSV") / $(basename "$TC_REPORT_POST_CSV") / $(basename "$TC_REPORT_FINAL_CSV")${NC} \n"
		fi
	fi
	finish_scenario_with_logging "$scenario_name" "$_success" 0
}