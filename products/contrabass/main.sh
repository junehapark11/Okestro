#!/bin/bash
# API Automation 진입점: 제품 선택/환경설정/제품 실행/토큰 정리

# Bootstrap: 루트/경로 초기화
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PROJECT_ROOT
_AU_LAYOUT="$(cd "$PROJECT_ROOT/../../lib" 2>/dev/null && pwd)/layout.sh"
[[ -f "$_AU_LAYOUT" ]] && source "$_AU_LAYOUT"
declare -f au_init_layout >/dev/null 2>&1 && au_init_layout "${AU_DATA_ROOT:-$(cd "$PROJECT_ROOT/../.." && pwd)}"
unset _AU_LAYOUT
LOG_ROOT="${AU_LOG_ROOT:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." && pwd)/logs}}"
export LOG_ROOT
LIB_ROOT="${LIB_ROOT:-$(cd "$PROJECT_ROOT/../../lib" && pwd)}"
export LIB_ROOT
if [[ -n "${AU_CONFIG_ROOT:-}" && -f "$AU_CONFIG_ROOT/contrabass/env.sh.template" ]]; then
  CB_CONFIG_DIR="$AU_CONFIG_ROOT/contrabass"
elif [[ -f "$PROJECT_ROOT/config/env.sh.template" ]]; then
  CB_CONFIG_DIR="$PROJECT_ROOT/config"
else
  CB_CONFIG_DIR="$(au_product_config_dir contrabass 2>/dev/null || printf '%s' "$PROJECT_ROOT/config")"
fi
export CB_CONFIG_DIR
SCRIPT_DIR="$PROJECT_ROOT"
export SCRIPT_DIR
cd "$PROJECT_ROOT"

# 공통 라이브러리/UI 로드 및 실행 환경 검사
if [[ -f "$LIB_ROOT/ui.sh" ]]; then
  source "$LIB_ROOT/ui.sh"
  export UI_TARGET_PRODUCT="CONTRABASS"
else
  echo "❌ lib/ui.sh를 찾을 수 없습니다: $LIB_ROOT/ui.sh (automation-unified 레포 루트에서 실행해 주세요.)" 1>&2
  exit 1
fi
if [[ -f "$LIB_ROOT/env_check.sh" ]]; then
  # run.sh가 LIB_ENV_CHECK_LOADED만 넘기면 함수 없이 조기 return 될 수 있음 → 항상 전체 로드
  LIB_ENV_CHECK_LOADED= source "$LIB_ROOT/env_check.sh"
else
  echo "❌ lib/env_check.sh를 찾을 수 없습니다: $LIB_ROOT/env_check.sh" 1>&2
  exit 1
fi

# run.sh에서 JQ_PATH/CURL_PATH를 넘겼으면 재검사 생략
if [[ -z "${JQ_PATH:-}" || -z "${CURL_PATH:-}" ]]; then
  if ! check_environment "$PROJECT_ROOT"; then
    echo ""
    echo -e "${RED}❌ Environment check failed.${NC}"
    echo "   >> 위 안내에 따라 환경을 준비한 후 다시 실행해주세요."
    echo ""
    exit 1
  fi
fi

_LOAD_ENV_SETUP="$PROJECT_ROOT/config/env_setup.sh"
if [[ ! -f "$_LOAD_ENV_SETUP" ]]; then
  echo "오류: env_setup.sh를 찾을 수 없습니다: $_LOAD_ENV_SETUP"
  exit 1
fi
source "$_LOAD_ENV_SETUP"
if ! declare -f input_env_values &>/dev/null || ! declare -f show_current_env &>/dev/null; then
  echo "오류: env_setup.sh 로드 후 input_env_values/show_current_env가 없습니다. 경로: $_LOAD_ENV_SETUP"
  exit 1
fi
unset _LOAD_ENV_SETUP

# 토큰 유틸 로드
if [[ -f "$LIB_ROOT/token.sh" ]]; then
  source "$LIB_ROOT/token.sh"
fi
if [[ -f "$LIB_ROOT/solution_version.sh" ]]; then
  source "$LIB_ROOT/solution_version.sh"
fi

# 종료 시 토큰 데몬 정리(중복 실행 방지). Cookie 인증 모드는 데몬 미사용.
cleanup_on_exit() {
    if [[ "${CLEANUP_DONE:-false}" == "true" ]]; then
        return 0
    fi
    export CLEANUP_DONE=true
    local log_dir="${LOG_ROOT:-}"
    [[ -z "$log_dir" ]] && log_dir="$(cd "${PROJECT_ROOT:-$(pwd)}/../.." 2>/dev/null && pwd)/logs"
    local _env="${ENV_FILE:-$CB_CONFIG_DIR/env.sh}"
    if declare -f cleanup_token_on_exit >/dev/null 2>&1; then
        cleanup_token_on_exit "$log_dir" "token_cli.sh daemon" "$_env"
    else
        echo "🛑 [TOKEN] token_cleanup.sh 미로드, pkill fallback만 수행"
        pkill -f "token_cli.sh daemon" 2>/dev/null || true
    fi
}

# Contrabass 선택 단계 실패 시에만 데몬 정리 (Cookie 모드 생략은 stop_contrabass_token_daemon에서 처리)
_abort_contrabass_after_token_daemon() {
    TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token_contrabass.log}"
    source "${ENV_FILE:-$CB_CONFIG_DIR/env.sh}" 2>/dev/null || true
    stop_contrabass_token_daemon
}

# 제품별 메인 모듈 로드
source "$PROJECT_ROOT/scripts/contrabass/cb_main.sh"
if [[ -f "$PROJECT_ROOT/scripts/sds_plus/ceph_main.sh" ]]; then
  source "$PROJECT_ROOT/scripts/sds_plus/ceph_main.sh"
fi

# cb_common 로드 (contrabass_cookie_auth_active 등)
_cb_contrabass_load_common() {
  declare -f contrabass_cookie_auth_active &>/dev/null && return 0
  local _f="${1:-$PROJECT_ROOT/scripts/common/cb_common.sh}"
  [[ -f "$_f" ]] && source "$_f"
}

# Cookie 모드가 아니면 토큰 데몬 기동 (0=성공·생략, 1=실패)
_cb_contrabass_start_token_daemon_if_needed() {
  _cb_contrabass_load_common
  if declare -f contrabass_cookie_auth_active &>/dev/null && contrabass_cookie_auth_active; then
    return 0
  fi
  export TOKEN_QUIET=1
  token_print_starting
  start_contrabass_token_daemon
  local _rc=$?
  unset TOKEN_QUIET
  return "$_rc"
}

# 테스트 환경 위저드 — ❯❯❯❯ 문구 하단 DOMAIN 표시
_cb_print_wizard_domain_line() {
  : "${PURPLE:=}" "${YELLOW:=}" "${NC:=}"
  # shellcheck source=/dev/null
  source "${ENV_FILE:-$CB_CONFIG_DIR/env.sh}" 2>/dev/null || true
  if [[ -n "${DOMAIN:-}" ]]; then
    printf '   • %-6s : ' "DOMAIN"
    echo -e "${PURPLE}${DOMAIN}${NC}"
  else
    printf '   • %-6s : ' "DOMAIN"
    echo -e "${YELLOW}(not set)${NC}"
  fi
}

# 리소스 선택 위저드: 진행률 + 단계 제목 (env_setup [1] 입력 화면과 동일 레이아웃)
# $3 이후: 선택적 --yellow-guides 다음 가이드 문구(한 줄씩) 들여쓰기 출력 (기본 BLUE)
_cb_contrabass_resource_wizard_step_header() {
  local n="$1"
  local title="$2"
  shift 2
  : "${BLUE:=}" "${PURPLE:=}" "${YELLOW:=}" "${NC:=}"
  local _guide="${BLUE}" current_value=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --current-value)
        current_value="$2"
        shift 2
        ;;
      --yellow-guides)
        _guide="${YELLOW}"
        shift
        break
        ;;
      *)
        break
        ;;
    esac
  done
  echo ""
  echo ""
  echo "❯❯❯❯ 테스트 수행에 사용할 환경 정보를 선택합니다."
  echo ""
  _cb_print_wizard_domain_line
  echo ""
  echo "📊 진행률: [${n}/7]"
  echo ""
  if declare -F ui_divider &>/dev/null; then
    ui_divider thin
  fi
  echo "📝 ${title}"
  if [[ -n "$current_value" ]]; then
    echo ""
    printf '   현재 값: '
    echo -e "${PURPLE}${current_value}${NC}"
  fi
  if declare -F ui_divider &>/dev/null; then
    ui_divider thin
  fi
  echo ""
  if [[ $# -gt 0 ]]; then
    local _g
    for _g in "$@"; do
      echo -e "   ${_guide}${_g}${NC}"
    done
    echo ""
  fi
}

# Prefix 위저드 [7/7]·[2/2] — clear + 헤더 + 가이드
_cb_contrabass_wizard_prefix_screen() {
  _cb_contrabass_select_screen
  _env_setup_breadcrumb_line "CONTRABASS" "테스트 환경" "${CONTRABASS_AUTH_MODE:-}"
  _cb_contrabass_resource_wizard_step_header "7" "리소스 이름 Prefix 설정" \
    --current-value "$(_cb_res_prefix_effective)"
  _cb_print_res_prefix_guides
  if declare -F _cb_print_selected_resources_summary &>/dev/null; then
    _cb_print_selected_resources_summary prefix 1
  fi
}

_cb_ceph_wizard_prefix_screen() {
  clear
  print_header
  _env_setup_breadcrumb_line "CEPH (SDS+)" "테스트 환경" "${CONTRABASS_AUTH_MODE:-}"
  _cb_ceph_resource_wizard_step_header "2" "리소스 이름 Prefix 설정" \
    --current-value "$(_cb_res_prefix_effective)"
  _cb_print_res_prefix_guides
}

# Contrabass 선택 단계 공통 화면 초기화
_cb_contrabass_select_screen() {
  clear
  print_header
}

# Contrabass 1/7~7/7 리소스 선택 위저드 (0=성공, 1=실패, 2=취소·이전 단계, 3=API 오류→환경 설정, 4=볼륨타입 없음→프로젝트, 5=환경 설정 허브)
_run_contrabass_select_wizard() {
  # 위저드: cb_common(http·env) + 선택 스크립트; _cb_print_selected_resources_summary 는 cb_select_vol_type.inc.sh
  CB_SCRIPT_ROOT="$PROJECT_ROOT/scripts/contrabass"
  CB_ROOT="$PROJECT_ROOT"
  SCRIPTS_COMMON_DIR="$CB_ROOT/scripts/common"
  CB_COMMON_DIR="$SCRIPTS_COMMON_DIR"
  CB_MENU_DIR="$CB_SCRIPT_ROOT/menu"
  export CB_SCRIPT_ROOT CB_ROOT SCRIPTS_COMMON_DIR CB_COMMON_DIR CB_MENU_DIR
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_common.sh"

  source "$CB_MENU_DIR/cb_select_provider.sh"
  source "$CB_MENU_DIR/cb_select_project.sh"
  source "$CB_MENU_DIR/cb_select_image.sh"
  # shellcheck source=/dev/null
  source "$CB_MENU_DIR/cb_select_vol_type.inc.sh"
  # shellcheck source=/dev/null
  source "$CB_MENU_DIR/cb_select_az.inc.sh"
  # shellcheck source=/dev/null
  source "$CB_MENU_DIR/cb_select_backend.inc.sh"

  local pvr=0 prc=0 img_rc=0 vt_rc=0 az_rc=0 bk_rc=0 prefix_rc=0
  while true; do
    _cb_contrabass_select_screen
    _env_setup_breadcrumb_line "CONTRABASS" "테스트 환경" "${CONTRABASS_AUTH_MODE:-}"
    _cb_contrabass_resource_wizard_step_header "1" "공급자 선택"
    select_contrabass_provider
    pvr=$?
    if [[ $pvr -eq 2 ]]; then
      break
    fi
    if [[ $pvr -eq 3 ]]; then
      break
    fi
    if [[ $pvr -ne 0 ]]; then
      echo "❌ 공급자 선택이 필요합니다."
      read -rp "Press Enter to continue..." _
      _abort_contrabass_after_token_daemon
      break
    fi
    _write_env_vars_flush \
      PROVIDER_ID "$PROVIDER_ID" \
      PROVIDER_NAME "${PROVIDER_NAME:-$PROVIDER_ID}" \
      BF_PROVIDER_ID "$PROVIDER_ID"
    echo "→ env.sh에 PROVIDER_ID, PROVIDER_NAME, BF_PROVIDER_ID 반영됨"
    echo ""

    # 스토리지 백엔드 [b] → 가용성 존만, Prefix [b] → 스토리지 백엔드만 (프로젝트부터 재시작 방지)
    local _cb_wizard_skip_project=0
    local _cb_wizard_skip_to_vol_type=0
    local _cb_wizard_skip_to_az=0
    local _cb_wizard_skip_to_backend=0
    while true; do
      if [[ $_cb_wizard_skip_project -eq 0 ]]; then
        _cb_contrabass_select_screen
        _env_setup_breadcrumb_line "CONTRABASS" "테스트 환경" "${CONTRABASS_AUTH_MODE:-}"
        _cb_contrabass_resource_wizard_step_header "2" "프로젝트 선택"
        select_contrabass_project
        prc=$?
        if [[ $prc -eq 2 ]]; then
          continue 2
        fi
        if [[ $prc -eq 4 ]]; then
          continue
        fi
        if [[ $prc -eq 5 ]]; then
          break 2
        fi
        if [[ $prc -ne 0 ]]; then
          if [[ $prc -ne 3 ]]; then
            echo "❌ 프로젝트 선택이 필요합니다."
            read -rp "Press Enter to continue..." _
            _abort_contrabass_after_token_daemon
          fi
          break 2
        fi
        local _cb_wiz_project_id="${PROJECT_ID}" _cb_wiz_project_name="${PROJECT_NAME:-${PROJECT_ID}}"
        _write_env_vars_flush \
          PROJECT_ID "$_cb_wiz_project_id" \
          PROJECT_NAME "$_cb_wiz_project_name"
        echo "→ env.sh에 PROJECT_ID, PROJECT_NAME 반영됨"
        echo ""
      else
        _cb_wizard_skip_project=0
      fi

      if [[ $_cb_wizard_skip_to_vol_type -eq 0 && $_cb_wizard_skip_to_az -eq 0 && $_cb_wizard_skip_to_backend -eq 0 ]]; then
      _cb_contrabass_select_screen
      _env_setup_breadcrumb_line "CONTRABASS" "테스트 환경" "${CONTRABASS_AUTH_MODE:-}"
      _cb_contrabass_resource_wizard_step_header "3" "이미지 선택" --yellow-guides \
        "⚠️ 자동화 스크립트에 있는 TC를 수행하려면," \
        "사업QA팀에서 제공하는 이미지를 사용해야 정상적으로 동작합니다."
      select_contrabass_image
      img_rc=$?
      if [[ $img_rc -eq 2 ]]; then
        continue
      fi
      if [[ $img_rc -eq 5 ]]; then
        break 2
      fi
      if [[ $img_rc -eq 3 ]]; then
        break 2
      fi
      if [[ $img_rc -ne 0 ]]; then
        echo "❌ 이미지 선택이 필요합니다."
        read -rp "Press Enter to continue..." _
        _abort_contrabass_after_token_daemon
        break 2
      fi
      _write_env_vars_flush \
        IMAGE_ID "$IMAGE_ID" \
        IMAGE_NAME "${IMAGE_NAME:-$IMAGE_ID}"
      echo "→ env.sh에 IMAGE_ID, IMAGE_NAME 반영됨"
      echo ""
      else
        _cb_wizard_skip_to_vol_type=0
      fi

      if [[ $_cb_wizard_skip_to_az -eq 0 && $_cb_wizard_skip_to_backend -eq 0 ]]; then
      export SCRIPT_DIR="$PROJECT_ROOT/scripts/contrabass"
      : "${JQ_CMD:=jq}"

      _cb_contrabass_select_screen
      _env_setup_breadcrumb_line "CONTRABASS" "테스트 환경" "${CONTRABASS_AUTH_MODE:-}"
      _cb_contrabass_resource_wizard_step_header "4" "볼륨 타입 선택" --yellow-guides \
        "⚠️ 기존 볼륨 타입을 사용해야 하는 경우에만 선택합니다." \
        "그렇지 않으면 [n] 또는 Enter로 미지정할 수 있습니다." \
        "미지정 시 사전조건에서 생성된 볼륨 타입(QA)이 자동 사용됩니다."
      select_volume_type_for_instances
      vt_rc=$?
      if [[ $vt_rc -eq 2 ]]; then
        _cb_wizard_skip_project=1
        continue
      fi
      if [[ $vt_rc -eq 4 ]]; then
        _cb_wizard_skip_project=0
        continue
      fi
      if [[ $vt_rc -eq 5 ]]; then
        break 2
      fi
      if [[ $vt_rc -eq 3 ]]; then
        break 2
      fi
      if [[ $vt_rc -ne 0 ]]; then
        echo "❌ 볼륨 타입 선택이 필요합니다."
        read -rp "Press Enter to continue..." _
        _abort_contrabass_after_token_daemon
        break 2
      fi
      if [[ -n "${CUSTOMER_VOL_TYPE_ID:-}" && "$CUSTOMER_VOL_TYPE_ID" != "null" ]]; then
        local _cb_vt_id="$CUSTOMER_VOL_TYPE_ID"
        local _cb_vt_name="${CUSTOMER_VOL_TYPE_NAME:-$CUSTOMER_VOL_TYPE_ID}"
        _write_env_vars_flush \
          CUSTOMER_VOL_TYPE_ID "$_cb_vt_id" \
          CUSTOMER_VOL_TYPE_NAME "$_cb_vt_name"
        echo "→ env.sh에 CUSTOMER_VOL_TYPE_ID, CUSTOMER_VOL_TYPE_NAME 반영됨"
      else
        _upsert_env_var_in_file "$ENV_FILE" "CUSTOMER_VOL_TYPE_ID" "" "false" || return 1
        _upsert_env_var_in_file "$ENV_FILE" "CUSTOMER_VOL_TYPE_NAME" "" "false" || return 1
        # shellcheck source=/dev/null
        source "$ENV_FILE"
      fi
      echo ""
      else
        _cb_wizard_skip_to_az=0
      fi

      if [[ $_cb_wizard_skip_to_backend -eq 0 ]]; then
      _cb_contrabass_select_screen
      _env_setup_breadcrumb_line "CONTRABASS" "테스트 환경" "${CONTRABASS_AUTH_MODE:-}"
      _cb_contrabass_resource_wizard_step_header "5" "가용성 존 선택" --yellow-guides \
        "⚠️ 특정 가용성 존(AZ)을 지정할 수 있습니다." \
        "기본값 [1] 또는 Enter 선택 시 OpenStack 스케줄러가 자동으로 배치합니다."
      select_availability_zone_for_instances
      az_rc=$?
      if [[ $az_rc -eq 4 ]]; then
        _cb_wizard_skip_project=1
        _cb_wizard_skip_to_vol_type=1
        continue
      fi
      if [[ $az_rc -eq 5 || $az_rc -eq 3 ]]; then
        break 2
      fi
      if [[ $az_rc -ne 0 ]]; then
        echo "❌ 가용성 존 선택이 필요합니다."
        read -rp "Press Enter to continue..." _
        _abort_contrabass_after_token_daemon
        break 2
      fi
      if [[ -n "${AVAILABILITY_ZONE:-}" && "$AVAILABILITY_ZONE" != "null" ]]; then
        _write_env_vars_flush AVAILABILITY_ZONE "$AVAILABILITY_ZONE"
        echo "→ env.sh에 AVAILABILITY_ZONE 반영됨 ($AVAILABILITY_ZONE)"
      else
        _upsert_env_var_in_file "$ENV_FILE" "AVAILABILITY_ZONE" "" "false" || return 1
        # shellcheck source=/dev/null
        source "$ENV_FILE"
      fi
      echo ""
      else
        _cb_wizard_skip_to_backend=0
      fi

      _cb_contrabass_select_screen
      _env_setup_breadcrumb_line "CONTRABASS" "테스트 환경" "${CONTRABASS_AUTH_MODE:-}"
      _cb_contrabass_resource_wizard_step_header "6" "스토리지 백엔드 선택" --yellow-guides \
        "⚠️ 자동화가 생성하는 QA·Multiattach·QoS 볼륨 타입의 백엔드를 지정합니다." \
        "백엔드를 지정하지 않으면 볼륨 생성 시 사용 가능한 백엔드에 자동 배치됩니다."
      select_storage_backend_for_instances
      bk_rc=$?
      if [[ $bk_rc -eq 4 ]]; then
        _cb_wizard_skip_project=1
        _cb_wizard_skip_to_az=1
        continue
      fi
      if [[ $bk_rc -eq 5 || $bk_rc -eq 3 ]]; then
        break 2
      fi
      if [[ $bk_rc -ne 0 ]]; then
        echo "❌ 스토리지 백엔드 선택이 필요합니다."
        read -rp "Press Enter to continue..." _
        _abort_contrabass_after_token_daemon
        break 2
      fi
      if [[ -n "${STORAGE_BACKEND_NAME:-}" && "$STORAGE_BACKEND_NAME" != "null" ]]; then
        _write_env_vars_flush STORAGE_BACKEND_NAME "$STORAGE_BACKEND_NAME"
        echo "→ env.sh에 STORAGE_BACKEND_NAME 반영됨 ($STORAGE_BACKEND_NAME)"
      else
        _upsert_env_var_in_file "$ENV_FILE" "STORAGE_BACKEND_NAME" "" "false" || return 1
        # shellcheck source=/dev/null
        source "$ENV_FILE"
      fi
      echo ""

      _cb_prompt_res_prefix_to_env "스토리지 백엔드 선택으로 돌아가기" "_cb_contrabass_wizard_prefix_screen"
      prefix_rc=$?
      if [[ $prefix_rc -eq 2 ]]; then
        _cb_wizard_skip_project=1
        _cb_wizard_skip_to_backend=1
        continue
      fi
      if [[ $prefix_rc -eq 5 ]]; then
        break 2
      fi
      if [[ $prefix_rc -ne 0 ]]; then
        _abort_contrabass_after_token_daemon
        break 2
      fi
      break
    done

    break
  done

  if [[ $pvr -eq 2 || ${prc:-0} -eq 5 || ${img_rc:-0} -eq 5 || ${vt_rc:-0} -eq 5 || ${az_rc:-0} -eq 5 || ${bk_rc:-0} -eq 5 || ${prefix_rc:-0} -eq 5 ]]; then
    return 2
  fi
  if [[ $pvr -eq 3 || ${prc:-0} -eq 3 || ${img_rc:-0} -eq 3 || ${vt_rc:-0} -eq 3 || ${az_rc:-0} -eq 3 || ${bk_rc:-0} -eq 3 ]]; then
    return 2
  fi
  if [[ $pvr -ne 0 || ${prc:-1} -ne 0 || ${img_rc:-1} -ne 0 || ${vt_rc:-1} -ne 0 || ${az_rc:-1} -ne 0 || ${bk_rc:-1} -ne 0 || ${prefix_rc:-0} -ne 0 ]]; then
    return 1
  fi
  return 0
}

# 환경 설정 [2]: 토큰 데몬 기동 후 리소스 위저드만 실행 (Cookie 모드는 데몬 생략)
_cb_run_contrabass_resource_wizard_from_env_menu() {
  source "$ENV_FILE" 2>/dev/null || true
  TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token_contrabass.log}"
  if ! _cb_contrabass_start_token_daemon_if_needed; then
    _cb_prompt_token_unavailable
    return 1
  fi
  source "$ENV_FILE"

  while true; do
    _run_contrabass_select_wizard
    local _wiz_rc=$?
    source "$ENV_FILE" 2>/dev/null || true
    if [[ $_wiz_rc -eq 0 ]]; then
      confirm_contrabass_test_env_values "${CONTRABASS_AUTH_MODE:-}"
      local _confirm_rc=$?
      if [[ $_confirm_rc -eq 98 ]]; then
        continue
      fi
      if [[ $_confirm_rc -eq 0 ]]; then
        _cb_mark_tier2_synced "CB_TIER2_SYNC_AUTH" || true
      fi
      return 0
    elif [[ $_wiz_rc -eq 2 ]]; then
      return 2
    else
      echo ""
      read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
      return 1
    fi
  done
}

# CEPH 테스트 환경 위저드 — API 베이스(CEPH_DOMAIN)를 DOMAIN 라벨로 표시
_cb_ceph_print_wizard_api_lines() {
  : "${PURPLE:=}" "${YELLOW:=}" "${NC:=}"
  # shellcheck source=/dev/null
  source "${ENV_FILE:-$CB_CONFIG_DIR/env.sh}" 2>/dev/null || true
  if [[ -n "${CEPH_DOMAIN:-}" ]]; then
    printf '   • %-10s : ' "DOMAIN"
    echo -e "${PURPLE}${CEPH_DOMAIN}${NC}"
  else
    printf '   • %-10s : ' "DOMAIN"
    echo -e "${YELLOW}(not set)${NC}"
  fi
  if [[ -n "${CEPH_PROVIDER_ID:-}" ]]; then
    local _pname="${CEPH_PROVIDER_NAME:-$CEPH_PROVIDER_ID}"
    if [[ -n "${CEPH_PROVIDER_NAME:-}" && "$CEPH_PROVIDER_NAME" != "$CEPH_PROVIDER_ID" ]]; then
      printf '   • %-10s : ' "PROVIDER"
      echo -e "${PURPLE}${_pname} (${CEPH_PROVIDER_ID})${NC}"
    else
      printf '   • %-10s : ' "PROVIDER"
      echo -e "${PURPLE}${CEPH_PROVIDER_ID}${NC}"
    fi
  fi
}

_cb_ceph_resource_wizard_step_header() {
  local n="$1"
  local title="$2"
  shift 2
  : "${PURPLE:=}" "${YELLOW:=}" "${NC:=}"
  local _guide="" current_value=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --current-value)
        current_value="$2"
        shift 2
        ;;
      --yellow-guides)
        _guide="${YELLOW}"
        shift
        break
        ;;
      *)
        break
        ;;
    esac
  done
  echo ""
  echo ""
  echo "❯❯❯❯ 테스트 수행에 사용할 환경 정보를 선택합니다."
  echo ""
  _cb_ceph_print_wizard_api_lines
  echo ""
  echo "📊 진행률: [${n}/2]"
  echo ""
  if declare -F ui_divider &>/dev/null; then
    ui_divider thin
  fi
  echo "📝 ${title}"
  if [[ -n "$current_value" ]]; then
    echo ""
    printf '   현재 값: '
    echo -e "${PURPLE}${current_value}${NC}"
  fi
  if declare -F ui_divider &>/dev/null; then
    ui_divider thin
  fi
  echo ""
  if [[ -n "$_guide" && $# -gt 0 ]]; then
    local _g
    for _g in "$@"; do
      echo -e "   ${_guide}${_g}${NC}"
    done
    echo ""
  fi
}

# CEPH 1/2~2/2 Provider·Prefix 위저드 (0=성공, 1=실패, 2=취소·허브, 3=API→허브)
_run_ceph_select_wizard() {
  export CEPH_ROOT="$PROJECT_ROOT"
  CB_SCRIPT_ROOT="$PROJECT_ROOT/scripts/contrabass"
  CB_ROOT="$PROJECT_ROOT"
  SCRIPTS_COMMON_DIR="$CB_ROOT/scripts/common"
  CB_COMMON_DIR="$SCRIPTS_COMMON_DIR"
  CB_MENU_DIR="$CB_SCRIPT_ROOT/menu"
  export CB_SCRIPT_ROOT CB_ROOT SCRIPTS_COMMON_DIR CB_COMMON_DIR CB_MENU_DIR
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_common.sh"
  # shellcheck source=/dev/null
  source "$CB_MENU_DIR/cb_select_http.inc.sh"
  # shellcheck source=/dev/null
  source "$PROJECT_ROOT/scripts/sds_plus/menu/ceph_select_provider.sh"

  local pvr=0 prefix_rc=0
  while true; do
    while true; do
      clear
      print_header
      _env_setup_breadcrumb_line "CEPH (SDS+)" "테스트 환경" "${CONTRABASS_AUTH_MODE:-}"
      _cb_ceph_resource_wizard_step_header "1" "공급자 선택"
      select_ceph_provider
      pvr=$?
      if [[ $pvr -eq 2 ]]; then
        break 2
      fi
      if [[ $pvr -eq 3 ]]; then
        break 2
      fi
      if [[ $pvr -ne 0 ]]; then
        echo "❌ 공급자 선택이 필요합니다."
        read -rp "Press Enter to continue..." _
        _abort_contrabass_after_token_daemon
        break 2
      fi
      _write_env_vars_flush \
        CEPH_PROVIDER_ID "$CEPH_PROVIDER_ID" \
        CEPH_PROVIDER_NAME "${CEPH_PROVIDER_NAME:-$CEPH_PROVIDER_ID}"
      # shellcheck source=/dev/null
      source "$ENV_FILE"
      echo "→ env.sh에 CEPH_PROVIDER_ID, CEPH_PROVIDER_NAME 반영됨"
      echo ""
      break
    done

    if [[ $pvr -eq 2 || $pvr -eq 3 ]]; then
      break
    fi
    if [[ $pvr -ne 0 ]]; then
      break
    fi

    _cb_prompt_res_prefix_to_env "공급자 선택으로 돌아가기" "_cb_ceph_wizard_prefix_screen"
    prefix_rc=$?
    if [[ $prefix_rc -eq 2 ]]; then
      continue
    fi
    if [[ $prefix_rc -eq 5 ]]; then
      break
    fi
    if [[ $prefix_rc -ne 0 ]]; then
      _abort_contrabass_after_token_daemon
      break
    fi
    break
  done

  if [[ $pvr -eq 2 || $pvr -eq 3 || ${prefix_rc:-0} -eq 5 ]]; then
    return 2
  fi
  if [[ $pvr -ne 0 || ${prefix_rc:-0} -ne 0 ]]; then
    return 1
  fi
  return 0
}

# 환경 설정 [2]: 토큰 데몬 기동 후 CEPH Provider 위저드
_cb_run_ceph_resource_wizard_from_env_menu() {
  source "$ENV_FILE" 2>/dev/null || true
  TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token_contrabass.log}"
  if ! _cb_contrabass_start_token_daemon_if_needed; then
    _cb_prompt_token_unavailable
    return 1
  fi
  source "$ENV_FILE"

  while true; do
    _run_ceph_select_wizard
    local _wiz_rc=$?
    source "$ENV_FILE" 2>/dev/null || true
    if [[ $_wiz_rc -eq 0 ]]; then
      confirm_ceph_test_env_values "${CONTRABASS_AUTH_MODE:-}"
      local _confirm_rc=$?
      if [[ $_confirm_rc -eq 98 ]]; then
        continue
      fi
      if [[ $_confirm_rc -eq 0 ]]; then
        _cb_mark_tier2_synced "CEPH_TIER2_SYNC_AUTH" || true
      fi
      return 0
    elif [[ $_wiz_rc -eq 2 ]]; then
      return 2
    else
      echo ""
      read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
      return 1
    fi
  done
}

# 제품 메인 실행: 토큰 데몬 → scripts 하위 디렉터리 → main 루프 → env 복귀 또는 stop
# $1=scripts 하위 경로, $2=main 함수명, $3=stop 함수명(없으면 stop_contrabass_token_daemon)
_run_hub_product() {
  local _subdir="$1" _main_fn="$2" _stop_fn="${3:-stop_contrabass_token_daemon}"
  source "$ENV_FILE" 2>/dev/null || true
  TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token_contrabass.log}"
  if ! _cb_contrabass_start_token_daemon_if_needed; then
    CONTRABASS_ENV_RETRY=true
    _cb_prompt_token_unavailable
    return 2
  fi
  source "$ENV_FILE"
  cd "$PROJECT_ROOT/scripts/$_subdir"
  source "$ENV_FILE"
  local rc=0
  while true; do
    "$_main_fn"
    rc=$?
    case "$rc" in
      0) continue ;;
      100) break ;;
      1|2) break ;;
    esac
  done
  # 100: env_setup 복귀 / 1·2: 메인 [9] 이전 메뉴 → 제품 선택 생략·환경설정으로
  if [[ "$rc" == "100" || "$rc" == "1" || "$rc" == "2" ]]; then
    echo "환경변수 설정 화면으로 이동합니다."
    sleep 1
    CONTRABASS_ENV_RETRY=true
    cd "$PROJECT_ROOT"
    return 2
  fi
  cd "$PROJECT_ROOT"
  TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token_contrabass.log}"
  source "$ENV_FILE"
  if declare -f "$_stop_fn" &>/dev/null; then
    "$_stop_fn"
  else
    stop_contrabass_token_daemon
  fi
  return 0
}

# Contrabass 실행(토큰 데몬+메인 — 리소스 위저드는 환경 설정 [2]에서만)
_run_contrabass_product() {
  _run_hub_product "contrabass" contrabass_main stop_contrabass_token_daemon
}

# Ceph 실행(토큰 데몬+메인)
_run_ceph_product() {
  _run_hub_product "sds_plus" ceph_main stop_ceph_token_daemon
}

# 종료 시 cleanup hook (INT/TERM: 조용히 정리 후 종료 코드 전달 → run.sh에서 메시지 1회만)
trap 'SUPPRESS_CLEANUP_MESSAGE=1 cleanup_on_exit; exit 130' INT
trap 'SUPPRESS_CLEANUP_MESSAGE=1 cleanup_on_exit; exit 143' TERM
trap 'if [[ "${CLEANUP_DONE:-false}" != "true" ]]; then cleanup_on_exit; fi' EXIT

# 메인 루프: 제품 선택 → 환경 변수 설정 → 제품 실행
CONTRABASS_ENV_RETRY=false
while true; do
    # 제품 재진입 시에는 제품 선택 화면 생략
    if [[ "$CONTRABASS_ENV_RETRY" != "true" ]]; then
    clear
    print_header
    echo "📍 CONTRABASS ｜ 테스트 대상 선택"
    echo ""
    echo -e "  ${CYAN}[1]${NC} CONTRABASS"
    echo -e "  ${CYAN}[2]${NC} CEPH (SDS+)"
    echo ""
    echo -e "  ${CYAN}[0]${NC} 🔙 제품 선택으로 돌아가기"
    echo ""

    read -rp "Select> " main_choice
    main_choice="${main_choice//$'\r'/}"
    main_choice="${main_choice#$'\xEF\xBB\xBF'}"
    main_choice="${main_choice//[[:space:]]/}"
    [[ "$main_choice" == "１" ]] && main_choice="1"
    [[ "$main_choice" == "２" ]] && main_choice="2"
    [[ "$main_choice" == "０" ]] && main_choice="0"
    case "$main_choice" in
      1)
        PRODUCT="CONTRABASS"
        ;;
      2)
        PRODUCT="CEPH (SDS+)"
        ;;
      0)
        export SUPPRESS_CLEANUP_MESSAGE=1
        break
        ;;
      *)
        echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
        sleep 1
        continue
        ;;
    esac
    export UI_TARGET_PRODUCT="$PRODUCT"
    fi
    CONTRABASS_ENV_RETRY=false

    # 환경 설정 메뉴 진입 전 env_setup 재로드
    if [[ -f "$PROJECT_ROOT/config/env_setup.sh" ]]; then
      source "$PROJECT_ROOT/config/env_setup.sh"
    fi
    ENV_FILE="$CB_CONFIG_DIR/env.sh"
    source "$ENV_FILE" 2>/dev/null || true
    # env.sh 변수 쓰기/갱신 — _write_env_vars_flush 는 env_setup.sh
    # env.sh가 없으면 template 기반으로 생성
    if [[ ! -f "$ENV_FILE" ]]; then
      _env_tpl="${CB_CONFIG_DIR}/env.sh.template"
      if [[ -f "$_env_tpl" ]]; then
        cp "$_env_tpl" "$ENV_FILE"
        echo -e "${GREEN}✅ env.sh가 template을 기반으로 생성되었습니다.${NC}"
        echo ""
        echo "경로:"
        echo "  $ENV_FILE"
        sleep 2
      else
        echo ""
        echo -e "${RED}❌ env.sh.template을 찾을 수 없습니다.${NC}" 1>&2
        echo "" 1>&2
        echo "경로:" 1>&2
        echo "  $_env_tpl" 1>&2
        echo "" 1>&2
        echo "env.sh는 해당 template을 기반으로 생성됩니다." 1>&2
        echo "template 파일이 없으면 환경변수 설정을 진행할 수 없습니다." 1>&2
        echo "" 1>&2
        echo -e "${YELLOW}👉 template 파일을 확인하거나 생성한 후 다시 실행하세요.${NC}" 1>&2
        echo "" 1>&2
        echo "Enter를 누르면 종료됩니다." 1>&2
        read -r _
        exit 1
      fi
    fi

    while true; do
      input_result=""
      source "$ENV_FILE" 2>/dev/null || true
      [[ -n "${CONTRABASS_AUTH_MODE:-}" ]] && export CONTRABASS_AUTH_MODE
      clear
      print_header "환경변수 설정"
      _env_setup_product_line "$PRODUCT" "${CONTRABASS_AUTH_MODE:-}"
      echo ""
      show_current_env "$PRODUCT"
      ui_divider thin
      echo ""
      echo "📋 설정 항목"
      echo "   ※ 필수 순서: [1] 연결/인증 설정 → [2] 테스트 환경 설정"
      echo ""
      echo -e "  ${CYAN}[1]${NC} 연결/인증 설정"
      echo -e "  ${CYAN}[2]${NC} 테스트 환경 설정"
      echo -e "  ${CYAN}[3]${NC} 환경변수 수동 설정"
      echo ""
      echo "🚀 진행"
      echo -e "  ${CYAN}[4]${NC} 현재 설정으로 계속"
      echo ""
      echo "🔙 이동"
      echo -e "  ${CYAN}[0]${NC} 이전 메뉴로 돌아가기"
      echo ""
      read -rp "Select> " env_setup_choice
      env_setup_choice="${env_setup_choice//$'\r'/}"
      env_setup_choice="${env_setup_choice#$'\xEF\xBB\xBF'}"
      env_setup_choice="${env_setup_choice//[[:space:]]/}"
      [[ "$env_setup_choice" == "１" ]] && env_setup_choice="1"
      [[ "$env_setup_choice" == "２" ]] && env_setup_choice="2"
      [[ "$env_setup_choice" == "３" ]] && env_setup_choice="3"
      [[ "$env_setup_choice" == "４" ]] && env_setup_choice="4"
      [[ "$env_setup_choice" == "０" ]] && env_setup_choice="0"
      case "$env_setup_choice" in
        1)
          input_env_values "$PRODUCT"
          input_result=$?
          if [[ $input_result -eq 100 ]]; then
            continue
          elif [[ $input_result -eq 98 ]]; then
            continue
          elif [[ $input_result -eq 99 ]]; then
            continue
          elif [[ $input_result -eq 0 ]]; then
            source "$ENV_FILE" 2>/dev/null || true
            apply_domain_derived_to_env_file "$PRODUCT" || true
            source "$ENV_FILE" 2>/dev/null || true
            continue
          elif [[ $input_result -eq 97 ]]; then
            continue
          else
            echo "⚠️ 예상치 못한 리턴 코드: $input_result"
            continue
          fi
          ;;
        2)
          if ! validate_contrabass_connection_env; then
            _cb_prompt_validate_missing "연결/인증" "연결/인증 설정을 완료한 후 다시 시도하세요."
            continue
          fi
          if [[ "$PRODUCT" == "CONTRABASS" ]]; then
            _cb_run_contrabass_resource_wizard_from_env_menu || true
          elif [[ "$PRODUCT" == "CEPH (SDS+)" ]]; then
            _cb_run_ceph_resource_wizard_from_env_menu || true
          fi
          continue
          ;;
        3)
          edit_env_file_manual "$PRODUCT"
          continue
          ;;
        4)
          if ! validate_contrabass_connection_env; then
            _cb_prompt_validate_missing "연결/인증" "연결/인증 설정을 완료한 후 다시 시도하세요."
            continue
          fi
          if [[ "$PRODUCT" == "CEPH (SDS+)" ]]; then
            if ! validate_ceph_resource_env; then
              _cb_prompt_validate_missing "테스트 환경" "테스트 환경 설정을 완료한 후 다시 시도하세요."
              continue
            fi
            if ! _cb_prompt_tier2_resync_if_needed ceph; then
              continue
            fi
            break
          fi
          if [[ "$PRODUCT" != "CONTRABASS" ]]; then
            echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
            sleep 1
            continue
          fi
          if ! validate_contrabass_resource_env; then
            _cb_prompt_validate_missing "테스트 환경" "테스트 환경 설정을 완료한 후 다시 시도하세요."
            continue
          fi
          if ! _cb_prompt_tier2_resync_if_needed contrabass; then
            continue
          fi
          break
          ;;
        0)
          break
          ;;
        *)
          echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
          sleep 1
          ;;
      esac
    done

    # 환경 설정 완료 시 선택한 제품 실행
    if [[ "$env_setup_choice" == "4" ]]; then
      case "$PRODUCT" in
        CONTRABASS)
          _run_contrabass_product
          _prd_rc=$?
          [[ $_prd_rc -ne 0 ]] && continue
          ;;
        "CEPH (SDS+)")
          _run_ceph_product
          _prd_rc=$?
          [[ $_prd_rc -ne 0 ]] && continue
          ;;
      esac
    fi
done
