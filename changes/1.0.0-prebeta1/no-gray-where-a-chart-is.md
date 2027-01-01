<!-- area: Fixes -->
- **The demo draws each place that your library has a chart for.** It opened 64 charts at most, and a view with more had gray blocks. It now opens up to 128, and those that fill the screen come first. A place with no chart has the pattern for no data, and a line gives the reason: no chart, a withdrawn chart, or a chart that did not open.
- **The demo starts in the colors of dusk and night too.** With night chosen before, a place with no chart had the bright color of the day until the next change.
- **The demo draws the charts that fit when the memory is full.** It takes half as many and says how many more there are. Before, it drew none.
