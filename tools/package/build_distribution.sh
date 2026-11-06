#!/bin/bash
# 사용자용 배포 폴더와 압축본을 생성한다.
# 사용: ./tools/package/build_distribution.sh [--with-image | --no-image] [출력 폴더]
#   --no-image     이미지 미포함 (기본). 이미지는 별도 배포
#   --with-image   이미지 포함. 로컬에 없으면 다운로드 후 SHA256 확인
# 옵션을 생략하고 터미널에서 실행하면 방식을 물어본다.

set -euo pipefail

SOURCE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE_NAME="bqa-ubuntu240403-bench-v7.qcow2"
IMAGE_URL="https://d2ak6qz565u48p.cloudfront.net/${IMAGE_NAME}"
IMAGE_SHA256="c1224b7966e0a59488ab59747e4d50ec223ac5e323a913c730bf0587bed2c248"
IMAGE_DIR="$SOURCE_ROOT/products/contrabass/config/image"
IMAGE_PATH="$IMAGE_DIR/$IMAGE_NAME"

# lib/VERSION의 첫 버전 줄을 읽어 배포 폴더명·압축명에 반영한다 (예: bqa-api-automation-v1.4.0)
VERSION="$(sed -n '/^[0-9]/p' "$SOURCE_ROOT/lib/VERSION" | head -1 \
  | sed 's/[[:space:]#].*//; s/^[[:space:]]*//; s/[[:space:]]*$//')"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "❌ lib/VERSION에서 버전을 읽을 수 없습니다: ${VERSION:-<empty>}" >&2
  exit 1
fi

WITH_IMAGE=""
DIST_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --with-image) WITH_IMAGE=1 ;;
    --no-image) WITH_IMAGE=0 ;;
    -h|--help)
      cat <<EOF
사용: ./tools/package/build_distribution.sh [--with-image | --no-image] [출력 폴더]

  --no-image     이미지 미포함 (기본). 이미지는 별도 배포
  --with-image   이미지 포함. 로컬에 없으면 다운로드 후 SHA256 확인
  출력 폴더      생략 시 dist/bqa-api-automation-v<버전>

옵션을 생략하고 터미널에서 실행하면 방식을 물어봅니다.
EOF
      exit 0
      ;;
    --) shift; DIST_ARG="${1:-}"; break ;;
    -*) echo "❌ 알 수 없는 옵션: $1" >&2; exit 1 ;;
    *) DIST_ARG="$1" ;;
  esac
  shift
done

DIST_ROOT="${DIST_ARG:-$SOURCE_ROOT/dist/bqa-api-automation-v${VERSION}}"
ARCHIVE="${DIST_ROOT}.tar.gz"

step() { echo "==> $*"; }

if [[ -z "$WITH_IMAGE" ]]; then
  if [[ -t 0 ]]; then
    echo ""
    echo "----------------------------------------------------"
    echo " 배포 방식을 선택하세요"
    echo "----------------------------------------------------"
    echo "  [1] 이미지 미포함  - 이미지는 별도 배포"
    echo "  [2] 이미지 포함    - 없으면 다운로드"
    echo ""
    read -r -p "  번호 입력 (Enter = 1): " choice
    case "${choice:-1}" in
      1) WITH_IMAGE=0 ;;
      2) WITH_IMAGE=1 ;;
      *) echo "❌ 1 또는 2를 입력하세요." >&2; exit 1 ;;
    esac
  else
    WITH_IMAGE=0
    step "비대화형 실행: 이미지 미포함 (포함하려면 --with-image)"
  fi
fi

echo ""
step "배포본 버전: v${VERSION}"
if [[ "$WITH_IMAGE" -eq 1 ]]; then
  step "배포 방식: 이미지 포함"
else
  step "배포 방식: 이미지 미포함 (별도 배포)"
fi

step "결과서 실행 파일 확인 (4개 플랫폼)"
for target in linux-amd64 linux-arm64 darwin-amd64 darwin-arm64; do
  for binary in report_xlsx_fill report_xlsx_merge; do
    path="$SOURCE_ROOT/tools/report/$target/$binary"
    if [[ ! -f "$path" ]]; then
      echo "❌ 결과서 실행 파일이 없습니다: $path" >&2
      echo "   먼저 tools/report/build.sh를 실행하세요." >&2
      exit 1
    fi
  done
done

image_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    echo "❌ sha256sum 또는 shasum이 필요합니다." >&2
    exit 1
  fi
}

ensure_contrabass_image() {
  mkdir -p "$IMAGE_DIR"
  if [[ -f "$IMAGE_PATH" ]] && [[ "$(image_sha256 "$IMAGE_PATH")" == "$IMAGE_SHA256" ]]; then
    step "CONTRABASS 이미지 확인: 기존 파일 사용"
    return
  fi
  if [[ -f "$IMAGE_PATH" ]]; then
    echo "⚠️ 기존 이미지의 SHA256이 일치하지 않아 다시 받습니다." >&2
    rm -f "$IMAGE_PATH"
  fi
  step "CONTRABASS 이미지 다운로드 (약 1GB)"
  local partial="${IMAGE_PATH}.partial"
  curl -fL --retry 3 --retry-delay 2 -o "$partial" "$IMAGE_URL" || {
    rm -f "$partial"
    echo "❌ 이미지 다운로드에 실패했습니다: $IMAGE_URL" >&2
    exit 1
  }
  mv -f "$partial" "$IMAGE_PATH"
  step "CONTRABASS 이미지 SHA256 확인"
  local got
  got="$(image_sha256 "$IMAGE_PATH")"
  if [[ "$got" != "$IMAGE_SHA256" ]]; then
    rm -f "$IMAGE_PATH"
    echo "❌ SHA256이 일치하지 않습니다." >&2
    echo "   기대: $IMAGE_SHA256" >&2
    echo "   실제: $got" >&2
    exit 1
  fi
}

if [[ "$WITH_IMAGE" -eq 1 ]]; then
  ensure_contrabass_image
fi

step "배포 폴더 초기화: $DIST_ROOT"
rm -rf "$DIST_ROOT" "$ARCHIVE"

# 여기부터 결과물을 만든다. 중간에 실패하거나 중단되면 불완전한 폴더와 압축 파일을 지운다.
BUILD_DONE=0
cleanup_on_exit() {
  local rc=$?
  if [[ "$BUILD_DONE" -ne 1 ]]; then
    echo "❌ 배포본 생성이 중단되어 불완전한 결과물을 삭제합니다." >&2
    rm -rf "$DIST_ROOT" "$ARCHIVE"
  fi
  exit "$rc"
}
trap cleanup_on_exit EXIT

mkdir -p \
  "$DIST_ROOT/.runtime" \
  "$DIST_ROOT/config/contrabass" \
  "$DIST_ROOT/config/viola" \
  "$DIST_ROOT/docs" \
  "$DIST_ROOT/logs" \
  "$DIST_ROOT/report/runs" \
  "$DIST_ROOT/report/output"

copy_tree() {
  local src="$1" dst="$2"
  mkdir -p "$dst"
  cp -a "$src/." "$dst/"
}

step "런타임 복사 (lib, products, report, tools, run.sh)"
copy_tree "$SOURCE_ROOT/lib" "$DIST_ROOT/.runtime/lib"
copy_tree "$SOURCE_ROOT/products" "$DIST_ROOT/.runtime/products"
copy_tree "$SOURCE_ROOT/report" "$DIST_ROOT/.runtime/report"
if [[ -d "$SOURCE_ROOT/tools" ]]; then
  mkdir -p "$DIST_ROOT/.runtime/tools"
  tar -C "$SOURCE_ROOT/tools" -cf - . | tar -C "$DIST_ROOT/.runtime/tools" -xf -
fi
cp -a "$SOURCE_ROOT/run.sh" "$DIST_ROOT/.runtime/run.sh"

# 사용자 데이터와 민감 정보는 런타임 복사본에서 제거한다.
step "런타임에서 사용자 데이터·민감 정보 제거"
rm -rf \
  "$DIST_ROOT/.runtime/logs" \
  "$DIST_ROOT/.runtime/report/runs" \
  "$DIST_ROOT/.runtime/report/output" \
  "$DIST_ROOT/.runtime/dist"
find "$DIST_ROOT/.runtime" -type f \( -name 'env.sh' -o -name 'cb_service_profile.env' -o -name '*.pem' -o -name '*.pfx' -o -name '*.log' \) -delete
find "$DIST_ROOT/.runtime/products" -path '*/config/ids/*' -type f -delete
# 이미지는 사용자 config/에만 두고 런타임 사본은 제거한다 (실행 시 CB_CONFIG_DIR/image를 사용)
find "$DIST_ROOT/.runtime/products" -path '*/config/image*/*' -type f -delete

copy_config() {
  local product="$1"
  local src="$SOURCE_ROOT/products/$product/config"
  local dst="$DIST_ROOT/config/$product"
  find "$src" -type f \
    ! -name 'env.sh' ! -name 'env_setup.sh' ! -name 'env_setup_guides.sh' \
    ! -name 'cb_service_profile.env' \
    ! -name '*.bak' ! -name '*.pem' ! -name '*.pfx' ! -name '*.log' \
    ! -path '*/ids/*' \
    -print0 | while IFS= read -r -d '' file; do
      local rel="${file#"$src"/}"
      # 미포함 배포에서는 CONTRABASS 디스크 이미지를 복사하지 않는다.
      if [[ "$WITH_IMAGE" -eq 0 && "$product" == "contrabass" && "$rel" == image/* ]]; then
        continue
      fi
      mkdir -p "$dst/$(dirname "$rel")"
      cp -a "$file" "$dst/$rel"
    done
}

if [[ "$WITH_IMAGE" -eq 1 ]]; then
  step "사용자 config 복사 (이미지 포함)"
else
  step "사용자 config 복사 (이미지 미포함)"
fi
copy_config contrabass
copy_config viola
if [[ "$WITH_IMAGE" -eq 0 ]]; then
  mkdir -p "$DIST_ROOT/config/contrabass/image"
fi

step "사용자 가이드 복사 (*-guide.md)"
find "$SOURCE_ROOT/docs" -maxdepth 1 -type f -name '*-guide.md' -exec cp -a {} "$DIST_ROOT/docs/" \;

step "실행 진입점 생성 (run.sh)"

cat > "$DIST_ROOT/run.sh" <<'EOF'
#!/bin/bash
# 사용자용 실행 진입점. 내부 구현은 .runtime에서 실행한다.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec env \
  AU_DATA_ROOT="$HERE" \
  AU_RUNTIME_ROOT="$HERE/.runtime" \
  AU_CONFIG_ROOT="$HERE/config" \
  AU_LOG_ROOT="$HERE/logs" \
  AU_RESULTS_ROOT="$HERE/report" \
  bash "$HERE/.runtime/run.sh" "$@"
EOF

chmod +x "$DIST_ROOT/run.sh" "$DIST_ROOT/.runtime/run.sh"
touch "$DIST_ROOT/logs/.gitkeep" "$DIST_ROOT/report/runs/.gitkeep" "$DIST_ROOT/report/output/.gitkeep"

if [[ "$WITH_IMAGE" -eq 1 ]]; then
  step "압축 중 (이미지 포함, 수 분 걸릴 수 있음)"
else
  step "압축 중"
fi
tar -C "$(dirname "$DIST_ROOT")" -czf "$ARCHIVE" "$(basename "$DIST_ROOT")"
echo ""
echo "✅ 사용자 배포본: $DIST_ROOT"
echo "✅ 압축 파일: $ARCHIVE ($(du -h "$ARCHIVE" | cut -f1))"
BUILD_DONE=1
