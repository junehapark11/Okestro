#!/bin/bash
# CONTRABASS 삭제 요청·완료 확인 공통.
# 선행: cb_step_report.inc.sh (출력·HTTP·범용 폴링 함수).

[[ "${CB_DELETE_VERIFY_INC_LOADED:-}" == "1" ]] && return 0
CB_DELETE_VERIFY_INC_LOADED=1

if ! declare -F cb_step_safe_curl_into >/dev/null 2>&1; then
  echo "cb_delete_verify.inc.sh: cb_step_report.inc.sh를 먼저 source 해야 합니다." >&2
  return 1 2>/dev/null || exit 1
fi

_cb_delete_verify_interval() {
  local interval="${1:-$(_cb_poll_interval_sec)}"
  [[ "$interval" =~ ^[0-9]+$ && "$interval" -gt 0 ]] || interval=5
  printf '%s' "$interval"
}

# custom curl options의 프로젝트 헤더 등은 유지하고 현재 공통 인증 헤더만 반영.
# 결과: _CB_DELETE_POLL_REQUEST_OPTS
_cb_delete_poll_build_request_opts() {
  local auth_mode="${1:-default}"
  shift
  local current_auth="" opt
  local -i i auth_replaced=0

  if [[ "$auth_mode" == "default" ]]; then
    _CB_DELETE_POLL_REQUEST_OPTS=("${CURL_OPTS[@]}" "$@")
    return 0
  fi

  _CB_DELETE_POLL_REQUEST_OPTS=("$@")
  for opt in "${CURL_OPTS[@]}"; do
    case "$opt" in
      "Authorization: "*|"Cookie: "*) current_auth="$opt" ;;
    esac
  done
  [[ -z "$current_auth" ]] && return 0

  for i in "${!_CB_DELETE_POLL_REQUEST_OPTS[@]}"; do
    case "${_CB_DELETE_POLL_REQUEST_OPTS[$i]}" in
      "Authorization: "*|"Cookie: "*)
        _CB_DELETE_POLL_REQUEST_OPTS[$i]="$current_auth"
        auth_replaced=1
        ;;
    esac
  done
  if ((auth_replaced == 0)); then
    _CB_DELETE_POLL_REQUEST_OPTS+=(-H "$current_auth")
  fi
}

# 삭제 확인 GET. 기본 인증은 갱신된 CURL_OPTS를 매번 사용하고 인증 오류면 즉시 한 번 재시도.
# $1=out_var $2=url $3=auth_mode(default|custom) $4..=추가 또는 custom curl options
_cb_delete_poll_get_into() {
  local out_var="${1:?}" url="${2:?}" auth_mode="${3:-default}"
  shift 3
  local body="" http auth_status="" auth_code=""
  local -a supplied_opts=("$@") request_opts=()

  _cb_step_poll_maybe_sync_curl_auth 0 || true
  _cb_delete_poll_build_request_opts "$auth_mode" "${supplied_opts[@]}"
  request_opts=("${_CB_DELETE_POLL_REQUEST_OPTS[@]}")

  export CB_STEP_SERVER_POLL_QUIET=1
  cb_step_safe_curl_into body "" "${request_opts[@]}" -X GET "$url" || true
  unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
  http="${SAFE_CURL_HTTP_CODE:-?}"
  auth_status=$(safe_jq '.data.status // .status // .returnMessage // .data.message // empty' "$body")
  auth_code=$(safe_jq '.returnCode // empty' "$body")

  if [[ "$http" == "401" || "$http" == "403" ]] || \
     { [[ -n "$auth_status" && "$auth_status" != "null" ]] && \
       _cb_step_poll_status_needs_auth_retry "$auth_status"; } || \
     { [[ -n "$auth_code" && "$auth_code" != "null" ]] && \
       _cb_step_poll_status_needs_auth_retry "RC:$auth_code"; }; then
    if _cb_step_poll_maybe_sync_curl_auth 1; then
      _cb_delete_poll_build_request_opts "$auth_mode" "${supplied_opts[@]}"
      request_opts=("${_CB_DELETE_POLL_REQUEST_OPTS[@]}")
      body=""
      export CB_STEP_SERVER_POLL_QUIET=1
      cb_step_safe_curl_into body "" "${request_opts[@]}" -X GET "$url" || true
      unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
    fi
  fi

  unset _CB_DELETE_POLL_REQUEST_OPTS 2>/dev/null || true
  printf -v "$out_var" '%s' "$body"
}

_cb_delete_verify_list_items_jq() {
  cat <<'JQ'
[
  .data?,
  .data.content?,
  .data.items?,
  .data.list?,
  .data.backups?,
  .data.schedules?,
  .items?,
  .content?,
  .servers?,
  .projects?,
  .
]
| .[]?
| if type == "array" then .[] elif type == "object" then . else empty end
JQ
}

# 단건 GET이 not-found가 될 때까지 확인.
# $1=url $2=timeout $3=interval $4=visible(0|1) $5=title $6..=curl options(optional)
cb_delete_wait_resource_deleted() {
  local url="${1:?}" timeout="${2:-${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}}"
  local interval_arg="${3:-}" interval visible="${4:-0}" title="${5:-리소스}"
  shift 5
  local auth_mode=default
  local -a curl_opts=("$@")
  local attempts i elapsed=0 rem resp http status="still exists"

  interval="$(_cb_delete_verify_interval "$interval_arg")"
  [[ "$timeout" =~ ^[0-9]+$ ]] || timeout=120
  attempts="$(_cb_timeout_to_poll_attempts "$timeout" "$interval")"
  ((${#curl_opts[@]} > 0)) && auth_mode=custom

  if [[ "$visible" == "1" ]]; then
    export CB_STEP_POLL_PROGRESS_INDENT=7
    _cb_step_poll_print_header 0 "${title} 삭제 확인" "$timeout" "$interval" ""
    cb_step_poll_progress_init "$timeout"
  fi

  for ((i = 1; i <= attempts; i++)); do
    resp=""
    _cb_delete_poll_get_into resp "$url" "$auth_mode" "${curl_opts[@]}" \
      --connect-timeout "${CB_STATUS_POLL_CONNECT_TIMEOUT_SEC:-15}" \
      --max-time "${CB_STATUS_POLL_MAX_TIME_SEC:-45}"
    http="${SAFE_CURL_HTTP_CODE:-?}"

    if _cb_step_response_is_resource_not_found "$http" "$resp"; then
      [[ "$visible" == "1" ]] && { unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true; }
      return 0
    fi

    if [[ "${CB_DELETE_ABSENT_IF_NO_ID:-}" == "1" && "$http" == 2* ]]; then
      local found_id
      found_id=$(safe_jq '.data.volume.id // .data.snapshot.id // .data.id // .id // empty' "$resp")
      if [[ -z "$found_id" || "$found_id" == "null" ]]; then
        [[ "$visible" == "1" ]] && { unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true; }
        return 0
      fi
    fi

    status=$(safe_jq \
      '.data.volume.status // .data.server.status // .data.image.status // .data.snapshot.status // .data.status // .status // empty' \
      "$resp")
    [[ -z "$status" || "$status" == "null" ]] && status="still exists"
    elapsed=$(((i - 1) * interval))
    rem=$((timeout - elapsed)); ((rem < 0)) && rem=0
    [[ "$visible" == "1" ]] && cb_step_poll_progress_maybe_emit "$rem" "waiting" "$elapsed"

    if ((i < attempts)); then
      if [[ "$visible" == "1" ]]; then
        cb_step_poll_sleep_or_skip "$interval" || {
          unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
          return 1
        }
      elif declare -F cb_sleep_or_skip >/dev/null 2>&1; then
        cb_sleep_or_skip "$interval" || return 1
      else
        sleep "$interval"
      fi
    fi
  done

  if [[ "$visible" == "1" ]]; then
    unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
    cb_step_fail_validate_here \
      "Message" "DELETE는 성공했지만 ${timeout}초 내 단건 조회에서 제거되지 않았습니다." \
      "Hint" "${CB_DELETE_VERIFY_FAIL_HINT:-삭제 반영이 지연될 수 있습니다. 포털에서 리소스 상태를 확인하세요.}" \
      "Note" "Last status: ${status:-?} | URL: ${url}"
  fi
  return 1
}

# 여러 단건 GET이 모두 not-found가 될 때까지 하나의 제한 시간 안에서 확인.
# $1=url_template(%s=ID) $2=ids_json $3=timeout $4=interval
# $5=visible(0|1) $6=title $7..=curl options(optional)
cb_delete_wait_ids_deleted_by_detail() {
  local url_template="${1:?}" ids_json="${2:-[]}"
  local timeout="${3:-${CB_DELETE_VERIFY_MAX_SEC_ASYNC:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-300}}}"
  local interval_arg="${4:-}" interval visible="${5:-0}" title="${6:-리소스}"
  shift 6
  local auth_mode=default
  local -a curl_opts=("$@") pending=() next_pending=()
  local attempts i elapsed=0 rem id get_url resp http remaining

  while IFS= read -r id; do
    [[ -n "$id" && "$id" != "null" ]] && pending+=("$id")
  done < <(printf '%s' "$ids_json" | ${JQ_CMD:-jq} -r \
    'if type == "array" then .[] else empty end | tostring' 2>/dev/null)
  ((${#pending[@]} == 0)) && return 0

  interval="$(_cb_delete_verify_interval "$interval_arg")"
  [[ "$timeout" =~ ^[0-9]+$ ]] || timeout=300
  attempts="$(_cb_timeout_to_poll_attempts "$timeout" "$interval")"
  ((${#curl_opts[@]} > 0)) && auth_mode=custom

  if [[ "$visible" == "1" ]]; then
    export CB_STEP_POLL_PROGRESS_INDENT=7
    _cb_step_poll_print_header 0 "${title} 삭제 확인" "$timeout" "$interval" ""
    export _CB_LINE_ENDED_WITH_NEWLINE=1
    cb_step_poll_progress_init "$timeout"
  fi

  for ((i = 1; i <= attempts; i++)); do
    next_pending=()
    for id in "${pending[@]}"; do
      printf -v get_url "$url_template" "$id"
      resp=""
      _cb_delete_poll_get_into resp "$get_url" "$auth_mode" "${curl_opts[@]}" \
        --connect-timeout "${CB_STATUS_POLL_CONNECT_TIMEOUT_SEC:-15}" \
        --max-time "${CB_STATUS_POLL_MAX_TIME_SEC:-45}"
      http="${SAFE_CURL_HTTP_CODE:-?}"
      if ! _cb_step_response_is_resource_not_found "$http" "$resp"; then
        next_pending+=("$id")
      fi
    done
    pending=("${next_pending[@]}")

    if ((${#pending[@]} == 0)); then
      [[ "$visible" == "1" ]] && {
        unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
        export _CB_LINE_ENDED_WITH_NEWLINE=1
      }
      return 0
    fi

    elapsed=$(((i - 1) * interval))
    rem=$((timeout - elapsed)); ((rem < 0)) && rem=0
    [[ "$visible" == "1" ]] && cb_step_poll_progress_maybe_emit "$rem" "waiting" "$elapsed"
    if ((i < attempts)); then
      if [[ "$visible" == "1" ]]; then
        cb_step_poll_sleep_or_skip "$interval" || {
          unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
          return 1
        }
      elif declare -F cb_sleep_or_skip >/dev/null 2>&1; then
        cb_sleep_or_skip "$interval" || return 1
      else
        sleep "$interval"
      fi
    fi
  done

  remaining=$(IFS=,; printf '%s' "${pending[*]}")
  if [[ "$visible" == "1" ]]; then
    unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
    cb_step_fail_validate_here \
      "Message" "DELETE는 성공했지만 ${timeout}초 내 단건 조회에서 모든 대상이 제거되지 않았습니다." \
      "Note" "Remaining: ${remaining:-unknown} | URL: ${url_template}"
  fi
  return 1
}

# 호환 함수: 개별 삭제용 진행 출력 포함.
_cb_step_poll_delete_by_id_absent() {
  local get_url="${1:?}" max_sec="${2:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-30}}"
  local resource_title="${3:-리소스}" name="${4:-}" fail_hint="${5:-}"
  local prev_hint="${CB_DELETE_VERIFY_FAIL_HINT:-}"
  [[ -n "$fail_hint" ]] && export CB_DELETE_VERIFY_FAIL_HINT="$fail_hint"
  cb_delete_wait_resource_deleted "$get_url" "$max_sec" "" 1 "$resource_title"
  local rc=$?
  [[ -n "$prev_hint" ]] && export CB_DELETE_VERIFY_FAIL_HINT="$prev_hint" || unset CB_DELETE_VERIFY_FAIL_HINT
  : "$name"
  return "$rc"
}

# 목록에서 지정 ID가 모두 사라질 때까지 확인.
# $1=list_url $2=ids_json $3=timeout $4=interval $5=visible $6=title $7..=curl options(optional)
cb_delete_wait_ids_gone_from_list() {
  local url="${1:?}" ids_json="${2:-[]}" timeout="${3:-${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}}"
  local interval_arg="${4:-}" interval visible="${5:-0}" title="${6:-리소스}"
  shift 6
  local auth_mode=default
  local -a curl_opts=("$@")
  local attempts i elapsed=0 rem resp http remaining="unknown" remaining_json items_jq

  [[ -z "$ids_json" || "$ids_json" == "[]" ]] && return 0
  interval="$(_cb_delete_verify_interval "$interval_arg")"
  [[ "$timeout" =~ ^[0-9]+$ ]] || timeout=120
  attempts="$(_cb_timeout_to_poll_attempts "$timeout" "$interval")"
  ((${#curl_opts[@]} > 0)) && auth_mode=custom
  items_jq="$(_cb_delete_verify_list_items_jq)"

  if [[ "$visible" == "1" ]]; then
    export CB_STEP_POLL_PROGRESS_INDENT=7
    _cb_step_poll_print_header 0 "${title} 삭제 확인" "$timeout" "$interval" ""
    cb_step_poll_progress_init "$timeout"
  fi

  for ((i = 1; i <= attempts; i++)); do
    resp=""
    _cb_delete_poll_get_into resp "$url" "$auth_mode" "${curl_opts[@]}"
    http="${SAFE_CURL_HTTP_CODE:-?}"

    if [[ "$http" == 2* ]]; then
      remaining_json=$(printf '%s' "${resp:-{}}" | ${JQ_CMD:-jq} -c --argjson want "$ids_json" "
        [$items_jq | (.id // .uuid // .portId // .port.id // .backup.id // .schedule.id // empty | tostring)] as \$have
        | [\$want[] | tostring | . as \$w | select((\$have | index(\$w)) != null)]
      " 2>/dev/null)
      if ! printf '%s' "$remaining_json" | ${JQ_CMD:-jq} -e 'type == "array"' >/dev/null 2>&1; then
        remaining_json=""
      fi
      if [[ "$remaining_json" == "[]" ]]; then
        [[ "$visible" == "1" ]] && { unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true; }
        return 0
      fi
      if [[ -n "$remaining_json" ]]; then
        remaining=$(printf '%s' "$remaining_json" | ${JQ_CMD:-jq} -r 'join(",")' 2>/dev/null || printf '%s' unknown)
      fi
    fi

    elapsed=$(((i - 1) * interval))
    rem=$((timeout - elapsed)); ((rem < 0)) && rem=0
    [[ "$visible" == "1" ]] && cb_step_poll_progress_maybe_emit "$rem" "waiting" "$elapsed"
    if ((i < attempts)); then
      if [[ "$visible" == "1" ]]; then
        cb_step_poll_sleep_or_skip "$interval" || { unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true; return 1; }
      elif declare -F cb_sleep_or_skip >/dev/null 2>&1; then
        cb_sleep_or_skip "$interval" || return 1
      else
        sleep "$interval"
      fi
    fi
  done

  if [[ "$visible" == "1" ]]; then
    unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
    cb_step_fail_validate_here \
      "Message" "DELETE는 성공했지만 ${timeout}초 내 목록에서 대상 ID가 제거되지 않았습니다." \
      "Note" "Remaining: ${remaining:-unknown} | URL: ${url}"
  fi
  return 1
}

# 필터가 적용된 목록이 비어질 때까지 확인.
# $1=list_url $2=timeout $3=interval $4=visible $5=title
cb_delete_wait_list_empty() {
  local url="${1:?}" timeout="${2:-${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}}"
  local interval visible="${4:-0}" title="${5:-리소스}"
  local attempts i elapsed=0 rem resp http count items_jq

  interval="$(_cb_delete_verify_interval "${3:-}")"
  attempts="$(_cb_timeout_to_poll_attempts "$timeout" "$interval")"
  items_jq="$(_cb_delete_verify_list_items_jq)"
  [[ "$visible" == "1" ]] && {
    export CB_STEP_POLL_PROGRESS_INDENT=7
    _cb_step_poll_print_header 0 "${title} 삭제 확인" "$timeout" "$interval" ""
    cb_step_poll_progress_init "$timeout"
  }

  for ((i = 1; i <= attempts; i++)); do
    resp=""
    export CB_STEP_SERVER_POLL_QUIET=1
    cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -X GET "$url" || true
    unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
    http="${SAFE_CURL_HTTP_CODE:-?}"
    if [[ "$http" == 2* ]]; then
      count=$(printf '%s' "${resp:-{}}" | ${JQ_CMD:-jq} -r \
        "[$items_jq | (.id // .uuid // .portId // .port.id // empty) | select(. != null and . != \"\")] | length" \
        2>/dev/null)
      [[ "$count" =~ ^[0-9]+$ ]] || count=-1
      if [[ "$count" == "0" ]]; then
        [[ "$visible" == "1" ]] && { unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true; }
        return 0
      fi
    fi
    elapsed=$(((i - 1) * interval)); rem=$((timeout - elapsed)); ((rem < 0)) && rem=0
    [[ "$visible" == "1" ]] && cb_step_poll_progress_maybe_emit "$rem" "waiting" "$elapsed"
    if ((i < attempts)); then
      if [[ "$visible" == "1" ]]; then
        cb_step_poll_sleep_or_skip "$interval" || { unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true; return 1; }
      elif declare -F cb_sleep_or_skip >/dev/null 2>&1; then
        cb_sleep_or_skip "$interval" || return 1
      else
        sleep "$interval"
      fi
    fi
  done

  [[ "$visible" == "1" ]] && {
    unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
    cb_step_fail_validate_here "Message" "${timeout}초 내 연결 리소스가 제거되지 않았습니다." "Note" "URL: $url"
  }
  return 1
}

# Provider 프로젝트 목록에서 지정한 프로젝트가 사라질 때까지 확인.
# $1=list_url $2=provider_id $3=project_id $4=timeout $5=interval $6=visible $7=title
cb_delete_wait_provider_project_absent() {
  local url="${1:?}" provider_id="${2:?}" project_id="${3:?}"
  local timeout="${4:-${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}}"
  local interval visible="${6:-0}" title="${7:-프로젝트}"
  local attempts i elapsed=0 rem resp http count=-1

  interval="$(_cb_delete_verify_interval "${5:-}")"
  attempts="$(_cb_timeout_to_poll_attempts "$timeout" "$interval")"
  [[ "$visible" == "1" ]] && {
    export CB_STEP_POLL_PROGRESS_INDENT=7
    _cb_step_poll_print_header 0 "${title} 삭제 확인" "$timeout" "$interval" ""
    cb_step_poll_progress_init "$timeout"
  }

  for ((i = 1; i <= attempts; i++)); do
    resp=""
    _cb_delete_poll_get_into resp "$url" default \
      --connect-timeout "${CB_STATUS_POLL_CONNECT_TIMEOUT_SEC:-15}" \
      --max-time "${CB_STATUS_POLL_MAX_TIME_SEC:-45}"
    http="${SAFE_CURL_HTTP_CODE:-?}"
    count=-1

    if [[ "$http" == 2* ]]; then
      count=$(printf '%s' "$resp" | ${JQ_CMD:-jq} -r \
        --arg provider_id "$provider_id" --arg project_id "$project_id" '
          if (.data | type) != "array" then
            error("project tree not found")
          else
            [.data[]?.providers[]? | select((.id // "") == $provider_id)] as $providers
            | if ($providers | length) == 0 then
                error("provider not found")
              else
                [$providers[] | (.children // [])[]?
                  | select((.id // "") == $project_id)]
                | length
              end
          end
        ' 2>/dev/null)
      [[ "$count" =~ ^[0-9]+$ ]] || count=-1
      if [[ "$count" == "0" ]]; then
        [[ "$visible" == "1" ]] && { unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true; }
        return 0
      fi
    fi

    elapsed=$(((i - 1) * interval)); rem=$((timeout - elapsed)); ((rem < 0)) && rem=0
    [[ "$visible" == "1" ]] && cb_step_poll_progress_maybe_emit "$rem" "waiting" "$elapsed"
    if ((i < attempts)); then
      if [[ "$visible" == "1" ]]; then
        cb_step_poll_sleep_or_skip "$interval" || {
          unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
          return 1
        }
      elif declare -F cb_sleep_or_skip >/dev/null 2>&1; then
        cb_sleep_or_skip "$interval" || return 1
      else
        sleep "$interval"
      fi
    fi
  done

  [[ "$visible" == "1" ]] && {
    unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
    cb_step_fail_validate_here \
      "Message" "DELETE는 성공했지만 ${timeout}초 내 프로젝트 목록에서 대상 ID가 제거되지 않았습니다." \
      "Note" "Provider ID: ${provider_id} | Project ID: ${project_id} | Matching projects: $([[ "$count" -ge 0 ]] 2>/dev/null && printf '%s' "$count" || printf '%s' unknown)"
  }
  return 1
}

# Router 포트 목록에서 지정한 Router/Subnet Interface가 사라질 때까지 확인.
# $1=ports_url $2=router_id $3=subnet_id $4=timeout $5=interval $6=visible $7=title
cb_delete_wait_router_interface_absent() {
  local url="${1:?}" router_id="${2:?}" subnet_id="${3:?}"
  local timeout="${4:-${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}}"
  local interval visible="${6:-0}" title="${7:-Router Interface}"
  local attempts i elapsed=0 rem resp http count=-1

  interval="$(_cb_delete_verify_interval "${5:-}")"
  attempts="$(_cb_timeout_to_poll_attempts "$timeout" "$interval")"
  [[ "$visible" == "1" ]] && {
    export CB_STEP_POLL_PROGRESS_INDENT=7
    _cb_step_poll_print_header 0 "${title} 삭제 확인" "$timeout" "$interval" ""
    cb_step_poll_progress_init "$timeout"
  }

  for ((i = 1; i <= attempts; i++)); do
    resp=""
    export CB_STEP_SERVER_POLL_QUIET=1
    cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -X GET "$url" || true
    unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
    http="${SAFE_CURL_HTTP_CODE:-?}"
    count=-1
    if [[ "$http" == 2* ]]; then
      count=$(printf '%s' "${resp:-{}}" | ${JQ_CMD:-jq} -r \
        --arg router_id "$router_id" --arg subnet_id "$subnet_id" '
          (if (.data | type) == "array" then .data
           elif ((.data | type) == "object" and (.data.content | type) == "array") then .data.content
           elif ((.data | type) == "object" and (.data.items | type) == "array") then .data.items
           elif (.content | type) == "array" then .content
           elif (.items | type) == "array" then .items
           else error("port list not found")
           end) as $ports
          | [$ports[]?
             | select((.deviceId // .device_id // "") == $router_id)
             | select(any((.fixedIps // .fixed_ips // [])[]?;
                 (.subnetId // .subnet_id // "") == $subnet_id))]
          | length
        ' 2>/dev/null)
      [[ "$count" =~ ^[0-9]+$ ]] || count=-1
      if [[ "$count" == "0" ]]; then
        [[ "$visible" == "1" ]] && { unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true; }
        return 0
      fi
    fi

    elapsed=$(((i - 1) * interval)); rem=$((timeout - elapsed)); ((rem < 0)) && rem=0
    [[ "$visible" == "1" ]] && cb_step_poll_progress_maybe_emit "$rem" "waiting" "$elapsed"
    if ((i < attempts)); then
      if [[ "$visible" == "1" ]]; then
        cb_step_poll_sleep_or_skip "$interval" || { unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true; return 1; }
      elif declare -F cb_sleep_or_skip >/dev/null 2>&1; then
        cb_sleep_or_skip "$interval" || return 1
      else
        sleep "$interval"
      fi
    fi
  done

  [[ "$visible" == "1" ]] && {
    unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
    cb_step_fail_validate_here \
      "Message" "${timeout}초 내 Router Interface 포트가 제거되지 않았습니다." \
      "Note" "Router ID: ${router_id} | Subnet ID: ${subnet_id} | Matching ports: $([[ "$count" -ge 0 ]] 2>/dev/null && printf '%s' "$count" || printf '%s' unknown)"
  }
  return 1
}

# Router 상세에서 지정한 정적 경로가 사라질 때까지 확인.
# $1=router_url $2=destination $3=nexthop $4=timeout $5=interval $6=visible $7=title
cb_delete_wait_route_absent() {
  local url="${1:?}" destination="${2:?}" nexthop="${3:?}"
  local timeout="${4:-${CB_DELETE_VERIFY_MAX_SEC_FAST:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-120}}}" interval visible="${6:-0}"
  local title="${7:-Static Route}" attempts i elapsed=0 rem resp http count
  interval="$(_cb_delete_verify_interval "${5:-}")"
  attempts="$(_cb_timeout_to_poll_attempts "$timeout" "$interval")"
  [[ "$visible" == "1" ]] && {
    export CB_STEP_POLL_PROGRESS_INDENT=7
    _cb_step_poll_print_header 0 "${title} 삭제 확인" "$timeout" "$interval" ""
    cb_step_poll_progress_init "$timeout"
  }
  for ((i = 1; i <= attempts; i++)); do
    resp=""
    export CB_STEP_SERVER_POLL_QUIET=1
    cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -X GET "$url" || true
    unset CB_STEP_SERVER_POLL_QUIET 2>/dev/null || true
    http="${SAFE_CURL_HTTP_CODE:-?}"
    if _cb_step_response_is_resource_not_found "$http" "$resp"; then
      [[ "$visible" == "1" ]] && { unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true; }
      return 0
    fi
    if [[ "$http" == 2* ]]; then
      count=$(printf '%s' "${resp:-{}}" | ${JQ_CMD:-jq} -r \
        --arg destination "$destination" --arg nexthop "$nexthop" '
          [.data.router.routes // .data.routes // .router.routes // .routes // []
           | .[]? | select((.destination // "") == $destination and (.nexthop // "") == $nexthop)]
          | length
        ' 2>/dev/null)
      [[ "$count" =~ ^[0-9]+$ ]] || count=-1
      if [[ "$count" == "0" ]]; then
        [[ "$visible" == "1" ]] && { unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true; }
        return 0
      fi
    fi
    elapsed=$(((i - 1) * interval)); rem=$((timeout - elapsed)); ((rem < 0)) && rem=0
    [[ "$visible" == "1" ]] && cb_step_poll_progress_maybe_emit "$rem" "waiting" "$elapsed"
    if ((i < attempts)); then
      if [[ "$visible" == "1" ]]; then
        cb_step_poll_sleep_or_skip "$interval" || { unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true; return 1; }
      elif declare -F cb_sleep_or_skip >/dev/null 2>&1; then
        cb_sleep_or_skip "$interval" || return 1
      else
        sleep "$interval"
      fi
    fi
  done
  [[ "$visible" == "1" ]] && {
    unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true
    cb_step_fail_validate_here "Message" "${timeout}초 내 Static Route가 제거되지 않았습니다." \
      "Note" "Destination: $destination | Nexthop: $nexthop"
  }
  return 1
}

# 삭제 전 볼륨 AVAILABLE 대기 (404 시 SKIP 및 ids 정리)
cb_step_wait_volume_for_delete() {
  local vid="$1" ids_marker="${2:-}" volume_name="${3:-}"
  shift 3
  local -a id_vars=("$@")
  local rc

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

_cb_delete_invoke_resource_line_then_pass_and_wait() {
  local tc="${CB_TRY_STEP_TC_ID:--}" title="${CB_TRY_STEP_TITLE:--}"
  _cb_delete_collect_result_pairs "$@"
  cb_step_emit_delete_result_pass "$tc" "$title" "${_CB_DELETE_RESULT_PAIRS[@]}"
  local wait_sec="${CB_DELETE_ASYNC_WAIT_SEC:-3}"
  [[ "${title:-}" == *"스냅샷"* ]] && wait_sec="${CB_DELETE_ASYNC_WAIT_SEC:-8}"
  cb_step_wait_async_done "$wait_sec"
}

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

_cb_delete_restore_not_found_flag() {
  local prev="$1"
  [[ -n "$prev" ]] && export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP="$prev" || unset CB_DELETE_TREAT_NOT_FOUND_AS_SKIP
}

_cb_delete_http_ok() {
  local method="$1" url="$2" data="$3"
  shift 3
  local -a pass_extra=() curl_opts=("${CURL_OPTS[@]}")
  local resp http code succ failc rc msg
  local nf_prev="${CB_DELETE_TREAT_NOT_FOUND_AS_SKIP:-}"

  if [[ "$method" == "DELETE" && $# -gt 0 ]]; then
    curl_opts=("$@")
  elif [[ "$method" == "PUT" ]]; then
    pass_extra=("$@")
  fi
  export CB_DELETE_TREAT_NOT_FOUND_AS_SKIP=1

  if ! cb_step_safe_curl_into resp "${CB_TRY_STEP_TITLE:-}" "${curl_opts[@]}" -X "$method" "$url" -d "$data"; then
    if _cb_delete_skip_if_resource_not_found "${SAFE_CURL_HTTP_CODE:-?}" "$resp"; then
      _cb_delete_restore_not_found_flag "$nf_prev"
      return 0
    fi
    _cb_step_http_curl_non2xx_fail "${SAFE_CURL_HTTP_CODE:-?}" "$resp"
    _cb_delete_restore_not_found_flag "$nf_prev"
    return 1
  fi

  http="${SAFE_CURL_HTTP_CODE:-?}"
  if [[ "$http" == "204" && -z "$resp" ]]; then
    _cb_delete_restore_not_found_flag "$nf_prev"
    _cb_delete_finish_success "$http" "204" "${pass_extra[@]}"
    return 0
  fi
  if _cb_step_response_is_resource_not_found "$http" "$resp" && \
     _cb_delete_skip_if_resource_not_found "$http" "$resp"; then
    _cb_delete_restore_not_found_flag "$nf_prev"
    return 0
  fi
  if _cb_step_fail_from_batch_body_if_any "$http" "$resp"; then
    _cb_delete_restore_not_found_flag "$nf_prev"
    return 1
  fi

  if [[ "$method" == "PUT" ]]; then
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    if cb_step_rc_ok "$rc"; then
      _cb_delete_restore_not_found_flag "$nf_prev"
      _cb_delete_finish_success "$http" "${rc:-200}" "${pass_extra[@]}"
      return 0
    fi
    msg=$(_cb_step_batch_message "$resp"); [[ -z "$msg" ]] && msg="—"
    cb_step_fail_return_code_here "$http" "${rc:-?}" "$msg"
    _cb_delete_restore_not_found_flag "$nf_prev"
    return 1
  fi

  code=$(safe_jq '.returnCode // .status // empty' "$resp")
  succ=$(safe_jq '.data.successCount // -1' "$resp")
  failc=$(safe_jq '.data.failedCount // -1' "$resp")
  if ((succ >= 1 && failc == 0)) || { [[ "$succ" -eq -1 && "$failc" -eq -1 ]] && cb_step_rc_ok "$code"; }; then
    _cb_delete_restore_not_found_flag "$nf_prev"
    _cb_delete_finish_success "$http" "${code:-200}"
    return 0
  fi
  if ((succ == 0 && failc == 0)); then
    cb_step_fail_reason_here "삭제 대상이 없거나 삭제 결과가 없습니다." \
      "HTTP: $http" "returnCode: ${code:-?}" "successCount: $succ" "failedCount: $failc"
  else
    cb_step_fail_reason_here "응답에서 삭제 결과를 판별할 수 없습니다 (실제 삭제 여부 확인 필요)." \
      "HTTP: $http" "returnCode: ${code:-?}" "successCount: $succ" "failedCount: $failc"
  fi
  _cb_delete_restore_not_found_flag "$nf_prev"
  return 1
}

_cb_delete_batch_delete() { _cb_delete_http_ok DELETE "$1" "$2" "${@:3}"; }

_cb_delete_batch_delete_no_pass() {
  local prev="${CB_DELETE_DEFER_PASS:-}"
  export CB_DELETE_DEFER_PASS=1
  _cb_delete_http_ok DELETE "$1" "$2" "${@:3}"
  local rc=$?
  [[ -n "$prev" ]] && export CB_DELETE_DEFER_PASS="$prev" || unset CB_DELETE_DEFER_PASS
  return "$rc"
}

_cb_delete_put_ok() { _cb_delete_http_ok PUT "$1" "$2" "${@:3}"; }

_cb_delete_put_ok_no_pass() {
  local prev="${CB_DELETE_DEFER_PASS:-}"
  export CB_DELETE_DEFER_PASS=1
  _cb_delete_http_ok PUT "$1" "$2" "${@:3}"
  local rc=$?
  [[ -n "$prev" ]] && export CB_DELETE_DEFER_PASS="$prev" || unset CB_DELETE_DEFER_PASS
  return "$rc"
}

_cb_delete_batch_and_verify_by_id() {
  local del_url="${1:?}" del_data="${2:?}" get_url="${3:?}"
  local max_sec="${4:-${CB_DELETE_VERIFY_MAX_SEC_SHORT:-30}}" name="${5:-}"
  local resource_title="${CB_TRY_STEP_TITLE:-리소스}"
  resource_title="${resource_title%" 삭제"}"

  if ! _cb_delete_batch_delete_no_pass "$del_url" "$del_data"; then
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 1
  fi
  if [[ "${CB_TRY_STEP_IS_SKIP:-}" == "1" ]]; then
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 0
  fi
  _cb_delete_emit_delete_result_kv
  unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
  _cb_step_poll_delete_by_id_absent "$get_url" "$max_sec" "$resource_title" "$name" || return 1
  _cb_delete_emit_verify_pass "${CB_DELETE_VERIFY_RESULT_MSG:-리소스 제거 확인됨}"
}

# 중간 PASS 뱃지 없이 📄 확인 결과 상자만 출력
_cb_delete_emit_verify_result_box() {
  local result_msg="${1:-증분 자식 백업 제거 확인됨}"
  local http="${SAFE_CURL_HTTP_CODE:-?}" http_disp

  case "$http" in
    404) http_disp="404 (Not Found — 삭제 확인, 정상)" ;;
    2*)  http_disp="$http (응답에 대상 리소스 없음)" ;;
    *)   http_disp="$http" ;;
  esac

  _cb_step_emit_kv_block "📄 확인 결과" 20 "HTTP" "$http_disp" "Result" "$result_msg"
}
