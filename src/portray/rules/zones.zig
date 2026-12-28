//! Anchorages, working areas and maritime boundaries. The position of
//! an anchorage name depends on the boundary selected by the mariner.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT

const std = @import("std");
const c = @import("common.zig");
const restricted = @import("restricted.zig");
const Str = []const u8;

pub const Kind = enum {
    AnchorageArea,
    AnchorBerth,
    MilitaryPracticeArea,
    InformationArea,
    CableArea,
    SubmarinePipelineArea,
    AdministrationArea,
    DumpingGround,
    PilotBoardingPlace,
    MarineFarmCulture,
    TerritorialSeaArea,
    ContiguousZone,
    ContinentalShelfArea,
    ExclusiveEconomicZone,
    FisheryZone,
};

fn dashed(comptime width: Str, comptime colour: Str) Str {
    return "Dash:0,3.6;LineStyle:_simple_,5.4," ++ width ++ "," ++ colour ++ ";LineInstruction:_simple_";
}

const anchor = dashed("0.64", "CHMGF");
const boundary = dashed("0.64", "CHGRF");

fn label(out: *c.Stream, name: Str, group: Str, priority: u8, prefix: Str, subgroup: Str) c.Error!void {
    try out.add("FontSize:10;FontColor:CHBLK");
    try out.print("ViewingGroup:{s},{s};DrawingPriority:24", .{ subgroup, group });
    try out.add("TextInstruction:");
    try out.append(prefix);
    try out.escaped(name);
    try out.print("ViewingGroup:{s};DrawingPriority:{d}", .{ group, priority });
}

pub fn draw(out: *c.Stream, kind: Kind, row: anytype, s: c.Settings) c.Error!void {
    const point = c.eq(row.primitive, "Point");
    if (point) {
        switch (kind) {
            .AnchorageArea, .AnchorBerth, .DumpingGround, .MarineFarmCulture, .PilotBoardingPlace => {},
            else => return error.Unsupported,
        }
    } else if (!c.eq(row.primitive, "Surface")) return error.Unsupported;
    const a = row.root.simple;
    const limits = switch (kind) {
        .MilitaryPracticeArea, .AnchorageArea, .CableArea, .SubmarinePipelineArea, .DumpingGround, .MarineFarmCulture => true,
        else => false,
    };
    if (kind == .AnchorageArea)
        try c.checkFor(@tagName(kind), a, &.{ "categoryOfAnchorage", "restriction" })
    else if (kind == .CableArea)
        try c.checkFor(@tagName(kind), a, &.{ "categoryOfCable", "restriction" })
    else if (limits)
        try c.checkFor(@tagName(kind), a, &.{"restriction"})
    else
        try c.checkFor(@tagName(kind), a, &.{});
    const notes = try c.Annotations.read(row.root.children, s.preferred_language, &.{});
    const group: Str = switch (kind) {
        .AnchorageArea, .AnchorBerth => "26220",
        .MilitaryPracticeArea => "26040",
        .InformationArea => "31020",
        .CableArea, .SubmarinePipelineArea => "34030",
        .DumpingGround => "26240",
        .MarineFarmCulture => "26210",
        .PilotBoardingPlace => "28010",
        .ContinentalShelfArea => "36010",
        .FisheryZone => "36040",
        .AdministrationArea, .TerritorialSeaArea, .ContiguousZone, .ExclusiveEconomicZone => "36050",
    };
    const plane = if (point or kind == .CableArea) s.plane() else "UnderRadar";
    const plain = s.plain_boundaries;
    var name = notes.name;
    try out.scale(a, s);
    switch (kind) {
        .AnchorageArea => {
            const special = (try c.codes(16, a, "categoryOfAnchorage")).isSet(15);
            if (special and !point) return error.Unsupported;
            const priority: u8 = if (point) 18 else 9;
            try out.add("AlertReference:ProhAre,53023,53023");
            try out.start(group, priority, plane);
            if (point) {
                try out.add(if (special) "PointInstruction:ACHARE03" else "PointInstruction:ACHARE02");
            } else {
                try out.add("PointInstruction:ACHARE51");
                try out.add(if (plain) anchor else "LineInstruction:ACHARE51");
            }
            if (name) |text| {
                try out.add(if (point or plain) "LocalOffset:-3.51,-7.02" else "LocalOffset:-3.51,7.02");
                if (!point and plain) try out.add("TextAlignHorizontal:End");
                try label(out, text, group, priority, "", "26");
                name = null;
            }
        },
        .AnchorBerth => {
            try out.start(group, 15, plane);
            try out.add("PointInstruction:ACHBRT07");
            if (name) |text| {
                try out.add("LocalOffset:3.51,0");
                try label(out, text, group, 15, "Nr ", "29");
                name = null;
            }
            if (!point) try out.add(anchor);
        },
        .MilitaryPracticeArea => {
            try out.add("AlertReference:ProhAre,53020,53020");
            try out.start(group, 12, plane);
            try out.add("PointInstruction:CTYARE51");
            try out.add(if (plain) dashed("0.64", "CHMGD") else "LineInstruction:CTYARE51");
        },
        .InformationArea => {
            try out.start(group, 12, plane);
            try out.add("PointInstruction:INFARE51;Dash:2,6;LineStyle:_simple_,8,0.32,CHMGF;LineInstruction:_simple_");
        },
        .CableArea, .SubmarinePipelineArea => {
            const cable = kind == .CableArea;
            try out.start(group, 9, plane);
            try out.add(if (cable) "PointInstruction:CBLARE51" else "PointInstruction:INFARE51");
            try out.add(if (plain) dashed("0.64", "CHMGD") else if (cable) "LineInstruction:CBLARE51" else "LineInstruction:PIPARE51");
        },
        .DumpingGround, .MarineFarmCulture => {
            const farm = kind == .MarineFarmCulture;
            if (farm) try out.add("AlertReference:ProhAre,53024,53024");
            try out.start(group, if (point) 12 else 9, plane);
            if (point) {
                try out.add(if (farm) "PointInstruction:MARCUL02" else "PointInstruction:CHINFO07");
            } else if (farm) {
                try out.add("AreaFillReference:MARCUL02");
                try out.add(if (plain) dashed("0.32", "CHGRD") else "LineInstruction:NAVARE51");
            } else {
                try out.add("PointInstruction:INFARE51");
                try out.add(if (plain) dashed("0.32", "CHMGD") else "LineInstruction:CTYARE51");
            }
        },
        .PilotBoardingPlace => {
            try out.start(group, if (point) 18 else 12, plane);
            if (point) {
                try out.add("PointInstruction:PILBOP02");
                if (name) |text| {
                    try out.add("LocalOffset:3.51,3.51");
                    try label(out, text, group, 18, "Plt ", "21");
                    name = null;
                }
            } else {
                try out.add("PointInstruction:PILBARE51");
                try out.add(if (plain) dashed("0.64", "TRFCF") else "LineInstruction:CTYARE51");
            }
        },
        .AdministrationArea, .TerritorialSeaArea, .ContiguousZone, .ExclusiveEconomicZone, .ContinentalShelfArea, .FisheryZone => {
            try out.start(group, 6, plane);
            try out.add(if (!plain and kind == .AdministrationArea) "LineInstruction:ADMARE01" else boundary);
            if (kind == .TerritorialSeaArea or kind == .ContiguousZone or kind == .ExclusiveEconomicZone) name = null;
        },
    }
    if (limits and !point) try restricted.sign(out, a);
    if (name) |text| try out.pointName(text, group);
    try out.information(group, s, notes);
}
