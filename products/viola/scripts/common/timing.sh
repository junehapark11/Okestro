#!/bin/bash
# =============================================================================
# K8s API 자동화 - 시간 측정 시스템
# =============================================================================

# 전역 타이머 변수
declare -A TIMERS
declare -A SCENARIO_TIMERS
declare -A STEP_TIMERS

# =============================================================================
# 기본 타이머 함수
# =============================================================================

# 타이머 시작
start_timer() {
    local timer_name="$1"
    TIMERS[$timer_name]=$(date +%s.%N)
}

# 타이머 종료 및 시간 반환
end_timer() {
    local timer_name="$1"
    local start_time="${TIMERS[$timer_name]}"
    
    if [[ -z "$start_time" ]]; then
        echo "0"
        return
    fi
    
    local end_time=$(date +%s.%N)
    local duration=$(echo "$end_time - $start_time" | bc -l 2>/dev/null || echo "0")
    echo "$duration"
}

# 타이머 초기화
reset_timer() {
    local timer_name="$1"
    unset TIMERS[$timer_name]
}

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

# 시나리오 타이머 시작
start_scenario_timer() {
    local scenario_name="$1"
    local safe_key
    safe_key=$(_timing_safe_key "s" "$scenario_name")
    SCENARIO_TIMERS[$safe_key]=$(date +%s.%N)
    
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    # 로그 관련 코드 제거됨
}

# 시나리오 타이머 종료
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
    
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S.%3N')
    # 로그 관련 코드 제거됨
    
    echo "$duration"
}

# 시나리오 타이머 초기화
reset_scenario_timer() {
    local scenario_name="$1"
    local safe_key
    safe_key=$(_timing_safe_key "s" "$scenario_name")
    unset SCENARIO_TIMERS[$safe_key]
}

# =============================================================================
# 단계 타이머 함수
# =============================================================================

# 단계 타이머 시작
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

# 단계 타이머 종료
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

# 단계 타이머 초기화
reset_step_timer() {
    local step_name="$1"
    local safe_key
    safe_key=$(_timing_safe_key "t" "$step_name")
    unset STEP_TIMERS[$safe_key]
}

# =============================================================================
# 시간 포맷팅 함수
# =============================================================================

# 초를 시:분:초.밀리초 형태로 변환
format_duration() {
    local seconds="$1"
    
    if [[ -z "$seconds" || "$seconds" == "0" ]]; then
        echo "00:00:00.000"
        return
    fi
    
    # bc가 없는 경우를 대비한 fallback
    if ! command -v bc >/dev/null 2>&1; then
        echo "00:00:${seconds}.000"
        return
    fi
    
    local hours=$(echo "$seconds / 3600" | bc -l)
    local minutes=$(echo "($seconds % 3600) / 60" | bc -l)
    local secs=$(echo "$seconds % 60" | bc -l)
    
    # 정수부/소수부 분리하여 printf 오류 방지
    local hours_int=$(printf '%.0f' "$hours")
    local minutes_int=$(printf '%.0f' "$minutes")
    local secs_float=$(printf '%.3f' "$secs")
    printf "%02d:%02d:%06.3f" "$hours_int" "$minutes_int" "$secs_float"
}

# 초를 사람이 읽기 쉬운 형태로 변환
format_duration_human() {
    local seconds="$1"
    
    if [[ -z "$seconds" || "$seconds" == "0" ]]; then
        echo "0초"
        return
    fi
    
    # 소수 초를 정수 초로 반올림 처리 (bc 의 % 연산은 실수에 부적합)
    local total_seconds
    total_seconds=$(printf '%.0f' "$seconds" 2>/dev/null)
    if [[ -z "$total_seconds" ]]; then
        echo "0초"
        return
    fi
    
    local hours=$(( total_seconds / 3600 ))
    local minutes=$(( (total_seconds % 3600) / 60 ))
    local secs=$(( total_seconds % 60 ))
    
    local result=""
    if [[ $hours -gt 0 ]]; then
        result="${hours}시간 "
    fi
    if [[ $minutes -gt 0 ]]; then
        result="${result}${minutes}분 "
    fi
    # 초는 항상 표시
    result="${result}${secs}초"
    
    echo "$result"
}