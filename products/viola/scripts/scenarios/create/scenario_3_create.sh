#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 3: 네트워킹 및 서비스 자동화 (Deployment/Service/Secret/Ingress/NetworkPolicy)
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# 템플릿 디렉토리 설정
TEMPLATE_DIR="$PROJECT_ROOT/templates/s3"

# =============================================================================
# 공통 출력 함수
# =============================================================================
## 로컬 출력 유틸 (Deployment/Service/Pod)
print_deployment_details_from_body() {
	local response_body="$1"
	local index_label="$2"
	local dep_name=$(echo "$response_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
	local dep_selector=$(echo "$response_body" | jq -c '.data.data.spec.selector // .data.spec.selector // .result.data.spec.selector // empty' 2>/dev/null)
	echo "  * Deployment #${index_label}"
	echo "    🧩 Name        : ${dep_name:-N/A}"
	if [[ -n "$dep_selector" && "$dep_selector" != "null" ]]; then
		echo "    🔎 Selector    : $dep_selector"
	fi
	echo "    ++++++++++++++++++++++++++++++++++"
}

print_service_details_from_body() {
	local response_body="$1"
	local index_label="$2"
	local svc_name=$(echo "$response_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
	local svc_type=$(echo "$response_body" | jq -r '.data.data.spec.type // .data.spec.type // "N/A"' 2>/dev/null)
	local svc_clusterip=$(echo "$response_body" | jq -r '.data.data.spec.clusterIP // .data.spec.clusterIP // "N/A"' 2>/dev/null)
	echo "  * Service #${index_label}"
	echo "    🧩 Name        : ${svc_name:-N/A}"
	echo "    🧭 Type        : ${svc_type}"
	echo "    🌐 ClusterIP   : ${svc_clusterip}"
	echo "$response_body" | jq -r '(.data.data.spec.ports // .data.spec.ports // []) | to_entries[] | "    🔌 Port #\(.key+1): \(.value.port // \"-\") , NodePort: \(.value.nodePort // \"-\") , TargetPort: \(.value.targetPort // \"-\")"' 2>/dev/null
	local svc_selector=$(echo "$response_body" | jq -c '.data.data.spec.selector // .data.spec.selector // {}' 2>/dev/null)
	echo "    🏷️ Pod Selector :  ${svc_selector}"
	echo "    ++++++++++++++++++++++++++++++++++"
}

print_pod_details_simple() {
	local name="$1"
	local ip="$2"
	local app_label="$3"
	local node="$4"
	local status="$5"
	local ready_disp="❌ NotReady"
	if [[ "$status" == "Running" ]]; then
		ready_disp="✅ Ready"
	fi
	echo "  * Pod"
	echo "    🧩 Name        : ${name:-N/A}"
	echo "    🌐 Pod IP      : ${ip:-N/A}"
	echo "    🔖 Label(app)  : ${app_label:--}"
	echo "    🖥️ Node        : ${node:-N/A}"
	echo "    🧭 상태        : ${status:-Unknown}"
	echo "    💡 준비 여부   : ${ready_disp}"
	echo "    ++++++++++++++++++++++++++++++++++"
}

# Pod JSON을 받아 IP/Label 보강 후 출력하고, 상태를 LAST_POD_STATUS에 기록
print_pod_details_with_enrichment() {
	local pod_json="$1"
	local name=$(echo "$pod_json" | jq -r '.name // empty' 2>/dev/null)
	local ip=$(echo "$pod_json" | jq -r '.status.podIP // .podIP // .ip // "N/A"' 2>/dev/null)
	local node=$(echo "$pod_json" | jq -r '.nodeName // .spec.nodeName // .node // "N/A"' 2>/dev/null)
	local status=$(echo "$pod_json" | jq -r '.phase // .status // "Unknown"' 2>/dev/null)
	local app_label=$(echo "$pod_json" | jq -r '.labels.app // .metadata.labels.app // (try (.labels[]? | select(test("^app=.*")) | split("=")[1]) catch "") // "-"' 2>/dev/null | head -1)

	if [[ "$ip" == "N/A" || -z "$ip" || "$ip" == "null" || "$app_label" == "-" || -z "$app_label" || "$app_label" == "null" ]]; then
		local pod_detail=$(api_get_with_status "/namespaces/$NAMESPACE/pods/$name" "Pod 상세 조회")
		parse_api_response "$pod_detail"
		local pod_detail_body="$API_PARSE_RESPONSE_BODY"
		local ip_d=$(echo "$pod_detail_body" | jq -r '.data.data.status.podIP // .data.status.podIP // .value.status.podIP // empty' 2>/dev/null)
		local app_d=$(echo "$pod_detail_body" | jq -r '.data.data.metadata.labels.app // .data.metadata.labels.app // .value.metadata.labels.app // empty' 2>/dev/null)
		[[ -n "$ip_d" && "$ip_d" != "null" ]] && ip="$ip_d"
		[[ -n "$app_d" && "$app_d" != "null" ]] && app_label="$app_d"
	fi

	print_pod_details_simple "$name" "$ip" "$app_label" "$node" "$status"
	export LAST_POD_STATUS="$status"
}

# =============================================================================
# 네트워크 리소스 생성 시나리오
# =============================================================================

scenario_3_network_resources_create() {
	local scenario_name="3. 네트워킹 및 서비스 자동화"
	start_scenario_common "$scenario_name" "scenario_3_create" "create"
	start_create_scenario_resources "$scenario_name" "bqa-s3"

	if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
		tc_report_init scenario_3
		{
			echo "export VIOLA_TC_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
			echo "export VIOLA_S3_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
			echo "export TC_REPORT_RUN_DIR=\"$TC_REPORT_RUN_DIR\""
			echo "export VIOLA_TC_REPORT_ENVIRONMENT=$(printf '%q' "${TC_REPORT_ENVIRONMENT:-내부망}")"
		} >>"$PROJECT_ROOT/config/ids/ids.env"
	fi

    # 포맷팅 유틸 (실패 상세 출력 시 메시지 축약 및 리소스명 표시)
	shorten_message() {
		local msg="$1"
		if [[ -z "$msg" || "$msg" == "null" ]]; then
			echo "(message 없음)"
			return
		fi
		# 1) K8s 422 nodePort 이미 할당 메시지 정규화
		local port_alloc=$(echo "$msg" | sed -n 's/.*Invalid value: \([0-9]\+\): provided port is already allocated.*/\1/p')
		if [[ -n "$port_alloc" ]]; then
			echo "nodePort ${port_alloc} 이미 사용 중"
			return
		fi

		# 2) 텍스트 응답에 'Message:'가 포함된 경우 그 뒤만 추출
		local after_Message=$(echo "$msg" | sed -n 's/.*Message:[[:space:]]*\(.*\)$/\1/p')
		if [[ -n "$after_Message" ]]; then
			echo "$after_Message" | head -c 300
			return
		fi

		# 3) message=... 구간만 추출 (없으면 앞 200자)
		local extracted=$(echo "$msg" | sed -E 's/.*message=([^,]+).*/\1/' 2>/dev/null)
		if [[ -n "$extracted" && "$extracted" != "$msg" ]]; then
			echo "$extracted" | head -c 300
		else
			echo "$msg" | head -c 200
		fi
	}

	lookup_resource_for_step() {
		local s="$1"
		case "$s" in
			*"Deployment 생성 1"*) echo "$DEPLOYMENT_1_NAME" ;;
			*"Deployment 생성 2"*) echo "$DEPLOYMENT_2_NAME" ;;
			*"Deployment 생성 3"*) echo "$DEPLOYMENT_3_NAME" ;;
			*"Service(NodePort) 생성 1"*) echo "$SERVICE_1_NAME" ;;
			*"Service(NodePort) 생성 2"*) echo "$SERVICE_2_NAME" ;;
			*"Service(NodePort) 생성 3"*) echo "$SERVICE_3_NAME" ;;
			*"Ingress 생성"*|*"Ingress 확인"*) echo "$INGRESS_NAME" ;;
			*"NetworkPolicy(Ingress) 생성"*) echo "$NETWORK_POLICY_INGRESS_NAME" ;;
			*"NetworkPolicy(Egress) 생성"*) echo "$NETWORK_POLICY_EGRESS_NAME" ;;
			*) echo "" ;;
		esac
	}

	# Service 생성 재시도 헬퍼: nodePort 충돌 시 +1 하여 최대 3회 재시도
	create_service_with_retry() {
		local template_path="$1"
		local step_name_local="$2"
		local service_label="$3"   # SERVICE_1 | SERVICE_2 | SERVICE_3
		local service_name="$4"
		local port_env_var="$5"    # NODE_PORT_1 | NODE_PORT_2 | NODE_PORT_3

		# 현재 nodePort 값 읽기 (간접 확장)
		local current_port="${!port_env_var}"
		local attempts=0
		local max_attempts=3

		while (( attempts < max_attempts )); do
			# envsubst가 최신 포트를 쓰도록 환경 변수 업데이트
			export "$port_env_var"="$current_port"
			local body_json=$(envsubst < "$template_path" | jq '.value.spec.ports[0].nodePort |= tonumber')
			if call_api_post_with_parsing "/namespaces/$NAMESPACE/services" "$body_json" "$step_name_local" "$service_label" "$service_name"; then
				return 0
			else
				# 충돌/중복 포트로 추정되는 경우에만 포트 +1 재시도
				local code="$LAST_FAILURE_HTTP_CODE"
				local msg="$LAST_FAILURE_MESSAGE"
				if { [[ "$code" == "400" || "$code" == "409" || "$code" == "422" ]] && [[ "$msg" == *"nodePort"* || "$msg" == *"in use"* || "$msg" == *"already allocated"* || "$msg" == *"already"* ]]; }; then
					((current_port++))
					((attempts++))
					echo "    ↻ nodePort 충돌 감지, 다음 포트로 재시도: $current_port (시도: $attempts/$max_attempts)"
					echo ""
					continue
				fi
				return 1
			fi
		done
		return 1
	}

	# =============================================================================
	# 공통 변수 설정
	# =============================================================================

	export NAMESPACE="$NAMESPACE"

	# 컨테이너/이미지/노드
    export CONTAINER_NAME="$CONTAINER_NAME"
    export IMAGE="$IMAGE_A"
    export WORKER_NODE_NAME="$WorkerNodeName"

	# 서비스 타입 및 포트
	export SERVICE_TYPE="NodePort"
	export NODE_PORT_1="30095"
	export NODE_PORT_2="30096"
	export NODE_PORT_3="30097"

	# 인그레스 관련
	export INGRESS_HOST="qa-nginx.okestro.com"

	# 리소스 이름
	export DEPLOYMENT_1_NAME="$resource_prefix-deploy-1"
	export DEPLOYMENT_2_NAME="$resource_prefix-deploy-2"
	export DEPLOYMENT_3_NAME="$resource_prefix-deploy-3"

	export SERVICE_1_NAME="$resource_prefix-svc-1"
	export SERVICE_2_NAME="$resource_prefix-svc-2"
	export SERVICE_3_NAME="$resource_prefix-svc-3"

	export SECRET_NAME="$resource_prefix-tls-secret"
	export INGRESS_NAME="$resource_prefix-ingress"

	export NETWORK_POLICY_INGRESS_NAME="$resource_prefix-np-ingress"
	export NETWORK_POLICY_EGRESS_NAME="$resource_prefix-np-egress"

    # =============================================================================
    # 1. Deployment 2개 생성
    # =============================================================================

	# 1.x 그룹 로컬 성공 플래그 (Deployment)
	local dep1_post_success=false
	local dep2_post_success=false
	local dep_list_get_success=false
	local dep1_fail_code=""
	local dep2_fail_code=""

    echo "📋 1.(INT-VLA-031) nginx deployment 생성"

	# -----------------------------------------------------------------------------
	# 1-1. Deployment 생성 1 (post)
	# -----------------------------------------------------------------------------
	((step_count++))
	local step_name="1-1. [AT-VLA-S03-001] Deployment 생성 1 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local body_deploy1=$(envsubst < "$TEMPLATE_DIR/deployment1.json")
	local post_endpoint="/namespaces/$NAMESPACE/deployments"
	if call_api_post_with_parsing "$post_endpoint" "$body_deploy1" "$step_name" "DEPLOYMENT_1" "$DEPLOYMENT_1_NAME"; then
		dep1_post_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
		dep1_fail_code="$LAST_FAILURE_HTTP_CODE"
	fi

	echo ""

	# 1-2. Deployment 생성 2 (post)
	((step_count++))
	step_name="1-2. [AT-VLA-S03-001] Deployment 생성 2 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local body_deploy2=$(envsubst < "$TEMPLATE_DIR/deployment2.json")
	if call_api_post_with_parsing "$post_endpoint" "$body_deploy2" "$step_name" "DEPLOYMENT_2" "$DEPLOYMENT_2_NAME"; then
		dep2_post_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
		dep2_fail_code="$LAST_FAILURE_HTTP_CODE"
	fi

	echo ""

	# 1-3. Deployment 목록 확인 (get)
	((step_count++))
	step_name="1-3. [AT-VLA-S03-002] Deployment 목록 확인 (get)"
	echo "📋 $step_name"
	start_step_timer "$step_name"

	# Deployment 1 상세 조회
	local get_dep1=$(api_get_with_status "/namespaces/$NAMESPACE/deployments/$DEPLOYMENT_1_NAME" "$step_name - dep1")
	parse_api_response "$get_dep1"
	local dep1_code="$API_PARSE_HTTP_CODE"
	local dep1_body="$API_PARSE_RESPONSE_BODY"
	local dep1_ok=false
	local dep1_success=$(echo "$dep1_body" | jq -r '.success // empty' 2>/dev/null)
	if [[ "$dep1_success" == "true" ]]; then
		dep1_ok=true
		print_deployment_details_from_body "$dep1_body" "1"
	else
		record_failure "$step_name" "$dep1_code" "$dep1_body"
	fi

	# Deployment 2 상세 조회
	local get_dep2=$(api_get_with_status "/namespaces/$NAMESPACE/deployments/$DEPLOYMENT_2_NAME" "$step_name - dep2")
	parse_api_response "$get_dep2"
	local dep2_code="$API_PARSE_HTTP_CODE"
	local dep2_body="$API_PARSE_RESPONSE_BODY"
	local dep2_ok=false
	local dep2_success=$(echo "$dep2_body" | jq -r '.success // empty' 2>/dev/null)
	if [[ "$dep2_success" == "true" ]]; then
		dep2_ok=true
		print_deployment_details_from_body "$dep2_body" "2"
	else
		record_failure "$step_name" "$dep2_code" "$dep2_body"
	fi

	# 두 GET 모두 성공해야 성공 처리
	if [[ "$dep1_ok" == true && "$dep2_ok" == true ]]; then
		dep_list_get_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		# 실패 코드는 우선 dep2 > dep1 순서로 사용
		local fail_code="$dep2_code"; [[ -z "$fail_code" ]] && fail_code="$dep1_code"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$fail_code" "Deployment GET 실패" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	# Deployment 그룹 종합 판정 (POST2 + GET 모두 성공 시 PASS 1회)
	if [[ "$dep1_post_success" == true && "$dep2_post_success" == true && "$dep_list_get_success" == true ]]; then
		((success_count++))
	fi

	echo ""

	# 1-4. Deployment 파드 확인 (get)
	((step_count++))
	step_name="1-4. [AT-VLA-S03-003] Deployment 파드 확인 (get)"
	echo "📋 $step_name"
	echo "   🔄 pod running을 위해 10초 대기합니다.."
	sleep 10
	start_step_timer "$step_name"

	local get_pods=$(api_get_with_status "/multi-cluster/pods" "$step_name")
	parse_api_response "$get_pods"
	local pods_http_code="$API_PARSE_HTTP_CODE"
	local pods_body="$API_PARSE_RESPONSE_BODY"
	local pods_success=$(echo "$pods_body" | jq -r '.success // empty' 2>/dev/null)

	local pod1_ok=false
	local pod2_ok=false

	if [[ "$pods_success" == "true" ]]; then
		local pods=$(echo "$pods_body" | jq -r '.data // empty' 2>/dev/null)
		if [[ -n "$pods" && "$pods" != "null" ]]; then
			# Deployment1 관련 Pod
			local pod1_json=$(echo "$pods" | jq -c --arg n "$DEPLOYMENT_1_NAME" '.[] | select((.owner[]? | tostring | contains($n)) or (.labels[]? | tostring | contains($n)) or (.labels.app? == $n or .metadata.labels.app? == $n))' 2>/dev/null | head -1)
			if [[ -n "$pod1_json" ]]; then
				print_pod_details_with_enrichment "$pod1_json"
				if [[ "$LAST_POD_STATUS" == "Running" ]]; then
					pod1_ok=true
				fi
			fi

			# Deployment2 관련 Pod
			local pod2_json=$(echo "$pods" | jq -c --arg n "$DEPLOYMENT_2_NAME" '.[] | select((.owner[]? | tostring | contains($n)) or (.labels[]? | tostring | contains($n)) or (.labels.app? == $n or .metadata.labels.app? == $n))' 2>/dev/null | head -1)
			if [[ -n "$pod2_json" ]]; then
				print_pod_details_with_enrichment "$pod2_json"
				if [[ "$LAST_POD_STATUS" == "Running" ]]; then
					pod2_ok=true
				fi
			fi
		fi
	fi

	local pods_pair_success=false
	if [[ "$pod1_ok" == true && "$pod2_ok" == true ]]; then
		pods_pair_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pods_http_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$pods_http_code" "Deployment 파드 확인 실패"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pods_http_code" "Deployment 파드 확인 실패" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	echo ""

	# 1단계 그룹 최종 판정 및 요약 출력
	local stage1_ok=false
	if [[ "$dep1_post_success" == true && "$dep2_post_success" == true && "$dep_list_get_success" == true && "$pods_pair_success" == true ]]; then
		stage1_ok=true
		((success_count++))
		echo "  🎉 1단계 완료: Deployment 2개 생성 성공!"
	else
		((failure_count++))
		# 실패 HTTP 코드 추출 우선순위: pods -> dep list get -> dep1/dep2 post
		local failure_http_code=""
		if [[ "$pods_pair_success" != true ]]; then
			failure_http_code="$pods_http_code"
		elif [[ "$dep_list_get_success" != true ]]; then
			# dep1_code 또는 dep2_code 중 유효한 코드 사용
			failure_http_code="$dep1_code"
			[[ -z "$failure_http_code" ]] && failure_http_code="$dep2_code"
		else
			failure_http_code="$dep1_fail_code"
			[[ -z "$failure_http_code" ]] && failure_http_code="$dep2_fail_code"
		fi
		record_failure "1단계: Deployment 2개 생성 (POST/GET)" "${failure_http_code}" "단계 내 일부 실패"
		echo "  ❌ 1단계 실패: Deployment 2개 생성 중 하나 이상 실패"
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# -----------------------------------------------------------------------------
	# 2.x 그룹 로컬 성공 플래그 (Service)
	# -----------------------------------------------------------------------------
	local svc1_post_success=false
	local svc2_post_success=false
	local svc_list_get_success=false
	local svc1_fail_code=""
	local svc2_fail_code=""

	# =============================================================================
	# 2. Service 2개 생성 및 목록 확인
	# =============================================================================
	echo "📋 2.(INT-VLA-032) nginx service type을 nodeport로 생성"

	# 2-1. Service(NodePort) 생성 1 (post)
	((step_count++))
	step_name="2-1. [AT-VLA-S03-004] Service(NodePort) 생성 1 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
		echo ""
	local post_svc_endpoint="/namespaces/$NAMESPACE/services"
	if create_service_with_retry "$TEMPLATE_DIR/service1.json" "$step_name" "SERVICE_1" "$SERVICE_1_NAME" "NODE_PORT_1"; then
		svc1_post_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
		svc1_fail_code="$LAST_FAILURE_HTTP_CODE"
	fi

	echo ""

	# 2-2. Service(NodePort) 생성 2 (post)
	((step_count++))
	step_name="2-2. [AT-VLA-S03-004] Service(NodePort) 생성 2 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	echo ""
	if create_service_with_retry "$TEMPLATE_DIR/service2.json" "$step_name" "SERVICE_2" "$SERVICE_2_NAME" "NODE_PORT_2"; then
		svc2_post_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
		svc2_fail_code="$LAST_FAILURE_HTTP_CODE"
	fi

	echo ""

	# 2-3. Service 목록 확인 (get)
	((step_count++))
	step_name="2-3. [AT-VLA-S03-005] Service 목록 확인 (get)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	# 상세 GET: 2-1, 2-2에서 생성한 두 서비스 각각 조회
	local svc_get1_ok=false
	local svc_get2_ok=false

	# Service 1
	local svc1_resp=$(api_get_with_status "/namespaces/$NAMESPACE/services/$SERVICE_1_NAME" "$step_name - svc1")
	parse_api_response "$svc1_resp"
	local svc1_code="$API_PARSE_HTTP_CODE"
	local svc1_body="$API_PARSE_RESPONSE_BODY"
	local svc1_success=$(echo "$svc1_body" | jq -r '.success // empty' 2>/dev/null)
	if [[ "$svc1_success" == "true" ]]; then
		svc_get1_ok=true
		local s1_name=$(echo "$svc1_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
		local s1_type=$(echo "$svc1_body" | jq -r '.data.data.spec.type // .data.spec.type // "N/A"' 2>/dev/null)
		local s1_clusterip=$(echo "$svc1_body" | jq -r '.data.data.spec.clusterIP // .data.spec.clusterIP // "N/A"' 2>/dev/null)
		echo "  * Service #1"
		echo "    🧩 Name        : ${s1_name:-$SERVICE_1_NAME}"
		echo "    🧭 Type        : ${s1_type}"
		echo "    🌐 ClusterIP   : ${s1_clusterip}"
		# Ports
		echo "$svc1_body" | jq -r '(.data.data.spec.ports // .data.spec.ports // []) | to_entries[] | "    🔌 Port #\(.key+1): \(.value.port // "-") , NodePort: \(.value.nodePort // "-") , TargetPort: \(.value.targetPort // "-")"' 2>/dev/null
		# Selector
		local s1_selector=$(echo "$svc1_body" | jq -c '.data.data.spec.selector // .data.spec.selector // {}' 2>/dev/null)
		echo "    🏷️ Pod Selector :  ${s1_selector}"
		echo "    ++++++++++++++++++++++++++++++++++"
	else
		record_failure "$step_name - $SERVICE_1_NAME" "$svc1_code" "$svc1_body"
	fi

	# Service 2
	local svc2_resp=$(api_get_with_status "/namespaces/$NAMESPACE/services/$SERVICE_2_NAME" "$step_name - svc2")
	parse_api_response "$svc2_resp"
	local svc2_code="$API_PARSE_HTTP_CODE"
	local svc2_body="$API_PARSE_RESPONSE_BODY"
	local svc2_success=$(echo "$svc2_body" | jq -r '.success // empty' 2>/dev/null)
	if [[ "$svc2_success" == "true" ]]; then
		svc_get2_ok=true
		local s2_name=$(echo "$svc2_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // empty' 2>/dev/null)
		local s2_type=$(echo "$svc2_body" | jq -r '.data.data.spec.type // .data.spec.type // "N/A"' 2>/dev/null)
		local s2_clusterip=$(echo "$svc2_body" | jq -r '.data.data.spec.clusterIP // .data.spec.clusterIP // "N/A"' 2>/dev/null)
		echo "  * Service #2"
		echo "    🧩 Name        : ${s2_name:-$SERVICE_2_NAME}"
		echo "    🧭 Type        : ${s2_type}"
		echo "    🌐 ClusterIP   : ${s2_clusterip}"
		echo "$svc2_body" | jq -r '(.data.data.spec.ports // .data.spec.ports // []) | to_entries[] | "    🔌 Port #\(.key+1): \(.value.port // "-") , NodePort: \(.value.nodePort // "-") , TargetPort: \(.value.targetPort // "-")"' 2>/dev/null
		local s2_selector=$(echo "$svc2_body" | jq -c '.data.data.spec.selector // .data.spec.selector // {}' 2>/dev/null)
		echo "    🏷️ Pod Selector :  ${s2_selector}"
		echo "    ++++++++++++++++++++++++++++++++++"
	else
		record_failure "$step_name - $SERVICE_2_NAME" "$svc2_code" "$svc2_body"
	fi

	# 두 GET 모두 성공해야 2-3 성공
	if [[ "$svc_get1_ok" == true && "$svc_get2_ok" == true ]]; then
		svc_list_get_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "200" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		local svc_fail_code="$svc2_code"; [[ -z "$svc_fail_code" ]] && svc_fail_code="$svc1_code"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$svc_fail_code" "Service GET 실패" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	echo ""

	# Service 그룹 종합 판정 및 요약
	local stage2_ok=false
	if [[ "$svc1_post_success" == true && "$svc2_post_success" == true && "$svc_list_get_success" == true ]]; then
		stage2_ok=true
		((success_count++))
		echo "  🎉 2단계 완료: Service 2개 생성 성공!"
	else
		((failure_count++))
		local failure_http_code="$http_code_svc"
		[[ -z "$failure_http_code" ]] && failure_http_code="$svc1_fail_code"
		[[ -z "$failure_http_code" ]] && failure_http_code="$svc2_fail_code"
		record_failure "2단계: Service 2개 생성 (POST/GET)" "${failure_http_code}" "단계 내 일부 실패"
		echo "  ❌ 2단계 실패: Service 2개 생성 중 하나 이상 실패"
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# -----------------------------------------------------------------------------
	# 3.x 그룹 로컬 성공 플래그 (Secret)
	# -----------------------------------------------------------------------------
	local secret_post_success=false
	local secret_list_get_success=false
	local secret_fail_code=""

	# =============================================================================
	# 3. TLS Secret 생성 및 목록 확인
	# =============================================================================
	echo "📋 3.(INT-VLA-035) ingress https 접근을 위한 secret tls 생성"

	# 3-1. TLS Secret 생성 (post)
	((step_count++))
	step_name="3-1. [AT-VLA-S03-007] TLS Secret 생성 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local body_secret=$(envsubst < "$TEMPLATE_DIR/k8s_secret_tls.json")
	local post_secret_endpoint="/namespaces/$NAMESPACE/secrets"
	if call_api_post_with_parsing "$post_secret_endpoint" "$body_secret" "$step_name" "SECRET" "$SECRET_NAME"; then
		secret_post_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌  $step_name 실패"
		secret_fail_code="$LAST_FAILURE_HTTP_CODE"
	fi

	echo ""

	# 3-2. Secret 목록 확인 (get)
	((step_count++))
	step_name="3-2. [AT-VLA-S03-008] Secret 목록 확인 (get)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	# 상세 GET: 대상 Secret 단건 상세 조회 및 필드 파싱 출력
	local sec_resp=$(api_get_with_status "/namespaces/$NAMESPACE/secrets/$SECRET_NAME" "$step_name")
	parse_api_response "$sec_resp"
	local http_code_sec="$API_PARSE_HTTP_CODE"
	local body_sec="$API_PARSE_RESPONSE_BODY"
	local success_field_sec=$(echo "$body_sec" | jq -r '.success // empty' 2>/dev/null)
	if [[ "$success_field_sec" == "true" ]]; then
		secret_list_get_success=true
		# 이름/타입
		local sec_name=$(echo "$body_sec" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // .metadata.name // empty' 2>/dev/null)
		local sec_type=$(echo "$body_sec" | jq -r '.data.data.type // .data.type // .result.data.type // .type // "N/A"' 2>/dev/null)
		# 데이터 필드 (tls.crt, tls.key)
		local tls_crt=$(echo "$body_sec" | jq -r '.data.data.data["tls.crt"] // .data.data["tls.crt"] // .data["tls.crt"] // .value.data["tls.crt"] // empty' 2>/dev/null)
		local tls_key=$(echo "$body_sec" | jq -r '.data.data.data["tls.key"] // .data.data["tls.key"] // .data["tls.key"] // .value.data["tls.key"] // empty' 2>/dev/null)

		echo "  * Secret #1: ${sec_name:-$SECRET_NAME}"
		echo "    🧭 Type: ${sec_type}"
		echo ""
		if [[ -n "$tls_crt" ]]; then
			echo "    🔐 tls.crt: $tls_crt"
		fi
		echo ""
		if [[ -n "$tls_key" ]]; then
			echo "    🔐 tls.key: $tls_key"
		fi

		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code_sec" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$http_code_sec" "$body_sec"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code_sec" "$body_sec" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	# Secret 그룹 종합 판정 및 요약
	echo ""
	local stage3_ok=false
	if [[ "$secret_post_success" == true && "$secret_list_get_success" == true ]]; then
		stage3_ok=true
		((success_count++))
		echo "  🎉 3단계 완료: TLS Secret 생성 성공!"
	else
		((failure_count++))
		local failure_http_code="$http_code_sec"
		[[ -z "$failure_http_code" ]] && failure_http_code="$secret_fail_code"
		record_failure "3단계: TLS Secret 생성 (POST/GET)" "${failure_http_code}" "단계 내 일부 실패"
		echo "  ❌ 3단계 실패: TLS Secret 생성 중 하나 이상 실패"
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# -----------------------------------------------------------------------------
	# 4.x 그룹 로컬 성공 플래그 (Ingress)
	# -----------------------------------------------------------------------------
	local ingress_post_success=false
	local ingress_get_success=false
	local ingress_fail_code=""

	# =============================================================================
	# 4. Ingress 생성 및 확인
	# =============================================================================
	echo "📋 4.(INT-VLA-036) ingress 리소스 에 secret 작성 및 생성"

	# 4-1. Ingress 생성 (post)
	((step_count++))
	step_name="4-1. [AT-VLA-S03-009] Ingress 생성 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local body_ingress=$(envsubst < "$TEMPLATE_DIR/ingress.json")
	local post_ingress_endpoint="/namespaces/$NAMESPACE/ingresses"
	if call_api_post_with_parsing "$post_ingress_endpoint" "$body_ingress" "$step_name" "INGRESS" "$INGRESS_NAME"; then
		ingress_post_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌  $step_name 실패"
		ingress_fail_code="$LAST_FAILURE_HTTP_CODE"
	fi

	echo ""

	# 4-2. Ingress 확인 (get)
	((step_count++))
	step_name="4-2. [AT-VLA-S03-010] Ingress 확인 (get)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	# 상세 GET: Ingress 상세 출력 (이름/네임스페이스/생성시간/클래스/TLS/Hosts/Path)
	local get_response_ing=$(api_get_with_status "/namespaces/$NAMESPACE/ingresses/$INGRESS_NAME" "$step_name")
	parse_api_response "$get_response_ing"
	local http_code_ing="$API_PARSE_HTTP_CODE"
	local body_ing="$API_PARSE_RESPONSE_BODY"
	local success_field_ing=$(echo "$body_ing" | jq -r '.success // empty' 2>/dev/null)
	if [[ "$success_field_ing" == "true" ]]; then
		ingress_get_success=true
		# 공통 필드
		local name=$(echo "$body_ing" | jq -r '.data.data.metadata.name // .data.metadata.name // .result.data.metadata.name // .metadata.name // empty' 2>/dev/null)
		local ns=$(echo "$body_ing" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // .result.data.metadata.namespace // .metadata.namespace // empty' 2>/dev/null)
		local created=$(echo "$body_ing" | jq -r '.data.data.metadata.creationTimestamp // .data.metadata.creationTimestamp // .result.data.metadata.creationTimestamp // .metadata.creationTimestamp // empty' 2>/dev/null)
		local iclass=$(echo "$body_ing" | jq -r '.data.data.spec.ingressClassName // .data.spec.ingressClassName // empty' 2>/dev/null)
		local tls_secret=$(echo "$body_ing" | jq -r '(.data.data.spec.tls // .data.spec.tls // []) | if length>0 then .[0].secretName else empty end' 2>/dev/null)
		local tls_hosts=$(echo "$body_ing" | jq -r '(.data.data.spec.tls // .data.spec.tls // []) | if length>0 then (.[0].hosts // []) | join(", ") else empty end' 2>/dev/null)
		local host=$(echo "$body_ing" | jq -r '.data.data.spec.rules[0].host // .data.spec.rules[0].host // empty' 2>/dev/null)
		# Path 세부
		local path=$(echo "$body_ing" | jq -r '.data.data.spec.rules[0].http.paths[0].path // .data.spec.rules[0].http.paths[0].path // "/"' 2>/dev/null)
		local path_type=$(echo "$body_ing" | jq -r '.data.data.spec.rules[0].http.paths[0].pathType // .data.spec.rules[0].http.paths[0].pathType // "Prefix"' 2>/dev/null)
		local backend_svc=$(echo "$body_ing" | jq -r '.data.data.spec.rules[0].http.paths[0].backend.service.name // .data.spec.rules[0].http.paths[0].backend.service.name // empty' 2>/dev/null)
		local backend_port=$(echo "$body_ing" | jq -r '.data.data.spec.rules[0].http.paths[0].backend.service.port.number // .data.spec.rules[0].http.paths[0].backend.service.port.number // .data.data.spec.rules[0].http.paths[0].backend.service.port.name // .data.spec.rules[0].http.paths[0].backend.service.port.name // empty' 2>/dev/null)

		echo "  📒 Ingress 상세 정보:"
		[[ -n "$name" ]] && echo "  - 이름: $name"
		[[ -n "$ns" ]] && echo "  - 네임스페이스: $ns"
		[[ -n "$created" ]] && echo "  - 생성 시간: $created"
		[[ -n "$iclass" ]] && echo "  - Ingress Class: $iclass"
		[[ -n "$tls_secret" ]] && echo "  - TLS Secret: $tls_secret"
		[[ -n "$tls_hosts" ]] && echo "  - TLS Hosts: $tls_hosts"
		[[ -n "$host" ]] && echo "  - Host: $host"
		echo "   ┗━ Path #1"
		echo "     • Path: ${path:-/}"
		echo "     • Path Type: ${path_type:-Prefix}"
		[[ -n "$backend_svc" ]] && echo "     • Service: $backend_svc"
		[[ -n "$backend_port" ]] && echo "     • Port: $backend_port"

		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code_ing" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$http_code_ing" "$body_ing"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code_ing" "$body_ing" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌  $step_name 실패"
	fi

	# Ingress 그룹 종합 판정 및 요약
	echo ""
	local stage4_ok=false
	if [[ "$ingress_post_success" == true && "$ingress_get_success" == true ]]; then
		stage4_ok=true
		((success_count++))
		echo "  🎉 4단계 완료: Ingress 생성 성공!"
	else
		((failure_count++))
		local failure_http_code="$http_code_ing"
		[[ -z "$failure_http_code" ]] && failure_http_code="$ingress_fail_code"
		record_failure "4단계: Ingress 생성 (POST/GET)" "${failure_http_code}" "단계 내 일부 실패"
		echo "  ❌ 4단계 실패: Ingress 생성 중 하나 이상 실패"
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# -----------------------------------------------------------------------------
	# 5.x 그룹 로컬 성공 플래그 (추가 Deployment/Service + Pods)
	# -----------------------------------------------------------------------------
	local dep3_post_success=false
	local dep3_get_success=false
	local pod3_get_success=false
	local svc3_post_success=false
	local svc3_get_success=false
	local dep3_fail_code=""
	local svc3_fail_code=""

	# =============================================================================
	# 5. 추가 Deployment/Service 생성 및 Pod 목록 확인
	# =============================================================================
	echo "📋 5.(INT-VLA-039) network policy test를 위한 deploy, network 추가 생성"

	# 5-1. Deployment 생성 3 (post)
	((step_count++))
	step_name="5-1. [AT-VLA-S03-013] Deployment 생성 3 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local body_deploy3=$(envsubst < "$TEMPLATE_DIR/deployment3.json")
	if call_api_post_with_parsing "$post_endpoint" "$body_deploy3" "$step_name" "DEPLOYMENT_3" "$DEPLOYMENT_3_NAME"; then
		dep3_post_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi
		dep3_fail_code="$LAST_FAILURE_HTTP_CODE"

	echo ""

	# 5-2. Deployment 확인 (get)
	((step_count++))
	step_name="5-2. [AT-VLA-S03-014] Deployment 확인 (get)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local dep3_resp=$(api_get_with_status "/namespaces/$NAMESPACE/deployments/$DEPLOYMENT_3_NAME" "$step_name")
	parse_api_response "$dep3_resp"
	local dep3_code="$API_PARSE_HTTP_CODE"
	local dep3_body="$API_PARSE_RESPONSE_BODY"
	local dep3_success=$(echo "$dep3_body" | jq -r '.success // empty' 2>/dev/null)
	if [[ "$dep3_success" == "true" ]]; then
		dep3_get_success=true
		print_deployment_details_from_body "$dep3_body" "3"
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$dep3_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$dep3_code" "$dep3_body"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$dep3_code" "$dep3_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	echo ""

	# 5-3. Deployment 파드 확인 (get)
	((step_count++))
	step_name="5-3. [AT-VLA-S03-015] Deployment 파드 확인 (get)"
	echo "📋 $step_name"
	echo "   🔄 pod running을 위해 10초 대기합니다.."
	sleep 10
	start_step_timer "$step_name"

	local pods3_list=$(api_get_with_status "/multi-cluster/pods" "$step_name")
	parse_api_response "$pods3_list"
	local pods3_code="$API_PARSE_HTTP_CODE"
	local pods3_body="$API_PARSE_RESPONSE_BODY"
	local pods3_success=$(echo "$pods3_body" | jq -r '.success // empty' 2>/dev/null)

	if [[ "$pods3_success" == "true" ]]; then
		local pods_json=$(echo "$pods3_body" | jq -r '.data // empty' 2>/dev/null)
		local pod_json=$(echo "$pods_json" | jq -c --arg n "$DEPLOYMENT_3_NAME" '.[] | select((.owner[]? | tostring | contains($n)) or (.labels[]? | tostring | contains($n)) or (.labels.app? == $n or .metadata.labels.app? == $n))' 2>/dev/null | head -1)
		if [[ -n "$pod_json" ]]; then
			print_pod_details_with_enrichment "$pod_json"
			if [[ "$LAST_POD_STATUS" == "Running" ]]; then
				pod3_get_success=true
				record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$pods3_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				echo "  🎉 $step_name 완료"
			else
				((failure_count++))
				record_failure "$step_name" "$pods3_code" "Deployment3 파드가 Running 아님"
				record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pods3_code" "Deployment3 파드가 Running 아님" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				echo "  ❌ $step_name 실패"
			fi
		else
			((failure_count++))
			record_failure "$step_name" "$pods3_code" "Deployment3 파드 미발견"
			record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pods3_code" "Deployment3 파드 미발견" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $step_name 실패"
		fi
	else
		((failure_count++))
		# 실패 시 응답 앞부분을 남겨 디버깅에 도움
		local pods3_head=$(echo "$pods3_body" | head -c 300)
		record_failure "$step_name" "$pods3_code" "$pods3_head"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$pods3_code" "$pods3_head" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	echo ""

	# 5-4. Service(NodePort) 생성 3 (post)
	((step_count++))
	step_name="5-4. [AT-VLA-S03-016] Service(NodePort) 생성 3 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	if create_service_with_retry "$TEMPLATE_DIR/service3.json" "$step_name" "SERVICE_3" "$SERVICE_3_NAME" "NODE_PORT_3"; then
		svc3_post_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi
		svc3_fail_code="$LAST_FAILURE_HTTP_CODE"

	echo ""

	# 5-5. Service 확인 (get)
	((step_count++))
	step_name="5-5. [AT-VLA-S03-017] Service 확인 (get)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local svc3_resp=$(api_get_with_status "/namespaces/$NAMESPACE/services/$SERVICE_3_NAME" "$step_name")
	parse_api_response "$svc3_resp"
	local svc3_code="$API_PARSE_HTTP_CODE"
	local svc3_body="$API_PARSE_RESPONSE_BODY"
	local svc3_success=$(echo "$svc3_body" | jq -r '.success // empty' 2>/dev/null)
	if [[ "$svc3_success" == "true" ]]; then
		svc3_get_success=true
		print_service_details_from_body "$svc3_body" "3"
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$svc3_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$svc3_code" "$svc3_body"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$svc3_code" "$svc3_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi

	echo ""

	# 5단계 그룹 종합 판정 및 요약
	local stage5_ok=false
	if [[ "$dep3_post_success" == true && "$dep3_get_success" == true && "$pod3_get_success" == true && "$svc3_post_success" == true && "$svc3_get_success" == true ]]; then
		stage5_ok=true
		((success_count++))
		echo "  🎉 5단계 완료: 추가 Deployment/Service 생성 및 확인 성공!"
	else
		((failure_count++))
		local failure_http_code="$svc3_code"
		[[ -z "$failure_http_code" ]] && failure_http_code="$pods3_code"
		[[ -z "$failure_http_code" ]] && failure_http_code="$dep3_code"
		[[ -z "$failure_http_code" ]] && failure_http_code="$dep3_fail_code"
		[[ -z "$failure_http_code" ]] && failure_http_code="$svc3_fail_code"
		record_failure "5단계: 추가 Deployment/Service 생성 및 확인 (POST/GET)" "${failure_http_code}" "단계 내 일부 실패"
		echo "  ❌ 5단계 실패: 추가 Deployment/Service 생성 또는 확인 실패"
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# -----------------------------------------------------------------------------
	# 6.x 그룹 로컬 성공 플래그 (NetworkPolicy)
	# -----------------------------------------------------------------------------
	local np_ing_post_success=false
	local np_egr_post_success=false
	local np_list_get_success=false
	local np_ing_fail_code=""
	local np_egr_fail_code=""

	# =============================================================================
	# 6. NetworkPolicy 생성 및 목록 확인
	# =============================================================================
	echo "📋 6.(INT-VLA-040, INT-VLA-041) networkpolicy 생성 - ingress, egress 생성"

	# 6-1. NetworkPolicy(Ingress) 생성 (post)
	((step_count++))
	step_name="6-1. [AT-VLA-S03-018] NetworkPolicy(Ingress) 생성 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local body_np_ing=$(envsubst < "$TEMPLATE_DIR/networkpolicy_ingress.json")
	local post_np_endpoint="/namespaces/$NAMESPACE/networkpolicies"
	if call_api_post_with_parsing "$post_np_endpoint" "$body_np_ing" "$step_name" "NETWORK_POLICY_INGRESS" "$NETWORK_POLICY_INGRESS_NAME"; then
		np_ing_post_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi
		np_ing_fail_code="$LAST_FAILURE_HTTP_CODE"

	echo ""

	# 6-2. NetworkPolicy(Egress) 생성 (post)
	((step_count++))
	step_name="6-2. [AT-VLA-S03-020] NetworkPolicy(Egress) 생성 (post)"
	echo "📋 $step_name"
	start_step_timer "$step_name"
	local body_np_egr=$(envsubst < "$TEMPLATE_DIR/networkpolicy_egress.json")
	if call_api_post_with_parsing "$post_np_endpoint" "$body_np_egr" "$step_name" "NETWORK_POLICY_EGRESS" "$NETWORK_POLICY_EGRESS_NAME"; then
		np_egr_post_success=true
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
	fi
		np_egr_fail_code="$LAST_FAILURE_HTTP_CODE"

	echo ""

	# 6-3. NetworkPolicy 목록 확인 (get)
	((step_count++))
	step_name="6-3. [AT-VLA-S03-019] [AT-VLA-S03-021] NetworkPolicy 목록 확인 (get)"
	echo "📋 $step_name"
	echo ""
	start_step_timer "$step_name"
	# 상세 GET: NetworkPolicy 목록과 우리가 만든 두 정책 존재 확인
	local get_response_np=$(api_get_with_status "/namespaces/$NAMESPACE/networkpolicies" "$step_name")
	parse_api_response "$get_response_np"
	local http_code_np="$API_PARSE_HTTP_CODE"
	local body_np="$API_PARSE_RESPONSE_BODY"
	local success_field_np=$(echo "$body_np" | jq -r '.success // empty' 2>/dev/null)

	if [[ "$success_field_np" == "true" ]]; then
		np_list_get_success=true
		# 응답 구조는 { data: { items: [...] } }
		local np_items=$(echo "$body_np" | jq -r '.data.items // .data // empty' 2>/dev/null)
		if [[ -n "$np_items" && "$np_items" != "null" ]]; then
			# Ingress Policy 세부 파싱/출력
			local ing=$(echo "$np_items" | jq -c '.[] | select(.metadata.name=="'$NETWORK_POLICY_INGRESS_NAME'")' 2>/dev/null)
			if [[ -n "$ing" ]]; then
				echo "  🔐 [Ingress Policy #1] ([AT-VLA-S03-019])"
				local ing_name=$(echo "$ing" | jq -r '.metadata.name // empty' 2>/dev/null)
				local ing_target=$(echo "$ing" | jq -c '.spec.podSelector.matchLabels // .spec.podSelector // {}' 2>/dev/null)
				echo "   💬 Name: ${ing_name:-$NETWORK_POLICY_INGRESS_NAME}"
				echo "   🎯 Target Pod Selector:  ${ing_target}"
				echo "    ..└─ Rule #1"
				local ing_from=$(echo "$ing" | jq -c '(.spec.ingress[0].from // []) | (.[0].podSelector.matchLabels // .[0].namespaceSelector.matchLabels // .[0].podSelector // .[0].namespaceSelector // {})' 2>/dev/null)
				[[ -z "$ing_from" || "$ing_from" == "null" ]] && ing_from="{}"
				echo "    ✅ Allowed From Label #1:  ${ing_from}"
				local ing_port=$(echo "$ing" | jq -r '(.spec.ingress[0].ports[0].port // "-")' 2>/dev/null)
				local ing_proto=$(echo "$ing" | jq -r '(.spec.ingress[0].ports[0].protocol // "TCP")' 2>/dev/null)
				echo "    🔧 Port #1: ${ing_port}/${ing_proto}"
				echo "  ++++++++++++++++++++++++++++++++++++++++++++++"
			fi

			# Egress Policy 세부 파싱/출력
			local egr=$(echo "$np_items" | jq -c '.[] | select(.metadata.name=="'$NETWORK_POLICY_EGRESS_NAME'")' 2>/dev/null)
			if [[ -n "$egr" ]]; then
				echo "   🎀 [Egress Policy #1] ([AT-VLA-S03-021])"
				local egr_name=$(echo "$egr" | jq -r '.metadata.name // empty' 2>/dev/null)
				local egr_source=$(echo "$egr" | jq -c '.spec.podSelector.matchLabels // .spec.podSelector // {}' 2>/dev/null)
				echo "   💬 Name: ${egr_name:-$NETWORK_POLICY_EGRESS_NAME}"
				echo "   🎯 Source Pod Selector:  ${egr_source}"
				echo "    ..└─ Rule #1"
				local egr_to=$(echo "$egr" | jq -c '(.spec.egress[0].to // []) | (.[0].podSelector.matchLabels // .[0].namespaceSelector.matchLabels // .[0].podSelector // .[0].namespaceSelector // {})' 2>/dev/null)
				[[ -z "$egr_to" || "$egr_to" == "null" ]] && egr_to="{}"
				echo "    📍 Allowed To Label #1:  ${egr_to}"
				local egr_port=$(echo "$egr" | jq -r '(.spec.egress[0].ports[0].port // "-")' 2>/dev/null)
				local egr_proto=$(echo "$egr" | jq -r '(.spec.egress[0].ports[0].protocol // "TCP")' 2>/dev/null)
				echo "    🔧 Port #1: ${egr_port}/${egr_proto}"
				echo "  ++++++++++++++++++++++++++++++++++++++++++++++"
			fi
		fi
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$http_code_np" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo ""
		echo "  🎉 $step_name 완료"
	else
		((failure_count++))
		record_failure "$step_name" "$http_code_np" "$body_np"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$http_code_np" "$body_np" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo ""
		echo "  ❌ $step_name 실패"
	fi

	# 6단계 그룹 종합 판정 및 요약
	local stage6_ok=false
	echo ""
	if [[ "$np_ing_post_success" == true && "$np_egr_post_success" == true && "$np_list_get_success" == true ]]; then
		stage6_ok=true
		((success_count++))
		echo "  🎉 6단계 완료: NetworkPolicy 생성 성공!"
	else
		((failure_count++))
		local failure_http_code="$http_code_np"
		[[ -z "$failure_http_code" ]] && failure_http_code="$np_ing_fail_code"
		[[ -z "$failure_http_code" ]] && failure_http_code="$np_egr_fail_code"
		record_failure "6단계: NetworkPolicy 생성 (POST/GET)" "${failure_http_code}" "단계 내 일부 실패"
		echo "  ⚠️ 6단계 실패: NetworkPolicy 생성 중 하나 이상 실패"
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# =============================================================================
	# 시나리오 종료 및 요약
	# =============================================================================

	# 단계 요약(스테이지 단위) 계산
	local total_stages=6
	local success_stages=0
	[[ "$stage1_ok" == true ]] && ((success_stages++))
	[[ "$stage2_ok" == true ]] && ((success_stages++))
	[[ "$stage3_ok" == true ]] && ((success_stages++))
	[[ "$stage4_ok" == true ]] && ((success_stages++))
	[[ "$stage5_ok" == true ]] && ((success_stages++))
	[[ "$stage6_ok" == true ]] && ((success_stages++))
	local failure_stages=$((total_stages - success_stages))

	local scenario_duration=$(end_scenario_timer "$scenario_name")

	echo ""
	echo "=================================================="
	echo "✅ 생성된 리소스들:"
	echo " * Deployment1: $DEPLOYMENT_1_NAME"
	echo " * Deployment2: $DEPLOYMENT_2_NAME"
	echo " * Deployment3: $DEPLOYMENT_3_NAME"
	echo " * Service1: $SERVICE_1_NAME"
	echo " * Service2: $SERVICE_2_NAME"
	echo " * Service3: $SERVICE_3_NAME"
	echo " * Secret(TLS): $SECRET_NAME"
	echo " * Ingress: $INGRESS_NAME"
	echo " * NetworkPolicy(Ingress): $NETWORK_POLICY_INGRESS_NAME"
	echo " * NetworkPolicy(Egress): $NETWORK_POLICY_EGRESS_NAME"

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
