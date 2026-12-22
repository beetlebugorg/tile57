# The symbology view. The shell (shell.tcl) makes the window: the header
# with the six mode tabs, the browse pane, the splitter, the detail pane,
# and the status bar. The other parts of the app go into its panes.
#
# The app calls the engine only through engine.tcl, and the host only
# through the app:: commands.

foreach file {state.tcl route.tcl theme.tcl search.tcl grounds.tcl params.tcl text.tcl
        cases.tcl engine.tcl splitter.tcl shell.tcl casepage.tcl} {
    app::source $file
}
unset file

symbology::shell::create

# The Real charts page of the detail.
symbology::casepage::mount .body.detail.pages.charts
