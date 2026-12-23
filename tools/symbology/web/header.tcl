# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Puts the header of the docs site above the symbology app, so that a
# person finds the way back. The docs workflow runs it on the built page.
#
#   tclsh tools/symbology/web/header.tcl INDEX.HTML
#
# The header comes from tools/site-header.tcl. The app has its own search
# and buttons. The style is the kit of the site, in assets/kit/.

set root [file dirname [file dirname [file dirname [file dirname [file normalize [info script]]]]]]
proc read_ {path} { set f [open $path]; fconfigure $f -encoding utf-8; set t [read $f]; close $f; return $t }

source -encoding utf-8 [file join $root tools site-header.tcl]
set header [siteHeader $root ../]

set style {<link rel="stylesheet" href="../assets/kit/bb.css">
<script src="https://beetlebug.org/kit/menu.js" defer></script>
<style>
  body > .bb-top { flex: none; position: relative; z-index: 2; }
  .bb-top .bb-wrap { max-width: none; padding: 0 16px; }
</style>
}

set path [lindex $argv 0]
set html [read_ $path]
set mark "<!-- the header of the site -->"
foreach m [list $mark "</head>"] {
    if {[llength [regexp -all -inline -- $m $html]] != 1} {error "$path has no single $m"}
}
set html [string map [list $mark $header "</head>" "$style</head>"] $html]
set f [open $path w]; fconfigure $f -encoding utf-8 -translation lf; puts -nonewline $f $html; close $f
puts "header: $path"
