#!/bin/bash
# lib/bump-version.sh — lib/VERSION semver bump (ui.sh → SCRIPT_VERSION)
#
# 사용:
#   ./lib/bump-version.sh major "구조 변경 요약"
#   ./lib/bump-version.sh minor "새 기능 요약"
#   ./lib/bump-version.sh patch "변경 요약"
#
# bump 종류 {major|minor|patch} (lib/VERSION 주석 규칙):
#   major — 공통 구조·호환성 변경   (1.0.0 → 2.0.0)
#   minor — 기능 추가               (1.0.0 → 1.1.0)
#   patch — 버그·작은 수정          (1.0.0 → 1.0.1)
#
# 권장 흐름: 코드 수정 → bump → git add( VERSION 포함 ) → commit

set -euo pipefail

_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_version_file="${_lib_dir}/VERSION"

_usage() {
  sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
}

_read_current_version() {
  sed -n '/^[0-9]/p' "$_version_file" | head -1 \
    | sed 's/[[:space:]#].*//; s/^[[:space:]]*//; s/[[:space:]]*$//'
}

_bump_semver() {
  local current="$1" kind="$2"
  local major minor patch

  if [[ ! "$current" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "❌ 현재 버전 형식이 올바르지 않습니다: ${current:-<empty>} (기대: MAJOR.MINOR.PATCH)" >&2
    return 1
  fi

  IFS='.' read -r major minor patch <<< "$current"
  case "$kind" in
    patch) patch=$((patch + 1)) ;;
    minor) minor=$((minor + 1)); patch=0 ;;
    major) major=$((major + 1)); minor=0; patch=0 ;;
    *)
      echo "❌ bump 종류는 major, minor, patch 중 하나여야 합니다: $kind" >&2
      return 1
      ;;
  esac

  echo "${major}.${minor}.${patch}"
}

_write_version_file() {
  local new_version="$1" description="$2"
  local new_line="${new_version}    # ${description}"
  local tmp inserted=0

  tmp="$(mktemp "${TMPDIR:-/tmp}/bump-version.XXXXXX")"
  trap 'rm -f "$tmp"' RETURN

  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$inserted" -eq 0 && "$line" =~ ^[0-9] ]]; then
      printf '%s\n' "$new_line" >> "$tmp"
      inserted=1
    fi
    printf '%s\n' "$line" >> "$tmp"
  done < "$_version_file"

  if [[ "$inserted" -eq 0 ]]; then
    echo "❌ ${_version_file} 에 버전 이력 줄(숫자로 시작)이 없습니다." >&2
    return 1
  fi

  mv "$tmp" "$_version_file"
  trap - RETURN
}

main() {
  local kind="${1:-}" description="${2:-}"

  if [[ "$kind" == "-h" || "$kind" == "--help" || -z "$kind" ]]; then
    _usage
    exit 0
  fi

  if [[ ! -f "$_version_file" ]]; then
    echo "❌ VERSION 파일을 찾을 수 없습니다: $_version_file" >&2
    exit 1
  fi

  if [[ -z "$description" ]]; then
    echo "❌ 변경 요약(설명)을 입력하세요." >&2
    echo "" >&2
    echo "예: ./lib/bump-version.sh patch \"CB, VL 시나리오 버그 수정\"" >&2
    exit 1
  fi

  local current new
  current="$(_read_current_version)"
  if [[ -z "$current" ]]; then
    echo "❌ ${_version_file} 에서 현재 버전을 읽을 수 없습니다." >&2
    exit 1
  fi

  new="$(_bump_semver "$current" "$kind")"

  _write_version_file "$new" "$description"

  echo "✔️  lib/VERSION: ${current} → ${new}"
  echo "    # ${description}"
  echo ""
  echo "다음 단계:"
  echo "  git add lib/VERSION <변경 파일...>"
  echo "  git commit -m \"<커밋 메시지>\""
  echo "  git tag v${new}    # 선택 (커밋 후)"
}

main "$@"
