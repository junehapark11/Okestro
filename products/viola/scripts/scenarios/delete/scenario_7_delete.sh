#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 7: 서비스 메시 구성 및 연결 확인  - 리소스 삭제
# =============================================================================

# 스크립트 디렉토리 찾기
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# 공통 스크립트 로드
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

# 템플릿 디렉토리 (all_scenarios_delete에서 source 해도 충돌 없도록 S7_ 유지)
S7_TEMPLATE_DIR="${S7_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s7}"
TEMPLATE_DIR="$S7_TEMPLATE_DIR"

# =============================================================================
# Namespace Istio 비활성화 (all_scenarios_delete에서도 재사용)
# =============================================================================
disable_namespace_istio_injection() {
	export ISTIO_ENABLED="false"
	local template_file="$S7_TEMPLATE_DIR/istio.json"
	if [[ ! -f "$template_file" ]]; then
		echo "  ⚠️ Istio 템플릿 파일을 찾을 수 없습니다: $template_file"
		return 1
	fi
	local body_ns_istio_raw=$(ISTIO_ENABLED="$ISTIO_ENABLED" envsubst < "$template_file")
	local body_ns_istio="$body_ns_istio_raw"
	if command -v jq >/dev/null 2>&1 && echo "$body_ns_istio_raw" | jq -e . >/dev/null 2>&1; then
		body_ns_istio=$(echo "$body_ns_istio_raw" | jq '.istio = ((.istio|tostring|ascii_downcase) == "true")')
	fi
	if call_api_post_with_parsing "/namespaces/$NAMESPACE/istio-injected" "$body_ns_istio" "Istio Injection 비활성화"; then
		echo "  ✅ Namespace Istio Injection 비활성화 성공"
		return 0
	else
		echo "  ⚠️ Namespace Istio Injection 비활성화 실패: HTTP $LAST_FAILURE_HTTP_CODE"
		[[ -n "$LAST_FAILURE_MESSAGE" ]] && echo "    -> $LAST_FAILURE_MESSAGE"
		return 1
	fi
}

# =============================================================================
# 시나리오 7 삭제 본문
# =============================================================================

scenario_7_service_mesh_delete() {
	local scenario_name="7. 서비스 메시 구성 및 연결 확인  - 리소스 삭제 "
	start_scenario_common "$scenario_name" "scenario_7_delete" "delete"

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
	local config1_name="$CONFIG_1_NAME"
	local config2_name="$CONFIG_2_NAME"
	local deploy1_name="$DEPLOYMENT_1_NAME"
	local deploy2_name="$DEPLOYMENT_2_NAME"
	local service_name="$SERVICE_NAME"
	local gateway_name="$GATEWAY_NAME"
	local vs_name="$VIRTUAL_SERVICE_NAME"
	local dr_name="$DESTINATION_RULE_NAME"

	# 삭제 순서: VS -> DR -> GW -> SVC -> DEPLOY(2,1) -> CM(2,1)
	# 존재 확인 엔드포인트: 네임스페이스 스코프 CRDs는 컬렉션 GET로 확인
	delete_resource() {
		local display="$1"; local type="$2"; local name="$3"; local endpoint="$4"; local list_endpoint="$5"
		((step_count++))
		echo "📋 $display"
		start_step_timer "$display"
		local exists=false
		if [[ -n "$name" ]]; then
			if [[ -n "$list_endpoint" ]]; then
				local chk=$(api_get_with_status "$list_endpoint" "$type 존재 확인")
				parse_api_response "$chk"
				local code="$API_PARSE_HTTP_CODE"
				local body="$API_PARSE_RESPONSE_BODY"
				local ok=$(echo "$body" | jq -r '.success // empty' 2>/dev/null)
				if [[ "$code" =~ ^(200|201|202)$ && "$ok" == "true" ]]; then
					local hit=$(echo "$body" | jq -r --arg n "$name" '.data[]? | select(.metadata.name==$n or .name==$n) | "hit"' 2>/dev/null)
					[[ "$hit" == "hit" ]] && exists=true
				fi
			else
				local chk=$(api_get_with_status "$endpoint" "$type 존재 확인")
				parse_api_response "$chk"
				local code="$API_PARSE_HTTP_CODE"
				local body="$API_PARSE_RESPONSE_BODY"
				local ok=$(echo "$body" | jq -r '.success // empty' 2>/dev/null)
				[[ "$code" =~ ^(200|201|202)$ && "$ok" == "true" ]] && exists=true
			fi
		fi
		if [[ "$exists" == true ]]; then
			if call_api_delete_with_parsing "$endpoint" "$display" "$name"; then
				record_step_result "$display" "true" "$(end_step_timer "$display")" "$LAST_HTTP_CODE" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				echo "  🎉 $display 완료"
				((success_count++))
			else
				record_failure "$display" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
				record_step_result "$display" "false" "$(end_step_timer "$display")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
				echo "  ❌ $display 실패"; ((failure_count++))
			fi
		else
			record_failure "$display" "" "$type가 존재하지 않음"
			record_step_result "$display" "false" "$(end_step_timer "$display")" "" "$type가 존재하지 않음" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
			echo "  ❌ $display 실패 ($type 미존재)"; ((failure_count++))
		fi
		echo ""
		echo "--------------------------------------------------"
		echo ""
	}

	echo ""

	delete_resource "1. VirtualService 삭제 (delete)" "VirtualService" "$vs_name" "/namespaces/$NAMESPACE/virtualservices/$vs_name" "/namespaces/$NAMESPACE/virtualservices"
	delete_resource "2. DestinationRule 삭제 (delete)" "DestinationRule" "$dr_name" "/namespaces/$NAMESPACE/destinationrules/$dr_name" "/namespaces/$NAMESPACE/destinationrules"
	delete_resource "3. Gateway 삭제 (delete)" "Gateway" "$gateway_name" "/namespaces/$NAMESPACE/gateways/$gateway_name" "/namespaces/$NAMESPACE/gateways"
	delete_resource "4. Service 삭제 (delete)" "Service" "$service_name" "/namespaces/$NAMESPACE/services/$service_name"
	delete_resource "5. Deployment(v2) 삭제 (delete)" "Deployment" "$deploy2_name" "/namespaces/$NAMESPACE/deployments/$deploy2_name"
	delete_resource "6. Deployment(v1) 삭제 (delete)" "Deployment" "$deploy1_name" "/namespaces/$NAMESPACE/deployments/$deploy1_name"
	delete_resource "7. ConfigMap(v2) 삭제 (delete)" "ConfigMap" "$config2_name" "/namespaces/$NAMESPACE/configmaps/$config2_name"
	delete_resource "8. ConfigMap(v1) 삭제 (delete)" "ConfigMap" "$config1_name" "/namespaces/$NAMESPACE/configmaps/$config1_name"

	# 네임스페이스 Istio 비활성화 (공통 함수 재사용)
	((step_count++))
	local step_name="9. Namespace Istio 비활성화 (post)"
	echo "📋 $step_name"; start_step_timer "$step_name"
	if disable_namespace_istio_injection; then
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-200}" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"; ((success_count++))
	else
		record_failure "$step_name" "${LAST_FAILURE_HTTP_CODE:-}" "$LAST_FAILURE_MESSAGE"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"; ((failure_count++))
	fi
	echo ""
	echo "--------------------------------------------------"
	echo ""

	# 네임스페이스 Istio 상태 확인 (라벨이 false여야 함)
	((step_count++))
	step_name="10. Namespace Istio 상태 확인 (get)"
	echo "📋 $step_name"
	start_step_timer "$step_name"

	call_api_get_with_parsing "/namespaces/$NAMESPACE" "$step_name"
	sleep 3
	echo ""
	
	local chk_resp=$(api_get_with_status "/namespaces/$NAMESPACE" "$step_name")
	parse_api_response "$chk_resp"
	local chk_code="$API_PARSE_HTTP_CODE"
	local chk_body="$API_PARSE_RESPONSE_BODY"
	local chk_ok=$(echo "$chk_body" | jq -r '.success // empty' 2>/dev/null)
	
	local ns_name=$(echo "$chk_body" | jq -r '.data.data.metadata.name // .data.metadata.name // .data.name // "-"' 2>/dev/null)
	local istio_injection=$(echo "$chk_body" | jq -r '.data.data.metadata.labels["istio-injection"] // .data.metadata.labels["istio-injection"] // "-"' 2>/dev/null)
	local istio_injection_lc=$(echo "${istio_injection:-"-"}" | tr '[:upper:]' '[:lower:]')

	# 표시용: 라벨이 없거나 '-'이면 'disabled'로 표기
	local istio_injection_display="$istio_injection"
	if [[ -z "$istio_injection_display" || "$istio_injection_display" == "-" ]]; then
		istio_injection_display="disabled"
	fi

	# 라벨이 false 면 성공 처리
	if [[ "$chk_code" =~ ^(200|201|202)$ && "$chk_ok" == "true" && ( -z "$istio_injection_lc" || "$istio_injection_lc" == "-" || "$istio_injection_lc" == "false" ) ]]; then
		echo "  ✔ Namespace Istio 비활성화 완료"
		echo "   >> Namespace:  \"${ns_name:-\"-\"}\""
		echo "   >> Istio Injection:  \"${istio_injection_display}\""
		echo ""
		record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "$chk_code" "" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  🎉 $step_name 완료"
		((success_count++))
	else
		echo "  ❌ Namespace Istio 비활성화 실패"
		echo "   >> Namespace:  \"${ns_name:-\"-\"}\""
		echo "   >> Istio Injection:  \"${istio_injection_display}\""
		echo ""
		record_failure "$step_name" "$chk_code" "$chk_body"
		record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$chk_code" "$chk_body" "$(date '+%Y-%m-%d %H:%M:%S.%3N')"
		echo "  ❌ $step_name 실패"
		((failure_count++))
	fi
	echo ""
	echo "--------------------------------------------------"
	echo ""

	# 요약 및 종료
	local scenario_duration=$(end_scenario_timer "$scenario_name")
	local timestamp_scenario=$(date '+%Y-%m-%d %H:%M:%S.%3N')
	record_scenario_result "$scenario_name" "$success_count" "$step_count" "$scenario_duration" "$timestamp_scenario"

	print_scenario_result "$scenario_name" "$scenario_duration" "$step_count" "$success_count" "$failure_count"

	local _success=0
	[[ $failure_count -eq 0 ]] && _success=1
	finish_scenario_with_logging "$scenario_name" "$_success" 1
}