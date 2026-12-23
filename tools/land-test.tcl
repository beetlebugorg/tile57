# tclsh tools/land-test.tcl: the tests of tools/land.tcl. The lander runs
# it as the check land. It makes a small repository with its own origin and
# a program gh that gives the runs of a file, and it lands there with fake
# checks (TILE57_LAND_FAKE). It exits 1 when a test fails.

set root [file dirname [file dirname [file normalize [info script]]]]
source [file join $root tools land.tcl]

set failed 0
proc check {what ok {detail ""}} {
    puts "[expr {$ok ? {ok  } : {FAIL}}] $what"
    if {!$ok} {incr ::failed; if {$detail ne ""} {puts "     [string map [list \n "\n     "] $detail]"}}
}

proc spew {path text} {
    file mkdir [file dirname $path]
    set f [open $path w]; puts -nonewline $f $text; close $f
}
proc slurp {path} {set f [open $path]; set t [read $f]; close $f; return $t}

# ---- each command of CI is in the lander ----

# The commands of the `run:` lines of a workflow. A block (`run: |`) is not
# in the form that this test reads, so it is a failure, never a pass.
proc ciCommands {text} {
    set out {}
    foreach line [split $text \n] {
        if {[regexp {^\s*(?:- )?run:\s*(.*?)\s*$} $line -> c]} {lappend out $c}
    }
    return $out
}

set all {}
dict for {name v} $land::checks {lappend all [string map {{"$ZIG"} zig} [lindex $v 1]]}
set commands [ciCommands [slurp [file join $root .github workflows ci.yml]]]
check "ci.yml has commands" [expr {[llength $commands] >= 5}] $commands
foreach c $commands {
    set want [string map {{${{ matrix.target }}} {$t}} $c]
    set in 0
    foreach have $all {if {[string first $want $have] >= 0} {set in 1}}
    check "the lander has: $c" $in "add it to the table checks of tools/land.tcl"
}
foreach n [concat {*}$land::lanes] {check "the lane has a real check: $n" [dict exists $land::checks $n]}
foreach f {src/tile57.zig vendor/x.c scripts/package-release.sh build.zig} {
    check "a change of $f runs the safe mode" [expr {"safe" in [land::plan [list $f] 0]}]
}

# A host with no user bus fails each check on the branch and on main. That
# is a fault of the host: as a plain failure it lets the land pass.
close [file tempfile log land-test]
spew $log "Failed to connect to bus: No medium found\n"
check "a missing user bus is a fault of the host" [expr {[land::infraFault $log] ne ""}]
file delete $log

# ---- a land in a small repository ----

close [file tempfile tmp land-test]
file delete $tmp
file mkdir $tmp
set repo [file join $tmp repo]
set bin [file join $tmp bin]
proc git {args} {
    exec -ignorestderr git -C $::repo -c user.name=Test -c user.email=test@example.com -c commit.gpgsign=false {*}$args
}
# The runs of main that GitHub gives: NAME CONCLUSION SHA in each line, the
# newest first. The word `down` makes gh fail.
proc github {args} {
    set f [open [file join $::tmp runs] w]
    foreach r $args {
        lassign $r name conclusion sha
        puts $f [join [list $name $conclusion $sha https://example.com/$sha] \t]
    }
    close $f
}
# Runs the lander. Gives {exit output seconds}.
proc lander {fail args} {
    set t0 [clock milliseconds]
    set code [catch {
        exec env "PATH=$::bin:$::env(PATH)" DEV_WORKTREES=[file join $::tmp wt] \
            TILE57_ZIG_CACHE=[file join $::tmp cache] TILE57_LAND_FAKE=0.2 "TILE57_LAND_FAKE_FAIL=$fail" \
            [info nameofexecutable] [file join $::repo tools land.tcl] {*}$args 2>@1
    } out]
    list $code $out [expr {([clock milliseconds] - $t0) / 1000.0}]
}

try {
    file mkdir $bin [file join $tmp wt]
    spew [file join $bin gh] "#!/bin/sh\n\[ -e '$tmp/down' ] && { echo 'no network'; exit 1; }\ncat '$tmp/runs'\n"
    spew [file join $bin systemd-run] "#!/bin/sh\necho 'Failed to connect to bus: No medium found'; exit 1\n"
    foreach f {gh systemd-run} {file attributes [file join $bin $f] -permissions 0755}
    exec git init -q --bare -b main [file join $tmp origin.git]
    exec git init -q -b main $repo
    spew [file join $repo tools land.tcl] [slurp [file join $root tools land.tcl]]
    git add tools/land.tcl
    git commit -q -m "Start"
    git remote add origin [file join $tmp origin.git]
    git push -q origin main
    git checkout -q -b fix
    spew [file join $repo src a.zig] "// a\n"
    git add src/a.zig
    git commit -q -m "Change a"

    github {CI success aaa} {CI failure bbb} {Docs success aaa}
    lassign [lander "" fix] code out secs
    check "a green main lands" [expr {$code == 0 && [string match "*fix landed in*" $out]}] $out
    check "a green main prints no warning" [expr {![string match "*RED*" $out]}] $out
    check "with no user bus, the checks run with no cap" [expr {[string match "*no memory cap*" $out] && ![string match "*fails on main too*" $out]}] $out
    check "the land runs the safe mode" [regexp -line {^ok +safe } $out] $out
    # The main lane has fmt, repo, test, wasm, and go. The check safe runs beside.
    set at [lsearch -regexp [split $out \n] {^ok +safe }]
    check "the safe mode runs beside the other checks" [expr {$at >= 0 && $at < [lsearch -regexp [split $out \n] {^ok +test }]}] $out

    # The safe mode is ok on main, so that the branch breaks it.
    spew [file join $repo .git tile57-land main-[git rev-parse main].tsv] "safe ok\n"
    lassign [lander "safe" fix] code out
    check "a failure of the safe mode stops the land" [expr {$code == 1 && [string match "*the checks failed (safe*" $out]}] $out

    github {CI cancelled ddd} {CI failure ccc} {CI failure bbb} {CI success aaa} {Docs success ccc}
    lassign [lander "" fix] code out
    check "a red main stops the land" [expr {$code == 1 && ![string match "*landed in*" $out]}] $out
    check "a red main stops it before the checks" [expr {![regexp -line {^ok } $out]}] $out
    check "the message gives the workflow, the run, and the count" \
        [string match "*MAIN IS RED*CI: failure on ccc, 2 failed runs since bbb: https://example.com/ccc*" $out] $out
    lassign [lander "" fix -red] code out
    check "-red lands on a red main" [expr {$code == 0 && [string match "*fix landed in*" $out]}] $out
    check "-red says at the end that main is red" [string match "*landed in*MAIN IS RED*" $out] $out
    lassign [lander "" fix -dry] code out
    check "a dry run goes on, and says at the end that main is red" [expr {$code == 0 && [string match "*passed*MAIN IS RED*" $out]}] $out

    github {CI timed_out ccc}
    lassign [lander "" fix] code out
    check "a run that timed out is red" [expr {$code == 1 && [string match "*MAIN IS RED*" $out]}] $out

    spew [file join $tmp down] ""
    lassign [lander "" fix] code out
    check "with no answer of GitHub, the land goes on and says so" \
        [expr {$code == 0 && [string match "*landed in*GitHub gave no state of main: no network*" $out]}] $out
    file delete [file join $tmp down]
    github
    lassign [lander "" fix -dry] code out
    check "with no run of main, the state is unknown, never green" [string match "*GitHub gave no finished run of main*" $out] $out
} finally {
    file delete -force $tmp
}

if {$failed} {puts "land-test: $failed tests failed"; exit 1}
puts "land-test: all tests passed"
