#!/bin/bash
# GET …/monitoring/hosts (실패 시 …/cluster/host) 조회·선택 → CEPH_SELECTED_HOSTS
# return: 0=성공, 1=실패, 2=취소·허브(목록 없음), 3=API·HTTP 오류→환경 설정, 4=이전 단계(공급자)
# 선행: cb_common (build_curl_opts·http_append_cmp_session_headers)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/../contrabass/menu/cb_select_http.inc.sh"

_ceph_select_hostnames_from_json() {
  echo "$1" | $JQ_CMD -r '
    (.data // [])[]
    | .hostname // .hostName // .host // .name // empty
    | select(. != "" and . != null)
  ' 2>/dev/null
}

select_ceph_hosts() {
  if [[ -z "${CEPH_DOMAIN:-}" ]]; then
    echo ""
    echo "❌ CEPH_DOMAIN이 설정되어 있지 않습니다."
    echo "   [1] 연결/인증 설정에서 DOMAIN을 입력하면 CEPH_DOMAIN이 자동 저장됩니다."
    echo ""
    read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
    return 3
  fi
  if [[ -z "${CEPH_PROVIDER_ID:-}" ]]; then
    echo ""
    echo "❌ CEPH_PROVIDER_ID가 설정되어 있지 않습니다."
    echo "   공급자 선택을 먼저 완료해 주세요."
    echo ""
    read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
    return 3
  fi

  export PROVIDER_ID="${CEPH_PROVIDER_ID}"
  build_curl_opts
  declare -f http_append_cmp_session_headers &>/dev/null && http_append_cmp_session_headers

  local base="${CEPH_DOMAIN%/}" resp http_code body hn
  local -a hostnames=()

  resp=$(curl "${CURL_OPTS[@]}" -w "\n%{http_code}" -X GET \
    "${base}/monitoring/hosts?offset=0&limit=200&provider=${CEPH_PROVIDER_ID}" 2>&1)
  http_code=$(echo "$resp" | tail -n1)
  body=$(echo "$resp" | sed '$d')
  if [[ "$http_code" == "200" || "$http_code" == "201" ]]; then
    while IFS= read -r hn; do
      [[ -n "$hn" ]] && hostnames+=("$hn")
    done < <(_ceph_select_hostnames_from_json "$body")
  fi

  if [[ ${#hostnames[@]} -eq 0 ]]; then
    resp=$(curl "${CURL_OPTS[@]}" -w "\n%{http_code}" -X GET \
      "${base}/cluster/host?provider=${CEPH_PROVIDER_ID}" 2>&1)
    _cb_select_check_api_response resp "$JQ_CMD" || return $?
    while IFS= read -r hn; do
      [[ -n "$hn" ]] && hostnames+=("$hn")
    done < <(_ceph_select_hostnames_from_json "$resp")
  fi

  if [[ ${#hostnames[@]} -eq 0 ]]; then
    : "${YELLOW:=}" "${NC:=}"
    echo ""
    echo "⚠️ 조회된 호스트가 없습니다."
    echo ""
    echo -e "   ${YELLOW}선택한 공급자에 등록된 클러스터 호스트가 없습니다.${NC}"
    echo "   Ceph에서 호스트를 등록한 뒤, 환경 설정 메뉴 [2] 테스트 환경 설정을 다시 시도하세요."
    echo ""
    read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
    return 2
  fi

  echo "🔎 선택 가능한 호스트 목록"
  echo ""
  echo "   ℹ️  여러 호스트는 쉼표 또는 공백으로 입력 (예: 1,3 또는 1 3)"
  echo ""

  local host_list_count=${#hostnames[@]} max_nw=0 _i i
  for ((_i=0; _i<host_list_count; _i++)); do
    [[ ${#hostnames[$_i]} -gt $max_nw ]] && max_nw=${#hostnames[$_i]}
  done
  for ((i=0; i<host_list_count; i++)); do
    printf "  ${CYAN}[%d]${NC} %-*s\n" "$((i+1))" "$max_nw" "${hostnames[$i]}"
  done
  echo ""
  printf "  ${CYAN}[a]${NC} 자동 배치 (호스트 미지정)\n"
  printf "  ${CYAN}[b]${NC} 공급자 선택으로 돌아가기\n"
  printf "  ${CYAN}[0]${NC} 환경 설정 메뉴로 돌아가기\n"
  echo ""

  local host_choice
  while true; do
    read -rp "Select (1-${host_list_count} / a / b / 0) > " host_choice
    host_choice="${host_choice//$'\r'/}"
    host_choice="${host_choice#"${host_choice%%[![:space:]]*}"}"
    host_choice="${host_choice%"${host_choice##*[![:space:]]}"}"

    if [[ "$host_choice" == "0" || "$host_choice" == "０" ]]; then
      return 2
    fi
    if [[ "$host_choice" == "b" || "$host_choice" == "B" ]]; then
      return 4
    fi
    if [[ "$host_choice" == "a" || "$host_choice" == "A" ]]; then
      export CEPH_SELECTED_HOSTS=""
      return 0
    fi

    local -a picks=() _token _idx _sel _normalized
    _normalized="${host_choice//,/ }"
    for _token in $_normalized; do
      [[ -z "$_token" ]] && continue
      if [[ "$_token" =~ ^[0-9]+$ ]] && [[ "$_token" -ge 1 && "$_token" -le "$host_list_count" ]]; then
        _idx=$((_token - 1))
        _sel="${hostnames[$_idx]}"
        local _dup=0 _p
        for _p in "${picks[@]}"; do [[ "$_p" == "$_sel" ]] && _dup=1 && break; done
        [[ $_dup -eq 0 ]] && picks+=("$_sel")
      else
        picks=()
        break
      fi
    done

    if [[ ${#picks[@]} -eq 0 ]]; then
      echo "❌ 잘못된 입력입니다. 1-${host_list_count}, a, b, 0 중 하나를 입력하세요."
      sleep 0.9
      printf '\033[2A\033[J'
      continue
    fi

    local _csv="" _h
    for _h in "${picks[@]}"; do
      [[ -n "$_csv" ]] && _csv+=","
      _csv+="$_h"
    done
    export CEPH_SELECTED_HOSTS="$_csv"
    return 0
  done
}
