#!/bin/bash
# lib/solution_version.sh — BootFactory 설치 솔루션 API에서 버전 조회 (cb, vl 공용)
# GET {BF_BASE}/api/solution/installed → data[] 중 solutionType 일치 항목의 .version
# 의존: curl (CURL_PATH), jq (JQ_CMD / JQ_PATH / PATH)
#
# 환경: BF_DOMAIN(권장) 또는 DOMAIN(BF_DOMAIN 미설정 시 .../v1 → .../v1/bootfactory 파생),
#       ACCESS_TOKEN 또는 AUTH_COOKIE, PROJECT_ID(선택)

if [[ "${LIB_SOLUTION_VERSION_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export LIB_SOLUTION_VERSION_LOADED="true"

# DOMAIN에서 .../v1 베이스 추출 (products/contrabass/config/env_setup.sh get_domain_base 와 동일)
_sv_get_domain_base() {
  local domain="$1"
  if [[ -n "$domain" && "$domain" == *"/v1/"* ]]; then
    echo "${domain%%/v1/*}/v1"
  else
    echo ""
  fi
}

# BootFactory API 베이스 URL (끝 슬래시 없음)
sv_resolve_bf_api_base() {
  local bf="${BF_DOMAIN:-}"
  if [[ -n "$bf" ]]; then
    echo "${bf%/}"
    return 0
  fi
  local base
  base=$(_sv_get_domain_base "${DOMAIN:-}")
  if [[ -n "$base" ]]; then
    echo "${base}/bootfactory"
    return 0
  fi
  return 1
}

_sv_jq_cmd() {
  if [[ -n "${JQ_CMD:-}" ]]; then
    echo "$JQ_CMD"
  elif [[ -n "${JQ_PATH:-}" ]]; then
    echo "$JQ_PATH"
  else
    command -v jq >/dev/null 2>&1 && echo "jq" || echo "jq"
  fi
}

_sv_sync_auth_env_from_file() {
  if declare -f reload_token_env &>/dev/null; then
    reload_token_env 2>/dev/null || true
    return 0
  fi
  local _ef=""
  for _ef in "${TOKEN_ENV_FILE:-}" "${ENV_FILE:-}"; do
    if [[ -n "$_ef" && -f "$_ef" ]]; then
      # shellcheck source=/dev/null
      source "$_ef"
      return 0
    fi
  done
}

# 설치 솔루션 목록에서 지정 타입의 버전 문자열을 stdout에 출력
# 인자: [solution_type] — 기본 CONTRABASS
# 성공 시 0, 못 찾거나 호출 불가 시 1
fetch_installed_solution_version() {
  local solution_type="${1:-CONTRABASS}"
  local bf_base
  if ! bf_base=$(sv_resolve_bf_api_base); then
    bf_base=""
  fi
  if [[ -z "$bf_base" ]]; then
    return 1
  fi
  _sv_sync_auth_env_from_file
  if [[ -z "${ACCESS_TOKEN:-}" && -z "${AUTH_COOKIE:-}" ]]; then
    return 1
  fi

  local url="${bf_base%/}/api/solution/installed"
  local curl_bin="${CURL_PATH:-curl}"
  local -a opts=(-ks)
  opts+=(-H "Content-Type: application/json")
  [[ -n "${ACCESS_TOKEN:-}" ]] && opts+=(-H "Authorization: Bearer $ACCESS_TOKEN")
  [[ -z "${ACCESS_TOKEN:-}" && -n "${AUTH_COOKIE:-}" ]] && opts+=(-H "Cookie: ${AUTH_COOKIE:-}")
  [[ -n "${PROJECT_ID:-}" ]] && opts+=(-H "X-Project-Id: $PROJECT_ID")

  local resp
  resp=$("$curl_bin" "${opts[@]}" -X GET "$url" 2>/dev/null) || return 1
  [[ -z "$resp" ]] && return 1

  local jq_c
  jq_c=$(_sv_jq_cmd)
  local rc
  # 일부 응답은 returnCode 대신 code/status, 숫자/문자 혼용
  rc=$(echo "$resp" | "$jq_c" -r '(.returnCode // .code // .status // empty) | if . == null then empty elif type == "number" then tostring else . end' 2>/dev/null)
  [[ "$rc" != "200" && "$rc" != "201" ]] && return 1

  local ver
  # .data가 배열이 아니라 단일 객체인 경우(레거시/게이트웨이)도 처리, solutionType 대소문자 무시
  ver=$(echo "$resp" | "$jq_c" -r --arg st "$solution_type" '
    .data as $d |
    (
      if ($d | type) == "array" then $d
      elif ($d | type) == "object" and (($d | has("solutionType")) or ($d | has("type"))) then [$d]
      else [] end
    )[]
    | select((.solutionType // .type // "") | test("^" + $st + "$"; "i"))
    | .version // empty
  ' 2>/dev/null | head -1)

  [[ -z "$ver" || "$ver" == "null" ]] && return 1
  printf '%s' "$ver"
  return 0
}
