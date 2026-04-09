#!/bin/bash
# cb_create_* 공통: 접두사·로그 헤더·종료 요약·JSON 덤프. 선행 cb_common.sh, lib/ui.sh.

# CB_RES_PREFIX(기본 bqa-); cb_res_name 은 접두사+인자
cb_res_prefix() {
  printf '%s' "${CB_RES_PREFIX:-bqa-}"
}

cb_res_name() {
  printf '%s%s' "$(cb_res_prefix)" "$1"
}

# $1 로그 경로 — 최초만 [INIT], 매번 [RUN]·구분선 append
cb_create_log_init() {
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

# $1~3 시작시각·표시용시각·시나리오제목, $4~6 total/success/fail, 이후 실패 스텝 문자열
cb_create_emit_summary() {
  local script_start_time="$1" run_started_compact="$2" scenario_title="$3"
  local total="$4" success="$5" fail="$6"
  shift 6
  local -a failed_steps=("$@")

  echo
  local script_end_time elapsed hours minutes seconds success_rate
  script_end_time=$(date +%s)
  elapsed=$((script_end_time - script_start_time))
  hours=$((elapsed / 3600))
  minutes=$(((elapsed % 3600) / 60))
  seconds=$((elapsed % 60))
  success_rate=0
  ((total > 0)) && success_rate=$((success * 100 / total))

  ui_divider thick
  echo "📊 CONTRABASS 자동화 테스트 결과"
  ui_divider thick
  echo ""
  : "${BLUE:=}" "${NC:=}"
  printf '📋 시나리오: %s%s%s\n' "${BLUE}" "$scenario_title" "${NC}"
  printf '  - 실행 시각: %s\n' "$run_started_compact"
  printf '  - 소요 시간: %02d:%02d:%02d\n' "$hours" "$minutes" "$seconds"
  printf '  - 총 작업 수: %s%d%s\n' "${BLUE}" "$total" "${NC}"
  if ((total > 0)); then
    printf '  - 성공률: %d%%\n' "$success_rate"
  else
    echo '  - 성공률: -'
  fi
  printf '  - 성공: %s%d%s\n' "${BLUE}" "$success" "${NC}"
  printf '  - 실패: %s%d%s\n' "${BLUE}" "$fail" "${NC}"
  if ((fail > 0)); then
    echo ""
    echo "❌ 실패 항목 상세"
    for step in "${failed_steps[@]}"; do
      printf '  - %s\n' "$step"
    done
  fi
  echo ""
  ui_divider thick
}

# $1 본문 $2 최대줄(기본 20); jq 실패 시 원문 잘라 출력
cb_create_dump_json() {
  local body="$1"
  local max_lines="${2:-20}"
  local _jq="${JQ_CMD:-jq}"
  echo ""
  echo "   API 응답:"
  if [[ -z "$body" ]]; then
    echo "   (본문 없음)"
    return 0
  fi
  local out
  out=$(echo "$body" | ${_jq} '.' 2>/dev/null | head -n "$max_lines") || true
  if [[ -n "$out" ]]; then
    sed 's/^/   /' <<< "$out"
  else
    echo "$body" | head -n "$max_lines" | sed 's/^/   /'
  fi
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
      echo "ℹ️  CUSTOMER 볼륨 타입 미지정 → QA(사전조건) 타입 사용: ${VOLUME_TYPE_NAME} ($VOLUME_TYPE_ID)"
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
