# The C API: the functions of the library (include/tile57.h, section 7).

command tile57_free {
    group c:Util
    synopsis {void tile57_free(void *ptr);}
    summary {Releases a buffer that the engine gives: a tile, a style JSON, an array of SCAMIN values, colour tables, and each other byte output.}
    description {
        Each buffer has its length before its first byte, so the pointer is enough. The call accepts NULL. Do not use it for a `tile57_assets` struct (use `tile57_assets_free`) or for a GPU scene (use `tile57_gpu_scene_free`).
    }
    see {tile57_assets_free tile57_gpu_scene_free}
    zig {
        function {tile57.freeBytes}
        errors tile57.freeBytes {}
        synopsis {pub fn freeBytes(bytes: []u8) void}
        description {The call frees a buffer that the engine gives, such as a tile, a style, or the bytes of a PNG.}
        code {
            fn freeIt(bytes: []u8) void {
                tile57.freeBytes(bytes);
            }
        }
    }
}

command tile57_warmup {
    group c:Util
    synopsis {void tile57_warmup(void);}
    summary {Fills the global read-only tables of the process on the calling thread.}
    description {
        The tables are the S-100 feature catalogue and the table of complex line styles. The first open or bake fills them too, and a second thread waits for it. Call this function only to have this wait at the start of the program. More calls have no effect. The first call writes the commit of the engine to stderr.
    }
    see {tile57_bake_charts}
    zig {
        function {tile57.warmup}
        errors tile57.warmup {}
        synopsis {pub fn warmup() void}
        description {Call it to have the wait for the tables at the start of the program.}
        code {
            fn start() void {
                tile57.warmup();
            }
        }
    }
}

command tile57_trim_caches {
    group c:Util
    synopsis {void tile57_trim_caches(void);}
    summary {Releases the caches of the engine that it can make again, such as the GPU geometry of each tile and what the charts from `tile57_chart_open_tiles` have in memory.}
    description {
        Call it when the operating system warns that memory is low. Call it only when no scene build runs.
    }
    see {tile57_chart_close}
    zig {
        function {tile57.trimCaches}
        errors tile57.trimCaches {}
        synopsis {pub fn trimCaches() void}
        description {The call drops the GPU geometry that the engine keeps for each tile, and the memory of the charts from `Chart.openTiles`. Call it with no scene build running.}
        code {
            fn onMemoryWarning() void {
                tile57.trimCaches();
            }
        }
    }
}

command tile57_abi_gpu_layout {
    group c:Util
    synopsis {uint32_t tile57_abi_gpu_layout(void);}
    summary {Gives the sizes of the GPU structs of the library, to compare with the sizes that the host compiles.}
    description {
        The value is `sizeof(tile57_gpu_vertex) | sizeof(tile57_gpu_quad) << 8 | sizeof(tile57_gpu_range) << 16 | sizeof(tile57_gpu_uniforms) << 24`. Compare it at start. A header that does not match the library gives bad pictures and no error.
    }
    returns {The packed sizes.}
    code c {
        uint32_t want = (uint32_t)sizeof(tile57_gpu_vertex)
                      | (uint32_t)sizeof(tile57_gpu_quad) << 8
                      | (uint32_t)sizeof(tile57_gpu_range) << 16
                      | (uint32_t)sizeof(tile57_gpu_uniforms) << 24;
        if (tile57_abi_gpu_layout() != want)
            fprintf(stderr, "tile57.h does not match the library\n");
    }
    see {tile57_chart_gpu_scene}
    zig {
        none {A Zig host uses the types of `tile57.render.gpu` directly, so it needs no check of the layout.}
    }
}
