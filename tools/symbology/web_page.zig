//! Writes the page of the web build: index.html of web/ with the sizes of
//! the large files in the attribute data-bytes of the html element.
//!
//!     web-page INDEX OUT NAME=FILE...
//!
//! The page shows the part of the download that is there. A server can send
//! a file compressed, and the Content-Length is then the size of the
//! compressed bytes, but the page counts the bytes after the browser
//! unpacks them. So the page needs the size of the file itself.

const std = @import("std");

const marker = "data-bytes=\"\"";

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 4) return error.Usage;
    const cwd = std.Io.Dir.cwd();
    const page = try cwd.readFileAlloc(io, args[1], a, .limited(1 << 20));
    var list: std.ArrayList(u8) = .empty;
    for (args[3..]) |arg| {
        const eq = std.mem.indexOfScalar(u8, arg, '=') orelse return error.Usage;
        const size = (try cwd.statFile(io, arg[eq + 1 ..], .{})).size;
        try list.print(a, "{s}{s}={d}", .{ if (list.items.len > 0) " " else "", arg[0..eq], size });
    }
    const at = std.mem.indexOf(u8, page, marker) orelse return error.NoMarker;
    const out = try std.mem.concat(a, u8, &.{ page[0..at], "data-bytes=\"", list.items, "\"", page[at + marker.len ..] });
    try cwd.writeFile(io, .{ .sub_path = args[2], .data = out });
}
