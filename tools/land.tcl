# Whoever makes this file load, run, or believe a file that is new to it
# adds that file to the list of the door of the hub first
# (server/locked.tcl there), and then to lockGlobs below.
#
# The only way to main of tile57 (AGENTS.md, PROCESS.md). It checks a
# branch on the newest main, and pushes it to main only when each check
# passes. There are no pull requests. It runs in tclsh 8.6 or later.
#
#   tclsh tools/land.tcl fix-x           land a local branch or commit
#   tclsh tools/land.tcl land/fix-x      land a pushed branch land/NAME
#   tclsh tools/land.tcl -watch          land each pushed branch land/NAME
#   tclsh tools/land.tcl fix-x -dry      check only: no push, no comment
#   tclsh tools/land.tcl -dry            check the current branch
#   tclsh tools/land.tcl -dry -check test,wasm
#                                        only these checks, as the lander
#                                        runs them (-dry only)
#   tclsh tools/land.tcl -why FILE       the areas of a file, and the checks
#
#   tclsh tools/land.tcl -watch -once -handoff DIR
#                                        the check job of the workflow Land
#   ... -only fast|full                  only the branches of the fast path
#                                        (fast and text), or only the others
#   ... -part main|test-1|test-2|test-3|symbology|symbology-web
#                                        only the checks of one part, for
#                                        check jobs that run side by side
#   ... -take land/NAME@SHA              only the branch land/NAME, and only
#                                        while its tip is SHA; -take - for
#                                        no branch
#   tclsh tools/land.tcl -watch -once -first
#                                        the branch that a pass chooses first,
#                                        in the line "first: NAME@SHA", or
#                                        no such line; it checks no branch
#   tclsh tools/land.tcl -publish DIR    the publish job of the workflow Land
#   tclsh tools/land.tcl -waiting        the branches land/NAME that wait
#                                        for their authors; exit code 1
#                                        when there is one
#
# The workflow Land (.github/workflows/land.yml) lands in two jobs. The
# check job has no rights: with -handoff a land stops before the push and
# writes its result to DIR/NAME.land, and -watch stops after the first
# branch that passes. The publish job has the rights and runs no code of a
# branch: -publish takes from DIR only the states of the checks, and
# pushes, comments, and records a failure itself (land::publish). A tip in
# tools/land-hold.txt on main never lands: the first word of each line is
# the full hash of a tip. -once makes one round of -watch. -publish lands
# no branch that changes the guard of the lander (lockGlobs): `.github/`,
# tools/land.tcl, and the rest of the list of the door of the hub. Such a
# change moves the power of the lander, and lands only by hand. A merge
# of the branch lists the commits that it merges, or the branch does not
# land (land::unlisted).
#
# The checks of a branch take the longest in three places: the build, the
# tests, and the symbology app. Each is the compile of one large program
# on one core, so more cores do not help, and jobs side by side do.
# The tests are three parts, each with a third of the test programs.
# With -part NAME a check job runs only the checks of that part (the table
# parts below) and writes DIR/NAME.PART.land. -publish puts the parts of a
# branch together (land::results): the branch lands only when each part of
# the table says passed for the same tip, the same main, and the same
# tree. A part that is missing lands nothing, and one part that failed
# fails the branch.
#
# Options: -tries N is the most runs of the checks when main moves
# (default 3). -keep keeps the worktree. -every S is the time between two
# looks of -watch (default 60). -all runs each check.
#
# Environment: ZIG is the Zig program (default zig). DEV_WORKTREES is the
# folder of the temp worktree (default: the folder of the main checkout).
# TILE57_ZIG_CACHE is the
# shared Zig cache (default ~/Projects/.cache/tile57-zig).
# TILE57_LAND_PRUNE_GB is the size of the cache that makes a land delete
# it (default 30).
#
# The steps of one land:
#
# 1. Wait in the queue of the lands. GITDIR is the common git folder of
#    each worktree. A land puts a ticket in GITDIR/tile57-land/queue, and
#    the lands go in the order of their tickets: the oldest live ticket
#    takes the lock GITDIR/tile57-land/lock when it is free. A ticket or a
#    lock of a process that is gone is stale, and it is removed.
#    A dry run (-dry) takes no ticket and no lock of the lands, so it never
#    makes a real land wait.
#    A real land deletes the whole shared Zig cache when it is larger
#    than the limit, and only when no other run (real or dry) is live. A dry run waits while the lock prune.lock is held. It works in its own worktree tile57-dry-NAME,
#    where NAME is the branch. A second dry run of the same branch waits
#    for the lock GITDIR/tile57-land/dry-NAME.lock.
# 2. Fetch main (and the branch land/NAME), and merge the branch into
#    origin/main in the temp worktree tile57-land. A conflict stops the
#    land. No commit of the branch changes, so each keeps the signature of
#    its author (Jeremy, 2026-12-23). The submodules of vendor/ come from the
#    common git folder, and from the network only when they are not there
#    (land::submodules).
# 3. Find the areas of the changed files (the table areas below), and
#    run the checks of each area, in the order of the table checks. fmt
#    and repo run always. Each check runs under systemd-run with a
#    memory cap and no swap, when a trial of systemd-run works. The cap is
#    6 GB, or the number of the check in the table checks.
# 4. A check that fails runs on main too, at the same commit. When each
#    failed check fails on main too, the land goes on, and the output and
#    the comment name those checks. The build and the tests (land::must) stop
#    the land also then: only a branch that makes them pass can land, whatever
#    main says. GITDIR/tile57-land/states-SHA.tsv keeps
#    the states of main, so a check runs at most once for each commit. A
#    land writes the states of its checks to states-SHA.tsv of the commit it
#    pushes, so a check that passed in the land of a main commit is ok
#    there, and its failure on a branch fails the land.
#    A check that was stopped (a signal, the memory cap, no CPU time) or
#    did not start says nothing about the code. The same is true for a
#    log that shows a fault of the host (the cache, a spawn, memory), and for
#    a check that uses Zig when $ZIG does not give its version. Such
#    a check runs again one time. A second fault stops the land with the
#    state infra, and infra never counts as "fails on main too", on the
#    branch and on main.
# 5. Fetch main again. When main moved during the checks, go back to
#    step 2 (at most -tries times). Then fast-forward main to the tip of
#    the branch (land::merged). The lander makes no commit: each commit
#    stays as its author signed it. A tip that is not on the newest main
#    cannot fast-forward, so its author brings the commits onto main. A
#    land goes on only when each commit has a valid signature and the tip
#    is the tree the checks saw.
# 6. For each issue that a commit names ("Closes #N", "Fixes #N",
#    "Resolves #N", "Refs #N", "Part of #N"), comment "Landed in SHA"
#    with the checks and their times. "Closes #N" closes the issue.
#    Delete the branch land/NAME.
#
# A failed land comments on each issue with the failed checks, keeps the
# branch, and records the commit in GITDIR/tile57-land/failed, so -watch
# does not land the same commit again.
#
# Each branch has one of three ways (land::pathOf), so that a change does
# not wait for the checks its areas do not need:
#
# - text: its files select only the checks of text (textChecks below),
#   such as docs, conformance pages, and changes. These checks run.
# - fast: a branch land/NAME whose base is main, or whose files main did
#   not change since its base, and with no deep file. It lands after the
#   compile check (build), the checks that run always, and the quick test
#   steps of the areas it changes.
# - full: each other branch, with the checks of its areas.
#
# The branches that wait land one at a time, in the order of their
# pushes: a pass lands the first that passes and fast-forwards main to
# it, and the pass after it checks the next on the new main. A branch
# behind the newest main does not land, and its author brings the commits
# onto main. A branch that sits on another branch that waits has the
# commits of that one: only the top of such a chain runs the checks, and
# its land brings each branch below it to main.
#
# The workflow Main check runs the long checks on main after each land,
# side by side. A red one makes the branch land-freeze at that commit,
# and while it is there only a branch land/fix-* lands (land::frozen).
#
# The workflow Land runs one pass at a time in a single concurrency
# group: a check job runs the checks of the next branch, and a publish
# job fast-forwards main to it and starts one more pass while branches
# wait.
#
# The rules of the areas, in this order:
#
# 1. A deep file selects each area: the build, the workflows, this tool.
# 2. A quiet file selects no area: text for people and plans.
# 3. A file in the globs of an area selects that area.
# 4. A file in no glob selects each area, so a path that the table
#    forgets makes more checks run, never fewer.

namespace eval land {
    variable quiet 0
    variable bad 0
    # -handoff DIR: the check job of the workflow Land. A land stops before
    # the push and writes its result to DIR; the publish job pushes it.
    variable handoff ""
    variable handed 0
    # -part NAME: this check job runs only the checks of the part NAME.
    variable part ""
    # -check NAME,...: the checks of a dry run, in place of those of its
    # areas. Only with -dry: a land runs each check of its areas.
    variable pick {}
    variable repo beetlebugorg/tile57
    variable root [file dirname [file dirname [file normalize [info script]]]]
    variable deep {build.zig build.zig.zon .github/workflows/** tools/land.tcl}
    # The lock of the publish job: a change of these files changes the power
    # of the lander itself (a workflow, or the code that pushes with its
    # rights), so -publish never lands it. They land only by hand. The list
    # is the one of the door of the hub (server/locked.tcl there): also
    # handoff/, the folder of the results that -publish reads, which comes
    # from main when a check job gave none, and zig-out/, .dev/, and the
    # files of ./dev, which this repository has none of today.
    variable lockGlobs {.github/** tools/land.tcl handoff/** zig-out/** .dev/** dev dev.cmd tools/dev.tcl tools/dev/**}
    variable quietGlobs {
        *.md docs/dev/** changes/** LICENSE .gitignore .github/ISSUE_TEMPLATE/**
    }
    # area -> {globs checks}
    variable areas {
        engine {
            {src/** include/** shaders/** vendor/** tools/*.zig tools/*.json}
            {test-1 test-2 test-3 wasm go symbology-unit symbology}
        }
        go {
            {bindings/go/**}
            {test-1 test-2 test-3 go}
        }
        wasm {
            {bindings/js/** bindings/shared/** bindings/parity/** bindings/scripts/**}
            {wasm js}
        }
        release {
            {scripts/** tools/release/** tools/test/release-gate.sh}
            {test-1 test-2 test-3 release-gate}
        }
        docs {
            {docs/** site.fm}
            {pictures check-pages}
        }
        tools {
            {tools/*.tcl tools/conformance/** tools/spec/test/spec-page-test.tcl tools/spec/test/check-pictures-test.tcl scripts/conformance-pictures.tcl}
            {pictures check-pages}
        }
        symbology {
            {tools/symbology/**}
            {symbology-unit symbology symbology-web}
        }
    }
    # name -> {needs command ?gigabytes?}, in the order of a run. A command is a line
    # of sh in the root of the worktree, with $ZIG set. A check whose
    # needs are not on the PATH skips, and the comment names it. The memory
    # cap is 6 GB, or the number of gigabytes here. The build of the symbology
    # app with ztk needs 7.8 GB (one compiler, --release=safe).
    # The tests are three checks, test-1 to test-3, each with a third of the
    # test programs (-Dtest-part of build.zig), so that three jobs run them
    # side by side. Together they run what zig build install test runs.
    # The check go links the library, so it builds it first: its job is
    # not the job of the tests.
    # A check of the tests is red when the tests pass and a test writes on
    # stderr: Zig names such a test with "failed command:", and the run looks
    # red. Other lines of zig build, such as "info: fetching", stay.
    variable checks {
        fmt   {{} {"$ZIG" fmt --check src/ tools/ build.zig}}
        repo  {{} {tclsh tools/check-repo.tcl && tclsh tools/start-test.tcl}}
        changes {{} {tclsh tools/changelog.tcl --check origin/main}}
        pictures {{curl} {tclsh tools/spec/test/check-pictures-test.tcl && tclsh tools/check-pictures.tcl check -base origin/main}}
        check-pages {{} {tclsh tools/spec/test/spec-page-test.tcl && tclsh tools/spec-page.tcl check docs/static/conformance && tclsh tools/spec-page.tcl checks docs/static/conformance}}
        build {{} {"$ZIG" build}}
        test-1 {{} {e=$(mktemp); "$ZIG" build install test -Dtest-part=1/3 2>"$e"; r=$?; cat "$e" >&2; if [ $r = 0 ] && grep -q "^failed command: " "$e"; then echo "land: the tests passed, and a test wrote on stderr"; r=1; fi; rm -f "$e"; exit $r}}
        test-2 {{} {e=$(mktemp); "$ZIG" build test -Dtest-part=2/3 2>"$e"; r=$?; cat "$e" >&2; if [ $r = 0 ] && grep -q "^failed command: " "$e"; then echo "land: the tests passed, and a test wrote on stderr"; r=1; fi; rm -f "$e"; exit $r}}
        test-3 {{} {e=$(mktemp); "$ZIG" build test -Dtest-part=3/3 2>"$e"; r=$?; cat "$e" >&2; if [ $r = 0 ] && grep -q "^failed command: " "$e"; then echo "land: the tests passed, and a test wrote on stderr"; r=1; fi; rm -f "$e"; exit $r}}
        release-gate {{} {PATH="$(dirname "$(command -v "$ZIG")"):$PATH" tools/test/release-gate.sh}}
        wasm  {{} {"$ZIG" build wasm-engine}}
        js    {{node} {node bindings/js/demo/report-test.mjs && node bindings/js/demo/agreement-test.mjs && node bindings/js/demo/chart-store-test.mjs && node bindings/js/demo/keep-gpu-test.mjs && node bindings/js/test/style-settings.mjs && node bindings/js/test/no-data.mjs && node bindings/js/test/closed-handle.mjs && node bindings/js/test/settings.mjs && node bindings/js/test/bake-pool.mjs}}
        go    {{go} {"$ZIG" build && cd bindings/go && go test ./...}}
        symbology-unit {{} {tclsh tools/symbology/test/unit.tcl}}
        symbology {{} {"$ZIG" build symbology-test -Dsymbology-debug} 10}
        symbology-web {{node} {"$ZIG" build symbology-web && node tools/symbology/test/web-smoke.mjs zig-out/symbology-web}}
    }
    variable always {fmt repo changes}
    # These stop a land also when they fail on main.
    variable must {build test-1 test-2 test-3}
    # part -> checks, for check jobs side by side (-part). A check that no
    # part names is in the part main. The publish job asks for a result of
    # each part by these names, so a new part needs a new job in the
    # workflow Land in the same change.
    variable parts {
        test-1 {test-1}
        test-2 {test-2}
        test-3 {test-3}
        symbology {symbology}
        symbology-web {symbology-web}
    }
    # The checks of a branch of text (land::pathOf): no compile.
    variable textChecks {fmt repo changes pictures check-pages}
}

# The names of the parts: main, and the parts of the table parts.
proc land::partNames {} {
    variable parts
    return [concat main [dict keys $parts]]
}

# The part of the check NAME.
proc land::partOf {name} {
    variable parts
    dict for {p names} $parts {if {$name in $names} {return $p}}
    return main
}

# The regular expression of a glob: * and ? stay in one folder, ** goes
# across folders, and **/ also matches no folder.
proc land::globRe {g} {
    set re ^
    for {set i 0} {$i < [string length $g]} {incr i} {
        set c [string index $g $i]
        if {[string range $g $i $i+2] eq "**/"} {append re {(?:.*/)?}; incr i 2
        } elseif {[string range $g $i $i+1] eq "**"} {append re {.*}; incr i
        } elseif {$c eq "*"} {append re {[^/]*}
        } elseif {$c eq "?"} {append re {[^/]}
        } elseif {[string is alnum $c]} {append re $c
        } else {append re \\$c}
    }
    return $re\$
}

proc land::matches {globs file} {
    foreach g $globs {if {[regexp -- [globRe $g] $file]} {return 1}}
    return 0
}

# The areas that one file selects, as a dict: area -> the reason.
proc land::areasOf {file} {
    variable deep
    variable quietGlobs
    variable areas
    if {[matches $deep $file]} {return [dict map {a v} $areas {string cat "$file (deep)"}]}
    if {[matches $quietGlobs $file]} {return {}}
    set out [dict create]
    dict for {a v} $areas {
        if {[matches [lindex $v 0] $file]} {dict set out $a $file}
    }
    if {[dict size $out] == 0} {return [dict map {a v} $areas {string cat "$file (in no area)"}]}
    return $out
}

# The checks of a list of changed files, in the order of the table.
proc land::plan {files all} {
    variable areas
    variable checks
    variable always
    if {$all} {return [dict keys $checks]}
    set want $always
    foreach f $files {
        dict for {a why} [areasOf $f] {lappend want {*}[lindex [dict get $areas $a] 1]}
    }
    lmap n [dict keys $checks] {if {$n ni $want} continue; set n}
}

# The way of ITEM to main, on the main commit MAIN: text, fast, or full
# (see the header).
proc land::pathOf {item main} {
    variable textChecks
    variable deep
    set commit [dict get $item commit]
    set base [git merge-base $commit $main]
    set mine [lmap f [split [git diff --name-only $base $commit] \n] {if {$f eq ""} continue; set f}]
    if {![llength [lmap n [plan $mine 0] {if {$n in $textChecks} continue; set n}]]} {return text}
    if {[dict get $item branch] eq ""} {return full}
    foreach f $mine {if {[matches $deep $f]} {return full}}
    if {$base eq $main} {return fast}
    foreach f [split [git diff --name-only $base $main] \n] {
        if {$f ne "" && $f in $mine} {return full}
    }
    return fast
}

# The checks of the way PATH, for the changed FILES.
proc land::checksOf {path files all} {
    variable checks
    variable always
    if {$path ne "fast"} {return [plan $files $all]}
    # The fast path also runs the quick test steps of the areas the branch
    # changes, so a change that compiles but breaks a test does not land
    # unseen (#136). The cross-build (wasm, go) waits for a full run.
    set want [concat $always build]
    foreach n [plan $files 0] {if {$n in {test-1 test-2 test-3 symbology-unit symbology js}} {lappend want $n}}
    lmap n [dict keys $checks] {if {$n ni $want} continue; set n}
}

# The files of BASE..TIP that only a land by hand may change (lockGlobs).
# --no-renames: a workflow with a new name is a workflow deleted and one
# added, and both count. -z: git puts a name with a letter outside of
# ASCII or a quote in quotes, which no glob matches; with -z each name
# comes as it is, ended by a 0.
proc land::locked {base tip} {
    variable lockGlobs
    lmap f [split [git diff -z --name-only --no-renames $base $tip] \0] {
        if {$f eq "" || ![matches $lockGlobs $f]} continue
        set f
    }
}

# The words of a comment for the way PATH.
proc land::pathWords {path} {
    switch $path {
        fast {return " by the fast path: the compile and the quick test steps of the areas it changes"}
        text {return " as text, with its own checks"}
        default {return ""}
    }
}

# The words of a comment for a stack of more than one branch.
proc land::stackWords {items} {
    if {[llength $items] < 2} {return ""}
    return ", in a stack of [llength $items] branches: [join [lmap it $items {string cat `[dict get $it ref]` " (" [string range [dict get $it commit] 0 9] ")"}] {, }]"
}

# The way of a stack: the slowest way of its items.
proc land::pathOfAll {items main} {
    set ways [lmap it $items {pathOf $it $main}]
    foreach w {full fast} {if {$w in $ways} {return $w}}
    return text
}

# A word for sh, in single quotes.
proc land::shq {word} {
    return '[string map [list ' {'\''}] $word]'
}

proc land::git {args} {
    variable root
    exec git -C $root {*}$args
}

proc land::gitdir {} {
    variable root
    file normalize [file join $root [git rev-parse --git-common-dir]]
}

proc land::alive {pid} {
    if {![string is integer -strict $pid]} {return 0}
    # A zombie (state Z) is a process that ended.
    if {![catch {open /proc/$pid/stat} ch]} {
        set st [read $ch]; close $ch
        if {[lindex [regexp -inline {\) (\S)} $st] 1] eq "Z"} {return 0}
    }
    expr {![catch {exec kill -0 $pid}]}
}

# Tries to take the lock file `lock` once. Gives 1 when it took it. A lock
# of a process on this host that is gone is stale, and it is taken.
proc land::tryLock {lock what} {
    while {[catch {open $lock {WRONLY CREAT EXCL}} ch]} {
        lassign [readEntry $lock] pid host
        if {$host eq [info hostname] && ![alive $pid]} {
            puts "land: the lock of process $pid is stale: take it"
            file delete -force $lock
            continue
        }
        return 0
    }
    puts $ch "[pid] [info hostname] $what [clock format [clock seconds] -format %H:%M:%S]"
    close $ch
    return 1
}

proc land::readEntry {path} {
    set who ""
    catch {set f [open $path]; set who [string trim [read $f]]; close $f}
    return $who
}

# Waits for the lock file `lock`, and takes it.
proc land::lock {lock what} {
    set said 0
    while {![tryLock $lock $what]} {
        if {!$said} {puts "land: wait for the run that holds [file tail $lock]: [readEntry $lock]"; set said 1}
        after [pause]
    }
    return $lock
}

# Puts a ticket for a real land in the queue GITDIR/tile57-land/queue, and
# waits until it is the oldest live ticket and the lock of the lands is
# free. A ticket of a process on this host that is gone is stale, and it
# is removed. Gives the ticket and the lock.
proc land::queue {dir what} {
    set qd [file join $dir queue]
    file mkdir $qd
    set ticket [file join $qd [format %020d-%d [clock microseconds] [pid]]]
    set ch [open $ticket w]
    puts $ch "[pid] [info hostname] $what [clock format [clock seconds] -format %H:%M:%S]"
    close $ch
    set lock [file join $dir lock]
    set said ""
    while 1 {
        set head ""
        set ahead 0
        foreach t [lsort [glob -nocomplain -directory $qd *]] {
            lassign [readEntry $t] pid host
            if {$t ne $ticket && $host eq [info hostname] && ![alive $pid]} {
                puts "land: the ticket of process $pid is stale: remove it"
                file delete -force $t
                continue
            }
            if {$head eq ""} {set head $t}
            if {$t eq $ticket} break
            incr ahead
        }
        if {$head eq $ticket && [tryLock $lock $what]} {return [list $ticket $lock]}
        set state [expr {$ahead ? "$ahead lands before this one" : "the land that holds the lock: [readEntry $lock]"}]
        if {$state ne $said} {puts "land: wait for $state"; set said $state}
        after [pause]
    }
}

# The time between two looks at the queue or a lock, in ms.
proc land::pause {} {
    expr {[fake] ne "" ? 300 : 5000}
}

# TILE57_LAND_FAKE=SECONDS is for the tests of this tool: each check is a
# sleep of SECONDS, and a land pushes nothing and comments on nothing.
# TILE57_LAND_FAKE_FAIL is a list of NAME or NAME=KIND: with
# TILE57_LAND_FAKE, the check NAME fails. The kind infra fails with a
# fault of the host, stop ends with a signal, and nostart does not start.
proc land::fake {} {
    if {[info exists ::env(TILE57_LAND_FAKE)]} {return $::env(TILE57_LAND_FAKE)}
    return ""
}

proc land::fakeFail {name} {
    if {[fake] eq "" || ![info exists ::env(TILE57_LAND_FAKE_FAIL)]} {return ""}
    foreach w $::env(TILE57_LAND_FAKE_FAIL) {
        lassign [split $w =] n kind
        if {$n eq $name} {return [expr {$kind in {infra stop nostart} ? $kind : "fail"}]}
    }
    return ""
}

# Gives the infra fault that the log `log` shows, or "". These faults
# come from the host, not from the code: the cache went away, a process
# could not start, or the memory cap killed the check.
proc land::infraFault {log} {
    if {[catch {open $log} ch]} {return ""}
    set text [read $ch]
    close $ch
    foreach re {
        {failed to spawn[^\n]*}
        {FileNotFound[^\n]*\.cache[^\n]*}
        {\mout of memory\M[^\n]*}
        {\mKilled\M[^\n]*}
        {oom-kill[^\n]*}
        {(terminated|stopped) with signal (KILL|TERM|HUP|INT|XCPU|STOP)\M[^\n]*}
        {Failed to connect to bus[^\n]*}
        {Failed to start transient [^\n]*}
    } {
        if {[regexp -nocase -- $re $text m]} {return [string range $m 0 119]}
    }
    return ""
}

proc land::workRoot {} {
    if {[info exists ::env(DEV_WORKTREES)] && $::env(DEV_WORKTREES) ne ""} {return $::env(DEV_WORKTREES)}
    file dirname [file dirname [gitdir]]
}

proc land::cacheDir {} {
    if {[info exists ::env(TILE57_ZIG_CACHE)] && $::env(TILE57_ZIG_CACHE) ne ""} {return $::env(TILE57_ZIG_CACHE)}
    file join $::env(HOME) Projects .cache tile57-zig
}

# Gives the line of the log `log` that says that the Zig cache names an
# output that is gone, or "": an output of o/ went, and its manifest in
# h/ stayed. Zig trusts the manifest, so each build that needs it fails
# until the manifest goes. A file that the code imports and that is
# missing gives the first form too: then the check runs twice, and fails
# twice.
proc land::cacheFault {log} {
    if {[catch {open $log} ch]} {return ""}
    set text [read $ch]
    close $ch
    foreach re {
        {unable to load [^\n]*: FileNotFound[^\n]*}
        {FileNotFound[^\n]*[/\\]o[/\\][0-9a-f]{32}[^\n]*}
        {checking cache failed[^\n]*}
    } {
        if {[regexp $re $text line]} {return [string range $line 0 119]}
    }
    return ""
}

# Empties h/ of the Zig cache `cache`. The rename is one step, so a build
# sees all of the old manifests or none of them.
proc land::emptyManifests {cache} {
    set h [file join $cache h]
    dropOld $h
    if {![file isdirectory $h]} return
    set old $h.old-[pid]
    file rename $h $old
    file mkdir $h
    file delete -force $old
}

# Deletes PATH.old-PID, which a rename of PATH left behind when its process
# stopped before the delete: du of the cache never counts it, and nobody
# else deletes it. The folder of a process that still runs stays.
proc land::dropOld {path} {
    foreach old [glob -nocomplain -directory [file dirname $path] -- "[file tail $path].old-*"] {
        if {[regexp {\.old-(\d+)$} $old - pid] && ($pid == [pid] || ![alive $pid])} {
            catch {file delete -force $old}
        }
    }
}

proc land::zig {} {
    if {[info exists ::env(ZIG)] && $::env(ZIG) ne ""} {return $::env(ZIG)}
    return zig
}

# The fault of a Zig that does not give its version, or "". With a broken Zig each
# check fails at once, on main too, and a branch would land with no test.
proc land::zigFault {} {
    if {![catch {exec [zig] version 2>@1} text] && [regexp {^\d+\.\d+\.} $text]} {return ""}
    return "[zig] gives no version ([string range [lindex [split $text \n] 0] 0 79])"
}

# The wrapper of a check: a memory cap of GB gigabytes with no swap. A host can
# have systemd-run and no user bus, as in a container: each check would fail
# at once there. So a trial comes first, one time for each run of this tool.
proc land::wrap {{gb 6}} {
    variable capped
    set w "systemd-run --user --scope -q -p MemoryMax=${gb}G -p MemorySwapMax=0 --"
    if {![info exists capped]} {
        set capped 0
        if {[auto_execok systemd-run] ne ""} {
            if {[catch {exec {*}$w true 2>@1} err]} {
                puts "land: systemd-run does not work here ([lindex [split $err \n] 0]): the checks have no memory cap"
            } else {
                set capped 1
            }
        }
    }
    return [expr {$capped ? $w : ""}]
}

# Gives why a check stopped before its end, or "" when it ended by itself.
# OPTS are the options of the catch of its close. A shell gives 128 + N
# for a command that the signal N ended. A signal of a crash (SEGV, ABRT,
# ILL, FPE, BUS) is a fault of the code, so it is no stop.
proc land::stopReason {opts} {
    if {![dict exists $opts -errorcode]} {return ""}
    lassign [dict get $opts -errorcode] kind - value
    set stops {129 HUP 130 INT 137 KILL 143 TERM 152 XCPU}
    if {$kind eq "CHILDKILLED"} {
        set name [string range $value 3 end]
        return [expr {$name in [dict values $stops] ? "stopped by the signal $name" : ""}]
    }
    if {$kind ne "CHILDSTATUS"} {return ""}
    if {[dict exists $stops $value]} {return "stopped by the signal [dict get $stops $value]"}
    if {$value in {126 127}} {return "a command of the check did not start (exit code $value)"}
    if {$value == 124} {return "stopped by its time limit"}
    return ""
}

# Gives the item of a ref: a dict with the ref, the branch land/NAME (or
# no branch), and the commit.
proc land::resolve {ref} {
    set branch ""
    if {[string match land/* $ref]} {
        set branch $ref
        git fetch -q origin +refs/heads/$ref:refs/remotes/origin/$ref
        set commit [git rev-parse refs/remotes/origin/$ref]
    } elseif {[catch {git rev-parse --verify -q $ref^{commit}} commit]} {
        error "no branch or commit $ref"
    }
    dict create ref $ref branch $branch commit $commit
}

# Checks out the submodules of the worktree WT. A new worktree has none, and
# git clones each one again from GitHub. Such a clone stood still for 33 minutes
# at GitHub on 2026-12-28, two times on one day. The main clone has them in
# GITDIR/modules, so git takes them from there. When a commit is not there, the
# network gives it: a transfer below 1 kB/s for 60 s ends, and git tries again.
proc land::submodules {wt} {
    set local {}
    catch {
        foreach line [split [exec git -C $wt config -f .gitmodules --get-regexp {^submodule\..*\.url$}] \n] {
            lassign $line key url
            set dir [file join [gitdir] modules [string range $key 10 end-4]]
            if {[file isdirectory $dir]} {lappend local -c url.$dir.insteadOf=$url}
        }
    }
    if {[llength $local] && ![catch {
        exec -ignorestderr git -C $wt -c protocol.file.allow=always {*}$local submodule update -q --init --recursive 2>@1
    } err]} {return}
    if {[llength $local]} {puts "land: a submodule is not in the clone, so the network gives it"}
    set slow {-c http.lowSpeedLimit=1000 -c http.lowSpeedTime=60}
    foreach try {1 2 3} {
        if {![catch {exec -ignorestderr git -C $wt {*}$slow submodule update -q --init --recursive} err]} {return}
        puts "land: the submodules did not come, try $try of 3: $err"
    }
    error "the submodules of vendor/ did not come in 3 tries: $err"
}

# Makes the worktree at origin/main with the items merged into it.
# Gives the commit of main. A failure gives an error with the code LAND.
proc land::prepare {wt items {submodules 1} {onto ""}} {
    git fetch -q origin +refs/heads/main:refs/remotes/origin/main
    # ONTO names a base to merge on (an old main, to reproduce a checked
    # tree); the default is the current main.
    set main [expr {$onto eq "" ? [git rev-parse origin/main] : $onto}]
    if {[file exists $wt]} {catch {git worktree remove --force $wt}; file delete -force $wt}
    git worktree prune
    git worktree add -q --detach $wt $main
    # The items in order, each merged on the one before: a stack. These
    # merges are only for the checks, and no main ever gets them. An
    # error has the code {LAND INDEX}, the index of the item.
    set i 0
    foreach item $items {
        set commit [dict get $item commit]
        if {[git rev-list $main..$commit] eq ""} {
            return -code error -errorcode [list LAND $i] "the branch has no commit that main does not have"
        }
        if {[catch {exec -ignorestderr git -C $wt -c rerere.enabled=false -c commit.gpgsign=false -c core.hooksPath=/dev/null merge -q --no-ff -m [mergeWords $item] $commit >@ stderr}]} {
            set left [exec git -C $wt diff --name-only --diff-filter=U]
            catch {exec git -C $wt merge --abort}
            return -code error -errorcode [list LAND $i] "the branch does not merge with main: a conflict in [join [split $left \n] {, }]. Merge main into the branch, sign that merge, and push it again"
        }
        incr i
    }
    if {$submodules && [fake] eq ""} {submodules $wt}
    return $main
}

# The message of the merge of an item: its branch and its last subject.
proc land::mergeWords {item} {
    set commit [dict get $item commit]
    set name [regsub {^land/} [expr {[dict get $item branch] eq "" ? [dict get $item ref] : [dict get $item branch]}] ""]
    return "Merge $name: [git log -1 --format=%s $commit]"
}

# 1 when the tests take the place of GitHub. It works only when origin is a
# folder of this machine, so it switches nothing off in a real land.
proc land::standIn {} {
    expr {[info exists ::env(TILE57_LAND_FAKE)] && ![catch {git remote get-url origin} url] && [file isdirectory $url]}
}

# The commits base..commit with no valid signature, as {SHA WHY}. GitHub checks
# the signature. The committer must be the account of the owner, as each agent
# signs with a key of that account: the author is free text. A commit that
# GitHub signed itself (web-flow) does not count: anybody with a right to write
# can make one on the website.
proc land::unsigned {base commit} {
    variable repo
    if {[standIn]} {
        if {![info exists ::env(TILE57_LAND_FAKE_UNSIGNED)]} return
        return [lmap c [split [git rev-list $base..$commit] \n] {if {[git log -1 --format=%s $c] ni $::env(TILE57_LAND_FAKE_UNSIGNED)} continue; list $c unsigned}]
    }
    set out {}
    foreach c [split [git rev-list $base..$commit] \n] {
        if {[catch {exec gh api repos/$repo/commits/$c --jq {[.commit.verification.verified, .commit.verification.reason, (.committer.login // "")] | @tsv}} got]} {
            # No answer is no "no": the branch waits for the next pass.
            return -code error -errorcode {LAND ASK} "GitHub gives no answer about [string range $c 0 9]"
        }
        lassign [split $got \t] good why who
        if {$good ne "true"} {lappend out [list $c $why]} elseif {$who ne "beetlebugorg"} {lappend out [list $c "signed by $who"]}
    }
    return $out
}
proc land::unsignedWords {list} {
    return "a commit has no valid signature: [join [lmap u $list {string cat [string range [lindex $u 0] 0 9] " (" [lindex $u 1] ")"}] {, }]. Its author signs it (./sign setup NAME FOLDER in agent-identity, then git commit --amend or git rebase --exec), and pushes the branch again"
}

# The merges of base..commit whose text does not list the commits that
# they merge (tile57#154), as {SHA NUMBER}, NUMBER the commits that it does
# not name. The list has a line `- SHA TITLE (AUTHOR)` for each commit of
# the merged side that is no merge, the oldest first, as
#   git log --reverse --no-merges --format="- %h %s (%an)" FIRST..SECOND
# gives it; with more than 50 such commits the first 50 are enough. The
# merges that main has stay as they are.
proc land::unlisted {base commit} {
    set out {}
    foreach m [split [git rev-list --merges $base..$commit] \n] {
        if {$m eq ""} continue
        set parents [lrange [git rev-list --parents -n 1 $m] 1 end]
        set named [lmap {- h} [regexp -all -inline -line {^- ([0-9a-f]{7,40}) } [git log -1 --format=%B $m]] {set h}]
        set missing 0
        foreach p [lrange $parents 1 end] {
            foreach c [lrange [split [git rev-list --reverse --no-merges [lindex $parents 0]..$p] \n] 0 49] {
                if {$c eq ""} continue
                set found 0
                foreach h $named {if {[string equal -length [string length $h] $h $c]} {set found 1; break}}
                if {!$found} {incr missing}
            }
        }
        if {$missing} {lappend out [list $m $missing]}
    }
    return $out
}
proc land::unlistedWords {list} {
    return "a merge does not list the commits that it merges: [join [lmap u $list {string cat [string range [lindex $u 0] 0 9] " (" [lindex $u 1] " not named)"}] {, }]. Below its title goes one line for each, the oldest first, as `git log --reverse --no-merges --format=\"- %h %s (%an)\" FIRST..SECOND` gives them, the first 50 when there are more. Its author writes them (git commit --amend for a merge at the tip, or the merge again), signs it, and pushes the branch again"
}

# Gives the tip of the one branch, so main fast-forwards to it. The lander
# makes no commit, and has no key: each commit stays as its author signed
# it. The branch must sit on the newest main, and its tip must be the tree
# the checks saw. An error says what is wrong, and main does not change
# (Part of beetlebugorg/ztk#2568).
proc land::merged {wt items base} {
    if {[llength $items] != 1} {
        return -code error -errorcode {LAND MERGE} "the lander lands one branch at a time: land one land/ branch, and the next in the pass after it"
    }
    set item [lindex $items 0]
    set commit [dict get $item commit]
    if {[catch {git merge-base --is-ancestor $base $commit}]} {
        return -code error -errorcode {LAND MERGE} "`[dict get $item ref]` is not on the newest main: put your own commits on top of it, by a rebase or a signed merge of origin/main into the branch, and push it again"
    }
    if {[git rev-parse $commit^{tree}] ne [exec git -C $wt rev-parse HEAD^{tree}]} {
        return -code error -errorcode {LAND MERGE} "`[dict get $item ref]` does not fast-forward to the tree the checks saw: put your own commits on the newest main, and push the branch again"
    }
    return $commit
}

# The seconds with no CPU time that stop a check (TILE57_LAND_IDLE,
# default 600).
proc land::idleLimit {} {
    if {[info exists ::env(TILE57_LAND_IDLE)] && [string is integer -strict $::env(TILE57_LAND_IDLE)]} {
        return $::env(TILE57_LAND_IDLE)
    }
    return 600
}

# The CPU seconds of the processes of the group PGID. On Linux from
# /proc: the kernel counts in hundredths, with the time of the children
# that ended (cutime, cstime); ps counts whole seconds there and leaves
# them out, so a check of many short processes looked idle. Elsewhere
# from ps: the form of the time is [[DD-]HH:]MM:SS[.CC]. -1 when neither
# works.
proc land::groupCpu {pgid} {
    if {[file exists /proc/self/stat]} {
        set ticks 0
        foreach stat [glob -nocomplain -directory /proc {[0-9]*/stat}] {
            if {[catch {set f [open $stat]; set line [read $f]; close $f}]} continue
            # The name of the process can have spaces: read after its ")".
            set v [string range $line [string last ")" $line]+2 end]
            if {[lindex $v 2] ne $pgid} continue
            foreach i {11 12 13 14} {incr ticks [lindex $v $i]}
        }
        return [expr {$ticks / 100.0}]
    }
    set sum 0
    if {[catch {exec ps -A -o pgid= -o time=} lines]} {return -1}
    foreach line [split $lines \n] {
        lassign $line g t
        if {$g ne $pgid} continue
        set days 0
        if {[regexp {^(\d+)-(.*)$} $t -> days t]} {}
        set secs 0.0
        foreach part [split $t :] {set secs [expr {$secs * 60 + [scan $part %f]}]}
        set sum [expr {$sum + $days * 86400 + $secs}]
    }
    return $sum
}

# Ends each process of the group PGID: TERM, and KILL after 5 s.
proc land::stopGroup {pgid} {
    catch {exec kill -TERM -- -$pgid}
    for {set i 0} {$i < 10} {incr i} {
        if {[catch {exec kill -0 -- -$pgid}]} return
        after 500
    }
    catch {exec kill -KILL -- -$pgid}
}

# Runs the shell SCRIPT of a check in a process group of its own, and
# gives its exit code as catch gives it (0 or 1). The file check.pgid in
# the folder of LOG (one folder for each land and dry run) names the group
# and the start time of its leader while it runs, so a later land in the
# folder ends the processes of a land that was stopped (stale). A check whose group
# uses no CPU time for [idleLimit] seconds is stopped, with a line in
# LOG. Without perl and ps (Windows), the check runs as before. The
# variable stop has the reason when the check did not run to its end, else "".
proc land::watched {script log} {
    variable stop ""
    if {[auto_execok perl] eq "" || [groupCpu 0] < 0 || $::tcl_platform(platform) eq "windows"} {
        set code [catch {exec sh -c $script} - opts]
        set stop [stopReason $opts]
        if {$::tcl_platform(platform) ne "windows"} {
            # Say it: a check with no watch looks like a check with one.
            set f [open $log a]; puts $f "land: no watch of this check (no perl, or no CPU time from /proc or ps)"; close $f
        }
        return $code
    }
    set pf [file join [file dirname $log] check.pgid]
    stale $pf
    # setpgrp makes the shell the leader of a new group: its pid is the
    # id of the group.
    set ch [open |[list perl -e {setpgrp(0, 0); exec @ARGV or die} sh -c $script] r]
    set pgid [pid $ch]
    set f [open $pf w]; puts $f [list $pgid [started $pgid]]; close $f
    fconfigure $ch -blocking 0
    set idle [idleLimit]
    set least [expr {[file exists /proc/self/stat] ? min(1.0, $idle / 10.0) : 0.0}]
    set last [groupCpu $pgid]
    set since [clock seconds]
    set stopped 0
    while {1} {
        read $ch
        if {[eof $ch]} break
        after 1000
        if {[clock seconds] - $since < 30 && $idle >= 30} continue
        set now [groupCpu $pgid]
        # The sum is of the processes that live now, so it falls when a
        # compiler ends: each change is work, of at least a tenth of the
        # limit and at most 1 s of CPU time since the last work, so a loop
        # with sleep in it still looks idle.
        # Elsewhere than Linux the time of an ended child is not in the sum, so
        # each change counts there.
        if {abs($now - $last) >= $least && $now != $last} {
            set last $now
            set since [clock seconds]
        } elseif {[clock seconds] - $since >= $idle} {
            set stopped 1
            stopGroup $pgid
            break
        }
    }
    fconfigure $ch -blocking 1
    set code [catch {close $ch} - opts]
    # A process of the group that outlived the shell ends with it.
    stopGroup $pgid
    file delete $pf
    if {$stopped} {
        set f [open $log a]
        puts $f "land: the check used no CPU time for $idle s: stopped"
        close $f
        set stop "used no CPU time for $idle s"
        return 1
    }
    set stop [stopReason $opts]
    return $code
}

# The start time of the process PID, as ps gives it, or "".
proc land::started {pid} {
    if {[catch {exec ps -o lstart= -p $pid} t]} {return ""}
    string trim $t
}

# Ends the group of a check of a land that was stopped: the file PF names
# it. Only when its leader is the same process (the same start time): the
# id can belong to another process now.
proc land::stale {pf} {
    if {![file exists $pf]} return
    set f [open $pf]; set line [string trim [read $f]]; close $f
    lassign $line g at
    if {[string is integer -strict $g] && $g > 1 && $at ne "" && [started $g] eq $at} {
        puts "land: end the processes of a stopped check (group $g)"
        stopGroup $g
    }
    file delete $pf
}

# Why the last check says nothing about the code: it stopped or did not
# start, or its log shows a fault of the host. "" for a failure of the code.
proc land::Fault {log} {
    variable stop
    if {$stop ne ""} {return $stop}
    infraFault $log
}

# Runs the checks in the worktree, one line for each. Gives a list of
# {name state seconds note}.
# The lines of the log of a failed check that name a red test, at most
# 20: a test of Zig ("error: 'NAME' failed:"), of tcltest ("==== NAME
# FAILED"), and a line that starts with FAIL, as tools/symbology/test
# writes. The note of a failed check is only the last line of its log,
# and the log stays on the machine of the job, so the job log names the
# tests with these lines.
proc land::redTests {log} {
    if {[catch {open $log} f]} {return {}}
    set lines [split [read $f] \n]
    close $f
    set out {}
    foreach l $lines {
        if {![regexp {^error: '.+' failed:$|^==== .+ FAILED$|^FAIL\M} $l]} continue
        if {[llength $out] == 20} {lappend out "and more"; break}
        lappend out [string range $l 0 159]
    }
    return $out
}

proc land::runChecks {wt names logs} {
    variable checks
    file mkdir $logs
    set cache [cacheDir]
    set env "ZIG=[shq [zig]] ZIG_LOCAL_CACHE_DIR=[shq $cache]"
    set out {}
    foreach n $names {
        lassign [dict get $checks $n] needs command gb
        set wrap [wrap [expr {$gb eq "" ? 6 : $gb}]]
        set usesZig [string match {*$ZIG*} $command]
        if {[fake] ne ""} {set needs {}; set command "sleep [fake]"}
        set miss [lmap p $needs {if {[auto_execok $p] ne ""} continue; set p}]
        if {[llength $miss]} {
            lappend out [list $n skip 0 "no [join $miss {, }] on the PATH"]
            puts [format "skip  %-6s no %s on the PATH" $n [join $miss {, }]]
            continue
        }
        switch [fakeFail $n] {
            fail {set command "sleep [fake]; echo 'fake failure'; exit 1"}
            infra {set command "sleep [fake]; echo 'error: failed to spawn configure script'; exit 1"}
            # Not $$: systemd-run of systemd 254 and later makes it $.
            stop {set command "sleep [fake]; sh -c 'kill -TERM \$PPID'; sleep 5"}
            nostart {set command "tile57-no-such-program"}
        }
        set log [file join $logs $n.log]
        set t0 [clock seconds]
        set code [watched "cd [shq $wt] && env $env $wrap sh -c [shq $command] > [shq $log] 2>&1" $log]
        # A cache with a manifest of an output that went fails each build
        # until the manifest goes, whatever took the output: the lander
        # empties the manifests once and runs the check again.
        if {$code && [set fault [cacheFault $log]] ne ""} {
            puts [format "cache %-6s %s: empty the manifests of the Zig cache, and run it again" $n $fault]
            flush stdout
            emptyManifests $cache
            set code [watched "cd [shq $wt] && env $env $wrap sh -c [shq $command] > [shq $log] 2>&1" $log]
        }
        set infra [expr {$code ? [Fault $log] : ""}]
        # A second run of a check with no CPU time takes the whole limit again.
        if {$infra ne "" && ![string match "used no CPU time*" $infra]} {
            puts [format "infra %-6s %s: run again" $n $infra]
            flush stdout
            set code [watched "cd [shq $wt] && env $env $wrap sh -c [shq $command] > [shq $log] 2>&1" $log]
            set infra [expr {$code ? [Fault $log] : ""}]
        }
        if {$code && $infra eq "" && $usesZig} {set infra [zigFault]}
        set secs [expr {[clock seconds] - $t0}]
        set state [expr {$code ? ($infra ne "" ? "infra" : "fail") : "ok"}]
        set note ""
        if {$infra ne ""} {
            set note $infra
        } elseif {$code} {
            # The last line of the log says why.
            set f [open $log]
            set lines [split [string trimright [read $f]] \n]
            close $f
            set note [string range [lindex $lines end] 0 119]
        }
        puts [format "%-5s %-6s %4d s  %s" $state $n $secs $note]
        if {$state eq "fail"} {foreach l [redTests $log] {puts "      $l"}}
        flush stdout
        lappend out [list $n $state $secs $note]
    }
    return $out
}

# The states of the checks `names` on main at the commit `base`, as a
# dict: name -> ok, fail, or skip. The file states-BASE.tsv of `dir` keeps
# the states, so each check runs at most once for each commit of main. The
# files main-BASE.tsv of an older lander can have "fail" for a check that was
# stopped, so they are deleted.
proc land::onMain {dir base names tag} {
    set f [file join $dir states-$base.tsv]
    file delete {*}[glob -nocomplain -directory $dir main-*.tsv]
    # Keep the states of the 50 newest commits of main.
    set old [lsort -index 0 -integer -decreasing [lmap g [glob -nocomplain -directory $dir states-*.tsv] {list [file mtime $g] $g}]]
    foreach e [lrange $old 50 end] {file delete [lindex $e 1]}
    set known [dict create]
    if {[file exists $f]} {
        set ch [open $f]
        foreach line [split [read $ch] \n] {if {[llength $line] == 2} {dict set known {*}$line}}
        close $ch
    }
    set todo [lmap n $names {if {[dict exists $known $n]} continue; set n}]
    if {[llength $todo]} {
        set run $todo
        set wt [file join [workRoot] tile57-$tag-main]
        if {[file exists $wt]} {catch {git worktree remove --force $wt}; file delete -force $wt}
        git worktree prune
        git worktree add -q --detach $wt $base
        submodules $wt
        puts "land: run [join $todo {, }] on main [string range $base 0 9]"
        foreach r [runChecks $wt $run [file join $dir logs-$tag-main]] {
            lassign $r n state
            # An infra fault says nothing about main: keep no state.
            if {$n in $todo && $state eq "infra"} {
                puts "land: $n did not run to its end on main ([lindex $r 3]): its state there is not known"
            }
            if {$n ni $todo || $state eq "infra"} continue
            dict set known $n $state
            set ch [open $f a]; puts $ch [list $n $state]; close $ch
        }
        catch {git worktree remove --force $wt}
    }
    dict filter $known key {*}$names
}

# The checks in `rows` that stop a land. `onMain` has the ones that fail on main too.
proc land::stoppers {rows onMain} {
    variable must
    lmap r $rows {
        lassign $r n state
        if {$state ne "fail" || ($n in $onMain && $n ni $must)} continue
        set n
    }
}

# Why the land failed, with what helps
proc land::failedWords {rows onMain {logs ""}} {
    set bad [stoppers $rows $onMain]
    set both [lmap n $bad {if {$n ni $onMain} continue; set n}]
    set text "the checks failed ([join $bad {, }][expr {$logs eq "" ? "" : "; logs: $logs"}])"
    if {[llength $both]} {append text ". [join $both {, }] fails on main too: only a branch that makes it pass can land"}
    return $text
}

proc land::table {rows} {
    set t "| Check | State | Time |\n|---|---|---|\n"
    foreach r $rows {
        lassign $r n state secs note
        append t "| $n | $state[expr {$note eq "" ? "" : ": $note"}] | $secs s |\n"
    }
    return $t
}

# The size of the Zig cache that starts a prune, in GB.
proc land::pruneLimit {} {
    if {[info exists ::env(TILE57_LAND_PRUNE_GB)] && [string is integer -strict $::env(TILE57_LAND_PRUNE_GB)]} {
        return $::env(TILE57_LAND_PRUNE_GB)
    }
    return 30
}

# The live runs other than this one: the tickets of the queue and the
# locks of the dry runs whose process on this host is alive. Gives a
# list of their entries.
proc land::others {dir} {
    set out {}
    set files [concat [glob -nocomplain -directory [file join $dir queue] *] \
        [glob -nocomplain -directory $dir dry-*.lock]]
    foreach f $files {
        lassign [readEntry $f] pid host
        if {$pid eq [pid] && $host eq [info hostname]} continue
        # A run on another host may be live; count it.
        if {$host ne [info hostname] || [alive $pid]} {lappend out [readEntry $f]}
    }
    return $out
}

# Deletes the whole Zig cache when it is larger than `limit` GB. The
# cache of Zig cannot be pruned in part: a manifest in h/ points to its
# folders in o/, and a build that finds the manifest but not the folder
# fails. The mtime of an o/ folder also gives the time it was made, not
# the time of its last use. So the prune deletes all of the cache, only
# when no other run is live, under the lock prune.lock.
proc land::prune {dir cache limit} {
    set lock [file join $dir prune.lock]
    # A prune that stopped between its rename and its delete left the old
    # cache beside the new one.
    if {[llength [glob -nocomplain -directory [file dirname $cache] -- "[file tail $cache].old-*"]] && [tryLock $lock prune]} {
        try {dropOld $cache} finally {file delete -force $lock}
    }
    if {[catch {exec du -sm $cache/} du] || [lindex $du 0] <= $limit * 1024} return
    set total [lindex $du 0]
    if {![tryLock $lock prune]} {puts "land: another prune runs: no prune"; return}
    try {
        # A dry run that started before the lock is in the list now.
        set live [others $dir]
        if {[llength $live]} {
            puts "land: the Zig cache has $total MB, but [llength $live] other runs are live: no prune"
            return
        }
        # The rename is one step. A build of an agent that shares the cache
        # and runs now keeps the folders it opened, and its manifests go
        # with them: none of them names an output of the new cache.
        set old $cache.old-[pid]
        file rename $cache $old
        file mkdir $cache
        file delete -force $old
        puts "land: deleted the Zig cache $cache ($total MB, limit $limit GB)"
    } finally {
        file delete -force $lock
    }
}

# Waits while a prune of the cache runs.
proc land::waitPrune {dir} {
    set lock [file join $dir prune.lock]
    set said 0
    while {[file exists $lock]} {
        lassign [readEntry $lock] pid host
        if {$host eq [info hostname] && ![alive $pid]} {file delete -force $lock; break}
        if {!$said} {puts "land: wait for the prune of the Zig cache"; set said 1}
        after [pause]
    }
}

# The issues that the commits base..head name: number -> 1 when a commit
# closes it, else 0.
proc land::issues {base head} {
    set out [dict create]
    set text [git log --format=%B $base..$head]
    # The list of a merge names the titles of other commits.
    regsub -all -line {^- [0-9a-f]{7,40} .*$} $text "" text
    foreach {- verb n} [regexp -all -inline -nocase {\m(close[sd]?|fix(?:e[sd])?|resolve[sd]?|refs?|part of)\s+#(\d+)\M} $text] {
        set closes [regexp -nocase {^(close|fix|resolve)} $verb]
        if {![dict exists $out $n] || $closes} {dict set out $n $closes}
    }
    return $out
}

# Posts `text` on each issue, and closes the issues that a commit closes
# when `close` is 1. A dry run posts nothing.
proc land::tell {dir issues text close} {
    if {$::land::quiet || [fake] ne "" || [dict size $issues] == 0} return
    variable repo
    set f [file join $dir comment.md]
    set ch [open $f w]
    puts -nonewline $ch $text
    close $ch
    dict for {n closes} $issues {
        if {[catch {exec gh issue comment $n -R $repo --body-file $f} err]} {puts "land: no comment on #$n: $err"}
        if {$close && $closes} {catch {exec gh issue close $n -R $repo}}
    }
    file delete $f
}

# The tips that never land: the first word of each line of
# tools/land-hold.txt on main. Old branches that wait for their author.
# Records a failed tip COMMIT in the file failed of the folder DIR of the
# state, so that no pass takes it again, and its reason WHY in the file
# why, for -waiting: one line, the newest last.
proc land::failedAt {dir commit why} {
    set ch [open [file join $dir failed] a]; puts $ch $commit; close $ch
    set ch [open [file join $dir why] a]
    puts $ch "$commit [string range [string map {\n { } \r { }} $why] 0 299]"
    close $ch
}

# The branches land/NAME that wait for their authors: a tip in the file
# failed that tools/land-hold.txt does not hold and main does not have.
# Gives a list of {NAME SHA WHY}, oldest first; WHY is the newest reason
# of the file why for the tip, else "". A pass skips such a tip with no
# word, so the workflow Land goes red on this list (-waiting).
proc land::waiting {} {
    set dir [file join [gitdir] tile57-land]
    set failed {}
    if {[file exists [file join $dir failed]]} {set ch [open [file join $dir failed]]; set failed [split [read $ch] \n]; close $ch}
    set why [dict create]
    if {[file exists [file join $dir why]]} {
        set ch [open [file join $dir why]]
        foreach l [split [read $ch] \n] {if {[regexp {^([0-9a-f]{40}) (.*)$} $l -> c w]} {dict set why $c $w}}
        close $ch
    }
    set hold [held]
    set out {}
    set lines [git for-each-ref --sort=committerdate {--format=%(refname:lstrip=3) %(objectname)} refs/remotes/origin/land]
    foreach {name sha} [split $lines " \n"] {
        if {$name eq "" || $sha ni $failed || $sha in $hold} continue
        if {![catch {git merge-base --is-ancestor $sha origin/main}]} continue
        lappend out [list $name $sha [expr {[dict exists $why $sha] ? [dict get $why $sha] : ""}]]
    }
    return $out
}

proc land::held {} {
    if {[catch {git show origin/main:tools/land-hold.txt} text]} {return {}}
    set out {}
    foreach line [split $text \n] {
        set w [lindex [split [string trim $line]] 0]
        if {[regexp {^[0-9a-f]{40}$} $w]} {lappend out $w}
    }
    return $out
}

# The freeze of main: the commit of the branch land-freeze of origin,
# else "". The workflow Main check (.github/workflows/main-check.yml)
# makes the branch at the first commit of main where a check of main
# fails, and deletes it when main passes again. In a freeze only a branch
# land/fix-* lands: the repair.
proc land::frozen {} {
    if {[catch {git ls-remote origin refs/heads/land-freeze} line]} {return ""}
    set w [lindex $line 0]
    expr {[regexp {^[0-9a-f]{40}$} $w] ? $w : ""}
}

# 1 when the branch NAME lands in a freeze.
proc land::repair {name} {string match land/fix-* $name}

# The id of a run whose full CHECK has not finished, or "" when none runs,
# or "unknown" when GitHub cannot be asked. The publish job (it has the
# rights) calls it before it lands a code branch of the fast lane: while a
# full check runs, a code land moves main under it and throws its stack
# away. The own run counts, because the fast and full lanes are jobs of the
# same run: the fast lane publishes while its own full check still runs. It
# asks for the newest runs of Land and reads their jobs, not the runs by
# status, since a run can hold a live job before its own status turns (a
# pending job was seen on 51518975502). A test sets TILE57_LAND_FULL. Off
# GitHub, or with no gh, it returns "", so a hand run lands as before. An
# error, or a token that cannot read the runs, returns "unknown", and the
# publish holds the code (fail closed): a code branch is then only slower,
# never a lost stack.
proc land::fullInFlight {} {
    variable repo
    if {[info exists ::env(TILE57_LAND_FULL)]} {return [expr {$::env(TILE57_LAND_FULL) ne "0" ? "test" : ""}]}
    if {![info exists ::env(GITHUB_ACTIONS)] || [auto_execok gh] eq ""} {return ""}
    if {[catch {
        set runs [exec gh api "repos/$repo/actions/workflows/land.yml/runs?per_page=15" \
            --jq {.workflow_runs[] | select(.status != "completed") | .id}]
        set hit ""
        foreach id [split $runs \n] {
            if {$id eq ""} continue
            # The full check job is "Check ... (full runs)"; the publish job
            # "Push and comment (full runs)" is not it. A job that has not
            # finished (in_progress, queued, pending, ...) is live.
            set live [exec gh api "repos/$repo/actions/runs/$id/jobs" \
                --jq {.jobs[] | select(.status != "completed") | .name}]
            foreach name [split $live \n] {if {[string match {Check *(full runs)} $name]} {set hit $id}}
        }
        set hit
    } res]} {
        puts "land: cannot tell if a full run is in flight ($res): hold the code (fail closed)"
        return unknown
    }
    return $hit
}

# The branches that a full run made wait, one name a line, in the state
# folder DIR. The publish job of a fast run appends a code branch here when
# a full run is in flight; the watch of the check job gives each to the
# next full run (land::main), and drops the ones that have landed. The list
# rides the state file, as `failed` does: when it is lost the branch is
# only treated as new, which is safe.
proc land::deferred {dir} {
    set path [file join $dir deferred]
    if {![file exists $path]} {return {}}
    set ch [open $path]; set names [split [read $ch] \n]; close $ch
    return [lsort -unique [lmap n $names {if {$n eq ""} continue; set n}]]
}

# What main moved under a full check: a two-element list {FILES TREE}, where
# FILES are the files that differ and TREE is the merged tree they were read
# from, or {code {}} when the result must not be taken. It merges ITEMS on
# the checked base BASE (whose merge must reproduce the tree TREE) and on the
# current main, and compares. It returns code when a merge or the tree check
# fails, when nothing moved, or when a moved file selects a check that is not
# a text check. It runs only git (merge, diff): no code of a branch, so the
# publish job may call it. The merge on BASE reproduces the checked tree in
# this clone (the check made it on another machine), so the diff has the
# object. The caller re-checks on the very TREE this compared, since main can
# move again between this merge and the caller's.
proc land::moved {items base tree} {
    variable textChecks
    if {$base eq "" || $tree eq "" || ![llength $items]} {return {code {}}}
    set wtb [file join [workRoot] tile57-base]
    set ok [expr {![catch {prepare $wtb $items 0 $base}] && ![catch {exec git -C $wtb rev-parse HEAD^{tree}} rt] && $rt eq $tree}]
    catch {git worktree remove --force $wtb}
    if {!$ok} {return {code {}}}
    set wtm [file join [workRoot] tile57-textmove]
    if {[catch {prepare $wtm $items 0}] || [catch {exec git -C $wtm rev-parse HEAD^{tree}} mt] ||
            [catch {split [exec git -C $wtm diff --name-only $tree $mt] \n} files]} {
        catch {git worktree remove --force $wtm}
        return {code {}}
    }
    catch {git worktree remove --force $wtm}
    set files [lmap f $files {if {$f eq ""} continue; set f}]
    if {![llength $files] || [llength [lmap n [plan $files 0] {if {$n in $textChecks} continue; set n}]]} {return {code {}}}
    return [list $files $mt]
}

# Half 1, the publish job. A passed full result whose publish found main
# moved. If main moved only in files that select text checks, the long
# checks of the full run still hold for the code, so the result is not
# thrown away: it leaves a request in DIR/recheck for the check job to
# re-run the text checks on the new tree (land::recheck) and returns 1. A
# code move, or a merge that fails, returns 0 and the result is stale as
# before. If a request for this stack is already waiting it is left as it
# is, so its remaining tries are not reset. Safety never rests on this: the
# publish still fetches the tips, remakes the merge, and checks the tree and
# the signatures itself.
proc land::textMove {dir items base tree rows onmain secs tries} {
    if {[lindex [moved $items $base $tree] 0] eq "code"} {return 0}
    file mkdir [file join $dir recheck]
    set f [file join $dir recheck [regsub -all {[^A-Za-z0-9._-]} [dict get [lindex $items 0] branch] -].req]
    if {[file exists $f]} {return 1}
    set req [dict create stack [lmap it $items {list [dict get $it branch] [dict get $it commit]}] \
        base $base tree $tree rows $rows onMain $onmain secs $secs tries $tries]
    set ch [open $f w]; puts $ch $req; close $ch
    return 1
}

# Half 1, the check job (no rights). It serves the requests that a text move
# of main left in DIR/recheck (land::textMove). For each it looks AGAIN what
# moved, now, against the checked tree: a stack of code that landed between
# the publish and here makes it "code", and the request is dropped so the
# stack runs again in full. Else it re-runs the text checks of the full run
# and of the files that moved, on the new tree, keeps the other rows, and
# hands a passed full result to the publish. A red or infra re-check never
# fails the branch: it only begins again, bounded by the tries in the
# request. The publish takes the request out when it lands or fails the
# stack.
proc land::recheck {dir o} {
    variable textChecks
    foreach f [lsort [glob -nocomplain -directory [file join $dir recheck] *.req]] {
        if {$::land::handed} return
        set ch [open $f]; set req [read $ch]; close $ch
        if {[catch {dict size $req}] || ![dict exists $req stack] || ![dict exists $req base] ||
                ![dict exists $req tree] || ![dict exists $req rows]} {file delete -force $f; continue}
        set tries [expr {[dict exists $req tries] && [string is integer -strict [dict get $req tries]] ? [dict get $req tries] : 0}]
        if {$tries <= 0} {file delete -force $f; continue}
        # Every attempt costs one try, whatever its outcome, so a run of
        # moves cannot loop for ever. The decrement is written now; a terminal
        # path below removes the whole request instead.
        dict set req tries [expr {$tries - 1}]
        set ch [open $f w]; puts $ch $req; close $ch
        set left [expr {$tries - 1}]
        set items {}
        set stale 0
        foreach p [dict get $req stack] {
            lassign $p n c
            if {[catch {resolve $n} it] || [dict get $it commit] ne $c} {set stale 1; break}
            lappend items $it
        }
        if {$stale || ![llength $items]} {file delete -force $f; continue}
        lassign [moved $items [dict get $req base] [dict get $req tree]] files mt
        if {$files eq "code"} {file delete -force $f; continue}
        set wt [file join [workRoot] tile57-recheck]
        if {[catch {prepare $wt $items 0} base]} {catch {git worktree remove --force $wt}; continue}
        set tree [exec git -C $wt rev-parse HEAD^{tree}]
        # The seconds-wide race: main can move again between the merge that
        # `moved` compared and this one. Go on only on that very tree; else
        # begin again, so no untested code rides in.
        if {$tree ne $mt} {
            catch {git worktree remove --force $wt}
            puts "land: [dict get [lindex $items 0] branch]: main moved again during the re-check: begin again ($left left)"
            continue
        }
        set rows [dict get $req rows]
        set onmain [expr {[dict exists $req onMain] ? [dict get $req onMain] : {}}]
        set toRun [lsort -unique [concat \
            [lmap r $rows {if {[lindex $r 0] ni $textChecks} continue; lindex $r 0}] \
            [lmap n [plan $files 0] {if {$n ni $textChecks} continue; set n}]]]
        set fresh [runChecks $wt $toRun [file join $dir logs-recheck]]
        catch {git worktree remove --force $wt}
        # Keep the full run's rows, replace each with its fresh result, and add
        # the fresh checks the full run did not have, so no verdict is lost.
        set newRows {}
        set seen {}
        foreach r $rows {
            set hit [lsearch -index 0 -inline $fresh [lindex $r 0]]
            if {$hit ne ""} {set r $hit}
            lappend newRows $r; lappend seen [lindex $r 0]
        }
        foreach r $fresh {if {[lindex $r 0] ni $seen} {lappend newRows $r}}
        # A fail that main carries too (onMain) is not the branch's fault, as
        # in the publish; any other fail or infra only begins again.
        set bad 0
        foreach r $newRows {if {[lindex $r 1] eq "infra"} {set bad 1}}
        if {$bad || [llength [stoppers $newRows $onmain]]} {puts "land: [dict get [lindex $items 0] branch]: a text check is red on the new main: begin again ($left left)"; continue}
        set lead [lindex $items 0]
        set h [dict create name [dict get $lead branch] commit [dict get $lead commit] base $base \
            tree $tree result passed rows $newRows onMain $onmain \
            secs [expr {[dict exists $req secs] ? [dict get $req secs] : 0}] path full]
        if {[llength $items] > 1} {dict set h stack [lmap it $items {list [dict get $it branch] [dict get $it commit]}]}
        file mkdir $::land::handoff
        set out [open [file join $::land::handoff [regsub -all {[^A-Za-z0-9._-]} [dict get $lead branch] -].land] w]
        puts $out $h; close $out
        set ::land::handed 1
        puts "land: [dict get $lead branch]: the text re-check on the new main passed (handed to the publish job)"
    }
}

# Takes the re-check request of the stack led by NAME out of the state, when
# the publish lands or fails it (so the request does not outlive its stack).
proc land::dropReq {state name} {
    catch {file delete -force [file join $state recheck [regsub -all {[^A-Za-z0-9._-]} $name -].req]}
}

# The publish job of the workflow Land: it has the rights, and runs no
# code of a branch. For each result of the check job in DIR it believes
# only the states of the checks: it fetches the tip itself, makes the
# merge itself, and pushes only when the tip is the tip of land/NAME and
# not held, main is still the base, each commit has a valid signature, and
# the tree is the checked tree. A
# failure gets its comment and goes into the file failed.
# Deletes each branch land/NAME of origin whose tip the commit SHA of main
# has in it. Such a branch was below the branch that landed: the watch
# checks only the top of a chain (land::main), and the fast-forward to the
# top brought the commits of each one below it to main, with the comments
# on their issues. A tip that this clone does not have is not in SHA, and
# its branch stays. The lease deletes a branch only at the tip that was
# compared. A branch whose tip main had already at BASE, before this land,
# stays too, with a line: an old branch goes only when the owner says so.
proc land::below {base sha} {
    if {[catch {git ls-remote --heads origin refs/heads/land/*} ls]} return
    foreach l [split $ls \n] {
        if {![regexp {^([0-9a-f]{40})\s+refs/heads/(land/[A-Za-z0-9._/-]+)$} $l - tip n]} continue
        if {[catch {git merge-base --is-ancestor $tip $sha}]} continue
        if {![catch {git merge-base --is-ancestor $tip $base}]} {
            puts "land: $n stays: main had its tip [string range $tip 0 9] before this land"
            continue
        }
        if {![catch {git push -q --force-with-lease=refs/heads/$n:$tip origin --delete $n}]} {
            puts "land: $n landed with it: main has its tip [string range $tip 0 9]"
        }
    }
}

# The results in the folder DIR of the publish job, as a list of
# {LABEL RESULT}. A file with no key part is a whole result, as a check
# job with no -part writes it. The files of the parts of one branch become
# one result, with the rows of each part:
#
# - one part that did not pass gives its result, so the branch fails;
# - else each part of land::partNames must be there, and all for the same
#   tip, the same main, the same tree, and the same stack. A part that is
#   missing, or a part that saw another tip or tree, gives no result, so
#   nothing lands and nothing is recorded: the next pass checks again.
#
# The files come from the jobs that run the code of a branch, so a file
# that does not have the form of a result is left out here.
proc land::results {dir} {
    variable checks
    set out {}
    set got {}
    set twice {}
    foreach f [lsort [glob -nocomplain -directory $dir *.land]] {
        set ch [open $f]; set h [read $ch]; close $ch
        if {[catch {dict size $h}] || ![dict exists $h name] || ![dict exists $h commit] || ![dict exists $h base] || \
                ![dict exists $h tree] || ![dict exists $h result] || ![dict exists $h rows] ||
                [catch {foreach r [dict get $h rows] {llength $r}}]} {
            puts "land: [file tail $f]: not a result"; continue
        }
        if {![dict exists $h part]} {lappend out [list [file tail $f] $h]; continue}
        set p [dict get $h part]
        set name [dict get $h name]
        if {$p ni [partNames]} {puts "land: [file tail $f]: not a result"; continue}
        if {[dict exists $got $name $p]} {lappend twice $name; continue}
        dict set got $name $p $h
    }
    dict for {name byPart} $got {
        if {$name in $twice} {puts "land: $name: two results of one part: nothing lands"; continue}
        set hs [lmap p [partNames] {if {![dict exists $byPart $p]} continue; dict get $byPart $p}]
        set first [lindex $hs 0]
        if {[llength [lmap h $hs {if {[dict get $h commit] eq [dict get $first commit]} continue; set h}]]} {
            puts "land: $name: the parts checked different tips: nothing lands"; continue
        }
        set bad [lmap h $hs {if {[dict get $h result] eq "passed"} continue; set h}]
        if {[llength $bad]} {
            set one [lindex $bad 0]
        } else {
            set miss [lmap p [partNames] {if {[dict exists $byPart $p]} continue; set p}]
            if {[llength $miss]} {puts "land: $name: no result of the part [join $miss {, }]: nothing lands"; continue}
            set same 1
            foreach h $hs {
                foreach k {base tree stack path} {
                    if {[dict exists $h $k] != [dict exists $first $k] ||
                            ([dict exists $h $k] && [dict get $h $k] ne [dict get $first $k])} {set same 0}
                }
            }
            if {!$same} {puts "land: $name: the parts checked different trees: nothing lands"; continue}
            set one $first
        }
        # The rows of each part, in the order of the table checks, and the
        # longest of the times: the jobs ran side by side.
        set rows {}
        set onMain {}
        set secs 0
        foreach n [dict keys $checks] {
            foreach h $hs {
                foreach r [dict get $h rows] {if {[lindex $r 0] eq $n} {lappend rows $r}}
            }
        }
        foreach h $hs {
            if {[dict exists $h onMain] && ![catch {llength [dict get $h onMain]}]} {lappend onMain {*}[dict get $h onMain]}
            if {[dict exists $h secs] && [string is integer -strict [dict get $h secs]] && [dict get $h secs] > $secs} {set secs [dict get $h secs]}
        }
        dict set one rows $rows
        dict set one onMain $onMain
        dict set one secs $secs
        dict unset one part
        lappend out [list $name $one]
    }
    return $out
}

proc land::publish {dir} {
    variable checks
    set state [file join [gitdir] tile57-land]
    file mkdir $state
    # The publish saves state, the check job does not, so a re-check request
    # whose branch has landed or gone can come back in the check job and never
    # die there. Drop it here, where the delete sticks. (Harmless even if one
    # lingers: the full lane lands the branch and dropReq ends it.)
    if {![catch {git ls-remote --heads origin refs/heads/land/*} ls]} {
        set live [lmap l [split $ls \n] {if {$l eq ""} continue; regsub {^.*refs/heads/} $l {}}]
        foreach rf [glob -nocomplain -directory [file join $state recheck] *.req] {
            if {[catch {set c [open $rf]; set rq [read $c]; close $c}] || [catch {dict get $rq stack} st] ||
                    [lindex [lindex $st 0] 0] ni $live} {file delete -force $rf}
        }
    }
    foreach res [results $dir] {
        lassign $res label h
        # Only the named keys: the file comes from the job that runs the
        # code of a branch, so its keys never become variables.
        foreach k {name commit base tree result rows} {set $k [dict get $h $k]}
        # A stack: the list of {NAME COMMIT} of its branches, in order. The
        # first is the name and the commit of the result.
        set pairs [list [list $name $commit]]
        if {[dict exists $h stack]} {
            set pairs {}
            if {[catch {foreach p [dict get $h stack] {lassign $p n c; lappend pairs [list $n $c]}}] || ![llength $pairs] ||
                    [lindex $pairs 0] ne [list $name $commit] || $result ne "passed"} {
                puts "land: $label: not a result"; continue
            }
        }
        set form 1
        foreach p $pairs {
            lassign $p n c
            if {![regexp {^land/[A-Za-z0-9._/-]+$} $n] || [string match */../* /$n/] || ![regexp {^[0-9a-f]{40}$} $c]} {set form 0}
        }
        if {!$form || ($base ne "" && ![regexp {^[0-9a-f]{40}$} $base]) || ($tree ne "" && ![regexp {^[0-9a-f]{40}$} $tree]) ||
                $result ni {passed failed infra conflict moved behind}} {
            puts "land: $label: not a result"; continue
        }
        # The rows, with the names of the checks and the states only.
        set good {}
        if {[catch {
            foreach r $rows {
                lassign $r n st secs
                if {![dict exists $checks $n] || $st ni {ok fail infra skip} || ![string is integer -strict $secs]} continue
                lappend good [list $n $st $secs ""]
            }
        }]} {set good {}}
        set rows $good
        set onMain [expr {[dict exists $h onMain] ? [lmap n [dict get $h onMain] {if {![dict exists $checks $n]} continue; set n}] : {}}]
        git fetch -q origin +refs/heads/main:refs/remotes/origin/main {*}[lmap p $pairs {set n [lindex $p 0]; string cat +refs/heads/$n:refs/remotes/origin/$n}]
        set items {}
        set why ""
        foreach p $pairs {
            lassign $p n c
            if {[catch {git rev-parse refs/remotes/origin/$n} tip] || $tip ne $c} {set why "$n: a new tip since the check"; break}
            if {$c in [held]} {set why "$n: held"; break}
            lappend items [dict create ref $n branch $n commit $c]
        }
        if {$why ne ""} {puts "land: $why"; continue}
        # A freeze that came during the checks: the result waits.
        set ice [frozen]
        if {$ice ne "" && $result eq "passed" && [llength [lmap it $items {if {[repair [dict get $it branch]]} continue; set it}]]} {
            puts "land: $name: main is frozen at [string range $ice 0 9]: it waits"
            continue
        }
        set nums [issues [git merge-base $commit [git rev-parse origin/main]] $commit]
        set ::land::quiet 0
        if {$result eq "passed"} {
            # A full check runs a stack against its base for up to half an
            # hour. A code land of the fast lane now moves main under it and
            # throws its stack away. So while a full check is in flight the
            # fast lane hands off only text: a code branch waits, and goes
            # with the next full run (land::deferred, picked up in
            # land::main) with the full checks of its area. Text is safe: it
            # selects no check the full run has not run on the same files.
            if {[dict exists $h path] && [dict get $h path] eq "fast"} {
                set holder [fullInFlight]
                if {$holder ne ""} {
                    puts "land: $name: a full check is in flight (run $holder): the fast code land waits for the next full run"
                    set ch [open [file join $state deferred] a]
                    foreach it $items {puts $ch [dict get $it branch]}
                    close $ch
                    continue
                }
            }
            if {[git rev-parse origin/main] ne $base} {
                # Half 1: a text move of main does not throw a full result
                # away. A code move is stale as before.
                if {[dict exists $h path] && [dict get $h path] eq "full" &&
                        [textMove $state $items $base $tree $rows $onMain \
                            [expr {[dict exists $h secs] ? [dict get $h secs] : 0}] 3]} {
                    puts "land: $name: main moved by text since the check: a text re-check is queued"
                    continue
                }
                puts "land: $name: main moved since the check"; continue
            }
            if {[llength [stoppers $rows $onMain]] || ![llength $rows]} {puts "land: $name: the rows do not pass"; continue}
            set wt [file join [workRoot] tile57-publish]
            if {[catch {prepare $wt $items 0} at] || $at ne $base} {puts "land: $name: the merge failed"; continue}
            if {[exec git -C $wt rev-parse HEAD^{tree}] ne $tree} {
                puts "land: $name: the tree differs from the checked tree"
                catch {git worktree remove --force $wt}
                continue
            }
            if {[catch {concat {*}[lmap it $items {unsigned $base [dict get $it commit]}]} odd]} {
                puts "land: $name: $odd: the next pass"
                catch {git worktree remove --force $wt}
                continue
            }
            if {[llength $odd]} {
                catch {git worktree remove --force $wt}
                set why [unsignedWords $odd]
                foreach it $items {
                    set c [dict get $it commit]
                    if {![llength [unsigned $base $c]]} continue
                    tell $state [issues $base $c] "The land of `[dict get $it branch]` ([string range $c 0 9]) failed: $why." 0
                    failedAt $state $c $why
                }
                puts "land: $name: $why"
                dropReq $state $name
                continue
            }
            set odd [concat {*}[lmap it $items {unlisted $base [dict get $it commit]}]]
            if {[llength $odd]} {
                catch {git worktree remove --force $wt}
                set why [unlistedWords $odd]
                foreach it $items {
                    set c [dict get $it commit]
                    if {![llength [unlisted $base $c]]} continue
                    tell $state [issues $base $c] "The land of `[dict get $it branch]` ([string range $c 0 9]) failed: $why." 0
                    failedAt $state $c $why
                }
                puts "land: $name: $why"
                dropReq $state $name
                continue
            }
            # The lock, right before the push: this code comes from main, so a
            # branch cannot take it out.
            set lock [locked $base [exec git -C $wt rev-parse HEAD]]
            if {[llength $lock]} {
                catch {git worktree remove --force $wt}
                set why "it changes [join [lmap f $lock {string cat `$f`}] {, }]. A change of the guard of the lander (`.github/`, `tools/land.tcl`, `handoff/`, `zig-out/`, `.dev/`, `dev`, `dev.cmd`, `tools/dev.tcl`, `tools/dev/`) lands only by hand, after a read for security"
                foreach it $items {
                    set c [dict get $it commit]
                    tell $state [issues $base $c] "The land of `[dict get $it branch]` ([string range $c 0 9]) stopped: $why." 0
                    failedAt $state $c $why
                }
                puts "land: $name: $why"
                dropReq $state $name
                continue
            }
            if {[catch {merged $wt $items $base} sha opts]} {
                puts "land: $name: no merge: $sha"
                catch {git worktree remove --force $wt}
                # A lasting fault: the author hears of it, and no full run
                # begins again for nothing.
                if {[dict get $opts -errorcode] eq {LAND MERGE}} {
                    foreach it $items {
                        set c [dict get $it commit]
                        tell $state [issues $base $c] "The land of `[dict get $it branch]` ([string range $c 0 9]) failed: $sha." 0
                        failedAt $state $c $sha
                    }
                    dropReq $state $name
                }
                continue
            }
            if {[catch {exec -ignorestderr git -C $wt push -q origin $sha:refs/heads/main} err]} {
                puts "land: the push failed: $err"
                catch {git worktree remove --force $wt}
                continue
            }
            catch {git worktree remove --force $wt}
            set ch [open [file join $state states-$sha.tsv] w]
            foreach r $rows {if {[lindex $r 1] in {ok fail}} {puts $ch [list [lindex $r 0] [lindex $r 1]]}}
            close $ch
            set secs [expr {[dict exists $h secs] && [string is integer -strict [dict get $h secs]] ? [dict get $h secs] : 0}]
            set path [expr {[dict exists $h path] && [dict get $h path] in {text fast full} ? [dict get $h path] : "full"}]
            set text "Landed in [string range $sha 0 9] ([expr {$secs / 60}] min)[pathWords $path][stackWords $items]."
            if {[llength $onMain]} {append text " [join $onMain {, }] fails on main too."}
            append text "\n\n[table $rows]"
            foreach it $items {
                set c [dict get $it commit]
                set n [dict get $it branch]
                tell $state [issues $base $c] $text 1
                catch {git push -q --force-with-lease=refs/heads/$n:$c origin --delete $n}
            }
            puts "land: [join [lmap it $items {dict get $it branch}] {, }] landed in [string range $sha 0 9]"
            below $base $sha
            dropReq $state $name
            continue
        }
        set why [switch $result {
            failed {failedWords $rows $onMain}
            infra {string cat "infra: [join [lmap r $rows {if {[lindex $r 1] ne "infra"} continue; lindex $r 0}] {, }] did not run to the end (a fault of the host, not of the code)"}
            conflict {string cat "the branch does not merge with main. Merge main into it, sign that merge, and push it again"}
            moved {string cat "main moved in each run"}
            behind {string cat "the branch is not on the newest main: put your own commits on top of it, by a rebase or a signed merge of origin/main into the branch, and push it again"}
        }]
        set text "The land of `$name` ([string range $commit 0 9]) failed: $why. The branch stays. Fix it and push it again."
        if {[llength $rows]} {append text "\n\n[table $rows]"}
        tell $state $nums $text 0
        failedAt $state $commit $why
        dropReq $state $name
        puts "land: $name failed: $why"
    }
}

# Lands the one branch in REFS with the options `o`: it checks the branch
# on the newest main and fast-forwards main to its tip. It gives
# {result RESULT index INDEX}, which land::each does not need.
proc land::one {refs o} {
    dict with o {}
    set dir [file join [gitdir] tile57-land]
    # A real land works in tile57-land; a dry run in tile57-dry-NAME, so
    # that dry runs of other branches and a real land run at the same time.
    set wt [file join [workRoot] tile57-$tag]
    set logs [file join $dir logs-$tag]
    set items {}
    foreach r $refs {
        if {[catch {resolve $r} it]} {puts "land: $r: $it"; set ::land::bad 1; continue}
        lappend items $it
    }
    if {![llength $items]} {return {result none index 0}}
    set ref [join [lmap it $items {dict get $it ref}] " + "]
    set item [lindex $items 0]
    set commit [dict get $item commit]
    set short [string range $commit 0 9]
    set start [clock seconds]
    set rows {}
    set onMain {}
    set result moved
    set path full
    set index 0
    for {set try 1} {$try <= $tries} {incr try} {
        if {[catch {prepare $wt $items} base opts]} {
            if {[lindex [dict get $opts -errorcode] 0] ne "LAND"} {return -options $opts $base}
            set result conflict
            set index [lindex [dict get $opts -errorcode] 1]
            set why $base
            # The words of the conflict are no commit: the publish job drops
            # a result whose base is not a hash.
            set base ""
            break
        }
        # The lander fast-forwards main to the tip, so the tip must sit on
        # the newest main. A branch that only merges is still behind, and
        # its author brings its commits onto main. Refuse it up front, so
        # it does not take the one land of the pass (ztk#2568).
        set behind [lmap it $items {if {![catch {git merge-base --is-ancestor $base [dict get $it commit]}]} continue; dict get $it ref}]
        if {[llength $behind]} {
            set result behind
            set why "`[join $behind {, }]` is not on the newest main: put your own commits on top of it, by a rebase or a signed merge of origin/main into the branch, and push it again"
            break
        }
        set files [split [exec git -C $wt diff --name-only $base HEAD] \n]
        set path [expr {$all || $fullpath ? "full" : [pathOfAll $items $base]}]
        set names [checksOf $path $files $all]
        if {$::land::part ne ""} {set names [lmap n $names {if {[partOf $n] ne $::land::part} continue; set n}]}
        if {[llength $::land::pick]} {set names $::land::pick}
        puts "land: $ref ($short) on main [string range $base 0 9], run $try ($path[expr {$::land::part ne "" ? ", the part $::land::part" : ""}]): [join $names {, }]"
        set rows [runChecks $wt $names $logs]
        set onMain {}
        set infra [lmap r $rows {if {[lindex $r 1] ne "infra"} continue; lindex $r 0}]
        if {[llength $infra]} {
            puts "land: [join $infra {, }] did not run to the end, so nothing is known about the code: the land stops"
            set result infra
            break
        }
        set failed [lmap r $rows {if {[lindex $r 1] ne "fail"} continue; lindex $r 0}]
        if {[llength $failed]} {
            set m [onMain $dir $base $failed $tag]
            set onMain [lmap n $failed {if {[dict exists $m $n] && [dict get $m $n] eq "fail"} {set n} else continue}]
            foreach n $failed {
                if {[dict exists $m $n] && [dict get $m $n] eq "ok"} {puts "land: $n is ok on main [string range $base 0 9]: the branch breaks it"}
            }
            if {[llength [stoppers $rows $onMain]]} {set result failed; break}
            puts "land: [join $onMain {, }] fails on main too: go on"
        }
        if {$dry} {set result dry; break}
        if {$::land::handoff ne ""} {set result passed; break}
        git fetch -q origin +refs/heads/main:refs/remotes/origin/main
        if {[git rev-parse origin/main] ne $base} {
            puts "land: main moved during the checks: run again"
            continue
        }
        if {[catch {concat {*}[lmap it $items {unsigned $base [dict get $it commit]}]} odd]} {puts "land: $odd: run again"; continue}
        if {[llength $odd]} {set result unsigned; break}
        set odd [concat {*}[lmap it $items {unlisted $base [dict get $it commit]}]]
        if {[llength $odd]} {set result unlisted; break}
        set sha [exec git -C $wt rev-parse HEAD]
        if {[fake] ne ""} {
            puts "land: fake: no push"
        } elseif {[catch {set sha [merged $wt $items $base]; exec -ignorestderr git -C $wt push -q origin $sha:refs/heads/main} err]} {
            puts "land: the push failed: $err"
            continue
        }
        set result landed
        # The states of this land are the states of the new main.
        set ch [open [file join $dir states-$sha.tsv] w]
        foreach r $rows {if {[lindex $r 1] in {ok fail}} {puts $ch [list [lindex $r 0] [lindex $r 1]]}}
        close $ch
        break
    }
    set secs [expr {[clock seconds] - $start}]
    if {[llength $items] > 1 && $result ni {passed landed dry skip}} {
        puts "land: the stack $ref: $result"
        if {!$keep && [file exists $wt]} {catch {git worktree remove --force $wt}}
        return [dict create result $result index $index]
    }
    if {$::land::handoff ne ""} {
        # The check job has no rights: the publish job pushes and comments.
        set tree [expr {$result eq "passed" ? [exec git -C $wt rev-parse HEAD^{tree}] : ""}]
        set h [dict create name [dict get $item branch] commit $commit base [expr {[info exists base] ? $base : ""}] \
            tree $tree result $result rows $rows onMain $onMain secs $secs path $path]
        if {[llength $items] > 1} {dict set h stack [lmap it $items {list [dict get $it branch] [dict get $it commit]}]}
        file mkdir $::land::handoff
        set file [regsub -all {[^A-Za-z0-9._-]} [dict get $item branch] -]
        if {$::land::part ne ""} {dict set h part $::land::part; append file . $::land::part}
        set ch [open [file join $::land::handoff $file.land] w]
        puts $ch $h
        close $ch
        if {$result eq "passed"} {set ::land::handed 1}
        puts "land: $ref ($short): $result (handed to the publish job)"
        if {!$keep && [file exists $wt]} {catch {git worktree remove --force $wt}}
        return [dict create result $result index 0]
    }
    set nums [issues [git merge-base $commit [git rev-parse origin/main]] $commit]
    switch $result {
        landed {
            set text "Landed in [string range $sha 0 9] ([expr {$secs / 60}] min)[pathWords $path][stackWords $items]."
            if {[llength $onMain]} {append text " [join $onMain {, }] fails on main too."}
            append text "\n\n[table $rows]"
            foreach it $items {
                set c [dict get $it commit]
                tell $dir [issues $base $c] $text 1
                if {[dict get $it branch] ne "" && [fake] eq ""} {
                    catch {git push -q --force-with-lease=refs/heads/[dict get $it branch]:$c origin --delete [dict get $it branch]}
                }
            }
            puts "land: $ref landed in [string range $sha 0 9]"
            if {[fake] eq ""} {below $base $sha}
        }
        dry {
            set also [expr {[llength $onMain] ? " ([join $onMain {, }] fails on main too)" : ""}]
            puts "land: $ref ($short) passed$also (-dry: no push, no comment)"
        }
        default {
            if {$result eq "failed"} {
                set why [failedWords $rows $onMain $logs]
            } elseif {$result eq "infra"} {
                set bad [lmap r $rows {if {[lindex $r 1] ne "infra"} continue; lindex $r 0}]
                set why "infra: [join $bad {, }] did not run to the end (a fault of the host, not of the code; logs: $logs)"
            } elseif {$result eq "moved"} {
                set why "main moved in each of $tries runs"
            } elseif {$result eq "unsigned"} {
                set why [unsignedWords $odd]
            } elseif {$result eq "unlisted"} {
                set why [unlistedWords $odd]
            }
            set text "The land of `$ref` ($short) failed: $why. The branch stays. Fix it and push it again."
            if {[llength $rows]} {append text "\n\n[table $rows]"}
            tell $dir $nums $text 0
            if {!$::land::quiet && [fake] eq ""} {
                failedAt $dir $commit $why
            }
            puts "land: $ref failed: $why"
            set ::land::bad 1
        }
    }
    if {!$keep && [file exists $wt]} {catch {git worktree remove --force $wt}}
    return [dict create result $result index 0]
}

# Lands the refs one at a time, in the order of the list: each on the
# newest main, with a fast-forward of main to its tip. With -handoff the
# pass stops at the first branch that passes, since its land moves main
# and the rest need a check on the new main. A branch behind the newest
# main does not land, and its author brings the commits onto main
# (Part of beetlebugorg/ztk#2568).
proc land::each {refs o} {
    foreach ref $refs {
        if {$::land::handed} return
        one [list $ref] $o
    }
}

proc land::many {refs o} {
    set dir [file join [gitdir] tile57-land]
    file mkdir $dir
    if {[dict get $o dry]} {
        # A dry run takes no place in the queue of the lands. Two dry runs
        # of the same branch share a worktree, so the second one waits.
        set lock [lock [file join $dir [dict get $o tag].lock] [join $refs]]
        set held [list $lock]
        waitPrune $dir
    } else {
        dict set o tag land
        set held [queue $dir [join $refs]]
        set cache [cacheDir]
        file mkdir $cache
        prune $dir $cache [pruneLimit]
    }
    try {
        # The check job stops at the first branch that passes: its land
        # moves main, and the next branches need a check on the new main.
        each $refs $o
    } finally {
        foreach f [lreverse $held] {file delete -force $f}
    }
}

proc land::main {argv} {
    if {[lindex $argv 0] eq "-why"} {
        foreach file [lrange $argv 1 end] {
            set why [areasOf $file]
            if {[dict size $why] == 0} {puts "$file selects no area (quiet)"}
            dict for {a r} $why {puts [format "%-8s %s" $a $r]}
            puts "checks: [plan [list $file] 0]"
        }
        return
    }
    if {[lindex $argv 0] eq "-publish"} {
        if {[catch {publish [lindex $argv 1]} err]} {puts stderr "land: $err"; exit 1}
        return
    }
    # The branches that wait for their authors, one line each: exit code 1
    # when there is one (the last job of the workflow Land).
    if {[lindex $argv 0] eq "-waiting"} {
        git fetch -q --prune origin +refs/heads/land/*:refs/remotes/origin/land/* +refs/heads/main:refs/remotes/origin/main
        set w [waiting]
        foreach x $w {
            lassign $x name sha why
            puts "$name [string range $sha 0 9]: [expr {$why eq "" ? "refused: see the comment on its issue" : $why}]"
        }
        exit [expr {[llength $w] > 0}]
    }
    set o [dict create dry 0 keep 0 all 0 tries 3 watch 0 once 0 every 60 tag land handoff "" only "" part "" fullpath 0 check "" first 0 take ""]
    set refs {}
    for {set i 0} {$i < [llength $argv]} {incr i} {
        set a [lindex $argv $i]
        if {[string index $a 0] ne "-"} {lappend refs $a; continue}
        set a [string range $a 1 end]
        if {$a in {dry keep all watch once first}} {dict set o $a 1
        } elseif {$a in {tries every handoff only part check take}} {dict set o $a [lindex $argv [incr i]]
        } else {puts stderr "land: no option -$a"; exit 2}
    }
    if {[dict get $o only] ni {"" fast full}} {puts stderr "land: -only fast or -only full"; exit 2}
    if {([dict get $o first] || [dict get $o take] ne "") && ![dict get $o watch]} {puts stderr "land: -first and -take go with -watch"; exit 2}
    if {[dict get $o take] ni {"" -} && ![regexp {^\S+@[0-9a-f]{40}$} [dict get $o take]]} {puts stderr "land: -take NAME@SHA, with the full hash, or -take -"; exit 2}
    if {[dict get $o check] ne ""} {
        if {![dict get $o dry] || [dict get $o watch]} {puts stderr "land: -check goes only with -dry"; exit 2}
        set ::land::pick [lmap n [split [dict get $o check] ,] {if {$n eq ""} continue; set n}]
        set bad [lmap n $::land::pick {if {[dict exists $::land::checks $n]} continue; set n}]
        if {[llength $bad] || ![llength $::land::pick]} {
            puts stderr "land: no check [join $bad {, }]: the checks are [join [dict keys $::land::checks] {, }]"
            exit 2
        }
    }
    set ::land::handoff [dict get $o handoff]
    set ::land::part [dict get $o part]
    if {$::land::part ne "" && $::land::part ni [partNames]} {puts stderr "land: -part [join [partNames] { or }]"; exit 2}
    if {$::land::part ne "" && $::land::handoff eq ""} {puts stderr "land: -part is for a check job: it needs -handoff DIR"; exit 2}
    set ::land::quiet [expr {[dict get $o dry] || $::land::handoff ne ""}]
    if {![dict get $o watch]} {
        # -dry with no ref checks the current branch, as the lander would.
        if {![llength $refs] && [dict get $o dry]} {
            set refs [list [git rev-parse HEAD]]
            set name [git rev-parse --abbrev-ref HEAD]
            if {$name eq "HEAD"} {set name [string range [lindex $refs 0] 0 9]}
        } else {
            set name [join $refs -]
        }
        if {[dict get $o dry]} {dict set o tag dry-[regsub -all {[^A-Za-z0-9._-]} $name -]}
        if {![llength $refs]} {
            puts stderr "use: tclsh tools/land.tcl REF... ?-dry ?-check NAME,...?? ?-all? ?-tries N? ?-keep? | -watch ?-every S? ?-only fast|full? | -why FILE... | -waiting"
            exit 2
        }
        if {[catch {many $refs $o} err]} {puts stderr "land: $err"; exit 1}
        if {$::land::bad} {exit 1}
        return
    }
    set failedFile [file join [gitdir] tile57-land failed]
    # A full run checks every branch it takes with the full checks of its
    # area, the deferred ones (fast by nature, held back by a full run)
    # included: they go with the full run now, so their result is full and
    # the publish does not defer them a second time.
    if {[dict get $o only] eq "full"} {dict set o fullpath 1}
    puts "land: watch origin for branches land/NAME, each [dict get $o every] s"
    while 1 {
        if {[catch {git fetch -q --prune origin +refs/heads/land/*:refs/remotes/origin/land/* +refs/heads/main:refs/remotes/origin/main} err]} {
            puts "land: fetch failed: $err"
        }
        set failed [held]
        if {[file exists $failedFile]} {set ch [open $failedFile]; lappend failed {*}[split [read $ch] \n]; close $ch}
        set lines [git for-each-ref --sort=committerdate {--format=%(refname:lstrip=3) %(objectname)} refs/remotes/origin/land]
        # Branches a full run made wait (land::fullInFlight). They go with a
        # full run, never the fast one, so a code land that could not take
        # the fast lane still lands. Drop the ones that have since landed.
        set dir [file join [gitdir] tile57-land]
        set defer [deferred $dir]
        if {[llength $defer]} {
            set live [lmap {n s} [split $lines " \n"] {if {$n eq ""} continue; set n}]
            set keep [lmap n $defer {if {$n ni $live} continue; set n}]
            if {$keep ne $defer} {
                set ch [open [file join $dir deferred] w]; foreach n $keep {puts $ch $n}; close $ch
                set defer $keep
            }
        }
        # Half 1: the text re-checks of full results that a text move left
        # waiting. The fast lane serves them (they are cheap, no compile); a
        # result that passes stops the run, as a land does.
        # Its result is a whole one, so of the parts only main serves them.
        if {$::land::handoff ne "" && [dict get $o only] ne "full" && $::land::part in {"" main} && ![dict get $o first]} {
            if {[catch {recheck $dir $o} err]} {puts "land: recheck: $err"}
        }
        set todo {}
        set tips [dict create]
        set ice [frozen]
        if {$ice ne ""} {puts "land: main is frozen at [string range $ice 0 9] (the branch land-freeze): only land/fix-* lands"}
        foreach {name sha} [split $lines " \n"] {
            if {$name eq "" || $sha in $failed} continue
            # A tip that main has already has nothing to land: an old branch
            # that nobody deleted. It gets no pass and no entry in failed,
            # and -waiting does not name it.
            if {![catch {git merge-base --is-ancestor $sha origin/main}]} continue
            if {$ice ne "" && ![repair $name]} continue
            # -only: the branches of one way. An error of git counts as full.
            # A deferred branch counts as full, so a full run picks it up.
            if {[dict get $o only] ne ""} {
                if {$name in $defer} {set p full} elseif {[catch {pathOf [resolve $name] [git rev-parse origin/main]} p]} {set p full}
                if {($p eq "full") != ([dict get $o only] eq "full")} continue
            }
            lappend todo $name
            dict set tips $name $sha
        }
        # A branch that another waiting branch has in it waits for that one:
        # the top of such a chain has the commits of each branch below it,
        # so one run of the checks is enough for all of them, and its land
        # brings them all to main (land::below). When the top fails, its tip
        # goes into the file failed, and the next pass takes the one below.
        set todo [lmap n $todo {
            set top ""
            foreach m $todo {
                if {[dict get $tips $m] ne [dict get $tips $n] && ![catch {git merge-base --is-ancestor [dict get $tips $n] [dict get $tips $m]}]} {set top $m; break}
            }
            if {$top eq ""} {set n} else {puts "land: $n is in $top: only $top runs the checks, and its land brings both to main"; continue}
        }]
        # The parts of the workflow Land check one branch, which one short job
        # chose before them (-first): each part choosing for itself saw a
        # freeze end between two of them, and no part was like the other
        # (Chase, 2026-12-25). A part checks no branch that no longer waits
        # at that tip, so the publish lands no branch then.
        if {[dict get $o first]} {
            set first [lindex $todo 0]
            if {$first ne ""} {puts "first: $first@[dict get $tips $first]"}
            break
        }
        if {[dict get $o take] eq "-"} {
            if {[llength $todo]} {puts "land: -take -: no branch in this pass"}
            set todo {}
        } elseif {[dict get $o take] ne ""} {
            regexp {^(.+)@([0-9a-f]{40})$} [dict get $o take] -> want at
            set todo [lmap n $todo {if {$n ne $want || [dict get $tips $n] ne $at} continue; set n}]
            if {![llength $todo]} {puts "land: $want at [string range $at 0 9] waits no longer here: no check"}
        }
        set ::land::bad 0
        if {[llength $todo] && !$::land::handed && [catch {many $todo $o} err]} {puts "land: [join $todo {, }]: $err"}
        if {[dict get $o once]} break
        after [expr {[dict get $o every] * 1000}]
    }
}

land::main $argv
