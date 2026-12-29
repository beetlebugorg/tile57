# The checks of the feature editor (the Lab tab): the list, the form with
# all the attributes, the live result, the faults, undo, the features at
# one place, the keys, and the links. The engine is the real one: each
# picture and each instruction comes from tile57::portray. The widget paths
# come from paths.tcl.

namespace eval labtest {}

# Waits until no edit and no picture is open.
proc labtest::settle {} {
    for {set i 0} {$i < 100} {incr i} {
        update
        if {![symbology::lab::busy]} return
        after 20 {set ::labtest::tick 1}
        vwait ::labtest::tick
    }
    error "the editor did not finish its work"
}

proc labtest::wait {ms} {
    after $ms {set ::labtest::tick 1}
    vwait ::labtest::tick
    update
}

proc labtest::open {preset} {
    symbology::state::set tab lab
    update
    symbology::lab::open [dict get [symbology::labdata preset $preset] class] $preset
    settle
}

proc labtest::key {keysym {state 0}} {
    ztk::inject . key $keysym -state $state
    update
}

# A new text in the input of an attribute, with the keys.
proc labtest::type {acronym text} {
    focus [paths::labinput $acronym]
    update
    [paths::labinput $acronym] selection range 0 end
    if {$text eq ""} {key Delete} else {ztk::inject . text $text}
    update
}

# The instructions of the features at the place, without the ground, as
# one text. The picture as its bytes.
proc labtest::instructions {} {
    join [lmap f [dict get [symbology::lab::result] features] {
        if {[dict get $f id] eq "below"} continue
        dict get $f instructions
    }] \n
}
proc labtest::picture {} {
    symbology::lab::photo data -format png
}

# 1 when a row of the form is open. A row out of the view is not mapped.
proc labtest::shows {w} {
    expr {"gone" ni [ztk::class $w]}
}

# 1 when the picture has the size of its well.
proc labtest::fills {} {
    lassign [dict get [ztk::draw info symbology::lab::drawing] bbox] x y x2 y2
    expr {abs($x2 - $x - [winfo width $paths::labwell]) <= 8}
}

# The value of an attribute of the selected feature in the model.
proc labtest::value {acronym} {
    symbology::labmodel::value [symbology::labmodel::get sel] $acronym
}

# The rows of a tree, each as {TEXT VALUES TAGS}, with their children.
proc labtest::rows {tree {parent {}}} {
    set out {}
    foreach i [$tree children $parent] {
        lappend out [list [$tree item $i -text] [$tree item $i -values] [$tree item $i -tags]]
        lappend out {*}[rows $tree $i]
    }
    return $out
}

set labtest::status [symbology::state::get status]
wm geometry . 1280x800
symbology::state::set ground usual
symbology::state::set palette day
update

# ---- the list --------------------------------------------------------------------

test lab-1.1 {the Lab tab opens with a sectored light, and the list shows it} -body {
    symbology::state::set preset {}
    symbology::state::set tab lab
    labtest::settle
    list [symbology::labmodel::get preset] [$paths::lablist selection] \
        [winfo ismapped $paths::lab] [winfo ismapped $paths::pages]
} -result {light-sectors e:light-sectors 1 0}

# ---- the first visit --------------------------------------------------------------

test lab-11.1 {the first visit has the examples, one form, and no part for an expert} -body {
    list [$paths::lablist children g:Examples] [$paths::lablist item g:Examples -open] \
        [winfo ismapped $paths::labexpert] [winfo ismapped $paths::labinstructions] \
        [lmap a {COLOUR SECTR1 SECTR2 LITCHR} {winfo ismapped [paths::labrow $a]}] \
        [lmap a {STATUS MARSYS} {winfo ismapped [paths::labrow $a]}] [winfo ismapped $paths::labfind] \
        [[paths::labfeature f1] cget -text] [winfo ismapped [paths::labfeature below]]
} -result [list [lmap p [dict keys [symbology::labwords::examples]] {string cat e: $p}] 1 0 0 {1 1 1 1} {0 0} 0 {Green light} 0]

test lab-11.2 {the picture is the largest part of the page, and its symbols have the size on a chart} -body {
    list [expr {[winfo width $paths::labwell] > 1.5 * [winfo width $paths::labrows]}] $symbology::lab::size \
        [labtest::fills]
} -result {1 1 1}

test lab-11.3 {a label is in plain words, and the acronym is after it} -body {
    set row [paths::labrow LITCHR]
    list [$row.head.name cget -text] [$row.head.acr cget -text] \
        [expr {[winfo rootx $row.head.acr] > [winfo rootx $row.head.name]}] [[paths::labinput LITCHR] get]
} -result {{Flash pattern} LITCHR 1 {On, with short dark gaps (occulting)}}

test lab-11.4 {the line below the picture gives the meaning of the text of a light} -body {
    set out [list [$paths::labnote cget -text]]
    # The name of a light is a text too.
    labtest::open light-all-around
    lappend out [$paths::labnote cget -text]
    labtest::open light-sectors
    set out
} -result {{"Oc G 6s18m8M" on the chart means: green, on, with short dark gaps, every 6 s, 18 m high, seen from 8 miles.} {"Fl(2) W 6s12m9M" on the chart means: white, short flashes, 2 at a time, every 6 s, 12 m high, seen from 9 miles.}}

test lab-11.5 {each edit says what changed} -body {
    set out {}
    labtest::open light-sectors
    foreach {a text} {SIGPER 4 SECTR2 80 LITCHR 2} {
        labtest::type $a $text
        labtest::key Return
        labtest::settle
        lappend out [$paths::labnote cget -text]
    }
    symbology::lab::More 1
    labtest::type MARSYS 1
    labtest::settle
    lappend out [$paths::labnote cget -text]
    symbology::lab::More 0
    symbology::lab::Undo undo
    labtest::settle
    lappend out [$paths::labnote cget -text]
    $paths::labreset invoke
    labtest::settle
    lappend out [$paths::labnote cget -text] [$paths::labreset instate disabled] [labtest::value SIGPER]
} -result {{Repeats every: 6 s is now 4 s. The text on the chart is now "Oc G 4s18m8M".} {Shows to: 90° is now 80°. The picture changed.} {Flash pattern: On, with short dark gaps (occulting) is now Short flashes (flashing). The text on the chart is now "Fl G 4s18m8M".} {Buoyage system is now IALA A. The picture stays the same.} {The last change is undone.} {The picture is as it was at the start. Undo brings your changes back.} 1 6}

test lab-11.6 {a click on a color opens its menu, and a pick changes the color} -body {
    labtest::open light-sectors
    set p [labtest::picture]
    set chip [paths::labrow COLOUR].in.chips.c0
    symbology::lab::ChipMenu COLOUR 0 $chip.m
    set out [list [winfo ismapped [paths::labinput COLOUR]] [$chip.m entrycget 2 -label]]
    $chip.m invoke 2
    update
    labtest::settle
    lappend out [labtest::value COLOUR] [expr {[labtest::picture] ne $p}] [[paths::labfeature f1] cget -text]
    # One more color: the field shows until the focus leaves it.
    symbology::lab::ChipMore COLOUR
    update
    lappend out [winfo ismapped [paths::labinput COLOUR]]
    focus [paths::labinput SECTR1]
    update
    lappend out [winfo ismapped [paths::labinput COLOUR]]
} -result {0 Red 3 1 {Red light 1} 1 0}

test lab-11.7 {the details and the other questions open, and the app keeps the choice} -body {
    labtest::open light-sectors
    $paths::labdetails invoke
    $paths::labmore invoke
    update
    set out [list [[paths::labinput LITCHR] get] [symbology::labmodel::changed f1 LITCHR]]
    lappend out [winfo ismapped $paths::labinstructions] [labtest::shows [paths::labrow STATUS]] \
        [labtest::shows [winfo parent $paths::labfind]] [winfo ismapped [paths::labfeature below]] \
        [app::prefs get lab.details] [app::prefs get lab.more]
} -result "{On, with short dark gaps (occulting) \u00b7 8} 0 1 1 1 1 1 1"

test lab-11.9 {each value of each list has a plain name of its own} -body {
    set bad {}
    foreach class {LIGHTS BOYLAT BOYCAR BCNLAT TOPMAR WRECKS OBSTRN UWTROC LNDMRK RESARE ACHARE FAIRWY BRIDGE CBLSUB} {
        foreach info [dict get [engine::attributes $class] attributes] {
            dict for {c name} [dict get $info values] {
                if {[symbology::lab::CodeOf $info [symbology::labwords::name [dict get $info acronym] $c $name]] ne $c} {
                    lappend bad $class.[dict get $info acronym].$c
                }
            }
        }
    }
    set bad
} -result {}

test lab-11.8 {a class with no questions of its own shows the attributes that the rules read} -body {
    symbology::lab::More 0
    set out {}
    foreach {class preset} {PIPSOL pipeline BERTHS none} {
        symbology::lab::open $class $preset
        labtest::settle
        lappend out [expr {[llength $symbology::lab::top] <= 6}] \
            [labtest::shows [paths::labrow [lindex $symbology::lab::shown 0]]] \
            [llength [lmap a $symbology::lab::top {expr {[symbology::labwords::common $a] ? $a : [continue]}}]]
    }
    symbology::lab::More 1
    set out
} -result {1 1 0 1 1 0}

# The next tests use each attribute and the parts for an expert.
symbology::lab::More 1
symbology::lab::Details 1
labtest::open light-sectors

test lab-1.2 {the list has each class, and the presets below their class} -body {
    set classes {}
    foreach g [$paths::lablist children {}] {
        foreach c [$paths::lablist children $g] {lappend classes [string range $c 2 end]}
    }
    list [expr {[llength $classes] > 130}] [expr {"LIGHTS" in $classes && "BCNLAT" in $classes}] \
        [$paths::lablist children c:WRECKS]
} -result {1 1 {p:wreck-dangerous p:wreck-sounded p:wreck-hull p:wreck-safe n:WRECKS}}

test lab-1.3 {a selection in the list opens the preset after 150 ms} -body {
    $paths::lablist selection set c:WRECKS
    labtest::wait 60
    set early [symbology::labmodel::get class]
    labtest::wait 200
    labtest::settle
    list $early [symbology::labmodel::get class] [symbology::state::get item]
} -result {LIGHTS WRECKS WRECKS}

test lab-1.4 {the search keeps the classes and the presets that match} -body {
    focus $paths::search
    ztk::inject . text "racon"
    update
    set n [llength [$paths::lablist children {}]]
    set hit [$paths::lablist exists p:light-float]
    $paths::search delete 0 end
    symbology::lab::Search
    list $n $hit [expr {[llength [$paths::lablist children {}]] > 5}]
} -result {1 1 1}

# Types a text in the search of the header, and waits for more than the
# delay of the list. An empty text clears the search.
proc labtest::search {text} {
    focus $paths::search
    update
    $paths::search selection range 0 end
    if {$text eq ""} {key Delete} else {ztk::inject . text $text}
    update
    wait 250
    settle
}

test lab-1.5 {a search keeps the edits and the undo steps of a feature that started with no values} -body {
    set out {}
    foreach {class acronym} {WRECKS VALSOU BRIDGE VERCLR} {
        symbology::lab::open $class none
        labtest::settle
        labtest::wait 250
        labtest::type $acronym 5
        labtest::settle
        labtest::search [string tolower $class]
        lappend out [labtest::value $acronym] [symbology::labmodel::can undo] [$paths::lablist selection]
        # With no row of the open feature in the list, no row is selected.
        labtest::search racon
        lappend out [labtest::value $acronym] [$paths::lablist selection]
        labtest::search ""
        lappend out [labtest::value $acronym] [symbology::labmodel::can undo] [$paths::lablist selection]
    }
    set out
} -result {5 1 n:WRECKS 5 {} 5 1 n:WRECKS 5 1 c:BRIDGE 5 {} 5 1 c:BRIDGE}

test lab-1.6 {an edit right after the open stays, and a pick of the open row does nothing} -body {
    set out {}
    foreach {class preset acronym} {WRECKS none VALSOU BRIDGE none VERCLR LIGHTS light-all-around SIGPER} {
        symbology::lab::open $class $preset
        update
        labtest::type $acronym 5
        labtest::wait 250
        lappend out [labtest::value $acronym]
        event generate $paths::lablist <<TreeviewSelect>>
        labtest::wait 250
        lappend out [labtest::value $acronym] [symbology::labmodel::can undo]
    }
    set out
} -result {5 5 1 5 5 1 5 5 1}

test lab-1.7 {a link that opens a feature ends a pick that waits} -body {
    labtest::open light-all-around
    $paths::lablist selection set c:WRECKS
    update
    symbology::lab::open BOYLAT buoy-lateral-port-a
    labtest::wait 250
    labtest::settle
    list [symbology::labmodel::get preset] [$paths::lablist selection]
} -result {buoy-lateral-port-a p:buoy-lateral-port-a}

# The text goes in with the keys. An error of a binding is in
# symbology::errors, and makes one more row of the result.
test lab-1.8 {a quotation mark or a brace in a search field is a text with no match} -body {
    labtest::open light-all-around
    set out {}
    foreach text [list \" \{ \} "a \"b" \\] {
        labtest::search $text
        lappend out [llength [$paths::lablist children {}]] \
            [expr {[string first $text [$paths::lablist cget -emptytext]] >= 0}]
        labtest::search ""
        lappend out [expr {[llength [$paths::lablist children {}]] > 5}] [llength [symbology::lab::Places $text]]
        focus $paths::labfind
        update
        ztk::inject . text $text
        update
        lappend out [winfo ismapped [paths::labrow SIGPER]]
        $paths::labfind selection range 0 end
        labtest::key Delete
        lappend out [winfo ismapped [paths::labrow SIGPER]]
        foreach w [list $paths::labadd $paths::labhand] {
            focus $w
            update
            ztk::inject . text $text
            labtest::key Return
            lappend out [expr {[string match "*S-57 *" [$paths::labnote cget -text]]}]
            $w delete 0 end
            symbology::lab::Note {}
        }
        lappend out [llength [symbology::labmodel::features]]
    }
    lappend out {*}$symbology::errors
    lsort -unique [lmap {a b c d e f g h i} $out {list $a $b $c $d $e $f $g $h $i}]
} -result {{0 1 1 0 0 1 1 1 2}}

# ---- the form ----------------------------------------------------------------------

# Each attribute of a class that has no row, or whose input does not take
# text and the focus.
proc labtest::missing {class} {
    symbology::lab::open $class
    settle
    set bad {}
    foreach a [dict get [engine::attributes $class] attributes] {
        set acr [dict get $a acronym]
        set w [paths::labinput $acr]
        if {![winfo exists $w]} {
            lappend bad "$acr: no row"
            continue
        }
        # A list with a value has a chip in place of the empty field.
        set chip [paths::labrow $acr].in.chips.c0
        if {[winfo exists $chip]} {set w $chip}
        focus $w
        update
        if {![winfo viewable $w]} {lappend bad "$acr: not in view"}
        if {[$w instate disabled]} {lappend bad "$acr: not editable"}
        if {[dict get [ztk::accessible $w] -name] eq ""} {lappend bad "$acr: no name"}
    }
    return $bad
}

test lab-2.1 {each attribute of LIGHTS in the schema has a row that takes input} -body {
    set n [llength [dict get [engine::attributes LIGHTS] attributes]]
    list [expr {$n >= 20}] [labtest::missing LIGHTS]
} -result {1 {}}

test lab-2.2 {each attribute of BCNLAT in the schema has a row that takes input} -body {
    set n [llength [dict get [engine::attributes BCNLAT] attributes]]
    list [expr {$n >= 15}] [labtest::missing BCNLAT]
} -result {1 {}}

test lab-2.2.1 {a chip of a colour has one width for each colour} -setup {
    labtest::open light-sectors
} -body {
    set chip [paths::labrow COLOUR].in.chips.c0
    set widths {}
    foreach code {1 2 3 4 5 6 8 9 10 11 12 13} {
        symbology::lab::ChipPut COLOUR 0 $code
        update
        lappend widths [winfo width $chip]
    }
    list [llength [lsort -unique $widths]] [expr {[lindex $widths 0] > 60}]
} -result {1 1}

test lab-2.3 {the input fits the type: names for codes, a list with chips, numbers with a unit} -body {
    labtest::open light-all-around
    list [winfo class [paths::labinput LITCHR]] [[paths::labinput LITCHR] get] \
        [winfo exists [paths::labrow COLOUR].in.chips.c0] [[paths::labrow COLOUR].in.chips.c0 cget -text] \
        [winfo class [paths::labinput SIGPER]] [[paths::labrow SIGPER].unit cget -text] \
        [winfo class [paths::labinput OBJNAM]]
} -result "TCombobox {Short flashes (flashing) \u00b7 2} 1 White TSpinbox s TEntry"

test lab-2.4 {an attribute that is not in the schema goes in by its acronym} -body {
    labtest::open light-all-around
    set before [winfo exists [paths::labrow SORIND]]
    focus $paths::labhand
    ztk::inject . text sorind
    labtest::key Return
    set focus [focus]
    ztk::inject . text "US,US,graph,Chart 1"
    labtest::settle
    list $before [expr {$focus eq [paths::labinput SORIND]}] [labtest::value SORIND]
} -result {0 1 {US,US,graph,Chart 1}}

test lab-2.5 {an unknown acronym gives a message and no row} -body {
    focus $paths::labhand
    update
    ztk::inject . text nosuch
    labtest::key Return
    set text [$paths::labnote cget -text]
    $paths::labhand delete 0 end
    list $text [winfo exists [paths::labrow NOSUCH]]
} -result {{S-57 has no attribute NOSUCH.} 0}

test lab-2.6 {find keeps the rows that match the acronym or the name} -body {
    labtest::open light-all-around
    focus $paths::labfind
    ztk::inject . text sector
    update
    set a [list [winfo ismapped [paths::labrow SECTR1]] [winfo ismapped [paths::labrow SIGPER]]]
    $paths::labfind delete 0 end
    symbology::lab::Find
    update
    lappend a [winfo ismapped [paths::labrow SIGPER]]
} -result {1 0 1}

# ---- the live result ------------------------------------------------------------------

# Types a value, and gives the parts that changed: instructions, picture.
proc labtest::effect {acronym text} {
    set i [instructions]
    set p [picture]
    type $acronym $text
    settle
    set out {}
    if {[instructions] ne $i} {lappend out instructions}
    if {[picture] ne $p} {lappend out picture}
    return $out
}

test lab-3.1 {a change of LITCHR and of SIGPER changes the instructions and the picture} -body {
    labtest::open light-all-around
    list [labtest::effect LITCHR "8 occulting"] [labtest::effect SIGPER 12]
} -result {{instructions picture} {instructions picture}}

test lab-3.2 {a change of COLOUR changes the instructions and the picture} -body {
    labtest::open light-all-around
    set i [labtest::instructions]
    set p [labtest::picture]
    focus [paths::labrow COLOUR].in.chips.c0
    update
    labtest::key Delete
    ztk::inject . text red
    labtest::key Return
    labtest::settle
    list [labtest::value COLOUR] [expr {[labtest::instructions] ne $i}] [expr {[labtest::picture] ne $p}]
} -result {3 1 1}

test lab-3.3 {a change of SECTR1 and of SECTR2 changes the instructions and the picture} -body {
    labtest::open light-sector-one
    list [labtest::effect SECTR1 90] [labtest::effect SECTR2 200]
} -result {{instructions picture} {instructions picture}}

test lab-3.4 {the sectors change the S-101 class} -body {
    labtest::open light-all-around
    set a [dict get [symbology::lab::Of [symbology::lab::result] f1] s101 class]
    labtest::type SECTR1 45
    labtest::type SECTR2 135
    labtest::settle
    set b [dict get [symbology::lab::Of [symbology::lab::result] f1] s101 class]
    list $a $b [lindex [labtest::rows $paths::labs101] 0 0]
} -result {LightAllAround LightSectored LightSectored}

test lab-3.5 {a changed instruction has a mark with its old value, and the row a mark too} -body {
    labtest::open light-all-around
    labtest::type SIGPER 15
    labtest::settle
    set marks [lmap r [labtest::rows $paths::labinstructions] {
        if {"mark" ni [lindex $r 2]} continue
        lindex $r 1 1
    }]
    list [expr {[llength $marks] >= 1}] [string match "*was *6s*" $marks] \
        [string match "SIGPER *" [[paths::labrow SIGPER].head.acr cget -text]] \
        [[paths::labrow HEIGHT].head.acr cget -text]
} -result {1 1 1 HEIGHT}

test lab-3.6 {the run waits 120 ms after the last key} -body {
    labtest::open light-all-around
    set before [symbology::lab::result]
    labtest::type OBJNAM Quick
    set now [expr {[symbology::lab::result] eq $before}]
    labtest::settle
    list $now [expr {[symbology::lab::result] eq $before}]
} -result {1 0}

test lab-3.7 {the rows of the attributes that the rules read have a mark} -body {
    labtest::open light-all-around
    list [expr {"read" in [ztk::class [paths::labrow COLOUR].head.name]}] \
        [expr {"read" in [ztk::class [paths::labrow INFORM].head.name]}]
} -result {1 0}

test lab-3.8 {each preset gives a drawing with no error of the rules} -body {
    set bad {}
    foreach name [symbology::labdata presets] {
        labtest::open $name
        set r [symbology::lab::result]
        if {[llength $symbology::lab::faults]} {
            lappend bad "$name: $symbology::lab::faults"
            continue
        }
        set items {}
        foreach f [dict get $r features] {
            if {[dict get $f id] ne "below"} {lappend items {*}[dict get $f items]}
            foreach e [dict get $f trace] {
                if {[dict get $e event] eq "err"} {lappend bad "$name: [dict get $e message]"}
            }
        }
        # The engine draws a sounding with no rule.
        if {![llength $items] && $name ne "sounding"} {lappend bad "$name: no item"}
        foreach i $items {if {[dict get $i id] eq "QUESMRK1"} {lappend bad "$name: QUESMRK1"}}
    }
    set bad
} -result {}

# ---- what each attribute does -------------------------------------------------------------

# Waits until the rows say what each attribute does.
proc labtest::judged {} {
    settle
    for {set i 0} {$i < 3000 && [symbology::lab::judging]} {incr i} {wait 10}
    if {[symbology::lab::judging]} {error "the work on the attributes did not end"}
}

# The line of a row, or "".
proc labtest::line {acronym} {
    set f [paths::labeffect $acronym]
    if {"gone" in [ztk::class $f]} {return {}}
    return [string trim [$f.text cget -text]]
}

test lab-10.1 {CATCAM of a cardinal beacon: only with simplified symbols, and its button switches them} -body {
    symbology::state::set mariner {}
    labtest::open beacon-cardinal-south
    labtest::judged
    set out [list [labtest::line CATCAM] [labtest::line BCNSHP]]
    set before [labtest::instructions]
    labtest::type CATCAM 1
    labtest::judged
    lappend out [expr {[labtest::instructions] eq $before}]
    focus [paths::labinput CATCAM]
    labtest::key Tab
    lappend out [expr {[focus] eq "[paths::labeffect CATCAM].go"}] \
        [expr {[dict get [ztk::accessible [focus]] -name] eq "Switch to simplified symbols"}]
    labtest::key space
    lappend out [symbology::state::get mariner] [expr {[focus] eq [paths::labinput CATCAM]}]
    labtest::judged
    lappend out [labtest::line CATCAM] [labtest::line BCNSHP] [string match *BCNCAR01* [labtest::instructions]]
    [paths::labeffect BCNSHP].go invoke
    labtest::judged
    lappend out [symbology::state::get mariner] [labtest::line CATCAM]
} -cleanup {symbology::state::set mariner {}} -result {{Only with simplified symbols} {} 1 1 1 {simplified_points 1} 1 {} {Only with paper chart symbols} 1 {} {Only with simplified symbols}}

test lab-10.2 {an attribute that no rule uses says so, and is after the ones that matter} -body {
    labtest::open beacon-cardinal-south
    labtest::judged
    set shown $symbology::lab::shown
    set y {}
    foreach a {OBJNAM CONDTN} {lappend y [winfo rooty [paths::labrow $a]]}
    list [labtest::line CONDTN] [labtest::line OBJNAM] \
        [expr {[lsearch -exact $shown OBJNAM] < [lsearch -exact $shown CONDTN]}] [expr {[lindex $y 0] < [lindex $y 1]}] \
        [dict get [ztk::accessible [paths::labinput CONDTN]] -description]
} -result {{Not shown on the chart} {} 1 1 {Not shown on the chart}}

test lab-10.3 {the values that draw the same say it, and a pick of one has a clean name} -body {
    labtest::open beacon-cardinal-south
    labtest::type BCNSHP 5
    labtest::key Return
    labtest::judged
    set w [paths::labinput BCNSHP]
    set same [lsearch -inline [$w cget -values] {* 7 (same picture)}]
    set out [list [string match {*(same picture)} $same] [string match {*(same picture)} [lsearch -inline [$w cget -values] {* 3}]]]
    $w current [lsearch -exact [$w cget -values] $same]
    labtest::settle
    lappend out [labtest::value BCNSHP] [string match {*same picture*} [$w get]] $symbology::lab::faults
} -result {1 0 7 0 {}}

test lab-10.4 {another feature ends the work, and the calls are not in the timings} -body {
    set symbology::labeffect::memory {}
    labtest::open beacon-cardinal-south
    set n [llength [engine::dbgStats]]
    while {[symbology::labeffect::step] == 0} {labtest::wait 5}
    set out [symbology::lab::judging]
    symbology::lab::Select f2
    lappend out [symbology::labeffect::step] [dict exists $symbology::lab::effects CATCAM]
    labtest::judged
    lappend out [dict exists $symbology::lab::effects TOPSHP] [dict exists $symbology::lab::effects CATCAM] \
        [expr {[llength [engine::dbgStats]] - $n <= 4}]
} -result {1 0 0 1 0 1}

# ---- the faults ------------------------------------------------------------------------

test lab-4.1 {a bad value has its fault beside the field, and the last good picture stays} -body {
    labtest::open light-sector-one
    set p [labtest::picture]
    set r [symbology::lab::result]
    labtest::type SECTR2 400
    labtest::key Return
    labtest::settle
    set out [list [[paths::labfault SECTR2] cget -text] [winfo ismapped [paths::labfault SECTR2]] \
        [[paths::labinput SECTR2] instate invalid] \
        [expr {[labtest::picture] eq $p}] [expr {[symbology::lab::result] eq $r}]]
    labtest::type SECTR2 200
    labtest::settle
    lappend out [winfo ismapped [paths::labfault SECTR2]] [[paths::labinput SECTR2] instate invalid] \
        [expr {[labtest::picture] ne $p}]
} -result {{This must be 0 to 360.} 1 1 1 1 0 0 1}

# A list field takes only a value of its list, so 99 changes nothing there.
test lab-4.2 {text in a number field and a bad date are faults, and a list field takes no unknown code} -body {
    labtest::open light-all-around
    set out {}
    foreach {a text} {SIGPER abc LITCHR 99 DATSTA 20261341} {
        labtest::type $a $text
        labtest::key Return
        labtest::settle
        lappend out [expr {[[paths::labfault $a] cget -text] ne ""}]
        labtest::type $a ""
        labtest::key Return
        labtest::settle
        lappend out [expr {[[paths::labfault $a] cget -text] ne ""}]
    }
    set out
} -result {1 0 0 0 1 0}

test lab-4.3 {the fault of a feature that is not on the screen shows in the line and on its button} -body {
    labtest::open beacon-lateral-port
    symbology::lab::Select f3
    labtest::type SIGPER -4
    labtest::key Return
    labtest::settle
    symbology::lab::Select f1
    update
    list [string match "Red light: Repeats every: This must be 0 or more.*" [$paths::labnote cget -text]] \
        [string match "*!" [[paths::labfeature f3] cget -text]]
} -result {1 1}

test lab-4.4 {an error of the engine goes beside the field that it names} -body {
    labtest::open light-all-around
    list [lrange [symbology::lab::Blame {feature f1: bad value "x" for SIGPER}] 0 1] \
        [symbology::lab::Blame {the disk is full}]
} -result {{f1 SIGPER} {{} {} {The disk is full}}}

# ---- undo --------------------------------------------------------------------------------

test lab-5.1 {undo and redo in an input go through each edit, and the result follows} -body {
    labtest::open light-all-around
    set start [labtest::instructions]
    labtest::type SIGPER 12
    labtest::settle
    labtest::type OBJNAM Beta
    labtest::settle
    set last [labtest::instructions]
    labtest::key z $harness::primary
    labtest::key z $harness::primary
    labtest::settle
    set out [list [expr {[labtest::instructions] eq $start}] [[paths::labinput SIGPER] get] \
        [[paths::labinput OBJNAM] get] [$paths::labundo instate disabled]]
    labtest::key Z [expr {$harness::primary | 1}]
    labtest::key Z [expr {$harness::primary | 1}]
    labtest::settle
    lappend out [expr {[labtest::instructions] eq $last}] [[paths::labinput OBJNAM] get]
} -result {1 6 {Outer Light} 1 1 Beta}

test lab-5.2 {reset goes back to the preset, and undo brings the edits back} -body {
    labtest::open light-all-around
    labtest::type SIGPER 12
    labtest::settle
    symbology::lab::Reset
    set a [labtest::value SIGPER]
    symbology::lab::Undo undo
    labtest::settle
    list $a [labtest::value SIGPER] [[paths::labinput SIGPER] get]
} -result {6 12 12}

# ---- the features at the place ---------------------------------------------------------------

test lab-6.1 {a light on a buoy: add, edit, and remove it} -body {
    labtest::open buoy-lateral-starboard-b
    set before [labtest::instructions]
    $paths::labadd set "LIGHTS  Light"
    event generate $paths::labadd <<ComboboxSelected>>
    labtest::settle
    set id [symbology::labmodel::get sel]
    set out [list [dict get [symbology::labmodel::feature $id] class] [labtest::value COLOUR] \
        [expr {[labtest::instructions] ne $before}] [symbology::labmodel::relations]]
    focus [paths::labfeature $id]
    labtest::key Delete
    labtest::settle
    lappend out [expr {[labtest::instructions] eq $before}] [winfo exists [paths::labfeature $id]]
} -result {LIGHTS 3 1 {{f1 f2}} 1 0}

test lab-6.2 {the topmark goes in the drawing of its buoy} -body {
    labtest::open buoy-lateral-starboard-b
    set before [labtest::instructions]
    symbology::labmodel::add TOPMAR
    symbology::lab::Refresh 1
    symbology::lab::Now
    labtest::settle
    expr {[labtest::instructions] ne $before}
} -result 1

test lab-6.3 {the ground changes the depth area below, and the picture} -body {
    labtest::open wreck-sounded
    set p [labtest::picture]
    symbology::state::set ground DEPDW
    labtest::settle
    set out [list [symbology::labmodel::value below DRVAL1] [expr {[labtest::picture] ne $p}]]
    symbology::state::set ground LANDA
    labtest::settle
    lappend out [dict get [symbology::labmodel::feature below] class]
    symbology::state::set ground usual
    labtest::settle
    lappend out [symbology::labmodel::token] [expr {[labtest::picture] eq $p}]
} -result {30 1 LNDARE DEPMS 1}

# A pick in the control of the ground: 0 is the usual ground.
proc labtest::ground {index} {
    $paths::labground current $index
    event generate $paths::labground <<ComboboxSelected>>
    settle
}

test lab-6.8 {a pick of the same ground puts back the depths of an edit, as one undo step} -body {
    labtest::open light-sectors
    set out {}
    # The usual ground, and then the band DEPMD, that a person set.
    foreach index {0 5} {
        labtest::ground $index
        set usual [symbology::labmodel::value below DRVAL1]
        set name [$paths::labground get]
        symbology::lab::Select below
        labtest::type DRVAL1 7
        labtest::settle
        lappend out [$paths::labground get]
        labtest::ground $index
        lappend out [expr {[labtest::value DRVAL1] eq $usual}] \
            [expr {[[paths::labinput DRVAL1] get] eq $usual}] [expr {[$paths::labground get] eq $name}]
        # Undo gives the edited depth back, and the next one the ground.
        symbology::lab::Undo undo
        labtest::settle
        lappend out [labtest::value DRVAL1] [$paths::labground get]
        symbology::lab::Undo redo
        labtest::settle
        lappend out [expr {[labtest::value DRVAL1] eq $usual}]
        # A pick with no edit writes the usual text of the control.
        labtest::ground $index
        lappend out [expr {[$paths::labground get] eq $name}]
    }
    set out
} -result {{Other depths} 1 1 1 7 {Other depths} 1 1 {Other depths} 1 1 1 7 {Other depths} 1 1}

test lab-6.9 {undo of a pick of another ground keeps the edited depths of before} -body {
    symbology::state::set ground usual
    labtest::open light-sectors
    symbology::lab::Select below
    labtest::type DRVAL1 7
    labtest::settle
    labtest::ground 6
    set out [list [labtest::value DRVAL1]]
    symbology::lab::Undo undo
    labtest::settle
    lappend out [labtest::value DRVAL1] [symbology::state::get ground] [symbology::labmodel::can redo]
    symbology::lab::Undo redo
    labtest::settle
    lappend out [labtest::value DRVAL1] [symbology::state::get ground]
    symbology::state::set ground usual
    set out
} -result {30 7 usual 1 30 DEPDW}

test lab-6.4 {an area can become a point where the class permits it} -body {
    labtest::open obstruction-foul
    set before [labtest::instructions]
    $paths::labgeometry.g_p invoke
    labtest::settle
    list [dict get [symbology::labmodel::feature f1] prim] [expr {[labtest::instructions] ne $before}]
} -result {P 1}

test lab-6.6 {the size draws the symbols larger, and the picture stays in its frame} -body {
    labtest::open buoy-safe-water
    set start $symbology::lab::size
    set p [labtest::picture]
    $paths::lablarger invoke
    labtest::settle
    set out [list [expr {[labtest::picture] ne $p}] \
        [labtest::fills]]
    for {set i 0} {$i < 9} {incr i} {$paths::labsmaller invoke}
    labtest::settle
    lappend out $start $symbology::lab::size [$paths::labsmaller instate disabled]
    # Another example has the size on a chart again.
    $paths::lablarger invoke
    labtest::open buoy-safe-water
    lappend out [expr {$symbology::lab::size == $start}]
    set out
} -result {1 1 1 1 1 1}

# The colour of the middle pixel of the picture, as "r g b".
proc labtest::middle {} {
    symbology::lab::photo get [expr {[image width symbology::lab::photo] / 2}] \
        [expr {[image height symbology::lab::photo] / 2}]
}

test lab-6.7 {a land area and an unsurveyed area show in the hole of the depth area} -body {
    labtest::open land
    set land [labtest::middle]
    symbology::state::set ground LANDA
    labtest::settle
    set ground [labtest::middle]
    symbology::state::set ground usual
    symbology::lab::open UNSARE none
    labtest::settle
    list [expr {$land eq $ground}] [expr {[labtest::middle] ne $land}]
} -result {1 1}

test lab-6.5 {the zoom and the palette change the picture, not the instructions} -body {
    labtest::open light-sectors
    set i [labtest::instructions]
    set p [labtest::picture]
    $paths::labzoom set 15
    labtest::settle
    set out [list [expr {[labtest::picture] ne $p}]]
    set p [labtest::picture]
    symbology::state::set palette night
    labtest::settle
    lappend out [expr {[labtest::picture] ne $p}] [expr {[labtest::instructions] eq $i}]
    symbology::state::set palette day
    labtest::settle
    set out
} -result {1 1 1}

# Three lights at one place: the picture has space for one text only.
test lab-6.20 {each value of the selected light changes the picture} -body {
    set same {}
    foreach id {f1 f2 f3} {
        foreach {a v} {LITCHR 2 SIGGRP (3) SIGPER 12 HEIGHT 40 VALNMR 20 SECTR1 200} {
            labtest::open light-sectors
            symbology::lab::Select $id
            labtest::settle
            set before [labtest::picture]
            symbology::lab::Change $a $v
            labtest::settle
            if {[labtest::picture] eq $before} {lappend same $id.$a}
        }
    }
    set same
} -cleanup {
    labtest::open light-sectors
} -result {}

test lab-6.21 {the selection of a light puts its text on the picture, and the result stays} -body {
    labtest::open light-sectors
    set first [labtest::picture]
    set instructions [labtest::instructions]
    symbology::lab::Select f3
    labtest::settle
    set third [labtest::picture]
    symbology::lab::Select f1
    labtest::settle
    list [expr {$third ne $first}] [expr {[labtest::picture] eq $first}] \
        [expr {[labtest::instructions] eq $instructions}]
} -result {1 1 1}

# ---- the keys ------------------------------------------------------------------------------------

test lab-7.1 {keys only: pick the class, change its colour and its light, and undo} -setup {
    harness::hold symbology::lab
    harness::pause 1001
} -body {
    labtest::open wreck-dangerous
    focus $paths::lablist
    update
    ztk::inject . text bcnl
    labtest::wait 200
    labtest::settle
    set out [list [symbology::labmodel::get class]]
    # Enter goes to the first attribute of the form.
    labtest::key Return
    lappend out [string match $paths::labrows.* [focus]]
    # Tab goes on to the chips of COLOUR, and Delete removes the first one.
    for {set i 0} {$i < 20 && ![string match *r_COLOUR.in.chips.c0 [focus]]} {incr i} {labtest::key Tab}
    lappend out [string match *r_COLOUR.in.chips.c0 [focus]]
    labtest::key Delete
    # With no chip left, the focus is in the field for a new one.
    ztk::inject . text green
    labtest::key Return
    ztk::inject . text white
    labtest::key Return
    lappend out [labtest::value COLOUR]
    # Back to the chips: the second one moves to the front.
    labtest::key Tab 1
    labtest::key Right
    labtest::key Left 1
    lappend out [labtest::value COLOUR]
    labtest::settle
    labtest::key z $harness::primary
    lappend out [labtest::value COLOUR]
    set out
} -cleanup harness::release -result {BCNLAT 1 1 4,1 1,4 4,1}

# A key in the list, and a wait that is longer than the delay of the list:
# {SELECTION FOCUS PRESET}.
proc labtest::listkey {keysym} {
    key $keysym
    wait 250
    settle
    list [$paths::lablist selection] [$paths::lablist focus] [symbology::labmodel::get preset]
}

test lab-7.7 {keys only: Up goes from a preset to its class and on, and the edits stay on the way} -body {
    labtest::open buoy-lateral-port-a
    labtest::type OBJNAM Edited
    labtest::settle
    labtest::key Escape
    set out [list [expr {[focus] eq $paths::lablist}]]
    lappend out [labtest::listkey Up] [labtest::value OBJNAM] [symbology::labmodel::can undo]
    # Left closes the class, and Right opens its rows again.
    lappend out [labtest::listkey Left] [$paths::lablist item c:BOYLAT -open]
    lappend out [labtest::listkey Right] [$paths::lablist item c:BOYLAT -open]
    lappend out [lrange [labtest::listkey Down] 0 1] [labtest::value OBJNAM] [symbology::labmodel::can undo]
    # The class above opens, and its row keeps the selection.
    labtest::listkey Up
    set above [$paths::lablist prev c:BOYLAT]
    $paths::lablist item $above -open 0
    lappend out [expr {[lrange [labtest::listkey Up] 0 1] eq [list $above $above]}] \
        [expr {"c:[symbology::labmodel::get class]" eq $above}]
    # One more Up goes on.
    lappend out [expr {[lindex [labtest::listkey Up] 0] ni [list $above c:BOYLAT p:buoy-lateral-port-a]}]
} -result {1 {c:BOYLAT c:BOYLAT buoy-lateral-port-a} Edited 1 {c:BOYLAT c:BOYLAT buoy-lateral-port-a} 0 {c:BOYLAT c:BOYLAT buoy-lateral-port-a} 1 {p:buoy-lateral-port-a p:buoy-lateral-port-a} Edited 1 1 1 1}

test lab-7.8 {Enter right after a pick goes to the form of the picked class} -setup {
    harness::hold symbology::lab
    harness::pause 1001
} -body {
    labtest::open light-all-around
    focus $paths::lablist
    update
    ztk::inject . text bcnl
    labtest::key Return
    set a [list [symbology::labmodel::get class] [string match $paths::labrows.* [focus]]]
    labtest::wait 250
    lappend a [symbology::labmodel::get class] [string match $paths::labrows.* [focus]]
} -cleanup harness::release -result {BCNLAT 1 BCNLAT 1}

# The stops of Tab from the first row, until the focus leaves the form.
test lab-7.5 {Tab goes through each row of the form, also the rows out of the view} -body {
    labtest::open beacon-lateral-port
    symbology::lab::FocusForm
    update
    set seen {}
    for {set i 0} {$i < 200 && [string match $paths::labrows.* [focus]]} {incr i} {
        if {[focus] ne $paths::labmore} {dict set seen [lindex [split [string range [focus] [string length $paths::labrows.r_] end] .] 0] 1}
        labtest::key Tab
    }
    set all [lmap a [dict get [engine::attributes BCNLAT] attributes] {dict get $a acronym}]
    set out [expr {[lsort [dict keys $seen]] eq [lsort $all]}]
    # Shift+Tab goes back to the last row.
    labtest::key Tab 1
    lappend out [string match $paths::labrows.* [focus]]
} -result {1 1}

test lab-7.2 {keys only: the arrows go from feature to feature, and the form follows} -body {
    labtest::open beacon-lateral-port
    focus [paths::labfeature f1]
    update
    labtest::key Right
    labtest::key Right
    set a [list [symbology::labmodel::get sel] [focus]]
    lappend a [winfo exists [paths::labrow LITCHR]]
} -result [list f3 [paths::labfeature f3] 1]

test lab-7.3 {Up in an empty number field starts at 0, and the wheel changes no value} -body {
    labtest::open light-all-around
    focus [paths::labinput SECTR1]
    update
    labtest::key Up
    set a [labtest::value SECTR1]
    labtest::key Up
    set b [labtest::value SECTR1]
    set w [paths::labinput SECTR1]
    ztk::inject . wheel [expr {[winfo rootx $w] - [winfo rootx .] + 5}] [expr {[winfo rooty $w] - [winfo rooty .] + 5}] 120
    update
    list $a $b [labtest::value SECTR1]
} -result {0 5 5}

test lab-7.4 {Control+Delete clears the attribute with the focus} -body {
    labtest::open light-all-around
    focus [paths::labinput SIGPER]
    update
    labtest::key Delete 4
    labtest::settle
    list [labtest::value SIGPER] [expr {[focus] eq [paths::labinput SIGPER]}]
} -result {{} 1}

test lab-7.6 {Escape goes from the form back to the list, and first closes an open list of names} -body {
    labtest::open light-all-around
    focus [paths::labinput LITCHR]
    update
    labtest::key Down
    set open [[paths::labinput LITCHR] instate pressed]
    labtest::key Escape
    set a [focus]
    labtest::key Escape
    set b [focus]
    focus $paths::labstack.b_f1
    update
    labtest::key Escape
    list $open [expr {$a eq [paths::labinput LITCHR]}] [expr {$b eq $paths::lablist}] [expr {[focus] eq $paths::lablist}]
} -result {1 1 1 1}

# ---- the links --------------------------------------------------------------------------------------

test lab-8.1 {the route has the class and the preset} -body {
    labtest::open beacon-lateral-port
    symbology::state::get route
} -result {#lab/BCNLAT?preset=beacon-lateral-port}

test lab-8.5 {a class with no preset, and the preset "none", start with no values} -body {
    symbology::lab::open BRIDGE
    set a [list [symbology::labmodel::get preset] [dict get [symbology::labmodel::feature f1] attrs] [symbology::state::get route]]
    symbology::lab::open LIGHTS none
    labtest::settle
    lappend a [dict get [symbology::labmodel::feature f1] attrs] [$paths::lablist selection] [llength $symbology::lab::faults]
} -result {none {} #lab/BRIDGE?preset=none {} n:LIGHTS 0}

test lab-8.2 {the preset is not in the route of another tab} -body {
    symbology::state::set tab symbols
    set r [symbology::state::get route]
    symbology::state::set tab lab
    string match *preset* $r
} -result 0

test lab-8.3 {a symbol with a preset has the button, and the button opens the preset} -body {
    symbology::state::set tab symbols
    symbology::state::set item ACHARE02
    for {set i 0} {$i < 200 && ([llength $symbology::lab::todo] || $symbology::lab::index eq "")} {incr i} {labtest::wait 10}
    set out {}
    # The first symbol that a preset draws, and one that no preset draws.
    set key [lindex [lsearch -all -inline -index 0 [dict keys $symbology::lab::index] symbol] 0]
    symbology::state::set item [lindex $key 1]
    update
    lappend out [winfo ismapped $paths::labopen]
    $paths::labopen invoke
    labtest::settle
    set drawn [lmap i [dict get [symbology::lab::Of [symbology::lab::result] [symbology::labmodel::get sel]] items] {dict get $i id}]
    lappend out [symbology::state::get tab] [expr {[lindex $key 1] in $drawn}]
    symbology::state::set tab symbols
    symbology::state::set item XXXXXX
    update
    lappend out [winfo ismapped $paths::labopen]
} -result {1 lab 1 0}

test lab-8.4 {an unknown class or preset in a link opens the editor with a message} -body {
    symbology::state::set tab lab
    symbology::lab::open NOSUCH
    set a [list [symbology::labmodel::get class] [symbology::state::get status]]
    symbology::lab::open LIGHTS nope
    lappend a [symbology::labmodel::get class] [symbology::state::get status]
} -result {LIGHTS {No S-57 class NOSUCH.} LIGHTS {No preset nope of the class LIGHTS.}}

# ---- the layout ---------------------------------------------------------------------------------------

test lab-9.1 {the picture and the form are side by side, and in one column when narrow} -body {
    labtest::open light-sectors
    set side [expr {[winfo rootx $paths::labrows] > [winfo rootx $paths::labwell] + 100}]
    symbology::lab::Details 0
    wm geometry . 820x800
    update
    labtest::settle
    set stack [expr {[winfo rooty $paths::labrows] > [winfo rooty $paths::labwell] + 100}]
    wm geometry . 1280x800
    update
    list $side $stack
} -result {1 1}

test lab-9.3 {on a phone the page is in place of the list, and a button goes back to the list} -body {
    wm geometry . 390x844
    labtest::open light-sectors
    set out [list [winfo ismapped $paths::labwell] [winfo ismapped $paths::labrows] [winfo ismapped $paths::lablist]]
    lappend out [expr {[winfo width $paths::labwell] > 300}] [expr {[winfo height $paths::labwell] > 150}]
    $paths::labback invoke
    update
    lappend out [winfo ismapped $paths::labwell] [winfo ismapped $paths::lablist]
    # The keys go through the list, and a tap or Enter opens the page.
    labtest::key Down
    labtest::wait 250
    labtest::settle
    lappend out [symbology::labmodel::get preset] [winfo ismapped $paths::lablist]
    $paths::lablist see e:rock-awash
    update
    lassign [$paths::lablist bbox e:rock-awash] x y w h
    set x [expr {[winfo rootx $paths::lablist] + $x + $w / 2}]
    set y [expr {[winfo rooty $paths::lablist] + $y + $h / 2}]
    ztk::inject . press 1 $x $y
    ztk::inject . release 1 $x $y
    labtest::wait 50
    labtest::settle
    lappend out [symbology::labmodel::get preset] [winfo ismapped $paths::labwell]
    # The other tabs have the list, as before.
    symbology::state::set tab symbols
    update
    lappend out [winfo ismapped $paths::browse]
    symbology::state::set tab lab
    wm geometry . 1280x800
    update
    labtest::settle
    lappend out [winfo ismapped $paths::browse] [winfo ismapped $paths::labwell]
} -result {1 1 0 1 1 0 1 light-all-around 1 rock-awash 1 1 1 1}

test lab-9.4 {each size of the picture is in the limits of the engine on a dense screen} -body {
    set out {}
    set keep $symbology::lab::size
    foreach preset {light-sectors obstruction-foul} {
        labtest::open $preset
        foreach symbology::lab::size {1 3 6} {
            lassign [symbology::lab::Sides 356 180 4] w h ratio
            lappend out [format %.1f $ratio]
            engine::labPng [symbology::labmodel::spec] -size [list $w $h] -at [symbology::labmodel::place] -ratio $ratio
        }
    }
    set symbology::lab::size $keep
    set out
} -result {2.8 8.4 12.0 2.8 4.0 4.0}

test lab-11.10 {the sentence of an edit agrees with the picture} -body {
    set out {}
    # The depths of a dredged area stand where its name would go.
    foreach {preset a v} {
        light-directional SIGPER 3
        buoy-lateral-port-b COLOUR 3
        light-all-around OBJNAM {}
        dredged OBJNAM {Main Channel}
    } {
        labtest::open $preset
        if {$preset eq "light-directional"} {lappend out [$paths::labnote cget -text]}
        set before [labtest::picture]
        symbology::lab::Change $a $v
        labtest::settle
        lappend out [expr {[labtest::picture] ne $before}] [regsub {^.*?\. } "[$paths::labnote cget -text]" {}]
    }
    set out
} -result {{"Iso W 4s10M" on the chart means: white, on and off for equal times, every 4 s, seen from 10 miles.} 1 {The text on the chart is now "Iso W 3s10M".} 1 {The symbol changed.} 1 {The text on the chart is gone.} 0 {The rules give the text "Main Channel", but the picture has no space for it.}}

test lab-9.5 {Tab goes to the first question, and Tab and Shift+Tab leave the form} -body {
    symbology::lab::More 0
    labtest::open light-sectors
    focus [paths::labfeature f1]
    update
    labtest::key Tab
    set out [list [expr {[focus] eq "[paths::labrow COLOUR].in.chips.c0"}]]
    foreach {from shift} [list $paths::labmore 0 [paths::labrow COLOUR].in.chips.c0 1] {
        focus $from
        update
        labtest::key Tab $shift
        lappend out [string match $paths::labrows.* [focus]]
    }
    symbology::lab::More 1
    set out
} -result {1 0 0}

test lab-9.6 {the splitter of the Lab has a default share of its own} -body {
    labtest::open light-sectors
    symbology::splitter::User .body.split reset
    set out [symbology::splitter::ratio .body.split]
    symbology::state::set tab symbols
    update
    symbology::splitter::User .body.split reset
    lappend out [symbology::splitter::ratio .body.split]
    symbology::state::set tab lab
    update
    set out
} -result {0.78 0.62}

test lab-8.6 {the places of "go to anything" have the classes and the presets} -body {
    join [lmap p [symbology::lab::Places "isolated danger beacon"] {lindex $p 2}]
} -result {#lab/BCNISD #lab/BCNISD?preset=beacon-isolated-danger}

test lab-9.2 {no listener and no background command failed} -body {
    set symbology::errors
} -result {}

symbology::lab::More 0
symbology::lab::Details 0
symbology::state::set tab symbols
symbology::state::set item {}
symbology::state::set status $labtest::status
update
