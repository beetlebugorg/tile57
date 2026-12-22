# The tile57 adapter: the contract (ADAPTER.md of the suite) over the
# tile57:: package, in the same process. The build step opens the cell (tile57 also
# renders it for the position questions). The answers are in the terms of
# the specifications: the S-101 drawing instructions become display items.
#
# The cases run with the setting official_text of the mariner on: the names have
# "by" and "bn", and the seabed is an abbreviation, as the S-101 rules write
# them. The default of tile57 is off: "Six" for "by Six", and "sand" for "S".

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
        PreferredLanguage preferred_language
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

# The zoom at which a map of tile57 shows the scale 1:SCALE at the latitude.
# The generated style has the same formula for SCAMIN (`style.scaminDisplayZoom`):
# a tile has 512 px, zoom 0 has 78,271.517 metres in a pixel at the equator,
# and a pixel is 0.2645 mm.
proc adapter::Zoom {scale lat} {
    expr {log(78271.516964020485 * cos($lat * acos(-1) / 180) / (0.0002645 * $scale)) / log(2)}
}

# data LON LAT SCALE: the features at the position, as dicts
# {class ACRONYM prim P attrs DICT}.
proc adapter::data {lon lat scale} {
    set c [Chart]
    set out {}
    foreach i [$c at $lon $lat [Zoom $scale $lat] 1] {
        lappend out [$c feature $i]
    }
    return $out
}

# display LON LAT SCALE: the items that the display shows at the position,
# in drawing order. tile57 gives the items, their text, and their order from
# the code that draws a view (bindings/tcl/src/display.zig).
proc adapter::display {lon lat scale} {
    set out {}
    set n 0
    foreach item [[Chart] display $lon $lat [Zoom $scale $lat] 1 1] {
        dict with item {
            lappend out [dict create kind $kind id $id color $color \
                viewingGroup $viewing_group priority $priority plane $plane \
                class $class order $n]
        }
        incr n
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
