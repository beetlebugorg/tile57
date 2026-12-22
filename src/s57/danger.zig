//! The outcomes of the danger rules for one feature (S-101 OBSTRN07, WRECKS05,
//! and UDWHAZ05), as data that a renderer tests against the settings of the
//! mariner.
//!
//! UDWHAZ05 compares two depths with the safety contour: the depth of the
//! danger and the depth of the water around it. OBSTRN07 and WRECKS05 compare
//! the sounding of the danger with the safety depth. A setting changes the
//! result only when it crosses one of these depths, so a feature has at most
//! three outcomes for the contour and two for the safety depth. A bake runs the
//! rules one time for each outcome and keeps the instructions of each.

const std = @import("std");

pub const Outcome = enum {
    /// The danger is deeper than the safety contour, or it is in unsafe water
    /// and the mariner does not show the dangers there.
    normal,
    /// The danger is at or above the safety contour, in water that is safe or
    /// has no known depth.
    isolated,
    /// The danger is at or above the safety contour, in unsafe water, and the
    /// mariner shows the dangers there.
    shallow,

    pub const count = @typeInfo(Outcome).@"enum".field_names.len;
};

/// The instructions of one feature for each outcome.
pub const Choice = struct {
    /// The depth that the rules compare with the safety contour, in metres.
    depth: f64,
    /// The depth of the water around the danger in metres. Null when the chart
    /// does not give it: then the rules take the water as safe.
    water: ?f64,
    /// The sounding that the rules compare with the safety depth, in metres.
    sounding: ?f64,
    /// The stream for a sounding at or above the safety depth, by outcome. Null
    /// when no setting gives the outcome.
    shoal: [Outcome.count]?[]const u8,
    /// The stream for a sounding below the safety depth, by outcome. Null with
    /// no sounding.
    deep: [Outcome.count]?[]const u8,
};

pub const Entry = union(enum) {
    /// No setting changes the symbol, or the feature is not a danger.
    fixed,
    /// The rules gave no result for an outcome. The display shows the feature.
    unknown,
    choice: Choice,
};
