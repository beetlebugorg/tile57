# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# The header of the docs site for a page that Flight Manual does not make:
# the symbology app and the conformance pages. It comes from
# docs/fm/style/page.html, so there is one source for the name, the menu,
# and the links.
#
#   siteHeader ROOT PREFIX ?END?
#
# ROOT is the folder of the repository, and PREFIX the way from the page to
# the root of the site. END is HTML for the right end of the header. The
# search and the buttons of a page of the docs are left out. The page needs
# the style assets/kit/bb.css.

proc siteHeader {root prefix {end ""}} {
    set f [open [file join $root docs fm style page.html]]
    fconfigure $f -encoding utf-8
    set page [read $f]
    close $f
    if {![regexp {<div class="bb-brand">.*?<span class="bb-logo-name">[^<]*</span></a></div>} $page brand]} {error "page.html has no brand"}
    if {![regexp {<nav class="bb-links".*?</nav>} $page links]} {error "page.html has no links"}
    set header [string map [list "{{root}}" $prefix] "<header class=\"bb-top\"><div class=\"bb-wrap\">$brand$end</div>$links</header>"]
    if {[string first "\{\{" $header] >= 0} {error "a slot of page.html is left in the header"}
    return $header
}
