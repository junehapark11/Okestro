#!/bin/bash
# CEPH (SDS+) Block 생성 — NVMe-oF 준비 → Subsystem · RBD Image · Snapshot
# try_step·POST는 이 파일, Pool·Version·NVMe UI는 ceph_block_lib

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CEPH_SCRIPT_ROOT="${CEPH_SCRIPT_ROOT:-$(dirname "$SCRIPT_DIR")}"
CEPH_ROOT="${CEPH_ROOT:-$(dirname "$(dirname "$CEPH_SCRIPT_ROOT")")}"
IDS_FILE="${CEPH_IDS_FILE:-$CEPH_ROOT/config/ids/ids.ceph.env}"
CB_COMMON_DIR="${CB_COMMON_DIR:-$CEPH_ROOT/scripts/common}"

if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
  # shellcheck source=/dev/null
  source "$CEPH_SCRIPT_ROOT/core/ceph_common.sh"
fi
if ! declare -f cb_step_safe_curl_into &>/dev/null; then
  # shellcheck source=/dev/null
  source "$CB_COMMON_DIR/cb_step_report.inc.sh"
fi

# TC 리포트 훅 (report/product-script/ceph) — 미존재 시 조용히 생략
CEPH_REPORT_DIR="${CEPH_REPORT_DIR:-$(cd "$CEPH_ROOT/../.." 2>/dev/null && pwd)/report/product-script/ceph}"
# shellcheck source=/dev/null
[[ -f "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh" ]] && source "$CEPH_REPORT_DIR/ceph_tc_report_hooks.sh"

# shellcheck source=/dev/null
source "$CEPH_SCRIPT_ROOT/core/ceph_block_lib.sh"

CEPH_CREATE_TITLE_BLOCK="${CEPH_CREATE_TITLE_BLOCK:-Block 리소스 생성}"
CEPH_BLOCK_NVME_PRECOND_TC="-"
CEPH_BLOCK_NVME_PRECOND_TITLE="NVMe-oF 서비스 생성"

# Replicated Pool 없으면 중단 안내 후 종료
_ceph_block_abort_no_replicated_pool() {
  : "${RED:=}" "${NC:=}"
  echo ""
  ui_divider double
  echo -e "${RED}⛔ Block 생성 테스트를 중단합니다.${NC}"
  ui_divider double
  echo ""
  echo "   원인"
  echo "     • Block 생성 테스트에 사용할 Replicated Pool이 없습니다."
  echo ""
  echo "   조치"
  echo "     • [1] Cluster를 먼저 실행하여 Replicated Pool을 생성하세요."
  echo "     • 생성 완료 후 [3] Block을 다시 실행하세요."
  echo ""
  return 1
}

# Block 생성 시나리오 진입점
create_block_resources() {
  local script_start_time run_started_compact TIMESTAMP LOG_FILE
  local total=0 success=0 fail=0 skip=0
  local -a failed_steps=()
  local TS prefix pool_name placement_json
  local image_name nvme_group nvme_service_id nvme_gw_group nvme_service_name nvme_nqn
  local nvme_enabled=0 nvme_gw_ready=0 nvme_service_resp=""
  local version_rc=0
  local _ceph_block_ids_header_done=0

  script_start_time=$(date +%s)
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  LOG_FILE="${LOG_ROOT}/ceph/create/ceph_create_block_${TIMESTAMP}.log"

  ceph_step_log_begin "$LOG_FILE"

  # Cluster ids에서 Replicated Pool 확보
  if _ceph_ids_file_has_sections "${IDS_FILE:-}"; then
    cb_ids_source_latest_section "$IDS_FILE" "$CEPH_IDS_SECTION_MARKER_CLUSTER" 2>/dev/null || true
  fi
  pool_name="$(_ceph_block_resolve_replicated_pool)"
  if [[ -z "$pool_name" ]]; then
    _ceph_block_abort_no_replicated_pool
    ceph_step_log_end
    return 1
  fi

  # Ceph 버전·NVMe-oF 사용 여부 결정
  _ceph_block_resolve_create_version "$pool_name"
  version_rc=$?
  if [[ $version_rc -ne 0 ]]; then
    ceph_step_log_end
    return "$version_rc"
  fi
  _ceph_block_version_has_nvme "${CEPH_BLOCK_VERSION:-304}" && nvme_enabled=1

  # 기존 Block ids 복원 (재실행 시)
  if _ceph_ids_file_has_sections "${IDS_FILE:-}"; then
    cb_ids_source_latest_section "$IDS_FILE" "$CEPH_IDS_SECTION_MARKER_BLOCK" 2>/dev/null || true
  fi

  TS=$(date +%Y%m%d%H%M)
  prefix="$(cb_res_prefix)"

  # 생성할 image·NVMe 리소스명 일괄 정의
  image_name="${prefix}image-${TS}"
  if [[ $nvme_enabled -eq 1 ]]; then
    nvme_group="${prefix}${TS}"
    nvme_service_id="${pool_name}.${nvme_group}"
    nvme_gw_group="$nvme_group"
    nvme_service_name="nvmeof.${nvme_service_id}"
    nvme_nqn="nqn.$(date +%Y-%m).com.ceph:$(date +%s)000"
  fi

  # POST returnCode 검증 ($5=1이면 COMMON_OK/COMMON_CREATED 허용)
  _ceph_block_require_create_rc() {
    local tc="$1" title="$2" rc="$3" msg="$4" allow_common="${5:-0}"
    [[ -z "$rc" || "$rc" == "null" ]] && return 0
    cb_step_rc_ok "$rc" && return 0
    if [[ "$allow_common" == "1" && ( "$msg" == "COMMON_OK" || "$msg" == "COMMON_CREATED" ) ]]; then
      return 0
    fi
    cb_step_fail_return_code "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
    return 1
  }

  # NVMe-oF running 대기·재선택 실패 처리 (사전조건)
  _ceph_block_fail_nvme_wait_or_select() {
    local svc_name="$1" wait_rc="$2"
    case "$wait_rc" in
      0) return 0 ;;
      1)
        ceph_fail_service_running_wait "$svc_name" "NVMe-oF" \
          "$CEPH_BLOCK_NVME_PRECOND_TC" "$CEPH_BLOCK_NVME_PRECOND_TITLE"
        ;;
      3)
        cb_step_fail_reason "$CEPH_BLOCK_NVME_PRECOND_TC" "$CEPH_BLOCK_NVME_PRECOND_TITLE" \
          "NVMe-oF 서비스 선택 취소" "Service" "$svc_name"
        ;;
      *)
        cb_step_fail_reason "$CEPH_BLOCK_NVME_PRECOND_TC" "$CEPH_BLOCK_NVME_PRECOND_TITLE" \
          "NVMe-oF 목록 재조회/재선택 실패" "Service" "$svc_name"
        ;;
    esac
    return 1
  }

  # NVMe-oF 신규 POST → running 확인 → ids·gwGroup 확정
  _ceph_block_prepare_nvme_create() {
    local tc="$CEPH_BLOCK_NVME_PRECOND_TC" title="$CEPH_BLOCK_NVME_PRECOND_TITLE"
    local service_type="nvmeof" block_pool="$pool_name"
    local created_nvme_name
    local resp rc msg payload wait_rc

    _ceph_block_print_nvme_section_header "🔨 NVMe-oF 서비스 생성"

    payload=$("$JQ_CMD" -n \
      --arg sn "$nvme_service_name" --arg st "$service_type" \
      --arg sid "$nvme_service_id" --arg pool "$block_pool" \
      --arg grp "$nvme_group" --argjson placement "$placement_json" \
      '{serviceName:$sn, serviceSpec:{serviceType:$st, unmanaged:false, placement:$placement,
        serviceId:$sid, pool:$pool, group:$grp}}')

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/cluster/service?provider=$PROVIDER_ID" -d "$payload"; then
      cb_step_fail_reason "$tc" "$title" "NVMe-oF 서비스 POST 실패"
      return 1
    fi
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    _ceph_block_require_create_rc "$tc" "$title" "$rc" "$msg" || return 1

    BLOCK_NVME_SERVICE_NAME="$nvme_service_name"
    BLOCK_NVME_POOL="$block_pool"
    BLOCK_NVME_GROUP="$nvme_group"
    BLOCK_NVME_GW_GROUP="$nvme_gw_group"
    BLOCK_NVME_OWNS_SERVICE="1"
    BLOCK_NVME_REUSED=""
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done \
      BLOCK_NVME_SERVICE_NAME BLOCK_NVME_POOL BLOCK_NVME_GROUP BLOCK_NVME_GW_GROUP BLOCK_NVME_OWNS_SERVICE

    created_nvme_name="$nvme_service_name"
    _ceph_block_confirm_nvme_create_running "$created_nvme_name" \
      "${CEPH_BLOCK_CREATE_RUNNING_WAIT_MAX:-72}"
    wait_rc=$?
    _ceph_block_fail_nvme_wait_or_select "$created_nvme_name" "$wait_rc" || return 1

    [[ -n "${NVME_SERVICE_RESP_REFRESHED:-}" ]] && nvme_service_resp="$NVME_SERVICE_RESP_REFRESHED"
    _ceph_block_commit_nvme_selection "$nvme_service_resp" "$pool_name" own _ceph_block_ids_header_done
    return 0
  }

  # INT-CEPH-011 NVMe Subsystem POST
  _ceph_block_create_subsystem() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg gw nqn="$nvme_nqn"

    if [[ $nvme_enabled -eq 0 ]]; then
      cb_step_skip_here "Cause" "NVMe-oF 미사용" "Action" "Subsystem 생성 생략"
      return 0
    fi
    if [[ $nvme_gw_ready -eq 0 ]]; then
      cb_step_skip_here "Cause" "NVMe-oF 서비스 running 미확인" "Action" "Subsystem 생성 생략"
      return 0
    fi

    gw="${BLOCK_NVME_GW_GROUP:-}"
    [[ -z "$gw" ]] && { cb_step_skip_here "Cause" "gwGroup 없음" "Action" "생략"; return 0; }

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/rbd/nvme/subsystem?provider=$PROVIDER_ID" \
      -d '{"nqn":"'"$nqn"'","maxNamespaces":1024,"gwGroup":"'"$gw"'","enableHa":true}'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    _ceph_block_require_create_rc "$tc" "$title" "$rc" "$msg" 1 || return 1

    BLOCK_NVME_NQN="$nqn"
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done BLOCK_NVME_NQN
    cb_step_emit_create_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "NQN" "$nqn" "gwGroup" "$gw"
  }

  # INT-CEPH-009 RBD Image POST + 목록 확인
  _ceph_block_create_rbd() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/rbd/image?provider=$PROVIDER_ID" \
      -d '{
      "poolName": "'"$pool_name"'",
      "namespace": null,
      "name": "'"$image_name"'",
      "size": 1073741824,
      "configuration": {},
      "features": ["deep-flatten", "exclusive-lock", "fast-diff", "layering", "object-map"],
      "imageMirrorMode": "",
      "objSize": 4194304,
      "scheduleInterval": "",
      "stripeCount": 1,
      "stripeUnit": 4194304
    }'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    _ceph_block_require_create_rc "$tc" "$title" "$rc" "$msg" 1 || return 1

    cb_step_emit_create_result_kv "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Image Name" "$image_name" "Pool" "$pool_name"

    if ! _ceph_block_verify_image_created "$pool_name" "$image_name"; then
      return 1
    fi

    BLOCK_IMAGE_NAME="$image_name"
    BLOCK_IMAGE_POOL="$pool_name"
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done \
      BLOCK_IMAGE_NAME BLOCK_IMAGE_POOL
    cb_step_emit_verify_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "200" \
      "Result" "목록에서 Image 확인됨"
  }

  # INT-CEPH-010 RBD Snapshot POST + tab 확인
  _ceph_block_create_snapshot() {
    local tc="${CB_TRY_STEP_TC_ID:-}" title="${CB_TRY_STEP_TITLE:-}"
    local resp rc msg snapshot_name verified_name

    if [[ -z "${BLOCK_IMAGE_NAME:-}" || -z "${BLOCK_IMAGE_POOL:-}" ]]; then
      cb_step_skip_here "Cause" "RBD Image 없음" "Action" "Snapshot 생성 생략"
      return 0
    fi

    snapshot_name="${image_name}_$(date '+%Y-%m-%dT%H:%M:%S')+09:00"

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" \
      -X POST "$DOMAIN/rbd/image/${BLOCK_IMAGE_POOL}/${BLOCK_IMAGE_NAME}/snapshot?provider=$PROVIDER_ID" \
      -d '{"snapshotName":"'"$snapshot_name"'","mirrorImageSnapshot":false}'; then
      cb_step_fail_after_safe_curl "$resp"
      return 1
    fi
    rc=$(safe_jq '.returnCode // .status // empty' "$resp")
    msg=$(safe_jq '.returnMessage // .message // empty' "$resp")
    _ceph_block_require_create_rc "$tc" "$title" "$rc" "$msg" 1 || return 1

    cb_step_emit_create_result_kv "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "${rc:-200}" \
      "Requested Name" "$snapshot_name"

    if ! _ceph_block_verify_snapshot_created \
        "$BLOCK_IMAGE_POOL" "$BLOCK_IMAGE_NAME" "$snapshot_name"; then
      return 1
    fi

    verified_name="${CEPH_BLOCK_VERIFIED_SNAPSHOT_NAME:-$snapshot_name}"
    BLOCK_SNAPSHOT_NAME="$verified_name"
    ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" _ceph_block_ids_header_done \
      BLOCK_SNAPSHOT_NAME

    cb_step_emit_verify_result_pass "$tc" "$title" \
      "HTTP" "${SAFE_CURL_HTTP_CODE:-?}" "returnCode" "200" \
      "Result" "imageSnapshots에서 Snapshot 확인됨"
  }

  # NVMe-oF 조회·선택·신규 생성 (305/306, try_step 제외)
  if [[ $nvme_enabled -eq 1 ]]; then
    [[ "${CB_CREATE_VERBOSE_TOKEN:-${PRECONDITIONS_VERBOSE_TOKEN:-false}}" != "true" ]] && export TOKEN_QUIET=1
    if ! CB_COMMON_QUIET=1 ceph_ensure_token_and_curl_opts ensure_valid_token; then
      cb_step_fail_reason "-" "${CEPH_CREATE_TITLE_BLOCK}" "토큰 확인 실패" \
        "NVMe-oF 서비스 조회 전 인증을 확인할 수 없습니다."
      ceph_step_log_end
      return 1
    fi

    nvme_gw_ready=0
    placement_json='{}'

    _ceph_block_print_nvme_section_header "🔎 NVMe-oF 서비스 조회"
    nvme_service_resp=$(_ceph_block_fetch_service_list 2>/dev/null) || nvme_service_resp=""
    if [[ "$(_ceph_block_nvmeof_service_count "$nvme_service_resp")" -eq 0 ]]; then
      _ceph_block_print_nvme_empty_auto_create_notice
      cb_step_read_enter_to_continue "Enter를 누르면 NVMe-oF 서비스 생성을 진행합니다... "
      NVME_SVC_ACTION="create"
    else
      _ceph_block_select_nvme_for_subsystem "$nvme_service_resp"
    fi

    case "${NVME_SVC_ACTION:-}" in
      cancel)
        echo ""
        echo "ℹ️ Block 테스트를 취소하고 이전 메뉴로 돌아갑니다."
        sleep 1.5
        ceph_step_log_end
        return 2
        ;;
      reuse)
        _ceph_block_commit_nvme_selection "$nvme_service_resp" "$pool_name" reuse _ceph_block_ids_header_done
        if _ceph_block_confirm_nvme_reuse_running "$SELECT_NVME_SVC_NAME"; then
          nvme_gw_ready=1
        else
          ceph_fail_service_running_wait "$SELECT_NVME_SVC_NAME" "NVMe-oF" \
            "$CEPH_BLOCK_NVME_PRECOND_TC" "$CEPH_BLOCK_NVME_PRECOND_TITLE"
        fi
        ;;
      *)
        _ceph_block_prepare_nvme_create && nvme_gw_ready=1
        ;;
    esac
  fi

  # try_step: Subsystem · RBD Image · Snapshot
  ceph_step_source_try_step
  if declare -F ceph_tc_report_begin >/dev/null 2>&1; then
    ceph_tc_report_begin block || return $?
  fi

  # 목록 확인 폴링 — 최대 60~90초, 경과 로그 10초 간격
  export CEPH_CREATE_VERIFY_POLL_LINE_MIN_INTERVAL="${CEPH_CREATE_VERIFY_POLL_LINE_MIN_INTERVAL:-10}"

  if [[ $nvme_enabled -eq 1 ]]; then
    try_step "INT-CEPH-011" "NVMe Subsystem 생성" _ceph_block_create_subsystem
  fi
  try_step "INT-CEPH-009" "RBD Image 생성" _ceph_block_create_rbd
  try_step "INT-CEPH-010" "RBD Snapshot 생성" _ceph_block_create_snapshot

  if declare -F ceph_tc_report_finish >/dev/null 2>&1; then
    ceph_tc_report_finish
  fi
  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CEPH_CREATE_TITLE_BLOCK" \
    "$total" "$success" "$fail" "$skip" "${failed_steps[@]}"
  ceph_step_log_end

  [[ $fail -eq 0 ]]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Usage: source this file and call create_block_resources"
fi
