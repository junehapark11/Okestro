#!/bin/bash
# 공통 UI: 색상, 구분선, preview_secret, print_header, ui_auth_context_label

# 중복 source 방지
if [[ "${LIB_UI_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export LIB_UI_LOADED="true"
export AUTHOR_TEAM="${AUTHOR_TEAM:-클라우드SRE팀 | 사업QA파트}"
export UI_PROVIDER="${UI_PROVIDER:-OKESTRO}"

# lib/VERSION 첫 줄 → SCRIPT_VERSION
_ui_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "$_ui_dir/VERSION" ]]; then
  _v=$(sed -n '/^[0-9]/p' "$_ui_dir/VERSION" | head -1 | sed 's/[[:space:]#].*//; s/^[[:space:]]*//; s/[[:space:]]*$//')
  [[ -n "$_v" ]] && export SCRIPT_VERSION="$_v"
fi
unset -v _ui_dir _v

# TTY·8색 이상일 때만 ENABLE_COLORS=true (미설정 시)
if [[ -z "${ENABLE_COLORS:-}" ]]; then
  ENABLE_COLORS="false"
  if [[ -t 1 ]] && command -v tput >/dev/null 2>&1; then
    ncolors=$(tput colors 2>/dev/null)
    if [[ -n "$ncolors" && "$ncolors" =~ ^[0-9]+$ && "$ncolors" -ge 8 ]]; then
      ENABLE_COLORS="true"
    fi
  fi
fi

# ANSI 색상 export ($'…' 로 ESC; 비활성 시 빈 문자열)
if [[ "$ENABLE_COLORS" == "true" ]]; then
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
  export LIGHT_BLUE=$'\033[1;94m'
  export LIGHT_MAGENTA=$'\033[1;95m'
  export LIGHT_CYAN=$'\033[1;96m'
else
  export RED='' GREEN='' YELLOW='' BLUE='' PURPLE='' CYAN='' BOLD='' NC=''
  export WHITE='' LIGHT_GRAY=''
  export LIGHT_BLUE='' LIGHT_MAGENTA='' LIGHT_CYAN=''
fi

# ui_divider 기본 스타일·너비·색
export UI_DIVIDER_STYLE="${UI_DIVIDER_STYLE:-thick}"
export UI_DIVIDER_CHAR="${UI_DIVIDER_CHAR:-}"
export UI_DIVIDER_WIDTH="${UI_DIVIDER_WIDTH:-120}"
export UI_DIVIDER_WIDTH_MENU="${UI_DIVIDER_WIDTH_MENU:-52}"
export UI_DIVIDER_WIDTH_SECTION="${UI_DIVIDER_WIDTH_SECTION:-76}"
export UI_DIVIDER_COLOR="${UI_DIVIDER_COLOR:-blue}"

# 색상 토큰(예: blue) → export 변수명(예: BLUE)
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
      light_blue) echo LIGHT_BLUE ;;
      light_magenta) echo LIGHT_MAGENTA ;;
      light_cyan) echo LIGHT_CYAN ;;
      *) echo "" ;;
    esac
  )
}

# 구분선 스타일 → 출력 문자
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

# 가로 구분선 (스타일·너비·--color·--label)
ui_divider() {
  local use_color=false
  local w=""
  local call_style=""
  local label=""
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
      --label)
        shift
        label="${1:-}"
        [[ $# -gt 0 ]] && shift
        ;;
      --label=*)
        label="${1#*=}"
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
  [[ -z "$w" ]] && w="${UI_DIVIDER_WIDTH:-120}"
  local c=""
  if [[ -n "${UI_DIVIDER_CHAR:-}" ]]; then
    c="$UI_DIVIDER_CHAR"
  else
    c="$(_ui_divider_char_for_style "${call_style:-${UI_DIVIDER_STYLE:-thick}}")"
  fi
  local s="" i
  for ((i = 0; i < w; i++)); do s+="$c"; done
  if [[ -n "$label" ]]; then
    local prefix="${c}${c}[ ${label} ]"
    s="${prefix}${s:${#prefix}}"
  fi
  if [[ "$use_color" == true ]]; then
    echo -e "${!ansi_var}${s}${NC}"
  else
    printf '%s\n' "$s"
  fi
}

# 토큰·비밀값 앞뒤만 표시 (SECRET_PREVIEW_HEAD_LEN / TAIL_LEN)
preview_secret() {
  local s="$1"
  if [[ -z "$s" ]]; then
    echo "(empty)"
    return
  fi
  local h="${SECRET_PREVIEW_HEAD_LEN:-35}"
  local t="${SECRET_PREVIEW_TAIL_LEN:-35}"
  [[ "$h" =~ ^[0-9]+$ ]] && (( h >= 1 )) || h=35
  [[ "$t" =~ ^[0-9]+$ ]] && (( t >= 1 )) || t=35
  local len=${#s}
  local max=$(( h + 3 + t ))
  if (( len <= max )); then
    echo "$s"
  else
    echo "${s:0:$h}...${s: -$t}"
  fi
}

# 메뉴 인증 라벨 (CONTRABASS_AUTH_MODE 우선, 없으면 ACCESS_TOKEN/AUTH_COOKIE)
ui_auth_context_label() {
  case "${CONTRABASS_AUTH_MODE:-}" in
    cookie) printf '%s' "Cookie"; return ;;
    token)  printf '%s' "Token"; return ;;
  esac
  if [[ -n "${ACCESS_TOKEN:-}" ]]; then
    printf '%s' "Token"
  elif [[ -n "${AUTH_COOKIE:-}" ]]; then
    printf '%s' "Cookie"
  else
    printf '%s' "?"
  fi
}

# UI_TARGET_PRODUCT별 print_header 서브 타이틀
_ui_sub_header_for_product() {
  case "${UI_TARGET_PRODUCT:-}" in
    CONTRABASS) echo "CONTRABASS API Test" ;;
    CEPH|"CEPH (SDS+)"|CEPH_SDS)
      echo "CEPH (SDS+) API Test" ;;
    VIOLA) echo "VIOLA API Test" ;;
    REPORT|REPORT_MERGE) echo "결과서 생성" ;;
    PRODUCT_MENU) echo "Run Test Suite" ;;
    *) echo "" ;;
  esac
}

# 진입 배너 (제품·버전·서브 타이틀)
print_header() {
  local suite="${UI_SUITE_TITLE:-Test Automation Tool}"
  local supported="${UI_SUPPORTED_PRODUCTS:-CONTRABASS · VIOLA}"
  local target="${UI_TARGET_PRODUCT:-}"
  local sub_header="${UI_SUB_HEADER:-$(_ui_sub_header_for_product)}"
  local version="${SCRIPT_VERSION:-}"
  local author="${AUTHOR_TEAM:-}"
  local provider="${UI_PROVIDER:-OKESTRO}"
  local target_display="${target}"
  local version_display=""
  [[ -z "$target" || "$target" == "PRODUCT_MENU" ]] && target_display="-"
  [[ -n "$version" ]] && version_display="  /  v${version#v}"

  # echo ""
  # echo ""
  # ui_divider double --color
  # echo -e "  💻 ${BLUE}${suite}${NC}"
  # echo ""
  # [[ -n "$supported" ]] && echo -e "  📦 Supported Products : ${supported}"
  # echo -e "  🎯 Target Product     : ${BOLD}${LIGHT_CYAN}${target_display}${NC}"
  # [[ -n "$version" ]]    && echo -e "  🔖 Script Version     : ${version}"
  # [[ -n "$author" ]]     && echo -e "  🔧 Maintained by      : ${author}"
  # ui_divider double --color

  # echo ""
  # echo ""
  # ui_divider thick --color blue --label "💻 ${suite}"
  # echo ""
  # [[ -n "$supported" ]] && echo -e "  📦 Supported Products : ${supported}"
  # echo -e "  🎯 Target Product     : ${BOLD}${LIGHT_CYAN}${target_display}${NC}"
  # [[ -n "$version" ]]    && echo -e "  🔖 Tool Version       : ${version}"
  # [[ -n "$author" ]]     && echo -e "  🔧 Maintained by      : ${author}"
  # ui_divider thick --color blue

  echo ""
  echo ""
  ui_divider thick --color blue
  echo -e "  💻 ${BLUE}${suite^^}${version_display}${NC}"
  ui_divider thick --color blue
  echo ""
  [[ -n "$supported" ]] && echo -e "  📦 Products        ${supported}"
  echo -e "  🎯 Target          ${BOLD}${LIGHT_CYAN}${target_display}${NC}"
  [[ -n "$provider" ]]  && echo -e "  🏢 Provider        ${provider}"
  [[ -n "$author" ]]    && echo -e "  🔧 Maintainer      ${author}"
  echo ""
  ui_divider thick --color blue
  [[ -n "$sub_header" ]] && echo -e "\n  ${CYAN}▸ ${sub_header}${NC}\n"
  echo ""
}
