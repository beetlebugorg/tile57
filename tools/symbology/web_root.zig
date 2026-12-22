//! The root of the web build: the web module of ztk (src/web.zig), with the
//! commands of web.zig, in a program of the target wasm32-wasi.

const web = @import("ztk_web");

pub const std_options = web.std_options;

comptime {
    _ = web; // its exports
}
