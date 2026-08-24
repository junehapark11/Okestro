# GET …/block-storage/storage-back-end 조회·스토리지 백엔드 선택
# → STORAGE_BACKEND_NAME (미지정/자동선택 시 빈 값 "")

[[ "${CB_SELECT_BACKEND_INC_LOADED:-}" == "true" ]] && return 0
CB_SELECT_BACKEND_INC_LOADED=true

# tty UI 여부
_cb_backend_is_tty_ui() {
  [[ "${CB_STEP_LOG_TEE_ACTIVE:-}" == "1" && -w /dev/tty ]]
}

_cb_backend_print() {
  if _cb_backend_is_tty_ui; then
    # shellcheck disable=SC2059
    printf "$@" >/dev/tty
    return 0
  fi
  # shellcheck disable=SC2059
  printf "$@"
}

_cb_backend_echo() {
  if _cb_backend_is_tty_ui; then
    printf '%s\n' "$@" >/dev/tty
    return 0
  fi
  printf '%s\n' "$@"
}

_cb_backend_read_prompt() {
  local prompt="$1" var="${2:-REPLY}"
  if declare -f cb_step_read_prompt &>/dev/null; then
    cb_step_read_prompt "$prompt" "$var"
  elif _cb_backend_is_tty_ui; then
    printf '%s' "$prompt" >/dev/tty
    IFS= read -r "$var" </dev/tty
  else
    read -rp "$prompt" "$var"
  fi
}

_CB_BACKEND_INC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_CB_BACKEND_OK_SLEEP=1.5
_CB_BACKEND_COMMON_DIR="$(cd "$_CB_BACKEND_INC_DIR/../../common" && pwd)"
# shellcheck source=/dev/null
source "$_CB_BACKEND_COMMON_DIR/cb_storage_backend.inc.sh"

_cb_backend_ensure_select_http() {
  declare -f _cb_select_check_api_response &>/dev/null && return 0
  if [[ -f "$_CB_BACKEND_INC_DIR/cb_select_http.inc.sh" ]]; then
    source "$_CB_BACKEND_INC_DIR/cb_select_http.inc.sh"
    return 0
  fi
  if [[ -n "${CB_MENU_DIR:-}" && -f "$CB_MENU_DIR/cb_select_http.inc.sh" ]]; then
    source "$CB_MENU_DIR/cb_select_http.inc.sh"
    return 0
  fi
  if [[ -n "${CB_SCRIPT_ROOT:-}" && -f "$CB_SCRIPT_ROOT/menu/cb_select_http.inc.sh" ]]; then
    source "$CB_SCRIPT_ROOT/menu/cb_select_http.inc.sh"
    return 0
  fi
}
_cb_backend_ensure_select_http

_cb_select_backend_maybe_reload_env() {
  [[ -n "${SCRIPT_DIR:-}" ]] || return 0
  local envf
  envf="$(dirname "$SCRIPT_DIR")/common/env.sh"
  [[ -f "$envf" ]] || return 0
  local _sp="${PROVIDER_ID:-}" _sj="${PROJECT_ID:-}"
  # shellcheck source=/dev/null
  source "$envf"
  [[ -n "$_sp" ]] && export PROVIDER_ID="$_sp"
  [[ -n "$_sj" ]] && export PROJECT_ID="$_sj"
}

_cb_backend_use_auto_and_return() {
  export STORAGE_BACKEND_NAME=""
  echo "[OK] 스토리지 백엔드: 미지정"
  sleep "$_CB_BACKEND_OK_SLEEP"
}

_cb_backend_prompt_empty_list() {
  echo ""
  echo "⚠️ 조회된 스토리지 백엔드가 없습니다."
  echo ""
  echo "   계속 진행하면 볼륨 생성 시 사용 가능한 백엔드에 자동 배치됩니다."
  echo ""
  echo "   [1] 계속 진행 (자동선택)"
  echo "   [b] 가용성 존 선택으로 돌아가기"
  echo "   [0] 환경 설정 메뉴로 돌아가기"
  echo ""
  local bk_choice
  while true; do
    _cb_backend_read_prompt "Select (1 / b / 0) > " bk_choice
    case "$bk_choice" in
      1|"")
        _cb_backend_use_auto_and_return
        return 0
        ;;
      b|B)
        return 4
        ;;
      0)
        return 5
        ;;
      *)
        echo "❌ 1, b, 0 중 하나를 입력하세요."
        sleep 0.9
        printf '\033[2A\033[J'
        ;;
    esac
  done
}

# 스토리지 백엔드 선택 (0 성공, 1 실패, 4→가용성존 선택, 5→환경 설정)
select_storage_backend_for_instances() {
  local count
  local -a backend_names=()
  local -a backend_states=()
  local bk_cookie

  # 배치: env 스토리지 백엔드만 검증
  if [[ "${CB_BATCH_CREATE_RESOURCES:-}" == "1" ]]; then
    if [[ -n "${STORAGE_BACKEND_NAME:-}" && "$STORAGE_BACKEND_NAME" != "null" ]]; then
      if cb_storage_backend_exists "$STORAGE_BACKEND_NAME"; then
        echo "[BATCH] STORAGE_BACKEND_NAME: 확인됨 ($STORAGE_BACKEND_NAME)"
        return 0
      fi
      echo "❌ 배치 모드: 현재 존재하지 않거나 확인할 수 없는 STORAGE_BACKEND_NAME입니다. ($STORAGE_BACKEND_NAME)"
      return 1
    fi
    echo "[BATCH] STORAGE_BACKEND_NAME: 미지정"
    return 0
  fi

  _cb_select_backend_maybe_reload_env
  _cb_backend_ensure_select_http

  if [[ -z "${DOMAIN:-}" ]]; then
    echo "❌ DOMAIN이 설정되지 않았습니다."
    return 1
  fi
  bk_cookie="${AUTH_COOKIE:-${COOKIE_HEADER:-}}"
  if [[ -z "${ACCESS_TOKEN:-}" && -z "$bk_cookie" ]]; then
    echo "❌ ACCESS_TOKEN 또는 AUTH_COOKIE/COOKIE_HEADER가 필요합니다."
    return 1
  fi

  : "${BLUE:=}" "${CYAN:=}" "${NC:=}"

  if declare -F _cb_print_selected_resources_summary &>/dev/null; then
    _cb_print_selected_resources_summary storage_backend 1
  fi

  echo "⏳ 스토리지 백엔드 목록 조회 중..."

  if ! cb_storage_backend_fetch_names; then
    if [[ "${CB_STORAGE_BACKEND_LOOKUP_HTTP:-}" =~ ^2[0-9][0-9]$ ]]; then
      echo ""
      echo "❌ Storage Backend API 응답에서 목록을 해석할 수 없습니다."
      echo ""
      _cb_backend_read_prompt "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
      return 3
    fi
    local api_resp="${CB_STORAGE_BACKEND_LOOKUP_RESPONSE:-}"$'\n'"${CB_STORAGE_BACKEND_LOOKUP_HTTP:-000}"
    _cb_select_check_api_response api_resp "$JQ_CMD" || return $?
    return 3
  fi

  local backend_name backend_state
  while IFS=$'\t' read -r backend_name backend_state; do
    [[ -z "$backend_name" || "$backend_name" == "null" ]] && continue
    backend_names+=("$backend_name")
    backend_states+=("${backend_state:-unknown}")
  done <<< "$CB_STORAGE_BACKENDS_TSV"

  count=${#backend_names[@]}

  if [[ $count -eq 0 ]]; then
    _cb_backend_prompt_empty_list
    return $?
  fi

  _cb_backend_echo "🔎 선택 가능한 스토리지 백엔드 목록"
  _cb_backend_echo ""
  _cb_backend_print "  ${CYAN}[1]${NC} 백엔드 미지정 (기본값)\\n"

  local i
  for ((i=0; i<count; i++)); do
    local idx=$((i + 2))
    local bname="${backend_names[$i]}"
    local bstate="${backend_states[$i]^^}"
    _cb_backend_print "  ${CYAN}[%d]${NC} %s (상태: %s)\\n" "$idx" "$bname" "$bstate"
  done

  _cb_backend_echo ""
  _cb_backend_print "  ${CYAN}[b]${NC} 가용성 존 선택으로 돌아가기\\n"
  _cb_backend_print "  ${CYAN}[0]${NC} 환경 설정 메뉴로 돌아가기\\n"
  _cb_backend_echo ""

  local choice num_idx
  while true; do
    _cb_backend_read_prompt "Select (1~$((count + 1)) / b / 0) > " choice
    choice="${choice//[[:space:]]/}"
    case "$choice" in
      1|"")
        _cb_backend_use_auto_and_return
        return 0
        ;;
      b|B)
        return 4
        ;;
      0)
        return 5
        ;;
      *)
        if [[ "$choice" =~ ^[0-9]+$ ]]; then
          num_idx=$((choice - 2))
          if [[ $num_idx -ge 0 && $num_idx -lt $count ]]; then
            export STORAGE_BACKEND_NAME="${backend_names[$num_idx]}"
            echo "[OK] 선택된 스토리지 백엔드: ${STORAGE_BACKEND_NAME} (상태: ${backend_states[$num_idx]^^})"
            sleep "$_CB_BACKEND_OK_SLEEP"
            return 0
          fi
        fi
        echo "❌ 올바른 번호를 입력하세요 (1~$((count + 1)), b, 0)."
        sleep 0.9
        printf '\033[2A\033[J'
        ;;
    esac
  done
}
