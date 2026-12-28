# The tests of app/places.tcl, and of "catalogue-cases.sh places", which
# writes its files.

namespace eval placesunit {
    variable charts "US1AAA 3000000 -130.0 20.0 -120.0 30.0\nUS5CHS 12000 -80.0 32.7 -79.9 32.8\nUS5GUM 10000 144.6 13.4 144.7 13.5\n"
    variable items "symbol BOYCAN11 3 base\nsymbol FOULGD51 1 lights\n"
    variable rows "US1AAA 2 -125.00000 25.00000\nUS1AAA 5 -124.50000 25.50000\nUS5CHS 40 -79.95000 32.75000\nUS5GUM 1 144.65000 13.45000\n"
}
proc placesunit::load {} {
    variable charts; variable items; variable rows
    symbology::places read $charts $items
    symbology::places rows $rows
}

proc placesunit::groups {rows view w h} {
    set squares [symbology::places squares $rows [symbology::places step [lindex $view 2]]]
    symbology::places groups $squares $view $w $h
}

test places-counts {
    equal [symbology::places read $placesunit::charts $placesunit::items] 2
    equal [symbology::places total] 3
    equal [symbology::places count symbol BOYCAN11] {3 base}
    equal [symbology::places count symbol FOULGD51] {1 lights}
    equal [symbology::places count pattern BOYCAN11] {}
    equal [symbology::places chart US5CHS] {12000 -80.0 32.7 -79.9 32.8}
    equal [symbology::places chart US5NONE] {}
    equal [symbology::places file linestyle CTYARE51] places/linestyle-CTYARE51.txt
}

# An item with no place gets the true reason.
test places-why {
    placesunit::load
    equal [symbology::places why symbol BOYCAR01 {state absent}] \
        "The rules draw BOYCAR01 on none of the 3 NOAA charts."
    equal [symbology::places why symbol CLIFFSUB2 {state cases cases x}] \
        "The rules draw CLIFFSUB2 on none of the 3 NOAA charts."
    equal [symbology::places why symbol EMAREMG1 {state cases cases x in {linestyle MARSYS51}}] \
        "EMAREMG1 is a part of the line style MARSYS51. The page Where of MARSYS51 shows the places."
    foreach {kind id look words} {
        symbol SOUNDG56 {state absent} "The list has no place for SOUNDG56. The list has the depths of dangers*"
        symbol SOUNDS20 {state variant near {}} "The list has no place for SOUNDS20.*does not count them."
        pattern DIAMOND1 {state absent} "*mariner setting*does not count it."
        symbol SCALEB10 {state display} "The chart display draws SCALEB10 itself*"
    } {
        set text [symbology::places why $kind $id $look]
        check {[string match $words $text]} "$id: $text"
        check {![string match "*none of the*" $text]} "$id: $text"
    }
    equal [symbology::places soundings BOYCAN11] ""
    symbology::places read $placesunit::charts "symbol DSCWTR01 0 norule\n"
    equal [symbology::places count symbol DSCWTR01] {}
    equal [symbology::places why symbol DSCWTR01 {state absent}] \
        "No rule draws DSCWTR01. The catalogue has it, but no chart can show it."
    placesunit::load
}

# Guam is left of California, and California left of Charleston.
test places-pacific-in-the-middle {
    set x {}
    foreach r [placesunit::load] {lappend x [lindex $r 4]}
    lassign $x ca - chs guam
    check {$guam < $ca && $ca < $chs} "guam $guam california $ca charleston $chs"
    foreach v $x {check {$v >= 0.5 && $v <= 1.5}}
}

test places-px-both-ways {
    set view {1.1 0.4 5.3}
    lassign [symbology::places px 1.12 0.39 $view 600 300] px py
    lassign [symbology::places at $px $py $view 600 300] x y
    check {abs($x - 1.12) < 1e-9 && abs($y - 0.39) < 1e-9} "$x $y"
    equal [symbology::places px 1.1 0.4 $view 600 300] {300.0 150.0}
}

test places-fit-shows-each-place {
    set rows [placesunit::load]
    foreach {w h} {600 300 300 500 200 160} {
        set view [symbology::places fit $rows $w $h]
        foreach r $rows {
            lassign [symbology::places px {*}[lrange $r 4 5] $view $w $h] x y
            check {$x >= 0 && $x <= $w && $y >= 0 && $y <= $h} "[lindex $r 0] at $x $y of $w $h"
        }
        # Each chart is in one square, and the numbers have them all.
        set sum 0
        foreach g [placesunit::groups $rows $view $w $h] {incr sum [dict get $g count]}
        check {$sum >= 3} "$w $h has $sum"
    }
}

test places-most-leaves-the-far-ones {
    set rows {}
    for {set i 0} {$i < 200} {incr i} {lappend rows [list US5$i 1 0 0 [expr {1.2 + $i / 2000.0}] [expr {0.4 + $i / 4000.0}]]}
    set far [list US5FAR 1 0 0 1.32 0.75]
    set got [symbology::places most [linsert $rows 50 $far]]
    check {$far ni $got && [llength $got] > 190} "[llength $got] rows"
    # A few places: all of them count.
    equal [symbology::places most [lrange $rows 0 20]] [lrange $rows 0 20]
}

test places-group-counts-charts-not-places {
    set rows [placesunit::load]
    # A map of half the world: the two rows of US1AAA are one chart.
    set groups [placesunit::groups [lrange $rows 0 1] {1.15 0.42 2} 600 400]
    equal [llength $groups] 1
    equal [dict get [lindex $groups 0] count] 1
    equal [llength [dict get [lindex $groups 0] rows]] 2
}

test places-squares-have-room-for-the-number {
    set rows [placesunit::load]
    foreach zoom {1 2.1 2.9 3.3 7.77} {
        foreach g [placesunit::groups $rows [list {*}[lrange [lindex $rows 0] 4 5] $zoom] 600 400] {
            set side [expr {[dict get $g x1] - [dict get $g x0]}]
            check {$side >= 26 && $side < 52.1} "zoom $zoom has $side px"
        }
    }
}

test places-squares-stay-on-a-move {
    set rows [placesunit::load]
    set view {1.15 0.42 4}
    set a [lmap g [placesunit::groups $rows $view 900 600] {list [dict get $g count] [dict get $g x0]}]
    set b [lmap g [placesunit::groups $rows [symbology::places move $view 10 0] 900 600] {list [dict get $g count] [expr {[dict get $g x0] - 10}]}]
    check {[llength $a] > 0 && [llength $a] == [llength $b]} "$a, $b"
    foreach g $a h $b {
        equal [lindex $g 0] [lindex $h 0]
        check {abs([lindex $g 1] - [lindex $h 1]) < 1e-6}
    }
}

test places-nearer-keeps-the-place-under-the-pointer {
    set view {1.15 0.42 4}
    set was [symbology::places at 123 77 $view 600 400]
    set now [symbology::places at 123 77 [symbology::places nearer $view 600 400 123 77 1.5] 600 400]
    foreach a $was b $now {check {abs($a - $b) < 1e-9} "$was $now"}
    equal [lindex [symbology::places nearer $view 600 400 0 0 99] 2] 15
    equal [lindex [symbology::places nearer $view 600 400 0 0 -99] 2] 0
}

test places-charts-of-the-map {
    set rows [placesunit::load]
    set all [symbology::places charts $rows [symbology::places fit $rows 600 300] 600 300]
    equal [lmap c $all {lrange $c 0 1}] {{US5CHS 40} {US1AAA 7} {US5GUM 1}}
    # The place is the one with the most marks.
    equal [lrange [lindex $all 1] 2 3] {-124.50000 25.50000}
    equal [lmap c [symbology::places charts $rows [list {*}[lrange [lindex $rows 2] 4 5] 8] 600 300] {lindex $c 0}] US5CHS
}

test places-boxes-merge {
    symbology::places read "US5A 12000 -80.0 32.0 -79.5 32.25\nUS5B 12000 -79.75 32.0 -79.25 32.25\nUS1C 3000000 -90 20 -80 30\n" {}
    set boxes [symbology::places boxes]
    equal [llength $boxes] 1
    lassign [lindex $boxes 0] x0 y0 x1 y1
    check {abs($x1 - $x0 - 0.75 / 360) < 1e-9} "width [expr {($x1 - $x0) * 360}]"
}

test places-words {
    equal [lmap n {7 999 1234 12345} {symbology::places short $n}] {7 999 1.2k 12k}
    equal [symbology::places zoom 12000] 15.5
    equal [symbology::places zoom 3000000] 9
    equal [symbology::places zoom 1000] 17
    equal [symbology::cases number 1234567] 1,234,567
}

# The script, from an index in a file: no chart and no program is needed.
test places-script {
    set dir [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] tile57-places-[pid]]
    file mkdir $dir
    set ch [open [file join $dir index.txt] w]
    foreach line {
        {C US5AAA 1 0 12000 -80.5 32.0 -79.5 33.0}
        {I US5AAA s BOYCAN11 3}
        {X US5AAA s BOYCAN11 -80.100000 32.500000 {} 1 base}
        {X US5AAA s BOYCAN11 -80.200000 32.600000 {} 1 base}
        {X US5AAA s BOYCAN11 -79.900000 32.500000 {} 1 base}
        {X US5AAA s BOYCAN11 -79.900000 32.500000 {} 1 plain}
        {X US5AAA s LIGHTS82 -79.900000 32.500000 {} 1 lights}
        {X US5AAA l dashed -79.900000 32.500000 {} 1 base}
        {C US5BBB 1 0 22000 -70.0 40.0 -69.0 41.0}
        {X US5BBB s BOYCAN11 -69.500000 40.500000 {} 1 base}
        {C US5AAA 1 0 12000 -80.5 32.0 -79.5 33.0}
        {X US5AAA s BOYCAN11 -80.100000 32.500000 {} 1 base}
    } {puts $ch [join $line \t]}
    close $ch
    set code [catch {
        exec sh [file join $unit::here .. .. .. scripts catalogue-cases.sh] places -o $dir [file join $dir index.txt]
    } said]
    set got {}
    foreach f {charts items symbol-BOYCAN11 symbol-LIGHTS82} {
        if {![catch {open [file join $dir places $f.txt]} ch]} {
            lappend got [split [string trim [read $ch]] \n]
            close $ch
        }
    }
    set files [lsort [lmap f [glob -nocomplain -directory [file join $dir places] *] {file tail $f}]]
    file delete -force $dir
    check {$code == 0} $said
    equal $files {charts.txt items.txt symbol-BOYCAN11.txt symbol-LIGHTS82.txt}
    equal $got [list {*}{
        {{US5AAA 12000 -80.5 32.0 -79.5 33.0} {US5BBB 22000 -70.0 40.0 -69.0 41.0}}
        {{symbol BOYCAN11 2 base} {symbol LIGHTS82 1 lights}}
        {{US5AAA 1 -79.90000 32.50000} {US5AAA 2 -80.10000 32.50000} {US5BBB 1 -69.50000 40.50000}}
        {{US5AAA 1 -79.90000 32.50000}}}]
}

# A small catalogue: the names that a rule has, joins, or uses by a line
# style count as drawn. A comment does not.
test places-script-names-what-no-rule-draws {
    close [file tempfile dir]
    file delete $dir
    foreach {path text} {
        cat/Symbols/BOYCAN11.svg "" cat/Symbols/CRANES01.svg "" cat/Symbols/CRANES11.svg ""
        cat/Symbols/SOUNDG11.svg "" cat/Symbols/INLINE01.svg "" cat/Symbols/INIDLE01.svg ""
        cat/LineStyles/USED1.xml {<symbol reference="INLINE01"/>}
        cat/LineStyles/IDLE1.xml {<symbol reference="INIDLE01"/>}
        cat/Rules/A.lua "x('PointInstruction:BOYCAN11')\nx('CRANES0' .. s)\n--x('CRANES1' .. s)\nx('LineInstruction:USED1')\n"
        index.txt "C\tUS5AAA\t1\t0\t12000\t-80.5\t32.0\t-79.5\t33.0\n"
    } {
        file mkdir [file dirname [file join $dir $path]]
        set ch [open [file join $dir $path] w]; puts -nonewline $ch [subst -nocommands -novariables $text]; close $ch
    }
    set code [catch {
        exec sh [file join $unit::here .. .. .. scripts catalogue-cases.sh] places -o $dir -catalog [file join $dir cat] [file join $dir index.txt]
    } said]
    set got ""
    if {!$code} {set ch [open [file join $dir places items.txt]]; set got [split [string trim [read $ch]] \n]; close $ch}
    file delete -force $dir
    check {$code == 0} $said
    equal $got {{symbol CRANES11 0 norule} {symbol INIDLE01 0 norule} {linestyle IDLE1 0 norule}}
}

test places-bytes-in-words {
    equal [lmap n {0 1499 451022 999499 999500 12345678} {symbology::places bytes $n}] \
        {{0 KB} {1 KB} {451 KB} {999 KB} {1.0 MB} {12.3 MB}}
}

test places-coast-gives-the-lines-of-a-part {
    equal [lmap z {0 3.8 6 7.8 15} {symbology::places level $z}] {world far middle near near}
    equal [symbology::places shore near {0 0 2 1}] {}
    equal [symbology::places coast near "10 20 30 40 10 20 30 40\n500 500 600 600 500 600 600 500\n\n"] 2
    equal [symbology::places shore near {0.00055 0 0.00058 1}] {{500 600 600 500}}
    equal [llength [symbology::places shore near {0 0 2 1}]] 2
    equal [symbology::places shore near {0.0007 0 1 1}] {}
    symbology::places coast near ""
}

# The coast of a place comes from the most detailed chart that a level takes,
# and lines that meet are one line. Program TILE57 is a script here.
test places-script-writes-the-coast {
    close [file tempfile dir]
    file delete $dir
    set line {{"type":"Feature","geometry":{"type":"LineString","coordinates":[%s]},"properties":{}}}
    foreach {name parts} {
        US1AAA {{[-75.0,30.0],[-75.0,31.0]} {[-60.0,30.0],[-60.0,31.0]}}
        US3BBB {{[-75.01,30.0],[-75.01,30.5]} {[-75.01,31.0],[-75.01,30.5]}}
        US5CCC {{[-50.0,30.0],[-50.0,31.0]}}
    } {
        file mkdir $dir/enc
        close [open $dir/enc/$name.000 w]
        set ch [open $dir/$name.json w]
        puts $ch "{\"type\":\"FeatureCollection\",\"features\":\[[join [lmap p $parts {format $line $p}] ,]\]}"
        close $ch
    }
    set ch [open $dir/index.txt w]
    puts $ch "C\tUS1AAA\t1\t0\t3000000\t-80\t20\t-50\t40\nC\tUS3BBB\t1\t0\t180000\t-76\t30\t-75\t31\nC\tUS5CCC\t1\t0\t12000\t-51\t30\t-50\t31"
    close $ch
    set ch [open $dir/tile57 w]
    puts $ch "#!/bin/sh\n\[ \"\$1\" = features \] || exit 0\nn=\${2##*/}\ncat \"$dir/\${n%.000}.json\""
    close $ch
    file attributes $dir/tile57 -permissions 0755
    set had [info exists ::env(TILE57)]
    if {$had} {set old $::env(TILE57)}
    set ::env(TILE57) $dir/tile57
    set code [catch {
        exec sh [file join $unit::here .. .. .. scripts catalogue-cases.sh] places -o $dir $dir/index.txt $dir/enc
    } said]
    if {$had} {set ::env(TILE57) $old} else {unset ::env(TILE57)}
    foreach level {world near} {
        set got($level) {}
        if {!$code} {set ch [open $dir/places/coast-$level.txt]; set got($level) [lsort [split [string trim [read $ch]] \n]]; close $ch}
    }
    file delete -force $dir
    check {$code == 0} $said
    # 75 W is 1291667, and 75.01 W is 1291639. 30 N is 412575, and 31 N 409351.
    equal [lmap l $got(world) {lrange $l 0 3}] {{1291667 409351 1291667 412575} {1333333 409351 1333333 412575}}
    equal [lmap l $got(near) {lrange $l 0 3}] {{1291639 409351 1291639 412575} {1333333 409351 1333333 412575}}
}
