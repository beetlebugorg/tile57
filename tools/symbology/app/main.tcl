# The symbology view. The shell (shell.tcl) makes the window: the header
# with the six mode tabs, the browse pane, the splitter, the detail pane,
# and the status bar. The other parts of the app go into its panes.
#
# The app calls the engine only through engine.tcl, and the host only
# through the app:: commands.

foreach file {state.tcl route.tcl theme.tcl search.tcl grounds.tcl params.tcl text.tcl
        cases.tcl engine.tcl splitter.tcl grid.tcl colours.tcl browse.tcl history.tcl
        keys.tcl labdata.tcl labwords.tcl labmodel.tcl labeffect.tcl lab.tcl shell.tcl casepage.tcl picture.tcl
        drawing.tcl groundpage.tcl inspect.tcl inspector.tcl} {
    app::source $file
}
unset file

symbology::shell::create

# The Real charts page of the detail.
symbology::casepage::mount .body.detail.pages.charts

# The Drawing and Grounds pages of the detail.
symbology::picture::Start
symbology::drawing::mount .body.detail.pages.drawing
symbology::groundpage::mount .body.detail.pages.grounds

# The debug panels go into the drawer of the detail pane.
app::source dbgmodel.tcl
app::source dbg.tcl
dbg::mount .body.detail.drawer

# The Inspector: the charts on the left, and the live chart. It shows a
# feature in the debug panels, so it comes after them.
symbology::inspector::mount
