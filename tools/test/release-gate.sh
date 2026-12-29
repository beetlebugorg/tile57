#!/bin/sh
# Tests the gate of a release: tools/release/sign-file.zig
# and tools/release/verify.zig, with keys of the test. A good release, a
# signature of another key, a changed file, a changed SHA256SUMS, a file that
# SHA256SUMS does not name, and a release with no signature. With a fake
# gh: tools/release/sign.tcl, its build attestations and the commit of the
# tag, tools/release/publish.tcl, and the step of release.yml that makes
# the draft.
# Usage: tools/test/release-gate.sh
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/tile57-gate.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
fail=0
ok() { echo "ok $1"; }
bad() { echo "FAIL $1"; fail=1; }
sums() { if command -v sha256sum > /dev/null; then sha256sum -- *; else shasum -a 256 -- * | sed 's/  / /'; fi; }
zig build-exe tools/release/sign-file.zig -femit-bin="$tmp/sign" -fno-emit-h 2> /dev/null || zig build-exe tools/release/sign-file.zig -femit-bin="$tmp/sign"
zig build-exe tools/release/verify.zig -femit-bin="$tmp/verify"
pair=$("$tmp/sign" --keygen)
secret=$(echo "$pair" | sed -n 's/^secret key: //p')
public=$(echo "$pair" | sed -n 's/^public key: //p')
other=$("$tmp/sign" --keygen | sed -n 's/^secret key: //p')
echo "$public" > "$tmp/pub.txt"
verify() { "$tmp/verify" "$@" --key "$tmp/pub.txt" > "$tmp/out" 2>&1; }

mkrel() {
    rm -rf "$tmp/rel"; mkdir "$tmp/rel"
    printf 'one\n' > "$tmp/rel/tile57-1.0.0-x.tar.gz"
    printf 'two\n' > "$tmp/rel/tile57-1.0.0-y.zip"
    (cd "$tmp/rel" && sums > ../sums.txt && mv ../sums.txt SHA256SUMS)
}

mkrel
verify "$tmp/rel" --unsigned && ok "hashes of a draft with no signature" || bad "hashes of a draft: $(cat "$tmp/out")"
verify "$tmp/rel" && bad "a release with no signature passes" || { grep -q "not signed" "$tmp/out" && ok "no signature fails"; } || bad "no signature: $(cat "$tmp/out")"
printf '%s\n' "$secret" | "$tmp/sign" "$tmp/rel/SHA256SUMS" > /dev/null
verify "$tmp/rel" && ok "good signature" || bad "good signature: $(cat "$tmp/out")"
printf '%s\n' "$other" | "$tmp/sign" "$tmp/rel/SHA256SUMS" > /dev/null
verify "$tmp/rel" && bad "a signature of another key passes" || ok "bad signature (another key)"
printf '%s\n' "$secret" | "$tmp/sign" "$tmp/rel/SHA256SUMS" > /dev/null
printf 'changed\n' > "$tmp/rel/tile57-1.0.0-y.zip"
verify "$tmp/rel" && bad "a changed file passes" || { grep -q "tile57-1.0.0-y.zip does not match" "$tmp/out" && ok "changed file"; } || bad "changed file: $(cat "$tmp/out")"
mkrel; printf '%s\n' "$secret" | "$tmp/sign" "$tmp/rel/SHA256SUMS" > /dev/null
printf 'three\n' > "$tmp/rel/extra.tar.gz"
verify "$tmp/rel" && bad "an unnamed file passes" || { grep -q "extra.tar.gz is in" "$tmp/out" && ok "unnamed file"; } || bad "unnamed file: $(cat "$tmp/out")"
rm "$tmp/rel/extra.tar.gz"
printf '%064d  tile57-1.0.0-z.zip\n' 0 >> "$tmp/rel/SHA256SUMS"
verify "$tmp/rel" && bad "a changed SHA256SUMS passes" || { grep -q "is not a signature" "$tmp/out" && ok "changed SHA256SUMS"; } || bad "changed SHA256SUMS: $(cat "$tmp/out")"
rm "$tmp/rel/tile57-1.0.0-x.tar.gz"
mkrel; printf '%s\n' "$secret" | "$tmp/sign" "$tmp/rel/SHA256SUMS" > /dev/null
rm "$tmp/rel/tile57-1.0.0-x.tar.gz"
verify "$tmp/rel" && bad "a missing file passes" || ok "missing file"

# tools/release/sign.tcl with a fake gh: a folder is the draft release. The
# public key of the repository is the key of tools/release/key.txt, so
# the run uses a copy of the tree with the key of the test.
if command -v tclsh > /dev/null; then
    A=tile57-1.0.0-x86_64-linux-gnu.tar.gz B=tile57_1.0.0_amd64.deb
    bin=$tmp/fakebin; mkdir "$bin"
    cat > "$bin/gh" <<'FAKE'
#!/bin/sh
echo "$*" >> "$FAKE_LOG"
case "$1 $2" in
"release view")
    case "$*" in
    *"--json assets"*)
        # The files of the draft and the uploaded ones, with their sha256.
        # FAKE_SWAP names a file that has another digest at each look, and
        # FAKE_SWAP_AFTER one that has it after the publish. With
        # FAKE_DOWN, GitHub does not answer after the publish.
        if [ -n "$FAKE_DOWN" ] && grep -q -- "--draft=false" "$FAKE_LOG"; then echo "HTTP 502" >&2; exit 1; fi
        for f in "$FAKE_REL"/* "$FAKE_UP"/*; do
            [ -f "$f" ] || continue; n=$(basename "$f"); d=$( (sha256sum "$f" 2>/dev/null || shasum -a 256 "$f") | cut -d" " -f1)
            if [ "$n" = "$FAKE_SWAP" ] || { [ "$n" = "$FAKE_SWAP_AFTER" ] && grep -q -- "--draft=false" "$FAKE_LOG"; }; then d=0000; fi
            echo "$n sha256:$d"
        done ;;
    *) echo "$FAKE_DRAFT" ;;
    esac ;;
"release download") while [ $# -gt 0 ]; do [ "$1" = -D ] && d=$2; shift; done; cp "$FAKE_REL"/* "$d"/ ;;
"release upload") shift 3; for f in "$@"; do case "$f" in -*) break ;; esac; cp "$f" "$FAKE_UP"/; done ;;
"release edit") ;;
"api repos/beetlebugorg/tile57/environments/release") [ "$FAKE_REVIEWERS" != error ] || { echo "HTTP 404" >&2; exit 1; }; echo "$FAKE_REVIEWERS" ;;
"api repos/beetlebugorg/tile57/actions/workflows/release.yml/runs?event=push&head_sha="*) echo https://github.com/beetlebugorg/tile57/actions/runs/7 ;;
"api repos/beetlebugorg/tile57/commits/tags/v1.0.0")
    # The tag moves when a call of gh with the text FAKE_MOVE was made.
    if [ -n "$FAKE_MOVE" ] && grep -q -- "$FAKE_MOVE" "$FAKE_LOG"; then echo 2222222222222222222222222222222222222222; else echo "$FAKE_COMMIT"; fi ;;
"api repos/beetlebugorg/tile57/compare/"*) c=${2#*compare/}; c=${c%...main}
    case " $FAKE_ONMAIN " in *" $c "*) echo ahead ;; *) echo diverged ;; esac ;;
"attestation verify")
    # A file named in FAKE_NOPROOF has no attestation; each check must
    # name the workflow, the tag, and the commit.
    case " $FAKE_NOPROOF " in *" $(basename "$3") "*) echo "no attestations found" >&2; exit 1 ;; esac
    case "$*" in *"--signer-workflow beetlebugorg/tile57/.github/workflows/release.yml --source-ref refs/tags/v1.0.0 --source-digest $FAKE_TAGGED --deny-self-hosted-runners"*) ;; *) echo "bad attestation check: $*" >&2; exit 1 ;; esac ;;
*) exit 1 ;;
esac
FAKE
    chmod +x "$bin/gh"
    mkdir -p "$tmp/tree/tools/release"
    cp tools/release/project.tcl tools/release/sign.tcl tools/release/publish.tcl tools/release/draft.tcl tools/release/sign-file.zig tools/release/verify.zig "$tmp/tree/tools/release/"
    echo "$public" > "$tmp/tree/tools/release/key.txt"
    rm -rf "$tmp/fake"; mkdir "$tmp/fake"
    echo a > "$tmp/fake/$A"; echo b > "$tmp/fake/$B"
    (cd "$tmp/fake" && sums > ../sums.txt && mv ../sums.txt SHA256SUMS)
    export FAKE_LOG=$tmp/gh.log FAKE_REL=$tmp/fake FAKE_NOPROOF=
    export FAKE_COMMIT=0123456789abcdef0123456789abcdef01234567 FAKE_TAGGED=0123456789abcdef0123456789abcdef01234567
    export FAKE_ONMAIN=0123456789abcdef0123456789abcdef01234567
    export FAKE_UP=$tmp/up FAKE_SWAP= FAKE_SWAP_AFTER= FAKE_MOVE= FAKE_DOWN=
    # Append mode: on Windows tclsh and the programs that it starts each
    # write at their own offset of the file and overwrite each other.
    sign() { rm -rf "$FAKE_UP"; mkdir "$FAKE_UP"; : > "$tmp/sign.out"; draft=$1; shift; FAKE_DRAFT=$draft PATH="$bin:$PATH" TMPDIR=$tmp tclsh "$tmp/tree/tools/release/sign.tcl" 1.0.0 "$@" >> "$tmp/sign.out" 2>&1; }
    : > "$FAKE_LOG"
    sign true --dry --key-cmd "echo $secret" && ok "release-sign --dry" || bad "release-sign --dry: $(tail -5 "$tmp/sign.out")"
    grep -q "the tag v1.0.0 is the commit $FAKE_COMMIT" "$tmp/sign.out" && ok "the commit of the tag is shown" || bad "the commit of the tag is not shown"
    grep -q "release upload\|release edit" "$FAKE_LOG" && bad "--dry uploads or publishes" || ok "--dry uploads nothing"
    grep -q "$secret" "$tmp/sign.out" && bad "the key is printed" || ok "the key is not printed"
    : > "$FAKE_LOG"
    sign true --key-cmd "echo $secret" && grep -q "release upload .*SHA256SUMS.sig" "$FAKE_LOG" && ! grep -q "release edit" "$FAKE_LOG" && ok "the signing tool uploads and does not publish" || bad "the signing tool: $(tail -5 "$tmp/sign.out")"
    grep -q "Now approve the run: https://github.com/beetlebugorg/tile57/actions/runs/7$" "$tmp/sign.out" && ok "the address of the run is shown" || bad "the address of the run is not shown: $(tail -2 "$tmp/sign.out")"
    : > "$FAKE_LOG"
    sign true --dry --key-cmd "echo $other" && bad "a wrong key passes" || ok "a wrong key stops"
    sign false --dry --key-cmd "echo $secret" && bad "a published release passes" || ok "a release that is not a draft stops"
    : > "$FAKE_LOG"
    (FAKE_NOPROOF=SHA256SUMS ; export FAKE_NOPROOF; sign true --dry --key-cmd "echo $secret") && bad "a file with no attestation passes" || ok "a file with no attestation stops"
    grep -q "release upload\|release edit" "$FAKE_LOG" && bad "a file with no attestation uploads" || ok "a file with no attestation uploads nothing"
    (FAKE_NOPROOF="$A" ; export FAKE_NOPROOF; sign true --dry --key-cmd "echo false-key-cmd-ran") && bad "an archive with no attestation passes" || { grep -q "false-key-cmd-ran\|key is not" "$tmp/sign.out" && bad "the key is read before the attestations" || ok "an archive with no attestation stops before the key"; }
    (FAKE_ONMAIN=; export FAKE_ONMAIN; sign true --dry --key-cmd "echo $secret") && bad "a commit off main passes" || ok "a commit off main with no parent stops"
    (FAKE_TAGGED=1111111111111111111111111111111111111111 ; export FAKE_TAGGED; sign true --dry --key-cmd "echo $secret") && bad "an attestation of another commit passes" || ok "an attestation of another commit stops"
    : > "$FAKE_LOG"
    (FAKE_SWAP=SHA256SUMS; export FAKE_SWAP; sign true --dry --key-cmd "echo $secret") && bad "a draft that changes during a dry run passes" || ok "a draft that changes during a dry run stops"
    (FAKE_SWAP=$B; export FAKE_SWAP; sign true --key-cmd "echo $secret") && bad "a draft that changes during the signing passes" || { grep -q "approve the run:" "$tmp/sign.out" && bad "a changed draft asks for the approval" || ok "a draft that changes during the signing asks for no approval"; }
    # The tag moves, and each file of the draft stays the same.
    : > "$FAKE_LOG"
    (FAKE_MOVE="attestation verify"; export FAKE_MOVE; sign true --dry --key-cmd "echo $secret") && bad "a tag that moves during a dry run passes" || { grep -q "the tag v1.0.0 is at 2222" "$tmp/sign.out" && ok "a tag that moves during a dry run stops" || bad "a tag that moves during a dry run: $(tail -3 "$tmp/sign.out")"; }
    (FAKE_MOVE="release upload"; export FAKE_MOVE; sign true --key-cmd "echo $secret") && bad "a tag that moves during the signing passes" || { grep -q "approve the run:" "$tmp/sign.out" && bad "a moved tag asks for the approval" || ok "a tag that moves during the signing asks for no approval"; }
    # The signatures of a run that stopped after its upload are in the draft.
    echo old > "$tmp/fake/SHA256SUMS.sig"
    sign true --dry --key-cmd "echo $secret" && ok "a dry run after a run that stopped" || bad "a dry run after a run that stopped: $(tail -3 "$tmp/sign.out")"
    echo old > "$tmp/fake/other.sig"
    sign true --dry --key-cmd "echo $secret" && bad "another .sig file in the draft passes" || ok "another .sig file in the draft stops"
    rm "$tmp/fake"/*.sig
    echo x >> "$tmp/fake/$A"
    sign true --dry --key-cmd "echo $secret" && bad "a changed file passes" || ok "a changed file of the draft stops"

    # The key signs more than one project. A draft with the files of another
    # project or another version gets no signature.
    for n in ztk-1.0.0-x.tar.gz tile57-0.9.0-x86_64-linux-gnu.tar.gz tile57-1.0.0 \
        tile57-1.0.0-rc1-x86_64-linux-gnu.tar.gz tile57_1.0.0-rc1_amd64.deb tile57-1x0.0-x86_64-linux-gnu.tar.gz \
        tile57-1.0.0-x86_64-linux-gnu.tar.gz.exe x-tile57-1.0.0-x86_64-linux-gnu.tar.gz; do
        rm -rf "$tmp/fake"; mkdir "$tmp/fake"; echo a > "$tmp/fake/$n"; (cd "$tmp/fake" && sums > ../sums.txt && mv ../sums.txt SHA256SUMS)
        sign true --dry --key-cmd "echo $secret" && bad "the file $n is signed" || { grep -q "which is no file of tile57 1.0.0" "$tmp/sign.out" && ok "the file $n gets no signature"; } || bad "the file $n: $(tail -2 "$tmp/sign.out")"
    done

    # Each name that release.yml and scripts/package-release.sh make fits its
    # version, and only that one.
    targets=$(sed -n 's/.*{ target: \([a-z0-9_-]*\),.*/\1/p' .github/workflows/release.yml)
    [ "$(echo "$targets" | wc -l)" -ge 6 ] || bad "no targets in release.yml"
    for v in 1.0.0 1.0.0-rc1; do
        for target in $targets; do
            case $target in *windows*) echo "tile57-$v-$target.zip" ;; *) echo "tile57-$v-$target.tar.gz" ;; esac
        done
        for arch in amd64 arm64; do echo "tile57_${v}_$arch.deb"; done
    done > "$tmp/names"
    cat > "$tmp/fits.tcl" <<'T'
source tools/release/project.tcl
set f [open [lindex $argv 0]]; set names [split [string trim [read $f]] \n]; close $f
foreach v {1.0.0 1.0.0-rc1 1.0.1} {
    set n 0
    foreach name $names { foreach p [releaseNames $v] { incr n [regexp -- $p $name] } }
    puts -nonewline "$v=$n "
}
T
    fits=$(tclsh "$tmp/fits.tcl" "$tmp/names")
    grep -q 'tile57_${version}_${deb_arch}.deb"$' scripts/package-release.sh && ok "the deb has the version of the tag in its name" || bad "the name of the deb in package-release.sh"
    [ "$fits" = "1.0.0=8 1.0.0-rc1=8 1.0.1=0 " ] && ok "each file fits its own version only" || bad "each file fits its own version only: $fits"

    # tools/release/publish.tcl, the job after the approval, on a draft
    # that the tool above signed.
    base=$tmp/base; mkdir "$base"
    echo a > "$base/$A"; echo b > "$base/$B"
    (cd "$base" && sums > ../sums.txt && mv ../sums.txt SHA256SUMS)
    printf '%s\n' "$secret" | "$tmp/sign" "$base/SHA256SUMS" > /dev/null
    export FAKE_REL=$tmp/pub FAKE_REVIEWERS=1
    # The sh of macOS keeps the value of "NAME=value publish" after the call, as
    # publish is a function. So each case begins with the values of a good release.
    fresh() { FAKE_REVIEWERS=1 FAKE_TAGGED=$FAKE_COMMIT FAKE_MOVE= FAKE_SWAP= FAKE_SWAP_AFTER= FAKE_DOWN=; rm -rf "$FAKE_REL" "$FAKE_UP"; mkdir "$FAKE_UP"; cp -R "$base" "$FAKE_REL"; : > "$FAKE_LOG"; }
    publish() { : > "$tmp/pub.out"; FAKE_DRAFT=$1 PATH="$bin:$PATH" TMPDIR=$tmp tclsh "$tmp/tree/tools/release/publish.tcl" "${2:-1.0.0}" "$FAKE_COMMIT" >> "$tmp/pub.out" 2>&1; }
    # stops NAME TEXT: the publish failed with TEXT, and made nothing public.
    stops() { if grep -q -- "--draft=false" "$FAKE_LOG"; then bad "publish: $1 is public"; elif grep -q -- "$2" "$tmp/pub.out"; then ok "publish: $1 stops"; else bad "publish: $1: $(tail -3 "$tmp/pub.out")"; fi; }
    fresh; publish true && grep -q "release edit v1.0.0 .*--draft=false --latest$" "$FAKE_LOG" && ok "publish: a signed draft is public" || bad "publish: a signed draft: $(tail -5 "$tmp/pub.out")"
    fresh; FAKE_REVIEWERS=0 publish true && bad "publish: no reviewer passes" || stops "an environment with no reviewer" "no required reviewer"
    fresh; FAKE_REVIEWERS=error publish true && bad "publish: unknown reviewers pass" || stops "no answer about the reviewers" "gh api"
    fresh; publish false && bad "publish: a public release passes" || stops "a release that is not a draft" "is not a draft"
    fresh; rm "$FAKE_REL/SHA256SUMS.sig"; publish true && bad "publish: no signature passes" || stops "a draft with no signature" "has no SHA256SUMS.sig"
    fresh; printf '%s\n' "$other" | "$tmp/sign" "$FAKE_REL/SHA256SUMS" > /dev/null; publish true && bad "publish: another key passes" || stops "a signature of another key" "SHA256SUMS.sig is not a signature"
    fresh; printf '%s\n' "$other" | "$tmp/sign" "$FAKE_REL/$B" > /dev/null; publish true && bad "publish: a file with the signature of another key passes" || stops "a file with the signature of another key" "$B.sig is not a signature"
    fresh; echo x >> "$FAKE_REL/$A"; publish true && bad "publish: a changed file passes" || stops "a changed file" "does not match SHA256SUMS"
    fresh; echo x > "$FAKE_REL/extra.zip"; publish true && bad "publish: an extra file passes" || stops "a file that SHA256SUMS does not name" "extra.zip is in"
    fresh; publish true 1.0.1 && bad "publish: the files of another version pass" || stops "a version with no such tag" "commit of v1.0.1"
    fresh; echo z > "$FAKE_REL/ztk-1.0.0-x.tar.gz"; (cd "$FAKE_REL" && rm SHA256SUMS SHA256SUMS.sig && sums > ../sums.txt && mv ../sums.txt SHA256SUMS); printf '%s\n' "$secret" | "$tmp/sign" "$FAKE_REL/SHA256SUMS" > /dev/null; publish true && bad "publish: a file of another project passes" || stops "a signed file of another project" "which is no file of"
    fresh; rm -rf "$tmp/kept"; FAKE_DRAFT=true PATH="$bin:$PATH" TMPDIR=$tmp tclsh "$tmp/tree/tools/release/publish.tcl" 1.0.0 "$FAKE_COMMIT" --files "$tmp/kept" > "$tmp/pub.out" 2>&1 && cmp -s "$base/$A" "$tmp/kept/$A" && ok "publish: --files keeps the checked files" || bad "publish: --files: $(tail -3 "$tmp/pub.out")"
    fresh; FAKE_TAGGED=1111111111111111111111111111111111111111 publish true && bad "publish: files of another commit pass" || stops "a signed file set of another commit" "no build attestation"
    fresh; FAKE_MOVE="environments/release" publish true && bad "publish: a moved tag passes" || stops "a tag that moved" "this run is of"
    fresh; FAKE_MOVE="attestation verify" publish true && bad "publish: a tag that moves passes" || stops "a tag that moves during the check" "it stays a draft"
    fresh; FAKE_SWAP=$B publish true && bad "publish: a changing draft passes" || stops "a draft that changes during the check" "it stays a draft"
    again() { grep -q -- "--draft=true" "$FAKE_LOG" && ok "publish: $1 makes a draft again" || bad "publish: $1 stays public"; }
    fresh; FAKE_SWAP_AFTER=$B publish true && bad "publish: a release that changes passes" || again "a release that changes after the publish"
    fresh; FAKE_MOVE="--draft=false" publish true && bad "publish: a tag that moves after it passes" || again "a tag that moves after the publish"
    fresh; FAKE_DOWN=1 publish true && bad "publish: a publish that nobody checked passes" || again "no answer after the publish"
fi

# The step "Draft release" of release.yml with a fake gh: it makes a draft,
# replaces the files of a draft, and never touches a public release.
mkdir -p "$tmp/step/bin" "$tmp/step/dist"
mkdir "$tmp/step/tools"; echo 'puts notes' > "$tmp/step/tools/changelog.tcl"
echo x > "$tmp/step/dist/x"
awk '/^      - name: Draft release$/ {f = 1} f && /^  [a-z]/ {exit} r {sub(/^          /, ""); print} f && /^        run: \|$/ {r = 1}' .github/workflows/release.yml > "$tmp/step/run.sh"
cat > "$tmp/step/bin/gh" <<'FAKE'
#!/bin/sh
echo "$*" >> "$STEP_LOG"
if [ "$1 $2" = "release view" ]; then [ -n "$STEP_DRAFT" ] || exit 1; echo "$STEP_DRAFT"; fi
FAKE
chmod +x "$tmp/step/bin/gh"
step() { : > "$tmp/step/log"; (cd "$tmp/step" && STEP_DRAFT=$1 STEP_LOG=$tmp/step/log TAG=v1.0.0 PATH="$tmp/step/bin:$PATH" sh run.sh > out 2>&1); }
step "" && grep -q "release create v1.0.0 dist/x .*--draft$" "$tmp/step/log" && ok "the workflow makes a draft" || bad "the workflow makes no draft: $(cat "$tmp/step/log" "$tmp/step/out")"
step true && grep -q "release upload v1.0.0 dist/x --clobber" "$tmp/step/log" && ok "the workflow replaces the files of a draft" || bad "the workflow does not replace the files of a draft"
step false && bad "the workflow changes a public release" || { grep -q "upload\|edit\|create" "$tmp/step/log" && bad "the workflow writes to a public release" || ok "the workflow leaves a public release as it is"; }
grep -E -q -- '--draft=false|--latest' .github/workflows/release.yml && bad "release.yml publishes by itself" || ok "release.yml publishes only with publish.tcl"
[ "$(awk '/^  [a-z-]+:$/ {job = $1} /secrets\./ {s = s job} /^    needs: publish$/ {n = n job} END {print s n}' .github/workflows/release.yml)" = "homebrew:homebrew:" ] && ok "only the job homebrew reads a secret, after the publish" || bad "a job reads a secret before the publish"
grep "uses:" .github/workflows/release.yml | grep -qvE '@[0-9a-f]{40} ' && bad "an action has no commit" || ok "each action has its commit"
[ "$(awk '/^  [a-z-]+:$/ {job = $1} /^    environment: release$/ {e = job} /tclsh tools\/release\/publish.tcl/ {p = p job} END {print e p}' .github/workflows/release.yml)" = "publish:publish:" ] && ok "the job that publishes waits for the environment release" || bad "the job that publishes does not wait for the environment release"
exit $fail
