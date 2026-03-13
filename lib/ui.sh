#!/bin/bash
# =============================================================================
# lib/ui.sh - 공통 UI: 색상, 헤더, 민감정보 마스킹
# =============================================================================
# 제품(cb, vl) 공통. source 시 ENABLE_COLORS, 터미널 지원 여부로 색상 활성화.
# =============================================================================

# 중복 로딩 방지
if [[ "${LIB_UI_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export LIB_UI_LOADED="true"

# -----------------------------------------------------------------------------
# 스크립트 버전 (lib/VERSION 상단 버전 사용, 미설정 시에만)
# -----------------------------------------------------------------------------
if [[ -z "${SCRIPT_VERSION:-}" ]]; then
  _ui_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if [[ -f "$_ui_dir/VERSION" ]]; then
    _v=$(sed -n '/^[0-9]/p' "$_ui_dir/VERSION" | head -1 | sed 's/[[:space:]#].*//; s/^[[:space:]]*//; s/[[:space:]]*$//')
    [[ -n "$_v" ]] && export SCRIPT_VERSION="$_v"
  fi
  unset -v _ui_dir _v
fi

# -----------------------------------------------------------------------------
# 색상
# -----------------------------------------------------------------------------
if [[ -z "${ENABLE_COLORS:-}" ]]; then
  ENABLE_COLORS="false"
  if [[ -t 1 ]] && command -v tput >/dev/null 2>&1; then
    ncolors=$(tput colors 2>/dev/null)
    if [[ -n "$ncolors" && "$ncolors" =~ ^[0-9]+$ && "$ncolors" -ge 8 ]]; then
      ENABLE_COLORS="true"
    fi
  fi
fi

if [[ "$ENABLE_COLORS" == "true" ]]; then
  export RED='\033[0;31m'
  export GREEN='\033[0;32m'
  export YELLOW='\033[1;33m'
  export BLUE='\033[0;34m'
  export PURPLE='\033[0;35m'
  export CYAN='\033[0;36m'
  export BOLD='\033[1m'
  export NC='\033[0m'
  export WHITE='\033[0;97m'
  export LIGHT_GRAY='\033[0;37m'
  export LIGHT_RED='\033[1;91m'
  export LIGHT_GREEN='\033[1;92m'
  export LIGHT_YELLOW='\033[1;93m'
  export LIGHT_BLUE='\033[1;94m'
  export LIGHT_MAGENTA='\033[1;95m'
  export LIGHT_CYAN='\033[1;96m'
else
  export RED='' GREEN='' YELLOW='' BLUE='' PURPLE='' CYAN='' BOLD='' NC=''
  export WHITE='' LIGHT_GRAY='' LIGHT_RED='' LIGHT_GREEN='' LIGHT_YELLOW=''
  export LIGHT_BLUE='' LIGHT_MAGENTA='' LIGHT_CYAN=''
fi

# -----------------------------------------------------------------------------
# 민감정보 마스킹 (토큰 등 표시용)
# -----------------------------------------------------------------------------
mask_secret() {
  local s="$1"
  if [[ -z "$s" ]]; then
    echo "(empty)"
    return
  fi
  local len=${#s}
  if (( len <= 20 )); then
    echo "$s"
  else
    local start=${s:0:10}
    local end=${s: -10}
    echo "${start}...${end}"
  fi
}

# -----------------------------------------------------------------------------
# 공통 헤더 (cb / vl 공통)
# 사용: print_header   (인자는 사용하지 않음, 기존 호환용으로 받기만 함)
# 환경변수(선택):
#   UI_SUITE_TITLE           상단 제목 (기본: API Automation Test Suite)
#   UI_SUPPORTED_PRODUCTS    지원 제품 목록 (기본: CONTRABASS · VIOLA)
#   UI_TARGET_PRODUCT        현재 제품 (CONTRABASS / VIOLA) — 각 main.sh에서 설정
#   UI_SUB_HEADER            print_header 밑 고정 서브헤더 (미설정 시 UI_TARGET_PRODUCT로 자동 매핑)
#   SCRIPT_VERSION           스크립트 버전 (예: 3.1.0)
#   AUTHOR_TEAM              유지보수 팀 (예: BQA Team)
# -----------------------------------------------------------------------------
# 제품별 서브헤더 기본값 (UI_SUB_HEADER 미설정 시 자동 적용)
_ui_sub_header_for_product() {
  case "${UI_TARGET_PRODUCT:-}" in
    CONTRABASS) echo "CONTRABASS SDS+ API TEST MENU" ;;
    VIOLA)      echo "VIOLA API TEST MENU" ;;
    PRODUCT_MENU) echo "PRODUCT SELECTION MENU" ;;
    *)          echo "" ;;
  esac
}
print_header() {
  local suite="${UI_SUITE_TITLE:-API Automation Test Suite}"
  local supported="${UI_SUPPORTED_PRODUCTS:-CONTRABASS · VIOLA}"
  local target="${UI_TARGET_PRODUCT:-}"
  local sub_header="${UI_SUB_HEADER:-$(_ui_sub_header_for_product)}"
  local version="${SCRIPT_VERSION:-}"
  local author="${AUTHOR_TEAM:-}"
  local target_display="${target}"
  [[ -z "$target" || "$target" == "PRODUCT_MENU" ]] && target_display="-"

  echo ""
  echo ""
  echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo -e "  💻 ${BLUE}${suite}${NC}"
  echo ""
  [[ -n "$supported" ]] && echo -e "  📦 Supported Products : ${supported}"
  echo -e "  🎯 Target Product     : ${BOLD}${LIGHT_CYAN}${target_display}${NC}"
  [[ -n "$version" ]]    && echo -e "  📃 Script Version     : ${version}"
  [[ -n "$author" ]]     && echo -e "  👨🏻‍💻 Maintained by      : ${author}"
  echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  [[ -n "$sub_header" ]] && echo -e "\n  ${CYAN}▸ ${sub_header}${NC}\n"
  echo ""
}
