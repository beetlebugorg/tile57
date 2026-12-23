# The tests of app/inspect.tcl.

set ::unit::lights {class LIGHTS name Light attributes {
    {acronym COLOUR name Colour type list unit {} values {1 White 3 Red}}
    {acronym HEIGHT name Height type float unit m values {}}
    {acronym SECTR1 name {Sector limit 1} type float unit ° values {}}
    {acronym VALNMR name {Nominal range} type float unit M values {}}
    {acronym OBJNAM name Name type string unit {} values {}}
    {acronym SORDAT name {Source date} type string unit {} values {}}
    {acronym SCAMIN name {Minimum scale} type integer unit {} values {}}}}

test inspect-px-both-ways {
    equal [symbology::inspect px 0 0 0] {128.0 128.0}
    foreach {lon lat zoom} {-117.6965 33.4575 15 179.5 -72.25 9.5 -76.4735 38.972 14} {
        lassign [symbology::inspect lonlat {*}[symbology::inspect px $lon $lat $zoom] $zoom] x y
        check {abs($x - $lon) < 1e-9 && abs($y - $lat) < 1e-9} "$lon $lat $zoom gives $x $y"
    }
}

test inspect-px-scale {
    # One zoom level doubles the px, and north is up.
    lassign [symbology::inspect px 10 50 5] x5 y5
    lassign [symbology::inspect px 10 50 6] x6 y6
    check {abs($x6 - 2 * $x5) < 1e-6 && abs($y6 - 2 * $y5) < 1e-6}
    check {[lindex [symbology::inspect px 10 51 5] 1] < $y5}
}

test inspect-lines {
    equal [symbology::inspect lines {type Point coordinates {1 2}}] {{{1 2}}}
    equal [symbology::inspect lines {type MultiPoint coordinates {{1 2 9.5} {3 4 7}}}] {{{1 2}} {{3 4}}}
    equal [symbology::inspect lines {type LineString coordinates {{1 2} {3 4}}}] {{{1 2} {3 4}}}
    equal [llength [symbology::inspect lines {type Polygon coordinates {{{0 0} {1 0} {0 1} {0 0}} {{.1 .1} {.2 .1} {.1 .2} {.1 .1}}}}]] 2
    equal [symbology::inspect lines {}] {}
}

test inspect-box-and-fit {
    set box [symbology::inspect box {type LineString coordinates {{-76.5 38.9} {-76.4 39.0} {-76.45 38.95}}}]
    equal $box {-76.5 38.9 -76.4 39.0}
    lassign [symbology::inspect fit $box 800 400] lon lat zoom
    lassign [symbology::inspect px -76.5 39.0 $zoom] x0 y0
    lassign [symbology::inspect px -76.4 38.9 $zoom] x1 y1
    check {$x1 - $x0 <= 800 && $y1 - $y0 <= 400} "the box is in the view"
    check {$x1 - $x0 > 790 || $y1 - $y0 > 390} "the box fills the view: [expr {$x1 - $x0}] x [expr {$y1 - $y0}]"
    # One point has no size: the largest zoom.
    equal [lindex [symbology::inspect fit {1 1 1 1} 800 400] 2] 18
}

test inspect-order {
    # A light 2 px away, a line 10 px away, a small and a large area, and the
    # quality of the data.
    set z 14
    lassign [symbology::inspect px -76.45 38.95 $z] x y
    set p [symbology::inspect lonlat [expr {$x + 2}] $y $z]
    set l [list [symbology::inspect lonlat [expr {$x - 50}] [expr {$y + 10}] $z] [symbology::inspect lonlat [expr {$x + 50}] [expr {$y + 10}] $z]]
    set far [symbology::inspect lonlat [expr {$x + 6}] $y $z]
    proc unit::ring {r} {return [list type Polygon coordinates [list [list "-$r -$r" "$r -$r" "$r $r" "-$r $r" "-$r -$r"]]]}
    set hits [list \
        [dict create class M_QUAL geometry [unit::ring 1]] \
        [dict create class DEPARE geometry [unit::ring 5]] \
        [dict create class DEPCNT geometry [list type LineString coordinates $l]] \
        [dict create class ACHARE geometry [unit::ring 2]] \
        [dict create class BOYLAT geometry [list type Point coordinates $far]] \
        [dict create class DAYMAR attrs {} geometry [list type Point coordinates $p]] \
        [dict create class LIGHTS attrs {OBJNAM {Pier Light}} geometry [list type Point coordinates $p]] \
        [dict create class XXXXXX geometry {}]]
    equal [lmap h [symbology::inspect order $hits -76.45 38.95 $z] {dict get $h class}] \
        {LIGHTS DAYMAR BOYLAT DEPCNT ACHARE DEPARE XXXXXX M_QUAL}
}

test inspect-near-a-line-between-its-points {
    set g {type LineString coordinates {{-1 0} {1 0}}}
    lassign [symbology::inspect px 0 0 8] x y
    set d [symbology::inspect::Near $g $x [expr {$y + 7}] 8]
    check {abs($d - 7) < 0.01} "$d px"
}

test inspect-title {
    equal [symbology::inspect title LIGHTS Light {OBJNAM {Dana Point Light 3} COLOUR 3}] "Dana Point Light 3"
    equal [symbology::inspect title LIGHTS Light {OBJNAM <Null>}] Light
    equal [symbology::inspect title DEPARE {Depth area} {DRVAL1 9.1 DRVAL2 18.2}] "Depth area, 9.1 to 18.2 m"
    equal [symbology::inspect title DEPARE {Depth area} {DRVAL1 9.1}] "Depth area, 9.1 m"
    equal [symbology::inspect title DEPCNT {Depth contour} {VALDCO 10}] "Depth contour, 10 m"
    equal [symbology::inspect title WRECKS Wreck {}] Wreck
}

test inspect-depth {
    set g {type MultiPoint coordinates {{-76.5 38.9 3.2} {-76.4 38.9 12}}}
    equal [symbology::inspect depth $g -76.41 38.91] 12
    equal [symbology::inspect depth {} 0 0] {}
    equal [symbology::inspect title SOUNDG Sounding {VALSOU 3.2}] "Sounding, 3.2 m"
}

test inspect-words {
    equal [symbology::inspect words $::unit::lights \
        {COLOUR 3 HEIGHT 8.5 SCAMIN 59999 SECTR1 120 SORDAT 20110705 VALNMR 5 OBJNAM {Pier Light} ZZZZZZ 7}] \
        {{Name {Pier Light}} {Colour Red} {Height {8.5 m}} {{Sector limit 1} 120°}\
            {{Nominal range} {5 nautical miles}} {ZZZZZZ 7} {{Minimum scale} 1:59,999} {{Source date} {5 July 2011}}}
    equal [symbology::inspect words $::unit::lights {COLOUR 1,3}] {{Colour {White, red}}}
    equal [symbology::inspect words $::unit::lights {COLOUR 99}] {{Colour 99}} "an unknown code stays"
    equal [symbology::inspect words $::unit::lights {HEIGHT <Null> COLOUR {}}] {{Height {not known}} {Colour {not known}}}
}

test inspect-date {
    equal [symbology::inspect::Date 20050715] "15 July 2005"
    equal [symbology::inspect::Date 200507] "July 2005"
    equal [symbology::inspect::Date 2005] 2005
    equal [symbology::inspect::Date --0401] "1 April"
    equal [symbology::inspect::Date --1115] "15 November"
    equal [symbology::inspect::Date -] -
    equal [symbology::inspect::Date 20051399] 20051399
}

test inspect-charts {
    # The table of the repository.
    set ch [open [file join $unit::here .. .. .. docs catalogue inspector-charts.json]]
    set text [read $ch]
    close $ch
    set all {}
    foreach line [split $text \n] {
        if {![regexp {"name": "(\w+)", "place": "([^"]+)", "scale": (\d+), "lon": (\S+), "lat": (\S+), "zoom": (\S+), "box": \[([^]]+)\]} $line -> n p s lon lat z box]} continue
        lappend all [dict create name $n place $p scale $s lon $lon lat $lat zoom $z box [split [string map {" " ""} $box] ,]]
    }
    equal [llength $all] 8
    set charts [symbology::inspect charts [dict create charts $all]]
    foreach c [concat $charts [list [symbology::inspect sample]]] {
        lassign [dict get $c box] w s e n
        check {$w < $e && $s < $n} [dict get $c name]
        equal [symbology::inspect covering [list $c] [dict get $c lon] [dict get $c lat]] [dict get $c name] "the first view is on the chart"
    }
    equal [symbology::inspect covering $charts 0 0] {}
    check {[catch {symbology::inspect charts {charts {{name X}}}}]} "a chart with no place is an error"
}

test inspect-header {
    set bytes PMTiles[binary format c 3][string repeat \0 94][binary format i4 {-765000000 389000000 -764000000 390000000}]
    equal [symbology::inspect header $bytes] {-76.5 38.9 -76.4 39.0}
    equal [symbology::inspect header short] {}
}
