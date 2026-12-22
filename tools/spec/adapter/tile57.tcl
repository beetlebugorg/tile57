# The tile57 adapter: the contract (ADAPTER.md of the suite) over the
# tile57:: package, in the same process. The build step opens the cell (tile57 also
# renders it for the position questions). The answers are in the terms of
# the specifications: the S-101 drawing instructions become display items.

namespace eval adapter {
    variable chart ""
    variable cache {}
    # The context parameters of the S-101 Portrayal Catalogue, and the
    # names of the same settings in tile57.
    variable names {
        PlainBoundaries plain_boundaries
        SimplifiedSymbols simplified_symbols
        RadarOverlay radar_overlay
        FourShades four_shades
        FullLightLines full_light_lines
        IgnoreScaleMinimum ignore_scale_minimum
        ShallowWaterDangers shallow_water_dangers
        SafetyContour safety_contour
        SafetyDepth safety_depth
        ShallowContour shallow_contour
        DeepContour deep_contour
        SafetyHeight safety_height
    }
}

# contract: the number of the adapter contract (ADAPTER.md of the suite).
proc adapter::contract {} {
    return 1
}

# levels: the levels that this adapter answers, and the extra question
# "ids" (the features by ID).
proc adapter::levels {} {
    return {data portrayal ids}
}

# fields: the fields of a display item that this adapter fills: all.
proc adapter::fields {} {
    return {kind id color viewingGroup priority plane class order}
}

# reset: forget the cell of the last case.
proc adapter::reset {} {
    variable chart
    variable cache
    if {$chart ne ""} { $chart close }
    set chart ""
    set cache {}
}

proc adapter::Chart {} {
    variable chart
    if {$chart eq ""} { error "no cell: use \"cell NAME\" first" }
    return $chart
}

# build PATH: turn the cell into the output of the system. For tile57 in
# the same process, this opens the cell.
proc adapter::build {path} {
    variable chart
    reset
    set chart [tile57::chart open $path]
}

# mariner DICT: set the mariner settings (S-101 context parameter names).
proc adapter::mariner {settings} {
    variable names
    variable cache
    set out {}
    dict for {k v} $settings {
        if {![dict exists $names $k]} { error "unknown mariner setting \"$k\"" }
        if {$v eq "true"} { set v 1 } elseif {$v eq "false"} { set v 0 }
        lappend out [dict get $names $k] $v
    }
    [Chart] settings $out
    set cache {}
    return
}

# The zoom of a display scale (1:SCALE), for 256 px tiles at the equator.
proc adapter::Zoom {scale} {
    expr {log(559082264.028 / $scale) / log(2)}
}

# data LON LAT SCALE: the features at the position, as dicts
# {class ACRONYM prim P attrs DICT}.
proc adapter::data {lon lat scale} {
    set c [Chart]
    set out {}
    foreach i [$c at $lon $lat [Zoom $scale]] {
        lappend out [$c feature $i]
    }
    return $out
}

# display LON LAT SCALE: the items that the display shows at the position,
# in drawing order.
proc adapter::display {lon lat scale} {
    set c [Chart]
    set out {}
    foreach i [$c at $lon $lat [Zoom $scale]] {
        set class [dict get [$c feature $i] class]
        lappend out {*}[Items [$c portray -feature $i] $class]
    }
    # lsort is stable: the items of one priority keep their order.
    set sorted {}
    set n 0
    foreach item [lsort -integer -index 9 $out] {
        dict set item order $n
        lappend sorted $item
        incr n
    }
    return $sorted
}

# Items INSTRUCTIONS CLASS: the display items of one instruction stream. An
# item is a dict {kind K id ID color TOKEN viewingGroup VG priority P plane
# PLANE class CLASS}. The kinds are fill, pattern, symbol, line, and text.
proc adapter::Items {di class} {
    set vg ""
    set prio 0
    set plane ""
    set font ""
    set linecolor ""
    set out {}
    foreach pair $di {
        lassign $pair k v
        set item {}
        switch -- $k {
            ViewingGroup { set vg [lindex [split $v ,] 0] }
            DrawingPriority { set prio $v }
            DisplayPlane { set plane $v }
            FontColor { set font $v }
            LineStyle { set linecolor [lindex [split $v ,] end] }
            ColorFill { set item [list fill "" [lindex [split $v ,] 0]] }
            AreaFillReference { set item [list pattern $v ""] }
            PointInstruction { set item [list symbol $v ""] }
            LineInstruction {
                if {$v eq "_simple_"} {
                    set item [list line simple $linecolor]
                } else {
                    set item [list line $v ""]
                }
            }
            TextInstruction { set item [list text $v $font] }
        }
        if {[llength $item]} {
            lassign $item kind id color
            lappend out [dict create kind $kind id $id color $color \
                viewingGroup $vg priority $prio plane $plane class $class]
        }
    }
    return $out
}

# features: each feature as a dict {id ID class ACRONYM prim P attrs DICT}
# (the question by ID).
proc adapter::features {} {
    variable cache
    if {[dict exists $cache features]} { return [dict get $cache features] }
    set c [Chart]
    set out {}
    foreach i [$c features] {
        lappend out [dict merge [list id $i] [$c feature $i]]
    }
    dict set cache features $out
    return $out
}

# portray ID: the S-101 drawing instructions of a feature, as {KEY VALUE}
# pairs (the question by ID).
proc adapter::portray {id} {
    [Chart] portray -feature $id
}
