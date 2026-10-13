#!/bin/bash

log() {
  printf '\n==> %s\n' "$*"
}

die() {
  printf '오류: %s\n' "$*" >&2
  exit 1
}

version_gt() {
  [[ "$1" == "$2" ]] && return 1
  local lowest
  lowest="$(printf '%s\n%s\n' "$1" "$2" | sort -V)"
  [[ "${lowest%%$'\n'*}" != "$1" ]]
}

is_glibc_core() {
  case "$1" in
    linux-vdso.so.1|ld-linux-x86-64.so.2|libc.so.6|libm.so.6|libdl.so.2|libpthread.so.0|librt.so.1|libresolv.so.2|libutil.so.1|libnss_*)
      return 0
      ;;
  esac
  return 1
}

max_glibc() {
  "$NODE" "$SCRIPT_DIR/lib/elf.cjs" glibc "$1"
}

chrome_binary() {
  local name bin
  for name in chrome-headless-shell headless_shell chrome; do
    bin="$(find "$BROWSERS" -type f -name "$name" -print -quit || true)"
    if [[ -n "$bin" ]]; then
      printf '%s\n' "$bin"
      return 0
    fi
  done
  return 1
}

refresh_staging_path() {
  STAGING_LIBPATH=""
  local dirs
  dirs="$(
    find "$STAGING" -type f -name '*.so*' -printf '%h\n' 2>/dev/null | sort -u || true
  )"
  [[ -n "$dirs" ]] || return 0
  STAGING_LIBPATH="$(printf '%s\n' "$dirs" | paste -sd: -)"
}

extract_rpm() {
  mkdir -p "$2"
  "$NODE" "$SCRIPT_DIR/lib/extract-package.cjs" rpm "$1" "$2"
}

extract_deb() {
  mkdir -p "$2"
  "$NODE" "$SCRIPT_DIR/lib/extract-package.cjs" deb "$1" "$2"
}

read_dep_specs() {
  local file="$1"
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" ]] && continue
    printf '%s\n' "$line"
  done < "$file"
}

package_archive_present() {
  local name="$1"
  local dir="$2"
  local suffix="$3"
  find "$dir" -name "${name}${suffix}" -print -quit 2>/dev/null | grep -q .
}

download_one_package() {
  local name="$1"
  case "$PM" in
    apt)
      apt-get install \
        --download-only \
        --no-install-recommends \
        -y \
        -o "Dir::Cache::Archives=${DEBDIR}" \
        "$name"
      # 이미 설치된 패키지는 download-only 가 파일을 받지 않습니다.
      if ! package_archive_present "$name" "$DEBDIR" '_*.deb'; then
        (cd "$DEBDIR" && apt-get download "$name")
      fi
      ;;
    dnf)
      dnf install -y --downloadonly --downloaddir="$RPMDIR" "$name"
      if ! package_archive_present "$name" "$RPMDIR" '-*.rpm'; then
        dnf download -y --downloaddir="$RPMDIR" "$name"
      fi
      ;;
    zypper)
      zypper -n --no-refresh --pkg-cache-dir "$RPMDIR" install --download-only "$name" < /dev/null
      if ! package_archive_present "$name" "$RPMDIR" '-*.rpm'; then
        (cd "$RPMDIR" && zypper -n download "$name")
      fi
      ;;
    *)
      die "알 수 없는 패키지 관리자: $PM"
      ;;
  esac
}

download_spec() {
  local spec="$1"
  local name
  local IFS='|'
  read -r -a names <<< "$spec"
  for name in "${names[@]}"; do
    log "패키지 파일만 받는 중: $name"
    if download_one_package "$name"; then
      return 0
    fi
    printf '  %s 는 이 OS에 없습니다. 다음 이름을 시도합니다.\n' "$name"
  done
  return 1
}

extract_downloaded_packages() {
  local rpm deb
  mkdir -p "$STAGING"
  case "$PM" in
    apt)
      shopt -s nullglob
      for deb in "$DEBDIR"/*.deb; do
        extract_deb "$deb" "$STAGING"
      done
      shopt -u nullglob
      ;;
    dnf)
      shopt -s nullglob
      for rpm in "$RPMDIR"/*.rpm; do
        extract_rpm "$rpm" "$STAGING"
      done
      shopt -u nullglob
      ;;
    zypper)
      while IFS= read -r rpm; do
        [[ -n "$rpm" ]] || continue
        extract_rpm "$rpm" "$STAGING"
      done < <(find "$RPMDIR" -name '*.rpm' -print)
      ;;
  esac
  refresh_staging_path
}

resolve_soname_package() {
  local so="$1"
  local name=""
  case "$PM" in
    apt)
      name="$(
        apt-file search -x "/${so}$" 2>/dev/null \
          | awk -F: 'NR == 1 { print $1; exit }' \
          || true
      )"
      ;;
    dnf)
      name="$(
        dnf -q repoquery --whatprovides "$so" --qf '%{name}\n' 2>/dev/null \
          | awk 'NR == 1 { print; exit }' \
          || true
      )"
      ;;
    zypper)
      name="$(
        zypper --non-interactive --no-refresh search --provides "$so" 2>/dev/null \
          | awk -F'|' 'NF >= 2 && $2 ~ /[A-Za-z0-9]/ && $2 !~ /Name/ {
              gsub(/^[ \t]+|[ \t]+$/, "", $2)
              print $2
              exit
            }' \
          || true
      )"
      ;;
  esac
  printf '%s\n' "$name"
}

copy_library() {
  local path="$1"
  local soname
  [[ -f "$path" ]] || return 1
  soname="$("$NODE" "$SCRIPT_DIR/lib/elf.cjs" soname "$path")"
  [[ -n "$soname" ]] || soname="$(basename "$path")"
  is_glibc_core "$soname" && return 1
  if [[ -f "$SYSLIB/$soname" ]]; then
    return 1
  fi
  cp -L "$path" "$SYSLIB/$soname"
  printf '%s\n' "$SYSLIB/$soname" >> "$WORK/copied.list"
}

ldd_report() {
  local bin="$1"
  local report="$2"
  : > "$report"
  if [[ -n "${STAGING_LIBPATH:-}" ]]; then
    LD_LIBRARY_PATH="$STAGING_LIBPATH" ldd "$bin" > "$WORK/ldd.raw" 2>&1 || true
  else
    ldd "$bin" > "$WORK/ldd.raw" 2>&1 || true
  fi
  local line soname path
  while IFS= read -r line; do
    if [[ "$line" == *"not found"* ]]; then
      soname="${line%% =>*}"
      soname="${soname#"${soname%%[![:space:]]*}"}"
      soname="${soname%"${soname##*[![:space:]]}"}"
      printf 'MISSING %s\n' "$soname" >> "$report"
    elif [[ "$line" == *"=>"* ]]; then
      soname="$(awk '{print $1}' <<< "$line")"
      path="$(awk '{print $3}' <<< "$line")"
      [[ "$path" == /* ]] || continue
      printf 'FOUND %s %s\n' "$soname" "$path" >> "$report"
    fi
  done < "$WORK/ldd.raw"
}

collect_shared_libs() {
  local queue_file="$WORK/scan.queue"
  local scanned="$WORK/scanned.list"
  local report missing so pkg bin
  : > "$queue_file"
  : > "$scanned"
  : > "$WORK/copied.list"
  : > "$WORK/missing.tried"

  browser_executables >> "$queue_file"

  [[ -s "$queue_file" ]] || die "Playwright 브라우저 실행 파일을 찾지 못했습니다."

  local pass
  for pass in 1 2 3 4 5 6; do
    local added=0
    while IFS= read -r bin; do
      [[ -f "$bin" ]] || continue
      if grep -Fxq "$bin" "$scanned"; then
        continue
      fi
      printf '%s\n' "$bin" >> "$scanned"
      report="$WORK/ldd.report"
      ldd_report "$bin" "$report"
      while IFS= read -r line; do
        case "$line" in
          FOUND\ *)
            path="${line#FOUND }"
            path="${path#* }"
            if copy_library "$path"; then
              added=1
            fi
            ;;
          MISSING\ *)
            so="${line#MISSING }"
            is_glibc_core "$so" && continue
            if [[ -f "$SYSLIB/$so" ]]; then
              continue
            fi
            if grep -Fxq "$so" "$WORK/missing.tried"; then
              continue
            fi
            printf '%s\n' "$so" >> "$WORK/missing.tried"
            pkg="$(resolve_soname_package "$so" || true)"
            if [[ -z "$pkg" ]]; then
              printf '패키지를 찾지 못한 라이브러리: %s\n' "$so" >&2
              continue
            fi
            log "빠져 있던 라이브러리 패키지를 추가 수신: $so -> $pkg"
            download_spec "$pkg" || die "$so 를 제공하는 $pkg 를 받지 못했습니다."
            extract_downloaded_packages
            added=1
            ;;
        esac
      done < "$report"
    done < "$queue_file"

    if [[ -s "$WORK/copied.list" ]]; then
      cat "$WORK/copied.list" >> "$queue_file"
      : > "$WORK/copied.list"
    fi
    if [[ "$added" -eq 0 ]]; then
      break
    fi
    : > "$scanned"
  done

  missing="$(
    browser_executables | while IFS= read -r bin; do
      ldd_report "$bin" "$WORK/final.ldd"
      awk '/^MISSING / {print $2}' "$WORK/final.ldd"
    done | sort -u
  )"
  local leftover=""
  local item
  while IFS= read -r item; do
    [[ -z "$item" ]] && continue
    is_glibc_core "$item" && continue
    [[ -f "$SYSLIB/$item" ]] && continue
    leftover="${leftover}${item}"$'\n'
  done <<< "$missing"
  if [[ -n "$leftover" ]]; then
    printf '번들에 넣지 못한 라이브러리:\n%s\n' "$leftover" >&2
    die "공유 라이브러리 수집이 끝나지 않았습니다."
  fi

  # ldd 에 나오지 않습니다. Chromium 이 HTTPS 에서 dlopen 합니다.
  copy_nss_modules
}

copy_nss_modules() {
  local name source
  [[ -d "${STAGING:-}" ]] || return 0
  for name in \
    libsoftokn3.so \
    libfreeblpriv3.so \
    libfreebl3.so \
    libnssckbi.so \
    libsqlite3.so.0
  do
    [[ -f "$SYSLIB/$name" ]] && continue
    source="$(
      find "$STAGING" /usr/lib /usr/lib64 /lib /lib64 \( -type f -o -type l \) \
        \( -name "$name" -o -name "$name.*" \) -print -quit 2>/dev/null || true
    )"
    [[ -n "$source" ]] || continue
    cp -L "$source" "$SYSLIB/$name"
    log "NSS 모듈 포함: $name"
  done
  if [[ -f "$SYSLIB/libnss3.so" && ! -f "$SYSLIB/libsoftokn3.so" ]]; then
    die "libnss3 는 있는데 libsoftokn3.so 가 없습니다. HTTPS 접속에서 브라우저가 종료됩니다."
  fi
}

browser_executables() {
  find "$BROWSERS" -type f \( \
    -name headless_shell -o \
    -name chrome-headless-shell -o \
    -name chrome -o \
    -name ffmpeg -o \
    -name ffmpeg-linux -o \
    -name chrome_crashpad_handler \
  \) -print
}

patch_bundle_rpath() {
  local bin dir rel so
  while IFS= read -r bin; do
    [[ -f "$bin" ]] || continue
    "$NODE" "$SCRIPT_DIR/lib/elf.cjs" dynamic "$bin" || continue
    dir="$(dirname "$bin")"
    rel="$("$NODE" -e 'const path=require("path"); process.stdout.write(path.relative(process.argv[1], process.argv[2]))' "$dir" "$SYSLIB")"
    patchelf --force-rpath --set-rpath "\$ORIGIN:\$ORIGIN/${rel}" "$bin"
    "$NODE" "$SCRIPT_DIR/lib/elf.cjs" fix-align "$bin"
  done < <(browser_executables)

  find "$SYSLIB" -maxdepth 1 -type f -print | while IFS= read -r so; do
    "$NODE" "$SCRIPT_DIR/lib/elf.cjs" dynamic "$so" || continue
    patchelf --force-rpath --set-rpath '$ORIGIN' "$so"
    "$NODE" "$SCRIPT_DIR/lib/elf.cjs" fix-align "$so"
  done
}

fetch_ubuntu_runtime() {
  local packages_gz="$WORK/ubuntu-Packages.gz"
  local packages="$WORK/ubuntu-Packages"
  local base="http://archive.ubuntu.com/ubuntu"
  local url="http://archive.ubuntu.com/ubuntu/dists/jammy-updates/main/binary-amd64/Packages.gz"
  local pkg file deb
  mkdir -p "$WORK/ubuntu-libc"
  curl -fsSL --retry 3 -o "$packages_gz" "$url"
  gzip -dc "$packages_gz" > "$packages"
  for pkg in libc6 libgcc-s1 libstdc++6; do
    file="$(
      awk -v pkg="$pkg" '
        $1 == "Package:" { p = $2 }
        $1 == "Filename:" && p == pkg { print $2; exit }
      ' "$packages"
    )"
    [[ -n "$file" ]] || die "Ubuntu 22.04 패키지를 찾지 못했습니다: $pkg"
    deb="$WORK/$(basename "$file")"
    log "Ubuntu 22.04 호환 라이브러리 다운로드: $pkg"
    curl -fsSL --retry 3 -o "$deb" "$base/$file"
    extract_deb "$deb" "$WORK/ubuntu-libc"
  done

  local source base_name
  while IFS= read -r source; do
    base_name="$(basename "$source")"
    case "$base_name" in
      libc.so.6|libm.so.6|libdl.so.2|libpthread.so.0|librt.so.1|libresolv.so.2|libnss_dns.so.2|libnss_files.so.2|libnss_compat.so.2|ld-linux-x86-64.so.2|libgcc_s.so.1|libstdc++.so.6)
        cp -L "$source" "$SYSLIB/$base_name"
        ;;
    esac
  done < <(find "$WORK/ubuntu-libc" -type f -print)
  [[ -f "$SYSLIB/ld-linux-x86-64.so.2" ]] || die "Ubuntu 동적 링커를 풀지 못했습니다."
  [[ -f "$SYSLIB/libc.so.6" ]] || die "Ubuntu libc 를 풀지 못했습니다."
}
