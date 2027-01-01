<!-- area: Speed -->
- **A chart with large areas bakes 13% faster.** For each tile, tile57 projected and clipped all points of each area, also the points that are far from the tile. Now it skips the parts of an area that cannot be in the tile. The baked files are the same, byte for byte.
