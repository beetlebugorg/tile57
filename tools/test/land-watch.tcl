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
# 1 when the process runs. A child that ended and that nobody waited for (Z)
# does not run.
proc alive {pid} {expr {![catch {exec ps -o stat= -p $pid} s] && ![string match Z* [string trim $s]]}}
proc readFile {path} {set f [open $path]; set t [read $f]; close $f; return $t}
set log [file join $tmp check.log]

set env(TILE57_LAND_IDLE) 3
set t0 [clock seconds]
set code [land::watched "sleep 60" $log]
check "idle: stopped" [list $code [expr {[clock seconds] - $t0 < 20}]] {1 1}
check "idle: the line in the log" [string match "*used no CPU time for 3 s: stopped*" [readFile $log]] 1
check "idle: no pid file" [file exists [file join $tmp check.pgid]] 0

check "idle: the reason" $land::stop "used no CPU time for 3 s"

# Why a check ended: a signal from outside, no start, or its own exit code.
foreach {name script want} {
    "its own failure" {exit 1} ""
    "a crash" {sh -c 'kill -SEGV $$'} ""
    "the signal TERM" {kill -TERM $$} "stopped by the signal TERM"
    "the signal KILL of a child" {sh -c 'kill -KILL $$'; exit $?} "stopped by the signal KILL"
    "no program" {tile57-no-such-program} "a command of the check did not start (exit code 127)"
} {
    set code [land::watched "($script) 2> /dev/null" $log]
    check "reason: $name" [list $code $land::stop] [list 1 $want]
}
# A check that passes, and the log of a build whose child was killed.
land::watched {exit 0} $log
check "reason: none" $land::stop ""
set f [open $log w]; puts $f "error: process terminated with signal KILL"; close $f
check "log: a child of the build was killed" [land::infraFault $log] "terminated with signal KILL"
set f [open $log w]; puts $f "error: process terminated with signal SEGV"; close $f
check "log: a crash is a failure" [land::infraFault $log] ""

# systemd-run with no user bus: the checks run with no cap, and not at all
# with a cap that fails.
set bin [file join $tmp bin]
file mkdir $bin
set path $env(PATH)
set env(PATH) "$bin:$path"
foreach {name text want} {
    "no bus" "echo 'Failed to connect to bus' >&2; exit 1" ""
    "works" {while [ "$1" != -- ]; do shift; done; shift; exec "$@"} "systemd-run *"
} {
    set f [open [file join $bin systemd-run] w]; puts $f "#!/bin/sh\n$text"; close $f
    file attributes [file join $bin systemd-run] -permissions 0755
    auto_reset
    unset -nocomplain land::capped
    check "systemd-run: $name" [string match $want [land::wrap]] 1
}
check "systemd-run: the cap of a check" [regexp -inline {MemoryMax=\S+} [land::wrap 10]] MemoryMax=10G
set env(PATH) $path

set pf [file join $tmp left.pid]
set code [land::watched "sleep 60 > /dev/null 2>&1 & echo \$! > [land::shq $pf]; exit 0" $log]
set left [string trim [readFile $pf]]
check "tree: the exit code" $code 0
check "tree: the process left behind ends" [alive $left] 0

# The busy checks need a part of a core. On a computer with other work they
# get less of it, and the 3 s of the limit can pass with too little CPU time.
# So the seconds of the watch are here the CPU seconds of a process that
# always works: they go as slowly as the check itself. On a free core they
# are the seconds of the clock.
set reference [open |[list perl -e {setpgrp(0, 0); $| = 1; print "\n"; 1 while 1}] r]
gets $reference
proc land::clock {what} {expr {int([land::groupCpu $::referencePid])}}
set referencePid [pid $reference]

set code [land::watched {i=0; end=$(($(date +%s) + 6)); while [ $(date +%s) -lt $end ]; do i=$((i+1)); done; exit 0} $log]
check "busy: runs to its end" $code 0

# The sum of the CPU time falls when a process with much of it ends. The
# next process works a little, and that is no idle check.
set code [land::watched {perl -e '$e = time + 6; 1 while time < $e'
    perl -e 'for (1 .. 8) {$t = (times)[0]; 1 while (times)[0] < $t + 0.2; select(undef, undef, undef, 0.8)}'} $log]
check "busy: after a process with much CPU time ended" $code 0

# A check of many short processes that work: ps counts whole seconds on
# Linux and leaves out the processes that ended, so it looked idle there.
set code [land::watched {end=$(($(date +%s) + 8)); while [ $(date +%s) -lt $end ]; do perl -e '1 for 1 .. 200000'; done; exit 0} $log]
check "busy: many short processes" $code 0
check "busy: the reference worked" [expr {[land::groupCpu $referencePid] > 0}] 1
rename land::clock {}
exec kill -KILL $referencePid
catch {close $reference}

# A sleeping loop with a little CPU time is idle. Only Linux counts
# exactly enough to tell it from work.
if {[file exists /proc/self/stat]} {
    set t0 [clock seconds]
    set code [land::watched {while true; do sleep 0.2; done} $log]
    check "idle: a loop with sleep" [list $code [expr {[clock seconds] - $t0 < 30}]] {1 1}
}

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
