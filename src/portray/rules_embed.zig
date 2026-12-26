//! Embedded S-101 portrayal rules. The framework + feature-class Lua files under
//! engine/vendor/S-101_Portrayal-Catalogue/PortrayalCatalog/Rules are @embedFile'd
//! into a generated `rules_registry` module at build time (see embedDir in
//! build.zig). This exposes them to the embedded Lua via a C-ABI accessor so the
//! `require` searcher in lua_shim.c can load rule modules straight from memory —
//! the tile57 binary portrays S-57 cells with no on-disk catalogue.
//!
//! The rules are the files of the IHO release with no change. A fault in a rule goes
//! to the IHO, and tile57 takes the fix with the next release of the catalogue.

const std = @import("std");
const registry = @import("rules_registry");

/// Look up an embedded Lua module by its `require` name (the file stem, e.g.
/// "DepthArea" or "S100Scripting"). On a hit, sets out_len and returns the source bytes (static,
/// process-lifetime); returns null if no such module is embedded (the Lua searcher
/// then defers to the next searcher / reports "not found").
///
/// A linear scan over comptime-constant tables — no global state — so it's safe to
/// call concurrently from the parallel baker's worker threads, and each distinct
/// module is only resolved once per Lua state (require caches it).
fn tg_embedded_lua(name_ptr: [*]const u8, name_len: usize, out_len: *usize) callconv(.c) ?[*]const u8 {
    const name = name_ptr[0..name_len];
    for (registry.entries) |e| {
        if (std.mem.eql(u8, e.name, name)) {
            out_len.* = e.bytes.len;
            return e.bytes.ptr;
        }
    }
    return null;
}

/// Count of embedded rule modules (diagnostics / sanity checks).
fn tg_embedded_lua_count() callconv(.c) usize {
    return registry.entries.len;
}

// The C of the embedded Lua (lua_shim.c) calls these. They are hidden, so a
// shared library exports only the API of include/tile57.h (tile57#94).
comptime {
    for ([_][]const u8{
        "tg_embedded_lua",
        "tg_embedded_lua_count",
    }) |name| @export(&@field(@This(), name), .{ .name = name, .visibility = .hidden });
}
