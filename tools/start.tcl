# tclsh tools/start.tcl N: the start of the work on issue N (AGENTS.md).
# Unfinished work lives only as a branch park/N-NAME of origin, so the
# next session continues it and does not do it again. It runs in tclsh
# 8.6 or later.
#
#   tclsh tools/start.tcl 2301               the worktree for issue 2301
#   tclsh tools/start.tcl 2301 -name canvas  a new branch issue-2301-canvas
#   tclsh tools/start.tcl 2301 -dir DIR      the worktree in DIR
#
# It prints the branches of origin for the issue: park/N-*, and each
# branch land/*, wip/*, or wrapup/* with a commit that names #N. Then it
# prints the last 3 comments of the issue. When a branch park/N-* exists,
# it makes the worktree from the newest one, rebased on origin/main.
# Else it makes the worktree from origin/main (default folder: tile57-N in
# $DEV_WORKTREES, else in /data/fx, else beside the main checkout). The .zig-cache of the worktree is a link to
# the shared cache of the repo, ~/Projects/.cache/tile57-zig
# ($TILE57_ZIG_CACHE), as in tools/land.tcl.

set root [file dirname [file dirname [file normalize [info script]]]]
proc git {args} {exec git -C $::root {*}$args}

lassign {"" "" ""} n name dir
for {set i 0} {$i < [llength $argv]} {incr i} {
    set a [lindex $argv $i]
    switch -- $a {
        -name {set name [lindex $argv [incr i]]}
        -dir {set dir [lindex $argv [incr i]]}
        default {set n $a}
    }
}
if {![string is integer -strict $n]} {
    puts stderr "use: tclsh tools/start.tcl N ?-name NAME? ?-dir DIR?"
    exit 2
}
git fetch -q --prune origin +refs/heads/main:refs/remotes/origin/main \
    +refs/heads/park/*:refs/remotes/origin/park/* +refs/heads/land/*:refs/remotes/origin/land/* \
    +refs/heads/wip/*:refs/remotes/origin/wip/* +refs/heads/wrapup/*:refs/remotes/origin/wrapup/*
set park {}
foreach b [split [git for-each-ref --sort=-committerdate --format=%(refname:lstrip=3) refs/remotes/origin/park/$n-*] \n] {
    if {$b ne ""} {lappend park $b}
}
set other {}
foreach kind {land wip wrapup} {
    foreach b [split [git for-each-ref --format=%(refname:lstrip=3) refs/remotes/origin/$kind] \n] {
        if {$b eq ""} continue
        if {[regexp "(^|\[^\\w/&\])#$n\\M" [git log --format=%B origin/main..refs/remotes/origin/$b]]} {lappend other $b}
    }
}
puts "issue #$n"
foreach b $park {puts "  park   $b  [git log -1 {--format=%cr %s} refs/remotes/origin/$b]"}
foreach b $other {puts "  other  $b  [git log -1 {--format=%cr %s} refs/remotes/origin/$b]"}
if {![llength $park] && ![llength $other]} {puts "  no branch names the issue"}
set jq {"\(.title) (\(.state))\n" + ([.comments[-3:][] | "--- \(.author.login), \(.createdAt):\n\(.body)"] | join("\n"))}
if {![catch {exec gh issue view $n -R beetlebugorg/tile57 --json title,state,comments --jq $jq} text]} {puts $text}

# The worktree goes to $DEV_WORKTREES, else to /data/fx when the host has
# it (a second disk), else beside the main checkout.
if {$dir eq ""} {
    if {[info exists env(DEV_WORKTREES)] && $env(DEV_WORKTREES) ne ""} {
        set dir [file join $env(DEV_WORKTREES) tile57-$n]
    } elseif {[file isdirectory /data/fx]} {
        set dir [file join /data/fx tile57-$n]
    } else {
        set dir [file join [file dirname [file dirname [file normalize [file join $root [git rev-parse --git-common-dir]]]]] tile57-$n]
    }
}
if {[file exists $dir]} {puts stderr "start: $dir exists: continue there, or give -dir"; exit 1}
if {[llength $park]} {
    set branch [lindex $park 0]
    git worktree add -q -B $branch $dir refs/remotes/origin/$branch
    if {[catch {exec git -C $dir rebase -q origin/main} err]} {
        catch {exec git -C $dir rebase --abort}
        puts "start: $branch does not rebase on main: rebase it by hand ($err)"
    }
    puts "start: $dir on $branch, from the parked work"
} else {
    set branch issue-$n[expr {$name eq "" ? "" : "-$name"}]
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
puts "start: park unfinished work as park/$n-NAME with a note on the issue; land with tclsh tools/land.tcl $branch"
