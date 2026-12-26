# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# The checks of a draft release that tools/release/sign.tcl and
# tools/release/publish.tcl share. The file that sources this one has the
# proc `die MESSAGE`, which ends the run.

proc run {args} {
    puts "\$ [join $args]"
    if {[catch {exec {*}$args >@ stdout 2>@ stderr} err]} { die "failed: [lindex $args 0] [lindex $args 1]" }
}

proc gh {args} {
    if {[catch {exec gh {*}$args} out]} { die "gh [lrange $args 0 1] failed: $out" }
    return [string trim $out]
}
proc onMain {repo c} { expr {[gh api repos/$repo/compare/$c...main --jq .status] in {identical ahead}} }
# With tags/ before the name, a branch of the same name does not count.
proc tagCommit {repo tag} {
    set c [string trim [exec gh api repos/$repo/commits/tags/$tag --jq .sha]]
    if {![regexp {^[0-9a-f]{40}$} $c]} { error "no commit: $c" }
    return $c
}

# Each file of the folder DL but the signatures must have a build
# attestation of release.yml for the tag at COMMIT.
proc attested {dl repo tag commit} {
    foreach f [lsort [glob -directory $dl -tails *]] {
        if {[string match *.sig $f]} continue
        if {[catch {exec gh attestation verify $dl/$f -R $repo \
                --signer-workflow $repo/.github/workflows/release.yml \
                --source-ref refs/tags/$tag --source-digest $commit \
                --deny-self-hosted-runners 2>@1} out]} {
            die "$f has no build attestation of release.yml at $commit: [string trim $out]"
        }
    }
    puts "each file of $tag was built by release.yml at $commit"
}

# The draft can change after the download. GitHub gives the sha256 of each
# file of a release, so the tools compare the names and the digests of the
# draft with the files that they checked. The tag can move too, and then
# the source archives of the release and `go get` take another commit
# while each file stays the same, so the tools read the tag again each
# time.
proc sha256 {f} {
    foreach cmd {{sha256sum} {shasum -a 256}} {
        if {![catch {exec {*}$cmd < $f} out]} { return [lindex $out 0] }
    }
    die "no sha256sum or shasum for $f"
}
proc filesOf {dir {pattern *}} {
    lsort [lmap f [glob -nocomplain -directory $dir -tails $pattern] {string cat $f " sha256:" [sha256 $dir/$f]}]
}
# An error goes to the caller, which may have to make a draft again: no `gh`
# of this file here, as it ends the tool.
proc assetsOf {repo tag} {
    lsort [split [exec gh release view $tag -R $repo --json assets --jq {.assets[] | "\(.name) \(.digest)"}] \n]
}
# 1 when the release has the files WANT, and no others but those with a
# name in IGNORE, and the tag is at COMMIT. No answer of GitHub gives 0.
proc sameDraft {repo tag commit want when {ignore {}}} {
    if {[catch {
        set have [lmap l [assetsOf $repo $tag] {if {[lindex $l 0] in $ignore} continue; set l}]
        set now [tagCommit $repo $tag]
    } err]} {
        puts stderr "release: $when, GitHub did not say what is in the release: $err"
        return 0
    }
    if {$now ne $commit} {
        puts stderr "release: $when, the tag $tag is at $now, and the files are from $commit"
        return 0
    }
    if {$have eq $want} { return 1 }
    foreach l $have { if {$l ni $want} { puts stderr "release: $when, the release has $l" } }
    foreach l $want { if {$l ni $have} { puts stderr "release: $when, the release lacks $l" } }
    return 0
}

# Each name in SHA256SUMS must start with the project and the version, so
# the signature of this release fits no other project and no other version.
proc namesFit {dl version} {
    set ch [open $dl/SHA256SUMS]
    set text [string trim [read $ch]]
    close $ch
    foreach line [split $text \n] {
        set name [string range $line 66 end]
        set fits 0
        foreach start [releaseNames $version] { if {[string first $start $name] == 0} { set fits 1 } }
        foreach f $::alsoSigned { if {$name eq [string map [list VERSION $version] $f]} { set fits 1 } }
        if {!$fits} { die "SHA256SUMS names $name, which is no file of $::project $version" }
    }
}
