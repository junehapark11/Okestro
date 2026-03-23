#!/bin/bash
# lib/ui.sh — 공통 UI: ANSI 색상, print_header, preview_secret (Contrabass / Viola)
# TTY·tput 기준으로 ENABLE_COLORS 자동 결정(미설정 시).

if [[ "${LIB_UI_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export LIB_UI_LOADED="true"

# SCRIPT_VERSION 미설정 시 lib/VERSION 첫 줄 사용
if [[ -z "${SCRIPT_VERSION:-}" ]]; then
  _ui_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if [[ -f "$_ui_dir/VERSION" ]]; then
    _v=$(sed -n '/^[0-9]/p' "$_ui_dir/VERSION" | head -1 | sed 's/[[:space:]#].*//; s/^[[:space:]]*//; s/[[:space:]]*$//')
    [[ -n "$_v" ]] && export SCRIPT_VERSION="$_v"
  fi
  unset -v _ui_dir _v
fi

# ANSI 색 변수 (ENABLE_COLORS=false 이면 빈 문자열)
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

# preview_secret — 터미널용 축약 표시(앞·뒤 길이 + …). 해시/암호화 아님.
# 길이: SECRET_PREVIEW_HEAD_LEN, SECRET_PREVIEW_TAIL_LEN (기본 25). 짧으면 전체 출력.
preview_secret() {
  local s="$1"
  if [[ -z "$s" ]]; then
    echo "(empty)"
    return
  fi
  local h="${SECRET_PREVIEW_HEAD_LEN:-25}"
  local t="${SECRET_PREVIEW_TAIL_LEN:-25}"
  [[ "$h" =~ ^[0-9]+$ ]] && (( h >= 1 )) || h=25
  [[ "$t" =~ ^[0-9]+$ ]] && (( t >= 1 )) || t=25
  local len=${#s}
  local max=$(( h + 3 + t ))
  if (( len <= max )); then
    echo "$s"
  else
    echo "${s:0:$h}...${s: -$t}"
  fi
}

# UI_SUB_HEADER 없을 때 UI_TARGET_PRODUCT 에 따라 서브헤더 문자열
_ui_sub_header_for_product() {
  case "${UI_TARGET_PRODUCT:-}" in
    CONTRABASS) echo "CONTRABASS SDS+ API TEST MENU" ;;
    VIOLA)      echo "VIOLA API TEST MENU" ;;
    PRODUCT_MENU) echo "PRODUCT SELECTION MENU" ;;
    *)          echo "" ;;
  esac
}

# print_header — 상단 배너(제목·지원 제품·타깃·버전·유지보수). UI_* / SCRIPT_VERSION / AUTHOR_TEAM 으로 설정.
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
