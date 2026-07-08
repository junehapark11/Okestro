#!/bin/bash
# Ceph (SDS+) try_step (tc_id + 제목) → 레지스트리 TSV 에서 AT automation_id 조회.
# ceph_tc_report_hooks 가 source · 덮어쓰기: CEPH_TC_REGISTRY_TSV (단일 TSV 강제)
# 공유 try_step(cb_try_step.inc.sh)이 호출하는 고정 이름이라 함수명은 cb_tc_lookup_step,
# 출력 변수는 CB_TC_LOOKUP_* 를 유지한다(헤더 라벨·리포트 훅이 그 이름을 읽음).

# TC_REPORT_REPO_ROOT 또는 레포 루트 (ceph_tc_report_hooks 와 동일 기준)
_ceph_tc_map_resolve_repo_root() {
  [[ -n "${TC_REPORT_REPO_ROOT:-}" ]] && {
    printf '%s' "$TC_REPORT_REPO_ROOT"
    return 0
  }
  if declare -F ceph_tc_report_repo_root >/dev/null 2>&1; then
    ceph_tc_report_repo_root
    return 0
  fi
  (cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
}

# report/tc_registry/ceph 디렉터리 경로
_ceph_tc_registry_dir() {
  local root
  root="$(_ceph_tc_map_resolve_repo_root)" || return 1
  [[ -n "$root" && -d "$root" ]] || return 1
  printf '%s' "$root/report/tc_registry/ceph"
}

# try_step 제목과 TSV tc_name 비교용 — 공백·(POST/GET/PUT/DELETE/-) 등 제거
_ceph_tc_norm_title() {
  printf '%s' "${1:-}" | sed 's/\r$//' | sed 's/[[:space:]]//g' | sed 's/(POST)//Ig' | sed 's/(PUT)//Ig' | sed 's/(GET)//Ig' | sed 's/(DELETE)//Ig' | sed 's/(-)//Ig'
}

# TSV 한 파일에서 tc_id + 정규화 제목이 일치하는 행 검색 (ceph 레지스트리는 탭 구분)
_ceph_tc_lookup_scan_file() {
  local map="$1" tc="$2" n_stitle="$3"
  local line at tid tname n_row
  [[ -f "$map" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line//$'\r'/}"
    line="$(printf '%s' "$line" | sed '1s/^\xEF\xBB\xBF//')"
    [[ -z "${line//[$'\t\r\n ']/}" ]] && continue
    [[ "$line" == automation_id* ]] && continue
    [[ "$line" == *$'\t'* ]] || continue
    IFS=$'\t' read -r at tid tname <<<"$line"
    tname="${tname#"${tname%%[![:space:]]*}"}"
    tname="${tname%"${tname##*[![:space:]]}"}"
    [[ -z "$tid" ]] && continue
    [[ "$tid" != "$tc" ]] && continue
    n_row="$(_ceph_tc_norm_title "$tname")"
    [[ "$n_row" == "$n_stitle" ]] || continue
    CB_TC_LOOKUP_AT="$at"
    CB_TC_LOOKUP_TC_ID="$tid"
    CB_TC_LOOKUP_TC_NAME="$tname"
    return 0
  done <"$map"
  return 1
}

# $1=tc_id $2=step_title — ceph 레지스트리 TSV(도메인 create → delete) 순서대로 조회
cb_tc_lookup_step() {
  CB_TC_LOOKUP_AT=""
  CB_TC_LOOKUP_TC_ID=""
  CB_TC_LOOKUP_TC_NAME=""
  local tc="${1:--}"
  local stitle="${2:-}"
  [[ -n "$stitle" ]] || return 1

  local n_stitle
  n_stitle="$(_ceph_tc_norm_title "$stitle")"
  [[ -n "$n_stitle" ]] || return 1

  local -a maps=()
  if [[ -n "${CEPH_TC_REGISTRY_TSV:-}" ]]; then
    maps=("$CEPH_TC_REGISTRY_TSV")
  else
    local regdir
    regdir="$(_ceph_tc_registry_dir)" || return 1
    maps=(
      "$regdir/management_auto_mat.tsv"
      "$regdir/cluster_auto_mat.tsv"
      "$regdir/block_auto_mat.tsv"
      "$regdir/file_auto_mat.tsv"
      "$regdir/object_auto_mat.tsv"
      "$regdir/management_delete_auto_mat.tsv"
      "$regdir/cluster_delete_auto_mat.tsv"
      "$regdir/block_delete_auto_mat.tsv"
      "$regdir/file_delete_auto_mat.tsv"
      "$regdir/object_delete_auto_mat.tsv"
    )
  fi

  local map
  for map in "${maps[@]}"; do
    [[ -f "$map" ]] || continue
    if _ceph_tc_lookup_scan_file "$map" "$tc" "$n_stitle"; then
      return 0
    fi
  done
  return 1
}
