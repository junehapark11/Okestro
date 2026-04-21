#!/bin/bash
# 공통 UI: 색상, 구분선, preview_secret, print_header, ui_auth_context_label

if [[ "${LIB_UI_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export LIB_UI_LOADED="true"
export AUTHOR_TEAM="${AUTHOR_TEAM:-BQA Team}"

_ui_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "$_ui_dir/VERSION" ]]; then
  _v=$(sed -n '/^[0-9]/p' "$_ui_dir/VERSION" | head -1 | sed 's/[[:space:]#].*//; s/^[[:space:]]*//; s/[[:space:]]*$//')
  [[ -n "$_v" ]] && export SCRIPT_VERSION="$_v"
fi
unset -v _ui_dir _v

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
  # ANSI: $'…' 로 ESC 시퀀스로 저장 (일반 '…' 는 문자 그대로)
  export RED=$'\033[0;31m'
  export GREEN=$'\033[0;32m'
  export YELLOW=$'\033[1;33m'
  export BLUE=$'\033[0;34m'
  export PURPLE=$'\033[0;35m'
  export CYAN=$'\033[0;36m'
  export BOLD=$'\033[1m'
  export NC=$'\033[0m'
  export WHITE=$'\033[0;97m'
  export LIGHT_GRAY=$'\033[0;37m'
  export LIGHT_RED=$'\033[1;91m'
  export LIGHT_GREEN=$'\033[1;92m'
  export LIGHT_YELLOW=$'\033[1;93m'
  export LIGHT_BLUE=$'\033[1;94m'
  export LIGHT_MAGENTA=$'\033[1;95m'
  export LIGHT_CYAN=$'\033[1;96m'
else
  export RED='' GREEN='' YELLOW='' BLUE='' PURPLE='' CYAN='' BOLD='' NC=''
  export WHITE='' LIGHT_GRAY='' LIGHT_RED='' LIGHT_GREEN='' LIGHT_YELLOW=''
  export LIGHT_BLUE='' LIGHT_MAGENTA='' LIGHT_CYAN=''
fi

export UI_DIVIDER_STYLE="${UI_DIVIDER_STYLE:-thick}"
export UI_DIVIDER_CHAR="${UI_DIVIDER_CHAR:-}"
export UI_DIVIDER_WIDTH="${UI_DIVIDER_WIDTH:-100}"
export UI_DIVIDER_WIDTH_MENU="${UI_DIVIDER_WIDTH_MENU:-52}"
export UI_DIVIDER_WIDTH_SECTION="${UI_DIVIDER_WIDTH_SECTION:-76}"
export UI_DIVIDER_COLOR="${UI_DIVIDER_COLOR:-blue}"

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

# 가로 구분선. 인자: thin|dotted|light|thick|double, menu|section|숫자너비, --color [이름]. UI_DIVIDER_* 기본값.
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

# 비밀값 앞·뒤만 표시 (SECRET_PREVIEW_HEAD_LEN / SECRET_PREVIEW_TAIL_LEN).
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

# 메뉴용: Token | Cookie | ? (ACCESS_TOKEN 우선, 없으면 AUTH_COOKIE)
ui_auth_context_label() {
  if [[ -n "${ACCESS_TOKEN:-}" ]]; then
    printf '%s' "Token"
  elif [[ -n "${AUTH_COOKIE:-}" ]]; then
    printf '%s' "Cookie"
  else
    printf '%s' "?"
  fi
}

_ui_sub_header_for_product() {
  case "${UI_TARGET_PRODUCT:-}" in
    CONTRABASS) echo "CONTRABASS API Test" ;;
    CEPH|"CEPH (SDS+)"|CEPH_SDS)
      echo "CEPH (SDS+) API Test" ;;
    VIOLA) echo "VIOLA API Test" ;;
    PRODUCT_MENU) echo "Select Solution" ;;
    *) echo "" ;;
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
