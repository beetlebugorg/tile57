# Zig API

The engine is a Zig package with the name `tile57`. It needs Zig 0.16. Add it as a dependency, and `@import("tile57")` gives the public surface of `src/tile57.zig`. The [C API](c-api.md) is a layer over this API, and the two have the same shape: bake, then compose (or bake, then render). Each source chart bakes one time to its own archive, and each output comes from the baked archives. These pages have the groups of the C API.

> [!NOTE]
> `zig fetch --save "https://github.com/beetlebugorg/tile57/archive/refs/tags/vVERSION.tar.gz"` adds the package. A fetched package gets the S-101 catalogue as a lazy dependency, so it needs no submodules. Refer to [Installation](installation.md).

## Sections

| Page | Description |
|---|---|
| [Errors and lifecycle](zig/errors-lifecycle.md) | Error unions, the lifetime and the threads of a handle, `tile57.warmup`, `tile57.freeBytes`, and the version. |
| [Bake](zig/bake.md) | `tile57.bake`: charts to archives. |
| [Render](zig/render.md) | The `Chart`: the open modes, the render surfaces, the cursor pick, and the metadata. |
| [Compose](zig/compose.md) | `tile57.compose`: the `ComposeSource` that joins many charts into one. |
| [Portrayal assets](zig/assets.md) | `tile57.sprite`: the sprite atlas and the pattern atlas. |
| [MapLibre style](zig/style.md) | `tile57.style` and `tile57.Mariner`: a style JSON, the colour tables, and the line styles. |
| [Low-level modules](zig/low-level.md) | Packages with no C equivalent: tiles, encodings, and the parsers of `tile57.formats`. |
