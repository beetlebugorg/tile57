# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Tests of tools/zig-retry.tcl with a false zig: a crash of the compiler gets
# one more try, and each other end gets none. Linux and macOS.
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
proc readFile {path} {
    if {![file exists $path]} {return ""}
    set f [open $path]; set t [read $f]; close $f; return $t
}

# A false zig runs `first` on its first call, and `then` on each later one.
# Gives the exit code, the number of calls, and the lines of the summary.
proc try {first then} {
    global tmp top env
    set zig [file join $tmp zig]
    foreach name {calls summary} {file delete [file join $tmp $name]}
    set f [open $zig w]
    puts $f "#!/bin/sh\nulimit -c 0\necho call >> '$tmp/calls'\nif \[ \$(wc -l < '$tmp/calls') -eq 1 \]; then\n$first\nelse\n$then\nfi"
    close $f
    file attributes $zig -permissions 0755
    set env(GITHUB_STEP_SUMMARY) [file join $tmp summary]
    set code 0
    if {[catch {exec [info nameofexecutable] [file join $top tools zig-retry.tcl] $zig build install 2>@1} ::out options]} {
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
check "two crashes" [try {kill -ABRT $$} {kill -ABRT $$}] {1 2 1}
check "a crash, then a compile error" [try {kill -ABRT $$} {exit 1}] {1 2 1}
check "a crash of a compiler that zig started" [try [says SEGV "$tmp/zig build-exe -OReleaseSafe main.zig"] {exit 0}] {0 2 1}
check "the same in another folder" [try [says ABRT "cd /a && $tmp/zig build-lib main.zig"] {exit 0}] {0 2 1}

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
