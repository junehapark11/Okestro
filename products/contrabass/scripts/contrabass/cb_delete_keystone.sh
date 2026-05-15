#!/bin/bash
# Contrabass Keystone — 쿼터 테스트용 리소스 삭제
# ids·단계 처리·ids 정리 패턴: cb_delete_preconditions.sh 와 동일

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDS_FILE="${CB_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}/config/ids/ids.contrabass.env"

CB_DELETE_TITLE_KEYSTONE="Keystone 프로젝트 쿼터 제한 테스트 리소스 삭제"

if [[ "${CB_COMMON_LOADED:-}" != "true" ]]; then
  source "$SCRIPT_DIR/cb_common.sh"
fi
if [[ -f "${_LIB:-}/ui.sh" ]]; then
  source "${_LIB}/ui.sh"
else
  _CB_LIB_UI="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/lib"
  [[ -f "$_CB_LIB_UI/ui.sh" ]] && source "$_CB_LIB_UI/ui.sh"
  unset -v _CB_LIB_UI
fi
source "$SCRIPT_DIR/cb_create_common.sh"
source "$SCRIPT_DIR/cb_step_report.inc.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_delete_preconditions.sh"

# ids「Keystone 쿼터 …」주석 중 파일 맨 아래(최신) 시각만 표시 (사전조건 삭제와 동형)
_cb_key_delete_print_quota_block_ts() {
  local f="${IDS_FILE:-}"
  if [[ -z "$f" || ! -f "$f" ]]; then
    echo "🎯 삭제 대상(Keystone 쿼터 블록): 없음"
    echo ""
    return 0
  fi
  local _out
  _out=$(awk '
    /^#/ && /Keystone/ && /쿼터 테스트 리소스/ {
      if (match($0, /[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}/))
        last_ts = substr($0, RSTART, RLENGTH)
    }
    END {
      if (length(last_ts) > 0) print last_ts
    }
  ' "$f")
  if [[ -n "$_out" ]]; then
    echo "🎯 삭제 대상(Keystone 쿼터 블록)"
    echo "$_out" | sed 's/^/   /'
  else
    echo "🎯 삭제 대상(Keystone 쿼터 블록): 없음"
  fi
  echo ""
}

# export 가 없으면 구분선·제목·선행 빈 줄 제거 (cb_delete_preconditions 의 블록 정리와 동형)
_cb_key_delete_cleanup_keystone_quota_block_headers() {
  local f="${1:-}"
  [[ -n "$f" && -f "$f" ]] || return 0
  local _tmp
  _tmp="$(mktemp "${f}.cb_key_hdr.XXXXXX" 2>/dev/null)" || _tmp="${f}.cb_key_hdr.$$"
  awk '
    function is_sep(l,    r) {
      r = l
      return (r ~ /^#[[:space:]]+-{20,}[[:space:]]*$/)
    }
    function is_key_title(l,    r) {
      r = l
      return (index(r, "#") == 1 && index(r, "Keystone 쿼터 테스트 리소스 (단계 성공 시 기록)") > 0)
    }
    { buf[++n] = $0 }
    END {
      if (n < 1) exit 0
      for (i = 1; i <= n; i++) del[i] = 0
      for (t = 1; t <= n; t++) {
        if (!is_key_title(buf[t])) continue
        if (t < 2 || !is_sep(buf[t - 1])) continue
        nextsep = 0
        for (j = t + 1; j <= n; j++) {
          if (is_sep(buf[j])) {
            nextsep = j
            break
          }
        }
        end = (nextsep > 0 ? nextsep - 1 : n)
        has = 0
        for (j = t + 1; j <= end; j++) {
          if (index(buf[j], "export ") == 1) {
            has = 1
            break
          }
        }
        if (has) continue
        del[t] = 1
        del[t - 1] = 1
        if (t >= 3 && buf[t - 2] == "") del[t - 2] = 1
      }
      outc = 0
      for (i = 1; i <= n; i++) {
        if (!del[i]) out[++outc] = buf[i]
      }
      a = 1
      while (a <= outc && out[a] == "") a++
      b = outc
      while (b >= a && out[b] == "") b--
      if (a > b) exit 0
      for (i = a; i <= b; i++) print out[i]
    }
  ' "$f" >"$_tmp"
  mv -f "$_tmp" "$f"
}

delete_keystone_resources() {
  local script_start_time="${1:-$(date +%s)}"
  local run_started_compact
  run_started_compact=$(date '+%Y-%m-%d %H:%M:%S')
  local TIMESTAMP=$(date +%Y%m%d_%H%M%S)
  local LOG_FILE="${LOG_ROOT}/contrabass/delete/cb_delete_keystone_${TIMESTAMP}.log"

  mkdir -p "$(dirname "$LOG_FILE")"
  cb_step_log_init "$LOG_FILE"

  exec 3>&1
  cb_step_log_redirect_tee "$LOG_FILE"

  local total=0 success=0 fail=0
  local -a failed_steps=()

  # shellcheck source=/dev/null
  source "$SCRIPT_DIR/cb_try_step.inc.sh"

  if [[ ! -f "$IDS_FILE" ]]; then
    cb_step_fail_reason "INT-CON-046" "$CB_DELETE_TITLE_KEYSTONE" "ids.contrabass.env 파일이 존재하지 않습니다." "$(basename "$IDS_FILE")"
    exec 1>&3 2>&4 3>&- 4>&-
    return 1
  fi

  # shellcheck source=/dev/null
  source "$IDS_FILE"

  # X-Project-Id 를 쿼터 프로젝트로 바꾼 CURL 옵션 배열 (cb_create_keystone.sh 와 동일)
  _cb_keystone_curl_opts_quota_project() {
    local -n _target="$1"
    _target=("${CURL_OPTS[@]}")
    local i
    for i in "${!_target[@]}"; do
      if [[ "${_target[$i]}" == "X-Project-Id:"* ]]; then
        _target[$i]="X-Project-Id: $QUOTA_PROJECT_ID"
        return 0
      fi
    done
    cb_step_fail_reason_here "헤더 구성 오류" "CURL_OPTS에 X-Project-Id 가 없습니다"
    return 1
  }

  # INT-CON-046 — 쿼터 테스트 인스턴스 삭제 (배치 API, _cb_delete_batch_delete + 쿼터 CURL)
  delete_quota_instances() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-쿼터 테스트 인스턴스 삭제}"
    local -a ids=()
    local instance_data custom_curl_opts
    local _idlist

    [[ -n "${QUOTA_INSTANCE1_ID:-}" ]] && ids+=("$QUOTA_INSTANCE1_ID")
    [[ -n "${QUOTA_INSTANCE2_ID:-}" ]] && ids+=("$QUOTA_INSTANCE2_ID")

    if ((${#ids[@]} == 0)); then
      cb_step_pass "$tc" "$title" "삭제할 인스턴스 없음 (QUOTA_INSTANCE*_ID 미설정)"
      return 0
    fi
    if [[ -z "${QUOTA_PROJECT_ID:-}" ]]; then
      cb_step_fail_validate "$tc" "$title" "QUOTA_PROJECT_ID 없음" "instance_ids: ${ids[*]}"
      return 1
    fi

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    instance_data=$(printf '%s\n' "${ids[@]}" | $JQ_CMD -R . | $JQ_CMD -s --arg pid "$QUOTA_PROJECT_ID" \
      '{serverIds: ., migGpuServerIds: [], projectId: $pid}')
    _idlist="${ids[*]}"

    CB_DELETE_RESOURCE_LINE_FN() {
      _cb_prec_deleted_resource_line "쿼터 테스트 인스턴스(배치)" "$_idlist" "$QUOTA_PROJECT_ID" "serverIds" "projectId"
    }
    if _cb_delete_batch_delete "$DOMAIN/compute/servers" "$instance_data" "${custom_curl_opts[@]}"; then
      _cb_prec_remove_last_exports_for_vars "$IDS_FILE" QUOTA_INSTANCE1_ID QUOTA_INSTANCE1_NAME QUOTA_INSTANCE2_ID QUOTA_INSTANCE2_NAME
      return 0
    fi
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 1
  }

  # INT-CON-046 — 쿼터 테스트 보안 그룹 삭제
  delete_quota_security_group() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-쿼터 테스트 보안 그룹 삭제}"
    local sg_data custom_curl_opts
    local _gn="${QUOTA_SG_NAME:-}" _gi="${QUOTA_SG_ID:-}"

    if [[ -z "${QUOTA_SG_ID:-}" ]]; then
      cb_step_pass "$tc" "$title" "삭제할 보안 그룹 ID 없음 (QUOTA_SG_ID 미설정)"
      return 0
    fi
    if [[ -z "${QUOTA_PROJECT_ID:-}" ]]; then
      cb_step_fail_validate "$tc" "$title" "QUOTA_PROJECT_ID 없음" "securityGroup_id: $QUOTA_SG_ID"
      return 1
    fi

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi

    sg_data=$($JQ_CMD -n --arg id "$QUOTA_SG_ID" '{securityGroupIds: [$id]}')
    CB_DELETE_RESOURCE_LINE_FN() {
      _cb_prec_deleted_resource_line "쿼터 테스트 보안 그룹" "$_gn" "$_gi" "이름" "보안 그룹 ID"
    }
    if _cb_delete_batch_delete "$DOMAIN/network/security-groups?ownerProjectId=$QUOTA_PROJECT_ID" "$sg_data" "${custom_curl_opts[@]}"; then
      _cb_prec_remove_last_exports_for_vars "$IDS_FILE" QUOTA_SG_ID QUOTA_SG_NAME
      return 0
    fi
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    return 1
  }

  # INT-CON-046 — 프로젝트 삭제 전, 잔여 인스턴스 없음 확인
  verify_quota_instances_gone() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-인스턴스 삭제 확인}"
    local resp custom_curl_opts rc msg instance_count

    if [[ -z "${QUOTA_PROJECT_ID:-}" ]]; then
      cb_step_pass "$tc" "$title" "QUOTA_PROJECT_ID 없음 — 확인 생략"
      return 0
    fi

    if ! _cb_keystone_curl_opts_quota_project custom_curl_opts; then
      return 1
    fi
    if ! cb_step_safe_curl_into resp "$title" "${custom_curl_opts[@]}" -X GET \
      "$DOMAIN/compute/servers?projectId=$QUOTA_PROJECT_ID&size=2000&page=0"; then
      cb_step_fail_http_after_safe_curl
      return 1
    fi

    rc=$(safe_jq '.returnCode // empty' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")
    if [[ -n "$rc" ]] && ! cb_step_rc_ok "$rc"; then
      cb_step_fail_business "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$rc" "$msg"
      return 1
    fi

    instance_count=$(safe_jq 'if (.data | type) == "array" then (.data | length) elif (.servers | type) == "array" then (.servers | length) else 0 end' "$resp")

    echo "요청 결과"
    printf '   %-20s : %s\n' "returnCode" "${rc:-—}"
    printf '   %-20s : %s\n' "projectId" "$QUOTA_PROJECT_ID"
    printf '   %-20s : %s\n' "instance_count" "$instance_count"

    if [[ ${instance_count:-0} -eq 0 ]]; then
      cb_step_pass_here "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "잔여 인스턴스 없음"
      return 0
    fi
    cb_step_fail_validate_here "인스턴스가 아직 남아 있음" "instance_count: ${instance_count:-?}"
    return 1
  }

  # INT-CON-046 — 쿼터 테스트 프로젝트 삭제 (기본 프로젝트 스코프 CURL_OPTS)
  delete_quota_project() {
    local tc="${CB_TRY_STEP_TC_ID:-}"
    local title="${CB_TRY_STEP_TITLE:-쿼터 테스트 프로젝트 삭제}"
    local resp data code succ failc msg
    local _pn="${QUOTA_PROJECT_NAME:-}" _pi="${QUOTA_PROJECT_ID:-}"

    if [[ -z "${QUOTA_PROJECT_ID:-}" ]]; then
      cb_step_pass "$tc" "$title" "삭제할 프로젝트 ID 없음"
      return 0
    fi

    CB_DELETE_RESOURCE_LINE_FN() {
      _cb_prec_deleted_resource_line "쿼터 테스트 프로젝트" "$_pn" "$_pi" "이름" "프로젝트 ID"
    }

    data=$($JQ_CMD -n --arg id "$QUOTA_PROJECT_ID" '{projectIds: [$id]}')

    if ! cb_step_safe_curl_into resp "$title" "${CURL_OPTS[@]}" -X DELETE \
      "$DOMAIN/identity/projects?providerId=$PROVIDER_ID" -d "$data"; then
      unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
      cb_step_fail_http_after_safe_curl
      return 1
    fi

    code=$(safe_jq 'if .returnCode then (.returnCode|tostring) elif .returnMessage then .returnMessage else empty end' "$resp")
    succ=$(safe_jq '.data.successCount // -1' "$resp")
    failc=$(safe_jq '.data.failedCount // -1' "$resp")
    msg=$(safe_jq '.message // .data.message // empty' "$resp")

    if [[ -n "$code" ]] && ! cb_step_rc_ok "$code"; then
      unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
      cb_step_fail_business "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "$code" "$msg"
      return 1
    fi
    if ((succ >= 1 && failc == 0)); then
      _cb_delete_invoke_resource_line_then_pass_and_wait "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: ${code:-200}" "projectId: $QUOTA_PROJECT_ID"
      _cb_prec_remove_last_exports_for_vars "$IDS_FILE" QUOTA_PROJECT_ID QUOTA_PROJECT_NAME
      return 0
    fi
    if cb_step_rc_ok "$code"; then
      _cb_delete_invoke_resource_line_then_pass_and_wait "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: $code" "projectId: $QUOTA_PROJECT_ID"
      _cb_prec_remove_last_exports_for_vars "$IDS_FILE" QUOTA_PROJECT_ID QUOTA_PROJECT_NAME
      return 0
    fi
    if [[ -z "$code" && "$succ" -eq -1 && "$failc" -eq -1 ]]; then
      _cb_delete_invoke_resource_line_then_pass_and_wait "HTTP: ${SAFE_CURL_HTTP_CODE:-?}" "returnCode: —" "배치 카운트 없음 — HTTP 성공으로 간주" "projectId: $QUOTA_PROJECT_ID"
      _cb_prec_remove_last_exports_for_vars "$IDS_FILE" QUOTA_PROJECT_ID QUOTA_PROJECT_NAME
      return 0
    fi
    unset -f CB_DELETE_RESOURCE_LINE_FN 2>/dev/null || true
    cb_step_fail_business "$tc" "$title" "${SAFE_CURL_HTTP_CODE:-?}" "${code:-?}" "$msg"
    return 1
  }

  echo "▶ ${CB_BATCH_DELETE_RESOURCES:+[배치] }Keystone 쿼터 테스트 리소스 삭제 — cb_delete_keystone.sh"
  ui_divider thick
  echo ""
  _cb_key_delete_print_quota_block_ts

  try_step "INT-CON-046" "쿼터 테스트 인스턴스 삭제" delete_quota_instances
  cb_step_wait_async_done 15
  try_step "INT-CON-046" "쿼터 테스트 보안 그룹 삭제" delete_quota_security_group
  try_step "INT-CON-046" "인스턴스 삭제 확인" verify_quota_instances_gone
  try_step "INT-CON-046" "쿼터 테스트 프로젝트 삭제" delete_quota_project

  exec 1>&3 2>&4 3>&- 4>&-

  if ((fail == 0)); then
    _cb_prec_remove_last_exports_for_vars "$IDS_FILE" \
      QUOTA_INSTANCE1_ID QUOTA_INSTANCE1_NAME QUOTA_INSTANCE2_ID QUOTA_INSTANCE2_NAME \
      QUOTA_SG_ID QUOTA_SG_NAME QUOTA_PROJECT_ID QUOTA_PROJECT_NAME
    _cb_key_delete_cleanup_keystone_quota_block_headers "$IDS_FILE"
  fi

  cb_step_emit_summary "$script_start_time" "$run_started_compact" "$CB_DELETE_TITLE_KEYSTONE" "$total" "$success" "$fail" "${failed_steps[@]}" | tee -a "$LOG_FILE"

  if [[ "${CB_BATCH_DELETE_RESOURCES:-}" != "1" ]] || [[ "${CB_BATCH_FINAL_STEP:-}" == "1" ]]; then
    read -rp "계속하려면 Enter를 누르세요 > " _
  fi

  if ((fail > 0)); then
    return 1
  fi
  return 0
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  delete_keystone_resources "$@"
fi
