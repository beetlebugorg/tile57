# The shell of the symbology app: the frame that holds the other parts.
#
#   symbology::shell::create          ;# makes the window; call it once
#   symbology::shell::mount PANE W ?TABS? ;# shows the widget W in a pane
#   symbology::shell::cover TEXT      ;# one line in place of the detail; "" ends it
#   symbology::shell::tab NAME        ;# selects a mode tab
#   symbology::shell::scheme CHOICE   ;# system, light, or dark; saved
#   symbology::timed CMD ARG ...      ;# runs an engine call and shows its time
#
# The window, from the top:
#
#   .hdr      the name, the version, the six mode tabs, the search, the
#             palette (Day, Dusk, Night), and the mariner and help buttons
#   .body     the browse pane, the splitter, and the detail pane
#   .status   the status text, and the last engine call on the right
#
# The paths of the parts are in test/paths.tcl. The panes are frames: a
# later part of the app makes its widget in a pane and calls mount. An
# empty pane shows one line that says what fills it.
#
# The state (state.tcl) drives the shell: a change of the tab, the item,
# or the palette changes the route (route.tcl) and the window title. The
# chrome follows light and dark only, through app::theme. The palette
# changes the engine pictures, never the chrome.

namespace eval symbology::shell {
    # Tab -> the label, the kind of its items, and the noun of one item.
    variable tabs {
        symbols {Symbols symbol symbol}
        lines {{Line styles} linestyle {line style}}
        patterns {Patterns pattern pattern}
        colours {Colours color {colour token}}
        lab {Lab {} {}}
        inspector {Inspector {} {}}
    }
    # Kind -> the count of items.
    variable counts {}
    # The palette control and the theme menu.
    variable palette day
    variable themechoice system
    # The share of the detail pane at the first start, and its limits.
    variable split 0.62
    # The Lab has a share of its own: its list is short, and its picture large.
    variable labsplit 0.78
    variable minbrowse 280
    variable mindetail 440
    # The text of the last engine call and its time.
    variable lastcall {}
    # Tab -> 1 when the debug drawer is open. The Lab has the instructions in
    # its page, so its drawer starts closed.
    variable drawer {symbols 0 lines 0 patterns 0 colours 0 lab 0 inspector 1}
    # Pane -> the widgets that the parts of the app mounted in it, each
    # with its tabs: W -> TABS. No tabs: each tab.
    variable mounted {browse {} detail {} whole {}}
    # The line that covers the detail, or "".
    variable covered {}
    # The ids of the stylesheets of the app.
    variable sheets {}
}

# Runs one engine call, such as "engine::list symbol", and keeps its name
# and time for the status bar.
proc symbology::timed {args} {
    set t0 [clock microseconds]
    set code [catch {uplevel 1 $args} result opts]
    set ms [expr {([clock microseconds] - $t0) / 1000.0}]
    set name [regsub {^(::)?engine::} [lindex $args 0] {}]
    set symbology::shell::lastcall [list "$name [lrange $args 1 end]" $ms]
    symbology::shell::ShowCall
    return -options $opts $result
}

proc symbology::shell::create {} {
    variable counts
    variable sheets

    ztk::style theme modern
    set sheets [list [Colours] [ztk::style add [app::text look.css]] \
        [ztk::style add [app::text symbology.css]]]

    foreach kind {symbol linestyle pattern color} {
        dict set counts $kind [llength [symbology::timed engine::list $kind]]
    }

    Header
    frame .rule1 -height 1 -borderwidth 0
    ztk::class .rule1 add rule
    Body
    frame .rule2 -height 1 -borderwidth 0
    ztk::class .rule2 add rule
    Status
    Menu

    pack .hdr -side top -fill x
    pack .rule1 -side top -fill x
    pack .status -side bottom -fill x
    pack .rule2 -side bottom -fill x
    pack .body -side top -fill both -expand 1

    # The first size of the window, when the host gave none (--size).
    if {[string match 1x1+* [wm geometry .]]} {wm geometry . 1280x800}
    wm minsize . 360 480
    # The page or the user sets the size of the window, never its content.
    pack propagate . 0

    Keys
    Theme
    symbology::state::on tab symbology::shell::TabChanged
    symbology::state::on palette symbology::shell::PaletteChanged
    symbology::state::on status symbology::shell::StatusChanged
    symbology::state::on page symbology::shell::PageChanged
    symbology::state::on scheme symbology::shell::SchemeChanged
    symbology::params screen [dict get [app::config] density]
    # The window gets its screen when it shows, and another one at a move.
    bind . <Configure> {+if {"%W" eq "."} {symbology::shell::Density}}
    bind . <Map> {+if {"%W" eq "."} {symbology::shell::Density}}
    symbology::browse::create
    symbology::history::create
    foreach key {tab item preset palette ground page case place} {
        symbology::state::on $key symbology::shell::Route
    }
    symbology::keys::create
    symbology::lab::create
    Start
}

# The pictures follow the density of the screen, so they are sharp.
proc symbology::shell::Density {} {
    set was [symbology::params screen]
    set now [symbology::params screen [dict get [app::config] density]]
    if {$now == $was} return
    symbology::browse::screen
    symbology::drawing::screen $was $now
    symbology::lab::DrawSoon
}

# The colour variables of theme.tcl, as one sheet: the light values on
# :root, and the dark values in the dark scheme.
proc symbology::shell::Colours {} {
    foreach scheme {light dark} {
        set rules {}
        dict for {k v} [symbology::theme colors $scheme] {
            append rules "    $k: $v;\n"
        }
        set sheet($scheme) ":root {\n$rules}\n"
    }
    return [ztk::style add "$sheet(light)@media (prefers-color-scheme: dark) {\n$sheet(dark)}\n"]
}

proc symbology::shell::Header {} {
    variable tabs
    variable counts
    variable palette

    frame .hdr -borderwidth 0
    ztk::class .hdr add hdr
    frame .hdr.brand -borderwidth 0
    ztk::class .hdr.brand add brand
    ttk::label .hdr.brand.name -text "tile57 symbology"
    ztk::class .hdr.brand.name add name
    set version [engine::version]
    set short [expr {[string match *dev* $version] ? "dev" : $version}]
    ztk::badge .hdr.brand.version -text $short
    ztk::class .hdr.brand.version add version
    ztk::tooltip .hdr.brand.version "tile57 $version"
    ztk::accessible .hdr.brand.version -name "tile57 version $version"
    pack .hdr.brand.name .hdr.brand.version -side left -padx {0 8}

    ttk::notebook .hdr.tabs -takefocus 1
    ztk::class .hdr.tabs add modes
    ztk::accessible .hdr.tabs -name "Modes"
    set labels {}
    dict for {tab spec} $tabs {
        lassign $spec label kind
        if {$kind ne ""} {append label " " [dict get $counts $kind]}
        lappend labels $label
        frame .hdr.tabs.$tab -height 0 -width 0 -borderwidth 0
        .hdr.tabs add .hdr.tabs.$tab -text $label
    }
    bind .hdr.tabs <<NotebookTabChanged>> symbology::shell::TabPicked

    # The same tabs as a list box, for a narrow window.
    ttk::combobox .hdr.mode -state readonly -values $labels -width 14 -takefocus 1
    ztk::class .hdr.mode add modes
    ztk::accessible .hdr.mode -name "Mode"
    bind .hdr.mode <<ComboboxSelected>> symbology::shell::ModePicked

    frame .hdr.space -borderwidth 0 -height 1
    ztk::class .hdr.space add space

    ttk::entry .hdr.search -placeholder "Search  /" -width 16
    ztk::class .hdr.search add search
    ztk::accessible .hdr.search -name "Search the items" \
        -description "Slash puts the focus here. Escape clears the text."
    bind .hdr.search <Key-Escape> {symbology::shell::SearchEscape; break}

    frame .hdr.palette -borderwidth 0
    ztk::class .hdr.palette add palette
    ztk::accessible .hdr.palette -name "Palette" -role radiogroup
    foreach p {day dusk night} {
        ttk::radiobutton .hdr.palette.$p -text [string totitle $p] -style Toolbutton \
            -variable symbology::shell::palette -value $p \
            -command [list symbology::state::set palette $p]
        ztk::tooltip .hdr.palette.$p "The [string totitle $p] palette of the S-52 pictures (F2)"
        bind .hdr.palette.$p <Key-Left> {symbology::shell::PaletteStep -1; break}
        bind .hdr.palette.$p <Key-Right> {symbology::shell::PaletteStep 1; break}
        pack .hdr.palette.$p -side left
    }

    ttk::button .hdr.mariner -text "Mariner" -state disabled
    ztk::tooltip .hdr.mariner "The mariner settings (F9)"
    # The panel of the settings is not there yet, so the button does not show.
    ztk::class .hdr.mariner add gone
    # The light or dark look of the app. The palette of the pictures is
    # apart from it.
    ttk::button .hdr.theme -width 5 -command symbology::shell::ToggleScheme
    ttk::button .hdr.help -text "?" -width 3 -command symbology::keys::help
    ztk::tooltip .hdr.help "The keys of the app (?)"
    ztk::accessible .hdr.help -name "Help"
}

proc symbology::shell::Body {} {
    variable split
    variable minbrowse
    variable mindetail

    frame .body -borderwidth 0
    ztk::class .body add body

    frame .body.browse -borderwidth 0
    ztk::class .body.browse add browse
    ztk::accessible .body.browse -name "The list" -role region
    Empty .body.browse.empty

    # The items of the flex row are in the order of creation.
    set saved [app::prefs get layout.split $split]
    if {![string is double -strict $saved] || $saved <= 0 || $saved >= 1} {set saved $split}
    symbology::splitter::create .body.split -container .body \
        -before .body.browse -after .body.detail \
        -min-before $minbrowse -min-after $mindetail -ratio $saved -default $split \
        -name "Resize the list and the detail" -label "the detail" \
        -command symbology::shell::SplitSaved
    symbology::state::set divider [expr {round($saved * 100)}]

    frame .body.detail -borderwidth 0
    ztk::class .body.detail add detail
    ztk::accessible .body.detail -name "The detail" -role region

    frame .body.detail.head -borderwidth 0
    ztk::class .body.detail.head add dhead
    ttk::label .body.detail.head.id -text ""
    ztk::class .body.detail.head.id add id
    ttk::label .body.detail.head.desc -text ""
    ztk::class .body.detail.head.desc add desc
    pack .body.detail.head.id .body.detail.head.desc -side top -anchor w
    pack .body.detail.head -side top -fill x -padx 16 -pady {12 8}

    ttk::notebook .body.detail.pages -takefocus 1
    ztk::class .body.detail.pages add pages
    ztk::accessible .body.detail.pages -name "The pages of the detail"
    foreach {page label} {drawing Drawing grounds Grounds charts {Real charts} places Where data Data} {
        frame .body.detail.pages.$page -borderwidth 0
        Empty .body.detail.pages.$page.empty
        .body.detail.pages add .body.detail.pages.$page -text $label
    }
    bind .body.detail.pages <<NotebookTabChanged>> symbology::shell::PagePicked

    # The note of the Lab and the Inspector, in place of the pages.
    Empty .body.detail.empty
    pack forget .body.detail.empty

    frame .body.detail.drawer -borderwidth 1 -relief solid -height 200
    pack propagate .body.detail.drawer 0
    ztk::class .body.detail.drawer add drawer
    ztk::class .body.detail.drawer add closed
    ztk::accessible .body.detail.drawer -name "The debug panels" -role region
    Empty .body.detail.drawer.empty
    .body.detail.drawer.empty.note configure \
        -text "The debug panels show the instructions, the rule trace, and the timings of the selected item."
    pack .body.detail.drawer -side bottom -fill x -padx {16 16} -pady {8 12}
}

# A frame with one calm line.
proc symbology::shell::Empty {path} {
    frame $path -borderwidth 0
    ztk::class $path add empty
    ttk::label $path.note -text "" -anchor center -justify center -wraplength 420
    ztk::class $path.note add note
    pack $path.note -expand 1 -padx 24 -pady 24
    pack $path -fill both -expand 1
}

proc symbology::shell::Status {} {
    frame .status -borderwidth 0
    ztk::class .status add status
    ttk::label .status.text -text "Starting the engine." -anchor w
    ztk::class .status.text add text
    ztk::accessible .status.text -role status
    ttk::label .status.call -text "" -anchor e -takefocus 1
    ztk::class .status.call add call
    ztk::accessible .status.call -name "The last engine call"
    foreach event {<Key-Return> <ButtonRelease-1>} {
        bind .status.call $event {symbology::shell::Drawer 1; symbology::keys::region drawer}
    }
    ShowCall
}

# The menu bar of the desktop: View > Theme. keys.tcl adds the Go and Help
# menus. A page shows no menu bar, and the theme is that of the page.
proc symbology::shell::Menu {} {
    menu .menubar -tearoff 0
    menu .menubar.view -tearoff 0
    .menubar add cascade -label View -menu .menubar.view -underline 0
    foreach {choice label} {system System light Light dark Dark} {
        .menubar.view add radiobutton -label "Theme: $label" \
            -variable symbology::shell::themechoice -value $choice \
            -command [list symbology::shell::scheme $choice]
    }
    if {![dict get [app::config] web]} {. configure -menu .menubar}
}

# The global keys: one ztk::shortcut table. No key is a bare letter or a
# digit, because those are the type-ahead of the lists.
proc symbology::shell::Keys {} {
    ztk::shortcut add search slash -label "Search" \
        -command {if {[winfo viewable .hdr.search]} {focus .hdr.search; .hdr.search selection range 0 end}}
    ztk::shortcut add tab-prev braceleft -label "Previous mode tab" \
        -command {symbology::shell::TabStep -1}
    ztk::shortcut add tab-next braceright -label "Next mode tab" \
        -command {symbology::shell::TabStep 1}
    ztk::shortcut add palette-next F2 -label "Next palette" \
        -command {symbology::shell::PaletteStep 1 0}
    ztk::shortcut add palette-prev Shift+F2 -label "Previous palette" \
        -command {symbology::shell::PaletteStep -1 0}
    ztk::shortcut add wide backslash -label "Wide detail" \
        -command symbology::shell::Wide
    ztk::shortcut add drawer F8 -label "Debug panels" \
        -command symbology::shell::Drawer
    ztk::shortcut add page-prev Primary+bracketleft -label "Previous page of the detail" \
        -command {symbology::shell::PageStep -1}
    ztk::shortcut add page-next Primary+bracketright -label "Next page of the detail" \
        -command {symbology::shell::PageStep 1}
    ztk::shortcut add back Escape -label "Go back one level" -command symbology::keys::escape
    ztk::shortcut bind .
}

# The scheme at the start: --dark wins, then the saved choice, then the
# system.
proc symbology::shell::Theme {} {
    variable themechoice
    set themechoice [app::prefs get theme.choice system]
    if {$themechoice ni {system light dark}} {set themechoice system}
    set config [app::config]
    if {[dict get $config web]} {
        # The page has the choice (web/symbology.mjs).
    } elseif {[dict exists $config dark] && [dict get $config dark]} {
        app::theme set dark
    } elseif {$themechoice ne "system"} {
        app::theme set $themechoice
    }
    bind . <<SchemeChanged>> {symbology::state::set scheme [app::theme]}
    symbology::state::set scheme [app::theme]
    ThemeButton
}

proc symbology::shell::scheme {choice} {
    variable themechoice
    if {$choice ni {system light dark}} {
        error "bad scheme \"$choice\": must be system, light, or dark"
    }
    set themechoice $choice
    app::theme set $choice
    app::prefs set theme.choice $choice
    symbology::state::set scheme [app::theme]
    return [app::theme]
}

# The first state: the route of the start, else the Symbols tab.
proc symbology::shell::Start {} {
    variable counts
    set r [symbology::route parse [app::route] [symbology::browse::ids]]
    # The listeners run for a change only, so the first tab shows here.
    TabChanged tab [symbology::state::get tab]
    symbology::history::apply $r
    symbology::browse::TabChanged tab [symbology::state::get tab]
    PaletteChanged palette [symbology::state::get palette]
    set text [format "Ready. %d symbols, %d line styles, %d patterns, %d colours." \
        [dict get $counts symbol] [dict get $counts linestyle] \
        [dict get $counts pattern] [dict get $counts color]]
    if {[dict get $r note] ne ""} {set text "[dict get $r note]. $text"}
    symbology::state::set status $text
    Route
    # The keys work from the first moment: the list has the focus.
    symbology::browse::focus
}

# ---- the listeners of the state ---------------------------------------------

proc symbology::shell::TabChanged {key tab} {
    variable tabs
    variable counts
    variable drawer
    if {[.hdr.tabs select] ne ".hdr.tabs.$tab"} {.hdr.tabs select .hdr.tabs.$tab}
    set i [lsearch -exact [dict keys $tabs] $tab]
    if {[.hdr.mode current] != $i} {.hdr.mode current $i}
    lassign [dict get $tabs $tab] label kind noun
    if {$kind ne ""} {
        set n [dict get $counts $kind]
        set nouns [expr {$kind eq "color" ? "colour tokens" : "${noun}s"}]
        Note .body.browse.empty "The list of the $n $nouns shows here."
        .body.detail.head.id configure -text "No $noun selected"
        .body.detail.head.desc configure -text "Select a $noun in the list to see it here."
        Note .body.detail.pages.drawing.empty "The drawing of the $noun shows here."
        Note .body.detail.pages.grounds.empty "The $noun shows here over each ground."
        Note .body.detail.pages.charts.empty "The $noun shows here on real NOAA charts."
        Note .body.detail.pages.places.empty "The places of the $noun on all the NOAA charts show here."
        Note .body.detail.pages.data.empty "The data of the $noun shows here."
    } else {
        if {$tab eq "lab"} {
            Note .body.browse.empty "The S-57 classes and the presets show here."
            .body.detail.head.id configure -text "Feature editor"
            .body.detail.head.desc configure -text "Edit a feature and see the S-101 rules draw it."
            Note .body.detail.empty "Select a class or a preset in the list to edit a feature."
        } else {
            Note .body.browse.empty "The charts show here."
            # inspector.tcl has the panes, and the name of the chart.
            .body.detail.head.id configure -text "Chart inspector"
            .body.detail.head.desc configure -text "Click a chart to see what is there and how the rules draw it."
        }
    }
    # The search has no list in the Inspector.
    ztk::class .hdr.search [expr {$tab eq "inspector" ? "add" : "remove"}] gone
    SplitTab $tab
    ShowPanes
    ShowDrawer
}

proc symbology::shell::Note {path text} {
    $path.note configure -text $text
}

proc symbology::shell::PaletteChanged {key value} {
    variable palette
    set palette $value
    foreach p {day dusk night} {
        .hdr.palette.$p configure -takefocus [expr {$p eq $value}]
    }
}

proc symbology::shell::StatusChanged {key text} {
    .status.text configure -text $text
}

proc symbology::shell::ToggleScheme {} {
    scheme [expr {[symbology::state::get scheme] eq "dark" ? "light" : "dark"}]
}

# The button has the name of the look that it gives.
proc symbology::shell::ThemeButton {} {
    set to [expr {[symbology::state::get scheme] eq "dark" ? "Light" : "Dark"}]
    .hdr.theme configure -text $to
    ztk::tooltip .hdr.theme "Change the app to its [string tolower $to] look. The chart palette stays."
    ztk::accessible .hdr.theme -name "Change the app to its [string tolower $to] look"
}

proc symbology::shell::SchemeChanged {key scheme} {
    ThemeButton
    event generate . <<SymbologyScheme>> -when tail
}

proc symbology::shell::ShowCall {} {
    variable lastcall
    if {![winfo exists .status.call] || $lastcall eq ""} return
    lassign $lastcall name ms
    # The call and its item. The options make the line too long.
    regsub { -[a-z].*$} $name {} name
    .status.call configure -text [format "last call: %s, %.1f ms" [string trim $name] $ms]
}

# The route of the state, in the window title and in the state.
proc symbology::shell::Route {args} {
    set text [symbology::route of [symbology::state]]
    app::route $text
    symbology::state::set route $text
}

# ---- the controls -------------------------------------------------------------

proc symbology::shell::TabPicked {} {
    set page [.hdr.tabs select]
    if {$page eq ""} return
    symbology::state::set tab [winfo name $page]
}

proc symbology::shell::ModePicked {} {
    variable tabs
    set i [.hdr.mode current]
    if {$i < 0} return
    symbology::state::set tab [lindex [dict keys $tabs] $i]
}

proc symbology::shell::tab {name} {
    variable tabs
    if {![dict exists $tabs $name]} {
        error "bad tab \"$name\": must be [join [dict keys $tabs] {, }]"
    }
    symbology::state::set tab $name
}

proc symbology::shell::TabStep {dir} {
    variable tabs
    set names [dict keys $tabs]
    set i [lsearch -exact $names [symbology::state::get tab]]
    set i [expr {($i + $dir + [llength $names]) % [llength $names]}]
    symbology::state::set tab [lindex $names $i]
}

# One step of the palette. With FOCUS, the focus follows the selected
# button (the arrow keys in the control).
proc symbology::shell::PaletteStep {dir {focus 1}} {
    set names {day dusk night}
    set i [lsearch -exact $names [symbology::state::get palette]]
    set i [expr {($i + $dir + 3) % 3}]
    set p [lindex $names $i]
    symbology::state::set palette $p
    if {$focus} {focus .hdr.palette.$p}
}

proc symbology::shell::PagePicked {} {
    set page [.body.detail.pages select]
    if {$page ne ""} {symbology::state::set page [winfo name $page]}
}

proc symbology::shell::PageChanged {key page} {
    # A link can name a page that this build does not have.
    if {".body.detail.pages.$page" ni [.body.detail.pages tabs]} {
        symbology::state::set page drawing
        return
    }
    if {[winfo name [.body.detail.pages select]] ne $page} {
        .body.detail.pages select .body.detail.pages.$page
    }
}

proc symbology::shell::PageStep {dir} {
    if {![winfo ismapped .body.detail.pages]} return
    set pages [.body.detail.pages tabs]
    set i [.body.detail.pages index current]
    set i [expr {($i + $dir + [llength $pages]) % [llength $pages]}]
    .body.detail.pages select $i
}

proc symbology::shell::SearchEscape {} {
    if {[.hdr.search get] ne ""} {
        .hdr.search delete 0 end
    } else {
        symbology::browse::focus
    }
}

proc symbology::shell::SplitSaved {ratio} {
    app::prefs set [SplitKey [symbology::state::get tab]] $ratio
    symbology::state::set divider [expr {round($ratio * 100)}]
}

proc symbology::shell::SplitKey {tab} {
    return [expr {$tab eq "lab" ? "layout.split.lab" : "layout.split"}]
}

# Gives the splitter the share of a tab.
proc symbology::shell::SplitTab {tab} {
    variable split
    variable labsplit
    set default [expr {$tab eq "lab" ? $labsplit : $split}]
    set r [app::prefs get [SplitKey $tab] $default]
    if {![string is double -strict $r] || $r <= 0 || $r >= 1} {set r $default}
    symbology::splitter::default .body.split $default
    symbology::splitter::ratio .body.split $r
    symbology::state::set divider [expr {round($r * 100)}]
}

# Wide detail: the detail fills the body. The share of the splitter stays.
proc symbology::shell::Wide {} {
    if {[symbology::splitter::wide .body.split]} {
        symbology::splitter::wide .body.split 0
    } else {
        set f [focus]
        symbology::splitter::wide .body.split 1
        if {$f eq ".body.split" || [string match .body.browse* $f]} {symbology::keys::region detail}
    }
}

# Opens or closes the debug drawer. With OPEN, 1 opens it.
proc symbology::shell::Drawer {{open ""}} {
    variable drawer
    set tab [symbology::state::get tab]
    if {$open eq ""} {set open [expr {![dict get $drawer $tab]}]}
    dict set drawer $tab $open
    ShowDrawer
    update idletasks
    symbology::keys::settle
}

proc symbology::shell::ShowDrawer {} {
    variable drawer
    if {[dict get $drawer [symbology::state::get tab]]} {
        ztk::class .body.detail.drawer remove closed
    } else {
        ztk::class .body.detail.drawer add closed
    }
}

# A pane and its widgets. A part of the app makes its widget in the pane,
# then calls mount: the calm line of the pane goes away. With TABS, a list
# of tab names, the widget shows only in those tabs. The panes:
#
#   browse   .body.browse, the list
#   detail   .body.detail.pages.drawing, the Drawing page
#   whole    .body.detail, in place of the pages of the detail
proc symbology::shell::mount {pane w {tabs {}}} {
    variable mounted
    if {![dict exists $mounted $pane]} {
        error "bad pane \"$pane\": must be [join [dict keys $mounted] {, }]"
    }
    dict set mounted $pane $w $tabs
    ShowPanes
    return $w
}

proc symbology::shell::cover {text} {
    variable covered
    if {$text eq $covered} return
    set covered $text
    ShowPanes
}

# Shows the widgets of the current tab in each pane, or the calm line of
# the pane.
proc symbology::shell::ShowPanes {} {
    variable tabs
    variable mounted
    variable covered
    set tab [symbology::state::get tab]
    foreach {pane frame} {browse .body.browse detail .body.detail.pages.drawing whole .body.detail} {
        set shown($pane) 0
        dict for {w only} [dict get $mounted $pane] {
            if {![winfo exists $w]} continue
            if {([llength $only] && $tab ni $only) || ($pane eq "whole" && $covered ne "")} {
                pack forget $w
            } else {
                Pack $w $frame [expr {$pane eq "whole" ? 16 : 0}]
                set shown($pane) 1
            }
        }
        if {$pane eq "whole"} break
        if {$shown($pane)} {pack forget $frame.empty} else {Pack $frame.empty $frame 0}
    }
    # The pages of a catalogue tab, or the calm line of the detail.
    set pages [expr {!$shown(whole) && $covered eq "" && [lindex [dict get $tabs $tab] 1] ne ""}]
    if {$covered ne ""} {Note .body.detail.empty $covered}
    if {$pages} {Pack .body.detail.pages .body.detail 16} else {pack forget .body.detail.pages}
    if {$pages || $shown(whole)} {
        pack forget .body.detail.empty
    } else {
        Pack .body.detail.empty .body.detail 16
    }
}

proc symbology::shell::Pack {w frame padx} {
    if {[winfo manager $w] eq "pack"} return
    pack $w -in $frame -side top -fill both -expand 1 -padx $padx
}
