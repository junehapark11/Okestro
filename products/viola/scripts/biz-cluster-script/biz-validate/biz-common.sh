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
  local _ids_dir="${PROJECT_ROOT}/config/ids" _f=""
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
  source "$_repo_root/report/product-script/viola/viola_tc_id_map.sh" 2>/dev/null || true
  # shellcheck source=/dev/null
  source "$_repo_root/report/product-script/viola/viola_tc_report_hooks.sh" 2>/dev/null || true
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

# TC run 폴더명 YYYYMMDD_HHMMSS → YYMMDDHHMMSS
biz_common_set_run_stamp_from_tc_report_dir() {
  if [[ "${BIZ_POST_SKIP_RUN_STAMP_FILTER:-0}" == "1" \
    || "${S3_POST_SKIP_RUN_STAMP_FILTER:-0}" == "1" \
    || "${S5_POST_SKIP_RUN_STAMP_FILTER:-0}" == "1" ]]; then
    _biz_common_export_run_stamp_filters ""
    return 0
  fi

  local _leaf="" stamp=""
  if [[ -n "${TC_REPORT_RUN_DIR:-}" ]]; then
    _leaf="$(basename "$TC_REPORT_RUN_DIR")"
  elif [[ -n "${TC_REPORT_RAW_TSV:-}" ]]; then
    _leaf="$(basename "$(dirname "$TC_REPORT_RAW_TSV")")"
  fi
  if [[ "$_leaf" =~ ^([0-9]{8})_([0-9]{6}) ]]; then
    local _ymd="${BASH_REMATCH[1]}" _hms="${BASH_REMATCH[2]}"
    stamp="${_ymd:2:2}${_ymd:4:4}${_hms}"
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
