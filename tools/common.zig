//! Shared CLI helpers for the tile57 subcommands: the argv flag cursor, the
//! rules/catalogue resolvers, the bundle emitter aliases, the terminal/mercator
//! geometry helpers, and the usage/error printers. Imported by the per-command
//! modules (and the dispatcher in main.zig).

const std = @import("std");
const source = @import("engine").s101.source; // the open of a source chart
const errors = @import("errors");
const mariner = @import("style").mariner;
pub const errorText = errors.describe;
const bundle = @import("bundle"); // chart-bundle pipeline (asset emitters etc.) — the lib owns it

pub const VERSION = "tile57 " ++ @import("buildinfo").version;

test "the version banner comes from the build" {
    const built = @import("buildinfo").version;
    try std.testing.expectEqualStrings("tile57 " ++ built, VERSION);
    // A release passes the tag as -Dversion, so the value has to parse as a
    // semantic version.
    _ = try std.SemanticVersion.parse(built);
}

// Env access lives in the Lua C shim (Zig gates env behind std.Io);
// returns the S-101 rules dir from TILE57_S101_RULES or null. Mirrors capi.zig.
extern fn tg_env_rules() callconv(.c) ?[*:0]const u8;

// Resolve the S-101 rules directory: explicit --rules, else TILE57_S101_RULES,
// else "" — which tells the portrayal engine to use the rules embedded in the
// binary (rules_embed.zig), so tile57 needs no on-disk catalogue. A non-empty
// path is layered onto package.path ahead of the embedded searcher, so an
// explicit dir always wins.
// A build with the Zig rules only cannot run a folder of rules, so it stops here.
pub fn resolveRulesDir(explicit: ?[]const u8) []const u8 {
    const dir = explicit orelse if (tg_env_rules()) |dirz| std.mem.span(dirz) else return "";
    if (dir.len != 0 and !@import("engine").portray.has_lua) {
        const from = if (explicit != null) "--rules" else "TILE57_S101_RULES";
        std.debug.print("error: {s} names a folder of Lua rules, and this build has only the Zig rules. Build tile57 with -Dlua-rules for it.\n", .{from});
        std.process.exit(1);
    }
    return dir;
}

// Flag cursor shared by the subcommands: walk argv[2..], pull a value (or an int)
// for a flag, and on a missing/bad value print usage and yield null so the caller
// can `orelse return`. next() pre-increments, so its first call returns argv[2].
pub const Flags = struct {
    args: []const [:0]const u8,
    i: usize = 1,

    pub fn next(f: *Flags) ?[]const u8 {
        f.i += 1;
        return if (f.i < f.args.len) f.args[f.i] else null;
    }
    pub fn val(f: *Flags, flag: []const u8) ?[]const u8 {
        f.i += 1;
        if (f.i >= f.args.len) {
            usageErrFmt("missing value for {s}", .{flag});
            return null;
        }
        return f.args[f.i];
    }
    pub fn int(f: *Flags, comptime T: type, flag: []const u8) ?T {
        const v = f.val(flag) orelse return null;
        return std.fmt.parseInt(T, v, 10) catch {
            usageErrFmt("{s} must be an integer", .{flag});
            return null;
        };
    }
};

// ---- mariner flags ------------------------------------------------------

/// The mariner display flags that `render` and `style` share. Gives true when
/// `arg` is one of them and sets it on `m` (a mariner Settings), false when
/// `arg` is not one of them, and null after a usage error. `--palette` sets
/// `palette`.
pub fn marinerFlag(f: *Flags, arg: []const u8, m: anytype, palette: *?[]const u8) ?bool {
    const eql = std.mem.eql;
    if (eql(u8, arg, "--palette")) {
        palette.* = f.val(arg) orelse return null;
    } else if (eql(u8, arg, "--safety")) {
        m.safety_contour = metres(f, arg) orelse return null;
    } else if (eql(u8, arg, "--safety-depth")) {
        m.safety_depth = metres(f, arg) orelse return null;
    } else if (eql(u8, arg, "--shallow")) {
        m.shallow_contour = metres(f, arg) orelse return null;
    } else if (eql(u8, arg, "--deep")) {
        m.deep_contour = metres(f, arg) orelse return null;
    } else if (eql(u8, arg, "--two-shades")) {
        m.four_shade_water = false;
    } else if (eql(u8, arg, "--four-shades")) {
        m.four_shade_water = true;
    } else if (eql(u8, arg, "--shallow-pattern")) {
        m.shallow_pattern = true;
    } else if (eql(u8, arg, "--feet")) {
        m.depth_unit = .feet;
    } else if (eql(u8, arg, "--date")) {
        m.date_view = f.val(arg) orelse return null;
        if (mariner.viewingDay(m, 0) == null) {
            usageErr("--date needs a day as YYYYMMDD, such as 20260715");
            return null;
        }
    } else if (eql(u8, arg, "--language")) {
        m.preferred_language = f.val(arg) orelse return null;
        if (!isLanguage(m.preferred_language)) {
            usageErr(language_words);
            return null;
        }
    } else if (eql(u8, arg, "--no-names")) {
        m.text_names = false;
    } else if (eql(u8, arg, "--no-light-text")) {
        m.show_light_descriptions = false;
    } else if (eql(u8, arg, "--no-other-text")) {
        m.text_other = false;
    } else if (eql(u8, arg, "--official-text")) {
        m.official_text = true;
    } else if (eql(u8, arg, "--no-other")) {
        m.display_other = false;
    } else if (eql(u8, arg, "--soundings")) {
        m.show_soundings = true;
    } else if (eql(u8, arg, "--no-soundings")) {
        m.show_soundings = false;
    } else if (eql(u8, arg, "--plain")) {
        m.boundary_style = .plain;
    } else if (eql(u8, arg, "--symbolized")) {
        m.boundary_style = .symbolized;
    } else if (eql(u8, arg, "--simplified")) {
        m.simplified_points = true;
    } else if (eql(u8, arg, "--shallow-dangers")) {
        m.show_isolated_dangers_shallow = true;
    } else if (eql(u8, arg, "--no-shallow-dangers")) {
        m.show_isolated_dangers_shallow = false;
    } else if (eql(u8, arg, "--full-sectors")) {
        m.show_full_sector_lines = true;
    } else return false;
    return true;
}

fn metres(f: *Flags, flag: []const u8) ?f64 {
    const v = f.val(flag) orelse return null;
    // parseFloat takes "nan" and "inf" too, and with one of them the picture is empty.
    const m = std.fmt.parseFloat(f64, v) catch std.math.nan(f64);
    if (std.math.isFinite(m)) return m;
    usageErrFmt("{s} needs metres", .{flag});
    return null;
}

// ---- assets / bundle ----------------------------------------------------

// Resolve the PortrayalCatalog directory: explicit arg, else "" — which tells the
// asset emitters below to use the catalogue embedded in the binary (catalog_embed
// / catalog), so the CLI needs no on-disk catalogue. A non-empty path reads the
// assets from disk instead, overriding the embedded copy.
// A path that is no folder ends the program, with its name.
pub fn resolveCatalogDir(io: std.Io, explicit: ?[]const u8) []const u8 {
    const path = explicit orelse return "";
    var d = std.Io.Dir.cwd().openDir(io, path, .{}) catch |e| failMsg(path, switch (e) {
        error.FileNotFound => "the folder of the catalogue does not exist",
        error.NotDir => "it is a file, not the folder of a catalogue",
        else => errors.describe(e),
    });
    d.close(io);
    return path;
}

// "embedded" when the catalogue is served from the binary (dir == ""), else `dir`
// — for the per-command progress prints.
pub fn catalogLabel(dir: []const u8) []const u8 {
    return if (dir.len == 0) "embedded" else dir;
}

// ---- assets / bundle emitters: moved to src/bundle.zig (the lib owns the pipeline;
// the CLI is a thin wrapper). Aliased so the command handlers below are unchanged. --
pub const emitColorTables = bundle.emitColorTables;
pub const emitLinestyles = bundle.emitLinestyles;
pub const emitSprites = bundle.emitSprites;
pub const emitPatterns = bundle.emitPatterns;
pub const emitSpriteMln = bundle.emitSpriteMln;
pub const colorTablesBytes = bundle.colorTablesBytes;
pub const linestylesBytes = bundle.linestylesBytes;
pub const spriteAtlasBytes = bundle.spriteAtlasBytes;
pub const patternAtlasBytes = bundle.patternAtlasBytes;
pub const spriteMlnBytes = bundle.spriteMlnBytes;
pub const DEFAULT_CSS = bundle.DEFAULT_CSS;

// A lon/lat's Web-Mercator world-pixel position on a `world`-pixel globe.
pub fn worldPxOf(lon: f64, lat: f64, world: f64) [2]f64 {
    const rad = lat * std.math.pi / 180.0;
    const y = std.math.log(f64, std.math.e, std.math.tan(std.math.pi / 4.0 + rad / 2.0));
    return .{
        (lon + 180.0) / 360.0 * world,
        (1.0 - y / std.math.pi) / 2.0 * world,
    };
}

// Shift a latitude by `px` screen pixels (positive = north) on a `world`-pixel
// Web-Mercator globe — exact Mercator, so panning doesn't drift at high lat.
pub fn mercShift(lat: f64, px: f64, world: f64) f64 {
    const rad = lat * std.math.pi / 180.0;
    const y = std.math.log(f64, std.math.e, std.math.tan(std.math.pi / 4.0 + rad / 2.0));
    const y2 = y + px * 2.0 * std.math.pi / world;
    const lat2 = (2.0 * std.math.atan(std.math.exp(y2)) - std.math.pi / 2.0) * 180.0 / std.math.pi;
    return std.math.clamp(lat2, -85.0, 85.0);
}

// The controlling terminal's {cols, rows, xpixel, ypixel}, or null when
// stdout isn't a TTY (or the platform gives us no TIOCGWINSZ) — the `ascii`
// grid's no-wrap default and the `--sixel` pixel geometry. xpixel/ypixel are
// 0 when the terminal doesn't report them.
// The std.Progress terminal-size pattern (Io.operate device_io_control).
pub fn terminalSize(io: std.Io) ?[4]u32 {
    if (@import("builtin").os.tag == .windows) return null;
    const f = std.Io.File.stdout();
    if ((f.isTty(io) catch return null) == false) return null;
    var ws: std.posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
    const err = (io.operate(.{ .device_io_control = .{
        .file = f,
        .code = std.posix.T.IOCGWINSZ,
        .arg = &ws,
    } }) catch return null).device_io_control;
    if (err < 0) return null;
    if (ws.col == 0 or ws.row == 0) return null;
    return .{ ws.col, ws.row, ws.xpixel, ws.ypixel };
}

// The terminal's character-cell size in pixels for sixel geometry: reported
// xpixel/ypixel over cols/rows when available, else the common 10x20 guess.
pub fn cellPx(ts: ?[4]u32) [2]u32 {
    if (ts) |t| {
        if (t[2] > 0 and t[3] > 0) return .{ @max(4, t[2] / t[0]), @max(8, t[3] / t[1]) };
    }
    return .{ 10, 20 };
}

/// Prints a failure on stderr and ends the program with exit code 1. For an
/// input that does not read: a command with no output and exit code 0 reads as
/// a chart with nothing in it.
pub fn fail(path: []const u8, e: anyerror) noreturn {
    failMsg(path, errors.describe(e));
}

/// The same, with the cause in the words of the caller.
pub fn failMsg(path: []const u8, msg: []const u8) noreturn {
    std.debug.print("error: {s}: {s}\n", .{ path, msg });
    std.process.exit(1);
}

/// The bytes of a file that a command needs. A file that does not read ends the
/// program, with the name of the file and the cause.
pub fn readFile(io: std.Io, a: std.mem.Allocator, path: []const u8) []const u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited) catch |e| fail(path, e);
}

/// Writes a file of the output, or ends the program with its name and the cause.
pub fn writeFile(io: std.Io, path: []const u8, data: []const u8) void {
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data }) catch |e| failWrite(path, e);
}

/// Makes the folder of the output and the folders above it, or ends the program.
pub fn makeFolder(io: std.Io, path: []const u8) void {
    std.Io.Dir.cwd().createDirPath(io, path) catch |e| failWrite(path, e);
}

fn failWrite(path: []const u8, e: anyerror) noreturn {
    failMsg(path, switch (e) {
        error.FileNotFound => "cannot write it: the folder does not exist",
        error.NotDir => "cannot write it: a file has the name of the folder",
        error.IsDir => "cannot write it: it is a folder",
        error.AccessDenied, error.PermissionDenied, error.ReadOnlyFileSystem => "cannot write it: no permission",
        error.NoSpaceLeft => "cannot write it: the disk is full",
        else => errors.describe(e),
    });
}

// ---- values of the command line -----------------------------------------

/// The middle of a picture and its zoom.
pub const View = struct { lon: f64, lat: f64, zoom: f64 };

/// The deepest zoom that a command takes.
pub const MAX_ZOOM = 24;

/// The value of --view, or null when it is no place on a chart.
pub fn parseView(v: []const u8) ?View {
    var n: [3]f64 = undefined;
    var it = std.mem.splitScalar(u8, v, ',');
    for (&n) |*x| x.* = std.fmt.parseFloat(f64, it.next() orelse return null) catch return null;
    if (it.next() != null) return null;
    // A comparison with a NaN is false, so a NaN is no place.
    if (!(@abs(n[0]) <= 180 and @abs(n[1]) <= 90 and n[2] >= 0 and n[2] <= MAX_ZOOM)) return null;
    return .{ .lon = n[0], .lat = n[1], .zoom = n[2] };
}
pub const view_words = std.fmt.comptimePrint("--view needs LON,LAT,ZOOM: a longitude from -180 to 180, a latitude from -90 to 90, and a zoom from 0 to {d}", .{MAX_ZOOM});

/// A tile address.
pub const Tile = struct { z: u8, x: u32, y: u32 };

/// The address of three words, or null when that zoom has no such tile.
pub fn parseTile(z: []const u8, x: []const u8, y: []const u8) ?Tile {
    const t: Tile = .{
        .z = std.fmt.parseInt(u8, z, 10) catch return null,
        .x = std.fmt.parseInt(u32, x, 10) catch return null,
        .y = std.fmt.parseInt(u32, y, 10) catch return null,
    };
    if (t.z > MAX_ZOOM) return null;
    const n = @as(u32, 1) << @intCast(t.z);
    return if (t.x < n and t.y < n) t else null;
}
pub const tile_words = std.fmt.comptimePrint("a tile needs Z X Y: a zoom from 0 to {d}, and X and Y from 0 to 2^Z - 1", .{MAX_ZOOM});

/// A language has the form of an ISO 639-2 code: three small letters.
pub fn isLanguage(v: []const u8) bool {
    if (v.len != 3) return false;
    for (v) |c| if (!std.ascii.isLower(c)) return false;
    return true;
}
pub const language_words = "--language needs an ISO 639-2 code of three letters, such as eng or fra";

test "a view, a tile, and a language that do not exist" {
    const t = std.testing;
    try t.expectEqual(View{ .lon = -76.48, .lat = 38.974, .zoom = 15 }, parseView("-76.48,38.974,15").?);
    try t.expectEqual(View{ .lon = 180, .lat = -90, .zoom = 0 }, parseView("180,-90,0").?);
    for ([_][]const u8{ "500,95,15", "0,95,15", "181,0,1", "0,0,-1", "0,0,25", "nan,0,1", "0,inf,1", "0,0", "0,0,1,2", "", "a,b,c" }) |v|
        try t.expect(parseView(v) == null);
    try t.expectEqual(Tile{ .z = 3, .x = 7, .y = 0 }, parseTile("3", "7", "0").?);
    try t.expectEqual(Tile{ .z = 24, .x = 16777215, .y = 0 }, parseTile("24", "16777215", "0").?);
    for ([_][3][]const u8{ .{ "3", "99", "99" }, .{ "3", "8", "0" }, .{ "0", "0", "1" }, .{ "25", "0", "0" }, .{ "-1", "0", "0" }, .{ "a", "0", "0" } }) |v|
        try t.expect(parseTile(v[0], v[1], v[2]) == null);
    try t.expect(isLanguage("fra"));
    for ([_][]const u8{ "english", "en", "FRA", "", "f a" }) |v| try t.expect(!isLanguage(v));
}

/// Opens a source chart with the updates beside it, in either format. All of it
/// is in `a`, an arena. With `say`, stderr gets each update that is not used.
pub fn openChart(io: std.Io, a: std.mem.Allocator, dir: std.Io.Dir, path: []const u8, say: bool) !source.Opened {
    const files = try source.read(io, a, dir, path, null);
    const o = try source.open(a, files);
    if (say) {
        var w: std.Io.Writer.Allocating = .init(a);
        try o.report.print(&w.writer, files.name);
        std.debug.print("{s}", .{w.written()});
    }
    return o;
}

/// Prints one line for a wrong command line, and the way to the help,
/// and ends the program with the status 2. A script that calls tile57
/// must see that the command did not run.
pub fn usageErr(msg: []const u8) void {
    usageErrFmt("{s}", .{msg});
}

pub fn usageErrFmt(comptime fmt: []const u8, args: anytype) void {
    std.debug.print("error: " ++ fmt ++ "\n" ++ help_hint, args);
    std.process.exit(2);
}

pub const help_hint = "Run \"tile57 help\" for the commands and their flags.\n";

/// Writes the usage of the program to stdout, so that a pipe to grep or to
/// a pager gets it.
pub fn printUsage(io: std.Io) void {
    std.Io.File.stdout().writeStreamingAll(io, VERSION ++
        \\ — offline S-57 -> PMTiles baker / inspector
        \\
        \\usage:
        \\  tile57 bake <cell.000 | ENC_ROOT | chart.KAP | BSB_ROOT | archive.zip> -o <out-dir> [--rules DIR] [-j N] [--no-aux] [--feature-links]
        \\      Produce a live-composite structure: bake each chart (a single .000 +
        \\      its auto-discovered updates, OR every <CELL>.000 in an ENC_ROOT, at
        \\      native band scale) to its own directory, <out>/<STEM>/<STEM>.pmtiles,
        \\      with M_COVR coverage embedded and a .sha content hash beside it, then
        \\      write the ownership partition to <out>/partition.tpart. The text and
        \\      pictures a chart references travel in that chart's directory. A runtime
        \\      compositor (compose-tile / the C ABI) serves any tile ON DEMAND from
        \\      this structure — there is no merged archive.
        \\      A .KAP sheet or a BSB_ROOT of them bakes the same structure with PNG
        \\      tiles, clipped to each sheet's PLY border and carrying its scale and
        \\      edition date. One bake writes one kind of library.
        \\      -o, --output DIR    output directory (required)
        \\      --rules DIR         S-101 portrayal rules directory (default: embedded).
        \\                          The rules are Lua files, and the build needs -Dlua-rules.
        \\      -j, --workers N     bake threads (default: min(cores/2, 8)). A MEMORY
        \\                          bound: each worker holds a whole cell's working set.
        \\      --no-aux            bake the charts alone, without the text and
        \\                          pictures they reference.
        \\      --feature-links     write each feature's LNAM and LNAM_REFS (the
        \\                          S-57 feature-to-feature links) into the tiles.
        \\
        \\  tile57 style [CATALOG] -o <style.json> [--scheme S] [--sprite URL] [--glyphs URL] [mariner flags]
        \\      Write one MapLibre style.json for the tiles of a bake. The mariner
        \\      flags are those of render: --palette, --safety M, --safety-depth M,
        \\      --shallow M, --deep M, --two-shades, --four-shades,
        \\      --shallow-pattern, --feet,
        \\      --language CODE,
        \\      --no-names, --no-light-text, --no-other-text, --no-other,
        \\      --soundings, --no-soundings, --plain, --symbolized, --simplified,
        \\      --no-shallow-dangers, --full-sectors, --official-text.
        \\      With none, the style is the template.
        \\
        \\  tile57 sheet -o <file.pdf> [--palette day|dusk|night] [--catalog DIR]
        \\      Write a PDF of the portrayal catalogue: every symbol at its true
        \\      size with its pivot and extent, every area fill pattern, every line
        \\      style, and the colours of the palette, each section sorted by ID.
        \\      --palette NAME      day (default), dusk, or night
        \\      --catalog DIR       the catalogue folder that holds Symbols,
        \\                          AreaFills, LineStyles, and ColorProfiles
        \\                          (default: embedded).
        \\                          The rules are Lua files, and the build needs -Dlua-rules.
        \\
        \\  tile57 cases index <cell.000>... [--instances] [--max N] [--rules DIR]
        \\      Portray each chart and print, tab-separated, where each catalogue
        \\      item draws: the symbols, the line styles, and the area patterns,
        \\      with a count for each chart. --instances adds the positions, at
        \\      most N for each item of a chart (default 50).
        \\
        \\  tile57 cases ground --index FILE [--manifest FILE] [-o FILE] <cell.000>...
        \\      Give each catalogue item its typical ground as JSON: LANDA, or a
        \\      depth band (DEPIT, DEPVS, DEPMS, DEPMD, DEPDW). The ground under
        \\      the cases of the index comes first. An item of the manifest with
        \\      no case gets the ground of the S-101 rules that draw it.
        \\
        \\  tile57 realcheck <archives | kaps | mbtiles> <file | dir>... [--sample N]
        \\      Decode real chart files and print one line for each: every tile entry
        \\      of a .pmtiles, the raster of a .kap, or a tile sample of a .mbtiles.
        \\      A folder is walked for files of the kind. Exits 1 when a file fails.
        \\
    ) catch {};
}
