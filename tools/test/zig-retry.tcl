# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Tests of tools/zig-retry.tcl with a false zig: a crash of the compiler gets
# a second try and a third one with an empty cache, and each other end gets
# none. Linux and macOS.
#
#   tclsh tools/test/zig-retry.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
if {$tcl_platform(platform) eq "windows"} {
    puts "zig-retry: skipped (it needs sh)"
    exit 0
}
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] zig-retry-[pid]]
file mkdir $tmp
set fails 0
# The cache of the caller, if any, is set again below by one test.
unset -nocomplain env(ZIG_LOCAL_CACHE_DIR)
proc readFile {path} {
    if {![file exists $path]} {return ""}
    set f [open $path]; set t [read $f]; close $f; return $t
}

# A false zig runs `first` on its first call, `then` on its second, and
# `third` on each later one, `then` when it is "". Each call writes a line of
# `calls`: the local cache that it got, and the number of files in it. As in
# Zig, an argument --cache-dir wins over ZIG_LOCAL_CACHE_DIR. ARGS come after
# `build install`. A call with --fetch=all writes a line of `fetches` and
# ends with FAKE_FETCH, 0 by default.
# Gives the exit code, the number of calls, and the lines of the summary.
proc try {first then {third ""} args} {
    global tmp top env
    if {$third eq ""} {set third $then}
    set zig [file join $tmp zig]
    foreach name {calls summary fetches} {file delete [file join $tmp $name]}
    set f [open $zig w]
    puts $f "#!/bin/sh\nulimit -c 0\ncase \" \$* \" in *\" --fetch=all \"*) echo fetch >> '$tmp/fetches'; exit \$\{FAKE_FETCH:-0\} ;; esac\nc=\$\{ZIG_LOCAL_CACHE_DIR:-none\}\np=\nfor a in \"\$@\"; do\nif \[ \"\$p\" = --cache-dir \]; then c=\$a; fi\ncase \$a in --cache-dir=*) c=\$\{a#--cache-dir=\} ;; esac\np=\$a\ndone\necho \"call \$c \$(ls -A \"\$c\" 2>/dev/null | wc -l | tr -d ' ')\" >> '$tmp/calls'\nn=\$(wc -l < '$tmp/calls')\nif \[ \$n -eq 1 \]; then\n$first\nelif \[ \$n -eq 2 \]; then\n$then\nelse\n$third\nfi"
    close $f
    file attributes $zig -permissions 0755
    set env(GITHUB_STEP_SUMMARY) [file join $tmp summary]
    set code 0
    if {[catch {exec [info nameofexecutable] [file join $top tools zig-retry.tcl] $zig build install {*}$args 2>@1} ::out options]} {
        set code [lindex [dict get $options -errorcode] 2]
    }
    list $code [regexp -all call [readFile $tmp/calls]] [regexp -all {\n} [readFile $tmp/summary]]
}
proc check {name got want} {
    if {$got ne $want} {puts "FAIL $name: got {$got}, want {$want}\n$::out"; incr ::fails} else {puts "ok   $name"}
}
proc says {signal command} {
    return "echo 'error: process terminated with signal $signal'; echo 'failed command: $command'; exit 1"
}

foreach signal {ABRT SEGV BUS} {
    check "a crash with $signal, then a good build" [try "kill -$signal \$\$" "exit 0"] {0 2 1}
}
check "the summary names the signal" [string match "*crashed (signal BUS)*" [readFile $tmp/summary]] 1
check "a crash, then a compile error" [try {kill -ABRT $$} {exit 1}] {1 2 1}
check "two crashes, then a good build" [try {kill -ABRT $$} {kill -SEGV $$} {exit 0}] {0 3 2}
set calls [split [string trim [readFile $tmp/calls]] \n]
check "the first two keep the cache" [lmap c [lrange $calls 0 1] {lindex $c 1}] {none none}
check "the third has an empty cache of its own" [list [string match */zig-retry-cache-* [lindex $calls 2 1]] [lindex $calls 2 2]] {1 0}
check "and it is gone after" [file exists [lindex $calls 2 1]] 0
check "two crashes, then a compile error" [try {kill -ABRT $$} {kill -ABRT $$} {exit 1}] {1 3 2}
check "three crashes" [try {kill -ABRT $$} {kill -ABRT $$}] {1 3 3}
check "its last line is the one that Freeze or thaw looks for" \
    [list [string match "*\nzig-retry: The Zig compiler crashed three times, the last time with an empty cache. It is a fault of the compiler, and no verdict on the code: run the job again.*" $out] \
        [string match "The Zig compiler crashed three times, *" [lindex [split [string trim [readFile $tmp/summary]] \n] end]]] {1 1}
set env(ZIG_LOCAL_CACHE_DIR) $tmp/own
check "a cache of the caller" [try {kill -ABRT $$} {kill -ABRT $$} {exit 0}] {0 3 2}
check "is the cache of the first two" [lmap c [lrange [split [string trim [readFile $tmp/calls]] \n] 0 1] {lindex $c 1}] [list $tmp/own $tmp/own]
unset env(ZIG_LOCAL_CACHE_DIR)
# build.zig passes --cache-dir, which wins over the variable (#137).
foreach form {{--cache-dir ARG} --cache-dir=ARG} {
    set form [string map [list ARG $tmp/arg] $form]
    check "a crash with $form, then a third build" [try {kill -ABRT $$} {kill -ABRT $$} {exit 0} {*}$form] {0 3 2}
    set calls [split [string trim [readFile $tmp/calls]] \n]
    check "with $form, the first two keep it" [lmap c [lrange $calls 0 1] {lindex $c 1}] [list $tmp/arg $tmp/arg]
    check "with $form, the third has an empty cache of its own" [list [string match */zig-retry-cache-* [lindex $calls 2 1]] [lindex $calls 2 2]] {1 0}
}
check "a crash of a compiler that zig started" [try [says SEGV "$tmp/zig build-exe -OReleaseSafe main.zig"] {exit 0}] {0 2 1}
check "the same in another folder" [try [says ABRT "cd /a && $tmp/zig build-lib main.zig"] {exit 0}] {0 2 1}

# Before the second try all packages are fetched once (Zig 0.17 crashes on a
# lazy package from a server that does not answer).
proc fetches {} {regexp -all fetch [readFile $::tmp/fetches]}
check "two crashes fetch all packages once" [list [try {kill -ABRT $$} {kill -SEGV $$} {exit 0}] [fetches]] {{0 3 2} 1}
check "a good build fetches no package" [list [try {exit 0} {exit 0}] [fetches]] {{0 1 0} 0}
check "a compile error fetches no package" [list [try {exit 1} {exit 0}] [fetches]] {{1 1 0} 0}
set env(FAKE_FETCH) 1
check "a fetch that fails, then a good build" [list [try {kill -ABRT $$} {exit 0}] [fetches]] {{0 2 2} 1}
check "the summary says that it failed" [string match "*Fetching all packages failed (status 1)*" [readFile $tmp/summary]] 1
unset env(FAKE_FETCH)
check "a good build" [try {echo built} {exit 9}] {0 1 0}
check "its output" [string match *built* $out] 1
check "a compile error" [try {echo "main.zig:1:1: error: expected type expression" >&2; exit 1} {exit 0}] {1 1 0}
check "its text" [string match "*main.zig:1:1: error*" $out] 1
check "the exit code stays" [try {exit 7} {exit 0}] {7 1 0}
check "a program of the build that crashes" [try [says SEGV ".zig-cache/o/1/make-table out.bin"] {exit 0}] {1 1 0}
check "a program with build-exe in its arguments" [try [says SEGV "./zigzag build-exe x"] {exit 0}] {1 1 0}
check "a program with the name zig" [try [says ABRT "./.zig-cache/o/1/zig build-exe x"] {exit 0}] {1 1 0}
check "a program with the compiler in its arguments" [try [says ABRT ".zig-cache/o/1/make $tmp/zig build-exe x"] {exit 0}] {1 1 0}
check "a compile error after a program that talks about a signal" \
    [try "echo 'child process terminated with signal SEGV'; echo 'failed command: $tmp/zig build-exe main.zig'; exit 1" {exit 0}] {1 1 0}
check "a test that ends with a signal" [try {echo "test process unexpectedly terminated with signal SEGV"; echo "failed command: .zig-cache/o/1/test"; exit 1} {exit 0}] {1 1 0}
foreach signal {TERM KILL INT} {
    check "a build that is stopped with $signal" [try "kill -$signal \$\$" "exit 0"] {1 1 0}
}
file delete -force $tmp
puts [expr {$fails ? "zig-retry: $fails failed" : "zig-retry: ok"}]
exit [expr {$fails > 0}]
