#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시간 측정 시스템
# =============================================================================

declare -A SCENARIO_TIMERS
declare -A STEP_TIMERS

# =============================================================================
# 내부: 안전한 타이머 키 생성 (prefix + 영문/언더스코어만, 최대 50자)
# =============================================================================
_timing_safe_key() {
    local prefix="$1"
    local value="$2"
    echo -n "${prefix}_$(echo "$value" | tr -cd 'a-zA-Z_' | head -c 50)"
}

# =============================================================================
# 시나리오 타이머 함수
# =============================================================================

start_scenario_timer() {
    local scenario_name="$1"
    local safe_key
    safe_key=$(_timing_safe_key "s" "$scenario_name")
    SCENARIO_TIMERS[$safe_key]=$(date +%s.%N)
}

end_scenario_timer() {
    local scenario_name="$1"
    local safe_key
    safe_key=$(_timing_safe_key "s" "$scenario_name")
    local start_time="${SCENARIO_TIMERS[$safe_key]}"

    if [[ -z "$start_time" ]]; then
        echo "0"
        return
    fi

    local end_time=$(date +%s.%N)
    local duration=$(echo "$end_time - $start_time" | bc -l 2>/dev/null || echo "0")
    echo "$duration"
}

# =============================================================================
# 단계 타이머 함수
# =============================================================================

start_step_timer() {
    local step_name="$1"
    local safe_key
    safe_key=$(_timing_safe_key "t" "$step_name")
    STEP_TIMERS[$safe_key]=$(date +%s.%N)
}

# 단계 타이머 시작 (이미 활성이면 구분선·타이머 중복 생략 — delete_begin → delete_single_resource 등)
start_step_timer_once() {
    local step_name="$1"
    local safe_key
    safe_key=$(_timing_safe_key "t" "$step_name")
    if [[ -n "${STEP_TIMERS[$safe_key]:-}" ]]; then
        return 0
    fi
    start_step_timer "$step_name"
}

end_step_timer() {
    local step_name="$1"
    local safe_key
    safe_key=$(_timing_safe_key "t" "$step_name")
    local start_time="${STEP_TIMERS[$safe_key]}"

    if [[ -z "$start_time" ]]; then
        echo "0"
        return
    fi

    local end_time=$(date +%s.%N)
    local duration=$(echo "$end_time - $start_time" | bc -l 2>/dev/null || echo "0")
    echo "$duration"
}
