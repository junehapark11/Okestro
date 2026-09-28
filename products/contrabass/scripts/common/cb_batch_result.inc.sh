#!/bin/bash
# 일괄 생성/삭제 CLI 결과 취합 — reset/record/finish.
# 선행: lib/ui.sh (ui_divider), cb_step_common.sh (_cb_step_pause_for_menu).

[[ "${CB_BATCH_RESULT_INC_LOADED:-}" == "1" ]] && return 0
CB_BATCH_RESULT_INC_LOADED=1

CB_BATCH_RES_MODE=
CB_BATCH_RES_START=
CB_BATCH_RES_STARTED_COMPACT=
declare -ag CB_BATCH_RES_PLANNED=()
declare -ag CB_BATCH_RES_KEYS=()
declare -ag CB_BATCH_RES_TOTAL=()
declare -ag CB_BATCH_RES_PASS=()
declare -ag CB_BATCH_RES_FAIL=()
declare -ag CB_BATCH_RES_SKIP=()
declare -ag CB_BATCH_RES_STATUS=()
declare -ag CB_BATCH_RES_FAILED=()

# 시나리오 제목 → 서비스 키
_cb_batch_result_key_from_title() {
  local tl="${1,,}"
  case "$tl" in
    *사전조건*|*precondition*) printf '%s' "preconditions" ;;
    *nova*) printf '%s' "nova" ;;
    *cinder*) printf '%s' "cinder" ;;
    *keystone*) printf '%s' "keystone" ;;
    *swift*) printf '%s' "swift" ;;
    *octavia*) printf '%s' "octavia" ;;
    *barbican*) printf '%s' "barbican" ;;
    *) printf '%s' "${1%%[[:space:]]*}" ;;
  esac
}

# 서비스 키 → 배열 인덱스
_cb_batch_result_index_of_key() {
  local want="$1" i
  for i in "${!CB_BATCH_RES_KEYS[@]}"; do
    if [[ "${CB_BATCH_RES_KEYS[$i]}" == "$want" ]]; then
      printf '%s' "$i"
      return 0
    fi
  done
  return 1
}

# 기존 행 집계·상태·실패목록 갱신
_cb_batch_result_set_row() {
  local idx="$1" total="$2" success="$3" fail="$4" skip="$5" status="$6" blob="$7"
  CB_BATCH_RES_TOTAL[$idx]="$total"
  CB_BATCH_RES_PASS[$idx]="$success"
  CB_BATCH_RES_FAIL[$idx]="$fail"
  CB_BATCH_RES_SKIP[$idx]="$skip"
  CB_BATCH_RES_STATUS[$idx]="$status"
  CB_BATCH_RES_FAILED[$idx]="$blob"
}

# 서비스 결과 행 append
_cb_batch_result_append_row() {
  CB_BATCH_RES_KEYS+=("$1")
  CB_BATCH_RES_TOTAL+=("$2")
  CB_BATCH_RES_PASS+=("$3")
  CB_BATCH_RES_FAIL+=("$4")
  CB_BATCH_RES_SKIP+=("$5")
  CB_BATCH_RES_STATUS+=("$6")
  CB_BATCH_RES_FAILED+=("$7")
}

# 미실행 서비스. Total·SKIP 은 SKIP 으로 기록한 TC 수.
# emit 의 mark_not_run 은 이미 있는 키를 다시 넣지 않는다.
cb_batch_result_note_not_run() {
  local key="$1" n="${2:-0}"
  [[ -n "${CB_BATCH_RES_MODE:-}" ]] || return 0
  [[ "$n" =~ ^[0-9]+$ ]] || n=0
  _cb_batch_result_index_of_key "$key" >/dev/null 2>&1 && return 0
  _cb_batch_result_append_row "$key" "$n" 0 0 "$n" "NOT_RUN" ""
}

# 미실행 planned → NOT_RUN 행
_cb_batch_result_mark_not_run() {
  local k
  for k in "${CB_BATCH_RES_PLANNED[@]}"; do
    [[ -n "$k" ]] || continue
    _cb_batch_result_index_of_key "$k" >/dev/null 2>&1 && continue
    _cb_batch_result_append_row "$k" 0 0 0 0 "NOT_RUN" ""
  done
}

# planned 순 출력 인덱스 → CB_BATCH_RES_ORDER
_cb_batch_result_build_order() {
  local -a seen=()
  local k idx i
  CB_BATCH_RES_ORDER=()
  for k in "${CB_BATCH_RES_PLANNED[@]}"; do
    if idx="$(_cb_batch_result_index_of_key "$k")"; then
      CB_BATCH_RES_ORDER+=("$idx")
      seen[$idx]=1
    fi
  done
  for i in "${!CB_BATCH_RES_KEYS[@]}"; do
    [[ -n "${seen[$i]:-}" ]] && continue
    CB_BATCH_RES_ORDER+=("$i")
  done
}

# Status → ANSI 색
_cb_batch_result_status_color() {
  case "$1" in
    OK) printf '%s' "${GREEN:-}" ;;
    FAIL) printf '%s' "${RED:-}" ;;
    NOT_RUN|PARTIAL) printf '%s' "${YELLOW:-}" ;;
    *) printf '%s' "${NC:-}" ;;
  esac
}

# 표 indent(3) + thin 구분선
_cb_batch_result_table_rule() {
  printf '   '
  ui_divider thin "$1"
}

# 서비스 결과 표 한 행
_cb_batch_result_print_row() {
  local name="$1" total="$2" pass="$3" fail="$4" skip="$5" status="$6"
  local kw="$7" nw="$8" sw="$9"
  printf '   %-*s  %*s  %*s  %*s  %*s  %b%*s%b\n' \
    "$kw" "$name" \
    "$nw" "$total" "$nw" "$pass" "$nw" "$fail" "$nw" "$skip" \
    "$(_cb_batch_result_status_color "$status")" "$sw" "$status" "${NC:-}"
}

# 배치 취합 초기화 ($1=mode $2=start_epoch $3..=planned keys)
cb_batch_result_reset() {
  local mode="$1" start="$2"
  shift 2
  CB_BATCH_RES_MODE="$mode"
  CB_BATCH_RES_START="${start:-$(date +%s)}"
  CB_BATCH_RES_STARTED_COMPACT="$(date '+%Y-%m-%d %H:%M:%S')"
  CB_BATCH_RES_PLANNED=("$@")
  CB_BATCH_RES_KEYS=()
  CB_BATCH_RES_TOTAL=()
  CB_BATCH_RES_PASS=()
  CB_BATCH_RES_FAIL=()
  CB_BATCH_RES_SKIP=()
  CB_BATCH_RES_STATUS=()
  CB_BATCH_RES_FAILED=()
  CB_BATCH_RES_ORDER=()
}

# 서비스 요약 → 배치 레지스트리 (cb_step_emit_summary 와 동일 인자)
cb_batch_result_record() {
  [[ "${CB_BATCH_CREATE_RESOURCES:-}" == "1" || "${CB_BATCH_DELETE_RESOURCES:-}" == "1" ]] || return 0
  [[ -n "${CB_BATCH_RES_MODE:-}" ]] || return 0

  local scenario_title="$3" total="$4" success="$5" fail="$6"
  shift 6
  local skip=0
  if [[ $# -gt 0 && "$1" =~ ^[0-9]+$ ]]; then
    skip="$1"
    shift
  fi

  local key status="OK" blob="" idx
  key="$(_cb_batch_result_key_from_title "$scenario_title")"
  [[ -n "$key" ]] || return 0
  ((fail > 0)) && status="FAIL"

  if ((${#} > 0)); then
    local IFS=$'\x1e'
    blob="${*}"
    unset IFS
  fi

  if idx="$(_cb_batch_result_index_of_key "$key")"; then
    _cb_batch_result_set_row "$idx" "$total" "$success" "$fail" "$skip" "$status" "$blob"
  else
    _cb_batch_result_append_row "$key" "$total" "$success" "$fail" "$skip" "$status" "$blob"
  fi
}

# 취합 스코어보드 출력 후 Enter
cb_batch_result_emit() {
  [[ -n "${CB_BATCH_RES_MODE:-}" ]] || return 0

  _cb_batch_result_mark_not_run
  ((${#CB_BATCH_RES_KEYS[@]} > 0)) || {
    CB_BATCH_RES_MODE=
    return 0
  }
  _cb_batch_result_build_order

  local end_time elapsed hours minutes seconds
  end_time=$(date +%s)
  elapsed=$((end_time - ${CB_BATCH_RES_START:-end_time}))
  ((elapsed < 0)) && elapsed=0
  hours=$((elapsed / 3600))
  minutes=$(((elapsed % 3600) / 60))
  seconds=$((elapsed % 60))

  local mode_label services_line="" fs="" k
  case "${CB_BATCH_RES_MODE}" in
    CREATE) mode_label="CREATE (일괄)" ;;
    DELETE) mode_label="DELETE (일괄)" ;;
    *) mode_label="${CB_BATCH_RES_MODE} (일괄)" ;;
  esac
  for k in "${CB_BATCH_RES_PLANNED[@]}"; do
    services_line+="${fs}${k}"
    fs=" → "
  done
  [[ -z "$services_line" ]] && services_line="(recorded only)"

  # 열 너비·합계·전체 Status
  local -i sum_t=0 sum_p=0 sum_f=0 sum_s=0 kw=18 nw=8 sw=10
  local i overall="OK" idx
  for i in "${!CB_BATCH_RES_KEYS[@]}"; do
    ((${#CB_BATCH_RES_KEYS[$i]} > kw)) && kw=${#CB_BATCH_RES_KEYS[$i]}
    sum_t+=${CB_BATCH_RES_TOTAL[$i]:-0}
    sum_p+=${CB_BATCH_RES_PASS[$i]:-0}
    sum_f+=${CB_BATCH_RES_FAIL[$i]:-0}
    sum_s+=${CB_BATCH_RES_SKIP[$i]:-0}
    case "${CB_BATCH_RES_STATUS[$i]}" in
      FAIL) overall="FAIL" ;;
      NOT_RUN) [[ "$overall" == "OK" ]] && overall="PARTIAL" ;;
    esac
  done
  ((kw < 18)) && kw=18
  [[ "$overall" != "FAIL" && $sum_f -gt 0 ]] && overall="FAIL"

  : "${GREEN:=}" "${RED:=}" "${YELLOW:=}" "${BLUE:=}" "${NC:=}"
  local -i table_w=$((kw + nw * 4 + sw + 10))

  echo
  ui_divider thick --color cyan
  echo "📚 ${CB_STEP_PRODUCT_LABEL:-CONTRABASS} 배치 테스트 결과"
  ui_divider thick --color cyan
  echo ""
  echo "📋 테스트 정보"
  printf '   %-11s : %b%s%b\n' "Mode" "$BLUE" "$mode_label" "$NC"
  printf '   %-11s : %s\n' "Started at" "${CB_BATCH_RES_STARTED_COMPACT:-}"
  printf '   %-11s : %02d:%02d:%02d\n' "Duration" "$hours" "$minutes" "$seconds"
  printf '   %-11s : %s\n' "Services" "$services_line"
  echo ""
  echo "📈 서비스별 결과"
  _cb_batch_result_print_row "Service" "Total" "PASS" "FAIL" "SKIP" "Status" "$kw" "$nw" "$sw"
  _cb_batch_result_table_rule "$table_w"

  for idx in "${CB_BATCH_RES_ORDER[@]}"; do
    _cb_batch_result_print_row \
      "${CB_BATCH_RES_KEYS[$idx]}" \
      "${CB_BATCH_RES_TOTAL[$idx]}" \
      "${CB_BATCH_RES_PASS[$idx]}" \
      "${CB_BATCH_RES_FAIL[$idx]}" \
      "${CB_BATCH_RES_SKIP[$idx]}" \
      "${CB_BATCH_RES_STATUS[$idx]}" \
      "$kw" "$nw" "$sw"
  done

  _cb_batch_result_table_rule "$table_w"
  _cb_batch_result_print_row "TOTAL" "$sum_t" "$sum_p" "$sum_f" "$sum_s" "$overall" "$kw" "$nw" "$sw"

  # 서비스별 실패 스텝 목록
  local any_fail=0 step
  for idx in "${CB_BATCH_RES_ORDER[@]}"; do
    [[ -n "${CB_BATCH_RES_FAILED[$idx]:-}" ]] || continue
    if ((any_fail == 0)); then
      echo ""
      echo "❌ 실패 항목"
      any_fail=1
    fi
    local IFS=$'\x1e'
    # shellcheck disable=SC2206
    local -a steps=(${CB_BATCH_RES_FAILED[$idx]})
    unset IFS
    for step in "${steps[@]}"; do
      [[ -n "$step" ]] || continue
      printf '   [%s] %s\n' "${CB_BATCH_RES_KEYS[$idx]}" "$step"
    done
  done
  echo ""

  # 배치 Enter 억제 해제 후 1회 대기
  unset CB_BATCH_CREATE_RESOURCES CB_BATCH_DELETE_RESOURCES
  if declare -F _cb_step_pause_for_menu >/dev/null 2>&1; then
    _cb_step_pause_for_menu
  else
    read -rp "Press Enter to continue... " _
  fi
  CB_BATCH_RES_MODE=
}

# 배치 종료 취합 화면
cb_batch_result_finish() {
  [[ -n "${CB_BATCH_RES_MODE:-}" ]] || return 0
  cb_batch_result_emit
}
