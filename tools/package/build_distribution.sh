#!/bin/bash
# 사용자용 배포 폴더와 압축본을 생성한다.
# 사용: ./tools/package/build_distribution.sh

set -euo pipefail

SOURCE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DIST_ROOT="${1:-$SOURCE_ROOT/dist/automation-unified-user}"
ARCHIVE="${DIST_ROOT}.tar.gz"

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

rm -rf "$DIST_ROOT"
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

copy_tree "$SOURCE_ROOT/lib" "$DIST_ROOT/.runtime/lib"
copy_tree "$SOURCE_ROOT/products" "$DIST_ROOT/.runtime/products"
copy_tree "$SOURCE_ROOT/report" "$DIST_ROOT/.runtime/report"
if [[ -d "$SOURCE_ROOT/tools" ]]; then
  mkdir -p "$DIST_ROOT/.runtime/tools"
  tar -C "$SOURCE_ROOT/tools" -cf - . | tar -C "$DIST_ROOT/.runtime/tools" -xf -
fi
cp -a "$SOURCE_ROOT/run.sh" "$DIST_ROOT/.runtime/run.sh"

# 사용자 데이터와 민감 정보는 런타임 복사본에서 제거한다.
rm -rf \
  "$DIST_ROOT/.runtime/logs" \
  "$DIST_ROOT/.runtime/report/runs" \
  "$DIST_ROOT/.runtime/report/output" \
  "$DIST_ROOT/.runtime/dist"
find "$DIST_ROOT/.runtime" -type f \( -name 'env.sh' -o -name 'cb_service_profile.env' -o -name '*.pem' -o -name '*.pfx' -o -name '*.log' \) -delete
find "$DIST_ROOT/.runtime/products" -path '*/config/ids/*' -type f -delete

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
      mkdir -p "$dst/$(dirname "$rel")"
      cp -a "$file" "$dst/$rel"
    done
}

copy_config contrabass
copy_config viola
find "$SOURCE_ROOT/docs" -maxdepth 1 -type f -name '*.md' ! -name '*-developer.md' -exec cp -a {} "$DIST_ROOT/docs/" \;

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

tar -C "$(dirname "$DIST_ROOT")" -czf "$ARCHIVE" "$(basename "$DIST_ROOT")"
echo "✅ 사용자 배포본: $DIST_ROOT"
echo "✅ 압축 파일: $ARCHIVE"
