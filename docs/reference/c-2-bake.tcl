# The C API: the bake and the readers of ENC source data
# (include/tile57.h, section 3).

command tile57_inventory_open {
    group c:Bake
    synopsis {tile57_status tile57_inventory_open(const char *path, tile57_inventory **out, tile57_error *err);}
    summary {Lists the files below a path that look like charts, and what each file holds.}
    description {
        PATH is one file, or a folder that the call walks to the bottom. The extension selects the files to open: `.000` to `.999`, `.pmtiles`, `.mbtiles`, `.kap`, and `.bsb`. The call then reads each selected file. A dataset states its standard in its leading record, its cell name and edition in DSID, and its scale in the dataset parameters. A selected file that is not a chart gets the kind `TILE57_FILE_OTHER` and a reason.

        The call does not read a `.zip` file. The handle holds no file open. Read the rows with `tile57_inventory_rows`, and release the handle with `tile57_inventory_close`.
    }
    argument path { summary {A file or a folder.} }
    argument out { summary {Gets the handle on `TILE57_OK`, and NULL on a failure.} }
    status TILE57_ERR_BADARG {PATH or OUT is NULL.}
    status TILE57_ERR_IO {The call cannot read PATH.}
    see {tile57_inventory_rows tile57_inventory_close tile57_enc_charts}
}

command tile57_inventory_rows {
    group c:Bake
    synopsis {const tile57_inventory_row *tile57_inventory_rows(tile57_inventory *inv, size_t *out_n);}
    summary {Gives the rows of an inventory, in the order of the paths.}
    description {
        Each `tile57_inventory_row` has the path, the size in bytes, the kind (`tile57_file_kind`), the standard (`tile57_standard`), and, for a dataset, the cell name, the edition, the update, the issue date, the agency, the compilation scale, and the bounds. A field that the file does not state is an empty string or 0. The field `reason` gives the cause when a selected file does not open.

        The rows and their strings stay valid until `tile57_inventory_close`.
    }
    argument out_n { summary {Gets the count of rows. The count is 0 when the path holds no chart file.} }
    returns {A pointer to the first row. The handle owns the rows.}
    see {tile57_inventory_open tile57_inventory_close}
}

command tile57_inventory_close {
    group c:Bake
    synopsis {void tile57_inventory_close(tile57_inventory *inv);}
    summary {Releases an inventory and its rows.}
    see {tile57_inventory_open}
}

command tile57_enc_charts {
    group c:Bake
    synopsis {tile57_status tile57_enc_charts(const char *path, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the metadata of each S-57 chart of a chart file or of an ENC_ROOT, as JSON.}
    description {
        PATH is one chart (a `.000` file) or an ENC_ROOT folder. The call reads the update files `.001` and up of each chart from the folder of the chart, and applies them. The result is a JSON array with one object for each chart:

        ```json
        [{"name":"US5MD1MC","scale":12000,"edition":"13","update":"3",
          "issueDate":"20240105","agency":550,"bbox":[-76.5,38.9,-76.4,39.0]}]
        ```

        `name` is the stem of DSNM, and `scale` is CSCL of DSPM. `edition`, `update`, `issueDate`, and `agency` are EDTN, UPDN, ISDT, and AGEN of DSID, after the updates. The object has no `bbox` when no bounds parse.
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read PATH.}
    status TILE57_ERR_PARSE {A chart has a bad form.}
    see {tile57_enc_features tile57_inventory_open {tile57 cells}}
}

command tile57_enc_features {
    group c:Bake
    synopsis {tile57_status tile57_enc_features(const char *path, const char *classes, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the features of some S-57 object classes as a GeoJSON FeatureCollection.}
    description {
        PATH is one chart or an ENC_ROOT. CLASSES is a list of object class acronyms with commas, such as `DEPARE,DRGARE`. The geometry is in longitude and latitude: a Polygon has its largest ring first, a sounding is a MultiPoint with the depths, and a LineString or a Point is as the chart encodes it. The properties are `class` and each S-57 attribute of the feature (acronym to value).

        The call parses the charts and runs no portrayal. With an ENC_ROOT, the call reads each chart.
    }
    argument classes { summary {The object class acronyms, with commas.} }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`. NULL and 0 when no feature matches.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read PATH.}
    status TILE57_ERR_PARSE {A chart has a bad form.}
    see {tile57_enc_features_bytes {tile57 features}}
}

command tile57_enc_features_bytes {
    group c:Bake
    synopsis {tile57_status tile57_enc_features_bytes(const uint8_t *base, size_t len, const char *classes, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the features of some S-57 object classes from the bytes of a `.000` file.}
    description {
        This call is `tile57_enc_features` for bytes in memory, such as an entry of a zip file. It applies no update files.
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`. NULL and 0 when no feature matches.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The bytes are not a valid chart.}
    see {tile57_enc_features}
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
}

command tile57_bake_chart_bytes {
    group c:Bake
    synopsis {tile57_status tile57_bake_chart_bytes(const char *path, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Bakes one chart and its updates to the bytes of a PMTiles archive.}
    description {
        The call reads the `.000` file at PATH and its update files, and bakes the tiles of the zoom range of its navigational band. It writes no file. Open the bytes with `tile57_chart_open_bytes`, or write them to a file.
    }
    returns {The archive in `*out` and `*out_len`. Free it with `tile57_free`. NULL and 0 when the chart gives no tiles.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read PATH.}
    status TILE57_ERR_PARSE {The chart has a bad form.}
    status TILE57_ERR_RENDER {The generation of a tile failed.}
    see {tile57_bake_charts tile57_chart_open_bytes}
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
}

command tile57_bake_tree {
    group c:Bake
    synopsis {tile57_status tile57_bake_tree(const char *in_dir, const char *out_dir, uint32_t workers, tile57_bake_progress progress, void *progress_ctx, uint32_t *out_baked, tile57_error *err);}
    summary {Bakes each S-57 chart of a folder to an archive at the same relative path below an output folder.}
    description {
        The call finds each `*.000` file below IN_DIR. It bakes `IN_DIR/d1/US4CT1AA.000` to `OUT_DIR/d1/US4CT1AA.pmtiles`, and writes a file `US4CT1AA.pmtiles.sha` with a hash of the content. It makes the folders below OUT_DIR. It writes and frees each archive in turn, so the memory grows with WORKERS and not with the count of charts.

        The bake is incremental. The call skips a chart when its archive is as new as the `.000` file and each update file of the chart. A second run over a tree with no change bakes nothing and gives `TILE57_OK`.

        The progress callback `bool (*)(void *ctx, uint32_t done, uint32_t total)` runs after each chart, from the worker threads, so it must be thread-safe. It gives false to stop the bake. The charts in progress then finish, and no new chart starts. A stopped bake gives `TILE57_OK`. Each archive that it wrote is complete, so a later run continues the work.
    }
    argument out_dir { summary {The cache folder of the caller. The caller owns its place and its layout.} }
    argument workers { summary {The count of threads. It limits the memory.} }
    argument progress { summary {A callback after each chart, or NULL.} }
    argument out_baked { summary {Gets the count of charts that this run bakes. NULL to ignore.} }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read IN_DIR.}
    see {tile57_bake_zip tile57_bake_files tile57_compose_tree {tile57 bake}}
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
}
