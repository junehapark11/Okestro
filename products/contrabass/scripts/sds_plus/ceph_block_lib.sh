#!/bin/bash
# Block create/delete 공통 — Create 사전조건·NVMe-oF 준비·cluster/service 파싱 (try_step은 각 스크립트)

if [[ "${CEPH_BLOCK_LIB_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export CEPH_BLOCK_LIB_LOADED="true"

# --- 1. Create 사전조건 (Version·Pool) ---

# 304/305/306 → 표시 라벨
_ceph_block_version_label() {
  case "$1" in
    304) echo "3.0.4" ;;
    305) echo "3.0.5" ;;
    306) echo "3.0.6" ;;
    *) echo "$1" ;;
  esac
}

# 304/305/306 → 시나리오 단계 요약 문자열
_ceph_block_scenario_steps_line() {
  case "$1" in
    304) echo "RBD Image + Snapshot" ;;
    305|306) echo "NVMe-oF + Subsystem + RBD + Snapshot" ;;
    *) echo "" ;;
  esac
}

# 선택 버전 시나리오 안내 출력
_ceph_block_print_scenario_apply() {
  local code="$1" label steps
  label="$(_ceph_block_version_label "$code")"
  steps="$(_ceph_block_scenario_steps_line "$code")"
  : "${PURPLE:=}" "${NC:=}"
  if [[ -n "$steps" ]]; then
    echo -e " ${PURPLE}ℹ️ ${label} 시나리오 적용 (${steps})${NC}"
  else
    echo -e " ${PURPLE}ℹ️ ${label} 시나리오 적용${NC}"
  fi
  echo ""
}

# 305/306만 NVMe-oF 사전조건 포함
_ceph_block_version_has_nvme() {
  [[ "$1" == "305" || "$1" == "306" ]]
}

# API 솔루션 버전 → 304/305/306 (미감지 시 빈 문자열 · 메뉴 없음)
_ceph_block_detect_version_code() {
  local sv="" code=""
  sv="$(_ceph_fetch_solution_version 2>/dev/null || true)"
  [[ -n "$sv" ]] && code="$(_ceph_block_version_code_from_solution "$sv" 2>/dev/null)"
  printf '%s' "${code:-}"
}

# delete — 305/306 시 Subsystem·NVMe-oF try_step 포함 (API 우선, 없으면 ids NVMe 흔적)
_ceph_block_delete_includes_nvme_steps() {
  local code=""
  code="$(_ceph_block_detect_version_code)"
  if [[ -n "$code" ]]; then
    _ceph_block_version_has_nvme "$code" && return 0
    return 1
  fi
  [[ -n "${BLOCK_NVME_NQN:-}" || -n "${BLOCK_NVME_SERVICE_NAME:-}" || \
     "${BLOCK_NVME_OWNS_SERVICE:-}" == "1" || "${BLOCK_NVME_REUSED:-}" == "1" ]] && return 0
  return 1
}

# 솔루션 버전 문자열 → 304/305/306 코드
_ceph_block_version_code_from_solution() {
  local raw="${1#v}"
  raw="${raw//[[:space:]]/}"
  case "$raw" in
    3.0.4|304|3.0.4.*) echo "304"; return 0 ;;
    3.0.5|305|3.0.5.*) echo "305"; return 0 ;;
    3.0.6|306|3.0.6.*) echo "306"; return 0 ;;
  esac
  return 1
}

_ceph_block_solution_version_display() {
  local sv="${1:-}"
  [[ -z "$sv" ]] && return 0
  [[ "$sv" == v* ]] && { echo "$sv"; return 0; }
  echo "v${sv}"
}

# Version·Replicated Pool 사전조건 블록 출력
_ceph_block_print_create_preflight() {
  local pool="$1" version_label="$2"
  echo "▶ Block 리소스 생성 — ceph_create_block.sh"
  declare -F ui_divider &>/dev/null && ui_divider thick
  echo ""
  echo " 📋 사전조건 확인"
  printf '    • %-18s : %s\n' "Version" "$version_label"
  printf '    • %-18s : %s\n' "Replicated Pool" "$pool"
  echo ""
}

# API 버전 자동 감지 또는 수동 선택 (0=성공 2=취소)
_ceph_block_resolve_create_version() {
  local pool="$1"
  local sv="" ver_disp="" code="" choice=""
  : "${CYAN:=}" "${YELLOW:=}" "${NC:=}"

  CEPH_BLOCK_SOLUTION_VERSION=""

  sv="$(_ceph_fetch_solution_version 2>/dev/null || true)"
  if [[ -n "$sv" ]] && code="$(_ceph_block_version_code_from_solution "$sv" 2>/dev/null)"; then
    CEPH_BLOCK_VERSION="$code"
    CEPH_BLOCK_SOLUTION_VERSION="$sv"
    ver_disp="$(_ceph_block_solution_version_display "$sv")"
    _ceph_block_print_create_preflight "$pool" "$ver_disp"
    _ceph_block_print_scenario_apply "$code"
    return 0
  fi

  _ceph_block_print_create_preflight "$pool" "감지 실패"
  echo ""
  echo -e "${YELLOW} ⚠️ 솔루션 버전을 확인할 수 없습니다.${NC}"
  echo "     수행할 Block 시나리오 버전을 선택하세요."
  echo ""

  while true; do
    declare -F ui_divider &>/dev/null && ui_divider thin
    echo -e "  ${CYAN}[1]${NC} 3.0.4  — RBD Image + Snapshot"
    echo -e "  ${CYAN}[2]${NC} 3.0.5  — NVMe-oF + Subsystem + RBD + Snapshot"
    echo -e "  ${CYAN}[3]${NC} 3.0.6  — NVMe-oF + Subsystem + RBD + Snapshot"
    echo -e "  ${CYAN}[0]${NC} 취소"
    declare -F ui_divider &>/dev/null && ui_divider thin
    read -rp "Select > " choice
    choice="${choice//$'\r'/}"
    choice="${choice//[[:space:]]/}"
    case "$choice" in
      1) CEPH_BLOCK_VERSION="304"; _ceph_block_print_scenario_apply 304; return 0 ;;
      2) CEPH_BLOCK_VERSION="305"; _ceph_block_print_scenario_apply 305; return 0 ;;
      3) CEPH_BLOCK_VERSION="306"; _ceph_block_print_scenario_apply 306; return 0 ;;
      0) return 2 ;;
      *)
        echo "⚠️ 잘못된 입력입니다. 0~3 중에서 선택하세요."
        sleep 1
        ;;
    esac
  done
}

# ids CLUSTER 섹션의 Replicated Pool 이름
_ceph_block_resolve_replicated_pool() {
  local p="${CLUSTER_REPLICATED_POOL_NAME:-}"
  p="${p//[[:space:]]/}"
  [[ "$p" == "null" ]] && p=""
  printf '%s' "$p"
}

# --- 2. cluster/service HTTP·파싱 ---

_ceph_block_curl_get() {
  local path="$1" extra_query="${2:-}" resp="" url

  url="${DOMAIN}${path}?provider=${PROVIDER_ID}"
  [[ -n "$extra_query" ]] && url="${url}&${extra_query}"
  declare -f ceph_http_prepare &>/dev/null && ceph_http_prepare
  cb_step_safe_curl_into resp "" "${CURL_OPTS[@]}" -X GET "$url" || return 1
  printf '%s' "$resp"
}

# cluster/service 응답에서 서비스 배열 추출
_ceph_block_service_items() {
  echo "$1" | "$JQ_CMD" -c '
    if (.data | type) == "array" then .data
    elif (.data.services? | type) == "array" then .data.services
    elif (.data.items? | type) == "array" then .data.items
    elif (.data.list? | type) == "array" then .data.list
    elif (.data.content? | type) == "array" then .data.content
    elif (.data.records? | type) == "array" then .data.records
    else [] end
  ' 2>/dev/null
}

# 토큰 오류·data 없음이면 사용 불가
_ceph_block_service_usable() {
  local resp="$1" dtype rc status
  [[ -n "$resp" ]] || return 1
  rc=$(echo "$resp" | "$JQ_CMD" -r '.returnCode // empty' 2>/dev/null)
  status=$(echo "$resp" | "$JQ_CMD" -r '.status // empty' 2>/dev/null)
  [[ "$rc" == "604" || "$status" == "TOKEN_NOT_VERIFY" ]] && return 1
  dtype=$(echo "$resp" | "$JQ_CMD" -r '.data | type' 2>/dev/null)
  [[ "$dtype" == "null" || -z "$dtype" ]] && return 1
  return 0
}

_ceph_block_service_item_count() {
  local count
  count=$(echo "$(_ceph_block_service_items "$1")" | "$JQ_CMD" 'length' 2>/dev/null)
  echo "${count:-0}"
}

# 항목 있으면 즉시 반환, 없으면 best 후보 갱신
_ceph_block_consider_service_list_resp() {
  local resp="$1" best_var="$2" count

  _ceph_block_service_usable "$resp" || return 1
  count=$(_ceph_block_service_item_count "$resp")
  if [[ "$count" -gt 0 ]]; then
    echo "$resp"
    return 0
  fi
  [[ -z "${!best_var}" ]] && printf -v "$best_var" '%s' "$resp"
  return 1
}

# admin → list → service 순으로 NVMe-oF 서비스 목록 조회
_ceph_block_fetch_service_list() {
  local resp="" api_path best=""
  for api_path in "/cluster/service/admin" "/cluster/service/list" "/cluster/service"; do
    resp=$(_ceph_block_curl_get "$api_path") || resp=""
    if picked=$(_ceph_block_consider_service_list_resp "$resp" best); then
      echo "$picked"
      return 0
    fi
  done
  resp=$(_ceph_block_curl_get "/cluster/service" "serviceType=nvmeof") || resp=""
  if picked=$(_ceph_block_consider_service_list_resp "$resp" best); then
    echo "$picked"
    return 0
  fi
  [[ -n "$best" ]] && echo "$best" && return 0
  return 1
}

# --- 3. NVMe-oF 데이터 ---

# nvmeof 서비스 → TSV (name, serviceId, pool, group, status)
_ceph_block_nvmeof_tsv() {
  echo "$(_ceph_block_service_items "$1")" | "$JQ_CMD" -r '
    [.[]? | select(
        ((.serviceName // .name // .service_name // .id // "" | ascii_downcase) | contains("nvmeof"))
        or ((.serviceSpec.serviceType // .serviceType // "" | ascii_downcase) == "nvmeof")
      )]
    | .[] | [
        (.serviceName // .name // .service_name // .id // ""),
        (.serviceSpec.serviceId // .serviceId // ""),
        (.serviceSpec.pool // .pool // ""),
        (.serviceSpec.group // .group // ""),
        (.status // .serviceStatus // .state // "-")
      ] | @tsv
  ' 2>/dev/null
}

# Subsystem POST용 gwGroup 후보 도출
_ceph_block_nvme_gw_group() {
  local grp="$1" svc_name="$2" svc_id="${3:-}"
  if [[ -n "$grp" && "$grp" != "null" && "$grp" != "-" ]]; then
    echo "$grp"
    return 0
  fi
  if [[ -n "$svc_id" && "$svc_id" == *.* ]]; then
    echo "${svc_id##*.}"
    return 0
  fi
  if [[ "$svc_name" == nvmeof.* ]]; then
    local tail="${svc_name#nvmeof.}"
    [[ "$tail" == *.* ]] && { echo "${tail##*.}"; return 0; }
  fi
  return 1
}

# NVMe-oF 서비스 POST placement JSON
_ceph_block_nvme_placement_json() {
  "$JQ_CMD" -c -n --arg csv "${CEPH_SELECTED_HOSTS:-}" \
    'if $csv == "" then {}
     else ($csv | split(",") | map(select(length > 0))) as $h
     | if ($h | length) > 0 then {count: (($h | length | tostring)), hosts: $h} else {} end
     end'
}

# TSV → nameref 배열 (names, ids, pools, groups, status)
_ceph_block_nvmeof_load_arrays() {
  local service_resp="$1"
  local -n _out_names=$2 _out_ids=$3 _out_pools=$4 _out_groups=$5 _out_status=$6
  local name sid pool grp st

  _out_names=() _out_ids=() _out_pools=() _out_groups=() _out_status=()
  while IFS=$'\t' read -r name sid pool grp st; do
    [[ -z "$name" ]] && continue
    _out_names+=("$name")
    _out_ids+=("$sid")
    _out_pools+=("$pool")
    _out_groups+=("$grp")
    _out_status+=("$st")
  done < <(_ceph_block_nvmeof_tsv "$service_resp")
}

# 메뉴 선택 인덱스 → SELECT_NVME_SVC_* 설정
_ceph_block_apply_nvme_selection() {
  local idx="$1"
  local -n _sel_names=$2 _sel_ids=$3 _sel_pools=$4 _sel_groups=$5
  local name sid pool grp

  name="${_sel_names[$idx]}"
  sid="${_sel_ids[$idx]}"
  pool="${_sel_pools[$idx]}"
  grp="${_sel_groups[$idx]}"
  [[ -z "$grp" && "$name" == nvmeof.* ]] && grp="${name##*.}"
  SELECT_NVME_SVC_NAME="$name"
  SELECT_NVME_SVC_POOL="$pool"
  SELECT_NVME_SVC_GROUP="$grp"
  SELECT_NVME_SVC_GW_GROUP=$(_ceph_block_nvme_gw_group "$grp" "$name" "$sid" || true)
}

_ceph_block_nvmeof_service_count() {
  local service_resp="${1:-}"
  [[ -z "$service_resp" ]] && { echo 0; return 0; }
  echo "$(_ceph_block_nvmeof_tsv "$service_resp" | grep -c . || true)"
}

_ceph_block_nvmeof_display_group() {
  local name="$1" grp="$2"
  [[ -n "$grp" && "$grp" != "-" && "$grp" != "null" ]] || grp="${name##*.}"
  [[ -n "$grp" && "$grp" != "nvmeof" ]] && echo "$grp" || echo "-"
}

# --- 4. NVMe-oF UI ---

_ceph_block_print_nvme_section_header() {
  echo ""
  echo " ${1}"
  declare -F ui_divider &>/dev/null && ui_divider thin
  echo ""
}

_ceph_block_print_nvme_query_header() {
  _ceph_block_print_nvme_section_header "🔎 NVMe-oF 서비스 조회"
}

_ceph_block_print_nvme_create_header() {
  _ceph_block_print_nvme_section_header "🔨 NVMe-oF 서비스 생성"
}

# NVMe-oF 0건 시 신규 생성 안내
_ceph_block_print_nvme_empty_auto_create_notice() {
  echo "   ⚠️ 사용 가능한 NVMe-oF 서비스가 없습니다."
  echo ""
  echo "   ℹ️ NVMe Subsystem 생성에는 NVMe-oF 서비스가 필요합니다."
  echo "      테스트 수행을 위해 신규 NVMe-oF 서비스를 생성합니다."
  echo ""
}

_ceph_block_print_nvme_select_header() {
  echo " ✅ 사용 가능한 NVMe-oF 서비스가 조회되었습니다."
  echo "    NVMe Subsystem 생성에 사용할 서비스를 선택하세요."
  echo ""
}

_ceph_block_print_nvme_reuse_info() {
  echo ""
  echo " ℹ️ 기존 NVMe-oF 서비스를 사용합니다."
  echo ""
}

# --- 5. NVMe-oF 선택·running ---

# RBD Gateway Group 목록과 불일치 시 gwGroup 보정
_ceph_block_apply_gw_group() {
  local rg="$1" current="$2"
  [[ -z "$rg" || "$rg" == "$current" ]] && return 0
  echo ""
  echo "→ gwGroup 보정: ${current} → ${rg} (RBD Gateway Group 기준)"
  BLOCK_NVME_GW_GROUP="$rg"
}

# SELECT_NVME_* → BLOCK_NVME_*·ids ($3=own|reuse|switch)
_ceph_block_commit_nvme_selection() {
  local resp="$1" default_pool="$2" own_mode="$3" header_flag="${4:?ids header flag var}"
  local rg="" nvme_gw_group

  BLOCK_NVME_POOL="${SELECT_NVME_SVC_POOL:-$default_pool}"
  BLOCK_NVME_GROUP="$SELECT_NVME_SVC_GROUP"
  nvme_gw_group="${SELECT_NVME_SVC_GW_GROUP:-$SELECT_NVME_SVC_GROUP}"
  BLOCK_NVME_GW_GROUP="$nvme_gw_group"

  case "$own_mode" in
    own)
      BLOCK_NVME_SERVICE_NAME="$SELECT_NVME_SVC_NAME"
      BLOCK_NVME_OWNS_SERVICE="1"
      BLOCK_NVME_REUSED=""
      ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" "$header_flag" \
        BLOCK_NVME_SERVICE_NAME BLOCK_NVME_POOL BLOCK_NVME_GROUP BLOCK_NVME_GW_GROUP BLOCK_NVME_OWNS_SERVICE
      ;;
    reuse|switch)
      BLOCK_NVME_SERVICE_NAME=""
      BLOCK_NVME_OWNS_SERVICE=""
      BLOCK_NVME_REUSED="1"
      ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" "$header_flag" \
        BLOCK_NVME_POOL BLOCK_NVME_GROUP BLOCK_NVME_GW_GROUP BLOCK_NVME_REUSED
      [[ "$own_mode" == "switch" ]] && ceph_remove_ids_exports "$CEPH_IDS_SECTION_MARKER_BLOCK" \
        BLOCK_NVME_SERVICE_NAME BLOCK_NVME_OWNS_SERVICE 2>/dev/null || true
      ;;
  esac

  rg=$(_ceph_block_resolve_gw_group "$resp" "$SELECT_NVME_SVC_NAME" "$nvme_gw_group" || true)
  _ceph_block_apply_gw_group "$rg" "$nvme_gw_group"
  [[ -n "$rg" ]] && ceph_append_ids_exports_incremental "$CEPH_IDS_SECTION_MARKER_BLOCK" "$header_flag" BLOCK_NVME_GW_GROUP
}

_ceph_block_nvme_menu_reject() {
  echo "⚠️ 잘못된 입력입니다. $1 중에서 선택하세요."
  sleep 1
  [[ -t 1 ]] && printf '\033[2A\r\033[0J'
}

# 대화형 NVMe-oF 선택 ($2=0이면 [n] 신규생성 비허용, 2=취소)
_ceph_block_select_nvme_for_subsystem() {
  local service_resp="${1:-}" allow_create="${2:-1}"
  local count=0 choice idx=0 grp_disp="" name_w=0 invalid_hint=""
  local -a _names=() _ids=() _pools=() _groups=() _unused=()
  local _log_file="${CB_STEP_LOG_FILE:-}" _tee_paused=0

  : "${CYAN:=}" "${NC:=}"

  NVME_SVC_ACTION="create"
  SELECT_NVME_SVC_NAME="" SELECT_NVME_SVC_POOL=""
  SELECT_NVME_SVC_GROUP="" SELECT_NVME_SVC_GW_GROUP=""

  if [[ -n "$service_resp" ]]; then
    _ceph_block_nvmeof_load_arrays "$service_resp" _names _ids _pools _groups _unused
  fi
  count=${#_names[@]}
  if [[ "$count" -gt 0 ]]; then
    for ((idx = 0; idx < count; idx++)); do
      (( ${#_names[idx]} > name_w )) && name_w=${#_names[idx]}
    done
  fi
  if [[ "$allow_create" == "1" ]]; then
    invalid_hint="1~${count}, n, 0"
  else
    invalid_hint="1~${count}, 0"
  fi

  if [[ "${CB_STEP_LOG_TEE_ACTIVE:-}" == "1" && -n "$_log_file" ]]; then
    cb_step_log_restore_stdout
    _tee_paused=1
  fi

  _ceph_block_print_nvme_select_header
  for ((idx = 0; idx < count; idx++)); do
    grp_disp="$(_ceph_block_nvmeof_display_group "${_names[$idx]}" "${_groups[$idx]}")"
    printf "  ${CYAN}[%d]${NC} %-*s | Group: %s\n" "$((idx + 1))" "$name_w" "${_names[$idx]}" "$grp_disp"
  done
  echo ""
  [[ "$allow_create" == "1" ]] && echo -e "  ${CYAN}[n]${NC} NVMe-oF 서비스 신규 생성"
  echo -e "  ${CYAN}[0]${NC} 취소"
  echo ""

  while true; do
    read -rp "Select > " choice
    choice="${choice//$'\r'/}"
    choice="${choice//[[:space:]]/}"
    [[ "$choice" == "０" ]] && choice="0"
    [[ "$choice" == "ｎ" || "$choice" == "Ｎ" ]] && choice="n"
    case "$choice" in
      0)
        NVME_SVC_ACTION="cancel"
        [[ "$_tee_paused" == "1" ]] && ceph_step_log_resume "$_log_file"
        return 2
        ;;
      n|N)
        if [[ "$allow_create" == "1" ]]; then
          NVME_SVC_ACTION="create"
          [[ "$_tee_paused" == "1" ]] && ceph_step_log_resume "$_log_file"
          return 0
        fi
        _ceph_block_nvme_menu_reject "$invalid_hint"
        ;;
      *)
        if [[ "$choice" =~ ^[0-9]+$ && "$choice" -ge 1 && "$choice" -le "$count" ]]; then
          _ceph_block_apply_nvme_selection $((choice - 1)) _names _ids _pools _groups
          NVME_SVC_ACTION="reuse"
          [[ "$_tee_paused" == "1" ]] && ceph_step_log_resume "$_log_file"
          return 0
        fi
        _ceph_block_nvme_menu_reject "$invalid_hint"
        ;;
    esac
  done
}

# reuse 경로 — running 확인 (안정화 대기 없음)
_ceph_block_confirm_nvme_reuse_running() {
  local svc_name="$1" rc=0

  _ceph_block_print_nvme_reuse_info

  export CEPH_SERVICE_POLL_TITLE="Running 상태 확인"
  export CEPH_SERVICE_POLL_TARGET_STATUS="Running"
  unset CEPH_SERVICE_POLL_TARGET_MSG 2>/dev/null || true

  ceph_wait_service_daemons_running "$svc_name" \
    "${CEPH_BLOCK_REUSE_RUNNING_WAIT_MAX:-24}" 0 "NVMe-oF"
  rc=$?

  unset CEPH_SERVICE_POLL_TITLE CEPH_SERVICE_POLL_TARGET_STATUS 2>/dev/null || true
  [[ $rc -eq 0 ]] && echo ""
  return $rc
}

# 신규 생성 경로 — running 확인 후 생성 서비스 자동 선택
_ceph_block_confirm_nvme_create_running() {
  local svc_name="$1" max="${2:-72}" refreshed_resp=""
  local -a _names=() _ids=() _pools=() _groups=() _unused=()
  local i

  NVME_SERVICE_RESP_REFRESHED=""

  export CEPH_SERVICE_POLL_TITLE="Running 상태 확인"
  export CEPH_SERVICE_POLL_TARGET_STATUS="Running"
  unset CEPH_SERVICE_POLL_TARGET_MSG 2>/dev/null || true

  if ! ceph_wait_service_daemons_running "$svc_name" "$max" \
      "${CEPH_BLOCK_NVME_POST_READY_WAIT_SEC:-20}" "NVMe-oF"; then
    unset CEPH_SERVICE_POLL_TITLE CEPH_SERVICE_POLL_TARGET_STATUS 2>/dev/null || true
    return 1
  fi
  unset CEPH_SERVICE_POLL_TITLE CEPH_SERVICE_POLL_TARGET_STATUS 2>/dev/null || true
  echo ""

  refreshed_resp=$(_ceph_block_fetch_service_list 2>/dev/null) || refreshed_resp=""
  NVME_SERVICE_RESP_REFRESHED="$refreshed_resp"

  SELECT_NVME_SVC_NAME="$svc_name"
  SELECT_NVME_SVC_POOL="${BLOCK_NVME_POOL:-}"
  SELECT_NVME_SVC_GROUP="${BLOCK_NVME_GROUP:-}"
  SELECT_NVME_SVC_GW_GROUP="${BLOCK_NVME_GW_GROUP:-}"

  if [[ -n "$refreshed_resp" ]]; then
    _ceph_block_nvmeof_load_arrays "$refreshed_resp" _names _ids _pools _groups _unused
    for ((i = 0; i < ${#_names[@]}; i++)); do
      [[ "${_names[$i]}" == "$svc_name" ]] && {
        _ceph_block_apply_nvme_selection "$i" _names _ids _pools _groups
        break
      }
    done
  fi

  return 0
}

# --- 6. gwGroup (Subsystem POST용) ---

# RBD NVMe gateway group API 목록
_ceph_block_fetch_rbd_gw_groups() {
  local api_path resp
  for api_path in \
    "/rbd/nvme/gateway/group/list" \
    "/rbd/nvme/gateway/list" \
    "/rbd/nvme/gw-group/list"; do
    resp=$(_ceph_block_curl_get "$api_path") || continue
    if echo "$resp" | "$JQ_CMD" -e '.data' >/dev/null 2>&1; then
      echo "$resp" | "$JQ_CMD" -r '
        [.data[]?
          | if type == "string" then .
            else (.group // .gwGroup // .gatewayGroup // .name // .id // empty)
            end
          | select(. != "" and . != null)
        ] | unique | .[]
      ' 2>/dev/null
      return 0
    fi
  done
  return 1
}

# 서비스 메타·RBD gw 목록으로 Subsystem gwGroup 확정
_ceph_block_resolve_gw_group() {
  local service_resp="$1" svc_name="$2" fallback="${3:-}"
  local items item grp sid detail di explicit_gw
  local -a candidates=()
  local c g rbd_list resolved="" seen=""

  items=$(_ceph_block_service_items "$service_resp")
  item=$(echo "$items" | "$JQ_CMD" -c --arg sn "$svc_name" \
    '[.[]? | select((.serviceName // .name // .id // "") == $sn)][0] // empty' 2>/dev/null)
  grp=$(echo "$item" | "$JQ_CMD" -r '.serviceSpec.group // .group // empty' 2>/dev/null)
  sid=$(echo "$item" | "$JQ_CMD" -r '.serviceSpec.serviceId // .serviceId // empty' 2>/dev/null)
  explicit_gw=$(echo "$item" | "$JQ_CMD" -r \
    '.gwGroup // .gatewayGroup // .serviceSpec.gwGroup // empty' 2>/dev/null)

  if [[ -z "$grp" || "$grp" == "null" ]]; then
    detail=$(_ceph_block_curl_get "/cluster/service/${svc_name}")
    if [[ -n "$detail" ]]; then
      di=$(echo "$detail" | "$JQ_CMD" -c '.data // .' 2>/dev/null)
      grp=$(echo "$di" | "$JQ_CMD" -r '.serviceSpec.group // .group // empty' 2>/dev/null)
      [[ -z "$sid" || "$sid" == "null" ]] && \
        sid=$(echo "$di" | "$JQ_CMD" -r '.serviceSpec.serviceId // .serviceId // empty' 2>/dev/null)
      [[ -z "$explicit_gw" || "$explicit_gw" == "null" ]] && explicit_gw=$(echo "$di" | "$JQ_CMD" -r \
        '.gwGroup // .gatewayGroup // .serviceSpec.gwGroup // empty' 2>/dev/null)
    fi
  fi

  [[ -n "$explicit_gw" && "$explicit_gw" != "null" ]] && candidates+=("$explicit_gw")
  if [[ -n "${BLOCK_NVME_POOL:-}" && "${BLOCK_NVME_POOL}" =~ ^([^-]+)-rp- ]]; then
    candidates+=("${BASH_REMATCH[1]}")
  fi
  c=$(_ceph_block_nvme_gw_group "$grp" "$svc_name" "$sid" || true)
  [[ -n "$c" ]] && candidates+=("$c")
  [[ -n "$grp" && "$grp" != "null" ]] && candidates+=("$grp")
  [[ -n "$fallback" ]] && candidates+=("$fallback")

  rbd_list=$(_ceph_block_fetch_rbd_gw_groups 2>/dev/null) || rbd_list=""
  if [[ -n "$rbd_list" ]]; then
    for c in "${candidates[@]}"; do
      [[ -z "$c" ]] && continue
      while IFS= read -r g; do
        [[ "$g" == "$c" ]] && resolved="$c" && break
      done <<< "$rbd_list"
      [[ -n "$resolved" ]] && break
    done
    if [[ -z "$resolved" ]]; then
      while IFS= read -r g; do
        [[ -z "$g" ]] && continue
        if [[ -n "$grp" && "$g" == "$grp" ]]; then resolved="$g"; break; fi
        if [[ -n "$grp" && "$grp" == "$g"* ]]; then resolved="$g"; break; fi
        if [[ -n "$grp" && "$g" == *"$grp"* ]]; then resolved="$g"; break; fi
        if [[ -n "$sid" && "$g" == *"${sid##*.}"* ]]; then resolved="$g"; break; fi
      done <<< "$rbd_list"
    fi
  fi

  if [[ -z "$resolved" ]]; then
    for c in "${candidates[@]}"; do
      [[ -z "$c" ]] && continue
      [[ " $seen " == *" $c "* ]] && continue
      seen+="$c "
      resolved="$c"
      break
    done
  fi
  [[ -n "$resolved" ]] && echo "$resolved"
}

# Block 생성 GET 확인 — ceph_step_poll_create_list_verify + 리소스별 jq 판정 함수
_ceph_block_poll_create_verify() {
  ceph_step_poll_create_list_verify "$@"
}

# --- 7. RBD Snapshot GET 검증 (image/tab · imageSnapshots) ---

# GET tab 응답에서 스냅샷 존재 여부 (0=있음 1=없음 2=조회불가) · 확인 시 CEPH_BLOCK_VERIFIED_SNAPSHOT_NAME 설정
_ceph_block_snapshot_in_image_tab_response() {
  local resp="$1" snap_hint="$2" http="${3:-}" image_prefix="${BLOCK_IMAGE_NAME:-}_"
  local verified=""

  [[ -n "$resp" && "$http" =~ ^2 ]] || return 2

  verified=$(echo "$resp" | "$JQ_CMD" -r --arg req "$snap_hint" --arg pfx "$image_prefix" '
    (.data.imageSnapshots // []) as $snaps
    | ($snaps | map(select(.name == $req)) | .[0].name // empty) as $exact
    | if $exact != "" then $exact
      else ($snaps
        | map(select(.name | startswith($pfx)))
        | sort_by(.createdAt) | reverse | .[0].name // empty)
      end
  ' 2>/dev/null) || verified=""

  if [[ -n "$verified" && "$verified" != "null" ]]; then
    CEPH_BLOCK_VERIFIED_SNAPSHOT_NAME="$verified"
    return 0
  fi
  return 1
}

# pool/image·요청명으로 tab GET 폴링 후 확인된 스냅샷명 반환(CEPH_BLOCK_VERIFIED_SNAPSHOT_NAME)
_ceph_block_verify_snapshot_created() {
  local pool="$1" image="$2" requested_name="$3"
  local tab_url rc=0 _line_min

  [[ -n "$pool" && -n "$image" && -n "$requested_name" ]] || return 1
  tab_url="$DOMAIN/rbd/image/tab/image/${pool}/${image}?provider=$PROVIDER_ID"

  CEPH_BLOCK_VERIFIED_SNAPSHOT_NAME=""
  export CEPH_VERIFY_POLL_MAX="${CEPH_BLOCK_SNAPSHOT_VERIFY_MAX:-${CEPH_CREATE_VERIFY_MAX:-6}}"
  export CEPH_VERIFY_POLL_INTERVAL_SEC="${CEPH_BLOCK_SNAPSHOT_VERIFY_INTERVAL_SEC:-${CEPH_CREATE_VERIFY_INTERVAL_SEC:-5}}"
  _line_min="${CEPH_BLOCK_SNAPSHOT_VERIFY_POLL_LINE_MIN_INTERVAL:-${CEPH_CREATE_VERIFY_POLL_LINE_MIN_INTERVAL:-}}"
  [[ -n "$_line_min" ]] && export CEPH_VERIFY_POLL_LINE_MIN_INTERVAL="$_line_min"

  _ceph_block_poll_create_verify "RBD Snapshot" "$requested_name" "$tab_url" \
    _ceph_block_snapshot_in_image_tab_response
  rc=$?

  unset CEPH_VERIFY_POLL_MAX CEPH_VERIFY_POLL_INTERVAL_SEC CEPH_VERIFY_POLL_LINE_MIN_INTERVAL \
    2>/dev/null || true
  return $rc
}

# --- 8. RBD Image GET 검증 (image/tab 목록) ---

# GET 목록 응답에서 imageName·poolName 일치 (0=있음 1=없음 2=조회불가)
_ceph_block_image_in_list_response() {
  local resp="$1" image="$2" http="${3:-}" pool="${CEPH_BLOCK_VERIFY_IMAGE_POOL:-}"

  [[ -n "$resp" && "$http" =~ ^2 && -n "$pool" && -n "$image" ]] || return 2

  if echo "$resp" | "$JQ_CMD" -e --arg img "$image" --arg pool "$pool" '
    (.data // [] | if type == "array" then . else [] end)
    | any((.imageName // "") == $img and (.poolName // "") == $pool)
  ' >/dev/null 2>&1; then
    return 0
  fi
  return 1
}

# pool·imageName으로 tab 목록 GET 폴링
_ceph_block_verify_image_created() {
  local pool="$1" image="$2" search_enc list_url rc=0 _line_min

  [[ -n "$pool" && -n "$image" ]] || return 1
  search_enc=$(printf '%s' "$image" | "$JQ_CMD" -sRr @uri 2>/dev/null) || search_enc="$image"
  list_url="$DOMAIN/rbd/image/tab/image?offset=0&limit=5&search=${search_enc}&provider=$PROVIDER_ID"

  export CEPH_BLOCK_VERIFY_IMAGE_POOL="$pool"
  export CEPH_VERIFY_POLL_MAX="${CEPH_BLOCK_IMAGE_VERIFY_MAX:-${CEPH_BLOCK_SNAPSHOT_VERIFY_MAX:-${CEPH_CREATE_VERIFY_MAX:-6}}}"
  export CEPH_VERIFY_POLL_INTERVAL_SEC="${CEPH_BLOCK_IMAGE_VERIFY_INTERVAL_SEC:-${CEPH_BLOCK_SNAPSHOT_VERIFY_INTERVAL_SEC:-${CEPH_CREATE_VERIFY_INTERVAL_SEC:-5}}}"
  _line_min="${CEPH_BLOCK_IMAGE_VERIFY_POLL_LINE_MIN_INTERVAL:-${CEPH_BLOCK_SNAPSHOT_VERIFY_POLL_LINE_MIN_INTERVAL:-${CEPH_CREATE_VERIFY_POLL_LINE_MIN_INTERVAL:-}}}"
  [[ -n "$_line_min" ]] && export CEPH_VERIFY_POLL_LINE_MIN_INTERVAL="$_line_min"

  _ceph_block_poll_create_verify "RBD Image" "$image" "$list_url" \
    _ceph_block_image_in_list_response
  rc=$?

  unset CEPH_BLOCK_VERIFY_IMAGE_POOL CEPH_VERIFY_POLL_MAX CEPH_VERIFY_POLL_INTERVAL_SEC \
    CEPH_VERIFY_POLL_LINE_MIN_INTERVAL 2>/dev/null || true
  return $rc
}

# --- 9. NVMe Subsystem GET 검증 (GET /rbd/nvme/subsystem?gatewayGroup=) ---

# gatewayGroup 기준 subsystem 목록 GET URL (확정 API 우선, /list는 fallback)
_ceph_block_subsystem_list_url() {
  local gw="$1" api_path extra resp gw_enc url
  [[ -n "$gw" ]] || return 1
  gw_enc=$(printf '%s' "$gw" | "$JQ_CMD" -sRr @uri 2>/dev/null) || gw_enc="$gw"
  for api_path in "/rbd/nvme/subsystem" "/rbd/nvme/subsystem/list"; do
    extra="gatewayGroup=${gw_enc}"
    resp=$(_ceph_block_curl_get "$api_path" "$extra") || continue
    if echo "$resp" | "$JQ_CMD" -e '(.data | type) == "array"' >/dev/null 2>&1; then
      url="${DOMAIN}${api_path}?provider=${PROVIDER_ID}&${extra}"
      echo "$url"
      return 0
    fi
  done
  echo "${DOMAIN}/rbd/nvme/subsystem?provider=${PROVIDER_ID}&gatewayGroup=${gw_enc}"
  return 0
}

# GET 목록 응답에서 NQN 일치 (0=있음 1=없음 2=조회불가)
_ceph_block_nvme_subsystem_in_list_response() {
  local resp="$1" nqn="$2" http="${3:-}"

  [[ -n "$resp" && "$http" =~ ^2 && -n "$nqn" ]] || return 2

  if echo "$resp" | "$JQ_CMD" -e --arg nqn "$nqn" '
    (.data // [] | if type == "array" then . else [] end)
    | any((.nqn // .subsystemNqn // .subsystem_nqn // .name // "") == $nqn)
  ' >/dev/null 2>&1; then
    return 0
  fi
  return 1
}
