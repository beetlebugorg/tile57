# The grid of symbols or patterns, and the list of line styles: a widget
# with its own create command.
#
#   symbology::grid::create PATH -kind symbol|linestyle|pattern
#                           ?-palette day|dusk|night? ?-ratio R? ?-command CMD?
#   symbology::grid::items PATH LIST      ;# the dicts of engine::list
#   symbology::grid::select PATH ID       ;# the selection and the focus tile
#   symbology::grid::selection PATH       ;# the ID of the selection, or ""
#   symbology::grid::see PATH ID          ;# scrolls the tile into view
#   symbology::grid::palette PATH ?P?     ;# day, dusk, or night
#   symbology::grid::filter PATH ?IDS?    ;# the visible subset in the order of IDS;
#                                         ;# no IDS: all, in the order of the items
#   symbology::grid::focus PATH           ;# the focus goes to the focus tile
#   symbology::grid::stats PATH           ;# the counts and the times of the work
#
# PATH is a ttk::frame. It is a flex container that wraps the tiles and
# scrolls them. The tile of an item is the ttk::label PATH.t_ID: the
# picture over the ID. The grid is one tab stop. Only the focus tile has
# -takefocus 1, and the arrow keys move the focus from tile to tile. The
# selection follows the focus. CMD gets "select ID" 150 ms after the last
# move or at Space, "open ID" at Enter or at a double click, and "copy ID"
# at Primary+C. A call of `select` from a script gives no "select" to CMD.
# PATH gets <<GridDrawn>> when each
# tile shows the picture of the current palette.
#
# The line styles are one column of rows: a picture of 240x32 px, then the
# ID over the description. Each picture is the line at scale 1 along the
# whole box, so the left margin is the same in each row.
#
# The pictures come from engine::png. A symbol has its size on a chart, and
# one over 60 of the 72 px of its box is smaller (symbology::thumb::scale).
# A smaller one shows the badge of symbology::thumb::badge in the top right
# corner of the tile. The engine puts the middle of the union of the drawing and the
# pivot in the middle of the canvas, and some pivots are far from the
# drawing (the topmarks). So the canvas is larger by the offset of the
# drawing, and the grid crops the 72 px box about the middle of the
# drawing. A pattern is drawn at scale 1. An empty result of the engine
# gives the neutral well.
#
# The work goes in this order: the tiles in view, then the tiles of 2
# screens ahead and 1 screen behind, then the rest. Each step runs from
# `after 0`, so the window gets its events between the steps. A tile with
# no picture yet shows a neutral well and its ID. Each tile has one photo,
# made before the tiles: a new photo costs more with each widget in the
# window, and a new picture in a photo costs less. The cache has the PNG
# bytes of each picture, with the key of the kind, the ID, the palette,
# and the pixel ratio. At a palette change, each tile keeps its picture
# until the picture of the new palette is there. `destroy PATH` deletes
# each photo of the grid.

if {![namespace exists ::symbology::thumb]} {app::source params.tcl}
if {![namespace exists ::symbology::theme]} {app::source theme.tcl}
if {![namespace exists ::symbology::text]} {app::source text.tcl}

namespace eval symbology::grid {
    # The state of each grid. S has the keys "PATH,NAME". The arrays of
    # one value for each item have the keys "PATH,ID": I (the item dict),
    # F (the fit: {SCALE DX DY}), P (the index in the visible order), H
    # (the item is hidden by a filter), T (the photo of the tile), and W
    # (the cache key of the picture in the photo). B ("PATH,KEY") has the
    # PNG bytes of a key, or "" for an empty result or an error of the
    # engine. R (photo) has the scheme of the frame of the photo. O
    # ("PATH,SCHEME PALETTE") has the overlay photo of a frame.
    variable S
    variable I
    variable F
    variable P
    variable H
    variable T
    variable W
    variable B
    variable R
    variable O
    foreach v {S I F P H T W B R O} {array set $v {}}
    # The logical side of the picture of a symbol or a pattern in px, and
    # the logical size of the picture of a line style. The time slices of the work in
    # ms: the bytes of the engine, then the photos (Work). The delay of
    # "select" in ms. The time of the type-ahead buffer in ms.
    variable box 72
    variable line {240 32}
    variable slice 30
    variable long 300
    variable delay 150
    variable typeahead 700
    # The S-52 colour token of the ground of the engine pictures.
    variable ground NODTA
    variable styled 0
}

# ---- create and destroy ----------------------------------------------------

proc symbology::grid::create {path args} {
    variable S
    set o [dict create -kind symbol -palette day -ratio 1 -command {}]
    if {[llength $args] % 2} {
        error "wrong # args: should be \"symbology::grid::create path -kind symbol|linestyle|pattern ?-palette P? ?-ratio R? ?-command CMD?\""
    }
    foreach {k v} $args {
        if {![dict exists $o $k]} {
            error "bad option \"$k\": must be -command, -kind, -palette, or -ratio"
        }
        dict set o $k $v
    }
    set kind [dict get $o -kind]
    if {$kind ni {symbol linestyle pattern}} {
        error "bad kind \"$kind\": must be symbol, linestyle, or pattern"
    }
    CheckPalette [dict get $o -palette]
    set ratio [dict get $o -ratio]
    if {![string is double -strict $ratio] || $ratio < 1 || $ratio > 4} {
        error "bad ratio \"$ratio\": must be a number from 1 to 4"
    }
    Style
    ttk::frame $path
    ztk::class $path add [expr {$kind eq "linestyle" ? "symrows" : "symgrid"}]
    ztk::accessible $path -role listbox \
        -name [dict get {symbol Symbols linestyle {Line styles} pattern Patterns} $kind]
    foreach {k v} [list kind $kind palette [dict get $o -palette] \
            ratio $ratio command [dict get $o -command] ids {} order {} \
            focus "" selection "" typed "" typedAt 0 pending "" work "" \
            gen 0 sig "" view {} queue {} next 0 ranked {} \
            scheme [Scheme] stats [dict create start 0 first {} all {} empty 0 error {}]] {
        set S($path,$k) $v
    }
    lassign [Px $path] w h
    set S($path,blank) [image create photo -width $w -height $h -density $ratio]
    # The photo of the decode of a picture that the grid crops.
    set S($path,tmp) [image create photo -density $ratio]
    Blank $path
    bind $path <Destroy> [list symbology::grid::Destroyed $path %W]
    if {$kind ne "linestyle"} {bind $path <Configure> [list symbology::grid::Center $path %w]}
    return $path
}

# Puts the columns of the tiles in the middle of the list. The last row
# keeps its left edge, which "justify-content: center" would not do. A
# tile has 104 px, a gap 8 px, and the list 12 px at each side (Style).
proc symbology::grid::Center {path width} {
    set room [expr {$width - 24}]
    set cols [expr {max(1, ($room + 8) / 112)}]
    set left [expr {12 + max(0, ($room + 8 - 112 * $cols) / 2)}]
    set pad [list $left 12 12 12]
    if {[$path cget -padding] ne $pad} {$path configure -padding $pad}
}

proc symbology::grid::Destroyed {path w} {
    variable S
    if {$w ne $path || ![info exists S($path,kind)]} return
    after cancel $S($path,work)
    after cancel $S($path,pending)
    Forget $path
    image delete $S($path,blank) $S($path,tmp)
    unset -nocomplain [namespace current]::R($S($path,blank))
    variable O
    foreach {k img} [array get O $path,*] {image delete $img}
    array unset O $path,*
    array unset S $path,*
}

# Deletes the photos and the item state of a grid.
proc symbology::grid::Forget {path} {
    variable T
    variable R
    foreach {k img} [array get T $path,*] {
        image delete $img
        unset -nocomplain R($img)
    }
    foreach v {I F P H T W B} {
        array unset [namespace current]::$v $path,*
    }
}

# ---- the commands ----------------------------------------------------------

proc symbology::grid::items {path list} {
    variable S
    variable I
    variable F
    variable T
    Check $path
    after cancel $S($path,pending)
    after cancel $S($path,work)
    set S($path,work) ""
    set S($path,pending) ""
    foreach w [winfo children $path] {destroy $w}
    Forget $path
    set S($path,focus) ""
    set S($path,selection) ""
    set S($path,stats) [dict create start [clock microseconds] first {} all {} empty 0 error {}]
    set S($path,ranked) {}
    incr S($path,gen)
    set kind $S($path,kind)
    set ppm [PxPerMm]
    set blank $S($path,blank)
    set ratio $S($path,ratio)
    set top [winfo toplevel $path]
    set ids {}
    # The photos first, then the tiles.
    foreach d $list {
        set id [dict get $d id]
        lappend ids $id
        set I($path,$id) $d
        set F($path,$id) [Fit $kind $d $ppm]
        set T($path,$id) [image create photo -density $ratio]
    }
    foreach id $ids {
        set t $path.t_$id
        if {$kind eq "linestyle"} {
            Row $path $id
        } else {
            ttk::label $t -image $blank -text $id -compound top \
                -anchor center -font TkFixedFont -takefocus 0
        }
        bindtags $t [list $t SymbologyGrid TLabel $top all]
    }
    set S($path,ids) $ids
    Order $path $ids
    if {[llength $ids]} {
        Roving $path [lindex $ids 0]
        Select $path [lindex $ids 0]
    }
    Schedule $path
    return
}

# The tile of a line style: the picture, the ID, and under the ID a label
# with the description. A label has one font and one colour, so the
# description is a second label.
proc symbology::grid::Row {path id} {
    variable S
    variable I
    variable line
    set t $path.t_$id
    ttk::label $t -image $S($path,blank) -text "$id\n" -compound left \
        -anchor w -font TkFixedFont -takefocus 0
    ttk::label $t.d -text [symbology::text describe [dict get $I($path,$id) description]] \
        -anchor w -takefocus 0
    ztk::class $t.d add symdesc
    bindtags $t.d [list $t.d SymbologyGridPart TLabel all]
    # The space between a picture and its text in a ttk::label is 4 px.
    set x [expr {[lindex $line 0] + 4}]
    place $t.d -x $x -rely 0.5 -relwidth 1 -width [expr {-$x}] -anchor nw
}

proc symbology::grid::select {path id} {
    variable S
    variable P
    Check $path
    if {![info exists P($path,$id)]} {
        error "no visible item \"$id\" in $path"
    }
    after cancel $S($path,pending)
    set S($path,pending) ""
    set had [string match $path.* [::focus]]
    Roving $path $id
    Select $path $id
    if {$had} {::focus $path.t_$id}
    flex see $path.t_$id
    Schedule $path
    return
}

proc symbology::grid::selection {path} {
    variable S
    Check $path
    return $S($path,selection)
}

# The focus goes to the focus tile. Gives 0 when the grid shows no tile.
proc symbology::grid::focus {path} {
    variable S
    Check $path
    if {![llength $S($path,order)]} {return 0}
    ::focus $path.t_$S($path,focus)
    flex see $path.t_$S($path,focus)
    return 1
}

proc symbology::grid::see {path id} {
    variable I
    Check $path
    if {![info exists I($path,$id)]} {error "no item \"$id\" in $path"}
    flex see $path.t_$id
    Schedule $path
    return
}

proc symbology::grid::palette {path args} {
    variable S
    variable B
    Check $path
    if {[llength $args] == 0} {return $S($path,palette)}
    if {[llength $args] != 1} {
        error "wrong # args: should be \"symbology::grid::palette path ?palette?\""
    }
    set p [lindex $args 0]
    CheckPalette $p
    if {$p eq $S($path,palette)} return
    set S($path,palette) $p
    set S($path,stats) [dict create start [clock microseconds] first {} all {} empty 0 error {}]
    incr S($path,gen)
    Schedule $path
    return
}

# A new pixel ratio, for a screen of another density: each picture is drawn
# again.
proc symbology::grid::ratio {path r} {
    variable S
    variable T
    variable O
    Check $path
    if {$r == $S($path,ratio)} return
    set S($path,ratio) $r
    array unset O $path,*
    lassign [Px $path] w h
    # A new image of the same name has no size of the old one.
    image create photo $S($path,blank) -width $w -height $h -density $r
    image create photo $S($path,tmp) -density $r
    Blank $path
    foreach id $S($path,ids) {
        image create photo $T($path,$id) -density $r
        $path.t_$id configure -image $S($path,blank)
    }
    set S($path,stats) [dict create start [clock microseconds] first {} all {} empty 0 error {}]
    incr S($path,gen)
    Schedule $path
}

proc symbology::grid::filter {path args} {
    variable S
    variable P
    Check $path
    if {[llength $args] > 1} {
        error "wrong # args: should be \"symbology::grid::filter path ?ids?\""
    }
    if {[llength $args] == 0} {
        set keep $S($path,ids)
    } else {
        set known {}
        foreach id $S($path,ids) {dict set known $id 1}
        set keep {}
        foreach id [lindex $args 0] {
            if {[dict exists $known $id]} {
                lappend keep $id
                dict unset known $id
            }
        }
    }
    Order $path $keep
    incr S($path,gen)
    # The focus tile stays when it is visible. Else the focus goes to the
    # first visible tile, and the selection stays.
    if {[llength $keep] && ![info exists P($path,$S($path,focus))]} {
        set had [expr {[::focus] eq "$path.t_$S($path,focus)"}]
        Roving $path [lindex $keep 0]
        if {$had} {::focus $path.t_[lindex $keep 0]}
    }
    Schedule $path
    return
}

# The counts and the times of the work, a dict: n (the items), drawn (the
# tiles that show the picture of the current palette), empty (the empty
# results and the errors of the engine), error (the ID and the message of
# the last error, or ""), first (ms to the last tile in view), and all (ms
# to the last tile). The times start at `items` or at `palette`. A time is
# "" until the work gets there.
proc symbology::grid::stats {path} {
    variable S
    variable W
    Check $path
    set drawn 0
    foreach id $S($path,ids) {
        if {[info exists W($path,$id)] && $W($path,$id) eq [Key $path $id]} {incr drawn}
    }
    set d $S($path,stats)
    dict unset d start
    return [dict merge [dict create n [llength $S($path,ids)] drawn $drawn] $d]
}

# ---- the parts of the commands ---------------------------------------------

proc symbology::grid::Check {path} {
    variable S
    if {![info exists S($path,kind)]} {error "\"$path\" is not a grid"}
}

proc symbology::grid::CheckPalette {p} {
    if {$p ni {day dusk night}} {
        error "bad palette \"$p\": must be day, dusk, or night"
    }
}

# The CSS px in one mm of an item at scale 1. engine::list does not give
# this value, so it comes from the catalogue of engine.tcl, with the value
# of the engine (72 px in one inch) as a default.
proc symbology::grid::PxPerMm {} {
    if {[llength [info commands ::engine::Catalogue]]} {
        set c [engine::Catalogue]
        if {[dict exists $c px_per_mm]} {return [dict get $c px_per_mm]}
    }
    return [expr {72 / 25.4}]
}

# The logical size of a picture: {WIDTH HEIGHT}.
proc symbology::grid::Box {path} {
    variable S
    variable box
    variable line
    if {$S($path,kind) eq "linestyle"} {return $line}
    return [list $box $box]
}

# The size of a picture in device px: {WIDTH HEIGHT}.
proc symbology::grid::Px {path} {
    variable S
    return [lmap v [Box $path] {expr {int(round($v * $S($path,ratio)))}}]
}

proc symbology::grid::Key {path id} {
    variable S
    return "$S($path,kind) $id $S($path,palette) $S($path,ratio)"
}

# The scale of an item, and the offset in CSS px of the middle of its
# drawing from the middle of the canvas: {SCALE DX DY}.
proc symbology::grid::Fit {kind d ppm} {
    variable box
    if {$kind ne "symbol" || ![dict exists $d bounds]} {return {1 0 0}}
    lassign [dict get $d bounds] x0 y0 x1 y1
    set s [symbology::thumb scale [expr {$x1 - $x0}] [expr {$y1 - $y0}] $ppm $box]
    # The limit of the engine.
    if {$s > 64} {set s 64}
    set k [expr {$ppm * $s}]
    set ux [expr {(min($x0, 0) + max($x1, 0)) / 2.0}]
    set uy [expr {(min($y0, 0) + max($y1, 0)) / 2.0}]
    set dx [expr {(($x0 + $x1) / 2.0 - $ux) * $k}]
    set dy [expr {(($y0 + $y1) / 2.0 - $uy) * $k}]
    return [list $s $dx $dy]
}

# Sets the visible IDs, in the order of KEEP. The name of a tile is its ID
# and its description, and its description is "N of M". The order on the
# screen is the order of creation, so KEEP in another order gives each of
# its tiles the flex option -order.
proc symbology::grid::Order {path keep} {
    variable S
    variable I
    variable P
    variable H
    set want {}
    foreach id $keep {dict set want $id 1}
    set S($path,order) $keep
    array unset P $path,*
    foreach id $S($path,ids) {
        if {![dict exists $want $id] && ![info exists H($path,$id)]} {
            ztk::class $path.t_$id add gone
            set H($path,$id) 1
        }
    }
    set ranked [expr {$keep ne [lmap id $S($path,ids) {
        if {![dict exists $want $id]} continue
        set id
    }]}]
    foreach id $S($path,ranked) {
        if {!$ranked || ![dict exists $want $id]} {flex $path.t_$id -order 0}
    }
    set S($path,ranked) [expr {$ranked ? $keep : {}}]
    set m [llength $keep]
    set n 0
    foreach id $keep {
        set t $path.t_$id
        set P($path,$id) $n
        incr n
        if {[info exists H($path,$id)]} {
            ztk::class $t remove gone
            unset H($path,$id)
        }
        if {$ranked} {flex $t -order $n}
        set desc [symbology::text describe [dict get $I($path,$id) description]]
        set name [expr {$desc eq "" ? $id : "$id, $desc"}]
        ztk::accessible $t -role option -name $name -description "$n of $m"
    }
}

# Makes ID the focus tile: the one tile with -takefocus 1.
proc symbology::grid::Roving {path id} {
    variable S
    set old $S($path,focus)
    if {$old ne "" && [winfo exists $path.t_$old]} {
        $path.t_$old configure -takefocus 0
    }
    $path.t_$id configure -takefocus 1
    set S($path,focus) $id
}

proc symbology::grid::Select {path id} {
    variable S
    set old $S($path,selection)
    if {$old ne "" && [winfo exists $path.t_$old]} {
        $path.t_$old state !selected
    }
    $path.t_$id state selected
    set S($path,selection) $id
}

proc symbology::grid::Call {path args} {
    variable S
    if {![info exists S($path,command)] || $S($path,command) eq ""} return
    uplevel #0 [list {*}$S($path,command) {*}$args]
}

# ---- the keys and the mouse ------------------------------------------------

# The grid and the ID of a tile, or of a part of a tile: its badge (b) or
# its description (d).
proc symbology::grid::Of {w} {
    if {[winfo name $w] in {b d}} {set w [winfo parent $w]}
    return [list [winfo parent $w] [string range [winfo name $w] 2 end]]
}

# Moves the focus and the selection to the tile at INDEX of the visible
# order. CMD gets "select ID" after the delay, and a newer move cancels
# the call of an older move.
proc symbology::grid::Go {path index} {
    variable S
    variable delay
    set n [llength $S($path,order)]
    if {$n == 0} return
    if {$index < 0} {set index 0}
    if {$index >= $n} {set index [expr {$n - 1}]}
    set id [lindex $S($path,order) $index]
    Roving $path $id
    Select $path $id
    ::focus $path.t_$id
    flex see $path.t_$id
    after cancel $S($path,pending)
    set S($path,pending) [after $delay [list symbology::grid::Selected $path $id]]
    Schedule $path
}

proc symbology::grid::Selected {path id} {
    variable S
    if {![info exists S($path,pending)]} return
    set S($path,pending) ""
    Call $path select $id
}

# Gives a pending "select" to CMD now.
proc symbology::grid::Flush {path} {
    variable S
    if {$S($path,pending) eq ""} return
    after cancel $S($path,pending)
    set S($path,pending) ""
    Call $path select $S($path,selection)
}

# The count of the tiles on a row, and the count of the rows in view.
proc symbology::grid::Shape {path} {
    variable S
    set order $S($path,order)
    set n [llength $order]
    if {$n == 0} {return {1 1}}
    set y0 [winfo y $path.t_[lindex $order 0]]
    set cols 1
    while {$cols < $n && [winfo y $path.t_[lindex $order $cols]] == $y0} {incr cols}
    set rows 1
    if {$cols < $n} {
        set pitch [expr {[winfo y $path.t_[lindex $order $cols]] - $y0}]
        if {$pitch > 0} {
            set rows [expr {max(1, [winfo height $path] / $pitch)}]
        }
    }
    return [list $cols $rows]
}

# A key on a tile. Gives "break" for a key that the grid uses.
proc symbology::grid::Press {w keysym char state} {
    variable S
    variable P
    lassign [Of $w] path id
    if {![info exists P($path,$id)]} return
    set i $P($path,$id)
    set n [llength $S($path,order)]
    # Alt with a key belongs to the window, such as Alt+Left. Alt is Mod1
    # (8), or Option (16) on macOS.
    if {$state & ([tk windowingsystem] eq "aqua" ? 16 : 8)} return
    # Primary is Control (4), or Command (Mod1, 8) on macOS.
    set primary [expr {($state & 4) || ([tk windowingsystem] eq "aqua" && ($state & 8))}]
    switch -- $keysym {
        Left - Right - Up - Down - Home - End - Prior - Next {
            lassign [Shape $path] cols rows
            set row [expr {$i - $i % $cols}]
            switch -- $keysym {
                Left {set j [expr {$i - 1}]}
                Right {set j [expr {$i + 1}]}
                Up {set j [expr {$i - $cols}]}
                Down {
                    set j [expr {$i + $cols}]
                    # From the row above a short last row: the last tile.
                    if {$j >= $n && $row + $cols < $n} {set j [expr {$n - 1}]}
                }
                Home {set j [expr {$primary ? 0 : $row}]}
                End {set j [expr {$primary ? $n - 1 : min($row + $cols, $n) - 1}]}
                Prior {set j [expr {max($i - $rows * $cols, $i % $cols)}]}
                Next {set j [expr {min($i + $rows * $cols, $n - 1)}]}
            }
            if {$j >= 0 && $j < $n && $j != $i} {Go $path $j}
            return -code break
        }
        Return - KP_Enter {
            # A pending "select" goes first, so CMD gets "select ID" before
            # "open ID".
            Flush $path
            Call $path open $id
            return -code break
        }
        space {
            # The selection follows the focus, so Space only ends the delay.
            Flush $path
            return -code break
        }
        c - C {
            if {$primary} {
                Call $path copy $id
                return -code break
            }
        }
    }
    # Control (4) or Mod1 (8) with a letter is not type-ahead. The mask
    # has no Mod2 (16, NumLock on X11), so type-ahead works with NumLock on.
    if {($state & 12) == 0 && [string length $char] == 1 && [string is alnum $char]} {
        TypeAhead $path $char
        return -code break
    }
}

# Type-ahead: the next visible ID that starts with the typed text. The text
# starts again after a pause longer than the type-ahead time. One letter
# looks from the tile after the focus tile, and a longer text looks from
# the focus tile.
proc symbology::grid::TypeAhead {path char} {
    variable S
    variable P
    variable typeahead
    set now [clock milliseconds]
    if {$now - $S($path,typedAt) > $typeahead} {set S($path,typed) ""}
    set S($path,typedAt) $now
    append S($path,typed) [string toupper $char]
    set text $S($path,typed)
    set order $S($path,order)
    set n [llength $order]
    set i $P($path,$S($path,focus))
    set from [expr {[string length $text] == 1 ? $i + 1 : $i}]
    for {set k 0} {$k < $n} {incr k} {
        set j [expr {($from + $k) % $n}]
        if {[string equal -nocase -length [string length $text] $text [lindex $order $j]]} {
            if {$j != $i} {Go $path $j}
            return
        }
    }
}

proc symbology::grid::Click {w} {
    variable P
    lassign [Of $w] path id
    if {[info exists P($path,$id)]} {Go $path $P($path,$id)}
}

proc symbology::grid::Double {w} {
    lassign [Of $w] path id
    Call $path open $id
}

# ---- the pictures ----------------------------------------------------------

# The scheme of the chrome: light or dark.
proc symbology::grid::Scheme {} {
    return [ztk::style scheme]
}

# The colour of the ground of the engine pictures in palette P.
proc symbology::grid::Ground {p} {
    variable ground
    variable grounds
    if {![info exists grounds]} {
        set grounds {}
        foreach c [engine::list color] {
            if {[dict get $c id] eq $ground} {
                foreach q {day dusk night} {dict set grounds $q [dict get $c $q]}
            }
        }
    }
    if {[dict exists $grounds $p]} {return [dict get $grounds $p]}
    return #93aebb
}

# The two lines of the frame of a well, on the chrome SCHEME over the
# ground of palette P: {OUTER INNER}. The outer line is --line-strong. The
# inner line is 25% black (light chrome) or 25% white (dark chrome) over
# the ground.
proc symbology::grid::Lines {scheme p} {
    set outer [dict get [symbology::theme colors $scheme] --line-strong]
    set to [expr {$scheme eq "dark" ? 255 : 0}]
    scan [string trimleft [Ground $p] #] %2x%2x%2x r g b
    set inner #
    foreach v [list $r $g $b] {
        append inner [format %02x [expr {int(round($v * 0.75 + $to * 0.25))}]]
    }
    return [list $outer $inner]
}

# Draws the frame of a well on IMG: two lines of 1 logical px each. P is
# the palette of the picture, by default the current palette. A change of
# a photo costs more with more widgets in the window, so the frame is one
# copy of an overlay photo (O) with a clear middle.
proc symbology::grid::Frame {path img {p ""}} {
    variable S
    variable R
    variable O
    set scheme [Scheme]
    if {[info exists R($img)] && $R($img) eq $scheme} return
    if {$p eq ""} {set p $S($path,palette)}
    set k "$path,$scheme $p"
    if {![info exists O($k)]} {
        lassign [Lines $scheme $p] outer inner
        set r [expr {max(1, int(round($S($path,ratio))))}]
        lassign [Px $path] w h
        set ov [image create photo -width $w -height $h]
        foreach {c d} [list $outer 0 $inner $r] {
            set e [expr {$d + $r}]
            $ov put $c -to $d $d [expr {$w - $d}] $e
            $ov put $c -to $d [expr {$h - $e}] [expr {$w - $d}] [expr {$h - $d}]
            $ov put $c -to $d $e $e [expr {$h - $e}]
            $ov put $c -to [expr {$w - $e}] $e [expr {$w - $d}] [expr {$h - $e}]
        }
        set O($k) $ov
    }
    $img copy $O($k) -compositingrule overlay
    set R($img) $scheme
}

# The neutral well of a tile with no picture: a grey fill and the frame.
proc symbology::grid::Blank {path} {
    variable S
    variable R
    set img $S($path,blank)
    set fill [expr {[Scheme] eq "dark" ? "#3a3833" : "#d6d1c4"}]
    $img put $fill -to 0 0 [image width $img] [image height $img]
    unset -nocomplain R($img)
    Frame $path $img
}

# The PNG bytes of the picture of ID for the current palette, from the
# engine, in B. A call of the engine gives no new frame. An error of the
# engine, such as a pattern cell over its cap, gives empty bytes, and the
# stats of the grid keep its message.
proc symbology::grid::Bytes {path id} {
    variable S
    variable F
    variable B
    set key [Key $path $id]
    if {[info exists B($path,$key)]} return
    lassign $F($path,$id) s dx dy
    # The canvas holds the box about the middle of the drawing.
    lassign [Box $path] bw bh
    set cw [expr {$bw + 2 * int(ceil(abs($dx)))}]
    set ch [expr {$bh + 2 * int(ceil(abs($dy)))}]
    if {[catch {engine::png $S($path,kind) $id -size [list $cw $ch] \
            -scale $s -palette $S($path,palette) -ratio $S($path,ratio)} png]} {
        dict set S($path,stats) error "$id: $png"
        set png ""
    }
    set B($path,$key) $png
}

# Puts the picture of ID for the current palette in the photo of its
# tile. An empty result of the engine gives the neutral well. A tile shows
# the neutral well until its first picture, and the first picture makes
# its badge.
proc symbology::grid::Draw {path id} {
    variable S
    variable F
    variable T
    variable W
    variable B
    variable R
    variable box
    set key [Key $path $id]
    if {[info exists W($path,$id)] && $W($path,$id) eq $key} return
    Bytes $path $id
    set png $B($path,$key)
    set img $T($path,$id)
    set t $path.t_$id
    if {$png eq ""} {
        $t configure -image $S($path,blank)
        set W($path,$id) $key
        dict incr S($path,stats) empty
        return
    }
    lassign $F($path,$id) s dx dy
    if {$dx == 0 && $dy == 0} {
        $img put $png
    } else {
        # The box about the middle of the drawing.
        set r $S($path,ratio)
        set cw [expr {$box + 2 * int(ceil(abs($dx)))}]
        set ch [expr {$box + 2 * int(ceil(abs($dy)))}]
        lassign [Px $path] side
        set x [expr {int(round(($cw / 2.0 + $dx - $box / 2.0) * $r))}]
        set y [expr {int(round(($ch / 2.0 + $dy - $box / 2.0) * $r))}]
        set tmp $S($path,tmp)
        $tmp blank
        $tmp put $png
        ztk::photo crop $tmp $img $x $y [expr {$x + $side}] [expr {$y + $side}]
    }
    unset -nocomplain R($img)
    Frame $path $img
    set W($path,$id) $key
    $t configure -image $img
    if {![winfo exists $t.b]} {
        set badge [symbology::thumb badge $s]
        if {$badge ne ""} {
            ztk::badge $t.b -text $badge
            ztk::class $t.b add symfit
            ztk::accessible $t.b -name "shown at $badge"
            bindtags $t.b [list $t.b SymbologyGridPart Badge all]
            # The top right corner of the tile, on the well: the badge
            # covers a part of the frame, and the least of the drawing.
            place $t.b -relx 1 -x -2 -y 2 -anchor ne
        }
    }
}

# ---- the work --------------------------------------------------------------

proc symbology::grid::Schedule {path} {
    variable S
    if {$S($path,work) eq ""} {
        set S($path,work) [after 0 [list symbology::grid::Work $path]]
    }
}

# The first and the last index of the visible order with a tile between
# the y values TOP and BOTTOM of the container. A binary search: the y of
# the tiles grows with the index.
proc symbology::grid::Span {path top bottom} {
    variable S
    set order $S($path,order)
    set n [llength $order]
    # The first tile whose bottom is below TOP.
    set lo 0
    set hi $n
    while {$lo < $hi} {
        set mid [expr {($lo + $hi) / 2}]
        set t $path.t_[lindex $order $mid]
        if {[winfo y $t] + [winfo height $t] <= $top} {set lo [expr {$mid + 1}]} else {set hi $mid}
    }
    set a $lo
    # The first tile whose top is at BOTTOM or below.
    set hi $n
    while {$lo < $hi} {
        set mid [expr {($lo + $hi) / 2}]
        if {[winfo y $path.t_[lindex $order $mid]] < $bottom} {set lo [expr {$mid + 1}]} else {set hi $mid}
    }
    return [list $a [expr {$lo - 1}]]
}

# The tiles that do not show the picture of the current palette, as
# {VIEW AHEAD REST}: the tiles in view; the tiles of 2 screens ahead and
# 1 screen behind; the other tiles, with the tiles that a filter hides
# last.
proc symbology::grid::Todo {path} {
    variable S
    variable W
    variable H
    set h [winfo height $path]
    if {$h <= 1 && [winfo ismapped [winfo toplevel $path]]} {
        # The first step after `items`: the layout of the tiles.
        update idletasks
        set h [winfo height $path]
    }
    if {$h <= 1} {
        # No layout yet: the first 60 tiles count as the view.
        set view {0 59}
        set near {60 179}
    } else {
        set view [Span $path 0 $h]
        set near [Span $path -$h [expr {3 * $h}]]
    }
    lassign $view v0 v1
    lassign $near n0 n1
    set tail " $S($path,palette) $S($path,ratio)"
    set kind $S($path,kind)
    set out {{} {} {}}
    set i 0
    foreach id $S($path,order) {
        if {![info exists W($path,$id)] || $W($path,$id) ne "$kind $id$tail"} {
            lset out [expr {$i >= $v0 && $i <= $v1 ? 0 : $i >= $n0 && $i <= $n1 ? 1 : 2}] end+1 $id
        }
        incr i
    }
    foreach k [array names H $path,*] {
        set id [string range $k [string length $path,] end]
        if {![info exists W($path,$id)] || $W($path,$id) ne "$kind $id$tail"} {
            lset out 2 end+1 $id
        }
    }
    return $out
}

# One step of the work:
#  1. The tiles in view get their pictures, all in one step.
#  2. The engine makes the bytes of the other tiles, in steps of one
#     slice. These steps change no photo, so they give no new frame.
#  3. The other tiles get their photos, in steps of one long slice. Each
#     step gives one new frame.
# The lists of Todo stay until the items, the palette, the filter, the
# scroll offset, or the height of the grid change (the signature "sig").
proc symbology::grid::Work {path} {
    variable S
    variable B
    variable W
    variable slice
    variable long
    if {![info exists S($path,work)]} return
    set S($path,work) ""
    set sig [list $S($path,gen) [flex scroll $path] [winfo height $path]]
    if {$sig ne $S($path,sig)} {
        lassign [Todo $path] view near rest
        set S($path,view) $view
        set S($path,queue) [concat $near $rest]
        set S($path,next) 0
        set S($path,sig) $sig
    }
    set start [dict get $S($path,stats) start]
    if {[llength $S($path,view)]} {
        foreach id $S($path,view) {Draw $path $id}
        set S($path,view) {}
        # The layout can show more tiles after the first step.
        set S($path,sig) ""
        Schedule $path
        return
    }
    if {[dict get $S($path,stats) first] eq ""} {
        dict set S($path,stats) first [expr {([clock microseconds] - $start) / 1000.0}]
    }
    set queue $S($path,queue)
    set n [llength $queue]
    if {$S($path,next) < $n} {
        set end [expr {[clock milliseconds] + $slice}]
        set i $S($path,next)
        while {$i < $n} {
            set id [lindex $queue $i]
            incr i
            if {![info exists B($path,[Key $path $id])]} {
                Bytes $path $id
                if {[clock milliseconds] >= $end} break
            }
        }
        set S($path,next) $i
        Schedule $path
        return
    }
    if {$n} {
        set end [expr {[clock milliseconds] + $long}]
        set i 0
        foreach id $queue {
            incr i
            if {![info exists W($path,$id)] || $W($path,$id) ne [Key $path $id]} {
                Draw $path $id
                if {[clock milliseconds] >= $end} break
            }
        }
        set S($path,queue) [lrange $queue $i end]
        set S($path,next) [llength $S($path,queue)]
        Schedule $path
        return
    }
    # A last check of each tile.
    lassign [Todo $path] view near rest
    if {[llength $view] + [llength $near] + [llength $rest]} {
        set S($path,sig) ""
        Schedule $path
        return
    }
    if {[dict get $S($path,stats) all] eq ""} {
        dict set S($path,stats) all [expr {([clock microseconds] - $start) / 1000.0}]
        event generate $path <<GridDrawn>>
    }
}

# ---- the chrome ------------------------------------------------------------

# At a change of the scheme, the frames of the wells take the colours of
# the new chrome.
proc symbology::grid::SchemeChanged {} {
    variable S
    variable T
    variable W
    variable B
    foreach k [array names S *,kind] {
        set path [string range $k 0 end-5]
        if {$S($path,scheme) eq [Scheme]} continue
        set S($path,scheme) [Scheme]
        Blank $path
        foreach id $S($path,ids) {
            if {[info exists W($path,$id)] && $B($path,$W($path,$id)) ne ""} {
                Frame $path $T($path,$id) [lindex $W($path,$id) 2]
            }
        }
    }
}

# The stylesheet and the bindings of the grid, made at the first create.
proc symbology::grid::Style {} {
    variable styled
    if {$styled} return
    set styled 1
    set l [symbology::theme colors light]
    set d [symbology::theme colors dark]
    ztk::style add [string map [list \
            @SOFT@ [dict get $l --accent-soft] @LINE@ [dict get $l --line-strong] \
            @DSOFT@ [dict get $d --accent-soft] @DLINE@ [dict get $d --line-strong]] {
        TFrame.symgrid {
            display: flex; flex-wrap: wrap; align-content: flex-start;
            overflow-y: auto; gap: 8px; padding: 12px;
            --grid-soft: @SOFT@; --grid-line: @LINE@;
        }
        @media (prefers-color-scheme: dark) {
            TFrame.symgrid { --grid-soft: @DSOFT@; --grid-line: @DLINE@; }
        }
        TFrame.symgrid > TLabel {
            flex: 0 0 104px; padding: 6px 4px 4px 4px;
            border: 2px solid transparent; border-radius: 6px;
        }
        TFrame.symgrid > TLabel:hover { border-color: var(--grid-line); }
        TFrame.symgrid > TLabel:state(selected) {
            border-color: var(--accent); background: var(--grid-soft);
        }
        TFrame.symgrid > TLabel:focus {
            outline: 2px solid var(--focus-ring); outline-offset: 2px;
        }
        TFrame.symgrid > TLabel.gone { display: none; }
        TFrame.symrows {
            display: flex; flex-direction: column;
            overflow-y: auto; gap: 4px; padding: 8px 12px;
            --grid-soft: @SOFT@; --grid-line: @LINE@;
        }
        @media (prefers-color-scheme: dark) {
            TFrame.symrows { --grid-soft: @DSOFT@; --grid-line: @DLINE@; }
        }
        TFrame.symrows > TLabel {
            flex: 0 0 44px; padding: 4px 6px;
            border: 2px solid transparent; border-radius: 6px;
        }
        TFrame.symrows > TLabel:hover { border-color: var(--grid-line); }
        TFrame.symrows > TLabel:state(selected) {
            border-color: var(--accent); background: var(--grid-soft);
        }
        TFrame.symrows > TLabel:focus {
            outline: 2px solid var(--focus-ring); outline-offset: 2px;
        }
        TFrame.symrows > TLabel.gone { display: none; }
        TLabel.symdesc { font-family: Inter; font-size: 12px; padding: 0px; color: var(--muted); text-overflow: ellipsis; }
        Badge.symfit { font-size: 10px; padding: 0px 4px; }
    }]
    bind SymbologyGrid <Key> {symbology::grid::Press %W %K %A %s}
    foreach tag {SymbologyGrid SymbologyGridPart} {
        bind $tag <ButtonPress-1> {symbology::grid::Click %W}
        bind $tag <Double-ButtonPress-1> {symbology::grid::Double %W}
    }
    bind all <<SchemeChanged>> {+symbology::grid::SchemeChanged}
}
