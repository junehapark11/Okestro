#!/bin/bash
# 생성·삭제 시나리오 공통 (로그 tee·요약·ids). 선행: cb_common.sh, lib/ui.sh

# 리소스 이름 Prefix (CB_RES_PREFIX 또는 bqa-)
cb_res_prefix() {
  local p="${CB_RES_PREFIX:-bqa-}"
  [[ -z "$p" ]] && p="bqa-"
  [[ "$p" != *- ]] && p="${p}-"
  printf '%s' "$p"
}

# 로그 파일 [INIT]/[RUN] 헤더 기록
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

# tee 로그 fd·활성 플래그
CB_STEP_LOG_TEE_ACTIVE=
CB_STEP_LOG_FILE=

# 로그 파일 ANSI·CR 제거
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

# stdout/stderr tee 시작 ($2=stderr 이면 stderr도 로그)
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

# stdin/tty 잔여 입력 비우기
_cb_step_tty_drain_pending() {
  local _line
  if [[ -r /dev/tty ]]; then
    while IFS= read -r -t 0.001 _line </dev/tty 2>/dev/null; do :; done
  fi
  while IFS= read -r -t 0.001 _line 2>/dev/null; do :; done
}

# 터미널 프롬프트 한 줄 입력
cb_step_read_prompt() {
  local prompt="$1" var="${2:-REPLY}"
  if [[ -r /dev/tty ]]; then
    printf '%s' "$prompt" >/dev/tty
    IFS= read -r "$var" </dev/tty
  else
    read -rp "$prompt" "$var"
  fi
}

# Enter 대기 (배치 중간 단계는 생략)
_cb_step_pause_for_menu() {
  local prompt="${1:-Press Enter to continue... }"
  [[ "${CB_STEP_LOG_TEE_ACTIVE:-}" == "1" ]] && cb_step_log_restore_stdout
  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" == "1" || "${CB_BATCH_DELETE_RESOURCES:-}" == "1" ]]; then
    [[ "${CB_BATCH_FINAL_STEP:-}" == "1" ]] || return 0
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

# 조기 종료 후 Enter 대기
cb_step_read_enter_to_continue() {
  _cb_step_pause_for_menu "${1:-Press Enter to continue... }"
}

# 요약 출력·tee 복구·Enter
cb_step_log_finish_with_summary() {
  cb_step_emit_summary "$@"
  cb_step_log_restore_stdout
  _cb_step_pause_for_menu
}

# thick 구분선
_cb_step_divider_thick() {
  if declare -F ui_divider >/dev/null 2>&1; then
    ui_divider thick
  else
    printf '%*s\n' 70 '' | tr ' ' '━'
  fi
}

# try_step 집계 결과 요약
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

  _cb_step_divider_thick
  echo "📊 ${CB_STEP_PRODUCT_LABEL:-CONTRABASS} 자동화 테스트 결과"
  _cb_step_divider_thick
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
  echo ""
}

# ids.contrabass.env 섹션 헤더 marker
CB_IDS_SECTION_MARKER_PRECONDITIONS='사전조건 리소스 (단계 성공 시 기록)'
CB_IDS_SECTION_MARKER_NOVA='Nova 리소스 (단계 성공 시 기록)'
CB_IDS_SECTION_MARKER_CINDER='Cinder 리소스 (단계 성공 시 기록)'
CB_IDS_SECTION_MARKER_KEYSTONE='Keystone 쿼터 테스트 리소스 (단계 성공 시 기록)'
CB_IDS_SECTION_MARKER_SWIFT='Swift 리소스 (단계 성공 시 기록)'
CB_IDS_SECTION_MARKER_OCTAVIA='Octavia 리소스 (단계 성공 시 기록)'
CB_IDS_SECTION_MARKER_BARBICAN='Barbican 리소스 (단계 성공 시 기록)'

# 최신 ids 섹션 awk (action: extract|rewrite|cleanup_if_empty)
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

# ids 임시 파일 반영 후 변수 unset
_cb_ids_apply_tmp_and_unset() {
  local ids_file="$1" _tmp="$2"
  shift 2
  mv -f "$_tmp" "$ids_file"
  local _v
  for _v in "$@"; do
    unset -v "$_v" 2>/dev/null || true
  done
}

# 최신 섹션 export를 셸에 eval ($1=파일 $2=marker)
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

# marker 섹션(전체 run)에 등장한 export 변수명 — 삭제 로드 전 stale unset 용
_cb_ids_all_marker_var_names() {
  local f="${1:?ids file}" marker="${2:?section marker}"
  [[ -f "$f" ]] || return 0
  _cb_ids_section_awk "$f" "$marker" all_var_names
}

# delete 전용 — marker 변수 stale unset 후 최신 블록만 eval (create는 cb_ids_source_latest_section)
_cb_ids_source_latest_section_for_delete() {
  local f="${1:?ids file}" marker="${2:?section marker}"
  local _v
  while IFS= read -r _v || [[ -n "$_v" ]]; do
    [[ -n "$_v" ]] && unset -v "$_v" 2>/dev/null || true
  done < <(_cb_ids_all_marker_var_names "$f" "$marker")
  cb_ids_source_latest_section "$f" "$marker"
}

_cb_ids_file_has_marker_sections() {
  local f="${1:?ids file}" marker="${2:?section marker}"
  [[ -f "$f" ]] || return 1
  grep -Fq "$marker" "$f" 2>/dev/null || return 1
  grep -Fq '# ----------------------------------------------------------------------' "$f" 2>/dev/null
}

# Contrabass·Ceph delete 공통 — 🎯 삭제 대상 블록 안내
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
  echo ""
}

# delete 시작 — ids 파일·최신 섹션 로드 (없으면 SKIP, 1 반환)
# $1=tc_id $2=title $3=marker $4=hint $5=ids_file(선택)
cb_delete_guard_ids_section() {
  local tc_id="$1" title="$2" marker="$3" hint="${4:-생성을 먼저 실행하세요.}"
  local f="${5:-${IDS_FILE:-}}"

  if [[ ! -f "$f" ]]; then
    cb_delete_skip_no_ids "$tc_id" "$title" \
      "$(basename "$f") 파일이 존재하지 않습니다." "$hint"
    return 1
  fi

  if _cb_ids_file_has_marker_sections "$f" "$marker"; then
    if ! _cb_ids_source_latest_section_for_delete "$f" "$marker"; then
      cb_delete_skip_no_ids "$tc_id" "$title" \
        "ids에 해당 블록이 없습니다." "$hint"
      return 1
    fi
    return 0
  fi

  # legacy flat ids
  # shellcheck source=/dev/null
  source "$f"
  return 0
}

# 최신 섹션에서 지정 export 제거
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

# 최신 섹션 export 없으면 헤더·구분선 제거
cb_ids_cleanup_latest_section_if_empty() {
  local f="${1:-}" marker="${2:-}"
  [[ -n "$f" && -f "$f" && -n "$marker" ]] || return 0
  local _tmp
  _tmp="$(mktemp "${f}.cb_ids_latest_empty.XXXXXX" 2>/dev/null)" || _tmp="${f}.cb_ids_latest_empty.$$"
  _cb_ids_section_awk "$f" "$marker" cleanup_if_empty > "$_tmp"
  mv -f "$_tmp" "$f"
}

# 최신 사전조건 블록 셸 재적용 (다른 스크립트가 덮어쓴 변수 복구)
cb_reload_precondition_shared_ids() {
  local f="${IDS_FILE:-}"
  [[ -f "$f" ]] || return 0
  if cb_ids_source_latest_section "$f" "${CB_IDS_SECTION_MARKER_PRECONDITIONS}"; then
    return 0
  fi
  # 섹션 헤더 없는 ids: 변수별 마지막 export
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

# CUSTOMER 없으면 QA 사전조건으로 VOLUME_TYPE_* 설정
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
