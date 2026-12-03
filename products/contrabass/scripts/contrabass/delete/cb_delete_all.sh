#!/bin/bash
# Contrabass 잔여 리소스 삭제 (메인 [26])
# - ids.env 미사용: 이름 substring 매칭으로 후보 조회 후 의존성 순 배치 삭제
# - 304 cb_delete_all.sh 로직을 통합 환경(토큰/CURL_OPTS/로그)에 이식

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"

if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_common.sh"
fi
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  # shellcheck source=/dev/null
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../../../.." && pwd)/lib"
  # shellcheck source=/dev/null
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
# shellcheck source=/dev/null
source "$CB_COMMON_DIR/cb_step_common.sh"
# shellcheck source=/dev/null
[[ -f "$CB_COMMON_DIR/cb_step_report.inc.sh" ]] && source "$CB_COMMON_DIR/cb_step_report.inc.sh"
[[ -f "$CB_COMMON_DIR/cb_delete_verify.inc.sh" ]] && source "$CB_COMMON_DIR/cb_delete_verify.inc.sh"
# shellcheck source=/dev/null
[[ -f "$CB_COMMON_DIR/cb_try_step.inc.sh" ]] && source "$CB_COMMON_DIR/cb_try_step.inc.sh"

# 기본 매칭: CB_RES_PREFIX (예: gw-) — 실행 시 입력으로 변경 가능
if [[ -z "${DELETE_NAME_MATCH:-}" ]]; then
  if declare -f cb_res_prefix >/dev/null 2>&1; then
    DELETE_NAME_MATCH="$(cb_res_prefix)"
  else
    DELETE_NAME_MATCH="${CB_RES_PREFIX:-gw-}"
  fi
fi
DELETE_ALL_PAGE_SIZE="${DELETE_ALL_PAGE_SIZE:-2000}"

# try_step 컨텍스트면 카운터·failed_steps는 try_step이 담당
_cb_delete_all_in_try_step() {
  [[ -n "${CB_TRY_STEP_TITLE:-}" ]]
}

# 대화형 프롬프트 크롬 — 메인 메뉴와 동일한 📍 / [키] / Select > 양식
# tee(stdout 비-TTY) 시 /dev/tty에도 동기 출력해 번호 프롬프트보다 안내가 먼저 보이게 함
_cb_delete_all_ui_echo() {
  # tee 모드: stdout에 쓰면 화면에 한 번 + tty에 또 한 번 → 이중 출력.
  # 화면은 /dev/tty만, 로그는 CB_STEP_LOG_FILE append만.
  if [[ ! -t 1 ]] && printf '' 2>/dev/null >/dev/tty; then
    echo -e "$@" >/dev/tty
    if [[ -n "${CB_STEP_LOG_FILE:-}" ]]; then
      echo -e "$@" >> "$CB_STEP_LOG_FILE"
    fi
  else
    echo -e "$@"
  fi
}

# ui_divider는 stdout으로 직접 출력하므로 tee 중 메뉴와 섞일 수 있음.
# 구분선 문자열만 캡처해 UI 출력 경로로 보낸다.
_cb_delete_all_ui_divider() {
  local line
  if ! declare -f ui_divider >/dev/null 2>&1; then
    return 0
  fi
  line="$(ui_divider "$@" 2>/dev/null || true)"
  [[ -n "$line" ]] && _cb_delete_all_ui_echo "$line"
}

_cb_delete_all_prompt_block() {
  local screen="$1"
  shift
  local line
  _cb_delete_all_ui_echo ""
  _cb_delete_all_ui_echo "📍 잔여 리소스 삭제 ｜ $screen"
  _cb_delete_all_ui_echo ""
  for line in "$@"; do
    _cb_delete_all_ui_echo "$line"
  done
  _cb_delete_all_ui_echo ""
}

_cb_delete_all_opt_line() {
  local key="$1"
  local label="$2"
  : "${CYAN:=}" "${NC:=}"
  _cb_delete_all_ui_echo "  ${CYAN}[${key}]${NC} ${label}"
}

_cb_delete_all_prompt_read() {
  local var="${1:-REPLY}"
  local prompt="${2:-Select > }"
  if declare -f cb_step_read_prompt >/dev/null 2>&1; then
    cb_step_read_prompt "$prompt" "$var"
  elif [[ -r /dev/tty ]]; then
    printf '%s' "$prompt" >/dev/tty
    IFS= read -r "$var" </dev/tty
  else
    read -rp "$prompt" "$var"
  fi
}

# 잘못된 입력은 잠시 보여준 뒤 현재 프롬프트 줄부터 지운다 (메인 메뉴와 동일).
_cb_delete_all_retry_prompt() {
  local message="$1"
  _cb_delete_all_ui_echo "$message"
  if [[ "${TERM:-dumb}" != "dumb" ]] && printf '' 2>/dev/null >/dev/tty; then
    sleep 1.5
    printf '\033[2A\r\033[0J' >/dev/tty
  fi
}

# 쉼표·공백으로 구분한 번호를 전부 검증한 뒤 결과 배열에 저장한다.
_cb_delete_all_parse_indices() {
  local input="${1//,/ }" count="$2" idx number message
  local -a raw=() parsed=()
  _CB_DELETE_ALL_PARSED_INDICES=()
  message="⚠️ 1~${count} 사이의 번호를 입력하세요. 여러 개는 쉼표 또는 공백으로 구분합니다."
  _CB_DELETE_ALL_PARSE_ERROR=""
  IFS=$' \t' read -r -a raw <<< "$input"
  if ((${#raw[@]} == 0)); then
    _CB_DELETE_ALL_PARSE_ERROR="$message"
    return 1
  fi
  for idx in "${raw[@]}"; do
    if [[ ! "$idx" =~ ^[0-9]+$ ]]; then
      _CB_DELETE_ALL_PARSE_ERROR="$message"
      return 1
    fi
    number="${idx#"${idx%%[!0]*}"}"
    [[ -n "$number" ]] || number=0
    if ((${#number} > ${#count})) || ((number < 1 || number > count)); then
      _CB_DELETE_ALL_PARSE_ERROR="$message"
      return 1
    fi
    parsed+=("$number")
  done
  _CB_DELETE_ALL_PARSED_INDICES=("${parsed[@]}")
}

# 후보가 있을 때만 try_step으로 배치 삭제
# AT를 TC 슬롯이 아닌 automation_id 슬롯에 두기 위한 try_step 래퍼
_cb_delete_all_try_step() {
  local at_id="$1" step_title="$2"
  shift 2
  export CB_TRY_STEP_AT_ID="$at_id"
  try_step "-" "$step_title" "$@"
  local rc=$?
  unset CB_TRY_STEP_AT_ID
  return $rc
}

# 삭제 후보 없음 SKIP (현재 try_batch는 후보 [] 시 침묵; 호환용으로 유지)
_cb_delete_all_skip_no_candidates() {
  local label="$1"
  if declare -f cb_step_skip_here >/dev/null 2>&1; then
    cb_step_skip_here "Cause" "삭제 후보 없음" "Action" "삭제 생략"
  else
    export CB_TRY_STEP_IS_SKIP=1
    echo "⚠️ SKIP | - | ${CB_TRY_STEP_AT_ID:--} | ${CB_TRY_STEP_TITLE:-${label} 삭제}"
  fi
  return 0
}

_cb_delete_all_try_batch() {
  local at_id="${1:--}"
  local label="$2"
  local delete_url="$3"
  local payload_key="$4"
  local delay="${5:-3}"
  local ids_json

  ids_json=$(json_array_for_indices "$label" "$payload_key")
  # 후보 없음 → AT/SKIP 출력 없이 침묵 (라우터 전처리와 동일)
  [[ "$ids_json" == "[]" ]] && return 0

  if declare -f try_step >/dev/null 2>&1; then
    _cb_delete_all_try_step "$at_id" "${label} 삭제" delete_batch "$label" "$delete_url" "$payload_key" "$delay"
  else
    delete_batch "$label" "$delete_url" "$payload_key" "$delay"
  fi
}

# 볼륨 백업 — 후보 있을 때만 try_step 1회
_cb_delete_all_try_backups() {
  local at_id="${1:--}"
  local delete_url="$2"
  local delay="${3:-3}"
  local ids_json

  ids_json=$(json_array_for_indices "볼륨 백업" "backupIds")
  [[ "$ids_json" == "[]" ]] && return 0

  if declare -f try_step >/dev/null 2>&1; then
    _cb_delete_all_try_step "$at_id" "볼륨 백업 삭제" delete_backups_children_first "$delete_url" "$delay"
  else
    delete_backups_children_first "$delete_url" "$delay"
  fi
}

total=0
success=0
fail=0
skip=0
failed_steps=()

candidate_labels=()
candidate_ids=()
candidate_names=()
candidate_statuses=()
candidate_delete_urls=()
candidate_payload_keys=()
candidate_delays=()
candidate_extras=()

router_ids=()
router_names=()
subnet_ids=()
subnet_names=()
static_port_ids=()
static_port_names=()
static_port_ips=()

# 삭제 응답에 match 문자열이 있으면 delay 후 1회 재시도
_cb_delete_all_retry_on_response() {
  local resp="$1"
  local match="$2"
  local desc="$3"
  local url="$4"
  local data="$5"
  local delay="${6:-15}"
  local retry_body=""

  CB_RETRY_RESP="$resp"
  CB_RETRY_PERFORMED=0
  if [[ "$resp" == *"$match"* ]]; then
    echo "⚠️ '$match' 응답 감지 — ${delay}초 대기 후 1회 재시도"
    sleep "$delay"
    if declare -f cb_step_safe_curl_into >/dev/null 2>&1; then
      cb_step_safe_curl_into retry_body "${desc} 재시도" "${CURL_OPTS[@]}" -X DELETE "$url" -d "$data" || true
      CB_RETRY_RESP="$retry_body"
    else
      CB_RETRY_RESP=$(curl -s "${CURL_OPTS[@]}" -X DELETE "$url" -d "$data")
    fi
    CB_RETRY_PERFORMED=1
  fi
}

# HTTP 호출 — common safe_curl (본문은 비2xx여도 out에 남김)
_cb_delete_all_http() {
  local out_var="$1"
  local desc="$2"
  shift 2
  local body=""

  if declare -f cb_step_safe_curl_into >/dev/null 2>&1; then
    cb_step_safe_curl_into body "$desc" "$@" || true
    printf -v "$out_var" '%s' "$body"
    return 0
  fi
  body=$(curl -s "$@" 2>/dev/null || true)
  printf -v "$out_var" '%s' "$body"
}

# targets "name (id)" 첫 줄에서 Name/ID 추출
_cb_delete_all_first_name_id() {
  local targets="$1"
  local line name id
  line=$(printf '%s\n' "$targets" | head -n1)
  line="${line#"${line%%[![:space:]]*}"}"
  [[ "$line" == -* ]] && line="${line#-}" && line="${line#"${line%%[![:space:]]*}"}"
  if [[ "$line" =~ ^(.*)\ \(([^\)]+)\)$ ]]; then
    name="${BASH_REMATCH[1]}"
    id="${BASH_REMATCH[2]}"
  else
    name="$line"
    id=""
  fi
  _CB_DELETE_ALL_FIRST_NAME="$name"
  _CB_DELETE_ALL_FIRST_ID="$id"
}

# pass 결과 KV 쌍 구성 → _CB_DELETE_ALL_RESULT_PAIRS
# 다건(count>1): Count만. 단건: Name/ID.
_cb_delete_all_build_pass_pairs() {
  local count="$1"
  local code="${2:-}"
  local note="${3:-}"
  local targets="${4:-}"
  local http="${5:-${SAFE_CURL_HTTP_CODE:-}}"
  _CB_DELETE_ALL_RESULT_PAIRS=()
  [[ -n "$http" && "$http" != "?" ]] && _CB_DELETE_ALL_RESULT_PAIRS+=("HTTP" "$http")
  [[ -n "$code" ]] && _CB_DELETE_ALL_RESULT_PAIRS+=("returnCode" "$code")
  if [[ "$count" -gt 1 ]]; then
    _CB_DELETE_ALL_RESULT_PAIRS+=("Count" "$count")
  else
    _cb_delete_all_first_name_id "$targets"
    if [[ -n "${_CB_DELETE_ALL_FIRST_NAME:-}" ]]; then
      _CB_DELETE_ALL_RESULT_PAIRS+=("Name" "$_CB_DELETE_ALL_FIRST_NAME")
    fi
    if [[ -n "${_CB_DELETE_ALL_FIRST_ID:-}" ]]; then
      _CB_DELETE_ALL_RESULT_PAIRS+=("ID" "$_CB_DELETE_ALL_FIRST_ID")
    fi
  fi
  if [[ "$note" == "이미 삭제됨" ]]; then
    _CB_DELETE_ALL_RESULT_PAIRS+=("Note" "$note")
  fi
}

# 다건 대상 목록 (PASS/FAIL 아래)
_cb_delete_all_emit_targets_list() {
  local targets="$1"
  local count="$2"
  local line
  [[ -z "$targets" || "$count" -le 1 ]] && return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "${line// /}" ]] && continue
    line="${line#"${line%%[![:space:]]*}"}"
    if [[ "$line" == -* ]]; then
      line="${line#-}"
      line="${line#"${line%%[![:space:]]*}"}"
    fi
    echo "   - $line"
  done <<< "$targets"
}

# 📄 삭제 결과 KV만 (PASS 없음)
_cb_delete_all_emit_batch_result_kv() {
  local label="$1"
  local count="$2"
  local code="${3:-}"
  local note="${4:-}"
  local targets="${5:-}"
  local http="${6:-${SAFE_CURL_HTTP_CODE:-}}"

  [[ "${CB_DELETE_ALL_QUIET:-}" == "1" ]] && return 0

  _cb_delete_all_build_pass_pairs "$count" "$code" "$note" "$targets" "$http"
  if declare -f _cb_step_emit_kv_block >/dev/null 2>&1; then
    _cb_step_emit_kv_block "📄 삭제 결과" 20 "${_CB_DELETE_ALL_RESULT_PAIRS[@]}"
  else
    echo "📄 삭제 결과"
    local i=0
    while (( i < ${#_CB_DELETE_ALL_RESULT_PAIRS[@]} )); do
      printf '   %-20s : %s\n' "${_CB_DELETE_ALL_RESULT_PAIRS[$i]}" "${_CB_DELETE_ALL_RESULT_PAIRS[$((i + 1))]}"
      i=$((i + 2))
    done
    echo ""
  fi
}

# ✅ PASS + 다건 목록만
_cb_delete_all_emit_batch_pass_line() {
  local label="$1"
  local count="$2"
  local targets="${3:-}"
  local title="${CB_TRY_STEP_TITLE:-${label} 삭제}"
  local tc="${CB_TRY_STEP_TC_ID:--}"

  [[ "${CB_DELETE_ALL_QUIET:-}" == "1" ]] && return 0

  if declare -f cb_step_pass >/dev/null 2>&1; then
    cb_step_pass "$tc" "$title"
  else
    echo ""
    echo "✅ PASS | - | ${CB_TRY_STEP_AT_ID:--} | $title"
  fi
  _cb_delete_all_emit_targets_list "$targets" "$count"
}

# 배치 실패 메시지 추출 — common _cb_step_batch_message 우선 (errorMessageList[0] 등)
# HTML 원문은 콘솔 Message KV로 출력하지 않음
_cb_delete_all_extract_batch_err_msg() {
  local resp="${1:-}"
  if declare -f _cb_step_batch_message >/dev/null 2>&1; then
    _cb_step_batch_message "$resp"
    return 0
  fi
  $JQ_CMD -r '.data.errorMessageList[0] // .data.message // .returnMessage // .message // empty' \
    <<<"$resp" 2>/dev/null || echo ""
}

# Cause용 짧은 실패 코드 (COMMON_* 등). HTML·개행은 제외
_cb_delete_all_short_fail_code() {
  local resp="${1:-}"
  local code
  code=$($JQ_CMD -r '.data.message // .returnMessage // empty' <<<"$resp" 2>/dev/null || echo "")
  [[ "$code" == "null" ]] && code=""
  if [[ "$code" == *"<"* || "$code" == *$'\n'* ]]; then
    code=""
  fi
  printf '%s' "$code"
}

# 배치/단건 삭제 화면 결과 — pass=KV+PASS, fail=FAIL
# $7=선택 Action (실패 시에만 사용)
_cb_delete_all_emit_batch_outcome() {
  local result="$1"
  local label="$2"
  local count="$3"
  local code="${4:-}"
  local note="${5:-}"
  local targets="${6:-}"
  local action="${7:-}"
  local title="${CB_TRY_STEP_TITLE:-${label} 삭제}"
  local tc="${CB_TRY_STEP_TC_ID:--}"
  local http="${SAFE_CURL_HTTP_CODE:-}"
  local -a pairs=()

  # wave 등 내부 단계: 콘솔 결과 생략
  if [[ "${CB_DELETE_ALL_QUIET:-}" == "1" ]]; then
    return 0
  fi

  if [[ "$result" == "pass" ]]; then
    _cb_delete_all_emit_batch_result_kv "$label" "$count" "$code" "$note" "$targets" "$http"
    _cb_delete_all_emit_batch_pass_line "$label" "$count" "$targets"
  elif [[ "${CB_DELETE_ALL_ATTEMPT_NONFINAL:-}" == "1" ]]; then
    # 재시도가 남은 중간 실패: FAIL 블록 대신 한 줄만 (delete_batch가 남은 것만 다시 지움)
    echo "⚠️ ${label} 삭제 실패 (${note:-삭제 실패}) — 남은 것만 다시 시도합니다"
  else
    # Message KV 없음: errorMessageList HTML 원문은 콘솔 출력에서 제외
    export CB_STEP_LAST_FAIL_NOTE="${note:-삭제 실패}"
    [[ -n "$http" && "$http" != "?" ]] && pairs+=("HTTP" "$http")
    pairs+=("Count" "$count")
    [[ -n "$code" ]] && pairs+=("returnCode" "$code")
    [[ -n "$action" ]] && pairs+=("Action" "$action")
    if declare -f cb_step_fail_reason >/dev/null 2>&1; then
      cb_step_fail_reason "$tc" "$title" "${note:-삭제 실패}" "${pairs[@]}"
    else
      echo "❌ FAIL | - | ${CB_TRY_STEP_AT_ID:--} | $title"
    fi
    _cb_delete_all_emit_targets_list "$targets" "$count"
  fi
}

# GET이 not-found/404가 될 때까지 조용히 폴링 (콘솔 출력 없음)
_cb_delete_all_wait_resource_deleted() {
  cb_delete_wait_resource_deleted "$1" "${2:-${TIMEOUT_DEFAULT:-300}}" "${3:-5}" 0 "리소스"
}

# 목록 재조회: 대상 ID가 모두 사라질 때까지 폴링 (콘솔 출력 없음)
_cb_delete_all_wait_ids_gone_from_list() {
  cb_delete_wait_ids_gone_from_list "$1" "$2" "${3:-${TIMEOUT_DEFAULT:-300}}" "${4:-5}" 0 "리소스"
}

# 비동기 배치: ⏳ 1회 → ID별 GET 또는 목록 재조회 → ✔/✖ (중간 elapsed 없음)
_cb_delete_all_confirm_async_deleted() {
  local label="$1"
  local ids_json="$2"
  local timeout="${3:-${TIMEOUT_DEFAULT:-300}}"
  local interval="${4:-5}"
  local id_to_check check_url start_ts elapsed
  local any=0
  local list_endpoint=""

  start_ts=$(date +%s)
  echo "⏳ 삭제 확인 중..."

  case "$label" in
    "볼륨 백업")
      list_endpoint="$(list_url "$DOMAIN/block-storage/volumes/backups?projectId=$PROJECT_ID")"
      ;;
    "볼륨 백업 스케줄")
      list_endpoint="$(list_url "$DOMAIN/block-storage/volumes/backups-schedule?projectId=$PROJECT_ID")"
      ;;
  esac

  if [[ -n "$list_endpoint" ]]; then
    if ! _cb_delete_all_wait_ids_gone_from_list "$list_endpoint" "$ids_json" "$timeout" "$interval"; then
      echo "✖ 삭제 확인 시간 초과"
      return 1
    fi
    elapsed=$(( $(date +%s) - start_ts ))
    echo "✔ 삭제 완료 (${elapsed}s)"
    return 0
  fi

  while read -r id_to_check; do
    [[ -z "$id_to_check" || "$id_to_check" == "null" ]] && continue
    check_url=""
    case "$label" in
      "인스턴스") check_url="$DOMAIN/compute/servers/$id_to_check" ;;
      "볼륨") check_url="$DOMAIN/block-storage/volumes/$id_to_check" ;;
      "로드밸런서") check_url="$DOMAIN/load-balancer/loadbalancers/$id_to_check" ;;
      "이미지"|"인스턴스 스냅샷") check_url="$DOMAIN/compute/images/$id_to_check" ;;
      "볼륨 스냅샷") check_url="$DOMAIN/block-storage/volumes/snapshots/$id_to_check" ;;
      "라우터") check_url="$DOMAIN/network/routers/$id_to_check" ;;
      "세그먼트") check_url="$DOMAIN/network/networks/$id_to_check" ;;
      "세그먼트 서브넷") check_url="$DOMAIN/network/subnets/$id_to_check" ;;
      "static 포트"|"연결 없는 포트") check_url="$DOMAIN/network/ports/$id_to_check" ;;
      "보안그룹") check_url="$DOMAIN/network/security-groups/$id_to_check" ;;
      "키페어") check_url="$DOMAIN/compute/keypairs/$id_to_check" ;;
      "인스턴스 유형") check_url="$DOMAIN/compute/flavors/$id_to_check" ;;
      "배치 그룹") check_url="$DOMAIN/compute/server-groups/$id_to_check" ;;
      "볼륨 타입") check_url="$DOMAIN/block-storage/volumes/volume-type/$id_to_check" ;;
      "볼륨 그룹") check_url="$DOMAIN/block-storage/volume-groups/$id_to_check" ;;
      "볼륨 그룹 타입") check_url="$DOMAIN/block-storage/volume-group-types/$id_to_check" ;;
      "볼륨 QoS") check_url="$DOMAIN/block-storage/volumes/volume-type-qos/$id_to_check" ;;
    esac
    [[ -z "$check_url" ]] && continue
    any=1
    if ! _cb_delete_all_wait_resource_deleted "$check_url" "$timeout" "$interval"; then
      echo "✖ 삭제 확인 시간 초과"
      return 1
    fi
  done <<< "$($JQ_CMD -r '.[]' <<<"$ids_json")"

  if [[ "$any" -eq 1 ]]; then
    elapsed=$(( $(date +%s) - start_ts ))
    echo "✔ 삭제 완료 (${elapsed}s)"
  fi
  return 0
}

# try_step 밖일 때만 total/success/fail·failed_steps 갱신
_cb_delete_all_bump_counters() {
  local outcome="$1"
  local item_count="$2"
  local msg="${3:-}"

  if _cb_delete_all_in_try_step || [[ "${CB_DELETE_ALL_QUIET:-}" == "1" ]]; then
    return 0
  fi
  total=$((total + item_count))
  if [[ "$outcome" == "pass" ]]; then
    success=$((success + item_count))
  else
    fail=$((fail + item_count))
    [[ -n "$msg" ]] && failed_steps+=("$msg")
  fi
}

# 종료 요약 — 다른 delete 스크립트와 동일한 cb_step_* 요약 형식
_cb_delete_all_finish() {
  local script_start_time="$1"
  local run_started_compact="$2"
  local title="${3:-잔여 리소스 삭제}"

  if [[ "${CB_DELETE_ALL_ASSUME_YES:-false}" == "true" ]]; then
    if declare -f cb_step_emit_summary >/dev/null 2>&1; then
      cb_step_emit_summary "$script_start_time" "$run_started_compact" "$title" \
        "$total" "$success" "$fail" "${skip:-0}" "${failed_steps[@]}"
    fi
    if declare -f cb_step_log_restore_stdout >/dev/null 2>&1; then
      cb_step_log_restore_stdout
    elif [[ "${CB_STEP_LOG_TEE_ACTIVE:-}" == "1" ]]; then
      exec 1>&3 3>&- 2>/dev/null || true
      CB_STEP_LOG_TEE_ACTIVE=0
    fi
    return 0
  fi

  if declare -f cb_step_log_finish_with_summary >/dev/null 2>&1; then
    cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$title" \
      "$total" "$success" "$fail" "${skip:-0}" "${failed_steps[@]}"
    return 0
  fi

  if declare -f cb_step_emit_summary >/dev/null 2>&1; then
    cb_step_emit_summary "$script_start_time" "$run_started_compact" "$title" \
      "$total" "$success" "$fail" "${skip:-0}" "${failed_steps[@]}"
  fi
  if declare -f cb_step_log_restore_stdout >/dev/null 2>&1; then
    cb_step_log_restore_stdout
  fi
}

# all 프로젝트로 PROJECT_ID 치환 + CURL_OPTS 재구성
refresh_delete_auth() {
  if ! declare -f cb_ensure_token_and_curl_opts >/dev/null 2>&1; then
    echo "❌ cb_ensure_token_and_curl_opts 없음"
    return 1
  fi
  if ! TOKEN_QUIET=1 CB_COMMON_QUIET=1 cb_ensure_token_and_curl_opts ensure_valid_token; then
    if ! TOKEN_QUIET=1 CB_COMMON_QUIET=1 cb_ensure_token_and_curl_opts refresh_or_issue; then
      echo "❌ 토큰 갱신/발급 실패"
      return 1
    fi
  fi

  local tmp_opts=(
    -ks
    -H "Content-Type: application/json"
    -H "X-Provider-Id: ${PROVIDER_ID:-}"
  )
  if [[ -n "${ACCESS_TOKEN:-}" ]] && [[ -z "${AUTH_COOKIE:-}${COOKIE_HEADER:-}" ]]; then
    tmp_opts+=(-H "Authorization: Bearer $ACCESS_TOKEN")
  elif [[ -n "${AUTH_COOKIE:-}" ]]; then
    tmp_opts+=(-H "Cookie: $AUTH_COOKIE")
  elif [[ -n "${COOKIE_HEADER:-}" ]]; then
    tmp_opts+=(-H "Cookie: $COOKIE_HEADER")
  fi

  local proj_resp all_proj_id
  proj_resp=$(curl -ks "${tmp_opts[@]}" -X GET "$DOMAIN/provider/projects/role?page=0&size=2000" 2>/dev/null)
  all_proj_id=$(echo "$proj_resp" | $JQ_CMD -r --arg prov "$PROVIDER_ID" '
    .data[]? | select(.id == $prov or (.providers[]? | select(.id == $prov))) | .providers[] | select(.id == $prov) | .children[] | select(.name == "all") | .id
  ' 2>/dev/null)

  if [[ -z "${ORIGINAL_PROJECT_ID:-}" ]]; then
    export ORIGINAL_PROJECT_ID="$PROJECT_ID"
  fi

  if [[ -n "$all_proj_id" && "$all_proj_id" != "null" && "$all_proj_id" != "" ]]; then
    export PROJECT_ID="$all_proj_id"
  fi

  # PROJECT_ID(all) 기준으로 CURL_OPTS만 재구성 (env.sh의 PROJECT_ID로 덮어쓰지 않음)
  CURL_OPTS=(
    -ks
    -H "Content-Type: application/json"
    -H "X-Project-Id: ${PROJECT_ID:-}"
    -H "X-Provider-Id: ${PROVIDER_ID:-}"
  )
  if [[ -n "${ACCESS_TOKEN:-}" ]] && [[ -z "${AUTH_COOKIE:-}${COOKIE_HEADER:-}" ]]; then
    CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
  elif [[ -n "${AUTH_COOKIE:-}" ]]; then
    CURL_OPTS+=(-H "Cookie: $AUTH_COOKIE")
  elif [[ -n "${COOKIE_HEADER:-}" ]]; then
    CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
  fi
}

# URL에 쿼리 문자열 붙이기
append_query() {
  local base="$1"
  local query="$2"
  if [[ "$base" == *"?"* ]]; then
    printf "%s&%s" "$base" "$query"
  else
    printf "%s?%s" "$base" "$query"
  fi
}

# 목록 GET URL (page/size)
list_url() {
  local base="$1"
  append_query "$base" "size=${DELETE_ALL_PAGE_SIZE}&page=0"
}

# 목록 API 조회
api_get_list() {
  local label="$1"
  local url="$2"
  local resp=""
  local _prev_quiet="${CB_STEP_SERVER_POLL_QUIET:-}"

  export CB_STEP_SERVER_POLL_QUIET=1
  _cb_delete_all_http resp "$label 목록" "${CURL_OPTS[@]}" -X GET "$url"
  [[ -n "$_prev_quiet" ]] && export CB_STEP_SERVER_POLL_QUIET="$_prev_quiet" || unset CB_STEP_SERVER_POLL_QUIET

  if [[ -z "$resp" ]]; then
    echo "⚠️ $label 목록 조회 응답 없음" >&2
    return 1
  fi
  printf "%s" "$resp"
}

# 삭제 후보 개수
candidate_count() {
  printf "%d" "${#candidate_ids[@]}"
}

# 후보 배열에 라벨·ID·이름·상태·삭제 URL 추가 (중복 스킵)
append_candidate() {
  local label="$1"
  local id="$2"
  local name="$3"
  local delete_url="$4"
  local payload_key="$5"
  local delay="${6:-3}"
  local extra="$7"
  local status="${8:-}"
  local i

  [[ -z "$id" || "$id" == "null" || -z "$name" || "$name" == "null" ]] && return 0
  [[ -z "$status" || "$status" == "null" ]] && status="-"

  for ((i = 0; i < ${#candidate_ids[@]}; i++)); do
    if [[ "${candidate_labels[$i]}" == "$label" && "${candidate_ids[$i]}" == "$id" ]]; then
      return 0
    fi
  done

  candidate_labels+=("$label")
  candidate_ids+=("$id")
  candidate_names+=("$name")
  candidate_statuses+=("$status")
  candidate_delete_urls+=("$delete_url")
  candidate_payload_keys+=("$payload_key")
  candidate_delays+=("$delay")
  candidate_extras+=("$extra")
}

# 이름 substring 매칭으로 후보 수집
collect_by_name() {
  local label="$1"
  local list_endpoint="$2"
  local delete_url="$3"
  local payload_key="$4"
  local delay="${5:-3}"
  local identity="${6:-id}"
  local match
  local resp rows id name extra

  if [[ "$#" -lt 7 ]]; then
    match="$DELETE_NAME_MATCH"
  else
    match="$7"
  fi

  resp=$(api_get_list "$label" "$list_endpoint") || return 0

  # 이름이 prefix로 "시작"할 때만 대상 (이름 중간에 prefix가 들어간 다른 사람 자원 제외)
  # 인스턴스 스냅샷이 만드는 볼륨 스냅샷은 "snapshot for {이름}" 형식이라 함께 허용
  rows=$(printf "%s" "$resp" | $JQ_CMD -r --arg needle "$match" --arg label "$label" '
    def values:
      [
        .data?,
        .data.content?,
        .data.items?,
        .data.list?,
        .data.servers?,
        .data.images?,
        .data.volumes?,
        .data.snapshots?,
        .data.backups?,
        .data.schedules?,
        .data.loadbalancers?,
        .data.networks?,
        .data.subnets?,
        .data.routers?,
        .data.ports?,
        .data.flavors?,
        .data.keypairs?,
        .data.securityGroups?,
        .data.volumeTypes?,
        .data.volumeTypeList?,
        .data.groups?,
        .data.qosSpecs?,
        .items?,
        .content?,
        .
      ] | .[]? | if type == "array" then .[] elif type == "object" then . else empty end;
    values
    | . as $item
    | (
        $item.name
        // $item.displayName
        // $item.imageName
        // $item.volumeName
        // $item.snapshotName
        // $item.backupName
        // $item.keypair.name
        // $item.securityGroup.name
        // $item.volumeType.name
        // $item.group.name
        // $item.qosSpec.name
        // "(No Name)"
      ) as $raw_name
    | (if $raw_name == "" or $raw_name == null then "(No Name)" else $raw_name end) as $name
    | (
        $item.id
        // $item.uuid
        // $item.server.id
        // $item.image.id
        // $item.volume.id
        // $item.snapshot.id
        // $item.backup.id
        // $item.loadbalancer.id
        // $item.network.id
        // $item.subnet.id
        // $item.router.id
        // $item.port.id
        // $item.flavor.id
        // $item.keypair.id
        // $item.securityGroup.id
        // $item.volumeType.id
        // $item.group.id
        // $item.qosSpec.id
        // empty
      ) as $id
    | (
        (if $label == "볼륨" then
          $item.volumeTypeName
          // $item.volume_type_name
          // ($item.volumeType | if type == "object" then .name // .id else . end)
          // $item.volume_type
          // $item.volumeTypeId
          // $item.volume_type_id
          // ""
        else
          $item.fixedIps[0].ipAddress
          // $item.fixedIps[0].ip_address
          // $item.fixed_ips[0].ip_address
          // $item.fixedIps[0].ip
          // ""
        end)
        | if type == "string" then . else "" end
      ) as $extra
    | (
        $item.status
        // $item.volumeStatus
        // $item.snapshotStatus
        // $item.backupStatus
        // $item.provisioningStatus
        // $item.osExtStsVmState
        // $item.vmState
        // "-"
        | if . == null or . == "" then "-" else (.|tostring) end
      ) as $item_status
    | select(
        ($needle == "") or
        (($name | tostring) | startswith($needle)) or
        (($name | tostring) | startswith("snapshot for " + $needle)) or
        (
          ($needle | contains("-static")) and (($name | tostring) | (contains($needle | split("-static")[0]) and contains("static")))
        ) or
        (
          ($needle | contains("-dhcp")) and (($name | tostring) | (contains($needle | split("-dhcp")[0]) and contains("dhcp")))
        )
      )
    | [$id, $name, $item_status, $extra] | @tsv
  ' 2>/dev/null || true)

  while IFS=$'\t' read -r id name item_status extra; do
    [[ -z "$name" ]] && continue
    if [[ "$identity" == "name" ]]; then
      id="$name"
    fi
    append_candidate "$label" "$id" "$name" "$delete_url" "$payload_key" "$delay" "$extra" "$item_status"

    case "$label" in
      라우터)
        router_ids+=("$id")
        router_names+=("$name")
        ;;
      "세그먼트 서브넷")
        subnet_ids+=("$id")
        subnet_names+=("$name")
        ;;
      "static 포트")
        static_port_ids+=("$id")
        static_port_names+=("$name")
        static_port_ips+=("$extra")
        ;;
    esac
  done <<< "$rows"
}

# 후보 배열에서 지정 라벨 항목 제거
_cb_delete_all_remove_label_candidates() {
  local label="$1"
  local -a nl=() ni=() nn=() ns=() nu=() nk=() nd=() ne=()
  local i

  for ((i = 0; i < ${#candidate_ids[@]}; i++)); do
    if [[ "${candidate_labels[$i]}" == "$label" ]]; then
      continue
    fi
    nl+=("${candidate_labels[$i]}")
    ni+=("${candidate_ids[$i]}")
    nn+=("${candidate_names[$i]}")
    ns+=("${candidate_statuses[$i]}")
    nu+=("${candidate_delete_urls[$i]}")
    nk+=("${candidate_payload_keys[$i]}")
    nd+=("${candidate_delays[$i]}")
    ne+=("${candidate_extras[$i]}")
  done

  candidate_labels=("${nl[@]}")
  candidate_ids=("${ni[@]}")
  candidate_names=("${nn[@]}")
  candidate_statuses=("${ns[@]}")
  candidate_delete_urls=("${nu[@]}")
  candidate_payload_keys=("${nk[@]}")
  candidate_delays=("${nd[@]}")
  candidate_extras=("${ne[@]}")
}

# 표시 폭(한글 2칸) — 후보 목록 이름 컬럼 정렬용
_cb_delete_all_display_width() {
  local s="$1" w
  w="$(
    CB_DELETE_ALL_WC_STR="$s" python3 - <<'PY' 2>/dev/null || true
import os, unicodedata
s = os.environ.get("CB_DELETE_ALL_WC_STR", "")
w = 0
for ch in s:
    if unicodedata.combining(ch):
        continue
    w += 2 if unicodedata.east_asian_width(ch) in ("F", "W") else 1
print(w)
PY
  )"
  if [[ -z "$w" || ! "$w" =~ ^[0-9]+$ ]]; then
    w=${#s}
  fi
  printf '%s' "$w"
}

# 표시 폭 기준 패딩 ($1=문자열 $2=목표폭)
_cb_delete_all_pad_display() {
  local s="$1" width="$2" cur pad=0
  cur="$(_cb_delete_all_display_width "$s")"
  pad=$((width - cur))
  (( pad < 0 )) && pad=0
  printf '%s%*s' "$s" "$pad" ""
}

# 후보 배열을 리소스 타입별 그룹으로 출력
# 그룹 헤더 3칸, 후보 항목 3칸 들여쓰기 / 번호. 이름  상태  ID
# 이름·상태 컬럼 폭은 각 그룹의 최대 표시 폭 기준
# $1=화면 제목(예: 삭제 후보), 이후 key value 쌍(요약 KV)
_cb_delete_all_print_candidate_groups() {
  local title="$1"
  shift
  local i count label group_count name_w max_name_w=0 status_w max_status_w=0
  local -a group_order=() group_indices=() kvs=("$@")
  local seen name_pad status_pad st volume_type
  local kv_i g gi

  count=$(candidate_count)

  _cb_delete_all_ui_echo ""
  _cb_delete_all_ui_echo "📍 잔여 리소스 삭제 ｜ $title"
  _cb_delete_all_ui_divider thin
  for ((kv_i = 0; kv_i + 1 < ${#kvs[@]}; kv_i += 2)); do
    _cb_delete_all_ui_echo "$(printf '   %-20s : %s' "${kvs[$kv_i]}" "${kvs[$((kv_i + 1))]}")"
  done
  _cb_delete_all_ui_divider thin

  if [[ "$count" -eq 0 ]]; then
    _cb_delete_all_ui_echo "   (삭제 후보 없음)"
    _cb_delete_all_ui_divider thin
    _cb_delete_all_ui_echo ""
    return 0
  fi

  # 최초 등장 순서로 라벨 그룹 수집
  for ((i = 0; i < count; i++)); do
    label="${candidate_labels[$i]}"
    seen=0
    for ((g = 0; g < ${#group_order[@]}; g++)); do
      if [[ "${group_order[$g]}" == "$label" ]]; then
        seen=1
        break
      fi
    done
    (( seen == 0 )) && group_order+=("$label")
  done

  local printed_group=0
  for ((g = 0; g < ${#group_order[@]}; g++)); do
    label="${group_order[$g]}"
    group_indices=()
    max_name_w=0
    max_status_w=0
    for ((i = 0; i < count; i++)); do
      if [[ "${candidate_labels[$i]}" == "$label" ]]; then
        group_indices+=("$i")
        name_w="$(_cb_delete_all_display_width "${candidate_names[$i]}")"
        (( name_w > max_name_w )) && max_name_w=$name_w
        st="${candidate_statuses[$i]:--}"
        [[ -z "$st" ]] && st="-"
        status_w="$(_cb_delete_all_display_width "$st")"
        (( status_w > max_status_w )) && max_status_w=$status_w
      fi
    done
    group_count=${#group_indices[@]}
    (( group_count == 0 )) && continue

    # 그룹 사이만 빈 줄 (목록 시작/끝 빈 줄은 생략)
    (( printed_group == 1 )) && _cb_delete_all_ui_echo ""
    printed_group=1
    _cb_delete_all_ui_echo "$(printf '   %s (%s)' "$label" "$group_count")"

    for gi in "${group_indices[@]}"; do
      name_pad="$(_cb_delete_all_pad_display "${candidate_names[$gi]}" "$max_name_w")"
      st="${candidate_statuses[$gi]:--}"
      [[ -z "$st" ]] && st="-"
      status_pad="$(_cb_delete_all_pad_display "$st" "$max_status_w")"
      if [[ "$title" == "프로젝트 Cinder 잔여" && "$label" == "볼륨" ]]; then
        volume_type="${candidate_extras[$gi]:-—}"
        _cb_delete_all_ui_echo "$(printf '   %02d. %s  %s  %s  %s' "$((gi + 1))" "$name_pad" "$status_pad" "${candidate_ids[$gi]}" "$volume_type")"
      else
        _cb_delete_all_ui_echo "$(printf '   %02d. %s  %s  %s' "$((gi + 1))" "$name_pad" "$status_pad" "${candidate_ids[$gi]}")"
      fi
    done
  done

  _cb_delete_all_ui_divider thin
  _cb_delete_all_ui_echo ""
}

# 볼륨 백업: 이름 매칭 seed + parentId 자식 + 같은 volumeId auto-backup
# 같은 volumeId의 auto-backup 스케줄도 후보에 포함
collect_backups_with_incremental_dependents() {
  local list_endpoint="$1"
  local delete_url="$2"
  local delay="${3:-3}"
  local match
  local resp rows id name depth role volume_id created_at
  local label="볼륨 백업"
  local payload_key="backupIds"
  local schedule_label="볼륨 백업 스케줄"
  local schedule_url="$DOMAIN/block-storage/volumes/backups-schedule"
  local schedule_list schedule_resp schedule_rows sid sname svid
  local -a seed_volume_ids=()
  local found_vid i

  if [[ "$#" -lt 4 ]]; then
    match="$DELETE_NAME_MATCH"
  else
    match="$4"
  fi

  resp=$(api_get_list "$label" "$list_endpoint") || return 0

  rows=$(printf "%s" "$resp" | $JQ_CMD -r --arg needle "$match" '
    def values:
      [
        .data?,
        .data.content?,
        .data.items?,
        .data.list?,
        .data.backups?,
        .items?,
        .content?,
        .
      ] | .[]? | if type == "array" then .[] elif type == "object" then . else empty end;

    def backup_rows:
      [ values
        | . as $item
        | (
            $item.id
            // $item.uuid
            // $item.backup.id
            // empty
          ) as $id
        | select($id != null and $id != "" and ($id|tostring) != "null")
        | {
            id: ($id|tostring),
            name: (
              $item.name
              // $item.displayName
              // $item.backupName
              // $item.backup.name
              // "(No Name)"
              | if . == null or . == "" then "(No Name)" else . end
              | tostring
            ),
            parentId: (
              $item.parentId
              // $item.parent_id
              // $item.backup.parentId
              // $item.backup.parent_id
              // ""
              | if . == null then "" else (.|tostring) end
              | if . == "null" then "" else . end
            ),
            volumeId: (
              $item.volumeId
              // $item.volume_id
              // $item.backup.volumeId
              // $item.backup.volume_id
              // ""
              | if . == null then "" else (.|tostring) end
              | if . == "null" then "" else . end
            ),
            createdAt: (
              $item.createdAt
              // $item.created_at
              // $item.backup.createdAt
              // $item.backup.created_at
              // ""
              | if . == null then "" else (.|tostring) end
              | if . == "null" then "" else . end
            ),
            status: (
              $item.status
              // $item.backupStatus
              // $item.backup.status
              // "-"
              | if . == null or . == "" then "-" else (.|tostring) end
            )
          }
      ];

    def expand($all; $seed):
      def step($s):
        ($s + [
          $all[]
          | . as $b
          | select($b.parentId != "" and (($s | index($b.parentId)) != null))
          | $b.id
        ] | unique);
      def loop($s; $n):
        if $n <= 0 then $s
        else
          (step($s)) as $ns
          | if ($ns|length) == ($s|length) then $s else loop($ns; $n - 1) end
        end;
      loop($seed; ($all|length) + 1);

    def depth_of($all; $set; $id):
      def go($cur; $seen):
        (($all | map(select(.id == $cur)) | .[0] // null) as $b
        | if $b == null then 0
          elif ($b.parentId == "" or ($set | index($b.parentId)) == null) then 0
          elif ($seen | index($b.parentId)) != null then 0
          else 1 + go($b.parentId; ($seen + [$cur]))
          end);
      go($id; []);

    backup_rows as $all
    | (
        if $needle == "" then ($all | map(.id))
        else ($all | map(select((.name | startswith($needle))) | .id))
        end
      ) as $seed
    | ($all | map(select(. as $b | ($seed | index($b.id)) != null and $b.volumeId != "") | .volumeId) | unique) as $seed_vids
    | (
        $seed + [
          $all[]
          | . as $b
          | select(
              ($seed_vids | length) > 0
              and ($seed_vids | index($b.volumeId)) != null
              and ($b.volumeId != "")
              and (
                ($b.name | startswith("auto-backup-" + $b.volumeId))
                or ($b.name | startswith("auto-backup-"))
              )
              and (($seed | index($b.id)) == null)
            )
          | $b.id
        ] | unique
      ) as $seed_plus_auto
    | expand($all; $seed_plus_auto) as $set
    | ($seed | length) as $seed_n
    | ($set | length) as $total_n
    | "META\t\($seed_n)\t\($total_n)",
      (
        $all[]
        | . as $b
        | select(($set | index($b.id)) != null)
        | (depth_of($all; $set; $b.id)) as $pd
        | (if ($seed | index($b.id)) != null then "seed" else "child" end) as $role
        | (
            if $pd > 0 then $pd
            elif $role == "child" then 1
            else 0
            end | tostring
          ) as $depth
        | [$b.id, $b.name, $depth, $role, $b.volumeId, $b.createdAt, $b.status] | @tsv
      )
  ' 2>/dev/null || true)

  local -a bak_ids=() bak_names=() bak_depths=() bak_roles=() bak_vids=() bak_created=() bak_statuses=()
  local max_depth_sort=-1

  while IFS=$'\t' read -r id name depth role volume_id created_at status; do
    [[ -z "$id" ]] && continue
    if [[ "$id" == "META" ]]; then
      continue
    fi
    [[ -z "$name" ]] && name="(No Name)"
    [[ -z "$status" || "$status" == "null" ]] && status="-"
    [[ "$depth" =~ ^[0-9]+$ ]] || depth=0
    [[ "$role" != "seed" && "$role" != "child" ]] && role="seed"
    bak_ids+=("$id")
    bak_names+=("$name")
    bak_depths+=("$depth")
    bak_roles+=("$role")
    bak_vids+=("$volume_id")
    bak_created+=("$created_at")
    bak_statuses+=("$status")
    if [[ "$role" == "seed" && -n "$volume_id" ]]; then
      found_vid=0
      for ((i = 0; i < ${#seed_volume_ids[@]}; i++)); do
        if [[ "${seed_volume_ids[$i]}" == "$volume_id" ]]; then
          found_vid=1
          break
        fi
      done
      (( found_vid == 0 )) && seed_volume_ids+=("$volume_id")
    fi
    if (( depth > max_depth_sort )); then
      max_depth_sort=$depth
    fi
  done <<< "$rows"

  ((${#bak_ids[@]} == 0)) && return 0

  # 같은 volumeId의 auto-backup 스케줄 후보를 백업보다 먼저 추가
  if ((${#seed_volume_ids[@]} > 0)); then
    schedule_list="$(list_url "$schedule_url?projectId=$PROJECT_ID")"
    schedule_resp=$(api_get_list "$schedule_label" "$schedule_list") || true

    if [[ -n "$schedule_resp" ]]; then
      schedule_rows=$(printf "%s" "$schedule_resp" | $JQ_CMD -r --argjson vids "$(printf '%s\n' "${seed_volume_ids[@]}" | $JQ_CMD -R . | $JQ_CMD -s -c .)" '
        def values:
          [
            .data?,
            .data.content?,
            .data.items?,
            .data.list?,
            .data.schedules?,
            .items?,
            .content?,
            .
          ] | .[]? | if type == "array" then .[] elif type == "object" then . else empty end;
        values
        | . as $item
        | (
            $item.id // $item.scheduleId // $item.uuid // empty
          ) as $id
        | select($id != null and ($id|tostring) != "" and ($id|tostring) != "null")
        | (
            $item.volumeId // $item.volume_id // ""
            | if . == null then "" else (.|tostring) end
            | if . == "null" then "" else . end
          ) as $vid
        | (
            (
              $item.name // $item.displayName // $item.scheduleName
              // $item.backupName // $item.backup.name // ""
              | if . == null then "" else (.|tostring) end
            ) as $raw_name
            | if $raw_name == "" then
                (if $vid != "" then ("auto-backup-" + $vid) else "(No Name)" end)
              else $raw_name
              end
          ) as $name
        | (
            $item.status // $item.scheduleStatus // "-"
            | if . == null or . == "" then "-" else (.|tostring) end
          ) as $status
        | select(
            ($vid != "" and ($vids | index($vid)) != null)
            or (
              ($vids
                | map(select(. != "") | "auto-backup-" + .)
                | map(. as $p | ($name == $p) or ($name | startswith($p + "-")))
                | any)
            )
          )
        | [$id|tostring, $name, $vid, $status] | @tsv
      ' 2>/dev/null || true)

      while IFS=$'\t' read -r sid sname svid sstatus; do
        [[ -z "$sid" ]] && continue
        [[ -z "$sname" ]] && sname="(No Name)"
        append_candidate "$schedule_label" "$sid" "$sname" "$schedule_url" "scheduleIds" "$delay" "" "$sstatus"
      done <<< "$schedule_rows"
    fi
  fi

  # 자식(증분) 우선 → 수동 부모 순으로 후보 추가
  for ((d = max_depth_sort; d >= 0; d--)); do
    for ((i = 0; i < ${#bak_ids[@]}; i++)); do
      if [[ "${bak_depths[$i]}" == "$d" ]]; then
        append_candidate "$label" "${bak_ids[$i]}" "${bak_names[$i]}" "$delete_url" "$payload_key" "$delay" \
          "${bak_depths[$i]}|${bak_roles[$i]}|${bak_vids[$i]}|${bak_created[$i]}" "${bak_statuses[$i]}"
      fi
    done
  done
}

# 백업 wave DELETE — failedList를 CB_DELETE_BACKUP_WAVE_FAILED_IDS 에 남김 (quiet)
# 반환: 0=성공 / 1=실패
_cb_delete_all_backup_wave_delete() {
  local label="$1"
  local delete_url="$2"
  local payload_key="$3"
  local delay="${4:-3}"
  local ids_json payload resp code succ failc fid

  CB_DELETE_BACKUP_WAVE_FAILED_IDS=()
  ids_json=$(json_array_for_indices "$label" "$payload_key")
  [[ "$ids_json" == "[]" ]] && return 0

  payload=$(delete_payload_for "$payload_key" "$ids_json")
  resp=""
  _cb_delete_all_http resp "${label} 삭제" "${CURL_OPTS[@]}" -X DELETE "$delete_url" -d "$payload"

  code=$($JQ_CMD -r 'if .returnCode then (.returnCode|tostring) elif .returnMessage then .returnMessage else empty end' <<<"$resp" 2>/dev/null || true)
  succ=$($JQ_CMD -r '.data.successCount // -1' <<<"$resp" 2>/dev/null || true)
  failc=$($JQ_CMD -r '.data.failedCount // -1' <<<"$resp" 2>/dev/null || true)

  while read -r fid; do
    [[ -z "$fid" ]] && continue
    CB_DELETE_BACKUP_WAVE_FAILED_IDS+=("$fid")
  done < <($JQ_CMD -r '.data.failedList[]? // empty' <<<"$resp" 2>/dev/null || true)

  [[ "$delay" -gt 0 ]] && sleep "$delay"

  if (( succ >= 1 && failc == 0 )); then
    return 0
  fi
  if [[ "$code" == "200" || "$code" == "COMMON_OK" || "$code" == "404" ]]; then
    return 0
  fi
  return 1
}

# failedList ID를 failed_parent_ids 배열에 중복 없이 누적
_cb_delete_all_backup_append_failed_parents() {
  local -n _dst="$1"
  local id found fp
  for id in "${CB_DELETE_BACKUP_WAVE_FAILED_IDS[@]}"; do
    [[ -z "$id" ]] && continue
    found=0
    for fp in "${_dst[@]}"; do
      if [[ "$fp" == "$id" ]]; then
        found=1
        break
      fi
    done
    (( found == 0 )) && _dst+=("$id")
  done
}

# 볼륨 백업 PASS 직전: 목록 재조회로 삭제 확인
_cb_delete_all_backup_pass_with_confirm() {
  local label="$1"
  local total_count="$2"
  local note="$3"
  local targets_list="$4"
  shift 4
  local ids_json

  if (( $# == 0 )); then
    _cb_delete_all_emit_batch_outcome pass "$label" "$total_count" "200" "$note" "$targets_list"
    return 0
  fi

  ids_json=$($JQ_CMD -n '$ARGS.positional' --args -- "$@")
  _cb_delete_all_emit_batch_result_kv "$label" "$total_count" "200" "$note" "$targets_list"
  if ! _cb_delete_all_confirm_async_deleted "$label" "$ids_json" 300 5; then
    _cb_delete_all_emit_batch_outcome fail "$label" "$total_count" "200" "삭제 확인 시간 초과" "$targets_list"
    return 1
  fi
  _cb_delete_all_emit_batch_pass_line "$label" "$total_count" "$targets_list"
  return 0
}

# 볼륨 백업: depth 내림차순 wave 삭제 (자식 → 부모). 콘솔은 try_step 1회만.
delete_backups_children_first() {
  local delete_url="$1"
  local delay="${2:-3}"
  local label="볼륨 백업"
  local payload_key="backupIds"
  local -a sav_ids=() sav_names=() sav_depths=()
  local -a failed_parent_ids=()
  local i d max_d=-1 have wave_count=0
  local list_endpoint retry_rows rid rname rdepth
  local -a retry_ids=() retry_names=() retry_depths=()
  local parent_set child_added
  local wave_fail=0 wave_rc=0 retry_fail=0
  local total_count=0 note="자식 우선 삭제"
  local initial_max_d=-1
  local targets_list="" line
  local fail_action="같은 볼륨의 자동 백업 스케줄/증분 백업이 남았을 수 있습니다. 프로젝트 Cinder 잔여 삭제에서 볼륨 백업 스케줄과 자동 백업을 확인하세요."

  for ((i = 0; i < ${#candidate_ids[@]}; i++)); do
    if [[ "${candidate_labels[$i]}" == "$label" && "${candidate_payload_keys[$i]}" == "$payload_key" ]]; then
      sav_ids+=("${candidate_ids[$i]}")
      sav_names+=("${candidate_names[$i]}")
      d="${candidate_extras[$i]:-0}"
      d="${d%%|*}"
      [[ "$d" =~ ^[0-9]+$ ]] || d=0
      sav_depths+=("$d")
      if (( d > max_d )); then
        max_d=$d
      fi
    fi
  done

  (( ${#sav_ids[@]} == 0 )) && return 0
  total_count=${#sav_ids[@]}
  initial_max_d=$max_d

  _cb_delete_all_remove_label_candidates "$label"

  for ((d = max_d; d >= 0; d--)); do
    have=0
    wave_count=0
    for ((i = 0; i < ${#sav_ids[@]}; i++)); do
      if [[ "${sav_depths[$i]}" == "$d" ]]; then
        append_candidate "$label" "${sav_ids[$i]}" "${sav_names[$i]}" "$delete_url" "$payload_key" "$delay" "$d"
        have=1
        wave_count=$((wave_count + 1))
      fi
    done
    (( have == 0 )) && continue

    _cb_delete_all_backup_wave_delete "$label" "$delete_url" "$payload_key" "$delay"
    wave_rc=$?
    _cb_delete_all_backup_append_failed_parents failed_parent_ids
    (( wave_rc != 0 )) && wave_fail=1
    _cb_delete_all_remove_label_candidates "$label"
  done

  # 1차 wave 전부 성공이면 재시도 없이 PASS
  if [[ "$wave_fail" -eq 0 ]]; then
    targets_list=""
    for ((i = 0; i < ${#sav_ids[@]}; i++)); do
      line="${sav_names[$i]} (${sav_ids[$i]})"
      if [[ -z "$targets_list" ]]; then
        targets_list="$line"
      else
        targets_list="$targets_list"$'\n'"$line"
      fi
    done
    if (( initial_max_d < 1 )); then
      note="즉시 삭제 완료"
    fi
    _cb_delete_all_backup_pass_with_confirm "$label" "$total_count" "$note" "$targets_list" "${sav_ids[@]}"
    return $?
  fi

  # Incremental backups exist 잔존 시: 실패 부모 기준 자식 재수집 후 1회 재시도
  # parent_set 우선순위: failedList > 전체 sav_ids
  parent_set=""
  if ((${#failed_parent_ids[@]} > 0)); then
    for ((i = 0; i < ${#failed_parent_ids[@]}; i++)); do
      parent_set="${parent_set} ${failed_parent_ids[$i]} "
    done
  else
    for ((i = 0; i < ${#sav_ids[@]}; i++)); do
      parent_set="${parent_set} ${sav_ids[$i]} "
    done
  fi

  # 자식 삭제·스케줄 반영 지연 완화
  [[ "$delay" -gt 0 ]] && sleep "$delay"

  list_endpoint="$(list_url "$DOMAIN/block-storage/volumes/backups?projectId=$PROJECT_ID")"
  local resp
  resp=$(api_get_list "$label" "$list_endpoint") || true

  retry_rows=$(printf "%s" "$resp" | $JQ_CMD -r --arg parents "$parent_set" '
    def values:
      [
        .data?,
        .data.content?,
        .data.items?,
        .data.list?,
        .data.backups?,
        .items?,
        .content?,
        .
      ] | .[]? | if type == "array" then .[] elif type == "object" then . else empty end;
    [ values
      | . as $item
      | (
          $item.id // $item.uuid // $item.backup.id // empty
        ) as $id
      | select($id != null and ($id|tostring) != "" and ($id|tostring) != "null")
      | {
          id: ($id|tostring),
          name: ($item.name // $item.displayName // $item.backupName // "(No Name)" | tostring),
          parentId: ($item.parentId // $item.parent_id // $item.backup.parentId // $item.backup.parent_id // "" | tostring | if . == "null" then "" else . end),
          volumeId: ($item.volumeId // $item.volume_id // $item.backup.volumeId // $item.backup.volume_id // "" | tostring | if . == "null" then "" else . end)
        }
    ] as $all
    | ($parents | split(" ") | map(select(length > 0))) as $plist
    | ($all | map(select(. as $b | ($plist | index($b.id)) != null and $b.volumeId != "") | .volumeId) | unique) as $pvids
    | def expand($seed):
        def step($s):
          ($s + [
            $all[]
            | . as $b
            | select($b.parentId != "" and (($s | index($b.parentId)) != null))
            | $b.id
          ] | unique);
        def loop($s; $n):
          if $n <= 0 then $s
          else (step($s)) as $ns
            | if ($ns|length) == ($s|length) then $s else loop($ns; $n - 1) end
          end;
        loop($seed; ($all|length) + 1);
      def depth_of($set; $id):
        def go($cur; $seen):
          (($all | map(select(.id == $cur)) | .[0] // null) as $b
          | if $b == null then 0
            elif ($b.parentId == "" or ($set | index($b.parentId)) == null) then 0
            elif ($seen | index($b.parentId)) != null then 0
            else 1 + go($b.parentId; ($seen + [$cur]))
            end);
        go($id; []);
    (
      $plist + [
        $all[]
        | . as $b
        | select(
            ($pvids | length) > 0
            and ($pvids | index($b.volumeId)) != null
            and ($b.volumeId != "")
            and ($b.name | startswith("auto-backup-"))
            and (($plist | index($b.id)) == null)
          )
        | $b.id
      ] | unique
    ) as $seed_plus
    | expand($seed_plus) as $set
    | $all[]
    | . as $b
    | select(($set | index($b.id)) != null)
    | (depth_of($set; $b.id)) as $pd
    | (
        if $pd > 0 then $pd
        elif (($plist | index($b.id)) == null) then 1
        else 0
        end | tostring
      ) as $depth
    | [$b.id, $b.name, $depth] | @tsv
  ' 2>/dev/null || true)

  child_added=0
  max_d=-1
  while IFS=$'\t' read -r rid rname rdepth; do
    [[ -z "$rid" ]] && continue
    [[ "$rdepth" =~ ^[0-9]+$ ]] || rdepth=0
    retry_ids+=("$rid")
    retry_names+=("$rname")
    retry_depths+=("$rdepth")
    if (( rdepth > 0 )); then
      child_added=1
    fi
    if (( rdepth > max_d )); then
      max_d=$rdepth
    fi
  done <<< "$retry_rows"

  # 자식이 새로 발견된 경우에만 재시도. 부모만 있으면 같은 부모 재삭제 생략.
  if [[ "$child_added" -eq 1 ]]; then
    retry_fail=0
    _cb_delete_all_remove_label_candidates "$label"
    for ((d = max_d; d >= 0; d--)); do
      have=0
      wave_count=0
      for ((i = 0; i < ${#retry_ids[@]}; i++)); do
        if [[ "${retry_depths[$i]}" == "$d" ]]; then
          append_candidate "$label" "${retry_ids[$i]}" "${retry_names[$i]}" "$delete_url" "$payload_key" "$delay" "$d"
          have=1
          wave_count=$((wave_count + 1))
        fi
      done
      (( have == 0 )) && continue

      _cb_delete_all_backup_wave_delete "$label" "$delete_url" "$payload_key" "$delay"
      wave_rc=$?
      (( wave_rc != 0 )) && retry_fail=1
      _cb_delete_all_remove_label_candidates "$label"
    done

    note="자식 우선 삭제 (재시도 포함)"
    # 재시도 wave 전부 성공이면 초기 wave_fail을 되돌림
    if [[ "$retry_fail" -eq 0 ]]; then
      wave_fail=0
    else
      wave_fail=1
    fi
  fi

  targets_list=""
  for ((i = 0; i < ${#sav_ids[@]}; i++)); do
    line="${sav_names[$i]} (${sav_ids[$i]})"
    if [[ -z "$targets_list" ]]; then
      targets_list="$line"
    else
      targets_list="$targets_list"$'\n'"$line"
    fi
  done

  if [[ "$wave_fail" -eq 0 ]]; then
    if (( initial_max_d < 1 )) && [[ "$note" == "자식 우선 삭제" ]]; then
      note="즉시 삭제 완료"
    fi
    # 재시도로 추가된 자식 ID도 목록에서 사라졌는지 확인
    if ((${#retry_ids[@]} > 0)); then
      _cb_delete_all_backup_pass_with_confirm "$label" "$total_count" "$note" "$targets_list" \
        "${sav_ids[@]}" "${retry_ids[@]}"
    else
      _cb_delete_all_backup_pass_with_confirm "$label" "$total_count" "$note" "$targets_list" "${sav_ids[@]}"
    fi
    return $?
  fi
  _cb_delete_all_emit_batch_outcome fail "$label" "$total_count" "" "증분 종속 삭제 실패" "$targets_list" "$fail_action"
  return 1
}

# 삭제 후보 목록 출력
print_candidates() {
  local count
  count=$(candidate_count)
  _cb_delete_all_print_candidate_groups "삭제 후보" \
    "Name Filter" "$DELETE_NAME_MATCH" \
    "Delete Targets" "$count"
}

# 라벨·payload_key에 맞는 후보 ID JSON 배열
json_array_for_indices() {
  local label="$1"
  local payload_key="$2"
  local ids=()
  local i

  for ((i = 0; i < ${#candidate_ids[@]}; i++)); do
    if [[ "${candidate_labels[$i]}" == "$label" && "${candidate_payload_keys[$i]}" == "$payload_key" ]]; then
      ids+=("${candidate_ids[$i]}")
    fi
  done

  if [[ ${#ids[@]} -eq 0 ]]; then
    printf "[]"
  else
    printf "%s\n" "${ids[@]}" | $JQ_CMD -R . | $JQ_CMD -s -c .
  fi
}

# payload_key별 DELETE body 생성
delete_payload_for() {
  local payload_key="$1"
  local ids_json="$2"

  case "$payload_key" in
    serverIds)
      printf '{"serverIds":%s,"migGpuServerIds":[],"projectId":"%s"}' "$ids_json" "$PROJECT_ID"
      ;;
    snapshotIds)
      printf '{"snapshotIds":%s,"projectId":"%s"}' "$ids_json" "$PROJECT_ID"
      ;;
    keypairNames)
      printf '{"keypairNames":%s}' "$ids_json"
      ;;
    thresholdIds)
      # 임계치 알람: DELETE /threshold body {"ids":[숫자]}
      printf '{"ids":%s}' "$($JQ_CMD -c 'map(tonumber? // .)' <<<"$ids_json")"
      ;;
    *)
      printf '{"%s":%s}' "$payload_key" "$ids_json"
      ;;
  esac
}

# 실패 응답·후보에서 실패 대상 이름(ID) 목록 문자열
get_failed_targets_joined() {
  local label="$1"
  local payload_key="$2"
  local resp="$3"
  local failed_list=""
  local -a failed_targets=()
  local i fid found joined="" item

  if [[ -n "$resp" ]]; then
    failed_list=$($JQ_CMD -r '.data.failedList[]? // empty' <<<"$resp" 2>/dev/null)
  fi

  if [[ -n "$failed_list" ]]; then
    while read -r fid; do
      [[ -z "$fid" ]] && continue
      found=0
      for ((i = 0; i < ${#candidate_ids[@]}; i++)); do
        if [[ "${candidate_labels[$i]}" == "$label" && "${candidate_ids[$i]}" == "$fid" ]]; then
          failed_targets+=("${candidate_names[$i]} ($fid)")
          found=1
          break
        fi
      done
      if [[ "$found" -eq 0 ]]; then
        failed_targets+=("Unknown ($fid)")
      fi
    done <<< "$failed_list"
  fi

  # failedList로 못 찾으면 해당 라벨·payload 후보 전부 나열
  if [[ ${#failed_targets[@]} -eq 0 ]]; then
    for ((i = 0; i < ${#candidate_ids[@]}; i++)); do
      if [[ "${candidate_labels[$i]}" == "$label" && "${candidate_payload_keys[$i]}" == "$payload_key" ]]; then
        failed_targets+=("${candidate_names[$i]} (${candidate_ids[$i]})")
      fi
    done
  fi

  if [[ ${#failed_targets[@]} -gt 0 ]]; then
    for item in "${failed_targets[@]}"; do
      if [[ -z "$joined" ]]; then
        joined="      - $item"
      else
        joined="$joined"$'\n'"      - $item"
      fi
    done
    printf "%s" "$joined"
  fi
}

# 라벨·payload 단위 배치 DELETE — 실패하면 다시 조회해서 남은 것만 최대 CB_DELETE_ALL_MAX_ATTEMPTS번
# (VM 삭제 직후 볼륨 분리 중 "in use" 등 잠깐 막히는 경우 대응, UI 잔여 리소스 삭제와 같은 방식)
delete_batch() {
  local label="$1" delete_url="$2" payload_key="$3" delay="${4:-3}"
  local max="$CB_DELETE_ALL_MAX_ATTEMPTS" attempt left

  [[ "$max" =~ ^[1-9][0-9]*$ ]] || max=3
  # try_step 밖(카운터를 직접 올리는 경로)·quiet wave는 중복 집계를 피하려고 1번만
  _cb_delete_all_in_try_step || max=1
  [[ "${CB_DELETE_ALL_QUIET:-}" == "1" ]] && max=1

  for ((attempt = 1; attempt <= max; attempt++)); do
    if (( attempt > 1 )); then
      _cb_delete_all_drop_gone_candidates "$label" "$payload_key"
      left=$($JQ_CMD 'length' <<<"$(json_array_for_indices "$label" "$payload_key")")
      if [[ "${left:-0}" -eq 0 ]]; then
        echo "✔ 다시 조회해 보니 남은 ${label} 없음 — 삭제 완료"
        unset CB_STEP_LAST_FAIL_NOTE 2>/dev/null || true
        _cb_delete_all_emit_batch_pass_line "$label" 0 ""
        return 0
      fi
      echo "🔁 남은 ${label} ${left}개 다시 삭제 (${attempt}/${max}) — ${CB_DELETE_ALL_RETRY_DELAY}초 후"
      sleep "$CB_DELETE_ALL_RETRY_DELAY"
    fi
    if (( attempt < max )); then
      if CB_DELETE_ALL_ATTEMPT_NONFINAL=1 _cb_delete_all_delete_batch_once "$label" "$delete_url" "$payload_key" "$delay"; then
        unset CB_STEP_LAST_FAIL_NOTE 2>/dev/null || true
        return 0
      fi
    else
      _cb_delete_all_delete_batch_once "$label" "$delete_url" "$payload_key" "$delay"
      return $?
    fi
  done
  return 1
}

# 배치 DELETE 1회 (성공/실패 집계·로그·비동기 대기)
_cb_delete_all_delete_batch_once() {
  local label="$1"
  local delete_url="$2"
  local payload_key="$3"
  local delay="${4:-3}"
  local ids_json payload resp code succ failc item_count
  local targets_list="" i line is_async=0
  local targets_joined msg err_msg="" short_code="" reason_part
  local actual_fail actual_succ
  local outcome="" outcome_note="" outcome_code=""
  local delete_http=""

  ids_json=$(json_array_for_indices "$label" "$payload_key")
  [[ "$ids_json" == "[]" ]] && return 0

  item_count=$($JQ_CMD '. | length' <<<"$ids_json")
  payload=$(delete_payload_for "$payload_key" "$ids_json")

  # 대상 이름·ID 목록
  for ((i = 0; i < ${#candidate_ids[@]}; i++)); do
    if [[ "${candidate_labels[$i]}" == "$label" && "${candidate_payload_keys[$i]}" == "$payload_key" ]]; then
      line="${candidate_names[$i]} (${candidate_ids[$i]})"
      if [[ -z "$targets_list" ]]; then
        targets_list="$line"
      else
        targets_list="$targets_list"$'\n'"$line"
      fi
    fi
  done

  if [[ "$label" == "인스턴스" || "$label" == "볼륨" || "$label" == "로드밸런서" \
      || "$label" == "이미지" || "$label" == "인스턴스 스냅샷" || "$label" == "볼륨 스냅샷" \
      || "$label" == "라우터" || "$label" == "세그먼트" || "$label" == "세그먼트 서브넷" \
      || "$label" == "static 포트" || "$label" == "연결 없는 포트" || "$label" == "보안그룹" || "$label" == "키페어" \
      || "$label" == "인스턴스 유형" || "$label" == "배치 그룹" \
      || "$label" == "볼륨 타입" || "$label" == "볼륨 그룹" || "$label" == "볼륨 그룹 타입" \
      || "$label" == "볼륨 QoS" || "$label" == "볼륨 백업 스케줄" ]]; then
    is_async=1
  fi

  # try_step 헤더가 있을 때는 중복 📦 헤더 생략
  if [[ "${CB_DELETE_ALL_QUIET:-}" != "1" ]] && ! _cb_delete_all_in_try_step; then
    echo "📦 ${label} 삭제"
    if declare -f ui_divider >/dev/null 2>&1; then
      ui_divider thin
    fi
  fi

  resp=""
  _cb_delete_all_http resp "${label} 삭제" "${CURL_OPTS[@]}" -X DELETE "$delete_url" -d "$payload"
  if [[ -z "$resp" ]]; then
    targets_joined=$(get_failed_targets_joined "$label" "$payload_key" "")
    if [[ -n "$targets_joined" ]]; then
      msg="$label 삭제 [사유: 응답 없음]"$'\n'"    대상 자원:"$'\n'"$targets_joined"
    else
      msg="$label 삭제 [사유: 응답 없음]"
    fi
    _cb_delete_all_bump_counters fail "$item_count" "$msg"
    _cb_delete_all_emit_batch_outcome fail "$label" "$item_count" "" "응답 없음" "${targets_joined:-$targets_list}"
    return 1
  fi

  code=$($JQ_CMD -r 'if .returnCode then (.returnCode|tostring) elif .returnMessage then .returnMessage else empty end' <<<"$resp")
  succ=$($JQ_CMD -r '.data.successCount // -1' <<<"$resp")
  failc=$($JQ_CMD -r '.data.failedCount // -1' <<<"$resp")

  if (( succ >= 1 && failc == 0 )); then
    outcome=pass
    outcome_code="$code"
    if [[ "$is_async" -eq 1 ]]; then
      outcome_note="삭제 요청 접수"
    else
      outcome_note=""
    fi
  elif [[ "$code" == "200" || "$code" == "COMMON_OK" ]]; then
    outcome=pass
    outcome_code="$code"
    outcome_note=""
  elif [[ "$code" == "404" ]]; then
    outcome=pass
    outcome_code="$code"
    outcome_note="이미 삭제됨"
  else
    # still in use 등 — 재시도 (콘솔 노이즈 최소화)
    _cb_delete_all_retry_on_response "$resp" "still in use" "$label" "$delete_url" "$payload" 15
    if [[ "${CB_RETRY_PERFORMED:-0}" -eq 1 ]]; then
      resp="$CB_RETRY_RESP"
      code=$($JQ_CMD -r 'if .returnCode then (.returnCode|tostring) elif .returnMessage then .returnMessage else empty end' <<<"$resp")
      succ=$($JQ_CMD -r '.data.successCount // -1' <<<"$resp")
      failc=$($JQ_CMD -r '.data.failedCount // -1' <<<"$resp")
      err_msg=$(_cb_delete_all_extract_batch_err_msg "$resp")
      short_code=$(_cb_delete_all_short_fail_code "$resp")

      if (( succ >= 1 && failc == 0 )) || [[ "$code" == "200" || "$code" == "COMMON_OK" ]]; then
        outcome=pass
        outcome_code="$code"
        outcome_note=""
      else
        if (( failc >= 0 )); then
          actual_fail=$failc
          actual_succ=$((item_count - failc))
          [[ $actual_succ -lt 0 ]] && actual_succ=0
          if ! _cb_delete_all_in_try_step && [[ "${CB_DELETE_ALL_QUIET:-}" != "1" ]]; then
            fail=$((fail + actual_fail))
            success=$((success + actual_succ))
            total=$((total + item_count))
          fi
        else
          _cb_delete_all_bump_counters fail "$item_count"
        fi

        targets_joined=$(get_failed_targets_joined "$label" "$payload_key" "$resp")
        reason_part=""
        if [[ -n "$short_code" ]]; then
          reason_part=" [사유: $short_code]"
        fi
        if [[ -n "$targets_joined" ]]; then
          msg="$label 삭제$reason_part [code=$code, failed=$failc]"$'\n'"    대상 자원:"$'\n'"$targets_joined"
        else
          msg="$label 삭제$reason_part [code=$code, failed=$failc]"
        fi
        if ! _cb_delete_all_in_try_step && [[ "${CB_DELETE_ALL_QUIET:-}" != "1" ]]; then
          [[ -n "$msg" ]] && failed_steps+=("$msg")
        fi
        outcome=fail
        outcome_code="$code"
        # Cause는 간결 요약만 (HTML errorMessageList 원문은 콘솔 Message로 출력하지 않음)
        outcome_note="재시도 후 실패${short_code:+ ($short_code)}"
        targets_list="${targets_joined:-$targets_list}"
        export CB_STEP_LAST_FAIL_NOTE="$outcome_note"
      fi
    else
      if (( failc >= 0 )); then
        actual_fail=$failc
        actual_succ=$((item_count - failc))
        [[ $actual_succ -lt 0 ]] && actual_succ=0
        if ! _cb_delete_all_in_try_step && [[ "${CB_DELETE_ALL_QUIET:-}" != "1" ]]; then
          fail=$((fail + actual_fail))
          success=$((success + actual_succ))
          total=$((total + item_count))
        fi
      else
        _cb_delete_all_bump_counters fail "$item_count"
      fi

      err_msg=$(_cb_delete_all_extract_batch_err_msg "$resp")
      short_code=$(_cb_delete_all_short_fail_code "$resp")
      targets_joined=$(get_failed_targets_joined "$label" "$payload_key" "$resp")
      reason_part=""
      if [[ -n "$short_code" ]]; then
        reason_part=" [사유: $short_code]"
      fi
      if [[ -n "$targets_joined" ]]; then
        msg="$label 삭제$reason_part [code=$code, failed=$failc]"$'\n'"    대상 자원:"$'\n'"$targets_joined"
      else
        msg="$label 삭제$reason_part [code=$code, failed=$failc]"
      fi
      if ! _cb_delete_all_in_try_step && [[ "${CB_DELETE_ALL_QUIET:-}" != "1" ]]; then
        [[ -n "$msg" ]] && failed_steps+=("$msg")
      fi
      outcome=fail
      outcome_code="$code"
      # Cause는 간결 요약만 (HTML errorMessageList 원문은 콘솔 Message로 출력하지 않음)
      outcome_note="삭제 실패${short_code:+ ($short_code)}"
      targets_list="${targets_joined:-$targets_list}"
      export CB_STEP_LAST_FAIL_NOTE="$outcome_note"
    fi
  fi

  # 실패 시 화면 결과 블록만 출력 (파일 전용 detail append 없음)
  if [[ "$outcome" != "pass" ]]; then
    _cb_delete_all_emit_batch_outcome fail "$label" "$item_count" "$outcome_code" "$outcome_note" "$targets_list"
    return 1
  fi

  # DELETE 응답 HTTP는 GET 확인 전에 보존
  delete_http="${SAFE_CURL_HTTP_CODE:-}"

  # quiet wave: 콘솔 생략, sleep만
  if [[ "${CB_DELETE_ALL_QUIET:-}" == "1" ]]; then
    [[ "$delay" -gt 0 ]] && sleep "$delay"
    _cb_delete_all_bump_counters pass "$item_count"
    return 0
  fi

  # 삭제 결과(API) → (비동기면 GET 확인) → PASS
  _cb_delete_all_emit_batch_result_kv "$label" "$item_count" "$outcome_code" "$outcome_note" \
    "$targets_list" "$delete_http"

  if [[ "$is_async" -eq 1 ]]; then
    if ! _cb_delete_all_confirm_async_deleted "$label" "$ids_json" 300 5; then
      msg="$label 삭제 [사유: 삭제 확인 시간 초과]"
      _cb_delete_all_bump_counters fail "$item_count" "$msg"
      SAFE_CURL_HTTP_CODE="$delete_http"
      _cb_delete_all_emit_batch_outcome fail "$label" "$item_count" "$outcome_code" \
        "삭제 확인 시간 초과" "$targets_list"
      return 1
    fi
  elif [[ "$delay" -gt 0 ]]; then
    sleep "$delay"
  fi

  _cb_delete_all_emit_batch_pass_line "$label" "$item_count" "$targets_list"
  _cb_delete_all_bump_counters pass "$item_count"
  return 0
}

# 라우터 정적경로 제거 — try_step 1회 + 내부 PUT은 safe_curl, 결과는 PASS 1회
remove_static_routes() {
  local r p router_id router_name port_ip payload resp code
  local target_desc last_ok_target="" last_ok_code="200"
  local did=0 fail_any=0 only_404=1

  [[ ${#router_ids[@]} -eq 0 || ${#static_port_ips[@]} -eq 0 ]] && return 0

  if ! _cb_delete_all_in_try_step; then
    echo "▶ 라우터 정적경로 제거"
    if declare -f ui_divider >/dev/null 2>&1; then
      ui_divider thin
    fi
  fi

  for ((r = 0; r < ${#router_ids[@]}; r++)); do
    router_id="${router_ids[$r]}"
    router_name="${router_names[$r]}"

    for ((p = 0; p < ${#static_port_ips[@]}; p++)); do
      port_ip="${static_port_ips[$p]}"
      [[ -z "$port_ip" || "$port_ip" == "null" ]] && continue
      payload='{"router":{"routes":[{"destination":"100.100.100.0/24","nexthop":"'"$port_ip"'"}]}}'
      target_desc="$router_name ($router_id) / nexthop=$port_ip"
      resp=""
      _cb_delete_all_http resp "라우터 정적경로 제거" "${CURL_OPTS[@]}" \
        -X PUT "$DOMAIN/network/routers/${router_id}/remove-extraroutes" -d "$payload"
      code=$($JQ_CMD -r '.returnCode // .status // empty' <<<"$resp" 2>/dev/null)
      did=1
      if [[ "$code" == "200" || "$code" == 200 || "$code" == "COMMON_OK" ]]; then
        only_404=0
        last_ok_code="$code"
        last_ok_target="$target_desc"
        if ! _cb_delete_all_in_try_step; then
          ((total++))
          ((success++))
        fi
      elif [[ "$code" == "404" || "$code" == 404 || "$code" == "NOT_FOUND" ]]; then
        last_ok_code="$code"
        last_ok_target="$target_desc"
        if ! _cb_delete_all_in_try_step; then
          ((total++))
          ((success++))
        fi
      else
        fail_any=1
        only_404=0
        if ! _cb_delete_all_in_try_step; then
          ((total++))
          ((fail++))
          failed_steps+=("정적경로 제거 - $target_desc")
        fi
        export CB_STEP_LAST_FAIL_NOTE="정적경로 제거 실패 (code=${code:-?})"
      fi
    done
  done

  (( did == 0 )) && return 0
  if [[ "$fail_any" -eq 1 ]]; then
    _cb_delete_all_emit_batch_outcome fail "정적경로" 1 "${code:-}" "제거 실패" "${target_desc:-}"
    return 1
  fi
  if [[ "$only_404" -eq 1 ]]; then
    if declare -f cb_step_skip >/dev/null 2>&1; then
      cb_step_skip "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:-라우터 정적경로 제거}" "Note" "이미 제거됨"
    else
      export CB_TRY_STEP_IS_SKIP=1
      echo "⚠️ SKIP | - | - | 라우터 정적경로 제거 — 이미 제거됨"
    fi
    return 0
  fi
  _cb_delete_all_emit_batch_outcome pass "정적경로" 1 "$last_ok_code" "" "$last_ok_target"
  return 0
}

# 라우터 서브넷 인터페이스 제거 — try_step 1회 + 내부 PUT은 safe_curl, 결과는 PASS 1회
remove_router_interfaces() {
  local r s router_id router_name subnet_id subnet_name payload resp code
  local target_desc last_ok_target="" last_ok_code="200"
  local did=0 fail_any=0 only_404=1

  [[ ${#router_ids[@]} -eq 0 || ${#subnet_ids[@]} -eq 0 ]] && return 0

  if ! _cb_delete_all_in_try_step; then
    echo "▶ 라우터 IP 대역 제거"
    if declare -f ui_divider >/dev/null 2>&1; then
      ui_divider thin
    fi
  fi

  for ((r = 0; r < ${#router_ids[@]}; r++)); do
    router_id="${router_ids[$r]}"
    router_name="${router_names[$r]}"

    for ((s = 0; s < ${#subnet_ids[@]}; s++)); do
      subnet_id="${subnet_ids[$s]}"
      subnet_name="${subnet_names[$s]}"
      payload='{"subnetId":"'"$subnet_id"'"}'
      target_desc="$router_name ($router_id) / $subnet_name ($subnet_id)"
      resp=""
      _cb_delete_all_http resp "라우터 인터페이스 제거" "${CURL_OPTS[@]}" \
        -X PUT "$DOMAIN/network/routers/${router_id}/remove-router-interface" -d "$payload"
      code=$($JQ_CMD -r '.returnCode // .status // empty' <<<"$resp" 2>/dev/null)
      did=1
      if [[ "$code" == "200" || "$code" == 200 || "$code" == "COMMON_OK" ]]; then
        only_404=0
        last_ok_code="$code"
        last_ok_target="$target_desc"
        if ! _cb_delete_all_in_try_step; then
          ((total++))
          ((success++))
        fi
      elif [[ "$code" == "404" || "$code" == 404 || "$code" == "NOT_FOUND" ]]; then
        last_ok_code="$code"
        last_ok_target="$target_desc"
        if ! _cb_delete_all_in_try_step; then
          ((total++))
          ((success++))
        fi
      else
        fail_any=1
        only_404=0
        if ! _cb_delete_all_in_try_step; then
          ((total++))
          ((fail++))
          failed_steps+=("라우터 인터페이스 제거 - $target_desc")
        fi
        export CB_STEP_LAST_FAIL_NOTE="라우터 인터페이스 제거 실패 (code=${code:-?})"
      fi
    done
  done

  (( did == 0 )) && return 0
  if [[ "$fail_any" -eq 1 ]]; then
    _cb_delete_all_emit_batch_outcome fail "라우터 인터페이스" 1 "${code:-}" "제거 실패" "${target_desc:-}"
    return 1
  fi
  if [[ "$only_404" -eq 1 ]]; then
    if declare -f cb_step_skip >/dev/null 2>&1; then
      cb_step_skip "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:-라우터 인터페이스 제거}" "Note" "이미 제거됨"
    else
      export CB_TRY_STEP_IS_SKIP=1
      echo "⚠️ SKIP | - | - | 라우터 인터페이스 제거 — 이미 제거됨"
    fi
    return 0
  fi
  _cb_delete_all_emit_batch_outcome pass "라우터 인터페이스" 1 "$last_ok_code" "" "$last_ok_target"
  return 0
}

_cb_delete_all_try_static_routes() {
  local at_id="${1:--}"
  [[ ${#router_ids[@]} -eq 0 || ${#static_port_ips[@]} -eq 0 ]] && return 0
  if declare -f try_step >/dev/null 2>&1; then
    _cb_delete_all_try_step "$at_id" "라우터 정적경로 제거" remove_static_routes
  else
    remove_static_routes
  fi
}

_cb_delete_all_try_router_interfaces() {
  local at_id="${1:--}"
  [[ ${#router_ids[@]} -eq 0 || ${#subnet_ids[@]} -eq 0 ]] && return 0
  if declare -f try_step >/dev/null 2>&1; then
    _cb_delete_all_try_step "$at_id" "라우터 인터페이스 제거" remove_router_interfaces
  else
    remove_router_interfaces
  fi
}

# ---------------------------------------------------------------------------
# UI 자동화 잔여 리소스 삭제(resource-cleanup.mjs) 방식 이식 (2026-12-03)
# - 임계치 알람 삭제, 삭제 대상 VM에 연결된 볼륨·그 볼륨의 스냅샷/백업 스케줄 자동 포함
# - 실패 시 남은 것만 다시 조회해서 최대 CB_DELETE_ALL_MAX_ATTEMPTS번 삭제
# - 그래도 남으면 무엇이 쓰고 있어서 남았는지 사후 점검 출력
# ---------------------------------------------------------------------------
CB_DELETE_ALL_MAX_ATTEMPTS="${CB_DELETE_ALL_MAX_ATTEMPTS:-3}"
CB_DELETE_ALL_RETRY_DELAY="${CB_DELETE_ALL_RETRY_DELAY:-15}"

# 목록 응답에서 항목 꺼내기 (data 배열, 또는 data 객체 안 첫 배열)
_CB_DA_JQ_ITEMS='def items:
  (if (.data? // null) == null then . else .data end) as $d
  | if ($d | type) == "array" then $d[]
    elif ($d | type) == "object" then ((([$d[] | arrays] | .[0]) // [])[])
    else empty end;
'

# 후보에 같은 라벨·ID가 이미 있는지
_cb_delete_all_has_candidate() {
  local label="$1" id="$2" i
  for ((i = 0; i < ${#candidate_ids[@]}; i++)); do
    [[ "${candidate_labels[$i]}" == "$label" && "${candidate_ids[$i]}" == "$id" ]] && return 0
  done
  return 1
}

# 후보 배열에서 라벨·ID 하나 제거
_cb_delete_all_remove_candidate() {
  local label="$1" id="$2"
  local -a nl=() ni=() nn=() ns=() nu=() nk=() nd=() ne=()
  local i
  for ((i = 0; i < ${#candidate_ids[@]}; i++)); do
    [[ "${candidate_labels[$i]}" == "$label" && "${candidate_ids[$i]}" == "$id" ]] && continue
    nl+=("${candidate_labels[$i]}")
    ni+=("${candidate_ids[$i]}")
    nn+=("${candidate_names[$i]}")
    ns+=("${candidate_statuses[$i]}")
    nu+=("${candidate_delete_urls[$i]}")
    nk+=("${candidate_payload_keys[$i]}")
    nd+=("${candidate_delays[$i]}")
    ne+=("${candidate_extras[$i]}")
  done
  candidate_labels=("${nl[@]}")
  candidate_ids=("${ni[@]}")
  candidate_names=("${nn[@]}")
  candidate_statuses=("${ns[@]}")
  candidate_delete_urls=("${nu[@]}")
  candidate_payload_keys=("${nk[@]}")
  candidate_delays=("${nd[@]}")
  candidate_extras=("${ne[@]}")
}

# 후보를 라벨 첫 등장 순서로 묶어 다시 정렬 (나중에 추가한 연결 볼륨 등이 번호 순서대로 보이게)
_cb_delete_all_sort_candidates_by_label() {
  local -a order=() nl=() ni=() nn=() ns=() nu=() nk=() nd=() ne=()
  local i g seen label
  for ((i = 0; i < ${#candidate_ids[@]}; i++)); do
    seen=0
    for label in "${order[@]}"; do
      [[ "$label" == "${candidate_labels[$i]}" ]] && { seen=1; break; }
    done
    (( seen == 0 )) && order+=("${candidate_labels[$i]}")
  done
  for label in "${order[@]}"; do
    for ((i = 0; i < ${#candidate_ids[@]}; i++)); do
      [[ "${candidate_labels[$i]}" == "$label" ]] || continue
      nl+=("${candidate_labels[$i]}")
      ni+=("${candidate_ids[$i]}")
      nn+=("${candidate_names[$i]}")
      ns+=("${candidate_statuses[$i]}")
      nu+=("${candidate_delete_urls[$i]}")
      nk+=("${candidate_payload_keys[$i]}")
      nd+=("${candidate_delays[$i]}")
      ne+=("${candidate_extras[$i]}")
    done
  done
  candidate_labels=("${nl[@]}")
  candidate_ids=("${ni[@]}")
  candidate_names=("${nn[@]}")
  candidate_statuses=("${ns[@]}")
  candidate_delete_urls=("${nu[@]}")
  candidate_payload_keys=("${nk[@]}")
  candidate_delays=("${nd[@]}")
  candidate_extras=("${ne[@]}")
}

# 임계치 알람 후보 (ID는 policyId, 삭제 body는 숫자 배열)
collect_threshold_alarms() {
  local resp rows id name status
  resp=$(api_get_list "임계치 알람" "$(list_url "$DOMAIN/threshold")") || return 0
  rows=$(printf '%s' "$resp" | $JQ_CMD -r --arg needle "$DELETE_NAME_MATCH" "$_CB_DA_JQ_ITEMS"'
    items | . as $a
    | (($a.name // $a.policyName // $a.alarmName // "") | tostring) as $n
    | (($a.policyId // $a.id // "") | tostring) as $id
    | select($id != "" and $id != "null" and $n != "")
    | select($needle == "" or ($n | startswith($needle)))
    | [$id, $n, (($a.status // $a.state // "-") | tostring)] | @tsv
  ' 2>/dev/null || true)
  while IFS=$'\t' read -r id name status; do
    [[ -z "$id" ]] && continue
    append_candidate "임계치 알람" "$id" "$name" "$DOMAIN/threshold" "thresholdIds" 3 "" "$status"
  done <<< "$rows"
}

# 볼륨 ID 목록에 속한 스냅샷·백업 스케줄을 이름과 상관없이 후보에 추가 (추가 개수 → _CB_DA_ADDED)
_cb_delete_all_collect_by_volume() {
  local label="$1" base="$2" payload_key="$3" delay="$4" vids="$5"
  local resp rows id name status
  _CB_DA_ADDED=0
  resp=$(api_get_list "$label" "$(list_url "${base}?projectId=$PROJECT_ID")") || return 0
  rows=$(printf '%s' "$resp" | $JQ_CMD -r --argjson vids "$vids" "$_CB_DA_JQ_ITEMS"'
    items | . as $s
    | (($s.volumeId // $s.volume_id // $s.volume.id // "") | tostring) as $vid
    | select($vid != "" and ($vids | index($vid)) != null)
    | (($s.id // $s.scheduleId // $s.uuid // "") | tostring) as $id
    | select($id != "" and $id != "null")
    | [$id,
       (if (($s.name // "") | tostring) == "" then "(이름 없음 " + $id[0:8] + ")" else ($s.name | tostring) end),
       (($s.status // "-") | tostring)] | @tsv
  ' 2>/dev/null || true)
  while IFS=$'\t' read -r id name status; do
    [[ -z "$id" ]] && continue
    _cb_delete_all_has_candidate "$label" "$id" && continue
    append_candidate "$label" "$id" "$name" "$base" "$payload_key" "$delay" "" "$status"
    ((_CB_DA_ADDED++))
  done <<< "$rows"
}

# 삭제 대상 VM에 연결된 볼륨(부트 볼륨은 이름이 없거나 prefix와 다름)과
# 삭제 대상 볼륨의 스냅샷·백업 스케줄을 이름과 상관없이 후보에 추가
collect_related_candidates() {
  local server_ids volume_ids resp rows id name status extra
  local add_vol=0 add_snap=0 add_sched=0

  server_ids=$(json_array_for_indices "인스턴스" "serverIds")
  if [[ "$server_ids" != "[]" ]]; then
    resp=$(api_get_list "볼륨" "$(list_url "$DOMAIN/block-storage/volumes?projectId=$PROJECT_ID")") || resp=""
    if [[ -n "$resp" ]]; then
      rows=$(printf '%s' "$resp" | $JQ_CMD -r --argjson sids "$server_ids" "$_CB_DA_JQ_ITEMS"'
        items | . as $v
        | (($v.id // "") | tostring) as $id
        | select($id != "" and $id != "null")
        | select([$v.attachments[]? | ((.serverId // .server_id // "") | tostring)]
                 | any(. as $s | ($sids | index($s)) != null))
        | [$id,
           (if (($v.name // "") | tostring) == "" then "(이름 없음 " + $id[0:8] + ")" else ($v.name | tostring) end),
           (($v.status // $v.volumeStatus // "-") | tostring),
           ((if ($v.volumeType | type) == "object" then $v.volumeType.name
             else ($v.volumeTypeName // $v.volumeType // "") end) // "" | tostring)] | @tsv
      ' 2>/dev/null || true)
      while IFS=$'\t' read -r id name status extra; do
        [[ -z "$id" ]] && continue
        _cb_delete_all_has_candidate "볼륨" "$id" && continue
        append_candidate "볼륨" "$id" "$name" "$DOMAIN/block-storage/volumes" "volumeIds" 5 "$extra" "$status"
        ((add_vol++))
      done <<< "$rows"
    fi
  fi

  volume_ids=$(json_array_for_indices "볼륨" "volumeIds")
  if [[ "$volume_ids" != "[]" ]]; then
    _cb_delete_all_collect_by_volume "볼륨 스냅샷" "$DOMAIN/block-storage/volumes/snapshots" "snapshotIds" 8 "$volume_ids"
    add_snap=$_CB_DA_ADDED
    _cb_delete_all_collect_by_volume "볼륨 백업 스케줄" "$DOMAIN/block-storage/volumes/backups-schedule" "scheduleIds" 3 "$volume_ids"
    add_sched=$_CB_DA_ADDED
  fi

  collect_subnet_ports
  local add_port=$_CB_DA_ADDED

  if (( add_vol + add_snap + add_sched + add_port > 0 )); then
    echo "➕ 이름과 상관없이 같이 지울 자원 추가: VM 연결 볼륨 ${add_vol}개 · 볼륨 스냅샷 ${add_snap}개 · 백업 스케줄 ${add_sched}개 · 연결 없는 포트 ${add_port}개"
  fi
  _cb_delete_all_sort_candidates_by_label
}

# 삭제 대상 서브넷에 남아 서브넷 삭제를 막는 "연결 없는 포트"를 이름과 상관없이 후보에 추가 (2026-12-03 사용자 결정)
# - 서브넷 삭제 409(One or more ports have an IP allocation from this subnet) 대응
# - 대상: 아무 데도 안 붙은 포트, 삭제 대상 VM에 붙은 따로 만든 포트(VM 삭제 후에도 남음)
# - 제외(남김): 남는 VM·LB 내부 VM에 붙은 포트, DHCP 포트(서브넷과 함께 자동 삭제),
#               라우터 포트(라우터 인터페이스 제거 단계 담당), 그 밖의 장치 포트(LB VIP 등)
collect_subnet_ports() {
  local subnet_ids server_ids resp servers_resp rows id name status
  _CB_DA_ADDED=0

  subnet_ids=$(json_array_for_indices "세그먼트 서브넷" "subnetIds")
  [[ "$subnet_ids" == "[]" ]] && return 0
  server_ids=$(json_array_for_indices "인스턴스" "serverIds")

  resp=$(api_get_list "포트" "$(list_url "$DOMAIN/network/ports?ownerProjectId=$PROJECT_ID")") || return 0
  servers_resp=$(api_get_list "인스턴스" "$(list_url "$DOMAIN/compute/servers?projectId=$PROJECT_ID")" 2>/dev/null) || servers_resp='{}'
  printf '%s' "$servers_resp" | $JQ_CMD -e . >/dev/null 2>&1 || servers_resp='{}'

  rows=$(printf '%s' "$resp" | $JQ_CMD -r --argjson subs "$subnet_ids" --argjson sids "$server_ids" \
    --argjson servers "$servers_resp" "$_CB_DA_JQ_ITEMS"'
    ([$servers | items | {key: ((.id // "") | tostring), value: ((.name // "") | tostring)}] | from_entries) as $sname
    | items | . as $p
    | (($p.id // "") | tostring) as $id
    | (($p.deviceOwner // "") | tostring) as $o
    | (($p.deviceId // "") | tostring) as $d
    | select($id != "" and $id != "null")
    | select([$p.fixedIps[]? | ((.subnetId // .subnet_id // "") | tostring)] | any(. as $s | ($subs | index($s)) != null))
    | select($o == "" or (($o | startswith("compute:")) and ($sids | index($d)) != null))
    | [$id,
       (if (($p.name // "") | tostring) == "" then "(이름 없음 " + $id[0:8] + ")" else ($p.name | tostring) end),
       (if $o == "" then "연결 없음"
        else "삭제 대상 VM " + ($sname[$d] // $d[0:8]) + " 연결 — VM 삭제 후 남으면 삭제" end)] | @tsv
  ' 2>/dev/null || true)

  while IFS=$'\t' read -r id name status; do
    [[ -z "$id" ]] && continue
    _cb_delete_all_has_candidate "static 포트" "$id" && continue
    _cb_delete_all_has_candidate "연결 없는 포트" "$id" && continue
    append_candidate "연결 없는 포트" "$id" "$name" "$DOMAIN/network/ports" "portIds" 3 "" "$status"
    ((_CB_DA_ADDED++))
  done <<< "$rows"
}

# 연결 없는 포트 삭제 — 앞 단계(VM·LB 삭제)에서 이미 사라진 포트는 빼고 남은 것만
_cb_delete_all_try_subnet_ports() {
  local at_id="$1"
  [[ "$(json_array_for_indices "연결 없는 포트" "portIds")" == "[]" ]] && return 0
  _cb_delete_all_drop_gone_candidates "연결 없는 포트" "portIds"

  # 삭제 직전 다시 조회: 아직 VM에 붙어 있으면(VM 삭제 실패 등) 지우지 않고 남김
  local resp attached pid
  resp=$(api_get_list "포트" "$(list_url "$DOMAIN/network/ports?ownerProjectId=$PROJECT_ID")") || resp=""
  if [[ -n "$resp" ]]; then
    attached=$(printf '%s' "$resp" | $JQ_CMD -r --argjson ids "$(json_array_for_indices "연결 없는 포트" "portIds")" \
      "$_CB_DA_JQ_ITEMS"'items | select(((.deviceOwner // "") | tostring | startswith("compute:"))
        and (((.id // "") | tostring) as $i | ($ids | index($i)) != null)) | (.id | tostring)' 2>/dev/null || true)
    while read -r pid; do
      [[ -z "$pid" ]] && continue
      echo "ℹ️ 포트 $pid 는 아직 VM에 붙어 있어 남깁니다"
      _cb_delete_all_remove_candidate "연결 없는 포트" "$pid"
    done <<< "$attached"
  fi
  _cb_delete_all_try_batch "$at_id" "연결 없는 포트" "$DOMAIN/network/ports" "portIds" 3
}

# 라벨·ID 단건 조회 URL (삭제 확인용)
_cb_delete_all_check_url() {
  local label="$1" id="$2"
  case "$label" in
    "인스턴스") printf '%s' "$DOMAIN/compute/servers/$id" ;;
    "볼륨") printf '%s' "$DOMAIN/block-storage/volumes/$id" ;;
    "로드밸런서") printf '%s' "$DOMAIN/load-balancer/loadbalancers/$id" ;;
    "이미지"|"인스턴스 스냅샷") printf '%s' "$DOMAIN/compute/images/$id" ;;
    "볼륨 스냅샷") printf '%s' "$DOMAIN/block-storage/volumes/snapshots/$id" ;;
    "라우터") printf '%s' "$DOMAIN/network/routers/$id" ;;
    "세그먼트") printf '%s' "$DOMAIN/network/networks/$id" ;;
    "세그먼트 서브넷") printf '%s' "$DOMAIN/network/subnets/$id" ;;
    "static 포트"|"연결 없는 포트") printf '%s' "$DOMAIN/network/ports/$id" ;;
    "보안그룹") printf '%s' "$DOMAIN/network/security-groups/$id" ;;
    "키페어") printf '%s' "$DOMAIN/compute/keypairs/$id" ;;
    "인스턴스 유형") printf '%s' "$DOMAIN/compute/flavors/$id" ;;
    "배치 그룹") printf '%s' "$DOMAIN/compute/server-groups/$id" ;;
    "볼륨 타입") printf '%s' "$DOMAIN/block-storage/volumes/volume-type/$id" ;;
    "볼륨 그룹") printf '%s' "$DOMAIN/block-storage/volume-groups/$id" ;;
    "볼륨 그룹 타입") printf '%s' "$DOMAIN/block-storage/volume-group-types/$id" ;;
    "볼륨 QoS") printf '%s' "$DOMAIN/block-storage/volumes/volume-type-qos/$id" ;;
  esac
}

# 단건 조회가 없어 목록으로 확인하는 라벨
_cb_delete_all_list_endpoint_for() {
  case "$1" in
    "볼륨 백업 스케줄") list_url "$DOMAIN/block-storage/volumes/backups-schedule?projectId=$PROJECT_ID" ;;
    "볼륨 백업") list_url "$DOMAIN/block-storage/volumes/backups?projectId=$PROJECT_ID" ;;
    "임계치 알람") list_url "$DOMAIN/threshold" ;;
  esac
}

# $1=라벨 $2=ID → 0: 아직 있음 / 1: 없음. 조회 실패는 "있음"으로 본다(지운 것으로 착각하지 않게).
_cb_delete_all_resource_exists() {
  local label="$1" id="$2" list url resp http rc
  local _prev_quiet="${CB_STEP_SERVER_POLL_QUIET:-}"

  list=$(_cb_delete_all_list_endpoint_for "$label")
  if [[ -n "$list" ]]; then
    resp=$(api_get_list "$label" "$list" 2>/dev/null) || return 0
    printf '%s' "$resp" | $JQ_CMD -e --arg id "$id" "$_CB_DA_JQ_ITEMS"'
      [items | ((.policyId // .id // .uuid // "") | tostring)] | index($id) != null
    ' >/dev/null 2>&1
    rc=$?
    [[ "$rc" -eq 1 ]] && return 1
    return 0
  fi

  url=$(_cb_delete_all_check_url "$label" "$id")
  [[ -z "$url" ]] && return 0
  export CB_STEP_SERVER_POLL_QUIET=1
  _cb_delete_all_http resp "$label 확인" "${CURL_OPTS[@]}" -X GET "$url"
  [[ -n "$_prev_quiet" ]] && export CB_STEP_SERVER_POLL_QUIET="$_prev_quiet" || unset CB_STEP_SERVER_POLL_QUIET
  http="${SAFE_CURL_HTTP_CODE:-?}"
  if declare -F _cb_step_response_is_resource_not_found >/dev/null 2>&1 \
     && _cb_step_response_is_resource_not_found "$http" "$resp"; then
    return 1
  fi
  [[ "$http" == "404" ]] && return 1
  return 0
}

# 라벨·payload 후보 중 이미 사라진 것은 후보에서 뺀다
_cb_delete_all_drop_gone_candidates() {
  local label="$1" payload_key="$2" i gid
  local -a gone=()
  for ((i = 0; i < ${#candidate_ids[@]}; i++)); do
    [[ "${candidate_labels[$i]}" == "$label" && "${candidate_payload_keys[$i]}" == "$payload_key" ]] || continue
    _cb_delete_all_resource_exists "$label" "${candidate_ids[$i]}" || gone+=("${candidate_ids[$i]}")
  done
  for gid in "${gone[@]}"; do
    _cb_delete_all_remove_candidate "$label" "$gid"
  done
}

# 삭제 후에도 남은 후보를 다시 조회하고, 무엇이 쓰고 있어서 남았는지 출력 (조회 전용, 삭제 안 함)
diagnose_remaining_candidates() {
  local i tmp rows label name id reason prev_id=""
  local -a r_lines=()

  for ((i = 0; i < ${#candidate_ids[@]}; i++)); do
    _cb_delete_all_resource_exists "${candidate_labels[$i]}" "${candidate_ids[$i]}" || continue
    r_lines+=("${candidate_labels[$i]}"$'\t'"${candidate_ids[$i]}"$'\t'"${candidate_names[$i]}")
  done
  (( ${#r_lines[@]} == 0 )) && return 0

  tmp=$(mktemp -d 2>/dev/null || echo "${TMPDIR:-/tmp}/cb_delete_all_diag_$$")
  mkdir -p "$tmp"
  printf '%s\n' "${r_lines[@]}" | $JQ_CMD -R -s -c \
    'split("\n") | map(select(length > 0) | split("\t") | {label: .[0], id: .[1], name: .[2]})' >"$tmp/remaining.json"
  _cb_delete_all_diag_fetch() {
    local out="$1" label="$2" url="$3" body
    body=$(api_get_list "$label" "$(list_url "$url")" 2>/dev/null) || body=""
    printf '%s' "$body" | $JQ_CMD -c . >"$out" 2>/dev/null || echo '{}' >"$out"
    [[ -s "$out" ]] || echo '{}' >"$out"
  }
  _cb_delete_all_diag_fetch "$tmp/ports.json" "포트" "$DOMAIN/network/ports?ownerProjectId=$PROJECT_ID"
  _cb_delete_all_diag_fetch "$tmp/servers.json" "인스턴스" "$DOMAIN/compute/servers?projectId=$PROJECT_ID"
  _cb_delete_all_diag_fetch "$tmp/volumes.json" "볼륨" "$DOMAIN/block-storage/volumes?projectId=$PROJECT_ID"
  _cb_delete_all_diag_fetch "$tmp/lbs.json" "로드밸런서" "$DOMAIN/load-balancer/loadbalancers?projectId=$PROJECT_ID"
  _cb_delete_all_diag_fetch "$tmp/routers.json" "라우터" "$DOMAIN/network/routers?ownerProjectId=$PROJECT_ID"
  _cb_delete_all_diag_fetch "$tmp/subnets.json" "서브넷" "$DOMAIN/network/subnets?ownerProjectId=$PROJECT_ID"
  _cb_delete_all_diag_fetch "$tmp/snaps.json" "볼륨 스냅샷" "$DOMAIN/block-storage/volumes/snapshots?projectId=$PROJECT_ID"

  rows=$($JQ_CMD -n -r \
    --slurpfile rem "$tmp/remaining.json" \
    --slurpfile P "$tmp/ports.json" --slurpfile S "$tmp/servers.json" --slurpfile V "$tmp/volumes.json" \
    --slurpfile L "$tmp/lbs.json" --slurpfile R "$tmp/routers.json" --slurpfile N "$tmp/subnets.json" \
    --slurpfile X "$tmp/snaps.json" "$_CB_DA_JQ_ITEMS"'
    def arr($r): [$r[0] | items];
    def sid: (. // "") | tostring;
    def nm($fallback): ((.name // "") | tostring) as $n | if $n == "" then $fallback else $n end;
    def vtype: (if (.volumeType | type) == "object" then .volumeType.name
                else (.volumeTypeName // .volume_type_name // .volumeType // "") end) // "" | tostring;
    arr($P) as $ports | arr($S) as $servers | arr($V) as $volumes | arr($L) as $lbs
    | arr($R) as $routers | arr($N) as $subnets | arr($X) as $snaps
    | ($servers | map({key: (.id | sid), value: nm(.id | sid)}) | from_entries) as $sname
    | ($routers | map({key: (.id | sid), value: nm(.id | sid)}) | from_entries) as $rname
    | ($subnets | map({key: (.id | sid), value: nm(.id | sid)}) | from_entries) as $subname
    | def port_user($pt):
        ($pt.deviceOwner // "" | tostring) as $o | ($pt.deviceId | sid) as $d
        | if ($o | startswith("compute:")) then
            if $sname[$d] != null then "인스턴스 " + $sname[$d]
            else ([$lbs[] | select((.vipNetworkId | sid) == ($pt.networkId | sid)) | nm(.id | sid)]) as $l
              | if ($l | length) > 0 then "로드밸런서 내부 VM(amphora) — " + ($l | join(", "))
                else "다른 프로젝트 인스턴스 " + $d[0:8] end
            end
          elif ($o | startswith("network:router_interface")) then "라우터 " + ($rname[$d] // $d[0:8]) + " 인터페이스"
          elif $o == "network:router_gateway" then "라우터 " + ($rname[$d] // $d[0:8]) + " 게이트웨이"
          elif $o == "network:dhcp" then empty
          elif ($o | test("octavia|loadbalancer"; "i")) then "로드밸런서 포트 (" + $o + ")"
          elif $o == "" then "연결 없는 포트 " + ($pt | nm($pt.id | sid))
          else $o + " " + $d[0:8] end;
      def attached_names($v):
        [$v.attachments[]? | (.serverName // $sname[(.serverId | sid)] // ((.serverId | sid)[0:8]))];
      $rem[0][] as $r
      | (if $r.label == "볼륨" then
           [$volumes[] | select((.id | sid) == $r.id) | attached_names(.)[] | "인스턴스 " + . + " 에 연결됨"]
           + [$snaps[] | select(((.volumeId // .volume_id) | sid) == $r.id) | "볼륨 스냅샷 " + nm("(이름 없음)") + " 남음"]
         elif $r.label == "볼륨 타입" then
           [$volumes[] | select(vtype == $r.name or vtype == $r.id)
             | "볼륨 " + nm("(이름 없음 " + ((.id | sid)[0:8]) + ")") + " 이 사용 중 ("
               + (attached_names(.) | if length > 0 then "인스턴스 " + join(", ") + " 연결" else "연결 없음" end) + ")"]
         elif $r.label == "세그먼트 서브넷" then
           [$ports[] | select(any(.fixedIps[]?; ((.subnetId // .subnet_id) | sid) == $r.id)) | port_user(.)]
         elif $r.label == "세그먼트" then
           [$ports[] | select(((.networkId // .network_id) | sid) == $r.id) | port_user(.)]
           + [$subnets[] | select((.networkId | sid) == $r.id) | "서브넷 " + nm(.id | sid) + " 남음"]
         elif $r.label == "static 포트" or $r.label == "연결 없는 포트" then
           [$ports[] | select((.id | sid) == $r.id) | port_user(.)]
         elif $r.label == "보안그룹" then
           [$ports[] | select(any(.securityGroups[]?; (if type == "object" then .id else . end | sid) == $r.id)) | port_user(.)]
         elif $r.label == "라우터" then
           [$ports[] | select((.deviceId | sid) == $r.id and ((.deviceOwner // "" | tostring) | startswith("network:router_interface")))
             | .fixedIps[]? | "서브넷 " + ($subname[((.subnetId // .subnet_id) | sid)] // (((.subnetId // .subnet_id) | sid)[0:8])) + " 연결 남음"]
         else [] end | unique) as $reasons
      | if ($reasons | length) == 0 then [$r.label, $r.name, $r.id, "원인 자동 확인 불가 — 상태·서버 응답 확인 필요"]
        else ($reasons[] | [$r.label, $r.name, $r.id, .]) end
      | @tsv
  ' 2>/dev/null || true)
  rm -rf "$tmp" 2>/dev/null || true
  unset -f _cb_delete_all_diag_fetch

  echo ""
  echo "🔎 남은 자원 원인 점검 (${#r_lines[@]}개) — 아래 자원이 쓰고 있어서 삭제되지 않았습니다"
  declare -f ui_divider >/dev/null 2>&1 && ui_divider thin
  if [[ -z "$rows" ]]; then
    local line
    for line in "${r_lines[@]}"; do
      IFS=$'\t' read -r label id name <<<"$line"
      printf '   [%s] %s (%s)\n      → 원인 조회 실패 — 상태·서버 응답 확인 필요\n' "$label" "$name" "$id"
    done
  else
    while IFS=$'\t' read -r label name id reason; do
      [[ -z "$id" ]] && continue
      if [[ "$id" != "$prev_id" ]]; then
        printf '   [%s] %s (%s)\n' "$label" "$name" "$id"
        prev_id="$id"
      fi
      printf '      → %s\n' "$reason"
    done <<< "$rows"
  fi
  declare -f ui_divider >/dev/null 2>&1 && ui_divider thin
  echo ""
}

# 서비스별 이름 매칭 후보 수집
collect_delete_candidates() {
  collect_threshold_alarms
  collect_by_name "인스턴스" "$(list_url "$DOMAIN/compute/servers?projectId=$PROJECT_ID")" "$DOMAIN/compute/servers" "serverIds" 10
  collect_by_name "로드밸런서" "$(list_url "$DOMAIN/load-balancer/loadbalancers?projectId=$PROJECT_ID")" "$DOMAIN/load-balancer/loadbalancers" "loadbalancerIds" 10
  collect_by_name "이미지" "$(list_url "$DOMAIN/compute/images")" "$DOMAIN/compute/images" "imageIds" 5
  collect_by_name "인스턴스 스냅샷" "$(list_url "$DOMAIN/compute/servers/snapshots?projectId=$PROJECT_ID")" "$DOMAIN/compute/images" "imageIds" 5
  collect_by_name "볼륨" "$(list_url "$DOMAIN/block-storage/volumes?projectId=$PROJECT_ID")" "$DOMAIN/block-storage/volumes" "volumeIds" 5
  collect_by_name "볼륨 스냅샷" "$(list_url "$DOMAIN/block-storage/volumes/snapshots?projectId=$PROJECT_ID")" "$DOMAIN/block-storage/volumes/snapshots" "snapshotIds" 8
  collect_by_name "볼륨 백업 스케줄" "$(list_url "$DOMAIN/block-storage/volumes/backups-schedule?projectId=$PROJECT_ID")" "$DOMAIN/block-storage/volumes/backups-schedule" "scheduleIds" 3
  collect_backups_with_incremental_dependents "$(list_url "$DOMAIN/block-storage/volumes/backups?projectId=$PROJECT_ID")" "$DOMAIN/block-storage/volumes/backups" 3
  collect_by_name "배치 그룹" "$(list_url "$DOMAIN/compute/server-groups?projectId=${ORIGINAL_PROJECT_ID:-$PROJECT_ID}")" "$DOMAIN/compute/server-groups" "serverGroupIds" 3
  collect_by_name "라우터" "$(list_url "$DOMAIN/network/routers?ownerProjectId=$PROJECT_ID")" "$DOMAIN/network/routers" "routerIds" 3
  collect_by_name "static 포트" "$(list_url "$DOMAIN/network/ports?ownerProjectId=$PROJECT_ID")" "$DOMAIN/network/ports" "portIds" 3 "id" "$DELETE_NAME_MATCH"
  collect_by_name "세그먼트 서브넷" "$(list_url "$DOMAIN/network/subnets?ownerProjectId=$PROJECT_ID")" "$DOMAIN/network/subnets" "subnetIds" 3 "id" "$DELETE_NAME_MATCH"
  collect_by_name "세그먼트" "$(list_url "$DOMAIN/network/networks?ownerProjectId=$PROJECT_ID")" "$DOMAIN/network/networks" "networkIds" 3 "id" "$DELETE_NAME_MATCH"
  collect_by_name "볼륨 그룹" "$(list_url "$DOMAIN/block-storage/volume-groups?projectId=$PROJECT_ID")" "$DOMAIN/block-storage/volume-groups" "volumeGroupIds" 3
  collect_by_name "볼륨 그룹 타입" "$(list_url "$DOMAIN/block-storage/volume-group-types?projectId=$PROJECT_ID")" "$DOMAIN/block-storage/volume-group-types" "volumeGroupTypeIds" 3
  collect_by_name "볼륨 타입" "$(list_url "$DOMAIN/block-storage/volumes/volume-type?projectId=$PROJECT_ID")" "$DOMAIN/block-storage/volumes/volume-type" "volumeTypeIds" 3
  collect_by_name "볼륨 QoS" "$(list_url "$DOMAIN/block-storage/volumes/volume-type-qos?projectId=$PROJECT_ID")" "$DOMAIN/block-storage/volumes/volume-type-qos" "qosIds" 3
  collect_by_name "보안그룹" "$(list_url "$DOMAIN/network/security-groups?ownerProjectId=$PROJECT_ID")" "$DOMAIN/network/security-groups?ownerProjectId=$PROJECT_ID" "securityGroupIds" 3
  collect_by_name "키페어" "$(list_url "$DOMAIN/compute/keypairs")" "$DOMAIN/compute/keypairs" "keypairNames" 3 "name"
  collect_by_name "인스턴스 유형" "$(list_url "$DOMAIN/compute/flavors")" "$DOMAIN/compute/flavors" "flavorIds" 3
  collect_related_candidates
}

# 원래 프로젝트 범위로 Cinder 잔여 재조회·삭제
delete_remaining_project_cinder_resources() {
  # 사후 Cinder 청소는 ORIGINAL_PROJECT_ID(단일 프로젝트) 기준
  local saved_project_id="$PROJECT_ID"
  local saved_curl_opts=("${CURL_OPTS[@]}")
  local i answer="" show_candidate_list=1
  local select_input="" select_indices=() selected=() idx zero_idx
  local temp_labels=() temp_ids=() temp_names=() temp_statuses=()
  local temp_delete_urls=() temp_payload_keys=() temp_delays=() temp_extras=()
  local fs

  if [[ -n "${ORIGINAL_PROJECT_ID:-}" ]]; then
    PROJECT_ID="$ORIGINAL_PROJECT_ID"
    CURL_OPTS=(
      -ks
      -H "Content-Type: application/json"
      -H "X-Project-Id: ${PROJECT_ID:-}"
      -H "X-Provider-Id: ${PROVIDER_ID:-}"
    )
    if [[ -n "${ACCESS_TOKEN:-}" ]] && [[ -z "${AUTH_COOKIE:-}${COOKIE_HEADER:-}" ]]; then
      CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
    elif [[ -n "${AUTH_COOKIE:-}" ]]; then
      CURL_OPTS+=(-H "Cookie: $AUTH_COOKIE")
    elif [[ -n "${COOKIE_HEADER:-}" ]]; then
      CURL_OPTS+=(-H "Cookie: $COOKIE_HEADER")
    fi
  fi

  # 글로벌 후보 배열 백업
  local backup_labels=("${candidate_labels[@]}")
  local backup_ids=("${candidate_ids[@]}")
  local backup_names=("${candidate_names[@]}")
  local backup_statuses=("${candidate_statuses[@]}")
  local backup_delete_urls=("${candidate_delete_urls[@]}")
  local backup_payload_keys=("${candidate_payload_keys[@]}")
  local backup_delays=("${candidate_delays[@]}")
  local backup_extras=("${candidate_extras[@]}")

  # 글로벌 후보 배열 비우기
  candidate_labels=()
  candidate_ids=()
  candidate_names=()
  candidate_statuses=()
  candidate_delete_urls=()
  candidate_payload_keys=()
  candidate_delays=()
  candidate_extras=()

  # 글로벌 라우터/서브넷/포트 배열 백업 및 초기화
  local backup_router_ids=("${router_ids[@]}")
  local backup_router_names=("${router_names[@]}")
  local backup_subnet_ids=("${subnet_ids[@]}")
  local backup_subnet_names=("${subnet_names[@]}")
  local backup_static_port_ids=("${static_port_ids[@]}")
  local backup_static_port_names=("${static_port_names[@]}")
  local backup_static_port_ips=("${static_port_ips[@]}")

  router_ids=()
  router_names=()
  subnet_ids=()
  subnet_names=()
  static_port_ids=()
  static_port_names=()
  static_port_ips=()

  echo "🔎 프로젝트(${ORIGINAL_PROJECT_ID:-$PROJECT_ID}) 내 남은 Cinder 자원 조회 중"
  # match 매개변수를 빈 값 ""로 주어 이름 필터 없이 해당 프로젝트 ID로만 전체 조회
  collect_by_name "볼륨 백업 스케줄" "$(list_url "$DOMAIN/block-storage/volumes/backups-schedule?projectId=$PROJECT_ID")" "$DOMAIN/block-storage/volumes/backups-schedule" "scheduleIds" 3 "id" ""
  collect_backups_with_incremental_dependents "$(list_url "$DOMAIN/block-storage/volumes/backups?projectId=$PROJECT_ID")" "$DOMAIN/block-storage/volumes/backups" 3 ""
  collect_by_name "볼륨 스냅샷" "$(list_url "$DOMAIN/block-storage/volumes/snapshots?projectId=$PROJECT_ID")" "$DOMAIN/block-storage/volumes/snapshots" "snapshotIds" 8 "id" ""
  collect_by_name "볼륨" "$(list_url "$DOMAIN/block-storage/volumes?projectId=$PROJECT_ID")" "$DOMAIN/block-storage/volumes" "volumeIds" 5 "id" ""
  echo ""

  local count
  count=$(candidate_count)

  if [[ "$count" -eq 0 ]]; then
    echo "   ℹ️ 프로젝트 내 남은 Cinder 자원이 없습니다."
    echo ""
    # 글로벌 후보 배열 복원
    candidate_labels=("${backup_labels[@]}")
    candidate_ids=("${backup_ids[@]}")
    candidate_names=("${backup_names[@]}")
    candidate_statuses=("${backup_statuses[@]}")
    candidate_delete_urls=("${backup_delete_urls[@]}")
    candidate_payload_keys=("${backup_payload_keys[@]}")
    candidate_delays=("${backup_delays[@]}")
    candidate_extras=("${backup_extras[@]}")

    router_ids=("${backup_router_ids[@]}")
    router_names=("${backup_router_names[@]}")
    subnet_ids=("${backup_subnet_ids[@]}")
    subnet_names=("${backup_subnet_names[@]}")
    static_port_ids=("${backup_static_port_ids[@]}")
    static_port_names=("${backup_static_port_names[@]}")
    static_port_ips=("${backup_static_port_ips[@]}")

    # 프로젝트 ID 및 CURL_OPTS 원상 복구
    PROJECT_ID="$saved_project_id"
    CURL_OPTS=("${saved_curl_opts[@]}")
    return 0
  fi

  while true; do
  if [[ "$show_candidate_list" -eq 1 ]]; then
    _cb_delete_all_print_candidate_groups "프로젝트 Cinder 잔여" \
      "Project" "${ORIGINAL_PROJECT_ID:-$PROJECT_ID}" \
      "Delete Targets" "$count"
  else
    _cb_delete_all_prompt_block "프로젝트 Cinder 잔여" \
      "$(printf '   %-20s : %s' "Project" "${ORIGINAL_PROJECT_ID:-$PROJECT_ID}")" \
      "$(printf '   %-20s : %s' "Delete Targets" "$count")"
  fi

  answer=""
  _cb_delete_all_ui_echo ""
  _cb_delete_all_opt_line 1 "전체 삭제"
  _cb_delete_all_opt_line 2 "선택하여 삭제"
  _cb_delete_all_opt_line 3 "건너뛰기"
  _cb_delete_all_ui_echo ""
  while true; do
    _cb_delete_all_prompt_read answer
    case "$answer" in
      1|2|3) break ;;
      *) _cb_delete_all_retry_prompt "⚠️ 1, 2 또는 3을 선택하세요." ;;
    esac
  done
  case "$answer" in
    1)
      echo ""
      echo "🧹 남은 Cinder 자원 전체 삭제를 시작합니다..."

      _cb_delete_all_try_batch "AT-CON-DELALL-023" "볼륨 백업 스케줄" "$DOMAIN/block-storage/volumes/backups-schedule" "scheduleIds" 3
      _cb_delete_all_try_backups "AT-CON-DELALL-024" "$DOMAIN/block-storage/volumes/backups" 3
      _cb_delete_all_try_batch "AT-CON-DELALL-025" "볼륨 스냅샷" "$DOMAIN/block-storage/volumes/snapshots" "snapshotIds" 8
      _cb_delete_all_try_batch "AT-CON-DELALL-026" "볼륨" "$DOMAIN/block-storage/volumes" "volumeIds" 5
      ;;
    2)
      if [[ "$show_candidate_list" -eq 0 ]]; then
        _cb_delete_all_print_candidate_groups "프로젝트 Cinder 잔여" \
          "Project" "${ORIGINAL_PROJECT_ID:-$PROJECT_ID}" \
          "Delete Targets" "$count"
      fi
      show_candidate_list=1
      _cb_delete_all_prompt_block "삭제할 번호 선택" \
        "  번호 입력 (예: 1,3,5 또는 1 3 5)" \
        "  Enter=프로젝트 Cinder 잔여 선택으로 돌아가기"
      while true; do
        _cb_delete_all_prompt_read select_input "번호 > "
        if [[ -z "$select_input" ]]; then
          show_candidate_list=0
          continue 2
        fi
        if _cb_delete_all_parse_indices "$select_input" "$count"; then
          select_indices=("${_CB_DELETE_ALL_PARSED_INDICES[@]}")
          break
        fi
        _cb_delete_all_retry_prompt "$_CB_DELETE_ALL_PARSE_ERROR"
      done
      if [[ -n "$select_input" ]]; then
        selected=()
        for ((i = 0; i < count; i++)); do
          selected[$i]=0
        done

        for idx in "${select_indices[@]}"; do
          zero_idx=$((idx - 1))
          selected[$zero_idx]=1
        done

        temp_labels=()
        temp_ids=()
        temp_names=()
        temp_statuses=()
        temp_delete_urls=()
        temp_payload_keys=()
        temp_delays=()
        temp_extras=()

        for ((i = 0; i < count; i++)); do
          if [[ "${selected[$i]}" -eq 1 ]]; then
            temp_labels+=("${candidate_labels[$i]}")
            temp_ids+=("${candidate_ids[$i]}")
            temp_names+=("${candidate_names[$i]}")
            temp_statuses+=("${candidate_statuses[$i]}")
            temp_delete_urls+=("${candidate_delete_urls[$i]}")
            temp_payload_keys+=("${candidate_payload_keys[$i]}")
            temp_delays+=("${candidate_delays[$i]}")
            temp_extras+=("${candidate_extras[$i]}")
            _cb_delete_all_ui_echo "➖ 삭제 대상 확정: #$((i + 1)) [${candidate_labels[$i]}] ${candidate_names[$i]} (${candidate_ids[$i]})"
          fi
        done

        if [[ ${#temp_ids[@]} -eq 0 ]]; then
          _cb_delete_all_ui_echo "선택된 삭제 대상이 없습니다."
          _cb_delete_all_ui_echo ""
        else
          candidate_labels=("${temp_labels[@]}")
          candidate_ids=("${temp_ids[@]}")
          candidate_names=("${temp_names[@]}")
          candidate_statuses=("${temp_statuses[@]}")
          candidate_delete_urls=("${temp_delete_urls[@]}")
          candidate_payload_keys=("${temp_payload_keys[@]}")
          candidate_delays=("${temp_delays[@]}")
          candidate_extras=("${temp_extras[@]}")

          echo ""
          echo "🧹 선택한 남은 Cinder 자원 삭제를 시작합니다..."

          _cb_delete_all_try_batch "AT-CON-DELALL-023" "볼륨 백업 스케줄" "$DOMAIN/block-storage/volumes/backups-schedule" "scheduleIds" 3
          _cb_delete_all_try_backups "AT-CON-DELALL-024" "$DOMAIN/block-storage/volumes/backups" 3
          _cb_delete_all_try_batch "AT-CON-DELALL-025" "볼륨 스냅샷" "$DOMAIN/block-storage/volumes/snapshots" "snapshotIds" 8
          _cb_delete_all_try_batch "AT-CON-DELALL-026" "볼륨" "$DOMAIN/block-storage/volumes" "volumeIds" 5
        fi
      fi
      ;;
    3)
      _cb_delete_all_ui_echo "남은 Cinder 자원 삭제를 건너뜁니다."
      _cb_delete_all_ui_echo ""
      ;;
  esac
  break
  done

  # 글로벌 후보 배열 복원
  candidate_labels=("${backup_labels[@]}")
  candidate_ids=("${backup_ids[@]}")
  candidate_names=("${backup_names[@]}")
  candidate_statuses=("${backup_statuses[@]}")
  candidate_delete_urls=("${backup_delete_urls[@]}")
  candidate_payload_keys=("${backup_payload_keys[@]}")
  candidate_delays=("${backup_delays[@]}")
  candidate_extras=("${backup_extras[@]}")

  router_ids=("${backup_router_ids[@]}")
  router_names=("${backup_router_names[@]}")
  subnet_ids=("${backup_subnet_ids[@]}")
  subnet_names=("${backup_subnet_names[@]}")
  static_port_ids=("${backup_static_port_ids[@]}")
  static_port_names=("${backup_static_port_names[@]}")
  static_port_ips=("${backup_static_port_ips[@]}")

  # 프로젝트 ID 및 CURL_OPTS 원상 복구
  PROJECT_ID="$saved_project_id"
  CURL_OPTS=("${saved_curl_opts[@]}")
}

# 잔여 리소스 삭제 진입점 (메인 [26])
delete_all_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local timestamp log_file count answer
  local run_started_compact
  local input_match="" exclude_input="" nm_choice=""
  local ex_choice="" do_exclude=0 show_exclude_list=1
  local exclude_indices=() excluded=() i idx zero_idx
  local temp_labels=() temp_ids=() temp_names=() temp_statuses=()
  local temp_delete_urls=() temp_payload_keys=() temp_delays=() temp_extras=()
  local base_labels=() base_ids=() base_names=() base_statuses=()
  local base_delete_urls=() base_payload_keys=() base_delays=() base_extras=()
  local base_router_ids=() base_router_names=() base_subnet_ids=() base_subnet_names=()
  local base_static_port_ids=() base_static_port_names=() base_static_port_ips=()
  local label id name extra
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')

  if [[ "${CB_DELETE_ALL_ASSUME_YES:-false}" != "true" ]]; then
    _cb_delete_all_prompt_block "이름 매칭" \
      "$(printf '   %-20s : %s' "Name match" "$DELETE_NAME_MATCH")"
    _cb_delete_all_opt_line 1 "그대로 진행 (Enter)"
    _cb_delete_all_opt_line 2 "새 이름 입력"
    _cb_delete_all_ui_echo ""
    while true; do
      _cb_delete_all_prompt_read nm_choice
      nm_choice="${nm_choice//[[:space:]]/}"
      case "$nm_choice" in
        1|"")
          break
          ;;
        2)
          while true; do
            _cb_delete_all_prompt_read input_match "Name match > "
            if [[ -n "$input_match" ]]; then
              [[ "$input_match" =~ ^[A-Za-z0-9]{1,6}$ ]] && input_match="${input_match}-"
              DELETE_NAME_MATCH="$input_match"
              _cb_delete_all_ui_echo "👉 이름 매칭 기준이 '${DELETE_NAME_MATCH}'(으)로 변경되었습니다."
              _cb_delete_all_ui_echo ""
              break 2
            fi
            _cb_delete_all_retry_prompt "⚠️ 이름을 입력하세요."
          done
          ;;
        *) _cb_delete_all_retry_prompt "⚠️ 1 또는 2를 선택하세요." ;;
      esac
    done
  fi

  # 전역·배열 초기화 (중복 실행 시 누적 방지)
  total=0
  success=0
  fail=0
  skip=0
  failed_steps=()

  candidate_labels=()
  candidate_ids=()
  candidate_names=()
  candidate_statuses=()
  candidate_delete_urls=()
  candidate_payload_keys=()
  candidate_delays=()
  candidate_extras=()

  router_ids=()
  router_names=()
  subnet_ids=()
  subnet_names=()
  static_port_ids=()
  static_port_names=()
  static_port_ips=()

  timestamp=$(date +%Y%m%d_%H%M%S)
  log_file="${LOG_ROOT:-$CB_ROOT/../../logs}/contrabass/delete/cb_delete_all_${timestamp}.log"
  mkdir -p "$(dirname "$log_file")"
  cb_step_log_init "$log_file"
  cb_step_log_open "$log_file"

  echo "▶ 잔여 리소스 삭제 실행 중 — cb_delete_all.sh"
  if declare -f ui_divider >/dev/null 2>&1; then
    ui_divider thick
  fi
  echo ""
  if declare -f _cb_step_emit_kv_block >/dev/null 2>&1; then
    CB_STEP_KV_NO_TRAILING_BLANK=1
    _cb_step_emit_kv_block "📄 실행 정보" 20 \
      "ids.env" "사용 안 함" \
      "Name match" "$DELETE_NAME_MATCH" \
      "Log File" "$log_file"
    unset CB_STEP_KV_NO_TRAILING_BLANK 2>/dev/null || true
  else
    printf '   %-20s : %s\n' "ids.env" "사용 안 함"
    printf '   %-20s : %s\n' "Name match" "$DELETE_NAME_MATCH"
    printf '   %-20s : %s\n' "Log File" "$log_file"
  fi
  if declare -f ui_divider >/dev/null 2>&1; then
    ui_divider thin
  fi
  echo ""

  if ! refresh_delete_auth; then
    ((fail++))
    failed_steps+=("인증 갱신 실패")
    _cb_delete_all_finish "$script_start_time" "$run_started_compact" "잔여 리소스 삭제"
    return 1
  fi

  echo "🔎 삭제 후보 조회 진행 중"
  collect_delete_candidates
  echo ""
  print_candidates
  count=$(candidate_count)

  if [[ "$count" -eq 0 ]]; then
    echo "삭제 후보가 없습니다."
    if [[ "${CB_DELETE_ALL_ASSUME_YES:-false}" != "true" && "${CB_DELETE_ALL_DRY_RUN:-false}" != "true" ]]; then
      delete_remaining_project_cinder_resources
    fi
    if [[ "${total:-0}" -eq 0 && "${success:-0}" -eq 0 && "${fail:-0}" -eq 0 && "${skip:-0}" -eq 0 ]]; then
      cb_step_log_finish_on_abort
    else
      _cb_delete_all_finish "$script_start_time" "$run_started_compact" "잔여 리소스 삭제"
    fi
    return 0
  fi

  if [[ "${CB_DELETE_ALL_DRY_RUN:-false}" == "true" ]]; then
    echo "DRY RUN 모드: 삭제를 실행하지 않습니다."
    _cb_delete_all_finish "$script_start_time" "$run_started_compact" "잔여 리소스 삭제 (dry-run)"
    return 0
  fi

  base_labels=("${candidate_labels[@]}")
  base_ids=("${candidate_ids[@]}")
  base_names=("${candidate_names[@]}")
  base_statuses=("${candidate_statuses[@]}")
  base_delete_urls=("${candidate_delete_urls[@]}")
  base_payload_keys=("${candidate_payload_keys[@]}")
  base_delays=("${candidate_delays[@]}")
  base_extras=("${candidate_extras[@]}")
  base_router_ids=("${router_ids[@]}")
  base_router_names=("${router_names[@]}")
  base_subnet_ids=("${subnet_ids[@]}")
  base_subnet_names=("${subnet_names[@]}")
  base_static_port_ids=("${static_port_ids[@]}")
  base_static_port_names=("${static_port_names[@]}")
  base_static_port_ips=("${static_port_ips[@]}")

  while true; do
  do_exclude=0
  exclude_indices=()
  if [[ "${CB_DELETE_ALL_DRY_RUN:-false}" != "true" && "${CB_DELETE_ALL_ASSUME_YES:-false}" != "true" ]]; then
    _cb_delete_all_prompt_block "제외할 번호 선택" \
      "$(printf '   %-20s : %s' "Name match" "$DELETE_NAME_MATCH")" \
      "$(printf '   %-20s : %s' "Delete Targets" "$count")"
    _cb_delete_all_opt_line 1 "모두 삭제 (Enter)"
    _cb_delete_all_opt_line 2 "번호로 제외"
    _cb_delete_all_opt_line c "취소"
    _cb_delete_all_ui_echo ""
    while true; do
      _cb_delete_all_prompt_read ex_choice
      ex_choice="${ex_choice//[[:space:]]/}"
      case "$ex_choice" in
        1|"")
          break
          ;;
        2)
          if [[ "$show_exclude_list" -eq 0 ]]; then
            print_candidates
          fi
          show_exclude_list=1
          while true; do
            _cb_delete_all_prompt_read exclude_input "번호 > "
            if _cb_delete_all_parse_indices "$exclude_input" "$count"; then
              exclude_indices=("${_CB_DELETE_ALL_PARSED_INDICES[@]}")
              do_exclude=1
              break 2
            fi
            _cb_delete_all_retry_prompt "$_CB_DELETE_ALL_PARSE_ERROR"
          done
          ;;
        c|C|cancel|CANCEL)
          _cb_delete_all_ui_echo "사용자 취소: 삭제 작업을 취소하고 중단합니다."
          sleep 1.5
          cb_step_log_restore_stdout
          return 0
          ;;
        *) _cb_delete_all_retry_prompt "⚠️ 1, 2 또는 c를 선택하세요." ;;
      esac
    done

    if [[ "$do_exclude" -eq 1 ]]; then
      excluded=()
      for ((i = 0; i < count; i++)); do
        excluded[$i]=0
      done

      for idx in "${exclude_indices[@]}"; do
        zero_idx=$((idx - 1))
        excluded[$zero_idx]=1
        _cb_delete_all_ui_echo "➖ 제외 대상 등록: #${idx} [${candidate_labels[$zero_idx]}] ${candidate_names[$zero_idx]}"
      done

      temp_labels=()
      temp_ids=()
      temp_names=()
      temp_statuses=()
      temp_delete_urls=()
      temp_payload_keys=()
      temp_delays=()
      temp_extras=()

      router_ids=()
      router_names=()
      subnet_ids=()
      subnet_names=()
      static_port_ids=()
      static_port_names=()
      static_port_ips=()

      for ((i = 0; i < count; i++)); do
        if [[ "${excluded[$i]}" -eq 0 ]]; then
          temp_labels+=("${candidate_labels[$i]}")
          temp_ids+=("${candidate_ids[$i]}")
          temp_names+=("${candidate_names[$i]}")
          temp_statuses+=("${candidate_statuses[$i]}")
          temp_delete_urls+=("${candidate_delete_urls[$i]}")
          temp_payload_keys+=("${candidate_payload_keys[$i]}")
          temp_delays+=("${candidate_delays[$i]}")
          temp_extras+=("${candidate_extras[$i]}")

          label="${candidate_labels[$i]}"
          id="${candidate_ids[$i]}"
          name="${candidate_names[$i]}"
          extra="${candidate_extras[$i]}"
          case "$label" in
            라우터)
              router_ids+=("$id")
              router_names+=("$name")
              ;;
            "세그먼트 서브넷")
              subnet_ids+=("$id")
              subnet_names+=("$name")
              ;;
            "static 포트")
              static_port_ids+=("$id")
              static_port_names+=("$name")
              static_port_ips+=("$extra")
              ;;
          esac
        fi
      done

      candidate_labels=("${temp_labels[@]}")
      candidate_ids=("${temp_ids[@]}")
      candidate_names=("${temp_names[@]}")
      candidate_statuses=("${temp_statuses[@]}")
      candidate_delete_urls=("${temp_delete_urls[@]}")
      candidate_payload_keys=("${temp_payload_keys[@]}")
      candidate_delays=("${temp_delays[@]}")
      candidate_extras=("${temp_extras[@]}")

      echo ""
      echo "✅ 리소스 삭제 목록 재구성 완료."
      print_candidates
      count=$(candidate_count)

      if [[ "$count" -eq 0 ]]; then
        echo "제외 선택으로 인해 삭제 후보가 없습니다."
        if [[ "${CB_DELETE_ALL_ASSUME_YES:-false}" != "true" && "${CB_DELETE_ALL_DRY_RUN:-false}" != "true" ]]; then
          delete_remaining_project_cinder_resources
        fi
        if [[ "${total:-0}" -eq 0 && "${success:-0}" -eq 0 && "${fail:-0}" -eq 0 && "${skip:-0}" -eq 0 ]]; then
          cb_step_log_finish_on_abort
        else
          _cb_delete_all_finish "$script_start_time" "$run_started_compact" "잔여 리소스 삭제"
        fi
        return 0
      fi
    fi
  fi

  # [1] 모두 삭제면 확인 스킵; [2] 번호 제외 후에만 y/n
  if [[ "${CB_DELETE_ALL_ASSUME_YES:-false}" != "true" && "${do_exclude:-0}" -eq 1 ]]; then
    _cb_delete_all_prompt_block "삭제 확인" \
      "$(printf '   %-20s : %s' "Name match" "$DELETE_NAME_MATCH")"
    _cb_delete_all_opt_line y "삭제 실행 (Enter)"
    _cb_delete_all_opt_line n "제외할 번호 선택으로 돌아가기"
    _cb_delete_all_ui_echo ""
    while true; do
      _cb_delete_all_prompt_read answer
      case "$answer" in
        y|Y|yes|YES|"") break ;;
        n|N|no|NO)
          candidate_labels=("${base_labels[@]}")
          candidate_ids=("${base_ids[@]}")
          candidate_names=("${base_names[@]}")
          candidate_statuses=("${base_statuses[@]}")
          candidate_delete_urls=("${base_delete_urls[@]}")
          candidate_payload_keys=("${base_payload_keys[@]}")
          candidate_delays=("${base_delays[@]}")
          candidate_extras=("${base_extras[@]}")
          router_ids=("${base_router_ids[@]}")
          router_names=("${base_router_names[@]}")
          subnet_ids=("${base_subnet_ids[@]}")
          subnet_names=("${base_subnet_names[@]}")
          static_port_ids=("${base_static_port_ids[@]}")
          static_port_names=("${base_static_port_names[@]}")
          static_port_ips=("${base_static_port_ips[@]}")
          count=$(candidate_count)
          show_exclude_list=0
          continue 2
          ;;
        *) _cb_delete_all_retry_prompt "⚠️ y 또는 n을 선택하세요." ;;
      esac
    done
  fi
  break
  done

  echo ""
  echo "▶ 의존성 순서 기반 삭제 실행"
  # 알람이 LB·VM을 물고 있으면 삭제가 막히므로 먼저 지움.
  # LB를 VM보다 먼저 지워 오토스케일 VM이 다시 만들어지지 않게 함 (UI 잔여 리소스 삭제와 같은 순서)
  _cb_delete_all_try_batch "AT-CON-DELALL-027" "임계치 알람" "$DOMAIN/threshold" "thresholdIds" 3
  _cb_delete_all_try_batch "AT-CON-DELALL-002" "로드밸런서" "$DOMAIN/load-balancer/loadbalancers" "loadbalancerIds" 10
  _cb_delete_all_try_batch "AT-CON-DELALL-001" "인스턴스" "$DOMAIN/compute/servers" "serverIds" 10
  _cb_delete_all_try_batch "AT-CON-DELALL-003" "인스턴스 스냅샷" "$DOMAIN/compute/images" "imageIds" 5
  _cb_delete_all_try_batch "AT-CON-DELALL-004" "볼륨 백업 스케줄" "$DOMAIN/block-storage/volumes/backups-schedule" "scheduleIds" 3
  _cb_delete_all_try_backups "AT-CON-DELALL-005" "$DOMAIN/block-storage/volumes/backups" 3
  _cb_delete_all_try_batch "AT-CON-DELALL-006" "볼륨 스냅샷" "$DOMAIN/block-storage/volumes/snapshots" "snapshotIds" 8
  _cb_delete_all_try_batch "AT-CON-DELALL-007" "볼륨" "$DOMAIN/block-storage/volumes" "volumeIds" 5
  _cb_delete_all_try_batch "AT-CON-DELALL-008" "이미지" "$DOMAIN/compute/images" "imageIds" 5
  _cb_delete_all_try_batch "AT-CON-DELALL-009" "배치 그룹" "$DOMAIN/compute/server-groups" "serverGroupIds" 3
  _cb_delete_all_try_static_routes "AT-CON-DELALL-010"
  _cb_delete_all_try_router_interfaces "AT-CON-DELALL-011"
  _cb_delete_all_try_batch "AT-CON-DELALL-012" "라우터" "$DOMAIN/network/routers" "routerIds" 3
  _cb_delete_all_try_batch "AT-CON-DELALL-013" "static 포트" "$DOMAIN/network/ports" "portIds" 3
  _cb_delete_all_try_subnet_ports "AT-CON-DELALL-028"
  _cb_delete_all_try_batch "AT-CON-DELALL-014" "세그먼트 서브넷" "$DOMAIN/network/subnets" "subnetIds" 3
  _cb_delete_all_try_batch "AT-CON-DELALL-015" "세그먼트" "$DOMAIN/network/networks" "networkIds" 3
  _cb_delete_all_try_batch "AT-CON-DELALL-016" "볼륨 그룹" "$DOMAIN/block-storage/volume-groups" "volumeGroupIds" 3
  _cb_delete_all_try_batch "AT-CON-DELALL-017" "볼륨 그룹 타입" "$DOMAIN/block-storage/volume-group-types" "volumeGroupTypeIds" 3
  _cb_delete_all_try_batch "AT-CON-DELALL-018" "볼륨 타입" "$DOMAIN/block-storage/volumes/volume-type" "volumeTypeIds" 3
  _cb_delete_all_try_batch "AT-CON-DELALL-019" "볼륨 QoS" "$DOMAIN/block-storage/volumes/volume-type-qos" "qosIds" 3
  _cb_delete_all_try_batch "AT-CON-DELALL-020" "보안그룹" "$DOMAIN/network/security-groups?ownerProjectId=$PROJECT_ID" "securityGroupIds" 3
  _cb_delete_all_try_batch "AT-CON-DELALL-021" "키페어" "$DOMAIN/compute/keypairs" "keypairNames" 3
  _cb_delete_all_try_batch "AT-CON-DELALL-022" "인스턴스 유형" "$DOMAIN/compute/flavors" "flavorIds" 3
  if declare -f ui_divider >/dev/null 2>&1; then
    ui_divider thin
  fi

  # 실패가 있었으면 남은 자원을 다시 조회해 무엇이 쓰고 있는지 표시 (조회 전용)
  if (( fail > 0 )); then
    diagnose_remaining_candidates
  fi

  if [[ "${CB_DELETE_ALL_ASSUME_YES:-false}" != "true" && "${CB_DELETE_ALL_DRY_RUN:-false}" != "true" ]]; then
    delete_remaining_project_cinder_resources
  fi

  _cb_delete_all_finish "$script_start_time" "$run_started_compact" "잔여 리소스 삭제"

  if [[ "$fail" -eq 0 ]]; then
    return 0
  fi
  return 1
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_all_resources
fi
