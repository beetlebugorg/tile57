# Run by cases.test.tcl in a second process with --scale 2: it prints if the
# picture and the marker have their middle on the middle of the well. The
# stand-in for the engine draws one red square at the middle of its picture.
test cases-density-1 {the second process prints the middles} -body {
    proc ::symbology::casepage::Archive {name} {return $name}
    proc ::engine::chartpicture {chart at zoom size settings} {
        lassign $size w h
        set img [image create photo -width $w -height $h]
        $img put #c9edfc -to 0 0 $w $h
        $img put #ff0000 -to [expr {$w / 2 - 4}] [expr {$h / 2 - 4}] [expr {$w / 2 + 4}] [expr {$h / 2 + 4}]
        set png [$img data -format png]
        image delete $img
        return $png
    }
    set c [dict create chart US5A archive US5A lon -76 lat 38 zoom 16 variant base source S]
    symbology::cases read [list [dict create kind symbol id BOYCAN11 cases [list $c]]] {}
    set symbology::casepage::index ok
    symbology::state::set item BOYCAN11
    .body.detail.pages select .body.detail.pages.charts
    symbology::casepage::mark 1
    update
    set w .body.detail.pages.charts.view.well.c
    set cx [expr {[winfo width $w] / 2}]
    set cy [expr {[winfo height $w] / 2}]
    set img [$w itemcget picture -image]
    lassign [$w coords picture] x y
    set picture [expr {$x + [image width $img] / 2.0 == $cx && $y + [image height $img] / 2.0 == $cy}]
    set marker [expr {[symbology::casepage::Middle $w] eq [list [expr {double($cx)}] [expr {double($cy)}]]}]
    # The red square on the screen, in device px.
    set shot [image create photo -data [ztk::snapshot $w]]
    lassign [$shot get [expr {2 * $cx}] [expr {2 * $cy}]] r g b
    puts "middle=density [$img cget -density] picture $picture marker $marker colour [expr {$r > 200 && $g < 60}]"
} -result {}
