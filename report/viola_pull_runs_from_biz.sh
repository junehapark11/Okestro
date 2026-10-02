#!/usr/bin/env bash
# Deploy 서버에서 실행: Biz 에 쌓인 TC 리포트를 로컬 automation-unified 로 가져옴 (rsync)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
VL_ROOT="$REPO_ROOT/products/viola"

VL_ENV_FILE="${VL_CONFIG_DIR:-$VL_ROOT/config}/env.sh"
if [[ ! -f "$VL_ENV_FILE" ]]; then
  echo "❌ env.sh 없음: $VL_ENV_FILE" >&2
  exit 1
fi
# shellcheck source=/dev/null
source "$VL_ENV_FILE"

[[ -z "${BIZ_SSH_HOST:-}" ]] && { echo "❌ BIZ_SSH_HOST 가 비어 있습니다." >&2; exit 1; }
[[ -z "${BIZ_TOOL_ROOT:-}" ]] && { echo "❌ BIZ_TOOL_ROOT 가 비어 있습니다." >&2; exit 1; }

_pb_is_viola_root() {
  [[ -n "${1:-}" && -f "$1/main.sh" && -f "$1/scripts/common/pipeline/pipeline-lib.sh" ]]
}

# Biz 쪽 automation-unified 루트 — 로컬(Biz에서 직접 실행) 또는 SSH(Deploy에서 실행)
_resolve_biz_repo_root() {
  local base="${BIZ_TOOL_ROOT:-}" runtime
  if _pb_is_viola_root "$base"; then
    runtime="$(cd "$base/../.." && pwd)"
    printf '%s\n' "${runtime%/.runtime}"
    return 0
  fi
  if _pb_is_viola_root "$base/.runtime/products/viola"; then
    echo "$base"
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

  # BIZ_TOOL_ROOT 는 Biz 서버 경로 — Deploy/WSL 에서는 pipeline SSH 로 원격 탐색
  local _pl="${VL_ROOT}/scripts/common/pipeline/pipeline-lib.sh"
  if [[ -f "$_pl" ]]; then
    # shellcheck source=/dev/null
    source "$_pl"
    if declare -f pipeline_biz_ssh_ensure_session_for_work >/dev/null 2>&1; then
      pipeline_biz_ssh_ensure_session_for_work || true
    fi
    local remote_proj=""
    if declare -f pipeline_biz_resolve_remote_project_for_deploy >/dev/null 2>&1 \
      && remote_proj="$(pipeline_biz_resolve_remote_project_for_deploy "$VL_ROOT")"; then
      pipeline_biz_data_root "$remote_proj"
      return 0
    fi
  fi

  echo "❌ Biz VIOLA 루트를 BIZ_TOOL_ROOT=$base 에서 찾지 못했습니다. (main.sh·pipeline-lib.sh 경로 확인)" >&2
  return 1
}

BIZ_REPO="$(_resolve_biz_repo_root)" || exit 1
REMOTE_REPORTS="${BIZ_REPO}/report/runs/viola"
LOCAL_BASE="${TC_REPORT_PULL_LOCAL:-${TC_REPORT_RESULTS_ROOT:-$REPO_ROOT/report}/runs/viola}"

mkdir -p "$LOCAL_BASE"

TARGET="${1:-}"

# pipeline ControlMaster·ssh config 우선 (Deploy → Biz)
RSYNC_E=""
RSYNC_TGT=""
if declare -f pipeline_biz_ssh_rsync_e >/dev/null 2>&1 \
  && declare -f pipeline_biz_ssh_rsync_target >/dev/null 2>&1; then
  pipeline_biz_ssh_ensure_config 2>/dev/null || true
  RSYNC_E="$(pipeline_biz_ssh_rsync_e)"
  RSYNC_TGT="$(pipeline_biz_ssh_rsync_target)"
fi

if [[ -n "$RSYNC_E" && -n "$RSYNC_TGT" ]]; then
  REMOTE_URI="${RSYNC_TGT}:${REMOTE_REPORTS}"
  echo "📥 rsync: ${BIZ_SSH_USER}@${BIZ_SSH_HOST}:${REMOTE_REPORTS} → $LOCAL_BASE"
  if [[ -n "$TARGET" ]]; then
    mkdir -p "$LOCAL_BASE/$TARGET"
    # shellcheck disable=SC2086
    rsync -avz -e "$RSYNC_E" "$REMOTE_URI/$TARGET/" "$LOCAL_BASE/$TARGET/"
  else
    # shellcheck disable=SC2086
    rsync -avz -e "$RSYNC_E" "$REMOTE_URI/" "$LOCAL_BASE/"
  fi
else
  RSYNC_SSH="ssh -p ${BIZ_SSH_PORT:-22}${BIZ_SSH_EXTRA_OPTS:+ $BIZ_SSH_EXTRA_OPTS}"
  REMOTE_URI="${BIZ_SSH_USER}@${BIZ_SSH_HOST}:$REMOTE_REPORTS"
  echo "📥 rsync: $REMOTE_URI → $LOCAL_BASE"
  if [[ -n "$TARGET" ]]; then
    mkdir -p "$LOCAL_BASE/$TARGET"
    rsync -avz -e "$RSYNC_SSH" "$REMOTE_URI/$TARGET/" "$LOCAL_BASE/$TARGET/"
  else
    rsync -avz -e "$RSYNC_SSH" "$REMOTE_URI/" "$LOCAL_BASE/"
  fi
fi
echo "✅ 완료: $LOCAL_BASE${TARGET:+/$TARGET}"
