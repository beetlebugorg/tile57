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
# limit, or a pattern cell over 854 px (cell x px_per_mm x scale x ratio),
# gives the error code TILE57 BADARG with a message that names the limit.
proc engine::png {kind id args} {
    return [tile57::symbology png $kind $id {*}$args]
}

# ---- The feature form of the Lab page -----------------------------------------

# The attributes of an S-57 class: a dict with class, name, s101, and
# attributes. An empty s101 means that the source has no entry for the
# class. An attribute is a dict with acronym, name, type (enum, list,
# integer, float, string, or unknown), unit, values (CODE NAME ...), source
# (catalogue, adapter, dropped, or none), and s101. An unknown class gives
# the error code TILE57 UNKNOWN_CLASS.
proc engine::attributes {class} {
    return [tile57::enc attributes $class]
}

# One S-57 attribute, for a row that a person adds by hand. An unknown
# acronym gives the error code TILE57 UNKNOWN_ATTRIBUTE.
proc engine::attribute {acronym} {
    return [tile57::enc attribute $acronym]
}

# ---- The Real charts page (casepage.tcl) -------------------------------------

# Opens a chart and gives its handle. SOURCE is {PATH} or {-bytes BYTES}. A
# source chart with a path has the updates beside it, and bytes have none.
proc engine::chartopen {source} {
    return [tile57::chart open {*}$source]
}

proc engine::chartclose {chart} {
    $chart close
}

# The picture of a view, for a photo: raw pixels (PPM), as a PNG is packed
# here and unpacked at once by the photo. AT is {LON LAT}, SIZE is {W H} in
# px, and SETTINGS is a dict of mariner settings.
proc engine::chartpicture {chart at zoom size settings} {
    return [$chart ppm -at $at -zoom $zoom -size $size -mariner $settings]
}

# The features at a place: a list of dicts with class and attrs.
proc engine::chartquery {chart at zoom} {
    return [$chart query -at $at -zoom $zoom]
}

# ---- the Inspector (inspector.tcl) ---------------------------------------------

# cell for a source chart, archive for a PMTiles archive.
proc engine::chartupdate {chart} {
    set d [dict merge {update 0 complete 1} [$chart info]]
    return [::list update [dict get $d update] complete [dict get $d complete]]
}

proc engine::chartkind {chart} {
    return [dict get [$chart info] kind]
}

# The indexes of the features that the display has at a place, with MARINER, a dict of
# the mariner settings that differ from the defaults. `$chart at` takes the settings of
# the chart, and equal ones cost nothing.
proc engine::chartat {chart lon lat zoom {mariner {}}} {
    set m [dict merge [tile57::mariner defaults] $mariner]
    set of {}
    foreach {key from} {simplified_symbols simplified_points radar_overlay radar_overlay four_shades four_shade_water
        full_light_lines show_full_sector_lines ignore_scale_minimum ignore_scamin
        shallow_water_dangers show_isolated_dangers_shallow safety_contour safety_contour safety_depth safety_depth
        shallow_contour shallow_contour deep_contour deep_contour} {dict set of $key [dict get $m $from]}
    dict set of plain_boundaries [expr {[dict get $m boundary_style] eq "plain"}]
    set language [expr {[dict exists $m preferred_language] ? [dict get $m preferred_language] : ""}]
    dict set of preferred_language [expr {$language eq "" ? "eng" : $language}]
    $chart settings $of
    return [$chart at $lon $lat $zoom]
}

# The indexes of the features of a class of a source chart.
proc engine::chartfeatures {chart class} {
    return [$chart features $class]
}

# The dict of a feature of a source chart: class, prim, and attrs.
proc engine::chartfeature {chart index} {
    return [$chart feature $index]
}

# The geometry of each feature of the classes of a source chart: a dict of
# index and GeoJSON geometry. The engine leaves out a feature with no
# geometry, and then the class has no entry here.
proc engine::chartgeometry {chart source classes} {
    set out {}
    set got {}
    set d [tile57::enc features {*}$source [join $classes ,]]
    if {$d eq ""} {return {}}
    foreach f [dict get $d features] {
        dict lappend got [dict get $f properties class] [dict get $f geometry]
    }
    dict for {class list} $got {
        set all [$chart features $class]
        if {[llength $all] != [llength $list]} continue
        foreach i $all g $list {dict set out $i $g}
    }
    return $out
}

# The dict of dbgPortray for one feature of a source chart.
proc engine::chartportray {chart index mariner trace} {
    return [$chart portray $index -trace $trace -mariner $mariner]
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

# ---- The live result of the Lab page (lab.tcl) ---------------------------------

# The features of a cell description (JSON) after the rules: a dict with
# features and timings. Each feature is a dict with id, class, s101,
# instructions, items, and trace. MARINER is a dict of the settings that are
# not at their default.
proc engine::labPortray {spec mariner} {
    return [tile57::portray feature -spec $spec -mariner $mariner -trace 1]
}

# The PNG bytes of the features of a cell description. The options are those
# of tile57::portray png: -size -zoom -palette -ratio -ground -at -draw
# -mariner.
proc engine::labPng {spec args} {
    return [tile57::portray png -spec $spec {*}$args]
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
