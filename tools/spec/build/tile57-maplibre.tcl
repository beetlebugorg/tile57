# The build program of the MapLibre adapter for tile57: CELL OUTDIR. It
# writes OUTDIR/style.json and OUTDIR/chart.pmtiles with the tile57 CLI.
#
#   tclsh tools/spec/build/tile57-maplibre.tcl CELL OUTDIR
#
# The mariner settings come in SPEC_MARINER, a JSON object with the names
# of the context parameters of the S-101 Portrayal Catalogue. They become
# the mariner flags of `tile57 style`. A setting with no flag is not drawn,
# and the program names it on stderr. The sprite and the glyphs are
# placeholders: the query reads the style, not the pictures, but the style
# has the symbol and text layers only with them. TILE57 is the program
# (default zig-out/bin/tile57).

lassign $argv cell out
if {$cell eq "" || $out eq ""} { puts stderr "use: tile57-maplibre.tcl CELL OUTDIR"; exit 2 }
set tile57 [expr {[info exists env(TILE57)] && $env(TILE57) ne "" ? $env(TILE57) : "zig-out/bin/tile57"}]

# The cases read the text of the S-101 rules, as in adapter/tile57.tcl.
set flags --official-text
set mariner [expr {[info exists env(SPEC_MARINER)] ? $env(SPEC_MARINER) : ""}]
foreach {- k v} [regexp -all -inline {"(\w+)"\s*:\s*("[^"]*"|[^,\}\s]+)} $mariner] {
    set v [string trim $v {"}]
    switch -- $k {
        SafetyContour { lappend flags --safety $v }
        SafetyDepth { lappend flags --safety-depth $v }
        ShallowContour { lappend flags --shallow $v }
        DeepContour { lappend flags --deep $v }
        FourShades { lappend flags [expr {$v eq "false" ? "--two-shades" : "--four-shades"}] }
        ShallowWaterDangers { if {$v eq "true"} { lappend flags --shallow-dangers } }
        PlainBoundaries { lappend flags [expr {$v eq "false" ? "--symbolized" : "--plain"}] }
        SimplifiedSymbols { if {$v eq "true"} { lappend flags --simplified } }
        FullLightLines { if {$v eq "true"} { lappend flags --full-sectors } }
        default { puts stderr "tile57-maplibre: no flag for the setting $k" }
    }
}

file mkdir $out
exec $tile57 bake $cell -o [file join $out bake] -j 1 2>@1
set name [file rootname [file tail $cell]]
file rename -force [file join $out bake $name $name.pmtiles] [file join $out chart.pmtiles]
file delete -force [file join $out bake]
exec $tile57 style -o [file join $out style.json] \
    --sprite placeholder://sprite --glyphs {placeholder://{fontstack}/{range}.pbf} \
    --pmtiles-url pmtiles://chart.pmtiles {*}$flags 2>@1
