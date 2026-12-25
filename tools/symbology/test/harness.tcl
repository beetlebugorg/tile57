# The helpers of the test files. The host runs this file after the app
# and before the first test file.

namespace eval harness {
    # The status text of the start.
    variable status [symbology::state::get status]
    # The state bits of Primary and Alt for ztk::inject: Control and Mod1,
    # or Command and Option on macOS.
    variable primary [expr {[tk windowingsystem] eq "aqua" ? 8 : 4}]
    variable alt [expr {[tk windowingsystem] eq "aqua" ? 16 : 8}]
}

# Raises an error when the expression is false.
proc assert {expr {message ""}} {
    if {![uplevel 1 [list expr $expr]]} {
        if {$message eq ""} {set message "assertion failed: $expr"}
        error $message
    }
}

# The catalogue tabs as at the start: the first item of each tab, no
# search, and the Symbols tab. Each test file that moves the selection
# calls it at its end.
proc harness::restore {} {
    set symbology::browse::query {}
    foreach {tab kind} {colours color patterns pattern lines linestyle symbols symbol} {
        set first [dict get [lindex [engine::list $kind] 0] id]
        symbology::history::open #$tab/$first
    }
    dict unset symbology::state::picks lab
    symbology::state::set status $harness::status
    symbology::browse::focus
    update
}

# Stops the system time for the code of a NAMESPACE, until harness::release.
# A type-ahead starts a new text after a pause in [clock milliseconds], and
# the virtual clock of the timers does not move that time. With the stopped
# time, a slow or busy computer makes no pause between two letters, and a
# test makes a pause with harness::pause. The time never goes back, so a
# second hold in a file starts after the first one.
namespace eval harness {
    variable now 0
    variable held {}
}
proc harness::hold {args} {
    variable now
    variable held
    set now [expr {max($now, [::clock milliseconds])}]
    foreach ns $args {
        proc ::${ns}::clock {what args} {
            switch -- $what {
                milliseconds {return $::harness::now}
                microseconds {return [expr {$::harness::now * 1000}]}
                default {return [::clock $what {*}$args]}
            }
        }
        lappend held $ns
    }
}
proc harness::pause {ms} {
    variable now
    incr now $ms
}
proc harness::release {} {
    variable held
    foreach ns $held {rename ::${ns}::clock {}}
    set held {}
}

# The folder of the test files.
proc harness::dir {} {
    return [regsub {/[^/]*$} [info script] {}]
}
