# The C API: the version and the errors (include/tile57.h, sections 1
# and 2).

command tile57_version {
    group {c:Version and errors}
    synopsis {const char *tile57_version(void);}
    summary {Gives the version of the library as a string, such as `0.3.0`.}
    description {
        The string is static. Do not free it. A release sets the version from its tag. A build from a source checkout gives `0.0.0`.

        The macros `TILE57_VERSION_MAJOR`, `TILE57_VERSION_MINOR`, and `TILE57_VERSION_PATCH` give the version of the header.
    }
    returns {A static NUL-terminated string.}
    code c {
        printf("tile57 %s\n", tile57_version());
    }
    see {tile57_status_str}
    zig {
        synopsis {pub const version: [:0]const u8}
        description {`tile57.version` is the version of the package, a constant. It is the same text as the result of `tile57_version`.}
        code {
            fn printVersion() void {
                std.debug.print("tile57 {s}\n", .{tile57.version});
            }
        }
    }
}

command tile57_status_str {
    group {c:Version and errors}
    synopsis {const char *tile57_status_str(tile57_status status);}
    summary {Gives a static text for a status code.}
    description {
        Each call that can fail gives a `tile57_status`. `TILE57_OK` (0) is success. Each other value is a failure with a cause:

        | Status | Cause |
        |---|---|
        | `TILE57_ERR_BADARG` | A NULL argument or an argument out of range. |
        | `TILE57_ERR_IO` | A file or a folder that the call cannot open, read, or write. |
        | `TILE57_ERR_PARSE` | Input with a bad form: an S-57 chart, a PMTiles archive, a partition, or JSON. |
        | `TILE57_ERR_NOMEM` | An allocation failed. |
        | `TILE57_ERR_UNSUPPORTED` | Input that is valid but that the call cannot use, such as a set of charts with no coverage. |
        | `TILE57_ERR_RENDER` | The generation of a tile or a render failed. |
        | `TILE57_ERR_INTERNAL` | An engine failure with no other cause. Report it as a bug. |

        A call that can fail also takes an optional `tile57_error *` as its last argument. Give NULL, or a struct that the caller owns, such as a local variable. On a failure the call sets `status` and `message` (NUL-terminated, at most `TILE57_ERROR_MSG_MAX` bytes). On success the call does not change the struct. The struct needs no free.
    }
    argument status { summary {A `tile57_status` value.} }
    returns {A static string. It is never NULL. Do not free it.}
    code c {
        tile57_error err;
        tile57_chart *chart = NULL;
        tile57_status s = tile57_chart_open("US5MD1MC.pmtiles", &chart, &err);
        if (s != TILE57_OK)
            fprintf(stderr, "%s: %s\n", tile57_status_str(s), err.message);
    }
    see {tile57_version tile57_free}
    zig {
        none {The Zig API has no status codes. A call gives an error union, and `@errorName` gives the name of an error.}
    }
}
