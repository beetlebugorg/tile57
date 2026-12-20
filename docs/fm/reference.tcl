# The plugin of the reference of tile57 for Flight Manual (site.fm).
#
# The hook pages reads each file docs/reference/*.tcl and adds a page for
# each entry, and the index page reference/. The format of an entry is in
# docs/reference/README.md. The plugin reads a file as data: a file is a
# list of commands, and each command is a list of words. It runs no code
# of a file.
#
# The page of an entry is reference/SLUG/, where SLUG is the name with
# each run of other characters than letters, digits, "_", and "-" as one
# "-". The key `reference` of site.fm gives the same pages to the search.

package require ztcl::markdown

proc esc {s} { string map {& &amp; < &lt; > &gt; \" &quot;} $s }

proc slug {name} {
    string trim [regsub -all {[^A-Za-z0-9_-]+} $name -] -
}

# The commands of TEXT: a list of lists of words. A line that starts with
# "#" outside a command is a comment.
proc commands {text} {
    set out {}
    set buf ""
    foreach line [split $text \n] {
        if {$buf eq ""} {
            set t [string trim $line]
            if {$t eq "" || [string index $t 0] eq "#"} { continue }
            set buf $line
        } else {
            append buf \n $line
        }
        if {[info complete $buf\n]} {
            lappend out [string trim $buf]
            set buf ""
        }
    }
    return $out
}

# The text of a block with the common indent of its lines removed.
proc dedent {text} {
    set lines [split [string trim $text \n] \n]
    set min 1000
    foreach l $lines {
        if {[string trim $l] eq ""} { continue }
        regexp {^ *} $l sp
        set min [expr {min($min, [string length $sp])}]
    }
    if {$min == 1000} { set min 0 }
    join [lmap l $lines { string range $l $min end }] \n
}

# The alerts of GitHub, as the build of Flight Manual gives them
# (fm::build::alerts): a quote that starts with [!NOTE] or [!WARNING]
# gets the class "alert KIND" and a title.
proc alerts {body} {
    set out ""
    while {[regexp -indices {<blockquote>\n<p>\[!(NOTE|WARNING)\](?:\n|(</p>\n))} $body all kind only]} {
        lassign $all s e
        set k [string range $body {*}$kind]
        append out [string range $body 0 [expr {$s - 1}]]
        append out "<blockquote class=\"alert [string tolower $k]\">\n<p class=\"alert-title\">[string totitle $k]</p>\n"
        if {[lindex $only 0] < 0} { append out <p> }
        set body [string range $body [expr {$e + 1}] end]
    }
    return $out$body
}

proc md {text} { alerts [ztcl::markdown html [dedent $text] -ids 0] }

# The text of the summary of BODY, or of a key of BODY.
proc field {body key} {
    foreach c [commands $body] {
        if {[lindex $c 0] eq $key} { return [lindex $c 1] }
    }
    return ""
}

proc table {cols rows} {
    if {![llength $rows]} { return "" }
    set h "<div class=\"table\"><table>\n<thead><tr>"
    foreach c $cols { append h "<th scope=\"col\">[esc $c]</th>" }
    append h "</tr></thead>\n<tbody>\n"
    foreach r $rows { append h "<tr>[join [lmap c $r { string cat <td> $c </td> }] {}]</tr>\n" }
    append h "</tbody>\n</table></div>\n"
}

proc block {lang text} {
    return "<pre><code class=\"language-$lang\">[esc [dedent $text]]</code></pre>\n"
}

# The HTML of the page of one entry: NAME and the commands of its BODY.
proc entry {name body} {
    set cli [string match {tile57 *} $name]
    set syn {}
    set desc ""
    set args {}
    set opts {}
    set errs {}
    set stats {}
    set exs ""
    set returns ""
    set see {}
    foreach c [commands $body] {
        set k [lindex $c 0]
        switch -- $k {
            synopsis { lappend syn [dedent [lindex $c 1]] }
            description { set desc [md [lindex $c 1]] }
            argument { lappend args [list "<code>[esc [lindex $c 1]]</code>" [md [field [lindex $c 2] summary]]] }
            option {
                set o [lindex $c 1]
                set form [field [lindex $c 2] synopsis]
                if {$form eq ""} { set form $o }
                lappend opts [list "<code id=\"[esc $o]\">[esc $form]</code>" [md "[field [lindex $c 2] summary]\n\n[field [lindex $c 2] description]"]]
            }
            returns { set returns [md [lindex $c 1]] }
            status { lappend stats [list "<code>[esc [lindex $c 1]]</code>" [md [lindex $c 2]]] }
            error { lappend errs [list "<code>[esc [lindex $c 1]]</code>" "<code>[esc [lindex $c 2]]</code>"] }
            example {
                set out "\$ [lindex $c 1]"
                if {[string trim [lindex $c 2]] ne ""} { append out \n [dedent [lindex $c 2]] }
                append exs [block console $out]
            }
            code { append exs [block [lindex $c 1] [lindex $c 2]] }
            see { set see [lindex $c 1] }
        }
    }
    set h "<h1 id=\"top\"><code>[esc $name]</code></h1>\n"
    append h [md [field $body summary]]
    append h "<h2 id=\"synopsis\">Synopsis</h2>\n"
    append h [block [expr {$cli ? "sh" : "c"}] [join $syn \n]]
    if {$desc ne ""} { append h "<h2 id=\"description\">Description</h2>\n$desc" }
    if {[llength $args]} { append h "<h2 id=\"arguments\">Arguments</h2>\n" [table {Argument Description} $args] }
    if {[llength $opts]} { append h "<h2 id=\"options\">Options</h2>\n" [table {Option Description} $opts] }
    if {$returns ne ""} { append h "<h2 id=\"returns\">Returns</h2>\n$returns" }
    if {[llength $stats]} { append h "<h2 id=\"errors\">Errors</h2>\n" [table {Status Description} $stats] }
    if {[llength $errs]} { append h "<h2 id=\"errors\">Errors</h2>\n" [table {Command Message} $errs] }
    if {$exs ne ""} { append h "<h2 id=\"examples\">Examples</h2>\n$exs" }
    if {[llength $see]} {
        append h "<h2 id=\"see-also\">See also</h2>\n<p>"
        append h [join [lmap s $see { string cat "<a href=\"../[slug $s]/\"><code>" [esc $s] "</code></a>" }] ", "]
        append h "</p>\n"
    }
    return $h
}

# The rail group of a kind of entry.
proc railGroup {kind} {
    return [expr {$kind eq "cli" ? "CLI reference" : "C reference"}]
}

proc pages {list} {
    set groups {}
    set order {}
    foreach f [fm::files docs/reference] {
        if {![string match *.tcl $f] || [string match _* [lindex [split $f /] end]]} { continue }
        foreach c [commands [fm::read $f]] {
            if {[lindex $c 0] ne "command"} { continue }
            lassign $c - name body
            set group [field $body group]
            if {![dict exists $groups $group]} { lappend order $group }
            dict lappend groups $group [list $name [field $body summary]]
            set page reference/[slug $name]/
            set syn [string trim [regsub -all {\s+} [field $body synopsis] " "]]
            lappend list [dict create src "" page $page group [railGroup [lindex [split $group :] 0]] label $name \
                body [entry $name $body] title $name menu 0 open 1 \
                description [string trim [regsub -all {\s+} [field $body summary] " "]] \
                kind Reference usage $syn]
        }
    }
    # One page for each section, in the rail: the CLI sections first, then
    # the C sections. The index of all entries comes first.
    set h "<h1 id=\"reference\">Reference</h1>\n"
    append h "<p>This reference has one entry for each command of the <code>tile57</code> program and for each function of the C API (<code>include/tile57.h</code>). The format of an entry is in <a href=\"https://github.com/beetlebugorg/tile57/blob/main/docs/reference/README.md\">docs/reference/README.md</a>.</p>\n"
    set secs {}
    foreach kind {cli c} {
        foreach g $order {
            lassign [split $g :] k title
            if {$k ne $kind} { continue }
            set rows {}
            foreach e [dict get $groups $g] {
                lassign $e name sum
                lappend rows [list "<a href=\"../[slug $name]/\"><code>[esc $name]</code></a>" [md $sum]]
            }
            set head [list [expr {$kind eq "cli" ? "Command" : "Function"}] Description]
            set sh "<h1 id=\"[slug $g]\">[esc $title]</h1>\n"
            append sh "<p>[expr {$kind eq "cli" ? "The commands of the <code>tile57</code> program" : "The functions of the C API"}] for [esc [string tolower $title]].</p>\n"
            append sh [table $head $rows]
            lappend secs [dict create src "" page reference/[string tolower [slug $g]]/ group [railGroup $kind] label $title \
                title "$title ([expr {$kind eq "cli" ? "CLI" : "C API"}])" body $sh \
                description "[expr {$kind eq "cli" ? "The tile57 commands" : "The C functions"}] for [string tolower $title]."]
            append h "<h2 id=\"[slug $g]\"><a href=\"[string tolower [slug $g]]/\">[esc $title]</a> ([expr {$kind eq "cli" ? "CLI" : "C API"}])</h2>\n"
            append h [table $head [lmap r $rows { lreplace $r 0 0 [string map {{href="../} {href="}} [lindex $r 0]] }]]
        }
    }
    set idx [dict create src "" page reference/ group "CLI reference" label "All entries" body $h \
        description "The commands of the tile57 program and the functions of the C API."]
    # The reference goes after the guides: before the first page of the
    # group Zig API, else at the end of the menu.
    set at [lsearch -exact [lmap p $list { dict get $p group }] "Zig API"]
    set add [linsert $secs 0 $idx]
    if {$at < 0} { lappend list {*}$add } else { set list [linsert $list $at {*}$add] }
    return $list
}
