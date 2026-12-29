# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Tests of the two jobs of the workflow Land (tools/land.tcl -handoff and
# -publish), with the fake checks of TILE57_LAND_FAKE, on a bare origin in
# a temp folder:
#
# - the check job pushes nothing, and stops at the first branch that
#   passes;
# - the publish job fast-forwards main to that branch, with no commit of
#   the lander, writes the states of the new main, and deletes the branch;
# - a failed check goes into the file failed, and its branch stays and
#   waits for its author (-waiting);
# - a check that was stopped or did not start stops the land, on the
#   branch and on main, and leaves no state of main;
# - a forged result, a result of an older tip, a held tip, and a tree
#   that is not the checked tree do not land;
# - a branch of text runs only the checks of text, a branch on main (or
#   on an older main that did not change its files) the compile check,
#   and the others a full run; -only picks the branches of one way;
# - the branches that wait land one at a time, in order; a branch behind
#   the newest main does not land, and its author brings it onto main;
# - in a freeze (the branch land-freeze) only land/fix-* lands;
# - -first names the one branch of a pass, and -take holds a part to it.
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
    g fetch -q origin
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
# The authors bring their commits onto the newest main: a clean rebase of each
# pending branch, as the fast-forward lander asks for. A branch that conflicts
# on the rebase stays behind. Gives 1 when a rebase moved a branch.
proc rebasePending {} {
    g fetch -q origin
    set did 0
    foreach b [heads] {
        g checkout -q -B reb origin/land/$b
        if {[catch {exec git -C $::wc -c rerere.enabled=false rebase origin/main 2>@1}]} {
            catch {exec git -C $::wc rebase --abort 2>@1}
            continue
        }
        if {[g rev-parse reb] ne [g rev-parse origin/land/$b]} {
            g push -q -f origin reb:refs/heads/land/$b
            set did 1
        }
    }
    g checkout -q main
    return $did
}
# Lands one branch for each pass (check job, then publish job). A test that
# expects several branches to land runs drain: land one, let the authors
# rebase the rest onto the new main, and go again until nothing lands.
proc drain {h} {
    for {set i 0} {$i < 20} {incr i} {
        set before [heads]
        file delete -force $h; file mkdir $h
        land -watch -once -handoff $h
        land -publish $h
        if {[heads] eq $before && ![rebasePending]} return
    }
}

# The checks are fakes, and the lander asks this Zig only for its version.
# On Windows a script runs by its extension: a .bat.
if {$tcl_platform(platform) eq "windows"} {
    set zigs [list [file join $tmp zig.bat] [file join $tmp broken-zig.bat]]
    wfile [lindex $zigs 0] "@echo 0.17.1\r\n"
    wfile [lindex $zigs 1] "@echo cannot load the library\r\n@exit /b 1\r\n"
} else {
    set zigs [list [file join $tmp zig] [file join $tmp broken-zig]]
    wfile [lindex $zigs 0] "#!/bin/sh\necho 0.17.1\n"
    wfile [lindex $zigs 1] "#!/bin/sh\necho 'cannot load the library'\nexit 1\n"
    foreach f $zigs {file attributes $f -permissions 0755}
}
set env(ZIG) [lindex $zigs 0]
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
# The failed branch waits for its author: -waiting names it with the
# reason, and exits with 1, so the last job of the workflow goes red.
lassign [land -waiting] rc out
check "failed: -waiting names it" [list $rc [string match "land/a-bad [string range $badTip 0 9]: the checks failed (fmt)*" $out]] {1 1}

# 1b. A check that ends with a signal or does not start is no failure of the
# code. The states of main say that it fails there, and the land still stops.
# With a Zig that does not work, each check fails in the same way on main.
foreach {kind reason} {stop "stopped by the signal TERM" nostart "did not start" zig "gives no version (cannot load the library)"} {
    set tip [branch land/a-$kind [list src/$kind.zig "// $kind\n"]]
    set base [g rev-parse origin/main]
    wfile $state/states-$base.tsv "fmt fail\n"
    set env(TILE57_LAND_FAKE_FAIL) fmt=[expr {$kind eq "zig" ? "fail" : $kind}]
    if {$kind eq "zig"} {set env(ZIG) [lindex $zigs 1]}
    set h [file join $tmp h-$kind]
    lassign [land -watch -once -handoff $h] rc out
    set env(ZIG) [lindex $zigs 0]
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

# 1c. main is red. A check that fails there too does not stop a land, but the build
# and the tests do. A forged result does not get around that. The branch that makes
# them pass lands.
foreach {name red result} {both fmt passed build build failed forged build failed repair {} passed} {
    branch land/a-$name [list src/$name.zig "// $name\n"]
    set base [g rev-parse origin/main]
    wfile $state/states-$base.tsv "fmt fail\nbuild fail\n"
    set env(TILE57_LAND_FAKE_FAIL) $red
    set h [file join $tmp h-$name]
    lassign [land -watch -once -handoff $h] rc out
    unset env(TILE57_LAND_FAKE_FAIL)
    set f $h/land-a-$name.land
    check "main red, $name: the result" [dict get [readFile $f] result] $result
    if {$name eq "forged"} {wfile $f "[dict replace [readFile $f] result passed tree [g rev-parse origin/land/a-forged^{tree}]]\n"}
    lassign [land -publish $h] rc out
    check "main red, $name: main" [onMain src/$name.zig] [expr {$result eq "passed"}]
    if {$name eq "build"} {
        check "main red: what helps" [string match "*the checks failed (build). build fails on main too: only a branch that makes it pass can land*" $out] 1
    }
    catch {g push -q origin --delete land/a-$name}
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
# The lander makes no commit: main is the tip of the author, with no merge.
check "publish: main is the tip of the author" [g rev-parse origin/main] $goodTip
check "publish: no merge commit on main" [catch {g rev-parse origin/main^2}] 1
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
# A branch on main: the compile and the test steps of the areas it
# changes. An engine change (src/) runs test and the symbology tests,
# since the view draws what the engine makes (#136).
set h [file join $tmp h7]
branch land/e-fast [list src/e.zig "// e\n"]
lassign [land -watch -once -handoff $h] rc out
check "fast: the way" [pathOf land/e-fast] fast
check "fast: its checks" [rowsOf land/e-fast] {fmt repo changes build test-1 test-2 test-3 symbology-unit symbology}
lassign [land -publish $h] rc out
check "fast: it lands" [onMain src/e.zig] 1
# A fast branch that changes symbology runs its test steps too, so a
# change that compiles but breaks a test does not land unseen (#136).
set h [file join $tmp h7b]
branch land/f-sym [list tools/symbology/draw.zig "// sym\n"]
lassign [land -watch -once -handoff $h] rc out
check "fast symbology: the way" [pathOf land/f-sym] fast
check "fast symbology: it runs the test steps" [rowsOf land/f-sym] {fmt repo changes build symbology-unit symbology}
lassign [land -publish $h] rc out
check "fast symbology: it lands" [onMain tools/symbology/draw.zig] 1
# A test step that fails on the fast path keeps the branch off main.
set h [file join $tmp h7c]
branch land/f-badsym [list tools/symbology/bad.zig "// bad\n"]
set env(TILE57_LAND_FAKE_FAIL) symbology
lassign [land -watch -once -handoff $h] rc out
unset env(TILE57_LAND_FAKE_FAIL)
lassign [land -publish $h] rc out
check "fast symbology: a failed test keeps it off main" [onMain tools/symbology/bad.zig] 0
g push -q origin --delete land/f-badsym
# A docs page with a changelog file is text now, not every area: a
# changelog file is quiet, so it selects no area and the always check
# changes covers it (#136 follow-up).
set h [file join $tmp h7d]
branch land/d-chg [list docs/c.md "# c\n" changes/x.md "x\n"]
lassign [land -watch -once -handoff $h] rc out
check "docs with a changelog file: the way is text" [pathOf land/d-chg] text
check "docs with a changelog file: text checks" [rowsOf land/d-chg] {fmt repo changes pictures check-pages}
lassign [land -publish $h] rc out
check "docs with a changelog file: it lands" [onMain docs/c.md] 1
# A fast branch that changes the js bindings runs the js smoke, a quick
# node call, so a break is caught without the full wasm build.
set h [file join $tmp h7e]
branch land/j-fast [list bindings/js/x.mjs "// j\n"]
lassign [land -watch -once -handoff $h] rc out
check "fast js: the way" [pathOf land/j-fast] fast
check "fast js: it runs the js smoke" [rowsOf land/j-fast] {fmt repo changes build js}
lassign [land -publish $h] rc out
check "fast js: it lands" [onMain bindings/js/x.mjs] 1
# A deep file (build.zig) selects every area, so it takes the full path,
# even on the newest main (a branch on main is fast otherwise, and the
# fast path runs the compile and the test steps of its areas). -only fast
# skips it, -only full takes it.
branch land/g-deep [list build.zig "// build\n"]
set h [file join $tmp h9]
lassign [land -watch -once -handoff $h -only fast] rc out
check "deep: -only fast skips it" [glob -nocomplain -directory $h *.land] {}
lassign [land -watch -once -handoff $h -only full] rc out
check "deep: the full path" [pathOf land/g-deep] full
check "deep: the full run has the area checks, more than the fast path" [expr {"test-1" in [rowsOf land/g-deep] && "test-2" in [rowsOf land/g-deep] && "test-3" in [rowsOf land/g-deep] && [llength [rowsOf land/g-deep]] > 4}] 1
g push -q origin --delete land/g-deep
g fetch -q --prune origin
branch land/i-fast [list src/i.zig "// i\n"]
set h [file join $tmp h11]
lassign [land -watch -once -handoff $h -only full] rc out
check "fast: -only full skips it" [glob -nocomplain -directory $h *.land] {}
lassign [land -watch -once -handoff $h -only fast] rc out
check "fast: -only fast picks it" [pathOf land/i-fast] fast
lassign [land -watch -once -handoff $h -only other] rc out
check "-only: a bad word" $rc 1

# 5. The branches that wait land one at a time, in the order of their
# pushes: a pass lands the first, and the authors bring the rest onto the
# new main.
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
set h [file join $tmp h16]
set t1 [branch land/n-one [list src/n.zig "// n\n"]]
after 1100
set t2 [branch land/o-two [list src/o.zig "// o\n"]]
after 1100
set t3 [branch land/p-three [list docs/p.md "# p\n"]]
lassign [land -watch -once -handoff $h] rc out
check "one at a time: one result for the pass" [lmap f [lsort [glob -directory $h *.land]] {file tail $f}] {land-n-one.land}
set r [readFile $h/land-n-one.land]
check "one at a time: the first branch, no stack" [list [dict get $r name] [dict exists $r stack]] {land/n-one 0}
# A forged result does not land.
set bad $r
dict set bad name land/../main
wfile $h/land-n-one.land $bad
lassign [land -publish $h] rc out
check "one at a time: a forged name is no result" [list [onMain src/n.zig] [string match "*not a result*" $out]] {0 1}
wfile $h/land-n-one.land $r
lassign [land -publish $h] rc out
check "one at a time: the first lands as a fast-forward" [list [onMain src/n.zig] [g rev-parse origin/main] [catch {g rev-parse origin/main^2}]] [list 1 $t1 1]
check "one at a time: the rest wait behind the new main" [list [onMain src/o.zig] [heads]] {0 {o-two p-three}}
# The authors bring them onto the new main: each lands, still with no merge.
drain $h
check "one at a time: all land, each a fast-forward" [list [onMain src/o.zig] [onMain docs/p.md] [heads] [catch {g rev-parse origin/main^2}]] {1 1 {} 1}
# Two branches that add the same file: one lands, the other cannot come
# onto main and stays.
set v1 [branch land/s-one [list src/same.zig "// one\n"]]
after 1100
set v2 [branch land/t-two [list src/same.zig "// two\n"]]
set h [file join $tmp h18]
lassign [land -watch -once -handoff $h] rc out
lassign [land -publish $h] rc out
check "same file: the first lands" [onMain src/same.zig] 1
check "same file: the second cannot rebase onto main, and stays" [expr {![rebasePending] && "t-two" in [heads]}] 1
check "same file: so it does not take the first's change" [string trim [g show origin/main:src/same.zig]] {// one}
g push -q origin --delete land/t-two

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
# The repair moved main, so the feature is behind now: its author brings it
# onto main, and it lands once the freeze is gone.
set h [file join $tmp h22]
drain $h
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

# A merge of REF into the branch with its list of commits.
proc listedMerge {title ref} {
    set list [g log --reverse --no-merges "--format=- %h %s (%an)" HEAD..$ref]
    g merge -q --no-ff -m "$title\n\n$list" $ref
}

# 10. A branch with a merge of main in it lands: so its author solves a conflict.
g checkout -q -B work origin/main
g commit -q --allow-empty -m "Main went on"
set old [g rev-parse origin/main~1]
set tip [branch land/m-merged [list src/merged.zig "// m\n"]]
g checkout -q -B side $old
wfile $wc/src/side.zig "// n\n"
g add -A
g commit -q -m "Work on n"
listedMerge "Merge main into the branch" origin/main
g push -q origin side:refs/heads/land/n-with-main
g push -q origin --delete land/m-merged
g checkout -q main
set h [file join $tmp h31]
lassign [land -watch -once -handoff $h] rc out
lassign [land -publish $h] rc out
check "a branch with a merge of main lands" [onMain src/side.zig] 1

# A branch that conflicts with main fails once, and the next pass takes the
# branch behind it. When the publish job dropped its result, each pass took
# this branch again, and no other one landed.
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
branch same-file [list src/a.zig "// main\n"]
set tip [branch land/c-conflict [list src/a.zig "// branch\n"]]
g push -q origin origin/same-file:refs/heads/main
g push -q origin --delete same-file
after 1100
branch land/d-behind-it [list src/d.zig "// d\n"]
set h [file join $tmp h32]
foreach pass {1 2} {
    file delete -force $h
    land -watch -once -handoff $h
    lassign [land -publish $h] rc out
    if {$pass == 1} {check "a conflict: the reason" [string match "*land/c-conflict failed: the branch does not merge with main*" $out] 1}
}
check "a conflict: in the file failed" [expr {$tip in [split [readFile $state/failed] \n]}] 1
check "a conflict: the branch behind it lands" [list [onMain src/d.zig] [heads]] {1 c-conflict}

# 11. The publish drops a re-check request whose branch has landed or gone
# (the check job saves no state, so its own deletes need not stick). The
# re-check path is inert in the one-at-a-time lander, but the publish
# still cleans its folder.
proc reqNames {} {lsort [lmap f [glob -nocomplain -directory $::state/recheck *.req] {file tail $f}]}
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

# 12. Check jobs side by side (-part): each job runs the checks of its part
# and writes its own file. The publish job lands only when each part passed
# for the same tip, main, and tree.
proc parts {h args} {
    file delete -force $h; file mkdir $h
    foreach p {main test-1 test-2 test-3 symbology symbology-web} {
        if {[dict exists $args $p]} {set ::env(TILE57_LAND_FAKE_FAIL) [dict get $args $p]}
        lassign [land -watch -once -handoff $h -part $p] rc out
        catch {unset ::env(TILE57_LAND_FAKE_FAIL)}
        if {$rc} {puts $out}
    }
}
proc rowsOf {file} {lmap r [dict get [readFile $file] rows] {lindex $r 0}}
proc failedTips {} {expr {[file exists $::state/failed] ? [split [string trim [readFile $::state/failed]] \n] : {}}}
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
check "-part: a wrong name" [lindex [land -watch -once -handoff $tmp/hx -part nosuch] 0] 1
check "-part: it needs -handoff" [lindex [land -watch -once -part test-1] 0] 1
set tip [branch land/p-one [list src/p1.zig "// p1\n"]]
set h [file join $tmp h70]
parts $h
check "parts: a file of each part" [lmap f [lsort [glob -directory $h *.land]] {file tail $f}] {land-p-one.main.land land-p-one.symbology-web.land land-p-one.symbology.land land-p-one.test-1.land land-p-one.test-2.land land-p-one.test-3.land}
check "parts: the checks of main" [rowsOf $h/land-p-one.main.land] {fmt repo changes build symbology-unit}
check "parts: the checks of test-1 to test-3" [lmap k {1 2 3} {rowsOf $h/land-p-one.test-$k.land}] {test-1 test-2 test-3}
check "parts: the checks of symbology" [rowsOf $h/land-p-one.symbology.land] {symbology}
# One part is missing: nothing lands, and nothing is recorded.
foreach miss {main test-1 test-2 test-3 symbology symbology-web} {
    set h2 [file join $tmp h71-$miss]; file delete -force $h2; file mkdir $h2
    foreach f [glob -directory $h *.land] {if {![string match *.$miss.land $f]} {file copy $f $h2}}
    lassign [land -publish $h2] rc out
    check "parts: no $miss, nothing lands" [onMain src/p1.zig] 0
    check "parts: no $miss, the line" [string match "*no result of the part $miss*" $out] 1
    check "parts: no $miss, not in the file failed" [expr {$tip in [failedTips]}] 0
}
# A part with another tree, and two results of one part.
set h2 [file join $tmp h72]; file delete -force $h2; file copy $h $h2
set odd [readFile $h2/land-p-one.test-2.land]
dict set odd tree [string repeat 1 40]
wfile $h2/land-p-one.test-2.land $odd
lassign [land -publish $h2] rc out
check "parts: another tree, nothing lands" [list [onMain src/p1.zig] [string match "*different trees*" $out]] {0 1}
set h2 [file join $tmp h73]; file delete -force $h2; file copy $h $h2
file copy $h2/land-p-one.test-1.land $h2/again.land
lassign [land -publish $h2] rc out
check "parts: two results of one part, nothing lands" [list [onMain src/p1.zig] [string match "*two results of one part*" $out]] {0 1}
# All parts together land.
lassign [land -publish $h] rc out
check "parts: all parts land" [onMain src/p1.zig] 1
check "parts: the branch is gone" [heads] {}
check "parts: the states of the new main" [lsort [lmap l [split [string trim [readFile $state/states-$tip.tsv]] \n] {lindex $l 0}]] \
    {build changes fmt repo symbology symbology-unit test-1 test-2 test-3}
# One part fails: the branch fails, also when the other parts are missing.
set tip [branch land/p-two [list src/p2.zig "// p2\n"]]
wfile $state/states-[g rev-parse origin/main].tsv "test-2 ok\n"
set h [file join $tmp h74]
parts $h test-2 test-2=fail
check "parts: the failed part" [dict get [readFile $h/land-p-two.test-2.land] result] failed
check "parts: the other parts passed" [lmap p {main test-1 test-3 symbology symbology-web} {dict get [readFile $h/land-p-two.$p.land] result}] {passed passed passed passed passed}
set h2 [file join $tmp h75]; file delete -force $h2; file mkdir $h2
file copy $h/land-p-two.test-2.land $h2
lassign [land -publish $h2] rc out
check "parts: one failed part fails the branch" [list [onMain src/p2.zig] [expr {$tip in [failedTips]}]] {0 1}
g push -q origin --delete land/p-two
g fetch -q --prune origin
# A branch of text: the parts test and symbology have no check, and pass.
set tip [branch land/p-text [list docs/p.md "p\n"]]
set h [file join $tmp h76]
parts $h
check "parts: text, no check in test-1" [rowsOf $h/land-p-text.test-1.land] {}
check "parts: text, the result of test-1" [dict get [readFile $h/land-p-text.test-1.land] result] passed
lassign [land -publish $h] rc out
check "parts: text lands" [onMain docs/p.md] 1

# 13. A chain: a branch on a branch on a branch, and all three wait. Only
# the top runs the checks, and its land brings all three to main.
proc onto {name below files} {
    g fetch -q origin
    g checkout -q -B work origin/$below
    foreach {p t} $files {wfile $::wc/$p $t}
    g add -A
    g commit -q -m "Change $name"
    g push -q -f origin work:refs/heads/$name
    g fetch -q origin
    g rev-parse origin/$name
}
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
set t1 [branch land/q-one [list src/q1.zig "// q1\n"]]
after 1100
set t2 [onto land/q-two land/q-one [list src/q2.zig "// q2\n"]]
after 1100
set t3 [onto land/q-three land/q-two [list src/q3.zig "// q3\n"]]
after 1100
set alone [branch land/q-alone [list src/q4.zig "// q4\n"]]
# An old branch whose tip main has already: the land does not delete it.
g fetch -q origin
g push -q origin origin/main:refs/heads/land/q-old
set h [file join $tmp h80]; file delete -force $h
lassign [land -watch -once -handoff $h] rc out
check "chain: only the top runs the checks" [lmap f [lsort [glob -directory $h *.land]] {file tail $f}] {land-q-three.land}
check "chain: the line" [string match "*land/q-one is in land/q-*only*" $out] 1
lassign [land -publish $h] rc out
check "chain: all three are on main" [list [onMain src/q1.zig] [onMain src/q2.zig] [onMain src/q3.zig]] {1 1 1}
check "chain: main is the top" [g rev-parse origin/main] $t3
check "chain: the three branches are gone, the others stay" [heads] {q-alone q-old}
check "chain: the line of the old branch" [string match "*land/q-old stays: main had its tip*" $out] 1
g push -q origin --delete land/q-alone
catch {g push -q origin --delete land/q-old}
g fetch -q --prune origin
# The top fails: its tip goes into the file failed, and the pass after it
# takes the one below, which lands with the one below it.
set t1 [branch land/r-one [list src/r1.zig "// r1\n"]]
after 1100
set t2 [onto land/r-two land/r-one [list src/r2.zig "// r2\n"]]
after 1100
set t3 [onto land/r-three land/r-two [list src/r3.zig "// r3\n"]]
wfile $state/states-[g rev-parse origin/main].tsv "fmt ok\n"
set env(TILE57_LAND_FAKE_FAIL) fmt=fail
set h [file join $tmp h81]; file delete -force $h
land -watch -once -handoff $h
unset env(TILE57_LAND_FAKE_FAIL)
check "chain: a red top is the only result" [lmap f [lsort [glob -directory $h *.land]] {file tail $f}] {land-r-three.land}
land -publish $h
check "chain: the red top is in the file failed, and nothing landed" [list [expr {$t3 in [failedTips]}] [onMain src/r1.zig]] {1 0}
set h [file join $tmp h82]; file delete -force $h
land -watch -once -handoff $h
check "chain: the pass after it takes the one below" [lmap f [lsort [glob -directory $h *.land]] {file tail $f}] {land-r-two.land}
land -publish $h
check "chain: the two below land, the red top stays" [list [onMain src/r1.zig] [onMain src/r2.zig] [onMain src/r3.zig] [heads]] {1 1 0 r-three}

# 10. One branch for all parts: -first names the branch that a pass
# chooses first, with its tip, and -take holds a part to that branch.
foreach b [heads] {g push -q origin --delete land/$b}
g fetch -q --prune origin
set x1 [branch land/x-first [list src/x1.zig "// x1\n"]]
after 1100
set x2 [branch land/y-second [list src/x2.zig "// x2\n"]]
lassign [land -watch -once -first] rc out
check "first: the branch that a pass chooses first, with its tip" [list $rc [lsearch -all -inline [split $out \n] first:*]] [list 0 [list "first: land/x-first@$x1"]]
set h [file join $tmp h90]; file delete -force $h
lassign [land -watch -once -handoff $h -take land/y-second@$x2] rc out
check "take: only that branch" [lmap f [lsort [glob -nocomplain -directory $h *.land]] {file tail $f}] {land-y-second.land}
set h [file join $tmp h91]; file delete -force $h
lassign [land -watch -once -handoff $h -take land/x-first@[string repeat 0 40]] rc out
check "take: another tip, no check" [list [glob -nocomplain -directory $h *.land] [string match "*land/x-first at 0000000000 waits no longer here: no check*" $out]] {{} 1}
set h [file join $tmp h92]; file delete -force $h
lassign [land -watch -once -handoff $h -take -] rc out
check "take -: no branch" [list [glob -nocomplain -directory $h *.land] [string match "*no branch in this pass*" $out]] {{} 1}
g push -q origin origin/main:refs/heads/land-freeze
lassign [land -watch -once -first] rc out
check "first: in a freeze, no feature" [lsearch -all -inline [split $out \n] first:*] {}
g push -q origin --delete land-freeze
lassign [land -watch -once -handoff $h -take x-first@abc] rc out
check "take: the full hash" [list $rc [lindex [split $out \n] 0]] {1 {land: -take NAME@SHA, with the full hash, or -take -}}
lassign [land -first] rc out
check "first: only with -watch" [list $rc [lindex [split $out \n] 0]] {1 {land: -first and -take go with -watch}}
foreach b [heads] {g push -q origin --delete land/$b}

# A branch whose tip main has already: an old one that nobody deleted. No
# pass takes it, -first does not name it, and it is not in failed.
g fetch -q origin
g push -q origin refs/remotes/origin/main:refs/heads/land/z-old
g push -q origin refs/remotes/origin/main~1:refs/heads/land/z-older
set h [file join $tmp h93]; file delete -force $h
lassign [land -watch -once -first] rc out
check "on main: -first names no branch" [lsearch -all -inline [split $out \n] first:*] {}
lassign [land -watch -once -handoff $h] rc out
check "on main: no pass" [glob -nocomplain -directory $h *.land] {}
check "on main: not in failed" [expr {[g rev-parse origin/main] in [failedTips] || [g rev-parse origin/main~1] in [failedTips]}] 0
lassign [land -waiting] rc out
check "on main: -waiting names none" [list $rc $out] {0 {}}
set new [branch land/z-new [list src/z.zig "// z\n"]]
lassign [land -watch -once -first] rc out
check "on main: a new branch beside them is the first" [lsearch -all -inline [split $out \n] first:*] [list "first: land/z-new@$new"]
foreach b [heads] {g push -q origin --delete land/$b}

# The lock of -publish: a branch that changes .github/, tools/land.tcl,
# or another file of the guard of the door of the hub
# does not land at GitHub, also when its checks pass. A workflow with a new
# name, and one that is only deleted, count too.
g fetch -q origin
g checkout -q -B work origin/main
wfile $wc/.github/workflows/old.yml "name: old\n"
wfile $wc/.github/workflows/two.yml "name: two\n"
g add -A
g commit -q -m "Two workflows, landed by hand"
g push -q origin work:main
proc changed {name script} {
    g fetch -q origin
    g checkout -q -B work origin/main
    eval $script
    g add -A
    g commit -q -m "Change $name"
    g push -q -f origin work:refs/heads/$name
    g fetch -q origin
    g rev-parse origin/$name
}
set i 0
foreach {label script file} {
    "a new workflow" {wfile $::wc/.github/workflows/new.yml "name: new\n"} .github/workflows/new.yml
    "a changed workflow" {wfile $::wc/.github/workflows/old.yml "name: changed\n"} .github/workflows/old.yml
    "a file of .github/actions" {wfile $::wc/.github/actions/a/action.yml "name: a\n"} .github/actions/a/action.yml
    "the lander" {wfile $::wc/tools/land.tcl "[readFile $::wc/tools/land.tcl]# more\n"} tools/land.tcl
    "a deleted workflow" {g rm -q .github/workflows/old.yml} .github/workflows/old.yml
    "a workflow with a new name" {g mv .github/workflows/two.yml .github/workflows/three.yml} .github/workflows/three.yml
    "a workflow with a letter outside of ASCII" {wfile $::wc/.github/workflows/\u00e9.yml "name: e\n"} .github/workflows/\u00e9.yml
    "a workflow with a quote in its name" {wfile $::wc/.github/workflows/a\"b.yml "name: q\n"} .github/workflows/a\"b.yml
    "a file of handoff/" {wfile $::wc/handoff/events "landed\n"} handoff/events
    "a program in zig-out/, which .gitignore names" {wfile $::wc/zig-out/bin/x "#!/bin/sh\n"; g add -f zig-out/bin/x} zig-out/bin/x
    "a file of .dev/" {wfile $::wc/.dev/lander/x "x\n"} .dev/lander/x
    "dev" {wfile $::wc/dev "#!/bin/sh\n"} dev
    "a file of tools/dev/" {wfile $::wc/tools/dev/x.tcl "# x\n"} tools/dev/x.tcl
} {
    incr i
    set before [g rev-parse origin/main]
    set tip [changed land/lock-$i $script]
    set h [file join $tmp h94-$i]; file delete -force $h
    lassign [land -watch -once -handoff $h] rc out
    check "lock, $label: the checks pass" [dict get [readFile $h/land-lock-$i.land] result] passed
    lassign [land -publish $h] rc out
    g fetch -q origin
    check "lock, $label: main stays" [g rev-parse origin/main] $before
    check "lock, $label: the reason" [string match "*it changes*`$file`*lands only by hand*" $out] 1
    check "lock, $label: in failed" [expr {$tip in [failedTips]}] 1
    if {$file eq ".github/workflows/three.yml"} {set renamed $out}
    g push -q origin --delete land/lock-$i
    g checkout -q main
}
check "lock: a new name counts both files" [string match "*`.github/workflows/two.yml`*" $renamed] 1
set tip [branch land/lock-ok [list src/ok.zig "// ok\n"]]
set h [file join $tmp h95]; file delete -force $h
lassign [land -watch -once -handoff $h] rc out
lassign [land -publish $h] rc out
check "lock: a branch of code lands" [onMain src/ok.zig] 1

# A merge lists the commits that it merges: with no list, or with a list
# that misses one, the branch does not land. With more than 50 commits the
# first 50 are enough. LISTED is the number of lines of the list.
proc trainOf {name n listed} {
    g fetch -q origin
    g checkout -q -B side-$name origin/main~1
    for {set i 1} {$i <= $n} {incr i} {
        wfile $::wc/src/$name-$i.zig "// $i\n"
        g add -A
        g commit -q -m "Change $name $i"
    }
    g checkout -q -B work origin/main
    set list [lrange [split [g log --reverse --no-merges "--format=- %h %s (%an)" HEAD..side-$name] \n] 0 $listed-1]
    set text "Merge side-$name: Change $name"
    if {$listed} {append text "\n\n[join $list \n]"}
    if {$n > $listed && $listed} {append text "\n- and [expr {$n - $listed}] more"}
    g merge -q --no-ff -m $text side-$name
    g push -q -f origin work:refs/heads/land/$name
    g fetch -q origin
    g checkout -q main
    g rev-parse origin/land/$name
}
g fetch -q origin
g checkout -q -B work origin/main
g commit -q --allow-empty -m "Main went on for the lists"
g push -q origin work:main
set i 0
foreach {label n listed nonamed} {
    "no list" 2 0 2
    "a list that names one of three" 3 1 2
} {
    incr i
    set before [g rev-parse origin/main]
    set tip [trainOf list-$i $n $listed]
    set h [file join $tmp h96-$i]; file delete -force $h
    lassign [land -watch -once -handoff $h] rc out
    check "list, $label: the checks pass" [dict get [readFile $h/land-list-$i.land] result] passed
    lassign [land -publish $h] rc out
    g fetch -q origin
    check "list, $label: main stays" [g rev-parse origin/main] $before
    check "list, $label: the reason" [string match "*a merge does not list the commits that it merges: [string range $tip 0 9] ($nonamed not named)*" $out] 1
    check "list, $label: how to write it" [string match {*--format="- %h %s (%an)"*} $out] 1
    check "list, $label: in failed" [expr {$tip in [failedTips]}] 1
    catch {g push -q origin --delete land/list-$i}
}
trainOf list-many 51 50
set h [file join $tmp h96-many]; file delete -force $h
lassign [land -watch -once -handoff $h] rc out
lassign [land -publish $h] rc out
check "list: 51 commits, 50 listed, lands" [list [onMain src/list-many-1.zig] [onMain src/list-many-51.zig]] {1 1}

# -check: only with -dry, and only names of checks.
lassign [land HEAD -check fmt] rc out
check "check: -check without -dry stops" [list $rc [lindex [split $out \n] 0]] {1 {land: -check goes only with -dry}}
lassign [land -dry -check fmt,nope] rc out
check "check: a wrong name stops and names the checks" [list $rc [string match "land: no check nope: the checks are fmt, repo, *" $out]] {1 1}
lassign [land -watch -dry -check fmt] rc out
check "check: -check with -watch stops" [list $rc [lindex [split $out \n] 0]] {1 {land: -check goes only with -dry}}

if {!$fails} {file delete -force $tmp}
puts [expr {$fails ? "land-workflow: $fails failed" : "land-workflow: all passed"}]
exit [expr {$fails > 0}]
