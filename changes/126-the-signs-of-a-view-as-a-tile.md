<!-- area: API -->
- **A map that draws the tiles by itself can show the sign of a zone in each view.** `tile57_compose_signs` gives the signs and the names that a view of the chart tiles lacks, as one tile for the whole world. A map shows it as a second source. With a source `signs` in its template, `tile57_style_build` makes the layers for it. A new sign can stay clear of the own ship. (#126)
