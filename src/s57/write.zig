//! S-57 writer: a base cell (.000) as ISO 8211 records.
//!
//! `writeCell` takes the dataset identification and parameters, the vector
//! records, and the feature records, in the same types that the reader
//! gives (`s57.VectorRecord`, `s57.Feature`). It checks the records, then
//! writes the DDR, the DSID/DSSI record, the DSPM record, one record for
//! each vector, and one record for each feature. The layout follows the
//! ENC Product Specification (S-57 Appendix B.1): chain-node topology,
//! lexical level 1 for ATTF, and NATF at level 1 or 2.
//!
//! `Builder` makes the vector records for simple geometry: an isolated node
//! for a point, two connected nodes and an edge for a line, and one closed
//! edge for each ring of an area. It orients an exterior ring clockwise and
//! an interior ring counterclockwise.

const std = @import("std");
const Allocator = std.mem.Allocator;
const s57 = @import("s57.zig");
const iso = s57.iso8211;
const w = iso.writer;

const Feature = s57.Feature;
const VectorRecord = s57.VectorRecord;
const LonLat = s57.LonLat;

/// The dataset identification (DSID) and the dataset parameters (DSPM).
pub const Dataset = struct {
    /// The dataset name, for example "US5MD1MC.000".
    dsnm: []const u8,
    edtn: []const u8 = "1",
    updn: []const u8 = "0",
    /// The update application date and the issue date, as YYYYMMDD.
    uadt: []const u8 = "",
    isdt: []const u8 = "",
    /// The intended usage (navigational purpose), 1 to 6.
    intu: u8 = 5,
    agen: u16 = 550,
    comt: []const u8 = "",
    /// The compilation scale, the coordinate multiplication factor (COMF), and
    /// the sounding multiplication factor (SOMF).
    params: s57.DatasetParams = .{},
    /// The horizontal, vertical, and sounding datums.
    hdat: u8 = 2,
    vdat: u8 = 17,
    sdat: u8 = 23,
};

pub const Cell = struct {
    dataset: Dataset,
    vectors: []const VectorRecord,
    features: []const Feature,
};

/// The meta object classes (300 to 312) and the collection classes (400 to
/// 402). The code table of the catalogue has only the geographic classes.
pub const extra_objects = [_]struct { u16, []const u8 }{
    .{ 300, "M_ACCY" }, .{ 301, "M_CSCL" }, .{ 302, "M_COVR" }, .{ 303, "M_HDAT" },
    .{ 304, "M_HOPA" }, .{ 305, "M_NPUB" }, .{ 306, "M_NSYS" }, .{ 307, "M_PROD" },
    .{ 308, "M_QUAL" }, .{ 309, "M_SDAT" }, .{ 310, "M_SREL" }, .{ 311, "M_UNIT" },
    .{ 312, "M_VDAT" }, .{ 400, "C_AGGR" }, .{ 401, "C_ASSO" }, .{ 402, "C_STAC" },
};

/// The object class and attribute codes of S-57 Appendix A, by code and by
/// acronym.
pub const Codes = struct {
    arena: std.heap.ArenaAllocator,
    objects: std.AutoHashMapUnmanaged(u16, []const u8) = .{},
    attributes: std.AutoHashMapUnmanaged(u16, []const u8) = .{},

    pub fn init(gpa: Allocator) !Codes {
        var c = Codes{ .arena = std.heap.ArenaAllocator.init(gpa) };
        errdefer c.arena.deinit();
        const a = c.arena.allocator();
        const v = try std.json.parseFromSliceLeaky(std.json.Value, a, @embedFile("s57codes_json"), .{});
        inline for (.{ .{ "obj", &c.objects }, .{ "attr", &c.attributes } }) |pair| {
            const obj = v.object.get(pair[0]) orelse return error.BadCodeTable;
            var it = obj.object.iterator();
            while (it.next()) |e| {
                const code = std.fmt.parseInt(u16, e.key_ptr.*, 10) catch continue;
                if (e.value_ptr.* != .string) continue;
                try pair[1].put(a, code, e.value_ptr.string);
            }
        }
        for (extra_objects) |e| try c.objects.put(a, e[0], e[1]);
        return c;
    }

    pub fn deinit(self: *Codes) void {
        self.arena.deinit();
    }

    /// The object class code of an acronym, for example "LIGHTS" gives 75.
    /// `codeOf` gives the rule of the match.
    pub fn objectCode(self: *const Codes, acronym: []const u8) ?u16 {
        return codeOf(&self.objects, acronym);
    }

    /// The attribute code of an acronym, for example "COLOUR" gives 75.
    /// `codeOf` gives the rule of the match.
    pub fn attributeCode(self: *const Codes, acronym: []const u8) ?u16 {
        return codeOf(&self.attributes, acronym);
    }

    /// The code of an acronym. An exact match comes before a match that
    /// ignores the case: the table has RESTRN (131) of S-57 and restrn
    /// (17004) of the inland ENC. Of equal matches, the lowest code is the
    /// result, so the order of the map has no effect.
    fn codeOf(map: *const std.AutoHashMapUnmanaged(u16, []const u8), acronym: []const u8) ?u16 {
        var exact: ?u16 = null;
        var folded: ?u16 = null;
        var it = map.iterator();
        while (it.next()) |e| {
            const code = e.key_ptr.*;
            if (!std.ascii.eqlIgnoreCase(e.value_ptr.*, acronym)) continue;
            folded = @min(folded orelse code, code);
            if (std.mem.eql(u8, e.value_ptr.*, acronym)) exact = @min(exact orelse code, code);
        }
        return exact orelse folded;
    }
};

/// The errors of a cell that does not pass the checks of `writeCell`.
pub const CheckError = error{
    UnknownObjectClass,
    UnknownAttribute,
    BadPrimitive,
    DuplicateRecord,
    MissingVector,
    WrongVectorKind,
    EdgeWithoutNodes,
    OpenRing,
    BadAttributeValue,
    BadText,
    CoordinateRange,
    DanglingRelation,
    SelfRelation,
};

/// The national attributes (S-57 Appendix A): their values go in NATF.
fn isNational(code: u16) bool {
    return code >= 300 and code <= 304;
}

/// The skin-of-the-earth classes (S-57 Appendix B.1, 3.4): group 1.
fn group(objl: u16) u8 {
    return switch (objl) {
        42, 46, 57, 65, 71, 95, 154 => 1, // DEPARE DRGARE FLODOC HULKES LNDARE PONTON UNSARE
        else => 2,
    };
}

fn vkey(rcnm: u8, rcid: u32) u64 {
    return (@as(u64, rcnm) << 32) | rcid;
}

/// Check the records of `cell`. On an error, `detail` (when given) names the
/// bad record and the fault.
pub fn check(gpa: Allocator, codes: *const Codes, cell: Cell, detail: ?*Detail) !void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var vecs = std.AutoHashMapUnmanaged(u64, *const VectorRecord){};
    for (cell.vectors) |*v| {
        if (v.rcnm < s57.RCNM_VI or v.rcnm > s57.RCNM_VE) return fail(detail, "vector {d}/{d}: bad RCNM", .{ v.rcnm, v.rcid }, error.WrongVectorKind);
        const gop = try vecs.getOrPut(a, vkey(v.rcnm, v.rcid));
        if (gop.found_existing) return fail(detail, "vector {d}/{d}: two records", .{ v.rcnm, v.rcid }, error.DuplicateRecord);
        gop.value_ptr.* = v;
        if (v.rcnm == s57.RCNM_VE and (v.begin_node == 0 or v.end_node == 0))
            return fail(detail, "edge {d}: no begin or end node", .{v.rcid}, error.EdgeWithoutNodes);
    }
    for (cell.vectors) |v| if (v.rcnm == s57.RCNM_VE) {
        for ([_]u32{ v.begin_node, v.end_node }) |n| if (!vecs.contains(vkey(s57.RCNM_VC, n)))
            return fail(detail, "edge {d}: connected node {d} is missing", .{ v.rcid, n }, error.MissingVector);
    };
    // The FOID that `writeCell` writes for each feature: an FFPT points at one.
    var foids = std.AutoHashMapUnmanaged(u64, void){};
    for (cell.features) |f| try foids.put(a, if (f.foid != 0) f.foid else defaultFoid(cell.dataset.agen, f.rcid), {});
    var fids = std.AutoHashMapUnmanaged(u32, void){};
    for (cell.features) |f| {
        const own = if (f.foid != 0) f.foid else defaultFoid(cell.dataset.agen, f.rcid);
        for (f.frefs) |fr| {
            if (!foids.contains(fr.lnam))
                return fail(detail, "feature {d}: pointer to LNAM {x:0>16}, no feature of the cell", .{ f.rcid, fr.lnam }, error.DanglingRelation);
            if (fr.lnam == own)
                return fail(detail, "feature {d}: a feature cannot be its own slave", .{f.rcid}, error.SelfRelation);
        }
        if ((try fids.getOrPut(a, f.rcid)).found_existing) return fail(detail, "feature {d}: two records", .{f.rcid}, error.DuplicateRecord);
        if (!codes.objects.contains(f.objl)) return fail(detail, "feature {d}: unknown object class {d}", .{ f.rcid, f.objl }, error.UnknownObjectClass);
        for (f.attrs) |at| {
            if (!codes.attributes.contains(at.code)) return fail(detail, "feature {d}: unknown attribute {d}", .{ f.rcid, at.code }, error.UnknownAttribute);
            if (std.mem.indexOfAny(u8, at.value, &.{ iso.UT, iso.FT }) != null or !std.unicode.utf8ValidateSlice(at.value))
                return fail(detail, "feature {d}: bad value of attribute {d}", .{ f.rcid, at.code }, error.BadAttributeValue);
        }
        switch (f.prim) {
            1 => for (f.refs) |r| {
                if (r.name.rcnm != s57.RCNM_VI and r.name.rcnm != s57.RCNM_VC) return fail(detail, "point feature {d}: pointer to RCNM {d}", .{ f.rcid, r.name.rcnm }, error.WrongVectorKind);
                if (!vecs.contains(vkey(r.name.rcnm, r.name.rcid))) return fail(detail, "feature {d}: node {d} is missing", .{ f.rcid, r.name.rcid }, error.MissingVector);
            },
            2, 3 => {
                for (f.refs) |r| {
                    if (r.name.rcnm != s57.RCNM_VE) return fail(detail, "feature {d}: pointer to RCNM {d}, not an edge", .{ f.rcid, r.name.rcnm }, error.WrongVectorKind);
                    if (!vecs.contains(vkey(r.name.rcnm, r.name.rcid))) return fail(detail, "feature {d}: edge {d} is missing", .{ f.rcid, r.name.rcid }, error.MissingVector);
                }
                if (f.prim == 3) try checkRings(f, &vecs, detail);
            },
            255 => if (f.refs.len != 0) return fail(detail, "feature {d}: no primitive, but spatial pointers", .{f.rcid}, error.BadPrimitive),
            else => return fail(detail, "feature {d}: primitive {d}", .{ f.rcid, f.prim }, error.BadPrimitive),
        }
    }
}

/// The text of a check error: the record and the fault.
pub const Detail = struct {
    buf: [160]u8 = undefined,
    text: []const u8 = "",
};

fn fail(detail: ?*Detail, comptime fmt: []const u8, args: anytype, e: CheckError) CheckError {
    if (detail) |d| d.text = std.fmt.bufPrint(&d.buf, fmt, args) catch d.buf[0..0];
    return e;
}

/// The edges of an area make closed rings: each edge starts at the node
/// where the edge before it ends, and each ring ends at the node where it
/// starts.
fn checkRings(f: Feature, vecs: *const std.AutoHashMapUnmanaged(u64, *const VectorRecord), detail: ?*Detail) CheckError!void {
    var start: u32 = 0;
    var at: u32 = 0;
    for (f.refs) |r| {
        const e = vecs.get(vkey(s57.RCNM_VE, r.name.rcid)).?;
        const b, const n = if (r.ornt == 2) .{ e.end_node, e.begin_node } else .{ e.begin_node, e.end_node };
        if (start == 0) {
            start = b;
        } else if (b != at) {
            return fail(detail, "area feature {d}: edge {d} does not join the edge before it", .{ f.rcid, r.name.rcid }, error.OpenRing);
        }
        at = n;
        if (at == start) start = 0;
    }
    if (start != 0) return fail(detail, "area feature {d}: the ring does not close", .{f.rcid}, error.OpenRing);
}

/// Write `cell` as a base cell. The caller owns the bytes. On a check error,
/// `detail` names the bad record.
pub fn writeCell(gpa: Allocator, cell: Cell, detail: ?*Detail) ![]u8 {
    var codes = try Codes.init(gpa);
    defer codes.deinit();
    try check(gpa, &codes, cell, detail);

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(gpa);

    try w.writeDdr(gpa, &out, "", &ddr);

    const ds = cell.dataset;
    const p = ds.params;
    var counts: [8]i64 = @splat(0); // NOMR NOCR NOGR NOLR NOIN NOCN NOED NOFA
    var nall: i64 = 1;
    for (cell.features) |f| {
        counts[if (f.objl >= 400) 1 else if (f.objl >= 300) 0 else 2] += 1;
        for (f.attrs) |at| if (isNational(at.code) and !latin1(at.value)) {
            nall = 2;
        };
    }
    for (cell.vectors) |v| switch (v.rcnm) {
        s57.RCNM_VI => counts[4] += 1,
        s57.RCNM_VC => counts[5] += 1,
        s57.RCNM_VE => counts[6] += 1,
        else => {},
    };
    var rid: i64 = 1;
    {
        const dsid = try w.encode(a, formats("DSID"), &.{
            .{ .int = 10 },       .{ .int = 1 },        .{ .int = 1 },        .{ .int = ds.intu },
            .{ .text = ds.dsnm }, .{ .text = ds.edtn }, .{ .text = ds.updn }, .{ .text = ds.uadt },
            .{ .text = ds.isdt }, .{ .text = "03.1" },  .{ .int = 1 },        .{ .text = "" },
            .{ .text = "2.0" },   .{ .int = 1 },        .{ .int = ds.agen },  .{ .text = ds.comt },
        });
        const dssi = try w.encode(a, formats("DSSI"), &.{
            .{ .int = 2 },         .{ .int = 1 },         .{ .int = nall },      .{ .int = counts[0] },
            .{ .int = counts[1] }, .{ .int = counts[2] }, .{ .int = counts[3] }, .{ .int = counts[4] },
            .{ .int = counts[5] }, .{ .int = counts[6] }, .{ .int = counts[7] },
        });
        try w.writeDr(gpa, &out, &.{ try recId(a, &rid), .{ .tag = "DSID", .data = dsid }, .{ .tag = "DSSI", .data = dssi } });
    }
    {
        const dspm = try w.encode(a, formats("DSPM"), &.{
            .{ .int = 20 },     .{ .int = 1 },      .{ .int = ds.hdat }, .{ .int = ds.vdat }, .{ .int = ds.sdat },
            .{ .int = p.cscl }, .{ .int = 1 },      .{ .int = 1 },       .{ .int = 1 },       .{ .int = 1 },
            .{ .int = p.comf }, .{ .int = p.somf }, .{ .text = "" },
        });
        try w.writeDr(gpa, &out, &.{ try recId(a, &rid), .{ .tag = "DSPM", .data = dspm } });
    }
    const comf: f64 = @floatFromInt(p.comf);
    const somf: f64 = @floatFromInt(p.somf);
    for (cell.vectors) |v| {
        _ = arena.reset(.retain_capacity);
        var fields = std.ArrayList(iso.Field).empty;
        try fields.append(a, try recId(a, &rid));
        try fields.append(a, .{ .tag = "VRID", .data = try w.encode(a, formats("VRID"), &.{ .{ .int = v.rcnm }, .{ .int = v.rcid }, .{ .int = 1 }, .{ .int = 1 } }) });
        if (v.quapos != 0) {
            try fields.append(a, .{ .tag = "ATTV", .data = try attrBytes(a, &.{.{ .code = s57.ATTR_QUAPOS, .value = try std.fmt.allocPrint(a, "{d}", .{v.quapos}) }}, false) });
        }
        if (v.vptrs.len > 0) {
            var vals = std.ArrayList(w.Value).empty;
            for (v.vptrs) |vp| {
                try vals.appendSlice(a, &.{ .{ .bytes = try name(a, s57.RCNM_VC, vp.rcid) }, .{ .int = 255 }, .{ .int = 255 }, .{ .int = vp.topi }, .{ .int = 255 } });
            }
            try fields.append(a, .{ .tag = "VRPT", .data = try w.encode(a, formats("VRPT"), vals.items) });
        }
        if (v.points.len > 0) {
            var vals = try a.alloc(w.Value, v.points.len * 2);
            for (v.points, 0..) |pt, i| {
                vals[2 * i] = .{ .int = try coord(pt.lat_e7, comf) };
                vals[2 * i + 1] = .{ .int = try coord(pt.lon_e7, comf) };
            }
            try fields.append(a, .{ .tag = "SG2D", .data = try w.encode(a, formats("SG2D"), vals) });
        }
        if (v.soundings.len > 0) {
            var vals = try a.alloc(w.Value, v.soundings.len * 3);
            for (v.soundings, 0..) |s, i| {
                vals[3 * i] = .{ .int = try coord(s.lat_e7, comf) };
                vals[3 * i + 1] = .{ .int = try coord(s.lon_e7, comf) };
                vals[3 * i + 2] = .{ .int = try scaled(s.depth * somf) };
            }
            try fields.append(a, .{ .tag = "SG3D", .data = try w.encode(a, formats("SG3D"), vals) });
        }
        try w.writeDr(gpa, &out, fields.items);
    }
    for (cell.features) |f| {
        _ = arena.reset(.retain_capacity);
        var fields = std.ArrayList(iso.Field).empty;
        try fields.append(a, try recId(a, &rid));
        try fields.append(a, .{ .tag = "FRID", .data = try w.encode(a, formats("FRID"), &.{
            .{ .int = 100 }, .{ .int = f.rcid }, .{ .int = f.prim }, .{ .int = group(f.objl) }, .{ .int = f.objl }, .{ .int = 1 }, .{ .int = 1 },
        }) });
        try fields.append(a, .{ .tag = "FOID", .data = try lnam(a, if (f.foid != 0) f.foid else defaultFoid(ds.agen, f.rcid)) });
        var attf = std.ArrayList(s57.Attr).empty;
        var natf = std.ArrayList(s57.Attr).empty;
        for (f.attrs) |at| try (if (isNational(at.code)) &natf else &attf).append(a, at);
        for (f.unknown) |code| try (if (isNational(code)) &natf else &attf).append(a, .{ .code = code, .value = "" });
        if (attf.items.len > 0) try fields.append(a, .{ .tag = "ATTF", .data = try attrBytes(a, attf.items, false) });
        if (natf.items.len > 0) try fields.append(a, .{ .tag = "NATF", .data = try attrBytes(a, natf.items, nall == 2) });
        if (f.frefs.len > 0) {
            var buf = std.ArrayList(u8).empty;
            for (f.frefs) |fr| {
                try buf.appendSlice(a, try lnam(a, fr.lnam));
                try buf.append(a, fr.rind);
                try buf.appendSlice(a, try latin1Bytes(a, fr.comt));
                try buf.append(a, iso.UT);
            }
            try fields.append(a, .{ .tag = "FFPT", .data = buf.items });
        }
        if (f.refs.len > 0) {
            var vals = std.ArrayList(w.Value).empty;
            for (f.refs) |r| {
                try vals.appendSlice(a, &.{ .{ .bytes = try name(a, r.name.rcnm, r.name.rcid) }, .{ .int = r.ornt }, .{ .int = if (r.usag == 0) 255 else r.usag }, .{ .int = if (r.mask == 0) 255 else r.mask } });
            }
            try fields.append(a, .{ .tag = "FSPT", .data = try w.encode(a, formats("FSPT"), vals.items) });
        }
        try w.writeDr(gpa, &out, fields.items);
    }
    return out.toOwnedSlice(gpa);
}

/// The field definitions of an ENC (S-57 Part 3, Annex A).
const ddr = [_]w.FieldDef{
    .{ .tag = "0001", .struct_code = 0, .type_code = 1, .name = "ISO 8211 Record Identifier", .formats = "(b12)" },
    .{ .tag = "DSID", .name = "Data set identification field", .labels = "RCNM!RCID!EXPP!INTU!DSNM!EDTN!UPDN!UADT!ISDT!STED!PRSP!PSDN!PRED!PROF!AGEN!COMT", .formats = "(b11,b14,2b11,3A,2A(8),R(4),b11,2A,b11,b12,A)" },
    .{ .tag = "DSSI", .name = "Data set structure information field", .labels = "DSTR!AALL!NALL!NOMR!NOCR!NOGR!NOLR!NOIN!NOCN!NOED!NOFA", .formats = "(3b11,8b14)" },
    .{ .tag = "DSPM", .name = "Data set parameter field", .labels = "RCNM!RCID!HDAT!VDAT!SDAT!CSCL!DUNI!HUNI!PUNI!COUN!COMF!SOMF!COMT", .formats = "(b11,b14,3b11,b14,4b11,2b14,A)" },
    .{ .tag = "VRID", .name = "Vector record identifier field", .labels = "RCNM!RCID!RVER!RUIN", .formats = "(b11,b14,b12,b11)" },
    .{ .tag = "ATTV", .struct_code = 2, .name = "Vector record attribute field", .labels = "*ATTL!ATVL", .formats = "(b12,A)" },
    .{ .tag = "VRPT", .struct_code = 2, .name = "Vector record pointer field", .labels = "*NAME!ORNT!USAG!TOPI!MASK", .formats = "(B(40),4b11)" },
    .{ .tag = "SG2D", .struct_code = 2, .type_code = 5, .name = "2-D coordinate field", .labels = "*YCOO!XCOO", .formats = "(2b24)" },
    .{ .tag = "SG3D", .struct_code = 2, .type_code = 5, .name = "3-D coordinate (sounding array) field", .labels = "*YCOO!XCOO!VE3D", .formats = "(3b24)" },
    .{ .tag = "FRID", .name = "Feature record identifier field", .labels = "RCNM!RCID!PRIM!GRUP!OBJL!RVER!RUIN", .formats = "(b11,b14,2b11,2b12,b11)" },
    .{ .tag = "FOID", .name = "Feature object identifier field", .labels = "AGEN!FIDN!FIDS", .formats = "(b12,b14,b12)" },
    .{ .tag = "ATTF", .struct_code = 2, .name = "Feature record attribute field", .labels = "*ATTL!ATVL", .formats = "(b12,A)" },
    .{ .tag = "NATF", .struct_code = 2, .name = "Feature record national attribute field", .labels = "*ATTL!ATVL", .formats = "(b12,A)" },
    .{ .tag = "FFPT", .struct_code = 2, .name = "Feature record to feature object pointer field", .labels = "*LNAM!RIND!COMT", .formats = "(B(64),b11,A)" },
    .{ .tag = "FSPT", .struct_code = 2, .name = "Feature record to spatial record pointer field", .labels = "*NAME!ORNT!USAG!MASK", .formats = "(B(40),3b11)" },
};

/// The format controls of a field of `ddr`.
fn formats(comptime tag: []const u8) []const u8 {
    inline for (ddr) |d| if (comptime std.mem.eql(u8, d.tag, tag)) return d.formats;
    @compileError("no field " ++ tag);
}

fn recId(a: Allocator, rid: *i64) !iso.Field {
    const data = try w.encode(a, "(b12)", &.{.{ .int = rid.* }});
    rid.* += 1;
    return .{ .tag = "0001", .data = data };
}

fn name(a: Allocator, rcnm: u8, rcid: u32) ![]const u8 {
    const b = try a.alloc(u8, 5);
    b[0] = rcnm;
    std.mem.writeInt(u32, b[1..5], rcid, .little);
    return b;
}

/// The LNAM bytes (AGEN, FIDN, FIDS) of a FOID key: the inverse of the
/// packing of the reader.
fn lnam(a: Allocator, key: u64) ![]const u8 {
    const b = try a.alloc(u8, 8);
    std.mem.writeInt(u16, b[0..2], @truncate(key >> 48), .little);
    std.mem.writeInt(u32, b[2..6], @truncate(key >> 16), .little);
    std.mem.writeInt(u16, b[6..8], @truncate(key), .little);
    return b;
}

fn defaultFoid(agen: u16, rcid: u32) u64 {
    return (@as(u64, agen) << 48) | (@as(u64, rcid) << 16) | 1;
}

fn coord(e7: i32, comf: f64) CheckError!i64 {
    if (comf == s57.E7) return e7;
    return scaled(@as(f64, @floatFromInt(e7)) / s57.E7 * comf);
}

fn scaled(x: f64) CheckError!i64 {
    const r = @round(x);
    if (!(r >= -2147483648.0 and r <= 2147483647.0)) return error.CoordinateRange;
    return @intFromFloat(r);
}

fn latin1(s: []const u8) bool {
    var it = std.unicode.Utf8View.initUnchecked(s).iterator();
    while (it.nextCodepoint()) |c| if (c > 0xff) return false;
    return true;
}

/// UTF-8 text as Latin-1 bytes (lexical level 1).
fn latin1Bytes(a: Allocator, s: []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var it = (std.unicode.Utf8View.init(s) catch return error.BadText).iterator();
    while (it.nextCodepoint()) |c| {
        if (c > 0xff) return error.BadText;
        try out.append(a, @intCast(c));
    }
    return out.items;
}

/// ATTF, NATF, or ATTV bytes: for each attribute, ATTL and then ATVL with its
/// terminator. At lexical level 2 the ATVL is UCS-2 and the terminator is
/// the code unit 0x001F.
fn attrBytes(a: Allocator, attrs: []const s57.Attr, ucs2: bool) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    for (attrs) |at| {
        var code: [2]u8 = undefined;
        std.mem.writeInt(u16, &code, at.code, .little);
        try out.appendSlice(a, &code);
        if (ucs2) {
            var it = (std.unicode.Utf8View.init(at.value) catch return error.BadText).iterator();
            while (it.nextCodepoint()) |c| {
                if (c > 0xffff) return error.BadText;
                var u: [2]u8 = undefined;
                std.mem.writeInt(u16, &u, @intCast(c), .little);
                try out.appendSlice(a, &u);
            }
            try out.appendSlice(a, &.{ iso.UT, 0 });
        } else {
            try out.appendSlice(a, try latin1Bytes(a, at.value));
            try out.append(a, iso.UT);
        }
    }
    return out.items;
}

/// A cell of the reader as the input of `writeCell`: the features and vectors
/// after the updates. The DSID keeps its name, edition, issue date, and
/// agency, with update number 0.
pub fn fromReader(c: *const s57.Cell) Cell {
    return .{
        .dataset = .{
            .dsnm = if (c.dsid.dsnm.len > 0) c.dsid.dsnm else "UNKNOWN.000",
            .edtn = if (c.dsid.edtn.len > 0) c.dsid.edtn else "1",
            .isdt = c.dsid.isdt,
            .agen = c.dsid.agen,
            .params = c.params,
        },
        .vectors = c.vectors,
        .features = c.features,
    };
}

/// A point, a line vertex, or a ring vertex, in degrees.
pub const Point = struct { lon: f64, lat: f64 };

/// One attribute of a feature that `Builder` makes, by code. The value is
/// UTF-8 text, as in an S-57 ATVL: a list is comma-separated.
pub const Attr = s57.Attr;

/// The relationship indicator (RIND) of a feature pointer: the role of the
/// feature that the pointer points at.
pub const Rind = enum(u8) { master = 1, slave = 2, peer = 3 };

/// Builder makes the vector and feature records of a cell from points,
/// lines, and areas. Each feature gets its own nodes and edges.
pub const Builder = struct {
    arena: std.heap.ArenaAllocator,
    dataset: Dataset,
    codes: Codes,
    vectors: std.ArrayList(VectorRecord) = .empty,
    features: std.ArrayList(Feature) = .empty,
    next_vector: u32 = 1,
    next_feature: u32 = 1,

    pub fn init(gpa: Allocator, dataset: Dataset) !Builder {
        return .{ .arena = std.heap.ArenaAllocator.init(gpa), .dataset = dataset, .codes = try Codes.init(gpa) };
    }

    pub fn deinit(self: *Builder) void {
        self.codes.deinit();
        self.arena.deinit();
    }

    /// The object class code of an acronym such as "LIGHTS".
    pub fn objectCode(self: *const Builder, acronym: []const u8) error{UnknownObjectClass}!u16 {
        return self.codes.objectCode(acronym) orelse error.UnknownObjectClass;
    }

    /// The attribute code of an acronym such as "COLOUR".
    pub fn attributeCode(self: *const Builder, acronym: []const u8) error{UnknownAttribute}!u16 {
        return self.codes.attributeCode(acronym) orelse error.UnknownAttribute;
    }

    fn ll(p: Point) CheckError!LonLat {
        if (!(p.lon >= -180 and p.lon <= 180 and p.lat >= -90 and p.lat <= 90)) return error.CoordinateRange;
        return .{ .lon_e7 = s57.degToE7(p.lon), .lat_e7 = s57.degToE7(p.lat) };
    }

    /// A node, for a chart whose objects share their edges (`edge`, `feature`).
    pub fn node(self: *Builder, rcnm: u8, p: Point) !u32 {
        const a = self.arena.allocator();
        const id = self.next_vector;
        self.next_vector += 1;
        const pts = try a.alloc(LonLat, 1);
        pts[0] = try ll(p);
        try self.vectors.append(a, .{ .rcnm = rcnm, .rcid = id, .points = pts, .soundings = &.{} });
        return id;
    }

    /// An edge between two nodes, with its other points in `inner`.
    pub fn edge(self: *Builder, begin: u32, end: u32, inner: []const Point) !u32 {
        const a = self.arena.allocator();
        const id = self.next_vector;
        self.next_vector += 1;
        const pts = try a.alloc(LonLat, inner.len);
        for (inner, pts) |p, *q| q.* = try ll(p);
        const vp = try a.dupe(s57.VPtr, &.{ .{ .rcid = begin, .topi = 1 }, .{ .rcid = end, .topi = 2 } });
        try self.vectors.append(a, .{ .rcnm = s57.RCNM_VE, .rcid = id, .points = pts, .soundings = &.{}, .begin_node = begin, .end_node = end, .vptrs = vp });
        return id;
    }

    /// A feature on edges or nodes that are there already. `prim` is 1 for a
    /// point, 2 for a line, 3 for an area.
    pub fn feature(self: *Builder, objl: u16, prim: u8, refs: []const s57.SpatialRef, attrs: []const Attr) !u32 {
        if (!self.codes.objects.contains(objl)) return error.UnknownObjectClass;
        for (attrs) |at| if (!self.codes.attributes.contains(at.code)) return error.UnknownAttribute;
        const a = self.arena.allocator();
        const id = self.next_feature;
        self.next_feature += 1;
        const owned = try a.alloc(Attr, attrs.len);
        for (attrs, owned) |at, *o| o.* = .{ .code = at.code, .value = try a.dupe(u8, at.value) };
        try self.features.append(a, .{
            .rcnm = 100,
            .rcid = id,
            .prim = prim,
            .objl = objl,
            .foid = defaultFoid(self.dataset.agen, id),
            .refs = try a.dupe(s57.SpatialRef, refs),
            .attrs = owned,
        });
        return id;
    }

    /// A point feature on an isolated node. Gives the feature RCID.
    pub fn point(self: *Builder, objl: u16, at: Point, attrs: []const Attr) !u32 {
        const n = try self.node(s57.RCNM_VI, at);
        return self.feature(objl, 1, &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = n }, .ornt = 255 }}, attrs);
    }

    /// A SOUNDG feature: one isolated node with a 3-D coordinate for each
    /// sounding. The depth is in metres.
    pub fn soundings(self: *Builder, at: []const [3]f64, attrs: []const Attr) !u32 {
        if (at.len == 0) return error.NoPoints;
        const a = self.arena.allocator();
        const s = try a.alloc(s57.Sounding, at.len);
        for (at, s) |p, *q| {
            const l = try ll(.{ .lon = p[0], .lat = p[1] });
            q.* = .{ .lon_e7 = l.lon_e7, .lat_e7 = l.lat_e7, .depth = p[2] };
        }
        const id = self.next_vector;
        self.next_vector += 1;
        try self.vectors.append(a, .{ .rcnm = s57.RCNM_VI, .rcid = id, .points = &.{}, .soundings = s });
        return self.feature(129, 1, &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = id }, .ornt = 255 }}, attrs);
    }

    /// A line feature: an edge between two connected nodes.
    pub fn line(self: *Builder, objl: u16, pts: []const Point, attrs: []const Attr) !u32 {
        if (pts.len < 2) return error.NoPoints;
        const b = try self.node(s57.RCNM_VC, pts[0]);
        const e = try self.node(s57.RCNM_VC, pts[pts.len - 1]);
        const id = try self.edge(b, e, pts[1 .. pts.len - 1]);
        return self.feature(objl, 2, &.{.{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = id }, .ornt = 1, .usag = 255, .mask = 255 }}, attrs);
    }

    /// An area feature. The first ring is the exterior and the others are
    /// holes. A ring is closed: its last point equals its first point.
    pub fn area(self: *Builder, objl: u16, rings: []const []const Point, attrs: []const Attr) !u32 {
        if (rings.len == 0) return error.NoPoints;
        const a = self.arena.allocator();
        const refs = try a.alloc(s57.SpatialRef, rings.len);
        for (rings, 0..) |ring, i| {
            if (ring.len < 4) return error.OpenRing;
            const first = ring[0];
            const last = ring[ring.len - 1];
            if (first.lon != last.lon or first.lat != last.lat) return error.OpenRing;
            // S-57 B.1: the area is on the right of its boundary, so an exterior
            // ring is clockwise and a hole is counterclockwise.
            const cw = signedArea(ring) < 0;
            const want_cw = i == 0;
            const pts = try a.dupe(Point, ring);
            if (cw != want_cw) std.mem.reverse(Point, pts);
            const n = try self.node(s57.RCNM_VC, pts[0]);
            const e = try self.edge(n, n, pts[1 .. pts.len - 1]);
            refs[i] = .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = e }, .ornt = 1, .usag = if (i == 0) 1 else 2, .mask = 255 };
        }
        return self.feature(objl, 3, refs, attrs);
    }

    /// Add a pointer (FFPT) from feature `from` to feature `to`, both by
    /// RCID. `rind` is the role of `to`. An aid to navigation is the master:
    /// its FFPT points at each of its slaves (a light, a topmark) with RIND
    /// slave, and the slaves have no pointer back. NOAA cells use this form.
    /// A feature cannot point at itself (`SelfRelation`).
    pub fn relate(self: *Builder, from: u32, to: u32, rind: Rind) !void {
        if (from == 0 or from > self.features.items.len or to == 0 or to > self.features.items.len) return error.UnknownFeature;
        if (from == to) return error.SelfRelation;
        const a = self.arena.allocator();
        const f = &self.features.items[from - 1];
        const refs = try a.alloc(s57.FeatureRef, f.frefs.len + 1);
        @memcpy(refs[0..f.frefs.len], f.frefs);
        refs[f.frefs.len] = .{ .lnam = self.features.items[to - 1].foid, .rind = @backingInt(rind) };
        f.frefs = refs;
    }

    /// A feature with no geometry, for example a collection.
    pub fn noGeometry(self: *Builder, objl: u16, attrs: []const Attr) !u32 {
        return self.feature(objl, 255, &.{}, attrs);
    }

    pub fn cell(self: *const Builder) Cell {
        return .{ .dataset = self.dataset, .vectors = self.vectors.items, .features = self.features.items };
    }

    /// Write the cell. The caller owns the bytes.
    pub fn write(self: *const Builder, gpa: Allocator, detail: ?*Detail) ![]u8 {
        return writeCell(gpa, self.cell(), detail);
    }
};

fn signedArea(ring: []const Point) f64 {
    var s: f64 = 0;
    for (ring[0 .. ring.len - 1], ring[1..]) |p, q| s += p.lon * q.lat - q.lon * p.lat;
    return s / 2;
}

fn testBuilder(a: Allocator) !Builder {
    var b = try Builder.init(a, .{ .dsnm = "TEST01.000", .isdt = "20261221", .params = .{ .cscl = 12000 } });
    errdefer b.deinit();
    const lights = try b.objectCode("LIGHTS");
    _ = try b.point(lights, .{ .lon = -76.48, .lat = 38.97 }, &.{
        .{ .code = try b.attributeCode("COLOUR"), .value = "3" },
        .{ .code = try b.attributeCode("SECTR1"), .value = "45" },
        .{ .code = try b.attributeCode("SECTR2"), .value = "120" },
        .{ .code = try b.attributeCode("VALNMR"), .value = "10" },
        .{ .code = try b.attributeCode("NOBJNM"), .value = "Phare Île" },
    });
    _ = try b.line(try b.objectCode("COALNE"), &.{ .{ .lon = -76.50, .lat = 38.95 }, .{ .lon = -76.49, .lat = 38.96 }, .{ .lon = -76.47, .lat = 38.96 } }, &.{});
    // The exterior ring is counterclockwise here and the hole is clockwise:
    // the builder turns both.
    _ = try b.area(try b.objectCode("DEPARE"), &.{
        &.{ .{ .lon = -76.5, .lat = 38.9 }, .{ .lon = -76.4, .lat = 38.9 }, .{ .lon = -76.4, .lat = 39.0 }, .{ .lon = -76.5, .lat = 39.0 }, .{ .lon = -76.5, .lat = 38.9 } },
        &.{ .{ .lon = -76.46, .lat = 38.94 }, .{ .lon = -76.46, .lat = 38.96 }, .{ .lon = -76.44, .lat = 38.96 }, .{ .lon = -76.44, .lat = 38.94 }, .{ .lon = -76.46, .lat = 38.94 } },
    }, &.{ .{ .code = s57.ATTR_DRVAL1, .value = "5" }, .{ .code = s57.ATTR_DRVAL2, .value = "10" } });
    _ = try b.soundings(&.{ .{ -76.45, 38.92, 7.3 }, .{ -76.43, 38.93, 12.1 } }, &.{});
    return b;
}

test "a written cell reads back with the same features, attributes, and geometry" {
    const a = std.testing.allocator;
    var b = try testBuilder(a);
    defer b.deinit();
    const bytes = try b.write(a, null);
    defer a.free(bytes);
    try iso.validate(bytes);

    var c = try s57.parseCell(a, bytes);
    defer c.deinit();
    try std.testing.expectEqual(@as(i32, 12000), c.params.cscl);
    try std.testing.expectEqualStrings("TEST01.000", c.dsid.dsnm);
    try std.testing.expectEqualStrings("20261221", c.dsid.isdt);
    try std.testing.expectEqual(b.features.items.len, c.features.len);
    try std.testing.expectEqual(b.vectors.items.len, c.vectors.len);
    for (b.features.items, c.features) |want, got| {
        try std.testing.expectEqual(want.objl, got.objl);
        try std.testing.expectEqual(want.prim, got.prim);
        try std.testing.expectEqual(want.foid, got.foid);
        try std.testing.expectEqual(want.attrs.len, got.attrs.len);
        for (want.attrs) |at| try std.testing.expectEqualStrings(at.value, got.attr(at.code).?);
        try std.testing.expectEqual(want.refs.len, got.refs.len);
        for (want.refs, got.refs) |r, g| {
            try std.testing.expectEqual(r.name, g.name);
            try std.testing.expectEqual(r.ornt, g.ornt);
        }
    }
    for (b.vectors.items, c.vectors) |want, got| {
        try std.testing.expectEqual(want.rcnm, got.rcnm);
        try std.testing.expectEqual(want.begin_node, got.begin_node);
        try std.testing.expectEqual(want.end_node, got.end_node);
        try std.testing.expectEqualSlices(LonLat, want.points, got.points);
        for (want.soundings, got.soundings) |s, g| {
            try std.testing.expectEqual(s.lon_e7, g.lon_e7);
            try std.testing.expectApproxEqAbs(s.depth, g.depth, 0.1);
        }
    }
    // The light is where it went in, to the COMF precision.
    const light = c.nodes.get((@as(u64, s57.RCNM_VI) << 32) | c.features[0].refs[0].name.rcid).?;
    try std.testing.expectApproxEqAbs(@as(f64, -76.48), light.lon(), 1e-7);
    try std.testing.expectApproxEqAbs(@as(f64, 38.97), light.lat(), 1e-7);
    // The exterior ring is clockwise and the hole is counterclockwise.
    const area = c.features[2];
    for (area.refs, [_]bool{ true, false }) |r, want_cw| {
        const e = c.vectors[c.edges.get(r.name.rcid).?];
        const n = c.nodes.get((@as(u64, s57.RCNM_VC) << 32) | e.begin_node).?;
        var ring = std.ArrayList(Point).empty;
        defer ring.deinit(a);
        try ring.append(a, .{ .lon = n.lon(), .lat = n.lat() });
        for (e.points) |p| try ring.append(a, .{ .lon = p.lon(), .lat = p.lat() });
        try ring.append(a, .{ .lon = n.lon(), .lat = n.lat() });
        try std.testing.expectEqual(want_cw, signedArea(ring.items) < 0);
    }
}

test "an exact acronym comes before a match that ignores the case" {
    const a = std.testing.allocator;
    var codes = try Codes.init(a);
    defer codes.deinit();
    // The attributes of the inland ENC that differ from S-57 only in case.
    const Pair = struct { s57: []const u8, s57_code: u16, inland: []const u8, inland_code: u16 };
    for ([_]Pair{
        .{ .s57 = "CATACH", .s57_code = 8, .inland = "catach", .inland_code = 17000 },
        .{ .s57 = "CATDIS", .s57_code = 21, .inland = "catdis", .inland_code = 17001 },
        .{ .s57 = "MARSYS", .s57_code = 109, .inland = "marsys", .inland_code = 17009 },
        .{ .s57 = "RESTRN", .s57_code = 131, .inland = "restrn", .inland_code = 17004 },
        .{ .s57 = "VERDAT", .s57_code = 185, .inland = "verdat", .inland_code = 17005 },
    }) |p| {
        try std.testing.expectEqual(p.s57_code, codes.attributeCode(p.s57).?);
        try std.testing.expectEqual(p.inland_code, codes.attributeCode(p.inland).?);
    }
    // With no exact match, the case has no effect, and the lowest code wins.
    try std.testing.expectEqual(@as(u16, 131), codes.attributeCode("Restrn").?);
    try std.testing.expectEqual(@as(u16, 75), codes.objectCode("lights").?);
    // Each code of the tables comes back from its own acronym.
    var objects = codes.objects.iterator();
    while (objects.next()) |e| try std.testing.expectEqual(e.key_ptr.*, codes.objectCode(e.value_ptr.*).?);
    var attributes = codes.attributes.iterator();
    while (attributes.next()) |e| {
        if (std.mem.eql(u8, e.value_ptr.*, "N/A")) continue; // seven codes have no acronym
        try std.testing.expectEqual(e.key_ptr.*, codes.attributeCode(e.value_ptr.*).?);
    }
}

test "a cell with a coarser COMF keeps its coordinates to that precision" {
    const a = std.testing.allocator;
    var b = try Builder.init(a, .{ .dsnm = "TEST02.000", .params = .{ .cscl = 50000, .comf = 100_000, .somf = 10 } });
    defer b.deinit();
    _ = try b.point(try b.objectCode("BOYLAT"), .{ .lon = 10.123456, .lat = 54.654321 }, &.{});
    const bytes = try b.write(a, null);
    defer a.free(bytes);
    var c = try s57.parseCell(a, bytes);
    defer c.deinit();
    try std.testing.expectEqual(@as(i64, 100_000), c.params.comf);
    const p = c.vectors[0].points[0];
    try std.testing.expectApproxEqAbs(@as(f64, 10.12346), p.lon(), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 54.65432), p.lat(), 1e-9);
}

test "bad input gives a clear error" {
    const a = std.testing.allocator;
    var b = try Builder.init(a, .{ .dsnm = "TEST03.000", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    try std.testing.expectError(error.UnknownObjectClass, b.objectCode("NOSUCH"));
    try std.testing.expectError(error.UnknownAttribute, b.attributeCode("NOSUCH"));
    try std.testing.expectError(error.UnknownObjectClass, b.point(999, .{ .lon = 0, .lat = 0 }, &.{}));
    try std.testing.expectError(error.UnknownAttribute, b.point(75, .{ .lon = 0, .lat = 0 }, &.{.{ .code = 9999, .value = "1" }}));
    try std.testing.expectError(error.CoordinateRange, b.point(75, .{ .lon = 200, .lat = 0 }, &.{}));
    const open = [_]Point{ .{ .lon = 0, .lat = 0 }, .{ .lon = 1, .lat = 0 }, .{ .lon = 1, .lat = 1 }, .{ .lon = 0, .lat = 1 } };
    try std.testing.expectError(error.OpenRing, b.area(42, &.{&open}, &.{}));

    // The low-level check: an area whose edges do not close.
    const objl = try b.objectCode("LNDARE");
    _ = try b.line(objl, &.{ .{ .lon = 0, .lat = 0 }, .{ .lon = 1, .lat = 0 }, .{ .lon = 1, .lat = 1 } }, &.{});
    var cell = b.cell();
    var f = cell.features[0];
    f.prim = 3;
    cell.features = &.{f};
    var d: Detail = .{};
    try std.testing.expectError(error.OpenRing, writeCell(a, cell, &d));
    try std.testing.expectEqualStrings("area feature 1: the ring does not close", d.text);
    // A pointer to a vector that is not in the cell.
    f.prim = 2;
    f.refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 77 }, .ornt = 1 }};
    cell.features = &.{f};
    try std.testing.expectError(error.MissingVector, writeCell(a, cell, &d));
    // A text value with a unit terminator.
    f = b.features.items[0];
    f.attrs = &.{.{ .code = s57.ATTR_OBJNAM, .value = "a\x1fb" }};
    cell.features = &.{f};
    try std.testing.expectError(error.BadAttributeValue, writeCell(a, cell, &d));
    // The control: the line as it is writes.
    const ok = try b.write(a, null);
    a.free(ok);
}

test "a buoy points at its topmark and its light, as in NOAA cells" {
    const a = std.testing.allocator;
    var b = try Builder.init(a, .{ .dsnm = "TS5BUOY1.000", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    const at: Point = .{ .lon = -76.49, .lat = 38.905 };
    const colour = try b.attributeCode("COLOUR");
    const buoy = try b.point(try b.objectCode("BOYLAT"), at, &.{ .{ .code = try b.attributeCode("BOYSHP"), .value = "2" }, .{ .code = colour, .value = "4" } });
    const topmark = try b.point(try b.objectCode("TOPMAR"), at, &.{.{ .code = try b.attributeCode("TOPSHP"), .value = "2" }});
    const light = try b.point(try b.objectCode("LIGHTS"), at, &.{.{ .code = colour, .value = "4" }});
    try b.relate(buoy, topmark, .slave);
    try b.relate(buoy, light, .slave);
    try std.testing.expectError(error.UnknownFeature, b.relate(buoy, 99, .slave));
    const bytes = try b.write(a, null);
    defer a.free(bytes);

    var c = try s57.parseCell(a, bytes);
    defer c.deinit();
    const got = c.features[buoy - 1].frefs;
    try std.testing.expectEqual(@as(usize, 2), got.len);
    for (got, [_]u32{ topmark, light }) |fr, to| {
        try std.testing.expectEqual(c.features[to - 1].foid, fr.lnam);
        try std.testing.expectEqual(@as(u8, 2), fr.rind);
        try std.testing.expectEqual(@as(usize, to - 1), c.featureIndexByFoid(fr.lnam).?);
    }
    try std.testing.expectEqual(@as(usize, 0), c.features[topmark - 1].frefs.len);
    try std.testing.expectEqual(@as(usize, 0), c.features[light - 1].frefs.len);

    // A pointer to no feature of the cell.
    var cell = b.cell();
    var feats = try a.dupe(Feature, cell.features);
    defer a.free(feats);
    feats[light - 1].frefs = &.{.{ .lnam = 0x0226_0000_7777_0001, .rind = 1 }};
    cell.features = feats;
    var d: Detail = .{};
    try std.testing.expectError(error.DanglingRelation, writeCell(a, cell, &d));
    try std.testing.expect(std.mem.startsWith(u8, d.text, "feature 3: pointer to LNAM"));
}

test "a feature cannot be its own slave" {
    const a = std.testing.allocator;
    var b = try Builder.init(a, .{ .dsnm = "TS5BUOY1.000", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    const at: Point = .{ .lon = -76.49, .lat = 38.905 };
    const buoy = try b.point(try b.objectCode("BOYLAT"), at, &.{.{ .code = try b.attributeCode("BOYSHP"), .value = "2" }});
    const light = try b.point(try b.objectCode("LIGHTS"), at, &.{});
    try std.testing.expectError(error.SelfRelation, b.relate(buoy, buoy, .slave));
    try std.testing.expectEqual(@as(usize, 0), b.features.items[buoy - 1].frefs.len);

    // A pointer that the builder does not make: the check refuses it.
    var cell = b.cell();
    var feats = try a.dupe(Feature, cell.features);
    defer a.free(feats);
    feats[light - 1].frefs = &.{.{ .lnam = feats[light - 1].foid, .rind = 2 }};
    cell.features = feats;
    var d: Detail = .{};
    try std.testing.expectError(error.SelfRelation, writeCell(a, cell, &d));
    try std.testing.expectEqualStrings("feature 2: a feature cannot be its own slave", d.text);

    // The control: a pointer to the other feature passes.
    try b.relate(buoy, light, .slave);
    const ok = try b.write(a, null);
    a.free(ok);
}

/// The first difference between two cells of the reader, or null.
fn diffCells(a: Allocator, x: *const s57.Cell, y: *const s57.Cell) !?[]const u8 {
    if (x.features.len != y.features.len) return try std.fmt.allocPrint(a, "{d} features, then {d}", .{ x.features.len, y.features.len });
    if (x.vectors.len != y.vectors.len) return try std.fmt.allocPrint(a, "{d} vectors, then {d}", .{ x.vectors.len, y.vectors.len });
    for (x.features, y.features) |f, g| {
        if (f.objl != g.objl or f.prim != g.prim or f.foid != g.foid or f.rcid != g.rcid)
            return try std.fmt.allocPrint(a, "feature {d}: identity", .{f.rcid});
        if (f.attrs.len != g.attrs.len) return try std.fmt.allocPrint(a, "feature {d}: {d} attributes, then {d}", .{ f.rcid, f.attrs.len, g.attrs.len });
        for (f.attrs) |at| {
            const v = g.attr(at.code) orelse return try std.fmt.allocPrint(a, "feature {d}: attribute {d} is missing", .{ f.rcid, at.code });
            if (!std.mem.eql(u8, v, at.value)) return try std.fmt.allocPrint(a, "feature {d}: attribute {d} \"{s}\", then \"{s}\"", .{ f.rcid, at.code, at.value, v });
        }
        if (!std.mem.eql(u16, f.unknown, g.unknown)) return try std.fmt.allocPrint(a, "feature {d}: the attributes with no value", .{f.rcid});
        if (f.refs.len != g.refs.len) return try std.fmt.allocPrint(a, "feature {d}: spatial pointers", .{f.rcid});
        for (f.refs, g.refs) |r, q| {
            if (!std.meta.eql(r.name, q.name) or r.ornt != q.ornt or (r.usag != q.usag and r.usag != 0) or (r.mask != q.mask and r.mask != 0))
                return try std.fmt.allocPrint(a, "feature {d}: spatial pointer to {d}", .{ f.rcid, r.name.rcid });
        }
        if (f.frefs.len != g.frefs.len) return try std.fmt.allocPrint(a, "feature {d}: feature pointers", .{f.rcid});
        for (f.frefs, g.frefs) |r, q| if (r.lnam != q.lnam or r.rind != q.rind or !std.mem.eql(u8, r.comt, q.comt))
            return try std.fmt.allocPrint(a, "feature {d}: feature pointer", .{f.rcid});
    }
    for (x.vectors, y.vectors) |v, u| {
        if (v.rcnm != u.rcnm or v.rcid != u.rcid) return try std.fmt.allocPrint(a, "vector {d}: identity", .{v.rcid});
        if (!std.mem.eql(u8, std.mem.sliceAsBytes(v.points), std.mem.sliceAsBytes(u.points))) return try std.fmt.allocPrint(a, "vector {d}/{d}: coordinates", .{ v.rcnm, v.rcid });
        if (v.soundings.len != u.soundings.len) return try std.fmt.allocPrint(a, "vector {d}: soundings", .{v.rcid});
        for (v.soundings, u.soundings) |s, t| if (s.lon_e7 != t.lon_e7 or s.lat_e7 != t.lat_e7 or @abs(s.depth - t.depth) > 1e-9)
            return try std.fmt.allocPrint(a, "vector {d}: sounding {d}, then {d}", .{ v.rcid, s.depth, t.depth });
        if (v.begin_node != u.begin_node or v.end_node != u.end_node or v.quapos != u.quapos)
            return try std.fmt.allocPrint(a, "vector {d}: nodes or QUAPOS", .{v.rcid});
    }
    return null;
}

test "real cells read, write, and read back the same" {
    // A list of base cells, one path on each line, comes from the
    // environment. The test reads each cell with its updates, writes it,
    // reads the copy, and writes one line for each cell to the report file.
    //   TILE57_ENC_ROUNDTRIP=<list> TILE57_ENC_ROUNDTRIP_OUT=<report> zig build test
    const list_path = std.c.getenv("TILE57_ENC_ROUNDTRIP") orelse return error.SkipZigTest;
    const out_path = std.c.getenv("TILE57_ENC_ROUNDTRIP_OUT") orelse return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var threaded: std.Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();
    const io = threaded.io();
    const cwd = std.Io.Dir.cwd();
    const list = try cwd.readFileAlloc(io, std.mem.span(list_path), gpa, .limited(1 << 20));
    defer gpa.free(list);
    var report = std.ArrayList(u8).empty;
    defer report.deinit(gpa);
    var lines = std.mem.tokenizeAny(u8, list, "\r\n");
    while (lines.next()) |path| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const base = cwd.readFileAlloc(io, path, a, .limited(256 << 20)) catch |e| {
            try report.print(gpa, "{s}: READ {s}\n", .{ path, @errorName(e) });
            continue;
        };
        var ups = std.ArrayList([]const u8).empty;
        var k: usize = 1;
        while (k < 1000) : (k += 1) {
            const up = try std.fmt.allocPrint(a, "{s}.{d:0>3}", .{ path[0 .. path.len - 4], k });
            try ups.append(a, cwd.readFileAlloc(io, up, a, .limited(256 << 20)) catch break);
        }
        var c1 = s57.parseCellWithUpdates(gpa, base, ups.items) catch |e| {
            try report.print(gpa, "{s}: PARSE {s}\n", .{ path, @errorName(e) });
            continue;
        };
        defer c1.deinit();
        var d: Detail = .{};
        const bytes = writeCell(gpa, fromReader(&c1), &d) catch |e| {
            try report.print(gpa, "{s}: WRITE {s} {s}\n", .{ path, @errorName(e), d.text });
            continue;
        };
        defer gpa.free(bytes);
        var c2 = s57.parseCell(gpa, bytes) catch |e| {
            try report.print(gpa, "{s}: REREAD {s}\n", .{ path, @errorName(e) });
            continue;
        };
        defer c2.deinit();
        if (try diffCells(a, &c1, &c2)) |why| {
            try report.print(gpa, "{s}: DIFF {s}\n", .{ path, why });
        } else {
            try report.print(gpa, "{s}: OK {d} updates, {d} features, {d} vectors, {d} bytes\n", .{ path, ups.items.len, c1.features.len, c1.vectors.len, bytes.len });
        }
    }
    try cwd.writeFile(io, .{ .sub_path = std.mem.span(out_path), .data = report.items });
}
