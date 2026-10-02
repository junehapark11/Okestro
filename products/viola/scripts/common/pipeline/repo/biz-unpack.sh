#!/bin/bash
# Biz 툴·검증 아카이브 해제 → config/images/docker·helm 반영
# 파이프라인 [2] 원격 해제 + 수동 docker_src/helm_src

set -euo pipefail

# --- 공통 ---

# VIOLA 툴 루트 여부 (main.sh + pipeline-lib.sh)
_pb_is_viola_tool_root() {
	local dir="${1:-}"
	[[ -n "$dir" && -d "$dir" && -f "$dir/main.sh" && -f "$dir/scripts/common/pipeline/pipeline-lib.sh" ]]
}

# TOOL_ROOT → VIOLA 프로젝트 루트
_pb_resolve_project_root() {
	local base="$1"
	if [[ ! -d "$base" ]]; then
		echo "   ❌ TOOL_ROOT 디렉터리가 없습니다: $base" >&2
		return 1
	fi
	# docker/helm 이 이미 있는 레거시 트리
	if [[ -d "$base/config/images/docker" && -d "$base/config/images/helm" ]]; then
		echo "$base"
		return 0
	fi
	if _pb_is_viola_tool_root "$base"; then
		echo "$base"
		return 0
	fi
	if _pb_is_viola_tool_root "${base}/products/viola"; then
		echo "${base}/products/viola"
		return 0
	fi
	if _pb_is_viola_tool_root "${base}/.runtime/products/viola"; then
		echo "${base}/.runtime/products/viola"
		return 0
	fi
	# tar 한 겹: TOOL_ROOT/automation-unified/products/viola
	if _pb_is_viola_tool_root "${base}/automation-unified/products/viola"; then
		echo "${base}/automation-unified/products/viola"
		return 0
	fi

	local found="" d vroot cand
	shopt -s nullglob
	for d in "$base"/*; do
		[[ -d "$d" ]] || continue
		cand=""
		if [[ -d "$d/config/images/docker" && -d "$d/config/images/helm" ]]; then
			cand="$d"
		elif _pb_is_viola_tool_root "$d"; then
			cand="$d"
		elif _pb_is_viola_tool_root "$d/.runtime/products/viola"; then
			cand="$d/.runtime/products/viola"
		else
			vroot="$d/products/viola"
			_pb_is_viola_tool_root "$vroot" && cand="$vroot"
		fi
		[[ -z "$cand" ]] && continue
		if [[ -n "$found" && "$found" != "$cand" ]]; then
			shopt -u nullglob 2>/dev/null || true
			echo "   ❌ ${base} 아래에 자동화 툴 루트 후보가 여러 개입니다. BIZ_TOOL_ROOT 를 VIOLA 루트(예: .../products/viola)로 좁히세요." >&2
			return 1
		fi
		found="$cand"
	done
	shopt -u nullglob 2>/dev/null || true

	if [[ -n "$found" ]]; then
		echo "$found"
		return 0
	fi
	echo "   ❌ ${base} 에서 VIOLA 자동화 툴 루트를 찾지 못했습니다. (기대: .../products/viola 에 main.sh·pipeline-lib.sh, .runtime/products/viola, 또는 config/images/docker·helm)" >&2
	return 1
}

# 묶음 레이아웃에서 docker·helm 경로 탐지
_pb_find_bundle_dirs() {
	local root="$1"
	local -n _out_d="$2"
	local -n _out_h="$3"
	if [[ -d "$root/docker" && -d "$root/helm" ]]; then
		_out_d="$root/docker"
		_out_h="$root/helm"
		return 0
	fi
	if [[ -d "$root/images/docker" && -d "$root/images/helm" ]]; then
		_out_d="$root/images/docker"
		_out_h="$root/images/helm"
		return 0
	fi
	if [[ -d "$root/config/images/docker" && -d "$root/config/images/helm" ]]; then
		_out_d="$root/config/images/docker"
		_out_h="$root/config/images/helm"
		return 0
	fi
	return 1
}

# 아카이브 → DEST 해제 (strip은 tar 전용)
_pb_extract_archive() {
	local src="$1" dest="$2" strip="${3:-}" label="${4:-아카이브}"
	mkdir -p "$dest"
	case "$src" in
		*.tar.gz | *.tgz)
			if [[ -n "$strip" ]]; then
				tar --strip-components="$strip" -xzf "$src" -C "$dest"
			else
				tar -xzf "$src" -C "$dest"
			fi
			;;
		*.tar)
			if [[ -n "$strip" ]]; then
				tar --strip-components="$strip" -xf "$src" -C "$dest"
			else
				tar -xf "$src" -C "$dest"
			fi
			;;
		*.zip)
			command -v unzip >/dev/null 2>&1 || {
				echo "   ❌ ${label}: unzip 필요 — $src" >&2
				return 1
			}
			unzip -qo "$src" -d "$dest"
			;;
		*)
			echo "   ❌ ${label}: 지원 형식 .tar, .tar.gz, .tgz, .zip — $src" >&2
			return 1
			;;
	esac
}

# 디렉터리 내용 이동 (src → dst)
_pb_mv_dir_contents() {
	local _src="$1" _dst="$2" _label="$3"
	mkdir -p "$_dst"
	shopt -s dotglob nullglob
	local _items=()
	# shellcheck disable=SC2206
	_items=("${_src}"/*)
	shopt -u dotglob nullglob
	if ((${#_items[@]} == 0)); then
		echo "   ⚠️ ${_label}: 옮길 항목 없음 — $_src"
		return 0
	fi
	mv "${_items[@]}" "$_dst/"
}

# docker/helm → config/images 반영 (mv|cp)
_pb_apply_bundle_layout() {
	local stage="$1" ddir="$2" hdir="$3" mode="${4:-cp}" label="${5:-묶음}"
	local sd sh
	if ! _pb_find_bundle_dirs "$stage" sd sh; then
		echo "   ❌ ${label}: docker·helm/, images/docker·helm/, 또는 config/images/docker·helm/ 가 없습니다." >&2
		ls -la "$stage" 2>/dev/null || true
		return 1
	fi
	mkdir -p "$ddir" "$hdir"
	if [[ "$mode" == "mv" ]]; then
		_pb_mv_dir_contents "$sd" "$ddir" "docker"
		_pb_mv_dir_contents "$sh" "$hdir" "helm"
	else
		cp -a "${sd}/." "$ddir/"
		cp -a "${sh}/." "$hdir/"
		echo "→ ${label}: docker · helm 배치 완료"
	fi
}

# --- (A) 파이프라인 원격 해제 (bash -s stdin · THIS_DIR 불필요) ---

# 검증 묶음 해제 → config/images 이동
_pb_pipeline_bundle_to_images() {
	local bundle="$1" tool_root="$2"
	local proj
	proj="$(_pb_resolve_project_root "$tool_root")" || exit 1

	local cfg="${proj}/config"
	if [[ "$proj" == */.runtime/products/viola ]]; then
		cfg="${proj%/.runtime/products/viola}/config/viola"
	fi
	local DDIR="${cfg}/images/docker"
	local HDIR="${cfg}/images/helm"
	local stage
	stage="$(mktemp -d)"
	trap "rm -rf $(printf '%q' "$stage")" EXIT

	echo "   >> 검증 이미지 해제"
	_pb_extract_archive "$bundle" "$stage" "" "검증 묶음" || exit 1
	echo "   >> docker·helm → config/images 배치"
	_pb_apply_bundle_layout "$stage" "$DDIR" "$HDIR" "mv" "검증 묶음" || exit 1

	trap - EXIT
	rm -rf "$stage"
}

# 툴·검증 아카이브 원격 해제 진입
_run_pipeline_remote_unpack() {
	local TOOL_ROOT="$1" TOOL_TAR="$2" BUNDLE_TAR="$3" STRIP="$4"

	if [[ "$TOOL_TAR" != "NONE" && -n "$TOOL_TAR" && "$TOOL_TAR" != "0" ]]; then
		[[ -f "$TOOL_TAR" ]] || {
			echo "   ❌ 자동화 툴 아카이브가 없습니다: $TOOL_TAR"
			exit 1
		}
		echo "   >> 자동화 툴 해제"
		mkdir -p "$TOOL_ROOT"
		_pb_extract_archive "$TOOL_TAR" "$TOOL_ROOT" "$STRIP" "자동화 툴" || exit 1
	fi

	if [[ "$BUNDLE_TAR" != "NONE" && -n "$BUNDLE_TAR" && "$BUNDLE_TAR" != "0" ]]; then
		[[ -f "$BUNDLE_TAR" ]] || {
			echo "   ❌ 검증 이미지 묶음이 없습니다: $BUNDLE_TAR"
			exit 1
		}
		[[ -d "$TOOL_ROOT" ]] || {
			echo "   ❌ TOOL_ROOT 가 없습니다: $TOOL_ROOT"
			exit 1
		}
		_pb_pipeline_bundle_to_images "$BUNDLE_TAR" "$TOOL_ROOT"
	fi
}

if [[ "${1:-}" == "--pipeline-remote-unpack" ]]; then
	shift
	[[ $# -eq 4 ]] || {
		echo "사용: bash -s -- --pipeline-remote-unpack TOOL_ROOT TOOL_TAR BUNDLE_TAR STRIP < biz-unpack.sh" >&2
		exit 1
	}
	_run_pipeline_remote_unpack "$1" "$2" "$3" "$4"
	exit 0
fi

if [[ "${1:-}" == "--pipeline-resolve-project-root" ]]; then
	shift
	[[ $# -eq 1 ]] || {
		echo "사용: bash -s -- --pipeline-resolve-project-root TOOL_ROOT < biz-unpack.sh" >&2
		exit 1
	}
	_pb_resolve_project_root "$1"
	exit $?
fi

# --- (B) 수동: docker_src · helm_src ---

THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$THIS_DIR/../../.." && pwd)"

# 사용법 출력 후 종료
usage() {
	echo "사용:"
	echo "  (파이프라인) bash -s -- --pipeline-resolve-project-root TOOL_ROOT < $0"
	echo "  (파이프라인) bash -s -- --pipeline-remote-unpack TOOL_ROOT TOOL_TAR BUNDLE_TAR STRIP < $0"
	echo "  (수동)       bash $0 <docker_src> <helm_src>"
	echo "  docker_src / helm_src: Biz 절대경로 (디렉터리 또는 압축 파일)"
	echo "  두 인자가 같으면: 묶음 1개 (docker/, helm/ 하위)"
	exit 1
}

[[ $# -ge 2 ]] || usage

docker_src="$1"
helm_src="$2"
ddir="${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/images/docker"
hdir="${VL_CONFIG_DIR:-$PROJECT_ROOT/config}/images/helm"

# 단일 소스 → dest (디렉터리 복사·압축 해제)
extract_one() {
	local src="$1" dest_dir="$2" label="$3"

	[[ -n "$src" ]] || {
		echo "⚠️ ${label}: 경로가 비어 있어 건너뜁니다."
		return 0
	}
	[[ -e "$src" ]] || {
		echo "❌ ${label}: 경로가 없습니다: $src"
		return 1
	}

	mkdir -p "$dest_dir"
	local dest_abs
	dest_abs="$(cd "$dest_dir" && pwd)"

	if [[ -d "$src" ]]; then
		local src_abs
		src_abs="$(cd "$src" && pwd)"
		if [[ "$dest_abs" == "$src_abs" ]]; then
			echo "→ ${label}: 소스와 대상이 같아 건너뜁니다: $dest_abs"
			return 0
		fi
		if [[ "$dest_abs" == "$src_abs/"* ]]; then
			echo "❌ ${label}: 소스가 대상의 상위라 복사할 수 없습니다."
			echo "   툴 루트가 아닌 docker/helm 전용 폴더를 지정하세요."
			return 1
		fi
		echo "→ ${label}: 디렉터리 복사 $src_abs → $dest_abs"
		cp -a "${src_abs}/." "${dest_abs}/"
		return 0
	fi

	echo "→ ${label}: 압축 해제 $src → $dest_dir"
	_pb_extract_archive "$src" "$dest_dir" "" "$label"
}

# 묶음 1개 → docker/helm 분리 배치
extract_bundle_same_path() {
	local src="$1" dest_d="$2" dest_h="$3"

	if [[ -f "$src" ]]; then
		echo "━━ 묶음 파일 1개 → docker/helm 분리 배치 ━━"
		local tmp
		tmp="$(mktemp -d)"
		if ! _pb_extract_archive "$src" "$tmp" "" "묶음"; then
			rm -rf "$tmp"
			return 1
		fi
		if ! _pb_apply_bundle_layout "$tmp" "$dest_d" "$dest_h" "cp" "묶음 아카이브"; then
			rm -rf "$tmp"
			return 1
		fi
		rm -rf "$tmp"
		return 0
	fi

	if [[ -d "$src" ]]; then
		local src_abs
		src_abs="$(cd "$src" && pwd)"
		echo "━━ 묶음 디렉터리 → docker/helm 분리 배치 ━━"
		_pb_apply_bundle_layout "$src_abs" "$dest_d" "$dest_h" "cp" "묶음 디렉터리"
		return $?
	fi

	echo "❌ 묶음: 파일 또는 디렉터리가 아닙니다: $src"
	return 1
}

echo "━━ Biz 로컬: 이미지·차트 배치 (PROJECT_ROOT=$PROJECT_ROOT) ━━"

if [[ "$docker_src" == "$helm_src" ]]; then
	extract_bundle_same_path "$docker_src" "$ddir" "$hdir" || exit 1
else
	extract_one "$docker_src" "$ddir" "Docker" || exit 1
	extract_one "$helm_src" "$hdir" "Helm" || exit 1
fi
echo "✅ Biz에서 config/images 반영 완료"
