# Run by panels.test.tcl in a second process: it prints the count of the
# widgets in the closed debug drawer, and in the open one.
test panels-start-1 {the drawer gets its widgets when it opens} -body {
    symbology::shell::tab symbols
    update
    set n [llength [winfo children .body.detail.drawer.empty]]
    symbology::shell::Drawer
    update
    puts "closed=$n open=[winfo exists .body.detail.drawer.instructions.tree]"
} -result {}
