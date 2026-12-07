# The plugin of the docs site for Flight Manual (site.fm). The pages were
# written for Docusaurus. The plugin reads its forms:
#
# - The front matter (the block between two lines "---") goes out. The
#   site file has the path and the title of each page.
# - An admonition, ":::KIND TITLE" to ":::", becomes a note of GitHub
#   ("> [!NOTE]"), with the title in bold on its first line. The kinds
#   info and danger become NOTE and CAUTION.
# - A link to a path of the site from its root, such as "/demo", becomes
#   a link relative to the page. A link to a page by its bare id, such as
#   "raster-charts", goes to the folder of that page.
# - Docusaurus made the anchor of a heading with the rule of GitHub: each
#   space is a "-", and "Metadata + extraction" is metadata--extraction.
#   The build joins the two "-" (metadata-extraction). A heading with
#   another anchor by the rule of GitHub gets an empty element with that
#   anchor before it, so the links of the pages and the old links keep
#   their place.

proc source {page text} {
    set lines [split $text \n]
    if {[lindex $lines 0] eq "---"} {
        set end [lsearch -exact -start 1 $lines ---]
        if {$end > 0} { set lines [lrange $lines [expr {$end + 1}] end] }
    }
    set out {}
    set in 0
    set fence 0
    foreach line $lines {
        if {[regexp {^\s*(```|~~~)} $line]} { set fence [expr {!$fence}] }
        if {!$fence && [regexp {^:::(\w+)\s*(.*)$} $line -> kind title]} {
            set kind [string toupper [string map {info note danger caution} [string tolower $kind]]]
            lappend out "> \[!$kind\]"
            if {[string trim $title] ne ""} { lappend out "> **[string trim $title]**" "> " }
            set in 1
            continue
        }
        if {!$fence && $in && [regexp {^:::\s*$} $line]} {
            set in 0
            continue
        }
        if {$in} {
            lappend out [expr {$line eq "" ? ">" : "> $line"}]
        } else {
            lappend out $line
        }
    }
    return [join $out \n]
}

proc link {page href} {
    set depth [regexp -all / [dict get $page page]]
    # The URL of a page of Docusaurus has no "/" at its end, so a bare id
    # is a page of the same folder as the page.
    if {[regexp {^([a-z0-9][a-z0-9_-]*)(#.*)?$} $href -> id frag]} {
        return [expr {$depth ? "../" : ""}]$id/$frag
    }
    if {![regexp {^/([^/].*)?$} $href]} { return "" }
    set up [string repeat ../ $depth]
    set path [string range $href 1 end]
    if {$path eq ""} { return [expr {$up eq "" ? "./" : $up}] }
    # A folder page of the site has a "/" at its end.
    if {![regexp {[./][^/]*$} $path]} { append path / }
    return $up$path
}

proc html {page body} {
    set out ""
    set at 0
    while {[regexp -start $at -indices {<h[1-6] id="([^"]*?)"[^>]*?>(.*?)(?:<a class="anchor"|</h[1-6]>)} $body all id text]} {
        set new [string range $body {*}$id]
        set t [regsub -all {<[^>]*>} [string range $body {*}$text] ""]
        set t [string map {&amp; & &lt; < &gt; > &quot; \" &#39; '} $t]
        set gh [string map {" " -} [regsub -all {[^[:alnum:] _-]} [string tolower [string trim $t]] ""]]
        append out [string range $body $at [expr {[lindex $all 0] - 1}]]
        if {$gh ne "" && $gh ne $new} { append out "<span id=\"$gh\"></span>" }
        append out [string range $body {*}$all]
        set at [expr {[lindex $all 1] + 1}]
    }
    append out [string range $body $at end]
    return $out
}
