/* tile57.h — public C ABI for libtile57.
 *
 * libtile57 is an embeddable nautical-chart engine. It reads IHO S-57 ENC
 * charts (each one a *cell*, in the spec's vocabulary), bakes them to per-chart
 * PMTiles archives, serves composed vector tiles from
 * those archives on demand, renders finished charts to pixels / PDF / a callback
 * surface, and generates the matching S-52 MapLibre style + portrayal assets.
 *
 * For a live view of one cell, start with tile57_chart_open_source. For
 * distribution and multi-chart composition, bake per-chart archives.
 *
 *   3. BAKE     ENC source data in, per-chart PMTiles out. Each chart bakes to
 *               its own archive at its own compilation scale, with its M_COVR
 *               coverage + scale embedded in the archive metadata. This is the
 *               import step; the section also carries the raw-source readers
 *               (chart inventory, feature extraction, exchange-set catalogue).
 *
 *   4. RENDER   a tile57_chart opens one source cell or one archive.
 *               Both serve pictures, callbacks, metadata and cursor picks.
 *               Only an archive has stored tiles.
 *
 *   5. COMPOSE  a `tile57_compose` handle stitches MANY open charts through the
 *               ownership partition and offers the SAME output set,
 *               composed: tile (what a live tile server hands its HTTP layer),
 *               png, pdf, canvas, surface, query.
 *
 * Section 6 (style + portrayal assets) turns the mariner's S-52 display options
 * into a concrete MapLibre style JSON plus the colortables / sprite / pattern /
 * glyph atlases it references. The composed tiles are MapLibre Tiles (MLT);
 * maplibre-gl >= 5.12 decodes them natively via the vector source `encoding`
 * option. The ABI is renderer-agnostic.
 *
 * Errors: every call that can fail returns a tile57_status (TILE57_OK = 0) and takes
 *   an optional caller-owned tile57_error* it fills on failure — see section 2.
 *   Out-parameters are always defined on return: the result on TILE57_OK,
 *   NULL/0 otherwise. "Nothing produced" is NOT a failure — a call that finds
 *   nothing (a tile nobody owns, a chart with no SCAMIN values) returns TILE57_OK with a NULL/zero out.
 *
 * Lifetime: a handle must OUTLIVE every borrower still holding it: a compositor
 *   borrows its charts (close the compositor first, then the charts), and in
 *   the MapLibre hosts a long-lived source captures the handle and intentionally
 *   never closes it before process exit (closing first would be a use-after-free
 *   during teardown). A path-opened chart mmaps its file — the file must stay in
 *   place while the chart is open.
 *
 * Threading: no handle is internally synchronized — do not call into the SAME
 *   handle from multiple threads concurrently (caches are mutated without a
 *   lock). A compositor reads through its charts, so while it serves, do not
 *   call those charts' own methods from other threads. Distinct handles are
 *   independent.
 *
 * Memory: calls that return bytes allocate *out; release it with
 *   tile57_free(ptr) — buffers are length-prefixed at allocation, so the
 *   pointer is all it needs. All pointers are POD across the ABI.
 *
 * Limits: a host array (charts, paths, names, SCAMIN values, codepoints) holds
 *   at most 2^24 items; a larger count is TILE57_ERR_BADARG.
 *
 * The S-101 portrayal self-test / bring-up entry points live in a separate
 * header, tile57_diag.h (developer tooling, not part of the embedding API).
 */
#ifndef TILE57_H
#define TILE57_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ======================================================================== *
 * 1. Version
 * ======================================================================== */

/* Library version. tile57_version() returns the string form, e.g. "0.3.0".
   The release stamps these three from the tag (scripts/package-release.sh).
   A source checkout reads the 0.0.0 sentinel, matching build.zig.zon. */
#define TILE57_VERSION_MAJOR 0
#define TILE57_VERSION_MINOR 0
#define TILE57_VERSION_PATCH 0
const char *tile57_version(void);

/* ======================================================================== *
 * 2. Errors
 *
 * A call that can fail returns a tile57_status; TILE57_OK (0) is success and every
 * other value is a failure with a coarse cause. Results come back through
 * out-parameters, which are always defined on return (NULL/0 on failure).
 *
 * tile57_status_str() gives a static, human-readable string for a status (the
 * strerror pattern). Where the specific cause is worth carrying — which path,
 * which parse failure — the call also takes an optional tile57_error*: pass
 * NULL to ignore it, or a caller-owned struct (a stack local is fine) the call
 * fills with the status + a message on failure and leaves untouched on
 * success. There is no allocation and nothing to free.
 * ======================================================================== */

typedef enum {
    TILE57_OK = 0,          /* success */
    TILE57_ERR_BADARG,      /* a NULL or out-of-range argument */
    TILE57_ERR_IO,          /* a file/directory could not be opened, read, or written */
    TILE57_ERR_PARSE,       /* malformed input (S-57 chart, PMTiles, partition, JSON) */
    TILE57_ERR_NOMEM,       /* an allocation failed */
    TILE57_ERR_UNSUPPORTED, /* valid but unusable input (e.g. no coverage-carrying chart) */
    TILE57_ERR_RENDER,      /* tile generation or rendering failed */
    TILE57_ERR_INTERNAL,    /* an unexpected engine failure (please report) */
} tile57_status;

/* A static, human-readable string for a status. Never NULL, never freed. */
const char *tile57_status_str(tile57_status status);

#define TILE57_ERROR_MSG_MAX 256
typedef struct {
    tile57_status status;
    char message[TILE57_ERROR_MSG_MAX]; /* NUL-terminated; "" when no detail */
} tile57_error;

/* ======================================================================== *
 * 3. Bake
 *
 * ENC source data in, per-chart PMTiles archives out. The composite model bakes
 * each chart to its own archive over its NATIVE band zoom range at its own
 * compilation scale; the compositor (section 5) stitches them on demand, so
 * baking never composes and re-importing one chart never re-bakes the rest.
 *
 * A per-chart archive's metadata embeds the chart's M_COVR coverage, compilation
 * scale, and identity — everything a chart handle or compositor needs to place
 * it, with no .000 re-parse (read it back with tile57_pmtiles_metadata).
 *
 * Every emitted vector-tile feature carries the per-feature pick/inspector
 * properties used by the S-52 §10.8 pick report: `class` (object-class
 * acronym), `cell` (source chart name), and `s57` (a JSON object of the
 * feature's full S-57 attribute set, acronym -> value). tile57_chart_query and a
 * host inspector read these back.
 *
 * The section also carries the raw-source readers a host's import UI needs:
 * the chart inventory of a path, GeoJSON feature extraction, and the
 * exchange-set catalogue decode.
 * ======================================================================== */

/* ---- reading ENC source data --------------------------------------------- */

/* What kind of chart file the inventory found. */
typedef enum {
    TILE57_FILE_OTHER  = 0, /* shortlisted by extension and not a chart */
    TILE57_FILE_SOURCE = 1, /* a dataset; it bakes before it draws */
    TILE57_FILE_UPDATE = 2, /* an S-57 update; it bakes with its base chart */
    TILE57_FILE_BAKED  = 3, /* a baked archive; it draws now */
    TILE57_FILE_RASTER = 4  /* a picture chart */
} tile57_file_kind;

/* The standard a dataset states in its leading record. */
typedef enum {
    TILE57_STANDARD_NONE = 0,
    TILE57_STANDARD_S57  = 1,
    TILE57_STANDARD_S101 = 2
} tile57_standard;

/* One file the inventory looked at. Strings are borrowed until
 * tile57_inventory_close. A field the file does not state is an empty string
 * or 0. */
typedef struct {
    const char *path;      /* as given, or relative to the directory walked */
    uint64_t bytes;
    uint8_t kind;          /* tile57_file_kind */
    uint8_t standard;      /* tile57_standard; NONE unless a dataset */
    const char *name;      /* the cell name, from DSID */
    const char *edition, *update, *issue_date;
    uint16_t agency;
    int32_t scale;         /* compilation scale denominator */
    /* West < east, always, and west is in -180..180. A chart over the 180th
     * meridian has an east above 180, such as 179.95 to 180.05. A longitude is
     * inside when it, or it plus 360, is between west and east. */
    bool has_bounds; double west, south, east, north;
    /* Why a shortlisted file will not open. Empty when it read cleanly. */
    const char *reason;
    /* A baked archive of an older engine that can miss a danger, or have
     * another depth than a bake of today. It still draws. Bake its source
     * again, and tell the mariner until then. */
    bool outdated;
    /* A baked archive of a chart that lacks an update that is there or that must be
     * there, or whose file was cut. It draws as a complete one does, so tell the
     * mariner. tile57_chart_report gives the reason. False for a dataset: the
     * inventory does not apply its updates. */
    bool incomplete;
} tile57_inventory_row;

/* Opaque inventory handle: what one path holds. */
typedef struct tile57_inventory tile57_inventory;

/* Report the files under `path` that look like charts. `path` is one file, or
 * a directory walked to the bottom. For an exchange set
 * still in its .zip, see tile57_zip_inventory.
 *
 * An extension shortlists the files to open (.000 through .999, .pmtiles,
 * .mbtiles, .kap, .bsb). The file then states what it is: a dataset states its
 * standard in its leading record, its cell name and edition in DSID, and its
 * scale in the dataset parameters. A shortlisted file that is something else
 * is TILE57_FILE_OTHER with a reason.
 *
 * Every file reported on is opened. A dataset costs a leading-record peek and
 * a baked archive costs its header.
 *
 * TILE57_OK with the handle in *out, holding no file open. It fails when the
 * path cannot be read. */
tile57_status tile57_inventory_open(const char *path, tile57_inventory **out,
                                    tile57_error *err);
void tile57_inventory_close(tile57_inventory *inv);

/* The rows, in path order. Borrowed until close. *out_n receives the count.
 * It is 0 when the path holds no chart file. */
const tile57_inventory_row *tile57_inventory_rows(tile57_inventory *inv,
                                                  size_t *out_n);

/* The per-chart metadata of the S-57 data at `path` — ONE chart (a .000 file,
 * with its .001.. update chain auto-read from the same directory) or a whole
 * ENC_ROOT directory — as a JSON array, one object per chart:
 *   [{"name":"US5MD1MC","scale":12000,"edition":"13","update":"3",
 *     "issueDate":"20240105","agency":550,"bbox":[west,south,east,north]}, ...]
 * `name` is the DSNM stem; `scale` is DSPM CSCL; edition/update/issueDate/
 * agency are DSID EDTN/UPDN/ISDT/AGEN after the update chain is applied;
 * `bbox` is omitted when none parses. For a host's chart-database scan.
 * TILE57_OK with the JSON in *out / *out_len (free with tile57_free). */
tile57_status tile57_enc_charts(const char *path, uint8_t **out, size_t *out_len,
                               tile57_error *err);

/* What is in each source chart at `path` (one chart, or a whole ENC_ROOT), as
 * JSON. Ask it before you use a chart for navigation: a chart that lacks an
 * update opens and draws as a complete one does.
 *   {"complete":false,
 *    "charts":[{"file":"US5MD1MC.000","name":"US5MD1MC","source":{
 *       "standard":"s57","looked":true,"applied":1,"update":1,
 *       "complete":false,"cancelled":false,"missingRecords":0,
 *       "unused":[{"file":"US5MD1MC.002","update":2,"reason":"missing","text":"..."},
 *                 {"file":"US5MD1MC.003","update":3,"reason":"gap","text":"..."}]}}],
 *    "lost":[{"file":"US5MD1MD.000","text":"the chart has no feature records"}]}
 * `standard` is s57 or s101. `looked` is false when nothing looked for updates.
 * `applied` counts the update files in the chart, and `update` is the number
 * that the chart is at. `cancelled` is true when the producer withdrew the
 * chart: its features are the last ones it had. tile57_chart_png and its peers
 * draw a band and stripes over it. The tiles have only the stripes, so a host that
 * draws them shows its own message. `missingRecords` counts the records that a
 * cut file lacks. `reason` is one of missing, gap, in_base,
 * other_edition, other_chart, other_factors, damaged, unreadable, and wrong_crc,
 * and `text` is the same for a person. in_base is no fault: a re-issued base has
 * its earlier updates in it. `complete` is true when no chart is in `lost`, each
 * chart has each update that is there, and none lacks records.
 * The call parses each chart. TILE57_OK with the JSON in *out / *out_len (free
 * with tile57_free). */
tile57_status tile57_enc_report(const char *path, uint8_t **out, size_t *out_len,
                                tile57_error *err);

/* tile57_enc_report over in-memory base .000 bytes. Bytes have no folder, so
 * `looked` and `complete` are false: the chart is the base, and it can have
 * updates. */
tile57_status tile57_enc_report_bytes(const uint8_t *base, size_t len,
                                      uint8_t **out, size_t *out_len,
                                      tile57_error *err);

/* The features of the S-57 data at `path` (one chart or a whole ENC_ROOT) for
 * the given object classes (comma-separated acronyms, e.g. "DEPARE,DRGARE") as
 * a GeoJSON FeatureCollection: geometry in lon/lat (Polygon rings
 * largest-first, MultiPoint with depths for soundings, LineString/Point as
 * encoded), properties = {"class":"DEPARE", ...the feature's full S-57
 * acronym->value attribute map}. Parsed without portrayal; a whole-ENC_ROOT
 * extraction walks every chart — the caller owns that cost. The collection has a
 * member "report": the object of tile57_enc_report, with only the charts that are
 * not complete or are cancelled. A native S-101 chart gives the S-57 class and
 * attributes that its own ones have. TILE57_OK with the JSON in *out / *out_len
 * (free with tile57_free). NULL/0 when nothing matched and "report" would name no
 * chart. When nothing matched in a chart that lacks an update, the collection is
 * empty and has the report. When no chart at `path` opens, the call fails with
 * the reason. */
tile57_status tile57_enc_features(const char *path, const char *classes,
                                  uint8_t **out, size_t *out_len,
                                  tile57_error *err);

/* tile57_enc_features over in-memory base .000 bytes (read from a zip member,
 * say) instead of a path. No update chain is applied: "report" says so, with
 * `looked` false, also when nothing matched. */
tile57_status tile57_enc_features_bytes(const uint8_t *base, size_t len,
                                        const char *classes,
                                        uint8_t **out, size_t *out_len,
                                        tile57_error *err);

/* The objects of the given classes at `path` (one chart or a whole ENC_ROOT), for
 * a search: one place and the words of each object, as a GeoJSON
 * FeatureCollection.
 *   {"type":"Feature",
 *    "geometry":{"type":"Point","coordinates":[-76.47,38.95]},
 *    "properties":{"class":"LIGHTS","name":"...","title":"Q G 1s",
 *                  "subtitle":"...","notes":["Seasonal aid"]}}
 * The point of an area is inside the area, where its centred symbol stands. The
 * point of a line is the middle of its longest part. `title`, `subtitle`, and
 * `notes` are those of tile57_s57_report. `name` is there only when the chart names
 * the object, and `subtitle` only when there is one. Soundings (SOUNDG) and
 * features with no geometry are left out. `classes`, the member "report", a NULL
 * result, and the memory are as in tile57_enc_features. */
tile57_status tile57_enc_objects(const char *path, const char *classes,
                                 uint8_t **out, size_t *out_len,
                                 tile57_error *err);

/* tile57_enc_objects over in-memory base .000 bytes, as
 * tile57_enc_features_bytes: no update is applied, and "report" says so. */
tile57_status tile57_enc_objects_bytes(const uint8_t *base, size_t len,
                                       const char *classes,
                                       uint8_t **out, size_t *out_len,
                                       tile57_error *err);

/* Decode a CATALOG.031 exchange-set catalogue (raw bytes) into a JSON array of
 * its CATD entries:
 *   [{"file":"US5MD1MC/US5MD1MC.000","longName":"Annapolis Harbor",
 *     "impl":"BIN","bbox":[west,south,east,north]}, ...]
 * `file` is the recorded path with separators normalised to '/'; `longName` is
 * LFIL (the human chart title; empty when absent); `impl` is BIN/ASC/TXT;
 * `bbox` is omitted when SLAT/WLON/NLAT/ELON are not all present (aux files).
 * TILE57_OK with the JSON in *out / *out_len (free with tile57_free); NULL/0
 * when the file holds no CATD records. */
tile57_status tile57_enc_catalog(const uint8_t *catalog_031, size_t len,
                                 uint8_t **out, size_t *out_len,
                                 tile57_error *err);

/* ---- baking charts to per-chart archives ---------------------------------- */

/* Bake ONE chart (+ its .001.. updates, read from disk) to PMTiles bytes over
 * its NATIVE band zoom range and nothing else. Returned in *out / *out_len
 * (free with tile57_free). For a host
 * persisting a per-chart tile cache to disk — open the archives as charts
 * (section 4) and compose them (section 5). A chart that does not open, or that
 * has no features, or that gives no tile, is an error. An update that does not apply is not: the
 * archive has the chart without it, and tile57_chart_report names it. */
tile57_status tile57_bake_chart_bytes(const char *path, uint8_t **out, size_t *out_len,
                                     tile57_error *err);

/* Bake `n` charts (each a .000 path; updates auto-read) to per-chart PMTiles
 * bytes IN PARALLEL across up to `workers` threads. The engine returns BYTES
 * only — it never writes an output directory; the host writes each archive
 * into the cache it manages. out_bytes[i] / out_lens[i] receive chart i's
 * archive (free each with tile57_free) or NULL/0 when that chart produced
 * nothing; both arrays are caller-allocated, length n. *out_baked (NULL to
 * ignore) receives the number of charts that produced bytes. `workers` is a
 * MEMORY bound — each concurrent bake holds a whole chart's
 * parse+portray+raster working set, so pass a small count (not a core count).
 * Warms up the process globals internally, so concurrent baking is race-free. */
tile57_status tile57_bake_charts(const char *const *paths, size_t n, uint32_t workers,
                                uint8_t **out_bytes, size_t *out_lens,
                                size_t *out_baked, tile57_error *err);

/* Progress callback for tile57_bake_tree: fires after each chart with (done,
 * total). May be called CONCURRENTLY from worker threads — make it
 * thread-safe.
 *
 * Return true to continue, false to CANCEL the bake. Cancellation is at chart
 * granularity: no new chart is started, but the charts already in flight run to
 * completion, so the call returns within roughly one chart's bake time (not
 * instantly). A cancelled bake is TILE57_OK — not a failure — with *out_baked
 * counting the charts it finished before stopping; the archives it did write are
 * complete and valid, so a later re-run resumes where it left off (the
 * incremental skip below sees them). A host with no cancel just returns true. */
typedef bool (*tile57_bake_progress)(void *ctx, uint32_t done, uint32_t total);

/* Walk `in_dir` for S-57 base charts (*.000) and bake each IN PARALLEL to the
 * SAME relative path under `out_dir` with a .pmtiles extension
 * (in_dir/d1/US4CT1AA.000 -> out_dir/d1/US4CT1AA.pmtiles), plus an <out>.sha
 * content-hash sidecar; output subdirs are created as needed. The engine
 * writes and frees each archive as it goes, so the host never holds N archives
 * in memory (peak ~ workers). INCREMENTAL: a chart whose mirrored archive is
 * already at least as new as its whole input (.000 + update chain), by the time of each
 * file and by the time at which it came onto this disk, is skipped,
 * so a re-run over an unchanged tree bakes nothing — *out_baked (NULL to
 * ignore) counts the charts baked THIS run, and 0 over a warm cache is success,
 * not failure. `in_dir` is the source ENC data; `out_dir` is the caller's OWN
 * cache — it owns the location + layout, so distinct library consumers each
 * keep their own chart library without clashing. `workers` is a MEMORY bound —
 * pass a small count. `progress` (NULL to skip) fires per chart and can CANCEL
 * the bake by returning false — see tile57_bake_progress. An unreadable `in_dir`
 * is TILE57_ERR_IO. */
tile57_status tile57_bake_tree(const char *in_dir, const char *out_dir, uint32_t workers,
                               tile57_bake_progress progress, void *progress_ctx,
                               uint32_t *out_baked, tile57_error *err);

/* tile57_bake_tree for an exchange set STILL IN ITS .zip: find the cells, name
 * every output, bake. Nothing is unpacked — each cell is inflated as its turn
 * comes, so importing an 800 MB archive never costs the disk a second copy of
 * the source.
 *
 * Outputs mirror each entry's path BELOW the directory the archive wraps
 * everything in. NOAA's All_ENCs.zip puts every cell under `ENC_ROOT/`, and
 * that name belongs to the archive rather than to the library being built: an
 * `out_dir` of `.../ENC_ROOT` writes `.../ENC_ROOT/US5MD12M/US5MD12M.pmtiles`,
 * NOT a second ENC_ROOT inside the first. The prefix is computed from what the
 * cells actually share, so an archive holding two districts keeps them apart —
 * two districts carrying the same boundary cell keep their own copies, and
 * each cell's referenced text lands beside the right chart. A cell sharing its
 * directory with no other gets a directory named for itself.
 *
 * Same contract as tile57_bake_tree otherwise: `workers` is a MEMORY bound,
 * `progress` (NULL to skip) fires per chart and may CANCEL by returning false,
 * *out_baked (NULL to ignore) counts what was written. An archive holding no
 * .000 is TILE57_OK with *out_baked 0 — nothing to do is not a failure. A host
 * that wants each finished chart NAMED owns the list itself and calls
 * tile57_bake_zip_charts. */
tile57_status tile57_bake_zip(const char *zip_path, const char *out_dir, uint32_t workers,
                              tile57_bake_progress progress, void *progress_ctx,
                              uint32_t *out_baked, tile57_error *err);

/* Names the chart that just finished, by its INDEX into the caller's in_paths.
 * Charts bake concurrently, so the count in tile57_bake_progress cannot say
 * which chart a step belongs to. Called from worker threads, out of order, so
 * it must be thread-safe. Takes the same context as the progress callback.
 * NULL to skip. */
typedef void (*tile57_bake_label)(void *ctx, uint32_t index);

/* The options of a bake to files. Fill it with tile57_bake_options_defaults,
 * then change the fields you need. POD; the caller owns it.
 *   aux            write the text and pictures each chart references beside
 *                  its archive (default true).
 *   feature_links  write the S-57 feature links into the tile properties:
 *                  LNAM (the long name of the feature) and LNAM_REFS (the long
 *                  names its FFPT pointers name, with commas). Default false. */
typedef struct tile57_bake_options {
    bool aux;
    bool feature_links;
} tile57_bake_options;

/* Fill *out with the default bake options. */
tile57_status tile57_bake_options_defaults(tile57_bake_options *out, tile57_error *err);

/* Bake in_paths[i] to out_paths[i], in parallel, freeing each archive right
 * after its write (peak memory is the worker count, not n). Both arrays are
 * caller-allocated and length `n`; parent directories of the outputs must
 * exist. Each output gets an <out_path>.sha content-hash sidecar.
 *
 * This is tile57_bake_tree with the CALLER choosing the list and its ORDER.
 * Two things follow from that. `label` can name a finished chart by index, so
 * no string crosses the ABI. And a host that wants the coarse charts first
 * sorts its own list that way, which is what makes a partly finished bake
 * usable: an overview and a coastal chart cover the whole passage, where the
 * same number of harbor cells covers one river.
 *
 * `progress` may CANCEL by returning false, at the next chart boundary, and a
 * cancelled bake is TILE57_OK with *out_baked counting what finished. Unlike
 * tile57_bake_tree this does NOT skip work already done: the caller chose the
 * list, so the caller decides what is already baked. */
tile57_status tile57_bake_files(const char *const *in_paths, const char *const *out_paths,
                                size_t n, uint32_t workers,
                                tile57_bake_progress progress, tile57_bake_label label,
                                void *progress_ctx, uint32_t *out_baked, tile57_error *err);

/* tile57_bake_files with the bake options `opts` (NULL means the defaults).
 * Same contract as tile57_bake_files. */
tile57_status tile57_bake_files_with(const char *const *in_paths, const char *const *out_paths,
                                     size_t n, uint32_t workers, const tile57_bake_options *opts,
                                     tile57_bake_progress progress, tile57_bake_label label,
                                     void *progress_ctx, uint32_t *out_baked, tile57_error *err);

/* tile57_bake_files for RASTER charts: BSB/KAP in, one PMTiles archive of PNG
 * tiles out per chart. Same contract — caller-owned lists, `label` names a
 * finished chart by index, `progress` may cancel, *out_baked counts what was
 * written.
 *
 * A chart that cannot be baked is SKIPPED, not fatal: a BSB set often carries
 * a sheet with no georeference or no border, and one of those must not cost
 * the mariner the rest of the set. Compare *out_baked with `n` to find out.
 *
 * What this writes are raster charts: tile57_chart_get_info reports is_raster
 * on each, and they compose through tile57_compose_rasters, never through the
 * vector compositor. `workers` is a memory bound and one large ocean sheet
 * decodes to roughly 180 megapixels, so keep the count small. */
tile57_status tile57_bake_rasters(const char *const *in_paths, const char *const *out_paths,
                                  size_t n, uint32_t workers,
                                  tile57_bake_progress progress, tile57_bake_label label,
                                  void *progress_ctx, uint32_t *out_baked, tile57_error *err);

/* ---- charts inside a .zip ---------------------------------------------------
 *
 * A chart archive arrives as one download and is mostly not the file you want:
 * NOAA's All_ENCs.zip is 788 MB of deflate holding 2.0 GiB across 27,680
 * entries. Unzipping it costs the mariner 2.0 GiB of disk that is dead the
 * moment the import ends, on top of the charts they keep. These calls read the
 * charts out of the archive where they lie: each cell is inflated when its turn
 * comes, baked, and freed, so peak memory is the worker count times one chart
 * and no intermediate copy is ever written.
 *
 * Every call opens the archive, works, and closes it. Walking the central
 * directory of that 27,680-entry archive costs about 8 ms, so there is no
 * handle to hold, close, or keep off another thread. tile57_zip_open is for an app
 * that opens the charts themselves, with no bake.
 *
 * `names` are entry names exactly as tile57_zip_list reports them. Destinations
 * are always the CALLER's `out_paths`, never a name from the archive, so an
 * entry called "../../etc/rc" cannot choose where anything lands. */

/* List what a .zip holds, into *out / *out_len (free with tile57_free), as
 * [{"name":..,"size":..,"packed":..}, ..] in central-directory order. Sizes are
 * uncompressed and compressed bytes. Directory entries are omitted. The buffer
 * is NUL-terminated past *out_len, so it reads as a C string too.
 *
 * This says what is IN the archive, not what is a chart: classification is the
 * host's, and only the host knows which formats it supports. */
tile57_status tile57_zip_list(const char *zip_path, uint8_t **out, size_t *out_len,
                              tile57_error *err);

/* tile57_bake_files, reading each cell straight out of `zip_path`: names[i] is
 * a .000 entry, out_paths[i] is where its PMTiles goes. Its .001.. updates are
 * found and applied from the archive, by the same rule the on-disk bake uses on
 * a cell's directory: sequential from .001, stopping at the first gap.
 *
 * The text and pictures a cell references (TXTDSC, PICREP) are written beside
 * the archive with an index.json manifest, so a pick report can resolve them
 * through tile57_aux_open — but ONLY when out_paths[i] puts the archive in a
 * directory named for the chart (<out>/US1EEZ3M/US1EEZ3M.pmtiles). Those files
 * are named per exchange set rather than per chart, so charts baked flat into
 * one directory would overwrite each other's manifests; rather than guess, the
 * rule is the exchange set's own shape. Same contract otherwise — caller-owned
 * lists, `label` names a finished chart by index, `progress` may cancel,
 * *out_baked counts what was written. A name the archive does not hold is
 * skipped, like a cell that fails to bake. */
tile57_status tile57_bake_zip_charts(const char *zip_path, const char *const *names,
                                     const char *const *out_paths, size_t n, uint32_t workers,
                                     tile57_bake_progress progress, tile57_bake_label label,
                                     void *progress_ctx, uint32_t *out_baked, tile57_error *err);

/* tile57_bake_zip_charts with the bake options `opts` (NULL means the
 * defaults). Same contract as tile57_bake_zip_charts. */
tile57_status tile57_bake_zip_charts_with(const char *zip_path, const char *const *names,
                                          const char *const *out_paths, size_t n, uint32_t workers,
                                          const tile57_bake_options *opts,
                                          tile57_bake_progress progress, tile57_bake_label label,
                                          void *progress_ctx, uint32_t *out_baked, tile57_error *err);

/* tile57_bake_rasters, reading each BSB/KAP sheet straight out of `zip_path`.
 * Same contract as tile57_bake_rasters, including that `workers` is a memory
 * bound: a sheet is decoded whole whether it came from a file or an archive. */
tile57_status tile57_bake_zip_rasters(const char *zip_path, const char *const *names,
                                      const char *const *out_paths, size_t n, uint32_t workers,
                                      tile57_bake_progress progress, tile57_bake_label label,
                                      void *progress_ctx, uint32_t *out_baked, tile57_error *err);

/* Inflate names[i] out of `zip_path` to out_paths[i], streaming: a 32 KiB
 * window, whatever the file weighs. This is the path for what the engine can
 * only read BY PATH — an .mbtiles or .pmtiles it memory-maps — where the file
 * must exist on disk but a second copy of it need not. A 4 GiB .mbtiles
 * therefore costs 4 GiB, not 8 GiB.
 *
 * Serial by design: these are the big entries, the disk is the limit, and
 * parallel writers only contend for it. `progress` fires after each file and
 * may cancel; *out_done counts what was written. An entry the archive does not
 * hold is skipped. */
tile57_status tile57_zip_extract(const char *zip_path, const char *const *names,
                                 const char *const *out_paths, size_t n,
                                 tile57_bake_progress progress, void *progress_ctx,
                                 uint32_t *out_done, tile57_error *err);

/* Read a PMTiles archive's metadata JSON blob (decompressed) into *out /
 * *out_len (free with tile57_free); NULL/0 when the archive carries none. A
 * per-chart bake embeds the chart's M_COVR coverage + cscl + date/name under a
 * "coverage" key. */
tile57_status tile57_pmtiles_metadata(const uint8_t *pmtiles, size_t len,
                                      uint8_t **out, size_t *out_len,
                                      tile57_error *err);

/* Bake the ownership-partition DEBUG tiles from an ENC_ROOT (on-disk path)
 * into a single PMTiles at out_path: the composited ownership faces (which
 * chart renders which ground at each band), one polygon per owning chart tagged
 * with the properties cell/cscl/band/tier/oi/color, and NO portrayed chart
 * content — for building a partition-debug UI. band < 0 emits the band
 * GOVERNING each zoom (the natural view); 0..5 (berthing..overview) emits one
 * band's own map at every zoom. minzoom/maxzoom bound the tiles (harbor-level
 * detail needs maxzoom >= 13; coarser bands are much cheaper). TILE57_OK with
 * *out_chart_count (NULL to ignore) = the covered-chart count; 0 with no file
 * written when nothing is covered. */
tile57_status tile57_bake_partition_debug(const char *enc_root, const char *out_path,
                                          uint8_t minzoom, uint8_t maxzoom, int8_t band,
                                          uint32_t *out_chart_count, tile57_error *err);

/* ======================================================================== *
 * 4. Render
 *
 * A source view runs portrayal on its data for each new set of rule
 * inputs. An archive view replays baked tiles and selects stored variants
 * at draw time. Both routes assemble one scene for the whole view, place
 * labels across tile boundaries and deliver PNG, PDF, canvas or surface
 * output. Check the status before presenting a frame. A callback host
 * should discard any partial drawing on failure.
 *
 * The compositor in section 5 takes archives and charts from
 * tile57_chart_open_tiles, in any mix. It takes no source view.
 * ======================================================================== */

/* Opaque handle to one archive or one source chart. */
typedef struct tile57_chart tile57_chart;

/* Opaque runtime-compositor handle (a chart library). Forward-declared here so
 * the draw-ready view calls can name it; opened via tile57_compose_open below. */
typedef struct tile57_compose tile57_compose;

/* Open a baked PMTiles archive from a file path, mmap'd (never fully
 * resident). The file must stay in place while the chart is open. TILE57_OK
 * with *out set (close with tile57_chart_close). */
tile57_status tile57_chart_open(const char *path, tile57_chart **out, tile57_error *err);

/* Open the base file of one ENC with the updates in its directory. A
 * cancelled chart or an incomplete update chain fails the open. Inspect
 * tile57_enc_report for details. The handle owns a snapshot of the data.
 * Reopen it to see new updates. Close with tile57_chart_close.
 *
 * A view runs the rules for its settings and draws from the source geometry
 * without writing or decoding vector tiles. A change to the rule inputs runs
 * the rules again. Check each view's status before presenting its output.
 * Use tile57_chart_open or tile57_chart_open_bytes for a baked archive. */
tile57_status tile57_chart_open_source(const char *path, tile57_chart **out, tile57_error *err);

/* Open the base file of one ENC, with the updates in its directory, as a member of
 * a chart library: no bake and no file on the disk. The handle answers as the
 * archive of the chart does, with the same tiles, and tile57_compose_open takes it
 * beside archives.
 *
 * The open reads the outline of the chart: the coverage, the scale, and the report.
 * It takes a few milliseconds. The rules run when the first tile, pick, or sign of
 * the chart is asked for. That call waits for them, for some chart more than a
 * second. A second thread that asks for the same chart waits for the first.
 *
 * A withdrawn chart opens too. Its own tiles have the mark of the cancellation, and
 * tile57_compose_open leaves the chart out. An update that cannot be used is in
 * tile57_chart_report. A file that is no chart fails the open.
 *
 * The chart file is read again when the rules run. A file that changed since the open
 * gives TILE57_ERR_IO: close the chart and open it again. */
tile57_status tile57_chart_open_tiles(const char *path, tile57_chart **out, tile57_error *err);

/* A ZIP whose charts open in place, with nothing unpacked to the disk. The handle has
 * the list of the entries and no chart data, and it keeps no file open. */
typedef struct tile57_zip tile57_zip;
tile57_status tile57_zip_open(const char *path, tile57_zip **out, tile57_error *err);

/* Charts from the ZIP can stay open longer than the handle. NULL is a no-op. */
void tile57_zip_close(tile57_zip *zip);

/* tile57_chart_open_tiles for the entry `name` of an open ZIP: a base file (.000), with
 * the name that tile57_zip_list gives. Its updates come from the same ZIP. Some threads
 * can open charts of one handle at the same time.
 *
 * The rules read the chart in the ZIP again. A ZIP that is gone or has other data
 * then gives an error from that call and in tile57_chart_tiles_status, and never an
 * empty tile. */
tile57_status tile57_zip_open_tiles(tile57_zip *zip, const char *name, tile57_chart **out,
                                    tile57_error *err);

/* The rows of tile57_inventory_open for the charts and updates in an open ZIP, in the
 * order of their names. `path` is the name of the entry, and `bytes` its size when it is
 * unpacked. An entry that is damaged or is no chart has a reason. The ZIP can close
 * before the inventory. The call reads each entry once, so keep it off the thread of the
 * window. Read and close the result as each other inventory. */
tile57_status tile57_zip_inventory(tile57_zip *zip, tile57_inventory **out, tile57_error *err);

/* What happened when a chart from tile57_chart_open_tiles last had to be made ready or
 * to make a tile: TILE57_OK, or the error with its reason in err. A call of the
 * compositor that needs a chart which fails gives an error too, and never an
 * empty tile. The host finds the chart with this call. It can close the
 * compositor and open one without that chart. The next call for a tile tries the
 * chart again, but not after its rules failed (TILE57_ERR_RENDER). The answer is
 * about the last tile, so a good tile for another thread clears the reason. The
 * error of the call that failed has it too. TILE57_OK for each other chart. */
tile57_status tile57_chart_tiles_status(const tile57_chart *chart, tile57_error *err);

/* The memory in bytes that all charts from tile57_chart_open_tiles can have together
 * for what the rules made and for the tiles. Over it, the charts that were not used
 * for the longest time let it go, and the rules run again when such a chart is
 * needed. A chart in use stays, so a call can take more for a moment. The outline of
 * each open chart is not in it, about 0.3 MB for a chart. The start value is 768 MB,
 * and 256 MB on a system with 32 bits. A host can call it at any time. */
void tile57_set_tiles_memory(size_t bytes);

/* An optional, private S-57 cache. The current source and its updates
 * are required on every open. Pass NULL and zero for a first open.
 * The function borrows the input buffer for this call only.
 * Missing, stale and corrupt entries fall back to checked source data.
 * Native S-101 opens normally with caching disabled. The optional
 * cache_status describes a successful open. */
enum {
    TILE57_CACHE_DISABLED = 0,
    TILE57_CACHE_MISS = 1,
    TILE57_CACHE_HIT = 2,
    TILE57_CACHE_STALE = 3,
    TILE57_CACHE_INVALID = 4
};
tile57_status tile57_chart_open_cached_source(const char *path, const uint8_t *cache, size_t len,
                                             tile57_chart **out, int *cache_status, tile57_error *err);

/* After a miss, stale entry or invalid entry, obtain a replacement.
 * The caller chooses when to write it, for example after the first frame.
 * Free with tile57_free. Only reuse bytes this installation created.
 * The cache checks for accidental corruption. It cannot authenticate data. */
tile57_status tile57_chart_source_cache(tile57_chart *chart, uint8_t **out, size_t *out_len,
                                       tile57_error *err);

/* Open a baked PMTiles archive from in-memory bytes (e.g. straight from
 * tile57_bake_chart_bytes, before any file exists). Bytes are copied. */
tile57_status tile57_chart_open_bytes(const uint8_t *pmtiles, size_t len,
                                tile57_chart **out, tile57_error *err);

/* Vector-tile encodings an archive can store (reported in
 * tile57_info.tile_type; the engine bakes MLT). */
typedef enum {
    TILE57_TILE_TYPE_MVT = 1, /* Mapbox Vector Tile */
    TILE57_TILE_TYPE_MLT = 2, /* MapLibre Tile (the bake default) */
} tile57_tile_type;

/* What is in the chart: the object of tile57_enc_report with one chart, from the
 * report that the bake wrote in the archive. `source` is null, and `complete`
 * false, for an archive that does not say: an older bake, a raster chart, or the
 * archive of another program. TILE57_OK with the JSON in *out / *out_len (free
 * with tile57_free). */
tile57_status tile57_chart_report(tile57_chart *chart, uint8_t **out, size_t *out_len,
                                  tile57_error *err);

/* Fixed chart metadata. Bounds/anchor validity are flagged (false -> those
 * fields are 0). tile_type is the archive's stored encoding (a
 * tile57_tile_type); a host passes it to tile57_style_template so the renderer
 * decodes the tiles correctly. native_scale is the compilation scale (1:N) the
 * bake embedded in the archive metadata; 0 = unknown (a composed/foreign
 * archive — derive the scale from the zoom band instead).
 *
 * is_raster separates a raster archive (a baked RNC, or imagery) from a
 * vector chart. Both open, and both carry coverage and a scale, so nothing
 * else here tells them apart. tile_type cannot carry it: TILE57_TILE_TYPE_MLT
 * is 2, and 2 is PNG in the PMTiles header. A host that composes vector charts
 * must skip an archive with is_raster set, or the tiles decode as a format
 * they are not. */
typedef struct {
    uint8_t  min_zoom, max_zoom;
    uint32_t bands;                                       /* bitmask of navigational bands present */
    bool     has_bounds; double west, south, east, north; /* as in tile57_inventory_row: east can be above 180 */
    bool     has_anchor; double anchor_lat, anchor_lon, anchor_zoom;
    uint8_t  tile_type;                                   /* tile57_tile_type */
    int32_t  native_scale;
    bool     is_raster;                                  /* tiles are images, not vector tiles */
    uint32_t skipped_cells; /* cells handed to the open that produced no chart.
                         * The open succeeds while one parses, so this tells a
                         * chart set with a gap in it from a complete one.
                         * Set on a chart opened from ENC source. The opens
                         * this header exports are archive-backed, where it
                         * stays 0; the engine names each dropped cell on
                         * stderr as it goes. Appended for ABI-append-safety; a
                         * zeroed struct reads 0. */
    bool     outdated;                                   /* as in tile57_inventory_row */
} tile57_info;
void tile57_chart_get_info(tile57_chart *chart, tile57_info *out);

/* The distinct SCAMIN denominators present in the chart (read from the archive
 * metadata), ascending — the host publishes these so its style builds one
 * native fractional-minzoom bucket layer per value (features honour their 1:N
 * min-display-scale at zero per-zoom cost). TILE57_OK with *out pointing at
 * *out_len int32 values, or NULL/0 when the chart has none. Free *out with
 * tile57_free. */
tile57_status tile57_chart_scamin(tile57_chart *chart, int32_t **out, size_t *out_len,
                            tile57_error *err);

/* The label languages the chart states besides English, as ISO 639-2 codes,
 * ascending. A host offers the mariner these and nothing else: a
 * tile57_mariner.preferred_language outside the set draws the portrayed name,
 * except on an S-57 chart, whose single national name is coded "und" and
 * answers any language. TILE57_OK with *out pointing at *out_len
 * NUL-terminated codes, or NULL/0 when the chart states none. One allocation
 * holds the pointer array and the codes; free *out with tile57_free. */
tile57_status tile57_chart_languages(tile57_chart *chart, const char *const **out,
                            size_t *out_len, tile57_error *err);

/* The chart's M_COVR(CATCOV=1) data-coverage polygons, from the coverage the
 * bake embedded in the archive metadata — the real coverage a host reports so
 * a quilt fills gaps to coarser charts (vs. the bounding box). ring() is called
 * once per polygon with its exterior ring as `npts` interleaved lon,lat
 * doubles (valid only during the call). A chart whose archive embeds no
 * coverage (a composed/foreign archive) is TILE57_OK with no calls. */
typedef struct {
    void *ctx;
    void (*ring)(void *ctx, const double *lonlat, size_t npts);
} tile57_coverage_cb;
tile57_status tile57_chart_coverage(tile57_chart *chart, const tile57_coverage_cb *cb,
                              tile57_error *err);

/* The chart's own stored tile at (z,x,y), decompressed (MLT or MVT per
 * tile57_info.tile_type), with NO composition — the per-archive primitive for
 * an embedder writing its own compositor. TILE57_OK with the bytes in *out /
 * *out_len (free with tile57_free); NULL/0 when the archive has no tile
 * there. */
tile57_status tile57_chart_tile(tile57_chart *chart, uint8_t z, uint32_t x, uint32_t y,
                          uint8_t **out, size_t *out_len, tile57_error *err);

/* The display settings of the mariner, defined below. */
typedef struct tile57_mariner tile57_mariner;

/* Cursor object-query (S-52 §10.8 pick): feature() is invoked once per feature
 * the point (lon,lat) falls in — an area you are inside, a line within a small
 * radius, or a symbol whose drawn mark covers the point. A buoy's or beacon's
 * mark stands above its charted position, and the pick follows what is drawn.
 * Each call carries the S-57 object-class acronym, the attribute JSON
 * (acronym -> value), and the source chart name. A depth of a contour or a depth
 * area that NOAA made in whole feet also has its foot, such as "DRVAL1":"3.6",
 * "DRVAL1_FT":"12": a host that shows feet takes that one, and does not convert the
 * meters. Pointers are valid only for the duration of the call. */
typedef struct {
    void *ctx;
    void (*feature)(void *ctx, const char *cls, size_t cls_len,
                    const char *s57, size_t s57_len,
                    const char *chart, size_t chart_len);
} tile57_query_cb;
/* `zoom` is the current view's web-mercator zoom: the query reads the tile at
 * that zoom, so it reports the features actually DISPLAYED there
 * (SCAMIN-bucketed) and the pick tolerance tracks on-screen distance. It is the
 * zoom of the views below, with tiles of 256 px: a host whose map has tiles of
 * 512 px (MapLibre) gives its own zoom + 1.
 *
 * An object answers within 17 px of the point. A line counts from its middle and not from
 * its edge, however wide it is.
 *
 * `m` has the settings of the view. The query then reports only what the view
 * shows (S-52 PresLib 10.8, rule 7): no object of a display category or a viewing
 * group that is off, or outside its dates. An object counts when one part of it
 * shows, so a buoy whose text is off is there. NULL reports each object at this
 * scale, for a tool that looks at the data of a chart. */
tile57_status tile57_chart_query(tile57_chart *chart, double lon, double lat, double zoom,
                                 const tile57_mariner *m, const tile57_query_cb *cb,
                                 tile57_error *err);

/* How far the water of the chart goes from (lon,lat), for an effect that must
 * stay on the water, such as the ripple of a touch. It fills out[0..count] with
 * a distance for each direction, in the pixels of a view at `zoom`, as the pick
 * counts them. The first direction is `bearing`, in degrees from north, and the
 * others follow clockwise around the whole circle. A distance is at most max_px,
 * and at most 64. The water is that of the depth areas and the dredged areas,
 * less the land. 0 is a point on land, or with no chart.
 *
 * It is for a picture, and not for navigation: an area that falls dry counts as
 * water, and rocks, wrecks, and depths do not count. */
tile57_status tile57_chart_water(tile57_chart *chart, double lon, double lat, double zoom,
                                 double max_px, double bearing, float *out, size_t count,
                                 tile57_error *err);

/* The decoded pick report for one queried feature. Compose it from the class,
 * the cell name, and the attribute JSON of a query callback. *out is JSON
 * (free with tile57_free):
 *   {"title","subtitle","chip","notes":[...],
 *    "rows":[{"label","value","depth","file","picture"}...],
 *    "footnote","empty":"none"|"source"}
 * The title is the object's key fact (a light's characteristic, a depth
 * area's range). The rows are decoded through the S-57 and S-101 catalogues.
 * A value that no catalogue contains passes through unchanged. The "empty"
 * field appears only when there is nothing to read. */
tile57_status tile57_s57_report(const char *cls, size_t cls_len,
                          const char *cell, size_t cell_len,
                          const char *attrs, size_t attrs_len,
                          uint8_t **out, size_t *out_len, tile57_error *err);

/* ---- mariner settings ------------------------------------------------------
 *
 * The mariner's S-52 display options: shared by the view renderers below
 * (evaluated live per render) and the style builders in section 6 (baked into
 * the style JSON). Fill it from your UI, or start from
 * tile57_mariner_defaults. */

typedef enum { TILE57_SCHEME_DAY=0, TILE57_SCHEME_DUSK=1, TILE57_SCHEME_NIGHT=2 } tile57_scheme;
typedef enum { TILE57_DEPTH_METERS=0, TILE57_DEPTH_FEET=1 } tile57_depth_unit;
typedef enum { TILE57_BOUNDARY_SYMBOLIZED=0, TILE57_BOUNDARY_PLAIN=1 } tile57_boundary_style;

struct tile57_mariner {
    tile57_scheme scheme;
    double shallow_contour, safety_contour, deep_contour, safety_depth;
    bool four_shade_water;
    tile57_depth_unit depth_unit;
    bool display_base, display_standard, display_other;
    bool data_quality, show_inform_callouts, show_meta_bounds, show_isolated_dangers_shallow;
    tile57_boundary_style boundary_style;
    bool simplified_points, show_full_sector_lines;
    bool text_names, show_light_descriptions, text_other;
    bool date_dependent, highlight_date_dependent;
    char date_view[9]; /* "YYYYMMDD", "today", or "" (no viewing date: no
                        * object is hidden by its dates). Any other text is
                        * TILE57_ERR_BADARG. */
    bool ignore_scamin; /* no feature is hidden by its smallest scale (SCAMIN),
                         * the switch of S-52 PresLib 10.4.2. */
    double size_scale;  /* physical-scale multiplier applied to icon-size /
                         * line-width / text-size (@2x, physical calibration).
                         * NOT an S-52 setting. 1.0 = catalogue sizes verbatim. */
    const int32_t *viewing_groups_off; /* S-52 §14.5 fine-grained viewing-group control:
                         * a DENY-LIST of the raw `vg` ids the mariner turned OFF. The
                         * list hides a symbol by its second group too: 27050 topmarks,
                         * 90011 marks of low accuracy, 90022 marks of dates. A text
                         * group (21, 26, 29, ...) hides its texts; the important
                         * texts (11) always show. The
                         * pointee must outlive the call it is passed to. NULL/len 0 ->
                         * every viewing group shown. */
    uint32_t viewing_groups_off_len;
    bool scamin_filter_gate; /* gate SCAMIN with a live client-driven filter instead of
                         * per-value bucket layers — one *_scamin layer per render-type
                         * (no minzoom buckets); the client rewrites the SCAMIN clause on
                         * boundary crossings. NOT an S-52 setting. Default false. */
    bool show_overscale; /* S-52 §10.1.10.2: the pattern AP(OVERSC01) of vertical
                         * lines on the ground of a chart that is shown at 2 times
                         * its compilation scale or more, beside a finer chart. A
                         * compositor adds it, viewing group 21030. Default true. */
    double text_size_scale;    /* extra size multiplier for TEXT labels, on top of
                         * size_scale. The engine scales the glyph and its collision
                         * box together, so enlarged labels still declutter correctly.
                         * NOT an S-52 setting. Appended for ABI-append-safety; 0 (an
                         * un-set field) is read as 1.0 = no extra scale. */
    double sounding_size_scale; /* extra size multiplier for SOUNDINGS, on top of
                         * size_scale. Scales each digit AND its spacing together
                         * (soundings arrive as one sprite per digit, so a host cannot
                         * do this itself). NOT an S-52 setting. Appended for
                         * ABI-append-safety; 0 is read as 1.0. */
    uint8_t soundings; /* spot soundings, INDEPENDENT of the display category.
                         * S-52 files SOUNDG under OTHER, but every ECDIS gives
                         * soundings their own switch and the everyday setting is
                         * STANDARD + soundings ON. Without this a host has to enable
                         * the whole OTHER category just to see soundings, and takes
                         * the seabed, the cables and the rest of the low-priority
                         * clutter with it.
                         *   0 = follow the display category (the old behaviour)
                         *   1 = show soundings whatever the category says
                         *   2 = hide soundings whatever the category says
                         * Appended for ABI-append-safety: a zeroed struct means 0. */
    double device_scale; /* device pixels per reference pixel — the HiDPI framebuffer
                         * density the SURFACE paths are drawn at (2.0 on a Retina
                         * backing store). NOT an S-52 setting, and NOT a mariner
                         * preference: it describes the DISPLAY, where size_scale
                         * describes the mariner's taste. The two multiply.
                         *
                         * State it whenever you draw at anything but 1x. The surface
                         * callbacks hand you reference-px sizes for text and symbols
                         * and let YOU draw them; if you then draw at 2x without saying
                         * so, the engine has sized every label's collision box for
                         * glyphs half the size you actually paint, and a view it
                         * decluttered cleanly arrives overlapping. Setting this sizes
                         * the glyph AND its collision box in the units you draw in.
                         * Do NOT fold the density into size_scale instead: that also
                         * works, but it conflates the display with the mariner's own
                         * size preference and the two need to stay separable.
                         *
                         * The pixel outputs (_png / _pdf / _canvas) IGNORE this: the
                         * engine rasterizes those itself, so the density is already in
                         * the width/height asked for.
                         * Appended for ABI-append-safety; 0 is read as 1.0. */
    bool chart_over_image; /* CHART OVER PICTURE. A raster chart — satellite
                         * imagery the mariner supplied, or an RNC — is drawn
                         * BENEATH this one (see tile57_raster_chart_*), and the
                         * chart's opaque area fills would hide all of it. With
                         * this set the DEPARE / DRGARE / UNSARE / LNDARE fills
                         * and the no-data background drop out, and everything
                         * the picture cannot carry stays: every depth contour
                         * (the safety contour with its emphasis), every point
                         * symbol, lights and their sectors, soundings, text, and
                         * every boundary already drawn as a line or a pattern.
                         *
                         * It also engages the S-52 §10.3.4.2 DisplayPlane
                         * precedence, which the clause conditions on an image
                         * being present beneath the chart. `radar_overlay` keeps
                         * meaning radar; both satisfy the same gate.
                         *
                         * This is a REAL REDUCTION in what the chart tells a
                         * mariner — the colour-banded "is this water safe" read
                         * goes with the fills, leaving the safety contour to
                         * carry that message alone — so a host MUST show that it
                         * is on. It is not a host-side alpha: S-52 colours are
                         * specified values and blending them produces colours the
                         * spec does not name.
                         * Appended for ABI-append-safety; a zeroed struct is off. */
    char preferred_language[4]; /* The mariner's label language, an ISO 639-2
                         * code such as "zho", or "" for the portrayed name. A
                         * code the chart states draws that language's name. Any
                         * other code still draws an S-57 national name (NOBJNM),
                         * because S-57 records no language for it.
                         * The bake stores each language the chart states beside
                         * the portrayed name, so this switches without a
                         * re-bake. Appended for ABI-append-safety; a zeroed
                         * struct keeps the portrayed name. */
    bool official_text; /* Labels in the form of the S-101 rules: "by" and "bn"
                         * before the name of a buoy and a beacon, and the seabed
                         * as an abbreviation ("S"). Off, the default, shows the
                         * name alone and the seabed in words ("sand"). The bake
                         * stores the two forms, so this switches without a
                         * re-bake. Appended for ABI-append-safety; a zeroed
                         * struct is off. */
    bool shallow_pattern; /* The shallow water pattern DIAMOND1 on each depth area
                         * that is not deeper than the safety contour (S-52
                         * PresLib 10.5.7). It helps to tell the two sides of the
                         * safety contour apart at night. Default false. The
                         * viewing group is 90000. Appended for ABI-append-safety;
                         * a zeroed struct is off. */
    bool north_up;      /* The view has north up now. NOT an S-52 setting. The sign of
                         * an area, such as "no anchoring", shows only where it lies in
                         * its area. It stays upright, so in a turned view it can lie
                         * over another edge. With false, the scale limit of the sign is
                         * right for each turn, and the sign shows later. Set true while
                         * the view has north up, and make the scene or the style again
                         * when that changes. A picture (_png, _pdf) has north up and
                         * ignores this. Appended for ABI-append-safety; a zeroed struct
                         * is false. */
};

/* Fill *m with the canonical default mariner settings (so a host needn't
 * hardcode them). date_view is set to "" (no viewing date).
 *
 * The depths, the water shades, the dangers, and the symbols have the start
 * values of the S-101 Portrayal Catalogue: the safety contour and the safety
 * depth are 30 m, the water has two shades, the boundaries are plain, and the
 * dangers in shallow water are on. A host for smaller boats sets its own.
 *
 * A call that takes a mariner returns TILE57_ERR_BADARG when a contour or
 * safety depth is not finite, when a size or device scale is not finite or is
 * above 64, or when viewing_groups_off_len is above 65536. */
void tile57_mariner_defaults(tile57_mariner *m);

/* How far to dim a picture drawn beneath the chart, 0..1, for `m`'s colour
 * scheme. Stated here so every host dims the same way: a daylight photograph at
 * full brightness destroys the dark adaptation the dusk and night schemes exist
 * to protect, and the chart drawn over it would be the only dark thing on a
 * bright display. Multiply the picture's RGB by this. */
float tile57_mariner_image_dim(const tile57_mariner *m);

/* ---- view renders ----------------------------------------------------------
 *
 * All four render the SAME scene for a VIEW — centre (lon, lat) + fractional
 * zoom + pixel size — and differ only in what they emit. `m` NULL = canonical
 * defaults. width/height must be 1..16384; larger or zero is
 * TILE57_ERR_BADARG. lon, lat and zoom must be finite and |lon| at most 36000
 * (rotation and pixel ratio finite too), and zoom at most 24; else
 * TILE57_ERR_BADARG. The same rule holds for tile57_chart_query and
 * tile57_compose_query, but they take any finite zoom.
 *
 * A tile of the view that does not read is an error, and there is no picture: with a
 * gap it would look like open water. */

/* The view as a PNG, in *out / *out_len (free with tile57_free). */
tile57_status tile57_chart_png(tile57_chart *chart, double lon, double lat, double zoom,
                         uint32_t width, uint32_t height,
                         const tile57_mariner *m,
                         uint8_t **out, size_t *out_len, tile57_error *err);

/* A frame: one finished picture, kept so that the host can paint a part of it
 * again, for example where an overlay moved. The chart is borrowed only for
 * the call. m = NULL selects the defaults. A frame does not follow a change of
 * the data, the settings, the palette, or the camera: make a new one. A tile of
 * an archive that cannot be read is an error, and not a gap in the picture.
 * Close each frame with tile57_frame_close. */
typedef struct tile57_frame tile57_frame;

/* The frame of one chart, or of several charts from tile57_chart_open_source
 * with one edition of each cell. The charts together draw as one picture: the
 * more detailed chart has the ground where the view reaches its scale. */
tile57_status tile57_chart_frame(tile57_chart *const *charts, size_t n,
                                 double lon, double lat, double zoom, uint32_t width, uint32_t height,
                                 const tile57_mariner *m, tile57_frame **out, tile57_error *err);

/* The frame of a compositor of archives. */
tile57_status tile57_compose_frame(tile57_compose *compose,
                                   double lon, double lat, double zoom, uint32_t width, uint32_t height,
                                   const tile57_mariner *m, tile57_frame **out, tile57_error *err);

/* Repaint only the rectangle [x,x+w) by [y,y+h), measured in pixels from
 * the top left. It must fit inside the picture and have nonzero dimensions.
 * *out receives w*h*4 bytes of straight-alpha RGBA8 in row order. Free it
 * with tile57_free. If non-null, draws receives the number of retained
 * drawing operations submitted to the rasterizer for that rectangle. */
tile57_status tile57_frame_rgba(const tile57_frame *frame, uint32_t x, uint32_t y,
                                uint32_t w, uint32_t h, uint8_t **out, size_t *out_len,
                                size_t *draws, tile57_error *err);
void tile57_frame_close(tile57_frame *frame);

/* The view as a deterministic single-page vector PDF (1 px = 1 pt, 72 dpi;
 * vector fills + native strokes + glyph-outline text), in *out / *out_len
 * (free with tile57_free). */
tile57_status tile57_chart_pdf(tile57_chart *chart, double lon, double lat, double zoom,
                         uint32_t width, uint32_t height,
                         const tile57_mariner *m,
                         uint8_t **out, size_t *out_len, tile57_error *err);

/* ---- callback Canvas: the pixel-space callback twin ------------------------
 * The same view painted through a table of C function pointers instead of
 * rasterising to PNG — the embedder (e.g. a GPU chart app) feeds these to its
 * own renderer. Geometry is emitted in canvas PIXEL space (y down), in final
 * paint order; colours are fully resolved for the active palette. */
typedef struct { float x, y; } tile57_point;   /* canvas pixels */
/* A resolved straight-alpha colour, packed 0xRRGGBBAA.
 *
 * Deliberately a SCALAR, not a 4-byte struct. Passing a small extern struct BY
 * VALUE across a callconv(.c) boundary is miscompiled by zig 0.16 on aarch64 in
 * every optimized build mode (ReleaseFast/ReleaseSafe zero the argument,
 * ReleaseSmall passes garbage; Debug is correct), which silently reached hosts
 * as fully transparent fills, lines and text. A uint32_t is passed in a
 * register and is correct in every mode. */
typedef uint32_t tile57_color;
#define TILE57_COLOR_R(c) ((uint8_t)((c) >> 24))
#define TILE57_COLOR_G(c) ((uint8_t)((c) >> 16))
#define TILE57_COLOR_B(c) ((uint8_t)((c) >>  8))
#define TILE57_COLOR_A(c) ((uint8_t)((c) & 0xFFu))
#define TILE57_COLOR(r, g, b, a) \
    (((uint32_t)(r) << 24) | ((uint32_t)(g) << 16) | ((uint32_t)(b) << 8) | (uint32_t)(a))
/* A multi-ring path: flat vertex array `pts`; ring k spans
 * [ring_starts[k], ring_starts[k+1]) (last runs to `n`). Rings closed implicitly. */
typedef struct {
    const tile57_point *pts;  uint32_t n;
    const uint32_t *ring_starts;  uint32_t ring_count;
} tile57_rings;
/* The paint table. Every callback gets `ctx` back verbatim. Calls arrive in
 * paint order (no priority key needed). */
typedef struct {
    void *ctx;
    /* Fill closed rings; even_odd != 0 selects the even-odd rule. */
    void (*fill_path)   (void *ctx, const tile57_rings *rings, tile57_color color, int even_odd);
    /* Stroke polylines width_px wide; dash on/off in px (0,0 = solid). */
    void (*stroke_path) (void *ctx, const tile57_rings *rings, float width_px,
                         float dash_on, float dash_off, tile57_color color);
    /* Fill rings with a repeating RGBA8 pattern cell (pw*ph*4 bytes). The cell
     * repeats from the corner of the canvas. Its pixels hold the start of the
     * pattern, which is a place of the chart, so they change in a pan. */
    void (*fill_pattern)(void *ctx, const tile57_rings *rings, uint32_t pw, uint32_t ph,
                         const uint8_t *rgba);
    /* Draw a shaped label as flattened outline rings (px), optional halo
     * (halo.a == 0 => none). */
    void (*draw_glyphs) (void *ctx, const tile57_rings *outline, tile57_color color,
                         tile57_color halo, float halo_px);
} tile57_canvas_cb;
tile57_status tile57_chart_canvas(tile57_chart *chart, double lon, double lat, double zoom,
                            uint32_t width, uint32_t height,
                            const tile57_mariner *m,
                            const tile57_canvas_cb *canvas, tile57_error *err);

/* ---- world-space Surface callback: the GPU vector twin ---------------------
 * The same view emitted as a WORLD-SPACE, semantically TAGGED stream rather
 * than resolved pixels: area/line geometry in web-mercator [0,1] (y down);
 * point symbols and text as a WORLD anchor + a LOCAL outline in reference px
 * (a constant screen size); every draw call tagged with its feature's S-57
 * class and SCAMIN. A GPU host applies its own view transform, pins
 * symbols/text at the anchor, and culls by SCAMIN per frame — so pan and zoom
 * re-portray NOTHING. */
typedef struct { double x, y; } tile57_world_point;  /* web-mercator [0,1], y down */
typedef struct { float  x, y; } tile57_local_point;  /* anchor-relative reference px */

typedef struct {
    const tile57_world_point *pts;  uint32_t n;
    const uint32_t *ring_starts;    uint32_t ring_count;
} tile57_world_rings;
typedef struct {
    const tile57_local_point *pts;  uint32_t n;
    const uint32_t *ring_starts;    uint32_t ring_count;
} tile57_local_rings;

/* What a rotatable draw call's rotation is referenced to (MapLibre's
 * rotation-alignment — the same model tile57's own style output emits).
 *
 * VIEWPORT: the angle is SCREEN-relative. A host with a rotated view must NOT
 *           add its view rotation — the mark stays upright on screen, so a buoy
 *           stays the right way up and a label stays readable. The default for
 *           anchored symbols and ordinary labels.
 * MAP:      the angle is CHART-relative (referenced to north, or to a line
 *           tangent). A host with a rotated view ADDS its view rotation, so the
 *           mark turns with the chart. This is the engine's ORIENT / linestyle
 *           `rot_north`, and it is what a depth-contour value must follow. */
typedef enum { TILE57_ALIGN_VIEWPORT = 0, TILE57_ALIGN_MAP = 1 } tile57_rot_align;

/* The S-52 display category a feature belongs to — the axis the mariner's
 * display_base / display_standard / display_other settings select on. A feature
 * only reaches the surface if its category is enabled, so this says WHICH of the
 * enabled categories it came in on. Display base is the never-hide set (the
 * safety-of-navigation minimum): SCAMIN is not applied to it. */
typedef enum {
    TILE57_DISPLAY_BASE = 0, TILE57_DISPLAY_STANDARD = 1, TILE57_DISPLAY_OTHER = 2
} tile57_display_category;

/* S-101 DisplayPlane: whether the feature is over or under a radar picture. With a
 * radar picture on the display, and only then, it outranks display_priority in paint
 * order (S-52 PresLib §10.3.4.2). The value does not depend on the setting
 * radar_overlay. The paint_key has the condition in it. */
typedef enum {
    TILE57_PLANE_UNDER_RADAR = 0, TILE57_PLANE_OVER_RADAR = 1
} tile57_display_plane;

/* The feature the following draw calls belong to. `cls` is the S-57 object-class
 * acronym (NUL-terminated; "" if none); `scamin` is the SCAMIN 1:N denominator
 * (<= 0 => always visible); `display_category` is the feature's display category
 * — a host that applies SCAMIN itself must skip it when display_category ==
 * TILE57_DISPLAY_BASE.
 * The scale 1:N of a view is 591845119 * cos(latitude) / 2^zoom, for a pixel of
 * 0.2645 mm, and a feature shows while N <= scamin.
 * The sign of an area that stands beside the middle of it, such as "no anchoring",
 * can have a lower number than the SCAMIN of its chart: at a smaller scale, it would
 * lie outside of its area. The number is for the size_scale and the north_up of the
 * mariner settings. A host that enlarges the signs by itself must give that factor to
 * the engine as size_scale, or a sign shows too early.
 *
 * `display_plane` and `display_priority` are the two paint-order axes, in that
 * order of precedence (see the draw table below). `display_priority` is the
 * S-101 catalogue DrawingPriority, 0..30. The engine has ALREADY sorted the call
 * stream by both, so they are here for a host that re-buckets the stream into
 * its own batches and has to rebuild the order.
 *
 * NOTE: `display_priority` was called `plane` before, then `draw_prio`. The
 * original name was simply wrong — it never carried DisplayPlane. That axis is
 * now transmitted properly, as `display_plane`. */
typedef struct {
    const char *cls;
    int64_t scamin;
    int32_t display_priority;
    tile57_display_plane display_plane;
    tile57_display_category display_category;
    /* Paint-order key for THIS draw call — the engine's own ordering, folded into
     * one comparable integer: text last, then DisplayPlane (radar overlay only),
     * then display priority, then geometry class. Strictly non-decreasing across
     * the call stream.
     *
     * This is what a batching host should bucket on. Do NOT decode it — the
     * packing is the engine's to change; compare it and nothing else. It is
     * meaningful only within one scene, and bounded by TILE57_PAINT_KEY_MAX so a
     * host can size a bucket array. */
    uint32_t paint_key;
} tile57_feature;

/* One past the largest tile57_feature.paint_key. */
#define TILE57_PAINT_KEY_MAX 744u

/* Draw table. Pointers are valid only for the duration of the call; ctx is
 * passed back verbatim.
 *
 * CALLS ARRIVE IN S-52 PAINT ORDER. The engine buffers the scene and sorts it
 * before calling you: class-major (areas, then area patterns, then lines, then
 * point symbols, then soundings, then text — a fill never covers a line whatever
 * its priority), and by S-52 draw priority within a class. Draw them in the order
 * you receive them and the result is correct; you do not need to sort.
 *
 * BUT ONLY IF YOU PRESERVE THAT ORDER. A GPU renderer normally batches by DRAW
 * TYPE — all fills, then all sprites, then all text — to minimise pipeline
 * switches, and batching REORDERS the stream: it lifts every call of one type out
 * of the sequence the engine put it in. That silently breaks global paint order
 * again (an area pattern jumps over the lines drawn above it, a tessellated
 * symbol and an atlas sprite swap places), and it breaks it in a way that looks
 * plausible on a sparse chart and wrong on a dense one. If you batch, sort each
 * batch by `display_priority` yourself and draw the batches in the class order above.
 * That is what `display_priority` is still there for.
 *
 * A host that batches PER TILE must go further: sorting within a tile still
 * leaves paint order broken across tiles, because the tiles are drawn one after
 * another. Walk the priority bands OUTSIDE the tile loop, or a low-priority
 * symbol in one tile will cover a high-priority one in its neighbour. */
typedef struct {
    void *ctx;
    /* Filled area (world). even_odd != 0 selects the even-odd rule. */
    void (*fill_area)  (void *ctx, const tile57_feature *f, const tile57_world_rings *rings, tile57_color color, int even_odd);
    /* Stroked line (world); width in reference px, dash on/off px (0,0 solid). */
    void (*stroke_line)(void *ctx, const tile57_feature *f, const tile57_world_rings *lines, float width_px, float dash_on, float dash_off, tile57_color color);
    /* Point symbol: world anchor + local outline (px). even_odd for compound
     * glyphs; stroke_w > 0 => the rings are a polyline stroked stroke_w px wide.
     * The outline arrives ALREADY rotated to the symbol's angle; `align` says
     * whether that angle is chart-relative — MAP => additionally rotate the
     * outline by the view rotation (ORIENT symbols, linestyle bricks); VIEWPORT
     * => leave it upright on screen (the common navaid case). */
    void (*draw_symbol)(void *ctx, const tile57_feature *f, tile57_world_point anchor, const tile57_local_rings *rings, tile57_color color, int even_odd, float stroke_w, tile57_rot_align align);
    /* Text: world anchor + local glyph outlines (px, even-odd) + halo
     * (halo.a == 0 => none). The glyphs arrive ALREADY rotated; `align` says
     * whether that angle is chart-relative — MAP => additionally rotate by the
     * view rotation (a depth-contour value follows its contour); VIEWPORT => the
     * label stays upright on screen (the ordinary case).
     * `text_group` is the label's S-52 text group (§14.5) — a property of the
     * LABEL, not the feature, since one feature can carry several labels in
     * different groups. Group 11 is IMPORTANT TEXT: it ignores the mariner's
     * text switches and always shows, so a host wanting it larger/bold keys on
     * this. 21/26/29 are names, 23 light descriptions; 0 = none. */
    void (*draw_text)  (void *ctx, const tile57_feature *f, tile57_world_point anchor, const tile57_local_rings *glyphs, tile57_color color, tile57_color halo, float halo_px, tile57_rot_align align, int32_t text_group);
    /* Point symbol as a sprite: symbol name (ptr,len) to look up in the atlas
     * (tile57_bake_assets sprite_png/json), world anchor, rotation (deg), and the
     * symbol's un-rotated half-extent in reference px. Draw the atlas cell as a
     * quad of that half-size, centred on the anchor, at `rot_deg + (align == MAP
     * ? view_rotation : 0)`. NULL => symbols tessellate via draw_symbol instead.
     * (ABI-appended after the original vtable.) */
    void (*draw_sprite)(void *ctx, const tile57_feature *f, const char *name, size_t name_len, tile57_world_point anchor, float rot_deg, tile57_rot_align align, float half_w_px, float half_h_px);
    /* Area fill pattern: pattern name (ptr,len) to look up in the atlas ("pat:"
     * prefix) + the fill rings (world). Tile the cell across the polygon.
     *
     * Only the cell's SIZE is screen-referenced (a constant number of device px,
     * like a symbol); its ORIGIN is not. Anchor the tiling to WORLD space — derive
     * the pattern coordinate from the fragment's world position, never from its
     * screen position — so the pattern translates with the chart. A pattern phased
     * off screen coordinates stays nailed to the viewport while the seabed slides
     * underneath it, which reads as the chart moving and the fill not.
     * NULL => flat tint. */
    void (*draw_pattern)(void *ctx, const tile57_feature *f, const char *name, size_t name_len, const tile57_world_rings *rings);
    /* Text as a STRING for the host's SDF glyph atlas (tile57_bake_glyph_sdf):
     * world anchor + the anchor-relative baseline-left origin in px (ox,oy, with
     * alignment already applied) + UTF-8 text (ptr,len) + the glyph pixel size.
     * The host lays the string out from its glyph metrics and draws SDF quads,
     * rotating the whole run about the anchor by `rot_deg + (align == MAP ?
     * view_rotation : 0)` (a depth-contour value passes the tangent + MAP; an
     * ordinary label passes 0 + VIEWPORT and stays upright). `text_group` is the
     * label's S-52 text group, exactly as on draw_text (11 = important text).
     * `face` is the label-tier face — 0 regular, 1 bold, 2 italic — so a host
     * that keeps a glyph atlas per face (tile57_bake_glyph_sdf_face for the bold
     * and italic faces) selects the right one; a host with only the regular atlas
     * ignores it.
     * NULL => text tessellates via draw_text. Must be the LAST field. */
    void (*draw_text_str)(void *ctx, const tile57_feature *f, tile57_world_point anchor, float ox_px, float oy_px, const char *text, size_t text_len, float size_px, float rot_deg, tile57_rot_align align, tile57_color color, tile57_color halo, int32_t text_group, int32_t face);
} tile57_surface_cb;

tile57_status tile57_chart_surface(tile57_chart *chart, double lon, double lat, double zoom,
                             double rotation_rad, /* view rotation, radians CW; 0 = north-up */
                             uint32_t width, uint32_t height,
                             const tile57_mariner *m,
                             const tile57_surface_cb *surface, tile57_error *err);

/* ---- draw-ready GPU scenes -------------------------------------------------
 *
 * The callback surface above hands a host a STREAM of draw calls, in paint
 * order. A GPU host cannot draw that stream as it arrives: it has to batch by
 * pipeline, and batching destroys the order. So it ends up sorting the calls
 * back into order itself — which means owning a tessellator, a copy of the
 * geometry-class taxonomy, and a copy of the S-52 ordering rule. That is a
 * second scene, free to drift from the engine's, and it did drift: the same
 * spec bug (applying OVERRADAR precedence with no radar overlay present) had to
 * be found and fixed on both sides.
 *
 * tile57_chart_gpu_scene exists so that a host owns no scene and knows no S-52.
 * It hands over geometry ALREADY triangulated, ALREADY in paint order, and
 * ALREADY split into ranges that draw one pipeline at a time. Upload the three
 * buffers, then walk the ranges in order and draw each one. That is the whole
 * host obligation.
 *
 * What the host still owns: the camera, the shaders, and what to do with the
 * per-vertex `scamin` / `disp_cat` gates — those are per-frame, and baking them
 * in would force a rebuild on every zoom or category toggle. */

/* One vertex. (x, y) is WORLD position (web-mercator, [0,1], y down) — the
 * camera transforms it. (ox, oy) is an offset in REFERENCE PIXELS added in
 * SCREEN space after projection: zero for area interiors, +/- half-width for
 * line edges, and the glyph or symbol outline for marks. Keeping the two apart
 * is what lets a symbol hold a constant on-screen size while its anchor moves
 * with the chart, with no re-tessellation on zoom.
 *
 * A LINE EDGE always has map_align set. Its offset is the segment normal taken
 * in the chart's frame, so the host must turn it by the view rotation: turn it
 * and the line holds the pen width at every heading; leave it and the quad
 * shears to |cos(rotation)| of the pen — to nothing at all at 90 degrees. */
typedef struct {
    float x, y;      /* world position, [0,1] */
    float ox, oy;    /* screen-space offset, reference px */
    float scamin;    /* SCAMIN 1:N denominator, or the scale from which the sign of
                      * an area lies in it (see tile57_feature); 0 = always visible */
    uint8_t disp_cat;  /* S-52 display category: 0 base, 1 standard, 2 other */
    uint8_t map_align; /* nonzero = chart-relative: a rotated view must turn it */
    uint8_t _pad[2];
    uint8_t color[4]; /* straight-alpha RGBA, per-vertex — contiguous ranges of
                       * different colours can merge into ONE draw; the range's
                       * color field is advisory metadata now */
    float depth;     /* paint-order depth in (0,1): LATER paint = SMALLER
                      * (closer). Draw OPAQUE ranges (range flags bit 0)
                      * front-to-back, depth test LESS + write; then everything
                      * else in paint order, test LESS, no write. 0 = always
                      * passes. */
} tile57_gpu_vertex;

/* What a range draws. The host picks a pipeline from this and nothing more —
 * it is NOT the paint order. Ordering is paint_key and only paint_key. */
typedef enum {
    TILE57_GPU_AREA = 0,
    TILE57_GPU_PATTERN = 1,
    TILE57_GPU_LINE = 2,
    TILE57_GPU_SYMBOL = 3,
    TILE57_GPU_SOUNDING = 4,
    TILE57_GPU_TEXT = 5
} tile57_gpu_kind;

/* Sentinel for tile57_gpu_range.pattern on every range that is not a pattern. */
#define TILE57_GPU_NO_PATTERN 0xFFFFFFFFu

/* Which buffer + primitive a range draws from. Fills, lines and pattern
 * interiors are indexed triangles; symbols, soundings and text are textured
 * quads — a symbol is antialiased artwork and a label is an SDF glyph, neither
 * of which a flat triangle gives. */
typedef enum {
    TILE57_GPU_TRIANGLES = 0, /* range.first/count index the index buffer   */
    TILE57_GPU_QUADS     = 1  /* range.first/count are quad-buffer vertices */
} tile57_gpu_prim;

/* Which atlas texture a QUADS range samples. */
typedef enum {
    TILE57_GPU_ATLAS_NONE   = 0,
    TILE57_GPU_ATLAS_SPRITE = 1, /* the S-101 symbol atlas (tile57_bake_sprite_mln) */
    TILE57_GPU_ATLAS_GLYPH  = 2, /* SDF label-glyph atlas, regular (tile57_bake_glyph_sdf) */
    TILE57_GPU_ATLAS_GLYPH_BOLD   = 3, /* SDF glyph atlas, bold (tile57_bake_glyph_sdf_face 1) */
    TILE57_GPU_ATLAS_GLYPH_ITALIC = 4  /* SDF glyph atlas, italic (tile57_bake_glyph_sdf_face 2) */
} tile57_gpu_atlas;

/* One textured-quad vertex — a symbol sprite or an SDF glyph. (x, y) is the
 * WORLD anchor (camera-transformed, like tile57_gpu_vertex); (ox, oy) the
 * corner offset in reference px, already rotated; (u, v) the atlas UV. Six per
 * quad (two triangles), non-indexed. Anchor and offset stay split so the anchor
 * rides the chart while the artwork holds a fixed screen size under zoom.
 *
 * map_align: non-zero => the host adds its view rotation to (ox, oy) (an ORIENT
 * symbol, a linestyle brick, a depth-contour value). 0 => screen-upright.
 *
 * flip / tangent_q keep a rotated text run upright: a depth-contour value that
 * follows its contour sets flip=1 and tangent_q to the run's own angle quantized
 * over a full turn (angle = tangent_q / 256 * 2π). When flip is set, the host
 * negates (ox, oy) — a 180° turn about the anchor — for exactly the vertices
 * whose run, once the view rotation is added, would read into the screen's left
 * half-plane (cos(angle + view_rotation) < 0), so the number never appears
 * upside down. flip=0 leaves tangent_q unused. */
typedef struct {
    float x, y;      /* world anchor, [0,1] */
    float ox, oy;    /* screen-space corner offset, reference px */
    float u, v;      /* atlas UV, [0,1] */
    uint8_t color[4];/* straight-alpha; a sprite ignores it, an SDF glyph is tinted */
    float weight;    /* SDF sharpen: 0 for a sprite, >0 emboldens a glyph */
    float scamin;    /* as tile57_gpu_vertex */
    uint8_t disp_cat;
    uint8_t map_align;
    uint8_t flip;      /* 1 => flip the run 180° to stay upright (see above)   */
    uint8_t tangent_q; /* run angle over a full turn, tangent_q/256*2π         */
    float depth;     /* paint-order depth, same contract as the vertex's —
                      * linestyle-brick quads ride LOW paint bands and must
                      * lose to opaque fills above them */
} tile57_gpu_quad;

/* One area-fill pattern cell: RGBA8, w * h * 4 bytes, row-major. It is
 * rasterized at the scene's own screen density, so w and h ARE the on-screen
 * tiling period in device px — there is no separate period to apply.
 *
 * The host tiles it: sample the cell 1:1 in device px, PHASE-ANCHORED TO THE
 * WORLD ORIGIN rather than to the screen, so the pattern stays fixed to the
 * chart under a pan instead of swimming across it. The vertex (x, y) is all
 * that is needed to derive that phase. Tiling is left to the host because it
 * resolves per-fragment at the live camera scale; baking it into geometry would
 * mean re-tessellating on every zoom. */
typedef struct {
    uint32_t w, h;
    const uint8_t *rgba;
    size_t rgba_len;
} tile57_gpu_pattern;

/* A contiguous slice of ONE buffer drawing with ONE pipeline. Ranges arrive
 * already sorted by paint_key: draw them in order and the chart is correct.
 * `prim` says which buffer `first`/`count` address (indices vs quads); `atlas`
 * says which texture a QUADS range samples. */
typedef struct {
    /* Into the index buffer when prim==TRIANGLES, else the first vertex in the
     * quad buffer (6 per quad). */
    uint32_t first;
    uint32_t count;
    /* The engine's paint-order key. Already sorted by it; exposed so a host
     * batching ACROSS scenes can interleave them. Opaque — compare, never
     * decode. */
    uint32_t paint_key;
    /* Index into tile57_gpu_scene.patterns, or TILE57_GPU_NO_PATTERN. Set only
     * on TILE57_GPU_PATTERN ranges. */
    uint32_t pattern;
    /* Resolved RGBA for the palette the scene was built with. A sprite range
     * ignores it (the artwork is coloured); an SDF text range tints the glyph;
     * a pattern range's cell carries its own colours. */
    uint8_t color[4];
    uint8_t kind;  /* tile57_gpu_kind */
    uint8_t prim;  /* tile57_gpu_prim */
    uint8_t atlas; /* tile57_gpu_atlas (QUADS only) */
    uint8_t flags;   /* bit 0: OPAQUE (pattern-less triangles, all alpha 255) —
                      * eligible for the front-to-back depth-tested pass */
} tile57_gpu_range;

/* Draw-ready buffers for one view. Every pointer is BORROWED and stays valid
 * until tile57_gpu_scene_free; `owner` is opaque and must not be touched.
 *
 * The host uploads `vertices`+`indices` (the triangle buffers) and `quads` (the
 * sprite/SDF buffer) plus the two atlas textures it baked once
 * (tile57_bake_sprite_mln, tile57_bake_glyph_sdf), then walks `ranges` in order:
 * a TRIANGLES range draws indexed from the flat-colour pipeline (or, when
 * pattern != NO_PATTERN, the pattern pipeline with that cell); a QUADS range
 * draws 6*N vertices from the sprite or SDF pipeline per `atlas`. */
typedef struct {
    const tile57_gpu_vertex *vertices;
    size_t vertex_count;
    const uint32_t *indices;
    size_t index_count;
    const tile57_gpu_quad *quads;
    size_t quad_count;
    const tile57_gpu_range *ranges;
    size_t range_count;
    const tile57_gpu_pattern *patterns;
    size_t pattern_count;
    void *owner;
} tile57_gpu_scene;

/* ---- batching a scene into draw calls -------------------------------------
 *
 * Ranges arrive in paint order; a host still has to decide, per range, which
 * pipeline draws it, which atlas it samples, what the uniform block should say
 * and whether it folds into the previous draw. That reading of kind/prim/
 * atlas/pattern is the engine's, so tile57_gpu_batch() does it — the host keeps
 * its pipeline objects, its textures, its command encoder, and any extra pass
 * structure of its own. */

/* Which of the four pipelines draws an item. */
typedef enum {
    TILE57_GPU_PIPE_CHART   = 0, /* flat-colour triangles; colour per vertex   */
    TILE57_GPU_PIPE_PATTERN = 1, /* area fill tiled from a pattern cell        */
    TILE57_GPU_PIPE_SPRITE  = 2, /* symbol quads from the sprite atlas         */
    TILE57_GPU_PIPE_SDF     = 3  /* SDF glyph quads, with the halo tiers       */
} tile57_gpu_pipeline;

/* Per-frame host state the classification depends on — the scalars the engine
 * cannot derive from a scene. Zero-initialising this is NOT the default: it
 * would gate off text and soundings and claim no atlases. */
typedef struct {
    bool text_on;             /* mariner text switch; off drops TEXT ranges    */
    bool sound_on;            /* mariner soundings switch                      */
    bool exclude_opaque_tris; /* host draws those in its own depth pass first  */
    uint8_t atlas_have;       /* bit per tile57_gpu_atlas the host uploaded    */
    float halo[4];            /* palette background, for SDF label halos       */
} tile57_gpu_batch_opts;

/* One draw call. first/count index the same buffers tile57_gpu_range does, so a
 * merged draw is just a wider slice of them. The three uniform fields are the
 * only parts of the block that vary per draw: build the frame uniform once and
 * apply these over it. */
typedef struct {
    uint32_t first;
    uint32_t count;
    uint8_t prim;     /* tile57_gpu_prim                                       */
    uint8_t pipeline; /* tile57_gpu_pipeline                                   */
    uint8_t atlas;    /* tile57_gpu_atlas AFTER the missing-tier fallback      */
    uint8_t _pad;
    /* Index into the scene's patterns, or TILE57_GPU_NO_PATTERN. Look YOUR cell
     * texture up by this and derive the uniform's cell_px from its size — which
     * is why no pattern data is passed in. Comparing this index is equivalent to
     * comparing the dimensions it implies, so the merge stays correct without
     * them. A pattern whose cell never rasterized is yours to drop: only you
     * know what uploaded, and the flat fill underneath already drew. */
    uint32_t pattern;
    uint32_t cat_mask_or; /* OR into the uniform's cat_mask (soundings)        */
    float color[4];       /* the uniform's color (halo on SDF draws)           */
} tile57_gpu_draw;

/* Batch ranges into draw calls. Returns how many draws the batch HAS: a return
 * greater than `out_cap` means the buffer was too small and NOTHING should be
 * drawn from it, since a truncated batch is missing chart silently. Pass
 * out=NULL to ask for the count alone; `range_count` is always a safe capacity,
 * as draws only ever merge, never split.
 *
 * Takes only the ranges — the batcher needs no vertex, quad or pattern buffer,
 * so a host need not hold a whole scene alive to ask. Allocates nothing and
 * touches no GPU. */
size_t tile57_gpu_batch(const tile57_gpu_range *ranges, size_t range_count,
                        const tile57_gpu_batch_opts *opts,
                        tile57_gpu_draw *out, size_t out_cap);

/* The per-draw uniform block the reference shaders read, byte for byte.
 *
 * The engine never fills this in — every field is per-frame host state (camera,
 * live gates, pattern phase), and baking it into a scene would force a rebuild
 * on every zoom. It is declared here because the LAYOUT is not the host's to
 * choose: it is the other half of the vertex contract above, and a host that
 * lays it out differently gets silently wrong shading rather than an error.
 * Mirrors render/gpu.zig's Uniforms; its sizeof rides in
 * tile57_abi_gpu_layout() so a skew is caught at open. std140 and C agree on
 * this field order: color at 96, the block 128 bytes. */
typedef struct {
    float mvp[16];       /* column-major world ([0,1] web-mercator) -> clip    */
    float px_to_clip[2]; /* reference-px -> clip delta (the ox/oy channel)     */
    float size_scale;    /* density x mariner symbol size, on that channel     */
    float current_scale; /* the view's 1:N denominator, tested against scamin  */
    uint32_t cat_mask;   /* bit per disp_cat; a 0 clears that category         */
    float wrap_x;        /* camera centre world-x (the antimeridian wrap)      */
    float rot_sin;
    float rot_cos;
    /* SDF halo background — the active palette's NODATA, set per SDF range.
     * Read ONLY by the SDF fragment stage; the flat-colour and pattern
     * pipelines take their colour per vertex. */
    float color[4];
    float anchor_px[2];  /* pattern phase origin, framebuffer px               */
    float cell_px[2];    /* pattern cell period, framebuffer px                */
} tile57_gpu_uniforms;

/* Portray a view into the buffers above — the draw-ready twin of
 * tile57_chart_surface. The WHOLE view builds into ONE scene, so labels
 * declutter across it and a name cannot collide with itself over a tile seam.
 *
 * There is deliberately NO rotation parameter, for the same reason
 * tile57_chart_tile_surface has none: geometry stays north-up in world space
 * and the host applies the view rotation, so a course-up view that turns
 * continuously never has to have its scene rebuilt. The per-vertex map_align
 * flag is what keeps that invariant: it marks every offset that is stated in
 * the chart's frame — each line edge, and each mark that must turn with the
 * chart — and the host turns those, and only those, by the view rotation.
 *
 * An area whose own sign is outside of width x height has a sign in the part
 * that is inside. For a turned view this is the ground of the view north-up, so
 * a sign can be outside of a corner of the turned screen.
 *
 * pixel_ratio is the host's display density (1 standard, 2 Retina/HiDPI, ...).
 * The sprite quads' texture UVs are for a sprite atlas baked at this ratio, so
 * pass the SAME pixel_ratio to tile57_bake_sprite_mln for the texture you upload
 * — otherwise the UVs will not index it. It does NOT change any on-screen size
 * (a sprite quad is sized from its reference-px offsets); it only selects how
 * dense the atlas texels are, so symbols stay sharp on a HiDPI display. It is above
 * 0 and at most 16; another value gives TILE57_ERR_BADARG.
 *
 * On OK the caller owns the scene and MUST release it with
 * tile57_gpu_scene_free. On failure *out is zeroed and nothing needs freeing. */
tile57_status tile57_chart_gpu_scene(tile57_chart *chart, double lon, double lat, double zoom,
                             uint32_t width, uint32_t height,
                             const tile57_mariner *m, double pixel_ratio,
                             tile57_gpu_scene *out, tile57_error *err);

/* The composed twin of tile57_chart_gpu_scene: a whole chart LIBRARY (opened via
 * tile57_compose_open) portrayed into one draw-ready scene, seams stitched across
 * cells. Same buffers and the same tile57_gpu_scene_free. pixel_ratio as above. */
tile57_status tile57_compose_gpu_scene(tile57_compose *compose, double lon, double lat, double zoom,
                             uint32_t width, uint32_t height,
                             const tile57_mariner *m, double pixel_ratio,
                             tile57_gpu_scene *out, tile57_error *err);


/* Release a scene and zero the struct. Every pointer it handed out dies here,
 * so the host must have finished uploading first. Null-safe, and safe to call
 * twice. */
void tile57_gpu_scene_free(tile57_gpu_scene *scene);

/* Portray ONE tile (z, x, y) through the SAME S-52 portrayal and the SAME
 * tile57_surface_cb, but for a single tile instead of a whole view. Lets a host
 * portray + tessellate each tile ONCE, cache the geometry keyed by (chart, z, x, y),
 * and compose the view from cached tiles (re-portray only newly-visible tiles) —
 * the MapLibre tile model, reusing tile57's portrayal. World coordinates and SCAMIN
 * tags are identical to tile57_chart_surface, so the same callbacks/shaders apply.
 * Decluttering is PER-TILE (labels resolve within the tile); a host wanting
 * cross-tile label suppression keeps a separate view-level text pass.
 *
 * A tile has the sign of an area at one point, near the middle of the area. A
 * view of another part of a large zone has no sign in the tiles.
 * tile57_chart_surface and tile57_chart_gpu_scene put a sign in the part that
 * the view shows (S-52 PresLib 6.2.2), and this call can not.
 *
 * There is deliberately NO rotation parameter: a tile is tessellated ONCE and
 * re-transformed on the GPU every frame, so its geometry must stay north-up in
 * world space and the host applies the view rotation. The per-feature `align`
 * flags are what keep that invariant — a MAP-aligned mark turns with the chart
 * without the tile being re-baked, so a course-up view that turns continuously
 * never invalidates a cached tile. */
tile57_status tile57_chart_tile_surface(tile57_chart *chart, uint8_t z, uint32_t x, uint32_t y,
                             const tile57_mariner *m,
                             const tile57_surface_cb *surface, tile57_error *err);

/* Portray ONE MLT tile from CALLER-SUPPLIED bytes to a surface — the archive-less
 * twin of tile57_chart_tile_surface. For a host that fetched a tile (e.g. over HTTP
 * from a tile server) and wants it painted with NO chart open: `mlt`/`mlt_len` are
 * the raw (DECOMPRESSED) MLT tile bytes; (z,x,y) place it. Same WORLD-SPACE tagged
 * draw calls, callbacks, and PER-TILE decluttering as tile57_chart_tile_surface;
 * the colour profile + symbol catalogue are the ones baked into the library. An
 * undecodable tile paints nothing (still TILE57_OK). */
tile57_status tile57_render_mlt_tile(const uint8_t *mlt, size_t mlt_len,
                             uint8_t z, uint32_t x, uint32_t y,
                             const tile57_mariner *m,
                             const tile57_surface_cb *surface, tile57_error *err);

/* The VIEW-level, GLOBALLY-decluttered TEXT pass — the companion to
 * tile57_chart_tile_surface for a tile-renderer host. That per-tile call declutters
 * labels WITHIN each tile, so a name straddling a tile seam collides or repeats
 * across the join; this call resolves the WHOLE view's labels against one collision
 * pool and emits ONLY the survivors, through the SAME surface `draw_text_str`
 * (preferred) / `draw_text` callbacks. It draws NO fill_area / stroke_line /
 * draw_symbol / draw_sprite — the host draws geometry + symbols from its per-tile
 * cache and takes text from here.
 *
 * The intended loop: cache each (z,x,y) tile's geometry + symbols once via
 * tile57_chart_tile_surface, draw those cached tiles every frame, and call this once
 * per frame (or per view change) to overlay the text. World anchors, local px
 * offsets, per-feature tags and the MAP/VIEWPORT `align` convention are identical to
 * tile57_chart_surface, so the text sits over the cached geometry with no
 * re-projection — draw it LAST (text is drawn on top). `rotation_rad` matters: labels
 * declutter in the SCREEN frame the host draws them in.
 *
 * Cost: each covering tile is portrayed ONCE and its label candidates are memoized
 * on the chart, so a repeat call over tiles already seen does NO portrayal work — it
 * only re-resolves those candidates against the new view. Zoom and rotation are NOT
 * part of the memo (a candidate holds what a label says, how it is shaped and where
 * it is anchored; the collision box, the contour legibility gate and the upright
 * flip all derive per call), so a continuous pan / zoom / rotate settles in well
 * under a millisecond. Only the first view of a region — or a change to the palette
 * or ANY mariner setting, which retires the memo — pays portrayal again. The memo is
 * bounded (a few hundred tiles, a couple of MB) and released with the chart.
 * Cell/bundle sources; a lazy multi-cell ENC_ROOT is TILE57_ERR_UNSUPPORTED (bake,
 * then compose). */
tile57_status tile57_chart_labels(tile57_chart *chart, double lon, double lat, double zoom,
                             double rotation_rad, /* view rotation, radians CW; 0 = north-up */
                             uint32_t width, uint32_t height,
                             const tile57_mariner *m,
                             const tile57_surface_cb *surface, tile57_error *err);

/* Release a chart and all cached tiles. Must not be called while any borrower
 * (a compositor, a renderer thread) may still read from it. */
void tile57_chart_close(tile57_chart *chart);

/* ---- raster charts ---------------------------------------------------------
 *
 * A chart made of PICTURES rather than features: satellite imagery the mariner
 * supplies as MBTiles, another vendor's chart rendered to tiles, or an RNC baked
 * from a BSB/KAP sheet. A PEER of tile57_chart, not a kind of one — it serves
 * tiles and nothing else. There is no portrayal to run, no feature to pick and
 * no view to render, so this family has none of section 4's outputs.
 *
 * The kinds differ on ONE axis, and it is the axis that decides quilting: a
 * compilation scale and a coverage polygon. A baked RNC carries both, so it
 * composes through the ownership partition by scale band and edition date,
 * exactly as a vector chart does. A community MBTiles carries neither, reports
 * scale 0, and can own no ground — which is already how the compositor treats a
 * chart embedding no coverage.
 *
 * The format is decided by what the file IS, never by its extension: community
 * files arrive named .mbtiles, unpacked from a .zip to no extension at all, and
 * whatever else the contributor felt like.
 */

/* Opaque raster-chart handle: one open pyramid of picture tiles. */
typedef struct tile57_raster_chart tile57_raster_chart;

/* How the pictures in a raster chart are encoded. */
typedef enum {
    TILE57_RASTER_UNKNOWN = 0,
    TILE57_RASTER_PNG     = 1,
    TILE57_RASTER_JPEG    = 2,
    TILE57_RASTER_WEBP    = 3
} tile57_raster_encoding;

/* What a raster chart declares about itself. */
typedef struct {
    uint8_t min_zoom;
    uint8_t max_zoom;
    uint8_t encoding;                /* tile57_raster_encoding */
    uint32_t tile_size;              /* edge in pixels; 256 in every measured file */
    double west, south, east, north; /* coverage, degrees */
    /* Compilation scale denominator, or 0 when the chart declares none. A baked
     * RNC carries its SC; a community MBTiles has no such thing. 0 means the
     * chart can own no ground and takes no part in ownership resolution. */
    uint32_t scale;
    /* Whether the zoom range / coverage above came from the file, or was
     * recomputed from its tile index because the file omitted them. A host that
     * reports provenance wants to know which it is showing. A file NAME is never
     * evidence either way: both community charts measured while this was
     * specified declare minzoom 9 / maxzoom 17 and are named "Z10-Z18". */
    bool zooms_declared;
    bool bounds_declared;
} tile57_raster_chart_info;

/* Open a raster chart from a file path, read-only and never fully resident (the
 * file must stay in place while it is open). Either kind: a community MBTiles, or
 * an archive `tile57 bake` produced from a BSB/KAP sheet. A file that is not a
 * raster chart in any format tile57 reads is TILE57_ERR_UNSUPPORTED. TILE57_OK
 * with *out set (close with tile57_raster_chart_close). */
tile57_status tile57_raster_chart_open(const char *path, tile57_raster_chart **out,
                                       tile57_error *err);

/* Release a raster chart. */
void tile57_raster_chart_close(tile57_raster_chart *rc);

/* Fill *out with what the chart declares. */
void tile57_raster_chart_get_info(tile57_raster_chart *rc, tile57_raster_chart_info *out);

/* The encoded picture at (z,x,y) in XYZ addressing (the reader flips y for a
 * source that counts its rows from the south). Allocates *out; free with
 * tile57_free.
 *
 * NULL/0 with TILE57_OK means the chart has no tile there, which is the ORDINARY
 * case and NOT a failure: these pyramids are clipped to a coastline and run about
 * 38% dense inside their own bounds, so a view crossing one meets holes and edges
 * constantly. Draw the vector chart alone there.
 *
 * The handle is not internally synchronized; a host streaming tiles from a worker
 * serializes its own access, as it does for a chart. */
tile57_status tile57_raster_chart_tile(tile57_raster_chart *rc, uint8_t z, uint32_t x, uint32_t y,
                                       uint8_t **out, size_t *out_len, tile57_error *err);

/* What the chart calls itself, for a host that has to label it. Static for the
 * life of the handle; any may be empty, and *out_len (NULL to ignore) gives the
 * length. All are what the FILE claims — NONE IS A CAPTURE DATE. No MBTiles
 * records when its pictures were taken, so a host must not state or imply one. */
const char *tile57_raster_chart_name(tile57_raster_chart *rc, size_t *out_len);
const char *tile57_raster_chart_description(tile57_raster_chart *rc, size_t *out_len);
const char *tile57_raster_chart_attribution(tile57_raster_chart *rc, size_t *out_len);

/* ======================================================================== *
 * 5. Compose
 *
 * The runtime compositor: MANY open charts in, one seamless chart out. It
 * builds (or loads) the ownership partition over the charts' embedded
 * coverage, then offers the SAME output set as a single chart, composed:
 * any (z, x, y) tile on demand for the cost of a classify plus one decompress
 * or one decode/clip (what a live tile server hands its HTTP layer), plus the
 * composed view outputs (png / pdf / canvas / surface) and the composed cursor
 * pick (query). Open once, serve many, close.
 *
 * The compositor BORROWS its charts (their mmap'd archives and decoded
 * coverage): every chart must outlive the compositor, and while it serves, do
 * not call those charts' own methods from other threads.
 *
 * ONE COMPOSITOR HOLDS ONE KIND. Raster charts quilt through the same ownership
 * partition (tile57_compose_rasters), but composing them stitches PIXELS across a
 * seam where a vector chart clips GEOMETRY at one, and the two paths share
 * nothing above the partition. A host showing an RNC quilt beneath a vector quilt
 * opens two compositors — which is what the mariner wants anyway: two layers, not
 * one blended chart. A raster compositor serves tile57_compose_tile and returns
 * TILE57_ERR_UNSUPPORTED from every portrayal output below it.
 * ======================================================================== */

/* (tile57_compose is forward-declared near tile57_chart at the top.) */

/* Coverage/zoom summary filled by tile57_compose_get_meta. */
typedef struct {
    uint8_t min_zoom;
    uint8_t max_zoom;   /* deepest zoom served (native windows + one fill-up overscale zoom) */
    uint32_t charts;    /* coverage-carrying charts held */
    double west, south, east, north; /* union coverage bounds, degrees; east can be above 180, as in tile57_inventory_row */
} tile57_compose_meta;

/* Open a compositor over `n` open charts, each a per-chart archive from the bake
 * (tile57_chart_open) or a chart file (tile57_chart_open_tiles). Charts whose archives embed no coverage are
 * skipped — they can own no ground. A chart that its producer withdrew is
 * skipped too, with each copy of it that is not newer. If no chart is left the
 * open is TILE57_ERR_UNSUPPORTED, and the message of the error says when the
 * producer withdrew them.
 *
 * The compositor works out which chart owns which ground, the partition. For a
 * large library that takes seconds, so it can stay in a file. `partition_path`
 * names this file, in a folder of your program: the open reads it, and writes it
 * when it is missing or does not fit the charts any more. After a change of some
 * charts, only their ground is worked out again. Each set of charts that you open
 * needs a path of its own, and only one open can use a path at a time. The folder
 * must be there. A file that cannot be read or written is no error: the open only
 * takes longer. With NULL, the open looks for a `partition.tpart` beside the
 * archives, as tile57_bake_tree leaves one, keeps that one fresh, and makes no
 * new file.
 *
 * TILE57_OK with *out set (close with tile57_compose_close — BEFORE
 * closing the charts). A chart whose archive holds PICTURES (a baked RNC) is
 * TILE57_ERR_UNSUPPORTED here: open those with tile57_compose_rasters. */
tile57_status tile57_compose_open(tile57_chart *const *charts, size_t n,
                                  const char *partition_path,
                                  tile57_compose **out, tile57_error *err);

/* Open a compositor over `n` open RASTER charts. Ownership resolves exactly as it
 * does for vector charts — same compilation-scale bands, same date tie-break,
 * same seam — because the partition sees only coverage and scale. Charts
 * declaring scale 0 or embedding no coverage are skipped: they can own no ground,
 * which is the rule tile57_compose_open already applies. None at all is
 * TILE57_ERR_UNSUPPORTED. `partition_path` is as in tile57_compose_open, with a path
 * of its own beside the one of the vector charts. With NULL, no file is read.
 *
 * The result serves tile57_compose_tile — an encoded PICTURE for (z,x,y), the
 * owning sheets stacked best-on-top — and returns TILE57_ERR_UNSUPPORTED from
 * _png, _pdf, _canvas, _surface, _labels, _query and _gpu_scene: a chart made of
 * pictures portrays nothing. The compositor BORROWS the charts; close it before
 * them. */
tile57_status tile57_compose_rasters(tile57_raster_chart *const *charts, size_t n,
                                     const char *partition_path,
                                     tile57_compose **out, tile57_error *err);

/* Open a WHOLE baked tree in one call: recursively walk `dir` for the *.pmtiles
 * archives a bake produced, mmap and open each (the cell set is never fully
 * resident), and compose them — the one-call form of enumerating the directory,
 * tile57_chart_open on each, then tile57_compose_open. Unlike tile57_compose_open,
 * the returned compositor OWNS the archives it opened: the caller holds no chart
 * handles and tile57_compose_close alone releases the whole set. The partition is found
 * beside the archives, as in tile57_compose_open with a NULL `partition_path`.
 * *out_chart_count (NULL to ignore) receives the number of archives composed. No
 * *.pmtiles under `dir`, or none carrying coverage, is TILE57_ERR_UNSUPPORTED with
 * *out = NULL; an unreadable `dir` errors. TILE57_OK with *out set (close with
 * tile57_compose_close).
 *
 * A directory names no kind, so the archives do: a tree of baked RNCs opens as a
 * RASTER compositor (tile57_compose_tile serves pictures, the portrayal outputs
 * report TILE57_ERR_UNSUPPORTED). The first coverage-carrying archive decides,
 * and archives of the other kind are skipped — one compositor, one kind. */
tile57_status tile57_compose_tree(const char *dir,
                                  tile57_compose **out, uint32_t *out_chart_count,
                                  tile57_error *err);

/* Compose the tile (z,x,y) on demand into RAW (decompressed) MLT in *out /
 * *out_len (free with tile57_free) — the HTTP layer gzips on the wire. A RASTER
 * compositor returns an encoded PICTURE here instead (PNG), which is the one
 * output the two kinds share. NULL/0
 * out with TILE57_OK means no bytes for this tile; *out_owned (NULL to ignore)
 * then distinguishes the two empties:
 *   owned = false: no chart owns this ground — true empty ocean, safe to cache.
 *   owned = true:  a chart owns this ground but produced nothing — transient
 *                  while its per-chart bake is still running; suspect once
 *                  bakes are done. */
tile57_status tile57_compose_tile(tile57_compose *c, uint8_t z, uint32_t x, uint32_t y,
                                   uint8_t **out, size_t *out_len, bool *out_owned,
                                   tile57_error *err);

/* The step of the scale of a view, for tile57_compose_tile_at_step. ZOOM is that of
 * tile57_compose_png, and LAT the latitude of the middle of the view. Two views with one step
 * show the same charts. The step grows on the way in, and it is 15 or less.
 *
 * Between the scales of two charts a wider one stays until the finer one begins, and that
 * is at a scale and not at a level of tiles. So a map that keeps tiles keeps the step with
 * each one, and takes the tiles anew when the step of its view changes. On a raster
 * compositor the step is the level of the tiles. 0 for a NULL handle. */
uint8_t tile57_compose_step(tile57_compose *c, double lat, double zoom);

/* tile57_compose_tile for a view whose scale is in STEP. Without the step, the tile has the
 * charts of the scale at which its level begins, in the middle of the library: up to a
 * whole zoom before or after the scale of the view, and more in a library that goes far
 * to the north. A raster compositor ignores STEP. */
tile57_status tile57_compose_tile_at_step(tile57_compose *c, uint8_t step, uint8_t z, uint32_t x,
                                          uint32_t y, uint8_t **out, size_t *out_len,
                                          bool *out_owned, tile57_error *err);

/* The LEVEL of a question about a map that draws the tiles of tile57_compose_tile_at_step.
 * The answer is then about the charts of the scale of the view. */
#define TILE57_LEVEL_OF_STEP 255

/* How wide YOU draw a tile: 256 (the default, the native convention) or 512 (the
 * MapLibre style spec's world tile).
 *
 * A vector tile from tile57_compose_tile has its complex (symbolised) linestyles
 * WALKED into plain geometry — each dash "on" run a solid line, each embedded
 * symbol a point rotated to the local tangent at its own offset in the period,
 * phased from the run's arc origin. S-101 lays those figures out in
 * 256-px-per-tile space, so this is what the rhythm is restated in. It moves
 * spacing only: never stroke width, never symbol size. The wrong value is
 * invisible in the geometry and plain on the chart, as the right rhythm at the
 * wrong spacing.
 *
 * A composed tile is drawn from a style, and a style cannot say where in a
 * period a symbol sits, which is why the walk is not optional: ACHARE51 places
 * four symbols at 5, 13.1, 21.2 and 29.3 mm of its 32.3 mm period, and a style
 * can only ask for "one per period". The archives are untouched — they keep the
 * stored run, which is display-independent, and the engine's own replay walks it
 * at whatever scale it draws at.
 *
 * 0 is ignored. A raster compositor ignores this entirely; pictures carry no
 * linestyles. */
void tile57_compose_set_px_per_tile(tile57_compose *c, uint32_t px_per_tile);

/* The composed view outputs — tile57_chart_png / tile57_chart_pdf / tile57_chart_canvas /
 * tile57_chart_surface across the WHOLE composed set: every covering tile is
 * composed on demand (stitched through the ownership partition) and
 * replayed through the native S-52 pixel path. Same parameters, limits, and
 * ownership as the single-chart forms in section 4. Every one of these is
 * TILE57_ERR_UNSUPPORTED on a raster compositor. */
tile57_status tile57_compose_png(tile57_compose *c, double lon, double lat, double zoom,
                                 uint32_t width, uint32_t height,
                                 const tile57_mariner *m,
                                 uint8_t **out, size_t *out_len, tile57_error *err);
tile57_status tile57_compose_pdf(tile57_compose *c, double lon, double lat, double zoom,
                                 uint32_t width, uint32_t height,
                                 const tile57_mariner *m,
                                 uint8_t **out, size_t *out_len, tile57_error *err);
tile57_status tile57_compose_canvas(tile57_compose *c, double lon, double lat, double zoom,
                                    uint32_t width, uint32_t height,
                                    const tile57_mariner *m,
                                    const tile57_canvas_cb *canvas, tile57_error *err);
tile57_status tile57_compose_surface(tile57_compose *c, double lon, double lat, double zoom,
                                     double rotation_rad, /* view rotation, radians CW; 0 = north-up */
                                     uint32_t width, uint32_t height,
                                     const tile57_mariner *m,
                                     const tile57_surface_cb *surface, tile57_error *err);

/* A place on the ground, and how far from it a new sign must be, in mm on the screen.
 * S-52 PresLib 8.5.2 asks for 20 mm around the own ship when the ship is in the middle
 * of the display. A size_scale of the mariner other than 1 makes these mm larger too. */
typedef struct tile57_clear {
    double lon, lat;
    double mm;
} tile57_clear;

/* The signs that a view of the chart tiles lacks, as one tile.
 *
 * A tile of tile57_compose_tile has the sign of an area at one point, near its middle.
 * In a view of another part of the area there is only a border. This call gives the
 * signs and the names of these areas, each at a place in the part that the view shows
 * (S-52 PresLib 6.2.2). A view that tile57 draws has them already.
 *
 * *out is a tile in MLT for the whole world, 0/0/0, with an extent of 2^30 units. It has
 * the layers and the properties of the chart tiles. Show it as a source of its own with the
 * name `signs`: see tile57_style_build. All signs are in one tile, so they change in one
 * frame. NULL/0 with TILE57_OK means that the view lacks none.
 *
 * The tile is for charttable. Do not show it with MapLibre GL JS: 5.24 draws a sign of such
 * a tile in a wrong place at a high zoom, hundreds of pixels away at zoom 14.
 * Free *out with tile57_free.
 *
 * lon, lat, zoom, width, and height are those of the views of tile57. charttable has tiles
 * of 512 px, so its host adds 1 to the zoom.
 *
 * Call it when the view comes to rest. A sign stays on its place from call to call until
 * the place leaves the view, or until `clear` comes to it. Between two calls the picture
 * can show the sign of an area two times, when the point of the chart tile comes into the
 * view. `m` gives the size of the signs and ignore_scamin. `clear` is NULL for no such
 * place. The call can run beside other calls on the same compositor. The compositor keeps
 * the places of one view: for two views at a time, open two compositors.
 * TILE57_ERR_UNSUPPORTED on a raster compositor. */
tile57_status tile57_compose_signs(tile57_compose *c, double lon, double lat, double zoom,
                                   double rotation_rad, /* view rotation, radians CW; 0 = north-up */
                                   uint32_t width, uint32_t height,
                                   const tile57_mariner *m, const tile57_clear *clear,
                                   uint8_t **out, size_t *out_len, tile57_error *err);

/* The composed VIEW-level, globally-decluttered TEXT pass — tile57_chart_labels
 * across the WHOLE composed set. Emits ONLY the surviving labels (through the
 * surface's draw_text_str / draw_text) resolved against one collision pool spanning
 * every covering tile and every chart seam; draws NO geometry. For a tile-renderer
 * host that draws geometry + symbols from its own per-tile cache (tile57_compose_tile
 * / a per-tile surface) but needs labels decluttered across BOTH tile and chart
 * seams. World anchors, per-feature tags and the align convention are identical to
 * tile57_compose_surface, so the text overlays the cached geometry with no
 * re-projection — draw it last. Label candidates memoize per tile on the compositor
 * (released with it), so each covering tile is composed, decoded and portrayed once
 * and a repeat call at any centre, zoom or rotation over tiles already seen only
 * re-resolves them — the composed set's first view of a region is the only one that
 * pays. See tile57_chart_labels for the memo's terms and the intended per-frame
 * loop. */
tile57_status tile57_compose_labels(tile57_compose *c, double lon, double lat, double zoom,
                                    double rotation_rad, /* view rotation, radians CW; 0 = north-up */
                                    uint32_t width, uint32_t height,
                                    const tile57_mariner *m,
                                    const tile57_surface_cb *surface, tile57_error *err);

/* ---- auxiliary files -------------------------------------------------------
 *
 * A feature can point at a text file or a picture instead of carrying it:
 * TXTDSC and NTXTDS name a text file, PICREP names a picture, and S-101 puts the
 * same thing in a `fileReference`. `tile57 bake` writes those files beside the
 * chart they belong to, in the shape an exchange set uses:
 *
 *     out/US5GU3TC/US5GU3TC.pmtiles
 *     out/US5GU3TC/US299TCA.TXT
 *     out/US5GU3TC/index.json
 *
 * Read them through these calls rather than off the disk, so the layout can
 * change without breaking a client. */

typedef struct tile57_aux tile57_aux;

/* Open the auxiliary files of a chart directory. *out is NULL with TILE57_OK
 * when the chart references nothing. Close with tile57_aux_close. */
tile57_status tile57_aux_open(const char *dir, tile57_aux **out, tile57_error *err);

/* The bytes and the MIME type of one referenced file, by the name the feature
 * carries. The match ignores case and any directory part. *bytes is NULL and
 * *len is 0 when the chart has no such file. The bytes belong to the handle and
 * stay valid until tile57_aux_close; *mime is a static string. */
tile57_status tile57_aux_get(tile57_aux *a, const char *name,
                             const uint8_t **bytes, size_t *len,
                             const char **mime, tile57_error *err);

/* Release the handle and every file read through it. */
void tile57_aux_close(tile57_aux *a);

/* The composed cursor pick (S-52 §10.8, across chart boundaries): tile57_chart_query across
 * the whole composed set, with the same rule for `m`. A tile that does not read is an error,
 * here and in tile57_chart_query, and also for the calls about the water and the contour:
 * an answer without it would look like open water. The callback can have some features
 * of the place by then. */
tile57_status tile57_compose_query(tile57_compose *c, double lon, double lat, double zoom,
                                   const tile57_mariner *m, const tile57_query_cb *cb,
                                   tile57_error *err);

/* The same for a map that draws the tiles of tile57_compose_tile at LEVEL. The call above is
 * about the charts of the scale of the view, as tile57 draws it and as
 * tile57_compose_tile_at_step gives them. The tiles of a level can have others, and then the
 * answer must be about those. What a chart shows at a scale stays that of ZOOM.
 * TILE57_LEVEL_OF_STEP is the same as the call above. */
tile57_status tile57_compose_query_at_level(tile57_compose *c, double lon, double lat, double zoom,
                                            uint8_t level, const tile57_mariner *m,
                                            const tile57_query_cb *cb, tile57_error *err);

/* tile57_compose_query for a map that still shows the tiles of STEP. When the step of a view
 * changes, a map keeps its old tiles until the new ones are there. A question in this time
 * takes the step of the tiles on the screen, and then the answer is about the chart that a
 * person sees. */
tile57_status tile57_compose_query_at_step(tile57_compose *c, uint8_t step, double lon, double lat,
                                           double zoom, const tile57_mariner *m,
                                           const tile57_query_cb *cb, tile57_error *err);

/* tile57_compose_query for a map that draws the tiles of tile57_compose_tile_at_step: from the
 * tiles of LEVEL with the charts of STEP. Between two levels a map can draw either one, and
 * each has the objects of its own scales, so the answer needs both to be about the tiles on
 * the screen. With TILE57_LEVEL_OF_STEP it reads the level of tile57_compose_query_at_step.
 * A ring, an arc, or a short leg of a light answers where the line of the tile is, as a map
 * with the generated style draws it. The other calls take its size in millimeters. */
tile57_status tile57_compose_query_at_tiles(tile57_compose *c, uint8_t step, uint8_t level,
                                            double lon, double lat, double zoom,
                                            const tile57_mariner *m, const tile57_query_cb *cb,
                                            tile57_error *err);

/* tile57_chart_water across the whole composed set. */
tile57_status tile57_compose_water(tile57_compose *c, double lon, double lat, double zoom,
                                   double max_px, double bearing, float *out, size_t count,
                                   tile57_error *err);

/* The same from the tiles of LEVEL, as tile57_compose_query_at_level has it. */
tile57_status tile57_compose_water_at_level(tile57_compose *c, double lon, double lat, double zoom,
                                            uint8_t level, double max_px, double bearing, float *out,
                                            size_t count, tile57_error *err);

/* The safety contour that a view of WIDTH x HEIGHT px draws in place of the one of the
 * mariner, in meters. A chart has some depth contours only. When it lacks safety_contour,
 * it draws the next deeper one, and S-52 asks a display to say so: show both numbers.
 * *out is NaN when the charts of the view have the contour, or when they need none. Where
 * two charts take two contours, *out is the deeper one. For a turned view, pass the size
 * of the box around it. The call reads the tiles of the view, so make it when the view
 * rests, and not for each frame. LEVEL is the one that the map draws, as in
 * tile57_compose_query_at_level, or TILE57_LEVEL_OF_STEP: it decides which chart is on the
 * screen. */
tile57_status tile57_compose_deeper_contour(tile57_compose *c, double lon, double lat, double zoom,
                                            uint8_t level, uint32_t width, uint32_t height,
                                            double safety_contour, double *out,
                                            tile57_error *err);

/* ---- the way of a vessel ------------------------------------------------------
 *
 * What lies in the way of a vessel: along a line, in a strip with a width on each
 * side. The look ahead of an app asks it for the next minutes, and a route for each of
 * its legs.
 *
 * It reads the best chart of each place, and what the chart has: no setting of the
 * mariner and no scale hides an object. What counts is the list of S-52 PresLib 10.5.9,
 * 10.5.10, and 10.5.12.
 *
 * No find does not say that the way is safe. It says that the charts have nothing of
 * this list. The strip has no margin for the error of the position, for the tide, or for
 * the depth that a vessel gains at speed: the host puts them into the width, the
 * contour, and the height. An area with a rule counts at its limit, and one that the
 * chart fills counts inside too.
 *
 * It is not for each frame. 2 miles take some milliseconds, and an ocean seconds. Ask for
 * a long route on another thread with a compositor of its own, as two calls on one
 * compositor must not run at a time.
 *
 * A hole in the charts, or in the water that somebody surveyed, has a smallest size: a
 * sixtieth of the width of the strip, and at least 5 m. A smaller one is no find. */

typedef struct {
    double lon, lat;
    double port_m;      /* the strip of the leg that begins here, more than 0 and  */
    double starboard_m; /* at most 20000 m. The last point has no leg and no width */
} tile57_way_point;

typedef struct {
    double safety_contour_m; /* less deep water is not safe                        */
    double height_m;         /* over the water. 0 or NaN is not known: then each
                              * bridge and each cable is a find                     */
} tile57_vessel;

typedef enum {
    TILE57_WAY_SHOAL = 1,     /* water that can be less deep than the safety contour */
    TILE57_WAY_LAND = 2,      /* land, a pier, a pontoon                            */
    TILE57_WAY_DANGER = 3,    /* a rock, a wreck, or another danger that is not deeper
                               * than the safety contour, or of no known depth      */
    TILE57_WAY_OBJECT = 4,    /* a platform, a pile, a fish trap                    */
    TILE57_WAY_OVERHEAD = 5,  /* a bridge or a cable that is too low                */
    TILE57_WAY_AID = 6,       /* a buoy, a beacon, or another aid to navigation     */
    TILE57_WAY_AREA = 7,      /* an area with a rule or a caution                   */
    TILE57_WAY_NO_SURVEY = 8, /* nobody surveyed the water                          */
    TILE57_WAY_NO_CHART = 9,  /* no chart says what is there                        */
    TILE57_WAY_COARSE = 10,   /* only a chart whose scale is too small for the strip:
                               * half a millimeter on it is wider than one side     */
} tile57_way_kind;

typedef struct {
    int kind;         /* tile57_way_kind */
    double along_m;   /* the first place in the strip, from the start of the way    */
    double until_m;   /* the last place */
    double beside_m;  /* the first place from the line, more than 0 to starboard     */
    double near_m;    /* the smallest distance from the line, 0 when it goes over    */
    double lon, lat;  /* the first place */
    double value;     /* the least depth or the clearance in meters, or for
                       * TILE57_WAY_COARSE the N of the scale 1:N. NaN is not known */
    const char *cls;      size_t cls_len;  /* as for tile57_query_cb. "" with no object */
    const char *s57_json; size_t s57_len;
    const char *cell;     size_t cell_len;
} tile57_way_find;

typedef struct {
    void *ctx;
    void (*find)(void *ctx, const tile57_way_find *f); /* good for the call only */
} tile57_way_cb;

/* Calls cb->find for each find, in the order of the way. The parts of one object are one
 * find, and so are the parts of one stretch of shallow or unknown water: `cls` and `cell`
 * are then those of its first place. Two like objects side by side, such as two piles, can
 * be one find too: `near_m` is that of the nearer one. 2 to 4096 points. A leg goes the shorter way around
 * the world, on one course. A tile that does not read is an error, and no find is given:
 * with less, the way would look clear. */
tile57_status tile57_compose_way(tile57_compose *c, const tile57_way_point *points, size_t count,
                                 const tile57_vessel *vessel, const tile57_way_cb *cb,
                                 tile57_error *err);

/* Fill *out with the compositor's zoom range + union coverage bounds. */
void tile57_compose_get_meta(tile57_compose *c, tile57_compose_meta *out);

/* Charts handed to the open that embed no usable coverage, or that their producer
 * withdrew: they own no ground and are absent from every composed tile, so a host
 * reads this to tell a complete quilt from one with holes in it. 0 for a NULL
 * handle.
 *
 * A call rather than a tile57_compose_meta field: that struct ends on a double
 * with no padding left, so any field added to it moves the bounds and grows the
 * struct a host already allocates. */
uint32_t tile57_compose_skipped(tile57_compose *c);

/* The deepest zoom the chart covering (lon,lat) can serve (its native window +
 * overscale fill-up). A host caps its per-view zoom-in here so it never magnifies
 * past that chart into nodata — unlike compose_meta.max_zoom, which is the
 * library-wide max a distant deep chart inflates. Returns that library max where
 * the point covers no cell. */
uint8_t tile57_compose_max_zoom_at(tile57_compose *c, double lon, double lat);

/* The coarsest compilation scale among the charts that show ground in a view, as
 * its denominator: 45000 for 1:45,000. 0 where no chart shows any, for a view
 * that is not one, and for a NULL handle.
 *
 * S-52 PresLib e4.0.0 Part I 10.1.10.1 asks for the number of the enlargement on
 * the screen. That is this value divided by the scale of the view, when it is
 * above 1: the chart in view that is enlarged the most. A chart at the center of
 * the view says nothing about the chart beside it.
 *
 * zoom is the zoom of the tiles on the screen, as it says which chart shows. A
 * view over the 180th meridian has an east less than its west. The call looks at
 * 16 by 16 places of the view, so a chart with only a narrow strip of it can be
 * missed. It is cheap, but not free: ask when the view has moved, and not for
 * each frame. */
int32_t tile57_compose_coarsest_scale(tile57_compose *c, double west, double south,
                                      double east, double north, uint8_t zoom);

/* The same for a map that draws the tiles of tile57_compose_tile_at_step. */
int32_t tile57_compose_coarsest_scale_at_step(tile57_compose *c, double west, double south,
                                              double east, double north, uint8_t step);

/* The compilation scale of the most detailed chart in a view, as its denominator:
 * 12000 for 1:12,000. 0 where no chart has ground, for a view that is not one, and for
 * a NULL handle.
 *
 * A map can end its zoom here, for example at four times this scale. A chart that waits
 * behind a wider one counts too (tile57_compose_held), so the end never comes before it,
 * and the answer is the same at each zoom.
 *
 * The view is as in tile57_compose_coarsest_scale, and the call looks at the same
 * 16 by 16 places of it: ask when the view has moved, and not for each frame. */
int32_t tile57_compose_finest_scale(tile57_compose *c, double west, double south,
                                    double east, double north);

/* A finer chart that waits, while a wider one is on the screen. */
typedef struct {
    double lon, lat; /* a place that it covers, the nearest one to the middle of the view */
    double zoom;     /* the zoom of a view (as in tile57_compose_png) that has it */
    uint8_t level;   /* the level of the tiles of that view */
    int32_t scale;   /* its compilation scale: 12000 for 1:12,000 */
} tile57_held;

/* True when a finer chart waits in a view, and *out then tells which one. Between the
 * scales of two charts the wider one stays on the screen, larger than its own scale, and it
 * can lack a danger that the finer one has. Show the person that there is a better chart.
 *
 * False when the wider chart is not larger than its own scale, when it has no finer one,
 * for a view that is not one, and for a NULL handle. *out is then all zeros. Of several
 * charts it gives the one that comes first when the person zooms in. A still finer one at the
 * same place waits behind that one: it comes in the answer when the first is on the screen.
 *
 * zoom is the zoom of the view, and level the one of the tiles that the map draws, as in
 * tile57_compose_query_at_level, or TILE57_LEVEL_OF_STEP. The chart is then on the screen from
 * out->zoom on, to the pixel. With a level, out->zoom is that of the first level that has
 * it, and a map that draws the nearest level has it half a zoom before.
 *
 * It reads no tile, and it looks at 16 by 16 places of the view, as
 * tile57_compose_coarsest_scale does: ask when the view has moved. For one point, give it
 * as west and east, and as south and north. */
bool tile57_compose_held(tile57_compose *c, double west, double south, double east,
                         double north, double zoom, uint8_t level, tile57_held *out);

/* tile57_compose_query_at_level for the finer chart that waits under the point, with the
 * same arguments: ZOOM and LEVEL are those of the map on the screen, and so is the size of
 * the pick. Call it after that one, so that a person who taps on the water finds the wreck
 * that only the finer chart has. It calls cb->feature for no object when no chart waits.
 * The scale of ZOOM still hides the objects that are for a larger scale only.
 *
 * Only the point itself decides whether a chart waits. A tap some pixels outside of the finer
 * chart finds nothing of it. */
tile57_status tile57_compose_query_held(tile57_compose *c, double lon, double lat, double zoom,
                                        uint8_t level, const tile57_mariner *m,
                                        const tile57_query_cb *cb, tile57_error *err);


/* Release a compositor. Its charts stay open (and stay yours to close). */
void tile57_compose_close(tile57_compose *c);

/* ======================================================================== *
 * 6. Style + portrayal assets
 *
 * tile57 ships tile generation AND style generation together. tile57_style_build
 * turns a MapLibre style template + the mariner's S-52 display options + the S-52
 * colortables into a concrete style JSON, client-side; tile57_bake_assets produces
 * the colour tables, line styles, and sprite / pattern / glyph atlases the style
 * references.
 * ======================================================================== */

/* ---- portrayal assets ---------------------------------------------------- */

/* All portrayal assets in memory, from the library's embedded catalogue
 * (catalog_dir NULL/"") or an on-disk one. Pairs with tile57_style_build + the
 * composed tiles for a complete renderable chart. Free with
 * tile57_assets_free. */
typedef struct {
    uint8_t *colortables;  size_t colortables_len;
    uint8_t *linestyles;   size_t linestyles_len;
    uint8_t *sprite_json;  size_t sprite_json_len;   uint8_t *sprite_png;  size_t sprite_png_len;
    uint8_t *pattern_json; size_t pattern_json_len;  uint8_t *pattern_png; size_t pattern_png_len;
} tile57_assets;
tile57_status tile57_bake_assets(const char *catalog_dir, tile57_assets *out,
                                 tile57_error *err);
/* Like tile57_bake_assets but sprite_json/sprite_png carry the MapLibre sprite-mln
 * atlas (pivot-centred cells + {name:{x,y,width,height,pixelRatio}} JSON); other
 * fields are NULL. Free with tile57_assets_free.
 *
 * pixel_ratio is the host's display density (1 standard, 2 Retina/HiDPI, ...).
 * 0, a negative value, or NaN reads as 1; a value above 16 is
 * TILE57_ERR_BADARG, here and in tile57_render_symbol_run. Symbol cells rasterize at that many device px per reference px, so the texture
 * stays sharp when the display draws it enlarged. On-screen SIZE is unchanged
 * (a GPU-scene quad is sized from the symbol's reference-px half-extent, not the
 * texture). A GPU-scene host MUST pass the same pixel_ratio to the
 * tile57_*_gpu_scene calls, or the scene's UVs will not index this texture.
 * 0 is treated as 1.
 *
 * scheme is a tile57_scheme and picks the palette the artwork is COLOURED with.
 * A symbol carries its own colours, and a QUADS range's color[4] does not reach
 * them, so this texture is the only thing that decides what a symbol and a
 * complex line style look like: bake under DAY and the symbols stay day-bright
 * over a night chart. Cell sizes are geometry and identical under all three
 * palettes, so one scene's UVs index any of them and a host may swap the
 * texture on a scheme change without rebuilding the scene for it. */
tile57_status tile57_bake_sprite_mln(const char *catalog_dir, double pixel_ratio,
                                     tile57_scheme scheme,
                                     tile57_assets *out, tile57_error *err);
/* The pattern sheet of the MapLibre sprite: one seamless tile for each S-101
 * area fill, named by its bare ID, in pattern_json / pattern_png (only those
 * two fields are set). A style names it as the sheet "pat" of its sprite
 * array, so a fill-pattern of "pat:DIAMOND1" is the image DIAMOND1 here. The
 * tiles have a fixed density, so a pattern repeats at the same period on each
 * display; pixel_ratio scales the atlas width only. Same arguments as
 * tile57_bake_sprite_mln. Free with tile57_assets_free. */
tile57_status tile57_bake_sprite_patterns(const char *catalog_dir, double pixel_ratio,
                                          tile57_scheme scheme,
                                          tile57_assets *out, tile57_error *err);
/* Render ONE comma-joined symbol run (a sounding digit stack such as
 * "SOUNDG11,SOUNDG53") to a pivot-centred RGBA image at pixel_ratio, coloured
 * for `scheme`. The runtime path behind a map client's missing-image event: a
 * chart library carries more distinct runs than any prebaked sheet can
 * enumerate, so the host renders exactly the ones the display asks for.
 * TILE57_OK with *out_rgba NULL when the run names no known glyph (absent,
 * not an error). Free *out_rgba with tile57_free. */
tile57_status tile57_render_symbol_run(const char *catalog_dir, const char *run,
                                       double pixel_ratio, int scheme,
                                       uint8_t **out_rgba, uint32_t *out_w,
                                       uint32_t *out_h, tile57_error *err);
/* SDF glyph atlas for GPU text: sprite_png is the RGBA signed-distance-field atlas
 * of the label font; sprite_json is {"em_px","pad","glyphs":{codepoint:[u0,v0,u1,
 * v1,off_x,off_y,w,h,advance]}} with the quad geometry in EM units (multiply by the
 * text pixel size). A host draws each glyph as a textured quad sampling the SDF.
 * Only sprite_* filled. Free with tile57_assets_free. */
tile57_status tile57_bake_glyph_sdf(tile57_assets *out, tile57_error *err);
/* tile57_bake_glyph_sdf for one label-tier face: 0 regular, 1 bold, 2 italic (the
 * draw_text_str `face` argument). A host baking a per-face atlas set gets bold
 * place names and italic hydrography from the SDF text path. Free with
 * tile57_assets_free. */
tile57_status tile57_bake_glyph_sdf_face(tile57_assets *out, int32_t face, tile57_error *err);
/* tile57_bake_glyph_sdf for named codepoints, out of a font the HOST supplies:
 * `font_bytes` is a TrueType file or a collection, of which the first face is
 * read, and `codepoints` names the characters to rasterize.
 *
 * The bundled Noto Sans covers Latin, Greek and Cyrillic, and the prebaked
 * sheets carry printable ASCII and Latin-1. A chart naming its features in
 * another script needs glyphs no prebaked sheet can hold — CJK alone is some
 * 20,000 — so a host bakes the characters its labels actually use, from
 * whatever face its platform has for the script, and merges the sheet into the
 * atlas it already has.
 *
 * Same output as tile57_bake_glyph_sdf: only sprite_* filled, at the same em
 * size and spread, so the two sheets share one atlas. A codepoint the face has
 * no glyph for is left out rather than failing the bake. Free with
 * tile57_assets_free.
 *
 * The font is checked before the rasterizer reads it: every table, cmap
 * subtable, loca entry, and glyph outline must lie inside font_len, and a
 * composite glyph may nest at most 8 deep. A font that fails is
 * TILE57_ERR_PARSE. font_len above 64 MiB is TILE57_ERR_BADARG. */
tile57_status tile57_bake_glyph_sdf_codepoints(tile57_assets *out,
                                               const uint8_t *font_bytes, size_t font_len,
                                               const uint32_t *codepoints, size_t count,
                                               tile57_error *err);
/* True when `font_bytes` can draw `codepoint`: the face has a glyph for it AND
 * the rasterizer can read that glyph's outlines.
 *
 * A host picking a face out of its platform's font store has to ask, because
 * the two are not the same question. Apple's UI faces cover CJK and are what
 * CoreText hands back for Chinese text, but they carry Apple's `cidg` outlines
 * rather than glyf or CFF, and no glyph comes out of them. A host that
 * installed one would draw blank labels with nothing to say why. Ask with one
 * character of the script, then install the first face that answers true. */
tile57_status tile57_font_covers(const uint8_t *font_bytes, size_t font_len,
                                 uint32_t codepoint, bool *out, tile57_error *err);
/* The same question about the BUNDLED label face, so a host can tell which
 * scripts it needs a platform font for and which are already drawn. A chart
 * stating four languages may need a face for one of them: asking first stops a
 * host from mapping a font for Finnish and leaving Inuktitut blank. */
tile57_status tile57_label_font_covers(uint32_t codepoint, bool *out, tile57_error *err);
void tile57_assets_free(tile57_assets *out);

/* ---- chart-style generation ---------------------------------------------
 *
 * tile57_style_build patches the mariner-driven parts of the template (depth
 * shading, sounding/danger symbol swaps, contour-label units, the per-scheme
 * recolour) and AND-s the display filters (category, band, boundary/point style,
 * date validity, text groups, …) onto every source:"chart" layer. The template +
 * colortables are produced by the engine's asset generator; the host fills
 * tile57_mariner (section 4) from its UI.
 *
 * A host can put a second source with the name `signs` into the `sources` of the
 * template, for the tile of tile57_compose_signs. Then the style has each layer of signs
 * and of texts a second time, for this source, with "#signs" at the end of its id:
 *   "signs":{"type":"vector","tiles":["signs://{z}/{x}/{y}"],"maxzoom":0,"encoding":"mlt"}
 *
 * The S-52 colortables and base style template are baked into the library, so a
 * host can generate a complete style with no on-disk catalogue or template file:
 *   tile57_colortables_default(&ct,&ctn,NULL);
 *   tile57_style_template(scheme, "http://host/{z}/{x}/{y}", NULL,NULL,0,0,0, &t,&tn,NULL);
 *   tile57_style_build(t,tn, &m, ct,ctn, bands,nb, scamin,nsm,lat, &style,&sn,NULL);
 * Free each buffer with tile57_free. */

/* Build a MapLibre style JSON from a template + mariner settings + S-52 colortables.
 * enabled_bands: NULL = no band filter (show all); else only features whose `band`
 * rank is in the array (count entries) are shown.
 * scamin: the distinct SCAMIN denominators present in the source (e.g. from
 *   tile57_chart_scamin / the TileJSON). When non-NULL with scamin_count>0 the `_scamin`
 *   source-layers are split into one per-value bucket layer with a native
 *   fractional minzoom = scaminDisplayZoom(value, scamin_lat). NULL / count 0 -> the
 *   `_scamin` layers stay a single ungated layer (features render, but SCAMIN does
 *   not gate by value).
 * scamin_lat: representative latitude (degrees) for the bucket minzooms (the SCAMIN
 *   display cutoff is latitude-dependent); use the source's center latitude.
 * TILE57_OK with the style JSON in *out / *out_len (free with tile57_free). */
tile57_status tile57_style_build(const char *template_json, size_t template_len,
                                 const tile57_mariner *m,
                                 const char *colortables_json, size_t colortables_len,
                                 const int32_t *enabled_bands, size_t enabled_band_count,
                                 const int32_t *scamin, size_t scamin_count, double scamin_lat,
                                 uint8_t **out, size_t *out_len, tile57_error *err);

/* Compute the minimal MapLibre style-mutation ops to turn the style for `old_m`
 * into the style for `new_m` — same template/colortables/bands/scamin inputs as
 * tile57_style_build, so the two styles are comparable. For a flicker-free mariner
 * toggle the host applies each op in place (map.setFilter / setPaintProperty /
 * setLayoutProperty) instead of re-setStyle-ing, leaving overlays and sources
 * untouched. The output is a JSON array; each element is one mutation:
 *   {"op":"setFilter",        "layer":<id>,"value":<filter|null>}
 *   {"op":"setPaintProperty", "layer":<id>,"property":<key>,"value":<v|null>}
 *   {"op":"setLayoutProperty","layer":<id>,"property":<key>,"value":<v|null>}
 * Only layers whose filter / a paint prop / a layout prop differ appear; an
 * unchanged toggle yields "[]". If the two mariners would produce a DIFFERENT SET
 * of layers (not expected for any current mariner field — a safety valve), the
 * result is [{"op":"rebuild"}], signalling the host to fall back to a full
 * setStyle. TILE57_OK with the op array in *out / *out_len (free with
 * tile57_free). */
tile57_status tile57_style_diff(const char *template_json, size_t template_len,
                                const tile57_mariner *old_m, const tile57_mariner *new_m,
                                const char *colortables_json, size_t colortables_len,
                                const int32_t *enabled_bands, size_t enabled_band_count,
                                const int32_t *scamin, size_t scamin_count, double scamin_lat,
                                uint8_t **out, size_t *out_len, tile57_error *err);

/* S-52 colortables.json (token -> hex per day/dusk/night) from the colour profile
 * baked into the library. TILE57_OK with *out / *out_len set (free with
 * tile57_free). */
tile57_status tile57_colortables_default(uint8_t **out, size_t *out_len,
                                         tile57_error *err);

/* Base MapLibre style template (layers + chart `sources` + sprite/glyph URLs) from
 * the catalogue baked into the library — no template file needed. The source lives
 * in the template; the per-change mariner patch (tile57_style_build) takes none.
 *   scheme:       a tile57_scheme (selects the per-scheme palette).
 *   source_tiles: the chart {z}/{x}/{y} tiles URL (NULL -> a default pmtiles:// source).
 *   sprite,glyphs:base URLs that enable the symbol / text layers (NULL omits them).
 *   minzoom: the chart source's tile floor, emitted verbatim — pass the archive's
 *            real minzoom (0 = tiles from z0; MapLibre never requests tiles below
 *            a source's minzoom, so an inflated floor blanks every lower zoom).
 *   maxzoom: 0 -> engine default.
 *   tile_encoding: the chart source's tile encoding (a tile57_tile_type, from
 *            tile57_info.tile_type). TILE57_TILE_TYPE_MLT emits "encoding":"mlt" on
 *            the source so maplibre-gl >= 5.12 decodes MLT natively; 0 /
 *            TILE57_TILE_TYPE_MVT emits nothing (the MapLibre default). The hint
 *            survives tile57_style_build / tile57_style_diff.
 * TILE57_OK with *out / *out_len set (free with tile57_free). */
tile57_status tile57_style_template(tile57_scheme scheme, const char *source_tiles,
                                    const char *sprite, const char *glyphs,
                                    uint32_t minzoom, uint32_t maxzoom,
                                    uint8_t tile_encoding,
                                    uint8_t **out, size_t *out_len, tile57_error *err);

/* ---- The symbology of the portrayal catalogue ----------------------------
 *
 * The items of the portrayal catalogue in the library, one at a time: the
 * symbols, the line styles, the area fill patterns, and the colour tokens.
 * tile57_symbology_list gives every item as JSON. tile57_symbology_png draws
 * one item with the pixel path of the engine, the path of the chart views.
 * The calls keep no state, and any thread can make them. */

typedef enum {
    TILE57_SYMBOLOGY_SYMBOL = 0,
    TILE57_SYMBOLOGY_LINESTYLE = 1,
    TILE57_SYMBOLOGY_PATTERN = 2
} tile57_symbology_kind;

/* How tile57_symbology_png draws one item. Start from
 * tile57_symbology_params_defaults: the item at its true size on a 256 x 256
 * box, in the day palette, on NODTA. */
typedef struct tile57_symbology_params {
    tile57_scheme palette;   /* the palette: day, dusk, or night */
    uint32_t px_w, px_h;     /* the box, in CSS px: 1 to 4096 */
    bool pivot;              /* symbol: draw the pivot as a red cross */
    bool bbox;               /* symbol: draw the extent of the drawing */
    double pixel_ratio;      /* device px in one CSS px: above 0, at most 16 */
    double scale;            /* the size relative to the true size: above 0, at most 64 */
    double rotation_deg;     /* symbol: clockwise rotation about the pivot */
    double curve;            /* line style: the arc height over the chord, -1 to 1 */
    double angle_deg;        /* line style: the direction, clockwise from east */
    double phase_x, phase_y; /* pattern: the lattice origin, in CSS px */
    const char *ground;      /* a colour token for the ground, or NULL for NODTA */
} tile57_symbology_params;

/* Fill `p` with the defaults. NULL does nothing. */
void tile57_symbology_params_defaults(tile57_symbology_params *p);

/* Every item of the catalogue as JSON, sorted by ID:
 *   {"px_per_mm":N, "symbols":[{"id","desc","bounds":[x0,y0,x1,y1]}],
 *    "linestyles":[{"id","desc"}], "patterns":[{"id","desc","cell":[w,h]}],
 *    "colors":{"day":[{"token","desc","hex","rgb":[r,g,b]}],"dusk":[...],"night":[...]}}
 * px_per_mm is the CSS px in one mm of an item at scale 1. `bounds` is the
 * extent of the drawing of a symbol about its pivot, in mm. `cell` is the
 * lattice cell of a pattern, in mm. The cell in device px is
 * cell * px_per_mm * scale * pixel_ratio, and its cap is 854 px on a side.
 * Free *out with tile57_free. */
tile57_status tile57_symbology_list(uint8_t **out, size_t *out_len, tile57_error *err);

/* The PNG of one item. The PNG is px_w * pixel_ratio by px_h * pixel_ratio
 * device px. A symbol has its pivot so that the drawing and the pivot sit in
 * the middle. A line style goes through the middle of the box. A pattern
 * fills the box. NULL `p` gives the defaults. An ID that the catalogue does
 * not have gives TILE57_OK with *out NULL. TILE57_ERR_BADARG: an argument is
 * NULL, `kind` or `palette` is not a value of its enum, a number is not
 * finite or is out of its range, `ground` is empty or longer than 16
 * bytes, or the cell of a pattern is over 854 device px on a side at this
 * scale and pixel ratio. The message of `err` names the field and its limit,
 * or the pattern, its cell in px, and the cap.
 * TILE57_ERR_RENDER: the drawing fails. Free *out with tile57_free. */
tile57_status tile57_symbology_png(tile57_symbology_kind kind, const char *id,
                                   const tile57_symbology_params *p,
                                   uint8_t **out, size_t *out_len, tile57_error *err);

/* ======================================================================== *
 * 7. Util
 * ======================================================================== */

/* Drop the engine's reclaimable caches (per-tile GPU geometry pool, and what the
 * charts from tile57_chart_open_tiles have in memory). For a
 * host answering an OS memory warning. Call with NO scene build in flight. */
void tile57_trim_caches(void);

/* GPU-scene ABI self-description: sizeof(tile57_gpu_vertex) |
 * sizeof(tile57_gpu_quad)<<8 | sizeof(tile57_gpu_range)<<16 |
 * sizeof(tile57_gpu_uniforms)<<24. Compare against your compiled sizeofs at
 * startup — a header/library skew otherwise renders garbage (sheared vertex
 * stream, or a uniform block the shaders read past), not an error. */
uint32_t tile57_abi_gpu_layout(void);

/* Populate the process-global read-only registries (the S-100 feature catalogue and
 * the complex-linestyle table) on the calling thread. The first open or bake does it
 * too, and a second thread waits for it, so call this only to have the wait at the
 * start of the program. More calls change nothing. */
void tile57_warmup(void);

/* Free ANY buffer the engine returned (tiles, style JSON, the scamin array,
 * colortables, …). Buffers are length-prefixed at allocation, so the pointer is
 * all it needs — the universal free. NULL does nothing. The header also holds a
 * marker that the free checks and clears, so a pointer the engine did not hand
 * out, or one freed already, is left alone in the common case. The check reads
 * the 16 bytes before the pointer, so pass only pointers from this library. */
void tile57_free(void *ptr);

#ifdef __cplusplus
}
#endif

#endif /* TILE57_H */
