#!/bin/bash
# GET …/provider 조회·선택 → CEPH_PROVIDER_ID (source 후 select_ceph_provider)
# return: 0=성공, 1=실패, 2=취소·허브, 3=API·HTTP 오류→환경 설정

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/../../contrabass/menu/cb_select_http.inc.sh"

# 공급자 목록 표시·선택, CEPH_PROVIDER_ID·CEPH_PROVIDER_NAME export (선행: cb_common → JQ_CMD·env)
select_ceph_provider() {
  if [[ -z "${CEPH_DOMAIN:-}" ]]; then
    echo ""
    echo "❌ CEPH_DOMAIN이 설정되어 있지 않습니다."
    echo "   [1] 연결/인증 설정에서 DOMAIN을 입력하면 CEPH_DOMAIN이 자동 저장됩니다."
    echo ""
    read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
    return 3
  fi

  local provider_url="${CEPH_DOMAIN%/}/provider"

  local provider_list_resp
  # Ceph API는 X-User-Id 헤더가 없으면 401 CMM-401-001(RBAC role information is invalid)
  local -a _user_hdr=()
  [[ -n "${USER_ID:-}" ]] && _user_hdr=(-H "X-User-Id: $USER_ID")
  if declare -f contrabass_use_bearer_auth &>/dev/null && contrabass_use_bearer_auth; then
    provider_list_resp=$(curl -ks -w "\n%{http_code}" -X GET "$provider_url" \
      -H "Content-Type: application/json" "${_user_hdr[@]}" \
      -H "Authorization: Bearer $ACCESS_TOKEN" 2>&1)
  else
    provider_list_resp=$(curl -ks -w "\n%{http_code}" -X GET "$provider_url" \
      -H "Content-Type: application/json" "${_user_hdr[@]}" \
      -H "Cookie: ${AUTH_COOKIE:-}" 2>&1)
  fi

  _cb_select_check_api_response provider_list_resp "$JQ_CMD"
  local _api_rc=$?
  if [[ $_api_rc -ne 0 ]]; then
    return $_api_rc
  fi

  # JSON: .data 배열·루트 배열·단일 객체·.data[idx] 등 (Ceph: providerId·clusterName·deletedAt)
  local -a provider_ids=()
  local -a provider_names=()
  local json_data
  json_data="$provider_list_resp"

  if echo "$json_data" | $JQ_CMD -e '.data' >/dev/null 2>&1; then
    json_data=$(echo "$json_data" | $JQ_CMD -c '.data')
  fi

  local count
  count=$(echo "$json_data" | $JQ_CMD 'length' 2>/dev/null || echo "0")
  if [[ -z "$count" || "$count" == "0" || "$count" == "null" ]]; then
    local single_id single_name single_deleted
    single_id=$(echo "$provider_list_resp" | $JQ_CMD -r '.providerId // .uuid // .id // .data.providerId // .data.uuid // empty' 2>/dev/null)
    single_name=$(echo "$provider_list_resp" | $JQ_CMD -r '.clusterName // .name // .data.clusterName // .data.name // empty' 2>/dev/null)
    single_deleted=$(echo "$provider_list_resp" | $JQ_CMD -r '.deletedAt // .data.deletedAt // null' 2>/dev/null)
    if [[ -n "$single_id" && "$single_id" != "null" && ( "$single_deleted" == "null" || -z "$single_deleted" ) ]]; then
      provider_ids+=("$single_id")
      provider_names+=("${single_name:-$single_id}")
    fi
  else
    local i
    for ((i=0; i<count; i++)); do
      local provider_id provider_name deleted_at
      provider_id=$(echo "$json_data" | $JQ_CMD -r ".[$i] | .providerId // .uuid // .id // empty" 2>/dev/null)
      provider_name=$(echo "$json_data" | $JQ_CMD -r ".[$i] | .clusterName // .name // empty" 2>/dev/null)
      deleted_at=$(echo "$json_data" | $JQ_CMD -r ".[$i] | .deletedAt // null" 2>/dev/null)
      if [[ -n "$provider_id" && "$provider_id" != "null" && ( "$deleted_at" == "null" || -z "$deleted_at" ) ]]; then
        provider_ids+=("$provider_id")
        provider_names+=("${provider_name:-$provider_id}")
      fi
    done
    if [[ ${#provider_ids[@]} -eq 0 ]]; then
      local idx=0
      while true; do
        local pid pname pdeleted
        pid=$(echo "$provider_list_resp" | $JQ_CMD -r ".data[$idx] | .providerId // .uuid // .id // empty" 2>/dev/null)
        [[ -z "$pid" || "$pid" == "null" ]] && break
        pname=$(echo "$provider_list_resp" | $JQ_CMD -r ".data[$idx] | .clusterName // .name // empty" 2>/dev/null)
        pdeleted=$(echo "$provider_list_resp" | $JQ_CMD -r ".data[$idx] | .deletedAt // null" 2>/dev/null)
        if [[ "$pdeleted" == "null" || -z "$pdeleted" ]]; then
          provider_ids+=("$pid")
          provider_names+=("${pname:-$pid}")
        fi
        ((idx++))
      done
    fi
  fi

  local provider_count=${#provider_ids[@]}
  if [[ $provider_count -eq 0 ]]; then
    : "${YELLOW:=}" "${NC:=}"
    echo ""
    echo "⚠️ 조회된 공급자가 없습니다."
    echo ""
    echo -e "   ${YELLOW}현재 테스트 환경에 연결된 공급자가 없습니다.${NC}"
    echo "   Ceph에서 공급자를 등록·연결한 뒤, 환경 설정 메뉴 [2] 테스트 환경 설정을 다시 시도하세요."
    echo ""
    echo "📄 API 응답 일부:"
    echo "$provider_list_resp" | $JQ_CMD '.' 2>/dev/null | head -12 || echo "$provider_list_resp" | head -8
    echo ""
    read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
    return 2
  fi

  echo "🔎 선택 가능한 공급자 목록"
  echo ""

  local max_nw=0
  local _i
  for ((_i=0; _i<provider_count; _i++)); do
    [[ ${#provider_names[$_i]} -gt $max_nw ]] && max_nw=${#provider_names[$_i]}
  done

  for ((i=0; i<provider_count; i++)); do
    printf "  ${CYAN}[%d]${NC} %-*s  (%s)\n" "$((i+1))" "$max_nw" "${provider_names[$i]}" "${provider_ids[$i]}"
  done
  echo ""
  printf "  ${CYAN}[m]${NC} ID 직접 입력\n"
  printf "  ${CYAN}[b]${NC} 이전 메뉴로 돌아가기\n"
  echo ""

  local selected_provider selected_name
  while true; do
    read -rp "Select (1-${provider_count} / m / b) > " provider_choice

    if [[ "$provider_choice" == "b" || "$provider_choice" == "B" ]]; then
      return 2
    fi
    if [[ "$provider_choice" == "m" || "$provider_choice" == "M" ]]; then
      while true; do
        read -rp "✏️  CEPH_PROVIDER_ID (b: 취소) > " manual_provider
        case "$manual_provider" in
          b|B)
            printf '\033[2A\033[J'
            continue 2
            ;;
        esac
        if [[ -z "$manual_provider" ]]; then
          echo "❌ 입력이 비어 있습니다."
          sleep 0.9
          printf '\033[3A\033[J'
          continue 2
        fi
        if ! is_valid_contrabass_resource_id "$manual_provider"; then
          echo "❌ CEPH_PROVIDER_ID 형식이 올바르지 않습니다."
          echo "   UUID 형식으로 입력하세요. (예: c135efc5-9ec4-44ad-9a8f-aa659e9c371e)"
          sleep 1.5
          printf '\033[3A\033[J'
          continue
        fi
        selected_provider="$manual_provider"
        selected_name="$manual_provider"
        break 2
      done
    elif [[ "$provider_choice" =~ ^[0-9]+$ ]] && [[ "$provider_choice" -ge 1 && "$provider_choice" -le "$provider_count" ]]; then
      local idx=$((provider_choice-1))
      selected_provider="${provider_ids[$idx]}"
      selected_name="${provider_names[$idx]}"
      break
    else
      echo "❌ 잘못된 입력입니다. 1-${provider_count}, m, b 중 하나를 입력하세요."
      sleep 0.9
      printf '\033[2A\033[J'
    fi
  done

  if [[ -n "$selected_provider" ]]; then
    export CEPH_PROVIDER_ID="$selected_provider"
    export CEPH_PROVIDER_NAME="${selected_name:-}"
    return 0
  fi
  return 1
}
