#!/bin/bash
# GET …/infra/provider 로 공급자 목록 조회 후 선택 → PROVIDER_ID (source 후 select_contrabass_provider)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_select_http.inc.sh"

# 공급자 목록 표시·선택, PROVIDER_ID·PROVIDER_NAME export (선행: cb_common → JQ_CMD·env)
select_contrabass_provider() {
  local provider_url="${DOMAIN%/}/infra/provider"

  local provider_list_resp
  if declare -f contrabass_use_bearer_auth &>/dev/null && contrabass_use_bearer_auth; then
    provider_list_resp=$(curl -ks -w "\n%{http_code}" -X GET "$provider_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -H "X-Project-Id: ${PROJECT_ID:-}" 2>&1)
  else
    provider_list_resp=$(curl -ks -w "\n%{http_code}" -X GET "$provider_url" \
      -H "Content-Type: application/json" \
      -H "Cookie: ${AUTH_COOKIE:-}" \
      -H "X-Project-Id: ${PROJECT_ID:-}" 2>&1)
  fi

  _cb_select_check_api_response provider_list_resp "$JQ_CMD"
  local _api_rc=$?
  if [[ $_api_rc -ne 0 ]]; then
    return $_api_rc
  fi

  # JSON: .data 배열·루트 배열·단일 객체·.data[idx] 등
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
    local single_id single_name
    single_id=$(echo "$provider_list_resp" | $JQ_CMD -r '.id // .providerId // .uuid // .data.id // .data.providerId // empty' 2>/dev/null)
    single_name=$(echo "$provider_list_resp" | $JQ_CMD -r '.name // .providerName // .title // .data.name // .data.providerName // empty' 2>/dev/null)
    if [[ -n "$single_id" ]]; then
      provider_ids+=("$single_id")
      provider_names+=("${single_name:-$single_id}")
    fi
  else
    for ((i=0; i<count; i++)); do
      local provider_id provider_name
      provider_id=$(echo "$json_data" | $JQ_CMD -r ".[$i] | .id // .providerId // .uuid // empty" 2>/dev/null)
      provider_name=$(echo "$json_data" | $JQ_CMD -r ".[$i] | .name // .providerName // .title // empty" 2>/dev/null)
      if [[ -n "$provider_id" && "$provider_id" != "null" ]]; then
        provider_ids+=("$provider_id")
        provider_names+=("${provider_name:-$provider_id}")
      fi
    done
    if [[ ${#provider_ids[@]} -eq 0 ]]; then
      local idx=0
      while true; do
        local pid pname
        pid=$(echo "$provider_list_resp" | $JQ_CMD -r ".data[$idx] | .id // .providerId // .uuid // empty" 2>/dev/null)
        [[ -z "$pid" || "$pid" == "null" ]] && break
        pname=$(echo "$provider_list_resp" | $JQ_CMD -r ".data[$idx] | .name // .providerName // .title // empty" 2>/dev/null)
        provider_ids+=("$pid")
        provider_names+=("${pname:-$pid}")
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
    echo "   Contrabass에서 공급자를 등록·연결한 뒤, 환경 설정 메뉴 [2] 테스트 환경 설정을 다시 시도하세요."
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
        read -rp "✏️  PROVIDER_ID (b: 취소) > " manual_provider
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
          echo "❌ PROVIDER_ID 형식이 올바르지 않습니다."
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
    export PROVIDER_ID="$selected_provider"
    export PROVIDER_NAME="${selected_name:-}"
    return 0
  fi
  return 1
}
