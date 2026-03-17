#!/bin/bash
# 최소 검증: 주요 스크립트 문법만 검사 (실행 없음)
# 사용: 프로젝트 루트에서 bash scripts/verify_syntax.sh

set -e
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo "=== 문법 검사 (bash -n) ==="
err=0

check() {
  if bash -n "$1" 2>/dev/null; then
    echo "  OK  $1"
  else
    echo "  FAIL $1"
    bash -n "$1" 2>&1 || true
    err=1
  fi
}

# 진입점·공통·lib (UI/환경검사는 상위 lib 사용, http.sh는 루트 lib 사용)
check "main.sh"
check "config/env_setup.sh"
check "../../lib/http.sh"
check "../lib/token.sh"

# 제품 공통
check "modules/contrabass/cb_common.sh"
check "modules/contrabass/cb_main.sh"
check "modules/contrabass/cb_token_refresh.sh"
check "modules/sds_plus/ceph_common.sh"
check "modules/sds_plus/ceph_main.sh"
check "modules/sds_plus/ceph_token_refresh.sh"
check "modules/bf_3.0.4.23/bf_main.sh"

echo ""
if [[ $err -eq 0 ]]; then
  echo "모든 검사 통과."
  exit 0
else
  echo "일부 파일 문법 오류."
  exit 1
fi
