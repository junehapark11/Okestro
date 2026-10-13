#!/bin/bash
# OS별 라이브러리 캐시 수집을 위한 파일 전송 및 회수 스크립트
#
# push: OS별 인스턴스에 수집용 파일을 전송하고 ~/collect-src에 압축 해제
#       캐시 수집(collect.sh)은 각 인스턴스에서 직접 실행
# pull: 저장된 IP를 이용해 수집된 캐시를 packaging/cache/<묶음 ID>/로 가져옴
#       IP가 변경된 경우에만 새 주소 입력
#
# 사용법:
#   bash packaging/collect-remote.sh push
#   bash packaging/collect-remote.sh pull

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
KEY="${COLLECT_SSH_KEY:-$HOME/playwright-test-key.pem}"
REMOTE_DIR="collect-src"
TAR_PATH="$SCRIPT_DIR/.work/collect-src.tar.gz"
HOSTS_PATH="$SCRIPT_DIR/.work/collect-hosts.env"
SSH_OPTS=(
  -i "$KEY"
  -o IdentitiesOnly=yes
  -o StrictHostKeyChecking=accept-new
  -o UserKnownHostsFile=/dev/null
  -o LogLevel=ERROR
  -o ConnectTimeout=15
)
BUNDLE_IDS=(ubuntu22 rocky8 rhel8 sles15sp7)
TARGET_IDS=()
TARGET_IPS=()

# 오류 메시지를 출력하고 종료합니다.
die() {
  printf '오류: %s\n' "$1" >&2
  exit 1
}

# IPv4 주소인지 확인합니다.
valid_ipv4() {
  local ip="$1"
  local octet
  [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  for octet in "${BASH_REMATCH[@]:1}"; do
    [[ "$octet" =~ ^(0|[1-9][0-9]{0,2})$ ]] || return 1
    ((10#$octet <= 255)) || return 1
  done
}

# 앞뒤 공백을 제거합니다.
trim() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s\n' "$value"
}

# 묶음 ID의 SSH 계정을 출력합니다.
remote_user() {
  case "$1" in
    ubuntu22) printf '%s\n' ubuntu ;;
    rocky8) printf '%s\n' rocky ;;
    rhel8|sles15sp7) printf '%s\n' ec2-user ;;
    *) die "묶음 ID는 ubuntu22, rocky8, rhel8, sles15sp7 중 하나입니다: $1" ;;
  esac
}

# 키 파일이 있는지 확인합니다.
require_key() {
  [[ -f "$KEY" ]] || die "키 파일이 없습니다: $KEY"
}

# 진행 단계 제목을 출력합니다.
print_step() {
  printf '\n▶ [%s/%s] %s (%s)\n' "$1" "$2" "$3" "$4"
}

# 수집용 tar를 만듭니다.
pack_src() {
  mkdir -p "$SCRIPT_DIR/.work"
  tar -C "$REPO" -czf "$TAR_PATH" \
    package.json \
    package-lock.json \
    packaging/collect.sh \
    packaging/lib/common.sh \
    packaging/lib/elf.cjs \
    packaging/lib/extract-package.cjs \
    packaging/deps
}

# 수집용 파일을 인스턴스에 보내고, 기존 폴더는 지운 뒤 풉니다.
push_one() {
  local index="$1" total="$2" id="$3" ip="$4"
  local user
  user="$(remote_user "$id")"
  print_step "$index" "$total" "$id" "$ip"
  scp "${SSH_OPTS[@]}" "$TAR_PATH" "$user@$ip:~/$REMOTE_DIR.tar.gz"
  ssh "${SSH_OPTS[@]}" "$user@$ip" \
    "sudo -n rm -rf ~/$REMOTE_DIR && mkdir -p ~/$REMOTE_DIR && tar -xzf ~/$REMOTE_DIR.tar.gz -C ~/$REMOTE_DIR"
  printf '  ✓ 파일 전송 완료\n'
  printf '  → ssh -i %s %s@%s\n' "$KEY" "$user" "$ip"
  printf '  → cd ~/%s && sudo bash packaging/collect.sh\n' "$REMOTE_DIR"
}

# 인스턴스 캐시를 로컬 폴더로 가져옵니다.
pull_one() {
  local index="$1" total="$2" id="$3" ip="$4"
  local user dest
  user="$(remote_user "$id")"
  dest="$REPO/packaging/cache/$id"
  print_step "$index" "$total" "$id" "$ip"
  if [[ -d "$dest" ]]; then
    printf '  · 기존 캐시 삭제\n'
    rm -rf "$dest"
  fi
  printf '  · 캐시 가져오는 중...\n'
  mkdir -p "$REPO/packaging/cache"
  scp -r "${SSH_OPTS[@]}" "$user@$ip:~/$REMOTE_DIR/packaging/cache/$id" "$REPO/packaging/cache/"
  [[ -d "$dest/syslib" && -f "$dest/ca-bundle.crt" && -f "$dest/meta.env" ]] \
    || die "캐시가 완전하지 않습니다: $dest"
  printf '  ✓ 완료 → packaging/cache/%s\n' "$id"
}

# 사용법을 출력하고 종료합니다.
usage() {
  cat <<'EOF'
사용법:
  bash packaging/collect-remote.sh push
  bash packaging/collect-remote.sh pull

push는 OS마다 IP를 묻습니다. 비우면 그 OS는 건너뜁니다.
pull은 push에서 저장한 IP를 사용합니다. 주소가 바뀌었을 때만 다시 묻습니다.
EOF
  exit 1
}

# 입력한 IP 목록을 저장합니다.
save_targets() {
  local i
  mkdir -p "$SCRIPT_DIR/.work"
  : > "$HOSTS_PATH"
  for i in "${!TARGET_IDS[@]}"; do
    printf '%s %s\n' "${TARGET_IDS[$i]}" "${TARGET_IPS[$i]}" >> "$HOSTS_PATH"
  done
}

# 저장한 IP 목록을 읽습니다.
load_targets() {
  local id ip
  TARGET_IDS=()
  TARGET_IPS=()
  [[ -f "$HOSTS_PATH" ]] || return 1
  while read -r id ip; do
    [[ -n "$id" && -n "$ip" ]] || continue
    TARGET_IDS+=("$id")
    TARGET_IPS+=("$ip")
  done < "$HOSTS_PATH"
  [[ ${#TARGET_IDS[@]} -gt 0 ]]
}

# OS별 IP를 입력받습니다.
prompt_targets() {
  local id ip previous label
  local -A saved=()
  local i
  for i in "${!TARGET_IDS[@]}"; do
    saved["${TARGET_IDS[$i]}"]="${TARGET_IPS[$i]}"
  done
  TARGET_IDS=()
  TARGET_IPS=()
  if [[ ${#saved[@]} -gt 0 ]]; then
    printf '바뀐 주소만 입력하세요. Enter는 기존 주소를 유지합니다.\n'
  else
    printf 'IP를 입력하세요. Enter 입력 시 해당 OS를 건너뜁니다.\n\n'
  fi
  for id in "${BUNDLE_IDS[@]}"; do
    previous="${saved[$id]:-}"
    if [[ -n "$previous" ]]; then
      printf -v label '%-10s IP [%s]: ' "$id" "$previous"
    else
      printf -v label '%-10s IP: ' "$id"
    fi
    while true; do
      read -r -p "$label" ip </dev/tty
      ip="$(trim "$ip")"
      if [[ -z "$ip" ]]; then
        ip="$previous"
        break
      fi
      valid_ipv4 "$ip" && break
      printf '  올바른 IPv4 주소가 아닙니다. 다시 입력하세요.\n'
    done
    if [[ -n "$ip" ]]; then
      TARGET_IDS+=("$id")
      TARGET_IPS+=("$ip")
    fi
  done
  [[ ${#TARGET_IDS[@]} -gt 0 ]] || die "입력한 IP가 없습니다."
  save_targets
}

# 저장된 IP를 쓰고, 바뀌었을 때만 다시 입력받습니다.
use_saved_or_prompt() {
  local answer i
  load_targets || die "저장된 IP가 없습니다. 먼저 push를 실행하세요."
  printf '저장된 IP를 사용합니다.\n\n'
  for i in "${!TARGET_IDS[@]}"; do
    printf '%-10s IP: %s\n' "${TARGET_IDS[$i]}" "${TARGET_IPS[$i]}"
  done
  printf '\n'
  while true; do
    read -r -p "IP 주소 변경 (y: 변경 / Enter: 유지): " answer </dev/tty
    answer="$(trim "$answer")"
    [[ -z "$answer" || "$answer" == [yY] ]] && break
    printf 'y 또는 Enter만 입력할 수 있습니다.\n'
  done
  if [[ "$answer" == [yY] ]]; then
    printf '\n'
    prompt_targets
  fi
}

# 입력한 OS를 순서대로 처리합니다.
run_targets() {
  local cmd="$1"
  local total="${#TARGET_IDS[@]}"
  local n=1
  local i
  for i in "${!TARGET_IDS[@]}"; do
    if [[ "$cmd" == push ]]; then
      push_one "$n" "$total" "${TARGET_IDS[$i]}" "${TARGET_IPS[$i]}"
    else
      pull_one "$n" "$total" "${TARGET_IDS[$i]}" "${TARGET_IPS[$i]}"
    fi
    n=$((n + 1))
  done
  if [[ "$cmd" == push ]]; then
    printf '\n✓ 파일 전송 완료 (%s/%s)\n' "$total" "$total"
    printf '  각 인스턴스에 접속하여 캐시 수집 명령어를 실행하세요.\n'
  else
    printf '\n✓ 캐시 가져오기 완료 (%s/%s)\n' "$total" "$total"
  fi
}

[[ $# -eq 1 ]] || usage
cmd="$1"
case "$cmd" in
  push|pull) ;;
  *) usage ;;
esac

require_key
if [[ "$cmd" == push ]]; then
  printf '📦 수집용 파일 전송 (Push)\n\n'
  prompt_targets
  printf '\n▶ 수집용 파일 압축 중...\n'
  pack_src
  printf '  ✓ 완료 → packaging/.work/collect-src.tar.gz\n'
else
  printf '📥 캐시 가져오기 (Pull)\n\n'
  use_saved_or_prompt
fi
run_targets "$cmd"
