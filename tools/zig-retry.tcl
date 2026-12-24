# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Runs a build with Zig, and one more time when Zig itself crashes (#137).
#
#   tclsh tools/zig-retry.tcl ZIG build ARG ...
#
# A crash is the end of ZIG by the signal ABRT, SEGV, or BUS, or the same end of
# a compiler that it started. A compile error, a program of the build that
# crashes, and a build that somebody stops get no second try: the first two are
# faults of the code. In a workflow, one line of the summary says that a second
# try ran.

proc isCrash {name} {expr {$name in {ABRT SEGV BUS SIGABRT SIGSEGV SIGBUS}}}

# The signal of a compiler of the build that crashed, or "". Zig says on one line
# how the process ended, and on the next one which command that was. The command
# has to begin with the path of `zig`: a program of the build can have any name,
# and can print any text.
proc compilerCrash {zig lines} {
    set signal ""
    foreach line $lines {
        if {$signal ne "" && [regexp {^failed command: (?:cd .* && )?(.*)} $line -> command]
            && [regexp {^ build-(exe|lib|obj) } [string range $command [string length $zig] end]]
            && [string equal -length [string length $zig] $zig $command]} {
            return $signal
        }
        set signal ""
        if {[regexp {^error: process terminated with signal (\w+)$} $line -> name] && [isCrash $name]} {
            set signal $name
        }
    }
    return ""
}

# Runs `argv` and shows its output as it comes. Gives the exit code and the
# signal of a crash of Zig, or "".
proc run {argv} {
    set in [open |[list {*}$argv <@stdin 2>@1] r]
    fconfigure $in -translation binary
    fconfigure stdout -translation binary
    # The end of a build says why it failed.
    set last {}
    while {[gets $in line] >= 0} {
        puts stdout $line
        flush stdout
        lappend last $line
        if {[llength $last] > 4000} {set last [lrange $last end-1999 end]}
    }
    # A pipe with blocking gives the end of the program at its close.
    if {![catch {close $in} message options]} {return {0 ""}}
    set why [dict get $options -errorcode]
    switch [lindex $why 0] {
        CHILDSTATUS {return [list [lindex $why 2] [compilerCrash [lindex $argv 0] $last]]}
        CHILDKILLED {
            set name [lindex $why 2]
            return [list 1 [expr {[isCrash $name] ? [string range $name 3 end] : ""}]]
        }
    }
    puts stderr $message
    return {1 ""}
}

if {$argc == 0} {
    puts stderr "use: tclsh tools/zig-retry.tcl ZIG build ARG ..."
    exit 2
}
lassign [run $argv] code signal
if {$signal ne ""} {
    set note "The Zig compiler crashed (signal $signal). The build runs one more time."
    puts stdout "zig-retry: $note"
    flush stdout
    if {[info exists env(GITHUB_STEP_SUMMARY)] && ![catch {open $env(GITHUB_STEP_SUMMARY) a} f]} {
        puts $f $note
        close $f
    }
    lassign [run $argv] code signal
}
exit $code
