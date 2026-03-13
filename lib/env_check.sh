#!/bin/bash
# =============================================================================
# lib/env_check.sh - 환경 검사 (Bash, jq, curl). jq/curl은 tools/ 바이너리 사용.
# =============================================================================
# - check_environment [ROOT]: Bash/jq/curl 검사. JQ_PATH, CURL_PATH export.
# - jq·curl은 레포 루트 tools/ 에 바이너리(jq, curl 등)를 두고 사용.
# - 의존: lib/ui.sh (print_header, 색상). source 전에 ui.sh 로드 권장.
# =============================================================================

# 중복 로딩 방지
if [[ "${LIB_ENV_CHECK_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export LIB_ENV_CHECK_LOADED="true"

# 공통 도구 경로 (레포 루트, 절대경로). 덮어쓰려면 호출 전 COMMON_TOOLS_ROOT 설정
_ENV_CHECK_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMON_TOOLS_ROOT="${COMMON_TOOLS_ROOT:-$(cd "$_ENV_CHECK_LIB_DIR/.." && pwd)}"

# -----------------------------------------------------------------------------
# 내부 검사 (_check_jq/_check_curl는 JQ_PATH/CURL_PATH 설정)
# -----------------------------------------------------------------------------

_check_bash() {
  if [[ -z "${BASH_VERSION:-}" ]]; then
    echo "  ❌ Bash로 실행 중이 아닙니다. (현재: $(ps -p $$ -o comm= 2>/dev/null || echo "unknown"))"
    return 1
  fi
  local required_major="${TEST_BASH_REQUIRED_MAJOR:-4}"
  local required_minor="${TEST_BASH_REQUIRED_MINOR:-0}"
  local major="${BASH_VERSINFO[0]:-0}"
  local minor="${BASH_VERSINFO[1]:-0}"
  if [[ -z "$major" ]]; then
    echo "  ⚠️ Bash 버전을 확인할 수 없습니다. (BASH_VERSION=$BASH_VERSION)"
  elif (( major < required_major || (major == required_major && minor < required_minor) )); then
    echo "  ⚠️ Bash 버전 낮음: $BASH_VERSION (권장: ${required_major}.${required_minor}+)"
    echo "     >> 일부 기능이 정상 동작하지 않을 수 있습니다."
  fi
  echo "  ✔️ Bash: $BASH_VERSION"
  return 0
}

_check_jq() {
  local root="${1:-${PROJECT_ROOT:-.}}"
  if [[ -n "${JQ_PATH:-}" ]] && ( command -v "$JQ_PATH" &>/dev/null || [[ -f "$JQ_PATH" ]] ); then
    echo "  ✔️ jq: $($JQ_PATH --version 2>/dev/null || echo "$JQ_PATH")"
    return 0
  fi
  if command -v jq &>/dev/null; then
    JQ_PATH="jq"
  elif [[ -n "${COMMON_TOOLS_ROOT:-}" && -f "$COMMON_TOOLS_ROOT/tools/jq" ]]; then
    JQ_PATH="$COMMON_TOOLS_ROOT/tools/jq"
    chmod +x "$JQ_PATH" 2>/dev/null
  elif [[ -n "$root" && -f "$root/jq" ]]; then
    JQ_PATH="$root/jq"
    chmod +x "$JQ_PATH" 2>/dev/null
  elif [[ -n "$root" && -f "$root/config/tools/jq" ]]; then
    JQ_PATH="$root/config/tools/jq"
    chmod +x "$JQ_PATH" 2>/dev/null
  elif [[ -f "./jq" ]]; then
    JQ_PATH="./jq"
    chmod +x "$JQ_PATH" 2>/dev/null
  else
    echo "  ❌ jq를 찾을 수 없습니다."
    echo "     >> ${COMMON_TOOLS_ROOT:-<레포 루트>}/tools/jq 바이너리를 넣어주세요."
    return 1
  fi
  echo "  ✔️ jq: $($JQ_PATH --version 2>/dev/null || echo "$JQ_PATH")"
  return 0
}

_check_curl() {
  local root="${1:-${PROJECT_ROOT:-.}}"
  if [[ -n "${CURL_PATH:-}" ]] && ( command -v "$CURL_PATH" &>/dev/null || [[ -f "$CURL_PATH" ]] ); then
    :
  elif command -v curl &>/dev/null; then
    CURL_PATH="curl"
  elif [[ -n "${COMMON_TOOLS_ROOT:-}" && -f "$COMMON_TOOLS_ROOT/tools/curl-linux-x86_64" ]]; then
    CURL_PATH="$COMMON_TOOLS_ROOT/tools/curl-linux-x86_64"
    chmod +x "$CURL_PATH" 2>/dev/null
  elif [[ -n "$root" && -f "$root/curl-linux-x86_64" ]]; then
    CURL_PATH="$root/curl-linux-x86_64"
    chmod +x "$CURL_PATH" 2>/dev/null
  elif [[ -f "./curl-linux-x86_64" ]]; then
    CURL_PATH="./curl-linux-x86_64"
    chmod +x "$CURL_PATH" 2>/dev/null
  else
    echo "  ❌ curl을 찾을 수 없습니다."
    echo "     >> ${COMMON_TOOLS_ROOT:-<레포 루트>}/tools/curl-linux-x86_64 바이너리를 넣어주세요."
    return 1
  fi
  if [[ "$CURL_PATH" == "curl" ]] && command -v curl &>/dev/null; then
    echo "  ✔️ curl: $(command -v curl)"
  else
    echo "  ✔️ curl: $CURL_PATH"
  fi
  return 0
}

# -----------------------------------------------------------------------------
# check_environment [ROOT]
# Bash/jq/curl 검사. JQ_PATH, CURL_PATH export. 실패 시 1, 성공 시 0.
# jq·curl은 tools/ 바이너리 사용 전제 (설치 시도 없음).
# -----------------------------------------------------------------------------
check_environment() {
  local root="${1:-${PROJECT_ROOT:-.}}"

  clear
  if declare -f print_header &>/dev/null; then
    print_header
  fi
  echo ""
  echo "❯❯❯❯❯❯❯❯ Checking environment..."
  echo ""
  if ! _check_bash; then return 1; fi
  if ! _check_jq "$root"; then return 1; fi
  if ! _check_curl "$root"; then return 1; fi
  export JQ_PATH
  export CURL_PATH
  echo ""
  echo -e "${GREEN}✅ Environment check passed.${NC}"
  echo ""
  sleep 1.7
  return 0
}