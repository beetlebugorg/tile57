# The symbology view. The shell (shell.tcl) makes the window: the header
# with the six mode tabs, the browse pane, the splitter, the detail pane,
# and the status bar. The other parts of the app go into its panes.
#
# The app calls the engine only through engine.tcl, and the host only
# through the app:: commands.

foreach file {state.tcl route.tcl theme.tcl search.tcl grounds.tcl params.tcl text.tcl
        engine.tcl splitter.tcl grid.tcl colours.tcl browse.tcl history.tcl
        keys.tcl shell.tcl} {
    app::source $file
}
unset file

symbology::shell::create

# The Drawing and Grounds pages of the detail.
symbology::picture::Start
symbology::drawing::mount .body.detail.pages.drawing
symbology::groundpage::mount .body.detail.pages.grounds
