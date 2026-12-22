# The real chart cases of the symbology app: up to 5 places on NOAA charts
# that show an item.
#
#   symbology::cases read INDEX MANIFEST  ;# the decoded files; "" for a missing one
#   symbology::cases look KIND ID         ;# what the page shows for an item, a dict
#   symbology::cases chart NAME           ;# {scale N} of a chart, or ""
#   symbology::cases place LON LAT        ;# "19°41.008'N 071°51.657'W"
#   symbology::cases scale N              ;# "1:12,000"
#   symbology::cases settings ID VARIANT PALETTE ?MARINER? ;# for the picture
#   symbology::cases view W H ZOOM DENSITY ?LIMIT? ;# the size and the zoom of the picture
#   symbology::cases center CASE SIZE ZOOM ;# the place in the middle of the picture
#
# INDEX is index.json of the cases folder: a list of dicts with the keys
# kind, id, cases, and, for a symbol inside a line style or a pattern, in.
# Each case has the keys chart, archive, lon, lat, zoom, variant, and
# source. A case near the edge of its chart also has the key view: {LON LAT},
# the center of the part of the chart that its archive holds. In the other
# cases the place is the center. MANIFEST is cases-manifest.json: the keys uncovered (kind id
# reason) and charts (name scale) are used here.
#
# The dict of "look" has the key state:
#
#   cases     the item has cases (the key cases). With the key in, a list
#             {KIND ID}, the item is a part of that line style or pattern,
#             and the cases show the line style or the pattern.
#   variant   no case, but the items of the key near have cases: they have
#             the same name with other digits.
#   display   no case: the chart display draws the item itself.
#   absent    no case: no feature of the charts draws the item.
#   unknown   no case, and no reason in the manifest.
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::cases {
    namespace export read look chart place scale settings view center
    namespace ensemble create

    # "KIND:ID" -> the dict of index.json, and the reason of the manifest.
    variable items {}
    variable reasons {}
    # Chart name -> the dict of the manifest.
    variable charts {}
    # The kinds of the manifest.
    variable letters {s symbol l linestyle p pattern}
    # The size of a case at zoom 0, in CSS px. An archive has the tiles of
    # this view only.
    variable width 512
    variable height 384
    # The settings that make the engine draw each item of a case. Each
    # display category shows. The hatch of an enlarged chart would cover the
    # picture, and a date would hide a seasonal buoy.
    variable base {
        display_base 1 display_standard 1 display_other 1
        show_overscale 0 date_dependent 0 ignore_scamin 1
    }
    # Variant -> its setting.
    variable variants {
        base {}
        simplified {simplified_points 1}
        plain {boundary_style plain}
        lights {show_full_sector_lines 1}
    }
    # The items that the engine draws only with a setting of their own. The
    # cases come from the rules with a safety contour and a safety depth of
    # 30 m, which select the symbol of a danger and the digits of a sounding.
    variable special {
        DANGER0[12] {safety_contour 30 safety_depth 30}
        SOUND[SG]* {safety_contour 30 safety_depth 30}
        INFORM01 {show_inform_callouts 1}
        DQUAL* {data_quality 1}
        NODATA03 {data_quality 1}
    }
}

proc symbology::cases::read {index manifest} {
    variable items {}
    variable reasons {}
    variable charts {}
    variable letters
    foreach e $index {
        dict set items "[dict get $e kind]:[dict get $e id]" $e
    }
    if {[dict exists $manifest uncovered]} {
        foreach u [dict get $manifest uncovered] {
            set kind [dict get $letters [dict get $u kind]]
            dict set reasons "$kind:[dict get $u id]" [dict get $u reason]
        }
    }
    if {[dict exists $manifest charts]} {
        foreach c [dict get $manifest charts] {dict set charts [dict get $c name] $c}
    }
    return [dict size $items]
}

proc symbology::cases::look {kind id} {
    variable items
    variable reasons
    set key $kind:$id
    if {[dict exists $items $key cases] && [llength [dict get $items $key cases]]} {
        set d [dict create state cases cases [dict get $items $key cases]]
        if {[dict exists $items $key in]} {
            set in [dict get $items $key in]
            set holder [expr {[dict exists $items linestyle:$in] ? "linestyle" : "pattern"}]
            dict set d in [list $holder $in]
        }
        return $d
    }
    set reason [expr {[dict exists $reasons $key] ? [dict get $reasons $key] : ""}]
    switch -- $reason {
        variant {return [dict create state variant near [Near $kind $id]]}
        display-drawn {return [dict create state display]}
        absent {return [dict create state absent]}
    }
    return [dict create state unknown]
}

# The items with a case of their own that have the same letters as ID, the
# ones with the closest number first.
proc symbology::cases::Near {kind id} {
    variable items
    if {![regexp {^([A-Z]+)([0-9]*)} $id -> stem n]} {return {}}
    set found {}
    dict for {key e} $items {
        if {[dict get $e kind] ne $kind || [dict exists $e in]} continue
        set other [dict get $e id]
        if {[regexp "^${stem}(\[0-9\]+)" $other -> m] && $other ne $id} {
            set far [expr {$n eq "" ? 0 : abs([scan $m %d] - [scan $n %d])}]
            lappend found [list $far $other]
        }
    }
    return [lmap f [lsort -integer -index 0 [lsort -index 1 $found]] {lindex $f 1}]
}

proc symbology::cases::chart {name} {
    variable charts
    if {[dict exists $charts $name]} {return [dict get $charts $name]}
    return {}
}

proc symbology::cases::scale {n} {
    if {![string is entier -strict $n] || $n <= 0} {return ""}
    while {[regsub {^(\d+)(\d{3})} $n {\1,\2} n]} {}
    return 1:$n
}

# Degrees and minutes, as a chart gives a position.
proc symbology::cases::place {lon lat} {
    set out {}
    foreach {v width letters} [list $lat 2 {N S} $lon 3 {E W}] {
        # Whole thousandths of a minute, so 59.9996' goes to the next degree.
        set t [expr {round(abs($v) * 60000)}]
        lappend out [format "%0*d°%06.3f'%s" $width [expr {$t / 60000}] \
            [expr {$t % 60000 / 1000.0}] [lindex $letters [expr {$v < 0}]]]
    }
    return [join $out]
}

proc symbology::cases::settings {id variant palette {mariner {}}} {
    variable base
    variable variants
    variable special
    set d [dict merge $base $mariner]
    dict for {pattern extra} $special {
        if {[string match $pattern $id]} {set d [dict merge $d $extra]}
    }
    if {[dict exists $variants $variant]} {
        set d [dict merge $d [dict get $variants $variant]]
    }
    dict set d scheme $palette
    return $d
}

# The picture of a case in a well of W x H CSS px at the zoom step ZOOM (0,
# 1, or 2: the picture is 1, 2, or 4 times as large), on a screen with
# DENSITY device px in one CSS px. The keys of the result:
#
#   size      {W H} in CSS px, at most the tiles of the case. Each side is
#             even, so the place is on a whole px: a well of an odd size cuts
#             one px of the picture.
#   density   the density of the photo: a whole number, 1 to 4.
#   pixels    {W H} of the picture of the engine. It is size x density,
#             or less at the limit: then the page enlarges the picture.
#   levels    the count of zoom levels over the zoom of the case.
#   scale     the size scale, so that the symbols and the lines grow with
#             the picture.
#
# LIMIT is the largest scale at which the engine draws each pattern. Over
# it, the pattern would be missing in the picture. The engine draws a tile
# 256 px wide and a case has tiles of 512 px, so the first level goes to
# that. Between two whole zooms the engine enlarges the symbols itself, so
# the scale leaves that part out.
proc symbology::cases::view {w h zoom density {limit 100}} {
    variable width
    variable height
    set k [expr {1 << $zoom}]
    set w [expr {(max(2, min(int($w), $width * $k)) + 1) / 2 * 2}]
    set h [expr {(max(2, min(int($h), $height * $k)) + 1) / 2 * 2}]
    set d [expr {min(4, max(1, int(ceil($density - 0.01))))}]
    set total [expr {min(double($k * $d), double($limit))}]
    set pixels {}
    foreach v [list $w $h] {lappend pixels [expr {max(2, 2 * round($v * $total / $k / 2))}]}
    set levels [expr {1 + log($total) / log(2)}]
    return [dict create size [list $w $h] density $d pixels $pixels levels $levels \
        scale [expr {$total / pow(2, $levels - round($levels))}]]
}

# The middle of a picture of SIZE {W H} CSS px at the zoom step ZOOM, and the
# place of the case in it. The picture stays inside the part of the chart
# that the archive holds, and the place is as near to its middle as that
# permits. The keys of the result: at, {LON LAT} of the middle, and offset,
# {X Y} of the place from the middle in CSS px.
proc symbology::cases::center {case size zoom} {
    variable width
    variable height
    set place [list [dict get $case lon] [dict get $case lat]]
    if {![dict exists $case view]} {return [dict create at $place offset {0 0}]}
    set k [expr {1 << $zoom}]
    set z [dict get $case zoom]
    set at {}
    set offset {}
    foreach p [World {*}$place $z] c [World {*}[dict get $case view] $z] \
            full [list $width $height] side $size {
        set room [expr {max(0.0, ($full - double($side) / $k) / 2)}]
        set m [expr {max($c - $room, min($c + $room, $p))}]
        lappend at $m
        lappend offset [expr {($p - $m) * $k}]
    }
    return [dict create at [Unworld {*}$at $z] offset $offset]
}

# Web Mercator px at a zoom, with tiles of 512 px, and the reverse.
proc symbology::cases::World {lon lat z} {
    set side [expr {512.0 * (1 << $z)}]
    set r [expr {$lat * acos(-1) / 180}]
    return [list [expr {($lon + 180.0) / 360 * $side}] \
        [expr {(1 - log(tan($r) + 1 / cos($r)) / acos(-1)) / 2 * $side}]]
}

proc symbology::cases::Unworld {x y z} {
    set side [expr {512.0 * (1 << $z)}]
    return [list [expr {$x / $side * 360 - 180}] \
        [expr {atan(sinh(acos(-1) * (1 - 2 * $y / $side))) * 180 / acos(-1)}]]
}
