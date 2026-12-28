# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Runs a build with Zig, and again when Zig itself crashes (#137): a second
# time, and a third time with an empty local cache. Before the second time it
# fetches all packages, off Windows.
#
#   tclsh tools/zig-retry.tcl ZIG build ARG ...
#
# A crash is the end of ZIG by the signal ABRT, SEGV, or BUS, or the same end of
# a compiler that it started. A compile error, a program of the build that
# crashes, and a build that somebody stops get no other try: the first two are
# faults of the code. In a workflow, one line of the summary says that another
# try ran.
#
# After a third crash the last line is the line of `thrice` below. The job
# Freeze or thaw of main-check.yml looks for it: a crash of the compiler is no
# verdict on the code, so it freezes no branch for it.
#
# Zig 0.17 crashes when it fetches a lazy package from a server that does not
# answer, if another package has it from another address: it loses the error
# and reads a package that is not there. `zig build --fetch=all` gets each
# package from the start, by the first address, with the same check of the
# hash. On Windows it fails: one lazy package of ghostty has two names that
# differ only in case.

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
# One line of the summary of a workflow, and the same on stdout.
proc note {text} {
    global env
    puts stdout "zig-retry: $text"
    flush stdout
    if {[info exists env(GITHUB_STEP_SUMMARY)] && ![catch {open $env(GITHUB_STEP_SUMMARY) a} f]} {
        puts $f $text
        close $f
    }
}
set thrice "The Zig compiler crashed three times, the last time with an empty cache. It is a fault of the compiler, and no verdict on the code: run the job again."

lassign [run $argv] code signal
if {$signal ne ""} {
    note "The Zig compiler crashed (signal $signal). The build runs one more time."
    if {$tcl_platform(platform) ne "windows"} {
        lassign [run [list [lindex $argv 0] build --fetch=all]] fetched -
        if {$fetched != 0} {note "Fetching all packages failed (status $fetched)."}
    }
    lassign [run $argv] code signal
}
if {$signal ne ""} {
    note "The Zig compiler crashed again (signal $signal). The build runs a third time, with an empty local cache."
    set base /tmp
    foreach name {TMPDIR TEMP} {
        if {[info exists env($name)]} {set base $env($name); break}
    }
    set cache [file join $base zig-retry-cache-[pid]-[clock milliseconds]]
    file mkdir $cache
    set had [info exists env(ZIG_LOCAL_CACHE_DIR)]
    if {$had} {set old $env(ZIG_LOCAL_CACHE_DIR)}
    set env(ZIG_LOCAL_CACHE_DIR) $cache
    # An argument --cache-dir wins over the variable, and build.zig passes
    # one: the new folder goes there too.
    set again $argv
    set i [lsearch -exact $again --cache-dir]
    if {$i >= 0 && $i + 1 < [llength $again]} {lset again [expr {$i + 1}] $cache}
    set i [lsearch -glob $again --cache-dir=*]
    if {$i >= 0} {lset again $i --cache-dir=$cache}
    lassign [run $again] code signal
    if {$had} {set env(ZIG_LOCAL_CACHE_DIR) $old} else {unset env(ZIG_LOCAL_CACHE_DIR)}
    file delete -force $cache
    if {$signal ne ""} {
        note $thrice
        set code 1
    }
}
exit $code
