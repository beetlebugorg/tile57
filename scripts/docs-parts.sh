#!/usr/bin/env bash
# The four parts of the site that take minutes to build: the wasm engine,
# the symbology app, the pictures of the docs, and the cases of the
# catalogue. The docs workflow keeps each in a cache of its own, with a key
# from all the files that go into it, and builds a part only when its key
# is new. So a change of text is on the site in two minutes.
#
#   scripts/docs-parts.sh key PART
#   scripts/docs-parts.sh keep PART PATH
#   scripts/docs-parts.sh summary PART...
#
# key prints the key of a part: the tree hashes in git of each input, this
# script, the workflow, and the version of Zig. The inputs of each part are
# the files of the package in build.zig.zon, all of vendor/, and for the
# symbology app and the cases, docs/catalogue. For the cases of the
# catalogue it adds the hash of each chart zip of NOAA in the cache
# ($CATALOGUE_CACHE, else ~/.cache/tile57-catalogue), so a new edition makes
# new cases: run `scripts/catalogue-cases.sh fetch` first. An input that is
# not in git stops it: a key that misses an input gives an old part.
#
# keep copies PATH, a file or a folder, into .parts/PART/out, and writes the
# commit of the build into .parts/PART/built-from. The workflow caches
# .parts/PART.
#
# summary prints a table in Markdown: for each part, whether this run built
# it or it came from the cache, and the commit that built it.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
parts=.parts

die() { echo "docs-parts: $*" >&2; exit 1; }

# The inputs of each part, as paths in git. A folder counts with all its
# files. The engine is the package of build.zig.zon (its list .paths),
# and all of vendor/: the build reads the submodules of the catalogue
# there when they are checked out.
inputs() {
    local engine
    engine="$(sed -n '/^ *\.paths = \.{/,/^ *},/p' build.zig.zon | sed 's,//.*,,' | grep -o '"[^"]*"' | tr -d '"' | tr '\n' ' ')"
    [ -n "$engine" ] || die "no list .paths in build.zig.zon"
    engine="$engine vendor"
    case $1 in
        wasm) echo "$engine" ;;
        # tools/symbology reads the files of docs/catalogue.
        symbology) echo "$engine docs/catalogue" ;;
        pictures) echo "$engine" ;;
        catalogue) echo "$engine docs/catalogue" ;;
        *) die "no part $1: wasm, symbology, pictures, or catalogue" ;;
    esac
}

key() {
    local part=$1 text p line
    text=$(
        for p in $(inputs "$part") scripts/docs-parts.sh .github/workflows/docs.yml; do
            line=$(git ls-tree HEAD -- "$p")
            [ -n "$line" ] || die "$p is not in git"
            echo "$line"
        done
        echo "zig $(zig version)"
        if [ "$part" = catalogue ]; then
            local zips="${CATALOGUE_CACHE:-$HOME/.cache/tile57-catalogue}/zips"
            if compgen -G "$zips/*.zip" > /dev/null; then
                (cd "$zips" && sha256sum -- *.zip)
            else
                echo "no zips"
            fi
        fi
    )
    echo "docs-$part-$(printf '%s\n' "$text" | sha256sum | cut -c1-40)"
}

keep() {
    local part=$1 from=$2
    [ -e "$from" ] || die "no $from"
    rm -rf "${parts:?}/$part"
    mkdir -p "$parts/$part/out"
    if [ -d "$from" ]; then
        cp -R "$from/." "$parts/$part/out/"
    else
        cp "$from" "$parts/$part/out/"
    fi
    git rev-parse HEAD > "$parts/$part/built-from"
    : > "$parts/$part.new"
}

summary() {
    local part how from
    echo "| Part | From | Built by |"
    echo "|---|---|---|"
    for part in "$@"; do
        from=-
        if [ -f "$parts/$part.new" ]; then
            how="this run"
        elif [ -f "$parts/$part/built-from" ]; then
            how="the cache"
        else
            how="missing"
        fi
        [ -f "$parts/$part/built-from" ] && from=$(cut -c1-10 "$parts/$part/built-from")
        echo "| $part | $how | $from |"
    done
}

[ $# -ge 1 ] || die "use: docs-parts.sh key PART | keep PART PATH | summary PART..."
cmd=$1
shift
case $cmd in
    key) [ $# -eq 1 ] || die "use: docs-parts.sh key PART"; inputs "$1" > /dev/null; key "$1" ;;
    keep) [ $# -eq 2 ] || die "use: docs-parts.sh keep PART PATH"; inputs "$1" > /dev/null; keep "$1" "$2" ;;
    summary) summary "$@" ;;
    *) die "use: docs-parts.sh key PART | keep PART PATH | summary PART..." ;;
esac
