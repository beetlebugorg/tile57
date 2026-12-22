# The widget paths of the symbology app. The tests use these variables,
# never a path in their own text, so a move of a widget changes this file
# only. The host runs this file before harness.tcl.

namespace eval paths {
    # The header.
    variable header .hdr
    variable name .hdr.brand.name
    variable version .hdr.brand.version
    variable tabs .hdr.tabs
    variable modes .hdr.mode
    variable search .hdr.search
    variable palette .hdr.palette
    variable mariner .hdr.mariner
    variable help .hdr.help
    variable menu .menubar
    variable view .menubar.view

    # The body.
    variable body .body
    variable browse .body.browse
    variable browsenote .body.browse.empty.note
    variable found .body.browse.found
    variable split .body.split
    variable detail .body.detail
    variable detailid .body.detail.head.id
    variable detaildesc .body.detail.head.desc
    variable copylink .body.detail.head.copy
    variable token .body.detail.token
    variable pages .body.detail.pages
    variable detailnote .body.detail.empty.note
    variable drawer .body.detail.drawer

    # The Real charts page.
    variable cases .body.detail.pages.charts.view
    variable casewell .body.detail.pages.charts.view.well.c
    variable caseprev .body.detail.pages.charts.view.bar.step.prev
    variable casenext .body.detail.pages.charts.view.bar.step.next
    variable casecount .body.detail.pages.charts.view.bar.step.count
    variable casemark .body.detail.pages.charts.view.bar.mark

    # The message bar, and the sheets.
    variable notice .notice
    variable helpsheet .help
    variable goto .goto

    # The status bar.
    variable status .status
    variable statustext .status.text
    variable statuscall .status.call
}

# The tab of a mode tab, such as "patterns", in the tab list.
proc paths::tab {name} {
    return $paths::tabs.$name
}

# The button of a palette: day, dusk, or night.
proc paths::palette {name} {
    return $paths::palette.$name
}

# The list of a catalogue tab: symbols, lines, patterns, or colours.
proc paths::list {tab} {
    return $paths::browse.[dict get {symbols grid lines lines patterns patterns colours colours} $tab]
}

# The tile of a symbol, a pattern, or a line style.
proc paths::tile {tab id} {
    return [paths::list $tab].t_$id
}

# The page of the detail: drawing, grounds, charts, or data.
proc paths::page {name} {
    return $paths::pages.$name
}

# The Drawing and Grounds pages.
namespace eval paths {
    variable drawing .body.detail.pages.drawing.view
    variable drawingwell .body.detail.pages.drawing.view.main.well.c
    variable drawingnote .body.detail.pages.drawing.view.main.note
    variable drawingfacts .body.detail.pages.drawing.view.main.facts
    variable controls .body.detail.pages.drawing.view.controls
    variable grounds .body.detail.pages.grounds.view
    variable groundwell .body.detail.pages.grounds.view.main.well.c
    variable groundusual .body.detail.pages.grounds.view.usual
    variable groundtiles .body.detail.pages.grounds.view.tiles
}

# A control of the Drawing page: PART is slide, box, or flag.
proc paths::control {name part} {
    return $paths::controls.$name.$part
}
