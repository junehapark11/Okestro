#!/usr/bin/env bash
# =============================================================================
# Deploy 서버에서 실행: Biz 에 쌓인 TC 리포트를 로컬 automation-unified 로 가져옴 (rsync)
#
#   products/viola/scripts/common/report/pull_tc_report_from_biz.sh
#       → Biz 의 logs/viola/reports/ 전체를 로컬 동일 경로로 동기화
#   .../pull_tc_report_from_biz.sh viola_scenario_1_post_20260410_103436_195781_28072
#       → 한 run 디렉터리만 (Biz post 후 TC_REPORT_RUN_DIR basename, 형식: viola_scenario_<N>_post_<...>)
#
# 필요: products/viola/config/env.sh — BIZ_SSH_HOST, BIZ_SSH_USER, BIZ_SSH_PORT, BIZ_TOOL_ROOT
# 선택: BIZ_SSH_EXTRA_OPTS, TC_REPORT_PULL_LOCAL (기본: 레포 logs/viola/reports)
# 통합 파이프라인(92) 2) API Post 검증 성공 시 자동 호출됨 — 끄기: TC_REPORT_SKIP_AUTO_PULL_AFTER_BIZ_POST=1
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VL_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
REPO_ROOT="$(cd "$VL_ROOT/../.." && pwd)"

if [[ ! -f "$VL_ROOT/config/env.sh" ]]; then
  echo "❌ env.sh 없음: $VL_ROOT/config/env.sh" >&2
  exit 1
fi
# shellcheck source=/dev/null
source "$VL_ROOT/config/env.sh"

[[ -z "${BIZ_SSH_HOST:-}" ]] && { echo "❌ BIZ_SSH_HOST 가 비어 있습니다." >&2; exit 1; }
[[ -z "${BIZ_TOOL_ROOT:-}" ]] && { echo "❌ BIZ_TOOL_ROOT 가 비어 있습니다." >&2; exit 1; }

_pb_is_viola_root() {
  [[ -n "${1:-}" && -f "$1/main.sh" && -f "$1/scripts/common/pipeline/pipeline.sh" ]]
}

# Biz 쪽 automation-unified 루트( logs 가 그 아래에 있음 )
_resolve_biz_repo_root() {
  local base="${BIZ_TOOL_ROOT:-}"
  if _pb_is_viola_root "$base"; then
    (cd "$base/../.." && pwd)
    return 0
  fi
  if _pb_is_viola_root "$base/automation-unified/products/viola"; then
    echo "$base/automation-unified"
    return 0
  fi
  if _pb_is_viola_root "$base/products/viola"; then
    (cd "$base/products/viola/../.." && pwd)
    return 0
  fi
  echo "❌ Biz VIOLA 루트를 BIZ_TOOL_ROOT=$base 에서 찾지 못했습니다. (main.sh·pipeline.sh 경로 확인)" >&2
  return 1
}

BIZ_REPO="$(_resolve_biz_repo_root)" || exit 1
REMOTE_REPORTS="${BIZ_REPO}/logs/viola/reports"
LOCAL_BASE="${TC_REPORT_PULL_LOCAL:-$REPO_ROOT/logs/viola/reports}"
RSYNC_SSH="ssh -p ${BIZ_SSH_PORT:-22}${BIZ_SSH_EXTRA_OPTS:+ $BIZ_SSH_EXTRA_OPTS}"

mkdir -p "$LOCAL_BASE"

TARGET="${1:-}"
REMOTE_URI="${BIZ_SSH_USER}@${BIZ_SSH_HOST}:$REMOTE_REPORTS"
echo "📥 rsync: $REMOTE_URI → $LOCAL_BASE"
if [[ -n "$TARGET" ]]; then
  mkdir -p "$LOCAL_BASE/$TARGET"
  rsync -avz -e "$RSYNC_SSH" "$REMOTE_URI/$TARGET/" "$LOCAL_BASE/$TARGET/"
else
  rsync -avz -e "$RSYNC_SSH" "$REMOTE_URI/" "$LOCAL_BASE/"
fi
echo "✅ 완료: $LOCAL_BASE${TARGET:+/$TARGET}"
