//! s101 — the S-101 portrayal model: the distilled S-101 catalogue plus the
//! S-57 -> S-101 adaptation and instruction layers. Pure Zig (no libc/Lua); the
//! Lua portrayal *runner* lives in the separate `portray` module. The embedded
//! catalogue / S-57-code JSON is attached in build.zig via addCatalogueJson.
//!
//!   * catalogue    — the distilled S-101 feature/attribute catalogue
//!   * adapter      — S-57 cell features -> S-101 feature/attribute records
//!   * schema       — the attributes of an S-57 class, with types and values
//!   * instructions — the portrayal instruction stream (points, lines, text)
//!   * dataset      — native S-101 (S-100 Part 10a) dataset reader (.000 files)
//!   * native       — native S-101 dataset -> s57.Cell shell + adapter.Adapted
//!   * source       — the open of a .000 chart in either format, with its updates
//!   * testchart    — small made-up charts with updates, for the tests

/// A table of the process that the first caller fills.
pub const Once = @import("once.zig").Once;

pub const catalogue = @import("catalogue.zig");
pub const adapter = @import("adapter.zig");
pub const in_dispute = @import("in_dispute.zig");
pub const schema = @import("schema.zig");
pub const instructions = @import("instructions.zig");
pub const dataset = @import("dataset.zig");
pub const native = @import("native.zig");
pub const source = @import("source.zig");
pub const testchart = @import("testchart.zig");

test {
    _ = @import("once.zig");
    _ = catalogue;
    _ = adapter;
    _ = in_dispute;
    _ = schema;
    _ = instructions;
    _ = dataset;
    _ = native;
    _ = source;
    _ = @import("source_test.zig");
    _ = @import("s65_test.zig");
}
