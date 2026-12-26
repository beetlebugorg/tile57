# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Checks the reference of docs/reference/ against the code.
#
# The check reads four lists:
#
# - The commands of the tile57 program: each name that tools/main.zig
#   compares with the first argument, and `help`. A line with two names,
#   such as `png` and `renderpng`, gives one command and one alias. An
#   alias needs no entry.
# - The functions of the C API: each `export fn tile57_*` of src/, and
#   each function that include/tile57.h or include/tile57_diag.h declares.
# - The commands of the Tcl binding: each `proc tile57::NAME` of
#   bindings/tcl/src/tile57.tcl, with the words that its message
#   "must be ..." gives, and the same for the command of a chart (`$chart`)
#   and of a compositor (`$compose`). The list `inner` has those that are
#   for our own tools, and they need no entry. Each option that a command
#   takes stands in its entry.
# - The entries of the reference: each `command NAME` of a file
#   docs/reference/*.tcl.
#
# It prints each command or function with no entry, and each entry with
# no command or function. Each entry of a C function has a Zig form (the
# key zig). With -run PROGRAM, it also runs the examples and the errors of
# the CLI entries with that program (docs/reference/README.md gives the
# rules). With -zig ZIG, it compiles the Zig examples of the C entries in
# one test (`zig build ref-zig`; ZIG can be a command with arguments, such
# as a lock), and compares the error set of each Zig
# function with the key errors of its entry. With -cc CC, it compiles and
# links each C example against zig-out/lib/libtile57.a. With -tcl PROGRAM,
# it runs the examples and the errors of the Tcl entries with that program
# (a command with arguments, such as {zig build tcl --}). It exits with 1
# at the first kind of fault.
#
#   ztcl --allow file,channels,exec --tclsh tools/ref-coverage.tcl ?-run zig-out/bin/tile57? ?-zig zig? ?-cc gcc? ?-tcl {zig build tcl --}?

set ROOT [file dirname [file dirname [file normalize [info script]]]]
set PROG ""
set ZIG ""
set CC ""
set TCL ""
foreach {opt val} $argv {
    switch -- $opt {
        -run { set PROG [file normalize $val] }
        -zig { set ZIG $val }
        -cc { set CC $val }
        -tcl { set TCL $val }
        default { puts "usage: ref-coverage.tcl ?-run PROGRAM? ?-zig ZIG? ?-cc CC? ?-tcl PROGRAM?"; exit 2 }
    }
}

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

# The text of the key KEY of BODY, or "".
proc field {body key} {
    foreach c [commands $body] {
        if {[lindex $c 0] eq $key} { return [lindex $c 1] }
    }
    return ""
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
set public {}
foreach h {tile57.h tile57_diag.h} {
    foreach {- n} [regexp -all -inline {\m(tile57_[a-z0-9_]+)\(} [slurp [file join $ROOT include $h]]] {
        dict set fns $n 1
        if {$h eq "tile57.h"} { dict set public $n 1 }
    }
}
set fns [lsort [dict keys $fns]]

# The words of the message "bad op ...: must be A, B, or C" of a Tcl proc or
# of a function of the binding.
proc ops {text} {
    if {![regexp {bad op [^:]*: must be ([^"]+)"} [string map {\\\" '} $text] -> list]} { return {} }
    split [regsub -all {,? or |, } $list ,] ,
}

# The commands of the Tcl binding. The command of a chart gives each word that
# it does not know to the binding, so its words are in two places: in the
# switch of the proc, and in the message of cmdChart.
set inner {
    tile57::portray tile57::stats {$chart settings} {$chart portray} {$chart portrayal}
    {$chart at} {$chart display} {$chart id}
}
# The page of `tile57 version` has the Tcl command too: both names give the
# same address of a page.
lappend inner tile57::version
set tcl {}
set src [slurp [file join $ROOT bindings tcl src tile57.tcl]]
foreach body [lrange [split [string map [list "\nproc tile57::" \x01] $src] \x01] 1 end] {
    regexp {^\w+} $body name
    if {![string is lower [string index $name 0]]} { continue }
    # A proc that makes a command has the switch of that command.
    set at [string first "\n    proc \$cmd " $body]
    if {$at >= 0} {
        foreach line [split [string range $body $at end] \n] {
            if {[regexp {^ {12}([a-z]+(?: - [a-z]+)*) \{} $line -> words]} {
                foreach w [split [string map {{ - } ,} $words] ,] { if {$w ne "default"} { lappend tcl "\$$name $w" } }
            }
        }
        set body [string range $body 0 $at]
    }
    set words [ops $body]
    if {[llength $words]} {
        foreach w $words { lappend tcl "tile57::$name $w" }
    } else {
        lappend tcl tile57::$name
    }
}
set zig [slurp [file join $ROOT bindings tcl src binding.zig]]
set at [string first "\nfn cmdChart" $zig]
foreach w [ops [string range $zig $at [string first "\n}\n" $zig $at]]] {
    if {$w ni {open openbytes}} { lappend tcl "\$chart $w" }
}
set tcl [lsort -unique [lmap c $tcl { expr {$c in $inner || [lindex $c 0] in $inner ? [continue] : $c} }]]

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

# The functions of tile57.h that have no Zig form, by design: a Zig call
# gives an error union in place of a status, and a Zig host uses the GPU
# types directly, so it needs no check of their layout.
set noZig {tile57_status_str tile57_abi_gpu_layout}

set faults 0
foreach n [concat $cli $fns $tcl] {
    if {![dict exists $entries $n]} {
        puts "no entry: $n"
        incr faults
    }
}
foreach n [dict keys $entries] {
    if {$n ni $cli && $n ni $fns && $n ni $tcl} {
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
    foreach c [commands $body] {
        if {[lindex $c 0] in {option argument} && [field [lindex $c 2] summary] eq ""} {
            puts "$n: no `summary` of [lindex $c 1]"
            incr faults
        }
    }
}
# Each option that a Tcl command takes stands in the synopsis of its entry, or
# has an `option` there. The lists are the calls of tile57::Options.
foreach {- cmd opts} [regexp -all -inline {\[tile57::Options "([^"]+)"\s*\\?\s*\{([^\}]*)\}} $src] {
    set op [lindex $cmd end]
    set names [switch -- $op {
        {$form} { list {$chart png} {$chart ppm} {$compose png} {$compose ppm} }
        query { list {$chart query} {$compose query} }
        default { list $cmd }
    }]
    foreach n $names {
        if {![dict exists $entries $n]} { continue }
        set body [commands [dict get $entries $n]]
        set said [lmap c $body { expr {[lindex $c 0] in {synopsis option} ? [lindex $c 1] : [continue]} }]
        foreach o $opts {
            if {![regexp -- "$o\\M" $said]} {
                puts "$n: no option $o"
                incr faults
            }
        }
    }
}
# Each entry of a C function has a Zig form: the key zig, with a key
# none, or with a synopsis and an example.
dict for {n body} $entries {
    if {$n ni $fns} { continue }
    set zig [lsearch -inline -index 0 [commands $body] zig]
    if {$zig eq ""} {
        puts "$n: no `zig`"
        incr faults
        continue
    }
    set keys [lmap c [commands [lindex $zig 1]] { lindex $c 0 }]
    if {"none" ni $keys && ("synopsis" ni $keys || "code" ni $keys)} {
        puts "$n: a `zig` with no `none`, and no `synopsis` or `code`"
        incr faults
    }
    # The Zig API is the primary API: each function of tile57.h wraps a
    # public Zig function. Only the functions in $noZig have no Zig form.
    if {"none" in $keys} {
        if {[string trim [field [lindex $zig 1] none]] eq ""} {
            puts "$n: a `none` with no reason"
            incr faults
        }
        if {[dict exists $public $n] && $n ni $noZig} {
            puts "$n: a function of tile57.h with no Zig form"
            incr faults
        }
    }
}
set total [expr {[llength $cli] + [llength $fns] + [llength $tcl]}]
if {$faults} {
    puts "$faults faults: see docs/reference/README.md"
    exit 1
}
puts "ok: $total entries: [llength $cli] commands, [llength $fns] functions, and [llength $tcl] Tcl commands"

# The Zig form of an entry: the body of its key zig, or "".
proc zigOf {body} {
    lindex [lsearch -inline -index 0 [commands $body] zig] 1
}

# Runs CMD in the folder DIR. Gives the exit code and the output.
proc runIn {dir args} {
    set code [catch {exec {*}$args 2>@1} out opts]
    return [list $code $out]
}

if {$ZIG ne ""} {
    # One test file: a struct for the example of each entry, with each of
    # its declarations analyzed, and a test that prints the error set of
    # each Zig function of the key function, sorted.
    set z "// Made by tools/ref-coverage.tcl from docs/reference/c-*.tcl.\n"
    append z "const std = @import(\"std\");\nconst tile57 = @import(\"tile57\");\n"
    append z "const gpa = std.heap.c_allocator;\nvar io: std.Io = undefined;\n\n"
    append z {fn errs(comptime name: []const u8, comptime f: anytype) void {
    const R = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
    var names: [64][]const u8 = undefined;
    var n: usize = 0;
    switch (@typeInfo(R)) {
        .error_union => |eu| {
            const set = @typeInfo(eu.error_set).error_set.error_names orelse {
                std.debug.print("ERRSET {s}: anyerror\n", .{name});
                return;
            };
            inline for (set) |e| {
                names[n] = e;
                n += 1;
            }
        },
        else => {},
    }
    std.mem.sort([]const u8, names[0..n], {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lt);
    std.debug.print("ERRSET {s}:", .{name});
    for (names[0..n]) |e| std.debug.print(" {s}", .{e});
    std.debug.print("\n", .{});
}
}
    set tests ""
    set k 0
    set want {}
    dict for {n body} $entries {
        set zig [zigOf $body]
        if {$zig eq "" || [field $zig none] ne ""} { continue }
        append z "\n// $n\nconst ex$k = struct {\n[dedent [field $zig code]]\n};\n"
        append tests "    std.testing.refAllDecls(ex$k);\n"
        foreach fn [field $zig function] { append tests "    errs(\"$fn\", $fn);\n" }
        foreach c [commands $zig] {
            if {[lindex $c 0] eq "errors"} { dict set want [lindex $c 1] [lsort [lindex $c 2]] }
        }
        incr k
    }
    append z "\ntest \"reference\" {\n$tests}\n"
    file mkdir [file join $ROOT zig-out ref-zig]
    set zf [file join $ROOT zig-out ref-zig examples.zig]
    set f [open $zf w]; puts -nonewline $f $z; close $f
    cd $ROOT
    lassign [runIn $ROOT {*}$ZIG build ref-zig -Dref-zig=$zf --summary none] code out
    if {$code} {
        puts "the Zig examples do not compile:\n$out"
        exit 1
    }
    set got {}
    foreach line [split $out \n] {
        if {[regexp {^ERRSET ([^:]+):(.*)$} $line -> fn set]} { dict set got $fn [lsort [string trim $set]] }
    }
    if {![dict size $got] && [dict size $want]} {
        puts "the test of the Zig forms printed no error set:\n$out"
        exit 1
    }
    set zf 0
    dict for {fn set} $got {
        if {![dict exists $want $fn]} {
            puts "no `errors $fn {$set}` in its entry"
            incr zf
        } elseif {[dict get $want $fn] ne $set} {
            puts "$fn: the entry gives the errors {[dict get $want $fn]}, the code {$set}"
            incr zf
        }
    }
    if {$zf} { puts "$zf faults of the Zig forms"; exit 1 }
    puts "ok: $k Zig examples compile, and [dict size $got] error sets agree"
}

if {$CC ne ""} {
    # Each C example is the body of main(), with the headers of C that the
    # examples use and include/tile57.h.
    set dir [file join $ROOT zig-out ref-c]
    file delete -force $dir
    file mkdir $dir
    set k 0
    set cf 0
    dict for {n body} $entries {
        if {$n ni $fns} { continue }
        foreach c [commands $body] {
            if {[lindex $c 0] ne "code" || [lindex $c 1] ne "c"} { continue }
            set src [file join $dir ex$k.c]
            set f [open $src w]
            puts $f "#include <stdbool.h>\n#include <stdint.h>\n#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n#include \"tile57.h\"\n\nint main(void) {\n[join [lmap l [split [dedent [lindex $c 2]] \n] { string cat "    " $l }] \n]\n    return 0;\n}"
            close $f
            lassign [runIn $dir $CC -std=c11 -Wall -Werror -Wno-unused-variable -I [file join $ROOT include] $src [file join $ROOT zig-out lib libtile57.a] -lm -lpthread -o [file join $dir ex$k]] code out
            if {$code} {
                puts "$n: the C example does not compile:\n$out"
                incr cf
            }
            incr k
        }
    }
    if {$cf} { puts "$cf C examples fail"; exit 1 }
    puts "ok: $k C examples compile and link"
}

# True when each line of WANT is in the text GOT, in order. A line `...`
# matches any text. Else the variable LINE has the line that is not there.
proc agrees {want got line} {
    upvar 1 $line l
    set at 0
    foreach l [split [dedent $want] \n] {
        set l [string trim $l]
        if {$l eq "" || $l eq "..."} { continue }
        set i [string first $l $got $at]
        if {$i < 0} { return 0 }
        set at [expr {$i + [string length $l]}]
    }
    return 1
}

if {$TCL ne ""} {
    # One script runs them all, each in a proc of its own, in a folder with a
    # copy of the sample chart. A line with a mark comes before the output of
    # each, and the message of an error is a part of the output.
    set dir [file join $ROOT zig-out ref-tcl]
    file delete -force $dir
    file mkdir $dir
    file copy [file join $ROOT bindings go testdata US5MD1MC.000] [file join $dir US5MD1MC.000]
    set script "cd [list $dir]\n"
    set runs {}
    dict for {n body} $entries {
        if {$n ni $tcl} { continue }
        foreach c [commands $body] {
            if {[lindex $c 0] ni {example error}} { continue }
            append script "puts \"@@ [llength $runs]\"\n"
            append script "if {\[catch {apply {{} {\n[dedent [lindex $c 1]]\n}}} m\]} { puts \"ERROR \$m\" }\n"
            lappend runs [list $n {*}$c]
        }
    }
    set sf [file join $dir examples.tcl]
    set f [open $sf w]; puts -nonewline $f $script; close $f
    lassign [runIn $ROOT {*}$TCL $sf] code out
    if {$code} { puts "the Tcl examples do not run:\n$out"; exit 1 }
    set tf 0
    set k 0
    foreach run $runs {
        lassign $run n kind text want
        set from [string first "@@ $k\n" $out]
        incr k
        set to [string first "@@ $k\n" $out]
        set got [string range $out $from [expr {$to < 0 ? "end" : $to - 1}]]
        set failed [string match "*\nERROR *" $got]
        if {$from < 0 || $failed != ($kind eq "error") || ![agrees $want $got line]} {
            puts "$n: this $kind has not the result of its entry:\n[dedent $text]\n$got"
            incr tf
        }
    }
    if {$tf} { puts "$tf Tcl examples fail"; exit 1 }
    puts "ok: $k Tcl examples and errors"
}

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
            if {![agrees [lindex $c 2] $out line]} {
                puts "$name: the output of `$cmd` has no line `$line`:\n$out"
                incr faults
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
