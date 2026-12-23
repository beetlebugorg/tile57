# The tests of app/state.tcl.

proc unit::record {key value} {lappend ::unit::calls [list $key $value]}

test state-keys {
    equal [dict keys [symbology::state]] {tab item preset palette ground page scheme divider focus route editor mariner case place status}
}

test state-initial {
    equal [symbology::state::get tab] symbols
    equal [symbology::state::get palette] day
    equal [symbology::state::get ground] usual
    equal [symbology::state::get divider] 62
    equal [dict get [symbology::state] case marker] 1
}

test state-set-get {
    symbology::state::set palette night
    equal [symbology::state::get palette] night
    equal [dict get [symbology::state] palette] night
}

test state-unknown-key {
    check {[catch {symbology::state::get nope}]}
    check {[catch {symbology::state::set nope 1}]}
    check {[catch {symbology::state::on nope {list}}]}
}

test state-listener-once {
    set ::unit::calls {}
    symbology::state::on palette unit::record
    symbology::state::set palette dusk
    equal $::unit::calls {{palette dusk}}
}

test state-listener-not-for-equal {
    set ::unit::calls {}
    symbology::state::on palette unit::record
    symbology::state::set palette day
    symbology::state::set palette night
    symbology::state::set palette night
    equal [llength $::unit::calls] 1
}

test state-listener-equal-dict {
    set ::unit::calls {}
    symbology::state::on case unit::record
    symbology::state::set case {zoom 0 marker 1 index 0 chart {}}
    equal [llength $::unit::calls] 0 "a dict with the same keys and values"
    symbology::state::set case {chart US5NY1CM index 0 marker 1 zoom 0}
    equal [llength $::unit::calls] 1
}

test state-listener-error {
    set ::unit::calls {}
    symbology::state::on scheme {error boom}
    symbology::state::on scheme unit::record
    symbology::state::set scheme dark
    equal [llength $::unit::calls] 1 "the second listener runs"
    equal [llength $::symbology::errors] 1
    check {[string match *boom* [lindex $::symbology::errors 0]]}
    set ::symbology::errors {}
}

test state-listener-off {
    set ::unit::calls {}
    symbology::state::on focus unit::record
    symbology::state::off focus unit::record
    symbology::state::set focus .grid
    equal $::unit::calls {}
}

test state-tab-keeps-item {
    symbology::state::set item BOYCAN11
    symbology::state::set tab lines
    equal [symbology::state::get item] {}
    symbology::state::set item ACHARE51
    symbology::state::set tab patterns
    symbology::state::set item DIAMOND1
    symbology::state::set tab symbols
    equal [symbology::state::get item] BOYCAN11
    symbology::state::set tab lines
    equal [symbology::state::get item] ACHARE51
    equal [symbology::state::item patterns] DIAMOND1
    equal [symbology::state::item colours] {}
}

test state-tab-calls-item-listener {
    set ::unit::calls {}
    symbology::state::set item BOYCAN11
    symbology::state::on item unit::record
    symbology::state::set tab lines
    symbology::state::set tab symbols
    equal $::unit::calls {{item {}} {item BOYCAN11}}
}

test state-reset {
    symbology::state::set palette night
    symbology::state::on palette {error x}
    symbology::state::reset
    equal [symbology::state::get palette] day
    symbology::state::set palette dusk
    equal $::symbology::errors {}
}
