#!/bin/bash
# Contrabass 3.0.4 - 프로젝트(Project) 목록 조회 및 선택
# API: GET $DOMAIN/provider/projects/role?page=0&size=2000 (data[0].providers[].children[] 에서 선택한 공급자 하위 프로젝트 사용)
# 사용: source cb_select_project.sh 후 select_contrabass_project 호출 (공급자 선택 이후)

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
# Contrabass 프로젝트 목록 조회 및 선택
# - GET $DOMAIN/provider/projects/role?page=0&size=2000 호출 후 data[0].providers[].children[] 에서 선택한 PROVIDER_ID 하위 프로젝트 추출
# - 공급자 선택 후 호출 필요. X-Project-Id 사전 불필요.
# =============================================================================
select_contrabass_project() {
  local JQ_CMD
  JQ_CMD=$(get_jq_cmd)
  if [[ -f "$_ROOT/jq" ]]; then
    chmod +x "$_ROOT/jq" 2>/dev/null
  fi

  if [[ ! -f "$ENV_FILE" ]]; then
    echo "❌ env.sh 파일이 없습니다: $ENV_FILE"
    return 1
  fi
  # 이미 선택된 PROVIDER_ID가 있으면 보존 (source 시 빈 값으로 덮어쓰기 방지)
  local _saved_provider="${PROVIDER_ID:-}"
  source "$ENV_FILE"
  [[ -n "$_saved_provider" ]] && export PROVIDER_ID="$_saved_provider"

  if [[ -z "$DOMAIN" ]]; then
    echo "❌ DOMAIN이 설정되지 않았습니다. config/env/env.sh를 확인하세요."
    return 1
  fi
  if [[ -z "$PROVIDER_ID" ]]; then
    echo "❌ 공급자를 먼저 선택해주세요. (PROVIDER_ID 없음)"
    return 1
  fi
  if [[ -z "$ACCESS_TOKEN" && -z "$COOKIE_HEADER" ]]; then
    echo "❌ ACCESS_TOKEN 또는 COOKIE_HEADER가 필요합니다."
    return 1
  fi

  # provider/projects/role API: 공급자별 프로젝트(children) 반환. X-Project-Id 사전 불필요.
  local projects_url="${DOMAIN%/}/provider/projects/role?page=0&size=2000"
  echo ""
  echo "[INFO] Contrabass 프로젝트 목록 조회 중..."
  echo "   API: GET $projects_url"
  echo "   선택 공급자: $PROVIDER_ID"

  local curl_headers=(
    -H "User-Agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    -H "Accept: application/json, text/plain, */*"
    -H "Content-Type: application/json"
    -H "X-Provider-Id: $PROVIDER_ID"
  )
  [[ -n "${PROVIDER_NAME:-}" ]] && curl_headers+=(-H "X-Provider-Name: $PROVIDER_NAME")
  [[ -n "$ACCESS_TOKEN" ]] && curl_headers+=(-H "Authorization: Bearer $ACCESS_TOKEN")
  [[ -n "$COOKIE_HEADER" ]] && curl_headers+=(-H "Cookie: $COOKIE_HEADER")

  local projects_resp
  projects_resp=$(curl -ks -w "\n%{http_code}" -X GET "$projects_url" "${curl_headers[@]}" 2>&1)

  if echo "$projects_resp" | grep -q "curl:"; then
    echo "❌ API 호출 실패"
    echo "   에러: $projects_resp"
    return 1
  fi

  local http_code
  http_code=$(echo "$projects_resp" | tail -n1)
  projects_resp=$(echo "$projects_resp" | sed '$d')
  if [[ "$http_code" != "200" && "$http_code" != "201" ]]; then
    echo "❌ API 응답 오류 (HTTP $http_code)"
    echo "   응답 미리보기:"
    echo "$projects_resp" | $JQ_CMD '.' 2>/dev/null | head -30 || echo "$projects_resp" | head -20
    return 1
  fi

  # 응답 구조: data[0].providers[] 중 id==PROVIDER_ID 인 항목의 children[] 가 프로젝트 목록
  local -a project_ids=()
  local -a project_names=()
  local children_json
  # data[0].providers[] 중 id==PROVIDER_ID 인 첫 항목의 .children 사용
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
    echo "[WARN] 조회된 프로젝트가 없습니다."
    echo ""
    echo "   응답 미리보기:"
    echo "$projects_resp" | $JQ_CMD '.' 2>/dev/null | head -30 || echo "$projects_resp" | head -20
    echo ""
    read -rp "Project ID를 직접 입력하세요 (b: 뒤로가기): " manual_project
    case "$manual_project" in
      b|B) return 2 ;;
    esac
    if [[ -n "$manual_project" ]]; then
      export PROJECT_ID="$manual_project"
      echo "[OK] 선택된 프로젝트: $PROJECT_ID"
      return 0
    fi
    return 1
  fi

  echo ""
  echo "┌────────────────────────────────────────────────────────────┐"
  echo "│ 사용 가능한 Contrabass 프로젝트 목록                         │"
  echo "└────────────────────────────────────────────────────────────┘"
  echo ""

  for ((i=0; i<project_count; i++)); do
    printf " %2d) %s  (%s)\n" "$((i+1))" "${project_names[$i]}" "${project_ids[$i]}"
  done
  echo ""
  printf "  0) 수동 입력\n"
  printf "  b) 뒤로가기\n"
  echo ""

  local selected_id selected_name
  while true; do
    read -rp "프로젝트 선택 (1-$project_count / 0 / b): " project_choice

    case "$project_choice" in
      b|B) return 2 ;;
    esac
    if [[ "$project_choice" == "0" ]]; then
      read -rp "Project ID를 직접 입력하세요 (비우면 뒤로): " manual_project
      case "$manual_project" in
        b|B) return 2 ;;
      esac
      if [[ -n "$manual_project" ]]; then
        selected_id="$manual_project"
        selected_name="$manual_project"
        break
      else
        echo "❌ 입력이 비어있습니다."
        continue
      fi
    elif [[ "$project_choice" =~ ^[0-9]+$ ]] && [[ "$project_choice" -ge 1 && "$project_choice" -le "$project_count" ]]; then
      local idx=$((project_choice-1))
      selected_id="${project_ids[$idx]}"
      selected_name="${project_names[$idx]}"
      break
    else
      echo "❌ 잘못된 입력입니다. 1-$project_count, 0, b 중 입력하세요."
    fi
  done

  if [[ -n "$selected_id" ]]; then
    export PROJECT_ID="$selected_id"
    echo "[OK] 선택된 프로젝트: ${selected_name} ($PROJECT_ID)"
    return 0
  fi
  return 1
}
