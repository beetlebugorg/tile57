#!/usr/bin/env bash
# Renders the pictures of the docs from the sample chart of the repository
# (bindings/go/testdata/US5MD1MC.000, NOAA, Annapolis) into
# docs/docs/img/gen/. The docs workflow runs it before the build of the
# site. The pictures are not in git: .gitignore lists docs/docs/img/gen/.
#
#   zig build
#   scripts/docs-images.sh [path/to/tile57]
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tile57="${1:-$root/zig-out/bin/tile57}"
out="$root/docs/docs/img/gen"
work="$root/zig-out/docs-images"

rm -rf "$out" "$work"
mkdir -p "$out" "$work"
cp "$root/bindings/go/testdata/US5MD1MC.000" "$work/"
cd "$work"
"$tile57" bake US5MD1MC.000 -o out 2>/dev/null

view=-76.48,38.974,15
for palette in day dusk night; do
    "$tile57" png out --view "$view" --size 800x600 --palette "$palette" -o "$out/annapolis-$palette.png" 2>/dev/null
done
# The top of the main page, wide and for a phone.
"$tile57" png US5MD1MC.000 --view -76.4640,38.9725,14.8 --scale 1.4 --no-other --size 1800x900 -o "$out/home.png" 2>/dev/null
"$tile57" png US5MD1MC.000 --view -76.4720,38.9725,14.8 --scale 1.4 --no-other --size 1000x1000 -o "$out/home-phone.png" 2>/dev/null
"$tile57" pdf out --view "$view" --size 800x600 -o "$out/annapolis.pdf" 2>/dev/null
"$tile57" png out --view "$view" --size 800x600 --over-image -o "$out/annapolis-over-image.png" 2>/dev/null
# All pictures of a page come from the folder, so that one view has one size.
"$tile57" png out --view "$view" --size 800x600 --safety 5 --feet -o "$out/annapolis-safety-5-feet.png" 2>/dev/null
"$tile57" png out --view "$view" --size 800x600 --no-soundings -o "$out/annapolis-safety-10.png" 2>/dev/null
"$tile57" png out --view "$view" --size 800x600 --no-soundings --safety 5 --safety-depth 5 -o "$out/annapolis-safety-5.png" 2>/dev/null
"$tile57" png out --view "$view" --size 800x600 --no-other --no-soundings -o "$out/annapolis-standard.png" 2>/dev/null
"$tile57" png out --view "$view" --size 800x600 --soundings -o "$out/annapolis-soundings.png" 2>/dev/null
"$tile57" png out --view "$view" --size 800x600 --dq -o "$out/annapolis-dq.png" 2>/dev/null
"$tile57" png out --view -76.46,38.96,13 --size 800x600 -o "$out/annapolis-z13.png" 2>/dev/null
"$tile57" png out --view -76.4725,38.9471,16 --size 800x400 -o "$out/lake-ogleton-z16.png" 2>/dev/null
for zoom in 12.9 13; do
    "$tile57" png out --view "-76.4725,38.9471,$zoom" --size 400x300 --no-soundings --no-shallow-dangers -o "$out/lake-ogleton-z$zoom.png" 2>/dev/null
done
"$tile57" png US5MD1MC.000 14 4711 6263 --size 512 -o "$out/tile-14-4711-6263.png" 2>/dev/null
ls "$out"
