#!/bin/bash
# GET …/provider/projects 로 트리 조회 후 선택 공급자의 children 에서 PROJECT_ID 선택 (PROVIDER_ID 선행, source 후 select_contrabass_project)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_ROOT="${CB_ROOT:-${PROJECT_ROOT:-$(dirname "$(dirname "$(dirname "$SCRIPT_DIR")")")}}"
ENV_FILE="$_ROOT/config/env.sh"

# jq 실행 파일 경로를 stdout에 출력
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

# 프로젝트 목록 표시·선택, PROJECT_ID export (X-Project-Id 불필요)
select_contrabass_project() {
  local JQ_CMD
  JQ_CMD=$(get_jq_cmd)

  if [[ ! -f "$ENV_FILE" ]]; then
    echo "❌ env.sh 파일을 찾을 수 없습니다: $ENV_FILE"
    return 1
  fi
  # env.sh가 빈 PROVIDER_ID를 넣을 수 있어 source 전 값 보존
  local _saved_provider="${PROVIDER_ID:-}"
  local _saved_provider_name="${PROVIDER_NAME:-}"
  source "$ENV_FILE"
  [[ -n "$_saved_provider" ]] && export PROVIDER_ID="$_saved_provider"
  [[ -n "$_saved_provider_name" ]] && export PROVIDER_NAME="$_saved_provider_name"

  if [[ -z "$DOMAIN" ]]; then
    echo "❌ DOMAIN이 설정되어 있지 않습니다. config/env.sh를 확인하세요."
    return 1
  fi
  if [[ -z "$PROVIDER_ID" ]]; then
    echo "❌ 공급자를 먼저 선택해주세요. (PROVIDER_ID 없음)"
    return 1
  fi
  if [[ -z "${ACCESS_TOKEN:-}" && -z "${AUTH_COOKIE:-}" ]]; then
    echo "❌ ACCESS_TOKEN 또는 AUTH_COOKIE가 필요합니다."
    return 1
  fi

  local projects_url="${DOMAIN%/}/provider/projects?page=0&size=2000"
  _cb_print_selected_resources_summary project

  local curl_headers=(
    -H "User-Agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    -H "Accept: application/json, text/plain, */*"
    -H "Content-Type: application/json"
    -H "X-Provider-Id: $PROVIDER_ID"
  )
  [[ -n "${PROVIDER_NAME:-}" ]] && curl_headers+=(-H "X-Provider-Name: $PROVIDER_NAME")
  if declare -f contrabass_use_bearer_auth &>/dev/null && contrabass_use_bearer_auth; then
    curl_headers+=(-H "Authorization: Bearer $ACCESS_TOKEN")
  elif [[ -n "${AUTH_COOKIE:-}" ]]; then
    curl_headers+=(-H "Cookie: ${AUTH_COOKIE:-}")
  fi

  local projects_resp
  projects_resp=$(curl -ks -w "\n%{http_code}" -X GET "$projects_url" "${curl_headers[@]}" 2>&1)

  if echo "$projects_resp" | grep -q "curl:"; then
    echo "❌ API 호출에 실패했습니다."
    local _cerr="$projects_resp"
    [[ ${#_cerr} -gt 400 ]] && _cerr="${_cerr:0:400}..."
    echo "   ${_cerr}"
    return 1
  fi

  local http_code
  http_code=$(echo "$projects_resp" | tail -n1)
  projects_resp=$(echo "$projects_resp" | sed '$d')
  if [[ "$http_code" != "200" && "$http_code" != "201" ]]; then
    if [[ "$http_code" == "401" || "$http_code" == "403" ]]; then
      : "${YELLOW:=}" "${NC:=}"
      echo ""
      echo "❌ 인증에 실패했습니다. (HTTP $http_code)"
      echo ""
      if declare -f contrabass_cookie_auth_active &>/dev/null && contrabass_cookie_auth_active; then
        echo -e "   ${YELLOW}AUTH_COOKIE가 만료되었거나 유효하지 않을 수 있습니다.${NC}"
        echo "   환경 설정 메뉴 [1] 연결/인증 설정에서 DOMAIN·USER_ID·AUTH_COOKIE를 다시 확인하세요."
      else
        echo -e "   ${YELLOW}ACCESS_TOKEN이 만료되었거나 유효하지 않을 수 있습니다.${NC}"
        echo "   환경 설정 메뉴 [1] 연결/인증 설정에서 인증 정보를 다시 확인하세요."
      fi
      echo ""
      read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
      return 3
    fi
    echo "❌ API 응답 오류 (HTTP $http_code)"
    echo "   참고용 응답 일부:"
    echo "$projects_resp" | $JQ_CMD '.' 2>/dev/null | head -12 || echo "$projects_resp" | head -8
    return 1
  fi

  # data[0].providers[] 에서 id==PROVIDER_ID 인 항목의 children[] 추출
  local -a project_ids=()
  local -a project_names=()
  local children_json
  children_json=$(echo "$projects_resp" | $JQ_CMD -c --arg pid "$PROVIDER_ID" '[.data[0].providers[]? | select(.id == $pid)][0] | .children // empty' 2>/dev/null)

  if [[ -n "$children_json" && "$children_json" != "null" ]]; then
    local count
    count=$(echo "$children_json" | $JQ_CMD 'length' 2>/dev/null || echo "0")
    for ((i=0; i<count; i++)); do
      local pid pname
      pid=$(echo "$children_json" | $JQ_CMD -r ".[$i] | .id // empty" 2>/dev/null)
      pname=$(echo "$children_json" | $JQ_CMD -r ".[$i] | .name // empty" 2>/dev/null)
      if [[ -n "$pid" && "$pid" != "null" ]]; then
        project_ids+=("$pid")
        project_names+=("${pname:-$pid}")
      fi
    done
  fi

  local project_count=${#project_ids[@]}
  if [[ $project_count -eq 0 ]]; then
    : "${YELLOW:=}" "${NC:=}"
    local _prov_label="${PROVIDER_NAME:-}"
    [[ -n "$_prov_label" && "$_prov_label" != "${PROVIDER_ID:-}" ]] && _prov_label="${_prov_label} (${PROVIDER_ID})"
    [[ -z "$_prov_label" ]] && _prov_label="${PROVIDER_ID:-(not set)}"
    echo ""
    echo "⚠️ 조회된 프로젝트가 없습니다."
    echo ""
    echo -e "   ${YELLOW}선택한 공급자(${_prov_label})에 연결된 프로젝트가 없습니다.${NC}"
    echo "   해당 공급자에 프로젝트를 생성하거나, 프로젝트가 있는 공급자를 선택하세요."
    echo ""
    echo "📄 API 응답 일부:"
    echo "$projects_resp" | $JQ_CMD '.' 2>/dev/null | head -12 || echo "$projects_resp" | head -8
    echo ""
    read -rp "Enter를 누르면 공급자 선택으로 돌아갑니다... " _
    return 2
  fi

  echo "🔎 선택 가능한 프로젝트 목록"
  echo ""

  local max_nw=0
  local _i
  for ((_i=0; _i<project_count; _i++)); do
    [[ ${#project_names[$_i]} -gt $max_nw ]] && max_nw=${#project_names[$_i]}
  done

  for ((i=0; i<project_count; i++)); do
    printf "  ${CYAN}[%d]${NC} %-*s  (%s)\n" "$((i+1))" "$max_nw" "${project_names[$i]}" "${project_ids[$i]}"
  done
  echo ""
  printf "  ${CYAN}[m]${NC} 수동 입력\n"
  printf "  ${CYAN}[b]${NC} 공급자 선택으로 돌아가기\n"
  echo ""

  local selected_id selected_name
  while true; do
    read -rp "Select (1-${project_count} / m / b) > " project_choice

    if [[ "$project_choice" == "b" || "$project_choice" == "B" ]]; then
      return 2
    fi
    if [[ "$project_choice" == "m" || "$project_choice" == "M" ]]; then
      while true; do
        read -rp "✏️  PROJECT_ID (b: 취소) > " manual_project
        case "$manual_project" in
          b|B)
            printf '\033[2A\033[J'
            continue 2
            ;;
        esac
        if [[ -z "$manual_project" ]]; then
          echo "❌ 입력이 비어 있습니다."
          sleep 0.9
          printf '\033[3A\033[J'
          continue 2
        fi
        if ! is_valid_contrabass_resource_id "$manual_project"; then
          echo "❌ PROJECT_ID 형식이 올바르지 않습니다."
          echo "   UUID 형식으로 입력하세요. (예: c135efc5-9ec4-44ad-9a8f-aa659e9c371e)"
          sleep 1.5
          printf '\033[3A\033[J'
          continue
        fi
        selected_id="$manual_project"
        selected_name="$manual_project"
        break 2
      done
    elif [[ "$project_choice" =~ ^[0-9]+$ ]] && [[ "$project_choice" -ge 1 && "$project_choice" -le "$project_count" ]]; then
      local idx=$((project_choice-1))
      selected_id="${project_ids[$idx]}"
      selected_name="${project_names[$idx]}"
      break
    else
      echo "❌ 잘못된 입력입니다. 1-${project_count}, m, b 중 하나를 입력하세요."
      sleep 0.9
      # 프롬프트·입력 줄 + 오류 줄을 지우고 다음 read에서 프롬프트만 다시 표시
      printf '\033[2A\033[J'
    fi
  done

  if [[ -n "$selected_id" ]]; then
    export PROJECT_ID="$selected_id"
    export PROJECT_NAME="${selected_name:-}"
    return 0
  fi
  return 1
}