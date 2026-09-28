#!/bin/bash
# Ceph (SDS+) 시나리오 공통 — 로그·토큰·ids·목록 폴링·삭제·running 대기

if [[ "${CEPH_STEP_COMMON_LOADED:-}" == "true" ]] && declare -f ceph_step_log_begin &>/dev/null; then
  return 0 2>/dev/null || exit 0
fi

_CEPH_STEP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_CEPH_STEP_ROOT="${CEPH_ROOT:-${PROJECT_ROOT:-${CB_ROOT:-$(dirname "$(dirname "$_CEPH_STEP_DIR")")}}}"
CEPH_ROOT="${CEPH_ROOT:-$_CEPH_STEP_ROOT}"
CB_ROOT="${CB_ROOT:-$_CEPH_STEP_ROOT}"
SCRIPTS_COMMON="${SCRIPTS_COMMON:-$_CEPH_STEP_DIR}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$SCRIPTS_COMMON}"
ENV_FILE="${ENV_FILE:-${CB_CONFIG_DIR:-$CEPH_ROOT/config}/env.sh}"
export CEPH_ROOT CB_ROOT SCRIPTS_COMMON CB_COMMON_DIR ENV_FILE
export CB_STEP_PRODUCT_LABEL="${CB_STEP_PRODUCT_LABEL:-CEPH (SDS+)}"
export TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-$ENV_FILE}"

# ui·cb_step·cb_step_report 로드
if ! declare -f ui_divider &>/dev/null; then
  _CEPH_STEP_LIB="${LIB_ROOT:-$(cd "$_CEPH_STEP_ROOT/../../lib" 2>/dev/null && pwd)}"
  # shellcheck source=/dev/null
  [[ -f "$_CEPH_STEP_LIB/ui.sh" ]] && source "$_CEPH_STEP_LIB/ui.sh"
  unset _CEPH_STEP_LIB
fi

if ! declare -f cb_step_log_init &>/dev/null; then
  # shellcheck source=/dev/null
  [[ -f "$SCRIPTS_COMMON/cb_step_common.sh" ]] && source "$SCRIPTS_COMMON/cb_step_common.sh"
fi
if ! declare -f cb_delete_abort_no_ids &>/dev/null; then
  # shellcheck source=/dev/null
  [[ -f "$SCRIPTS_COMMON/cb_step_report.inc.sh" ]] && source "$SCRIPTS_COMMON/cb_step_report.inc.sh"
fi

# CEPH_PROVIDER_ID를 PROVIDER_ID로 매핑
ceph_apply_runtime_provider_alias() {
  if [[ -n "${CEPH_PROVIDER_ID:-}" ]]; then
    export PROVIDER_ID="$CEPH_PROVIDER_ID"
  fi
}

# env.sh 재로드 후 CURL_OPTS 갱신
ceph_reload_env_and_curl_opts() {
  if [[ -f "$ENV_FILE" ]]; then
    # shellcheck source=/dev/null
    source "$ENV_FILE"
  fi
  export DOMAIN="${CEPH_DOMAIN:-$DOMAIN}"
  ceph_apply_runtime_provider_alias
  if declare -f ceph_http_prepare &>/dev/null; then
    ceph_http_prepare
  elif declare -f build_curl_opts &>/dev/null; then
    build_curl_opts
    declare -f http_append_cmp_session_headers &>/dev/null && http_append_cmp_session_headers
  fi
}

# Contrabass 토큰 확보 후 CURL_OPTS 재구성
ceph_ensure_token_and_curl_opts() {
  local mode="${1:-ensure_valid_token}"
  local _cb_mode="$mode"
  [[ "$_cb_mode" == "issue" ]] && _cb_mode="refresh_or_issue"

  if ! declare -f cb_ensure_token_and_curl_opts &>/dev/null; then
    CB_COMMON_QUIET=1
    # shellcheck source=/dev/null
    source "$SCRIPTS_COMMON/cb_common.sh"
  fi

  if ! cb_ensure_token_and_curl_opts "$_cb_mode"; then
    return 1
  fi
  ceph_reload_env_and_curl_opts
}

# 실행 로그 tee 시작
ceph_step_log_begin() {
  local log_file="${1:?log file}"
  mkdir -p "$(dirname "$log_file")"
  cb_step_log_init "$log_file"
  cb_step_log_open "$log_file" stderr
}

# 실행 로그 tee 종료
ceph_step_log_end() {
  cb_step_log_restore_stdout
}

# 대화형 입력 후 로그 tee 재개
ceph_step_log_resume() {
  local log_file="${1:?log file}"
  cb_step_log_open "$log_file" stderr
}

# try_step.inc.sh 로드
ceph_step_source_try_step() {
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_try_step.inc.sh"
}

# ids 파일에 섹션 마커 존재 여부
_ceph_ids_file_has_sections() {
  local f="${1:-${CEPH_IDS_FILE:-${IDS_FILE:-}}}"
  [[ -f "$f" ]] || return 1
  local _m
  for _m in "${CEPH_IDS_ALL_MARKERS[@]}"; do
    grep -Fq "$_m" "$f" 2>/dev/null && return 0
  done
  return 1
}

# 레거시 ids에서 지정 export 줄 제거
_ceph_ids_flat_drop_exports() {
  local f="${1:?ids file}"
  shift
  [[ -f "$f" && $# -gt 0 ]] || return 0
  local _tmp _line _v _skip
  _tmp="$(mktemp "${f}.ceph_flat.XXXXXX" 2>/dev/null)" || _tmp="${f}.ceph_flat.$$"
  : > "$_tmp"
  while IFS= read -r _line || [[ -n "$_line" ]]; do
    _skip=0
    for _v in "$@"; do
      if [[ "$_line" == "export ${_v}="* ]]; then
        _skip=1
        break
      fi
    done
    [[ "$_skip" -eq 1 ]] && continue
    printf '%s\n' "$_line" >> "$_tmp"
  done < "$f"
  mv -f "$_tmp" "$f"
  for _v in "$@"; do
    unset -v "$_v" 2>/dev/null || true
  done
}

# ids 파일에 섹션 헤더·export 추가
ceph_append_ids_exports_incremental() {
  local marker="${1:?section marker}"
  local header_flag_name="${2:?header flag var name}"
  shift 2
  local ids_file="${CEPH_IDS_FILE:-${IDS_FILE:-}}"
  [[ -n "$ids_file" ]] || return 0
  local var _v
  mkdir -p "$(dirname "$ids_file")"
  if [[ "${!header_flag_name:-0}" -eq 0 ]]; then
    echo "" >> "$ids_file"
    echo "# ----------------------------------------------------------------------" >> "$ids_file"
    echo "# ${marker} $(date '+%Y-%m-%d %H:%M:%S')" >> "$ids_file"
    printf -v "$header_flag_name" '%s' 1
  fi
  for var in "$@"; do
    _v="${!var-}"
    [[ -z "$_v" ]] && continue
    printf 'export %s=%q\n' "$var" "$_v" >> "$ids_file"
  done
}

# ids 최신 섹션에서 export 제거·빈 섹션 정리
ceph_remove_ids_exports() {
  local marker="${1:?section marker}"
  shift
  local ids_file="${CEPH_IDS_FILE:-${IDS_FILE:-}}"
  [[ -n "$ids_file" && -f "$ids_file" && $# -gt 0 ]] || return 0
  if ! _ceph_ids_file_has_sections "$ids_file"; then
    _ceph_ids_flat_drop_exports "$ids_file" "$@"
    return 0
  fi
  cb_ids_remove_from_latest_section "$ids_file" "$marker" "$@"
  cb_ids_cleanup_latest_section_if_empty "$ids_file" "$marker"
}

# 폴링 진행 로그 간격 기본값(최대 90초 이하 10초)
_ceph_step_default_poll_line_min_sec() {
  local max_sec="${1:-0}"
  if (( max_sec <= 90 )); then
    printf '10'
  else
    printf '30'
  fi
}

# 폴링 진행 로그 간격 결정(명시값 우선)
_ceph_step_resolve_poll_line_min() {
  local max_sec="$1" explicit="${2:-}"
  if [[ -n "$explicit" && "$explicit" =~ ^[0-9]+$ && $explicit -gt 0 ]]; then
    printf '%s' "$explicit"
  else
    _ceph_step_default_poll_line_min_sec "$max_sec"
  fi
}

# 폴링 진행 로그 간격 환경변수 복원
_ceph_step_poll_line_min_restore() {
  if [[ "${_ceph_step_poll_line_had+x}" == x ]]; then
    export CB_STEP_POLL_LINE_MIN_INTERVAL="$_ceph_step_poll_line_saved"
  else
    unset CB_STEP_POLL_LINE_MIN_INTERVAL
  fi
}

# 폴링 진행 로그 간격 저장·적용
_ceph_step_poll_line_min_save() {
  _ceph_step_poll_line_saved="${CB_STEP_POLL_LINE_MIN_INTERVAL-}"
  _ceph_step_poll_line_had="${CB_STEP_POLL_LINE_MIN_INTERVAL+x}"
}

_ceph_step_poll_line_min_apply() {
  local max_sec="$1" explicit="${2:-}"
  export CB_STEP_POLL_LINE_MIN_INTERVAL="$(_ceph_step_resolve_poll_line_min "$max_sec" "$explicit")"
}

# 폴링 남은 시간(초) — 음수 방지
_ceph_step_poll_remaining_sec() {
  local rem=$(( $1 - $2 ))
  (( rem < 0 )) && rem=0
  printf '%s' "$rem"
}

# 목록 GET 폴링 — absent(삭제)·present(생성) 공통
_ceph_step_poll_list_until() {
  local mode="$1" resource_title="$2" name="$3" list_url="$4"
  local check_fn="${5:?check_fn}"
  local resp http st
  local -i max interval max_sec i elapsed=0 _rem exists_rc
  local header_indent=0 header_suffix="" ok_label="" ok_rc=-1 poll_line_min=""

  case "$mode" in
    absent)
      max="${CEPH_DELETE_VERIFY_MAX:-${CEPH_CLUSTER_DELETE_VERIFY_MAX:-6}}"
      interval="${CEPH_DELETE_VERIFY_INTERVAL_SEC:-${CEPH_CLUSTER_DELETE_VERIFY_INTERVAL_SEC:-5}}"
      poll_line_min="${CEPH_DELETE_VERIFY_POLL_LINE_MIN_INTERVAL:-${CEPH_CLUSTER_DELETE_VERIFY_POLL_LINE_MIN_INTERVAL:-}}"
      header_indent="${CB_STEP_POLL_INDENT:-0}"
      header_suffix="삭제 확인"
      ok_label="not found in list"
      ok_rc=1
      ;;
    present)
      max="${CEPH_VERIFY_POLL_MAX:-${CEPH_CREATE_VERIFY_MAX:-${CEPH_CLUSTER_CREATE_VERIFY_MAX:-6}}}"
      interval="${CEPH_VERIFY_POLL_INTERVAL_SEC:-${CEPH_CREATE_VERIFY_INTERVAL_SEC:-${CEPH_CLUSTER_CREATE_VERIFY_INTERVAL_SEC:-5}}}"
      poll_line_min="${CEPH_VERIFY_POLL_LINE_MIN_INTERVAL:-${CEPH_CREATE_VERIFY_POLL_LINE_MIN_INTERVAL:-${CEPH_CLUSTER_CREATE_VERIFY_POLL_LINE_MIN_INTERVAL:-}}}"
      header_indent="${CB_STEP_POLL_INDENT:-0}"
      header_suffix="생성 확인"
      ok_label="${CEPH_VERIFY_POLL_PRESENT_OK_LABEL:-found in list}"
      ok_rc=0
      ;;
    *)
      echo "❌ _ceph_step_poll_list_until: unknown mode '$mode'" >&2
      return 1
      ;;
  esac

  max_sec=$((max * interval))
  _ceph_step_poll_line_min_save
  _ceph_step_poll_line_min_apply "$max_sec" "$poll_line_min"
  trap '_ceph_step_poll_line_min_restore' RETURN

  _cb_step_poll_print_header "$header_indent" "${resource_title} ${header_suffix}" "$max_sec" "$interval" "$name"

  declare -f ceph_http_prepare &>/dev/null && ceph_http_prepare

  cb_step_poll_progress_init
  for ((i = 1; i <= max; i++)); do
    resp=""
    export CB_STEP_SERVER_POLL_QUIET=1
    cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -X GET "$list_url" || true
    unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
    http="${SAFE_CURL_HTTP_CODE:-?}"

    "$check_fn" "$resp" "$name" "$http"
    exists_rc=$?

    if [[ $exists_rc -eq $ok_rc ]]; then
      _rem=$(_ceph_step_poll_remaining_sec "$max_sec" "$elapsed")
      if [[ "$mode" == "present" && "${CEPH_VERIFY_POLL_PRESENT_OK_AS_PROGRESS:-}" == "1" ]]; then
        cb_step_emit_poll_wait_line "$_rem" "$ok_label" "$elapsed"
      else
        CB_STEP_POLL_TARGET_REACHED= _cb_step_emit_poll_target_reached "$ok_label" "$elapsed"
      fi
      [[ "$mode" == "present" && "${CEPH_CREATE_VERIFY_BLANK_AFTER_OK:-}" == "1" ]] && echo ""
      [[ "$mode" == "absent" && "${CEPH_DELETE_VERIFY_BLANK_AFTER_OK:-}" == "1" ]] && echo ""
      return 0
    fi

    if [[ $exists_rc -eq 0 ]]; then
      st="still exists"
    elif [[ $exists_rc -eq 1 ]]; then
      st="not found"
    else
      st="list query pending (HTTP ${http})"
    fi

    _rem=$(_ceph_step_poll_remaining_sec "$max_sec" "$elapsed")
    cb_step_poll_progress_maybe_emit "$_rem" "$st" "$elapsed"

    if (( i < max )); then
      sleep "$interval"
      elapsed=$((elapsed + interval))
    fi
  done

  if [[ "$mode" == "present" ]]; then
    echo ""
    [[ "${CEPH_CREATE_VERIFY_FAIL_ON_STDOUT:-}" == "1" ]] && export CB_STEP_ERROR_EMIT_STDOUT=1
    local -a _fail_kv=("Message" "POST는 성공했지만 ${max_sec}초 내 목록에서 확인되지 않았습니다.")
    if [[ -n "${CEPH_CREATE_VERIFY_FAIL_HINT:-}" ]]; then
      _fail_kv+=("Hint" "$CEPH_CREATE_VERIFY_FAIL_HINT")
    elif [[ "${CEPH_CREATE_VERIFY_FAIL_NO_HINT:-}" != "1" ]]; then
      _fail_kv+=("Hint" "PG 한도 및 클러스터 상태를 확인하세요.")
    fi
    if [[ -n "${CEPH_CREATE_VERIFY_FAIL_NOTE:-}" ]]; then
      _fail_kv+=("Note" "$CEPH_CREATE_VERIFY_FAIL_NOTE")
    fi
    cb_step_fail_validate_here "${_fail_kv[@]}"
    unset CB_STEP_ERROR_EMIT_STDOUT 2>/dev/null || true
  else
    cb_step_fail_validate_here \
      "Message" "DELETE는 성공했지만 ${max_sec}초 내 목록에서 제거되지 않았습니다." \
      "Hint" "${CEPH_DELETE_VERIFY_FAIL_HINT:-Pool 사용 여부 및 클러스터 상태를 확인하세요.}"
  fi
  return 1
}

# 생성 확인 폴링(verify env·진행줄 들여쓰기 적용)
ceph_step_poll_create_list_verify() {
  local verify_hint="${1:-}"
  shift
  (
    export CEPH_CREATE_VERIFY_BLANK_AFTER_OK=1 CEPH_CREATE_VERIFY_FAIL_ON_STDOUT=1
    export CB_STEP_POLL_PROGRESS_INDENT="${CB_STEP_POLL_PROGRESS_INDENT:-7}"
    unset CEPH_CREATE_VERIFY_FAIL_NO_HINT 2>/dev/null || true
    if [[ -n "$verify_hint" ]]; then
      export CEPH_CREATE_VERIFY_FAIL_HINT="$verify_hint"
    else
      unset CEPH_CREATE_VERIFY_FAIL_HINT 2>/dev/null || true
      export CEPH_CREATE_VERIFY_FAIL_NO_HINT=1
    fi
    _ceph_step_poll_list_until present "$@"
  )
}

# 생성 목록 미확인 FAIL Hint (kind: pool|ec_profile|management|object|file)
_ceph_create_verify_fail_hint() {
  case "$1" in
    pool) printf '%s' 'Pool 생성 조건(CRUSH Rule, EC Profile, PG 한도 등) 및 클러스터 상태를 확인하세요.' ;;
    ec_profile) printf '%s' 'EC Profile 설정값 및 클러스터 상태를 확인하세요.' ;;
    management) printf '%s' '배치 호스트 상태, 서비스 구성 및 포트 사용 여부를 확인하세요.' ;;
    object) printf '%s' 'RGW Gateway 상태 및 클러스터 상태를 확인하세요.' ;;
    file) printf '%s' 'MDS 상태 및 클러스터 상태를 확인하세요.' ;;
    *) printf '%s' '클러스터 상태를 확인하세요.' ;;
  esac
}

ceph_cluster_pool_create_verify_fail_hint() { _ceph_create_verify_fail_hint pool; }
ceph_cluster_ec_profile_create_verify_fail_hint() { _ceph_create_verify_fail_hint ec_profile; }
ceph_management_create_verify_fail_hint() { _ceph_create_verify_fail_hint management; }
ceph_object_create_verify_fail_hint() { _ceph_create_verify_fail_hint object; }
ceph_file_create_verify_fail_hint() { _ceph_create_verify_fail_hint file; }

# 리소스 1건 DELETE — not-found SKIP·absent 확인·ids 제거
_ceph_delete_one() {
  local var_name="${1:?var}" delete_url="$2" list_url="$3" check_fn="$4" ids_marker="$5"
  shift 5
  local -a extra_ids_vars=("$@")
  local resp rc msg name http resource_title verify_msg
  local _nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"
  local -i _w="${CB_STEP_DELETE_LABEL_WIDTH:-${CB_STEP_RESULT_LABEL_WIDTH:-20}}"

  verify_msg="${CEPH_DELETE_ONE_VERIFY_MSG:-목록에서 제거 확인됨}"
  resource_title="${CB_TRY_STEP_TITLE:-리소스}"
  resource_title="${resource_title%" 삭제"}"

  _ids_clear() {
    ceph_remove_ids_exports "$ids_marker" "$var_name" "${extra_ids_vars[@]}"
    printf -v "$var_name" ''
    local v
    for v in "${extra_ids_vars[@]}"; do printf -v "$v" ''; done
  }

  _nf_restore() {
    _cb_delete_restore_not_found_flag "$_nf_prev"
  }

  _skip_not_found() {
    _nf_restore
    _ids_clear
  }

  name="${!var_name:-}"
  if [[ -z "$name" || "$name" == "null" ]]; then
    cb_step_skip_missing_id_here "$var_name"
    return 0
  fi

  export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP=1

  if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${CURL_OPTS[@]}" \
    -X DELETE "$delete_url"; then
    if _cb_delete_skip_if_resource_not_found "${SAFE_CURL_HTTP_CODE:-?}" "$resp"; then
      _skip_not_found
      return 0
    fi
    cb_step_fail_after_safe_curl "$resp"
    _nf_restore
    return 1
  fi

  http="${SAFE_CURL_HTTP_CODE:-?}"
  if _cb_step_response_is_resource_not_found "$http" "$resp" \
    && _cb_delete_skip_if_resource_not_found "$http" "$resp"; then
    _skip_not_found
    return 0
  fi

  if [[ "$http" == "204" && -z "$resp" ]]; then
    rc=204
  else
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    [[ "$msg" == "null" ]] && msg=""
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc" && [[ "$msg" != "COMMON_OK" ]]; then
      cb_step_fail_return_code "${CB_TRY_STEP_TC_ID:-}" "${CB_TRY_STEP_TITLE:-}" "$http" "$rc" "$msg"
      _nf_restore
      return 1
    fi
    [[ -z "$rc" ]] && rc=200
  fi

  _nf_restore
  _cb_step_emit_kv_block "${CB_STEP_DELETE_RESULT_BLOCK_TITLE:-📄 삭제 결과}" \
    "$_w" "HTTP" "$http" "returnCode" "$rc" "Name" "$name"

  if ! ceph_step_poll_delete_list_verify "$resource_title" "$name" "$list_url" "$check_fn"; then
    return 1
  fi

  ceph_step_emit_list_verify_pass "$verify_msg"
  _ids_clear
}

# 삭제 확인 폴링(verify env·진행줄 들여쓰기 적용)
ceph_step_poll_delete_list_verify() {
  (
    export CEPH_DELETE_VERIFY_BLANK_AFTER_OK=1
    export CB_STEP_POLL_PROGRESS_INDENT="${CB_STEP_POLL_PROGRESS_INDENT:-7}"
    _ceph_step_poll_list_until absent "$@"
  )
}

# 목록 확인 PASS 출력
ceph_step_emit_list_verify_pass() {
  local result_msg="$1"
  local tc="${2:-${CB_TRY_STEP_TC_ID:--}}"
  local title="${3:-${CB_TRY_STEP_TITLE:--}}"
  cb_step_emit_verify_result_pass "$tc" "$title" \
    "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "200" "Result" "$result_msg"
}

# cluster/service 하위 리소스 GET (daemons·events)
_ceph_fetch_service_subresource() {
  local service_name="$1" subpath="$2" resp=""
  declare -f ceph_http_prepare &>/dev/null && ceph_http_prepare
  if ! cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" \
    -X GET "$DOMAIN/cluster/service/${service_name}/${subpath}?provider=$PROVIDER_ID"; then
    return 1
  fi
  printf '%s' "$resp"
}

# cluster/service daemons GET
ceph_fetch_service_daemons() {
  _ceph_fetch_service_subresource "$1" "daemons"
}

# daemons 응답이 비었을 때 폴링 표시 문자열
_ceph_daemon_empty_resp_label() {
  local http="$1"
  if [[ "$http" =~ ^2 ]]; then
    printf 'daemons 정보 없음 (HTTP %s)' "$http"
  elif [[ "$http" == "?" || -z "$http" || "$http" == "0" ]]; then
    printf '%s' 'daemons 조회 실패'
  else
    printf 'daemons 조회 실패 (HTTP %s)' "$http"
  fi
}

# daemons 응답에서 대표 상태 추출(running 우선)
ceph_daemon_status_from_resp() {
  local resp="$1" statuses=""

  statuses=$("$JQ_CMD" -r '
    (.data // empty)
    | if type == "array" then .
      elif type == "object" then (.daemons // .items // [])
      else [] end
    | .[]
    | (.statusDesc // .status // .daemon_status // .state // empty)
    | select(. != "" and . != null)
    | ascii_downcase
  ' <<< "$resp" 2>/dev/null)

  if [[ -z "$statuses" ]]; then
    echo "unknown"
    return 0
  fi
  if grep -qx "running" <<< "$statuses"; then
    echo "running"
  else
    echo "$statuses" | head -n1
  fi
}

# 폴링 표시용 daemon 상태 문자열
ceph_daemon_poll_display_status() {
  local resp="$1" http="${2:-?}" status

  if [[ -z "$resp" ]]; then
    _ceph_daemon_empty_resp_label "$http"
    return 0
  fi

  status=$(ceph_daemon_status_from_resp "$resp")
  if [[ -z "$status" || "$status" == "unknown" ]]; then
    [[ "$http" =~ ^2 ]] && _ceph_daemon_empty_resp_label "$http" || printf '%s' 'unknown'
    return 0
  fi
  printf '%s' "$(echo "$status" | tr '[:lower:]' '[:upper:]')"
}

# cluster/service events GET
ceph_fetch_service_events() {
  _ceph_fetch_service_subresource "$1" "events"
}

# event message를 FAIL Detail 한 줄로 축약
ceph_summarize_event_message() {
  local msg="${1:-}" line summary="" _last=""

  [[ -z "$msg" ]] && return 0

  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    if [[ "$line" == *"ERROR:"* || "$line" == *"Failed while placing"* \
        || "$line" == *"already in use"* || "$line" == *"Address already in use"* ]]; then
      _last="$line"
    fi
  done <<< "$msg"

  summary="${_last:-$(printf '%s' "$msg" | tail -n1)}"
  summary="${summary//$'\r'/}"
  summary="${summary//$'\n'/ }"
  summary="${summary//$'\t'/ }"
  if ((${#summary} > 280)); then
    summary="${summary:0:277}..."
  fi
  printf '%s' "$summary"
}

# events에서 최신 ERROR message 추출
ceph_events_latest_fatal_message() {
  local resp="$1" service_name="${2:-}" msg

  msg=$("$JQ_CMD" -r --arg svc "$service_name" '
    [.data[]?
      | if ($svc != "" and (.name? // "") != "" and .name != $svc) then empty else . end
      | .events[]?
      | select((.level? | ascii_upcase) == "ERROR")
      | {created: (.created // ""), message: (.message // "")}
    ]
    | sort_by(.created) | reverse
    | .[0].message // empty
  ' <<< "$resp" 2>/dev/null)

  [[ -z "$msg" || "$msg" == "null" ]] && return 1
  ceph_summarize_event_message "$msg"
}

# events ERROR 존재 시 요약 메시지 반환
ceph_service_events_check_fatal() {
  local service_name="$1" resp="" fatal_msg=""

  resp=$(ceph_fetch_service_events "$service_name") || return 1
  fatal_msg=$(ceph_events_latest_fatal_message "$resp" "$service_name") || return 1
  printf '%s' "$fatal_msg"
}

# FAIL Detail용 ERROR 접두어 제거
ceph_event_fail_detail() {
  local msg="${1:-}"
  msg="${msg#ERROR: }"
  msg="${msg#ERROR:}"
  printf '%s' "$msg"
}

# running 폴링 실패 상태를 env에 저장
_ceph_service_poll_export_status() {
  local last_status="$1" max_sec="$2" fatal_msg="${3:-}"
  export CEPH_SERVICE_LAST_DAEMON_POLL_STATUS="$last_status"
  export CEPH_SERVICE_RUNNING_POLL_MAX_SEC="$max_sec"
  [[ -n "$fatal_msg" ]] && export CEPH_SERVICE_EVENT_FATAL_MSG="$fatal_msg"
}

# running 폴링 실패 상태 env 초기화
_ceph_service_poll_clear_status() {
  unset CEPH_SERVICE_LAST_DAEMON_POLL_STATUS CEPH_SERVICE_RUNNING_POLL_MAX_SEC \
    CEPH_SERVICE_EVENT_FATAL_MSG 2>/dev/null || true
}

# running 대기 실패 FAIL 출력
ceph_fail_service_running_wait() {
  local service_name="$1" wait_label="${2:-서비스}"
  local tc="${3:-${CB_TRY_STEP_TC_ID:--}}"
  local title="${4:-${CB_TRY_STEP_TITLE:--}}"
  local verify_hint="${5:-${CEPH_SERVICE_RUNNING_FAIL_HINT:-}}"
  local fail_note="${6:-${CEPH_SERVICE_RUNNING_FAIL_NOTE:-}}"
  local -a _kv=("Name" "$service_name")

  [[ -n "$verify_hint" ]] && _kv+=("Hint" "$verify_hint")
  [[ -n "$fail_note" ]] && _kv+=("Note" "$fail_note")

  if [[ -n "${CEPH_SERVICE_EVENT_FATAL_MSG:-}" ]]; then
    _kv+=("Detail" "$(ceph_event_fail_detail "$CEPH_SERVICE_EVENT_FATAL_MSG")")
    cb_step_fail_reason "$tc" "$title" \
      "${wait_label} service failed to reach running state" \
      "${_kv[@]}"
  else
    cb_step_fail_validate "$tc" "$title" \
      "Message: ${wait_label} 서비스 running 미확인 (최종: ${CEPH_SERVICE_LAST_DAEMON_POLL_STATUS:-?}, ${CEPH_SERVICE_RUNNING_POLL_MAX_SEC:-?}초 타임아웃)" \
      "${_kv[@]}"
  fi
  return 1
}

# daemons running까지 폴링(events ERROR 시 즉시 실패)
ceph_wait_service_daemons_running() {
  local service_name="$1"
  local max_attempts="${2:-72}"
  local post_ready_wait="${3:-0}"
  local label="${4:-서비스}"
  local interval="${CEPH_SERVICE_RUNNING_WAIT_INTERVAL_SEC:-${CEPH_MGMT_RUNNING_WAIT_INTERVAL_SEC:-5}}"
  local -i max_sec=$((max_attempts * interval))
  local -i i elapsed=0 _rem
  local -i _events_min="${CEPH_SERVICE_EVENTS_CHECK_MIN_ATTEMPT:-${CEPH_MGMT_EVENTS_CHECK_MIN_ATTEMPT:-2}}"
  local resp status_lower display_st http poll_title event_fatal_msg=""
  local poll_line_min="${CEPH_SERVICE_POLL_LINE_MIN_INTERVAL:-${CEPH_MGMT_POLL_LINE_MIN_INTERVAL:-}}"

  _ceph_service_poll_clear_status

  if ! declare -f _cb_step_poll_print_header &>/dev/null; then
    echo "❌ ceph_wait_service_daemons_running: cb_step_report.inc.sh 가 필요합니다."
    return 1
  fi

  _ceph_step_poll_line_min_save
  _ceph_step_poll_line_min_apply "$max_sec" "$poll_line_min"
  trap '_ceph_step_poll_line_min_restore' RETURN

  poll_title="${CEPH_SERVICE_POLL_TITLE:-${label} 서비스 running 대기}"
  _cb_step_poll_print_header 0 "$poll_title" "$max_sec" "$interval" "$service_name"
  cb_step_poll_progress_init

  for ((i = 1; i <= max_attempts; i++)); do
    resp=""
    http="?"
    export CB_STEP_SERVER_POLL_QUIET=1
    resp=$(ceph_fetch_service_daemons "$service_name") || resp=""
    http="${SAFE_CURL_HTTP_CODE:-?}"
    unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true

    display_st=$(ceph_daemon_poll_display_status "$resp" "$http")
    status_lower=$(echo "$display_st" | tr '[:upper:]' '[:lower:]')

    if [[ "$status_lower" == "running" ]]; then
      if [[ -n "${CEPH_SERVICE_POLL_TARGET_MSG:-}" ]]; then
        printf '%*s✔ %s\n' "${CB_STEP_POLL_PROGRESS_INDENT:-0}" "" "$CEPH_SERVICE_POLL_TARGET_MSG"
        _CB_POLL_EMITTED_REACHED=1
      else
        _cb_step_emit_poll_target_reached "${CEPH_SERVICE_POLL_TARGET_STATUS:-Running}" "$elapsed"
      fi
      if [[ "$post_ready_wait" =~ ^[0-9]+$ && "$post_ready_wait" -gt 0 ]]; then
        cb_step_countdown_sleep_seconds "$post_ready_wait" "${label} 서비스 안정화"
      fi
      _ceph_service_poll_clear_status
      return 0
    fi

    if (( i >= _events_min )); then
      export CB_STEP_SERVER_POLL_QUIET=1
      if event_fatal_msg=$(ceph_service_events_check_fatal "$service_name"); then
        unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
        _ceph_service_poll_export_status "ERROR (events)" "$elapsed" "$event_fatal_msg"
        _rem=$(_ceph_step_poll_remaining_sec "$max_sec" "$elapsed")
        cb_step_poll_progress_maybe_emit "$_rem" "ERROR (events)" "$elapsed"
        return 1
      fi
      unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
    fi

    _rem=$(_ceph_step_poll_remaining_sec "$max_sec" "$elapsed")
    cb_step_poll_progress_maybe_emit "$_rem" "$display_st" "$elapsed"

    if (( i < max_attempts )); then
      sleep "$interval"
      elapsed=$((elapsed + interval))
    fi
  done

  _ceph_service_poll_export_status "${display_st:-?}" "$max_sec"
  return 1
}

export CEPH_STEP_COMMON_LOADED="true"
