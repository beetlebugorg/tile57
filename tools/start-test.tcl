# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of tools/start.tcl and the names of its branches,
# KIND/NUMBER-WHAT-CHANGES (Jeremy, 2026-12-23). Each case runs the
# tools/start.tcl of this tree in a clone of a bare origin in a temp
# folder:
#
# - a new branch is fix/N-NAME, or KIND/N-NAME with -kind, and the last
#   line names the branch land/KIND-N-NAME;
# - a name with capitals, with fewer than three or more than six words,
#   or with a counter at the end, an unknown kind, and no name for an
#   issue with no branch, each stop with the reason;
# - the work of an issue on origin, as KIND/N-* or as the older park/N-*,
#   is listed, and the worktree is made from the newest, with its name; a
#   branch of issue N0 is not a branch of issue N.
#
#   tclsh tools/start-test.tcl
# It needs git on the PATH.
set top [file dirname [file dirname [file normalize [info script]]]]
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] start-test-[pid]]
file delete -force $tmp
file mkdir $tmp
set fails 0
proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}
proc wfile {path text} {
    file mkdir [file dirname $path]
    set f [open $path w]
    puts -nonewline $f $text
    close $f
}
proc g {dir args} { exec git -C $dir {*}$args 2>@1 }

# A bare origin, and a clone with the tools/start.tcl of this tree.
set origin [file join $tmp origin.git]
set wc [file join $tmp wc]
exec git init -q --bare -b main $origin
exec git clone -q $origin $wc 2>@1
g $wc config user.name Test
g $wc config user.email test@example.org
file mkdir $wc/tools
file copy $top/tools/start.tcl $wc/tools/start.tcl
wfile $wc/README.md "test repo\n"
g $wc add -A
g $wc commit -q -m "Start"
g $wc push -q origin main
# gh asks a host that does not exist for the issue, and fails at once.
set env(GH_HOST) gh.invalid
set env(DEV_WORKTREES) [file join $tmp wt]
set env(TILE57_ZIG_CACHE) [file join $tmp cache]

# tools/start.tcl ARGS in the clone: {exit-code output}.
proc start {args} {
    global wc
    set rc [catch {exec [info nameofexecutable] $wc/tools/start.tcl {*}$args 2>@1} out]
    list $rc $out
}
# A branch of origin with one commit, made at the time `when`.
proc branch {name when} {
    global wc env
    g $wc checkout -q -B work origin/main
    wfile $wc/[string map {/ -} $name].txt "$name\n"
    g $wc add -A
    set env(GIT_COMMITTER_DATE) $when
    try {
        g $wc commit -q -m "Work on $name"
    } finally {
        unset env(GIT_COMMITTER_DATE)
    }
    g $wc push -q origin work:refs/heads/$name
    g $wc checkout -q main
}
proc branchOf {dir} { g $dir rev-parse --abbrev-ref HEAD }

# A new branch.
lassign [start 5 -name buoy-shows-its-light-colour] rc out
set wt5 [file join $tmp wt tile57-5]
check "new: exit code" $rc 0
if {$rc} { puts $out }
check "new: fix/ by default" [branchOf $wt5] fix/5-buoy-shows-its-light-colour
check "new: the land branch" [string match "*land/fix-5-buoy-shows-its-light-colour*" $out] 1
lassign [start 6 -kind speed -name load-photo-from-binary] rc out
check "new: -kind speed" [list $rc [branchOf [file join $tmp wt tile57-6]]] {0 speed/6-load-photo-from-binary}

# Names and kinds that are no good.
foreach {name args want} {
    "no name"             {7}                                  "*give -name WHAT-CHANGES*"
    "one word"            {8 -name buoy}                       "*three to six words*(1 now)*"
    "seven words"         {8 -name a-b-c-d-e-f-g}              "*three to six words*(7 now)*"
    "a counter"           {8 -name buoy-shows-light-2}          "*no counter at the end*"
    "capitals"            {8 -name Buoy-Shows-Light}            "*small letters*"
    "an unknown kind"     {8 -kind wip -name buoy-shows-light}  "*-kind is one of fix, feature, speed, docs, tool*"
} {
    lassign [start {*}$args] rc out
    check "refused: $name" [list $rc [string match $want $out] [file exists [file join $tmp wt tile57-[lindex $args 0]]]] {1 1 0}
}

# The work of an issue on origin: the newest branch, with its own name,
# and each one in the list. A branch of issue 90 is not one of issue 9.
branch park/9-parked-before-the-rule "2026-12-20T10:00:00Z"
branch fix/9-older-try-of-the-fix "2026-12-21T10:00:00Z"
branch tool/9-newest-work-on-it "2026-12-22T10:00:00Z"
branch fix/90-work-of-another-issue "2026-12-23T10:00:00Z"
lassign [start 9 -name never-used-here] rc out
set wt9 [file join $tmp wt tile57-9]
check "work: exit code" $rc 0
check "work: the newest branch, with its name" [branchOf $wt9] tool/9-newest-work-on-it
check "work: each branch of the issue is listed" [lmap b {park/9-parked-before-the-rule fix/9-older-try-of-the-fix tool/9-newest-work-on-it} {string match "*work   $b *" $out}] {1 1 1}
check "work: no branch of issue 90" [string match "*90-work-of-another-issue*" $out] 0
check "work: its file is there" [file exists [file join $wt9 tool-9-newest-work-on-it.txt]] 1
branch park/10-parked-before-the-rule "2026-12-20T10:00:00Z"
lassign [start 10] rc out
check "work: an old park/ branch keeps its name" [list $rc [branchOf [file join $tmp wt tile57-10]]] {0 park/10-parked-before-the-rule}

if {!$fails && ![info exists env(KEEP)]} { file delete -force $tmp }
puts [expr {$fails ? "start: $fails failed" : "start: all passed"}]
exit [expr {$fails > 0}]
