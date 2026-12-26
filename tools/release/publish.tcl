# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Publishes the draft of a release, when the owner has signed it. The job
# "publish" of .github/workflows/release.yml runs it after the owner has
# approved the run. It is the one place that makes a release public.
#
#   tclsh tools/release/publish.tcl VERSION COMMIT ?--repo OWNER/NAME? ?--files DIR?
#
# 1. The environment `release` of the repository must have a required
#    reviewer. GitHub makes an environment that a workflow names, with no
#    rule in it, and lets the job through at once.
# 2. The tag vVERSION must be at COMMIT, the commit of the run, and the
#    release must be a draft.
# 3. It downloads the files of the draft. Each one needs a build
#    attestation of release.yml for this tag at COMMIT, so the signed
#    files of another release do not pass. SHA256SUMS.sig must be a
#    signature of the owner, each name in SHA256SUMS must be of this
#    project and version, and each file must match SHA256SUMS
#    (tools/release/verify.zig).
# 4. It publishes the draft, as a prerelease for a version with a suffix,
#    else as the latest release. It compares the files
#    of the release and the tag with what it checked, before and after.
#    After a difference, the release is a draft again.
#
# --files DIR keeps the checked files in the new folder DIR, for the
# Homebrew formula.
#
# It needs gh with a token that can write the release, and zig.
# Exit status: 0 on success, 1 on a failed check, 2 on a wrong call.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
cd $root
source $root/tools/release/project.tcl
source $root/tools/release/draft.tcl

set work ""
proc cleanup {} { if {$::work ne ""} { catch {file delete -force $::work} } }
proc die {msg} {
    puts stderr "publish.tcl: $msg"
    cleanup
    exit 1
}

set keep ""
set bad [expr {[llength $argv] % 2}]
foreach {opt value} [lrange $argv 2 end] {
    switch -- $opt { --repo { set repo $value } --files { set keep [file normalize $value] } default { set bad 1 } }
}
lassign $argv version commit
if {$bad || ![regexp {^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$} $version] || ![regexp {^[0-9a-f]{40}$} $commit]} {
    puts stderr "usage: tclsh tools/release/publish.tcl VERSION COMMIT ?--repo OWNER/NAME? ?--files DIR?"
    exit 2
}
set tag v$version

set n [gh api repos/$repo/environments/release --jq {[.protection_rules[]? | select(.type == "required_reviewers") | .reviewers[]?] | length}]
if {![string is integer -strict $n] || $n < 1} { die "the environment `release` has no required reviewer, so nobody approved this run" }

if {[catch {tagCommit $repo $tag} now]} { die "cannot read the commit of $tag: $now" }
if {$now ne $commit} { die "the tag $tag is at $now, and this run is of $commit" }
if {[gh release view $tag -R $repo --json isDraft -q .isDraft] ne "true"} { die "the release $tag is not a draft" }

set work [string trim [exec mktemp -d]]
set dl $work/dl
if {$keep ne ""} {
    if {[file exists $keep]} { die "$keep is there already" }
    set dl $keep
}
file mkdir $dl
run gh release download $tag -R $repo -D $dl
foreach f [list SHA256SUMS {*}[string map [list VERSION $version] $alsoSigned]] {
    if {![file isfile $dl/$f]} { die "the draft has no $f" }
    if {![file isfile $dl/$f.sig]} { die "the draft has no $f.sig: run tools/release/sign.tcl $version, then run this job again" }
}
attested $dl $repo $tag $commit
run zig run tools/release/verify.zig -- $dl
namesFit $dl $version

set checked [filesOf $dl]
if {![sameDraft $repo $tag $commit $checked "before the publish"]} { die "the draft $tag is not what was checked: it stays a draft" }
run gh release edit $tag -R $repo --draft=false {*}[expr {[string match *-* $version] ? "--prerelease" : "--latest"}]
if {![sameDraft $repo $tag $commit $checked "after the publish"]} {
    if {[catch {exec gh release edit $tag -R $repo --draft=true} err]} {
        die "the release $tag is PUBLISHED and is not what was checked, and it did not go back to a draft: make it a draft by hand now ($err)"
    }
    die "the published release $tag is not what was checked: it is a draft again"
}
puts "published $tag"
cleanup
