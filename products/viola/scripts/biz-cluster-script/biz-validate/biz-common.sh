#!/bin/bash
# Viola Biz post 공통: ids.env, TC 리포트, run 스탬프(YYMMDDHHMMSS)
# 호출 전제: PROJECT_ROOT 설정됨

_biz_common_repo_root() {
  (cd "${PROJECT_ROOT}/../.." && pwd)
}

# ui.sh lazy-load
biz_common_ensure_ui() {
  declare -f ui_divider >/dev/null 2>&1 && return 0
  local _lib="${LIB_ROOT:-}"
  [[ -z "$_lib" && -n "${PROJECT_ROOT:-}" ]] && _lib="$(_biz_common_repo_root)/lib"
  [[ -f "${_lib}/ui.sh" ]] && source "${_lib}/ui.sh" # shellcheck source=/dev/null
}

# BIZ_POST_SKIP_CLEAR=1 이면 clear 생략 (파이프라인 SSH)
biz_common_clear_screen() {
  [[ "${BIZ_POST_SKIP_CLEAR:-0}" == "1" ]] && return 0
  TERM="${TERM:-xterm}" clear 2>/dev/null || true
}

_biz_common_resolve_ids_file() {
  local _ids_dir="${VL_CONFIG_DIR:-${PROJECT_ROOT}/config}/ids" _f=""
  if [[ -n "${VIOLA_IDS_FILE:-}" && -f "${VIOLA_IDS_FILE}" ]]; then
    echo "$VIOLA_IDS_FILE"
    return 0
  fi
  if declare -f viola_ids_resolve_existing >/dev/null 2>&1; then
    _f="$(viola_ids_resolve_existing "${VIOLA_IDS_SCENARIO:-}")"
    [[ -n "$_f" && -f "$_f" ]] && { echo "$_f"; return 0; }
  fi
  if [[ -n "${VIOLA_IDS_SCENARIO:-}" ]]; then
    case "${VIOLA_IDS_SCENARIO}" in
      abn | 90 | ABN) _f="${_ids_dir}/s_abn_id.env" ;;
      [0-9]*) _f="${_ids_dir}/s${VIOLA_IDS_SCENARIO}_id.env" ;;
    esac
    [[ -f "$_f" ]] && { echo "$_f"; return 0; }
  fi
  [[ -f "${_ids_dir}/ids.env" ]] && echo "${_ids_dir}/ids.env"
}

_biz_common_restore_pinned_tc_paths() {
  local _run="$1" _tsv="$2" _final="$3" _api="$4" _post="$5"
  [[ -n "$_run" ]] && export TC_REPORT_RUN_DIR="$_run"
  [[ -n "$_tsv" ]] && export TC_REPORT_RAW_TSV="$_tsv"
  [[ -n "$_final" ]] && export TC_REPORT_FINAL_CSV="$_final"
  [[ -n "$_api" ]] && export TC_REPORT_API_CSV="$_api"
  [[ -n "$_post" ]] && export TC_REPORT_POST_CSV="$_post"
}

# ids.env 로드 (파이프라인 TC run 경로 pin 보존)
biz_common_source_ids_env() {
  local _run="${TC_REPORT_RUN_DIR:-}" _tsv="${TC_REPORT_RAW_TSV:-}"
  local _final="${TC_REPORT_FINAL_CSV:-}" _api="${TC_REPORT_API_CSV:-}" _post="${TC_REPORT_POST_CSV:-}"
  local _pinned=0 _ids_file=""

  if { [[ -n "$_tsv" && -f "$_tsv" ]] || [[ -n "$_run" && -d "$_run" ]]; }; then
    _pinned=1
  fi

  _ids_file="$(_biz_common_resolve_ids_file)"
  if [[ -n "$_ids_file" ]]; then
    # shellcheck source=/dev/null
    source "$_ids_file"
  fi

  ((_pinned)) && _biz_common_restore_pinned_tc_paths "$_run" "$_tsv" "$_final" "$_api" "$_post"
}

# TC_REPORT_ENVIRONMENT export
biz_common_export_tc_report_environment() {
  if [[ -n "${TC_REPORT_ENV_ARG:-}" ]]; then
    export TC_REPORT_ENVIRONMENT="$TC_REPORT_ENV_ARG"
    export TC_REPORT_POST_ENV_FROM_CLI=1
  elif [[ -z "${TC_REPORT_ENVIRONMENT:-}" && -n "${VIOLA_TC_REPORT_ENVIRONMENT:-}" ]]; then
    export TC_REPORT_ENVIRONMENT="$VIOLA_TC_REPORT_ENVIRONMENT"
  fi
  if declare -F tc_report_apply_environment >/dev/null 2>&1 && [[ -n "${TC_REPORT_ENVIRONMENT:-}" ]]; then
    tc_report_apply_environment "$TC_REPORT_ENVIRONMENT"
  fi
}

_biz_common_export_first_nonempty() {
  local v val
  for v in "$@"; do
    val="${!v:-}"
    if [[ -n "$val" ]]; then
      export TC_REPORT_RAW_TSV="$val"
      return 0
    fi
  done
  return 0
}

# 시나리오별 raw TSV 폴백 (1|2|…|6|9|11|abn) — 기존 s*_post VIOLA_S* 우선순위 유지
biz_common_export_tc_report_raw_tsv_for_scenario() {
  local scen="$1"
  if [[ -n "${VIOLA_TC_REPORT_RAW_TSV:-}" ]]; then
    export TC_REPORT_RAW_TSV="$VIOLA_TC_REPORT_RAW_TSV"
    return 0
  fi

  local -a nums=() vars=() n
  case "$scen" in
    1 | 2 | 3 | 4 | 5)
      nums=("$scen")
      for n in 7 6 5 4 3 2 1; do
        [[ "$n" != "$scen" ]] && nums+=("$n")
      done
      ;;
    6) nums=(6 5 4 3 2 1) ;;
    9) nums=(9 1) ;;
    11)
      _biz_common_export_first_nonempty \
        VIOLA_S11_REPORT_RAW_TSV VIOLA_S12_REPORT_RAW_TSV VIOLA_TC_REPORT_RAW_TSV VIOLA_S1_REPORT_RAW_TSV
      return 0
      ;;
    abn)
      _biz_common_export_first_nonempty VIOLA_ABN_REPORT_RAW_TSV
      return 0
      ;;
    *) return 1 ;;
  esac

  for n in "${nums[@]}"; do
    vars+=("VIOLA_S${n}_REPORT_RAW_TSV")
  done
  _biz_common_export_first_nonempty "${vars[@]}"
}

# tc_report 스택 source 및 망 프롬프트
biz_common_source_tc_report_stack() {
  if [[ -z "${PROJECT_ROOT:-}" ]]; then
    echo "biz-common.sh: PROJECT_ROOT가 설정되어 있지 않습니다." >&2
    return 1
  fi
  local _repo_root="$(_biz_common_repo_root)"
  # shellcheck source=/dev/null
  source "$_repo_root/report/tc_report.sh" 2>/dev/null || true
  # shellcheck source=/dev/null
  source "$_repo_root/report/hooks/viola/viola_tc_registry_lookup.sh" 2>/dev/null || true
  # shellcheck source=/dev/null
  source "$_repo_root/report/hooks/viola/viola_tc_report_hooks.sh" 2>/dev/null || true
  declare -F viola_tc_report_apply_pinned_run_dir_from_env >/dev/null 2>&1 && viola_tc_report_apply_pinned_run_dir_from_env
  if [[ "${TC_REPORT_DISABLE:-0}" != "1" ]] && declare -F viola_tc_report_prompt_run_network_post >/dev/null 2>&1; then
    viola_tc_report_prompt_run_network_post
  fi
}

_biz_common_export_run_stamp_filters() {
  local stamp="${1:-}"
  export BIZ_POST_RUN_STAMP_FILTER="$stamp"
  export S3_POST_RUN_STAMP_FILTER="$stamp"
  export S5_POST_RUN_STAMP_FILTER="$stamp"
}

# 검증 대상 스탬프: 동기화된 ids 의 RESOURCE_PREFIX_NAME 우선.
# prefix 에 12자리 스탬프가 없을 때만 TC run 폴더명 YYYYMMDD_HHMMSS 를 쓴다.
biz_common_set_run_stamp_from_tc_report_dir() {
  if [[ "${BIZ_POST_SKIP_RUN_STAMP_FILTER:-0}" == "1" \
    || "${S3_POST_SKIP_RUN_STAMP_FILTER:-0}" == "1" \
    || "${S5_POST_SKIP_RUN_STAMP_FILTER:-0}" == "1" ]]; then
    _biz_common_export_run_stamp_filters ""
    return 0
  fi

  local stamp=""
  if [[ "${RESOURCE_PREFIX_NAME:-}" =~ ([0-9]{12})$ ]]; then
    stamp="${BASH_REMATCH[1]}"
  else
    local _leaf=""
    if [[ -n "${TC_REPORT_RUN_DIR:-}" ]]; then
      _leaf="$(basename "$TC_REPORT_RUN_DIR")"
    elif [[ -n "${TC_REPORT_RAW_TSV:-}" ]]; then
      _leaf="$(basename "$(dirname "$TC_REPORT_RAW_TSV")")"
    fi
    if [[ "$_leaf" =~ ^([0-9]{8})_([0-9]{6}) ]]; then
      local _ymd="${BASH_REMATCH[1]}" _hms="${BASH_REMATCH[2]}"
      stamp="${_ymd:2:2}${_ymd:4:4}${_hms}"
    fi
  fi
  _biz_common_export_run_stamp_filters "$stamp"
}

# ids → 망/TSV → tc_report (스탬프는 이후 biz_common_set_run_stamp_from_tc_report_dir)
biz_common_post_init_tc_report() {
  local scen="${1:?biz_common_post_init_tc_report: 시나리오 id (1|2|…|abn) 필요}"
  biz_common_ensure_ui
  biz_common_source_ids_env
  biz_common_export_tc_report_environment
  biz_common_export_tc_report_raw_tsv_for_scenario "$scen"
  biz_common_source_tc_report_stack
}

# 해당 시나리오 ids 파일에 Create run 식별 정보가 있는지 확인한다.
# 현재 셸에 남은 환경변수가 아니라 ids 파일 자체를 검사한다.
biz_common_post_has_create_run() {
  local scen="$1" ids_file=""
  case "$scen" in
    abn | 90 | ABN) ids_file="${VL_CONFIG_DIR:-${PROJECT_ROOT}/config}/ids/s_abn_id.env" ;;
    *) ids_file="${VL_CONFIG_DIR:-${PROJECT_ROOT}/config}/ids/s${scen}_id.env" ;;
  esac
  [[ -f "$ids_file" ]] || return 1
  awk '
    /^export[[:space:]]+RESOURCE_PREFIX_NAME=/ {
      value=$0
      sub(/^[^=]*=/, "", value)
      gsub(/^["'\'']|["'\'']$/, "", value)
      if (length(value) > 0) found=1
    }
    END { exit(found ? 0 : 1) }
  ' "$ids_file"
}

# K8S 클러스터 내 검증 공통 key-value 출력
# $3=omit 이면 빈 값/null 줄을 생략하고, 그 외에는 "-" 로 표시
biz_common_post_kv() {
  local label="$1" value="${2:-}" empty_policy="${3:-dash}"
  if [[ -z "$value" || "$value" == "null" ]]; then
    [[ "$empty_policy" == "omit" ]] && return 0
    value="-"
  fi
  printf '     %-*s : %s\n' 20 "$label" "$value"
}

# Post TC 결과 기록. 호출부의 공통 카운터/실패 배열을 갱신한다.
biz_common_post_record_tc() {
  local at="$1" ok="$2" fail_msg="${3:-}" step_label="${4:-[$at]}"
  ((step_count++)) || true
  if [[ "$ok" == "1" ]]; then
    viola_tc_report_append_post "$at" "PASS" ""
    ((success_count++)) || true
    return 0
  fi

  viola_tc_report_append_post "$at" "FAIL" "$fail_msg"
  ((failure_count++)) || true
  declare -f record_failure >/dev/null 2>&1 \
    && record_failure "$step_label" "-" "$fail_msg"
}

# K8S 클러스터 내 검증 결과 출력 후 종료
biz_common_post_exit() {
  local scenario_name="$1" rc="${2:-0}" duration
  duration=$(end_scenario_timer "$scenario_name")
  echo ""
  print_scenario_result "$scenario_name" "$duration" \
    "$step_count" "$success_count" "$failure_count" "$skip_count"
  exit "$rc"
}

# 공통 환경 비정상으로 K8S 클러스터 내 검증을 진행할 수 없을 때 중단 (TC FAIL 아님)
# $3 이 있으면 원인/조치 아래에 ❌ 라벨을 추가로 출력
biz_common_post_abort() {
  local cause="$1" action="$2" fail_label="${3:-}"
  biz_common_ensure_ui
  echo ""
  ui_divider double
  echo "⛔ 시나리오 검증을 중단합니다."
  ui_divider double
  echo ""
  echo "   원인: ${cause}"
  echo "   조치: ${action}"
  echo ""
  if [[ -n "$fail_label" ]]; then
    echo "❌ ${fail_label}"
    echo ""
  fi
  ui_divider thick
  exit 1
}
