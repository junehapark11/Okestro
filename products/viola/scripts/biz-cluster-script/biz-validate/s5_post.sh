#!/bin/bash
# 시나리오 5 Biz-cluster post 검증 (VPA 기반 오토스케일링)
# ids.env·TC_REPORT 경로는 biz_common_post_init_tc_report 에서만 로드

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$PROJECT_ROOT/../../lib/logger.sh" 2>/dev/null || true
source "$PROJECT_ROOT/config/env.sh" 2>/dev/null || true
SCENARIO_NAME_DISPLAY="scen5. VPA 기반 오토스케일링 검증 (post-script)"
SCENARIO_FAIL_LABEL="scen5. VPA 기반 오토스케일링 검증 Fail"

# 입력/옵션 파싱
NAMESPACE="$1"
shift || true
if [[ -z "$NAMESPACE" ]]; then
  echo "사용법: $0 <NAMESPACE> [--vpa-auto NAME] [--vpa-initial NAME] [--vpa-off NAME] [--duration SEC] [--tc-report-environment|-e \"망이름\"]"
  echo "❌ ${SCENARIO_FAIL_LABEL}"
  exit 1
fi

VPA_AUTO_ARG=""; VPA_INITIAL_ARG=""; VPA_OFF_ARG=""; DURATION=180; TC_REPORT_ENV_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --duration) DURATION="$2"; shift 2 ;;
    --vpa-auto) VPA_AUTO_ARG="$2"; shift 2 ;;
    --vpa-initial) VPA_INITIAL_ARG="$2"; shift 2 ;;
    --vpa-off) VPA_OFF_ARG="$2"; shift 2 ;;
    --tc-report-environment|-e) TC_REPORT_ENV_ARG="$2"; shift 2 ;;
    *) shift ;;
  esac
done

# TC 리포트·UI·타이머 초기화
# shellcheck source=/dev/null
source "$SCRIPT_DIR/biz-common.sh" 2>/dev/null || true
biz_common_post_init_tc_report 5
declare -F biz_common_set_run_stamp_from_tc_report_dir >/dev/null 2>&1 && biz_common_set_run_stamp_from_tc_report_dir
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/common/scenario_common.sh"

_s5p_step_count=0
_s5p_pass_count=0
_s5p_fail_count=0
_s5p_skip_count=0
step_count=0
success_count=0
failure_count=0
skip_count=0
failed_steps=()
failed_http_codes=()
failed_messages=()
SCENARIO_STARTED_AT="$(date '+%Y-%m-%d %H:%M:%S')"
start_scenario_timer "$SCENARIO_NAME_DISPLAY"

biz_common_clear_screen
echo -e "\n📥 시나리오 5 VPA 기반 오토스케일링 검증을 시작합니다.\n"
echo "🌐 실행 환경: ${TC_REPORT_ENVIRONMENT:-내부망}"
echo ""

declare -F viola_tc_report_ensure_writable_raw_tsv >/dev/null 2>&1 \
  && viola_tc_report_ensure_writable_raw_tsv scenario_5_post

# =============================================================================
# 헬퍼
# =============================================================================

_s5p_kv() {
  local label="$1" value="${2:-}"
  [[ -z "$value" || "$value" == "null" ]] && return 0
  printf '     %-*s : %s\n' 20 "$label" "$value"
}

_s5p_record_tc() {
  local at="$1" ok="$2" fail_msg="${3:-}" step_label="${4:-[$at]}"
  ((_s5p_step_count++)) || true
  step_count=$_s5p_step_count
  if [[ "$ok" == "1" ]]; then
    viola_tc_report_append_post "$at" "PASS" ""
    ((_s5p_pass_count++)) || true
    success_count=$_s5p_pass_count
  else
    viola_tc_report_append_post "$at" "FAIL" "$fail_msg"
    ((_s5p_fail_count++)) || true
    failure_count=$_s5p_fail_count
    declare -f record_failure >/dev/null 2>&1 && record_failure "$step_label" "-" "$fail_msg"
  fi
}

# 동일 FAIL 메시지·복수 AT ID 기록
_s5p_record_tc_multi() {
  local ok="$1" fail_msg="$2"; shift 2
  local at
  for at in "$@"; do
    _s5p_record_tc "$at" "$ok" "$fail_msg" "[${at}]"
  done
}

_s5p_exit() {
  local duration rc="${1:-}"
  duration=$(end_scenario_timer "$SCENARIO_NAME_DISPLAY")
  echo ""
  print_scenario_result "$SCENARIO_NAME_DISPLAY" "$duration" \
    "$_s5p_step_count" "$_s5p_pass_count" "$_s5p_fail_count" "$_s5p_skip_count"
  if [[ -n "${TC_REPORT_RAW_TSV:-}" && "${TC_REPORT_DISABLE:-0}" != "1" ]] \
    && declare -F tc_report_write_final >/dev/null 2>&1; then
    tc_report_write_final && echo "📊 TC 리포트 CSV 갱신: ${TC_REPORT_RUN_DIR:-$(dirname "$TC_REPORT_RAW_TSV")}"
  fi
  if [[ -z "$rc" ]]; then
    [[ "${_s5p_fail_count:-0}" -gt 0 ]] && rc=1 || rc=0
  fi
  exit "$rc"
}

# 조기 중단 — 공통 환경 비정상으로 모든 모드 검증이 불가능할 때만
_s5p_abort() {
  local cause="$1" action="$2"
  declare -F biz_common_ensure_ui >/dev/null 2>&1 && biz_common_ensure_ui
  echo ""
  ui_divider double
  echo "⛔ 시나리오 검증을 중단합니다."
  ui_divider double
  echo ""
  echo "   원인: ${cause}"
  echo "   조치: ${action}"
  echo ""
  echo "❌ ${SCENARIO_FAIL_LABEL}"
  echo ""
  ui_divider thick
  exit 1
}

_s5p_record_skip() {
  local at="$1" msg="${2:-선행 TC 실패로 생략}"
  ((_s5p_step_count++)) || true
  step_count=$_s5p_step_count
  viola_tc_report_append_post "$at" "SKIP" "$msg"
  ((_s5p_skip_count++)) || true
  skip_count=$_s5p_skip_count
}

# PASS/FAIL 라인 + TC 기록 (FAIL 시 return 1, 시나리오는 종료하지 않음)
_s5p_finish_tc() {
  local int_id="$1" title="$2" ok="$3" fail_msg="${4:-}"
  shift 4 || true
  local at_ids=("$@")

  if [[ "$ok" == "1" ]]; then
    printf '  ✅ PASS | %s | %s\n' "$int_id" "$title"
    echo ""
    if [[ ${#at_ids[@]} -gt 0 ]]; then
      _s5p_record_tc_multi "1" "" "${at_ids[@]}"
    fi
    return 0
  fi

  echo "  📄 실패 결과"
  _s5p_kv "message" "$fail_msg"
  echo ""
  printf '  ❌ FAIL | %s | %s\n' "$int_id" "$title"
  echo ""
  if [[ ${#at_ids[@]} -gt 0 ]]; then
    _s5p_record_tc_multi "0" "$fail_msg" "${at_ids[@]}"
  fi
  return 1
}

# 후속 TC SKIP (AT ID 없으면 콘솔만)
_s5p_skip_tc() {
  local int_id="$1" title="$2" reason="${3:-선행 TC 실패로 생략}"
  shift 3 || true
  echo "  📄 SKIP 결과"
  _s5p_kv "reason" "$reason"
  echo ""
  printf '  ⚠️ SKIP | %s | %s\n' "$int_id" "$title"
  echo ""
  local at
  for at in "$@"; do
    [[ -n "$at" ]] && _s5p_record_skip "$at" "$reason"
  done
}

# 모드 헤더: thick(blue) + 모드명(blue) + 빈줄
_s5p_mode_header() {
  local title="$1"
  declare -F biz_common_ensure_ui >/dev/null 2>&1 && biz_common_ensure_ui
  ui_divider thick --color blue
  echo -e "${BLUE}${title}${NC}"
  echo ""
}

_S5P_SKIP_REASON="선행 TC 실패로 생략"

_s5p_section() {
  local num="$1" int_id="$2" title="$3"
  ui_divider thin
  echo "📦 ${num}. (${int_id}) ${title}"
  ui_divider thin
  echo ""
}

# TC SKIP (섹션+부제+기록). sub 빈 문자열이면 부제 생략
_s5p_skip_section() {
  local num="$1" int_id="$2" title="$3" sub="$4"
  shift 4
  _s5p_section "$num" "$int_id" "$title"
  if [[ -n "$sub" ]]; then
    echo "$sub"
    echo ""
  fi
  _s5p_skip_tc "$int_id" "$title" "$_S5P_SKIP_REASON" "$@"
}

_s5p_vpa_deploy_name() {
  echo "$1" | grep -A10 '"targetRef"' | sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1
}

# stdout: "cpu mem" (실패 시 return 1)
_s5p_read_pod_requests() {
  local namespace="$1" pod="$2" pod_yaml cpu mem
  [[ -z "$pod" ]] && return 1
  pod_yaml=$(kubectl get pod "$pod" -n "$namespace" -o yaml 2>/dev/null) || return 1
  [[ -z "$pod_yaml" ]] && return 1
  cpu=$(echo "$pod_yaml" | grep 'cpu:' | awk '{print $2}' | head -n1 | tr -d '"')
  mem=$(echo "$pod_yaml" | grep 'memory:' | awk '{print $2}' | head -n1 | tr -d '"')
  echo "${cpu} ${mem}"
}

# Kubernetes Quantity → Mi (정수, 올림)
# - 512Mi / 512M → 512
# - 262144Ki / 262144k → 256
# - 536870912 (단위 없음 = bytes) → 512
convert_mem_to_mi() {
  local raw=$1
  if [[ "$raw" =~ ^[0-9]+Ki$ ]]; then
    echo "$(( (${raw%Ki} + 1023) / 1024 ))"
  elif [[ "$raw" =~ ^[0-9]+[Kk]$ ]]; then
    echo "$(( (${raw%[Kk]} + 1023) / 1024 ))"
  elif [[ "$raw" =~ ^[0-9]+Mi$ ]] || [[ "$raw" =~ ^[0-9]+[Mm]$ ]]; then
    echo "${raw%%[Mm]*}"
  elif [[ "$raw" =~ ^[0-9]+Gi$ ]] || [[ "$raw" =~ ^[0-9]+[Gg]$ ]]; then
    echo "$(( ${raw%%[Gg]*} * 1024 ))"
  elif [[ "$raw" =~ ^[0-9]+$ ]]; then
    echo "$(( (raw + 1024 * 1024 - 1) / (1024 * 1024) ))"
  else
    echo "0"
  fi
}

convert_cpu_to_m() {
  local raw=$1
  if [[ "$raw" =~ ^[0-9]+m$ ]]; then
    echo "${raw%m}"
  else
    echo "$((raw * 1000))"
  fi
}

# 메모리 표시용 (예: 262144k → 256Mi, 512Mi → 512Mi)
_s5p_fmt_mem_mi() {
  local raw="${1:-}"
  local mi
  [[ -z "$raw" || "$raw" == "null" ]] && { echo "-"; return 0; }
  mi=$(convert_mem_to_mi "$raw")
  echo "${mi}Mi"
}

# CPU 표시용 (예: 1 → 1000m, 50m → 50m)
_s5p_fmt_cpu_m() {
  local raw="${1:-}"
  [[ -z "$raw" || "$raw" == "null" ]] && { echo "-"; return 0; }
  echo "$(convert_cpu_to_m "$raw")m"
}

# VPA 정보 블록 + conditions 검사 (정상=0, False 조건 있으면 1)
# recommendation = RecommendationProvided status
_s5p_print_vpa_info() {
  local vpa_json="$1" vpa_name="$2" deployment="$3"
  local update_mode="" recommendation="-" has_error=0
  local type="" status=""

  update_mode=$(echo "$vpa_json" | sed -n 's/.*"updateMode"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)

  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ $line =~ "type" ]]; then
      type=$(echo "$line" | awk -F'"' '{print $4}' | xargs)
    elif [[ $line =~ "status" ]]; then
      status=$(echo "$line" | awk -F'"' '{print $4}' | xargs)
    elif [[ $line =~ ^[[:space:]]*[\},] ]]; then
      if [[ -n "$type" && -n "$status" ]]; then
        [[ "$type" == "RecommendationProvided" ]] && recommendation="$status"
        [[ "$status" == "False" ]] && has_error=1
      fi
      type=""; status=""
    fi
  done <<< "$(echo "$vpa_json" | grep -A25 '"conditions"')"

  echo "  📄 VPA 정보"
  _s5p_kv "vpa" "$vpa_name"
  _s5p_kv "deployment" "${deployment:--}"
  _s5p_kv "updateMode" "${update_mode:--}"
  _s5p_kv "recommendation" "$recommendation"
  echo ""
  return $has_error
}

_s5p_print_vpa_recommendation() {
  local vpa_json=$1
  local lower_cpu lower_mem target_cpu target_mem upper_cpu upper_mem

  lower_cpu=$(echo "$vpa_json" | grep -A2 '"lowerBound"' | grep '"cpu"' | awk -F'"' '{print $4}')
  lower_mem=$(echo "$vpa_json" | grep -A2 '"lowerBound"' | grep '"memory"' | awk -F'"' '{print $4}')
  target_cpu=$(echo "$vpa_json" | grep -A2 '"target"' | grep '"cpu"' | awk -F'"' '{print $4}')
  target_mem=$(echo "$vpa_json" | grep -A2 '"target"' | grep '"memory"' | awk -F'"' '{print $4}')
  upper_cpu=$(echo "$vpa_json" | grep -A2 '"upperBound"' | grep '"cpu"' | awk -F'"' '{print $4}')
  upper_mem=$(echo "$vpa_json" | grep -A2 '"upperBound"' | grep '"memory"' | awk -F'"' '{print $4}')

  if [[ -z "$lower_cpu$target_cpu$upper_cpu$lower_mem$target_mem$upper_mem" ]]; then
    return 1
  fi

  echo "  📄 VPA Recommendation"
  printf '     %-12s  %-12s  %-12s\n' "Bound" "CPU" "Memory"
  printf '     %-12s  %-12s  %-12s\n' "------------" "------------" "------------"
  printf '     %-12s  %-12s  %-12s\n' "Lower" "${lower_cpu:--}" "$(_s5p_fmt_mem_mi "$lower_mem")"
  printf '     %-12s  %-12s  %-12s\n' "Target" "${target_cpu:--}" "$(_s5p_fmt_mem_mi "$target_mem")"
  printf '     %-12s  %-12s  %-12s\n' "Upper" "${upper_cpu:--}" "$(_s5p_fmt_mem_mi "$upper_mem")"
  echo ""
  return 0
}

get_target_values() {
  local vpa_json=$1
  local cpu memory
  cpu=$(echo "$vpa_json" | grep -A2 '"target"' | grep '"cpu"' | awk -F'"' '{print $4}' | head -n1)
  memory=$(echo "$vpa_json" | grep -A2 '"target"' | grep '"memory"' | awk -F'"' '{print $4}' | head -n1)
  echo "$cpu $memory"
}

# 첫 Pod + Target → 📄 초기 상태 (표). 성공 시 _s5p_last_pod 설정. Pod 없으면 1
_s5p_print_initial_state() {
  local namespace="$1" selector="$2" target_cpu="$3" target_mem="$4"
  local pod container cpu_req mem_req reqs
  local disp_cpu_req disp_mem_req disp_cpu_tgt disp_mem_tgt

  pod=$(kubectl get pods -n "$namespace" -l "$selector" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
  if [[ -z "$pod" ]]; then
    return 1
  fi

  container=$(kubectl get pod "$pod" -n "$namespace" -o jsonpath='{.spec.containers[0].name}' 2>/dev/null)
  cpu_req=""; mem_req=""
  if reqs=$(_s5p_read_pod_requests "$namespace" "$pod"); then
    read -r cpu_req mem_req <<< "$reqs"
  fi

  disp_cpu_req="$(_s5p_fmt_cpu_m "$cpu_req")"
  disp_mem_req="$(_s5p_fmt_mem_mi "$mem_req")"
  disp_cpu_tgt="$(_s5p_fmt_cpu_m "$target_cpu")"
  disp_mem_tgt="$(_s5p_fmt_mem_mi "$target_mem")"

  echo "  📄 초기 상태"
  _s5p_kv "pod" "$pod"
  _s5p_kv "container" "${container:--}"
  echo ""
  printf '     %-12s  %-12s  %-12s\n' "Metric" "Pod Request" "VPA Target"
  printf '     %-12s  %-12s  %-12s\n' "------------" "------------" "------------"
  printf '     %-12s  %-12s  %-12s\n' "CPU" "$disp_cpu_req" "$disp_cpu_tgt"
  printf '     %-12s  %-12s  %-12s\n' "Memory" "$disp_mem_req" "$disp_mem_tgt"
  echo ""
  _s5p_last_pod="$pod"
  return 0
}

# Deployment/Pod 초기 상태 확인 → PASS/FAIL (return 0/1)
_s5p_check_initial_state() {
  local int_id="$1" title="$2" namespace="$3" selector="$4" vpa_json="$5"
  shift 5
  local at_ids=("$@")
  local rec_cpu="" rec_mem=""

  read -r rec_cpu rec_mem < <(get_target_values "$vpa_json")

  if ! _s5p_print_initial_state "$namespace" "$selector" "$rec_cpu" "$rec_mem"; then
    _s5p_finish_tc "$int_id" "$title" "0" \
      "해당 Deployment의 Pod를 확인할 수 없습니다." \
      "${at_ids[@]}"
    return 1
  fi

  if [[ -z "$rec_cpu" && -z "$rec_mem" ]]; then
    _s5p_finish_tc "$int_id" "$title" "0" \
      "Pod Recommendation(Target)을 조회할 수 없습니다. (VPA Target 비어있음)" \
      "${at_ids[@]}"
    return 1
  fi

  _s5p_finish_tc "$int_id" "$title" "1" "" "${at_ids[@]}"
  return 0
}

# Target 비교 표만 출력 (판정 없음)
_s5p_print_target_compare() {
  local cpu1="$1" mem1="$2" cpu2="$3" mem2="$4"
  local disp_cpu1 disp_cpu2 disp_mem1 disp_mem2

  disp_cpu1="$(_s5p_fmt_cpu_m "$cpu1")"
  disp_cpu2="$(_s5p_fmt_cpu_m "$cpu2")"
  disp_mem1="$(_s5p_fmt_mem_mi "$mem1")"
  disp_mem2="$(_s5p_fmt_mem_mi "$mem2")"

  echo "  📄 Target 비교"
  printf '     %-12s  %-12s  %-12s\n' "Metric" "Before" "After"
  printf '     %-12s  %-12s  %-12s\n' "------------" "------------" "------------"
  printf '     %-12s  %-12s  %-12s\n' "CPU" "$disp_cpu1" "$disp_cpu2"
  printf '     %-12s  %-12s  %-12s\n' "Memory" "$disp_mem1" "$disp_mem2"
  echo ""
}

# Target 비교 (증가/유지=0, 감소=1). 판정 라인은 호출부 finish_tc에서 출력
_s5p_compare_targets() {
  local cpu1="$1" mem1="$2" cpu2="$3" mem2="$4"
  local cpu1_m mem1_mi cpu2_m mem2_mi

  _s5p_print_target_compare "$cpu1" "$mem1" "$cpu2" "$mem2"

  cpu1_m=$(convert_cpu_to_m "${cpu1:-0}")
  mem1_mi=$(convert_mem_to_mi "${mem1:-0}")
  cpu2_m=$(convert_cpu_to_m "${cpu2:-0}")
  mem2_mi=$(convert_mem_to_mi "${mem2:-0}")

  if [[ "$cpu2_m" -ge "$cpu1_m" ]] || [[ "$mem2_mi" -ge "$mem1_mi" ]]; then
    return 0
  fi
  return 1
}

# Initial 모드 8번: 기존 Pod/Target 조회만 (Request==Target 불필요). 성공 시 _s5p_last_pod, _s5p_init_req_* 설정
_s5p_check_initial_mode_first_apply() {
  local int_id="$1" title="$2" namespace="$3" selector="$4" vpa_json="$5"
  shift 5
  local at_ids=("$@")
  local rec_cpu="" rec_mem="" reqs

  read -r rec_cpu rec_mem < <(get_target_values "$vpa_json")

  if ! _s5p_print_initial_state "$namespace" "$selector" "$rec_cpu" "$rec_mem"; then
    _s5p_finish_tc "$int_id" "$title" "0" \
      "해당 Deployment의 Pod를 확인할 수 없습니다." \
      "${at_ids[@]}"
    return 1
  fi

  _s5p_init_req_cpu=""
  _s5p_init_req_mem=""
  if reqs=$(_s5p_read_pod_requests "$namespace" "${_s5p_last_pod}"); then
    read -r _s5p_init_req_cpu _s5p_init_req_mem <<< "$reqs"
  fi

  if [[ -z "$rec_cpu" && -z "$rec_mem" ]]; then
    _s5p_finish_tc "$int_id" "$title" "0" \
      "Pod Recommendation(Target)을 조회할 수 없습니다. (VPA Target 비어있음)" \
      "${at_ids[@]}"
    return 1
  fi

  if [[ -z "${_s5p_init_req_cpu}" && -z "${_s5p_init_req_mem}" ]]; then
    _s5p_finish_tc "$int_id" "$title" "0" \
      "Pod Request를 조회할 수 없습니다." \
      "${at_ids[@]}"
    return 1
  fi

  _s5p_finish_tc "$int_id" "$title" "1" "" "${at_ids[@]}"
  return 0
}

# Target == Request 비교 표 (정상=0). Initial 신규 Pod 적용 확인용
_s5p_check_target_equals_request() {
  local target_cpu="$1" target_mem="$2" pod_name="$3" namespace="$4"
  local req_cpu="" req_mem="" reqs
  local t_cpu_m r_cpu_m t_mem_mi r_mem_mi
  local cpu_result="Mismatch" mem_result="Mismatch"
  local disp_t_cpu disp_r_cpu disp_t_mem disp_r_mem

  if reqs=$(_s5p_read_pod_requests "$namespace" "$pod_name"); then
    read -r req_cpu req_mem <<< "$reqs"
  fi

  t_cpu_m=$(convert_cpu_to_m "${target_cpu:-0}")
  r_cpu_m=$(convert_cpu_to_m "${req_cpu:-0}")
  t_mem_mi=$(convert_mem_to_mi "${target_mem:-0}")
  r_mem_mi=$(convert_mem_to_mi "${req_mem:-0}")
  [[ -n "$target_cpu" && -n "$req_cpu" && "$t_cpu_m" -eq "$r_cpu_m" ]] && cpu_result="Match"
  [[ -n "$target_mem" && -n "$req_mem" && "$t_mem_mi" -eq "$r_mem_mi" ]] && mem_result="Match"

  disp_t_cpu="$(_s5p_fmt_cpu_m "$target_cpu")"
  disp_r_cpu="$(_s5p_fmt_cpu_m "$req_cpu")"
  disp_t_mem="$(_s5p_fmt_mem_mi "$target_mem")"
  disp_r_mem="$(_s5p_fmt_mem_mi "$req_mem")"

  printf '     %-12s  %-12s  %-12s  %-12s\n' "Metric" "Target" "Request" "Result"
  printf '     %-12s  %-12s  %-12s  %-12s\n' "------------" "------------" "------------" "------------"
  printf '     %-12s  %-12s  %-12s  %-12s\n' "CPU" "$disp_t_cpu" "$disp_r_cpu" "$cpu_result"
  printf '     %-12s  %-12s  %-12s  %-12s\n' "Memory" "$disp_t_mem" "$disp_r_mem" "$mem_result"
  echo ""

  [[ "$cpu_result" == "Match" && "$mem_result" == "Match" ]]
}

# Request 유지 확인 표
# show_meta=1 → pod/phase kv, require_running=1 → phase Running 필수
_s5p_check_request_unchanged() {
  local namespace="$1" pod="$2" before_cpu="$3" before_mem="$4"
  local title="$5" show_meta="${6:-0}" require_running="${7:-0}"
  local after_cpu="" after_mem="" phase="-"
  local b_cpu_m a_cpu_m b_mem_mi a_mem_mi
  local cpu_result="Changed" mem_result="Changed"
  local disp_b_cpu disp_a_cpu disp_b_mem disp_a_mem
  local reqs

  if [[ -n "$pod" ]]; then
    if [[ "$show_meta" == "1" ]]; then
      phase=$(kubectl get pod "$pod" -n "$namespace" -o jsonpath='{.status.phase}' 2>/dev/null)
      [[ -z "$phase" ]] && phase="-"
    fi
    if reqs=$(_s5p_read_pod_requests "$namespace" "$pod"); then
      read -r after_cpu after_mem <<< "$reqs"
    fi
  fi

  b_cpu_m=$(convert_cpu_to_m "${before_cpu:-0}")
  a_cpu_m=$(convert_cpu_to_m "${after_cpu:-0}")
  b_mem_mi=$(convert_mem_to_mi "${before_mem:-0}")
  a_mem_mi=$(convert_mem_to_mi "${after_mem:-0}")
  [[ -n "$after_cpu" && "$b_cpu_m" -eq "$a_cpu_m" ]] && cpu_result="Unchanged"
  [[ -n "$after_mem" && "$b_mem_mi" -eq "$a_mem_mi" ]] && mem_result="Unchanged"

  disp_b_cpu="$(_s5p_fmt_cpu_m "$before_cpu")"
  disp_a_cpu="$(_s5p_fmt_cpu_m "$after_cpu")"
  disp_b_mem="$(_s5p_fmt_mem_mi "$before_mem")"
  disp_a_mem="$(_s5p_fmt_mem_mi "$after_mem")"

  echo "  📄 ${title}"
  if [[ "$show_meta" == "1" ]]; then
    _s5p_kv "pod" "${pod:--}"
    _s5p_kv "phase" "$phase"
    echo ""
  fi
  printf '     %-12s  %-12s  %-12s  %-12s\n' "Metric" "Before" "After" "Result"
  printf '     %-12s  %-12s  %-12s  %-12s\n' "------------" "------------" "------------" "------------"
  printf '     %-12s  %-12s  %-12s  %-12s\n' "CPU" "$disp_b_cpu" "$disp_a_cpu" "$cpu_result"
  printf '     %-12s  %-12s  %-12s  %-12s\n' "Memory" "$disp_b_mem" "$disp_a_mem" "$mem_result"
  echo ""

  if [[ "$require_running" == "1" ]]; then
    [[ "$phase" == "Running" && "$cpu_result" == "Unchanged" && "$mem_result" == "Unchanged" ]]
  else
    [[ "$cpu_result" == "Unchanged" && "$mem_result" == "Unchanged" ]]
  fi
}

# Initial 10번 호환 래퍼
_s5p_check_pod_request_unchanged() {
  _s5p_check_request_unchanged "$1" "$2" "$3" "$4" "기존 Pod Request 유지 확인" 0 0
}

# Off 16번 호환 래퍼
_s5p_check_off_new_pod_request() {
  _s5p_check_request_unchanged "$1" "$2" "$3" "$4" "신규 Pod Request 유지 확인" 1 1
}

# Target vs Request 적용 결과 표 (정상=0). Auto/Initial=적용 Match, Off=미적용 Match
_s5p_print_apply_compare() {
  local target_cpu="$1" target_mem="$2" pod_name="$3" namespace="$4" vpa_name="$5"
  local req_cpu req_mem target_cpu_m req_cpu_m target_mem_mi req_mem_mi vpa_mode
  local disp_t_cpu disp_r_cpu disp_t_mem disp_r_mem
  local cpu_result="Mismatch" mem_result="Mismatch" ok=0
  local reqs

  if ! reqs=$(_s5p_read_pod_requests "$namespace" "$pod_name"); then
    req_cpu=""; req_mem=""
  else
    read -r req_cpu req_mem <<< "$reqs"
  fi

  target_cpu_m=$(convert_cpu_to_m "${target_cpu:-0}")
  req_cpu_m=$(convert_cpu_to_m "${req_cpu:-0}")
  target_mem_mi=$(convert_mem_to_mi "${target_mem:-0}")
  req_mem_mi=$(convert_mem_to_mi "${req_mem:-0}")
  vpa_mode=$(kubectl get vpa "$vpa_name" -n "$namespace" -o jsonpath='{.spec.updatePolicy.updateMode}')

  [[ -n "$target_cpu" ]] && disp_t_cpu="$target_cpu" || disp_t_cpu="-"
  [[ -n "$req_cpu" ]] && disp_r_cpu="$req_cpu" || disp_r_cpu="-"
  disp_t_mem="$(_s5p_fmt_mem_mi "$target_mem")"
  disp_r_mem="$(_s5p_fmt_mem_mi "$req_mem")"

  if [[ "$vpa_mode" == "Off" ]]; then
    [[ "$target_cpu_m" -gt "$req_cpu_m" ]] && cpu_result="Match"
    [[ "$target_mem_mi" -gt "$req_mem_mi" ]] && mem_result="Match"
  else
    [[ "$target_cpu_m" -le "$req_cpu_m" ]] && cpu_result="Match"
    [[ "$target_mem_mi" -le "$req_mem_mi" ]] && mem_result="Match"
  fi

  printf '     %-12s  %-12s  %-12s  %-12s\n' "Metric" "Target" "Request" "Result"
  printf '     %-12s  %-12s  %-12s  %-12s\n' "------------" "------------" "------------" "------------"
  printf '     %-12s  %-12s  %-12s  %-12s\n' "CPU" "$disp_t_cpu" "$disp_r_cpu" "$cpu_result"
  printf '     %-12s  %-12s  %-12s  %-12s\n' "Memory" "$disp_t_mem" "$disp_r_mem" "$mem_result"
  echo ""

  [[ "$cpu_result" == "Match" && "$mem_result" == "Match" ]] && ok=1
  [[ "$ok" -eq 1 ]]
}

# Pod 삭제 후 재생성 + 적용 결과 (0=성공, 1=적용 실패, 2=신규 Pod 없음)
_s5p_recreate_pod_and_check() {
  local old_pod="$1" namespace="$2" selector="$3" vpa_name="$4"
  local target_cpu="$5" target_mem="$6" wait_sec="${7:-40}"
  local new_pod phase

  echo "  📄 기존 Pod 삭제"
  _s5p_kv "pod" "$old_pod"
  echo ""
  kubectl delete pod "$old_pod" -n "$namespace" >/dev/null 2>&1 || true

  printf '  ⏳ 신규 Pod 생성 대기 중... (%s초)\n' "$wait_sec"
  echo ""
  sleep "$wait_sec"

  new_pod=$(kubectl get pods -n "$namespace" -l "$selector" \
    --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}' 2>/dev/null)
  if [[ -z "$new_pod" ]]; then
    return 2
  fi
  phase=$(kubectl get pod "$new_pod" -n "$namespace" -o jsonpath='{.status.phase}' 2>/dev/null)

  echo "  📄 신규 Pod 적용 결과"
  _s5p_kv "pod" "$new_pod"
  _s5p_kv "phase" "${phase:--}"
  echo ""
  _s5p_last_pod="$new_pod"

  _s5p_print_apply_compare "$target_cpu" "$target_mem" "$new_pod" "$namespace" "$vpa_name"
}

_s5p_start_stress() {
  local namespace=$1 pod=$2 duration=${3:-$DURATION}
  local cpu_workers=4 vm_instances=1 vm_bytes="600M" interval=10 metric_delay=10
  local cmd="stress-ng --cpu $cpu_workers --vm $vm_instances --vm-bytes $vm_bytes --timeout $duration"
  local ps_out stress_status="Not Running"

  echo "  📄 부하 테스트 정보"
  _s5p_kv "pod" "$pod"
  _s5p_kv "duration" "${duration}s"
  _s5p_kv "command" "$cmd"
  echo ""

   kubectl exec -n "$namespace" "$pod" -- sh -c \
    "nohup $cmd > /dev/null 2>&1 & true"

  printf '  ⏳ 메트릭 수집 대기 중... (%s초)\n' "$metric_delay"
  echo ""
  sleep "$metric_delay"

  ps_out=$(kubectl exec -n "$namespace" "$pod" -- ps -ef 2>/dev/null || true)
  echo "$ps_out" | grep -q '[s]tress-ng' && stress_status="Running"

  echo "  📄 부하 프로세스"
  _s5p_kv "status" "$stress_status"
  echo ""

  if [[ "$stress_status" != "Running" ]]; then
    return 1
  fi

  echo "  📄 실시간 리소스 모니터링 (${interval}초 간격)"
  local w_time=10 w_pod=3 w_cpu=10 w_mem=10
  (( ${#pod} > w_pod )) && w_pod=${#pod}
  printf '     %-*s  %-*s  %-*s  %-*s\n' "$w_time" "TIME" "$w_pod" "POD" "$w_cpu" "CPU" "$w_mem" "MEMORY"
  printf '     %-*s  %-*s  %-*s  %-*s\n' \
    "$w_time" "$(printf '%*s' "$w_time" '' | tr ' ' '-')" \
    "$w_pod" "$(printf '%*s' "$w_pod" '' | tr ' ' '-')" \
    "$w_cpu" "$(printf '%*s' "$w_cpu" '' | tr ' ' '-')" \
    "$w_mem" "$(printf '%*s' "$w_mem" '' | tr ' ' '-')"

  local END_TIME=$((SECONDS + duration)) NOW STATS CPU MEM
  while [[ $SECONDS -lt $END_TIME ]]; do
    NOW=$(date +%H:%M:%S)
    STATS=$(kubectl top pod "$pod" -n "$namespace" --no-headers 2>/dev/null)
    CPU="N/A"; MEM="N/A"
    if [[ -n "$STATS" ]]; then
      CPU=$(echo "$STATS" | awk '{print $2}')
      MEM=$(echo "$STATS" | awk '{print $3}')
    fi
    printf '     %-*s  %-*s  %-*s  %-*s\n' "$w_time" "$NOW" "$w_pod" "$pod" "$w_cpu" "$CPU" "$w_mem" "$MEM"
    sleep "$interval"
  done
  echo ""
  return 0
}

# Deployment Scale (0=Running 성공, 1=Scale 실패, 2=신규 Pod Running 확인 실패)
_s5p_scale_deployment() {
  local namespace=$1 deployment_name=$2 target_replicas=$3
  local selector label_key label_value new_pod pod_phase

  echo "  📄 Deployment Scale"
  _s5p_kv "deployment" "$deployment_name"
  _s5p_kv "replicas" "$target_replicas"
  echo ""

  if ! kubectl scale deployment "$deployment_name" -n "$namespace" --replicas="$target_replicas" >/dev/null 2>&1; then
    return 1
  fi

  printf '  ⏳ 새 Pod 생성 대기 중...\n'
  echo ""
  if ! kubectl rollout status deployment "$deployment_name" -n "$namespace" >/dev/null 2>&1; then
    return 1
  fi

  label_key=$(kubectl get deployment "$deployment_name" -n "$namespace" -o jsonpath='{.spec.selector.matchLabels}' 2>/dev/null | grep -o '"[^"]*"' | head -n 1 | tr -d '"')
  if [[ -z "$label_key" ]]; then
    return 2
  fi
  label_value=$(kubectl get deployment "$deployment_name" -n "$namespace" -o jsonpath="{.spec.selector.matchLabels.$label_key}" 2>/dev/null)
  selector="$label_key=$label_value"
  new_pod=$(kubectl get pods -n "$namespace" -l "$selector" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}' 2>/dev/null)
  if [[ -z "$new_pod" ]]; then
    return 2
  fi
  pod_phase=$(kubectl get pod "$new_pod" -n "$namespace" -o jsonpath='{.status.phase}' 2>/dev/null)

  echo "  📄 신규 Pod 적용 결과"
  _s5p_kv "pod" "$new_pod"
  _s5p_kv "phase" "${pod_phase:--}"
  echo ""
  _s5p_last_pod="$new_pod"

  [[ "$pod_phase" == "Running" ]] && return 0
  return 2
}

_s5p_countdown() {
  local remaining=$1
  local label="${2:-메트릭 확인 대기 중}"
  local MIN SEC _line=""
  local can_skip=0
  [[ -t 0 ]] && can_skip=1

  printf '  ⏳ %s... (최대 %d분)\n' "$label" $((remaining / 60))
  if [[ "$can_skip" -eq 1 ]]; then
    echo "     >> 확인 완료 시 Enter를 눌러 대기를 종료할 수 있습니다."
  fi

  while [[ $remaining -ge 0 ]]; do
    MIN=$((remaining / 60)); SEC=$((remaining % 60))
    printf '\r     >> 남은 시간: %02d:%02d ' "$MIN" "$SEC"
    [[ $remaining -eq 0 ]] && break

    if [[ "$can_skip" -eq 1 ]]; then
      _line=""
      if read -r -t 1 _line; then
        printf '\n\n⏩ 사용자 입력으로 대기를 종료하고 다음 단계로 진행합니다.\n'
        echo ""
        return 0
      fi
    else
      sleep 1
    fi
    ((remaining--)) || true
  done
  echo ""
  echo ""
}

# =============================================================================
# VPA 대상 결정
# =============================================================================

AUTO_NAME="${VPA_AUTO_ARG:-${VPA_AUTO_NAME:-}}"
INIT_NAME="${VPA_INITIAL_ARG:-${VPA_INITIAL_NAME:-}}"
OFF_NAME="${VPA_OFF_ARG:-${VPA_OFF_NAME:-}}"

_s5p_print_targets() {
  echo "  📄 검증 대상"
  _s5p_kv "namespace" "$NAMESPACE"
  _s5p_kv "vpaAuto" "${AUTO_NAME:--}"
  _s5p_kv "vpaInitial" "${INIT_NAME:--}"
  _s5p_kv "vpaOff" "${OFF_NAME:--}"
  [[ -n "$S5_POST_RUN_STAMP_FILTER" ]] && _s5p_kv "runStamp" "$S5_POST_RUN_STAMP_FILTER"
  echo ""
}

# kubectl 없음: 클러스터 조회 없이 알고 있는 대상만 출력 후 중단
if ! command -v kubectl >/dev/null 2>&1; then
  _s5p_print_targets
  _s5p_abort "kubectl 명령을 찾을 수 없습니다." "PATH에 kubectl이 포함되어 있는지 확인하세요."
fi

VPA_LINES=""
if [[ -z "$AUTO_NAME" || -z "$INIT_NAME" || -z "$OFF_NAME" ]]; then
  VPA_LINES=$(kubectl get vpa -n "$NAMESPACE" -o custom-columns=NAME:.metadata.name,MODE:.spec.updatePolicy.updateMode --no-headers 2>/dev/null | sed '/^$/d')
fi

if [[ -n "$S5_POST_RUN_STAMP_FILTER" && -n "$VPA_LINES" ]]; then
  [[ -z "$AUTO_NAME" ]] && AUTO_NAME=$(echo "$VPA_LINES" | awk '$2=="Auto"{print $1}' | grep -F "$S5_POST_RUN_STAMP_FILTER" | head -n1)
  [[ -z "$INIT_NAME" ]] && INIT_NAME=$(echo "$VPA_LINES" | awk '$2=="Initial"{print $1}' | grep -F "$S5_POST_RUN_STAMP_FILTER" | head -n1)
  [[ -z "$OFF_NAME" ]] && OFF_NAME=$(echo "$VPA_LINES" | awk '$2=="Off"{print $1}' | grep -F "$S5_POST_RUN_STAMP_FILTER" | head -n1)
fi

if [[ -z "$AUTO_NAME" || -z "$INIT_NAME" || -z "$OFF_NAME" ]]; then
  [[ -z "$VPA_LINES" ]] && VPA_LINES=$(kubectl get vpa -n "$NAMESPACE" -o custom-columns=NAME:.metadata.name,MODE:.spec.updatePolicy.updateMode --no-headers 2>/dev/null | sed '/^$/d')
  AUTO_NAME=${AUTO_NAME:-$(echo "$VPA_LINES" | awk '$2=="Auto"{print $1}' | head -n1)}
  INIT_NAME=${INIT_NAME:-$(echo "$VPA_LINES" | awk '$2=="Initial"{print $1}' | head -n1)}
  OFF_NAME=${OFF_NAME:-$(echo "$VPA_LINES" | awk '$2=="Off"{print $1}' | head -n1)}
fi

# 정상/VPA 미발견 공통: 확정(또는 조회 결과) 대상을 한 번만 출력
_s5p_print_targets

if [[ -z "$AUTO_NAME" || -z "$INIT_NAME" || -z "$OFF_NAME" ]]; then
  local_cause=""
  if [[ -z "$VPA_LINES" ]]; then
    local_cause="namespace 내 VPA 리소스를 확인할 수 없습니다."
  else
    missing=()
    [[ -z "$AUTO_NAME" ]] && missing+=("Auto")
    [[ -z "$INIT_NAME" ]] && missing+=("Initial")
    [[ -z "$OFF_NAME" ]] && missing+=("Off")
    local_cause="VPA 모드($(IFS=,; echo "${missing[*]}"))를 확인할 수 없습니다."
  fi
  _s5p_abort "$local_cause" "시나리오 5 Create 수행 결과와 --vpa-auto/--vpa-initial/--vpa-off 옵션을 확인하세요."
fi

# =============================================================================
# AUTO 모드
# =============================================================================

_s5p_mode_header "[AUTO] VPA Auto 모드 검증"

# -----------------------------------------------------------------------------
# 1. INT-VLA-057
# -----------------------------------------------------------------------------
_s5p_section "1" "INT-VLA-057" "Auto 모드 VPA 리소스 생성"
echo "1-1. [AT-VLA-S05-004] VPA 생성 상태 및 Recommendation 확인 (SCRIPT)"
echo ""

S05_057_TITLE="Auto 모드 VPA 리소스 생성"
S05_056_TITLE="Deployment 생성 및 Recommendation 확인"
S05_058_TITLE="검증용 부하 Pod 생성 및 테스트"
S05_063_TITLE="부하 후 VPA Recommend 값 확인"
S05_064_TITLE="Pod 삭제 후 Recommend 값 적용 확인"
S05_065_TITLE="대시보드 메트릭 모니터링"
_s5p_auto_run_mode=1
_s5p_auto_skip_rest=0

VPA_JSON_A=$(kubectl get vpa -n "$NAMESPACE" "$AUTO_NAME" -o json)
DEPLOYMENT_AUTO_NAME=$(_s5p_vpa_deploy_name "$VPA_JSON_A")

if ! _s5p_print_vpa_info "$VPA_JSON_A" "$AUTO_NAME" "$DEPLOYMENT_AUTO_NAME"; then
  _s5p_finish_tc "INT-VLA-057" "$S05_057_TITLE" "0" \
    "VPA 상태가 정상 조건을 충족하지 않습니다." \
    "AT-VLA-S05-004" "AT-VLA-S05-005"
  _s5p_auto_skip_rest=1
elif ! _s5p_print_vpa_recommendation "$VPA_JSON_A"; then
  _s5p_finish_tc "INT-VLA-057" "$S05_057_TITLE" "0" \
    "VPA Recommendation을 조회할 수 없습니다." \
    "AT-VLA-S05-004" "AT-VLA-S05-005"
  _s5p_auto_skip_rest=1
else
  _s5p_finish_tc "INT-VLA-057" "$S05_057_TITLE" "1" "" \
    "AT-VLA-S05-004" "AT-VLA-S05-005"
fi

if [[ "$_s5p_auto_skip_rest" -eq 1 ]]; then
  _s5p_auto_run_mode=0
  _s5p_skip_section "2" "INT-VLA-056" "$S05_056_TITLE" \
    "2-1. [AT-VLA-S05-001] Deployment/Pod 초기 상태 확인 (SCRIPT)" \
    "AT-VLA-S05-001" "AT-VLA-S05-002" "AT-VLA-S05-003"
  _s5p_skip_section "3" "INT-VLA-058" "$S05_058_TITLE" \
    "3-1. [AT-VLA-S05-006] stress-ng 부하 및 메트릭 모니터링 (SCRIPT)" \
    "AT-VLA-S05-006"
  _s5p_skip_section "4" "INT-VLA-063" "$S05_063_TITLE" \
    "4-1. [AT-VLA-S05-007] Target 값 비교 (SCRIPT)" \
    "AT-VLA-S05-007"
  _s5p_skip_section "5" "INT-VLA-064" "$S05_064_TITLE" \
    "5-1. [AT-VLA-S05-008] Pod 재생성 후 Target vs Request 비교 (SCRIPT)" \
    "AT-VLA-S05-008"
  _s5p_skip_section "6" "INT-VLA-065" "$S05_065_TITLE" ""
fi

if [[ "$_s5p_auto_run_mode" -eq 1 ]]; then
# -----------------------------------------------------------------------------
# 2. INT-VLA-056
# -----------------------------------------------------------------------------
_s5p_section "2" "INT-VLA-056" "$S05_056_TITLE"
echo "2-1. [AT-VLA-S05-001] Deployment/Pod 초기 상태 확인 (SCRIPT)"
echo ""

label_a="app=$DEPLOYMENT_AUTO_NAME"
_s5p_check_initial_state "INT-VLA-056" "$S05_056_TITLE" "$NAMESPACE" "$label_a" "$VPA_JSON_A" \
  "AT-VLA-S05-001" "AT-VLA-S05-002" "AT-VLA-S05-003"
POD1="${_s5p_last_pod}"

# -----------------------------------------------------------------------------
# 안내 + 3. INT-VLA-058
# -----------------------------------------------------------------------------
ui_divider thin
echo "ℹ️ 테스트 수행 안내"
ui_divider thin
echo ""
echo -e "${YELLOW}  ⚠️ 부하 테스트가 진행되는 동안 VIOLA 포털에서 아래 TC를 확인해주세요.${NC}"
echo ""
echo "     1. (INT-VLA-059) Pod 상세 탭에서 메트릭 확인"
echo "     2. (INT-VLA-060) 대시보드에서 메트릭 모니터링"
echo "     3. (INT-VLA-061) Namespace 대시보드에서 메트릭 모니터링"
echo "     4. (INT-VLA-062) 이벤트 모니터링 확인"
echo ""

_s5p_section "3" "INT-VLA-058" "$S05_058_TITLE"
echo "3-1. [AT-VLA-S05-006] stress-ng 부하 및 메트릭 모니터링 (SCRIPT)"
echo ""

_s5p_auto_run_after_stress=1

if ! _s5p_start_stress "$NAMESPACE" "$POD1" "$DURATION"; then
  _s5p_finish_tc "INT-VLA-058" "$S05_058_TITLE" "0" \
    "stress-ng 프로세스를 확인할 수 없습니다." \
    "AT-VLA-S05-006"
  _s5p_auto_run_after_stress=0
  _s5p_skip_section "4" "INT-VLA-063" "$S05_063_TITLE" \
    "4-1. [AT-VLA-S05-007] Target 값 비교 (SCRIPT)" \
    "AT-VLA-S05-007"
  _s5p_skip_section "5" "INT-VLA-064" "$S05_064_TITLE" \
    "5-1. [AT-VLA-S05-008] Pod 재생성 후 Target vs Request 비교 (SCRIPT)" \
    "AT-VLA-S05-008"
  _s5p_skip_section "6" "INT-VLA-065" "$S05_065_TITLE" ""
else
  _s5p_finish_tc "INT-VLA-058" "$S05_058_TITLE" "1" "" "AT-VLA-S05-006"
fi

if [[ "$_s5p_auto_run_after_stress" -eq 1 ]]; then
  # -----------------------------------------------------------------------------
  # 4. INT-VLA-063
  # -----------------------------------------------------------------------------
  _s5p_section "4" "INT-VLA-063" "$S05_063_TITLE"
  echo "4-1. [AT-VLA-S05-007] Target 값 비교 (SCRIPT)"
  echo ""

  VPA_JSON_A_RETEST=$(kubectl get vpa -n "$NAMESPACE" "$AUTO_NAME" -o json)
  if ! _s5p_print_vpa_recommendation "$VPA_JSON_A_RETEST"; then
    _s5p_finish_tc "INT-VLA-063" "$S05_063_TITLE" "0" \
      "VPA Recommendation을 재조회할 수 없습니다." \
      "AT-VLA-S05-007"
  fi

  read -r cpu_before mem_before < <(get_target_values "$VPA_JSON_A")
  read -r cpu_after mem_after < <(get_target_values "$VPA_JSON_A_RETEST")
  if _s5p_compare_targets "$cpu_before" "$mem_before" "$cpu_after" "$mem_after"; then
    _s5p_finish_tc "INT-VLA-063" "$S05_063_TITLE" "1" "" "AT-VLA-S05-007"
  else
    _s5p_finish_tc "INT-VLA-063" "$S05_063_TITLE" "0" \
      "부하 후 VPA Target 값이 감소했습니다." \
      "AT-VLA-S05-007"
  fi

  # -----------------------------------------------------------------------------
  # 5. INT-VLA-064
  # -----------------------------------------------------------------------------
  _s5p_section "5" "INT-VLA-064" "$S05_064_TITLE"
  echo "5-1. [AT-VLA-S05-008] Pod 재생성 후 Target vs Request 비교 (SCRIPT)"
  echo ""

  _s5p_recreate_pod_and_check "$POD1" "$NAMESPACE" "$label_a" "$AUTO_NAME" \
    "$cpu_after" "$mem_after" 40
  _s5p_rc=$?
  if [[ "$_s5p_rc" -eq 2 ]]; then
    _s5p_finish_tc "INT-VLA-064" "$S05_064_TITLE" "0" \
      "새로 생성된 Pod를 확인할 수 없습니다." \
      "AT-VLA-S05-008"
  elif [[ "$_s5p_rc" -ne 0 ]]; then
    _s5p_finish_tc "INT-VLA-064" "$S05_064_TITLE" "0" \
      "Auto 모드에서 VPA Recommend 값이 Pod Request에 적용되지 않았습니다." \
      "AT-VLA-S05-008"
  else
    _s5p_finish_tc "INT-VLA-064" "$S05_064_TITLE" "1" "" "AT-VLA-S05-008"
  fi

  # -----------------------------------------------------------------------------
  # 6. INT-VLA-065 (UI 확인 대기)
  # -----------------------------------------------------------------------------
  _s5p_section "6" "INT-VLA-065" "$S05_065_TITLE"
  echo -e "${YELLOW}  ⚠️ 대기하는 동안 VIOLA 포털에서 메트릭 변화를 모니터링해주세요.${NC}"
  echo -e "${YELLOW}     확인 포인트: CPU/Memory 사용량 그래프 및 부하에 따른 변화${NC}"
  echo ""
  _s5p_countdown 300 "메트릭 확인 대기 중"
fi
fi

# =============================================================================
# INITIAL 모드
# =============================================================================

_s5p_mode_header "[INITIAL] VPA Initial 모드 검증"

# -----------------------------------------------------------------------------
# 7. INT-VLA-066
# -----------------------------------------------------------------------------
_s5p_section "7" "INT-VLA-066" "Initial 모드 VPA 리소스 생성"
echo "7-1. [AT-VLA-S05-009] VPA 생성 상태 및 Recommendation 확인 (SCRIPT)"
echo ""

S05_066_TITLE="Initial 모드 VPA 리소스 생성"
S05_067_TITLE="Deployment 생성 및 Recommendation 확인"
S05_068_TITLE="검증용 부하 Pod 생성 및 테스트"
S05_069_TITLE="부하 후 VPA Recommend 값 확인"
S05_070_TITLE="신규 Pod Recommend 값 적용 확인"
_s5p_initial_run_mode=1
_s5p_initial_skip_rest=0

VPA_JSON_B=$(kubectl get vpa -n "$NAMESPACE" "$INIT_NAME" -o json)
DEPLOYMENT_INITIAL_NAME=$(_s5p_vpa_deploy_name "$VPA_JSON_B")

if ! _s5p_print_vpa_info "$VPA_JSON_B" "$INIT_NAME" "$DEPLOYMENT_INITIAL_NAME"; then
  _s5p_finish_tc "INT-VLA-066" "$S05_066_TITLE" "0" \
    "VPA 상태가 정상 조건을 충족하지 않습니다." \
    "AT-VLA-S05-009" "AT-VLA-S05-010"
  _s5p_initial_skip_rest=1
elif ! _s5p_print_vpa_recommendation "$VPA_JSON_B"; then
  _s5p_finish_tc "INT-VLA-066" "$S05_066_TITLE" "0" \
    "VPA Recommendation을 조회할 수 없습니다." \
    "AT-VLA-S05-009" "AT-VLA-S05-010"
  _s5p_initial_skip_rest=1
else
  _s5p_finish_tc "INT-VLA-066" "$S05_066_TITLE" "1" "" \
    "AT-VLA-S05-009" "AT-VLA-S05-010"
fi

if [[ "$_s5p_initial_skip_rest" -eq 1 ]]; then
  _s5p_initial_run_mode=0
  _s5p_skip_section "8" "INT-VLA-067" "$S05_067_TITLE" \
    "8-1. [AT-VLA-S05-011] Deployment/Pod 초기 상태 확인 (SCRIPT)" \
    "AT-VLA-S05-011" "AT-VLA-S05-012" "AT-VLA-S05-013"
  _s5p_skip_section "9" "INT-VLA-068" "$S05_068_TITLE" \
    "9-1. [AT-VLA-S05-014] stress-ng 부하 및 메트릭 모니터링 (SCRIPT)" \
    "AT-VLA-S05-014"
  _s5p_skip_section "10" "INT-VLA-069" "$S05_069_TITLE" \
    "10-1. [AT-VLA-S05-015] Target 값 비교 (SCRIPT)" \
    "AT-VLA-S05-015"
  _s5p_skip_section "11" "INT-VLA-070" "$S05_070_TITLE" \
    "11-1. [AT-VLA-S05-016] Scale 후 Target vs Request 비교 (SCRIPT)" \
    "AT-VLA-S05-016"
fi

if [[ "$_s5p_initial_run_mode" -eq 1 ]]; then
# -----------------------------------------------------------------------------
# 8. INT-VLA-067
# -----------------------------------------------------------------------------
_s5p_section "8" "INT-VLA-067" "$S05_067_TITLE"
echo "8-1. [AT-VLA-S05-011] Deployment/Pod 초기 상태 확인 (SCRIPT)"
echo ""

label_b="app=$DEPLOYMENT_INITIAL_NAME"
_s5p_initial_run_after_pod=1
if ! _s5p_check_initial_mode_first_apply "INT-VLA-067" "$S05_067_TITLE" "$NAMESPACE" "$label_b" "$VPA_JSON_B" \
  "AT-VLA-S05-011" "AT-VLA-S05-012" "AT-VLA-S05-013"; then
  # Pod 자체가 없으면 stress 대상 없음 → 9~11 SKIP 후 OFF로 진행
  if [[ -z "${_s5p_last_pod:-}" ]]; then
    _s5p_initial_run_after_pod=0
    _s5p_skip_section "9" "INT-VLA-068" "$S05_068_TITLE" \
      "9-1. [AT-VLA-S05-014] stress-ng 부하 및 메트릭 모니터링 (SCRIPT)" \
      "AT-VLA-S05-014"
    _s5p_skip_section "10" "INT-VLA-069" "$S05_069_TITLE" \
      "10-1. [AT-VLA-S05-015] Target 값 비교 (SCRIPT)" \
      "AT-VLA-S05-015"
    _s5p_skip_section "11" "INT-VLA-070" "$S05_070_TITLE" \
      "11-1. [AT-VLA-S05-016] Scale 후 Target vs Request 비교 (SCRIPT)" \
      "AT-VLA-S05-016"
  fi
fi
POD2="${_s5p_last_pod}"

if [[ "$_s5p_initial_run_after_pod" -eq 1 ]]; then
# -----------------------------------------------------------------------------
# 9. INT-VLA-068
# -----------------------------------------------------------------------------
_s5p_section "9" "INT-VLA-068" "$S05_068_TITLE"
echo "9-1. [AT-VLA-S05-014] stress-ng 부하 및 메트릭 모니터링 (SCRIPT)"
echo ""

_s5p_initial_run_after_stress=1

if ! _s5p_start_stress "$NAMESPACE" "$POD2" "$DURATION"; then
  _s5p_finish_tc "INT-VLA-068" "$S05_068_TITLE" "0" \
    "stress-ng 프로세스를 확인할 수 없습니다." \
    "AT-VLA-S05-014"
  _s5p_initial_run_after_stress=0
  _s5p_skip_section "10" "INT-VLA-069" "$S05_069_TITLE" \
    "10-1. [AT-VLA-S05-015] Target 값 비교 (SCRIPT)" \
    "AT-VLA-S05-015"
  _s5p_skip_section "11" "INT-VLA-070" "$S05_070_TITLE" \
    "11-1. [AT-VLA-S05-016] Scale 후 Target vs Request 비교 (SCRIPT)" \
    "AT-VLA-S05-016"
else
  _s5p_finish_tc "INT-VLA-068" "$S05_068_TITLE" "1" "" "AT-VLA-S05-014"
fi

if [[ "$_s5p_initial_run_after_stress" -eq 1 ]]; then
  # -----------------------------------------------------------------------------
  # 10. INT-VLA-069
  # -----------------------------------------------------------------------------
  _s5p_section "10" "INT-VLA-069" "$S05_069_TITLE"
  echo "10-1. [AT-VLA-S05-015] Target 값 비교 (SCRIPT)"
echo ""

  VPA_JSON_B_RETEST=$(kubectl get vpa -n "$NAMESPACE" "$INIT_NAME" -o json)
  if ! _s5p_print_vpa_recommendation "$VPA_JSON_B_RETEST"; then
    _s5p_finish_tc "INT-VLA-069" "$S05_069_TITLE" "0" \
      "VPA Recommendation을 재조회할 수 없습니다." \
      "AT-VLA-S05-015"
    _s5p_skip_section "11" "INT-VLA-070" "$S05_070_TITLE" \
      "11-1. [AT-VLA-S05-016] Scale 후 Target vs Request 비교 (SCRIPT)" \
      "AT-VLA-S05-016"
  else
    read -r cpu_before mem_before < <(get_target_values "$VPA_JSON_B")
    read -r cpu_after mem_after < <(get_target_values "$VPA_JSON_B_RETEST")
    _s5p_print_target_compare "$cpu_before" "$mem_before" "$cpu_after" "$mem_after"

    if _s5p_check_pod_request_unchanged "$NAMESPACE" "$POD2" \
      "${_s5p_init_req_cpu:-}" "${_s5p_init_req_mem:-}"; then
      _s5p_finish_tc "INT-VLA-069" "$S05_069_TITLE" "1" "" "AT-VLA-S05-015"
    else
      _s5p_finish_tc "INT-VLA-069" "$S05_069_TITLE" "0" \
        "부하 후 기존 Pod의 Request가 변경되었습니다." \
        "AT-VLA-S05-015"
    fi

    # -----------------------------------------------------------------------------
    # 11. INT-VLA-070
    # -----------------------------------------------------------------------------
    _s5p_section "11" "INT-VLA-070" "$S05_070_TITLE"
    echo "11-1. [AT-VLA-S05-016] Scale 후 Target vs Request 비교 (SCRIPT)"
    echo ""

    _s5p_scale_deployment "$NAMESPACE" "$DEPLOYMENT_INITIAL_NAME" 2
    _s5p_rc=$?
    if [[ "$_s5p_rc" -eq 1 ]]; then
      _s5p_finish_tc "INT-VLA-070" "$S05_070_TITLE" "0" \
        "Deployment Scale에 실패했습니다." \
        "AT-VLA-S05-016"
    elif [[ "$_s5p_rc" -eq 2 ]]; then
      _s5p_finish_tc "INT-VLA-070" "$S05_070_TITLE" "0" \
        "신규 Pod의 Running 상태를 확인할 수 없습니다." \
        "AT-VLA-S05-016"
    else
      sleep 20

      NEW_POD_B="${_s5p_last_pod:-}"
      [[ -z "$NEW_POD_B" ]] && NEW_POD_B=$(kubectl get pods -n "$NAMESPACE" -l "$label_b" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}')
      if [[ -z "$NEW_POD_B" ]]; then
        _s5p_finish_tc "INT-VLA-070" "$S05_070_TITLE" "0" \
          "새로 생성된 Pod를 확인할 수 없습니다." \
          "AT-VLA-S05-016"
      elif _s5p_check_target_equals_request "$cpu_after" "$mem_after" "$NEW_POD_B" "$NAMESPACE"; then
        _s5p_finish_tc "INT-VLA-070" "$S05_070_TITLE" "1" "" "AT-VLA-S05-016"
      else
        _s5p_finish_tc "INT-VLA-070" "$S05_070_TITLE" "0" \
          "Initial 모드에서 VPA Recommend 값이 Pod Request에 적용되지 않았습니다." \
          "AT-VLA-S05-016"
      fi
    fi
  fi
fi
fi
fi

# =============================================================================
# OFF 모드
# =============================================================================

_s5p_mode_header "[OFF] VPA Off 모드 검증"

# -----------------------------------------------------------------------------
# 12. INT-VLA-071
# -----------------------------------------------------------------------------
_s5p_section "12" "INT-VLA-071" "Off 모드 VPA 리소스 생성"
echo "12-1. [AT-VLA-S05-017] VPA 생성 상태 및 Recommendation 확인 (SCRIPT)"
echo ""

S05_071_TITLE="Off 모드 VPA 리소스 생성"
S05_072_TITLE="Deployment 생성 및 Recommendation 확인"
S05_073_TITLE="검증용 부하 Pod 생성 및 테스트"
S05_074_TITLE="부하 후 VPA Recommend 값 확인"
S05_075_TITLE="신규 Pod Recommend 미적용 확인"
_s5p_off_run_mode=1
_s5p_off_skip_rest=0

VPA_JSON_C=$(kubectl get vpa -n "$NAMESPACE" "$OFF_NAME" -o json)
DEPLOYMENT_OFF_NAME=$(_s5p_vpa_deploy_name "$VPA_JSON_C")

if ! _s5p_print_vpa_info "$VPA_JSON_C" "$OFF_NAME" "$DEPLOYMENT_OFF_NAME"; then
  _s5p_finish_tc "INT-VLA-071" "$S05_071_TITLE" "0" \
    "VPA 상태가 정상 조건을 충족하지 않습니다." \
    "AT-VLA-S05-017" "AT-VLA-S05-018"
  _s5p_off_skip_rest=1
elif ! _s5p_print_vpa_recommendation "$VPA_JSON_C"; then
  _s5p_finish_tc "INT-VLA-071" "$S05_071_TITLE" "0" \
    "VPA Recommendation을 조회할 수 없습니다." \
    "AT-VLA-S05-017" "AT-VLA-S05-018"
  _s5p_off_skip_rest=1
else
  _s5p_finish_tc "INT-VLA-071" "$S05_071_TITLE" "1" "" \
    "AT-VLA-S05-017" "AT-VLA-S05-018"
fi

if [[ "$_s5p_off_skip_rest" -eq 1 ]]; then
  _s5p_off_run_mode=0
  _s5p_skip_section "13" "INT-VLA-072" "$S05_072_TITLE" \
    "13-1. [AT-VLA-S05-019] Deployment/Pod 초기 상태 확인 (SCRIPT)" \
    "AT-VLA-S05-019" "AT-VLA-S05-020" "AT-VLA-S05-021"
  _s5p_skip_section "14" "INT-VLA-073" "$S05_073_TITLE" \
    "14-1. [AT-VLA-S05-022] stress-ng 부하 및 메트릭 모니터링 (SCRIPT)" \
    "AT-VLA-S05-022"
  _s5p_skip_section "15" "INT-VLA-074" "$S05_074_TITLE" \
    "15-1. [AT-VLA-S05-023] Target 값 비교 (SCRIPT)" \
    "AT-VLA-S05-023"
  _s5p_skip_section "16" "INT-VLA-075" "$S05_075_TITLE" \
    "16-1. [AT-VLA-S05-024] Scale 후 Target vs Request 비교 (SCRIPT)" \
    "AT-VLA-S05-024"
fi

if [[ "$_s5p_off_run_mode" -eq 1 ]]; then
# -----------------------------------------------------------------------------
# 13. INT-VLA-072
# -----------------------------------------------------------------------------
_s5p_section "13" "INT-VLA-072" "$S05_072_TITLE"
echo "13-1. [AT-VLA-S05-019] Deployment/Pod 초기 상태 확인 (SCRIPT)"
echo ""

label_c="app=$DEPLOYMENT_OFF_NAME"
_s5p_off_run_after_pod=1
if ! _s5p_check_initial_state "INT-VLA-072" "$S05_072_TITLE" "$NAMESPACE" "$label_c" "$VPA_JSON_C" \
  "AT-VLA-S05-019" "AT-VLA-S05-020" "AT-VLA-S05-021"; then
  if [[ -z "${_s5p_last_pod:-}" ]]; then
    _s5p_off_run_after_pod=0
    _s5p_skip_section "14" "INT-VLA-073" "$S05_073_TITLE" \
      "14-1. [AT-VLA-S05-022] stress-ng 부하 및 메트릭 모니터링 (SCRIPT)" \
      "AT-VLA-S05-022"
    _s5p_skip_section "15" "INT-VLA-074" "$S05_074_TITLE" \
      "15-1. [AT-VLA-S05-023] Target 값 비교 (SCRIPT)" \
      "AT-VLA-S05-023"
    _s5p_skip_section "16" "INT-VLA-075" "$S05_075_TITLE" \
      "16-1. [AT-VLA-S05-024] Scale 후 Target vs Request 비교 (SCRIPT)" \
      "AT-VLA-S05-024"
  fi
fi
POD3="${_s5p_last_pod}"

_s5p_off_req_cpu=""
_s5p_off_req_mem=""
if reqs=$(_s5p_read_pod_requests "$NAMESPACE" "$POD3"); then
  read -r _s5p_off_req_cpu _s5p_off_req_mem <<< "$reqs"
fi

if [[ "$_s5p_off_run_after_pod" -eq 1 ]]; then
# -----------------------------------------------------------------------------
# 14. INT-VLA-073
# -----------------------------------------------------------------------------
_s5p_section "14" "INT-VLA-073" "$S05_073_TITLE"
echo "14-1. [AT-VLA-S05-022] stress-ng 부하 및 메트릭 모니터링 (SCRIPT)"
echo ""

_s5p_off_run_after_stress=1
if ! _s5p_start_stress "$NAMESPACE" "$POD3" "$DURATION"; then
  _s5p_finish_tc "INT-VLA-073" "$S05_073_TITLE" "0" \
    "stress-ng 프로세스를 확인할 수 없습니다." \
    "AT-VLA-S05-022"
  _s5p_off_run_after_stress=0
  _s5p_skip_section "15" "INT-VLA-074" "$S05_074_TITLE" \
    "15-1. [AT-VLA-S05-023] Target 값 비교 (SCRIPT)" \
    "AT-VLA-S05-023"
  _s5p_skip_section "16" "INT-VLA-075" "$S05_075_TITLE" \
    "16-1. [AT-VLA-S05-024] Scale 후 Target vs Request 비교 (SCRIPT)" \
    "AT-VLA-S05-024"
else
  _s5p_finish_tc "INT-VLA-073" "$S05_073_TITLE" "1" "" "AT-VLA-S05-022"
fi

if [[ "$_s5p_off_run_after_stress" -eq 1 ]]; then
# -----------------------------------------------------------------------------
# 15. INT-VLA-074
# -----------------------------------------------------------------------------
_s5p_section "15" "INT-VLA-074" "$S05_074_TITLE"
echo "15-1. [AT-VLA-S05-023] Target 값 비교 (SCRIPT)"
echo ""

VPA_JSON_C_RETEST=$(kubectl get vpa -n "$NAMESPACE" "$OFF_NAME" -o json)
if ! _s5p_print_vpa_recommendation "$VPA_JSON_C_RETEST"; then
  _s5p_finish_tc "INT-VLA-074" "$S05_074_TITLE" "0" \
    "VPA Recommendation을 재조회할 수 없습니다." \
    "AT-VLA-S05-023"
  _s5p_skip_section "16" "INT-VLA-075" "$S05_075_TITLE" \
    "16-1. [AT-VLA-S05-024] Scale 후 Target vs Request 비교 (SCRIPT)" \
    "AT-VLA-S05-024"
else
  read -r cpu_before mem_before < <(get_target_values "$VPA_JSON_C")
  read -r cpu_after mem_after < <(get_target_values "$VPA_JSON_C_RETEST")
  if _s5p_compare_targets "$cpu_before" "$mem_before" "$cpu_after" "$mem_after"; then
    _s5p_finish_tc "INT-VLA-074" "$S05_074_TITLE" "1" "" "AT-VLA-S05-023"
  else
    _s5p_finish_tc "INT-VLA-074" "$S05_074_TITLE" "0" \
      "부하 후 VPA Target 값이 감소했습니다." \
      "AT-VLA-S05-023"
  fi

  # -----------------------------------------------------------------------------
  # 16. INT-VLA-075
  # -----------------------------------------------------------------------------
  _s5p_section "16" "INT-VLA-075" "$S05_075_TITLE"
  echo "16-1. [AT-VLA-S05-024] Scale 후 Target vs Request 비교 (SCRIPT)"
echo ""

  echo "  📄 Deployment Scale"
  _s5p_kv "deployment" "$DEPLOYMENT_OFF_NAME"
  _s5p_kv "replicas" "2"
echo ""

  if ! kubectl scale deployment "$DEPLOYMENT_OFF_NAME" -n "$NAMESPACE" --replicas=2 >/dev/null 2>&1; then
    _s5p_finish_tc "INT-VLA-075" "$S05_075_TITLE" "0" \
      "Deployment Scale에 실패했습니다." \
      "AT-VLA-S05-024"
  else
    printf '  ⏳ 신규 Pod 생성 대기 중... (40초)\n'
echo ""
    sleep 40

    NEW_POD_C=$(kubectl get pods -n "$NAMESPACE" -l "$label_c" \
      --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}' 2>/dev/null)
    if [[ -z "$NEW_POD_C" ]]; then
      _s5p_finish_tc "INT-VLA-075" "$S05_075_TITLE" "0" \
        "새로 생성된 Pod를 확인할 수 없습니다." \
        "AT-VLA-S05-024"
    elif ! _s5p_check_off_new_pod_request "$NAMESPACE" "$NEW_POD_C" \
      "${_s5p_off_req_cpu:-}" "${_s5p_off_req_mem:-}"; then
      _NEW_PHASE=$(kubectl get pod "$NEW_POD_C" -n "$NAMESPACE" -o jsonpath='{.status.phase}' 2>/dev/null)
      if [[ "$_NEW_PHASE" != "Running" ]]; then
        _s5p_finish_tc "INT-VLA-075" "$S05_075_TITLE" "0" \
          "신규 Pod의 Running 상태를 확인할 수 없습니다." \
          "AT-VLA-S05-024"
      else
        _s5p_finish_tc "INT-VLA-075" "$S05_075_TITLE" "0" \
          "Off 모드인데도 VPA Recommend 값이 Pod Request에 적용된 것처럼 보입니다." \
          "AT-VLA-S05-024"
      fi
    else
      _s5p_finish_tc "INT-VLA-075" "$S05_075_TITLE" "1" "" "AT-VLA-S05-024"
    fi
  fi
fi
fi
fi
fi

_s5p_exit
