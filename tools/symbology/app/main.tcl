# The symbology view: the first window. The header shows the version of
# tile57, the status line shows the count of each kind of item, and one
# row shows the first 16 symbols.

app::source engine.tcl

namespace eval symbology {
    variable counts {}
}

ztk::style theme modern

ttk::frame .head -padding 8
ttk::label .head.title -text "tile57 [engine::version]" -font TkHeadingFont
pack .head.title -side left
pack .head -side top -fill x

ttk::label .status -padding {8 4}
pack .status -side bottom -fill x

ttk::frame .row -padding 8
pack .row -side top -fill both -expand 1
flex container .row -wrap wrap -gap 8 -align start -aligncontent start

foreach kind {symbol linestyle pattern color} {
    dict set symbology::counts $kind [llength [engine::list $kind]]
}
.status configure -text [format "%d symbols, %d line styles, %d patterns, %d colours" \
    [dict get $symbology::counts symbol] [dict get $symbology::counts linestyle] \
    [dict get $symbology::counts pattern] [dict get $symbology::counts color]]

set n 0
foreach item [engine::list symbol] {
    if {$n == 16} break
    set id [dict get $item id]
    image create photo sym_$id -data [engine::png symbol $id {px_w 64 px_h 64}]
    ttk::label .row.t_$id -image sym_$id -text $id -compound top -padding 4
    flex .row.t_$id
    incr n
}
