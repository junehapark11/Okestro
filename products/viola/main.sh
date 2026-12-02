#!/bin/bash
# =============================================================================
# K8s API 자동화 테스트 시스템 - 메인 스크립트
# =============================================================================
# - automation-unified/lib (ui.sh, env_check.sh) 공통 사용
# - setup_auth_environment, setup_bearer_environment, select_environment, cleanup_on_exit → scripts/common/env/flow.sh
# =============================================================================

# -----------------------------------------------------------------------------
# 1. Bootstrap: 프로젝트 루트 및 경로
# -----------------------------------------------------------------------------
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PROJECT_ROOT
_AU_LAYOUT="$(cd "$PROJECT_ROOT/../../lib" 2>/dev/null && pwd)/layout.sh"
[[ -f "$_AU_LAYOUT" ]] && source "$_AU_LAYOUT"
declare -f au_init_layout >/dev/null 2>&1 && au_init_layout "${AU_DATA_ROOT:-$(cd "$PROJECT_ROOT/../.." && pwd)}"
unset _AU_LAYOUT
# automation-unified/logs (products/viola → ../../logs)
LOG_ROOT="${AU_LOG_ROOT:-${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." && pwd)/logs}}"
export LOG_ROOT
LOG_CREATE_DIR="${LOG_CREATE_DIR:-$LOG_ROOT/viola/create}"
LOG_DELETE_DIR="${LOG_DELETE_DIR:-$LOG_ROOT/viola/delete}"
export LOG_CREATE_DIR LOG_DELETE_DIR
# 로그/토큰 디렉터리 사전 생성 (시나리오·토큰 데몬 실행 전에도 폴더 존재 보장)
mkdir -p "$LOG_ROOT" "$LOG_CREATE_DIR" "$LOG_DELETE_DIR" 2>/dev/null || true
# automation-unified/lib (products/viola → ../../lib)
LIB_ROOT="${LIB_ROOT:-$(cd "$PROJECT_ROOT/../../lib" && pwd)}"
SCRIPT_DIR="$PROJECT_ROOT"
export LIB_ROOT SCRIPT_DIR
# 토큰 공용 경로 (lib/token.sh, token_cli.sh)
if [[ -n "${AU_CONFIG_ROOT:-}" && -f "$AU_CONFIG_ROOT/viola/env.sh.template" ]]; then
  VL_CONFIG_DIR="$AU_CONFIG_ROOT/viola"
elif [[ -f "$PROJECT_ROOT/config/env.sh.template" ]]; then
  VL_CONFIG_DIR="$PROJECT_ROOT/config"
else
  VL_CONFIG_DIR="$(au_product_config_dir viola 2>/dev/null || printf '%s' "$PROJECT_ROOT/config")"
fi
export VL_CONFIG_DIR
export TOKEN_ENV_FILE="${TOKEN_ENV_FILE:-$VL_CONFIG_DIR/env.sh}"
export TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token_viola.log}"
export TOKEN_PID_FILE="${TOKEN_PID_FILE:-$LOG_ROOT/token_daemon_vl.pid}"
export TOKEN_CLI="${TOKEN_CLI:-$LIB_ROOT/token_cli.sh}"
export TOKEN_BEARER_MODE="true"
export TOKEN_STOP_UPDATE_VARS="${TOKEN_STOP_UPDATE_VARS:-BEARER_MODE_ENABLED=false}"
cd "$PROJECT_ROOT"

# -----------------------------------------------------------------------------
# 2. 공통 라이브러리 로드 (automation-unified/lib)
# -----------------------------------------------------------------------------
if [[ -f "$LIB_ROOT/ui.sh" ]]; then
    source "$LIB_ROOT/ui.sh"
    export UI_TARGET_PRODUCT="VIOLA"
else
    echo "❌ lib/ui.sh를 찾을 수 없습니다: $LIB_ROOT/ui.sh (automation-unified 레포에서 실행해 주세요.)" 1>&2
    exit 1
fi
if [[ -f "$LIB_ROOT/env_check.sh" ]]; then
    LIB_ENV_CHECK_LOADED= source "$LIB_ROOT/env_check.sh"
else
    echo "❌ lib/env_check.sh를 찾을 수 없습니다: $LIB_ROOT/env_check.sh" 1>&2
    exit 1
fi
if [[ -f "$LIB_ROOT/token.sh" ]]; then
    source "$LIB_ROOT/token.sh"
fi
if [[ -f "$LIB_ROOT/solution_version.sh" ]]; then
    source "$LIB_ROOT/solution_version.sh"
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

# env.sh 없으면 template에서 자동 생성
VL_ENV_FILE="$VL_CONFIG_DIR/env.sh"
VL_ENV_TEMPLATE="$VL_CONFIG_DIR/env.sh.template"
if [[ ! -f "$VL_ENV_FILE" ]]; then
  if [[ -f "$VL_ENV_TEMPLATE" ]]; then
    cp "$VL_ENV_TEMPLATE" "$VL_ENV_FILE"
    echo -e "${GREEN}✅ env.sh가 template을 기반으로 생성되었습니다.${NC}"
    echo ""
    echo "경로:"
    echo "  $VL_ENV_FILE"
    sleep 2
  else
    echo ""
    echo -e "${RED}❌ env.sh.template을 찾을 수 없습니다.${NC}" 1>&2
    echo "" 1>&2
    echo "경로:" 1>&2
    echo "  $VL_ENV_TEMPLATE" 1>&2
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

# -----------------------------------------------------------------------------
# 3. VL 전용 스크립트 로드
# -----------------------------------------------------------------------------
# 환경 설정 마법사 및 Auth/Bearer 흐름 (env_settings_menu, vl_normalize_portal_auth_env 등)
# 순서: flow → ui → store → steps → wizard  (flow 의 vl_normalize_portal_auth_env 가 먼저 정의되도록)
export SCRIPT_DIR
for _vl_env_part in flow ui store steps wizard; do
    if [[ -f "$SCRIPT_DIR/scripts/common/env/${_vl_env_part}.sh" ]]; then
        source "$SCRIPT_DIR/scripts/common/env/${_vl_env_part}.sh"
    fi
done
unset _vl_env_part

# 로거 공용 함수 로드
if [[ -f "$LIB_ROOT/logger.sh" ]]; then
    source "$LIB_ROOT/logger.sh"
fi

## 메뉴/시나리오 선택 로직 분리: scripts/common/menu.sh 로드 (견고성 강화)
if [[ -f "$SCRIPT_DIR/scripts/common/menu.sh" ]]; then
    source "$SCRIPT_DIR/scripts/common/menu.sh"
fi

## Docker·Helm 이미지 Push (메뉴 [r] run_repo_wizard)
if [[ -f "$SCRIPT_DIR/scripts/common/pipeline/repo/repo.sh" ]]; then
    # shellcheck disable=SC1091
    source "$SCRIPT_DIR/scripts/common/pipeline/repo/repo.sh"
fi

## 시나리오 실행 후 K8S 클러스터 내 검증 (메뉴 [p] run_post_wizard)
if [[ -f "$SCRIPT_DIR/scripts/common/pipeline/post/post.sh" ]]; then
    # shellcheck disable=SC1091
    source "$SCRIPT_DIR/scripts/common/pipeline/post/post.sh"
fi

## 일괄 실행 (메뉴 [b])
if [[ -f "$SCRIPT_DIR/scripts/common/batch/all_scenarios_create.sh" ]]; then
    # shellcheck disable=SC1091
    source "$SCRIPT_DIR/scripts/common/batch/all_scenarios_create.sh"
fi

# 최종 점검: 여전히 없으면 오류 안내 후 종료
if ! declare -f menu_loop >/dev/null 2>&1; then
    echo -e "${RED}❌ menu_loop 함수를 로드하지 못했습니다.${NC}"
    echo "   확인 경로: $SCRIPT_DIR/scripts/common/menu.sh, ./scripts/common/menu.sh"
    exit 1
fi

# =============================================================================
# 메인 루프
# =============================================================================

main() {
    # 종료 시그널 처리 (Ctrl+C, SIGTERM 등)
    trap cleanup_on_exit EXIT INT TERM
    
    # 환경 설정 파일 먼저 로드
    local script_dir
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    # 실행 위치를 프로젝트 루트로 고정하여 메뉴/시나리오 상대경로가 항상 유효하도록 보정
    cd "$script_dir" >/dev/null 2>&1 || true
    if [[ -f "$VL_CONFIG_DIR/env.sh" ]]; then
        source "$VL_CONFIG_DIR/env.sh"
        declare -f vl_normalize_portal_auth_env &>/dev/null && vl_normalize_portal_auth_env
    else
        echo -e "${RED}❌ 환경 설정 파일을 찾을 수 없습니다: $VL_CONFIG_DIR/env.sh${NC}"
        exit 1
    fi
    
    # 메인 루프
    while true; do
        # 환경 선택/초기화는 최초 1회 또는 ENVIRONMENT가 비었을 때만 수행
        if [[ -z "$ENV_BOOTED" || -z "$ENVIRONMENT" ]]; then
            # setup_* 에서 [0]으로 ENVIRONMENT 를 비우면 인증 선택 화면으로 다시 진입
            while true; do
                # env.sh의 ENVIRONMENT는 마지막 선택값. 선택 화면은 매 진입마다 연다.
                unset ENVIRONMENT
                select_environment
                # 최신 env 값을 다시 로드 (AUTH_COOKIE·ACCESS_TOKEN·X_PROVIDER_ID 등)
                source "$VL_CONFIG_DIR/env.sh"
                declare -f vl_normalize_portal_auth_env &>/dev/null && vl_normalize_portal_auth_env

                case "$ENVIRONMENT" in
                    "Auth")
                        setup_auth_environment
                        ;;
                    "Bearer")
                        setup_bearer_environment
                        ;;
                esac
                [[ -n "${ENVIRONMENT:-}" ]] && break
            done
            export ENV_BOOTED="true"
        fi
        
        menu_loop
    done
}

# =============================================================================
# 스크립트 실행
# =============================================================================

# 스크립트가 직접 실행된 경우에만 main 함수 호출
# (sourced 시 return 성공 → main 미호출, 실행 시 return 실패 → main 호출)
if (return 0 2>/dev/null); then
    : # sourced
else
    main "$@"
fi 