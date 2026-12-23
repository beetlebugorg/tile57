#!/usr/bin/env bash
# Write the style template of the npm package, build the wasm style engine with
# it, and copy the wasm into the package. Both files are in git, so run this
# after each change of the style. ZIG_FLAGS goes to each zig build.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export PATH="$HOME/.local/bin:$PATH"

cd "$ROOT"
# shellcheck disable=SC2086
zig build install ${ZIG_FLAGS:-}
"$ROOT/zig-out/bin/tile57" style -o "$ROOT/bindings/js/assets/template.json" \
  --source-tiles 'tile57://{z}/{x}/{y}' --minzoom 5 --maxzoom 16 \
  --sprite sprite --glyphs 'glyphs/{fontstack}/{range}.pbf'
# shellcheck disable=SC2086
zig build wasm ${ZIG_FLAGS:-}
cp "$ROOT/zig-out/bin/style-engine.wasm" "$ROOT/bindings/js/style-engine.wasm"
echo "copied style-engine.wasm -> bindings/js/ ($(wc -c < "$ROOT/bindings/js/style-engine.wasm") bytes)"
