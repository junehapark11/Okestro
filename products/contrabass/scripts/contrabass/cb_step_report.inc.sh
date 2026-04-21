# try_step 기반 단계별 PASS/FAIL·returnCode·safe_curl 보조 (생성/삭제 공통).

# $1~3 tc·제목·HTTP, $4 curl stderr 파일, $5 비었을 때 대체 안내
cb_step_fail_http() {
  local tc="$1" title="$2" http="$3" stderr_file="$4"
  local note="${5:-}"
  local _ref_only='curl/HTTP 상세는 바로 위 로그(stderr) 참조'
  echo ""
  echo "❌ FAIL | $tc | $title"
  echo "   원인: API 호출 실패"
  echo "   HTTP: ${http:-?}"
  # safe_curl 등이 바로 위에 본문을 이미 출력한 경우(cb_step_fail_http_after_safe_curl) 중복 생략
  if [[ -s "$stderr_file" ]]; then
    echo "   응답 일부:"
    sed 's/^/   /' "$stderr_file" | head -n 20
  elif [[ -n "$note" && "$note" != "$_ref_only" ]]; then
    echo "   응답 일부:"
    echo "   $note"
  elif [[ -z "$note" ]]; then
    echo "   응답 일부:"
    echo "   (세부 없음)"
  fi
  echo ""
}

# $1~3 tc·제목·returnCode, $4 API message
cb_step_fail_business() {
  local tc="$1" title="$2" rc="$3" msg="$4"
  echo ""
  echo "❌ FAIL | $tc | $title"
  echo "   원인: API 응답 오류"
  echo "   returnCode: $rc"
  if [[ -n "$msg" && "$msg" != "null" ]]; then
    echo "   message: $msg"
  fi
}

# $1~2 tc·제목 후 나머지 인자는 검증 실패 한 줄씩
cb_step_fail_validate() {
  local tc="$1" title="$2"
  shift 2
  echo ""
  echo "❌ FAIL | $tc | $title"
  echo "   원인: 검증 실패"
  local line
  for line in "$@"; do
    echo "   $line"
  done
}

# $1~2 tc·제목, $3 원인문구, $4~ 는 추가로 출력할 줄(인자당 한 줄)
cb_step_fail_reason() {
  local tc="$1" title="$2" reason="$3"
  shift 3
  echo ""
  echo "❌ FAIL | $tc | $title"
  echo "   원인: $reason"
  local line
  for line in "$@"; do
    echo "   $line"
  done
}

# $1~2 tc·제목, $3~ 는 추가 출력 줄(선택, 인자당 한 줄)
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

# $1 returnCode 가 200·201·202(Accepted)·COMMON_OK 이면 0
cb_step_rc_ok() {
  local rc="${1:-}"
  [[ -z "$rc" ]] && return 1
  case "$rc" in
    200|201|202|COMMON_OK) return 0 ;;
    *) return 1 ;;
  esac
}

# API 비동기 반영 대기. $1=초(기본 3)
cb_step_wait_async_done() {
  local sec="${1:-3}"
  echo ""
  echo "⏳ 비동기 처리 완료 대기 중... (${sec}초)"
  sleep "$sec"
}

# try_step 이 export 한 CB_TRY_STEP_TC_ID / CB_TRY_STEP_TITLE 로 pass
cb_step_pass_here() {
  cb_step_pass "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$@"
}

# 위와 동일 컨텍스트로 business 실패 출력
cb_step_fail_business_here() {
  cb_step_fail_business "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$@"
}

# 위와 동일 컨텍스트로 검증 실패 출력
cb_step_fail_validate_here() {
  cb_step_fail_validate "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$@"
}

# 위와 동일 컨텍스트로 사유 기반 실패 출력
cb_step_fail_reason_here() {
  cb_step_fail_reason "${CB_TRY_STEP_TC_ID:--}" "${CB_TRY_STEP_TITLE:--}" "$@"
}

# $(safe_curl …) 성공 직후: 서브셸이 기록한 마지막 HTTP 코드를 현재 셸로 복구(PASS 줄의 HTTP: 용)
cb_step_sync_safe_curl_http() {
  local _cache="${SAFE_CURL_HTTP_CODE_CACHE:-${TMPDIR:-/tmp}/.safe_curl_http_$$}"
  [[ -f "$_cache" ]] && read -r SAFE_CURL_HTTP_CODE < "$_cache" || true
  export SAFE_CURL_HTTP_CODE
}

# $1=응답을 담을 변수명, $2=safe_curl 설명, $3~=safe_curl 나머지 인자 (서브셸 없이 호출 → HTTP 코드 확실)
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

# safe_curl 실패 직후: HTTP만 정리(stderr는 이미 위에 출력됨)
# resp=$(safe_curl …) 서브셸이면 SAFE_CURL_HTTP_CODE 비어 있음 → lib/http.sh 가 PPID 파일에 남긴 값 사용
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

# $1 시나리오 제목, $2~ 필수 변수명(하나라도 비면 실패·1)
# 배치 중간 단계는 Enter 생략, 마지막 단계(CB_BATCH_FINAL_STEP=1)는 대기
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

# --- 삭제 try_step용: 배치 DELETE/PUT 응답 판별 (선행: cb_create_common.sh 의 safe_jq·cb_step_dump_json) ---
# 성공 시 PASS 직전에 한 줄 출력: delete 스크립트에서 CB_DELETE_RESOURCE_LINE_FN 을 함수로 설정
_cb_delete_invoke_resource_line_then_pass_and_wait() {
  if [[ "$(type -t CB_DELETE_RESOURCE_LINE_FN 2>/dev/null)" == function ]]; then
    CB_DELETE_RESOURCE_LINE_FN
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  fi
  CB_STEP_PASS_SUPPRESS_LEADING_BLANK=1
  cb_step_pass_here "$@"
  unset CB_STEP_PASS_SUPPRESS_LEADING_BLANK 2>/dev/null || true
  cb_step_wait_async_done
}

# 배치 DELETE 응답 판별 (successCount·returnCode 등). $1=url $2=json body
_cb_delete_batch_delete() {
  local url="$1"
  local data="$2"
  local resp code succ failc msg
  if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" -X DELETE "$url" -d "$data"; then
    cb_step_fail_http_after_safe_curl
    return 1
  fi

  code=$(safe_jq 'if .returnCode then (.returnCode|tostring) elif .returnMessage then .returnMessage else empty end' "$resp")
  succ=$(safe_jq '.data.successCount // -1' "$resp")
  failc=$(safe_jq '.data.failedCount // -1' "$resp")

  if ((succ >= 1 && failc == 0)); then
    _cb_delete_invoke_resource_line_then_pass_and_wait "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${code:-200}"
    return 0
  fi
  if cb_step_rc_ok "$code"; then
    _cb_delete_invoke_resource_line_then_pass_and_wait "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $code"
    return 0
  fi
  if [[ -z "$code" && "$succ" -eq -1 && "$failc" -eq -1 ]]; then
    cb_step_fail_reason_here "응답에서 삭제 결과를 판별할 수 없습니다 (실제 삭제 여부 확인 필요)."
    cb_step_dump_json "$resp" 15
    return 1
  fi
  msg=$(safe_jq '.message // .data.message // empty' "$resp")
  cb_step_fail_business_here "${code:-?}" "$msg"
  return 1
}

# PUT 기반 제거·성공 판별. $1=url $2=json body, $3~ 는 PASS 추가 줄
_cb_delete_put_ok() {
  local url="$1"
  local data="$2"
  shift 2
  local -a extra_pass=("$@")
  local resp rc msg
  if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" -X PUT "$url" -d "$data"; then
    cb_step_fail_http_after_safe_curl
    return 1
  fi
  rc=$(safe_jq '.returnCode // .status // empty' "$resp")
  msg=$(safe_jq '.message // .data.message // empty' "$resp")
  if cb_step_rc_ok "$rc"; then
    if (( ${#extra_pass[@]} > 0 )); then
      _cb_delete_invoke_resource_line_then_pass_and_wait "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}" "${extra_pass[@]}"
    else
      _cb_delete_invoke_resource_line_then_pass_and_wait "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
    fi
    return 0
  fi
  cb_step_fail_business_here "${rc:-?}" "$msg"
  return 1
}
