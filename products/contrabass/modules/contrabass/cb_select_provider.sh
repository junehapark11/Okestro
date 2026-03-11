#!/bin/bash
# Contrabass 3.0.4 - 공급자(Provider) 목록 조회 및 선택
# API: GET $DOMAIN/infra/provider (콘솔 경로 /v1/contrabass/admin/infra/provider 와 동일)
# 사용: source cb_select_provider.sh 후 select_contrabass_provider 호출

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_ROOT="${PROJECT_ROOT:-$(dirname "$(dirname "$SCRIPT_DIR")")}"
ENV_FILE="$_ROOT/config/env/env.sh"

# JQ 설정
get_jq_cmd() {
  if [[ -n "${JQ_CMD:-}" ]]; then
    echo "$JQ_CMD"
    return
  fi
  if command -v jq >/dev/null 2>&1; then
    echo "jq"
    return
  fi
  if [[ -f "$_ROOT/jq" ]]; then
    echo "$_ROOT/jq"
    return
  fi
  echo "jq"
}

# =============================================================================
# Contrabass 공급자 목록 조회 및 선택
# - GET $DOMAIN/infra/provider 호출 후 목록 표시, 선택 시 PROVIDER_ID export
# =============================================================================
select_contrabass_provider() {
  local JQ_CMD
  JQ_CMD=$(get_jq_cmd)
  if [[ -f "$_ROOT/jq" ]]; then
    chmod +x "$_ROOT/jq" 2>/dev/null
  fi

  if [[ ! -f "$ENV_FILE" ]]; then
    echo "❌ env.sh 파일이 없습니다: $ENV_FILE"
    return 1
  fi
  source "$ENV_FILE"

  if [[ -z "$DOMAIN" ]]; then
    echo "❌ DOMAIN이 설정되지 않았습니다. config/env/env.sh를 확인하세요."
    return 1
  fi
  if [[ -z "$ACCESS_TOKEN" && -z "$COOKIE_HEADER" ]]; then
    echo "❌ ACCESS_TOKEN 또는 COOKIE_HEADER가 필요합니다."
    return 1
  fi

  local provider_url="${DOMAIN%/}/infra/provider"
  echo ""
  echo "[INFO] Contrabass 공급자 목록 조회 중..."
  echo "   API: GET $provider_url"

  local provider_list_resp
  if [[ -n "$ACCESS_TOKEN" ]]; then
    provider_list_resp=$(curl -ks -X GET "$provider_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -H "X-Project-Id: ${PROJECT_ID:-}" 2>&1)
  else
    provider_list_resp=$(curl -ks -X GET "$provider_url" \
      -H "Content-Type: application/json" \
      -H "Cookie: $COOKIE_HEADER" \
      -H "X-Project-Id: ${PROJECT_ID:-}" 2>&1)
  fi

  if echo "$provider_list_resp" | grep -q "curl:"; then
    echo "❌ API 호출 실패"
    echo "   에러: $provider_list_resp"
    return 1
  fi

  # 응답 구조: .data[] 또는 루트 배열 등 다양할 수 있음
  local -a provider_ids=()
  local -a provider_names=()
  local json_data
  json_data="$provider_list_resp"

  # .data 배열 우선 시도
  if echo "$json_data" | $JQ_CMD -e '.data' >/dev/null 2>&1; then
    json_data=$(echo "$json_data" | $JQ_CMD -c '.data')
  fi

  local count
  count=$(echo "$json_data" | $JQ_CMD 'length' 2>/dev/null || echo "0")
  if [[ -z "$count" || "$count" == "0" || "$count" == "null" ]]; then
    # 단일 객체일 수 있음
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
    # 위에서 못 채웠으면 .data[$idx] 형태로 직접 순회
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
    echo "[WARN] 조회된 공급자가 없습니다."
    echo ""
    echo "   응답 미리보기:"
    echo "$provider_list_resp" | $JQ_CMD '.' 2>/dev/null | head -30 || echo "$provider_list_resp" | head -20
    echo ""
    read -rp "Provider ID를 직접 입력하세요 (비우면 취소): " manual_provider
    if [[ -n "$manual_provider" ]]; then
      export PROVIDER_ID="$manual_provider"
      echo "[OK] 선택된 공급자: $PROVIDER_ID"
      return 0
    fi
    return 1
  fi

  echo ""
  echo "┌────────────────────────────────────────────────────────────┐"
  echo "│ 사용 가능한 Contrabass 공급자 목록                          │"
  echo "└────────────────────────────────────────────────────────────┘"
  echo ""

  for ((i=0; i<provider_count; i++)); do
    printf " %2d) %s  (%s)\n" "$((i+1))" "${provider_names[$i]}" "${provider_ids[$i]}"
  done
  echo ""
  printf "  0) 수동 입력\n"
  printf "  b) 이전항목으로 돌아가기\n"
  echo ""

  local selected_provider selected_name
  while true; do
    read -rp "공급자 선택 (1-$provider_count / 0=수동입력 / b=이전메뉴): " provider_choice

    if [[ "$provider_choice" == "b" || "$provider_choice" == "B" ]]; then
      return 2
    fi
    if [[ "$provider_choice" == "0" ]]; then
      read -rp "Provider ID를 직접 입력하세요: " manual_provider
      if [[ -n "$manual_provider" ]]; then
        selected_provider="$manual_provider"
        selected_name="$manual_provider"
        break
      else
        echo "❌ 입력이 비어있습니다."
        continue
      fi
    elif [[ "$provider_choice" =~ ^[0-9]+$ ]] && [[ "$provider_choice" -ge 1 && "$provider_choice" -le "$provider_count" ]]; then
      local idx=$((provider_choice-1))
      selected_provider="${provider_ids[$idx]}"
      selected_name="${provider_names[$idx]}"
      break
    else
      echo "❌ 잘못된 입력입니다. 1-$provider_count, 0, b 중 하나를 입력하세요."
    fi
  done

  if [[ -n "$selected_provider" ]]; then
    export PROVIDER_ID="$selected_provider"
    export PROVIDER_NAME="${selected_name:-}"
    echo "[OK] 선택된 공급자: ${selected_name} ($PROVIDER_ID)"
    return 0
  fi
  return 1
}
