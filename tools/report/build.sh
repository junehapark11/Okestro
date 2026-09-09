#!/usr/bin/env bash
# tools/report/build.sh — linux-amd64 / linux-arm64 정적 바이너리 빌드
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${ROOT}/src/report_xlsx_fill"
OUT_AMD64="${ROOT}/linux-amd64/report_xlsx_fill"
OUT_ARM64="${ROOT}/linux-arm64/report_xlsx_fill"

if ! command -v go >/dev/null 2>&1; then
  echo "❌ go 가 PATH 에 없습니다. Go 설치 후 다시 실행하세요." >&2
  exit 1
fi

mkdir -p "${ROOT}/linux-amd64" "${ROOT}/linux-arm64"
cd "$SRC"

echo "📦 go mod tidy..."
go mod tidy

echo "🔨 linux/amd64..."
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o "$OUT_AMD64" .
echo "🔨 linux/arm64..."
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o "$OUT_ARM64" .

chmod +x "$OUT_AMD64" "$OUT_ARM64" 2>/dev/null || true
echo "✅ 빌드 완료"
echo "   ${OUT_AMD64}"
echo "   ${OUT_ARM64}"
ls -la "$OUT_AMD64" "$OUT_ARM64" 2>/dev/null || ls -la "${ROOT}/linux-amd64" "${ROOT}/linux-arm64"
