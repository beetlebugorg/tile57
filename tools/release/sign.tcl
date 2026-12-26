# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Signs the draft of a release. It runs on the machine of the owner, with
# tclsh, zig, and gh. The release workflow makes the draft, holds no key,
# and waits for the approval of the owner. It publishes the draft only
# with this signature (tools/release/publish.tcl).
#
#   tclsh tools/release/sign.tcl VERSION ?--key-cmd CMD? ?--dry? ?--repo OWNER/NAME?
#
# 1. It downloads each file of the draft release vVERSION into a temp
#    folder. It shows the commit of the tag, which must be on main. It
#    stops when a file has no build attestation of GitHub from release.yml
#    at that commit (gh attestation verify). It checks each file against
#    SHA256SUMS (tools/release/verify.zig), and that each name is of this
#    project and version.
# 2. It reads the secret key (64 hex digits) from the output of CMD, for
#    example a command of a password manager, or else asks for it on the
#    terminal with the echo off. The key stays in memory: it goes to
#    tools/release/sign-file.zig on its standard input, and is never written to
#    a file, put in a command line, or printed.
# 3. It signs SHA256SUMS, and checks SHA256SUMS.sig against the public
#    key of tools/release/key.txt, so a wrong key stops here.
# 4. It uploads SHA256SUMS.sig, and checks that the names and the sha256
#    of the files of the draft are
#    those that it checked and signed, and that the tag is still at the
#    same commit. It publishes nothing: the last line has the address of
#    the run that the owner approves.
#
# --dry does everything but the upload.
# Exit status: 0 on success, 1 on a failed check, 2 on a wrong call.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
cd $root
source $root/tools/release/project.tcl
source $root/tools/release/draft.tcl

proc die {msg} {
    puts stderr "sign.tcl: $msg"
    cleanup
    exit 1
}

set work ""
proc cleanup {} {
    global work
    if {$work ne ""} { catch {file delete -force $work} }
}

# The secret key from the terminal, with the echo off.
proc ask {} {
    puts -nonewline stderr "Secret key (64 hex digits, not shown): "
    flush stderr
    exec stty -echo <@ stdin
    set rc [catch {gets stdin line} err]
    catch {exec stty echo <@ stdin}
    puts stderr ""
    if {$rc} { die "cannot read the key: $err" }
    return $line
}

set version ""
set keycmd ""
set dry 0
set args $argv
while {[llength $args]} {
    set args [lassign $args a]
    switch -- $a {
        --dry { set dry 1 }
        --key-cmd { if {![llength $args]} { set version "" ; break } ; set args [lassign $args keycmd] }
        --repo { if {![llength $args]} { set version "" ; break } ; set args [lassign $args repo] }
        default {
            if {$version ne "" || [string match -* $a]} { set version ""; break }
            set version $a
        }
    }
}
if {![regexp {^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$} $version]} {
    puts stderr "usage: tclsh tools/release/sign.tcl VERSION ?--key-cmd CMD? ?--dry? ?--repo OWNER/NAME?"
    puts stderr "VERSION is the tag with no v, for example 0.5.0."
    exit 2
}
set tag v$version

set work [string trim [exec mktemp -d [expr {[info exists ::env(TMPDIR)] ? [string trimright $::env(TMPDIR) /] : "/tmp"}]/$project-sign.XXXXXX]]
set dl $work/dl
set bin $work/bin
file mkdir $dl $bin

# The release must be a draft.
if {[catch {exec gh release view $tag -R $repo --json isDraft -q .isDraft} draft]} { die "no release $tag in $repo: $draft" }
if {[string trim $draft] ne "true"} { die "the release $tag is not a draft" }

run gh release download $tag -R $repo -D $dl --clobber
# An earlier signature of the draft is not trusted: the run makes new ones.
foreach f [glob -nocomplain -directory $dl *.sig] { file delete $f }
set signed [list SHA256SUMS {*}[string map [list VERSION $version] $alsoSigned]]
set sigs [lmap f $signed {string cat $f .sig}]
foreach f $signed { if {![file isfile $dl/$f]} { die "the draft has no $f" } }

# Where each file comes from. SHA256SUMS and the files are both from the
# draft, so a token that can write to the draft can change a file and
# SHA256SUMS together, and the check of SHA256SUMS still passes. Each file
# must have a build attestation of GitHub: made by release.yml of this
# repository, for the tag, at the commit of the tag, on a runner of
# GitHub. The commit must be on main. A file with no such proof stops the
# run before the key is read.
if {[catch {tagCommit $repo $tag} commit]} { die "cannot read the commit of $tag: $commit" }
puts "the tag $tag is the commit $commit"
# A fix release made off main goes to main first.
if {![onMain $repo $commit]} { die "the commit $commit of $tag is not on main" }
attested $dl $repo $tag $commit

run zig build-exe tools/release/sign-file.zig -femit-bin=$bin/sign-file
run zig build-exe tools/release/verify.zig -femit-bin=$bin/verify
run $bin/verify $dl --unsigned
namesFit $dl $version

if {$keycmd ne ""} {
    if {[catch {exec sh -c $keycmd 2>@ stderr} key]} { die "the key command failed" }
} else {
    set key [ask]
}
set key [string trim $key]
if {![regexp {^[0-9a-fA-F]{64}$} $key]} { die "the key is not 64 hex digits" }

# The key goes to the signer on its standard input.
proc sign {bin file key} {
    set ch [open "|[list $bin/sign-file $file] 2>@1" r+]
    puts $ch $key
    close $ch write
    set out [read $ch]
    if {[catch {close $ch} err]} { die "the signer failed: $out" }
    puts [string trim $out]
}
foreach f $signed { sign $bin $dl/$f $key }
set key ""

# A key that is not the key of the release stops here.
run $bin/verify $dl

set checked [filesOf $dl]

if {$dry} {
    # The draft has no signature yet, or those of a run that stopped after
    # its upload. The next run replaces them, so they do not count here.
    set unsigned [lmap l $checked {if {[lindex $l 0] in $sigs} continue; set l}]
    if {![sameDraft $repo $tag $commit $unsigned "at the end of the dry run" $sigs]} { die "the draft $tag or its tag changed during the run" }
    puts "dry run: not uploaded: [join $sigs] of $tag in $repo"
    cleanup
    exit 0
}
run gh release upload $tag {*}[lmap f $sigs {string cat $dl/ $f}] -R $repo --clobber
if {![sameDraft $repo $tag $commit $checked "after the upload"]} { die "the draft $tag is not what was checked and signed: do not approve the run" }
# The address of the run that waits. With no answer, the page of the workflow.
set url https://github.com/$repo/actions/workflows/release.yml
catch {
    set u [exec gh api repos/$repo/actions/workflows/release.yml/runs?event=push&head_sha=$commit --jq {.workflow_runs[0].html_url // ""}]
    if {[string match https://* $u]} { set url $u }
}
puts "signed $tag. It is still a draft. Now approve the run: $url"
cleanup
