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
#   that is not the checked tree do not land;
# - a branch of text runs only the checks of text, a branch on main (or
#   on an older main that did not change its files) the compile check,
#   and the others a full run; -only picks the branches of one way;
# - the three groups of a full run land a branch only together, on the
#   same base.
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

# 4. The ways to main (land::pathOf): text, fast, and full.
proc rowsOf {name} {lmap r [dict get [readFile $::h/[string map {/ -} $name].land] rows] {lindex $r 0}}
proc pathOf {name} {dict get [readFile $::h/[string map {/ -} $name].land] path}
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
set h [file join $tmp h6]
branch land/d-text [list docs/a.md "# a\n" docs/dev/b.txt "b\n"]
lassign [land -watch -once -handoff $h] rc out
check "text: the way" [pathOf land/d-text] text
check "text: its checks, with no compile" [rowsOf land/d-text] {fmt repo changes pictures check-pages}
lassign [land -publish $h] rc out
check "text: it lands" [list [onMain docs/a.md] [string match "*as text, with its own checks*" $out]] {1 0}
# A branch on main: the compile check only.
set h [file join $tmp h7]
branch land/e-fast [list src/e.zig "// e\n"]
lassign [land -watch -once -handoff $h] rc out
check "fast: the way" [pathOf land/e-fast] fast
check "fast: its checks" [rowsOf land/e-fast] {fmt repo changes build}
lassign [land -publish $h] rc out
check "fast: it lands" [onMain src/e.zig] 1
# An old base: fast when main did not change its files, full when it did.
g checkout -q -B old origin/main
wfile $wc/src/long.zig [string repeat "// line\n" 10]
g add -A
g commit -q -m "A long file"
g push -q origin old:main
set oldBase [g rev-parse HEAD]
proc branchOn {base name files} {
    g checkout -q -B work $base
    foreach {p t} $files {wfile $::wc/$p $t}
    g add -A
    g commit -q -m "Change $name"
    g push -q -f origin work:refs/heads/$name
    g fetch -q origin
}
g checkout -q -B up origin/main
wfile $wc/src/long.zig "// first\n[string repeat "// line\n" 9]"
g add -A
g commit -q -m "Change long on main"
g push -q origin up:main
g fetch -q origin
branchOn $oldBase land/f-other [list src/f.zig "// f\n"]
set h [file join $tmp h8]
lassign [land -watch -once -handoff $h] rc out
check "old base, other files: fast" [pathOf land/f-other] fast
lassign [land -publish $h] rc out
check "old base, other files: it lands" [onMain src/f.zig] 1
branchOn $oldBase land/g-same [list src/long.zig "[string repeat "// line\n" 9]// last\n"]
set h [file join $tmp h9]
lassign [land -watch -once -handoff $h -only fast] rc out
check "old base, same file: -only fast skips it" [glob -nocomplain -directory $h *.land] {}
lassign [land -watch -once -handoff $h -only full] rc out
check "old base, same file: full" [pathOf land/g-same] full
check "full: the checks of its area" [rowsOf land/g-same] {fmt repo changes test wasm go}
g push -q origin --delete land/g-same
# A deep file never gets the fast path, and -only full skips a fast one.
branch land/h-deep [list build.zig "// build\n"]
set h [file join $tmp h10]
lassign [land -watch -once -handoff $h -only fast] rc out
check "deep: -only fast skips it" [glob -nocomplain -directory $h *.land] {}
g push -q origin --delete land/h-deep
branch land/i-fast [list src/i.zig "// i\n"]
set h [file join $tmp h11]
lassign [land -watch -once -handoff $h -only full] rc out
check "fast: -only full skips it" [glob -nocomplain -directory $h *.land] {}
lassign [land -watch -once -handoff $h -only fast] rc out
check "fast: -only fast picks it" [pathOf land/i-fast] fast
lassign [land -watch -once -handoff $h -only other] rc out
check "-only: a bad word" $rc 1

# 5. The groups of a full run (-group), side by side.
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
proc groups {h which} {foreach gr $which {land -watch -once -handoff $h -only full -group $gr}}
set h [file join $tmp h12]
branch land/j-deep [list build.zig "// build 2\n"]
groups $h {main symbology}
check "groups: one file for each group" [lmap f [lsort [glob -directory $h *.land]] {file tail $f}] {land-j-deep.main.land land-j-deep.symbology.land}
check "groups: the checks of a group" [lmap r [dict get [readFile $h/land-j-deep.symbology.land] rows] {lindex $r 0}] {symbology-unit symbology symbology-web}
lassign [land -publish $h] rc out
check "groups: two of three wait" [list [onMain build.zig] [string match "*waits for the other groups*" $out]] {0 1}
groups $h {cross}
lassign [land -publish $h] rc out
check "groups: three of three land" [onMain build.zig] 1
check "groups: the states of each check" [llength [split [string trim [readFile $state/states-[g rev-parse origin/main].tsv]] \n]] 13
# A failed group fails the land, and the branch goes into the file failed.
set tip [branch land/k-deep [list build.zig "// build 3\n" src/k.zig "// k\n"]]
set h [file join $tmp h13]
wfile $state/states-[g rev-parse origin/main].tsv "cross ok\n"
set env(TILE57_LAND_FAKE_FAIL) cross
groups $h {main symbology cross}
unset env(TILE57_LAND_FAKE_FAIL)
lassign [land -publish $h] rc out
check "groups: a failed group" [list [onMain src/k.zig] [string match "*the checks failed (cross)*" $out]] {0 1}
check "groups: in the file failed" [expr {$tip in [split [readFile $state/failed] \n]}] 1
g push -q origin --delete land/k-deep
# Results of other bases do not land together.
set tip [branch land/l-deep [list build.zig "// build 4\n" src/l.zig "// l\n"]]
set h [file join $tmp h14]
groups $h {main symbology cross}
set r [readFile $h/land-l-deep.cross.land]
dict set r base [string repeat 2 40]
wfile $h/land-l-deep.cross.land $r
lassign [land -publish $h] rc out
check "groups: other bases" [list [onMain src/l.zig] [string match "*other commits or bases*" $out]] {0 1}
# A fast branch is no work of a group, and a group needs -handoff.
branch land/m-fast [list src/m.zig "// m\n"]
set h [file join $tmp h15]
groups $h {main}
check "groups: a fast branch" [glob -nocomplain -directory $h *m-fast*] {}
lassign [land -watch -once -group main] rc out
check "groups: -group needs -handoff" $rc 1

if {!$fails} {file delete -force $tmp}
puts [expr {$fails ? "land-workflow: $fails failed" : "land-workflow: all passed"}]
exit [expr {$fails > 0}]
