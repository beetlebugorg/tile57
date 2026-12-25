//! Tests of `tile57::chart open` and `tile57::enc`: the updates beside a chart,
//! a native S-101 chart, and a chart with no features.

const std = @import("std");
const ztcl = @import("ztcl");
const tile57 = @import("tile57");
const binding = @import("binding.zig");

const Interp = ztcl.interp.Interp;
const testing = std.testing;
const evalOk = binding.evalOk;
const tc = tile57.formats.s101.testchart;

const Fixture = struct {
    it: Interp,
    arena: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,

    fn init(f: *Fixture, opts: binding.Options) !void {
        tile57.portray.setQuiet(true);
        f.arena = .init(testing.allocator);
        f.tmp = testing.tmpDir(.{});
        try f.it.init(testing.allocator);
        try binding.register(&f.it, opts);
        const dir = try std.fs.path.join(f.arena.allocator(), &.{ ".zig-cache", "tmp", &f.tmp.sub_path });
        _ = try evalOk(&f.it, try std.fmt.allocPrint(f.arena.allocator(), "set dir {{{s}}}", .{dir}));
        _ = try evalOk(&f.it, "proc code {args} { catch {uplevel #0 $args} m o; list [dict get $o -errorcode] $m }");
    }
    fn deinit(f: *Fixture) void {
        binding.unregister(&f.it);
        f.it.deinit();
        f.tmp.cleanup();
        f.arena.deinit();
    }
    fn put(f: *Fixture, name: []const u8, data: []const u8) !void {
        try tc.write(testing.io, f.tmp.dir, &.{.{ .name = name, .data = data }});
    }
    fn expect(f: *Fixture, want: []const u8, script: []const u8) !void {
        testing.expectEqualStrings(want, try evalOk(&f.it, script)) catch |e| {
            std.debug.print("script: {s}\n", .{script});
            return e;
        };
    }
};

test "chart open applies the updates, and gives the instructions of the bake" {
    var f: Fixture = undefined;
    try f.init(.{ .io = testing.io, .gpa = testing.allocator });
    defer f.deinit();
    const a = f.arena.allocator();
    for ([_]bool{ false, true }) |native| {
        const base = if (native) try tc.s101Base(a, .{ .edition = "2.0" }) else try tc.s57Base(a, .{}, true);
        try f.put("TS5TEST1.000", base);
        var ups: [2][]const u8 = undefined;
        for (&ups, 1..) |*u, n| {
            const id: tc.Id = .{ .update = @intCast(n) };
            u.* = if (native) try tc.s101Update(a, id, .adds) else try tc.s57Update(a, id, .adds);
            try f.put(try std.fmt.allocPrint(a, "TS5TEST1.{d:0>3}", .{n}), u.*);
        }
        try f.expect("cell 2 1", "set c [tile57::chart open $dir/TS5TEST1.000]; set i [$c info]; list [dict get $i kind] [dict get $i update] [dict get $i complete]");
        try f.expect("4", "llength [$c features]");
        try f.expect("2 3", "$c features OBSTRN");
        try f.expect(if (native) "Obstruction point" else "OBSTRN point", "set o [$c feature 3]; list [dict get $o class] [dict get $o prim]");
        try f.expect("2", if (native) "dict get [dict get $o attrs] valueOfSounding" else "dict get [dict get $o attrs] VALSOU");
        try f.expect("", "dict get [$c report] unused");
        try f.expect(if (native) "s101" else "s57", "dict get [$c report] standard");

        // The same chart through the open that the bake uses, and its rules.
        const files = try tile57.source.Files.fromBytes(a, "TS5TEST1.000", base, &ups);
        const o = try tile57.source.open(a, files);
        const streams = try tile57.portray.cell(a, &o.cell, "", .{});
        for (streams, 0..) |s, i| {
            const got = try evalOk(&f.it, try std.fmt.allocPrint(a, "set r {{}}; foreach p [$c portray -feature {d}] {{ lassign $p k v; append r $k [expr {{$v eq {{}} ? {{}} : \":$v\"}}] \\; }}; set r", .{i}));
            const want = std.mem.trimEnd(u8, s orelse "", ";");
            try testing.expectEqualStrings(want, std.mem.trimEnd(u8, got, ";"));
        }
        // The feature draws, and a pick finds it.
        try f.expect("1", "expr {[string length [$c png -at {-76.45 38.95} -zoom 13 -size {64 64}]] > 100}");
        // The same view as raw pixels: the header, then three bytes a pixel.
        try f.expect("P6 64 48 255 9229", "set p [$c ppm -at {-76.45 38.95} -zoom 13 -size {64 48}]; list {*}[string range $p 0 12] [string length $p]");
        try f.expect("1", "expr {3 in [$c at -76.46 38.95 15]}");
        // What the feature draws has the class of the chart itself.
        try f.expect(if (native) "Obstruction" else "OBSTRN", "set k {}; foreach d [$c display -76.46 38.95 15] { if {[dict get $d feature] == 3} { set k [dict get $d class] } }; set k");
        _ = try evalOk(&f.it, "$c close");
        // The archive of the bake has the report.
        try f.expect("archive 2 1", "set c [tile57::chart open -bytes [tile57::bake chart $dir/TS5TEST1.000]]; set i [$c info]; list [dict get $i kind] [dict get $i update] [dict get $i complete]");
        // A pick names what the settings of the view show.
        const class = if (native) "Obstruction" else "OBSTRN";
        _ = try evalOk(&f.it, "set m [tile57::compose open $c]; set off {display_base 0 display_standard 0 display_other 0}; proc there {o class args} { expr {$class in [lmap r [$o query -at {-76.46 38.95} -zoom 15 {*}$args] { dict get $r class }]} }");
        try f.expect("1 1 0", try std.fmt.allocPrint(a, "list [there $c {0s}] [there $c {0s} -mariner {{}}] [there $c {0s} -mariner $off]", .{class}));
        try f.expect("1 0", try std.fmt.allocPrint(a, "list [there $m {0s}] [there $m {0s} -mariner $off]", .{class}));
        try f.expect("TILE57 SETTING", "lindex [code $c query -at {-76.46 38.95} -mariner {no_such 1}] 0");
        _ = try evalOk(&f.it, "$m close");
        _ = try evalOk(&f.it, "$c close");
    }
}

test "chart open names the update that is missing" {
    var f: Fixture = undefined;
    try f.init(.{ .io = testing.io, .gpa = testing.allocator });
    defer f.deinit();
    const a = f.arena.allocator();
    try f.put("TS5TEST1.000", try tc.s57Base(a, .{}, true));
    try f.put("TS5TEST1.001", try tc.s57Update(a, .{ .update = 1 }, .adds));
    try f.put("TS5TEST1.003", try tc.s57Update(a, .{ .update = 3 }, .adds));
    try f.expect("0 1", "set c [tile57::chart open $dir/TS5TEST1.000]; list [dict get [$c info] complete] [dict get [$c info] update]");
    try f.expect("TS5TEST1.002 missing TS5TEST1.003 gap", "concat {*}[lmap u [dict get [$c report] unused] { list [dict get $u file] [dict get $u reason] }]");
    try f.expect("0 TS5TEST1.002", "set r [tile57::enc report $dir/TS5TEST1.000]; set u [dict get [lindex [dict get $r charts] 0] source unused]; list [dict get $r complete] [dict get [lindex $u 0] file]");
    // The features say it too, also when no feature has the class.
    try f.expect("0 0", "set r [tile57::enc features $dir/TS5TEST1.000 WRECKS]; list [llength [dict get $r features]] [dict get $r report complete]");
    // Bytes have no folder.
    const hex = try std.fmt.allocPrint(a, "set b [binary decode hex {x}]", .{try tc.s57Base(a, .{}, true)});
    _ = try evalOk(&f.it, hex);
    try f.expect("0 0", "set c [tile57::chart open -bytes $b]; list [dict get [$c report] looked] [dict get [$c report] complete]");
    try f.expect("0", "dict get [lindex [dict get [tile57::enc report -bytes $b] charts] 0] source looked");
}

test "a chart with no features is an error with its reason" {
    var f: Fixture = undefined;
    try f.init(.{ .io = testing.io, .gpa = testing.allocator });
    defer f.deinit();
    try f.put("TS5EMPTY.000", try tc.s57Empty(f.arena.allocator(), .{}));
    for ([_][]const u8{ "tile57::chart open", "tile57::enc charts", "tile57::enc report", "tile57::bake chart" }) |cmd| {
        try f.expect("1", try std.fmt.allocPrint(f.arena.allocator(), "string match \"*the chart has no feature records\" [lindex [code {s} $dir/TS5EMPTY.000] 1]", .{cmd}));
    }
    try f.expect("TILE57 PARSE", "lindex [code tile57::chart open $dir/TS5EMPTY.000] 0");
}

/// Allows each file but an update .001.
fn noFirst(_: ?*anyopaque, path: []const u8) bool {
    return !std.mem.endsWith(u8, path, ".001");
}

test "an update that the program does not allow is not in the chart" {
    var f: Fixture = undefined;
    try f.init(.{ .io = testing.io, .gpa = testing.allocator, .read = noFirst });
    defer f.deinit();
    const a = f.arena.allocator();
    try f.put("TS5TEST1.000", try tc.s57Base(a, .{}, true));
    try f.put("TS5TEST1.001", try tc.s57Update(a, .{ .update = 1 }, .adds));
    try f.expect("0", "set c [tile57::chart open $dir/TS5TEST1.000]; llength [$c features OBSTRN]");
    try f.expect("TS5TEST1.001 unreadable", "set u [lindex [dict get [$c report] unused] 0]; list [dict get $u file] [dict get $u reason]");
}

test "a file that is not there is an error with its reason" {
    var f: Fixture = undefined;
    try f.init(.{ .io = testing.io, .gpa = testing.allocator });
    defer f.deinit();
    for ([_][]const u8{ "tile57::chart open", "tile57::bake chart", "tile57::enc charts" }) |cmd|
        try f.expect("{TILE57 OPEN} {cannot open \"no/such.000\": file not found}", try std.fmt.allocPrint(f.arena.allocator(), "code {s} no/such.000", .{cmd}));
}
