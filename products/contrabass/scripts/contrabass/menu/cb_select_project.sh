#!/bin/bash
# GET …/provider/projects 트리 조회·선택
# → PROJECT_ID (PROVIDER_ID 선행, source 후 select_contrabass_project)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_ROOT="${CB_ROOT:-${PROJECT_ROOT:-$(dirname "$(dirname "$(dirname "$SCRIPT_DIR")")")}}"
ENV_FILE="$_ROOT/config/env.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_select_http.inc.sh"

# 프로젝트 목록 표시·선택, PROJECT_ID export (선행: cb_common → JQ_CMD·env)
select_contrabass_project() {
  local _saved_provider="${PROVIDER_ID:-}" _saved_provider_name="${PROVIDER_NAME:-}"
  # shellcheck source=/dev/null
  source "$ENV_FILE"
  [[ -n "$_saved_provider" ]] && export PROVIDER_ID="$_saved_provider"
  [[ -n "$_saved_provider_name" ]] && export PROVIDER_NAME="$_saved_provider_name"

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

  _cb_select_check_api_response projects_resp "$JQ_CMD"
  local _api_rc=$?
  if [[ $_api_rc -ne 0 ]]; then
    return $_api_rc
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
    echo "   [b] 공급자 선택으로 돌아가기"
    echo "   [0] 환경 설정 메뉴로 돌아가기"
    echo ""
    local _empty_choice
    while true; do
      read -rp "Select (b / 0) > " _empty_choice
      case "$_empty_choice" in
        b|B) return 2 ;;
        0) return 5 ;;
        *)
          echo "❌ b 또는 0 중 하나를 입력하세요."
          sleep 0.9
          ;;
      esac
    done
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
  printf "  ${CYAN}[m]${NC} ID 직접 입력\n"
  printf "  ${CYAN}[b]${NC} 공급자 선택으로 돌아가기\n"
  printf "  ${CYAN}[0]${NC} 환경 설정 메뉴로 돌아가기\n"
  echo ""

  local selected_id selected_name
  while true; do
    read -rp "Select (1-${project_count} / m / b / 0) > " project_choice

    if [[ "$project_choice" == "b" || "$project_choice" == "B" ]]; then
      return 2
    fi
    if [[ "$project_choice" == "0" ]]; then
      return 5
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
      echo "❌ 잘못된 입력입니다. 1-${project_count}, m, b, 0 중 하나를 입력하세요."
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