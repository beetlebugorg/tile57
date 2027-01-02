#!/usr/bin/env bash
# A draft release of tile57 for the testers, built on our own computers.
#
# The workflow release.yml builds at GitHub, from a tag. The repository is
# public, so the code of a version is public from the push on. This is for a
# version whose code must wait: only the finished files go to GitHub, into a
# draft that the public does not see. It makes no tag and pushes nothing.
#
# Usage:
#   scripts/draft-release.sh build VERSION       makes the files that this computer can make,
#                                                in a fresh checkout of the commit
#   scripts/draft-release.sh check VERSION       looks whether all are there, and shows them
#   scripts/draft-release.sh send VERSION POST   puts them into the draft
#
# The files of all computers go into one folder, DRAFT_DIR, or else
# zig-out/draft/VERSION. Linux makes those of Linux and Windows, and a Mac with
# Apple silicon those of the Mac. Copy the files of the other computer there, and
# add the lines of its made.txt. All must come from one commit.
#
# Who builds also posts the lines of made.txt, and who sends compares them, so nobody
# changes a file on its way.
#
# WITHOUT="NAME ..." leaves files out on purpose. Each draft needs its own typed
# yes of the owner, and POST is the number of the post where it stands.
#
# It needs Zig 0.17.1 (ZIG, or zig on the path), and dpkg-deb and zip on Linux,
# tclsh for the notes, and gh to send.
set -euo pipefail
repo=beetlebugorg/tile57
zig=${ZIG:-zig}

names() {
  local target
  for target in aarch64-macos x86_64-macos x86_64-linux-gnu aarch64-linux-gnu; do echo "tile57-$version-$target.tar.gz"; done
  for target in x86_64-windows-gnu aarch64-windows-gnu; do echo "tile57-$version-$target.zip"; done
  for target in amd64 arm64; do echo "tile57_${version}_$target.deb"; done
}

notes() {
  tclsh tools/changelog.tcl --notes "$version" \
    || die "first make the section of this version, in a commit: tclsh tools/changelog.tcl --release $version DATE"
}

make_one() { # TARGET ?DEB-ARCH?
  local target=$1 deb=${2:-} exe=tile57 ext=tar.gz
  case $target in *windows*) exe=tile57.exe ext=zip ;; esac
  echo "==> $target"
  rm -rf zig-out/bin zig-out/lib
  "$zig" build "-Dtarget=$target" -Doptimize=fast "-Dversion=$version"
  says "zig-out/bin/$exe"
  # The DLL for a C program goes into the archive too, as in release.yml.
  case $target in *windows*)
    rm -rf zig-out-dll
    "$zig" build lib dll-test "-Dtarget=$target" -Doptimize=fast -Dshared=true "-Dversion=$version" --prefix zig-out-dll
  esac
  scripts/package-release.sh "$version" "$target" "$deb" > /dev/null
  ready "dist/tile57-$version-$target.$ext"
  [ -z "$deb" ] || ready "dist/tile57_${version}_$deb.deb"
}

build() {
  [ "$("$zig" version)" = 0.17.1 ] || die "tile57 needs Zig 0.17.1, and $zig is $("$zig" version)"
  notes > /dev/null
  case $(uname -sm) in
    "Darwin arm64")
      make_one aarch64-macos
      make_one x86_64-macos ;;
    Linux*)
      make_one x86_64-linux-gnu amd64
      make_one aarch64-linux-gnu arm64
      make_one x86_64-windows-gnu
      make_one aarch64-windows-gnu ;;
    *) die "nothing to build on $(uname -sm)" ;;
  esac
}

die() { echo "draft-release: $*" >&2; exit 1; }
usage() { sed -n '/^# Usage/,/^$/s/^# \{0,1\}//p' "$0" >&2; exit 2; }
sums() { if command -v sha256sum > /dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

step=${1:-} version=${2:-} post=${3:-}
case $step in build|check|send) ;; *) usage ;; esac
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+-[a-z]+[0-9]+$ ]] \
  || die "a draft is for a version before a release, such as 1.0.0-prebeta1, and not '$version'"
cd "$(dirname "$0")/.."
top=$PWD
tag=v$version
out=${DRAFT_DIR:-$top/zig-out/draft/$version}
commit=$(git rev-parse HEAD)
[ -z "$(git status --porcelain --untracked-files=no)" ] || die "there are changes here that are in no commit"

# The program must say the version, so a file of another build does not pass.
says() { LC_ALL=C grep -aqF "$version" "$1" || die "$1 does not say the version $version"; }

# One file more that is ready. The list says from which commit it comes.
ready() {
  local name; name=$(basename "$1")
  mkdir -p "$out"
  [ "$1" -ef "$out/$name" ] || cp "$1" "$out/$name"
  touch "$out/made.txt"
  { grep -v " $name\$" "$out/made.txt" || :; echo "$commit $(sums "$out/$name" | cut -d ' ' -f 1) $name"; } > "$out/made.new"
  mv "$out/made.new" "$out/made.txt"
  echo "ready: $out/$name"
}

left_out() { case " ${WITHOUT:-} " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

# All files are there, each one as it was made, and all from this commit.
check() {
  local name bad=0 line
  files=()
  for name in $(names); do
    if left_out "$name"; then echo "left out on purpose: $name"; continue; fi
    files+=("$name")
    if [ ! -s "$out/$name" ]; then echo "missing: $name"; bad=1; continue; fi
    line=$(grep " $name\$" "$out/made.txt" 2> /dev/null || :)
    if [ -z "$line" ]; then echo "no word of its commit: $name"; bad=1; continue; fi
    [ "${line%% *}" = "$commit" ] || { echo "of another commit, ${line%% *}: $name"; bad=1; }
    [ "$(sums "$out/$name" | cut -d ' ' -f 1)" = "$(echo "$line" | cut -d ' ' -f 2)" ] || { echo "changed since its build: $name"; bad=1; }
  done
  for name in ${WITHOUT:-}; do names | grep -xF "$name" > /dev/null || { echo "WITHOUT names no file of this version: $name"; bad=1; }; done
  for name in "$out"/*; do
    name=$(basename "$name")
    case $name in made.txt|SHA256SUMS|notes.md|'*') continue ;; esac
    printf '%s\n' ${files[@]+"${files[@]}"} | grep -xF "$name" > /dev/null || { echo "no file of this version: $name"; bad=1; }
  done
  [ $bad = 0 ] || die "the draft is not complete. Build the rest on the other computers, and put their files into $out. Add their made.txt to the one there."
  [ ${#files[@]} -gt 0 ] || die "no file is left"
  (cd "$out" && sums "${files[@]}" > SHA256SUMS)
  { echo "**This draft is for the testers only. Please do not publish it:** that would set a tag and make a public release. The code is on GitHub, in the branch [beta/$version](https://github.com/$repo/tree/beta/$version)."
    echo; notes; } > "$out/notes.md"
  echo; (cd "$out" && ls -l "${files[@]}" SHA256SUMS | awk '{ print $5, $NF }'); echo
  echo "$tag from $commit: all files are there"
}

# Puts the files into a draft for this commit. It makes no tag, and it pushes no code.
send() {
  [[ $post =~ ^[0-9]+$ ]] || die "name the post with the typed yes of the owner to this draft: $0 send $version POST"
  local said draft= why
  why=$(mktemp)
  if gh api "repos/$repo/git/ref/tags/$tag" > /dev/null 2> "$why"; then die "the tag $tag is on GitHub already. Take the next number."; fi
  grep -q 'HTTP 404' "$why" || { cat "$why" >&2; die "GitHub did not say whether the tag is there"; }
  # A release that somebody publishes puts its tag on this commit. Without the
  # commit, GitHub would take the newest one of main.
  gh api "repos/$repo/commits/$commit" --jq .sha > "$why" 2>&1 && [ "$(cat "$why")" = "$commit" ] \
    || { cat "$why" >&2; die "GitHub did not show the commit $commit. Push it first, to a branch."; }
  rm "$why"
  # A draft has no address of its own, so it comes from the list. Only who may write sees it there.
  said=$(gh api --paginate "repos/$repo/releases?per_page=100" --jq ".[] | select(.tag_name == \"$tag\") | .draft") \
    || die "GitHub did not give the list of the releases"
  case $said in
    '') ;;
    true) draft=1 ;;
    *) die "there is a release $tag that is public, or more than one. Look at https://github.com/$repo/releases" ;;
  esac
  local all=() name
  for name in "${files[@]}" SHA256SUMS; do all+=("$out/$name"); done
  if [ -n "$draft" ]; then
    gh release upload "$tag" "${all[@]}" --clobber --repo "$repo"
    gh release edit "$tag" --target "$commit" --draft --prerelease --notes-file "$out/notes.md" --repo "$repo"
  else
    gh release create "$tag" "${all[@]}" --target "$commit" --draft --prerelease --title "$tag" --notes-file "$out/notes.md" --repo "$repo"
  fi
  echo "the draft $tag is at https://github.com/$repo/releases, by the yes in >>$post"
}

# Builds in a fresh checkout of the commit, which goes away at the end. A file that is
# in no commit, such as a note or a damaged package of zig-pkg, gets into no package so.
build_fresh() {
  mkdir -p "$top/zig-out/draft"
  work=$(mktemp -d "$top/zig-out/draft/build.XXXXXX")
  trap 'git -C "$top" worktree remove --force "$work"' EXIT
  git -c core.hooksPath=/dev/null worktree add --quiet --detach "$work" "$commit"
  cd "$work"
  build
}

case $step in
  build) build_fresh ;;
  check) check ;;
  send) check; send ;;
esac
