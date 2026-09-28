#!/bin/bash
# ids.env 보기·초기화 (Contrabass / Ceph — products/contrabass 전용)

if [[ "${CB_IDS_ENV_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export CB_IDS_ENV_LOADED="true"

_cb_ids_env_ensure_ui() {
  if declare -f ui_divider &>/dev/null; then
    return 0
  fi
  local _lib="${LIB_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." 2>/dev/null && pwd)/lib}"
  # shellcheck source=/dev/null
  [[ -f "$_lib/ui.sh" ]] && source "$_lib/ui.sh"
}

_cb_ids_env_ensure_logger() {
  if declare -f view_file_pager &>/dev/null; then
    return 0
  fi
  local _lib="${LIB_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." 2>/dev/null && pwd)/lib}"
  # shellcheck source=/dev/null
  [[ -f "$_lib/logger.sh" ]] && source "$_lib/logger.sh"
  declare -f view_file_pager &>/dev/null
}

_cb_ids_env_path() {
  local root="${1:?product root}" filename="${2:?ids filename}"
  printf '%s/ids/%s' "${CB_CONFIG_DIR:-$root/config}" "$filename"
}

# $2=created(자동 생성) | cleared(초기화)
_cb_ids_env_write_template() {
  local path="$1" mode="${2:-created}"
  local filename="${path##*/}"
  local ts line2

  mkdir -p "$(dirname "$path")"
  ts=$(date '+%Y-%m-%d %H:%M:%S')
  case "$filename" in
    ids.ceph.env)
      if [[ "$mode" == "cleared" ]]; then
        line2="# Cleared at ${ts}"
      else
        line2="# 자동 생성: ${ts}"
      fi
      {
        echo "# ids.ceph.env — Ceph (SDS+) 리소스 ID"
        echo "$line2"
        echo ""
      } > "$path"
      ;;
    ids.contrabass.env)
      if [[ "$mode" == "cleared" ]]; then
        line2="# Cleared at ${ts}"
      else
        line2="# 자동 생성: ${ts}"
      fi
      {
        echo "# ids.contrabass.env — Contrabass 리소스 ID (사전조건 생성 시 추가됨)"
        echo "$line2"
        echo ""
      } > "$path"
      ;;
    *)
      echo "⚠️ 지원하지 않는 ids 파일: $filename" >&2
      return 1
      ;;
  esac
}

_cb_ids_env_write_empty() {
  _cb_ids_env_write_template "$1" cleared
}

_cb_ids_env_message_pause() {
  sleep "${CB_IDS_ENV_MESSAGE_PAUSE_SEC:-1.5}"
}

_cb_ids_env_redraw_prompt_lines() {
  local n="${1:-2}"
  printf '\033[%dA\r\033[0J' "$n"
}

_cb_ids_env_reject_clear_confirm() {
  echo "⚠️ 잘못된 입력입니다. y 또는 n을 입력하세요."
  sleep 0.9
  _cb_ids_env_redraw_prompt_lines 2
}

_cb_ids_env_show_menu_hint() {
  case "${1:?filename}" in
    ids.ceph.env) printf '%s' '[22] 저장된 리소스 ID 보기' ;;
    ids.contrabass.env) printf '%s' '[23] 저장된 리소스 ID 보기' ;;
    *) printf '%s' '저장된 리소스 ID 보기' ;;
  esac
}

_cb_ids_env_count_exports() {
  local path="$1" n
  n=$(grep -cE '^[[:space:]]*export[[:space:]]+' "$path" 2>/dev/null) || n=0
  printf '%s' "$n"
}

_cb_ids_env_list_sections() {
  local path="$1"
  awk '
    /^[[:space:]]*#/ && /리소스 \(단계 성공 시 기록\)/ {
      line = $0
      sub(/^[[:space:]]*#[[:space:]]+/, "", line)
      sub(/[[:space:]]+리소스 \(단계 성공 시 기록\).*$/, "", line)
      if (line != "" && !seen[line]++) {
        if (n++) printf ", "
        printf "%s", line
      }
    }
  ' "$path"
}

_cb_ids_env_print_clear_summary() {
  local path="$1" filename="$2"
  local export_count sections hint line

  export_count="$(_cb_ids_env_count_exports "$path")"
  sections="$(_cb_ids_env_list_sections "$path")"
  hint="$(_cb_ids_env_show_menu_hint "$filename")"

  if [[ "$export_count" -eq 0 ]]; then
    line="저장된 export: 없음"
  else
    line="저장된 export: ${export_count}줄"
  fi
  if [[ -n "$sections" ]]; then
    line="${line} · 섹션: ${sections}"
  fi
  echo "   $line"
  echo "   (상세 내용은 ${hint}에서 확인하세요.)"
}

# Contrabass/Ceph 진입: 없으면 템플릿 생성 → source → 안내 (신규 생성 시에만 pause)
# $1=product root $2=ids.contrabass.env | ids.ceph.env  [$3=표시 라벨]
cb_ids_env_bootstrap_at_entry() {
  local root="$1" filename="$2"
  local label="${3:-$filename}"
  local path

  path="$(_cb_ids_env_path "$root" "$filename")"
  case "$filename" in
    ids.ceph.env) export CEPH_IDS_FILE="$path" IDS_FILE="$path" ;;
    ids.contrabass.env) export IDS_FILE="$path" ;;
  esac

  if [[ ! -f "$path" ]]; then
    _cb_ids_env_write_template "$path" created || return 1
    echo ""
    echo "ℹ️ ${label} 파일이 없어 자동 생성되었습니다."
    _cb_ids_env_message_pause
  fi

  if [[ -f "$path" ]]; then
    # shellcheck source=/dev/null
    source "$path"
    echo "✅ ${label} 로드 완료"
  fi
  return 0
}

cb_ids_env_show() {
  local root="$1" filename="$2"
  local label="${3:-$filename}"
  local path

  _cb_ids_env_ensure_ui
  if ! _cb_ids_env_ensure_logger; then
    echo "⚠️ logger.sh(view_file_pager)를 불러올 수 없습니다."
    return 1
  fi

  path="$(_cb_ids_env_path "$root" "$filename")"

  if [[ ! -f "$path" ]]; then
    clear
    echo ""
    echo "⚠️ ${label} 파일이 없습니다."
    echo "   경로: $path"
    echo ""
    ui_divider thin
    return 1
  fi

  clear
  echo -e "${CYAN:-}📋 ${label}${NC:-}"
  echo "   $path"
  ui_divider thin
  echo ""

  view_file_pager "$path" "+1"
  return 0
}

cb_ids_env_clear() {
  local root="$1" filename="$2"
  local label="${3:-$filename}"
  local path confirm _clear_rc=0

  _cb_ids_env_ensure_ui
  path="$(_cb_ids_env_path "$root" "$filename")"

  echo ""
  echo "⚠️ ${label} 초기화"
  ui_divider thin

  if [[ ! -f "$path" ]]; then
    echo "⚠️ ${label} 파일이 없습니다."
    echo "   경로: $path"
    echo ""
    ui_divider thin
    return 1
  fi

  _cb_ids_env_print_clear_summary "$path" "$filename"
  ui_divider thin
  echo ""

  while true; do
    read -rp "🧹 초기화하시겠습니까? (y/n): " confirm
    confirm="${confirm//$'\r'/}"
    confirm="${confirm#"${confirm%%[![:space:]]*}"}"
    confirm="${confirm%"${confirm##*[![:space:]]}"}"

    if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
      _cb_ids_env_write_empty "$path" || return 1
      # shellcheck source=/dev/null
      source "$path"
      echo "✅ ${label} 초기화 완료"
      _clear_rc=0
      break
    elif [[ "$confirm" == "n" || "$confirm" == "N" ]]; then
      echo "❌ 취소되었습니다."
      _clear_rc=1
      break
    else
      _cb_ids_env_reject_clear_confirm
    fi
  done

  echo ""
  _cb_ids_env_message_pause
  return $_clear_rc
}
