#!/bin/bash
# Contrabass try_step (tc_id + 제목) → 레지스트리 TSV 에서 AT automation_id 조회.
# cb_tc_report_hooks 가 source · 덮어쓰기: CB_TC_REGISTRY_TSV

# TC_REPORT_REPO_ROOT 또는 레포 루트 (cb_tc_report_hooks 와 동일 기준)
_cb_tc_map_resolve_repo_root() {
  [[ -n "${TC_REPORT_REPO_ROOT:-}" ]] && {
    printf '%s' "$TC_REPORT_REPO_ROOT"
    return 0
  }
  if declare -F cb_tc_report_repo_root >/dev/null 2>&1; then
    cb_tc_report_repo_root
    return 0
  fi
  (cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
}

# report/tc_registry/contrabass 디렉터리 경로
_cb_tc_registry_dir() {
  local root
  root="$(_cb_tc_map_resolve_repo_root)" || return 1
  [[ -n "$root" && -d "$root" ]] || return 1
  printf '%s' "$root/report/tc_registry/contrabass"
}

# try_step 제목과 TSV tc_name 비교용 — 공백·(POST/GET/DELETE) 등 제거
_cb_tc_norm_title() {
  printf '%s' "${1:-}" | sed 's/\r$//' | sed 's/[[:space:]]//g' | sed 's/(POST)//Ig' | sed 's/(PUT)//Ig' | sed 's/(GET)//Ig' | sed 's/(DELETE)//Ig' | sed 's/(-)//Ig'
}

# TSV 한 파일에서 tc_id + 정규화 제목이 일치하는 행 검색
_cb_tc_lookup_scan_file() {
  local map="$1" tc="$2" n_stitle="$3"
  local line at tid tname n_row
  [[ -f "$map" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line//$'\r'/}"
    line="$(printf '%s' "$line" | sed '1s/^\xEF\xBB\xBF//')"
    [[ -z "${line//[$'\t\r\n ']/}" ]] && continue
    [[ "$line" == automation_id* ]] && continue
    if [[ "$line" == *$'\t'* ]]; then
      IFS=$'\t' read -r at tid tname <<<"$line"
    # precon*.tsv 등 공백 구분 (탭 없음) — AT-CON-PRE-xxx INT-CON-xxx 이름
    elif [[ "$line" =~ ^(-|AT-CON-PRE-[0-9]+)[[:space:]]+([^[:space:]]+)[[:space:]]+(.*)$ ]]; then
      at="${BASH_REMATCH[1]}"
      tid="${BASH_REMATCH[2]}"
      tname="${BASH_REMATCH[3]}"
    else
      continue
    fi
    tname="${tname#"${tname%%[![:space:]]*}"}"
    tname="${tname%"${tname##*[![:space:]]}"}"
    [[ -z "$tid" ]] && continue
    [[ "$tid" != "$tc" ]] && continue
    n_row="$(_cb_tc_norm_title "$tname")"
    [[ "$n_row" == "$n_stitle" ]] || continue
    CB_TC_LOOKUP_AT="$at"
    CB_TC_LOOKUP_TC_ID="$tid"
    CB_TC_LOOKUP_TC_NAME="$tname"
    return 0
  done <"$map"
  return 1
}

# $1=tc_id $2=step_title — create·delete 레지스트리 TSV 순서대로 조회
cb_tc_lookup_step() {
  CB_TC_LOOKUP_AT=""
  CB_TC_LOOKUP_TC_ID=""
  CB_TC_LOOKUP_TC_NAME=""
  local tc="${1:--}"
  local stitle="${2:-}"
  [[ -n "$stitle" ]] || return 1

  local n_stitle
  n_stitle="$(_cb_tc_norm_title "$stitle")"
  [[ -n "$n_stitle" ]] || return 1

  local -a maps=()
  if [[ -n "${CB_TC_REGISTRY_TSV:-}" ]]; then
    maps=("$CB_TC_REGISTRY_TSV")
  else
    local regdir
    regdir="$(_cb_tc_registry_dir)" || return 1
    maps=("$regdir/precon_auto_mat.tsv" "$regdir/nova_auto_mat.tsv" "$regdir/cinder_auto_mat.tsv" "$regdir/keystone_auto_mat.tsv" "$regdir/swift_auto_mat.tsv" "$regdir/octavia_auto_mat.tsv" "$regdir/barbican_auto_mat.tsv" "$regdir/nova_delete_auto_mat.tsv" "$regdir/cinder_delete_auto_mat.tsv" "$regdir/keystone_delete_auto_mat.tsv" "$regdir/swift_delete_auto_mat.tsv" "$regdir/octavia_delete_auto_mat.tsv" "$regdir/barbican_delete_auto_mat.tsv" "$regdir/precon_delete_auto_mat.tsv")
  fi

  local map
  for map in "${maps[@]}"; do
    [[ -f "$map" ]] || continue
    if _cb_tc_lookup_scan_file "$map" "$tc" "$n_stitle"; then
      return 0
    fi
  done
  return 1
}
