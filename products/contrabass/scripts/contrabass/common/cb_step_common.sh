#!/bin/bash
# cb_step_common.sh — 생성·삭제 시나리오 공통 (로그 tee·요약·ids). 선행: cb_common.sh, lib/ui.sh

# 자동화 리소스 이름 접두사 반환 (기본 CB_RES_PREFIX 또는 bqa-)
cb_res_prefix() {
  printf '%s' "${CB_RES_PREFIX:-bqa-}"
}

# 접두사를 붙인 리소스 이름 반환
cb_res_name() {
  printf '%s%s' "$(cb_res_prefix)" "$1"
}

# 로그 파일에 [INIT]/[RUN] 헤더와 구분선 기록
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

# tee 리다이렉트 활성 여부
CB_STEP_LOG_TEE_ACTIVE=
CB_STEP_LOG_FILE=

# 로그 파일에서 ANSI 이스케이프·캐리지리턴 제거 (lib/logger.sh end_logging 과 동일)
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

# stdout을 로그·터미널에 tee ($2=stderr 이면 stderr도 로그에 tee, 아니면 stderr는 터미널만)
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

# stdout·stderr를 fd 3·4(원래 터미널)로 복원 후 로그에서 ANSI 제거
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

# 테스트 중 쌓인 터미널·stdin 입력 줄 제거 (메뉴 read 가 빈 Select 로 연속 실행되는 것 방지)
_cb_step_tty_drain_pending() {
  local _line
  if [[ -r /dev/tty ]]; then
    while IFS= read -r -t 0.001 _line </dev/tty 2>/dev/null; do :; done
  fi
  while IFS= read -r -t 0.001 _line 2>/dev/null; do :; done
}

# 터미널에서 프롬프트 출력 후 한 줄 입력 ($2=변수명, 기본 REPLY)
cb_step_read_prompt() {
  local prompt="$1" var="${2:-REPLY}"
  if [[ -r /dev/tty ]]; then
    printf '%s' "$prompt" >/dev/tty
    IFS= read -r "$var" </dev/tty
  else
    read -rp "$prompt" "$var"
  fi
}

# 시나리오 종료 후 Enter 대기 (배치 중간은 생략, CB_BATCH_FINAL_STEP=1 만 대기)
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

# env 오류 등 조기 종료 시 메뉴 복귀용 Enter (tee 활성이면 먼저 복구)
cb_step_read_enter_to_continue() {
  _cb_step_pause_for_menu "${1:-Press Enter to continue... }"
}

# 시나리오 마지막: 요약 출력 → tee 복구 → Enter
cb_step_log_finish_with_summary() {
  cb_step_emit_summary "$@"
  cb_step_log_restore_stdout
  _cb_step_pause_for_menu
}

# 결과 요약용 thick 구분선 (ui_divider 없으면 ASCII 대체)
_cb_step_divider_thick() {
  if declare -F ui_divider >/dev/null 2>&1; then
    ui_divider thick
  else
    printf '%*s\n' 70 '' | tr ' ' '━'
  fi
}

# try_step 집계 결과 블록 ($1~6: 시작시각·표시시각·제목·total·pass·fail, $7 skip, 이후 실패 step명)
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
  echo "📊 CONTRABASS 자동화 테스트 결과"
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

# 파일·stdin 줄 역순 출력 (tac 없으면 awk)
_cb_ids_tac() {
  if [[ $# -gt 0 ]]; then
    if command -v tac >/dev/null 2>&1; then
      tac "$1"
    else
      awk '{a[NR]=$0} END{for(i=NR;i>=1;i--) print a[i]}' "$1"
    fi
  elif command -v tac >/dev/null 2>&1; then
    tac
  else
    awk '{a[NR]=$0} END{for(i=NR;i>=1;i--) print a[i]}'
  fi
}

# ids 파일에서 지정 변수별 마지막 export 한 줄 제거 후 셸 변수 unset
cb_ids_remove_last_exports_for_vars() {
  local ids_file="${1:-}"
  shift
  [[ -n "$ids_file" && -f "$ids_file" ]] || return 0
  [[ $# -gt 0 ]] || return 0
  local _tmp
  local -a _vnames=("$@")
  _tmp="$(mktemp "${ids_file}.cb_ids_rmlast.XXXXXX" 2>/dev/null)" || _tmp="${ids_file}.cb_ids_rmlast.$$"
  _cb_ids_tac "$ids_file" | awk -v vargs="$*" '
    BEGIN {
      n = split(vargs, va, /[[:space:]]+/)
      for (i = 1; i <= n; i++) {
        if (length(va[i]) > 0) need[va[i]] = 1
      }
    }
    {
      matched = 0
      for (i = 1; i <= n; i++) {
        v = va[i]
        if (length(v) < 1) continue
        if (need[v] != 1) continue
        if (index($0, "export " v "=") == 1) {
          need[v] = 0
          matched = 1
          break
        }
      }
      if (!matched) print
    }
  ' | _cb_ids_tac > "$_tmp"
  mv -f "$_tmp" "$ids_file"
  for _v in "${_vnames[@]}"; do
    unset -v "$_v" 2>/dev/null || true
  done
}

# ids에서 export 없는 섹션의 구분선·제목·앞 빈 줄 제거 ($2: 섹션 marker 문자열)
cb_ids_cleanup_empty_section_headers() {
  local f="${1:-}" marker="${2:-}"
  [[ -n "$f" && -f "$f" && -n "$marker" ]] || return 0
  local _tmp
  _tmp="$(mktemp "${f}.cb_ids_hdr.XXXXXX" 2>/dev/null)" || _tmp="${f}.cb_ids_hdr.$$"
  awk -v marker="$marker" '
    function is_sep(l) { return (l ~ /^#[[:space:]]+-{20,}[[:space:]]*$/) }
    function is_title(l) { return (index(l, "#") == 1 && index(l, marker) > 0) }
    { buf[++n] = $0 }
    END {
      if (n < 1) exit 0
      for (i = 1; i <= n; i++) del[i] = 0
      for (t = 1; t <= n; t++) {
        if (!is_title(buf[t]) || t < 2 || !is_sep(buf[t - 1])) continue
        nextsep = 0
        for (j = t + 1; j <= n; j++) {
          if (is_sep(buf[j])) { nextsep = j; break }
        }
        end = (nextsep > 0 ? nextsep - 1 : n)
        has = 0
        for (j = t + 1; j <= end; j++) {
          if (index(buf[j], "export ") == 1) { has = 1; break }
        }
        if (has) continue
        del[t] = 1
        del[t - 1] = 1
        if (t >= 3 && buf[t - 2] == "") del[t - 2] = 1
      }
      outc = 0
      for (i = 1; i <= n; i++) if (!del[i]) out[++outc] = buf[i]
      a = 1
      while (a <= outc && out[a] == "") a++
      b = outc
      while (b >= a && out[b] == "") b--
      if (a > b) exit 0
      for (i = a; i <= b; i++) print out[i]
    }
  ' "$f" > "$_tmp"
  mv -f "$_tmp" "$f"
}

# ids.contrabass.env 에 기록된 사전조건 공유 변수를 셸에 재적용 (Keystone 등이 SG_NAME 등을 덮어쓴 뒤 복구)
cb_reload_precondition_shared_ids() {
  local f="${IDS_FILE:-}"
  [[ -f "$f" ]] || return 0
  local -a _keys=(
    SG_ID SG_NAME FLAVOR_ID FLAVOR_NAME KEYPAIR_NAME
    DHCP_NETWORK_ID DHCP_NETWORK_NAME STATIC_NETWORK_ID STATIC_NETWORK_NAME
    DHCP_SUBNET_ID DHCP_SUBNET_NAME STATIC_SUBNET_ID STATIC_SUBNET_NAME
    MIG_FLAVOR_ID MIG_FLAVOR_NAME NONSTOP_FLAVOR_ID NONSTOP_FLAVOR_NAME
    ROUTER_ID ROUTER_NAME PORT_ID PORT_NAME STATIC_PORT_IP ADDITIONAL_PORT_ID ADDITIONAL_PORT_NAME
    QA_VOLUME_TYPE_ID QA_VOLUME_TYPE_NAME
  )
  local k line
  for k in "${_keys[@]}"; do
    line=$(grep -m1 -E "^export[[:space:]]+${k}=" "$f" 2>/dev/null) || continue
    # shellcheck source=/dev/null
    eval "$line"
  done
}

# CUSTOMER 볼륨 타입 없으면 QA·사전조건 값으로 VOLUME_TYPE_* export
cb_resolve_volume_type_from_precondition() {
  if [[ -z "${CUSTOMER_VOLUME_TYPE_ID:-}" || "$CUSTOMER_VOLUME_TYPE_ID" == "null" ]]; then
    if [[ -n "${VOLUME_TYPE_ID:-}" && "$VOLUME_TYPE_ID" != "null" ]]; then
      export CUSTOMER_VOLUME_TYPE_ID="$VOLUME_TYPE_ID"
      export CUSTOMER_VOLUME_TYPE_NAME="${VOLUME_TYPE_NAME:-$VOLUME_TYPE_ID}"
    fi
  fi
  if [[ -z "${QA_VOLUME_TYPE_ID:-}" || "$QA_VOLUME_TYPE_ID" == "null" ]]; then
    if [[ -n "${PRECONDITION_VOLUME_TYPE_ID:-}" && "$PRECONDITION_VOLUME_TYPE_ID" != "null" ]]; then
      export QA_VOLUME_TYPE_ID="$PRECONDITION_VOLUME_TYPE_ID"
      export QA_VOLUME_TYPE_NAME="${PRECONDITION_VOLUME_TYPE_NAME:-$QA_VOLUME_TYPE_ID}"
    fi
  fi

  if [[ -z "${CUSTOMER_VOLUME_TYPE_ID:-}" || "$CUSTOMER_VOLUME_TYPE_ID" == "null" ]]; then
    if [[ -n "${QA_VOLUME_TYPE_ID:-}" && "$QA_VOLUME_TYPE_ID" != "null" ]]; then
      export VOLUME_TYPE_ID="$QA_VOLUME_TYPE_ID"
      export VOLUME_TYPE_NAME="${QA_VOLUME_TYPE_NAME:-$VOLUME_TYPE_ID}"
      if [[ "${CB_RESOLVE_VOLUME_TYPE_QUIET:-}" != "1" ]]; then
        echo "ℹ️  CUSTOMER 볼륨 타입 미지정"
        echo "   → QA 사전조건 볼륨 타입 사용: ${VOLUME_TYPE_NAME} (${VOLUME_TYPE_ID})"
        echo ""
      fi
    fi
  else
    export VOLUME_TYPE_ID="$CUSTOMER_VOLUME_TYPE_ID"
    export VOLUME_TYPE_NAME="${CUSTOMER_VOLUME_TYPE_NAME:-$CUSTOMER_VOLUME_TYPE_ID}"
    if [[ -z "${VOLUME_TYPE_NAME:-}" || "$VOLUME_TYPE_NAME" == "null" ]]; then
      export VOLUME_TYPE_NAME="${QA_VOLUME_TYPE_NAME:-$VOLUME_TYPE_ID}"
    fi
  fi
}
