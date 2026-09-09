#!/bin/bash
# Contrabass try_step ↔ tc_report.sh 연동 (begin/finish/hook).
# CSV: report/runs/contrabass/<시나리오키>/<run_id>/ · 끄기: TC_REPORT_DISABLE=1

[[ "${CB_TC_REPORT_HOOKS_LOADED:-}" == "true" ]] && return 0
CB_TC_REPORT_HOOKS_LOADED=true

# 레포 루트 경로 (report/ 의 상위 디렉터리)
cb_tc_report_repo_root() {
  (cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
}

# tc_report.sh · cb_tc_registry_lookup.sh 를 한 번 로드
_cb_tc_report_source_lib() {
  local root tc_report_sh
  root="$(cb_tc_report_repo_root)" || return 1
  tc_report_sh="$root/report/tc_report.sh"
  [[ -f "$tc_report_sh" ]] || return 1
  export TC_REPORT_REPO_ROOT="${TC_REPORT_REPO_ROOT:-$root}"
  export TC_REPORT_PRODUCT=contrabass
  # shellcheck source=/dev/null
  source "$tc_report_sh" || return 1
  # shellcheck source=/dev/null
  source "$(dirname "${BASH_SOURCE[0]}")/cb_tc_registry_lookup.sh" || return 1
  return 0
}

_cb_tc_report_source_lib || true

# 시나리오 시작 — $1=폴더명(예: nova, barbican-delete), raw TSV 생성
cb_tc_report_begin() {
  local scenario_key="${1:-preconditions}"
  unset CB_TC_REPORT_ACTIVE CB_TC_REPORT_SAVED_DIR
  [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
  _cb_tc_report_source_lib || {
    echo "⚠️  TC 리포트: report/tc_report.sh 로드 실패 — 건너뜁니다." >&2
    return 0
  }
  local _saved_skip="${TC_REPORT_SKIP_ENV_PROMPT:-0}"
  # 배치 create/delete: 망(environment) 입력은 첫 시나리오만
  if [[ "${CB_TC_REPORT_BATCH_ENV_DONE:-}" == "1" && ( "${CB_BATCH_CREATE_RESOURCES:-}" == "1" || "${CB_BATCH_DELETE_RESOURCES:-}" == "1" ) ]]; then
    export TC_REPORT_SKIP_ENV_PROMPT=1
  fi
  export TC_REPORT_ENVIRONMENT_DEFAULT="${TC_REPORT_ENVIRONMENT_DEFAULT:-내부망}"
  tc_report_prompt_environment || {
    local _rc=$?
    export TC_REPORT_SKIP_ENV_PROMPT="$_saved_skip"
    if [[ $_rc -eq 2 ]] && declare -F cb_step_log_restore_stdout >/dev/null 2>&1; then
      cb_step_log_restore_stdout
    fi
    return $_rc
  }
  export TC_REPORT_SKIP_ENV_PROMPT="$_saved_skip"
  if ! tc_report_init "$scenario_key"; then
    echo "⚠️  TC 리포트: tc_report_init 실패 — raw TSV 없이 계속합니다." >&2
    return 0
  fi
  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" == "1" || "${CB_BATCH_DELETE_RESOURCES:-}" == "1" ]]; then
    export CB_TC_REPORT_BATCH_ENV_DONE=1
  fi
  export CB_TC_REPORT_ACTIVE=1
  return 0
}

# 시나리오 종료 — raw TSV 를 api/final CSV 로 변환. 저장 문구는 요약 블록에서 출력
cb_tc_report_finish() {
  [[ "${CB_TC_REPORT_ACTIVE:-0}" != "1" ]] && return 0
  unset CB_TC_REPORT_SAVED_DIR
  declare -F tc_report_write_final >/dev/null 2>&1 || {
    unset CB_TC_REPORT_ACTIVE
    return 0
  }
  if tc_report_write_final; then
    export CB_TC_REPORT_SAVED_DIR="${TC_REPORT_RUN_DIR:-}"
  else
    echo "⚠️  TC 리포트: final CSV 생성 실패 (raw: ${TC_REPORT_RAW_TSV:-})" >&2
  fi
  unset CB_TC_REPORT_ACTIVE
}

# 테스트 결과 요약 하단 — 디렉터리와 run ID 를 나눠 출력
cb_tc_report_print_saved() {
  local dir="${CB_TC_REPORT_SAVED_DIR:-}"
  unset CB_TC_REPORT_SAVED_DIR
  [[ -n "$dir" ]] || return 0
  dir="${dir%/}"
  echo "📄 TC 리포트 저장 완료"
  echo "   ${dir%/*}/"
  echo "   ${dir##*/}"
}

# try_step 한 건 — 레지스트리에서 AT ID 를 찾아 raw TSV 에 PASS/FAIL 기록
cb_try_step_tc_report_hook() {
  [[ "${CB_TC_REPORT_ACTIVE:-0}" != "1" ]] && return 0
  [[ -n "${TC_REPORT_RAW_TSV:-}" && -f "${TC_REPORT_RAW_TSV}" ]] || return 0

  local tc_id="${1:--}"
  local step_title="${2:-}"
  local st="${3:-1}"
  local note="${4:-}"
  local res="FAIL"
  [[ "$st" == "0" ]] && res="PASS"
  if [[ "$res" == "FAIL" && -n "$note" && ${#note} -gt 500 ]]; then
    note="${note:0:497}..."
  fi

  cb_tc_lookup_step "$tc_id" "$step_title" || return 0

  tc_report_append_raw api "$CB_TC_LOOKUP_TC_ID" "$CB_TC_LOOKUP_AT" "$CB_TC_LOOKUP_TC_NAME" "$res" "$note"
}
