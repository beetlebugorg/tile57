# The tests of app/grounds.tcl.

set ::unit::table {
    {kind symbol id BOYCAN11 ground DEPMS source cases}
    {kind symbol id LIGHTS11 ground LANDA source rules}
    {kind linestyle id ACHARE51 ground DEPVS source cases}
    {kind symbol id ODD ground NOPE source cases}
}

test ground-six {
    set l [symbology::ground list]
    equal [llength $l] 6
    set got {}
    foreach g $l {lappend got [dict get $g token] [dict get $g name]}
    equal $got {LANDA Land DEPIT Intertidal DEPVS {Very shallow water} DEPMS {Medium shallow water} DEPMD {Medium deep water} DEPDW {Deep water}}
}

test ground-name-label {
    equal [symbology::ground name DEPVS] {Very shallow water}
    equal [symbology::ground label DEPMD] {Medium deep water (DEPMD)}
    check {[catch {symbology::ground name NODTA}]}
}

test ground-default-cases {
    equal [symbology::ground default symbol BOYCAN11 $::unit::table] \
        {token DEPMS source cases text {Usual: medium shallow water, from a real chart}}
}

test ground-default-charts {
    set e {kind symbol id WRECKS01 ground DEPVS source charts counts {23 761 2505 453 48 25}}
    equal [symbology::ground default symbol WRECKS01 [list $e]] \
        {token DEPVS source charts text {Usual: very shallow water, from all NOAA charts}}
}

test ground-default-rules {
    equal [symbology::ground default symbol LIGHTS11 $::unit::table] \
        {token LANDA source rules text {Usual: land, from the rules}}
}

test ground-default-missing {
    equal [symbology::ground default symbol NOPE $::unit::table] \
        {token DEPDW source none text {Usual: deep water (no data)}}
    equal [dict get [symbology::ground default symbol X {}] token] DEPDW
}

test ground-default-kind {
    equal [dict get [symbology::ground default linestyle ACHARE51 $::unit::table] token] DEPVS
    equal [dict get [symbology::ground default lines ACHARE51 $::unit::table] token] DEPVS
    equal [dict get [symbology::ground default pattern ACHARE51 $::unit::table] source] none
}

test ground-default-bad-token {
    equal [dict get [symbology::ground default symbol ODD $::unit::table] token] DEPDW
}

test ground-next-cycle {
    set t LANDA
    set seen [list $t]
    for {set i 0} {$i < 6} {incr i} {
        set t [symbology::ground next $t]
        lappend seen $t
    }
    equal $seen {LANDA DEPIT DEPVS DEPMS DEPMD DEPDW LANDA}
}

test ground-next-back {
    set t LANDA
    set seen {}
    for {set i 0} {$i < 6} {incr i} {
        set t [symbology::ground next $t -1]
        lappend seen $t
    }
    equal $seen {DEPDW DEPMD DEPMS DEPVS DEPIT LANDA}
}

test ground-next-from-usual {
    equal [symbology::ground next usual] LANDA
    equal [symbology::ground next usual -1] DEPDW
}

test ground-real-table-shape {
    # The form of an entry of ground.json, as the JSON decoder gives it.
    set e {kind symbol id ACHARE02 ground DEPMS source cases}
    equal [dict get [symbology::ground default symbol ACHARE02 [list $e]] text] \
        {Usual: medium shallow water, from a real chart}
}
