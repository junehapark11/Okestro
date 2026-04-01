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

# UI_DIVIDER_STYLE: thin|dotted|light|thick|double (동의어 ascii|dot|heavy). UI_DIVIDER_CHAR 가 비어 있을 때만 적용.
export UI_DIVIDER_STYLE="${UI_DIVIDER_STYLE:-thick}"
# UI_DIVIDER_CHAR: 한 글자를 반복. 비어 있으면 UI_DIVIDER_STYLE(또는 인자 스타일)로 문자 결정.
export UI_DIVIDER_CHAR="${UI_DIVIDER_CHAR:-}"
export UI_DIVIDER_WIDTH="${UI_DIVIDER_WIDTH:-100}"
export UI_DIVIDER_WIDTH_MENU="${UI_DIVIDER_WIDTH_MENU:-52}"
export UI_DIVIDER_WIDTH_SECTION="${UI_DIVIDER_WIDTH_SECTION:-76}"
# ui_divider --color 시 사용할 색 이름 (기본 blue). red|green|yellow|blue|purple|cyan|white|magenta|gray|light_* 등
export UI_DIVIDER_COLOR="${UI_DIVIDER_COLOR:-blue}"

# 토큰이 알려진 색 이름이면 RED·CYAN 등 변수명을 출력, 아니면 빈 문자열 (대소문자 무시, 서브셸로 nocasematch 격리)
_ui_color_var_from_token() {
  (
    shopt -s nocasematch 2>/dev/null || true
    case "${1:-}" in
      red) echo RED ;;
      green) echo GREEN ;;
      yellow) echo YELLOW ;;
      blue) echo BLUE ;;
      purple|magenta) echo PURPLE ;;
      cyan) echo CYAN ;;
      white) echo WHITE ;;
      gray|light_gray|light-gray) echo LIGHT_GRAY ;;
      light_red) echo LIGHT_RED ;;
      light_green) echo LIGHT_GREEN ;;
      light_yellow) echo LIGHT_YELLOW ;;
      light_blue) echo LIGHT_BLUE ;;
      light_magenta) echo LIGHT_MAGENTA ;;
      light_cyan) echo LIGHT_CYAN ;;
      *) echo "" ;;
    esac
  )
}

_ui_divider_char_for_style() {
  case "${1:-thick}" in
    thin|ascii) printf '%s' '-' ;;
    dotted|dot) printf '%s' '·' ;;
    light) printf '%s' '─' ;;
    thick|heavy) printf '%s' '━' ;;
    double) printf '%s' '═' ;;
    *) printf '%s' '━' ;;
  esac
}

# 가로 구분선(divider).
# 스타일: thin|ascii, dotted|dot, light, thick|heavy, double — UI_DIVIDER_CHAR 비어 있을 때만, 인자 스타일이 UI_DIVIDER_STYLE 보다 우선.
# 너비: UI_DIVIDER_WIDTH*, 숫자, menu, section.
# 색: --color (기본 UI_DIVIDER_COLOR), --color=cyan, --color cyan. 인자 순서 무관.
ui_divider() {
  local use_color=false
  local w=""
  local call_style=""
  local ansi_var nv
  ansi_var=$(_ui_color_var_from_token "${UI_DIVIDER_COLOR:-blue}")
  [[ -z "$ansi_var" ]] && ansi_var=BLUE
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --color)
        use_color=true
        shift
        nv=$(_ui_color_var_from_token "${1:-}")
        if [[ -n "$nv" ]]; then ansi_var="$nv"; shift; fi
        ;;
      --color=*)
        use_color=true
        nv=$(_ui_color_var_from_token "${1#*=}")
        [[ -n "$nv" ]] && ansi_var="$nv"
        shift
        ;;
      thin|ascii) call_style=thin; shift ;;
      dotted|dot) call_style=dotted; shift ;;
      light) call_style=light; shift ;;
      thick|heavy) call_style=thick; shift ;;
      double) call_style=double; shift ;;
      menu)    w="${UI_DIVIDER_WIDTH_MENU:-52}"; shift ;;
      section) w="${UI_DIVIDER_WIDTH_SECTION:-76}"; shift ;;
      *)
        [[ "$1" =~ ^[0-9]+$ ]] && w=$1
        shift
        ;;
    esac
  done
  [[ -z "$w" ]] && w="${UI_DIVIDER_WIDTH:-100}"
  local c=""
  if [[ -n "${UI_DIVIDER_CHAR:-}" ]]; then
    c="$UI_DIVIDER_CHAR"
  else
    c="$(_ui_divider_char_for_style "${call_style:-${UI_DIVIDER_STYLE:-thick}}")"
  fi
  local s="" i
  for ((i = 0; i < w; i++)); do s+="$c"; done
  if [[ "$use_color" == true ]]; then
    echo -e "${!ansi_var}${s}${NC}"
  else
    printf '%s\n' "$s"
  fi
}

# 비밀값·토큰 등을 터미널에 앞/뒤만 잘라 보여 준다 (SECRET_PREVIEW_*_LEN).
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

# print_header의 ▸ 줄 기본값(UI_SUB_HEADER가 없을 때 UI_TARGET_PRODUCT로 결정).
_ui_sub_header_for_product() {
  case "${UI_TARGET_PRODUCT:-}" in
    CONTRABASS) echo "CONTRABASS API TEST MENU" ;;
    VIOLA)      echo "VIOLA API TEST MENU" ;;
    CEPH)       echo "CEPH SDS+ API TEST MENU" ;;
    PRODUCT_MENU) echo "PRODUCT SELECTION MENU" ;;
    *)          echo "" ;;
  esac
}

# 상단 배너(UI_*·SCRIPT_VERSION·AUTHOR_TEAM). 인자는 호환용으로 받기만 하고 쓰지 않음.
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
  ui_divider double --color
  echo -e "  💻 ${BLUE}${suite}${NC}"
  echo ""
  [[ -n "$supported" ]] && echo -e "  📦 Supported Products : ${supported}"
  echo -e "  🎯 Target Product     : ${BOLD}${LIGHT_CYAN}${target_display}${NC}"
  [[ -n "$version" ]]    && echo -e "  📃 Script Version     : ${version}"
  [[ -n "$author" ]]     && echo -e "  👨🏻‍💻 Maintained by      : ${author}"
  ui_divider double --color
  [[ -n "$sub_header" ]] && echo -e "\n  ${CYAN}▸ ${sub_header}${NC}\n"
  echo ""
}