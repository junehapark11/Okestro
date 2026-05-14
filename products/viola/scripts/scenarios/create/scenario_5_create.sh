#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 5: VPA 기반 오토스케일링 검증
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# 템플릿 디렉토리 설정
TEMPLATE_DIR="$PROJECT_ROOT/templates/s5"

# -----------------------------------------------------------------------------
# 공통 함수: Deployment 확인 (GET)
# -----------------------------------------------------------------------------
check_deployment_exists_and_log() {
	local dep_name="$1"
	local step_name="$2"
	start_step_timer "$step_name"
	local dep_resp=$(api_get_with_status "/namespaces/$NAMESPACE/deployments/$dep_name" "$step_name")
	parse_api_response "$dep_resp"
	local dep_code="$API_PARSE_HTTP_CODE"
	local dep_body="$API_PARSE_RESPONSE_BODY"
	local dep_success=$(echo "$dep_body" | jq -r '.success // empty' 2>/dev/null)
	if [[ "$dep_code" == "200" && "$dep_success" == "true" ]]; then
		# 상세 출력 (이름/셀렉터) 및 데이터 존재 검증
		local dep_name_field=$(echo "$dep_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
		local dep_selector=$(echo "$dep_body" | jq -c '.data.data.spec.selector // .data.spec.selector // .result.data.spec.selector // empty' 2>/dev/null)
		if [[ -n "$dep_name_field" && "$dep_name_field" != "null" && -n "$dep_selector" && "$dep_selector" != "null" ]]; then
			echo "  * Deployment"
			echo "    🧩 Name        : ${dep_name_field}"
			echo "    🔎 Selector    : ${dep_selector}"
			echo "    ++++++++++++++++++++++++++++++++++"
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$dep_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
			return 0
		fi
	else
		record_failure "$step_name" "$dep_code" "$dep_body"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$dep_code" "$dep_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
		return 1
	fi
}

# -----------------------------------------------------------------------------
# 공통 함수: VPA 상세 출력 및 RecommendationProvided=True 여부 평가
# -----------------------------------------------------------------------------
print_vpa_details_and_check() {
	local vpa_body_json="$1"

	# 기본 정보
	local kind=$(echo "$vpa_body_json" | jq -r '.data.data.kind // .data.kind // "VerticalPodAutoscaler"' 2>/dev/null)
	local vpa_name=$(echo "$vpa_body_json" | jq -r '.data.data.metadata.name // .data.metadata.name // empty' 2>/dev/null)
	local vpa_ns=$(echo "$vpa_body_json" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // empty' 2>/dev/null)
	local update_mode=$(echo "$vpa_body_json" | jq -r '.data.data.spec.updatePolicy.updateMode // .data.spec.updatePolicy.updateMode // "-"' 2>/dev/null)

	echo "  🔎 VPA 정보"
	echo "  ++++++++++++++++++++++++++++++++++++++++"
	[[ -n "$kind" && "$kind" != "null" ]] && echo "  ✨ Kind        : $kind"
	[[ -n "$vpa_name" && "$vpa_name" != "null" ]] && echo "  🧩 Name        : $vpa_name"
	[[ -n "$vpa_ns" && "$vpa_ns" != "null" ]] && echo "  🗂 Namespace   : $vpa_ns"
	[[ -n "$update_mode" && "$update_mode" != "null" ]] && echo "  ⚙️ Update Mode : $update_mode"
	echo ""

	# Target 정보
	local target_kind=$(echo "$vpa_body_json" | jq -r '.data.data.spec.targetRef.kind // .data.spec.targetRef.kind // "-"' 2>/dev/null)
	local target_name=$(echo "$vpa_body_json" | jq -r '.data.data.spec.targetRef.name // .data.spec.targetRef.name // "-"' 2>/dev/null)
	echo "  🌟 VPA Target"
	echo "  ++++++++++++++++++++++++++++++++++++++++"
	echo "  Target Kind : ${target_kind}"
	echo "  Target Name : ${target_name}"
	echo ""

	# Recommendation 정보
	local rec_json=$(echo "$vpa_body_json" | jq -c '.data.data.status.recommendation.containerRecommendations[0] // .data.status.recommendation.containerRecommendations[0] // {}' 2>/dev/null)
	local lower_cpu=$(echo "$rec_json" | jq -r '.lowerBound.cpu // "-"' 2>/dev/null)
	local lower_mem=$(echo "$rec_json" | jq -r '.lowerBound.memory // "-"' 2>/dev/null)
	local target_cpu=$(echo "$rec_json" | jq -r '.target.cpu // "-"' 2>/dev/null)
	local target_mem=$(echo "$rec_json" | jq -r '.target.memory // "-"' 2>/dev/null)
	local upper_cpu=$(echo "$rec_json" | jq -r '.upperBound.cpu // "-"' 2>/dev/null)
	local upper_mem=$(echo "$rec_json" | jq -r '.upperBound.memory // "-"' 2>/dev/null)
	echo "  📊 VPA Recommendation"
	echo "  ++++++++++++++++++++++++++++++++++++++++"
	echo "  - Lower Bound: CPU=${lower_cpu}, MEM=${lower_mem}"
	echo "  - Target     : CPU=${target_cpu}, MEM=${target_mem}"
	echo "  - Upper Bound: CPU=${upper_cpu}, MEM=${upper_mem}"
	echo ""

	# 상태 조건: RecommendationProvided
	local cond_json=$(echo "$vpa_body_json" | jq -c '.data.data.status.conditions // .data.status.conditions // []' 2>/dev/null)
	local rec_type_status=$(echo "$cond_json" | jq -r '[ .[] | select(.type=="RecommendationProvided") ][0].status // ""' 2>/dev/null)
	echo "  📌 VPA 상태 조건"
	echo "  ++++++++++++++++++++++++++++++++++++++++"
	if [[ -n "$cond_json" && "$cond_json" != "null" ]]; then
		# RecommendationProvided만 요약 표시
		echo "  [1] Type: RecommendationProvided"
		echo "  [2] Status: ${rec_type_status:-"-"}"
		echo ""
	else
		echo "  (조건 정보 없음)"
		echo ""
	fi

	# PASS/FAIL 판단: RecommendationProvided == True
	if [[ "$rec_type_status" == "True" ]]; then
		return 0
	else
		return 1
	fi
}

# -----------------------------------------------------------------------------
# 공통 함수: Deployment 파드 확인 (Pods -> Running 확인)
# -----------------------------------------------------------------------------
check_deployment_pod_running_and_log() {
	local dep_name="$1"
	local step_name="$2"
	echo "  🔄 pod running을 위해 10초 대기합니다.."
	sleep 10
	start_step_timer "$step_name"
	local pods_list=$(api_get_with_status "/multi-cluster/pods" "$step_name")
	parse_api_response "$pods_list"
	local pods_code="$API_PARSE_HTTP_CODE"
	local pods_body="$API_PARSE_RESPONSE_BODY"
	local pods_success=$(echo "$pods_body" | jq -r '.success // empty' 2>/dev/null)
	if [[ "$pods_code" == "200" && "$pods_success" == "true" ]]; then
		local pod_json=$(echo "$pods_body" | jq -c --arg n "$dep_name" '.data[] | select((.owner[]? | tostring | contains($n)) or (.labels[]? | tostring | contains($n)) or (.labels.app? == $n or .metadata.labels.app? == $n))' 2>/dev/null | head -1)
		if [[ -n "$pod_json" ]]; then
			local p_name=$(echo "$pod_json" | jq -r '.name // .metadata.name // empty' 2>/dev/null)
			local p_ip=$(echo "$pod_json" | jq -r '.status.podIP // .podIP // .ip // "N/A"' 2>/dev/null)
			local p_node=$(echo "$pod_json" | jq -r '.nodeName // .spec.nodeName // .node // "N/A"' 2>/dev/null)
			local p_status=$(echo "$pod_json" | jq -r '.phase // .status // "Unknown"' 2>/dev/null)
			local p_app=$(echo "$pod_json" | jq -r '.labels.app // .metadata.labels.app // (try (.labels[]? | select(test("^app=.*")) | split("=")[1]) catch "") // "-"' 2>/dev/null | head -1)

			# 세부 정보 보강 필요 시 단건 GET
			if [[ "$p_ip" == "N/A" || -z "$p_ip" || "$p_app" == "-" || -z "$p_app" ]]; then
				local pod_detail=$(api_get_with_status "/namespaces/$NAMESPACE/pods/$p_name" "Pod 상세 조회")
				parse_api_response "$pod_detail"
				local pod_detail_body="$API_PARSE_RESPONSE_BODY"
				local ip_d=$(echo "$pod_detail_body" | jq -r '.data.data.status.podIP // .data.status.podIP // .value.status.podIP // empty' 2>/dev/null)
				local app_d=$(echo "$pod_detail_body" | jq -r '.data.data.metadata.labels.app // .data.metadata.labels.app // .value.metadata.labels.app // empty' 2>/dev/null)
				[[ -n "$ip_d" && "$ip_d" != "null" ]] && p_ip="$ip_d"
				[[ -n "$app_d" && "$app_d" != "null" ]] && p_app="$app_d"
			fi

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
			local p_status_l=$(echo "$p_status" | tr '[:upper:]' '[:lower:]')
			if [[ "$p_status_l" == "running" ]]; then
				record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pods_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				echo "  🎉 $step_name 완료"
				return 0
			else
				record_failure "$step_name" "$pods_code" "파드가 Running 아님 (status=$p_status)"
				record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pods_code" "파드가 Running 아님 (status=$p_status)" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				return 1
			fi
		else
			record_failure "$step_name" "$pods_code" "파드 미발견"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pods_code" "파드 미발견" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			return 1
		fi
	else
		record_failure "$step_name" "$pods_code" "Pods 목록 조회 실패"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pods_code" "Pods 목록 조회 실패" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		return 1
	fi
}

# =============================================================================
# 시나리오 5: VPA 기반 오토스케일링 검증
# =============================================================================

scenario_5_vpa_autoscaling_create() {
	local scenario_name="5. VPA 기반 오토스케일링 검증"
	start_scenario_common "$scenario_name" "scenario_5_create" "create"
	start_create_scenario_resources "$scenario_name" "bqa-s5"

	if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
		tc_report_init scenario_5
		{
			echo "export VIOLA_TC_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
			echo "export VIOLA_S5_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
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
	# 컨테이너/이미지
	export CONTAINER_NAME="$CONTAINER_NAME"
	export IMAGE_NAME="$IMAGE_A"

	# 리소스 이름 (Deployment 3종 + VPA 3종)
	export DEPLOYMENT_AUTO_NAME="$resource_prefix-vpa-deploy-auto"
	export DEPLOYMENT_INITIAL_NAME="$resource_prefix-vpa-deploy-initial"
	export DEPLOYMENT_OFF_NAME="$resource_prefix-vpa-deploy-off"

	export VPA_AUTO_NAME="$resource_prefix-vpa-auto"
	export VPA_INITIAL_NAME="$resource_prefix-vpa-initial"
	export VPA_OFF_NAME="$resource_prefix-vpa-off"

	# =============================================================================
	# 1. VPA 대상 Deployment 3종 생성 및 확인
	# =============================================================================
	local dep_auto_ok=false
	local dep_initial_ok=false
	local dep_off_ok=false

	# $6–$8: s5_auto_mat.tsv 의 AT 접미사 3자리 (001, 011, …)
	create_and_check_deployment() {
		local dep_name="$1"
		local dep_template="$2"
		local order="$3"
		local mode_label="$4"
		local banner_msg="$5"
		local at_post="${6:-000}"
		local at_get="${7:-000}"
		local at_pod="${8:-000}"

		if [[ -n "$banner_msg" ]]; then
			echo "📋 $banner_msg"
			echo ""
		fi

	((step_count++))
	local step_name="${order}-1. [AT-VLA-S05-${at_post}] vpa ${mode_label} mode target - ${dep_name} deployment (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local body_dep=$(envsubst < "$TEMPLATE_DIR/$dep_template")
	local post_dep_endpoint="/namespaces/$NAMESPACE/deployments"
	local mode_label_upper=$(echo "$mode_label" | tr '[:lower:]' '[:upper:]')
	if call_api_post_with_parsing "$post_dep_endpoint" "$body_dep" "$step_name" "DEPLOYMENT_${mode_label_upper}_NAME" "$dep_name"; then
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
		step_name="${order}-2. [AT-VLA-S05-${at_get}] vpa ${mode_label} mode target - ${dep_name} (get)"
		echo "📋 $step_name"
		if ! check_deployment_exists_and_log "$dep_name" "$step_name"; then
			return 1
		fi

		echo ""

		((step_count++))
		step_name="${order}-3. [AT-VLA-S05-${at_pod}] vpa ${mode_label} mode target - ${dep_name} pod 확인 (get)"
		echo "📋 $step_name"
		if ! check_deployment_pod_running_and_log "$dep_name" "$step_name"; then
			return 1
		fi

		# 세 서브 단계 모두 통과했으므로 단계 성공
		return 0
	}

	echo ""

	# Auto
	if create_and_check_deployment "$DEPLOYMENT_AUTO_NAME" "deployment_auto.json" "1" "auto" "1.(INT-VLA-056) vpa mode 설정 - auto ) Deployment 생성" "001" "002" "003" ; then
		dep_auto_ok=true
		((success_stages++))
		echo ""
		echo " 🎉 1단계 완료: vpa auto mode target - $DEPLOYMENT_AUTO_NAME 생성 성공!"
	else
		((failure_count++))
		echo ""
		echo " ❌ 1단계 실패: vpa auto mode target - $DEPLOYMENT_AUTO_NAME 생성 또는 확인 실패"
		failed_stage_names+=("1단계 (deploy-auto) -  deploy or pod post/get 중 실패")
	fi
	echo ""
	echo "--------------------------------------------------"
	echo ""
	# Initial
	if create_and_check_deployment "$DEPLOYMENT_INITIAL_NAME" "deployment_initial.json" "2" "initial" "2.(INT-VLA-067) vpa mode 설정 - initial인 vpa와 연결될 deployment 생성" "011" "012" "013" ; then
		dep_initial_ok=true
		((success_stages++))
		echo ""
		echo " 🎉 2단계 완료: vpa initial mode target - $DEPLOYMENT_INITIAL_NAME 생성 성공!"
	else
		((failure_count++))
		echo ""
		echo " ❌ 2단계 실패: vpa initial mode target - $DEPLOYMENT_INITIAL_NAME 생성 또는 확인 실패"
		failed_stage_names+=("2단계 (deploy-initial) - deploy or pod post/get 중 실패")
	fi
	echo ""
	echo "--------------------------------------------------"
	echo ""
	# Off
	if create_and_check_deployment "$DEPLOYMENT_OFF_NAME" "deployment_off.json" "3" "off" "3.(INT-VLA-072) vpa mode 설정 - Off인 vpa와 연결될 deployment 생성" "019" "020" "021" ; then
		dep_off_ok=true
		((success_stages++))
		echo ""
		echo " 🎉 3단계 완료: vpa off mode target - $DEPLOYMENT_OFF_NAME 생성 성공!"
	else
		((failure_count++))
		echo ""
		echo " ❌ 3단계 실패: vpa off mode target - $DEPLOYMENT_OFF_NAME 생성 또는 확인 실패"
		failed_stage_names+=("3단계 (deploy-off) - deploy or pod post/get 중 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# =============================================================================
	# 4~6. VPA 3종 생성 및 확인 (Auto, Initial, Off)
	# =============================================================================
	# $5–$6: s5_auto_mat.tsv AT 접미사 (004, 009, …)
	create_and_check_vpa() {
		local vpa_name="$1"
		local vpa_template="$2"
		local order="$3"
		local mode_label="$4"
		local at_post="${5:-000}"
		local at_get="${6:-000}"

		local vpa_post_ok=false
		local vpa_get_ok=false

	((step_count++))
	local step_name="${order}-1. [AT-VLA-S05-${at_post}] VPA(${mode_label}) 생성 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local body_vpa=$(envsubst < "$TEMPLATE_DIR/$vpa_template")
	local post_vpa_endpoint="/namespaces/$NAMESPACE/verticalpodautoscalers"
	local mode_label_upper=$(echo "$mode_label" | tr '[:lower:]' '[:upper:]')
	if call_api_post_with_parsing "$post_vpa_endpoint" "$body_vpa" "$step_name" "VPA_${mode_label_upper}_NAME" "$vpa_name"; then
			vpa_post_ok=true
			record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  🎉 $step_name 완료"
		else
			record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
		fi

		echo ""
		echo "  🔄 VPA 활성화를 위해 60초 대기합니다.."
		sleep 60

		((step_count++))
		step_name="${order}-2. [AT-VLA-S05-${at_get}] VPA(${mode_label}) 확인 (get)"
		echo "📋 $step_name"
		start_step_timer "$step_name"
		local vpa_resp=$(api_get_with_status "/namespaces/$NAMESPACE/verticalpodautoscalers/$vpa_name" "$step_name")
		parse_api_response "$vpa_resp"
		local vpa_code="$API_PARSE_HTTP_CODE"
		local vpa_body="$API_PARSE_RESPONSE_BODY"
		local vpa_success=$(echo "$vpa_body" | jq -r '.success // empty' 2>/dev/null)
		if [[ "$vpa_success" == "true" ]]; then
			# 상세 출력 및 RecommendationProvided=True 평가
			print_vpa_details_and_check "$vpa_body"
			local rec_ok=$?
			if [[ $rec_ok -eq 0 ]]; then
				vpa_get_ok=true
				record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$vpa_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				echo "  🎉 $step_name 완료"
			else
				record_failure "$step_name" "$vpa_code" "RecommendationProvided가 True가 아님"
				record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$vpa_code" "RecommendationProvided가 True가 아님" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				echo "  ❌ $step_name 실패 (RecommendationProvided != True)"
			fi
		else
			record_failure "$step_name" "$vpa_code" "$vpa_body"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$vpa_code" "$vpa_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
		fi

		# 단계 그룹 결과
		echo ""
		if [[ "$vpa_post_ok" == true && "$vpa_get_ok" == true ]]; then
			echo " 🎉 ${order}단계 완료: VPA(${mode_label}) 생성 성공!"
			((success_stages++))
		else
			echo " ❌ ${order}단계 실패: VPA(${mode_label}) 생성 또는 확인 실패"
			((failure_count++))
			failed_stage_names+=("${order}단계 (vpa-${mode_label}) - vpa post/get 중 실패")
		fi

		echo ""
		echo "--------------------------------------------------"
		echo ""
	}

	local step_name="4.(INT-VLA-057) vpa mode 설정 - auto ) AutoScaling VPA 리소스 생성"
	echo "📋 $step_name"
	echo ""
	create_and_check_vpa "$VPA_AUTO_NAME" "vpa_auto.json" "4" "auto" "004" "005"

	local step_name="5.(INT-VLA-066) vpa mode 설정 - initial"
	echo "📋 $step_name"
	echo ""
	create_and_check_vpa "$VPA_INITIAL_NAME" "vpa_initial.json" "5" "initial" "009" "010"

	local step_name="6.(INT-VLA-071) vpa mode 설정 - Off"
	echo "📋 $step_name"
	echo ""
	create_and_check_vpa "$VPA_OFF_NAME" "vpa_off.json" "6" "off" "017" "018"

	# =============================================================================
	# 시나리오 종료 및 요약 (상위 단계 기준 성공/실패 집계)
	# =============================================================================
	local total_stages=6
	# success_stages는 단계 성공 시점에 누적됨
	# 실패 단계 수는 다른 스크립트들과 동일하게 failure_count를 사용
	local failure_stages=$failure_count

	local scenario_duration=$(end_scenario_timer "$scenario_name")

	echo ""
	echo "=================================================="
	echo "✅ 생성된 리소스들:"
	echo "  - Deployments"
	echo "    · $DEPLOYMENT_AUTO_NAME"
	echo "    · $DEPLOYMENT_INITIAL_NAME"
	echo "    · $DEPLOYMENT_OFF_NAME"
	echo "  - VPAs"
	echo "    · $VPA_AUTO_NAME"
	echo "    · $VPA_INITIAL_NAME"
	echo "    · $VPA_OFF_NAME"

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



