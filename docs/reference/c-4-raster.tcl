# The C API: raster charts (include/tile57.h, section 4, raster charts).

command tile57_raster_chart_open {
    group {c:Raster charts}
    synopsis {tile57_status tile57_raster_chart_open(const char *path, tile57_raster_chart **out, tile57_error *err);}
    summary {Opens a raster chart from a file: an MBTiles file, or an archive that `tile57 bake` made from a BSB/KAP sheet.}
    description {
        A raster chart is a chart of pictures. It gives tiles and nothing else: no portrayal, no pick, and no view. The content of the file decides the format, not the extension of the name.

        The file opens read-only, and the chart does not read it all into memory. The file must stay in place while the chart is open. The handle has no lock.
    }
    status TILE57_ERR_BADARG {PATH or OUT is NULL.}
    status TILE57_ERR_IO {The call cannot open PATH.}
    status TILE57_ERR_PARSE {The file is an MBTiles database with a bad form, or it holds no tiles.}
    status TILE57_ERR_UNSUPPORTED {The file is not a raster chart in a format that tile57 reads, or it is a vector tileset.}
    code c {
        tile57_raster_chart *rc = NULL;
        tile57_error err;
        if (tile57_raster_chart_open("imagery.mbtiles", &rc, &err) == TILE57_OK) {
            tile57_raster_chart_info info;
            tile57_raster_chart_get_info(rc, &info);
            tile57_raster_chart_close(rc);
        }
    }
    see {tile57_raster_chart_tile tile57_raster_chart_get_info tile57_compose_rasters {tile57 raster}}
    zig {
        function {tile57.RasterChart.open}
        errors tile57.RasterChart.open {NoTiles NotADatabase NotMbtiles OpenFailed OutOfMemory QueryFailed TooLarge UnknownFormat VectorTileset}
        synopsis {pub fn RasterChart.open(io: std.Io, gpa: Allocator, path: [*:0]const u8, msg: ?*mbtiles.ErrMsg) Error!RasterChart}
        description {The call opens an MBTiles file or a baked RNC archive. MSG, when it is not null, gets a message on a failure.}
        code {
            fn openRaster() !void {
                var rc = try tile57.RasterChart.open(io, gpa, "imagery.mbtiles", null);
                defer rc.close();
                std.debug.print("{s}\n", .{rc.name()});
            }
        }
    }
}

command tile57_raster_chart_close {
    group {c:Raster charts}
    synopsis {void tile57_raster_chart_close(tile57_raster_chart *rc);}
    summary {Releases a raster chart.}
    description {
        Close each compositor of the chart first.
    }
    see {tile57_raster_chart_open}
    zig {
        function {tile57.RasterChart.close}
        errors tile57.RasterChart.close {}
        synopsis {pub fn RasterChart.close(rc: *RasterChart) void}
        description {The method frees the raster chart.}
        code {
            fn closeRaster(rc: *tile57.RasterChart) void {
                rc.close();
            }
        }
    }
}

command tile57_raster_chart_get_info {
    group {c:Raster charts}
    synopsis {void tile57_raster_chart_get_info(tile57_raster_chart *rc, tile57_raster_chart_info *out);}
    summary {Fills a `tile57_raster_chart_info` with what the raster chart declares.}
    description {
        | Field | Description |
        |---|---|
        | `min_zoom`, `max_zoom` | The zoom range. |
        | `encoding` | A `tile57_raster_encoding`: PNG, JPEG, WebP, or unknown. |
        | `tile_size` | The edge of a tile in pixels, from the header of a picture. |
        | `west`, `south`, `east`, `north` | The coverage in degrees. |
        | `scale` | The compilation scale denominator, or 0. A chart with 0 owns no ground in a compositor. |
        | `zooms_declared`, `bounds_declared` | True when the zoom range or the bounds come from the file. False when the reader calculated them from the tile index. |

        The file name is never the source of a value.
    }
    see {tile57_raster_chart_open}
    zig {
        function {tile57.RasterChart.getInfo}
        errors tile57.RasterChart.getInfo {}
        synopsis {pub fn RasterChart.getInfo(rc: *const RasterChart) Info}
        description {`tile57.RasterChartInfo` has the zoom range, the encoding, the tile size, the bounds, and the scale.}
        code {
            fn rasterInfo(rc: *tile57.RasterChart) void {
                const i = rc.getInfo();
                std.debug.print("zoom {d}..{d}, 1:{d}\n", .{ i.min_zoom, i.max_zoom, i.scale });
            }
        }
    }
}

command tile57_raster_chart_tile {
    group {c:Raster charts}
    synopsis {tile57_status tile57_raster_chart_tile(tile57_raster_chart *rc, uint8_t z, uint32_t x, uint32_t y, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the encoded picture at (Z, X, Y), with XYZ addressing.}
    description {
        The reader turns the row number of a source that counts rows from the south (TMS). NULL and 0 with `TILE57_OK` means that the chart has no tile there. That is a usual result: these tile sets follow a coastline. Draw the vector chart alone there.
    }
    returns {The picture in `*out` and `*out_len`. Free it with `tile57_free`. NULL and 0 when the chart has no tile there.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    see {tile57_raster_chart_open tile57_mariner_image_dim}
    zig {
        function {tile57.RasterChart.tile}
        errors tile57.RasterChart.tile {NoTiles NotADatabase NotMbtiles OpenFailed OutOfMemory QueryFailed TooLarge UnknownFormat VectorTileset}
        synopsis {pub fn RasterChart.tile(rc: *RasterChart, gpa: Allocator, z: u8, x: u32, y: u32) Error!?[]u8}
        description {The call gives the bytes of one picture tile, or null. GPA gives the memory of the result.}
        code {
            fn rasterTile(rc: *tile57.RasterChart) !void {
                const bytes = (try rc.tile(gpa, 12, 1177, 1565)) orelse return;
                defer gpa.free(bytes);
            }
        }
    }
}

command tile57_raster_chart_name {
    group {c:Raster charts}
    synopsis {const char *tile57_raster_chart_name(tile57_raster_chart *rc, size_t *out_len);}
    summary {Gives the name that the raster chart file states.}
    description {
        The string is valid while the handle is open. It can be empty. No MBTiles field gives the date of the pictures, so do not show one.
    }
    argument out_len { summary {Gets the length of the string. NULL to ignore.} }
    returns {The name. The handle owns it.}
    see {tile57_raster_chart_description tile57_raster_chart_attribution}
    zig {
        function {tile57.RasterChart.name}
        errors tile57.RasterChart.name {}
        synopsis {pub fn RasterChart.name(rc: *const RasterChart) [:0]const u8}
        description {The method gives the text of the metadata of the file, or an empty text. The raster chart owns the text.}
        code {
            fn nameText(rc: *tile57.RasterChart) void {
                std.debug.print("{s}\n", .{rc.name()});
            }
        }
    }
}

command tile57_raster_chart_description {
    group {c:Raster charts}
    synopsis {const char *tile57_raster_chart_description(tile57_raster_chart *rc, size_t *out_len);}
    summary {Gives the description that the raster chart file states.}
    description {
        The string is valid while the handle is open. It can be empty.
    }
    argument out_len { summary {Gets the length of the string. NULL to ignore.} }
    returns {The description. The handle owns it.}
    see {tile57_raster_chart_name}
    zig {
        function {tile57.RasterChart.description}
        errors tile57.RasterChart.description {}
        synopsis {pub fn RasterChart.description(rc: *const RasterChart) [:0]const u8}
        description {The method gives the text of the metadata of the file, or an empty text. The raster chart owns the text.}
        code {
            fn descriptionText(rc: *tile57.RasterChart) void {
                std.debug.print("{s}\n", .{rc.description()});
            }
        }
    }
}

command tile57_raster_chart_attribution {
    group {c:Raster charts}
    synopsis {const char *tile57_raster_chart_attribution(tile57_raster_chart *rc, size_t *out_len);}
    summary {Gives the attribution that the raster chart file states.}
    description {
        The string is valid while the handle is open. It can be empty.
    }
    argument out_len { summary {Gets the length of the string. NULL to ignore.} }
    returns {The attribution. The handle owns it.}
    see {tile57_raster_chart_name}
    zig {
        function {tile57.RasterChart.attribution}
        errors tile57.RasterChart.attribution {}
        synopsis {pub fn RasterChart.attribution(rc: *const RasterChart) [:0]const u8}
        description {The method gives the text of the metadata of the file, or an empty text. The raster chart owns the text.}
        code {
            fn attributionText(rc: *tile57.RasterChart) void {
                std.debug.print("{s}\n", .{rc.attribution()});
            }
        }
    }
}
