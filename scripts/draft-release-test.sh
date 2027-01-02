#!/usr/bin/env bash
# The checks of scripts/draft-release.sh, with made-up files, a false Zig, and a
# false gh. It sends nothing:
#
#   scripts/draft-release-test.sh
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
bad=0 v=1.0.0-prebeta1
# NAME WANTED-EXIT WANTED-WORDS COMMAND ...
is() {
  local name=$1 want=$2 words=$3 rc=0; shift 3
  said=$("$@" 2>&1 < /dev/null) || rc=$?
  if [ $rc = "$want" ] && [[ $said == *"$words"* ]]; then echo "ok   $name"; else echo "FAIL $name: exit $rc, $said"; bad=1; fi
}
sum() { if command -v sha256sum > /dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d ' ' -f 1; }

mkdir -p "$t/repo/scripts" "$t/repo/tools" "$t/repo/docs/releases" "$t/bin" "$t/files"
cp "$here/draft-release.sh" "$t/repo/scripts/"
echo 'puts "The notes."' > "$t/repo/tools/changelog.tcl"
echo 'The notes.' > "$t/repo/docs/releases/v$v.md"
cd "$t/repo"
git init -q; git add -A; git -c user.name=t -c user.email=t -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm one
# TAG, RELEASE, and COMMIT say what GitHub has. Each call goes into the log.
cat > "$t/bin/gh" <<'END'
#!/bin/sh
echo "$*" >> "$LOG"
case "$*" in
  *git/ref/tags*) case ${TAG:-} in yes) exit 0 ;; broken) echo 'HTTP 502' >&2; exit 1 ;; *) echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;; esac ;;
  *"/commits/"*) case ${COMMIT:-} in no) echo 'gh: No commit found (HTTP 422)' >&2; exit 1 ;; other) echo 0123456789 ;; *) git rev-parse HEAD ;; esac ;;
  *releases?per_page*) [ "${RELEASE:-}" = broken ] && exit 1; echo "${RELEASE:-}" ;;
esac
END
chmod +x "$t/bin/gh"
export PATH="$t/bin:$PATH" LOG="$t/log" DRAFT_DIR="$t/files"
draft() { scripts/draft-release.sh "$@"; }

is "a version of a release is refused" 1 "before a release" draft check 1.0.0
is "a wrong word shows the help" 2 "draft-release.sh send VERSION POST" draft publish $v
is "no file is there" 1 "missing: " draft check $v
names=$(draft check $v 2> /dev/null | sed -n 's/^missing: //p' || :)
commit=$(git rev-parse HEAD)
fill() { rm -rf "$t/files"; mkdir "$t/files"; for n in $names; do echo "$n" > "$t/files/$n"; echo "$commit $(sum "$t/files/$n") $n" >> "$t/files/made.txt"; done; }
one=$(echo "$names" | head -1)
fill
is "all files are there" 0 "all files are there" draft check $v
is "the list of the sums has each file" 0 "$(echo "$names" | wc -l | tr -d ' ')" sh -c "wc -l < '$t/files/SHA256SUMS'"
is "the notes say for whom it is" 0 "for the testers only" cat "$t/files/notes.md"
is "a second check says the same" 0 "all files are there" draft check $v
echo more >> "$t/files/$one"
is "a file that changed after its build" 1 "changed since its build: $one" draft check $v
fill; rm "$t/files/$one"
is "a file is missing" 1 "missing: $one" draft check $v
is "and it is left out on purpose" 0 "left out on purpose: $one" env WITHOUT="$one" scripts/draft-release.sh check $v
is "and it is not in the list then" 1 "" grep -F "$one" "$t/files/SHA256SUMS"
is "WITHOUT with a wrong name" 1 "names no file of this version" env WITHOUT=other scripts/draft-release.sh check $v
fill; echo x > "$t/files/other.zip"
is "a file that nobody named" 1 "no file of this version: other.zip" draft check $v
fill; sed -i.old "1s/^$commit/0123456789/" "$t/files/made.txt"; rm "$t/files/made.txt.old"
is "a file of another commit" 1 "of another commit, 0123456789: $one" draft check $v
fill; echo >> tools/changelog.tcl
is "a change that is in no commit" 1 "in no commit" draft check $v
git checkout -q tools/changelog.tcl

: > "$LOG"
is "no draft without the post with the yes" 1 "typed yes of the owner" draft send $v
is "the tag is there already" 1 "is on GitHub already" env TAG=yes scripts/draft-release.sh send $v 7
is "GitHub gives no answer about the tag" 1 "did not say" env TAG=broken scripts/draft-release.sh send $v 7
is "GitHub gives no list" 1 "did not give the list" env RELEASE=broken scripts/draft-release.sh send $v 7
is "a public release stays as it is" 1 "that is public" env RELEASE=false scripts/draft-release.sh send $v 7
is "the commit is not on GitHub" 1 "Push it first" env COMMIT=no scripts/draft-release.sh send $v 7
is "GitHub names another commit" 1 "Push it first" env COMMIT=other scripts/draft-release.sh send $v 7
is "until here nothing went out" 1 "" grep '^release' "$LOG"
is "the draft" 0 ">>7" draft send $v 7
is "it is a draft, with all files" 0 "release create v$v" grep '^release create.*SHA256SUMS .*--draft --prerelease' "$LOG"
is "its tag will be on the commit of the files" 0 "--target $commit" grep '^release create' "$LOG"
: > "$LOG"
is "a second try" 0 ">>7" env RELEASE=true scripts/draft-release.sh send $v 7
is "fills the same draft" 0 "--draft" grep '^release edit' "$LOG"
is "for the commit of the files" 0 "--target $commit" grep '^release edit' "$LOG"
is "and makes no second one" 1 "" grep '^release create' "$LOG"

# The build, with a false Zig and false packages, on a made-up x86-64 Linux. A note that
# is in no commit lies in the folder.
cat > "$t/bin/uname" <<'END'
#!/bin/sh
case $1 in -sm) echo "Linux x86_64" ;; -s) echo Linux ;; -m) echo x86_64 ;; *) echo Linux ;; esac
END
cat > "$t/bin/zig" <<'END'
#!/bin/sh
[ "$1" = version ] && { echo 0.17.1; exit; }
mkdir -p zig-out/bin zig-out/lib
echo 1.0.0-prebeta1 > zig-out/bin/tile57; cp zig-out/bin/tile57 zig-out/bin/tile57.exe
find . -name 'NOTES*' > zig-out/lib/found.txt
echo lib > zig-out/lib/libtile57.a
case "$*" in *windows*-Dshared=true*) mkdir -p zig-out-dll/bin zig-out-dll/lib; echo "$4" > zig-out-dll/bin/tile57.dll; echo lib > zig-out-dll/lib/tile57.lib ;; esac
END
cat > "$t/bin/dpkg-deb" <<'END'
#!/bin/sh
for last; do :; done; echo deb > "$last"
END
chmod +x "$t"/bin/*
cp "$here/package-release.sh" scripts/; mkdir include; touch include/tile57.h LICENSE THIRD_PARTY_LICENSES.md README.md
printf 'zig-out/\nzig-out-dll/\ndist/\nNOTES*\n' > .gitignore
git add -A; git -c user.name=t -c user.email=t -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm two
rm -rf "$t/files"
mkdir src; echo secret > src/NOTES.txt
is "it builds" 0 "ready: " draft build $v
tgz=$t/files/tile57-$v-x86_64-linux-gnu.tar.gz
is "the build sees no file that is in no commit" 0 "" test -z "$(tar -xzOf "$tgz" "tile57-$v-x86_64-linux-gnu/lib/found.txt")"
is "the archive does not say who built it" 1 "" sh -c "tar -tvzf '$tgz' | grep -vE ' (root/root|0/0|0 +0) '"
for target in x86_64-windows-gnu aarch64-windows-gnu; do
  is "the archive of $target has its own DLL" 0 "-Dtarget=$target" unzip -p "$t/files/tile57-$v-$target.zip" "tile57-$v-$target/bin/tile57.dll"
done
is "the fresh checkout is gone" 0 "1" sh -c "test \$(git worktree list | wc -l) = 1 && test -z \"\$(ls zig-out/draft)\" && echo 1"
exit $bad
