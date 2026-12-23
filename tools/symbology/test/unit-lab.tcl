# The tests of the data and the model of the feature editor.

namespace eval lab {}

proc lab::info {acronym type {values {}} {unit {}}} {
    dict create acronym $acronym name $acronym type $type unit $unit values $values source catalogue s101 {}
}
proc lab::marks {rows} {
    lmap r $rows {lindex $r 0}
}

test lab-data-1 {
    # Each class is in one group, with a name and at least one geometry.
    set seen {}
    dict for {group rows} [symbology::labdata classes] {
        foreach row $rows {
            lassign $row class name prims
            check {[regexp {^[A-Z_]{6}$} $class]} $class
            check {[regexp {^[PLAS]+$} $prims]} "$class $prims"
            check {$name ne ""} $class
            check {$class ni $seen} "$class is there two times"
            lappend seen $class
        }
    }
    check {[llength $seen] > 130}
}

test lab-data-2 {
    # Each preset has known classes and a geometry that the class permits.
    foreach name [symbology::labdata presets] {
        set p [symbology::labdata preset $name]
        check {[dict get $p ground] in {LANDA DEPIT DEPVS DEPMS DEPMD DEPDW}} $name
        foreach f [dict get $p features] {
            lassign $f class prim attrs
            set info [symbology::labdata class $class]
            check {$info ne ""} "$name $class"
            check {[string first $prim [dict get $info prims]] >= 0} "$name $class $prim"
            check {[llength $attrs] % 2 == 0} "$name $class"
        }
        check {$name in [symbology::labdata presets [dict get $p class]]} $name
    }
    foreach class {LIGHTS BOYLAT BCNLAT WRECKS OBSTRN LNDMRK RESARE} {
        check {[llength [symbology::labdata presets $class]] >= 1} $class
    }
}

test lab-data-3 {
    foreach class {BOYLAT LIGHTS LNDMRK TOPMAR RESARE} {
        foreach c [symbology::labdata related $class] {
            check {[symbology::labdata class $c] ne ""} "$class $c"
        }
    }
}

test lab-model-1 {
    symbology::labmodel::open buoy-lateral-port-a
    equal [lmap f [symbology::labmodel::features] {dict get $f class}] {BOYLAT TOPMAR LIGHTS DEPARE}
    equal [symbology::labmodel::get sel] f1
    equal [symbology::labmodel::token] DEPMD
    equal [symbology::labmodel::relations] {{f1 f2} {f1 f3}}
    check {![symbology::labmodel::modified]}
}

test lab-model-2 {
    # An edit, the mark, undo, and redo.
    symbology::labmodel::open light-all-around
    set spec [symbology::labmodel::spec]
    equal [symbology::labmodel::set f1 COLOUR 3] 1
    equal [symbology::labmodel::set f1 COLOUR 3] 0
    check {[symbology::labmodel::changed f1 COLOUR]}
    check {![symbology::labmodel::changed f1 LITCHR]}
    symbology::labmodel::set f1 SIGPER ""
    equal [symbology::labmodel::value f1 SIGPER] ""
    symbology::labmodel::undo
    equal [symbology::labmodel::value f1 SIGPER] 6
    symbology::labmodel::undo
    equal [symbology::labmodel::spec] $spec
    check {![symbology::labmodel::can undo]}
    equal [symbology::labmodel::undo] 0
    symbology::labmodel::redo
    symbology::labmodel::redo
    equal [symbology::labmodel::value f1 COLOUR] 3
    equal [symbology::labmodel::value f1 SIGPER] ""
    equal [symbology::labmodel::redo] 0
}

test lab-model-3 {
    # The edits of one attribute that follow each other are one step.
    symbology::labmodel::open light-all-around
    symbology::labmodel::set f1 OBJNAM A
    symbology::labmodel::set f1 OBJNAM AB
    symbology::labmodel::set f1 OBJNAM ABC
    symbology::labmodel::settle
    symbology::labmodel::set f1 OBJNAM ABCD
    symbology::labmodel::undo
    equal [symbology::labmodel::value f1 OBJNAM] ABC
    symbology::labmodel::undo
    equal [symbology::labmodel::value f1 OBJNAM] {Outer Light}
}

test lab-model-4 {
    # A new feature, its relation, its removal, and reset with undo.
    symbology::labmodel::open buoy-lateral-starboard-b
    equal [symbology::labmodel::relations] {}
    set id [symbology::labmodel::add TOPMAR]
    equal [symbology::labmodel::get sel] $id
    equal [dict get [symbology::labmodel::feature $id] attrs] {TOPSHP 1 COLOUR 3}
    equal [symbology::labmodel::relations] [list [list f1 $id]]
    equal [dict get [lindex [symbology::labmodel::features] end] id] below
    equal [symbology::labmodel::remove f1] 0
    equal [symbology::labmodel::remove below] 0
    equal [symbology::labmodel::remove $id] 1
    equal [symbology::labmodel::get sel] f1
    symbology::labmodel::undo
    check {[symbology::labmodel::feature $id] ne ""}
    equal [symbology::labmodel::reset] 1
    check {![symbology::labmodel::modified]}
    symbology::labmodel::undo
    check {[symbology::labmodel::feature $id] ne ""}
}

test lab-model-5 {
    # The ground is a depth area or a land area below the features.
    symbology::labmodel::open wreck-dangerous
    equal [symbology::labmodel::token] DEPMS
    symbology::labmodel::ground LANDA
    equal [dict get [symbology::labmodel::feature below] class] LNDARE
    symbology::labmodel::ground DEPDW
    equal [symbology::labmodel::value below DRVAL1] 30
    symbology::labmodel::set below DRVAL1 28
    equal [symbology::labmodel::token] ""
    symbology::labmodel::ground usual
    equal [symbology::labmodel::token] DEPMS
}

test lab-model-8 {
    # The same ground puts back the depths of an edit, as one undo step.
    symbology::labmodel::open light-sectors
    foreach token {usual DEPMS} {
        symbology::labmodel::ground $token
        set v1 [symbology::labmodel::value below DRVAL1]
        set v2 [symbology::labmodel::value below DRVAL2]
        equal [symbology::labmodel::ground $token] 0 $token
        symbology::labmodel::set below DRVAL1 7
        equal [symbology::labmodel::token] "" $token
        equal [symbology::labmodel::ground $token] 1 $token
        equal [symbology::labmodel::value below DRVAL1] $v1 $token
        symbology::labmodel::undo
        equal [symbology::labmodel::value below DRVAL1] 7 $token
        symbology::labmodel::redo
        equal [symbology::labmodel::value below DRVAL1] $v1 $token
        # The order of the attributes makes no difference.
        symbology::labmodel::set below DRVAL1 ""
        equal [symbology::labmodel::ground $token] 1 $token
        symbology::labmodel::set below DRVAL1 ""
        symbology::labmodel::settle
        symbology::labmodel::set below DRVAL1 $v1
        equal [symbology::labmodel::ground $token] 0 $token
        equal [symbology::labmodel::value below DRVAL2] $v2 $token
    }
    # The land area has no depths.
    symbology::labmodel::ground LANDA
    equal [symbology::labmodel::ground LANDA] 0
    symbology::labmodel::set below OBJNAM Island
    equal [symbology::labmodel::ground LANDA] 1
    equal [symbology::labmodel::value below OBJNAM] ""
}

# A piece of JSON: ' is a quotation mark, and < and > are braces.
proc lab::json {text} {
    string map {' \" < \{ > \}} $text
}

test lab-model-6 {
    # The text of the description: the ground first, and escaped text.
    symbology::labmodel::blank LIGHTS
    symbology::labmodel::set f1 OBJNAM "A \"b\" \\c"
    set s [symbology::labmodel::spec]
    check {[string first [lab::json "<'description':1,'name':'TS5LAB00','scale':12000,'features':\[<'id':'below','class':'DEPARE','prim':'area'"] $s] == 0} $s
    check {[string first [lab::json "'attrs':<'OBJNAM':'A \\'b\\' \\\\c'>"] $s] > 0} $s
    check {[string first [lab::json "'prim':'point','geometry':\[\[-76.4900000,38.9000000\]\]"] $s] > 0} $s
    symbology::labmodel::open sounding
    check {[string first [lab::json "'prim':'soundings'"] [symbology::labmodel::spec]] > 0}
    symbology::labmodel::open buoy-safe-water
    set s [symbology::labmodel::spec]
    check {[string first [lab::json "'relations':\[<'master':'f1','slave':'f2'>,<'master':'f1','slave':'f3'>\]>"] $s] > 0} $s
}

test lab-model-7 {
    # An area of Group 1 makes a hole in the ground area. No other feature
    # does.
    symbology::labmodel::open land
    set s [symbology::labmodel::spec]
    set below [string range $s [string first below $s] [string first {"id":"f1"} $s]]
    equal [regexp -all {\],\[\[} $below] 1
    symbology::labmodel::prim f1 P
    set s [symbology::labmodel::spec]
    equal [regexp -all {\],\[\[} [string range $s 0 [string first {"id":"f1"} $s]]] 0
    symbology::labmodel::open restricted-no-anchor
    set s [symbology::labmodel::spec]
    equal [regexp -all {\],\[\[} [string range $s 0 [string first {"id":"f1"} $s]]] 0
}

test lab-check-1 {
    set c {1 white 3 red 4 green}
    equal [symbology::labmodel::check [lab::info COLOUR list $c] 1,3,1] ""
    equal [symbology::labmodel::check [lab::info COLOUR list $c] ""] ""
    check {[string match {COLOUR has no value "9".*} [symbology::labmodel::check [lab::info COLOUR list $c] 1,9]]}
    check {[symbology::labmodel::check [lab::info COLOUR list $c] 1,,3] ne ""}
    check {[symbology::labmodel::check [lab::info CATLIT enum $c] red] ne ""}
    equal [symbology::labmodel::check [lab::info COLOUR enum {1 a 2 b}] 5] {COLOUR has no value "5". Use 1 to 2.}
}

test lab-check-2 {
    set f [lab::info SECTR2 float {} °]
    equal [symbology::labmodel::check $f 0] ""
    equal [symbology::labmodel::check $f 359.5] ""
    equal [symbology::labmodel::check $f 361] "SECTR2 must be 0 to 360."
    foreach bad {abc 1e3 Inf NaN 0x10 {1 2} -1} {
        check {[symbology::labmodel::check $f $bad] ne ""} $bad
    }
    equal [symbology::labmodel::check [lab::info VALSOU float] -1.5] ""
    equal [symbology::labmodel::check [lab::info SIGPER float] -1] "SIGPER must be 0 or more."
    equal [symbology::labmodel::check [lab::info SCAMIN integer] 1.5] "SCAMIN must be a whole number."
}

test lab-check-3 {
    foreach good {20260531 202605 2026 --0531 --05} {
        equal [symbology::labmodel::check [lab::info PERSTA string] $good] "" $good
    }
    foreach bad {20261331 --0532 31.5.2026 26} {
        check {[symbology::labmodel::check [lab::info PERSTA string] $bad] ne ""} $bad
    }
    foreach good {(2) (2+1) ()(1) (AB)} {
        equal [symbology::labmodel::check [lab::info SIGGRP string] $good] "" $good
    }
    check {[symbology::labmodel::check [lab::info SIGGRP string] 2] ne ""}
}

test lab-check-4 {
    set c {1 white 3 red 9 amber 12 {red, dark}}
    foreach {text code} {3 3 "3 red" 3 red 3 Wh 1 "" "" amb 9 nope nope 99 99} {
        equal [symbology::labmodel::code $c $text] $code $text
    }
}

test lab-diff-1 {
    set a {{ViewingGroup 27070} {PointInstruction LIGHTS11} {TextInstruction a}}
    set b {{ViewingGroup 27070} {PointInstruction LIGHTS12} {TextInstruction a} {Dash 1}}
    equal [symbology::labmodel::diff $a $a] {{same ViewingGroup 27070 {}} {same PointInstruction LIGHTS11 {}} {same TextInstruction a {}}}
    equal [symbology::labmodel::diff $a $b] {{same ViewingGroup 27070 {}} {changed PointInstruction LIGHTS12 LIGHTS11} {same TextInstruction a {}} {new Dash 1 {}}}
    equal [lab::marks [symbology::labmodel::diff $b $a]] {same changed same removed}
    equal [lab::marks [symbology::labmodel::diff {} $a]] {new new new}
    equal [symbology::labmodel::diff {} {}] {}
}

# ---- the words ------------------------------------------------------------------

test lab-words-1 {
    # Each example is a preset with a name and a span, and each question is
    # an acronym with a label of its own.
    dict for {p about} [symbology::labwords::examples] {
        check {$p in [symbology::labdata presets]} $p
        check {[llength $about] == 2 && [string is integer -strict [lindex $about 1]]} $p
    }
    foreach class {LIGHTS BOYLAT BOYCAR BCNLAT TOPMAR WRECKS OBSTRN UWTROC LNDMRK RESARE DEPARE} {
        set asks [symbology::labwords::questions $class]
        check {[llength $asks] >= 2 && [llength $asks] <= 8} $class
        foreach a $asks {check {[symbology::labwords::label $a {}] ne ""} $a}
    }
    equal [symbology::labwords::questions CRANES] {}
    equal [symbology::labwords::label CONDTN Condition] Condition
}

test lab-words-2 {
    # The text of a value goes back to its code, and any other text stays.
    foreach {a c name want} {
        COLOUR 3 red Red LITCHR 8 Occulting {On, with short dark gaps (occulting)}
        BOYSHP 1 {conical (nun, ogival)} {Cone (nun)}
    } {
        set text [symbology::labwords::value $a $c $name]
        equal [symbology::labwords::name $a $c $name] $want
        equal [symbology::labwords::code $text] $c
        equal [symbology::labwords::code "$text (same picture)"] $c
    }
    equal [symbology::labwords::code red] red
    equal [symbology::labwords::code "a \u00b7 b"] "a \u00b7 b"
}

test lab-words-3 {
    equal [symbology::labwords::part LIGHTS Light {COLOUR 4} Green] {Green light}
    equal [symbology::labwords::part LIGHTS Light {COLOUR 1,3} {White Red}] {White and red light}
    equal [symbology::labwords::part LIGHTS Light {} {}] Light
    equal [symbology::labwords::part BOYLAT {Buoy, lateral} {} {}] Buoy
    equal [symbology::labwords::part DEPARE {Depth area} {DRVAL1 2 DRVAL2 10} {}] {Water, 2 to 10 m}
}

test lab-words-4 {
    equal [symbology::labwords::said Color Green Red text {Oc R 6s}] \
        {Color: Green is now Red. The text on the chart is now "Oc R 6s".}
    equal [symbology::labwords::said Name {} Beta same {}] {Name is now Beta. The picture stays the same.}
    equal [symbology::labwords::said Name Beta {} notext {}] {Name is empty now. The text on the chart is gone.}
    equal [symbology::labwords::said Name Beta Beta same {}] {}
}

test lab-words-5 {
    equal [symbology::labwords::light {COLOUR 1 LITCHR 2 SIGGRP (2) SIGPER 6 HEIGHT 12 VALNMR 9} White Flashing] \
        {white, short flashes, 2 at a time, every 6 s, 12 m high, seen from 9 miles}
    equal [symbology::labwords::light {LITCHR 9} {} {Interrupted quick-flashing}] {interrupted quick-flashing}
}
