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

file delete -force $tmp
exit $failed
