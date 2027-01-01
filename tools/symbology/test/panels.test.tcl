# The checks of the debug panels (app/dbg.tcl): the instructions, the rule
# trace, the mariner settings, the timings, and the log, with a chart of a
# depth area, a lateral buoy, and a sectored light. The expected drawings
# come from the text of the rules.

namespace eval dbgtest {
    variable F $paths::drawer
    variable status [symbology::state::get status]
    variable chart {{"description":1,"name":"TS5DEBUG","scale":12000,"features":[
        {"id":"d1","class":"DEPARE","prim":"area","geometry":[[[-76.5,38.9],[-76.48,38.9],[-76.48,38.92],[-76.5,38.92],[-76.5,38.9]]],"attrs":{"DRVAL1":"5","DRVAL2":"10"}},
        {"id":"b7","class":"BOYLAT","prim":"point","geometry":[[-76.49,38.905]],"attrs":{"BOYSHP":"2","COLOUR":"4","CATLAM":"1","OBJNAM":"7"}},
        {"id":"l1","class":"LIGHTS","prim":"point","geometry":[[-76.485,38.91]],"attrs":{"COLOUR":"3","LITCHR":"2","SIGGRP":"(2)","SIGPER":"6","SECTR1":"120","SECTR2":"240"}}],"relations":[]}}
    variable soundings {{"description":1,"name":"TS5SOUND","scale":12000,"features":[
        {"id":"s1","class":"SOUNDG","prim":"soundings","geometry":[[-76.49,38.905,3.2],[-76.485,38.91,12]],"attrs":{}}],"relations":[]}}
    # An obstruction of 3 m in water of 20 to 30 m.
    variable danger {{"description":1,"name":"TS5DANGR","scale":12000,"features":[
        {"id":"d1","class":"DEPARE","prim":"area","geometry":[[[-76.5,38.9],[-76.48,38.9],[-76.48,38.92],[-76.5,38.92],[-76.5,38.9]]],"attrs":{"DRVAL1":"20","DRVAL2":"30"}},
        {"id":"o1","class":"OBSTRN","prim":"point","geometry":[[-76.49,38.91]],"attrs":{"VALSOU":"3","WATLEV":"3"}}],"relations":[]}}
}

# The panels show the charts of these tests, and not one of the Inspector.
set symbology::inspector::live 0

# Shows the soundings in the Inspector tab.
proc dbgtest::soundings {} {
    variable soundings
    symbology::shell::tab inspector
    symbology::state::set mariner {}
    dbg::clear
    dbg::show [engine::dbgPortray $soundings {} 1] -rerun [list engine::dbgPortray $soundings]
    dbg::page instructions
    update
}

# Shows the chart in the Inspector tab, with the default settings.
proc dbgtest::start {{feature b7}} {
    variable chart
    symbology::shell::tab inspector
    symbology::state::set mariner {}
    dbg::clear
    dbg::show [engine::dbgPortray $chart {} 1] -rerun [list engine::dbgPortray $chart]
    dbg::feature $feature
    dbg::page instructions
    update
}

proc dbgtest::end {} {
    variable status
    symbology::state::set mariner {}
    dbg::clear
    symbology::shell::tab symbols
    symbology::state::set item {}
    symbology::state::set status $status
    update
}

proc dbgtest::size {w h} {
    wm geometry . ${w}x$h
    update
}

# The mapped children of W that overlap a sibling or go past the box of W.
proc dbgtest::overlaps {w} {
    set bad {}
    set kids [lmap c [winfo children $w] {if {![winfo ismapped $c]} continue; set c}]
    foreach c $kids {
        set x [winfo x $c]
        set y [winfo y $c]
        set r [expr {$x + [winfo width $c]}]
        set b [expr {$y + [winfo height $c]}]
        if {$x < 0 || $y < 0 || $r > [winfo width $w] || $b > [winfo height $w]} {
            lappend bad "$c is outside $w"
        }
        foreach o $kids {
            if {[string compare $o $c] <= 0} continue
            if {$x < [winfo x $o] + [winfo width $o] && [winfo x $o] < $r
                    && $y < [winfo y $o] + [winfo height $o] && [winfo y $o] < $b} {
                lappend bad "$c overlaps $o"
            }
        }
        lappend bad {*}[overlaps $c]
    }
    return $bad
}

# The text colour of W and the fill behind it, from its first parent with a
# fill.
proc dbgtest::pair {w} {
    set fg [string range [dict get [ztk::debug style $w] color] 0 6]
    while {[set bg [dict get [ztk::debug style $w] background]] eq "" || [string range $bg 7 8] eq "00"} {
        set w [winfo parent $w]
    }
    return [list $fg [string range $bg 0 6]]
}

# One key, sent to the widget with the focus.
proc dbgtest::key {keysym {state 0}} {
    ztk::inject . key $keysym -state $state
    update
}

proc dbgtest::tree {panel} {
    variable F
    return $F.$panel.tree
}

# The rows of the instructions: the values of the columns COLS.
proc dbgtest::column {col} {
    set t [tree instructions]
    return [lmap id [$t children {}] {
        if {$id eq "rest"} continue
        expr {$col eq "#0" ? [$t item $id -text] : [$t set $id $col]}
    }]
}

# Each item of a tree, in order.
proc dbgtest::walk {t {parent {}}} {
    set out {}
    foreach id [$t children $parent] {lappend out $id {*}[walk $t $id]}
    return $out
}

# The step of the trace whose text matches PATTERN.
proc dbgtest::step {pattern} {
    set t [tree trace]
    foreach id [walk $t] {
        if {[string match $pattern [$t item $id -text]]} {return $id}
    }
    error "no step $pattern"
}

# Waits until the panel has the effect of each setting.
proc dbgtest::effects {} {
    set t [tree mariner]
    for {set i 0} {$i < 200} {incr i} {
        update
        set n 0
        foreach id [$t children {}] {
            if {[$t set $id effect] eq "" && $id ne "preferred_language"} {incr n}
        }
        if {!$n} return
        after 5
    }
    error "$n settings have no effect text"
}

dbgtest::size 1280 800

# ---- the empty panels -----------------------------------------------------------

test dbg-1.1 {with no portrayal, each panel says what fills it} -body {
    symbology::shell::tab inspector
    dbg::clear
    set out {}
    foreach p {instructions trace} {
        dbg::page $p
        update
        lappend out [llength [[dbgtest::tree $p] children {}]] \
            [expr {[[dbgtest::tree $p] cget -emptytext] ne ""}]
    }
    set out
} -cleanup dbgtest::end -result {0 1 0 1}

test dbg-1.2 {a result with no features key is an error} -body {
    dbg::show {timings {}}
} -returnCodes error -result {the result has no key "features"}

test dbg-1.3 {a bad panel name is an error} -body {
    dbg::page nope
} -returnCodes error -result {bad panel "nope": must be instructions, trace, mariner, timings, log}

# Each widget in the window makes the pictures of the grid slower.
test dbg-1.4 {the panels get their widgets when the drawer opens} -body {
    lassign [app::test::run [harness::dir]/fixtures/panels-start.tcl] code out
    regexp {closed=(\d+) open=(\d)} $out -> closed open
    list $code $closed $open
} -result {0 1 1}

test dbg-1.5 {a click on the last call in the status bar opens the timings} -body {
    symbology::shell::tab inspector
    dbg::page log
    event generate .status.call <ButtonRelease-1>
    update
    list $dbg::page [winfo ismapped $dbgtest::F.timings]
} -cleanup dbgtest::end -result {timings 1}

# ---- the instructions -------------------------------------------------------------

test dbg-2.1 {the first drawing of a green can buoy is BOYCAN11 of the group 27010} -body {
    dbgtest::start
    set t [dbgtest::tree instructions]
    set id [lindex [$t children {}] 0]
    list [$t item $id -text] [$t set $id kind] [$t set $id vg] [$t set $id category] \
        [$t set $id priority] [$t set $id plane] [expr {[$t item $id -image] ne ""}]
} -cleanup dbgtest::end -result {BOYCAN11 Symbol 27010 Standard 24 under 1}

test dbg-2.2 {a sectored light has two legs, two arcs, and its colour on the arc} -body {
    dbgtest::start l1
    set kinds [dbgtest::column kind]
    list [llength [lsearch -all -exact $kinds "Sector leg"]] \
        [llength [lsearch -all -exact $kinds "Sector arc"]] \
        [lsearch -all -inline -exact [dbgtest::column color] LITRD]
} -cleanup dbgtest::end -result {2 2 LITRD}

test dbg-2.3 {the raw text has one line for each instruction, and the same selection} -body {
    dbgtest::start
    set f $dbgtest::F.instructions
    $f.bar.raw invoke
    update
    set n [llength [dict get [dbg::Feature] instructions]]
    set out [list [winfo ismapped $f.raw] [winfo ismapped $f.tree] \
        [expr {[lindex [split [$f.raw index end-1c] .] 0] == $n}]]
    dbg::select 3
    lappend out [$f.raw tag ranges current]
    focus $f.raw
    dbgtest::key Down
    lappend out $dbg::cur [$f.raw tag ranges current]
} -cleanup {
    $dbgtest::F.instructions.bar.raw invoke
    dbgtest::end
} -result {1 0 1 {3.0 4.0} 4 {4.0 5.0}}

test dbg-2.4 {a row that the settings hide stays, with the reason} -body {
    dbgtest::start
    set before [llength [dbgtest::column n]]
    symbology::state::set mariner {display_standard 0}
    update
    list [expr {[llength [dbgtest::column n]] == $before}] \
        [string match "*Hidden: the Standard display is off*" [lindex [dbgtest::column notes] 0]] \
        [[dbgtest::tree instructions] tag has muted [lindex [[dbgtest::tree instructions] children {}] 0]]
} -cleanup dbgtest::end -result {1 1 1}

test dbg-2.5 {Return on a row goes to the item in the catalogue} -body {
    dbgtest::start
    focus [dbgtest::tree instructions]
    dbgtest::key Return
    list [symbology::state::get tab] [symbology::state::get item]
} -cleanup dbgtest::end -result {symbols BOYCAN11}

test dbg-2.6 {the copy has a head and one line for each row} -body {
    dbgtest::start
    set text [dbg::Copy]
    list [lrange [split [lindex [split $text \n] 0] \t] 0 2] \
        [expr {[llength [split $text \n]] == 1 + [llength [dbgtest::walk [dbgtest::tree instructions]]]}] \
        [expr {[clipboard get] eq $text}]
} -cleanup dbgtest::end -result {{Draws # Kind} 1 1}

# ---- the rule trace ------------------------------------------------------------------

test dbg-3.1 {the trace names the rule of the buoy and the attributes that it read} -body {
    dbgtest::start
    dbg::page trace
    update
    set t [dbgtest::tree trace]
    set top [lindex [$t children {}] 0]
    list [$t item $top -text] [$t set $top source] \
        [$t set [dbgtest::step "Reads buoyShape*"] value] \
        [$t set [dbgtest::step "Reads colour*"] value]
} -cleanup dbgtest::end -result {{Rule LateralBuoy} LateralBuoy.lua 2 4}

test dbg-3.2 {the trace of the sectored light has the colour and the limits of the sector} -body {
    dbgtest::start l1
    dbg::page trace
    update
    set t [dbgtest::tree trace]
    list [$t item [lindex [$t children {}] 0] -text] \
        [$t set [dbgtest::step "Reads colour in * > lightSector 1"] value] \
        [$t set [dbgtest::step "Reads sectorBearing in *sectorLimitOne 1"] value] \
        [$t set [dbgtest::step "Reads sectorBearing in *sectorLimitTwo 1"] value]
} -cleanup dbgtest::end -result {{Rule LightSectored} 3 120 240}

test dbg-3.3 {the line under the panels answers which rule and which attributes} -body {
    set out {}
    foreach {feature pattern} {
        b7 "*Rule LateralBuoy (LateralBuoy.lua)*colour = 4*"
        l1 "*Rule LightSectored (LightSectored.lua)*sectorBearing = 120, 240*"
    } {
        dbgtest::start $feature
        lappend out [string match $pattern [ztk::tooltip $dbgtest::F.why.text]]
    }
    set out
} -cleanup dbgtest::end -result {1 1}

test dbg-3.4 {a step of the trace selects its instruction, and back} -body {
    dbgtest::start
    dbg::page trace
    update
    set t [dbgtest::tree trace]
    set rows [dbgtest::tree instructions]
    set step [dbgtest::step "PointInstruction:BOYCAN11"]
    set n [string trimleft [$t set $step n] #]
    dbg::select 1
    update
    $t selection set [list $step]
    update
    set out [list [expr {$dbg::cur == $n}] [expr {[$rows selection] eq "r$n"}]]
    # Back: another row selects its step.
    set other [lindex [$rows children {}] end]
    if {$other eq "rest"} {set other [lindex [$rows children {}] end-1]}
    $rows selection set [list $other]
    update
    lappend out [expr {$other ne "r$n"}] \
        [expr {[$t set [lindex [$t selection] 0] n] eq "#[$rows set $other n]"}]
} -cleanup dbgtest::end -result {1 1 1 1}

test dbg-3.5 {the reads with no value show after a click} -body {
    dbgtest::start
    dbg::page trace
    update
    set t [dbgtest::tree trace]
    set before [llength [dbgtest::walk $t]]
    $dbgtest::F.trace.bar.unset invoke
    update
    set after [llength [dbgtest::walk $t]]
    $dbgtest::F.trace.bar.unset invoke
    update
    list [expr {$after > $before}] [expr {[llength [dbgtest::walk $t]] == $before}]
} -cleanup dbgtest::end -result {1 1}

test dbg-3.6 {a result with no trace says so} -body {
    dbgtest::start
    dbg::clear
    dbg::show [engine::dbgPortray $dbgtest::chart {} 0]
    dbg::page trace
    update
    [dbgtest::tree trace] cget -emptytext
} -cleanup dbgtest::end -result {This portrayal has no rule trace.}

# The class with the most features of a chart. The engine draws it with no
# rule.
test dbg-3.7 {for soundings, each panel says that tile57 draws them directly} -body {
    dbgtest::soundings
    set out [list [ztk::tooltip $dbgtest::F.why.text] [[dbgtest::tree instructions] cget -emptytext]]
    dbg::page trace
    update
    lappend out [[dbgtest::tree trace] cget -emptytext]
    list [llength [lsort -unique $out]] [lindex $out 0]
} -cleanup dbgtest::end -result {1 {tile57 draws the soundings directly, with no rule, so there is no instruction and no trace.}}

test dbg-3.8 {for soundings, the effect of a setting is not known} -body {
    dbgtest::soundings
    dbg::page mariner
    dbgtest::effects
    set t [dbgtest::tree mariner]
    set out [list [$t set safety_depth effect] [$t set display_other effect]]
    dbg::Change safety_depth 1
    lappend out [symbology::state::get status]
} -cleanup dbgtest::end -result {{not known for this portrayal} {not known for this portrayal} {tile57 draws the soundings directly, so the panels do not show their changes.}}

# ---- the mariner settings --------------------------------------------------------------

test dbg-4.1 {the safety contour changes the fill of a depth area, and its pattern goes away} -body {
    dbgtest::start d1
    set out [list [dbgtest::column #0]]
    dbg::page mariner
    update
    dbg::Change safety_contour 5
    update
    dbg::page instructions
    update
    lappend out [dbgtest::column #0] [lindex [dbgtest::column notes] 0] \
        [lindex [dbgtest::column notes] 1] \
        [$dbgtest::F.bar.tabs tab $dbgtest::F.bar.tabs.instructions -text]
} -cleanup dbgtest::end -result {{DEPVS DIAMOND1} {DEPDW DIAMOND1} {● DEPVS → DEPDW} {● removed; Hidden: the shallow water pattern is off} {Instructions (2 changed)}}

test dbg-4.7 {the status bar says what changed} -body {
    dbgtest::start d1
    dbg::Change safety_contour 5
    set out [list [symbology::state::get status]]
    dbg::feature l1
    dbg::Change show_light_descriptions 0
    lappend out [string match {The drawing changed: text Fl(2)* hides.} [symbology::state::get status]]
} -cleanup dbgtest::end -result {{The drawing changed: area fill DEPVS → DEPDW; pattern DIAMOND1 removed.} 1}

test dbg-4.2 {the same result from the page keeps the marks} -body {
    dbgtest::start d1
    dbg::Change safety_contour 5
    dbg::show [engine::dbgPortray $dbgtest::chart {safety_contour 5} 1] \
        -rerun [list engine::dbgPortray $dbgtest::chart]
    update
    lindex [dbgtest::column notes] 0
} -cleanup dbgtest::end -result {● DEPVS → DEPDW}

test dbg-4.8 {an edit that keeps the drawing takes the marks away} -body {
    dbgtest::start d1
    dbg::Change safety_contour 5
    set edit [string map {{"OBJNAM":"7"} {"OBJNAM":"8"}} $dbgtest::chart]
    dbg::show [engine::dbgPortray $edit {safety_contour 5} 1] -rerun [list engine::dbgPortray $edit]
    update
    set out [list [lindex [dbgtest::column notes] 0]]
    # The other feature of the edit has its mark.
    dbg::feature b7
    lappend out [lindex [dbgtest::column notes] 1]
} -cleanup dbgtest::end -match glob -result {{} {● 7 → 8;*}}

# With two shades, SEABED01 gives DEPVS for 5 to 10 m in place of DEPMS.
test dbg-4.3 {the panel says which settings change the drawing} -body {
    dbgtest::start d1
    dbg::page mariner
    dbgtest::effects
    set t [dbgtest::tree mariner]
    set out {}
    foreach key {safety_contour four_shade_water safety_depth simplified_points} {
        lappend out [$t set $key effect]
    }
    set out
} -cleanup dbgtest::end -result {{changes it} {changes it} {no effect} {no effect}}

test dbg-4.4 {Right and Left change the selected setting, and Return goes to its field} -body {
    dbgtest::start d1
    dbg::page mariner
    update
    set t [dbgtest::tree mariner]
    $t selection set safety_contour
    $t focus safety_contour
    focus $t
    update
    dbgtest::key Right
    set out [list [symbology::state::get mariner] [$t set safety_contour value]]
    dbgtest::key Left
    lappend out [symbology::state::get mariner]
    dbgtest::key Return
    lappend out [expr {[focus] eq "$dbgtest::F.mariner.bar.box.w"}]
} -cleanup dbgtest::end -result {{safety_contour 31} {31 m  ●} {} 1}

test dbg-4.5 {a bad number in the field keeps the setting} -body {
    dbgtest::start d1
    dbg::page mariner
    update
    set dbg::value -3
    dbg::Apply
    list [symbology::state::get mariner] $dbg::value \
        [symbology::state::get status]
} -cleanup dbgtest::end -result {{} 30 {Safety contour must be a number of metres, 0 or more.}}

test dbg-4.6 {"All defaults" empties the settings} -body {
    dbgtest::start d1
    dbg::page mariner
    dbg::Change safety_contour 5
    dbg::Change text_names 0
    update
    set out [dict size [symbology::state::get mariner]]
    $dbgtest::F.mariner.bar.all invoke
    update
    lappend out [symbology::state::get mariner] [lindex [dbg::model diff $dbg::rows \
        [dbg::model rows [dbg::Feature] [dbg::Mariner]]] 0 0]
} -cleanup dbgtest::end -result {2 {} same}

# The picture of the engine is the reference: with a hidden symbol, it is the
# picture of the ground. Both pictures show one place, as the pattern of the
# ground moves with the chart.
test dbg-4.9 {an isolated danger is hidden in the panel when the engine draws none} -body {
    set out {}
    foreach mariner {
        {safety_contour 10 safety_depth 10 show_isolated_dangers_shallow 1 display_standard 0 display_other 0}
        {safety_contour 10 safety_depth 10 show_isolated_dangers_shallow 1 display_base 0 display_other 0}
        {safety_contour 10 safety_depth 10 show_isolated_dangers_shallow 0 display_standard 0 display_other 0}
        {safety_contour 10 safety_depth 10 show_isolated_dangers_shallow 0 display_base 0 display_other 0}
    } {
        set spec $dbgtest::danger
        set at [list -spec $spec -at {-76.49 38.91} -mariner $mariner]
        set drawn [expr {[tile57::portray png {*}$at -draw o1] ne [tile57::portray png {*}$at -draw {}]}]
        set f [lindex [dict get [engine::dbgPortray $spec $mariner 0] features] 1]
        foreach row [dbg::model rows $f [dict merge [engine::dbgMariner] $mariner]] {
            if {[dict get $row item] eq "ISODGR01"} {
                lappend out [list $drawn [expr {[dict get $row hidden] eq ""}]]
            }
        }
    }
    set out
} -result {{1 1} {0 0} {1 1} {0 0}}

# ---- the timings and the log ----------------------------------------------------------------

test dbg-5.1 {the timings have the steps of the portrayal and a group for its calls} -body {
    dbgtest::start
    dbg::page timings
    update
    set t [dbgtest::tree timings]
    list [lmap id [$t children now] {$t item $id -text}] \
        [string is double -strict [$t set now ms]] \
        [expr {[llength [$t children {g portray feature}]] >= 1}]
} -cleanup dbgtest::end -result {{{Write the chart} {Read the chart} {S-57 to S-101} {Run the rules}} 1 1}

test dbg-5.2 {the log has the errors of the app and a portrayal that fails} -body {
    symbology::shell::tab inspector
    set dbg::lines {}
    set kept $symbology::errors
    lappend symbology::errors "a test error"
    set symbology::errors $kept
    dbgtest::start
    set bad [string map {BOYLAT NOSUCH} $dbgtest::chart]
    dbg::show [engine::dbgPortray $dbgtest::chart {} 1] -rerun [list engine::dbgPortray $bad]
    dbg::Change safety_contour 5
    dbg::page log
    update
    set text [$dbgtest::F.log.text get 1.0 end]
    list [string match "*a test error*" $text] [string match "*NOSUCH*" $text] \
        [regexp {(\d+) errors} [$dbgtest::F.log.bar.count cget -text] -> n] $n
} -cleanup {
    set dbg::lines {}
    dbgtest::end
} -result {1 1 1 2}

test dbg-5.3 {the calls that the Mariner panel makes for itself are not in the timings} -body {
    dbgtest::start d1
    engine::dbgStats 1
    tile57::portray png -spec $dbgtest::chart
    dbg::page mariner
    dbgtest::effects
    $dbgtest::F.mariner.tree selection set safety_contour
    update
    for {set i 0} {$i < 6} {incr i} {
        dbg::Nudge 1
        dbgtest::effects
    }
    set counts {}
    foreach c [engine::dbgStats] {dict incr counts [dict get $c cmd]}
    dbg::page timings
    update
    set t [dbgtest::tree timings]
    # One portrayal for each setting step.
    list $counts [$t item {g portray png} -text] [llength [$t children {g portray feature}]] \
        [llength [engine::dbgStats 1]] [llength [engine::dbgStats]]
} -cleanup dbgtest::end -result {{{portray png} 1 {portray feature} 6} {portray png, 1 call} 6 7 0}

test dbg-5.4 {a quiet command gives its result or its error, and the list keeps 200 calls} -body {
    engine::dbgStats 1
    for {set i 0} {$i < 150} {incr i} {engine::version}
    set out [list [expr {[engine::dbgQuiet engine::version] eq [engine::version]}]]
    lappend out [catch {engine::dbgQuiet engine::dbgPortray nope {} 0}] [llength [engine::dbgStats]]
    for {set i 0} {$i < 100} {incr i} {engine::version}
    lappend out [llength [engine::dbgStats]]
} -cleanup {engine::dbgStats 1} -result {1 1 151 200}

# ---- the drawer ------------------------------------------------------------------------------

test dbg-6.1 {each mode tab keeps its own portrayal} -body {
    dbgtest::start
    symbology::shell::tab colours
    dbg::page instructions
    update
    set out [llength [[dbgtest::tree instructions] children {}]]
    symbology::shell::Drawer
    symbology::shell::tab inspector
    update
    lappend out [expr {[llength [[dbgtest::tree instructions] children {}]] > 0}]
} -cleanup dbgtest::end -result {0 1}

test dbg-6.2 {the splitter of the drawer changes its height, and saves the share} -body {
    dbgtest::start
    set s $dbgtest::F.split
    set before [winfo height $dbgtest::F]
    focus $s
    update
    dbgtest::key Up
    set out [list [expr {[winfo height $dbgtest::F] > $before}] [app::prefs get layout.drawer]]
    dbgtest::key Return
    lappend out [expr {[winfo height $dbgtest::F] == $before}]
} -cleanup dbgtest::end -result {1 0.45 1}

test dbg-6.3 {Tab goes through the panel, and the arrows change the panel} -body {
    dbgtest::start
    focus $dbgtest::F.split
    update
    set out {}
    for {set i 0} {$i < 7} {incr i} {
        dbgtest::key Tab
        lappend out [string range [focus] [string length $dbgtest::F.] end]
    }
    focus $dbgtest::F.bar.tabs
    dbgtest::key Right
    lappend out $dbg::page
} -cleanup dbgtest::end -result {bar.tabs bar.feature instructions.bar.raw instructions.bar.open instructions.bar.trace instructions.bar.copy instructions.tree trace}

test dbg-6.4 {with the keys only: from a buoy row to its step and back} -body {
    dbgtest::start
    focus [dbgtest::tree instructions]
    set n $dbg::cur
    dbgtest::key Return 1
    set out [list $dbg::page [expr {[focus] eq [dbgtest::tree trace]}] \
        [expr {[[dbgtest::tree trace] set [[dbgtest::tree trace] focus] n] eq "#$n"}]]
    dbgtest::key Return
    lappend out $dbg::page [expr {[focus] eq [dbgtest::tree instructions]}]
} -cleanup dbgtest::end -result {trace 1 1 instructions 1}

test dbg-6.5 {no widget of the drawer overlaps another at 1280 and 1024 px} -body {
    dbgtest::start
    set out {}
    foreach size {{1280 800} {1024 768}} {
        dbgtest::size {*}$size
        foreach p {instructions trace mariner timings log} {
            dbg::page $p
            update
            lappend out {*}[dbgtest::overlaps $dbgtest::F]
        }
    }
    set out
} -cleanup {
    dbgtest::size 1280 800
    dbgtest::end
} -result {}

test dbg-6.6 {the text of the panels has a contrast of 4.5 in light and dark} -body {
    dbgtest::start
    set out {}
    foreach scheme {light dark} {
        app::theme set $scheme
        symbology::state::set scheme $scheme
        update
        foreach w [list $dbgtest::F.why.text $dbgtest::F.instructions.bar.count [dbgtest::tree instructions]] {
            if {[symbology::theme contrast {*}[dbgtest::pair $w]] < 4.5} {lappend out "$scheme $w"}
        }
        set t [dbgtest::tree instructions]
        foreach tag {muted warn} {
            set fg [$t tag configure $tag -foreground]
            if {[symbology::theme contrast $fg [lindex [dbgtest::pair $t] 1]] < 4.5} {lappend out "$scheme $tag"}
        }
    }
    set out
} -cleanup {
    app::theme set light
    symbology::state::set scheme light
    dbgtest::end
} -result {}

test dbg-6.7 {the sheet of the panels has no diagnostics} -body {
    ztk::style diagnostics $dbg::sheet
} -result {}

test dbg-6.8 {no background error} -body {
    update
    set symbology::errors
} -result {}

set symbology::inspector::live 1
