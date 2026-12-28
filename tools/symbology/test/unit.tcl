# The unit tests of the pure Tcl core of the symbology app.
#
#   tclsh tools/symbology/test/unit.tcl ?PATTERN?
#
# The runner sources the core files of app/ and each unit-*.tcl file in
# this folder. A test file calls "test NAME BODY". The body runs in its own
# scope and uses "check EXPR ?TEXT?" and "equal GOT WANT ?TEXT?". With a
# PATTERN, only the tests whose name matches the glob pattern run. The
# runner prints "N pass, M fail" and exits with 1 when a test fails.

namespace eval unit {
    variable here [file dirname [file normalize [info script]]]
    variable pass 0
    variable fail 0
    variable only *
    if {[llength $::argv]} {set only [lindex $::argv 0]}
    # The core files: pure Tcl, with no Tk and no engine.
    variable core {state route theme search grounds params text cases labdata labwords labmodel labeffect dbgmodel inspect places}
}

proc unit::Failure {text} {
    return -code error -errorcode {UNIT FAIL} $text
}

proc check {expr {text {}}} {
    if {![uplevel 1 [list expr $expr]]} {
        if {$text eq ""} {set text "not true: $expr"}
        unit::Failure $text
    }
}

proc equal {got want {text {}}} {
    if {$got ne $want} {
        if {$text ne ""} {append text ": "}
        unit::Failure "${text}got \"$got\", want \"$want\""
    }
}

proc test {name body} {
    if {![string match $unit::only $name]} return
    symbology::state::reset
    if {[catch {apply [list {} $body ::]} msg opts]} {
        incr unit::fail
        if {[dict get $opts -errorcode] eq {UNIT FAIL}} {
            puts "FAIL $name: $msg"
        } else {
            puts "FAIL $name: error: $msg"
            puts [dict get $opts -errorinfo]
        }
    } else {
        incr unit::pass
    }
}

foreach f $unit::core {
    source -encoding utf-8 [file join [file dirname $unit::here] app $f.tcl]
}
foreach f [lsort [glob -nocomplain -directory $unit::here unit-*.tcl]] {
    source -encoding utf-8 $f
}

puts "$unit::pass pass, $unit::fail fail"
exit [expr {$unit::fail > 0}]
