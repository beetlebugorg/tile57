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

# The folder of the test files.
proc harness::dir {} {
    return [regsub {/[^/]*$} [info script] {}]
}
