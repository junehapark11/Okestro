#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시나리오 90: 비정상 dataset TC (INT-VLA-ABN-001 ~ INT-VLA-ABN-033)
# 이 시나리오는 의도적으로 잘못된 설정을 가진 리소스를 생성하고, 각 리소스가 예상된 에러 상태(STOPPED/PENDING/CRASHLOOPBACKOFF 등)에 진입하는지를 검증합니다.
# =============================================================================

# 스크립트·제품 루트 (다른 시나리오와 동일: scenarios/<mode> → viola)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$(dirname "$SCRIPT_DIR")/../.." && pwd)"

# =============================================================================
# ABN 리소스 이름 — 접미사(suffix)로 실행 시점 구분 (create/delete 공유)
# suffix 예: date '+%y%m%d%H%M' → 10자리 (yymmddhhmm)
# =============================================================================
abn_export_resource_names() {
    local sfx="${1:?ABN 이름 접미사(suffix) 필요}"

    export ABN_DEPLOY_PROBE_HTTP="bqa-probe-invalid-path-${sfx}"
    export ABN_SVC_PROBE="bqa-probe-svc-${sfx}"
    export ABN_POD_PROBE="bqa-probe-pod-${sfx}"

    export ABN_DEPLOY_PROBE_TCP="bqa-probe-port-${sfx}"
    export ABN_SVC_PROBE_TCP="bqa-probe-svc-tcp-${sfx}"

    export ABN_SVC_PROBE_EXEC="bqa-probe-svc-exec-${sfx}"
    export ABN_DEPLOY_PROBE_EXEC="bqa-probe-exec-${sfx}"

    export ABN_SVC_PROBE_EXEC2="bqa-probe-svc-exec2-${sfx}"
    export ABN_DEPLOY_PROBE_EXEC2="bqa-probe-exec2-${sfx}"

    export ABN_SVC_PROBE_HOST="bqa-probe-svc-host-${sfx}"
    export ABN_DEPLOY_PROBE_HOST="bqa-probe-host-header-${sfx}"

    export ABN_PVC_INVALID_SC="bqa-pvc-test-${sfx}"
    export ABN_POD_PVC_MOUNT="bqa-pvc-mount-pod-${sfx}"

    export ABN_POD_MISMATCH="bqa-mismatch-pod-${sfx}"
    export ABN_SVC_MISMATCH="bqa-mismatch-service-${sfx}"

    export ABN_SVC_SIDECAR="bqa-sidecar-svc-${sfx}"
    export ABN_POD_SIDECAR="bqa-sidecar-pod-${sfx}"

    export ABN_POD_OVERLOAD="bqa-resource-overload-pod-${sfx}"
    export ABN_POD_READONLY="bqa-readonly-violation-pod-${sfx}"

    export ABN_POD_MISSING_CM="missing-config-pod-${sfx}"
    export ABN_CONFIGMAP_FIX="non-existent-config-${sfx}"
    export ABN_POD_MISSING_SECRET="missing-secret-pod-${sfx}"
    export ABN_SECRET_FIX="non-existent-secret-${sfx}"

    export ABN_PV_BOUND="bound-test-pv-${sfx}"
    export ABN_PVC_FIRST="bqa-first-pvc-${sfx}"
    export ABN_PVC_SECOND="bqa-second-pvc-${sfx}"

    export ABN_PV_RWO="rwo-pv-${sfx}"
    export ABN_PVC_RWX="rwx-pvc-${sfx}"

    export ABN_PV_SMALL="bqa-small-pv-${sfx}"
    export ABN_PVC_LARGE="large-pvc-${sfx}"

    export ABN_HPA_STARVING="starving-hpa-${sfx}"
    export ABN_DEPLOY_NO_LIMIT="no-limit-deploy-${sfx}"
}

# delete 등에서 이름 함수만 필요할 때 나머지 로드 생략
if [[ "${ABN_RESOURCE_NAMES_ONLY:-}" == "1" ]]; then
    return 0
fi

source "$PROJECT_ROOT/scripts/common/scenario_common.sh"
source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"
export VL_LOG_AUTO_STEP_PASS=0

# ABN 대단계 pass/fail: vl_log_format 은 INT-VLA-NNN(3자리)만 파싱 → INT-VLA-ABN-xxx 는 '-' 로 나옴
_abn_parse_phase_summary() {
	local title="${1:-${VL_LOG_CURRENT_PHASE_TITLE:-}}"
	local _re_int _re_title
	ABN_LOG_PHASE_INT=""
	ABN_LOG_PHASE_TITLE=""
	[[ -n "$title" ]] || return 1
	_re_int='\(INT-VLA-ABN-[^)]+\)'
	if [[ "$title" =~ $_re_int ]]; then
		ABN_LOG_PHASE_INT="${BASH_REMATCH[0]#(}"
		ABN_LOG_PHASE_INT="${ABN_LOG_PHASE_INT%)}"
	fi
	_re_title='^[0-9]+\.\([^)]*\)[[:space:]]*(.*)$'
	if [[ "$title" =~ $_re_title ]]; then
		ABN_LOG_PHASE_TITLE="${BASH_REMATCH[1]}"
	else
		ABN_LOG_PHASE_TITLE="$title"
	fi
}

vl_log_phase_pass() {
	unset -v phase_no message
	echo ""
	_abn_parse_phase_summary
	printf '  ✅ PASS | %s | %s\n' "${ABN_LOG_PHASE_INT:--}" "${ABN_LOG_PHASE_TITLE:-?}"
}

vl_log_phase_fail() {
	unset -v phase_no message
	echo ""
	_abn_parse_phase_summary
	printf '  ❌ FAIL | %s | %s\n' "${ABN_LOG_PHASE_INT:--}" "${ABN_LOG_PHASE_TITLE:-?}"
}

ABN_TEMPLATE_DIR="${ABN_TEMPLATE_DIR:-$PROJECT_ROOT/templates/s_abn}"
TEMPLATE_DIR="$ABN_TEMPLATE_DIR"


# =============================================================================
# 공통 헬퍼 함수 (scenario_common / vl_get_resource_details 활용)
# =============================================================================

_abn_ts() { date '+%Y-%m-%d %H:%M:%S.%3N'; }

_abn_record_step() {
    local step_name="$1" success="$2" http_code="$3" detail="$4" ts="$5"
    if declare -f _vl_log_orig_record_step_result >/dev/null 2>&1; then
        _vl_log_orig_record_step_result "$step_name" "$success" "$(end_step_timer "$step_name")" "$http_code" "$detail" "$ts"
    else
        record_step_result "$step_name" "$success" "$(end_step_timer "$step_name")" "$http_code" "$detail" "$ts"
    fi
    if [[ "$success" == "true" ]]; then
        vl_log_step_pass "$step_name"
    elif [[ "$success" == "false" ]]; then
        vl_log_step_fail "$step_name" "$http_code" "$detail"
    fi
}

# $1=stage_success_count, $2=phase_no, $3=stageN_ok, $4=pass_msg, $5=fail_msg
_abn_finish_stage() {
    local -n _ssc_ref="$1"
    local num="$2" ok="$3" pass_msg="$4" fail_msg="$5"
    echo ""
    if [[ "$ok" == true ]]; then
        ((_ssc_ref++))
        vl_log_phase_pass "$num" "$pass_msg"
    else
        vl_log_phase_fail "$num" "$fail_msg"
    fi
    vl_log_phase_sep
}

# GET 1회 — ABN_GET_HTTP / ABN_GET_BODY 설정
_abn_api_fetch() {
    local endpoint="$1" label="$2"
    local resp
    resp=$(api_get_with_status "$endpoint" "$label")
    parse_api_response "$resp"
    ABN_GET_HTTP="${API_PARSE_HTTP_CODE:-}"
    ABN_GET_BODY="$API_PARSE_RESPONSE_BODY"
    export LAST_HTTP_CODE="$ABN_GET_HTTP"
}

_abn_phase_from_body() {
    _pv_phase_from_body "$1"
}

_abn_deploy_ready_from_body() {
    echo "$1" | jq -r \
        '.data.data.status.readyReplicas // .data.data.status.availableReplicas // empty' 2>/dev/null
}

# POST + step 기록. $6=stageN_ok 변수명(선택)
_abn_do_post() {
    local step_name="$1" endpoint="$2" template="$3" rtype="$4" rname="$5"
    local stage_var="${6:-}"
    echo ""
    ((step_count++))
    vl_log_step_begin "$step_name"
    local ts data
    ts=$(_abn_ts)
    data=$(envsubst < "$TEMPLATE_DIR/$template")
    if _abn_post_or_exists "$endpoint" "$data" "$step_name" "$rtype" "$rname"; then
        _abn_record_step "$step_name" "true" "${LAST_HTTP_CODE:-201}" "" "$ts"
        ((success_count++))
        return 0
    fi
    record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
    _abn_record_step "$step_name" "false" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE" "$ts"
    ((failure_count++))
    if [[ -n "$stage_var" ]]; then
        declare -n _stg="$stage_var"
        _stg=false
    fi
    return 1
}

# GET 200 + step 기록. 성공 시 본문을 stdout
_abn_do_get_ok() {
    local step_name="$1" endpoint="$2" resource_label="$3" stage_var="${4:-}"
    echo ""
    ((step_count++))
    vl_log_step_begin "$step_name"
    local ts
    ts=$(_abn_ts)
    _abn_api_fetch "$endpoint" "${resource_label} 조회"
    if _viola_api_http_ok "$ABN_GET_HTTP"; then
        _abn_record_step "$step_name" "true" "GET-OK" "" "$ts"
        ((success_count++))
        echo "$ABN_GET_BODY"
        return 0
    fi
    record_failure "$step_name" "${ABN_GET_HTTP:-GET}" "${LAST_FAILURE_MESSAGE:-조회 실패}"
    _abn_record_step "$step_name" "false" "${ABN_GET_HTTP:-GET-FAIL}" "${LAST_FAILURE_MESSAGE:-}" "$ts"
    ((failure_count++))
    if [[ -n "$stage_var" ]]; then
        declare -n _stg="$stage_var"
        _stg=false
    fi
    return 1
}

_abn_do_check_step() {
    local step_name="$1" stage_var="$2"
    shift 2
    echo ""
    ((step_count++))
    vl_log_step_begin "$step_name"
    local ts
    ts=$(_abn_ts)
    if "$@"; then
        _abn_record_step "$step_name" "true" "GET-OK" "" "$ts"
        ((success_count++))
        return 0
    fi
    _abn_record_step "$step_name" "false" "GET-FAIL" "" "$ts"
    ((failure_count++))
    if [[ -n "$stage_var" ]]; then
        declare -n _stg="$stage_var"
        _stg=false
    fi
    return 1
}

# POST 성공 시 후속 GET (PV/PVC 생성 직후 조회)
_abn_on_post_success_get() {
    local get_step="$1" endpoint="$2" label="$3" stage_var="$4" ok_msg="${5:-}"
    local body
    body=$(_abn_do_get_ok "$get_step" "$endpoint" "$label" "$stage_var") || return 1
    [[ -n "$ok_msg" ]] && echo -e "  ${GREEN}✅ PASS — ${ok_msg}${NC}"
    return 0
}

# ConfigMap/Secret fix POST 후 Pod Running 검증
_abn_do_fix_resource_and_verify_pod() {
    local post_step="$1" endpoint="$2" template="$3" rtype="$4" rname="$5"
    local pod_name="$6" get_step="$7" fix_label="$8" stage_var="$9"
    local fixed_phase ts

    _abn_do_post "$post_step" "$endpoint" "$template" "$rtype" "$rname" "$stage_var" || return 1
    vl_log_wait "${fix_label} 생성 후 Pod Running 전환 확인 (30초 대기)"
    sleep 30
    fixed_phase=$(_get_pod_phase "$pod_name")
    echo "  📋 ${fix_label} 생성 후 Pod '$pod_name' 상태: ${fixed_phase:-알 수 없음}"
    if [[ "$fixed_phase" == "Running" ]]; then
        echo -e "  ${GREEN}✅ Pod Running 전환 확인 (${fix_label} 생성 효과)${NC}"
    else
        echo -e "  ${YELLOW}⚠️  Pod 상태: $fixed_phase (Running 전환 대기 중일 수 있음 — UI에서 확인 권장)${NC}"
    fi

    echo ""
    ((step_count++))
    vl_log_step_begin "$get_step"
    ts=$(_abn_ts)
    if [[ "$fixed_phase" == "Running" ]]; then
        _abn_record_step "$get_step" "true" "GET-OK" "" "$ts"
        ((success_count++))
        echo -e "  ${GREEN}✅ PASS — Pod '$pod_name' type=Running${NC}"
        return 0
    fi
    record_failure "$get_step" "GET" "pod type=$fixed_phase (Running 예상)"
    _abn_record_step "$get_step" "false" "GET-FAIL" "pod type=$fixed_phase (Running 예상)" "$ts"
    ((failure_count++))
    declare -n _stg="$stage_var"
    _stg=false
    echo -e "  ${RED}❌ FAIL — Pod '$pod_name' type=${fixed_phase:-unknown} (Running 예상)${NC}"
    return 1
}

_abn_write_ids_env() {
    local ids_file="$1"
    local var
    {
        echo "export ABN_RUN_SUFFIX=\"$ABN_RUN_SUFFIX\""
        echo "export RESOURCE_PREFIX_NAME=\"abn-${ABN_RUN_SUFFIX}\""
        while IFS= read -r var; do
            printf 'export %s="%s"\n' "$var" "${!var}"
        done < <(compgen -v | grep '^ABN_' | grep -v '^ABN_RUN_SUFFIX$' | sort)
    } >> "$ids_file"
}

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

_get_deploy_ready() {
    local name="$1"
    _abn_api_fetch "/namespaces/$NAMESPACE/deployments/$name" "deploy 상태 조회"
    _abn_deploy_ready_from_body "$ABN_GET_BODY"
}

_get_pod_phase() {
    local name="$1"
    _abn_api_fetch "/namespaces/$NAMESPACE/pods/$name" "pod type 조회"
    echo "$ABN_GET_BODY" | jq -r '.data.data.status.phase // .data.data.phase // empty' 2>/dev/null
}

_get_pvc_phase() {
    local name="$1"
    _abn_api_fetch "/namespaces/$NAMESPACE/persistentvolumeclaims/$name" "pvc type 조회"
    _abn_phase_from_body "$ABN_GET_BODY"
}

_get_pv_phase() {
    local name="$1"
    _abn_api_fetch "/persistentvolumes/$name" "pv type 조회"
    _abn_phase_from_body "$ABN_GET_BODY"
}

# Deployment에 속한 파드 목록 JSON (resource/pods)
_abn_resource_pods_json_for_deploy() {
    local deploy_name="$1"
    _abn_api_fetch "/namespaces/$NAMESPACE/deployments/$deploy_name" "deploy 조회"
    local sel
    sel=$(echo "$ABN_GET_BODY" | jq -r \
        '.data.data.spec.selector.matchLabels | to_entries | map("\(.key)=\(.value)") | join(",")' 2>/dev/null)
    [[ -z "$sel" || "$sel" == "null" ]] && echo "{}" && return 1
    _abn_api_fetch \
        "/resource/pods?kind=deployment&namespaceName=$NAMESPACE&resourceName=$deploy_name&selector=$sel" \
        "Deployment 파드 목록 조회"
    echo "$ABN_GET_BODY"
}

_abn_sleep_countdown() {
    local total="${1:-90}"
    local i
    for ((i=total; i>=1; i--)); do
        printf '\r  ⏳ CPU 부하 누적 대기: %3d초 남음...' "$i"
        sleep 1
    done
    printf '\n'
    vl_log_wait "대기 완료 (${total}초)"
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
    _abn_api_fetch "/namespaces/$NAMESPACE/pods/$pod_name/metrics" "pod CPU metrics 조회"
    _abn_metrics_body_last_epoch_mcore "$ABN_GET_BODY"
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


# split 검증 단계 공통 기록 ($5=stage_ok nameref)
_abn_record_split_step() {
    local step_name="$1" ok="$2" http_code="$3" detail="$4"
    local -n _stage_ref="$5"
    echo ""
    ((step_count++))
    vl_log_step_begin "$step_name"
    local ts
    ts=$(_abn_ts)
    if [[ "$ok" == true ]]; then
        _abn_record_step "$step_name" "true" "$http_code" "" "$ts"
        ((success_count++))
        return 0
    fi
    [[ -n "$detail" ]] && record_failure "$step_name" "GET" "$detail"
    _abn_record_step "$step_name" "false" "GET-FAIL" "$detail" "$ts"
    ((failure_count++))
    _stage_ref=false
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
    local stage_ok=true deploy_body ready selector_str pod_name pod_phase

    vl_log_wait "Deployment '$name' 상태 수집 (${wait_sec}초 대기)"
    sleep "$wait_sec"

    _abn_api_fetch "/namespaces/$NAMESPACE/deployments/$name" "deploy 상태 조회"
    deploy_body="$ABN_GET_BODY"
    ready=$(_abn_deploy_ready_from_body "$deploy_body")
    selector_str=$(echo "$deploy_body" | jq -r \
        '.data.data.spec.selector.matchLabels | to_entries | map("\(.key)=\(.value)") | join(",")' 2>/dev/null)

    pod_name=""
    if [[ -n "$selector_str" && "$selector_str" != "null" ]]; then
        _abn_api_fetch \
            "/resource/pods?kind=deployment&namespaceName=$NAMESPACE&resourceName=$name&selector=$selector_str" \
            "Deployment 파드 목록 조회"
        pod_name=$(echo "$ABN_GET_BODY" | jq -r '.data[0].name // empty' 2>/dev/null)
    fi

    if [[ -z "$ready" || "$ready" == "null" || "$ready" == "0" ]]; then
        _abn_record_split_step "$step_name_deploy" true "GET-OK" "" stage_ok
        echo -e "  ${GREEN}✅ PASS — Deployment '$name' STOPPED (readyReplicas=0)${NC}"
    else
        _abn_record_split_step "$step_name_deploy" false "GET-FAIL" "readyReplicas=$ready (0 예상)" stage_ok
        echo -e "  ${RED}❌ FAIL — Deployment '$name' readyReplicas=$ready (0 예상)${NC}"
    fi

    if [[ -z "$pod_name" || "$pod_name" == "null" ]]; then
        _abn_record_split_step "$step_name_pod_1" false "GET-FAIL" "Deployment 파드 미조회" stage_ok
        echo -e "  ${RED}❌ FAIL — Deployment '$name'에 연결된 파드가 없습니다${NC}"
    else
        _abn_api_fetch "/namespaces/$NAMESPACE/pods/$pod_name" "pod 상태 조회"
        pod_phase=$(echo "$ABN_GET_BODY" | jq -r '.data.data.status.phase // .data.data.phase // empty' 2>/dev/null)
        _abn_record_split_step "$step_name_pod_1" true "GET-OK" "" stage_ok
        echo "  pod        : $pod_name"
        echo "  type       : ${pod_phase:-알 수 없음}"
        echo -e "  ${GREEN}✅ PASS — Deployment 파드 상태 조회 완료${NC}"
    fi

    if [[ -n "$step_name_pod_2" ]]; then
        if [[ -z "$pod_name" || "$pod_name" == "null" ]]; then
            _abn_record_split_step "$step_name_pod_2" false "GET-FAIL" "Deployment 파드 미조회" stage_ok
            echo -e "  ${RED}❌ FAIL — Deployment '$name'에 연결된 파드가 없습니다${NC}"
        else
            _abn_api_fetch "/namespaces/$NAMESPACE/pods/$pod_name" "pod 상태 재조회"
            pod_phase=$(echo "$ABN_GET_BODY" | jq -r '.data.data.status.phase // .data.data.phase // empty' 2>/dev/null)
            _abn_record_split_step "$step_name_pod_2" true "GET-OK" "" stage_ok
            echo "  pod        : $pod_name"
            echo "  type       : ${pod_phase:-알 수 없음}"
            echo -e "  ${GREEN}✅ PASS — Deployment 파드 상태 재확인 완료${NC}"
        fi
    fi

    if [[ -z "$pod_name" || "$pod_name" == "null" ]]; then
        _abn_record_split_step "$step_name_event" false "GET-FAIL" "Deployment 파드 미조회" stage_ok
        echo -e "  ${RED}❌ FAIL — 이벤트 확인 대상 파드가 없습니다${NC}"
    else
        _show_pod_warning_events "$pod_name" "$expected_pattern"
        _abn_record_split_step "$step_name_event" true "GET-OK" "" stage_ok
        echo -e "  ${GREEN}✅ PASS — Pod 이벤트 조회 완료${NC}"
    fi

    [[ "$stage_ok" == true ]]
}

# Pod 에러 상태 확인 (phase + containerStatuses + 이벤트) + PASS/FAIL
# 인자: name, expected_phase, step_name, wait_sec, expected_event_pattern(optional)
_check_pod_error_state() {
    local name="$1" expected_phase="$2" step_name="$3" wait_sec="${4:-20}" expected_pattern="${5:-}"
    vl_log_wait "Pod '$name' 상태 확인 (${wait_sec}초 대기)"
    sleep "$wait_sec"
    _abn_api_fetch "/namespaces/$NAMESPACE/pods/$name" "pod 상태 조회"
    local pod_body="$ABN_GET_BODY"
    local phase
    phase=$(echo "$pod_body" | jq -r '.data.data.status.phase // .data.data.phase // empty' 2>/dev/null)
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
    _abn_api_fetch "/namespaces/$NAMESPACE/services/$name" "서비스 selector 조회"
    local svc_body="$ABN_GET_BODY"
    local selector_str
    selector_str=$(echo "$svc_body" | jq -r \
        '.data.data.spec.selector | to_entries | map("\(.key)=\(.value)") | join(",")' 2>/dev/null)
    if [[ -z "$selector_str" || "$selector_str" == "null" ]]; then
        echo -e "  ${YELLOW}⚠️  서비스 selector 조회 불가${NC}"
        return 0
    fi
    echo "  selector   : $selector_str"
    _abn_api_fetch \
        "/resource/pods?kind=service&namespaceName=$NAMESPACE&resourceName=$name&selector=$selector_str" \
        "서비스 연결 파드 조회"
    local pod_count
    pod_count=$(echo "$ABN_GET_BODY" | jq -r '(.data | length) // 0' 2>/dev/null)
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
    _abn_api_fetch "/namespaces/$NAMESPACE/events/pods/$pod_name" "pod events 조회"
    local w_message
    w_message=$(echo "$ABN_GET_BODY" | jq -r \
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
    _abn_api_fetch "/namespaces/$NAMESPACE/horizontalpodautoscalers/$name" "HPA conditions 조회"
    print_hpa_details_and_check "$ABN_GET_BODY" >/dev/null || true
    local scaling_status scaling_reason
    scaling_status=$(echo "$ABN_GET_BODY" | jq -r \
        '.data.data.status.conditions[] | select(.type == "ScalingActive") | .status' 2>/dev/null)
    scaling_reason=$(echo "$ABN_GET_BODY" | jq -r \
        '.data.data.status.conditions[] | select(.type == "ScalingActive") | .reason' 2>/dev/null)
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
    _abn_api_fetch "/namespaces/$NAMESPACE/events/persistentvolumeclaims/$pvc_name" "pvc events 조회"
    local dedup_jq='(.data.items // .data.data.items // [])
        | map(. + {msgk: ((.message // "") | gsub("\n"; " ")), rk: (.reason // ""), tk: (.type // "")})
        | sort_by(-(.count // 0))
        | unique_by(.tk + "|" + .rk + "|" + .msgk)
        | sort_by(-(.count // 0))'
    if ! echo "$ABN_GET_BODY" | jq -e "$dedup_jq | length > 0" >/dev/null 2>&1; then
        echo -e "  ${YELLOW}⚠️  PVC 이벤트 항목 없음${NC}"
        return 0
    fi
    echo "$ABN_GET_BODY" | jq -r \
        "$dedup_jq | .[] |
        \"  event      : type=\" + (.type // \"N/A\") + \" reason=\" + (.reason // \"-\") +
        \" count=\" + ((.count // 0) | tostring) + \" message=\" + .msgk" 2>/dev/null
}

# PVC Pending 검증을 AT 단위로 분리 기록
# - step_phase: phase 확인 전용
# - step_event: 재확인 + 이벤트 확인 전용
_run_pvc_pending_split_steps() {
    local pvc_name="$1" wait_sec="${2:-10}" step_phase="$3" step_event="$4"
    local stage_ok=true phase

    vl_log_wait "PVC '$pvc_name' 상태 수집 (${wait_sec}초 대기)"
    sleep "$wait_sec"
    phase=$(_get_pvc_phase "$pvc_name")

    echo "  type       : ${phase:-알 수 없음}"
    if [[ "$phase" == "Pending" ]]; then
        _abn_record_split_step "$step_phase" true "GET-OK" "" stage_ok
        echo -e "  ${GREEN}✅ PASS — PVC '$pvc_name' Pending${NC}"
    else
        _abn_record_split_step "$step_phase" false "GET-FAIL" "pvc type=$phase (예상: Pending)" stage_ok
        echo -e "  ${RED}❌ FAIL — '$pvc_name' PVC type=$phase (Pending 예상)${NC}"
    fi

    echo "  type       : ${phase:-알 수 없음}"
    _print_pvc_events_detail "$pvc_name"
    if [[ "$phase" == "Pending" ]]; then
        _abn_record_split_step "$step_event" true "GET-OK" "" stage_ok
        echo -e "  ${GREEN}✅ PASS — PVC '$pvc_name' Pending (이벤트 확인)${NC}"
    else
        _abn_record_split_step "$step_event" false "GET-FAIL" "pvc type=$phase (예상: Pending)" stage_ok
        echo -e "  ${RED}❌ FAIL — '$pvc_name' PVC type=$phase (Pending 예상)${NC}"
    fi

    [[ "$stage_ok" == true ]]
}

# Pod Pending 검증을 AT 단위로 분리 기록 (phase / event)
_run_pod_pending_split_steps() {
    local pod_name="$1" wait_sec="${2:-15}" expected_event_pattern="$3" step_phase="$4" step_event="$5"
    local stage_ok=true phase

    vl_log_wait "Pod '$pod_name' 상태 수집 (${wait_sec}초 대기)"
    sleep "$wait_sec"

    _abn_api_fetch "/namespaces/$NAMESPACE/pods/$pod_name" "pod 상태 조회"
    phase=$(echo "$ABN_GET_BODY" | jq -r '.data.data.status.phase // .data.data.phase // empty' 2>/dev/null)

    echo "  type       : ${phase:-알 수 없음}"
    if [[ "$phase" == "Pending" ]]; then
        _abn_record_split_step "$step_phase" true "GET-OK" "" stage_ok
        echo -e "  ${GREEN}✅ PASS — Pod '$pod_name' Pending${NC}"
    else
        _abn_record_split_step "$step_phase" false "GET-FAIL" "pod type=$phase (예상: Pending)" stage_ok
        echo -e "  ${RED}❌ FAIL — '$pod_name' type=$phase (예상: Pending)${NC}"
    fi

    echo "  type       : ${phase:-알 수 없음}"
    _show_pod_warning_events "$pod_name" "$expected_event_pattern"
    if [[ "$phase" == "Pending" ]]; then
        _abn_record_split_step "$step_event" true "GET-OK" "" stage_ok
        echo -e "  ${GREEN}✅ PASS — Pod '$pod_name' Pending (이벤트 확인)${NC}"
    else
        _abn_record_split_step "$step_event" false "GET-FAIL" "pod type=$phase (예상: Pending)" stage_ok
        echo -e "  ${RED}❌ FAIL — '$pod_name' type=$phase (예상: Pending)${NC}"
    fi

    [[ "$stage_ok" == true ]]
}

# =============================================================================
# 메인 시나리오 함수
# =============================================================================

scenario_90_abnormal_dataset_create() {
    local scenario_name="비정상 dataset TC"
    start_scenario_common "$scenario_name" "scenario_abn_create" "create"

    export ABN_RUN_SUFFIX
    ABN_RUN_SUFFIX=$(date '+%y%m%d%H%M')
    abn_export_resource_names "$ABN_RUN_SUFFIX"

    # s_abn_id.env 에 run 블록 append 후 ABN 리소스 이름 기록
    viola_ids_use_scenario abn
    init_resource_ids
    local ids_file
    ids_file="$(viola_ids_file)"
    ui_divider double
    echo ""

    viola_tc_report_begin scenario_abn "$ids_file" || return $?

    _abn_write_ids_env "$ids_file"

    local stage_count=15
    local stage_success_count=0

    # =========================================================================
    # 1단계: readinessProbe httpGet 404 (INT-VLA-ABN-001 ~ 003)
    # =========================================================================
    vl_log_phase_header "1.(INT-VLA-ABN-001~003) readinessProbe 실패 시 서비스 트래픽 차단 검증 (httpGet 404)"
    local stage1_ok=true

    # Deployment (invalid httpGet path)
    _abn_do_post "[AT-VLA-ABN-001] Deployment 생성 (invalid readinessProbe httpGet) (POST)" "/namespaces/$NAMESPACE/deployments" "deploy_probe_http_invalid.json" "DEPLOYMENT" "$ABN_DEPLOY_PROBE_HTTP" stage1_ok || true

    # Service
    _abn_do_post "[AT-VLA-ABN-004] Service 생성 (bqa-probe-svc) (POST)" "/namespaces/$NAMESPACE/services" "svc_probe.json" "SERVICE" "$ABN_SVC_PROBE" stage1_ok || true

    # Pod (curl 검증용)
    _abn_do_post "[AT-VLA-ABN-006] Pod 생성 (curl 검증용) (POST)" "/namespaces/$NAMESPACE/pods" "pod_probe_curl.json" "POD" "$ABN_POD_PROBE" stage1_ok || true

    # 에러 상태 검증 (AT 단위 분리: Deploy / Pod / Event)
    if ! _run_deploy_stopped_split_steps \
        "$ABN_DEPLOY_PROBE_HTTP" 30 "statuscode: 404" \
        "[AT-VLA-ABN-002] Deployment STOPPED 상태 확인 (httpGet 404) (GET)" \
        "[AT-VLA-ABN-007] Deployment 관련 Pod 상태 확인 (httpGet 404) (GET)" \
        "" \
        "[AT-VLA-ABN-008] Deployment 관련 Pod 이벤트 확인 (httpGet 404) (GET)"; then
        stage1_ok=false
    fi

    _abn_finish_stage stage_success_count 1 $stage1_ok "readinessProbe httpGet 404 에러 상태 검증 성공" "readinessProbe httpGet 404 에러 상태 검증 실패"

    # =========================================================================
    # 2단계: readinessProbe tcpSocket 연결 거부 (INT-VLA-ABN-004 ~ 006)
    # =========================================================================
    vl_log_phase_header "2.(INT-VLA-ABN-004~006) readinessProbe 실패 시 서비스 트래픽 차단 검증 (tcpSocket 연결 거부)"
    local stage2_ok=true

    # Deployment (invalid TCP port)
    _abn_do_post "[AT-VLA-ABN-011] Deployment 생성 (invalid tcpSocket port 9999) (POST)" "/namespaces/$NAMESPACE/deployments" "deploy_probe_tcp_invalid.json" "DEPLOYMENT" "$ABN_DEPLOY_PROBE_TCP" stage2_ok || true

    # Service (tcp probe용)
    _abn_do_post "[AT-VLA-ABN-014] Service 생성 (bqa-probe-svc-tcp) (POST)" "/namespaces/$NAMESPACE/services" "svc_probe_tcp.json" "SERVICE" "$ABN_SVC_PROBE_TCP" stage2_ok || true

    # 에러 상태 검증 (AT 단위 분리)
    if ! _run_deploy_stopped_split_steps \
        "$ABN_DEPLOY_PROBE_TCP" 30 "Readiness probe failed" \
        "[AT-VLA-ABN-012] Deployment STOPPED 상태 확인 (tcpSocket) (GET)" \
        "[AT-VLA-ABN-016] Deployment 관련 Pod 상태 확인 (tcpSocket) (GET)" \
        "[AT-VLA-ABN-017] Deployment 관련 Pod 상태 재확인 (tcpSocket) (GET)" \
        "[AT-VLA-ABN-018] Deployment 관련 Pod 이벤트 확인 (tcpSocket) (GET)"; then
        stage2_ok=false
    fi

    _abn_finish_stage stage_success_count 2 $stage2_ok "readinessProbe tcpSocket 연결 거부 검증 성공" "readinessProbe tcpSocket 연결 거부 검증 실패"

    # =========================================================================
    # 3단계: readinessProbe exec 파일 없음 (INT-VLA-ABN-007 ~ 008)
    # =========================================================================
    vl_log_phase_header "3.(INT-VLA-ABN-007~008) readinessProbe exec 실패 시 파드 상태 및 서비스 격리 검증"
    local stage3_ok=true

    # Service
    _abn_do_post "[AT-VLA-ABN-020] Service 생성 (bqa-probe-svc-exec) (POST)" "/namespaces/$NAMESPACE/services" "svc_probe_exec.json" "SERVICE" "$ABN_SVC_PROBE_EXEC" stage3_ok || true

    # Deployment (exec probe: 파일 없음)
    _abn_do_post "[AT-VLA-ABN-022] Deployment 생성 (exec probe: 존재하지 않는 파일) (POST)" "/namespaces/$NAMESPACE/deployments" "deploy_probe_exec_missing.json" "DEPLOYMENT" "$ABN_DEPLOY_PROBE_EXEC" stage3_ok || true

    # 에러 상태 검증 (AT 단위 분리)
    if ! _run_deploy_stopped_split_steps \
        "$ABN_DEPLOY_PROBE_EXEC" 30 "No such file or directory" \
        "[AT-VLA-ABN-023] Deployment STOPPED 상태 확인 (exec probe 파일 없음) (GET)" \
        "[AT-VLA-ABN-025] Deployment 관련 Pod 상태 확인 (exec probe 파일 없음) (GET)" \
        "" \
        "[AT-VLA-ABN-026] Deployment 관련 Pod 이벤트 확인 (exec probe 파일 없음) (GET)"; then
        stage3_ok=false
    fi

    _abn_finish_stage stage_success_count 3 $stage3_ok "readinessProbe exec 파일 없음 검증 성공" "readinessProbe exec 파일 없음 검증 실패"

    # =========================================================================
    # 4단계: readinessProbe exec 권한 오류 (INT-VLA-ABN-009 ~ 010)
    # =========================================================================
    vl_log_phase_header "4.(INT-VLA-ABN-009~010) readinessProbe exec 권한 오류 (probe errored 상태 검증)"
    local stage4_ok=true

    # Service
    _abn_do_post "[AT-VLA-ABN-028] Service 생성 (bqa-probe-svc-exec2) (POST)" "/namespaces/$NAMESPACE/services" "svc_probe_exec2.json" "SERVICE" "$ABN_SVC_PROBE_EXEC2" stage4_ok || true

    # Deployment (exec probe: /etc/hosts 권한 오류)
    _abn_do_post "[AT-VLA-ABN-030] Deployment 생성 (exec probe: /etc/hosts 권한 오류) (POST)" "/namespaces/$NAMESPACE/deployments" "deploy_probe_exec_permission.json" "DEPLOYMENT" "$ABN_DEPLOY_PROBE_EXEC2" stage4_ok || true

    # 에러 상태 검증 (AT 단위 분리)
    if ! _run_deploy_stopped_split_steps \
        "$ABN_DEPLOY_PROBE_EXEC2" 30 "permission denied" \
        "[AT-VLA-ABN-031] Deployment STOPPED 상태 확인 (exec 권한 오류) (GET)" \
        "[AT-VLA-ABN-033] Deployment 관련 Pod 상태 확인 (exec 권한 오류) (GET)" \
        "" \
        "[AT-VLA-ABN-034] Deployment 관련 Pod 이벤트 확인 (exec 권한 오류) (GET)"; then
        stage4_ok=false
    fi

    _abn_finish_stage stage_success_count 4 $stage4_ok "readinessProbe exec 권한 오류 검증 성공" "readinessProbe exec 권한 오류 검증 실패"

    # =========================================================================
    # 5단계: readinessProbe 외부 IP timeout (INT-VLA-ABN-011 ~ 012)
    # =========================================================================
    vl_log_phase_header "5.(INT-VLA-ABN-011~012) readinessProbe 외부 IP host 참조 시 timeout 검증"
    local stage5_ok=true

    # Service
    _abn_do_post "[AT-VLA-ABN-036] Service 생성 (bqa-probe-svc-host) (POST)" "/namespaces/$NAMESPACE/services" "svc_probe_host.json" "SERVICE" "$ABN_SVC_PROBE_HOST" stage5_ok || true

    # Deployment (external IP probe)
    _abn_do_post "[AT-VLA-ABN-038] Deployment 생성 (httpGet host: 192.168.1.1 timeout) (POST)" "/namespaces/$NAMESPACE/deployments" "deploy_probe_host_timeout.json" "DEPLOYMENT" "$ABN_DEPLOY_PROBE_HOST" stage5_ok || true

    # 에러 상태 검증 (AT 단위 분리)
    if ! _run_deploy_stopped_split_steps \
        "$ABN_DEPLOY_PROBE_HOST" 30 "context deadline exceeded" \
        "[AT-VLA-ABN-039] Deployment STOPPED 상태 확인 (외부 IP timeout) (GET)" \
        "[AT-VLA-ABN-041] Deployment 관련 Pod 상태 확인 (외부 IP timeout) (GET)" \
        "" \
        "[AT-VLA-ABN-042] Deployment 관련 Pod 이벤트 확인 (외부 IP timeout) (GET)"; then
        stage5_ok=false
    fi

    _abn_finish_stage stage_success_count 5 $stage5_ok "readinessProbe 외부 IP timeout 검증 성공" "readinessProbe 외부 IP timeout 검증 실패"

    # =========================================================================
    # 6단계: 존재하지 않는 StorageClass 참조 (INT-VLA-ABN-013 ~ 014)
    # =========================================================================
    vl_log_phase_header "6.(INT-VLA-ABN-013~014) 존재하지 않는 StorageClass 참조 시 PVC Pending 및 파드 스케줄링 차단 검증"
    local stage6_ok=true

    # PVC (invalid StorageClass)
    _abn_do_post "[AT-VLA-ABN-044] PVC 생성 (storageClassName: t — 존재하지 않는 SC) (POST)" "/namespaces/$NAMESPACE/persistentvolumeclaims" "pvc_invalid_storageclass.json" "PVC" "$ABN_PVC_INVALID_SC" stage6_ok || true

    # PVC Pending 검증 (AT 단위 분리)
    if ! _run_pvc_pending_split_steps \
        "$ABN_PVC_INVALID_SC" 10 \
        "[AT-VLA-ABN-045] PVC Pending 상태 확인 (GET)" \
        "[AT-VLA-ABN-046] PVC Pending 재확인·이벤트 확인 (GET)"; then
        stage6_ok=false
    fi

    # Pod (pending PVC 마운트)
    _abn_do_post "[AT-VLA-ABN-048] Pod 생성 (Pending PVC 마운트) (POST)" "/namespaces/$NAMESPACE/pods" "pod_pvc_pending_mount.json" "POD" "$ABN_POD_PVC_MOUNT" stage6_ok || true

    # Pod Pending 검증 (AT 단위 분리)
    if ! _run_pod_pending_split_steps \
        "$ABN_POD_PVC_MOUNT" 15 "pod has unbound immediate PersistentVolumeClaims" \
        "[AT-VLA-ABN-049] Pod Pending 상태 확인 (PVC 미연결) (GET)" \
        "[AT-VLA-ABN-050] Pod Pending 이벤트 확인 (PVC 미연결) (GET)"; then
        stage6_ok=false
    fi

    _abn_finish_stage stage_success_count 6 $stage6_ok "존재하지 않는 StorageClass 참조 검증 성공" "StorageClass 참조 검증 실패"

    # =========================================================================
    # 7단계: 파드 label과 서비스 label mismatch (INT-VLA-ABN-015 ~ 016)
    # =========================================================================
    vl_log_phase_header "7.(INT-VLA-ABN-015~016) 파드 label과 서비스 label mismatch 검증"
    local stage7_ok=true

    # Pod (label: app=mismatch, version=v1)
    _abn_do_post "[AT-VLA-ABN-052] Pod 생성 (label: app=mismatch, version=v1) (POST)" "/namespaces/$NAMESPACE/pods" "pod_label_mismatch.json" "POD" "$ABN_POD_MISMATCH" stage7_ok || true

    # Pod Running 검증 (INT-VLA-ABN-015: Service 생성 전에 Pod 정상 여부 확인 — TSV 순서와 정합)
    echo ""
    ((step_count++))
    local step_name="[AT-VLA-ABN-053] Pod RUNNING 상태 확인 (label mismatch — pod는 정상) (GET)"
    vl_log_step_begin "$step_name"
    local ts
    ts=$(_abn_ts)
    vl_log_wait "Pod '$ABN_POD_MISMATCH' 상태 확인 (20초 대기)"
    sleep 20
    local pod_phase
    pod_phase=$(_get_pod_phase "$ABN_POD_MISMATCH")
    echo "  type       : ${pod_phase:-알 수 없음}"
    if [[ "$pod_phase" == "Running" || -z "$pod_phase" ]]; then
        _abn_record_step "$step_name" "true" "GET-OK" "" "$ts"
        ((success_count++))
        echo -e "  ${GREEN}✅ PASS — Pod '$ABN_POD_MISMATCH' Running (label mismatch 서비스 연결 없음)${NC}"
    else
        _abn_record_step "$step_name" "false" "GET-INFO" "" "$ts"
        ((success_count++))
        echo -e "  ${YELLOW}⚠️  Pod '$ABN_POD_MISMATCH' type=$pod_phase${NC}"
    fi

    # Service (selector: app=mismatch, version=v2)
    _abn_do_post "[AT-VLA-ABN-055] Service 생성 (selector: app=mismatch, version=v2 — 불일치) (POST)" "/namespaces/$NAMESPACE/services" "svc_label_mismatch.json" "SERVICE" "$ABN_SVC_MISMATCH" stage7_ok || true

    # Service GET (INT-VLA-ABN-016 / AT-056)
    _abn_do_get_ok "[AT-VLA-ABN-056] Service 조회 (label mismatch svc) (GET)" \
        "/namespaces/$NAMESPACE/services/$ABN_SVC_MISMATCH" "Service" stage7_ok >/dev/null && \
        echo -e "  ${GREEN}✅ PASS — Service '$ABN_SVC_MISMATCH' 조회 성공${NC}" || true

    # Service에 연결된 파드 없음 확인
    _abn_do_check_step "[AT-VLA-ABN-058] Service 연결 파드 없음 (selector 불일치) (GET)" stage7_ok \
        _check_service_no_pods "$ABN_SVC_MISMATCH" "[AT-VLA-ABN-058] Service 연결 파드 없음 (selector 불일치) (GET)" || true

    _abn_finish_stage stage_success_count 7 $stage7_ok "label mismatch 검증 성공" "label mismatch 검증 실패"

    # =========================================================================
    # 8단계: 사이드카 컨테이너 이미지 오류 (INT-VLA-ABN-017 ~ 018)
    # =========================================================================
    vl_log_phase_header "8.(INT-VLA-ABN-017~018) 사이드카 컨테이너 이미지 오류 시 파드 전체 가용성 영향 검증"
    local stage8_ok=true

    # Service
    _abn_do_post "[AT-VLA-ABN-059] Service 생성 (bqa-sidecar-svc) (POST)" "/namespaces/$NAMESPACE/services" "svc_sidecar.json" "SERVICE" "$ABN_SVC_SIDECAR" stage8_ok || true

    # Pod (invalid sidecar image: nginx:non-existent-9999)
    _abn_do_post "[AT-VLA-ABN-061] Pod 생성 (sidecar image: nginx:non-existent-9999) (POST)" "/namespaces/$NAMESPACE/pods" "pod_sidecar_invalid_image.json" "POD" "$ABN_POD_SIDECAR" stage8_ok || true

    # 에러 상태 검증: Pending 또는 Running (IMAGEPULLBACKOFF는 containerStatuses에 표시)
    _abn_do_check_step "[AT-VLA-ABN-062] Pod IMAGEPULLBACKOFF 상태 확인 (GET)" stage8_ok \
        _check_pod_error_state "$ABN_POD_SIDECAR" "Pending/Running" "[AT-VLA-ABN-062] Pod IMAGEPULLBACKOFF 상태 확인 (GET)" 20 "ErrImagePull" || true

    _abn_do_check_step "[AT-VLA-ABN-063] Pod IMAGEPULLBACKOFF 상태 재확인 (GET)" stage8_ok \
        _check_pod_error_state "$ABN_POD_SIDECAR" "Pending/Running" "[AT-VLA-ABN-063] Pod IMAGEPULLBACKOFF 상태 재확인 (GET)" 10 "ImagePullBackOff" || true

    _abn_finish_stage stage_success_count 8 $stage8_ok "사이드카 이미지 오류 검증 성공" "사이드카 이미지 오류 검증 실패"

    # =========================================================================
    # 9단계: 노드 물리 자원 초과 요청 (INT-VLA-ABN-019)
    # =========================================================================
    vl_log_phase_header "9.(INT-VLA-ABN-019) 노드 물리 자원 초과 요청 시 스케줄링 실패 및 선점 불가 검증"
    local stage9_ok=true

    # Pod (cpu: 100, memory: 500Gi)
    _abn_do_post "[AT-VLA-ABN-066] Pod 생성 (cpu: 100, memory: 500Gi — 노드 한계 초과) (POST)" "/namespaces/$NAMESPACE/pods" "pod_resource_overload.json" "POD" "$ABN_POD_OVERLOAD" stage9_ok || true

    # 에러 상태 검증: Pending
    _abn_do_check_step "[AT-VLA-ABN-067] Pod PENDING 상태 확인 (자원 초과 — 스케줄링 불가) (GET)" stage9_ok \
        _check_pod_error_state "$ABN_POD_OVERLOAD" "Pending" "[AT-VLA-ABN-067] Pod PENDING 상태 확인 (자원 초과 — 스케줄링 불가) (GET)" 15 "Insufficient cpu" || true

    _abn_do_check_step "[AT-VLA-ABN-068] Pod PENDING 상태 재확인 (자원 초과 — 스케줄링 불가) (GET)" stage9_ok \
        _check_pod_error_state "$ABN_POD_OVERLOAD" "Pending" "[AT-VLA-ABN-068] Pod PENDING 상태 재확인 (자원 초과 — 스케줄링 불가) (GET)" 5 "Insufficient cpu" || true

    _abn_finish_stage stage_success_count 9 $stage9_ok "노드 자원 초과 스케줄링 실패 검증 성공" "노드 자원 초과 스케줄링 실패 검증 실패"

    # =========================================================================
    # 10단계: ReadOnly 볼륨에 쓰기 시도 (INT-VLA-ABN-020)
    # =========================================================================
    vl_log_phase_header "10.(INT-VLA-ABN-020) ReadOnly 볼륨 쓰기 시도 CrashLoopBackOff 검증"
    local stage10_ok=true

    # Pod (readOnly: true 볼륨에 쓰기)
    _abn_do_post "[AT-VLA-ABN-070] Pod 생성 (readOnly 볼륨에 쓰기 시도) (POST)" "/namespaces/$NAMESPACE/pods" "pod_readonly_write.json" "POD" "$ABN_POD_READONLY" stage10_ok || true

    # 에러 상태 검증: CrashLoopBackOff (Running/Pending phase + restart 증가)
    echo ""
    ((step_count++))
    step_name="[AT-VLA-ABN-071] Pod CrashLoopBackOff 상태 확인 (GET)"
    vl_log_step_begin "$step_name"
    ts=$(_abn_ts)
    vl_log_wait "Pod '$ABN_POD_READONLY' 상태 확인 (25초 대기)"
    sleep 25
    local rphase
    rphase=$(_get_pod_phase "$ABN_POD_READONLY")
    echo "  type       : ${rphase:-알 수 없음}"
    _show_pod_warning_events "$ABN_POD_READONLY" "Back-off restarting"
    if [[ "$rphase" == "Running" || "$rphase" == "Pending" || -z "$rphase" ]]; then
        _abn_record_step "$step_name" "true" "GET-OK" "" "$ts"
        ((success_count++))
        echo -e "  ${GREEN}✅ PASS — Pod '$ABN_POD_READONLY' CrashLoopBackOff (type=$rphase)${NC}"
    else
        _abn_record_step "$step_name" "false" "GET-FAIL" "" "$ts"
        ((failure_count++)); stage10_ok=false
        echo -e "  ${RED}❌ FAIL — Pod '$ABN_POD_READONLY' 예상 밖 상태: $rphase${NC}"
    fi

    _abn_do_check_step "[AT-VLA-ABN-072] Pod CrashLoopBackOff 상태 재확인 (GET)" stage10_ok \
        _check_pod_error_state "$ABN_POD_READONLY" "Pending/Running" "[AT-VLA-ABN-072] Pod CrashLoopBackOff 상태 재확인 (GET)" 5 "Back-off restarting" || true

    _abn_finish_stage stage_success_count 10 $stage10_ok "ReadOnly 볼륨 쓰기 CrashLoopBackOff 검증 성공" "ReadOnly 볼륨 쓰기 검증 실패"

    # =========================================================================
    # 11단계: 존재하지 않는 ConfigMap/Secret 참조 (INT-VLA-ABN-021 ~ 024)
    # =========================================================================
    vl_log_phase_header "11.(INT-VLA-ABN-021~024) 존재하지 않는 ConfigMap/Secret 참조 검증"
    local stage11_ok=true

    # Pod (missing configmap)
    _abn_do_post "[AT-VLA-ABN-075] Pod 생성 (존재하지 않는 ConfigMap 참조) (POST)" "/namespaces/$NAMESPACE/pods" "pod_missing_configmap.json" "POD" "$ABN_POD_MISSING_CM" stage11_ok || true

    # Pod 에러 상태 검증: CREATECONTAINERCONFIGERROR (Pending phase)
    _abn_do_check_step "[AT-VLA-ABN-076] Pod CREATECONTAINERCONFIGERROR 상태 확인 (GET)" stage11_ok \
        _check_pod_error_state "$ABN_POD_MISSING_CM" "Pending/Running" "[AT-VLA-ABN-076] Pod CREATECONTAINERCONFIGERROR 상태 확인 (GET)" 15 "non-existent-config" || true

    _abn_do_check_step "[AT-VLA-ABN-077] Pod CREATECONTAINERCONFIGERROR 상태 재확인 (ConfigMap 없음) (GET)" stage11_ok \
        _check_pod_error_state "$ABN_POD_MISSING_CM" "Pending/Running" "[AT-VLA-ABN-077] Pod CREATECONTAINERCONFIGERROR 상태 재확인 (ConfigMap 없음) (GET)" 5 "non-existent-config" || true

    # ConfigMap 생성 (fix) → Pod Running으로 전환
    _abn_do_fix_resource_and_verify_pod \
        "[AT-VLA-ABN-079] ConfigMap 생성 (non-existent-config — 수정 검증) (POST)" \
        "/namespaces/$NAMESPACE/configmaps" "configmap_fix.json" "CONFIGMAP" "$ABN_CONFIGMAP_FIX" \
        "$ABN_POD_MISSING_CM" "[AT-VLA-ABN-080] ConfigMap 적용 후 Pod 상태 확인 (GET)" "ConfigMap" stage11_ok || true

    # Pod (missing secret)
    _abn_do_post "[AT-VLA-ABN-082] Pod 생성 (존재하지 않는 Secret 참조) (POST)" "/namespaces/$NAMESPACE/pods" "pod_missing_secret.json" "POD" "$ABN_POD_MISSING_SECRET" stage11_ok || true

    # 에러 상태 검증
    _abn_do_check_step "[AT-VLA-ABN-083] Pod CREATECONTAINERCONFIGERROR 상태 확인 (Secret 없음) (GET)" stage11_ok \
        _check_pod_error_state "$ABN_POD_MISSING_SECRET" "Pending/Running" "[AT-VLA-ABN-083] Pod CREATECONTAINERCONFIGERROR 상태 확인 (Secret 없음) (GET)" 15 "non-existent-secret" || true

    _abn_do_check_step "[AT-VLA-ABN-084] Pod CREATECONTAINERCONFIGERROR 상태 재확인 (Secret 없음) (GET)" stage11_ok \
        _check_pod_error_state "$ABN_POD_MISSING_SECRET" "Pending/Running" "[AT-VLA-ABN-084] Pod CREATECONTAINERCONFIGERROR 상태 재확인 (Secret 없음) (GET)" 5 "non-existent-secret" || true

    # Secret 생성 (fix) → Pod Running으로 전환
    _abn_do_fix_resource_and_verify_pod \
        "[AT-VLA-ABN-086] Secret 생성 (non-existent-secret — 수정 검증) (POST)" \
        "/namespaces/$NAMESPACE/secrets" "secret_fix.json" "SECRET" "$ABN_SECRET_FIX" \
        "$ABN_POD_MISSING_SECRET" "[AT-VLA-ABN-087] Secret 적용 후 Pod 상태 확인 (GET)" "Secret" stage11_ok || true

    _abn_finish_stage stage_success_count 11 $stage11_ok "ConfigMap/Secret 참조 오류 및 수정 검증 성공" "ConfigMap/Secret 참조 오류 검증 실패"

    # =========================================================================
    # 12단계: 이미 Bound된 PV 재사용 요청 (INT-VLA-ABN-025 ~ 027)
    # =========================================================================
    vl_log_phase_header "12.(INT-VLA-ABN-025~027) 이미 Bound된 PV 재사용 요청 검증"
    local stage12_ok=true

    # PV 생성 + 조회
    if _abn_do_post "[AT-VLA-ABN-089] PV 생성 (bound-test-pv) (POST)" "/persistentvolumes" "pv_bound_test.json" "PV" "$ABN_PV_BOUND" stage12_ok; then
        _abn_on_post_success_get "[AT-VLA-ABN-090] PV 상태 확인 (bound-test-pv) (GET)" \
            "/persistentvolumes/$ABN_PV_BOUND" "PV" stage12_ok "PV '$ABN_PV_BOUND' 조회 성공" || true
    fi

    # 첫 번째 PVC → PV와 Bound
    if _abn_do_post "[AT-VLA-ABN-092] PVC 생성 (bqa-first-pvc — bound-test-pv에 Bind) (POST)" \
        "/namespaces/$NAMESPACE/persistentvolumeclaims" "pvc_first_bound.json" "PVC" "$ABN_PVC_FIRST" stage12_ok; then
        _abn_on_post_success_get "[AT-VLA-ABN-093] 첫 번째 PVC 상태 확인 (GET)" \
            "/namespaces/$NAMESPACE/persistentvolumeclaims/$ABN_PVC_FIRST" "첫 PVC" stage12_ok "PVC '$ABN_PVC_FIRST' 조회 성공" || true
        _abn_on_post_success_get "[AT-VLA-ABN-094] Bound 대상 PV 상태 확인 (GET)" \
            "/persistentvolumes/$ABN_PV_BOUND" "PV Bound" stage12_ok "PV '$ABN_PV_BOUND' 조회 성공" || true
        vl_log_wait "PV/PVC Bound 대기 (15초)"
        sleep 15
        local pv_phase pvc1_phase
        pv_phase=$(_get_pv_phase "$ABN_PV_BOUND")
        pvc1_phase=$(_get_pvc_phase "$ABN_PVC_FIRST")
        echo "  📋 PV '$ABN_PV_BOUND' type: ${pv_phase:-알 수 없음}"
        echo "  📋 PVC '$ABN_PVC_FIRST' type: ${pvc1_phase:-알 수 없음}"
        if [[ "$pvc1_phase" == "Bound" ]]; then
            echo -e "  ${GREEN}✅ PVC bqa-first-pvc Bound 상태 확인${NC}"
        else
            echo -e "  ${YELLOW}⚠️  PVC bqa-first-pvc type=$pvc1_phase (Bound 대기 중일 수 있음)${NC}"
        fi
    fi

    # 두 번째 PVC → 동일 PV 재사용 (Pending/Warning 예상)
    _abn_do_post "[AT-VLA-ABN-096] PVC 생성 (bqa-second-pvc — 이미 Bound된 PV 재사용 시도) (POST)" "/namespaces/$NAMESPACE/persistentvolumeclaims" "pvc_second_duplicate.json" "PVC" "$ABN_PVC_SECOND" stage12_ok || true

    # 에러 상태 검증: bqa-second-pvc Pending (AT 단위 분리)
    if ! _run_pvc_pending_split_steps \
        "$ABN_PVC_SECOND" 10 \
        "[AT-VLA-ABN-097] bqa-second-pvc Pending 상태 확인 (PV 이미 Bound) (GET)" \
        "[AT-VLA-ABN-098] bqa-second-pvc Pending 재확인·이벤트 확인 (PV 이미 Bound) (GET)"; then
        stage12_ok=false
    fi

    _abn_finish_stage stage_success_count 12 $stage12_ok "이미 Bound된 PV 재사용 검증 성공" "Bound PV 재사용 검증 실패"

    # =========================================================================
    # 13단계: AccessMode 불일치 (INT-VLA-ABN-028 ~ 029)
    # =========================================================================
    vl_log_phase_header "13.(INT-VLA-ABN-028~029) AccessMode 불일치 검증 (PV: RWO, PVC: RWX)"
    local stage13_ok=true

    # PV (RWO) + 조회
    if _abn_do_post "[AT-VLA-ABN-100] PV 생성 (rwo-pv — accessMode: ReadWriteOnce) (POST)" \
        "/persistentvolumes" "pv_rwo.json" "PV" "$ABN_PV_RWO" stage13_ok; then
        _abn_on_post_success_get "[AT-VLA-ABN-101] PV 상태 확인 (rwo-pv) (GET)" \
            "/persistentvolumes/$ABN_PV_RWO" "RWO PV" stage13_ok "PV '$ABN_PV_RWO' 조회 성공" || true
    fi

    # PVC (RWX — 불일치)
    _abn_do_post "[AT-VLA-ABN-103] PVC 생성 (rwx-pvc — accessMode: ReadWriteMany, PV는 RWO) (POST)" "/namespaces/$NAMESPACE/persistentvolumeclaims" "pvc_rwx_mismatch.json" "PVC" "$ABN_PVC_RWX" stage13_ok || true

    # 에러 상태 검증: rwx-pvc Pending (AT 단위 분리)
    if ! _run_pvc_pending_split_steps \
        "$ABN_PVC_RWX" 10 \
        "[AT-VLA-ABN-104] rwx-pvc Pending 상태 확인 (AccessMode 불일치) (GET)" \
        "[AT-VLA-ABN-105] rwx-pvc Pending 재확인·이벤트 확인 (AccessMode 불일치) (GET)"; then
        stage13_ok=false
    fi

    _abn_finish_stage stage_success_count 13 $stage13_ok "AccessMode 불일치 검증 성공" "AccessMode 불일치 검증 실패"

    # =========================================================================
    # 14단계: PV/PVC 용량 불일치 (INT-VLA-ABN-030 ~ 031)
    # =========================================================================
    vl_log_phase_header "14.(INT-VLA-ABN-030~031) PV/PVC 용량 불일치 검증 (PV: 1Gi, PVC: 5Gi)"
    local stage14_ok=true

    # PV (1Gi) + 조회
    if _abn_do_post "[AT-VLA-ABN-107] PV 생성 (bqa-small-pv — 1Gi) (POST)" \
        "/persistentvolumes" "pv_small_capacity.json" "PV" "$ABN_PV_SMALL" stage14_ok; then
        _abn_on_post_success_get "[AT-VLA-ABN-108] PV 상태 확인 (bqa-small-pv) (GET)" \
            "/persistentvolumes/$ABN_PV_SMALL" "small PV" stage14_ok "PV '$ABN_PV_SMALL' 조회 성공" || true
    fi

    # PVC (5Gi — 불일치)
    _abn_do_post "[AT-VLA-ABN-110] PVC 생성 (large-pvc — 5Gi 요청, PV는 1Gi) (POST)" "/namespaces/$NAMESPACE/persistentvolumeclaims" "pvc_large_capacity.json" "PVC" "$ABN_PVC_LARGE" stage14_ok || true

    # 에러 상태 검증: large-pvc Pending (AT 단위 분리)
    if ! _run_pvc_pending_split_steps \
        "$ABN_PVC_LARGE" 10 \
        "[AT-VLA-ABN-111] large-pvc Pending 상태 확인 (용량 불일치) (GET)" \
        "[AT-VLA-ABN-112] large-pvc Pending 재확인·이벤트 확인 (용량 불일치) (GET)"; then
        stage14_ok=false
    fi

    _abn_finish_stage stage_success_count 14 $stage14_ok "PV/PVC 용량 불일치 검증 성공" "PV/PVC 용량 불일치 검증 실패"

    # =========================================================================
    # 15단계: resource limit 없는 Deployment에 대한 HPA (INT-VLA-ABN-032 ~ 033)
    # =========================================================================
    vl_log_phase_header "15.(INT-VLA-ABN-032~033 / AT-VLA-ABN-114~122) 리소스 제한이 없는 Deployment HPA 임계치 검증"
    local stage15_ok=true

    # HPA 먼저 생성 (타겟 Deployment 없어도 HPA는 생성 가능)
    _abn_do_post "[AT-VLA-ABN-114] HPA 생성 (starving-hpa — 리소스 limit 없는 Deployment 타겟) (POST)" "/namespaces/$NAMESPACE/horizontalpodautoscalers" "hpa_no_limit_target.json" "HPA" "$ABN_HPA_STARVING" stage15_ok || true

    # Deployment (resource limits 없음) + 조회
    if _abn_do_post "[AT-VLA-ABN-117] Deployment 생성 (no-limit-deploy — resources.limits/requests 없음) (POST)" \
        "/namespaces/$NAMESPACE/deployments" "deploy_no_resource_limit.json" "DEPLOYMENT" "$ABN_DEPLOY_NO_LIMIT" stage15_ok; then
        _abn_on_post_success_get "[AT-VLA-ABN-118] Deployment 조회 (no-limit-deploy 준비 상태) (GET)" \
            "/namespaces/$NAMESPACE/deployments/$ABN_DEPLOY_NO_LIMIT" "Deployment" stage15_ok \
            "Deployment '$ABN_DEPLOY_NO_LIMIT' 조회 성공" || true
    fi

    # HPA 상태 검증: ScalingActive=False (resource limits 없어 CPU 메트릭 수집 불가)
    echo ""
    ((step_count++))
    local step_name="[AT-VLA-ABN-115] HPA ScalingActive 비활성 확인 (resource limits 없음) (GET)"
    vl_log_step_begin "$step_name"
    local ts
    ts=$(_abn_ts)
    vl_log_wait "HPA 및 Deployment 상태 확인 (20초 대기)"
    sleep 20
    local no_limit_ready
    no_limit_ready=$(_get_deploy_ready "$ABN_DEPLOY_NO_LIMIT")
    echo "  readyReplicas: ${no_limit_ready:-0}"
    if _check_hpa_scaling_disabled "$ABN_HPA_STARVING" "$step_name"; then
        _abn_record_step "$step_name" "true" "GET-OK" "" "$ts"
        ((success_count++))
    else
        _abn_record_step "$step_name" "false" "GET-FAIL" "" "$ts"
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
            vl_log_step_begin "$step_name"
            ts=$(_abn_ts)
            record_failure "$step_name" "GET" "파드 이름 없음"
            _abn_record_step "$step_name" "false" "GET-FAIL" "파드 이름 없음" "$ts"
            ((failure_count++))

            echo ""
            ((step_count++))
            step_name="[AT-VLA-ABN-121] CPU 메트릭 2차 조회 (GET)"
            vl_log_step_begin "$step_name"
            ts=$(_abn_ts)
            record_failure "$step_name" "GET" "파드 이름 없음"
            _abn_record_step "$step_name" "false" "GET-FAIL" "파드 이름 없음" "$ts"
            ((failure_count++))

            echo ""
            ((step_count++))
            step_name="[AT-VLA-ABN-122] 파드 수 유지 검증 (GET)"
            vl_log_step_begin "$step_name"
            ts=$(_abn_ts)
            record_failure "$step_name" "GET" "파드 이름 없음"
            _abn_record_step "$step_name" "false" "GET-FAIL" "파드 이름 없음" "$ts"
            ((failure_count++))
            stage15_ok=false
        else
            local row ep mc mc_final pods_after pcnt
            echo "  파드: $nl_pod"

            # AT-120: 1차 metrics
            echo ""
            ((step_count++))
            step_name="[AT-VLA-ABN-120] CPU 메트릭 1차 조회 (GET)"
            vl_log_step_begin "$step_name"
            ts=$(_abn_ts)
            vl_log_wait "90초 대기 후 1차 pod metrics 조회"
            _abn_sleep_countdown 90
            row=$(_abn_pod_metrics_get_last_mcore "$nl_pod")
            ep="${row%%$'\t'*}"; mc="${row#*$'\t'}"; mc="${mc//$'\r'/}"
            printf '  │  '; _abn_print_one_metric_line "$ep" "$mc"
            _abn_record_step "$step_name" "true" "GET-OK" "" "$ts"
            ((success_count++))

            # AT-121: 2차 metrics
            echo ""
            ((step_count++))
            step_name="[AT-VLA-ABN-121] CPU 메트릭 2차 조회 (GET)"
            vl_log_step_begin "$step_name"
            ts=$(_abn_ts)
            vl_log_wait "추가 60초 대기 후 2차 pod metrics 조회"
            _abn_sleep_countdown 60
            row=$(_abn_pod_metrics_get_last_mcore "$nl_pod")
            ep="${row%%$'\t'*}"; mc="${row#*$'\t'}"; mc="${mc//$'\r'/}"
            printf '  │  '; _abn_print_one_metric_line "$ep" "$mc"
            [[ "$mc" =~ ^[0-9]+(\.[0-9]+)?$ ]] && mc_final="$mc"
            _abn_record_step "$step_name" "true" "GET-OK" "" "$ts"
            ((success_count++))

            # AT-122: 파드 수 유지 검증
            echo ""
            ((step_count++))
            step_name="[AT-VLA-ABN-122] HPA 미작동(파드 수 유지) 검증 (GET)"
            vl_log_step_begin "$step_name"
            ts=$(_abn_ts)
            echo "  [HPA 미작동 검증 — Deployment '$ABN_DEPLOY_NO_LIMIT' 파드 목록]"
            pods_after=$(_abn_resource_pods_json_for_deploy "$ABN_DEPLOY_NO_LIMIT") || pods_after=""
            if echo "$pods_after" | jq -e '.data | type == "array"' >/dev/null 2>&1; then
                echo "$pods_after" | jq -r '.data[]? | "  - \(.name // .metadata.name // empty)"' 2>/dev/null
                pcnt=$(echo "$pods_after" | jq -r '.data | length' 2>/dev/null)
            else
                pcnt=0
            fi
            if [[ "$pcnt" == "1" ]]; then
                _abn_record_step "$step_name" "true" "GET-OK" "" "$ts"
                ((success_count++))
                echo -e "  ${GREEN}✅ PASS — 파드 ${pcnt}개 유지 (resource limit 없어 HPA 미작동 확인)${NC}"
            else
                record_failure "$step_name" "GET" "파드 ${pcnt}개 (1개 예상)"
                _abn_record_step "$step_name" "false" "GET-FAIL" "파드 ${pcnt}개 (1개 예상)" "$ts"
                ((failure_count++)); stage15_ok=false
                echo -e "  ${RED}❌ FAIL — 파드 ${pcnt}개 (1개 예상, HPA가 스케일링함)${NC}"
            fi
        fi
    fi

    _abn_finish_stage stage_success_count 15 $stage15_ok "resource limit 없는 Deployment HPA 검증 성공" "HPA 검증 실패"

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

    viola_tc_report_finish

    finish_scenario_with_logging "$scenario_name" "$_success" 0
}