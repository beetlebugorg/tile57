# Run by cases.test.tcl in a second process with --cases on a folder that
# has no index.json: it prints the state of the Real charts page.
test cases-start-1 {the second process prints the state of the page} -body {
    symbology::state::set item BOYCAN11
    .body.detail.pages select .body.detail.pages.charts
    update
    puts "state=[dict get [symbology::casepage::shown] state]"
} -result {}
