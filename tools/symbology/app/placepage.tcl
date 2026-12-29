# The Where page of the detail: on how many NOAA charts the selected item is,
# and where they are.
#
#   symbology::placepage::mount FRAME   ;# makes the page in FRAME
#   symbology::placepage::whole         ;# the map with each place
#   symbology::placepage::zoom STEP     ;# nearer (1) or farther (-1)
#   symbology::placepage::open NAME     ;# opens a chart of the list in the Inspector
#   symbology::placepage::shown         ;# what the page shows, a dict
#
# The page has the count, a small map, and the list of the charts on the map.
# The map has squares with one number each: the count of the charts there. A
# click on a square goes nearer, until one chart is left. A click on that one,
# or on a line of the list, opens the chart in the Inspector at the place.
# When the chart is not on this computer, a question comes above the list with
# its size, and a press on its button loads the chart from NOAA (app::noaa).
#
# places.tcl has the data and the arithmetic. The texts come through
# app::read, below the folder of --cases: the two lists at the first show, and
# the places of an item at its show. A page that is not on the screen reads and
# draws nothing until its next show.

namespace eval symbology::placepage {
    variable frame {}
    variable map {}
    # The lists are read: "" (not yet), ok, or none.
    variable index {}
    # The item on the page, its rows, and the view. The view of an item is
    # "" before its first draw: then the map shows each place.
    variable item {}
    variable rows {}
    variable charts 0
    variable view {}
    # 1 after a move by the person: a new size of the map keeps the view.
    variable own 0
    # The squares of the world at the zoom step, and the ones on the map.
    variable squares {}
    variable groups {}
    # The part of the coast on the map: {LEVEL COLOUR X0 Y0 X1 Y1}, or "". The levels
    # that are read: level -> 1, or 0 when there is no file.
    variable shore {}
    variable coasts {}
    # The timer of the list: it is new when the map rests.
    variable listing {}
    # Chart name -> {LON LAT}, for the lines of the list.
    variable places {}
    variable last {state none}
    variable timer {}
    variable dirty 1
    # The press on the map: {X Y VIEW}, and 1 after a drag.
    variable press {}
    variable moved 0
    # The chart that is not here yet: {name lon lat step folder size text why},
    # where step is ask, size, ready, load, or fail. "": no such chart. Then the
    # timer that asks for the state of the host, and {BYTES TIME} of the last
    # step of the load.
    variable offer {}
    variable polling {}
    variable heard {}
    # The most lines in the list. The page says it when there are more.
    variable limit 300
    variable sheet {}
}

proc symbology::placepage::mount {f} {
    variable frame $f
    variable map
    variable sheet [ztk::style add [app::text places.css]]

    set v $f.view
    frame $v -borderwidth 0
    ztk::class $v add wpage

    frame $v.head -borderwidth 0
    ztk::class $v.head add whead
    ttk::label $v.head.count -text ""
    ztk::class $v.head.count add count
    ttk::label $v.head.note -text "" -anchor w -justify left
    ztk::class $v.head.note add note

    frame $v.well -borderwidth 1 -relief solid
    ztk::class $v.well add wwell
    set map $v.well.c
    canvas $map -highlightthickness 0 -borderwidth 0 -width 200 -height 160 -takefocus 1
    ztk::class $map add wwell
    ztk::accessible $map -role image \
        -description "The arrow keys move the map. Plus and minus zoom. Home shows each place. The list below has the charts on the map."
    pack $map -fill both -expand 1

    frame $v.bar -borderwidth 0
    ztk::class $v.bar add wbar
    ttk::button $v.bar.out -text "−" -width 3 -command {symbology::placepage::zoom -1}
    ztk::accessible $v.bar.out -name "Zoom out"
    ztk::tooltip $v.bar.out "Zoom out (-)"
    ttk::button $v.bar.in -text "+" -width 3 -command {symbology::placepage::zoom 1}
    ztk::accessible $v.bar.in -name "Zoom in"
    ztk::tooltip $v.bar.in "Zoom in (+)"
    ttk::button $v.bar.all -text "Whole map" -command symbology::placepage::whole
    ztk::tooltip $v.bar.all "Shows each place (Home)"
    ttk::label $v.bar.text -text "" -anchor w
    ztk::class $v.bar.text add note

    # The question before the load of a chart of NOAA.
    frame $v.offer -borderwidth 0
    ztk::class $v.offer add woffer
    ztk::class $v.offer add gone
    ttk::label $v.offer.text -text "" -anchor w -justify left
    ztk::class $v.offer.text add otext
    frame $v.offer.row -borderwidth 0
    ztk::class $v.offer.row add wbar
    ttk::button $v.offer.row.load -text "Load the chart" -command symbology::placepage::LoadOffer
    ttk::button $v.offer.row.folder -text "Folder…" -command symbology::placepage::Folder
    ztk::accessible $v.offer.row.folder -name "Choose the folder for the charts of NOAA"
    ttk::button $v.offer.row.stop -text "Cancel" -command symbology::placepage::Forget
    bind $v.offer <Key-Escape> {symbology::placepage::Forget; break}
    foreach b {load folder stop} {
        bind $v.offer.row.$b <Key-Escape> {symbology::placepage::Forget; break}
        # The choice of a line with Return puts the focus on the button, and
        # the next Return presses it.
        foreach e {Return KP_Enter} {bind $v.offer.row.$b <Key-$e> {%W invoke; break}}
    }

    frame $v.list -borderwidth 0
    ztk::class $v.list add wlist
    ttk::treeview $v.list.tree -show headings -columns {chart scale count place} -selectmode browse \
        -height 5 -takefocus 1 -yscrollcommand [list $v.list.y set]
    ztk::accessible $v.list.tree -name "Charts on the map" -description "Enter opens the chart."
    foreach {c text width anchor} {chart Chart 110 w scale Scale 90 e count Places 70 e place Position 200 w} {
        $v.list.tree heading $c -text $text -anchor $anchor
        $v.list.tree column $c -width $width -anchor $anchor -stretch [expr {$c eq "place"}]
    }
    ttk::scrollbar $v.list.y -orient vertical -takefocus 0 -command [list $v.list.tree yview]
    pack $v.list.y -side right -fill y
    pack $v.list.tree -side left -fill both -expand 1

    ttk::label $v.none -text "" -justify center -anchor center
    ztk::class $v.none add wnone

    bind $map <Configure> symbology::placepage::Resized
    bind $map <ButtonPress-1> {focus %W; symbology::placepage::Press %x %y}
    bind $map <B1-Motion> {symbology::placepage::Drag %x %y}
    bind $map <ButtonRelease-1> {symbology::placepage::Release %x %y}
    bind $map <Motion> {symbology::placepage::Pointer %x %y}
    bind $map <MouseWheel> {symbology::placepage::Nearer %x %y [expr {max(-1.0, min(1.0, %D / 240.0))}]; break}
    foreach {key x y} {Left 1 0 Right -1 0 Up 0 1 Down 0 -1} {
        bind $map <Key-$key> "symbology::placepage::Pan $x $y; break"
    }
    foreach {key cmd} {
        plus {zoom 1} equal {zoom 1} KP_Add {zoom 1} minus {zoom -1} KP_Subtract {zoom -1} Home whole
    } {
        bind $map <Key-$key> "symbology::placepage::$cmd; break"
    }
    bind $v.list.tree <Key-Return> {symbology::placepage::OpenLine [%W focus]; break}
    bind $v.list.tree <ButtonRelease-1> {
        if {[%W identify region %x %y] eq "cell"} {symbology::placepage::OpenLine [%W identify row %x %y]}
    }
    bind $f <Map> symbology::placepage::Shown
    bind $v <Configure> {if {"%W" eq "$symbology::placepage::frame.view"} {symbology::placepage::Wrap %w}}
    bind . <<SymbologyFile>> +symbology::placepage::Schedule
    foreach key {tab item} {symbology::state::on $key symbology::placepage::Schedule}
    symbology::state::on scheme {apply {{key value} {symbology::placepage::Draw}}}
    pack forget $f.empty
    pack $v.offer.text -side top -fill x
    pack $v.offer.row -side top -fill x
    pack $v.offer.row.load $v.offer.row.folder $v.offer.row.stop -side left
    pack $v -fill both -expand 1
    Schedule
}

# ---- the commands ------------------------------------------------------------------

proc symbology::placepage::whole {} {
    variable map
    variable rows
    if {![llength $rows]} return
    Go [symbology::places fit $rows [winfo width $map] [winfo height $map]]
}

proc symbology::placepage::zoom {step} {
    variable map
    Nearer [expr {[winfo width $map] / 2.0}] [expr {[winfo height $map] / 2.0}] $step
}

# Opens a chart of the list at its place.
proc symbology::placepage::open {name} {
    variable places
    if {![dict exists $places $name]} {error "no chart \"$name\" on the map"}
    return [OpenAt $name {*}[dict get $places $name]]
}

# Opens a chart at a place. A chart can be in more than one square, and the
# list has one place of it, so a click on a square gives a place of its own.
proc symbology::placepage::OpenAt {name lon lat} {
    if {![symbology::inspector::has $name]} {
        if {[Loads]} {
            Offer $name $lon $lat
            return 0
        }
        symbology::history::notice "This app does not have the chart $name. Start it with --enc DIR to open each chart. DIR is a folder with the charts of NOAA."
        return 0
    }
    Forget
    set zoom [symbology::places zoom [lindex [symbology::places chart $name] 0]]
    variable item
    symbology::inspector::arrive $name [list [format %.5f $lon] [format %.5f $lat] $zoom] [lindex $item 1]
    return 1
}

# ---- a chart that is not here -----------------------------------------------------

# 1 when the host can load a chart of NOAA.
proc symbology::placepage::Loads {} {
    return [dict get [app::config] noaa]
}

# Asks for the size of the chart. The chart loads after a press on the button.
proc symbology::placepage::Offer {name lon lat} {
    variable offer [dict create name $name lon $lon lat $lat step ask folder [app::noaa folder] size 0 got 0 why {} said {}]
    variable item
    dict set offer item $item
    Start size
}

proc symbology::placepage::Start {kind} {
    variable offer
    variable heard {}
    dict set offer step [expr {$kind eq "size" ? "ask" : "load"}]
    dict set offer why {}
    if {[catch {app::noaa $kind [dict get $offer name]} msg]} {
        dict set offer step fail
        dict set offer why $msg
    } else {
        Poll
    }
    ShowOffer
}

proc symbology::placepage::Poll {} {
    variable polling
    after cancel $polling
    set polling [after 100 symbology::placepage::Heard]
}

# The state of the host, ten times in a second while it works.
proc symbology::placepage::Heard {} {
    variable offer
    variable heard
    if {$offer eq ""} return
    set d [app::noaa state]
    if {$d eq ""} return
    set got [dict get $d got]
    dict set offer got $got
    if {[dict get $d total] > 0} {dict set offer size [dict get $d total]}
    switch -- [dict get $d state] {
        run {
            # No byte in half a minute: NOAA or the network is away.
            set now [clock seconds]
            if {[lindex $heard 0] ne $got} {set heard [list $got $now]}
            if {$now - [lindex $heard 1] > 30} {
                app::noaa stop
                dict set offer step fail
                dict set offer why "NOAA does not answer"
            } else {
                Poll
            }
        }
        fail {
            dict set offer step fail
            dict set offer why [dict get $d error]
        }
        done {
            app::noaa stop
            if {[dict get $offer step] eq "load"} {
                set old $offer
                Forget
                OpenAt [dict get $old name] [dict get $old lon] [dict get $old lat]
                return
            }
            dict set offer step ready
        }
    }
    ShowOffer
}

# The button. With no folder yet the person chooses one first.
proc symbology::placepage::LoadOffer {} {
    variable offer
    if {$offer eq "" || [dict get $offer step] ni {ready fail}} return
    if {[dict get $offer size] == 0 && [dict get $offer step] eq "fail"} {return [Start size]}
    if {[dict get $offer folder] eq "" && ![Folder]} return
    Start load
}

# The dialog of the folder. 0: the person chose none.
proc symbology::placepage::Folder {} {
    variable offer
    if {[catch {app::noaa folder ask} path]} {
        symbology::inspector::Refuse $path
        return 0
    }
    if {$path eq "" || $offer eq ""} {return 0}
    dict set offer folder $path
    # The chart can be in the new folder.
    if {[symbology::inspector::has [dict get $offer name]]} {
        set old $offer
        Forget
        OpenAt [dict get $old name] [dict get $old lon] [dict get $old lat]
        return 0
    }
    ShowOffer
    return 1
}

# Takes the question away, and stops a load.
proc symbology::placepage::Forget {} {
    variable frame
    variable offer
    variable polling
    if {$offer eq ""} return
    after cancel $polling
    app::noaa stop
    set offer {}
    set v $frame.view
    if {[string match $v.offer* [focus]]} {focus $v.list.tree}
    ztk::class $v.offer add gone
}

proc symbology::placepage::ShowOffer {} {
    variable frame
    variable offer
    set f $frame.view.offer
    set name [dict get $offer name]
    set size [symbology::places bytes [dict get $offer size]]
    set folder [dict get $offer folder]
    set where [expr {$folder eq "" ? "You choose the folder for it first." : "It goes into $folder."}]
    switch -- [dict get $offer step] {
        ask {set text "The chart $name is not on this computer. The app asks NOAA for its size."}
        ready {set text "The chart $name is not on this computer. NOAA has it with its updates: $size. $where"}
        load {set text "The chart $name loads: [symbology::places bytes [dict get $offer got]] of $size."}
        fail {set text "The chart $name did not load: [dict get $offer why]."}
    }
    $f.text configure -text $text
    set step [dict get $offer step]
    $f.row.load configure -text [expr {$step eq "fail" ? "Try again" : $folder eq "" ? "Load the chart…" : "Load the chart"}] \
        -state [expr {$step in {ready fail} ? "normal" : "disabled"}]
    $f.row.folder configure -state [expr {$step in {ready fail} && $folder ne "" ? "normal" : "disabled"}]
    ztk::class $f remove gone
    # The count of the bytes changes often: only the steps are read aloud.
    if {$step ne [dict get $offer said]} {
        dict set offer said $step
        ztk::announce $text
        if {$step in {ready fail} && [string match $frame.* [focus]]} {focus $f.row.load}
    }
}

# The state (places, wait, none, or nobuild), kind, id, and, with places, charts,
# rows, view, squares {COUNT X Y}, and lines (the names in the list).
proc symbology::placepage::shown {} {
    variable last
    return $last
}

# ---- the state ----------------------------------------------------------------------

proc symbology::placepage::Schedule {args} {
    variable timer
    variable dirty 1
    if {$timer eq ""} {set timer [after 0 symbology::placepage::Tick]}
}

proc symbology::placepage::Shown {} {
    variable dirty
    if {$dirty} Schedule
}

proc symbology::placepage::Tick {} {
    variable timer {}
    variable frame
    variable dirty
    if {!$dirty || ![winfo viewable $frame]} return
    set dirty 0
    Sync
}

# 1 when the two lists are there. The Real charts page asks this too.
proc symbology::placepage::Load {} {
    variable index
    if {$index ne ""} {return [expr {$index eq "ok"}]}
    if {[dict get [app::config] web] || ![dict get [app::config] cases]} {
        set index none
        return 0
    }
    foreach f {charts items} {
        if {[catch {app::read places/$f.txt} text options]} {
            # A file of the page can come later.
            if {[lrange [dict get $options -errorcode] 0 1] ne "TILE57 PENDING"} {set index none}
            return 0
        }
        set got($f) $text
    }
    symbology::places read $got(charts) $got(items)
    set index ok
    return 1
}

# The words of a mariner setting that an item needs, or "".
proc symbology::placepage::Needs {variant} {
    set words [symbology::text variant $variant]
    return [expr {$words eq "" ? "" : " Only with the mariner setting $words."}]
}

# The words for a digit of a depth, or "".
proc symbology::placepage::Only {id} {
    set words [symbology::places soundings $id]
    return [expr {$words eq "" ? "" : " $words"}]
}

proc symbology::placepage::Message {state text} {
    variable listing
    after cancel $listing
    variable frame
    variable item
    variable last
    variable rows {}
    lassign $item kind id
    set last [dict create state $state kind $kind id $id text $text]
    foreach p {head well bar list} {ztk::class $frame.view.$p add gone}
    ztk::class $frame.view.none remove gone
    $frame.view.none configure -text $text
}

proc symbology::placepage::Sync {} {
    variable frame
    variable index
    variable item
    variable rows
    variable view
    variable own
    set tab [symbology::state::get tab]
    set item [list [lindex [dict get $symbology::shell::tabs $tab] 1] [symbology::state::get item]]
    lassign $item kind id
    variable offer
    if {$offer ne "" && [dict get $offer item] ne $item} Forget
    if {$kind ni {symbol linestyle pattern}} {
        return [Message none "Select a symbol, a line style, or a pattern to see where it is."]
    }
    set noun [lindex [dict get $symbology::shell::tabs $tab] 2]
    if {![Load]} {
        if {$index eq "none"} {
            return [Message nobuild "This build has no list of the places. scripts/catalogue-cases.sh places makes it from a folder of charts."]
        }
        return [Message wait "The list of the charts loads."]
    }
    if {$id eq ""} {return [Message none "Select a $noun to see where it is."]}
    set count [symbology::places count $kind $id]
    if {$count eq ""} {
        # The Real charts page has the parts and the reasons.
        symbology::casepage::Load
        return [Message none [symbology::places why $kind $id [symbology::cases look $kind $id]]]
    }
    if {[catch {app::read [symbology::places file $kind $id]} text options]} {
        if {[lrange [dict get $options -errorcode] 0 1] eq "TILE57 PENDING"} {
            return [Message wait "The places of $id load."]
        }
        return [Message nobuild "The places of $id did not load: $text"]
    }
    variable squares {}
    set rows [symbology::places rows $text]
    set view {}
    set own 0
    variable charts
    lassign $count charts variant
    set v $frame.view
    foreach p {head well bar list} {ztk::class $v.$p remove gone}
    ztk::class $v.none add gone
    $v.head.count configure -text "On [symbology::cases number $charts] of [symbology::cases number [symbology::places total]] NOAA charts"
    $v.head.note configure -text "Each number is the count of the charts in a square. Click a square to go nearer.[Needs $variant][Only $id]"
    update idletasks
    Draw
}

# ---- the map ----------------------------------------------------------------------------

# The colours of the map, from the theme. A square with more charts has more of
# the accent colour.
proc symbology::placepage::Mix {a b share} {
    scan $a #%2x%2x%2x r g l
    scan $b #%2x%2x%2x R G L
    return [format #%02x%02x%02x [expr {round($r + ($R - $r) * $share)}] \
        [expr {round($g + ($G - $g) * $share)}] [expr {round($l + ($L - $l) * $share)}]]
}

proc symbology::placepage::Draw {{later 0}} {
    variable frame
    variable map
    variable item
    variable rows
    variable view
    variable groups
    variable last
    if {![llength $rows]} return
    set w [winfo width $map]
    set h [winfo height $map]
    if {$w < 40 || $h < 40} return
    if {$view eq ""} {set view [symbology::places fit [symbology::places most $rows] $w $h]}
    set c [symbology::theme colors [app::theme]]
    set back [dict get $c --surface]
    Back $w $h [Mix $back [dict get $c --fg] 0.10]
    Coast $w $h [Mix $back [dict get $c --fg] 0.55]
    $map configure -background $back
    $map delete square
    variable squares
    set n [symbology::places step [lindex $view 2]]
    if {[lindex $squares 0] ne $n} {set squares [symbology::places squares $rows $n]}
    set groups [symbology::places groups $squares $view $w $h]
    set most 1
    foreach g $groups {set most [expr {max($most, [dict get $g count])}]}
    set drawn {}
    set i 0
    foreach g $groups {
        foreach k {count x0 y0 x1 y1} {set $k [dict get $g $k]}
        set share [expr {$most == 1 ? 0.5 : 0.18 + 0.82 * log($count) / log($most)}]
        set fill [Mix $back [dict get $c --accent] $share]
        set text [dict get $c [expr {[symbology::theme contrast $fill [dict get $c --fg]] >= [symbology::theme contrast $fill [dict get $c --accent-fg]] ? "--fg" : "--accent-fg"}]]
        $map create rectangle [expr {$x0 + 1}] [expr {$y0 + 1}] [expr {$x1 - 1}] [expr {$y1 - 1}] \
            -fill $fill -outline {} -tags [list square g$i]
        set x [expr {($x0 + $x1) / 2}]
        set y [expr {($y0 + $y1) / 2}]
        $map create text $x $y -text [symbology::places short $count] -fill $text -font {TkDefaultFont 11} \
            -anchor center -tags [list square number g$i]
        lappend drawn [list $count $x $y]
        incr i
    }
    # The coast goes over the colour of a square, and not over its number.
    $map raise coast
    $map raise number
    variable listing
    after cancel $listing
    if {$later} {
        set listing [after 120 symbology::placepage::List]
    } else {
        List
    }
    lassign $item kind id
    set last [dict merge $last [dict create state places kind $kind id $id rows [llength $rows] view $view squares $drawn]]
    ztk::accessible $map -name "Map of the NOAA charts with $id: [llength $drawn] squares"
}

# The back is a set of rectangles that stays: a move of the map moves them
# all at once.
proc symbology::placepage::Back {w h colour} {
    variable map
    if {![llength [$map find withtag back]]} {
        foreach b [symbology::places boxes] {
            lassign $b x0 y0 x1 y1
            $map create rectangle $x0 $y0 $x1 $y1 -outline {} -tags back
        }
        $map create rectangle 0 0 1 1 -outline {} -fill {} -state hidden -tags {back backunit}
    }
    Place back $w $h
    $map itemconfigure back -fill $colour
    $map lower back
}

# Moves the items with the tag TAG to the view. One of them has the tag
# TAGunit: it is the world, and says where they are.
proc symbology::placepage::Place {tag w h} {
    variable map
    variable view
    lassign [$map coords ${tag}unit] ax ay bx by
    lassign [symbology::places px 0 0 $view $w $h] x0 y0
    lassign [symbology::places px 1 1 $view $w $h] x1 y1
    set k [expr {($x1 - $x0) / ($bx - $ax)}]
    $map scale $tag 0 0 $k $k
    lassign [$map coords ${tag}unit] ax ay
    $map move $tag [expr {$x0 - $ax}] [expr {$y0 - $ay}]
}

# The coast is a set of lines that stays, for the map and as much again on
# each side. A view outside of it, or much smaller, or of another level, gets
# new lines.
proc symbology::placepage::Coast {w h colour} {
    variable map
    variable view
    variable shore
    set level [symbology::places level [lindex $view 2]]
    if {![Shore $level]} {set level world}
    lassign [symbology::places at 0 0 $view $w $h] x0 y0
    lassign [symbology::places at $w $h $view $w $h] x1 y1
    lassign $shore have in X0 Y0 X1 Y1
    if {$have ne $level || $in ne $colour || $x0 < $X0 || $y0 < $Y0 || $x1 > $X1 || $y1 > $Y1
            || $X1 - $X0 > 8 * ($x1 - $x0)} {
        $map delete coast
        set box [list [expr {2 * $x0 - $x1}] [expr {2 * $y0 - $y1}] [expr {2 * $x1 - $x0}] [expr {2 * $y1 - $y0}]]
        set shore [list $level $colour {*}$box]
        foreach line [symbology::places shore $level $box] {$map create line $line -fill $colour -tags coast}
        $map create rectangle 0 0 1000000 1000000 -outline {} -fill {} -state hidden -tags {coast coastunit}
    }
    Place coast $w $h
}

# Reads a level of the coast at its first use. 0: it is not there, and the
# map has the coast of the world, or none.
proc symbology::placepage::Shore {level} {
    variable coasts
    if {![dict exists $coasts $level]} {
        if {[catch {app::read places/coast-$level.txt} text options]} {
            # A file of the page can come later.
            if {[lrange [dict get $options -errorcode] 0 1] ne "TILE57 PENDING"} {dict set coasts $level 0}
            return 0
        }
        dict set coasts $level [expr {[symbology::places coast $level $text] > 0}]
    }
    return [dict get $coasts $level]
}

# The charts on the map.
proc symbology::placepage::List {} {
    variable map
    variable listing {}
    set w [winfo width $map]
    set h [winfo height $map]
    variable frame
    variable rows
    variable view
    variable places {}
    variable limit
    variable last
    set tree $frame.view.list.tree
    $tree delete [$tree children {}]
    set all [symbology::places charts $rows $view $w $h]
    foreach c [lrange $all 0 $limit-1] {
        lassign $c name n lon lat
        dict set places $name [list $lon $lat]
        $tree insert {} end -id $name -values [list $name \
            [symbology::cases scale [lindex [symbology::places chart $name] 0]] \
            [symbology::cases number $n] [symbology::cases place $lon $lat]]
    }
    set n [llength $all]
    variable charts
    set text "[symbology::cases number $n]"
    if {$n != $charts} {append text " of [symbology::cases number $charts]"}
    append text " [expr {$charts == 1 ? "chart" : "charts"}] on the map"
    if {$n > $limit} {append text ", $limit in the list"}
    $frame.view.bar.text configure -text "$text."
    set last [dict merge $last [dict create charts $n lines [dict keys $places]]]
}

proc symbology::placepage::Resized {} {
    variable view
    variable own
    variable rows
    if {![llength $rows]} return
    if {!$own} {set view {}}
    Draw
}

proc symbology::placepage::Wrap {width} {
    variable frame
    foreach l {head.note none offer.text} {$frame.view.$l configure -wraplength [expr {max(120, $width - 40)}]}
}

# ---- the input ----------------------------------------------------------------------------

proc symbology::placepage::Go {to} {
    variable view $to
    variable own 1
    Draw 1
}

proc symbology::placepage::Nearer {x y step} {
    variable map
    variable view
    if {$view eq ""} return
    Go [symbology::places nearer $view [winfo width $map] [winfo height $map] $x $y $step]
}

# One arrow key: an eighth of the map.
proc symbology::placepage::Pan {dx dy} {
    variable map
    variable view
    if {$view eq ""} return
    Go [symbology::places move $view [expr {$dx * [winfo width $map] / 8.0}] [expr {$dy * [winfo height $map] / 8.0}]]
}

proc symbology::placepage::Press {x y} {
    variable view
    variable press [list $x $y $view]
    variable moved 0
}

proc symbology::placepage::Drag {x y} {
    variable press
    variable moved
    if {$press eq ""} return
    lassign $press x0 y0 from
    if {!$moved && hypot($x - $x0, $y - $y0) < 4} return
    set moved 1
    Go [symbology::places move $from [expr {$x - $x0}] [expr {$y - $y0}]]
}

proc symbology::placepage::Release {x y} {
    variable press
    variable moved
    if {$press ne "" && !$moved} {Click $x $y}
    set press {}
}

# The square at a px of the map, or "".
proc symbology::placepage::Square {x y} {
    variable groups
    foreach g $groups {
        if {$x >= [dict get $g x0] && $x < [dict get $g x1] && $y >= [dict get $g y0] && $y < [dict get $g y1]} {return $g}
    }
    return {}
}

# One chart opens. More charts: the map shows the places of the square. When
# that is no step nearer, their places are the same, and the list has them.
proc symbology::placepage::Click {x y} {
    variable map
    variable view
    variable frame
    set g [Square $x $y]
    if {$g eq ""} return
    if {[dict get $g count] == 1} {
        set rows [lsort -integer -decreasing -index 1 [dict get $g rows]]
        lassign [lindex $rows 0] name - lon lat
        OpenAt $name $lon $lat
        return
    }
    set to [symbology::places fit [dict get $g rows] [winfo width $map] [winfo height $map]]
    if {[lindex $to 2] <= [lindex $view 2] + 0.2} {
        focus $frame.view.list.tree
        set first [lindex [$frame.view.list.tree children {}] 0]
        $frame.view.list.tree focus $first
        $frame.view.list.tree selection set [list $first]
        return
    }
    Go $to
}

proc symbology::placepage::Pointer {x y} {
    variable map
    $map configure -cursor [expr {[Square $x $y] eq "" ? "" : "hand2"}]
}

proc symbology::placepage::OpenLine {name} {
    if {$name ne ""} {open $name}
}
