# The engine of the app: the only file that calls tile57::. A change of a
# command of the tile57:: package changes this file only.

namespace eval engine {
    # The catalogue of tile57::symbology list, read at the first use.
    variable catalogue {}
}

# The version of tile57.
proc engine::version {} {
    return [tile57::version]
}

# The catalogue: a dict with px_per_mm, symbols, linestyles, patterns, and
# colors.
proc engine::Catalogue {} {
    variable catalogue
    if {$catalogue eq ""} {set catalogue [tile57::symbology list]}
    return $catalogue
}

# The items of one kind: symbol, linestyle, pattern, or color. Each item
# is a dict with the keys id and description. A symbol also has bounds
# (mm about the pivot). A pattern also has cell (the lattice cell, width
# and height in mm). A colour token also has day, dusk, and night
# (#rrggbb).
proc engine::list {kind} {
    set c [Catalogue]
    set out {}
    switch -- $kind {
        symbol - linestyle - pattern {
            set key [dict get {symbol symbols linestyle linestyles pattern patterns} $kind]
            foreach item [dict get $c $key] {
                set d [dict create id [dict get $item id] description [dict get $item desc]]
                if {[dict exists $item bounds]} {dict set d bounds [dict get $item bounds]}
                if {[dict exists $item cell]} {dict set d cell [dict get $item cell]}
                lappend out $d
            }
        }
        color {
            set hex {}
            foreach pal {day dusk night} {
                foreach item [dict get $c colors $pal] {
                    dict set hex [dict get $item token] $pal [dict get $item hex]
                }
            }
            foreach item [dict get $c colors day] {
                set token [dict get $item token]
                lappend out [dict merge [dict create id $token description [dict get $item desc]] [dict get $hex $token]]
            }
        }
        default {error "bad kind \"$kind\": must be symbol, linestyle, pattern, or color"}
    }
    return $out
}

# The PNG bytes of one item, or "" for an unknown ID. The options are
# those of tile57::symbology png: -palette -size -ratio -scale -rotation
# -pivot -bbox -curve -angle -length -phase -ground. A value over its
# limit, or a pattern cell over 640 px (cell x px_per_mm x scale x ratio),
# gives the error code TILE57 BADARG with a message that names the limit.
proc engine::png {kind id args} {
    return [tile57::symbology png $kind $id {*}$args]
}

# ---- the debug panels (dbg.tcl) ----------------------------------------------

namespace eval engine {
    # The mariner defaults, read at the first use.
    variable dbgDefaults {}
    # The calls that dbgQuiet took out of the list of tile57::stats.
    variable dbgCalls {}
}

# The result dict of the features of a cell description (JSON): features
# and timings. MARINER is a dict of settings, and TRACE 1 adds the rule
# trace of each feature.
proc engine::dbgPortray {spec mariner trace} {
    return [tile57::portray feature -spec $spec -mariner $mariner -trace $trace]
}

# The last 200 calls of the engine, the oldest first: dicts with the keys
# cmd, ms, bytes, and ok. RESET 1 empties the list after that.
proc engine::dbgStats {{reset 0}} {
    variable dbgCalls
    set new [expr {$reset ? [tile57::stats -reset] : [tile57::stats]}]
    set all [lrange [concat $dbgCalls $new] end-199 end]
    if {$reset} {set dbgCalls {}}
    return $all
}

# Runs a command whose engine calls stay out of dbgStats. The binding keeps
# 200 calls, so the calls before the command move to a list of the app.
proc engine::dbgQuiet {args} {
    variable dbgCalls
    set dbgCalls [lrange [concat $dbgCalls [tile57::stats -reset]] end-199 end]
    catch {uplevel 1 $args} result options
    tile57::stats -reset
    return -options $options $result
}

# The default of each mariner setting, a dict.
proc engine::dbgMariner {} {
    variable dbgDefaults
    if {$dbgDefaults eq ""} {set dbgDefaults [tile57::mariner defaults]}
    return $dbgDefaults
}

# The px in one mm of an item at scale 1.
proc engine::dbgPxPerMm {} {
    return [dict get [Catalogue] px_per_mm]
}
