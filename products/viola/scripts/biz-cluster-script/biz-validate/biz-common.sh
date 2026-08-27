#!/bin/bash
# Viola Biz post 공통: ids.env, TC 리포트 경로·망, tc_report 스택, 실행 폴더 스탬프(YYMMDDHHMMSS)
# 사용 전제: 호출 스크립트에서 PROJECT_ROOT 가 설정되어 있어야 함.

biz_common_ensure_ui() {
  if declare -f ui_divider >/dev/null 2>&1; then
    return 0
  fi
  local _lib="${LIB_ROOT:-}"
  [[ -z "$_lib" && -n "${PROJECT_ROOT:-}" ]] && _lib="$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/lib"
  if [[ -f "${_lib}/ui.sh" ]]; then
    # shellcheck source=/dev/null
    source "${_lib}/ui.sh"
  fi
}

biz_common_source_ids_env() {
  # 파이프라인이 export 한 TC run 경로(Biz 로컬)를 ids.env 의 Deploy 절대경로가 덮어쓰지 않게 보존
  local _pin_run="${TC_REPORT_RUN_DIR:-}"
  local _pin_tsv="${TC_REPORT_RAW_TSV:-}"
  local _pin_final="${TC_REPORT_FINAL_CSV:-}"
  local _pin_api="${TC_REPORT_API_CSV:-}"
  local _pin_post="${TC_REPORT_POST_CSV:-}"
  local _pinned=0
  if [[ -n "$_pin_tsv" && -f "$_pin_tsv" ]]; then
    _pinned=1
  elif [[ -n "$_pin_run" && -d "$_pin_run" ]]; then
    _pinned=1
  fi

  local _ids_file="" _ids_dir="${PROJECT_ROOT}/config/ids"
  if [[ -n "${VIOLA_IDS_FILE:-}" && -f "${VIOLA_IDS_FILE}" ]]; then
    _ids_file="$VIOLA_IDS_FILE"
  elif declare -f viola_ids_resolve_existing >/dev/null 2>&1 && _ids_file="$(viola_ids_resolve_existing "${VIOLA_IDS_SCENARIO:-}")"; then
    :
  elif [[ -n "${VIOLA_IDS_SCENARIO:-}" ]]; then
    case "${VIOLA_IDS_SCENARIO}" in
      abn | 90 | ABN) [[ -f "${_ids_dir}/s_abn_id.env" ]] && _ids_file="${_ids_dir}/s_abn_id.env" ;;
      [0-9]*) [[ -f "${_ids_dir}/s${VIOLA_IDS_SCENARIO}_id.env" ]] && _ids_file="${_ids_dir}/s${VIOLA_IDS_SCENARIO}_id.env" ;;
    esac
  fi
  if [[ -z "$_ids_file" && -f "${_ids_dir}/ids.env" ]]; then
    _ids_file="${_ids_dir}/ids.env"
  fi
  if [[ -n "$_ids_file" ]]; then
    # shellcheck source=/dev/null
    source "$_ids_file"
  fi

  if [[ "$_pinned" -eq 1 ]]; then
    [[ -n "$_pin_run" ]] && export TC_REPORT_RUN_DIR="$_pin_run"
    [[ -n "$_pin_tsv" ]] && export TC_REPORT_RAW_TSV="$_pin_tsv"
    [[ -n "$_pin_final" ]] && export TC_REPORT_FINAL_CSV="$_pin_final"
    [[ -n "$_pin_api" ]] && export TC_REPORT_API_CSV="$_pin_api"
    [[ -n "$_pin_post" ]] && export TC_REPORT_POST_CSV="$_pin_post"
  fi
}

biz_common_export_tc_report_environment() {
  if [[ -n "${TC_REPORT_ENV_ARG:-}" ]]; then
    export TC_REPORT_ENVIRONMENT="$TC_REPORT_ENV_ARG"
    export TC_REPORT_POST_ENV_FROM_CLI=1
  fi
  if [[ -z "${TC_REPORT_ENVIRONMENT:-}" && -n "${VIOLA_TC_REPORT_ENVIRONMENT:-}" ]]; then
    export TC_REPORT_ENVIRONMENT="$VIOLA_TC_REPORT_ENVIRONMENT"
  fi
}

# $1: 시나리오 식별자 — 1|2|3|4|5|6|7|9|10|11|abn (기존 각 s*_post 의 VIOLA_S* 우선순위 유지)
biz_common_export_tc_report_raw_tsv_for_scenario() {
  local scen="$1"
  if [[ -n "${VIOLA_TC_REPORT_RAW_TSV:-}" ]]; then
    export TC_REPORT_RAW_TSV="$VIOLA_TC_REPORT_RAW_TSV"
    return 0
  fi
  local -a varnames=()
  case "$scen" in
    1)
      varnames=(VIOLA_S1_REPORT_RAW_TSV VIOLA_S7_REPORT_RAW_TSV VIOLA_S6_REPORT_RAW_TSV VIOLA_S5_REPORT_RAW_TSV VIOLA_S4_REPORT_RAW_TSV VIOLA_S3_REPORT_RAW_TSV VIOLA_S2_REPORT_RAW_TSV)
      ;;
    2)
      varnames=(VIOLA_S2_REPORT_RAW_TSV VIOLA_S7_REPORT_RAW_TSV VIOLA_S6_REPORT_RAW_TSV VIOLA_S5_REPORT_RAW_TSV VIOLA_S4_REPORT_RAW_TSV VIOLA_S3_REPORT_RAW_TSV VIOLA_S1_REPORT_RAW_TSV)
      ;;
    3)
      varnames=(VIOLA_S3_REPORT_RAW_TSV VIOLA_S7_REPORT_RAW_TSV VIOLA_S6_REPORT_RAW_TSV VIOLA_S5_REPORT_RAW_TSV VIOLA_S4_REPORT_RAW_TSV VIOLA_S2_REPORT_RAW_TSV VIOLA_S1_REPORT_RAW_TSV)
      ;;
    4)
      varnames=(VIOLA_S4_REPORT_RAW_TSV VIOLA_S7_REPORT_RAW_TSV VIOLA_S6_REPORT_RAW_TSV VIOLA_S5_REPORT_RAW_TSV VIOLA_S3_REPORT_RAW_TSV VIOLA_S2_REPORT_RAW_TSV VIOLA_S1_REPORT_RAW_TSV)
      ;;
    5)
      varnames=(VIOLA_S5_REPORT_RAW_TSV VIOLA_S7_REPORT_RAW_TSV VIOLA_S6_REPORT_RAW_TSV VIOLA_S4_REPORT_RAW_TSV VIOLA_S3_REPORT_RAW_TSV VIOLA_S2_REPORT_RAW_TSV VIOLA_S1_REPORT_RAW_TSV)
      ;;
    6)
      varnames=(VIOLA_S6_REPORT_RAW_TSV VIOLA_S5_REPORT_RAW_TSV VIOLA_S4_REPORT_RAW_TSV VIOLA_S3_REPORT_RAW_TSV VIOLA_S2_REPORT_RAW_TSV VIOLA_S1_REPORT_RAW_TSV)
      ;;
    9)
      varnames=(VIOLA_S9_REPORT_RAW_TSV VIOLA_S1_REPORT_RAW_TSV)
      ;;
    11)
      # VIOLA_S12_* 는 예전 create 스크립트 오타(11번인데 S12로 export) — ids.env 호환용 폴백만
      varnames=(VIOLA_S11_REPORT_RAW_TSV VIOLA_S12_REPORT_RAW_TSV VIOLA_TC_REPORT_RAW_TSV VIOLA_S1_REPORT_RAW_TSV)
      ;;
    abn)
      varnames=(VIOLA_ABN_REPORT_RAW_TSV)
      ;;
    *)
      return 1
      ;;
  esac
  local v val
  for v in "${varnames[@]}"; do
    val="${!v:-}"
    if [[ -n "$val" ]]; then
      export TC_REPORT_RAW_TSV="$val"
      return 0
    fi
  done
  return 0
}

biz_common_source_tc_report_stack() {
  if [[ -z "${PROJECT_ROOT:-}" ]]; then
    echo "biz-common.sh: PROJECT_ROOT 가 설정되어 있지 않습니다." >&2
    return 1
  fi
  local _repo_root
  _repo_root="$(cd "$PROJECT_ROOT/../.." && pwd)"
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

biz_common_run_stamp_filter_skipped() {
  [[ "${BIZ_POST_SKIP_RUN_STAMP_FILTER:-0}" == "1" ]] && return 0
  [[ "${S3_POST_SKIP_RUN_STAMP_FILTER:-0}" == "1" ]] && return 0
  [[ "${S5_POST_SKIP_RUN_STAMP_FILTER:-0}" == "1" ]] && return 0
  return 1
}

# TC run 폴더명 YYYYMMDD_HHMMSS -> YYMMDDHHMMSS (리소스 접두 스탬프와 정렬)
biz_common_set_run_stamp_from_tc_report_dir() {
  BIZ_POST_RUN_STAMP_FILTER=""
  if biz_common_run_stamp_filter_skipped; then
    export BIZ_POST_RUN_STAMP_FILTER=""
    export S3_POST_RUN_STAMP_FILTER=""
    export S5_POST_RUN_STAMP_FILTER=""
    return 0
  fi
  local _leaf=""
  if [[ -n "${TC_REPORT_RUN_DIR:-}" ]]; then
    _leaf="$(basename "$TC_REPORT_RUN_DIR")"
  elif [[ -n "${TC_REPORT_RAW_TSV:-}" ]]; then
    _leaf="$(basename "$(dirname "$TC_REPORT_RAW_TSV")")"
  fi
  _leaf="${_leaf##*/}"
  if [[ -n "$_leaf" && "$_leaf" =~ ^([0-9]{8})_([0-9]{6}) ]]; then
    local _ymd="${BASH_REMATCH[1]}" _hms="${BASH_REMATCH[2]}"
    local _yyyy="${_ymd:0:4}" _mmdd="${_ymd:4:4}" _yy="${_yyyy:2:2}"
    BIZ_POST_RUN_STAMP_FILTER="${_yy}${_mmdd}${_hms}"
  fi
  unset _leaf
  export BIZ_POST_RUN_STAMP_FILTER
  export S3_POST_RUN_STAMP_FILTER="${BIZ_POST_RUN_STAMP_FILTER}"
  export S5_POST_RUN_STAMP_FILTER="${BIZ_POST_RUN_STAMP_FILTER}"
}

# 한 번에: ids → 망/TSV export → tc_report·핀·훅·망 프롬프트
# 스탬프는 TC_REPORT_RUN_DIR 등이 확정된 뒤 각 post에서 biz_common_set_run_stamp_from_tc_report_dir 로 호출
# 인자: 시나리오 id (biz_common_export_tc_report_raw_tsv_for_scenario 와 동일)
biz_common_post_init_tc_report() {
  local scen="${1:?biz_common_post_init_tc_report: 시나리오 id (1|2|…|abn) 필요}"
  biz_common_ensure_ui
  biz_common_source_ids_env
  biz_common_export_tc_report_environment
  biz_common_export_tc_report_raw_tsv_for_scenario "$scen"
  biz_common_source_tc_report_stack
}
