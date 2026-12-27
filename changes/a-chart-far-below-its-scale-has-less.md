<!-- area: Speed -->
- **A chart far below its scale has less in its tiles, so fresh charts are ready sooner.** A harbor chart is baked down to zoom 0, so that a region with only harbor charts shows land when one zooms out. Each of those tiles had nearly each object of the chart, for zooms at which the whole chart is smaller than a thumb. Now an object is left out when it is more than two zooms past its SCAMIN. And where the whole chart is less than 90 points wide and high in the largest view of a tile, the tile has only the land and the coast, the depth areas, the limit of the chart, and the hazards. A danger under water (`OBSTRN`, `WRECKS`, `UWTROC`) stays in each tile. The limit of a hazard is whole there, also where a line above it on the same edge is left out. The 139 charts of Maryland bake in 11.6 s in place of 13.3 s on 4 cores and take 109 MB in place of 131 MB.
  - **These two limits are of tile57 and not of S-52.** The standard shows an object with no SCAMIN at each scale, and expects a coarser chart far out.
  - **The mariner setting `ignore_scamin` shows less than before very far out:** an object that is more than two zooms past its SCAMIN is in no tile there.
  - A way (`tile57_compose_way`) reads the deepest tiles and finds what it found before.
  - The number of the bake is 9, so an app bakes its charts again.
  - A native chart of S-101 is as before.
