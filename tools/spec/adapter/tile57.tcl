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
    # The charts of a case with two or more charts: `joined` is the display of
    # all of them, and `parts` has the prepared chart of each cell.
    variable joined ""
    variable parts {}
    # The mariner settings and the selections of the display of the case,
    # for the finished picture.
    variable settings {}
    variable selections {}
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

# levels: the levels that this adapter answers, and the extra questions
# "ids" (the features by ID), "s101" (the features in the terms of S-101),
# "shapes" (the geometry of the features in a file), and "cells" (two or more
# cells in one display, which answers with the finished picture).
proc adapter::levels {} {
    return {data portrayal pixels ids s101 shapes cells}
}

# fields: the fields of a display item that this adapter fills: all.
proc adapter::fields {} {
    return {kind id color viewingGroup viewingGroups priority plane class order}
}

# reset: forget the cell of the last case.
proc adapter::reset {} {
    variable chart
    variable cache
    variable settings
    variable selections
    variable joined
    variable parts
    # The display holds its charts, so it closes before them.
    if {$joined ne ""} { $joined close }
    foreach c $parts { $c close }
    set joined ""
    set parts {}
    if {$chart ne ""} { $chart close }
    set chart ""
    set cache {}
    set settings {}
    set selections {}
}

proc adapter::Chart {} {
    variable chart
    variable joined
    if {$joined ne ""} {
        return -code error -errorcode {SPEC NA} "the display of two or more cells answers only with its picture"
    }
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

# build-cells PATHS: one display of all the cells, as a program shows a folder
# of charts: each cell is prepared alone, and the compositor joins them.
proc adapter::build-cells {paths} {
    variable joined
    variable parts
    reset
    foreach path $paths {
        lappend parts [tile57::chart open -bytes [tile57::bake chart $path]]
    }
    set joined [tile57::compose open {*}$parts]
}

# mariner DICT: set the mariner settings (S-101 context parameter names).
proc adapter::mariner {dict} {
    variable names
    variable cache
    variable settings
    variable joined
    set out {}
    dict for {k v} $dict {
        if {![dict exists $names $k]} { error "unknown mariner setting \"$k\"" }
        if {$v eq "true"} { set v 1 } elseif {$v eq "false"} { set v 0 }
        lappend out [dict get $names $k] $v
    }
    # The picture of a joined display takes the settings of the case itself.
    if {$joined eq ""} { [Chart] settings $out }
    set settings [dict merge $settings $out]
    set cache {}
    return
}

# view DICT: the selections of the display for the next pictures.
proc adapter::view {dict} {
    variable selections
    dict for {k v} $dict {
        switch -- $k {
            Palette { set known {day dusk night} }
            DisplayMode { set known {base standard other} }
            default { error "unknown selection \"$k\"" }
        }
        if {$v ni $known} { error "bad $k \"$v\": must be one of $known" }
    }
    set selections [dict merge $selections $dict]
    return
}

# picture LON LAT SCALE W H: the finished picture as the base64 text of a
# PNG file. The settings are the ones of the case over the defaults of the
# contract. The size of the marks is the one that tile57 gives with no
# correction (size_scale 1), so that a wrong size shows. Each text that has a
# switch is off.
#
# The zoom of `png` counts tiles of 256 px, and Zoom counts tiles of 512 px:
# the same view has one zoom more. A map keeps its zoom when it moves, and one
# scale at another latitude is another zoom. So a picture has a zoom of whole
# thousandths: a small move keeps the zoom. It is rounded up, to a scale at most
# 0.07 % larger, so an object or a chart that begins at the scale is there.
proc adapter::picture {lon lat scale w h} {
    variable settings
    variable selections
    variable joined
    set shown [expr {$joined ne "" ? $joined : [Chart]}]
    set m [dict merge {
        safety_depth 30 safety_contour 30 shallow_contour 2 deep_contour 30
        four_shades 0 shallow_water_dangers 1 plain_boundaries 1
        simplified_symbols 0 full_light_lines 0 radar_overlay 0
        ignore_scale_minimum 0 official_text 1
    } $settings]
    set v [dict merge {Palette day DisplayMode other} $selections]
    set mode [dict get $v DisplayMode]
    dict with m {}
    set png [$shown png -at [list $lon $lat] -zoom [expr {ceil(1000 * [Zoom $scale $lat] - 1e-6) / 1000.0 + 1}] \
        -size [list $w $h] -mariner [dict create \
        scheme [dict get $v Palette] \
        display_base 1 display_standard [expr {$mode ne "base"}] display_other [expr {$mode eq "other"}] \
        safety_depth $safety_depth safety_contour $safety_contour \
        shallow_contour $shallow_contour deep_contour $deep_contour \
        four_shade_water $four_shades \
        show_isolated_dangers_shallow $shallow_water_dangers \
        boundary_style [expr {$plain_boundaries ? "plain" : "symbolized"}] \
        simplified_points $simplified_symbols show_full_sector_lines $full_light_lines \
        radar_overlay $radar_overlay ignore_scamin $ignore_scale_minimum \
        official_text $official_text text_names 0 show_light_descriptions 0 text_other 0]]
    return [binary encode base64 $png]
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
                viewingGroup $viewing_group \
                viewingGroups [split $viewing_groups ,] priority $priority \
                plane $plane class $class order $n]
        }
        incr n
    }
    return $out
}

# s101 LON LAT SCALE: the features at the position in the terms of S-101, as
# dicts {class ACRONYM prim P type CODE values DICT}. A feature with no
# S-101 class is not there.
proc adapter::s101 {lon lat scale} {
    set c [Chart]
    set out {}
    foreach i [$c at $lon $lat [Zoom $scale $lat] 1] {
        foreach f [dict get [$c portray $i] features] {
            if {[dict get $f s101 class] eq ""} continue
            foreach x [list [dict get $f s101] {*}[dict get $f s101 others]] {
                set values {}
                Values values "" [dict get $x attrs]
                lappend out [dict create class [dict get $f class] prim [dict get $f prim] \
                    type [dict get $x class] values $values]
            }
        }
    }
    return $out
}

# Values VAR PREFIX TREE: add the simple attributes of the attribute tree to
# the dict VAR: the path of the codes with dots, and the list of the values.
proc adapter::Values {var prefix tree} {
    upvar 1 $var values
    foreach node $tree {
        set path $prefix[dict get $node code]
        if {[dict get $node complex]} {
            foreach instance [dict get $node instances] { Values values $path. $instance }
        } else {
            dict lappend values $path {*}[dict get $node values]
        }
    }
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

# shapes PATH CLASSES: the features of the file at PATH that have a class of
# the list CLASSES, with their geometry: {type TYPE coordinates LIST
# attrs DICT}. It reads the file, so the chart of the case can be closed.
proc adapter::shapes {path classes} {
    set all [tile57::enc features $path [join $classes ,]]
    set out {}
    if {![dict exists $all features]} { return $out }
    foreach f [dict get $all features] {
        set geometry [dict get $f geometry]
        if {$geometry in {{} null}} continue
        lappend out [dict create type [dict get $geometry type] coordinates [dict get $geometry coordinates] \
            attrs [dict get $f properties]]
    }
    return $out
}
