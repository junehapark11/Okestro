#!/bin/bash
# CEPH (SDS+) Object 생성 — RGW User → Role → Bucket → Lifecycle

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CEPH_SCRIPT_ROOT="${CEPH_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CEPH_ROOT="${CEPH_ROOT:-$(dirname "$(dirname "$CEPH_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CEPH_ROOT/scripts/common}"

if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  # shellcheck source=/dev/null
  source "$CEPH_SCRIPT_ROOT/ceph_common.sh"
fi
if ! declare -f cb_step_safe_curl_into &>/dev/null; then
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_step_report.inc.sh"
fi

CEPH_CREATE_TITLE_OBJECT="${CEPH_CREATE_TITLE_OBJECT:-Object 리소스 생성 (RGW User, Role, Bucket)}"

# 솔루션 버전 3.0.6(또는 CEPH_OBJECT_USE_INVENTORY_LIST)이면 목록 API를 inventory 경로로 사용
_ceph_object_uses_inventory_list_api() {
  case "${CEPH_OBJECT_USE_INVENTORY_LIST:-}" in
    1|true|yes) return 0 ;;
    0|false|no) return 1 ;;
  esac
  local ver="${CEPH_OBJECT_VERSION_CODE:-}" sv=""
  if [[ -z "$ver" ]]; then
    sv="$(_ceph_fetch_solution_version 2>/dev/null || true)"
    case "${sv#v}" in
      3.0.6|306|3.0.6.*) ver=306 ;;
    esac
  fi
  [[ "$ver" == "306" ]]
}

# User/Bucket 목록 조회 경로 — 304·305는 /rgw/.../list, 306은 /inventory/object/user·/inventory/bucket
_ceph_object_rgw_list_path() {
  local resource="$1"
  if _ceph_object_uses_inventory_list_api; then
    [[ "$resource" == user ]] && printf 'inventory/object/user' || printf 'inventory/bucket'
  else
    [[ "$resource" == user ]] && printf 'rgw/user/list' || printf 'rgw/bucket/list'
  fi
}

# 목록 GET 응답에 대상이 있는지 jq로 판별 (0=있음, 1=없음, 2=HTTP 실패·파싱 불가)
_ceph_object_json_in_list_response() {
  local resp="$1" value="$2" http="${3:-}" match_expr="$4" rc

  [[ -n "$resp" && "$http" =~ ^2 ]] || return 2

  rc=$("$JQ_CMD" -r --arg v "$value" "
    (if type == \"array\" then .
     elif (.data | type) == \"array\" then .data
     elif (.data.content | type) == \"array\" then .data.content
     elif (.content | type) == \"array\" then .content
     else [] end)
    | any($match_expr)
  " <<< "$resp" 2>/dev/null) || rc=""

  case "$rc" in
    true) return 0 ;;
    false) return 1 ;;
    *) return 2 ;;
  esac
}

# Bucket 생성·삭제 검증 — 목록에서 bucket/name/bucketName 필드로 이름 일치 여부 확인
ceph_object_json_bucket_in_list_response() {
  _ceph_object_json_in_list_response "$1" "$2" "$3" \
    '(.bucket // .name // .bucketName // "") == $v'
}

# User 생성·삭제 검증 — 목록에서 uid/userName 필드로 일치 여부 확인
ceph_object_json_user_in_list_response() {
  _ceph_object_json_in_list_response "$1" "$2" "$3" \
    '(.uid // .userName // "") == $v'
}

# Role 생성·삭제 검증 — returnCode 확인 후 roleName 목록에서 일치 여부 확인
ceph_object_json_role_in_list_response() {
  local resp="$1" value="$2" http="${3:-}" api_rc msg

  [[ -n "$resp" && "$http" =~ ^2 ]] || return 2

  api_rc=$("$JQ_CMD" -r '.returnCode // empty' <<< "$resp" 2>/dev/null) || api_rc=""
  msg=$("$JQ_CMD" -r '.returnMessage // .message // empty' <<< "$resp" 2>/dev/null) || msg=""
  [[ "$api_rc" == "null" ]] && api_rc=""
  [[ "$msg" == "null" ]] && msg=""
  if [[ -n "$api_rc" && "$api_rc" != "200" && "$msg" != "COMMON_OK" ]]; then
    return 2
  fi

  ceph_json_name_in_list_response "$resp" "$value" "$http" roleName
}

# Role 목록 조회 URL (/rgw/user/roles) — 버전 분기 없음
ceph_object_rgw_role_list_url() {
  printf '%s/rgw/user/roles?provider=%s' "$DOMAIN" "$PROVIDER_ID"
}

# User 목록 조회 URL — daemonName 포함, 버전에 따라 rgw/user/list 또는 inventory/object/user
ceph_object_rgw_user_list_url() {
  printf '%s/%s?daemonName=%s' "$DOMAIN" "$(_ceph_object_rgw_list_path user)" "${1:?daemon}"
}

# Bucket 목록 조회 URL — daemonName 포함, 버전에 따라 rgw/bucket/list 또는 inventory/bucket
ceph_object_rgw_bucket_list_url() {
  printf '%s/%s?daemonName=%s' "$DOMAIN" "$(_ceph_object_rgw_list_path bucket)" "${1:?daemon}"
}

# POST 응답 returnCode·returnMessage가 성공으로 간주되는지 판정
_ceph_object_rc_ok() {
  local rc="$1" msg="$2"
  [[ -z "$rc" || "$rc" == "null" ]] && return 0
  cb_step_rc_ok "$rc" && return 0
  [[ "$msg" == "COMMON_OK" || "$msg" == "COMMON_CREATED" ]] && return 0
  return 1
}

# POST returnCode 검증 — 실패 시 try_step FAIL 출력
_ceph_object_post_check_rc() {
  local tc="$1" title="$2" resp="$3" rc msg
  rc=$(safe_jq '.returnCode // .status // empty' "$resp")
  msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
  _ceph_object_rc_ok "$rc" "$msg" && return 0
  cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
  return 1
}

# 생성 결과 블록에 표시할 returnCode (응답에 없으면 200으로 표시)
_ceph_object_post_rc_display() {
  local r
  r=$(safe_jq '.returnCode // .status // empty' "$1")
  [[ -z "$r" || "$r" == "null" ]] && r=200
  cb_step_normalize_return_code "$r"
}

# API 응답 JSON에서 Bucket ID 추출 (data.id, bucketId 등)
_ceph_object_bucket_id_from_resp() {
  safe_jq '.data.id // .data.bucketId // .id // .bucketId // empty' "$1"
}

# GET /rgw/bucket/{name}으로 Bucket 상세 조회 후 ID 추출 (Lifecycle 설정에 필요)
_ceph_object_fetch_bucket_id() {
  local bucket="$1" daemon="$2" owner="$3" zonegroup="${4:-default}" resp=""

  ceph_http_prepare
  if ! cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -G -X GET \
    "$DOMAIN/rgw/bucket/${bucket}" \
    --data-urlencode "daemonName=$daemon" \
    --data-urlencode "provider=$PROVIDER_ID" \
    --data-urlencode "owner=$owner" \
    --data-urlencode "zonegroup=$zonegroup"; then
    return 1
  fi
  _ceph_object_bucket_id_from_resp "$resp"
}

# GET /rgw/gateway/list 호출 ($1=cb_step 제목, 넘기면 로그에 단계명 표시)
_ceph_object_gateway_list_get() {
  local resp="" title="${1:-}"
  ceph_http_prepare
  if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X GET \
    "$DOMAIN/rgw/gateway/list?provider=$PROVIDER_ID"; then
    return 1
  fi
  printf '%s' "$resp"
}

# 생성 시작 전 RGW Gateway 사전 조회 UI 헤더 출력
_ceph_object_print_rgw_gateway_header() {
  echo "🚦 실행 전 확인"
  echo "🔎 RGW Gateway 조회"
  ui_divider thin
  echo ""
}

# 조회된 Gateway 개수와 자동 선택된 daemon·zonegroup 결과 출력
_ceph_object_print_rgw_gateway_result() {
  local n="$1" daemon="$2" zonegroup="$3"
  local -i _w=20

  printf '   %-*s : %s개 조회됨\n' "$_w" "Result" "$n"
  printf '   %-*s : %s\n' "$_w" "Selection" "자동 선택"
  printf '   %-*s : %s\n' "$_w" "Daemon Name" "$daemon"
  printf '   %-*s : %s\n' "$_w" "Zonegroup" "$zonegroup"
  if (( n > 1 )); then
    printf '   %-*s : %s\n' "$_w" "Note" \
      "여러 개의 RGW Gateway가 조회되어 첫 번째 항목을 자동 선택했습니다."
  fi
  echo ""
}

# Gateway 목록에서 첫 항목을 OBJECT_DAEMON_NAME·OBJECT_ZONEGROUP_NAME으로 설정 (0=성공 1=API실패 2=없음)
ceph_select_rgw_daemon() {
  local resp="" daemon zg
  local -a daemons=() zonegroups=()
  local -i n

  _ceph_object_print_rgw_gateway_header
  resp=$(_ceph_object_gateway_list_get "RGW Gateway 목록 조회") || return 1

  while IFS='|' read -r daemon zg; do
    [[ -z "$daemon" ]] && continue
    daemons+=("$daemon")
    zonegroups+=("${zg:-}")
  done < <("$JQ_CMD" -r '
    (.data // [])[]
    | (.id // empty) as $id
    | select($id != "" and $id != null)
    | "\($id)|\(.zonegroupName // "")"
  ' <<< "$resp" 2>/dev/null)

  n=${#daemons[@]}
  [[ $n -eq 0 ]] && return 2

  export OBJECT_DAEMON_NAME="${daemons[0]}"
  export OBJECT_ZONEGROUP_NAME="${zonegroups[0]:-default}"
  [[ -z "$OBJECT_ZONEGROUP_NAME" ]] && export OBJECT_ZONEGROUP_NAME="default"
  _ceph_object_print_rgw_gateway_result "$n" "$OBJECT_DAEMON_NAME" "$OBJECT_ZONEGROUP_NAME"
  return 0
}

# Gateway 목록 API에서 첫 daemon id 반환 (삭제 시 ids에 daemon이 없을 때 복구용)
_ceph_object_fetch_first_gateway_daemon() {
  local resp="" daemon

  resp=$(_ceph_object_gateway_list_get) || return 1

  daemon=$("$JQ_CMD" -r '
    (.data // [])[]
    | .id // empty
    | select(. != "" and . != null)
  ' <<< "$resp" 2>/dev/null | head -n1)
  [[ -n "$daemon" ]] || return 1
  printf '%s' "$daemon"
}

# ids.env의 OBJECT_DAEMON_NAME을 우선 사용하고, 없으면 Gateway 목록에서 daemon 복구
ceph_object_resolve_daemon() {
  local daemon="${OBJECT_DAEMON_NAME:-}"

  [[ -n "$daemon" ]] && {
    printf '%s' "$daemon"
    return 0
  }

  daemon=$(_ceph_object_fetch_first_gateway_daemon) || return 1
  export OBJECT_DAEMON_NAME="$daemon"
  printf '%s' "$daemon"
}

# Gateway 조회 실패·미배치 등 사전조건 미충족 시 생성 중단 메시지 출력
_ceph_object_abort_create() {
  local cause="$1" action="$2"
  : "${RED:=}" "${NC:=}"
  echo ""
  ui_divider double
  echo -e "${RED}⛔ Object 생성 테스트를 중단합니다.${NC}"
  ui_divider double
  echo ""
  echo "   원인"
  echo "     • ${cause}"
  echo ""
  echo "   조치"
  echo "     • ${action}"
  echo ""
  return 1
}

# Object 생성 진입점 — Gateway 선택 후 User·Role·Bucket·Lifecycle을 try_step으로 실행
create_object_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()
  local TS prefix daemon zonegroup _sel_rc=0 _ceph_object_bucket_created=0
  local user_uid display_name email role_name bucket_name bucket_id
  local _ceph_object_ids_header_done=0

  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/create/ceph_create_object_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"
  ceph_step_source_try_step

  echo "▶ ${CEPH_CREATE_TITLE_OBJECT} — ceph_create_object.sh"
  ui_divider thick
  echo ""

  [[ "${CB_CREATE_VERBOSE_TOKEN:-${PRECONDITIONS_VERBOSE_TOKEN:-false}}" != "true" ]] && export TOKEN_QUIET=1
  if ! CB_COMMON_QUIET=1 ceph_ensure_token_and_curl_opts refresh_or_issue; then
    echo "❌ 토큰 확인 실패"
    ceph_step_log_end
    return 1
  fi

  ceph_select_rgw_daemon || _sel_rc=$?
  case "$_sel_rc" in
    1)
      _ceph_object_abort_create \
        "RGW Gateway 목록 조회에 실패했습니다." \
        "인증 정보, API 연결 상태 및 RGW Gateway 조회 가능 여부를 확인한 후 [4] Object를 다시 실행하세요."
      ceph_step_log_end
      return 1
      ;;
    2)
      _ceph_object_abort_create \
        "Object 생성 테스트에 사용할 RGW Gateway가 없습니다." \
        "클러스터에 RGW Gateway 서비스가 배치된 후 [4] Object를 다시 실행하세요."
      ceph_step_log_end
      return 1
      ;;
  esac

  daemon="$OBJECT_DAEMON_NAME"
  zonegroup="${OBJECT_ZONEGROUP_NAME:-default}"
  unset OBJECT_BUCKET_NAME OBJECT_BUCKET_ID
  TS=$(date +%Y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  user_uid="${prefix}object-user-${TS}"
  display_name="${prefix}${TS}"
  email="${prefix}${TS}@okestro.com"
  role_name="${prefix}role-${TS}"
  bucket_name="${prefix}bucket-${TS}"

  # POST 응답에 Bucket ID가 없으면 GET /rgw/bucket/{name}으로 재조회
  _ceph_object_resolve_bucket_id() {
    local name="$1" from_resp="${2:-}"
    local bid="$from_resp"
    [[ -z "$bid" || "$bid" == "null" ]] && bid=$(_ceph_object_fetch_bucket_id \
      "$name" "$daemon" "$OBJECT_USER_UID" "$zonegroup" 2>/dev/null || true)
    [[ -n "$bid" && "$bid" != "null" ]] && printf '%s' "$bid"
  }

  # INT-CEPH-014 — RGW User POST 후 목록 확인
  _ceph_object_create_user() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}" resp body

    body=$("$JQ_CMD" -nc \
      --arg dn "$daemon" --arg uid "$user_uid" \
      --arg dname "$display_name" --arg em "$email" \
      '{
        daemonName: $dn, uid: $uid, displayName: $dname, system: false,
        accessKey: "", secretKey: "", email: $em, generateKey: true,
        maxBuckets: 1000, suspended: false,
        quotas: [
          {quotaType: "user", enabled: true, maxSizeKb: -1, maxObjects: -1},
          {quotaType: "bucket", enabled: true, maxSizeKb: -1, maxObjects: -1}
        ]
      }')

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/rgw/user?provider=$PROVIDER_ID" -d "$body"; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    _ceph_object_post_check_rc "$tc" "$title" "$resp" || return 1

    cb_step_emit_create_result_kv "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$(_ceph_object_post_rc_display "$resp")" \
      "UID" "$user_uid" "Daemon" "$daemon"

    if ! ceph_step_poll_create_list_verify "RGW User" "$user_uid" \
        "$(ceph_object_rgw_user_list_url "$daemon")" \
        ceph_object_json_user_in_list_response; then
      return 1
    fi

    OBJECT_USER_UID="$user_uid"
    OBJECT_DAEMON_NAME="$daemon"
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_OBJECT" \
      _ceph_object_ids_header_done OBJECT_USER_UID OBJECT_DAEMON_NAME
    ceph_step_emit_list_verify_pass "목록에서 User 확인됨"
  }

  # INT-CEPH-014 — RGW User Role POST 후 목록 확인
  _ceph_object_create_role() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}" resp policy_str body

    policy_str=$("$JQ_CMD" -nc '{
      Version: "2012-10-17",
      Statement: [{
        Sid: "ExampleToAssumeRole", Effect: "Allow",
        Principal: {AWS: "arn:aws:iam:::user/dashboard"},
        Action: "sts:AssumeRole",
        Resource: "arn:aws:iam:::role/example-role"
      }]
    }')
    body=$("$JQ_CMD" -nc --arg rn "$role_name" --arg policy "$policy_str" \
      '{roleName: $rn, rolePath: "/", roleAssumePolicyDoc: $policy}')

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/rgw/user/role?provider=$PROVIDER_ID" -d "$body"; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    _ceph_object_post_check_rc "$tc" "$title" "$resp" || return 1

    cb_step_emit_create_result_kv "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$(_ceph_object_post_rc_display "$resp")" \
      "Name" "$role_name"

    if ! ceph_step_poll_create_list_verify "RGW User Role" "$role_name" \
        "$(ceph_object_rgw_role_list_url)" ceph_object_json_role_in_list_response; then
      return 1
    fi

    OBJECT_ROLE_NAME="$role_name"
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_OBJECT" \
      _ceph_object_ids_header_done OBJECT_ROLE_NAME
    ceph_step_emit_list_verify_pass "목록에서 Role 확인됨"
  }

  # INT-CEPH-015 — RGW Bucket POST 후 목록 확인(max 90s)
  _ceph_object_create_bucket() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}" resp body

    if [[ -z "$OBJECT_USER_UID" ]]; then
      cb_step_fail_validate_here "Message" "RGW User UID가 없어 Bucket을 생성할 수 없습니다."
      return 1
    fi

    body=$("$JQ_CMD" -nc \
      --arg dn "$daemon" --arg zg "$zonegroup" \
      --arg bkt "$bucket_name" --arg uid "$OBJECT_USER_UID" \
      '{
        daemonName: $dn, zonegroup: $zg, bucket: $bkt, uid: $uid,
        lockEnabled: false, lockMode: "COMPLIANCE", lockRetentionPeriodDays: 10,
        encryptionState: false,
        tags: {tagging: {tagSet: []}},
        bucketPolicy: null, cannedAcl: "private", replication: false,
        placementTarget: "default-placement", lifecycle: null
      }')

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/rgw/bucket?provider=$PROVIDER_ID" -d "$body"; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    _ceph_object_post_check_rc "$tc" "$title" "$resp" || return 1

    bucket_id=$(_ceph_object_bucket_id_from_resp "$resp")

    cb_step_emit_create_result_kv "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$(_ceph_object_post_rc_display "$resp")" \
      "Name" "$bucket_name" "Bucket ID" "${bucket_id:--}"

    if ! CEPH_CREATE_VERIFY_MAX=18 CEPH_CREATE_VERIFY_INTERVAL_SEC=5 \
      ceph_step_poll_create_list_verify "RGW Bucket" "$bucket_name" \
        "$(ceph_object_rgw_bucket_list_url "$daemon")" \
        ceph_object_json_bucket_in_list_response; then
      return 1
    fi

    OBJECT_BUCKET_NAME="$bucket_name"
    bucket_id=$(_ceph_object_resolve_bucket_id "$bucket_name" "$bucket_id")
    [[ -n "$bucket_id" ]] && OBJECT_BUCKET_ID="$bucket_id"
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_OBJECT" \
      _ceph_object_ids_header_done OBJECT_BUCKET_NAME OBJECT_BUCKET_ID
    _ceph_object_bucket_created=1
    ceph_step_emit_list_verify_pass "목록에서 Bucket 확인됨"
  }

  # INT-CEPH-015 — Bucket PUT으로 Lifecycle 정책 설정 (Bucket 생성 실패 시 SKIP)
  _ceph_object_create_lifecycle() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}" resp body

    if [[ "${_ceph_object_bucket_created:-0}" -ne 1 ]]; then
      cb_step_skip_here "Cause" "Bucket 생성 실패" "Action" "Lifecycle 설정 생략"
      return 0
    fi

    bucket_id=$(_ceph_object_resolve_bucket_id "$OBJECT_BUCKET_NAME" "${OBJECT_BUCKET_ID:-}")
    if [[ -z "$bucket_id" ]]; then
      cb_step_fail_validate_here "Message" "Bucket ID를 조회할 수 없어 Lifecycle을 설정할 수 없습니다."
      return 1
    fi
    OBJECT_BUCKET_ID="$bucket_id"

    body=$("$JQ_CMD" -nc \
      --arg dn "$daemon" --arg zg "$zonegroup" --arg bid "$bucket_id" \
      --arg uid "$OBJECT_USER_UID" --arg bkt "$OBJECT_BUCKET_NAME" \
      '{
        daemonName: $dn, zonegroup: $zg, bucketId: $bid, uid: $uid,
        versioningState: "Suspended", lockMode: "compliance", lockRetentionPeriodDays: 0,
        encryptionState: false, keyId: null,
        tags: {tagging: {tagSet: []}},
        bucketPolicy: {
          Version: "2012-10-17",
          Statement: [{
            Effect: "Allow", Principal: {AWS: "dashboard"},
            Action: ["s3:*"],
            Resource: ["arn:aws:s3:::\($bkt)", "arn:aws:s3:::\($bkt)/*"]
          }]
        },
        cannedAcl: "private", replication: false,
        lifecycle: {
          LifecycleConfiguration: {
            Rules: [{
              ID: "Expire test objects after 365 days",
              Prefix: "",
              Status: "Enabled",
              Expiration: {Days: "365"}
            }]
          }
        },
        mfaDelete: "Disabled"
      }')

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X PUT "$DOMAIN/rgw/bucket/${OBJECT_BUCKET_NAME}?daemonName=${daemon}&provider=${PROVIDER_ID}" \
      -d "$body"; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    if [[ "${SAFE_CURL_HTTP_CODE:-}" != "204" ]]; then
      _ceph_object_post_check_rc "$tc" "$title" "$resp" || return 1
    fi

    cb_step_emit_create_result_kv "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "$(_ceph_object_post_rc_display "$resp")" \
      "Bucket" "$OBJECT_BUCKET_NAME"
    cb_step_pass_here
  }

  # User·Role 목록 확인 폴링 — 최대 60초(12회×5초), Bucket은 단계 내부에서 90초 적용
  export CEPH_CREATE_VERIFY_MAX="${CEPH_CREATE_VERIFY_MAX:-12}"
  export CEPH_CREATE_VERIFY_INTERVAL_SEC="${CEPH_CREATE_VERIFY_INTERVAL_SEC:-5}"

  try_step "INT-CEPH-014" "RGW 사용자 생성" _ceph_object_create_user
  try_step "INT-CEPH-014" "RGW 역할 생성" _ceph_object_create_role
  try_step "INT-CEPH-015" "RGW 버킷 생성" _ceph_object_create_bucket
  try_step "INT-CEPH-015" "RGW 버킷 Lifecycle 설정" _ceph_object_create_lifecycle

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_CREATE_TITLE_OBJECT" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_object_resources"
fi
