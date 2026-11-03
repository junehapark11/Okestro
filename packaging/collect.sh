#!/bin/bash
# 대상 OS에서 공유 라이브러리를 한 번만 모아 packaging/cache/<os>/ 에 저장합니다.
# 앱이 바뀔 때마다 이 스크립트를 다시 실행하지 않습니다.
# 이후 패키지는 Windows WSL에서 packaging/pack.sh 로 만듭니다.
#
#   sudo bash packaging/collect.sh
#
# 캐시를 로컬로 가져온 뒤:
#   bash packaging/pack.sh ubuntu22
#   bash packaging/pack.sh rocky8
#   bash packaging/pack.sh rhel8
#   bash packaging/pack.sh sles15sp7
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"

if [[ "$(id -u)" -ne 0 ]]; then
  die "sudo bash packaging/collect.sh 로 실행하세요. 패키지 파일을 받는 데 루트가 필요합니다."
fi

if [[ "$(uname -m)" != "x86_64" ]]; then
  die "x86_64 에서만 수집합니다. 현재: $(uname -m)"
fi

[[ -f /etc/os-release ]] || die "/etc/os-release 가 없습니다."
# shellcheck disable=SC1091
source /etc/os-release

HOST_GLIBC="$(getconf GNU_LIBC_VERSION | awk '{print $2}')"
MAJOR="${VERSION_ID%%.*}"
BUNDLE_ID=""
PM=""
DEP_FILE=""

case "$ID" in
  ubuntu)
    [[ "$VERSION_ID" == "22.04" ]] || die "Ubuntu 22.04 에서만 ubuntu22 번들을 만듭니다. 현재: $VERSION_ID"
    BUNDLE_ID="ubuntu22"
    PM="apt"
    DEP_FILE="$SCRIPT_DIR/deps/ubuntu22.txt"
    ;;
  rocky)
    [[ "$MAJOR" == "8" ]] || die "Rocky 8 에서만 rocky8 라이브러리를 받습니다. 현재: $PRETTY_NAME"
    BUNDLE_ID="rocky8"
    PM="dnf"
    DEP_FILE="$SCRIPT_DIR/deps/rocky8-rhel8.txt"
    ;;
  rhel)
    [[ "$MAJOR" == "8" ]] || die "RHEL 8 에서만 rhel8 라이브러리를 받습니다. 현재: $PRETTY_NAME"
    BUNDLE_ID="rhel8"
    PM="dnf"
    DEP_FILE="$SCRIPT_DIR/deps/rocky8-rhel8.txt"
    ;;
  sles|sles_sap)
    [[ "$VERSION_ID" == "15.7" ]] || die "SLES 15 SP7 에서만 sles15sp7 번들을 만듭니다. 현재: $PRETTY_NAME"
    BUNDLE_ID="sles15sp7"
    PM="zypper"
    DEP_FILE="$SCRIPT_DIR/deps/sles15sp7.txt"
    ;;
  *)
    die "지원하지 않는 OS 입니다: $PRETTY_NAME"
    ;;
esac

NODE_VERSION="${NODE_VERSION:-22.23.3}"
APP_VERSION="$(awk -F'"' '/"version"/ {print $4; exit}' "$REPO/package.json")"
[[ -n "$APP_VERSION" ]] || APP_VERSION="1.0.0"

WORK="$SCRIPT_DIR/.work/$BUNDLE_ID"
APP="$WORK/app"
SYSLIB="$WORK/syslib"
BROWSERS="$WORK/browsers"
STAGING="$WORK/staging"
DEBDIR="$WORK/debs"
RPMDIR="$WORK/rpms"
NODE="$WORK/node/bin/node"

for tool in curl tar gzip; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool 이 없습니다. 이 스크립트는 패키지를 설치하지 않습니다."
done
log "패키지 목록만 갱신합니다. 설치된 패키지는 바꾸지 않습니다."
case "$PM" in
  apt)
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    ;;
  dnf)
    dnf makecache
    ;;
  zypper)
    zypper --non-interactive refresh
    ;;
esac

log "$PRETTY_NAME / glibc $HOST_GLIBC / $BUNDLE_ID 라이브러리 수집"
rm -rf "$WORK"
mkdir -p "$WORK" "$DEBDIR" "$RPMDIR" "$STAGING" "$SYSLIB" "$BROWSERS" "$APP"

log "필요한 라이브러리 목록을 알기 위해 Chromium 을 임시로 받습니다."
node_tar="$WORK/node.tar.xz"
curl -fsSL --retry 3 -o "$node_tar" \
  "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz"
tar -C "$WORK" -xJf "$node_tar"
mv "$WORK/node-v${NODE_VERSION}-linux-x64" "$WORK/node"
export PATH="$WORK/node/bin:$PATH"
"$NODE" -p "process.version + ' ' + process.arch" || die "이 OS에서 Node.js 가 실행되지 않습니다."

log "애플리케이션 복사"
# ./report/run·result 만 제외합니다. ./report 로만 제외하면 common/report 소스까지 빠집니다.
tar -C "$REPO" \
  --exclude=./.git \
  --exclude=./node_modules \
  --exclude=./report/run \
  --exclude=./report/result \
  --exclude=./log \
  --exclude=./.playwright \
  --exclude=./packaging \
  --exclude=./product/contrabass/images \
  --exclude=./.env \
  --exclude=./.env.* \
  -cf - . | tar -C "$APP" -xf -

export npm_config_cache="$WORK/npm-cache"
export PLAYWRIGHT_BROWSERS_PATH="$BROWSERS"
export PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1
(
  cd "$APP"
  "$WORK/node/bin/npm" ci --include=dev
  "$NODE" node_modules/@playwright/test/cli.js install --only-shell chromium
  "$NODE" node_modules/@playwright/test/cli.js install ffmpeg
)

log "브라우저가 요구하는 glibc 확인"
chrome_bin="$(chrome_binary || true)"
[[ -n "$chrome_bin" ]] || die "Chromium 실행 파일을 찾지 못했습니다."
CHROME_GLIBC="$(max_glibc "$chrome_bin")"
log "Chromium GLIBC_${CHROME_GLIBC}, 호스트 glibc ${HOST_GLIBC}"

log "공유 라이브러리 패키지를 받아 스테이징 디렉터리에 풉니다."
while IFS= read -r spec; do
  download_spec "$spec" || die "의존성 패키지를 받지 못했습니다: $spec"
done < <(read_dep_specs "$DEP_FILE")
if [[ "$PM" == "apt" ]] && ! compgen -G "$DEBDIR/*.deb" > /dev/null; then
  mkdir -p "$DEBDIR"
  cp -n /var/cache/apt/archives/*.deb "$DEBDIR"/ 2>/dev/null || true
fi
extract_downloaded_packages
[[ -n "${STAGING_LIBPATH:-}" ]] || die "스테이징 디렉터리에서 공유 라이브러리를 찾지 못했습니다."

collect_shared_libs

BUNDLED_LIBC=0
if version_gt "$CHROME_GLIBC" "$HOST_GLIBC"; then
  log "호스트 glibc 버전이 Chromium 실행 요구사항보다 낮습니다."
  fetch_ubuntu_runtime
  BUNDLED_LIBC=1
fi

cache="$SCRIPT_DIR/cache/$BUNDLE_ID"
rm -rf "$cache"
mkdir -p "$cache"
cp -a "$SYSLIB" "$cache/syslib"
ca_src=""
for candidate in \
  /etc/ssl/certs/ca-certificates.crt \
  /etc/pki/tls/certs/ca-bundle.crt \
  /etc/ssl/ca-bundle.pem
do
  if [[ -f "$candidate" ]]; then
    ca_src="$candidate"
    break
  fi
done
[[ -n "$ca_src" ]] || die "CA 묶음을 찾지 못했습니다."
cp "$ca_src" "$cache/ca-bundle.crt"
{
  printf 'BUNDLE_ID=%q\n' "$BUNDLE_ID"
  printf 'BUNDLED_LIBC=%q\n' "$BUNDLED_LIBC"
  printf 'HOST_GLIBC=%q\n' "$HOST_GLIBC"
  printf 'SOURCE_OS=%q\n' "$PRETTY_NAME"
} > "$cache/meta.env"

if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
  chown -R "$SUDO_USER:$SUDO_USER" "$SCRIPT_DIR/cache"
fi

log "수집 완료: $cache"
printf '이 폴더를 로컬 저장소의 packaging/cache/%s 로 가져오세요.\n' "$BUNDLE_ID"
printf 'tar 는 로컬에서 만듭니다: bash packaging/pack.sh %s\n' "$BUNDLE_ID"
rm -rf "$WORK"
