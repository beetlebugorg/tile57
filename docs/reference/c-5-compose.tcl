# The C API: the compositor and the auxiliary files (include/tile57.h,
# section 5).

command tile57_compose_open {
    group c:Compose
    synopsis {tile57_status tile57_compose_open(tile57_chart *const *charts, size_t n, const char *partition_path, tile57_compose **out, tile57_error *err);}
    summary {Opens a compositor over N open charts: many charts in, one chart out.}
    description {
        The compositor builds the ownership partition from the coverage of the charts, or loads it. At each place, the chart with the largest scale that covers the ground owns it. The compositor then gives the outputs of a chart for the whole set.

        A chart is an archive (`tile57_chart_open`) or a chart file (`tile57_chart_open_tiles`), in any mix.

        The call skips a chart whose archive has no coverage. For a large library, the partition takes seconds to build, so a file can keep it. `partition_path` names this file, in a folder of your program. The call reads the file, and writes it when it is missing or does not match the charts. After a change of some charts, the call builds only their ground again. Give each set of charts its own path. When the call cannot read or write the file, it only takes longer.

        With NULL, the call looks for a file `partition.tpart` beside the archives, which `tile57_bake_tree` leaves there. It writes that file again when it does not match, and makes no new file.

        The compositor borrows the charts. Each chart must stay open until `tile57_compose_close`. While the compositor serves, do not call the charts from other threads.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_UNSUPPORTED {No chart has coverage, or a chart holds pictures. Open raster charts with `tile57_compose_rasters`.}
    code c {
        tile57_error err;
        tile57_chart *charts[1] = {NULL};
        if (tile57_chart_open("out/US5MD1MC/US5MD1MC.pmtiles", &charts[0], &err) != TILE57_OK) return 1;
        tile57_compose *c = NULL;
        if (tile57_compose_open(charts, 1, "out/library.tpart", &c, &err) == TILE57_OK) {
            uint8_t *tile = NULL;
            size_t len = 0;
            bool owned = false;
            if (tile57_compose_tile(c, 14, 4711, 6262, &tile, &len, &owned, &err) == TILE57_OK && tile)
                tile57_free(tile);
            tile57_compose_close(c);
        }
        tile57_chart_close(charts[0]);
    }
    see {tile57_compose_tree tile57_compose_rasters tile57_compose_tile tile57_compose_close}
    zig {
        function {tile57.compose.ComposeSource.open}
        errors tile57.compose.ComposeSource.open {BadChecksum BadMagic EachChartCancelled MixedChartKinds OutOfMemory TooLarge Truncated UnsupportedVersion}
        synopsis {pub fn ComposeSource.open(gpa: std.mem.Allocator, archives: []const ChartArchive, load_partition: ?[]const u8) !?*ComposeSource}
        description {The call composes charts that are open. Make each `tile57.compose.ChartArchive` from `pmtilesReader()` and `decodedCoverage()` of a chart. The compositor borrows the charts: call `deinit` on the compositor before the charts. It gives null when no chart has coverage.}
        code {
            fn composeOpen(chart: *tile57.Chart) !void {
                const archives = [_]tile57.compose.ChartArchive{
                    .{ .reader = chart.pmtilesReader().?, .cov = chart.decodedCoverage().? },
                };
                const src = (try tile57.compose.ComposeSource.open(gpa, &archives, null)) orelse return;
                defer src.deinit();
            }
        }
    }
}

command tile57_compose_rasters {
    group c:Compose
    synopsis {tile57_status tile57_compose_rasters(tile57_raster_chart *const *charts, size_t n, const char *partition_path, tile57_compose **out, tile57_error *err);}
    summary {Opens a compositor over N open raster charts.}
    description {
        The ownership is the same as for vector charts: the same scale bands, the same tie-break by date, and the same partition. The call skips a chart with a scale of 0 or with no coverage. `partition_path` is the same as for `tile57_compose_open`, with a path of its own. With NULL, the call reads no file.

        The compositor gives `tile57_compose_tile` as an encoded picture, with the owning sheets on top. Each other output gives `TILE57_ERR_UNSUPPORTED`. One compositor holds one kind of chart. The compositor borrows the charts: close it before them.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_UNSUPPORTED {No chart has a scale and coverage.}
    see {tile57_raster_chart_open tile57_compose_open}
    zig {
        function {tile57.compose.ComposeSource.openRasters}
        errors tile57.compose.ComposeSource.openRasters {BadChecksum BadMagic EachChartCancelled MixedChartKinds OutOfMemory TooLarge Truncated UnsupportedVersion}
        synopsis {pub fn ComposeSource.openRasters(gpa: std.mem.Allocator, archives: []const ChartArchive, load_partition: ?[]const u8) !?*ComposeSource}
        description {The raster form of `ComposeSource.open`. The tiles of the compositor are pictures.}
        code {
            fn composeRasters(archives: []const tile57.compose.ChartArchive) !void {
                const src = (try tile57.compose.ComposeSource.openRasters(gpa, archives, null)) orelse return;
                defer src.deinit();
            }
        }
    }
}

command tile57_compose_tree {
    group c:Compose
    synopsis {tile57_status tile57_compose_tree(const char *dir, tile57_compose **out, uint32_t *out_chart_count, tile57_error *err);}
    summary {Opens each `*.pmtiles` archive below a folder and composes them, in one call.}
    description {
        The call walks DIR, opens each archive with mmap, and composes the set. The compositor owns the archives that it opens, so `tile57_compose_close` releases all of them.

        A tree of baked RNCs opens as a raster compositor. The first archive with coverage decides the kind, and the call skips each archive of the other kind.
    }
    argument out_chart_count { summary {Gets the count of composed archives. NULL to ignore.} }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read DIR.}
    status TILE57_ERR_UNSUPPORTED {DIR has no `*.pmtiles` archive with coverage. `*out` is NULL.}
    see {tile57_compose_open tile57_bake_tree}
    zig {
        function {tile57.compose.ComposeSource.openFiles}
        errors tile57.compose.ComposeSource.openFiles {BadChecksum BadMagic EachChartCancelled OutOfMemory TooLarge Truncated UnsupportedVersion}
        synopsis {pub fn ComposeSource.openFiles(io: std.Io, gpa: std.mem.Allocator, paths: []const []const u8, load_partition: ?[]const u8) !?*ComposeSource}
        description {The call opens the archives at PATHS with mmap, and owns them. LOAD_PARTITION names a `partition.tpart` file to load, or null. It gives null when no archive has coverage. The C function also finds the archives of a folder; in Zig, give the paths.}
        code {
            fn composeFiles() !void {
                const paths = [_][]const u8{"out/US5MD1MC/US5MD1MC.pmtiles"};
                const src = (try tile57.compose.ComposeSource.openFiles(io, gpa, &paths, "out/partition.tpart")) orelse return;
                defer src.deinit();
            }
        }
    }
}

command tile57_compose_tile {
    group c:Compose
    synopsis {tile57_status tile57_compose_tile(tile57_compose *c, uint8_t z, uint32_t x, uint32_t y, uint8_t **out, size_t *out_len, bool *out_owned, tile57_error *err);}
    summary {Composes the tile (Z, X, Y) on demand.}
    description {
        A vector compositor gives the tile as MLT with no compression. Compress it for the HTTP response. A raster compositor gives a PNG.

        NULL and 0 with `TILE57_OK` means that the tile has no bytes. `*out_owned` then tells the two cases apart:

        - False: no chart owns the ground. The tile is empty water, and a cache can keep it.
        - True: a chart owns the ground but gives nothing. This happens while the bake of that chart runs.
    }
    argument out_owned { summary {Tells why a tile is empty. NULL to ignore.} }
    returns {The tile in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_RENDER {The composition failed.}
    see {tile57_chart_tile tile57_compose_set_px_per_tile {tile57 compose-tile}}
    zig {
        function {tile57.compose.ComposeSource.tile}
        errors tile57.compose.ComposeSource.tile {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge OutOfMemory PortrayalFailed ReadFailed SourceChanged TileGen TooLarge UnsupportedCompression WriteFailed}
        synopsis {pub fn ComposeSource.tile(self: *ComposeSource, gpa: std.mem.Allocator, z: u8, tx: u32, ty: u32) !TileResult}
        description {`TileResult` is `{ tile: ?[]u8, owned: bool }`. A null tile with `owned` false is ground that no chart owns. GPA gives the memory of the tile.}
        code {
            fn serve(src: *tile57.compose.ComposeSource) !void {
                const r = try src.tile(gpa, 14, 4711, 6263);
                if (r.tile) |bytes| {
                    defer gpa.free(bytes);
                    std.debug.print("{d} bytes, owned {}\n", .{ bytes.len, r.owned });
                }
            }
        }
    }
}

command tile57_compose_step {
    group c:Compose
    synopsis {uint8_t tile57_compose_step(tile57_compose *c, double lat, double zoom);}
    summary {Gives the step of the scale of a view, for `tile57_compose_tile_at_step`.}
    description {
        `zoom` is the zoom of a view as in `tile57_compose_png`, and `lat` is the latitude of its middle. Two views with one step show the same charts. The step grows on the way in, from 0 to 15.

        A chart begins at a scale, and not at a level of tiles ([Scales and zoom levels](../concepts/scales.md#which-chart-shows)). So a map that keeps tiles keeps the step with each one, and takes the tiles anew when the step of its view changes. On a raster compositor the step is the level of the tiles.
    }
    returns {The step, or 0 for a NULL handle.}
    see {tile57_compose_tile_at_step tile57_compose_coarsest_scale_at_step}
    zig {
        function {tile57.compose.ComposeSource.viewStep}
        errors tile57.compose.ComposeSource.viewStep {}
        synopsis {pub fn ComposeSource.viewStep(self: *const ComposeSource, lat: f64, zoom: f64) u8}
        description {The method gives the step of the scale of a view.}
        code {
            fn sameCharts(src: *tile57.compose.ComposeSource, from: f64, to: f64) bool {
                return src.viewStep(38.97, from) == src.viewStep(38.97, to);
            }
        }
    }
}

command tile57_compose_tile_at_step {
    group c:Compose
    synopsis {tile57_status tile57_compose_tile_at_step(tile57_compose *c, uint8_t step, uint8_t z, uint32_t x, uint32_t y, uint8_t **out, size_t *out_len, bool *out_owned, tile57_error *err);}
    summary {Composes the tile (Z, X, Y) for a view whose scale is in STEP.}
    description {
        `tile57_compose_tile` with the charts of the scale of the view. Without the step, a tile has the charts of the scale at which its level begins, in the middle of the library. That is up to a whole zoom before or after the scale of the view, and more in a library that goes far to the north. A raster compositor ignores `step`.
    }
    argument step { summary {The value of `tile57_compose_step` for the view.} }
    argument out_owned { summary {Tells why a tile is empty. NULL to ignore.} }
    returns {The tile in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_RENDER {The composition failed.}
    see {tile57_compose_step tile57_compose_tile}
    zig {
        function {tile57.compose.ComposeSource.tileAtStep}
        errors tile57.compose.ComposeSource.tileAtStep {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge OutOfMemory PortrayalFailed ReadFailed SourceChanged TileGen TooLarge UnsupportedCompression WriteFailed}
        synopsis {pub fn ComposeSource.tileAtStep(self: *ComposeSource, gpa: std.mem.Allocator, step: u8, z: u8, tx: u32, ty: u32) !TileResult}
        description {The method is `ComposeSource.tile` for a view whose scale is in `step`.}
        code {
            fn serveAt(src: *tile57.compose.ComposeSource, lat: f64, zoom: f64) !void {
                const r = try src.tileAtStep(gpa, src.viewStep(lat, zoom), 14, 4711, 6263);
                if (r.tile) |bytes| gpa.free(bytes);
            }
        }
    }
}

command tile57_compose_set_px_per_tile {
    group c:Compose
    synopsis {void tile57_compose_set_px_per_tile(tile57_compose *c, uint32_t px_per_tile);}
    summary {Sets the width in pixels at which the host draws a tile: 256 (the default) or 512.}
    description {
        A composed vector tile has its complex line styles changed into plain geometry: each dash a line, and each symbol of the line a point at its place in the period. S-101 states those periods in a space of 256 pixels for each tile. This value changes the spacing only, not the stroke width or the symbol size.

        0 has no effect. A raster compositor ignores the value.
    }
    see {tile57_compose_tile}
    zig {
        synopsis {draw_px_per_tile: u32 = 256, // a field of ComposeSource}
        description {Set the field `draw_px_per_tile` of the compositor. The C function ignores 0.}
        code {
            fn retina(src: *tile57.compose.ComposeSource) void {
                src.draw_px_per_tile = 512;
            }
        }
    }
}

command tile57_compose_frame {
    group c:Compose
    synopsis {tile57_status tile57_compose_frame(tile57_compose *compose, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, tile57_frame **out, tile57_error *err);}
    summary {Keeps one view of the composed set, so that the host can paint a part of it again.}
    description {
        The frame is that of `tile57_chart_frame`. A tile that cannot be read is an error, and not a gap in the picture.
    }
    returns {The frame in `*out`. Close it with `tile57_frame_close`.}
    status TILE57_ERR_BADARG {COMPOSE or OUT is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_PARSE {A tile of an archive cannot be read.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_chart_frame tile57_frame_rgba tile57_frame_close}
    zig {
        function {tile57.compose.retainView}
        errors tile57.compose.retainView {AccessDenied AlreadyFinished BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn compose.retainView(src: *compose_mod.ComposeSource, allocator: std.mem.Allocator, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings) !damage.Frame}
        code {
            fn keep(src: *tile57.compose.ComposeSource) !void {
                const m: tile57.Mariner = .{};
                var frame = try tile57.compose.retainView(src, gpa, -76.48, 38.974, 15, 800, 600, .day, &m);
                defer frame.deinit();
            }
        }
    }
}

command tile57_compose_png {
    group c:Compose
    synopsis {tile57_status tile57_compose_png(tile57_compose *c, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Renders a view of the composed set as a PNG.}
    description {
        The call composes each covering tile on demand and replays it through the S-52 pixel path. The arguments, the limits, and the ownership of the output are those of `tile57_chart_png`.
    }
    returns {The PNG in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_chart_png tile57_compose_pdf}
    zig {
        function {tile57.compose.renderView}
        errors tile57.compose.renderView {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn compose.renderView(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, output: render.pixel.Output, cb_table: ?*const render.cb_canvas.CCanvas) ![]u8}
        description {`renderView` with the output `.png` gives the bytes of a PNG of the composed view. Free the bytes with `tile57.freeBytes`.}
        code {
            fn composePNG(src: *tile57.compose.ComposeSource) !void {
                const m: tile57.Mariner = .{};
                const bytes = try tile57.compose.renderView(src, -76.48, 38.974, 15, 800, 600, .night, &m, .png, null);
                defer tile57.freeBytes(bytes);
            }
        }
    }
}

command tile57_compose_pdf {
    group c:Compose
    synopsis {tile57_status tile57_compose_pdf(tile57_compose *c, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Renders a view of the composed set as a vector PDF.}
    description {
        The arguments are those of `tile57_chart_pdf`.
    }
    returns {The PDF in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_chart_pdf tile57_compose_png}
    zig {
        function {tile57.compose.renderView}
        errors tile57.compose.renderView {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn compose.renderView(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, output: render.pixel.Output, cb_table: ?*const render.cb_canvas.CCanvas) ![]u8}
        description {`renderView` with the output `.pdf` gives the bytes of a vector PDF page of the composed view. Free the bytes with `tile57.freeBytes`.}
        code {
            fn composePDF(src: *tile57.compose.ComposeSource) !void {
                const m: tile57.Mariner = .{};
                const bytes = try tile57.compose.renderView(src, -76.48, 38.974, 15, 800, 600, .night, &m, .pdf, null);
                defer tile57.freeBytes(bytes);
            }
        }
    }
}

command tile57_compose_canvas {
    group c:Compose
    synopsis {tile57_status tile57_compose_canvas(tile57_compose *c, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, const tile57_canvas_cb *canvas, tile57_error *err);}
    summary {Renders a view of the composed set through a table of callbacks in pixel space.}
    description {
        The arguments are those of `tile57_chart_canvas`.
    }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_chart_canvas}
    zig {
        function {tile57.compose.renderView}
        errors tile57.compose.renderView {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn compose.renderView(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, output: render.pixel.Output, cb_table: ?*const render.cb_canvas.CCanvas) ![]u8}
        description {`renderView` with the output `.callback` draws the composed view through the callbacks of CB_TABLE.}
        code {
            fn composeCanvas(src: *tile57.compose.ComposeSource, table: *const tile57.render.cb_canvas.CCanvas) !void {
                const m: tile57.Mariner = .{};
                const out = try tile57.compose.renderView(src, -76.48, 38.974, 15, 800, 600, .day, &m, .callback, table);
                tile57.freeBytes(out);
            }
        }
    }
}

command tile57_compose_signs {
    group c:Compose
    synopsis {tile57_status tile57_compose_signs(tile57_compose *c, double lon, double lat, double zoom, double rotation_rad, uint32_t width, uint32_t height, const tile57_mariner *m, const tile57_clear *clear, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the signs and the names that a view of the chart tiles lacks, as one tile.}
    description {
        A tile of `tile57_compose_tile` has the sign of an area at one point, near its middle. In a view of another part of the area there is only a border. This call gives the signs and the names of these areas, each at a place in the part that the view shows. The views that tile57 draws have them already.

        The result is an MLT tile for the whole world, 0/0/0, with an extent of 2^30 units. It has the layers and the properties of the chart tiles. Show it as a source with the name `signs`, and put this source into the template of `tile57_style_build`. All signs are in one tile, so they change in one frame.

        The tile is for charttable. Do not show it with MapLibre GL JS: version 5.24 draws a sign of such a tile in a wrong place at a high zoom, hundreds of pixels away at zoom 14.

        LON, LAT, ZOOM, WIDTH, and HEIGHT are those of the views of tile57. charttable has tiles of 512 px, so its host adds 1 to the zoom. ROTATION_RAD turns the view clockwise.

        Call it when the view comes to rest. A sign stays on its place from call to call until the place leaves the view. Between two calls, an area can show two signs: its own point comes into the view, and the last tile still has the other one.

        CLEAR is a place on the ground and a distance in mm on the screen. A sign of the tile stays out of this circle. Use it for the own ship. A `size_scale` of the mariner other than 1 makes the distance larger too. NULL means no such place.

        The call can run beside other calls on the same compositor. The compositor keeps the places of one view. For two views at a time, open two compositors.
    }
    code c {
        tile57_compose *c = NULL;
        if (tile57_compose_tree("out", &c, NULL, NULL) != TILE57_OK) return 1;
        /* The map rests at zoom 14.5 of its own, and the own ship is in the middle. */
        uint8_t *tile = NULL;
        size_t len = 0;
        tile57_mariner m;
        tile57_mariner_defaults(&m);
        tile57_clear ship = {.lon = -76.45, .lat = 38.985, .mm = 20};
        tile57_compose_signs(c, -76.45, 38.985, 14.5 + 1, 0, 800, 600, &m, &ship,
                             &tile, &len, NULL);
        tile57_free(tile);
        tile57_compose_close(c);
    }
    returns {The tile in `*out` and `*out_len`. Free it with `tile57_free`. NULL and 0 mean that the view lacks no sign.}
    status TILE57_ERR_BADARG {An argument is not valid, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_compose_tile tile57_style_build}
    zig {
        function {tile57.compose.signTile}
        errors tile57.compose.signTile {AccessDenied BadBlock BadDirectory BadGzip BadList BadRange BadTile FileNotFound InvalidView OutOfMemory PortrayalFailed ReadFailed SourceChanged TileGen TooLarge UnsupportedCompression}
        synopsis {pub fn compose.signTile(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, rotation_rad: f64, w: u32, h: u32, settings: *const render.resolve.Settings, clear: ?[3]f64) !?[]u8}
        description {CLEAR has the longitude, the latitude, and the distance in mm. The result is null when the view lacks no sign. Free it with `freeBytes`.}
        code {
            fn composeSigns(src: *tile57.compose.ComposeSource) !void {
                const m: tile57.Mariner = .{};
                const bytes = try tile57.compose.signTile(src, -76.45, 38.985, 15.5, 0, 800, 600, &m, .{ -76.45, 38.985, 20 }) orelse return;
                tile57.freeBytes(bytes);
            }
        }
    }
}

command tile57_compose_surface {
    group c:Compose
    synopsis {tile57_status tile57_compose_surface(tile57_compose *c, double lon, double lat, double zoom, double rotation_rad, uint32_t width, uint32_t height, const tile57_mariner *m, const tile57_surface_cb *surface, tile57_error *err);}
    summary {Renders a view of the composed set as a stream of draw calls in world space.}
    description {
        The arguments are those of `tile57_chart_surface`.
    }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_chart_surface tile57_compose_gpu_scene}
    zig {
        function {tile57.compose.renderSurfaceView}
        errors tile57.compose.renderSurfaceView {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn compose.renderSurfaceView(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, rotation_rad: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void}
        description {The composed form of `Chart.renderSurfaceView`.}
        code {
            fn composeSurface(src: *tile57.compose.ComposeSource, cb: *const tile57.render.vector.CSurface) !void {
                const m: tile57.Mariner = .{};
                try tile57.compose.renderSurfaceView(src, -76.48, 38.974, 15, 0, 800, 600, .day, &m, cb);
            }
        }
    }
}

command tile57_compose_gpu_scene {
    group c:Compose
    synopsis {tile57_status tile57_compose_gpu_scene(tile57_compose *compose, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, double pixel_ratio, tile57_gpu_scene *out, tile57_error *err);}
    summary {Portrays a view of the composed set into one draw-ready GPU scene.}
    description {
        The buffers and the rules are those of `tile57_chart_gpu_scene`, and the scene stitches the seams between the charts. Release the scene with `tile57_gpu_scene_free`.
    }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_chart_gpu_scene tile57_gpu_scene_free}
    zig {
        function {tile57.compose.renderGpuScene}
        errors tile57.compose.renderGpuScene {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn compose.renderGpuScene(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, pixel_ratio: f64) !*GpuScene}
        description {The composed form of `Chart.renderGpuScene`. Call `deinit` on the scene after the upload.}
        code {
            fn composeScene(src: *tile57.compose.ComposeSource) !void {
                const m: tile57.Mariner = .{};
                var gs = try tile57.compose.renderGpuScene(src, -76.48, 38.974, 13.5, 1600, 1200, .day, &m, 2.0);
                defer gs.deinit();
            }
        }
    }
}

command tile57_compose_labels {
    group c:Compose
    synopsis {tile57_status tile57_compose_labels(tile57_compose *c, double lon, double lat, double zoom, double rotation_rad, uint32_t width, uint32_t height, const tile57_mariner *m, const tile57_surface_cb *surface, tile57_error *err);}
    summary {Gives only the labels of a view of the composed set, decluttered across the seams of tiles and charts.}
    description {
        The rules are those of `tile57_chart_labels`. The compositor keeps the label candidates of each tile, and releases them at `tile57_compose_close`.
    }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_chart_labels}
    zig {
        function {tile57.compose.renderLabels}
        errors tile57.compose.renderLabels {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn compose.renderLabels(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, rotation_rad: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void}
        description {The composed form of `Chart.renderSurfaceLabels`.}
        code {
            fn composeLabels(src: *tile57.compose.ComposeSource, cb: *const tile57.render.vector.CSurface) !void {
                const m: tile57.Mariner = .{};
                try tile57.compose.renderLabels(src, -76.48, 38.974, 15, 0, 800, 600, .day, &m, cb);
            }
        }
    }
}

command tile57_compose_query {
    group c:Compose
    synopsis {tile57_status tile57_compose_query(tile57_compose *c, double lon, double lat, double zoom, const tile57_mariner *m, const tile57_query_cb *cb, tile57_error *err);}
    summary {Finds the features at a point across the composed set, for the cursor pick.}
    description {
        The rules are those of `tile57_chart_query`, across the boundaries of the charts.
    }
    status TILE57_ERR_BADARG {C or CB is NULL, or M has a value out of range.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_chart_query tile57_s57_report}
    zig {
        function {tile57.compose.queryPoint}
        errors tile57.compose.queryPoint {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn compose.queryPoint(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, settings: ?*const render.resolve.Settings, cb: *const render.query.QueryCb) !void}
        description {The composed form of `Chart.queryPoint`: the pick across the borders of the charts.}
        code {
            fn onFeature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, s57: [*]const u8, s57_len: usize, cell: [*]const u8, cell_len: usize) callconv(.c) void {
                _ = ctx;
                std.debug.print("{s} in {s}: {s}\n", .{ cls[0..cls_len], cell[0..cell_len], s57[0..s57_len] });
            }

            fn composePick(src: *tile57.compose.ComposeSource) !void {
                const cb: tile57.render.query.QueryCb = .{ .ctx = null, .feature = &onFeature };
                try tile57.compose.queryPoint(src, -76.4725278, 38.9471111, 16, null, &cb);
            }
        }
    }
}

command tile57_compose_query_at_level {
    group c:Compose
    synopsis {tile57_status tile57_compose_query_at_level(tile57_compose *c, double lon, double lat, double zoom, uint8_t level, const tile57_mariner *m, const tile57_query_cb *cb, tile57_error *err);}
    summary {Finds the features at a point in the tiles of one level, for a map that draws those.}
    description {
        This is for a map that draws the tiles of `tile57_compose_tile`. `tile57_compose_query` is
        about the charts of the scale of the view, as tile57 draws it and as
        `tile57_compose_tile_at_step` gives them. The tiles of a level can have others. Give the
        level that the map draws, so that the answer is about the chart on the screen. What a chart
        shows at a scale stays that of ZOOM. `TILE57_LEVEL_OF_STEP` is the same as `tile57_compose_query`.
    }
    status TILE57_ERR_BADARG {C or CB is NULL, or M has a value out of range.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_compose_query tile57_compose_water_at_level}
    zig {
        function {tile57.compose.queryAtLevel}
        errors tile57.compose.queryAtLevel {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn compose.queryAtLevel(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, level: ?u8, settings: ?*const render.resolve.Settings, cb: *const render.query.QueryCb) !void}
        description {The pick in the tiles of `level`. With null it is `compose.queryPoint`.}
        code {
            fn onFeature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, s57: [*]const u8, s57_len: usize, cell: [*]const u8, cell_len: usize) callconv(.c) void {
                _ = ctx;
                std.debug.print("{s} in {s}: {s}\n", .{ cls[0..cls_len], cell[0..cell_len], s57[0..s57_len] });
            }

            fn composePick(src: *tile57.compose.ComposeSource) !void {
                const cb: tile57.render.query.QueryCb = .{ .ctx = null, .feature = &onFeature };
                try tile57.compose.queryAtLevel(src, -76.4725278, 38.9471111, 15.7, 15, null, &cb);
            }
        }
    }
}

command tile57_compose_query_at_step {
    group c:Compose
    synopsis {tile57_status tile57_compose_query_at_step(tile57_compose *c, uint8_t step, double lon, double lat, double zoom, const tile57_mariner *m, const tile57_query_cb *cb, tile57_error *err);}
    summary {Finds the features at a point in the charts of one step, for a map that still shows those.}
    description {
        When the step of a view changes, a map keeps its old tiles until the new ones are there. A
        question in this time takes the step of the tiles on the screen, and not the one of
        `tile57_compose_step`. The answer is then about the chart that a person sees. When both
        are the same, the call is `tile57_compose_query`.
    }
    status TILE57_ERR_BADARG {C or CB is NULL, or M has a value out of range.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_compose_tile_at_step tile57_compose_query}
    zig {
        function {tile57.compose.queryAtStep}
        errors tile57.compose.queryAtStep {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn compose.queryAtStep(src: *ComposeSource, step: u8, lon: f64, lat: f64, zoom: f64, settings: ?*const render.resolve.Settings, cb: *const render.query.QueryCb) !void}
        description {The pick in the charts of `step`.}
        code {
            fn onFeature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, s57: [*]const u8, s57_len: usize, cell: [*]const u8, cell_len: usize) callconv(.c) void {
                _ = ctx;
                std.debug.print("{s} in {s}: {s}\n", .{ cls[0..cls_len], cell[0..cell_len], s57[0..s57_len] });
            }

            fn composePick(src: *tile57.compose.ComposeSource) !void {
                const cb: tile57.render.query.QueryCb = .{ .ctx = null, .feature = &onFeature };
                try tile57.compose.queryAtStep(src, 11, -76.4725278, 38.9471111, 15.7, null, &cb);
            }
        }
    }
}

command tile57_compose_query_at_tiles {
    group c:Compose
    synopsis {tile57_status tile57_compose_query_at_tiles(tile57_compose *c, uint8_t step, uint8_t level, double lon, double lat, double zoom, const tile57_mariner *m, const tile57_query_cb *cb, tile57_error *err);}
    summary {Finds the features at a point in the tiles that a map has on the screen.}
    description {
        A map that draws the tiles of `tile57_compose_tile_at_step` chooses their level itself.
        Between two levels it can draw either one, and each has the objects of its own scales.
        With the step and the level of the tiles on the screen, the answer is about those tiles.
        `TILE57_LEVEL_OF_STEP` is the level of `tile57_compose_query_at_step`.

        A ring, an arc, or a short leg of a light answers where the line of the tile is, as a
        map with the generated style draws it. The other calls take its size in millimeters.
    }
    status TILE57_ERR_BADARG {C or CB is NULL, or M has a value out of range.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_compose_tile_at_step tile57_compose_query_at_step}
    zig {
        function {tile57.compose.queryAtTiles}
        errors tile57.compose.queryAtTiles {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn compose.queryAtTiles(src: *ComposeSource, step: u8, level: ?u8, lon: f64, lat: f64, zoom: f64, settings: ?*const render.resolve.Settings, cb: *const render.query.QueryCb) !void}
        description {The pick in the tiles of `level` with the charts of `step`.}
        code {
            fn onFeature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, s57: [*]const u8, s57_len: usize, cell: [*]const u8, cell_len: usize) callconv(.c) void {
                _ = ctx;
                std.debug.print("{s} in {s}: {s}\n", .{ cls[0..cls_len], cell[0..cell_len], s57[0..s57_len] });
            }

            fn composePick(src: *tile57.compose.ComposeSource) !void {
                const cb: tile57.render.query.QueryCb = .{ .ctx = null, .feature = &onFeature };
                try tile57.compose.queryAtTiles(src, 11, 15, -76.4725278, 38.9471111, 15.7, null, &cb);
            }
        }
    }
}

command tile57_compose_query_held {
    group c:Compose
    synopsis {tile57_status tile57_compose_query_held(tile57_compose *c, double lon, double lat, double zoom, uint8_t level, const tile57_mariner *m, const tile57_query_cb *cb, tile57_error *err);}
    summary {Finds the features at a point in the finer chart that waits there.}
    description {
        The arguments are those of `tile57_compose_query_at_level`, for the map on the screen. That call reads the chart on the screen, and this one reads the finer chart that is not on the screen yet. Call both, so that a person who taps on the water finds a wreck that only the finer chart has. When no chart waits under the point, the call finds nothing. Only the point itself decides that, so a tap some pixels outside of the finer chart finds nothing of it.
    }
    status TILE57_ERR_BADARG {C or CB is NULL, or M has a value out of range.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_compose_held tile57_compose_query_at_level}
    zig {
        function {tile57.compose.queryHeld}
        errors tile57.compose.queryHeld {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn compose.queryHeld(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, level: ?u8, settings: ?*const render.resolve.Settings, cb: *const render.query.QueryCb) !void}
        description {The pick in the finer chart that waits under the point.}
        code {
            fn onFeature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, s57: [*]const u8, s57_len: usize, cell: [*]const u8, cell_len: usize) callconv(.c) void {
                _ = ctx;
                std.debug.print("{s} in {s}: {s}\n", .{ cls[0..cls_len], cell[0..cell_len], s57[0..s57_len] });
            }

            fn heldPick(src: *tile57.compose.ComposeSource) !void {
                const cb: tile57.render.query.QueryCb = .{ .ctx = null, .feature = &onFeature };
                try tile57.compose.queryHeld(src, -76.4725278, 38.9471111, 13.5, 12, null, &cb);
            }
        }
    }
}

command tile57_compose_water {
    group c:Compose
    synopsis {tile57_status tile57_compose_water(tile57_compose *c, double lon, double lat, double zoom, double max_px, double bearing, float *out, size_t count, tile57_error *err);}
    summary {Gives how far the water goes from a point across the composed set, in each direction.}
    description {
        The rules are those of `tile57_chart_water`, across the boundaries of the charts.
    }
    status TILE57_ERR_BADARG {An argument is NULL, or a number is not finite.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_chart_water tile57_compose_query}
    zig {
        function {tile57.compose.waterAround}
        errors tile57.compose.waterAround {AccessDenied BadBlock BadDirectory BadGzip BadList BadRange BadTile FileNotFound InvalidView OutOfMemory PortrayalFailed ReadFailed SourceChanged TileGen TooLarge UnsupportedCompression WriteFailed}
        synopsis {pub fn compose.waterAround(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, max_px: f64, bearing: f64, out: []f32) !void}
        description {The composed form of `Chart.waterAround`: the water across the borders of the charts.}
        code {
            fn openWaterAcross(src: *tile57.compose.ComposeSource) !bool {
                var far: [48]f32 = undefined;
                try tile57.compose.waterAround(src, -76.4725278, 38.9471111, 16, 52, 0, &far);
                return std.mem.min(f32, &far) == 52;
            }
        }
    }
}

command tile57_compose_water_at_level {
    group c:Compose
    synopsis {tile57_status tile57_compose_water_at_level(tile57_compose *c, double lon, double lat, double zoom, uint8_t level, double max_px, double bearing, float *out, size_t count, tile57_error *err);}
    summary {Gives how far the water goes from a point in the tiles of one level, in each direction.}
    description {
        The rules are those of `tile57_compose_water`. LEVEL is the one that the map draws, as in
        `tile57_compose_query_at_level`.
    }
    status TILE57_ERR_BADARG {An argument is NULL, or a number is not finite.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_compose_water tile57_compose_query_at_level}
    zig {
        function {tile57.compose.waterAtLevel}
        errors tile57.compose.waterAtLevel {AccessDenied BadBlock BadDirectory BadGzip BadList BadRange BadTile FileNotFound InvalidView OutOfMemory PortrayalFailed ReadFailed SourceChanged TileGen TooLarge UnsupportedCompression WriteFailed}
        synopsis {pub fn compose.waterAtLevel(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, level: ?u8, max_px: f64, bearing: f64, out: []f32) !void}
        description {The water in the tiles of `level`. With null it is `compose.waterAround`.}
        code {
            fn openWaterAcross(src: *tile57.compose.ComposeSource) !bool {
                var far: [48]f32 = undefined;
                try tile57.compose.waterAtLevel(src, -76.4725278, 38.9471111, 15.7, 15, 52, 0, &far);
                return std.mem.min(f32, &far) == 52;
            }
        }
    }
}

command tile57_compose_deeper_contour {
    group c:Compose
    synopsis {tile57_status tile57_compose_deeper_contour(tile57_compose *c, double lon, double lat, double zoom, uint8_t level, uint32_t width, uint32_t height, double safety_contour, double *out, tile57_error *err);}
    summary {Gives the safety contour that a view draws in place of the one of the mariner.}
    description {
        A chart has some depth contours only, such as 3.6, 5.4, and 9.1 m. When it lacks `safety_contour`, it draws the next deeper one, and water that is deep enough shows as unsafe. S-52 asks a display to say so, so show both numbers.

        `*out` is in meters. It is NaN when the charts of the view have the contour, or when they need none, because all of the water is deeper or all of it is less deep. Where two charts take two contours, `*out` is the deeper one.

        `width` and `height` are in px. For a turned view, pass the size of the box around it. The call reads the tiles of the view, so make it when the view rests, and not for each frame.

        `level` is the level of the tiles that the map draws, as in `tile57_compose_query_at_level`. It decides which chart is on the screen.
    }
    status TILE57_ERR_BADARG {An argument is NULL, a number is not finite, or the width or the height is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_compose_water}
    zig {
        function {tile57.compose.deeperContour}
        errors tile57.compose.deeperContour {AccessDenied BadBlock BadDirectory BadGzip BadList BadRange BadTile FileNotFound InvalidView OutOfMemory PortrayalFailed ReadFailed SourceChanged TileGen TooLarge UnsupportedCompression WriteFailed}
        synopsis {pub fn compose.deeperContour(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, level: ?u8, w: u32, h: u32, safety: f64) !?f64}
        description {It gives null where the C function gives NaN. With `level` null it takes the whole part of the zoom of a map with tiles of 512 px.}
        code {
            fn drawn(src: *tile57.compose.ComposeSource) !void {
                if (try tile57.compose.deeperContour(src, -76.45, 38.96, 15, 14, 800, 600, 5)) |m|
                    std.debug.print("5 m is not in the chart: it draws {d} m\n", .{m});
            }
        }
    }
}

command tile57_compose_way {
    group c:Compose
    synopsis {tile57_status tile57_compose_way(tile57_compose *c, const tile57_way_point *points, size_t count, const tile57_vessel *vessel, const tile57_way_cb *cb, tile57_error *err);}
    summary {Gives what lies in the way of a vessel, along a line with a width on each side.}
    description {
        The look ahead of an app asks it for the next minutes, and a route for each of its legs. `cb->find` gets each find in the order of the way: shallow water, land, a danger, an object, a low bridge, an aid to navigation, an area with a rule, and also each stretch that no chart, no survey, or only a coarse chart covers.

        It reads the best chart of each place. No setting of the mariner and no scale hides an object. What counts is the list of S-52 PresLib 10.5.9, 10.5.10, and 10.5.12.

        No find does not say that the way is safe. It says that the charts have nothing of this list. Put the error of the position and the tide into the width of the strip, the safety contour, and the height.
    }
    status TILE57_ERR_BADARG {An argument is NULL, a number is not finite, a leg has no width, or the way has fewer than 2 or more than 4096 points.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_compose_query tile57_compose_water}
    zig {
        function {tile57.compose.way}
        errors tile57.compose.way {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn compose.way(src: *ComposeSource, a: std.mem.Allocator, points: []const render.way.Point, vessel: render.way.Vessel) ![]const render.way.Find}
        description {Gives the finds in the order of the way. The slice and its texts are in `a`, so give it an arena. An error of a tile is an error of the call.}
        code {
            fn firstShoal(src: *tile57.compose.ComposeSource, arena: std.mem.Allocator) !?f64 {
                const finds = try tile57.compose.way(src, arena, &.{
                    .{ .lon = -76.4600, .lat = 38.9560, .port_m = 50, .starboard_m = 50 },
                    .{ .lon = -76.4450, .lat = 38.9450, .port_m = 0, .starboard_m = 0 },
                }, .{ .safety_contour = 2 });
                for (finds) |f| if (f.kind == .shoal) return f.along;
                return null;
            }
        }
    }
}

command tile57_compose_get_meta {
    group c:Compose
    synopsis {void tile57_compose_get_meta(tile57_compose *c, tile57_compose_meta *out);}
    summary {Fills a `tile57_compose_meta` with the zoom range and the union of the coverage bounds.}
    description {
        `max_zoom` is the deepest zoom that the compositor serves: the native zooms and one more zoom. `charts` is the count of charts with coverage. `west`, `south`, `east`, and `north` are in degrees.
    }
    see {tile57_compose_max_zoom_at tile57_compose_skipped}
    zig {
        synopsis {minz: u8, loop_max: u8, bounds: [4]f64, readers: []..., // fields of ComposeSource}
        description {The values of `tile57_compose_meta` are fields of the compositor: `minz` (the first zoom), `loop_max` (the deepest zoom that it serves), `bounds` (`[west, south, east, north]`), and `readers` (one for each chart).}
        code {
            fn meta(src: *tile57.compose.ComposeSource) void {
                std.debug.print("{d} chart(s), zoom {d} to {d}\n", .{ src.readers.len, src.minz, src.loop_max });
            }
        }
    }
}

command tile57_compose_skipped {
    group c:Compose
    synopsis {uint32_t tile57_compose_skipped(tile57_compose *c);}
    summary {Gives the count of charts of the open that have no usable coverage.}
    description {
        These charts own no ground and are absent from each composed tile. A value above 0 tells the host that the quilt has holes.
    }
    returns {The count, or 0 for a NULL handle.}
    see {tile57_compose_get_meta}
    zig {
        synopsis {skipped: u32 = 0, // a field of ComposeSource}
        description {The field `skipped` is the count of charts with no coverage.}
        code {
            fn gaps(src: *tile57.compose.ComposeSource) u32 {
                return src.skipped;
            }
        }
    }
}

command tile57_compose_max_zoom_at {
    group c:Compose
    synopsis {uint8_t tile57_compose_max_zoom_at(tile57_compose *c, double lon, double lat);}
    summary {Gives the deepest zoom that the chart at a point can serve.}
    description {
        A host limits the zoom of the view to this value, so the view does not go past the chart into an area with no data. `tile57_compose_meta.max_zoom` is the largest value of the whole set.
    }
    returns {The zoom, or the largest zoom of the set where no chart covers the point.}
    see {tile57_compose_get_meta}
    zig {
        function {tile57.compose.ComposeSource.maxZoomAt}
        errors tile57.compose.ComposeSource.maxZoomAt {}
        synopsis {pub fn ComposeSource.maxZoomAt(self: *const ComposeSource, lon: f64, lat: f64) u8}
        description {The method gives the deepest zoom with data at a point.}
        code {
            fn cap(src: *tile57.compose.ComposeSource) u8 {
                return src.maxZoomAt(-76.48, 38.974);
            }
        }
    }
}

command tile57_compose_coarsest_scale {
    group c:Compose
    synopsis {int32_t tile57_compose_coarsest_scale(tile57_compose *c, double west, double south,
                                      double east, double north, uint8_t zoom);}
    summary {Gives the coarsest compilation scale of the charts in a view.}
    description {
        S-52 asks for the number of the enlargement on the screen. Divide this value by the scale of the view. A result above 1 is the enlargement of the chart in view that is enlarged the most. `zoom` is the zoom of the tiles on the screen. A view over the 180th meridian has an `east` that is less than its `west`.

        The call looks at 16 by 16 places of the view, so it can miss a chart that has only a narrow strip of it. Call it when the view has moved, and not for each frame.
    }
    returns {The denominator of the scale, or 0 where no chart shows any ground.}
    see {tile57_compose_max_zoom_at}
    zig {
        function {tile57.compose.ComposeSource.coarsestScale}
        errors tile57.compose.ComposeSource.coarsestScale {}
        synopsis {pub fn ComposeSource.coarsestScale(self: *const ComposeSource, west: f64, south: f64, east: f64, north: f64, z: u8) i32}
        description {The method gives the denominator of the coarsest scale in a view.}
        code {
            fn enlargement(src: *tile57.compose.ComposeSource, view_scale: f64) f64 {
                const scale = src.coarsestScale(-76.5, 38.95, -76.4, 39.0, 14);
                return @max(1, @as(f64, @floatFromInt(scale)) / view_scale);
            }
        }
    }
}

command tile57_compose_coarsest_scale_at_step {
    group c:Compose
    synopsis {int32_t tile57_compose_coarsest_scale_at_step(tile57_compose *c, double west, double south,
                                              double east, double north, uint8_t step);}
    summary {Gives the coarsest compilation scale of the charts in a view whose scale is in STEP.}
    description {
        `tile57_compose_coarsest_scale` for a map that draws the tiles of `tile57_compose_tile_at_step`.
    }
    argument step { summary {The value of `tile57_compose_step` for the view.} }
    returns {The denominator of the scale, or 0 where no chart shows any ground.}
    see {tile57_compose_step tile57_compose_coarsest_scale}
    zig {
        function {tile57.compose.ComposeSource.coarsestScaleAtStep}
        errors tile57.compose.ComposeSource.coarsestScaleAtStep {}
        synopsis {pub fn ComposeSource.coarsestScaleAtStep(self: *const ComposeSource, west: f64, south: f64, east: f64, north: f64, step: u8) i32}
        description {The method gives the denominator of the coarsest scale in a view.}
        code {
            fn coarsest(src: *tile57.compose.ComposeSource) i32 {
                return src.coarsestScaleAtStep(-76.5, 38.95, -76.4, 39.0, src.viewStep(38.975, 14.6));
            }
        }
    }
}

command tile57_compose_finest_scale {
    group c:Compose
    synopsis {int32_t tile57_compose_finest_scale(tile57_compose *c, double west, double south,
                                    double east, double north);}
    summary {Gives the compilation scale of the most detailed chart in a view.}
    description {
        A map can end its zoom at this scale, or at some times this scale. A chart that waits behind a wider one counts too, so the end never comes before that chart. The answer is the same at each zoom.

        The view is as in `tile57_compose_coarsest_scale`, and the call looks at the same 16 by 16 places of it. Call it when the view has moved, and not for each frame.
    }
    returns {The denominator of the scale, or 0 where no chart has ground.}
    see {tile57_compose_coarsest_scale tile57_compose_held}
    zig {
        function {tile57.compose.ComposeSource.finestScale}
        errors tile57.compose.ComposeSource.finestScale {}
        synopsis {pub fn ComposeSource.finestScale(self: *const ComposeSource, west: f64, south: f64, east: f64, north: f64) i32}
        description {The method gives the denominator of the finest scale in a view.}
        code {
            fn closest(src: *tile57.compose.ComposeSource) i32 {
                return @divTrunc(src.finestScale(-76.5, 38.95, -76.4, 39.0), 4);
            }
        }
    }
}

command tile57_compose_held {
    group c:Compose
    synopsis {bool tile57_compose_held(tile57_compose *c, double west, double south, double east,
                         double north, double zoom, uint8_t level, tile57_held *out);}
    summary {Tells if a finer chart waits in a view.}
    description {
        Between the scales of two charts the wider one stays on the screen, larger than its own scale. It can lack a danger that the finer one has. This call finds the finer chart, so that a host can show "Zoom in: a more detailed chart is here".

        `zoom` is the zoom of the view, and `level` is the level of the tiles that the map draws, or `TILE57_LEVEL_OF_STEP` for a map that draws those of `tile57_compose_tile_at_step`. `out->lon` and `out->lat` are a place that the finer chart covers. `out->zoom` is the zoom of a view that has it, `out->level` is the level of the tiles of that view, and `out->scale` is the denominator of its scale. Of several charts, the call gives the one that comes first on the way in. A still finer one at the same place waits behind it, and comes in the answer when the first is on the screen.

        The call reads no tile. It looks at 16 by 16 places of the view. For one point, give the same value for `west` and `east`, and for `south` and `north`. `tile57_compose_query_held` finds the objects of the finer chart under a point.
    }
    returns {True when a chart waits. Else false, and `*out` is all zeros.}
    see {tile57_compose_coarsest_scale tile57_compose_query_held}
    zig {
        function {tile57.compose.ComposeSource.heldIn}
        errors tile57.compose.ComposeSource.heldIn {}
        synopsis {pub fn ComposeSource.heldIn(self: *const ComposeSource, box: [4]f64, zoom: f64, level: ?u8) ?Held}
        description {The method gives the finer chart that waits in a view, or null.}
        code {
            fn better(src: *tile57.compose.ComposeSource) bool {
                return src.heldIn(.{ -76.5, 38.95, -76.4, 39.0 }, 13.5, null) != null;
            }
        }
    }
}

command tile57_compose_close {
    group c:Compose
    synopsis {void tile57_compose_close(tile57_compose *c);}
    summary {Releases a compositor.}
    description {
        The charts that the caller gave to `tile57_compose_open` stay open, and the caller closes them after this call. A compositor of `tile57_compose_tree` releases its own archives.
    }
    see {tile57_compose_open tile57_chart_close}
    zig {
        function {tile57.compose.ComposeSource.deinit}
        errors tile57.compose.ComposeSource.deinit {}
        synopsis {pub fn ComposeSource.deinit(self: *ComposeSource) void}
        description {The method frees the compositor. A compositor of `open` borrows its charts: close them after it.}
        code {
            fn closeCompose(src: *tile57.compose.ComposeSource) void {
                src.deinit();
            }
        }
    }
}

command tile57_aux_open {
    group c:Compose
    synopsis {tile57_status tile57_aux_open(const char *dir, tile57_aux **out, tile57_error *err);}
    summary {Opens the auxiliary files of a chart folder: the text and pictures that the features name.}
    description {
        TXTDSC and NTXTDS name a text file, and PICREP names a picture. The bake writes those files beside the archive of the chart, with a manifest `index.json`. Read them through these calls and not from the disk.
    }
    returns {The handle in `*out`. NULL with `TILE57_OK` when the chart names no file. Close the handle with `tile57_aux_close`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The manifest has a bad form.}
    see {tile57_aux_get tile57_aux_close tile57_s57_report}
    zig {
        function {tile57.aux.Reader.open}
        errors tile57.aux.Reader.open {OutOfMemory}
        synopsis {pub fn aux.Reader.open(io: std.Io, alloc: Allocator, dir: []const u8) !?Reader}
        description {The call reads the manifest of a chart folder. Null means that the folder has no manifest: the chart references no file. Release the reader with `deinit`.}
        code {
            fn openAux() !void {
                var r = (try tile57.aux.Reader.open(io, gpa, "baked/US5MD1MC")) orelse return;
                defer r.deinit();
            }
        }
    }
}

command tile57_aux_get {
    group c:Compose
    synopsis {tile57_status tile57_aux_get(tile57_aux *a, const char *name, const uint8_t **bytes, size_t *len, const char **mime, tile57_error *err);}
    summary {Gives the bytes and the MIME type of one auxiliary file, by the name that the feature has.}
    description {
        The match ignores case and the folder part of the name. The handle owns the bytes until `tile57_aux_close`. `*mime` is a static string.
    }
    returns {The bytes in `*bytes` and `*len`. NULL and 0 when the chart has no such file.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read the file.}
    see {tile57_aux_open}
    zig {
        function {tile57.aux.Reader.get}
        errors tile57.aux.Reader.get {OutOfMemory}
        synopsis {pub fn aux.Reader.get(self: *Reader, io: std.Io, name: []const u8) !?struct { bytes: []const u8, mime: []const u8 }}
        description {The method gives the bytes and the MIME type of a referenced file, or null when the chart has no such file. The bytes stay valid until `deinit`.}
        code {
            fn readNote(r: *tile57.aux.Reader) !void {
                if (try r.get(io, "US5MD1MC.TXT")) |f| std.debug.print("{s}: {d} bytes\n", .{ f.mime, f.bytes.len });
            }
        }
    }
}

command tile57_aux_close {
    group c:Compose
    synopsis {void tile57_aux_close(tile57_aux *a);}
    summary {Releases the handle and each file that it read.}
    see {tile57_aux_open}
    zig {
        function {tile57.aux.Reader.deinit}
        errors tile57.aux.Reader.deinit {}
        synopsis {pub fn aux.Reader.deinit(self: *Reader) void}
        description {The method frees the reader and each file that it read.}
        code {
            fn closeAux(r: *tile57.aux.Reader) void {
                r.deinit();
            }
        }
    }
}
