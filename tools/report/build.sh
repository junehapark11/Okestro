#!/usr/bin/env bash
# tools/report/build.sh — linux/darwin × amd64/arm64 정적 바이너리 빌드
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${ROOT}/src/report_xlsx_fill"

if ! command -v go >/dev/null 2>&1; then
  echo "❌ go 가 PATH 에 없습니다. Go 설치 후 다시 실행하세요." >&2
  exit 1
fi

cd "$SRC"
echo "📦 go mod tidy..."
go mod tidy

targets=(
  linux/amd64
  linux/arm64
  darwin/amd64
  darwin/arm64
)

built=()
for spec in "${targets[@]}"; do
  os="${spec%/*}"
  arch="${spec#*/}"
  out_dir="${ROOT}/${os}-${arch}"
  out="${out_dir}/report_xlsx_fill"
  mkdir -p "$out_dir"
  echo "🔨 ${os}/${arch}..."
  CGO_ENABLED=0 GOOS="$os" GOARCH="$arch" go build -trimpath -ldflags="-s -w" -o "$out" .
  chmod +x "$out" 2>/dev/null || true
  built+=("$out")
done

echo "✅ 빌드 완료"
for f in "${built[@]}"; do
  echo "   $f"
done
ls -la "${built[@]}" 2>/dev/null || true
