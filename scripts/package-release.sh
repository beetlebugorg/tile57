#!/usr/bin/env bash
# Stage a built tree into the release archive for one target, and — when a
# Debian architecture is given — the matching .deb. Run it after
# `zig build -Dtarget=<target> -Doptimize=fast`, and for Windows also after
# the build of the DLL into zig-out-dll (release.yml); everything lands in
# dist/. Invoked per target by .github/workflows/release.yml.
#
# Usage: package-release.sh <version> <target> [deb-arch]
set -euo pipefail

version="$1"
target="$2"
deb_arch="${3:-}"

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/dist"
name="tile57-$version-$target"
stage="$out/$name"

exe=tile57
case "$target" in *windows*) exe=tile57.exe ;; esac

rm -rf "$stage"
mkdir -p "$stage/bin" "$stage/lib" "$stage/include"
cp "$root/zig-out/bin/$exe" "$stage/bin/"
cp "$root"/zig-out/lib/* "$stage/lib/"
# Windows: the DLL and its import library too, which release.yml builds with
# -Dshared=true into zig-out-dll. A C program links lib/dll/tile57.lib and runs
# with tile57.dll beside it. The import library has a folder of its own: in
# lib/ beside libtile57.a, -ltile57 of Zig chooses it first, and a program that
# linked the static library then needed the DLL with no word about it.
case "$target" in
  *windows*)
    mkdir -p "$stage/lib/dll"
    cp "$root/zig-out-dll/bin/tile57.dll" "$stage/bin/"
    cp "$root/zig-out-dll/lib/tile57.lib" "$stage/lib/dll/"
    ;;
esac
# The header ships with the tag in its macros. The committed file holds the
# 0.0.0 sentinel, so cutting a release leaves the tree as it is.
IFS=. read -r v_major v_minor v_patch <<<"${version%%-*}"
sed -e "s/^#define TILE57_VERSION_MAJOR .*/#define TILE57_VERSION_MAJOR $v_major/" \
    -e "s/^#define TILE57_VERSION_MINOR .*/#define TILE57_VERSION_MINOR $v_minor/" \
    -e "s/^#define TILE57_VERSION_PATCH .*/#define TILE57_VERSION_PATCH $v_patch/" \
    "$root/include/tile57.h" > "$stage/include/tile57.h"
cp "$root/LICENSE" "$root/THIRD_PARTY_LICENSES.md" "$root/README.md" "$stage/"

cd "$out"
case "$target" in
  *windows*) rm -f "$name.zip" && zip -qrX "$name.zip" "$name" ;;
  # Without the name of who built it. The tar of macOS has other words for that.
  *)
    owner=(--owner=0 --group=0)
    if tar --version | grep -q bsdtar; then owner=(--uid 0 --gid 0 --uname '' --gname ''); fi
    tar -c -z -f "$name.tar.gz" "${owner[@]}" "$name" ;;
esac

# The same payload under /usr, for `apt install ./tile57_*.deb`. There is no
# apt repository — the .deb is a release asset.
if [ -n "$deb_arch" ]; then
  # dpkg reads `0.4.0-rc1` as upstream 0.4.0 with revision rc1, which sorts
  # AFTER plain 0.4.0 and makes the final release look like a downgrade. `~`
  # is the separator that sorts before, so 0.4.0~rc1 upgrades to 0.4.0.
  # The name of the file keeps the dash: GitHub changes a `~` in the name of
  # a release file, and SHA256SUMS would then name another file.
  deb_version="$(printf '%s' "$version" | sed 's/-/~/')"
  pkg="$out/deb"
  rm -rf "$pkg"
  mkdir -p "$pkg/DEBIAN" "$pkg/usr/bin" "$pkg/usr/lib" "$pkg/usr/include" \
           "$pkg/usr/share/doc/tile57"
  install -m755 "$stage/bin/tile57" "$pkg/usr/bin/"
  install -m644 "$stage/lib/libtile57.a" "$pkg/usr/lib/"
  install -m644 "$stage/include/tile57.h" "$pkg/usr/include/"
  install -m644 "$root/LICENSE" "$pkg/usr/share/doc/tile57/copyright"
  install -m644 "$root/THIRD_PARTY_LICENSES.md" "$pkg/usr/share/doc/tile57/"
  cat > "$pkg/DEBIAN/control" <<EOF
Package: tile57
Version: $deb_version
Architecture: $deb_arch
Maintainer: Jeremy Collins <jeremy.collins@beetlebug.org>
Section: science
Priority: optional
Homepage: https://github.com/beetlebugorg/tile57
Description: Nautical chart engine for IHO S-101 and S-57 charts
 tile57 reads IHO S-101 and S-57 electronic navigational charts and renders
 them with the official IHO S-101 Portrayal Catalogue: vector tiles with a
 matching MapLibre S-52 style, a draw-ready GPU scene, PNG, and PDF. It also
 reads raster charts (MBTiles, BSB/KAP) and draws the official chart over
 them. Ships the tile57 CLI plus libtile57.a and its C header.
 .
 Not for navigation.
EOF
  dpkg-deb --build --root-owner-group "$pkg" "$out/tile57_${version}_${deb_arch}.deb"
  rm -rf "$pkg"
fi

rm -rf "$stage"
ls -l "$out"
