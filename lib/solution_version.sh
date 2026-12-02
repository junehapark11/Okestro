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

# GET /api/solution/installed JSON (성공 시 stdout)
_sv_fetch_installed_json() {
  local bf_base
  if ! bf_base=$(sv_resolve_bf_api_base); then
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

  local jq_c rc
  jq_c=$(_sv_jq_cmd)
  rc=$(echo "$resp" | "$jq_c" -r '(.returnCode // .code // .status // empty) | if . == null then empty elif type == "number" then tostring else . end' 2>/dev/null)
  [[ "$rc" != "200" && "$rc" != "201" && "$rc" != "OK" ]] && return 1
  printf '%s' "$resp"
  return 0
}

# installed JSON에서 solution_type 항목의 필드 추출
# $3=version|product  (version: 솔루션 버전, product: 제품 버전)
_sv_field_from_installed_json() {
  local json="${1:-}" solution_type="${2:-}" kind="${3:-version}"
  [[ -z "$json" || -z "$solution_type" ]] && return 1
  local jq_c val
  jq_c=$(_sv_jq_cmd)
  val=$(echo "$json" | "$jq_c" -r --arg st "$solution_type" --arg kind "$kind" '
    .data as $d |
    (
      if ($d | type) == "array" then $d
      elif ($d | type) == "object" and (($d | has("solutionType")) or ($d | has("type"))) then [$d]
      else [] end
    )[]
    | select((.solutionType // .type // "") == $st)
    | if $kind == "product" then
        (.productVersion // .product_version // .product.version // .pkgVersion // empty)
      else
        (.version // .solutionVersion // .solution_version // empty)
      end
  ' 2>/dev/null | head -1)
  [[ -z "$val" || "$val" == "null" ]] && return 1
  printf '%s' "$val"
  return 0
}

# installed JSON에서 solution_type(CONTRABASS|VIOLA|OKESTRO_CEPH) version 추출
_sv_version_from_installed_json() {
  _sv_field_from_installed_json "${1:-}" "${2:-}" version
}

# solution_type(CONTRABASS|VIOLA|OKESTRO_CEPH)에 해당하는 version을 stdout 출력
fetch_installed_solution_version() {
  local solution_type="${1:-CONTRABASS}"
  local resp ver
  resp="$(_sv_fetch_installed_json)" || return 1
  ver="$(_sv_version_from_installed_json "$resp" "$solution_type")" || return 1
  printf '%s' "$ver"
  return 0
}

# env.sh 경로 (명시 경로 → TOKEN_ENV_FILE → ENV_FILE)
sv_resolve_env_file() {
  local f="${1:-}"
  if [[ -n "$f" && -f "$f" ]]; then
    printf '%s' "$f"
    return 0
  fi
  if [[ -n "${TOKEN_ENV_FILE:-}" && -f "$TOKEN_ENV_FILE" ]]; then
    printf '%s' "$TOKEN_ENV_FILE"
    return 0
  fi
  if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
    printf '%s' "$ENV_FILE"
    return 0
  fi
  printf ''
  return 1
}

# env.sh export 한 줄 갱신/추가
_sv_upsert_env_var() {
  local key="$1" ver="${2:-}" env_file="${3:-}"
  [[ -z "$key" || -z "$env_file" || ! -f "$env_file" ]] && return 0
  if declare -f update_env_var_impl >/dev/null 2>&1; then
    update_env_var_impl "$key" "$ver" "$env_file"
    return 0
  fi
  awk -v k="$key" -v v="$ver" '
    BEGIN { updated=0 }
    $0 ~ "^export "k"=" {
      printf("export %s=\"%s\"\n", k, v);
      updated=1; next
    }
    { print }
    END { if (updated==0) printf("export %s=\"%s\"\n", k, v) }
  ' "$env_file" > "$env_file.tmp" && mv "$env_file.tmp" "$env_file"
}

# SOLUTION_VERSION·SOLUTION_VERSION_<TYPE>을 프로세스·env.sh에 반영
sv_persist_solution_version() {
  local ver="${1:-}"
  local env_file=""
  local key="${3:-SOLUTION_VERSION}"
  env_file=$(sv_resolve_env_file "${2:-}") || env_file=""
  export "${key}=${ver}"
  [[ "$key" == "SOLUTION_VERSION" ]] && export SOLUTION_VERSION="$ver"
  _sv_upsert_env_var "$key" "$ver" "$env_file"
}

# 설치 솔루션 버전 1회 조회 후 타입별·현재 제품 SOLUTION_VERSION 보관
# $1=표시용 타입(CONTRABASS|VIOLA|OKESTRO_CEPH)  $2=env.sh
sv_capture_installed_version() {
  local solution_type="${1:-}"
  local env_file="${2:-}"
  local resp="" ver="" st="" key=""
  env_file=$(sv_resolve_env_file "$env_file") || env_file=""
  [[ -n "$env_file" ]] && TOKEN_ENV_FILE="$env_file"

  if [[ -z "$solution_type" ]]; then
    sv_persist_solution_version "" "$env_file"
    return 1
  fi

  local -a persist_types=("$solution_type")
  case "$solution_type" in
    CONTRABASS|OKESTRO_CEPH) persist_types=(CONTRABASS OKESTRO_CEPH) ;;
    VIOLA) persist_types=(VIOLA) ;;
  esac

  resp="$(_sv_fetch_installed_json 2>/dev/null || true)"
  if [[ -z "$resp" ]]; then
    for st in "${persist_types[@]}"; do
      sv_persist_solution_version "" "$env_file" "SOLUTION_VERSION_${st}"
    done
    sv_persist_solution_version "" "$env_file"
    return 1
  fi

  for st in "${persist_types[@]}"; do
    key="SOLUTION_VERSION_${st}"
    ver="$(_sv_field_from_installed_json "$resp" "$st" version 2>/dev/null || true)"
    sv_persist_solution_version "${ver:-}" "$env_file" "$key"
  done

  ver="$(_sv_field_from_installed_json "$resp" "$solution_type" version 2>/dev/null || true)"
  sv_persist_solution_version "${ver:-}" "$env_file"
  [[ -z "$ver" ]] && return 1
  printf '%s' "$ver"
  return 0
}

# 메뉴 표시용 (v접두사 · 없으면 (조회 실패))
sv_format_version_display() {
  local v="${1:-${SOLUTION_VERSION:-}}"
  if [[ -z "$v" ]]; then
    printf '%s' "(조회 실패)"
    return 0
  fi
  [[ "$v" != v* ]] && v="v${v}"
  printf '%s' "$v"
}

# 조회 결과를 화면에 출력 ($1=솔루션 버전)
sv_print_captured_version() {
  local sol="${1:-${SOLUTION_VERSION:-}}"
  local sol_disp
  sol_disp="$(sv_format_version_display "$sol")"
  : "${GREEN:=}" "${YELLOW:=}" "${PURPLE:=}" "${NC:=}"
  if [[ -n "$sol" ]]; then
    echo -e "${GREEN}✅ 솔루션 버전: ${PURPLE}${sol_disp}${NC}"
  else
    echo -e "${YELLOW}⚠️ 솔루션 버전 조회에 실패했습니다.${NC}"
  fi
}
