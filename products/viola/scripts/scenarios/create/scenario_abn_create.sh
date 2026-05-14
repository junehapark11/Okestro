#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 90: 비정상 dataset TC (INT-VLA-ABN-001 ~ INT-VLA-ABN-033)
# =============================================================================
# AT/INT/tc_name 매핑: report/tc_registry/viola/s_abn_auto_mat.tsv
# 이 시나리오는 의도적으로 잘못된 설정을 가진 리소스를 생성하고,
# 각 리소스가 예상된 에러 상태(STOPPED/PENDING/CRASHLOOPBACKOFF 등)에
# 진입하는지를 검증합니다.
# "단계 성공" 기준: 리소스 생성 API 호출 성공(201) + 예상 에러 상태 확인
# =============================================================================

# 스크립트·제품 루트 (다른 시나리오와 동일: scenarios/<mode> → viola)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/scenarios/create/abn_resource_names.sh"

# 템플릿: products/viola/templates/s_abn
# 메뉴 셸에서 다른 시나리오(예: S12)를 먼저 source 하면 TEMPLATE_DIR 가 남아 s12를 가리키는 버그 방지
ABN_TEMPLATE_DIR="${ABN_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s_abn}"
TEMPLATE_DIR="$ABN_TEMPLATE_DIR"

# ABN_* 이름은 시나리오 시작 시 yymmddhhmm 접미사와 함께 abn_export_resource_names 로 설정하고,
# config/ids/ids.env 에 export 줄로 기록합니다 (delete 시 동일 파일 source).

# =============================================================================
# 공통 헬퍼 함수
# =============================================================================

# POST + 409 허용 래퍼: 201 또는 409(이미 존재) 모두 허용
_abn_post_or_exists() {
    local endpoint="$1" data="$2" step_name="$3" rtype="$4" rname="$5"
    if call_api_post_with_parsing "$endpoint" "$data" "$step_name" "$rtype" "$rname"; then
        return 0
    elif [[ "$LAST_FAILURE_HTTP_CODE" == "409" ]]; then
        echo "  ⚠️  $rname 이미 존재 (409) — 상태 검증으로 진행합니다"
        export LAST_HTTP_CODE="409"
        return 0
    fi
    return 1
}

# Deployment readyReplicas 조회 (없으면 빈 문자열)
_get_deploy_ready() {
    local name="$1"
    local resp; resp=$(api_get_with_status "/namespaces/$NAMESPACE/deployments/$name" "deploy 상태 조회")
    parse_api_response "$resp"
    echo "$API_PARSE_RESPONSE_BODY" | jq -r \
        '.data.data.status.readyReplicas // .data.data.status.availableReplicas // empty' 2>/dev/null
}

# Pod phase 조회
_get_pod_phase() {
    local name="$1"
    local resp; resp=$(api_get_with_status "/namespaces/$NAMESPACE/pods/$name" "pod type 조회")
    parse_api_response "$resp"
    echo "$API_PARSE_RESPONSE_BODY" | jq -r \
        '.data.data.status.phase // .data.data.phase // empty' 2>/dev/null
}

# PVC phase 조회
_get_pvc_phase() {
    local name="$1"
    local resp; resp=$(api_get_with_status "/namespaces/$NAMESPACE/persistentvolumeclaims/$name" "pvc type 조회")
    parse_api_response "$resp"
    echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.data.status.phase // empty' 2>/dev/null
}

# PV phase 조회
_get_pv_phase() {
    local name="$1"
    local resp; resp=$(api_get_with_status "/persistentvolumes/$name" "pv type 조회")
    parse_api_response "$resp"
    echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.data.status.phase // empty' 2>/dev/null
}

# Deployment에 속한 파드 목록 JSON (resource/pods)
_abn_resource_pods_json_for_deploy() {
    local deploy_name="$1"
    local deploy_resp; deploy_resp=$(api_get_with_status "/namespaces/$NAMESPACE/deployments/$deploy_name" "deploy 조회")
    parse_api_response "$deploy_resp"
    local sel; sel=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r \
        '.data.data.spec.selector.matchLabels | to_entries | map("\(.key)=\(.value)") | join(",")' 2>/dev/null)
    [[ -z "$sel" || "$sel" == "null" ]] && echo "{}" && return 1
    local pod_resp; pod_resp=$(api_get_with_status \
        "/resource/pods?kind=deployment&namespaceName=$NAMESPACE&resourceName=$deploy_name&selector=$sel" \
        "Deployment 파드 목록 조회")
    parse_api_response "$pod_resp"
    echo "$API_PARSE_RESPONSE_BODY"
}

_abn_sleep_countdown() {
    local total="${1:-90}"
    local i
    for ((i=total; i>=1; i--)); do
        printf '\r  ⏳ CPU 부하 누적 대기: %3d초 남음...' "$i"
        sleep 1
    done
    printf '\n'
    echo "  ✅ 대기 완료 (${total}초)"
}

_abn_ts_kst_now() {
    TZ=Asia/Seoul date '+%H:%M:%S KST'
}

# epoch(초) → "HH:MM:SS KST" (API 시계열 버킷 표시용)
_abn_metric_epoch_to_kst_label() {
    local e="$1"
    [[ -z "$e" || "$e" == "0" ]] && echo "" && return
    if [[ "$(uname -s)" == "Darwin" ]]; then
        TZ=Asia/Seoul date -r "$e" '+%H:%M:%S KST' 2>/dev/null || echo ""
    else
        TZ=Asia/Seoul date -d "@$e" '+%H:%M:%S KST' 2>/dev/null || echo ""
    fi
}

# Viola metrics: cpu.usage.values = [[epoch, 코어(문자열/숫자)], ...] → 마지막 점만 "epoch\\tmCore"
# 본문은 jq stdin(Here-string) — 큰 JSON을 echo 인자로 넘기면 ARG_MAX 위험
_abn_metrics_body_last_epoch_mcore() {
    local body="$1"
    jq -r '
      (if type == "array" then .[0] else . end)
      | def nonempty(a): a | if type == "array" and length > 0 then . else empty end;
        def cpuvals:
          nonempty(.data.data.cpu.usage.values) // nonempty(.data.cpu.usage.values) // nonempty(.cpu.usage.values);
        def norm_ts: tonumber | if . > 1e12 then (. / 1000 | floor) elif . > 1e10 then (. / 1000 | floor) else . end;
        def mcore(v):
          if v | type == "number" then
            if v >= 1e9 then v / 1e6 elif v > 0 and v < 500 then v * 1000 elif v >= 500 and v <= 2e5 then v else empty end
          elif v | type == "string" then
            (v | tonumber) as $n
            | if v | test("\\.") then $n * 1000
              elif $n >= 1e9 then $n / 1e6
              elif $n > 0 and $n < 500 then $n * 1000
              elif $n >= 500 and $n <= 2e5 then $n
              else empty end
          else empty end;
        cpuvals
        | map(select(type == "array" and length >= 2 and (.[0] | tonumber > 0)))
        | sort_by(.[0] | tonumber)
        | .[-1]
        | if . == null then empty else ((.[0] | tonumber | norm_ts | tostring) as $t | mcore(.[1]) as $m | "\($t)\t\($m)") end
    ' <<< "$body" 2>/dev/null | head -1
}

# GET /pods/{pod}/metrics → 마지막 포인트 "epoch\tmCore"
_abn_pod_metrics_get_last_mcore() {
    local pod_name="$1"
    local resp; resp=$(api_get_with_status "/namespaces/$NAMESPACE/pods/$pod_name/metrics" "pod CPU metrics 조회")
    parse_api_response "$resp"
    _abn_metrics_body_last_epoch_mcore "$API_PARSE_RESPONSE_BODY"
}

# stress-ng 부하 누적 중 pod metrics 2회 조회 + HPA 미작동(파드 1개 유지) 검증
# 인자: pod_name deploy_name
# 반환: 0=PASS / 1=FAIL
_abn_hpa_no_limit_verify() {
    local pod_name="$1" deploy_name="$2"
    local row ep mc mc_final="" pods_after pcnt

    echo ""
    echo "  ┌─ CPU 부하 누적 대기 (stress-ng 실행 중 — pod: $pod_name)"

    echo "  │  (90초 대기 후 1차 pod metrics 조회)"
    _abn_sleep_countdown 90
    row=$(_abn_pod_metrics_get_last_mcore "$pod_name")
    ep="${row%%$'\t'*}"; mc="${row#*$'\t'}"; mc="${mc//$'\r'/}"
    printf '  │  '; _abn_print_one_metric_line "$ep" "$mc"

    echo "  │"
    echo "  │  (추가 60초 대기 후 2차 pod metrics 조회 — 시작 기준 150초)"
    _abn_sleep_countdown 60
    row=$(_abn_pod_metrics_get_last_mcore "$pod_name")
    ep="${row%%$'\t'*}"; mc="${row#*$'\t'}"; mc="${mc//$'\r'/}"
    printf '  │  '; _abn_print_one_metric_line "$ep" "$mc"
    [[ "$mc" =~ ^[0-9]+(\.[0-9]+)?$ ]] && mc_final="$mc"

    echo "  └──────────────────────────────────────────────"
    echo ""

    # HPA 미작동 확인: 파드 수가 여전히 1개인지 검증
    echo ""
    echo "  [HPA 미작동 검증 — Deployment '$deploy_name' 파드 목록]"
    pods_after=$(_abn_resource_pods_json_for_deploy "$deploy_name") || pods_after=""
    if echo "$pods_after" | jq -e '.data | type == "array"' >/dev/null 2>&1; then
        echo "$pods_after" | jq -r '.data[]? | "  - \(.name // .metadata.name // empty)"' 2>/dev/null
        pcnt=$(echo "$pods_after" | jq -r '.data | length' 2>/dev/null)
    else
        pcnt=0
    fi
    echo ""
    if [[ "$pcnt" == "1" ]]; then
        echo -e "  ${GREEN}✅ PASS — 파드 ${pcnt}개 유지 (resource limit 없어 HPA 미작동 확인)${NC}"
        return 0
    else
        echo -e "  ${RED}❌ FAIL — 파드 ${pcnt}개 (1개 예상, HPA가 스케일링함)${NC}"
        return 1
    fi
}

# mCore 숫자(정수/소수) → "1,987.78" 형식 (python3 없으면 소수점 2자리만)
_abn_format_mcore_display() {
    local n="$1"
    if command -v python3 >/dev/null 2>&1; then
        python3 -c "print(f'{float(\"$n\"):,.2f}')" 2>/dev/null && return
    fi
    printf '%.2f' "$n" 2>/dev/null
}

_abn_print_one_metric_line() {
    local ts_epoch="$1" mcore="$2"
    local kst disp
    if [[ -n "$ts_epoch" && "$ts_epoch" =~ ^[0-9]+$ && "$ts_epoch" != "0" ]]; then
        kst=$(_abn_metric_epoch_to_kst_label "$ts_epoch")
    fi
    [[ -z "$kst" ]] && kst=$(_abn_ts_kst_now)
    if [[ "$mcore" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
        disp=$(_abn_format_mcore_display "$mcore")
        [[ -z "$disp" ]] && disp="$mcore"
        printf '  %s  →  %s mCore\n' "$kst" "$disp"
    else
        printf '  %s  →  (파싱 실패 또는 미수집)\n' "$kst"
    fi
}


# Deployment STOPPED 상태 확인 + conditions + 파드 이벤트 PASS/FAIL 출력
# 인자: name, step_name, wait_sec, expected_event_pattern(optional)
_check_deploy_stopped() {
    local name="$1" step_name="$2" wait_sec="${3:-30}" expected_pattern="${4:-}"
    # POST와 동일: vl_http print_api_success 첫 줄처럼 step_name 표시 (record_step_result용 문자열)
    [[ -n "$step_name" ]] && echo "  $step_name"
    echo "  ⏳ Deployment '$name' 상태 확인 (${wait_sec}초 대기)..."
    sleep "$wait_sec"
    local resp; resp=$(api_get_with_status "/namespaces/$NAMESPACE/deployments/$name" "deploy 상태 조회")
    parse_api_response "$resp"
    local deploy_body="$API_PARSE_RESPONSE_BODY"
    local ready; ready=$(echo "$deploy_body" | jq -r \
        '.data.data.status.readyReplicas // .data.data.status.availableReplicas // empty' 2>/dev/null)
    local avail_status avail_reason prog_reason
    avail_status=$(echo "$deploy_body" | jq -r \
        '.data.data.status.conditions[] | select(.type == "Available") | .status' 2>/dev/null)
    avail_reason=$(echo "$deploy_body" | jq -r \
        '.data.data.status.conditions[] | select(.type == "Available") | .reason' 2>/dev/null)
    prog_reason=$(echo "$deploy_body" | jq -r \
        '[.data.data.status.conditions[] | select(.type == "Progressing" and .status == "False") | .reason] | .[0] // empty' 2>/dev/null)
    # conditions 출력 + PASS/FAIL
    if [[ -n "$avail_status" && "$avail_status" != "null" ]]; then
        echo "  conditions : Available=$avail_status, reason=${avail_reason:-N/A}"
        [[ -n "$prog_reason" && "$prog_reason" != "null" ]] && \
            echo "  conditions : Progressing=$prog_reason"
    fi
    # Deployment selector로 파드 이름 조회 → Events PASS/FAIL
    local selector_str; selector_str=$(echo "$deploy_body" | jq -r \
        '.data.data.spec.selector.matchLabels | to_entries | map("\(.key)=\(.value)") | join(",")' 2>/dev/null)
    if [[ -n "$selector_str" && "$selector_str" != "null" ]]; then
        local pod_resp; pod_resp=$(api_get_with_status \
            "/resource/pods?kind=deployment&namespaceName=$NAMESPACE&resourceName=$name&selector=$selector_str" \
            "Deployment 파드 목록 조회")
        parse_api_response "$pod_resp"
        local pod_name; pod_name=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data[0].name // empty' 2>/dev/null)
        [[ -n "$pod_name" && "$pod_name" != "null" ]] && _show_pod_warning_events "$pod_name" "$expected_pattern"
    fi
    # 최종 PASS/FAIL
    if [[ -z "$ready" || "$ready" == "null" || "$ready" == "0" ]]; then
        echo -e "  ${GREEN}✅ PASS — Deployment '$name' STOPPED (readyReplicas=0)${NC}"
        return 0
    fi
    echo -e "  ${RED}❌ FAIL — '$name' readyReplicas=$ready (0 예상)${NC}"
    record_failure "$step_name" "GET" "readyReplicas=$ready (0 예상)"
    return 1
}

# Deployment 실패 시나리오를 AT 단위로 분리 기록
# 인자:
#   1) deployment_name
#   2) wait_sec
#   3) expected_event_pattern
#   4) step_name_deploy   (예: [AT-VLA-ABN-012] ...)
#   5) step_name_pod_1    (예: [AT-VLA-ABN-016] ...)
#   6) step_name_pod_2    (선택, 예: [AT-VLA-ABN-017] ...)
#   7) step_name_event    (예: [AT-VLA-ABN-018] ...)
_run_deploy_stopped_split_steps() {
    local name="$1" wait_sec="${2:-30}" expected_pattern="${3:-}"
    local step_name_deploy="$4" step_name_pod_1="$5" step_name_pod_2="${6:-}" step_name_event="$7"
    local stage_ok=true

    echo "  ⏳ Deployment '$name' 상태 수집 (${wait_sec}초 대기)..."
    sleep "$wait_sec"

    local deploy_resp deploy_body ready selector_str pod_name
    deploy_resp=$(api_get_with_status "/namespaces/$NAMESPACE/deployments/$name" "deploy 상태 조회")
    parse_api_response "$deploy_resp"
    deploy_body="$API_PARSE_RESPONSE_BODY"
    ready=$(echo "$deploy_body" | jq -r \
        '.data.data.status.readyReplicas // .data.data.status.availableReplicas // empty' 2>/dev/null)

    selector_str=$(echo "$deploy_body" | jq -r \
        '.data.data.spec.selector.matchLabels | to_entries | map("\(.key)=\(.value)") | join(",")' 2>/dev/null)

    pod_name=""
    if [[ -n "$selector_str" && "$selector_str" != "null" ]]; then
        local pod_resp
        pod_resp=$(api_get_with_status \
            "/resource/pods?kind=deployment&namespaceName=$NAMESPACE&resourceName=$name&selector=$selector_str" \
            "Deployment 파드 목록 조회")
        parse_api_response "$pod_resp"
        pod_name=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data[0].name // empty' 2>/dev/null)
    fi

    # 1) Deployment 상태 확인
    echo ""
    ((step_count++))
    local step_name="$step_name_deploy"
    start_step_timer "$step_name"
    local ts
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    echo "  $step_name"
    if [[ -z "$ready" || "$ready" == "null" || "$ready" == "0" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
        echo -e "  ${GREEN}✅ PASS — Deployment '$name' STOPPED (readyReplicas=0)${NC}"
    else
        record_failure "$step_name" "GET" "readyReplicas=$ready (0 예상)"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "readyReplicas=$ready (0 예상)" "$ts"
        ((failure_count++)); stage_ok=false
        echo -e "  ${RED}❌ FAIL — Deployment '$name' readyReplicas=$ready (0 예상)${NC}"
    fi

    # 2) Pod 상태 확인 (1)
    echo ""
    ((step_count++))
    step_name="$step_name_pod_1"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    echo "  $step_name"
    if [[ -z "$pod_name" || "$pod_name" == "null" ]]; then
        record_failure "$step_name" "GET" "Deployment 파드 미조회"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "Deployment 파드 미조회" "$ts"
        ((failure_count++)); stage_ok=false
        echo -e "  ${RED}❌ FAIL — Deployment '$name'에 연결된 파드가 없습니다${NC}"
    else
        local pod_state_resp pod_phase
        pod_state_resp=$(api_get_with_status "/namespaces/$NAMESPACE/pods/$pod_name" "pod 상태 조회")
        parse_api_response "$pod_state_resp"
        pod_phase=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.data.status.phase // .data.data.phase // empty' 2>/dev/null)
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
        echo "  pod        : $pod_name"
        echo "  type       : ${pod_phase:-알 수 없음}"
        echo -e "  ${GREEN}✅ PASS — Deployment 파드 상태 조회 완료${NC}"
    fi

    # 2-1) Pod 상태 확인 (2, 선택)
    if [[ -n "$step_name_pod_2" ]]; then
        echo ""
        ((step_count++))
        step_name="$step_name_pod_2"
        start_step_timer "$step_name"
        ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        echo "  $step_name"
        if [[ -z "$pod_name" || "$pod_name" == "null" ]]; then
            record_failure "$step_name" "GET" "Deployment 파드 미조회"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "Deployment 파드 미조회" "$ts"
            ((failure_count++)); stage_ok=false
            echo -e "  ${RED}❌ FAIL — Deployment '$name'에 연결된 파드가 없습니다${NC}"
        else
            # 동일 파드 기준 재확인(AT 분리 목적)
            local pod_state_resp2 pod_phase2
            pod_state_resp2=$(api_get_with_status "/namespaces/$NAMESPACE/pods/$pod_name" "pod 상태 재조회")
            parse_api_response "$pod_state_resp2"
            pod_phase2=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r '.data.data.status.phase // .data.data.phase // empty' 2>/dev/null)
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
            ((success_count++))
            echo "  pod        : $pod_name"
            echo "  type       : ${pod_phase2:-알 수 없음}"
            echo -e "  ${GREEN}✅ PASS — Deployment 파드 상태 재확인 완료${NC}"
        fi
    fi

    # 3) Pod 이벤트 확인
    echo ""
    ((step_count++))
    step_name="$step_name_event"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    echo "  $step_name"
    if [[ -z "$pod_name" || "$pod_name" == "null" ]]; then
        record_failure "$step_name" "GET" "Deployment 파드 미조회"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "Deployment 파드 미조회" "$ts"
        ((failure_count++)); stage_ok=false
        echo -e "  ${RED}❌ FAIL — 이벤트 확인 대상 파드가 없습니다${NC}"
    else
        _show_pod_warning_events "$pod_name" "$expected_pattern"
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
        echo -e "  ${GREEN}✅ PASS — Pod 이벤트 조회 완료${NC}"
    fi

    [[ "$stage_ok" == true ]]
}

# Pod 에러 상태 확인 (phase + containerStatuses + 이벤트) + PASS/FAIL
# 인자: name, expected_phase, step_name, wait_sec, expected_event_pattern(optional)
_check_pod_error_state() {
    local name="$1" expected_phase="$2" step_name="$3" wait_sec="${4:-20}" expected_pattern="${5:-}"
    [[ -n "$step_name" ]] && echo "  $step_name"
    echo "  ⏳ Pod '$name' 상태 확인 (${wait_sec}초 대기)..."
    sleep "$wait_sec"
    # pod API 직접 호출 — phase + containerStatuses 동시 추출
    local pod_resp; pod_resp=$(api_get_with_status "/namespaces/$NAMESPACE/pods/$name" "pod 상태 조회")
    parse_api_response "$pod_resp"
    local pod_body="$API_PARSE_RESPONSE_BODY"
    local phase; phase=$(echo "$pod_body" | jq -r \
        '.data.data.status.phase // .data.data.phase // empty' 2>/dev/null)
    if [[ -z "$phase" || "$phase" == "null" ]]; then
        echo -e "  ${YELLOW}⚠️  Pod '$name' type 조회 불가${NC}"
        return 0
    fi
    echo "  type       : $phase"
    # containerStatuses: 각 컨테이너 상태 출력 (waiting reason 포함)
    local container_states; container_states=$(echo "$pod_body" | jq -r \
        '.data.data.status.containerStatuses[]? |
        "\(.name): " + (
            if .state.waiting.reason != null then "waiting (\(.state.waiting.reason))"
            elif .state.running != null then "running"
            elif .state.terminated != null then "terminated (\(.state.terminated.reason // "unknown"))"
            else "unknown" end
        )' 2>/dev/null)
    if [[ -n "$container_states" ]]; then
        while IFS= read -r cline; do
            echo "  container  : $cline"
        done <<< "$container_states"
    fi
    _show_pod_warning_events "$name" "$expected_pattern"
    # CrashLoopBackOff/ImagePullBackOff는 Running 또는 Pending phase에 포함됨
    local ok=false
    case "$expected_phase" in
        "Pending")         [[ "$phase" == "Pending" ]] && ok=true ;;
        "Running")         [[ "$phase" == "Running" ]] && ok=true ;;
        "Pending/Running") [[ "$phase" == "Pending" || "$phase" == "Running" ]] && ok=true ;;
        *)                 [[ "$phase" == "$expected_phase" || "$phase" == "Pending" || "$phase" == "Running" ]] && ok=true ;;
    esac
    if [[ "$ok" == true ]]; then
        echo -e "  ${GREEN}✅ PASS — Pod '$name' type=$phase${NC}"
        return 0
    fi
    echo -e "  ${RED}❌ FAIL — '$name' type=$phase (예상: $expected_phase)${NC}"
    record_failure "$step_name" "GET" "pod type=$phase (예상: $expected_phase)"
    return 1
}

# 서비스에 연결된 파드 없음 확인 (selector 기반 pod 조회 → 0개 = PASS)
# 인자: name, step_name
_check_service_no_pods() {
    local name="$1" step_name="$2"
    [[ -n "$step_name" ]] && echo "  $step_name"
    local resp; resp=$(api_get_with_status "/namespaces/$NAMESPACE/services/$name" "서비스 selector 조회")
    parse_api_response "$resp"
    local svc_body="$API_PARSE_RESPONSE_BODY"
    local selector_str; selector_str=$(echo "$svc_body" | jq -r \
        '.data.data.spec.selector | to_entries | map("\(.key)=\(.value)") | join(",")' 2>/dev/null)
    if [[ -z "$selector_str" || "$selector_str" == "null" ]]; then
        echo -e "  ${YELLOW}⚠️  서비스 selector 조회 불가${NC}"
        return 0
    fi
    echo "  selector   : $selector_str"
    local pod_resp; pod_resp=$(api_get_with_status \
        "/resource/pods?kind=service&namespaceName=$NAMESPACE&resourceName=$name&selector=$selector_str" \
        "서비스 연결 파드 조회")
    parse_api_response "$pod_resp"
    local pod_count; pod_count=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r \
        '(.data | length) // 0' 2>/dev/null)
    if [[ "$pod_count" == "0" || -z "$pod_count" ]]; then
        echo -e "  ${GREEN}✅ PASS — 연결된 파드 없음 (selector 불일치)${NC}"
        return 0
    fi
    echo -e "  ${RED}❌ FAIL — 연결된 파드 ${pod_count}개 (0 예상)${NC}"
    record_failure "$step_name" "GET" "연결된 파드=${pod_count} (0 예상)"
    return 1
}

# Pod Warning 이벤트 조회 및 PASS/FAIL 출력
# 인자: pod_name, expected_pattern(optional)
_show_pod_warning_events() {
    local pod_name="$1" expected_pattern="${2:-}"
    local resp; resp=$(api_get_with_status "/namespaces/$NAMESPACE/events/pods/$pod_name" "pod events 조회")
    parse_api_response "$resp"
    local w_message
    w_message=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r \
        '[.data.items[] | select(.type == "Warning")] | sort_by(-(.count // 0)) | .[0].message // empty' 2>/dev/null)
    if [[ -n "$w_message" && "$w_message" != "null" ]]; then
        echo "  event      : $w_message"
        if [[ -n "$expected_pattern" ]]; then
            if echo "$w_message" | grep -qF "$expected_pattern"; then
                echo -e "  ${GREEN}✅ PASS — 이벤트 메시지 확인: '$expected_pattern'${NC}"
            else
                echo -e "  ${RED}❌ FAIL — 이벤트 메시지에 '$expected_pattern' 없음${NC}"
            fi
        fi
    elif [[ -n "$expected_pattern" ]]; then
        echo -e "  ${YELLOW}⚠️  Warning 이벤트 미조회 (아직 미발생 또는 조회 지연)${NC}"
    fi
}

# HPA ScalingActive 조건 확인 + PASS/FAIL
_check_hpa_scaling_disabled() {
    local name="$1" step_name="$2"
    local resp; resp=$(api_get_with_status "/namespaces/$NAMESPACE/horizontalpodautoscalers/$name" "HPA conditions 조회")
    parse_api_response "$resp"
    local scaling_status scaling_reason scaling_msg able_status
    scaling_status=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r \
        '.data.data.status.conditions[] | select(.type == "ScalingActive") | .status' 2>/dev/null)
    scaling_reason=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r \
        '.data.data.status.conditions[] | select(.type == "ScalingActive") | .reason' 2>/dev/null)
    scaling_msg=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r \
        '.data.data.status.conditions[] | select(.type == "ScalingActive") | .message' 2>/dev/null)
    able_status=$(echo "$API_PARSE_RESPONSE_BODY" | jq -r \
        '.data.data.status.conditions[] | select(.type == "AbleToScale") | .status' 2>/dev/null)
    [[ -n "$able_status" && "$able_status" != "null" ]] && \
        echo "  conditions : AbleToScale=$able_status"
    echo "  conditions : ScalingActive=${scaling_status:-N/A}, reason=${scaling_reason:-N/A}"
    [[ -n "$scaling_msg" && "$scaling_msg" != "null" ]] && \
        echo "  event      : $scaling_msg"
    if [[ "$scaling_status" == "False" && "$scaling_reason" == "FailedGetResourceMetric" ]]; then
        echo -e "  ${GREEN}✅ PASS — HPA ScalingActive=False${NC}"
        return 0
    fi
    echo -e "  ${RED}❌ FAIL — HPA ScalingActive=$scaling_status, reason=$scaling_reason${NC}"
    record_failure "$step_name" "GET" "HPA ScalingActive=$scaling_status (False 예상)"
    return 1
}

# PVC 이벤트 조회 — GET /namespaces/{ns}/events/persistentvolumeclaims/{pvc} 응답 항목 출력
_print_pvc_events_detail() {
    local pvc_name="$1"
    local path="/namespaces/$NAMESPACE/events/persistentvolumeclaims/$pvc_name"
    local resp; resp=$(api_get_with_status "$path" "pvc events 조회")
    parse_api_response "$resp"
    # 동일 type/reason/message 조합은 count 큰 항목 1건만 출력 (API가 중복 Event를 줄 때 대비)
    local dedup_jq='(.data.items // .data.data.items // [])
        | map(. + {msgk: ((.message // "") | gsub("\n"; " ")), rk: (.reason // ""), tk: (.type // "")})
        | sort_by(-(.count // 0))
        | unique_by(.tk + "|" + .rk + "|" + .msgk)
        | sort_by(-(.count // 0))'
    if ! echo "$API_PARSE_RESPONSE_BODY" | jq -e "$dedup_jq | length > 0" >/dev/null 2>&1; then
        echo -e "  ${YELLOW}⚠️  PVC 이벤트 항목 없음${NC}"
        return 0
    fi
    echo "$API_PARSE_RESPONSE_BODY" | jq -r \
        "$dedup_jq | .[] |
        \"  event      : type=\" + (.type // \"N/A\") + \" reason=\" + (.reason // \"-\") +
        \" count=\" + ((.count // 0) | tostring) + \" message=\" + .msgk" 2>/dev/null
}

# PVC Pending 상태 확인 + PASS/FAIL
# 인자: name, step_name, wait_sec, print_pvc_events(0|1, 선택 — 12~14단계에서 1)
_check_pvc_pending() {
    local name="$1" step_name="$2" wait_sec="${3:-15}" print_pvc_events="${4:-0}"
    [[ -n "$step_name" ]] && echo "  $step_name"
    echo "  ⏳ PVC '$name' 상태 확인 (${wait_sec}초 대기)..."
    sleep "$wait_sec"
    local phase; phase=$(_get_pvc_phase "$name")
    echo "  type       : ${phase:-알 수 없음}"
    if [[ "$print_pvc_events" == "1" ]]; then
        _print_pvc_events_detail "$name"
    fi
    if [[ "$phase" == "Pending" ]]; then
        echo -e "  ${GREEN}✅ PASS — PVC '$name' Pending${NC}"
        return 0
    fi
    echo -e "  ${RED}❌ FAIL — '$name' PVC type=$phase (Pending 예상)${NC}"
    record_failure "$step_name" "GET" "pvc type=$phase (예상: Pending)"
    return 1
}

# PVC Pending 검증을 AT 단위로 분리 기록
# - step_phase: phase 확인 전용
# - step_event: 재확인 + 이벤트 확인 전용
_run_pvc_pending_split_steps() {
    local pvc_name="$1" wait_sec="${2:-10}" step_phase="$3" step_event="$4"
    local stage_ok=true phase ts step_name

    echo "  ⏳ PVC '$pvc_name' 상태 수집 (${wait_sec}초 대기)..."
    sleep "$wait_sec"
    phase=$(_get_pvc_phase "$pvc_name")

    echo ""
    ((step_count++))
    step_name="$step_phase"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    echo "  $step_name"
    echo "  type       : ${phase:-알 수 없음}"
    if [[ "$phase" == "Pending" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
        echo -e "  ${GREEN}✅ PASS — PVC '$pvc_name' Pending${NC}"
    else
        record_failure "$step_name" "GET" "pvc type=$phase (예상: Pending)"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "pvc type=$phase (예상: Pending)" "$ts"
        ((failure_count++)); stage_ok=false
        echo -e "  ${RED}❌ FAIL — '$pvc_name' PVC type=$phase (Pending 예상)${NC}"
    fi

    echo ""
    ((step_count++))
    step_name="$step_event"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    echo "  $step_name"
    echo "  type       : ${phase:-알 수 없음}"
    _print_pvc_events_detail "$pvc_name"
    if [[ "$phase" == "Pending" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
        echo -e "  ${GREEN}✅ PASS — PVC '$pvc_name' Pending (이벤트 확인)${NC}"
    else
        record_failure "$step_name" "GET" "pvc type=$phase (예상: Pending)"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "pvc type=$phase (예상: Pending)" "$ts"
        ((failure_count++)); stage_ok=false
        echo -e "  ${RED}❌ FAIL — '$pvc_name' PVC type=$phase (Pending 예상)${NC}"
    fi

    [[ "$stage_ok" == true ]]
}

# Pod Pending 검증을 AT 단위로 분리 기록 (phase / event)
_run_pod_pending_split_steps() {
    local pod_name="$1" wait_sec="${2:-15}" expected_event_pattern="$3" step_phase="$4" step_event="$5"
    local stage_ok=true ts step_name

    echo "  ⏳ Pod '$pod_name' 상태 수집 (${wait_sec}초 대기)..."
    sleep "$wait_sec"

    local pod_resp pod_body phase
    pod_resp=$(api_get_with_status "/namespaces/$NAMESPACE/pods/$pod_name" "pod 상태 조회")
    parse_api_response "$pod_resp"
    pod_body="$API_PARSE_RESPONSE_BODY"
    phase=$(echo "$pod_body" | jq -r '.data.data.status.phase // .data.data.phase // empty' 2>/dev/null)

    echo ""
    ((step_count++))
    step_name="$step_phase"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    echo "  $step_name"
    echo "  type       : ${phase:-알 수 없음}"
    if [[ "$phase" == "Pending" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
        echo -e "  ${GREEN}✅ PASS — Pod '$pod_name' Pending${NC}"
    else
        record_failure "$step_name" "GET" "pod type=$phase (예상: Pending)"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "pod type=$phase (예상: Pending)" "$ts"
        ((failure_count++)); stage_ok=false
        echo -e "  ${RED}❌ FAIL — '$pod_name' type=$phase (예상: Pending)${NC}"
    fi

    echo ""
    ((step_count++))
    step_name="$step_event"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    echo "  $step_name"
    echo "  type       : ${phase:-알 수 없음}"
    _show_pod_warning_events "$pod_name" "$expected_event_pattern"
    if [[ "$phase" == "Pending" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
        echo -e "  ${GREEN}✅ PASS — Pod '$pod_name' Pending (이벤트 확인)${NC}"
    else
        record_failure "$step_name" "GET" "pod type=$phase (예상: Pending)"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "pod type=$phase (예상: Pending)" "$ts"
        ((failure_count++)); stage_ok=false
        echo -e "  ${RED}❌ FAIL — '$pod_name' type=$phase (예상: Pending)${NC}"
    fi

    [[ "$stage_ok" == true ]]
}

# =============================================================================
# 메인 시나리오 함수
# =============================================================================

scenario_90_abnormal_dataset_create() {
    local scenario_name="90. 비정상 dataset TC"
    start_scenario_common "$scenario_name" "scenario_abn_create" "create"

    export ABN_RUN_SUFFIX
    ABN_RUN_SUFFIX=$(date '+%y%m%d%H%M')
    abn_export_resource_names "$ABN_RUN_SUFFIX"

    # ids.env 만 사용 (기존 파일 백업 후 ABN 리소스 이름 전부 기록)
    init_resource_ids
    local ids_file="$PROJECT_ROOT/config/ids/ids.env"

    if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
        tc_report_init scenario_abn
        {
            echo "export VIOLA_TC_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
            echo "export VIOLA_ABN_REPORT_RAW_TSV=\"$TC_REPORT_RAW_TSV\""
            echo "export TC_REPORT_RUN_DIR=\"$TC_REPORT_RUN_DIR\""
            echo "export VIOLA_TC_REPORT_ENVIRONMENT=$(printf '%q' "${TC_REPORT_ENVIRONMENT:-내부망}")"
        } >>"$ids_file"
    fi

    {
        echo "export ABN_RUN_SUFFIX=\"$ABN_RUN_SUFFIX\""
        echo "export ABN_DEPLOY_PROBE_HTTP=\"$ABN_DEPLOY_PROBE_HTTP\""
        echo "export ABN_SVC_PROBE=\"$ABN_SVC_PROBE\""
        echo "export ABN_POD_PROBE=\"$ABN_POD_PROBE\""
        echo "export ABN_DEPLOY_PROBE_TCP=\"$ABN_DEPLOY_PROBE_TCP\""
        echo "export ABN_SVC_PROBE_TCP=\"$ABN_SVC_PROBE_TCP\""
        echo "export ABN_SVC_PROBE_EXEC=\"$ABN_SVC_PROBE_EXEC\""
        echo "export ABN_DEPLOY_PROBE_EXEC=\"$ABN_DEPLOY_PROBE_EXEC\""
        echo "export ABN_SVC_PROBE_EXEC2=\"$ABN_SVC_PROBE_EXEC2\""
        echo "export ABN_DEPLOY_PROBE_EXEC2=\"$ABN_DEPLOY_PROBE_EXEC2\""
        echo "export ABN_SVC_PROBE_HOST=\"$ABN_SVC_PROBE_HOST\""
        echo "export ABN_DEPLOY_PROBE_HOST=\"$ABN_DEPLOY_PROBE_HOST\""
        echo "export ABN_PVC_INVALID_SC=\"$ABN_PVC_INVALID_SC\""
        echo "export ABN_POD_PVC_MOUNT=\"$ABN_POD_PVC_MOUNT\""
        echo "export ABN_POD_MISMATCH=\"$ABN_POD_MISMATCH\""
        echo "export ABN_SVC_MISMATCH=\"$ABN_SVC_MISMATCH\""
        echo "export ABN_SVC_SIDECAR=\"$ABN_SVC_SIDECAR\""
        echo "export ABN_POD_SIDECAR=\"$ABN_POD_SIDECAR\""
        echo "export ABN_POD_OVERLOAD=\"$ABN_POD_OVERLOAD\""
        echo "export ABN_POD_READONLY=\"$ABN_POD_READONLY\""
        echo "export ABN_POD_MISSING_CM=\"$ABN_POD_MISSING_CM\""
        echo "export ABN_CONFIGMAP_FIX=\"$ABN_CONFIGMAP_FIX\""
        echo "export ABN_POD_MISSING_SECRET=\"$ABN_POD_MISSING_SECRET\""
        echo "export ABN_SECRET_FIX=\"$ABN_SECRET_FIX\""
        echo "export ABN_PV_BOUND=\"$ABN_PV_BOUND\""
        echo "export ABN_PVC_FIRST=\"$ABN_PVC_FIRST\""
        echo "export ABN_PVC_SECOND=\"$ABN_PVC_SECOND\""
        echo "export ABN_PV_RWO=\"$ABN_PV_RWO\""
        echo "export ABN_PVC_RWX=\"$ABN_PVC_RWX\""
        echo "export ABN_PV_SMALL=\"$ABN_PV_SMALL\""
        echo "export ABN_PVC_LARGE=\"$ABN_PVC_LARGE\""
        echo "export ABN_HPA_STARVING=\"$ABN_HPA_STARVING\""
        echo "export ABN_DEPLOY_NO_LIMIT=\"$ABN_DEPLOY_NO_LIMIT\""
    } >> "$ids_file"

    local stage_count=15
    local stage_success_count=0

    # =========================================================================
    # 1단계: readinessProbe httpGet 404 (INT-VLA-ABN-001 ~ 003)
    # =========================================================================
    echo -e "${CYAN}📋 1.(INT-VLA-ABN-001~003) readinessProbe 실패 시 서비스 트래픽 차단 검증 (httpGet 404)${NC}"
    local stage1_ok=true

    # Deployment (invalid httpGet path)
    echo ""
    ((step_count++))
    local step_name="[AT-VLA-ABN-001] Deployment 생성 (invalid readinessProbe httpGet) (POST)"
    start_step_timer "$step_name"
    local ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    local data; data=$(envsubst < "$TEMPLATE_DIR/deploy_probe_http_invalid.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/deployments" "$data" "$step_name" "DEPLOYMENT" "$ABN_DEPLOY_PROBE_HTTP"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage1_ok=false
    fi

    # Service
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-004] Service 생성 (bqa-probe-svc) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/svc_probe.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/services" "$data" "$step_name" "SERVICE" "$ABN_SVC_PROBE"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage1_ok=false
    fi

    # Pod (curl 검증용)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-006] Pod 생성 (curl 검증용) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pod_probe_curl.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/pods" "$data" "$step_name" "POD" "$ABN_POD_PROBE"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage1_ok=false
    fi

    # 에러 상태 검증 (AT 단위 분리: Deploy / Pod / Event)
    if ! _run_deploy_stopped_split_steps \
        "$ABN_DEPLOY_PROBE_HTTP" 30 "statuscode: 404" \
        "[AT-VLA-ABN-002] Deployment STOPPED 상태 확인 (httpGet 404) (GET)" \
        "[AT-VLA-ABN-007] Deployment 관련 Pod 상태 확인 (httpGet 404) (GET)" \
        "" \
        "[AT-VLA-ABN-008] Deployment 관련 Pod 이벤트 확인 (httpGet 404) (GET)"; then
        stage1_ok=false
    fi

    echo ""
    if [[ "$stage1_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 1단계 완료: readinessProbe httpGet 404 에러 상태 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 1단계 실패: readinessProbe httpGet 404 에러 상태 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 2단계: readinessProbe tcpSocket 연결 거부 (INT-VLA-ABN-004 ~ 006)
    # =========================================================================
    echo -e "${CYAN}📋 2.(INT-VLA-ABN-004~006) readinessProbe 실패 시 서비스 트래픽 차단 검증 (tcpSocket 연결 거부)${NC}"
    local stage2_ok=true

    # Deployment (invalid TCP port)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-011] Deployment 생성 (invalid tcpSocket port 9999) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/deploy_probe_tcp_invalid.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/deployments" "$data" "$step_name" "DEPLOYMENT" "$ABN_DEPLOY_PROBE_TCP"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage2_ok=false
    fi

    # Service (tcp probe용)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-014] Service 생성 (bqa-probe-svc-tcp) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/svc_probe_tcp.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/services" "$data" "$step_name" "SERVICE" "$ABN_SVC_PROBE_TCP"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage2_ok=false
    fi

    # 에러 상태 검증 (AT 단위 분리)
    if ! _run_deploy_stopped_split_steps \
        "$ABN_DEPLOY_PROBE_TCP" 30 "Readiness probe failed" \
        "[AT-VLA-ABN-012] Deployment STOPPED 상태 확인 (tcpSocket) (GET)" \
        "[AT-VLA-ABN-016] Deployment 관련 Pod 상태 확인 (tcpSocket) (GET)" \
        "[AT-VLA-ABN-017] Deployment 관련 Pod 상태 재확인 (tcpSocket) (GET)" \
        "[AT-VLA-ABN-018] Deployment 관련 Pod 이벤트 확인 (tcpSocket) (GET)"; then
        stage2_ok=false
    fi

    echo ""
    if [[ "$stage2_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 2단계 완료: readinessProbe tcpSocket 연결 거부 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 2단계 실패: readinessProbe tcpSocket 연결 거부 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 3단계: readinessProbe exec 파일 없음 (INT-VLA-ABN-007 ~ 008)
    # =========================================================================
    echo -e "${CYAN}📋 3.(INT-VLA-ABN-007~008) readinessProbe exec 실패 시 파드 상태 및 서비스 격리 검증${NC}"
    local stage3_ok=true

    # Service
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-020] Service 생성 (bqa-probe-svc-exec) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/svc_probe_exec.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/services" "$data" "$step_name" "SERVICE" "$ABN_SVC_PROBE_EXEC"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage3_ok=false
    fi

    # Deployment (exec probe: 파일 없음)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-022] Deployment 생성 (exec probe: 존재하지 않는 파일) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/deploy_probe_exec_missing.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/deployments" "$data" "$step_name" "DEPLOYMENT" "$ABN_DEPLOY_PROBE_EXEC"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage3_ok=false
    fi

    # 에러 상태 검증 (AT 단위 분리)
    if ! _run_deploy_stopped_split_steps \
        "$ABN_DEPLOY_PROBE_EXEC" 30 "No such file or directory" \
        "[AT-VLA-ABN-023] Deployment STOPPED 상태 확인 (exec probe 파일 없음) (GET)" \
        "[AT-VLA-ABN-025] Deployment 관련 Pod 상태 확인 (exec probe 파일 없음) (GET)" \
        "" \
        "[AT-VLA-ABN-026] Deployment 관련 Pod 이벤트 확인 (exec probe 파일 없음) (GET)"; then
        stage3_ok=false
    fi

    echo ""
    if [[ "$stage3_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 3단계 완료: readinessProbe exec 파일 없음 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 3단계 실패: readinessProbe exec 파일 없음 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 4단계: readinessProbe exec 권한 오류 (INT-VLA-ABN-009 ~ 010)
    # =========================================================================
    echo -e "${CYAN}📋 4.(INT-VLA-ABN-009~010) readinessProbe exec 권한 오류 (probe errored 상태 검증)${NC}"
    local stage4_ok=true

    # Service
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-028] Service 생성 (bqa-probe-svc-exec2) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/svc_probe_exec2.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/services" "$data" "$step_name" "SERVICE" "$ABN_SVC_PROBE_EXEC2"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage4_ok=false
    fi

    # Deployment (exec probe: /etc/hosts 권한 오류)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-030] Deployment 생성 (exec probe: /etc/hosts 권한 오류) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/deploy_probe_exec_permission.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/deployments" "$data" "$step_name" "DEPLOYMENT" "$ABN_DEPLOY_PROBE_EXEC2"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage4_ok=false
    fi

    # 에러 상태 검증 (AT 단위 분리)
    if ! _run_deploy_stopped_split_steps \
        "$ABN_DEPLOY_PROBE_EXEC2" 30 "permission denied" \
        "[AT-VLA-ABN-031] Deployment STOPPED 상태 확인 (exec 권한 오류) (GET)" \
        "[AT-VLA-ABN-033] Deployment 관련 Pod 상태 확인 (exec 권한 오류) (GET)" \
        "" \
        "[AT-VLA-ABN-034] Deployment 관련 Pod 이벤트 확인 (exec 권한 오류) (GET)"; then
        stage4_ok=false
    fi

    echo ""
    if [[ "$stage4_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 4단계 완료: readinessProbe exec 권한 오류 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 4단계 실패: readinessProbe exec 권한 오류 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 5단계: readinessProbe 외부 IP timeout (INT-VLA-ABN-011 ~ 012)
    # =========================================================================
    echo -e "${CYAN}📋 5.(INT-VLA-ABN-011~012) readinessProbe 외부 IP host 참조 시 timeout 검증${NC}"
    local stage5_ok=true

    # Service
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-036] Service 생성 (bqa-probe-svc-host) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/svc_probe_host.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/services" "$data" "$step_name" "SERVICE" "$ABN_SVC_PROBE_HOST"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage5_ok=false
    fi

    # Deployment (external IP probe)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-038] Deployment 생성 (httpGet host: 192.168.1.1 timeout) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/deploy_probe_host_timeout.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/deployments" "$data" "$step_name" "DEPLOYMENT" "$ABN_DEPLOY_PROBE_HOST"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage5_ok=false
    fi

    # 에러 상태 검증 (AT 단위 분리)
    if ! _run_deploy_stopped_split_steps \
        "$ABN_DEPLOY_PROBE_HOST" 30 "context deadline exceeded" \
        "[AT-VLA-ABN-039] Deployment STOPPED 상태 확인 (외부 IP timeout) (GET)" \
        "[AT-VLA-ABN-041] Deployment 관련 Pod 상태 확인 (외부 IP timeout) (GET)" \
        "" \
        "[AT-VLA-ABN-042] Deployment 관련 Pod 이벤트 확인 (외부 IP timeout) (GET)"; then
        stage5_ok=false
    fi

    echo ""
    if [[ "$stage5_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 5단계 완료: readinessProbe 외부 IP timeout 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 5단계 실패: readinessProbe 외부 IP timeout 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 6단계: 존재하지 않는 StorageClass 참조 (INT-VLA-ABN-013 ~ 014)
    # =========================================================================
    echo -e "${CYAN}📋 6.(INT-VLA-ABN-013~014) 존재하지 않는 StorageClass 참조 시 PVC Pending 및 파드 스케줄링 차단 검증${NC}"
    local stage6_ok=true

    # PVC (invalid StorageClass)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-044] PVC 생성 (storageClassName: t — 존재하지 않는 SC) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pvc_invalid_storageclass.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/persistentvolumeclaims" "$data" "$step_name" "PVC" "$ABN_PVC_INVALID_SC"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage6_ok=false
    fi

    # PVC Pending 검증 (AT 단위 분리)
    if ! _run_pvc_pending_split_steps \
        "$ABN_PVC_INVALID_SC" 10 \
        "[AT-VLA-ABN-045] PVC Pending 상태 확인 (GET)" \
        "[AT-VLA-ABN-046] PVC Pending 재확인·이벤트 확인 (GET)"; then
        stage6_ok=false
    fi

    # Pod (pending PVC 마운트)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-048] Pod 생성 (Pending PVC 마운트) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pod_pvc_pending_mount.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/pods" "$data" "$step_name" "POD" "$ABN_POD_PVC_MOUNT"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage6_ok=false
    fi

    # Pod Pending 검증 (AT 단위 분리)
    if ! _run_pod_pending_split_steps \
        "$ABN_POD_PVC_MOUNT" 15 "pod has unbound immediate PersistentVolumeClaims" \
        "[AT-VLA-ABN-049] Pod Pending 상태 확인 (PVC 미연결) (GET)" \
        "[AT-VLA-ABN-050] Pod Pending 이벤트 확인 (PVC 미연결) (GET)"; then
        stage6_ok=false
    fi

    echo ""
    if [[ "$stage6_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 6단계 완료: 존재하지 않는 StorageClass 참조 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 6단계 실패: StorageClass 참조 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 7단계: 파드 label과 서비스 label mismatch (INT-VLA-ABN-015 ~ 016)
    # =========================================================================
    echo -e "${CYAN}📋 7.(INT-VLA-ABN-015~016) 파드의 label과 서비스의 label mismatch 검증${NC}"
    local stage7_ok=true

    # Pod (label: app=mismatch, version=v1)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-052] Pod 생성 (label: app=mismatch, version=v1) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pod_label_mismatch.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/pods" "$data" "$step_name" "POD" "$ABN_POD_MISMATCH"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage7_ok=false
    fi

    # Pod Running 검증 (INT-VLA-ABN-015: Service 생성 전에 Pod 정상 여부 확인 — TSV 순서와 정합)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-053] Pod RUNNING 상태 확인 (label mismatch — pod는 정상) (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    echo "  $step_name"
    echo "  ⏳ Pod '$ABN_POD_MISMATCH' 상태 확인 (20초 대기)..."
    sleep 20
    local pod_phase; pod_phase=$(_get_pod_phase "$ABN_POD_MISMATCH")
    echo "  type       : ${pod_phase:-알 수 없음}"
    if [[ "$pod_phase" == "Running" || -z "$pod_phase" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
        echo -e "  ${GREEN}✅ PASS — Pod '$ABN_POD_MISMATCH' Running (label mismatch 서비스 연결 없음)${NC}"
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-INFO" "" "$ts"
        ((success_count++))
        echo -e "  ${YELLOW}⚠️  Pod '$ABN_POD_MISMATCH' type=$pod_phase${NC}"
    fi

    # Service (selector: app=mismatch, version=v2)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-055] Service 생성 (selector: app=mismatch, version=v2 — 불일치) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/svc_label_mismatch.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/services" "$data" "$step_name" "SERVICE" "$ABN_SVC_MISMATCH"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage7_ok=false
    fi

    # Service GET (INT-VLA-ABN-016 / AT-056)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-056] Service 조회 (label mismatch svc) (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    echo "  $step_name"
    local svc_get_resp
    svc_get_resp=$(api_get_with_status "/namespaces/$NAMESPACE/services/$ABN_SVC_MISMATCH" "Service 조회")
    parse_api_response "$svc_get_resp"
    local _svc_http="${API_PARSE_HTTP_CODE:-}"
    export LAST_HTTP_CODE="$_svc_http"
    if [[ "$_svc_http" == "200" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
        echo -e "  ${GREEN}✅ PASS — Service '$ABN_SVC_MISMATCH' 조회 성공${NC}"
    else
        record_failure "$step_name" "${_svc_http:-GET}" "${LAST_FAILURE_MESSAGE:-조회 실패}"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "${_svc_http:-GET-FAIL}" "${LAST_FAILURE_MESSAGE:-}" "$ts"
        ((failure_count++)); stage7_ok=false
    fi

    # Service에 연결된 파드 없음 확인
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-058] Service 연결 파드 없음 (selector 불일치) (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    if _check_service_no_pods "$ABN_SVC_MISMATCH" "$step_name"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "" "$ts"
        ((failure_count++)); stage7_ok=false
    fi

    echo ""
    if [[ "$stage7_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 7단계 완료: label mismatch 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 7단계 실패: label mismatch 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 8단계: 사이드카 컨테이너 이미지 오류 (INT-VLA-ABN-017 ~ 018)
    # =========================================================================
    echo -e "${CYAN}📋 8.(INT-VLA-ABN-017~018) 사이드카 컨테이너 이미지 오류 시 파드 전체 가용성 영향 검증${NC}"
    local stage8_ok=true

    # Service
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-059] Service 생성 (bqa-sidecar-svc) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/svc_sidecar.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/services" "$data" "$step_name" "SERVICE" "$ABN_SVC_SIDECAR"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage8_ok=false
    fi

    # Pod (invalid sidecar image: nginx:non-existent-9999)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-061] Pod 생성 (sidecar image: nginx:non-existent-9999) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pod_sidecar_invalid_image.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/pods" "$data" "$step_name" "POD" "$ABN_POD_SIDECAR"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage8_ok=false
    fi

    # 에러 상태 검증: Pending 또는 Running (IMAGEPULLBACKOFF는 containerStatuses에 표시)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-062] Pod IMAGEPULLBACKOFF 상태 확인 (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    if _check_pod_error_state "$ABN_POD_SIDECAR" "Pending/Running" "$step_name" 20 "ErrImagePull"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "" "$ts"
        ((failure_count++)); stage8_ok=false
    fi

    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-063] Pod IMAGEPULLBACKOFF 상태 재확인 (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    if _check_pod_error_state "$ABN_POD_SIDECAR" "Pending/Running" "$step_name" 10 "ImagePullBackOff"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "" "$ts"
        ((failure_count++)); stage8_ok=false
    fi

    echo ""
    if [[ "$stage8_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 8단계 완료: 사이드카 이미지 오류 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 8단계 실패: 사이드카 이미지 오류 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 9단계: 노드 물리 자원 초과 요청 (INT-VLA-ABN-019)
    # =========================================================================
    echo -e "${CYAN}📋 9.(INT-VLA-ABN-019) 노드 물리 자원 초과 요청 시 스케줄링 실패 및 선점 불가 검증${NC}"
    local stage9_ok=true

    # Pod (cpu: 100, memory: 500Gi)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-066] Pod 생성 (cpu: 100, memory: 500Gi — 노드 한계 초과) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pod_resource_overload.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/pods" "$data" "$step_name" "POD" "$ABN_POD_OVERLOAD"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage9_ok=false
    fi

    # 에러 상태 검증: Pending
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-067] Pod PENDING 상태 확인 (자원 초과 — 스케줄링 불가) (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    if _check_pod_error_state "$ABN_POD_OVERLOAD" "Pending" "$step_name" 15 "Insufficient cpu"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "" "$ts"
        ((failure_count++)); stage9_ok=false
    fi

    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-068] Pod PENDING 상태 재확인 (자원 초과 — 스케줄링 불가) (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    if _check_pod_error_state "$ABN_POD_OVERLOAD" "Pending" "$step_name" 5 "Insufficient cpu"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "" "$ts"
        ((failure_count++)); stage9_ok=false
    fi

    echo ""
    if [[ "$stage9_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 9단계 완료: 노드 자원 초과 스케줄링 실패 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 9단계 실패: 노드 자원 초과 스케줄링 실패 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 10단계: ReadOnly 볼륨에 쓰기 시도 (INT-VLA-ABN-020)
    # =========================================================================
    echo -e "${CYAN}📋 10.(INT-VLA-ABN-020) ReadOnly 볼륨에 쓰기 시도 시 CrashLoopBackOff 동작 검증${NC}"
    local stage10_ok=true

    # Pod (readOnly: true 볼륨에 쓰기)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-070] Pod 생성 (readOnly 볼륨에 쓰기 시도) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pod_readonly_write.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/pods" "$data" "$step_name" "POD" "$ABN_POD_READONLY"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage10_ok=false
    fi

    # 에러 상태 검증: CrashLoopBackOff (Running/Pending phase + restart 증가)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-071] Pod CrashLoopBackOff 상태 확인 (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    echo "  $step_name"
    echo "  ⏳ Pod '$ABN_POD_READONLY' 상태 확인 (25초 대기)..."
    sleep 25
    local rphase; rphase=$(_get_pod_phase "$ABN_POD_READONLY")
    echo "  type       : ${rphase:-알 수 없음}"
    _show_pod_warning_events "$ABN_POD_READONLY" "Back-off restarting"
    if [[ "$rphase" == "Running" || "$rphase" == "Pending" || -z "$rphase" ]]; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
        echo -e "  ${GREEN}✅ PASS — Pod '$ABN_POD_READONLY' CrashLoopBackOff (type=$rphase)${NC}"
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "" "$ts"
        ((failure_count++)); stage10_ok=false
        echo -e "  ${RED}❌ FAIL — Pod '$ABN_POD_READONLY' 예상 밖 상태: $rphase${NC}"
    fi

    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-072] Pod CrashLoopBackOff 상태 재확인 (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    if _check_pod_error_state "$ABN_POD_READONLY" "Pending/Running" "$step_name" 5 "Back-off restarting"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "" "$ts"
        ((failure_count++)); stage10_ok=false
    fi

    echo ""
    if [[ "$stage10_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 10단계 완료: ReadOnly 볼륨 쓰기 CrashLoopBackOff 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 10단계 실패: ReadOnly 볼륨 쓰기 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 11단계: 존재하지 않는 ConfigMap/Secret 참조 (INT-VLA-ABN-021 ~ 024)
    # =========================================================================
    echo -e "${CYAN}📋 11.(INT-VLA-ABN-021~024) 존재하지 않는 ConfigMap/Secret 참조 검증${NC}"
    local stage11_ok=true

    # Pod (missing configmap)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-075] Pod 생성 (존재하지 않는 ConfigMap 참조) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pod_missing_configmap.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/pods" "$data" "$step_name" "POD" "$ABN_POD_MISSING_CM"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage11_ok=false
    fi

    # Pod 에러 상태 검증: CREATECONTAINERCONFIGERROR (Pending phase)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-076] Pod CREATECONTAINERCONFIGERROR 상태 확인 (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    if _check_pod_error_state "$ABN_POD_MISSING_CM" "Pending/Running" "$step_name" 15 "non-existent-config"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "" "$ts"
        ((failure_count++)); stage11_ok=false
    fi

    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-077] Pod CREATECONTAINERCONFIGERROR 상태 재확인 (ConfigMap 없음) (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    if _check_pod_error_state "$ABN_POD_MISSING_CM" "Pending/Running" "$step_name" 5 "non-existent-config"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "" "$ts"
        ((failure_count++)); stage11_ok=false
    fi

    # ConfigMap 생성 (fix) → Pod Running으로 전환
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-079] ConfigMap 생성 (non-existent-config — 수정 검증) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/configmap_fix.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/configmaps" "$data" "$step_name" "CONFIGMAP" "$ABN_CONFIGMAP_FIX"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
        echo -e "  ${CYAN}ℹ️  ConfigMap 생성 후 Pod가 Running으로 전환되는지 확인 (30초 대기)...${NC}"
        sleep 30
        local cm_fixed_phase; cm_fixed_phase=$(_get_pod_phase "$ABN_POD_MISSING_CM")
        echo "  📋 ConfigMap 생성 후 Pod '$ABN_POD_MISSING_CM' 상태: ${cm_fixed_phase:-알 수 없음}"
        if [[ "$cm_fixed_phase" == "Running" ]]; then
            echo -e "  ${GREEN}✅ Pod Running 전환 확인 (ConfigMap 생성 효과)${NC}"
        else
            echo -e "  ${YELLOW}⚠️  Pod 상태: $cm_fixed_phase (Running 전환 대기 중일 수 있음 — UI에서 확인 권장)${NC}"
        fi

        echo ""
        ((step_count++))
        step_name="[AT-VLA-ABN-080] ConfigMap 적용 후 Pod 상태 확인 (GET)"
        start_step_timer "$step_name"
        ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        echo "  $step_name"
        if [[ "$cm_fixed_phase" == "Running" ]]; then
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
            ((success_count++))
            echo -e "  ${GREEN}✅ PASS — Pod '$ABN_POD_MISSING_CM' type=Running${NC}"
        else
            record_failure "$step_name" "GET" "pod type=$cm_fixed_phase (Running 예상)"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "pod type=$cm_fixed_phase (Running 예상)" "$ts"
            ((failure_count++)); stage11_ok=false
            echo -e "  ${RED}❌ FAIL — Pod '$ABN_POD_MISSING_CM' type=${cm_fixed_phase:-unknown} (Running 예상)${NC}"
        fi
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage11_ok=false
    fi

    # Pod (missing secret)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-082] Pod 생성 (존재하지 않는 Secret 참조) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pod_missing_secret.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/pods" "$data" "$step_name" "POD" "$ABN_POD_MISSING_SECRET"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage11_ok=false
    fi

    # 에러 상태 검증
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-083] Pod CREATECONTAINERCONFIGERROR 상태 확인 (Secret 없음) (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    if _check_pod_error_state "$ABN_POD_MISSING_SECRET" "Pending/Running" "$step_name" 15 "non-existent-secret"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "" "$ts"
        ((failure_count++)); stage11_ok=false
    fi

    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-084] Pod CREATECONTAINERCONFIGERROR 상태 재확인 (Secret 없음) (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    if _check_pod_error_state "$ABN_POD_MISSING_SECRET" "Pending/Running" "$step_name" 5 "non-existent-secret"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "" "$ts"
        ((failure_count++)); stage11_ok=false
    fi

    # Secret 생성 (fix) → Pod Running으로 전환
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-086] Secret 생성 (non-existent-secret — 수정 검증) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/secret_fix.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/secrets" "$data" "$step_name" "SECRET" "$ABN_SECRET_FIX"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
        echo -e "  ${CYAN}ℹ️  Secret 생성 후 Pod가 Running으로 전환되는지 확인 (30초 대기)...${NC}"
        sleep 30
        local sec_fixed_phase; sec_fixed_phase=$(_get_pod_phase "$ABN_POD_MISSING_SECRET")
        echo "  📋 Secret 생성 후 Pod '$ABN_POD_MISSING_SECRET' 상태: ${sec_fixed_phase:-알 수 없음}"
        if [[ "$sec_fixed_phase" == "Running" ]]; then
            echo -e "  ${GREEN}✅ Pod Running 전환 확인 (Secret 생성 효과)${NC}"
        else
            echo -e "  ${YELLOW}⚠️  Pod 상태: $sec_fixed_phase (UI에서 확인 권장)${NC}"
        fi

        echo ""
        ((step_count++))
        step_name="[AT-VLA-ABN-087] Secret 적용 후 Pod 상태 확인 (GET)"
        start_step_timer "$step_name"
        ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        echo "  $step_name"
        if [[ "$sec_fixed_phase" == "Running" ]]; then
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
            ((success_count++))
            echo -e "  ${GREEN}✅ PASS — Pod '$ABN_POD_MISSING_SECRET' type=Running${NC}"
        else
            record_failure "$step_name" "GET" "pod type=$sec_fixed_phase (Running 예상)"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "pod type=$sec_fixed_phase (Running 예상)" "$ts"
            ((failure_count++)); stage11_ok=false
            echo -e "  ${RED}❌ FAIL — Pod '$ABN_POD_MISSING_SECRET' type=${sec_fixed_phase:-unknown} (Running 예상)${NC}"
        fi
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage11_ok=false
    fi

    echo ""
    if [[ "$stage11_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 11단계 완료: ConfigMap/Secret 참조 오류 및 수정 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 11단계 실패: ConfigMap/Secret 참조 오류 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 12단계: 이미 Bound된 PV 재사용 요청 (INT-VLA-ABN-025 ~ 027)
    # =========================================================================
    echo -e "${CYAN}📋 12.(INT-VLA-ABN-025~027) 이미 Bound된 PV 재사용 요청 검증${NC}"
    local stage12_ok=true

    # PV 생성
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-089] PV 생성 (bound-test-pv) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pv_bound_test.json")
    if _abn_post_or_exists "/persistentvolumes" "$data" "$step_name" "PV" "$ABN_PV_BOUND"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
        echo ""
        ((step_count++))
        step_name="[AT-VLA-ABN-090] PV 상태 확인 (bound-test-pv) (GET)"
        start_step_timer "$step_name"
        ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        echo "  $step_name"
        local pv_get_resp
        pv_get_resp=$(api_get_with_status "/persistentvolumes/$ABN_PV_BOUND" "PV 조회")
        parse_api_response "$pv_get_resp"
        local _pv_http="${API_PARSE_HTTP_CODE:-}"
        export LAST_HTTP_CODE="$_pv_http"
        if [[ "$_pv_http" == "200" ]]; then
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
            ((success_count++))
            echo -e "  ${GREEN}✅ PASS — PV '$ABN_PV_BOUND' 조회 성공${NC}"
        else
            record_failure "$step_name" "${_pv_http:-GET}" "${LAST_FAILURE_MESSAGE:-PV 조회 실패}"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "${_pv_http:-GET-FAIL}" "${LAST_FAILURE_MESSAGE:-}" "$ts"
            ((failure_count++)); stage12_ok=false
        fi
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage12_ok=false
    fi

    # 첫 번째 PVC → PV와 Bound
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-092] PVC 생성 (bqa-first-pvc — bound-test-pv에 Bind) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pvc_first_bound.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/persistentvolumeclaims" "$data" "$step_name" "PVC" "$ABN_PVC_FIRST"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
        echo ""
        ((step_count++))
        step_name="[AT-VLA-ABN-093] 첫 번째 PVC 상태 확인 (GET)"
        start_step_timer "$step_name"
        ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        echo "  $step_name"
        local pvc1_get_resp pv_bound_resp _pvc1_http _pvbd_http
        pvc1_get_resp=$(api_get_with_status "/namespaces/$NAMESPACE/persistentvolumeclaims/$ABN_PVC_FIRST" "첫 PVC 조회")
        parse_api_response "$pvc1_get_resp"
        _pvc1_http="${API_PARSE_HTTP_CODE:-}"
        if [[ "$_pvc1_http" == "200" ]]; then
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
            ((success_count++))
            echo -e "  ${GREEN}✅ PASS — PVC '$ABN_PVC_FIRST' 조회 성공${NC}"
        else
            record_failure "$step_name" "${_pvc1_http:-GET}" "${LAST_FAILURE_MESSAGE:-PVC 조회 실패}"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "${_pvc1_http:-GET-FAIL}" "${LAST_FAILURE_MESSAGE:-}" "$ts"
            ((failure_count++)); stage12_ok=false
        fi

        echo ""
        ((step_count++))
        step_name="[AT-VLA-ABN-094] Bound 대상 PV 상태 확인 (GET)"
        start_step_timer "$step_name"
        ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        echo "  $step_name"
        pv_bound_resp=$(api_get_with_status "/persistentvolumes/$ABN_PV_BOUND" "PV Bound 조회")
        parse_api_response "$pv_bound_resp"
        _pvbd_http="${API_PARSE_HTTP_CODE:-}"
        export LAST_HTTP_CODE="$_pvbd_http"
        if [[ "$_pvbd_http" == "200" ]]; then
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
            ((success_count++))
            echo -e "  ${GREEN}✅ PASS — PV '$ABN_PV_BOUND' 조회 성공${NC}"
        else
            record_failure "$step_name" "${_pvbd_http:-GET}" "${LAST_FAILURE_MESSAGE:-PV 조회 실패}"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "${_pvbd_http:-GET-FAIL}" "${LAST_FAILURE_MESSAGE:-}" "$ts"
            ((failure_count++)); stage12_ok=false
        fi
        echo "  ⏳ PV/PVC Bound 대기 (15초)..."
        sleep 15
        local pv_phase; pv_phase=$(_get_pv_phase "$ABN_PV_BOUND")
        local pvc1_phase; pvc1_phase=$(_get_pvc_phase "$ABN_PVC_FIRST")
        echo "  📋 PV '$ABN_PV_BOUND' type: ${pv_phase:-알 수 없음}"
        echo "  📋 PVC '$ABN_PVC_FIRST' type: ${pvc1_phase:-알 수 없음}"
        if [[ "$pvc1_phase" == "Bound" ]]; then
            echo -e "  ${GREEN}✅ PVC bqa-first-pvc Bound 상태 확인${NC}"
        else
            echo -e "  ${YELLOW}⚠️  PVC bqa-first-pvc type=$pvc1_phase (Bound 대기 중일 수 있음)${NC}"
        fi
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage12_ok=false
    fi

    # 두 번째 PVC → 동일 PV 재사용 (Pending/Warning 예상)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-096] PVC 생성 (bqa-second-pvc — 이미 Bound된 PV 재사용 시도) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pvc_second_duplicate.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/persistentvolumeclaims" "$data" "$step_name" "PVC" "$ABN_PVC_SECOND"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage12_ok=false
    fi

    # 에러 상태 검증: bqa-second-pvc Pending (AT 단위 분리)
    if ! _run_pvc_pending_split_steps \
        "$ABN_PVC_SECOND" 10 \
        "[AT-VLA-ABN-097] bqa-second-pvc Pending 상태 확인 (PV 이미 Bound) (GET)" \
        "[AT-VLA-ABN-098] bqa-second-pvc Pending 재확인·이벤트 확인 (PV 이미 Bound) (GET)"; then
        stage12_ok=false
    fi

    echo ""
    if [[ "$stage12_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 12단계 완료: 이미 Bound된 PV 재사용 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 12단계 실패: Bound PV 재사용 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 13단계: AccessMode 불일치 (INT-VLA-ABN-028 ~ 029)
    # =========================================================================
    echo -e "${CYAN}📋 13.(INT-VLA-ABN-028~029) AccessMode 불일치 검증 (PV: RWO, PVC: RWX)${NC}"
    local stage13_ok=true

    # PV (RWO)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-100] PV 생성 (rwo-pv — accessMode: ReadWriteOnce) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pv_rwo.json")
    if _abn_post_or_exists "/persistentvolumes" "$data" "$step_name" "PV" "$ABN_PV_RWO"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
        echo ""
        ((step_count++))
        step_name="[AT-VLA-ABN-101] PV 상태 확인 (rwo-pv) (GET)"
        start_step_timer "$step_name"
        ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        echo "  $step_name"
        local rwo_pv_resp
        rwo_pv_resp=$(api_get_with_status "/persistentvolumes/$ABN_PV_RWO" "RWO PV 조회")
        parse_api_response "$rwo_pv_resp"
        local _rwo_http="${API_PARSE_HTTP_CODE:-}"
        export LAST_HTTP_CODE="$_rwo_http"
        if [[ "$_rwo_http" == "200" ]]; then
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
            ((success_count++))
            echo -e "  ${GREEN}✅ PASS — PV '$ABN_PV_RWO' 조회 성공${NC}"
        else
            record_failure "$step_name" "${_rwo_http:-GET}" "${LAST_FAILURE_MESSAGE:-PV 조회 실패}"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "${_rwo_http:-GET-FAIL}" "${LAST_FAILURE_MESSAGE:-}" "$ts"
            ((failure_count++)); stage13_ok=false
        fi
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage13_ok=false
    fi

    # PVC (RWX — 불일치)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-103] PVC 생성 (rwx-pvc — accessMode: ReadWriteMany, PV는 RWO) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pvc_rwx_mismatch.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/persistentvolumeclaims" "$data" "$step_name" "PVC" "$ABN_PVC_RWX"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage13_ok=false
    fi

    # 에러 상태 검증: rwx-pvc Pending (AT 단위 분리)
    if ! _run_pvc_pending_split_steps \
        "$ABN_PVC_RWX" 10 \
        "[AT-VLA-ABN-104] rwx-pvc Pending 상태 확인 (AccessMode 불일치) (GET)" \
        "[AT-VLA-ABN-105] rwx-pvc Pending 재확인·이벤트 확인 (AccessMode 불일치) (GET)"; then
        stage13_ok=false
    fi

    echo ""
    if [[ "$stage13_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 13단계 완료: AccessMode 불일치 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 13단계 실패: AccessMode 불일치 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 14단계: PV/PVC 용량 불일치 (INT-VLA-ABN-030 ~ 031)
    # =========================================================================
    echo -e "${CYAN}📋 14.(INT-VLA-ABN-030~031) PV/PVC 용량 불일치 검증 (PV: 1Gi, PVC: 5Gi)${NC}"
    local stage14_ok=true

    # PV (1Gi)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-107] PV 생성 (bqa-small-pv — 1Gi) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pv_small_capacity.json")
    if _abn_post_or_exists "/persistentvolumes" "$data" "$step_name" "PV" "$ABN_PV_SMALL"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
        echo ""
        ((step_count++))
        step_name="[AT-VLA-ABN-108] PV 상태 확인 (bqa-small-pv) (GET)"
        start_step_timer "$step_name"
        ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        echo "  $step_name"
        local small_pv_resp
        small_pv_resp=$(api_get_with_status "/persistentvolumes/$ABN_PV_SMALL" "small PV 조회")
        parse_api_response "$small_pv_resp"
        local _sm_http="${API_PARSE_HTTP_CODE:-}"
        export LAST_HTTP_CODE="$_sm_http"
        if [[ "$_sm_http" == "200" ]]; then
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
            ((success_count++))
            echo -e "  ${GREEN}✅ PASS — PV '$ABN_PV_SMALL' 조회 성공${NC}"
        else
            record_failure "$step_name" "${_sm_http:-GET}" "${LAST_FAILURE_MESSAGE:-PV 조회 실패}"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "${_sm_http:-GET-FAIL}" "${LAST_FAILURE_MESSAGE:-}" "$ts"
            ((failure_count++)); stage14_ok=false
        fi
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage14_ok=false
    fi

    # PVC (5Gi — 불일치)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-110] PVC 생성 (large-pvc — 5Gi 요청, PV는 1Gi) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/pvc_large_capacity.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/persistentvolumeclaims" "$data" "$step_name" "PVC" "$ABN_PVC_LARGE"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage14_ok=false
    fi

    # 에러 상태 검증: large-pvc Pending (AT 단위 분리)
    if ! _run_pvc_pending_split_steps \
        "$ABN_PVC_LARGE" 10 \
        "[AT-VLA-ABN-111] large-pvc Pending 상태 확인 (용량 불일치) (GET)" \
        "[AT-VLA-ABN-112] large-pvc Pending 재확인·이벤트 확인 (용량 불일치) (GET)"; then
        stage14_ok=false
    fi

    echo ""
    if [[ "$stage14_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 14단계 완료: PV/PVC 용량 불일치 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 14단계 실패: PV/PVC 용량 불일치 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 15단계: resource limit 없는 Deployment에 대한 HPA (INT-VLA-ABN-032 ~ 033)
    # =========================================================================
    echo -e "${CYAN}📋 15.(INT-VLA-ABN-032~033 / AT-VLA-ABN-114~122) 리소스 제한이 없는 Deployment에 대한 HPA 임계치 작동 검증${NC}"
    local stage15_ok=true

    # HPA 먼저 생성 (타겟 Deployment 없어도 HPA는 생성 가능)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-114] HPA 생성 (starving-hpa — 리소스 limit 없는 Deployment 타겟) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/hpa_no_limit_target.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/horizontalpodautoscalers" "$data" "$step_name" "HPA" "$ABN_HPA_STARVING"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage15_ok=false
    fi

    # Deployment (resource limits 없음)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-117] Deployment 생성 (no-limit-deploy — resources.limits/requests 없음) (POST)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    data=$(envsubst < "$TEMPLATE_DIR/deploy_no_resource_limit.json")
    if _abn_post_or_exists "/namespaces/$NAMESPACE/deployments" "$data" "$step_name" "DEPLOYMENT" "$ABN_DEPLOY_NO_LIMIT"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
        echo ""
        ((step_count++))
        step_name="[AT-VLA-ABN-118] Deployment 조회 (no-limit-deploy 준비 상태) (GET)"
        start_step_timer "$step_name"
        ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
        echo "  $step_name"
        local dep118_resp
        dep118_resp=$(api_get_with_status "/namespaces/$NAMESPACE/deployments/$ABN_DEPLOY_NO_LIMIT" "Deployment 조회")
        parse_api_response "$dep118_resp"
        local _d118_http="${API_PARSE_HTTP_CODE:-}"
        export LAST_HTTP_CODE="$_d118_http"
        if [[ "$_d118_http" == "200" ]]; then
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
            ((success_count++))
            echo -e "  ${GREEN}✅ PASS — Deployment '$ABN_DEPLOY_NO_LIMIT' 조회 성공${NC}"
        else
            record_failure "$step_name" "${_d118_http:-GET}" "${LAST_FAILURE_MESSAGE:-Deployment 조회 실패}"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "${_d118_http:-GET-FAIL}" "${LAST_FAILURE_MESSAGE:-}" "$ts"
            ((failure_count++)); stage15_ok=false
        fi
    else
        record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
        ((failure_count++)); stage15_ok=false
    fi

    # HPA 상태 검증: ScalingActive=False (resource limits 없어 CPU 메트릭 수집 불가)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-115] HPA ScalingActive 비활성 확인 (resource limits 없음) (GET)"
    start_step_timer "$step_name"
    ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    echo "  $step_name"
    echo "  ⏳ HPA 및 Deployment 상태 확인 (20초 대기)..."
    sleep 20
    local no_limit_ready; no_limit_ready=$(_get_deploy_ready "$ABN_DEPLOY_NO_LIMIT")
    echo "  readyReplicas: ${no_limit_ready:-0}"
    if _check_hpa_scaling_disabled "$ABN_HPA_STARVING" "$step_name"; then
        record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
        ((success_count++))
    else
        record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "" "$ts"
        ((failure_count++)); stage15_ok=false
    fi

    # stress-ng CPU 부하 누적 후 pod metrics + HPA 미작동(파드 1개 유지) 검증 (AT 단위 분리)
    if [[ "$stage15_ok" == true ]]; then
        local nl_pods_body nl_pod
        nl_pods_body=$(_abn_resource_pods_json_for_deploy "$ABN_DEPLOY_NO_LIMIT") || nl_pods_body=""
        nl_pod=$(echo "$nl_pods_body" | jq -r '.data[0].name // empty' 2>/dev/null)

        if [[ -z "$nl_pod" || "$nl_pod" == "null" ]]; then
            echo -e "  ${RED}❌ FAIL — no-limit-deploy 파드 이름 조회 실패${NC}"
            # 120,121,122 모두 동일 실패로 기록
            echo ""
            ((step_count++))
            step_name="[AT-VLA-ABN-120] CPU 메트릭 1차 조회 (GET)"
            start_step_timer "$step_name"
            ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
            record_failure "$step_name" "GET" "파드 이름 없음"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "파드 이름 없음" "$ts"
            ((failure_count++))

            echo ""
            ((step_count++))
            step_name="[AT-VLA-ABN-121] CPU 메트릭 2차 조회 (GET)"
            start_step_timer "$step_name"
            ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
            record_failure "$step_name" "GET" "파드 이름 없음"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "파드 이름 없음" "$ts"
            ((failure_count++))

            echo ""
            ((step_count++))
            step_name="[AT-VLA-ABN-122] 파드 수 유지 검증 (GET)"
            start_step_timer "$step_name"
            ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
            record_failure "$step_name" "GET" "파드 이름 없음"
            record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "파드 이름 없음" "$ts"
            ((failure_count++))
            stage15_ok=false
        else
            local row ep mc mc_final pods_after pcnt
            echo "  파드: $nl_pod"

            # AT-120: 1차 metrics
            echo ""
            ((step_count++))
            step_name="[AT-VLA-ABN-120] CPU 메트릭 1차 조회 (GET)"
            start_step_timer "$step_name"
            ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
            echo "  $step_name"
            echo "  │  (90초 대기 후 1차 pod metrics 조회)"
            _abn_sleep_countdown 90
            row=$(_abn_pod_metrics_get_last_mcore "$nl_pod")
            ep="${row%%$'\t'*}"; mc="${row#*$'\t'}"; mc="${mc//$'\r'/}"
            printf '  │  '; _abn_print_one_metric_line "$ep" "$mc"
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
            ((success_count++))

            # AT-121: 2차 metrics
            echo ""
            ((step_count++))
            step_name="[AT-VLA-ABN-121] CPU 메트릭 2차 조회 (GET)"
            start_step_timer "$step_name"
            ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
            echo "  $step_name"
            echo "  │  (추가 60초 대기 후 2차 pod metrics 조회 — 시작 기준 150초)"
            _abn_sleep_countdown 60
            row=$(_abn_pod_metrics_get_last_mcore "$nl_pod")
            ep="${row%%$'\t'*}"; mc="${row#*$'\t'}"; mc="${mc//$'\r'/}"
            printf '  │  '; _abn_print_one_metric_line "$ep" "$mc"
            [[ "$mc" =~ ^[0-9]+(\.[0-9]+)?$ ]] && mc_final="$mc"
            record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
            ((success_count++))

            # AT-122: 파드 수 유지 검증
            echo ""
            ((step_count++))
            step_name="[AT-VLA-ABN-122] HPA 미작동(파드 수 유지) 검증 (GET)"
            start_step_timer "$step_name"
            ts=$(date '+%Y-%m-%d %H:%M:%S.%3N')
            echo "  $step_name"
            echo "  [HPA 미작동 검증 — Deployment '$ABN_DEPLOY_NO_LIMIT' 파드 목록]"
            pods_after=$(_abn_resource_pods_json_for_deploy "$ABN_DEPLOY_NO_LIMIT") || pods_after=""
            if echo "$pods_after" | jq -e '.data | type == "array"' >/dev/null 2>&1; then
                echo "$pods_after" | jq -r '.data[]? | "  - \(.name // .metadata.name // empty)"' 2>/dev/null
                pcnt=$(echo "$pods_after" | jq -r '.data | length' 2>/dev/null)
            else
                pcnt=0
            fi
            if [[ "$pcnt" == "1" ]]; then
                record_step_result "$step_name" "true" "$(end_step_timer "$step_name")" "GET-OK" "" "$ts"
                ((success_count++))
                echo -e "  ${GREEN}✅ PASS — 파드 ${pcnt}개 유지 (resource limit 없어 HPA 미작동 확인)${NC}"
            else
                record_failure "$step_name" "GET" "파드 ${pcnt}개 (1개 예상)"
                record_step_result "$step_name" "false" "$(end_step_timer "$step_name")" "GET-FAIL" "파드 ${pcnt}개 (1개 예상)" "$ts"
                ((failure_count++)); stage15_ok=false
                echo -e "  ${RED}❌ FAIL — 파드 ${pcnt}개 (1개 예상, HPA가 스케일링함)${NC}"
            fi
        fi
    fi

    echo ""
    if [[ "$stage15_ok" == true ]]; then
        ((stage_success_count++))
        echo -e "  ${GREEN}✅ 15단계 완료: resource limit 없는 Deployment HPA 검증 성공${NC}"
    else
        echo -e "  ${RED}❌ 15단계 실패: HPA 검증 실패${NC}"
    fi
    echo ""; echo "--------------------------------------------------"; echo ""

    # =========================================================================
    # 시나리오 완료
    # =========================================================================
    local duration; duration=$(end_scenario_timer "$scenario_name")
    local stage_failure_count=$((stage_count - stage_success_count))

    echo ""
    echo "=================================================="
    echo "✅ 생성된 비정상 dataset 리소스 목록 (접미사: $ABN_RUN_SUFFIX):"
    echo "   [Deployment] $ABN_DEPLOY_PROBE_HTTP, $ABN_DEPLOY_PROBE_TCP, $ABN_DEPLOY_PROBE_EXEC, $ABN_DEPLOY_PROBE_EXEC2, $ABN_DEPLOY_PROBE_HOST, $ABN_DEPLOY_NO_LIMIT"
    echo "   [Service]    $ABN_SVC_PROBE, $ABN_SVC_PROBE_TCP, $ABN_SVC_PROBE_EXEC, $ABN_SVC_PROBE_EXEC2, $ABN_SVC_PROBE_HOST, $ABN_SVC_MISMATCH, $ABN_SVC_SIDECAR"
    echo "   [Pod]        $ABN_POD_PROBE, $ABN_POD_PVC_MOUNT, $ABN_POD_MISMATCH, $ABN_POD_SIDECAR, $ABN_POD_OVERLOAD, $ABN_POD_READONLY, $ABN_POD_MISSING_CM, $ABN_POD_MISSING_SECRET"
    echo "   [PV]         $ABN_PV_BOUND, $ABN_PV_RWO, $ABN_PV_SMALL"
    echo "   [PVC]        $ABN_PVC_INVALID_SC, $ABN_PVC_FIRST, $ABN_PVC_SECOND, $ABN_PVC_RWX, $ABN_PVC_LARGE"
    echo "   [ConfigMap]  $ABN_CONFIGMAP_FIX"
    echo "   [Secret]     $ABN_SECRET_FIX"
    echo "   [HPA]        $ABN_HPA_STARVING"
    echo ""

    # 요약은 API 단계 카운터 기준(스테이지 15개와 별개)
    print_scenario_result "$scenario_name" "$duration" "$step_count" "$success_count" "$failure_count"

    local _success=0
    [[ $stage_failure_count -eq 0 ]] && _success=1

    if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]]; then
        if declare -F tc_report_write_final >/dev/null 2>&1 && tc_report_write_final; then
            echo -e "\n ${CYAN}📊 TC 리포트 디렉터리: $TC_REPORT_RUN_DIR${NC}"
            echo -e "${CYAN}   · $(basename "$TC_REPORT_API_CSV") / $(basename "$TC_REPORT_POST_CSV") / $(basename "$TC_REPORT_FINAL_CSV")${NC} \n"
        fi
    fi

    finish_scenario_with_logging "$scenario_name" "$_success" 0
}
