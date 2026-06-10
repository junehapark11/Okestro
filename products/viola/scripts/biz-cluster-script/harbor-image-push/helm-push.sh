#!/bin/bash

# helm-push.sh
# - config/images/helm 디렉토리의 Helm 차트(.tgz)를 Harbor(OCI) 레지스트리에 일괄 push
# - 절차: helm registry login (–insecure) → 각 차트 helm push oci://<harbor>/<project> (–insecure-skip-tls-verify)

set -euo pipefail

# 프로젝트 루트 계산 및 환경 로드 (harbor-image-push는 scripts/biz-cluster-script 하위)
THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$THIS_DIR/../../.." && pwd)"
ENV_FILE="$PROJECT_ROOT/config/env.sh"
TMPL="$PROJECT_ROOT/config/env.sh.template"
if [[ ! -f "$ENV_FILE" && -f "$TMPL" ]]; then
  cp "$TMPL" "$ENV_FILE"
  echo "ℹ️  config/env.sh 없음 → env.sh.template에서 복사하여 생성했습니다: $ENV_FILE" >&2
fi
if [[ -f "$ENV_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$ENV_FILE"
else
  echo "❌ 환경 설정 파일을 찾을 수 없습니다: $ENV_FILE (env.sh.template도 없습니다)" 1>&2
  exit 1
fi

_LIB_UI="$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/lib/ui.sh"
[[ -f "$_LIB_UI" ]] && source "$_LIB_UI"
unset _LIB_UI

print_usage() {
  cat <<'EOF'
사용 방법 (Biz 클러스터 노드, root 권한 권장)
------------------------------------------------------------
기본: config/images/helm/*.tgz 전부 push (프로젝트 기본 charts)
  bash scripts/biz-cluster-script/harbor-image-push/helm-push.sh

프로젝트/레지스트리 지정:
  bash scripts/biz-cluster-script/harbor-image-push/helm-push.sh <project> [registry]
  예) bash scripts/biz-cluster-script/harbor-image-push/helm-push.sh charts bqa.harbor.okestro.cloud

옵션 환경변수:
  HARBOR_URL        # 우선 사용; 없으면 IMAGE_A에서 레지스트리 호스트 추출
  HARBOR_USERNAME   # 기본 admin
  HARBOR_PASSWORD   # 기본 Cloud1234
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  print_usage; exit 0
fi

# 필수 바이너리 확인
require_cmd() { command -v "$1" >/dev/null 2>&1 || { echo "❌ $1 이(가) 설치되어 있지 않습니다." 1>&2; exit 1; }; }
require_cmd helm

# Harbor URL(호스트) 도출
derive_harbor_host() {
  if [[ -n "${2:-}" ]]; then echo "$2"; return 0; fi
  if [[ -n "${HARBOR_URL:-}" ]]; then echo "$HARBOR_URL"; return 0; fi
  if [[ -n "${IMAGE_A:-}" ]]; then
    local from_image host
    from_image="$IMAGE_A"
    host="${from_image%%/*}"
    if [[ -n "$host" && "$host" != "$from_image" ]]; then echo "$host"; return 0; fi
  fi
  read -r -p "Harbor URL(호스트)을 입력하세요 (예: bqa.harbor.okestro.cloud): " input_host
  [[ -z "$input_host" ]] && { echo "❌ Harbor URL이 필요합니다." 1>&2; return 1; }
  echo "$input_host"
}

# 대화형: Harbor URL/계정 확인 또는 수정 (비TTY·HARBOR_PUSH_SKIP_CONFIRM 시 생략)
confirm_or_edit_harbor_settings() {
  if [[ -n "${HARBOR_PUSH_SKIP_CONFIRM:-}" ]] || ! [[ -t 0 ]]; then
    return 0
  fi
  echo ""
  ui_divider thin
  echo "Harbor 접속 정보 확인 (Helm)"
  ui_divider thin
  echo "  URL:      $HARBOR_HOST"
  echo "  사용자:   $HARBOR_USERNAME"
  echo "  비밀번호: (표시 안 함 · env 또는 기본 Cloud1234)"
  ui_divider thin
  echo " > Enter 또는 y — 그대로 진행"
  echo "   e — URL / 사용자 / 비밀번호 수정"
  echo -e "   n — 종료\n "
  read -r -p "선택: " _hco_choice

  echo ""
  case "${_hco_choice:-y}" in
    n|N)
      echo "중단되었습니다." 1>&2
      exit 0
      ;;
    e|E)
      local _new
      read -r -p "Harbor URL [$HARBOR_HOST]: " _new
      [[ -n "$_new" ]] && HARBOR_HOST="$_new"
      read -r -p "사용자 [$HARBOR_USERNAME]: " _new
      [[ -n "$_new" ]] && HARBOR_USERNAME="$_new"
      read -r -s -p "비밀번호 (Enter=유지): " _new
      echo ""
      [[ -n "$_new" ]] && HARBOR_PASSWORD="$_new"
      ;;
    *)
      ;;
  esac
}

# 기본값 설정
DEFAULT_CHART_DIR="$PROJECT_ROOT/config/images/helm"
PROJECT_NAME="${1:-charts}"
HARBOR_HOST="$(derive_harbor_host "${PROJECT_NAME}" "${2:-}")" || exit 1
HARBOR_USERNAME="${HARBOR_USERNAME:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-Cloud1234}"

print_section() { ui_divider thin; echo "$1"; ui_divider thin; }
confirm_or_edit_harbor_settings

# Helm 레지스트리 로그인
print_section "[1] Helm 레지스트리 로그인"
echo "host: $HARBOR_HOST, user: $HARBOR_USERNAME"
helm registry login --insecure -u "$HARBOR_USERNAME" -p "$HARBOR_PASSWORD" "$HARBOR_HOST"
echo "Login Succeeded"
echo ""

# 대상 차트 수집
declare -a CHARTS=()
if [[ -d "$DEFAULT_CHART_DIR" ]]; then
  while IFS= read -r f; do CHARTS+=("$f"); done < <(find "$DEFAULT_CHART_DIR" -maxdepth 1 -type f -name '*.tgz' | sort)
else
  echo "❌ 차트 디렉토리를 찾을 수 없습니다: $DEFAULT_CHART_DIR" 1>&2
  exit 1
fi

echo "[2] 처리 대상 차트 수: ${#CHARTS[@]} (dir: $DEFAULT_CHART_DIR, project: $PROJECT_NAME)"
[[ ${#CHARTS[@]} -eq 0 ]] && { echo "⚠️ push할 차트(.tgz)가 없습니다."; exit 0; }

# Push 루프
idx=0
for chart in "${CHARTS[@]}"; do
  idx=$((idx+1))
  echo ""; print_section "[파일 #$idx] $chart"
  echo "[3] helm push → oci://$HARBOR_HOST/$PROJECT_NAME"
  helm push "$chart" "oci://$HARBOR_HOST/$PROJECT_NAME" --insecure-skip-tls-verify
  echo "[4] 완료: $chart"
done

echo -e "\n  ✅ 모든 Helm 차트 push 완료"