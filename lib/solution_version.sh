#!/bin/bash
# BootFactory GET /api/solution/installed — 설치 솔루션 버전 조회 (cb·vl 공용)
# 필요 env: BF_DOMAIN 또는 DOMAIN, ACCESS_TOKEN 또는 AUTH_COOKIE · 의존: curl, jq

# 중복 source 방지
if [[ "${LIB_SOLUTION_VERSION_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export LIB_SOLUTION_VERSION_LOADED="true"

# DOMAIN에서 /v1 베이스 URL 추출
_sv_get_domain_base() {
  local domain="$1"
  if [[ -n "$domain" && "$domain" == *"/v1/"* ]]; then
    echo "${domain%%/v1/*}/v1"
  else
    echo ""
  fi
}

# BootFactory API 베이스 URL 반환 (끝 슬래시 없음)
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

# jq 실행 경로 반환
_sv_jq_cmd() {
  if [[ -n "${JQ_CMD:-}" ]]; then
    echo "$JQ_CMD"
  elif [[ -n "${JQ_PATH:-}" ]]; then
    echo "$JQ_PATH"
  else
    command -v jq >/dev/null 2>&1 && echo "jq" || echo "jq"
  fi
}

# TOKEN_ENV_FILE·ENV_FILE에서 인증 변수 갱신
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

# solution_type(CONTRABASS|VIOLA|OKESTRO_CEPH)에 해당하는 version을 stdout 출력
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

  # GET /api/solution/installed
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

  # 응답 returnCode 검증
  local jq_c
  jq_c=$(_sv_jq_cmd)
  local rc
  rc=$(echo "$resp" | "$jq_c" -r '(.returnCode // .code // .status // empty) | if . == null then empty elif type == "number" then tostring else . end' 2>/dev/null)
  [[ "$rc" != "200" && "$rc" != "201" && "$rc" != "OK" ]] && return 1

  # data[]에서 solution_type 일치 항목의 version 추출
  local ver
  ver=$(echo "$resp" | "$jq_c" -r --arg st "$solution_type" '
    .data as $d |
    (
      if ($d | type) == "array" then $d
      elif ($d | type) == "object" and (($d | has("solutionType")) or ($d | has("type"))) then [$d]
      else [] end
    )[]
    | select((.solutionType // .type // "") == $st)
    | .version // empty
  ' 2>/dev/null | head -1)

  [[ -z "$ver" || "$ver" == "null" ]] && return 1
  printf '%s' "$ver"
  return 0
}
