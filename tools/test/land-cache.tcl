# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Tests of the Zig cache of tools/land.tcl: a check that fails on a
# manifest of an output that is gone runs a second time after the lander
# empties h/, a check that fails for another reason runs once, the forms
# of the fault, and the prune deletes the cache in one rename.
#
#   tclsh tools/test/land-cache.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set argv {-why}
source [file join $top tools land.tcl]
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] land-cache-[pid]]
file delete -force $tmp
file mkdir $tmp
set fails 0
proc check {name got want} {
    if {$got ne $want} {puts "FAIL $name: got {$got}, want {$want}"; incr ::fails} else {puts "ok   $name"}
}
proc write {path text} {set f [open $path w]; puts -nonewline $f $text; close $f}
proc lines {path} {set f [open $path]; set n [llength [split [string trim [read $f]] \n]]; close $f; return $n}

# The check stale fails while h/ has the manifest. The commands are
# scripts: exec of Tcl on Windows breaks up the quotes of a command.
set cache [file join $tmp zc]
file mkdir [file join $cache h] [file join $cache o]
write [file join $cache h stale.txt] "0 1 2 abc options.zig\n"
set env(TILE57_ZIG_CACHE) $cache
unset -nocomplain env(TILE57_LAND_FAKE)
write [file join $tmp stale.sh] "echo x >> count\nif test -f zc/h/stale.txt; then echo 'error: unable to load options.zig: FileNotFound'; exit 1; fi\n"
write [file join $tmp real.sh] "echo x >> count.real\necho 'error: expected type bool, found u8'\nexit 1\n"
set land::checks [dict create stale {{} {sh stale.sh} 1} real {{} {sh real.sh} 1}]
set rows [land::runChecks $tmp {stale real} [file join $tmp logs]]
check "cache: the check passes on the second run" [lmap r $rows {lrange $r 0 1}] {{stale ok} {real fail}}
check "cache: two runs of the check with the fault, one of the other" [list [lines [file join $tmp count]] [lines [file join $tmp count.real]]] {2 1}
check "cache: the manifests are gone, h/ stays" [list [glob -nocomplain -directory [file join $cache h] *] [file isdirectory [file join $cache h]]] {{} 1}

set i 0
foreach {text want} {
    "error: unable to load options.zig: FileNotFound" 1
    "error: FileNotFound: CACHE/o/0123456789abcdef0123456789abcdef/options.zig" 1
    "error: checking cache failed: FileNotFound" 1
    "error: expected type bool, found u8" 0
} {
    write [file join $tmp f[incr i].log] $text
    check "cacheFault: $text" [expr {[land::cacheFault [file join $tmp f$i.log]] ne ""}] $want
}

# The prune renames the cache before it deletes it, and leaves an empty
# cache.
set pc [file join $tmp pc]
file mkdir [file join $pc h] [file join $pc o a]
write [file join $pc o a big] [string repeat x 400000]
set dir [file join $tmp state]
file mkdir $dir
rename file land::realFile
proc file {args} {
    if {[lindex $args 0] eq "delete" && [lindex $args end] eq $::pc} {lappend ::deletedInPlace $::pc}
    land::realFile {*}$args
}
set deletedInPlace {}
land::prune $dir $pc 0
rename file {}
rename land::realFile file
check "prune: no delete of the cache in place" $deletedInPlace {}
check "prune: an empty cache, and no old one" [list [glob -nocomplain -directory $pc *] [glob -nocomplain -directory $tmp pc.old-*]] {{} {}}

# A prune or an emptying of h/ that stopped between the rename and the
# delete left an old folder of a process that is gone. The next prune and
# the next emptying delete it, also when the cache is under the limit.
set gone 999999
while {[land::alive $gone]} {incr gone}
file mkdir [file join $tmp pc.old-$gone x] [file join $pc h.old-$gone x] [file join $pc h]
land::prune $dir $pc 100
check "prune: the old cache of a prune that stopped goes" [glob -nocomplain -directory $tmp pc.old-*] {}
land::emptyManifests $pc
check "emptyManifests: the old h/ of one that stopped goes" [lsort [glob -nocomplain -tails -directory $pc *]] {h}

file delete -force $tmp
puts [expr {$fails ? "land-cache: $fails failed" : "land-cache: all passed"}]
exit [expr {$fails > 0}]
