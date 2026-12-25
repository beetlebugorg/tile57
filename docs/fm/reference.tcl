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
    set kind [kindOf $body]
    set cli [expr {$kind eq "cli"}]
    set syn {}
    set desc ""
    set args {}
    set opts {}
    set errs {}
    set stats {}
    set exs ""
    set fails ""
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
            example - error {
                if {$kind eq "tcl"} {
                    # An error is a script and its message, and an example is a
                    # script and what it prints.
                    if {$k eq "error"} {
                        append fails [block tcl [lindex $c 1]] [block console [lindex $c 2]]
                    } else {
                        append exs [block tcl [lindex $c 1]]
                        if {[string trim [lindex $c 2]] ne ""} { append exs "<p>It prints:</p>\n" [block console [lindex $c 2]] }
                    }
                    continue
                }
                if {$k eq "error"} {
                    lappend errs [list "<code>[esc [lindex $c 1]]</code>" "<code>[esc [lindex $c 2]]</code>"]
                    continue
                }
                set out "\$ [lindex $c 1]"
                if {[string trim [lindex $c 2]] ne ""} { append out \n [dedent [lindex $c 2]] }
                append exs [block console $out]
            }
            code { append exs [block [lindex $c 1] [lindex $c 2]] }
            see { set see [lindex $c 1] }
        }
    }
    set h ""
    append h "<h2 id=\"synopsis\">Synopsis</h2>\n"
    append h [block [dict get {cli sh c c tcl tcl} $kind] [join $syn \n]]
    if {$desc ne ""} { append h "<h2 id=\"description\">Description</h2>\n$desc" }
    if {[llength $args]} { append h "<h2 id=\"arguments\">Arguments</h2>\n" [table {Argument Description} $args] }
    if {[llength $opts]} { append h "<h2 id=\"options\">Options</h2>\n" [table {Option Description} $opts] }
    if {$returns ne ""} { append h "<h2 id=\"returns\">Returns</h2>\n$returns" }
    if {[llength $stats]} { append h "<h2 id=\"errors\">Errors</h2>\n" [table [list [expr {$kind eq "tcl" ? "errorCode" : "Status"}] Description] $stats] }
    if {[llength $errs]} { append h "<h2 id=\"errors\">Errors</h2>\n" [table {Command Message} $errs] }
    if {$exs ne ""} { append h "<h2 id=\"examples\">Examples</h2>\n$exs" }
    if {$fails ne ""} { append h "<h2 id=\"failures\">Examples of an error</h2>\n$fails" }
    set top "<h1 id=\"top\"><code>[esc $name]</code></h1>\n[md [field $body summary]]"
    # An entry of the C API shows its Zig form and its C form in two tabs
    # of the tab group of Flight Manual. The tab Zig comes first and is
    # open. The ids of the headings of the tab Zig start with "zig-".
    if {$kind eq "c"} {
        set zig [lindex [lsearch -inline -index 0 [commands $body] zig] 1]
        set id "lang-[slug $name]"
        # The title shows the name of the code language of the reader
        # (code_languages of site.fm): the Zig name, or the C name.
        set zn [zigName $body]
        if {$zn ne ""} {
            set top "<h1 id=\"top\" data-code-lang=\"zig\"><code>[esc $zn]</code></h1>\n<h1 id=\"top-c\" data-code-lang=\"c\"><code>[esc $name]</code></h1>\n[md [field $body summary]]"
        }
        set h "<div class=\"tabs ref-langs\"><input type=\"radio\" name=\"$id\" id=\"$id-zig\" data-tab=\"Zig\" checked><label for=\"$id-zig\">Zig</label><div class=\"tab\">[zigForm $zig]</div><input type=\"radio\" name=\"$id\" id=\"$id-c\" data-tab=\"C\"><label for=\"$id-c\">C</label><div class=\"tab\">$h</div></div>\n"
    }
    set h $top$h
    if {[llength $see]} {
        append h "<h2 id=\"see-also\">See also</h2>\n<p>"
        append h [join [lmap s $see { string cat "<a href=\"../[slug $s]/\"><code>" [esc $s] "</code></a>" }] ", "]
        append h "</p>\n"
    }
    return $h
}

# The HTML of the Zig form of an entry of the C API: the body of its key
# zig. A body with the key none has no Zig function: its text says why.
proc zigForm {body} {
    set none [field $body none]
    if {$body eq "" || $none ne ""} {
        if {$none eq ""} { set none "This function has no Zig form." }
        return "<p class=\"ref-none\"><strong>No Zig form.</strong></p>\n[md $none]"
    }
    set syn {}
    set errs {}
    set h ""
    foreach c [commands $body] {
        switch -- [lindex $c 0] {
            synopsis { lappend syn [dedent [lindex $c 1]] }
            errors {
                set set [lindex $c 2]
                if {$set eq "anyerror"} {
                    set txt "<code>anyerror</code>"
                } elseif {[llength $set]} {
                    set txt [join [lmap e $set { string cat "<code>error." [esc $e] "</code>" }] ", "]
                } else {
                    set txt "none"
                }
                lappend errs [list "<code>[esc [lindex $c 1]]</code>" $txt]
            }
        }
    }
    append h "<h2 id=\"zig-synopsis\">Synopsis</h2>\n" [block zig [join $syn \n\n]]
    set d [field $body description]
    if {$d ne ""} { append h "<h2 id=\"zig-description\">Description</h2>\n" [md $d] }
    if {[llength $errs]} {
        append h "<h2 id=\"zig-errors\">Errors</h2>\n"
        append h [md {The error set of each function, as the compiler infers it from the code. A function with no error union has none. The renderers share the error set of the drawing surfaces (`render.surface.Error`), so a set can name an error that one call does not reach, such as `UseBuildInstead` of the GPU surface.}]
        append h [table {Function {Error set}} $errs]
    }
    set ex [field $body code]
    if {$ex ne ""} {
        append h "<h2 id=\"zig-example\">Example</h2>\n"
        append h [md {The example uses `gpa`, a `std.mem.Allocator`, and `io`, a `std.Io` ([Use the Zig API](../../zig-api/)).}]
        append h [block zig $ex]
    }
    return $h
}

# The Zig name of an entry of the C API, or "" when it has none: the first
# word of the first key function of its key zig.
proc zigName {body} {
    set zig [lindex [lsearch -inline -index 0 [commands $body] zig] 1]
    set f [lindex [field $zig function] 0]
    return [string map {tile57. ""} $f]
}

# The kind of an entry: cli, c, or tcl, the first part of its group.
proc kindOf {body} { lindex [split [field $body group] :] 0 }

# The rail group of a kind of entry.
proc railGroup {kind} {
    dict get {cli "CLI reference" c "API reference" tcl "Tcl reference"} $kind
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
            dict lappend groups $group [list $name [field $body summary] [zigName $body]]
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
    append h "<p>This reference has one entry for each command of the <code>tile57</code> program, for each function of the C API (<code>include/tile57.h</code>), and for each command of the Tcl binding. The format of an entry is in <a href=\"https://github.com/beetlebugorg/tile57/blob/main/docs/reference/README.md\">docs/reference/README.md</a>.</p>\n"
    set secs {}
    foreach kind {cli c tcl} {
        foreach g $order {
            lassign [split $g :] k title
            if {$k ne $kind} { continue }
            set short [dict get {cli CLI c API tcl Tcl} $kind]
            set rows {}
            set zrows {}
            foreach e [dict get $groups $g] {
                lassign $e name sum zname
                lappend rows [list "<a href=\"../[slug $name]/\"><code>[esc $name]</code></a>" [md $sum]]
                set zl [expr {$zname eq "" ? "<span class=\"ref-none\">No Zig form</span>" : "<a href=\"../[slug $name]/\"><code>[esc $zname]</code></a>"}]
                lappend zrows [list $zl [md $sum]]
            }
            set head [list [expr {$kind eq "c" ? "Function" : "Command"}] Description]
            set sh "<h1 id=\"[slug $g]\">[esc $title]</h1>\n"
            if {$kind eq "cli"} {
                append sh "<p>The commands of the <code>tile57</code> program for [esc [string tolower $title]].</p>\n"
                append sh [table $head $rows]
            } elseif {$kind eq "tcl"} {
                append sh "<p>The commands of the Tcl binding for [esc [string tolower $title]].</p>\n"
                append sh [table $head $rows]
            } else {
                # The tab Zig lists the Zig form of each entry, and the tab C
                # the C function. Both link to the same page of the entry.
                append sh "<p>The functions of the API for [esc [string tolower $title]], in Zig and in C.</p>\n"
                set id "lang-[string tolower [slug $g]]"
                append sh "<div class=\"tabs ref-langs\"><input type=\"radio\" name=\"$id\" id=\"$id-zig\" data-tab=\"Zig\" checked><label for=\"$id-zig\">Zig</label><div class=\"tab\">[table $head $zrows]</div>"
                append sh "<input type=\"radio\" name=\"$id\" id=\"$id-c\" data-tab=\"C\"><label for=\"$id-c\">C</label><div class=\"tab\">[table $head $rows]</div></div>\n"
            }
            lappend secs [dict create src "" page reference/[string tolower [slug $g]]/ group [railGroup $kind] label $title \
                title "$title ($short)" body $sh \
                description "[dict get {cli "The tile57 commands" c "The Zig and C functions" tcl "The Tcl commands"} $kind] for [string tolower $title]."]
            append h "<h2 id=\"[slug $g]\"><a href=\"[string tolower [slug $g]]/\">[esc $title]</a> ($short)</h2>\n"
            append h [table $head [lmap r $rows { lreplace $r 0 0 [string map {{href="../} {href="}} [lindex $r 0]] }]]
        }
    }
    set idx [dict create src "" page reference/ group "CLI reference" label "All entries" body $h \
        description "The commands of the tile57 program, the functions of the C API, and the commands of the Tcl binding."]
    # The reference goes after the guides: before the first page of the
    # group More, else at the end of the menu.
    set at [lsearch -exact [lmap p $list { dict get $p group }] More]
    set add [linsert $secs 0 $idx]
    if {$at < 0} { lappend list {*}$add } else { set list [linsert $list $at {*}$add] }
    return $list
}
