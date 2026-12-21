const std = @import("std");
const style = @import("style");
const common = @import("common.zig");
const Flags = common.Flags;
const usageErr = common.usageErr;
const resolveCatalogDir = common.resolveCatalogDir;
const colorTablesBytes = common.colorTablesBytes;

/// `style <portrayal-catalog-dir> --scheme S -o <out.json> [--colortables FILE]
///  [--source-tiles T] [--sprite BASE] [--glyphs TMPL] [--pmtiles-url URL]
///  [--minzoom N] [--maxzoom N] [mariner flags]` — emit one MapLibre style.json
/// (colours from an explicit colortables.json or computed from the
/// catalogue). The mariner flags are the flags of `render`. With none, the
/// style is the template.
pub fn run(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    var catalog: ?[]const u8 = null;
    var colortables: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var scheme: []const u8 = "day";
    var opts = style.Options{ .scheme = "day", .colortables_json = "" };
    // The mariner display flags. With none, the style is the template.
    var m: @typeInfo(@TypeOf(opts.mariner)).optional.child = .{};
    var mariner_set = false;
    var palette: ?[]const u8 = null;
    var f = Flags{ .args = args };
    while (f.next()) |arg| {
        if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--output")) {
            out = f.val(arg) orelse return;
        } else if (std.mem.eql(u8, arg, "--colortables")) {
            colortables = f.val(arg) orelse return;
        } else if (std.mem.eql(u8, arg, "--scheme")) {
            scheme = f.val(arg) orelse return;
        } else if (std.mem.eql(u8, arg, "--source-tiles")) {
            opts.source_tiles = f.val(arg) orelse return;
        } else if (std.mem.eql(u8, arg, "--sprite")) {
            opts.sprite = f.val(arg) orelse return;
        } else if (std.mem.eql(u8, arg, "--glyphs")) {
            opts.glyphs = f.val(arg) orelse return;
        } else if (std.mem.eql(u8, arg, "--pmtiles-url")) {
            opts.pmtiles_url = f.val(arg) orelse return;
        } else if (std.mem.eql(u8, arg, "--minzoom")) {
            opts.minzoom = f.int(u32, arg) orelse return;
        } else if (std.mem.eql(u8, arg, "--maxzoom")) {
            opts.maxzoom = f.int(u32, arg) orelse return;
        } else if (common.marinerFlag(&f, arg, &m, &palette)) |hit| {
            if (hit) {
                if (!std.mem.eql(u8, arg, "--palette")) mariner_set = true;
                continue;
            }
            if (std.mem.startsWith(u8, arg, "-")) return usageErr("unknown flag");
            if (catalog == null) catalog = arg;
        } else {
            return;
        }
    }
    const out_path = out orelse return usageErr("missing -o/--output <out.json>");
    if (palette) |p| scheme = p;
    opts.scheme = scheme;
    if (mariner_set) {
        m.scheme = std.meta.stringToEnum(@TypeOf(m.scheme), scheme) orelse return usageErr("palette must be day|dusk|night");
        opts.mariner = m;
    }
    // Colours come from an explicit --colortables JSON, else are computed from
    // the catalogue's colorProfile.xml (identical output).
    opts.colortables_json = if (colortables) |ctf|
        try std.Io.Dir.cwd().readFileAlloc(io, ctf, a, .unlimited)
    else
        try colorTablesBytes(io, a, resolveCatalogDir(catalog));
    // Complex-linestyle decoration layers (per-id dasharray + line-placed symbols) come
    // from the analysed linestyles.json — the same catalogue as the colours. Absent →
    // the un-tessellated ls_style runs draw as plain solid lines.
    opts.linestyles_json = common.linestylesBytes(io, a, resolveCatalogDir(catalog)) catch null;
    const style_json = try style.json(a, opts);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = style_json });
    std.debug.print("wrote {s} ({s}, {d} bytes)\n", .{ out_path, scheme, style_json.len });
}
