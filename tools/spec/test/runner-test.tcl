# The test of the runner program itself. It runs tile57-spec as a child
# process, from a temp folder outside the repository, and checks the exit
# status, the output, and the JSON report.
#
#   tclsh tools/spec/test/runner-test.tcl RUNNER SUITE
#
# RUNNER is the path of the tile57-spec program. SUITE is the folder of the
# spec suite. The test prints one line for each check, and exits with 1
# when a check fails.

lassign $argv runner suite
if {$runner eq "" || $suite eq ""} {
    puts stderr "use: runner-test.tcl RUNNER SUITE"
    exit 2
}
set runner [file normalize $runner]
set suite [file normalize $suite]
set here [file normalize [file dirname [info script]]]
set root [file normalize [file join $here .. .. ..]]
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] tile57-spec-test-[pid]]
file mkdir $tmp
set failed 0

# Run ARGS: run the runner in the folder DIR with the arguments ARGS. The
# result is {STATUS STDOUT STDERR}.
proc Run {dir args} {
    global runner tmp
    set err [file join $tmp stderr.txt]
    set status 0
    set old [pwd]
    cd $dir
    if {[catch {exec $runner {*}$args 2>$err} out opt]} {
        set ec [dict get $opt -errorcode]
        if {[lindex $ec 0] eq "CHILDSTATUS"} {
            set status [lindex $ec 2]
        } else {
            cd $old
            error $out
        }
    }
    cd $old
    set f [open $err]
    set e [read $f]
    close $f
    list $status $out $e
}

# Check NAME COND MESSAGE: one check.
proc Check {name cond {message ""}} {
    global failed
    if {[uplevel 1 [list expr $cond]]} {
        puts "pass  $name"
    } else {
        puts "FAIL  $name  $message"
        set failed 1
    }
}

# Statuses JSON: the status of each result of a JSON report, in order.
proc Statuses {json} {
    set out {}
    foreach {- s} [regexp -all -inline {"status": "([a-z]+)"} $json] { lappend out $s }
    return $out
}

# Count LIST VALUE: the number of VALUE in LIST.
proc Count {list value} {
    llength [lsearch -all -exact $list $value]
}

# The working folder does not change the result.
lassign [Run $root --json --suite $suite] rc_root out_root
lassign [Run $tmp --json --suite $suite] rc_tmp out_tmp
set s_root [Statuses $out_root]
set s_tmp [Statuses $out_tmp]
Check "the suite runs from the repository root" {$rc_root == 0 && [Count $s_root pass] > 0} "exit $rc_root, $s_root"
Check "the suite runs from another folder with the same results" {$rc_tmp == 0 && $s_tmp eq $s_root} "exit $rc_tmp, $s_tmp"
puts "  [Count $s_tmp pass] pass, [Count $s_tmp skip] skip, [Count $s_tmp na] n/a"

# Write PATH TEXT: write a file.
proc Write {path text} {
    file mkdir [file dirname $path]
    set f [open $path w]
    puts -nonewline $f $text
    close $f
}

# Lines TEXT: the lines of TEXT that are not empty.
proc Lines {text} {
    lsearch -all -inline -not -exact [split [string trim $text] \n] ""
}

# With no suite: a FILE is an error, and no FILE is one line and exit 0.
set nosuite [file join $tmp nosuite]
file mkdir $nosuite
set env(TILE57_SPEC_SUITE) ""
lassign [Run $nosuite] rc out err
Check "no suite and no FILE: one line, exit 0" {$rc == 0 && [llength [Lines $err]] == 1} "exit $rc: $err"
lassign [Run $nosuite [file join $here exec-cases.tcl]] rc out err
Check "a FILE with no suite: one line, exit 2" {$rc == 2 && [llength [Lines $err]] == 1} "exit $rc: $err"

# A run with files and no case: "no case ran", exit 2.
Write [file join $tmp empty.tcl] "# no case\n"
lassign [Run $tmp --suite $suite [file join $tmp empty.tcl]] rc out err
Check "a run with no case: no case ran, exit 2" {$rc == 2 && [string match "*no case ran*" $err] && [llength [Lines $err]] == 1} "exit $rc: $err"

# A case file that does not load: one line, exit 2.
Write [file join $tmp broken.tcl] "spec TEST x \"A case\" -nosuch 1 { }\n"
lassign [Run $tmp --suite $suite [file join $tmp broken.tcl]] rc out err
Check "a case file with an error: one line, exit 2" {$rc == 2 && [llength [Lines $err]] == 1 && [string match "*broken.tcl does not load*" $err]} "exit $rc: $err"
lassign [Run $tmp --suite $suite [file join $tmp missing.tcl]] rc out err
Check "a case file that is not there: one line, exit 2" {$rc == 2 && [llength [Lines $err]] == 1} "exit $rc: $err"

# A prelude file that does not load: one line, exit 2.
set bad [file join $tmp badsuite]
Write [file join $bad lib spec.tcl] "proc spec \{\n"
Write [file join $bad a.tcl] "# a case file\n"
lassign [Run $tmp --suite $bad] rc out err
Check "a prelude file with an error: one line, exit 2" {$rc == 2 && [llength [Lines $err]] == 1 && [string match "*spec.tcl does not load*" $err]} "exit $rc: $err"
file delete [file join $bad lib spec.tcl]
lassign [Run $tmp --suite $bad] rc out err
Check "a prelude file that is not there: one line, exit 2" {$rc == 2 && [llength [Lines $err]] == 1} "exit $rc: $err"

# The exec adapter: the fake adapter program, and a mode that breaks the
# contract.
proc Exec {mode args} {
    global here suite root tmp
    set cmd "tclsh [file join $here fake-adapter.tcl] $mode"
    Run $tmp --json --adapter "exec:$cmd" --build [file join $here fake-build.sh] \
        --suite $suite --cells [file join $root bindings go testdata] {*}$args
}

# Messages JSON: the message of each result of a JSON report, in order.
proc Messages {json} {
    set out {}
    foreach {- m} [regexp -all -inline {"message": "([^"]*)"} $json] { lappend out $m }
    return $out
}

set cases [file join $here exec-cases.tcl]
lassign [Exec "" $cases] rc out err
set s [Statuses $out]
Check "the fake adapter: 4 pass, 1 n/a" {$rc == 0 && [Count $s pass] == 4 && [Count $s na] == 1} "exit $rc, $s: $err"

lassign [Exec contract2 $cases] rc out err
set m [lsort -unique [Messages $out]]
Check "contract 2 fails each case" {$rc == 1 && [Count [Statuses $out] fail] == 5 && $m eq [list "the adapter has contract 2: the suite needs contract 1"]} "exit $rc, $m"

# The first case of exec-cases.tcl asks display; the rest of the file
# fails with the stop.
set t0 [clock milliseconds]
lassign [Exec mute --timeout 1 $cases] rc out err
set ms [expr {[clock milliseconds] - $t0}]
set s [Statuses $out]
set m [Messages $out]
Check "no response fails the case after the time limit" {$rc == 1 && [lindex $s 0] eq "fail" && [lindex $m 0] eq "the adapter program gave no response in 1 s" && $ms < 10000} "exit $rc, $s, $m, $ms ms"
Check "after no response, each later case fails" {[Count $s fail] == 5 && [lsort -unique [lrange $m 1 end]] eq [list "the adapter program stopped"]} "$s, $m"

lassign [Exec exit $cases] rc out err
set s [Statuses $out]
set m [Messages $out]
Check "a program that exits fails the case" {$rc == 1 && [lindex $s 0] eq "fail" && [lindex $m 0] eq "the adapter program stopped"} "exit $rc, $s, $m"
Check "after the exit, each later case fails" {[Count $s fail] == 5 && [lsort -unique [lrange $m 1 end]] eq [list "the adapter program stopped"]} "$s, $m"

lassign [Exec exit $cases $cases] rc out err
set s [Statuses $out]
Check "the next file starts the program again" {[lrange $s 5 end] eq [lrange $s 0 4]} "$s"

# The metadata of a case in the JSON report: the first result of the
# suite run from the temp folder. The cell is a file of the suite or the
# name of a chart that a case writes.
set first [string range $out_tmp [string first "\"results\"" $out_tmp] [string first "\n    \}" $out_tmp]]
set keys {}
foreach {- k} [regexp -all -inline {\n      "([a-z]+)":} $first] { lappend keys $k }
set want {id area level source cell at scale mariner ms unchecked}
set missing {}
foreach k $want { if {$k ni $keys} { lappend missing $k } }
Check "a JSON result has the metadata of its case" {[llength $missing] == 0} "missing: $missing in $first"
Check "a JSON result names its cell and its scale" {[regexp {"cell": "[^"]+"} $first] && [regexp {"scale": [0-9]} $first]} $first

file delete -force $tmp
exit $failed
