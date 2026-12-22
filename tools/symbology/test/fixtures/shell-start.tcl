# Run by shell.test.tcl in a second process: it prints what the shell
# shows at the start, as one line "start=DICT".
test shell-start-1 {the second process prints the start of the shell} -body {
    update
    set d [dict create \
        ratio [symbology::splitter::ratio .body.split] \
        detail [expr {double([winfo width .body.detail]) / [winfo width .body]}] \
        width [winfo width .body] \
        tab [symbology::state::get tab] \
        selected [winfo name [.hdr.tabs select]] \
        route [app::route] \
        scheme [app::theme] \
        background [dict get [ztk::debug style .body] background] \
        status [symbology::state::get status] \
        errors [llength $symbology::errors]]
    puts "start=$d"
} -result {}
