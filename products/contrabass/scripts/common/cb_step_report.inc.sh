# Contrabass 시나리오 단계 리포트 — PASS/FAIL/SKIP, safe_curl, 폴링, 삭제 배치.
#
# 구성:
#   1) 폴링 간격 헬퍼
#   2) PASS/FAIL/SKIP · Cause · try_step(*_here) 래퍼
#   3) not-found · safe_curl · HTTP FAIL
#   4) 생성/확인/삭제 결과 KV
#   5) 폴링 프리미티브 · 리소스 fetch
#   6) 고수준 폴러 (server/volume/LB/delete-absent/settled)
#   7) 삭제 배치 헬퍼

# 폴링 기본 간격·연결 타임아웃(초)
CB_POLL_INTERVAL_SEC=5
CB_STATUS_POLL_CONNECT_TIMEOUT_SEC=15
CB_STATUS_POLL_MAX_TIME_SEC=45

# ── 1) 폴링 간격 헬퍼 ──────────────────────────────────────────────────────

# CB_POLL_INTERVAL_SEC 값 반환
_cb_poll_interval_sec() {
  printf '%s' "${CB_POLL_INTERVAL_SEC:-5}"
}

# 총 대기 시간(초)을 폴링 시도 횟수로 변환
_cb_timeout_to_poll_attempts() {
  local timeout_sec="${1:-300}"
  local interval_sec="${2:-$(_cb_poll_interval_sec)}"
  [[ "$interval_sec" -gt 0 ]] || interval_sec=5
  printf '%s' $(( (timeout_sec + interval_sec - 1) / interval_sec ))
}

# ── 2) PASS/FAIL/SKIP · Cause · try_step 래퍼 ───────────────────────────────

# PASS/FAIL/SKIP 라벨용 "tc | automation_id | title" 문자열 생성
# TC 없이 AT만 있을 때: CB_TRY_STEP_AT_ID 로 두 번째 슬롯 채움 (예: [26] AT-DEL-ALL)
_cb_step_status_line_suffix() {
  local tc="$1" title="$2"
  local at="-"
  if [[ "$tc" == "-" && -n "${CB_TRY_STEP_AT_ID:-}" ]]; then
    at="$CB_TRY_STEP_AT_ID"
  elif declare -F cb_tc_lookup_step >/dev/null 2>&1 && cb_tc_lookup_step "$tc" "$title" 2>/dev/null; then
    [[ -n "${CB_TC_LOOKUP_AT:-}" ]] && at="$CB_TC_LOOKUP_AT"
  fi
  printf '%s | %s | %s' "$tc" "$at" "$title"
}

# 오류 KV 쌍을 TC 리포트 note 한 줄로 변환
_cb_step_format_fail_note_from_pairs() {
  local note="" k v val
  while (($# >= 2)); do
    k="$1"
    val="$2"
    shift 2
    [[ -z "$val" || "$val" == "null" ]] && continue
    v="${val//$'\n'/ }"
    v="${v//$'\r'/ }"
    v="${v//$'\t'/ }"
    if ((${#v} > 200)); then
      v="${v:0:197}..."
    fi
    if [[ -n "$note" ]]; then
      note+=" | "
    fi
    note+="${k}: ${v}"
  done
  if ((${#note} > 500)); then
    note="${note:0:497}..."
  fi
  printf '%s' "$note"
}

# 오류 KV 블록 출력 후 FAIL 라인 표시 (CB_STEP_ERROR_EMIT_STDOUT=1 시 stdout)
_cb_step_emit_error_pairs_then_fail() {
  local tc="$1" title="$2"
  shift 2
  local -a _fail_pairs=("$@")
  _cb_delete_prepend_resource_pairs_to_fail _fail_pairs
  local _hdr="${CB_STEP_ERROR_BLOCK_TITLE:-📄 오류 정보}"
  local -i _w="${CB_STEP_ERROR_LABEL_WIDTH:-${CB_STEP_RESULT_LABEL_WIDTH:-20}}"
  local -i _fd=2
  [[ "${CB_STEP_ERROR_EMIT_STDOUT:-}" == "1" ]] && _fd=1

  export CB_STEP_LAST_FAIL_NOTE="$(_cb_step_format_fail_note_from_pairs "${_fail_pairs[@]}")"
  local _skip_blank="${CB_STEP_ERROR_SUPPRESS_LEADING_BLANK:-}"
  unset CB_STEP_ERROR_SUPPRESS_LEADING_BLANK 2>/dev/null || true
  if ((_fd == 2)) && [[ "$_skip_blank" != "1" ]]; then
    echo "" >&2
  fi
  echo "$_hdr" >&$_fd
  local k v
  for ((i = 0; i < ${#_fail_pairs[@]}; i += 2)); do
    k="${_fail_pairs[i]}"
    v="${_fail_pairs[i + 1]}"
    printf '   %-*s : %s\n' "$_w" "$k" "$v" >&$_fd
  done
  echo "" >&$_fd
  echo "❌ FAIL | $(_cb_step_status_line_suffix "$tc" "$title")" >&$_fd
}

# HTTP 상태 코드를 한글 Cause 문구로 변환
_cb_step_cause_from_http() {
  local http="${1:-}"

  if [[ -z "$http" || "$http" == "?" || "$http" == "0" ]]; then
    printf '%s' '연결 실패(네트워크/SSL/DNS/Timeout)'
    return 0
  fi

  if [[ ! "$http" =~ ^[0-9]+$ ]]; then
    printf '%s' 'HTTP 요청 실패'
    return 0
  fi

  case "$http" in
    400) printf '%s' '잘못된 요청(파라미터/본문)' ;;
    401) printf '%s' '인증 실패(토큰/쿠키 만료 또는 무효)' ;;
    403) printf '%s' '권한 없음(프로젝트/역할)' ;;
    404) printf '%s' '요청 URL 또는 리소스 없음' ;;
    408) printf '%s' '요청 시간 초과' ;;
    409) printf '%s' '충돌(상태 불일치/중복/의존 리소스)' ;;
    422) printf '%s' '요청 본문/파라미터 오류' ;;
    429) printf '%s' '요청 제한 초과' ;;
    500) printf '%s' '서버 내부 오류' ;;
    502) printf '%s' '게이트웨이/프록시 오류' ;;
    503) printf '%s' '서비스 사용 불가' ;;
    504) printf '%s' '게이트웨이 시간 초과' ;;
    4*) printf '%s' '클라이언트 요청 오류' ;;
    5*) printf '%s' '서버/인프라 오류' ;;
    *) printf '%s' 'HTTP 요청 실패' ;;
  esac
}

# returnCode·플랫폼 코드를 한글 Cause 문구로 변환
_cb_step_cause_from_return_code() {
  local rc="${1:-}"
  local n=""

  rc="$(cb_step_normalize_return_code "$rc")"

  if [[ "$rc" =~ ^[0-9]+$ ]]; then
    n="$rc"

    case "$n" in
      400) printf '%s' '잘못된 요청(returnCode)'; return 0 ;;
      401) printf '%s' 'API 인증 거부(returnCode)'; return 0 ;;
      403) printf '%s' 'API 권한 거부(returnCode)'; return 0 ;;
      404) printf '%s' '대상 리소스 없음(returnCode)'; return 0 ;;
      409) printf '%s' '요청 거부(상태 불일치 또는 충돌)'; return 0 ;;
      422) printf '%s' '요청 검증 실패(returnCode)'; return 0 ;;
      500|501|502|503|504) printf '%s' '백엔드 처리 오류(returnCode)'; return 0 ;;
    esac

    if (( n >= 400 && n < 500 )); then
      printf '%s' '클라이언트 오류(returnCode)'
      return 0
    fi

    if (( n >= 500 && n < 600 )); then
      printf '%s' '서버 오류(returnCode)'
      return 0
    fi
  fi

  case "$rc" in
    COMMON_CONFLICT)
      printf '%s' '리소스 사용 중/의존 리소스 잔존'
      return 0
      ;;
    COMMON_BAD_REQUEST)
      printf '%s' '잘못된 요청(플랫폼)'
      return 0
      ;;
    COMMON_ERROR|*_ERROR|*ERROR*|FAIL|FAILED|FAILURE)
      printf '%s' '비즈니스 규칙/플랫폼 거부'
      return 0
      ;;
  esac

  printf '%s' 'API 응답 오류'
}

# HTTP·returnCode·message를 종합해 Cause 문구 결정
_cb_step_cause_from_api_error() {
  local http="${1:-?}" rc="${2:-}" msg="${3:-}"
  local msg_lc=""

  if [[ -n "$msg" && "$msg" != "—" && "$msg" != "null" ]]; then
    msg_lc="${msg,,}"
    if [[ "$msg_lc" == *"vm_state"* || "$msg_lc" == *"while it is in"* \
      || "$msg_lc" == *"while it is"* || "$msg_lc" == *"invalid state"* \
      || "$msg_lc" == *"not in a valid state"* || "$msg_lc" == *"wrong state"* ]]; then
      printf '%s' '인스턴스 상태 불일치(작업 불가)'
      return 0
    fi
    if [[ "$msg_lc" == *"already exist"* || "$msg_lc" == *"already in use"* \
      || "$msg_lc" == *"duplicate"* || "$msg_lc" == *"conflict with"* ]]; then
      printf '%s' '리소스 중복/충돌'
      return 0
    fi
  fi

  if [[ -n "$rc" && "$rc" != "?" && "$rc" != "null" ]]; then
    _cb_step_cause_from_return_code "$rc"
    return 0
  fi

  if [[ "$http" =~ ^5[0-9]{2}$ ]]; then
    printf '%s' 'API 응답 오류'
    return 0
  fi

  _cb_step_cause_from_http "$http"
}

# returnCode 정규화 (user:uuid::500 → 500, COMMON_* 등은 유지)
cb_step_normalize_return_code() {
  local rc="${1:-}"

  [[ -z "$rc" || "$rc" == "null" ]] && return 0

  if [[ "$rc" =~ ::([0-9]+)$ ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
    return 0
  fi

  printf '%s' "$rc"
}

# returnCode가 성공 코드(200·COMMON_OK 등)이면 0
cb_step_rc_ok() {
  local rc="${1:-}"

  [[ -z "$rc" ]] && return 1

  rc="$(cb_step_normalize_return_code "$rc")"

  case "$rc" in
    0|200|201|202|204|COMMON_OK|OK|SUCCESS)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

# 단계 PASS 출력 (선택 상세 줄 포함)
cb_step_pass() {
  local tc="$1" title="$2"
  shift 2

  local _skip_blank="${CB_STEP_PASS_SUPPRESS_LEADING_BLANK:-}"
  unset CB_STEP_PASS_SUPPRESS_LEADING_BLANK

  if [[ "$_skip_blank" != "1" ]]; then
    echo ""
  fi

  echo "✅ PASS | $(_cb_step_status_line_suffix "$tc" "$title")"

  local line
  for line in "$@"; do
    echo "   $line"
  done
}

# 단계 SKIP 출력 (try_step skip 카운트 연동)
cb_step_skip() {
  local tc="$1" title="$2"
  shift 2

  export CB_TRY_STEP_IS_SKIP=1

  local _hdr="${CB_STEP_SKIP_BLOCK_TITLE:-📄 확인 결과}"
  local -i _w="${CB_STEP_SKIP_LABEL_WIDTH:-${CB_STEP_ERROR_LABEL_WIDTH:-20}}"

  echo ""
  echo "$_hdr"
  while (($# >= 2)); do
    printf '   %-*s : %s\n' "$_w" "$1" "$2"
    shift 2
  done
  echo ""
  echo "⚠️ SKIP | $(_cb_step_status_line_suffix "$tc" "$title")"
}

# try_step 컨텍스트로 PASS 출력
cb_step_pass_here() {
  cb_step_pass "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$@"
}

# try_step 컨텍스트로 SKIP 출력
cb_step_skip_here() {
  cb_step_skip "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$@"
}

# 필수 ID env 미설정 시 SKIP 출력
cb_step_skip_missing_id_here() {
  local _var="$1" _action="${2:-삭제 생략}"
  local _ids_name _note
  _ids_name="$(basename "${IDS_FILE:-${CEPH_IDS_FILE:-ids.env}}")"
  _note="${3:-생성 실패 또는 ${_ids_name}에 저장되지 않음}"
  cb_step_skip_here "Cause" "${_var} 없음" "Action" "$_action" "Note" "$_note"
}

# API 응답이 대상 없음일 때 SKIP 출력
cb_step_skip_resource_not_found_here() {
  local _detail="${1:-}"
  if [[ -n "$_detail" ]]; then
    cb_step_skip_here "Cause" "대상 리소스 없음 (이미 삭제됨)" "Action" "삭제 생략" "Note" "$_detail"
  else
    cb_step_skip_here "Cause" "대상 리소스 없음 (이미 삭제됨)" "Action" "삭제 생략"
  fi
}

# HTTP 전송 실패 FAIL (stderr 덤프 시 response 필드 생략)
cb_step_fail_http() {
  local tc="$1" title="$2" http="${3:-?}" note="${4:-}"
  local _cause _pairs
  _cause=$(_cb_step_cause_from_api_error "$http" "" "$note")
  if _cb_step_http_response_stderr_dumped; then
    _pairs=( "Cause" "$_cause" "Note" "응답 본문은 위 stderr 덤프를 참조하세요." )
  else
    _pairs=( "Cause" "$_cause" "HTTP" "$http" )
    if [[ -n "$note" && "$note" != "(세부 없음)" ]]; then
      _pairs+=( "Message" "$note" )
    fi
  fi
  _cb_step_emit_error_pairs_then_fail "$tc" "$title" "${_pairs[@]}"
}

# HTTP 2xx이나 returnCode·비즈니스 오류 FAIL
cb_step_fail_return_code() {
  local tc="$1" title="$2" http="$3" rc="$4" msg="$5"
  local body="${msg:-}" _cause _pairs _rc_disp
  [[ -z "$body" || "$body" == "null" ]] && body=""
  _rc_disp="$(cb_step_normalize_return_code "$rc")"
  _cause=$(_cb_step_cause_from_api_error "${http:-?}" "$rc" "${body:-—}")
  if _cb_step_http_response_stderr_dumped; then
    _pairs=( "Cause" "$_cause" )
    [[ -n "$_rc_disp" && "$_rc_disp" != "?" && "$_rc_disp" != "null" ]] && \
      _pairs+=( "returnCode" "$_rc_disp" )
    if [[ -n "$body" ]]; then
      _pairs+=( "Message" "$body" )
    else
      _pairs+=( "Note" "응답 본문은 위 stderr 덤프를 참조하세요." )
    fi
  else
    _pairs=( "Cause" "$_cause" "HTTP" "${http:-?}" )
    [[ -n "$_rc_disp" && "$_rc_disp" != "?" && "$_rc_disp" != "null" ]] && \
      _pairs+=( "returnCode" "$_rc_disp" )
    if [[ -n "$body" ]]; then
      _pairs+=( "Message" "$body" )
    fi
  fi
  _cb_step_emit_error_pairs_then_fail "$tc" "$title" "${_pairs[@]}"
}

# FAIL 인자를 오류 KV 블록으로 변환해 출력
_cb_step_fail_split_kv_lines() {
  local tc="$1" title="$2" first_reason="$3"
  shift 3
  local -a ck=() cv=() plain=() pairs=( "Cause" "$first_reason" )
  local line k v merged i

  # 인자가 짝수 개이고 홀수번째가 모두 순수 키(콜론 없는 영문 단어)면 (키,값) 쌍으로 직접 해석.
  # 값에 "Status: ..." 같은 콜론 텍스트가 있어도 라인 휴리스틱에 하이재킹되지 않도록 함.
  if (($# > 0 && $# % 2 == 0)); then
    local _pairwise=1
    for ((i = 1; i <= $#; i += 2)); do
      [[ "${!i}" =~ ^[A-Za-z][A-Za-z0-9_]*$ ]] || { _pairwise=0; break; }
    done
    if ((_pairwise)); then
      local -a _args=("$@")
      for ((i = 0; i < ${#_args[@]}; i += 2)); do
        [[ -z "${_args[i + 1]}" ]] && continue
        pairs+=( "${_args[i]}" "${_args[i + 1]}" )
      done
      _cb_step_emit_error_pairs_then_fail "$tc" "$title" "${pairs[@]}"
      return
    fi
  fi

  for line in "$@"; do
    [[ -z "$line" ]] && continue
    if [[ "$line" == *:* ]]; then
      k=$(printf '%s' "${line%%:*}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
      v=$(printf '%s' "${line#*:}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
      if [[ "$k" =~ ^[A-Za-z][A-Za-z0-9_]*$ ]]; then
        ck+=("$k")
        cv+=("$v")
        continue
      fi
    fi
    plain+=("$line")
  done
  if ((${#plain[@]} > 0)); then
    if ((${#plain[@]} % 2 == 0)); then
      for ((i = 0; i < ${#plain[@]}; i += 2)); do
        pairs+=( "${plain[i]}" "${plain[i + 1]}" )
      done
    else
      merged=""
      for line in "${plain[@]}"; do
        [[ -n "$merged" ]] && merged+=" | "
        merged+="$line"
      done
      pairs+=( "Message" "$merged" )
    fi
  fi
  for ((i = 0; i < ${#ck[@]}; i++)); do
    pairs+=( "${ck[i]}" "${cv[i]}" )
  done
  _cb_step_emit_error_pairs_then_fail "$tc" "$title" "${pairs[@]}"
}

# 검증 실패 FAIL 출력
cb_step_fail_validate() {
  local tc="$1" title="$2"
  shift 2
  _cb_step_fail_split_kv_lines "$tc" "$title" "검증 실패" "$@"
}

# 지정 Cause와 KV로 FAIL 출력
cb_step_fail_reason() {
  local tc="$1" title="$2" reason="$3"
  shift 3
  _cb_step_fail_split_kv_lines "$tc" "$title" "$reason" "$@"
}

# try_step 컨텍스트로 returnCode FAIL 출력
cb_step_fail_return_code_here() {
  cb_step_fail_return_code "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$@"
}

# try_step 컨텍스트로 검증 FAIL 출력
cb_step_fail_validate_here() {
  cb_step_fail_validate "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$@"
}

# try_step 컨텍스트로 Cause FAIL 출력
cb_step_fail_reason_here() {
  cb_step_fail_reason "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$@"
}

# ids 섹션 없음 등 삭제 시나리오 중단 UI 출력
cb_delete_abort_no_ids() {
  local title="${1:?title}" cause="${2:?cause}" action="${3:-}"
  : "${RED:=}" "${NC:=}"
  echo ""
  ui_divider double
  echo -e "${RED}⛔ ${title}를 중단합니다.${NC}"
  ui_divider double
  echo ""
  echo "   원인: ${cause}"
  [[ -n "$action" ]] && echo "   조치: ${action}"
  echo ""
  return 1
}

# 필수 env 미설정 시 FAIL 출력 (배치 중간 단계는 Enter 생략)
cb_step_require_env_vars() {
  local scenario_title="$1"
  shift

  local var missing=0

  for var in "$@"; do
    [[ -z "${!var:-}" ]] && missing=1
  done

  (( missing == 0 )) && return 0

  local -a lines=()

  for var in "$@"; do
    lines+=("$var: ${!var:-<없음>}")
  done

  cb_step_fail_reason "-" "$scenario_title" "사전조건이 충족되지 않았습니다." "${lines[@]}" \
    "→ 사전조건 단계를 먼저 완료하세요."

  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" != "1" ]] || [[ "${CB_BATCH_FINAL_STEP:-}" == "1" ]]; then
    cb_step_read_enter_to_continue
  fi

  return 1
}

# 고정 시간 sleep 대기 (상태 폴링·경과 줄 없음)
cb_step_countdown_sleep_seconds() {
  local total="${1:-0}"
  local label="${2:-대기}"

  [[ "$total" -le 0 ]] && return 0
  echo -n "⏳ ${label} 중..."
  sleep "$total"
  echo " (${total}초 대기 완료)"
  echo ""
}

# 삭제·변경 후 플랫폼 비동기 반영 대기 (초)
cb_step_wait_async_done() {
  local sec="${1:-3}"

  echo ""
  echo "⏳ 비동기 처리 완료 대기 중... (${sec}초)"
  sleep "$sec"
}

# ── 3) not-found · safe_curl · HTTP FAIL ────────────────────────────────────

# API JSON 응답에서 오류 메시지 한 줄 추출
_cb_step_batch_message() {
  local _m
  _m=$(safe_jq '.data.errorMessageList[0] // .data.message // .returnMessage // .message // empty' "${1:-}")
  [[ "$_m" == "null" ]] && _m=""
  printf '%s' "$_m"
}

# 삭제 응답이 대상 없음(404·COMMON_NOT_FOUND 등)이면 0
_cb_step_response_is_resource_not_found() {
  local http="${1:-}" resp="${2:-}"
  local code biz_status data_msg ret_msg combined

  if [[ "$http" == "404" ]]; then
    return 0
  fi

  [[ -n "$resp" ]] || return 1

  code=$(safe_jq '.returnCode // .status // empty' "$resp")
  biz_status=$(safe_jq '.data.status // empty' "$resp")
  data_msg=$(safe_jq '.data.message // empty' "$resp")
  ret_msg=$(safe_jq '.returnMessage // empty' "$resp")
  [[ "$code" == "null" ]] && code=""
  [[ "$biz_status" == "null" ]] && biz_status=""
  [[ "$data_msg" == "null" ]] && data_msg=""
  [[ "$ret_msg" == "null" ]] && ret_msg=""

  if [[ "$code" == "404" || "$biz_status" == "404" ]]; then
    return 0
  fi
  if [[ "$data_msg" == "COMMON_NOT_FOUND" ]]; then
    return 0
  fi

  combined="${ret_msg}$(_cb_step_batch_message "$resp")"
  if [[ "${combined,,}" == *"could not be found"* || "${combined,,}" == *"does not exist"* || "${combined,,}" == *"not found"* ]]; then
    return 0
  fi

  return 1
}

# not-found SKIP Note용 메시지 중복·식별자 정리
_cb_step_simplify_not_found_note() {
  local msg="${1:-}"
  local prefix rest

  msg=$(printf '%s' "$msg" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
  [[ -z "$msg" ]] && return 0

  if [[ "$msg" =~ ^([^:]+)[[:space:]]*:[[:space:]]*(.+)$ ]]; then
    prefix="${BASH_REMATCH[1]}"
    prefix="${prefix#"${prefix%%[![:space:]]*}"}"
    prefix="${prefix%"${prefix##*[![:space:]]}"}"
    rest="${BASH_REMATCH[2]}"
    rest="${rest#"${rest%%[![:space:]]*}"}"
    if [[ -n "$prefix" && "$rest" == *"$prefix"* ]]; then
      msg="$rest"
    fi
  fi

  msg=$(printf '%s' "$msg" | sed -E \
    -e 's/(Group type|Volume type|Security group|Group|Flavor|Port|Subnet|Network|Router) [0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/\1/g' \
    -e 's/Keypair[[:space:]]+[^[:space:]]+[[:space:]]+not[[:space:]]+found/Keypair not found/g' \
    -e 's/[[:space:]]+/ /g' -e 's/[[:space:]]+\././g')

  printf '%s' "$msg"
}

# 삭제 대상 없음이면 SKIP 출력 후 0 (호출부에서 ids 정리 등 후속 처리)
_cb_delete_skip_if_resource_not_found() {
  local http="${1:-}" resp="${2:-}"
  local _msg="" _i=0
  local -a _skip_args=()

  if ! _cb_step_response_is_resource_not_found "$http" "$resp"; then
    return 1
  fi

  _CB_DELETE_RESULT_PAIRS=()
  if [[ "$(type -t CB_DELETE_RESOURCE_LINE_FN 2>/dev/null)" == function ]]; then
    CB_DELETE_RESOURCE_LINE_FN
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  fi
  while (( _i < ${#_CB_DELETE_RESULT_PAIRS[@]} )); do
    _skip_args+=("${_CB_DELETE_RESULT_PAIRS[_i]}" "${_CB_DELETE_RESULT_PAIRS[_i + 1]}")
    ((_i += 2))
  done

  _msg=$(_cb_step_batch_message "$resp")
  [[ -z "$_msg" ]] && _msg=$(safe_jq '.returnMessage // empty' "$resp")
  [[ "$_msg" == "null" ]] && _msg=""
  _msg=$(_cb_step_simplify_not_found_note "$_msg")

  _skip_args+=("Cause" "대상 리소스 없음 (이미 삭제됨)" "Action" "삭제 생략")
  [[ -n "$_msg" ]] && _skip_args+=("Note" "$_msg")

  cb_step_skip_here "${_skip_args[@]}"
  return 0
}

# stderr에 HTTP/JSON 응답을 이미 덤프했는지 확인 (오류 KV 중복 방지)
_cb_step_http_response_stderr_dumped() {
  [[ "${CB_STEP_HTTP_RESPONSE_STDERR_DUMPED:-}" == "1" ]] || \
    [[ "${CB_STEP_HTTP_JSON_STDERR_DUMPED:-}" == "1" ]]
}

# 배치 응답 본문에서 FAIL을 출력했으면 0
_cb_step_fail_from_batch_body_if_any() {
  local http="${1:-?}" resp="${2:-}"
  [[ -n "$resp" ]] || return 1

  local code biz_status succ failc msg
  succ=$(safe_jq '.data.successCount // -1' "$resp")
  failc=$(safe_jq '.data.failedCount // -1' "$resp")
  code=$(safe_jq '.returnCode // .status // empty' "$resp")
  biz_status=$(safe_jq '.data.status // empty' "$resp")
  msg=$(_cb_step_batch_message "$resp")

  failc=$((${failc:-0}))
  succ=$((${succ:-0}))
  if (( failc > 0 )); then
    [[ -z "$msg" ]] && msg="failedCount: $failc"
    cb_step_fail_return_code_here "$http" "${biz_status:-${code:-?}}" "$msg"
    return 0
  fi
  if [[ -n "$code" ]] && ! cb_step_rc_ok "$code"; then
    [[ -z "$msg" ]] && msg="—"
    cb_step_fail_return_code_here "$http" "${biz_status:-$code}" "$msg"
    return 0
  fi
  return 1
}

# 비2xx 시 stderr에 응답 본문·curl 오류 출력
_cb_step_http_stderr_dump_failure() {
  [[ "${CB_STEP_SERVER_POLL_QUIET:-}" == "1" ]] && return 0
  local desc="$1" http_code="$2" http_body="$3" curl_stderr="${4:-}"
  local code_disp="${http_code:-}"
  [[ -z "$code_disp" ]] && code_disp="(없음·연결 실패 등)"
  echo "⚠️ HTTP 실패 ($desc): 코드 $code_disp" >&2
  echo "   응답 일부:" >&2
  if [[ -z "$http_body" ]]; then
    echo "   (본문 없음)" >&2
  elif declare -f safe_parse_json >/dev/null 2>&1 && safe_parse_json '.' "$http_body" &>/dev/null; then
    export CB_STEP_HTTP_JSON_STDERR_DUMPED=1
    export CB_STEP_HTTP_RESPONSE_STDERR_DUMPED=1
    safe_parse_json '.' "$http_body" | sed 's/^/   /' | head -20 >&2
    [[ $(safe_parse_json '.' "$http_body" | wc -l) -gt 20 ]] && echo "   ... (이하 생략)" >&2
  else
    export CB_STEP_HTTP_RESPONSE_STDERR_DUMPED=1
    echo "$http_body" | fold -s -w 80 | sed 's/^/   /' | head -20 >&2
    [[ $(echo "$http_body" | wc -l) -gt 20 ]] && echo "   ... (이하 생략)" >&2
  fi
  if [[ -n "$curl_stderr" ]]; then
    echo "" >&2
    echo "   curl stderr (연결·SSL·프록시 등):" >&2
    echo "$curl_stderr" | head -15 | sed 's/^/   /' >&2
    [[ $(echo "$curl_stderr" | wc -l) -gt 15 ]] && echo "   ... (이하 생략)" >&2
  fi
}

# SAFE_CURL_HTTP_CODE를 변수·파일·PPID 캐시에 저장
_cb_step_persist_http_code() {
  local code="${1:-}"
  if [[ -n "${SAFE_CURL_HTTP_CODE_FILE:-}" ]]; then
    printf '%s' "$code" >"$SAFE_CURL_HTTP_CODE_FILE" 2>/dev/null || true
  fi
  export SAFE_CURL_HTTP_CODE="$code"
  printf '%s' "$code" >"${SAFE_CURL_HTTP_CODE_CACHE:-${TMPDIR:-/tmp}/.safe_curl_http_${PPID}}" 2>/dev/null || true
}

# 비2xx 응답 FAIL — 배치 본문 우선, 없으면 HTTP Cause
_cb_step_http_curl_non2xx_fail() {
  local http="${1:-?}" resp="${2:-}"
  if _cb_step_fail_from_batch_body_if_any "$http" "$resp"; then
    return 1
  fi
  if [[ -z "${SAFE_CURL_HTTP_CODE:-}" ]]; then
    cb_step_sync_safe_curl_http
    http="${SAFE_CURL_HTTP_CODE:-$http}"
  fi
  cb_step_fail_http "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "${http:-?}"
  return 1
}

# cb_step_safe_curl_into 실패 직후 통합 FAIL 처리
cb_step_fail_after_safe_curl() {
  local resp="${1:-}"
  local _http="${SAFE_CURL_HTTP_CODE:-}"
  if [[ -z "$_http" ]]; then
    cb_step_sync_safe_curl_http
    _http="${SAFE_CURL_HTTP_CODE:-?}"
  fi
  _cb_step_http_curl_non2xx_fail "${_http:-?}" "$resp"
}

# subshell curl 후 PPID 캐시에서 SAFE_CURL_HTTP_CODE 복구
cb_step_sync_safe_curl_http() {
  local _cache="${SAFE_CURL_HTTP_CODE_CACHE:-${TMPDIR:-/tmp}/.safe_curl_http_${PPID}}"

  [[ -f "$_cache" ]] && read -r SAFE_CURL_HTTP_CODE < "$_cache" || true
  export SAFE_CURL_HTTP_CODE
}

# curl 본문을 변수에 저장 — 비2xx도 본문 유지, 실패 시 stderr 덤프
cb_step_safe_curl_into() {
  local _out_var="$1" desc="$2"
  shift 2

  local tmp curl_bin="${CURL_PATH:-curl}"
  local http_response http_code http_body curl_stderr="" stderr_file=""

  tmp=$(mktemp "${TMPDIR:-/tmp}/cb_safe_curl.XXXXXX" 2>/dev/null) || return 1
  export SAFE_CURL_HTTP_CODE_FILE="$tmp"
  unset CB_STEP_HTTP_JSON_STDERR_DUMPED 2>/dev/null || true
  unset CB_STEP_HTTP_RESPONSE_STDERR_DUMPED 2>/dev/null || true

  stderr_file=$(mktemp 2>/dev/null) || stderr_file=""
  if [[ -n "$stderr_file" ]]; then
    http_response=$("$curl_bin" "$@" -s -L -w "\n%{http_code}" 2>"$stderr_file")
    [[ -s "$stderr_file" ]] && curl_stderr=$(<"$stderr_file")
    rm -f "$stderr_file" 2>/dev/null || true
  else
    http_response=$("$curl_bin" "$@" -s -L -w "\n%{http_code}" 2>/dev/null)
  fi

  http_code=$(echo "$http_response" | tail -n1)
  http_body=$(echo "$http_response" | sed '$d')
  _cb_step_persist_http_code "${http_code:-}"
  rm -f "$tmp" 2>/dev/null || true
  unset SAFE_CURL_HTTP_CODE_FILE
  printf -v "$_out_var" '%s' "$http_body"

  if [[ "$http_code" =~ ^[0-9]{3}$ ]] && ((http_code >= 200 && http_code < 300)); then
    return 0
  fi
  if [[ "${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}" == "1" ]] && \
     _cb_step_response_is_resource_not_found "$http_code" "$http_body"; then
    return 1
  fi
  _cb_step_http_stderr_dump_failure "$desc" "$http_code" "$http_body" "$curl_stderr"
  return 1
}

# ── 4) 생성/확인/삭제 결과 KV ──────────────────────────────────────────────

# stdout에 KV 블록만 출력 (PASS/FAIL 없음)
_cb_step_emit_kv_block() {
  local hdr="$1"
  local -i _w="$2"
  shift 2
  echo "$hdr"
  while (($# >= 2)); do
    printf '   %-*s : %s\n' "$_w" "$1" "$2"
    shift 2
  done
  [[ "${CB_STEP_KV_NO_TRAILING_BLANK:-}" != "1" ]] && echo ""
}

# KV 블록 출력 후 PASS
cb_step_emit_kv_block_then_pass() {
  local tc="$1" title="$2" hdr="$3"
  local -i _w="$4"
  shift 4
  CB_STEP_KV_NO_TRAILING_BLANK=1
  _cb_step_emit_kv_block "$hdr" "$_w" "$@"
  unset CB_STEP_KV_NO_TRAILING_BLANK 2>/dev/null || true
  cb_step_pass "$tc" "$title"
}

# 생성 결과 KV 블록만 출력 (PASS 없음)
cb_step_emit_create_result_kv() {
  CB_STEP_KV_NO_TRAILING_BLANK=1
  _cb_step_emit_kv_block "${CB_STEP_RESULT_BLOCK_TITLE:-📄 생성 결과}" \
    "${CB_STEP_RESULT_LABEL_WIDTH:-20}" "${@:3}"
  unset CB_STEP_KV_NO_TRAILING_BLANK
}

# 생성 결과 KV 블록 출력 후 PASS
cb_step_emit_create_result_pass() {
  cb_step_emit_kv_block_then_pass "$1" "$2" "${CB_STEP_RESULT_BLOCK_TITLE:-📄 생성 결과}" \
    "${CB_STEP_RESULT_LABEL_WIDTH:-20}" "${@:3}"
}

# 확인 결과 KV 블록 출력 후 PASS
cb_step_emit_verify_result_pass() {
  local _had="${CB_STEP_RESULT_BLOCK_TITLE+x}" _val="${CB_STEP_RESULT_BLOCK_TITLE-}"
  export CB_STEP_RESULT_BLOCK_TITLE="${CB_STEP_VERIFY_RESULT_TITLE:-📄 확인 결과}"
  cb_step_emit_create_result_pass "$@"
  if [[ "$_had" == "x" ]]; then
    export CB_STEP_RESULT_BLOCK_TITLE="$_val"
  else
    unset CB_STEP_RESULT_BLOCK_TITLE
  fi
}

# 삭제 결과 KV 블록 출력 후 PASS
cb_step_emit_delete_result_pass() {
  cb_step_emit_kv_block_then_pass "$1" "$2" "${CB_STEP_DELETE_RESULT_BLOCK_TITLE:-📄 삭제 결과}" \
    "${CB_STEP_DELETE_LABEL_WIDTH:-${CB_STEP_RESULT_LABEL_WIDTH:-20}}" "${@:3}"
}

# 삭제 결과 KV(_CB_DELETE_RESULT_PAIRS)에 key/value 쌍 추가
cb_delete_result_pair() {
  local _k="${1:?}" _v="${2:-}"
  [[ -z "$_v" || "$_v" == "null" ]] && return 0
  _CB_DELETE_RESULT_PAIRS+=("$_k" "$_v")
}

# DELETE FAIL 오류 블록 앞에 리소스 Name·ID 등 삽입
_cb_delete_prepend_resource_pairs_to_fail() {
  local -n _out="${1:?}"
  local _i=0
  if [[ "$(type -t CB_DELETE_RESOURCE_LINE_FN 2>/dev/null)" != function ]]; then
    return 0
  fi
  _CB_DELETE_RESULT_PAIRS=()
  CB_DELETE_RESOURCE_LINE_FN
  ((${#_CB_DELETE_RESULT_PAIRS[@]} == 0)) && return 0
  local -a _prefixed=()
  while ((_i < ${#_CB_DELETE_RESULT_PAIRS[@]})); do
    _prefixed+=("${_CB_DELETE_RESULT_PAIRS[_i]}" "${_CB_DELETE_RESULT_PAIRS[_i + 1]}")
    ((_i += 2))
  done
  _out=("${_prefixed[@]}" "${_out[@]}")
}

# ── 5) 폴링 프리미티브 · 리소스 fetch ──────────────────────────────────────

# 폴링 진행 경과 1줄 출력 — CB_STEP_POLL_PROGRESS_INDENT 기준, · 세로 정렬
cb_step_emit_poll_wait_line() {
  local rem="${1:-0}" st="${2:--}" el="${3:-}"
  local -i _pad="${CB_STEP_POLL_INDENT:-0}" _progress _lead

  [[ -z "$st" ]] && st="-"
  if [[ -z "$el" ]]; then
    printf '%*s   남은 시간: %4d초  현재 상태: %s\n' "$_pad" "" "$rem" "$st"
    return 0
  fi

  _progress="${CB_STEP_POLL_PROGRESS_INDENT:-${CB_STEP_POLL_INDENT:-7}}"
  _lead=$((_progress - ${#el} + 1))
  ((_lead < 0)) && _lead=0
  if [[ "${CB_STEP_POLL_ELAPSED_COMPACT:-}" == "1" ]]; then
    printf '%*s%s  · %s\n' "$_lead" "" "${el}s" "$st"
  else
    printf '%*s%s · %s\n' "$_lead" "" "${el}s elapsed" "$st"
  fi
}

# 폴링 목표 상태 도달 확인(✔) 1줄 출력
_cb_step_emit_poll_target_reached() {
  local st="${1:-?}" el="${2:-0}"
  local -i _pad="${CB_STEP_POLL_INDENT:-0}"
  local _reach="${CB_STEP_POLL_TARGET_REACHED- reached}"

  printf '%*s✔  %s%s (%ds)\n' "$_pad" "" "$st" "$_reach" "$el"
  _CB_POLL_EMITTED_REACHED=1
}

# 최대 대기(max_sec)에 따른 화면 출력 간격(초). GET 간격과 무관.
# ≤90→10, ≤300→15, ≤600→30, >600→60
_cb_step_default_poll_line_min_sec() {
  local max_sec="${1:-0}"
  (( max_sec <= 0 )) && { printf '30'; return; }
  (( max_sec <= 90 )) && { printf '10'; return; }
  (( max_sec <= 300 )) && { printf '15'; return; }
  (( max_sec <= 600 )) && { printf '30'; return; }
  printf '60'
}

# 폴링 진행 로그 스로틀 초기화 ($1=max_sec — 화면 출력 간격 산출용)
# CB_STEP_POLL_LINE_MIN_INTERVAL이 있으면 명시값을 우선한다.
cb_step_poll_progress_init() {
  local max_sec="${1:-0}"
  _CB_POLL_PROG_LAST_EMIT_TS=0
  _CB_POLL_PROG_LAST_STATUS=""
  _CB_POLL_LAST_TOKEN_SYNC_TS=0
  unset _CB_POLL_EMITTED_REACHED
  if [[ -n "${CB_STEP_POLL_LINE_MIN_INTERVAL:-}" && "${CB_STEP_POLL_LINE_MIN_INTERVAL}" =~ ^[0-9]+$ ]]; then
    _CB_POLL_LINE_MIN_SEC="$CB_STEP_POLL_LINE_MIN_INTERVAL"
  elif [[ "$max_sec" =~ ^[0-9]+$ && "$max_sec" -gt 0 ]]; then
    _CB_POLL_LINE_MIN_SEC="$(_cb_step_default_poll_line_min_sec "$max_sec")"
  else
    _CB_POLL_LINE_MIN_SEC=30
  fi
}

# 토큰/인증 관련 status면 0 (RC:612 ExtendedAccessToken 포함, token 대소문자 무시)
_cb_step_poll_is_token_status() {
  local st="${1:-}" st_uc=""
  [[ -z "$st" ]] && return 1
  st_uc=$(printf '%s' "$st" | tr '[:lower:]' '[:upper:]')
  [[ "$st_uc" == *TOKEN* || "$st_uc" == RC:401* || "$st_uc" == RC:403* || \
     "$st_uc" == RC:603* || "$st_uc" == RC:604* || "$st_uc" == RC:612* ]]
}

# 폴링 진행 줄에 찍으면 안 되는 status (토큰·API returnCode 폴백 등)
_cb_step_poll_suppress_progress_status() {
  local st="${1:-}" st_uc=""
  [[ -z "$st" ]] && return 1
  _cb_step_poll_is_token_status "$st" && return 0
  st_uc=$(printf '%s' "$st" | tr '[:lower:]' '[:upper:]')
  # RC:400 common_bad_request 등 — 리소스 status가 아님
  [[ "$st_uc" == RC:* ]] && return 0
  return 1
}

# 간격·상태 변경 시에만 폴링 경과 줄 출력 (토큰·API 오류 status는 숨김)
cb_step_poll_progress_maybe_emit() {
  local rem="${1:-0}" st="${2:-}" el="${3:-}"
  _cb_step_poll_suppress_progress_status "$st" && return 0
  [[ -z "$st" ]] && st="-"
  local now sec min_iv="${_CB_POLL_LINE_MIN_SEC:-${CB_STEP_POLL_LINE_MIN_INTERVAL:-30}}"
  now=$(date +%s)
  if [[ "${_CB_POLL_PROG_LAST_EMIT_TS:-0}" -eq 0 ]]; then
    _CB_POLL_PROG_LAST_EMIT_TS="$now"
    _CB_POLL_PROG_LAST_STATUS="$st"
    cb_step_emit_poll_wait_line "$rem" "$st" "$el"
    return
  fi
  sec=$((now - _CB_POLL_PROG_LAST_EMIT_TS))
  if [[ "$st" != "${_CB_POLL_PROG_LAST_STATUS:-}" ]] || [[ "$sec" -ge "$min_iv" ]]; then
    _CB_POLL_PROG_LAST_EMIT_TS="$now"
    _CB_POLL_PROG_LAST_STATUS="$st"
    cb_step_emit_poll_wait_line "$rem" "$st" "$el"
  fi
}

# API 응답 본문에서 폴링용 status 추출 (없으면 returnCode 힌트만, 메시지/JWT 미첨부)
_cb_step_parse_poll_api_status() {
  local resp="$1" status_jq="$2"
  local st rc

  [[ -n "$resp" ]] || return 0
  st=$(safe_jq "$status_jq" "$resp")
  [[ -n "$st" && "$st" != "null" ]] && {
    printf '%s' "$st"
    return 0
  }

  rc=$(safe_jq '.returnCode // empty' "$resp")
  if [[ -n "$rc" && "$rc" != "null" ]] && declare -f cb_step_rc_ok >/dev/null 2>&1 && ! cb_step_rc_ok "$rc"; then
    # 화면·재시도 판별용으로 RC 코드만 (JWT·장문 메시지 제외)
    printf 'RC:%s' "$rc"
  fi
  return 0
}

# 폴링 status가 인증 재시도 대상이면 0
_cb_step_poll_status_needs_auth_retry() {
  [[ "${CB_STEP_POLL_TOKEN_RETRY_ON_AUTH:-1}" == "1" ]] || return 1
  [[ -z "${1:-}" ]] && return 0
  _cb_step_poll_is_token_status "$1"
}

# 폴링 전 env·CURL_OPTS·토큰 동기화 ($1=1이면 주기 무시하고 즉시 갱신)
_cb_step_poll_maybe_sync_curl_auth() {
  local force="${1:-0}"
  local now every last

  [[ "${CB_STEP_POLL_TOKEN_SYNC:-1}" == "1" ]] || return 0
  if [[ -n "${AUTH_COOKIE:-}" && -z "${ACCESS_TOKEN:-}" ]]; then
    declare -f cb_reload_env_and_curl_opts >/dev/null 2>&1 && cb_reload_env_and_curl_opts
    return 0
  fi
  now=$(date +%s)
  every="${CB_STEP_POLL_TOKEN_REFRESH_EVERY:-60}"
  last="${_CB_POLL_LAST_TOKEN_SYNC_TS:-0}"
  [[ "$force" != "1" && "$last" -gt 0 && $((now - last)) -lt "$every" ]] && return 0
  if declare -f cb_ensure_token_and_curl_opts >/dev/null 2>&1; then
    TOKEN_QUIET=1 CB_COMMON_QUIET=1 cb_ensure_token_and_curl_opts ensure_valid_token || return 1
  elif declare -f cb_reload_env_and_curl_opts >/dev/null 2>&1; then
    cb_reload_env_and_curl_opts
  else
    return 1
  fi
  _CB_POLL_LAST_TOKEN_SYNC_TS="$now"
  return 0
}

# GET 한 회 폴링 (단계 FAIL 없음, 이미지·볼륨은 timeout 적용)
_cb_step_poll_curl_get() {
  local url="$1" status_jq="$2"
  local resp=""
  local -i _cto="${CB_STATUS_POLL_CONNECT_TIMEOUT_SEC:-15}"
  local -i _mto="${CB_STATUS_POLL_MAX_TIME_SEC:-45}"
  local -a _curl_extra=()

  if [[ "$url" == *"/compute/images/"* || "$url" == *"/block-storage/"* ]]; then
    _curl_extra=(--connect-timeout "$_cto" --max-time "$_mto")
  fi

  export CB_STEP_SERVER_POLL_QUIET=1
  cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" "${_curl_extra[@]}" -X GET "$url" || true
  unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
  [[ -z "$resp" ]] && return 0
  _cb_step_parse_poll_api_status "$resp" "$status_jq"
}

# GET + status 파싱 (인증 실패 시 토큰 갱신 후 재시도)
# status는 _CB_STEP_POLL_STATUS에 저장. $()로 감싸면 토큰 sync가 부모 CURL_OPTS에 반영되지 않음.
_cb_step_fetch_poll_status() {
  local url="$1" status_jq="$2" st=""
  _CB_STEP_POLL_STATUS=""

  _cb_step_poll_maybe_sync_curl_auth 0 || true
  st=$(_cb_step_poll_curl_get "$url" "$status_jq")
  if _cb_step_poll_status_needs_auth_retry "$st"; then
    if _cb_step_poll_maybe_sync_curl_auth 1; then
      st=$(_cb_step_poll_curl_get "$url" "$status_jq")
    fi
  fi
  _cb_step_poll_is_token_status "$st" && st=""
  # 화면용: RC:* 는 리소스 status가 아님 → 진행 줄에서 숨기도록 비움 (재시도는 다음 루프)
  if [[ -n "$st" ]]; then
    local _st_uc
    _st_uc=$(printf '%s' "$st" | tr '[:lower:]' '[:upper:]')
    [[ "$_st_uc" == RC:* ]] && st=""
  fi
  _CB_STEP_POLL_STATUS="$st"
}

# compute/servers/{id} GET + status 파싱 → _CB_STEP_POLL_STATUS
_cb_step_fetch_server_status() {
  local instance_id="$1"
  _CB_STEP_POLL_STATUS=""
  [[ -z "$instance_id" || "$instance_id" == "null" ]] && return 0
  _cb_step_fetch_poll_status "$DOMAIN/compute/servers/$instance_id" \
    '.data.server.status // .data.server.vmState // .data.server.state // .data.status // .data.vmState // .server.status // .status // empty'
}

# compute/images/{id} GET + status 파싱 → _CB_STEP_POLL_STATUS
_cb_step_fetch_image_status() {
  local image_id="$1"
  _CB_STEP_POLL_STATUS=""
  [[ -z "$image_id" || "$image_id" == "null" ]] && return 0
  _cb_step_fetch_poll_status "$DOMAIN/compute/images/$image_id" \
    '.data.image.status // .data.status // empty'
}

# block-storage/volumes/{id} GET 후 status → _CB_STEP_POLL_STATUS (소문자)
# __NOT_FOUND__ 는 리소스 없음. $()로 감싸지 말 것.
_cb_step_fetch_volume_status() {
  local volume_id="$1" resp="" st=""
  local -i _cto="${CB_STATUS_POLL_CONNECT_TIMEOUT_SEC:-15}"
  local -i _mto="${CB_STATUS_POLL_MAX_TIME_SEC:-45}"
  local -i force=0
  _CB_STEP_POLL_STATUS=""

  [[ -z "$volume_id" || "$volume_id" == "null" ]] && return 0

  while true; do
    _cb_step_poll_maybe_sync_curl_auth "$force" || true
    resp=""
    export CB_STEP_SERVER_POLL_QUIET=1
    cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" \
      --connect-timeout "$_cto" --max-time "$_mto" \
      -X GET "$DOMAIN/block-storage/volumes/$volume_id" || true
    unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true

    if _cb_step_response_is_resource_not_found "${SAFE_CURL_HTTP_CODE:-}" "$resp"; then
      _CB_STEP_POLL_STATUS='__NOT_FOUND__'
      return 0
    fi

    st=$(_cb_step_parse_poll_api_status "$resp" '.data.volume.status // empty')
    if (( force == 0 )) && _cb_step_poll_status_needs_auth_retry "$st"; then
      force=1
      continue
    fi
    break
  done

  [[ "$st" == "null" ]] && st=""
  if _cb_step_poll_is_token_status "$st"; then
    st=""
  elif [[ -n "$st" && "$st" != RC:* ]]; then
    st=$(printf '%s' "$st" | tr '[:upper:]' '[:lower:]')
  fi
  _CB_STEP_POLL_STATUS="$st"
}

# GET /load-balancer/loadbalancers/{id} → _CB_STEP_POLL_STATUS (서브셸 $() 금지)
_cb_step_fetch_lb_status() {
  local lb_id="$1"
  _CB_STEP_POLL_STATUS=""
  [[ -z "$lb_id" || "$lb_id" == "null" ]] && return 0
  _cb_step_fetch_poll_status "$DOMAIN/load-balancer/loadbalancers/$lb_id" \
    '.data.loadbalancer.provisioningStatus // .data.loadbalancer.provisioning_status // .data.loadbalancer.status // .data.loadbalancer.operatingStatus // .data.loadbalancer.operating_status // .data.provisioningStatus // .data.status // .loadbalancer.provisioning_status // .loadbalancer.status // empty'
}

# LB status가 ACTIVE/ONLINE 이면 0
_cb_step_lb_status_is_ready() {
  local st
  st=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
  [[ "$st" == "active" || "$st" == "online" ]] && return 0
  return 1
}

# CB_STEP_SERVER_POLL_UI 레거시 값을 CB_STEP_POLL_OUTCOME·INDENT로 매핑
_cb_step_poll_apply_legacy_ui() {
  local ui="${CB_STEP_SERVER_POLL_UI:-standard}"
  case "$ui" in
    full|pass_note|standard)
      : "${CB_STEP_POLL_OUTCOME:=pass}"
      : "${CB_STEP_POLL_INDENT:=0}"
      ;;
    batch)
      : "${CB_STEP_POLL_OUTCOME:=result_line}"
      : "${CB_STEP_POLL_INDENT:=3}"
      ;;
    *)
      : "${CB_STEP_POLL_OUTCOME:=pass}"
      : "${CB_STEP_POLL_INDENT:=0}"
      ;;
  esac
  export CB_STEP_POLL_OUTCOME CB_STEP_POLL_INDENT
}

# 공백·콤마 구분 상태 목록에 status가 포함되면 0
_cb_step_poll_status_in_list() {
  local st="$1" list="${2//,/ }" w
  for w in $list; do
    [[ -n "$w" && "$st" == "$w" ]] && return 0
  done
  return 1
}

# 폴링 헤더 제목 결정 (CB_STEP_SERVER_POLL_TITLE·try_step·want 기본값)
_cb_step_poll_resolve_title() {
  local want="$1"
  local title="${CB_STEP_SERVER_POLL_TITLE:-}"
  if [[ -z "$title" ]]; then
    title="${CB_TRY_STEP_TITLE:-}"
  fi
  if [[ -z "$title" ]]; then
    if [[ "$want" == "ACTIVE" ]]; then
      title="ACTIVE 상태 대기"
    else
      title="ERROR 상태 전이 대기"
    fi
  fi
  printf '%s' "$title"
}

# 폴링 시작 헤더(⏳)와 선택 Name 줄 출력
_cb_step_poll_print_header() {
  local indent="$1" title="$2" max_sec="$3" interval="${4:-}" instance_name="$5"
  local -i lw="${CB_STEP_RESULT_LABEL_WIDTH:-20}"
  if [[ "${CB_STEP_POLL_SHOW_INTERVAL:-}" == "1" && -n "$interval" && "$interval" =~ ^[0-9]+$ ]]; then
    printf '%*s⏳ %s (max %ds, every %ds)\n' "$indent" "" "$title" "$max_sec" "$interval"
  else
    printf '%*s⏳ %s (max %ds)\n' "$indent" "" "$title" "$max_sec"
  fi
  if [[ "${CB_STEP_POLL_SUPPRESS_INSTANCE_NAME:-}" != "1" && -n "$instance_name" ]]; then
    if [[ -n "${CB_STEP_POLL_NAME_INDENT:-}" && "${CB_STEP_POLL_NAME_INDENT}" =~ ^[0-9]+$ ]]; then
      printf '%*s%-*s : %s\n' "${CB_STEP_POLL_NAME_INDENT}" "" "$lw" "Name" "$instance_name"
    else
      printf '%*s   %-*s : %s\n' "$indent" "" "$lw" "Name" "$instance_name"
    fi
  fi
  [[ -t 0 ]] && printf '%*s   [Enter: 대기 중단 → 해당 단계 FAIL]\n' "$indent" ""
}

# 폴링 성공 마무리 — Status 줄·CB_STEP_POLL_OUTCOME별 PASS 처리
_cb_step_poll_finish_ok() {
  local status="$1" want="$2"
  local -i indent="${CB_STEP_POLL_INDENT:-0}"
  local -i lw="${CB_STEP_RESULT_LABEL_WIDTH:-20}"
  local outcome="${CB_STEP_POLL_OUTCOME:-pass}"
  local pass_note="${CB_STEP_SERVER_POLL_PASS_NOTE:-}"

  if [[ "${_CB_POLL_EMITTED_REACHED:-}" != "1" ]]; then
    if [[ "${status:-}" != "ACTIVE" && "${status:-}" != "active" ]]; then
      if [[ "$want" == "ERROR" && "$status" == "ERROR" && "${CB_STEP_POLL_ERROR_OK_KO:-}" == "1" ]]; then
        :
      else
        printf '%*s   %-*s : %s\n' "$indent" "" "$lw" "Status" "${status:-}"
      fi
    fi
  fi
  unset _CB_POLL_EMITTED_REACHED
  case "$outcome" in
    result_line|silent)
      return 0
      ;;
    verify_pass)
      cb_step_emit_verify_result_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" \
        "HTTP" "-" "returnCode" "-" "Status" "${status:-}"
      return 0
      ;;
    pass|*)
      if [[ -n "$pass_note" ]]; then
        cb_step_pass_here "$pass_note"
      else
        cb_step_pass_here
      fi
      return 0
      ;;
  esac
}

# ── 6) 고수준 폴러 ─────────────────────────────────────────────────────────

# Nova 인스턴스 상태 폴링 (ACTIVE·ERROR 등 목표 상태까지 대기)
cb_step_poll_server_until_status() {
  local instance_id="$1"
  local want="${2:-ACTIVE}"
  local instance_name="${3:-}"
  local max_sec="${4:-${TIMEOUT_VM_ACTIVE:-300}}"
  local interval="${5:-$(_cb_poll_interval_sec)}"
  local empty_msg="${6:-인스턴스 ID가 없습니다.}"
  local fail_on_error="${CB_STEP_SERVER_POLL_FAIL_ON_ERROR:-1}"
  local break_on_error="${CB_STEP_SERVER_POLL_BREAK_ON_ERROR:-0}"
  local -i _indent _poll_max_sec _rem i max_attempts
  local status="" elapsed title
  local break_states="${CB_STEP_POLL_BREAK_STATUSES:-}"
  local pass_states="${CB_STEP_POLL_PASS_STATUSES:-ACTIVE}"

  _cb_step_poll_apply_legacy_ui
  _indent="${CB_STEP_POLL_INDENT:-0}"
  export CB_STEP_POLL_INDENT="$_indent"
  title="$(_cb_step_poll_resolve_title "$want")"

  if [[ -z "$instance_id" || "$instance_id" == "null" ]]; then
    cb_step_fail_validate_here \
      "Message" "${empty_msg}" \
      "Action" "앞 단계(생성) 성공 여부를 확인하세요."
    return 1
  fi
  [[ "$interval" -gt 0 ]] || interval=5
  max_attempts=$(( (max_sec + interval - 1) / interval ))
  _poll_max_sec=$((max_attempts * interval))

  _cb_step_poll_print_header "$_indent" "$title" "$max_sec" "$interval" "$instance_name"

  cb_step_poll_progress_init "$max_sec"
  for ((i = 1; i <= max_attempts; i++)); do
    cb_step_poll_sleep_or_skip "$interval" || return 1
    _cb_step_fetch_server_status "$instance_id"
    status="${_CB_STEP_POLL_STATUS:-}"
    export CB_STEP_SERVER_POLL_LAST_STATUS="${status:-}"
    elapsed=$((i * interval))
    _rem=$((_poll_max_sec - elapsed))
    (( _rem < 0 )) && _rem=0

    if [[ -n "$break_states" ]] && _cb_step_poll_status_in_list "$status" "$break_states"; then
      if _cb_step_poll_status_in_list "$status" "$pass_states"; then
        _cb_step_emit_poll_target_reached "$status" "$elapsed"
        _cb_step_poll_maybe_sync_curl_auth 1 || true
      fi
      break
    fi
    if [[ "$want" == "ACTIVE" && ( "$status" == "ACTIVE" || "$status" == "active" ) ]]; then
      _cb_step_emit_poll_target_reached "ACTIVE" "$elapsed"
      _cb_step_poll_maybe_sync_curl_auth 1 || true
      break
    fi
    cb_step_poll_progress_maybe_emit "$_rem" "${status:-}" "$elapsed"

    if [[ "$want" == "ACTIVE" ]]; then
      if [[ "$fail_on_error" == "1" && "$status" == "ERROR" ]]; then
        cb_step_fail_validate_here \
          "Message" "인스턴스 생성 중 오류 발생 — ERROR 상태" \
          "Note" "Status: ERROR" \
          "Action" "인스턴스 생성 로그 및 Nova 상태를 확인하세요."
        return 1
      fi
      [[ "$break_on_error" == "1" && "$status" == "ERROR" ]] && break
    else
      if [[ "$status" == "$want" ]]; then
        _cb_step_poll_maybe_sync_curl_auth 1 || true
        break
      fi
    fi
  done

  if [[ -n "$break_states" ]]; then
    if _cb_step_poll_status_in_list "$status" "$pass_states"; then
      _cb_step_poll_finish_ok "$status" "$want"
      return 0
    fi
    if [[ "$status" == "ERROR" ]]; then
      cb_step_fail_validate_here \
        "Message" "인스턴스 생성 중 오류 발생 — ERROR 상태" \
        "Note" "Status: ERROR" \
        "Action" "인스턴스 생성/resize 로그 및 Nova 상태를 확인하세요."
      return 1
    fi
    if [[ -z "${status:-}" ]]; then
      cb_step_fail_validate_here \
        "Message" "인스턴스 상태 확인 — 시간 초과 (status 미수신)" \
        "Note" "Last status: (empty) | Timeout: ${max_sec}s" \
        "Action" "인스턴스 ID 및 API 연결 상태를 확인하세요."
    else
      cb_step_fail_validate_here \
        "Message" "인스턴스 상태 비정상 — 시간 초과" \
        "Note" "Last status: ${status:-?} | Timeout: ${max_sec}s" \
        "Action" "인스턴스 상태 및 이전 단계 로그를 확인하세요."
    fi
    return 1
  fi

  if [[ "$want" == "ACTIVE" ]]; then
    if [[ "$status" == "ACTIVE" || "$status" == "active" ]]; then
      _cb_step_poll_finish_ok "$status" "$want"
      return 0
    fi
    if [[ "$break_on_error" == "1" && "$status" == "ERROR" ]]; then
      cb_step_fail_reason_here "ACTIVE 상태 도달 실패" \
        "Message" "인스턴스가 ERROR 상태입니다." \
        "Note" "Last status: ERROR" \
        "Action" "인스턴스 생성/resize 로그를 확인하세요."
      return 1
    fi
    if [[ -n "${CB_STEP_SERVER_POLL_FAIL_MSG:-}" ]]; then
      cb_step_fail_validate_here \
        "Message" "${CB_STEP_SERVER_POLL_FAIL_MSG}" \
        "Note" "Last status: ${status:-?}" \
        "Action" "인스턴스 상태 및 이전 단계 로그를 확인하세요."
    else
      cb_step_fail_validate_here \
        "Message" "인스턴스 ACTIVE 확인 — 시간 초과" \
        "Note" "Last status: ${status:-?} | Timeout: ${max_sec}s" \
        "Action" "인스턴스 상태 및 이전 단계 로그를 확인하세요."
    fi
    return 1
  fi

  if [[ "$status" == "$want" ]]; then
    _cb_step_poll_finish_ok "$status" "$want"
    return 0
  fi
  cb_step_fail_validate_here \
    "Message" "목표 상태(${want}) 미도달 — 시간 초과" \
    "Note" "Last status: ${status:-?} | Timeout: ${max_sec}s" \
    "Action" "인스턴스 상태 및 이전 단계 로그를 확인하세요."
  return 1
}

# 인스턴스 ACTIVE까지 폴링 후 PASS (create 공통)
# $1=id $2=name $3=empty_label $4=poll title(옵션) $5=max_sec(옵션)
# $6=1 이면 Status/Name/ID 확인 결과 KV 후 PASS (cinder/swift형)
cb_confirm_server_active() {
  local id="$1"
  local name="${2:-}"
  local empty_label="${3:-인스턴스 ID}"
  local title="${4:-}"
  local max_sec="${5:-${TIMEOUT_VM_ACTIVE:-300}}"
  local emit_result_kv="${6:-0}"
  local interval="$(_cb_poll_interval_sec)"
  local rc

  if [[ -n "$title" ]]; then
    export CB_STEP_SERVER_POLL_TITLE="$title"
  fi
  # 직전 poll(예: resize VERIFY) env가 남지 않도록 ACTIVE confirm용으로 고정
  if [[ "$emit_result_kv" == "1" ]]; then
    export CB_STEP_POLL_OUTCOME=silent
  else
    export CB_STEP_POLL_OUTCOME=pass
  fi
  export CB_STEP_POLL_INDENT=0
  export CB_STEP_POLL_PROGRESS_INDENT=7
  export CB_STEP_SERVER_POLL_FAIL_ON_ERROR=1
  export CB_STEP_POLL_PASS_STATUSES=ACTIVE
  unset CB_STEP_POLL_BREAK_STATUSES 2>/dev/null || true
  unset CB_STEP_SERVER_POLL_BREAK_ON_ERROR 2>/dev/null || true

  cb_step_poll_server_until_status \
    "$id" ACTIVE "$name" "$max_sec" "$interval" "${empty_label} 없음"
  rc=$?
  unset CB_STEP_SERVER_POLL_TITLE CB_STEP_POLL_OUTCOME CB_STEP_POLL_INDENT \
        CB_STEP_POLL_PROGRESS_INDENT CB_STEP_SERVER_POLL_FAIL_ON_ERROR CB_STEP_POLL_PASS_STATUSES

  if [[ "$rc" -eq 0 && "$emit_result_kv" == "1" ]]; then
    cb_step_emit_kv_block_then_pass "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "📄 확인 결과" 10 \
      "Status" "ACTIVE" \
      "Name" "${name:-?}" \
      "ID" "${id:-?}"
  fi
  return "$rc"
}

# Cinder 볼륨 status 폴링 (0=도달, 1=실패, 3=리소스 없음)
# 선택 5번째 인자 volume_name 이 있으면 Name 줄을 출력, 없으면 ID
cb_step_poll_volume_until_status() {
  local volume_id="$1"
  local want="${2:-available}"
  local -i max_sec="${3:-${TIMEOUT_VOLUME_ACTIVE:-600}}"
  local -i interval="${4:-$(_cb_poll_interval_sec)}"
  local volume_name="${5:-}"
  local -i max_attempts elapsed=0 _rem _i
  local status="" want_lower title
  local -i lw="${CB_STEP_RESULT_LABEL_WIDTH:-20}"

  [[ -z "$volume_id" || "$volume_id" == "null" ]] && return 1
  want_lower=$(echo "$want" | tr '[:upper:]' '[:lower:]')
  [[ "$interval" -gt 0 ]] || interval=5
  max_attempts=$(( (max_sec + interval - 1) / interval ))

  # 없으면 대기 헤더 없이 즉시 종료
  _cb_step_fetch_volume_status "$volume_id"
  if [[ "${_CB_STEP_POLL_STATUS:-}" == "__NOT_FOUND__" ]]; then
    return 3
  fi

  title="${CB_STEP_VOLUME_POLL_TITLE:-볼륨 ${want_lower} 대기}"
  # 직전 단계에서 CB_STEP_POLL_INDENT=0 만 남은 경우 · 정렬이 깨지지 않도록 고정
  export CB_STEP_POLL_PROGRESS_INDENT=7
  if [[ -n "$volume_name" && "$volume_name" != "null" ]]; then
    _cb_step_poll_print_header 0 "$title" "$max_sec" "$interval" "$volume_name"
  else
    printf '⏳ %s (max %ds)\n' "$title" "$max_sec"
    printf '   %-*s : %s\n' "$lw" "ID" "$volume_id"
    [[ -t 0 ]] && printf '   [Enter: 대기 중단 → 해당 단계 FAIL]\n'
  fi

  cb_step_poll_progress_init "$max_sec"
  for (( _i = 1; _i <= max_attempts; _i++ )); do
    _cb_step_fetch_volume_status "$volume_id"
    status="${_CB_STEP_POLL_STATUS:-}"
    if [[ "$status" == "__NOT_FOUND__" ]]; then
      unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
      echo ""
      return 3
    fi
    [[ -z "$status" ]] && status="?"

    if [[ "$status" == "$want_lower" ]]; then
      _cb_step_emit_poll_target_reached "$want_lower" "$elapsed"
      _cb_step_poll_maybe_sync_curl_auth 1 || true
      unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
      echo ""
      return 0
    fi
    if [[ "$status" == "error" || "$status" == "error_deleting" ]]; then
      export CB_STEP_LAST_VOLUME_POLL_STATUS="$status"
      unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
      echo ""
      return 1
    fi

    _rem=$((max_sec - elapsed))
    (( _rem < 0 )) && _rem=0
    cb_step_poll_progress_maybe_emit "$_rem" "$status" "$elapsed"

    if (( _i < max_attempts )); then
      cb_step_poll_sleep_or_skip "$interval" || return 1
      elapsed=$((elapsed + interval))
    fi
  done

  export CB_STEP_LAST_VOLUME_POLL_STATUS="${status:-?}"
  unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
  echo ""
  return 1
}

# 삭제 전 볼륨 AVAILABLE 대기 (404 시 SKIP 및 ids 정리)
# $1=volume_id $2=ids_marker $3=표시용 Name(없으면 ID) $4..=404 시 제거할 id 변수명
cb_step_wait_volume_for_delete() {
  local vid="$1" ids_marker="${2:-}" volume_name="${3:-}"
  shift 3
  local -a id_vars=("$@") rc

  export CB_STEP_VOLUME_POLL_TITLE="볼륨 AVAILABLE 상태 대기"
  cb_step_poll_volume_until_status "$vid" "available" \
    "${TIMEOUT_VOLUME_ACTIVE:-600}" "$(_cb_poll_interval_sec)" "$volume_name"
  rc=$?
  unset CB_STEP_VOLUME_POLL_TITLE 2>/dev/null || true

  [[ $rc -eq 0 ]] && return 0
  if [[ $rc -eq 3 ]]; then
    if [[ -n "$volume_name" && "$volume_name" != "null" ]]; then
      cb_step_skip_resource_not_found_here "Name: $volume_name"
    else
      cb_step_skip_resource_not_found_here "Volume ID: $vid"
    fi
    [[ -n "$ids_marker" && ${#id_vars[@]} -gt 0 && -n "${IDS_FILE:-}" ]] && \
      cb_ids_remove_from_latest_section "$IDS_FILE" "$ids_marker" "${id_vars[@]}"
    return 0
  fi
  if [[ "${CB_STEP_LAST_VOLUME_POLL_STATUS:-}" == error || "${CB_STEP_LAST_VOLUME_POLL_STATUS:-}" == error_deleting ]]; then
    cb_step_fail_reason_here "볼륨 ERROR 상태로 삭제할 수 없습니다."
  else
    cb_step_fail_reason_here \
      "볼륨이 AVAILABLE 상태가 되지 않아 삭제할 수 없습니다. (최종: ${CB_STEP_LAST_VOLUME_POLL_STATUS:-?})"
  fi
  return 1
}

# 단건 LB ACTIVE/ONLINE 대기
# $1=lb_id $2=stage_label $3=visible(0|1) $4=max_sec(optional)
cb_step_poll_lb_until_ready() {
  local lb_id="$1" stage_label="${2:-로드밸런서 ACTIVE}" visible="${3:-0}"
  local max_sec="${4:-${TIMEOUT_LB_ACTIVE:-300}}"
  local attempts interval i elapsed=0 st st_lower poll_ui=0

  [[ -z "$lb_id" || "$lb_id" == "null" ]] && {
    cb_step_fail_validate_here "${stage_label} — LB ID 없음"
    return 1
  }

  interval="$(_cb_poll_interval_sec)"
  attempts="$(_cb_timeout_to_poll_attempts "$max_sec" "$interval")"

  _cb_step_fetch_lb_status "$lb_id"
  st="${_CB_STEP_POLL_STATUS:-}"
  if _cb_step_lb_status_is_ready "$st"; then
    _cb_step_poll_maybe_sync_curl_auth 1 || true
    return 0
  fi
  st_lower=$(printf '%s' "$st" | tr '[:upper:]' '[:lower:]')
  if [[ "$st_lower" == "error" ]]; then
    cb_step_fail_validate_here "${stage_label} ERROR 상태" "Status: $st"
    return 1
  fi

  if [[ "$visible" == "1" ]]; then
    _cb_step_poll_print_header 0 "$stage_label" "$max_sec" "$interval" ""
    cb_step_poll_progress_init "$max_sec"
    poll_ui=1
  fi

  for ((i = 1; i <= attempts; i++)); do
    cb_step_poll_sleep_or_skip "$interval" || return 1
    elapsed=$((i * interval))
    _cb_step_fetch_lb_status "$lb_id"
    st="${_CB_STEP_POLL_STATUS:-}"
    [[ "$visible" == "1" ]] && \
      cb_step_poll_progress_maybe_emit "$((max_sec - elapsed))" "${st:-}" "$elapsed"
    if _cb_step_lb_status_is_ready "$st"; then
      [[ "$visible" == "1" ]] && _cb_step_emit_poll_target_reached "ACTIVE" "$elapsed"
      [[ "$poll_ui" -eq 1 ]] && echo ""
      _cb_step_poll_maybe_sync_curl_auth 1 || true
      return 0
    fi
    st_lower=$(printf '%s' "$st" | tr '[:upper:]' '[:lower:]')
    if [[ "$st_lower" == "error" ]]; then
      if [[ "$poll_ui" -eq 1 ]]; then
        echo ""
        CB_STEP_ERROR_SUPPRESS_LEADING_BLANK=1
      fi
      cb_step_fail_validate_here "${stage_label} ERROR 상태" "Status: $st"
      return 1
    fi
  done

  if [[ "$poll_ui" -eq 1 ]]; then
    echo ""
    CB_STEP_ERROR_SUPPRESS_LEADING_BLANK=1
  fi
  cb_step_fail_validate_here "${stage_label} ACTIVE 대기 시간 초과" "Last status: ${st:-TIMEOUT}"
  return 1
}

# 단건 GET 폴링 — 404/not-found 까지 대기 (삭제 확인)
# 진행 줄은 생성 폴링과 동일 들여쓰기·포맷: "Ns elapsed · waiting"
# (Name/API status/✔ not found 는 삭제 결과·확인 결과와 중복·혼동을 피하기 위해 생략)
# $1=get_url $2=max_sec $3=resource_title $4=name(미사용·호환) $5=fail_hint(선택)
_cb_step_poll_delete_by_id_absent() {
  local get_url="${1:?}"
  local max_sec="${2:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-30}}"
  local resource_title="${3:-리소스}"
  local name="${4:-}"
  local fail_hint="${5:-${CB_DELETE_VERIFY_FAIL_HINT:-삭제 반영이 지연될 수 있습니다. 포털에서 리소스 상태를 확인하세요.}}"
  local interval max_attempts i elapsed=0 _rem resp http st vid
  # name: 호출 시그니처 호환용(삭제 결과에 이미 표시)

  [[ "$max_sec" =~ ^[0-9]+$ ]] || max_sec=30
  interval="$(_cb_poll_interval_sec)"
  [[ "$interval" -gt 0 ]] || interval=5
  max_attempts="$(_cb_timeout_to_poll_attempts "$max_sec" "$interval")"

  export CB_STEP_POLL_PROGRESS_INDENT=7
  _cb_step_poll_print_header 0 "${resource_title} 삭제 확인" "$max_sec" "$interval" ""

  cb_step_poll_progress_init "$max_sec"
  for ((i = 1; i <= max_attempts; i++)); do
    resp=""
    _cb_step_poll_maybe_sync_curl_auth 0 || true
    export CB_STEP_SERVER_POLL_QUIET=1
    cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" \
      --connect-timeout "${CB_STATUS_POLL_CONNECT_TIMEOUT_SEC:-15}" \
      --max-time "${CB_STATUS_POLL_MAX_TIME_SEC:-45}" \
      -X GET "$get_url" || true
    unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
    http="${SAFE_CURL_HTTP_CODE:-?}"

    if _cb_step_response_is_resource_not_found "$http" "$resp"; then
      unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
      echo ""
      return 0
    fi

    # 볼륨 등: 2xx 인데 id 없으면 소멸로 간주
    if [[ "${CB_DELETE_ABSENT_IF_NO_ID:-}" == "1" ]]; then
      vid=$(safe_jq '.data.volume.id // .data.snapshot.id // .data.id // .id // empty' "$resp")
      if [[ -z "$vid" || "$vid" == "null" ]]; then
        unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
        echo ""
        return 0
      fi
    fi

    st=$(safe_jq \
      '.data.volume.status // .data.server.status // .data.image.status // .data.snapshot.status // .data.status // .status // empty' \
      "$resp")
    [[ -z "$st" || "$st" == "null" ]] && st="still exists"

    _rem=$((max_sec - elapsed))
    ((_rem < 0)) && _rem=0
    # API status 대신 waiting — 생성 폴링과 같은 emit/들여쓰기
    cb_step_poll_progress_maybe_emit "$_rem" "waiting" "$elapsed"

    if ((i < max_attempts)); then
      sleep "$interval"
      elapsed=$((elapsed + interval))
    fi
  done

  unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
  cb_step_fail_validate_here \
    "Message" "DELETE는 성공했지만 ${max_sec}초 내 단건 조회에서 제거되지 않았습니다." \
    "Hint" "$fail_hint" \
    "Note" "Last status: ${st:-?} | URL: ${get_url}"
  return 1
}

# sleep 대기 또는 터미널에서 Enter로 대기 건너뜀
cb_sleep_or_skip() {
  local seconds="${1:-5}"
  if [[ -t 0 ]]; then
    if read -t "$seconds" -r; then
      echo " ⏭️ [사용자 대기 건너뜀]"
      return 1
    fi
  else
    sleep "$seconds"
  fi
  return 0
}

# CSV(또는 공백) 상태 목록에 status가 포함되면 0
cb_status_matches() {
  _cb_step_poll_status_in_list "$1" "$2"
}

# 폴링 대기 중 Enter 감지 시 대기 중단 → 표준 FAIL 줄 출력 후 return 1
# 사용: cb_step_poll_sleep_or_skip "$interval" || return 1
cb_step_poll_sleep_or_skip() {
  local seconds="${1:-5}"
  if [[ -t 0 ]]; then
    if read -t "$seconds" -r; then
      export CB_STEP_LAST_FAIL_NOTE="사용자가 대기를 중단 (Enter)"
      echo ""
      echo "❌ FAIL | $(_cb_step_status_line_suffix "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:-}")"
      return 1
    fi
  else
    sleep "$seconds"
  fi
  return 0
}

# 범용 상태-도달 폴러 (이미지/스냅샷/백업 등 GET→status→want 형태 공통화)
# 반환: 0=want 도달 / 1=error-list 매칭 / 2=타임아웃 / 130=사용자 Enter 중단(FAIL 이미 출력)
# 마지막 상태는 CB_STEP_POLL_LAST_STATUS 로 export
# 사용: cb_step_poll_resource --fetch _cb_step_fetch_image_status --id "$id" \
#         --want active --reached-label ACTIVE --error-list "error killed deleted" --name "$name"
cb_step_poll_resource() {
  local fetch="" id="" want="" reached="" errors="" name="" title=""
  local -i max_sec=600 interval=0
  while (($#)); do
    case "$1" in
      --fetch) fetch="$2"; shift 2 ;;
      --id) id="$2"; shift 2 ;;
      --want) want="$2"; shift 2 ;;
      --reached-label) reached="$2"; shift 2 ;;
      --error-list) errors="$2"; shift 2 ;;
      --name) name="$2"; shift 2 ;;
      --title) title="$2"; shift 2 ;;
      --max) max_sec="$2"; shift 2 ;;
      --interval) interval="$2"; shift 2 ;;
      *) shift ;;
    esac
  done

  local -i lw="${CB_STEP_RESULT_LABEL_WIDTH:-20}"
  local -i attempts i elapsed=0 rem
  local status="" status_lc="" want_lc
  want_lc=$(printf '%s' "$want" | tr '[:upper:]' '[:lower:]')
  ((interval > 0)) || interval="$(_cb_poll_interval_sec)"
  attempts="$(_cb_timeout_to_poll_attempts "$max_sec" "$interval")"

  export CB_STEP_POLL_PROGRESS_INDENT=7
  if [[ -n "$name" && "$name" != "null" ]]; then
    _cb_step_poll_print_header 0 "${title:-${want} 대기}" "$max_sec" "$interval" "$name"
  else
    printf '⏳ %s (max %ds)\n' "${title:-${want} 대기}" "$max_sec"
    printf '   %-*s : %s\n' "$lw" "ID" "$id"
    [[ -t 0 ]] && printf '   [Enter: 대기 중단 → 해당 단계 FAIL]\n'
  fi

  cb_step_poll_progress_init "$max_sec"
  for ((i = 1; i <= attempts; i++)); do
    cb_step_poll_sleep_or_skip "$interval" || {
      unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
      return 130
    }
    elapsed=$((i * interval))
    rem=$((max_sec - elapsed)); ((rem < 0)) && rem=0
    "$fetch" "$id"
    status="${_CB_STEP_POLL_STATUS:-}"
    status_lc=$(printf '%s' "$status" | tr '[:upper:]' '[:lower:]')
    export CB_STEP_POLL_LAST_STATUS="$status_lc"
    # 토큰/API 오류로 status가 비면 진행 줄에 노이즈로 찍지 않음
    [[ -n "$status_lc" ]] && cb_step_poll_progress_maybe_emit "$rem" "$status_lc" "$elapsed"

    if [[ "$status_lc" == "$want_lc" ]]; then
      _cb_step_emit_poll_target_reached "${reached:-$want}" "$elapsed"
      _cb_step_poll_maybe_sync_curl_auth 1 || true
      unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
      return 0
    fi
    if [[ -n "$errors" ]] && _cb_step_poll_status_in_list "$status_lc" "$errors"; then
      unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
      return 1
    fi
  done

  unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
  return 2
}

# ID CSV 병렬 settled 폴링 (CB_WAIT_SUCCESS_COUNT 등 결과 export)
cb_wait_resources_settled() {
  local label="$1"
  local ids_csv="$2"
  local url_template="$3"
  local jq_filter="$4"
  local success_statuses="$5"
  local failure_statuses="$6"
  local timeout="${7:-${TIMEOUT_DEFAULT:-300}}"
  local interval="${8:-5}"
  local attempts=$((timeout / interval))
  local ids=()
  local settled=()
  local statuses=()
  local i k id url resp status all_settled

  CB_WAIT_SUCCESS_COUNT=0
  CB_WAIT_FAILURE_COUNT=0
  CB_WAIT_FINAL_STATUSES=""

  [[ "$attempts" -lt 1 ]] && attempts=1
  IFS=',' read -r -a ids <<< "$ids_csv"
  [[ ${#ids[@]} -eq 0 || -z "${ids[0]}" ]] && return 1

  for ((k=0; k<${#ids[@]}; k++)); do
    settled[$k]=0
    statuses[$k]=""
  done

  if [[ -t 0 ]]; then
    echo "⏳ $label 상태 대기 중 (최대 ${timeout}초)... [Skip: Enter]"
  else
    echo "⏳ $label 상태 대기 중 (최대 ${timeout}초)..."
  fi
  for i in $(seq 1 "$attempts"); do
    _cb_step_poll_maybe_sync_curl_auth 0 || true
    all_settled=1
    for ((k=0; k<${#ids[@]}; k++)); do
      [[ "${settled[$k]}" == "1" ]] && continue
      id="${ids[$k]}"
      url=$(printf "$url_template" "$id")
      resp=$(curl "${CURL_OPTS[@]}" -s -X GET "$url" 2>/dev/null)
      status=$(echo "$resp" | $JQ_CMD -r "$jq_filter // empty" 2>/dev/null || echo "")
      statuses[$k]="$status"
      if cb_status_matches "$status" "$success_statuses"; then
        settled[$k]=1
      elif cb_status_matches "$status" "$failure_statuses"; then
        settled[$k]=1
      else
        all_settled=0
      fi
    done
    [[ "$all_settled" -eq 1 ]] && break
    if ! cb_sleep_or_skip "$interval"; then
      break
    fi
  done
  echo ""
  _cb_step_poll_maybe_sync_curl_auth 1 || true

  for ((k=0; k<${#ids[@]}; k++)); do
    id="${ids[$k]}"
    status="${statuses[$k]}"
    CB_WAIT_FINAL_STATUSES="${CB_WAIT_FINAL_STATUSES}${id}:${status};"
    if cb_status_matches "$status" "$success_statuses"; then
      CB_WAIT_SUCCESS_COUNT=$((CB_WAIT_SUCCESS_COUNT + 1))
    elif cb_status_matches "$status" "$failure_statuses"; then
      CB_WAIT_FAILURE_COUNT=$((CB_WAIT_FAILURE_COUNT + 1))
    fi
  done
}

# ── 7) 삭제 배치 헬퍼 ──────────────────────────────────────────────────────

# "HTTP: 200" 형태 인자·CB_DELETE_RESOURCE_LINE_FN → _CB_DELETE_RESULT_PAIRS
_cb_delete_collect_result_pairs() {
  _CB_DELETE_RESULT_PAIRS=()
  local line k v
  for line in "$@"; do
    [[ -z "$line" ]] && continue
    if [[ "$line" == *:* ]]; then
      k="${line%%:*}"
      v="${line#*:}"
      k=$(printf '%s' "$k" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
      v=$(printf '%s' "$v" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
      [[ -n "$k" ]] && _CB_DELETE_RESULT_PAIRS+=("$k" "$v")
    else
      _CB_DELETE_RESULT_PAIRS+=("비고" "$line")
    fi
  done
  if [[ "$(type -t CB_DELETE_RESOURCE_LINE_FN 2>/dev/null)" == function ]]; then
    CB_DELETE_RESOURCE_LINE_FN
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  fi
}

# 삭제 결과 KV만 출력 (PASS 없음). HTTP/RC는 _CB_DELETE_LAST_* 또는 인자.
_cb_delete_emit_delete_result_kv() {
  local -i _w="${CB_STEP_DELETE_LABEL_WIDTH:-${CB_STEP_RESULT_LABEL_WIDTH:-20}}"
  local http="${_CB_DELETE_LAST_HTTP:-?}" rc="${_CB_DELETE_LAST_RC:-200}"
  local -a pairs=("HTTP" "$http" "returnCode" "$rc")

  if [[ "$(type -t CB_DELETE_RESOURCE_LINE_FN 2>/dev/null)" == function ]]; then
    _CB_DELETE_RESULT_PAIRS=()
    CB_DELETE_RESOURCE_LINE_FN
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    pairs+=("${_CB_DELETE_RESULT_PAIRS[@]}")
  elif ((${#_CB_DELETE_RESULT_PAIRS[@]} > 0)); then
    pairs+=("${_CB_DELETE_RESULT_PAIRS[@]}")
  fi
  while (($# >= 2)); do
    pairs+=("$1" "$2")
    shift 2
  done

  CB_STEP_KV_NO_TRAILING_BLANK=1
  _cb_step_emit_kv_block "${CB_STEP_DELETE_RESULT_BLOCK_TITLE:-📄 삭제 결과}" "$_w" "${pairs[@]}"
  unset CB_STEP_KV_NO_TRAILING_BLANK 2>/dev/null || true
  echo ""
}

# 단건 GET absent 확인 후 확인 결과 + PASS
# 404는 이 단계에서 삭제 성공의 근거이므로 의미를 함께 표시 (returnCode 미표시)
_cb_delete_emit_verify_pass() {
  local result_msg="${1:-리소스 제거 확인됨}"
  local tc="${2:-${CB_TRY_STEP_TC_ID:--}}"
  local title="${3:-${CB_TRY_STEP_TITLE:--}}"
  local http="${SAFE_CURL_HTTP_CODE:-?}" http_disp

  case "$http" in
    404) http_disp="404 (Not Found — 삭제 확인, 정상)" ;;
    2*)  http_disp="$http (응답에 대상 리소스 없음)" ;;
    *)   http_disp="$http" ;;
  esac

  cb_step_emit_verify_result_pass "$tc" "$title" \
    "HTTP" "$http_disp" "Result" "$result_msg"
}

# 삭제 결과 KV 출력·비동기 대기 (CB_DELETE_RESOURCE_LINE_FN 연동)
_cb_delete_invoke_resource_line_then_pass_and_wait() {
  local tc="${CB_TRY_STEP_TC_ID:--}"
  local title="${CB_TRY_STEP_TITLE:--}"
  _cb_delete_collect_result_pairs "$@"
  cb_step_emit_delete_result_pass "$tc" "$title" "${_CB_DELETE_RESULT_PAIRS[@]}"
  local _wait="${CB_DELETE_ASYNC_WAIT_SEC:-3}"
  [[ "${title:-}" == *"스냅샷"* ]] && _wait="${CB_DELETE_ASYNC_WAIT_SEC:-8}"
  cb_step_wait_async_done "$_wait"
}

# DELETE 성공 마무리 — CB_DELETE_DEFER_PASS=1 이면 PASS 없이 HTTP/RC만 저장
_cb_delete_finish_success() {
  local http="$1" rc="$2"
  shift 2
  if [[ "${CB_DELETE_DEFER_PASS:-}" == "1" ]]; then
    _CB_DELETE_LAST_HTTP="$http"
    _CB_DELETE_LAST_RC="$rc"
    export _CB_DELETE_LAST_HTTP _CB_DELETE_LAST_RC
    return 0
  fi
  _cb_delete_invoke_resource_line_then_pass_and_wait "HTTP: $http" "returnCode: $rc" "$@"
}

# CB_DELETE_TREAT_NOT_FOUND_AS_SKIP 플래그를 이전 값으로 복원
_cb_delete_restore_not_found_flag() {
  local _nf_prev="$1"
  [[ -n "$_nf_prev" ]] && export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP="$_nf_prev" || unset CB_DELETE_TREAT_NOT_FOUND_AS_SKIP
}

# DELETE/PUT+JSON 공통 처리 — 성공 시 PASS, not-found 시 SKIP
_cb_delete_http_ok() {
  local method="$1" url="$2" data="$3"
  shift 3
  local -a pass_extra=()
  local -a curl_opts=("${CURL_OPTS[@]}")
  local resp http code succ failc rc msg
  local _nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"

  if [[ "$method" == "DELETE" && $# -gt 0 ]]; then
    curl_opts=("$@")
  elif [[ "$method" == "PUT" ]]; then
    pass_extra=("$@")
  fi

  export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP=1

  if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${curl_opts[@]}" -X "$method" "$url" -d "$data"; then
    if _cb_delete_skip_if_resource_not_found "${SAFE_CURL_HTTP_CODE:-?}" "$resp"; then
      _cb_delete_restore_not_found_flag "$_nf_prev"
      return 0
    fi
    _cb_step_http_curl_non2xx_fail "${SAFE_CURL_HTTP_CODE:-?}" "$resp"
    _cb_delete_restore_not_found_flag "$_nf_prev"
    return 1
  fi

  http="${SAFE_CURL_HTTP_CODE:-?}"

  if [[ "$http" == "204" && -z "$resp" ]]; then
    _cb_delete_restore_not_found_flag "$_nf_prev"
    _cb_delete_finish_success "$http" "204" "${pass_extra[@]}"
    return 0
  fi

  if _cb_step_response_is_resource_not_found "$http" "$resp"; then
    if _cb_delete_skip_if_resource_not_found "$http" "$resp"; then
      _cb_delete_restore_not_found_flag "$_nf_prev"
      return 0
    fi
  fi

  if _cb_step_fail_from_batch_body_if_any "$http" "$resp"; then
    _cb_delete_restore_not_found_flag "$_nf_prev"
    return 1
  fi

  if [[ "$method" == "PUT" ]]; then
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    if cb_step_rc_ok "$rc"; then
      _cb_delete_restore_not_found_flag "$_nf_prev"
      _cb_delete_finish_success "$http" "${rc:-200}" "${pass_extra[@]}"
      return 0
    fi
    msg=$(_cb_step_batch_message "$resp")
    [[ -z "$msg" ]] && msg="—"
    cb_step_fail_return_code_here "$http" "${rc:-?}" "$msg"
    _cb_delete_restore_not_found_flag "$_nf_prev"
    return 1
  fi

  code=$(safe_jq '.returnCode // .status // empty' "$resp")
  succ=$(safe_jq '.data.successCount // -1' "$resp")
  failc=$(safe_jq '.data.failedCount // -1' "$resp")

  if (( succ >= 1 && failc == 0 )); then
    _cb_delete_restore_not_found_flag "$_nf_prev"
    _cb_delete_finish_success "$http" "${code:-200}"
    return 0
  fi
  if [[ "$succ" -eq -1 && "$failc" -eq -1 ]] && cb_step_rc_ok "$code"; then
    _cb_delete_restore_not_found_flag "$_nf_prev"
    _cb_delete_finish_success "$http" "$code"
    return 0
  fi
  if (( succ == 0 && failc == 0 )); then
    cb_step_fail_reason_here "삭제 대상이 없거나 삭제 결과가 없습니다." \
      "HTTP: $http" "returnCode: ${code:-?}" "successCount: $succ" "failedCount: $failc"
    _cb_delete_restore_not_found_flag "$_nf_prev"
    return 1
  fi

  cb_step_fail_reason_here "응답에서 삭제 결과를 판별할 수 없습니다 (실제 삭제 여부 확인 필요)." \
    "HTTP: $http" "returnCode: ${code:-?}" "successCount: $succ" "failedCount: $failc"
  _cb_delete_restore_not_found_flag "$_nf_prev"
  return 1
}

# DELETE+JSON 배치 삭제 ($3~=curl 옵션, 생략 시 CURL_OPTS)
_cb_delete_batch_delete() {
  _cb_delete_http_ok DELETE "$1" "$2" "${@:3}"
}

# DELETE+JSON — PASS/async wait 없이 성공 시 _CB_DELETE_LAST_HTTP·RC만 설정
_cb_delete_batch_delete_no_pass() {
  local _prev="${CB_DELETE_DEFER_PASS:-}"
  export CB_DELETE_DEFER_PASS=1
  _cb_delete_http_ok DELETE "$1" "$2" "${@:3}"
  local rc=$?
  [[ -n "$_prev" ]] && export CB_DELETE_DEFER_PASS="$_prev" || unset CB_DELETE_DEFER_PASS
  return "$rc"
}

# PUT+JSON 요청 — returnCode 성공 시 삭제 결과 PASS ($3~=추가 KV)
_cb_delete_put_ok() {
  _cb_delete_http_ok PUT "$1" "$2" "${@:3}"
}

# 배치 DELETE(no PASS) → 삭제 결과 KV → 단건 GET absent → 확인 PASS
# $1=delete_url $2=delete_json $3=get_url $4=max_sec $5=name
# 선행: CB_DELETE_RESOURCE_LINE_FN (선택). SKIP 시에도 return 0.
_cb_delete_batch_and_verify_by_id() {
  local del_url="${1:?}" del_data="${2:?}" get_url="${3:?}"
  local max_sec="${4:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-30}}"
  local name="${5:-}"
  local resource_title verify_msg

  resource_title="${CB_TRY_STEP_TITLE:-리소스}"
  resource_title="${resource_title%" 삭제"}"
  verify_msg="${CB_DELETE_VERIFY_RESULT_MSG:-리소스 제거 확인됨}"

  if ! _cb_delete_batch_delete_no_pass "$del_url" "$del_data"; then
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 1
  fi
  if [[ "${CB_TRY_STEP_IS_SKIP:-}" == "1" ]]; then
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi

  _cb_delete_emit_delete_result_kv

  if ! _cb_step_poll_delete_by_id_absent "$get_url" "$max_sec" "$resource_title" "$name"; then
    return 1
  fi
  _cb_delete_emit_verify_pass "$verify_msg"
  return 0
}
