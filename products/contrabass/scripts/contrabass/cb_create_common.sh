#!/bin/bash
# cb_step_* 공통: 접두사·로그 헤더·종료 요약(cb_step_emit_summary).
# ids.contrabass.env: cb_ids_remove_last_exports_for_vars, cb_ids_cleanup_empty_section_headers.
# 생성·삭제 시나리오 모두 동일 요약 블록(📊 CONTRABASS 자동화 테스트 결과) 사용 가능.
# 선행 cb_common.sh, lib/ui.sh(ui_divider·색상).

# CB_RES_PREFIX(기본 bqa-); cb_res_name 은 접두사+인자
cb_res_prefix() {
  printf '%s' "${CB_RES_PREFIX:-bqa-}"
}

cb_res_name() {
  printf '%s%s' "$(cb_res_prefix)" "$1"
}

# $1 로그 경로 — 최초만 [INIT], 매번 [RUN]·구분선 append
cb_step_log_init() {
  local log_file="$1"
  local _log_ts
  _log_ts=$(date '+%Y-%m-%d %H:%M:%S')
  if [[ ! -f "$log_file" ]]; then
    echo "[INIT] Log file created ($_log_ts)" >> "$log_file"
    echo "" >> "$log_file"
    echo "[RUN ] Test started ($_log_ts)" >> "$log_file"
    ui_divider thin >> "$log_file"
  else
    echo "" >> "$log_file"
    echo "[RUN ] Test started ($_log_ts)" >> "$log_file"
    ui_divider thin >> "$log_file"
  fi
}

cb_step_log_redirect_tee() {
  local log_file="${1:?log file}"
  if command -v perl >/dev/null 2>&1; then
    exec > >(tee >(perl -pe 's/\e\[[0-9;]*[A-Za-z]//g' >>"$log_file")) 2>&1
  else
    exec > >(tee >(LC_ALL=C sed -E $'s/\033\\[[0-9;]*[A-Za-z]//g' >>"$log_file")) 2>&1
  fi
}

cb_step_emit_summary_tee_log() {
  local log_file="${1:?log file}"
  shift
  if command -v perl >/dev/null 2>&1; then
    cb_step_emit_summary "$@" | tee >(perl -pe 's/\e\[[0-9;]*[A-Za-z]//g' >>"$log_file")
  else
    cb_step_emit_summary "$@" | tee >(LC_ALL=C sed -E $'s/\033\\[[0-9;]*[A-Za-z]//g' >>"$log_file")
  fi
}

# $1~3 시작시각·표시용시각·시나리오제목, $4~6 total/success/fail,
# 선택 $7 skip(숫자), 이후 실패 스텝 문자열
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

  if declare -F ui_divider >/dev/null 2>&1; then
    ui_divider thick
  else
    printf '%*s\n' 70 '' | tr ' ' '━'
  fi
  echo "📊 CONTRABASS 자동화 테스트 결과"
  if declare -F ui_divider >/dev/null 2>&1; then
    ui_divider thick
  else
    printf '%*s\n' 70 '' | tr ' ' '━'
  fi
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

# ids.contrabass.env — 지정 변수마다 파일에서 *마지막* export 한 줄만 제거 후 unset. $1=파일 $2~=변수명…
_cb_ids_tac_file() {
  if command -v tac >/dev/null 2>&1; then
    tac "$1"
  else
    awk '{a[NR]=$0} END{for(i=NR;i>=1;i--) print a[i]}' "$1"
  fi
}

_cb_ids_tac_stdin() {
  if command -v tac >/dev/null 2>&1; then
    tac
  else
    awk '{a[NR]=$0} END{for(i=NR;i>=1;i--) print a[i]}'
  fi
}

cb_ids_remove_last_exports_for_vars() {
  local ids_file="${1:-}"
  shift
  [[ -n "$ids_file" && -f "$ids_file" ]] || return 0
  [[ $# -gt 0 ]] || return 0
  local _tmp
  local -a _vnames=("$@")
  _tmp="$(mktemp "${ids_file}.cb_ids_rmlast.XXXXXX" 2>/dev/null)" || _tmp="${ids_file}.cb_ids_rmlast.$$"
  _cb_ids_tac_file "$ids_file" | awk -v vargs="$*" '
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
  ' | _cb_ids_tac_stdin > "$_tmp"
  mv -f "$_tmp" "$ids_file"
  for _v in "${_vnames[@]}"; do
    unset -v "$_v" 2>/dev/null || true
  done
}

# ids.contrabass.env — 섹션에 export 가 없으면 # ------ / # 제목(마커 포함) / 앞 빈 줄 제거.
# $1=파일  $2=제목 줄에 포함될 문자열 (예: "Nova 리소스 (단계 성공 시 기록)")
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

# CUSTOMER_* 미설정 시 QA(사전조건) 볼륨 타입으로 API용 VOLUME_TYPE_* 를 채움
cb_resolve_volume_type_from_precondition() {
  # 구 env.sh (VOLUME_TYPE_*) / 구 ids (PRECONDITION_VOLUME_TYPE_*) 호환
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
  return 0
}
