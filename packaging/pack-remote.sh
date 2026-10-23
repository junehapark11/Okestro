#!/bin/bash
# OS별 배포본을 만들어 해당 인스턴스로 보내는 스크립트
#
# 만들 OS는 하나, 여러 개, 또는 전체를 선택할 수 있습니다.
# 배포본은 로컬 WSL에서 만들고, 선택한 OS의 IP를 입력받아 홈 디렉터리로 보냅니다.
# 압축 해제와 실행 확인은 각 인스턴스에서 직접 합니다.
#
# 사용법:
#   bash packaging/pack-remote.sh
#   bash packaging/pack-remote.sh --quick
#   bash packaging/pack-remote.sh --send
#
# --quick 는 packaging/pack.sh 의 빠른 조립을 사용합니다.
# 애플리케이션 소스와 실행 스크립트만 바뀐 경우에 압축 파일을 다시 만듭니다.
# --send 는 오늘 만들어진 배포본을 전송만 합니다.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
KEY="${COLLECT_SSH_KEY:-$HOME/playwright-test-key.pem}"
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
  if [[ "$(id -u)" -eq 0 ]]; then
    die "sudo 없이 실행하세요. bash packaging/pack-remote.sh"
  fi
  [[ -f "$KEY" ]] || die "키 파일이 없습니다: $KEY"
}

# 배포본 파일 이름을 출력합니다. 날짜는 조립 당일 YYMMDD 입니다.
dist_name() {
  local id="$1" version="$2"
  printf 'ui-test-%s-x64-%s_%s.tar.gz\n' "$id" "$version" "$(date +%y%m%d)"
}

# package.json 버전을 출력합니다.
app_version() {
  local version
  version="$(awk -F'"' '/"version"/ {print $4; exit}' "$REPO/package.json")"
  [[ -n "$version" ]] || version="1.0.0"
  printf '%s\n' "$version"
}

# 진행 단계 제목을 출력합니다.
print_step() {
  printf '\n▶ [%s/%s] %s (%s)\n' "$1" "$2" "$3" "$4"
}

# 오류를 보여 준 뒤 입력 줄과 오류 줄을 지웁니다.
reject_input() {
  printf '  %s\n' "$1"
  sleep 1
  printf '\033[1A\033[2K\033[1A\033[2K'
}

# 메뉴에 표시할 OS 이름을 출력합니다.
os_label() {
  case "$1" in
    ubuntu22) printf '%s\n' "Ubuntu 22.04 LTS" ;;
    rocky8) printf '%s\n' "Rocky Linux 8" ;;
    rhel8) printf '%s\n' "RHEL 8" ;;
    sles15sp7) printf '%s\n' "SLES 15 SP7" ;;
  esac
}

# 만들 OS를 입력받습니다.
prompt_selection() {
  local line token id n ok
  local -a tokens=()
  local -A chosen=()
  printf '▸ 생성 대상 OS 선택\n'
  printf '여러 개 선택 시 공백으로 구분합니다.\n\n'
  n=1
  for id in "${BUNDLE_IDS[@]}"; do
    printf '%s) %s\n' "$n" "$(os_label "$id")"
    n=$((n + 1))
  done
  printf '5) 전체 OS\n\n'
  while true; do
    read -r -p "선택: " line </dev/tty
    line="$(trim "$line")"
    if [[ -z "$line" ]]; then
      reject_input "OS를 하나 이상 선택하세요."
      continue
    fi
    if [[ "$line" == 5 ]]; then
      TARGET_IDS=("${BUNDLE_IDS[@]}")
      return
    fi
    read -r -a tokens <<< "$line"
    chosen=()
    ok=1
    for token in "${tokens[@]}"; do
      case "$token" in
        5)
          ok=0
          break
          ;;
        1|2|3|4)
          id="${BUNDLE_IDS[$((token - 1))]}"
          ;;
        ubuntu22|rocky8|rhel8|sles15sp7)
          id="$token"
          ;;
        *)
          ok=0
          break
          ;;
      esac
      chosen["$id"]=1
    done
    if [[ "$ok" -ne 1 || ${#chosen[@]} -eq 0 ]]; then
      reject_input "번호 또는 묶음 ID를 입력하세요."
      continue
    fi
    TARGET_IDS=()
    for id in "${BUNDLE_IDS[@]}"; do
      if [[ -n "${chosen[$id]:-}" ]]; then
        TARGET_IDS+=("$id")
      fi
    done
    return 0
  done
}

# 선택한 OS의 IP를 입력받습니다.
prompt_ips() {
  local id ip label
  TARGET_IPS=()
  printf '▸ OS별 접속 정보 입력\n'
  printf '선택한 OS의 IP를 입력하세요.\n\n'
  for id in "${TARGET_IDS[@]}"; do
    printf -v label '%-10s IP: ' "$id"
    while true; do
      read -r -p "$label" ip </dev/tty
      ip="$(trim "$ip")"
      if [[ -z "$ip" ]]; then
        reject_input "IP를 입력하세요."
        continue
      fi
      valid_ipv4 "$ip" && break
      reject_input "올바른 IPv4 주소가 아닙니다. 다시 입력하세요."
    done
    TARGET_IPS+=("$ip")
  done
}

# 배포본을 만들어 인스턴스 홈으로 보냅니다.
ship_one() {
  local index="$1" total="$2" id="$3" ip="$4" version="$5"
  local user name tarball dir
  user="$(remote_user "$id")"
  name="$(dist_name "$id" "$version")"
  tarball="$SCRIPT_DIR/dist/$name"
  dir="ui-test-${id}-x64-${version}"
  print_step "$index" "$total" "$(os_label "$id")" "$ip"
  if [[ "$SEND" -eq 0 ]]; then
    if [[ "$QUICK" -eq 1 ]]; then
      bash "$SCRIPT_DIR/pack.sh" "$id" --quick
    else
      bash "$SCRIPT_DIR/pack.sh" "$id"
    fi
  fi
  [[ -s "$tarball" ]] || die "배포본이 없습니다: $tarball"
  printf '\n  · 인스턴스로 전송 중...\n'
  scp "${SSH_OPTS[@]}" "$tarball" "$user@$ip:~/$name"
  printf '\n  ✓ 전송 완료\n'
  printf '    경로: ~/%s\n' "$name"
  printf '\n  ▸ 배포본 실행 확인\n'
  printf '    ssh -i %s %s@%s\n' "$KEY" "$user" "$ip"
  printf '    sudo rm -rf ~/%s && tar -xzf ~/%s\n' "$dir" "$name"
  printf '    cd ~/%s\n' "$dir"
  printf '    ./run --self-check\n'
  printf '    ./run\n'
}

# Windows WSL(x64)에서만 배포본을 만듭니다.
require_wsl() {
  [[ "$(uname -s)" == "Linux" && "$(uname -m)" == "x86_64" ]] \
    || die "배포본 생성은 Windows WSL(x64)에서 실행하세요. 현재: $(uname -s) $(uname -m)"
}

QUICK=0
SEND=0
case "${1:-}" in
  "") ;;
  --quick) QUICK=1 ;;
  --send) SEND=1 ;;
  *) die "사용법: bash packaging/pack-remote.sh [--quick|--send]" ;;
esac

require_wsl
require_key
printf '📦 배포본 생성 및 전송\n\n'
prompt_selection
printf '\n'
prompt_ips

version="$(app_version)"
total="${#TARGET_IDS[@]}"
n=1
for i in "${!TARGET_IDS[@]}"; do
  ship_one "$n" "$total" "${TARGET_IDS[$i]}" "${TARGET_IPS[$i]}" "$version"
  if [[ "$n" -lt "$total" ]]; then
    printf '\n%s\n' '────────────────────────────────────────────────────────'
  fi
  n=$((n + 1))
done
printf '\n%s\n' '────────────────────────────────────────────────────────'
printf '\n✓ 배포본 전송 완료 (%s/%s)\n' "$total" "$total"
printf '  각 인스턴스에 접속하여 출력된 명령으로 실행을 확인하세요.\n'
