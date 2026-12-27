# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Tests of the names of red tests under a failed check of tools/land.tcl
# (land::redTests): the lines of Zig, of tcltest, and of
# tools/symbology/test, at most 20, and a check that fails with them
# prints them under its line.
#
#   tclsh tools/test/land-red.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set argv {-why}
source [file join $top tools land.tcl]
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] land-red-[pid]]
file delete -force $tmp
file mkdir $tmp
set fails 0
proc check {name got want} {
    if {$got ne $want} {puts "FAIL $name: got {$got}, want {$want}"; incr ::fails} else {puts "ok   $name"}
}
proc write {path text} {set f [open $path w]; puts -nonewline $f $text; close $f}

write [file join $tmp a.log] "info: fetching\nerror: 'tile.test.a cell of 0 rows' failed:\n  expected 1\n==== draw-3 the light of a buoy FAILED\nFAIL  browse.test.tcl 12.1 s\nFAILURE of nothing\nok    keys 1.0 s  4 pass\nthe end\n"
check "redTests: Zig, tcltest, and the symbology files" [land::redTests [file join $tmp a.log]] {{error: 'tile.test.a cell of 0 rows' failed:} {==== draw-3 the light of a buoy FAILED} {FAIL  browse.test.tcl 12.1 s}}
check "redTests: a log with no red test" [land::redTests [file join $tmp a.log.none]] {}
write [file join $tmp b.log] [string repeat "FAIL x\n" 30]
set got [land::redTests [file join $tmp b.log]]
check "redTests: at most 20, and a last line" [list [llength $got] [lindex $got end]] {21 {and more}}

# A failed check prints its line, then the names.
set env(TILE57_ZIG_CACHE) [file join $tmp zc]
unset -nocomplain env(TILE57_LAND_FAKE)
write [file join $tmp red.sh] "echo '==== t-1 one FAILED'\necho 'FAIL  two.test.tcl 1 s'\necho 'run tclsh failure'\nexit 1\n"
set land::checks [dict create red {{} {sh red.sh} 1}]
set out [file join $tmp out.txt]
set keep [open $out w]
rename puts land::realPuts
proc puts {args} {if {[llength $args] == 1} {land::realPuts $::keep [lindex $args 0]} else {land::realPuts {*}$args}}
set rows [land::runChecks $tmp {red} [file join $tmp logs]]
rename puts {}
rename land::realPuts puts
close $keep
set f [open $out]; set lines [split [string trim [read $f]] \n]; close $f
check "runChecks: the state and the last line" [lmap r $rows {list [lindex $r 1] [lindex $r 3]}] {{fail {run tclsh failure}}}
check "runChecks: the names under the line" [lrange $lines end-1 end] {{      ==== t-1 one FAILED} {      FAIL  two.test.tcl 1 s}}

file delete -force $tmp
puts [expr {$fails ? "land-red: $fails failed" : "land-red: all passed"}]
exit [expr {$fails > 0}]
