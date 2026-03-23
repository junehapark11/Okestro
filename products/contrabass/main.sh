#!/bin/bash
# =============================================================================
# main.sh - API Automation 진입점 (Contrabass / BF / Ceph SDS+)
# =============================================================================
# - 프로젝트 루트·경로 설정, 공통 lib·env_setup 로드
# - 제품 선택 → 환경변수 설정 → 제품별 메인 실행 (토큰 데몬 자동 관리)
# - 종료 시 토큰 데몬 정리 (trap)
# =============================================================================

# -----------------------------------------------------------------------------
# 1. Bootstrap: 프로젝트 루트 및 경로
# -----------------------------------------------------------------------------
# 하위 모듈(cb_main, ceph_main 등)이 SCRIPT_DIR을 덮어써도 PROJECT_ROOT는 유지
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PROJECT_ROOT
# automation-unified/logs (products/contrabass → ../../logs)
LOG_ROOT="${LOG_ROOT:-$(cd "$PROJECT_ROOT/../.." && pwd)/logs}"
export LOG_ROOT
# automation-unified/lib (products/contrabass → ../../lib)
LIB_ROOT="$(cd "$PROJECT_ROOT/../../lib" && pwd)"
LIB_DIR="$PROJECT_ROOT/lib"
CONFIG_DIR="$PROJECT_ROOT/config"
export LIB_ROOT LIB_DIR CONFIG_DIR
SCRIPT_DIR="$PROJECT_ROOT"
export SCRIPT_DIR
cd "$PROJECT_ROOT"

# -----------------------------------------------------------------------------
# 2. 공통 라이브러리 로드 및 환경 검사 (제품 모듈 source 전에 필수)
# -----------------------------------------------------------------------------
# 공통 UI (색상, print_header, preview_secret) — 상위 lib/ui.sh 사용
if [[ -f "$LIB_ROOT/ui.sh" ]]; then
  source "$LIB_ROOT/ui.sh"
  export UI_TARGET_PRODUCT="CONTRABASS"
  export SCRIPT_VERSION="${SCRIPT_VERSION:-3.1.0}"
  export AUTHOR_TEAM="${AUTHOR_TEAM:-BQA Team}"
else
  echo "❌ lib/ui.sh를 찾을 수 없습니다: $LIB_ROOT/ui.sh (automation-unified 레포 루트에서 실행해 주세요.)" 1>&2
  exit 1
fi
if [[ -f "$LIB_ROOT/env_check.sh" ]]; then
  source "$LIB_ROOT/env_check.sh"
else
  echo "❌ lib/env_check.sh를 찾을 수 없습니다: $LIB_ROOT/env_check.sh" 1>&2
  exit 1
fi

# run.sh에서 이미 env_check 수행 시 건너뜀 (JQ_PATH, CURL_PATH 상속)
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

# -----------------------------------------------------------------------------
# 3. Cleanup: 토큰 데몬·로그 정리 (lib/token.sh, trap에서 호출)
# -----------------------------------------------------------------------------
if [[ -f "$LIB_ROOT/token.sh" ]]; then
  source "$LIB_ROOT/token.sh"
fi

cleanup_on_exit() {
    if [[ "${CLEANUP_DONE:-false}" == "true" ]]; then
        return 0
    fi
    export CLEANUP_DONE=true
    local log_dir="${LOG_ROOT:-}"
    [[ -z "$log_dir" ]] && log_dir="$(cd "${PROJECT_ROOT:-$(pwd)}/../.." 2>/dev/null && pwd)/logs"
    if declare -f cleanup_token_on_exit >/dev/null 2>&1; then
        cleanup_token_on_exit "$log_dir" "token_cli.sh daemon"
    else
        echo "🛑 [TOKEN] token_cleanup.sh 미로드, pkill fallback만 수행"
        pkill -f "token_cli.sh daemon" 2>/dev/null || true
    fi
}

# -----------------------------------------------------------------------------
# 4. 제품 모듈 로드 (contrabass_main, bf_main, ceph_main 등 제공)
# -----------------------------------------------------------------------------
source "$PROJECT_ROOT/scripts/contrabass/cb_main.sh"
source "$PROJECT_ROOT/scripts/bf_3.0.4.23/bf_main.sh"
if [[ -f "$PROJECT_ROOT/scripts/sds_plus/ceph_main.sh" ]]; then
  source "$PROJECT_ROOT/scripts/sds_plus/ceph_main.sh"
fi

# -----------------------------------------------------------------------------
# 5. Trap 등록 (제품 모듈 source 이후 등록 → main 쪽 cleanup이 최종 적용)
# -----------------------------------------------------------------------------
trap 'cleanup_on_exit; exit 0' INT TERM
trap 'if [[ "${CLEANUP_DONE:-false}" != "true" ]]; then cleanup_on_exit; fi' EXIT

# -----------------------------------------------------------------------------
# 6. 메인 루프: 제품 선택 → 환경변수 설정 → 제품 실행
# -----------------------------------------------------------------------------
CONTRABASS_ENV_RETRY=false
while true; do
    # 6-1. 제품 선택 (Contrabass / BF / Ceph) — rc=100 시 환경설정 복귀 시 건너뜀
    if [[ "$CONTRABASS_ENV_RETRY" != "true" ]]; then
    clear
    print_header "CONTRABASS SDS+ MENU"
    echo "📍 제품 선택"
    echo ""
    echo -e " ${CYAN}[1]${NC} CONTRABASS"
    echo -e " ${CYAN}[2]${NC} CEPH (SDS+)"
    echo -e " ${CYAN}[3]${NC} BF (3.0.4.23)"
    echo ""
    echo -e " ${CYAN}[0]${NC} 🔙 제품 선택으로 돌아가기"
    echo ""

    read -rp "Select> " main_choice
    case "$main_choice" in
      1)
        PRODUCT="CONTRABASS"
        ;;
      2)
        PRODUCT="Ceph"
        ;;
      3)
        PRODUCT="BF"
        ;;
      0)
        echo ""
        echo -e "${GREEN}🔙 제품 선택 메뉴로 돌아갑니다.${NC}"
        sleep 2
        export SUPPRESS_CLEANUP_MESSAGE=1
        break
        ;;
      *)
        echo "⚠️ 잘못된 입력입니다. 다시 시도해주세요."
        sleep 1
        continue
        ;;
    esac
    fi
    CONTRABASS_ENV_RETRY=false

    # 6-2. 환경변수 설정 메뉴 (env_setup은 PROJECT_ROOT 기준으로 재로드)
    if [[ -f "$PROJECT_ROOT/config/env_setup.sh" ]]; then
      source "$PROJECT_ROOT/config/env_setup.sh"
    fi
    ENV_FILE="$PROJECT_ROOT/config/env.sh"
    _write_env_var() {
      local name="$1" val="$2"
      [[ -z "$val" ]] && return 0
      if grep -q "^export ${name}=" "$ENV_FILE" 2>/dev/null; then
        if [[ "$(uname -s)" == "Darwin" ]]; then
          sed -i '' "s|^export ${name}=.*|export ${name}=\"${val}\"|" "$ENV_FILE" 2>/dev/null || true
        else
          sed -i "s|^export ${name}=.*|export ${name}=\"${val}\"|" "$ENV_FILE" 2>/dev/null || true
        fi
      else
        echo "export ${name}=\"${val}\"" >> "$ENV_FILE"
      fi
      source "$ENV_FILE"
    }
    # 환경변수 파일 검사: 없으면 template에서 자동 생성
    if [[ ! -f "$ENV_FILE" ]]; then
      _env_tpl="${PROJECT_ROOT}/config/env.sh.template"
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
      clear
      print_header "환경변수 설정"
      echo "📍 제품: $PRODUCT ｜ 환경 설정"
      echo ""
      show_current_env "$PRODUCT"
      echo ""
      echo -e " ${CYAN}[1]${NC} 새로운 설정 적용"
      echo -e " ${CYAN}[2]${NC} 기존 설정 유지"
      echo ""
      echo -e " ${CYAN}[0]${NC} 이전 메뉴로 돌아가기"
      echo ""
      read -rp "Select> " env_setup_choice
      env_setup_choice="${env_setup_choice//[[:space:]]/}"
      env_setup_choice="${env_setup_choice:0:1}"
      [[ "$env_setup_choice" == "１" ]] && env_setup_choice="1"
      [[ "$env_setup_choice" == "２" ]] && env_setup_choice="2"
      [[ "$env_setup_choice" == "０" ]] && env_setup_choice="0"
      case "$env_setup_choice" in
        1)
          if [[ "$PRODUCT" == "Ceph" ]]; then
            source "$ENV_FILE" 2>/dev/null || true
            echo ""
            echo "📌 Ceph 공급자(Provider) 선택 (선택한 값은 env.sh에 즉시 저장됩니다)"
            select_ceph_provider
            pvr=$?
            if [[ $pvr -eq 2 ]]; then
              continue
            fi
            if [[ $pvr -ne 0 ]]; then
              echo "❌ 공급자 선택이 필요합니다."
              read -rp "Press Enter to continue..." _
              continue
            fi
            _write_env_var CEPH_PROVIDER_ID "$CEPH_PROVIDER_ID"
            echo "→ env.sh에 CEPH_PROVIDER_ID 반영됨"
            echo ""
            input_result=0
            break
          else
            input_env_values "$PRODUCT"
            input_result=$?
            if [[ $input_result -eq 100 ]]; then
              continue
            elif [[ $input_result -eq 98 ]]; then
              continue
            elif [[ $input_result -eq 99 ]]; then
              continue
            elif [[ $input_result -eq 0 ]]; then
              break
            elif [[ $input_result -eq 97 ]]; then
              break
            else
              echo "⚠️ 예상치 못한 리턴 코드: $input_result"
              continue
            fi
          fi
          ;;
        2)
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

    # 환경 설정 완료(1 새로 입력 후 적용/유지, 또는 2 기존 설정 사용) 시 제품 실행
    # input_result: 0=새 설정 적용, 97=기존 설정 유지, 미설정 시(2 선택)는 실행만 함
    if [[ "$env_setup_choice" == "1" && ("${input_result:-99}" -eq 0 || "${input_result:-99}" -eq 97) ]] || [[ "$env_setup_choice" == "2" ]]; then
      # (env.sh 검사는 메뉴 진입 직전 한 곳에서만 수행)
      # Contrabass 새로 입력 후: DOMAIN 기준으로 BF_DOMAIN, CEPH_DOMAIN 자동 반영 (동일 베이스 URL 가정)
      if [[ "$PRODUCT" == "CONTRABASS" && "$env_setup_choice" == "1" && "${input_result:-}" -eq 0 ]]; then
        source "$ENV_FILE" 2>/dev/null || true
        if [[ -n "${DOMAIN:-}" && "$DOMAIN" == *"/v1/"* ]]; then
          _base="${DOMAIN%%/v1/*}/v1"
          if [[ -f "$ENV_FILE" ]]; then
            if [[ "$(uname -s)" == "Darwin" ]]; then
              sed -i '' "s|^export[[:space:]]*BF_DOMAIN[[:space:]]*=.*|export BF_DOMAIN=\"${_base}/bootfactory\"|" "$ENV_FILE" 2>/dev/null || true
              sed -i '' "s|^export[[:space:]]*CEPH_DOMAIN[[:space:]]*=.*|export CEPH_DOMAIN=\"${_base}/storage/ceph/api\"|" "$ENV_FILE" 2>/dev/null || true
            else
              sed -i "s|^export[[:space:]]*BF_DOMAIN[[:space:]]*=.*|export BF_DOMAIN=\"${_base}/bootfactory\"|" "$ENV_FILE" 2>/dev/null || true
              sed -i "s|^export[[:space:]]*CEPH_DOMAIN[[:space:]]*=.*|export CEPH_DOMAIN=\"${_base}/storage/ceph/api\"|" "$ENV_FILE" 2>/dev/null || true
            fi
          fi
          unset _base
        fi
      fi
      case "$PRODUCT" in
        CONTRABASS)
          source "$ENV_FILE" 2>/dev/null || true
          # 기존 설정 유지 선택 시 필수 환경변수 사전 검증 → 누락 시 환경설정 화면으로 복귀
          if [[ "$env_setup_choice" == "2" ]]; then
            _missing=()
            [[ -z "${DOMAIN:-}" ]] && _missing+=("DOMAIN")
            [[ -z "${PROJECT_ID:-}" ]] && _missing+=("PROJECT_ID")
            [[ -z "${PROVIDER_ID:-}" ]] && _missing+=("PROVIDER_ID")
            [[ -z "${IMAGE_ID:-}" ]] && _missing+=("IMAGE_ID")
            [[ -z "${COOKIE_HEADER:-}" && -z "${ACCESS_TOKEN:-}" ]] && _missing+=("COOKIE_HEADER 또는 ACCESS_TOKEN (둘 중 하나 필수)")
            if [[ ${#_missing[@]} -gt 0 ]]; then
              echo ""
              echo "❌ 필수 환경 변수가 설정되어 있지 않습니다."
              echo ""
              echo "다음 변수가 필요합니다:"
              for _m in "${_missing[@]}"; do
                echo -e "  - ${RED}${_m}${NC}"
              done
              echo ""
              echo "ℹ️ 환경 설정 화면으로 이동합니다."
              echo ""
              read -rp "Enter 키를 누르면 계속합니다... " _
              CONTRABASS_ENV_RETRY=true
              continue
            fi
          fi
          clear
          print_header
          source "$ENV_FILE"
          TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
          token_print_starting
          start_contrabass_token_daemon
          sleep 5
          source "$ENV_FILE"
          # 새로 입력 + "새로운 설정 적용" 선택 시에만 공급자/프로젝트/이미지 선택; "기존 설정 유지" 또는 "기존 설정 사용"이면 건너뜀
          if [[ "$env_setup_choice" == "1" && "${input_result:-}" -eq 0 ]]; then
            source "$PROJECT_ROOT/scripts/contrabass/cb_select_provider.sh"
            source "$PROJECT_ROOT/scripts/contrabass/cb_select_project.sh"
            source "$PROJECT_ROOT/scripts/contrabass/cb_select_image.sh"
            echo ""
            echo "📌 1/3 공급자 선택 (선택한 값은 env.sh에 즉시 저장됩니다)"
            select_contrabass_provider
            pvr=$?
            if [[ $pvr -eq 2 ]]; then
              continue
            fi
            if [[ $pvr -ne 0 ]]; then
              echo "❌ 공급자 선택이 필요합니다."
              read -rp "Press Enter to continue..." _
              continue
            fi
            _write_env_var PROVIDER_ID "$PROVIDER_ID"
            _write_env_var BF_PROVIDER_ID "$PROVIDER_ID"
            echo "→ env.sh에 PROVIDER_ID, BF_PROVIDER_ID 반영됨"
            echo ""
            echo "📌 2/3 프로젝트 선택"
            select_contrabass_project
            prc=$?
            if [[ $prc -eq 2 ]]; then
              read -rp "Press Enter to continue..." _
              continue
            fi
            if [[ $prc -ne 0 ]]; then
              echo "❌ 프로젝트 선택이 필요합니다."
              read -rp "Press Enter to continue..." _
              continue
            fi
            _write_env_var PROJECT_ID "$PROJECT_ID"
            echo "→ env.sh에 PROJECT_ID 반영됨"
            echo ""
            echo "📌 3/3 이미지 선택"
            if ! select_contrabass_image; then
              rc=$?
              if [[ $rc -eq 2 ]]; then
                read -rp "Press Enter to continue..." _
                continue
              fi
              echo "❌ 이미지 선택이 필요합니다."
              read -rp "Press Enter to continue..." _
              continue
            fi
            _write_env_var IMAGE_ID "$IMAGE_ID"
            echo "→ env.sh에 IMAGE_ID 반영됨"
            echo ""
          fi
          source "$ENV_FILE"
          cd "$PROJECT_ROOT/scripts/contrabass"
          source "$ENV_FILE"
          while true; do
            contrabass_main
            rc=$?
            case "$rc" in
              0) continue ;;     # 환경 선택으로 복귀
              100) break ;;      # 환경변수 누락 → 환경설정 화면으로 복귀
              1|2) break ;;      # 상위 메뉴로 복귀
            esac
          done
          if [[ "$rc" == "100" ]]; then
            echo ""
            echo "📍 환경변수 설정 화면으로 이동합니다."
            read -rp "Press Enter to continue..." _
            CONTRABASS_ENV_RETRY=true
            continue
          fi
          cd "$PROJECT_ROOT"
          TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
          token_print_stopping
          source "$ENV_FILE"
          stop_contrabass_token_daemon
          ;;
        Ceph)
          clear
          print_header
          if [[ ! -f "$PROJECT_ROOT/scripts/sds_plus/ceph_main.sh" ]]; then
            echo "❌ Ceph SDS+ 스크립트를 찾을 수 없습니다."
            read -rp "Press Enter to continue..." _
            continue
          fi
          source "$ENV_FILE"
          if [[ "$env_setup_choice" == "2" ]] && [[ -z "${CEPH_PROVIDER_ID:-}" ]]; then
            echo ""
            echo "❌ CEPH_PROVIDER_ID가 설정되지 않았습니다."
            echo "   1) 환경변수 설정 (새로 입력)을 선택한 뒤 공급자를 선택해주세요."
            echo ""
            read -rp "Press Enter to continue..." _
            continue
          fi
          TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
          token_print_starting
          cd "$PROJECT_ROOT/scripts/sds_plus"
          source "$ENV_FILE"
          start_ceph_token_daemon
          source "$ENV_FILE"
          while true; do
            ceph_main
            rc=$?
            case "$rc" in
              0) continue ;;
              1|2) break ;;
            esac
          done
          TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
          token_print_stopping
          source "$ENV_FILE"
          stop_ceph_token_daemon
          cd "$PROJECT_ROOT"
          ;;
        BF)
          clear
          print_header
          TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
          token_print_starting
          source "$ENV_FILE"
          start_bf_token_daemon
          source "$ENV_FILE"
          cd "$PROJECT_ROOT/scripts/bf_3.0.4.23"
          source "$ENV_FILE"
          while true; do
            bf_main
            rc=$?
            case "$rc" in
              0) break ;;
              *) break ;;
            esac
          done
          cd "$PROJECT_ROOT"
          TOKEN_LOG_FILE="${TOKEN_LOG_FILE:-$LOG_ROOT/token.log}"
          token_print_stopping
          source "$ENV_FILE"
          stop_bf_token_daemon
          ;;
      esac
    fi
done
