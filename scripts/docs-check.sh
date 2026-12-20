#!/usr/bin/env bash
# Checks the form of the Markdown pages of the docs. The docs workflow
# runs it before the build of the site.
#
# A heading must not start with a written number, such as "## 1. Bake":
# the site numbers the headings itself, so the page would show two
# numbers. Lines in fenced code blocks do not count.
#
#   scripts/docs-check.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
faults=$(find docs README.md -name '*.md' -not -path 'docs/dev/*' -print0 |
    xargs -0 awk '
        FNR == 1 { fence = 0 }
        /^ *(```|~~~)/ { fence = !fence; next }
        !fence && /^#{1,6} +[0-9]+[.)] / { print FILENAME ":" FNR ": " $0 }
    ')
if [ -n "$faults" ]; then
    echo "$faults"
    echo "A heading starts with a written number. The site numbers the headings: remove the number."
    exit 1
fi
echo "ok: no heading starts with a written number"
