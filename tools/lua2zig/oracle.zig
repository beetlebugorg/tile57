//! A test host for the published tile57 v0.4.0 library. The library runs
//! the reference rules itself. No rule source or bytecode is needed here.
const std = @import("std");
pub const Attribute = struct { name: []const u8, value: []const u8 };
pub const Feature = struct {
    code: []const u8 = "DepthArea",
    primitive: []const u8 = "Surface",
    attributes: []const Attribute,
};
pub const Output = struct {
    bytes: [384]u8 = undefined,
    len: usize = 0,

    pub fn emit(self: *Output, instructions: []const u8) void {
        if (self.len != 0 or instructions.len == 0 or instructions.len > self.bytes.len) @panic("unexpected number or size of instructions");
        @memcpy(self.bytes[0..instructions.len], instructions);
        self.len = instructions.len;
    }
    pub fn stream(self: *const Output) []const u8 {
        return self.bytes[0..self.len];
    }
};

// The context layout of the reference release, through preferred_language.
pub const Context = extern struct {
    plain_boundaries: c_int = 0,
    simplified_symbols: c_int = 0,
    radar_overlay: c_int = 0,
    four_shades: c_int = 1,
    full_light_lines: c_int = 0,
    ignore_scale_minimum: c_int = 0,
    shallow_water_dangers: c_int = 1,
    safety_contour: f64 = 10,
    safety_depth: f64 = 10,
    shallow_contour: f64 = 2,
    deep_contour: f64 = 30,
    safety_height: f64 = 0,
    preferred_language: [*:0]const u8 = "eng",
};

extern fn tg_portray_run([*]const u8, usize, *const Context) c_int;
extern fn tg_set_quiet(c_int) void;

// Like the real host, keep feature IDs stable for a complete synchronous pass.
var features: []const Feature = &.{};
var outputs: []Output = &.{};

pub fn run(rows: []const Feature, ctx: *const Context, out: []Output) !void {
    features = rows;
    outputs = out;
    defer {
        features = &.{};
        outputs = &.{};
    }
    tg_set_quiet(1);
    if (tg_portray_run("", 0, ctx) != 0) return error.ReferenceFailed;
}
export fn __wrap_tgp_count() usize {
    return features.len;
}
export fn __wrap_tgp_code(i: usize, len: *usize) [*]const u8 {
    const s = features[i].code;
    len.* = s.len;
    return s.ptr;
}
export fn __wrap_tgp_primitive(i: usize, len: *usize) [*]const u8 {
    const s = features[i].primitive;
    len.* = s.len;
    return s.ptr;
}
export fn __wrap_tgp_simple(i: usize, _: [*]const u8, path_len: usize, name: [*]const u8, n: usize, len: *usize) ?[*]const u8 {
    if (path_len != 0) return null;
    for (features[i].attributes) |attr| if (std.mem.eql(u8, attr.name, name[0..n])) {
        len.* = attr.value.len;
        return attr.value.ptr;
    };
    return null;
}
export fn __wrap_tgp_emit(i: usize, text: [*]const u8, n: usize) void {
    outputs[i].emit(text[0..n]);
}
export fn __wrap_tgp_complex_count(_: usize, _: [*]const u8, _: usize, _: [*]const u8, _: usize) usize {
    return 0;
}
export fn __wrap_tgp_points_count(_: usize) usize {
    return 0;
}
export fn __wrap_tgp_point(_: usize, _: usize, _: *f64, _: *f64, _: *f64) void {
    @panic("no points on these features");
}
export fn __wrap_tgp_colocated(_: usize, _: [*]usize, _: usize) usize {
    return 0;
}
export fn __wrap_tgp_assoc_features(_: usize, _: [*]const u8, _: usize, _: [*]const u8, _: usize, _: [*]usize, _: usize) usize {
    return 0;
}
