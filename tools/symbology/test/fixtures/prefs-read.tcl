# Run by host.test.tcl in a second process: it prints the preference that
# the first process stored.
test prefs-read-1 {the second process reads the preference} -body {
    puts "probe=[app::prefs get test.probe {}]"
} -result {}
