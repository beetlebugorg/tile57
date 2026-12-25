# tclsh tools/check-repo.tcl: the cheap checks of the repository
# (AGENTS.md). The lander runs it on each land. It reads only the files
# that git tracks, and it exits with 1 when a check fails.
#
# 1. No path of one machine in src/, tools/, bindings/, include/, or
#    build.zig: no /home/, /data/, or /Users/. Real chart paths come
#    from arguments or the environment.
# 2. No reference to the specs folder in a comment of the code. The
#    specs folder is not in git, so a comment describes the design.
# 3. No tracked file under charts/, test/, or specs/. These folders hold
#    large local data and private notes.
# 4. The reference covers each command and each C function, and each
#    function of include/tile57.h has a Zig form (tools/ref-coverage.tcl).
# 5. build.zig.zon names the commit of the S-101 catalogue that the
#    submodule has. A checkout builds with the submodule, and a program
#    that uses the Zig package builds with build.zig.zon.
# 6. The page of the tile schema has each field that the code writes into a
#    tile, and no other.
# 7. The first chart in Tcl builds with the ztcl of the Tcl binding.

set root [file dirname [file dirname [file normalize [info script]]]]
proc git {args} {exec git -C $::root {*}$args}

set bad 0
proc fail {text} {
    puts "FAIL $text"
    incr ::bad
}

set files [split [git ls-files] \n]
# This file names the patterns, so it is not checked.
set self tools/check-repo.tcl

set code {}
foreach f $files {
    if {$f eq $self} continue
    if {[regexp {^(src|tools|bindings|include)/} $f] || $f eq "build.zig"} {
        if {[regexp {\.(zig|c|h|go|tcl|sh|py|js|mjs|ts)$} $f]} {lappend code $f}
    }
}

foreach f $code {
    set ch [open [file join $root $f]]
    fconfigure $ch -encoding utf-8
    set n 0
    while {[gets $ch line] >= 0} {
        incr n
        if {[regexp {(/home/|/data/|/Users/)[A-Za-z0-9_.-]} $line]} {
            fail "$f:$n: a path of one machine: [string trim $line]"
        }
        if {[regexp {(//|#)[^\n]*\mspecs/} $line]} {
            fail "$f:$n: a reference to the specs folder in a comment"
        }
    }
    close $ch
}

foreach f $files {
    if {[regexp {^(charts|test|specs)/} $f]} {fail "$f: a tracked file in a folder of local data"}
}

if {[catch {exec [info nameofexecutable] [file join $root tools ref-coverage.tcl]} out]} {
    fail "the reference: $out"
}

# Each field that a bake or the compositor writes into a tile is on the page of the
# tile schema, and each field in the tables of the page is in the code.
set written {}
foreach f {src/scene/scene.zig src/compose/compose.zig src/compose/boundary.zig} {
    set ch [open [file join $root $f]]
    fconfigure $ch -encoding utf-8
    set test 0
    while {[gets $ch line] >= 0} {
        if {[string match "test \"*" $line]} {set test 1}
        if {$line eq "\}"} {set test 0}
        if {!$test} {
            # Such as `.key = "band"`, and `.{ "scamin", "vz" }` of the gates
            foreach {- key} [regexp -all -inline {\.key = "(\w+)"} $line] {dict set written $key $f}
            if {![string match "*|gate|*" $line]} continue
            foreach {- key} [regexp -all -inline {\.\{ "\w+", "(\w+)" \}} $line] {dict set written $key $f}
        }
    }
    close $ch
}
set ch [open [file join $root docs/docs/tile-schema.md]]
fconfigure $ch -encoding utf-8
set page {}
set table 0
while {[gets $ch line] >= 0} {
    if {[string match "| Field |*" $line]} {set table 1} elseif {![string match "|*" $line]} {set table 0}
    if {!$table} continue
    foreach {- key} [regexp -all -inline {`(\w+)`} [lindex [split $line |] 1]] {dict set page $key 1}
}
close $ch
foreach {key f} $written {
    if {![dict exists $page $key]} {fail "docs/docs/tile-schema.md: no field $key, which $f writes into a tile"}
}
foreach key [dict keys $page] {
    if {[dict exists $written $key] || [string match *_LANG $key]} continue
    fail "docs/docs/tile-schema.md: the field $key is not in the code"
}

set catalogue vendor/S-101_Portrayal-Catalogue
set commit [lindex [git ls-files -s $catalogue] 1]
set ch [open [file join $root build.zig.zon]]
set zon [read $ch]
close $ch
if {![regexp {S-101_Portrayal-Catalogue/archive/([0-9a-f]+)\.tar\.gz} $zon -> pinned]} {
    fail "build.zig.zon: no archive of the S-101 catalogue"
} elseif {$pinned ne $commit} {
    fail "build.zig.zon: the S-101 catalogue is at $pinned, and $catalogue is at $commit. Change the url, then the hash (zig fetch URL)"
}

foreach f {bindings/tcl/build.zig.zon bindings/tcl/examples/first-chart/build.zig.zon} {
    set ch [open [file join $root $f]]
    if {![regexp {beetlebugorg/ztcl#([0-9a-f]+)",\s*\.hash = "([^"]+)"} [read $ch] -> commit hash]} {fail "$f: no pin of ztcl"}
    close $ch
    lappend pins [list $commit $hash]
}
if {[lindex $pins 0] ne [lindex $pins 1]} {
    fail "$f: ztcl is at [lindex $pins 1 0], and bindings/tcl/build.zig.zon has [lindex $pins 0 0]. Copy its url and its hash"
}

puts "check-repo: [llength $code] files of code, $bad faults"
exit [expr {$bad ? 1 : 0}]
