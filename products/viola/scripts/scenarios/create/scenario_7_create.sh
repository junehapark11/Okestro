#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 7: 서비스 메시 구성 및 연결 확인 (Create)
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# 템플릿 디렉토리 설정
TEMPLATE_DIR="$PROJECT_ROOT/templates/s7"

# =============================================================================
# 시나리오 7: 서비스 메시 구성 및 연결 확인
# =============================================================================

scenario_7_service_mesh_create() {
	local scenario_name="7. 서비스 메시 구성 및 연결 확인 "
	start_scenario_common "$scenario_name" "scenario_7_create" "create"
	start_create_scenario_resources "$scenario_name" "bqa-s7"

	if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
		tc_report_init scenario_7
		{
			echo "export VIOLA_TC_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
			echo "export VIOLA_S7_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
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
	export IMAGE_A="$IMAGE_A"
	export WORKER_NODE_NAME="$WorkerNodeName"

	# 리소스 이름들
	export ISTIO_ENABLED="true"
	export CONFIG_1_NAME="$resource_prefix-config-v1"
	export CONFIG_2_NAME="$resource_prefix-config-v2"
	export DEPLOYMENT_1_NAME="$resource_prefix-deploy-v1"
	export DEPLOYMENT_2_NAME="$resource_prefix-deploy-v2"
	export SERVICE_NAME="$resource_prefix-svc"
	export GATEWAY_NAME="$resource_prefix-gw"
	export VIRTUAL_SERVICE_NAME="$resource_prefix-vs"
	export DESTINATION_RULE_NAME="$resource_prefix-dr"

	# 트래픽 가중치 (기본 50/50)
	export WEIGHT_1=50
	export WEIGHT_2=50

	# =============================================================================
	# 공통 함수 설정
	# =============================================================================

	# 유틸: 성공/실패 기록 래퍼
	mark_success() {
		local name="$1"; local code="$2"; local started_at="$3"
		record_step_result "$name" "true" "$(end_step_timer "$name")" "$code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $name 완료"
	}
	mark_failure() {
		local name="$1"; local code="$2"; local msg="$3"
		record_failure "$name" "$code" "$msg"
		record_step_result "$name" "false" "$(end_step_timer "$name")" "$code" "$msg" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $name 실패"
	}

	# 유틸: ConfigMap index.html 출력 공통 함수
	s7_print_configmap_index_html_from_body() {
		local body="$1"
		# jq 사용 가능 여부 확인 및 JSON 유효성 검사
		if ! command -v jq >/dev/null 2>&1 || ! echo "$body" | jq -e . >/dev/null 2>&1; then
			echo "$body"
			return 0
		fi
		local cm_name=$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // .metadata.name // .data.name // "-"' 2>/dev/null)
		local index_html=$(echo "$body" | jq -r '.data.data.data["index.html"] // .data.data["index.html"] // .data.data.binaryData["index.html"] // "-"' 2>/dev/null)
		echo ""
		echo "   ✔ ConfigMap 출력"
		echo "     >> ConfigMap Name: \"$cm_name\""
		echo "     >> Index.html Content: $index_html"
		echo ""
		return 0
	}

	# 유틸: DestinationRule 상세 출력 (Name/Namespace/Host/Subsets/Applied VS)
	s7_print_destinationrule_detail_from_body() {
		local dr_body="$1"
		if ! command -v jq >/dev/null 2>&1 || ! echo "$dr_body" | jq -e . >/dev/null 2>&1; then
			echo "$dr_body"
			return 0
		fi
		local name=$(echo "$dr_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .metadata.name // "-"' 2>/dev/null)
		local ns=$(echo "$dr_body" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // .metadata.namespace // "-"' 2>/dev/null)
		local host=$(echo "$dr_body" | jq -r '.data.data.spec.host // .data.spec.host // .spec.host // "-"' 2>/dev/null)
		local subsets=$(echo "$dr_body" | jq -r '(.data.data.spec.subsets // .data.spec.subsets // .spec.subsets // []) | map(.name // .labels.version // "-") | join(", ")' 2>/dev/null)
		
		echo ""
		echo "  📄 DestinationRule #1"
		echo "   ...  Name                : \"$name\""
		echo "   ...  Namespace           : \"$ns\""
		echo "   ...  Host                : \"$host\""
		echo "   ...  Subsets             : \"$subsets\""
		if [[ -n "$VIRTUAL_SERVICE_NAME" ]]; then
			echo "   ...  Applied VirtualServices : \"$VIRTUAL_SERVICE_NAME\""
		fi
		echo "    +++++++++++++++++++++++++++++++++++++++++++++++++++"
		echo ""
		return 0
	}

	# 유틸: Deployment 출력 통합 함수 (요약 + 상세)
	s7_print_deployment_from_body() {
		local body="$1"
		sleep 5
		echo ""

		if ! command -v jq >/dev/null 2>&1 || ! echo "$body" | jq -e . >/dev/null 2>&1; then
			echo "$body"
			return 0
		fi
		local name=$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // .metadata.name // "-"' 2>/dev/null)
		local ns=$(echo "$body" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // .metadata.namespace // "-"' 2>/dev/null)
		local ready=$(echo "$body" | jq -r '.data.data.status.readyReplicas // 0' 2>/dev/null)
		local replicas=$(echo "$body" | jq -r '.data.data.spec.replicas // 0' 2>/dev/null)
		local image=$(echo "$body" | jq -r '.data.data.spec.template.spec.containers[0].image // "-"' 2>/dev/null)
		local selector=$(echo "$body" | jq -r '.data.data.spec.selector.matchLabels // .data.spec.selector.matchLabels // .spec.selector.matchLabels // {} | to_entries | map("\(.key)=\(.value)") | join(",")' 2>/dev/null)
		echo "   📄 Deployment"
		echo "     - Name      : \"$name\""
		echo "     - Selector  : \"$selector\""
		echo "     - Namespace : \"$ns\""
		echo "     - Replicas  : $ready/$replicas"
		echo "     - Image     : $image"
		echo "    ++++++++++++++++++++++++++++++++++++++++++++++++++"	
		echo ""
		return 0
	}

	# 유틸: Service 상세 출력 공통 함수 (이름/네임스페이스/타입/클러스터IP/셀렉터/포트들)
	s7_print_service_detail_from_body() {
		local body="$1"
		if ! command -v jq >/dev/null 2>&1 || ! echo "$body" | jq -e . >/dev/null 2>&1; then
			echo "$body"
			return 0
		fi

		local name=$(echo "$body" | jq -r '.data.data.metadata.name // .data.metadata.name // .metadata.name // "-"' 2>/dev/null)
		local ns=$(echo "$body" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // .metadata.namespace // "-"' 2>/dev/null)
		local stype=$(echo "$body" | jq -r '.data.data.spec.type // .data.spec.type // .spec.type // "-"' 2>/dev/null)
		local cip=$(echo "$body" | jq -r '.data.data.spec.clusterIP // .data.spec.clusterIP // .spec.clusterIP // "-"' 2>/dev/null)
		local selector=$(echo "$body" | jq -c '.data.data.spec.selector // .data.spec.selector // .spec.selector // {}' 2>/dev/null)
		
		echo ""
		echo "   📄 Kubernetes Service Info"
		echo "     - Name       : \"$name\""
		echo "     - Namespace  : \"$ns\""
		echo "     - Type       : \"$stype\""
		echo "     - Cluster IP : \"$cip\""
		echo "     - Selector   : $selector"
		# Ports
		local ports_json=$(echo "$body" | jq -c '.data.data.spec.ports // .data.spec.ports // .spec.ports // []' 2>/dev/null)
		local idx=1
		echo "     - Ports"
		echo "$ports_json" | jq -c '.[]' | while IFS= read -r p; do
			local port=$(echo "$p" | jq -r '.port // "-"')
			local protocol=$(echo "$p" | jq -r '.protocol // "-"')
			local tport=$(echo "$p" | jq -r '.targetPort // "-"')
			echo "      ㄴ Port #$idx"
			echo "        •  Port       : \"$port\""
			echo "        •  Protocol   : \"$protocol\""
			echo "        •  Target Port: \"$tport\""
			idx=$((idx+1))
		done
		echo ""
		return 0
	}

	# 유틸: VirtualService 상세 출력 (게이트웨이 정보 포함)
	s7_print_virtualservice_detail_from_bodies() {
		local vs_body="$1"
		if ! command -v jq >/dev/null 2>&1 || ! echo "$vs_body" | jq -e . >/dev/null 2>&1; then
			echo "$vs_body"
			return 0
		fi
		local name=$(echo "$vs_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .metadata.name // "-"' 2>/dev/null)
		local ns=$(echo "$vs_body" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // .metadata.namespace // "-"' 2>/dev/null)
		local gateway=$(echo "$vs_body" | jq -r '.data.data.spec.gateways[0] // .data.spec.gateways[0] // .spec.gateways[0] // "-"' 2>/dev/null)
		# 목적지 서비스(host) 목록과 고유 개수
		local hosts=$(echo "$vs_body" | jq -r '.data.data.spec.hosts // .data.spec.hosts // .spec.hosts // [] | join(", ")' 2>/dev/null)
		local routes=$(echo "$vs_body" | jq -c '.data.data.spec.http[0].route // .data.spec.http[0].route // .spec.http[0].route // []')
		local route1_host=$(echo "$routes" | jq -r '.[0].destination.host // "-"')
		local route1_subset=$(echo "$routes" | jq -r '.[0].destination.subset // "-"')
		local route1_weight=$(echo "$routes" | jq -r '.[0].weight // "-"')
		local route2_host=$(echo "$routes" | jq -r '.[1].destination.host // "-"')
		local route2_subset=$(echo "$routes" | jq -r '.[1].destination.subset // "-"')
		local route2_weight=$(echo "$routes" | jq -r '.[1].weight // "-"')
		local unique_count=$(echo "$routes" | jq -r '[.[].destination.host] | unique | length' 2>/dev/null)

		echo "  📄 VirtualService #1"
		echo "   ...  Name                : \"$name\""
		echo "   ...  Namespace           : \"$ns\""
		echo "   ...  Gateway             : \"$gateway\""
		echo "   ...  Hosts               : \"$hosts\""
		echo "   ...  Route #1            : host=\"$route1_host\", subset=\"$route1_subset\", weight=$route1_weight"
		echo "   ...  Route #2            : host=\"$route2_host\", subset=\"$route2_subset\", weight=$route2_weight"
		echo "   ...  Connected SVC Count : \"$unique_count\""
		echo ""
		return 0
	}

	# 유틸: Gateway 상세 출력 (연결된 VirtualService 이름 포함)
	s7_print_gateway_detail_from_bodies() {
		local gw_body="$1"
		if ! command -v jq >/dev/null 2>&1 || ! echo "$gw_body" | jq -e . >/dev/null 2>&1; then
			echo "$gw_body"
			return 0
		fi
		local name=$(echo "$gw_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .metadata.name // "-"' 2>/dev/null)
		local ns=$(echo "$gw_body" | jq -r '.data.data.metadata.namespace // .data.metadata.namespace // .metadata.namespace // "-"' 2>/dev/null)
		local portnum=$(echo "$gw_body" | jq -r '.data.data.spec.servers[0].port.number // .data.spec.servers[0].port.number // .spec.servers[0].port.number // "-"' 2>/dev/null)
		local selector=$(echo "$gw_body" | jq -r '(.data.data.spec.selector // .data.spec.selector // .spec.selector // {}) | to_entries | map("\(.key)=\(.value)") | join(",") // "-"' 2>/dev/null)

		local kind=$(echo "$gw_body" | jq -r '.data.data.kind // .data.kind // .kind // "Gateway"' 2>/dev/null)
		local hosts_join=$(echo "$gw_body" | jq -r '.data.data.spec.servers[0].hosts // .data.spec.servers[0].hosts // .spec.servers[0].hosts // [] | join(", ")' 2>/dev/null)
		local protocol=$(echo "$gw_body" | jq -r '.data.data.spec.servers[0].port.protocol // .data.spec.servers[0].port.protocol // .spec.servers[0].port.protocol // "-"' 2>/dev/null)

		echo ""
		echo "  📄 Gateway #1"
		echo "   ...  Name       : \"$name\""
		echo "   ...  Kind       : \"$kind\""
		echo "   ...  Namespace  : \"$ns\""
		echo "   ...  Hosts      : \"$hosts_join\""
		echo "   ...  Port       : $protocol : $portnum"
		echo "   ...  Selector   : \"$selector\""
		echo ""
		return 0
	}

# =============================================================================
# 서비스 메시 구성 및 연결 확인
# =============================================================================
	# -----------------------------------------------------------------------------
	# 1단계: 네임스페이스 Istio 활성화
	# -----------------------------------------------------------------------------
	echo "📋 1. (INT-VLA-082) service-mesh pre-setting 1 - namespace에 istio 비활성화 > 활성화로 변경"
	local stage1_ok=true
	echo ""

	((step_count++))
	local step_name="1-1. [AT-VLA-S07-001] Namespace Istio 활성화 (post)"
	# 📋 줄은 call_api_post_with_parsing → print_api_success 에서 동일 스텝명이 출력됨 (중복 방지)
	start_step_timer "$step_name"

	local body_ns_istio_raw=$(ISTIO_ENABLED="$ISTIO_ENABLED" envsubst < "$TEMPLATE_DIR/istio.json")
	local body_ns_istio="$body_ns_istio_raw"
	if command -v jq >/dev/null 2>&1 && echo "$body_ns_istio_raw" | jq -e . >/dev/null 2>&1; then
		body_ns_istio=$(echo "$body_ns_istio_raw" | jq '.istio = ((.istio|tostring|ascii_downcase) == "true")')
	fi

	# 공통 파서 사용: POST 결과 형식화 출력
	if call_api_post_with_parsing "/namespaces/$NAMESPACE/istio-injected" "$body_ns_istio" "$step_name"; then
		mark_success "$step_name" "$LAST_HTTP_CODE"
	else
		mark_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
		stage1_ok=false
	fi

	echo ""

	if [[ "$stage1_ok" == true ]]; then
		((step_count++))
		step_name="1-2. [AT-VLA-S07-002] Namespace Istio 상태 확인 (get)"
		start_step_timer "$step_name"
		call_api_get_with_parsing "/namespaces/$NAMESPACE" "$step_name"
		sleep 5
		echo ""

		local chk_resp=$(api_get_with_status "/namespaces/$NAMESPACE" "$step_name")
		parse_api_response "$chk_resp"
		local chk_code="$API_PARSE_HTTP_CODE"
		local chk_body="$API_PARSE_RESPONSE_BODY"
		local chk_ok=$(echo "$chk_body" | jq -r '.success // empty' 2>/dev/null)

		# 파싱: Namespace 이름과 istio-injection 라벨
		local ns_name=$(echo "$chk_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .data.name // "-"' 2>/dev/null)
		local istio_injection=$(echo "$chk_body" | jq -r '.data.data.metadata.labels["istio-injection"] // .data.metadata.labels["istio-injection"] // "-"' 2>/dev/null)
		local istio_injection_lc=$(echo "$istio_injection" | tr '[:upper:]' '[:lower:]')
		if [[ "$chk_code" =~ ^(200|201|202)$ && "$chk_ok" == "true" && ("$istio_injection_lc" == "enabled" ) ]]; then
			echo "   ✔ Namespace Istio 활성화 완료"
			echo "    >> Namespace:  \"${ns_name:-\"-\"}\""
			echo "    >> Istio Injection:  \"${istio_injection:-\"-\"}\""
			mark_success "$step_name" "$chk_code"
		else
			echo "   ✔ Namespace Istio 활성화 실패"
			echo "    >> Namespace:  \"${ns_name:-\"-\"}\""
			echo "    >> Istio Injection:  \"${istio_injection:-\"-\"}\""
			mark_failure "$step_name" "$chk_code" "$chk_body"; stage1_ok=false
		fi
	fi

	echo ""

	if [[ "$stage1_ok" == true ]]; then
		((success_stages++))
		echo " 🎉 1단계 완료: 네임스페이스 Istio 활성화"
	else
		((failure_count++))
		echo " ❌ 1단계 실패: 네임스페이스 Istio 활성화 실패"
		failed_stage_names+=("1단계: 네임스페이스 Istio 활성화 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# -----------------------------------------------------------------------------
	# 2단계: 버전별 페이지 설정(ConfigMap) 생성 및 확인
	# -----------------------------------------------------------------------------
	echo "📋 2. (INT-VLA-083) service-mesh pre-setting 2 - configmap 생성"
	echo ""
	local stage2_ok=true

	((step_count++))
	local step_name="2-1. [AT-VLA-S07-003] ConfigMap(v1) 생성 (post)"
	start_step_timer "$step_name"
	local body_cfg1=$(CONFIG_1_NAME="$CONFIG_1_NAME" envsubst < "$TEMPLATE_DIR/config1.json")
	if call_api_post_with_parsing "/namespaces/$NAMESPACE/configmaps" "$body_cfg1" "$step_name" "CONFIG_1_NAME" "$CONFIG_1_NAME"; then
		mark_success "$step_name" "$LAST_HTTP_CODE"
	else
		mark_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"; stage2_ok=false
	fi

	echo ""

	if [[ "$stage2_ok" == true ]]; then
		((step_count++))
		step_name="2-2. [AT-VLA-S07-004] ConfigMap(v1) 확인 (get)"
		start_step_timer "$step_name"
		local get1=$(api_get_with_status "/namespaces/$NAMESPACE/configmaps/$CONFIG_1_NAME" "$step_name")
		call_api_get_with_parsing "/namespaces/$NAMESPACE/configmaps/$CONFIG_1_NAME" "$step_name"
		parse_api_response "$get1"
		local code1="$API_PARSE_HTTP_CODE"
		local body1="$API_PARSE_RESPONSE_BODY"
		local ok1=$(echo "$body1" | jq -r '.success // empty' 2>/dev/null)
		if [[ "$code1" =~ ^(200|201|202)$ && "$ok1" == "true" ]]; then
			s7_print_configmap_index_html_from_body "$body1"
			mark_success "$step_name" "$code1"
		else
			mark_failure "$step_name" "$code1" "$body1"; stage2_ok=false
		fi
	fi

	echo ""

	if [[ "$stage2_ok" == true ]]; then
		((step_count++))
		step_name="2-3. [AT-VLA-S07-003] ConfigMap(v2) 생성 (post)"
		start_step_timer "$step_name"
		local body_cfg2=$(CONFIG_2_NAME="$CONFIG_2_NAME" envsubst < "$TEMPLATE_DIR/config2.json")
		if call_api_post_with_parsing "/namespaces/$NAMESPACE/configmaps" "$body_cfg2" "$step_name" "CONFIG_2_NAME" "$CONFIG_2_NAME"; then
			mark_success "$step_name" "$LAST_HTTP_CODE"
		else
			mark_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"; stage2_ok=false
		fi
	fi

	echo ""

	if [[ "$stage2_ok" == true ]]; then
		((step_count++))
		step_name="2-4. [AT-VLA-S07-004] ConfigMap(v2) 확인 (get)"
		start_step_timer "$step_name"
		local get2=$(api_get_with_status "/namespaces/$NAMESPACE/configmaps/$CONFIG_2_NAME" "$step_name")
		call_api_get_with_parsing "/namespaces/$NAMESPACE/configmaps/$CONFIG_2_NAME" "$step_name"
		parse_api_response "$get2"
		local code2="$API_PARSE_HTTP_CODE"
		local body2="$API_PARSE_RESPONSE_BODY"
		local ok2=$(echo "$body2" | jq -r '.success // empty' 2>/dev/null)
		if [[ "$code2" =~ ^(200|201|202)$ && "$ok2" == "true" ]]; then
			s7_print_configmap_index_html_from_body "$body2"
			mark_success "$step_name" "$code2"
		else
			mark_failure "$step_name" "$code2" "$body2"; stage2_ok=false
		fi
	fi

	echo ""

	if [[ "$stage2_ok" == true ]]; then
		((success_stages++))
		echo " 🎉 2단계 완료: ConfigMap 생성/확인"
	else
		((failure_count++))
		echo " ❌ 2단계 실패: ConfigMap 생성/확인 실패"
		failed_stage_names+=("2단계: ConfigMap 생성/확인 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# -----------------------------------------------------------------------------
	# 3단계: 버전별 Deployment 생성 및 확인
	# -----------------------------------------------------------------------------
	echo "📋 3. (INT-VLA-084) servicemesh - deployment 생성"
	local stage3_ok=true
	echo ""

	((step_count++))
	step_name="3-1. [AT-VLA-S07-005] Deployment(v1) 생성 (post)"
	start_step_timer "$step_name"
	local body_d1=$(DEPLOYMENT_1_NAME="$DEPLOYMENT_1_NAME" CONFIG_1_NAME="$CONFIG_1_NAME" CONTAINER_NAME="$CONTAINER_NAME" IMAGE_A="$IMAGE_A" NAMESPACE="$NAMESPACE" WORKER_NODE_NAME="$WORKER_NODE_NAME" envsubst < "$TEMPLATE_DIR/deploy1.json")

	if call_api_post_with_parsing "/namespaces/$NAMESPACE/deployments" "$body_d1" "$step_name" "DEPLOYMENT_1_NAME" "$DEPLOYMENT_1_NAME"; then
		mark_success "$step_name" "$LAST_HTTP_CODE"
	else
		mark_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"; stage3_ok=false
	fi

	echo ""

	if [[ "$stage3_ok" == true ]]; then
		sleep 5
		((step_count++))
		step_name="3-2. [AT-VLA-S07-006] Deployment(v1) 확인 (get)"
		start_step_timer "$step_name"
		call_api_get_with_parsing "/namespaces/$NAMESPACE/deployments/$DEPLOYMENT_1_NAME" "$step_name"
		local g1=$(api_get_with_status "/namespaces/$NAMESPACE/deployments/$DEPLOYMENT_1_NAME" "$step_name")
		parse_api_response "$g1"
		local c1="$API_PARSE_HTTP_CODE"
		local b1="$API_PARSE_RESPONSE_BODY"
		local ok=$(echo "$b1" | jq -r '.success // empty' 2>/dev/null)
		if [[ "$c1" =~ ^(200|201|202)$ && "$ok" == "true" ]]; then
			s7_print_deployment_from_body "$b1"
			mark_success "$step_name" "$c1"
		else
			mark_failure "$step_name" "$c1" "$b1"; stage3_ok=false
		fi
	fi

	echo ""

	if [[ "$stage3_ok" == true ]]; then
		((step_count++))
		step_name="3-3. [AT-VLA-S07-005] Deployment(v2) 생성 (post)"
		start_step_timer "$step_name"
		local body_d2=$(DEPLOYMENT_2_NAME="$DEPLOYMENT_2_NAME" CONFIG_2_NAME="$CONFIG_2_NAME" CONTAINER_NAME="$CONTAINER_NAME" IMAGE_A="$IMAGE_A" NAMESPACE="$NAMESPACE" WORKER_NODE_NAME="$WORKER_NODE_NAME" envsubst < "$TEMPLATE_DIR/deploy2.json")

		if call_api_post_with_parsing "/namespaces/$NAMESPACE/deployments" "$body_d2" "$step_name" "DEPLOYMENT_2_NAME" "$DEPLOYMENT_2_NAME"; then
			mark_success "$step_name" "$LAST_HTTP_CODE"
		else
			mark_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"; stage3_ok=false
		fi
	fi

	echo ""

	if [[ "$stage3_ok" == true ]]; then
		sleep 5
		((step_count++))
		step_name="3-4. [AT-VLA-S07-006] Deployment(v2) 확인 (get)"
		start_step_timer "$step_name"
		call_api_get_with_parsing "/namespaces/$NAMESPACE/deployments/$DEPLOYMENT_2_NAME" "$step_name"
		local g2=$(api_get_with_status "/namespaces/$NAMESPACE/deployments/$DEPLOYMENT_2_NAME" "$step_name")
		parse_api_response "$g2"
		local c2="$API_PARSE_HTTP_CODE"
		local b2="$API_PARSE_RESPONSE_BODY"
		local ok2=$(echo "$b2" | jq -r '.success // empty' 2>/dev/null)
		if [[ "$c2" =~ ^(200|201|202)$ && "$ok2" == "true" ]]; then
			s7_print_deployment_from_body "$b2"
			mark_success "$step_name" "$c2"
		else
			mark_failure "$step_name" "$c2" "$b2"; stage3_ok=false
		fi
	fi

	echo ""

	# 3-5: 두 Deployment에서 생성된 Pod 상세 확인
	if [[ "$stage3_ok" == true ]]; then
		((step_count++))
		step_name="3-5. [AT-VLA-S07-007] Deployment로부터 생성된 Pod 상세 확인 (get)"
		echo "📋 $step_name"
		start_step_timer "$step_name"

		echo "   ⏱ Pod running을 위해 10초 대기..."
		sleep 10
		echo ""

		local pods_resp=$(api_get_with_status "/namespaces/$NAMESPACE/pods" "$step_name")
		parse_api_response "$pods_resp"
		local pods_code="$API_PARSE_HTTP_CODE"
		local pods_body="$API_PARSE_RESPONSE_BODY"
		local pods_ok=$(echo "$pods_body" | jq -r '.success // empty' 2>/dev/null)
		
		# selector: label app=service-mesh, version in {v1, v2}
		local matched_list=$(echo "$pods_body" | jq -c '.data.items // .data.data.items // [] | map(select(.metadata.labels.app=="service-mesh" and (.metadata.labels.version=="v1" or .metadata.labels.version=="v2")))' 2>/dev/null)
		local all_running=true
		local matched_count=0
		
		if [[ "$pods_code" =~ ^(200|201|202)$ && "$pods_ok" == "true" ]]; then
			# iterate and print like screenshot (no subshell for state updates)
			while IFS= read -r pod; do
				[[ -z "$pod" ]] && continue
				local pod_name=$(echo "$pod" | jq -r '.metadata.name')
				local ns=$(echo "$pod" | jq -r '.metadata.namespace')
				local phase=$(echo "$pod" | jq -r '.status.phase')
				local pod_ip=$(echo "$pod" | jq -r '.status.podIP // "-"')
				local host_ip=$(echo "$pod" | jq -r '.status.hostIP // "-"')
				local node_name=$(echo "$pod" | jq -r '.spec.nodeName // "-"')
				echo "    ✔ Matched Pod: \"$pod_name\""
				echo "     - Namespace : \"$ns\""
				echo "     - Phase     : \"$phase\""
				echo "     - Pod IP    : \"$pod_ip\""
				echo "     - Host IP   : \"$host_ip\""
				echo "     - Node      : \"$node_name\""
				echo ""
				# containers
				echo "$pod" | jq -c '.spec.containers[]' | while IFS= read -r c; do
					local cname=$(echo "$c" | jq -r '.name')
					local cimg=$(echo "$c" | jq -r '.image')
					# 상태는 status.containerStatuses와 매칭 필요
					local cstatus=$(echo "$pod" | jq -r --arg n "$cname" '.status.containerStatuses[]? | select(.name==$n) | .ready')
					local crestart=$(echo "$pod" | jq -r --arg n "$cname" '.status.containerStatuses[]? | select(.name==$n) | .restartCount')
					echo "     - Container: $cname"
					echo "        - Image  : $cimg"
					echo "        - Ready  : \"${cstatus:-"-"}\""
					echo "        - Restart: \"${crestart:-"-"}\""
					echo ""
				done
				# pass condition
				if [[ "$(echo "$phase" | tr '[:upper:]' '[:lower:]')" != "running" ]]; then
					all_running=false
				fi
				matched_count=$((matched_count+1))
			done < <(echo "$matched_list" | jq -c '.[]')
			if [[ "$all_running" == true && $matched_count -gt 0 ]]; then
				mark_success "$step_name" "$pods_code"
			else
				mark_failure "$step_name" "$pods_code" "$pods_body"
				stage3_ok=false
			fi
		else
			mark_failure "$step_name" "$pods_code" "$pods_body"
			stage3_ok=false
		fi
	fi

	echo ""

	if [[ "$stage3_ok" == true ]]; then
		((success_stages++))
		echo " 🎉 3단계 완료: Deployment 생성/확인"
	else
		((failure_count++))
		echo " ❌ 3단계 실패: Deployment 생성/확인 실패"
		failed_stage_names+=("3단계: Deployment 생성/확인 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# -----------------------------------------------------------------------------
	# 4단계: Service 생성 및 확인
	# -----------------------------------------------------------------------------
	echo "📋 4. (INT-VLA-085) servicemesh - service 생성"
	local stage4_ok=true

	((step_count++))
	step_name="4-1. [AT-VLA-S07-008] Service 생성 (post)"
	start_step_timer "$step_name"
	local body_svc=$(SERVICE_NAME="$SERVICE_NAME" envsubst < "$TEMPLATE_DIR/service.json")
	if call_api_post_with_parsing "/namespaces/$NAMESPACE/services" "$body_svc" "$step_name" "SERVICE_NAME" "$SERVICE_NAME"; then
		mark_success "$step_name" "$LAST_HTTP_CODE"
	else
		mark_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"; stage4_ok=false
	fi

	echo ""

	if [[ "$stage4_ok" == true ]]; then
		((step_count++))
		step_name="4-2. [AT-VLA-S07-009] Service 확인 (get)"
		start_step_timer "$step_name"
		call_api_get_with_parsing "/namespaces/$NAMESPACE/services/$SERVICE_NAME" "$step_name"
		local gs=$(api_get_with_status "/namespaces/$NAMESPACE/services/$SERVICE_NAME" "$step_name")
		parse_api_response "$gs"
		local cs="$API_PARSE_HTTP_CODE"
		local bs="$API_PARSE_RESPONSE_BODY"
		local oks=$(echo "$bs" | jq -r '.success // empty' 2>/dev/null)
		if [[ "$cs" =~ ^(200|201|202)$ && "$oks" == "true" ]]; then
			s7_print_service_detail_from_body "$bs"
			mark_success "$step_name" "$cs"
		else
			mark_failure "$step_name" "$cs" "$bs"; stage4_ok=false
		fi
	fi

	echo ""

	if [[ "$stage4_ok" == true ]]; then
		((success_stages++))
		echo " 🎉 4단계 완료: 서비스 생성/확인"
	else
		((failure_count++))
		echo " ❌ 4단계 실패: 서비스 생성/확인 실패"
		failed_stage_names+=("4단계: 서비스 생성/확인 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# -----------------------------------------------------------------------------
	# 5단계: VirtualService 생성 및 확인
	# -----------------------------------------------------------------------------
	echo "📋 5. (INT-VLA-087) servicemesh - virtualservice 생성"
	local stage5_ok=true

	((step_count++))
	step_name="5-1. [AT-VLA-S07-012] VirtualService 생성 (post)"
	start_step_timer "$step_name"

	local body_vs_raw=$(VIRTUAL_SERVICE_NAME="$VIRTUAL_SERVICE_NAME" GATEWAY_NAME="$GATEWAY_NAME" SERVICE_NAME="$SERVICE_NAME" WEIGHT_1="$WEIGHT_1" WEIGHT_2="$WEIGHT_2" envsubst < "$TEMPLATE_DIR/virtualservice.json")
	local body_vs="$body_vs_raw"
	# weight 값이 문자열로 들어온 경우 정수로 변환
	if command -v jq >/dev/null 2>&1 && echo "$body_vs_raw" | jq -e . >/dev/null 2>&1; then
		body_vs=$(echo "$body_vs_raw" | jq '.value.spec.http[0].route[0].weight |= (.|tostring|tonumber) | .value.spec.http[0].route[1].weight |= (.|tostring|tonumber)')
	fi
	
	if call_api_post_with_parsing "/namespaces/$NAMESPACE/virtualservices" "$body_vs" "$step_name" "VIRTUAL_SERVICE_NAME" "$VIRTUAL_SERVICE_NAME"; then
		mark_success "$step_name" "$LAST_HTTP_CODE"
	else
		mark_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"; stage5_ok=false
	fi

	echo ""

	if [[ "$stage5_ok" == true ]]; then
		((step_count++))
		step_name="5-2. [AT-VLA-S07-013] VirtualService 상세 확인 (get)"
		start_step_timer "$step_name"
		call_api_get_with_parsing "/namespaces/$NAMESPACE/virtualservices/$VIRTUAL_SERVICE_NAME" "$step_name"
		local vsl=$(api_get_with_status "/namespaces/$NAMESPACE/virtualservices/$VIRTUAL_SERVICE_NAME" "$step_name")
		parse_api_response "$vsl"
		local vsc="$API_PARSE_HTTP_CODE"
		local vsb="$API_PARSE_RESPONSE_BODY"
		local vsok=$(echo "$vsb" | jq -r '.success // empty' 2>/dev/null)

		if [[ "$vsc" =~ ^(200|201|202)$ && "$vsok" == "true" ]]; then
			echo ""
			s7_print_virtualservice_detail_from_bodies "$vsb"
			mark_success "$step_name" "$vsc"
		else
			mark_failure "$step_name" "$vsc" "$vsb"; stage5_ok=false
		fi
	fi

	echo ""

	if [[ "$stage5_ok" == true ]]; then
		((success_stages++))
		echo " 🎉 5단계 완료: VirtualService 생성/확인"
	else
		((failure_count++))
		echo " ❌ 5단계 실패: VirtualService 생성/확인 실패"
		failed_stage_names+=("5단계: VirtualService 생성/확인 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# -----------------------------------------------------------------------------
	# 6단계: Gateway 생성 및 확인
	# -----------------------------------------------------------------------------
	echo "📋 6. (INT-VLA-086) servicemesh - gateway 생성"
	local stage6_ok=true

	((step_count++))
	step_name="6-1. [AT-VLA-S07-010] Gateway 생성 (post)"
	start_step_timer "$step_name"
	local body_gw=$(GATEWAY_NAME="$GATEWAY_NAME" envsubst < "$TEMPLATE_DIR/gateway.json")
	if call_api_post_with_parsing "/namespaces/$NAMESPACE/gateways" "$body_gw" "$step_name" "GATEWAY_NAME" "$GATEWAY_NAME"; then
		mark_success "$step_name" "$LAST_HTTP_CODE"
	else
		mark_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"; stage6_ok=false
	fi

	echo ""
	sleep 10

	if [[ "$stage6_ok" == true ]]; then
		((step_count++))
		step_name="6-2. [AT-VLA-S07-011] Gateway 상세 확인 (get)"
		start_step_timer "$step_name"
		call_api_get_with_parsing "/namespaces/$NAMESPACE/gateways/$GATEWAY_NAME" "$step_name"
		local gl=$(api_get_with_status "/namespaces/$NAMESPACE/gateways/$GATEWAY_NAME" "$step_name")
		parse_api_response "$gl"
		local gc="$API_PARSE_HTTP_CODE"
		local gb="$API_PARSE_RESPONSE_BODY"
		local gok=$(echo "$gb" | jq -r '.success // empty' 2>/dev/null)

		if [[ "$gc" =~ ^(200|201|202)$ && "$gok" == "true" ]]; then
			s7_print_gateway_detail_from_bodies "$gb"
			mark_success "$step_name" "$gc"
		else
			mark_failure "$step_name" "$gc" "$gb"; stage6_ok=false
		fi
	fi

	echo ""

	if [[ "$stage6_ok" == true ]]; then
		((success_stages++))
		echo " 🎉 6단계 완료: Gateway 생성/확인"
	else
		((failure_count++))
		echo " ❌ 6단계 실패: Gateway 생성/확인 실패"
		failed_stage_names+=("6단계: Gateway 생성/확인 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""

	# -----------------------------------------------------------------------------
	# 7단계: DestinationRule 생성 및 확인
	# -----------------------------------------------------------------------------
	echo "📋 7. (INT-VLA-088) servicemesh - 트래픽 정책 생성"
	local stage7_ok=true

	((step_count++))
	step_name="7-1. [AT-VLA-S07-014] Destination Rule 생성 (post)"
	start_step_timer "$step_name"
	local body_dr=$(DESTINATION_RULE_NAME="$DESTINATION_RULE_NAME" SERVICE_NAME="$SERVICE_NAME" envsubst < "$TEMPLATE_DIR/destinationrules.json")
	if call_api_post_with_parsing "/namespaces/$NAMESPACE/destinationrules" "$body_dr" "$step_name" "DESTINATION_RULE_NAME" "$DESTINATION_RULE_NAME"; then
		mark_success "$step_name" "$LAST_HTTP_CODE"
	else
		mark_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"; stage7_ok=false
	fi

	echo ""

	if [[ "$stage7_ok" == true ]]; then
		((step_count++))
		step_name="7-2. [AT-VLA-S07-015] DestinationRule 목록 확인 (get)"
		start_step_timer "$step_name"
		call_api_get_with_parsing "/namespaces/$NAMESPACE/destinationrules/$DESTINATION_RULE_NAME" "$step_name"
		local drl=$(api_get_with_status "/namespaces/$NAMESPACE/destinationrules/$DESTINATION_RULE_NAME" "$step_name")
		parse_api_response "$drl"
		local drc="$API_PARSE_HTTP_CODE"
		local drb="$API_PARSE_RESPONSE_BODY"
		local drok=$(echo "$drb" | jq -r '.success // empty' 2>/dev/null)
		if [[ "$drc" =~ ^(200|201|202)$ && "$drok" == "true" ]]; then
			s7_print_destinationrule_detail_from_body "$drb"
			mark_success "$step_name" "$drc"
		else
			mark_failure "$step_name" "$drc" "$drb"; stage7_ok=false
		fi
	fi

	echo ""

	if [[ "$stage7_ok" == true ]]; then
		((success_stages++))
		echo " 🎉 7단계 완료: DestinationRule 생성/확인"
	else
		((failure_count++))
		echo " ❌ 7단계 실패: DestinationRule 생성/확인 실패"
		failed_stage_names+=("7단계: DestinationRule 생성/확인 실패")
	fi

	echo ""
	echo "--------------------------------------------------"
	echo ""


	# =============================================================================
	# 시나리오 종료 및 요약
	# =============================================================================
	local total_stages=7
	local failure_stages=$((total_stages - success_stages))

	local scenario_duration=$(end_scenario_timer "$scenario_name")

	echo ""
	echo "=================================================="
	echo "✅ 생성된 리소스들:"
	echo "  - ConfigMap(v1): $CONFIG_1_NAME"
	echo "  - ConfigMap(v2): $CONFIG_2_NAME"
	echo "  - Deployment(v1): $DEPLOYMENT_1_NAME"
	echo "  - Deployment(v2): $DEPLOYMENT_2_NAME"
	echo "  - Service: $SERVICE_NAME"
	echo "  - Gateway: $GATEWAY_NAME"
	echo "  - VirtualService: $VIRTUAL_SERVICE_NAME"
	echo "  - DestinationRule: $DESTINATION_RULE_NAME"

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