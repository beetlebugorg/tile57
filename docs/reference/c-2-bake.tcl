# The C API: the bake and the readers of ENC source data
# (include/tile57.h, section 3).

command tile57_inventory_open {
    group c:Bake
    synopsis {tile57_status tile57_inventory_open(const char *path, tile57_inventory **out, tile57_error *err);}
    summary {Lists the files below a path that look like charts, and what each file holds.}
    description {
        PATH is one file, or a folder that the call walks to the bottom. The extension selects the files to open: `.000` to `.999`, `.pmtiles`, `.mbtiles`, `.kap`, and `.bsb`. The call then reads each selected file. A dataset states its standard in its leading record, its cell name and edition in DSID, and its scale in the dataset parameters. A selected file that is not a chart gets the kind `TILE57_FILE_OTHER` and a reason.

        The call does not read a `.zip` file: `tile57_zip_inventory` does that. The handle holds no file open. Read the rows with `tile57_inventory_rows`, and release the handle with `tile57_inventory_close`.
    }
    argument path { summary {A file or a folder.} }
    argument out { summary {Gets the handle on `TILE57_OK`, and NULL on a failure.} }
    status TILE57_ERR_BADARG {PATH or OUT is NULL.}
    status TILE57_ERR_IO {The call cannot read PATH.}
    see {tile57_inventory_rows tile57_inventory_close tile57_enc_charts}
    zig {
        function {tile57.inventory.open}
        errors tile57.inventory.open {NotFound OutOfMemory}
        synopsis {pub fn inventory.open(io: std.Io, path: []const u8) !*Inventory}
        description {The call gives a handle with the field `rows`, one `inventory.Row` for each file. Release it with `Inventory.deinit`.}
        code {
            fn listFiles() !void {
                const inv = try tile57.inventory.open(io, "charts");
                defer inv.deinit();
                for (inv.rows) |row| std.debug.print("{s} {s}\n", .{ row.path, @tagName(row.kind) });
            }
        }
    }
}

command tile57_inventory_rows {
    group c:Bake
    synopsis {const tile57_inventory_row *tile57_inventory_rows(tile57_inventory *inv, size_t *out_n);}
    summary {Gives the rows of an inventory, in the order of the paths.}
    description {
        Each `tile57_inventory_row` has the path, the size in bytes, the kind (`tile57_file_kind`), the standard (`tile57_standard`), and, for a dataset, the cell name, the edition, the update, the issue date, the agency, the compilation scale, and the bounds. A field that the file does not state is an empty string or 0. The field `reason` gives the cause when a selected file does not open. The field `outdated` is true for a baked archive of an older engine that can miss a danger. Bake its source again. The field `incomplete` is true for a baked archive of a chart that lacks an update, or whose file was cut: `tile57_chart_report` gives the reason.

        The rows and their strings stay valid until `tile57_inventory_close`.
    }
    argument out_n { summary {Gets the count of rows. The count is 0 when the path holds no chart file.} }
    returns {A pointer to the first row. The handle owns the rows.}
    see {tile57_inventory_open tile57_inventory_close}
    zig {
        function {tile57.inventory.open}
        errors tile57.inventory.open {NotFound OutOfMemory}
        synopsis {pub fn inventory.open(io: std.Io, path: []const u8) !*Inventory}
        description {In Zig, the rows are the field `rows` of the handle: a slice of `inventory.Row`. A row has `bounds: ?[4]f64` in place of `has_bounds` and the four fields.}
        code {
            fn countRows() !usize {
                const inv = try tile57.inventory.open(io, "charts");
                defer inv.deinit();
                return inv.rows.len;
            }
        }
    }
}

command tile57_inventory_close {
    group c:Bake
    synopsis {void tile57_inventory_close(tile57_inventory *inv);}
    summary {Releases an inventory and its rows.}
    see {tile57_inventory_open}
    zig {
        function {tile57.Inventory.deinit}
        errors tile57.Inventory.deinit {}
        synopsis {pub fn Inventory.deinit(self: *Inventory) void}
        description {The method frees the inventory and its rows.}
        code {
            fn closeInventory(inv: *tile57.Inventory) void {
                inv.deinit();
            }
        }
    }
}

command tile57_enc_charts {
    group c:Bake
    synopsis {tile57_status tile57_enc_charts(const char *path, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the metadata of each S-57 chart of a chart file or of an ENC_ROOT, as JSON.}
    description {
        PATH is one chart (a `.000` file) or an ENC_ROOT folder. The call reads the update files `.001` and up of each chart from the folder of the chart, and applies those that follow the base. `update` is the last one that applied. `tile57_enc_report` names the others. The result is a JSON array with one object for each chart:

        ```json
        [{"name":"US5MD1MC","scale":12000,"edition":"13","update":"3",
          "issueDate":"20240105","agency":550,"bbox":[-76.5,38.9,-76.4,39.0]}]
        ```

        `name` is the stem of DSNM, and `scale` is CSCL of DSPM. `edition`, `update`, `issueDate`, and `agency` are EDTN, UPDN, ISDT, and AGEN of DSID, after the updates. The object has no `bbox` when no bounds parse.
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read PATH.}
    status TILE57_ERR_PARSE {No chart opens: each has a bad form or no features.}
    see {tile57_enc_report tile57_enc_features tile57_inventory_open {tile57 cells}}
    zig {
        function {tile57.Chart.openPath tile57.Chart.chartsJson}
        errors tile57.Chart.openPath {AccessDenied AntivirusInterference AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadPathName BadRecordLength Canceled ConnectionResetByPeer DeviceBusy EndOfRecords FieldOutOfBounds FileBusy FileLocksUnsupported FileNotFound FileTooBig InputOutput InvalidCell IsDir LockViolation MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NameTooLong NetworkNotFound NoDevice NoExtent NoFeatures NoSpaceLeft NotADDR NotDir NotFound NotInCatalogue NotOpenForReading NotS101 OpenFailed OutOfMemory PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem ShortLeader SocketUnconnected StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources TooManyAttributes Unexpected UnknownRUIN UpdateAsBase WouldBlock WrongCrc}
        errors tile57.Chart.chartsJson {AccessDenied AntivirusInterference AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadPathName BadRecordLength Canceled ConnectionResetByPeer DeviceBusy EndOfRecords FieldOutOfBounds FileBusy FileLocksUnsupported FileNotFound FileTooBig InputOutput IsDir LockViolation MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NameTooLong NetworkNotFound NoDevice NoFeatures NoSpaceLeft NotADDR NotDir NotOpenForReading NotS101 OutOfMemory PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem ShortLeader SocketUnconnected StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources TooManyAttributes Unexpected UnknownRUIN UpdateAsBase WouldBlock}
        synopsis {pub fn Chart.openPath(path: []const u8, rules_dir: ?[]const u8, pick_attrs: bool) !*Chart}
        synopsis {pub fn Chart.chartsJson(self: *Chart) !?[]u8}
        description {`Chart.openPath` opens one chart or a whole ENC_ROOT as a stream: it reads the bounds and the scale of each chart, and reads the bytes of a chart only when a call needs them. One chart is parsed at the open, and gives its error there. `chartsJson` gives the metadata of each chart, as a JSON array. Free the bytes with `tile57.freeBytes`.}
        code {
            fn listCharts() !void {
                var chart = try tile57.Chart.openPath("enc/ENC_ROOT", null, false);
                defer chart.deinit();
                if (try chart.chartsJson()) |json| {
                    defer tile57.freeBytes(json);
                    std.debug.print("{s}\n", .{json});
                }
            }
        }
    }
}

command tile57_enc_report {
    group c:Bake
    synopsis {tile57_status tile57_enc_report(const char *path, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Says which updates are in each source chart of a path, and which are not and why, as JSON.}
    description {
        PATH is one chart or an ENC_ROOT. A chart that lacks an update opens and draws as a complete one does. Ask for the report before you use a chart for navigation.

        ```json
        {"complete":false,
         "charts":[{"file":"US5MD1MC.000","name":"US5MD1MC","source":{
           "standard":"s57","looked":true,"applied":1,"update":1,
           "complete":false,"cancelled":false,"missingRecords":0,
           "unused":[{"file":"US5MD1MC.002","update":2,"reason":"missing",
                      "text":"the update is missing"},
                     {"file":"US5MD1MC.003","update":3,"reason":"gap",
                      "text":"an update before it is missing or did not apply"}]}}],
         "lost":[{"file":"US5MD1MD.000","text":"the chart has no feature records"}]}
        ```

        | Member | Description |
        |---|---|
        | `complete` | True when each chart opened, has each update that is there, and lacks no record. The same member of `source` is for one chart. |
        | `standard` | `s57` or `s101`. |
        | `looked` | False when nothing looked for updates: the chart comes from bytes alone. |
        | `applied` | The count of the update files in the chart. |
        | `update` | The number of the update that the chart is at. A re-issued base has the number of its last update. |
        | `cancelled` | True when the producer withdrew the chart with an update of edition 0. The features are the last ones that the chart had. |
        | `missingRecords` | The count of the records that the base states and does not have, in a file that is cut. |
        | `unused` | The updates that are not in the chart, by number. |
        | `lost` | The charts that did not open. |

        The reasons of an unused update are:

        | Reason | Description |
        |---|---|
        | `missing` | The file is not there, and a later one is. |
        | `gap` | An update before it is missing or did not apply. |
        | `in_base` | The base has this update already. This is no fault, and the chart is complete. |
        | `other_edition` | The update is for another edition of the chart. |
        | `other_chart` | The update is for a chart with another name. |
        | `other_factors` | The update has other coordinate factors than the base. |
        | `damaged` | The file does not read as an update of this chart. |
        | `unreadable` | The program cannot read the file. |
        | `wrong_crc` | The file does not agree with the CRC of the catalogue. |

        The call parses each chart.
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read PATH.}
    status TILE57_ERR_PARSE {PATH is one chart that has a bad form, or that has no features.}
    see {tile57_enc_report_bytes tile57_chart_report tile57_enc_charts}
    zig {
        function {tile57.Chart.report tile57.SetReport.json tile57.SetReport.complete}
        errors tile57.Chart.report {OutOfMemory}
        errors tile57.SetReport.json {OutOfMemory}
        errors tile57.SetReport.complete {}
        synopsis {pub fn Chart.report(self: *Chart, a: std.mem.Allocator) !SetReport}
        synopsis {pub fn SetReport.json(self: SetReport, a: std.mem.Allocator, all: bool) ![]u8}
        synopsis {pub fn SetReport.complete(self: SetReport) bool}
        description {`Chart.report` works for each open chart: a source chart, a set of `Chart.openPath`, and an archive. A `SetReport` has `charts`, each with a `tile57.source.Report`, and `lost`. Its strings are in the allocator, so give an arena. `json` gives the text of the C call, and with ALL false it leaves out the complete charts.}
        code {
            fn checkUpdates(arena: std.mem.Allocator) !void {
                var set = try tile57.Chart.openPath("enc/ENC_ROOT", null, false);
                defer set.deinit();
                const r = try set.report(arena);
                if (r.complete()) return;
                for (r.charts) |c| {
                    const src = c.source orelse continue;
                    for (src.unused) |u| std.debug.print("{s}: {s}\n", .{ u.file, u.reason.text() });
                }
                for (r.lost) |l| std.debug.print("{s}: {s}\n", .{ l.file, tile57.errorText(l.err) });
            }
        }
    }
}

command tile57_enc_report_bytes {
    group c:Bake
    synopsis {tile57_status tile57_enc_report_bytes(const uint8_t *base, size_t len, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the report of `tile57_enc_report` for the bytes of a `.000` file.}
    description {
        Bytes have no folder, so the call cannot find updates. `looked` and `complete` are false: the chart is the base alone, and it can have updates.
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The bytes are not a valid chart, or the chart has no features.}
    see {tile57_enc_report tile57_enc_features_bytes}
    zig {
        function {tile57.source.open tile57.source.Files.fromBytes tile57.source.Report.complete}
        errors tile57.source.open {AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadRecordLength EndOfRecords FieldOutOfBounds MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NoFeatures NotADDR NotS101 OutOfMemory ShortLeader TooManyAttributes UnknownRUIN UpdateAsBase}
        errors tile57.source.Files.fromBytes {OutOfMemory}
        errors tile57.source.Report.complete {}
        synopsis {pub fn source.open(gpa: Allocator, files: Files) !Opened}
        synopsis {pub fn source.Files.fromBytes(a: Allocator, name: []const u8, base: []const u8, updates: []const []const u8) !Files}
        synopsis {pub fn source.Report.complete(self: Report) bool}
        description {`source.open` gives the parsed chart and its `Report`. `source.Files` has the bytes of the base and of the updates. A caller that has the updates in memory gives them, and then `looked` is true. `source.read` takes the files from a folder.}
        code {
            fn openWithUpdates(base: []const u8, updates: []const []const u8) !void {
                const files = try tile57.source.Files.fromBytes(gpa, "US5MD1MC.000", base, updates);
                defer gpa.free(files.updates);
                var chart = try tile57.source.open(gpa, files);
                defer chart.cell.deinit();
                if (!chart.report.complete()) std.debug.print("at update {d}\n", .{chart.report.update});
            }
        }
    }
}

command tile57_enc_features {
    group c:Bake
    synopsis {tile57_status tile57_enc_features(const char *path, const char *classes, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the features of some S-57 object classes as a GeoJSON FeatureCollection.}
    description {
        PATH is one chart or an ENC_ROOT. CLASSES is a list of object class acronyms with commas, such as `DEPARE,DRGARE`. The geometry is in longitude and latitude: a Polygon has its largest ring first, a sounding is a MultiPoint with the depths, and a LineString or a Point is as the chart encodes it. The properties are `class` and each S-57 attribute of the feature (acronym to value).

        The properties also hold the feature links, in the names of the GDAL S-57 driver. `LNAM` is the long name of the feature: AGEN, FIDN and FIDS as 16 upper-case hex digits. `LNAM_REFS` is the list of the long names that the FFPT fields of the feature point to, in record order. `FFPT_RIND` is the list of the relationship indicators of these pointers: 1 is master, 2 is slave, and 3 is peer. A feature with no FFPT field has no `LNAM_REFS` and no `FFPT_RIND`. A feature with no geometry, such as `C_AGGR`, has a null geometry.

        The collection has a member `report`: the object of `tile57_enc_report`, with only the charts that are not complete or are cancelled. A chart that does not open is in its list `lost`. When no chart of PATH opens, the call fails.

        The call parses the charts and runs no portrayal. With an ENC_ROOT, the call reads each chart.
    }
    argument classes { summary {The object class acronyms, with commas.} }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`. NULL and 0 when no feature matches.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read PATH.}
    status TILE57_ERR_PARSE {No chart opens: each has a bad form or no features.}
    see {tile57_enc_features_bytes tile57_enc_objects {tile57 features}}
    zig {
        function {tile57.Chart.openPath tile57.Chart.featuresJson}
        errors tile57.Chart.openPath {AccessDenied AntivirusInterference AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadPathName BadRecordLength Canceled ConnectionResetByPeer DeviceBusy EndOfRecords FieldOutOfBounds FileBusy FileLocksUnsupported FileNotFound FileTooBig InputOutput InvalidCell IsDir LockViolation MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NameTooLong NetworkNotFound NoDevice NoExtent NoFeatures NoSpaceLeft NotADDR NotDir NotFound NotInCatalogue NotOpenForReading NotS101 OpenFailed OutOfMemory PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem ShortLeader SocketUnconnected StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources TooManyAttributes Unexpected UnknownRUIN UpdateAsBase WouldBlock WrongCrc}
        errors tile57.Chart.featuresJson {AccessDenied AntivirusInterference AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadPathName BadRecordLength Canceled ConnectionResetByPeer DeviceBusy EndOfRecords FieldOutOfBounds FileBusy FileLocksUnsupported FileNotFound FileTooBig InputOutput IsDir LockViolation MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NameTooLong NetworkNotFound NoDevice NoFeatures NoSpaceLeft NotADDR NotDir NotOpenForReading NotS101 OutOfMemory PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem ShortLeader SocketUnconnected StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources TooManyAttributes Unexpected UnknownRUIN UpdateAsBase WouldBlock}
        synopsis {pub fn Chart.openPath(path: []const u8, rules_dir: ?[]const u8, pick_attrs: bool) !*Chart}
        synopsis {pub fn Chart.featuresJson(self: *Chart, classes: []const u8) !?[]u8}
        description {`featuresJson` gives the features of the object classes of CLASSES (acronyms with commas) as GeoJSON. Free the bytes with `tile57.freeBytes`.}
        code {
            fn buoys() !void {
                var chart = try tile57.Chart.openPath("US5MD1MC.000", null, false);
                defer chart.deinit();
                const json = (try chart.featuresJson("BOYLAT,BOYCAR")) orelse return;
                defer tile57.freeBytes(json);
                std.debug.print("{d} bytes of GeoJSON\n", .{json.len});
            }
        }
    }
}

command tile57_enc_features_bytes {
    group c:Bake
    synopsis {tile57_status tile57_enc_features_bytes(const uint8_t *base, size_t len, const char *classes, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the features of some S-57 object classes from the bytes of a `.000` file.}
    description {
        This call is `tile57_enc_features` for bytes in memory, such as an entry of a zip file. It applies no update files, and the member `report` says so: `looked` is false.
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`. NULL and 0 when no feature matches.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The bytes are not a valid chart, or the chart has no features.}
    see {tile57_enc_features}
    zig {
        function {tile57.Chart.openCharts tile57.Chart.featuresJson}
        errors tile57.Chart.openCharts {AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadRecordLength EndOfRecords FieldOutOfBounds InvalidCell MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NoFeatures NotADDR NotFound NotS101 OutOfMemory ShortLeader TooManyAttributes UnknownRUIN UpdateAsBase}
        errors tile57.Chart.featuresJson {AccessDenied AntivirusInterference AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadPathName BadRecordLength Canceled ConnectionResetByPeer DeviceBusy EndOfRecords FieldOutOfBounds FileBusy FileLocksUnsupported FileNotFound FileTooBig InputOutput IsDir LockViolation MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NameTooLong NetworkNotFound NoDevice NoFeatures NoSpaceLeft NotADDR NotDir NotOpenForReading NotS101 OutOfMemory PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem ShortLeader SocketUnconnected StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources TooManyAttributes Unexpected UnknownRUIN UpdateAsBase WouldBlock}
        synopsis {pub fn Chart.openCharts(cells_in: []const ChartInput, rules_dir: ?[]const u8, pick_attrs: bool) !*Chart}
        synopsis {pub fn Chart.featuresJson(self: *Chart, classes: []const u8) !?[]u8}
        description {`Chart.openCharts` opens charts from bytes in memory. A `tile57.ChartInput` has the bytes of the base file, the bytes of each update, and the name of the chart.}
        code {
            fn featuresFromBytes(base: []const u8) !void {
                const cells = [_]tile57.ChartInput{.{ .base = base, .name = "US5MD1MC" }};
                var chart = try tile57.Chart.openCharts(&cells, null, false);
                defer chart.deinit();
                const json = (try chart.featuresJson("DEPARE")) orelse return;
                defer tile57.freeBytes(json);
            }
        }
    }
}

command tile57_enc_objects {
    group c:Bake
    synopsis {tile57_status tile57_enc_objects(const char *path, const char *classes, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives one place and the words of each object of some S-57 object classes, for a search.}
    description {
        PATH is one chart or an ENC_ROOT. CLASSES is a list of object class acronyms with commas, such as `LIGHTS,BOYLAT,WRECKS`. The result is a GeoJSON FeatureCollection with one Point for each object. The point of an area is inside the area, where its centred symbol stands. The point of a line is the middle of its longest part.

        The properties are:

        | Property | Value |
        |---|---|
        | `class` | The acronym of the object class. |
        | `name` | The name of the object in the chart (`OBJNAM`). It is there only when the chart has one. |
        | `title` | The title of `tile57_s57_report`, such as `Q G 1s` for a light. |
        | `subtitle` | The subtitle of `tile57_s57_report`. It is there only when there is one. |
        | `notes` | The list of the notes of the chart, as text. |

        Soundings (`SOUNDG`) and features with no geometry, such as `C_AGGR`, are left out. The member `report` is that of `tile57_enc_features`. For the shape and all attributes of a feature, use `tile57_enc_features`.

        The call parses the charts and runs no portrayal. With an ENC_ROOT, the call reads each chart.
    }
    argument classes { summary {The object class acronyms, with commas.} }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`. NULL and 0 when no feature matches.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read PATH.}
    status TILE57_ERR_PARSE {No chart opens: each has a bad form or no features.}
    see {tile57_enc_objects_bytes tile57_enc_features {tile57 objects}}
    zig {
        function {tile57.Chart.openPath tile57.Chart.objectsJson}
        errors tile57.Chart.openPath {AccessDenied AntivirusInterference AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadPathName BadRecordLength Canceled ConnectionResetByPeer DeviceBusy EndOfRecords FieldOutOfBounds FileBusy FileLocksUnsupported FileNotFound FileTooBig InputOutput InvalidCell IsDir LockViolation MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NameTooLong NetworkNotFound NoDevice NoExtent NoFeatures NoSpaceLeft NotADDR NotDir NotFound NotInCatalogue NotOpenForReading NotS101 OpenFailed OutOfMemory PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem ShortLeader SocketUnconnected StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources TooManyAttributes Unexpected UnknownRUIN UpdateAsBase WouldBlock WrongCrc}
        errors tile57.Chart.objectsJson {AccessDenied AntivirusInterference AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadPathName BadRecordLength Canceled ConnectionResetByPeer DeviceBusy EndOfRecords FieldOutOfBounds FileBusy FileLocksUnsupported FileNotFound FileTooBig InputOutput IsDir LockViolation MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NameTooLong NetworkNotFound NoDevice NoFeatures NoSpaceLeft NotADDR NotDir NotOpenForReading NotS101 OutOfMemory PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem ShortLeader SocketUnconnected StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources TooManyAttributes Unexpected UnknownRUIN UpdateAsBase WouldBlock}
        synopsis {pub fn Chart.openPath(path: []const u8, rules_dir: ?[]const u8, pick_attrs: bool) !*Chart}
        synopsis {pub fn Chart.objectsJson(self: *Chart, classes: []const u8) !?[]u8}
        description {`objectsJson` gives one point and the words of each object of CLASSES (acronyms with commas) as GeoJSON. Free the bytes with `tile57.freeBytes`.}
        code {
            fn lights() !void {
                var chart = try tile57.Chart.openPath("US5MD1MC.000", null, false);
                defer chart.deinit();
                const json = (try chart.objectsJson("LIGHTS,BOYLAT")) orelse return;
                defer tile57.freeBytes(json);
                std.debug.print("{d} bytes of GeoJSON\n", .{json.len});
            }
        }
    }
}

command tile57_enc_objects_bytes {
    group c:Bake
    synopsis {tile57_status tile57_enc_objects_bytes(const uint8_t *base, size_t len, const char *classes, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives one place and the words of each object of some S-57 object classes from the bytes of a `.000` file.}
    description {
        This call is `tile57_enc_objects` for bytes in memory, such as an entry of a zip file. It applies no update files, and the member `report` says so: `looked` is false.
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`. NULL and 0 when no feature matches.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The bytes are not a valid chart, or the chart has no features.}
    see {tile57_enc_objects}
    zig {
        function {tile57.Chart.openCharts tile57.Chart.objectsJson}
        errors tile57.Chart.openCharts {AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadRecordLength EndOfRecords FieldOutOfBounds InvalidCell MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NoFeatures NotADDR NotFound NotS101 OutOfMemory ShortLeader TooManyAttributes UnknownRUIN UpdateAsBase}
        errors tile57.Chart.objectsJson {AccessDenied AntivirusInterference AttrTooDeep BadAsciiDigit BadAsciiInt BadFeatureRecord BadLeader BadPathName BadRecordLength Canceled ConnectionResetByPeer DeviceBusy EndOfRecords FieldOutOfBounds FileBusy FileLocksUnsupported FileNotFound FileTooBig InputOutput IsDir LockViolation MissingField MissingFieldTerminator ModifyMissingFeature ModifyMissingSpatial NameTooLong NetworkNotFound NoDevice NoFeatures NoSpaceLeft NotADDR NotDir NotOpenForReading NotS101 OutOfMemory PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem ShortLeader SocketUnconnected StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources TooManyAttributes Unexpected UnknownRUIN UpdateAsBase WouldBlock}
        synopsis {pub fn Chart.openCharts(cells_in: []const ChartInput, rules_dir: ?[]const u8, pick_attrs: bool) !*Chart}
        synopsis {pub fn Chart.objectsJson(self: *Chart, classes: []const u8) !?[]u8}
        description {`Chart.openCharts` opens charts from bytes in memory. A `tile57.ChartInput` has the bytes of the base file, the bytes of each update, and the name of the chart.}
        code {
            fn objectsFromBytes(base: []const u8) !void {
                const cells = [_]tile57.ChartInput{.{ .base = base, .name = "US5MD1MC" }};
                var chart = try tile57.Chart.openCharts(&cells, null, false);
                defer chart.deinit();
                const json = (try chart.objectsJson("DEPARE")) orelse return;
                defer tile57.freeBytes(json);
            }
        }
    }
}

command tile57_enc_catalog {
    group c:Bake
    synopsis {tile57_status tile57_enc_catalog(const uint8_t *catalog_031, size_t len, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Decodes the catalogue `CATALOG.031` of an exchange set into a JSON array of its CATD entries.}
    description {
        Each object of the array has `file`, `longName`, `impl`, and `bbox`:

        ```json
        [{"file":"US5MD1MC/US5MD1MC.000","longName":"Annapolis Harbor",
          "impl":"BIN","bbox":[-76.5,38.9,-76.4,39.0]}]
        ```

        `file` is the recorded path with `/` as the separator. `longName` is LFIL, or an empty string. `impl` is `BIN`, `ASC`, or `TXT`. An entry has no `bbox` when one of SLAT, WLON, NLAT, and ELON is absent, as in an entry of a text file.
    }
    argument catalog_031 { summary {The bytes of the file `CATALOG.031`.} }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`. NULL and 0 when the file has no CATD record.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The bytes are not a valid catalogue.}
    see {{tile57 catalog}}
    zig {
        function {tile57.formats.s57.parseCatalog}
        errors tile57.formats.s57.parseCatalog {}
        synopsis {pub fn formats.s57.parseCatalog(a: Allocator, bytes: []const u8) ?[]CatalogEntry}
        description {`parseCatalog` reads the bytes of a `CATALOG.031` file. It gives null when the bytes are not a catalogue. Each `CatalogEntry` has the fields `stem`, `path`, `long_name`, `impl`, `bbox`, and `is_cell`. Use an arena: the entries and their texts come from A.}
        code {
            fn catalogue(bytes: []const u8) void {
                var arena = std.heap.ArenaAllocator.init(gpa);
                defer arena.deinit();
                const entries = tile57.formats.s57.parseCatalog(arena.allocator(), bytes) orelse return;
                for (entries) |e| if (e.is_cell) std.debug.print("{s}\n", .{e.path});
            }
        }
    }
}

command tile57_bake_chart_bytes {
    group c:Bake
    synopsis {tile57_status tile57_bake_chart_bytes(const char *path, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Bakes one chart and its updates to the bytes of a PMTiles archive.}
    description {
        The call reads the `.000` file at PATH and its update files, and bakes the tiles of the zoom range of its navigational band. An update that does not apply is not in the archive, and `tile57_chart_report` names it. It writes no file. Open the bytes with `tile57_chart_open_bytes`, or write them to a file.
    }
    returns {The archive in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read PATH.}
    status TILE57_ERR_PARSE {The chart has a bad form, it has no features, or it gives no tile, such as a chart outside of the world.}
    status TILE57_ERR_RENDER {The generation of a tile failed.}
    see {tile57_bake_charts tile57_chart_open_bytes}
    zig {
        function {tile57.bake.chartBytes}
        errors tile57.bake.chartBytes {anyerror}
        synopsis {pub fn bake.chartBytes(cell_path: []const u8, rules_dir: ?[]const u8) !?[]u8}
        description {The call bakes one `.000` file and its updates to the bytes of an archive. A chart that gives no tile is an error. Free the bytes with `tile57.freeBytes`.}
        code {
            fn bakeOne() !void {
                const archive = (try tile57.bake.chartBytes("US5MD1MC.000", null)) orelse return;
                defer tile57.freeBytes(archive);
                var chart = try tile57.Chart.openBytes(archive, .pmtiles, null);
                defer chart.deinit();
            }
        }
    }
}

command tile57_bake_charts {
    group c:Bake
    synopsis {tile57_status tile57_bake_charts(const char *const *paths, size_t n, uint32_t workers, uint8_t **out_bytes, size_t *out_lens, size_t *out_baked, tile57_error *err);}
    summary {Bakes N charts to the bytes of N PMTiles archives, in parallel.}
    description {
        The call writes no file. The caller allocates `out_bytes` and `out_lens`, each with N elements. `out_bytes[i]` and `out_lens[i]` get the archive of chart I, or NULL and 0 when chart I gives no tiles. Free each archive with `tile57_free`.

        WORKERS is the count of threads. Each thread holds the full working set of one chart, so WORKERS limits the memory. Give a small count. The call runs `tile57_warmup` first.
    }
    argument workers { summary {The count of threads. It limits the memory.} }
    argument out_baked { summary {Gets the count of charts that give bytes. NULL to ignore.} }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_NOMEM {An allocation failed.}
    see {tile57_bake_chart_bytes tile57_bake_files}
    zig {
        function {tile57.bake.chartsParallel}
        errors tile57.bake.chartsParallel {}
        synopsis {pub fn bake.chartsParallel(paths: []const []const u8, rules_dir: ?[]const u8, workers: usize, out: []?[]u8) void}
        description {The call bakes N charts on WORKERS threads. `out[i]` gets the archive of `paths[i]`, or null. The call gives no error: a chart that fails gives null. Free each archive with `tile57.freeBytes`.}
        code {
            fn bakeTwo() void {
                const paths = [_][]const u8{ "A/A.000", "B/B.000" };
                var out: [2]?[]u8 = .{ null, null };
                tile57.bake.chartsParallel(&paths, null, 2, &out);
                for (out) |o| if (o) |bytes| tile57.freeBytes(bytes);
            }
        }
    }
}

command tile57_bake_tree {
    group c:Bake
    synopsis {tile57_status tile57_bake_tree(const char *in_dir, const char *out_dir, uint32_t workers, tile57_bake_progress progress, void *progress_ctx, uint32_t *out_baked, tile57_error *err);}
    summary {Bakes each S-57 chart of a folder to an archive at the same relative path below an output folder.}
    description {
        The call finds each `*.000` file below IN_DIR. It bakes `IN_DIR/d1/US4CT1AA.000` to `OUT_DIR/d1/US4CT1AA.pmtiles`, and writes a file `US4CT1AA.pmtiles.sha` with a hash of the content. It makes the folders below OUT_DIR. It writes and frees each archive in turn, so the memory grows with WORKERS and not with the count of charts.

        The bake is incremental. The call skips a chart when its archive is as new as the `.000` file and each update file of the chart. For a source file, both the time of the file and the time at which it came onto the disk count, so an update with an old file time is not skipped. A second run over a tree with no change bakes nothing and gives `TILE57_OK`.

        The progress callback `bool (*)(void *ctx, uint32_t done, uint32_t total)` runs after each chart, from the worker threads, so it must be thread-safe. It gives false to stop the bake. The charts in progress then finish, and no new chart starts. A stopped bake gives `TILE57_OK`. Each archive that it wrote is complete, so a later run continues the work.
    }
    argument out_dir { summary {The cache folder of the caller. The caller owns its place and its layout.} }
    argument workers { summary {The count of threads. It limits the memory.} }
    argument progress { summary {A callback after each chart, or NULL.} }
    argument out_baked { summary {Gets the count of charts that this run bakes. NULL to ignore.} }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read IN_DIR.}
    see {tile57_bake_zip tile57_bake_files tile57_compose_tree {tile57 bake}}
    zig {
        function {tile57.bake.tree}
        errors tile57.bake.tree {AccessDenied BadPathName Canceled FileNotFound NameTooLong NetworkNotFound NoDevice NotDir OutOfMemory PermissionDenied ProcessFdQuotaExceeded SymLinkLoop SystemFdQuotaExceeded SystemResources Unexpected}
        synopsis {pub fn bake.tree(io: std.Io, in_dir: []const u8, out_dir: []const u8, rules_dir: ?[]const u8, workers: usize, progress: BakeProgress, progress_ctx: ?*anyopaque, label: BakeLabel) !usize}
        description {The call bakes each `*.000` file below IN_DIR to the same relative path below OUT_DIR. It skips a chart whose archive is at least as new as the chart and its updates, and gives the count of charts that this run bakes. PROGRESS and LABEL can be null.}
        code {
            fn bakeRoot() !void {
                const n = try tile57.bake.tree(io, "enc", "baked", null, 2, null, null, null);
                std.debug.print("baked {d} chart(s)\n", .{n});
            }
        }
    }
}

command tile57_bake_zip {
    group c:Bake
    synopsis {tile57_status tile57_bake_zip(const char *zip_path, const char *out_dir, uint32_t workers, tile57_bake_progress progress, void *progress_ctx, uint32_t *out_baked, tile57_error *err);}
    summary {Bakes each S-57 chart of a zip file of an exchange set, with no copy of the source on the disk.}
    description {
        The call inflates each chart when its turn comes, bakes it, and frees it. It writes no file of the source.

        An output path follows the path of the entry below the folder that holds all the charts of the archive. For example, NOAA's `All_ENCs.zip` puts each chart below `ENC_ROOT/`, and an OUT_DIR of `lib/` gets `lib/US5MD12M/US5MD12M.pmtiles`. A chart that has a folder alone gets a folder with its name.

        WORKERS, PROGRESS, and OUT_BAKED are as for `tile57_bake_tree`. An archive with no `.000` entry gives `TILE57_OK` with 0 charts. To name each finished chart, use `tile57_bake_zip_charts`.
    }
    argument workers { summary {The count of threads. It limits the memory.} }
    argument out_baked { summary {Gets the count of charts that the call writes. NULL to ignore.} }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read the archive or write the output.}
    status TILE57_ERR_PARSE {The archive has a bad form.}
    see {tile57_bake_tree tile57_bake_zip_charts tile57_zip_list}
    zig {
        function {tile57.bake.zip}
        errors tile57.bake.zip {AccessDenied AntivirusInterference ArchiveTooLarge BadCentralDirectory BadLocalHeader BadPathName Canceled ChecksumMismatch ConnectionResetByPeer DeviceBusy DuplicateName EndOfStream EntryTooLarge FileBusy FileLocksUnsupported FileNotFound FileTooBig HeaderMismatch InputOutput IsDir LockViolation NameTooLong NetworkNotFound NoDevice NoSpaceLeft NotDir NotOpenForReading OutOfMemory OverlappingEntries PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem SocketUnconnected Streaming SymLinkLoop SystemFdQuotaExceeded SystemResources Unexpected Unseekable UnsupportedCompressionMethod WouldBlock Zip64CentralDirectoryOffsetMismatch Zip64CentralDirectorySizeMismatch Zip64RecordCountTotalMismatch ZipBadCd64Size ZipBadCdOffset ZipBadEndRecord64Sig ZipBadExtraFieldSize ZipBadLocatorSig ZipCdOversized ZipCdUndersized ZipDiskRecordCountTooLarge ZipEncryptionUnsupported ZipEndRecord64SizeTooSmall ZipEndRecord64UnhandledExtraData ZipInvalid ZipMultiDiskUnsupported ZipNoEndRecord ZipTruncated ZipUnsupportedVersion ZipUnsupportedZip64DiskCount}
        synopsis {pub fn bake.zip(io: std.Io, zip_path: []const u8, out_dir: []const u8, rules_dir: ?[]const u8, workers: usize, progress: BakeProgress, progress_ctx: ?*anyopaque, label: BakeLabel) !usize}
        description {The call bakes each chart of the exchange set in the .zip to an archive below OUT_DIR, and gives the count of charts that it bakes. PROGRESS and LABEL can be null.}
        code {
            fn bakeSet() !void {
                const n = try tile57.bake.zip(io, "ENC.zip", "baked", null, 2, null, null, null);
                std.debug.print("baked {d} chart(s)\n", .{n});
            }
        }
    }
}

command tile57_bake_files {
    group c:Bake
    synopsis {tile57_status tile57_bake_files(const char *const *in_paths, const char *const *out_paths, size_t n, uint32_t workers, tile57_bake_progress progress, tile57_bake_label label, void *progress_ctx, uint32_t *out_baked, tile57_error *err);}
    summary {Bakes `in_paths[i]` to `out_paths[i]` for N charts, in parallel.}
    description {
        The caller gives the list and its order. A host that wants a useful partial bake puts the charts of small scale first: an overview and a coastal chart cover a whole passage.

        The folder of each output must exist. Each output gets a file `.sha` with a hash of its content. The call frees each archive after its write.

        The label callback `void (*)(void *ctx, uint32_t index)` names a finished chart by its index in IN_PATHS. It runs from the worker threads, in no order, so it must be thread-safe. It gets the same context as PROGRESS. PROGRESS can stop the bake, as for `tile57_bake_tree`.

        The call does not skip a chart that has an archive. The caller decides what to bake.
    }
    argument label { summary {A callback for each finished chart, with its index, or NULL.} }
    argument out_baked { summary {Gets the count of charts that the call writes. NULL to ignore.} }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot write an output.}
    status TILE57_ERR_NOMEM {An allocation failed.}
    see {tile57_bake_tree tile57_bake_rasters tile57_bake_zip_charts}
    zig {
        function {tile57.bake.chartsToFiles}
        errors tile57.bake.chartsToFiles {}
        synopsis {pub fn bake.chartsToFiles(io: std.Io, in_paths: []const []const u8, out_paths: []const []const u8, rules_dir: ?[]const u8, workers: usize, progress: BakeProgress, progress_ctx: ?*anyopaque, label: BakeLabel, opts: BakeOptions) usize}
        description {The call bakes `in_paths[i]` to the file `out_paths[i]`, and gives the count of files that it writes. With `opts.aux` true (the default), it also writes the text and picture files of each chart. With `opts.feature_links` true, the tiles hold the `LNAM` and `LNAM_REFS` properties of each feature.}
        code {
            fn bakeList() void {
                const in_paths = [_][]const u8{"enc/US5MD1MC/US5MD1MC.000"};
                const out_paths = [_][]const u8{"baked/US5MD1MC/US5MD1MC.pmtiles"};
                const n = tile57.bake.chartsToFiles(io, &in_paths, &out_paths, null, 1, null, null, null, .{});
                std.debug.print("{d} file(s)\n", .{n});
            }
        }
    }
}

command tile57_bake_options_defaults {
    group c:Bake
    synopsis {tile57_status tile57_bake_options_defaults(tile57_bake_options *out, tile57_error *err);}
    summary {Fills a `tile57_bake_options` with the default options.}
    description {
        `tile57_bake_options` is a POD struct that the caller owns. It has two fields:

        - `aux`: write the text and picture files of each chart beside its archive. The default is true.
        - `feature_links`: write the S-57 feature links into the tile properties. `LNAM` is the long name of the feature. `LNAM_REFS` is the long names that its FFPT fields point to, with commas. The default is false.

        Fill the struct with this call, then change the fields you need.
    }
    status TILE57_ERR_BADARG {OUT is NULL.}
    see {tile57_bake_files_with tile57_bake_zip_charts_with}
    zig {
        synopsis {pub const bake.Options = struct { aux: bool = true, feature_links: bool = false }}
        description {`tile57.bake.Options` has the same fields, with the same defaults. `.{}` gives the defaults.}
        code {
            fn links() tile57.bake.Options {
                return .{ .feature_links = true };
            }
        }
    }
}

command tile57_bake_files_with {
    group c:Bake
    synopsis {tile57_status tile57_bake_files_with(const char *const *in_paths, const char *const *out_paths, size_t n, uint32_t workers, const tile57_bake_options *opts, tile57_bake_progress progress, tile57_bake_label label, void *progress_ctx, uint32_t *out_baked, tile57_error *err);}
    summary {Is `tile57_bake_files` with the bake options.}
    description {
        OPTS is NULL for the default options. The other arguments are as for `tile57_bake_files`.
    }
    argument opts { summary {The bake options, or NULL.} }
    argument out_baked { summary {Gets the count of charts that the call writes. NULL to ignore.} }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot write an output.}
    status TILE57_ERR_NOMEM {An allocation failed.}
    see {tile57_bake_files tile57_bake_options_defaults}
    zig {
        function {tile57.bake.chartsToFiles}
        errors tile57.bake.chartsToFiles {}
        synopsis {pub fn bake.chartsToFiles(io: std.Io, in_paths: []const []const u8, out_paths: []const []const u8, rules_dir: ?[]const u8, workers: usize, progress: BakeProgress, progress_ctx: ?*anyopaque, label: BakeLabel, opts: BakeOptions) usize}
        description {The last argument is the bake options.}
        code {
            fn bakeLinks() void {
                const in_paths = [_][]const u8{"enc/US5MD1MC/US5MD1MC.000"};
                const out_paths = [_][]const u8{"baked/US5MD1MC/US5MD1MC.pmtiles"};
                _ = tile57.bake.chartsToFiles(io, &in_paths, &out_paths, null, 1, null, null, null, .{ .feature_links = true });
            }
        }
    }
}

command tile57_bake_zip_charts_with {
    group c:Bake
    synopsis {tile57_status tile57_bake_zip_charts_with(const char *zip_path, const char *const *names, const char *const *out_paths, size_t n, uint32_t workers, const tile57_bake_options *opts, tile57_bake_progress progress, tile57_bake_label label, void *progress_ctx, uint32_t *out_baked, tile57_error *err);}
    summary {Is `tile57_bake_zip_charts` with the bake options.}
    description {
        OPTS is NULL for the default options. The other arguments are as for `tile57_bake_zip_charts`.
    }
    argument opts { summary {The bake options, or NULL.} }
    argument out_baked { summary {Gets the count of charts that the call writes. NULL to ignore.} }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read the .zip file or write an output.}
    status TILE57_ERR_NOMEM {An allocation failed.}
    see {tile57_bake_zip_charts tile57_bake_options_defaults}
    zig {
        function {tile57.bake.zipCharts}
        errors tile57.bake.zipCharts {}
        synopsis {pub fn bake.zipCharts(io: std.Io, arc: *const zip.Archive, names: []const []const u8, out_paths: []const []const u8, rules_dir: ?[]const u8, workers: usize, progress: BakeProgress, progress_ctx: ?*anyopaque, label: BakeLabel, opts: BakeOptions) usize}
        description {The last argument is the bake options.}
        code {
            fn bakeZipLinks(arc: *const tile57.zip.Archive) void {
                _ = tile57.bake.zipCharts(io, arc, &.{"ENC_ROOT/US5MD1MC/US5MD1MC.000"}, &.{"US5MD1MC.pmtiles"}, null, 1, null, null, null, .{ .feature_links = true });
            }
        }
    }
}

command tile57_bake_rasters {
    group c:Bake
    synopsis {tile57_status tile57_bake_rasters(const char *const *in_paths, const char *const *out_paths, size_t n, uint32_t workers, tile57_bake_progress progress, tile57_bake_label label, void *progress_ctx, uint32_t *out_baked, tile57_error *err);}
    summary {Bakes BSB/KAP raster charts to PMTiles archives of PNG tiles.}
    description {
        The contract is that of `tile57_bake_files`. A chart that the call cannot bake, such as a sheet with no georeference or no border, is skipped. Compare `*out_baked` with N to find the skipped charts.

        The output is a raster chart. `tile57_chart_get_info` sets `is_raster` for it, and `tile57_compose_rasters` composes it. One large ocean sheet decodes to about 180 megapixels, so keep WORKERS small.
    }
    argument out_baked { summary {Gets the count of charts that the call writes. NULL to ignore.} }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_NOMEM {An allocation failed.}
    see {tile57_bake_files tile57_bake_zip_rasters tile57_compose_rasters}
    zig {
        function {tile57.bake.sheetsToFiles}
        errors tile57.bake.sheetsToFiles {}
        synopsis {pub fn bake.sheetsToFiles(io: std.Io, in_paths: []const []const u8, out_paths: []const []const u8, workers: usize, progress: BakeProgress, progress_ctx: ?*anyopaque, label: BakeLabel) usize}
        description {The call bakes the sheet `in_paths[i]` to the archive `out_paths[i]` on up to 8 threads, and gives the count of sheets that it bakes. A sheet that does not bake is left out. When one sheet bakes, the call writes the ownership partition `partition.tpart` in the folder above the folder of the first archive. For the bytes of one sheet, call `bake.sheetBytes`.}
        code {
            fn bakeSheets() !void {
                const n = tile57.bake.sheetsToFiles(io, &.{"12282_1.KAP"}, &.{"lib/12282_1/12282_1.pmtiles"}, 2, null, null, null);
                std.debug.print("baked {d}\n", .{n});
            }
        }
    }
}

command tile57_zip_list {
    group c:Bake
    synopsis {tile57_status tile57_zip_list(const char *zip_path, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Lists the entries of a zip file as JSON.}
    description {
        The result is `[{"name":..,"size":..,"packed":..}, ..]`, in the order of the central directory. `size` is the size with no compression, and `packed` is the compressed size. The list has no folder entry. The buffer has a NUL after `*out_len`, so it is also a C string.

        The call does not tell which entry is a chart. The host decides that.
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read the archive.}
    status TILE57_ERR_PARSE {The archive has a bad form.}
    status TILE57_ERR_NOMEM {An allocation failed.}
    see {tile57_bake_zip_charts tile57_zip_extract}
    zig {
        function {tile57.zip.list}
        errors tile57.zip.list {AccessDenied AntivirusInterference ArchiveTooLarge BadCentralDirectory BadLocalHeader BadPathName Canceled ChecksumMismatch ConnectionResetByPeer DeviceBusy DuplicateName EndOfStream EntryTooLarge FileBusy FileLocksUnsupported FileNotFound FileTooBig HeaderMismatch InputOutput IsDir LockViolation NameTooLong NetworkNotFound NoDevice NoSpaceLeft NotDir NotOpenForReading OutOfMemory OverlappingEntries PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadFailed ReadOnlyFileSystem SocketUnconnected Streaming SymLinkLoop SystemFdQuotaExceeded SystemResources Unexpected Unseekable UnsupportedCompressionMethod WouldBlock Zip64CentralDirectoryOffsetMismatch Zip64CentralDirectorySizeMismatch Zip64RecordCountTotalMismatch ZipBadCd64Size ZipBadCdOffset ZipBadEndRecord64Sig ZipBadExtraFieldSize ZipBadLocatorSig ZipCdOversized ZipCdUndersized ZipDiskRecordCountTooLarge ZipEncryptionUnsupported ZipEndRecord64SizeTooSmall ZipEndRecord64UnhandledExtraData ZipInvalid ZipMultiDiskUnsupported ZipNoEndRecord ZipTruncated ZipUnsupportedVersion ZipUnsupportedZip64DiskCount}
        synopsis {pub fn zip.list(gpa: Allocator, io: std.Io, path: []const u8) ![:0]u8}
        description {The call opens the .zip, gives each entry as JSON, and closes the .zip. The caller owns the bytes. For more than one call on one .zip, open a `tile57.zip.Archive` and call `toJson`.}
        code {
            fn listZip() !void {
                const json = try tile57.zip.list(gpa, io, "ENC.zip");
                defer gpa.free(json);
                std.debug.print("{s}\n", .{json});
            }
        }
    }
}

command tile57_bake_zip_charts {
    group c:Bake
    synopsis {tile57_status tile57_bake_zip_charts(const char *zip_path, const char *const *names, const char *const *out_paths, size_t n, uint32_t workers, tile57_bake_progress progress, tile57_bake_label label, void *progress_ctx, uint32_t *out_baked, tile57_error *err);}
    summary {Bakes named S-57 charts from a zip file to the given output paths.}
    description {
        `names[i]` is a `.000` entry, with the name that `tile57_zip_list` gives. `out_paths[i]` is the path of its archive. The call finds the updates `.001` and up in the archive, from `.001` to the first missing number, and applies them.

        The call writes the text and picture files of the chart (TXTDSC, PICREP) beside the archive, with a manifest `index.json`, only when the archive is in a folder with the name of the chart, such as `OUT/US1EEZ3M/US1EEZ3M.pmtiles`. `tile57_aux_open` reads them.

        An output path comes only from OUT_PATHS, never from the archive. A name that the archive does not hold is skipped. The other rules are those of `tile57_bake_files`.
    }
    argument names { summary {The entry names of the charts.} }
    argument out_paths { summary {The paths of the archives.} }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read the archive or write an output.}
    status TILE57_ERR_NOMEM {An allocation failed.}
    see {tile57_zip_list tile57_bake_zip tile57_aux_open}
    zig {
        function {tile57.bake.zipCharts}
        errors tile57.bake.zipCharts {}
        synopsis {pub fn bake.zipCharts(io: std.Io, arc: *const zip.Archive, names: []const []const u8, out_paths: []const []const u8, rules_dir: ?[]const u8, workers: usize, progress: BakeProgress, progress_ctx: ?*anyopaque, label: BakeLabel, opts: BakeOptions) usize}
        description {The call is `bake.chartsToFiles` with the charts read out of ARC. NAMES are entry names in the .zip. The call gives the count of charts that it bakes.}
        code {
            fn bakeFromZip() !void {
                var arc = try tile57.zip.Archive.open(gpa, io, "ENC.zip");
                defer arc.deinit();
                const n = tile57.bake.zipCharts(io, &arc, &.{"ENC_ROOT/US5MD1MC/US5MD1MC.000"}, &.{"US5MD1MC.pmtiles"}, null, 1, null, null, null, .{});
                std.debug.print("baked {d}\n", .{n});
            }
        }
    }
}

command tile57_bake_zip_rasters {
    group c:Bake
    synopsis {tile57_status tile57_bake_zip_rasters(const char *zip_path, const char *const *names, const char *const *out_paths, size_t n, uint32_t workers, tile57_bake_progress progress, tile57_bake_label label, void *progress_ctx, uint32_t *out_baked, tile57_error *err);}
    summary {Bakes named BSB/KAP sheets from a zip file to the given output paths.}
    description {
        The contract is that of `tile57_bake_rasters`. The call decodes each sheet whole, so WORKERS limits the memory.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read the archive or write an output.}
    status TILE57_ERR_NOMEM {An allocation failed.}
    see {tile57_bake_rasters tile57_zip_list}
    zig {
        function {tile57.bake.zipSheets}
        errors tile57.bake.zipSheets {}
        synopsis {pub fn bake.zipSheets(io: std.Io, arc: *const zip.Archive, names: []const []const u8, out_paths: []const []const u8, workers: usize, progress: BakeProgress, progress_ctx: ?*anyopaque, label: BakeLabel) usize}
        description {The call is `bake.sheetsToFiles` with the sheets read out of ARC. NAMES are entry names in the .zip.}
        code {
            fn bakeSheetsFromZip() !void {
                var arc = try tile57.zip.Archive.open(gpa, io, "RNC.zip");
                defer arc.deinit();
                const n = tile57.bake.zipSheets(io, &arc, &.{"BSB_ROOT/12282/12282_1.KAP"}, &.{"lib/12282_1/12282_1.pmtiles"}, 2, null, null, null);
                std.debug.print("baked {d}\n", .{n});
            }
        }
    }
}

command tile57_zip_extract {
    group c:Bake
    synopsis {tile57_status tile57_zip_extract(const char *zip_path, const char *const *names, const char *const *out_paths, size_t n, tile57_bake_progress progress, void *progress_ctx, uint32_t *out_done, tile57_error *err);}
    summary {Inflates named entries of a zip file to the given paths.}
    description {
        Use this call for a file that the engine reads only by its path, such as an `.mbtiles` or a `.pmtiles` file. The call streams each entry through a window of 32 KiB, so a file of 4 GiB uses 4 GiB of disk and little memory.

        The call runs on one thread. PROGRESS runs after each file and can stop the call. A name that the archive does not hold is skipped.
    }
    argument out_done { summary {Gets the count of files that the call writes. NULL to ignore.} }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read the archive or write an output.}
    see {tile57_zip_list}
    zig {
        function {tile57.zip.extract}
        errors tile57.zip.extract {}
        synopsis {pub fn zip.extract(io: std.Io, arc: *const Archive, names: []const []const u8, out_paths: []const []const u8, progress: Progress, progress_ctx: ?*anyopaque) u32}
        description {The call writes the entry `names[i]` of ARC to `out_paths[i]`, one entry after the other, and gives the count of entries that it writes. A name that the .zip does not hold, or an entry that fails its checks, is left out. Open ARC with `tile57.zip.Archive.open`.}
        code {
            fn extractOne() !void {
                var arc = try tile57.zip.Archive.open(gpa, io, "ENC.zip");
                defer arc.deinit();
                const n = tile57.zip.extract(io, &arc, &.{"ENC_ROOT/US5MD1MC/US5MD1MC.000"}, &.{"US5MD1MC.000"}, null, null);
                std.debug.print("{d} written\n", .{n});
            }
        }
    }
}

command tile57_pmtiles_metadata {
    group c:Bake
    synopsis {tile57_status tile57_pmtiles_metadata(const uint8_t *pmtiles, size_t len, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the metadata JSON of a PMTiles archive, decompressed.}
    description {
        The bake of a chart puts the M_COVR coverage, the compilation scale, the date, and the name of the chart in the key `coverage` of the metadata.
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`. NULL and 0 when the archive has no metadata.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The bytes are not a valid archive.}
    see {tile57_chart_get_info {tile57 inspect}}
    zig {
        function {tile57.bake.pmtilesMetadata}
        errors tile57.bake.pmtilesMetadata {BadGzip BadHeader BadMagic BadRange OutOfMemory ShortHeader TooLarge UnsupportedVersion}
        synopsis {pub fn bake.pmtilesMetadata(a: std.mem.Allocator, archive: []const u8) !?[]u8}
        description {The call gives the metadata JSON of the bytes of an archive, or null. A gives the memory of the result.}
        code {
            fn metadata(archive: []const u8) !void {
                const json = (try tile57.bake.pmtilesMetadata(gpa, archive)) orelse return;
                defer gpa.free(json);
                std.debug.print("{s}\n", .{json});
            }
        }
    }
}

command tile57_bake_partition_debug {
    group c:Bake
    synopsis {tile57_status tile57_bake_partition_debug(const char *enc_root, const char *out_path, uint8_t minzoom, uint8_t maxzoom, int8_t band, uint32_t *out_chart_count, tile57_error *err);}
    summary {Bakes the faces of the ownership partition of an ENC_ROOT to one PMTiles file, for a debug view.}
    description {
        The tiles have one polygon for each owning chart, with the properties `cell`, `cscl`, `band`, `tier`, `oi`, and `color`. They have no portrayed content.

        A BAND below 0 gives the band that governs each zoom. A BAND from 0 (berthing) to 5 (overview) gives the map of that band at each zoom. MINZOOM and MAXZOOM limit the tiles. The detail of a harbor needs a MAXZOOM of 13 or more.
    }
    argument band { summary {-1 for the governing band of each zoom, or 0 to 5 for one band.} }
    argument out_chart_count { summary {Gets the count of covered charts. NULL to ignore.} }
    returns {`TILE57_OK`. When no chart has coverage, the count is 0 and the call writes no file.}
    status TILE57_ERR_BADARG {An argument is NULL or out of range.}
    status TILE57_ERR_IO {The call cannot read ENC_ROOT or write OUT_PATH.}
    see {tile57_compose_open}
    zig {
        function {tile57.bake.partitionDebug}
        errors tile57.bake.partitionDebug {AccessDenied AntivirusInterference BadPathName BrokenPipe Canceled DeviceBusy DiskQuota FileBusy FileLocksUnsupported FileNotFound FileTooBig InputOutput IsDir LockViolation NameTooLong NetworkNotFound NoDevice NoGeometry NoSpaceLeft NotDir NotOpenForWriting OutOfMemory PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadOnlyFileSystem SymLinkLoop SystemFdQuotaExceeded SystemResources Unexpected WouldBlock WriteFailed}
        synopsis {pub fn bake.partitionDebug(io: std.Io, gpa: Allocator, root_path: []const u8, out_path: []const u8, minzoom: u8, maxzoom: u8, band: i8) !usize}
        description {The call writes the ownership faces of the charts of an ENC_ROOT to one archive, and gives the count of charts. The error `NoGeometry` means that no chart covers ground: the C function gives `TILE57_OK` with a count of 0 then.}
        code {
            fn debugTiles() !void {
                const n = try tile57.bake.partitionDebug(io, gpa, "ENC_ROOT", "debug.pmtiles", 0, 12, -1);
                std.debug.print("{d} chart(s)\n", .{n});
            }
        }
    }
}
