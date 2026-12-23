# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Tests of the two jobs of the workflow Land (tools/land.tcl -handoff and
# -publish), with the fake checks of TILE57_LAND_FAKE, on a bare origin in
# a temp folder:
#
# - the check job pushes nothing, and stops at the first branch that
#   passes;
# - the publish job pushes that branch, writes the states of the new
#   main, and deletes the branch;
# - a failed check goes into the file failed, and its branch stays;
# - a check that was stopped or did not start stops the land, on the
#   branch and on main, and leaves no state of main;
# - a forged result, a result of an older tip, a held tip, and a tree
#   that is not the checked tree do not land.
#
#   tclsh tools/test/land-workflow.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : [info exists env(TEMP)] ? $env(TEMP) : "/tmp"}] land-wf-[pid]]
file delete -force $tmp
file mkdir $tmp
set fails 0
proc check {name got want} {
    if {$got ne $want} {puts "FAIL $name: got {$got}, want {$want}"; incr ::fails} else {puts "ok   $name"}
}
proc readFile {path} {set f [open $path]; set t [read $f]; close $f; return $t}
proc wfile {path text} {file mkdir [file dirname $path]; set f [open $path w]; puts -nonewline $f $text; close $f}
proc g {args} {exec git -C $::wc {*}$args 2>@1}

set origin [file join $tmp origin.git]
set wc [file join $tmp wc]
exec git init -q --bare -b main $origin
exec git clone -q $origin $wc 2>@1
g config user.name Test
g config user.email test@example.org
file mkdir $wc/tools
file copy [file join $top tools land.tcl] $wc/tools/land.tcl
wfile $wc/src/a.zig "// a\n"
g add -A
g commit -q -m Start
g push -q origin main

proc branch {name files} {
    g checkout -q -B work origin/main
    foreach {p t} $files {wfile $::wc/$p $t}
    g add -A
    g commit -q -m "Change $name"
    g push -q -f origin work:refs/heads/$name
    g fetch -q origin
    g rev-parse origin/$name
}
proc land {args} {
    set rc [catch {exec tclsh $::wc/tools/land.tcl {*}$args 2>@1} out]
    list $rc $out
}
proc heads {} {lsort [lmap l [split [g ls-remote --heads origin land/*] \n] {string range [lindex $l 1] 16 end}]}
proc onMain {path} {g fetch -q origin; expr {![catch {g cat-file -e origin/main:$path}]}}

set env(TILE57_LAND_FAKE) 0
set env(DEV_WORKTREES) $tmp
set state [file join $wc .git tile57-land]

# 1. A failed check: the publish job records it, and the branch stays.
# fmt passed on main, so its failure on the branch fails the land.
set env(TILE57_LAND_FAKE_FAIL) fmt=fail
set badTip [branch land/a-bad [list src/b.zig "// b\n"]]
file mkdir $state
wfile $state/states-[g rev-parse origin/main].tsv "fmt ok\n"
set h [file join $tmp h1]
lassign [land -watch -once -handoff $h] rc out
unset env(TILE57_LAND_FAKE_FAIL)
check "failed: the result" [dict get [readFile $h/land-a-bad.land] result] failed
lassign [land -publish $h] rc out
check "failed: exit code" $rc 0
check "failed: in the file failed" [string trim [readFile $state/failed]] $badTip
check "failed: the branch stays" [heads] {a-bad}
check "failed: main stays" [onMain src/b.zig] 0

# 1b. A check that ends with a signal or does not start is no failure of the
# code. The states of main say that it fails there, and the land still stops.
foreach {kind reason} {stop "stopped by the signal TERM" nostart "did not start"} {
    set tip [branch land/a-$kind [list src/$kind.zig "// $kind\n"]]
    set base [g rev-parse origin/main]
    wfile $state/states-$base.tsv "fmt fail\n"
    set env(TILE57_LAND_FAKE_FAIL) fmt=$kind
    set h [file join $tmp h-$kind]
    lassign [land -watch -once -handoff $h] rc out
    unset env(TILE57_LAND_FAKE_FAIL)
    set r [readFile $h/land-a-$kind.land]
    check "$kind: the result" [dict get $r result] infra
    check "$kind: the row of fmt" [lrange [lsearch -inline -index 0 [dict get $r rows] fmt] 0 1] {fmt infra}
    check "$kind: the reason" [string match "*$reason*" $out] 1
    check "$kind: a clear line" [string match "*fmt did not run to the end*the land stops*" $out] 1
    check "$kind: no fails on main too" [string match "*fails on main too*" $out] 0
    lassign [land -publish $h] rc out
    check "$kind: main stays" [onMain src/$kind.zig] 0
    check "$kind: in the file failed" [expr {$tip in [split [readFile $state/failed] \n]}] 1
    g push -q origin --delete land/a-$kind
    g fetch -q --prune origin
}

# 2. Two good branches: the check job pushes nothing and stops at the
# first; the publish job lands it.
set goodTip [branch land/b-good [list src/c.zig "// c\n"]]
after 1100
set nextTip [branch land/c-next [list src/d.zig "// d\n"]]
set h [file join $tmp h2]
lassign [land -watch -once -handoff $h] rc out
check "check job: no push" [onMain src/c.zig] 0
check "check job: stops at the first good branch" [lmap f [lsort [glob -directory $h *.land]] {file tail $f}] {land-b-good.land}
file copy $h/land-b-good.land $tmp/saved.land
# A forged result and a result with another tree do not land.
wfile $h/junk.land "name ../main commit [string repeat 0 40]"
set forged [readFile $h/land-b-good.land]
dict set forged tree [string repeat 1 40]
dict set forged name land/c-next
dict set forged commit $nextTip
wfile $h/land-c-next.land $forged
# Keys of the file never become variables of the publish job.
set evil [readFile $tmp/saved.land]
set pwned [file join $tmp pwned]
dict set evil ::env(GIT_CONFIG_COUNT) 1
dict set evil ::env(GIT_CONFIG_KEY_0) core.fsmonitor
dict set evil ::env(GIT_CONFIG_VALUE_0) "touch '$pwned'; false"
dict set evil state [file join $tmp elsewhere]
dict set evil name land/c-next
dict set evil commit $nextTip
wfile $h/land-c-next2.land $evil
lassign [land -publish $h] rc out
check "publish: exit code" $rc 0
check "publish: a key ::env(X) runs no command" [file exists $pwned] 0
check "publish: a key state writes nowhere else" [file exists [file join $tmp elsewhere]] 0
check "publish: the good branch lands" [onMain src/c.zig] 1
check "publish: another tree does not land" [onMain src/d.zig] 0
check "publish: the branches that stay" [heads] {a-bad c-next}
check "publish: the states of the new main" [file exists $state/states-[g rev-parse origin/main].tsv] 1
check "publish: a forged result is no result" [string match "*junk.land: not a result*" $out] 1

# 3. A result of an older tip, and a held tip.
set h [file join $tmp h3]
lassign [land -watch -once -handoff $h] rc out
set r [readFile $h/land-c-next.land]
branch land/c-next [list src/d.zig "// d2\n"]
lassign [land -publish $h] rc out
check "new tip: no land" [list [onMain src/d.zig] [string match "*a new tip since the check*" $out]] {0 1}
set h [file join $tmp h4]
lassign [land -watch -once -handoff $h] rc out
set tip [g rev-parse origin/land/c-next]
g checkout -q -B hold origin/main
wfile $wc/tools/land-hold.txt "$tip land/c-next\n"
g add -A
g commit -q -m Hold
g push -q origin hold:main
lassign [land -publish $h] rc out
check "held: no land" [list [onMain src/d.zig] [string match "*held*" $out]] {0 1}
lassign [land -watch -once -handoff [file join $tmp h5]] rc out
check "held: the check job skips it" [glob -nocomplain -directory [file join $tmp h5] *.land] {}

if {!$fails} {file delete -force $tmp}
puts [expr {$fails ? "land-workflow: $fails failed" : "land-workflow: all passed"}]
exit [expr {$fails > 0}]
