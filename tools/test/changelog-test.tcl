# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Tests of tools/changelog.tcl: the order of the areas, a release, the
# notes, and which changes need an entry.
#
# Use: tclsh tools/test/changelog-test.tcl

source [file join [file dirname [file dirname [file normalize [info script]]]] changelog.tcl]
set bad 0
proc is {name got want} {
    if {$got ne $want} {puts "FAIL $name\n  got:  $got\n  want: $want"; set ::bad 1}
}
set text "# Changelog\n\n## Unreleased\n\nA lead.\n\n### Chart files\n\n- old\n\n## v1.0.0 (2026-01-01)\n\n- first\n"
set new [changelog::merge $text {{Safety "- a wreck" x} {Charts "- new" y}}]
is "a new area comes at its place, and an old one gets the entry at its end" $new \
    "# Changelog\n\n## Unreleased\n\nA lead.\n\n### Dangers and depths\n\n- a wreck\n\n### Chart files\n\n- old\n- new\n\n## v1.0.0 (2026-01-01)\n\n- first\n"
is "no entry changes nothing" [changelog::merge $text {}] $text
is "code needs an entry" [changelog::needs {src/chart.zig}] 1
is "an entry is enough" [changelog::needs {src/chart.zig changes/12-x.md}] 0
is "the README is no entry" [changelog::needs {src/chart.zig changes/README.md}] 1
is "a test needs none" [changelog::needs {src/scene/symplace_test.zig tools/symbology/test/lab.test.tcl docs/x.md}] 0

# Not beside this file: what a stopped run leaves could get into a commit.
set dir [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] changelog-test-[pid]]
file mkdir [file join $dir changes]
set changelog::root $dir
changelog::write [file join $dir CHANGELOG.md] $text
changelog::write [file join $dir changes 7-a.md] "<!-- area: Safety -->\n- a wreck (#7)\n"
changelog::write [file join $dir changes README.md] "text"

changelog::main {--release 1.1.0 2026-02-02}

set out [changelog::read [file join $dir CHANGELOG.md]]
is "the release has its section" [regexp {## Unreleased\n\n## v1.1.0 \(2026-02-02\)\n\nA lead\.\n\n### Dangers and depths\n\n- a wreck \(#7\)} $out] 1
is "the entry moved" [file exists [file join $dir changes 1.1.0 7-a.md]] 1
is "the notes" [string trim [lindex [changelog::section $out v1.0.0] 1]] "- first"
is "the text of a release is the part above its first area" [changelog::lead "A lead.\n\n### Safety\n\n- a\n\n### Docs\n\n- b"] "A lead."
is "and with no such part it is all of it" [changelog::lead "### Safety\n\n- a"] "### Safety\n\n- a"
changelog::write [file join $dir CHANGELOG.md] "# Changelog\n\n## v1.0.0 (2026-01-01)\n\n\u00a9 IHO\n"
file mkdir [file join $dir tools]; file copy [file join [file dirname [file dirname [file normalize [info script]]]] changelog.tcl] [file join $dir tools]
set f [open "|[list env LC_ALL=C [info nameofexecutable] [file join $dir tools changelog.tcl] --notes 1.0.0]" rb]; set said [read $f]; close $f
is "it is UTF-8 in a shell with no language" [string trim $said] [encoding convertto utf-8 "\u00a9 IHO"]
changelog::write [file join $dir CHANGELOG.md] $out
foreach {version want} {1.2.0-beta1 0 1.2.0-beta.2 0 1.2 1 1.2.0-beta 1 v1.2.0 1} {
    is "the name $version" [catch {changelog::main [list --release $version 2026-03-03]}] $want
}
changelog::write [file join $dir changes 8-b.md] "- no area"
is "an entry with no area stops" [catch {changelog::entries [file join $dir changes]}] 1
file delete -force $dir
if {$bad} {exit 1}
puts ok
