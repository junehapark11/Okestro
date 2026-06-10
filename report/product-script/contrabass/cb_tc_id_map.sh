#!/bin/bash
# Contrabass — try_step (tc_id + step_title) → automation_id(AT-CON-PRE-xxx | AT-CON-NOVA-xxx | AT-CON-CIN-xxx | AT-CON-KEY-xxx | AT-CON-SWIFT-xxx | AT-CON-OCT-xxx | AT-CON-BARB-xxx)
# 기본: precon → nova → cinder → keystone → swift → octavia → barbican → *_delete → precon_delete (delete 레지스트리는 lookup·헤더용, delete 스크립트는 리포트 미생성)
# 덮어쓰기: export CB_TC_REGISTRY_TSV=/path/to/one.tsv (단일 파일만 사용)
# 성공 시: CB_TC_LOOKUP_AT, CB_TC_LOOKUP_TC_ID, CB_TC_LOOKUP_TC_NAME

cb_tc_map_repo_root() {
  (cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
}

_cb_tc_registry_dir() {
  local root="${TC_REPORT_REPO_ROOT:-}"
  [[ -z "$root" ]] && root="$(cb_tc_map_repo_root)" || true
  [[ -n "$root" && -d "$root" ]] || return 1
  printf '%s' "$root/report/tc_registry/contrabass"
}

_cb_tc_norm_title() {
  printf '%s' "${1:-}" | sed 's/\r$//' | sed 's/[[:space:]]//g' | sed 's/(POST)//Ig' | sed 's/(PUT)//Ig' | sed 's/(GET)//Ig' | sed 's/(DELETE)//Ig' | sed 's/(-)//Ig'
}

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
    elif [[ "$line" =~ ^(AT-CON-PRE-[0-9]+)[[:space:]]+([^[:space:]]+)[[:space:]]+(.*)$ ]]; then
      at="${BASH_REMATCH[1]}"
      tid="${BASH_REMATCH[2]}"
      tname="${BASH_REMATCH[3]}"
    else
      continue
    fi
    tname="${tname#"${tname%%[![:space:]]*}"}"
    tname="${tname%"${tname##*[![:space:]]}"}"
    [[ -z "$at" || -z "$tid" ]] && continue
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
