# The C API: the diagnostics of include/tile57_diag.h, and the exports of
# the WebAssembly module (src/wasm_root.zig).

command tile57_diag_lua_selftest {
    group {c:Diagnostics and WebAssembly}
    synopsis {long tile57_diag_lua_selftest(void);}
    summary {Runs a small chunk of Lua in the embedded interpreter.}
    description {
        The diagnostics of `tile57_diag.h` are for the development of the engine and for its tests. A host that renders charts does not need them.
    }
    returns {42 on success, and a negative value on an error.}
    see {tile57_diag_lua_version tile57_diag_check_rules}
    zig {
        none {This is a function of the diagnostics header. The public Zig module has no form of it.}
    }
}

command tile57_diag_lua_version {
    group {c:Diagnostics and WebAssembly}
    synopsis {const char *tile57_diag_lua_version(void);}
    summary {Gives the version of the embedded Lua, such as `Lua 5.4`.}
    returns {A static string.}
    see {tile57_diag_lua_selftest}
    zig {
        none {This is a function of the diagnostics header. The public Zig module has no form of it.}
    }
}

command tile57_diag_check_rules {
    group {c:Diagnostics and WebAssembly}
    synopsis {int tile57_diag_check_rules(const char *dir);}
    summary {Loads the S-101 portrayal framework from a Rules folder in the embedded Lua.}
    description {
        The call loads the scripts `S100Scripting`, `PortrayalModel`, `PortrayalAPI`, `Default`, and `main`. It writes the diagnostics to stderr.
    }
    argument dir { summary {The Rules folder of an S-101 Portrayal Catalogue.} }
    returns {0 on success, and a negative value on an error.}
    see {tile57_diag_run_framework}
    zig {
        none {This is a function of the diagnostics header. The public Zig module has no form of it.}
    }
}

command tile57_diag_run_framework {
    group {c:Diagnostics and WebAssembly}
    synopsis {int tile57_diag_run_framework(const char *dir);}
    summary {Runs the S-101 portrayal framework with stub host callbacks and no features.}
    argument dir { summary {The Rules folder of an S-101 Portrayal Catalogue.} }
    returns {0 on success.}
    see {tile57_diag_check_rules tile57_diag_portray_demo}
    zig {
        none {This is a function of the diagnostics header. The public Zig module has no form of it.}
    }
}

command tile57_diag_portray_demo {
    group {c:Diagnostics and WebAssembly}
    synopsis {int tile57_diag_portray_demo(const char *dir);}
    summary {Runs the DepthArea rule on a test feature, and writes the S-101 instruction stream to stderr.}
    argument dir { summary {The Rules folder of an S-101 Portrayal Catalogue.} }
    returns {0 on success.}
    see {tile57_diag_run_framework}
    zig {
        none {This is a function of the diagnostics header. The public Zig module has no form of it.}
    }
}

command tile57_wasm_alloc {
    group {c:Diagnostics and WebAssembly}
    synopsis {void *tile57_wasm_alloc(size_t len);}
    summary {Allocates LEN bytes in the linear memory of the WebAssembly module, for an input of a call.}
    description {
        Only the WebAssembly module has this export. The host writes the input bytes at the offset that the call gives, and gives the offset to a `tile57_*` call. Release the buffer with `tile57_wasm_free`. The outputs of the engine still go to `tile57_free`.
    }
    returns {The offset of the buffer, or NULL (0) when the allocation fails.}
    see {tile57_wasm_free tile57_free}
    zig {
        none {This function is for a WebAssembly host only. The public Zig module has no form of it.}
    }
}

command tile57_wasm_free {
    group {c:Diagnostics and WebAssembly}
    synopsis {void tile57_wasm_free(void *ptr);}
    summary {Releases a buffer of `tile57_wasm_alloc`.}
    description {
        Only the WebAssembly module has this export. Use it only for the buffers of `tile57_wasm_alloc`.
    }
    see {tile57_wasm_alloc}
    zig {
        none {This function is for a WebAssembly host only. The public Zig module has no form of it.}
    }
}

command tile57_wasm_rule_engine {
    group {c:Diagnostics and WebAssembly}
    synopsis {const char *tile57_wasm_rule_engine(void);}
    summary {Gives the name of the engine that runs the portrayal rules.}
    description {
        Only the WebAssembly module has this export. The name is `lua`, `zig` or `compare`, as the build option `-Drule-engine` says. The text belongs to the module. Do not release it.
    }
    see {tile57_wasm_query}
    zig {
        none {This function is for a WebAssembly host only. The public Zig module has no form of it.}
    }
}

command tile57_wasm_query {
    group {c:Diagnostics and WebAssembly}
    synopsis {int32_t tile57_wasm_query(tile57_compose *compose, tile57_chart *chart, double lon, double lat, double zoom, const tile57_mariner *m, uint8_t **out, size_t *out_len);}
    summary {Runs the cursor pick and gives the features as one JSON array, for a JavaScript host.}
    description {
        Only the WebAssembly module has this export. A JavaScript function cannot be a callback of `tile57_query_cb`, so this call collects the features in the module. The call queries COMPOSE when it is not NULL, and else CHART. M has the settings of the view, or it is NULL, as in `tile57_chart_query`. The result is `[{"cls":"LIGHTS","s57":{},"chart":"US5BDRAB"}]`, with one object for each feature.
    }
    returns {A `tile57_status`, with the JSON in `*out` and `*out_len`. Release `*out` with `tile57_wasm_free`.}
    see {tile57_compose_query tile57_chart_query}
    zig {
        none {This function is for a WebAssembly host only. The public Zig module has no form of it.}
    }
}
