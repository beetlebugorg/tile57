# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Checks the reference of docs/reference/ against the code.
#
# The check reads three lists:
#
# - The commands of the tile57 program: each name that tools/main.zig
#   compares with the first argument, and `help`. A line with two names,
#   such as `png` and `renderpng`, gives one command and one alias. An
#   alias needs no entry.
# - The functions of the C API: each `export fn tile57_*` of src/, and
#   each function that include/tile57.h or include/tile57_diag.h declares.
# - The entries of the reference: each `command NAME` of a file
#   docs/reference/*.tcl.
#
# It prints each command or function with no entry, and each entry with
# no command or function. With -run PROGRAM, it also runs the examples and
# the errors of the CLI entries with that program (docs/reference/README.md
# gives the rules). It exits with 1 at the first kind of fault.
#
#   ztcl --allow file,channels,exec --tclsh tools/ref-coverage.tcl ?-run zig-out/bin/tile57?

set ROOT [file dirname [file dirname [file normalize [info script]]]]
set PROG ""
if {[lindex $argv 0] eq "-run"} { set PROG [file normalize [lindex $argv 1]] }

proc slurp {path} {
    set f [open $path r]
    set t [read $f]
    close $f
    return $t
}

proc rglob {dir pat} {
    set out [glob -nocomplain -directory $dir -types f $pat]
    foreach d [glob -nocomplain -directory $dir -types d *] { lappend out {*}[rglob $d $pat] }
    return $out
}

# The commands of a file of the reference: a list of lists of words.
proc commands {text} {
    set out {}
    set buf ""
    foreach line [split $text \n] {
        if {$buf eq ""} {
            set t [string trim $line]
            if {$t eq "" || [string index $t 0] eq "#"} { continue }
            set buf $line
        } else {
            append buf \n $line
        }
        if {[info complete $buf\n]} {
            lappend out [string trim $buf]
            set buf ""
        }
    }
    if {$buf ne ""} { error "a brace or a quote has no end" }
    return $out
}

proc dedent {text} {
    set lines [split [string trim $text \n] \n]
    set min 1000
    foreach l $lines {
        if {[string trim $l] eq ""} { continue }
        regexp {^ *} $l sp
        set min [expr {min($min, [string length $sp])}]
    }
    if {$min == 1000} { set min 0 }
    join [lmap l $lines { string range $l $min end }] \n
}

# The commands of the program.
set cli {help}
foreach line [split [slurp [file join $ROOT tools main.zig]] \n] {
    if {[regexp {^\s*if \(std\.mem\.eql\(u8, sub, "([^"]+)"\)} $line -> name]} {
        lappend cli "tile57 $name"
    }
}
set cli [lmap c $cli { expr {$c eq "help" ? "tile57 help" : $c} }]

# The functions of the C API.
set fns {}
foreach f [rglob [file join $ROOT src] *.zig] {
    foreach {- n} [regexp -all -inline {export fn (tile57_[a-z0-9_]+)} [slurp $f]] { dict set fns $n 1 }
}
foreach h {tile57.h tile57_diag.h} {
    foreach {- n} [regexp -all -inline {\m(tile57_[a-z0-9_]+)\(} [slurp [file join $ROOT include $h]]] { dict set fns $n 1 }
}
set fns [lsort [dict keys $fns]]

# The entries of the reference.
set entries {}
foreach f [lsort [glob -directory [file join $ROOT docs reference] *.tcl]] {
    if {[string match _* [file tail $f]]} { continue }
    if {[catch {commands [slurp $f]} cmds]} {
        puts "[file tail $f]: $cmds"
        exit 1
    }
    foreach c $cmds {
        if {[lindex $c 0] ne "command"} {
            puts "[file tail $f]: a command other than `command` at the top: [lindex $c 0]"
            exit 1
        }
        set name [lindex $c 1]
        if {[dict exists $entries $name]} {
            puts "[file tail $f]: two entries for $name"
            exit 1
        }
        dict set entries $name [lindex $c 2]
    }
}

set faults 0
foreach n [concat $cli $fns] {
    if {![dict exists $entries $n]} {
        puts "no entry: $n"
        incr faults
    }
}
foreach n [dict keys $entries] {
    if {$n ni $cli && $n ni $fns} {
        puts "an entry with no command or function: $n"
        incr faults
    }
}
# Each entry has a synopsis and a summary, and a C entry has its group.
dict for {n body} $entries {
    set keys [lmap c [commands $body] { lindex $c 0 }]
    foreach k {group synopsis summary} {
        if {$k ni $keys} {
            puts "$n: no `$k`"
            incr faults
        }
    }
}
set total [expr {[llength $cli] + [llength $fns]}]
if {$faults} {
    puts "$faults faults: see docs/reference/README.md"
    exit 1
}
puts "ok: $total entries: [llength $cli] commands and [llength $fns] functions"
if {$PROG eq ""} { exit 0 }

# The examples. They run in zig-out/ref-examples/, with a copy of the
# sample chart, and a bake of it in out/. The examples of all entries run
# in one folder, in the order of the files and of the entries.
set dir [file join $ROOT zig-out ref-examples]
file delete -force $dir
file mkdir $dir
cd $dir
file copy [file join $ROOT bindings go testdata US5MD1MC.000] US5MD1MC.000
exec $PROG bake US5MD1MC.000 -o out 2>@1

# Runs CMD, with the word tile57 as the program. Gives the exit code and the
# output (stdout and stderr together).
proc run {cmd} {
    global PROG
    set words [lreplace $cmd 0 0 $PROG]
    set code [catch {exec {*}$words 2>@1} out opts]
    if {$code} {
        set ec [dict get $opts -errorcode]
        if {[lindex $ec 0] eq "CHILDSTATUS"} { return [list [lindex $ec 2] $out] }
        if {[lindex $ec 0] eq "NONE"} { return [list 0 $out] }
        return [list 1 $out]
    }
    return [list 0 $out]
}

set n 0
dict for {name body} $entries {
    if {![string match {tile57 *} $name]} { continue }
    foreach c [commands $body] {
        set k [lindex $c 0]
        if {$k ni {example error}} { continue }
        incr n
        set cmd [lindex $c 1]
        lassign [run $cmd] code out
        if {$k eq "example"} {
            if {$code != 0} {
                puts "$name: the example `$cmd` exits with $code:\n$out"
                incr faults
                continue
            }
            # Each line of the result is in the output, in order.
            set at 0
            foreach line [split [dedent [lindex $c 2]] \n] {
                set line [string trim $line]
                if {$line eq "" || $line eq "..."} { continue }
                set i [string first $line $out $at]
                if {$i < 0} {
                    puts "$name: the output of `$cmd` has no line `$line`:\n$out"
                    incr faults
                    break
                }
                set at [expr {$i + [string length $line]}]
            }
        } else {
            set msg [string trim [lindex $c 2]]
            if {$code == 0 && [string first $msg $out] < 0} {
                puts "$name: the error `$cmd` exits with 0 and has no message `$msg`:\n$out"
                incr faults
            } elseif {[string first $msg $out] < 0} {
                puts "$name: the error `$cmd` has no message `$msg`:\n$out"
                incr faults
            }
        }
    }
}
cd $ROOT
if {$faults} {
    puts "$faults examples fail"
    exit 1
}
puts "ok: $n examples and errors"
