#!/bin/bash
# Contrabass 이미지 업로드 — config/image 파일 선택 후 생성·업로드·ACTIVE 확인

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CB_SCRIPT_ROOT="${CB_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CB_ROOT="${CB_ROOT:-$(dirname "$(dirname "$CB_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CB_ROOT/scripts/common}"
IDS_FILE="${IDS_FILE:-${CB_CONFIG_DIR:-$CB_ROOT/config}/ids/ids.contrabass.env}"
CB_IMAGE_DIR="${CB_IMAGE_DIR:-${CB_CONFIG_DIR:-$CB_ROOT/config}/image}"
CB_CREATE_TITLE_IMAGE_UPLOAD="이미지 업로드"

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

# 업로드 실패 시 재시도 안내
_cb_img_upload_retry_hint() {
  : "${YELLOW:=}" "${NC:=}"
  echo ""
  echo -e "${YELLOW}⚠️ $1${NC}"
  [[ -n "${2:-}" ]] && echo "   $2"
  echo "   👉 잠시 후 [27] 이미지 업로드를 다시 실행해 주세요."
  echo "      (반복되면 위 응답 내용과 함께 관리자에게 문의하세요.)"
  echo ""
}

# curl --progress-bar 출력에서 마지막 전송 퍼센트(정수)를 추출
_cb_img_upload_latest_percent() {
  local progress_file="$1"
  [[ -s "$progress_file" ]] || return 0
  awk 'BEGIN { RS="\r" }
    match($0, /[0-9]+([.][0-9]+)?%/) {
      value=substr($0, RSTART, RLENGTH)
      sub(/%$/, "", value)
      percent=int(value)
    }
    END { if (percent != "") print percent }
  ' "$progress_file" 2>/dev/null
}

# 진행률 문자열을 제외하고 curl 자체 오류만 추출
_cb_img_upload_curl_error() {
  local progress_file="$1"
  [[ -s "$progress_file" ]] || return 0
  tr '\r' '\n' < "$progress_file" 2>/dev/null | awk '/^curl: \([0-9]+\)/'
}

# 업로드 응답이 공통 인증 갱신 대상이면 0
_cb_img_upload_auth_error() {
  local http_code="${1:-}" return_code="${2:-}"
  [[ "$http_code" == "401" || "$http_code" == "403" ]] && return 0
  case "$return_code" in
    401|403|603|604|612) return 0 ;;
  esac
  return 1
}

# config/image 파일 조회·선택 → UPLOAD_IMAGE_* 설정 (0=완료, 2=취소)
_cb_select_image_file() {
  local -a files=()
  local f

  if [[ ! -d "$CB_IMAGE_DIR" ]]; then
    : "${CYAN:=}" "${NC:=}"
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
  for f in "$CB_IMAGE_DIR"/*.{qcow2,img,raw,iso,vmdk,vhd,vhdx}; do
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
  for ((i = 0; i < ${#files[@]}; i++)); do
    name="$(basename "${files[$i]}")"
    size="$(_cb_human_size "${files[$i]}")"
    printf "  ${CYAN}[%d]${NC} %-40s  (%s)\n" "$((i + 1))" "$name" "$size"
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
        if ((choice >= 1 && choice <= ${#files[@]})); then
          idx=$((choice - 1))
          UPLOAD_IMAGE_FILE="${files[$idx]}"
          break
        fi
        echo "❌ 1-${#files[@]} 범위로 입력하세요."
        ;;
    esac
  done

  # 이름은 prefix + OS(소문자) + 시각 (입력 없음)
  local prefix ts os_name
  prefix="$(cb_res_prefix)"
  UPLOAD_IMAGE_OS="${UPLOAD_IMAGE_OS:-Ubuntu}"
  os_name="${UPLOAD_IMAGE_OS,,}"
  ts="$(date +%y%m%d%H%M)"
  UPLOAD_IMAGE_NAME="${prefix}${os_name}-${ts}"
  UPLOAD_IMAGE_DISK_FORMAT="$(_cb_image_disk_format "$(basename "$UPLOAD_IMAGE_FILE")")"
  return 0
}

# IMAGE_ID/NAME 를 env.sh 에 등록 (스크립트에서 사용)
_cb_register_image_to_env() {
  local id="${1:-}" name="${2:-}"
  local env_file="${ENV_FILE:-${TOKEN_ENV_FILE:-${CB_CONFIG_DIR:-$CB_ROOT/config}/env.sh}}"

  [[ -z "$id" || "$id" == "null" ]] && return 1
  [[ -z "$name" ]] && name="$id"

  if ! declare -F _write_env_vars_flush >/dev/null 2>&1; then
    if [[ -f "$CB_ROOT/config/env_setup.sh" || -f "${CB_CONFIG_DIR:-}/env_setup.sh" ]]; then
      # shellcheck source=/dev/null
      source "${CB_CONFIG_DIR:-$CB_ROOT/config}/env_setup.sh"
    fi
  fi

  if declare -F _write_env_vars_flush >/dev/null 2>&1; then
    ENV_FILE="$env_file" _write_env_vars_flush IMAGE_ID "$id" IMAGE_NAME "$name" || return 1
  elif declare -F _upsert_env_var_in_file >/dev/null 2>&1; then
    _upsert_env_var_in_file "$env_file" "IMAGE_ID" "$id" "false" || return 1
    _upsert_env_var_in_file "$env_file" "IMAGE_NAME" "$name" "false" || return 1
    # shellcheck source=/dev/null
    source "$env_file" 2>/dev/null || true
  else
    echo "❌ env.sh 에 IMAGE 를 등록할 수 없습니다 (env_setup 미로드)."
    return 1
  fi

  export IMAGE_ID="$id"
  export IMAGE_NAME="$name"
  echo ""
  echo "→ env.sh에 IMAGE_ID, IMAGE_NAME 반영됨"
  echo "   IMAGE_NAME : $name"
  echo "   IMAGE_ID   : $id"
  return 0
}

# 업로드 성공 후 env 등록 여부 확인
_cb_ask_register_uploaded_image() {
  local id="${1:-}" name="${2:-}"
  local ans=""

  echo ""
  : "${YELLOW:=}" "${CYAN:=}" "${NC:=}"
  echo -e "${YELLOW}이미지 업로드가 완료되었습니다.${NC}"
  echo -e "이 이미지를 스크립트용 env(IMAGE_ID / IMAGE_NAME)에 등록할까요?"
  echo -e "  Name : ${CYAN}${name}${NC}"
  echo -e "  ID   : ${CYAN}${id}${NC}"
  echo ""
  while true; do
    cb_step_read_prompt "등록할까요? (y/n) > " ans
    ans="${ans//[[:space:]]/}"
    ans="${ans,,}"
    case "$ans" in
      y|yes)
        _cb_register_image_to_env "$id" "$name"
        return $?
        ;;
      n|no)
        echo "→ env 등록을 건너뛰었습니다. (필요하면 환경 설정의 이미지 선택에서 등록할 수 있습니다.)"
        return 0
        ;;
      *)
        echo "❌ y 또는 n 을 입력하세요."
        ;;
    esac
  done
}

# 이미지 업로드 화면 헤더 (메인 메뉴 잔상 제거)
_cb_upload_image_paint_header() {
  clear
  if declare -F print_header >/dev/null 2>&1; then
    print_header
  fi
  local env_label="-"
  if declare -F ui_auth_context_label >/dev/null 2>&1; then
    env_label="$(ui_auth_context_label)"
  fi
  echo -e "📍 제품: ${PRODUCT:-CONTRABASS} ｜ 환경: ${env_label} ｜ 메인 메뉴 ｜ 이미지 업로드"
  if declare -F ui_divider >/dev/null 2>&1; then
    ui_divider thin
  fi
  echo ""
}

# 이미지 업로드 시나리오
upload_contrabass_image() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/create/cb_upload_image_${TIMESTAMP}.log"

  _cb_upload_image_paint_header

  if [[ -z "${PROJECT_ID:-}" ]]; then
    echo ""
    echo "❌ PROJECT_ID 가 설정되지 않았습니다. [21] 환경 설정에서 프로젝트를 선택하세요."
    sleep 2
    return 0
  fi

  UPLOAD_IMAGE_FILE="" UPLOAD_IMAGE_NAME="" UPLOAD_IMAGE_DISK_FORMAT="" UPLOAD_IMAGE_OS=""
  UPLOAD_IMAGE_ID="" UPLOAD_IMAGE_FILE_UPLOADED=0 UPLOAD_IMAGE_READY=0
  _cb_select_image_file || return 0

  _cb_upload_image_paint_header
  echo "ℹ️ 대용량 파일은 업로드에 시간이 소요됩니다 (약 1GB당 1분 30초). 완료까지 대기하세요."
  echo ""

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"
  cb_step_log_open "$LOG_FILE" stderr

  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()

  source "$CB_COMMON_DIR/cb_try_step.inc.sh"
  export CB_TRY_STEP_SKIP_TC_REPORT=1

  local _cb_img_ids_header_done=0
  _cb_img_append_ids_exports() {
    declare -F cb_append_ids_exports_incremental >/dev/null 2>&1 || return 0
    cb_append_ids_exports_incremental \
      "업로드 이미지 (단계 성공 시 기록)" \
      _cb_img_ids_header_done \
      "$@"
  }

  # 이미지 레코드 생성 (POST)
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
        "minDisk": 0,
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
      cb_step_fail_validate "$tc" "$title" "응답에서 이미지 ID를 찾을 수 없습니다" \
        "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${rc:-200}"
      return 1
    fi
    cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Name" "$UPLOAD_IMAGE_NAME" "ID" "$UPLOAD_IMAGE_ID" "Disk Format" "$UPLOAD_IMAGE_DISK_FORMAT"
    _cb_img_append_ids_exports UPLOAD_IMAGE_ID UPLOAD_IMAGE_NAME
    return 0
  }

  # 파일 업로드 (PUT multipart/form-data, field=file)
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

    local _token_mode=1 _token_update_reported=0
    if declare -F contrabass_cookie_auth_active >/dev/null 2>&1 && contrabass_cookie_auth_active; then
      _token_mode=0
    elif ! TOKEN_QUIET=1 CB_COMMON_QUIET=1 cb_ensure_token_and_curl_opts refresh_or_issue; then
      cb_step_fail_validate "$tc" "$title" "업로드용 토큰 갱신 실패" \
        "파일 전송을 시작하지 않았습니다."
      return 1
    else
      echo "🔐 업로드용 토큰 갱신 완료"
      echo ""
    fi

    local resp rc msg http_code http_response curl_stderr="" curl_exit=0
    local _up_out _up_err _up_pid _up_started _up_elapsed _up_percent _up_bucket _up_last_bucket
    local _upload_token_before=""
    local _attempt=1 _max_attempts=2 _i _n _o _has_L
    local -a up_opts=()

    UPLOAD_IMAGE_FILE_UPLOADED=0
    while ((_attempt <= _max_attempts)); do
      # 최신 인증 값에서 multipart 전용 옵션 구성 (boundary는 curl --form이 설정)
      up_opts=()
      _i=0
      _n=${#CURL_OPTS[@]}
      while ((_i < _n)); do
        if [[ "${CURL_OPTS[$_i]}" == "-H" && "${CURL_OPTS[$((_i + 1))]:-}" =~ ^[Cc]ontent-[Tt]ype: ]]; then
          _i=$((_i + 2))
          continue
        fi
        up_opts+=("${CURL_OPTS[$_i]}")
        _i=$((_i + 1))
      done
      ((${#up_opts[@]} == 0)) && up_opts=(-ks)
      _has_L=0
      for _o in "${up_opts[@]}"; do
        [[ "$_o" == "-L" || "$_o" == "--location" ]] && _has_L=1
      done
      ((_has_L == 0)) && up_opts+=(-L)
      up_opts+=(--no-silent --progress-bar)

      _up_out=$(mktemp "${TMPDIR:-/tmp}/cb_img_upload.XXXXXX" 2>/dev/null) || {
        cb_step_fail_validate "$tc" "$title" "임시 파일 생성 실패"
        return 1
      }
      _up_err=$(mktemp "${TMPDIR:-/tmp}/cb_img_upload_progress.XXXXXX" 2>/dev/null) || {
        rm -f "$_up_out" 2>/dev/null || true
        cb_step_fail_validate "$tc" "$title" "임시 파일 생성 실패"
        return 1
      }

      _upload_token_before="${ACCESS_TOKEN:-}"
      _up_started=$(date +%s)
      _up_elapsed=0
      _up_last_bucket=0
      if ((_attempt > 1)); then
        printf '⏳ 파일 업로드 재시도 중: %s (%s)\n' \
          "$(basename "$UPLOAD_IMAGE_FILE")" "$(_cb_human_size "$UPLOAD_IMAGE_FILE")"
      else
        printf '⏳ 파일 업로드 중: %s (%s)\n' \
          "$(basename "$UPLOAD_IMAGE_FILE")" "$(_cb_human_size "$UPLOAD_IMAGE_FILE")"
      fi
      printf '   %3d%% · %d초 경과\n' 0 0

      "${CURL_PATH:-curl}" "${up_opts[@]}" \
        -X PUT "$DOMAIN/compute/images/${UPLOAD_IMAGE_ID}/file" \
        --form "file=@${UPLOAD_IMAGE_FILE}" \
        -w $'\n%{http_code}' >"$_up_out" 2>"$_up_err" &
      _up_pid=$!

      while kill -0 "$_up_pid" 2>/dev/null; do
        sleep 1
        _up_elapsed=$(( $(date +%s) - _up_started ))
        _up_percent=$(_cb_img_upload_latest_percent "$_up_err")
        if [[ "$_up_percent" =~ ^[0-9]+$ ]]; then
          _up_bucket=$(((_up_percent / 10) * 10))
          if ((_up_bucket > _up_last_bucket && _up_bucket < 100)); then
            printf '   %3d%% · %d초 경과\n' "$_up_bucket" "$_up_elapsed"
            _up_last_bucket="$_up_bucket"
          fi
        fi
      done
      if wait "$_up_pid" 2>/dev/null; then
        curl_exit=0
      else
        curl_exit=$?
      fi
      _up_elapsed=$(( $(date +%s) - _up_started ))
      if ((curl_exit == 0)); then
        printf '   %3d%% · %d초 경과\n' 100 "$_up_elapsed"
      else
        _up_percent=$(_cb_img_upload_latest_percent "$_up_err")
        if [[ "$_up_percent" =~ ^[0-9]+$ ]]; then
          _up_bucket=$(((_up_percent / 10) * 10))
          if ((_up_bucket > _up_last_bucket && _up_bucket < 100)); then
            printf '   %3d%% · %d초 경과\n' "$_up_bucket" "$_up_elapsed"
          fi
        fi
      fi

      http_response=$(<"$_up_out")
      curl_stderr=$(_cb_img_upload_curl_error "$_up_err")
      rm -f "$_up_out" "$_up_err" 2>/dev/null || true
      http_code=$(printf '%s' "$http_response" | tail -n1)
      resp=$(printf '%s' "$http_response" | sed '$d')
      rc=$(safe_jq '.returnCode // empty' "$resp")
      msg=$(safe_jq '.message // .data.message // empty' "$resp")
      export SAFE_CURL_HTTP_CODE="$http_code"

      if ((_token_mode)); then
        cb_reload_env_and_curl_opts
        if [[ -n "$_upload_token_before" && "${ACCESS_TOKEN:-}" != "$_upload_token_before" && \
              "$_token_update_reported" == "0" ]]; then
          echo ""
          echo "🔐 업로드 중 백그라운드 토큰 갱신 확인"
          echo "   새 토큰은 다음 API 요청부터 적용됩니다."
          _token_update_reported=1
        fi
      fi

      if ((_token_mode)) && _cb_img_upload_auth_error "$http_code" "$rc" && \
          ((_attempt < _max_attempts)); then
        if ! [[ "$http_code" =~ ^2[0-9][0-9]$ ]]; then
          _cb_step_http_stderr_dump_failure "$title" "${http_code:-}" "$resp" "$curl_stderr"
        fi
        echo ""
        echo "⚠️ 업로드 응답에서 인증 오류가 확인되었습니다."
        echo "   HTTP: ${http_code:-?} | returnCode: ${rc:--}"
        echo "🔄 토큰 갱신 후 파일 업로드를 한 번 재시도합니다."
        echo ""
        if ! TOKEN_QUIET=1 CB_COMMON_QUIET=1 cb_ensure_token_and_curl_opts refresh_or_issue; then
          cb_step_fail_validate "$tc" "$title" "업로드 재시도용 토큰 갱신 실패"
          _cb_img_upload_retry_hint "이미지 파일 업로드에 실패했습니다 (인증 갱신 실패)."
          return 1
        fi
        ((_attempt++))
        continue
      fi

      if ((curl_exit != 0)) || ! [[ "$http_code" =~ ^2[0-9][0-9]$ ]]; then
        _cb_step_http_stderr_dump_failure "$title" "${http_code:-}" "$resp" "$curl_stderr"
        cb_step_fail_after_safe_curl "$resp"
        if [[ -z "$http_code" || "$http_code" == "000" || "$http_code" =~ ^(502|503|504)$ ]]; then
          _cb_img_upload_retry_hint \
            "서버와의 연결이 끊겼습니다 (HTTP ${http_code:-연결 실패})." \
            "대용량 파일 업로드 중 서버(게이트웨이) 연결이 종료되었습니다."
        else
          _cb_img_upload_retry_hint \
            "이미지 파일 업로드에 실패했습니다 (HTTP ${http_code:-?})." \
            "응답이 정상(2xx)이 아니어서 업로드가 완료되지 않았습니다."
        fi
        return 1
      fi

      if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
        cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
        _cb_img_upload_retry_hint "이미지 파일 업로드에 실패했습니다 (returnCode ${rc})."
        return 1
      fi

      _cb_step_emit_poll_target_reached "업로드 완료" "$_up_elapsed"
      echo ""
      UPLOAD_IMAGE_FILE_UPLOADED=1
      cb_step_emit_create_result_pass "$tc" "$title" "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
        "File" "$(basename "$UPLOAD_IMAGE_FILE")" "Image ID" "$UPLOAD_IMAGE_ID" \
        "Result" "파일 업로드 완료"
      return 0
    done

    return 1
  }

  # 이미지 ACTIVE 상태 확인 (GET 폴링)
  wait_image_active() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-이미지 ACTIVE 확인}"
    if [[ -z "${UPLOAD_IMAGE_ID:-}" || "$UPLOAD_IMAGE_ID" == "null" ]]; then
      cb_step_fail_validate "$tc" "$title" "UPLOAD_IMAGE_ID 없음" "이미지 정보 생성 단계를 먼저 완료하세요."
      return 1
    fi
    if [[ "${UPLOAD_IMAGE_FILE_UPLOADED:-0}" != "1" ]]; then
      cb_step_skip_here "Cause" "파일 업로드 실패" "Action" "ACTIVE 확인 생략" \
        "Note" "업로드 미완료로 이미지가 queued 상태입니다. 다시 업로드하세요."
      return 0
    fi

    local max_sec="${CB_IMAGE_ACTIVE_TIMEOUT:-600}"
    local interval="${CB_IMAGE_ACTIVE_INTERVAL:-10}"
    ((interval < 1)) && interval=10
    local max_attempts=$((max_sec / interval))
    ((max_attempts < 1)) && max_attempts=1
    local _i elapsed=0 status lstatus

    cb_step_poll_progress_init "$max_sec"
    for ((_i = 0; _i <= max_attempts; _i++)); do
      if ((_i > 0)); then
        sleep "$interval"
        elapsed=$((_i * interval))
      fi
      _cb_step_fetch_image_status "$UPLOAD_IMAGE_ID"
      status="${_CB_STEP_POLL_STATUS:-}"
      lstatus="${status,,}"
      ((_i > 0)) && cb_step_poll_progress_maybe_emit "$((max_sec - elapsed))" "${status:-}" "$elapsed"

      if [[ "$lstatus" == "active" ]]; then
        _cb_step_emit_poll_target_reached "ACTIVE" "$elapsed"
        _cb_step_poll_maybe_sync_curl_auth 1 || true
        UPLOAD_IMAGE_READY=1
        cb_step_emit_verify_result_pass "$tc" "$title" \
          "Name" "$UPLOAD_IMAGE_NAME" \
          "ID" "$UPLOAD_IMAGE_ID" \
          "Status" "$status" \
          "Result" "이미지 사용 가능"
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

  echo "▶ 이미지 업로드 실행 중 — cb_upload_image.sh"
  ui_divider thick
  echo ""
  echo " • 파일 : $UPLOAD_IMAGE_FILE"
  echo " • 이름 : $UPLOAD_IMAGE_NAME"
  echo " • 형식 : $UPLOAD_IMAGE_DISK_FORMAT"
  echo ""

  try_step "-" "이미지 정보 생성" create_image_record
  # 생성 실패 시 업로드·ACTIVE는 의미 없으므로 생략 (try_step은 항상 0 반환)
  if [[ -n "${UPLOAD_IMAGE_ID:-}" && "$UPLOAD_IMAGE_ID" != "null" ]]; then
    try_step "-" "이미지 파일 업로드" upload_image_file
    try_step "-" "이미지 ACTIVE 확인" wait_image_active
  fi

  unset CB_TRY_STEP_SKIP_TC_REPORT
  cb_step_log_finish_with_summary "$script_start_time" "$run_started_compact" "$CB_CREATE_TITLE_IMAGE_UPLOAD" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"

  if [[ "${UPLOAD_IMAGE_READY:-0}" == "1" && -n "${UPLOAD_IMAGE_ID:-}" && "$UPLOAD_IMAGE_ID" != "null" ]]; then
    _cb_ask_register_uploaded_image "$UPLOAD_IMAGE_ID" "$UPLOAD_IMAGE_NAME"
  fi
}
