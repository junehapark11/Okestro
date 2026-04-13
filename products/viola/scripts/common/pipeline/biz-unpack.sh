#!/bin/bash
# Biz: 툴·검증 아카이브 해제 → config/images/docker·helm 반영 (파이프라인 [2] + 수동)
#
# (A) 통합 파이프라인: Deploy 가 ssh 로 stdin 전달
#     bash -s -- --pipeline-remote-unpack <TOOL_ROOT> <TOOL_TAR|NONE> <BUNDLE_TAR|NONE> <STRIP> < biz-unpack.sh
#
# (B) 수동: docker·helm 소스만 반영
#     bash scripts/common/pipeline/biz-unpack.sh <docker_src> <helm_src>

set -euo pipefail

# ---------- (A) 파이프라인 원격 해제 (THIS_DIR 불필요: bash -s stdin 실행 시 BASH_SOURCE 가 '-' 일 수 있음) ----------
# TOOL_ROOT 가 /tmp/bqa 이고 tar 가 automation-unified/ 한 겹을 두는 경우 → .../automation-unified/products/viola 가 VIOLA 루트
# 검증 이미지는 툴 tar에 없고 묶음 tar에서만 채워지므로, 루트 판별은 main.sh·pipeline.sh 마커로도 허용한다.
_pb_is_viola_tool_root() {
	local dir="${1:-}"
	[[ -n "$dir" && -d "$dir" && -f "$dir/main.sh" && -f "$dir/scripts/common/pipeline/pipeline.sh" ]]
}

_pb_pipeline_resolve_project_root() {
	local base="$1"
	if [[ ! -d "$base" ]]; then
		echo "   ❌ TOOL_ROOT 디렉터리가 없습니다: $base" >&2
		return 1
	fi
	# 이미 docker/helm 이 채워진 레거시 트리
	if [[ -d "$base/config/images/docker" && -d "$base/config/images/helm" ]]; then
		echo "$base"
		return 0
	fi
	# BIZ_TOOL_ROOT 가 VIOLA 제품 디렉터리를 가리키는 경우
	if _pb_is_viola_tool_root "$base"; then
		echo "$base"
		return 0
	fi
	# 통합 레포 루트(…/automation-unified)만 지정된 경우
	if _pb_is_viola_tool_root "${base}/products/viola"; then
		echo "${base}/products/viola"
		return 0
	fi
	# Biz 스테이징 관례: TOOL_ROOT/automation-unified/products/viola (tar 한 겹)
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
		else
			vroot="$d/products/viola"
			if _pb_is_viola_tool_root "$vroot"; then
				cand="$vroot"
			fi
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
	echo "   ❌ ${base} 에서 VIOLA 자동화 툴 루트를 찾지 못했습니다. (기대: .../products/viola 에 main.sh·scripts/common/pipeline/pipeline.sh, 또는 config/images/docker·helm) 툴 tar 해제 여부를 확인하세요." >&2
	return 1
}

_pb_pipeline_mv_dir_contents() {
	local _src="$1" _dst="$2" _label="$3"
	mkdir -p "$_dst"
	shopt -s dotglob nullglob
	local _items=()
	# shellcheck disable=SC2206
	_items=("${_src}"/*)
	if ((${#_items[@]} == 0)); then
		echo "   ⚠️ ${_label}: 옮길 항목 없음 — $_src"
		return 0
	fi
	mv "${_items[@]}" "$_dst/"
}

_pb_pipeline_bundle_extract_and_move() {
	local bundle="$1" tool_root="$2"
	local proj
	if ! proj="$(_pb_pipeline_resolve_project_root "$tool_root")"; then
		exit 1
	fi
	local DDIR="${proj}/config/images/docker"
	local HDIR="${proj}/config/images/helm"
	local stage
	stage="$(mktemp -d)"
	trap "rm -rf $(printf '%q' "$stage")" EXIT
	echo ""
	echo "   ━━ [Biz] (2) 검증 이미지 파일 압축 해제 (임시: $stage) ━━"
	echo ""
	case "$bundle" in
		*.tar.gz|*.tgz) tar -zxvf "$bundle" -C "$stage" ;;
		*.tar) tar -xvf "$bundle" -C "$stage" ;;
		*.zip)
			command -v unzip >/dev/null 2>&1 || {
				echo "   ❌ unzip 필요: $bundle"
				echo ""
				exit 1
			}
			unzip -o "$bundle" -d "$stage"
			;;
		*)
			echo "   ❌ 검증 묶음: 지원 형식 .tar, .tar.gz, .tgz, .zip — $bundle"
			echo ""
			exit 1
			;;
	esac
	local sd sh
	sd=""
	sh=""
	if [[ -d "$stage/docker" && -d "$stage/helm" ]]; then
		sd="$stage/docker"
		sh="$stage/helm"
	elif [[ -d "$stage/images/docker" && -d "$stage/images/helm" ]]; then
		sd="$stage/images/docker"
		sh="$stage/images/helm"
	elif [[ -d "$stage/config/images/docker" && -d "$stage/config/images/helm" ]]; then
		sd="$stage/config/images/docker"
		sh="$stage/config/images/helm"
	else
		echo "   ❌ 묶음 tar/zip 안에 docker·helm/, images/docker·helm/, 또는 config/images/docker·helm/ 가 없습니다."
		echo ""
		ls -la "$stage" 2>/dev/null || true
		exit 1
	fi
	mkdir -p "$DDIR" "$HDIR"
	echo ""
	echo "   ━━ [Biz] docker·helm 이미지 → 자동화 tool 내의 config/images 경로로 이동 ━━"
	echo ""
	echo "   → (3) mv ${sd}/*  →  ${DDIR}/"
	_pb_pipeline_mv_dir_contents "$sd" "$DDIR" "docker"
	echo "   → (4) mv ${sh}/*  →  ${HDIR}/"
	_pb_pipeline_mv_dir_contents "$sh" "$HDIR" "helm"
	trap - EXIT
	rm -rf "$stage"
}

_run_pipeline_remote_unpack() {
	local TOOL_ROOT="$1" TOOL_TAR="$2" BUNDLE_TAR="$3" STRIP="$4"

	if [[ "$TOOL_TAR" != "NONE" && -n "$TOOL_TAR" && "$TOOL_TAR" != "0" ]]; then
		if [[ ! -f "$TOOL_TAR" ]]; then
			echo "   ❌ 자동화 툴 아카이브가 없습니다: $TOOL_TAR"
			exit 1
		fi
		echo ""
		echo "   ━━ [Biz] (1) 자동화 툴 파일 압축 해제 → ${TOOL_ROOT} ━━"
		mkdir -p "$TOOL_ROOT"
		case "$TOOL_TAR" in
			*.tar.gz|*.tgz) tar --strip-components="$STRIP" -zxvf "$TOOL_TAR" -C "$TOOL_ROOT" ;;
			*.tar) tar --strip-components="$STRIP" -xvf "$TOOL_TAR" -C "$TOOL_ROOT" ;;
			*.zip)
				command -v unzip >/dev/null 2>&1 || {
					echo "   ❌ unzip 필요: $TOOL_TAR"
					echo ""
					exit 1
				}
				unzip -o "$TOOL_TAR" -d "$TOOL_ROOT"
				;;
			*)
				echo "   ❌ 자동화 툴: 지원 형식 .tar, .tar.gz, .tgz, .zip — $TOOL_TAR"
				echo ""
				exit 1
				;;
		esac
	fi
	if [[ "$BUNDLE_TAR" != "NONE" && -n "$BUNDLE_TAR" && "$BUNDLE_TAR" != "0" ]]; then
		if [[ ! -f "$BUNDLE_TAR" ]]; then
			echo "   ❌ 검증 이미지 묶음이 없습니다: $BUNDLE_TAR"
			exit 1
		fi
		if [[ ! -d "$TOOL_ROOT" ]]; then
			echo "   ❌ TOOL_ROOT 가 없습니다: $TOOL_ROOT"
			exit 1
		fi
		_pb_pipeline_bundle_extract_and_move "$BUNDLE_TAR" "$TOOL_ROOT"
	fi
	echo ""
	echo "   ✅ [Biz] 압축 해제·배치 완료"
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
	_pb_pipeline_resolve_project_root "$1"
	exit $?
fi

THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$THIS_DIR/../../.." && pwd)"

# ---------- (B) 수동: docker_src helm_src ----------
usage() {
	echo "사용:"
	echo "  (파이프라인) bash -s -- --pipeline-resolve-project-root TOOL_ROOT < $0"
	echo "  (파이프라인) bash -s -- --pipeline-remote-unpack TOOL_ROOT TOOL_TAR BUNDLE_TAR STRIP < $0"
	echo "  (수동)       bash $0 <docker_src> <helm_src>"
	echo "  docker_src / helm_src: Biz 서버 내 절대경로 (디렉터리 또는 단일 압축 파일)"
	echo "  두 인자가 같으면: 묶음 아카이브 1개 또는 디렉터리 1개 (docker/, helm/ 하위)"
	exit 1
}

[[ $# -ge 2 ]] || usage

docker_src="$1"
helm_src="$2"

extract_one() {
	local src="$1"
	local dest_dir="$2"
	local label="$3"

	if [[ -z "$src" ]]; then
		echo "⚠️ ${label}: 경로가 비어 있어 건너뜁니다."
		return 0
	fi
	if [[ ! -e "$src" ]]; then
		echo "❌ ${label}: 경로가 없습니다: $src"
		return 1
	fi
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
	case "$src" in
		*.tar.gz|*.tgz)
			echo "→ ${label}: 압축 해제 (tar.gz) $src → $dest_dir"
			tar -xzf "$src" -C "$dest_dir"
			;;
		*.tar)
			echo "→ ${label}: 압축 해제 (tar) $src → $dest_dir"
			tar -xf "$src" -C "$dest_dir"
			;;
		*.zip)
			command -v unzip >/dev/null 2>&1 || {
				echo "❌ ${label}: unzip 필요"
				return 1
			}
			echo "→ ${label}: 압축 해제 (zip) $src → $dest_dir"
			unzip -o -q "$src" -d "$dest_dir"
			;;
		*)
			echo "❌ ${label}: 미지원 형식 (.tar, .tar.gz, .tgz, .zip 또는 디렉터리): $src"
			return 1
			;;
	esac
}

extract_bundle_from_archive() {
	local src="$1"
	local ddir="$2"
	local hdir="$3"
	local tmp
	tmp="$(mktemp -d)"

	case "$src" in
		*.tar.gz|*.tgz)
			tar -xzf "$src" -C "$tmp" || {
				rm -rf "$tmp"
				return 1
			}
			;;
		*.tar)
			tar -xf "$src" -C "$tmp" || {
				rm -rf "$tmp"
				return 1
			}
			;;
		*.zip)
			command -v unzip >/dev/null 2>&1 || {
				echo "❌ 묶음: unzip 필요"
				rm -rf "$tmp"
				return 1
			}
			unzip -o -q "$src" -d "$tmp" || {
				rm -rf "$tmp"
				return 1
			}
			;;
		*)
			rm -rf "$tmp"
			echo "❌ 묶음: 지원 형식 .tar, .tar.gz, .tgz, .zip: $src"
			return 1
			;;
	esac

	if ! _apply_bundle_layout "$tmp" "$ddir" "$hdir" "묶음 아카이브"; then
		rm -rf "$tmp"
		return 1
	fi
	rm -rf "$tmp"
	return 0
}

_apply_bundle_layout() {
	local root="$1"
	local ddir="$2"
	local hdir="$3"
	local label="$4"

	if [[ -d "$root/docker" && -d "$root/helm" ]]; then
		mkdir -p "$ddir" "$hdir"
		cp -a "$root/docker/." "$ddir/"
		cp -a "$root/helm/." "$hdir/"
		echo "→ ${label}: docker/, helm/ 레이아웃 적용"
		return 0
	fi
	if [[ -d "$root/images/docker" && -d "$root/images/helm" ]]; then
		mkdir -p "$ddir" "$hdir"
		cp -a "$root/images/docker/." "$ddir/"
		cp -a "$root/images/helm/." "$hdir/"
		echo "→ ${label}: images/docker · helm 레이아웃 적용"
		return 0
	fi
	if [[ -d "$root/config/images/docker" && -d "$root/config/images/helm" ]]; then
		mkdir -p "$ddir" "$hdir"
		cp -a "$root/config/images/docker/." "$ddir/"
		cp -a "$root/config/images/helm/." "$hdir/"
		echo "→ ${label}: config/images/docker · helm 레이아웃 적용"
		return 0
	fi
	echo "❌ 묶음: 최상위에 docker·helm/ 또는 images/docker·helm/ 가 필요합니다."
	return 1
}

extract_bundle_same_path() {
	local src="$1"
	local ddir="$2"
	local hdir="$3"

	if [[ -f "$src" ]]; then
		echo "━━ 묶음 파일 1개 → docker/helm 분리 배치 ━━"
		extract_bundle_from_archive "$src" "$ddir" "$hdir"
		return 0
	fi
	if [[ -d "$src" ]]; then
		local src_abs
		src_abs="$(cd "$src" && pwd)"
		echo "━━ 묶음 디렉터리 → docker/helm 분리 배치 ━━"
		if [[ -d "$src_abs/docker" && -d "$src_abs/helm" ]]; then
			mkdir -p "$ddir" "$hdir"
			cp -a "$src_abs/docker/." "$ddir/"
			cp -a "$src_abs/helm/." "$hdir/"
			echo "→ 묶음 디렉터리: docker/, helm/ 복사 완료"
			return 0
		fi
		if [[ -d "$src_abs/images/docker" && -d "$src_abs/images/helm" ]]; then
			mkdir -p "$ddir" "$hdir"
			cp -a "$src_abs/images/docker/." "$ddir/"
			cp -a "$src_abs/images/helm/." "$hdir/"
			echo "→ 묶음 디렉터리: images/docker · helm 복사 완료"
			return 0
		fi
		_apply_bundle_layout "$src_abs" "$ddir" "$hdir" "묶음 디렉터리"
		return 0
	fi
	echo "❌ 묶음: 파일 또는 디렉터리가 아닙니다: $src"
	return 1
}

ddir="$PROJECT_ROOT/config/images/docker"
hdir="$PROJECT_ROOT/config/images/helm"
echo "━━ Biz 로컬: 이미지·차트 배치 (PROJECT_ROOT=$PROJECT_ROOT) ━━"

if [[ "$docker_src" == "$helm_src" ]]; then
	extract_bundle_same_path "$docker_src" "$ddir" "$hdir" || exit 1
	echo "✅ Biz에서 config/images 반영 완료"
	exit 0
fi

extract_one "$docker_src" "$ddir" "Docker" || exit 1
extract_one "$helm_src" "$hdir" "Helm" || exit 1
echo "✅ Biz에서 config/images 반영 완료"
