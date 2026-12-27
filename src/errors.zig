//! The engine's error taxonomy. Every engine entry point that can fail returns one of
//! these; the C ABI maps each to a tile57_status (see capi.zig) and carries
//! describe() as the per-call tile57_error.message. kindOf classifies each
//! error; capi's statusOf maps each class to one tile57_status.

pub const Error = error{
    NotFound, // a path or cell was not found
    IoFailed, // a file/directory could not be opened, read, or written
    InvalidCell, // malformed S-57 ENC cell
    InvalidArchive, // malformed PMTiles archive
    InvalidPartition, // malformed or stale ownership partition
    Unsupported, // valid but unsupported input
    RenderFailed, // tile generation or rendering failed
    OutOfMemory, // an allocation failed
};

/// The class of an engine error. The C ABI maps each class to one
/// tile57_status. Every parser error has an entry: a malformed input gives
/// `parse`, and valid input in a form the engine does not read gives
/// `unsupported`. An error with no entry gives `internal`.
pub const Kind = enum { badarg, io, parse, nomem, unsupported, render, internal };

pub fn kindOf(e: anyerror) Kind {
    return switch (e) {
        error.OutOfMemory => .nomem,
        error.Unsupported => .unsupported,
        error.DuplicateSource, error.InvalidView, error.InvalidParams, error.PatternTooLarge => .badarg,
        error.RenderFailed, error.TileGen, error.PortrayalFailed => .render,
        error.InvalidCell, error.InvalidArchive, error.InvalidPartition, error.SourceChart, error.IncompleteUpdates => .parse,
        // Specific S-57 / ISO 8211 parse failures, propagated so the message
        // carries the exact reason (e.g. "BadLeader", "UnknownRUIN").
        error.ShortLeader,
        error.BadLeader,
        error.BadAsciiInt,
        error.BadAsciiDigit,
        error.MissingFieldTerminator,
        error.FieldOutOfBounds,
        error.ModifyMissingSpatial,
        error.ModifyMissingFeature,
        error.UnknownRUIN,
        error.BadFeatureRecord,
        error.NoFeatures,
        error.NoExtent,
        error.OutsideWorld,
        error.NearPole,
        error.NoTiles,
        error.NotInCatalogue,
        error.WrongCrc,
        error.UpdateAsBase,
        error.MissingField,
        error.TooManyAttributes,
        error.AttrTooDeep,
        // A malformed or hostile zip archive.
        error.BadLocalHeader,
        error.ChecksumMismatch,
        error.BadCentralDirectory,
        error.HeaderMismatch,
        error.OverlappingEntries,
        error.DuplicateName,
        error.ArchiveTooLarge,
        error.EntryTooLarge,
        error.ZipNoEndRecord,
        error.ZipCdOversized,
        error.ZipCdUndersized,
        error.ZipBadCdOffset,
        error.ZipTruncated,
        error.EndOfStream,
        // ISO 8211 structure.
        error.BadRecordLength,
        error.FormatTooDeep,
        error.FormatTooLarge,
        error.BadBinaryFormat,
        error.NotADDR,
        // JSON over the size or depth limit.
        error.JsonTooDeep,
        error.JsonTooLarge,
        // PMTiles archives, tiles, and gzip streams.
        error.ShortHeader,
        error.BadMagic,
        error.BadHeader,
        error.BadRange,
        error.BadDirectory,
        error.BadTile,
        error.BadGzip,
        error.StreamTooLong,
        error.TooLarge,
        // PNG, KAP raster, and partition data.
        error.NotPng,
        error.ImageTooLarge,
        error.NotKap,
        error.BadRaster,
        error.Truncated,
        error.BadChecksum,
        => .parse,
        error.UnsupportedCompression,
        error.UnsupportedCompressionMethod,
        error.UnsupportedVersion,
        error.UnsupportedPng,
        error.EachChartCancelled,
        error.ChartCancelled,
        => .unsupported,
        error.NotFound, error.IoFailed => .io,
        error.FileNotFound, error.AccessDenied, error.NotDir, error.IsDir, error.OpenFailed, error.ReadFailed, error.SourceChanged => .io,
        else => .internal,
    };
}

/// A human-readable description of an engine error — the text a C caller reads
/// from tile57_error.message. Accepts any error (falls back to the error name) so
/// a caller can pass a raw `anyerror` from a catch.
pub fn describe(e: anyerror) []const u8 {
    return switch (e) {
        error.NotFound => "not found",
        error.IoFailed => "I/O error",
        error.InvalidCell => "malformed S-57 cell",
        error.InvalidArchive => "malformed PMTiles archive",
        error.InvalidPartition => "malformed or stale partition",
        error.SourceChart => "source chart provided to the archive reader. Use tile57_chart_open_source or bake it first",
        error.ChartCancelled => "the update chain cancels this chart",
        error.IncompleteUpdates => "incomplete chart updates. See tile57_enc_report for the unused updates",
        error.PortrayalFailed => "the rule pass did not complete",
        error.SourceChanged => "the files of the chart changed since it was opened. Open it again",
        error.Unsupported => "unsupported input",
        error.RenderFailed => "render failed",
        error.OutOfMemory => "out of memory",
        // Specific S-57 / ISO 8211 parse failures, propagated as the reason a cell
        // was invalid so a C caller reads the exact cause.
        error.ShortLeader => "ISO 8211 record shorter than its leader",
        error.BadLeader => "malformed ISO 8211 leader",
        error.BadAsciiInt => "malformed ASCII integer field",
        error.BadAsciiDigit => "malformed ASCII digit",
        error.MissingFieldTerminator => "missing ISO 8211 field terminator",
        error.FieldOutOfBounds => "ISO 8211 field runs past the record",
        error.ModifyMissingSpatial => "update references a missing spatial record",
        error.ModifyMissingFeature => "update references a missing feature record",
        error.UnknownRUIN => "unknown record update instruction (RUIN)",
        error.BadFeatureRecord => "malformed feature record",
        error.NotInCatalogue => "the catalogue of the folder does not list the chart",
        error.NoExtent => "the chart has no coordinates",
        error.OutsideWorld => "all of the chart lies outside of the world. Its coordinates or their factor are damaged",
        error.NearPole => "the chart lies too near to a pole for this map, which ends at 85.05 degrees",
        error.NoTiles => "the chart gave no tile",
        error.WrongCrc => "the file does not match the CRC of the catalogue",
        error.ReadFailed => "the file could not be read",
        error.FileNotFound => "file not found",
        error.IsDir => "it is a folder, not a file",
        error.NotDir => "a part of the path is a file, not a folder",
        error.AccessDenied, error.PermissionDenied => "no permission",
        error.UnknownScheme => "the palette must be day, dusk, or night",
        error.OpenFailed => "no chart in it opened",
        error.NoFeatures => "the chart has no feature records",
        error.UpdateAsBase => "the file is an update of a chart: open the base chart, the .000 file",
        error.MissingField => "record lacks its required identity field",
        error.TooManyAttributes => "feature has too many attribute records",
        error.AttrTooDeep => "complex attributes nest too deep",
        error.TileGen => "tile generation failed",
        error.InvalidParams => "a parameter is out of range",
        error.PatternTooLarge => "the pattern cell is larger than its cap",
        error.DuplicateSource => "two source charts have the same cell name",
        error.InvalidView => "lon, lat and zoom must be finite, |lon| at most 36000, the zoom of a picture at most 24, and width/height 1..16384",
        // Zip archive failures.
        error.BadLocalHeader => "zip entry has no valid local header",
        error.ChecksumMismatch => "zip entry fails its CRC32 check",
        error.BadCentralDirectory => "zip central directory does not fit the file",
        error.HeaderMismatch => "zip local header disagrees with the central directory",
        error.OverlappingEntries => "zip entries share bytes",
        error.DuplicateName => "zip holds two entries with one name",
        error.ArchiveTooLarge => "zip expands past the size limit",
        error.EntryTooLarge => "zip entry is larger than the limit",
        error.ZipNoEndRecord => "not a zip archive",
        error.ZipCdOversized, error.ZipCdUndersized, error.ZipBadCdOffset => "zip central directory is malformed",
        error.ZipTruncated, error.EndOfStream => "zip data ends early",
        // ISO 8211 structure.
        error.BadRecordLength => "ISO 8211 record length is out of range",
        error.FormatTooDeep => "ISO 8211 format controls nest too deep",
        error.FormatTooLarge => "ISO 8211 format controls repeat too many times",
        error.BadBinaryFormat => "ISO 8211 binary format has a bad kind or width",
        error.NotADDR => "ISO 8211 file does not start with its descriptive record",
        // JSON input.
        error.JsonTooDeep => "JSON nests too deep",
        error.JsonTooLarge => "JSON is larger than the limit",
        // PMTiles archives, tiles, and gzip streams.
        error.ShortHeader => "PMTiles header is short",
        error.BadMagic => "file does not have the expected magic bytes",
        error.BadHeader => "header values are out of range",
        error.BadRange => "a section runs past the end of the file",
        error.BadDirectory => "malformed PMTiles directory",
        error.BadTile => "malformed vector tile",
        error.BadGzip => "malformed gzip stream",
        error.StreamTooLong, error.TooLarge => "data is larger than the limit",
        error.UnsupportedCompression, error.UnsupportedCompressionMethod => "unsupported compression",
        error.UnsupportedVersion => "unsupported format version",
        error.BadChecksum => "the bytes do not match their checksum",
        // PNG, KAP raster, and partition data.
        error.NotPng => "malformed PNG image",
        error.ImageTooLarge => "image size is zero or larger than the limit",
        error.UnsupportedPng => "unsupported PNG pixel format",
        error.EachChartCancelled => "each chart is cancelled: the producer withdrew them, so get the charts that replace them",
        error.NotKap => "not a BSB/KAP raster chart",
        error.BadRaster => "malformed KAP raster data",
        error.Truncated => "data ends early",
        else => @errorName(e),
    };
}

test "kindOf maps the parser errors to parse or unsupported" {
    const std = @import("std");
    const parse_errs = [_]anyerror{
        error.BadLeader,   error.BadBinaryFormat, error.BadRecordLength, error.FormatTooDeep, error.NotADDR,
        error.JsonTooDeep, error.JsonTooLarge,    error.ShortHeader,     error.BadMagic,      error.BadHeader,
        error.BadRange,    error.BadDirectory,    error.BadTile,         error.BadGzip,       error.StreamTooLong,
        error.TooLarge,    error.NotPng,          error.ImageTooLarge,   error.NotKap,        error.BadRaster,
        error.Truncated,   error.ZipNoEndRecord,  error.EndOfStream,     error.InvalidCell,   error.InvalidArchive,
    };
    for (parse_errs) |e| try std.testing.expectEqual(Kind.parse, kindOf(e));
    const unsup = [_]anyerror{ error.UnsupportedCompression, error.UnsupportedCompressionMethod, error.UnsupportedVersion, error.UnsupportedPng, error.Unsupported };
    for (unsup) |e| try std.testing.expectEqual(Kind.unsupported, kindOf(e));
    // Controls: the other classes keep their mapping, and an unknown error
    // stays internal.
    try std.testing.expectEqual(Kind.nomem, kindOf(error.OutOfMemory));
    try std.testing.expectEqual(Kind.io, kindOf(error.NotFound));
    try std.testing.expectEqual(Kind.badarg, kindOf(error.InvalidView));
    try std.testing.expectEqual(Kind.internal, kindOf(error.SomethingElse));
}

test "describe covers the taxonomy" {
    const std = @import("std");
    try std.testing.expectEqualStrings("malformed S-57 cell", describe(error.InvalidCell));
    try std.testing.expectEqualStrings("I/O error", describe(error.IoFailed));
    // Parser errors have their own text.
    try std.testing.expectEqualStrings("malformed vector tile", describe(error.BadTile));
    try std.testing.expectEqualStrings("JSON nests too deep", describe(error.JsonTooDeep));
    // unknown errors fall back to the name
    try std.testing.expectEqualStrings("SomethingElse", describe(error.SomethingElse));
}
