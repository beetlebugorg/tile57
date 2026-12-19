# C API

The library `libtile57.a` has the whole engine behind a C ABI: the header [`include/tile57.h`](https://github.com/beetlebugorg/tile57/blob/main/include/tile57.h), with the prefix `tile57_`. The C API is a layer over the [Zig API](zig-api.md), and the two have the same shape.

The engine works in two steps: bake, then compose (or bake, then render). Each source chart bakes one time to its own archive. Each output comes from the baked archives. The header and these pages follow the same order:

- [Bake](api/bake.md): ENC source data in, one PMTiles archive for each chart out. Each archive has the M_COVR coverage and the compilation scale of its chart in its metadata. The page also has the readers of raw source data: the list of charts, the extraction of features, and the catalogue of an exchange set.
- [Render](api/render.md): a `tile57_chart` handle opens one baked archive, with no composition. It gives the metadata, its stored tiles (`tile57_chart_tile`), the S-52 cursor pick, and the render surfaces: PNG, PDF, callbacks, GPU buffers, and labels.
- [Compose](api/compose.md): a `tile57_compose` handle joins many open charts through the ownership partition. It gives the same outputs as a chart: `tile57_compose_tile`, `_png`, `_pdf`, `_canvas`, `_surface`, and `_query`.

Two more parts complete the API. The [MapLibre style](api/style.md) turns the S-52 display settings of the mariner into a style JSON. The [portrayal assets](api/assets.md) are the colour tables and the atlases of sprites, patterns, and glyphs that the style uses.

The rules of [errors and lifecycle](api/errors-lifecycle.md) apply to each call on each page: the status and the error struct, the lifetime and the threads of a handle, `tile57_warmup`, and `tile57_free`.

The [reference](https://beetlebug.org/tile57/reference/) has one entry for each function of the header.

## Sections

| Page | Description |
|---|---|
| [Errors and lifecycle](api/errors-lifecycle.md) | `tile57_status` and `tile57_error`, the lifetime and the threads of a handle, `tile57_warmup`, `tile57_free`, the diagnostics, and the versions. |
| [Bake](api/bake.md) | Charts to archives, and the readers of raw S-57 data. |
| [Render](api/render.md) | The `tile57_chart` handle, the cursor pick, and each render surface. |
| [Compose](api/compose.md) | The `tile57_compose` handle: many charts in, one set of outputs. |
| [Portrayal assets](api/assets.md) | The colour tables, the line styles, and the atlases of sprites, patterns, and SDF glyphs. |
| [MapLibre style](api/style.md) | The `tile57_mariner` settings to a style JSON, and the changes between two styles. |
