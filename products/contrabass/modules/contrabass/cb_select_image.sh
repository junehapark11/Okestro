#!/bin/bash
# Contrabass 3.0.4 - 이미지 목록 조회 및 선택 (최근 업로드 10개)
# API: GET $DOMAIN/compute/images?size=2000&page=0
# 사용: source cb_select_image.sh 후 select_contrabass_image 호출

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
# Contrabass 이미지 목록 조회 (최근 업로드 10개) 및 선택
# - GET $DOMAIN/compute/images?size=2000&page=0 호출
# - updatedAt/createdAt 기준 내림차순 정렬 후 상위 10개만 표시
# =============================================================================
select_contrabass_image() {
  local JQ_CMD
  JQ_CMD=$(get_jq_cmd)
  if [[ -f "$_ROOT/jq" ]]; then
    chmod +x "$_ROOT/jq" 2>/dev/null
  fi

  if [[ ! -f "$ENV_FILE" ]]; then
    echo "❌ env.sh 파일이 없습니다: $ENV_FILE"
    return 1
  fi
  # 이미 선택된 PROVIDER_ID, PROJECT_ID가 있으면 보존 (source 시 빈 값으로 덮어쓰기 방지)
  local _saved_provider="${PROVIDER_ID:-}"
  local _saved_project="${PROJECT_ID:-}"
  source "$ENV_FILE"
  [[ -n "$_saved_provider" ]] && export PROVIDER_ID="$_saved_provider"
  [[ -n "$_saved_project" ]] && export PROJECT_ID="$_saved_project"

  if [[ -z "$DOMAIN" ]]; then
    echo "❌ DOMAIN이 설정되지 않았습니다. config/env/env.sh를 확인하세요."
    return 1
  fi
  if [[ -z "$ACCESS_TOKEN" && -z "$COOKIE_HEADER" ]]; then
    echo "❌ ACCESS_TOKEN 또는 COOKIE_HEADER가 필요합니다."
    return 1
  fi

  local images_url="${DOMAIN%/}/compute/images?size=2000&page=0"
  echo ""
  echo "[INFO] Contrabass 이미지 목록 조회 중 (최근 업로드 10개)..."
  echo "   API: GET $images_url"

  local images_resp
  if [[ -n "$ACCESS_TOKEN" ]]; then
    images_resp=$(curl -ks -X GET "$images_url" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $ACCESS_TOKEN" \
      -H "X-Project-Id: ${PROJECT_ID:-}" \
      -H "X-Provider-Id: ${PROVIDER_ID:-}" 2>&1)
  else
    images_resp=$(curl -ks -X GET "$images_url" \
      -H "Content-Type: application/json" \
      -H "Cookie: $COOKIE_HEADER" \
      -H "X-Project-Id: ${PROJECT_ID:-}" \
      -H "X-Provider-Id: ${PROVIDER_ID:-}" 2>&1)
  fi

  if echo "$images_resp" | grep -q "curl:"; then
    echo "❌ API 호출 실패"
    echo "   에러: $images_resp"
    return 1
  fi

  # 응답에서 배열 추출: .data, .content, 또는 루트 배열
  local arr_json
  if echo "$images_resp" | $JQ_CMD -e '.data' >/dev/null 2>&1; then
    arr_json=$(echo "$images_resp" | $JQ_CMD -c '.data')
  elif echo "$images_resp" | $JQ_CMD -e '.content' >/dev/null 2>&1; then
    arr_json=$(echo "$images_resp" | $JQ_CMD -c '.content')
  else
    arr_json=$(echo "$images_resp" | $JQ_CMD -c '.')
  fi

  # 날짜 필드: updatedAt > createdAt > updated_at > created_at (최근순 정렬 후 상위 10개)
  local sorted_json
  sorted_json=$(echo "$arr_json" | $JQ_CMD -c '
    if type == "array" then
      (map(
        . + { _sort_key: ( .updatedAt // .createdAt // .updated_at // .created_at // "" ) }
      ) | sort_by(._sort_key) | reverse | .[0:10])
    else
      []
    end
  ' 2>/dev/null)

  if [[ -z "$sorted_json" || "$sorted_json" == "[]" || "$sorted_json" == "null" ]]; then
    # 정렬 실패 시 단순 배열로 상위 10개만
    sorted_json=$(echo "$arr_json" | $JQ_CMD -c 'if type == "array" then .[0:10] else [] end' 2>/dev/null)
  fi

  local count
  count=$(echo "$sorted_json" | $JQ_CMD 'length' 2>/dev/null || echo "0")
  if [[ -z "$count" || "$count" == "0" ]]; then
    echo "[WARN] 조회된 이미지가 없습니다."
    echo ""
    echo "   응답 미리보기:"
    echo "$images_resp" | $JQ_CMD '.' 2>/dev/null | head -40 || echo "$images_resp" | head -25
    echo ""
    read -rp "Image ID를 직접 입력하세요 (b: 뒤로가기): " manual_id
    case "$manual_id" in
      b|B) return 2 ;;
    esac
    if [[ -n "$manual_id" ]]; then
      export IMAGE_ID="$manual_id"
      echo "[OK] 선택된 이미지 ID: $IMAGE_ID"
      return 0
    fi
    return 1
  fi

  local -a image_ids=()
  local -a image_names=()
  local -a image_dates=()
  for ((i=0; i<count; i++)); do
    local img_id img_name img_date
    img_id=$(echo "$sorted_json" | $JQ_CMD -r ".[$i] | .id // .uuid // .imageId // empty" 2>/dev/null)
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
    echo "[WARN] 파싱된 이미지가 없습니다."
    read -rp "Image ID를 직접 입력하세요 (b: 뒤로가기): " manual_id
    case "$manual_id" in
      b|B) return 2 ;;
    esac
    if [[ -n "$manual_id" ]]; then
      export IMAGE_ID="$manual_id"
      echo "[OK] 선택된 이미지 ID: $IMAGE_ID"
      return 0
    fi
    return 1
  fi

  echo ""
  echo "┌────────────────────────────────────────────────────────────┐"
  echo "│ 최근 업로드된 이미지 (최대 10개)                             │"
  echo "└────────────────────────────────────────────────────────────┘"
  echo ""

  for ((i=0; i<image_count; i++)); do
    local date_short="${image_dates[$i]:0:19}"
    printf " %2d) %s  (%s)\n" "$((i+1))" "${image_names[$i]}" "${image_ids[$i]}"
    [[ -n "${image_dates[$i]}" ]] && printf "     업로드: %s\n" "$date_short"
  done
  echo ""
  printf "  0) 수동 입력\n"
  printf "  b) 뒤로가기\n"
  echo ""

  local selected_id selected_name
  while true; do
    read -rp "이미지 선택 (1-$image_count / 0 / b): " image_choice

    case "$image_choice" in
      b|B) return 2 ;;
    esac
    if [[ "$image_choice" == "0" ]]; then
      read -rp "Image ID를 직접 입력하세요 (비우면 뒤로): " manual_id
      case "$manual_id" in
        b|B) return 2 ;;
      esac
      if [[ -n "$manual_id" ]]; then
        selected_id="$manual_id"
        selected_name="$manual_id"
        break
      else
        echo "❌ 입력이 비어있습니다."
        continue
      fi
    elif [[ "$image_choice" =~ ^[0-9]+$ ]] && [[ "$image_choice" -ge 1 && "$image_choice" -le "$image_count" ]]; then
      local idx=$((image_choice-1))
      selected_id="${image_ids[$idx]}"
      selected_name="${image_names[$idx]}"
      break
    else
      echo "❌ 잘못된 입력입니다. 1-$image_count, 0, b 중 입력하세요."
    fi
  done

  if [[ -n "$selected_id" ]]; then
    export IMAGE_ID="$selected_id"
    echo "[OK] 선택된 이미지: ${selected_name} ($IMAGE_ID)"
    return 0
  fi
  return 1
}
