#!/bin/bash
# Ceph (SDS+) try_step ↔ tc_report.sh 연동 (begin/finish/hook)

[[ "${CEPH_TC_REPORT_HOOKS_LOADED:-}" == "true" ]] && return 0
CEPH_TC_REPORT_HOOKS_LOADED=true

# 레포 루트 경로 (report/ 의 상위 디렉터리)
ceph_tc_report_repo_root() {
  (cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
}

# tc_report.sh · ceph_tc_registry_lookup.sh 를 한 번 로드 (제품=ceph)
_ceph_tc_report_source_lib() {
  local root tc_report_sh
  root="$(ceph_tc_report_repo_root)" || return 1
  tc_report_sh="$root/report/tc_report.sh"
  [[ -f "$tc_report_sh" ]] || return 1
  export TC_REPORT_REPO_ROOT="${TC_REPORT_REPO_ROOT:-$root}"
  export TC_REPORT_PRODUCT=ceph
  # shellcheck source=/dev/null
  source "$tc_report_sh" || return 1
  # shellcheck source=/dev/null
  source "$(dirname "${BASH_SOURCE[0]}")/ceph_tc_registry_lookup.sh" || return 1
  return 0
}

_ceph_tc_report_source_lib || true

# 시나리오 시작 — $1=폴더명(예: management, cluster-delete), raw TSV 생성
# 특정 영역 TSV 만 조회하려면 호출 전 CEPH_TC_REGISTRY_TSV 를 지정한다.
ceph_tc_report_begin() {
  local scenario_key="${1:-management}"
  unset CEPH_TC_REPORT_ACTIVE
  [[ "${TC_REPORT_DISABLE:-0}" == "1" ]] && return 0
  _ceph_tc_report_source_lib || {
    echo "⚠️  TC 리포트: report/tc_report.sh 로드 실패 — 건너뜁니다." >&2
    return 0
  }
  export TC_REPORT_ENVIRONMENT_DEFAULT="${TC_REPORT_ENVIRONMENT_DEFAULT:-내부망}"
  tc_report_prompt_environment || {
    local _rc=$?
    if [[ $_rc -eq 2 ]] && declare -F cb_step_log_restore_stdout >/dev/null 2>&1; then
      cb_step_log_restore_stdout
    fi
    return $_rc
  }
  if ! tc_report_init "$scenario_key"; then
    echo "⚠️  TC 리포트: tc_report_init 실패 — raw TSV 없이 계속합니다." >&2
    return 0
  fi
  export CEPH_TC_REPORT_ACTIVE=1
  return 0
}

# 시나리오 종료 — raw TSV 를 api/final CSV 로 변환 후 저장 경로 출력
ceph_tc_report_finish() {
  [[ "${CEPH_TC_REPORT_ACTIVE:-0}" != "1" ]] && return 0
  declare -F tc_report_write_final >/dev/null 2>&1 || {
    unset CEPH_TC_REPORT_ACTIVE
    return 0
  }
  if tc_report_write_final; then
    echo ""
    echo "📊 TC 리포트: ${TC_REPORT_RUN_DIR:-}"
  else
    echo "⚠️  TC 리포트: final CSV 생성 실패 (raw: ${TC_REPORT_RAW_TSV:-})" >&2
  fi
  unset CEPH_TC_REPORT_ACTIVE
}

# try_step 한 건 — 레지스트리에서 AT ID 를 찾아 raw TSV 에 PASS/FAIL 기록
# (cb_try_step.inc.sh 가 이 고정 이름으로 호출한다)
cb_try_step_tc_report_hook() {
  [[ "${CEPH_TC_REPORT_ACTIVE:-0}" != "1" ]] && return 0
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
