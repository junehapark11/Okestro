#!/bin/bash
# 이미 받아 둔 packaging/cache/<os>/ 로 tar.gz 를 만듭니다.
# 대상 OS를 부팅하지 않습니다. Windows WSL(x64)에서 실행합니다.
#
#   bash packaging/pack.sh ubuntu22
#   bash packaging/pack.sh rocky8
#   bash packaging/pack.sh rhel8
#   bash packaging/pack.sh sles15sp7
#
# --quick 는 애플리케이션 소스와 실행 스크립트만 다시 담습니다.
# 의존성, Node.js, OS 캐시가 바뀌었거나 전체 조립 이력이 없으면 실패합니다.
#   bash packaging/pack.sh ubuntu22 --quick
set -euo pipefail
SECONDS=0

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"

USAGE="사용법: bash packaging/pack.sh ubuntu22|rocky8|rhel8|sles15sp7 [--quick]"
BUNDLE_ID="${1:-}"
QUICK=0
case "${2:-}" in
  "") ;;
  --quick) QUICK=1 ;;
  *) die "$USAGE" ;;
esac
case "$BUNDLE_ID" in
  ubuntu22|rocky8|rhel8|sles15sp7) ;;
  *) die "$USAGE" ;;
esac

if [[ "$(uname -s)" != "Linux" || "$(uname -m)" != "x86_64" ]]; then
  die "패키지 조립은 Windows WSL(x64)에서 실행하세요. 현재: $(uname -s) $(uname -m)"
fi

CACHE="$SCRIPT_DIR/cache/$BUNDLE_ID"
[[ -d "$CACHE/syslib" && -f "$CACHE/meta.env" && -f "$CACHE/ca-bundle.crt" ]] || die "캐시가 완전하지 않습니다: $CACHE
syslib/, meta.env, ca-bundle.crt 가 필요합니다.
이 OS 에서 한 번만 수집하세요: sudo bash packaging/collect.sh
그 다음 packaging/cache/$BUNDLE_ID 를 이 저장소로 가져옵니다."

# shellcheck disable=SC1091
source "$CACHE/meta.env"

NODE_VERSION="${NODE_VERSION:-22.23.3}"
APP_VERSION="$(awk -F'"' '/"version"/ {print $4; exit}' "$REPO/package.json")"
[[ -n "$APP_VERSION" ]] || APP_VERSION="1.0.0"
BUILD_DATE="$(date +%y%m%d)"

WORK="$SCRIPT_DIR/.work/pack-$BUNDLE_ID"
DIST="$SCRIPT_DIR/dist"
BUNDLE="$DIST/ui-test-${BUNDLE_ID}-x64-${APP_VERSION}"
APP="$BUNDLE/app"
SYSLIB="$BUNDLE/runtime/syslib"
BROWSERS="$BUNDLE/runtime/browsers"
NODE="$BUNDLE/runtime/node/bin/node"
TOOLS="$BUNDLE/runtime/tools"
STAMP="$DIST/ui-test-${BUNDLE_ID}-x64-${APP_VERSION}.quick-stamp"

copy_app_tree() {
  # ./report/run·result(로컬 산출물)만 제외합니다. ./report 로만 제외하면 common/report 소스까지 빠집니다.
  # report/tc_template 은 통합 결과서 템플릿이므로 포함합니다.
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
    --exclude=./sample \
    --exclude=./.cursor \
    --exclude=./.vscode \
    --exclude=./.idea \
    --exclude=./test-results \
    --exclude=./playwright-report \
    --exclude=./blob-report \
    --exclude=./codegen-output \
    --exclude=./playwright/.cache \
    --exclude=./product/contrabass/docs \
    --exclude=./product/contrabass/AGENTS.md \
    --exclude=.DS_Store \
    --exclude=Thumbs.db \
    --exclude='*.log' \
    --exclude='*.tmp' \
    --exclude='*.temp' \
    -cf - . | tar -C "$APP" -xf -
  mkdir -p "$APP/product/contrabass/images"
  if [[ -f "$REPO/.env.example" ]]; then
    cp "$REPO/.env.example" "$APP/.env.example"
  fi
}

assert_app_tree() {
  local missing=0 rel envfile
  while IFS= read -r rel; do
    if [[ ! -f "$APP/$rel" ]]; then
      printf '패키지에 빠진 소스: %s\n' "$rel" >&2
      missing=1
    fi
  done < <(
    cd "$REPO"
    find common product -type f \
      ! -name '.env' \
      ! -name '.env.*' \
      ! -name '*.log' \
      ! -name '*.tmp' \
      ! -name '*.temp' \
      ! -name '.DS_Store' \
      ! -name 'Thumbs.db' \
      ! -path 'product/contrabass/images/*' \
      ! -path 'product/contrabass/docs' \
      ! -path 'product/contrabass/docs/*' \
      ! -path 'product/contrabass/AGENTS.md' \
      -print
    printf '%s\n' playwright.config.ts run.mjs package.json package-lock.json
  )
  [[ "$missing" -eq 0 ]] || die "테스트 소스가 패키지에서 빠졌습니다."
  [[ ! -e "$APP/.env" ]] || die "app/.env 가 패키지에 들어갔습니다."
  if compgen -G "$APP/.env.*" > /dev/null; then
    for envfile in "$APP"/.env.*; do
      [[ "$(basename "$envfile")" == .env.example ]] && continue
      die "app/.env.* 가 패키지에 들어갔습니다."
    done
  fi
  [[ ! -d "$APP/report/run" ]] || die "로컬 산출물 report/run 이 패키지에 들어갔습니다."
  [[ ! -d "$APP/report/result" ]] || die "로컬 산출물 report/result 가 패키지에 들어갔습니다."
  [[ ! -d "$APP/log" ]] || die "log 가 패키지에 들어갔습니다."
  [[ ! -d "$APP/packaging" ]] || die "packaging 소스가 패키지에 들어갔습니다."
  if find "$APP/product/contrabass/images" -type f -print -quit | grep -q .; then
    die "로컬 이미지가 패키지에 들어갔습니다."
  fi
  [[ ! -d "$APP/sample" ]] || die "sample 이 패키지에 들어갔습니다."
  [[ ! -d "$APP/.cursor" ]] || die ".cursor 가 패키지에 들어갔습니다."
  [[ ! -d "$APP/product/contrabass/docs" ]] || die "로컬 문서가 패키지에 들어갔습니다."
  [[ ! -f "$APP/product/contrabass/AGENTS.md" ]] || die "로컬 문서가 패키지에 들어갔습니다."
}

install_launchers() {
  mkdir -p "$BUNDLE/bin"
  cp "$SCRIPT_DIR/launcher/ui-test" "$BUNDLE/bin/ui-test"
  cp "$SCRIPT_DIR/launcher/self-check.cjs" "$BUNDLE/bin/self-check.cjs"
  cp "$SCRIPT_DIR/launcher/run" "$BUNDLE/run"
  cp "$SCRIPT_DIR/launcher/README.txt" "$BUNDLE/README.txt"
  chmod +x "$BUNDLE/bin/ui-test" "$BUNDLE/run"
}

write_meta() {
  {
    printf 'BUNDLE_ID=%q\n' "$BUNDLE_ID"
    printf 'BUNDLED_LIBC=%q\n' "$BUNDLED_LIBC"
    printf 'HOST_GLIBC=%q\n' "$HOST_GLIBC"
    printf 'CHROME_GLIBC=%q\n' "$CHROME_GLIBC"
    printf 'NODE_VERSION=%q\n' "$NODE_VERSION"
    printf 'APP_VERSION=%q\n' "$APP_VERSION"
    printf 'SOURCE_OS=%q\n' "$SOURCE_OS"
  } > "$BUNDLE/runtime/meta.env"
}

format_elapsed() {
  local elapsed="$1"
  local hours minutes seconds
  hours=$((elapsed / 3600))
  minutes=$(((elapsed % 3600) / 60))
  seconds=$((elapsed % 60))
  if [[ "$hours" -gt 0 ]]; then
    printf '%d시간 %d분 %d초\n' "$hours" "$minutes" "$seconds"
  elif [[ "$minutes" -gt 0 ]]; then
    printf '%d분 %d초\n' "$minutes" "$seconds"
  else
    printf '%d초\n' "$seconds"
  fi
}

write_tarball() {
  local tarball partial installed_bytes installed_mb archive_bytes archive_mb elapsed
  tarball="$DIST/ui-test-${BUNDLE_ID}-x64-${APP_VERSION}_${BUILD_DATE}.tar.gz"
  partial="${tarball}.partial"
  printf '\n  · 배포본 압축 중...\n'
  rm -f "$partial"
  tar -C "$DIST" -czf "$partial" "$(basename "$BUNDLE")"
  mv -f "$partial" "$tarball"
  rm -rf "$WORK"
  installed_bytes="$(du -sb "$BUNDLE" | awk '{print $1}')"
  installed_mb="$((installed_bytes / 1024 / 1024))"
  archive_bytes="$(du -sb "$tarball" | awk '{print $1}')"
  archive_mb="$((archive_bytes / 1024 / 1024))"
  elapsed="$(format_elapsed "$SECONDS")"
  printf '  ✓ 배포본 생성 완료\n'
  printf '    파일: %s\n' "$(basename "$tarball")"
  printf '    크기: %s MB (압축) / 약 %s MB (압축 해제)\n' "$archive_mb" "$installed_mb"
  printf '    소요: %s\n' "$elapsed"
}

# 빠른 조립은 이 지문이 같을 때만 허용합니다. 배포 폴더 밖이라 압축 파일에는 들어가지 않습니다.
runtime_stamp() {
  local lock_hash cache_hash
  [[ -f "$REPO/package-lock.json" ]] || die "package-lock.json 이 없습니다."
  lock_hash="$(sha256sum "$REPO/package-lock.json" | awk '{print $1}')"
  cache_hash="$(
    {
      cat "$CACHE/meta.env"
      find "$CACHE/syslib" -type f -printf '%P %s\n' | LC_ALL=C sort
    } | sha256sum | awk '{print $1}'
  )"
  printf 'NODE_VERSION=%s\nLOCK=%s\nCACHE=%s\n' "$NODE_VERSION" "$lock_hash" "$cache_hash"
}

write_stamp() {
  local partial="${STAMP}.partial"
  mkdir -p "$DIST"
  runtime_stamp > "$partial"
  mv -f "$partial" "$STAMP"
}

quick_pack() {
  local current
  [[ -d "$BUNDLE" && -d "$APP/node_modules" && -x "$NODE" && -d "$SYSLIB" && -f "$BUNDLE/runtime/certs/ca-bundle.crt" ]] \
    || die "빠른 조립에 필요한 배포 폴더가 없습니다. 먼저 전체 조립을 실행하세요: bash packaging/pack.sh $BUNDLE_ID"
  [[ -n "$(chrome_binary || true)" ]] \
    || die "빠른 조립에 필요한 Chromium이 없습니다. 먼저 전체 조립을 실행하세요: bash packaging/pack.sh $BUNDLE_ID"
  [[ -f "$STAMP" ]] \
    || die "빠른 조립은 같은 버전을 한 번 전체 조립한 뒤에 사용할 수 있습니다: bash packaging/pack.sh $BUNDLE_ID"
  current="$(runtime_stamp)"
  [[ "$current" == "$(cat "$STAMP")" ]] \
    || die "의존성, Node.js, OS 캐시 중 하나가 바뀌었습니다. 전체 조립을 실행하세요: bash packaging/pack.sh $BUNDLE_ID"

  printf '\n  · 소스와 실행 스크립트만 다시 담는 중...\n'
  find "$APP" -mindepth 1 -maxdepth 1 ! -name node_modules -exec rm -rf {} +
  copy_app_tree
  printf '  ✓ 애플리케이션 복사\n'
  assert_app_tree
  printf '  ✓ 테스트 소스 확인\n'
  install_launchers
  write_tarball
}

if [[ "$QUICK" -eq 1 ]]; then
  quick_pack
  exit 0
fi

command -v curl >/dev/null 2>&1 || die "이 조립 PC에 curl 이 필요합니다."

PATCHELF_VERSION="0.18.0"
patchelf_dir="$SCRIPT_DIR/cache/downloads/patchelf-${PATCHELF_VERSION}"
if [[ ! -x "$patchelf_dir/bin/patchelf" ]]; then
  printf '  · patchelf %s 받는 중...\n' "$PATCHELF_VERSION"
  mkdir -p "$patchelf_dir"
  curl -fsSL --retry 3 -o "$patchelf_dir.tar.gz" \
    "https://github.com/NixOS/patchelf/releases/download/${PATCHELF_VERSION}/patchelf-${PATCHELF_VERSION}-x86_64.tar.gz"
  tar -C "$patchelf_dir" -xzf "$patchelf_dir.tar.gz"
fi
export PATH="$patchelf_dir/bin:$PATH"
patchelf --version >/dev/null 2>&1 || die "patchelf 를 준비하지 못했습니다."

printf '\n  · OS별 캐시를 이용한 패키지 조립 중...\n'
rm -rf "$WORK" "$BUNDLE"
mkdir -p "$WORK" "$SYSLIB" "$BROWSERS" "$TOOLS" "$APP" "$BUNDLE/runtime/fonts" "$BUNDLE/runtime/certs" "$BUNDLE/bin" "$BUNDLE/var"

cp -a "$CACHE/syslib/." "$SYSLIB/"
cp "$CACHE/ca-bundle.crt" "$BUNDLE/runtime/certs/ca-bundle.crt"
printf '  ✓ OS 캐시 반영 (glibc %s)\n' "$HOST_GLIBC"

download_dir="$SCRIPT_DIR/cache/downloads"
mkdir -p "$download_dir"
node_tar="$download_dir/node-v${NODE_VERSION}-linux-x64.tar.xz"
if [[ ! -s "$node_tar" ]]; then
  printf '  · Node.js %s 받는 중...\n' "$NODE_VERSION"
  curl -fsSL --retry 3 -o "$node_tar" \
    "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz"
fi
tar -C "$WORK" -xJf "$node_tar"
mv "$WORK/node-v${NODE_VERSION}-linux-x64" "$BUNDLE/runtime/node"
export PATH="$BUNDLE/runtime/node/bin:$PATH"

copy_app_tree
printf '  ✓ 애플리케이션 복사\n'
assert_app_tree
printf '  ✓ 테스트 소스 확인\n'
printf '\n  · npm 의존성 설치 및 Chromium 다운로드 중...\n'
export npm_config_cache="$WORK/npm-cache"
export PLAYWRIGHT_BROWSERS_PATH="$BROWSERS"
export PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1
(
  cd "$APP"
  "$BUNDLE/runtime/node/bin/npm" ci --include=dev
  "$NODE" node_modules/@playwright/test/cli.js install --only-shell chromium
  "$NODE" node_modules/@playwright/test/cli.js install ffmpeg
)
printf '  ✓ npm 의존성 설치 및 Chromium 다운로드 완료\n'

chrome_bin="$(chrome_binary || true)"
[[ -n "$chrome_bin" ]] || die "Chromium 실행 파일을 찾지 못했습니다."
CHROME_GLIBC="$(max_glibc "$chrome_bin")"

if version_gt "$CHROME_GLIBC" "$HOST_GLIBC" && [[ "${BUNDLED_LIBC:-0}" != 1 ]]; then
  die "이 Chromium 은 glibc ${CHROME_GLIBC} 이 필요한데, ${BUNDLE_ID} 캐시는 ${HOST_GLIBC} 입니다. 해당 OS에서 collect.sh 를 다시 실행해 캐시를 갱신하세요."
fi
printf '\n  ✓ Chromium 호환성 확인 (GLIBC_%s / glibc %s)\n' "$CHROME_GLIBC" "$HOST_GLIBC"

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
  printf '  · 한글 폰트 받는 중...\n'
  curl -fL --retry 3 -o "$cached_font" \
    "https://github.com/google/fonts/raw/main/ofl/notosanskr/NotoSansKR%5Bwght%5D.ttf" \
    || curl -fL --retry 3 -o "$cached_font" \
      "https://cdn.jsdelivr.net/gh/google/fonts@main/ofl/notosanskr/NotoSansKR%5Bwght%5D.ttf"
fi
[[ -s "$cached_font" ]] || die "한글 폰트를 받지 못했습니다."
cp "$cached_font" "$font_file"

[[ -f "$BUNDLE/runtime/certs/ca-bundle.crt" ]] || die "CA 묶음이 없습니다."

install_launchers
write_meta
write_tarball
write_stamp
