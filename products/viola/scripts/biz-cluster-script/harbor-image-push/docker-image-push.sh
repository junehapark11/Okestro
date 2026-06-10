#!/bin/bash

# docker-image-push.sh
# - config/images/docker 디렉토리의 tar 이미지를 Harbor에 push
# - 우선 대상: playwright.tar (mcp/playwright:latest → <harbor>/library/playwright:latest)

print_usage() {
    cat <<'EOF'
사용 방법
------------------------------------------------------------
기본(디렉토리 일괄 처리):
  bash scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh

특정 디렉토리의 tar 전부 처리:
  bash scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh <dir>
  예) bash scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh config/images/docker

단일 tar만 처리(nerdctl load 결과 레퍼런스 자동 사용):
  bash scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh <tar>
  예) bash scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh config/images/docker/playwright.tar

단일 tar + 소스 레퍼런스 강제 지정:
  bash scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh <tar> <source_image>
  예) bash scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh \
      config/images/docker/nginx-custom_v1.0.tar mcp/nginx-custom:v1.0

동작 개요
- Harbor URL 결정 순서: HARBOR_URL → IMAGE_A에서 레지스트리 호스트 추출 → 사용자 입력
- 로그인은 1회 수행(nerdctl login)
- 각 tar에 대해 nerdctl load → 로드된 레퍼런스 추출("Loaded image:") →
  <harbor>/library/<name:tag> 로 tag → push

환경 변수(선택)
- HARBOR_URL: 예) bqa.harbor.okestro.cloud
- HARBOR_USERNAME: 기본 admin
- HARBOR_PASSWORD: 기본 Cloud1234

요구 사항
- nerdctl 설치 및 사용할 수 있는 컨테이너 런타임 환경
EOF
}

set -euo pipefail   #Bash 안전 옵션 모음

# 도움말
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    print_usage
    exit 0
fi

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

# 기본 설정 (필요 시 env.sh에서 HARBOR_URL, HARBOR_USERNAME, HARBOR_PASSWORD를 정의 가능)
HARBOR_USERNAME="${HARBOR_USERNAME:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-Cloud1234}"

# Harbor URL 추출: 우선 HARBOR_URL, 없으면 IMAGE_A에서 레지스트리 도메인 추출
derive_harbor_url() {
    if [[ -n "${HARBOR_URL:-}" ]]; then
        echo "$HARBOR_URL"
        return 0
    fi
    if [[ -n "${IMAGE_A:-}" ]]; then
        # IMAGE_A 예: 304test.harbor.okestro.cloud/library/nginx-custom:v1.0
        local from_image="$IMAGE_A"
        local registry_host
        registry_host="${from_image%%/*}"
        if [[ -n "$registry_host" && "$registry_host" != "$from_image" ]]; then
            echo "$registry_host"
            return 0
        fi
    fi
    # 최종 폴백: 사용자 입력
    read -r -p "Harbor URL을 입력하세요 (예: bqa.harbor.okestro.cloud): " input_registry
    if [[ -z "$input_registry" ]]; then
        echo "❌ Harbor URL이 필요합니다." 1>&2
        return 1
    fi
    echo "$input_registry"
}

# 대화형: Harbor URL/계정 확인 또는 수정 (비TTY·HARBOR_PUSH_SKIP_CONFIRM 시 생략)
confirm_or_edit_harbor_settings() {
    if [[ -n "${HARBOR_PUSH_SKIP_CONFIRM:-}" ]] || ! [[ -t 0 ]]; then
        return 0
    fi
    echo ""
    ui_divider thin
    echo "Harbor 접속 정보 확인"
    ui_divider thin
    echo "  URL:      $HARBOR_REGISTRY"
    echo "  사용자:   $HARBOR_USERNAME"
    echo "  비밀번호: (표시 안 함 · env 또는 기본 Cloud1234)"
    ui_divider thin
    echo  -e " > Enter 또는 y — 그대로 진행"
    echo  -e "   e — URL / 사용자 / 비밀번호 수정"
    echo  -e "   n — 종료\n "
    read -r -p "선택: " _hco_choice
    
    echo "" 
    case "${_hco_choice:-y}" in
        n|N)
            echo "중단되었습니다." 1>&2
            exit 0
            ;;
        e|E)
            local _new
            read -r -p "Harbor URL [$HARBOR_REGISTRY]: " _new
            [[ -n "$_new" ]] && HARBOR_REGISTRY="$_new"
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

# 필수 바이너리 확인
require_cmd() {
    command -v "$1" >/dev/null 2>&1 || { echo "❌ $1 이(가) 설치되어 있지 않습니다." 1>&2; exit 1; }
}

require_cmd nerdctl

# 인자 지원:
#  - 디폴트: 디렉토리 일괄 처리 ($PROJECT_ROOT/config/images/docker/*.tar)
#  - 첫 인자가 파일(.tar)이면 해당 파일만 처리
#  - 첫 인자가 디렉토리면 그 디렉토리의 *.tar 모두 처리
#  - 두 번째 인자(SOURCE_IMAGE)는 단일 파일 처리 시에만 강제 소스 이미지 지정

DEFAULT_DIR="$PROJECT_ROOT/config/images/docker"
INPUT_PATH="${1:-$DEFAULT_DIR}"
SOURCE_IMAGE_OVERRIDE="${2:-}"

# Harbor URL 준비 및 로그인 (한번만) — helm-push.sh 와 동일하게 로그인 전 대화형 확인
HARBOR_REGISTRY="$(derive_harbor_url)" || exit 1
confirm_or_edit_harbor_settings
echo "[0] Harbor URL: $HARBOR_REGISTRY"
echo "[1] Harbor 로그인: $HARBOR_REGISTRY"
nerdctl login --insecure-registry "$HARBOR_REGISTRY" -u "$HARBOR_USERNAME" -p "$HARBOR_PASSWORD"
echo ""

print_section() {
    local title="$1"
    ui_divider thin
    echo "$title"
    ui_divider thin
}

process_loaded_refs() {
    local load_output="$1"
    # nerdctl load 출력에서 로드된 이미지 레퍼런스 추출 (대소문자 호환)
    # 예: "Loaded image: bitnami/mariadb:11.8.2-debian-12-r5" → "bitnami/mariadb:11.8.2-debian-12-r5"
    # 일부 환경에서 컬러 코드/캐리지리턴이 섞이는 경우가 있어 보다 보수적으로 제거
    echo "$load_output" |
        awk '/[Ll]oaded[[:space:]]+image:/ { line=$0; sub(/^[[:space:]]*[Ll]oaded[[:space:]]+image:[[:space:]]*/,"", line); gsub(/\r$/, "", line); print line }'
}

tag_and_push() {
    local src_ref="$1"  # 예: mcp/playwright:latest 또는 docker.io/library/busybox:latest
    if [[ -z "$src_ref" ]]; then return 0; fi
    # 방어적 정제: "Loaded image:" 접두사가 남아있다면 제거
    src_ref="$(echo "$src_ref" | sed -E 's/^[[:space:]]*[Ll]oaded[[:space:]]+image:[[:space:]]*//' | sed -E 's/^\s+|\s+$//g')"
    local image_basename
    image_basename="$(echo "$src_ref" | awk -F'/' '{print $NF}')"  # name:tag
    local target_ref="$HARBOR_REGISTRY/library/$image_basename"
    echo ""
    print_section "[3] 태깅"
    echo "$src_ref → $target_ref"
    nerdctl tag "$src_ref" "$target_ref"
    echo ""
    print_section "[4] 푸시"
    echo "$target_ref"
    nerdctl push "$target_ref"
    echo ""
    echo "[4] 푸시 완료: $target_ref"
}

process_tar() {
    local tar_path="$1"
    echo ""
    print_section "[2] 이미지 로드"
    echo "$tar_path"
    local load_output
    load_output="$(nerdctl load -i "$tar_path")" || return 1
    echo "$load_output"

    # 강제 소스 이미지가 지정된 경우 우선 사용 (단일 파일 처리 시)
    if [[ -n "$SOURCE_IMAGE_OVERRIDE" ]]; then
        tag_and_push "$SOURCE_IMAGE_OVERRIDE"
        return 0
    fi

    # 로드 결과에서 레퍼런스 추출 후 모두 태깅/푸시
    local refs
    refs="$(process_loaded_refs "$load_output")"
    if [[ -z "$refs" ]]; then
        echo "[!] 로드 결과에서 이미지 레퍼런스를 찾지 못했습니다. 수동 지정이 필요할 수 있습니다." 1>&2
        return 0
    fi
    while IFS= read -r ref; do
        tag_and_push "$ref"
    done <<< "$refs"
}

# 대상 tar 리스트 계산
declare -a TAR_LIST=()
if [[ -f "$INPUT_PATH" ]]; then
    TAR_LIST+=("$INPUT_PATH")
elif [[ -d "$INPUT_PATH" ]]; then
    while IFS= read -r f; do TAR_LIST+=("$f"); done < <(find "$INPUT_PATH" -maxdepth 1 -type f -name '*.tar' | sort)
else
    echo "❌ 유효하지 않은 경로입니다: $INPUT_PATH" 1>&2
    exit 1
fi

echo "[2] 처리 대상 파일 수: ${#TAR_LIST[@]}"

idx=0
for tar in "${TAR_LIST[@]}"; do
    idx=$((idx+1))
    echo ""
    print_section "[파일 #$idx] $tar"
    process_tar "$tar"
done

# 최종 이미지 확인
echo ""
print_section "[5] 최종 이미지 확인"
nerdctl images | grep -E "($HARBOR_REGISTRY|library)" || true

echo -e "\n  ✅ 완료"