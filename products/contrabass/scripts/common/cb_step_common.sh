#!/bin/bash
# Contrabass·Ceph 시나리오 공통 — 로그 tee, try_step 요약, ids 섹션 read/write.
# 선행: cb_common.sh, lib/ui.sh (ui_divider). 출력·FAIL/SKIP: cb_step_report.inc.sh.

# 배치 CLI 취합 (일괄 생성/삭제)
# shellcheck source=/dev/null
_CB_BATCH_RESULT_INC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/cb_batch_result.inc.sh"
[[ -f "$_CB_BATCH_RESULT_INC" ]] && source "$_CB_BATCH_RESULT_INC"
unset -v _CB_BATCH_RESULT_INC

# ── 리소스 이름 ─────────────────────────────────────────────────────────────

# CB_RES_PREFIX 기반 prefix (기본 bqa-)
cb_res_prefix() {
  local p="${CB_RES_PREFIX:-bqa-}"
  [[ -z "$p" ]] && p="bqa-"
  [[ "$p" != *- ]] && p="${p}-"
  printf '%s' "$p"
}

# ── 로그 tee ─────────────────────────────────────────────────────────────────

CB_STEP_LOG_TEE_ACTIVE=
CB_STEP_LOG_FILE=

# 로그 파일 [INIT]/[RUN] 헤더
cb_step_log_init() {
  local log_file="$1" _log_ts
  _log_ts=$(date '+%Y-%m-%d %H:%M:%S')
  if [[ -f "$log_file" ]]; then
    echo "" >> "$log_file"
  else
    echo "[INIT] Log file created ($_log_ts)" >> "$log_file"
    echo "" >> "$log_file"
  fi
  echo "[RUN ] Test started ($_log_ts)" >> "$log_file"
  ui_divider thin >> "$log_file"
}

# 로그 파일에서 ANSI·CR 제거
_cb_step_log_strip_ansi() {
  local log_file="${1:-}"
  [[ -n "$log_file" && -f "$log_file" ]] || return 0
  local temp_file
  temp_file=$(mktemp)
  LC_ALL=C sed -E \
    -e 's/\x1b\[[0-9;]*m//g' \
    -e 's/\x1b\[[0-9;?]*[A-Za-z]//g' \
    -e 's/\x1b\][^\a]*(\a|\x1b\\)//g' \
    -e 's/\r//g' \
    "$log_file" > "$temp_file" 2>/dev/null
  if [[ -s "$temp_file" ]]; then
    mv "$temp_file" "$log_file"
  else
    rm -f "$temp_file"
  fi
}

# stdout/stderr → 로그 tee ($2=stderr 이면 stderr도 기록)
cb_step_log_open() {
  local log_file="${1:?log file}"
  local _tee_stderr="${2:-}"

  [[ "${CB_STEP_LOG_TEE_ACTIVE:-}" == "1" ]] && cb_step_log_restore_stdout

  CB_STEP_LOG_FILE="$log_file"
  exec 3>&1
  exec 4>&2

  exec 1> >(tee -a "$log_file" >&3)
  if [[ "$_tee_stderr" == "stderr" ]]; then
    exec 2> >(tee -a "$log_file" >&4)
  else
    exec 2>&4
  fi
  CB_STEP_LOG_TEE_ACTIVE=1
  trap 'cb_step_log_restore_stdout' INT TERM
}

# tee 종료·stdout/stderr 복원
cb_step_log_restore_stdout() {
  trap - INT TERM 2>/dev/null || true
  # 요약 없이 조기 종료된 경우에도 TC 리포트 저장 문구를 남긴다
  if [[ -n "${CB_TC_REPORT_SAVED_DIR:-}" ]] && declare -F cb_tc_report_print_saved >/dev/null 2>&1; then
    echo ""
    cb_tc_report_print_saved
    echo ""
  fi
  [[ "${CB_STEP_LOG_TEE_ACTIVE:-}" != "1" ]] && return 0

  local log_file="${CB_STEP_LOG_FILE:-}"
  exec 1>&3 3>&-
  exec 2>&4 4>&-
  CB_STEP_LOG_TEE_ACTIVE=0

  if [[ -n "$log_file" ]]; then
    sleep 0.1
    _cb_step_log_strip_ansi "$log_file"
  fi
}

# ── 터미널 입출력 ───────────────────────────────────────────────────────────

# tty/stdin 잔여 입력 비우기
_cb_step_tty_drain_pending() {
  local _line
  if [[ -r /dev/tty ]]; then
    while IFS= read -r -t 0.001 _line </dev/tty 2>/dev/null; do :; done
  fi
  while IFS= read -r -t 0.001 _line 2>/dev/null; do :; done
}

# 프롬프트 한 줄 입력 (메뉴 Select 등)
cb_step_read_prompt() {
  local prompt="$1" var="${2:-REPLY}"
  if [[ -r /dev/tty ]]; then
    printf '%s' "$prompt" >/dev/tty
    IFS= read -r "$var" </dev/tty
  else
    read -rp "$prompt" "$var"
  fi
  if declare -f cb_ensure_token_and_curl_opts >/dev/null 2>&1; then
    TOKEN_QUIET=1 CB_COMMON_QUIET=1 cb_ensure_token_and_curl_opts ensure_valid_token 2>/dev/null || true
  fi
}

# Enter 대기 (배치 중 생략 — 배치는 cb_batch_result_emit 에서 Enter)
_cb_step_pause_for_menu() {
  local prompt="${1:-Press Enter to continue... }"
  cb_step_log_restore_stdout
  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" == "1" || "${CB_BATCH_DELETE_RESOURCES:-}" == "1" ]]; then
    return 0
  fi
  if [[ -r /dev/tty ]]; then
    _cb_step_tty_drain_pending
    printf '\n%s' "$prompt" >/dev/tty
    IFS= read -r _ </dev/tty
    _cb_step_tty_drain_pending
  else
    echo ""
    read -rp "$prompt" _
  fi
}

# 조기 종료 후 Enter (create 스크립트 등)
cb_step_read_enter_to_continue() {
  _cb_step_pause_for_menu "${1:-Press Enter to continue... }"
}

# 요약 출력 후 tee 복구·Enter
cb_step_log_finish_with_summary() {
  cb_step_emit_summary "$@"
  cb_step_log_restore_stdout
  _cb_step_pause_for_menu
}

# guard·preflight 중단 — 요약 없이 tee 복구 (Enter는 메뉴 또는 _cb_step_pause_for_menu)
cb_step_log_finish_on_abort() {
  cb_step_log_restore_stdout
  [[ "${CEPH_MENU_OWNS_ENTER:-}" == "1" ]] && return 0
  _cb_step_pause_for_menu
}

# ── try_step 결과 요약 ──────────────────────────────────────────────────────

# PASS/FAIL/SKIP 집계 요약 블록
cb_step_emit_summary() {
  local script_start_time="$1" run_started_compact="$2" scenario_title="$3"
  local total="$4" success="$5" fail="$6"
  shift 6
  local skip=0
  if [[ $# -gt 0 && "$1" =~ ^[0-9]+$ ]]; then
    skip="$1"
    shift
  fi
  local -a failed_steps=("$@")

  # 일괄 실행 시 배치 레지스트리 적재
  if declare -F cb_batch_result_record >/dev/null 2>&1; then
    cb_batch_result_record "$script_start_time" "$run_started_compact" "$scenario_title" \
      "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  fi

  echo
  local script_end_time elapsed hours minutes seconds
  script_end_time=$(date +%s)
  elapsed=$((script_end_time - script_start_time))
  hours=$((elapsed / 3600))
  minutes=$(((elapsed % 3600) / 60))
  seconds=$((elapsed % 60))

  local -i _kw=0
  local _lab
  for _lab in "Scenario" "Started at" "Duration"; do
    [[ ${#_lab} -gt _kw ]] && _kw=${#_lab}
  done

  ui_divider thick
  echo "📊 ${CB_STEP_PRODUCT_LABEL:-CONTRABASS} 자동화 테스트 결과"
  ui_divider thick
  echo ""
  echo "📋 테스트 정보"
  : "${BLUE:=}" "${NC:=}"
  printf '   %-*s : %b%s%b\n' "$_kw" "Scenario" "$BLUE" "$scenario_title" "$NC"
  printf '   %-*s : %s\n' "$_kw" "Started at" "$run_started_compact"
  printf '   %-*s : %02d:%02d:%02d\n' "$_kw" "Duration" "$hours" "$minutes" "$seconds"
  echo ""
  echo "📈 실행 결과"
  : "${GREEN:=}" "${RED:=}" "${YELLOW:=}" "${NC:=}"
  echo -e "   Total ${total}  |  PASS ${GREEN}${success}${NC}  |  FAIL ${RED}${fail}${NC}  |  SKIP ${YELLOW}${skip}${NC}"
  if ((fail > 0)); then
    echo ""
    echo "❌ 실패 항목"
    for step in "${failed_steps[@]}"; do
      printf '   - %s\n' "$step"
    done
  fi
  if [[ -n "${CB_TC_REPORT_SAVED_DIR:-}" ]] && declare -F cb_tc_report_print_saved >/dev/null 2>&1; then
    echo ""
    cb_tc_report_print_saved
  fi
  echo ""
}

# ── ids.contrabass.env 섹션 marker ──────────────────────────────────────────

CB_IDS_SECTION_MARKER_PRECONDITIONS='사전조건 리소스 (단계 성공 시 기록)'
CB_IDS_SECTION_MARKER_NOVA='Nova 리소스 (단계 성공 시 기록)'
CB_IDS_SECTION_MARKER_CINDER='Cinder 리소스 (단계 성공 시 기록)'
CB_IDS_SECTION_MARKER_KEYSTONE='Keystone 쿼터 테스트 리소스 (단계 성공 시 기록)'
CB_IDS_SECTION_MARKER_SWIFT='Swift 리소스 (단계 성공 시 기록)'
CB_IDS_SECTION_MARKER_OCTAVIA='Octavia 리소스 (단계 성공 시 기록)'
CB_IDS_SECTION_MARKER_BARBICAN='Barbican 리소스 (단계 성공 시 기록)'

# ids 섹션 awk — action: extract|rewrite|cleanup_if_empty|all_var_names
_cb_ids_section_awk() {
  local f="${1:?ids file}" marker="${2:?section marker}" action="${3:?action}"
  shift 3
  awk -v marker="$marker" -v action="$action" -v vargs="$*" '
    function is_sep(l) { return (l ~ /^#[[:space:]]+-{20,}[[:space:]]*$/) }
    function is_title(l) { return (index(l, "#") == 1 && index(l, marker) > 0) }
    function trim_print_out(out, outc,   a, b, i) {
      a = 1
      while (a <= outc && out[a] == "") a++
      b = outc
      while (b >= a && out[b] == "") b--
      if (a > b) return
      for (i = a; i <= b; i++) print out[i]
    }
    BEGIN {
      if (action == "rewrite") {
        nv = split(vargs, va, /[[:space:]]+/)
        for (i = 1; i <= nv; i++) {
          if (length(va[i]) > 0) drop[va[i]] = 1
        }
      }
    }
    { buf[++n] = $0 }
    END {
      if (n < 1) {
        if (action == "extract") exit 1
        exit 0
      }
      last_start = 0
      for (i = 1; i <= n; i++) {
        if (is_title(buf[i]) && i >= 2 && is_sep(buf[i - 1]))
          last_start = i
      }
      last_end = n
      if (last_start >= 1) {
        for (j = last_start + 1; j <= n; j++) {
          if (is_sep(buf[j])) {
            last_end = j - 1
            break
          }
        }
      }
      if (action == "extract") {
        if (last_start < 1) exit 1
        found = 0
        for (j = last_start + 1; j <= last_end; j++) {
          if (buf[j] ~ /^export[[:space:]]+/) {
            print buf[j]
            found = 1
          }
        }
        if (found) exit 0
        exit 1
      }
      if (action == "rewrite") {
        if (last_start < 1) {
          for (i = 1; i <= n; i++) print buf[i]
          exit 0
        }
        for (i = 1; i <= n; i++) {
          if (i > last_start && i <= last_end) {
            line = buf[i]
            if (line ~ /^export[[:space:]]+/) {
              skip = 0
              for (v in drop) {
                if (index(line, "export " v "=") == 1) {
                  skip = 1
                  break
                }
              }
              if (skip) continue
            }
          }
          print buf[i]
        }
        exit 0
      }
      if (action == "cleanup_if_empty") {
        if (last_start < 1) {
          for (i = 1; i <= n; i++) print buf[i]
          exit 0
        }
        has = 0
        for (j = last_start + 1; j <= last_end; j++) {
          if (buf[j] ~ /^export[[:space:]]+/) {
            has = 1
            break
          }
        }
        for (i = 1; i <= n; i++) del[i] = 0
        if (!has) {
          del[last_start] = 1
          del[last_start - 1] = 1
          if (last_start >= 3 && buf[last_start - 2] == "") del[last_start - 2] = 1
          for (j = last_start + 1; j <= last_end; j++) del[j] = 1
        }
        outc = 0
        for (i = 1; i <= n; i++) if (!del[i]) out[++outc] = buf[i]
        trim_print_out(out, outc)
        exit 0
      }
      if (action == "all_var_names") {
        delete seen
        for (i = 1; i <= n; i++) {
          if (is_title(buf[i]) && i >= 2 && is_sep(buf[i - 1])) {
            for (j = i + 1; j <= n; j++) {
              if (is_sep(buf[j])) break
              if (buf[j] ~ /^export[[:space:]]+[A-Za-z_][A-Za-z0-9_]*=/) {
                line = buf[j]
                sub(/^export[[:space:]]+/, "", line)
                split(line, a, "=")
                gsub(/[[:space:]]+$/, "", a[1])
                if (length(a[1]) > 0) seen[a[1]] = 1
              }
            }
          }
        }
        for (k in seen) print k
        exit 0
      }
      exit 1
    }
  ' "$f"
}

# ids 임시 파일 반영 후 셸 변수 unset
_cb_ids_apply_tmp_and_unset() {
  local ids_file="$1" _tmp="$2"
  shift 2
  mv -f "$_tmp" "$ids_file"
  local _v
  for _v in "$@"; do
    unset -v "$_v" 2>/dev/null || true
  done
}

# 최신 marker 섹션 export eval (create·일반 로드)
cb_ids_source_latest_section() {
  local f="${1:?ids file}" marker="${2:?section marker}"
  [[ -f "$f" ]] || return 1
  local _lines _line _n=0
  _lines="$(_cb_ids_section_awk "$f" "$marker" extract)" || return 1
  while IFS= read -r _line || [[ -n "$_line" ]]; do
    [[ "$_line" =~ ^export[[:space:]]+ ]] || continue
    # shellcheck source=/dev/null
    eval "$_line"
    _n=$((_n + 1))
  done <<< "$_lines"
  [[ $_n -gt 0 ]]
}

# marker가 등장한 모든 export 변수명 (delete 로드 전 stale unset)
_cb_ids_all_marker_var_names() {
  local f="${1:?ids file}" marker="${2:?section marker}"
  [[ -f "$f" ]] || return 0
  _cb_ids_section_awk "$f" "$marker" all_var_names
}

# delete — stale unset 후 최신 섹션만 eval
_cb_ids_source_latest_section_for_delete() {
  local f="${1:?ids file}" marker="${2:?section marker}"
  local _v
  while IFS= read -r _v || [[ -n "$_v" ]]; do
    [[ -n "$_v" ]] && unset -v "$_v" 2>/dev/null || true
  done < <(_cb_ids_all_marker_var_names "$f" "$marker")
  cb_ids_source_latest_section "$f" "$marker"
}

# ids에 marker·구분선 블록 존재 여부
_cb_ids_file_has_marker_sections() {
  local f="${1:?ids file}" marker="${2:?section marker}"
  [[ -f "$f" ]] || return 1
  grep -Fq "$marker" "$f" 2>/dev/null || return 1
  grep -Fq '# ----------------------------------------------------------------------' "$f" 2>/dev/null
}

# ids가 섹션 블록 형식인지 (legacy flat과 구분)
_cb_ids_file_uses_section_blocks() {
  local f="${1:?ids file}"
  [[ -f "$f" ]] || return 1
  grep -Fq '# ----------------------------------------------------------------------' "$f" 2>/dev/null
}

# delete 시작 전 🎯 삭제 대상 블록·실행 시간 안내
cb_ids_print_delete_target_block() {
  local block_label="$1" marker="$2"
  local f="${3:-${IDS_FILE:-}}"
  if [[ -z "$f" || ! -f "$f" ]]; then
    echo "🎯 삭제 대상(${block_label}): 없음"
    echo ""
    return 0
  fi
  local _ts
  _ts=$(awk -v m="$marker" '
    /^#/ && index($0, m) > 0 {
      if (match($0, /[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}/))
        last_ts = substr($0, RSTART, RLENGTH)
    }
    END { if (length(last_ts) > 0) print last_ts }
  ' "$f")
  if [[ -n "$_ts" ]]; then
    echo "🎯 삭제 대상(${block_label})"
    printf '   %-12s : %s\n' "실행 시간" "$_ts"
  else
    echo "🎯 삭제 대상(${block_label}): 없음"
  fi
}

# delete guard — ids 해당 섹션 없으면 중단 ($1=title $2=marker $3=hint $4=ids_file)
cb_delete_guard_ids_section() {
  local title="$1" marker="$2" hint="${3:-생성을 먼저 실행하세요.}"
  local f="${4:-${IDS_FILE:-}}"
  local _cause="ids에 ${title%" 삭제"} 정보가 없어 삭제 대상을 확인할 수 없습니다."

  if [[ ! -f "$f" ]]; then
    cb_delete_abort_no_ids "$title" \
      "$(basename "$f") 파일이 존재하지 않습니다." "$hint"
    return 1
  fi

  if _cb_ids_file_has_marker_sections "$f" "$marker"; then
    if _cb_ids_source_latest_section_for_delete "$f" "$marker"; then
      return 0
    fi
    cb_delete_abort_no_ids "$title" "$_cause" "$hint"
    return 1
  fi

  # 섹션 형식인데 해당 marker 없음 · 빈 템플릿(export 없음) → 중단
  if _cb_ids_file_uses_section_blocks "$f" \
    || ! grep -qE '^[[:space:]]*export[[:space:]]+' "$f" 2>/dev/null; then
    cb_delete_abort_no_ids "$title" "$_cause" "$hint"
    return 1
  fi

  # legacy flat — 구분선 없이 export만 있는 구형 ids
  # shellcheck source=/dev/null
  source "$f"
  return 0
}

# 최신 섹션에서 지정 export 줄 제거
cb_ids_remove_from_latest_section() {
  local ids_file="${1:-}" marker="${2:-}"
  shift 2
  [[ -n "$ids_file" && -f "$ids_file" && -n "$marker" ]] || return 0
  [[ $# -gt 0 ]] || return 0
  local _tmp
  local -a _vnames=("$@")
  _tmp="$(mktemp "${ids_file}.cb_ids_rmsec.XXXXXX" 2>/dev/null)" || _tmp="${ids_file}.cb_ids_rmsec.$$"
  _cb_ids_section_awk "$ids_file" "$marker" rewrite "${_vnames[@]}" > "$_tmp"
  _cb_ids_apply_tmp_and_unset "$ids_file" "$_tmp" "${_vnames[@]}"
}

# 최신 섹션 export가 비면 헤더·구분선 제거
cb_ids_cleanup_latest_section_if_empty() {
  local f="${1:-}" marker="${2:-}"
  [[ -n "$f" && -f "$f" && -n "$marker" ]] || return 0
  local _tmp
  _tmp="$(mktemp "${f}.cb_ids_latest_empty.XXXXXX" 2>/dev/null)" || _tmp="${f}.cb_ids_latest_empty.$$"
  _cb_ids_section_awk "$f" "$marker" cleanup_if_empty > "$_tmp"
  mv -f "$_tmp" "$f"
}

# ── Contrabass create 보조 ──────────────────────────────────────────────────

# ids 파일에 섹션 헤더(최초 1회)·export 줄 append (create 공통)
# $1=marker(헤더 문구) $2=header_flag_var 이름  $3..=export할 변수명
# IDS_FILE(또는 CB_IDS_FILE) 사용. 빈 값·"null"은 skip.
cb_append_ids_exports_incremental() {
  local marker="${1:?section marker}"
  local header_flag_name="${2:?header flag var name}"
  shift 2
  local ids_file="${CB_IDS_FILE:-${IDS_FILE:-}}"
  [[ -n "$ids_file" ]] || return 0
  local var _v
  mkdir -p "$(dirname "$ids_file")"
  if [[ "${!header_flag_name:-0}" -eq 0 ]]; then
    echo "" >> "$ids_file"
    echo "# ----------------------------------------------------------------------" >> "$ids_file"
    echo "# ${marker} $(date '+%Y-%m-%d %H:%M:%S')" >> "$ids_file"
    printf -v "$header_flag_name" '%s' 1
  fi
  for var in "$@"; do
    _v="${!var-}"
    [[ -z "$_v" || "$_v" == "null" ]] && continue
    printf 'export %s=%q\n' "$var" "$_v" >> "$ids_file"
  done
}

# ids 파일 전역에서 지정 export 줄만 제거 (flat rewrite, shell unset 없음)
# $1=ids 파일 경로  $2..=제거할 변수명
cb_ids_flat_drop_exports() {
  local f="${1:-}"
  shift
  [[ -n "$f" && -f "$f" && $# -gt 0 ]] || return 0
  local _tmp _line _v _skip
  _tmp="$(mktemp "${f}.cb_ids_flat.XXXXXX" 2>/dev/null)" || _tmp="${f}.cb_ids_flat.$$"
  : > "$_tmp"
  while IFS= read -r _line || [[ -n "$_line" ]]; do
    _skip=0
    for _v in "$@"; do
      if [[ "$_line" == "export ${_v}="* ]]; then
        _skip=1
        break
      fi
    done
    [[ "$_skip" -eq 1 ]] && continue
    printf '%s\n' "$_line" >> "$_tmp"
  done < "$f"
  mv -f "$_tmp" "$f"
}

# 다른 스크립트가 덮어쓴 사전조건 ids 재적용
cb_reload_precondition_shared_ids() {
  local f="${IDS_FILE:-}"
  [[ -f "$f" ]] || return 0
  if cb_ids_source_latest_section "$f" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}"; then
    return 0
  fi
  # legacy flat: 변수별 마지막 export
  local -a _keys=(
    SG_ID SG_NAME FLAVOR_ID FLAVOR_NAME KEYPAIR_NAME
    DHCP_NETWORK_ID DHCP_NETWORK_NAME STATIC_NETWORK_ID STATIC_NETWORK_NAME
    DHCP_SUBNET_ID DHCP_SUBNET_NAME STATIC_SUBNET_ID STATIC_SUBNET_NAME
    MIG_FLAVOR_ID MIG_FLAVOR_NAME NONSTOP_FLAVOR_ID NONSTOP_FLAVOR_NAME
    ROUTER_ID ROUTER_NAME PORT_ID PORT_NAME STATIC_PORT_IP ADDITIONAL_PORT_ID ADDITIONAL_PORT_NAME
    QA_VOLUME_TYPE_ID QA_VOLUME_TYPE_NAME
    VOLUME_GROUP_TYPE_ID VOLUME_GROUP_TYPE_NAME VOLUME_GROUP_ID VOLUME_GROUP_NAME
    CUSTOMER_VOL_TYPE_ID CUSTOMER_VOL_TYPE_NAME
  )
  local k line
  for k in "${_keys[@]}"; do
    line=$(grep "^export ${k}=" "$f" 2>/dev/null | tail -1) || continue
    [[ -z "$line" ]] && continue
    # shellcheck source=/dev/null
    eval "$line"
  done
}

# CUSTOMER 볼륨 타입 없으면 QA 사전조건 VOLUME_TYPE_* 로 대체
cb_resolve_volume_type_from_precondition() {
  if [[ -z "${CUSTOMER_VOL_TYPE_ID:-}" || "$CUSTOMER_VOL_TYPE_ID" == "null" ]]; then
    if [[ -n "${VOLUME_TYPE_ID:-}" && "$VOLUME_TYPE_ID" != "null" ]]; then
      export CUSTOMER_VOL_TYPE_ID="$VOLUME_TYPE_ID"
      export CUSTOMER_VOL_TYPE_NAME="${VOLUME_TYPE_NAME:-$VOLUME_TYPE_ID}"
    fi
  fi

  if [[ -z "${CUSTOMER_VOL_TYPE_ID:-}" || "$CUSTOMER_VOL_TYPE_ID" == "null" ]]; then
    if [[ -n "${QA_VOLUME_TYPE_ID:-}" && "$QA_VOLUME_TYPE_ID" != "null" ]]; then
      export VOLUME_TYPE_ID="$QA_VOLUME_TYPE_ID"
      export VOLUME_TYPE_NAME="${QA_VOLUME_TYPE_NAME:-$VOLUME_TYPE_ID}"
      if [[ "${CB_RESOLVE_VOLUME_TYPE_QUIET:-}" != "1" ]]; then
        echo "ℹ️ CUSTOMER 볼륨 타입 미지정"
        echo "✅ QA 사전조건 볼륨 타입 사용: ${VOLUME_TYPE_NAME} (${VOLUME_TYPE_ID})"
        echo ""
      fi
    fi
  else
    export VOLUME_TYPE_ID="$CUSTOMER_VOL_TYPE_ID"
    export VOLUME_TYPE_NAME="${CUSTOMER_VOL_TYPE_NAME:-$CUSTOMER_VOL_TYPE_ID}"
    if [[ -z "${VOLUME_TYPE_NAME:-}" || "$VOLUME_TYPE_NAME" == "null" ]]; then
      export VOLUME_TYPE_NAME="${QA_VOLUME_TYPE_NAME:-$VOLUME_TYPE_ID}"
    fi
  fi
}
