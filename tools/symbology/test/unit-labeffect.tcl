# The tests of what each attribute does to the drawing: labeffect.tcl with
# a small rule in place of the engine.

namespace eval labeffect {
    variable calls 0
}

# The rule: BCNSHP 3 and 4 have symbols of their own. CATCAM has an effect
# only with simplified symbols, HEIGHT only with BCNSHP 4, and STATUS is
# read for no drawing. Nothing reads CONDTN.
proc labeffect::portray {spec mariner} {
    incr ::labeffect::calls
    set f [lindex [regexp -inline {"id":"f1".*?"attrs":\{(.*?)\}} $spec] 1]
    foreach {a s} {BCNSHP beaconShape CATCAM category HEIGHT height.value STATUS status} {
        set $a {}
        regexp "\"$a\":\"(.*?)\"" $f -> $a
    }
    if {$BCNSHP eq "9"} {error "no such shape"}
    if {[dict exists $mariner simplified_points]} {
        set reads {category status}
        set out "SIMPLE$CATCAM"
    } else {
        set reads {beaconShape status}
        set out [expr {$BCNSHP in {3 4} ? "SHAPE$BCNSHP" : "OTHER"}]
        if {$BCNSHP eq "4"} {
            lappend reads height
            if {$HEIGHT ne ""} {
                lappend reads height.value
                append out "+$HEIGHT"
            }
        }
    }
    set trace [lmap r $reads {
        set path [split $r .]
        dict create event attr path [join [lmap p [lrange $path 0 end-1] {string cat $p :1}] {;}] code [lindex $path end]
    }]
    return [dict create features [list \
        [dict create id below instructions {{ColorFill DEPMD}} trace {{event attr path {} code condition}}] \
        [dict create id f1 instructions [list [list PointInstruction $out]] trace $trace]]]
}

proc labeffect::job {attrs {mariner {}}} {
    symbology::labmodel::blank BCNCAR
    foreach {a v} $attrs {symbology::labmodel::set f1 $a $v}
    set infos {}
    foreach {a type s101 values} {
        BCNSHP enum beaconShape {1 stake 3 tower 4 lattice 5 pile 9 bad}
        CATCAM enum category {1 north 2 east}
        CONDTN enum condition {1 new 2 ruined}
        HEIGHT float height.value {}
        STATUS list status {1 permanent}
        VERDAT enum {} {1 mean}
    } {
        dict set infos $a [dict create acronym $a name $a type $type unit {} values $values \
            source [expr {$a eq "VERDAT" ? "dropped" : "catalogue"}] s101 $s101]
    }
    set simple {simplified_points 1}
    dict create model [symbology::labmodel::snapshot] id f1 infos $infos all 0 mariner $mariner \
        other [expr {$mariner eq "" ? $simple : ""}] more {} portray labeffect::portray
}

# The kind of each attribute, after all the steps.
proc labeffect::kinds {job} {
    symbology::labeffect::start $job
    while {[symbology::labeffect::step]} {}
    set out {}
    dict for {a e} [symbology::labeffect::result] {lappend out $a [dict get $e kind]}
    return [lsort -stride 2 $out]
}

test lab-effect-1 {
    # Each kind, with the paper chart symbols and with the simplified ones.
    equal [labeffect::kinds [labeffect::job {BCNSHP 3 CATCAM 1}]] \
        {BCNSHP now CATCAM symbols CONDTN none HEIGHT with STATUS read VERDAT none}
    equal [dict get [symbology::labeffect::result] HEIGHT] {kind with by BCNSHP value 4}
    equal [labeffect::kinds [labeffect::job {BCNSHP 3 CATCAM 1} {simplified_points 1}]] \
        {BCNSHP symbols CATCAM now CONDTN none HEIGHT symbols STATUS read VERDAT none}
    equal [dict get [symbology::labeffect::result] HEIGHT] {kind symbols by BCNSHP value 4}
}

test lab-effect-2 {
    # The values that draw the same as the value now. A value that the
    # engine refuses is not one of them.
    labeffect::kinds [labeffect::job {BCNSHP 5}]
    equal [dict get [symbology::labeffect::result] BCNSHP same] {1 {}}
    labeffect::kinds [labeffect::job {BCNSHP 3}]
    equal [dict get [symbology::labeffect::result] BCNSHP same] {}
}

test lab-effect-3 {
    # A step is at most one call, a cancel gives no answer, and the calls of
    # before are not made again.
    set job [labeffect::job {BCNSHP 4 STATUS 1}]
    set symbology::labeffect::memory {}
    set labeffect::calls 0
    symbology::labeffect::start $job
    equal $labeffect::calls 0
    for {set i 1} {$i <= 5} {incr i} {
        check {[symbology::labeffect::step]}
        check {$labeffect::calls <= $i}
    }
    symbology::labeffect::cancel
    equal [symbology::labeffect::step] 0
    equal [symbology::labeffect::result] {}
    labeffect::kinds $job
    set n $labeffect::calls
    labeffect::kinds $job
    equal $labeffect::calls $n
}

test lab-effect-4 {
    # The job does not change the open model or its undo steps.
    set job [labeffect::job {BCNSHP 3}]
    set before [symbology::labmodel::snapshot]
    labeffect::kinds $job
    equal [symbology::labmodel::snapshot] $before
    equal [symbology::labmodel::value f1 BCNSHP] 3
    check {[string match {*"BCNSHP":"4"*} [symbology::labmodel::variant $before f1 {BCNSHP 4}]]}
    check {![string match *BCNSHP* [symbology::labmodel::variant $before f1 {BCNSHP {}}]]}
}

test lab-effect-5 {
    equal [symbology::labeffect::path {path sectorCharacteristics:1;lightSector:2 code !colour}] \
        sectorCharacteristics.lightSector.colour
    equal [lmap k {now read symbols with none} {symbology::labeffect::rank [list kind $k]}] {0 0 1 1 2}
}
