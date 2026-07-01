#!/bin/bash
# CEPH (SDS+) 공통 함수/설정

SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
CEPH_COMMON_DIR="${CEPH_COMMON_DIR:-$(cd "$SCRIPT_DIR/../common" 2>/dev/null && pwd)}"
export CEPH_COMMON_DIR

if [[ "${CEPH_COMMON_LOADED:-}" == "true" ]]; then
  declare -f ceph_step_log_begin &>/dev/null || source "$CEPH_COMMON_DIR/ceph_step_common.sh"
  return 0 2>/dev/null || exit 0
fi
export CEPH_COMMON_LOADED="true"

# CEPH_SCRIPT_DIR이 있으면 사용, 없으면 계산 (scripts/sds_plus 하위이므로 프로젝트 루트는 두 단계 상위)
_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}"
# automation-unified/logs (products/contrabass → ../../logs)
LOG_ROOT="${LOG_ROOT:-$(cd "$_ROOT/../.." 2>/dev/null && pwd)/logs}"
ENV_FILE="$_ROOT/config/env.sh"

# 공통 lib: LIB_ROOT(상위 automation-unified/lib) 우선, 없으면 _ROOT/../../lib, _ROOT/lib
# _ROOT = products/contrabass, repo root lib = _ROOT/../../lib
_LIB="${LIB_ROOT:-}"
[[ -z "$_LIB" || ! -f "$_LIB/env_check.sh" ]] && _LIB="$(cd "$_ROOT/../../lib" 2>/dev/null && pwd)"
[[ -z "$_LIB" || ! -f "$_LIB/env_check.sh" ]] && _LIB="$_ROOT/lib"

# 공통 함수 로드 (env_check → http) 후 lib/http.sh 로드
source "$_LIB/env_check.sh"
if [[ -f "$_LIB/http.sh" ]]; then
  source "$_LIB/http.sh"
fi
# get_jwt_claim 없으면 lib/token.sh 로드 (이미 있으면 스킵)
if ! declare -f get_jwt_claim &>/dev/null; then
  if [[ -f "$_LIB/token_cli.sh" && -f "$_LIB/token.sh" ]]; then
    unset LIB_TOKEN_LOADED
    source "$_LIB/token.sh"
  elif [[ -f "$_LIB/token.sh" ]]; then
    unset LIB_TOKEN_LOADED
    source "$_LIB/token.sh"
  fi
fi

CEPH_ROOT="${CEPH_ROOT:-$_ROOT}"
export CEPH_ROOT
CEPH_IDS_FILE="${CEPH_IDS_FILE:-$CEPH_ROOT/config/ids/ids.ceph.env}"
IDS_FILE="$CEPH_IDS_FILE"
export CEPH_IDS_FILE IDS_FILE

# ids.ceph.env 섹션 마커 (cb_step_common awk: 구분선 + "# {marker} {timestamp}")
CEPH_IDS_SECTION_MARKER_PROVIDER='Provider 리소스 (단계 성공 시 기록)'
CEPH_IDS_SECTION_MARKER_MANAGEMENT='Management 리소스 (단계 성공 시 기록)'
CEPH_IDS_SECTION_MARKER_CLUSTER='Cluster 리소스 (단계 성공 시 기록)'
CEPH_IDS_SECTION_MARKER_BLOCK='Block 리소스 (단계 성공 시 기록)'
CEPH_IDS_SECTION_MARKER_OBJECT='Object 리소스 (단계 성공 시 기록)'
CEPH_IDS_SECTION_MARKER_FILE='File 리소스 (단계 성공 시 기록)'
CEPH_IDS_ALL_MARKERS=(
  "$CEPH_IDS_SECTION_MARKER_PROVIDER"
  "$CEPH_IDS_SECTION_MARKER_MANAGEMENT"
  "$CEPH_IDS_SECTION_MARKER_CLUSTER"
  "$CEPH_IDS_SECTION_MARKER_BLOCK"
  "$CEPH_IDS_SECTION_MARKER_OBJECT"
  "$CEPH_IDS_SECTION_MARKER_FILE"
)
export CEPH_IDS_SECTION_MARKER_PROVIDER CEPH_IDS_SECTION_MARKER_MANAGEMENT
export CEPH_IDS_SECTION_MARKER_CLUSTER CEPH_IDS_SECTION_MARKER_BLOCK
export CEPH_IDS_SECTION_MARKER_OBJECT CEPH_IDS_SECTION_MARKER_FILE

# env.sh 로드 및 Ceph 필수값 검사
if [[ -f "$ENV_FILE" ]]; then
  source "$ENV_FILE"

  # CEPH (SDS+)는 CEPH_DOMAIN과 인증정보(AUTH_COOKIE 또는 ACCESS_TOKEN)만 필수
  if [[ -n "$CEPH_DOMAIN" && (-n "$AUTH_COOKIE" || -n "$ACCESS_TOKEN") ]]; then
    echo "✅ 환경 변수 로딩 완료: config/env.sh"
    echo ""
  else
    echo "❌ CEPH_DOMAIN, (AUTH_COOKIE 또는 ACCESS_TOKEN)이 필요합니다."
    echo ""
    exit 1
  fi
  
  # CEPH_DOMAIN을 DOMAIN으로 별칭 설정 (하위 호환성)
  export DOMAIN="$CEPH_DOMAIN"
  # shellcheck source=/dev/null
  source "$CEPH_COMMON_DIR/ceph_step_common.sh"
  ceph_apply_runtime_provider_alias
  # CEPH_CLUSTER_ID를 CLUSTER_ID로 별칭 설정 (하위 호환성)
  if [[ -n "${CEPH_CLUSTER_ID:-}" ]]; then
    export CLUSTER_ID="$CEPH_CLUSTER_ID"
  fi
  
else
  echo "⚠️ env.sh 파일이 존재하지 않습니다."
  echo ""
  exit 1
fi


# lib/http.sh 사용: JQ_CMD 설정 및 CURL_OPTS 구성 (Ceph는 X-Project-Id 없음)
if [[ -f "$_LIB/http.sh" ]]; then
  resolve_jq_cmd "$_ROOT"
  build_curl_opts
else
  if [[ -n "$JQ_PATH" ]]; then JQ_CMD="$JQ_PATH"
  elif command -v jq >/dev/null 2>&1; then JQ_CMD="jq"
  elif [[ -f "$_ROOT/jq" ]]; then JQ_CMD="$_ROOT/jq"; chmod +x "$JQ_CMD" 2>/dev/null
  elif [[ -f "./jq" ]]; then JQ_CMD="./jq"; chmod +x "$JQ_CMD" 2>/dev/null
  else JQ_CMD="jq"; fi
  CURL_OPTS=(-ks -H "Content-Type: application/json" -H "X-Provider-Id: $PROVIDER_ID")
  [[ -n "$ACCESS_TOKEN" ]] && CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN") || [[ -n "$AUTH_COOKIE" ]] && CURL_OPTS+=(-H "Cookie: $AUTH_COOKIE")
  safe_curl() {
    local desc="$1"
    shift
    local c="${CURL_PATH:-curl}"
    local stderr_f curl_stderr="" r code body ok=0 code_disp
    stderr_f=$(mktemp 2>/dev/null) || stderr_f=""
    if [[ -n "$stderr_f" ]]; then
      r=$($c "${CURL_OPTS[@]}" -s -L -w "\n%{http_code}" "$@" 2>"$stderr_f")
      [[ -s "$stderr_f" ]] && curl_stderr=$(<"$stderr_f")
      rm -f "$stderr_f" 2>/dev/null || true
    else
      r=$($c "${CURL_OPTS[@]}" -s -L -w "\n%{http_code}" "$@" 2>/dev/null)
    fi
    code=$(tail -n1 <<<"$r")
    body=$(sed '$d' <<<"$r")
    [[ "$code" =~ ^[0-9]{3}$ ]] && [[ "$code" -ge 200 && "$code" -lt 300 ]] && ok=1
    if [[ "$ok" -eq 0 ]]; then
      code_disp="${code:-}"
      [[ -z "$code_disp" ]] && code_disp="(없음·연결 실패 등)"
      echo "❌ HTTP 실패 ($desc): 코드 $code_disp" >&2
      echo "   → 응답 내용:" >&2
      if [[ -z "$body" ]]; then echo "     (본문 없음)" >&2; else echo "$body" | head -20 | sed 's/^/     /' >&2; fi
      if [[ -n "$curl_stderr" ]]; then
        echo "   → curl stderr (연결·SSL·프록시 등):" >&2
        echo "$curl_stderr" | head -15 | sed 's/^/     /' >&2
        [[ $(echo "$curl_stderr" | wc -l) -gt 15 ]] && echo "     ... (이하 생략)" >&2
      fi
      export SAFE_CURL_HTTP_CODE="${code:-}"
      return 1
    fi
    printf '%s' "$body"
    return 0
  }
  safe_jq() { echo "$2" | $JQ_CMD -r "$1" 2>/dev/null || echo ""; }
fi

_SCRIPTS_COMMON="${CEPH_COMMON_DIR:-$(cd "$SCRIPT_DIR/../common" 2>/dev/null && pwd)}"
if ! declare -f cb_ids_source_latest_section &>/dev/null; then
  # shellcheck source=/dev/null
  [[ -f "$_SCRIPTS_COMMON/cb_step_common.sh" ]] && source "$_SCRIPTS_COMMON/cb_step_common.sh"
fi
unset _SCRIPTS_COMMON

# build_curl_opts 후 CMP 세션 헤더까지 갱신. 토큰 갱신 직후에도 호출 권장.
ceph_http_prepare() {
  if declare -f build_curl_opts &>/dev/null; then
    build_curl_opts
    declare -f http_append_cmp_session_headers &>/dev/null && http_append_cmp_session_headers
  else
    CURL_OPTS=(-ks -H "Content-Type: application/json" -H "X-Provider-Id: $PROVIDER_ID")
    [[ -n "$ACCESS_TOKEN" ]] && CURL_OPTS+=(-H "Authorization: Bearer $ACCESS_TOKEN")
    [[ -n "$AUTH_COOKIE" && -z "$ACCESS_TOKEN" ]] && CURL_OPTS+=(-H "Cookie: $AUTH_COOKIE")
    if [[ -n "$ACCESS_TOKEN" ]]; then
      local session_id=""
      if declare -f get_jwt_claim &>/dev/null; then
        session_id=$(get_jwt_claim "$ACCESS_TOKEN" sessionId)
      else
        local payload padded_payload
        payload=$(echo "$ACCESS_TOKEN" | cut -d'.' -f2)
        case $((${#payload} % 4)) in 2) padded_payload="${payload}==" ;; 3) padded_payload="${payload}=" ;; *) padded_payload="$payload" ;; esac
        session_id=$(echo "$padded_payload" | { base64 -D 2>/dev/null || base64 -d 2>/dev/null; } | $JQ_CMD -r '.sessionId // empty' 2>/dev/null)
      fi
      [[ -n "${USER_ID:-}" ]] && CURL_OPTS+=(-H "X-User-Id: $USER_ID")
      [[ -n "$session_id" ]] && CURL_OPTS+=(-H "X-Session-Id: $session_id")
    fi
  fi
}

# GET …/cluster/host?provider=… (전체). Bearer 또는 Cookie (build_curl_opts + 세션 헤더 정책)
get_cluster_hosts() {
  local host_list_resp

  if [[ -z "${ACCESS_TOKEN:-}" && -z "${AUTH_COOKIE:-}" ]]; then
    echo "❌ 호스트 목록 API: ACCESS_TOKEN 또는 AUTH_COOKIE가 필요합니다." >&2
    return 1
  fi

  ceph_http_prepare
  if ! host_list_resp=$(safe_curl "클러스터 호스트 목록" "${CURL_OPTS[@]}" -X GET "$DOMAIN/cluster/host?provider=$PROVIDER_ID" 2>/dev/null); then
    echo "❌ 호스트 목록 API 호출 실패" >&2
    return 1
  fi

  echo "$host_list_resp"
  return 0
}

# --- cluster/service placement (리소스 타입 공통 · jq 포맷) ---

# cluster/service 항목 JSON — placement 표시용
ceph_format_placement_display() {
  local item_json="$1"
  [[ -z "$item_json" || "$item_json" == "null" ]] && return 0
  echo "$item_json" | "$JQ_CMD" -r '
    (.serviceSpec.placement // .placement // empty) as $p
    | if $p == null or $p == "" then empty
      elif ($p | type) == "string" then $p
      elif ($p | type) == "object" then
        (if ($p.hosts? | type) == "array" and ($p.hosts | length) > 0
         then ($p.hosts | map(if type == "string" then . else (.hostname // .host // empty) end)
               | map(select(. != "" and . != null)) | join(","))
         else empty end) as $h
        | if $h != "" then
            $h + (if ($p.count? != null and ($p.count | tostring) != "") then ";count:" + ($p.count | tostring) else "" end)
          elif ($p.count? != null and ($p.count | tostring) != "") then
            "count:" + ($p.count | tostring)
          else ($p | tojson)
          end
      else ($p | tostring)
      end
  ' 2>/dev/null
}

# placement 문자열/객체 → 호스트명 (한 줄에 하나)
ceph_placement_hostnames_from_item() {
  local item_json="$1"
  [[ -z "$item_json" || "$item_json" == "null" ]] && return 0
  echo "$item_json" | "$JQ_CMD" -r '
    (.serviceSpec.placement // .placement // empty) as $p
    | if $p == null or $p == "" then empty
      elif ($p | type) == "string" then
        ($p | split(";")[0] | split(",")[]
          | gsub("^[[:space:]]+|[[:space:]]+$"; "")
          | select(. != "" and . != null))
      elif ($p | type) == "object" and ($p.hosts? | type) == "array" then
        $p.hosts[] | if type == "string" then . else (.hostname // .host // empty) end
      else empty end
  ' 2>/dev/null
}

# list API JSON 배열에 field==value 존재 여부 — 0=있음, 1=없음(삭제됨), 2=판별 불가
# $4=필드명 (기본 name; service 목록은 serviceName 등)
ceph_json_name_in_list_response() {
  local resp="$1" value="$2" http="${3:-}" field="${4:-name}"
  local rc

  [[ -n "$resp" && "$http" =~ ^2 ]] || return 2

  rc=$("$JQ_CMD" -r --arg v "$value" --arg f "$field" '
    (if type == "array" then .
     elif (.data | type) == "array" then .data
     elif (.data.content | type) == "array" then .data.content
     elif (.content | type) == "array" then .content
     else [] end)
    | any(.[$f] == $v)
  ' <<< "$resp" 2>/dev/null) || rc=""

  case "$rc" in
    true) return 0 ;;
    false) return 1 ;;
    *) return 2 ;;
  esac
}

# ui-info(crush-rule·erasure-code-profile 등) data.names에 이름 존재 여부
ceph_json_ui_info_name_in_list_response() {
  local resp="$1" value="$2" http="${3:-}" rc=""

  [[ -n "$resp" && "$http" =~ ^2 ]] || return 2

  rc=$("$JQ_CMD" -r --arg v "$value" '
    (.data.names // []) | any(. == $v)
  ' <<< "$resp" 2>/dev/null) || rc=""

  case "$rc" in
    true) return 0 ;;
    false) return 1 ;;
    *) return 2 ;;
  esac
}

# cluster/pool 목록에 name·pool·poolName 일치 항목 존재 여부
ceph_json_pool_name_in_list_response() {
  local resp="$1" value="$2" http="${3:-}"
  local rc

  [[ -n "$resp" && "$http" =~ ^2 ]] || return 2

  rc=$("$JQ_CMD" -r --arg v "$value" '
    (if type == "array" then .
     elif (.data | type) == "array" then .data
     elif (.data.content | type) == "array" then .data.content
     elif (.content | type) == "array" then .content
     else [] end)
    | any((.name // .pool // .poolName // "") == $v)
  ' <<< "$resp" 2>/dev/null) || rc=""

  case "$rc" in
    true) return 0 ;;
    false) return 1 ;;
    *) return 2 ;;
  esac
}

# cluster/service 목록에 name·serviceName 존재 여부 (삭제 반영 폴링용)
ceph_json_service_name_in_list_response() {
  local resp="$1" value="$2" http="${3:-}" rc

  [[ -n "$resp" && "$http" =~ ^2 ]] || return 2

  rc=$("$JQ_CMD" -r --arg v "$value" '
    (if type == "array" then .
     elif (.data | type) == "array" then .data
     elif (.data.content | type) == "array" then .data.content
     elif (.content | type) == "array" then .content
     else [] end)
    | any((.name // .serviceName // .service_name // .id // "") == $v)
  ' <<< "$resp" 2>/dev/null) || rc=""

  case "$rc" in
    true) return 0 ;;
    false) return 1 ;;
    *) return 2 ;;
  esac
}

# placement JSON → stdout (• Placement Hosts / Count)
# $2=빈 JSON·count 필드 없을 때 기본 표시 (management 기본 "1", block NVMe "(자동)")
ceph_print_placement_json() {
  local json="$1" default_count="${2:-1}"
  local hosts count _lw=0
  local _lh="• Placement Hosts" _lc="• Placement Count"
  if [[ -z "$json" || "$json" == "{}" ]]; then
    hosts="-"
    count="$default_count"
  else
    hosts=$("$JQ_CMD" -n -r --argjson p "$json" \
      'if ($p.hosts? | length) > 0 then $p.hosts | join(", ") else "-" end')
    count=$("$JQ_CMD" -n -r --argjson p "$json" --arg dc "$default_count" '$p.count // $dc')
  fi
  [[ ${#_lh} -gt _lw ]] && _lw=${#_lh}
  [[ ${#_lc} -gt _lw ]] && _lw=${#_lc}
  printf '%-*s : %s\n' "$_lw" "$_lh" "$hosts"
  printf '%-*s : %s\n' "$_lw" "$_lc" "$count"
}

# BootFactory installed solution API (메뉴 VERSION · Block 사전조건 공통)
_ceph_fetch_solution_version() {
  if ! declare -f fetch_installed_solution_version &>/dev/null; then
    local _ver_lib
    _ver_lib="${LIB_ROOT:-$(cd "${CEPH_ROOT:-${PROJECT_ROOT:-}}/../.." 2>/dev/null && pwd)/lib}"
    # shellcheck source=/dev/null
    [[ -f "$_ver_lib/solution_version.sh" ]] && source "$_ver_lib/solution_version.sh"
  fi
  declare -f fetch_installed_solution_version &>/dev/null || return 1
  local sv=""
  sv="$(fetch_installed_solution_version OKESTRO_CEPH 2>/dev/null || true)"
  [[ -n "$sv" ]] && printf '%s' "$sv"
}