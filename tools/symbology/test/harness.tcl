# The helpers of the test files. The host runs this file after the app
# and before the first test file.

namespace eval harness {}

# Raises an error when the expression is false.
proc assert {expr {message ""}} {
    if {![uplevel 1 [list expr $expr]]} {
        if {$message eq ""} {set message "assertion failed: $expr"}
        error $message
    }
}

# The folder of the test files.
proc harness::dir {} {
    return [regsub {/[^/]*$} [info script] {}]
}
