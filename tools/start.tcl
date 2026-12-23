# tclsh tools/start.tcl N: the start of the work on issue N (AGENTS.md).
# Unfinished work lives only as a branch KIND/N-WHAT-CHANGES of origin, so
# the next session continues it and does not do it again. It runs in
# tclsh 8.6 or later.
#
#   tclsh tools/start.tcl 2301 -name buoy-shows-its-light-colour
#                     a new branch fix/2301-buoy-shows-its-light-colour
#   tclsh tools/start.tcl 2301 -kind feature -name ...   feature/2301-...
#   tclsh tools/start.tcl 2301               the worktree of the work on 2301
#   tclsh tools/start.tcl 2301 -dir DIR      the worktree in DIR
#
# The name of a branch says what the work changes (Jeremy, 2026-12-23):
# KIND/NUMBER-WHAT-CHANGES, with KIND one of fix, feature, speed, docs,
# or tool, then three to six words in small letters, with no name of an
# agent and no counter at the end. A second try goes on in the same
# branch. To land, the same commits go to land/KIND-NUMBER-WHAT-CHANGES.
#
# It prints the branches of origin for the issue: KIND/N-* of each kind,
# the older park/N-*, and each branch land/*, wip/*, or wrapup/* with a
# commit that names #N. Then it prints the last 3 comments of the issue.
# When a branch KIND/N-* or park/N-* exists, it makes the worktree from
# the newest one, rebased on origin/main, and the branch keeps its name.
# Else it makes the worktree of a new branch from origin/main (default folder: tile57-N in
# $DEV_WORKTREES, else beside the main checkout). The .zig-cache of the worktree is a link to
# the shared cache of the repo, ~/Projects/.cache/tile57-zig
# ($TILE57_ZIG_CACHE), as in tools/land.tcl.

set root [file dirname [file dirname [file normalize [info script]]]]
proc git {args} {exec git -C $::root {*}$args}

# The kinds of a branch.
set kinds {fix feature speed docs tool}

# Why NAME is no good as the WHAT-CHANGES of a branch, or "".
proc badName {name} {
    if {![regexp {^[a-z0-9]+(-[a-z0-9]+)*$} $name]} {
        return "use small letters, digits, and - only"
    }
    set words [llength [split $name -]]
    if {$words < 3 || $words > 6} {
        return "say what changes in three to six words, such as buoy-shows-its-light-colour ($words now)"
    }
    if {[regexp -- {-[0-9]+$} $name]} {
        return "no counter at the end: a second try goes on in the same branch"
    }
    return ""
}

lassign {"" "" "" fix} n name dir kind
for {set i 0} {$i < [llength $argv]} {incr i} {
    set a [lindex $argv $i]
    switch -- $a {
        -name {set name [lindex $argv [incr i]]}
        -kind {set kind [lindex $argv [incr i]]}
        -dir {set dir [lindex $argv [incr i]]}
        default {set n $a}
    }
}
if {![string is integer -strict $n]} {
    puts stderr "use: tclsh tools/start.tcl N ?-name WHAT-CHANGES? ?-kind KIND? ?-dir DIR?"
    exit 2
}
if {$kind ni $kinds} {puts stderr "start: -kind is one of [join $kinds {, }]"; exit 2}
set specs {}
foreach k [list {*}$kinds park land wip wrapup] {lappend specs +refs/heads/$k/*:refs/remotes/origin/$k/*}
git fetch -q --prune origin +refs/heads/main:refs/remotes/origin/main {*}$specs
# The work on the issue, the newest first.
set park {}
foreach b [split [git for-each-ref --sort=-committerdate --format=%(refname:lstrip=3) \
        {*}[lmap k [list {*}$kinds park] {set k refs/remotes/origin/$k/$n-*}]] \n] {
    if {$b ne ""} {lappend park $b}
}
set other {}
foreach k {land wip wrapup} {
    foreach b [split [git for-each-ref --format=%(refname:lstrip=3) refs/remotes/origin/$k] \n] {
        if {$b eq ""} continue
        if {[regexp "(^|\[^\\w/&\])#$n\\M" [git log --format=%B origin/main..refs/remotes/origin/$b]]} {lappend other $b}
    }
}
puts "issue #$n"
foreach b $park {puts "  work   $b  [git log -1 {--format=%cr %s} refs/remotes/origin/$b]"}
foreach b $other {puts "  other  $b  [git log -1 {--format=%cr %s} refs/remotes/origin/$b]"}
if {![llength $park] && ![llength $other]} {puts "  no branch names the issue"}
set jq {"\(.title) (\(.state))\n" + ([.comments[-3:][] | "--- \(.author.login), \(.createdAt):\n\(.body)"] | join("\n"))}
if {![catch {exec gh issue view $n -R beetlebugorg/tile57 --json title,state,comments --jq $jq} text]} {puts $text}

# The worktree goes to $DEV_WORKTREES, else beside the main checkout.
if {$dir eq ""} {
    if {[info exists env(DEV_WORKTREES)] && $env(DEV_WORKTREES) ne ""} {
        set dir [file join $env(DEV_WORKTREES) tile57-$n]
    } else {
        set dir [file join [file dirname [file dirname [file normalize [file join $root [git rev-parse --git-common-dir]]]]] tile57-$n]
    }
}
if {[file exists $dir]} {puts stderr "start: $dir exists: continue there, or give -dir"; exit 1}
if {![llength $park]} {
    if {$name eq ""} {puts stderr "start: no branch of the issue yet: give -name WHAT-CHANGES, such as -name buoy-shows-its-light-colour"; exit 1}
    set why [badName $name]
    if {$why ne ""} {puts stderr "start: -name $name: $why"; exit 1}
}
if {[llength $park]} {
    set branch [lindex $park 0]
    git worktree add -q -B $branch $dir refs/remotes/origin/$branch
    if {[catch {exec git -C $dir rebase -q origin/main} err]} {
        catch {exec git -C $dir rebase --abort}
        puts "start: $branch does not rebase on main: rebase it by hand ($err)"
    }
    puts "start: $dir on $branch, from the work of origin"
} else {
    set branch $kind/$n-$name
    git worktree add -q -b $branch $dir origin/main
    puts "start: $dir on $branch, from origin/main"
}
if {[catch {exec -ignorestderr git -C $dir submodule update -q --init --recursive} err]} {
    puts "start: the submodules of vendor/ did not update: $err"
}
set cache [expr {[info exists env(TILE57_ZIG_CACHE)] && $env(TILE57_ZIG_CACHE) ne "" ? $env(TILE57_ZIG_CACHE) : [file join $env(HOME) Projects .cache tile57-zig]}]
file mkdir $cache
if {[catch {file link -symbolic [file join $dir .zig-cache] $cache}]} {
    puts "start: no link to the cache: build with zig build --cache-dir $cache"
}
puts "start: push unfinished work to $branch with a note on the issue; to land, push the same commits as land/[string map {/ -} $branch]"
