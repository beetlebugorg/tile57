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

# ---- The Drawing and Grounds pages (drawing.tcl, groundpage.tcl) ------------

# One item of a kind: its dict of engine::list with the key px_per_mm (the
# CSS px in one mm at scale 1), or "" for an unknown ID.
proc engine::item {kind id} {
    variable index
    if {![info exists index($kind)]} {
        set index($kind) {}
        foreach item [list $kind] {dict set index($kind) [dict get $item id] $item}
    }
    if {![dict exists $index($kind) $id]} {return {}}
    return [dict create {*}[dict get $index($kind) $id] \
        px_per_mm [dict get [Catalogue] px_per_mm]]
}

# The hex value (#rrggbb) of a colour token in a palette, or "" for an
# unknown token.
proc engine::hex {token palette} {
    set item [item color $token]
    if {![dict exists $item $palette]} {return {}}
    return [dict get $item $palette]
}
