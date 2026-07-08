#!/bin/bash
# CEPH (SDS+) Object 생성 — RGW User · Role · Bucket · Lifecycle
# 목록 API·검증 함수는 ceph_delete_object.sh와 공유 (source)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CEPH_SCRIPT_ROOT="${CEPH_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CEPH_ROOT="${CEPH_ROOT:-$(dirname "$(dirname "$CEPH_SCRIPT_ROOT")")}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CEPH_ROOT/scripts/common}"

if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  # shellcheck source=/dev/null
  source "$CEPH_SCRIPT_ROOT/core/ceph_common.sh"
fi
if ! declare -f cb_step_safe_curl_into &>/dev/null; then
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_step_report.inc.sh"
fi

# TC 리포트 훅 — ceph_tc_report_hooks.sh 없으면 생략
CEPH_REPORT_DIR="${CEPH_REPORT_DIR:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/report/product-script/ceph}"
# shellcheck source=/dev/null
[[ -f "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh" ]] && source "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh"

CEPH_CREATE_TITLE_OBJECT="${CEPH_CREATE_TITLE_OBJECT:-Object 리소스 생성}"

# create_object_resources 실행 중 리소스명·ids 헤더 (delete와 목록 API 공유)
_CEPH_OBJECT_RUN_DAEMON=""
_CEPH_OBJECT_RUN_ZONEGROUP="default"
_CEPH_OBJECT_RUN_USER_UID=""
_CEPH_OBJECT_RUN_USER_DISPLAY_NAME=""
_CEPH_OBJECT_RUN_USER_EMAIL=""
_CEPH_OBJECT_RUN_ROLE_NAME=""
_CEPH_OBJECT_RUN_BUCKET_NAME=""
_CEPH_OBJECT_BUCKET_CREATED=0
_CEPH_OBJECT_IDS_HDR_DONE=0

# ── 목록 API (delete 스크립트와 공유) ─────────────────────────────────────────

# 306(또는 CEPH_OBJECT_USE_INVENTORY_LIST)이면 inventory 목록 API 사용 여부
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

# User/Bucket 목록 API 경로 반환 (304·305: rgw/list, 306: inventory)
_ceph_object_rgw_list_path() {
  local resource="$1"
  if _ceph_object_uses_inventory_list_api; then
    [[ "$resource" == user ]] && printf 'inventory/object/user' || printf 'inventory/bucket'
  else
    [[ "$resource" == user ]] && printf 'rgw/user/list' || printf 'rgw/bucket/list'
  fi
}

# 목록 응답에 대상 존재 여부 판별 (0=있음, 1=없음, 2=조회·파싱 실패)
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

# Bucket 목록에서 bucket/name/bucketName 필드 일치 여부 확인
ceph_object_json_bucket_in_list_response() {
  _ceph_object_json_in_list_response "$1" "$2" "$3" \
    '(.bucket // .name // .bucketName // "") == $v'
}

# User 목록에서 uid/userName 필드 일치 여부 확인
ceph_object_json_user_in_list_response() {
  _ceph_object_json_in_list_response "$1" "$2" "$3" \
    '(.uid // .userName // "") == $v'
}

# Role 목록에서 roleName 일치 여부 확인 (returnCode 선검증)
ceph_object_json_role_in_list_response() {
  local resp="$1" value="$2" http="${3:-}" api_rc msg

  [[ -n "$resp" && "$http" =~ ^2 ]] || return 2

  api_rc=$(safe_jq '.returnCode // empty' "$resp")
  msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
  [[ "$api_rc" == "null" ]] && api_rc=""
  [[ "$msg" == "null" ]] && msg=""
  if [[ -n "$api_rc" && "$api_rc" != "200" && "$msg" != "COMMON_OK" ]]; then
    return 2
  fi

  ceph_json_name_in_list_response "$resp" "$value" "$http" roleName
}

# User/Bucket 목록 GET URL 조합 (daemonName 쿼리 포함)
_ceph_object_rgw_resource_list_url() {
  printf '%s/%s?daemonName=%s' "$DOMAIN" "$(_ceph_object_rgw_list_path "$1")" "${2:?daemon}"
}

# Role 목록 GET URL
ceph_object_rgw_role_list_url() {
  printf '%s/rgw/user/roles?provider=%s' "$DOMAIN" "$PROVIDER_ID"
}

# User 목록 GET URL
ceph_object_rgw_user_list_url() {
  _ceph_object_rgw_resource_list_url user "$1"
}

# Bucket 목록 GET URL
ceph_object_rgw_bucket_list_url() {
  _ceph_object_rgw_resource_list_url bucket "$1"
}

# ── Gateway ───────────────────────────────────────────────────────────────────

# RGW Gateway 목록 API GET
_ceph_object_gateway_list_get() {
  local resp="" title="${1:-}"
  ceph_http_prepare
  if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X GET \
    "$DOMAIN/rgw/gateway/list?provider=$PROVIDER_ID"; then
    return 1
  fi
  printf '%s' "$resp"
}

# Gateway 응답에서 daemon|zonegroup 쌍 추출
_ceph_object_gateway_pairs_from_resp() {
  "$JQ_CMD" -r '
    (.data // [])[]
    | (.id // empty) as $id
    | select($id != "" and $id != null)
    | "\($id)|\(.zonegroupName // "")"
  ' <<< "$1" 2>/dev/null
}

# Gateway 목록 조회 후 첫 daemon·zonegroup 자동 선택 (0=성공, 1=API실패, 2=없음)
ceph_select_rgw_daemon() {
  local resp="" daemon zg
  local -a daemons=() zonegroups=()
  local -i n _w=20

  echo "🚦 실행 전 확인"
  echo "🔎 RGW Gateway 조회"
  ui_divider thin
  echo ""

  resp=$(_ceph_object_gateway_list_get "RGW Gateway 목록 조회") || return 1

  while IFS='|' read -r daemon zg; do
    [[ -z "$daemon" ]] && continue
    daemons+=("$daemon")
    zonegroups+=("${zg:-}")
  done < <(_ceph_object_gateway_pairs_from_resp "$resp")

  n=${#daemons[@]}
  [[ $n -eq 0 ]] && return 2

  export OBJECT_DAEMON_NAME="${daemons[0]}"
  export OBJECT_ZONEGROUP_NAME="${zonegroups[0]:-default}"
  printf '   %-*s : %s개 조회됨\n' "$_w" "Result" "$n"
  printf '   %-*s : %s\n' "$_w" "Selection" "자동 선택"
  printf '   %-*s : %s\n' "$_w" "Daemon Name" "$OBJECT_DAEMON_NAME"
  printf '   %-*s : %s\n' "$_w" "Zonegroup" "$OBJECT_ZONEGROUP_NAME"
  if (( n > 1 )); then
    printf '   %-*s : %s\n' "$_w" "Note" \
      "여러 개의 RGW Gateway가 조회되어 첫 번째 항목을 자동 선택했습니다."
  fi
  echo ""
  return 0
}

# ids.env 또는 Gateway 목록에서 daemon 이름 복구
ceph_object_resolve_daemon() {
  local daemon="${OBJECT_DAEMON_NAME:-}" resp="" pair

  [[ -n "$daemon" ]] && { printf '%s' "$daemon"; return 0; }

  resp=$(_ceph_object_gateway_list_get) || return 1
  pair=$(_ceph_object_gateway_pairs_from_resp "$resp" | head -n1)
  [[ -n "$pair" ]] || return 1
  daemon="${pair%%|*}"
  export OBJECT_DAEMON_NAME="$daemon"
  printf '%s' "$daemon"
}

# ── POST·검증·ids 공통 ────────────────────────────────────────────────────────

# 사전조건 실패 시 Object 생성 중단 메시지 출력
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

# POST returnCode 검증 ($5=1이면 COMMON_OK·COMMON_CREATED 허용)
_ceph_object_require_create_rc() {
  local tc="$1" title="$2" rc="$3" msg="$4" allow_common="${5:-0}"
  [[ -z "$rc" || "$rc" == "null" ]] && return 0
  cb_step_rc_ok "$rc" && return 0
  if [[ "$allow_common" == "1" && ( "$msg" == "COMMON_OK" || "$msg" == "COMMON_CREATED" ) ]]; then
    return 0
  fi
  cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
  return 1
}

# POST/GET 응답 JSON에서 bucketId 추출
_ceph_object_bucket_id_from_resp() {
  safe_jq '.data.id // .data.bucketId // .id // .bucketId // empty' "$1"
}

# Bucket GET API로 bucketId 조회
_ceph_object_fetch_bucket_id() {
  local bucket="$1" owner="$2" resp=""
  ceph_http_prepare
  if ! cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -G -X GET \
    "$DOMAIN/rgw/bucket/${bucket}" \
    --data-urlencode "daemonName=$_CEPH_OBJECT_RUN_DAEMON" \
    --data-urlencode "provider=$PROVIDER_ID" \
    --data-urlencode "owner=$owner" \
    --data-urlencode "zonegroup=$_CEPH_OBJECT_RUN_ZONEGROUP"; then
    return 1
  fi
  _ceph_object_bucket_id_from_resp "$resp"
}

# 응답값 또는 GET으로 bucketId 확정
_ceph_object_resolve_bucket_id() {
  local name="$1" from_resp="${2:-}" bid="$from_resp"
  [[ -z "$bid" || "$bid" == "null" ]] && bid=$(_ceph_object_fetch_bucket_id \
    "$name" "${OBJECT_USER_UID:-}" 2>/dev/null || true)
  [[ -n "$bid" && "$bid" != "null" ]] && printf '%s' "$bid"
}

# POST 성공 후 목록 폴링·ids.env 저장·확인 PASS 출력
_ceph_object_finish_create_verify() {
  local resource_title="$1" name="$2" list_url="$3" check_fn="$4" pass_msg="$5"
  shift 5

  ceph_step_poll_create_list_verify "$(ceph_object_create_verify_fail_hint)" \
    "$resource_title" "$name" "$list_url" "$check_fn" || return 1
  ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_OBJECT" \
    _CEPH_OBJECT_IDS_HDR_DONE "$@"
  ceph_step_emit_list_verify_pass "$pass_msg"
}

# ── try_step 단계 ─────────────────────────────────────────────────────────────

# INT-CEPH-013 — RGW User POST 및 목록 확인
_ceph_object_create_user() {
  local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
  local resp rc msg body

  body=$("$JQ_CMD" -nc \
    --arg dn "$_CEPH_OBJECT_RUN_DAEMON" --arg uid "$_CEPH_OBJECT_RUN_USER_UID" \
    --arg dname "$_CEPH_OBJECT_RUN_USER_DISPLAY_NAME" --arg em "$_CEPH_OBJECT_RUN_USER_EMAIL" \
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
  rc=$(safe_jq '.returnCode // .status // empty' "$resp")
  msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
  _ceph_object_require_create_rc "$tc" "$title" "$rc" "$msg" 1 || return 1

  cb_step_emit_create_result_kv "$tc" "$title" \
    "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
    "UID" "$_CEPH_OBJECT_RUN_USER_UID" "Daemon" "$_CEPH_OBJECT_RUN_DAEMON"

  OBJECT_USER_UID="$_CEPH_OBJECT_RUN_USER_UID"
  OBJECT_DAEMON_NAME="$_CEPH_OBJECT_RUN_DAEMON"
  _ceph_object_finish_create_verify "RGW User" "$_CEPH_OBJECT_RUN_USER_UID" \
    "$(ceph_object_rgw_user_list_url "$_CEPH_OBJECT_RUN_DAEMON")" \
    ceph_object_json_user_in_list_response "목록에서 User 확인됨" \
    OBJECT_USER_UID OBJECT_DAEMON_NAME
}

# INT-CEPH-013 — RGW Role POST 및 목록 확인
_ceph_object_create_role() {
  local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
  local resp rc msg policy_str body

  policy_str=$("$JQ_CMD" -nc '{
    Version: "2012-10-17",
    Statement: [{
      Sid: "ExampleToAssumeRole", Effect: "Allow",
      Principal: {AWS: "arn:aws:iam:::user/dashboard"},
      Action: "sts:AssumeRole",
      Resource: "arn:aws:iam:::role/example-role"
    }]
  }')
  body=$("$JQ_CMD" -nc --arg rn "$_CEPH_OBJECT_RUN_ROLE_NAME" --arg policy "$policy_str" \
    '{roleName: $rn, rolePath: "/", roleAssumePolicyDoc: $policy}')

  if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
    -X POST "$DOMAIN/rgw/user/role?provider=$PROVIDER_ID" -d "$body"; then
    cb_step_fail_after_safe_curl "$resp"
    return 1
  fi
  rc=$(safe_jq '.returnCode // .status // empty' "$resp")
  msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
  _ceph_object_require_create_rc "$tc" "$title" "$rc" "$msg" 1 || return 1

  cb_step_emit_create_result_kv "$tc" "$title" \
    "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
    "Name" "$_CEPH_OBJECT_RUN_ROLE_NAME"

  OBJECT_ROLE_NAME="$_CEPH_OBJECT_RUN_ROLE_NAME"
  _ceph_object_finish_create_verify "RGW User Role" "$_CEPH_OBJECT_RUN_ROLE_NAME" \
    "$(ceph_object_rgw_role_list_url)" ceph_object_json_role_in_list_response \
    "목록에서 Role 확인됨" OBJECT_ROLE_NAME
}

# INT-CEPH-014 — RGW Bucket POST 및 목록 확인 (최대 90s)
_ceph_object_create_bucket() {
  local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
  local resp rc msg body bucket_id

  if [[ -z "${OBJECT_USER_UID:-}" ]]; then
    cb_step_fail_validate_here "Message" "RGW User UID가 없어 Bucket을 생성할 수 없습니다."
    return 1
  fi

  body=$("$JQ_CMD" -nc \
    --arg dn "$_CEPH_OBJECT_RUN_DAEMON" --arg zg "$_CEPH_OBJECT_RUN_ZONEGROUP" \
    --arg bkt "$_CEPH_OBJECT_RUN_BUCKET_NAME" --arg uid "$OBJECT_USER_UID" \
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
  rc=$(safe_jq '.returnCode // .status // empty' "$resp")
  msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
  _ceph_object_require_create_rc "$tc" "$title" "$rc" "$msg" 1 || return 1

  bucket_id=$(_ceph_object_bucket_id_from_resp "$resp")
  cb_step_emit_create_result_kv "$tc" "$title" \
    "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
    "Name" "$_CEPH_OBJECT_RUN_BUCKET_NAME" "Owner(UID)" "$OBJECT_USER_UID"

  OBJECT_BUCKET_NAME="$_CEPH_OBJECT_RUN_BUCKET_NAME"
  bucket_id=$(_ceph_object_resolve_bucket_id "$_CEPH_OBJECT_RUN_BUCKET_NAME" "$bucket_id")
  [[ -n "$bucket_id" ]] && OBJECT_BUCKET_ID="$bucket_id"

  if ! CEPH_CREATE_VERIFY_MAX=18 CEPH_CREATE_VERIFY_INTERVAL_SEC=5 \
    _ceph_object_finish_create_verify "RGW Bucket" "$_CEPH_OBJECT_RUN_BUCKET_NAME" \
      "$(ceph_object_rgw_bucket_list_url "$_CEPH_OBJECT_RUN_DAEMON")" \
      ceph_object_json_bucket_in_list_response "목록에서 Bucket 확인됨" \
      OBJECT_BUCKET_NAME OBJECT_BUCKET_ID; then
    return 1
  fi
  _CEPH_OBJECT_BUCKET_CREATED=1
}

# INT-CEPH-014 — Bucket PUT으로 Lifecycle 설정 (Bucket 미생성 시 SKIP)
_ceph_object_create_lifecycle() {
  local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
  local resp rc msg body bucket_id

  if [[ "${_CEPH_OBJECT_BUCKET_CREATED:-0}" -ne 1 ]]; then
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
    --arg dn "$_CEPH_OBJECT_RUN_DAEMON" --arg zg "$_CEPH_OBJECT_RUN_ZONEGROUP" --arg bid "$bucket_id" \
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
    -X PUT "$DOMAIN/rgw/bucket/${OBJECT_BUCKET_NAME}?daemonName=${_CEPH_OBJECT_RUN_DAEMON}&provider=${PROVIDER_ID}" \
    -d "$body"; then
    cb_step_fail_after_safe_curl "$resp"
    return 1
  fi
  if [[ "${SAFE_CURL_HTTP_CODE:-}" != "204" ]]; then
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    _ceph_object_require_create_rc "$tc" "$title" "$rc" "$msg" 1 || return 1
  fi

  cb_step_emit_create_result_kv "$tc" "$title" \
    "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-204}" \
    "Bucket" "$OBJECT_BUCKET_NAME"
  cb_step_pass_here
}

# ── 진입점 ───────────────────────────────────────────────────────────────────

create_object_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()
  local TS prefix _sel_rc=0

  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/create/ceph_create_object_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  # 토큰·RGW Gateway 사전조건 확인
  [[ "${CB_CREATE_VERBOSE_TOKEN:-${PRECONDITIONS_VERBOSE_TOKEN:-false}}" != "true" ]] && export TOKEN_QUIET=1
  if ! CB_COMMON_QUIET=1 ceph_ensure_token_and_curl_opts refresh_or_issue; then
    cb_step_fail_reason "-" "${CEPH_CREATE_TITLE_OBJECT}" "토큰 확인 실패" \
      "RGW Gateway 조회 전 인증을 확인할 수 없습니다."
    ceph_step_log_end
    return 1
  fi

  ceph_select_rgw_daemon || _sel_rc=$?
  case "$_sel_rc" in
    1)
      _ceph_object_abort_create \
        "RGW Gateway 목록 조회에 실패했습니다." \
        "인증 정보, API 연결 상태 및 RGW 서비스 상태를 확인한 후 [4] Object를 다시 실행하세요."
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

  _CEPH_OBJECT_RUN_DAEMON="$OBJECT_DAEMON_NAME"
  _CEPH_OBJECT_RUN_ZONEGROUP="${OBJECT_ZONEGROUP_NAME:-default}"
  unset OBJECT_BUCKET_NAME OBJECT_BUCKET_ID
  _CEPH_OBJECT_BUCKET_CREATED=0
  _CEPH_OBJECT_IDS_HDR_DONE=0

  # 리소스명 생성 (cb_res_prefix + YYYYMMDDHHMM)
  TS=$(date +%Y%m%d%H%M)
  prefix="$(cb_res_prefix)"
  _CEPH_OBJECT_RUN_USER_UID="${prefix}user-${TS}"
  _CEPH_OBJECT_RUN_USER_DISPLAY_NAME="${prefix}${TS}"
  _CEPH_OBJECT_RUN_USER_EMAIL="${prefix}${TS}@okestro.com"
  _CEPH_OBJECT_RUN_ROLE_NAME="${prefix}role-${TS}"
  _CEPH_OBJECT_RUN_BUCKET_NAME="${prefix}bucket-${TS}"

  ceph_step_source_try_step
  if declare -F ceph_tc_report_begin >/dev/null 2>&1; then
    ceph_tc_report_begin object || return $?
  fi

  # 목록 확인 폴링: User/Role 60s, Bucket 90s, 경과 로그 10s 간격
  export CEPH_CREATE_VERIFY_MAX="${CEPH_CREATE_VERIFY_MAX:-12}"
  export CEPH_CREATE_VERIFY_INTERVAL_SEC="${CEPH_CREATE_VERIFY_INTERVAL_SEC:-5}"
  export CEPH_CREATE_VERIFY_POLL_LINE_MIN_INTERVAL="${CEPH_CREATE_VERIFY_POLL_LINE_MIN_INTERVAL:-10}"
  export CB_STEP_POLL_PROGRESS_INDENT="${CB_STEP_POLL_PROGRESS_INDENT:-7}"

  echo "▶ ${CEPH_CREATE_TITLE_OBJECT} — ceph_create_object.sh"
  ui_divider thick
  echo ""

  try_step "INT-CEPH-013" "RGW 사용자 생성" _ceph_object_create_user
  try_step "INT-CEPH-013" "RGW 역할 생성" _ceph_object_create_role
  try_step "INT-CEPH-014" "RGW 버킷 생성" _ceph_object_create_bucket
  try_step "INT-CEPH-014" "RGW 버킷 Lifecycle 설정" _ceph_object_create_lifecycle

  if declare -F ceph_tc_report_finish >/dev/null 2>&1; then
    ceph_tc_report_finish
  fi
  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_CREATE_TITLE_OBJECT" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_object_resources"
fi
