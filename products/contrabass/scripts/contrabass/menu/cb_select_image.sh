#!/bin/bash
# GET …/compute/images 로 목록 조회 후 최근 업로드 20건만 표시·선택 → IMAGE_ID (source 후 select_contrabass_image)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_ROOT="${CB_ROOT:-${PROJECT_ROOT:-$(dirname "$(dirname "$(dirname "$SCRIPT_DIR")")")}}"
ENV_FILE="$_ROOT/config/env.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_select_http.inc.sh"

# 선택 가능한 이미지 없음 안내 후 프로젝트 선택(return 2)으로 복귀
_cb_image_empty_return_to_project() {
  local title="$1"
  local resp="$2"
  local jq_cmd="$3"
  : "${YELLOW:=}" "${NC:=}"
  local _prov_label="${PROVIDER_NAME:-}"
  [[ -n "$_prov_label" && "$_prov_label" != "${PROVIDER_ID:-}" ]] && _prov_label="${_prov_label} (${PROVIDER_ID})"
  [[ -z "$_prov_label" ]] && _prov_label="${PROVIDER_ID:-(not set)}"
  local _proj_label="${PROJECT_NAME:-}"
  [[ -n "$_proj_label" && "$_proj_label" != "${PROJECT_ID:-}" ]] && _proj_label="${_proj_label} (${PROJECT_ID})"
  [[ -z "$_proj_label" ]] && _proj_label="${PROJECT_ID:-(not set)}"
  echo ""
  echo "⚠️ ${title}"
  echo ""
  echo -e "   ${YELLOW}선택한 프로젝트(${_proj_label})에서 선택 가능한 이미지가 없습니다.${NC}"
  echo "   해당 프로젝트에 이미지를 업로드하거나, 이미지가 있는 프로젝트를 선택하세요."
  echo ""
  echo "📄 API 응답 일부:"
  echo "$resp" | $jq_cmd '.' 2>/dev/null | head -12 || echo "$resp" | head -8
  echo ""
  echo "   [b] 프로젝트 선택으로 돌아가기"
  echo "   [0] 환경 설정 메뉴로 돌아가기"
  echo ""
  local _empty_choice
  while true; do
    read -rp "Select (b / 0) > " _empty_choice
    case "$_empty_choice" in
      b|B) return 2 ;;
      0) return 5 ;;
      *)
        echo "❌ b 또는 0 중 입력하세요."
        sleep 0.9
        ;;
    esac
  done
}

# 이미지 목록 표시·선택, IMAGE_ID export (선행: cb_common → JQ_CMD·env)
select_contrabass_image() {
  local _saved_provider="${PROVIDER_ID:-}" _saved_provider_name="${PROVIDER_NAME:-}"
  local _saved_project="${PROJECT_ID:-}" _saved_project_name="${PROJECT_NAME:-}"
  # shellcheck source=/dev/null
  source "$ENV_FILE"
  [[ -n "$_saved_provider" ]] && export PROVIDER_ID="$_saved_provider"
  [[ -n "$_saved_provider_name" ]] && export PROVIDER_NAME="$_saved_provider_name"
  if [[ -n "$_saved_project" ]]; then
    export PROJECT_ID="$_saved_project"
    export PROJECT_NAME="${_saved_project_name:-${PROJECT_NAME:-}}"
  fi

  local images_url="${DOMAIN%/}/compute/images?size=2000&page=0"
  _cb_print_selected_resources_summary image

  local images_resp
  if declare -f contrabass_use_bearer_auth &>/dev/null && contrabass_use_bearer_auth; then
    images_resp=$(curl -ks -w "\n%{http_code}" -X GET "$images_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -H "X-Project-Id: ${PROJECT_ID:-}" \
      -H "X-Provider-Id: ${PROVIDER_ID:-}" 2>&1)
  else
    images_resp=$(curl -ks -w "\n%{http_code}" -X GET "$images_url" \
      -H "Content-Type: application/json" \
      -H "Cookie: ${AUTH_COOKIE:-}" \
      -H "X-Project-Id: ${PROJECT_ID:-}" \
      -H "X-Provider-Id: ${PROVIDER_ID:-}" 2>&1)
  fi

  _cb_select_check_api_response images_resp "$JQ_CMD"
  local _api_rc=$?
  if [[ $_api_rc -ne 0 ]]; then
    return $_api_rc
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

  # updatedAt/createdAt(및 스네이크) 기준 내림차순 → id/uuid 등 식별자 있는 항목만 → 상위 20개
  # (웹과 동일하게 20줄을 기대할 때, 먼저 20개를 자른 뒤 ID 없는 행을 bash에서 제외하면 부족해지는 문제 방지)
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
      | .[0:20]
      | map(del(._sort_key)))
    else
      []
    end
  ' 2>/dev/null)

  if [[ -z "$sorted_json" || "$sorted_json" == "[]" || "$sorted_json" == "null" ]]; then
    sorted_json=$(echo "$arr_json" | $JQ_CMD -c '
      def imgid: (.id // .uuid // .imageId // .image_id) | if . == null then "" else tostring end;
      if type == "array" then
        [.[] | select((imgid | length > 0) and (imgid != "null"))] | .[0:20]
      else
        []
      end
    ' 2>/dev/null)
  fi

  local count
  count=$(echo "$sorted_json" | $JQ_CMD 'length' 2>/dev/null || echo "0")
  if [[ -z "$count" || "$count" == "0" ]]; then
    _cb_image_empty_return_to_project "조회된 이미지가 없습니다" "$images_resp" "$JQ_CMD"
    return $?
  fi

  local -a image_ids=()
  local -a image_names=()
  for ((i=0; i<count; i++)); do
    local img_id img_name
    img_id=$(echo "$sorted_json" | $JQ_CMD -r ".[$i] | .id // .uuid // .imageId // .image_id // empty" 2>/dev/null)
    img_name=$(echo "$sorted_json" | $JQ_CMD -r ".[$i] | .name // .displayName // .imageName // empty" 2>/dev/null)
    if [[ -n "$img_id" && "$img_id" != "null" ]]; then
      image_ids+=("$img_id")
      image_names+=("${img_name:-$img_id}")
    fi
  done

  local image_count=${#image_ids[@]}
  if [[ $image_count -eq 0 ]]; then
    _cb_image_empty_return_to_project "선택 가능한 이미지가 없습니다" "$images_resp" "$JQ_CMD"
    return $?
  fi

  echo "🔎 선택 가능한 이미지 목록 (최근 업로드 20개)"
  echo ""

  : "${CYAN:=}" "${NC:=}"
  local max_nw=0 _j
  for ((_j=0; _j<image_count; _j++)); do
    [[ ${#image_names[$_j]} -gt $max_nw ]] && max_nw=${#image_names[$_j]}
  done
  for ((i=0; i<image_count; i++)); do
    printf "  ${CYAN}[%d]${NC} %-*s  (%s)\n" "$((i+1))" "$max_nw" "${image_names[$i]}" "${image_ids[$i]}"
  done
  echo ""
  printf "  ${CYAN}[m]${NC} ID 직접 입력\n"
  printf "  ${CYAN}[b]${NC} 프로젝트 선택으로 돌아가기\n"
  printf "  ${CYAN}[0]${NC} 환경 설정 메뉴로 돌아가기\n"
  echo ""

  local selected_id selected_name
  while true; do
    read -rp "Select (1-${image_count} / m / b / 0) > " image_choice

    if [[ "$image_choice" == "b" || "$image_choice" == "B" ]]; then
      return 2
    fi
    if [[ "$image_choice" == "0" ]]; then
      return 5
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
      echo "❌ 잘못된 입력입니다. 1-${image_count}, m, b, 0 중 하나를 입력하세요."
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