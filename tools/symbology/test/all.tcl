# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Runs each test file of the symbology view in a process of its own, as many
# at once as the computer has cores.
#
#   tclsh tools/symbology/test/all.tcl PROGRAM ?FILE ...?
#
# PROGRAM is tile57-symbology. It reads the app from the disk (--dev). The
# output of a file that fails is printed whole. The exit code is 1 when a file
# fails, says no result, or passes 10 minutes: drawing.test.tcl needs up to 5
# with the Debug build of a land.

namespace eval all {
    variable here [file dirname [file normalize [info script]]]
    variable limit 600000
    variable running 0
    variable bad 0
    variable pass 0
    variable queue {}
}
proc all::cores {} {
    foreach c {{nproc} {sysctl -n hw.ncpu}} {
        if {![catch {exec {*}$c} n] && [string is integer -strict $n]} {return $n}
    }
    return 4
}
proc all::next {} {
    variable queue; variable running; variable program; variable limit
    if {![llength $queue]} return
    set queue [lassign $queue file]
    incr running
    set c [open |[list $program --dev --headless --test $file 2>@1] r]
    fconfigure $c -blocking 0
    set timer [after $limit [list all::late $c $file]]
    fileevent $c readable [list all::read $c $file $timer [clock milliseconds]]
    variable text
    set text($c) ""
}
proc all::late {c file} {
    foreach p [pid $c] {catch {exec kill $p}}
    variable text
    append text($c) "\nall.tcl: stopped after 10 minutes"
}
proc all::read {c file timer start} {
    variable text; variable running; variable bad; variable pass; variable done
    append text($c) [::read $c]
    if {![eof $c]} return
    after cancel $timer
    fconfigure $c -blocking 1
    set failed [catch {close $c}]
    set seconds [format %.1f [expr {([clock milliseconds] - $start) / 1000.0}]]
    set ok [expr {!$failed && [regexp {(\d+) pass, 0 fail} $text($c) - n]}]
    if {$ok} {
        incr pass $n
        puts [format "ok    %-12s %5s s  %d pass" [file rootname [file rootname [file tail $file]]] $seconds $n]
    } else {
        incr bad
        puts "FAIL  [file tail $file] $seconds s\n$text($c)"
    }
    unset text($c)
    incr running -1
    next
    if {!$running} {set done 1}
}
proc all::main {argv} {
    variable here; variable program; variable queue; variable bad; variable pass; variable done
    set queue [lassign $argv program]
    if {$program eq ""} {puts stderr "usage: tclsh tools/symbology/test/all.tcl PROGRAM ?FILE ...?"; exit 2}
    set program [file normalize $program]
    # The largest file first, so that it does not run alone at the end.
    if {![llength $queue]} {set queue [lsort -decreasing -command {apply {{a b} {expr {[file size $a] - [file size $b]}}}} [glob $here/*.test.tcl]]}
    set files [llength $queue]
    set start [clock milliseconds]
    for {set i [cores]} {$i > 0} {incr i -1} {next}
    vwait all::done
    puts "$pass tests pass, $bad of $files files fail, [expr {([clock milliseconds] - $start) / 1000}] s"
    exit [expr {$bad > 0}]
}
all::main $argv
