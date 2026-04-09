# cb_create_* 공통: PASS/FAIL 문구 출력, JSON returnCode 성공 판별, try_step·사전조건 연동(include).

# $1~3 tc·제목·HTTP, $4 curl stderr 파일, $5 비었을 때 대체 안내
cb_create_fail_http() {
  local tc="$1" title="$2" http="$3" stderr_file="$4"
  local note="${5:-}"
  echo "❌ FAIL | $tc | $title"
  echo "   원인: API 호출 실패"
  echo "   HTTP: ${http:-?}"
  echo "   응답 일부:"
  if [[ -s "$stderr_file" ]]; then
    sed 's/^/   /' "$stderr_file" | head -n 20
  elif [[ -n "$note" ]]; then
    echo "   $note"
  else
    echo "   (세부 없음)"
  fi
}

# $1~3 tc·제목·returnCode, $4 API message
cb_create_fail_business() {
  local tc="$1" title="$2" rc="$3" msg="$4"
  echo "❌ FAIL | $tc | $title"
  echo "   원인: API 응답 오류"
  echo "   returnCode: $rc"
  if [[ -n "$msg" && "$msg" != "null" ]]; then
    echo "   message: $msg"
  fi
}

# $1~2 tc·제목 후 나머지 인자는 검증 실패 한 줄씩
cb_create_fail_validate() {
  local tc="$1" title="$2"
  shift 2
  echo "❌ FAIL | $tc | $title"
  echo "   원인: 생성 결과 검증 실패"
  local line
  for line in "$@"; do
    echo "   $line"
  done
}

# $1~2 tc·제목, $3 원인문구, $4~ 는 추가로 출력할 줄(인자당 한 줄)
cb_create_fail_reason() {
  local tc="$1" title="$2" reason="$3"
  shift 3
  echo "❌ FAIL | $tc | $title"
  echo "   원인: $reason"
  local line
  for line in "$@"; do
    echo "   $line"
  done
}

# $1~2 tc·제목, $3~ 는 추가 출력 줄(선택, 인자당 한 줄)
cb_create_pass() {
  local tc="$1" title="$2"
  shift 2
  echo "✅ PASS | $tc | $title"
  local line
  for line in "$@"; do
    echo "   $line"
  done
}

# $1 returnCode 가 200·201·202(Accepted)·COMMON_OK 이면 0
cb_create_rc_ok() {
  local rc="${1:-}"
  [[ -z "$rc" ]] && return 1
  case "$rc" in
    200|201|202|COMMON_OK) return 0 ;;
    *) return 1 ;;
  esac
}

# try_step 이 export 한 CB_CREATE_STEP_TC_ID / CB_CREATE_STEP_TITLE 로 pass
cb_create_pass_here() {
  cb_create_pass "${CB_CREATE_STEP_TC_ID:--}" "${CB_CREATE_STEP_TITLE:--}" "$@"
}

# 위와 동일 컨텍스트로 business 실패 출력
cb_create_fail_business_here() {
  cb_create_fail_business "${CB_CREATE_STEP_TC_ID:--}" "${CB_CREATE_STEP_TITLE:--}" "$@"
}

# 위와 동일 컨텍스트로 검증 실패 출력
cb_create_fail_validate_here() {
  cb_create_fail_validate "${CB_CREATE_STEP_TC_ID:--}" "${CB_CREATE_STEP_TITLE:--}" "$@"
}

# 위와 동일 컨텍스트로 사유 기반 실패 출력
cb_create_fail_reason_here() {
  cb_create_fail_reason "${CB_CREATE_STEP_TC_ID:--}" "${CB_CREATE_STEP_TITLE:--}" "$@"
}

# $(safe_curl …) 성공 직후: 서브셸이 기록한 마지막 HTTP 코드를 현재 셸로 복구(PASS 줄의 HTTP: 용)
cb_create_sync_safe_curl_http() {
  local _cache="${SAFE_CURL_HTTP_CODE_CACHE:-${TMPDIR:-/tmp}/.safe_curl_http_$$}"
  [[ -f "$_cache" ]] && read -r SAFE_CURL_HTTP_CODE < "$_cache" || true
  export SAFE_CURL_HTTP_CODE
}

# $1=응답을 담을 변수명, $2=safe_curl 설명, $3~=safe_curl 나머지 인자 (서브셸 없이 호출 → HTTP 코드 확실)
cb_create_safe_curl_into() {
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
cb_create_fail_http_after_safe_curl() {
  local _http="${SAFE_CURL_HTTP_CODE:-}"
  if [[ -z "$_http" ]]; then
    cb_create_sync_safe_curl_http
    _http="${SAFE_CURL_HTTP_CODE:-}"
  fi
  [[ -z "$_http" ]] && _http="?"
  cb_create_fail_http "${CB_CREATE_STEP_TC_ID:--}" "${CB_CREATE_STEP_TITLE:--}" "$_http" "" \
    "curl/HTTP 상세는 바로 위 로그(stderr) 참조"
}

# $1 시나리오 제목, $2~ 필수 변수명(하나라도 비면 실패·1)
# 배치 중간 단계는 Enter 생략, 마지막 단계(CB_BATCH_FINAL_STEP=1)는 대기
cb_create_require_env_vars() {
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
  cb_create_fail_reason "-" "$scenario_title" "사전조건이 충족되지 않았습니다." "${lines[@]}" \
    "→ 사전조건 리소스 생성 메뉴를 먼저 완료하세요."
  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" != "1" ]] || [[ "${CB_BATCH_FINAL_STEP:-}" == "1" ]]; then
    read -rp "계속하려면 Enter를 누르세요 > " _
  fi
  return 1
}
