#!/usr/bin/env bash
# tools/report/build.sh — linux/darwin × amd64/arm64 정적 바이너리 빌드
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! command -v go >/dev/null 2>&1; then
  echo "❌ go 가 PATH 에 없습니다. Go 설치 후 다시 실행하세요." >&2
  exit 1
fi

targets=(
  linux/amd64
  linux/arm64
  darwin/amd64
  darwin/arm64
)

build_one() {
  local module_dir="$1"
  local bin_name="$2"
  local spec out_dir out
  for spec in "${targets[@]}"; do
    os="${spec%/*}"
    arch="${spec#*/}"
    out_dir="${ROOT}/${os}-${arch}"
    out="${out_dir}/${bin_name}"
    mkdir -p "$out_dir"
    echo "🔨 ${bin_name} ${os}/${arch}..."
    (
      cd "$module_dir"
      go mod tidy
      CGO_ENABLED=0 GOOS="$os" GOARCH="$arch" go build -trimpath -ldflags="-s -w" -o "$out" .
    )
    chmod +x "$out" 2>/dev/null || true
    echo "   $out"
  done
}

echo "📦 report_xlsx_fill..."
build_one "${ROOT}/src/report_xlsx_fill" "report_xlsx_fill"

echo "📦 report_xlsx_merge..."
build_one "${ROOT}/src/report_xlsx_merge" "report_xlsx_merge"

echo "✅ 빌드 완료"
