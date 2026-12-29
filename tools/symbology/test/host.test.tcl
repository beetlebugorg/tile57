# The checks of the host: the app:: package, the engine commands, the test
# mode, and the capabilities of the app.

set fixtures [harness::dir]/fixtures

# The default ground file is docs/catalogue/ground.json below the current
# folder. A run from another folder has no ground file and no read root.
testConstraint ground [expr {[dict get [app::config] ground] ne ""}]
if {![testConstraint ground]} {
    puts "host-2.1, host-2.2: skip: no ground file; run from the repo root or give --ground FILE"
}

# The sample chart is there in a run from the root of the repository.
testConstraint sample [expr {![catch {app::read US5MD1MC.000}]}]

test host-1.1 {app::prefs set, then a second process reads the value} -body {
    set v "probe-[clock microseconds]"
    app::prefs set test.probe $v
    lassign [app::test::run $fixtures/prefs-read.tcl] code out
    list $code [string match "*probe=$v*" $out]
} -result {0 1}

test host-1.2 {app::prefs get gives the default for a missing key} -body {
    app::prefs get test.missing fallback
} -result fallback

test host-1.3 {app::prefs get with no default fails for a missing key} -body {
    app::prefs get test.missing
} -returnCodes error -result {no preference "test.missing"}

test host-2.1 {app::read reads the ground file} -constraints ground -body {
    set ground [app::json decode [app::read [dict get [app::config] ground]]]
    expr {[llength [dict get $ground items]] > 100}
} -result 1

test host-2.2 {app::read refuses a path outside the read roots} -constraints ground -body {
    app::read ../../AGENTS.md
} -returnCodes error -result {path "../../AGENTS.md" is outside the read roots}

test host-2.3 {app::read refuses an absolute path} -body {
    app::read /etc/passwd
} -returnCodes error -match glob -result {bad path "/etc/passwd"*}

test host-2.4 {app::dropped gives the name and the bytes of a chart file} -constraints sample -body {
    set d [app::dropped bindings/go/testdata/US5MD1MC.000]
    list [dict get $d name] [string length [dict get $d bytes]]
} -result {US5MD1MC.000 1559594}

test host-2.5 {app::dropped refuses a file that is no chart, and one that is not there} -constraints sample -body {
    list [catch {app::dropped docs/catalogue/ground.json} m] $m [catch {app::dropped none.000} m] $m
} -result {1 {"ground.json" is not a chart: a chart is a .000 or a .pmtiles file} 1 {cannot read "none.000": FileNotFound}}

test host-3.1 {app::json decode gives dicts and lists} -body {
    set d [app::json decode {{"a": {"b": [1, 2, {"c": "x"}]}, "t": true, "n": null}}]
    list [dict get $d a b] [lindex [dict get $d a b] 2] [dict get $d t] [dict get $d n]
} -result {{1 2 {c x}} {c x} 1 {}}

test host-4.1 {ztk::snapshot . gives PNG data} -body {
    string range [binary decode base64 [ztk::snapshot .]] 0 7
} -result "\x89PNG\r\n\x1a\n"

# The status text of the start, also after the tests of another file.
harness::restore
test host-4.2 {the window has the version and the counts} -body {
    list [string match "tile57 *" [ztk::tooltip $paths::version]] \
        [regexp {^Ready\. \d+ symbols, \d+ line styles, \d+ patterns, \d+ colours\.$} [$paths::statustext cget -text]]
} -result {1 1}

test host-5.1 {app::theme set changes the scheme} -body {
    set before [app::theme]
    app::theme set dark
    set dark [app::theme]
    app::theme set light
    list $dark [app::theme]
} -result {dark light}

test host-5.2 {app::route sets the window title} -body {
    app::route "#symbols/BOYCAN11"
    list [app::route] [wm title .]
} -result [list #symbols/BOYCAN11 "tile57 symbology: #symbols/BOYCAN11"]

test host-5.3 {app::open in a headless run gives the URL and opens nothing} -body {
    app::open https://beetlebug.org/tile57/
} -result https://beetlebug.org/tile57/

test host-5.4 {app::open refuses a URL that is not http or https} -body {
    app::open file:///etc/passwd
} -returnCodes error -match glob -result {bad URL*}

test host-5.5 {app::text gives a file of app/, and no other file} -body {
    list [string match "*app::source*" [app::text main.tcl]] [catch {app::text ../main.zig} m] $m
} -result {1 1 {no file "../main.zig" in app/}}

test host-5.9 {a chart of NOAA: only a good name, only with a folder, and not in a test} -body {
    set out [dict get [app::config] noaa]
    foreach cmd {{size ../../x} {size us5md1mc} {load US5MD1MC} {size US5MD1MC} {state} {folder}} {
        catch {app::noaa {*}$cmd} msg
        lappend out $msg
    }
    set out
} -result {0 {bad chart name "../../x"} {bad chart name "us5md1mc"} {no folder for the charts of NOAA} {no network here} {} {}}

test host-6.1 {the engine gives the PNG bytes of a symbol} -body {
    string range [engine::png symbol BOYCAN11 -size {32 32}] 0 3
} -result "\x89PNG"

test host-6.2 {the engine gives no bytes for an unknown symbol} -body {
    engine::png symbol NOSUCH99
} -result {}

test host-6.3 {the engine lists each kind with an id and a description} -body {
    set out {}
    foreach kind {symbol linestyle pattern color} {
        set first [lindex [engine::list $kind] 0]
        lappend out [expr {[dict exists $first id] && [dict exists $first description]}]
    }
    lappend out [dict exists [lindex [engine::list color] 0] night]
} -result {1 1 1 1 1}

test host-6.4 {the engine gives the cell of each pattern in mm} -body {
    set n 0
    foreach item [engine::list pattern] {
        if {[llength [dict get $item cell]] == 2} {incr n}
    }
    set n
} -result 25

test host-6.5 {a pattern cell over the cap is a named error} -body {
    list [catch {engine::png pattern DIAMOND1 -scale 6 -size {296 296} -ratio 1} m o] \
        [dict get $o -errorcode] $m
} -result {1 {TILE57 BADARG} {the cell of pattern DIAMOND1 is 510 x 978 px; the cap is 854 px}}

# The `load` of ztk loads only its own package Tk, so it is not in the list.
test host-7.1 {the app has no file, channel, exec, or socket command} -body {
    set found {}
    foreach c {open exec socket file source glob cd pwd} {
        if {[llength [info commands ::$c]]} {lappend found $c}
    }
    set found
} -result {}

test host-7.2 {a test file with one failing test exits with 1} -body {
    lassign [app::test::run $fixtures/fail.tcl] code out
    list $code [string match "*1 pass, 1 fail*" $out]
} -result {1 1}

test host-7.3 {no background error} -body {
    update
    set symbology::errors
} -result {}
