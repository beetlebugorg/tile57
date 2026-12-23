# The data of the debug panels: rows, trace steps, changes, and times, from
# the result dict of tile57::portray feature.
#
#   dbg::model rows FEATURE ?MARINER?      ;# one dict for each drawing instruction
#   dbg::model rest FEATURE                ;# the instructions after the last drawing
#   dbg::model steps FEATURE               ;# the rule trace, one dict for each step
#   dbg::model explain FEATURE STEPS N     ;# the rule and the reads of instruction N
#   dbg::model diff OLD NEW                ;# the changes between two lists of rows
#   dbg::model times CALLS                 ;# count, median, and maximum of each command
#   dbg::model settings                    ;# the mariner settings of the panel
#   dbg::model text RAW                    ;# the characters of a text instruction
#   dbg::model untag TEXT                  ;# {LABEL TAG} of a text, such as "bn NAME"
#   dbg::model direct FEATURE              ;# 1 when the engine draws it with no rule
#   dbg::model norule FEATURE              ;# why a feature has no rule, or ""
#
# FEATURE is one dict of the list `features` of the result. MARINER is a
# dict of tile57::mariner defaults. An instruction index counts from 0, as
# in the result. The panels show it from 1, and the key "n" has that form.
#
# A row has these keys:
#
#   n          the number of its instruction, from 1
#   kind       fill, pattern, symbol, line, or text
#   label      the kind for a person: "Sector arc" for a line on an arc
#   what       the item, the text, or the colour token of a fill
#   tab item   the catalogue tab and the item of the row ("" when none)
#   color      the colour token, or ""
#   vg         the viewing group; a text has its text group first
#   category   Base, Standard, Other, or ""
#   priority   the drawing priority
#   plane      under or over, the place of the drawing at the radar overlay
#   notes      a list of short texts: the rotation, the offset, the scales
#   hidden     "" or the reason that the mariner settings hide the row
#   setup      the numbers of the instructions before it that set its state
#
# A step has the keys id, parent, kind (rule, call, attr, spatial, emit,
# instruction, or err), text, value, source, n (the number of an
# instruction, else ""), found (0 for a read with no value), count (the
# reads in a row that are the same), and leaf (the code of a simple
# attribute that a step reads, else ""). The steps of a rule are in the
# order of the trace, below the rule. The trace does not record the end of a
# call, so a read has no link to one call.
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval dbg {}

namespace eval dbg::model {
    namespace export rows rest steps explain diff times settings text direct norule untag
    namespace ensemble create

    # The settings that the panel shows:
    # key, label, type, unit, and for a choice its values.
    variable settings {
        {safety_contour {Safety contour} number m}
        {shallow_contour {Shallow contour} number m}
        {deep_contour {Deep contour} number m}
        {safety_depth {Safety depth} number m}
        {four_shade_water {Four shades of water} flag}
        {shallow_pattern {Shallow water pattern} flag}
        {simplified_points {Simplified symbols} flag}
        {boundary_style {Boundary style} choice {} {symbolized plain}}
        {show_full_sector_lines {Full sector lines} flag}
        {show_isolated_dangers_shallow {Shallow water dangers} flag}
        {radar_overlay {Radar overlay} flag}
        {display_base {Base display} flag}
        {display_standard {Standard display} flag}
        {display_other {Other display} flag}
        {text_names {Text: names} flag}
        {show_light_descriptions {Text: light descriptions} flag}
        {text_other {Text: other} flag}
        {official_text {Text: official form} flag}
        {data_quality {Data quality} flag}
        {show_meta_bounds {Limits of meta objects} flag}
        {ignore_scamin {Ignore the minimum scale} flag}
        {preferred_language {Preferred language} text}
    }
    variable kinds {
        fill {Area fill} pattern Pattern symbol Symbol line Line text Text
    }
}

proc dbg::model::settings {} {
    variable settings
    set out {}
    foreach s $settings {
        lassign $s key label type unit values
        lappend out [dict create key $key label $label type $type unit $unit values $values]
    }
    return $out
}

# A value of the mariner dict, or the default.
proc dbg::model::Get {d key default} {
    if {[dict exists $d $key]} {return [dict get $d $key]}
    return $default
}

# The characters of a text instruction: S-100 writes four characters as an
# escape.
proc dbg::model::text {raw} {
    return [string map {&s ; &c : &m , &a &} $raw]
}

# The label of a text on the chart, and the tag before it: {LABEL TAG}. The
# rules of the buoys and the beacons write "by NAME" and "bn NAME", and
# tile57 draws the name.
proc dbg::model::untag {text} {
    if {[regexp {^(by|bn) (.*)$} $text -> tag label]} {return [list [string trim $label] $tag]}
    return [list $text {}]
}

# The engine draws the soundings of a chart itself: the adapter to S-101
# skips them, so the result has no S-101 class, instruction, or trace.
proc dbg::model::direct {feature} {
    return [expr {[dict get $feature class] in {SOUNDG Sounding} && [dict get $feature s101 class] eq ""}]
}

proc dbg::model::norule {feature} {
    if {[dict get $feature s101 class] ne ""} {return {}}
    if {[direct $feature]} {
        return "tile57 draws the soundings directly, with no rule, so there is no instruction and no trace."
    }
    return "The S-101 adapter gives no class for [dict get $feature class], so no rule runs for it."
}

# ---- the rows ------------------------------------------------------------------

proc dbg::model::Category {vg} {
    switch -- [expr {[string length $vg] == 5 ? [string index $vg 0] : ""}] {
        1 {return Base}
        2 {return Standard}
        3 - 9 {return Other}
    }
    return {}
}

proc dbg::model::rows {feature {mariner {}}} {
    return [lindex [Scan $feature $mariner] 0]
}

proc dbg::model::rest {feature} {
    return [lindex [Scan $feature {}] 1]
}

# Reads the instructions in order with the state that they set, and makes a
# row at each instruction that draws an item. Gives {ROWS REST}.
proc dbg::model::Scan {feature mariner} {
    variable kinds
    set at {}
    foreach item [dict get $feature items] {dict set at [dict get $item instruction] $item}
    set rows {}
    set setup {}
    set state {}
    set i -1
    foreach pair [dict get $feature instructions] {
        incr i
        lassign $pair key value
        if {![dict exists $at $i]} {
            lappend setup [expr {$i + 1}]
            switch -- $key {
                AugmentedRay - ArcByRadius {dict set state Path [list $key $value]}
                ClearGeometry {dict unset state Path; dict unset state SpatialReference}
                default {dict set state $key $value}
            }
            continue
        }
        set item [dict get $at $i]
        set kind [dict get $item kind]
        set row [dict create n [expr {$i + 1}] kind $kind label [dict get $kinds $kind]]
        set id [dict get $item id]
        set color [dict get $item color]
        lassign [Target $kind $id $color] tab target
        dict set row what [expr {
            $kind eq "text" ? [lindex [untag [text $id]] 0] : $kind eq "fill" ? $color : $id eq "simple" ? "Simple line" : $id}]
        dict set row tab $tab
        dict set row item $target
        dict set row color $color
        set groups [split [Get $state ViewingGroup [dict get $item viewing_group]] ,]
        dict set row vg [join $groups ", "]
        set category {}
        foreach g $groups {
            if {$category eq ""} {set category [Category $g]}
        }
        dict set row category $category
        dict set row priority [dict get $item priority]
        dict set row plane [string map {UnderRadar under OverRadar over} [dict get $item plane]]
        if {$kind eq "line" && [dict exists $state Path]} {
            dict set row label [expr {[lindex [dict get $state Path] 0] eq "ArcByRadius" ? "Sector arc" : "Sector leg"}]
        }
        dict set row notes [Notes $kind $id $value $state]
        dict set row hidden {}
        dict set row setup $setup
        lappend rows $row
        set setup {}
    }
    set out {}
    set least [Least $rows]
    foreach row $rows {
        dict set row hidden [Hidden $feature $row $least $mariner]
        lappend out $row
    }
    return [list $out $setup]
}

# The catalogue tab and the item of a row.
proc dbg::model::Target {kind id color} {
    switch -- $kind {
        symbol {return [list symbols $id]}
        pattern {return [list patterns $id]}
        line {if {$id ne "simple"} {return [list lines $id]}}
    }
    if {$color ne ""} {return [list colours $color]}
    return {{} {}}
}

# The state of a row in short texts.
proc dbg::model::Notes {kind id value state} {
    set out {}
    if {$kind eq "fill" && [regexp {,(.+)$} $value -> alpha]} {lappend out "opacity $alpha"}
    if {$kind eq "line" && $id eq "simple" && [dict exists $state LineStyle]} {
        lassign [split [dict get $state LineStyle] ,] - dash width
        lappend out "[expr {$dash eq "" ? "solid" : "dashed"}], $width mm"
    }
    if {$kind eq "line" && [dict exists $state Path]} {
        lassign [dict get $state Path] what args
        set a [split $args ,]
        if {$what eq "ArcByRadius"} {
            lappend out [format "radius %s mm, from %s° over %s°" [lindex $a 2] \
                [Bearing [lindex $a 3]] [Num [lindex $a 4]]]
        } else {
            lappend out [format "bearing %s°, %s %s" [Bearing [lindex $a 1]] [Num [lindex $a 3]] \
                [expr {[lindex $a 2] eq "GeographicCRS" ? "m on the ground" : "mm"}]]
        }
    }
    if {$kind eq "symbol" && [dict exists $state Rotation]} {
        lassign [split [dict get $state Rotation] ,] crs angle
        if {[string is double -strict $angle] && $angle != 0} {
            lappend out "rotation [Num $angle]°[expr {$crs eq "GeographicCRS" ? " from north" : ""}]"
        }
    }
    if {$kind in {symbol text} && [dict exists $state LocalOffset]} {
        lassign [split [dict get $state LocalOffset] ,] x y
        if {!([Zero $x] && [Zero $y])} {lappend out "offset $x, $y mm"}
    }
    if {[dict exists $state SpatialReference]} {lappend out "on one edge"}
    if {[dict exists $state ScaleMinimum]} {lappend out "from 1:[dict get $state ScaleMinimum]"}
    if {[dict exists $state ScaleMaximum]} {lappend out "to 1:[dict get $state ScaleMaximum]"}
    if {[dict exists $state Date]} {lappend out "dates [dict get $state Date]"}
    if {$kind eq "text"} {
        set tag [lindex [untag [text $id]] 1]
        if {$tag ne ""} {lappend out "“$tag” left out"}
    }
    return $out
}

proc dbg::model::Zero {v} {
    return [expr {$v eq "" || ([string is double -strict $v] && $v == 0)}]
}

# A number with no zeros at its end.
proc dbg::model::Num {v} {
    if {![string is double -strict $v]} {return $v}
    return [regsub {\.?0+$} [format %.2f $v] {}]
}

# An angle from 0 to 360: a rule can give 420 for 60.
proc dbg::model::Bearing {v} {
    if {![string is double -strict $v]} {return $v}
    return [Num [expr {$v - 360 * floor($v / 360.0)}]]
}

# The category that shows first of the rows: the engine gives it to a row with
# no category of its own.
proc dbg::model::Least {rows} {
    foreach c {Base Standard Other} {
        foreach row $rows {
            if {[dict get $row category] eq $c} {return $c}
        }
    }
    return Standard
}

# The reason that MARINER hides a row, or "". The tests are those of the
# display of tile57: the category of the group of the row, then the text group.
# A row with no such group, and a selector of the mariner (9xxxx), has the
# category LEAST of the feature.
proc dbg::model::Hidden {feature row least mariner} {
    set class [dict get $feature class]
    foreach g [split [string map {{ } {}} [dict get $row vg]] ,] {
        if {[string match {[123]????} $g]} {set least [Category $g]; break}
    }
    if {[dict get $row kind] eq "pattern" && [dict get $row what] eq "DIAMOND1" && ![Get $mariner shallow_pattern 0]} {
        return "Hidden: the shallow water pattern is off."
    }
    if {$class eq "M_QUAL"} {
        if {![Get $mariner data_quality 0]} {return "Hidden: the data quality is off."}
    } elseif {$class in {M_NPUB M_NSYS M_COVR M_CSCL} && ![string match 27040* [dict get $row vg]] && ![Get $mariner show_meta_bounds 0]} {
        return "Hidden: the limits of meta objects are off."
    } else {
        set key display_[string tolower $least]
        set own [expr {$class in {SOUNDG Sounding} ? [Get $mariner show_soundings auto] : "auto"}]
        if {$own ne "auto"} {
            if {!$own} {return "Hidden: the soundings are off."}
        } elseif {$least eq "Standard" && [Get $mariner show_isolated_dangers_shallow 0]
                && [lindex [split [dict get $row vg] ,] 0] in {24020 24050}} {
            # The switch of the dangers in unsafe water shows them.
        } elseif {![Get $mariner $key [expr {$least ne "Other"}]]} {
            return "Hidden: the $least display is off."
        }
    }
    if {[dict get $row kind] eq "text"} {
        set group [lindex [split [dict get $row vg] ,] 0]
        switch -- $group {
            11 {}
            21 - 26 - 29 {
                if {![Get $mariner text_names 1]} {return "Hidden: the text group $group (names) is off."}
            }
            23 {
                if {![Get $mariner show_light_descriptions 1]} {
                    return "Hidden: the text group 23 (light descriptions) is off."
                }
            }
            default {
                if {![Get $mariner text_other 1]} {return "Hidden: the text group $group (other text) is off."}
            }
        }
    }
    return {}
}

# ---- the rule trace --------------------------------------------------------------

# The codes of the complex attributes of a tree. A read of one gives its
# count of instances.
proc dbg::model::Complex {tree} {
    set out {}
    foreach a $tree {
        if {![dict get $a complex]} continue
        dict set out [dict get $a code] 1
        foreach instance [dict get $a instances] {set out [dict merge $out [Complex $instance]]}
    }
    return $out
}

proc dbg::model::steps {feature} {
    set complex [Complex [dict get $feature s101 attrs]]
    set instructions [dict get $feature instructions]
    set steps {}
    set top {}
    set next 0
    set k 0
    foreach e [dict get $feature trace] {
        set kind [dict get $e event]
        set step [dict create id s$k parent $top kind $kind text {} value {} source {} n {} found 1 count 1 leaf {}]
        switch -- $kind {
            rule {
                dict set step text [dict get $e name]
                dict set step source [dict get $e source]
                set top s$k
            }
            call {
                set name [dict get $e name]
                dict set step text [expr {$name eq "?" ? "a function with no name" : "$name"}]
                dict set step source "[dict get $e source]:[dict get $e line]"
            }
            attr {
                # The attribute first, then the complex attributes around it.
                dict set step text [dict get $e code]
                set around [Path [dict get $e path]]
                if {$around ne ""} {dict append step text " in $around"}
                dict set step value [dict get $e value]
                dict set step found [dict get $e found]
                # The leaf of a complex attribute is "": its value is a count.
                if {[dict exists $complex [dict get $e code]]} {
                    set n [dict get $e value]
                    if {[dict get $e found]} {dict set step value "$n instance[expr {$n == 1 ? {} : {s}}]"}
                } else {
                    dict set step leaf [dict get $e code]
                }
                # The same read again adds to the count of the step before.
                set last [lindex $steps end]
                if {$last ne "" && [dict get $last kind] eq "attr"
                        && [dict get $last text] eq [dict get $step text]
                        && [dict get $last value] eq [dict get $step value]
                        && [dict get $last found] == [dict get $step found]} {
                    dict incr last count
                    lset steps end $last
                    continue
                }
            }
            spatial {
                dict set step text [expr {[dict get $e kind] eq "colocated"
                    ? "Features at the same point" : "Features of the association"}]
                dict set step value [dict get $e count]
            }
            emit {
                set parts [lsearch -all -inline -not -exact [split [dict get $e text] ";"] {}]
                dict set step text "Emits [llength $parts] instruction[expr {[llength $parts] == 1 ? {} : {s}}]"
                lappend steps $step
                set of s$k
                foreach part $parts {
                    incr k
                    # The link needs the same text at the same place.
                    set n {}
                    if {[Joined [lindex $instructions $next]] eq [Joined [Pair $part]]} {set n [expr {$next + 1}]}
                    incr next
                    lappend steps [dict create id s$k parent $of kind instruction text $part \
                        value {} source {} n $n found 1 count 1 leaf {}]
                }
                incr k
                continue
            }
            err {dict set step text [dict get $e message]}
            default continue
        }
        lappend steps $step
        incr k
    }
    return $steps
}

proc dbg::model::Pair {part} {
    set i [string first : $part]
    if {$i < 0} {return [list $part {}]}
    return [list [string range $part 0 $i-1] [string range $part $i+1 end]]
}

proc dbg::model::Joined {pair} {
    lassign $pair key value
    return "$key:$value"
}

# A path such as "topmark 1". The rules write "topmark:1".
proc dbg::model::Path {path} {
    return [join [lmap part [split $path ";"] {string map {: " "} $part}] " > "]
}

# The answer to "which rule drew this": a dict with rule (the name), source,
# calls (the names of the other rules and functions that ran before
# instruction N came out), and reads (a dict of the simple attributes with a
# value that they read before it: CODE -> the list of the values). An empty
# dict means that the feature has no trace.
proc dbg::model::explain {feature steps n} {
    set rule {}
    set calls {}
    set reads {}
    foreach s $steps {
        switch -- [dict get $s kind] {
            rule {set rule $s}
            call {if {[dict get $s text] ni $calls} {lappend calls [dict get $s text]}}
            attr {
                set code [dict get $s leaf]
                if {$code eq "" || ![dict get $s found]} continue
                if {![dict exists $reads $code] || [dict get $s value] ni [dict get $reads $code]} {
                    dict lappend reads $code [dict get $s value]
                }
            }
            instruction {if {[dict get $s n] eq $n} break}
        }
    }
    if {$rule eq ""} {return {}}
    return [dict create rule [dict get $rule text] source [dict get $rule source] \
        calls $calls reads $reads]
}

# ---- the changes -------------------------------------------------------------------

# The fields of a row that make a change, with their names.
proc dbg::model::Same {a b} {
    foreach k {kind label what color vg priority plane notes hidden} {
        if {[dict get $a $k] ne [dict get $b $k]} {return 0}
    }
    return 1
}

proc dbg::model::Change {a b} {
    set out {}
    foreach {k name} {what {} color colour vg {viewing group} priority priority plane radar} {
        set x [dict get $a $k]
        set y [dict get $b $k]
        # The colour token of a fill is also its "what".
        if {$x eq $y || ($k eq "color" && [dict get $a what] eq $x)} continue
        lappend out [string trim "$name $x → $y"]
    }
    if {[dict get $a notes] ne [dict get $b notes]} {
        lappend out "[join [dict get $a notes] {, }] → [join [dict get $b notes] {, }]"
    }
    if {[dict get $a hidden] ne [dict get $b hidden]} {
        lappend out [expr {[dict get $b hidden] eq "" ? "shows again" : "hides"}]
    }
    return [join $out ", "]
}

# Compares two lists of rows. Gives a list with one entry for each row of NEW
# and for each row that went away, in the order of NEW: {STATE TEXT ROW}.
# STATE is same, changed, new, or removed. The rows that did not change keep
# their order (the longest common part). Between them, the rows of one kind
# make pairs.
proc dbg::model::diff {old new} {
    set n [llength $old]
    set m [llength $new]
    for {set j 0} {$j <= $m} {incr j} {set len($n,$j) 0}
    for {set i 0} {$i <= $n} {incr i} {set len($i,$m) 0}
    for {set i [expr {$n - 1}]} {$i >= 0} {incr i -1} {
        for {set j [expr {$m - 1}]} {$j >= 0} {incr j -1} {
            if {[Same [lindex $old $i] [lindex $new $j]]} {
                set len($i,$j) [expr {$len([expr {$i + 1}],[expr {$j + 1}]) + 1}]
            } else {
                set len($i,$j) [expr {max($len([expr {$i + 1}],$j), $len($i,[expr {$j + 1}]))}]
            }
        }
    }
    set out {}
    set gone {}
    set came {}
    set i 0
    set j 0
    while {$i < $n || $j < $m} {
        if {$i < $n && $j < $m && [Same [lindex $old $i] [lindex $new $j]]} {
            lappend out {*}[Gap $gone $came]
            set gone {}
            set came {}
            lappend out [list same {} [lindex $new $j]]
            incr i
            incr j
        } elseif {$j >= $m || ($i < $n && $len([expr {$i + 1}],$j) >= $len($i,[expr {$j + 1}]))} {
            lappend gone [lindex $old $i]
            incr i
        } else {
            lappend came [lindex $new $j]
            incr j
        }
    }
    lappend out {*}[Gap $gone $came]
    return $out
}

proc dbg::model::Gap {gone came} {
    set out {}
    foreach row $came {
        set hit -1
        for {set i 0} {$i < [llength $gone]} {incr i} {
            if {[dict get [lindex $gone $i] kind] eq [dict get $row kind]} {
                set hit $i
                break
            }
        }
        if {$hit < 0} {
            lappend out [list new {} $row]
            continue
        }
        # The rows that went away before the pair keep their place.
        foreach old [lrange $gone 0 $hit-1] {lappend out [list removed {} $old]}
        lappend out [list changed [Change [lindex $gone $hit] $row] $row]
        set gone [lrange $gone $hit+1 end]
    }
    foreach old $gone {lappend out [list removed {} $old]}
    return $out
}

# ---- the times ---------------------------------------------------------------------

# CALLS is the list of tile57::stats. Gives a list of dicts, the largest
# total first: cmd, n, p50, p95, max, total (ms), and failed.
proc dbg::model::times {calls} {
    set by {}
    set failed {}
    foreach c $calls {
        set cmd [dict get $c cmd]
        dict lappend by $cmd [dict get $c ms]
        dict incr failed $cmd [expr {![dict get $c ok]}]
    }
    set out {}
    dict for {cmd list} $by {
        set list [lsort -real $list]
        set n [llength $list]
        set total [tcl::mathop::+ {*}$list]
        lappend out [list $total [dict create cmd $cmd n $n \
            p50 [lindex $list [expr {int(ceil(0.50 * $n)) - 1}]] \
            p95 [lindex $list [expr {int(ceil(0.95 * $n)) - 1}]] \
            max [lindex $list end] total $total failed [dict get $failed $cmd]]]
    }
    return [lmap x [lsort -real -decreasing -index 0 $out] {lindex $x 1}]
}
