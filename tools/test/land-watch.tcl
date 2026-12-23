# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Tests of the watch of a check of tools/land.tcl (land::watched): a check
# with no CPU time stops, a process that a check leaves behind ends, a busy
# check runs to its end, and a later land ends the group of a stopped land
# only when its leader is the same process. Linux and macOS: it needs perl
# and ps, and skips elsewhere.
#
#   tclsh tools/test/land-watch.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set argv {-why}
source [file join $top tools land.tcl]
if {$tcl_platform(platform) eq "windows" || [auto_execok perl] eq "" || [land::groupCpu 0] < 0} {
    puts "land-watch: skipped (no perl or ps)"
    exit 0
}
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] land-watch-[pid]]
file mkdir $tmp
set fails 0
proc check {name got want} {
    if {$got ne $want} {puts "FAIL $name: got {$got}, want {$want}"; incr ::fails} else {puts "ok   $name"}
}
proc alive {pid} {expr {![catch {exec kill -0 $pid}]}}
proc readFile {path} {set f [open $path]; set t [read $f]; close $f; return $t}
set log [file join $tmp check.log]

set env(TILE57_LAND_IDLE) 3
set t0 [clock seconds]
set code [land::watched "sleep 60" $log]
check "idle: stopped" [list $code [expr {[clock seconds] - $t0 < 20}]] {1 1}
check "idle: the line in the log" [string match "*used no CPU time for 3 s: stopped*" [readFile $log]] 1
check "idle: no pid file" [file exists [file join $tmp check.pgid]] 0

set pf [file join $tmp left.pid]
set code [land::watched "sleep 60 > /dev/null 2>&1 & echo \$! > [land::shq $pf]; exit 0" $log]
set left [string trim [readFile $pf]]
check "tree: the exit code" $code 0
check "tree: the process left behind ends" [alive $left] 0

set code [land::watched {i=0; end=$(($(date +%s) + 6)); while [ $(date +%s) -lt $end ]; do i=$((i+1)); done; exit 0} $log]
check "busy: runs to its end" $code 0

# A group of a stopped land: ended only when the start time is the same.
proc group {} {
    set ch [open |[list perl -e {setpgrp(0, 0); exec @ARGV or die} sleep 60] r]
    after 300
    return [pid $ch]
}
set g [group]
set stale [file join $tmp check.pgid]
set f [open $stale w]; puts $f [list $g "Mon Jan  1 00:00:00 2001"]; close $f
land::stale $stale
check "stale: another start time leaves the group" [alive $g] 1
set f [open $stale w]; puts $f [list $g [land::started $g]]; close $f
land::stale $stale
after 600
check "stale: the same leader ends" [alive $g] 0
catch {exec kill -KILL -- -$g}

file delete -force $tmp
puts [expr {$fails ? "land-watch: $fails failed" : "land-watch: all passed"}]
exit [expr {$fails > 0}]
