#!/bin/bash
# Contrabass 이미지 업로드 — config/image 의 이미지 파일을 조회·선택 후
# (1) POST /compute/images 로 이미지 레코드 생성 → imageId
# (2) PUT /compute/images/{id}/file 로 파일 업로드 (multipart/form-data, field=file)
# (3) GET /compute/images/{id} 로 상태 확인
# 경로는 repo 상대($CB_ROOT/config/image)라 실행 환경과 무관하게 동일.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}/config/ids/ids.contrabass.env"

CB_CREATE_TITLE_IMAGE_UPLOAD="이미지 업로드"
# 기본 이미지 파일 디렉토리 (repo 상대)
CB_IMAGE_DIR="${CB_IMAGE_DIR:-$CB_ROOT/config/image}"

if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$CB_COMMON_DIR/cb_common.sh"
fi
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$CB_COMMON_DIR/cb_step_common.sh"
source "$CB_COMMON_DIR/cb_step_report.inc.sh"

# 확장자 → diskFormat 매핑
_cb_image_disk_format() {
  local ext="${1##*.}"
  case "${ext,,}" in
    qcow2) printf 'qcow2' ;;
    img|raw) printf 'raw' ;;
    iso) printf 'iso' ;;
    vmdk) printf 'vmdk' ;;
    vhd|vhdx) printf 'vhd' ;;
    *) printf 'qcow2' ;;
  esac
}

# config/image 에서 이미지 파일 조회 → 선택 → UPLOAD_IMAGE_* 설정
# 반환: 0 선택 완료 / 2 취소(돌아가기)
_cb_select_image_file() {
  local -a files=()
  local f
  # config/image 폴더가 없으면 생성 (생성 시 안내)
  if [[ ! -d "$CB_IMAGE_DIR" ]]; then
    : "${GREEN:=}" "${CYAN:=}" "${NC:=}"
    if mkdir -p "$CB_IMAGE_DIR" 2>/dev/null; then
      echo ""
      echo -e "📁 이미지 폴더가 없어 새로 생성했습니다."
      echo -e "   경로 : ${CYAN}${CB_IMAGE_DIR}${NC}"
    else
      echo ""
      echo "❌ 이미지 폴더를 생성할 수 없습니다: $CB_IMAGE_DIR"
      echo ""
      return 2
    fi
  fi
  shopt -s nullglob nocaseglob
  for f in "$CB_IMAGE_DIR"/*.qcow2 "$CB_IMAGE_DIR"/*.img "$CB_IMAGE_DIR"/*.raw \
           "$CB_IMAGE_DIR"/*.iso "$CB_IMAGE_DIR"/*.vmdk "$CB_IMAGE_DIR"/*.vhd "$CB_IMAGE_DIR"/*.vhdx; do
    [[ -f "$f" ]] && files+=("$f")
  done
  shopt -u nullglob nocaseglob

  if [[ ${#files[@]} -eq 0 ]]; then
    : "${YELLOW:=}" "${CYAN:=}" "${NC:=}"
    echo ""
    echo "⚠️ 업로드할 이미지 파일이 없습니다."
    echo ""
    echo -e "   ${YELLOW}아래 경로에 이미지 파일을 넣은 뒤 다시 시도하세요.${NC}"
    echo -e "   📁 경로 : ${CYAN}${CB_IMAGE_DIR}${NC}"
    echo "   📦 지원 확장자 : qcow2, img, raw, iso, vmdk, vhd, vhdx"
    echo ""
    local _empty_enter
    cb_step_read_prompt "Enter를 누르면 메뉴로 돌아갑니다... " _empty_enter
    return 2
  fi

  echo ""
  echo "🔎 업로드 가능한 이미지 파일 (config/image)"
  echo ""
  : "${CYAN:=}" "${NC:=}"
  local i name size
  for ((i=0; i<${#files[@]}; i++)); do
    name="$(basename "${files[$i]}")"
    size="$(_cb_human_size "${files[$i]}")"
    printf "  ${CYAN}[%d]${NC} %-40s  (%s)\n" "$((i+1))" "$name" "$size"
  done
  echo ""
  printf "  ${CYAN}[b]${NC} 돌아가기\n"
  echo ""

  local choice idx
  while true; do
    cb_step_read_prompt "Select (1-${#files[@]} / b) > " choice
    choice="${choice//[[:space:]]/}"
    case "$choice" in
      b|B) return 2 ;;
      ''|*[!0-9]*)
        echo "❌ 숫자 또는 b 를 입력하세요."
        ;;
      *)
        if (( choice >= 1 && choice <= ${#files[@]} )); then
          idx=$((choice-1))
          UPLOAD_IMAGE_FILE="${files[$idx]}"
          UPLOAD_IMAGE_FILENAME="$(basename "$UPLOAD_IMAGE_FILE")"
          break
        fi
        echo "❌ 1-${#files[@]} 범위로 입력하세요."
        ;;
    esac
  done

  # 이미지 이름 — 선택 시 자동으로 'prefix + OS이름 + 시간값'. 별도 입력 없음.
  # prefix는 [22] 서비스 구성의 CB_RES_PREFIX 기반, 시간값은 다른 리소스와 동일한 형식(date +%y%m%d%H%M).
  local prefix ts os_name
  prefix="$(cb_res_prefix)"
  UPLOAD_IMAGE_OS="${UPLOAD_IMAGE_OS:-Ubuntu}"
  os_name="${UPLOAD_IMAGE_OS,,}"   # 이름에는 소문자 OS 사용 (bqa-ubuntu-... 형식)
  ts="$(date +%y%m%d%H%M)"
  UPLOAD_IMAGE_NAME="${prefix}${os_name}-${ts}"

  UPLOAD_IMAGE_DISK_FORMAT="$(_cb_image_disk_format "$UPLOAD_IMAGE_FILENAME")"
  return 0
}

# 사람이 읽는 파일 크기
_cb_human_size() {
  local f="$1" bytes
  bytes=$(wc -c < "$f" 2>/dev/null | tr -d '[:space:]')
  [[ -z "$bytes" ]] && { printf '?'; return; }
  awk -v b="$bytes" 'BEGIN{
    split("B KiB MiB GiB TiB", u, " ");
    s=1; while (b>=1024 && s<5){ b/=1024; s++ }
    printf (s==1 ? "%d %s" : "%.2f %s"), b, u[s]
  }'
}

# 이미지 업로드 시나리오
upload_contrabass_image() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_upload_image_${TIMESTAMP}.log"

  # 필수 컨텍스트 확인
  if [[ -z "${PROJECT_ID:-}" ]]; then
    echo ""
    echo "❌ PROJECT_ID 가 설정되지 않았습니다. [21] 환경 설정에서 프로젝트를 선택하세요."
    sleep 2
    return 0
  fi

  # 파일 선택 (로그 tee 이전, 대화형)
  UPLOAD_IMAGE_FILE="" UPLOAD_IMAGE_FILENAME="" UPLOAD_IMAGE_NAME="" UPLOAD_IMAGE_DISK_FORMAT="" UPLOAD_IMAGE_OS=""
  _cb_select_image_file || return 0

  echo ""
  echo "ℹ️ 대용량 파일은 업로드에 시간이 소요됩니다 (약 1GB당 1분 30초). 완료까지 대기하세요."
  echo ""

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"
  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  source "$CB_COMMON_DIR/cb_try_step.inc.sh"
  # TC 매핑 없이 실행 (스텝별 TC 리포트 훅 비활성)
  export CB_TRY_STEP_SKIP_TC_REPORT=1

  local _cb_img_ids_header_done=0
  _cb_img_append_ids_exports() {
    declare -F cb_append_ids_exports_incremental >/dev/null 2>&1 || return 0
    cb_append_ids_exports_incremental \
      "업로드 이미지 (단계 성공 시 기록)" \
      _cb_img_ids_header_done \
      "$@"
  }

  # 1) 이미지 레코드 생성 (POST)
  create_image_record() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-이미지 정보 생성}"
    local resp rc msg
    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X POST "$DOMAIN/compute/images" -d '{
      "image": {
        "name": "'"$UPLOAD_IMAGE_NAME"'",
        "description": "",
        "diskFormat": "'"$UPLOAD_IMAGE_DISK_FORMAT"'",
        "os": "'"${UPLOAD_IMAGE_OS:-Ubuntu}"'",
        "osVersion": "0",
        "minDisk": 5,
        "minRam": 0,
        "visibility": "public",
        "protected": false,
        "containerFormat": "bare",
        "projectId": "'"$PROJECT_ID"'",
        "sharedProjectIds": []
      }
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi
    UPLOAD_IMAGE_ID=$(safe_jq '.data.image.id // .data.id // .id' "$resp")
    if [[ -z "$UPLOAD_IMAGE_ID" || "$UPLOAD_IMAGE_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "응답에서 이미지 ID를 찾을 수 없습니다" "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$UPLOAD_IMAGE_NAME" "ID" "$UPLOAD_IMAGE_ID" "Disk Format" "$UPLOAD_IMAGE_DISK_FORMAT"
    _cb_img_append_ids_exports UPLOAD_IMAGE_ID UPLOAD_IMAGE_NAME
    return 0
  }

  # 2) 파일 업로드 (PUT, multipart/form-data field=file)
  upload_image_file() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-이미지 파일 업로드}"
    if [[ -z "${UPLOAD_IMAGE_ID:-}" || "$UPLOAD_IMAGE_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "UPLOAD_IMAGE_ID 없음" "이미지 정보 생성 단계를 먼저 완료하세요."
      return 1
    fi
    if [[ ! -f "$UPLOAD_IMAGE_FILE" ]]; then
      cb_step_fail_validate "$tc" "$title" "파일을 찾을 수 없습니다" "$UPLOAD_IMAGE_FILE"
      return 1
    fi

    # multipart 전용 curl 옵션 (JSON Content-Type 제외 — curl -F 가 boundary 설정)
    local -a up_opts=(-s -S -k -L)
    [[ -n "${PROJECT_ID:-}" ]] && up_opts+=(-H "X-Project-Id: $PROJECT_ID")
    [[ -n "${PROVIDER_ID:-}" ]] && up_opts+=(-H "X-Provider-Id: $PROVIDER_ID")
    if [[ -n "${ACCESS_TOKEN:-}" ]]; then
      up_opts+=(-H "Authorization: Bearer $ACCESS_TOKEN")
    elif [[ -n "${AUTH_COOKIE:-}" ]]; then
      up_opts+=(-H "Cookie: $AUTH_COOKIE")
    fi

    local resp rc msg
    UPLOAD_IMAGE_FILE_UPLOADED=0
    echo "⏳ 파일 업로드 중: $(basename "$UPLOAD_IMAGE_FILE") ($(_cb_human_size "$UPLOAD_IMAGE_FILE")) — 완료까지 대기"

    # 대용량 업로드: curl을 백그라운드로 실행하고 공통 폴링 헬퍼로 경과시간 표시
    local _up_out _up_err _up_pid http_code http_response curl_stderr=""
    _up_out=$(mktemp "${TMPDIR:-/tmp}/cb_img_upload.XXXXXX" 2>/dev/null) || {
      cb_step_fail_validate "$tc" "$title" "임시 파일 생성 실패"; return 1; }
    _up_err=$(mktemp 2>/dev/null) || _up_err=""
    "${CURL_PATH:-curl}" "${up_opts[@]}" \
      -X PUT "$DOMAIN/compute/images/${UPLOAD_IMAGE_ID}/file" \
      -F "file=@${UPLOAD_IMAGE_FILE}" \
      -s -L -w $'\n%{http_code}' >"$_up_out" 2>"${_up_err:-/dev/null}" &
    _up_pid=$!

    local _up_interval="${CB_IMAGE_UPLOAD_TICK:-10}" _up_elapsed=0
    local _saved_min_iv="${CB_STEP_POLL_LINE_MIN_INTERVAL-}" _had_min_iv="${CB_STEP_POLL_LINE_MIN_INTERVAL+x}"
    export CB_STEP_POLL_LINE_MIN_INTERVAL="$_up_interval"
    export CB_STEP_POLL_PROGRESS_INDENT="${CB_STEP_POLL_PROGRESS_INDENT:-7}"
    cb_step_poll_progress_init 0
    while kill -0 "$_up_pid" 2>/dev/null; do
      sleep "$_up_interval"
      _up_elapsed=$((_up_elapsed + _up_interval))
      cb_step_poll_progress_maybe_emit 0 "업로드 중" "$_up_elapsed"
    done
    wait "$_up_pid" 2>/dev/null
    # 폴링 환경 복원
    if [[ -n "$_had_min_iv" ]]; then export CB_STEP_POLL_LINE_MIN_INTERVAL="$_saved_min_iv"; else unset CB_STEP_POLL_LINE_MIN_INTERVAL; fi
    unset CB_STEP_POLL_PROGRESS_INDENT 2>/dev/null || true

    http_response=$(<"$_up_out"); rm -f "$_up_out" 2>/dev/null || true
    [[ -n "$_up_err" && -f "$_up_err" ]] && { curl_stderr=$(<"$_up_err"); rm -f "$_up_err" 2>/dev/null || true; }
    http_code=$(printf '%s' "$http_response" | tail -n1)
    resp=$(printf '%s' "$http_response" | sed '$d')
    export SAFE_CURL_HTTP_CODE="$http_code"

    if ! [[ "$http_code" =~ ^2[0-9][0-9]$ ]]; then
      _cb_step_http_stderr_dump_failure "$title" "${http_code:-}" "$resp" "$curl_stderr"
      cb_step_fail_after_safe_curl "$resp"
      local _code="${http_code:-}"
      : "${YELLOW:=}" "${NC:=}"
      echo ""
      if [[ -z "$_code" || "$_code" == "000" || "$_code" =~ ^(502|503|504)$ ]]; then
        echo -e "${YELLOW}⚠️ 서버와의 연결이 끊겼습니다 (HTTP ${_code:-연결 실패}).${NC}"
        echo    "   대용량 파일 업로드 중 서버(게이트웨이) 연결이 종료되었습니다."
      else
        echo -e "${YELLOW}⚠️ 이미지 파일 업로드에 실패했습니다 (HTTP ${_code:-?}).${NC}"
        echo    "   응답이 정상(2xx)이 아니어서 업로드가 완료되지 않았습니다."
      fi
      echo    "   👉 잠시 후 [27] 이미지 업로드를 다시 실행해 주세요."
      echo    "      (반복되면 위 응답 내용과 함께 관리자에게 문의하세요.)"
      echo ""
      return 1
    fi
    _cb_step_emit_poll_target_reached "업로드 완료" "$_up_elapsed"
    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      : "${YELLOW:=}" "${NC:=}"
      echo ""
      echo -e "${YELLOW}⚠️ 이미지 파일 업로드에 실패했습니다 (returnCode ${rc}).${NC}"
      echo    "   👉 잠시 후 [27] 이미지 업로드를 다시 실행해 주세요."
      echo    "      (반복되면 위 응답 내용과 함께 관리자에게 문의하세요.)"
      echo ""
      return 1
    fi
    UPLOAD_IMAGE_FILE_UPLOADED=1
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "File" "$(basename "$UPLOAD_IMAGE_FILE")" "Image ID" "$UPLOAD_IMAGE_ID" \
      "Result" "파일 업로드 완료"
    return 0
  }

  # 3) 이미지 ACTIVE 상태 확인 (GET 폴링) — 업로드·생성 완료 여부
  wait_image_active() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-이미지 ACTIVE 확인}"
    if [[ -z "${UPLOAD_IMAGE_ID:-}" || "$UPLOAD_IMAGE_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "UPLOAD_IMAGE_ID 없음" "이미지 정보 생성 단계를 먼저 완료하세요."
      return 1
    fi
    # 파일 업로드가 실패했으면 ACTIVE가 될 수 없으므로 확인 생략
    if [[ "${UPLOAD_IMAGE_FILE_UPLOADED:-0}" != "1" ]]; then
      cb_step_skip_here "Cause" "파일 업로드 실패" "Action" "ACTIVE 확인 생략" \
        "Note" "업로드 미완료로 이미지가 queued 상태입니다. 다시 업로드하세요."
      return 0
    fi
    local max_sec="${CB_IMAGE_ACTIVE_TIMEOUT:-600}"
    local interval="${CB_IMAGE_ACTIVE_INTERVAL:-10}"
    (( interval < 1 )) && interval=10
    local max_attempts=$(( max_sec / interval ))
    (( max_attempts < 1 )) && max_attempts=1
    local _i elapsed status lstatus

    # 즉시 1회 확인 (업로드 PUT 완료 시 이미 ACTIVE 일 수 있음)
    _cb_step_fetch_image_status "$UPLOAD_IMAGE_ID"
    status="${_CB_STEP_POLL_STATUS:-}"
    lstatus="${status,,}"
    if [[ "$lstatus" == "active" ]]; then
      _cb_step_emit_poll_target_reached "ACTIVE" 0
      cb_step_pass_here
      return 0
    fi

    cb_step_poll_progress_init "$max_sec"
    for (( _i=1; _i<=max_attempts; _i++ )); do
      sleep "$interval"
      elapsed=$(( _i * interval ))
      _cb_step_fetch_image_status "$UPLOAD_IMAGE_ID"
      status="${_CB_STEP_POLL_STATUS:-}"
      lstatus="${status,,}"
      cb_step_poll_progress_maybe_emit "$((max_sec - elapsed))" "${status:-}" "$elapsed"

      if [[ "$lstatus" == "active" ]]; then
        _cb_step_emit_poll_target_reached "ACTIVE" "$elapsed"
        _cb_step_poll_maybe_sync_curl_auth 1 || true
        cb_step_pass_here
        return 0
      fi
      if [[ "$lstatus" == "error" || "$lstatus" == "killed" || "$lstatus" == "deleted" ]]; then
        cb_step_fail_validate_here "이미지 오류 상태: $status"
        return 1
      fi
    done

    cb_step_fail_validate_here "ACTIVE 상태 대기 실패 (마지막 상태: ${status:-?}, ${max_sec}초 타임아웃)"
    return 1
  }

  UPLOAD_IMAGE_FILE_UPLOADED=0
  echo "▶ 이미지 업로드 실행 중 — cb_upload_image.sh"
  ui_divider thick
  echo ""
  echo " • 파일 : $UPLOAD_IMAGE_FILE"
  echo " • 이름 : $UPLOAD_IMAGE_NAME"
  echo " • 형식 : $UPLOAD_IMAGE_DISK_FORMAT"
  echo ""

  try_step "-" "이미지 정보 생성" create_image_record
  try_step "-" "이미지 파일 업로드" upload_image_file
  try_step "-" "이미지 ACTIVE 확인" wait_image_active

  unset CB_TRY_STEP_SKIP_TC_REPORT

  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_IMAGE_UPLOAD" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
}
