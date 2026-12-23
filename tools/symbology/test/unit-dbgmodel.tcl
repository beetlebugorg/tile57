# The tests of app/dbgmodel.tcl. The features are small results in the form
# of tile57::portray feature, written by hand from the text of the rules.

# The result dict of one feature from its raw text. ITEMS is a list of
# {KIND ID COLOR INSTRUCTION}. TRACE is a list of events with no emit
# event: the emit event with the raw text goes to the end.
proc unit::feature {class code raw items trace {attrs {}}} {
    set instructions {}
    foreach part [split $raw ";"] {
        set i [string first : $part]
        if {$i < 0} {lappend instructions [list $part {}]; continue}
        lappend instructions [list [string range $part 0 $i-1] [string range $part $i+1 end]]
    }
    set out {}
    foreach item $items {
        lassign $item kind id color at
        set vg {}
        set prio 0
        set plane {}
        foreach pair [lrange $instructions 0 $at] {
            lassign $pair k v
            switch -- $k {
                ViewingGroup {set vg [lindex [split $v ,] 0]}
                DrawingPriority {set prio $v}
                DisplayPlane {set plane $v}
            }
        }
        lappend out [dict create kind $kind id $id color $color viewing_group $vg \
            priority $prio plane $plane instruction $at]
    }
    return [dict create id f1 class $class prim point s101 [dict create class $code attrs $attrs] \
        instructions $instructions raw $raw items $out \
        trace [concat $trace [list [dict create event emit text $raw]]]]
}

# A depth area of 5 to 10 m with the safety contour at 10 m (shallow) and
# at 5 m, from DepthArea.lua and SEABED01.lua.
set unit::shallow [unit::feature DEPARE DepthArea \
    "ViewingGroup:13030;DrawingPriority:3;DisplayPlane:UnderRadar;AlertReference:SafetyContour;ColorFill:DEPMS;ViewingGroup:90000;DrawingPriority:9;DisplayPlane:UnderRadar;AreaFillReference:DIAMOND1;ViewingGroup:13030;DrawingPriority:3;DisplayPlane:UnderRadar;AlertReference" \
    {{fill {} DEPMS 4} {pattern DIAMOND1 {} 8}} {
        {event rule name DepthArea source DepthArea.lua}
        {event attr path {} code depthRangeMinimumValue found 1 value 5}
        {event call name DEPARE03 source DEPARE03.lua line 13}
        {event attr path {} code depthRangeMaximumValue found 1 value 10}
        {event attr path {} code depthRangeMaximumValue found 1 value 10}
        {event call name SEABED01 source SEABED01.lua line 6}
        {event spatial kind assoc count 0}
        {event attr path {} code information found 0 value {}}
    }]
set unit::deep [unit::feature DEPARE DepthArea \
    "ViewingGroup:13030;DrawingPriority:3;DisplayPlane:UnderRadar;ColorFill:DEPMD" \
    {{fill {} DEPMD 3}} {{event rule name DepthArea source DepthArea.lua}}]

# One sector of a light, from LightSectored.lua.
set unit::sector [unit::feature LIGHTS LightSectored \
    "ViewingGroup:27070;DrawingPriority:24;DisplayPlane:UnderRadar;Hover:true;AugmentedRay:GeographicCRS,420.0,LocalCRS,25.0;Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHBLK;LineInstruction:_simple_;ArcByRadius:0,0,20,300.0,120.0;LineStyle:_simple_,,0.64,LITRD;LineInstruction:_simple_;ClearGeometry;LocalOffset:7.02,3.51;FontColor:CHBLK;ViewingGroup:23,27070;TextInstruction:Fl(2)R 6s&c&m&a" \
    {{line simple CHBLK 7} {line simple LITRD 10} {text {Fl(2)R 6s&c&m&a} CHBLK 15}} {
        {event rule name LightSectored source LightSectored.lua}
        {event attr path {} code sectorCharacteristics found 1 value 1}
        {event attr path sectorCharacteristics:1;lightSector:1 code colour found 1 value 3}
    } {{code sectorCharacteristics complex 1 instances {{{code lightSector complex 1 instances {{{code colour complex 0 values 3}}}}}}}}]

proc unit::column {rows key} {
    return [lmap row $rows {dict get $row $key}]
}

test dbg-rows-of-a-depth-area {
    set rows [dbg::model rows $unit::shallow]
    equal [unit::column $rows n] {5 9}
    equal [unit::column $rows label] {{Area fill} Pattern}
    equal [unit::column $rows what] {DEPMS DIAMOND1}
    equal [unit::column $rows color] {DEPMS {}}
    equal [unit::column $rows vg] {13030 90000}
    equal [unit::column $rows category] {Base Other}
    equal [unit::column $rows priority] {3 9}
    equal [unit::column $rows plane] {under under}
    equal [unit::column $rows tab] {colours patterns}
    equal [unit::column $rows item] {DEPMS DIAMOND1}
}

test dbg-each-instruction-has-one-place {
    set seen {}
    foreach row [dbg::model rows $unit::shallow] {
        lappend seen {*}[dict get $row setup] [dict get $row n]
    }
    lappend seen {*}[dbg::model rest $unit::shallow]
    equal $seen {1 2 3 4 5 6 7 8 9 10 11 12 13}
}

test dbg-rows-of-a-sector {
    set rows [dbg::model rows $unit::sector]
    equal [unit::column $rows label] {{Sector leg} {Sector arc} Text}
    equal [lindex [unit::column $rows notes] 0] {{dashed, 0.32 mm} {bearing 60°, 25 mm}}
    equal [lindex [unit::column $rows notes] 1] {{solid, 0.64 mm} {radius 20 mm, from 300° over 120°}}
    equal [lindex [unit::column $rows notes] 2] {{offset 7.02, 3.51 mm}}
    equal [lindex [unit::column $rows vg] 2] "23, 27070"
    equal [lindex [unit::column $rows category] 2] Standard
}

test dbg-text-decodes-the-escapes {
    equal [lindex [unit::column [dbg::model rows $unit::sector] what] 2] "Fl(2)R 6s:,&"
    equal [dbg::model text "a&as&sb"] "a&s;b"
}

test dbg-the-tag-of-a-name {
    equal [dbg::model untag "bn Dana Point Jetty Light 4"] {{Dana Point Jetty Light 4} bn}
    equal [dbg::model untag "by 7"] {7 by}
    equal [dbg::model untag "byway"] {byway {}}
    set f [dict create id b1 class BCNLAT prim point s101 {class LateralBeacon attrs {}} trace {} raw {} \
        instructions {{ViewingGroup 21} {TextInstruction {bn Pier 4}}} \
        items {{kind text id {bn Pier 4} color CHBLK viewing_group 21 priority 24 plane UnderRadar instruction 1}}]
    set row [lindex [dbg::model rows $f] 0]
    equal [dict get $row what] {Pier 4}
    equal [dict get $row notes] {{“bn” left out}}
}

test dbg-hidden-by-the-category {
    # The engine tests the category that shows first, so a depth area hides
    # with Base only.
    set rows [dbg::model rows $unit::shallow {shallow_pattern 1 display_base 1 display_other 0}]
    equal [unit::column $rows hidden] {{} {}}
    set rows [dbg::model rows $unit::shallow {shallow_pattern 1 display_base 0 display_other 1}]
    equal [unit::column $rows hidden] [lrepeat 2 "Hidden: the Base display is off."]
    set rows [dbg::model rows $unit::sector {display_standard 0}]
    equal [lindex [unit::column $rows hidden] 0] "Hidden: the Standard display is off."
}

test dbg-hidden-by-the-text-group {
    set rows [dbg::model rows $unit::sector {show_light_descriptions 0}]
    equal [unit::column $rows hidden] {{} {} {Hidden: the text group 23 (light descriptions) is off.}}
    # The other text switches do not hide it.
    set rows [dbg::model rows $unit::sector {text_names 0 text_other 0}]
    equal [unit::column $rows hidden] {{} {} {}}
}

test dbg-hidden-soundings-and-meta-objects {
    set f [unit::feature SOUNDG Sounding "ViewingGroup:33010;PointInstruction:SOUNDG01" {{symbol SOUNDG01 {} 1}} {}]
    equal [unit::column [dbg::model rows $f] hidden] {{Hidden: the Other display is off.}}
    equal [unit::column [dbg::model rows $f {show_soundings auto display_other 1}] hidden] {{}}
    equal [unit::column [dbg::model rows $f {show_soundings 1}] hidden] {{}}
    equal [unit::column [dbg::model rows $f {show_soundings 0 display_other 1}] hidden] {{Hidden: the soundings are off.}}
    # A native S-101 chart gives the S-101 name of the class.
    dict set f class Sounding
    equal [unit::column [dbg::model rows $f {show_soundings 1}] hidden] {{}}
    equal [unit::column [dbg::model rows $f {show_soundings 0 display_other 1}] hidden] {{Hidden: the soundings are off.}}
    dict set f class M_QUAL
    equal [unit::column [dbg::model rows $f] hidden] {{Hidden: the data quality is off.}}
    equal [unit::column [dbg::model rows $f {data_quality 1}] hidden] {{}}
    dict set f class M_COVR
    equal [unit::column [dbg::model rows $f {display_other 1}] hidden] {{Hidden: the limits of meta objects are off.}}
}

# Each row has the category of its own group. A selector (9xxxx) does not
# depend on the category.
test dbg-hidden-by-the-group-of-the-row {
    equal [unit::column [dbg::model rows $unit::shallow] hidden] {{} {Hidden: the shallow water pattern is off.}}
    equal [unit::column [dbg::model rows $unit::shallow {shallow_pattern 1}] hidden] {{} {}}
    set f [unit::feature LNDARE LandArea "ViewingGroup:12010;PointInstruction:A;ViewingGroup:32010;PointInstruction:B" \
        {{symbol A {} 1} {symbol B {} 3}} {}]
    equal [unit::column [dbg::model rows $f] hidden] {{} {Hidden: the Other display is off.}}
    set f [unit::feature M_NSYS LocalDirectionOfBuoyage "ViewingGroup:27040;PointInstruction:DIRBOYA1" {{symbol DIRBOYA1 {} 1}} {}]
    equal [unit::column [dbg::model rows $f] hidden] {{}}
}

# ISODGR01 has the category of its viewing group, as each other symbol: Base in
# safe water (14010), and Standard in unsafe water (24020). The switch of the
# dangers in unsafe water shows the second with the Standard display off too.
test dbg-hidden-isolated-danger {
    set hidden [list {f mariner} {unit::column [dbg::model rows $f $mariner] hidden} ::]
    set base "Hidden: the Base display is off."
    set standard "Hidden: the Standard display is off."
    foreach {vg shallow off want} [list \
        14010 0 display_base [list $base]  14010 1 display_base [list $base] \
        14010 0 display_standard {{}}      14010 1 display_standard {{}} \
        24020 0 display_standard [list $standard]  24020 1 display_standard {{}}] {
        set f [unit::feature OBSTRN Obstruction "ViewingGroup:$vg;PointInstruction:ISODGR01" {{symbol ISODGR01 {} 1}} {}]
        equal [apply $hidden $f [dict create show_isolated_dangers_shallow $shallow $off 0]] $want
    }
}

test dbg-a-feature-with-no-rule-says-why {
    set f [unit::feature SOUNDG {} {} {} {}]
    equal [dbg::model direct $f] 1
    equal [dbg::model norule $f] \
        "tile57 draws the soundings directly, with no rule, so there is no instruction and no trace."
    dict set f class TOPMAR
    equal [dbg::model direct $f] 0
    equal [dbg::model norule $f] "The S-101 adapter gives no class for TOPMAR, so no rule runs for it."
    equal [dbg::model norule $unit::deep] {}
}

test dbg-steps {
    set steps [dbg::model steps $unit::shallow]
    equal [lrange [unit::column $steps kind] 0 7] {rule attr call attr call spatial attr emit}
    # The second read of the same value is a count, and has no step.
    equal [lrange [unit::column $steps count] 0 7] {1 1 1 2 1 1 1 1}
    equal [lrange [unit::column $steps source] 0 4] {DepthArea.lua {} DEPARE03.lua:13 {} SEABED01.lua:6}
    # Each step is below the rule. The instructions are below their emit.
    set id [unit::column $steps id]
    set parent [unit::column $steps parent]
    equal [lindex $parent 0] {}
    equal [lsort -unique [lrange $parent 1 7]] [lindex $id 0]
    equal [lsort -unique [lrange $parent 8 end]] [lindex $id 7]
    equal [llength [lsort -unique $id]] [llength $steps]
}

test dbg-each-emitted-step-has-its-instruction {
    foreach f [list $unit::shallow $unit::deep $unit::sector] {
        set n [llength [dict get $f instructions]]
        set got {}
        foreach s [dbg::model steps $f] {
            if {[dict get $s kind] eq "instruction"} {
                lappend got [dict get $s n]
                lassign [lindex [dict get $f instructions] [dict get $s n]-1] k v
                equal [string trimright [dict get $s text] :] [string trimright $k:$v :]
            }
        }
        equal [llength $got] $n
        equal $got [lsort -integer -unique $got]
    }
}

test dbg-emitted-text-that-is-not-the-result-has-no-link {
    set f $unit::deep
    dict set f trace {{event rule name DepthArea source DepthArea.lua} {event emit text ColorFill:DEPIT}}
    equal [dict get [lindex [dbg::model steps $f] end] n] {}
}

test dbg-steps-with-an-emit-for-each-call {
    set f $unit::deep
    dict set f trace {
        {event rule name DepthArea source DepthArea.lua}
        {event emit text ViewingGroup:13030;DrawingPriority:3;DisplayPlane:UnderRadar}
        {event call name SEABED01 source SEABED01.lua line 6}
        {event attr path {} code depthRangeMinimumValue found 1 value 5}
        {event emit text ColorFill:DEPMD}
    }
    set steps [dbg::model steps $f]
    set e [dbg::model explain $f $steps 4]
    equal [dict get $e rule] DepthArea
    equal [dict get $e calls] SEABED01
    equal [dict get $e reads] {depthRangeMinimumValue 5}
    # The first instructions come out before the call and the read.
    set e [dbg::model explain $f $steps 1]
    equal [dict get $e calls] {}
    equal [dict get $e reads] {}
}

test dbg-an-unknown-event-has-no-step {
    set f $unit::deep
    dict set f trace {{event rule name DepthArea source DepthArea.lua} {event later what 1}}
    equal [unit::column [dbg::model steps $f] kind] rule
}

test dbg-a-complex-read-shows-its-count {
    set steps [dbg::model steps $unit::sector]
    equal [dict get [lindex $steps 1] value] "1 instance"
    equal [dict get [lindex $steps 2] text] "colour in sectorCharacteristics 1 > lightSector 1"
    equal [dict get [dbg::model explain $unit::sector $steps 8] reads] {colour 3}
}

test dbg-explain {
    set e [dbg::model explain $unit::shallow [dbg::model steps $unit::shallow] 5]
    equal [dict get $e rule] DepthArea
    equal [dict get $e source] DepthArea.lua
    equal [dict get $e calls] {DEPARE03 SEABED01}
    equal [dict get $e reads] {depthRangeMinimumValue 5 depthRangeMaximumValue 10}
    set none $unit::deep
    dict set none trace {}
    equal [dbg::model explain $none [dbg::model steps $none] 1] {}
}

test dbg-diff-of-the-safety-contour {
    set d [dbg::model diff [dbg::model rows $unit::shallow] [dbg::model rows $unit::deep]]
    equal [lmap m $d {lindex $m 0}] {changed removed}
    equal [lindex $d 0 1] "DEPMS → DEPMD"
    equal [dict get [lindex $d 1 2] what] DIAMOND1
    set d [dbg::model diff [dbg::model rows $unit::deep] [dbg::model rows $unit::shallow]]
    equal [lmap m $d {lindex $m 0}] {changed new}
}

test dbg-diff-of-equal-rows {
    set rows [dbg::model rows $unit::sector]
    equal [lmap m [dbg::model diff $rows $rows] {lindex $m 0}] {same same same}
    equal [dbg::model diff {} {}] {}
    equal [lmap m [dbg::model diff {} $rows] {lindex $m 0}] {new new new}
}

test dbg-diff-keeps-the-rows-around-an-insert {
    set rows [dbg::model rows $unit::sector]
    lassign $rows a b c
    equal [lmap m [dbg::model diff [list $a $c] $rows] {lindex $m 0}] {same new same}
    equal [lmap m [dbg::model diff $rows [list $b $c]] {lindex $m 0}] {removed same same}
}

test dbg-diff-of-a-hidden-row {
    set d [dbg::model diff [dbg::model rows $unit::sector] \
        [dbg::model rows $unit::sector {show_light_descriptions 0}]]
    equal [lmap m $d {lindex $m 0}] {same same changed}
    equal [lindex $d 2 1] hides
}

test dbg-times {
    set calls {}
    foreach ms {5 1 2 3 4} {lappend calls [dict create cmd "portray feature" ms $ms bytes 0 ok 1]}
    lappend calls {cmd version ms 0.5 bytes 0 ok 0}
    set t [dbg::model times $calls]
    equal [lmap g $t {dict get $g cmd}] {{portray feature} version}
    set g [lindex $t 0]
    equal [list [dict get $g n] [dict get $g p50] [dict get $g p95] [dict get $g max]] {5 3 5 5}
    equal [dict get [lindex $t 1] failed] 1
    equal [dbg::model times {}] {}
}

test dbg-settings-have-a-type {
    foreach s [dbg::model settings] {
        check {[dict get $s type] in {flag number choice text}} [dict get $s key]
    }
}
