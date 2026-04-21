#!/bin/bash
# CEPH (SDS+) 메인·메뉴 (ceph_common / ceph_* 모듈·ceph_rgw_ports.sh 와 함께 사용)

export CEPH_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CEPH_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$CEPH_SCRIPT_DIR")")}"
LOG_ROOT="${LOG_ROOT:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/logs}"

_ceph_lib() { printf '%s' "${LIB_ROOT:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/lib}"; }

_CEPH_LIB="$(_ceph_lib)"
if [[ -f "$_CEPH_LIB/logger.sh" ]]; then
  # shellcheck source=/dev/null
  source "$_CEPH_LIB/logger.sh"
fi
unset _CEPH_LIB

export TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-$CEPH_ROOT/config/env.sh}"
export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$LOG_ROOT/token_daemon_ceph.pid}"
export TOKEN_CLI="${TOKEN_CLI:-$(_ceph_lib)/token_cli.sh}"

# lib/token.sh 데몬 래퍼 — main.sh 의 _run_ceph_product 등에서 사용
start_ceph_token_daemon() {
  if [[ -n "${TOKEN_REFRESH_PID:-}" ]] && kill -0 "$TOKEN_REFRESH_PID" 2>/dev/null; then
    token_print_already_running "$TOKEN_REFRESH_PID"
    return 0
  fi
  start_token_daemon
}

stop_ceph_token_daemon() {
  if [[ -z "${TOKEN_REFRESH_PID:-}" ]] && [[ -f "$LOG_ROOT/token_daemon_ceph.pid" ]]; then
    TOKEN_REFRESH_PID=$(cat "$LOG_ROOT/token_daemon_ceph.pid" 2>/dev/null)
  fi
  stop_token_daemon "$LOG_ROOT" "token_cli.sh daemon"
}

if [[ -f "$(_ceph_lib)/ui.sh" ]]; then
  # shellcheck source=/dev/null
  source "$(_ceph_lib)/ui.sh"
fi
: "${CYAN:=}${NC:=}${PURPLE:=}${BOLD:=}${LIGHT_CYAN:=}${BLUE:=}${YELLOW:=}"

# cb_main / cb_create_menu 와 동일: 📍 제품 … ｜ 환경 … ｜ 화면명
_ceph_menu_title_line() {
  local screen="$1"
  echo -e "📍 제품: ${PRODUCT:-"CEPH (SDS+)"} ｜ 환경: $(ui_auth_context_label) ｜ $screen"
}

_ceph_exit_test() {
  export SUPPRESS_CLEANUP_MESSAGE=1
  exit 0
}

# ceph_common 없이 JQ_CMD 만 필요할 때 (예: select_ceph_provider)
_ceph_ensure_jq_cmd() {
  [[ -n "${JQ_CMD:-}" ]] && return 0
  local _l
  _l="$(_ceph_lib)"
  if [[ -f "$_l/http.sh" ]]; then
    # shellcheck source=/dev/null
    source "$_l/http.sh"
  fi
  if declare -f resolve_jq_cmd &>/dev/null; then
    resolve_jq_cmd "$CEPH_ROOT"
  elif [[ -n "${JQ_PATH:-}" ]]; then
    JQ_CMD="$JQ_PATH"
  elif command -v jq >/dev/null 2>&1; then
    JQ_CMD="jq"
  elif [[ -f "$CEPH_ROOT/jq" ]]; then
    JQ_CMD="$CEPH_ROOT/jq"
    chmod +x "$JQ_CMD" 2>/dev/null
  else
    JQ_CMD="jq"
  fi
}

_ceph_ensure_token_helpers() {
  declare -f get_jwt_claim &>/dev/null && return 0
  local _l="$(_ceph_lib)"
  [[ -f "$_l/token.sh" ]] || return 0
  unset LIB_TOKEN_LOADED
  # shellcheck source=/dev/null
  source "$_l/token.sh"
}

# shellcheck source=ceph_rgw_ports.sh
[[ -f "$CEPH_SCRIPT_DIR/ceph_rgw_ports.sh" ]] && source "$CEPH_SCRIPT_DIR/ceph_rgw_ports.sh"

# 메인 화면 환경 블록: 솔루션 VERSION + DOMAIN
_ceph_print_current_env() {
  if ! declare -f fetch_installed_solution_version &>/dev/null; then
    local _ver_lib="$(_ceph_lib)"
    [[ -f "$_ver_lib/solution_version.sh" ]] && source "$_ver_lib/solution_version.sh"
  fi
  local sv=""
  if declare -f fetch_installed_solution_version &>/dev/null; then
    sv="$(fetch_installed_solution_version CEPH 2>/dev/null || true)"
    [[ -z "$sv" ]] && sv="$(fetch_installed_solution_version CONTRABASS 2>/dev/null || true)"
  fi
  [[ -z "$sv" ]] && sv="(조회 실패)"
  local _ver_disp="$sv"
  if [[ "$sv" != "(조회 실패)" && "$sv" != v* ]]; then
    _ver_disp="v${sv}"
  fi
  if [[ "$sv" == "(조회 실패)" && -n "${SCRIPT_VERSION:-}" ]]; then
    _ver_disp="v${SCRIPT_VERSION#v}"
  fi
  local domain_display="${CEPH_DOMAIN:-${DOMAIN:-}}"
  echo ""
  echo "📌 테스트 환경 정보"
  printf '  • %-10s : ' "VERSION"
  echo -e "${PURPLE}${_ver_disp}${NC}"
  printf '  • %-10s : ' "DOMAIN"
  echo -e "${PURPLE}${domain_display}${NC}"
  echo ""
}

_ceph_press_enter() { read -rp "Enter를 누르면 계속합니다. " _; }

# 리소스 생성·삭제 서브메뉴 (생성 시 [A] RGW 포트만 추가)
_ceph_resource_submenu() {
  local mode="${1:-create}"
  local title invalid_keys
  if [[ "$mode" == create ]]; then
    title="리소스 생성"
    invalid_keys="0, 1, 2, 3, 4, 5, 9, A"
  else
    title="리소스 삭제"
    invalid_keys="0, 1, 2, 3, 4, 5, 9"
  fi

  while true; do
    clear
    print_header
    echo ""
    _ceph_menu_title_line "$title"
    _ceph_print_current_env
    ui_divider thin 100
    echo " ▶  실행할 작업을 선택하세요."
    ui_divider thin 100
    echo ""
    echo " 🧩 카테고리"
    echo -e "  ${CYAN}[1]${NC} Management — 관리·서비스·데몬 (NFS, MDS)"
    echo -e "  ${CYAN}[2]${NC} Cluster — 클러스터·Pool"
    echo -e "  ${CYAN}[3]${NC} Block — RBD"
    echo -e "  ${CYAN}[4]${NC} Object — RGW"
    echo -e "  ${CYAN}[5]${NC} File — CephFS"
    if [[ "$mode" == create ]]; then
      echo ""
      echo " 🔧 디버그"
      echo -e "  ${CYAN}[A]${NC} Check Ports — RGW 포트 조회 (테스트)"
    fi
    echo ""
    echo " 🔙 이동"
    echo -e "  ${CYAN}[9]${NC} 이전 메뉴로 돌아가기"
    echo -e "  ${CYAN}[0]${NC} 제품 선택으로 나가기"
    echo ""

    local choice=""
    read -rp "Select > " choice
    choice="${choice//[[:space:]]/}"
    echo ""

    case "$choice" in
      1)
        clear
        if [[ "$mode" == create ]]; then create_management_resources; else delete_management_resources; fi
        _ceph_press_enter
        ;;
      2)
        clear
        if [[ "$mode" == create ]]; then create_cluster_resources; else delete_cluster_resources; fi
        _ceph_press_enter
        ;;
      3)
        clear
        if [[ "$mode" == create ]]; then create_block_resources; else delete_block_resources; fi
        _ceph_press_enter
        ;;
      4)
        clear
        if [[ "$mode" == create ]]; then create_object_resources; else delete_object_resources; fi
        _ceph_press_enter
        ;;
      5)
        clear
        if [[ "$mode" == create ]]; then create_file_resources; else delete_file_resources; fi
        _ceph_press_enter
        ;;
      A|a)
        if [[ "$mode" != create ]]; then
          echo "⚠️ 잘못된 입력입니다. $invalid_keys 중에서 선택하세요."
          sleep 1
          continue
        fi
        clear
        check_rgw_ports
        _ceph_press_enter
        ;;
      9) return 0 ;;
      0) _ceph_exit_test ;;
      *)
        if [[ -z "$choice" ]]; then
          echo "⚠️ 입력이 비어 있습니다. $invalid_keys 중에서 선택하세요."
        else
          echo "⚠️ 잘못된 입력입니다. $invalid_keys 중에서 선택하세요."
        fi
        sleep 1
        ;;
    esac
  done
}

create_menu() { _ceph_resource_submenu create; }

delete_menu() { _ceph_resource_submenu delete; }

# config/ids/ids.ceph.env 초기화
clear_ids_file() {
  local IDS_FILE="$CEPH_ROOT/config/ids/ids.ceph.env"

  echo ""
  echo "🧹 ids.ceph.env 정리"
  echo "────────────────────────────────────────"

  if [[ -f "$IDS_FILE" ]]; then
    echo "현재 파일 내용:"
    echo "────────────────────────────────────────"
    cat "$IDS_FILE"
    echo "────────────────────────────────────────"
    echo ""
    read -rp "정말 초기화할까요? (y/N): " confirm

    if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
      {
        echo "#!/bin/bash"
        echo "# CEPH (SDS+) 생성된 리소스 ID 저장 파일"
        echo "# Cleared at $(date '+%Y-%m-%d %H:%M:%S')"
        echo ""
        echo "# ====== Provider & Cluster ======"
        echo "export SELECTED_PROVIDER_ID=\"\""
        echo "export CEPH_PROVIDER_ID=\"\""
        echo "export CEPH_CLUSTER_ID=\"\""
        echo ""
        echo "# ====== Cluster ======"
        echo "export CLUSTER_POOL_NAME=\"\""
        echo ""
        echo "# ====== Block ======"
        echo "export BLOCK_IMAGE_NAME=\"\""
        echo ""
        echo "# ====== Object ======"
        echo "export OBJECT_BUCKET_NAME=\"\""
        echo ""
        echo "# ====== File ======"
        echo "export FILE_FS_NAME=\"\""
      } > "$IDS_FILE"

      echo "✅ ids.ceph.env 초기화 완료"
    else
      echo "❌ 취소했습니다."
    fi
  else
    echo "⚠️ ids.ceph.env 파일이 없습니다."
  fi

  echo "────────────────────────────────────────"
}

show_ids_file() {
  local IDS_FILE="$CEPH_ROOT/config/ids/ids.ceph.env"

  echo ""
  echo "📋 ids.ceph.env"
  echo "────────────────────────────────────────"

  if [[ -f "$IDS_FILE" ]]; then
    cat "$IDS_FILE"
  else
    echo "⚠️ ids.ceph.env 파일이 없습니다."
  fi

  echo "────────────────────────────────────────"
}

# GET …/provider 로 목록 조회 후 선택 → SELECTED_PROVIDER_ID 등 export. 0=성공, 1=실패, 2=이전(b)
select_ceph_provider() {
  echo ""
  echo "ℹ️  Ceph Provider 목록을 조회합니다…"

  source "$CEPH_ROOT/config/env.sh"
  local domain="${CEPH_DOMAIN:-$DOMAIN}"

  _ceph_ensure_jq_cmd
  _ceph_ensure_token_helpers

  local _tok_lib="$(_ceph_lib)"
  if [[ -f "$_tok_lib/token_cli.sh" ]]; then
    export TOKEN_ENV_FILE="$CEPH_ROOT/config/env.sh"
    export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
    export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$LOG_ROOT/token_daemon_ceph.pid}"
    bash "$_tok_lib/token_cli.sh" ensure_valid_token 2>/dev/null || true
    source "$CEPH_ROOT/config/env.sh"
  fi

  echo "   요청: GET $domain/provider"
  local provider_list_resp
  if [[ -n "$ACCESS_TOKEN" ]]; then
    build_curl_opts
    declare -f http_append_cmp_session_headers &>/dev/null && http_append_cmp_session_headers
    if ! provider_list_resp=$(safe_curl "Provider 목록" "${CURL_OPTS[@]}" -X GET "$domain/provider" 2>/dev/null); then
      return 1
    fi
  elif [[ -n "$AUTH_COOKIE" ]]; then
    build_curl_opts
    if ! provider_list_resp=$(safe_curl "Provider 목록" "${CURL_OPTS[@]}" -X GET "$domain/provider" 2>/dev/null); then
      return 1
    fi
  else
    echo "❌ 인증 정보가 없습니다. (ACCESS_TOKEN 또는 AUTH_COOKIE)"
    return 1
  fi

  local -a provider_ids=()
  local -a provider_names=()
  local provider_count

  if echo "$provider_list_resp" | $JQ_CMD -e '.data' >/dev/null 2>&1; then
    local data_count
    data_count=$(echo "$provider_list_resp" | $JQ_CMD '.data | length' 2>/dev/null)
    echo "   응답: Provider $data_count건"

    local i
    for ((i = 0; i < data_count; i++)); do
      local provider_id cluster_name deleted_at
      provider_id=$(echo "$provider_list_resp" | $JQ_CMD -r ".data[$i].providerId // .data[$i].uuid // empty" 2>/dev/null)
      cluster_name=$(echo "$provider_list_resp" | $JQ_CMD -r ".data[$i].clusterName // .data[$i].name // empty" 2>/dev/null)
      deleted_at=$(echo "$provider_list_resp" | $JQ_CMD -r ".data[$i].deletedAt // null" 2>/dev/null)

      if [[ -n "$provider_id" && "$provider_id" != "null" && "$provider_id" != "" ]]; then
        if [[ "$deleted_at" == "null" || -z "$deleted_at" ]]; then
          provider_ids+=("$provider_id")
          if [[ -z "$cluster_name" || "$cluster_name" == "null" ]]; then
            cluster_name="$provider_id"
          fi
          provider_names+=("$cluster_name")
        else
          echo "   ⏭️  삭제된 Provider 제외: $cluster_name (deletedAt: $deleted_at)"
        fi
      fi
    done
  fi

  provider_count=${#provider_ids[@]}

  if [[ $provider_count -eq 0 ]]; then
    echo "⚠️ 조회된 Provider가 없습니다."
    echo ""
    echo "   응답 본문:"
    echo "$provider_list_resp" | $JQ_CMD '.' 2>/dev/null || echo "$provider_list_resp"
    echo ""
    return 1
  fi

  echo ""
  echo "📍 사용 가능한 Ceph Provider"
  echo "────────────────────────────────────────"
  echo ""

  local i
  for ((i = 0; i < provider_count; i++)); do
    printf " %2d) %s\n" "$((i + 1))" "${provider_names[$i]}"
  done
  echo ""
  echo "  0) 수동 입력"
  echo "  b) 이전으로"
  echo ""

  local selected_provider="" selected_name=""
  while true; do
    read -rp "선택 (1-$provider_count / 0=수동 / b=이전): " provider_choice

    if [[ "$provider_choice" == "b" || "$provider_choice" == "B" ]]; then
      return 2
    fi
    if [[ "$provider_choice" == "0" ]]; then
      read -rp "Provider ID: " manual_provider
      if [[ -n "$manual_provider" ]]; then
        selected_provider="$manual_provider"
        break
      fi
      echo "❌ 값을 입력해 주세요."
      continue
    fi
    if [[ "$provider_choice" =~ ^[0-9]+$ ]] && [[ "$provider_choice" -ge 1 && "$provider_choice" -le $provider_count ]]; then
      local selected_index=$((provider_choice - 1))
      selected_provider="${provider_ids[$selected_index]}"
      selected_name="${provider_names[$selected_index]}"
      break
    fi
    echo "⚠️ 1~$provider_count, 0, b 중에서 입력해 주세요."
  done

  if [[ -n "$selected_provider" ]]; then
    echo "✅ 선택한 Provider: ${selected_name:-$selected_provider}"
    export SELECTED_PROVIDER_ID="$selected_provider"
    export CEPH_PROVIDER_ID="$selected_provider"
    export PROVIDER_ID="$selected_provider"
    return 0
  fi
  return 1
}

_ceph_screen_with_ids_body() {
  local body_fn="$1"
  clear
  print_header
  echo ""
  _ceph_menu_title_line "$2"
  _ceph_print_current_env
  "$body_fn"
  _ceph_press_enter
}

# 진입: env·ceph_* 로드 후 메인 루프. CEPH_PROVIDER_ID 없으면 안내 후 return 1
ceph_main() {
  SCRIPT_DIR="$CEPH_SCRIPT_DIR"

  source "$CEPH_ROOT/config/env.sh"

  if [[ -n "${CEPH_PROVIDER_ID:-}" ]]; then
    export SELECTED_PROVIDER_ID="$CEPH_PROVIDER_ID"
    export PROVIDER_ID="$CEPH_PROVIDER_ID"
  else
    clear
    print_header
    echo ""
    echo "❌ CEPH_PROVIDER_ID가 설정되어 있지 않습니다."
    echo ""
    echo "   환경 설정에서 CEPH_DOMAIN·인증·CEPH_PROVIDER_ID를 입력해 주세요."
    echo "   → 상위 메뉴에서 CEPH (SDS+) 선택 후 [1] 새로운 설정 적용 (Contrabass와 동일한 입력 플로우)"
    echo ""
    _ceph_press_enter
    return 1
  fi

  source "$SCRIPT_DIR/ceph_common.sh" 2>/dev/null || true
  source "$SCRIPT_DIR/ceph_cluster.sh" 2>/dev/null || true
  source "$SCRIPT_DIR/ceph_management.sh" 2>/dev/null || true
  source "$SCRIPT_DIR/ceph_block.sh" 2>/dev/null || true
  source "$SCRIPT_DIR/ceph_object.sh" 2>/dev/null || true
  source "$SCRIPT_DIR/ceph_file.sh" 2>/dev/null || true
  export CEPH_PROVIDER_ID="${SELECTED_PROVIDER_ID:-$CEPH_PROVIDER_ID}"
  export PROVIDER_ID="${CEPH_PROVIDER_ID:-}"

  while true; do
    clear
    source "$CEPH_ROOT/config/env.sh"
    export DOMAIN="${CEPH_DOMAIN:-$DOMAIN}"
    print_header
    _ceph_menu_title_line "메인 메뉴"
    _ceph_print_current_env
    ui_divider thin 100
    echo " ▶  실행할 작업을 선택하세요."
    ui_divider thin 100
    echo ""
    echo " 🧩 시나리오 실행"
    echo -e "  ${CYAN}[1]${NC} 테스트 리소스 생성"
    echo -e "  ${CYAN}[2]${NC} 테스트 리소스 삭제"
    echo ""
    echo " ⚙️ 설정 / 관리"
    echo -e "  ${CYAN}[3]${NC} 저장된 리소스 ID 보기 (ids.ceph.env)"
    echo -e "  ${CYAN}[4]${NC} 리소스 ID 초기화 (ids.ceph.env)"
    echo ""
    echo " 📊 결과 확인"
    echo -e "  ${CYAN}[5]${NC} 로그 확인"
    echo ""
    echo " 🔙 이동"
    echo -e "  ${CYAN}[9]${NC} 이전 메뉴로 돌아가기"
    echo -e "  ${CYAN}[0]${NC} 제품 선택으로 나가기"
    echo ""

    local choice=""
    read -rp "Select > " choice
    choice="${choice//[[:space:]]/}"
    echo ""
    case "$choice" in
      1)
        create_menu
        ;;
      2)
        delete_menu
        ;;
      3)
        _ceph_screen_with_ids_body show_ids_file "저장된 리소스 ID"
        ;;
      4)
        _ceph_screen_with_ids_body clear_ids_file "리소스 ID 초기화"
        ;;
      5)
        LOG_VIEW_PRODUCT=ceph
        export LOG_VIEW_PRODUCT
        if declare -f show_logs >/dev/null 2>&1; then
          show_logs
        else
          echo "⚠️ 로그 메뉴를 불러올 수 없습니다 (lib/logger.sh)."
          sleep 2
        fi
        unset LOG_VIEW_PRODUCT
        ;;
      9)
        return 1
        ;;
      0)
        echo ""
        echo "테스트를 종료합니다."
        _ceph_exit_test
        ;;
      *)
        if [[ -z "$choice" ]]; then
          echo "⚠️ 입력이 비어 있습니다. 0, 1, 2, 3, 4, 5, 9 중에서 선택하세요."
        else
          echo "⚠️ 잘못된 입력입니다. 0, 1, 2, 3, 4, 5, 9 중에서 선택하세요."
        fi
        sleep 1
        ;;
    esac
  done
}
