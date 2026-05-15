# try_step·safe_curl·삭제 배치(DELETE/PUT) 응답 판별 — 생성/삭제 공통 (선행: cb_create_common.sh 의 safe_jq·safe_curl 등).

# 오류 블록(열 맞춤) 출력 후 ❌ FAIL 한 줄; CB_STEP_ERROR_*·CB_STEP_FAIL_HTTP_CAUSE.
_cb_step_emit_error_pairs_then_fail() {
  local tc="$1" title="$2"
  shift 2
  local _hdr="${CB_STEP_ERROR_BLOCK_TITLE:-📄 오류 정보}"
  local -i _w="${CB_STEP_ERROR_LABEL_WIDTH:-${CB_STEP_RESULT_LABEL_WIDTH:-20}}"
  echo ""
  echo "$_hdr"
  while (($# >= 2)); do
    printf '   %-*s : %s\n' "$_w" "$1" "$2"
    shift 2
  done
  echo ""
  echo "❌ FAIL | $tc | $title"
  echo ""
}

# HTTP/curl 실패 출력; $4 stderr 파일·$5 대체 안내·$6 선택 returnCode.
cb_step_fail_http() {
  local tc="$1" title="$2" http="$3" stderr_file="$4"
  local note="${5:-}" api_rc="${6:-}"
  local _ref_only='curl/HTTP 상세는 바로 위 로그(stderr) 참조'
  local _cause="${CB_STEP_FAIL_HTTP_CAUSE:-HTTP/API 요청 실패}"
  local resp_snip="" line1 nl

  if [[ -s "$stderr_file" ]]; then
    line1=$(head -n 1 "$stderr_file" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    nl=$(wc -l <"$stderr_file" 2>/dev/null | tr -d ' ' || echo 0)
    resp_snip="$line1"
    if [[ ${#resp_snip} -gt 240 ]]; then
      resp_snip="${resp_snip:0:240} …"
    elif [[ "${nl:-0}" -gt 1 ]]; then
      if [[ -n "$resp_snip" ]]; then
        resp_snip="${resp_snip} …"
      else
        resp_snip="(여러 줄 응답 — 위 stderr 참조)"
      fi
    fi
  elif [[ -n "$note" && "$note" != "$_ref_only" ]]; then
    resp_snip="$note"
  elif [[ "$note" == "$_ref_only" ]]; then
    resp_snip="(바로 위 stderr 로그 참조)"
  else
    resp_snip="(세부 없음)"
  fi
  [[ -z "$resp_snip" ]] && resp_snip="(세부 없음)"

  local rc_disp="${api_rc:-}"
  if [[ -z "$rc_disp" || "$rc_disp" == "?" ]]; then
    if [[ "${http:-}" =~ ^[0-9]+$ ]]; then
      rc_disp="$http"
    else
      rc_disp="—"
    fi
  fi

  _cb_step_emit_error_pairs_then_fail "$tc" "$title" \
    "원인" "$_cause" \
    "HTTP" "${http:-?}" \
    "returnCode" "$rc_disp" \
    "response" "$resp_snip"
}

# API 비즈니스 실패(HTTP·returnCode·response).
cb_step_fail_business() {
  local tc="$1" title="$2" http="$3" rc="$4" msg="$5"
  local body="${msg:-}"
  [[ -z "$body" || "$body" == "null" ]] && body="—"
  _cb_step_emit_error_pairs_then_fail "$tc" "$title" \
    "원인" "API 응답 오류" \
    "HTTP" "${http:-?}" \
    "returnCode" "${rc:-?}" \
    "response" "$body"
}

# 인자 줄을 «키: 값»·무콜론 줄로 나눠 오류 블록에 넣기(내부용).
_cb_step_fail_split_kv_lines() {
  local tc="$1" title="$2" first_reason="$3"
  shift 3
  local -a ck=() cv=() plain=() pairs=( "원인" "$first_reason" )
  local line k v merged i
  for line in "$@"; do
    [[ -z "$line" ]] && continue
    if [[ "$line" == *:* ]]; then
      k=$(printf '%s' "${line%%:*}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
      v=$(printf '%s' "${line#*:}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
      [[ -z "$k" ]] && k="세부"
      ck+=("$k")
      cv+=("$v")
    else
      plain+=("$line")
    fi
  done
  if ((${#plain[@]} > 0)); then
    merged=""
    for line in "${plain[@]}"; do
      [[ -n "$merged" ]] && merged+=" | "
      merged+="$line"
    done
    pairs+=( "메시지" "$merged" )
  fi
  for ((i = 0; i < ${#ck[@]}; i++)); do
    pairs+=( "${ck[i]}" "${cv[i]}" )
  done
  _cb_step_emit_error_pairs_then_fail "$tc" "$title" "${pairs[@]}"
}

# 검증 실패.
cb_step_fail_validate() {
  local tc="$1" title="$2"
  shift 2
  _cb_step_fail_split_kv_lines "$tc" "$title" "검증 실패" "$@"
}

# 사유 문자열 + 추가 «키: 값»·무콜론 줄.
cb_step_fail_reason() {
  local tc="$1" title="$2" reason="$3"
  shift 3
  _cb_step_fail_split_kv_lines "$tc" "$title" "$reason" "$@"
}

# 단계 PASS 및 선택 상세 줄.
cb_step_pass() {
  local tc="$1" title="$2"
  shift 2

  local _skip_blank="${CB_STEP_PASS_SUPPRESS_LEADING_BLANK:-}"
  unset CB_STEP_PASS_SUPPRESS_LEADING_BLANK

  if [[ "$_skip_blank" != "1" ]]; then
    echo ""
  fi

  echo "✅ PASS | $tc | $title"

  local line
  for line in "$@"; do
    echo "   $line"
  done
}

# 📄 생성 결과 블록 후 PASS; CB_STEP_RESULT_BLOCK_TITLE·CB_STEP_RESULT_LABEL_WIDTH.
cb_step_emit_create_result_pass() {
  local tc="$1" title="$2"
  shift 2

  local _hdr="${CB_STEP_RESULT_BLOCK_TITLE:-📄 생성 결과}"
  local -i _w="${CB_STEP_RESULT_LABEL_WIDTH:-20}"

  echo "$_hdr"

  while (($# >= 2)); do
    printf '   %-*s : %s\n' "$_w" "$1" "$2"
    shift 2
  done

  echo ""

  CB_STEP_PASS_SUPPRESS_LEADING_BLANK=1
  cb_step_pass "$tc" "$title"
  unset CB_STEP_PASS_SUPPRESS_LEADING_BLANK 2>/dev/null || true
}

# 📄 확인 결과 블록 후 PASS — 조회·폴링·검증 등(생성 전용이 아닐 때). 인자는 cb_step_emit_create_result_pass 와 동일.
# CB_STEP_VERIFY_RESULT_TITLE 로 제목 덮어쓰기 가능. CB_STEP_RESULT_LABEL_WIDTH 공유.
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

# 📄 삭제 결과 블록 후 PASS; CB_STEP_DELETE_RESULT_BLOCK_TITLE·CB_STEP_DELETE_LABEL_WIDTH.
cb_step_emit_delete_result_pass() {
  local tc="$1" title="$2"
  shift 2
  local _hdr="${CB_STEP_DELETE_RESULT_BLOCK_TITLE:-📄 삭제 결과}"
  local -i _w="${CB_STEP_DELETE_LABEL_WIDTH:-${CB_STEP_RESULT_LABEL_WIDTH:-20}}"
  echo "$_hdr"
  while (($# >= 2)); do
    printf '   %-*s : %s\n' "$_w" "$1" "$2"
    shift 2
  done
  echo ""
  CB_STEP_PASS_SUPPRESS_LEADING_BLANK=1
  cb_step_pass "$tc" "$title"
  unset CB_STEP_PASS_SUPPRESS_LEADING_BLANK 2>/dev/null || true
}

# 삭제 PASS 직전 CB_DELETE_RESOURCE_LINE_FN에서 _CB_DELETE_RESULT_PAIRS 누적용.
cb_delete_result_pair() {
  local _k="${1:?}" _v="${2:-}"
  [[ -z "$_v" || "$_v" == "null" ]] && return 0
  _CB_DELETE_RESULT_PAIRS+=("$_k" "$_v")
}

# returnCode/status가 성공 집합이면 0.
cb_step_rc_ok() {
  local rc="${1:-}"

  [[ -z "$rc" ]] && return 1

  case "$rc" in
    0|200|201|202|204|COMMON_OK|OK|SUCCESS)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

# 비동기 반영 sleep; $1 초(기본 3).
cb_step_wait_async_done() {
  local sec="${1:-3}"

  echo ""
  echo "⏳ 비동기 처리 완료 대기 중... (${sec}초)"
  sleep "$sec"
}

# ACTIVE 등 폴링: $1=남은 예산(초·표시 생략 시에도 호환용), $2=상태, $3=경과(초·선택).
# $3 있으면 단순 한 줄: «N초 경과 · 상태» (ACTIVE|active 이면 앞에 ✅).
cb_step_emit_poll_wait_line() {
  local rem="${1:-0}"
  local st="${2:--}"
  local el="${3:-}"
  [[ -z "$st" || "$st" == "" ]] && st="-"
  if [[ -n "$el" ]]; then
    case "$st" in
      ACTIVE|active)
        printf '   ✅ %d초 경과 · %s\n' "$el" "$st"
        ;;
      *)
        printf '   %d초 경과 · %s\n' "$el" "$st"
        ;;
    esac
  else
    printf '   남은 시간: %4d초  현재 상태: %s\n' "$rem" "$st"
  fi
}

# 폴링 루프 시작 시 한 번 호출. 매 주기마다 cb_step_poll_progress_maybe_emit 만 사용하면
# 로그가 쌓이지 않음: 첫 줄 + 상태 변경 시 + ${CB_STEP_POLL_LINE_MIN_INTERVAL:-30}초마다만 출력.
# $3에 경과(초)를 넘기면 cb_step_emit_poll_wait_line 의 단순 형식 사용.
cb_step_poll_progress_init() {
  _CB_POLL_PROG_LAST_EMIT_TS=0
  _CB_POLL_PROG_LAST_STATUS=""
}

cb_step_poll_progress_maybe_emit() {
  local rem="${1:-0}" st="${2:-}" el="${3:-}"
  [[ -z "$st" ]] && st="-"
  local now sec min_iv="${CB_STEP_POLL_LINE_MIN_INTERVAL:-30}"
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

# 연속 sleep 구간에서 남은 시간 숫자 표시. $1=총 초, $2=라벨(선택).
# 90초 이하는 1초 단위, 그 초과는 5초 단위로 줄 수를 줄임.
cb_step_countdown_sleep_seconds() {
  local total="${1:-0}"
  local label="${2:-대기}"
  local step r _s

  [[ "$total" -le 0 ]] && return 0
  echo "⏳ ${label} (최대 ${total}초)"
  if [[ "$total" -le 90 ]]; then
    step=1
  else
    step=5
  fi
  r=$total
  while [[ "$r" -ge 1 ]]; do
    printf '   남은 시간: %4d초\n' "$r"
    _s=$step
    [[ "$r" -lt "$step" ]] && _s=$r
    sleep "$_s"
    r=$((r - _s))
  done
}

# CB_TRY_STEP_TC_ID·CB_TRY_STEP_TITLE로 PASS.
cb_step_pass_here() {
  cb_step_pass "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$@"
}

# 동일 try_step 컨텍스트로 cb_step_fail_business.
cb_step_fail_business_here() {
  cb_step_fail_business "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$@"
}

# 동일 try_step 컨텍스트로 cb_step_fail_validate.
cb_step_fail_validate_here() {
  cb_step_fail_validate "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$@"
}

# 동일 try_step 컨텍스트로 cb_step_fail_reason.
cb_step_fail_reason_here() {
  cb_step_fail_reason "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$@"
}

# 서브셸 safe_curl 후 PPID 캐시에서 SAFE_CURL_HTTP_CODE 복구.
cb_step_sync_safe_curl_http() {
  local _cache="${SAFE_CURL_HTTP_CODE_CACHE:-${TMPDIR:-/tmp}/.safe_curl_http_$$}"

  [[ -f "$_cache" ]] && read -r SAFE_CURL_HTTP_CODE < "$_cache" || true
  export SAFE_CURL_HTTP_CODE
}

# safe_curl 실행·본문을 $1 변수에 담고 HTTP 코드 확보(SAFE_CURL_HTTP_CODE_FILE).
cb_step_safe_curl_into() {
  local _out_var="$1"
  local desc="$2"
  shift 2

  local tmp body stat

  tmp=$(mktemp "${TMPDIR:-/tmp}/cb_safe_curl.XXXXXX" 2>/dev/null) || return 1

  export SAFE_CURL_HTTP_CODE_FILE="$tmp"

  body=$(safe_curl "$desc" "$@")
  stat=$?

  read -r SAFE_CURL_HTTP_CODE < "$tmp" 2>/dev/null || true
  export SAFE_CURL_HTTP_CODE

  rm -f "$tmp"
  unset SAFE_CURL_HTTP_CODE_FILE

  printf -v "$_out_var" '%s' "$body"
  return "$stat"
}

# safe_curl 실패 직후 HTTP 기준 cb_step_fail_http(stderr는 상위 로그).
cb_step_fail_http_after_safe_curl() {
  local _http="${SAFE_CURL_HTTP_CODE:-}"

  if [[ -z "$_http" ]]; then
    cb_step_sync_safe_curl_http
    _http="${SAFE_CURL_HTTP_CODE:-}"
  fi

  [[ -z "$_http" ]] && _http="?"

  cb_step_fail_http "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$_http" "" \
    "curl/HTTP 상세는 바로 위 로그(stderr) 참조"
}

# $2~ 변수명이 비면 실패 출력; 배치 생성 시 중간 단계는 Enter 생략.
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
    read -rp "계속하려면 Enter를 누르세요 > " _
  fi

  return 1
}

# «HTTP:» 등 인자·CB_DELETE_RESOURCE_LINE_FN 쌍을 합쳐 삭제 결과 PASS·대기.
_cb_delete_invoke_resource_line_then_pass_and_wait() {
  local tc="${CB_TRY_STEP_TC_ID:--}"
  local title="${CB_TRY_STEP_TITLE:--}"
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
  cb_step_emit_delete_result_pass "$tc" "$title" "${_CB_DELETE_RESULT_PAIRS[@]}"
  cb_step_wait_async_done
}

# DELETE·JSON body 배치 응답 판별; $3~ 생략 시 CURL_OPTS.
_cb_delete_batch_delete() {
  local url="$1" data="$2"
  shift 2

  local -a curl_opts

  if (($# > 0)); then
    curl_opts=("$@")
  else
    curl_opts=("${CURL_OPTS[@]}")
  fi

  local resp http code succ failc msg

  if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${curl_opts[@]}" -X DELETE "$url" -d "$data"; then
    cb_step_fail_http_after_safe_curl
    return 1
  fi

  http="${SAFE_CURL_HTTP_CODE:-?}"

  if [[ "$http" == "204" && -z "$resp" ]]; then
    _cb_delete_invoke_resource_line_then_pass_and_wait \
      "HTTP: $http" \
      "returnCode: 204"
    return 0
  fi

  code=$(safe_jq '.returnCode // .status // empty' "$resp")
  succ=$(safe_jq '.data.successCount // -1' "$resp")
  failc=$(safe_jq '.data.failedCount // -1' "$resp")
  msg=$(safe_jq '.message // .returnMessage // .data.message // empty' "$resp")

  if (( failc > 0 )); then
    cb_step_fail_business_here "$http" "${code:-?}" "${msg:-failedCount: $failc}"
    cb_step_dump_json "$resp" 15
    return 1
  fi

  if (( succ >= 1 && failc == 0 )); then
    _cb_delete_invoke_resource_line_then_pass_and_wait \
      "HTTP: $http" \
      "returnCode: ${code:-200}"
    return 0
  fi

  if [[ "$succ" -eq -1 && "$failc" -eq -1 ]] && cb_step_rc_ok "$code"; then
    _cb_delete_invoke_resource_line_then_pass_and_wait \
      "HTTP: $http" \
      "returnCode: $code"
    return 0
  fi

  if (( succ == 0 && failc == 0 )); then
    cb_step_fail_reason_here "삭제 대상이 없거나 삭제 결과가 없습니다." \
      "HTTP: $http" \
      "returnCode: ${code:-?}" \
      "successCount: $succ" \
      "failedCount: $failc"
    cb_step_dump_json "$resp" 15
    return 1
  fi

  if [[ -n "$code" ]] && ! cb_step_rc_ok "$code"; then
    cb_step_fail_business_here "$http" "$code" "$msg"
    cb_step_dump_json "$resp" 15
    return 1
  fi

  cb_step_fail_reason_here "응답에서 삭제 결과를 판별할 수 없습니다 (실제 삭제 여부 확인 필요)." \
    "HTTP: $http" \
    "returnCode: ${code:-?}" \
    "successCount: $succ" \
    "failedCount: $failc"

  cb_step_dump_json "$resp" 15
  return 1
}

# PUT·JSON body로 제거/판별 성공 시 PASS; $3~ 는 PASS 블록 추가 줄.
_cb_delete_put_ok() {
  local url="$1"
  local data="$2"
  shift 2

  local -a extra_pass=("$@")
  local resp http rc msg

  if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" -X PUT "$url" -d "$data"; then
    cb_step_fail_http_after_safe_curl
    return 1
  fi

  http="${SAFE_CURL_HTTP_CODE:-?}"

  if [[ "$http" == "204" && -z "$resp" ]]; then
    _cb_delete_invoke_resource_line_then_pass_and_wait \
      "HTTP: $http" \
      "returnCode: 204" \
      "${extra_pass[@]}"
    return 0
  fi

  rc=$(safe_jq '.returnCode // .status // empty' "$resp")
  msg=$(safe_jq '.message // .returnMessage // .data.message // empty' "$resp")

  if cb_step_rc_ok "$rc"; then
    _cb_delete_invoke_resource_line_then_pass_and_wait \
      "HTTP: $http" \
      "returnCode: ${rc:-200}" \
      "${extra_pass[@]}"
    return 0
  fi

  cb_step_fail_business_here "$http" "${rc:-?}" "$msg"
  cb_step_dump_json "$resp" 15
  return 1
}
