#!/bin/bash
# Harbor Helm 차트 push — config/images/helm/*.tgz → oci://<harbor>/<project>

set -euo pipefail

# 사용법 출력
print_usage() {
	cat <<'EOF'
사용 방법
------------------------------------------------------------
기본 (config/images/helm/*.tgz → project charts):
  bash scripts/biz-cluster-script/harbor-image-push/helm-push.sh

프로젝트/레지스트리 지정:
  bash .../helm-push.sh <project> [registry]
  예) bash .../helm-push.sh charts bqa.harbor.okestro.cloud

환경 변수(선택)
  HARBOR_URL / HARBOR_USERNAME / HARBOR_PASSWORD
  HARBOR_PUSH_SKIP_CONFIRM=1   확인 UI 생략
  HARBOR_PUSH_VERBOSE=1        helm 상세 로그
EOF
}

[[ "${1:-}" == "-h" || "${1:-}" == "--help" ]] && { print_usage; exit 0; }

THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$THIS_DIR/../../.." && pwd)"
ENV_FILE="${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/env.sh"
TMPL="${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/env.sh.template"
if [[ ! -f "$ENV_FILE" && -f "$TMPL" ]]; then
	cp "$TMPL" "$ENV_FILE"
	echo "ℹ️  config/env.sh 생성 (template 복사)" >&2
fi
if [[ -f "$ENV_FILE" ]]; then
	# shellcheck disable=SC1090
	source "$ENV_FILE"
else
	echo "❌ 환경 설정 없음: $ENV_FILE" >&2
	exit 1
fi

# lib/ui.sh 로드
_LIB_UI="$(cd "$PROJECT_ROOT/../.." 2>/dev/null && pwd)/lib/ui.sh"
[[ -f "$_LIB_UI" ]] && source "$_LIB_UI"
unset _LIB_UI
if ! declare -f ui_divider >/dev/null 2>&1; then
	ui_divider() { echo "----------------------------------------"; }
fi

# 섹션 구분선 + 🔹 제목 (pipeline.sh 톤앤매너)
_harbor_ui_section() {
	echo ""
	ui_divider light section
	echo ""
	echo -e "${CYAN:-}🔹 ${1}${NC:-}"
	echo ""
}

HARBOR_USERNAME="${HARBOR_USERNAME:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-Cloud1234}"

# HARBOR_PUSH_VERBOSE 여부
_harbor_verbose() { [[ -n "${HARBOR_PUSH_VERBOSE:-}" ]]; }

# 명령 실행 (실패 시 로그만, verbose면 상세 표시)
_harbor_run_quiet() {
	local label="$1"
	shift
	local out rc=0
	if _harbor_verbose; then
		"$@" || {
			echo -e "   ${RED:-}❌ ${label} 실패${NC:-}" >&2
			return 1
		}
		return 0
	fi
	out="$("$@" 2>&1)" || rc=$?
	if [[ "$rc" -ne 0 ]]; then
		echo -e "   ${RED:-}❌ ${label} 실패${NC:-}" >&2
		[[ -n "$out" ]] && echo "$out" | sed 's/^/      /' >&2
		return "$rc"
	fi
	return 0
}

# 필수 명령 존재 확인
require_cmd() {
	command -v "$1" >/dev/null 2>&1 || {
		echo "❌ $1 없음" >&2
		exit 1
	}
}

# Harbor URL 결정 ($1 override → HARBOR_URL → IMAGE_A → 입력)
derive_harbor_url() {
	local override="${1:-}"
	[[ -n "$override" ]] && { echo "$override"; return 0; }
	[[ -n "${HARBOR_URL:-}" ]] && { echo "$HARBOR_URL"; return 0; }
	if [[ -n "${IMAGE_A:-}" ]]; then
		local registry_host="${IMAGE_A%%/*}"
		[[ -n "$registry_host" && "$registry_host" != "$IMAGE_A" ]] && {
			echo "$registry_host"
			return 0
		}
	fi
	local input_registry
	read -r -p "   Harbor URL 입력 (예: bqa.harbor.okestro.cloud): " input_registry
	[[ -n "$input_registry" ]] || {
		echo "❌ Harbor URL 필요" >&2
		return 1
	}
	echo "$input_registry"
}

# Harbor 접속 정보 확인·수정
confirm_or_edit_harbor_settings() {
	[[ -n "${HARBOR_PUSH_SKIP_CONFIRM:-}" ]] && return 0
	_harbor_ui_section "Harbor 접속 정보"
	printf '   %-12s: %s\n' "URL" "$HARBOR_REGISTRY"
	printf '   %-12s: %s\n' "Username" "$HARBOR_USERNAME"
	if ! [[ -t 0 ]]; then
		printf '   %-12s: %s\n' "Password" "(표시 안 함 · 확인 생략)"
		echo ""
		return 0
	fi
	printf '   %-12s: %s\n' "Password" "(표시 안 함)"
	echo ""
	echo -e "   ${CYAN:-}[Enter]${NC:-} 진행"
	echo -e "   ${CYAN:-}[e]${NC:-} 수정"
	echo -e "   ${CYAN:-}[q]${NC:-} 취소"
	echo ""
	local _hco_choice _new
	read -r -p "선택 (Enter / e / q) > " _hco_choice
	echo ""
	case "${_hco_choice:-}" in
		q | Q)
			echo "   ℹ️ Harbor 접속 확인을 취소했습니다." >&2
			exit 75
			;;
		e | E)
			read -r -p "   URL [$HARBOR_REGISTRY]: " _new
			[[ -n "$_new" ]] && HARBOR_REGISTRY="$_new"
			read -r -p "   Username [$HARBOR_USERNAME]: " _new
			[[ -n "$_new" ]] && HARBOR_USERNAME="$_new"
			read -r -s -p "   Password (Enter=유지): " _new
			echo ""
			[[ -n "$_new" ]] && HARBOR_PASSWORD="$_new"
			echo ""
			;;
	esac
}

# --- 메인 ---

require_cmd helm

DEFAULT_CHART_DIR="${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/images/helm"
PROJECT_NAME="${1:-charts}"
HARBOR_REGISTRY="$(derive_harbor_url "${2:-}")" || exit 1
confirm_or_edit_harbor_settings

# 대상 .tgz 수집
declare -a CHARTS=()
if [[ -d "$DEFAULT_CHART_DIR" ]]; then
	while IFS= read -r f; do
		CHARTS+=("$f")
	done < <(find "$DEFAULT_CHART_DIR" -maxdepth 1 -type f -name '*.tgz' | sort)
else
	echo "❌ 차트 디렉터리 없음: $DEFAULT_CHART_DIR" >&2
	exit 1
fi

if [[ ${#CHARTS[@]} -eq 0 ]]; then
	echo "   ⚠️ push할 차트(.tgz) 없음 ($DEFAULT_CHART_DIR)"
	exit 0
fi

_harbor_ui_section "Harbor Push (Helm)"
echo "   📂 대상 ${#CHARTS[@]}개"
echo "   $DEFAULT_CHART_DIR  (project: $PROJECT_NAME)"
echo ""
echo "   ⏳ Harbor 로그인 중..."
_harbor_run_quiet "Harbor 로그인" \
	helm registry login --insecure -u "$HARBOR_USERNAME" -p "$HARBOR_PASSWORD" "$HARBOR_REGISTRY" || exit 1
echo -e "   ${GREEN:-}✅ 로그인 완료${NC:-}"

# 차트 일괄 push
PUSH_OK=0
idx=0
total="${#CHARTS[@]}"
for chart in "${CHARTS[@]}"; do
	idx=$((idx + 1))
	echo ""
	echo "   ⏳ [${idx}/${total}] $(basename "$chart")"
	echo "      >> push oci://${HARBOR_REGISTRY}/${PROJECT_NAME}"
	if ! _harbor_run_quiet "push ($(basename "$chart"))" \
		helm push "$chart" "oci://${HARBOR_REGISTRY}/${PROJECT_NAME}" --insecure-skip-tls-verify; then
		echo ""
		echo -e "   ${RED:-}❌ Helm 차트 Push 중단 (성공 ${PUSH_OK} · 대상 ${total}개 차트)${NC:-}" >&2
		exit 1
	fi
	PUSH_OK=$((PUSH_OK + 1))
	echo -e "   ${GREEN:-}✔️ [${idx}/${total}] 완료${NC:-}"
done

echo ""
echo -e "   ${GREEN:-}✅ Helm 차트 Push 완료 (성공 ${PUSH_OK} · 대상 ${total}개 차트)${NC:-}"
echo ""
