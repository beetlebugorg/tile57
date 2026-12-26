//! One process, one chart, one route. Run a fresh process for each first
//! frame measurement. Disk output and verification follow that measurement.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const api = @import("tile57");
const Counts = @import("calls.zig").Counts;
const Chart = api.Chart;
const Str = []const u8;

const Route = enum { source, archive };
const Target = enum { png, canvas };
const View = struct {
    lon: f64,
    lat: f64,
    zoom: f64,
    width: u32,
    height: u32,
    safety_contour_m: f64,
    safety_depth_m: f64,

    fn settings(v: View) api.Mariner {
        return .{ .safety_contour = v.safety_contour_m, .safety_depth = v.safety_depth_m };
    }

    fn draw(v: View, chart: *Chart, target: Target, m: *const api.Mariner, counts: *Counts) ![]u8 {
        const table = counts.table();
        return chart.renderView(v.lon, v.lat, v.zoom, v.width, v.height, .day, m, if (target == .canvas) .callback else .png, if (target == .canvas) &table else null);
    }
};

fn milliseconds(start: std.Io.Timestamp, end: std.Io.Timestamp) f64 {
    const ns = start.durationTo(end).toNanoseconds();
    return @as(f64, @floatFromInt(ns)) / 1e6;
}

fn depth(text: Str) !f64 {
    const d = try std.fmt.parseFloat(f64, text);
    if (!std.math.isFinite(d)) return error.NonFinite;
    return d;
}

fn writeNew(io: std.Io, path: Str, bytes: Str) !void {
    const f = try std.Io.Dir.cwd().createFile(io, path, .{ .exclusive = true });
    defer f.close(io);
    try f.writeStreamingAll(io, bytes);
}

const Evidence = struct {
    features: usize = 0,
    with_instructions: usize = 0,
    null_streams: usize = 0,
    explicit_null: usize = 0,
    alerts: usize = 0,
    isolated: usize = 0,
    unknown_symbols: usize = 0,

    fn read(streams: []const ?Str) Evidence {
        var r: Evidence = .{ .features = streams.len };
        for (streams) |entry| {
            const text = entry orelse {
                r.null_streams += 1;
                continue;
            };
            r.with_instructions += 1;
            var parts = std.mem.splitScalar(u8, text, ';');
            var unknown = false;
            var alert = false;
            var isolated = false;
            var empty = false;
            while (parts.next()) |part| {
                if (std.mem.startsWith(u8, part, "AlertReference:")) alert = true;
                if (std.mem.eql(u8, part, "NullInstruction")) empty = true;
                if (std.mem.eql(u8, part, "PointInstruction:ISODGR01")) isolated = true;
                if (std.mem.endsWith(u8, part, "Instruction:QUESMRK1")) unknown = true;
            }
            if (alert) r.alerts += 1;
            if (empty) r.explicit_null += 1;
            if (isolated) r.isolated += 1;
            if (unknown) r.unknown_symbols += 1;
        }
        return r;
    }
};

fn commands(view: View, chart: *Chart, m: *const api.Mariner, expected: Counts) !u64 {
    var trace = Counts{ .fingerprint = 0 };
    const empty = try view.draw(chart, .canvas, m, &trace);
    defer api.freeBytes(empty);
    const result = trace.fingerprint.?;
    trace.fingerprint = null;
    if (trace.invalid or !std.meta.eql(expected, trace)) return error.InconsistentCanvas;
    return result;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 13) {
        std.debug.print("usage: verify-view source|archive png|canvas cell.000 update lon lat zoom width height contour depth image.png|-\n", .{});
        return error.ExpectedView;
    }
    const route = std.meta.stringToEnum(Route, args[1]) orelse return error.ExpectedRoute;
    const target = std.meta.stringToEnum(Target, args[2]) orelse return error.ExpectedTarget;
    const expected = try std.fmt.parseInt(u32, args[4], 10);
    const view = View{
        .lon = try depth(args[5]),
        .lat = try depth(args[6]),
        .zoom = try depth(args[7]),
        .width = try std.fmt.parseInt(u32, args[8], 10),
        .height = try std.fmt.parseInt(u32, args[9], 10),
        .safety_contour_m = try depth(args[10]),
        .safety_depth_m = try depth(args[11]),
    };
    const settings = view.settings();
    if (target == .canvas and !std.mem.eql(u8, args[12], "-")) return error.CanvasHasNoImage;
    var counters = Counts{};
    api.portray.setQuiet(true);
    const start = std.Io.Clock.awake.now(io);
    const archive = if (route == .archive) (try api.bake.chartBytes(args[3], null)) orelse return error.NoArchive else null;
    defer if (archive) |data| api.freeBytes(data);
    const baked = std.Io.Clock.awake.now(io);
    const chart = if (archive) |data| try Chart.openBytes(data, .pmtiles, null) else try Chart.openSource(io, args[3]);
    defer chart.deinit();
    const opened = std.Io.Clock.awake.now(io);
    try chart.prepareView(&settings);
    const prepared = std.Io.Clock.awake.now(io);
    const bytes = try view.draw(chart, target, &settings, &counters);
    const done = std.Io.Clock.awake.now(io);
    defer api.freeBytes(bytes);

    // Compare a second frame and a round trip through a different contour
    // with the first frame. The other settings are unchanged.
    const report = try chart.report(a);
    if (!report.complete() or report.cancelled() or report.charts.len != 1) return error.BadSource;
    const entry = report.charts[0];
    const src = entry.source orelse return error.MissingReport;
    if (src.update != expected) return error.WrongUpdate;
    if (target == .canvas and (counters.invalid or counters.vertices == 0)) return error.BadCanvas;
    if (target == .png and !std.mem.startsWith(u8, bytes, "\x89PNG\r\n\x1a\n")) return error.BadPng;
    const evidence = if (route == .source) Evidence.read((try chart.sourceView(&settings)).streams) else null;
    var again = Counts{};
    const warm = std.Io.Clock.awake.now(io);
    const bytes2 = try view.draw(chart, target, &settings, &again);
    const reused = std.Io.Clock.awake.now(io);
    defer api.freeBytes(bytes2);
    if (!std.mem.eql(u8, bytes, bytes2) or !std.meta.eql(counters, again)) return error.RedrawChanged;
    const digest = if (target == .canvas) try commands(view, chart, &settings, counters) else null;
    var changed = settings;
    changed.safety_contour = if (settings.safety_contour == 10) 30 else 10;
    var other = Counts{};
    const switch_start = std.Io.Clock.awake.now(io);
    const bytes3 = try view.draw(chart, target, &changed, &other);
    const switched = std.Io.Clock.awake.now(io);
    defer api.freeBytes(bytes3);
    if (other.invalid) return error.BadCanvas;
    const changed_digest = if (target == .canvas) try commands(view, chart, &changed, other) else null;
    var restored = Counts{};
    const bytes4 = try view.draw(chart, target, &settings, &restored);
    defer api.freeBytes(bytes4);
    if (!std.mem.eql(u8, bytes, bytes4) or !std.meta.eql(counters, restored)) return error.RestoreChanged;
    if (digest) |wanted| if (try commands(view, chart, &settings, restored) != wanted) return error.CommandsChanged;
    const hits = try chart.queryFeatures(a, view.lon, view.lat, view.zoom);
    const json = try std.json.Stringify.valueAlloc(a, .{
        .route = route,
        .target = target,
        .rule_engine = @tagName(api.portray.engine),
        .name = entry.name,
        .standard = src.standard,
        .update = src.update,
        .applied = src.applied,
        .view = view,
        .ms = .{
            .bake = if (archive != null) milliseconds(start, baked) else 0,
            .open = milliseconds(baked, opened),
            .prepare = milliseconds(opened, prepared),
            .draw = milliseconds(prepared, done),
            .first = milliseconds(start, done),
            .redraw = milliseconds(warm, reused),
            .change = milliseconds(switch_start, switched),
        },
        .archive_bytes = if (archive) |data| data.len else 0,
        .png_bytes = bytes.len,
        .canvas = if (target == .canvas) counters else null,
        .command_digest = digest,
        .changed_command_digest = changed_digest,
        .png_digest = if (target == .png) std.hash.Wyhash.hash(0, bytes) else null,
        .streams = evidence,
        .center_hits = hits.len,
        .changed_contour_m = changed.safety_contour,
        .different_png = if (target == .png) !std.mem.eql(u8, bytes, bytes3) else null,
        .repeated_and_restored = true,
    }, .{});
    if (!std.mem.eql(u8, args[12], "-")) try writeNew(io, args[12], bytes);
    try std.Io.File.stdout().writeStreamingAll(io, json);
    try std.Io.File.stdout().writeStreamingAll(io, "\n");
}
