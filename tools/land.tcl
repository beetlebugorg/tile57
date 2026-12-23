# The only way to main of tile57 (AGENTS.md, PROCESS.md). It checks a
# branch on the newest main, and pushes it to main only when each check
# passes. There are no pull requests. It runs in tclsh 8.6 or later.
#
#   tclsh tools/land.tcl fix-x           land a local branch or commit
#   tclsh tools/land.tcl land/fix-x      land a pushed branch land/NAME
#   tclsh tools/land.tcl -watch          land each pushed branch land/NAME
#   tclsh tools/land.tcl fix-x -dry      check only: no push, no comment
#   tclsh tools/land.tcl -dry            check the current branch
#   tclsh tools/land.tcl fix-x -red      land while the CI of main is red
#   tclsh tools/land.tcl -why FILE       the areas of a file, and the checks
#
# Options: -tries N is the most runs of the checks when main moves
# (default 3). -keep keeps the worktree. -every S is the time between two
# looks of -watch (default 60). -all runs each check. -red lands while a
# workflow of main fails on GitHub: use it for the fix of main.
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
# 2. Fetch main (and the branch land/NAME), and rebase the commits on
#    origin/main in the temp worktree tile57-land. A conflict or a merge
#    commit stops the land. The submodules of vendor/ come from the
#    common git folder.
# 3. Find the areas of the changed files (the table areas below), and
#    run the checks of each area, in the order of the table checks. fmt
#    and repo run always. The checks of one lane (the table lanes below)
#    run one after the other, and the lanes run at the same time. Each
#    check runs under systemd-run with a memory cap of 6 GB and no swap,
#    when systemd-run works on the host.
# 4. A check that fails runs on main too, at the same commit. When each
#    failed check fails on main too, the land goes on, and the output and
#    the comment name those checks. GITDIR/tile57-land/main-SHA.tsv keeps
#    the states of main, so a check runs at most once for each commit. A
#    land writes the states of its checks to main-SHA.tsv of the commit it
#    pushes, so a check that passed in the land of a main commit is ok
#    there, and its failure on a branch fails the land.
#    A failure whose log shows an infra fault (the cache, a spawn, memory)
#    runs again one time. A second infra fault fails the land with the
#    state infra, and infra never counts as "fails on main too".
# 5. Fetch main again. When main moved during the checks, go back to
#    step 2 (at most -tries times). Then push to main with a fast-forward.
# 6. For each issue that a commit names ("Closes #N", "Fixes #N",
#    "Resolves #N", "Refs #N", "Part of #N"), comment "Landed in SHA"
#    with the checks and their times. "Closes #N" closes the issue.
#    Delete the branch land/NAME.
#
# The state of main on GitHub: before the checks, and again at the end,
# each run asks GitHub for the newest finished run of each workflow of
# main. When one failed, a real land stops before its checks, comments on
# nothing, and exits 1, and the branch stays. With -red it goes on. A dry
# run goes on. The message is also the last output of each run. When
# GitHub gives no answer, the run says so and goes on.
#
# A failed land comments on each issue with the failed checks, keeps the
# branch, and records the commit in GITDIR/tile57-land/failed, so -watch
# does not land the same commit again.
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
    variable repo beetlebugorg/tile57
    variable root [file dirname [file dirname [file normalize [info script]]]]
    variable deep {build.zig build.zig.zon .github/workflows/** tools/land.tcl}
    variable quietGlobs {
        *.md docs/dev/** LICENSE .gitignore .github/ISSUE_TEMPLATE/**
    }
    # area -> {globs checks}
    variable areas {
        engine {
            {src/** include/** shaders/** vendor/** tools/*.zig tools/*.json}
            {test wasm go safe}
        }
        go {
            {bindings/go/**}
            {test go}
        }
        wasm {
            {bindings/js/** bindings/shared/** bindings/parity/** bindings/scripts/**}
            {wasm}
        }
        release {
            {scripts/**}
            {test safe}
        }
        docs {
            {docs/** site.fm}
            {}
        }
        tools {
            {tools/*.tcl}
            {land}
        }
        cross {
            {}
            {cross dll gowin}
        }
    }
    # name -> {needs command}, in the order of a run. A command is a line
    # of sh in the root of the worktree, with $ZIG set. A check whose
    # needs are not on the PATH skips, and the comment names it. Each
    # command of .github/workflows/ci.yml is in this table: the check land
    # (tools/land-test.tcl) compares the two.
    variable checks {
        fmt   {{} {"$ZIG" fmt --check src/ tools/ build.zig}}
        repo  {{} {tclsh tools/check-repo.tcl}}
        land  {{} {tclsh tools/land-test.tcl}}
        test  {{} {"$ZIG" build install test}}
        wasm  {{} {"$ZIG" build wasm-engine}}
        go    {{go} {cd bindings/go && go test ./...}}
        cross {{} {for t in x86_64-linux-gnu aarch64-linux-gnu x86_64-windows-gnu aarch64-windows-gnu; do "$ZIG" build -Dtarget=$t -Doptimize=fast --prefix .land-cross/$t || exit 1; done; rm -rf .land-cross}}
        dll   {{} {for t in x86_64-windows-gnu aarch64-windows-gnu; do "$ZIG" build exports-test -Dshared -Dtarget=$t -Doptimize=fast || exit 1; done}}
        gowin {{go} {for t in x86_64-windows-gnu aarch64-windows-gnu; do scripts/go-windows.sh $t || exit 1; done}}
        safe  {{} {"$ZIG" build test -Doptimize=safe}}
    }
    variable always {fmt repo}
    # The lanes that run at the same time as the main lane, which has each
    # other check. A check of a lane here does not use zig-out, because
    # the main lane writes it.
    variable lanes {{safe}}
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
# TILE57_LAND_FAKE_FAIL is a list of NAME or NAME=infra: with
# TILE57_LAND_FAKE, the check NAME fails, or fails with an infra fault.
proc land::fake {} {
    if {[info exists ::env(TILE57_LAND_FAKE)]} {return $::env(TILE57_LAND_FAKE)}
    return ""
}

proc land::fakeFail {name} {
    if {[fake] eq "" || ![info exists ::env(TILE57_LAND_FAKE_FAIL)]} {return ""}
    foreach w $::env(TILE57_LAND_FAKE_FAIL) {
        lassign [split $w =] n kind
        if {$n eq $name} {return [expr {$kind eq "infra" ? "infra" : "fail"}]}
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
        {Failed to connect to[^\n]* bus[^\n]*}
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

proc land::zig {} {
    if {[info exists ::env(ZIG)] && $::env(ZIG) ne ""} {return $::env(ZIG)}
    return zig
}

# The wrapper of each check: a memory cap of 6 GB with no swap. A host
# with systemd-run and no user bus fails each command of the wrapper, on
# the branch and on main, so that the land passes with no test. One call
# at the start finds that, and then the checks run with no cap.
proc land::wrap {} {
    variable wrapper
    if {[info exists wrapper]} {return $wrapper}
    set wrapper ""
    if {[auto_execok systemd-run] eq ""} {return ""}
    set scope "systemd-run --user --scope -q -p MemoryMax=6G -p MemorySwapMax=0 --"
    if {[catch {exec {*}$scope true 2>@1} err]} {
        puts "land: no memory cap: systemd-run fails: [lindex [split $err \n] 0]"
    } else {
        set wrapper $scope
    }
    return $wrapper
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

# Makes the worktree at the commit of the item, rebased on origin/main.
# Gives the commit of main. A failure gives an error with the code LAND.
proc land::prepare {wt item} {
    git fetch -q origin +refs/heads/main:refs/remotes/origin/main
    set main [git rev-parse origin/main]
    if {[file exists $wt]} {catch {git worktree remove --force $wt}; file delete -force $wt}
    git worktree prune
    git worktree add -q --detach $wt $main
    set commit [dict get $item commit]
    set base [git merge-base $commit $main]
    if {[git rev-list --merges $base..$commit] ne ""} {
        return -code error -errorcode LAND "the branch has a merge commit: rebase it"
    }
    if {[git rev-list $main..$commit] eq ""} {
        return -code error -errorcode LAND "the branch has no commit that main does not have"
    }
    if {[catch {exec -ignorestderr git -C $wt -c rerere.enabled=false rebase -q --onto HEAD $base $commit}]} {
        set left [exec git -C $wt diff --name-only --diff-filter=U]
        catch {exec git -C $wt rebase --abort}
        return -code error -errorcode LAND "the branch does not rebase on main: a conflict in [join [split $left \n] {, }]"
    }
    if {[fake] eq ""} {exec -ignorestderr git -C $wt submodule update -q --init --recursive}
    return $main
}

# Runs a line of sh in a coroutine, so that other lanes go on. Gives 1
# when the line failed.
proc land::sh {line} {
    set ch [open [list | sh -c $line 2>@1] r]
    fconfigure $ch -blocking 0
    fileevent $ch readable [info coroutine]
    while 1 {
        yield
        read $ch
        if {[eof $ch]} break
    }
    # A close in the blocking mode waits for the exit status.
    fconfigure $ch -blocking 1
    catch {close $ch}
}

# Runs the checks in the worktree, one line for each: each lane in a
# coroutine. Gives a list of {name state seconds note}, in the order of
# `names`.
proc land::runChecks {wt names logs} {
    variable lanes
    variable rows [dict create]
    variable running 0
    file mkdir $logs
    set beside [concat {*}$lanes]
    set all [list [lmap n $names {if {$n in $beside} continue; set n}]]
    foreach l $lanes {lappend all [lmap n $names {if {$n ni $l} continue; set n}]}
    foreach l $all {
        if {![llength $l]} continue
        incr running
        coroutine lane[incr i] apply {{wt names logs} {
            # Start in the event loop: an error here goes to bgerror, and
            # the lane still counts as ended.
            after 0 [info coroutine]
            yield
            try {
                foreach n $names {dict set ::land::rows $n [runCheck $wt $n $logs]}
            } finally {
                incr ::land::running -1
            }
        } ::land} $wt $l $logs
    }
    while {$running > 0} {vwait ::land::running}
    # A check with no state is an error of this tool, never a pass.
    lmap n $names {
        if {![dict exists $rows $n]} {error "the check $n gave no state"}
        dict get $rows $n
    }
}

# Runs one check in the coroutine of its lane. Gives its row.
proc land::runCheck {wt n logs} {
    variable checks
    set env "ZIG=[shq [zig]] ZIG_LOCAL_CACHE_DIR=[shq [cacheDir]]"
    lassign [dict get $checks $n] needs command
    if {[fake] ne ""} {set needs {}; set command "sleep [fake]"}
    set miss [lmap p $needs {if {[auto_execok $p] ne ""} continue; set p}]
    if {[llength $miss]} {
        puts [format "skip  %-6s no %s on the PATH" $n [join $miss {, }]]
        return [list $n skip 0 "no [join $miss {, }] on the PATH"]
    }
    switch [fakeFail $n] {
        fail {set command "sleep [fake]; echo 'fake failure'; exit 1"}
        infra {set command "sleep [fake]; echo 'error: failed to spawn configure script'; exit 1"}
    }
    set log [file join $logs $n.log]
    set line "cd [shq $wt] && env $env [wrap] sh -c [shq $command] > [shq $log] 2>&1"
    set t0 [clock seconds]
    set code [sh $line]
    set infra [expr {$code ? [infraFault $log] : ""}]
    if {$infra ne ""} {
        puts [format "infra %-6s %s: run again" $n $infra]
        flush stdout
        set code [sh $line]
        set infra [expr {$code ? [infraFault $log] : ""}]
    }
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
    flush stdout
    return [list $n $state $secs $note]
}

# The workflows of main that fail on GitHub: a dict with the state (green,
# red, or unknown) and the lines that say it. The newest finished run of a
# workflow gives its state. A canceled or skipped run gives none.
proc land::github {} {
    variable repo
    set q {.workflow_runs[] | select(.status == "completed") | [.name, .conclusion, .head_sha[0:10], .html_url] | @tsv}
    if {[catch {exec gh api "repos/$repo/actions/runs?branch=main&event=push&per_page=100" --jq $q 2>@1} text]} {
        return [dict create state unknown lines [list "GitHub gave no state of main: [lindex [split $text \n] 0]"]]
    }
    set runs [dict create]
    foreach line [split $text \n] {
        lassign [split $line \t] name conclusion sha url
        if {$conclusion in {"" cancelled skipped neutral}} continue
        dict lappend runs $name [list $conclusion $sha $url]
    }
    if {[dict size $runs] == 0} {
        return [dict create state unknown lines [list "GitHub gave no finished run of main"]]
    }
    set lines {}
    dict for {name list} $runs {
        lassign [lindex $list 0] conclusion sha url
        if {$conclusion eq "success"} continue
        # The failed runs since the last run that passed.
        set n 0
        foreach r $list {if {[lindex $r 0] eq "success"} break; incr n; set first [lindex $r 1]}
        lappend lines "$name: $conclusion on $sha, $n failed [expr {$n == 1 ? "run" : "runs"}] since $first: $url"
    }
    dict create state [expr {[llength $lines] ? "red" : "green"}] lines $lines
}

# Prints the state of main on GitHub when it is not green.
proc land::banner {state} {
    if {[dict get $state state] eq "green"} return
    set bar [string repeat # 66]
    puts "land: $bar"
    if {[dict get $state state] eq "red"} {puts "land: MAIN IS RED ON GITHUB. Fix main first."}
    foreach l [dict get $state lines] {puts "land: $l"}
    puts "land: $bar"
    flush stdout
}

# The states of the checks `names` on main at the commit `base`, as a
# dict: name -> ok, fail, or skip. The file main-BASE.tsv of `dir` keeps
# the states, so each check runs at most once for each commit of main.
proc land::onMain {dir base names tag} {
    set f [file join $dir main-$base.tsv]
    # Keep the states of the 50 newest commits of main.
    set old [lsort -index 0 -integer -decreasing [lmap g [glob -nocomplain -directory $dir main-*.tsv] {list [file mtime $g] $g}]]
    foreach e [lrange $old 50 end] {file delete [lindex $e 1]}
    set known [dict create]
    if {[file exists $f]} {
        set ch [open $f]
        foreach line [split [read $ch] \n] {if {[llength $line] == 2} {dict set known {*}$line}}
        close $ch
    }
    set todo [lmap n $names {if {[dict exists $known $n]} continue; set n}]
    if {[llength $todo]} {
        # The go check links the library that the test check builds.
        set run $todo
        if {"go" in $run && "test" ni $run} {set run [linsert $run 0 test]}
        set wt [file join [workRoot] tile57-$tag-main]
        if {[file exists $wt]} {catch {git worktree remove --force $wt}; file delete -force $wt}
        git worktree prune
        git worktree add -q --detach $wt $base
        exec -ignorestderr git -C $wt submodule update -q --init --recursive
        puts "land: run [join $todo {, }] on main [string range $base 0 9]"
        foreach r [runChecks $wt $run [file join $dir logs-$tag-main]] {
            lassign $r n state
            # An infra fault says nothing about main: keep no state.
            if {$n ni $todo || $state eq "infra"} continue
            dict set known $n $state
            set ch [open $f a]; puts $ch [list $n $state]; close $ch
        }
        catch {git worktree remove --force $wt}
    }
    dict filter $known key {*}$names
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
    if {[catch {exec du -sm $cache/} du] || [lindex $du 0] <= $limit * 1024} return
    set total [lindex $du 0]
    set lock [file join $dir prune.lock]
    if {![tryLock $lock prune]} {puts "land: another prune runs: no prune"; return}
    try {
        # A dry run that started before the lock is in the list now.
        set live [others $dir]
        if {[llength $live]} {
            puts "land: the Zig cache has $total MB, but [llength $live] other runs are live: no prune"
            return
        }
        file delete -force $cache
        file mkdir $cache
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

# Lands one ref with the options `o`.
proc land::one {ref o} {
    dict with o {}
    set dir [file join [gitdir] tile57-land]
    # A real land works in tile57-land; a dry run in tile57-dry-NAME, so
    # that dry runs of other branches and a real land run at the same time.
    set wt [file join [workRoot] tile57-$tag]
    set logs [file join $dir logs-$tag]
    if {[catch {resolve $ref} item]} {puts "land: $ref: $item"; set ::land::bad 1; return}
    set commit [dict get $item commit]
    set short [string range $commit 0 9]
    set github [github]
    banner $github
    if {[dict get $github state] eq "red" && !$dry && !$red} {
        puts "land: $ref did not land: main is red on GitHub. -red lands it anyway (use it for the fix of main)"
        set ::land::bad 1
        return
    }
    set start [clock seconds]
    set rows {}
    set onMain {}
    set result moved
    for {set try 1} {$try <= $tries} {incr try} {
        if {[catch {prepare $wt $item} base opts]} {
            if {[dict get $opts -errorcode] ne "LAND"} {return -options $opts $base}
            set result conflict
            set why $base
            break
        }
        set files [split [exec git -C $wt diff --name-only $base HEAD] \n]
        set names [plan $files $all]
        puts "land: $ref ($short) on main [string range $base 0 9], run $try: [join $names {, }]"
        set rows [runChecks $wt $names $logs]
        set onMain {}
        set infra [lmap r $rows {if {[lindex $r 1] ne "infra"} continue; lindex $r 0}]
        if {[llength $infra]} {set result infra; break}
        set failed [lmap r $rows {if {[lindex $r 1] ne "fail"} continue; lindex $r 0}]
        if {[llength $failed]} {
            set m [onMain $dir $base $failed $tag]
            set onMain [lmap n $failed {if {[dict exists $m $n] && [dict get $m $n] eq "fail"} {set n} else continue}]
            foreach n $failed {
                if {[dict exists $m $n] && [dict get $m $n] eq "ok"} {puts "land: $n is ok on main [string range $base 0 9]: the branch breaks it"}
            }
            if {[llength $onMain] < [llength $failed]} {set result failed; break}
            puts "land: [join $onMain {, }] fails on main too: go on"
        }
        if {$dry} {set result dry; break}
        git fetch -q origin +refs/heads/main:refs/remotes/origin/main
        if {[git rev-parse origin/main] ne $base} {
            puts "land: main moved during the checks: run again"
            continue
        }
        set sha [exec git -C $wt rev-parse HEAD]
        if {[fake] ne ""} {
            puts "land: fake: no push"
        } elseif {[catch {exec -ignorestderr git -C $wt push -q origin HEAD:refs/heads/main} err]} {
            puts "land: the push failed: $err"
            continue
        }
        set result landed
        # The states of this land are the states of the new main.
        set ch [open [file join $dir main-$sha.tsv] w]
        foreach r $rows {if {[lindex $r 1] in {ok fail}} {puts $ch [list [lindex $r 0] [lindex $r 1]]}}
        close $ch
        break
    }
    set secs [expr {[clock seconds] - $start}]
    set nums [issues [git merge-base $commit [git rev-parse origin/main]] $commit]
    switch $result {
        landed {
            set text "Landed in [string range $sha 0 9] ([expr {$secs / 60}] min)."
            if {[llength $onMain]} {append text " [join $onMain {, }] fails on main too."}
            if {[dict get $github state] eq "red"} {append text " The CI of main was red before this land: [join [dict get $github lines] {; }]"}
            append text "\n\n[table $rows]"
            tell $dir $nums $text 1
            if {[dict get $item branch] ne "" && [fake] eq ""} {
                catch {git push -q --force-with-lease=refs/heads/[dict get $item branch]:$commit origin --delete [dict get $item branch]}
            }
            puts "land: $ref landed in [string range $sha 0 9]"
        }
        dry {
            set also [expr {[llength $onMain] ? " ([join $onMain {, }] fails on main too)" : ""}]
            puts "land: $ref ($short) passed$also (-dry: no push, no comment)"
        }
        default {
            if {$result eq "failed"} {
                set bad [lmap r $rows {if {[lindex $r 1] ne "fail" || [lindex $r 0] in $onMain} continue; lindex $r 0}]
                set why "the checks failed ([join $bad {, }]; logs: $logs)"
            } elseif {$result eq "infra"} {
                set bad [lmap r $rows {if {[lindex $r 1] ne "infra"} continue; lindex $r 0}]
                set why "infra: [join $bad {, }] failed two times with a fault of the host, not of the code (logs: $logs)"
            } elseif {$result eq "moved"} {
                set why "main moved in each of $tries runs"
            }
            set text "The land of `$ref` ($short) failed: $why. The branch stays. Fix it and push it again."
            if {[llength $rows]} {append text "\n\n[table $rows]"}
            tell $dir $nums $text 0
            if {!$::land::quiet && [fake] eq ""} {
                set ch [open [file join $dir failed] a]; puts $ch $commit; close $ch
            }
            puts "land: $ref failed: $why"
            set ::land::bad 1
        }
    }
    if {!$keep && [file exists $wt]} {catch {git worktree remove --force $wt}}
    # The checks take long: ask again, so that the last lines are the news.
    banner [github]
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
        foreach ref $refs {one $ref $o}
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
    set o [dict create dry 0 keep 0 all 0 tries 3 watch 0 every 60 tag land red 0]
    set refs {}
    for {set i 0} {$i < [llength $argv]} {incr i} {
        set a [lindex $argv $i]
        if {[string index $a 0] ne "-"} {lappend refs $a; continue}
        set a [string range $a 1 end]
        if {$a in {dry keep all watch red}} {dict set o $a 1
        } elseif {$a in {tries every}} {dict set o $a [lindex $argv [incr i]]
        } else {puts stderr "land: no option -$a"; exit 2}
    }
    set ::land::quiet [dict get $o dry]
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
            puts stderr "use: tclsh tools/land.tcl REF... ?-dry? ?-all? ?-red? ?-tries N? ?-keep? | -watch ?-every S? | -why FILE..."
            exit 2
        }
        if {[catch {many $refs $o} err]} {puts stderr "land: $err"; exit 1}
        if {$::land::bad} {exit 1}
        return
    }
    set failedFile [file join [gitdir] tile57-land failed]
    puts "land: watch origin for branches land/NAME, each [dict get $o every] s"
    while 1 {
        if {[catch {git fetch -q --prune origin +refs/heads/land/*:refs/remotes/origin/land/*} err]} {
            puts "land: fetch failed: $err"
        }
        set failed {}
        if {[file exists $failedFile]} {set ch [open $failedFile]; set failed [split [read $ch] \n]; close $ch}
        set lines [git for-each-ref --sort=committerdate {--format=%(refname:lstrip=3) %(objectname)} refs/remotes/origin/land]
        set todo {}
        foreach {name sha} [split $lines " \n"] {
            if {$name eq "" || $sha in $failed} continue
            lappend todo $name
        }
        set ::land::bad 0
        if {[llength $todo] && [catch {many $todo $o} err]} {puts "land: [join $todo {, }]: $err"}
        after [expr {[dict get $o every] * 1000}]
    }
}

# tools/land-test.tcl reads this file for the tables and runs nothing.
if {[info exists argv0] && [file normalize $argv0] eq [file normalize [info script]]} {land::main $argv}
