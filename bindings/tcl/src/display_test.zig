//! The tests of `$c display` and of the setting preferred_language, on a
//! chart that the test writes.

const std = @import("std");
const ztcl = @import("ztcl");
const tile57 = @import("tile57");
const binding = @import("binding.zig");

const Interp = ztcl.interp.Interp;
const testing = std.testing;
const evalOk = binding.evalOk;

/// The features by index: 0 a depth area, 1 three soundings, 2 a sea area
/// name and 3 a buoy at one position, 4 a buoy with a SCAMIN of 1:10,000,
/// 5 a buoy and 6 its topmark, 7 a point, 8 a line, and 9 an area of a class
/// that S-101 does not know, and 10 a meta object with no S-101 class.
/// 11 a point, 12 a line, and 13 an area of the class NEWOBJ with its own symbol
/// instruction, and 14 a NEWOBJ point with none.
fn start(it: *Interp) !void {
    const a = testing.allocator;
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "SHOW01.000", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    const ring = [_]tile57.enc.Point{
        .{ .lon = 10.00, .lat = 50.00 }, .{ .lon = 10.05, .lat = 50.00 }, .{ .lon = 10.05, .lat = 50.02 },
        .{ .lon = 10.00, .lat = 50.02 }, .{ .lon = 10.00, .lat = 50.00 },
    };
    const name = try b.attributeCode("OBJNAM");
    _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{
        .{ .code = try b.attributeCode("DRVAL1"), .value = "40" },
        .{ .code = try b.attributeCode("DRVAL2"), .value = "50" },
    });
    _ = try b.soundings(&.{ .{ 10.005, 50.01, 4.7 }, .{ 10.010, 50.01, 31.7 }, .{ 10.015, 50.01, -1.3 } }, &.{});
    _ = try b.point(try b.objectCode("SEAARE"), .{ .lon = 10.02, .lat = 50.01 }, &.{.{ .code = name, .value = "Fort, Reach: 4" }});
    const boyspp = try b.objectCode("BOYSPP");
    const shape = tile57.enc.Attr{ .code = try b.attributeCode("BOYSHP"), .value = "4" };
    _ = try b.point(boyspp, .{ .lon = 10.02, .lat = 50.01 }, &.{ shape, .{ .code = name, .value = "Six" }, .{ .code = try b.attributeCode("NOBJNM"), .value = "Kuusi" } });
    _ = try b.point(boyspp, .{ .lon = 10.03, .lat = 50.01 }, &.{ shape, .{ .code = try b.attributeCode("SCAMIN"), .value = "10000" } });
    _ = try b.point(boyspp, .{ .lon = 10.04, .lat = 50.01 }, &.{shape});
    _ = try b.point(try b.objectCode("TOPMAR"), .{ .lon = 10.04, .lat = 50.01 }, &.{.{ .code = try b.attributeCode("TOPSHP"), .value = "7" }});
    const SQUARE: u16 = 131;
    _ = try b.point(SQUARE, .{ .lon = 10.006, .lat = 50.016 }, &.{});
    _ = try b.line(SQUARE, &.{ .{ .lon = 10.010, .lat = 50.016 }, .{ .lon = 10.014, .lat = 50.016 } }, &.{});
    const square = [_]tile57.enc.Point{
        .{ .lon = 10.018, .lat = 50.014 }, .{ .lon = 10.024, .lat = 50.014 }, .{ .lon = 10.024, .lat = 50.018 },
        .{ .lon = 10.018, .lat = 50.018 }, .{ .lon = 10.018, .lat = 50.014 },
    };
    _ = try b.area(SQUARE, &.{&square}, &.{});
    _ = try b.point(try b.objectCode("M_HOPA"), .{ .lon = 10.030, .lat = 50.016 }, &.{});
    const newobj = try b.objectCode("NEWOBJ");
    const symins = try b.attributeCode("SYMINS");
    _ = try b.point(newobj, .{ .lon = 10.006, .lat = 50.004 }, &.{.{ .code = symins, .value = "SY(BOYCAN10);TX('Look',1,2,2,'15110',1,0,CHBLK,26)" }});
    _ = try b.line(newobj, &.{ .{ .lon = 10.010, .lat = 50.004 }, .{ .lon = 10.014, .lat = 50.004 } }, &.{.{ .code = symins, .value = "LC(CHCRID01)" }});
    const field = [_]tile57.enc.Point{
        .{ .lon = 10.018, .lat = 50.002 }, .{ .lon = 10.024, .lat = 50.002 }, .{ .lon = 10.024, .lat = 50.006 },
        .{ .lon = 10.018, .lat = 50.006 }, .{ .lon = 10.018, .lat = 50.002 },
    };
    _ = try b.area(newobj, &.{&field}, &.{.{ .code = symins, .value = "AC(DEPVS);AP(MARSHES1);LS(DASH,2,CHMGD)" }});
    _ = try b.point(newobj, .{ .lon = 10.030, .lat = 50.004 }, &.{});
    const zone = [_]tile57.enc.Point{
        .{ .lon = 10.040, .lat = 50.002 }, .{ .lon = 10.046, .lat = 50.002 }, .{ .lon = 10.046, .lat = 50.006 },
        .{ .lon = 10.040, .lat = 50.006 }, .{ .lon = 10.040, .lat = 50.002 },
    };
    _ = try b.area(try b.objectCode("PRCARE"), &.{&zone}, &.{});
    const bytes = try b.write(a, null);
    defer a.free(bytes);
    const open = try std.fmt.allocPrint(a, "set c [tile57::chart open -bytes [binary decode hex {x}]]", .{bytes});
    defer a.free(open);

    try it.init(a);
    errdefer it.deinit();
    try binding.register(it, .{ .io = testing.io, .gpa = a });
    errdefer binding.unregister(it);
    _ = try evalOk(it, open);
    _ = try evalOk(it, "proc ids {class args} { set o {}; foreach i [$::c display {*}$args] { if {[dict get $i class] eq $class} { lappend o [dict get $i id] } }; set o }");
}

fn stop(it: *Interp) void {
    binding.unregister(it);
    it.deinit();
}

fn expect(it: *Interp, want: []const u8, script: []const u8) !void {
    testing.expectEqualStrings(want, try evalOk(it, script)) catch |e| {
        std.debug.print("script: {s}\n", .{script});
        return e;
    };
}

test "display: a sounding gives the digits that the view draws, at the point only" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    try expect(&it, "SOUNDS14 SOUNDS57", "ids SOUNDG 10.005 50.01 15");
    try expect(&it, "SOUNDG13 SOUNDG01", "ids SOUNDG 10.010 50.01 15");
    try expect(&it, "SOUNDSA1 SOUNDS11 SOUNDS53", "ids SOUNDG 10.015 50.01 15");
    try expect(&it, "", "ids SOUNDG 10.0125 50.01 15");
    // The safety depth of the settings selects the bold digits.
    try expect(&it, "SOUNDG14 SOUNDG57", "$c settings {safety_depth 4}; ids SOUNDG 10.005 50.01 15");
    try expect(&it, "symbol 18 UnderRadar", "set i [lindex [$c display 10.005 50.01 15] end]; list [dict get $i kind] [dict get $i priority] [dict get $i plane]");
    // The group of the soundings, by which a mariner turns them off.
    try expect(&it, "33010", "dict get [lindex [$c display 10.005 50.01 15] end] viewing_group");
    try expect(&it, "33010", "dict get [lindex [$c display 10.005 50.01 15] end] viewing_groups");
    // A depth number is over the radar picture only when there is one, as in
    // the rule Sounding.lua.
    try expect(&it, "OverRadar", "$c settings {radar_overlay 1}; dict get [lindex [$c display 10.005 50.01 15] end] plane");
}

test "display: a topmark is in the group of its buoy and in the group of topmarks" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    _ = try evalOk(&it, "foreach i [$c display 10.04 50.01 15] { set g([string range [dict get $i id] 0 2]) [list [dict get $i viewing_group] [dict get $i viewing_groups]] }");
    try expect(&it, "27010 27010", "set g(BOY)");
    try expect(&it, "27010 27010,27050", "set g(TOP)");
}

test "display: an object of an unknown class has the mark that the view draws" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    // The kinds, the names, the groups, and the priorities at a point.
    _ = try evalOk(&it, "proc marks {lon lat} { set o {}; foreach i [$::c display $lon $lat 15] { if {[dict get $i class] eq {SQUARE}} { lappend o [list [dict get $i kind] [dict get $i id] [dict get $i viewing_group] [dict get $i priority]] } }; set o }");
    try expect(&it, "{symbol QUESMRK1 21010 15}", "marks 10.006 50.016");
    try expect(&it, "{line QUESMRK1 21010 15}", "marks 10.012 50.016");
    // The middle of an area has the mark, and its edge has the line.
    try expect(&it, "1", "expr {{symbol QUESMRK1 21010 15} in [marks 10.021 50.016]}");
    try expect(&it, "1", "expr {{line QUESMRK1 21010 15} in [marks 10.021 50.014]}");
    // With plain boundaries, the edge is a simple line.
    try expect(&it, "1", "$c settings {plain_boundaries 1}; expr {{line simple 21010 15} in [marks 10.021 50.014]}");
    // A place beside them has none, and a meta object has none.
    try expect(&it, "", "marks 10.008 50.016");
    try expect(&it, "", "ids M_HOPA 10.030 50.016 15");
}

test "display: a new object has the drawing of its own symbol instruction" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    _ = try evalOk(&it, "proc new {lon lat args} { set o {}; foreach i [$::c display $lon $lat 15] { if {[dict get $i class] eq {NEWOBJ}} { lappend o [lmap k $args { dict get $i $k }] } }; set o }");
    // The symbol and the text, and not the mark of the S-101 rule.
    try expect(&it, "{symbol BOYCAN10 {} 21020 18} {text Look CHBLK 26,21020 18}", "new 10.006 50.004 kind id color viewing_groups priority");
    try expect(&it, "{line CHCRID01 {} 21020 18}", "new 10.012 50.004 kind id color viewing_groups priority");
    // A fill has the priority of the fills, so it covers no mark of the chart.
    try expect(&it, "{fill {} DEPVS 21020 3} {pattern MARSHES1 {} 21020 18} {line simple CHMGD 21020 18}", "new 10.021 50.004 kind id color viewing_groups priority");
    // With no instruction of its own, it has the mark of an unknown object, and it is
    // no virtual AIS aid.
    try expect(&it, "QUESMRK1", "new 10.030 50.004 id");
}

test "display: a label has the text of the view, and text is last" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    try expect(&it, "{Fort, Reach: 4}", "ids SEAARE 10.02 50.01 15");
    try expect(&it, "fill 1 text",
        \\set k [lmap i [$c display 10.02 50.01 15] { dict get $i kind }]
        \\list [lindex $k 0] [expr {[lsearch $k symbol] < [lsearch $k text]}] [lindex $k end]
    );
    // The view draws the name of a buoy with no tag before it.
    try expect(&it, "1", "expr {{Six} in [ids BOYSPP 10.02 50.01 15]}");
    // With the official form, it has the tag of the rule.
    try expect(&it, "1", "expr {{by Six} in [lmap i [$c display 10.02 50.01 15 0 1] {dict get $i id}]}");
}

test "display: a feature past its SCAMIN needs ignore_scale_minimum" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    try expect(&it, "1 0", "list [llength [ids BOYSPP 10.03 50.01 16]] [llength [ids BOYSPP 10.03 50.01 14]]");
    // The zoom of a map with tiles of 512 px: 1:10,000 at this latitude is 14.21.
    try expect(&it, "1 0", "list [llength [ids BOYSPP 10.03 50.01 14.22 1]] [llength [ids BOYSPP 10.03 50.01 14.2 1]]");
    try expect(&it, "1", "$c settings {ignore_scale_minimum 1}; llength [ids BOYSPP 10.03 50.01 14]");
}

test "display: an area whose sign lies outside of it has no sign" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    // The sign is 15.3 mm from the middle of the area, and the nearest edge is at
    // 215 m: 58 px fit from zoom 14.8. The pattern and the limit stay.
    _ = try evalOk(&it, "proc zone {args} { set o {}; foreach i [$::c display 10.041 50.0025 {*}$args] { if {[dict get $i class] eq {PRCARE}} { lappend o [dict get $i kind] [dict get $i id] } }; set o }");
    try expect(&it, "pattern TSSJCT02 line PRCARE51 symbol PRCARE51", "zone 15");
    try expect(&it, "pattern TSSJCT02 line PRCARE51", "zone 14.4");
    // The zoom of a map is 1 less for the same scale.
    try expect(&it, "pattern TSSJCT02 line PRCARE51 symbol PRCARE51", "zone 14 1");
    try expect(&it, "pattern TSSJCT02 line PRCARE51", "zone 13.4 1");
    try expect(&it, "pattern TSSJCT02 line PRCARE51 symbol PRCARE51", "$c settings {ignore_scale_minimum 1}; zone 13");
}

test "settings: preferred_language is a language code" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    try expect(&it, "eng", "dict get [$c settings] preferred_language");
    try expect(&it, "fra", "dict get [$c settings {preferred_language fra}] preferred_language");
    // S-57 does not say the language of a national name, so each code but eng
    // shows it, in `display` and in the rules for one feature.
    const names = "list [lsearch -all -inline [ids BOYSPP 10.02 50.01 15] *Six] [lsearch -all -inline [ids BOYSPP 10.02 50.01 15] *Kuusi] [lmap l {fra eng} { string match *Kuusi* [dict get [lindex [dict get [$c portray 3 -mariner [list preferred_language $l]] features] 0] raw] }]";
    try expect(&it, "{} Kuusi {1 0}", names);
    try expect(&it, "Six {} {1 0}", "$c settings {preferred_language eng}; " ++ names);
    try expect(&it, "fra", "dict get [$c settings {preferred_language fra}] preferred_language");
    try expect(&it, "fra 1", "list [dict get [$c settings {safety_depth 5}] preferred_language] [llength [lsearch -all -glob [ids BOYSPP 10.02 50.01 15] *Kuusi]]");
    try expect(&it, "TILE57 SETTING", "catch {$c settings {preferred_language French}} - o; dict get $o -errorcode");
}
