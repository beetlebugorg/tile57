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
# - the branches that wait land as one stack; a stack that fails splits
#   down to its branches, and a conflict puts its branch out;
# - in a freeze (the branch land-freeze) only land/fix-* lands.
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

# 2. A good branch: the check job pushes no commit; the publish job lands
# it. A second branch comes after the check.
set goodTip [branch land/b-good [list src/c.zig "// c\n"]]
set h [file join $tmp h2]
lassign [land -watch -once -handoff $h] rc out
after 1100
set nextTip [branch land/c-next [list src/d.zig "// d\n"]]
check "check job: no push" [onMain src/c.zig] 0
check "check job: one result" [lmap f [lsort [glob -directory $h *.land]] {file tail $f}] {land-b-good.land}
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
# The commit of the author comes to main as it is, by a merge.
check "publish: the commit stays as its author made it" [lindex [g log -1 --format=%P origin/main] 1] $goodTip
check "publish: the merge names the branch" [string match "Merge b-good: *" [g log -1 --format=%s origin/main]] 1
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

# 5. A stack: the branches that wait land as one.
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
set h [file join $tmp h16]
set t1 [branch land/n-one [list src/n.zig "// n\n"]]
after 1100
set t2 [branch land/o-two [list src/o.zig "// o\n"]]
after 1100
set t3 [branch land/p-three [list docs/p.md "# p\n"]]
lassign [land -watch -once -handoff $h] rc out
set r [readFile $h/land-n-one.land]
check "stack: one result" [lmap f [lsort [glob -directory $h *.land]] {file tail $f}] {land-n-one.land}
check "stack: its branches in order" [dict get $r stack] [list [list land/n-one $t1] [list land/o-two $t2] [list land/p-three $t3]]
check "stack: its way" [dict get $r path] fast
# A stack with a branch of another tip, or of another form, does not land.
set bad $r
dict set bad stack [list [list land/n-one $t1] [list land/../main $t2]]
wfile $h/land-n-one.land $bad
lassign [land -publish $h] rc out
check "stack: a forged name" [list [onMain src/n.zig] [string match "*not a result*" $out]] {0 1}
wfile $h/land-n-one.land $r
lassign [land -publish $h] rc out
check "stack: the three land" [list [onMain src/n.zig] [onMain src/o.zig] [onMain docs/p.md]] {1 1 1}
check "stack: no branch stays" [heads] {}
# A stack that fails splits down to its branches, and each is recorded.
set u1 [branch land/q-one [list src/q.zig "// q\n"]]
after 1100
set u2 [branch land/r-two [list src/r.zig "// r\n"]]
wfile $state/states-[g rev-parse origin/main].tsv "fmt ok\n"
set env(TILE57_LAND_FAKE_FAIL) fmt
set h [file join $tmp h17]
lassign [land -watch -once -handoff $h] rc out
unset env(TILE57_LAND_FAKE_FAIL)
check "split: the halves" [string match "*the stack failed: split it*" $out] 1
check "split: a result for each branch" [lmap f [lsort [glob -directory $h *.land]] {file tail $f}] {land-q-one.land land-r-two.land}
lassign [land -publish $h] rc out
set failedNow [split [readFile $state/failed] \n]
check "split: each in the file failed" [list [expr {$u1 in $failedNow}] [expr {$u2 in $failedNow}]] {1 1}
g push -q origin --delete land/q-one land/r-two
# A conflict inside the stack puts its branch out; the others land.
set v1 [branch land/s-one [list src/s.zig "// s1\n"]]
after 1100
set v2 [branch land/t-two [list src/s.zig "// s2\n"]]
after 1100
set v3 [branch land/u-three [list src/u.zig "// u\n"]]
set h [file join $tmp h18]
lassign [land -watch -once -handoff $h] rc out
check "conflict: the stack without it" [dict get [readFile $h/land-s-one.land] stack] [list [list land/s-one $v1] [list land/u-three $v3]]
lassign [land -publish $h] rc out
check "conflict: the others land" [list [onMain src/s.zig] [onMain src/u.zig] [heads]] {1 1 t-two}
set h [file join $tmp h19]
lassign [land -watch -once -handoff $h] rc out
check "conflict: alone, the branch fails" [dict get [readFile $h/land-t-two.land] result] conflict

# 6. A freeze: the branch land-freeze of origin. Only land/fix-* lands,
# and a result of the check job that comes in the freeze waits.
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
set w1 [branch land/v-feature [list src/v.zig "// v\n"]]
set h [file join $tmp h20]
lassign [land -watch -once -handoff $h] rc out
g push -q origin origin/main:refs/heads/land-freeze
lassign [land -publish $h] rc out
check "freeze: a result waits" [list [onMain src/v.zig] [string match "*main is frozen*it waits*" $out]] {0 1}
after 1100
set w2 [branch land/fix-main [list src/w.zig "// w\n"]]
set h [file join $tmp h21]
lassign [land -watch -once -handoff $h] rc out
check "freeze: only the repair" [lmap f [lsort [glob -directory $h *.land]] {file tail $f}] {land-fix-main.land}
check "freeze: the line" [string match "*main is frozen at*only land/fix-* lands*" $out] 1
lassign [land -publish $h] rc out
check "freeze: the repair lands" [list [onMain src/w.zig] [onMain src/v.zig]] {1 0}
g push -q origin --delete land-freeze
set h [file join $tmp h22]
lassign [land -watch -once -handoff $h] rc out
lassign [land -publish $h] rc out
check "freeze: after it, the others land" [onMain src/v.zig] 1

# 9. A commit with no valid signature does not land, and the reason names it.
set odd [branch land/u-unsigned [list src/unsigned.zig "// u\n"]]
set h [file join $tmp h30]
lassign [land -watch -once -handoff $h] rc out
set env(TILE57_LAND_FAKE_UNSIGNED) [list [g log -1 --format=%s $odd]]
lassign [land -publish $h] rc out
unset env(TILE57_LAND_FAKE_UNSIGNED)
check "unsigned: main stays" [onMain src/unsigned.zig] 0
check "unsigned: the reason" [string match "*no valid signature: [string range $odd 0 9] (unsigned)*" $out] 1
check "unsigned: the branch stays, and does not run again" [list [expr {"u-unsigned" in [heads]}] [expr {$odd in [split [readFile $state/failed] \n]}]] {1 1}
g push -q origin --delete land/u-unsigned

# 10. A branch with a merge of main in it lands: so its author solves a conflict.
g checkout -q -B work origin/main
g commit -q --allow-empty -m "Main went on"
set old [g rev-parse origin/main~1]
set tip [branch land/m-merged [list src/merged.zig "// m\n"]]
g checkout -q -B side $old
wfile $wc/src/side.zig "// n\n"
g add -A
g commit -q -m "Work on n"
g merge -q --no-ff -m "Merge main into the branch" origin/main
g push -q origin side:refs/heads/land/n-with-main
g push -q origin --delete land/m-merged
g checkout -q main
set h [file join $tmp h31]
lassign [land -watch -once -handoff $h] rc out
lassign [land -publish $h] rc out
check "a branch with a merge of main lands" [onMain src/side.zig] 1

# 11. While a full run is in flight (TILE57_LAND_FULL=1) the fast lane hands
# off only text. A code branch waits and goes to the next full run with the
# full checks; a text branch lands all the same.
proc deferredNames {} {expr {[file exists $::state/deferred] ? [lmap n [split [readFile $::state/deferred] \n] {if {$n eq ""} continue; set n}] : {}}}
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
file delete -force $state/deferred
# A fast code branch, a full run in flight: the publish defers it.
branch land/p-code [list src/p.zig "// p\n"]
set h [file join $tmp h40]
lassign [land -watch -once -handoff $h] rc out
check "hold: a code branch on the fast lane" [pathOf land/p-code] fast
set env(TILE57_LAND_FULL) 1
lassign [land -publish $h] rc out
check "hold: a full run in flight defers the fast code land" [onMain src/p.zig] 0
check "hold: the branch stays" [expr {"p-code" in [heads]}] 1
check "hold: it is written as deferred" [deferredNames] land/p-code
# The watch gives a deferred branch to a full run, not the fast one.
set h [file join $tmp h41]
lassign [land -watch -once -handoff $h -only fast] rc out
check "hold: -only fast skips a deferred branch" [glob -nocomplain -directory $h *.land] {}
lassign [land -watch -once -handoff $h -only full] rc out
check "hold: -only full takes a deferred branch, with full checks" [list [pathOf land/p-code] [rowsOf land/p-code]] {full {fmt repo changes test wasm go}}
# The full run lands it even while a full run is in flight: its result is
# full, so the publish does not defer it a second time.
lassign [land -publish $h] rc out
check "hold: the full run lands the deferred branch" [onMain src/p.zig] 1
# A landed branch leaves the deferred list.
set h [file join $tmp h42]
lassign [land -watch -once -handoff $h -only full] rc out
check "hold: a landed branch leaves the deferred list" [deferredNames] {}
# Text lands even while a full run is in flight.
branch land/q-text [list docs/q.md "# q\n"]
set h [file join $tmp h43]
lassign [land -watch -once -handoff $h] rc out
lassign [land -publish $h] rc out
check "hold: text lands while a full run is in flight" [onMain docs/q.md] 1
# With no full run in flight, the same kind of code branch lands fast.
unset env(TILE57_LAND_FULL)
branch land/r-code [list src/r.zig "// r\n"]
set h [file join $tmp h44]
lassign [land -watch -once -handoff $h] rc out
lassign [land -publish $h] rc out
check "hold: with no full run, a code branch lands by the fast lane" [list [onMain src/r.zig] [pathOf land/r-code]] {1 fast}

# 12. A text move of main does not throw a full result away: the publish
# queues a re-check, the check job re-runs the text checks on the new tree
# and hands a passed full result, and the publish lands it.
proc reqNames {} {lsort [lmap f [glob -nocomplain -directory $::state/recheck *.req] {file tail $f}]}
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
file delete -force $state/deferred $state/recheck
branch land/s-full [list build.zig "// s\n"]
set h [file join $tmp h50]
lassign [land -watch -once -handoff $h] rc out
check "text: a full result" [pathOf land/s-full] full
g checkout -q -B mv origin/main
wfile $wc/docs/moved.md "# moved\n"
g add -A; g commit -q -m "A doc on main"; g push -q origin mv:main; g fetch -q origin
lassign [land -publish $h] rc out
check "text: a text move does not land yet" [onMain build.zig] 0
check "text: a text move does not fail the branch" [expr {"s-full" in [heads]}] 1
check "text: a re-check is queued" [reqNames] land-s-full.req
set h [file join $tmp h51]
lassign [land -watch -once -handoff $h -only fast] rc out
check "text: the re-check hands a full result" [list [pathOf land/s-full] [onMain build.zig]] {full 0}
lassign [land -publish $h] rc out
check "text: after the re-check it lands" [onMain build.zig] 1
check "text: the request is gone once it lands" [reqNames] {}

# 13. The hole Chase found: code that lands between the publish and the
# re-check must stop the hand-over, because no full check saw the two.
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
file delete -force $state/recheck
branch land/w-full [list build.zig "// w\n" src/w-full.zig "// w\n"]
set h [file join $tmp h52]
lassign [land -watch -once -handoff $h] rc out
g checkout -q -B mv2 origin/main
wfile $wc/docs/doc2.md "# two\n"
g add -A; g commit -q -m "A doc on main"; g push -q origin mv2:main; g fetch -q origin
lassign [land -publish $h] rc out
check "race: a re-check is queued" [reqNames] land-w-full.req
# A stack of CODE lands on main between the publish and the re-check.
g checkout -q -B code origin/main
wfile $wc/src/between.zig "// between\n"
g add -A; g commit -q -m "Code between"; g push -q origin code:main; g fetch -q origin
set h [file join $tmp h53]
lassign [land -watch -once -handoff $h -only fast] rc out
check "race: the stack is not handed over" [glob -nocomplain -directory $h *.land] {}
check "race: the request is dropped" [reqNames] {}
check "race: the stack did not land" [onMain src/w-full.zig] 0

# 14. A red text re-check only begins again: it never fails the branch.
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
file delete -force $state/recheck $state/failed
branch land/x-full [list build.zig "// x\n"]
set h [file join $tmp h54]
lassign [land -watch -once -handoff $h] rc out
g checkout -q -B mv3 origin/main
wfile $wc/docs/doc3.md "# three\n"
g add -A; g commit -q -m "A doc on main"; g push -q origin mv3:main; g fetch -q origin
lassign [land -publish $h] rc out
set h [file join $tmp h55]
set env(TILE57_LAND_FAKE_FAIL) fmt=fail
lassign [land -watch -once -handoff $h -only fast] rc out
unset env(TILE57_LAND_FAKE_FAIL)
check "red: no result is handed over" [glob -nocomplain -directory $h *.land] {}
check "red: nothing is written to failed" [expr {![file exists $state/failed] || [string trim [readFile $state/failed]] eq ""}] 1
check "red: the branch stays" [expr {"x-full" in [heads]}] 1
check "red: the request waits, to begin again" [reqNames] land-x-full.req

# 15. A code move at the publish queues no re-check, and does not land.
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
file delete -force $state/recheck
branch land/t-full [list build.zig "// t\n" src/t-full.zig "// t\n"]
set h [file join $tmp h56]
lassign [land -watch -once -handoff $h] rc out
g checkout -q -B mv4 origin/main
wfile $wc/src/zzz.zig "// zzz\n"
g add -A; g commit -q -m "Code on main"; g push -q origin mv4:main; g fetch -q origin
lassign [land -publish $h] rc out
check "code: a code move queues no re-check" [reqNames] {}
check "code: a code move does not land" [onMain src/t-full.zig] 0

# 16. A text check that only the moved files select, red on the new main,
# must not be lost. The full run of a code stack has no pictures; a file in
# tools/conformance/ moves on main and selects pictures; pictures is red on
# the new main. The re-check must begin again, not hand a red result over.
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
file delete -force $state/recheck $state/failed $state/deferred
branch land/n-full [list src/n-full.zig "// n\n"]
set cd [open $state/deferred w]; puts $cd land/n-full; close $cd
set h [file join $tmp h60]
lassign [land -watch -once -handoff $h -only full] rc out
check "lost: the full run has no pictures" [expr {"pictures" ni [rowsOf land/n-full]}] 1
g checkout -q -B mv6 origin/main
wfile $wc/tools/conformance/x.txt "x\n"
g add -A; g commit -q -m "A conformance list on main"; g push -q origin mv6:main; g fetch -q origin
lassign [land -publish $h] rc out
check "lost: a re-check is queued" [reqNames] land-n-full.req
set h [file join $tmp h61]
set env(TILE57_LAND_FAKE_FAIL) pictures=fail
lassign [land -watch -once -handoff $h -only fast] rc out
unset env(TILE57_LAND_FAKE_FAIL)
check "lost: a red new check is not handed over" [glob -nocomplain -directory $h *.land] {}
check "lost: so it does not land" [onMain src/n-full.zig] 0

# 17. The publish drops a re-check request whose branch has landed or gone
# (the check job saves no state, so its own deletes need not stick).
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
file delete -force $state/recheck
file mkdir $state/recheck
set rq [open $state/recheck/land-ghost.req w]
puts $rq [dict create stack {{land/ghost deadbeefdeadbeef}} base x tree y rows {} tries 3]
close $rq
set h [file join $tmp h62]; file mkdir $h
lassign [land -publish $h] rc out
check "gone: the publish drops a request whose branch is gone" [reqNames] {}

# Zig second try (#135 follow-up): a crash of the Zig compiler in a
# compile check runs it one more time; the same crash in a run of tests
# does not. The count file holds one x for each run of the faked check.
proc zigRan {ck} {
    set f [file join $::tmp zig-$ck.count]
    expr {[file exists $f] ? [string length [string trim [readFile $f]]] : 0}
}
proc zigDieLand {ck path} {
    # The state of the check on main is cached, so onMain does not run the
    # faked check again and the count stays the runs on the branch.
    wfile $::state/states-[g rev-parse origin/main].tsv "$ck fail\n"
    set ::env(TILE57_ZIGDIE_LOG) [file join $::tmp zig-$ck.count]
    catch {file delete $::env(TILE57_ZIGDIE_LOG)}
    set ::env(TILE57_LAND_FAKE_FAIL) $ck=zigdie
    land -watch -once -handoff [file join $::tmp h-z-$ck] -only $path
    unset ::env(TILE57_LAND_FAKE_FAIL) ::env(TILE57_ZIGDIE_LOG)
}
# build is the compile of the fast path: a crash runs it again.
branch land/z-build [list src/z-build.zig "// z-build\n"]
zigDieLand build fast
check "zig: a crash in the compile build runs it again" [zigRan build] 2
# A long file on main, so a branch that edits its end is a full run with
# no conflict on the rebase. The full run has wasm (a compile) and test (a
# run of tests): wasm runs again after a crash, test does not.
set zlines ""; for {set i 0} {$i < 30} {incr i} {append zlines "// l$i\n"}
g checkout -q -B zpre origin/main
wfile $wc/src/zfull.zig $zlines
g add -A; g commit -q -m "Add zfull on main"; g push -q origin zpre:main; g fetch -q origin
set zbase [g rev-parse origin/main]
g checkout -q -B zup $zbase
regsub "// l0\n" $zlines "// TOP\n" ztop
wfile $wc/src/zfull.zig $ztop
g add -A; g commit -q -m "Change the top of zfull on main"; g push -q origin zup:main; g fetch -q origin
foreach {ck runs what} {wasm 2 {the compile wasm runs it again} test 1 {a test run does not retry}} {
    branchOn $zbase land/z-$ck [list src/zfull.zig "$zlines// END of $ck\n"]
    zigDieLand $ck full
    check "zig: a crash in $what" [zigRan $ck] $runs
}

if {!$fails} {file delete -force $tmp}
puts [expr {$fails ? "land-workflow: $fails failed" : "land-workflow: all passed"}]
exit [expr {$fails > 0}]
