#!/bin/bash
# GET …/compute/images 로 목록 조회 후 최근 업로드 10건만 표시·선택 → IMAGE_ID (source 후 select_contrabass_image)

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

# 이미지 목록 표시·선택, IMAGE_ID export (PROJECT_ID·X-Project-Id 필요)
select_contrabass_image() {
  local JQ_CMD
  JQ_CMD=$(get_jq_cmd)

  if [[ ! -f "$ENV_FILE" ]]; then
    echo "❌ env.sh 파일을 찾을 수 없습니다: $ENV_FILE"
    return 1
  fi
  local _saved_provider="${PROVIDER_ID:-}"
  local _saved_project="${PROJECT_ID:-}"
  local _saved_project_name="${PROJECT_NAME:-}"
  local _saved_provider_name="${PROVIDER_NAME:-}"
  source "$ENV_FILE"
  [[ -n "$_saved_provider" ]] && export PROVIDER_ID="$_saved_provider"
  if [[ -n "$_saved_project" ]]; then
    export PROJECT_ID="$_saved_project"
    export PROJECT_NAME="${_saved_project_name:-${PROJECT_NAME:-}}"
  fi
  [[ -n "$_saved_provider_name" ]] && export PROVIDER_NAME="$_saved_provider_name"

  if [[ -z "$DOMAIN" ]]; then
    echo "❌ DOMAIN이 설정되어 있지 않습니다. config/env.sh를 확인하세요."
    return 1
  fi
  if [[ -z "${ACCESS_TOKEN:-}" && -z "${AUTH_COOKIE:-}" ]]; then
    echo "❌ ACCESS_TOKEN 또는 AUTH_COOKIE가 필요합니다."
    return 1
  fi
  if [[ -z "${PROVIDER_ID:-}" ]]; then
    echo "❌ 공급자를 먼저 선택해주세요. (PROVIDER_ID 없음)"
    return 1
  fi
  if [[ -z "${PROJECT_ID:-}" ]]; then
    echo "❌ 프로젝트를 먼저 선택해주세요. (PROJECT_ID 없음)"
    return 1
  fi

  local images_url="${DOMAIN%/}/compute/images?size=2000&page=0"
  _cb_print_selected_resources_summary image

  local images_resp
  if declare -f contrabass_use_bearer_auth &>/dev/null && contrabass_use_bearer_auth; then
    images_resp=$(curl -ks -X GET "$images_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -H "X-Project-Id: ${PROJECT_ID:-}" \
      -H "X-Provider-Id: ${PROVIDER_ID:-}" 2>&1)
  else
    images_resp=$(curl -ks -X GET "$images_url" \
      -H "Content-Type: application/json" \
      -H "Cookie: ${AUTH_COOKIE:-}" \
      -H "X-Project-Id: ${PROJECT_ID:-}" \
      -H "X-Provider-Id: ${PROVIDER_ID:-}" 2>&1)
  fi

  if echo "$images_resp" | grep -q "curl:"; then
    echo "❌ API 호출에 실패했습니다."
    local _cerr="$images_resp"
    [[ ${#_cerr} -gt 400 ]] && _cerr="${_cerr:0:400}..."
    echo "   ${_cerr}"
    return 1
  fi

  # 배열 후보: .data(배열) → .data.images 등 → .content → 루트(배열일 때만)
  local arr_json
  if echo "$images_resp" | $JQ_CMD -e '(.data | type) == "array"' >/dev/null 2>&1; then
    arr_json=$(echo "$images_resp" | $JQ_CMD -c '.data')
  elif echo "$images_resp" | $JQ_CMD -e '(.data.images | type) == "array"' >/dev/null 2>&1; then
    arr_json=$(echo "$images_resp" | $JQ_CMD -c '.data.images')
  elif echo "$images_resp" | $JQ_CMD -e '(.content | type) == "array"' >/dev/null 2>&1; then
    arr_json=$(echo "$images_resp" | $JQ_CMD -c '.content')
  elif echo "$images_resp" | $JQ_CMD -e 'type == "array"' >/dev/null 2>&1; then
    arr_json=$(echo "$images_resp" | $JQ_CMD -c '.')
  else
    arr_json='[]'
  fi

  # updatedAt/createdAt(및 스네이크) 기준 내림차순 → id/uuid 등 식별자 있는 항목만 → 상위 10개
  # (웹과 동일하게 10줄을 기대할 때, 먼저 10개를 자른 뒤 ID 없는 행을 bash에서 제외하면 8개만 나오는 문제 방지)
  local sorted_json
  sorted_json=$(echo "$arr_json" | $JQ_CMD -c '
    def imgid: (.id // .uuid // .imageId // .image_id) | if . == null then "" else tostring end;
    if type == "array" then
      (map(
        . + { _sort_key: ( .updatedAt // .createdAt // .updated_at // .created_at // "" ) }
      )
      | sort_by(._sort_key)
      | reverse
      | map(select((imgid | length > 0) and (imgid != "null")))
      | .[0:10]
      | map(del(._sort_key)))
    else
      []
    end
  ' 2>/dev/null)

  if [[ -z "$sorted_json" || "$sorted_json" == "[]" || "$sorted_json" == "null" ]]; then
    sorted_json=$(echo "$arr_json" | $JQ_CMD -c '
      def imgid: (.id // .uuid // .imageId // .image_id) | if . == null then "" else tostring end;
      if type == "array" then
        [.[] | select((imgid | length > 0) and (imgid != "null"))] | .[0:10]
      else
        []
      end
    ' 2>/dev/null)
  fi

  local count
  count=$(echo "$sorted_json" | $JQ_CMD 'length' 2>/dev/null || echo "0")
  if [[ -z "$count" || "$count" == "0" ]]; then
    echo ""
    echo "⚠️ 조회된 이미지가 없습니다."
    echo "   수동으로 입력하거나 [b]를 눌러 프로젝트 선택으로 돌아가세요."
    echo ""
    echo "참고용 응답 일부:"
    echo "$images_resp" | $JQ_CMD '.' 2>/dev/null | head -12 || echo "$images_resp" | head -8
    echo ""
    while true; do
      read -rp "✏️  IMAGE_ID (b: 취소) > " manual_id
      case "$manual_id" in
        b|B) return 2 ;;
      esac
      [[ -z "$manual_id" ]] && return 1
      if ! is_valid_contrabass_resource_id "$manual_id"; then
        echo "❌ IMAGE_ID 형식이 올바르지 않습니다."
        echo "   UUID 형식으로 입력하세요. (예: c135efc5-9ec4-44ad-9a8f-aa659e9c371e)"
        sleep 1.5
        printf '\033[3A\033[J'
        continue
      fi
      export IMAGE_ID="$manual_id"
      unset IMAGE_NAME 2>/dev/null || true
      return 0
    done
  fi

  local -a image_ids=()
  local -a image_names=()
  local -a image_dates=()
  for ((i=0; i<count; i++)); do
    local img_id img_name img_date
    img_id=$(echo "$sorted_json" | $JQ_CMD -r ".[$i] | .id // .uuid // .imageId // .image_id // empty" 2>/dev/null)
    img_name=$(echo "$sorted_json" | $JQ_CMD -r ".[$i] | .name // .displayName // .imageName // empty" 2>/dev/null)
    img_date=$(echo "$sorted_json" | $JQ_CMD -r ".[$i] | .updatedAt // .createdAt // .updated_at // .created_at // \"\"" 2>/dev/null)
    if [[ -n "$img_id" && "$img_id" != "null" ]]; then
      image_ids+=("$img_id")
      image_names+=("${img_name:-$img_id}")
      image_dates+=("${img_date:-}")
    fi
  done

  local image_count=${#image_ids[@]}
  if [[ $image_count -eq 0 ]]; then
    echo ""
    echo "⚠️ 파싱된 이미지가 없습니다."
    echo "   수동으로 입력하거나 [b]를 눌러 프로젝트 선택으로 돌아가세요."
    echo ""
    echo "참고용 응답 일부:"
    echo "$images_resp" | $JQ_CMD '.' 2>/dev/null | head -12 || echo "$images_resp" | head -8
    echo ""
    while true; do
      read -rp "✏️  IMAGE_ID (b: 취소) > " manual_id
      case "$manual_id" in
        b|B) return 2 ;;
      esac
      [[ -z "$manual_id" ]] && return 1
      if ! is_valid_contrabass_resource_id "$manual_id"; then
        echo "❌ IMAGE_ID 형식이 올바르지 않습니다."
        echo "   UUID 형식으로 입력하세요. (예: c135efc5-9ec4-44ad-9a8f-aa659e9c371e)"
        sleep 1.5
        printf '\033[3A\033[J'
        continue
      fi
      export IMAGE_ID="$manual_id"
      unset IMAGE_NAME 2>/dev/null || true
      return 0
    done
  fi

  echo "🔎 선택 가능한 이미지 목록 (최근 업로드 10개)"
  echo ""

  : "${BLUE:=}" "${RED:=}" "${NC:=}"
  for ((i=0; i<image_count; i++)); do
    local date_short="${image_dates[$i]:0:19}"
    # T → 스페이스(웹과 유사한 표시)
    date_short="${date_short//T/ }"
    printf "  ${CYAN}[%d]${NC} ${BLUE}%s${NC}\n" "$((i+1))" "${image_names[$i]}"
    printf "      %-10s: %s\n" "ID" "${image_ids[$i]}"
    if [[ -n "${image_dates[$i]}" ]]; then
      printf "      %-10s: %s\n" "Uploaded" "$date_short"
    fi
  done
  echo ""
  printf "  ${CYAN}[m]${NC} 수동 입력\n"
  printf "  ${CYAN}[b]${NC} 프로젝트 선택으로 돌아가기\n"
  echo ""

  local selected_id selected_name
  while true; do
    read -rp "Select (1-${image_count} / m / b) > " image_choice

    if [[ "$image_choice" == "b" || "$image_choice" == "B" ]]; then
      return 2
    fi
    if [[ "$image_choice" == "m" || "$image_choice" == "M" ]]; then
      while true; do
        read -rp "✏️  IMAGE_ID (b: 취소) > " manual_id
        case "$manual_id" in
          b|B)
            printf '\033[2A\033[J'
            continue 2
            ;;
        esac
        if [[ -z "$manual_id" ]]; then
          echo "❌ 입력이 비어 있습니다."
          sleep 0.9
          printf '\033[3A\033[J'
          continue 2
        fi
        if ! is_valid_contrabass_resource_id "$manual_id"; then
          echo "❌ IMAGE_ID 형식이 올바르지 않습니다."
          echo "   UUID 형식으로 입력하세요. (예: c135efc5-9ec4-44ad-9a8f-aa659e9c371e)"
          sleep 1.5
          printf '\033[3A\033[J'
          continue
        fi
        selected_id="$manual_id"
        selected_name="$manual_id"
        break 2
      done
    elif [[ "$image_choice" =~ ^[0-9]+$ ]] && [[ "$image_choice" -ge 1 && "$image_choice" -le "$image_count" ]]; then
      local idx=$((image_choice-1))
      selected_id="${image_ids[$idx]}"
      selected_name="${image_names[$idx]}"
      break
    else
      echo "❌ 잘못된 입력입니다. 1-${image_count}, m, b 중 하나를 입력하세요."
      sleep 0.9
      printf '\033[2A\033[J'
    fi
  done

  if [[ -n "$selected_id" ]]; then
    export IMAGE_ID="$selected_id"
    if [[ -n "${selected_name:-}" && "${selected_name}" != "${selected_id}" ]]; then
      export IMAGE_NAME="$selected_name"
    else
      unset IMAGE_NAME 2>/dev/null || true
    fi
    return 0
  fi
  return 1
}