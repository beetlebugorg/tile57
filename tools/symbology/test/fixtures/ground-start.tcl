# Run by drawing.test.tcl in a second process: it prints the ground choice
# at the start.
test ground-start-1 {the second process prints its ground choice} -body {
    puts "ground=[symbology::state::get ground]"
} -result {}
