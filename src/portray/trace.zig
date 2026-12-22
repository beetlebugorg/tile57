//! The rule trace: what the S-101 rules did for one feature. A traced pass
//! portrays the whole chart and records events only for the listed features.
//!
//! Two points record events. The Zig accessors (portray.zig) record the
//! attribute reads, the spatial queries, and the emitted instruction text. A
//! Lua call hook in lua_shim.c records the rule functions that run. The hook is
//! set only while a traced feature is in dispatch. With no trace, each
//! accessor pays one null test and the hook is never set.

const std = @import("std");

/// One event of a rule trace, in the order the rules gave it. The `rule`
/// event comes first; the other events follow in the order they occur.
pub const TraceEvent = union(enum) {
    /// The entry rule of the feature. `name` is the S-101 class; `source` is
    /// the rule chunk that holds it (for example "LateralBuoy.lua").
    rule: struct { name: []const u8, source: []const u8 },
    /// A Lua function of a rule chunk that the rule called: a conditional
    /// procedure or a helper. `line` is the line of its definition. `name`
    /// is "?" when Lua cannot name the function.
    call: struct { name: []const u8, source: []const u8, line: u32 },
    /// An attribute read: the attribute path (empty for the feature root),
    /// the attribute code, and the value read. A simple attribute gives its
    /// raw value; a complex attribute gives its count. Null: no value.
    attr: struct { path: []const u8, code: []const u8, value: ?[]const u8 },
    /// A spatial query: "colocated" (the features at the same point) or
    /// "assoc" (the features of a StructureEquipment association), and the
    /// number of features found.
    spatial: struct { kind: []const u8, count: u32 },
    /// The instruction text that the rules emitted for the feature.
    emit: struct { text: []const u8 },
    /// A rule error. The rules then fall back to the default symbology.
    err: struct { message: []const u8 },
};

/// The trace of one feature of a chart.
pub const FeatureTrace = struct {
    /// The feature index in the chart.
    feature: u32,
    /// The instruction text of the feature, the same as an untraced
    /// portrayal gives. Null: no rule, or no output.
    instructions: ?[]const u8,
    events: []TraceEvent,
};

/// The record of a traced pass. The accessors and the call hook write to it
/// on the thread of the pass. All memory comes from `arena`.
pub const Sink = struct {
    arena: std.mem.Allocator,
    /// Chart feature index -> slot, for the traced features.
    slot_by_feature: []const ?u32,
    /// Slot -> the slot whose events it shares (a traced duplicate in the
    /// portrayal dedup of a traced representative), or itself.
    events_of: []u32,
    /// Pass index (the index the accessors receive) -> slot. Set by `bind`.
    slot_by_pass: []?u32 = &.{},
    /// The S-101 class of each slot, to find the entry rule.
    codes: [][]const u8,
    events: []std.ArrayList(TraceEvent),
    has_rule: []bool,
    /// The slot and the pass index of the feature in dispatch, if it is traced.
    cur: ?u32 = null,
    cur_index: usize = 0,
    /// True when a record failed for lack of memory.
    failed: bool = false,

    /// A sink for the features `indexes` of a chart of `features_len`
    /// features. An index that repeats gets the slot of its first entry.
    pub fn init(arena: std.mem.Allocator, features_len: usize, indexes: []const u32) !Sink {
        const by_feature = try arena.alloc(?u32, features_len);
        @memset(by_feature, null);
        var n: u32 = 0;
        for (indexes) |fi| {
            if (fi >= features_len or by_feature[fi] != null) continue;
            by_feature[fi] = n;
            n += 1;
        }
        const codes = try arena.alloc([]const u8, n);
        @memset(codes, "");
        const events = try arena.alloc(std.ArrayList(TraceEvent), n);
        @memset(events, .empty);
        const has_rule = try arena.alloc(bool, n);
        @memset(has_rule, false);
        const events_of = try arena.alloc(u32, n);
        for (events_of, 0..) |*e, k| e.* = @intCast(k);
        return .{ .arena = arena, .slot_by_feature = by_feature, .codes = codes, .events = events, .has_rule = has_rule, .events_of = events_of };
    }

    /// Chart feature `fi` gets its instruction text from `rep`. That feature runs
    /// the same rule over the same attributes. When both are traced, `fi`
    /// shares the events of `rep`.
    pub fn share(self: *Sink, fi: usize, rep: usize) void {
        if (!self.tracesFeature(fi) or !self.tracesFeature(rep)) return;
        self.events_of[self.slot_by_feature[fi].?] = self.slot_by_feature[rep].?;
    }

    /// The events of chart feature `fi` (empty when it is not traced).
    pub fn eventsOf(self: *const Sink, fi: usize) []TraceEvent {
        if (!self.tracesFeature(fi)) return &.{};
        return self.events[self.events_of[self.slot_by_feature[fi].?]].items;
    }

    /// True when chart feature `fi` is traced.
    pub fn tracesFeature(self: *const Sink, fi: usize) bool {
        return fi < self.slot_by_feature.len and self.slot_by_feature[fi] != null;
    }

    /// Map the pass indexes to slots: `feature_index[i]` is the chart
    /// feature of pass index i, and `code[i]` its S-101 class.
    pub fn bind(self: *Sink, feature_index: []const usize, code: []const []const u8) !void {
        self.slot_by_pass = try self.arena.alloc(?u32, feature_index.len);
        for (feature_index, 0..) |fi, i| {
            const slot = if (fi < self.slot_by_feature.len) self.slot_by_feature[fi] else null;
            self.slot_by_pass[i] = slot;
            if (slot) |s| self.codes[s] = code[i];
        }
        self.cur = null;
    }

    /// True when pass index `i` is traced.
    pub fn tracesPass(self: *const Sink, i: usize) bool {
        return i < self.slot_by_pass.len and self.slot_by_pass[i] != null;
    }

    /// Start the dispatch window of pass index `i`.
    pub fn begin(self: *Sink, i: usize) void {
        self.cur = if (i < self.slot_by_pass.len) self.slot_by_pass[i] else null;
        self.cur_index = i;
    }

    /// End the dispatch window.
    pub fn end(self: *Sink) void {
        self.cur = null;
    }

    fn slotFor(self: *const Sink, i: usize) ?u32 {
        const s = self.cur orelse return null;
        return if (i == self.cur_index) s else null;
    }

    fn push(self: *Sink, slot: u32, ev: TraceEvent) void {
        self.events[slot].append(self.arena, ev) catch {
            self.failed = true;
        };
    }

    fn dupe(self: *Sink, s: []const u8) []const u8 {
        return self.arena.dupe(u8, s) catch blk: {
            self.failed = true;
            break :blk "";
        };
    }

    /// An attribute read on pass index `i`.
    pub fn attr(self: *Sink, i: usize, path: []const u8, code: []const u8, value: ?[]const u8) void {
        const slot = self.slotFor(i) orelse return;
        self.push(slot, .{ .attr = .{
            .path = self.dupe(path),
            .code = self.dupe(code),
            .value = if (value) |v| self.dupe(v) else null,
        } });
    }

    /// A complex attribute count on pass index `i`. A count of 0 is no value.
    pub fn complexCount(self: *Sink, i: usize, path: []const u8, code: []const u8, count: usize) void {
        if (self.slotFor(i) == null) return;
        var buf: [24]u8 = undefined;
        const v: ?[]const u8 = if (count == 0) null else std.fmt.bufPrint(&buf, "{d}", .{count}) catch null;
        self.attr(i, path, code, v);
    }

    /// A spatial query on pass index `i`.
    pub fn spatial(self: *Sink, i: usize, kind: []const u8, count: usize) void {
        const slot = self.slotFor(i) orelse return;
        self.push(slot, .{ .spatial = .{ .kind = kind, .count = @intCast(@min(count, std.math.maxInt(u32))) } });
    }

    /// The emitted instruction text of pass index `i`. `text` must outlive
    /// the sink (portray.zig gives the arena copy).
    pub fn emit(self: *Sink, i: usize, text: []const u8) void {
        const slot = self.slotFor(i) orelse return;
        self.push(slot, .{ .emit = .{ .text = text } });
    }

    /// A call of a rule-chunk function in the window. The first call from the
    /// chunk named after the S-101 class is the entry rule: it goes to the
    /// front of the events.
    pub fn call(self: *Sink, name: []const u8, source: []const u8, line: u32) void {
        const slot = self.cur orelse return;
        if (!self.has_rule[slot] and std.mem.eql(u8, chunkStem(source), self.codes[slot])) {
            self.has_rule[slot] = true;
            const ev: TraceEvent = .{ .rule = .{ .name = self.codes[slot], .source = self.dupe(source) } };
            self.events[slot].insert(self.arena, 0, ev) catch {
                self.failed = true;
            };
            return;
        }
        self.push(slot, .{ .call = .{ .name = if (name.len == 0) "?" else self.dupe(name), .source = self.dupe(source), .line = line } });
    }

    /// A rule error in the window.
    pub fn err(self: *Sink, message: []const u8) void {
        const slot = self.cur orelse return;
        self.push(slot, .{ .err = .{ .message = self.dupe(message) } });
    }
};

/// The module name of a chunk source: "dir/LateralBuoy.lua" -> "LateralBuoy".
pub fn chunkStem(source: []const u8) []const u8 {
    var s = source;
    if (std.mem.lastIndexOfAny(u8, s, "/\\")) |k| s = s[k + 1 ..];
    if (std.mem.endsWith(u8, s, ".lua")) s = s[0 .. s.len - 4];
    return s;
}

test "chunkStem drops the folder and the extension" {
    try std.testing.expectEqualStrings("LateralBuoy", chunkStem("LateralBuoy.lua"));
    try std.testing.expectEqualStrings("DEPARE03", chunkStem("/rules/DEPARE03.lua"));
    try std.testing.expectEqualStrings("x", chunkStem("x"));
}

test "the sink records only the traced feature in its window, and the rule leads" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var sink = try Sink.init(a, 4, &.{ 2, 2 });
    try std.testing.expect(sink.tracesFeature(2));
    try std.testing.expect(!sink.tracesFeature(1));
    try sink.bind(&.{ 0, 2 }, &.{ "DepthArea", "LateralBuoy" });
    sink.attr(1, "", "colour", "3"); // outside the window
    sink.begin(0); // an untraced feature
    sink.attr(0, "", "colour", "3");
    sink.end();
    sink.begin(1);
    sink.attr(0, "", "colour", "3"); // another feature
    sink.attr(1, "", "colour", "3");
    sink.complexCount(1, "", "featureName", 0);
    sink.call("LateralBuoy", "LateralBuoy.lua", 5);
    sink.call("TOPMAR02", "TOPMAR02.lua", 9);
    sink.emit(1, "PointInstruction:BOYLAT13");
    sink.end();
    const ev = sink.events[0].items;
    try std.testing.expectEqual(@as(usize, 5), ev.len);
    try std.testing.expectEqualStrings("LateralBuoy", ev[0].rule.name);
    try std.testing.expectEqualStrings("colour", ev[1].attr.code);
    try std.testing.expect(ev[2].attr.value == null);
    try std.testing.expectEqual(@as(u32, 9), ev[3].call.line);
    try std.testing.expectEqualStrings("PointInstruction:BOYLAT13", ev[4].emit.text);
}
