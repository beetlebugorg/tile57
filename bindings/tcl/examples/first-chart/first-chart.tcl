# Draw a first chart: print the name and the scale of an ENC chart, draw it by
# day and by night, and ask what is at one point.
#
# usage: tile57-tcl first-chart.tcl CHART.000
#
# It writes day.png and night.png in the current folder. The examples for Go
# and JavaScript do the same (docs/docs/guides/bindings.md).

# The harbor of Annapolis, and a buoy south of it.
set harbor {-76.48 38.974}
set buoy {-76.4725278 38.9471111}

if {[llength $argv] != 1} {
    puts stderr "usage: tile57-tcl first-chart.tcl CHART.000"
    exit 2
}
set path [lindex $argv 0]

# Bake the source chart to an archive, and open the archive.
set chart [tile57::chart open -bytes [tile57::bake chart $path]]
try {
    # The source has the name and the scale of the chart.
    set source [lindex [tile57::enc charts $path] 0]
    puts "[dict get $source name] 1:[dict get $source scale]"

    # One picture for the day, and one for the night.
    foreach scheme {day night} {
        set png [$chart png -at $harbor -zoom 15 -size {800 600} -mariner [list scheme $scheme]]
        set f [open $scheme.png wb]
        puts -nonewline $f $png
        close $f
        puts "wrote $scheme.png"
    }

    # What is at the buoy? The attributes come as a dict.
    foreach found [$chart query -at $buoy -zoom 16] {
        if {[dict get $found class] eq "BOYLAT"} {
            puts "BOYLAT [dict get $found attrs]"
        }
    }
} finally {
    # close gives the memory of the engine back.
    $chart close
}
