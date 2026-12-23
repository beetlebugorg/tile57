#!/usr/bin/env bash
# Builds the tests of the Go binding for a Windows target with the lowest Go
# version of go.mod. Go 1.25 and older generate another _cgo_export.h for
# Windows than Go 1.26, so a newer version hides a fault. It compiles and
# links the test program, and does not run it.
#
# Usage: go-windows.sh x86_64-windows-gnu | aarch64-windows-gnu
#   $ZIG is the Zig program (default: zig). The go command downloads the
#   toolchain when the host does not have it.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
ZIG="${ZIG:-zig}"
TARGET="${1:?usage: go-windows.sh TARGET}"
case "$TARGET" in
  x86_64-windows-gnu) arch=amd64 ;;
  aarch64-windows-gnu) arch=arm64 ;;
  *) echo "go-windows: no Windows target $TARGET" >&2; exit 2 ;;
esac
version="$(awk '$1 == "go" {print $2}' "$REPO/bindings/go/go.mod")"
case "$version" in *.*.*) ;; *) version="$version.0" ;; esac

# The binding links ../../zig-out/lib. A copy keeps the library of the host
# out of the search for tile57.lib.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bindings"
cp -R "$REPO/bindings/go" "$tmp/bindings/go"
cp -R "$REPO/include" "$tmp/include"
(cd "$REPO" && "$ZIG" build lib "-Dtarget=$TARGET" -Doptimize=fast --prefix "$tmp/zig-out")

cd "$tmp/bindings/go"
export GOTOOLCHAIN="go$version" GOOS=windows GOARCH="$arch" CGO_ENABLED=1
export CC="$ZIG cc -target $TARGET"
go version
go test -c -o "$tmp/tile57-test.exe" .
echo "go-windows: the tests of the binding build for $TARGET"
