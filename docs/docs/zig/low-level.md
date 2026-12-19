# Low-level modules

These packages have no C equivalent. They are for a caller that makes its own pipeline below `Chart` and `ComposeSource`.

## Tiles and encodings

| Module | Description |
|---|---|
| `tile57.mvt`, `tile57.mlt` | Encode and decode Mapbox Vector Tiles and MapLibre Tiles. |
| `tile57.tile` | Web mercator tiles and clipping. |
| `tile57.pmtiles` | Read and write PMTiles. |
| `tile57.gzip` | gzip for tile payloads and PMTiles. |
| `tile57.band` | The map from compilation scale to zoom range. |
| `tile57.bake_enc` | The banded baker of charts. |
| `tile57.scene` | S-57 features and portrayal to a tile surface. |
| `tile57.render` | The Surface and Canvas path: PNG, PDF, ASCII, and callbacks. |
| `tile57.partition`, `tile57.geometry` | The ownership partition and its geometry. |

## Raw formats

The parsers in pure Zig, below `tile57.formats`:

| Module | Description |
|---|---|
| `tile57.formats.iso8211` | ISO/IEC 8211 records. |
| `tile57.formats.s57` | The S-57 chart parser and its geometry. |
| `tile57.formats.s101` | The S-101 catalogue, the S-57 adapter, and the instruction stream. |

`tile57.coverage` is the M_COVR coverage of a chart, which the metadata of its archive holds.
