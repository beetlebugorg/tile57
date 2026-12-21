#!/bin/sh
# A fake build program for the test of the exec adapter: CELL OUTDIR.
test -f "$1" || { echo "no cell $1" >&2; exit 1; }
echo "$1" > "$2/built.txt"
