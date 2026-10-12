#!/bin/bash
# 이미 받아 둔 packaging/cache/<os>/ 로 tar.gz 를 만듭니다.
# 대상 OS를 부팅하지 않습니다. Linux x64 한 대에서 실행합니다. WSL 도 됩니다.
#
#   bash packaging/pack.sh ubuntu22
#   bash packaging/pack.sh rocky8
#   bash packaging/pack.sh rhel8
#   bash packaging/pack.sh sles15sp7
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"

BUNDLE_ID="${1:-}"
case "$BUNDLE_ID" in
  ubuntu22|rocky8|rhel8|sles15sp7) ;;
  *)
    die "사용법: bash packaging/pack.sh ubuntu22|rocky8|rhel8|sles15sp7"
    ;;
esac

if [[ "$(uname -s)" != "Linux" || "$(uname -m)" != "x86_64" ]]; then
  die "패키지 조립은 Linux x64 에서 합니다. Windows 에서는 WSL 에서 실행하세요. 현재: $(uname -s) $(uname -m)"
fi

CACHE="$SCRIPT_DIR/cache/$BUNDLE_ID"
[[ -d "$CACHE/syslib" && -f "$CACHE/meta.env" ]] || die "캐시가 없습니다: $CACHE
이 OS 에서 한 번만 수집하세요: sudo bash packaging/collect.sh
그 다음 packaging/cache/$BUNDLE_ID 를 이 저장소로 가져옵니다."

# shellcheck disable=SC1091
source "$CACHE/meta.env"
command -v curl >/dev/null 2>&1 || die "이 조립 PC에 curl 이 필요합니다."

PATCHELF_VERSION="0.18.0"
patchelf_dir="$SCRIPT_DIR/cache/downloads/patchelf-${PATCHELF_VERSION}"
if [[ ! -x "$patchelf_dir/bin/patchelf" ]]; then
  log "patchelf ${PATCHELF_VERSION} 정적 바이너리 받는 중"
  mkdir -p "$patchelf_dir"
  curl -fsSL --retry 3 -o "$patchelf_dir.tar.gz" \
    "https://github.com/NixOS/patchelf/releases/download/${PATCHELF_VERSION}/patchelf-${PATCHELF_VERSION}-x86_64.tar.gz"
  tar -C "$patchelf_dir" -xzf "$patchelf_dir.tar.gz"
fi
export PATH="$patchelf_dir/bin:$PATH"
patchelf --version >/dev/null 2>&1 || die "patchelf 를 준비하지 못했습니다."

NODE_VERSION="${NODE_VERSION:-22.23.3}"
APP_VERSION="$(awk -F'"' '/"version"/ {print $4; exit}' "$REPO/package.json")"
[[ -n "$APP_VERSION" ]] || APP_VERSION="1.0.0"

WORK="$SCRIPT_DIR/.work/pack-$BUNDLE_ID"
DIST="$SCRIPT_DIR/dist"
BUNDLE="$DIST/ui-test-${BUNDLE_ID}-x64-${APP_VERSION}"
APP="$BUNDLE/app"
SYSLIB="$BUNDLE/runtime/syslib"
BROWSERS="$BUNDLE/runtime/browsers"
NODE="$BUNDLE/runtime/node/bin/node"
TOOLS="$BUNDLE/runtime/tools"

log "캐시로 패키지 조립: $BUNDLE_ID (수집 OS glibc $HOST_GLIBC)"
rm -rf "$WORK" "$BUNDLE"
mkdir -p "$WORK" "$SYSLIB" "$BROWSERS" "$TOOLS" "$APP" "$BUNDLE/runtime/fonts" "$BUNDLE/runtime/certs" "$BUNDLE/bin" "$BUNDLE/var"

cp -a "$CACHE/syslib/." "$SYSLIB/"
if [[ -f "$CACHE/ca-bundle.crt" ]]; then
  cp "$CACHE/ca-bundle.crt" "$BUNDLE/runtime/certs/ca-bundle.crt"
fi

download_dir="$SCRIPT_DIR/cache/downloads"
mkdir -p "$download_dir"
node_tar="$download_dir/node-v${NODE_VERSION}-linux-x64.tar.xz"
if [[ ! -s "$node_tar" ]]; then
  log "Node.js ${NODE_VERSION} 받는 중"
  curl -fsSL --retry 3 -o "$node_tar" \
    "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz"
fi
tar -C "$WORK" -xJf "$node_tar"
mv "$WORK/node-v${NODE_VERSION}-linux-x64" "$BUNDLE/runtime/node"
export PATH="$BUNDLE/runtime/node/bin:$PATH"

log "애플리케이션 복사"
# 이름은 report 로만 제외하면 common/report 소스까지 빠집니다.
# 슬래시가 있는 ./report 는 저장소 맨 위의 결과 폴더만 맞습니다.
tar -C "$REPO" \
  --exclude=./.git \
  --exclude=./node_modules \
  --exclude=./report \
  --exclude=./log \
  --exclude=./.playwright \
  --exclude=./packaging \
  --exclude=./product/contrabass/images \
  --exclude=./.env \
  --exclude=./.env.* \
  -cf - . | tar -C "$APP" -xf -
mkdir -p "$APP/product/contrabass/images"

log "테스트 소스가 빠지지 않았는지 확인"
missing=0
while IFS= read -r rel; do
  if [[ ! -f "$APP/$rel" ]]; then
    printf '패키지에 빠진 소스: %s\n' "$rel" >&2
    missing=1
  fi
done < <(
  cd "$REPO"
  find common product -type f \
    ! -name '.env' \
    ! -path 'product/contrabass/images/*' \
    -print
  printf '%s\n' playwright.config.ts run.mjs package.json package-lock.json
)
[[ "$missing" -eq 0 ]] || die "테스트 소스가 패키지에서 빠졌습니다."
[[ ! -e "$APP/.env" ]] || die "app/.env 가 패키지에 들어갔습니다."
if compgen -G "$APP/.env.*" > /dev/null; then
  die "app/.env.* 가 패키지에 들어갔습니다."
fi
[[ ! -d "$APP/report" ]] || die "결과 폴더 report 가 패키지에 들어갔습니다."
[[ ! -d "$APP/log" ]] || die "log 가 패키지에 들어갔습니다."
[[ ! -d "$APP/packaging" ]] || die "packaging 소스가 패키지에 들어갔습니다."
if find "$APP/product/contrabass/images" -type f -print -quit | grep -q .; then
  die "로컬 이미지가 패키지에 들어갔습니다."
fi

log "npm ci 와 브라우저 수신"
export npm_config_cache="$WORK/npm-cache"
export PLAYWRIGHT_BROWSERS_PATH="$BROWSERS"
export PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1
(
  cd "$APP"
  "$BUNDLE/runtime/node/bin/npm" ci --include=dev
  "$NODE" node_modules/@playwright/test/cli.js install --only-shell chromium
  "$NODE" node_modules/@playwright/test/cli.js install ffmpeg
)

chrome_bin="$(chrome_binary || true)"
[[ -n "$chrome_bin" ]] || die "Chromium 실행 파일을 찾지 못했습니다."
CHROME_GLIBC="$(max_glibc "$chrome_bin")"
log "Chromium GLIBC_${CHROME_GLIBC}, 캐시 OS glibc ${HOST_GLIBC}"

if version_gt "$CHROME_GLIBC" "$HOST_GLIBC" && [[ "${BUNDLED_LIBC:-0}" != 1 ]]; then
  die "이 Chromium 은 glibc ${CHROME_GLIBC} 이 필요한데, ${BUNDLE_ID} 캐시는 ${HOST_GLIBC} 입니다. 해당 OS에서 collect.sh 를 다시 실행해 캐시를 갱신하세요."
fi

patch_bundle_rpath

: > "$BUNDLE/runtime/need-interpreter.txt"
if [[ "${BUNDLED_LIBC:-0}" == 1 ]]; then
  interp="$SYSLIB/ld-linux-x86-64.so.2"
  [[ -f "$interp" ]] || die "캐시에 Ubuntu 동적 링커가 없습니다. ${BUNDLE_ID} 에서 collect.sh 를 다시 실행하세요."
  while IFS= read -r bin; do
    "$NODE" "$SCRIPT_DIR/lib/elf.cjs" dynamic "$bin" || continue
    need="$(max_glibc "$bin")"
    if version_gt "$need" "$HOST_GLIBC"; then
      patchelf --set-interpreter "$interp" "$bin"
      printf '%s\n' "${bin#"$BUNDLE/"}" >> "$BUNDLE/runtime/need-interpreter.txt"
    fi
  done < <(browser_executables)
fi

cp -L "$(command -v patchelf)" "$TOOLS/patchelf"
chmod +x "$TOOLS/patchelf"
mkdir -p "$TOOLS/lib"
ldd "$TOOLS/patchelf" > "$WORK/patchelf.ldd" 2>/dev/null || true
while IFS= read -r line; do
  [[ "$line" == *"=>"* ]] || continue
  soname="$(awk '{print $1}' <<< "$line")"
  path="$(awk '{print $3}' <<< "$line")"
  [[ "$path" == /* && -f "$path" ]] || continue
  is_glibc_core "$soname" && continue
  cp -L "$path" "$TOOLS/lib/$soname"
done < "$WORK/patchelf.ldd"

font_file="$BUNDLE/runtime/fonts/NotoSansKR-VF.ttf"
cached_font="$download_dir/NotoSansKR-VF.ttf"
if [[ ! -s "$cached_font" ]]; then
  curl -fL --retry 3 -o "$cached_font" \
    "https://github.com/google/fonts/raw/main/ofl/notosanskr/NotoSansKR%5Bwght%5D.ttf" \
    || curl -fL --retry 3 -o "$cached_font" \
      "https://cdn.jsdelivr.net/gh/google/fonts@main/ofl/notosanskr/NotoSansKR%5Bwght%5D.ttf"
fi
[[ -s "$cached_font" ]] || die "한글 폰트를 받지 못했습니다."
cp "$cached_font" "$font_file"

if [[ ! -f "$BUNDLE/runtime/certs/ca-bundle.crt" ]]; then
  for candidate in \
    /etc/ssl/certs/ca-certificates.crt \
    /etc/pki/tls/certs/ca-bundle.crt \
    /etc/ssl/ca-bundle.pem
  do
    if [[ -f "$candidate" ]]; then
      cp "$candidate" "$BUNDLE/runtime/certs/ca-bundle.crt"
      break
    fi
  done
fi
[[ -f "$BUNDLE/runtime/certs/ca-bundle.crt" ]] || die "CA 묶음이 없습니다."

cp "$SCRIPT_DIR/launcher/ui-test" "$BUNDLE/bin/ui-test"
cp "$SCRIPT_DIR/launcher/self-check.cjs" "$BUNDLE/bin/self-check.cjs"
cp "$SCRIPT_DIR/launcher/run" "$BUNDLE/run"
cp "$SCRIPT_DIR/launcher/README.txt" "$BUNDLE/README.txt"
chmod +x "$BUNDLE/bin/ui-test" "$BUNDLE/run"

{
  printf 'BUNDLE_ID=%q\n' "$BUNDLE_ID"
  printf 'BUNDLED_LIBC=%q\n' "$BUNDLED_LIBC"
  printf 'HOST_GLIBC=%q\n' "$HOST_GLIBC"
  printf 'CHROME_GLIBC=%q\n' "$CHROME_GLIBC"
  printf 'NODE_VERSION=%q\n' "$NODE_VERSION"
  printf 'APP_VERSION=%q\n' "$APP_VERSION"
  printf 'SOURCE_OS=%q\n' "$SOURCE_OS"
} > "$BUNDLE/runtime/meta.env"

tarball="$DIST/ui-test-${BUNDLE_ID}-x64-${APP_VERSION}.tar.gz"
tar -C "$DIST" -czf "$tarball" "$(basename "$BUNDLE")"
rm -rf "$WORK"

installed_bytes="$(du -sb "$BUNDLE" | awk '{print $1}')"
installed_mb="$((installed_bytes / 1024 / 1024))"
log "완료: $tarball"
printf '설치 크기 약 %s MB\n' "$installed_mb"
printf '테스트할 OS로 이 파일만 옮깁니다.\n  tar -xzf %s\n  cd %s\n  ./run --self-check\n  ./run\n' \
  "$(basename "$tarball")" "$(basename "$BUNDLE")"
