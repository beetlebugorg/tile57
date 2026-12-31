# The C API: the chart handle and its outputs (include/tile57.h,
# section 4).

command tile57_chart_open {
    group c:Render
    synopsis {tile57_status tile57_chart_open(const char *path, tile57_chart **out, tile57_error *err);}
    summary {Opens a baked PMTiles archive from a file, with mmap.}
    description {
        The chart maps the file and does not read it all into memory. The file must stay in place while the chart is open.

        A chart handle has no lock. Do not call it from two threads at the same time. A compositor borrows its charts: close the compositor before its charts.
    }
    argument out { summary {Gets the handle on `TILE57_OK`, and NULL on a failure.} }
    status TILE57_ERR_BADARG {PATH or OUT is NULL.}
    status TILE57_ERR_IO {The call cannot open PATH.}
    status TILE57_ERR_PARSE {The file is not a valid archive.}
    code c {
        tile57_chart *chart = NULL;
        tile57_error err;
        if (tile57_chart_open("out/US5MD1MC/US5MD1MC.pmtiles", &chart, &err) != TILE57_OK) {
            fprintf(stderr, "%s\n", err.message);
            return 1;
        }
        tile57_info info;
        tile57_chart_get_info(chart, &info);
        printf("zoom %u..%u\n", info.min_zoom, info.max_zoom);
        tile57_chart_close(chart);
    }
    see {tile57_chart_open_bytes tile57_chart_close tile57_compose_open}
    zig {
        function {tile57.Chart.openBytes}
        errors tile57.Chart.openBytes {AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadRecordLength EndOfRecords FieldOutOfBounds InvalidArchive MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NoFeatures NotADDR NotS101 OutOfMemory ShortLeader SourceChart TooManyAttributes UnknownRUIN UpdateAsBase}
        synopsis {pub fn Chart.openBytes(bytes: []const u8, fmt: Format, rules_dir: ?[]const u8) !*Chart}
        description {`Chart.openFile` opens an archive from a path with mmap ([`tile57_chart_report`](#tile57_chart_report)). To open one from bytes, give them to `Chart.openBytes` with the format `.pmtiles`. The call copies the bytes. To serve many archives from files with mmap, use `tile57.compose.ComposeSource.openFiles` ([`tile57_compose_tree`](../tile57_compose_tree/)).}
        code {
            fn openArchive() !void {
                const bytes = try std.Io.Dir.cwd().readFileAlloc(io, "out/US5MD1MC/US5MD1MC.pmtiles", gpa, .unlimited);
                defer gpa.free(bytes);
                var chart = try tile57.Chart.openBytes(bytes, .pmtiles, null);
                defer chart.deinit();
                const zr = chart.zoomRange();
                std.debug.print("zoom {d}..{d}\n", .{ zr.min, zr.max });
            }
        }
    }
}

command tile57_chart_open_source {
    group c:Render
    synopsis {tile57_status tile57_chart_open_source(const char *path, tile57_chart **out, tile57_error *err);}
    summary {Opens a source chart (S-57 or S-101) with its updates, for a view with no bake.}
    description {
        PATH names the base file. The call reads the updates in the same folder and keeps no file open. Open the chart again to see a new update.

        Each view runs the S-101 rules with its own settings and draws from the geometry of the chart. A change of a setting that the rules read runs them again. `tile57_chart_png`, the other views, and `tile57_chart_query` work as for an archive. The chart has no tiles, so a compositor does not take it: `tile57_chart_open_tiles` opens a chart file for that.

        A cancelled chart, or one with an update that cannot be used, is an error: the picture would not be the current chart. `tile57_enc_report` names the update.
    }
    argument out { summary {Gets the handle on `TILE57_OK`, and NULL on a failure.} }
    status TILE57_ERR_BADARG {An argument is NULL, or PATH is empty.}
    status TILE57_ERR_IO {The call cannot open PATH.}
    status TILE57_ERR_PARSE {The file is not a valid chart, or an update is missing or cannot be used.}
    status TILE57_ERR_UNSUPPORTED {The updates cancel the chart.}
    code c {
        tile57_chart *chart = NULL;
        if (tile57_chart_open_source("US5MD1MC.000", &chart, NULL) != TILE57_OK) return 1;
        tile57_chart_close(chart);
    }
    see {tile57_chart_open_cached_source tile57_chart_frame tile57_enc_report tile57_chart_close}
    zig {
        function {tile57.Chart.openSource}
        errors tile57.Chart.openSource {AccessDenied AntivirusInterference AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadPathName BadRecordLength Canceled ChartCancelled ConnectionResetByPeer DeviceBusy EndOfRecords FieldOutOfBounds FileBusy FileLocksUnsupported FileNotFound FileTooBig IncompleteUpdates InputOutput IsDir LockViolation MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NameTooLong NetworkNotFound NoDevice NoFeatures NoSpaceLeft NotADDR NotDir NotOpenForReading NotS101 OutOfMemory Overflow PathAlreadyExists PermissionDenied PipeBusy PortrayalFailed ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem ShortLeader SocketUnconnected StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources TooManyAttributes Unexpected UnknownRUIN UpdateAsBase WouldBlock}
        synopsis {pub fn Chart.openSource(io: std.Io, path: []const u8) !*Chart}
        description {`Chart.openSourceFiles` opens a chart from the bytes that `tile57.source.read` gives.}
        code {
            fn openLive() !void {
                var chart = try tile57.Chart.openSource(io, "US5MD1MC.000");
                defer chart.deinit();
            }
        }
    }
}

command tile57_chart_open_tiles {
    group c:Render
    synopsis {tile57_status tile57_chart_open_tiles(const char *path, tile57_chart **out, tile57_error *err);}
    summary {Opens a source chart (S-57 or S-101) with its updates as a member of a chart library, with no bake.}
    description {
        PATH names the base file. The chart answers as the archive of its bake does, with the same tiles. `tile57_compose_open` takes it beside archives, and nothing goes to the disk.

        The open reads the coverage, the scale, and the report of the chart, in a few milliseconds. The rules run when a call first needs a tile, a pick, or a sign of the chart. That call waits for them, for some charts more than a second. When two threads need the same chart, one runs the rules and the other waits. `tile57_set_tiles_memory` sets how much memory such charts can have.

        A withdrawn chart opens. It has no tiles, and the library knows its withdrawal. `tile57_chart_report` names an update that cannot be used.

        The rules read the file again. When it is not the same as at the open, the call that needs the chart gives `TILE57_ERR_IO`. Close the chart then, and open it again.
    }
    argument out { summary {Gets the handle on `TILE57_OK`, and NULL on a failure.} }
    status TILE57_ERR_BADARG {An argument is NULL, or PATH is empty.}
    status TILE57_ERR_IO {The call cannot open PATH.}
    status TILE57_ERR_PARSE {The file is not a valid chart.}
    code c {
        tile57_chart *charts[2] = {NULL};
        tile57_compose *c = NULL;
        tile57_error err;
        if (tile57_chart_open_tiles("US5MD1MC.000", &charts[0], &err) != TILE57_OK) return 1;
        if (tile57_chart_open("out/US4MD81M/US4MD81M.pmtiles", &charts[1], &err) != TILE57_OK) return 1;
        if (tile57_compose_open(charts, 2, "out/library.tpart", &c, &err) != TILE57_OK) return 1;
        tile57_compose_close(c);
        tile57_chart_close(charts[0]);
        tile57_chart_close(charts[1]);
    }
    see {tile57_compose_open tile57_chart_tiles_status tile57_set_tiles_memory tile57_chart_open tile57_chart_close}
    zig {
        function {tile57.Chart.openTiles}
        errors tile57.Chart.openTiles {anyerror}
        synopsis {pub fn Chart.openTiles(io: std.Io, path: []const u8) !*Chart}
        description {`Chart.openTilesFiles` opens a chart from the bytes that `tile57.source.read` gives, and keeps a copy of them.}
        code {
            fn openTiles() !void {
                var chart = try tile57.Chart.openTiles(io, "US5MD1MC.000");
                defer chart.deinit();
            }
        }
    }
}

command tile57_zip_open {
    group c:Render
    synopsis {tile57_status tile57_zip_open(const char *path, tile57_zip **out, tile57_error *err);}
    summary {Opens a ZIP with charts, so that `tile57_zip_open_tiles` opens the charts in place.}
    description {
        The call reads the list of the entries and no chart. The handle keeps no file open, and nothing goes to the disk.
    }
    argument out { summary {Gets the handle on `TILE57_OK`, and NULL on a failure.} }
    status TILE57_ERR_BADARG {An argument is NULL, or PATH is empty.}
    status TILE57_ERR_IO {The call cannot open PATH.}
    status TILE57_ERR_PARSE {The file is not a valid ZIP.}
    code c {
        tile57_zip *zip = NULL;
        tile57_chart *chart = NULL;
        tile57_error err;
        if (tile57_zip_open("MD_ENCs.zip", &zip, &err) != TILE57_OK) return 1;
        tile57_status s = tile57_zip_open_tiles(zip, "ENC_ROOT/US5MD1MC/US5MD1MC.000", &chart, &err);
        tile57_zip_close(zip);
        if (s != TILE57_OK) return 1;
        tile57_chart_close(chart);
    }
    see {tile57_zip_open_tiles tile57_zip_close tile57_zip_list}
    zig {
        function {tile57.ZipSet.open}
        errors tile57.ZipSet.open {anyerror}
        synopsis {pub fn ZipSet.open(io: std.Io, path: []const u8) !*ZipSet}
        code {
            fn openZip() !void {
                const set = try tile57.ZipSet.open(io, "MD_ENCs.zip");
                defer set.release();
            }
        }
    }
}

command tile57_zip_open_tiles {
    group c:Render
    synopsis {tile57_status tile57_zip_open_tiles(tile57_zip *zip, const char *name, tile57_chart **out, tile57_error *err);}
    summary {Opens a chart in an open ZIP with its updates, as `tile57_chart_open_tiles` opens a file.}
    description {
        NAME is the entry of the base file, as `tile57_zip_list` gives it. The updates come from the same ZIP. Threads can open charts of one ZIP at the same time.

        A chart with a missing update opens. `tile57_chart_report` names the update, and gives the edition and the last update of the chart.

        The rules read the chart in the ZIP again. A ZIP that is gone, or one with other data, gives an error from the call that needs the chart, and never an empty tile. `tile57_chart_tiles_status` tells the reason. When the same ZIP is back, the next call works.
    }
    argument out { summary {Gets the chart on `TILE57_OK`, and NULL on a failure.} }
    status TILE57_ERR_BADARG {An argument is NULL, or NAME is empty.}
    status TILE57_ERR_IO {The ZIP is gone, or has no entry NAME.}
    status TILE57_ERR_PARSE {The entry is damaged, is not a chart, or is an update.}
    code c {
        tile57_zip *zip = NULL;
        tile57_chart *chart = NULL;
        tile57_error err;
        if (tile57_zip_open("MD_ENCs.zip", &zip, &err) != TILE57_OK) return 1;
        if (tile57_zip_open_tiles(zip, "ENC_ROOT/US5MD1MC/US5MD1MC.000", &chart, &err) != TILE57_OK)
            fprintf(stderr, "%s\n", err.message);
        tile57_zip_close(zip);
        tile57_chart_close(chart);
    }
    see {tile57_zip_open tile57_chart_open_tiles tile57_chart_tiles_status tile57_chart_report}
    zig {
        function {tile57.Chart.openTilesZip}
        errors tile57.Chart.openTilesZip {anyerror}
        synopsis {pub fn Chart.openTilesZip(set: *ZipSet, entry: []const u8) !*Chart}
        code {
            fn openInZip() !void {
                const set = try tile57.ZipSet.open(io, "MD_ENCs.zip");
                defer set.release();
                var chart = try tile57.Chart.openTilesZip(set, "ENC_ROOT/US5MD1MC/US5MD1MC.000");
                defer chart.deinit();
            }
        }
    }
}

command tile57_zip_inventory {
    group c:Render
    synopsis {tile57_status tile57_zip_inventory(tile57_zip *zip, tile57_inventory **out, tile57_error *err);}
    summary {Lists the charts and updates in an open ZIP, with the edition, update, scale, and bounds of each.}
    description {
        The rows are those of `tile57_inventory_open` for a folder, in the order of the names. The path of a row is the name of its entry, which `tile57_zip_open_tiles` takes. The updates have rows of their own. A damaged entry, or one that is not a chart, has the kind `TILE57_FILE_OTHER` and a reason.

        The call reads each entry once, on up to four threads. Call it away from the thread of the window. The ZIP can close before the inventory.
    }
    argument out { summary {Gets the handle on `TILE57_OK`, and NULL on a failure.} }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The ZIP is gone.}
    code c {
        tile57_zip *zip = NULL;
        tile57_inventory *inv = NULL;
        tile57_error err;
        if (tile57_zip_open("MD_ENCs.zip", &zip, &err) != TILE57_OK) return 1;
        if (tile57_zip_inventory(zip, &inv, &err) != TILE57_OK) return 1;
        size_t n;
        const tile57_inventory_row *rows = tile57_inventory_rows(inv, &n);
        for (size_t i = 0; i < n; i++)
            printf("%s edition %s update %s\n", rows[i].path, rows[i].edition, rows[i].update);
        tile57_inventory_close(inv);
        tile57_zip_close(zip);
    }
    see {tile57_zip_open_tiles tile57_inventory_rows tile57_inventory_close}
    zig {
        function {tile57.inventory.ofZip}
        errors tile57.inventory.ofZip {anyerror}
        synopsis {pub fn inventory.ofZip(set: *ZipSet) !*Inventory}
        code {
            fn listZip() !void {
                const set = try tile57.ZipSet.open(io, "MD_ENCs.zip");
                defer set.release();
                const inv = try tile57.inventory.ofZip(set);
                defer inv.deinit();
                for (inv.rows) |row| std.debug.print("{s} {s}\n", .{ row.path, row.edition });
            }
        }
    }
}

command tile57_zip_close {
    group c:Render
    synopsis {void tile57_zip_close(tile57_zip *zip);}
    summary {Closes the handle of a ZIP. NULL is a no-op.}
    description {
        Charts from the ZIP can stay open, and close in any order. They need the ZIP file at its path until they close.
    }
    code c {
        tile57_zip_close(NULL);
    }
    see {tile57_zip_open tile57_chart_close}
    zig {
        function {tile57.ZipSet.release}
        synopsis {pub fn ZipSet.release(set: *ZipSet) void}
        code {
            fn closeZip() !void {
                const set = try tile57.ZipSet.open(io, "MD_ENCs.zip");
                set.release();
            }
        }
    }
}

command tile57_chart_tiles_status {
    group c:Render
    synopsis {tile57_status tile57_chart_tiles_status(const tile57_chart *chart, tile57_error *err);}
    summary {Tells why a chart from `tile57_chart_open_tiles` could not give its tiles.}
    description {
        A call of the compositor that needs a chart which fails gives an error, and never an empty tile. This call finds the chart: ask it of each chart of the library. It gives the error of the last time that the chart had to run its rules or make a tile, with the reason in `err`. It gives `TILE57_OK` when that went well, when it did not happen yet, and for each other kind of chart.

        The next call that needs the chart tries it again, but not after its rules failed. With more threads, a good tile for another thread clears the reason, and the error of the call that failed still has it. The host can also open a compositor without that chart, and tell the user which one is not there.
    }
    status TILE57_ERR_BADARG {CHART is NULL.}
    status TILE57_ERR_IO {The file is not there any more, or it changed since the open.}
    status TILE57_ERR_NOMEM {There was no memory for the rules.}
    status TILE57_ERR_RENDER {The rules or the drawing failed.}
    code c {
        tile57_error err;
        tile57_chart *chart = NULL;
        if (tile57_chart_open_tiles("US5MD1MC.000", &chart, &err) != TILE57_OK) return 1;
        if (tile57_chart_tiles_status(chart, &err) != TILE57_OK) fprintf(stderr, "%s\n", err.message);
        tile57_chart_close(chart);
    }
    see {tile57_chart_open_tiles tile57_compose_tile}
    zig {
        function {tile57.Chart.tilesError}
        errors tile57.Chart.tilesError {}
        synopsis {pub fn Chart.tilesError(self: *const Chart) ?pmtiles.Reader.Maker.Error}
        description {Null when the chart has no failure.}
        code {
            fn whyNoTiles(chart: *const tile57.Chart) void {
                if (chart.tilesError()) |e| std.debug.print("{s}\n", .{@errorName(e)});
            }
        }
    }
}

command tile57_set_tiles_memory {
    group c:Render
    synopsis {void tile57_set_tiles_memory(size_t bytes);}
    summary {Sets how much memory all charts from `tile57_chart_open_tiles` can have together.}
    description {
        The memory holds what the rules made for each chart, about 14 MB for a chart, and the tiles. Above BYTES, the charts that were not used for the longest time let it go. Their rules run again when a call needs them. Their tiles go last, because they are small.

        One view needs up to ten charts. With less memory than they take, their rules run again for each view, and it gets slow. On 139 charts of Maryland, the first view of Annapolis takes 1.0 s with 256 MB, 2.0 s with 128 MB, and 3.9 s with 64 MB (27 December 2026, Linux, 4 threads).

        A chart in use stays, so a call can take more for a moment. Not in BYTES is what the open read, about 0.3 MB for each open chart.

        The start value is 768 MB, and 256 MB on a system with 32 bits. A program can call it at any time. `tile57_trim_caches` lets all go at once.
    }
    code c {
        tile57_set_tiles_memory((size_t)256 << 20);
    }
    see {tile57_chart_open_tiles tile57_trim_caches}
    zig {
        function {tile57.setTilesMemory}
        errors tile57.setTilesMemory {}
        synopsis {pub fn setTilesMemory(bytes: usize) void}
        description {`tile57.tilesMemory()` gives the bytes that these charts have now.}
        code {
            fn smallDevice() void {
                tile57.setTilesMemory(256 << 20);
            }
        }
    }
}

command tile57_chart_open_cached_source {
    group c:Render
    synopsis {tile57_status tile57_chart_open_cached_source(const char *path, const uint8_t *cache, size_t len, tile57_chart **out, int *cache_status, tile57_error *err);}
    summary {Opens a source chart, faster with the bytes that a former open gave.}
    description {
        The call is `tile57_chart_open_source` with a cache of the parsed records. It reads the base file and each update at each open and compares them with the cache. A cache that does not match, that has damage, or that another build of the library made is not used, and the call reads the chart as usual.

        Give NULL and 0 at the first open. `tile57_chart_source_cache` gives the bytes. Give only bytes that this installation wrote: the check finds damage, and not a forgery. A native S-101 chart opens with no cache.
    }
    argument cache { summary {The bytes, or NULL. The call borrows them.} }
    argument cache_status { summary {Gets `TILE57_CACHE_DISABLED`, `TILE57_CACHE_MISS`, `TILE57_CACHE_HIT`, `TILE57_CACHE_STALE`, or `TILE57_CACHE_INVALID`. NULL is possible.} }
    status TILE57_ERR_BADARG {PATH or OUT is NULL, PATH is empty, or CACHE is NULL with a LEN of more than 0.}
    status TILE57_ERR_IO {The call cannot open PATH.}
    status TILE57_ERR_PARSE {The file is not a valid chart, or an update is missing or cannot be used.}
    status TILE57_ERR_UNSUPPORTED {The updates cancel the chart.}
    code c {
        tile57_chart *chart = NULL;
        int status = 0;
        if (tile57_chart_open_cached_source("US5MD1MC.000", NULL, 0, &chart, &status, NULL) != TILE57_OK) return 1;
        uint8_t *cache = NULL;
        size_t len = 0;
        if (status != TILE57_CACHE_HIT && tile57_chart_source_cache(chart, &cache, &len, NULL) == TILE57_OK) {
            fwrite(cache, 1, len, stdout);
            tile57_free(cache);
        }
        tile57_chart_close(chart);
    }
    see {tile57_chart_source_cache tile57_chart_open_source}
    zig {
        function {tile57.Chart.openCachedSource tile57.Chart.sourceCacheStatus}
        errors tile57.Chart.sourceCacheStatus {}
        errors tile57.Chart.openCachedSource {AccessDenied AntivirusInterference AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadPathName BadRecordLength Canceled ChartCancelled ConnectionResetByPeer DeviceBusy EndOfRecords FieldOutOfBounds FileBusy FileLocksUnsupported FileNotFound FileTooBig IncompleteUpdates InputOutput InvalidCache IsDir LockViolation MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NameTooLong NetworkNotFound NoDevice NoFeatures NoSpaceLeft NotADDR NotDir NotOpenForReading NotS101 OutOfMemory Overflow PathAlreadyExists PermissionDenied PipeBusy PortrayalFailed ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem ShortLeader SocketUnconnected StaleCache StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources TooManyAttributes Unexpected UnknownRUIN UpdateAsBase WouldBlock}
        synopsis {pub fn Chart.openCachedSource(io: std.Io, path: []const u8, cache: []const u8) !*Chart}
        synopsis {pub fn Chart.sourceCacheStatus(self: *const Chart) SourceCache.Status}
        code {
            fn openAgain(cache: []const u8) !*tile57.Chart {
                const chart = try tile57.Chart.openCachedSource(io, "US5MD1MC.000", cache);
                std.debug.print("{s}\n", .{@tagName(chart.sourceCacheStatus())});
                return chart;
            }
        }
    }
}

command tile57_chart_source_cache {
    group c:Render
    synopsis {tile57_status tile57_chart_source_cache(tile57_chart *chart, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the bytes that make the next open of a source chart faster.}
    description {
        CHART is from `tile57_chart_open_cached_source`. The host chooses the time of the call, for example after the first picture, and keeps the bytes in a private place. They have the records of the chart, and no portrayal and no setting.
    }
    returns {The bytes in `*out` and `*out_len`. Free them with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_UNSUPPORTED {The chart is an archive, a native S-101 chart, or a chart from `tile57_chart_open_source`.}
    see {tile57_chart_open_cached_source tile57_free}
    zig {
        function {tile57.Chart.sourceCacheBytes}
        errors tile57.Chart.sourceCacheBytes {CacheTooLarge ChartCancelled IncompleteUpdates OutOfMemory Unsupported}
        synopsis {pub fn Chart.sourceCacheBytes(self: *const Chart, a: std.mem.Allocator) ![]u8}
        code {
            fn save(chart: *tile57.Chart) !void {
                const bytes = try chart.sourceCacheBytes(gpa);
                defer gpa.free(bytes);
                try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = "US5MD1MC.cache", .data = bytes });
            }
        }
    }
}

command tile57_chart_frame {
    group c:Render
    synopsis {tile57_status tile57_chart_frame(tile57_chart *const *charts, size_t n, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, tile57_frame **out, tile57_error *err);}
    summary {Keeps one view, so that the host can paint a part of it again.}
    description {
        CHARTS has one chart, or several charts from `tile57_chart_open_source` with one edition of each cell. Several charts draw as one picture: the more detailed chart has the ground where the view reaches its scale.

        A frame has the finished drawing of the whole view, with the place of each label. It does not follow a change of the data, the settings, the palette, or the camera: make a new one. It stays valid when the charts are closed.
    }
    argument n { summary {The number of charts, 1 or more.} }
    argument m { summary {The mariner settings, or NULL for the defaults.} }
    returns {The frame in `*out`. Close it with `tile57_frame_close`.}
    status TILE57_ERR_BADARG {CHARTS, one of its charts, or OUT is NULL, N is 0, two charts are the same cell, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_PARSE {A tile of the archive cannot be read.}
    status TILE57_ERR_UNSUPPORTED {One of several charts is an archive.}
    status TILE57_ERR_RENDER {The rules or the render failed.}
    code c {
        tile57_chart *chart = NULL;
        if (tile57_chart_open_source("US5MD1MC.000", &chart, NULL) != TILE57_OK) return 1;
        tile57_frame *frame = NULL;
        if (tile57_chart_frame(&chart, 1, -76.48, 38.974, 15.0, 800, 600, NULL, &frame, NULL) == TILE57_OK) {
            uint8_t *rgba = NULL;
            size_t len = 0;
            if (tile57_frame_rgba(frame, 100, 100, 64, 64, &rgba, &len, NULL, NULL) == TILE57_OK) {
                fwrite(rgba, 1, len, stdout);
                tile57_free(rgba);
            }
            tile57_frame_close(frame);
        }
        tile57_chart_close(chart);
    }
    see {tile57_frame_rgba tile57_frame_close tile57_compose_frame tile57_chart_png}
    zig {
        function {tile57.Chart.retainView tile57.retainSources}
        errors tile57.Chart.retainView {AccessDenied AlreadyFinished BadBufferSize BadDirectory BadGzip BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        errors tile57.retainSources {AccessDenied AlreadyFinished BadBufferSize BadDirectory BadGzip BadRange BadTile DuplicateSource FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge Unsupported UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn Chart.retainView(self: *Chart, allocator: std.mem.Allocator, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings) !damage.Frame}
        synopsis {pub fn retainSources(allocator: std.mem.Allocator, charts: []const *Chart, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings) !damage.Frame}
        code {
            fn keep(charts: []const *tile57.Chart) !void {
                const m: tile57.Mariner = .{};
                var frame = try tile57.retainSources(gpa, charts, -76.48, 38.974, 15, 800, 600, .day, &m);
                defer frame.deinit();
            }
        }
    }
}

command tile57_frame_rgba {
    group c:Render
    synopsis {tile57_status tile57_frame_rgba(const tile57_frame *frame, uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint8_t **out, size_t *out_len, size_t *draws, tile57_error *err);}
    summary {Paints one rectangle of a frame.}
    description {
        The rectangle has its top left corner at X, Y, in pixels of the view. Its pixels are equal to the same pixels of the whole picture.
    }
    argument draws { summary {Gets the number of drawing operations in the rectangle. NULL is possible.} }
    returns {W * H * 4 bytes in `*out` and `*out_len`: RGBA with straight alpha, row by row. Free them with `tile57_free`.}
    status TILE57_ERR_BADARG {FRAME or OUT is NULL, or the rectangle is empty or not all in the frame.}
    see {tile57_chart_frame tile57_compose_frame}
    zig {
        function {tile57.render.damage.Frame.paintRect}
        errors tile57.render.damage.Frame.paintRect {InvalidView OutOfMemory UnfinishedFrame}
        synopsis {pub fn Frame.paintRect(self: *const Frame, a: Allocator, rect: Rect) !Patch}
        code {
            fn repair(frame: *const tile57.render.damage.Frame) !void {
                const patch = try frame.paintRect(gpa, .{ .x = 100, .y = 100, .w = 64, .h = 64 });
                defer gpa.free(patch.pixels);
            }
        }
    }
}

command tile57_frame_close {
    group c:Render
    synopsis {void tile57_frame_close(tile57_frame *frame);}
    summary {Closes a frame and frees its memory.}
    description {
        A NULL frame does nothing.
    }
    see {tile57_chart_frame tile57_compose_frame}
    zig {
        function {tile57.render.damage.Frame.deinit}
        errors tile57.render.damage.Frame.deinit {}
        synopsis {pub fn Frame.deinit(self: *Frame) void}
        code {
            fn close(frame: *tile57.render.damage.Frame) void {
                frame.deinit();
            }
        }
    }
}

command tile57_chart_open_bytes {
    group c:Render
    synopsis {tile57_status tile57_chart_open_bytes(const uint8_t *pmtiles, size_t len, tile57_chart **out, tile57_error *err);}
    summary {Opens a baked PMTiles archive from bytes in memory.}
    description {
        The call copies the bytes. The caller can free them after the call. Use it for the output of `tile57_bake_chart_bytes` before a file exists.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The bytes are not a valid archive.}
    see {tile57_chart_open tile57_bake_chart_bytes}
    zig {
        function {tile57.Chart.openBytes}
        errors tile57.Chart.openBytes {AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadRecordLength EndOfRecords FieldOutOfBounds InvalidArchive MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NoFeatures NotADDR NotS101 OutOfMemory ShortLeader SourceChart TooManyAttributes UnknownRUIN UpdateAsBase}
        synopsis {pub fn Chart.openBytes(bytes: []const u8, fmt: Format, rules_dir: ?[]const u8) !*Chart}
        description {FMT is `.pmtiles` for an archive, `.s57` for one source chart (S-57 or native S-101), or `.auto`. The call copies the bytes. Bytes have no folder, so a source chart is its base alone: `Chart.openFile` opens one with its updates. A source chart runs the portrayal at the open.}
        code {
            fn openFromBake() !void {
                const archive = (try tile57.bake.chartBytes("US5MD1MC.000", null)) orelse return;
                defer tile57.freeBytes(archive);
                var chart = try tile57.Chart.openBytes(archive, .pmtiles, null);
                defer chart.deinit();
            }
        }
    }
}

command tile57_chart_report {
    group c:Render
    synopsis {tile57_status tile57_chart_report(tile57_chart *chart, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Says which updates of its source are in a baked chart, and which are not and why, as JSON.}
    description {
        The bake writes the report in the metadata of the archive. The result is the object of `tile57_enc_report` with one chart. `source` is null and `complete` is false for an archive that does not say: an older bake, a raster chart, or the archive of another program.
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    code c {
        tile57_chart *chart = NULL;
        tile57_error err;
        uint8_t *json = NULL;
        size_t len = 0;
        if (tile57_chart_open("out/US5MD1MC/US5MD1MC.pmtiles", &chart, &err) != TILE57_OK) return 1;
        if (tile57_chart_report(chart, &json, &len, &err) == TILE57_OK) printf("%.*s\n", (int)len, json);
        tile57_free(json);
        tile57_chart_close(chart);
    }
    see {tile57_enc_report tile57_chart_get_info}
    zig {
        function {tile57.Chart.openFile tile57.Chart.report}
        errors tile57.Chart.openFile {AccessDenied AntivirusInterference AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadPathName BadRecordLength Canceled ConnectionResetByPeer DeviceBusy EndOfRecords FieldOutOfBounds FileBusy FileLocksUnsupported FileNotFound FileTooBig InputOutput InvalidArchive IoFailed IsDir LockViolation MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NameTooLong NetworkNotFound NoDevice NoFeatures NoSpaceLeft NotADDR NotDir NotFound NotOpenForReading NotS101 OutOfMemory PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem ShortLeader SocketUnconnected SourceChart StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources TooManyAttributes Unexpected UnknownRUIN UpdateAsBase WouldBlock}
        errors tile57.Chart.report {OutOfMemory}
        synopsis {pub fn Chart.openFile(io: std.Io, path: []const u8, rules_dir: ?[]const u8) !*Chart}
        synopsis {pub fn Chart.report(self: *Chart, a: std.mem.Allocator) !SetReport}
        description {`Chart.openFile` opens an archive, or a source chart of either format with the updates beside it. `report` is the same for both.}
        code {
            fn isComplete(arena: std.mem.Allocator) !bool {
                var chart = try tile57.Chart.openFile(io, "US5MD1MC.000", null);
                defer chart.deinit();
                return (try chart.report(arena)).complete();
            }
        }
    }
}

command tile57_chart_get_info {
    group c:Render
    synopsis {void tile57_chart_get_info(tile57_chart *chart, tile57_info *out);}
    summary {Fills a `tile57_info` with the fixed metadata of a chart.}
    description {
        The fields are:

        | Field | Description |
        |---|---|
        | `min_zoom`, `max_zoom` | The zoom range of the archive. |
        | `bands` | A bit mask of the navigational bands of the chart. |
        | `has_bounds`, `west`, `south`, `east`, `north` | The bounds. The four values are 0 when `has_bounds` is false. |
        | `has_anchor`, `anchor_lat`, `anchor_lon`, `anchor_zoom` | A start view. |
        | `tile_type` | The encoding of the tiles, a `tile57_tile_type`: `TILE57_TILE_TYPE_MVT` (1) or `TILE57_TILE_TYPE_MLT` (2). Give it to `tile57_style_template`. |
        | `native_scale` | The compilation scale (1:N) of the bake, or 0 when the archive does not state it. |
        | `is_raster` | True when the tiles are pictures (a baked RNC or imagery). A vector compositor must skip such an archive. |
        | `skipped_cells` | The count of cells that gave no chart. It is 0 for an archive. |
        | `outdated` | True for an archive of an older engine that can miss a danger, or have another depth than a bake of today. It still draws. Bake its source again, and tell the mariner until then. |
    }
    see {tile57_chart_scamin tile57_chart_coverage}
    zig {
        function {tile57.Chart.zoomRange tile57.Chart.bounds tile57.Chart.nativeScale tile57.Chart.tileType}
        errors tile57.Chart.zoomRange {}
        errors tile57.Chart.bounds {}
        errors tile57.Chart.nativeScale {}
        errors tile57.Chart.tileType {}
        synopsis {pub fn Chart.zoomRange(self: *Chart) struct { min: u8, max: u8 }}
        synopsis {pub fn Chart.bounds(self: *Chart) ?[4]f64}
        synopsis {pub fn Chart.anchor(self: *Chart) ?struct { lat: f64, lon: f64, zoom: f64 }}
        synopsis {pub fn Chart.bands(self: *Chart) u32}
        synopsis {pub fn Chart.nativeScale(self: *const Chart) i32}
        synopsis {pub fn Chart.tileType(self: *Chart) pmtiles.TileType}
        description {The fields of `tile57_info` are methods of the chart in Zig. Each method gives a value with no error.}
        code {
            fn info(chart: *tile57.Chart) void {
                const zr = chart.zoomRange();
                std.debug.print("zoom {d}..{d}, 1:{d}, {s}\n", .{ zr.min, zr.max, chart.nativeScale(), @tagName(chart.tileType()) });
                if (chart.bounds()) |b| std.debug.print("bounds {d} {d} {d} {d}\n", .{ b[0], b[1], b[2], b[3] });
            }
        }
    }
}

command tile57_chart_scamin {
    group c:Render
    synopsis {tile57_status tile57_chart_scamin(tile57_chart *chart, int32_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the distinct SCAMIN denominators of a chart, in ascending order.}
    description {
        The values come from the metadata of the archive. Give them to `tile57_style_build`, which makes one layer for each value with a fractional `minzoom`.
    }
    returns {`*out_len` values of `int32_t` in `*out`. Free `*out` with `tile57_free`. NULL and 0 when the chart has no SCAMIN value.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_NOMEM {An allocation failed.}
    see {tile57_style_build}
    zig {
        function {tile57.Chart.scamin}
        errors tile57.Chart.scamin {AccessDenied AntivirusInterference AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadPathName BadRecordLength Canceled ConnectionResetByPeer DeviceBusy EndOfRecords FieldOutOfBounds FileBusy FileLocksUnsupported FileNotFound FileTooBig InputOutput IsDir LockViolation MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NameTooLong NetworkNotFound NoDevice NoFeatures NoSpaceLeft NotADDR NotDir NotOpenForReading NotS101 OutOfMemory PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem ShortLeader SocketUnconnected StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources TooManyAttributes Unexpected UnknownRUIN UpdateAsBase WouldBlock}
        synopsis {pub fn Chart.scamin(self: *Chart) ![]u32}
        description {The call gives the distinct SCAMIN denominators of the chart. Free the slice with `tile57.freeBytes(std.mem.sliceAsBytes(values))`.}
        code {
            fn scamin(chart: *tile57.Chart) !void {
                const values = try chart.scamin();
                defer tile57.freeBytes(std.mem.sliceAsBytes(values));
                std.debug.print("{d} SCAMIN value(s)\n", .{values.len});
            }
        }
    }
}

command tile57_chart_languages {
    group c:Render
    synopsis {tile57_status tile57_chart_languages(tile57_chart *chart, const char *const **out, size_t *out_len, tile57_error *err);}
    summary {Gives the label languages that a chart states other than English, as ISO 639-2 codes.}
    description {
        The codes are in ascending order. Offer the mariner these codes for `tile57_mariner.preferred_language`. A code outside the set draws the portrayed name. On an S-57 chart, the one national name has the code `und`, and it answers each language.

        One allocation holds the array of pointers and the codes.
    }
    returns {`*out_len` NUL-terminated codes in `*out`. Free `*out` with `tile57_free`. NULL and 0 when the chart states no language.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_NOMEM {An allocation failed.}
    see {tile57_mariner_defaults}
    zig {
        function {tile57.Chart.languages}
        errors tile57.Chart.languages {OutOfMemory}
        synopsis {pub fn Chart.languages(self: *Chart) ![]const []const u8}
        description {The call gives the label languages of the chart other than English, as ISO 639-2 codes. The chart owns the result.}
        code {
            fn languages(chart: *tile57.Chart) !void {
                for (try chart.languages()) |code| std.debug.print("{s}\n", .{code});
            }
        }
    }
}

command tile57_chart_coverage {
    group c:Render
    synopsis {tile57_status tile57_chart_coverage(tile57_chart *chart, const tile57_coverage_cb *cb, tile57_error *err);}
    summary {Gives the M_COVR data coverage polygons of a chart through a callback.}
    description {
        The polygons come from the coverage that the bake put in the metadata (M_COVR with CATCOV=1). The callback `ring` runs once for each polygon, with its exterior ring as NPTS pairs of longitude and latitude. The array is valid only during the call. A chart with no coverage in its archive gives `TILE57_OK` and no call.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    see {tile57_chart_get_info}
    zig {
        function {tile57.Chart.coverage}
        errors tile57.Chart.coverage {}
        synopsis {pub fn Chart.coverage(self: *const Chart) ?[]const []const []const s57.LonLat}
        description {The call gives the M_COVR coverage of the chart: polygons of rings of points. The chart owns the result.}
        code {
            fn rings(chart: *tile57.Chart) void {
                const cov = chart.coverage() orelse return;
                for (cov) |poly| for (poly) |ring| std.debug.print("ring of {d} points\n", .{ring.len});
            }
        }
    }
}

command tile57_chart_tile {
    group c:Render
    synopsis {tile57_status tile57_chart_tile(tile57_chart *chart, uint8_t z, uint32_t x, uint32_t y, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the stored tile of a chart at (Z, X, Y), decompressed, with no composition.}
    description {
        The tile is MLT or MVT, as `tile57_info.tile_type` states. Use this call to write your own compositor.
    }
    returns {The tile in `*out` and `*out_len`. Free it with `tile57_free`. NULL and 0 when the archive has no tile there.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The archive has a bad form.}
    see {tile57_compose_tile}
    zig {
        function {tile57.Chart.pmtilesReader tile57.pmtiles.Reader.getTile}
        errors tile57.Chart.pmtilesReader {}
        errors tile57.pmtiles.Reader.getTile {AccessDenied BadDirectory BadGzip BadRange FileNotFound OutOfMemory PortrayalFailed ReadFailed SourceChanged TileGen TooLarge UnsupportedCompression}
        synopsis {pub fn Chart.pmtilesReader(self: *Chart) ?*pmtiles.Reader}
        synopsis {pub fn pmtiles.Reader.getTile(r: *Reader, gpa: Allocator, z: u8, x: u32, y: u32) !?[]u8}
        description {The reader of a chart gives the stored tiles of its archive, decompressed, with no composition.}
        code {
            fn storedTile(chart: *tile57.Chart) !void {
                const reader = chart.pmtilesReader() orelse return;
                const tile = (try reader.getTile(gpa, 14, 4711, 6263)) orelse return;
                defer gpa.free(tile);
                std.debug.print("{d} bytes\n", .{tile.len});
            }
        }
    }
}

command tile57_chart_query {
    group c:Render
    synopsis {tile57_status tile57_chart_query(tile57_chart *chart, double lon, double lat, double zoom, const tile57_mariner *m, const tile57_query_cb *cb, tile57_error *err);}
    summary {Finds the features at a point, for the cursor pick of S-52 (section 10.8).}
    description {
        The callback `feature` runs once for each feature at (LON, LAT): an area that holds the point, a line near the point, or a symbol whose mark covers the point. The pick follows the drawn mark of a buoy or a beacon. Each call gets the S-57 object class acronym, the attributes as JSON (acronym to value), and the name of the source chart. The pointers are valid only during the call.

        ZOOM is the zoom of the view. The call reads the tile at that zoom, so it gives the features that show at that zoom, and the tolerance follows the distance on the screen: 17 px. A line counts from its middle and not from its edge, however wide it is.

        M has the settings of the view. The call then gives only what the view shows: no feature that a setting hides, and no feature outside its dates. A feature counts when one part of it shows. With NULL, the call gives each feature at the scale of the view.
    }
    status TILE57_ERR_BADARG {CHART or CB is NULL, or M has a value out of range.}
    see {tile57_s57_report tile57_compose_query}
    zig {
        function {tile57.Chart.queryPoint}
        errors tile57.Chart.queryPoint {AccessDenied BadBufferSize BadDirectory BadGzip BadRange FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn Chart.queryPoint(self: *Chart, lon: f64, lat: f64, zoom: f64, settings: ?*const render.resolve.Settings, cb: *const render.query.QueryCb) !void}
        description {The S-52 cursor pick. `cb.feature` runs for each feature at the point, with the class, the S-57 attributes as JSON, and the name of the chart. With `settings`, only what a view with them shows.}
        code {
            fn onFeature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, s57: [*]const u8, s57_len: usize, cell: [*]const u8, cell_len: usize) callconv(.c) void {
                _ = ctx;
                std.debug.print("{s} in {s}: {s}\n", .{ cls[0..cls_len], cell[0..cell_len], s57[0..s57_len] });
            }

            fn pick(chart: *tile57.Chart) !void {
                const cb: tile57.render.query.QueryCb = .{ .ctx = null, .feature = &onFeature };
                try chart.queryPoint(-76.4725278, 38.9471111, 16, null, &cb);
            }
        }
    }
}

command tile57_chart_water {
    group c:Render
    synopsis {tile57_status tile57_chart_water(tile57_chart *chart, double lon, double lat, double zoom, double max_px, double bearing, float *out, size_t count, tile57_error *err);}
    summary {Gives how far the water of the chart goes from a point, in each direction.}
    description {
        For an effect that must stay on the water, such as the ripple of a touch. It fills `out[0..count]` with one distance for each direction, in the pixels of a view at `zoom`, as the pick counts them. The first direction is `bearing`, in degrees from north. The others follow clockwise around the whole circle.

        A distance is at most `max_px`, and at most 64. The water is that of the depth areas (`DEPARE`) and the dredged areas (`DRGARE`), less the land (`LNDARE`). 0 is a point on land, or a point with no chart. An end can lie on a pier or an island, with water again behind it.

        It is for a picture, and not for navigation: an area that falls dry counts as water, and rocks, wrecks, and depths do not count.
    }
    status TILE57_ERR_BADARG {An argument is NULL, or a number is not finite.}
    see {tile57_compose_water tile57_chart_query}
    zig {
        function {tile57.Chart.waterAround}
        errors tile57.Chart.waterAround {AccessDenied BadBufferSize BadDirectory BadGzip BadRange FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn Chart.waterAround(self: *Chart, lon: f64, lat: f64, zoom: f64, max_px: f64, bearing: f64, out: []f32) !void}
        description {Fills `out` with the distance that the water goes in each direction.}
        code {
            fn openWater(chart: *tile57.Chart) !bool {
                var far: [48]f32 = undefined;
                try chart.waterAround(-76.4725278, 38.9471111, 16, 52, 0, &far);
                return std.mem.min(f32, &far) == 52;
            }
        }
    }
}

command tile57_s57_report {
    group c:Render
    synopsis {tile57_status tile57_s57_report(const char *cls, size_t cls_len, const char *cell, size_t cell_len, const char *attrs, size_t attrs_len, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Makes the pick report of one feature from the class, the cell name, and the attribute JSON of a query callback.}
    description {
        The report is JSON:

        ```json
        {"title":"","subtitle":"","chip":"","notes":[],
         "rows":[{"label":"","value":"","depth":"","file":"","picture":""}],
         "footnote":"","empty":"none"}
        ```

        The title is the main fact of the object, such as the characteristic of a light or the range of a depth area. The call decodes the rows through the S-57 and S-101 catalogues. A value that no catalogue has stays as it is. The field `empty` is present only when the report has nothing to read.
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {ATTRS is not valid JSON.}
    see {tile57_chart_query tile57_aux_get}
    zig {
        function {tile57.formats.s57.decode.report}
        errors tile57.formats.s57.decode.report {OutOfMemory WriteFailed}
        synopsis {pub fn formats.s57.decode.report(alloc: std.mem.Allocator, cls: []const u8, cell: []const u8, s57_json: []const u8) ![]u8}
        description {The call turns one result of a pick into the JSON of a pick report, with the names of the attributes and their values in words. ALLOC gives the memory of the result.}
        code {
            fn buoyReport() !void {
                const json = try tile57.formats.s57.decode.report(gpa, "BOYLAT", "US5MD1MC", "{\"COLOUR\":\"4\",\"OBJNAM\":\"Lake Ogleton Buoy 7\"}");
                defer gpa.free(json);
                std.debug.print("{s}\n", .{json});
            }
        }
    }
}

command tile57_mariner_defaults {
    group c:Render
    synopsis {void tile57_mariner_defaults(tile57_mariner *m);}
    summary {Fills a `tile57_mariner` with the default display settings.}
    description {
        The depths, the water shades, the dangers, and the symbols have the start values of the S-101 Portrayal Catalogue: the safety contour and the safety depth are 30 m, the water has two shades, the boundaries are plain, and the dangers in shallow water are on. A host for smaller boats sets its own values.

        The `tile57_mariner` struct has the S-52 display settings of the mariner: the colour scheme, the contours and the safety depth, the depth unit, the display categories, the text groups, the boundary and point styles, the date, and the sizes. The view renders read it at each call, and `tile57_style_build` writes it into a style. Start from the defaults and change the fields that your user interface sets. `date_view` is an empty string, which means today.

        A field that a newer release adds goes at the end of the struct, and a value of 0 in it keeps the old behavior.
    }
    code c {
        tile57_mariner m;
        tile57_mariner_defaults(&m);
        m.scheme = TILE57_SCHEME_NIGHT;
        m.safety_contour = 5.0;
        m.depth_unit = TILE57_DEPTH_FEET;
    }
    see {tile57_chart_png tile57_style_build tile57_mariner_image_dim}
    zig {
        synopsis {pub const Mariner = style.mariner.Settings}
        description {`tile57.Mariner` is a struct with a default value for each field. `tile57.Mariner{}` has the defaults of `tile57_mariner_defaults`. The fields have the names of the fields of `tile57_mariner`, except `show_soundings`, a `?bool` for the C field `soundings`: null follows the category Other.}
        code {
            fn nightSettings() tile57.Mariner {
                var m: tile57.Mariner = .{};
                m.scheme = .night;
                m.safety_contour = 5;
                m.show_soundings = true;
                return m;
            }
        }
    }
}

command tile57_mariner_image_dim {
    group c:Render
    synopsis {float tile57_mariner_image_dim(const tile57_mariner *m);}
    summary {Gives the factor, from 0 to 1, to dim a picture below the chart for the colour scheme of the mariner.}
    description {
        Multiply the RGB of the picture by this factor. A daylight photograph at full brightness removes the dark adaptation that the dusk and night schemes protect.
    }
    returns {The dim factor.}
    see {tile57_raster_chart_tile tile57_mariner_defaults}
    zig {
        synopsis {pub fn Mariner.imageDim(self: Settings) f32}
        description {The method gives the dim factor for a raster image below the chart in the scheme of the settings.}
        code {
            fn dim() f32 {
                const m: tile57.Mariner = .{ .scheme = .dusk };
                return m.imageDim();
            }
        }
    }
}

command tile57_chart_png {
    group c:Render
    synopsis {tile57_status tile57_chart_png(tile57_chart *chart, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Renders a view of one chart as a PNG.}
    description {
        A view is a center (LON, LAT), a fractional ZOOM, and a size in pixels. The call replays the baked tiles through the S-52 pixel path. It makes one scene from each covering tile, and declutters the labels over the whole image. The settings that the mariner can change at run time apply at each call: the colour scheme, the safety contour, the display categories, SCAMIN, the text groups, and the size scale. The bake fixed the other parts of the portrayal.

        M NULL gives the default settings.
    }
    argument width { summary {1 to 16,384.} }
    argument height { summary {1 to 16,384.} }
    argument m { summary {The mariner settings, or NULL for the defaults.} }
    returns {The PNG in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_RENDER {The render failed.}
    code c {
        tile57_chart *chart = NULL;
        if (tile57_chart_open("out/US5MD1MC/US5MD1MC.pmtiles", &chart, NULL) != TILE57_OK) return 1;
        tile57_mariner m;
        tile57_mariner_defaults(&m);
        uint8_t *png = NULL;
        size_t len = 0;
        if (tile57_chart_png(chart, -76.48, 38.974, 15.0, 1600, 1200, &m, &png, &len, NULL) == TILE57_OK) {
            fwrite(png, 1, len, stdout);
            tile57_free(png);
        }
        tile57_chart_close(chart);
    }
    see {tile57_chart_pdf tile57_compose_png {tile57 png}}
    zig {
        function {tile57.Chart.renderView}
        errors tile57.Chart.renderView {AccessDenied BadBufferSize BadDirectory BadGzip BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn Chart.renderView(self: *Chart, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, output: render.pixel.Output, cb_table: ?*const render.cb_canvas.CCanvas) ![]u8}
        description {`renderView` with the output `.png` gives the bytes of a PNG. PALETTE is `.day`, `.dusk`, or `.night`. Free the bytes with `tile57.freeBytes`.}
        code {
            fn png(chart: *tile57.Chart) !void {
                const m: tile57.Mariner = .{};
                const bytes = try chart.renderView(-76.48, 38.974, 15, 800, 600, .day, &m, .png, null);
                defer tile57.freeBytes(bytes);
                try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = "view.png", .data = bytes });
            }
        }
    }
}

command tile57_chart_pdf {
    group c:Render
    synopsis {tile57_status tile57_chart_pdf(tile57_chart *chart, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Renders a view of one chart as a vector PDF of one page.}
    description {
        One pixel is one point (72 dpi). The engine sizes a symbol for a pixel of 1/96 inch, so a page printed at 75% has the symbols at their true size. The PDF has vector fills, strokes, and text as glyph outlines. The same input gives the same bytes. The arguments are those of `tile57_chart_png`.
    }
    returns {The PDF in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_chart_png tile57_compose_pdf {tile57 pdf}}
    zig {
        function {tile57.Chart.renderView}
        errors tile57.Chart.renderView {AccessDenied BadBufferSize BadDirectory BadGzip BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn Chart.renderView(self: *Chart, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, output: render.pixel.Output, cb_table: ?*const render.cb_canvas.CCanvas) ![]u8}
        description {`renderView` with the output `.pdf` gives the bytes of a vector PDF page, with one point for each pixel.}
        code {
            fn pdf(chart: *tile57.Chart) !void {
                const m: tile57.Mariner = .{};
                const bytes = try chart.renderView(-76.48, 38.974, 15, 792, 612, .dusk, &m, .pdf, null);
                defer tile57.freeBytes(bytes);
            }
        }
    }
}

command tile57_chart_canvas {
    group c:Render
    synopsis {tile57_status tile57_chart_canvas(tile57_chart *chart, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, const tile57_canvas_cb *canvas, tile57_error *err);}
    summary {Renders a view of one chart through a table of callbacks in pixel space.}
    description {
        The call paints the scene of `tile57_chart_png` through the callbacks of `tile57_canvas_cb`: `fill_path`, `stroke_path`, `fill_pattern`, and `draw_glyphs`. The geometry is in the pixels of the canvas, with y down. The colours are resolved for the palette, as `tile57_color` values (0xRRGGBBAA). The calls come in paint order. Each callback gets `ctx` back.

        The pointers that a callback gets are valid only during the call.
    }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_chart_surface tile57_compose_canvas}
    zig {
        function {tile57.Chart.renderView}
        errors tile57.Chart.renderView {AccessDenied BadBufferSize BadDirectory BadGzip BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn Chart.renderView(self: *Chart, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, output: render.pixel.Output, cb_table: ?*const render.cb_canvas.CCanvas) ![]u8}
        description {`renderView` with the output `.callback` draws the view through the callbacks of CB_TABLE, a `tile57.render.cb_canvas.CCanvas`: the same table as `tile57_canvas_cb` of C. It gives an empty slice.}
        code {
            fn canvas(chart: *tile57.Chart, table: *const tile57.render.cb_canvas.CCanvas) !void {
                const m: tile57.Mariner = .{};
                const out = try chart.renderView(-76.48, 38.974, 15, 800, 600, .day, &m, .callback, table);
                tile57.freeBytes(out);
            }
        }
    }
}

command tile57_chart_surface {
    group c:Render
    synopsis {tile57_status tile57_chart_surface(tile57_chart *chart, double lon, double lat, double zoom, double rotation_rad, uint32_t width, uint32_t height, const tile57_mariner *m, const tile57_surface_cb *surface, tile57_error *err);}
    summary {Renders a view of one chart as a stream of draw calls in world space, with the S-52 tags of each feature.}
    description {
        Area and line geometry is in web mercator, from 0 to 1, with y down. A point symbol and a text have a world anchor and a local outline in reference pixels. Each draw call gets a `tile57_feature`: the S-57 class, SCAMIN, the display priority, the display plane, the display category, and `paint_key`. A GPU host applies its own view transform and culls by SCAMIN at each frame.

        The calls come in S-52 paint order: areas, area patterns, lines, point symbols, soundings, then text, and by draw priority in each class. Draw them in that order. A host that puts the calls in batches must sort each batch by `paint_key` again. `docs/docs/api/render.md` gives the rules of the paint order.

        ROTATION_RAD is the view rotation in radians, clockwise. 0 is north up. The labels declutter in the frame of the screen. The callbacks `draw_sprite`, `draw_pattern`, and `draw_text_str` can be NULL: the engine then uses `draw_symbol`, a flat tint, and `draw_text`.
    }
    argument rotation_rad { summary {The view rotation in radians, clockwise. 0 is north up.} }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_chart_gpu_scene tile57_chart_tile_surface tile57_chart_labels tile57_compose_surface}
    zig {
        function {tile57.Chart.renderSurfaceView}
        errors tile57.Chart.renderSurfaceView {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge Unsupported UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn Chart.renderSurfaceView(self: *Chart, lon: f64, lat: f64, zoom: f64, rotation_rad: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void}
        description {The call portrays the view one time and calls the world-space callbacks of CB, a `tile57.render.vector.CSurface`: the same table as `tile57_surface_cb` of C.}
        code {
            fn surface(chart: *tile57.Chart, cb: *const tile57.render.vector.CSurface) !void {
                const m: tile57.Mariner = .{};
                try chart.renderSurfaceView(-76.48, 38.974, 15, 0, 800, 600, .day, &m, cb);
            }
        }
    }
}

command tile57_chart_gpu_scene {
    group c:Render
    synopsis {tile57_status tile57_chart_gpu_scene(tile57_chart *chart, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, double pixel_ratio, tile57_gpu_scene *out, tile57_error *err);}
    summary {Portrays a view into GPU buffers that are triangulated, in paint order, and split into ranges of one pipeline.}
    description {
        The `tile57_gpu_scene` has `vertices` and `indices` (the triangle buffers), `quads` (the sprite and SDF buffer, 6 vertices for each quad), `ranges`, and `patterns`. Upload the buffers and the two atlas textures (`tile57_bake_sprite_mln` and `tile57_bake_glyph_sdf`). Then draw the ranges in order. `tile57_gpu_batch` turns the ranges into draw calls.

        The whole view makes one scene, so the labels declutter across it. The call has no rotation argument. The geometry stays north up, and the host turns each offset that has `map_align` set by the view rotation.

        PIXEL_RATIO is the density of the display (1, or 2 for HiDPI). The UVs of the sprite quads index a sprite atlas that `tile57_bake_sprite_mln` bakes at the same ratio. 0 means 1.

        On `TILE57_OK` the caller owns the scene. Release it with `tile57_gpu_scene_free`. On a failure the call zeroes `*out`.
    }
    argument pixel_ratio { summary {The density of the display. Give the same value to `tile57_bake_sprite_mln`.} }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_gpu_scene_free tile57_gpu_batch tile57_abi_gpu_layout tile57_compose_gpu_scene}
    zig {
        function {tile57.Chart.renderGpuScene}
        errors tile57.Chart.renderGpuScene {AccessDenied BadBlock BadBufferSize BadDirectory BadGzip BadList BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge Unsupported UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn Chart.renderGpuScene(self: *Chart, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, pixel_ratio: f64) !*GpuScene}
        description {The call gives the geometry of the view, triangulated and in paint order, in `scene` of a `tile57.GpuScene`: vertices, indices, quads, and ranges. Draw the ranges in order, then call `deinit`.}
        code {
            fn gpuScene(chart: *tile57.Chart) !void {
                const m: tile57.Mariner = .{};
                var gs = try chart.renderGpuScene(-76.48, 38.974, 13.5, 1600, 1200, .day, &m, 2.0);
                defer gs.deinit();
                const s = gs.scene;
                std.debug.print("{d} vertices, {d} ranges\n", .{ s.vertices.len, s.ranges.len });
            }
        }
    }
}

command tile57_gpu_scene_free {
    group c:Render
    synopsis {void tile57_gpu_scene_free(tile57_gpu_scene *scene);}
    summary {Releases a GPU scene and zeroes the struct.}
    description {
        Each pointer of the scene is invalid after the call, so finish the upload first. The call accepts NULL and a scene that it already released.
    }
    see {tile57_chart_gpu_scene}
    zig {
        function {tile57.GpuScene.deinit}
        errors tile57.GpuScene.deinit {}
        synopsis {pub fn GpuScene.deinit(self: *GpuScene) void}
        description {The method frees a scene of `renderGpuScene`.}
        code {
            fn freeScene(gs: *tile57.GpuScene) void {
                gs.deinit();
            }
        }
    }
}

command tile57_gpu_batch {
    group c:Render
    synopsis {size_t tile57_gpu_batch(const tile57_gpu_range *ranges, size_t range_count, const tile57_gpu_batch_opts *opts, tile57_gpu_draw *out, size_t out_cap);}
    summary {Turns the ranges of a GPU scene into draw calls.}
    description {
        For each range, the call selects the pipeline (`tile57_gpu_pipeline`), the atlas, and the values of the uniform block, and joins a range to the draw before it where it can. OPTS has the state of the frame: `text_on`, `sound_on`, `exclude_opaque_tris`, `atlas_have`, and `halo`. A struct of zeros is not the default: it turns off text and soundings, and states no atlas.

        Give OUT NULL to get the count only. RANGE_COUNT is always a safe capacity, because draws only join. The call allocates nothing and does no GPU work.
    }
    returns {The count of draws in the batch. A count more than OUT_CAP means that OUT is too small: draw nothing from it.}
    see {tile57_chart_gpu_scene}
    zig {
        function {tile57.render.batch.batch}
        errors tile57.render.batch.batch {}
        synopsis {pub fn render.batch.batch(ranges: []const gpu.Range, opts: Opts, out: []Draw) usize}
        description {The call joins the ranges of a scene into draws, and gives the count of draws that it writes to OUT.}
        code {
            fn draws(gs: *tile57.GpuScene, out: []tile57.render.batch.Draw) usize {
                return tile57.render.batch.batch(gs.scene.ranges, .{}, out);
            }
        }
    }
}

command tile57_chart_tile_surface {
    group c:Render
    synopsis {tile57_status tile57_chart_tile_surface(tile57_chart *chart, uint8_t z, uint32_t x, uint32_t y, const tile57_mariner *m, const tile57_surface_cb *surface, tile57_error *err);}
    summary {Portrays one tile (Z, X, Y) through the callbacks of `tile57_surface_cb`.}
    description {
        A host can portray and tessellate each tile once, keep the geometry in a cache by chart and tile, and make the view from the cached tiles. The world coordinates and the tags are those of `tile57_chart_surface`. The labels declutter in the tile only. For labels across the tiles of a view, use `tile57_chart_labels`.

        The call has no rotation argument. The geometry stays north up, and the `align` argument of each mark tells the host when to turn it by the view rotation.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_chart_surface tile57_chart_labels tile57_render_mlt_tile}
    zig {
        function {tile57.Chart.renderSurfaceTile}
        errors tile57.Chart.renderSurfaceTile {AccessDenied BadBufferSize BadDirectory BadGzip BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge Unsupported UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn Chart.renderSurfaceTile(self: *Chart, z: u8, x: u32, y: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void}
        description {The call drives the callbacks of CB for one tile of the chart, for a host that keeps the geometry of each tile in a cache.}
        code {
            fn tileSurface(chart: *tile57.Chart, cb: *const tile57.render.vector.CSurface) !void {
                const m: tile57.Mariner = .{};
                try chart.renderSurfaceTile(14, 4711, 6263, .day, &m, cb);
            }
        }
    }
}

command tile57_render_mlt_tile {
    group c:Render
    synopsis {tile57_status tile57_render_mlt_tile(const uint8_t *mlt, size_t mlt_len, uint8_t z, uint32_t x, uint32_t y, const tile57_mariner *m, const tile57_surface_cb *surface, tile57_error *err);}
    summary {Portrays one MLT tile from bytes that the caller gives, with no chart open.}
    description {
        MLT is the decompressed bytes of the tile, and (Z, X, Y) places it. The draw calls and the declutter are those of `tile57_chart_tile_surface`. The call uses the colour profile and the symbols of the library. A tile that does not decode paints nothing, and the call gives `TILE57_OK`.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    see {tile57_chart_tile_surface tile57_compose_tile}
    zig {
        function {tile57.render.mltTile}
        errors tile57.render.mltTile {BadBufferSize ImageTooLarge NoSpaceLeft NoTessellator OutOfMemory TessellationFailed UseBuildInstead WriteFailed}
        synopsis {pub fn render.mltTile(bytes: []const u8, z: u8, x: u32, y: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void}
        description {The call portrays one MLT tile from its bytes to a world-space callback surface, with no chart open. Bytes that do not decode paint nothing.}
        code {
            fn drawTile(bytes: []const u8, cb: *const tile57.render.vector.CSurface) !void {
                const settings = tile57.render.resolve.Settings{};
                try tile57.render.mltTile(bytes, 14, 4680, 6260, .day, &settings, cb);
            }
        }
    }
}

command tile57_chart_labels {
    group c:Render
    synopsis {tile57_status tile57_chart_labels(tile57_chart *chart, double lon, double lat, double zoom, double rotation_rad, uint32_t width, uint32_t height, const tile57_mariner *m, const tile57_surface_cb *surface, tile57_error *err);}
    summary {Gives only the labels of a view, decluttered over the whole view, through the text callbacks of a surface.}
    description {
        Use this call with `tile57_chart_tile_surface`. The host draws the geometry and the symbols from its cache of tiles, then draws the text of this call last. The call uses `draw_text_str`, or `draw_text` when `draw_text_str` is NULL. It calls no other callback.

        The chart keeps the label candidates of each covering tile in a memo of a few hundred tiles. A later call over the same tiles portrays nothing again: it only resolves the candidates for the new center, zoom, and rotation. A change of the palette or of a mariner setting clears the memo. `tile57_chart_close` releases it.
    }
    argument rotation_rad { summary {The view rotation in radians, clockwise. The labels declutter in the frame of the screen.} }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The chart is a streaming ENC_ROOT. Bake it, then compose it.}
    see {tile57_chart_tile_surface tile57_compose_labels}
    zig {
        function {tile57.Chart.renderSurfaceLabels}
        errors tile57.Chart.renderSurfaceLabels {AccessDenied BadBufferSize BadDirectory BadGzip BadRange BadTile FileNotFound ImageTooLarge InvalidView NoSpaceLeft NoTessellator OutOfMemory PortrayalFailed ReadFailed SourceChanged TessellationFailed TileGen TooLarge Unsupported UnsupportedCompression UseBuildInstead WriteFailed}
        synopsis {pub fn Chart.renderSurfaceLabels(self: *Chart, lon: f64, lat: f64, zoom: f64, rotation_rad: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void}
        description {The call gives only the labels that stay after a declutter over the whole view, through the text callbacks of CB.}
        code {
            fn labels(chart: *tile57.Chart, cb: *const tile57.render.vector.CSurface) !void {
                const m: tile57.Mariner = .{};
                try chart.renderSurfaceLabels(-76.48, 38.974, 15, 0, 800, 600, .day, &m, cb);
            }
        }
    }
}

command tile57_chart_close {
    group c:Render
    synopsis {void tile57_chart_close(tile57_chart *chart);}
    summary {Releases a chart and its cached tiles.}
    description {
        Do not call it while a compositor or another thread can read the chart. Close each compositor of the chart first.
    }
    see {tile57_chart_open tile57_compose_close}
    zig {
        function {tile57.Chart.deinit}
        errors tile57.Chart.deinit {}
        synopsis {pub fn Chart.deinit(self: *Chart) void}
        description {The method frees the chart and its caches.}
        code {
            fn close(chart: *tile57.Chart) void {
                chart.deinit();
            }
        }
    }
}
