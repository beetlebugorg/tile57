//! The tests of `tile57::portray`, `$c portray INDEX`, and `tile57::stats`.
//! Each changed input has a control: the same input gives the same result.

const std = @import("std");
const ztcl = @import("ztcl");
const tile57 = @import("tile57");
const binding = @import("binding.zig");

const Interp = ztcl.interp.Interp;
const testing = std.testing;
const evalOk = binding.evalOk;

const SAMPLE = "bindings/go/testdata/US5MD1MC.000";

/// The procs of the tests: `light ATTRS` is a chart of a depth area d1 and a
/// light l1 with the attributes ATTRS.
const prelude =
    \\proc light {attrs {class LIGHTS} {scale 12000}} {
    \\    set kv {}
    \\    foreach {k v} $attrs { lappend kv "\"$k\":\"$v\"" }
    \\    return "{\"description\":1,\"name\":\"TS5LIGHT\",\"scale\":$scale,\"features\":\[{\"id\":\"d1\",\"class\":\"DEPARE\",\"prim\":\"area\",\"geometry\":\[\[\[-76.6,38.8],\[-76.4,38.8],\[-76.4,39.0],\[-76.6,39.0],\[-76.6,38.8]]],\"attrs\":{\"DRVAL1\":\"3\",\"DRVAL2\":\"5\"}},{\"id\":\"l1\",\"class\":\"$class\",\"prim\":\"point\",\"geometry\":\[\[-76.49,38.905]],\"attrs\":{[join $kv ,]}}]}"
    \\}
    \\proc feat {spec args} { lindex [dict get [tile57::portray feature -spec $spec {*}$args] features] 1 }
    \\proc code {args} { catch {uplevel #0 $args} m o; list [dict get $o -errorcode] $m }
    \\proc kinds {trace} { set k {}; foreach e $trace { dict set k [dict get $e event] 1 }; lsort [dict keys $k] }
    \\set base {COLOUR 3 LITCHR 2 SIGPER 4 SECTR1 45 SECTR2 135 VALNMR 9}
    \\set red [light $base]
    \\set green [light [dict replace $base COLOUR 4]]
    \\set wide [light [dict replace $base SECTR1 90 SECTR2 270]]
;

fn start(it: *Interp) !void {
    tile57.portray.setQuiet(true);
    try it.init(testing.allocator);
    errdefer it.deinit();
    try binding.register(it, .{ .io = testing.io, .gpa = testing.allocator });
    errdefer binding.unregister(it);
    _ = try evalOk(it, prelude);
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

test "portray feature: a changed colour or sector of a light changes its instructions" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    try expect(&it, "features timings", "dict keys [tile57::portray feature -spec $red]");
    try expect(&it, "d1 l1", "lmap f [dict get [tile57::portray feature -spec $red] features] { dict get $f id }");
    try expect(&it, "id class prim s101 instructions raw items trace", "dict keys [feat $red]");
    try expect(&it, "LIGHTS point LightSectored", "set f [feat $red]; list [dict get $f class] [dict get $f prim] [dict get $f s101 class]");
    // The control, then each change.
    try expect(&it, "1", "expr {[dict get [feat $red] raw] eq [dict get [feat $red] raw]}");
    try expect(&it, "1", "expr {[dict get [feat $red] instructions] ne [dict get [feat $green] instructions]}");
    try expect(&it, "1", "expr {[dict get [feat $red] instructions] ne [dict get [feat $wide] instructions]}");
    // The sector arc has the colour token of the light.
    try expect(&it, "1 0", "set r [dict get [feat $red] raw]; list [string match *LITRD* $r] [string match *LITGN* $r]");
    try expect(&it, "0 1", "set r [dict get [feat $green] raw]; list [string match *LITRD* $r] [string match *LITGN* $r]");
    // The pairs are the raw text, and an item names its instruction.
    try expect(&it, "1",
        \\set f [feat $red]; set s {}
        \\foreach i [dict get $f instructions] { append s [lindex $i 0] : [lindex $i 1] \; }
        \\expr {[string map {: {} \; {}} $s] eq [string map {: {} \; {}} [dict get $f raw]]}
    );
    try expect(&it, "1",
        \\set ok [expr {[llength [dict get $f items]] > 0}]
        \\foreach i [dict get $f items] {
        \\    if {![string match "*Instruction" [lindex [dict get $f instructions] [dict get $i instruction] 0]]} { set ok 0 }
        \\}
        \\set ok
    );
    // The feature d1 is a fill.
    try expect(&it, "fill DEPMS", "set d [lindex [dict get [lindex [dict get [tile57::portray feature -spec $red] features] 0] items] 0]; list [dict get $d kind] [dict get $d color]");
    try expect(&it, "fill DEPMD", "set d [lindex [dict get [lindex [dict get [tile57::portray feature -spec $red -mariner {safety_contour 2.5}] features] 0] items] 0]; list [dict get $d kind] [dict get $d color]");
}

test "portray feature: the S-101 attribute tree" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    _ = try evalOk(&it,
        \\set buoy [light {BOYSHP 2 COLOUR 3,4,3 CATLAM 3 OBJNAM {R 2}} BOYLAT]
        \\proc at {tree code} { foreach a $tree { if {[dict get $a code] eq $code} { return $a } }; error "no $code" }
        \\set tree [dict get [feat $buoy] s101 attrs]
    );
    try expect(&it, "code colour complex 0 values {3 4 3}", "at $tree colour");
    try expect(&it, "code complex instances", "dict keys [at $tree featureName]");
    try expect(&it, "{R 2}", "dict get [at [lindex [dict get [at $tree featureName] instances] 0] name] values");
}

test "portray feature: the trace, and the same instructions without it" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    try expect(&it, "0", "llength [dict get [feat $red] trace]");
    try expect(&it, "0", "llength [dict get [feat $red -trace 0] trace]");
    try expect(&it, "1", "expr {[dict get [feat $red] raw] eq [dict get [feat $red -trace 1] raw]}");
    try expect(&it, "event rule name LightSectored", "lrange [lindex [dict get [feat $red -trace 1] trace] 0] 0 3");
    try expect(&it, "1", "set k [kinds [dict get [feat $red -trace 1] trace]]; expr {{attr} in $k && {call} in $k && {emit} in $k && {err} ni $k}");
    try expect(&it, "event path code found value", "foreach e [dict get [feat $red -trace 1] trace] { if {[dict get $e event] eq {attr}} { break } }; dict keys $e");
    try expect(&it, "1", "set t [dict get [feat $red -trace 1] trace]; set n 0; foreach e $t { if {[dict get $e event] eq {emit} && [dict get $e text] eq [dict get [feat $red] raw]} { incr n } }; set n");
}

test "portray png: the light over a ground, and a changed colour or sector changes the picture" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    _ = try evalOk(&it, "proc pic {spec args} { tile57::portray png -spec $spec -size {120 90} -zoom 13 -ground DEPMS -draw l1 {*}$args }");
    try expect(&it, "89504e47", "binary encode hex [string range [pic $red] 0 3]");
    // The width and the height of the IHDR.
    try expect(&it, "120 90", "binary scan [string range [pic $red] 16 23] II w h; list $w $h");
    try expect(&it, "240 180", "binary scan [string range [pic $red -ratio 2] 16 23] II w h; list $w $h");
    try expect(&it, "1", "expr {[pic $red] eq [pic $red]}");
    try expect(&it, "1 1 1 1", "list [expr {[pic $red] ne [pic $green]}] [expr {[pic $red] ne [pic $wide]}] [expr {[pic $red] ne [pic $red -ground LANDA]}] [expr {[pic $red] ne [pic $red -palette night]}]");
    // With all features the depth area draws over the ground.
    try expect(&it, "1", "expr {[pic $red -ground LANDA] ne [tile57::portray png -spec $red -size {120 90} -zoom 13 -ground LANDA -at {-76.49 38.905}]}");
    // The scheme of the settings is the palette when no -palette is given.
    try expect(&it, "1", "expr {[pic $red -palette night] eq [pic $red -mariner {display_other 1 ignore_scamin 1 scheme night}]}");
}

test "portray: bad input names the field" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    const cases = [_][2][]const u8{
        .{ "tile57::portray feature -spec [light {NOSUCH 1}]", "{TILE57 BADARG} {feature l1: unknown attribute \"NOSUCH\"}" },
        .{ "tile57::portray png -spec [light {NOSUCH 1}]", "{TILE57 BADARG} {feature l1: unknown attribute \"NOSUCH\"}" },
        .{ "tile57::portray feature -spec [light {COLOUR 3} LIGHTZ]", "{TILE57 BADARG} {feature l1: unknown object class \"LIGHTZ\"}" },
        .{ "tile57::portray feature -spec [light {COLOUR 3} LIGHTS 0]", "{TILE57 BADARG} {description: the scale is not a positive integer}" },
        .{ "tile57::portray feature -spec $red -trace 2", "{TILE57 BADARG} {bad -trace \"2\": must be 0 or 1}" },
        .{ "tile57::portray feature -spec $red -mariner {nope 1}", "{TILE57 SETTING} {unknown setting \"nope\"}" },
        .{ "tile57::portray feature -spec $red -mariner {safety_contour deep}", "{TILE57 SETTING} {bad value \"deep\" for the setting \"safety_contour\"}" },
        .{ "tile57::portray png -spec $red -ground NOPE", "{TILE57 BADARG} {ground: unknown colour token \"NOPE\"}" },
        .{ "tile57::portray png -spec $red -size {0 90}", "{TILE57 BADARG} {bad -size \"0 90\": must be 1 to 4096 px on each side}" },
        .{ "tile57::portray png -spec $red -size 90", "{TILE57 BADARG} {bad -size \"90\": must be {width height}}" },
        .{ "tile57::portray png -spec $red -zoom x", "{TILE57 BADARG} {bad -zoom \"x\": must be a number}" },
        .{ "tile57::portray png -spec $red -palette dawn", "{TILE57 BADARG} {bad -palette \"dawn\": must be day, dusk, or night}" },
        .{ "tile57::portray png -spec $red -draw {l1 t7}", "{TILE57 BADARG} {bad -draw: no feature \"t7\"}" },
    };
    for (cases) |c| {
        var buf: [256]u8 = undefined;
        const got = try evalOk(&it, try std.fmt.bufPrint(&buf, "code {s}", .{c[0]}));
        const want = try evalOk(&it, try std.fmt.bufPrint(&buf, "list {s}", .{c[1]}));
        try testing.expectEqualStrings(want, got);
    }
    try expect(&it, "portray feature needs -spec", "catch {tile57::portray feature} m; set m");
}

test "a chart portrays one of its features, as the dict and as the pairs" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    _ = try evalOk(&it, "set c [tile57::chart open " ++ SAMPLE ++ "]; set i [lindex [$c features LIGHTS] 0]; set r [$c portray $i]; set f [lindex [dict get $r features] 0]");
    try expect(&it, "1", "llength [dict get $r features]");
    try expect(&it, "1", "expr {[dict get $f id] == $i}");
    try expect(&it, "LIGHTS point", "list [dict get $f class] [dict get $f prim]");
    // The three calls give the same instructions.
    try expect(&it, "1", "expr {[llength [dict get $f instructions]] > 0 && [dict get $f instructions] eq [$c portray -feature $i]}");
    try expect(&it, "1", "set t [lindex [dict get [$c portray $i -trace 1] features] 0]; expr {[dict get $t raw] eq [dict get $f raw]}");
    try expect(&it, "0 rule", "list [llength [dict get $f trace]] [dict get [lindex [dict get $t trace] 0] event]");
    // The settings of the chart apply, and -mariner replaces them.
    _ = try evalOk(&it, "set d [lindex [$c features DEPARE] 0]; proc raw {args} { global c d; dict get [lindex [dict get [$c portray $d {*}$args] features] 0] raw }; set old [raw]; $c settings {four_shades 0}");
    try expect(&it, "1", "expr {[raw] eq [raw -mariner {four_shade_water 0 safety_contour 30 safety_depth 30}]}");
    try expect(&it, "{TILE57 BADARG} {no feature 999999}", "code $c portray 999999");
    try expect(&it, "TILE57 BADARG", "set a [tile57::chart open -bytes [tile57::bake chart " ++ SAMPLE ++ "]]; lindex [code $a portray 0] 0");
    _ = try evalOk(&it, "$a close; $c close");
}

test "stats: the last calls with the time and the size" {
    var it: Interp = undefined;
    try start(&it);
    defer stop(&it);
    try expect(&it, "0", "tile57::stats -reset; llength [tile57::stats]");
    _ = try evalOk(&it, "tile57::version; set p [tile57::portray png -spec $red]; catch {tile57::portray png -spec {}}; tile57::portray feature -spec $red");
    try expect(&it, "version {portray png} {portray png} {portray feature}", "set s [tile57::stats]; lmap c $s { dict get $c cmd }");
    try expect(&it, "1 1 0 1", "lmap c $s { dict get $c ok }");
    try expect(&it, "1", "expr {[dict get [lindex $s 1] bytes] == [string length $p] && [dict get [lindex $s 3] bytes] == 0}");
    try expect(&it, "1", "expr {[dict get [lindex $s 1] ms] > 0}");
    // The ring keeps the last 200 calls.
    try expect(&it, "200 {mariner defaults} version", "tile57::mariner defaults; tile57::mariner defaults; for {set i 0} {$i < 199} {incr i} { tile57::version }; set s [tile57::stats -reset]; list [llength $s] [dict get [lindex $s 0] cmd] [dict get [lindex $s end] cmd]");
    try expect(&it, "0", "llength [tile57::stats]");
}
